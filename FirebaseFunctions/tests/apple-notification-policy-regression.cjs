//
//  apple-notification-policy-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Pure, synthetic protocol tests. Fake dependencies exist only here; they do
// not verify Apple signatures or prove readiness of Apple credentials/network.
const assert=require("node:assert/strict");
const {processAppleNotification}=require("../lib/subscriptions/notificationPolicy");
const body={signedPayload:"synthetic.fake.signature"};
const events={renewal:{notificationUUID:"11111111-aaaa-bbbb-cccc-111111111111",
  notificationType:"DID_RENEW",environment:"Production",originalTransactionId:"1234567890"},
 refund:{notificationUUID:"22222222-aaaa-bbbb-cccc-222222222222",
  notificationType:"REFUND",environment:"Production",originalTransactionId:"1234567890"},
 revoke:{notificationUUID:"33333333-aaaa-bbbb-cccc-333333333333",
  notificationType:"REVOKE",environment:"Production",originalTransactionId:"1234567890"}};
let n=0;
const ok=(label)=>console.log(`PASS ${++n} ${label}`);
function harness(){
 const markers=new Map();let event=events.renewal, latestStatus="active", bound=true;
 let authState, watermark, verifierFails=false,reconcileFails=false, completeFails=false, releaseFails=false;
 let reconcileHook, verifyCalls=0,reconcileCalls=0,claimCalls=0;
 const deps={
  verify:async()=>{verifyCalls++;if(verifierFails)throw Error("synthetic verification failure");return event;},
  reconcile:async(id,env,minSigned)=>{reconcileCalls++;watermark=minSigned;assert.equal(id,"1234567890");
   assert(["Production","Sandbox"].includes(env));if(reconcileHook)await reconcileHook();
   if(reconcileFails)throw Error("synthetic Apple unavailable");
   if(bound)authState=latestStatus;return {bound};},
  claim:async(key,token)=>{claimCalls++;const row=markers.get(key);if(row?.state==="complete")return "complete";
   if(row?.state==="processing")return "busy";markers.set(key,{state:"processing",token});return "acquired";},
  complete:async(key,token)=>{if(completeFails)throw Error("synthetic lost commit");assert.equal(markers.get(key)?.token,token);markers.set(key,{state:"complete"});},
  release:async(key,token)=>{if(releaseFails)throw Error("synthetic temporary release failure");if(markers.get(key)?.token===token)markers.delete(key);}
 };
 return {deps,markers,send:(b=body,method="POST")=>processAppleNotification(method,b,deps),
  cfg:x=>{if("event"in x)event=x.event;if("latestStatus"in x)latestStatus=x.latestStatus;
   if("bound"in x)bound=x.bound;if("verifyFails"in x)verifierFails=x.verifyFails;
   if("reconcileFails"in x)reconcileFails=x.reconcileFails;if("completeFails"in x)completeFails=x.completeFails;
   if("releaseFails"in x)releaseFails=x.releaseFails;if("hook"in x)reconcileHook=x.hook;},
  stats:()=>({authState,watermark,verifyCalls,reconcileCalls,claimCalls})};
}
(async()=>{
 let h=harness();
 assert.equal(await h.send(body,"GET"),405);assert.equal(h.stats().verifyCalls,0);ok("non-POST rejected before verification");
 for(const b of [null,[],{}, {signedPayload:17},{signedPayload:"not-a-jws"},
  {signedPayload:"a.b.c",environment:"Production"},{signedPayload:"a".repeat(270000)+".b.c"}])assert.equal(await h.send(b),400);
 assert.equal(h.stats().verifyCalls,0);assert.equal(h.stats().claimCalls,0);ok("missing malformed oversized or extra raw metadata rejected before verifier/DB");
 h.cfg({verifyFails:true});assert.equal(await h.send(),503);
 assert.equal(h.stats().claimCalls,0);assert.equal(h.stats().reconcileCalls,0);ok("invalid signature/config/verification outage cannot write marker or entitlement");
 h=harness();h.cfg({event:{...events.renewal,notificationUUID:"../bad"}});
 assert.equal(await h.send(),400);assert.equal(h.stats().claimCalls,0);ok("malformed verifier output denied");
 h=harness();h.cfg({event:{...events.renewal,environment:"Wrong"}});
 assert.equal(await h.send(),400);assert.equal(h.stats().claimCalls,0);ok("wrong environment denied");
 h=harness();h.cfg({event:{...events.renewal,minimumSignedMillis:-1}});
 assert.equal(await h.send(),400);assert.equal(h.stats().claimCalls,0);ok("malformed verifier watermark denied");
 h=harness();h.cfg({event:{...events.renewal,originalTransactionId:undefined}});
 assert.equal(await h.send(),400);assert.equal(h.stats().claimCalls,0);ok("renewal without verified transaction denied before marker");
 h=harness();h.cfg({event:{...events.renewal,minimumSignedMillis:1700000000000}});
 assert.equal(await h.send(),200);assert.equal(h.stats().authState,"active");
 assert.equal(h.stats().watermark,1700000000000);ok("renewal forwards verified minimum signed watermark to latest status reconciliation");
 assert.equal(await h.send(),200);assert.equal(h.stats().reconcileCalls,1);ok("complete UUID duplicate acknowledged without another reconciliation");
 assert.equal(h.markers.size,1);assert.match([...h.markers.keys()][0],/^[0-9a-f]{64}$/);ok("hashed event dedup key only");
 h.cfg({event:events.refund,latestStatus:"revoked"});assert.equal(await h.send(),200);assert.equal(h.stats().authState,"revoked");ok("refund fetches current state to revoke");
 h.cfg({event:{...events.renewal,notificationUUID:"44444444-aaaa-bbbb-cccc-444444444444"},latestStatus:"revoked"});
 assert.equal(await h.send(),200);assert.equal(h.stats().authState,"revoked");ok("late old renewal event does not reactivate revoked latest state");
 h.cfg({event:events.revoke,latestStatus:"active"});assert.equal(await h.send(),200);assert.equal(h.stats().authState,"active");ok("late old revoke does not override authoritative newer active state");
 h=harness();h.cfg({bound:false});assert.equal(await h.send(),200);assert.equal(h.stats().authState,undefined);ok("unbound transaction never grants entitlement");
 h=harness();h.cfg({event:{notificationUUID:events.renewal.notificationUUID,notificationType:"TEST",environment:"Sandbox"}});
 assert.equal(await h.send(),200);assert.equal(h.stats().reconcileCalls,0);ok("legitimate signed TEST without transaction acknowledged without entitlement");
 h=harness();assert.equal(await h.send(),200);h.cfg({event:{...events.renewal,environment:"Sandbox"}});
 assert.equal(await h.send(),200);assert.equal(h.stats().reconcileCalls,2);ok("same UUID in distinct verified environments separate dedup keys");
 h=harness();h.cfg({reconcileFails:true});assert.equal(await h.send(),503);
 assert.equal(h.markers.size,0);h.cfg({reconcileFails:false});assert.equal(await h.send(),200);ok("failed latest API query not acknowledged; subsequent retry succeeds");
 h=harness();h.cfg({completeFails:true});assert.equal(await h.send(),503);
 h.cfg({completeFails:false});assert.equal(await h.send(),200);assert.equal(h.stats().reconcileCalls,2);ok("completion commit loss safely retries latest state");
 h=harness();h.cfg({reconcileFails:true,releaseFails:true});assert.equal(await h.send(),503);
 assert.equal(await h.send(),503);ok("release failure/busy lease is not acknowledged");
 h=harness();let unblock;const gate=new Promise(resolve=>{unblock=resolve;});let entered;
 const reached=new Promise(resolve=>{entered=resolve;});h.cfg({hook:async()=>{entered();await gate;}});
 const first=h.send();await reached;assert.equal(await h.send(),503);unblock();assert.equal(await first,200);
 assert.equal(await h.send(),200);assert.equal(h.stats().reconcileCalls,1);ok("concurrent duplicate busy then complete, one reconciliation");
 console.log(`TOTAL ${n}`);
})().catch(e=>{console.error("FAIL synthetic notification policy",e.message);process.exitCode=1;});
