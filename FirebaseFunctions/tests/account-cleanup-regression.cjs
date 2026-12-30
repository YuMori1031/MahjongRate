//
//  account-cleanup-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

const paidData=uid=>({schemaVersion:1,uid,status:"active",verifiedAt:new Date(Date.now()-1000),validUntil:new Date(Date.now()+3600000)});
// npm run build && node tests/account-cleanup-regression.cjs
// Local-only: both emulators must be explicitly configured on loopback,
// and the project ID must use the Firebase Emulator Suite demo- prefix.
const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {initializeApp} = require("firebase-admin/app");
const {getAuth} = require("firebase-admin/auth");
const {getFirestore} = require("firebase-admin/firestore");
const {getStorage} = require("firebase-admin/storage");
const {deleteMyAccount} = require("../lib/callable/deleteMyAccount");
const {approveGameRecordMember} = require("../lib/callable/recordMembership");

const projectId = process.env.GCLOUD_PROJECT;
if (projectId!=="demo-mahjongrate-subscription" ||
    !/^127\.0\.0\.1:\d+$/.test(process.env.FIREBASE_AUTH_EMULATOR_HOST || "") ||
    !/^127\.0\.0\.1:\d+$/.test(process.env.FIRESTORE_EMULATOR_HOST || "") ||
    !/^127\.0\.0\.1:\d+$/.test(process.env.FIREBASE_STORAGE_EMULATOR_HOST || "")) {
  throw new Error("Local demo emulators required");
}
initializeApp({projectId, storageBucket: `${projectId}.appspot.com`});
const db = getFirestore();
const auth = getAuth();
const id = randomUUID();
const users = [];
const bucket = getStorage().bucket();
const files = [];
const refs = [];
const memberRefs = [];
let failed = false;
const caller = (uid) => ({uid, token:{auth_time: Math.floor(Date.now()/1000), email_verified:true}});
function check(ok, title) {
  console.log((ok ? "PASS " : "FAIL ") + title);
  if (!ok) failed = true;
}
async function run() {
  for (const label of ["deleted", "other", "guest"]) {
    users.push(await auth.createUser({email: `${label}-${id}@example.invalid`, emailVerified: true}));
  }
  const [d,c,b] = users;
  await db.doc(`subscriptionEntitlements/${c.uid}`).set(paidData(c.uid));
  await db.doc(`subscriptionEntitlements/${d.uid}`).set(paidData(d.uid));
  const record = (label) => {
    const ref = db.doc(`gameRecords/qa-${id}-${label}`);
    refs.push(ref);
    return ref;
  };
  const solo = record("solo"), owned = record("owned"), guest = record("guest"), unrelated = record("unrelated");
  const member = db.doc(`members/${d.uid}`);
  memberRefs.push(member);
  const ownImage=bucket.file("profileImages/"+d.uid+".jpg");
  const otherImage=bucket.file("profileImages/"+c.uid+".jpg");
  files.push(ownImage, otherImage);
  await Promise.all([ownImage.save("own synthetic fixture"), otherImage.save("other synthetic fixture")]);
  await member.set({name:"Deletion fixture",iconPath:otherImage.name,
    iconURL:"gs://other-bucket/"+otherImage.name});
  await solo.set({createdBy:d.uid,memberIDs:[d.uid]});
  const player = solo.collection("players").doc("p1");
  await player.set({name:"fixture"});
  const result=solo.collection("gameResults").doc("s1");
  await result.set({title:"fixture"});
  const round=result.collection("gameRounds").doc("r1");
  await round.set({roundNumber:1});
  const score=round.collection("scores").doc("p1");
  await score.set({points:250});
  const pending=solo.collection("pendingMembers").doc(c.uid);
  await pending.set({memberID:c.uid});
  await owned.set({createdBy:d.uid,memberIDs:[d.uid,c.uid],title:"Retain owned shared"});
  await guest.set({createdBy:c.uid,memberIDs:[c.uid,d.uid],title:"Retain guest shared"});
  await unrelated.set({createdBy:c.uid,memberIDs:[c.uid],title:"Unrelated"});
  // Authorship can remain even after an earlier group exit. Only the UID
  // fields should be removed; all result/round/score contents stay intact.
  const historical=unrelated.collection("gameResults").doc("historical");
  const historicalRound=historical.collection("gameRounds").doc("r");
  const historicalScore=historicalRound.collection("scores").doc("p");
  const legacy=unrelated.collection("gameResults").doc("legacy");
  await legacy.set({title:"Legacy unproven author",basePoints:25000});
  const peerResult=owned.collection("gameResults").doc("peer");
  const peerRound=peerResult.collection("gameRounds").doc("r");
  await historical.set({createdBy:d.uid,title:"Earlier authored score",basePoints:25000,rate:0,playerIDs:["p"],updatedAt:new Date(100000)});
  await historicalRound.set({createdBy:d.uid,roundNumber:1,updatedAt:new Date(200000)});
  await historicalScore.set({points:320});
  await peerResult.set({createdBy:c.uid,title:"Peer",updatedAt:new Date(300000)});
  await peerRound.set({createdBy:c.uid,roundNumber:2});

  const pendingOther=unrelated.collection("pendingMembers").doc(d.uid);
  await pendingOther.set({memberID:d.uid});
  const retainedPending=unrelated.collection("pendingMembers").doc(b.uid);
  await retainedPending.set({memberID:b.uid});
  const retainedSharedPending=owned.collection("pendingMembers").doc(b.uid);
  await retainedSharedPending.set({memberID:b.uid});
  // A malformed document ID must never be deleted based only on its memberID field.
  const malformed=guest.collection("pendingMembers").doc(b.uid);
  await malformed.set({memberID:d.uid});

  await assert.rejects(()=>deleteMyAccount.run({data:{confirm:"DELETE"}}),e=>e.code==="unauthenticated");
  await assert.rejects(()=>deleteMyAccount.run({auth:caller(d.uid),data:{confirm:"NO"}}),e=>e.code==="invalid-argument");
  await assert.rejects(()=>deleteMyAccount.run({auth:{uid:d.uid,token:{auth_time:1}},data:{confirm:"DELETE"}}),e=>e.code==="failed-precondition");
  check((await auth.getUser(d.uid)).uid===d.uid,"callable refuses absent auth/confirmation and stale auth");

  const originalCollectionGroup=db.collectionGroup;
  db.collectionGroup=()=>({where:()=>({limit:()=>({get:async()=>{throw new Error("simulated missing collection-group index");}})})});
  try {
    await assert.rejects(()=>deleteMyAccount.run({auth:caller(d.uid),data:{confirm:"DELETE"}}),/simulated missing collection-group index/);
  } finally {
    db.collectionGroup=originalCollectionGroup;
  }
  check(!(await db.doc("accountDeletionLocks/"+d.uid).get()).exists &&
    (await member.get()).exists && (await solo.get()).exists &&
    (await score.get()).exists && (await pendingOther.get()).exists &&
    (await auth.getUser(d.uid)).uid===d.uid,"index-query failure aborts before any deletion");

  // An author collection-group index failure also occurs before locking.
  db.collectionGroup=(name)=>name==="gameResults" ?
    {where:()=>({select:()=>({limit:()=>({get:async()=>{throw Error("simulated missing author index")}})})})} :
    originalCollectionGroup.call(db,name);
  try {
    await assert.rejects(()=>deleteMyAccount.run({auth:caller(d.uid),data:{confirm:"DELETE"}}),/simulated missing author index/);
  } finally { db.collectionGroup=originalCollectionGroup; }
  check(!(await db.doc("accountDeletionLocks/"+d.uid).get()).exists &&
    (await historical.get()).get("createdBy")===d.uid &&
    (await auth.getUser(d.uid)).uid===d.uid,"author index failure preserves account and data before lock");

  // Run actual approval concurrently with account deletion. Either approval
  // commits before the account lock (then the deletion removes it) or fails.
  const [cleanup, approval] = await Promise.allSettled([
    deleteMyAccount.run({auth:caller(d.uid),data:{confirm:"DELETE"}}),
    approveGameRecordMember.run({auth:caller(c.uid),data:{recordID:unrelated.id,targetUID:d.uid}}),
  ]);
  if (cleanup.status !== "fulfilled") throw cleanup.reason;
  if (approval.status === "rejected") {
    assert(["failed-precondition"].includes(approval.reason.code));
  }
  check(cleanup.value.ok===true,"actual callable handler");
  check(!(await unrelated.get()).get("memberIDs").includes(d.uid),
    "concurrent approval never leaves deleted UID in unrelated membership");
  check(!(await solo.get()).exists && !(await player.get()).exists &&
    !(await result.get()).exists && !(await round.get()).exists && !(await score.get()).exists,
  "sole-owner record and child data removed");
  check(!(await member.get()).exists,"members document removed");
  check(!(await db.doc(`subscriptionEntitlements/${d.uid}`).get()).exists &&
    (await db.doc(`subscriptionEntitlements/${c.uid}`).get()).exists,
    "only deleted account active entitlement removed; peer retained");
  check(!(await ownImage.exists())[0] && (await otherImage.exists())[0],
    "actual Storage removes only authenticated UID image despite forged profile metadata");
  check((await db.doc("accountDeletionLocks/"+d.uid).get()).get("completed") === true,
    "account tombstone retained");
  check((await db.doc("recordDeletionLocks/"+solo.id).get()).get("completed") === true,
    "record tombstone retained");
  await assert.rejects(()=>auth.getUser(d.uid),e=>e.code==="auth/user-not-found");
  check(true,"Auth account removed");
  const own=(await owned.get()).data(), g=(await guest.get()).data();
  check(own.createdBy===c.uid && own.memberIDs.join()===c.uid,"shared owner transferred");
  check(g.createdBy===c.uid && g.memberIDs.join()===c.uid,"shared guest removed");
  check((await unrelated.get()).data().title==="Unrelated" &&
    (await auth.getUser(c.uid)).uid===c.uid && (await auth.getUser(b.uid)).uid===b.uid,
  "other account and unrelated record preserved");
  check(!(await pending.get()).exists,"deleted sole record pending requests removed");
  check(!(await pendingOther.get()).exists,"deleted user request removed");
  check((await retainedPending.get()).exists && (await retainedSharedPending.get()).exists,
  "other applicants in retained records preserved");
  check((await malformed.get()).exists,"mismatched document ID guarded");
  const h=(await historical.get()).data(),hr=(await historicalRound.get()).data();
  check(!("createdBy" in h)&&h.title==="Earlier authored score"&&h.updatedAt.toMillis()===100000 &&
    !("createdBy" in hr)&&hr.roundNumber===1&&hr.updatedAt.toMillis()===200000 &&
    h.basePoints===25000&&h.rate===0&&h.playerIDs.join()==="p"&&
    (await historicalScore.get()).get("points")===320,
    "author UID scrub preserves title, former-group score, conditions and timestamps");
  check((await peerResult.get()).get("createdBy")===c.uid &&
    (await peerRound.get()).get("createdBy")===c.uid,
    "other authors remain untouched");
  check((await peerResult.get()).get("title")==="Peer"&&
    (await legacy.get()).get("title")==="Legacy unproven author"&&
    (await legacy.get()).get("basePoints")===25000,
    "peer and legacy title preserved without inferred authorship");

}
run().catch(e=>{
  console.error("STOP",e.code||e.name);
  failed=true;
}).finally(async()=>{
  for (const ref of refs) {
    await db.recursiveDelete(ref);
    await db.doc("recordDeletionLocks/"+ref.id).delete();
  }
  for (const file of files) await file.delete({ignoreNotFound:true});
  for (const ref of memberRefs) await ref.delete();
  for (const user of users) {
    await db.doc("accountDeletionLocks/"+user.uid).delete();
    await db.doc("subscriptionEntitlements/"+user.uid).delete();
    try { await auth.deleteUser(user.uid); }
    catch(e) { if(e.code!=="auth/user-not-found") throw e; }
  }
  process.exitCode=failed?1:0;
});
