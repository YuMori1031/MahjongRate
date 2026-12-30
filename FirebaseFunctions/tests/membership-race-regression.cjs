//
//  membership-race-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

const paidData=uid=>({schemaVersion:1,uid,status:"active",verifiedAt:new Date(Date.now()-1000),validUntil:new Date(Date.now()+3600000)});
// Run with explicit local demo emulator environment only, after TypeScript build.
const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {initializeApp} = require("firebase-admin/app");
const {getFirestore} = require("firebase-admin/firestore");
const {getAuth} = require("firebase-admin/auth");
const {leaveGameRecord, approveGameRecordMember, rejectGameRecordMember,
  removeGameRecordMember} = require("../lib/callable/recordMembership");
const projectId = process.env.GCLOUD_PROJECT;
if (projectId!=="demo-mahjongrate-subscription" ||
    !/^127\.0\.0\.1:\d+$/.test(process.env.FIRESTORE_EMULATOR_HOST || "") ||
    !/^127\.0\.0\.1:\d+$/.test(process.env.FIREBASE_AUTH_EMULATOR_HOST || "")) {
  throw new Error("Local demo emulators required");
}
initializeApp({projectId});
const db = getFirestore();
const auth = getAuth();
const seed=randomUUID(), users=[], refs=[];
const fixture = async (label, members) => {
  const ref=db.doc("gameRecords/qa-race-"+seed+"-"+label);
  refs.push(ref);
  await ref.set({createdBy:members[0], memberIDs:members, title:label});
  return ref;
};
const request = (uid, ref, targetUID) => ({
  auth:{uid, token:{email_verified:true, auth_time:Math.floor(Date.now()/1000)}},
  data:{recordID:ref.id,targetUID},
});
const pass = (title) => console.log("PASS "+title);
async function test() {
  for (const label of ["owner","member","other"]) {
    users.push(await auth.createUser({email:label+"-"+seed+"@example.invalid",emailVerified:true}));
  }
  const [a,b,c]=users.map(u=>u.uid);
  await db.doc(`subscriptionEntitlements/${a}`).set(paidData(a));
  const shared=await fixture("shared",[a,b]);
  const pending=shared.collection("pendingMembers").doc(c);
  await pending.set({memberID:c});
  await assert.rejects(()=>approveGameRecordMember.run(request(b, shared,c)),e=>e.code==="permission-denied");
  await assert.rejects(()=>removeGameRecordMember.run(request(c,shared,b)),e=>e.code==="permission-denied");
  await assert.rejects(()=>approveGameRecordMember.run({data:{recordID:shared.id,targetUID:c}}),e=>e.code==="unauthenticated");
  await assert.rejects(()=>approveGameRecordMember.run({...request(a,shared,c),auth:{uid:a,token:{email_verified:false}}}),e=>e.code==="unauthenticated");
  pass("unauthenticated/unverified/non-owner membership mutations denied");

  const targetLock=db.doc("accountDeletionLocks/"+c);
  await targetLock.set({completed:false});
  await assert.rejects(()=>approveGameRecordMember.run(request(a,shared,c)),e=>e.code==="failed-precondition");
  assert((await pending.get()).exists);
  assert(!(await shared.get()).get("memberIDs").includes(c));
  await targetLock.delete();
  pass("account deletion lock rejects pending approval without losing request");
  await approveGameRecordMember.run(request(a,shared,c));
  assert((await shared.get()).get("memberIDs").includes(c));
  assert(!(await pending.get()).exists);
  await removeGameRecordMember.run(request(a,shared,c));
  assert(!(await shared.get()).get("memberIDs").includes(c));
  await pending.set({memberID:c});
  await rejectGameRecordMember.run(request(a,shared,c));
  assert(!(await pending.get()).exists);
  pass("normal approval, removal, rejection intact");

  const score=shared.collection("gameResults").doc("missing-parent")
    .collection("gameRounds").doc("missing-parent").collection("scores").doc("p1");
  await score.set({points:350});
  // Both users leave concurrently. Exactly one final owner deletes the tree,
  // including descendants whose intermediate parents are missing.
  await Promise.all([leaveGameRecord.run(request(a,shared)),leaveGameRecord.run(request(b,shared))]);
  assert(!(await shared.get()).exists && !(await score.get()).exists);
  pass("simultaneous exits delete all descendants, including orphans");

  for (let i=0;i<4;i++) {
    const ref=await fixture("approve-v-leave"+i,[a]);
    const ask=ref.collection("pendingMembers").doc(b);
    const retained=ref.collection("players").doc("p1");
    await ask.set({memberID:b});
    await retained.set({name:"retain"});
    const outcomes=await Promise.allSettled([
      approveGameRecordMember.run(request(a,ref,b)),
      leaveGameRecord.run(request(a,ref)),
    ]);
    assert.equal(outcomes[1].status,"fulfilled");
    const current=await ref.get();
    if (current.exists) {
      assert.equal(outcomes[0].status,"fulfilled");
      assert.deepEqual(current.get("memberIDs"),[b]);
      assert.equal(current.get("createdBy"),b);
      assert((await retained.get()).exists);
    } else {
      assert.equal(outcomes[0].status,"rejected");
      assert(!(await retained.get()).exists && !(await ask.get()).exists);
    }
  }
  pass("four real concurrent approve/sole-exit interleavings preserve accepted member or reject");

  const interrupted=await fixture("interrupted",[a]);
  const item=interrupted.collection("players").doc("p1");
  await item.set({name:"fixture"});
  // Simulate a network/worker failure after Firestore lock transaction commits.
  const realDelete=db.recursiveDelete;
  db.recursiveDelete=async()=>{throw new Error("simulated worker interruption");};
  try {
    await assert.rejects(()=>leaveGameRecord.run(request(a,interrupted)),/simulated worker interruption/);
  } finally {db.recursiveDelete=realDelete;}
  const last=await interrupted.get();
  assert.equal(last.get("deletingBy"),a);
  assert((await item.get()).exists);
  const ask=interrupted.collection("pendingMembers").doc(b);
  await ask.set({memberID:b}); // Admin-only synthetic fixture, client writes denied by rules.
  await assert.rejects(()=>approveGameRecordMember.run(request(a,interrupted,b)),e=>e.code==="failed-precondition");
  await assert.rejects(()=>leaveGameRecord.run(request(b,interrupted)),e=>e.code==="permission-denied");
  await leaveGameRecord.run(request(a,interrupted));
  await leaveGameRecord.run(request(a,interrupted));
  assert(!(await interrupted.get()).exists && !(await item.get()).exists && !(await ask.get()).exists);
  pass("cleanup interruption preserves tombstone; retry completes; unrelated caller blocked");
}
test().catch(e=>{console.error("FAIL",e);process.exitCode=1;}).finally(async()=>{
  for (const ref of refs) {
    await db.recursiveDelete(ref);
    await db.doc("recordDeletionLocks/"+ref.id).delete();
  }
  for (const u of users) {
    await db.doc("accountDeletionLocks/"+u.uid).delete();
    await db.doc("subscriptionEntitlements/"+u.uid).delete();
    await auth.deleteUser(u.uid);
  }
});
