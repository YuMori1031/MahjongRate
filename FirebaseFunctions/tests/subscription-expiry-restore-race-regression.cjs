//
//  subscription-expiry-restore-race-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),{randomUUID,randomInt}=require('node:crypto');
assert.equal(process.env.GCLOUD_PROJECT,'demo-mahjongrate-subscription');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST,'127.0.0.1:18080');
assert(!process.env.GOOGLE_APPLICATION_CREDENTIALS&&!process.env.FIREBASE_TOKEN&&!process.env.MAHJONG_APPLE_SUBSCRIPTION_ENABLED);
const {initializeApp,deleteApp}=require('firebase-admin/app');const {getFirestore,Timestamp}=require('firebase-admin/firestore');
const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {doc,updateDoc,getDocFromServer}=require('firebase/firestore');
const {issueTokenCore,syncCore,reconcileCore}=require('../lib/subscriptions/entitlements');
const {requireVerifiedAdFreeEntitlement}=require('../lib/cleanup/subscriptionEntitlement');
const p=process.env.GCLOUD_PROJECT,app=initializeApp({projectId:p}),db=getFirestore(app);
const ids=Array.from({length:5},()=>`extra-${randomUUID()}`),[active,grace,member,ra,rb]=ids;
const recordA='extra-record-'+randomUUID(),recordG='extra-record-'+randomUUID();
const orig=String(Date.now())+String(randomInt(100000000)),refs=[];let env,n=0;
const ref=p=>{const d=db.doc(p);refs.push(d);return d;};
const pass=s=>console.log('PASS',++n,s);
const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
const ent=uid=>db.doc('subscriptionEntitlements/'+uid);
const paid=uid=>db.runTransaction(tx=>requireVerifiedAdFreeEntitlement(tx,uid));
(async()=>{
 env=await initializeTestEnvironment({projectId:p,firestore:{host:'127.0.0.1',port:18080,rules:fs.readFileSync('../firestore.rules','utf8')}});
 for(const uid of ids) await ref('members/'+uid).set({name:'synthetic'});
 const now=Date.now(),expires=now+7000;
 for(const [uid,status,r] of [[active,'active',recordA],[grace,'grace',recordG]]){
  await ref('subscriptionEntitlements/'+uid).set({schemaVersion:1,uid,status,validUntil:Timestamp.fromMillis(expires),verifiedAt:Timestamp.fromMillis(now)});
  await ref('gameRecords/'+r).set({reviewQA:false,title:'Synthetic record',createdBy:uid,memberIDs:[uid,member],updatedAt:Timestamp.now()});
 }
 const a=env.authenticatedContext(active,{email_verified:true}).firestore(),g=env.authenticatedContext(grace,{email_verified:true}).firestore(),m=env.authenticatedContext(member,{email_verified:true}).firestore();
 await Promise.all([paid(active),paid(grace)]);pass('server ad-free validation allows active and grace before expiry');
 await Promise.all([assertSucceeds(updateDoc(doc(a,'gameRecords/'+recordA),{title:'Active paid'})),assertSucceeds(updateDoc(doc(g,'gameRecords/'+recordG),{title:'Grace paid'}))]);pass('actual Rules allow owner operations before expiry');
 assert(Date.now()<expires,'fixture accidentally expired before pre-expiry checks');
 await sleep(Math.max(0,expires-Date.now()+300));
 await Promise.all([assert.rejects(paid(active)),assert.rejects(paid(grace))]);pass('same persisted active/grace ad-free grants denied by clock after expiry');
 await Promise.all([assertSucceeds(updateDoc(doc(a,'gameRecords/'+recordA),{title:'Expired owner'})),assertSucceeds(updateDoc(doc(g,'gameRecords/'+recordG),{title:'Expired grace owner'})),assertFails(updateDoc(doc(m,'gameRecords/'+recordA),{title:'Nonowner forbidden'}))]);pass('expired owners retain management while nonowner remains denied');
 assert.equal((await ent(active).get()).get('status'),'active');assert.equal((await ent(grace).get()).get('status'),'grace');pass('expiry is enforced without cleanup/rewriting stale server docs');
 await Promise.all([assertSucceeds(getDocFromServer(doc(m,'gameRecords/'+recordA))),assertSucceeds(getDocFromServer(doc(m,'gameRecords/'+recordG))),assertSucceeds(getDocFromServer(doc(a,'gameRecords/'+recordA)))]);pass('free member and expired owner history reads remain available');
 const ta=await issueTokenCore(ra),tb=await issueTokenCore(rb);assert.notEqual(ta,tb);
 const t=Date.now(),state=token=>({environment:'Sandbox',originalTransactionId:orig,appAccountToken:token,productID:'dev.yumori.MahjongRate.subscription.monthly',signedAtMillis:t-1,refreshStartedMillis:t,status:'active',validUntilMillis:t+3600000});
 const sa=state(ta),sb=state(tb);let entered=0,unblock;
 const gate=new Promise(resolve=>{unblock=resolve});
 const adapter=(s,latest)=>({verifyTransaction:async()=>s,latestSubscription:async()=>typeof latest==='function'?latest():latest,verifyNotification:async()=>{throw Error('test fixture only')}});
 const rendezvous=s=>async()=>{if(++entered===2)unblock();await Promise.race([gate,sleep(7000).then(()=>{throw Error('barrier timeout')})]);return s;};
 const result=await Promise.allSettled([syncCore(ra,'synthetic',adapter(sa,rendezvous(sa))),syncCore(rb,'synthetic',adapter(sb,rendezvous(sb)))]);
 assert.equal(entered,2);assert.equal(result.filter(x=>x.status==='fulfilled').length,1);pass('concurrent unbound-chain restore with two separate UID tokens: exactly one transaction succeeds');
 const winner=result[0].status==='fulfilled'?ra:rb,loser=winner===ra?rb:ra,ws=winner===ra?sa:sb;
 const binding=await db.doc('subscriptionTransactionOwners/Sandbox:'+orig).get();assert.equal(binding.get('uid'),winner);
 assert((await ent(winner).get()).exists);assert(!(await ent(loser).get()).exists);assert((await db.collection('subscriptionStates/'+loser+'/chains').get()).empty);pass('loser has neither grant nor chain doc; binding stays winner only');
 await syncCore(winner,'synthetic',adapter(ws,ws));assert((await ent(winner).get()).exists);pass('same UID deterministic restore remains idempotently paid');
 let called=0;await assert.rejects(()=>syncCore(loser,'synthetic',adapter(ws,()=>{called++;return ws})));assert.equal(called,0);pass('different UID replay rejected before latest Apple adapter call');
 const lock=ref('accountDeletionLocks/'+winner);
 const resultLock=await reconcileCore(orig,'Sandbox',adapter(ws,async()=>{await db.runTransaction(async tx=>{tx.set(lock,{completed:false});tx.delete(ent(winner));});return {...ws,refreshStartedMillis:Date.now()+1};}));
 assert.deepEqual(resultLock,{bound:true,status:'deleted'});assert(!(await ent(winner).get()).exists);pass('account deletion lock and grant removal during reconciliation prevents regrant');
 await assert.rejects(()=>syncCore(winner,'synthetic',adapter(ws,ws)));pass('locked original UID cannot restore');
 console.log('TOTAL',n);
})().finally(async()=>{
 for(const uid of ids){const t=await db.doc('subscriptionAccountTokens/'+uid).get();if(t.exists)await db.doc('subscriptionTokenOwners/'+t.get('appAccountToken')).delete();await db.doc('subscriptionAccountTokens/'+uid).delete();await ent(uid).delete();for(const d of (await db.collection('subscriptionStates/'+uid+'/chains').get()).docs)await d.ref.delete();}
 await db.doc('subscriptionTransactionOwners/Sandbox:'+orig).delete();for(const x of refs.reverse())await x.delete();if(env)await env.cleanup();await db.terminate();await deleteApp(app);
}).catch(e=>{console.error('FAIL',e.code||e.message);process.exitCode=1;});
