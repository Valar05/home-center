#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
VERSION=3.0.0
BASE=1405640e0277b23ef06404ef09d1156b1d4c5c33
PARENT_BRANCH=campaign/hc-creator-live-v2.3.0
BRANCH=campaign/hc-creator-master-v3.0.0
STATE="$HOME/.local/state/hc-creator/master-v3.0.0"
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
r=dict(campaign='HC-CREATOR-001',stage='MASTER',version=version,status=phase,exit=int(rc),commit=commit,remote=remote,deployed=False,providerCalls=0,time_utc=datetime.datetime.now(datetime.timezone.utc).isoformat(),log=str(log),diagnostic_tail=[redact(s) for s in tail] if int(rc) else [])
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
 printf '%s\n' '/functions/creator_native_live.js' '/functions/creator_mutations.js' '/functions/creator_mutations.test.js' '/functions/creator_publication.js' '/functions/creator_publication.test.js' '/functions/creator_publication_recovery.test.js' '/tools/campaigns/creator_approve.py' '/docs/CREATOR_NATIVE_PUBLICATION_P4.md' '/tools/campaigns/hc-creator-live-v2.3.0.sh' '/functions/creator_native_live.test.js' '/functions/home_center_mcp.js' '/functions/index.js' '/functions/package.json' '/functions/package-lock.json' '/firebase.json' '/functions/creator_schedule.js' '/functions/creator_schedule.test.js' '/tools/campaigns/creator_enroll.py' '/tools/campaigns/hc-creator-master-v3.0.0.sh' '/docs/CREATOR_MASTER.md' | git -C "$TMP" sparse-checkout set --no-cone --stdin
 GIT_LFS_SKIP_SMUDGE=1 git -C "$TMP" switch -c "$BRANCH" "$BASE"
 mv "$TMP" "$WORK"
fi
cd "$WORK"
[[ $(git remote get-url origin) == "$URL" ]] || { echo "Private checkout remote mismatch"; false; }
[[ $(git branch --show-current) == "$BRANCH" ]]
HEAD=$(git rev-parse HEAD)
if [[ "$HEAD" != "$BASE" ]]; then
 [[ $(git rev-parse HEAD^) == "$BASE" ]]
 [[ $(git log -1 --format=%s) == 'HC-CREATOR-001 master durable scheduling and enrollment' ]]
 [[ -z $(git status --porcelain) ]]
else
 [[ -z $(git status --porcelain) ]]
 PHASE=author
 mkdir -p functions tools/campaigns docs
 cat > functions/creator_schedule.js <<'JS'
'use strict';
const {createHash,createHmac,timingSafeEqual}=require('node:crypto');
const {canonical,envelope}=require('./creator_mutations');
const publication=require('./creator_publication');
const hash=x=>createHash('sha256').update(x).digest('hex');
const fail=(code,status=400)=>Object.assign(new Error(code),{code,status});
const ops={'creator.schedule.create':'Approve a durable Instagram publication schedule','creator.schedule.cancel':'Cancel a pending schedule','creator.schedule.status':'Read an owned schedule','creator.schedule.list':'List owned schedules'};
const entries=()=>Object.fromEntries(Object.entries(ops).map(([k,summary])=>[k,{summary,write:k.endsWith('.create')||k.endsWith('.cancel'),requiresRequestId:!k.endsWith('.list'),requiredScopes:[],input:{requestId:'stable schedule ID',payload:'exact signed schedule or cancellation payload',approval:'owner HMAC'}}]));
const ownerOf=user=>{const email=String(user?.email||'').trim().toLowerCase();if(!email.includes('@'))throw fail('IDENTITY_REQUIRED',403);return hash(email);};
const validId=x=>typeof x==='string'&&/^[A-Za-z0-9_-]{16,100}$/.test(x);
function auth(owner,operation,args,key,now=Date.now()){
 const {requestId,payload,approval}=args;
 if(!validId(requestId)||!payload||!approval||!Number.isSafeInteger(approval.expiresAt)||approval.expiresAt<=now||approval.expiresAt>now+900000||!/^[a-f0-9]{64}$/.test(key||'')||!/^[a-f0-9]{64}$/.test(approval.signature||''))throw fail('APPROVAL_REQUIRED',403);
 const body=envelope(owner,operation,requestId,payload,approval.expiresAt);if(Buffer.byteLength(body)>16000||!timingSafeEqual(createHmac('sha256',Buffer.from(key,'hex')).update(body).digest(),Buffer.from(approval.signature,'hex')))throw fail('APPROVAL_MISMATCH',403);
 return hash(canonical({owner,operation,payload}));
}
function validate(p,now=Date.now()){
 if(!p||Object.keys(p).some(k=>!['publishAt','publication','accountId'].includes(k))||typeof p.publishAt!=='string'||!/(Z|[+-]\d\d:\d\d)$/.test(p.publishAt)||!Number.isFinite(Date.parse(p.publishAt))||Date.parse(p.publishAt)<now+15*60000||Date.parse(p.publishAt)>now+90*86400000||p.publication?.accountId!==p.accountId)throw fail('SCHEDULE_INVALID');
 publication.validate('creator.instagram.container.create',p.publication);
}
const view=r=>({requestId:r.requestId,state:r.state,publishAt:r.publishAt,accountId:r.accountId,providerId:r.providerId||null,errorCode:r.errorCode||null});
async function run({admin,user,operation,args={},loadConfig}){
 const owner=ownerOf(user),db=admin.firestore(),col=db.collection('creatorSchedules');
 if(operation.endsWith('.list')){const q=await col.where('owner','==',owner).limit(100).get();return {schedules:q.docs.map(d=>view(d.data())),bounded:100};}
 if(!validId(args.requestId))throw fail('REQUEST_ID_INVALID');const ref=col.doc(hash(owner+':'+args.requestId));
 if(operation.endsWith('.status')){const s=await ref.get();if(!s.exists)throw fail('NOT_FOUND',404);return view(s.data());}
 const c=await loadConfig(owner,'instagram');const digest=auth(owner,operation,args,c.approvalKey);
 if(operation.endsWith('.create')){validate(args.payload);if(args.payload.accountId!==c.accountId)throw fail('ACCOUNT_MISMATCH',403);
 return db.runTransaction(async tx=>{const old=await tx.get(ref);if(old.exists){if(old.data().digest!==digest)throw fail('IDEMPOTENCY_CONFLICT',409);return view(old.data());}const r={owner,email:String(user.email).trim().toLowerCase(),requestId:args.requestId,digest,accountId:c.accountId,publishAt:args.payload.publishAt,dueMs:Date.parse(args.payload.publishAt)-10*60000,publication:args.payload.publication,state:'pending'};tx.create(ref,r);return view(r);});}
 if(operation.endsWith('.cancel')){if(Object.keys(args.payload).length!==1||args.payload.accountId!==c.accountId)throw fail('CANCEL_INVALID');return db.runTransaction(async tx=>{const old=await tx.get(ref);if(!old.exists||old.data().accountId!==c.accountId)throw fail('NOT_FOUND',404);const r=old.data();if(!['pending','processing','cancelled'].includes(r.state))throw fail('CANCEL_TOO_LATE',409);tx.update(ref,{state:'cancelled'});return view({...r,state:'cancelled'});});}throw fail('OPERATION_INVALID');
}
function signed(owner,operation,requestId,payload,key){const expiresAt=Date.now()+600000;return {requestId,payload,approval:{expiresAt,signature:createHmac('sha256',Buffer.from(key,'hex')).update(envelope(owner,operation,requestId,payload,expiresAt)).digest('hex')}};}
async function tick({admin,google,loadConfig,session,now=Date.now()}){
 const db=admin.firestore();const due=await db.collection('creatorSchedules').where('dueMs','<=',now).orderBy('dueMs').limit(10).get();
 for(const doc of due.docs){const ref=doc.ref;let r;try{
 r=await db.runTransaction(async tx=>{const s=(await tx.get(ref)).data();if(!['pending','processing'].includes(s.state))return null;if(now>Date.parse(s.publishAt)+5*60000){tx.update(ref,{state:'held_overdue',dueMs:null});return null;}if(s.leaseUntil>now)return null;tx.update(ref,{leaseUntil:now+300000});return s;});if(!r)continue;
 const c=await loadConfig(r.owner,'instagram');if(c.accountId!==r.accountId)throw fail('ACCOUNT_MISMATCH');
 const createId=hash(r.owner+':'+r.requestId+':create'),publishId=hash(r.owner+':'+r.requestId+':publish');
 const invoke=(operation,id,payload)=>publication.run({admin,google,user:{email:r.email},operation,args:signed(r.owner,operation,id,payload,c.approvalKey),session,loadConfig});
 const created=await invoke('creator.instagram.container.create',createId,r.publication);
 if(created.status!=='container_created')throw fail('CREATE_NEEDS_RECONCILIATION');
 const live=await publication.run({admin,google,user:{email:r.email},operation:'creator.publication.status',args:{requestId:createId},session,loadConfig});
 if(live.live?.status_code==='ERROR'||live.live?.status_code==='EXPIRED')throw fail('CONTAINER_FAILED');
 if(now<Date.parse(r.publishAt)||live.live?.status_code!=='FINISHED'){await db.runTransaction(async tx=>{const x=(await tx.get(ref)).data();if(x.state==='cancelled'){tx.update(ref,{dueMs:null,leaseUntil:0});return;}tx.update(ref,{state:'processing',dueMs:now+60000,leaseUntil:0});});continue;}
 const claim=await db.runTransaction(async tx=>{const x=(await tx.get(ref)).data();if(x.state==='cancelled'){tx.update(ref,{dueMs:null,leaseUntil:0});return false;}tx.update(ref,{state:'publishing',dueMs:null});return true;});if(!claim)continue;
 const done=await invoke('creator.instagram.container.publish',publishId,{accountId:r.accountId,containerRequestId:createId});await ref.update({state:done.providerReadbackVerified?'verified':'needs_reconciliation',providerId:done.providerId||null,leaseUntil:0});
 }catch(e){if(r)await ref.update({state:'needs_reconciliation',dueMs:null,leaseUntil:0,errorCode:String(e.code||'UNKNOWN').replace(/[^A-Z0-9_]/g,'').slice(0,100)}).catch(()=>{});}}
}
module.exports={entries,run,tick,validate,auth,signed};
JS
 # Remove completed/cancelled rows from the due query; null compares below numbers in Firestore, so use a future sentinel.
 python3 - <<'PYFIX'
from pathlib import Path
p=Path('functions/creator_schedule.js');s=p.read_text().replace('dueMs:null','dueMs:253402300799999').replace("tx.update(ref,{state:'cancelled'})","tx.update(ref,{state:'cancelled',dueMs:253402300799999})");p.write_text(s)
p=Path('functions/creator_native_live.js');s=p.read_text();s+='''\nconst schedule=require('./creator_schedule');
const priorScheduleEntries=module.exports.entries,priorScheduleRun=module.exports.run;
module.exports.entries=()=>({...priorScheduleEntries(),...schedule.entries()});
module.exports.run=async input=>{if(Object.hasOwn(schedule.entries(),input.operation))return schedule.run({...input,loadConfig:input.loadConfig||load});const r=await priorScheduleRun(input);return input.operation==='creator.capabilities'?{...r,operations:module.exports.entries(),durableInstagramScheduleSourceImplemented:true}:r;};
module.exports.scheduleTick=({admin,google})=>schedule.tick({admin,google,loadConfig:load,session});
''';p.write_text(s)
p=Path('functions/index.js');s=p.read_text();s+='''\n// Creator publication worker: operational jobs only, no analytics polling.
exports.creatorScheduleTick = require('firebase-functions/v2/scheduler').onSchedule({schedule:'every 1 minutes',timeZone:'Etc/UTC',timeoutSeconds:300,maxInstances:1},async()=>require('./creator_native_live').scheduleTick({admin,google}));
''';p.write_text(s)
p=Path('tools/campaigns/creator_approve.py');s=p.read_text();old="allowed={'creator.youtube.video.update'";assert old in s;s=s.replace(old,"allowed={'creator.schedule.create','creator.schedule.cancel','creator.youtube.video.update'",1);p.write_text(s)
PYFIX
 cat > functions/creator_schedule.test.js <<'JS'
'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),s=require('./creator_schedule');
const p={accountId:'123',artifactId:'asset',sha256:'a'.repeat(64),bytes:'123',format:'IMAGE',caption:'fixture'};
test('schedule binds exact artifact and future time',()=>{const now=Date.now(),x={accountId:'123',publishAt:new Date(now+3600000).toISOString(),publication:p};s.validate(x,now);assert.throws(()=>s.validate({...x,accountId:'456'},now));assert.throws(()=>s.validate({...x,publishAt:new Date(now-1).toISOString()},now));});
test('schedule approval binds operation and payload',()=>{const owner='a'.repeat(64),key='b'.repeat(64),id='a'.repeat(32),op='creator.schedule.create',payload={accountId:'123'};const a=s.signed(owner,op,id,payload,key);assert.equal(s.auth(owner,op,a,key).length,64);assert.throws(()=>s.auth(owner,op,{...a,payload:{accountId:'456'}},key));assert.throws(()=>s.auth(owner,'creator.schedule.cancel',a,key));});
JS
 cat > tools/campaigns/creator_enroll.py <<'PYENROLL'
#!/usr/bin/env python3
# Owner terminal only. Credentials never passed as command-line arguments or written to disk.
import getpass,hashlib,json,re,secrets,subprocess,sys
project='home-center-dclar'
email=input('Home Center owner email: ').strip().lower()
if not re.fullmatch(r'[^@\s]+@[^@\s]+',email):sys.exit('Invalid owner email')
owner=hashlib.sha256(email.encode()).hexdigest()
for platform in ('youtube','instagram'):
 if input(f'Enroll/replace {platform} credentials? Type YES: ')!='YES':continue
 c={'owner':owner,'platform':platform,'accountId':input('Verified provider account ID: ').strip()}
 if platform=='youtube':
  if not re.fullmatch(r'UC[A-Za-z0-9_-]{22}',c['accountId']):sys.exit('Invalid YouTube channel ID')
  c.update(clientId=input('OAuth client ID: ').strip(),clientSecret=getpass.getpass('OAuth client secret: '),refreshToken=getpass.getpass('OAuth refresh token: '))
 else:
  if not re.fullmatch(r'\d{1,32}',c['accountId']):sys.exit('Invalid Instagram account ID')
  c.update(apiVersion=input('Approved Graph API version (vNN.N): ').strip(),accessToken=getpass.getpass('Instagram access token: '))
  if not re.fullmatch(r'v\d+\.\d+',c['apiVersion']):sys.exit('Invalid version')
 key=getpass.getpass('Existing approval key, or blank to generate (retain securely): ')
 if not key:key=secrets.token_hex(32);print('Save this approval key in your password manager:',key)
 if not re.fullmatch(r'[a-f0-9]{64}',key):sys.exit('Invalid approval key')
 c['approvalKey']=key
 if not all(c.values()):sys.exit('Missing credential')
 name='creator-'+owner[:32]+'-'+platform
 result=subprocess.run(['gcloud','secrets','describe',name,'--project',project],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
 if result.returncode:subprocess.run(['gcloud','secrets','create',name,'--replication-policy=automatic','--project',project],check=True)
 subprocess.run(['gcloud','secrets','versions','add',name,'--data-file=-','--project',project],input=json.dumps(c).encode(),check=True)
 print('Secret version written:',name,'; runtime IAM and live account verification still required.')
PYENROLL
 cat > docs/CREATOR_MASTER.md <<'DOC'
# Master continuation
Base: P4 source verified. Adds durable Instagram publication scheduling with signed schedule creation/cancellation, bounded operational worker, overdue hold and no ambiguous publish replay. YouTube existing-video native scheduling remains available. No analytics persistence or polling. The scheduler costs one Cloud Scheduler job plus worker invocations; deploy only after owner approval and billing/IAM review. Schedule runner source is not runtime acceptance. Credential enrollment helper accepts existing owner-authorized credentials via terminal, sends them to Secret Manager using gcloud stdin, never stores local credential files. OAuth app registration, token issuance/renewal and least-privilege runtime IAM remain necessary. No public test post without exact owner approval. No unrelated deployment from stale main. Remaining coverage includes bulk report downloads, dynamic API discovery, additional management operations and full carousel recovery.
DOC
 cp "$SELF" tools/campaigns/hc-creator-master-v3.0.0.sh
 PHASE=tests
 node --check functions/index.js
 node --check functions/creator_native_live.js
 node --test functions/creator_native_live.test.js functions/creator_mutations.test.js functions/creator_publication.test.js functions/creator_publication_recovery.test.js functions/creator_schedule.test.js
 python3 -m py_compile tools/campaigns/creator_enroll.py
 rm -rf tools/campaigns/__pycache__
 PHASE=commit
 for key in user.name user.email; do if ! git config --get "$key" >/dev/null; then git config --local "$key" "$(git -C "$ROOT" config --get "$key")"; fi; done
 git add -- functions/creator_schedule.js functions/creator_schedule.test.js functions/creator_native_live.js functions/index.js tools/campaigns/creator_approve.py tools/campaigns/creator_enroll.py tools/campaigns/hc-creator-master-v3.0.0.sh docs/CREATOR_MASTER.md
 git diff --cached --check
 git commit -m 'HC-CREATOR-001 master durable scheduling and enrollment'
fi
PHASE=push
COMMIT=$(git rev-parse HEAD)
[[ -z $(git status --porcelain) ]]
REMOTE=$(timeout 45 git ls-remote origin "refs/heads/$BRANCH" | cut -f1)
if [[ -z "$REMOTE" ]]; then timeout 120 git push origin "HEAD:refs/heads/$BRANCH"; else [[ "$REMOTE" == "$COMMIT" ]]; fi
[[ $(timeout 45 git ls-remote origin "refs/heads/$BRANCH" | cut -f1) == "$COMMIT" ]]
receipt 0 SOURCE_BRANCH_VERIFIED "$COMMIT" verified
PHASE=credential_preflight
# Never prompt for secret material through a tee/logged session. Enrollment is an explicit owner action.
if ! command -v gcloud >/dev/null || ! command -v firebase >/dev/null; then
 printf '%s\n' 'Source checkpoint complete. Deployment requires an authenticated gcloud and Firebase CLI in the authorized owner environment. No deployment attempted.'
 receipt 0 SOURCE_VERIFIED_CLOUD_TOOLS_REQUIRED "$COMMIT" verified
 exit 0
fi
printf '%s\n' 'Cloud tooling detected. Run the enrollment helper directly in an unlogged terminal if credentials are not already provisioned:'
printf 'python3 %q\n' "$WORK/tools/campaigns/creator_enroll.py"
# Deployment of a branch based on undeployed main changes cannot be treated as a scoped update.
receipt 0 SOURCE_VERIFIED_DEPLOYMENT_REVIEW_REQUIRED "$COMMIT" verified
