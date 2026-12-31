//
//  retention-maintenance-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const assert=require('node:assert/strict'),{randomUUID,createHash}=require('node:crypto'),fs=require('node:fs');
const project=process.env.GCLOUD_PROJECT;assert.equal(project,'demo-mahjongrate-subscription');
for(const [k,v]of [['FIRESTORE_EMULATOR_HOST','127.0.0.1:18080'],['FIREBASE_AUTH_EMULATOR_HOST','127.0.0.1:19099'],['FIREBASE_STORAGE_EMULATOR_HOST','127.0.0.1:19199']])assert.equal(process.env[k],v);
assert(!process.env.GOOGLE_APPLICATION_CREDENTIALS&&!process.env.FIREBASE_TOKEN);
const {initializeApp}=require('firebase-admin/app'),{getFirestore,Timestamp}=require('firebase-admin/firestore'),{getAuth}=require('firebase-admin/auth'),{getStorage}=require('firebase-admin/storage');
initializeApp({projectId:project,storageBucket:project+'.appspot.com'});const db=getFirestore(),auth=getAuth(),bucket=getStorage().bucket();
const {runRetentionMaintenance}=require('../lib/scheduled/retentionMaintenance');const {retireCompletedAccountLock}=require('../lib/cleanup/completedAccountLockRetirement');
const now=Date.now(),day=86400000,old=now-31*day,refs=[],users=[],files=[];let n=0;
const pass=s=>console.log('PASS',++n,s),ref=p=>{const r=db.doc(p);refs.push(r);return r},id=()=> 'retention-'+randomUUID(),hash=()=>createHash('sha256').update(randomUUID()).digest('hex');
const policy=ref('retentionMaintenance/control'),gate=ref('retentionMaintenance/daily');
const run=(t=now,a=auth,b=bucket,deadline=Date.now()+60000)=>runRetentionMaintenance(t,deadline,a,db,b);
const allowed=()=>policy.set({schemaVersion:1,enabled:true,globalHold:false});
const tomb=async(domain,stamp,data={})=>{const r=ref((domain==='review'?'reviewSubscription':'subscription')+'ReplayTombstones/'+hash());await r.set({schemaVersion:1,expiresAt:Timestamp.fromMillis(stamp),...data});return r};
const lock=async(uid,stamp=old,data={})=>{const r=ref('accountDeletionLocks/'+uid);await r.set({completed:true,completedAt:Timestamp.fromMillis(stamp),retirementVersion:1,...data});return r};
const exists=async r=>(await r.get()).exists;
(async()=>{
 assert(!(await exists(policy))&&!(await exists(gate)));
 const one=await tomb('ordinary',now-1000);
 assert.equal((await run()).state,'disabled');assert(!(await exists(gate))&&await exists(one));pass('absent control default disabled, no gate or deletion writes');
 await policy.set({schemaVersion:1,enabled:true,globalHold:true});assert.equal((await run()).state,'disabled');assert(!(await exists(gate))&&await exists(one));pass('global legal preservation hold prevents any new gate/deletion');
 await policy.set({schemaVersion:1,enabled:true,globalHold:false,unexpected:true});assert.equal((await run()).state,'disabled');assert(!(await exists(gate)));pass('malformed policy fails closed');
 await allowed();assert.equal((await run(now,auth,bucket,Date.now())).state,'budget');assert(!(await exists(gate)));pass('old hourly workload deadline exhausted, no retention claim');
 const review=await tomb('review',now-5),held=await tomb('ordinary',now-3000,{legalHold:true}),invalid=await tomb('review',now-2000,{schemaVersion:9}),future=await tomb('ordinary',now+10*day);
 const outcome=await Promise.all([run(),run()]);assert.equal(outcome.filter(x=>x.state==='complete').length,1);assert.equal(outcome.filter(x=>x.state==='busy').length,1);assert(!(await exists(one))&&!(await exists(review))&&await exists(held)&&await exists(invalid)&&await exists(future));
 pass('concurrent daily attempts: one owner, both scopes old shape removed, holds/malformed/future preserved');
 assert.equal((await run()).state,'busy');const gateData=(await gate.get()).data();assert.deepEqual(Object.keys(gateData).sort(),['schemaVersion','attemptDay','leaseToken','leaseUntil','ordinaryCursor','reviewCursor','lockCursor'].sort());pass('same-day repeat suppressed; only constant gate/time cursors, no UID fields');
 const backlog=[];for(let i=0;i<28;i++)backlog.push(await tomb('ordinary',now-10000+i));const n2=await run(now+day);assert(n2.ordinaryDeleted<=25&&n2.ordinaryDeleted>=24);assert((await gate.get()).get('ordinaryCursor') instanceof Timestamp);
 const n3=await run(now+2*day);assert(n3.ordinaryDeleted<=25);assert((await Promise.all(backlog.map(exists))).every(x=>!x));assert(await exists(held));pass('bounded replay page cap and timestamp cursor progresses next day');
 // Isolate lock scenarios; only local test maintenance marker reset.
 await gate.delete();const clean=await lock(id(),old-5),pending=await lock(id(),old-4,{completed:false}),qa=await lock(id(),old-3,{reviewQA:true}),recent=await lock(id(),now-29*day),heldLock=await lock(id(),old-2,{legalHold:true});const legacy=ref('accountDeletionLocks/'+id());await legacy.set({completed:true});
 const l=await run();assert.equal(l.locksRetired,1);assert.equal(l.locksRetained,2);assert(!(await exists(clean))&&await exists(pending)&&await exists(qa)&&await exists(recent)&&await exists(heldLock)&&await exists(legacy));pass('completed ordinary only, cap three, pending/QA/recent/legacy/held remain');
 await gate.delete();for(const r of [pending,qa,recent,heldLock,legacy])await r.delete();
 const live=id(),liveLock=await lock(live,old-3);users.push(await auth.createUser({uid:live}));const inv=id(),invLock=await lock(inv,old-2),invDoc=ref('inviteAttempts/'+inv);await invDoc.set({count:1});const rec=id(),recLock=await lock(rec,old-1),recDoc=ref('recordDeletionLocks/'+id());await recDoc.set({uid:rec,completed:true});
 const residual=await run();assert.equal(residual.locksRetired,0);assert.equal(residual.locksRetained,3);assert(await exists(liveLock)&&await exists(invLock)&&await exists(recLock));pass('live Auth, leftover invite attempt, record deletion lock retain account locks');
 await gate.delete();for(const r of [liveLock,invLock,recLock])await r.delete();
 const imageUid=id(),imageLock=await lock(imageUid,old-3),file=bucket.file('profileImages/'+imageUid+'.jpg');files.push(file);await file.save('synthetic residue');
 const profileUid=id(),profileLock=await lock(profileUid,old-2),profileDoc=ref('members/'+profileUid);await profileDoc.set({name:'synthetic'});
 const guardUid=id(),guardLock=await lock(guardUid,old-1,{legalHold:true});
 const res2=await run();assert.equal(res2.locksRetired,0);assert.equal(res2.locksRetained,3);assert(await exists(imageLock)&&await exists(profileLock)&&await exists(guardLock));pass('actual exact Storage object, profile residue and per-lock legalHold preserve locks');
 await gate.delete();for(const r of [imageLock,profileLock,guardLock])await r.delete();
 const raceUid=id(),raceLock=await lock(raceUid);let checks=0;const raceAuth={getUser:async u=>{if(++checks===2)await policy.set({schemaVersion:1,enabled:true,globalHold:true});return auth.getUser(u)}};
 const race=await run(now,raceAuth);assert.equal(race.locksRetired,0);assert(await exists(raceLock));assert.equal(checks,2);pass('legal hold arriving during Auth verification vetoes deletion transaction');
 await allowed();await gate.delete();await raceLock.delete();
 const errorUid=id(),errorLock=await lock(errorUid),errorAuth={getUser:async()=>{throw Object.assign(Error('synthetic error'),{code:'auth/internal-error'})}};
 const fail=await run(now,errorAuth);assert.equal(fail.state,'partial');assert.equal(fail.failed,1);assert(await exists(errorLock));assert.equal((await run(now)).state,'busy');const retry=await run(now+day);assert.equal(retry.locksRetired,1);assert(!(await exists(errorLock)));pass('transient Auth error fails closed, no same-day retry storm, next-day attempt succeeds');
 await gate.delete();
 const malformedID=await lock('x'.repeat(129),old-2),afterMalformed=await lock(id(),old-1);
 const scan=await run();assert.equal(scan.locksRetained,1);assert.equal(scan.locksRetired,1);assert(await exists(malformedID)&&!(await exists(afterMalformed)));pass('malformed overlong UID retained without blocking a later valid lock');
 await gate.delete();
 const safety=id(),safetyLock=await lock(safety);assert.equal(await retireCompletedAccountLock(db,auth,safety,now,{allow:async()=>false,ownedImageExists:async()=>false}),'retained');assert(await exists(safetyLock));pass('explicit per-transaction guard denies retirement');
 // Actual client Rules check for constant control/gate paths in strict and bridge.
 const {initializeTestEnvironment,assertFails}=require('@firebase/rules-unit-testing'),{doc,getDocFromServer,setDoc}=require('firebase/firestore');
 for(const filename of ['../firestore.rules','../ReviewBridgeRules/firestore.rules']){
  const env=await initializeTestEnvironment({projectId:project,firestore:{host:'127.0.0.1',port:18080,rules:fs.readFileSync(filename,'utf8')}});
  try{const store=env.authenticatedContext(id(),{email_verified:true}).firestore();for(const p of ['retentionMaintenance/control','retentionMaintenance/daily']){await assertFails(getDocFromServer(doc(store,p)));await assertFails(setDoc(doc(store,p),{enabled:true}))}}finally{await env.cleanup()}
 }
 pass('strict and review bridge client control/gate reads and writes denied');
 console.log('TOTAL',n);
})().catch(e=>{console.error('STOP',e.code||e.message);process.exitCode=1}).finally(async()=>{for(const r of refs.reverse())await r.delete();for(const f of files)await f.delete({ignoreNotFound:true});for(const u of users)await auth.deleteUser(u.uid);await db.terminate()});
