//
//  profile-image-wire-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const projectId=process.env.GCLOUD_PROJECT;
if(!projectId?.startsWith('demo-')||['FIRESTORE_EMULATOR_HOST','FIREBASE_AUTH_EMULATOR_HOST','FIREBASE_STORAGE_EMULATOR_HOST'].some(k=>!/^127\.0\.0\.1:\d+$/.test(process.env[k]||''))) throw Error('Explicit localhost demo required');
const {initializeApp}=require('firebase-admin/app');
initializeApp({projectId,storageBucket:projectId+'.appspot.com'});
const {getAuth}=require('firebase-admin/auth');
const {getFirestore}=require('firebase-admin/firestore');
const {getStorage}=require('firebase-admin/storage');
const {getGameRecordMemberProfiles,deleteMyAccount}=require('../lib/index');
const db=getFirestore(),auth=getAuth(),bucket=getStorage().bucket();
const nonce=randomUUID(),uids=[],refs=[],objects=[];
const bmp=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jf90AAAAASUVORK5CYII=','base64');
const doc=(p)=>{const d=db.doc(p);refs.push(d);return d;};
const run=(uid,recordID,memberID,qa=false,verified=true)=>getGameRecordMemberProfiles.run({auth:{uid,token:{email_verified:verified,reviewQA:qa}},data:{recordID,...(memberID===undefined?{}:{memberID})}});
const deny=(promise)=>assert.rejects(()=>promise,e=>['permission-denied','unauthenticated','failed-precondition','invalid-argument'].includes(e.code));
const add=async(label,qa=false)=>{const uid='qa-image-'+label+'-'+nonce;await auth.createUser({uid,email:`${uid}@example.invalid`,emailVerified:true});uids.push(uid);if(qa){await auth.setCustomUserClaims(uid,{reviewQA:true});await doc(`reviewQAAccounts/${uid}`).set({});}await doc(`members/${uid}`).set({name:label,email:`${uid}@example.invalid`});return uid;};
const image=async(uid,data=bmp,contentType='image/png')=>{const file=bucket.file(`profileImages/${uid}.png`);objects.push(file);await file.save(data,{metadata:{contentType,metadata:{fixture:'synthetic'}}});return file.name;};
(async()=>{
 const a=await add('owner'),b=await add('member'),c=await add('pending'),d=await add('outside'),legacy=await add('legacy',false);
 const rid='qa-image-record-'+nonce;
 const record=doc(`gameRecords/${rid}`);await record.set({createdBy:a,memberIDs:[a,b],title:'fixture'});await doc(`gameRecords/${rid}/pendingMembers/${c}`).set({memberID:c});
 const bp=await image(b),cp=await image(c);
 const tokenUrl=`https://firebasestorage.googleapis.com/v0/b/${bucket.name}/o/${encodeURIComponent(bp)}?alt=media&token=synthetic-token`;
 await db.doc(`members/${b}`).update({iconURL:tokenUrl});await db.doc(`members/${c}`).update({iconPath:cp});
 const list=await run(a,rid);assert.equal(list.profiles.length,3);assert.equal(list.profiles.find(p=>p.id===b).iconPath,bp);assert(list.profiles.every(p=>!('email' in p)&&!('iconURL' in p)));assert(!JSON.stringify(list).includes('synthetic-token'));
 assert.deepEqual(await run(a,rid,b),{imageBase64:bmp.toString('base64'),contentType:'image/png'});
 assert.deepEqual(await run(b,rid,b),{imageBase64:bmp.toString('base64'),contentType:'image/png'});
 assert.deepEqual(await run(a,rid,c),{imageBase64:bmp.toString('base64'),contentType:'image/png'});
 await deny(run(b,rid,c));await deny(run(c,rid,b));await deny(run(d,rid,b));await deny(run(legacy,rid,b,false));await deny(run(a,rid,b,false,false));await deny(run(a,rid,'../bad'));
 console.log('PASS real handler: group list no email/token, member and owner image read, pending owner-only, outsider/unverified/malformed denied');
 await db.doc(`members/${b}`).update({iconPath:cp,iconURL:'https://example.invalid'});assert.deepEqual(await run(a,rid,b),{});
 await db.doc(`members/${b}`).update({iconPath:bp});await doc(`accountDeletionLocks/${b}`).set({completed:false});assert.deepEqual(await run(a,rid,b),{});await db.doc(`accountDeletionLocks/${b}`).delete();
 const bf=bucket.file(bp);await bf.save(Buffer.alloc(bmp.length),{metadata:{contentType:'image/png'}});assert.deepEqual(await run(a,rid,b),{});
 await bf.save(bmp,{metadata:{contentType:'text/html'}});assert.deepEqual(await run(a,rid,b),{});
 await bf.save(Buffer.alloc(5*1024*1024+1),{metadata:{contentType:'image/png'}});assert.deepEqual(await run(a,rid,b),{});
 await bf.delete();assert.deepEqual(await run(a,rid,b),{});
 console.log('PASS real handler: forged other path, target deletion lock, invalid signature/MIME, over-limit and missing object denied/omitted');
 const jpg=Buffer.from([0xff,0xd8,0xff,0xe0,0,2,0xff,0xd9]); // bounded synthetic JPEG signature fixture
 const upload={operation:'updateOwnImage',imageBase64:jpg.toString('base64')};
 const mutate=(uid,data,qa=false,verified=true)=>getGameRecordMemberProfiles.run({auth:{uid,token:{email_verified:verified,reviewQA:qa}},data});
 const af=bucket.file(`profileImages/${a}.jpg`);objects.push(af);
 const old=bucket.file(`profileImages/${a}.jpeg`);objects.push(old);
 const ap=bucket.file(`profileImages/${a}.png`);objects.push(ap);
 await af.save(jpg,{metadata:{contentType:'image/jpeg',metadata:{firebaseStorageDownloadTokens:'synthetic-old-token'}}});
 await old.save(jpg,{metadata:{contentType:'image/jpeg'}});await ap.save(bmp,{metadata:{contentType:'image/png'}});
 await auth.updateUser(a,{photoURL:`https://example.invalid/synthetic-old`});
 await db.doc(`members/${a}`).update({iconPath:af.name,iconURL:'https://example.invalid/synthetic-old'});
 await deny(mutate(a,{...upload,targetUID:b}));await deny(mutate(a,{...upload,imageBase64:bmp.toString('base64')}));await deny(mutate(a,{...upload,imageBase64:'!!!!!'}));await deny(mutate(a,upload,false,false));
 const lease=doc(`profileImageUploadLocks/${a}`);await lease.set({leaseID:'active-other',until:Date.now()+300000});
 await deny(mutate(a,upload));await deny(mutate(a,{operation:'deleteOwnImage'}));
 await deny(deleteMyAccount.run({auth:{uid:a,token:{email_verified:true,reviewQA:false,auth_time:Math.floor(Date.now()/1000)}},data:{confirm:'DELETE'}}));
 assert.deepEqual(await run(b,rid,a),{});
 assert.equal((await lease.get()).get('leaseID'),'active-other');assert(!(await db.doc(`accountDeletionLocks/${a}`).get()).exists);
 await lease.set({leaseID:'expired-fixture',until:Date.now()-1});
 assert.deepEqual(await mutate(a,upload),{ok:true,iconPath:af.name});assert(!(await lease.get()).exists);
 const [meta]=await af.getMetadata();assert(!meta.metadata?.firebaseStorageDownloadTokens);assert.equal(meta.contentType,'image/jpeg');
 assert.equal((await db.doc(`members/${a}`).get()).get('iconPath'),af.name);assert.equal((await db.doc(`members/${a}`).get()).get('iconURL'),undefined);assert(!(await auth.getUser(a)).photoURL);
 assert.deepEqual(await run(b,rid,a),{imageBase64:jpg.toString('base64'),contentType:'image/jpeg'});
 assert.deepEqual(await mutate(a,upload),{ok:true,iconPath:af.name});assert(!(await lease.get()).exists);
 console.log('PASS secure own upload: input/auth/lease/account-deletion guards, expired lease reuse, previous token absent, canonical metadata, Auth clear, shared read, retry');
 assert.deepEqual(await mutate(a,{operation:'deleteOwnImage'}),{ok:true});assert(!(await lease.get()).exists);
 for(const file of [af,old,ap])assert.equal((await file.exists())[0],false);
 assert((await bucket.file(cp).exists())[0]);assert.equal((await db.doc(`members/${a}`).get()).get('iconPath'),undefined);assert.equal((await db.doc(`members/${a}`).get()).get('iconURL'),undefined);assert(!(await auth.getUser(a)).photoURL);
 assert.deepEqual(await mutate(a,{operation:'deleteOwnImage'}),{ok:true});
 console.log('PASS secure own delete: all three suffixes deleted, peer retained, profile/Auth clear, retry idempotent');
})().finally(async()=>{
 for(const f of objects)await f.delete({ignoreNotFound:true});
 for(const d of refs.reverse())await d.delete();
 for(const uid of uids)await auth.deleteUser(uid);await db.terminate();
}).catch(e=>{console.error(e);process.exitCode=1;});
