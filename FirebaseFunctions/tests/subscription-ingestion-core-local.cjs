//
//  subscription-ingestion-core-local.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';const assert=require('node:assert/strict'),{randomUUID,randomInt}=require('node:crypto');
assert.equal(process.env.GCLOUD_PROJECT,'demo-mahjongrate-subscription');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST,'127.0.0.1:18080');
assert(!process.env.GOOGLE_APPLICATION_CREDENTIALS&&!process.env.FIREBASE_TOKEN);
const{initializeApp}=require('firebase-admin/app'),{getFirestore}=require('firebase-admin/firestore');
initializeApp({projectId:process.env.GCLOUD_PROJECT});const db=getFirestore();
const{issueTokenCore,syncCore,reconcileCore}=require('../lib/subscriptions/entitlements');
const nonce=randomUUID(),uidA='subscription-core-a-'+nonce,uidB='subscription-core-b-'+nonce,uidC='subscription-core-c-'+nonce;const uidList=[uidA,uidB,uidC],refs=[],originals=[];
const doc=p=>{const d=db.doc(p);refs.push(d);return d;};const chain=()=>{const x=String(Date.now())+String(randomInt(100000000));originals.push(x);return x;};
const now=Date.now();let n=0;const pass=s=>console.log('PASS',++n,s);
const state=(originalTransactionId,appAccountToken,status='active',signedAtMillis=now-1000,validUntilMillis=now+3600000)=>({environment:'Sandbox',originalTransactionId,appAccountToken,productID:'dev.yumori.MahjongRate.subscription.monthly',signedAtMillis,refreshStartedMillis:Date.now(),status,validUntilMillis});
const adapter=(signed,latest)=>{let calls=0;return{verifyTransaction:async()=>signed,latestSubscription:async()=>{calls++;return typeof latest==='function'?latest():latest},verifyNotification:async()=>{throw Error('not used')},calls:()=>calls}};
const ent=uid=>db.doc('subscriptionEntitlements/'+uid);
const deny=p=>assert.rejects(()=>p);
(async()=>{
 for(const uid of uidList)await doc('members/'+uid).set({name:'synthetic'});
 const tA=await issueTokenCore(uidA),tB=await issueTokenCore(uidB);assert.notEqual(tA,tB);assert.equal(await issueTokenCore(uidA),tA);assert.equal((await db.doc('subscriptionTokenOwners/'+tA).get()).get('uid'),uidA);pass('stable unique token and reverse-owner map');
 const id1=chain(),a1=state(id1,tA);let fake=adapter(a1,a1);assert.deepEqual(await syncCore(uidA,'fixture',fake),{status:'active',validUntilMillis:a1.validUntilMillis});const e=(await ent(uidA).get()).data();assert.deepEqual(Object.keys(e).sort(),['schemaVersion','uid','status','validUntil','verifiedAt'].sort());assert.equal(e.uid,uidA);assert.equal(e.status,'active');assert.equal((await db.doc('subscriptionTransactionOwners/Sandbox:'+id1).get()).get('uid'),uidA);pass('exact 5-field entitlement and original chain binding, latest authority consulted');
 const replay=adapter(a1,a1);await deny(syncCore(uidB,'fixture',replay));assert.equal(replay.calls(),0);const forged={...a1,appAccountToken:tB};const replay2=adapter(forged,forged);await deny(syncCore(uidB,'fixture',replay2));assert.equal(replay2.calls(),0);assert(!(await ent(uidB).get()).exists);pass('same signed token replay and same chain with different UID/token denied before API');
 const mismatch=adapter(a1,{...a1,environment:'Production'});await deny(syncCore(uidA,'fixture',mismatch));assert.equal((await ent(uidA).get()).get('status'),'active');pass('wrong environment latest response never grants or overwrites');
 const id2=chain(),a2=state(id2,tA,'active',now-500,now+7200000);await syncCore(uidA,'fixture',adapter(a2,a2));assert.equal((await ent(uidA).get()).get('validUntil').toMillis(),a2.validUntilMillis);const revoke1=state(id1,tA,'revoked',now+100);await reconcileCore(id1,'Sandbox',adapter(a1,revoke1));assert.equal((await ent(uidA).get()).get('validUntil').toMillis(),a2.validUntilMillis);pass('another active bound chain survives first chain revocation');
 const revoke2=state(id2,tA,'revoked',now+200);await reconcileCore(id2,'Sandbox',adapter(a2,revoke2));assert(!(await ent(uidA).get()).exists);await syncCore(uidA,'fixture',adapter(a1,a1));assert(!(await ent(uidA).get()).exists);await syncCore(uidA,'fixture',adapter(a2,{...a2,signedAtMillis:revoke2.signedAtMillis}));assert(!(await ent(uidA).get()).exists);pass('revocation removes entitlement; late/ equal watermark active cannot regrant');
 const unknown=chain(),unknownFake=adapter(a1,a1);assert.deepEqual(await reconcileCore(unknown,'Sandbox',unknownFake),{bound:false});assert.equal(unknownFake.calls(),0);assert(!(await db.doc('subscriptionTransactionOwners/Sandbox:'+unknown).get()).exists);pass('unbound notification no Apple API or claim');
 await deny(reconcileCore(id1,'Sandbox',adapter(a1,a1),now+500));assert(!(await ent(uidA).get()).exists);pass('notification verified watermark rejects stale API response');
 const id3=chain(),grace=state(id3,tB,'grace',now-500,now+5400000);await syncCore(uidB,'fixture',adapter(grace,grace));assert.equal((await ent(uidB).get()).get('status'),'grace');const retry=state(id3,tB,'billingRetry',now+100);await reconcileCore(id3,'Sandbox',adapter(grace,retry));assert(!(await ent(uidB).get()).exists);pass('grace grants only valid until; billing retry without grace removes grant');
 const id4=chain(),expired=state(id4,tB,'active',now-100,now-1);await syncCore(uidB,'fixture',adapter(expired,expired));assert(!(await ent(uidB).get()).exists);pass('already expired signed active status never grants');
 const id5=chain(),fresh=state(id5,tB);const race=adapter(fresh,async()=>{await doc('accountDeletionLocks/'+uidB).set({completed:false});return fresh});await deny(syncCore(uidB,'fixture',race));assert(!(await ent(uidB).get()).exists);assert(!(await db.doc('subscriptionTransactionOwners/Sandbox:'+id5).get()).exists);await deny(issueTokenCore(uidB));const afterDelete=adapter(grace,grace);assert.deepEqual(await reconcileCore(id3,'Sandbox',afterDelete),{bound:true,status:'deleted'});assert.equal(afterDelete.calls(),0);pass('deletion lock arriving during API prevents binding/grant and subsequent token/notification');
 const tC=await issueTokenCore(uidC),id6=chain(),c1=state(id6,tC);await deny(syncCore(uidC,'fixture',adapter(c1,()=>{throw Error('local simulated Apple unavailable')})));assert(!(await ent(uidC).get()).exists);assert(!(await db.doc('subscriptionTransactionOwners/Sandbox:'+id6).get()).exists);pass('Apple API failure leaves no binding or grant');
 const limiter=adapter(c1,c1);for(let i=0;i<9;i++)await syncCore(uidC,'fixture',limiter);const over=adapter(c1,c1);await deny(syncCore(uidC,'fixture',over));assert.equal(over.calls(),0);pass('per-UID fixed-window rate limit denies before billable Apple API');
 console.log('TOTAL',n);
})().finally(async()=>{for(const uid of uidList){const token=await db.doc('subscriptionAccountTokens/'+uid).get();if(token.exists)await db.doc('subscriptionTokenOwners/'+token.get('appAccountToken')).delete();await db.doc('subscriptionAccountTokens/'+uid).delete();await ent(uid).delete();for(const d of (await db.collection('subscriptionStates/'+uid+'/chains').get()).docs)await d.ref.delete();}for(const id of originals)await db.doc('subscriptionTransactionOwners/Sandbox:'+id).delete();for(const d of refs.reverse())await d.delete();await db.terminate();}).catch(e=>{console.error(e.code||e.message);process.exitCode=1});
