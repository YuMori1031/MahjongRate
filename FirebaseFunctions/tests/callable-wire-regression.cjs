//
//  callable-wire-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

const paidData=uid=>({schemaVersion:1,uid,status:"active",verifiedAt:new Date(Date.now()-1000),validUntil:new Date(Date.now()+3600000)});
// Real Firebase SDK -> HTTP Functions emulator -> Auth/Firestore/Storage emulators.
// Isolated synthetic credentials remain in process only; no cloud login.
const assert=require("node:assert/strict");
const {randomUUID,randomBytes}=require("node:crypto");
const {initializeApp:adminInit}=require("firebase-admin/app");
const {getAuth:adminAuth}=require("firebase-admin/auth");
const {getFirestore:adminDb}=require("firebase-admin/firestore");
const {initializeApp,deleteApp}=require("firebase/app");
const {getAuth,connectAuthEmulator,signInWithEmailAndPassword}=require("firebase/auth");
const {getFirestore,connectFirestoreEmulator,doc,getDoc,collection,query,where,getDocs}=require("firebase/firestore");
const {getFunctions,connectFunctionsEmulator,httpsCallable}=require("firebase/functions");
const p="demo-mahjongrate-subscription";
if(process.env.GCLOUD_PROJECT!==p || process.env.FIRESTORE_EMULATOR_HOST!=="127.0.0.1:18080" ||
   process.env.FIREBASE_AUTH_EMULATOR_HOST!=="127.0.0.1:19099" ||
   process.env.FIREBASE_STORAGE_EMULATOR_HOST!=="127.0.0.1:19199") throw Error("Loopback demo required");
const admin=adminInit({projectId:p,storageBucket:p+".appspot.com"});
const auth=adminAuth(admin),db=adminDb(admin),users=[],apps=[],refs=[];
const fixture=randomUUID();let n=0;
const check=(v,label)=>{assert(v,label);console.log("PASS",++n,label)};
const deny=async(fn,code,label)=>{await assert.rejects(fn,e=>e.code===code);console.log("PASS",++n,label)};
async function client(label,verified=true){
 const password=randomBytes(24).toString("base64url");
 const email=`${label}-${fixture}@example.invalid`;
 const user=await auth.createUser({email,password,emailVerified:verified});
 users.push(user);
 const member=db.doc(`members/${user.uid}`);refs.push(member);
 await member.set({name:label,email});
 const app=initializeApp({projectId:p,apiKey:"fake-api-key",authDomain:p+".firebaseapp.com"},"wire-"+label);
 apps.push(app);
 const a=getAuth(app);connectAuthEmulator(a,"http://127.0.0.1:19099",{disableWarnings:true});
 const store=getFirestore(app);connectFirestoreEmulator(store,"127.0.0.1",18080);
 const functions=getFunctions(app,"asia-northeast2");connectFunctionsEmulator(functions,"127.0.0.1",15001);
 await signInWithEmailAndPassword(a,email,password);
 return {uid:user.uid,a,store,call:async(name,data)=>(await httpsCallable(functions,name)(data)).data};
}
async function run(){
 const a=await client("wireA"),b=await client("wireB"),c=await client("wireC",false);
 const entitlement=db.doc(`subscriptionEntitlements/${a.uid}`);refs.push(entitlement);await entitlement.set(paidData(a.uid));
 const args={title:"Wire synthetic record",description:"QA",date:Date.now(),requestID:randomUUID()};
 await deny(()=>c.call("createGameRecord",args),"functions/unauthenticated","unverified actual SDK callable rejected");
 const out=await a.call("createGameRecord",args);
 const id=out.id, rr=db.doc(`gameRecords/${id}`);refs.push(rr);
 const record=(await rr.get()).data();refs.push(db.doc(`inviteCodeReservations/${record.inviteCode}`));
 const recordPath=`gameRecords/${id}`;
 check(out.ok&&record.createdBy===a.uid,"verified Auth token + HTTP callable creates record");
 const mine=await getDocs(query(collection(a.store,"gameRecords"),where("memberIDs","array-contains",a.uid)));
 check(mine.docs.some(r=>r.id===id),"actual member query sees created record");
 await deny(()=>getDoc(doc(b.store,recordPath)),"permission-denied","outsider SDK read rejected");
 await b.call("requestGameRecordJoin",{code:record.inviteCode});
 await deny(()=>getDoc(doc(b.store,recordPath)),"permission-denied","pending applicant SDK read rejected");
 const before=await a.call("getGameRecordMemberProfiles",{recordID:id});
 check(before.profiles.some(x=>x.id===b.uid)&&before.profiles.every(x=>!("email" in x)),"owner HTTP profile response scoped/no email");
 await deny(()=>b.call("getGameRecordMemberProfiles",{recordID:id}),"functions/permission-denied","pending applicant cannot get profiles");
 await a.call("approveGameRecordMember",{recordID:id,targetUID:b.uid});
 check((await getDoc(doc(b.store,recordPath))).exists(),"approved member SDK read permitted");
 const after=await b.call("getGameRecordMemberProfiles",{recordID:id});
 check(after.profiles.length===2&&after.profiles.every(x=>!("email" in x)),"approved member HTTP scoped profiles");
 const jpg=Buffer.from([0xff,0xd8,0xff,0xe0,0,2,0xff,0xd9]).toString("base64");
 const upload=await a.call("getGameRecordMemberProfiles",{operation:"updateOwnImage",imageBase64:jpg});
 check(upload.ok&&upload.iconPath===`profileImages/${a.uid}.jpg`,"verified real HTTP image upload ordinary account");
 const image=await b.call("getGameRecordMemberProfiles",{recordID:id,memberID:a.uid});
 check(image.imageBase64===jpg&&image.contentType==="image/jpeg","approved member real HTTP image data no token");
 await deny(()=>c.call("getGameRecordMemberProfiles",{recordID:id,memberID:a.uid}),"functions/unauthenticated","unverified real HTTP image read denied");
 const removed=await a.call("getGameRecordMemberProfiles",{operation:"deleteOwnImage"});
 check(removed.ok&&Object.keys(await b.call("getGameRecordMemberProfiles",{recordID:id,memberID:a.uid})).length===0,"verified real HTTP image delete and shared read absent");

 await a.call("leaveGameRecord",{recordID:id});
 const remaining=(await rr.get()).data();
 check(remaining.createdBy===b.uid&&remaining.memberIDs.join()===b.uid,"owner HTTP exit transfers ownership");
 await deny(()=>getDoc(doc(a.store,recordPath)),"permission-denied","prior member SDK read revoked");
 await b.call("leaveGameRecord",{recordID:id});
 check(!(await rr.get()).exists,"last HTTP leave deletes record");
 refs.push(db.doc(`recordDeletionLocks/${id}`));
 const accountLock=db.doc(`accountDeletionLocks/${b.uid}`);refs.push(accountLock);
 const deletion=await b.call("deleteMyAccount",{confirm:"DELETE"});
 await assert.rejects(()=>auth.getUser(b.uid),e=>e.code==="auth/user-not-found");
 check(deletion.ok && !(await db.doc(`members/${b.uid}`).get()).exists
    && (await accountLock.get()).get("completed")===true,
    "actual authenticated HTTP account deletion removes only its Auth and profile");
 check((await auth.getUser(a.uid)).uid===a.uid &&
    (await db.doc(`members/${a.uid}`).get()).exists,
    "other synthetic user and profile preserved after account deletion");
 console.log("TOTAL",n);
}
run().catch(e=>{console.error("FAIL",e.code||e.name,e.message);process.exitCode=1}).finally(async()=>{
 for(const app of apps) await deleteApp(app);
 for(const r of refs) await db.recursiveDelete(r);
 for(const u of users){
  await db.doc(`inviteAttempts/${u.uid}`).delete();
  try { await auth.deleteUser(u.uid); }
  catch(e){ if(e.code!=="auth/user-not-found") throw e; }
 }
});
