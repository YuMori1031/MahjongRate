//
//  firestore-rules-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Run only against a dedicated loopback demo emulator. No cloud credentials.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const {randomUUID} = require("node:crypto");
const {initializeTestEnvironment, assertSucceeds, assertFails} = require("@firebase/rules-unit-testing");
const {doc, collection, query, where, getDoc, getDocs, setDoc, updateDoc, deleteDoc,
  writeBatch, Timestamp, serverTimestamp, collectionGroup} = require("firebase/firestore");
const {ref, uploadBytes, deleteObject, getBytes} = require("firebase/storage");
const projectId = process.env.GCLOUD_PROJECT;
if (projectId !== "demo-mahjongrate-secure" ||
    process.env.FIRESTORE_EMULATOR_HOST !== "127.0.0.1:18080" ||
    process.env.FIREBASE_STORAGE_EMULATOR_HOST !== "127.0.0.1:19199") throw Error("Dedicated loopback demo required");
const suffix = randomUUID();
const record = "rules-qa-r-"+suffix, other = "rules-qa-other-"+suffix;
const rp = `gameRecords/${record}`, sp = rp+"/gameResults/s", np=sp+"/gameRounds/n";
const p1=np+"/scores/p1", p2=np+"/scores/legacy-p2";
const result = {gameRecordID:record,title:"Synthetic", date:Timestamp.now(),rate:50,basePoints:25000,playerIDs:["p1","p2"]};
const score = (pid,points) => ({gameRecordID:record,gameResultID:"s",gameRoundID:"n",playerID:pid,points,isResting:false});
const rev1="00000000-0000-0000-0000-000000000001", rev2="00000000-0000-0000-0000-000000000002";
async function run() {
 const env = await initializeTestEnvironment({projectId,
   firestore:{host:"127.0.0.1",port:18080,rules:fs.readFileSync("firestore.rules","utf8")},
   storage:{host:"127.0.0.1",port:19199,rules:fs.readFileSync("storage.rules","utf8")}});
 let n=0;
 const ok = async (name, f) => {await assertSucceeds(f()); console.log("PASS",++n,name)};
 const no = async (name, f) => {await assertFails(f()); console.log("PASS",++n,name)};
 try {
  const db = (id,verified=true)=>env.authenticatedContext(id,{email_verified:verified}).firestore();
  const a=db("A"), b=db("B"), c=db("C"), d=db("D"), z=db("Z",false), locked=db("L"), anon=env.unauthenticatedContext().firestore();
  await env.withSecurityRulesDisabled(async ctx=>{
   const f=ctx.firestore();
   await Promise.all([
    setDoc(doc(f,rp),{createdBy:"A",memberIDs:["A","B","L"],inviteCode:"ABCDEFGH",title:"QA",date:Timestamp.now()}),
    setDoc(doc(f,"gameRecords/"+other),{createdBy:"D",memberIDs:["D"],title:"Other",date:Timestamp.now(),inviteCode:"ABCDEFGJ"}),
    setDoc(doc(f,rp+"/pendingMembers/C"),{memberID:"C",requestedAt:Timestamp.now()}),
    setDoc(doc(f,"members/A"),{name:"QA",email:"a@example.invalid",iconPath:"profileImages/A.jpg"}),
    setDoc(doc(f,"members/B"),{name:"B",email:"b@example.invalid"}),
    setDoc(doc(f,"accountDeletionLocks/L"),{createdAt:Timestamp.now()}),
    setDoc(doc(f,sp),result),
    setDoc(doc(f,np),{gameRecordID:record,gameResultID:"s",roundNumber:1}),
    setDoc(doc(f,p1),score("p1",300)),setDoc(doc(f,p2),score("p2",200)),
    setDoc(doc(f,rp+"/players/p1"),{name:"Player"}),
   ]);
  });
  await ok("owner reads group",()=>getDoc(doc(a,rp)));
  await ok("approved member reads group",()=>getDoc(doc(b,rp)));
  await no("pending applicant cannot read group",()=>getDoc(doc(c,rp)));
  await no("outsider cannot read group",()=>getDoc(doc(d,rp)));
  await no("unverified cannot read group",()=>getDoc(doc(z,rp)));
  await no("unauthenticated cannot read group",()=>getDoc(doc(anon,rp)));
  await no("deleting account cannot read group",()=>getDoc(doc(locked,rp)));
  await ok("membership-filtered query allowed",()=>getDocs(query(collection(a,"gameRecords"),where("memberIDs","array-contains","A"))));
  await no("unfiltered query denied",()=>getDocs(collection(a,"gameRecords")));
  await no("old invite direct lookup denied",()=>getDocs(query(collection(c,"gameRecords"),where("inviteCode","==","ABCDEFGH"))));
  await no("member cannot read other record",()=>getDoc(doc(b,"gameRecords/"+other)));
  await ok("own profile read",()=>getDoc(doc(a,"members/A")));
  await no("other profile contains private email",()=>getDoc(doc(a,"members/B")));
  await no("old all members query denied",()=>getDocs(collection(a,"members")));
  await ok("own profile name change",()=>updateDoc(doc(a,"members/A"),{name:"QA2"}));
  await ok("own canonical icon path",()=>updateDoc(doc(a,"members/A"),{iconPath:"profileImages/A.png"}));
  await no("cross-user icon path denied",()=>updateDoc(doc(a,"members/A"),{iconPath:"profileImages/B.jpg"}));
  await no("other user profile overwrite denied",()=>updateDoc(doc(a,"members/B"),{name:"tamper"}));
  await no("direct membership escalation denied",()=>updateDoc(doc(b,rp),{memberIDs:["A","B","D"],createdBy:"B"}));
  await no("owner cannot bypass approval callable",()=>updateDoc(doc(a,rp),{memberIDs:["A","B","C"]}));
  await ok("owner edits record title",()=>updateDoc(doc(a,rp),{title:"QA renamed",updatedAt:serverTimestamp()}));
  await no("member cannot edit record title",()=>updateDoc(doc(b,rp),{title:"tamper"}));
  await ok("member updates record timestamp",()=>updateDoc(doc(b,rp),{updatedAt:serverTimestamp()}));
  await no("direct record deletion denied",()=>deleteDoc(doc(a,rp)));
  await no("direct record creation denied",()=>setDoc(doc(a,"gameRecords/direct-qa"),{createdBy:"A",memberIDs:["A"]}));
  await ok("owner reads pending list",()=>getDocs(collection(a,rp+"/pendingMembers")));
  await no("member cannot read pending list",()=>getDocs(collection(b,rp+"/pendingMembers")));
  await no("outsider cannot create arbitrary pending request",()=>setDoc(doc(d,rp+"/pendingMembers/D"),{memberID:"D"}));
  await no("owner cannot bypass pending callable",()=>deleteDoc(doc(a,rp+"/pendingMembers/C")));
  await ok("member reads score",()=>getDoc(doc(b,p1)));
  await no("pending user cannot read score",()=>getDoc(doc(c,p1)));
  await no("outsider cannot edit score",()=>updateDoc(doc(d,p1),{points:999}));
  await no("old collectionGroup score query denied",()=>getDocs(query(collectionGroup(a,"scores"),where("gameRecordID","==",record))));
  await ok("scoped score query works",()=>getDocs(query(collection(a,np+"/scores"),where("playerID","==","p1"))));
  const catalog=(client,revision,change)=>{
    const batch=writeBatch(client);
    batch.update(doc(client,rp),{catalogRevision:revision,updatedAt:serverTimestamp()});
    change(batch);
    return batch.commit();
  };
  const cat1="00000000-0000-0000-0000-000000000003",cat2="00000000-0000-0000-0000-000000000004";
  const cat3="00000000-0000-0000-0000-000000000005",cat4="00000000-0000-0000-0000-000000000006";
  const cat5="00000000-0000-0000-0000-000000000007",cat6="00000000-0000-0000-0000-000000000008";
  const cat7="00000000-0000-0000-0000-000000000009",cat8="00000000-0000-0000-0000-000000000010";
  await no("player add without catalog revision denied",()=>setDoc(doc(b,rp+"/players/p2"),{name:"Player2"}));
  await ok("member atomic catalog player add",()=>catalog(b,cat1,w=>w.set(doc(b,rp+"/players/p2"),{name:"Player2"})));
  await no("outsider cannot add player",()=>catalog(d,cat2,w=>w.set(doc(d,rp+"/players/x"),{name:"Other"})));
  await no("physical player deletion denied even for owner",()=>deleteDoc(doc(a,rp+"/players/p1")));
  await no("rename without catalog revision denied",()=>updateDoc(doc(b,rp+"/players/p1"),{name:"Renamed"}));
  await ok("member atomic rename advances parent revision",()=>catalog(b,cat7,w=>w.update(doc(b,rp+"/players/p1"),{name:"Renamed"})));
  await ok("member adds unused player",()=>catalog(b,cat2,w=>w.set(doc(b,rp+"/players/p3"),{name:"Unused"})));
  await no("player archive without catalog revision denied",()=>updateDoc(doc(b,rp+"/players/p3"),{archived:true}));
  await ok("archive retains unused player document",()=>catalog(b,cat3,w=>w.update(doc(b,rp+"/players/p3"),{archived:true})));
  const archived=await getDoc(doc(b,rp+"/players/p3"));
  assert(archived.exists() && archived.get("archived")===true && archived.get("name")==="Unused");
  await no("archived player name cannot be modified",()=>catalog(b,cat8,w=>w.update(doc(b,rp+"/players/p3"),{name:"Tampered"})));
  await ok("member adds active player for roster",()=>catalog(b,cat4,w=>w.set(doc(b,rp+"/players/p4"),{name:"Fourth"})));
  await no("session addition without catalog revision denied",()=>setDoc(doc(b,rp+"/gameResults/new"),result));
  await ok("member session add with catalog revision",()=>catalog(b,cat5,w=>w.set(doc(b,rp+"/gameResults/new"),result)));
  await no("extreme finite rate rejected",()=>updateDoc(doc(b,sp),{rate:1e100}));
  await no("infinite rate rejected",()=>updateDoc(doc(b,sp),{rate:Infinity}));
  await no("NaN rate rejected",()=>updateDoc(doc(b,sp),{rate:NaN}));
  await no("invalid settlement shape rejected",()=>updateDoc(doc(b,sp),{settlementRule:{returnPoints:30000,uma:[10,10,0]}}));
  await no("player roster id type rejected",()=>updateDoc(doc(b,sp),{playerIDs:["p1",123]}));
  await no("roster change without parent revision denied",()=>updateDoc(doc(b,sp),{playerIDs:["p1","p2","p4"],roundWriteRevision:rev2}));
  await no("roster change without result revision denied",()=>catalog(b,cat6,w=>w.update(doc(b,sp),{playerIDs:["p1","p2","p4"]})));
  await ok("roster addition preserves historical round roster",()=>catalog(b,cat6,w=>{
    w.update(doc(b,sp),{playerIDs:["p1","p2","p4"],roundWriteRevision:rev1});
    w.update(doc(b,np),{playerIDs:["p1","p2"],scoreRevision:rev1});
  }));
  await no("historical score participant outside historical roster denied",()=>{
    const w=writeBatch(b); w.update(doc(b,sp),{roundWriteRevision:rev2});
    w.update(doc(b,np),{scoreRevision:rev2}); w.set(doc(b,np+"/scores/p4"),score("p4",0));return w.commit();
  });
  await no("old client individual score write denied",()=>updateDoc(doc(b,p1),{points:400}));
  const edit=(client,rev,fields1,fields2)=>{
    const batch=writeBatch(client);
    batch.update(doc(client,sp),{roundWriteRevision:rev});
    batch.update(doc(client,np),{scoreRevision:rev});
    batch.update(doc(client,p1),fields1);
    batch.update(doc(client,p2),fields2);
    return batch.commit();
  };
  await ok("approved member atomic score save + legacy score ID",()=>edit(b,rev2,{points:330,updatedAt:serverTimestamp()},{points:170,updatedAt:serverTimestamp()}));
  await no("atomic score cannot change player identity",()=>edit(b,rev1,{playerID:"p2"},{points:200}));
  await no("atomic score cannot reuse revision",()=>edit(b,rev2,{points:500},{points:0}));
  await no("outsider atomic score write denied",()=>edit(d,rev1,{points:500},{points:0}));
  await env.withSecurityRulesDisabled(async ctx=>updateDoc(doc(ctx.firestore(),rp),{deletingBy:"A"}));
  await no("deleting record rejects atomic edits",()=>edit(b,rev1,{points:400},{points:100}));
  await no("client cannot clear deletion marker",()=>updateDoc(doc(a,rp),{deletingBy: null}));
  await env.withSecurityRulesDisabled(async ctx=>{
    const f=ctx.firestore();
    const rec=doc(f,rp);
    const current=(await getDoc(rec)).data();
    delete current.deletingBy;
    await setDoc(rec,current);
  });
  await no("account deletion tombstone denies writes",()=>updateDoc(doc(locked,rp),{updatedAt:serverTimestamp()}));
  await no("lock document client write denied",()=>setDoc(doc(a,"accountDeletionLocks/B"),{fake:true}));
  const stA=env.authenticatedContext("A",{email_verified:true}).storage();
  const stB=env.authenticatedContext("B",{email_verified:true}).storage();
  const stZ=env.authenticatedContext("Z",{email_verified:false}).storage();
  const stL=env.authenticatedContext("L",{email_verified:true}).storage();
  const img="profileImages/A.jpg", bytes=new Uint8Array([1,2,3]);
  await ok("owner upload own image",()=>uploadBytes(ref(stA,img),bytes,{contentType:"image/jpeg"}));
  await no("other user upload own victim's path denied",()=>uploadBytes(ref(stB,img),bytes));
  await no("other user direct image deletion denied",()=>deleteObject(ref(stB,img)));
  await no("other user direct image read denied",()=>getBytes(ref(stB,img)));
  await no("unverified image upload denied",()=>uploadBytes(ref(stZ,"profileImages/Z.jpg"),bytes));
  await no("account-deleting user cannot recreate image",()=>uploadBytes(ref(stL,"profileImages/L.jpg"),bytes));
  await ok("owner direct image delete",()=>deleteObject(ref(stA,img)));
  console.log("TOTAL",n);
 } finally {await env.cleanup();}
}
run().catch(e=>{console.error(e);process.exitCode=1});
