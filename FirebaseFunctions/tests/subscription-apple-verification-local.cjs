//
//  subscription-apple-verification-local.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),{randomUUID}=require('node:crypto');
const {SignedDataVerifier,Environment}=require('@apple/app-store-server-library');
const {normalizeVerifiedTransaction,normalizeVerifiedStatus,officialAppleAdapter}=require('../lib/subscriptions/apple');
const {chooseChain,aggregateChains}=require('../lib/subscriptions/entitlements');
const now=Date.now(),token=randomUUID(),base={environment:'Sandbox',bundleId:'dev.yumori.MahjongRate',originalTransactionId:'100001',appAccountToken:token,productId:'dev.yumori.MahjongRate.subscription.monthly',type:'Auto-Renewable Subscription',inAppOwnershipType:'PURCHASED',signedDate:now-2000,expiresDate:now+3600000};
const renew={environment:'Sandbox',originalTransactionId:base.originalTransactionId,productId:base.productId,signedDate:now-1000,gracePeriodExpiresDate:now+5400000,appAccountToken:token};
let count=0;const check=(label,f)=>{f();console.log('PASS',++count,label)};
(async()=>{
 check('official appAccountToken product/bundle/environment identity',()=>assert.equal(normalizeVerifiedTransaction(base,'Sandbox').appAccountToken,token));
 for(const [key,value] of [['bundleId','dev.other'],['environment','Production'],['originalTransactionId','../x'],['appAccountToken',null],['productId','wrong'],['type','Consumable'],['inAppOwnershipType','FAMILY_SHARED'],['signedDate',NaN]])check('verified field mismatch denied: '+key,()=>assert.throws(()=>normalizeVerifiedTransaction({...base,[key]:value},'Sandbox')));
 for(const [n,status] of [[1,'active'],[2,'expired'],[3,'billingRetry'],[4,'grace'],[5,'revoked']])check('Apple status '+n,()=>{const x=normalizeVerifiedStatus(base,renew,n,'Sandbox',now);assert.equal(x.status,status);assert.equal(x.validUntilMillis,n===4?renew.gracePeriodExpiresDate:base.expiresDate);assert.equal(x.signedAtMillis,renew.signedDate)});
 check('grace missing signed renewal denied',()=>assert.throws(()=>normalizeVerifiedStatus(base,undefined,4,'Sandbox',now)));
 check('unmatched renewal original chain denied',()=>assert.throws(()=>normalizeVerifiedStatus(base,{...renew,originalTransactionId:'2'},1,'Sandbox',now)));
 check('refund/revocation wins nominal active',()=>assert.equal(normalizeVerifiedStatus({...base,revocationDate:now-1},renew,1,'Sandbox',now).status,'revoked'));
 check('unknown status denied',()=>assert.throws(()=>normalizeVerifiedStatus(base,renew,7,'Sandbox',now)));
 const active={...normalizeVerifiedStatus(base,renew,1,'Sandbox',now),uid:'fixture'},revoked={...active,status:'revoked',signedAtMillis:active.signedAtMillis+1,refreshStartedMillis:now+1};
 check('late stale active cannot overwrite newer revoke',()=>assert.deepEqual(chooseChain(revoked,active),revoked));
 check('equal signed watermark inactive wins regardless order',()=>{const e={...revoked,signedAtMillis:active.signedAtMillis};assert.deepEqual(chooseChain(active,e),e);assert.deepEqual(chooseChain(e,active),e)});
 check('other active chain survives revoked chain',()=>assert.equal(aggregateChains([revoked,{...active,originalTransactionId:'100002'}],now).status,'active'));
 check('expired active converted to nonpaid',()=>assert.equal(aggregateChains([{...active,validUntilMillis:now-1}],now).status,'expired'));
 check('production adapter strictly unavailable without explicit configuration',()=>{for(const k of ['MAHJONG_APPLE_SUBSCRIPTION_ENABLED','MAHJONG_APPLE_PRIVATE_KEY','MAHJONG_APPLE_ENVIRONMENT'])delete process.env[k];assert.throws(()=>officialAppleAdapter())});
 // Actual official verifier, public Apple roots, malformed/untrusted signatures.
 // Invalid compact JWS is rejected before any online certificate query.
 const roots=['AppleIncRootCertificate.cer','AppleRootCA-G2.cer','AppleRootCA-G3.cer'].map(n=>fs.readFileSync(path.join(__dirname,'../apple-certificates',n)));
 const verifier=new SignedDataVerifier(roots,true,Environment.SANDBOX,base.bundleId);
 const bad=[ 'not-jws',Buffer.from(JSON.stringify({alg:'none'})).toString('base64url')+'.'+Buffer.from(JSON.stringify(base)).toString('base64url')+'.invalid' ];
 for(const jws of bad){await assert.rejects(()=>verifier.verifyAndDecodeTransaction(jws));console.log('PASS',++count,'official verifier rejects malformed/untrusted JWS')}
 console.log('TOTAL',count);
})().catch(e=>{console.error(e.code||e.message);process.exitCode=1});
