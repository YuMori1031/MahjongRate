//
//  review-subscription-scope-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const assert=require('node:assert/strict'),{randomUUID,randomInt}=require('node:crypto');
const {configuredAppleEnvironment,subscriptionDomainForIdentity,subscriptionCollection}=require('../lib/subscriptions/reviewSubscriptionScope');
let n=0;const pass=s=>console.log('PASS',++n,s);
const scope=(p,e,t,l,m)=>subscriptionDomainForIdentity(p,e,t,l,m);
const env=(d,p,e,v,r)=>configuredAppleEnvironment(d,p,e,v,r);
assert.equal(env('ordinary','mahjongrate',true,'Production',true),'Production');pass('ordinary production fixed Production');
assert.equal(env('ordinary','mahjongrate',true,'Sandbox',true),undefined);pass('ordinary production cannot select Sandbox');
assert.equal(env('review','mahjongrate',false,'Production',true),'Sandbox');pass('review prod explicitly gated Sandbox only');
assert.equal(env('review','mahjongrate',true,'Production',false),undefined);pass('review feature disabled fail closed');
assert.equal(env('ordinary','mahjongrate-test',true,'Sandbox',true),'Sandbox');pass('TEST ordinary existing Sandbox unchanged');
assert.equal(env('review','mahjongrate-test',true,'Sandbox',true),undefined);pass('review scope cannot run in TEST');
assert.equal(env('review','demo-foo',true,'Sandbox',true),undefined);pass('demo cannot activate real Apple review adapter');
assert.equal(scope('mahjongrate',true,true,true,true),'review');pass('review token/live claim and marker all required');
for(const x of [[true,false,true],[true,true,false],[false,true,true],[false,false,true],['true',true,true],[true,true,undefined]])assert.equal(scope('mahjongrate',true,...x),undefined);
assert.equal(scope('mahjongrate',false,true,true,true),undefined);pass('partial stale malformed or disabled review cannot downgrade ordinary');
assert.equal(scope('mahjongrate',true,undefined,undefined,false),'ordinary');pass('ordinary identity unchanged');
assert.equal(scope('mahjongrate-test',true,true,true,true),undefined);pass('review credentials cannot resolve TEST domain');
const keys=['AccountTokens','TokenOwners','TransactionOwners','States','Entitlements','NotificationEvents'];
assert(keys.every(k=>subscriptionCollection('ordinary',k)!==subscriptionCollection('review',k)));pass('all six collections disjoint');
console.log('PURE TOTAL',n);
if(!process.argv.includes('--demo-wire'))process.exit(0);
const p=process.env.GCLOUD_PROJECT;assert.equal(p,'demo-mahjongrate-subscription');assert.equal(process.env.FIRESTORE_EMULATOR_HOST,'127.0.0.1:18080');assert(!process.env.GOOGLE_APPLICATION_CREDENTIALS&&!process.env.FIREBASE_TOKEN&&!process.env.MAHJONG_APPLE_REVIEW_ENABLED&&!process.env.MAHJONG_APPLE_SUBSCRIPTION_ENABLED);
const{initializeApp,deleteApp}=require('firebase-admin/app'),{getFirestore}=require('firebase-admin/firestore');const app=initializeApp({projectId:p});const db=getFirestore(app);
const{issueTokenCore,syncCore,reconcileCore}=require('../lib/subscriptions/entitlements');
const{claimNotification,completeNotification}=require('../lib/subscriptions/notificationEventStore');
const ordinary='scope-ordinary-'+randomUUID(),review='scope-review-'+randomUUID(),other='scope-other-'+randomUUID();const uids=[ordinary,review,other];
const original=String(Date.now())+String(randomInt(100000000)),key='Sandbox:'+original,leaseKey=require('crypto').createHash('sha256').update(randomUUID()).digest('hex');
let wire=0;const ok=s=>console.log('WIRE PASS',++wire,s);const d=(domain,suffix,id)=>db.doc(subscriptionCollection(domain,suffix)+'/'+id);const marker=uid=>db.doc('reviewQAAccounts/'+uid),member=uid=>db.doc('members/'+uid),lock=uid=>db.doc('accountDeletionLocks/'+uid);
const now=Date.now();const state=(token,environment='Sandbox')=>({environment,originalTransactionId:original,appAccountToken:token,productID:'dev.yumori.MahjongRate.subscription.monthly',signedAtMillis:now-100,refreshStartedMillis:now,status:'active',validUntilMillis:now+3600000});
const adapter=(signed,latest)=>{let calls=0;return{verifyTransaction:async()=>signed,latestSubscription:async()=>{calls++;return typeof latest==='function'?latest():latest},verifyNotification:async()=>{throw Error('test only')},calls:()=>calls}};
(async()=>{
 for(const uid of uids)await member(uid).set({name:'synthetic'});await marker(review).set({fixture:true});await marker(other).set({fixture:true});
 await assert.rejects(()=>issueTokenCore(ordinary,'review'));await assert.rejects(()=>issueTokenCore(review,'ordinary'));ok('transaction marker refuses wrong-domain token issuance');
 const to=await issueTokenCore(ordinary,'ordinary'),tr=await issueTokenCore(review,'review'),tx=await issueTokenCore(other,'review');assert.notEqual(to,tr);assert.notEqual(tr,tx);ok('separate server token/reverse ledgers');
 const sr=state(tr),bad=state(tr,'Production');const aBad=adapter(bad,bad);await assert.rejects(()=>syncCore(review,'fake',aBad,'review'));assert.equal(aBad.calls(),0);ok('review core rejects verified Production state before API');
 await syncCore(review,'fake',adapter(sr,sr),'review');assert((await d('review','Entitlements',review).get()).exists);assert(!(await d('ordinary','Entitlements',review).get()).exists);assert.equal((await d('review','TransactionOwners',key).get()).get('uid'),review);assert(!(await d('ordinary','TransactionOwners',key).get()).exists);ok('review Sandbox grant only in dedicated namespace');
 const cross=adapter(sr,sr);await assert.rejects(()=>syncCore(ordinary,'fake',cross,'ordinary'));assert.equal(cross.calls(),0);assert(!(await d('ordinary','Entitlements',ordinary).get()).exists);ok('same signed review token cannot grant ordinary UID');
 const forged=state(tx);const replay=adapter(forged,forged);await assert.rejects(()=>syncCore(other,'fake',replay,'review'));assert.equal(replay.calls(),0);assert(!(await d('review','Entitlements',other).get()).exists);ok('same review chain with different marker UID token cannot bind');
 const noOrd=adapter(sr,sr);assert.deepEqual(await reconcileCore(original,'Sandbox',noOrd,undefined,'ordinary'),{bound:false});assert.equal(noOrd.calls(),0);ok('ordinary notification cannot consume review binding');
 const validReview=adapter(sr,sr);const outcome=await reconcileCore(original,'Sandbox',validReview,undefined,'review');assert.equal(outcome.bound,true);assert.equal(validReview.calls(),1);ok('review notification refreshes only bound review ledger');
 await marker(review).delete();await d('review','Entitlements',review).delete();const removed=adapter(sr,sr);assert.deepEqual(await reconcileCore(original,'Sandbox',removed,undefined,'review'),{bound:true,status:'deleted'});assert.equal(removed.calls(),0);assert(!(await d('review','Entitlements',review).get()).exists);ok('removed review marker aborts notification before API or grant');
 await marker(review).set({fixture:true});const race=adapter(sr,async()=>{await marker(review).delete();return {...sr,refreshStartedMillis:Date.now()+1};});assert.deepEqual(await reconcileCore(original,'Sandbox',race,undefined,'review'),{bound:true,status:'deleted'});assert(!(await d('review','Entitlements',review).get()).exists);ok('marker removed while Apple API in flight prevents transactional grant');
 await marker(review).set({fixture:true});const deletionRace=adapter(sr,async()=>{await lock(review).set({completed:false});return sr;});assert.deepEqual(await reconcileCore(original,'Sandbox',deletionRace,undefined,'review'),{bound:true,status:'deleted'});assert(!(await d('review','Entitlements',review).get()).exists);ok('deletion lock arriving during API prevents grant');
 await assert.rejects(()=>syncCore(review,'fake',adapter(sr,sr),'review'));ok('locked review account cannot restore');
 const a=randomUUID(),b=randomUUID();assert.equal(await claimNotification(leaseKey,a,'ordinary'),'acquired');assert.equal(await claimNotification(leaseKey,b,'review'),'acquired');await completeNotification(leaseKey,a,'ordinary');assert.equal(await claimNotification(leaseKey,randomUUID(),'ordinary'),'complete');assert.equal(await claimNotification(leaseKey,randomUUID(),'review'),'busy');ok('notification dedup marker and lease in separate namespace');
 console.log('WIRE TOTAL',wire);
})().finally(async()=>{
 for(const domain of ['ordinary','review']){for(const uid of uids){const t=await d(domain,'AccountTokens',uid).get();if(t.exists)await d(domain,'TokenOwners',t.get('appAccountToken')).delete();await d(domain,'AccountTokens',uid).delete();await d(domain,'Entitlements',uid).delete();for(const row of (await db.collection(subscriptionCollection(domain,'States')+'/'+uid+'/chains').get()).docs)await row.ref.delete();}await d(domain,'TransactionOwners',key).delete();await d(domain,'NotificationEvents',leaseKey).delete();}for(const uid of uids){await marker(uid).delete();await member(uid).delete();await lock(uid).delete();}await db.terminate();await deleteApp(app);
}).catch(e=>{console.error('FAIL review subscription isolation',e.code||e.message);process.exitCode=1});
