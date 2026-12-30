//
//  record-access-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

const paidData=uid=>({schemaVersion:1,uid,status:"active",verifiedAt:new Date(Date.now()-1000),validUntil:new Date(Date.now()+3600000)});
// npm run build && node tests/record-access-regression.cjs
// Uses actual callable handlers, Firebase Admin SDK and dedicated loopback demo emulators.
const assert=require("node:assert/strict");
const {randomUUID}=require("node:crypto");
const {initializeApp}=require("firebase-admin/app");
const {getAuth}=require("firebase-admin/auth");
const {getFirestore}=require("firebase-admin/firestore");
if(process.env.GCLOUD_PROJECT!=="demo-mahjongrate-subscription" ||
 process.env.FIRESTORE_EMULATOR_HOST!=="127.0.0.1:18080" ||
 process.env.FIREBASE_AUTH_EMULATOR_HOST!=="127.0.0.1:19099") throw Error("Local demo required");
initializeApp({projectId:process.env.GCLOUD_PROJECT,storageBucket:`${process.env.GCLOUD_PROJECT}.appspot.com`});
const {createGameRecord,requestGameRecordJoin,getGameRecordMemberProfiles}=require("../lib/callable/recordAccess");
const {approveGameRecordMember}=require("../lib/callable/recordMembership");
const db=getFirestore(), auth=getAuth();
const users=[], refs=[], uid=randomUUID(); let n=0;
const check=(ok,label)=>{assert(ok,label);console.log("PASS",++n,label)};
const req=(user,data,verified=true)=>({data,auth:{uid:user.uid,token:{email_verified:verified}}});
const reject=async (fn,code,label)=>{await assert.rejects(fn,e=>e.code===code);console.log("PASS",++n,label)};
async function run(){
 for (const who of ["a","b","c","d"]) {
  const u=await auth.createUser({email:`${who}-${uid}@example.invalid`,emailVerified:true});
  users.push(u);
  const m=db.doc(`members/${u.uid}`);refs.push(m);
  await m.set({name:who,email:`${who}-${uid}@example.invalid`,iconURL:"https://example.invalid/untrusted"});
 }
 const [a,b,c,d]=users;
 const entitlement=db.doc(`subscriptionEntitlements/${a.uid}`);refs.push(entitlement);await entitlement.set(paidData(a.uid));
 const args={title:"Scoped record",description:"Synthetic",date:Date.now(),requestID:randomUUID()};
 await reject(()=>createGameRecord.run({data:args}),"unauthenticated","anonymous create rejected");
 await reject(()=>createGameRecord.run(req(a,args,false)),"unauthenticated","unverified create rejected");
 const created=await createGameRecord.run(req(a,args)); const ref=db.doc(`gameRecords/${created.id}`); refs.push(ref);
 const data=(await ref.get()).data();
 refs.push(db.doc(`inviteCodeReservations/${data.inviteCode}`));
 check(created.ok && data.createdBy===a.uid && data.memberIDs.join()===a.uid && data.inviteCode.length===8,"authenticated creation and server invitation");
 const same=await createGameRecord.run(req(a,args));
 check(same.id===created.id,"same create request idempotent");
 const ownerResult=await getGameRecordMemberProfiles.run(req(a,{recordID:created.id}));
 check(ownerResult.profiles.length===1 && ownerResult.profiles[0].id===a.uid
   && !("email" in ownerResult.profiles[0]) && !("iconURL" in ownerResult.profiles[0]),"profiles omit private emails and unsafe URLs");
 await reject(()=>getGameRecordMemberProfiles.run(req(b,{recordID:created.id})),"permission-denied","outsider cannot fetch owner profile");
 const join=await requestGameRecordJoin.run(req(b,{code:data.inviteCode}));
 const pending=ref.collection("pendingMembers").doc(b.uid);
 check(join.ok && Object.keys(join).join()==="ok" && (await pending.get()).exists
   && !(await ref.get()).data().memberIDs.includes(b.uid),"join returns no record body and creates pending");
 const requestTime=(await pending.get()).get("requestedAt");
 await requestGameRecordJoin.run(req(b,{code:data.inviteCode}));
 check((await pending.get()).get("requestedAt").isEqual(requestTime),"duplicate pending request idempotent");
 await reject(()=>getGameRecordMemberProfiles.run(req(b,{recordID:created.id})),"permission-denied","pending applicant cannot get profiles");
 const ownPending=await getGameRecordMemberProfiles.run(req(a,{recordID:created.id}));
 check(ownPending.profiles.some(p=>p.id===b.uid)&&ownPending.profiles.every(p=>!("email" in p)),"owner gets pending names, no emails");
 await approveGameRecordMember.run(req(a,{recordID:created.id,targetUID:b.uid}));
 const approved=await getGameRecordMemberProfiles.run(req(b,{recordID:created.id}));
 check(approved.profiles.length===2&&approved.profiles.some(p=>p.id===a.uid),"approved member gets scoped profiles");
 await requestGameRecordJoin.run(req(c,{code:data.inviteCode}));
 const approvedPending=await getGameRecordMemberProfiles.run(req(b,{recordID:created.id}));
 check(!approvedPending.profiles.some(p=>p.id===c.uid),"non-admin cannot read pending applicant profile");
 const duplicate=db.doc(`gameRecords/duplicate-${uid}`);refs.push(duplicate);
 await duplicate.set({title:"Legacy duplicate",createdBy:d.uid,memberIDs:[d.uid],inviteCode:data.inviteCode});
 await reject(()=>requestGameRecordJoin.run(req(d,{code:data.inviteCode})),"not-found","duplicate legacy code fails closed");
 await duplicate.delete();
 const lock=db.doc(`accountDeletionLocks/${d.uid}`);refs.push(lock);await lock.set({createdAt:new Date()});
 await reject(()=>createGameRecord.run(req(d,{...args,requestID:randomUUID()})),"failed-precondition","deleting user cannot create");
 await reject(()=>requestGameRecordJoin.run(req(d,{code:data.inviteCode})),"failed-precondition","deleting user cannot join");
 await reject(()=>getGameRecordMemberProfiles.run(req(d,{recordID:created.id})),"permission-denied","deleting user cannot view profiles");
 await ref.update({deletingBy:a.uid});
 await reject(()=>requestGameRecordJoin.run(req(c,{code:data.inviteCode})),"not-found","cannot join a deleting record");
 await reject(()=>getGameRecordMemberProfiles.run(req(a,{recordID:created.id})),"permission-denied","deleting record does not return profile data");
 const rate=db.doc(`inviteAttempts/${c.uid}`);refs.push(rate);await rate.set({start:Date.now(),count:30});
 await reject(()=>requestGameRecordJoin.run(req(c,{code:data.inviteCode})),"resource-exhausted","invite lookup rate limited per account");
 console.log("TOTAL",n);
}
run().catch(e=>{console.error("FAIL",e.code||e.name,e.message);process.exitCode=1}).finally(async()=>{
 for(const r of refs) await db.recursiveDelete(r);
 for(const u of users){await db.doc(`inviteAttempts/${u.uid}`).delete();await auth.deleteUser(u.uid);}
});
