#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
VERSION=2.2.0
BASE=d68c3a3a81c41bdc9bb9a11fe6c70a9f0d510f7f
PARENT_BRANCH=campaign/hc-creator-live-v2.1.0
BRANCH=campaign/hc-creator-live-v2.2.0
STATE="$HOME/.local/state/hc-creator/p3-v2.2.0"
WORK="$STATE/worktree"
mkdir -p "$STATE"
SELF=$(realpath "$0")
MODE=${1:-status}
LOG="$STATE/run.log"
receipt(){
 local rc=$1 phase=$2 commit=${3:-none} remote=${4:-unverified}
 python3 - "$STATE" "$VERSION" "$phase" "$rc" "$commit" "$remote" <<'RECEIPT'
import json,pathlib,sys,re,datetime
state,version,phase,rc,commit,remote=sys.argv[1:]; p=pathlib.Path(state)
log=p/'run.log'; tail=log.read_text(errors='replace').splitlines()[-25:] if log.exists() else []
def redact(s):
 s=re.sub(r'https?://[^\s/@]+@','https://[redacted]@',s)
 s=re.sub(r'(?i)(authorization|access_token|refresh_token|password|client_secret|token)(\s*[:=]\s*)[^\s,;]+',r'\1\2[redacted]',s)
 s=re.sub(r'(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+)', '[redacted]',s)
 return s[:500]
r=dict(campaign='HC-CREATOR-001',stage='P3-publication',version=version,status=phase,exit=int(rc),commit=commit,remote=remote,deployed=False,providerCalls=0,time_utc=datetime.datetime.now(datetime.timezone.utc).isoformat(),log=str(log),diagnostic_tail=[redact(s) for s in tail] if int(rc) else [])
t=p/'latest.json.tmp'; t.write_text(json.dumps(r,ensure_ascii=False)+'\n'); t.replace(p/'latest.json')
with (p/'history.jsonl').open('a') as f:f.write(json.dumps(r,ensure_ascii=False)+'\n')
RECEIPT
 cat "$STATE/latest.json"
 if command -v termux-clipboard-set >/dev/null; then timeout 5 termux-clipboard-set < "$STATE/latest.json" || true; fi
}
if [[ "$MODE" == status || "$MODE" == receipts ]]; then
 if [[ -f "$STATE/latest.json" ]]; then cat "$STATE/latest.json"; else echo 'No run recorded'; fi
 exit 0
fi
[[ "$MODE" == run || "$MODE" == resume ]] || { echo 'Usage: run|resume|status|receipts'; exit 2; }
command -v flock >/dev/null || { receipt 1 FLOCK_MISSING; exit 1; }
exec 9>"$STATE/run.lock"; flock -n 9 || { echo 'Campaign already active'; exit 1; }
PHASE=preflight
: > "$LOG"
# Keep command output visible and retain diagnostics, without shell tracing.
exec > >(tee -a "$LOG") 2>&1
trap 'rc=$?; receipt "$rc" "FAILED_${PHASE}" "${COMMIT:-none}"; exit "$rc"' ERR
for c in git node python3 sha256sum timeout; do command -v "$c" >/dev/null; done
ROOT=$(realpath "${HC_REPO:-$HOME/storage/documents/GodotProjects/home-center}")
[[ $(git -C "$ROOT" rev-parse --show-toplevel | xargs realpath) == "$ROOT" ]]
URL=$(git -C "$ROOT" remote get-url origin)
case "$URL" in https://github.com/Valar05/home-center|https://github.com/Valar05/home-center.git|git@github.com:Valar05/home-center.git|ssh://git@github.com/Valar05/home-center.git) ;; *) echo 'Wrong remote'; false;; esac
printf 'CAMPAIGN=%s\nREPO=%s\nBASE=%s\nBRANCH=%s\nWORK=%s\nSCRIPT_SHA=' "$VERSION" "$ROOT" "$BASE" "$BRANCH" "$WORK"; sha256sum "$SELF"
# Existing working tree is never checked out, reset, staged or cleaned.
[[ $(timeout 45 git -C "$ROOT" ls-remote origin "refs/heads/$PARENT_BRANCH" | cut -f1) == "$BASE" ]]
# A superseded branch is never merged or deleted by this installer.
PHASE=isolated_checkout
# A private independent clone avoids linked-worktree metadata on Android shared storage.
# Sparse checkout is sufficient for this text-only patch; the Git tree retains all other paths.
if [[ ! -d "$WORK" ]]; then
 TMP=$(mktemp -d "$STATE/clone.XXXXXX")
 printf 'Cloning into private storage: %s\n' "$TMP"
 PHASE=private_clone
 GIT_LFS_SKIP_SMUDGE=1 timeout 180 git clone --no-checkout --depth=1 --single-branch --branch "$PARENT_BRANCH" --filter=blob:none "$URL" "$TMP"
 [[ $(git -C "$TMP" rev-parse HEAD) == "$BASE" ]] || { echo 'Clone base differs from pinned source'; false; }
 PHASE=sparse_checkout
 git -C "$TMP" sparse-checkout init --no-cone
 printf '%s\n' '/functions/creator_native_live.js' '/functions/creator_mutations.js' '/functions/creator_mutations.test.js' '/functions/creator_publication.js' '/functions/creator_publication.test.js' '/tools/campaigns/creator_approve.py' '/docs/CREATOR_NATIVE_PUBLICATION_P3.md' '/tools/campaigns/hc-creator-live-v2.2.0.sh' '/functions/creator_native_live.test.js' '/functions/home_center_mcp.js' | git -C "$TMP" sparse-checkout set --no-cone --stdin
 GIT_LFS_SKIP_SMUDGE=1 git -C "$TMP" switch -c "$BRANCH" "$BASE"
 mv "$TMP" "$WORK"
fi
cd "$WORK"
[[ $(git remote get-url origin) == "$URL" ]] || { echo "Private checkout remote mismatch"; false; }
[[ $(git branch --show-current) == "$BRANCH" ]]
HEAD=$(git rev-parse HEAD)
if [[ "$HEAD" != "$BASE" ]]; then
 [[ $(git rev-parse HEAD^) == "$BASE" ]]
 [[ $(git log -1 --format=%s) == 'HC-CREATOR-001 P3 verified artifact publication' ]]
 [[ -z $(git status --porcelain) ]]
else
 [[ -z $(git status --porcelain) ]]
 PHASE=author
 printf '%s\n' 'Allowed paths: functions/creator_native_live.js functions/creator_publication.js functions/creator_publication.test.js tools/campaigns/creator_approve.py docs/CREATOR_NATIVE_PUBLICATION_P3.md tools/campaigns/hc-creator-live-v2.2.0.sh'
 python3 - <<'PAYLOAD'
import pathlib,subprocess
p=pathlib.Path('functions/creator_native_live.js'); raw=p.read_bytes()
assert raw==subprocess.check_output(['git','show','HEAD:functions/creator_native_live.js']), 'Pinned predecessor mismatch'
assert b"const publication=require(" not in raw
patch="\nconst publication=require('./creator_publication');\nconst previousPublicationRun=module.exports.run,previousPublicationEntries=module.exports.entries;\nmodule.exports.entries=()=>({...previousPublicationEntries(),...publication.entries()});\nmodule.exports.run=async function(input){\n if(Object.hasOwn(publication.entries(),input.operation))return publication.run({...input,session,loadConfig:input.loadConfig||load});\n const result=await previousPublicationRun(input);\n if(input.operation==='creator.capabilities')return {...result,operations:module.exports.entries(),nativeMediaUploadImplemented:true,instagramContainerPublicationImplemented:true,publishingImplemented:true,offlineInstagramSchedulingImplemented:false,publicationLiveVerified:false};\n return result;\n};\n"
payload={'functions/creator_publication.js': "'use strict';\nconst {createHash,createHmac,timingSafeEqual}=require('node:crypto');\nconst {canonical,envelope}=require('./creator_mutations');\nconst hash=x=>createHash('sha256').update(x).digest('hex');\nconst fail=(code,status=400)=>Object.assign(new Error(code),{code,status});\nconst ops={'creator.youtube.upload':'Upload verified video artifact to YouTube','creator.instagram.container.create':'Create image or Reel container from verified artifact','creator.instagram.container.publish':'Publish an owned ready container','creator.publication.status':'Inspect own publication receipt and live provider status'};\nconst entries=()=>Object.fromEntries(Object.entries(ops).map(([name,summary])=>[name,{summary,write:!name.endsWith('.status'),requiresRequestId:true,requiredScopes:[],input:{requestId:'stable request ID',payload:'exact approved publication payload',approval:'owner HMAC for writes'}}]));\nfunction authorize(owner,operation,args,key,now=Date.now()){\n const {requestId,payload,approval}=args;\n if(!/^[A-Za-z0-9_-]{16,100}$/.test(requestId||'')||!Object.hasOwn(ops,operation)||operation.endsWith('.status')||!payload||typeof payload!=='object'||Array.isArray(payload)||!approval||!Number.isSafeInteger(approval.expiresAt)||approval.expiresAt<=now||approval.expiresAt>now+900000||!/^[a-f0-9]{64}$/.test(approval.signature||'')||!/^[a-f0-9]{64}$/.test(key||''))throw fail('OWNER_APPROVAL_REQUIRED',403);\n const body=envelope(owner,operation,requestId,payload,approval.expiresAt);if(Buffer.byteLength(body)>16000)throw fail('PAYLOAD_TOO_LARGE');\n if(!timingSafeEqual(createHmac('sha256',Buffer.from(key,'hex')).update(body).digest(),Buffer.from(approval.signature,'hex')))throw fail('OWNER_APPROVAL_MISMATCH',403);\n return hash(canonical({owner,operation,payload}));\n}\nfunction validate(op,p){\n const allowed=op==='creator.youtube.upload'?['accountId','artifactId','sha256','bytes','title','description','categoryId','tags','privacyStatus','madeForKids','containsSyntheticMedia']:op==='creator.instagram.container.create'?['accountId','artifactId','sha256','bytes','format','caption']:['accountId','containerRequestId'];\n if(!p||Object.keys(p).some(k=>!allowed.includes(k))||typeof p.accountId!=='string')throw fail('INVALID_PACKAGE');\n if(op.endsWith('.publish')){if(!/^[A-Za-z0-9_-]{16,100}$/.test(p.containerRequestId||''))throw fail('INVALID_CONTAINER_REQUEST');return;}\n if(!/^[A-Za-z0-9_.-]{1,180}$/.test(p.artifactId||'')||!/^[a-f0-9]{64}$/.test(p.sha256||'')||!/^\\d{1,10}$/.test(String(p.bytes))||Number(p.bytes)<1||Number(p.bytes)>512*1024*1024)throw fail('INVALID_ASSET_OR_SIZE_LIMIT');\n if(op==='creator.youtube.upload'){\n if(typeof p.title!=='string'||!p.title.trim()||p.title.length>100||typeof p.description!=='string'||p.description.length>5000||!/^[0-9]+$/.test(p.categoryId||'')||!['private','unlisted','public'].includes(p.privacyStatus)||typeof p.madeForKids!=='boolean'||typeof p.containsSyntheticMedia!=='boolean'||(p.tags!==undefined&&(!Array.isArray(p.tags)||p.tags.some(t=>typeof t!=='string')||p.tags.join(',').length>500)))throw fail('INVALID_YOUTUBE_METADATA');\n }else if(!['IMAGE','REELS'].includes(p.format)||typeof p.caption!=='string'||p.caption.length>2200)throw fail('INVALID_INSTAGRAM_METADATA');\n}\nasync function resolveAsset(user,p,op){\n const {readArtifactOperation,ARTIFACT_BUCKET}=require('./artifact_ingest_service');const {Storage}=require('@google-cloud/storage');\n const storage=new Storage();const {manifest:m}=await readArtifactOperation({storage,user,args:{artifactId:p.artifactId}});const d=m.destination;\n if(m.ownerEmail!==String(user.email).trim().toLowerCase()||m.artifactId!==p.artifactId||!m.verification?.verified||!m.retention?.immutable||d.bucket!==ARTIFACT_BUCKET||d.sha256!==p.sha256||Number(d.byteCount)!==Number(p.bytes))throw fail('ARTIFACT_IDENTITY_MISMATCH',403);\n const mime=m.source?.mimeType;if((op==='creator.youtube.upload'||p.format==='REELS')?!['video/mp4','video/quicktime'].includes(mime):mime!=='image/jpeg')throw fail('MEDIA_TYPE_UNSUPPORTED');\n const bucket=storage.bucket(d.bucket);const [meta]=await bucket.file(d.objectName).getMetadata();if(!meta.generation||Number(meta.size)!==Number(p.bytes))throw fail('ARTIFACT_GENERATION_MISMATCH');\n const file=bucket.file(d.objectName,{generation:meta.generation});const h=createHash('sha256');let n=0;for await(const chunk of file.createReadStream()){n+=chunk.length;if(n>Number(p.bytes))throw fail('ARTIFACT_SIZE_MISMATCH');h.update(chunk);}if(n!==Number(p.bytes)||h.digest('hex')!==p.sha256)throw fail('ARTIFACT_READBACK_MISMATCH');return {file,mime,size:n,generation:String(meta.generation)};\n}\nfunction uploadURL(s){let u;try{u=new URL(s);}catch{throw fail('UPLOAD_URL_INVALID');}if(u.protocol!=='https:'||u.hostname!=='www.googleapis.com'||u.port||u.username||u.password||u.pathname!=='/upload/youtube/v3/videos'||!u.searchParams.has('upload_id'))throw fail('UPLOAD_URL_INVALID');return u.toString();}\nasync function call(fetcher,url,token,opts={}){let r;try{r=await fetcher(url,{...opts,headers:{Authorization:`Bearer ${token}`,Accept:'application/json',...opts.headers},redirect:'manual',signal:AbortSignal.timeout(opts.body?.pipe?180000:20000)});}catch{throw fail('PROVIDER_TRANSPORT_AMBIGUOUS',502);}if(!r.ok)throw fail('PROVIDER_HTTP_'+r.status,502);return r;}\nasync function json(r){let n=0,a=[];for await(const chunk of r.body){n+=chunk.length;if(n>2097152)throw fail('PROVIDER_RESPONSE_LIMIT',502);a.push(Buffer.from(chunk));}try{return JSON.parse(Buffer.concat(a).toString());}catch{throw fail('PROVIDER_RESPONSE_INVALID',502);}}\nconst post=(fetcher,url,token,body)=>call(fetcher,url,token,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)}).then(json);\nconst get=(fetcher,url,token)=>call(fetcher,url,token).then(json);\nconst igId=x=>{if(!/^\\d{1,32}$/.test(String(x)))throw fail('INVALID_PROVIDER_ID');return String(x);};\nasync function run({admin,google,user,operation,args={},session,loadConfig,fetcher=fetch,assetResolver=resolveAsset}){\n const email=String(user?.email||'').trim().toLowerCase();if(!email.includes('@'))throw fail('CREATOR_IDENTITY_REQUIRED',403);const owner=hash(email),db=admin.firestore();\n const refFor=id=>{if(!/^[A-Za-z0-9_-]{16,100}$/.test(id||''))throw fail('INVALID_REQUEST_ID');return db.collection('creatorPublicationReceipts').doc(hash(owner+':'+id));};const ref=refFor(args.requestId);\n const prior=await ref.get();if(operation==='creator.publication.status'){if(!prior.exists)throw fail('RECEIPT_NOT_FOUND',404);const r=prior.data();const result={status:r.status,providerId:r.providerId||null,platform:r.platform};if(!r.providerId)return result;const {c,token}=await session({google,owner,platform:r.platform,loadConfig,fetcher});if(c.accountId!==r.accountId)throw fail('ACCOUNT_MISMATCH',403);if(r.platform==='youtube'){const v=await get(fetcher,'https://www.googleapis.com/youtube/v3/videos?'+new URLSearchParams({part:'snippet,status,processingDetails',id:r.providerId}),token);const item=v.items?.[0];if(!item||item.snippet?.channelId!==c.accountId)throw fail('VIDEO_READBACK_UNVERIFIED');return {...result,live:item};}const fields=r.operation.endsWith('.create')?'id,status_code':'id,permalink,media_type';return {...result,live:await get(fetcher,`https://graph.instagram.com/${c.apiVersion}/${igId(r.providerId)}?fields=${fields}`,token)};}\n const p=args.payload;validate(operation,p);const platform=operation.includes('.youtube.')?'youtube':'instagram';const c=await loadConfig(owner,platform);if(c.accountId!==p.accountId)throw fail('ACCOUNT_MISMATCH',403);const digest=authorize(owner,operation,args,c.approvalKey);if(prior.exists){const r=prior.data();if(r.digest!==digest)throw fail('IDEMPOTENCY_CONFLICT',409);return {status:r.status,providerId:r.providerId||null,replayed:true};}\n const {token}=await session({google,owner,platform,loadConfig:async()=>c,fetcher});let asset,container,sourceRef;\n if(operation.endsWith('.publish')){sourceRef=refFor(p.containerRequestId);const s=await sourceRef.get();container=s.data();if(!s.exists||container.operation!=='creator.instagram.container.create'||container.accountId!==c.accountId||container.status!=='container_created')throw fail('CONTAINER_NOT_OWNED_OR_READY');const live=await get(fetcher,`https://graph.instagram.com/${c.apiVersion}/${igId(container.providerId)}?fields=id,status_code`,token);if(live.status_code!=='FINISHED')throw fail('CONTAINER_NOT_FINISHED',409);}else asset=await assetResolver(user,p,operation);\n // Recheck the short-lived owner authorization after potentially lengthy byte verification.\n authorize(owner,operation,args,c.approvalKey);\n const claim=await db.runTransaction(async tx=>{const old=await tx.get(ref);if(old.exists){if(old.data().digest!==digest)throw fail('IDEMPOTENCY_CONFLICT',409);return false;}if(sourceRef){const s=await tx.get(sourceRef);if(s.data()?.publishClaim)throw fail('CONTAINER_ALREADY_CLAIMED',409);tx.update(sourceRef,{publishClaim:args.requestId});}tx.create(ref,{owner,platform,accountId:c.accountId,operation,digest,status:'needs_reconciliation',createdAt:new Date().toISOString()});return true;});if(!claim)return {status:'needs_reconciliation',replayed:true};\n let providerId;try{\n if(platform==='youtube'){\n const body={snippet:{title:p.title,description:p.description,categoryId:p.categoryId,...(p.tags?{tags:p.tags}:{})},status:{privacyStatus:p.privacyStatus,selfDeclaredMadeForKids:p.madeForKids,containsSyntheticMedia:p.containsSyntheticMedia}};\n const init=await call(fetcher,'https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status',token,{method:'POST',headers:{'Content-Type':'application/json','X-Upload-Content-Length':String(asset.size),'X-Upload-Content-Type':asset.mime},body:JSON.stringify(body)});const url=uploadURL(init.headers.get('location'));await init.body?.cancel();\n const response=await json(await call(fetcher,url,token,{method:'PUT',headers:{'Content-Type':asset.mime,'Content-Length':String(asset.size),'Content-Range':`bytes 0-${asset.size-1}/${asset.size}`},body:asset.file.createReadStream(),duplex:'half'}));if(!/^[A-Za-z0-9_-]{11}$/.test(response.id||''))throw fail('VIDEO_ID_UNVERIFIED');providerId=response.id;await ref.update({providerId});const v=await get(fetcher,'https://www.googleapis.com/youtube/v3/videos?'+new URLSearchParams({part:'snippet,status',id:providerId}),token);const item=v.items?.[0];const verified=item?.id===providerId&&item.snippet?.channelId===c.accountId&&item.snippet.title===p.title&&item.status?.privacyStatus===p.privacyStatus;const status=verified?'uploaded_readback_verified':'needs_reconciliation';await ref.update({status});return {status,providerId,providerReadbackVerified:verified,publicPlaybackVerified:false};\n }\n const root=`https://graph.instagram.com/${c.apiVersion}/${igId(c.accountId)}`;\n if(operation.endsWith('.create')){const [url]=await asset.file.getSignedUrl({version:'v4',action:'read',expires:Date.now()+3600000,queryParams:{generation:asset.generation}});const body={caption:p.caption,...(p.format==='IMAGE'?{image_url:url}:{media_type:'REELS',video_url:url})};const r=await post(fetcher,root+'/media',token,body);providerId=igId(r.id);await ref.update({providerId});const live=await get(fetcher,`https://graph.instagram.com/${c.apiVersion}/${providerId}?fields=id,status_code`,token);const status=String(live.id)===providerId?'container_created':'needs_reconciliation';await ref.update({status});return {status,providerId,processingStatus:live.status_code,published:false};}\n const r=await post(fetcher,root+'/media_publish',token,{creation_id:container.providerId});providerId=igId(r.id);await ref.update({providerId});const live=await get(fetcher,`https://graph.instagram.com/${c.apiVersion}/${providerId}?fields=id,permalink,media_type`,token);const verified=String(live.id)===providerId&&typeof live.permalink==='string'&&live.permalink.startsWith('https://www.instagram.com/');const status=verified?'published_readback_verified':'needs_reconciliation';await ref.update({status});return {status,providerId,providerReadbackVerified:verified,permalink:verified?live.permalink:null};\n }catch(e){await ref.update({status:'needs_reconciliation',errorCode:String(e.code||'UNKNOWN').match(/^[A-Z0-9_]+$/)?.[0]||'UNKNOWN'}).catch(()=>{});throw fail('PUBLICATION_NEEDS_RECONCILIATION',502);}\n}\nmodule.exports={entries,run,validate,authorize,uploadURL};\n", 'functions/creator_publication.test.js': "'use strict';\nconst test=require('node:test'),assert=require('node:assert/strict'),{createHmac}=require('node:crypto');\nconst m=require('./creator_publication'),{envelope}=require('./creator_mutations');\nconst op='creator.youtube.upload',p={accountId:'UCfixture',artifactId:'test',sha256:'a'.repeat(64),bytes:'1234',title:'Test',description:'Test',categoryId:'22',privacyStatus:'private',madeForKids:false,containsSyntheticMedia:false};\ntest('valid package and required audience/disclosure',()=>{m.validate(op,p);assert.throws(()=>m.validate(op,{...p,madeForKids:undefined}),/INVALID_YOUTUBE_METADATA/);assert.throws(()=>m.validate(op,{...p,bytes:'9999999999'}),/SIZE_LIMIT/);assert.throws(()=>m.validate(op,{...p,url:'https://example.org'}),/INVALID_PACKAGE/);});\ntest('approval binds exact package',()=>{const owner='a'.repeat(64),key='b'.repeat(64),requestId='fixture_request_1234',expiresAt=2000;const approval={expiresAt,signature:createHmac('sha256',Buffer.from(key,'hex')).update(envelope(owner,op,requestId,p,expiresAt)).digest('hex')};assert.match(m.authorize(owner,op,{requestId,payload:p,approval},key,1000),/^[a-f0-9]{64}$/);assert.throws(()=>m.authorize(owner,op,{requestId,payload:{...p,privacyStatus:'public'},approval},key,1000),/MISMATCH/);});\ntest('upload URI restricted to provider',()=>{assert.match(m.uploadURL('https://www.googleapis.com/upload/youtube/v3/videos?upload_id=fixture'),/upload_id/);for(const u of ['https://evil.test/upload/youtube/v3/videos?upload_id=x','https://www.googleapis.com.evil.test/upload/youtube/v3/videos?upload_id=x','https://www.googleapis.com/other?upload_id=x'])assert.throws(()=>m.uploadURL(u),/INVALID/);});\ntest('Instagram source request required, no arbitrary container ID',()=>{const op='creator.instagram.container.publish';m.validate(op,{accountId:'123',containerRequestId:'fixture_request_1234'});assert.throws(()=>m.validate(op,{accountId:'123',containerId:'456'}),/INVALID/);});\n", 'docs/CREATOR_NATIVE_PUBLICATION_P3.md': '# HC-CREATOR-001 P3 media publication v2.2.0\nPinned predecessor d68c3a3a81c41bdc9bb9a11fe6c70a9f0d510f7f. Fresh native reads unchanged, no analytics persistence, polling, cache or cooldown. Reuses owner-scoped verified Home Center artifacts; exact SHA and byte count rechecked against pinned GCS generation. Signed exact-payload approval, durable transaction claim, provider readback and fail-closed ambiguous mutation. YouTube uploads via resumable initiation and bounded single streaming PUT (no automatic resume after interruption). Instagram creates a single JPEG or MP4 Reel container with short-lived signed GCS URL; publish is separate signed operation after FINISHED, source receipt prevents duplicate publish claims. Status queries are live. Upload verification is not public playback. Max 512 MiB per artifact pending runtime budget and timing validation; provider format/eligibility restrictions may be narrower. Requires service account GCS signing authority for Instagram, owner credentials and OAuth scopes. No secrets in source, analytics persistence, public posts or deploy during installation. No carousel, Stories, offline scheduling, credential enrollment or live acceptance yet. Do not retry ambiguous publication with new IDs. Source-only phase.\n'}
for name,value in payload.items():
 q=pathlib.Path(name); assert not q.exists(),name
 q.parent.mkdir(parents=True,exist_ok=True);q.write_text(value)
p.write_bytes(raw+patch.encode())
a=pathlib.Path('tools/campaigns/creator_approve.py'); s=a.read_text(); old="'creator.instagram.comment.reply'}"; assert s.count(old)==1
s=s.replace(old,"'creator.instagram.comment.reply','creator.youtube.upload','creator.instagram.container.create','creator.instagram.container.publish'}");a.write_text(s)
PAYLOAD
 mkdir -p tools/campaigns
 [[ ! -e tools/campaigns/hc-creator-live-v2.2.0.sh ]]
 cp "$SELF" tools/campaigns/hc-creator-live-v2.2.0.sh
 PHASE=tests
 node --check functions/home_center_mcp.js
 node --check functions/creator_native_live.js
 node --test functions/creator_native_live.test.js functions/creator_mutations.test.js functions/creator_publication.test.js
 bash -n tools/campaigns/hc-creator-live-v2.2.0.sh
 PHASE=commit
 for key in user.name user.email; do
   if ! git config --get "$key" >/dev/null; then
     value=$(git -C "$ROOT" config --get "$key")
     [[ -n "$value" ]] || { echo "Missing Git author $key"; false; }
     git config --local "$key" "$value"
   fi
 done
 git add -- functions/creator_native_live.js functions/creator_publication.js functions/creator_publication.test.js tools/campaigns/creator_approve.py docs/CREATOR_NATIVE_PUBLICATION_P3.md tools/campaigns/hc-creator-live-v2.2.0.sh
 python3 - <<'CHECKPATHS'
import subprocess
expected={'docs/CREATOR_NATIVE_PUBLICATION_P3.md', 'functions/creator_native_live.js', 'tools/campaigns/creator_approve.py', 'functions/creator_publication.js', 'functions/creator_publication.test.js', 'tools/campaigns/hc-creator-live-v2.2.0.sh'}
actual=set(subprocess.check_output(['git','diff','--cached','--name-only','-z']).decode().strip('\0').split('\0'))
assert actual==expected, f'Unexpected staged paths: {actual^expected}'
CHECKPATHS
 git diff --cached --check
 git diff --cached --stat
 git commit -m 'HC-CREATOR-001 P3 verified artifact publication'
fi
PHASE=readback
COMMIT=$(git rev-parse HEAD)
node --test functions/creator_native_live.test.js functions/creator_mutations.test.js functions/creator_publication.test.js
[[ -z $(git status --porcelain) ]]
# Publish only isolated review branch; no main mutation, deployment or provider calls.
PHASE=push
REMOTE=$(timeout 45 git ls-remote origin "refs/heads/$BRANCH" | cut -f1)
if [[ -z "$REMOTE" ]]; then timeout 120 git push origin "HEAD:refs/heads/$BRANCH"; else [[ "$REMOTE" == "$COMMIT" ]]; fi
[[ $(timeout 45 git ls-remote origin "refs/heads/$BRANCH" | cut -f1) == "$COMMIT" ]]
receipt 0 SOURCE_BRANCH_VERIFIED "$COMMIT" verified
printf 'Review: https://github.com/Valar05/home-center/tree/%s\n' "$BRANCH"
