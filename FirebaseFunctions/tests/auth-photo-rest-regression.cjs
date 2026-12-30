//
//  auth-photo-rest-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Run only with demo Auth emulator; no real credentials or network endpoints.
// Execute the actual Swift helper via stdin, never expose the synthetic ID token.
const assert=require("node:assert/strict");
const {randomBytes,randomUUID}=require("node:crypto");
const {spawnSync}=require("node:child_process");
const {initializeApp}=require("firebase-admin/app");
const {getAuth}=require("firebase-admin/auth");
if(process.env.GCLOUD_PROJECT!=="demo-mahjongrate-final-strict"||
 process.env.FIREBASE_AUTH_EMULATOR_HOST!=="127.0.0.1:19099"||
 !process.env.PHOTO_REST_QA_EXECUTABLE) throw Error("Loopback demo + Swift executable required");
initializeApp({projectId:process.env.GCLOUD_PROJECT});
const auth=getAuth(), users=[];
const photoURL="https://example.invalid/synthetic-photo.jpg";
const api="http://127.0.0.1:19099/identitytoolkit.googleapis.com/v1/accounts:";
const post=async(method,body)=>{
 const out=await fetch(api+method+"?key=fake-api-key",{method:"POST",
 headers:{"Content-Type":"application/json"},body:JSON.stringify(body)});
 assert(out.ok,"local Auth API status "+out.status);
 return out.json();
};
let n=0;function check(value,label){assert(value,label);console.log("PASS",++n,label);}
async function run(){
 const password=randomBytes(32).toString("base64url");
 const email="photo-"+randomUUID()+"@example.invalid";
 const local=await auth.createUser({email,password,emailVerified:true,displayName:"Synthetic",photoURL});users.push(local);
 const other=await auth.createUser({email:"other-"+randomUUID()+"@example.invalid",emailVerified:true,displayName:"Other",photoURL});users.push(other);
 const login=await post("signInWithPassword",{email,password,returnSecureToken:true});
 // Reproduce the exact nil-field omission behavior of installed Firebase iOS SDK.
 await post("update",{idToken:login.idToken,returnSecureToken:false});
 check((await auth.getUser(local.uid)).photoURL===photoURL,"omitting photoUrl preserves server photoURL (SDK nil serialization defect)");
 const go=()=>spawnSync(process.env.PHOTO_REST_QA_EXECUTABLE,[],{input:JSON.stringify({idToken:login.idToken,uid:local.uid}),encoding:"utf8",timeout:15000});
 let x=go();check(x.status===0 && x.stdout.includes("PASS Swift REST helper"),"actual Swift helper explicit PHOTO_URL deletion acknowledged");
 const updated=await auth.getUser(local.uid);
 check(!updated.photoURL && updated.displayName==="Synthetic" && updated.email===email,"independent Admin read verifies photoURL gone, other attributes unchanged");
 x=go();check(x.status===0,"same deletion safe on retry");
 check((await auth.getUser(other.uid)).photoURL===photoURL,"other user's photo unchanged");
 const rejected=spawnSync(process.env.PHOTO_REST_QA_EXECUTABLE,[],{input:JSON.stringify({idToken:"invalid-token",uid:local.uid}),encoding:"utf8",timeout:15000});
 check(rejected.status===1,"invalid token rejected; no fake success");
 console.log("TOTAL",n);
}
run().catch(e=>{console.error("FAIL",e.code||e.name,e.message);process.exitCode=1}).finally(async()=>{for(const user of users) await auth.deleteUser(user.uid);});
