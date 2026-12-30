//
//  profile-image-unit-regression.cjs
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

'use strict';
const assert=require('node:assert/strict');
const {canonicalProfilePath,readProfileImage,maximumProfileImageBytes:MAX}=require('../lib/callable/profileImage');
const uid='profile-image-fixture',bucket='demo-image.appspot.com';
const path=`profileImages/${uid}.png`;
const png=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jf90AAAAASUVORK5CYII=','base64');
const link=`https://firebasestorage.googleapis.com/v0/b/${bucket}/o/${encodeURIComponent(path)}?alt=media&token=demo`;
assert.equal(canonicalProfilePath(uid,bucket,path,undefined),path);
assert.equal(canonicalProfilePath(uid,bucket,undefined,link),path);
assert.equal(canonicalProfilePath(uid,bucket,undefined,`gs://${bucket}/${path}`),path);
for(const invalid of [
 'profileImages/other.png','profileImages/'+uid+'.gif','../'+path,'https://example.invalid/'+path,
 link.replace(bucket,'other-bucket'),link.replace('https:','http:'),link.replace(uid,'other'),
 `gs://other-bucket/${path}`]) {
 assert.equal(canonicalProfilePath(uid,bucket,invalid,invalid),undefined);
}
assert.equal(canonicalProfilePath('..',bucket,path,link),undefined);
console.log('PASS canonical path: direct, legacy token/gs URLs, wrong UID/bucket/protocol/path rejected');
function stub({data=png,metadata={size:String(png.length),generation:'123',contentType:'image/png'},last='123'}={}) {
 let calls=0,downloads=0;
 const b={file:(p,opts)=>{
  assert.equal(p,path);
  if(opts) assert.equal(opts.generation,metadata.generation);
  return {getMetadata:async()=>[{...metadata,generation:++calls===1?metadata.generation:last}],
   download:async(opts)=>{downloads++;assert.deepEqual(opts,{start:0,end:Number(metadata.size)-1,validation:false});return [data]}};
 }};
 return {b,downloads:()=>downloads};
}
(async()=>{
 let s=stub(); const r=await readProfileImage(s.b,path);assert.deepEqual(r,{imageBase64:png.toString('base64'),contentType:'image/png'});assert.equal(s.downloads(),1);
 s=stub({metadata:{size:String(MAX+1),generation:'123',contentType:'image/png'}});assert.equal(await readProfileImage(s.b,path),undefined);assert.equal(s.downloads(),0);
 s=stub({metadata:{size:String(png.length),generation:'123',contentType:'text/html'}});assert.equal(await readProfileImage(s.b,path),undefined);
 s=stub({metadata:{size:String(png.length),generation:'123',contentType:'application/octet-stream'}});assert.equal((await readProfileImage(s.b,path)).contentType,'image/png');
 s=stub({data:Buffer.alloc(png.length)});assert.equal(await readProfileImage(s.b,path),undefined);
 s=stub({last:'124'});assert.equal(await readProfileImage(s.b,path),undefined);
 s=stub({data:png.subarray(1)});assert.equal(await readProfileImage(s.b,path),undefined);
 console.log('PASS 7 bounded image read checks: valid, pre-download oversize rejection, MIME/signature, legacy MIME, generation and length');
})().catch(e=>{console.error(e);process.exitCode=1;});
