//
//  review-account-cleanup-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
// Demo emulator only. No client data/production.
const assert=require('node:assert/strict'),{randomUUID}=require('node:crypto');
const project=process.env.GCLOUD_PROJECT;
assert.equal(project,'demo-mahjongrate-subscription');
for(const name of ['FIREBASE_AUTH_EMULATOR_HOST','FIRESTORE_EMULATOR_HOST','FIREBASE_STORAGE_EMULATOR_HOST'])assert.match(process.env[name]||'',/^127\.0\.0\.1:\d+$/);
const {initializeApp}=require('firebase-admin/app'),{getFirestore}=require('firebase-admin/firestore'),{getAuth}=require('firebase-admin/auth'),{getStorage}=require('firebase-admin/storage');
initializeApp({projectId:project,storageBucket:project+'.appspot.com'});
const db=getFirestore(),auth=getAuth(),bucket=getStorage().bucket();
const {deleteMyAccount}=require('../lib/callable/deleteMyAccount');
const {issueTokenCore}=require('../lib/subscriptions/entitlements');
const {replayKey}=require('../lib/subscriptions/replayRetention');
const rid=randomUUID(),users=[],refs=[],roots=[],images=[];
const ref=(path)=>{const r=db.doc(path);refs.push(r);return r;};
const root=(tag)=>{const r=db.doc('gameRecords/qa-del-'+rid+'-'+tag);roots.push(r);return r;};
const call=(u,qa=true,verified=true)=>deleteMyAccount.run({auth:{uid:u.uid,token:{auth_time:Math.floor(Date.now()/1000),email_verified:verified,...(qa?{reviewQA:true}:{})}},data:{confirm:'DELETE'}});
async function add(label,qa){
 const u=await auth.createUser({email:'delete-'+label+'-'+rid+'@example.invalid',emailVerified:true});users.push(u);
 if(qa){await auth.setCustomUserClaims(u.uid,{reviewQA:true});await ref('reviewQAAccounts/'+u.uid).set({});}
 await ref('members/'+u.uid).set({name:'Synthetic '+label});
 return u;
}
let n=0;
const pass=(label)=>console.log('PASS '+(++n)+' '+label);
const paid=uid=>({schemaVersion:1,uid,status:'active',validUntil:new Date(Date.now()+600000),verifiedAt:new Date(Date.now()-1000)});
(async()=>{
 const a=await add('review-a',true),b=await add('review-b',true),o=await add('ordinary',false);
 const lock=ref('accountDeletionLocks/'+a.uid);
 const qaEnt=ref('reviewSubscriptionEntitlements/'+a.uid),ordinaryEnt=ref('subscriptionEntitlements/'+a.uid);
 await qaEnt.set(paid(a.uid));await ordinaryEnt.set(paid(a.uid));
 const ledger=ref('reviewSubscriptionAccountTokens/'+a.uid);const token=await issueTokenCore(a.uid,'review');
 const reverse=ref('reviewSubscriptionTokenOwners/'+token);const tomb=ref('reviewSubscriptionReplayTombstones/'+replayKey('review','token',token));
 const own=root('shared'),old=root('previously-exited'),foreign=root('ordinary');
 for(const r of [own,old])await ref('reviewQARecords/'+r.id).set({});
 await own.set({reviewQA:true,createdBy:a.uid,memberIDs:[a.uid,b.uid],title:'Shared review'});
 await old.set({reviewQA:true,createdBy:b.uid,memberIDs:[b.uid],title:'Former review'});
 await foreign.set({reviewQA:false,createdBy:o.uid,memberIDs:[o.uid],title:'Ordinary'});
 const history=old.collection('gameResults').doc('x'),round=history.collection('gameRounds').doc('r');
 await history.set({createdBy:a.uid,title:'history',updatedAt:new Date(100000)});
 await round.set({createdBy:a.uid,roundNumber:1});await round.collection('scores').doc('p').set({points:250});
 const other=foreign.collection('gameResults').doc('other');
 await other.set({createdBy:o.uid,title:'ordinary immutable'});
 const ownPhoto=bucket.file('profileImages/'+a.uid+'.jpg'),otherPhoto=bucket.file('profileImages/'+o.uid+'.jpg');
 images.push(ownPhoto,otherPhoto);await ownPhoto.save('own fixture');await otherPhoto.save('ordinary fixture');
 await assert.rejects(()=>call(a,false),e=>e.code==='permission-denied');
 await assert.rejects(()=>call(a,true,false),e=>e.code==='permission-denied');
 await assert.rejects(()=>call(o,true),e=>e.code==='permission-denied');pass('signed claim and fresh Auth/verification fail closed');
 await auth.setCustomUserClaims(a.uid,{reviewQA:false});
 await assert.rejects(()=>call(a),e=>e.code==='permission-denied');
 await auth.setCustomUserClaims(a.uid,{reviewQA:true});pass('stale review claim denied');
 await foreign.update({memberIDs:[o.uid,a.uid]});
 await assert.rejects(()=>call(a),e=>e.code==='permission-denied');
 assert(!(await lock.get()).exists);assert((await foreign.get()).get('memberIDs').includes(a.uid));pass('foreign ordinary membership aborts before any account lock');
 await foreign.update({memberIDs:[o.uid]});
 const contaminated=foreign.collection('gameResults').doc('bad-author');
 await contaminated.set({createdBy:a.uid,title:'do not change'});
 await assert.rejects(()=>call(a),e=>e.code==='permission-denied');
 assert(!(await lock.get()).exists);assert.equal((await contaminated.get()).get('createdBy'),a.uid);pass('foreign ordinary authorship aborts before mutations');
 await contaminated.delete();
 const badPending=foreign.collection('pendingMembers').doc(a.uid);await badPending.set({memberID:a.uid});
 await assert.rejects(()=>call(a),e=>e.code==='permission-denied');assert(!(await lock.get()).exists);assert((await badPending.get()).exists);pass('foreign pending aborts before mutations');await badPending.delete();
 await ref('reviewQAAccounts/'+a.uid).delete();
 await assert.rejects(()=>call(a),e=>e.code==='permission-denied');assert(!(await lock.get()).exists);pass('QA marker missing cannot fall back into ordinary');
 await ref('reviewQAAccounts/'+a.uid).set({});
 await own.update({memberIDs:[a.uid,b.uid,o.uid]});
 await assert.rejects(()=>call(a),e=>e.code==='permission-denied');assert(!(await lock.get()).exists);pass('mixed roster aborts before lock');await own.update({memberIDs:[a.uid,b.uid]});
 assert.equal((await call(a)).ok,true);pass('verified QA self account deletion success');
 assert.equal((await lock.get()).get('reviewQA'),true);assert.equal((await lock.get()).get('completed'),true);
 assert(!(await qaEnt.get()).exists);assert((await ordinaryEnt.get()).exists);assert(!(await ledger.get()).exists);assert(!(await reverse.get()).exists);assert((await tomb.get()).exists);pass('review entitlement and raw ledger retired; ordinary entitlement untouched');
 assert.equal((await own.get()).get('createdBy'),b.uid);assert.deepEqual((await own.get()).get('memberIDs'),[b.uid]);
 assert.equal((await history.get()).get('createdBy'),undefined);assert.equal((await round.get()).get('createdBy'),undefined);assert.equal((await round.collection('scores').doc('p').get()).get('points'),250);assert.equal((await history.get()).get('title'),'history');pass('QA shared history retained and owner transferred, authored historical UID stripped and title preserved');
 assert.equal((await foreign.get()).get('title'),'Ordinary');assert.equal((await other.get()).get('createdBy'),o.uid);assert((await otherPhoto.exists())[0]);assert(!(await ownPhoto.exists())[0]);pass('ordinary foreign record/image preserved; own image deleted');
 await assert.rejects(()=>auth.getUser(a.uid),e=>e.code==='auth/user-not-found');assert(!(await db.doc('members/'+a.uid).get()).exists);assert((await db.doc('members/'+o.uid).get()).exists);pass('QA Auth/profile removed, ordinary profile preserved');
 // Legacy compatibility while bridge enabled, using unchanged old confirm/reauth shape.
 process.env.MAHJONG_REVIEW_BRIDGE_ENABLED='true';
 const ordinaryPaid=ref('subscriptionEntitlements/'+o.uid),reviewSentinel=ref('reviewSubscriptionEntitlements/'+o.uid);
 await ordinaryPaid.set(paid(o.uid));await reviewSentinel.set(paid(o.uid)); const ordinaryLock=ref('accountDeletionLocks/'+o.uid);
 assert.equal((await call(o,false)).ok,true);assert(!(await ordinaryPaid.get()).exists);assert((await reviewSentinel.get()).exists);
 assert.equal((await ordinaryLock.get()).get('completed'),true);assert.equal((await ordinaryLock.get()).get('reviewQA'),undefined);
 assert(!(await foreign.get()).exists);assert((await own.get()).exists);assert((await old.get()).exists);pass('legacy ordinary DELETE succeeds even in bridge; other domain remains intact');
})().catch(e=>{console.error('STOP',e.code||e.name);process.exitCode=1;}).finally(async()=>{
 for(const r of roots){await db.recursiveDelete(r);await db.doc('recordDeletionLocks/'+r.id).delete();}
 for(const r of refs)await r.delete();
 for(const f of images)await f.delete({ignoreNotFound:true});
 for(const u of users)try{await auth.deleteUser(u.uid);}catch(e){if(e.code!=='auth/user-not-found')throw e;}
});
