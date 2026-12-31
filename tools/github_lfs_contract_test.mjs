import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {createRequire} from 'node:module';
import {Readable} from 'node:stream';
const require=createRequire(import.meta.url), lfs=require('../functions/github_lfs_service.js');
const data=Buffer.from('real binary bytes\u0000\u0001'), want={oid:createHash('sha256').update(data).digest('hex'),size:data.length};
const A='a'.repeat(40),B='b'.repeat(40),C='c'.repeat(40),D='d'.repeat(40);
const p='characters/vanguard/v001/source/test.zip',repo='owner/private';
function fake({exists=false,mismatch=false,remoteMissing=false,privateRepo=true,unsafeAction=false,tracking=true,uploadMissing=false,conflict=false,complexAttributes=false}={}){
  let put=0,commit=0,downloaded=0,verify=0;
  let present=exists;
  const fetcher=async (url,opts)=>{
    assert.equal(opts.redirect,'error');assert.ok(opts.signal);
    if(url.endsWith('/objects/batch')){
      const body=JSON.parse(opts.body);assert.deepEqual(body.objects,[want]);assert.ok(opts.headers.Authorization.startsWith('Basic '));
      if(body.operation==='upload')return Response.json({transfer:'basic',objects:[{...want,actions:uploadMissing?{}:{upload:{href:unsafeAction?'https://127.0.0.1/p':'https://github-cloud.s3.amazonaws.com/u'},verify:{href:'https://github.com/v'}}}]});
      if(remoteMissing)return Response.json({objects:[{...want,error:{code:404,message:'missing'}}]});
      return Response.json({objects:[{...want,actions:{download:{href:'https://github-cloud.s3.amazonaws.com/d'}}}]});
    }
    assert.equal(opts.headers.has('Authorization'),false,'never forward batch token to object host');
    if(url.endsWith('/u')){put++;let bytes=[];for await(const chunk of opts.body)bytes.push(chunk);assert.deepEqual(Buffer.concat(bytes),data);assert.equal(opts.headers.get('Content-Length'),String(data.length));return new Response('',{status:200});}
    if(url.endsWith('/v')){verify++;assert.deepEqual(JSON.parse(opts.body),want);return new Response('',{status:200});}
    if(url.endsWith('/d')){downloaded++;return new Response(mismatch?Buffer.alloc(data.length,88):data);}
    throw Error('Unexpected request');
  };
  const request=async (route,opts={})=>{
    if(route==='/repos/'+repo)return {json:{private:privateRepo}};
    if(route.includes('/commits/'))return {json:{sha:A,commit:{tree:{sha:D}}}};
    if(route.includes('/contents/.gitattributes?'))return {json:{type:'file',sha:B}};
    if(route.includes('/contents/')&&route.includes('/.gitattributes'))throw Object.assign(Error('not found'),{status:404});
    if(route.endsWith('/git/blobs/'+B)){const txt=complexAttributes?'*.zip filter=lfs diff=lfs merge=lfs -text\ncharacters/** -filter\n':tracking?'*.zip filter=lfs diff=lfs merge=lfs -text\n':'* -text\n';return {json:{encoding:'base64',content:Buffer.from(txt).toString('base64'),size:txt.length}};}
    if(route.endsWith('/git/blobs/'+C)){const b=Buffer.from(conflict?'unrelated bytes':lfs.pointer(want));return {json:{encoding:'base64',content:b.toString('base64'),size:b.length}};}
    if(route.includes('/contents/'+p)&&opts.method==='PUT'){assert.ok(downloaded, 'remote readback BEFORE pointer');commit++;present=true;assert.equal(Buffer.from(opts.body.content,'base64').toString(),lfs.pointer(want));return {json:{commit:{sha:D}}};}
    if(route.includes('/contents/'+p)){if(present)return {json:{type:'file',sha:C}};throw Object.assign(Error('not found'),{status:404});}
    throw Error('Unexpected Git API '+route);
  };
  return {fetcher,request,counts:()=>({put,commit,downloaded,verify})};
}
const run=f=>lfs.publish({...f,token:'test-token',repo,branch:'main',path:p,source:()=>Readable.from([data]),want});
let f=fake();const saved=await run(f);assert.deepEqual(f.counts(),{put:1,commit:1,downloaded:1,verify:1});assert.equal(saved.pointerVerified,true);assert.equal(saved.remoteReadback.sha256,want.oid);
f=fake({exists:true,uploadMissing:true});assert.equal((await run(f)).reused,true);assert.deepEqual(f.counts(),{put:0,commit:0,downloaded:1,verify:0});
for(const variant of [{mismatch:true},{remoteMissing:true},{privateRepo:false},{unsafeAction:true},{tracking:false},{complexAttributes:true},{exists:true,conflict:true}]){
  f=fake(variant);await assert.rejects(run(f));assert.equal(f.counts().commit,0,JSON.stringify(variant));
}
f=fake();await assert.rejects(lfs.publish({...f,token:'test-token',repo,path:p,source:()=>Readable.from([Buffer.alloc(data.length,1)]),want}));assert.equal(f.counts().commit,0);
assert.throws(()=>lfs.safePath('models/../x.zip'));assert.throws(()=>lfs.safePath('.git/foo.zip'));
assert.deepEqual(lfs.parsePointer(Buffer.from(lfs.pointer(want))),want);
assert.equal(lfs.parsePointer(data),null);
const i=await lfs.inventory({repo,ref:'main',request:async route=>route.includes('/commits/')?{json:{sha:A,commit:{tree:{sha:B}}}}:{json:{tree:[{type:'blob',path:'assets/model.glb',sha:C,size:19},{type:'blob',path:'src/app.js',sha:D,size:2}]}}});
assert.equal(i.total,1);assert.equal(i.commit,A);
await assert.rejects(lfs.inventory({repo,request:async route=>route.includes('/commits/')?{json:{sha:A,commit:{tree:{sha:B}}}}:{json:{truncated:true,tree:[]}}}));
console.log('PASS: upload/readback-before-pointer, reuse, digest failures, missing object, private repo, host restriction, tracking, no overwrite, immutable inventory.');
const gitSha=bytes=>createHash('sha1').update('blob '+bytes.length+'\0').update(bytes).digest('hex');
for(const isLfs of [false,true]){
 const raw=isLfs?Buffer.from(lfs.pointer(want)):data, sha=gitSha(raw);
 const request=async route=>{assert.ok(route.includes('/contents/'+p));return{json:{type:'file',sha}}};
 const fetcher=async(url,options)=>{
   if(url.startsWith('https://api.github.com/'))return new Response(raw);
   if(url.endsWith('/objects/batch'))return Response.json({objects:[{...want,actions:{download:{href:'https://github-cloud.s3.amazonaws.com/raw'}}}]});
   if(url.endsWith('/raw'))return new Response(data);
   throw Error('Unexpected source request');
 };
 const found=await lfs.sourceFromGit({request,fetcher,token:'test-token',repo,commit:A,path:p,expectedBlobSha:sha});
 assert.equal(found.sourceWasLfs,isLfs);assert.deepEqual(found.want,want);
 const bytes=await lfs.digest(await found.source());assert.equal(bytes.oid,want.oid);
 await assert.rejects(lfs.sourceFromGit({request,fetcher,token:'test-token',repo,commit:A,path:p,expectedBlobSha:D}));
}
console.log('PASS: immutable raw-Git and source-LFS copy resolution, byte identity and wrong-source rejection.');
