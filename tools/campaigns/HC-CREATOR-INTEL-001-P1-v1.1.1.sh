#!/usr/bin/env bash
set -euo pipefail
umask 077
SELF=$(realpath "$0")
C=HC-CREATOR-INTEL-001; V=1.1.1
B="$HOME/.local/state/home-center/campaigns/$C"; R="$B/p1-v1.1.1-source"; BASE=5dce38d08f304f38fac5a0c09e9461df077c1104
BR=campaign/hc-creator-intel-001-p1-v1.1
mkdir -p "$B"
case "${1:-run}" in status) cat "$B/p1.latest" 2>/dev/null || echo NOT_RUN; exit;; run|resume) ;; *) exit 2;; esac
exec > >(tee -a "$B/p1-$V.log") 2>&1
stage=preflight
trap 'rc=$?; printf "CAMPAIGN=%s VERSION=%s STAGE=%s EXIT=%s\n" "$C" "$V" "$stage" "$rc" | tee "$B/p1.latest"; exit "$rc"' EXIT
mkdir "$B/p1.lock" || { echo LOCK_HELD; exit 1; }
trap 'rmdir "$B/p1.lock"' RETURN
trap 'rc=$?; rmdir "$B/p1.lock"; printf "CAMPAIGN=%s VERSION=%s STAGE=%s EXIT=%s\n" "$C" "$V" "$stage" "$rc" | tee "$B/p1.latest"; exit "$rc"' EXIT
for x in git node sha256sum; do command -v "$x" >/dev/null || { echo "MISSING=$x"; exit 1; }; done
node -e 'if(+process.versions.node.split(".")[0]<20)process.exit(1)'
sha256sum "$0"
URL=https://github.com/Valar05/home-center
export GIT_LFS_SKIP_SMUDGE=1
if [ ! -e "$R" ]; then
  # A no-checkout clone has an empty index and looks dirty. Materialize main first.
  git clone --branch main --single-branch "$URL" "$R"
fi
[ -d "$R/.git" ] || { echo ISOLATED_PATH_NOT_REPOSITORY; exit 1; }
cd "$R"
case "$(git remote get-url origin)" in https://github.com/Valar05/home-center|https://github.com/Valar05/home-center.git) ;; *) echo WRONG_ORIGIN; exit 1;; esac
if [ -n "$(git status --porcelain)" ]; then
  echo DIRTY_ISOLATED_TREE_PRESERVED
  git status --short | head -40 || true
  exit 1
fi
git fetch --no-tags origin main
if git ls-remote --exit-code origin refs/heads/campaign/hc-creator-intel-001-p1 > "$B/prior-p1-ref"; then echo PRIOR_P1_EXISTS_RECONCILE; cat "$B/prior-p1-ref"; exit 1; else rc=$?; [ "$rc" = 2 ] || exit "$rc"; fi
if git show-ref --verify --quiet "refs/heads/$BR"; then
  git switch "$BR"
else
  if git ls-remote --exit-code origin "refs/heads/$BR" > "$B/current-p1-ref"; then
    echo REMOTE_P1_ALREADY_EXISTS_RECONCILE; cat "$B/current-p1-ref"; exit 1
  else rc=$?; [ "$rc" = 2 ] || exit "$rc"; fi
  [ "$(git rev-parse FETCH_HEAD)" = "$BASE" ] || { echo BASE_MOVED; exit 1; }
  git switch -c "$BR" "$BASE"
fi
[ -z "$(git status --porcelain)" ] || { echo DIRTY_AFTER_CHECKOUT; exit 1; }
printf 'RESOLVED_REPO=%s\nEXECUTION_DIR=%s\nBRANCH=%s\nHEAD=%s\n' "$R" "$PWD" "$BR" "$(git rev-parse HEAD)"
if [ "$(git rev-parse HEAD)" != "$BASE" ]; then [ "$(git rev-parse HEAD^)" = "$BASE" ] && [ "$(git log -1 --format=%s)" = "HC-CREATOR-INTEL-001 P1 signed reach reporting lifecycle" ] || { echo UNEXPECTED_CAMPAIGN_COMMIT; exit 1; }; echo EXISTING_CAMPAIGN_COMMIT; git log -1 --oneline; node --test functions/creator_reporting.test.js functions/creator_native_live.test.js functions/creator_mutations.test.js functions/creator_publication.test.js functions/creator_publication_recovery.test.js functions/creator_schedule.test.js; git push origin "HEAD:refs/heads/$BR"; [ "$(git ls-remote origin "refs/heads/$BR" | cut -f1)" = "$(git rev-parse HEAD)" ]; stage=source_verified_not_deployed; exit 0; fi
[ "$(git hash-object functions/creator_native_live.js)" = 61cd36850d69f983748686c24e242f393a02dfb1 ]
[ "$(git hash-object functions/creator_mutations.js)" = 9478a6f1097c9071dd081f3c6d5c1fadaaaef320 ]
stage=implementation
cat > functions/creator_reporting.js <<'JS'
'use strict';
const root='https://youtubereporting.googleapis.com/v1';
const types=new Set(['channel_reach_basic_a1','channel_reach_combined_a1']);
const fail=(code,status=400)=>Object.assign(new Error(code),{code,status});
const operation='creator.youtube.reporting.download';
const entries=()=>({[operation]:{summary:'Fresh authenticated reach report download and validation',write:false,requiresRequestId:false,requiredScopes:['https://www.googleapis.com/auth/yt-analytics.readonly'],input:{jobId:'provider job ID',reportId:'provider report ID',offset:'optional row offset',limit:'optional row limit'}}});
function id(v){if(typeof v!=='string'||!/^[A-Za-z0-9_-]{1,200}$/.test(v))throw fail('REPORT_ID_INVALID');return v;}
async function read(url,token,fetcher,max){let r;try{r=await fetcher(url,{headers:{Authorization:`Bearer ${token}`},redirect:'error',signal:AbortSignal.timeout(30000)});}catch{throw fail('REPORT_TRANSPORT',502);}if(!r.ok)throw fail('REPORT_HTTP_'+r.status,r.status===429?429:r.status===403||r.status===401?403:502);let n=0,a=[];for await(const c of r.body){n+=c.length;if(n>max)throw fail('REPORT_SIZE_LIMIT',413);a.push(Buffer.from(c));}return Buffer.concat(a).toString('utf8');}
function csv(s){let rows=[],row=[],v='',quoted=false,closed=false;s=s.replace(/^\uFEFF/,'');for(let i=0;i<s.length;i++){const c=s[i];if(quoted){if(c==='"'){if(s[i+1]==='"'){v+='"';i++;}else{quoted=false;closed=true;}}else v+=c;continue;}if(c==='"'&&!v&&!closed){quoted=true;continue;}if(c===','||c==='\n'||c==='\r'){row.push(v);v='';closed=false;if(c!==','){if(c==='\r'&&s[i+1]==='\n')i++;rows.push(row);row=[];}continue;}if(closed||c==='"')throw fail('REPORT_CSV_INVALID');v+=c;}if(quoted)throw fail('REPORT_CSV_INVALID');if(v||row.length||closed){row.push(v);rows.push(row);}return rows;}
function parse(s,type,account){if(!types.has(type))throw fail('REPORT_SCHEMA_UNSUPPORTED');const [header,...data]=csv(s);const dims=['date','channel_id','video_id',...(type.endsWith('combined_a1')?['traffic_source_type','traffic_source_detail','operating_system','device_type']:[])];const imp='video_thumbnail_impressions',ctr='video_thumbnail_impressions_ctr';if(!header||new Set(header).size!==header.length||![...dims,imp,ctr].every(k=>header.includes(k)))throw fail('REPORT_SCHEMA_INVALID');let impressions=0,known=0,covered=0,weighted=0,missing=0;const seen=new Set();const rows=data.map(a=>{if(a.length!==header.length)throw fail('REPORT_ROW_WIDTH');const r=Object.fromEntries(header.map((k,i)=>[k,a[i]]));if(r.channel_id!==account&&r.channel_id!=='')throw fail('REPORT_ACCOUNT_MISMATCH',403);const key=JSON.stringify(dims.map(k=>r[k]));if(seen.has(key))throw fail('REPORT_DUPLICATE_GRAIN');seen.add(key);const i=r[imp]===''?null:Number(r[imp]),c=r[ctr]===''?null:Number(r[ctr]);if(i!==null&&(!/^\d+$/.test(r[imp])||!Number.isSafeInteger(i))||c!==null&&(!Number.isFinite(c)||c<0||c>100))throw fail('REPORT_METRIC_INVALID');if(i!==null){impressions+=i;known++;if(!Number.isSafeInteger(impressions))throw fail('REPORT_METRIC_OVERFLOW');}if(i!==null&&c!==null){covered+=i;weighted+=i*c;}else missing++;return {...r,[imp]:i,[ctr]:c};});return {header,rows,aggregate:{observations:rows.length,missingMetricRows:missing,observedImpressions:known?impressions:null,ctrCoveredImpressions:covered,weightedCtrProviderUnits:covered?weighted/covered:null,complete:rows.length>0&&missing===0}};}
async function run({google,user,args={},session,loadConfig,fetcher=fetch}){const {createHash}=require('node:crypto');const email=String(user?.email||'').trim().toLowerCase();if(!email.includes('@'))throw fail('CREATOR_IDENTITY_REQUIRED',403);const owner=createHash('sha256').update(email).digest('hex');const {c,token}=await session({google,owner,platform:'youtube',loadConfig,fetcher});const j=id(args.jobId),r=id(args.reportId);const get=async path=>JSON.parse(await read(root+path,token,fetcher,2097152));const job=await get('/jobs/'+j);if(job.id!==j||!types.has(job.reportTypeId))throw fail('REPORT_JOB_UNSUPPORTED');const report=await get('/jobs/'+j+'/reports/'+r);if(report.id!==r||report.jobId!==j)throw fail('REPORT_METADATA_MISMATCH');const url=new URL(report.downloadUrl);if(url.protocol!=='https:'||url.hostname!=='youtubereporting.googleapis.com'||url.port||url.username||url.password)throw fail('REPORT_DOWNLOAD_HOST_UNSUPPORTED');const parsed=parse(await read(url.href,token,fetcher,16*1024*1024),job.reportTypeId,c.accountId);const offset=args.offset??0,limit=args.limit??100;if(!Number.isSafeInteger(offset)||offset<0||!Number.isSafeInteger(limit)||limit<1||limit>500)throw fail('REPORT_PAGE_INVALID');return {accountId:c.accountId,reportTypeId:job.reportTypeId,jobId:j,reportId:r,startTime:report.startTime,endTime:report.endTime,createTime:report.createTime,retrievedAt:new Date().toISOString(),providerCalled:true,analyticsPersisted:false,availability:parsed.rows.length?'available':'header_only',aggregate:parsed.aggregate,header:parsed.header,rows:parsed.rows.slice(offset,offset+limit),nextOffset:offset+limit<parsed.rows.length?offset+limit:null};}
const jobOp='creator.youtube.reporting.ensureJob';
const originalEntries=entries;
const crypto=require('node:crypto');
const sha=x=>crypto.createHash('sha256').update(x).digest('hex');
const canonical=require('./creator_mutations').canonical;
function authorizeJob(owner,args,c,now=Date.now()){
 const {requestId,payload,approval}=args;
 if(!/^[A-Za-z0-9_-]{16,100}$/.test(requestId||'')||!payload||Object.keys(payload).length!==1||!types.has(payload.reportTypeId)||!approval||!Number.isSafeInteger(approval.expiresAt)||approval.expiresAt<=now||approval.expiresAt>now+900000||!/^[a-f0-9]{64}$/.test(approval.signature||'')||!/^[a-f0-9]{64}$/.test(c.approvalKey||''))throw fail('OWNER_APPROVAL_REQUIRED',403);
 const body=canonical({owner,operation:jobOp,requestId,payload,expiresAt:approval.expiresAt});
 const expected=crypto.createHmac('sha256',Buffer.from(c.approvalKey,'hex')).update(body).digest();
 if(!crypto.timingSafeEqual(expected,Buffer.from(approval.signature,'hex')))throw fail('OWNER_APPROVAL_MISMATCH',403);
 return payload.reportTypeId;
}
async function listJobs(token,fetcher){let pageToken='',jobs=[],seen=new Set();for(let n=0;n<20;n++){const q=new URLSearchParams({pageSize:'100'});if(pageToken)q.set('pageToken',pageToken);const page=JSON.parse(await read(root+'/jobs?'+q,token,fetcher,2097152));if(page.jobs!==undefined&&!Array.isArray(page.jobs))throw fail('REPORT_JOB_LIST_INVALID',502);jobs.push(...(page.jobs||[]));pageToken=page.nextPageToken;if(!pageToken)return jobs;if(typeof pageToken!=='string'||seen.has(pageToken))throw fail('REPORT_JOB_PAGINATION_INVALID',502);seen.add(pageToken);}throw fail('REPORT_JOB_PAGE_LIMIT',413);}
async function ensureJob({admin,google,user,args={},session,loadConfig,fetcher=fetch}){
 const email=String(user?.email||'').trim().toLowerCase();if(!email.includes('@'))throw fail('CREATOR_IDENTITY_REQUIRED',403);
 const owner=sha(email),c=await loadConfig(owner,'youtube'),type=authorizeJob(owner,args,c);
 const verified=await session({google,owner,platform:'youtube',loadConfig:async()=>c,fetcher});const token=verified.token;
 const existing=async()=> (await listJobs(token,fetcher)).filter(j=>j.reportTypeId===type&&(!j.expireTime||Date.parse(j.expireTime)>Date.now()));
 const result=(jobs,status)=>({accountId:c.accountId,reportTypeId:type,status,jobs:jobs.map(j=>({id:id(j.id),name:j.name,createTime:j.createTime,expireTime:j.expireTime})),retrievedAt:new Date().toISOString(),providerCalled:true,analyticsPersisted:false,reportDataVerified:false});
 let jobs=await existing();if(jobs.length)return result(jobs,'existing_job_reused');
 if(!admin)throw fail('REPORT_JOB_RECEIPT_STORE_REQUIRED',503);
 // One durable mutation claim per owner/account/type, not an analytics warehouse.
 const ref=admin.firestore().collection('creatorMutationReceipts').doc(sha('report-job:'+owner+':'+c.accountId+':'+type));
 const claimed=await admin.firestore().runTransaction(async tx=>{const old=await tx.get(ref);if(old.exists)return false;tx.create(ref,{owner,operation:jobOp,requestId:args.requestId,reportTypeId:type,status:'needs_reconciliation',createdAt:new Date().toISOString()});return true;});
 if(!claimed){jobs=await existing();return result(jobs,jobs.length?'existing_job_reused':'needs_reconciliation_no_replay');}
 try{
 jobs=await existing();if(jobs.length){await ref.update({status:'reused',providerId:id(jobs[0].id)});return result(jobs,'existing_job_reused');}
 const r=await fetcher(root+'/jobs',{method:'POST',headers:{Authorization:`Bearer ${token}`,'Content-Type':'application/json'},body:JSON.stringify({reportTypeId:type,name:'Home Center '+type}),redirect:'error',signal:AbortSignal.timeout(20000)});
 if(!r.ok)throw fail('REPORT_JOB_HTTP_'+r.status,502);
 // Bound response even for creation.
 let size=0,buf=[];for await(const chunk of r.body){size+=chunk.length;if(size>2097152)throw fail('REPORT_JOB_RESPONSE_LIMIT',502);buf.push(Buffer.from(chunk));}
 const job=JSON.parse(Buffer.concat(buf).toString('utf8'));if(job.reportTypeId!==type)throw fail('REPORT_JOB_TYPE_MISMATCH',502);id(job.id);
 jobs=await existing();const match=jobs.find(j=>j.id===job.id);if(!match)throw fail('REPORT_JOB_READBACK_PENDING',502);
 await ref.update({status:'verified',providerId:job.id,checkedAt:new Date().toISOString()});return result(jobs,'created_verified_report_data_pending');
 }catch(e){await ref.update({status:'needs_reconciliation',errorCode:String(e.code||'REPORT_JOB_TRANSPORT_AMBIGUOUS').slice(0,100)}).catch(()=>{});throw fail('REPORT_JOB_RECONCILIATION_REQUIRED',502);}
}
module.exports={entries:()=>({...originalEntries(),[jobOp]:{summary:'Ensure one native reach reporting job using signed owner approval',write:true,requiresRequestId:true,requiredScopes:['https://www.googleapis.com/auth/yt-analytics.readonly'],input:{requestId:'stable ID',payload:'{reportTypeId}',approval:'owner HMAC'}}}),run:input=>input.operation===jobOp?ensureJob(input):run(input),parse,csv,authorizeJob,listJobs};
JS
cat >> functions/creator_native_live.js <<'JS'

const reporting=require('./creator_reporting');
const priorReportingEntries=module.exports.entries,priorReportingRun=module.exports.run;
module.exports.entries=()=>({...priorReportingEntries(),...reporting.entries()});
module.exports.run=async input=>{if(Object.hasOwn(reporting.entries(),input.operation))return reporting.run({...input,session,loadConfig:input.loadConfig||load});const r=await priorReportingRun(input);return input.operation==='creator.capabilities'?{...r,operations:module.exports.entries(),reportDownloadImplemented:true,reportDownloadScope:'channel reach only',reportJobCreationImplemented:true,reportDownloadLiveVerified:false}:r;};
JS
cat > functions/creator_reporting.test.js <<'JS'
'use strict';
const t=require('node:test'),a=require('node:assert/strict'),m=require('./creator_reporting');
const h='date,channel_id,video_id,video_thumbnail_impressions,video_thumbnail_impressions_ctr\n';
const type='channel_reach_basic_a1';
t('job approval is bound to exact payload',()=>{const crypto=require('node:crypto'),canonical=require('./creator_mutations').canonical,owner='owner',c={approvalKey:'a'.repeat(64)},args={requestId:'request_1234567890',payload:{reportTypeId:type},approval:{expiresAt:Date.now()+60000}};args.approval.signature=crypto.createHmac('sha256',Buffer.from(c.approvalKey,'hex')).update(canonical({owner,operation:'creator.youtube.reporting.ensureJob',requestId:args.requestId,payload:args.payload,expiresAt:args.approval.expiresAt})).digest('hex');a.equal(m.authorizeJob(owner,args,c),type);args.payload.reportTypeId='channel_reach_combined_a1';a.throws(()=>m.authorizeJob(owner,args,c),/APPROVAL_MISMATCH/);});
t('job pagination is exhaustive',async()=>{let calls=0;const jobs=await m.listJobs('fake',async()=>new Response(JSON.stringify(++calls===1?{jobs:[{id:'a'}],nextPageToken:'next'}:{jobs:[{id:'b'}]})));a.equal(calls,2);a.equal(jobs.length,2);});
t('weighted CTR and missing data',()=>{const p=m.parse(h+'20261201,c,a,100,10\n20261201,c,b,900,2\n20261201,c,d,50,\n',type,'c');a.equal(p.aggregate.weightedCtrProviderUnits,2.8);a.equal(p.aggregate.ctrCoveredImpressions,1000);a.equal(p.aggregate.complete,false);});
t('header only is not zero',()=>a.equal(m.parse(h,type,'c').aggregate.observedImpressions,null));
t('reject account and duplicate grain',()=>{a.throws(()=>m.parse(h+'20261201,x,a,1,2',type,'c'),/MISMATCH/);a.throws(()=>m.parse(h+'20261201,c,a,1,2\n20261201,c,a,1,2',type,'c'),/DUPLICATE/);});
t('all missing impressions are not zero',()=>a.equal(m.parse(h+'20261201,c,a,,',type,'c').aggregate.observedImpressions,null));
t('quoted CSV',()=>a.deepEqual(m.csv('a,b\r\n"x,y","a""b"\r\n'),[['a','b'],['x,y','a"b']]));
t('download uses provider metadata and no caller URL',async()=>{const fake=async u=>new Response(u.endsWith('/jobs/j')?JSON.stringify({id:'j',reportTypeId:type}):u.endsWith('/reports/r')?JSON.stringify({id:'r',jobId:'j',downloadUrl:'https://youtubereporting.googleapis.com/download/test'}):h+'20261201,c,a,100,2');const r=await m.run({user:{email:'a@b'},args:{jobId:'j',reportId:'r'},session:async()=>({c:{accountId:'c'},token:'fake'}),fetcher:fake});a.equal(r.aggregate.observedImpressions,100);a.equal(r.analyticsPersisted,false);});
JS
cat > docs/CREATOR_INTEL_P1.md <<'DOC'
# HC-CREATOR-INTEL-001 P1 reporting foundation v1.1.1
Adds creator.youtube.reporting.download for one existing reach report, using verified channel session and provider job/report metadata. Inputs jobId, reportId, optional offset/limit. No caller-supplied download URL. Only the Reporting API HTTPS host is allowed, redirects fail closed. Raw rows preserve provider CTR units, weighted CTR uses observed covered impressions. Missing metrics and empty reports are distinct from zero. No analytics storage or polling. Signed creator.youtube.reporting.ensureJob reuses existing jobs, enumerates bounded pages, and uses one durable mutation claim per owner/account/type. Ambiguous creation is not replayed. No provider creation occurs during tests. The existing reporting list endpoint accepts provider pagination/date filters. Multi-report date aggregation remains a later slice. Source tests are not deployment or provider-data verification. Official schemas: https://developers.google.com/youtube/reporting/v1/reports/channel_reports .
DOC
stage=tests
node --check functions/creator_native_live.js
node --test functions/creator_reporting.test.js functions/creator_native_live.test.js functions/creator_mutations.test.js functions/creator_publication.test.js functions/creator_publication_recovery.test.js functions/creator_schedule.test.js
stage=commit
mkdir -p tools/campaigns
[ "$SELF" = "$R/tools/campaigns/HC-CREATOR-INTEL-001-P1-v1.1.1.sh" ] || cp "$SELF" tools/campaigns/HC-CREATOR-INTEL-001-P1-v1.1.1.sh
 git add tools/campaigns/HC-CREATOR-INTEL-001-P1-v1.1.1.sh functions/creator_reporting.js functions/creator_reporting.test.js functions/creator_native_live.js docs/CREATOR_INTEL_P1.md
 git diff --cached --check
 git commit -m 'HC-CREATOR-INTEL-001 P1 signed reach reporting lifecycle'
stage=push
 git push origin "HEAD:refs/heads/$BR"
remote=$(git ls-remote origin "refs/heads/$BR" | cut -f1)
[ "$remote" = "$(git rev-parse HEAD)" ]
printf 'REMOTE_COMMIT=%s\nREMOTE_BRANCH=%s\n' "$remote" "$BR"
stage=source_verified_not_deployed
