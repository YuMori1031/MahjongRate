//
//  verified-signup-wire-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Actual Auth + Firestore + Storage client SDK against localhost-only demo.
const assert=require("node:assert/strict");
const {randomUUID}=require("node:crypto");
const {initializeApp:adminApp}=require("firebase-admin/app");
const {getAuth:adminAuth}=require("firebase-admin/auth");
const {getFirestore:adminFirestore}=require("firebase-admin/firestore");
const {getStorage:adminStorage}=require("firebase-admin/storage");
const {initializeApp,deleteApp}=require("firebase/app");
const {getAuth,connectAuthEmulator,createUserWithEmailAndPassword,getIdToken,getIdTokenResult,signOut}=require("firebase/auth");
const {getFirestore,connectFirestoreEmulator,doc,setDoc,getDocFromServer,collection,getDocsFromServer,Timestamp}=require("firebase/firestore");
const {getStorage,connectStorageEmulator,ref,uploadBytes,getBytes,deleteObject}=require("firebase/storage");
const p=process.env.GCLOUD_PROJECT;
if(p!=="demo-mahjongrate-final-strict" || process.env.FIREBASE_AUTH_EMULATOR_HOST!=="127.0.0.1:19099" ||
  process.env.FIRESTORE_EMULATOR_HOST!=="127.0.0.1:18080" || process.env.FIREBASE_STORAGE_EMULATOR_HOST!=="127.0.0.1:19199") throw Error("Dedicated local demo only");
adminApp({projectId:p,storageBucket:`${p}.appspot.com`});
const admin=adminAuth(),adb=adminFirestore();
const app=initializeApp({projectId:p,apiKey:"demo-api-key",storageBucket:`${p}.appspot.com`});
const auth=getAuth(app);connectAuthEmulator(auth,"http://127.0.0.1:19099",{disableWarnings:true});
const db=getFirestore(app);connectFirestoreEmulator(db,"127.0.0.1",18080);
const storage=getStorage(app);connectStorageEmulator(storage,"127.0.0.1",19199);
const id=randomUUID();let n=0, uid; const records=[];
const ok=label=>console.log(`PASS ${++n} ${label}`);
const denied=async(label,fn)=>{await assert.rejects(fn,e=>["permission-denied","storage/unauthorized"].includes(e.code));ok(label);};
(async()=>{
 const credential=await createUserWithEmailAndPassword(auth,`wire-${id}@example.invalid`,"synthetic-wire-not-real-password");
 const user=credential.user;uid=user.uid;
 await getIdToken(user,true); assert.equal((await getIdTokenResult(user)).claims.email_verified,false);ok("actual signup token not verified; Auth exists");
 const profile=`members/${uid}`,rp=`gameRecords/${id}`,newRecord=`gameRecords/${id}-new`,result=`${rp}/gameResults/s`,round=`${result}/gameRounds/n`,score=`${round}/scores/player`;
 records.push(rp,newRecord);
 const record={createdBy:uid,memberIDs:[uid],title:"Synthetic fixture",date:Timestamp.now(),inviteCode:"ABCD1234"};
 // Old pre-existing membership (worst case) doesn't bypass the verified token gate.
 await adb.doc(rp).set({createdBy:uid,memberIDs:[uid],title:"Synthetic preexisting"});
 await adb.doc(result).set({title:"Score fixture"});
 await adb.doc(round).set({roundNumber:1});
 await denied("unverified profile create denied",()=>setDoc(doc(db,profile),{name:"Fixture",email:user.email}));
 await denied("unverified member list denied",()=>getDocsFromServer(collection(db,"members")));
 await denied("unverified record create denied",()=>setDoc(doc(db,newRecord),record));
 await denied("unverified record read denied",()=>getDocFromServer(doc(db,rp)));
 await denied("unverified score write denied despite old membership",()=>setDoc(doc(db,score),{gameRecordID:id,playerID:"player",points:250,isResting:false}));
 const image=ref(storage,`profileImages/${uid}.png`);
 await denied("unverified image upload denied",()=>uploadBytes(image,new Uint8Array([1,2,3]),{contentType:"image/png"}));
 assert(!(await adb.doc(profile).get()).exists && !(await adb.doc(newRecord).get()).exists && !(await adb.doc(score).get()).exists);ok("failed writes did not create app documents");
 // Admin only simulates completed mail link on demo; no actual email sending.
 await admin.updateUser(uid,{emailVerified:true});await user.reload();await getIdToken(user,true);
 assert.equal((await getIdTokenResult(user)).claims.email_verified,true);ok("same UID actual refreshed verified token");
 await setDoc(doc(db,profile),{name:"Fixture",email:user.email});ok("verified profile creation allowed");
 await denied("strict verified direct record create denied",()=>setDoc(doc(db,newRecord),record));
 await denied("strict verified legacy individual score write denied",()=>setDoc(doc(db,score),{gameRecordID:id,playerID:"player",points:250,isResting:false}));
 await adb.doc(score).set({gameRecordID:id,playerID:"player",points:250,isResting:false});
 assert.equal((await getDocFromServer(doc(db,score))).data().points,250);ok("verified score read matches");
 await denied("strict verified direct Storage upload denied",()=>uploadBytes(image,new Uint8Array([1,2,3]),{contentType:"image/png"}));
 const file=adminStorage().bucket().file(`profileImages/${uid}.png`);
 await file.save(Buffer.from([1,2,3]),{metadata:{contentType:"image/png"}});
 assert.equal(new Uint8Array(await getBytes(image)).length,3);ok("verified own Storage read allowed");
 await denied("strict verified direct Storage delete denied",()=>deleteObject(image));
 await file.delete({ignoreNotFound:true});
 console.log(`PASS TOTAL ${n}`);
})().finally(async()=>{
 for(const rp of records) await adb.recursiveDelete(adb.doc(rp));
 if(uid){await adb.doc(`members/${uid}`).delete();await admin.deleteUser(uid);}
 await signOut(auth);await deleteApp(app);await adb.terminate();
}).catch(e=>{console.error("FAIL verified signup wire",e.code||e.message);process.exitCode=1;});
