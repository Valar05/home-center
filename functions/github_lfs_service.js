'use strict';
const {createHash} = require('node:crypto');
const LFS = 'application/vnd.git-lfs+json';
const MAX_BYTES = 256 * 1024 * 1024;
const BINARY = new Set('fbx glb gltf mtl blend obj stl dae usdz bin bvh abc ply 3ds zip 7z png jpg jpeg webp tga exr hdr ktx2 dds psd tif tiff gif mp4 wav'.split(' '));
const MODEL = new Set('fbx glb blend obj stl dae usdz gltf mtl bvh abc'.split(' '));
const fail = (message, code='github_lfs_invalid', status=400) => Object.assign(new Error(message), {code, status});
function safeRepo(repo) {
  if (typeof repo !== 'string' || !/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(repo) || repo.split('/').some(x=>x==='.'||x==='..')) throw fail('Repository must be owner/name.');
  return repo;
}
function safePath(p) {
  if (typeof p !== 'string' || p.length>1000 || p.split('/').some(x=>!x||x==='.'||x==='..'||x==='.git') || /[\\\x00-\x1f\x7f]/.test(p)) throw fail('Unsafe repository asset path.');
  return p;
}
function safeBranch(ref='main') {
  if(typeof ref!=='string'||ref.length>240||!(/^[A-Za-z0-9_.\/-]+$/).test(ref)||ref.startsWith('/')||ref.includes('..')||ref.endsWith('/')||ref.includes('//')) throw fail('Unsafe branch.');
  return ref;
}
function ext(p) {return p.split('.').at(-1).toLowerCase();}
function oidSpec(oid,size) {
  if(!/^[a-f0-9]{64}$/.test(oid)||!Number.isSafeInteger(size)||size<1||size>MAX_BYTES) throw fail('Expected SHA-256 and byte count from 1 to 256 MiB.');
  return {oid,size};
}
function pointer({oid,size}) {oidSpec(oid,size);return 'version https://git-lfs.github.com/spec/v1\noid sha256:'+oid+'\nsize '+size+'\n';}
function parsePointer(bytes) {
  const t=Buffer.from(bytes).toString('utf8');
  const m=/^version https:\/\/git-lfs\.github\.com\/spec\/v1\noid sha256:([a-f0-9]{64})\nsize ([0-9]+)\n$/.exec(t);
  return m?oidSpec(m[1],Number(m[2])):null;
}
function route(repo,p=''){return '/repos/'+safeRepo(repo)+p;}
function contents(p,ref){return '/contents/'+safePath(p).split('/').map(encodeURIComponent).join('/')+(ref?'?ref='+encodeURIComponent(ref):'');}
async function digest(stream,{max=MAX_BYTES,gitSize}={}) {
  if(!stream)throw fail('Source has no byte stream.','github_lfs_stream_missing',502);
  const h=createHash('sha256'), git=gitSize===undefined?null:createHash('sha1').update('blob '+gitSize+'\0');
  let size=0, small=[]; for await(const piece of stream){const data=Buffer.from(piece);size+=data.length;if(size>max)throw fail('Object exceeds bounded transfer size.','github_lfs_size_limit',413);h.update(data);if(git)git.update(data);if(size<=1024)small.push(data);else small=[];}
  return {oid:h.digest('hex'),size,gitSha:git?.digest('hex'),small:size<=1024?Buffer.concat(small):null};
}
function assertDigest(got,want,stage){if(got.oid!==want.oid||got.size!==want.size)throw fail(stage+' byte count or SHA-256 mismatch.','github_lfs_digest_mismatch',409);}
function actionUrl(action) {
  let u; try{u=new URL(action?.href);}catch{throw fail('LFS action missing or invalid.','github_lfs_action_invalid',502);}
  // GitHub alone supplies these URLs. Reject redirects, local networks and non-TLS.
  if(u.protocol!=='https:'||u.username||u.password||u.port||!/(^|\.)(github\.com|githubusercontent\.com|amazonaws\.com|blob\.core\.windows\.net|storage\.googleapis\.com)$/.test(u.hostname))throw fail('LFS action host is outside supported GitHub storage domains.','github_lfs_action_host',502);
  return u.href;
}
function actionHeaders(action,addition={}){
  const result=new Headers(action?.header||{});for(const [k,v] of Object.entries(addition))if(!result.has(k))result.set(k,String(v));return result;
}
async function http(fetcher,url,options,label){
  let r;try{r=await fetcher(url,{...options,redirect:'error',signal:AbortSignal.timeout(180000)});}catch{throw fail(label+' transport failure.','github_lfs_transport',502);}
  if(!r.ok){await r.body?.cancel?.().catch(()=>{});throw fail(label+' HTTP '+r.status+'.','github_lfs_http_'+r.status,r.status);}
  return r;
}
async function batch(fetcher,token,repo,operation,want){
  const r=await http(fetcher,'https://github.com/'+safeRepo(repo)+'.git/info/lfs/objects/batch',{method:'POST',headers:{Authorization:'Basic '+Buffer.from('x-access-token:'+token).toString('base64'),Accept:LFS,'Content-Type':LFS},body:JSON.stringify({operation,transfers:['basic'],objects:[want]})},'LFS '+operation+' batch');
  const data=await r.json();const o=data.objects?.[0];
  if(data.transfer && data.transfer!=='basic' || !o || o.error || o.oid!==want.oid || Number(o.size)!==want.size)throw fail('LFS batch rejected or returned different object identity.','github_lfs_batch_rejected',502);
  return o.actions||{};
}
async function download(fetcher,token,repo,want){
  const a=(await batch(fetcher,token,repo,'download',want)).download;
  const r=await http(fetcher,actionUrl(a),{method:'GET',headers:actionHeaders(a)},'LFS download');
  return r.body;
}
async function verifyRemote(fetcher,token,repo,want){
  const got=await digest(await download(fetcher,token,repo,want),{max:want.size});assertDigest(got,want,'Remote LFS readback');
  return {verified:true,sha256:got.oid,byteCount:got.size};
}
async function upload(fetcher,token,repo,source,want){
  const first=await digest(await source(),{max:want.size});assertDigest(first,want,'Source');
  const a=await batch(fetcher,token,repo,'upload',want);
  if(a.upload){
    const r=await http(fetcher,actionUrl(a.upload),{method:'PUT',headers:actionHeaders(a.upload,{'Content-Type':'application/octet-stream','Content-Length':want.size}),body:await source(),duplex:'half'},'LFS upload');await r.body?.cancel?.();
    if(a.verify){const r=await http(fetcher,actionUrl(a.verify),{method:'POST',headers:actionHeaders(a.verify,{Accept:LFS,'Content-Type':LFS}),body:JSON.stringify(want)},'LFS verify');await r.body?.cancel?.();}
  }
  return {...await verifyRemote(fetcher,token,repo,want),uploaded:!!a.upload};
}
async function commitInfo(request,repo,ref){const c=(await request(route(repo,'/commits/'+encodeURIComponent(ref)))).json;if(!/^[a-f0-9]{40}$/.test(c?.sha)||!c.commit?.tree?.sha)throw fail('Commit resolution failed.','github_lfs_commit_resolution',502);return {commit:c.sha,tree:c.commit.tree.sha};}
async function fileBlob(request,repo,p,ref) {
  const f=(await request(route(repo,contents(p,ref)))).json;
  if(f?.type!=='file'||!f.sha)throw fail('Expected repository file.','github_lfs_not_file',409);
  return f.sha;
}
async function readSmallBlob(request,repo,sha){
  const b=(await request(route(repo,'/git/blobs/'+sha))).json;
  if(b?.encoding!=='base64'||b.size>1048576)throw fail('Expected small Git blob.','github_lfs_small_blob_required',409);
  return Buffer.from(b.content,'base64');
}
async function requireDestination(request,repo,branch,p) {
  safePath(p);safeBranch(branch);if(!BINARY.has(ext(p)))throw fail('Destination extension is not in supported LFS binary policy.');
  const r=(await request(route(repo))).json;
  if(r?.private!==true||r.archived)throw fail('LFS import requires a writable private repository.','github_lfs_private_repo_required',403);
  const c=await commitInfo(request,repo,branch);
  const attrs=(await readSmallBlob(request,repo,await fileBlob(request,repo,'.gitattributes',c.commit))).toString('utf8');
  // Require the explicit global extension pattern and reject nested attribute overrides.
  const lines=attrs.split(/\r?\n/).map(x=>x.trim()).filter(x=>x&&!x.startsWith('#'));
  // Fail closed rather than misinterpret arbitrary Git attribute glob rules.
  if(lines.some(x=>/\bfilter[= ]|(?:^|\s)[!-]filter(?:\s|$)/.test(x)&&!/^\*\.[A-Za-z0-9]+\s+filter=lfs\s+diff=lfs\s+merge=lfs\s+-text$/.test(x)))throw fail('Complex attribute filters require manual resolution.','github_lfs_tracking_complex',409);
  const rule=lines.find(x=>x.split(/\s+/)[0]==='*.'+p.split('.').at(-1)&&x.split(/\s+/).includes('filter=lfs'));
  if(!rule)throw fail('Destination .gitattributes lacks the explicit LFS extension rule.','github_lfs_tracking_missing',409);
  const parts=p.split('/');
  for(let i=1;i<parts.length;i++){try{await fileBlob(request,repo,parts.slice(0,i).join('/')+'/.gitattributes',c.commit);throw fail('Nested attributes require manual resolution.','github_lfs_nested_attributes',409);}catch(e){if(e.status!==404)throw e;}}
  return c;
}
async function existingPointer(request,repo,p,ref,want){
  try{const sha=await fileBlob(request,repo,p,ref);const b=await readSmallBlob(request,repo,sha);
    if(b.toString()!==pointer(want))throw fail('Destination exists with different content; no overwrite.','github_lfs_destination_conflict',409);
    return {sha,commit:ref};}catch(e){if(e.status===404)return null;throw e;}
}
async function publish({request,fetcher=fetch,token,repo,branch='main',path,source,want}){
  oidSpec(want.oid,want.size);const c=await requireDestination(request,repo,branch,path);
  const before=await existingPointer(request,repo,path,c.commit,want);
  const verified=await upload(fetcher,token,repo,source,want);
  let commit=c.commit, reused=!!before;
  if(!before){
    const out=await request(route(repo,contents(path)),{method:'PUT',body:{message:'Import verified LFS asset: '+path.split('/').at(-1),branch,content:Buffer.from(pointer(want)).toString('base64')}});
    commit=out.json?.commit?.sha;if(!/^[a-f0-9]{40}$/.test(commit||''))throw fail('Pointer commit receipt was incomplete.','github_lfs_commit_missing',502);
  }
  const saved=await existingPointer(request,repo,path,commit,want);
  if(!saved)throw fail('Pointer missing at immutable commit.','github_lfs_pointer_missing',502);
  return {repo,branch,path,commit,blobSha:saved.sha,reused,oid:want.oid,size:want.size,remoteReadback:verified,pointerVerified:true};
}
async function inventory({request,repo,ref='main',offset=0,limit=100}){
  const c=await commitInfo(request,repo,ref);
  const t=(await request(route(repo,'/git/trees/'+c.tree+'?recursive=1'))).json;
  if(t?.truncated||!Array.isArray(t?.tree))throw fail('Repository tree truncated; inventory cannot certify completeness.','github_lfs_inventory_truncated',409);
  const discovered=t.tree.filter(x=>x.type==='blob'&& (BINARY.has(ext(x.path))||MODEL.has(ext(x.path)))).map(x=>({path:x.path,blobSha:x.sha,gitBytes:x.size,kind:MODEL.has(ext(x.path))?'model_or_motion':BINARY.has(ext(x.path))?'binary_candidate':'metadata'})).sort((a,b)=>a.path.localeCompare(b.path));
  offset=Math.max(0,Math.floor(Number(offset))||0);limit=Math.max(1,Math.min(100,Math.floor(Number(limit))||100));
  return {repo,ref,commit:c.commit,tree:c.tree,total:discovered.length,offset,nextOffset:offset+limit<discovered.length?offset+limit:null,entries:discovered.slice(offset,offset+limit),inventoryComplete:true};
}
async function sourceFromGit({request,fetcher=fetch,token,repo,commit,path,expectedBlobSha}){
  if(!/^[a-f0-9]{40}$/.test(commit)||!/^[a-f0-9]{40}$/.test(expectedBlobSha))throw fail('Source requires immutable commit and Git blob SHA.');
  const sha=await fileBlob(request,repo,path,commit);if(sha!==expectedBlobSha)throw fail('Source Git blob identity mismatch.','github_lfs_source_conflict',409);
  const raw=async()=>{const r=await http(fetcher,'https://api.github.com'+route(repo,'/git/blobs/'+sha),{headers:{Authorization:'Bearer '+token,Accept:'application/vnd.github.raw+json','User-Agent':'home-center-lfs'}},'Source Git blob');return r.body;};
  const first=await digest(await raw());const gitCheck=await digest(await raw(),{gitSize:first.size});if(gitCheck.gitSha!==sha||gitCheck.oid!==first.oid||gitCheck.size!==first.size)throw fail('Git source blob failed immutable SHA-1 readback.','github_lfs_git_blob_mismatch',409);
  const ptr=first.small&&parsePointer(first.small);
  if(ptr)return {want:ptr,source:()=>download(fetcher,token,repo,ptr),sourceWasLfs:true};
  if(first.small&&first.small.toString().startsWith('version https://git-lfs.github.com/spec/v1'))throw fail('Unsupported or malformed source LFS pointer.','github_lfs_pointer_invalid',409);
  return {want:oidSpec(first.oid,first.size),source:raw,sourceWasLfs:false};
}
module.exports={MAX_BYTES,BINARY,MODEL,oidSpec,pointer,parsePointer,digest,assertDigest,verifyRemote,upload,publish,inventory,sourceFromGit,safeRepo,safePath};
