//
//  subscription-membership-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const assert=require('node:assert/strict'),{randomUUID,createHash}=require('node:crypto');
const p='demo-mahjongrate-subscription';
if(process.env.GCLOUD_PROJECT!==p||process.env.FIRESTORE_EMULATOR_HOST!=='127.0.0.1:18080'||process.env.FIREBASE_AUTH_EMULATOR_HOST!=='127.0.0.1:19099'||process.env.FIREBASE_STORAGE_EMULATOR_HOST!=='127.0.0.1:19199')throw Error('Dedicated loopback demo only');
const{initializeApp}=require('firebase-admin/app'),{getFirestore}=require('firebase-admin/firestore');initializeApp({projectId:p,storageBucket:p+'.appspot.com'});const db=getFirestore();
const{createGameRecord,requestGameRecordJoin}=require('../lib/callable/recordAccess');
const{approveGameRecordMember,rejectGameRecordMember,removeGameRecordMember,leaveGameRecord}=require('../lib/callable/recordMembership');
const seed=randomUUID(),[a,b,c,d]=['a','b','c','d'].map(k=>'qa-sub-'+seed+'-'+k),refs=[],add=p=>{const r=db.doc(p);refs.push(r);return r;},req=(uid,data)=>({auth:{uid,token:{email_verified:true}},data}),ent=uid=>add('subscriptionEntitlements/'+uid);
const active=uid=>({schemaVersion:1,uid,status:'active',verifiedAt:new Date(Date.now()-1000),validUntil:new Date(Date.now()+3600000)});let n=0;const ok=(v,s)=>{assert(v,s);console.log('PASS '+(++n)+' '+s)};const deny=async(fn,s,code='failed-precondition')=>{await assert.rejects(fn,e=>e.code===code);ok(true,s)};const record=async(label,members)=>{const r=add('gameRecords/qa-sub-'+seed+'-'+label);await r.set({createdBy:members[0],memberIDs:members,title:label});add('recordDeletionLocks/'+r.id);return r;};
(async()=>{try{
 const args={title:'Subscription fixture',date:Date.now(),requestID:randomUUID()},rid=createHash('sha256').update(a+':'+args.requestID).digest('hex'),r=add('gameRecords/'+rid);add('recordDeletionLocks/'+rid);
 const make=await createGameRecord.run(req(a,args));ok(make.id===rid&&(await r.get()).get('createdBy')===a,'free account creates and owns new group');
 const ea=ent(a);await ea.set(active(a));ok((await createGameRecord.run(req(a,args))).id===rid,'paid owner same idempotent create result');const code=(await r.get()).get('inviteCode');add('inviteCodeReservations/'+code);
 await ea.delete();ok((await createGameRecord.run(req(a,args))).id===rid,'idempotent ACK after expiry has no new write');
 const pend=()=>r.collection('pendingMembers').doc(b);add('inviteAttempts/'+b);await requestGameRecordJoin.run(req(b,{code}));ok((await pend().get()).exists,'free applicant joins paid/expired group');
 await approveGameRecordMember.run(req(a,{recordID:rid,targetUID:b}));ok(!(await pend().get()).exists&&(await r.get()).get('memberIDs').includes(b),'free owner approves pending atomically');
 await removeGameRecordMember.run(req(a,{recordID:rid,targetUID:b}));await requestGameRecordJoin.run(req(b,{code}));await ea.set({...active(a),validUntil:new Date(Date.now()-1)});await rejectGameRecordMember.run(req(a,{recordID:rid,targetUID:b}));ok(!(await pend().get()).exists,'expired owner can reject');
 await requestGameRecordJoin.run(req(b,{code}));await ea.set(active(a));await approveGameRecordMember.run(req(a,{recordID:rid,targetUID:b}));ok((await r.get()).get('memberIDs').includes(b),'paid owner approves free member');
 await ent(b).set(active(b));await deny(()=>rejectGameRecordMember.run(req(b,{recordID:rid,targetUID:c})),'paid nonowner cannot administer','permission-denied');await deny(()=>approveGameRecordMember.run(req(b,{recordID:rid,targetUID:c})),'paid nonowner cannot approve','permission-denied');
 await ea.delete();await removeGameRecordMember.run(req(a,{recordID:rid,targetUID:b}));ok(!(await r.get()).get('memberIDs').includes(b),'free owner retains safety remove');
 const transfer=await record('transfer',[a,b,c]),player=transfer.collection('players').doc('p');await player.set({name:'Retained'});const bl=add('accountDeletionLocks/'+b);await bl.set({completed:false});await leaveGameRecord.run(req(a,{recordID:transfer.id}));ok((await transfer.get()).get('createdBy')===c&&(await player.get()).exists,'free owner skips deleting candidate and preserves history');
 const all=await record('all-locked',[a,b,d]),hist=all.collection('gameResults').doc('history');await hist.set({title:'History'});const dl=add('accountDeletionLocks/'+d);await dl.set({completed:false});await deny(()=>leaveGameRecord.run(req(a,{recordID:all.id})),'all locked candidates: owner retry without mutation');ok((await all.get()).get('createdBy')===a&&(await all.get()).get('memberIDs').length===3&&(await hist.get()).exists,'retry preserves shared history and membership');
 await leaveGameRecord.run(req(b,{recordID:all.id}));await leaveGameRecord.run(req(d,{recordID:all.id}));ok((await all.get()).get('memberIDs').join()===a,'locked nonowner can complete own leave');await leaveGameRecord.run(req(a,{recordID:all.id}));ok(!(await all.get()).exists&&!(await hist.get()).exists,'free final owner can leave and cleanup');
 console.log('TOTAL '+n);
 }catch(e){console.error('FAIL',e.code||e.name);process.exitCode=1;}finally{for(const r of refs.reverse())await db.recursiveDelete(r);await db.terminate()}})();