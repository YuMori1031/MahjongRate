//
//  apple-notification-wire-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Official localhost demo only. Direct store tests use synthetic fixtures;
// HTTP requests target the real production-wired handler with no Apple config.
const assert=require("node:assert/strict");
const {createHash,randomUUID}=require("node:crypto");
const p=process.env.GCLOUD_PROJECT;
if(p!=="demo-mahjongrate-subscription" || process.env.FIRESTORE_EMULATOR_HOST!=="127.0.0.1:18080" ||
   process.env.FUNCTIONS_EMULATOR_HOST!=="127.0.0.1:15001" ||
   process.env.MAHJONG_APPLE_SUBSCRIPTION_ENABLED==="true")throw Error("Explicit config-disabled loopback demo only");
const {initializeApp,deleteApp}=require("firebase-admin/app");
const {getFirestore,Timestamp}=require("firebase-admin/firestore");
const {claimNotification,completeNotification,releaseNotification}=require("../lib/subscriptions/notificationEventStore");
const {processAppleNotification}=require("../lib/subscriptions/notificationPolicy");
const app=initializeApp({projectId:p});const db=getFirestore(app);
const events=db.collection("subscriptionNotificationEvents");
const fixtureKeys=[];const makeKey=()=>{const k=createHash("sha256").update(randomUUID()).digest("hex");fixtureKeys.push(k);return k;};
let n=0;const ok=label=>console.log(`PASS ${++n} ${label}`);
const endpoint=`http://127.0.0.1:15001/${p}/asia-northeast2/appleNotificationV2`;
async function http(method,body,contentType="application/json"){
 const res=await fetch(endpoint,{method,headers:{"Content-Type":contentType},...(body===undefined?{}:{body})});
 await res.arrayBuffer();return res.status;
}
const countPaths=["subscriptionNotificationEvents","subscriptionEntitlements","subscriptionTransactionOwners", "subscriptionStates", "subscriptionAccountTokens", "subscriptionTokenOwners"];
async function counts(){const values=await Promise.all(countPaths.map(async x=>(await db.collection(x).count().get()).data().count));
 return [...values,(await db.collectionGroup("chains").count().get()).data().count];}
(async()=>{
 const before=await counts();
 assert.equal(await http("GET"),405);ok("real HTTP non-POST denied");
 assert.equal(await http("POST","synthetic","text/plain"),415);ok("real HTTP non-JSON denied");
 assert.equal(await http("POST",JSON.stringify({signedPayload:"bad"})),400);ok("real HTTP malformed JWS denied");
 assert.equal(await http("POST",JSON.stringify({signedPayload:"a.b.c",originalTransactionId:"123"})),400);ok("real HTTP extra unsigned metadata denied");
 assert.equal(await http("POST",JSON.stringify({signedPayload:"a".repeat(270000)+".b.c"})),400);ok("real HTTP oversized input denied");
 assert.equal(await http("POST",JSON.stringify({signedPayload:"synthetic.fake.signature"})),503);ok("real official endpoint missing config rejects without Apple API");
 assert.deepEqual(await counts(),before);ok("all private grant/dedup counts unchanged after denied HTTP");

 const k=makeKey();const [a,b]=[randomUUID(),randomUUID()];
 const claims=await Promise.all([claimNotification(k,a),claimNotification(k,b)]);
 assert.deepEqual([...claims].sort(),["acquired","busy"]);ok("real Firestore concurrent lease single winner");
 const winner=claims[0]==="acquired"?a:b;const loser=winner===a?b:a;
 await releaseNotification(k,loser);assert.equal((await events.doc(k).get()).get("leaseToken"),winner);ok("other attempt cannot release real lease");
 await assert.rejects(()=>completeNotification(k,loser));ok("other attempt cannot complete real lease");
 await completeNotification(k,winner);assert.equal(await claimNotification(k,randomUUID()),"complete");ok("real completion marker dedups retries");
 await releaseNotification(k,winner);assert.equal((await events.doc(k).get()).get("state"),"complete");ok("completed marker cannot be released");
 const stale=makeKey();await events.doc(stale).set({state:"processing",leaseToken:randomUUID(),leaseUntil:Timestamp.fromMillis(Date.now()-1000)});
 const retry=randomUUID();assert.equal(await claimNotification(stale,retry),"acquired");
 assert.equal((await events.doc(stale).get()).get("leaseToken"),retry);ok("expired real lease reclaimed");
 const corrupt=makeKey();await events.doc(corrupt).set({state:"complete"});
 assert.equal(await claimNotification(corrupt,randomUUID()),"busy");ok("malformed completion marker fails closed");
 // Direct policy call with real transaction store and synthetic verifier in
 // this test only. The actual HTTP route has no mechanism to select this fake.
 const uuid=randomUUID();const policyKey=createHash("sha256").update("Sandbox:"+uuid).digest("hex");fixtureKeys.push(policyKey);
 let reconciles=0,fail=true;const event={notificationUUID:uuid,notificationType:"DID_RENEW",environment:"Sandbox",originalTransactionId:"12345678"};
 const deps={verify:async()=>event,reconcile:async()=>{reconciles++;if(fail)throw Error("synthetic temporary offline");},
  claim:claimNotification,complete:completeNotification,release:releaseNotification};
 assert.equal(await processAppleNotification("POST",{signedPayload:"a.b.c"},deps),503);
 assert(!(await events.doc(policyKey).get()).exists);ok("synthetic offline reconciliation releases actual durable lease");
 fail=false;assert.equal(await processAppleNotification("POST",{signedPayload:"a.b.c"},deps),200);
 assert.equal(await processAppleNotification("POST",{signedPayload:"a.b.c"},deps),200);
 assert.equal(reconciles,2);ok("actual durable retry completes then dedups lost ACK");
 console.log(`TOTAL ${n}`);
})().finally(async()=>{
 for(const key of fixtureKeys)await events.doc(key).delete();
 await db.terminate();await deleteApp(app);
}).catch(e=>{console.error("Synthetic notification wire failure",e.code||e.message);process.exitCode=1;});
