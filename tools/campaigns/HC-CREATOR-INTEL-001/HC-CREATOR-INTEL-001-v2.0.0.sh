#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
CAMPAIGN=HC-CREATOR-INTEL-001
VERSION=2.0.0
BASE=5dce38d08f304f38fac5a0c09e9461df077c1104
LIVE_BASE=49126dc54672b64b860a440f5cbed24f2a86ee7e
REMOTE=https://github.com/Valar05/home-center.git
PROJECT=home-center-dclar
REGION=us-central1
ROOT=${HC_INTEL_STATE_ROOT:-$HOME/.local/state/home-center/campaigns/$CAMPAIGN}
SELF=$(realpath -- "$0")
HASH=$(sha256sum "$SELF" | cut -d' ' -f1)
MODE=${1:-run}
if [[ $MODE == status ]]; then
  if [[ -f $ROOT/latest ]]; then read -r run < "$ROOT/latest"; [[ -f $run/stages.tsv ]] && tail -n 25 "$run/stages.tsv"; [[ -f $run/result.txt ]] && cat "$run/result.txt"; else echo 'No recorded campaign invocation.'; fi
  exit 0
fi
if [[ $MODE != selftest && ${HC_EXPECTED_SHA256:-} != "$HASH" ]]; then echo 'BLOCKED: exact SHA256 guard required'; exit 20; fi
if [[ $MODE != run && $MODE != selftest ]]; then echo 'Usage: run | status | selftest'; exit 2; fi
for cmd in git node python3 sha256sum realpath flock timeout curl; do command -v "$cmd" >/dev/null || { echo "BLOCKED: missing required executable $cmd"; exit 21; }; done
node -e 'if(+process.versions.node.split(".")[0]<22)process.exit(1)' || { echo 'BLOCKED: Node 22+ required; no automatic upgrade'; exit 21; }
mkdir -p "$ROOT/runs"
exec 9>"$ROOT/run.lock"
flock -n 9 || { echo "BLOCKED: another campaign invocation holds $ROOT/run.lock"; exit 22; }
RUN=$(mktemp -d "$ROOT/runs/v${VERSION}-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX")
printf '%s\n' "$RUN" > "$ROOT/latest.tmp"; mv "$ROOT/latest.tmp" "$ROOT/latest"
STAGE=boot
log(){ printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$STAGE" "$*" | tee -a "$RUN/stages.tsv"; }
finish(){ local rc=$?; trap - EXIT; printf 'CAMPAIGN=%s\nVERSION=%s\nSHA256=%s\nRUN=%s\nSTAGE=%s\nEXIT=%s\nRESULT=%s\n' "$CAMPAIGN" "$VERSION" "$HASH" "$RUN" "$STAGE" "$rc" "${RESULT:-BLOCKED}" > "$RUN/result.txt.tmp"; mv "$RUN/result.txt.tmp" "$RUN/result.txt"; cat "$RUN/result.txt"; exit "$rc"; }
trap finish EXIT
trap 'log "FAIL line=$LINENO exit=$?"' ERR
block(){ RESULT=$1; log "$RESULT"; exit 1; }
log "START mode=$MODE script=$SELF sha256=$HASH target=$REMOTE"
PAYLOAD="$RUN/payload"; mkdir -p "$PAYLOAD"
python3 - "$SELF" "$PAYLOAD" <<'PY'
import base64, hashlib, io, json, pathlib, sys, zipfile
s=pathlib.Path(sys.argv[1]).read_bytes(); start=b'\n# === HC_PAYLOAD_START ===\n'; end=b'\n# === HC_PAYLOAD_END ===\n'; chunk=s.split(start)[1].split(end)[0]; raw=base64.b64decode(b''.join(x[2:] for x in chunk.splitlines()),validate=True)
z=zipfile.ZipFile(io.BytesIO(raw)); allowed={'creator_analytics_intelligence.js','creator_analytics_intelligence.test.js','CREATOR_ANALYTICS_INTELLIGENCE.md','apply.py','contract.json','native_verify.py','manifest.json'}
assert set(z.namelist())==allowed and len(z.namelist())==len(allowed)
m=json.loads(z.read('manifest.json')); assert set(m)==allowed-{'manifest.json'}
for n,h in m.items():
 b=z.read(n);assert hashlib.sha256(b).hexdigest()==h; (pathlib.Path(sys.argv[2])/n).write_bytes(b)
(pathlib.Path(sys.argv[2])/'manifest.json').write_bytes(z.read('manifest.json'))
PY
STAGE=component_tests
log 'Running exact candidate fixture tests and syntax checks'
node --check "$PAYLOAD/creator_analytics_intelligence.js"
python3 "$PAYLOAD/native_verify.py" --selftest
node --test "$PAYLOAD/creator_analytics_intelligence.test.js" | tee "$RUN/component-tests.log"
# Verify independent required test census, not just node's process status.
python3 - "$RUN/component-tests.log" <<'PY'
import pathlib,re,sys
s=pathlib.Path(sys.argv[1]).read_text(); ids=re.findall(r'^ok (\d+) - ',s,re.M)
assert ids==list(map(str,range(1,18))) and re.search(r'^# fail 0$',s,re.M) and re.search(r'^# skipped 0$',s,re.M), 'REQUIRED_TEST_CENSUS_MISMATCH'
PY
if [[ $MODE == selftest ]]; then
 STAGE=g1_git_fixture
 # A real disposable fixture: dirty/staged/untracked predecessor plus fresh isolated clone.
 mkdir "$RUN/dirty-fixture"; git -C "$RUN/dirty-fixture" init -q; git -C "$RUN/dirty-fixture" config user.name Fixture; git -C "$RUN/dirty-fixture" config user.email fixture@example.invalid
 printf 'original\n' > "$RUN/dirty-fixture/tracked"; git -C "$RUN/dirty-fixture" add tracked; git -C "$RUN/dirty-fixture" commit -qm baseline
 printf 'staged\n' > "$RUN/dirty-fixture/tracked"; git -C "$RUN/dirty-fixture" add tracked; printf 'unstaged\n' > "$RUN/dirty-fixture/tracked"; printf 'untouched\n' > "$RUN/dirty-fixture/untracked"
 git -C "$RUN/dirty-fixture" status --porcelain=v1 -z > "$RUN/dirty.before"; sha256sum "$RUN/dirty-fixture/tracked" "$RUN/dirty-fixture/untracked" "$RUN/dirty-fixture/.git/index" > "$RUN/dirty.sha"
 GIT_LFS_SKIP_SMUDGE=1 git -c core.autocrlf=false -c core.filemode=false clone -q --no-hardlinks "$RUN/dirty-fixture" "$RUN/clean-fixture"
 [[ -z $(git -C "$RUN/clean-fixture" status --porcelain=v1) ]]; GIT_OPTIONAL_LOCKS=0 git -C "$RUN/dirty-fixture" status --porcelain=v1 -z > "$RUN/dirty.after"; cmp "$RUN/dirty.before" "$RUN/dirty.after"; sha256sum -c "$RUN/dirty.sha"
 RESULT=G1_COMPONENT_AND_ISOLATION_FIXTURES_PASS; log "$RESULT"; exit 0
fi
STAGE=prior_evidence
old="$ROOT/p1-v1.1-source"
if [[ -d $old/.git || -f $old/.git ]]; then
 GIT_OPTIONAL_LOCKS=0 git -C "$old" status --porcelain=v1 -z > "$RUN/prior-v1.1-status.bin" || log 'old status unavailable'
 GIT_OPTIONAL_LOCKS=0 git -C "$old" rev-parse HEAD > "$RUN/prior-v1.1-head.txt" || true
 python3 - "$RUN/prior-v1.1-status.bin" <<'PY'
import pathlib,sys
p=pathlib.Path(sys.argv[1]);print('Historical checkout paths, current state only:',repr(p.read_bytes()[:12000]) if p.exists() else 'unavailable')
PY
else log 'Historical checkout absent; exact prior dirty paths remain unknown'; fi
STAGE=dependencies
# Existing SDK only; no login, key enrollment, installation or privilege escalation.
if ! command -v gcloud >/dev/null; then
 for d in "$HOME/google-cloud-sdk/bin" "$HOME/.local/google-cloud-sdk/bin" "$HOME/.local/share/google-cloud-sdk/bin" "$HOME/.local/opt/google-cloud-sdk/bin"; do [[ -x $d/gcloud ]] && { export PATH="$d:$PATH"; break; }; done
fi
CLOUD_READY=1
if ! command -v gcloud >/dev/null || ! timeout 30 gcloud version > "$RUN/gcloud-version.txt" 2>&1; then CLOUD_READY=0; log 'gcloud absent/unhealthy; Git and G2 can still proceed'; fi
if ((CLOUD_READY)); then
 if ! timeout 30 gcloud auth print-access-token >/dev/null 2> "$RUN/gcloud-auth-error.log"; then CLOUD_READY=0; log 'Existing gcloud authentication unavailable; no login attempted'; fi
fi
if ((CLOUD_READY)); then
 if ! timeout 45 gcloud functions describe homeCenterMcp --gen2 --project="$PROJECT" --region="$REGION" --format='json(state,serviceConfig.serviceAccountEmail,serviceConfig.uri,serviceConfig.environmentVariables.HOME_CENTER_SOURCE_COMMIT,serviceConfig.environmentVariables.HOME_CENTER_PUBLIC_MANIFEST_SHA256,serviceConfig.service,buildConfig.runtime,buildConfig.entryPoint,serviceConfig.timeoutSeconds,serviceConfig.availableMemory,serviceConfig.maxInstanceCount,serviceConfig.minInstanceCount,serviceConfig.ingressSettings)' > "$RUN/cloud-before.json" 2> "$RUN/cloud-before-error.log"; then CLOUD_READY=0; log 'Scoped function describe denied/unavailable'; fi
fi
STAGE=git_isolation
TREE="$RUN/source"
# No destructive cleanup of old checkout. New attempt has a new path. Logs stay outside Git.
GIT_TERMINAL_PROMPT=0 GIT_LFS_SKIP_SMUDGE=1 timeout 600 git -c core.autocrlf=false -c core.filemode=false clone --no-tags --branch main "$REMOTE" "$TREE" || block CLONE_FAILED
cd "$TREE"
[[ $(git remote get-url origin) == "$REMOTE" ]] || block REMOTE_MISMATCH
[[ $(git symbolic-ref --short HEAD) == main ]] || block BRANCH_MISMATCH
HEAD_BEFORE=$(git rev-parse HEAD); log "current_main=$HEAD_BEFORE"
if [[ -n $(git status --porcelain=v1 --untracked-files=all) ]]; then
 git status --porcelain=v1 --untracked-files=all -z > "$RUN/new-checkout-dirty.bin"
 # Recovery is a second fresh clone, never reset/stash/clean existing bytes.
 log 'Fresh checkout dirty; preserving original and trying isolated no-checkout clone with explicit settings'
 TREE="$RUN/source-recovery"; cd "$RUN"
 GIT_TERMINAL_PROMPT=0 GIT_LFS_SKIP_SMUDGE=1 timeout 600 git -c core.autocrlf=false -c core.filemode=false clone --no-tags --no-checkout "$REMOTE" "$TREE" || block RECOVERY_CLONE_FAILED
 cd "$TREE"; git config core.autocrlf false; git config core.filemode false
 GIT_LFS_SKIP_SMUDGE=1 git checkout main || block RECOVERY_CHECKOUT_FAILED
 git status --porcelain=v1 --untracked-files=all -z > "$RUN/recovery-checkout-status.bin"
 [[ ! -s $RUN/recovery-checkout-status.bin ]] || block DIRTY_FRESH_CHECKOUT_PRESERVED
 HEAD_BEFORE=$(git rev-parse HEAD)
fi
[[ $(git remote get-url origin) == "$REMOTE" ]] || block REMOTE_MISMATCH
[[ $(git symbolic-ref --short HEAD) == main ]] || block BRANCH_MISMATCH
git merge-base --is-ancestor "$BASE" HEAD || block PINNED_BASE_NOT_ANCESTOR
# A concurrent unrelated change may be accepted only if functions/contracts are unchanged from pinned base, or the exact candidate is already present.
APPLIED=0
if python3 "$PAYLOAD/apply.py" "$TREE" "$PAYLOAD" --check >/dev/null 2>&1; then APPLIED=1; log 'Exact candidate files already present'; python3 -c 'import subprocess,json,sys; allowed=set(json.load(open(sys.argv[1]))["mutations"]); files={x.decode() for x in subprocess.check_output(["git","diff","--name-only","-z",sys.argv[2],"HEAD","--","functions","contracts","tools/campaigns/creator_approve.py"]).split(b"\0") if x}; assert files<=allowed, files-allowed' "$PAYLOAD/contract.json" "$BASE" || block PROTECTED_SOURCE_DRIFT; else
 git diff --quiet "$BASE" HEAD -- functions contracts tools/campaigns/creator_approve.py || block PROTECTED_SOURCE_DRIFT
fi
# preserve an existing configured author; otherwise make automated provenance explicit, not impersonated.
if ! git var GIT_AUTHOR_IDENT >/dev/null 2>&1; then git config user.name 'Home Center Campaign'; git config user.email 'home-center-campaign@users.noreply.github.com'; fi
STAGE=lineage
DIR="tools/campaigns/$CAMPAIGN"; mkdir -p "$DIR"
CURRENT="$DIR/$CAMPAIGN-v$VERSION.sh"
if [[ -e $CURRENT ]]; then [[ $(sha256sum "$CURRENT"|cut -d' ' -f1) == "$HASH" ]] || block IMMUTABLE_LINEAGE_COLLISION; else cp -- "$SELF" "$CURRENT"; fi
# Recover exact prior delivered versions when present. Preserve all unknown or conflicting files.
python3 - "$PAYLOAD/contract.json" "$DIR" "$ROOT" "$RUN" <<'PY'
import hashlib,json,pathlib,os,sys
contract=json.loads(pathlib.Path(sys.argv[1]).read_text()); out=pathlib.Path(sys.argv[2]); root=pathlib.Path(sys.argv[3]); run=pathlib.Path(sys.argv[4]); dirs=[pathlib.Path.home()/'storage/downloads',pathlib.Path('/sdcard/Download'),root]; evidence=[]
for version,digest in contract['oldLineage']:
 name=contract['campaign']+'-'+version+'.sh'; dst=out/name; found=False
 if dst.is_file():
  if hashlib.sha256(dst.read_bytes()).hexdigest()==digest:found=True
  else:evidence.append({'version':version,'state':'existing_destination_hash_conflict'});continue
 else:
  for d in dirs:
   if not d.is_dir():continue
   for f in sorted(d.glob(contract['campaign']+'-'+version+'*.sh'))[:30]:
    if f.is_file() and f.stat().st_size<=4*1024*1024:
     b=f.read_bytes()
     if hashlib.sha256(b).hexdigest()==digest:dst.write_bytes(b);found=True;break
   if found:break
 evidence.append({'version':version,'state':'exact_bytes_recovered' if found else 'exact_bytes_unavailable','sha256':digest})
(run/'historical-lineage.json').write_text(json.dumps(evidence,indent=2));print(json.dumps(evidence))
PY
# Stage only exact files under this campaign, not arbitrary existing dirt.
git add -- "$CURRENT"
while IFS= read -r path; do [[ -f $path ]] && git add -- "$path"; done < <(python3 - "$PAYLOAD/contract.json" "$DIR" <<'PY'
import json,sys
c=json.load(open(sys.argv[1]));print('\n'.join(sys.argv[2]+'/'+c['campaign']+'-'+v+'.sh' for v,h in c['oldLineage']))
PY
)
[[ $(git show ":$CURRENT" | sha256sum | cut -d' ' -f1) == "$HASH" ]] || block STAGED_SCRIPT_HASH_MISMATCH
if ! git diff --cached --quiet; then git commit -m "$CAMPAIGN v$VERSION immutable executable lineage"; fi
LINEAGE=$(git rev-parse HEAD); log "lineage_commit=$LINEAGE"
# Publish immutable lineage branch before the product mutation; no main mutation until tests.
LINEAGE_REF="refs/heads/campaign/hc-creator-intel-001-v2.0.0-lineage"
REMOTE_LINEAGE=$(GIT_TERMINAL_PROMPT=0 git ls-remote origin "$LINEAGE_REF" | awk '{print $1}')
if [[ -z $REMOTE_LINEAGE ]]; then
 if ! GIT_TERMINAL_PROMPT=0 timeout 180 git push origin "HEAD:$LINEAGE_REF"; then log 'Lineage push uncertain; reconciling remote'; fi
 REMOTE_LINEAGE=$(GIT_TERMINAL_PROMPT=0 git ls-remote origin "$LINEAGE_REF" | awk '{print $1}')
fi
[[ -n $REMOTE_LINEAGE ]] || block LINEAGE_REMOTE_UNVERIFIED
GIT_TERMINAL_PROMPT=0 timeout 180 git fetch -q origin "$LINEAGE_REF"
[[ $(git show "FETCH_HEAD:$CURRENT" | sha256sum | cut -d' ' -f1) == "$HASH" ]] || block REMOTE_LINEAGE_HASH_MISMATCH
log "remote_lineage_commit=$REMOTE_LINEAGE"
STAGE=apply
if ((!APPLIED)); then python3 "$PAYLOAD/apply.py" "$TREE" "$PAYLOAD"; fi
python3 "$PAYLOAD/apply.py" "$TREE" "$PAYLOAD" --check
# Ensure exact writable paths, all protected paths unchanged, no modified protected test.
python3 - "$PAYLOAD/contract.json" <<'PY'
import json,subprocess,sys
c=json.load(open(sys.argv[1])); allowed=set(c['mutations']); changed=set(x.decode() for x in subprocess.check_output(['git','diff','--name-only','-z']).split(b'\0') if x); untracked=set(x.decode() for x in subprocess.check_output(['git','ls-files','--others','--exclude-standard','-z']).split(b'\0') if x); assert (changed|untracked)<=allowed, f'OUT_OF_SCOPE_PATHS {(changed|untracked)-allowed}'
PY
STAGE=g2_integration
log 'Running candidate and existing protected creator test suite on actual phone checkout'
node --check functions/creator_native_live.js; node --check functions/home_center_mcp.js; node --check functions/index.js
python3 -c 'from pathlib import Path; p=Path("tools/campaigns/creator_approve.py"); compile(p.read_bytes(),str(p),"exec")'
node --test functions/creator*.test.js | tee "$RUN/g2-creator-tests.log"
node - <<'JS'
const a=require('node:assert/strict'),m=require('./functions/creator_native_live'),x=require('./functions/creator_analytics_intelligence');for(const name of Object.values(x.names))a.ok(Object.hasOwn(m.entries(),name),name);for(const name of ['creator.youtube.upload','creator.youtube.schedule','creator.youtube.analytics','creator.youtube.reporting','creator.instagram.container.publish','creator.schedule.list'])a.ok(Object.hasOwn(m.entries(),name),name);a.ok(typeof m.scheduleTick==='function');console.log('ACTUAL_REGISTRY_AND_PROTECTED_INTERFACES_VERIFIED');
(async()=>{const accountId='UC'+'x'.repeat(22),db=new Map();const ref=k=>({create:async v=>db.set(k,v),update:async v=>db.set(k,{...db.get(k),...v})});const admin={firestore:()=>({collection:n=>({doc:k=>ref(n+k)})})};const google={auth:{OAuth2:class{setCredentials(){}async getAccessToken(){return {token:'fake'}}}}};let calls=0;const out=await m.run({operation:x.names.catalog,user:{email:'fixture@example.invalid'},admin,google,loadConfig:async()=>({accountId,clientId:'fixture',clientSecret:'fixture',refreshToken:'fixture'}),fetcher:async u=>{calls++;const p=new URL(u).pathname;return new Response(JSON.stringify(p.endsWith('/channels')?{items:[{id:accountId}]}:{reportTypes:[{id:'future_type_a1'}]}));}});a.equal(calls,2);a.equal(out.accountId,accountId);a.equal(out.result.availableReportTypes[0].id,'future_type_a1');a.ok([...db.values()].some(v=>v.state==='returned'));console.log('ACTUAL_NATIVE_DISPATCH_SESSION_FIXTURE_VERIFIED');})().catch(e=>{console.error(e);process.exitCode=1});
JS
python3 "$PAYLOAD/apply.py" "$TREE" "$PAYLOAD" --check
STAGE=git_promotion
mapfile -t FILES < <(python3 -c 'import json,sys;print("\n".join(json.load(open(sys.argv[1]))["mutations"]))' "$PAYLOAD/contract.json")
for f in "${FILES[@]}"; do if git check-ignore -q -- "$f"; then block "PRODUCT_PATH_IGNORED:$f"; fi; done
git add -- "${FILES[@]}"
python3 - "$PAYLOAD/contract.json" <<'PYTEST'
import json,subprocess,sys
allowed=set(json.load(open(sys.argv[1]))['mutations']); staged={x.decode() for x in subprocess.check_output(['git','diff','--cached','--name-only','-z']).split(b'\0') if x}; assert staged<=allowed,staged-allowed
PYTEST
if ! git diff --cached --quiet; then git commit -m "$CAMPAIGN v$VERSION comprehensive native YouTube analytics"; fi
PRODUCT=$(git rev-parse HEAD)
[[ -z $(git status --porcelain=v1 --untracked-files=all) ]] || block PRODUCT_CHECKOUT_DIRTY_PRESERVED
GIT_TERMINAL_PROMPT=0 timeout 180 git fetch -q origin refs/heads/main:refs/remotes/origin/main
REMOTE_MAIN=$(git rev-parse refs/remotes/origin/main)
if [[ $REMOTE_MAIN != "$PRODUCT" ]]; then
 git merge-base --is-ancestor "$REMOTE_MAIN" "$PRODUCT" || block CONCURRENT_MAIN_ADVANCE_PRODUCT_RETAINED
 if ! GIT_TERMINAL_PROMPT=0 timeout 180 git push origin HEAD:refs/heads/main; then log 'Main push uncertain; reconciling'; fi
fi
REMOTE_MAIN=$(GIT_TERMINAL_PROMPT=0 git ls-remote origin refs/heads/main | awk '{print $1}')
[[ $REMOTE_MAIN == "$PRODUCT" ]] || block MAIN_PUSH_NOT_VERIFIED
GIT_TERMINAL_PROMPT=0 timeout 180 git fetch -q origin refs/heads/main:refs/remotes/origin/main
for f in "${FILES[@]}" "$CURRENT"; do [[ $(git rev-parse "HEAD:$f") == $(git rev-parse "refs/remotes/origin/main:$f") ]] || block REMOTE_BLOB_MISMATCH; done
log "verified_remote_main=$PRODUCT"
# Existing main release gate required. No workflow dispatch or unrelated function deploy.
sh tools/assert_home_center_mcp_main_release.sh "$TREE" | tee "$RUN/release-gate.log"
if ((!CLOUD_READY)); then RESULT=GIT_AND_G2_VERIFIED_CLOUD_AUTH_OR_SDK_PENDING; log "$RESULT"; exit 1; fi
STAGE=deploy
MANIFEST=$(node -p "require('./contracts/home-center-public-tool-manifest.v1.json').manifestSha256")
[[ $MANIFEST =~ ^[a-f0-9]{64}$ ]] || block MANIFEST_INVALID
LIVE=$(python3 - "$RUN/cloud-before.json" <<'PY'
import json,sys
x=json.load(open(sys.argv[1]));assert x.get('state')=='ACTIVE' and x['buildConfig']['entryPoint']=='homeCenterMcp' and x['buildConfig']['runtime']=='nodejs22';print(x['serviceConfig']['environmentVariables']['HOME_CENTER_SOURCE_COMMIT'])
PY
)
if [[ $LIVE != "$LIVE_BASE" && $LIVE != "$PRODUCT" ]]; then
 git cat-file -e "$LIVE^{commit}" && git merge-base --is-ancestor "$LIVE" "$PRODUCT" || block LIVE_SOURCE_NOT_VERIFIED_ANCESTOR
fi
# Deploy only the existing authenticated MCP entrypoint, preserving runtime account/env/IAM; no scheduler changes.
if [[ $LIVE != "$PRODUCT" ]]; then
 log "deploying Home Center MCP source=$PRODUCT prior=$LIVE"
 if ! timeout 1800 gcloud functions deploy homeCenterMcp --gen2 --project="$PROJECT" --region="$REGION" --runtime=nodejs22 --source=functions --entry-point=homeCenterMcp --trigger-http --update-env-vars="GOOGLE_CLOUD_PROJECT=$PROJECT,HOME_CENTER_SOURCE_REPOSITORY=Valar05/home-center,HOME_CENTER_SOURCE_COMMIT=$PRODUCT,HOME_CENTER_SOURCE_REF=refs/heads/main,HOME_CENTER_PUBLIC_MANIFEST_SHA256=$MANIFEST" --quiet > "$RUN/deploy.log" 2>&1; then
  log 'Deploy command failed/ambiguous; reconciling actual function and readiness, no blind replay';
 fi
else log 'Matching source already deployed; verifying runtime rather than redeploying'; fi
STAGE=live_release
for attempt in 1 2 3 4 5 6; do
 if timeout 45 gcloud functions describe homeCenterMcp --gen2 --project="$PROJECT" --region="$REGION" --format='json(state,serviceConfig.serviceAccountEmail,serviceConfig.uri,serviceConfig.environmentVariables.HOME_CENTER_SOURCE_COMMIT,serviceConfig.environmentVariables.HOME_CENTER_PUBLIC_MANIFEST_SHA256,serviceConfig.service,buildConfig.runtime,buildConfig.entryPoint,serviceConfig.timeoutSeconds,serviceConfig.availableMemory,serviceConfig.maxInstanceCount,serviceConfig.minInstanceCount,serviceConfig.ingressSettings)' > "$RUN/cloud-after.json" 2> "$RUN/cloud-after-error.log" && python3 - "$RUN/cloud-before.json" "$RUN/cloud-after.json" "$PRODUCT" "$MANIFEST" <<'PY'
import json,sys
b,a=map(lambda p:json.load(open(p)),sys.argv[1:3]);s=a['serviceConfig'];old=b['serviceConfig']; assert a['state']=='ACTIVE' and s['environmentVariables']['HOME_CENTER_SOURCE_COMMIT']==sys.argv[3] and s['environmentVariables']['HOME_CENTER_PUBLIC_MANIFEST_SHA256']==sys.argv[4]
for k in ['serviceAccountEmail','timeoutSeconds','availableMemory','maxInstanceCount','minInstanceCount','ingressSettings']:
 assert s.get(k)==old.get(k), 'RUNTIME_CONFIGURATION_DRIFT '+k
assert a['buildConfig']['entryPoint']==b['buildConfig']['entryPoint'] and a['buildConfig']['runtime']==b['buildConfig']['runtime']
PY
 then
  if curl -fsS --max-time 20 'https://us-central1-home-center-dclar.cloudfunctions.net/homeCenterMcp/ready' > "$RUN/ready.json" && python3 - "$RUN/ready.json" "$PRODUCT" "$MANIFEST" <<'PY'
import json,sys
r=json.load(open(sys.argv[1])); x=r['releaseIdentity'];assert r['ready'] and x['sourceCommit']==sys.argv[2] and x['publicManifestSha256']==sys.argv[3]
PY
  then
   STAGE=native_provider_acceptance; log 'Exact deployed release verified; calling the actual authenticated Home Center MCP interface'
   if python3 "$PAYLOAD/native_verify.py" "$RUN"; then
     RESULT=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["status"])' "$RUN/native-verification.json")
     log "$RESULT"; exit 0
   else RESULT=DEPLOYED_RELEASE_VERIFIED_NATIVE_ACCEPTANCE_BLOCKED; log "$RESULT"; exit 1; fi
  fi
 fi
 log "Readiness not yet verified, attempt $attempt/6"; sleep 10
done
block DEPLOYMENT_OR_READINESS_UNVERIFIED

# === HC_PAYLOAD_START ===
# UEsDBBQAAAAIAApijV2IxB53yCgAAIB6AAAhAAAAY3JlYXRvcl9hbmFseXRpY3NfaW50ZWxsaWdlbmNlLmpzrX1rV9tI0vD351co
# e/YgaxECksy8M3KEj2OcxLsEswYyzzwM65UlGSvYkiPJXMb4v7916W61fINkN+cES32trq6uW1e3zFkeGXmRxUFh1v8nSJO8MOZB
# FvlF9MnPR7Z4nPiBXcSTOLk594dR+9vMH9uZn4Tp5PKyc7zwsujbLM6impmkYeQG2eO0SE1LNtjrdi88c1QU09zd339MZ8VsEGXR
# NM0KaNG5SdObceRP49wJ0sn+3aFpG83T5snvF53W+Uo9P/HHj0Uc5Cv1Xu9zmznUP25eNMuq9/f3y6VFa/t3b9S4v7R7553uqWe+
# dg6cA7NucPII8ODl3lGJlZqZj/zXP/1sWs5sGkJiLbecML6J8qJmjqKHcuRDPx57tQCQYueFX8xy7+3BgeUddQdfo6Bw/DyPb5Ja
# Et0b7SxLMypp2XOtwkK1FeepV4O6WPoYO7WcIu2cd89h9pKbmioXwCiTFrTgRd7R/r+umnv/d7D3a/96fmgfHhws/rrvFAho1HCw
# m6cn07QaET27ZqvXbl50e/3O6UX7pH952v7fs3bron2scJT4kyj35oFf+OP0xjUJKWnmCHQ65eyIIqb9bRZlj9tKUgHTHszGt6vF
# MLVsK0ryWRZtKMWZpi2oYEMpRSOQGW4s44dUIBitlqBk0wYimvrrYImTIhqPgRqSAIDhWdw2fC5h2jdZOptuLcklzIWcjCiBqYfp
# qJUUNczSSZuTayJJlKrR1FnOxJ/Wale3dnINta4Se57PJhMfZqhWzuqpX8R3kVH42U1UROEezZAxzdJhPI5y28jTWRZEsD7uosy/
# iQzgBAbjFSh+Eo+hOzXvH7IoHwHdVFo01KAMbjvNjEE6S0LIEt0YA79APDNZHMc59WZEd1jcDwIoXez5d7DA/AGWhmIShuJxyjBF
# D3GOLMb4mg5K4uneJ1G29+lzs2X4s2KUZvGf0C2hPU4TYCLIE9Mh1PaDQm8z12irncwmMPgiEgVyYwhj8BMjhdZD7pAp7BhSxqkf
# EkR3/jhGjmH4xlBHDIHfOv9Sh+aKWZYobGTpfU4182AUTXxFlc2bmyy64ZbyaAwTjYUxT0J8k/lxYtzHxag6UfdRfDPC0q2LnkbG
# Z7PBOA4IBUbgh0i9tgF19iY4D1D8Lo4EKEXmD4dxYHBd4EtJSec9GLORThE10JI/NiZR4cOIfcaPkU+jIMbK2SwpaZ5qCVSUpEG5
# RhgN4yTG1rj3uIgmsAisq9tr+z6DN/fW8zyzXP0kivIe/AKf64Rrs8PzAIDM3atrO06ms6JSqDHPVGUTBob0JVKMzrFpT/1HnFB3
# zpi+ANLohNCWyRQDBHwXh0CrRIdQ4Xph+1NM9ceuqWgSCSUzkAzNhTuHhQF4OI8iI0yDfF8yYiUHmSWfdD62T1ttZxKai8W1pXg+
# dBvfxcWjZ9IsAanfwNSFX/gF+oNJjMLPcTID3v8bT6jtM1FgoeMZz5fi86FYb9/VolkyJiw8Ac4jq4/jW2Ac0Co/AOVgbm6DIIW5
# svPZIA+yGLSC/CNQLQCnpZykeWEjRtO8GcKauEjPxjADgMZcJPeiCQAbfgDmp7IUMFNIGfjB7dqRZM8hSaX3XoI/Pe0sAh6ZFPBW
# AQWB80z5xJ3Lt/YGIGR+c02PMu8ceGtRNnUOkCB6oHkA5EwvJIG8iCdRJ5FZCsgzrxZCTpLjirNh+YJyCPh5gFXvzRcgNGrzNfmO
# 41CRUl+R4sKbh8CkH92zmhn6IOclrVr2JE2KEefQo55HE4s59FDmgLyCJeeaezQ00574D70on42BJ78G7cayS9pTPZZJli2pQWXK
# BMsmkZIROOJRB4hWNTBFzJbPOlgw1gKI1ZV1Pe/yHLiUHUAuNQm/pi1pcMMC2ja6n3B04cQnyFESPNvWWpDsZ3qAySsAU8jUCGzW
# Rlplqmkr5mBpy/ScBQBUUWnhuVBttApjYPHd7BhEWRJiYX7vJpxSKQpYDmcBTaPQhc44pVJKCCMsFQNNgmi74JRzUlJWIBbljzWa
# tF9UMY/8LBhdRNkk39TZMci6eKzV0uZgUx+e9/tF/7zd7LU+bZ0bmJosGuM8fyGe99+Fodc+aYKe3//SOW53n4MDFnqUgZT+74LQ
# /t+L/mXv5LnO5Xo9SVlZ0YA4W8pamcJoAkQJEmRLnRfAvq4bAP/z+/bxMZhKz8AfRncxcxF+WgGSp1aoUGBwP+ag8FRKcMXuebUR
# e3uVSQoK4XQEvBqrAT/8iNqVDWYKqCqCmYCgKIWWRcIZmqM1zY/nUYbdQXEW3CXDEu9EpcgpxMwAxU5zQbIob3qIMajuz8IYVUxi
# VpTI1A3coCfrAyygMwJbCMgYzoD0qTjAAe/pdKq9FymYLufRDTL5zmQKoJB4AvikPuiyJOmEJjO5YJZlAMGjZEJ5AZxucpbmpGoi
# iCwlW7IoyWqgA3sa+bcrqRt78rMwV8LGxFcNPspugd59qz0COiJ6u4j8PMqWi3OqVklLwKowcX6SAD5IZS67LhP1FstUagB13U3Z
# ab4tl8CpFo9WSlyMgOhuRjTCpbICdKm/INymetORK9MYv/LtuKJjvLzeRToliS61IK2qoOyKqrZG4ZD5rTXqw8vhONP0kq3s7OVN
# MoNY4QrfgZuXiNbvmKK1nO/5+hnY/MksKilZ08kpp1SBmqtJoLefAe8AW0tmga4ZFWjzSwTnSqi8h5UUtqaApXk0jm/iQTxG9c2k
# Kn72CFY44NPYNX4/O0PQ/FBjUsRXQx6VCbZrnsse/eqaf3H7ytPDDhdQpaUDxVW+TcBlNMZJlg7RintTGdP7wQgWXDTuK/+X0Ny/
# vyVREeWLNAO+v5GyrnTxvKwF5TbevzuU/t7VsWGLn79vfGsblkMtJ6LIOqH34B3N42EN7ft0aDy88jwzJy+s+fT0il2u/t6f6HXd
# Q7fra83t+mBZBTDBe3IN15Ycrp1jePjSPOkcm1ZdOIIe6qpzoP7nuv4jnL9d7P0R/hHSn7JXyD2dgfqTOXH+Af0pUQ2dyM7Uz/II
# oXp6Uo7lhyXPsgNWexDVDuzDAws6fNgygmPQIreOYTqe5V7twU50T7YGCYwRodlN/vbLz28P8N8WYFSjPvmUEDnYZicpxg62iRrH
# B1ydBWgiyV6rCesO2EL0f7DcXLM5iWBy/f2TNO83k5tojPrMI2j5rknOvTgw2UR1zdd7IaxWNDz8x/JtYTlDbl1DHQA1nCUB+dEy
# H5qt+fYApYb35uefD6w5DtC36vgzsOpqYgEpGhYG1p725lvWvsTG7mEdph8rvDt8esLfI2h7y4z0mqcf2/2TzufORTkhWK++KAFF
# n/VNlMG8TOIEgbWQyEqKwV2fjiwDpPLwDsrBzzN949+P7d5y7w9610i90xp32Mwy/xG6o1/EpaxAXmsqaeHwH3Z25AJAt11Kjm5T
# ln7eFQ4Ezko9esLRD/7qygyFm/YyG6OyFAC7zftFehuhLphF5K1V78EYtNein0dgHhfmtRMnwXgWQsu3VulhvyMP+63NI7yz0F+3
# DgNfgbkDX6z5ISKf3IKgy9vZLOmE1pwpBADwKL8BkAMoYJJHDQdWQ5CO0fkL7ShbvSmZbLd0w5qWE6ZBDfeyatTDrumau9wFofQV
# 9LBlJv/eveydNnFLqPml2Tlpvj9pm/ZPB2/UiOakobu4FQEtObxZVpvL0QhAXDkuG5Rr5P6u2HSTCn6zcOM8rVnkT47I+4rJJtic
# Uxw35Fe5RpLe16zdNwcluyAfUOjWqAUwfNCey9lzhZCJHbs5Z6NrOR9p/TqOI6qQ5jFc6DM18W+jFk19bU6kYA8jdLZkHv3aYlsC
# hgcL15/kuGcagXzxXv8EkIFUCkF4e/8PtMb5OCqMwB8DZAd1KVpoqF45rLqfPyaBUbKT6Fttlo3tOYilURp65sf2Bci6NHwk/vL6
# b4cHr9/SHzvz772hP86jBY4c19buLnV3xEA8PZXd7Imejw5/IQRu4SXtf162zy/67y+Pqeu3r3+16jiSrA7q7jzz/Hs/LgyBFB1W
# exT5IRrR86bYcmF6+Pd74LdRZvyV8bn4t92ElTctXBhAwyyih2I/yO9sw59O5e7EfhoUUbHH9hpQsZ71lfYiYA5riJXG3BR+qz3S
# ytaUXbiAnoVWA/+6fz/vnjosVuPhI+VYVBL9xUCGAdgFEW7YgrEf36AnpDkAfeGcnh0x6TXxCwRZXwRoqM43Y/YC2PT5Wbd3gavq
# NVSgJemkt1tm49PFxVkfFrHYQbTlA7DEtwdvGvDf1ZNe/9qA/y41j3OWgwrsHdjBaJbc5t7VdZ02aHACa2IjGTfBModGP8fSu17g
# jKPkphghx8CU52RPG8Z0ei7Fj/32EBgGd+hMZ8CK3s+GQxAwyKprgYV4op4Hs6EnstBSBwHLlYhTAWVITg/lmPD4laZNCNDZENQG
# oTOYs2L4i2m9YBqwBaW+iJlYCCUDly6R9DdmJoIzz6foSidmAFSErHnhfRNLeuoxH6hhMgGvCoMehRt8Q9zssDSNTi+gaXYq+elJ
# PYq5OPpl+6I9a4L8v+j+o30KEnjq5BEoQ6oN3MwSjzBUgUfBZ3bNhrkLAhd0tyVGhHVywsVt9Mj4IIaGrO7q2k5g2dp5FCUe8upz
# 6NBC4qphkRj4XfzuNfzZ3ZXC7UHwDcAw8wxA5DcC7BxozD0E1okLFJttlOh28Z3Xr9SjcLPUe7gCoK4bDaBoXERVnQJLbNPACVnn
# rU/tz00x/zAmplWcXaxdx369Bwd/ziQw1BWmSNKEavVyVjGnMqGIHQekMQ3qWYBOut0zAQ5V9MOQK9YXz9XUFt5ieRqVNVb7xvre
# t6cnAfC3V6Ve9fRUxeE3UACFQgWYxspOnk6i2i3pUXGYo3sQRQqKGDTXk1A8KcvR1M0/UzhYsRpwUSynfCyyqQ6slQdUvITXDh6F
# zvUpRmUImPq4xVYg9OUvqWRb8FtusJ41e83P7Yt2z7TU8mVKhCG5/xY2puf9da7E/OLfizrr+FNHjdieOmLErFhNHTFshVyVopHE
# FhABqB4CiNK302sf0zIuUeRJ5Z219Zqe12iA7WnZh0A7B8x/nBKdFRa00khZDusfHvA/iRp9ySoU2qydLy25B9RRZ5PkE2sAaIku
# F8B1hQv2ZRNVWZ5CVKWgSC11RHp44B0FDka+EGRYTHBNGLxkTpgKJAysBkDTijw96aAxjWdA40scBQaUlY1q9X94NMzGVNciNQ4f
# uPUYJ6U7ZG9YxYSEIu8OGslsPHavgHLlALEhwgZAn11BIUD0tYNrrVbR33H/jsoy/A1gAHmU3UVhH1NBfUpSeupznSjkcAqQbVGI
# 1mGGAQ5ztRBcfVGIJeGqxbGwZevHALqL8Nu4vZUX3TKdkhsOKAB7h1aDRmZP0zyPB+PoM5hAPYBGBxn0HJ38bfabuSWFZrjwojtN
# 4ecwpalNYR6utEZtGTJzmqIZ8jmGPpMbEY2TRUaSFsafUZbWDYrmKcCoYbXSNqZZfOcHj0Y+m0qfHwdIASmM40lc5GBHPJJG++gY
# crA0gUaYUssRBZ2AYWLcjNOBP6ZImzHui0B7jok2iZw2WIA4CSQt0d0uOLpNyj6ZY/RUMWPEzvw/ceQ1DKexfXsghTHoLGLj/gqz
# HPHGwnS6TVL1uh86J20wEf9x2v3tVFGm8uvamssTBfq3hTfFVvVu0JwXYQHmzk7tldDgfAvJJv8tLkY1c+/g0EQuIvIGK3nbFt7n
# 7unFp/777uXpcbP3uwJSiCCPlYZvwj2QW+KXNYAymdQZrkmGPmrKV1cyVoEGJPaAru0rbXOBh6q829fXFvR2V+3ldtcEJOySpxHy
# WOcVKNzZeYVNXMn36xfMB/wBoaZLD4nztYOs5CjuQHKwXNm+Ws8DUs1kC4JxqC1Tmf41jZOaWTfZilqsqiIU7Fdjt4qNsVCSHCna
# y8MUihONI2SJc0EtLqWLl0bDpEATsv8wY7FOAaT2gHroV8CLnjT9/eiXLWh937xofVIeLQaS9V6NKLA1pAnubY42Cmd885gEyCxo
# NFZXImUrRDcaNMKSjVK2wL3IVMqG0lQVevSVBegJZqAqTdg+ZvHNCHd0RbA0V2uRNX9xmzL+b5aomMx+mvXjhCIeTZvM5RZFh8v4
# ZGjfRt+8iByJhK3KbB6hWGi6tMa+gvwO7Ts2OXIyAHMS5hegEh9HGMmckc239wsGwWBQqwsMOlpYTki5VBsDgcd+ENX2//XH7EP7
# w4d92zRfYCK2zr/026et7nHn9KNmrOelwmn+cWBuY0HYQtXGJBcKCn0wnuAXf4ZxNA49E8NoU/QKkTPHDnCnVLzUS36OE2TNoSbP
# FdUFHiWaqFdqLVS1MSh+UI1r10mK0jM80atghpp4PSI/1uEzY+t1f1uyO6rGX66cCGgCkiPMA2HDnJdGS9ZIgLLgLyY9Q/bu4bVM
# oIHt4jM2UV9EMK65jic5Ypx1ICPMN0SlgIsbsgPbVBioZvyRgeHDT4lZAgTJOzslOJiHMDAul5r4CxR9Rf3CL4NkSTgZNCpObVOu
# 6PAv26wBxPA/L7sXbUE75bigGXqRk/XzTz+9+RmUUyALOX1bHQXY8odO++R4afbKaXk5VBIWvXsYHeNAIEup7qCz5x6RWT6Kh6iU
# It8WGY2yNiewIg6KPe60+Xt/Xl+Jvbbr+YH9669qpy2Qe1pCx8e6rOazmk5tCU19+8A+tZvHYBaqkTGowhyo6v56o8+0+lvn+OKT
# aFSKWdECMgFS2aTzX4YZ5x4ZNOx/wWM1u+a+lks7FdrbXPAk3vr/DGz+JgoFLxTo/wpa+JpGMRla45+tzSxLcop//3s6qAVgN0sp
# /tUTAgcbxJkBDSMJa1+9o69OHALNs7YTy82Ir1u3It73T7sXfdAxMdrqrbYJ8XUJZbkHUHy11o5uX6pYCIGl8FjiMDcrW3mU9jkq
# fLD45qXYZ4MhE3so0BQophkLbNx9pDeQ0OqZN0bE65VW0lblbL3UtUMnHmqFd7Rl/7awkNi1BNWY9c6rJKv+tpFnr42uaHQ8NPEg
# VZVIWRovzbrcPUN821m5EWLNK4gjSTcjkT0jkX3ZOwGgtL23F0jgY5j5k27zmKMFlQSeoVZSpLCE0K3Cm/7AwmfOKM0LdAFg8jOH
# z6g8ZuHvLMcoR5woSPPz/D7NcHbxpRhhBiNTWB4YNjCJwtjf3yr81wAvKNa/Fz6VwCEHrDPKoqE9B2vWPVza2qkuYbJcPdSK0DUu
# 2WrsUbojmZLyGshgCdDK2CkSH3kHOztcusraroL4emeHfgB55aQ+TzrNVgtMLCChzvlnVJir6xTNCepPnKdxK0Riw/LshC6uS1s/
# YQEp+usaW56P5bm0y4m4sAePRURxWbifJPiydAogL6iYxeowUE3twaKCTT7uwE/SBJ2Mcu2XR0TkcRB1xmNB5goxhJVYkJ8rZ/BU
# G6BIk0krmqr6V0WiVQqawxUfmihTQRCaOWvTNbNnWz5oe6UAXd+BFKfbmtEjT/Q4AomuhqP2dgFgmVomvtN2RNflH2n7wL+Sk5KD
# cPy9IWD9ev7zW4VvVZl27YAUI4n49eUB/VRgC72jFOr1m2dgbYNGX1rZTO/r8QLqcNsH+4rkj1ywAJJXnrZVR0xtfYsMKZEPmKqT
# p4ow1++1rxBpuY++ismFpY6xsjxbOvJbAxgr8KziU4L3cowtcYgVycJnskCu6OER5Ub7uhW6vJDp5KM4HrquguTAjCyOsyjDLNYH
# WbyfjW/FEbPW2I8n+foIC7LQ1SxYyltLWPaosDaDevwAHzFjBwe/wPTUWUKsQpjNkovMT3KfoWQcFg9ql3KaRXdCvBQPDnrtBVC8
# KwC5Dh1My8nSoXc8tFeTBAFrnB+2Rq+1P5+BCXDa+r3f6p5+OOm00Ig4+FXy/foC+haRIaJ7e748odxNSbluFYXLgSLoJ5BYVZ4H
# MVJNFwadk3QPefrOq6ijG904ITpx9DlY4n8Cu7iv46neWbcFha1g3RbUS15NUEr3qFRkWxwqF0qSFn0/BK2viMFaMnl4ADQajDiG
# iQh69+RgZDATqdN6q2Xnso60TV4AhmzdRHmcu6qFMhSrApnY7HRy3Uh4ST9coT/hGtXhLgU/vWRRgumxdUFKQqO3uFySAVYCw/xH
# V1g6DpcX2JBQDxlqbWmLEZN5iakVSCFJqKXKE6T9LPpKJ3tBL6USahnAzFbXxdMTt+EXgMwp7vwdWkfeG7kdzW4RgEyIDVItt62x
# Qp5sj/oxhdCYtmzaXe1p93DNuhRds6dDX/nD1VW/TBw/CtqzcAjfAk/2S8hTnguHucBYlHgc8+sUDCxcHRV6LR29DGBYUekrtrUI
# jHLNs+65iOJy5yipXPMT6N9GK8IdNQNpdBk7C+hzAyP7Tt6wsyPsbwGuI3nVMr/Ybo5DwvH7Zusf/bP2qeYXlVx4KejONYG3xcMY
# 9w9Z1S97t4NRFNxWpu+FUxSFfdmsiAPv30SJ0IXUbG3jZaXXm/yxEW0BwhSCSMB53YDxstxL2bEwcBVz+8pczNv/15r4rtpb0Gff
# HhzC/zfw/+0TxtwpF5fmSt+MbgWh2tfVEMU0DVPhKkAaa/jP8+uApzLXekPkCg+Ptcn//wPT/aLhbCGB/3igG4ZClFUdfUlaG7Yy
# 6MIGdZVDjWziHKzWMuwX97HJU/IZ2tP3HQtUTbiCLA0S0Sukwa8ptTFRsRlyEI5m/9u8Y6k/FiOw1RJY5/1YP0a3LbcfFBltKg0e
# r7XNyrCMCgKQXhqPAy+tT+uCIsh/EeXemuhubJ6Crh/sGEOu4edaU7VlpBH6Z+Xa5Fil/2zI1Rgjacathr2poA6aMQ4ik/N76y3F
# mpbg0pAATih/JQZ/dXt9zR5SFT+W3W71Nl2egRaOZzI+9pqd0+UYMqhcYskbPG7qUhRaB6yanhI5nlbd2YLEaxuw+NLCiHGiLi0N
# VSWKEsBzL7uSKWoFrE2+BxHlpBd9AVWCuXqpbXAARFUIag33Dwd+rQY8XUXt66vdvesGJSiOXWTrjuIIeDAXsrW3dweV16PDg4Pv
# g1OGazEnIcX01mo0tCsc3DUrSpBCLeQFhVbZ5CpG4rM1nLkH+hu6QVtFBonyhhl4nHDgTHn8jSJ2VDqUFwkZ/SzqHPa0u7s01bgt
# ZloPztr2oDRtAT44Wo1db80k1zefanEqxPD9pMAQzhWIYmhqf7LSgcDVehgfHInAtfl/0+iBBAtNLIb13toPFK8sZM0VxyNj7p0/
# Bv25Zl3ztM5lB8i1H/hOD3xSIVnacUW3Anhl+jdMBwegVavJDmHQZ0LmXgLlL7Uu0NKQpffX5boUBQajb4kQLffVBkB2dir1G+ta
# q3ah2kbgXKUe4M1MxgzhtSk+C4oHPipNUifZAMDT07ou8QhdBS5zCiZL7I/7HBbal7FnoIzICTHR+bPiGyP1AV1j6NPS9lzkphtr
# hNqOHBlTpKjxUrgyy6OT0FR/4OfQv3+oqQmcEaSTAcaJYp4m96r67fPL5rde9/SjkEXlBjBA7YmjctVoFz2+xT58W4l1ZP83uSHn
# rAi61NLCrvWJa+FJw+UGYyWnB49sQNMdU+8fG42rUheSEZf+eJzeg+pUHaUWbaZjxWooDUtTqsRtI33ec+gXfDh4KTUUd06UZ7X7
# uTisLY5Kc8Vrd7WLdTFOoD+CjAEeLh3wUh+BDOmx13LhUWlqYsjfp6197HUvz9R8ZlnF/ZbTFqyc61GaC/1oWZ/N6LRJtrxhKGbc
# E0c8KzuYNHQkhhJcoEFljdNxC1lLbofiZgUSRmgfvmAbC196wOsrwnSaxWnm8VBIoIrFROlLu7DlRq51pGVQUT3TEs0hGwd736rL
# QJJNrYG42dbezg7uReNgKSfeFrshxtprf+ngUbx+8/P7zsfLLt4VxJuraA6zpYGRSWT+5FVHKWgIGQVB8jD0iLdCUMPGHWKpQD6U
# tose4oy3QpAy8IC6UKHvUKb3QlV9uC6jufb2bzCQCx3WK4kvmHE6wFzuSRACeOxslRa6n4BRIcxVPBoc2sGyXUjWn+R07CgQ7aEo
# LoBPCRotBJfRt+gFbviaPG+jtYj44TJy6+7w2ZN8auFWD2exL3M4BEJUBwuIUXJao3FgH/BpALzLaRIvlaIkOnUgDx0sxZe/EoMX
# tnsty5QZn6R9ChaUx/j7QF99FWBOvj6MMAepuGrcQ0nhf6fwYmWsW27VWQDLhhiG7FO0JNvO+8qLD91IsSwKKbG8dVda27yGxxa7
# ppoFpJTLU0Syq7GVEfACWkoQz1JXVoWkDRuSZc2j0xmgWKHqrkqN3GoYJIi9cJgR6HwTpf1NUAcXm+VlyJ8sC/qHLWSlO3jkRy5c
# ITx5o6NI5LP6TDo2/+wSiVh0SKxLKa6e8a7SXEPPEspZJTC/m0Qrt34C2m2DjxJA3l1MEfggWQ05y46h4vnF3Z148hE0raQwSLCu
# xvk7xntUjah9KfUNhGTsT+sybB9MaqMYRROO0F/S1cRFmyvamn0/SqXGBsOqLidIwGlvNN7gGZy3a5ccQXzC6+7wtY3XTVjsBffo
# roGKBkRno8t0FTvM6hcVwxL2r+qkzyjyx7BupB8b5R3GBO2a8tYN9GXjSsFr5sgdz1doQXIcuuVRKSU9VfS7x007FCTd4F2zB+/o
# gT3SpYDAi4r1hhuOuAhN3fXYcGZTlC0cdFH2sIUBXp5hFM758oF2EYzLUecg7PiUd9WpY8vTGDIOtxLd+vO6k40VvCn46CJTibw8
# iadTWCXLSCxHo1899BMfiSTw9DORfIpaHIpcdxaLI9JfgJiKC46j4+UxSNlKnXpbexSSchALAlO0+TIABnjL0dLSfcXlfuT8YyHO
# rMqdWpgu7cgTA4wsjyhqmYDE4Qx1DcT7NEWRbVnXNP18q6hUccq5jUMtdtn76UC58dZNMzeyMr/isHYVIkrF3YOAlw12xLwztuNd
# 6EicoLBNnFduWU0HKIa8hOgEXX0hoBelxAjvvKM7R8AAC4qXbqey0HZ27mQIviMOMZ3L0+PmlK4HNqmMbIXS+PaEnR2pxqh8Pds6
# 8oi3PFfsnQfMx+KjaXhvCsimwbqCzjhFA7wleKq/tjFldPBtxt58oWmsd6itMorkLJZGxnrg6qKhq/Daq5XPoBJZu4eSEHN/GHnM
# +r95R3PtdLokEf2whaZLLulJ+kGKTVsOIGUWyiSOx4+CChGEmnYMT3F1ekPurq5+EncU6hc50RVbfPUZPpZRhmyz/rf62HLnZoXN
# HSgAxD3UVcNDm0Z1MRArGEqmsr23fWrBGLQHXNC38dLrQ+KegyNFEuWt+9CyAEUo/oKZuHeo8xVxMY7cshd633BySg/4eIyKvrgs
# cdOWcilMShKar2/52QlWd1oS8HjejKBfM+8j4O96JKl+unbkHY34dC304I2WTqbad5U0BoXwGsZoy93B3//wiGwZtCrP+1cCWNe7
# erOru/gaT+3i77ut/vRnDh2zJrrOFQXJS44o9D1pmvtSoG0Y43ESjEb5btrS6NhdS912KO6KhuxlQSizNlCodD/S3YeVs8H0DJbH
# DJZcDWwNGGe+KzzTjGD7wGKNvXLOVyJNEr98L+0zeGmY/nismX5o9fSVK7Q0zMDqk6dsedmU7PRHluiL+a62oTuXd+WzBio/C4C3
# Wgrdx5VKEM9UcMmqqjz46wruJewnAXeTFX+kI5lkE4+X9xfbCdk/LZCCSehne8hSjTNmVgbePPNnmkSO8SHO8HQrTAMfMPaHGFQy
# Le/6Z4e24Dx7I2DDxj0sWZxdgz8JINgrRi2hhTR+VJfD08X4aTJ+rEMjIGZnOX8+AKyp8xHZVcEYP3EylN8ViJMhYBQsJ1wrhqS9
# teZSNktqdDO/PYrGeGefCrzmOFAMzi9jXcmmAgFvczh/9VqmhUcNyePIMBrgrcUjaPXkf7cpLlZc2KSCMRee6Fe6RDBgyZN1a9g9
# R3dJEIByOc6UCUmdXw3F2RaOY6ILt9TW/AvD2l5+oZcWz5Z7ZTzITSQjenMRivb0lMsAT6r9yvPod5vL6PKUzt18wLPTGNep/PEc
# zeX2yZ8gPvew8GQH0gMkc1RUH+LCK78ipE6EffXW34gm51ogUYThsG1bY7stqJfiUiJATHNtLmiDmwOzqsDL+1x5JMQkOmilyTC+
# cYlgnDLh6YmIRJAVykZv5S4wN3fYWlQKNaSArF6+E6xshMOMUNNZT0nieyx6lGm+PrRVxInIQ7ry4gN5PX9LfNhFt5DErq/YGZQV
# QUQBYtA3PwXBJe8pcfLpOC7I/LDkjUxX5gSv087yUTzNW3j/6XhM4J/PgK09ggY3Baij3NQumyj1kB+GSIuP0IFasuNKIOVF0+Ja
# 1hLmdSD7eCWYDi832wUW516Z5JnCnTHSzSjuEO+6b6nXa1uJjl45P+JOCZo9y+bz0nTg+xxEV4qxinScx5Z3wLrm72dn5GhauhVW
# xtXUjbcHb4w4NzRRZStPlWkLzIlj1SawiRlei43fuIFW6fMzuW3gndfi4ztMPezwErHzBV3FDYYA9uzKzUDmgvRhLLpVjV73UAIo
# Txr5wUAc8619fLNrE6RPGdBc+aIO9ZlLRBiDR4OcuiB1cMu1wIBbzLINdnCiz244w4MGRuc4r2NQUAziaeaPxfdxckOqCYaPq8QP
# SRiihJE7KqvrjLBgiTXE60vcR8BXEdQ3V2VvpVyhAz+PvuuDZaZcueVeZCds6M4EbHKXSU/6i0QxV5MrIsnio/0cry7cMbp3qJoj
# 3ETuhu4oRhUIm6nzBxrehnIkDIm1K6IE+2t+LZB/BtoBUIoDSmDtqsrpbBF2eb2ihK9WpWbJThHB2ipWmzWq3Puab4vVLCgaVgiT
# xJ9uDA3/sUj0inCgFOrQEtJa9IsRnB72LgR3g56F6Ob4TlSy1TZLZWuiELsQGJcpxlyNyhRKr8yTuyJQpc/dyb0P7LA/S1Tgrktd
# N7go2q9D/F6VaVNg9XkhXAJFBOvOKsVTscoPKWqSU77m5bU7W9crn+SpLti1x4Sq8pf87pQkji39o3oKaHOHgrmpwIp0sD20Qo4X
# XuXY0oGlNmRqK/vjkMv3xpab39ZWFCBnezE40km5od8lx7uurlLJ8orY57dP1yuI6/aA04G9NEEv3X2kSyi2bj8eltuP3OQ9KFwR
# M1l6bDTmC+16PkrbcuMd5Ze33slrhDmZrXh14e8rfRdbBVGou9/uKtcA3un7tVt3p7u/yYt8ytu1ZcQpf/3NE3vjgqPR7vh6gPlE
# uYIYt9BXt95vLfRI3GmrFw/tlnuEojdhtnKnUdiT2RIqWYC65ig/lfUDu4NLza7bHwSlrp0EKeoKYB+DFsHYBm0Bj4g8GlhgSXva
# nyXiu3RgZpMKIy4AZ43quZUYjKq8qBKWtUTimxsSG4TVppZ2DasMDYk5FU1uOW951u41LzCwY/lmrijhC/G9+fJtzHxH80ZDRoTF
# tUDKSu119TC20nvOsHH047h8iQ0PkNafOEyKx7RPaEJrSxHGEkTLErcTb/MYdi8vzi4vKvEM0kiMgMWZ5bV1czkEcYQzdwOH7knT
# DwzJvjWvUqU5BIEa23AgYLWPhuwEGNnCcrhZvKMN9KU6j2vjl2G1lndNYTzLG7z5i7HV3vPlW5V+OnhNjiv91nfIA0VpsuxjwfNd
# IhTYm0juYWNqb5ZACvRaV+n0+VGKINCq8U3aku8gUqmW2Bkh85o/ZCDGC7pR9z6pqQr8VUZHrRJ1FfyqX0iJN54cASUXUnO51Bzu
# aMnvrAb+lKNG8KulDRyH5mwA3agchRDg8oOeHXTrsWXFa0BRfEf7BOyXpaU1oIPDpKRJ62alIbTNZHTrF6FyicWzsqrwwyMiawaW
# JUAdnIE+ityPLwB3szr61yZpOBtHeNibLkaZi8m35ewSE7KVA6F0b9h4AbeU3HY1BolfbXm0Wp67tsl8kt8WtfVbzpC12GJTZVH/
# n/8PUEsDBBQAAAAIAApijV0u5zXA6hEAAPM1AAAmAAAAY3JlYXRvcl9hbmFseXRpY3NfaW50ZWxsaWdlbmNlLnRlc3QuanPNW3lz
# 27gV/7+fgs3slGQNU0eOdukyGUVWGrex5bXl3WkdrQYiIYkxrxCkbEXRd+97AHhJshMn6bQ72UjC+fCO3zuA6DlnGs9S3830oz+4
# ccQzLWM8c1L2MfdTZuhR7DEbm3ST0K1myjlLs5aab5K1mzKasbchdTdbQ910lWQxjAmrDqslxsfphEY0WGW+yyd+lLEg8Ocscplu
# FiRR143zKDvxHP2qrx/od7qVsgTmGt2uSdI4zhx9kWUJt1utVZxn+ZRBf5xmfjS35nE8DxhNfG65cdhadnRyw1aOTstFXjwzSXwb
# sdTRZ43GbJUwR3cXNIpYMAFi3cVkSrnvTmin5NcHHkfOnfMyYrfaBeMJNDLjH5fDMwsZE8392cq4M80jTQ5PaEpD7nx0Xq5Vg4Mz
# ry7eXTKauotz0W+YR7M4NeSI6xuyHGvxTBtOPzA3s1gECzNufDTNtT8zWll8w6LPnAE7s88JSOU2Tr3Pv8Mpf/r8Ow2ynz7H0Wu2
# oMFsOPsMS2awwBDP2/ItFK1xY5rZIo1viw1gCX8eGUjXIE2BDv3N8OL1yfHx4EyIGSVaa9qYR4nFGaxDLsWRjSWcdwPU5GmkJUeb
# glUujeLId2mA/LpzHCfKg+DzZ2QznO7uj46jx4IC/dUOA+1emtKV5XPxCQ2v9Gv94M4KaWKU65rWh9iPDJ3o5oE+1m19rR+oMwE3
# OMyyOKiFYYppN87LrW1uYJqtH5TrGXfXN2OzseqmFLwb+MBIZ8YydwG68zKERW9YX7QaayEUW59Bk05KBSZS/ERNAs79YZZHbubH
# keZNDVPpBMiCC7U4BTLNI9XIZg6QbKznLAPbW0WuYeJPdufzjNs4x1pQDocgHs2ojb2icY6iMTcmkfYp52pL0EDQnto0pQRK5HJZ
# MEIxQop3CWIleeLtrPLHe5cJfVCmaN5cZ21ZVo00Aj+XwIvNpjgrB1hgDnAjCJjgjh3hUb3YtYEFwAkjOtBb+oE4VppHo5RGnMqR
# krBZZWAs8oAC53pcMpLnQebQW+pn2kzyE+SXCmpKLhkpHNd5qWZbSc4XhmCpJQegkhe8uH+sHIBjN3WTTtCc1XBTEoKCViYjCQR2
# FA1r6oV+ZK9nAJyCNUK44tuGICM3RxullWi5zHMM3+PONVrWmCDiwjSETwFzh6rhsI3/dXSzYhVdBTH1nLWEzxFMP/G4DWttCLtL
# cPde5hzDiawovjXMgxe4wlG1MwVymVP5AUPnC9p9/kInr/PZjKXWLI1DA2yR6At2p4NpKQZVJrcWNJI4YSkV8gytiIaMA+xxWLw6
# DVHUVpRtYD0PnAdAmly+5N/uJJokabykgb0up5PyBMD5ErR4RlPwL91298Vhp3vYfj5q/9Vut+HPv3UCEqx1vah1FdMlJ1EeSrHq
# E/466rSLCcKWYZTYb+SHzBbfcAvxCz7VCuKnWox4wC480FUa2OgJwSxC5vkUjMP3NqULBUvKwwhUQkd2A5QVXs334MfS91hc/5ot
# 8nAaUR/6wwSYw0EQ/OHeiZul+riMIug0YI7AMTiW2l2qamHjLl8C8qox12pIBbWkwAiEamGeZZc5Vt/fp++jKkyA0Y4hKCQ1ugjQ
# Bby9FlzvdNvP63C8dzQcQrhFvX/5qwZs8gLGtdfDUwJcDEPKica4SxPmaR/zGEbC73DKPA8aAj9i2hREcyNak2yluRDQAOvQYNfU
# 8hhLBh9z0PPQAgYYdbPQ3+dvBm/eoIBIIRHisQwYDb/ZLcfjFqcglDyJI0aePMlu4ydP3keAuow9Ie3GoCkhkkcm0Qop2KUO1MQu
# txFtsJE+FqKyr+tcg4iJ6GJL3FFtCE1tGN0YN4X/8c94jJhu1rmZMnTGXMM4L0KGhRCVxGmoeAloSDQvTwJAggwiU/CRIdVAAtqt
# 72WLkovCw3ABsXvYSMn0ffQEBMxSQE1hJQg1pAUUTH65Go4GLfPoy4vQ91GHdMuJbwe948HFV82E7TvlvN9OjkdvW3VG3DJ/vgCq
# NBFRaqh7LF2CjiEigUhSLY98YBKeW7lPbcm1TyyNFQekvn90Qkss0ZvPUzZHGL0WdmdcA30GihfE0Gm3UUgWUEREs1xHx9aiqXDS
# RH8uWscQ++4s9FQt1MV+FHmpPmNkChNa/fG6Pbbq9vSs3cbe+MY4pdnColMuxxRM6GfpuTr2FZ760Or85bn5tw477LTry3aay273
# 3bccwRCzPrb7uLGAwVnOiQ5xW+bTYBIyzHYmbrwE9zTHHKWSqxRnoeKVGs9T6kcNaSrF9kGKjHoYC3hxDvzWBC4JSezT9IeEfYei
# FmJVMsWGrmzYERdpHV+dvzvp90aDyd8veidnu2q9vVcNPaqFSpS4Q2Pf2eRi0Ou/nVz23w5Oew0LmIEcF2DxLF1pM/8OVF+5I004
# f77wE8EvcM0xrxvGAtgF/aTkpEdX8AvIOAz80M8A24vAeB0wzDgAfJ0iQnEdGbMbMkTM0ZJwwMFBKXSVixk5ZAq1fEyEhjrEQcDd
# wnVCtnJQepIy1MB0sHB4byW19vUaIxgbYHelb4j6IYF200RaGWHopF1gZ2HpEBlwu9o5ziB70GWsgOGY3ZgN0LrVCAGYB1FDJIxH
# EkKkKvOCEhLSuwsReHK7s1Eb36ko2bXKHB3SzqP9jYqFgqWkiw2Vt7uz4qlAOaAMJNY4bQ0+7iwQOPdBrU8htr0AzpAszVl9gFB6
# ERkAjIDpCygQ9FBL2Z5RpwxzjY8E0mBbF4ERpKuk1TvrvfvX6KR/OTnvXfROByOB7JWCTinkZ2CfHsMgHVRGm4F7hMhQojLo48wP
# 2CFPmOvPfMg2/CBDgVTad5/GPahgSiQQC4JyASF+iN7rgi1ZlDP9VaPEAC52LdHJftZ+ujHthzRvW9m6qF9lYqmEHFri2IYrFt5R
# rM4+xQJtQzP2Ge4lk1v7UbNLLdw57gZMRTEaNdYPhPGULWBvwFjQZzjWplKQFJ0Lw9yzH3uM6H0AodHwYnJyNhq8m7wdjc4nwC69
# PqFTwXyhpBPkU2NQ94FVzy+Gb07eDSbwFyjS5GLwy9XJxeC44RwSOsdYBBP9HCFtCriBAVAJbaJgAG4D5OuD0xDpNyIcuwPNAm1W
# lSM5DoZF4I6+Ge7qYCUnOU7n1foDnB/k6Hs2+BLQlgg2Pwc3N5LFDPypb+z6sK7k/qZp7UYBEHBqxg2Vl+A0cEjiw5QlmA/Oyw+W
# 75kACB3hr8Z7cARPFsRx0jgOnllqvKRmh1gOiq+jkm+DAy71AGGkdd77+2Dybjg8b0BCkWih9Wp+5ZMO4yhYES0CrU21WRwEoDka
# zTLq3kBDCpCTwrZanGq3aQzyVC5jn+ggN9wvO4koYkQlvAYayGTKaAbsolj6qVEs1ZdlnDAem1JwW/wJreKoiAQo5A86qRcEbCwr
# bGQRRzRD6AN8q2eiZTmWLf3AYnc0TALWWnZUbpqCJVeuE6KR4W9n74a94wnwttXUAAje9wD819JYp6++Ya/fH16djSanJ5envVH/
# 7e6mnd3IrtiSI+tZmdvDx9JHx6qhJhxpEOKiw8AcC7pCiP14UerZFnqxIgi+rE7ts9pmoRh9RwLBNEL7kT8zEgtW57/52cJQumya
# jWikZq/wdR+j0Ia3V5KjdhZTzfZ1wds4wOygxPS/1GsapQCAdIhDYZfqyLJMlpgP6rPMP8T6VfJRi4wq3yVkhNoARzwpTvqIAKmu
# kQ0wqygGlKp0GE80bo5MLRWWbsc4L+q4llrzNM4Tvp0pddv1MduJh2RkPfGoxiqR4ILyq1WzRYJ+ZuZHzKtr9NvTXh9cC3XLop+m
# Lma8Iw1Yp4n6Eip1EAObe/1/Qj+w3PWxGAKfTARCKUtzrFeiS9uNfjwHa9oCv0PgnzOjAWcEIrzsXidl5CROMvORSl8p9D3qKrqk
# CdT1HbayIABZxB4GXOfDy5FurgV9ALOCZIw+jxoF7YIfenXFUbMynPTqYVMDX1WP7bkjS7ZlnX+KBVjAVl7UKu2tcux1WbxTl1FP
# 9fFmswcjZcUUbMKzRAFZ3nLVyl+wFV6GkeoCBaDxHMKZX3vv9mGjYA3i8bbxfXEnvrVPM14rlB10G8JpDL8KXfMKxZ+zSBWEJwWY
# lmR0fwQd3TohRfSlb5+94RbyCIw3DpZY+CusRMYB0wByh2CFHiIALACD0agms96i8PyguTxkI5WJgAbvsY7/umE0zCGPbiJg8n5r
# aGr6Y9RFmcRXaU0BVaXW+D9ATyQB6gZl370JeKKv06Uvk/eAigno9jN/yapMQcb+EFOkIZYJi0wC2J+uRAyC6oaKIah+lMKRCqf/
# P3UPkV+QCvmKuS9w2E6LazDeIKFA6M2Ph/FCnMY3o5JZ159C7hMJ7MzTf/gW36Ci30DBN5jULpXgEWpe4n7X0CS4W7cpCHqgR1Rf
# RayveT5PqLiQbxTjfcjZ4oSrQMeNU4j8MdwB6+K560LcJrpUZehe8yq8OmfOWj3dsOXNva4ewFguTegUuJ5Bn26vN6TsUc9ZrDzB
# SAD6blMfAlfU5428+lZPAdblhekG1i5/oAnt3eXVOsnBS/EFsOsEs7MQaGOeXNnW1hDVq13UARYsgEU5ViKx7pKtxCGkkLmMYeuv
# Elx7XYm+gKB/spUNAt6Q+usIOIZ6FVHKnYiwR7AS9g8tJSoDmUgUITsqiJ0WMKTGCvs+PuJNMZxwq7j4NQs1mIjL7GWjWrjp96p1
# 5XV+YSgQPKco9N0rb5fCseN58VzE3qp87IdRmQ/PcrzInmDLhP4sqjSbZs6ApV6LLkF7saJ6Ua1lBSyaZwtZwt0a7+Y8i8NfsHJ/
# mSc4Zeuw2TcfVpk5TeccIt48AqRNLfG5qVGeiXGM6BK0JRpuRb6P31tlUGpzlUFOUVHu430Z32A5+R/D15Oz4Wgy/O1scGz9WRDt
# tNS91zXE8p68ygYTALQzTMC0OGTG0nm5lMdBM0UcgeP86U/LqtKI7c1aY2Mr3azjmsBB39WmeXCDd4siJAAeiXqFunMiKunDCE4W
# rYnG4zyFfG5BMToFQItirV7s+gKwfQcuPBIHdjL+x0kYH33UxVtWjPBHqpNbkDKz18UNFsgfS9AN8f/wasxWZIFlksKr0Y7+XWWZ
# VNZb9sZI5esCac4T3FYW4t9HlLTfR1MiHlbA+WtoWy90FHCgHnZc198S7Cy6WydR09EoyPW1fDEwHu/BGxjRR2XZC0ZSgZl3UQwS
# cUkoLjHKQfIBEmn9fk0PZ+3Dn8frF882P7X27fWVtRM4aZjEGYvclabiF3zaGMWAQTnEran/iUG65/n4KABLgUWFBS82tFsQowZA
# 4HvSLIs3R/eZGXnwDumLgferPa5iXN4WlShWgOj35GaPrz8UIeGegsb28qR1cjw4PR+OBmf9f036w7M37076o0aFns7xAj0EEPF5
# cc0i/b0GekjxUSQB0EuBtbM8CLRzKi/v8A5ZAp/I3ZGWOV70yTou6qiWxer5xZcv+FTHpxo+oA1/2isqde4da4YYL1QgUXFLPd09
# Fk910EeyAOPh8wDUSzwBXcvTclu/OgfsKuBj/9aJmnaCW923//aWwsoRqMSX3ut+p/tUXNQ9PPB48ObZ8xf6FygSQx9iRWNXwiM/
# SVhmrxUTT+q8UlEZ83pZUeXtHD5tj9pP7afq7R74KrxH7IGPVwnjGmL+JXVXl/KnLhZxoX/7dF5ehIXno+enggH+1lm/jbzOi/Jp
# oSLv9ZfJq7i6e6MsIVLdKAv6HKfORXNdwOC+2WX5HJ89VGTW0qt9s1R1vZrTPcTU7ke9kBAUkPa4XmDv6uSZfDLxWD4ocZnfStzm
# B5/r2fiemplENrb3dr5z2N17q4FvHecMbyPsp1v3G4Xvk0p0JYFjqK6/t19vYNrj4b/JIOtqx591u9PQCrtTkk07TiodMfPATUee
# gS/+LYUKpQwKJSTTrxpeyKokn3bKZyW/IlPJs0bf9h1KnE44JC1449Kooky3Vmm+A5t+cZ3auxEMvVXWJkJwfAeWYn5VXAFqbkD9
# sP70C3cRN/3K4ZR1PryGEdECBOQ0y/A56X8vFv/OHF3uX/xbiP9prfCe8vR91emdwEf6c3UU89Fh0HdlKag/5T8O2a101OJueQ34
# uCIe6ul/AFBLAwQUAAAACAAKYo1dEUndvJ4PAABZJAAAIQAAAENSRUFUT1JfQU5BTFlUSUNTX0lOVEVMTElHRU5DRS5tZJ1a23Ib
# R5J951dU0C+2Bzdy1nMhn2jJsrlhWRqJnoiNiQmj0F0ASmx091RVk8IoFLEfsV84XzLnZFZfINPe9T4RaFTXJfPkyZNZ/Mx892z+
# 7M03N3ev3sxvf7j75vv5anVhlubhcrFarMy//vt/TNEc2uD2ro7+wZnaJv4p9rauXWV8nVxV+Z2rC3d29uqxdsHEomndlbFV1Q+b
# N/LDfzXdXbdx5qa21TH5Ippkw84lV5p/dC54F42tS2OLounqNLflgwvJR/z8xrUNPtY7c/P61qRj6+LM1E0y77qYjDXB2WJvtv79
# wnzz3kcZGZPdVM6sy4AN/4QtBWy9qdezfgHjS1cnn44z89YVwSXz0tZ2xxO4GDFUdtN2m8rHPWcc5sA+g8OiyfralQvzQ2M2oXmM
# LszMgy9v/4I1hjMW2JqbmUe8sm+6iI+2LD2nsRVWCg++wLOIQWVXcYbYbWIRfMshpgmTqdoGtq53i7Ozzz4zP6gnxk2d3dDiMHs0
# u8akfWi63d581xyceYaD4lw/s4V59GmPofTrAXYefpGj+xTNGh6K64lZ17CUTU1YHJsuwZuLYXuw7M9+xNfy6efZoetfMXJwBxjY
# 2AfrK/oS557/yvqLwiZbNZiSsN0GF/dPYWnTVfdG1++RdALDo2lDs/UVfzi4FHyxLP2B8IdZfP0AUzYYxG3HpguFM/DJfVyYG1M2
# RXegqct+DuOBFTilLn1pk9MFFLrW7DobLEbDiVtTdCHgVb4ICBGEXSt7JAIyYB0izW98BcwuzAtfwafzpq6OiFEAucbrgp5n47cd
# QNAuDJ/gu8ahvvIJmLkjLH0QE2255hDj8tLi100v51LDrz8g8kJ6juNenV+uLv8wv7icry7OZ64uP3n4x/NZDvyrv33IFrs6L+Hu
# 4/nH2fjE1TvEJS178jgFu9364uRZ6Q7NLth2j1198gMD7dXbk4fBwZ2dO//494/A+E0yhwZ84vxuD3aoS9diz3RK3uXCrFu47BDX
# +DXCS0DBsQeNCwcGDGkvuw6WLMBPzYEcuvF1NjecrbgCwAZk4fNWHMqHRAqQsSMEIyaaZXQUgM7Bvn/jYleluBQ732KH783nA2xK
# ABk7qUGmZG6sqYD5YmHuEOfKxAN9R+NqeLsgi90MoBVW4HTNbblsK3tEcKbbkjgGYyUhhuAq9wD0mtvn1wDLOu9+Dd4NjGPb0njj
# JjBtHiKR4oMrUm8etSA2s/6g9r2aYGixWAzQ4edsO/k8mo9fP9KJr4GUMaCDmkpPtB4NprSzHo25Nl1rUmO+Wq2uhRArD3dyT9vK
# 7naunOUQcVED3OKXjoTbgFmw5sK8RJDtEVnKLdHUjqHkQ0zz0h7NBiFcWoXRS6QOeNnKLoJ9HKO+aKruUJs9eBOm6vNMF5BnrrED
# 4w5tOs6RbOapmf/ThQZvuFDABLIBzBu4A1g0YguKYAPimlCHJtku7Zvg/ymYXJivQYrKC9m8Ayls7b2edrBpHvG/MIIwT+wp4ePa
# EEOAW59HxqymI5EkPsin21J82b/gkzvwxxY2vmvuHZIW6UkZr8vbH7LTybHEDgCaWk4mN4cuaRg+uX3mhtM0UjHH5jTxrtmoQgFL
# Rqw2x4PB/9dgf8QcTebrLQOR/t2CUvmenpsqCQjNvp4mJXyQ/HL7HPyAL4HkArgiavqkokf9xV0jDrrgdNNffvkYYLcvv5xhXYs4
# g/WOVWPLqw8Kzjsc6LYE68LSoD6YN0PmVrI1Yhd7tNXVB/e+hQHjTZpFvwOBYQkG2Y9QSKMrNat89/LmmeEoPnLIkxVSzDXCinSG
# WEtNU8VlYUEHGIRPeoqfdDG3aJE/ehJNewTekKEW5i3eMJrpNE3i08R6esiJLLQI+KosbACtvXEQXeNm6URhoC6IPmyZEHmAZc6y
# S85jisr6g9nSY+Swuk/PsmsXr03FTGGL+7p5rFyp2Yl0AV7DaLAogmYH+YJRKkXywkgEuw46kN4FzdfIQIGwbQ44K9WbEAg4F2uU
# butrLzJvIIjg3oE5RaJVFTQnzlq7RzG88J240Xxucy6DDIS+sCmROOIXolUVx4jvEhyenNhIpAZk/FT/bXA8cHYlY2081gU0Zc29
# 97uZMwlKdA0n6EUqbYHqIDRlJ9nldtuLLokamnESojEnph55swlR5EfgHaYtHw8IYpwMhQQcW9JKbdUcxf5DCEY4QFGSCQFKLP1y
# 8GTK7tkKO+xZCBupEX6BTu8PwCDVQiV12JemlTukIsYO+Lb/qFiRb9eSFlswMs7JSDQ/vvkecGDFVIpFAAO/9cwYpAyFDBkQ3MzE
# QUlpd1lDYCPbjiGIbJk8ttDvUTynOZee/bUDQ5d/etqZni9/abZb5Pqr1Uwy4dXFajV73Lvgrj6IMvjJl1fnGHcuWfeF7Hc4HCRO
# 86h4bEW/8PQI0Wdv/2p+vHsx/9PyH11D7y410S2R0BCyJZL0pAI08DplM08lSw+65fY54ZWTMYJK8jATJ+Lf10XVlUQO4gIIGEEo
# RdYBpOxdVVJadSi+HoBfrNO5od5QNuFWVcpgpGTd/uuQGsXoQDzTcOwFubCfzFCgMu6nFjrTmg/yogGxy0FVEVEn8rwkL/ceil8s
# PzN7G/czszkm0lrGHgvu8JBfH+N1GZiUHX9IwBsQeWjjoBxGDF1cmpf+69FRnOXyq9VstVoZVrDgNab5MIgYnhVJoPIF1JAgIVNs
# Cl1dCLPHrgBJRpHH4qY1ROqRwSnyOEeJOppUg2WlXM8nglr3lJVUfslVkLhloyRelpILKzAArSoDozAYJVN+vWXmFKFQT2vdJ6Ev
# bYKfw/631CuiIr4+Xv3tvI+C879/GiqXq5WUE4YioXLanZhvbARWmpC/akmgwX9NVe8P3cFc/AcEbAEiKKAfjpGnk5KefkkkdlQs
# XpRCKxLjeN3bodchiiuUUF2QHK2uA/+yixNzqfEoJQ4Wf3b3xgyQH3IMsd/V4uptsJptGNIbtivwlh/nUmU9lOiccNbro1FL1j0T
# 6Kl6Z4svkS579bNx6dG5elh0iUMWlD47rUngxp7Qk3Y/AIQ5d2ocdy7y6llv2AwsrcWgKbRazEX7smT3Bnkmqww2jI5QaAfZrBaL
# UNT5IBQJ4m8JkoEAGPhyhrLpeHiJYo5XX3Om3s1P4nHaPfvF4vlifvHVE2C8WJ3PYJfnsOfV72eyue+VqC8Jvtwd6lqGOXCUizjz
# O63rIn0jJcisp1FtwhT5FaBO7DkbOFfKcrztHtWh2Z4zLXG0GOqxO7R3RhSjnPZYmlSgK0BFSsX15xUR7lgbyeiZuVxNDC51QiQD
# /h4cNSTjctxn7q3EQcaMiXI5RMUYCK/lmJpVROp5lQy7jiSW86+uTY3IcddKZkpk2Ym5pUIlPdTNLExkyhGNBLjtIt+joow6fdFA
# TVa/rOjHMooqsRuECTh3KI+YwqOKYhXgUmCOqlkUk/oYuUkJAU9ihDlizpIIoI5Fx8L8J6JCGpKEX0Qk4ixDt3cgBpjhekgNmfeX
# mWxmk8wzm+pVVaSa0QkcVDdSwJVOhHgRLKWOsw/YlmopV65FVJLmh1ZJYvEXSaDJp8rFnvnJX9NDv9OTIBkNxcta23BIh2z4wu8H
# G+7ZatVaQbV+2kMzv+ALiUe/u/ueb4GdthDsgRHMrusNztwmC99qB9BuXTqe3WDuHQu8kNVcxpTNxroePvW/1I62s8FL9y7LNU2O
# 2AasgYOhnKeXK+Fjrpb10ADFCQ8vyeTZa0wYjD3tilvZMUXAnSaQHO/q2ir7Vxqe5vOx0zYD05ZeKUApk50p4UVRI9mUs4Fa5Km0
# 06bNBminVCy+yGkiR9DAKITm67H1kWOV6uHBhuOkrp80iJkAuHYxFiqsQuZuu2VhdNpClkqB9s7VgoRoPABKhukUese9Z/skihES
# JpByMq8qQ6TaVT/kcJDII3h6ypTM3KLcAkZekRSpyaHRHXt27srsU2rj1RI5R6viEBe7poE0WMD1yxz0yyHol9lAP/WRdv2bZ+gz
# 729/c2yp/Z9fHth++XCRv/z/z/DkZL/1OE9OYuAdtkD76mLSQEDGmd4IMATZA2yDB1wqvfByxb35HPqsR+/vzB8G7H8xLTs2Tdrn
# 2MtLX5NmyY6m9FFgjiLfYoVA1ql5cUXYTYo48tVU6DAULFliZG5KpAeJsJ3Tljc+DklZI3X56i0/ji1xxPLeskZBXreBKMZhmtwS
# Y63LIilAg0l5tFGmnQ0qRi9r+oAHo5xenAwRjO1LbcKdMPpEF2NYaiaXTT3rsDHNZgGPNzS6xlJe2dmJ0fAyCE76JGOGUXBMe+ya
# mhyP9zbBKc3PW5uDYp3JBUtVnQJgj2zU01WusrBjIayzs+djw6GyNeJbexd3Lhy69+Zbz3qXd6ATJtkVVdOVJ5dxL5+9nrYuuEOR
# C8NN4MmvwdzevBTs7aTQYqW6VnrLZesWKWMOenuEX8HKvqa/8g1Vfm/qB+keaYNhYNmmKkG+NQ/92IT7LUawCEXyqtzOFkcRvPPS
# b7dmB4OoLKJDhy5L2Xf2swHyuWkmVUf0tO5mYb69MNLF8PU7Jd6JaIgtAJkvhGFRhgibjwilby8ZTbH3TubkQ0ObKT4HIs+ySnmc
# XXAJ6j3zak6VvPJqtMf4wtfjdMNO7JjvRUP0pYsYwNhtkjGyE96I2IhzfecpIQSk1EbSeOB9bpTMtnHSI3wQrbA55tqLtb5qw+e5
# NsdRu5rtxXrZ11OYlMq2GloVpdukEyaR7mNEbS7nl9aB6JbPzFvE3NzXD03Om8Jq4+mEGVtb3LuU75BpKze5TEepAq1h1stD0UJ9
# gmmZUiVNTkdmj38rpGxe3XRJJQheFQWntysK7RGgtmJSPfZdsNjD6GSajUPkhuHaXi+01J2Tyzq9DkVRctAz9HR/+5ycJ6392aDY
# NzYh3MhwWu4syV75klbV01DZTvghF7SUy0LKFGjT6zUgJe7xMfu2d990hr6HKBEsT9Y3r1+/efXXb9YAajEAdNpV1yWyqeauDk1F
# cN27Yw8s4ob1ec0Dis0PIH8hTv1vgNOefe+sT/79gUyjyBZN3Ddgr43fwnG152XYic91Mu6D8dSKyB1v7UlqUwTMGJfiQ/Z5+RY1
# WX+9IMaz7DIw9Ta8epMZ2OTGVxIdaGnW/8MFR43TGTVK34vPbe/cfn4KUhUQrzDp+69zRlal/DU7xWphW5uv0DT+xv5KxQvgWruO
# yiAT4njw9tReEwnrTpMCkIvKgKWgmQQkoxrJ+hMRqhQpVOXqoSLRG88hFWv+ZSE1XriRneTGUvKucHP+NwWkwSFFyyqfJiyfoqu2
# feHE/1RBJJIJ+v/tkdhZnP0bUEsDBBQAAAAIAApijV20DMOTzAMAAMQIAAAIAAAAYXBwbHkucHmVVV1v4jgUfedXpN2HJCINn0Mp
# VR5SQDtoKVTAjLTqVJEdm+JtsLO20xaN9r/vdRKyZZTtdPpALef6+Nxzz/X97ayVKdnCjLcof7bSg94J3muwfSqktnZI7RKGPStF
# ulioDKdSxFQpWB9UQwqhg/Krfwf/Hdj1kXx8vu88uNdw8JAIRP4npGtC4h2NnwL74iJf2Bbj1jGg0SB0a+FEYAe7I0tSnUl+ZOWr
# Heo42DafLbuptHQSyiHQ9SmPBaGO28T2t7bdxK6/o6+EPVKlHTfHBD7xzjGsPJEQQPK0RFxthdy7o4YFf2lgcmuZkGsLB6kvKSIR
# PmiqHGDN6UtQHYFL8zMMyAYBfCogyq08r1FBvtpPJePasVFiYA8WStOEUWJ75j73+k3wfwCIKWqtD0rT/fSVweG71XLyZbyJFstN
# FN7dzWfTCQiRI1R0Cu3OgiLLGpCbcD2NbubLm+h2tr4NN+PPJUbThkV5vsBL/RfJNC1FgDQLLYE75STiSLNnagqVB++RfKIywOeS
# /p0xSR3bb8WQrBYyQhwlB81iFYEINEmgMjymtuszrjRKEmcvSJZQn74aGyrvOyOUa6YPngLnMcE9YyrQSqK98mLEBWcxSkb7TAMJ
# wf1q6x/3+hs/r9QAZxD1wsCDBT33pFBFsvejC+OjMuACbHwW2INOTHqD4ac2GVxtr4a9y/5wMBzE3T7t9rvb3lUPtbtkizu2JaSF
# 708RTgAfzgJwJbfr6mnUn06iRbiZfYWimMoci2K7FdOyDfAxqwLY9A2uAZ18AWOMw800mi3Wm3A+j27D1R/TVQl4BGvmpJoFVuNY
# VynqKmqXdfQPItMZpj7OkieQVmWS2ud1tE5U9mORgfdLPc6CTq5Zrj00WZqgGO58/xLv3MO27XVcU5t2p9sfDtuDIf6EB9sOafcv
# ewMcXxJMaGdL4i7pdEh3235Pcmif1fJrOP+Y6IjHO2GUAK+KF0qC7xVbBc2aezffMEwbP+RdHDZ51/CpeISL8efl6kcmRxaVTgWY
# V8ekVrd3eIKajeJZtLcZj00fqapji+aOEvjx/1KA8+GG8E6eh+oKLUQC8GifIvb45qLSdH56gEs+XFmvPOY24DkGlRJPydhY774u
# mfrnp8jr5zGu9wuY8FDqDwEfAw06EbFqjVfTcAMOCBfh/M/NbLyG/t1M5/PZ79PFeOrvYVbYP49xH06mGShjhplTjuUWqOSeDLaj
# WVN4e5nSsHPSu6dTEF6yGguPw8VkNjEPzngJVNaz5QIGCdxcgNPklyfam7OKjk6nEEzefwFQSwMEFAAAAAgACmKNXSEoocT3AgAA
# zgQAAA0AAABjb250cmFjdC5qc29ulVRNb+M2EL33VxA62wlJURK1e3KNIDHgzbZbo8AiCAxyOLK1kUmBkpwsFv3vHcpJs0VPvehj
# OPPmvZkn/cjAnHrTHnz2IbtbL9dfbla7z1+Wm/vdzXbJucgW2Rnj0IaUIK/4FafIAKFHeodw6iMe0Q/tGZk3Y7p9DdNussjgaLzH
# bhmePUZmvOm+jy0MVB6xD1T9p+lM5MX1MZxwCehHjHRozZCgCweYa8d1k3PV5LoxUBgOvMZalcI1vKpACK6o4slTiy21/vVSqmoh
# SweFKitpS2V1yY1SvCnAopOqkUaXiBVS6WkaiXTwQ/bhIWsmD/PLNUQ0Y4j7i6J9R5erb4n5f1P+0bVvSUDXtQf08H+zRxzGS8kY
# Qkfprzv5qbDvYyAW/XdKcgGG69dN7Vf3q+3X3Wb9x37e2XZze3O/vrk6uexxkXUBntAlcZct7DCephd2247sTTrh3dEC2HpewOsS
# KYgv7TC2/sD6yXbtcEyPxjv2eTWNRzq/AN59Wq1Z8OxbsGzmekFsIg5HFnGMLZ5NRxEfmI3hecC4YOfWbX5fvFuC9clhw5hmsWB9
# oLn4w4J5fGbDZAeIbT+PccEGOKKbOmocItusPr2rILFIuAmCLHArWPJm8CRqZp3GfYhzKmval3Eigh/ZrWT4YmBkyXQLltZATdJ0
# Ip7CiHQzzhp4Sp3J8o4doAuTo3iHVPLxzfNpOdQ8smTteGn5Ls8AYD8aosYG7A3RSAMOndu2Hs2BCD88ZL+J5Vm8fl8CaiycReWq
# sgGpXe5kUWuneWNVWUrytyqsk5qOQHHkutJFCbVSFc/zJqdpvAGKGbCQvEGbc5RW1ChqXRa1q3LZaG1LrHgFVgijXC2gzHVVNNZV
# XDhIQQ0gfwKUM6AqpSVa1jag6kaCgkIKyyUI7axAamBlJVSt6qJGKWVtKyOFyisi6MpC/wsw/WRqaRWvXZ4XVpOeXORF+vA5Bws6
# r3QunTJWKydcmVvgTcVdqXMlCtVoW6vs8fGvX/4GUEsDBBQAAAAIAApijV3ji356/BYAANo/AAAQAAAAbmF0aXZlX3ZlcmlmeS5w
# ebVbbXPbtrL+7l/Bth9AxhT9kjQ9Qw3PXEVWE506lq8sp7dHR8OhSEhiQpEySclWM/7vd3cB8E2Um9zpdWZikgAWi8W+PLuAf/rh
# bJulZ/MwPuPxTtvs81USvz758ccfb+GBd7Iw4FoU7ri242m4CH0vD5NY24Welq+4xp/CLA/jpZblXs4jnmXax/6txuNgk4Rxbp3c
# ZzzT3ifJMuLaqLfNV9qceylPNaAb52G+17wo5V4Av32fb3IeaPO9FvBNlOzh+UOy5lofesKILNmmPrdO+imnsV6UaUBKC2NtkyY+
# zr3m6yTda0kc7btanGjzNHnMeGpqefKFx1qULDMtAUrcT3muLUJg2MK1noTrTZLmWgCLyEOY0su0IDe1Jc83XpaZ2srLVlE4h4e1
# 55va5yyJTS2Bho2Xi4ZsO5dcwPMe/kM6prZNI2i2Uv6w5VlevPM0TYCt7TYMThZpstb+BGGH8SLRJCf/hvchvJ/cj68dtsrzTWaf
# wVZ1fFh66kUXnRWIht542gn8yEstP0q2wWIb+7hFmRXz/Aw7CfF99Ddna3/DTm7Ho38N+hMg2iTATnr9/uj+Btru+5fjT1/y/S8X
# 528u7pe/pefnk19Gtz12Mrp1GEjPy5PU2ifbfDvn1nwbfbF4nG1Tzk5OAr7QfC9OYlCWSH8ybJD1No1JaFawXW8y/cnMYJHuF77P
# nEm65WbGN16KNDNHZyb8s5lhCoqul/lh6PwK280NIg5dM+6mG19PvUfTT2AFce7m+w03w8CwTzT4CRcay/lTfsZ30NjJcmB5zVBX
# qv1FX/wBmnnmTGddePK/cHouGhegMxGOhfmsgPtJwHW2zRedfzDDyjZRmEdhzDPdOJ0yNiuJSkYiC6wDyD+G+UpnoGMerM6mGS1v
# swFj0aPpz/bMioDNcKMbRo0Cj4BGnOTAghcHgtP6HGIBxLYiSMKOEi/IdPafmFmfwRx1GmoYRlettqCS8mwDOsPh4xMt94nMStDE
# NYRZGMMqYp/D5gWhnxvEzJMFJqKzMGCG44RBSRCXzWO9oGv84FzYqRdmXPvkRVs+QAPQGTgLdzy4ux3d3A3c4ZU7GrukgawUQeoU
# RKbnYgIOqmCnTmWNsDGG2ve05OkH4On7Z0XdIQMlfUmPEbjtu4PxeDSWo4DLbZQ7cnbxxsyvzyVf9EkylxElUIN24pPR6LpGvb4F
# VVKgM1sfDIwHfaHZYDm0QcruROdpS0chzTDn6/q+V8lLc2HmdGYgF3LH0Xpwz8nIFCGx50Tvhf2mtfVHN5PBzcS9638YfOwVIiwd
# hdhXogXbPpXzGMK9ZOEy5oGePMbg3MMgM8GTmNLHumHg3ID3lI6g8rV8xCDAVn4HQhSPOuwU/bCF/73RDWvFn06ERe2RCecrbCb6
# 5AkseRhkzIYJn7sQ+jYOjNfRz1v4n268ujg/PzdO357jD9GYJ8EeCBCjzBb8smTDUwqjzB7dmkyyNQyYXXJoMjk9s+WDyWDGELam
# lzMbHp9pApSEh5vqYGQCn/+oz/c5hDWMKrASHSRjmKU7RoYM8NXkwwxTxjUrW3mXP7+ltQfhEljQazvy9duZBP+TJjsvYvbXBsMm
# K5hldvH4/Cy3lEeLnCYW+5bMP4PgUBXA0UM4uLTOISyAUdvMm/vMVBYG0ygVtadfhV7aQltM8ctmX3/0k/Um4oAufrTBCvgze549
# CwHOnUpcgklL4XQh8nMIxWW4mdPyIgmCznAgTILsgCUgH3ISZmNQE/QPiTAKSTaAlSzzlvw/MUUEjZ3OT+fgq/8TS8broeuv5snT
# vf1XnD6mSbxkRlfYZY84g2Zpm9SqDa8KJCatkj/ha8WMER1xWy4M2NM5OoKjTlWImQzpm7ZT+UZanFnZXbVl9aVWtg8mqej20b06
# sn4u1vZ/XnzFZwsNRmt32IK9evumC2boMI8en5ya+5oyf+XFMY/cuZeFvuu9ZjPyZ2wRPqGFdKTBdcCpXAD33+lTnqaVt1nFZKFB
# Pc9qzgUaCisGz1u2zJ6VTZCzQT0EAO5Kj9EYVhr7zPy7fRMgmBR9L7vpTYafBi6Kv389xIAC8HYy6sNO9G6u3A8fe3331+H/TO5B
# M93b3t0dbOsJYF3IFfpRiGZIW4UOyHXDOMxdV0dPZNj4v0Vpg0OPwD29gV8Q7855MbRoE0Ol0ywzAstfcf+LC2h5s831KVsSUkd1
# hIQIftFiOqh5WdYhSiCzLA9AI50KlavBp5v762sTnYOAzRh2gKrz+hxwqMCOBVNy04knE9IOk/SmEhnxZwWpFwfQ/ZVhbpak4Z9S
# idg7kaax01IQJuuRcaDNNkwL0p0WjwXb0rlNkzzxk6jzCeYRpC/PL3/unL/uXL5lz1XAiAwCyiGsi3zakrspk4ClgyGYzZxDy64A
# 2QennnNZYykIlAG6WpJBdT56R0ypHddFKSf521xzkFbgsPeDCWsnxW5Hd1UY+xO0AXcBmJKfa8lC5cEk2Qx+aQkk1Km2SjJA8cUw
# oas3yViO1BuL+zCZ3Kq2D4DII54a9eRA6ILo4daU4pVnvnr1pdBX5L0YiT62RgaTl0Y2C3lfGAUuuB5wQXrJo2HhJwCpD4WCXr45
# N9BzpoeJC0B3AM1YA9BfA4C6fEP/nV4YXR/RtJS4QJ01PTAZMw6oqbwD8oF/Vsj9VRJwPfw4nLSQUxAa88y8aJVBoZrL00ZUAkT7
# fNjJBZPCsGGhahmGRul/TfaSvF6jfz++JkLmRIiUXo6mD+PeDaxsDEtq0EdtUKUX6a5K24FVusLbKT0pKg+Pj4/Wkso43ibM0PWf
# Jei9Ls92r8+2EBOweAHB6ak1K6NVrb0wcmT6QC+0g8pvwZBH0CKj6hDQEVQHuKIGhcGZEPx/MeoCGQs1twjj/Wj0/nrgfhqMh78O
# B1cu5BrDa9j2/74fjgdX1SxTbDTRKQQFjiASplKEV9NLlxl5EPMxhexE1iVKIYrgcOpcdCHjqOYYuOmi0ThlLTnH1P5HmT7LGN+G
# lxB2C/eDODdJouwM+cQw4qXeOkMIFXtrRMFBGu64W0IDCDjpcruG3adeFcxQrg+7QCv+jzL++vz8/FzzCsIW6moCyknhxWjqcBM3
# NUsjNQBF1vEGMA6VFnBnScQvheJvY4YYopoBKkjx+clpVJJyrB9VFVAqXykoSGuLFxTPk0qSFSI3VADD+ExKKoGt0tSnIyY7uh2M
# AcyMbkA7+4Ph7cQd3nzqXQ9blJQQHRGdidwJlBZc3jaWaki1WNAeABTJNs4HTxtwypgtyPIeJGJYj+IBgr0gt1TV04qTRx3e8Rnr
# kdY29w0rzJJFkq69HCE1QBGqmiIaNxnW/cQTTrmFrwqQCYPriwXdTXrjCVjbc2FYmbfjesVoNg5wfwZqm4PCdqqVZovCe/fB2VgY
# gdxsuwBYrDMrX2/A3TxYpCIuoo9qJkAiMMMYPZ1z2VZJxLGQ10eez/VNiZqiZKm/ygxb4MtXmbmIttmK0FbZiTwy6G2B9EiLGzUa
# bpZbLIplolu1GCi2HuxS+il46o8HvQnkTgxCAwEJzGhxmOuiVbtuwQUYIzmoZFM6pYpMyVYFfwDVKx0PjHRAv1CjyUZRBGof7296
# n8Bj9t5dDxg4QVOtHCyvARrElhb5WQlgHAG0wVhFBPCtIv4YXZEj1ZG+Tv0K7HVYlMCflSMXVRSjpbZniBgihNVfGexujroLeilL
# 1ey5SOtXU2UgmBc5TmEc8sH9OLz72Jv0P5TgkrSqGPZJBaOZU6fVlf3UOisdUY+6FVGRhLzNwWLgmzcPozAPwdYKluGr8Dde7EX7
# PPSzIQaXCIQDGqcANrpTCBcQMEjrikGiinUFIsfoPESPhaFAOS2Rbct97/due++G18PJH2jKd2jFh+IACz1gXB0JFBxCe+6BSlVX
# kbeLXrILrTu5lFmxlK4k41C7cn9K0l6ww1Q+48G4KNX1kT5QQDgoB0PHHaiWN4942S9jM0PRke6tdWjh+rA77WC3aing63rXo/cF
# 1GBmK82KCzX/mnlTbho5gawSCcBTO03PrY6MdNZbg8b53tl1krm9eInncuBOqDeaYRw40L8jPX3Ao9zTA2+fOa9JEGnuQJeW5stf
# Kkq73jjKAR1sfljRSrRDInoFszObUBC+QjCBWcqP8IIlmyW/gqmY/dpkO7Cf5DpchxClLi7BcOmDU4PK4HKBkzqsSB34VNERCF2Q
# fweqMi9fqaDdVYHbme6o/L3DEC17IPGdqrFTeEPLggWrLIoHLsrFTeag1zu0b8ni2nvSFWUs5TiRt54HHsR+BSjkiE8hf8wEmD03
# pmLFaBK0LklARIEYA5y+q/Z5gV/VyTBMigo1+Ui1E9WbMCMz+8ogAGO1SIiOnkn7AJxDUk9IQUq1/ILKvJ1DIn6/Ibw/UnKwpajb
# W2GbJcdCy200M/kF2hbbKPodInfyWGlWwoD2LZEbxIBjBQ7ry7Zi2uM9YDiEBNg6xQwoWzEsANewpxMb8X7Y03humPzV4KY/oEpT
# 7z28jz7e9sbDu9ENq1S1WsRtGM0YAJFqH4WQ+R83KsyQ0ZhAr+kgHIJaMaoG/vFwDxpDLDCtw5irQipo5ZhsAnr9fP4MBqXGO0K7
# Kod55VmQXkwi0gHj4HxLjsKTmuYpUdiignkSJM3DVUQ25oZOZw/drUWkdeMgeSji2sMWC5RknkrzKZboiLnpiyYngR5+EvvbNAXf
# BBt6WI6oe22cXp6oflXfmE3slph3k3LiIUMkStO527iING6SuniBQrYAS2Ua+4weCDBCvOXfsji1FWp9uDz17e9fiaJcXcxRjh+c
# BtXn79kt+6Hi2Bx6+k55IIXK68xRL006UgvWsIgVmDuOK8PTzMFQBGrzWOQG4OGdC6MlGl5ARK13gpRiWgS1mVOnXOMDbUDtxoNR
# M4VQ3DOAqK2fm+j6sK9hvm2oqjxtPuotSvwFoSrdf18UxiEIPG2cexra4enb2bPRlKRg4VDvcBVpeYxcRuLDrvizq2pOWugrq2SV
# 6VQ9YkxKIGRSUJB+OyfFLD0RdUBHBCuR1UNIUgGiU1VExM0V8dc+3k+i7Tr+IEciodlLYaMlTDQCZ3EloPyGcsdUqg8pTtGh/IIU
# RDwuZChC8nP3qFXvJB69HY9+HWK6tqvKclcRITyTjOipnHRG5QrWUjZp3eIHFGFFQexv8TcPrfsrE38XVbnhberIpR40sfxwNAGh
# O0lF7lGFg2EGSfrSmVIZpTzYl5pBQQ8HY8gGRw2IVOAxKkZO2edkjpcAZtXrLwoeUrzEHuTlFwBfAjrdSdCjpQAbP4tCjFF4bxF4
# 1U2OPWDK9Ucw3SXiU1GnIKbykimRCRBHOaaYmCMdrMSQg2fN1BWPuEIvegek+sXqnOZym+gE5pJSq6sC6dvgyfNz1a79kWwnIH5N
# pDL4pXc71EAkIoWx8XKXJq8jyTGGVNx/QaeUL8Fny/raEs8V0Lo0JUJNLDMzSXgC5xEuEUiThtHFP5gw08BZY03O0gbqliKVGzQ8
# FdRkIAksduDYYB+sLA/C2AozL8c6Be1XGOPpHUMZw6LAzD4N8NiGFI+fpXyb4X1IEEa0x7uR8FZN3rQtyQfUMy1vTVavNwre1Amq
# BmmDrZXlcQhZck52aI6YYtTSIvXzU3Ppw95Huh1paZMV5PzKJWV0mVPexOzwOE2iCBIKoNtyu9JbILvi9iduPX/Cw7gwL3i38KhL
# HHbS3mAyD5oNySCee+FAcQHTOuD34NSpUF8aUNw87LBTWs/Ufn05O2UdVd3BerDzDeeughzCZllpwEdx/sqUr4eHTkfNeyoe8BPQ
# RjOGb/Im5YtHteUBbddfLJuHI11QUTx2aV0z5oCLpUwY6bAftEBqCRZKVFtZSjEapRTVo6iDoRopWdmoNSURuXe/8X3LMRj+IKvQ
# /aCtWUS08cZs27kcFcDL+ihecQDlpuQXozleBvjBefumXQFQM5BheSPXkr/R/dQUvGo/mv72jbbiT5q/guQIPG8KjmMeefEXtNvs
# S7gx0MRa51NncIPRr+LYDQQzT7w0wIpbmm43uUH8MNaqxLLUhes6vPIAu/D6knZIrduBdR8TrF6WkU30PeKpfnlF8NLqAkDw6Era
# rUoEBVEd7+UQfDZgFLNqdlb9aYWnyombb1qSqYKJIHNkR0ILb2ZdKlm33eNr3w8l2KON+JMqNDC6pUq3PKKj4n33yGJLkCIiK97u
# K9FXrRYic+e0BBPPKnSN3rmDm7v7McCuKVZp6uG4ir6Msm5TITQ7vur2Iv2LcviupRYgzENXmbp1LFakqhKwMlsdARyu3b2/Kauf
# SFt1NRkEBAjQoPG0IxrlTfuutoD1rzSMOnOYHSQTRQhMjwujAUyqP+ifQH0OzQgRrJQIwIJecUXJYaPfbwZj97fBH7VzjkP8+9Jo
# umIkQnPv2r0ZTdz3w0+DG/b3A1fJxSKMvxvAZZzHdOEdTI7jUQzM6a9cug1DSLGWgn4u0SbiqGbiBnScz00Vb2Io6IRUyont1rJB
# 2W55QaDDU31zIaoeTXFJUBIQYn5LyJzZnwUqbuar8SJp3OSF9Ha/MRvD6L1PkI5yt88yJ6QvePWCGQeVjbTtVovgy0krRq5kBhLt
# Ij/qvXrcIHu0XmyRbe2276+SjMdUelYguVJ5Tm09pdoELWFmwktlSTM6z/OCv5S1qEA2JSbmo+oxMaG+R7J2/9xusLQiLzjuyh4c
# bK9YAArN2m7oHONr6bigV+T62c4tMmx2nCnx/S6nIqlqolqIFI3sMYgrQ0vBqS0TGlL2qEqzkf4/HFTN06K2/TAtX2aVcsXDVJYh
# qOQhzkVFrUo84uE74IqSSvnW1PyGyKVh6sWtU+EK5N3TC5BcvcFP1vMQgjS2vRDh8SeoHUkh4invDrRIuqiesX/DrKfn5/b5OR5T
# eZm6gPDNR1rE6oulc3/VprmNkljQLIfhh2WabDfv9syWJUq3ptyX5+cvyLtUc3/1suzw50+HOlYUHiJNGNTOpv6cCoZkCUCe94Tr
# DYwRiYxRvUJJKFN2euThcgVK28/TW5lP38dh3hjRDv1qC5KuC1i9k6DG+bMEON1K+3ti9fcwX71L8tVHtAI/k56O1mZUe48F1Cqk
# IF6rsap8xKxhniSRIkNQpNef3Pfwelev/4GZ5N1RQZgZQKKH/eRhgJSgWbJxJAnA4C8YVKtzpANwA3mOXsVI7dijSaCoB8n6Buwa
# 4i5Z9cJD/72LOA3AcgsWOcIOL0+7jnIkAQTd2inAINKrH2i/u7/+TUivPhe9FiVW4WzwBl8pO3WsCZnwWj88OlXNLlUfS50+KBwa
# 3TihTkcIyVZX3EGBZb5IS35Ss98WTY76VOQGgJP3lXY5T3HLwM+3XjRGHQQX4VWudZR6WcgC4TPhPPRIu0rdsMlqC54T9SYaeLD2
# lmB3QFLssFGkmPXP/3Qq39pmL9YbRb3ibgL2oesSdx4epuKq1RKbRcZSOeVB6aQ3fj+YDK7opBSsU5poeS2zP4JHPEId4wXNmzu6
# U612h5ZRsXxxvbpJuqAlSN8Obq6GN+/rhGojZZ3cvepNeoTbi9ylgrTDbCWC9sFti5fuybXdD6ndiBsP7u6vJ8UNkPJwo2C1vCWi
# Ppmg9h1Qx0qT1E9xEQ9FFGky1JXiOrg9eH4okgvq8xeJ5rHN7fX7g9tJDw/C312P+r9VBCgyxpmj8sD/F8G2zG/W5zfLIpG8fl/9
# g/QzWTiq/v1DUR2mYrIX5TwVaTFWe4s/PscQJP7AXFtA3qp5ItPGAr+6HndxchLin5aIq3tgvq6LlzVdlxV/pozVZi9d7qYXeNsJ
# S47iD+GYXf5J3Enh/rE3fwpzne58yr8+t27ht14hZIBT/l9QSwMEFAAAAAgACmKNXXl1Lr53AQAAPQIAAA0AAABtYW5pZmVzdC5q
# c29ujZFNq5pBDEb/ysV1kfnIJJnuRKQIYuHWTVeSySQXi30Vfbkgpf+946Xdd5+cJznPr8X6dbM6fH09rvar3ffDdv3tuN0fNrvd
# 9stmv94sf/bF55cFO1DvkD0ze47UQoo5REGtqL0VUJfEOSN1ztCClZi5IiBUC0HD4tPLQq7X82N5fTx5OVlysNA6dEzQFGupZjWn
# GHrD3HrBhLkkr56wRuIKHAhBMHCM8uTpZZpvovPyx/0yPaElcCU2F448LgyUzMBEubtVjJScrJmgMBGFxmAqreYA1R0r2Af0ZjJf
# bkeZ5PyYT3o/nqbZzufTm01qI+rjeqIKpVXtHlQYS2YjzTVC5CBaMtXWHYaAzMONx+6oacggKbGW+B9Bs93nv2njIelkhoIevIAU
# HbpjtTx8xCFYS40h0/gyaEPoxIxg5Fp64gjPtEnm07sd3+128n8dkEImh9jG5qhVh9bRHTHSE8fFJaLVmDBowkRhzBYpBVpSqMl5
# 8fsPUEsBAhQDFAAAAAgACmKNXYjEHnfIKAAAgHoAACEAAAAAAAAAAAAAAIABAAAAAGNyZWF0b3JfYW5hbHl0aWNzX2ludGVsbGln
# ZW5jZS5qc1BLAQIUAxQAAAAIAApijV0u5zXA6hEAAPM1AAAmAAAAAAAAAAAAAACAAQcpAABjcmVhdG9yX2FuYWx5dGljc19pbnRl
# bGxpZ2VuY2UudGVzdC5qc1BLAQIUAxQAAAAIAApijV0RSd28ng8AAFkkAAAhAAAAAAAAAAAAAACAATU7AABDUkVBVE9SX0FOQUxZ
# VElDU19JTlRFTExJR0VOQ0UubWRQSwECFAMUAAAACAAKYo1dtAzDk8wDAADECAAACAAAAAAAAAAAAAAAgAESSwAAYXBwbHkucHlQ
# SwECFAMUAAAACAAKYo1dISihxPcCAADOBAAADQAAAAAAAAAAAAAAgAEETwAAY29udHJhY3QuanNvblBLAQIUAxQAAAAIAApijV3j
# i356/BYAANo/AAAQAAAAAAAAAAAAAACAASZSAABuYXRpdmVfdmVyaWZ5LnB5UEsBAhQDFAAAAAgACmKNXXl1Lr53AQAAPQIAAA0A
# AAAAAAAAAAAAAIABUGkAAG1hbmlmZXN0Lmpzb25QSwUGAAAAAAcABwDcAQAA8moAAAAA
# === HC_PAYLOAD_END ===
