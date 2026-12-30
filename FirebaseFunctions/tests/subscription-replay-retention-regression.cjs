//
//  subscription-replay-retention-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const assert=require('node:assert/strict'),{randomUUID,randomInt}=require('node:crypto');
assert.equal(process.env.GCLOUD_PROJECT,'demo-mahjongrate-subscription');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST,'127.0.0.1:18080');
assert(!process.env.GOOGLE_APPLICATION_CREDENTIALS&&!process.env.FIREBASE_TOKEN);
const {initializeApp}=require('firebase-admin/app');
const {getFirestore,Timestamp}=require('firebase-admin/firestore');
initializeApp({projectId:process.env.GCLOUD_PROJECT});const db=getFirestore();
const {issueTokenCore,syncCore,reconcileCore}=require('../lib/subscriptions/entitlements');
const {retireSubscription,replayRef,sweepReplayTombstones}=require('../lib/subscriptions/replayRetention');
const {subscriptionCollection:col}=require('../lib/subscriptions/reviewSubscriptionScope');
const nonce=randomUUID(),now=Date.now(), retention=30*86400000;
const users=['a','b','qa','bad','race'].map(s=>'retention-'+s+'-'+nonce),refs=[],cleanup=[];
const ref=path=>{const d=db.doc(path);refs.push(d);return d;};
const chain=()=>String(Date.now())+String(randomInt(1e8));let n=0;
const pass=s=>console.log('PASS',++n,s);
const state=(id,token,expiry=now+3600000)=>({environment:'Sandbox',originalTransactionId:id,appAccountToken:token,productID:'dev.yumori.MahjongRate.subscription.monthly',status:'active',validUntilMillis:expiry,signedAtMillis:now-1000,refreshStartedMillis:now});
const fake=(s,latest=s)=>{let count=0;return{verifyTransaction:async()=>s,latestSubscription:async()=>{count++;return typeof latest==='function'?latest():latest},calls:()=>count}};
const entitlement=(u,d='ordinary')=>ref(col(d,'Entitlements')+'/'+u);
const tokenDoc=(u,d)=>ref(col(d,'AccountTokens')+'/'+u);
const reverseDoc=(t,d)=>ref(col(d,'TokenOwners')+'/'+t);
const bindingDoc=(s,d)=>ref(col(d,'TransactionOwners')+'/Sandbox:'+s.originalTransactionId);
const chainDoc=(u,s,d)=>ref(col(d,'States')+'/'+u+'/chains/Sandbox:'+s.originalTransactionId);
const tomb=(d,k,v)=>{const r=replayRef(db,d,k,v);refs.push(r);return r};
const retire=(uid,domain)=>db.runTransaction(tx=>retireSubscription(tx,uid,domain,now));
async function bind(u,d,expiry){
 const t=await issueTokenCore(u,d),s=state(chain(),t,expiry);await syncCore(u,'local fixture',fake(s),d);
 tokenDoc(u,d);reverseDoc(t,d);bindingDoc(s,d);chainDoc(u,s,d);entitlement(u,d);
 return s;
}
async function assertRetired(u,s,d,expiry){
 for(const r of [tokenDoc(u,d),reverseDoc(s.appAccountToken,d),bindingDoc(s,d),chainDoc(u,s,d),entitlement(u,d)])assert(!(await r.get()).exists);
 for(const [k,v] of [['token',s.appAccountToken],['chain','Sandbox:'+s.originalTransactionId]]){
  const row=(await tomb(d,k,v).get()).data();
  assert.deepEqual(Object.keys(row).sort(),['expiresAt','schemaVersion']);assert.equal(row.schemaVersion,1);
  assert.equal(row.expiresAt.toMillis(),expiry);
 }
}
(async()=>{
 const [a,b,qa,bad,race]=users;
 for(const u of users)await ref('members/'+u).set({name:'Synthetic'});
 await ref('reviewQAAccounts/'+qa).set({});
 const s=await bind(a,'ordinary',now+3600000), rs=await bind(qa,'review',now+7200000);
 await ref('accountDeletionLocks/'+a).set({completed:false});
 await retire(a,'ordinary');await assertRetired(a,s,'ordinary',now+3600000+retention);
 assert((await entitlement(qa,'review').get()).exists);
 pass('ordinary retirement removes raw UID/token/chain/grant; exact minimal expiry hashes');
 await retire(a,'ordinary');await assertRetired(a,s,'ordinary',now+3600000+retention);
 pass('retry is idempotent and retention not extended');
 const revived=fake({...s,validUntilMillis:now+86400000});
 assert.deepEqual(await reconcileCore(s.originalTransactionId,'Sandbox',revived),{bound:false});assert.equal(revived.calls(),0);
 await assert.rejects(()=>issueTokenCore(a));
 pass('late Apple renewal does not query or recreate removed binding');
 const t=await issueTokenCore(b);tokenDoc(b,'ordinary');reverseDoc(t,'ordinary');assert.notEqual(t,s.appAccountToken);
 const replay=fake(s);await assert.rejects(()=>syncCore(b,'old signed fixture',replay));assert.equal(replay.calls(),0);assert(!(await entitlement(b).get()).exists);
 pass('new UID cannot claim prior signed token before Apple API');
 const mix=fake({...s,appAccountToken:t});await assert.rejects(()=>syncCore(b,'local conflicting chain fixture',mix));assert.equal(mix.calls(),0);
 pass('chain tombstone rejects conflicting old chain even with matching new token');
 const other=tomb('ordinary','token',rs.appAccountToken);assert(!(await other.get()).exists);
 await ref('accountDeletionLocks/'+qa).set({completed:false,reviewQA:true});
 await retire(qa,'review');await assertRetired(qa,rs,'review',now+7200000+retention);
 assert(!(await other.get()).exists);
 pass('review scope only, ordinary namespace not contaminated');
 const r=await bind(race,'ordinary',now+1800000);
 let resume;const wait=new Promise(resolve=>{resume=resolve});
 let entered;const start=new Promise(resolve=>{entered=resolve});
 const notification=reconcileCore(r.originalTransactionId,'Sandbox',fake(r,async()=>{entered();await wait;return {...r,signedAtMillis:now+10,validUntilMillis:now+7200000}}));
 await start;await ref('accountDeletionLocks/'+race).set({completed:false});await retire(race,'ordinary');resume();
 assert.deepEqual(await notification,{bound:true,status:'deleted'});await assertRetired(race,r,'ordinary',now+1800000+retention);
 pass('in-flight notification cannot recreate grant after deletion lock+purge');
 const invalid=await bind(bad,'ordinary',now+40000);await bindingDoc(invalid,'ordinary').update({appAccountToken:randomUUID()});await ref('accountDeletionLocks/'+bad).set({completed:false});
 await assert.rejects(()=>retire(bad,'ordinary'));assert((await entitlement(bad).get()).exists);assert((await chainDoc(bad,invalid,'ordinary').get()).exists);
 pass('malformed owner mapping fails closed without partial ledger purge');
 const oldExpiry=now+retention+3600001;
 assert.equal(await sweepReplayTombstones(db,'ordinary',oldExpiry),4);
 assert(!(await tomb('ordinary','token',s.appAccountToken).get()).exists);
 assert((await tomb('review','token',rs.appAccountToken).get()).exists);
 const after=fake({...s,validUntilMillis:now+99999999});await assert.rejects(()=>syncCore(b,'old valid signature fixture after expiry',after));assert.equal(after.calls(),0);
 assert.deepEqual(await reconcileCore(s.originalTransactionId,'Sandbox',after),{bound:false});
 pass('bounded expired sweep physically deletes ordinary hashes; old token still denied');
 const future=tomb('ordinary','chain','Sandbox:'+chain());await future.set({schemaVersion:1,expiresAt:Timestamp.fromMillis(now+retention+99999999)});
 const malformed=tomb('ordinary','chain','Sandbox:'+chain());await malformed.set({schemaVersion:1,expiresAt:Timestamp.fromMillis(now-1),unexpected:true});
 assert.equal(await sweepReplayTombstones(db,'ordinary',now),0);assert((await malformed.get()).exists);assert((await future.get()).exists);
 pass('sweep preserves unexpired and malformed unknown data');
 console.log('TOTAL',n);
})().catch(e=>{console.error('STOP',e.code||e.message);process.exitCode=1}).finally(async()=>{for(const r of refs.reverse())await r.delete();await db.terminate()});
