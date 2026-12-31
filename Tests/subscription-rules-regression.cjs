//
//  subscription-rules-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const fs=require('fs'), assert=require('assert/strict'), path=require('path');
const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {doc,setDoc,getDoc,updateDoc,deleteDoc,writeBatch,Timestamp}=require('firebase/firestore');
const PROJECT='demo-mahjongrate-subscription';
if(process.env.GCLOUD_PROJECT!==PROJECT || process.env.FIRESTORE_EMULATOR_HOST!=='127.0.0.1:18080' || process.env.GOOGLE_APPLICATION_CREDENTIALS || process.env.FIREBASE_TOKEN) throw Error('local demo guard');
const bridge=process.argv.includes('--review-bridge'), review=bridge||process.argv.includes('--strict-review');
const entCollection=review?'reviewSubscriptionEntitlements':'subscriptionEntitlements';
const now=Timestamp.now(), expiry=Timestamp.fromMillis(now.toMillis()+3600000), expired=Timestamp.fromMillis(now.toMillis()-1000);
const entitlement=(uid,status='active',until=expiry)=>({schemaVersion:1,uid,status,validUntil:until,verifiedAt:Timestamp.fromMillis(now.toMillis()-2000)});
const rev=()=>require('crypto').randomUUID();
const playerIDs=['p1','p2','p3','p4'];
const rec='gameRecords/r', result=(id)=>rec+'/gameResults/'+id, round=(id,n='n1')=>result(id)+'/gameRounds/'+n;
const dataResult=(createdBy)=>({gameRecordID:'r',title:'Result',date:now,rate:50,basePoints:25000,playerIDs,updatedAt:now,...(createdBy?{createdBy}:{})});
let passes=0;
async function ok(p,label){await assertSucceeds(p);console.log('PASS',++passes,label);}
async function deny(p,label){await assertFails(p);console.log('PASS',++passes,label);}
async function main(){
 const env=await initializeTestEnvironment({projectId:PROJECT,firestore:{host:'127.0.0.1',port:18080,rules:fs.readFileSync(path.resolve(__dirname,bridge?'../ReviewBridgeRules/firestore.rules':'../firestore.rules'),'utf8')}});
 try {
  await env.clearFirestore();
  const A=env.authenticatedContext('a',{email_verified:true,...(review?{reviewQA:true}:{})}).firestore(), B=env.authenticatedContext('b',{email_verified:true,...(review?{reviewQA:true}:{})}).firestore(), C=env.authenticatedContext('c',{email_verified:true,...(review?{reviewQA:true}:{})}).firestore(), unverified=env.authenticatedContext('b',{email_verified:false,...(review?{reviewQA:true}:{})}).firestore();
  await env.withSecurityRulesDisabled(async ctx=>{
   const db=ctx.firestore();
   await setDoc(doc(db,rec),{reviewQA:review,title:'Record',createdBy:'a',memberIDs:['a','b'],updatedAt:now});
   if(review){await setDoc(doc(db,'reviewQARecords/r'),{});for(const uid of ['a','b','c'])await setDoc(doc(db,'reviewQAAccounts/'+uid),{});}
   await setDoc(doc(db,entCollection+'/a'),entitlement('a'));
   for(const id of playerIDs) await setDoc(doc(db,rec+'/players/'+id),{name:id,createdAt:now});
   await setDoc(doc(db,result('legacy')),dataResult());
   await setDoc(doc(db,result('a-own')),dataResult('a'));
  });
  await ok(getDoc(doc(B,result('legacy'))),'free member reads legacy');
  await deny(getDoc(doc(C,result('legacy'))),'outsider denied');
  await deny(getDoc(doc(unverified,result('legacy'))),'unverified denied');
  await ok(getDoc(doc(A,entCollection+'/a')),'owner sees own status');
  await deny(getDoc(doc(B,entCollection+'/a')),'other status denied');
  await deny(setDoc(doc(B,entCollection+'/b'),entitlement('b')),'client self-grant denied');
  const createResult=(db,id,uid)=>{
   const b=writeBatch(db);b.update(doc(db,rec),{catalogRevision:rev(),updatedAt:now});
   b.set(doc(db,result(id)),dataResult(uid));return b.commit();
  };
  await ok(createResult(B,'b-own','b'),'free member creates own result');
  await deny(createResult(B,'fake','a'),'cannot claim other author');
  await deny(createResult(B,'absent',null),'cannot omit author');
  await ok(updateDoc(doc(B,result('b-own')),{title:'Corrected'}),'free member edits own result');
  await deny(updateDoc(doc(B,result('b-own')),{createdBy:'a'}),'author immutable');
  await deny(updateDoc(doc(B,result('a-own')),{title:'Other'}),'free member cannot edit other result');
  await deny(updateDoc(doc(B,result('legacy')),{title:'Legacy'}),'legacy result admin-only');
  await deny(deleteDoc(doc(B,result('b-own'))),'free member cannot delete own result');
  await ok(updateDoc(doc(A,result('legacy')),{title:'Paid admin'}),'paid admin legacy update');
  await ok(updateDoc(doc(A,result('b-own')),{title:'Paid admin other'}),'paid admin other update');
  await deny(updateDoc(doc(A,result('b-own')),{createdBy:'a'}),'paid admin cannot change author');
  const addPlayer=(db,id)=>{
   const b=writeBatch(db);b.update(doc(db,rec),{catalogRevision:rev(),updatedAt:now});b.set(doc(db,rec+'/players/'+id),{name:id,createdAt:now});return b.commit();
  };
  await deny(addPlayer(B,'p5'),'free member cannot manage players');
  await ok(addPlayer(A,'p5'),'paid owner player management');
  await deny(updateDoc(doc(B,rec),{title:'Forged admin'}),'free member cannot manage record');
  await ok(updateDoc(doc(A,rec),{title:'Paid admin record'}),'paid owner manages record title');
  function writeRound(db,id,n,author,create){
    const b=writeBatch(db);b.update(doc(db,result(id)),{roundWriteRevision:rev()});
    const roundRef=doc(db,round(id,n));
    const r={gameRecordID:'r',gameResultID:id,roundNumber:1,playerIDs,scoreRevision:rev(),createdBy:author};
    if(create)b.set(roundRef,r); else b.update(roundRef,{scoreRevision:r.scoreRevision,playerIDs});
    for(let i=0;i<4;i++){const sc={gameRecordID:'r',gameResultID:id,gameRoundID:n,playerID:playerIDs[i],points:[300,280,220,200][i],isResting:false,updatedAt:now}; const ref=doc(db,round(id,n)+'/scores/'+playerIDs[i]); if(create)b.set(ref,sc);else b.update(ref,{points:sc.points+1,updatedAt:now});}
    return b.commit();
  }
  await ok(writeRound(B,'b-own','n1','b',true),'free own result creates four scores atomically');
  await ok(writeRound(B,'b-own','n1','b',false),'free own round edits four scores atomically');
  await deny(writeRound(B,'a-own','n1','b',true),'free no rounds in other result');
  await deny(writeRound(B,'legacy','n1','b',true),'free no modification of legacy result');
  await deny(writeRound(B,'b-own','forged','a',true),'round author spoof denied');
  await ok(writeRound(A,'b-own','n1','b',false),'paid owner edits member scores');
  await deny(updateDoc(doc(B,round('b-own')),{createdBy:'a'}),'round author immutable');
  await ok(writeRound(A,'b-own','n2','a',true),'paid admin can add round to other result');
  await deny(writeRound(B,'b-own','n2','a',false),'free result author cannot edit other-created round');
  await env.withSecurityRulesDisabled(async ctx=>{await setDoc(doc(ctx.firestore(),entCollection+'/b'),entitlement('b'));await setDoc(doc(ctx.firestore(),entCollection+'/a'),entitlement('a','active',expired));});
  await deny(addPlayer(B,'p6'),'paid nonowner cannot manage group');
  await ok(addPlayer(A,'p6'),'expired owner manages players');
  await ok(updateDoc(doc(A,result('legacy')),{title:'Expired admin'}),'expired owner edits legacy result');
  await ok(createResult(B,'b-expired','b'),'free/member result add despite owner expiry');
  await ok(createResult(A,'a-expired','a'),'expired owner uses free result create');
  await ok(writeRound(A,'a-expired','n1','a',true),'expired owner creates own scores');
  await env.withSecurityRulesDisabled(async ctx=>{const db=ctx.firestore();await setDoc(doc(db,entCollection+'/a'),{...entitlement('a'),extra:true});});
  await ok(addPlayer(A,'p7'),'malformed entitlement does not affect owner management');
  await env.withSecurityRulesDisabled(async ctx=>{await setDoc(doc(ctx.firestore(),entCollection+'/a'),entitlement('a','grace'));});
  await ok(addPlayer(A,'p8'),'verified grace owner access');
  await env.withSecurityRulesDisabled(async ctx=>{await deleteDoc(doc(ctx.firestore(),entCollection+'/a'));});
  await ok(addPlayer(A,'p9'),'missing entitlement free owner management');
  await ok(updateDoc(doc(A,rec),{title:'Free owner record'}),'free owner can manage record');
  await ok(updateDoc(doc(A,result('b-own')),{title:'Free owner corrects result'}),'free owner may edit member result');
  await ok(writeRound(A,'b-own','n1','b',false),'free owner may edit member scores');
  await deny(updateDoc(doc(B,rec),{createdBy:'b'}),'paid member cannot self-promote');
  if(review){const forged=env.authenticatedContext('a',{email_verified:true}).firestore();await deny(updateDoc(doc(forged,rec),{title:'stale claim'}),'QA marker without signed claim denied');const impostor=env.authenticatedContext('not-listed',{email_verified:true,reviewQA:true}).firestore();await deny(updateDoc(doc(impostor,rec),{title:'forged marker'}),'signed review claim without allowlist denied');}
  await deny(deleteDoc(doc(A,result('b-own'))),'free owner direct parent-only delete denied');
  await deny(deleteDoc(doc(A,round('b-own'))),'free owner direct round delete denied');
  await deny(deleteDoc(doc(A,round('b-own')+'/scores/p1')),'free owner direct score delete denied');
  await env.withSecurityRulesDisabled(async ctx=>{
   const db=ctx.firestore();
   await setDoc(doc(db,rec+'/resultDeletionLocks/dead'),{uid:'a',completed:true});
   await setDoc(doc(db,rec+'/resultDeletionLocks/b-own'),{uid:'a',completed:true});
   await setDoc(doc(db,rec+'/roundDeletionLocks/a-expired/rounds/n1'),{uid:'a',completed:true});
  });
  await deny(createResult(B,'dead','b'),'deleted result ID cannot be revived');
  await deny(updateDoc(doc(A,result('b-own')),{title:'Tombstone'}),'free owner update blocked for locked result');
  await deny(writeRound(A,'b-own','n1','b',false),'locked result score write denied');
  await deny(writeRound(A,'a-expired','n1','a',false),'deleted round tombstone blocks update');
  if(bridge){
   const ordinaryA=env.authenticatedContext('legacy-a',{email_verified:true}).firestore(), ordinaryB=env.authenticatedContext('legacy-b',{email_verified:true}).firestore();
   const legacy='gameRecords/legacy-root';
   await ok(setDoc(doc(ordinaryA,legacy),{title:'Legacy ordinary',createdBy:'legacy-a',memberIDs:['legacy-a'],inviteCode:'ABCD2345',updatedAt:now}),'bridge preserves v1 ordinary direct record create without contract');
   await ok(updateDoc(doc(ordinaryA,legacy),{title:'Legacy owner edit'}),'bridge preserves v1 ordinary title edit');
   await ok(setDoc(doc(ordinaryB,legacy+'/pendingMembers/legacy-b'),{memberID:'legacy-b',requestedAt:now}),'bridge preserves v1 ordinary direct join');
   const approve=writeBatch(ordinaryA);approve.update(doc(ordinaryA,legacy),{memberIDs:['legacy-a','legacy-b'],updatedAt:now});approve.delete(doc(ordinaryA,legacy+'/pendingMembers/legacy-b'));
   await ok(approve.commit(),'bridge preserves v1 ordinary direct approval');
   await deny(updateDoc(doc(ordinaryB,legacy),{createdBy:'legacy-b'}),'legacy member cannot self-promote');
   await ok(setDoc(doc(ordinaryA,legacy+'/players/p'),{name:'Legacy player'}),'bridge preserves v1 player CRUD');
   await deny(setDoc(doc(ordinaryA,rec+'/players/cross'),{name:'Cross domain'}),'ordinary legacy cannot write QA children');
   await deny(getDoc(doc(ordinaryA,rec+'/players/p1')),'ordinary legacy cannot read QA children');
   await deny(updateDoc(doc(A,legacy),{title:'QA to ordinary'}),'QA cannot modify ordinary legacy');
   await deny(getDoc(doc(A,legacy+'/players/p')),'QA cannot read ordinary legacy children');
  }
  console.log('TOTAL',passes);
 } finally {await env.cleanup();}
}
main().catch(e=>{console.error(e.code||e.message);process.exitCode=1});
