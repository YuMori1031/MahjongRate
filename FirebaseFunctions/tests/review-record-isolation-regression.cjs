//
//  review-record-isolation-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';const assert=require('node:assert/strict'),{randomUUID,createHash}=require('node:crypto');const p='demo-mahjongrate-subscription';
assert.equal(process.env.GCLOUD_PROJECT,p);assert.equal(process.env.FIRESTORE_EMULATOR_HOST,'127.0.0.1:18080');assert(!process.env.GOOGLE_APPLICATION_CREDENTIALS&&!process.env.FIREBASE_TOKEN);process.env.MAHJONG_REVIEW_BRIDGE_ENABLED='true';
const{initializeApp,deleteApp}=require('firebase-admin/app'),{getFirestore,Timestamp}=require('firebase-admin/firestore');const app=initializeApp({projectId:p,storageBucket:p+'.appspot.com'});const db=getFirestore(app);
const{createGameRecord,requestGameRecordJoin,getGameRecordMemberProfiles}=require('../lib/callable/recordAccess');const{leaveGameRecord,approveGameRecordMember,rejectGameRecordMember,removeGameRecordMember}=require('../lib/callable/recordMembership');const{deleteGameResult}=require('../lib/callable/deleteGameTree');
const seed=randomUUID(),[qa,qb,ordinary]=['a','b','o'].map(x=>`reviewiso-${seed}-${x}`);const ids=[qa,qb,ordinary],refs=[];const ref=p=>{const d=db.doc(p);refs.push(d);return d;};const req=(uid,data,review=uid!==ordinary)=>({auth:{uid,token:{email_verified:true,...(review?{reviewQA:true}:{})}},data});const paid=uid=>({schemaVersion:1,uid,status:'active',verifiedAt:Timestamp.fromMillis(Date.now()-1000),validUntil:Timestamp.fromMillis(Date.now()+3600000)});let n=0;const ok=s=>console.log('PASS',++n,s);const deny=async(fn,code)=>assert.rejects(fn,code?e=>e.code===code:undefined);
(async()=>{try{
 for(const uid of ids)await ref('members/'+uid).set({name:'Synthetic',avatarID:'person.blue'});for(const uid of [qa,qb])await ref('reviewQAAccounts/'+uid).set({fixture:true});
 const ordinaryRecord=ref('gameRecords/ordinary-'+seed);await ordinaryRecord.set({title:'Legacy',createdBy:ordinary,memberIDs:[ordinary],inviteCode:'ZXYW9876'});
 const legacyEnt=ref('subscriptionEntitlements/'+qa),reviewEnt=ref('reviewSubscriptionEntitlements/'+qa);await legacyEnt.set(paid(qa));
 const data={title:'Review fixture',date:Date.now(),requestID:randomUUID()};const rid=createHash('sha256').update(qa+':'+data.requestID).digest('hex'),rec=ref('gameRecords/'+rid),marker=ref('reviewQARecords/'+rid);ref('recordDeletionLocks/'+rid);
 await deny(()=>createGameRecord.run(req(ordinary,data)), 'permission-denied');ok('bridge ordinary new record callable denied');
 await deny(()=>createGameRecord.run(req(qa,data,false)), 'permission-denied');ok('QA stale absent signed claim denied');
 await deny(()=>createGameRecord.run(req(qa,data)), 'failed-precondition');assert(!(await rec.get()).exists);ok('ordinary grant cannot authorize QA record create');
 await reviewEnt.set(paid(qa));const made=await createGameRecord.run(req(qa,data));assert.equal(made.id,rid);assert((await marker.get()).exists);assert.equal((await rec.get()).get('reviewQA'),true);const code=(await rec.get()).get('inviteCode');ref('reviewQAInviteCodeReservations/'+code);assert((await db.doc('reviewQAInviteCodeReservations/'+code).get()).exists);assert(!(await db.doc('inviteCodeReservations/'+code).get()).exists);ok('review grant creates exact atomic marker+field+separate reservation');
 await reviewEnt.delete();assert.equal((await createGameRecord.run(req(qa,data))).id,rid);ok('QA same request idempotent after expiry without new write');
 ref('inviteAttempts/'+qb);await deny(()=>requestGameRecordJoin.run(req(qb,{code:'ZXYW9876'})), 'not-found');ok('review cannot join ordinary invitation');
 await deny(()=>requestGameRecordJoin.run(req(ordinary,{code})), 'permission-denied');ok('ordinary cannot join QA via new callable');
 const pending=rec.collection('pendingMembers').doc(qb);await requestGameRecordJoin.run(req(qb,{code}));assert((await pending.get()).exists);ok('review invitation scope permits same-domain request');
 await deny(()=>approveGameRecordMember.run(req(qa,{recordID:rid,targetUID:qb})), 'failed-precondition');assert((await pending.get()).exists);ok('ordinary entitlement cannot approve QA pending');
 await reviewEnt.set(paid(qa));await approveGameRecordMember.run(req(qa,{recordID:rid,targetUID:qb}));assert((await rec.get()).get('memberIDs').includes(qb));ok('review entitlement approves review member');
 await deny(()=>approveGameRecordMember.run(req(qa,{recordID:rid,targetUID:ordinary})), 'permission-denied');ok('review approve cannot target ordinary UID');
 const profile=await getGameRecordMemberProfiles.run(req(qa,{recordID:rid}));assert.equal(profile.profiles.length,2);ok('review reads its own roster only');
 assert.equal((await getGameRecordMemberProfiles.run(req(ordinary,{recordID:ordinaryRecord.id}))).profiles.length,1);ok('bridge ordinary profile read remains available');
 await deny(()=>getGameRecordMemberProfiles.run(req(ordinary,{recordID:rid})), 'permission-denied');await deny(()=>getGameRecordMemberProfiles.run(req(qa,{recordID:ordinaryRecord.id})), 'permission-denied');ok('both cross-domain profile reads denied');
 await rec.update({memberIDs:[qa,qb,ordinary]});await deny(()=>getGameRecordMemberProfiles.run(req(qa,{recordID:rid})), 'permission-denied');await deny(()=>getGameRecordMemberProfiles.run(req(ordinary,{recordID:rid})), 'permission-denied');await rec.update({memberIDs:[qa,qb]});ok('contaminated roster denied to both domains');
 await marker.delete();await deny(()=>getGameRecordMemberProfiles.run(req(qa,{recordID:rid})), 'permission-denied');await marker.set({});ok('record field/marker disagreement denied');
 const av=await getGameRecordMemberProfiles.run(req(qa,{operation:'setOwnAvatar',avatarID:'cat.orange'}));assert.equal(av.avatarID,'cat.orange');assert.equal((await db.doc('members/'+qa).get()).get('avatarID'),'cat.orange');ok('QA fixed avatar metadata mutation works');
 await deny(()=>getGameRecordMemberProfiles.run(req(qa,{operation:'updateOwnImage',imageBase64:'bad'})), 'permission-denied');ok('QA arbitrary image upload denied');
 const result=rec.collection('gameResults').doc('clean');await result.set({gameRecordID:rid,title:'Review result'});await reviewEnt.delete();await deny(()=>deleteGameResult.run(req(qa,{recordID:rid,resultID:'clean'})), 'failed-precondition');assert((await result.get()).exists);ok('wrong ordinary entitlement cannot authorize QA tree deletion');
 await reviewEnt.set(paid(qa));await deleteGameResult.run(req(qa,{recordID:rid,resultID:'clean'}));assert(!(await result.get()).exists);assert.equal((await rec.collection('resultDeletionLocks').doc('clean').get()).get('reviewQA'),true);ok('review paid tree delete stays review record and tombstone');
 await deny(()=>leaveGameRecord.run(req(qa,{recordID:ordinaryRecord.id})), 'permission-denied');ok('QA cannot leave ordinary record');
 await reviewEnt.delete();await leaveGameRecord.run(req(qa,{recordID:rid}));assert.equal((await rec.get()).get('createdBy'),qb);ok('review free exit hands off review owner');
 await leaveGameRecord.run(req(qb,{recordID:rid}));assert(!(await rec.get()).exists);assert((await marker.get()).exists);assert.equal((await db.doc('recordDeletionLocks/'+rid).get()).get('reviewQA'),true);ok('review last exit deletes own scope and retains marker/tombstone');
 assert((await ordinaryRecord.get()).exists);ok('ordinary record untouched throughout review operations');
 console.log('TOTAL',n);
 }finally{for(const d of refs.reverse()){await db.recursiveDelete(d);}await db.terminate();await deleteApp(app);}})().catch(e=>{console.error('FAIL review record isolation',e.code||e.message);process.exitCode=1});
