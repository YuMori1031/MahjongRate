//
//  completed-account-lock-retirement-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const assert=require('node:assert/strict'),{randomUUID}=require('node:crypto');
const project=process.env.GCLOUD_PROJECT;
assert.equal(project,'demo-mahjongrate-subscription');
for(const n of ['FIREBASE_AUTH_EMULATOR_HOST','FIRESTORE_EMULATOR_HOST','FIREBASE_STORAGE_EMULATOR_HOST'])assert.match(process.env[n]||'',/^127\.0\.0\.1:\d+$/);
const {initializeApp}=require('firebase-admin/app'),{getFirestore,Timestamp}=require('firebase-admin/firestore'),{getAuth}=require('firebase-admin/auth');
initializeApp({projectId:project,storageBucket:project+'.appspot.com'});
const db=getFirestore(),auth=getAuth();
const {retireCompletedAccountLock,completedAccountLockRetentionMs}=require('../lib/cleanup/completedAccountLockRetirement');
const {deleteUserDataAndAuth}=require('../lib/cleanup/deleteUserData');
const now=Date.now(),old=Timestamp.fromMillis(now-completedAccountLockRetentionMs),refs=[],users=[];
const path=()=> 'qa-retire-'+randomUUID();
const ref=(p)=>{const r=db.doc(p);refs.push(r);return r;};
const lock=async (uid,data={completed:true,completedAt:old,retirementVersion:1})=>{const l=ref('accountDeletionLocks/'+uid);await l.set(data);return l;};
const run=(uid,au=auth)=>retireCompletedAccountLock(db,au,uid,now);
let c=0;const pass=s=>console.log('PASS '+(++c)+' '+s);
async function keep(label,uid,l,au=auth){assert.equal(await run(uid,au),'retained');assert((await l.get()).exists);pass(label);}
(async()=>{
 const retired=path(),r=await lock(retired);assert.equal(await run(retired),'retired');assert(!(await r.get()).exists);pass('completed version1 at 30d, absent Auth retired');
 assert.equal(await run(retired),'retained');pass('idempotent missing lock');
 const pending=path();await keep('pending lock retained',pending,await lock(pending,{completed:false,completedAt:old,retirementVersion:1}));
 const legacy=path();await keep('legacy complete lacks trustworthy timestamp',legacy,await lock(legacy,{completed:true}));
 const version=path();await keep('unknown cleanup lifecycle version retained',version,await lock(version,{completed:true,completedAt:old,retirementVersion:2}));
 const recent=path();await keep('29d lock retained',recent,await lock(recent,{completed:true,completedAt:Timestamp.fromMillis(now-completedAccountLockRetentionMs+86400000),retirementVersion:1}));
 const invalid=path();await keep('malformed timestamp retained',invalid,await lock(invalid,{completed:true,completedAt:'old',retirementVersion:1}));
 const qa=path();await keep('QA tagged lock retained',qa,await lock(qa,{completed:true,completedAt:old,retirementVersion:1,reviewQA:true}));
 const marker=path();const mark=ref('reviewQAAccounts/'+marker);await mark.set({});await keep('ordinary shape with QA marker retained',marker,await lock(marker));assert((await mark.get()).exists);
 const live=path();users.push(await auth.createUser({uid:live}));await keep('existing Auth user retained',live,await lock(live));
 const residual=path();const member=ref('members/'+residual);await member.set({name:'fixture'});await keep('profile residue retains lock',residual,await lock(residual));assert((await member.get()).exists);
 const ledger=path();const binding=ref('subscriptionTransactionOwners/'+randomUUID());await binding.set({uid:ledger});await keep('raw Apple owner ledger retains lock',ledger,await lock(ledger));assert((await binding.get()).exists);
 const changed=path();const changeLock=await lock(changed);const changingAuth={getUser:async uid=>{await changeLock.update({completed:false});return auth.getUser(uid);}};await keep('lock changed after Auth lookup retained',changed,changeLock,changingAuth);
 const lookup=path();const lookupLock=await lock(lookup);await assert.rejects(()=>run(lookup,{getUser:async()=>{throw Object.assign(Error('fixture'),{code:'auth/internal-error'});}}),/Account absence check failed/);assert((await lookupLock.get()).exists);pass('Auth transient error retains lock');
 const twice=path();const twiceLock=await lock(twice);let checks=0;const secondExists={getUser:async uid=>{checks++;if(checks===2)return {uid};return auth.getUser(uid);}};await keep('second Auth lookup detects account exists',twice,twiceLock,secondExists);assert.equal(checks,2);
 const stamp=path();users.push(await auth.createUser({uid:stamp,emailVerified:true}));const stampLock=ref('accountDeletionLocks/'+stamp);
 await deleteUserDataAndAuth(stamp,false);
 const first=(await stampLock.get()).data();assert.equal(first.completed,true);assert.equal(first.retirementVersion,1);assert(first.completedAt instanceof Timestamp);assert(Math.abs(first.completedAt.toMillis()-Date.now())<60000);
 await deleteUserDataAndAuth(stamp,false);
 assert((await stampLock.get()).get('completedAt').isEqual(first.completedAt));pass('completion timestamp server stamped once, retry does not extend');
 const oldCompleted=path();const oldLock=await lock(oldCompleted,{completed:true});await deleteUserDataAndAuth(oldCompleted,false);assert.equal((await oldLock.get()).get('completedAt'),undefined);pass('legacy completed retry does not backfill timestamp');
})().catch(e=>{console.error('STOP',e.code||e.name,e.message?.startsWith('Account absence')?'absence-check':'');process.exitCode=1;}).finally(async()=>{
 for(const r of refs)await r.delete();
 for(const user of users)try{await auth.deleteUser(user.uid);}catch(e){if(e.code!=='auth/user-not-found')throw e;}
});
