#!/usr/bin/env bash
set -euo pipefail
umask 077
C=HC-CREATOR-INTEL-001; V=1.0.0
B="$HOME/.local/state/home-center/campaigns/$C"; R="$B/p1-source"; BASE=5dce38d08f304f38fac5a0c09e9461df077c1104
BR=campaign/hc-creator-intel-001-p1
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
if [ ! -d "$R/.git" ]; then GIT_LFS_SKIP_SMUDGE=1 git clone --no-checkout https://github.com/Valar05/home-center "$R"; fi
cd "$R"
case "$(git remote get-url origin)" in https://github.com/Valar05/home-center|https://github.com/Valar05/home-center.git) ;; *) exit 1;; esac
[ -z "$(git status --porcelain)" ] || { echo DIRTY_ISOLATED_TREE; exit 1; }
git fetch origin main
if git show-ref --verify --quiet "refs/heads/$BR"; then git switch "$BR"; else [ "$(git rev-parse FETCH_HEAD)" = "$BASE" ] || { echo BASE_MOVED; exit 1; }; GIT_LFS_SKIP_SMUDGE=1 git switch -c "$BR" "$BASE"; fi
printf 'RESOLVED_REPO=%s\nHEAD=%s\n' "$R" "$(git rev-parse HEAD)"
if [ "$(git rev-parse HEAD)" != "$BASE" ]; then echo EXISTING_CAMPAIGN_COMMIT; git log -1 --oneline; git ls-remote origin "refs/heads/$BR"; stage=existing_commit_review; exit 0; fi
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
function parse(s,type,account){if(!types.has(type))throw fail('REPORT_SCHEMA_UNSUPPORTED');const [header,...data]=csv(s);const dims=['date','channel_id','video_id',...(type.endsWith('combined_a1')?['traffic_source_type','traffic_source_detail','operating_system','device_type']:[])];const imp='video_thumbnail_impressions',ctr='video_thumbnail_impressions_ctr';if(!header||new Set(header).size!==header.length||![...dims,imp,ctr].every(k=>header.includes(k)))throw fail('REPORT_SCHEMA_INVALID');let impressions=0,covered=0,weighted=0,missing=0;const seen=new Set();const rows=data.map(a=>{if(a.length!==header.length)throw fail('REPORT_ROW_WIDTH');const r=Object.fromEntries(header.map((k,i)=>[k,a[i]]));if(r.channel_id!==account)throw fail('REPORT_ACCOUNT_MISMATCH',403);const key=JSON.stringify(dims.map(k=>r[k]));if(seen.has(key))throw fail('REPORT_DUPLICATE_GRAIN');seen.add(key);const i=r[imp]===''?null:Number(r[imp]),c=r[ctr]===''?null:Number(r[ctr]);if(i!==null&&(!/^\d+$/.test(r[imp])||!Number.isSafeInteger(i))||c!==null&&(!Number.isFinite(c)||c<0||c>100))throw fail('REPORT_METRIC_INVALID');if(i!==null)impressions+=i;if(i!==null&&c!==null){covered+=i;weighted+=i*c;}else missing++;return {...r,[imp]:i,[ctr]:c};});return {header,rows,aggregate:{observations:rows.length,missingMetricRows:missing,observedImpressions:rows.length?impressions:null,ctrCoveredImpressions:covered,weightedCtrProviderUnits:covered?weighted/covered:null,complete:rows.length>0&&missing===0}};}
async function run({google,user,args={},session,loadConfig,fetcher=fetch}){const {createHash}=require('node:crypto');const email=String(user?.email||'').trim().toLowerCase();if(!email.includes('@'))throw fail('CREATOR_IDENTITY_REQUIRED',403);const owner=createHash('sha256').update(email).digest('hex');const {c,token}=await session({google,owner,platform:'youtube',loadConfig,fetcher});const j=id(args.jobId),r=id(args.reportId);const get=async path=>JSON.parse(await read(root+path,token,fetcher,2097152));const job=await get('/jobs/'+j);if(job.id!==j||!types.has(job.reportTypeId))throw fail('REPORT_JOB_UNSUPPORTED');const report=await get('/jobs/'+j+'/reports/'+r);if(report.id!==r||report.jobId!==j)throw fail('REPORT_METADATA_MISMATCH');const url=new URL(report.downloadUrl);if(url.protocol!=='https:'||url.hostname!=='youtubereporting.googleapis.com'||url.port||url.username||url.password)throw fail('REPORT_DOWNLOAD_HOST_UNSUPPORTED');const parsed=parse(await read(url.href,token,fetcher,16*1024*1024),job.reportTypeId,c.accountId);const offset=args.offset??0,limit=args.limit??100;if(!Number.isSafeInteger(offset)||offset<0||!Number.isSafeInteger(limit)||limit<1||limit>500)throw fail('REPORT_PAGE_INVALID');return {accountId:c.accountId,reportTypeId:job.reportTypeId,jobId:j,reportId:r,startTime:report.startTime,endTime:report.endTime,createTime:report.createTime,retrievedAt:new Date().toISOString(),providerCalled:true,analyticsPersisted:false,availability:parsed.rows.length?'available':'header_only',aggregate:parsed.aggregate,header:parsed.header,rows:parsed.rows.slice(offset,offset+limit),nextOffset:offset+limit<parsed.rows.length?offset+limit:null};}
module.exports={entries,run,parse,csv};
JS
cat >> functions/creator_native_live.js <<'JS'

const reporting=require('./creator_reporting');
const priorReportingEntries=module.exports.entries,priorReportingRun=module.exports.run;
module.exports.entries=()=>({...priorReportingEntries(),...reporting.entries()});
module.exports.run=async input=>{if(Object.hasOwn(reporting.entries(),input.operation))return reporting.run({...input,session,loadConfig:input.loadConfig||load});const r=await priorReportingRun(input);return input.operation==='creator.capabilities'?{...r,operations:module.exports.entries(),reportDownloadImplemented:true,reportDownloadScope:'channel reach only',reportJobCreationImplemented:false,reportDownloadLiveVerified:false}:r;};
JS
cat > functions/creator_reporting.test.js <<'JS'
'use strict';
const t=require('node:test'),a=require('node:assert/strict'),m=require('./creator_reporting');
const h='date,channel_id,video_id,video_thumbnail_impressions,video_thumbnail_impressions_ctr\n';
const type='channel_reach_basic_a1';
t('weighted CTR and missing data',()=>{const p=m.parse(h+'20261201,c,a,100,10\n20261201,c,b,900,2\n20261201,c,d,50,\n',type,'c');a.equal(p.aggregate.weightedCtrProviderUnits,2.8);a.equal(p.aggregate.ctrCoveredImpressions,1000);a.equal(p.aggregate.complete,false);});
t('header only is not zero',()=>a.equal(m.parse(h,type,'c').aggregate.observedImpressions,null));
t('reject account and duplicate grain',()=>{a.throws(()=>m.parse(h+'20261201,x,a,1,2',type,'c'),/MISMATCH/);a.throws(()=>m.parse(h+'20261201,c,a,1,2\n20261201,c,a,1,2',type,'c'),/DUPLICATE/);});
t('quoted CSV',()=>a.deepEqual(m.csv('a,b\r\n"x,y","a""b"\r\n'),[['a','b'],['x,y','a"b']]));
t('download uses provider metadata and no caller URL',async()=>{const fake=async u=>new Response(u.endsWith('/jobs/j')?JSON.stringify({id:'j',reportTypeId:type}):u.endsWith('/reports/r')?JSON.stringify({id:'r',jobId:'j',downloadUrl:'https://youtubereporting.googleapis.com/download/test'}):h+'20261201,c,a,100,2');const r=await m.run({user:{email:'a@b'},args:{jobId:'j',reportId:'r'},session:async()=>({c:{accountId:'c'},token:'fake'}),fetcher:fake});a.equal(r.aggregate.observedImpressions,100);a.equal(r.analyticsPersisted,false);});
JS
cat > docs/CREATOR_INTEL_P1.md <<'DOC'
# HC-CREATOR-INTEL-001 P1 download foundation v1.0.0
Adds creator.youtube.reporting.download for one existing reach report, using verified channel session and provider job/report metadata. Inputs jobId, reportId, optional offset/limit. No caller-supplied download URL. Only the Reporting API HTTPS host is allowed, redirects fail closed. Raw rows preserve provider CTR units, weighted CTR uses observed covered impressions. Missing metrics and empty reports are distinct from zero. No analytics storage or polling. Existing job creation remains unimplemented; owner-approved HMAC job creation and reconciliation require a subsequent slice. Source tests are not deployment or provider-data verification. Official schemas: https://developers.google.com/youtube/reporting/v1/reports/channel_reports .
DOC
stage=tests
node --check functions/creator_native_live.js
node --test functions/creator_reporting.test.js functions/creator_native_live.test.js functions/creator_mutations.test.js functions/creator_publication.test.js functions/creator_publication_recovery.test.js functions/creator_schedule.test.js
stage=commit
 git add functions/creator_reporting.js functions/creator_reporting.test.js functions/creator_native_live.js docs/CREATOR_INTEL_P1.md
 git diff --cached --check
 git commit -m 'HC-CREATOR-INTEL-001 P1 reach download foundation'
stage=push
 git push origin "HEAD:refs/heads/$BR"
remote=$(git ls-remote origin "refs/heads/$BR" | cut -f1)
[ "$remote" = "$(git rev-parse HEAD)" ]
printf 'REMOTE_COMMIT=%s\nREMOTE_BRANCH=%s\n' "$remote" "$BR"
stage=source_verified_not_deployed
