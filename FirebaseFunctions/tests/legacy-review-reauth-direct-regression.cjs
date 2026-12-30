//
//  legacy-review-reauth-direct-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';// Actual Firebase client Auth SDK old password reauth; direct current
// callable handler with real signed token claims. No Functions HTTP proof here.
const assert=require('node:assert/strict'),{randomUUID}=require('node:crypto');const p='demo-mahjongrate-subscription';assert.equal(process.env.GCLOUD_PROJECT,p);assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST,'127.0.0.1:19099');assert.equal(process.env.FIRESTORE_EMULATOR_HOST,'127.0.0.1:18080');assert.equal(process.env.FIREBASE_STORAGE_EMULATOR_HOST,'127.0.0.1:19199');assert(!process.env.GOOGLE_APPLICATION_CREDENTIALS&&!process.env.FIREBASE_TOKEN);process.env.MAHJONG_REVIEW_BRIDGE_ENABLED='true';
const {initializeApp:adminInit,deleteApp:adminDelete}=require('firebase-admin/app');const {getAuth:adminAuth}=require('firebase-admin/auth');const {getFirestore}=require('firebase-admin/firestore');const {initializeApp,deleteApp}=require('firebase/app');const {getAuth,connectAuthEmulator,signInWithEmailAndPassword,reauthenticateWithCredential,EmailAuthProvider,getIdTokenResult,signOut}=require('firebase/auth');
const server=adminInit({projectId:p,storageBucket:p+'.appspot.com'}),authAdmin=adminAuth(server),db=getFirestore(server);const client=initializeApp({apiKey:'demo',projectId:p},'legacy-reauth-review-direct'),auth=getAuth(client);connectAuthEmulator(auth,'http://127.0.0.1:19099',{disableWarnings:true});const {deleteMyAccount}=require('../lib/callable/deleteMyAccount');
const nonce=randomUUID(),uid='review-legacy-reauth-'+nonce,email='legacy-'+nonce+'@example.invalid',password=randomUUID()+randomUUID();const record=db.doc('gameRecords/review-legacy-'+nonce),member=db.doc('members/'+uid),lock=db.doc('accountDeletionLocks/'+uid);let n=0;const pass=s=>console.log('PASS',++n,s);
(async()=>{try{
 await authAdmin.createUser({uid,email,password,emailVerified:true});await member.set({name:'Synthetic legacy'});await record.set({title:'Legacy',createdBy:uid,memberIDs:[uid]});
 const {user}=await signInWithEmailAndPassword(auth,email,password);const before=await getIdTokenResult(user);await new Promise(resolve=>setTimeout(resolve,2100));await reauthenticateWithCredential(user,EmailAuthProvider.credential(email,password));const after=await getIdTokenResult(user);assert(after.claims.auth_time>before.claims.auth_time);assert.equal(after.claims.reviewQA,undefined);pass('actual old-style Auth SDK reauth advances auth_time without explicit refresh');
 const response=await deleteMyAccount.run({auth:{uid,token:after.claims},data:{confirm:'DELETE'}});assert.equal(response.ok,true);assert(!(await record.get()).exists&&!(await member.get()).exists);assert.equal((await lock.get()).get('completed'),true);await assert.rejects(()=>authAdmin.getUser(uid),e=>e.code==='auth/user-not-found');pass('current bridge direct handler accepts old-shaped reauth and deletes synthetic ordinary account');console.log('TOTAL',n);
 }finally{try{await signOut(auth);}catch{}await deleteApp(client);await db.recursiveDelete(record);await db.doc('recordDeletionLocks/'+record.id).delete();await member.delete();await lock.delete();try{await authAdmin.deleteUser(uid);}catch(e){if(e.code!=='auth/user-not-found')throw e;}await db.terminate();await adminDelete(server);}})().catch(e=>{console.error('FAIL',e.code||e.message);process.exitCode=1});
