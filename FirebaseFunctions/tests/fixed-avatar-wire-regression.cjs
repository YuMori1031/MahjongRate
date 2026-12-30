//
//  fixed-avatar-wire-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const projectId=process.env.GCLOUD_PROJECT;
if(!['demo-mahjongrate-avatar-bridge','demo-mahjongrate-avatar-strict'].includes(projectId)||['FIRESTORE_EMULATOR_HOST','FIREBASE_AUTH_EMULATOR_HOST','FIREBASE_STORAGE_EMULATOR_HOST'].some(k=>!/^127\.0\.0\.1:\d+$/.test(process.env[k]||'')))throw Error('Explicit localhost synthetic demo required');
const qa=projectId.endsWith('-bridge');
const {initializeApp}=require('firebase-admin/app');initializeApp({projectId,storageBucket:projectId+'.appspot.com'});
const {getAuth}=require('firebase-admin/auth'),{getFirestore}=require('firebase-admin/firestore'),{getStorage}=require('firebase-admin/storage');
const {getGameRecordMemberProfiles}=require('../lib/index');
const {fixedAvatarIDs,validAvatarID}=require('../lib/callable/fixedAvatar');
const {initializeTestEnvironment,assertFails,assertSucceeds}=require('@firebase/rules-unit-testing');
const {doc:clientDoc,updateDoc,setDoc}=require('firebase/firestore');
const db=getFirestore(),auth=getAuth(),bucket=getStorage().bucket();
const nonce=randomUUID(),uids=[],refs=[],objects=[];
const bmp=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jf90AAAAASUVORK5CYII=','base64');
const doc=p=>{const d=db.doc(p);refs.push(d);return d;};
const call=(uid,data,domain=qa,verified=true)=>getGameRecordMemberProfiles.run({auth:{uid,token:{email_verified:verified,reviewQA:domain}},data});
const deny=p=>assert.rejects(()=>p,e=>['permission-denied','unauthenticated','failed-precondition','invalid-argument'].includes(e.code));
const add=async(label,domain=qa)=>{const uid='qa-avatar-'+label+'-'+nonce;await auth.createUser({uid,email:`${uid}@example.invalid`,emailVerified:true});uids.push(uid);if(domain){await auth.setCustomUserClaims(uid,{reviewQA:true});await doc(`reviewQAAccounts/${uid}`).set({});}await doc(`members/${uid}`).set({name:label,email:`${uid}@example.invalid`});return uid;};
let env;
(async()=>{
 assert.deepEqual(fixedAvatarIDs,['person.blue','cat.orange','dog.green','bird.purple','moon.indigo','star.yellow','leaf.teal','mountain.gray']);
 assert.equal(validAvatarID('person.blue'), 'person.blue');
 const a=await add('owner'),b=await add('member'),legacy=await add('other-domain',!qa);
 const rid='qa-avatar-record-'+nonce;
 await doc(`gameRecords/${rid}`).set({...(qa?{reviewQA:true}:{}),createdBy:a,memberIDs:[a,b],title:'fixture'});
 if(qa)await doc(`reviewQARecords/${rid}`).set({});
 const path=`profileImages/${a}.png`,file=bucket.file(path);objects.push(file);
 await file.save(bmp,{metadata:{contentType:'image/png',metadata:{firebaseStorageDownloadTokens:'synthetic-old-token'}}});
 const [before]=await file.getMetadata();const oldUrl=`https://firebasestorage.googleapis.com/v0/b/${bucket.name}/o/${encodeURIComponent(path)}?alt=media&token=synthetic-old-token`;
 await auth.updateUser(a,{photoURL:oldUrl});await db.doc(`members/${a}`).update({iconPath:path,iconURL:oldUrl});
 const set=id=>({operation:'setOwnAvatar',avatarID:id});
 for(const id of fixedAvatarIDs){assert.deepEqual(await call(a,set(id)),{ok:true,avatarID:id});assert.equal((await db.doc(`members/${a}`).get()).get('avatarID'),id);}
 const profile=(await call(b,{recordID:rid})).profiles.find(p=>p.id===a);assert.equal(profile.avatarID,'mountain.gray');assert(!('iconPath' in profile)&&!('iconURL'in profile)&&!('email'in profile));assert.deepEqual(await call(b,{recordID:rid,memberID:a}),{});
 const [after]=await file.getMetadata();assert.equal(after.generation,before.generation);assert.equal(after.metadata.firebaseStorageDownloadTokens,before.metadata.firebaseStorageDownloadTokens);assert.equal((await auth.getUser(a)).photoURL,oldUrl);assert.equal((await db.doc(`members/${a}`).get()).get('iconURL'),oldUrl);assert.equal((await db.doc(`members/${a}`).get()).get('iconPath'),path);
 console.log('PASS all eight avatar IDs, persisted metadata-only, group avatar prioritization, old Photo/URL/token generation unchanged');
 for(const bad of [undefined,null,'',{},'cat','cat.orange ','../../secret','https://example.invalid/avatar.png',123]) await deny(call(a,set(bad)));
 await deny(call(a,{...set('cat.orange'),targetUID:b}));await deny(call(a,{...set('cat.orange'),analysisResult:true}));await deny(call(a,{operation:'clearOwnAvatar',avatarID:'cat.orange'}));await deny(call(a,set('cat.orange'),qa,false));await deny(call(legacy,set('cat.orange'),!qa));await deny(getGameRecordMemberProfiles.run({data:set('cat.orange')}));
 assert.equal((await db.doc(`members/${b}`).get()).get('avatarID'),undefined);
 const lease=doc(`profileImageUploadLocks/${a}`);await lease.set({leaseID:'fixture-lock',until:Date.now()+300000});await deny(call(a,set('cat.orange')));await deny(call(a,{operation:'clearOwnAvatar'}));assert.equal((await lease.get()).get('leaseID'),'fixture-lock');await lease.delete();
 const lock=doc(`accountDeletionLocks/${a}`);await lock.set({completed:false});await deny(call(a,set('cat.orange')));await deny(call(a,{operation:'clearOwnAvatar'}));await lock.delete();
 console.log('PASS invalid IDs, injected target/analysis fields, auth/domain, unverified, active lease and deletion lock rejected');
 assert.deepEqual(await call(a,{operation:'clearOwnAvatar'}),{ok:true});assert.equal((await db.doc(`members/${a}`).get()).get('avatarID'),undefined);assert.deepEqual(await call(b,{recordID:rid,memberID:a}),{imageBase64:bmp.toString('base64'),contentType:'image/png'});assert.deepEqual(await call(a,{operation:'clearOwnAvatar'}),{ok:true});
 await db.doc(`members/${a}`).update({avatarID:'https://untrusted.invalid'});assert(!('avatarID'in (await call(b,{recordID:rid})).profiles.find(p=>p.id===a)));
 await call(a,set('cat.orange'));
 const jpg=Buffer.from([0xff,0xd8,0xff,0xe0,0,2,0xff,0xd9]);objects.push(bucket.file(`profileImages/${a}.jpg`));
 assert.deepEqual(await call(a,{operation:'updateOwnImage',imageBase64:jpg.toString('base64')}),{ok:true,iconPath:`profileImages/${a}.jpg`});assert.equal((await db.doc(`members/${a}`).get()).get('avatarID'),undefined);
 await call(a,set('bird.purple'));assert.deepEqual(await call(a,{operation:'deleteOwnImage'}),{ok:true});assert.equal((await db.doc(`members/${a}`).get()).get('avatarID'),undefined);
 console.log('PASS clear restores preserved old photo; unknown stored ID omitted; explicit secure photo update/delete clears avatar');
 const [host,port]=process.env.FIRESTORE_EMULATOR_HOST.split(':');env=await initializeTestEnvironment({projectId,firestore:{host,port:Number(port)}});
 const client=env.authenticatedContext(a,{email_verified:true,reviewQA:qa}).firestore();
 await assertFails(updateDoc(clientDoc(client,`members/${a}`),{avatarID:'cat.orange'}));
 await assertFails(updateDoc(clientDoc(client,`members/${a}`),{avatarID:'untrusted'}));
 if(qa){const old=env.authenticatedContext(legacy,{email_verified:true,reviewQA:false}).firestore();await assertFails(updateDoc(clientDoc(old,`members/${legacy}`),{avatarID:'cat.orange'}));await assertSucceeds(updateDoc(clientDoc(old,`members/${legacy}`),{iconPath:`profileImages/${legacy}.jpg`}));}
 await assertSucceeds(updateDoc(clientDoc(client,`members/${a}`),{name:'updated name'}));
 console.log('PASS client Rules deny direct avatarID writes; ordinary profile edits and bridge legacy photo metadata update preserved');
})().finally(async()=>{if(env)await env.cleanup();for(const f of objects)await f.delete({ignoreNotFound:true});for(const d of refs.reverse())await d.delete();for(const uid of uids)await auth.deleteUser(uid);await db.terminate();}).catch(e=>{console.error(e);process.exitCode=1;});
