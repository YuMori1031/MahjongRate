//
//  subscription-entitlement-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Unit tests by default; optional --demo-wire runs only on explicit local demo.
// No Apple verification, StoreKit, real service, or production receipt ingestion.
const assert = require("node:assert/strict");
const {Timestamp} = require("firebase-admin/firestore");
const {hasVerifiedAdFreeEntitlement, requireVerifiedAdFreeEntitlement} =
  require("../lib/cleanup/subscriptionEntitlement");
const now = new Timestamp(1700000000, 500000000);
const uid = "synthetic-owner";
const before = new Timestamp(1700000000, 499999999);
const after = new Timestamp(1700000000, 500000001);
const good = {schemaVersion:1, uid, status:"active", validUntil:after,
  verifiedAt:before};
let passed = 0;
function check(label, result) {
  assert(result, label);
  console.log(`PASS ${++passed} ${label}`);
}
function valid(row, actor=uid, time=now) {
  return hasVerifiedAdFreeEntitlement(row, actor, time);
}
check("active exact schema", valid(good));
check("grace before expiry", valid({...good,status:"grace"}));
check("nanosecond before expiry accepted", valid(good));
check("expiry equality denied", !valid({...good,validUntil:now}));
check("expired active denied", !valid({...good,validUntil:before}));
check("expired grace denied", !valid({...good,status:"grace",validUntil:now}));
check("revoked denied", !valid({...good,status:"revoked"}));
check("unknown or cancelled state denied", !valid({...good,status:"cancelled"}));
check("wrong UID denied", !valid(good,"synthetic-other"));
check("missing UID denied", !valid({...good,uid:undefined}));
check("invalid UID path denied", !valid({...good,uid:"a/b"},"a/b"));
check("invalid UID backslash denied", !valid({...good,uid:"a\\b"},"a\\b"));
check("invalid dot UID denied", !valid({...good,uid:".."},".."));
check("missing doc denied", !valid(undefined));
check("unknown field denied", !valid({...good,appleVerified:true}));
check("unrecognized schema denied", !valid({...good,schemaVersion:2}));
check("schema type mismatch denied", !valid({...good,schemaVersion:"1"}));
check("numeric date denied", !valid({...good,validUntil:Date.now()}));
check("timestamp-like plain object denied", !valid({...good,validUntil:{seconds:after.seconds,nanoseconds:0}}));
check("future verifiedAt denied", !valid({...good,verifiedAt:after}));
check("verification exactly now accepted", valid({...good,verifiedAt:now}));
check("epoch verification denied", !valid({...good,verifiedAt:new Timestamp(0,0)}));
check("negative verification denied", !valid({...good,verifiedAt:new Timestamp(-1,0)}));
check("invalid now type denied", !valid(good,uid,Date.now()));
console.log(`PURE TOTAL ${passed}`);

async function demoWire() {
  const p=process.env.GCLOUD_PROJECT;
  if (!p || !/^demo-[a-z0-9-]+$/.test(p) ||
      !/^127\.0\.0\.1:\d+$/.test(process.env.FIRESTORE_EMULATOR_HOST||"")) {
    throw Error("Explicit loopback demo project required");
  }
  const {randomUUID}=require("node:crypto");
  const {initializeApp,deleteApp}=require("firebase-admin/app");
  const {getFirestore}=require("firebase-admin/firestore");
  const app=initializeApp({projectId:p});
  const db=getFirestore(app);
  const owner=`synthetic-entitlement-${randomUUID()}`;
  const ent=db.collection("subscriptionEntitlements").doc(owner);
  const sentinel=db.collection("subscriptionTestFixture").doc(owner);
  const run=()=>db.runTransaction(async tx=>{
    await requireVerifiedAdFreeEntitlement(tx,owner);
    tx.set(sentinel,{ok:true});
  });
  const rejected=async(label)=>{
    await assert.rejects(run,e=>e.code==="failed-precondition");
    check(label,!(await sentinel.get()).exists);
  };
  try {
    await rejected("missing entitlement prevents transaction write");
    const realNow=Timestamp.now();
    const future=new Timestamp(realNow.seconds+240,realNow.nanoseconds);
    const fixture={schemaVersion:1,uid:owner,status:"active",
      verifiedAt:realNow,validUntil:future};
    await ent.set(fixture);await run();
    check("verified fixture permits ad-free fixture transaction",(await sentinel.get()).exists);
    await sentinel.delete();await ent.set({...fixture,status:"grace"});await run();
    check("grace fixture permits ad-free fixture transaction",(await sentinel.get()).exists);
    await sentinel.delete();await ent.set({...fixture,status:"revoked"});
    await rejected("revoked fixture prevents write");
    await ent.set({...fixture,validUntil:new Timestamp(realNow.seconds-1,0)});
    await rejected("expired fixture prevents write");
    await ent.set({...fixture,uid:"different"});await rejected("wrong owner denied");
    await ent.set({...fixture,verifiedAt:future});await rejected("future verification denied");
    await ent.set({...fixture,extra:"unknown"});await rejected("malformed extra field denied");
    console.log(`TOTAL ${passed}`);
  } finally {
    await sentinel.delete();await ent.delete();await db.terminate();await deleteApp(app);
  }
}
if(process.argv.includes("--demo-wire")) demoWire().catch(e=>{
  console.error("Synthetic entitlement test failed", e.code||e.message);process.exitCode=1;
});
