//
//  unverified-signup-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Synthetic only; this test advances the scheduler clock beyond the 1h cutoff.
const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {initializeApp} = require("firebase-admin/app");
const {getAuth} = require("firebase-admin/auth");
const {getFirestore} = require("firebase-admin/firestore");
const {getStorage} = require("firebase-admin/storage");
const {sweepUnverifiedUsers} = require("../lib/scheduled/deleteUnverifiedUsers");
const projectId = process.env.GCLOUD_PROJECT;
if (projectId !== "demo-mahjongrate-final-strict" ||
    process.env.FIREBASE_AUTH_EMULATOR_HOST !== "127.0.0.1:19099" ||
    process.env.FIRESTORE_EMULATOR_HOST !== "127.0.0.1:18080" ||
    process.env.FIREBASE_STORAGE_EMULATOR_HOST !== "127.0.0.1:19199") {
  throw new Error("Dedicated loopback demo only");
}
initializeApp({projectId, storageBucket: `${projectId}.appspot.com`});
const auth = getAuth();
const db = getFirestore();
const bucket = getStorage().bucket();
const id = randomUUID();
const users = [];
const refs = [];
const files = [];
let passes = 0;
const ok = (condition, label) => {assert(condition, label);console.log(`PASS ${++passes} ${label}`);};
const staleNow = Date.now() + 2 * 60 * 60 * 1000;
async function create(label, opts={}) {
  const u = await auth.createUser({email:`${label}-${id}@example.invalid`,
    password:"synthetic-fixture-not-a-real-password", ...opts});
  users.push(u.uid);
  return u;
}
async function exists(uid) {
  try {await auth.getUser(uid);return true;}
  catch(e) {if(e.code === "auth/user-not-found") return false;throw e;}
}
async function set(path,data) {const ref=db.doc(path);refs.push(ref);await ref.set(data);}
function one(candidate, overrides={}) {
  return {listUsers:async()=>({users:[candidate]}),
    getUser:auth.getUser.bind(auth),deleteUser:auth.deleteUser.bind(auth),...overrides};
}
async function run() {
  // Full listUsers scan requires a fresh project. The explicit shared-test mode
  // only supplies the exact real fixture users to the candidate-page interface.
  const scoped = process.argv.includes("--scoped-fixtures");
  if (!scoped) assert.equal((await auth.listUsers(1)).users.length,0);
  const clean = await create("clean");
  const verified = await create("verified",{emailVerified:true});
  const disabled = await create("disabled",{disabled:true});
  const phone = await auth.createUser({phoneNumber:"+16505550123"}); users.push(phone.uid);
  const profile = await create("profile"); await set(`members/${profile.uid}`,{name:"synthetic"});
  const owner = await create("owner"); await set(`gameRecords/${id}-owner`,{createdBy:owner.uid,memberIDs:[]});
  const member = await create("member"); await set(`gameRecords/${id}-member`,{createdBy:verified.uid,memberIDs:[member.uid]});
  const pending = await create("pending"); await set(`gameRecords/${id}-owner/pendingMembers/${pending.uid}`,{memberID:pending.uid});
  const qa = await create("qa"); await set(`reviewQAAccounts/${qa.uid}`,{});
  const lock = await create("lock"); await set(`accountDeletionLocks/${lock.uid}`,{completed:false});
  const lease = await create("lease"); await set(`profileImageUploadLocks/${lease.uid}`,{expiresAt:Date.now()});
  const attempts = await create("attempts"); await set(`inviteAttempts/${attempts.uid}`,{count:1});
  const image = await create("image"); const file=bucket.file(`profileImages/${image.uid}.png`);files.push(file);
  await file.save(Buffer.from([1,2,3]),{contentType:"image/png"});
  const deleting = await create("deleting"); await set(`gameRecords/${id}-deleting`,{createdBy:verified.uid,memberIDs:[verified.uid],deletingBy:deleting.uid});
  const markerClaim = await create("claim"); await auth.setCustomUserClaims(markerClaim.uid,{reviewQA:true});

  const source = scoped ? {
    listUsers: async()=>({users:await Promise.all(users.map(uid=>auth.getUser(uid)))}),
    getUser:auth.getUser.bind(auth),deleteUser:auth.deleteUser.bind(auth),
  } : auth;
  const fresh = await sweepUnverifiedUsers(Date.now(),source,db,bucket);
  ok(fresh.deleted===0 && fresh.candidates===0,"under 1h not deleted");
  const sweep = await sweepUnverifiedUsers(staleNow,source,db,bucket);
  ok(sweep.deleted===1 && sweep.failed===0,"sweep deletes just one clean stale password signup");
  ok(!(await exists(clean.uid)),"clean stale Auth removed");
  for(const [u,label] of [[verified,"verified"],[disabled,"disabled"],[phone,"nonpassword"],
    [profile,"profile"],[owner,"owner-only reference"],[member,"membership"],[pending,"pending request"],
    [qa,"QA marker"],[lock,"deletion lock"],[lease,"image upload lease"],[attempts,"invite attempt"],[image,"image"],[deleting,"deleting record"],
    [markerClaim,"QA claim"]]) ok(await exists(u.uid),`${label} preserved`);
  ok((await db.doc(`members/${profile.uid}`).get()).exists && (await file.exists())[0],"related documents/image unchanged");

  const verifiedRace=await create("verified-race"); let reads=0;
  const race=await sweepUnverifiedUsers(staleNow,one(verifiedRace,{getUser:async uid=>{
    if(++reads===2) await auth.updateUser(uid,{emailVerified:true});
    return auth.getUser(uid);
  }}),db,bucket);
  ok(race.retained===1 && race.deleted===0 && await exists(verifiedRace.uid),"latest auth verification after data checks prevents stale deletion");
  const disabledRace=await create("disabled-race"); reads=0;
  const race2=await sweepUnverifiedUsers(staleNow,one(disabledRace,{getUser:async uid=>{
    if(++reads===2) await auth.updateUser(uid,{disabled:true});
    return auth.getUser(uid);
  }}),db,bucket);
  ok(race2.retained===1 && race2.deleted===0 && await exists(disabledRace.uid),"latest disabled state prevents stale deletion");
  const failed=await create("failed");
  const unavailable={collection:db.collection.bind(db),collectionGroup(){throw new Error("synthetic outage");}};
  const fail=await sweepUnverifiedUsers(staleNow,one(failed),unavailable,bucket);
  ok(fail.failed===1 && fail.deleted===0 && await exists(failed.uid),"query failure fail-closed");
  const failStorage=await sweepUnverifiedUsers(staleNow,one(failed),db,{file(){return{exists(){throw Error("synthetic outage");}};}});
  ok(failStorage.failed===1 && await exists(failed.uid),"storage existence failure fail-closed");
  const failedAuth=await sweepUnverifiedUsers(staleNow,one(failed,{getUser:async()=>{throw Error("synthetic outage");}}),db,bucket);
  ok(failedAuth.failed===1 && await exists(failed.uid),"Auth read failure fail-closed");
  const failDelete=await sweepUnverifiedUsers(staleNow,one(failed,{deleteUser:async()=>{throw Error("synthetic outage");}}),db,bucket);
  ok(failDelete.failed===1 && await exists(failed.uid),"Auth delete failure not success");
  const retry=await sweepUnverifiedUsers(staleNow,one(failed),db,bucket);
  ok(retry.deleted===1 && !(await exists(failed.uid)),"healthy retry deletes only clean candidate");
  await assert.rejects(()=>sweepUnverifiedUsers(staleNow,{listUsers:async()=>{throw Error("synthetic outage");}},db,bucket),/listing failed/);
  console.log(`PASS ${++passes} list failure not reported as success`);
  console.log(`PASS TOTAL ${passes}`);
}
run().finally(async()=>{
  await Promise.allSettled(files.map(f=>f.delete({ignoreNotFound:true})));
  for(const ref of refs.reverse()) await ref.delete();
  for(const uid of users){try{await auth.deleteUser(uid);}catch(e){if(e.code!=="auth/user-not-found")throw e;}}
}).catch(e=>{console.error("FAIL synthetic scheduler suite",e.message);process.exitCode=1;});
