#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
VERSION=2.3.0
BASE=26eb0e480d71715a5b7b68961c452307728df255
PARENT_BRANCH=campaign/hc-creator-live-v2.2.0
BRANCH=campaign/hc-creator-live-v2.3.0
STATE="$HOME/.local/state/hc-creator/p4-v2.3.0"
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
r=dict(campaign='HC-CREATOR-001',stage='P4-publication-recovery',version=version,status=phase,exit=int(rc),commit=commit,remote=remote,deployed=False,providerCalls=0,time_utc=datetime.datetime.now(datetime.timezone.utc).isoformat(),log=str(log),diagnostic_tail=[redact(s) for s in tail] if int(rc) else [])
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
 printf '%s\n' '/functions/creator_native_live.js' '/functions/creator_mutations.js' '/functions/creator_mutations.test.js' '/functions/creator_publication.js' '/functions/creator_publication.test.js' '/functions/creator_publication_recovery.test.js' '/tools/campaigns/creator_approve.py' '/docs/CREATOR_NATIVE_PUBLICATION_P4.md' '/tools/campaigns/hc-creator-live-v2.3.0.sh' '/functions/creator_native_live.test.js' '/functions/home_center_mcp.js' | git -C "$TMP" sparse-checkout set --no-cone --stdin
 GIT_LFS_SKIP_SMUDGE=1 git -C "$TMP" switch -c "$BRANCH" "$BASE"
 mv "$TMP" "$WORK"
fi
cd "$WORK"
[[ $(git remote get-url origin) == "$URL" ]] || { echo "Private checkout remote mismatch"; false; }
[[ $(git branch --show-current) == "$BRANCH" ]]
HEAD=$(git rev-parse HEAD)
if [[ "$HEAD" != "$BASE" ]]; then
 [[ $(git rev-parse HEAD^) == "$BASE" ]]
 [[ $(git log -1 --format=%s) == 'HC-CREATOR-001 P4 resumable publication and expanded Instagram formats' ]]
 [[ -z $(git status --porcelain) ]]
else
 [[ -z $(git status --porcelain) ]]
 PHASE=author
 python3 - <<'PAYLOAD'
import pathlib,subprocess
p=pathlib.Path('functions/creator_publication.js'); s=p.read_text(); assert p.read_bytes()==subprocess.check_output(['git','show','HEAD:'+str(p)])
def replace(old,new):
 global s
 assert s.count(old)==1,old
 s=s.replace(old,new)
replace("['accountId','artifactId','sha256','bytes','format','caption']", "['accountId','artifactId','sha256','bytes','format','caption','assets']")
replace("if(!/^[A-Za-z0-9_.-]{1,180}$/.test(p.artifactId", "if(op==='creator.instagram.container.create'&&p.format==='CAROUSEL'){if(Object.hasOwn(p,'artifactId')||Object.hasOwn(p,'sha256')||Object.hasOwn(p,'bytes')||!Array.isArray(p.assets)||p.assets.length<2||p.assets.length>10||typeof p.caption!=='string'||p.caption.length>2200)throw fail('INVALID_CAROUSEL');for(const a of p.assets){if(!a||Object.keys(a).some(k=>!['artifactId','sha256','bytes','format'].includes(k))||!['IMAGE','VIDEO'].includes(a.format))throw fail('INVALID_CAROUSEL_CHILD');validate(op,{...a,format:a.format==='VIDEO'?'REELS':'IMAGE',accountId:p.accountId,caption:''});}return;}\n if(Object.hasOwn(p,'assets'))throw fail('INVALID_PACKAGE');\n if(!/^[A-Za-z0-9_.-]{1,180}$/.test(p.artifactId")
replace("!['IMAGE','REELS'].includes(p.format)","!['IMAGE','REELS','STORY_IMAGE','STORY_VIDEO'].includes(p.format)")
replace("p.format==='REELS')?", "['REELS','STORY_VIDEO'].includes(p.format))?")
replace("if(prior.exists){const r=prior.data();if(r.digest!==digest)throw fail('IDEMPOTENCY_CONFLICT',409);return {status:r.status,providerId:r.providerId||null,replayed:true};}","if(prior.exists){const r=prior.data();if(r.digest!==digest)throw fail('IDEMPOTENCY_CONFLICT',409);if(platform==='youtube'&&r.uploadSession&&r.status==='needs_reconciliation'&&!r.providerId){const {token}=await session({google,owner,platform,loadConfig:async()=>c,fetcher});const asset=await assetResolver(user,p,operation);authorize(owner,operation,args,c.approvalKey);return resumeOwned({db,ref,r,asset,p,c,token,fetcher});}return {status:r.status,providerId:r.providerId||null,replayed:true};}")
replace("}else asset=await assetResolver(user,p,operation);", "}else if(p.format==='CAROUSEL'){asset=[];for(const a of p.assets)asset.push(await assetResolver(user,{...a,format:a.format==='VIDEO'?'REELS':'IMAGE'},operation));}else asset=await assetResolver(user,p,operation);")
replace("createdAt:new Date().toISOString()});return true;", "createdAt:new Date().toISOString(),...(p.format?{format:p.format}:{}),...(platform==='youtube'?{leaseUntil:Date.now()+300000}:{})});return true;")
start=s.index(' const response=await json(await call(fetcher,url,token,'); end=s.index('\n }\n const root=',start)
s=s[:start]+''' await ref.update({uploadSession:url,uploadGeneration:asset.generation});
 return await finishUpload({ref,asset,p,c,token,fetcher,url,offset:0});'''+s[end:]
start=s.index(" if(operation.endsWith('.create')){const [url]");end=s.index('\n const r=await post(fetcher,root+\'/media_publish\'',start)
s=s[:start]+''' if(operation.endsWith('.create')){let body;
 const signed=async a=>(await a.file.getSignedUrl({version:'v4',action:'read',expires:Date.now()+3600000,queryParams:{generation:a.generation}}))[0];
 if(p.format==='CAROUSEL'){
 const children=[];for(let i=0;i<asset.length;i++){const url=await signed(asset[i]);const child=await post(fetcher,root+'/media',token,{is_carousel_item:true,...(p.assets[i].format==='IMAGE'?{image_url:url}:{media_type:'VIDEO',video_url:url})});children.push(igId(child.id));await ref.update({childIds:children});}
 for(const child of children){const live=await get(fetcher,`https://graph.instagram.com/${c.apiVersion}/${child}?fields=id,status_code`,token);if(live.status_code!=='FINISHED')throw fail('CAROUSEL_CHILD_PROCESSING');}
 body={media_type:'CAROUSEL',children:children.join(','),caption:p.caption};
 }else{const url=await signed(asset);body=instagramBody(p,url);}
 const r=await post(fetcher,root+'/media',token,body);providerId=igId(r.id);await ref.update({providerId});const live=await get(fetcher,`https://graph.instagram.com/${c.apiVersion}/${providerId}?fields=id,status_code`,token);const status=String(live.id)===providerId?'container_created':'needs_reconciliation';await ref.update({status});return {status,providerId,processingStatus:live.status_code,published:false};}'''+s[end:]
replace("const verified=String(live.id)===providerId&&typeof live.permalink==='string'&&live.permalink.startsWith('https://www.instagram.com/');", "const verified=String(live.id)===providerId&&(container.format?.startsWith('STORY_')?Boolean(live.media_type):typeof live.permalink==='string'&&live.permalink.startsWith('https://www.instagram.com/'));")
replace('permalink:verified?live.permalink:null','permalink:verified?(live.permalink||null):null')
# Durable session kept in server-only receipt. Never expose it to clients. Lease prevents competing resume.
replace('module.exports={entries,run,validate,authorize,uploadURL};', '''function instagramBody(p,url){if(p.format.startsWith('STORY_'))return {media_type:'STORIES',...(p.format==='STORY_IMAGE'?{image_url:url}:{video_url:url})};return {caption:p.caption,...(p.format==='IMAGE'?{image_url:url}:{media_type:'REELS',video_url:url})};}
function nextOffset(range,size){if(!range)return 0;const m=/^bytes=0-(\\d+)$/.exec(range);if(!m||!Number.isSafeInteger(Number(m[1]))||Number(m[1])>=size-1)throw fail('UPLOAD_RANGE_INVALID');return Number(m[1])+1;}
async function finishUpload({ref,asset,p,c,token,fetcher,url,offset,response}){
 if(!response){response=await call(fetcher,uploadURL(url),token,{method:'PUT',headers:{'Content-Type':asset.mime,'Content-Length':String(asset.size-offset),'Content-Range':`bytes ${offset}-${asset.size-1}/${asset.size}`},body:asset.file.createReadStream({start:offset,validation:false}),duplex:'half'});}
 const result=await json(response);if(!/^[A-Za-z0-9_-]{11}$/.test(result.id||''))throw fail('VIDEO_ID_UNVERIFIED');const providerId=result.id;await ref.update({providerId,uploadSession:null});const v=await get(fetcher,'https://www.googleapis.com/youtube/v3/videos?'+new URLSearchParams({part:'snippet,status',id:providerId}),token);const item=v.items?.[0];const verified=item?.id===providerId&&item.snippet?.channelId===c.accountId&&item.snippet.title===p.title&&item.status?.privacyStatus===p.privacyStatus;const status=verified?'uploaded_readback_verified':'needs_reconciliation';await ref.update({status,leaseUntil:0});return {status,providerId,providerReadbackVerified:verified,publicPlaybackVerified:false};
}
async function resumeOwned({db,ref,r,asset,p,c,token,fetcher}){
 if(String(r.uploadGeneration)!==String(asset.generation))throw fail('UPLOAD_GENERATION_CHANGED');const url=uploadURL(r.uploadSession);
 await db.runTransaction(async tx=>{const x=(await tx.get(ref)).data();if(x.providerId||x.uploadSession!==r.uploadSession||x.leaseUntil>Date.now())throw fail('UPLOAD_BUSY_OR_CHANGED',409);tx.update(ref,{leaseUntil:Date.now()+300000});});
 try{const response=await fetcher(url,{method:'PUT',headers:{Authorization:`Bearer ${token}`,'Content-Length':'0','Content-Range':`bytes */${asset.size}`},redirect:'manual',signal:AbortSignal.timeout(20000)});if(response.status===308){const offset=nextOffset(response.headers.get('range'),asset.size);await response.body?.cancel();return await finishUpload({ref,asset,p,c,token,fetcher,url,offset});}if(response.ok)return await finishUpload({ref,asset,p,c,token,fetcher,url,response});throw fail('UPLOAD_SESSION_UNAVAILABLE');}catch{throw fail('PUBLICATION_NEEDS_RECONCILIATION',502);}finally{await ref.update({leaseUntil:0}).catch(()=>{});}
}
module.exports={entries,run,validate,authorize,uploadURL,instagramBody,nextOffset};''')
# Never release lease for an ambiguous initial invocation early? existing catch only records error; five minute expiry permits safe status query.
p.write_text(s)
q=pathlib.Path('functions/creator_publication_recovery.test.js');assert not q.exists();q.write_text(''''use strict';
const test=require('node:test'),assert=require('node:assert/strict'),m=require('./creator_publication');
test('resume only confirmed bytes',()=>{assert.equal(m.nextOffset(null,100),0);assert.equal(m.nextOffset('bytes=0-49',100),50);for(const r of ['bytes=1-49','bytes=0-99','garbage'])assert.throws(()=>m.nextOffset(r,100));});
const a={artifactId:'fixture',sha256:'a'.repeat(64),bytes:123,format:'IMAGE'};
test('carousel validates each bound asset',()=>{const p={accountId:'123',format:'CAROUSEL',caption:'test',assets:[a,{...a,format:'VIDEO'}]};m.validate('creator.instagram.container.create',p);assert.throws(()=>m.validate('creator.instagram.container.create',{...p,assets:[a]}));assert.throws(()=>m.validate('creator.instagram.container.create',{...p,assets:[a,{...a,url:'https://evil.test'}]}));});
test('story payload selects media field',()=>{assert.deepEqual(m.instagramBody({format:'STORY_VIDEO'},'signed'),{media_type:'STORIES',video_url:'signed'});assert.deepEqual(m.instagramBody({format:'STORY_IMAGE'},'signed'),{media_type:'STORIES',image_url:'signed'});});
''')
q=pathlib.Path('docs/CREATOR_NATIVE_PUBLICATION_P4.md');q.parent.mkdir(exist_ok=True);assert not q.exists();q.write_text("# P4 publication recovery and formats\nResumes YouTube with the same request ID and renewed exact-payload approval using server-only session URI and provider-confirmed byte range. No new upload session after ambiguity. Five minute lease prevents simultaneous recovery. Existing 512 MiB limit remains. Instagram story and carousel payloads added; carousel children must finish immediately or the receipt stops for reconciliation (no automatic child recovery yet). Stories require provider eligibility. No analytics storage/polling. Source only; no deployment or real provider acceptance.\n")
PAYLOAD
 mkdir -p tools/campaigns
 [[ ! -e tools/campaigns/hc-creator-live-v2.3.0.sh ]]
 cp "$SELF" tools/campaigns/hc-creator-live-v2.3.0.sh
 PHASE=tests
 node --check functions/home_center_mcp.js
 node --check functions/creator_native_live.js
 node --test functions/creator_native_live.test.js functions/creator_mutations.test.js functions/creator_publication.test.js functions/creator_publication_recovery.test.js
 bash -n tools/campaigns/hc-creator-live-v2.3.0.sh
 PHASE=commit
 for key in user.name user.email; do
   if ! git config --get "$key" >/dev/null; then
     value=$(git -C "$ROOT" config --get "$key")
     [[ -n "$value" ]] || { echo "Missing Git author $key"; false; }
     git config --local "$key" "$value"
   fi
 done
 git add -- functions/creator_publication.js functions/creator_publication_recovery.test.js docs/CREATOR_NATIVE_PUBLICATION_P4.md tools/campaigns/hc-creator-live-v2.3.0.sh
 python3 - <<'CHECKPATHS'
import subprocess
expected={'functions/creator_publication_recovery.test.js', 'tools/campaigns/hc-creator-live-v2.3.0.sh', 'functions/creator_publication.js', 'docs/CREATOR_NATIVE_PUBLICATION_P4.md'}
actual=set(subprocess.check_output(['git','diff','--cached','--name-only','-z']).decode().strip('\0').split('\0'))
assert actual==expected,actual^expected
CHECKPATHS
 git diff --cached --check
 git diff --cached --stat
 git commit -m 'HC-CREATOR-001 P4 resumable publication and expanded Instagram formats'
fi
PHASE=readback
COMMIT=$(git rev-parse HEAD)
node --test functions/creator_native_live.test.js functions/creator_mutations.test.js functions/creator_publication.test.js functions/creator_publication_recovery.test.js
[[ -z $(git status --porcelain) ]]
# Publish only isolated review branch; no main mutation, deployment or provider calls.
PHASE=push
REMOTE=$(timeout 45 git ls-remote origin "refs/heads/$BRANCH" | cut -f1)
if [[ -z "$REMOTE" ]]; then timeout 120 git push origin "HEAD:refs/heads/$BRANCH"; else [[ "$REMOTE" == "$COMMIT" ]]; fi
[[ $(timeout 45 git ls-remote origin "refs/heads/$BRANCH" | cut -f1) == "$COMMIT" ]]
receipt 0 SOURCE_BRANCH_VERIFIED "$COMMIT" verified
printf 'Review: https://github.com/Valar05/home-center/tree/%s\n' "$BRANCH"
