#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
CAMPAIGN=HC-CREATOR-INTEL-001
VERSION=2.0.1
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
z=zipfile.ZipFile(io.BytesIO(raw)); allowed={'creator_analytics_intelligence.js','creator_analytics_intelligence.test.js','CREATOR_ANALYTICS_INTELLIGENCE.md','apply.py','contract.json','native_verify.py','verify_census.py','HC-CREATOR-INTEL-001-v2.0.0.sh','manifest.json'}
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
# Pin the protocol: Node defaults differ by release/terminal. Never parse presentation defaults.
node --version | tee "$RUN/node-version.txt"
if ! node --test --test-reporter=tap --test-reporter-destination=stdout "$PAYLOAD/creator_analytics_intelligence.test.js" | tee "$RUN/component-tests.log"; then
 block COMPONENT_TEST_EXECUTION_FAILED
fi
census_rc=0
python3 "$PAYLOAD/verify_census.py" "$RUN/component-tests.log" > "$RUN/component-census.json" || census_rc=$?
if ((census_rc==2)); then
 log 'Explicit TAP output missing; recovering with direct reporter file (same protected tests, no weakening)'
 if ! node --test --test-reporter=tap --test-reporter-destination="$RUN/component-tests-direct.tap" "$PAYLOAD/creator_analytics_intelligence.test.js"; then block COMPONENT_TEST_EXECUTION_FAILED_DIRECT; fi
 cat "$RUN/component-tests-direct.tap"
 python3 "$PAYLOAD/verify_census.py" "$RUN/component-tests-direct.tap" > "$RUN/component-census.json" || block REQUIRED_TEST_CENSUS_MISMATCH_DIRECT
 CENSUS_LOG="$RUN/component-tests-direct.tap"
elif ((census_rc!=0)); then block REQUIRED_TEST_CENSUS_MISMATCH
else CENSUS_LOG="$RUN/component-tests.log"; fi
python3 "$PAYLOAD/verify_census.py" "$CENSUS_LOG" --selftest | tee "$RUN/census-negative-controls.log"
# Exercise actual Node skip semantics, rather than merely editing a transcript.
mkdir "$RUN/skip-fixture"
cp "$PAYLOAD/creator_analytics_intelligence.js" "$RUN/skip-fixture/"
python3 - "$PAYLOAD/creator_analytics_intelligence.test.js" "$RUN/skip-fixture/creator_analytics_intelligence.test.js" <<'PY_SKIP'
import pathlib,sys
s=pathlib.Path(sys.argv[1]).read_bytes(); assert s.count(b"test('CSV handles BOM,")==1
pathlib.Path(sys.argv[2]).write_bytes(s.replace(b"test('CSV handles BOM,",b"test.skip('CSV handles BOM,",1))
PY_SKIP
node --test --test-reporter=tap --test-reporter-destination=stdout "$RUN/skip-fixture/creator_analytics_intelligence.test.js" > "$RUN/census-real-skip.tap" || block CENSUS_SKIP_FIXTURE_EXECUTION_FAILED
if python3 "$PAYLOAD/verify_census.py" "$RUN/census-real-skip.tap" > "$RUN/census-real-skip.out" 2>&1; then block CENSUS_ACCEPTED_REAL_SKIP; fi
[[ $(cat "$RUN/census-real-skip.out") == REQUIRED_TEST_FAILED_SKIPPED_OR_TODO ]] || block CENSUS_REAL_SKIP_WRONG_REJECTION
log 'CENSUS_REAL_SKIP_REJECTED; exact 17 required test identities verified'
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
# Prior field failure is fixed, not erased. Preserve its existing receipt and log if present.
for oldrun in "$ROOT"/runs/v2.0.0-20261213T123055Z-*; do
 if [[ -d $oldrun && -f $oldrun/result.txt ]]; then
   cp -- "$oldrun/result.txt" "$RUN/predecessor-v2.0.0-result.txt"
   if [[ -f $oldrun/component-tests.log ]]; then cp -- "$oldrun/component-tests.log" "$RUN/predecessor-v2.0.0-component-tests.log"; fi
   log 'Recovered predecessor run receipt; no change to predecessor directory'
   break
 fi
done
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
python3 - "$PAYLOAD/contract.json" "$DIR" "$ROOT" "$RUN" "$PAYLOAD" <<'PY'
import hashlib,json,pathlib,os,sys
contract=json.loads(pathlib.Path(sys.argv[1]).read_text()); out=pathlib.Path(sys.argv[2]); root=pathlib.Path(sys.argv[3]); run=pathlib.Path(sys.argv[4]); dirs=[pathlib.Path(sys.argv[5]),pathlib.Path.home()/'storage/downloads',pathlib.Path('/sdcard/Download'),root]; evidence=[]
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
while IFS= read -r path; do
 if [[ -n $path && -f $path ]]; then git add -- "$path"; fi
done < <(python3 - "$RUN/historical-lineage.json" "$DIR" "$CAMPAIGN" <<'PY'
import json,sys
for v in json.load(open(sys.argv[1])):
 if v['state']=='exact_bytes_recovered':print(sys.argv[2]+'/'+sys.argv[3]+'-'+v['version']+'.sh')
PY
)
# The exact failed v2.0.0 is mandatory: it is embedded, not a guessed reconstruction.
PREDECESSOR="$DIR/$CAMPAIGN-v2.0.0.sh"
[[ -f $PREDECESSOR && $(sha256sum "$PREDECESSOR"|cut -d' ' -f1) == 155f5a9120dad4692837132f0a48bfee3244dd72a93afb7b46ba466cedd3a9bd ]] || block PREDECESSOR_LINEAGE_MISMATCH
[[ $(git show ":$PREDECESSOR"|sha256sum|cut -d' ' -f1) == 155f5a9120dad4692837132f0a48bfee3244dd72a93afb7b46ba466cedd3a9bd ]] || block PREDECESSOR_STAGED_HASH_MISMATCH
[[ $(git show ":$CURRENT" | sha256sum | cut -d' ' -f1) == "$HASH" ]] || block STAGED_SCRIPT_HASH_MISMATCH
if ! git diff --cached --quiet; then git commit -m "$CAMPAIGN v$VERSION immutable executable lineage"; fi
LINEAGE=$(git rev-parse HEAD); log "lineage_commit=$LINEAGE"
# Publish immutable lineage branch before the product mutation; no main mutation until tests.
LINEAGE_REF="refs/heads/campaign/hc-creator-intel-001-v2.0.1-lineage"
REMOTE_LINEAGE=$(GIT_TERMINAL_PROMPT=0 git ls-remote origin "$LINEAGE_REF" | awk '{print $1}')
if [[ -z $REMOTE_LINEAGE ]]; then
 if ! GIT_TERMINAL_PROMPT=0 timeout 180 git push origin "HEAD:$LINEAGE_REF"; then log 'Lineage push uncertain; reconciling remote'; fi
 REMOTE_LINEAGE=$(GIT_TERMINAL_PROMPT=0 git ls-remote origin "$LINEAGE_REF" | awk '{print $1}')
fi
[[ -n $REMOTE_LINEAGE ]] || block LINEAGE_REMOTE_UNVERIFIED
GIT_TERMINAL_PROMPT=0 timeout 180 git fetch -q origin "$LINEAGE_REF"
[[ $(git show "FETCH_HEAD:$CURRENT" | sha256sum | cut -d' ' -f1) == "$HASH" ]] || block REMOTE_LINEAGE_HASH_MISMATCH
[[ $(git show "FETCH_HEAD:$PREDECESSOR"|sha256sum|cut -d' ' -f1) == 155f5a9120dad4692837132f0a48bfee3244dd72a93afb7b46ba466cedd3a9bd ]] || block REMOTE_PREDECESSOR_HASH_MISMATCH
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
node --test --test-reporter=tap --test-reporter-destination=stdout functions/creator*.test.js | tee "$RUN/g2-creator-tests.log"
# Independently census the actual integrated product module, not the extracted payload alone.
node --test --test-reporter=tap --test-reporter-destination=stdout functions/creator_analytics_intelligence.test.js | tee "$RUN/g2-integrated-component.tap"
python3 "$PAYLOAD/verify_census.py" "$RUN/g2-integrated-component.tap" > "$RUN/g2-integrated-census.json" || block G2_INTEGRATED_CENSUS_MISMATCH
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
# UEsDBBQAAAAIADBkjV2z72JAwCgAAIB6AAAhAAAAY3JlYXRvcl9hbmFseXRpY3NfaW50ZWxsaWdlbmNlLmpzrX1rV9tI0vD351co
# e/YgaxECksy8M3KEj2OcxLsEswYyzzwM65UlGSvYkiPJXMb4v7916W61fINkN+cES32trq6uW1e3zFkeGXmRxUFh1v8nSJO8MOZB
# FvlF9MnPR7Z4nPiBXcSTOLk594dR+9vMH9uZn4Tp5PKyc7zwsujbLM6impmkYeQG2eO0SE1LNtjrdi88c1QU09zd339MZ8VsEGXR
# NM0KaNG5SdObceRP49wJ0sn+3aFpG83T5snvF53W+Uo9P/HHj0Uc5Cv1Xu9zmznUP25eNMuq9/f3y6VFa/t3b9S4v7R7553uqWe+
# dg6cQ7NucPII8ODl3lGJlZqZj/zXP/1sWs5sGkJiLbecML6J8qJmjqKHcuRDPx57tQCQYueFX8xy7+3BgeUddQdfo6Bw/DyPb5Ja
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
# 6NBC4qphkRj4XfzuNfzZ3ZXC7UHwDcAw8wxA5DcC7BxozD0E1okLFJttlOh28Z3Xr9SjcLPUe7gCoK4bDaBoXERVnQJLWM8h67z1
# qf25KeYfxsS0irOLtevYr/fg4M+ZBIa6whRJmlCtXs4q5lQmFLHjgDSmQT0L0Em3eybAoYp+GHLF+uK5mtrCWyxPo7LGat9Y3/v2
# 9CQA/vaq1Kuenqo4/AYKoFCoANNY2cnTSVS7JT0qDnN0D6JIQRGD5noSiidlOZq6+WcKBytWAy6K5ZSPRTbVgbXygIqX8NrBo9C5
# PsWoDAFTH7fYCoS+/CWVbAt+yw3Ws2av+bl90e6Zllq+TIkwJPffwsb0vL/OlZhf/HtRZx1/6qgR21NHjJgVq6kjhq2Qq1I0ktgC
# IgDVQwBR+nZ67WNaxiWKPKm8s7Ze0/MaDbA9LfsQaOeA+Y9TorPCglYaKcth/cMD/idRoy9ZhUKbtfOlJfeAOupsknxiDQAt0eUC
# uK5wwb5soirLU4iqFBSppY5IDw+8o8DByBeCDIsJrgmDl8wJU4GEgdUAaFqRpycdNKbxDGh8iaPAgLKyUa3+D4+G2ZjqWqTG4QO3
# HuOkdIfsDauYkFDk3UEjmY3H7hVQrhwgNkTYAOizKygEiL52cK3VKvo77t9RWYa/AQwgj7K7KOxjKqhPSUpPfa4ThRxOAbItCtE6
# zDDAYa4WgqsvCrEkXLU4FrZs/RhAdxF+G7e38qJbplNywwEFYO/QatDI7Gma5/FgHH0GE6gH0Oggg56jk7/NfjO3pNAMF150pyn8
# HKY0tSnMw5XWqC1DZk5TNEM+x9BnciOicbLISNLC+DPK0rpB0TwFGDWsVtrGNIvv/ODRyGdT6fPjACkghXE8iYsc7IhH0mgfHUMO
# libQCFNqOaKgEzBMjJtxOvDHFGkzxn0RaM8x0SaR0wYLECeBpCW62wVHt0nZJ3OMnipmjNiZ/yeOvIbhNLZvD6QwBp1FbNxfYZYj
# 3liYTrdJql73Q+ekDSbiP067v50qylR+XVtzeaJA/7bwptiq3g2a8yIswNzZqb0SGpxvIdnkv8XFqGbuHRyayEVE3mAlb9vC+9w9
# vfjUf9+9PD1u9n5XQAoR5LHS8E24B3JL/LIGUCaTOsM1ydBHTfnqSsYq0IDEHtC1faVtLvBQlXf7+tqC3u6qvdzumoCEXfI0Qh7r
# vAKFOzuvsIkr+X79gvmAPyDUdOkhcb52kJUcxR1IDpYr21freUCqmWxBMA61ZSrTv6ZxUjPrJltRi1VVhIL9auxWsTEWSpIjRXt5
# mEJxonGELHEuqMWldPHSaJgUaEL2H2Ys1imA1B5QD/0KeNGTpr8f/bIFre+bF61PyqPFQLLeqxEFtoY0wb3N0UbhjG8ekwCZBY3G
# 6kqkbIXoRoNGWLJRyha4F5lK2VCaqkKPvrIAPcEMVKUJ28csvhnhjq4IluZqLbLmL25Txv/NEhWT2U+zfpxQxKNpk7ncouhwGZ8M
# 7dvomxeRI5GwVZnNIxQLTZfW2FeQ36F9xyZHTgZgTsL8AlTi4wgjmTOy+fZ+wSAYDGp1gUFHC8sJKZdqYyDw2A+i2v6//ph9aH/4
# sG+b5gtMxNb5l377tNU97px+1Iz1vFQ4zT8OzG0sCFuo2pjkQkGhD8YT/OLPMI7GoWdiGG2KXiFy5tgB7pSKl3rJz3GCrDnU5Lmi
# usCjRBP1Sq2FqjYGxQ+qce06SVF6hid6FcxQE69H5Mc6fGZsve5vS3ZH1fjLlRMBTUByhHkgbJjz0mjJGglQFvzFpGfI3j28lgk0
# sF18xibqiwjGNdfxJEeMsw5khPmGqBRwcUN2YJsKA9WMPzIwfPgpMUuAIHlnpwQH8xAGxuVSE3+Boq+oX/hlkCwJJ4NGxaltyhUd
# /sV8BsP/vOxetAXtlOOCZuhFTtbPP/305mdQToEs5PRtdRRgyx867ZPjpdkrp+XlUElY9O5hdIwDgSyluoPOnntEZvkoHqJSinxb
# ZDTK2pzAijgo9rjT5u/9eX0l9tqu5wf2r7+qnbZA7mkJHR/rsprPajq1JTT17QP71G4eg1moRsagCnOgqvvrjT7T6m+d44tPolEp
# ZkULyARIZZPOfxlmnHtk0LD/BY/V7Jr7Wi7tVGhvc8GTeOv/M7D5mygUvFCg/yto4WsaxWRojX+2NrMsySn+/e/poBaA3Syl+FdP
# CBxsEGcGNIwkrH31jr46cQg0z9pOLDcjvm7dinjfP+1e9EHHxGirt9omxNcllOUeQPHVWju6faliIQSWwmOJw9ysbOVR2ueo8MHi
# m5dinw2GTOyhQFOgmGYssHH3kd5AQqtn3hgRr1daSVuVs/VS1w6deKgV3tGW/dvCQmLXElRj1juvkqz6s7b6bdEVjY6HJh6kqhIp
# S+OlWZe7Z4hvOys3Qqx5BXEk6WYksmcksi97JwCUtvf2Agl8DDN/0m0ec7SgksAz1EqKFJYQulV40x9Y+MwZpXmBLgBMfubwGZXH
# LPyd5RjliBMFaX6e36cZzi6+FCPMYGQKywPDBiZRGPv7W4X/GuAFxfr3wqcSOOSAdUZZNLTnYM26h0tbO9UlTJarh1oRusYlW409
# SnckU1JeAxksAVoZO0XiI+9gZ4dLV1nbVRBf7+zQDyCvnNTnSafZaoGJBSTUOf+MCnN1naI5Qf2J8zRuhUhsWJ6d0MV1aesnLCBF
# f11jy/OxPJd2OREX9uCxiCguC/eTBF+WTgHkBRWzWB0Gqqk9WFSwyccd+EmaoJNRrv3yiIg8DqLOeCzIXCGGsBIL8nPlDJ5qAxRp
# MmlFU1X/qki0SkFzuOJDE2UqCEIzZ226ZvZsywdtrxSg6zuQ4nRbM3rkiR5HINHVcNTeLgAsU8vEd9qO6Lr8I20f+FdyUnIQjr83
# BKxfz39+q/CtKtOuHZBiJBG/vjygnwpsoXeUQr1+8wysbdDoSyub6X09XkAdbvtgX5H8kQsWQPLK07bqiKmtb5EhJfIBU3XyVBHm
# +r32FSIt99FXMbmw1DFWlmdLR35rAGMFnlV8SvBejrElDrEiWfhMFsgVPTyi3Ghft0KXFzKdfBTHQ9dVkByYkcVxFmWYxfogi/ez
# 8a04YtYa+/EkXx9hQRa6mgVLeWsJyx4V1mZQjx/gI2bs4OAXmJ46S4hVCLNZcpH5Se4zlIzD4kHtUk6z6E6Il+LBQa+9AIp3BSDX
# oYNpOVk69I6H9mqSIGCN88PW6LX25zMwAU5bv/db3dMPJ50WGhEHv0q+X19A3yIyRHRvz5cnlLspKdetonA5UAT9BBKryvMgRqrp
# wqBzku4hT995FXV0oxsnRCeOPgdL/E9gF/d1PNU767agsBWs24J6yasJSukelYpsi0PlQknSou+HoPUVMVhLJg8PgEaDEccwEUHv
# nhyMDGYidVpvtexc1pG2yQvAkK2bKI9zV7VQhmJVIBObnU6uGwkv6Ycr9CdcozrcpeCnlyxKMD22LkhJaPQWl0sywEpgmP/oCkvH
# 4fICGxLqIUOtLW0xYjIvMbUCKSQJtVR5grSfRV/pZC/opVRCLQOY2eq6eHriNvwCkDnFnb9D68h7I7ej2S0CkAmxQarltjVWyJPt
# UT+mEBrTlk27qz3tHq5Zl6Jr9nToK3+4uuqXieNHQXsWDuFb4Ml+CXnKc+EwFxiLEo9jfp2CgYWro0KvpaOXAQwrKn3FthaBUa55
# 1j0XUVzuHCWVa34C/dtoRbijZiCNLmNnAX1uYGTfyRt2doT9LcB1JK9a5hfbzXFIOH7fbP2jf9Y+1fyikgsvBd25JvC2eBjj/iGr
# +mXvdjCKgtvK9L1wiqKwL5sVceD9mygRupCarW28rPR6kz82oi1AmEIQCTivGzBelnspOxYGrmJuX5mLefv/WhPfVXsL+uzbg0P4
# /wb+v33CmDvl4tJc6ZvRrSBU+7oaopimYSpcBUhjDf95fh3wVOZab4hc4eGxNvn/f2C6XzScLSTwHw90w1CIsqqjL0lrw1YGXdig
# rnKokU2cg9Vahv3iPjZ5Sj5De/q+Y4GqCVeQpUEieoU0+DWlNiYqNkMOwtHsf5t3LPXHYgS2WgLrvB/rx+i25faDIqNNpcHjtbZZ
# GZZRQQDSS+Nx4KX1aV1QBPkvotxbE92NzVPQ9YMdY8g1/FxrqraMNEL/rFybHKv0nw25GmMkzbjVsDcV1EEzxkFkcn5vvaVY0xJc
# GhLACeWvxOCvbq+v2UOq4sey263epssz0MLxTMbHXrNzuhxDBpVLLHmDx01dikLrgFXTUyLH06o7W5B4bQMWX1oYMU7UpaWhqkRR
# AnjuZVcyRa2Atcn3IKKc9KIvoEowVy+1DQ6AqApBreH+4cCv1YCnq6h9fbW7d92gBMWxi2zdURwBD+ZCtvb27qDyenR4cPB9cMpw
# LeYkpJjeWo2GdoWDu2ZFCVKohbyg0CqbXMVIfLaGM/dAf0M3aKvIIFHeMAOPEw6cKY+/UcSOSofyIiGjn0Wdw552d5emGrfFTOvB
# WdselKYtwAdHq7HrrZnk+uZTLU6FGL6fFBjCuQJRDE3tT1Y6ELhaD+ODIxG4Nv9vGj2QYKGJxbDeW/uB4pWFrLnieGTMvfPHoD/X
# rGue1rnsALn2A9/pgU8qJEs7ruhWAK9M/4bp4AC0ajXZIQz6TMjcS6D8pdYFWhqy9P66XJeiwGD0LRGi5b7aAMjOTqV+Y11r1S5U
# 2wicq9QDvJnJmCG8NsVnQfHAR6VJ6iQbAHh6WtclHqGrwGVOwWSJ/XGfw0L7MvYMlBE5ISY6f1Z8Y6Q+oGsMfVranovcdGONUNuR
# I2OKFDVeCldmeXQSmuoP/Bz69w81NYEzgnQywDhRzNPkXlW/fX7Z/Nbrnn4UsqjcAAaoPXFUrhrtose32IdvK7GO7P8mN+ScFUGX
# WlrYtT5xLTxpuNxgrOT04JENaLpj6v1jo3FV6kIy4tIfj9N7UJ2qo9SizXSsWA2lYWlKlbhtpM97Dv2CDwcvpYbizonyrHY/F4e1
# xVFprnjtrnaxLsYJ9EeQMcDDpQNe6iOQIT32Wi48Kk1NDPn7tLWPve7lmZrPLKu433LagpVzPUpzoR8t67MZnTbJljcMxYx74ohn
# ZQeTho7EUIILNKiscTpuIWvJ7VDcrEDCCO3DF2xj4UsPeH1FmE6zOM08HgoJVLGYKH1pF7bcyLWOtAwqqmdaojlk42DvW3UZSLKp
# NRA329rb2cG9aBws5cTh82Pttb908Chev/n5fefjZRfvCuLNVTSH2dLAyCQyf/KqoxQ0hIyCIHkYesRbIahh4w6xVCAfSttFD3HG
# WyFIGXhAXajQdyjTe6GqPlyX0Vx7+zcYyIUO65XEF8w4HWAu9yQIATx2tkoL3U/AqBDmKh4NDu1g2S4k609yOnYUiPZQFBfApwSN
# FoLL6Fv0Ajd8TZ630VpE/HAZuXV3+OxJPrVwq4ez2Jc5HAIhqoMFxCg5rdE4sA/4NADe5TSJl0pREp06kIcOluLLX4nBC9u9lmXK
# jE/SPgULymP8faCvvgowJ18fRpiDVFw17qGk8L9TeLEy1i236iyAZUMMQ/YpWpJt533lxYdupFgWhZRY3rorrW1ew2OLXVPNAlLK
# 5Ski2dXYygh4AS0liGepK6tC0oYNybLm0ekMUKxQdVelRm41DBLEXjjMCHS+idL+JqiDi83yMuRPlgX9wxay0h088iMXrhCevNFR
# JPJZfSYdm392iUQsOiTWpRRXz3hXaa6hZwnlrBKY302ilVs/Ae22wUcJIO8upgh8kKyGnGXHUPH84u5OPPkImlZSGCRYV+P8HeM9
# qkbUvpT6BkIy9qd1GbYPJrVRjKIJR+gv6Wrios0Vbc2+H6VSY4NhVZcTJOC0Nxpv8AzO27VLjiA+4XV3+NrG6yYs9oJ7dNdARQOi
# s9FluoodZvWLimEJ+1d10mcU+WNYN9KPjfIOY4J2TXnrBvqycaXgNXPkjucrtCA5Dt3yqJSSnir63eOmHQqSbvCu2YN39MAe6VJA
# 4EXFesMNR1yEpu56bDizKcoWDrooe9jCAC/PMArnfPlAuwjG5ahzEHZ8yrvq1LHlaQwZh1uJbv153cnGCt4UfHSRqURensTTKayS
# ZSSWo9GvHvqJj0QSePqZSD5FLQ5FrjuLxRHpL0BMxQXH0fHyGKRspU69rT0KSTmIBYEp2nwZAAO85Whp6b7icj9y/rEQZ1blTi1M
# l3bkiQFGlkcUtUxA4nCGugbifZqiyLasa5p+vlVUqjjl3MahFrvs/XSg3HjrppkbWZlfcVi7ChGl4u5BwMsGO2LeGdvxLnQkTlDY
# Js4rt6ymAxRDXkJ0gq6+ENCLUmKEd97RnSNggAXFS7dTWWg7O3cyBN8Rh5jO5elxc0rXA5tURrZCaXx7ws6OVGNUvp5tHXnEW54r
# 9s4D5mPx0TS8NwVk02BdQWecogHeEjzVX9uYMjr4NmNvvtA01jvUVhlFchZLI2M9cHXR0FV47dXKZ1CJrN1DSYi5P4w8Zv3fvKO5
# djpdkoh+2ELTJZf0JP0gxaYtB5AyC2USx+NHQYUIQk07hqe4Or0hd1dXP4k7CvWLnOiKLb76DB/LKEO2Wf9bfWy5c7PC5g4UAOIe
# 6qrhoU2juhiIFQwlU9ne2z61YAzaAy7o23jp9SFxz8GRIony1n1oWYAiFH/BTNw71PmKuBhHbtkLvW84OaUHfDxGRV9clrhpS7kU
# JiUJzde3/OwEqzstCXg8b0bQr5n3EfB3PZJUP1078o5GfLoWevBGSydT7btKGoNCeA1jtOXu4O9/eES2DFqV5/0rAazrXb3Z1V18
# jad28ffdwX9w6Jg10XWuKEheckSh70nT3JcCbcMYj5NgNMp305ZGx+5a6rZDcVc0ZC8LQpm1gUKl+5HuPqycDaZnsDxmsORqYGvA
# OPNd4ZlmBNsHFmvslXO+EmmS+OV7aZ/BS8P0x2PN9EOrp69coaVhBlafPGXLy6Zkpz+yRF/Md7UN3bm8K581UPlZALzVUug+rlSC
# eKaCS1ZV5cFfV3AvYT8JuJus+CMdySSbeLy8v9hOyP5pgRRMQj/bQ5ZqnDGzMvDmmT/TJHKMD3GGp1thGviAsT/EoJJpedc/O7QF
# 59kbARs27mHJ4uwa/EkAwV4xagktpPGjuhyeLsZPk/FjHRoBMTvL+fMBYE2dj8iuCsb4iZOh/K5AnAwBo2A54VoxJO2tNZeyWVKj
# m/ntUTTGO/tU4DXHgWJwfhnrSjYVCHibw/mr1zItPGpIHkeG0QBvLR5Bqyf/u01xseLCJhWMufBEv9IlggFLnqxbw+45ukuCAJTL
# caZMSOr8aijOtnAcE124Vf/OsLaXX+ilxbPlXhkPchPJiN5chKI9PeUywJNqv/I8+t3mMro8pXM3H/DsNMZ1Kn88R3O5ffIniM89
# LDzZgfQAyRwV1Ye48MqvCKkTYV+99TeiybkWSBRhOGzb1thuC+qluJQIENNcmwva4ObArCrw8j5XHgkxiQ5aaTKMb1wiGKdMeHoi
# IhFkhbLRW7kLzM0dthaVQg0pIKuX7wQrG+EwI9R01lOS+B6LHmWarw9tFXEic/WJFnFhqFAEWuLDLrqFJHZ9xc6grAgiChCDvvkp
# CC55T4mTT8dxQeaHJW9kujIneJ12lo/iad7C+0/HYwL/fAZs7RE0uClAHeWmdtlEqYf8MERafIQO1JIdVwIpL5oW17KWMK8D2ccr
# wXR4udkusDj3yiTPFO6MkW5GcYd4131LvV7bSnT0yvkRd0rQ7Fk2n5emA9/nILpSjFWk4zy2vAPWNX8/OyNH09KtsDKupm68PXhj
# xLmhiSpbeapMW2BOHKs2gU3M8Fps/MYNtEqfn8ltA++8Fh/fYephh5eInS/oKm4wBLBnV24GMhekD2PRrWr0uocSQHnSyA8G4phv
# 7eObXZsgfcqA5soXdajPXCLCGDwa5NQFqYNbrgUG3GKWbbCDE312wxkeNDA6x3kdg4JiEE8zfyy+j5MbUk0wfFwlfkjCECWM3FFZ
# XWeEBUusIV5f4j4CvoqgvrkqeyvlCh34efRdHywz5cot9yI7YUN3JmCTu0x60l8kirmaXBFJFh/t53h14Y7RvUPVHOEmcjd0RzGq
# QNhMnT/Q8DaUI2FIrF0RJdhf82uB/DPQDoBSHFACa1dVTmeLsMvrFSV8tSo1S3aKCNZWsdqsUeXe13xbrGZB0bBCmCT+dGNo+I9F
# oleEA6VQh5aQ1upSyCLysHchuBv0LEQ3x3eikq22WSpbE4XYhcC4TDHmalSmUHplntwVgSp97k7ufWCH/VmiAndd6rrBRdF+HeL3
# qkybAqvPC+ESKCJYd1YpnopVfkhRk5zyNS+v3dm6XvkkT3XBrj0mVJW/5HenJHFs6R/VU0CbOxTMTQVWpIPtoRVyvPAqx5YOLLUh
# U1vZH4dcvje23Py2tqIAOduLwZFOyg39LjnedXWVSpZXxD6/fbpeQVy3B5wO7KUJeunuI11CsXX78bDcfuQm70HhipjJ0mOjMV9o
# 1/NR2pYb7yi/vPVOXiPMyWzFqwt/X+m72CqIQt39dle5BvBO36/dujvd/U1e5FPeri0jTvnrb57YGxccjXbH1wPMJ8oVxLiFvrr1
# fmuhR+JOW714aLfcIxS9CbOVO43CnsyWUMkC1DVH+amsH9gdXGp23f4gKHXtJEhRVwD7GLQIxjZoC3hE5NHAAkva0/4sEd+lAzOb
# VBhxAThrVM+txGBU5UWVsKwlEt/ckNggrDa1tGtYZWhIzKlocst5y7N2r3mBgR3LN3NFCV+I782Xb2PmO5o3GjIiLK4FUlZqr6uH
# sZXec4aNox/H5UtseIC0/sRhUjymfUITWluKMJYgWpa4nXibx7B7eXF2eVGJZ5BGYgQsziyvrZvLIYgjnLkbOHRPmn5gSPateZUq
# zSEI1NiGAwGrfTRkJ8DIFpbDzeIdbaAv1XlcG78Mq7W8awrjWd7gzV+MrfaeL9+q9NPBa3Jc6be+Qx4oSpNlHwue7xKhwN5Ecg8b
# U3uzBFKg17pKp8+PUgSBVo1v0pZ8B5FKtcTOCJnX/CEDMV7Qjbr3SU1V4K8yOmqVqKvgV/1C9eoenICSC6m5XGoOd7Tkd1YDf8pR
# I/jV0gaOQ3M2gG5UjkIIcPlBzw669diy4jWgKL6jfQL2y9LSGtDBYVLSpHWz0hDaZjK69YtQucTiWVlV+OERkTUDyxKgDs5AH0Xu
# xxeAu1kd/WuTNJyNIzzsTRejzMXk23J2iQnZyoFQujdsvIBbSm67GoPEr7Y8Wi3PXdtkPslvi9r6LWfIWmyxqbKo/8//B1BLAwQU
# AAAACAAwZI1dLuc1wOcRAADzNQAAJgAAAGNyZWF0b3JfYW5hbHl0aWNzX2ludGVsbGlnZW5jZS50ZXN0LmpzzVt7d9rIFf+/n0LN
# 2VNJ9VgG8mhXrpJDMGncxsZr493TOixnkAZQrFc0EoYQvnvvnRm9ADtxkp52TzbAPO/cx+8+ZqLnnGk8S30304//4MYRz7SM8cxJ
# 2cfcT5mhR7HHbGzSTUK3minnLM2O1HyTrN2U0Yy9Dam72Rrqpqski2FMWHVYR2J8nI5pRINV5rt87EcZCwJ/xiKX6WZBEnXdOI+y
# U8/Rr3v6gb7UrZQlMNfodEySxnHm6PMsS7h9dLSK8yyfMOiP08yPZtYsjmcBo4nPLTcOjxZtndyylaPTcpEXz0wS30UsdfRpozFb
# JczR3TmNIhaMgVh3Pp5Q7rtj2i759YHHkbN0XkbsTrtkPIFGZvzjanBuIWOimT9dGUvTPNbk8ISmNOTOR+flWjU4OPP68t0Vo6k7
# vxD9hnk8jVNDjri5JYuRFk+1weQDczOLRbAw48ZH01z7U+Moi29Z9JkzYGf2OQGp3MWp9/l3OOVPn3+nQfbT5zh6zeY0mA6mn2HJ
# DBYY4HmPfAtFa9yaZjZP47tiA1jCn0UG0tVPU6BDfzO4fH16ctI/F2JGidaaNuZxYnEG65ArcWRjAefdADV5GmnJ8aZglUujOPJd
# GiC/lo7jRHkQfP6MbIbTLf/oOHosKNBf7TDQ7qYpXVk+F5/Q8Eq/0Q+WVkgTo1zXtD7EfmToRDcP9JFu62v9QJ0JuMFhlsVBLQxT
# TLt1Xm5tcwvTbP2gXM9Y3tyOzMaqm1LwbuADI50py9w56M7LEBa9ZT3RaqyFUGx9Ck06KRWYSPETNQk494dpHrmZH0eaNzFMpRMg
# Cy7U4gzINI9VI5s6QLKxnrEMbG8VuYaJP9nS5xm3cY41pxwOQTyaURt7ReMMRWNuTCLtU87VFqCBoD21aUoJlMjlsmCEYoQU7wLE
# SvLE21nlj/cuE/qgTNGsuc7asqwaaQR+LoAXm01xVg6wwBzgRhAwwR07wqN6sWsDC4ATRnSgH+kH4lhpHg1TGnEqR0rCppWBscgD
# CpybUclIngeZQ++on2lTyU+QXyqoKblkpHBc56WabSU5nxuCpZYcgEpe8OL+sXIAjt3UTTpBc1bDTUkIClqZjCQQ2FE0rKkX+pG9
# ngJwCtYI4YpvG4KM3BxvlFai5TLPMXyPOzdoWSOCiAvTED4FzB2qhsMW/tfWzYpVdBXE1HPWEj6HMP3U4zastSFsmeDu3cw5gRNZ
# UXxnmAcvcIXjamcK5DKn8gOGzue08/yFTl7n0ylLrWkahwbYItHnbKmDaSkGVSa3FjSSOGEpFfIMrYiGjAPscVi8Og1R1FaUbWA9
# D5wHQJpcvuTf7iSaJGm8oIG9LqeT8gTA+RK0eEZT8C+dVufFYbtz2Ho+bP3VbrXgz791AhKsdb2odRXTJSdRHkqx6hP+Omy3ignC
# lmGU2G/oh8wW33AL8Qs+1Qrip1qMeMAuPNB1GtjoCcEsQub5FIzD9zalCwVLysMIVEJHdgOUFV7N9+DHwvdYXP+azfNwElEf+sME
# mMNBEPzh3rGbpfqojCLoJGCOwDE4ltpdqmph4y5fAPKqMTdqSAW1pMAIhGphnmWXOVLf36fvoypMgNGOISgkNboI0AW8vRFcb3da
# z+twvHc0HEK4Rb139asGbPICxrXXgzMCXAxDyonGuEsT5mkf8xhGwu9wwjwPGgI/YtoERHMrWpNspbkQ0ADr0GDX1PIYS/ofc9Dz
# 0AIGGHWz0N/nb/pv3qCASCER4rEMGA2/2R3H4xanIJQ8iSNGnjzJ7uInT95HgLqMPSGtxqAJIZJHJtEKKdilDtTELrcRbbCRPhKi
# sm/qXIOIiehiS9xRbQhNLRjdGDeB//HPaISYbta5mTJ0xlzDOC9ChoUQlcRpqHgJaEg0L08CQIIMIlPwkSHVQALane9l85KLwsNw
# AbF72EjJ5H30BATMUkBNYSUINeQIKBj/cj0Y9o/M4y8vQt9HbdIpJ77td0/6l181E7Zvl/N+Oz0Zvj2qM+KO+bM5UKWJiFJD3WPp
# AnQMEQlEkmp55AOT8NzKfWoLrn1iaaw4IPX9oxNaYonubJayGcLojbA74wboM1C8IIZ2q4VCsoAiIprlOjq2Fk2Fkyb6c9E6gth3
# Z6GnaqEO9qPIS/UZIVOY0OqPN62RVbenZ60W9sa3xhnN5hadcDmmYEIvSy/Usa/x1IdW+y/Pzb+12WG7VV+23Vx2u+++5QiGmPWx
# nceNBQzOck50iNsynwbjkGG2M3bjBbinGeYolVylOAsVr9R4llI/akhTKbYPUmTUw1jAi3PgtyZwSUhin6Y/JOwlilqIVckUGzqy
# YUdc5Ojk+uLdaa877I//ftk9Pd9V6+29auhRLVSixBKNfWeTy36393Z81XvbP+s2LGAKcpyDxbN0pU39Jai+ckeacP587ieCX+Ca
# Y143jDmwC/pJyUmPruAXkHEY+KGfAbYXgfE6YJhxAPg6RYTiOjJmN2SImKMl4YCDg1LoKhczcsgUavmYCA11iIOAu4XrhGzloPQk
# ZaiB6WDh8N5Kau2bNUYwNsDuSt8Q9UMC7aaJtDLC0EmrwM7C0iEy4Ha1c5xB9qDLWAHDMbsxG6B1qxECMA+ihkgYjySESFXmBSUk
# pMtLEXhyu71RGy9VlOxaZY4Oaefx/kbFQsFS0sGGytstrXgiUA4oA4k1TluDj6UFAuc+qPUZxLaXwBmSpTmrDxBKLyIDgBEwfQEF
# gh5qKdsz6pRhrvGRQBps6yIwgnSVHHXPu+/+NTztXY0vupfds/5QIHuloBMK+RnYp8cwSAeV0abgHiEylKgM+jj1A3bIE+b6Ux+y
# DT/IUCCV9t2ncQ8qmBIJxIKgXECIH6L3umQLFuVMf9UoMYCLXUt0sp+1nm5M+yHN21a2DupXmVgqIYeWOLbhioV3FKu9T7FA29CM
# fYZ7yeTWftTsUgt3jrsBU1GMRo31A2E8ZQvYGzAW9BmOtakUJEXnwjD37MUeI3oPQGg4uByfng/778Zvh8OLMbBLr09oVzBfKOkY
# +dQY1Hlg1YvLwZvTd/0x/AWKNL7s/3J9etk/aTiHhM4wFsFEP0dImwBuYABUQpsoGIDbAPn64DRE+o0Ix5agWaDNqnIkx8GwCNzR
# N8NdHazkJMdpv1p/gPODHH3PBl8C2hLB5hfg5oaymIE/9Y1dH9aR3N80rd0oAAJOzbih8hKcBg5JfJiyBPPBefnB8j0TAKEt/NVo
# D47gyYI4ThrHwTNLjZfU7BDLQfF1VPJtcMClHiCMHF10/94fvxsMLhqQUCRaaL2aX/mkwzgKVkSLQGtTbRoHAWiORrOMurfQkALk
# pLCtFqfaXRqDPJXL2Cc6yA33y04iihhRCa+BBjKZMpoBuyiWfmoUS/VFGSeMRqYU3BZ/Qqs4KiIBCvmDTuoFARvLChtZxBHNEPoA
# 3+qZaFmOZQs/sNiShknAjhZtlZumYMmV64RoZPDb+btB92QMvD1qagAE761vp7FOX33Dbq83uD4fjs9Or866w97b3U3bu5FdsSVH
# 1rMyt4ePhY+OVUNNONYgxEWHgTkWdIUQ+/Gi1LMt9GJFEHxZndpntc1CMfqOBIJphPZjf2okFqzOf/OzuaF02TQb0UjNXuHrPkah
# DW+vJEftLKaa7ZuCt3GA2UGJ6X+p1zRKAQDpEIfCLtWRZZksMR/UZ5l/iPWr5KMWGVW+S8gItQGOeFqc9BEBUl0jG2BWUQwoVekw
# nmjUHJlaKizdjnFe1HEttWZpnCd8O1PqtOpjthMPych64lGNVSLBBeVXq2aLBP3M1I+YV9fot2fdHrgW6pZFP01dzHjHGrBOE/Ul
# VOogBjZ3e/+EfmC562MxBD6ZCIRSluZYr0SXthv9eA7WtAV+h8A/Z0oDzghEeNm9TsrISZxk5iOVvlLoe9RVdEkTqOs7bGVBADKP
# PQy4LgZXQ91cC/oAZgXJGH0eNwraBT/06oqjZmU46dXDpga+qh7bc0eWbMs6/wQLsICtvKhV2lvl2JuyeKcuo57qo81mD0bKiinY
# hGeJArK85aqVv2ArvAwj1QUKQOMFhDO/dt/tw0bBGsTjbeP74k58a59mvFYoO+g2hNMYfhW65hWKP2ORKgiPCzAtyej8CDo6dUKK
# 6EvfPnvDLeQRGG8cLLDwV1iJjAMmAeQOwQo9RABYAAajUU1mvUXh+UFzechGKhMBDd5jHf91w2iYQx7dRsDk/dbQ1PTHqIsyia/S
# mgKqSq3xf4CeSALUDcq+exPwRF+nS18m7wEVE9DtZ/6CVZmCjP0hpkhDLBMWmQSwP12JGATVDRVDUP0ohSMVTv9/6h4ivyAV8hVz
# X+CwnRbXYLxBQoHQmx8P44U4jW9GJbOuP4XcxxLYmaf/8C2+QUW/gYJvMKldKsEj1LzE/a6hSXCnblMQ9ECPqL6KWF/zfJ5QcSHf
# KMb7kLPFCVeBjhunEPljuAPWxXPXhbhNdKnK0L3mVXh1zpy1erphy5t7XT2AsVya0AlwPYM+3V5vSNmjnrNYeYKRAPTdpT4ErqjP
# G3n1rZ4CrMsL0w2sXf5AE9q7y6t1koOX4nNg1ylmZyHQxjy5sq2tIapXu6gDzFkAi3KsRGLdJVuJQ0ghcxnD1l8luPa6En0BQf9k
# KxsEvCH11xFwDPUqopQ7EWGPYCXsH1pKVAYykShCdlQQOy1gSI0V9n18xJtiOOFWcfFrFmowEZfZy0a1cNPvVevK6/zCUCB4TlHo
# u1feLoVjx7PiuYi9VfnYD6MyH57meJE9xpYx/VlUaTbNnAFLvRZdgPZiRfWyWssKWDTL5rKEuzXezXkWh79g5f4qT3DK1mGzbz6s
# MnOazjhEvHkESJta4nNTozwT4xjRJWhLNNyKfB+/t8qg1OYqg5ygotzH+zK+wXLyPwavx+eD4Xjw23n/xPqzINo5UvdeNxDLe/Iq
# G0wA0M4wAdPikBkL5+VCHgfNFHEEjvOnPy2qSiO2N2uNja10s45rAgd9V5vkwS3eLYqQAHgk6hXqzomopA8jOFm0JhqP8xTyuTnF
# 6BQALYq1erHrC8D2HbjwSBzYyfgfJ2F89FEXb1kxwh+pTu5AysxeFzdYIH8sQTfE/8OrMVuRBZZJCq9G2/p3lWVSWW/ZGyOVrwuk
# OY9xW1mIfx9R0nofTYh4WAHnr6FtvdBRwIF62HFTf0uws+hunURNR6MgNzfyxcBotAdvYEQPlWUvGEkFZt5lMUjEJaG4xCgHyQdI
# 5Oj3G3o4bR3+PFq/eLb56WjfXl9ZO4GThkmcschdaSp+waeNUQwYlEPcmvqfGKR7no+PArAUWFRY8GJDuwMxagAEvifNsnhzdJ+Z
# kQfvkL4YeL/a4ypG5W1RiWIFiH5Pbvb4+kMREu4paJg7hYnTk/7ZxWDYP+/9a9wbnL95d9obNir0dIYX6CGAiM+Laxbp7zXQQ4qP
# IgmAXgqsneZBoF1QeXmHd8gS+ETujrTM8KJP1nFRR7UsVs8vvnzBpzo+1fABbfjTXlGpc+9YM8R4oQKJilvq6e6JeKqDPpIFGA9f
# BKBe4gnoWp6W2/r1BWBXAR/7t07UtFPc6r79t7cUVo5AJb50X/fanafiou7hgSf9N8+ev9C/QJEY+hArGrsSHvlJwjJ7rZh4WueV
# isqY182KKm/78Glr2HpqP1Vv98BX4T1iF3y8ShjXEPMvqLu6kj91sYgL/dun8/IiLLwYPj8TDPC3zvpt5LVflE8LFXmvv0xexdXd
# G2UJkepGWdDnOHUumusCBvfNLsvn+OyhIrOWXu2bparr1ZzOIaZ2P+qFhKCAtEb1AntHJ8/kk4nH8kGJy/xW4jY/+FzPRvfUzCSy
# sb238+3DzvN77tcBFPE2wn66db9R+D6pRNcSOAbq+nv79QamPR7+mwyyrnb8WbfbDa2w2yXZtO2k0hEzD9x05Bn44t9SqFDKoFBC
# Mvmq4YWsSvJpu3xW8isylTxr9G3focTpmEPSgjcujSrKZGuV5juwyRfXqb0bwdBbZW0iBMd3YCnmV8UVoOYG1A/rT79wF3HTrxxO
# WefDaxgRLUBATrMMn5P+92Lx78zR5f7Fv4X4n9YK7ylP31ed3gl8pD9XRzEfHQZ9V5aC+lP+45DdSkct7pbXgI8r4qGe/gdQSwME
# FAAAAAgAMGSNXdfeOVMNEAAAayUAACEAAABDUkVBVE9SX0FOQUxZVElDU19JTlRFTExJR0VOQ0UubWSdWttyJDdyfedXIKgXSds3
# cq21TT5Rc5Ho0Gi4M9RGODY21OgqdDeG1VW1AIqc3omJ8Ef4C/dLfE4m6kKKki0/sbsahUvmyZMnE/zCfP9i/uLdq6vbt+/m1z/e
# vvphvlqdmaW5P1+sFmfmn//136ZoDm1we1dHf+9MbRP/FHtb164yvk6uqvzO1YU7OXn7ULtgYtG07sLYquqHzRv54T+b7rbbOHNV
# 2+qYfBFNsmHnkivN3zsXvIvG1qWxRdF0dZrb8t6F5CN+fufaBh/rnbm6uTbp2Lo4M3WTzIcuJmNNcLbYm63/uDCvPvooI2Oym8qZ
# dRmw4Z+xpYCtN/V61i9gfOnq5NNxZt67Irhk3tja7ngCFyOGym7ablP5uOeMwxzYZ3BYNFlfu3JhfmzMJjQP0YWZuffl9Z+xxnDG
# AltzM/OAV/ZNF/HRlqXnNLbCSuHeF3gWMajsKs4Qu00sgm85xDRhMlXbwNb1bnFy8sUX5kf1xLipkytaHGaPZteYtA9Nt9ub75uD
# My9wUJzrF7YwDz7tMZR+PcDOwy9ydJ+iWcNDcT0x6xqWsqkJi2PTJXhzMWwPlv3Fj/haPv88O3T9G0YO7gADG3tvfUVf4tzz31h/
# UdhkqwZTErbb4OL+OSxtuurO6Po9kh7B8Gja0Gx9xR8OLgVfLEt/IPxhFl/fw5QNBnHbselC4Qx8chcX5sqUTdEdaOqyn8N4YAVO
# qUtf2uR0AYWuNbvOBovRcOLWFF0IeJUvAkIEYdfKHomADFiHSPMbXwGzC/PaV/DpvKmrI2IUQK7xuqDnxfhtBxC0C8Mn+K5xqK88
# ATN3hKUPYqIt1xxiXF5a/Lbp5Vxq+PUnRF5IL3Hci9Pz1fmf5mfn89XZ6czV5ZOH/3o6y4F/8ddP2WIXpyXcfTz9PBufuHqHuKRl
# Hz1OwW63vnj0rHSHZhdsu8eunvzAQHv7/tHD4ODOzp1+/ttnYPwqmUMDPnF+twc71KVrsWc6Je9yYdYtXHaIa/wa4SWg4NiDxoUD
# A4a0l10HSxbgp+ZADt34OpsbzlZcAWADsvB5Kw7lQyIFyNgRghETzTI6CkDnYD++c7GrUlyKna+xw4/mywE2JYCMndQgUzI31lTA
# fLUwt4hzZeKBvqNxNbxdkMWuBtAKK3C65rpctpU9IjjTdUkcg7GSEENwlbsHes31y0uAZZ13vwbvBsaxbWm8cROYNg+RSPHBFak3
# j1oQm1l/UvteTDC0WCwG6PBztp18Hs3Hr5/pxBsgZQzooKbSE61HgyntrEdjrk3XmtSYb1arSyHEysOd3NO2srudK2c5RFzUALf4
# pSPhNmAWrLkwbxBke0SWcks0tWMo+RDTvLRHs0EIl1Zh9AapA162sotgH8aoL5qqO9RmD96Eqfo80wXkmUvswLhDm45zJJt5aub/
# cKHBGy4UMIFsAPMG7gAWjdiCItiAuCbUoUm2S/sm+H8IJhfmW5Ci8kI270AKW3unpx1smkf8L4wgzBN7Svi8NsQQ4NbnkTGr6Ugk
# iU/y6boUX/Yv+OQO/LGFjW+bO4ekRXpSxuvy9ofs9OhYYgcATS0nk5tDlzQMn90+c8PjNFIxx+Y08aHZqEIBS0asNseDwf+XYH/E
# HE3m6y0Dkf7dglL5np6bKgkIzb6eJiV8kPxy/RL8gC+B5AK4Imr6pKJH/dVdIw664HTTX3/9EGC3r7+eYV2LOIP1jlVjy4tPCs5b
# HOi6BOvC0qA+mDdD5lqyNWIXe7TVxSf3sYUB41WaRb8DgWEJBtlPUEijKzWrfP/m6oXhKD5yyJMVUswlwop0hlhLTVPFZWFBBxiE
# T3qKn3Uxt2iRP3oSTXsE3pChFuY93jCa6TRN4tPEenrIiSy0CPiqLGwArb1zEF3jZulEYaAuiD5smRB5gGXOskvOY4rK+oPZ0mPk
# sLpPz7JrFy9NxUxhi7u6eahcqdmJdAFew2iwKIJmB/mCUSpF8sJIBLsOOpDeBc3XyECBsG0OOCvVmxAIOBdrlG7ray8ybyCI4D6A
# OUWiVRU0J85auwcxvPCduNF8aXMugwyEvrApkTjiV6JVFceI7xIcnpzYSKQGZPxU/21wPHB2JWNtPNYFNGXNvfe7mTMJSnQNJ+hF
# Km2B6iA0ZSfZ5Xrbiy6JGppxEqIxJ6YeebMJUeRH4B2mLR8PCGKcDIUEHFvSSm3VHMX+QwhGOEBRkgkBSiz9evBkyu7ZCjvsWQgb
# qRF+gU7vD8Ag1UIlddiXppVbpCLGDvi2/6hYkW+XkhZbMDLOyUg0P737AXBgxVSKRQADv/XMGKQMhQwZENzMxEFJaXdZQ2Aj244h
# iGyZPLbQ71E8pzmXnv2tA0OXPz3tTM+XvzTbLXL9xWommfDibLWaPexdcBefRBn87MuLU4w7laz7WvY7HA4Sp3lQPLaiX3h6hOiL
# 938xP92+nv/b8u9dQ+8uNdEtkdAQsiWS9KQCNPA6ZTNPJUsPuuX6JeGVkzGCSvIwEyfi39dF1ZVEDuICCBhBKEXWAaTsXVVSWnUo
# vu6BX6zTuaHeUDbhVlXKYKRk3f7rkBrF6EA803DsBbmwn8xQoDLupxY605oP8qIBsctBVRFRJ/K8JC/3EYpfLD8zexv3M7M5JtJa
# xh4L7nCfXx/jdRmYlB1/SMAbEHlo46AcRgydnZs3/tvRUZzl/JvVbLVaGVaw4DWm+TCIGJ4VSaDyBdSQICFTbApdXQizx64ASUaR
# x+KmNUTqkcEp8jhHiTqaVINlpVzPJ4Ja95SVVH7JVZC4ZaMkXpaSCyswAK0qA6MwGCVTfr1l5hShUE9r3WehL22CX8L+99QroiK+
# PV789bSPgtO/PQ2V89VKyglDkVA57U7MNzYCK03IX7Uk0OC/pKr3h+5gzv4FArYAERTQD8fI00lJT78kEjsqFi9KoRWJcbzs7dDr
# EMUVSqguSI5W14F/2cWJudR4kBIHi7+4fWcGyA85htjvanH1NljNNgzpDdsVeMuPc6myHkp0Tjjr9dGoJeueCfRUvbPFl0iXvfrZ
# uPTgXD0susQhC0qfndYkcGNP6Em7HwDCnDs1jjsXefWiN2wGltZi0BRaLeaifVmye4M8k1UGG0ZHKLSDbFaLRSjqfBCKBPG3BMlA
# AAx8OUPZdDy8RDHHq685U+/mZ/E47Z79avF8Nj/75hkwnq1OZ7DLS9jz4o8z2dwPStTnBF/uDnUtwxw4ykWc+YPWdZG+kRJk1tOo
# NmGK/ApQJ/acDZwrZTnedg/q0GzPmZY4Wgz12B3aOyOKUU57LE0q0BWgIqXi+vcVEe5YG8nomTlfTQwudUIkA/4RHDUk43LcZ+6t
# xEHGjIlyOUTFGAg3ckzNKiL1vEqGXUcSy/lX16ZG5LhLJTMlsuzE3FKhkh7qZhYmMuWIRgLcdpHvUVFGnb5ooCarX1f0YxlFldgN
# wgScO5RHTOFRRbEKcCkwR9Usikl9jNykhIAnMcIcMWdJBFDHomNh/gNRIQ1Jwi8iEnGWods7EAPMcDmkhsz7y0w2s0nmmU31qipS
# zegEDqobKeBKJ0K8CJZSx9l7bEu1lCvXIipJ80OrJLH4iyTQ5FPlYs/85K/poT/oSZCMhuJlrW04pEM2fOH3gw13bLVqraBaP+2h
# mV/zhcSj397+wLfATlsI9sAIZtf1Cmduk4VvtQNoty4dT64w944FXshqLmPKZmNdDp/6X2pH29ngpXuX5ZomR2wD1sDBUM7Ty5Xw
# MVfLemiA4oSHl2Ty7DUmDMaedsWt7Jgi4FYTSI53dW2V/SsNT/Pl2GmbgWlLrxSglMnOlPCiqJFsytlALfJU2mnTZgO0UyoWX+U0
# kSNoYBRC82ZsfeRYpXq4t+E4qesnDWImAK5djIUKq5C5225ZGD1uIUulQHvnakFCNB4AJcN0Cr3jPrJ9EsUICRNIOZlXlSFS7aof
# cjhI5BE8PWVKZm5RbgEjb0mK1OTQ6I49O3dh9im18WKJnKNVcYiLXdNAGizg+mUO+uUQ9MtsoJ/7SLv83TP0mff3vzm21P7PLw9s
# v7w/y1/+/2d4drLfe5xnJzHwDlugfXUxaSAg40xvBBiC7AG2wQMulV54ueLOfAl91qP3D+ZPA/a/mpYdmybtc+zlpS9Js2RHU/oo
# MEeRb7FCIOvUvLgi7CZFHPlqKnQYCpYsMTI3JdK9RNjOacsbH4ekrJG6fPueH8eWOGJ5b1mjIK/bQBTjME1uibHWZZEUoMGkPNoo
# 084GFaOXNX3Ag1EeX5wMEYztS23CnTD6RBdjWGoml00967AxzWYBjzc0usZSXtnZidHwMghO+iRjhlFwTHvsmpocj/c+wSnNL1ub
# g2KdyQVLVT0GwB7ZqKerXGVhx0JYJycvx4ZDZWvEt/Yubl04dB/Nd571Lu9AJ0yyK6qmKx9dxr15cTNtXXCHIheGm8BHvwZzffVG
# sLeTQouV6lrpLZetW6SMOejtAX4FK/ua/so3VPm9qR+ke6QNhoFlm6oE+dY89EMT7rYYwSIUyatyO1scRfDOS7/dmh0MorKIDh26
# LGXf2c8GyOemmVQd0dO6m4X57sxIF8PXH5R4J6IhtgBkvhCGRRkibD4ilL47ZzTF3juZkw8Nbab4HIg8yyrlcXbBJaj3zKs5VfLK
# q9Ee42tfj9MNO7FjvhcN0ZcuYgBjt0nGyE54I2IjzvW9p4QQkFIbSeOB97lRMtvGSY/wXrTC5phrL9b6qg1f5tocR+1qthfrZV9P
# YVIq22poVZRukx4xiXQfI2pzOb+0DkS3fGHeI+bmvr5vct4UVhtPJ8zY2uLOpXyHTFu5yWU6ShVoDbNeHooW6hNMy5QqaXI6Mnv8
# OyFl8/aqSypB8KooOL1dUWiPALUVk+qx74LFHkaPptk4RG4Yru31QkvdObms0+tQFCUHPUNP99cvyXnS2p8Nin1jE8KNDKflzpLs
# lS9pVT0Nle2EH3JBS7kspEyBNr1eA1LiHh+zb3v3TWfoe4gSwfJkfXVz8+7tX16tAdRiAOi0q65LZFPNXR2aiuC6c8ceWMQN6/Oa
# BxSbH0D+Qpz63wCPe/a9s578+wOZRpEtmrhvwF4av4Xjas/LsEc+18m4D8ZTKyJ3vLUnqU0RMGNcig/Z5+Vb1GT99YIYz7LLwNTb
# 8OpNZmCTG19JdKClWf8PFxw1TmfUKH0vPre9c/v5OUhVQLzCpO+/zhlZlfLX7DFWC9vafIWm8Tf2VypeANfadVQGmRDHvbeP7TWR
# sO5xUgByURmwFDSTgGRUI1k/EaFKkUJVrh4qEr3xHFKx5l8WUuOFG9lJbiwl7wo3539TQBocUrSs8jRh+RRdte0LJ/6nCiKRTND/
# b4/EjpZK+X+IQNa1ULoKn5Mblh+BxZ4MWE029kQCSCuY1+ksKxIbQ6yUGv5nQy/NX/WtydurmxxfJOS6vxPqucIUvB8DpQ4EUyOj
# 6b8yNWwQVxRp8g89Mb+aqbsluAheAE35lGh8wp565Rf67sG4zT5tLU7+B1BLAwQUAAAACAAwZI1dtAzDk8wDAADECAAACAAAAGFw
# cGx5LnB5lVVdb+I4FH3nV6TdhyQiDZ9DKVUeUkA7aClUwIy06lSRHZvibbCzttMWjfa/73USsmWU7XT6QC3n+vjcc8/1/e2slSnZ
# woy3KH+20oPeCd5rsH0qpLZ2SO0Shj0rRbpYqAynUsRUKVgfVEMKoYPyq38H/x3Y9ZF8fL7vPLjXcPCQCET+J6RrQuIdjZ8C++Ii
# X9gW49YxoNEgdGvhRGAHuyNLUp1JfmTlqx3qONg2ny27qbR0Esoh0PUpjwWhjtvE9re23cSuv6OvhD1SpR03xwQ+8c4xrDyREEDy
# tERcbYXcu6OGBX9pYHJrmZBrCwepLykiET5oqhxgzelLUB2BS/MzDMgGAXwqIMqtPK9RQb7aTyXj2rFRYmAPFkrThFFie+Y+9/pN
# 8H8AiClqrQ9K0/30lcHhu9Vy8mW8iRbLTRTe3c1n0wkIkSNUdArtzoIiyxqQm3A9jW7my5vodra+DTfjzyVG04ZFeb7AS/0XyTQt
# RYA0Cy2BO+Uk4kizZ2oKlQfvkXyiMsDnkv6dMUkd22/FkKwWMkIcJQfNYhWBCDRJoDI8prbrM640ShJnL0iWUJ++Ghsq7zsjlGum
# D54C5zHBPWMq0EqivfJixAVnMUpG+0wDCcH9ausf9/obP6/UAGcQ9cLAgwU996RQRbL3owvjozLgAmx8FtiDTkx6g+GnNhlcba+G
# vcv+cDAcxN0+7fa7295VD7W7ZIs7tiWkhe9PEU4AH84CcCW36+pp1J9OokW4mX2FopjKHItiuxXTsg3wMasC2PQNrgGdfAFjjMPN
# NJot1ptwPo9uw9Uf01UJeARr5qSaBVbjWFcp6ipql3X0DyLTGaY+zpInkFZlktrndbROVPZjkYH3Sz3Ogk6uWa49NFmaoBjufP8S
# 79zDtu11XFObdqfbHw7bgyH+hAfbDmn3L3sDHF8STGhnS+Iu6XRId9t+T3Jon9Xyazj/mOiIxzthlACvihdKgu8VWwXNmns33zBM
# Gz/kXRw2edfwqXiEi/Hn5epHJkcWlU4FmFfHpFa3d3iCmo3iWbS3GY9NH6mqY4vmjhL48f9SgPPhhvBOnofqCi1EAvBonyL2+Oai
# 0nR+eoBLPlxZrzzmNuA5BpUST8nYWO++Lpn656fI6+cxrvcLmPBQ6g8BHwMNOhGxao1X03ADDggX4fzPzWy8hv7dTOfz2e/TxXjq
# 72FW2D+PcR9OphkoY4aZU47lFqjkngy2o1lTeHuZ0rBz0runUxBeshoLj8PFZDYxD854CVTWs+UCBgncXIDT5Jcn2puzio5OpxBM
# 3n8BUEsDBBQAAAAIADBkjV2xCzK2RwYAAGkLAAANAAAAY29udHJhY3QuanNvbpVW227bxhZ9P18x0LPk8CqS9ZMqGIlxnEsTnwJF
# UBhzozTxkMPMkLKVov9+1h5KsoM+9cUyh7Pva63NvxaSdwM3u37xy+LddrX9fLO5//h5dfvh/uZulSTpYrk4aB+MowvZVXJFJ0G6
# QeNZum7weq/7YA6a9Xyknz/cdD8JzeSe9722K/fUa894z+1xNDLA3OvBwfp3brlPyjd71+mV1P2oPV4KHsh1qaTOa5XUbZ4UbV63
# XJY8kUmjm2KdqjapKpmmSQGLxx4h7hD619m0aNJsrWRZrKtMrAtRrxNeFElbSqFVVrQZr9daVxqm3TQiadeHxS9fF+3Uy/jwRnrN
# R+cf5ooeLP5cfaPM/3nlUteDQQHWmp3u5b+9PeowziajcxbXTzN5ZTgM3iGL4YhLysnw5jSph82Hzd0f97fbLw9xZne3b28+bG+u
# OrX4c7mwTj5qRcXNU7jXvpue2VszsnPp8PcOA2DbOIDTEHGon00YTb9jwySsCXv6l/eKfdxM4x7vZ4fv3m+2zPXsmxMs5jp7bL0O
# e+b16I0+cIuT3jHh3VPQfskORt3+tnyBBBsIYWGkXizZ4NCXfrdkvX5iYRJBejPENi5ZkHutJovAzrPbzfuXKlCshl9yAQi8TRlh
# 0/UoKmZN7d75eJW15nmckOA1e5sx/czlyAh0S0ZjQBDqjtedGzV+uBJcPlJkQF6xnbRuUji3GibXZ8zTcBDcM4K2n0O+lMel1MPI
# kRoLeuBIgxrsrLozveY7JPz16+JTujqk4FeCV6lsdKmELlS1bmVWq1xlZVOrOmlFsV5nwHdRCpXVeCWLRCd1VZdr2RRFleR5m6Mb
# Z4dpdFhmSatFnuhMpI1Om3pdNqrKs7auxVpXSSVFmvJCNalc53VVtkJVSaokHdZSZq8cZtFhsc4E0hKilUXTZrKQZZaKJJNprUSq
# EUBkVVo0RVM2OsuyRlQ8S4u8QoJqXdY/OSRJaTJRJI3K81LUqCdP85KInyRSyDqv6jxTBRd1oVK1zoVM2ipR6zov0rJoa9EU0eEh
# OzewLNuSQwcSxVWxbjK4SFEuhKAWrdZ5VhRKVRlvct6KCk0VHI2VWqmcNwLc+ZNk6vtkvFbbM5LuCR9Epu2X3xnUTVkd2K8f3y8J
# bB0HdHSQnGDyfQJ66LmD5CgcANEaBND8MZ4O45FJ8J8oT868/qblGCJMe7rfcds6351cRTqoabBGAjuRBR2PIHsyKrLxSZvdftSE
# TC73wKMG0w5I74LMqTcIQDadCYHYfAjsh/YuCjIZnZN4CQTGmP4nm1No04OtXDHXMuWgD1B7N/WU54X83yftj8Q1JHFaBSxqBqRk
# iD718+DC6xT3cIn3y0s0xY94gmysrOnMGLfDiEwNejRQo8DulhtLbI4u4ao1Vq/CoKVpjUR8O6+Vge9MP/N/oqAC+VKjL8FH94g9
# xpQOg0HpF/nTz3AAKjMibhfme7jWm6hrCjVZh1b87/MdMy/FrFxvj6Rh2J6shaRB+xgfR4hJlAkFZEF4IGNP3pG0ytjByzDOfgPJ
# IHB3VhYPlaNtzMj/NeMiUBMUj2LVYVykpr2aJxHVeVa4gR9jmmdQX/8k2cw6hNhs/4v30vXSELIdCRZ11Ws/9fhLjYPXqUe7nT0Q
# rM9mc51YFCDFkXK1GB0tBs5mOMwLbG6Zbg3A+JNuzv2kRdARTM/ToQ1yjKWSL1oIp6+JF28oboIlIZJbCxtlwkAowbXXNDBotRvC
# qSDpPFpLZcFvmCDQYX51ghMcYzVrDwiJyT7GRUDZTL4P82KKRFieuguInqCGTeEmj8btOVUNj9h8r0ECz6gYikLr7hjnQeOVYIjD
# 4sBydd78QONRSNtqT+M9Dw9N7kH5cc9Qu1FzIvhO4OOcMnZJ3Hvcm3AGOshMpp0eOVCCjFvjEa+drGWf+MwS4tmcaxwj0XVHjJrB
# RWsbsD+LRewH5IFbt4t9IcXwnETghDwmLTfda5FAkTyy6eTyMncCYSwIXQI7SBkXUXolvnb8Eav85pnUCCv5fvPpRIL4OalOrU+r
# uLcZ7f4RqKK9PpNrRVKAgVpLK3xGEUT1xQkpLL8oyDXIaEgkbDwBkuYvjxcRnzsPULQGT1/eba4vSuXiFwpM7bzST53kApHC1eLv
# //wfUEsDBBQAAAAIADBkjV0NaQRK8BYAANo/AAAQAAAAbmF0aXZlX3ZlcmlmeS5webVbbXPbtrL+7l/B9nwAGVP0S9L0DDU8cxVZ
# TXTqWLqynN4eVcOhSEhiQpEySclWPfrvd3cB8EWi0uROrzMTkwSwWCz25dkF/I8fLjZZejEL4wseb7X1Ll8m8euzH3/8cQgPvJWF
# AdeicMu1LU/Deeh7eZjE2jb0tHzJNf4cZnkYL7Qs93Ie8SzTPnaHGo+DdRLGuXX2kPFMe58ki4hrg84mX2oz7qU81YBunIf5TvOi
# lHsB/PZ9vs55oM12WsDXUbKD5w/Jimtd6AkjsmST+tw666acxnpRpgEpLYy1dZr4OPeKr5J0pyVxtGtrcaLN0uQp46mp5ckXHmtR
# ssi0BChxP+W5Ng+BYQvXehau1kmaawEsIg9hSi/TgtzUFjxfe1lmaksvW0bhDB5Wnm9qn7MkNrUEGtZeLhqyzUxyAc87+A/pmNom
# jaDZSvnjhmd58c7TNAG2NpswOJunyUr7E4QdxvNEk5z8B9778H72MLp12DLP15l9AVvV8mHpqRddtZYgGnrjaSvwIy+1/CjZBPNN
# 7OMWZVbM8wvsJMT30V9frPw1OxuOBv/udcdA9JAAO+t0u4OHO2h76F6PPn3Jdz9fXb65elj8ml5ejn8eDDvsbDB0GEjPy5PU2iWb
# fDPj1mwTfbF4nG1Szs7OAj7XfC9OYlCWSH82bJD1Jo1JaFawWa0z/dnMYJHuF77LnHG64WbG116KNDNHZyb8s5lhCoqul/lh6PwC
# 280NIg5dM+6ma19PvSfTT2AFce7muzU3w8CwzzT4Cecay/lzfsG30NjKcmB5xVBXqv1FX/wBmnnmTKZtePK/cHouGuegMxGOhfms
# gPtJwHW2yeetfzLDytZRmEdhzDPdOJ8wNi2JSkYiC6wDyD+F+VJnoGMerM6mGS1vvQZj0aPJT/bUioDNcK0bRo0Cj4BGnOTAghcH
# gtP6HGIBxLYiSMKOEi/IdPZHzKzPYI46DTUMo61WW1BJebYGneHw8ZmW+0xmJWjiGsIsjGEVsc9h84LQzw1i5tkCE9FZGDDDccKg
# JIjL5rFe0DV+cK7s1Aszrn3yog3voQHoDJyFO+rdDwd39z23f+MORi5pICtFkDoFkcmlmICDKtipU1kjbIyh9j0tefoBePr+WVF3
# yEBJX9JTBIZdtzcaDUZyFHC5iXJHzi7emPmyL/miT5K5jCiBGjQTHw8GtzXq9S2okgKd2fhgYDzoCs0Gy6ENUnYnOk8aOgpphjlf
# 1fe9Sl6aCzMnUwO5kDuO1oN7TkamCIk9J3pf2W9aW3dwN+7djd377ofex04hwtJRiH0lWrDtEzmPIdxLFi5iHujJUwzOPQwyEzyJ
# KX2sGwbOHXhP6QgqX8tHDAJs6bcgRPGoxc7RD1v43xvdsJb8+UxY1A6ZcF5gM9Enj2HJ/SBjNky4b0PoWzswXkc/b+F/uvHq6vLy
# 0jh/e4k/RGOWBDsgQIwyW/DLkjVPKYwyezA0mWSrHzC75NBkcnpmyweTwYwhbE0nZzY87mkClISHm+pgZAKf/6TPdjmENYwqsBId
# JGOYpTtGhgzw1eTDDFPGNStbetc/vaW1B+ECWNBrO/Ly7UyC/0mTrRcx++WAYZMVzDK7eNzv5ZbyaJ7TxGLfktlnEByqAjh6CAfX
# 1iWEBTBqm3kzn5nKwmAapaL25EXopS20xRS/bPbyo5+s1hEHdPGjDVbA92w/3QsBzpxKXIJJS+G0IfJzCMVluJnR8iIJgi5wIEyC
# 7IAlIB9yEmZjUBP0j4kwCkk2gJUs8xb8j5gigsbOZ+cz8NV/xJLxeuj6q3nydGf/FadPaRIvmNEWdtkhzqBZ2ia1av2bAolJq+TP
# +FoxY0RH3JYLA/Z0jo7gpFMVYiZD+qbtVL6RFmdWdldtWX2ple2DSSq6fXKvTqyfi7X9nxdf8dlCg9HaHTZnr96+aYMZOsyjx2en
# 5r4mzF96ccwjd+Zloe96r9mU/Bmbh89oIS1pcC1wKlfA/Xf6lOdJ5W1aMVloUM/TmnOBhsKKwfOWLdO9sglyNqiHAMBd6TEOhpXG
# PjX/bt8ECCZF38vuOuP+p56L4u/e9jGgALwdD7qwE527G/fDx07X/aX/P+MH0Ex32Lm/h209A6wLuUI3CtEMaavQAbluGIe56+ro
# iQwb/7cobXDoEbinN/AL4t25LIYWbWKodJplRmD5S+5/cQEtrze5PmELQuqojpAQwS9aTAs1L8taRAlkluUBaKRToXLT+3T3cHtr
# onMQsBnDDlB1Xl8CDhXYsWBKbjrxZELaYZLeVCIj/iwh9eIAul8Y5mZJGv4plYi9E2kaOy8FYbIOGQfa7IFpQbrT4LFgW1rDNMkT
# P4lan2AeQfr68vqn1uXr1vVbtq8CRmQQUA5hXeTTltxNmAQsLQzBbOocW3YFyD469ZzLGklBoAzQ1ZIMqvPRO2JK7bQuSjnJ3+aK
# g7QCh73vjVkzKTYc3Fdh7D+gDbgLwJT8XEvmKg8myWbwS0sgoU61ZZIBii+GCV29S0ZypH6wuA/j8VC1fQBEHvHUqCcHQhdED7em
# FK8889WrL4W+Iu/FSPSxNTKYvBxks5D3hVHggusBF6SXPBoWfgKQ+lgo6PWbSwM9Z3qcuAB0B9CMNQD9NQCo6zf03/mV0fYRTUuJ
# C9RZ0wOTMeOImso7IB/4V4XcXyUBt/2P/XEDOQWhMc/Mi1YZFKq5PG1EJUA0z4edXDApDBsWqpZhaJT+12Qvyes1+g+jWyJkjoVI
# 6eVk+jDq3MHKRrCkA/qoDar0It3VWWUnTFd4O6UnReXh6enJWlAZx1uHGbr+iwS91/XF9vXFBmICFi8gOD03ZmW0qpUXRo5MH+iF
# dlD5LRjyBFpkVB0COoLqAFfUoDA4E4L/L0ZdIGOh5gZhvB8M3t/23E+9Uf+Xfu/GhVyjfwvb/t8P/VHvppplio0mOoWgwBFEwlSK
# 8Gp66SIjD2I+pZCdyLpEKUQRHM6dqzZkHNUcAzddNBrnrCHnmNj/LNNnGeOb8BLCbuF+EOcmSZRdIJ8YRrzUW2UIoWJvhSg4SMMt
# d0toAAEnXWxWsPvUq4IZyvVhF2jF/1HGL/v9fl/zCsIW6moCyknhxTjU4UPcdFgaqQEoso43gHGotIA7SyL+Wij+NmbKmgEqSPH5
# 2TmoJOVYP6oqoFS+UlCQ1hYvKJ5nlSQrRG6oAIbxmZRUAlulqc8nTHYw7I0AzAzuQDu7vf5w7PbvPnVu+w1KSoiOiE5F7gRKCy5v
# E0s1pFosaA8AimQT573nNThlzBZkeQ8SMaxH8QDBXpBbquppxcmTDu/4jPVIa5P7hhVmyTxJV16OkBqgCFVNEY2bDOt+4gmn3MBX
# BciEwXXFgu7HndEYrG1fGFbmbbleMZq1A9xfgNrmoLCtaqXZovDefnTWFkYgN9vMARbrzMpXa3A3jxapiIvoo5oJkAjMMEZP51w3
# VRJxLOT1kedzfV2ipihZ6K8ywxb48lVmzqNNtiS0VXYijwx6WyA90uKDGg03yy0WxTLRrVoMFFsPdin9FDx1R73OGHInBqGBgARm
# tDjMddGqXbfgAoyRHFSyLp1SRaZkq4I/gOqVjkdG2qNfqNFkoygCtY8Pd51P4DE77257DJygqVYOlncAGsSWnh1hB98RQBuMVUQA
# 3yrij9EWOVId6evUr8Bex0UJAq6OXFRRjJbaniFiiBBWvzDY3Rx1F/RSlqrZvkjrlxNlIJgXOU5hHPLB/di//9gZdz+U4JK0qhj2
# SQWjqVOn1Zb91DorHVGP2hVRkYS89dFi4Js3C6MwD8HWCpbhq/A3XuxFuzz0sz4GlwiEAxqnADa6UwgXlvSjxSBRxboBkWN07qPH
# wlCgnJbItuW+dzvDzrv+bX/8O5ryPVrxsTjAQo8YV0cCBYfQnnugUtVV5M2il+xC61YuZVospS3JONSu3J+StBdsMZXPeDAqSnVd
# pA8UEA7KwdBxC6rlzSJe9svY1FB0pHtrHFq4PuxOO9iuWgr4us7t4H0BNZjZSLPiQs2/Zt6Um0ZOIKtEAvDUzqHnVkdGOuusQON8
# 7+I2ydxOvMBzOXAn1BvNMA4c6N+Snj7gUe7pgbfLnNckiDR3oEtD8/XPFaVdrR3lgI42P6xoJdohEb2B2ZlNKAhfIZjALOVHeMGS
# zYLfwFTMfm2yLdhPchuuQohSV9dguPTBqUFlcLnASR1WpA58qugIhC7IvwNVmZevVNBuq8DtTLZU/t5iiJY9kPhW1dgpvKFlwYJV
# FsUDF+XiJjPQ6y3at2Rx5T3rijKWcpzIW80CD2K/AhRyxKeQP2UCzF4aE7FiNAlalyQgokCMAU7fVvt8hV/VyTBMigo1+Ui1E9Wb
# MCMze2EQgLFaJERHz6R9AM4hqSekIKVafkFl3swgEX9YE94fKDnYUtTNrbDNkmOh5TaamfwCbfNNFP0GkTt5qjQrYUD7hsj1YsCx
# Aod1ZVsx7ekeMBxCAmydYgaUrRgWgGvY0YmNeD/uaewPTP6md9ftUaWp8x7eBx+HnVH/fnDHKlWtBnEbxmEMgEi1i0LI/E8bFWbI
# aEyg13QQDkGtGFUD/3i4B40hFphWYcxVIRW0ckQ2Ab1+utyDQanxjtCuymFeeRakF5OIdMA4Ot+So/Ck5vCUKGxQwTwJksPDVUQ2
# 5ppOZ4/drUWkdeMoeSji2uMGC5RknkrzKZboiLnpiyYngR5+EvubNAXfBBt6XI6oe22cXp6ovqhvzCZ2S8y7TjnxkCESpencTVxE
# GjdJXbxAIVuApTKN3aMHAowQb/i3LE5thVofLk99+/tXoihXF3OS40fngOr+e3bLfqw4NoeevlMeSKHyOnXUyyEdqQUrWMQSzB3H
# leFp6mAoArV5KnID8PDOldEQDa8gotY7QUoxKYLa1KlTrvGBNqB249GomUIo7hlA1NYvTXR92Ncw3x6oqjxtPuktSvwFoSrdfV8U
# xiEIPG2cexLa4fnb6d44lKRg4VjvcBVpeYxcRuLjrvizrWpOWugrq2SV6UQ9YkxKIGRSUJB+OyfFLD0RdUBHBCuR1UNIUgGiU1VE
# xM0l8dc83k+izSr+IEcioenXwkZDmDgInMWVgPIbyh1TqS6kOEWH8gtSEPG4kKEIyfv2SaveSjw6HA1+6WO6tq3KclsRITyTjOip
# nHRK5QrWUDZp3OJHFGFFQexv8TePjfsrE38XVfnA29SRSz1oYvnhZAJCd5KK3KMKB8MMkvSFM6EySnmwLzWDgh4OxpANjhoQqcBj
# VIycsM/JDC8BTKvXXxQ8pHiJPcjLzwG+BHS6k6BHSwE2fhaFGKPw3iLwqpscO8CUq49gugvEp6JOQUzlJVMiEyCOckwxMUc6Wokh
# B08PU1c84gq96B2Q6harcw6Xe4hOYC4ptboqkL71nj0/V+3a78lmDOLXRCqDXzrDvgYiESmMjZe7NHkdSY4xpOL+GzqlfAE+W9bX
# FniugNalKRFqYpmZScITOI9wiUCaNIwu/sGEmQbOGmtyltZTtxSp3KDhqaAmA0lgsSPHBvtgZXkQxlaYeTnWKWi/whhP7xjKGBYF
# Zvaph8c2pHj8IuWbDO9DgjCiHd6NhLdq8qZtSD6gnml5a7J6vVHwpk5QNUgbbK0sj0PIknOyY3PEFKOWFpWHTgdL73c+0u1ISxsv
# IedXLimjy5zyJmaLx2kSRZBQAN2G25XeHNkVtz9x6/kzHsaFecG7hUdd4rCT9gaTedBsSAbx3AsHiguY1hG/R6dOZVUdBxQ3D1vs
# nNYzsV9fT89ZS1V3sB7sfMO5qyCHsFlWGvBRnL8y5evhodVS856LB/wEtNGM4Zu8SfnVo9rygLbtzxeHhyNtUFE8dmlcM+aA84VM
# GOmwH7RAagkWSlRbWUoxDkopqkdRB0M1UrKyUWtKInLvfuW7hmMwUXKMkOJR22ER0cYbs03nclQAL+ujeMUBlJuSX4zmeBngB+ft
# m2YFQM1AhuWNXEv+RvdTU/Cq/Wj62zfakj9r/hKSI/C8KTiOWeTFX9Busy/h2kATa5xPncH1Br+IYzcQzCzx0gArbmm6WecG8cNY
# oxLLUheu6/jKA+zC62vaIbVuB9Z9SrB6WUY20feIp/rlFcFLowsAwaMrabYqERREdbyTQ/BZg1FMq9nZYdQ/gqfKiZtvjOZJiIkg
# c2RHQgtvpm0qWTfd4zNOUjnpHSqVH4EGBkOqdMsjOiret08stgQpIrLi7b4SfdVqITJ3TkswsVeha/DO7d3dP4wAdk2wSlMPx1X0
# ZZR1mwqh6elVNxfpvyqH71pqAcI8dJWpW8diRaoqASuz1RHA8drdh7uy+om0VVeTQUCAAA0aTzuiUd60a2tzWP9Sw6gzg9lBMlGE
# wPS0MA6AyaF/AvU5NiNEsFIiAAs6xRUlhw1+u+uN3F97v9fOOc6+azRdMRKhuXPr3g3G7vv+p94d+/uBq+RiHsbfDeAyzmO68A4m
# x/EoBub0ly7dhiGkWEtBP5doE3HUYeIGdJzPhyp+iKGgE1IpJ7YbywZlu+UFgQ5P9c2FqHoyxSVBSUCI+S0hc2Z/Fqj4MF+N58nB
# TV5Ib3dr82AYvXcJ0lHu9lnmhPQFr14w46iykTbdahF8OWnFyJXMQKJt5Ee9V48bZI/Giy2yrdn2/WWS8ZhKzwokVyrPqa2nVJug
# JUxNeKksaUrneV7wl7IWFchDiYn5qHpMTKjvkazd741T+AYpnnZljw62VywAhWZt1nSO8VI6LugVuX62dYsMm51mSny/z6lIqpqo
# FiJFI3v04srQUnBqy4SGlD2q0jxI/x+PquZpUdt+nJQv00q54nEiyxBU8hDnoqJWJR7x8B1wRUmlfJvuT7vP0jD14tapcAXy7ukV
# SK7e4CerWQhBGtuMr4edoHYkhYinvDvQIOmiesb+A7OeX17al5d4TOVl6gLCNx9pEatfLZ37yybNPSiJBYflMPywSJPN+t2O2bJE
# 6daU+/ry8ivyLtXcX35ddvjzp0MdKwoPkSYMamdTf04EQ7IEIM97wtUaxohExqheoSSUKTs98XCxBKXt5ulQ5tMPcZgfjJj+JZvK
# dQGr9xLUOH+WAKddaX9PrP4W5st3Sb78iFbgZ9LT0dqMau+RgFqFFMRrNVaVj5g1zJIkUmQIinS644cOXu/qdD8wk7w7KggzA0j0
# sJ88DJASNEs2TiQBGPwFg2p1jnQAbiDP0asY6eybCBT1IFnfgF1D3CWrXnjov3MRpwFYbsAiJ9jh5WnXSY4kgKBbOwUYRHr1A+13
# D7e/CunV56LXosQqnA3e4Ctlp441IRNe6cdHp6rZpepjqdNHhUOjHSfU6QQh2eqKOyiwzK/Skp/U7MOiyVGfitwAcPKu0i7nKW4Z
# +PnGi0aog+AivMq1jlIvC1kgfCachx5pW6kbHrLagOdEvYkGHq29IdgdkRQ7bBQpZv3zv5zKt6bZi/VGUae4m4B96LrEvYeHqbhq
# tcTDImOpnPKgdNwZve+Nezd0UgrWKU20vJbZHcAjHqGO8ILm3T3dqVa7Q8uoWL64Xn1IuqAlSA97dzf9u/d1QrWRsk7u3nTGHcLt
# Re5SQdphthRB2/mee3JN90NqN+JGvfuH23FxA6Q83ChYLW+JqE8mqH0L1LHSJPVTXMRDEUWaDHWluI5uD14ei+Tq7BsSzVOb2+l2
# e8NxBw/C390Our9WBCgyxqmj8sD/F8E2zG/W5zfLIpG8fl/9g/QLWTiq/v1DUR2mYrIX5TwVaTFWe4s/PscQJP7AXJtD3qp5ItPG
# Ar+6Hnd1dhbin5aIq3tgvq6LlzVdlxV/pozVZi9dbCdXeNsJS47iD+GYXf5JXPlXr9ibP4e5Tnc+5V+fW0P4rVcIGeCU/xdQSwME
# FAAAAAgAMGSNXXQ9/iksBwAAJhAAABAAAAB2ZXJpZnlfY2Vuc3VzLnB5lVdrk9o4Fv3ev0JJb5XtbUNCpmpnt1PsFqHJDDXphgU6
# tVPdvS5hC1DaSB5JpsM8/vueK9s8NkwefABj6577OvdIPn/2orTmxVyqF0JtWLF1K62+O3v+/PnUGZk65nTRysVG5GzWG7NUKFta
# ttCGuZVgcr0uHZ/nghnxSymNyBhXPN86mVqW6nWhlVCO2VI60QbmmcQt4/Aoz0XqpFY2Zh+sVjEruFvlch4DKWZ2a88G/xkP+rPB
# Vfcu6E/fsxVXWS4sezO6jgl6zWEqbMoLOP2l1E7Q//VcZBlu5FIJNjeCP/q7hdsi9Dy3Qcw8mhEf4N8yqZxQZLDmOZJa11hSLWOW
# lUUuU+4Es+lKrDlSy9iTzNyKUJ6EXK4c1sNJumKFEVaYDQIsjN7ITBhWKgkPZLSW1gKSbSz7VRhN5pVVE8be1dJwqY6MaudSWSd4
# xvSCZbqkkqe6VBQpwS3gfoXQhdmyhfyIMFIUTKFr+kkJY1ey8KDiY6HtYZArYOJ5vHOX8S3+Gf3UyuVaOgKfc4dYJepUULHQ0AWX
# eQmXHhNYC5mLli1EKhcyRQC5E4YsC76UilOfWUlu5wiZqr1z7/QjGMUyYQtQBOFJSynhAghgEmhh+NpW67BMSZ4TcIa0co1y3E7e
# MbnPp6VVvo2ZAmENWJrn+glBOsfTR9wAP8FRkBr0fTIafnjqq7jvSANsgfEkrIONZ6wRG2kpD3LwmvG5pTpk1DKD9qA7jIpTt+PH
# 614fOXC4KvjWB9oMyGv2Qc9ZCm++LLmGj17/JzxPtUolURy/wlfWCFMqfFPtCLZUqLnON0Twxq5KdQ7CZ/mWos3RQEAwzipS8IKK
# U5dNLCRYKTdi34KqqIjerImvTYuMcOASZUtgKEbFpCM45FfClKjJMdAZy6QtiCxYdzgQEvXWha1zSrVBeSkzANsyTYWtHtWsIuSl
# gC9QaV7mjzRhPp7SKN+WeiTiusLgak05CIcuDYq34pQ4IJVmh1QhaCQNEcLYp1vfFGpyilnRjvES6mfkr6g+UlkshKEmNx1EoRXm
# 360Y0pdZFYlcgt910HwpvOhxI23DeAw22a6F4yALYl5IA4eLMs/ZmFfzQiNXRet7SZO7pNmqOGaIwk7vlMOXBFrBc730pSH5MF6E
# awayNOdyfagYSJP7uaoxd80nLvqUUCiMCSll8HB2Bp4whCIX29BGl2cMH7lgVCIj2lZwk65CE/yXdgQs83PR+e7e/vUvQWxjLLmu
# jegDQbOCved5KQbGaBMGMEsmg/FoMhtMkrejyXVvFkR+PeXahT1YmoFR5CMkr/rxd/0YsfA+u4hYi4Xti2jvqgkvFyokgOhZly6b
# /SO6/DSCyeDft8PJ4CqZDaazpD+4md5Ok/7o9qYJBHBcbcPNs26gHwPSi8PE7+3FObIN/3VpH2Xxu9OZju7nQawooGHkt8dNLGOF
# HvicvhzD297wHa6nPw3HY/yOJslsdDXaR3OHnSqUJ6AfkC1EMzREmrATH6V+0Ym+Ov2b2+s3g8nw5oe904Ntut0nnRQmVCeye9Y9
# tfKbGzC8GtzMhrOf9wEcU6Fz375vew4cUe1Z9846Ex4lHj180en4Xe8muR5Owb7+j7VLSu1RbOMNWVF6vwU4VzgbXHa+j7Gb2fqK
# lCq4fBkHEA46V4jM/yM2FPU1kQIXf7Sxr61teDAQn+R1zoILeL0wAfvT7HxEX5HV9Pb6ujf5OfGI7RLhmDCqh8srKFJqtqLg8qhm
# VYLNbd/YOFB8jb3n8u5E2x/+qITCinxBVdpJxU45qpqS4NEYsQ5GN7ho/N29fPDPUw6d7N6Fgd+RW9V+S8cH2/a7WSq8YhwITYBK
# 46zB9ks7iPSkqsRhUB9sDvF8SHFQ2X1OC2COLQAlyE6Y1xnRppxzOglSET6Duac3YBuqfALrvy8Cds5IC07B/ZlUANWT7jOQfuG3
# QRLVT6ZPuhxcVH++CXF32D1qMar56pgfnYf4xN2XD19Z4TnPWrbEe4LZHjk69+cM9hIsqi87p0rSDBIlssMDhDoC67Tbne+BRL9/
# OwXzfyrzsJMZYhU685EOD5h0TicGDJafhr1W4Ax2WY9TvTbaPRMfU1G4Ay1g3DKxt621htRDQEYqH7WA9DDohuS6EpHQR1OtrIOJ
# oiMgHOKwAQXNXjH4oTcbvh8k4950in2PrGuzfXi5Fae9NSi9fn8wRk+TN70rCBahVObHzsaj6dA7691cJf/Y++6PbmaT0btpFUR0
# doZkk4RQkqTbDZKEjuVJElQVoUruYrPd+nWzPcZviNfNNjfLDSgXtelIlTi8gIQ4Imo6T3WD0i1afw+iQwknjWzson++8ue3Hc6r
# BwTQajXKGFweaORxgapU6RW4nZXrwoY78YzpVduIhNtUyu5bjtV1T77U+Aqz7ia9mnUpMOtw4DPRa7rGe5YLX+3ZgWhPyacPkXWi
# s/8BUEsDBBQAAAAIADBkjV06/8HPBJEAAHTpAAAeAAAASEMtQ1JFQVRPUi1JTlRFTC0wMDEtdjIuMC4wLnNo7Lx5l9pKsi/6f30K
# TrX7VtXBVRoAAXZX3ysJCQRCEhoAsXufWpol0IQGJrfvZ3+ZEtTksvfuPvet9/64Xss2SKmMyMgYfhEZ4i//gZR5hphBjDjxrmEa
# uX+VO0XjnnHKpJEGqeMaQXhVRka+aaDd7hVNTiWSGwqPI/qelhlSFeV7TlAZ/h5Fsas5IyucKDziD+gDekWRCvPYsS2n1bPRnttC
# 226r5xpWx0AttO/02wRmu2BSC8PQ9hXPzZmn6pF2H8MJ2+q0iS5uEm2zR6BGu426Hct0bLzt4kaPcJyucyUzU1FlHv2iSPMvCOIF
# hV+aD1YSIXMjNDK0g/hJ5NxbTlw42QO4fSXJ4pih1cdX1+9tC4wFcw0h52VeXc6MELuSRVF9/PRtRD9VK3xSVFJlnuDVL/efRuKU
# QR7CxDJCJC+MwnlNC7GMKDUCL86RTxeJfb9SGJ59/HSbOUaYGoXfuL9vXH9Cr++uRqQyAjdy38A7RF5G4DIce934Z8MqwWbYN42b
# xr2L3V1NxQEDWMK+3Gdl/P0qcBu//db4BK82Hh8bkI8yb/z++9dG4TvxVaNRD7h3G58g20gI+MyL5wENwIrduM8aYLLG3wDVV4Ou
# v16eBDfhCj0nfyjyHXi48T/+R6MAatG4jxt4Bzz2dsTbJzMnL8PioTgU5yctozg/8nILPOKEudNwLD9p3AgJYMxKMtuxGxdBNoJ4
# B2RdBEn8cPO14QZgcc4hKBroFfj8Wg7/AeTghG61UECu2j9mKYFdZwZPyogEIv5y/x0Ou/4EBX/9Io6aPMWL9IQZfAHzG1bRqB9p
# eKWR2YCvbRlkjg1YqKjjaMXLO/pQnJD0D/y8o6TlQGZfquH/vGzeP59HP9OoSLhJ1rAiG8ihARS5ESe200iPhZ/ErcaL4jzrlgs0
# c9MogshJgAZZZRZ+bdhJA9hGZMRgz3dg9WC668bfEdvZIXEZho1//rPxrebs+lkGUZDnQew9Lxyw5ACdNMzQaVQTXJjEvja+QxKx
# c1Xxdu80bgL3tplmieXk+cPOyXKwefkDvPuQp2FQ3F4/XN/9hv7+Nxy/uwyDk91idzevmHnZEAFOjOPNZ26+Ajk0jLJIIqAZVqNM
# vcywnZvXPF1FGzvIGvfpRb2BtPPrK7iMRv/vL9egKW+ur2q5AcXufygOI07A/mUfqWXDT0I7b7yb8MIKDlmRNQGYebQpnCgFVv2a
# I2T36dvZe36//3RrAxts3JeN5l/1v0Z/tdW/jv46/auyurtfVn+Az0izIC7cxs1f83/EN3AmTQCb+daGH4ooBRxEuw8uv7P2K+Dc
# hsyjmSTFVZh4t3ffGq8oFOe/FaXXzN3/Nbqv2Pvy1+kXyCCct5oKfvhP6MEKBww2ag7feonvwHTjIPchscqRNjLr8dP/BCaSGUA+
# DWbJqV+f2XiOPJCPS6CBn2sDrT5CAVeXqsXAT3CO+hajaHz9ES7iMhtk8zzZ9bNDOEvz1UoyC/77rZ7ky/1ZH76fJQ4W9uLL3gj9
# xzs/XAVja5f4w+VKcyraUFaVUGqBVZKpL9yAzWpcsyTHN8Igdh4/8ZzACGL1LJDl9U2DkeUrE+oiFPNZCp+AZVQPfqovXIhVBlPd
# ACuX1UYEDO6xdmO5lQUpmBIGprPDeazEBUJB5jngTh2Nr68kUudFcvBYryg1jmFiQD/xyhDPQ66vLh7s/jnkvdxs/O1vN5J+cxVE
# aZIVEJs4RPtzwwcYJQzMz40g+dxY50n8uQE9XnUpP+afG6cgdYPQucofz9cfJPD/Lbj3ADjd/Yb9fvcAA9+TeQSqf3v3FbrerHg0
# b/4R/wWE0ccGiBhnJp5qOYCLQG2AkGL742GMMHgeZPllvHnMzz6umvsOED1/B1NAn/e1kRn7x3pNDwDk2CDg2c6teXPzsE6C+Pbw
# G/7l9wZ0+gfo8qs56xngNgOu7z7vjDCApvioZqVzd3V6PC/8YRWkLPj/NkgeKLhETrwFxO7AQo0wTPaO/fjtxgISKJLsyYiN8Ah8
# Z/4ErMwJw8BzYst5WOc3n/9oTOVKqoFnIPhECiSvqxyt1ICJ54aMQDMPkQ3GGGkaHh/SI5w3gQDLgg8nMfgeA/+5c55AhAjc8xAQ
# pAK3nh8M+X5l5LkDdABA09vTQ2xEThjkBRDC4+N5SQ0Y1UInfn8bXjoPubuKHuF0D1AfczAQKsHtO1KVlF6IRS8U7r/9wBXcnviz
# DzcoegiAVwf78uWqYT6e547vvp7nOivtQ204t+bdg+8cbCBIyObjo/+1cfuxsuK/3yHx3cM+A9OfFda8u/rF4PfrefPoz9Z8Jenn
# AAAAQgpieFw8we3NK2dwI5dxDEFADYgsIOpK8YA3OhRl5jSqodUO5Me4MA5AXR1rk9+ckcB99fXFspE/VL4Xx/Dy0HstuQYTX6DS
# hVAFsv40nbMCX4JU7a+eBVBNlgNl8a6v/tKYV2TBTttOCkwY3H+BRBVVAPzzEngfABAa6zKvEdpN3jgDmzO8e3jj8X5G753nu7i3
# zPkMtvqP/VrhHAro1gI7f8ycBxAzbKDDt9nNfyWbxu0/7OYdoH7zOQcTPkzvLrYFRz9WdhMZKXBb2efMiD3nFvuM9e7u7qrtBQ/k
# jpFZPpzsLw2YGzbQT89TfTQm3wRpCoT0athnoFHMTONkAMhVRlGfaEZQNOVpyilTUqVHN1Ad36c27yH0VaNWWA97Anj46ayKV42/
# NMgKBTfsIE+TvAKq55tfwLWsONYgxEbKygttAG8p2EUH7hKw5zQEINwFcRiYdZ5AdASSkBDs0MPVOYLV+1ZNdX+eGUQ3CMrv6Q9v
# Aq2BN7e/HgS8oht4jRJsRuXCGmx9588/5URwP863/hcw1igF0QAgVBgorp6BVJIFXgAsAgKhv380K3KWyx+syrDtxnnkH/EYRZUA
# oiqIwwD2wk29Gf9HeblMDWD1n5785ZkiKYG/+sVDz3pzffVLns4J3f09MGLLCY0gftxhjfvT22kfTAeEEahBr9P/n7P6Byx9eBuW
# PhDoug7X74gDmmAVQ0594lnlSZlw0pMy1QbArrB6bRbYPWC0MMeystB9dA2Yp18uQ7hRYcT6cmUnYJ/BmuPk3gcJM9jrTf6xeM7u
# L3SM+PniVVU5ODU+3b4R7NtBHwv2rvIMcCWipAI0T/JPEKQrj+j/iU0ygPPJIFKP0o8278OxL/sJxPWj0M9QfIg90eJUEgFqVwGA
# GjxxisiTcAVPLLdUNTAMoExF+RiwV9WP2hECDQahztkFNgxuVyAZfTyneCl2v8MesPs8KcEar8+uFeSfn8CgSjlgrgsLNs/fX7zs
# ryUKHvgTMqxYO/NQh0EziK8h0QpegEkuc5SxsQNODHrtmz9FO3N296mRAeUbMeTgI4o+CIlVQgXpFQAqXzXex+Cf8PdxFIYhOP15
# CP5aeZLbmxGIpMDTwqy2gj+wDAMfAhDBKrMMAoiqbNhI4vD45QZExjS7Td8kJr99wXAURX+/g2W8FJZGAEC4vatLZTevRVUBuOpy
# JdCPaBtmDmh+PWO4asV1OKy5AoIE0SMGG7CJk31cl9hqxbogHitwcoCEGMgGRIPKYFIxXxVhAN0AZGIb5wiSpCwJwwhQAzkadMFh
# WBdIYHTNgh3wGZ7TcHLAXl3Pgwr5H69LUx5wJKX9qjR1UUYIuKsS2HVdf/WSxAud+2r4fW5vkGrfrt8UZ//MGGCRwE3+mZFJWnw8
# riqvQbM6ND7ZyHkFdcXzGxB6pUISqY6AUdpfPsFP4BETbPfmpXAGRE7zojZ4AvnUQH/E/lgwUKf/47nM10IvI87Vtmd7qC/fny/X
# 5oD//X9g53Lka6po7WluzjPVegMiDLCjsPDBbg+BAUJ+hjhMBYAWB4CPCuZWddG6HHp7+2pOmFTVG1gt6Ed2QXjx6xB8b1gQiN0X
# yQbw9Wqh+LulwEfunSxLsgoy/2Ihzwr7ihhYUnAu272yoxdNbhgFLNIVlxX9+UW1Oxc6bhlbkELesB1YPTGdBjwioKsTgqmVAocJ
# 8hAc+s0sWTtWAVTjfD4Bc5vM8cDD0IdXJxPwElD/yCgeb2DWdlt5j88A9+0Cy6ErGPhw/kZaVgIgAQPx4LsRZRa8u+LEuyBLYmiv
# cyMLoBzyB6jyEJarjPykiJpMMzBKTTn1X31Y0iieo5+mpMCxEOrXxbqP2f5slkFon69lYAFApG+uwYOZo5QANXk3wVn4igPgsJ2/
# u/m8vVOAVbLju7uRceCgk4rhlfKHmaMg/tVtoFYgVcgVp4Aalt+9YMZaS2t8UKXZ1y8q/Pren9NhxUpgEnVRqReNAn45qHKZl2Bw
# UdhzfgSSozqRAc9dqTLDnAtzFzTwl4aQwPlAaLRght2o0FaZNhK3ASPzJYI8NARnf7ELWNBoGI0YXIHh46HBJ16V4x4bYGgOMAh0
# Ew9XMIIDNZhyMIID5Z5KKgjhH+PNiwURKPrvY08IPAHoh2jEBPmr5TeqsHZ9qU6CT1AGFRioqqJQ3ALzBCuozODKsi8DrmD2WcFQ
# EBkTEKc9p7gvs7BRp093MCl9mRU4+ucJ62vP2ezLRPkxMpMwsIBpu7B44cOYAGFLNVnF5+t5KJkU6NHLPHDkE8Wwosw8Xjh7DX7u
# zhDxDC+e4ISPn1499Yz84gtDHwO3++d04h4KOYcVsLtXkPBffPQ1EgQKc39RqPszhAbBE6btMjBeEJ+OIO0GmpVXpnxOxKu9/Qy0
# DdwHi86dAubwuV8nBg3n4uAr3ATy9Mpk2PrRC/6piME8z6ksGIy+5MFVMAOOBV57TvmBGj0/WqvWPgAxCgRysIFBVRysLB6g1B9s
# 6j47LwUmDPb5NKFGs/9f2cLr5fzCFmSGFueMrD+9MYrGi1XUWfi56PCGo0ZF+sf7F9bq+7/KNZ8ZrCzhA55GDD0RNfWZrf+GHl52
# 6EUZXwH/Kgv9j8Y9PMz7g7FvDHbAyar+xIIMbfTCrAS+MvIc8vuHBgy99v/v3A6cInIyz7mHxRswQZDfw3AIUwzACuzYuK6Tr+cp
# JE4QmEHVzPEkiDCtpUHsF+UrWJwDynFJgMo4c84VNh/WGgEzxwYIahADQuxVpRcQXj1DKeRydgB8ROaACeoHoaNIokYaxDH4DPn8
# DLMN4K5+qFlD7xLCLOtY+4IYRClSkniOGTyi0EH+WHm+HF28GMyrQ6pLdfsNVH0G1peZsWcs+r6CDpTzPUMggj9nqFbj5px/5qV5
# riV/rk69QNL5cqADzyqezzZuAVaI3ySld79dR2VRQYD8GuSoNd3Hb4eH87nT3ctR0wudh2plT0Dj07K4/e0aaML152s7cF3wH/Ap
# RuTcwx2C307Xn18dQ3y+hgpRjQL/PO8e+Py8f+BzkSRh/qpV5rlcnwIGdg6U+O9352Mz8/of6HWVCB++P5/QVKv42+WA5nP9/f78
# 9eb1QcDrE6frZ619UVgZmE7dIFKD3YHMsWrdlFL7GbhqsNfbMnCKt1p/f/8K6b+o5x8v7o/IQ2/wl0vAAkbxKtDVDraEhw8wm0my
# r42qL2Ef5NCINs6lKaIqbgNyMbTY5+hVn1IAvQLpYBLDUeccHK50Z2SVkyY1dSTKT9wAAPmfaPcrX/9Str4ZgSSnUWc5Dfq8/puv
# Pwyuq9U3rzuxLtL6X3AA7BTJHGh5L31dr8sSsIxseM4V8LqPP6jSy/n+m3NnMPb6itZkGazpsfr6MvJ+d2kEeMj9Z6jkND6dx780
# 71Se9XW19jzi+p9vu7VqX33pMXrZbm461VSS4pkneFgP1gJyK57nIOlzH1SVHL46Er8QqJb/DJXe1nKcEIB3qBGXTpvGHjJ7cXIN
# 6VmRwCaeyzzQScI9AVpR6VVlQG/PqH5qQlCW5yaS546JtxWzy0l95a4u5bMkrypol+len8j+qWMt4LyAQ3r86QHo10aWJD+736ru
# l/FPbrfhbaAs+eNvrwc8QB29vUNuYMgDKofYQHQVyzef30x0g+S2ZWQ2MjgPuLn7DLkBinOpyz7+9nt1bHzepM/1GXB1xH+WyG+w
# HsrXyn3z+5erBrSqx5e7FyW/+b15c3/TPE/UvAFaC8zDzotHIB8EPgS0BaSs9iNbIy+g0eDuQ5A/wW2uTqrhtXdH03DI6yLku5Pq
# +tOXemK1qqZWKvvlssAH4OCc2L79dnPm7ObLZa03Vcni5svNxY89wbQziKu49AT5eLoo4833u69wyUEMKVQEAKHn8h/cI3gB8g9d
# mQ1XBS6CRb08VY93q5gG1NGxb+0HL0zM2z+W5X9CYYKo+aWF/l7RqUDIi+iqlMF9gOu5BRGqeMqDk/O3x/Z/Yihe/1M/1TAf3TfS
# rK/+KHXzYzHDzXh79P/1RfJfq+rhWQrV5S/nK//aXgBJ1NM/nZEujJ2XKc/F5tejXtcawDzVAm6+1Bx/v7u6ha2dN/5zCfr+7Kjf
# 9iNUxlzZvl1GaX57YflzUB2uP+J3l0r6B4PqhoW/NBR4vFeDxNoV1nAKsO1A8Aeg3mWD64hnZGYAdj47vkRSmBY+VBgXHiFWTvfi
# bK/2PpiuwbHK43OjLDT350qv2/hU9VrWVd43c8Dr13VVt/G3xt9u/7xHfetCL0jvynr8Fby7HDr8Iz63D73yiM0b5KZp/ajrtceo
# bGRX97BYb11PLeW7V4mEn+wb11+eBQR7VZ+j4PtW5Z8Fvyp4A6BDy5ykPsH7L6nGMwY5oy3LgCexF9j1BnTUJ8rRq06+xnP8Bsgm
# OreovupWPathHUPPgfeXdZTzA081sbqzDrYDAsWTSjOEfXgvhM6DG+eiU13bqxIQgL/sEujmBYBXReYq67pcacBSZ1h30TxcWHuS
# GfbxGqRsOQJPsF7ADeJb92cweV+1s8DO+/td1XJ/sbXrc2v808s6P64+wNWH+f0516xzTCDTVzzAXTb2m8bNt0rHGp+w7zd3F3R0
# anx6S+hVlajazI+pXqobWK/mIC2BLC/E4RZ8ecPBeeOrBOqsnfUjAHaDNACI8mvVMB5bQVj3KsPVnLvE/18WRJ2xw4raD4J40fmX
# WaohmgAUlWNBXnj15+TjOgXQqfvtx3y9N1CWAbb0VIvxv2Wqb1f0zlYrE6nF9fTeUt4+eOktrtLo+hjlP8558eUM5V9Muqud/ffy
# dHiAGeewaa2OGDAaVQZ8Pps16rOswrGq3Kk6Gn2uMnyuTDcB3imoE6vzsKqR7M+g5o+c+0ta/yf8/JuEH/jr56z+BkLXM5vVzX8p
# tb8B2gNiOXS74L9XqT38drp5ycJv/oHe1Fk4IPdcY/u3CQKLq0J2RbTKYOuPzsEKS9uBhbbYBoD6l2yciwG359X/85mtu9elgRtY
# jBNZEHhEiXmC569K49sHz1zKB99vXpoiPbxqHPSy+hDlTU/kSy0HYsJnXPGiHGdfXXcJ5mVQHfk3gE6UBlA1HyKES2HxXcPkq6rX
# uXhw7oGEmR7QqK+NnwyH+cpTnVM/RVb6q6FVVxAYcPW64lQX0+rMpnFWVqlCPuljlej8mdIN1MckSiFeftvW8Dkvstv07vM1DM7X
# dzdvmjd/WPN/Xto033RpevhzDHzVpllPBK1srNzAFBNMaDye+zRvb+DtL7W2IIAHmGbcfY5e7j8gv5Q4GHz49eCP+0xvIGjPbmt2
# qhJJ4jZEE574PuyMsAQyOVSlk/zuznhINrfneyBFEPfxbVQdewaV5OCo878fzPnbpWP74QiUqTSdhzKtstDPP9zIIbAqKwD//tbz
# Ij64lzlQF4B+v7pXtXgA04geoLMDwdjJHtIaH70adSH4ADtMgSX/CwuthhbH1AFLjJ4nUgNr8/j4eHPZhZsqYcwTSCLxbm9IWtVA
# TIWH54oq61Vr1UudDfanyyxJM8rTJRaDCa5ujfwYWyAB+/u3s/bUJ+mc/Xij0TfNm8MNlAFY0i2O3322zUd4Ajo10tuaOoSS7uPm
# 8e+336qFQ3UDEzZ2j3+3Qa4HvOTm8+7uc5naH9/79vDwAL548MvdZ/Bl9/3u+2Vqw46C+PGbC9QP5lbOF8gnIJSEoVOJ4EsMv9uJ
# 9QVwABi5jZubOzjB9/MMdePK4zdYM/zyTSTBf/gXKwQm8Q3Qp2EXLECiRgh24Nv3mjvACll1ZKiwIQNcz5yizOLGt6pB48uNa2yc
# m+/wz9fQgZXtMMwf0TM9WKgx9gY8QIDn+bffQESrfeiXs8Y/WEZhgP36DCt+X75VNUEw6cctrDffP1cy+Fyv4zPU7foc/svzvt1+
# e96yz1YYOPDD84Q350uKA3aneHUZCAueFqrnNZ0vf7/7XCEvwFktjBLqBVxhs3leYVopgCbzt+XdA/SYVd3lLCN4S3byFIx0bscK
# LCwC/Y69wD0ClwgS83wRVFUjGIVikGjf3P3Pb9VrBF9++xbYX55X8v3371++1banAjs43waqD9l8gqbxZGA3YBRACN+/Q4sBXsoI
# byteP+MvF+Ax/ot8nj+9HXB+B+k5yZdfCP+G/v4Q2J/fUz7b6G+19p592t3vDzmsmwH93lWVEgeaay0ax4YvWnxkrwKpwveAB5wi
# QZj5pDCK8qoX8rW1fr+7vYP6Y/m3ztlg4WxVP8WtA3Pil1cKaXg4igHRXI2Vfxc5vvRTgJkB7oVQIDKqV24a90WD5XhGeZvsvxze
# PJ/Y1In69T/i6zpR//OHNnc/P9C4u3qudF1/+lYx8tv/+v173ZMGUNLz6eo9CNYwL61adMFY95Jb1YD/GjjIgUarFTx6Ajm1KDMg
# iXArwH3uUXtT5nhF60/DX9jx/0sI/KfPtN6h37rZ+1881HqPfOuSw58FwS9HUTXxF8BZf7+Ayat62f/HChwQWGUOGJzDhp0aozT0
# pFRLeHp6CeB1nnTe05+cOL/ut/4X20HenF9VavN86F2fhL8cff97ae6r4gesl3ypvtcpZ47UY6obl2LHlOSEH5b5s4cuNYxPrx6u
# Xwo/r+b6XcfLL87AX01x/XqClx4jUThn4tWgJ3Iwh2fiTxfByYwKLsMegX+zalJl++/k9bpsMoX1pl/UTJ6bxt6K8l+olbwj/mGx
# 5L24H9+J+0VglZQkTRlV/QP/zXLJn9ajj73om/O3uvT7XsnORSv3uqql/HD3ZwTrJz4ouVC8SD2XWs6Otyq4VG+/BY79dK681D1e
# FxG+7s6uNiFzQgcqrAfz08v7ag+w4W+fZBsX+KbqNSkYQ+FR4Es/xqtGQ5BCHB+ugObUOV/t757epZgVI09ncg9g8HNr0auk7Xz7
# HnJTJ2x1MeiDptrntyO4+qWIIf6sBE/1cHg8/STKT8pg8iQxwoAThj99p/l1KztYzdWlGxVoeJ0ypnCPnhO750P81z/pcV/lNNY9
# lML98/uTO+xyrHG5pFRltuta2S+EGo//u/Ffvxn3Lnrf//0b0f7+6Z22n7tjOWFO8tyg+i0UwNwP7wr+2FP6k+OCw6/LSOegdagy
# jfNR0B1AZwCEAco3VSnj8NvNq97bm99/u3lpv735HQx+08z8s2fObbzVA1DW6xzHb84oCIx+001b0/ixoRhe/2lDMojL9THF2Z1D
# 0dV+/PkHZa6rH+N4ufETBw+g5H0N5pzz0//1rY7D368vBzy/CALwgY+9f8XImenX7uylL6o61R9UylkfZ9WdS2dTftWwDkxzSkuN
# aifSqhH6dUfjWdiXrBX+pA/CkdPqxOGSN2fnKmH+8KPEPhBMZVG12UAKr3s7ICN1w+OzB6p7ER5rWbxrjAfeGf2oNb5a9H+zMf68
# 8MeLhsE2t5qzF0r395XU7iuxPb4nCBIzzwNWDn9LCEKeKkMHT+zud8CHP14PRXHIM2ffc/kVoQtXnz/QTpmRRIUDm6s/fvBjRJ9/
# qs/Psvx4UvbxXTT7/Mfd9o/Pfuj6uYXp+fW22r9Xbx2/dPZcNWrYcFbJyxso8H1fx0aMyAy8Minzt8cu55Lmc+ioXwY2bPh7BdWL
# 0cAcgupaGhrHm69X0C+/vLQ0hVEIzlPv3HNTXM0hfK+zfvX7taJnRvVrLAXQ6AasXpzV9G2b0M65BKYqwF862EF4xBp4o9VoNzoN
# AgbZSmH/73sc//c9jh/f46je6fz4NY7q1qu3OGCo+BOB+2ezv/LC16/s9idx3vxsPMLX9UNgk7bRSL+8C/vp3d1LXyb2BfY/gfzt
# h7j7Fb4tav54+ZLdwicqkPD7O5CQ/1sR+/HxVUfWvzLPx1r4ZsJ23V+1gfb9vKDXhgSy+bdqBn+c5K1qVT9A8lad4KV3KgQuvVOb
# ql3rUhA4V3EfH4FsLxXdxg3YdJWDCxIFlhtqcv2mb9Xv2bhpbq5eBP5L8GX+8n4lUuNXWMz8+U2Ipl79fBz86bDGvZsrwG8BodxX
# fhdHGzeXX9179Yt59z/8rN5DpeDPHvQhdgrkjfNEKid/86oxH3w9m8IHhvT69r9mKdkfHKweHjMghDpOcFUdvDgCCzjvR3UPMvr7
# BefWUYqu8OEbBcSfh9QZw/RNYvBO+SthX6R9/kWL85ETPEgLbJBe1d3wUO3eNJFf4uJzknfJDb9WVXgYJiGKPEfltxjyPYyDx1WZ
# a1jwpetq1//Mz6/UPZ/PgAH8ufy61J+ogP667llXoq5/v7u5vDdUUb+vl3j+GcBz6bOi/PG78Y26N/HC14CReFFnYKrJM/DdhGcg
# fq46kzTNSGpVmTn/wtevUspG9Q/8W42RL1CnajU7Aox12ZDPz5jj0/kDQsDfBwgdJ21g6FWV3p9fIalYnMJCEchtYUrMCYyivG4Z
# ufr5b1SBWxqTDyhqRoI/HEmmwXqOcweq0zrSHrhCEeC6D2/qrXGoL+WdFfZ9M2JzZymnektwjUUHXS0OubGwQzMSQj5KT9kSy+b9
# gkN3g1YHsxJAxkF0zzgw9CY/9qatCbPGRevA50y+14+n035KdLRwqOz0TSCNl1Ozvev2MWJBYC4nbISmxSgtvMi2RLnAnNaJ3TjD
# ZSQfNNbHdr1YGYu9qbiiABl2F7L9aSzJ3VU7lgJqaYF0id90+m1bbvZ301G/XMVtNe1Ik6PVPe3zcm3yUwKoXLTRndkQd0RUYTBe
# KNaZHfR6FjbT0P7JbrX601VvnjPDJXwpRZiiE0MYdhRbNC1Hltr9/RjN42bLYNNhr6V28njHdlqLppb0JWQ0WqOa1aF32LLsn6JT
# rEl4xxGm5baPuK0jMWcNpGiZfQWsWu52Oq1yu3CagIztERbZFUpL4rieOAhb4XAcrrarNXJaSgiWL/JOPtyMA950rClPjHvbcbTe
# TkZWKQ+kQ6dbzOiZXjrssnc4dpstynM0257ZbkJQe2RwlMzO2IAloAI1u8qBnx7TFF+KxX4zwVigavO2SCykRBe7C4srccvu9f1+
# OjGjIFnu6UBlM9WT7a6MZM0yApmj3R20DKRPuJHnjvx9jmTZjiX9BBvRe0AmIqwY7c4MRsW7q+1uaYYd1EFaIqEtu+mo38F3XTdv
# mSCk47k1Vtub47rVSVi3KUroYa2NJ4s4okczouMcOW5r9k15Fa77xUTzRuooPw0LYscCMlN+nk/Q7LiQV8VkulilAZ7ozDSVFXE2
# XLTzdtvWOCoowi21Qfd6EO2yTOcilfO3kidvFZIb+At7j7t0x8fX9kpMi5K3NuGJW1hrOqC2upsCMtuxpgnWSVFWpWocx+NwkskY
# G4uHMbIwQqdlx5xQGG3F6XSlsT91V1t/cSq36bIntzbzURvXME0WGee0Ig8ne+xLXOeI99YqYBtYZLdM8iMCyASzk0eR5ppV/CaT
# NH3xtNyNulwy2o/sOZug2IScmuudsGYYQkF5DuylTnb7pDQQVqOp1ekvVoyNra3BnkuWzqkD9ohEyOHCjzjFL8eH45qCQhu0hiIP
# zC7yOpN2GTtjbIj3m+Epx5ftHJ9oq93QRWncl7S2qtOATH/qY5IxmEW9E4YHWWzto6nkBYw3P+p7f92jpmvfXg26KZl2KV85bDcu
# 1LSN3ELW/nAdjdqHkBoNuJEr7vpgbcZksdITc6imrtbGejipqcsDG1q4GR2PRHtlHg1yr6517aCi494GCQ96cRodDI/QXFt2BxKN
# bnE+3phDQGbVlSiRbHOUZno+GvQLj8X6gd4eYIMen7SZCbOMBm37oI8ou80UY4Dr+kNelFWfwdAxhwjBSm5bIudahrTRmmtuak5w
# ZZ8aq86Wnitaygw78K0K3xPaR3WIZetWyXlRTgb5tl9kzRMxEBB30TsdgZ2im2DHOQg5cYm2nOU96QQ0bNoyikxEiSgnxsp2MJLm
# Q02lEhMdzyfTU8amKoKNYpZqATKnNGiSAp/4Ar04yrMBNdovfZTOZM6etZep38SEad9ygNPwFFrRThvyJPhqOfJnbFvkegGHHgcu
# 2zvqgTaKlIVrDwhcxYpidZgYQW+BpUuvcjbUzj1Yi/Wqz+WkEbt7QWGXiMc2E2G8nvKSpXKD1q5nqsS6mGKslzjT1anjBj2C1c0+
# Mk/CzXEc7Huk1V5v28h6gZMWSicIKc49MyIGHLeAQst30oojm8chr9AILcz4GR2nq+PGWTBruRB7Q2tilMxaOqzJgTddWWPJCegZ
# abreIEq7nDZlBW7orqmuvZVX056vGMvWMuEQyUFz0idWrEQt4GuDswXVQ0+dw7jFF4g+5IZy00JxaVr2LGdYyEKsiRuaIpLRhuww
# +92YG/YC2pbHHXZF594pO6xoNeXXQSb4TX18pCW/47HL3Um2PGGYnQQ3EgGZNkbLWtiU2/nE9Hv0ZtTHT5EfE5xohdk8w8cMPmEc
# d5Z0OiOmnXf67CDy+CM9dhzDOc1QtNNtD7poErdxatztDbuWcVT6qSqtVuMwwNPZYjkBZKhpHm1WnCyKY5lq+wtBpdjT2JTE0Ntj
# 3oTDVnNMcpDjiAd7rJGlMIuQNMBSazql8bVBxC0KbVuz+AgQryTsFot0kK9aW/Ko5KTWW2v08ASFJodpuI02WSei0iOiWNSM0rRF
# 7JdzqijIdK1LIxtYM7OQx4G+7O7G6UGZzFJ9EFmUakgz32q30/l4QtPTnJ0JghcF3fZYPmnheMFRZrg+LWC8Kdi+NtWRHk/5tixs
# Nq2+uppaAeFMTnO0XHnaoen0kYJFuie7y2tNc4Wa0TjJh+W05x6HTr/fZBPbahr6xGkhiCIuOq24PR2w8VbzVmqz2+ZngAxSNHkk
# Wu46fCx2lklfmYcr4Bzbi15qRNY4ITezMRPJfCy75G7bNkkJOTUR8zBd+ZNTj3Tl2DpYB7a58IZKihmJNqT2UtPweqw8sabL0jE1
# iAWcVjlXZsmkvZwxO2qbkSrSC4TtfLDQJ1t6S0c6DXZosZAtbhVtp9hJR2JNN+3Zklm06OWAKftMannpYbonD1rnNDO5xGxtuamx
# Lk89Tp9rB1jsnacqh5EtK6HdjDwevel+bNJTTz8lA3SrrknSQVJ7su2zx0jnS1ceqHznFM0myZhqk7tgI5XBcSxGzHgtdvTxKiSn
# w/WKGXfI1aG0UjNKhwkkE9D7cAHiy3Gx9chWbjRNK9vKRbeXTffzHj88sJYg5Wnp2Z3+9oTSYjAmyva6J023i6AlbuebkN9Pkr21
# JBRy0OFWCtHlfQlj80IzPApraa0VIGOY7SLs0Smb9BdKeJx6ol/Ka5VOTY62JxHCCcfIKUR50p/qO4Qvysl4veNPjqwmYaAQGDfB
# t4l4nGyz1bC9GnQydbnd93a+KAB/u23lXXEuQCyQCHp7lrneqlwGgrmLJhMsFpFO0491ZLrJJwFQid4mTTGFirbFOOEdl3R65AIt
# Is9or9jF+qTs1VjZBj2/o2nF1iDT5QZdR0gwUw/DvoXDBuFJ3MVpVm+3BUkXlm1ERKUZwlJrLZeXswMxp81VFoO8EHG2htsadY+F
# NBj49iw1tMFhvmiqFhUKU2DxXlcGuY46tKXufuYtlgO1nCDNJSpUWGB3nMuMs+AFUmzuOsNjFquH3WTPdlTT2Z1KDSm683wx5ONu
# f+cOczPcTIsxwXPidtRqUy2hjTNC1y1QY3Ds9db70/jYzJuuigYhXiIF4RKjpQ3IzLpuZvRaRTOiVpQ6oJwWJ2Ad3cpSbO1Ia0US
# N1aErWyR4xxim54SqRuXu/Y65vt2V0JlxB8pcXe8PA5w23O3qrgcNUkXTbUZbh+nXe2EcBwgkyxTQku6oX9cSrknLJzDYD4oTwNy
# nxOu4B29SJpxmSPq6tbpzLvFXuugalcf0vpeTuxQQHYmf8J7Uk/oLXRWWUu7SGMGsb4KrPTgEXggZyPoOrGjTS284DgnMtrJRZzh
# Ubc7sJb8tBMsqCPi4qog9lqbTpGspWzK4etOtonFnertcU3GTrbd5YzDQhicegdkXOhqODBDbDCakVhMa1TTZo6AzKizLZquTqa6
# 2eqUjjsg9p1BQbeInXfKxXSre0w69PUhlnbxTrhb7HJ12I0YO/V72W5Q9Jycdznc7x7bJzTaWi6O4OqpdAEm2fiLSbM5IVmI02Jk
# LoTTYU8VOcYzF7Mjs53s57i7DvaDVOL3gzyjTieh3+43pa7dOXb3fQIDCAg9pC18uj8ihyGRYAiTGgdyGeVbwwFAsrXCO+SYLDBs
# so46KiATxl2HnbWZ0ybpA87kAdLdHr0jGyH6cUiIR5akuye3YB2/9PnUZzsTbN7tMXohOEGM2t7Id6NCnsb7pbeY5WVrXob+7jiV
# mkRL4LrHE8o2IbIZeILrmZvBkjh1OGXitriJd+zvVjzwU1i6TylysJ/wPWpDThN9PB4NZvZi1qFF1N3wXcU3d0q0Mnkb3Xe2C4ZY
# UQPXORqFOsjKyCj7ezZxZ3NAps9T4XiHODvnaAsxy2+lKMTVMN2t+2mErCQKR7RANDaJWbbZGVOI5mE1T3c8OvPJ5WBTDjty1pGI
# Eh8pKh0TJ0uc9rJ5vFHbXa7ZzsbjIrBgJn3Ytzqs05FT3sGIky3srbA8kq4mrhdbUtu7Au0c++HJX9HjkZl3VoSQiXI/RdStyBHb
# WWfNWsRgivUWzTW7wfqmRmx0sre2+dVmtGsZepjTgIzvWTzWQQBbluEtT4flrsdsOFajN2zbQXpSMTU7Ir2d7qneYEXa2GSeJlu2
# 3cn4rSsdDYCJJyrBFkWYtApRD0JNTolO7uIUiMDCaL9BdjwByJhta5T1EWV02p26XYD8e8Sa0tsW4Kvk43nrwJA9abUExhE5630H
# 4WZy2VaWhYsR+OmIEN1jU9o6ZStrNTFiHSgZ2d1216cTMsoR3jtSLIVByOEc1A4nZ3KPMHUrYommZIPwbcsr4Ox6Ztwu+jgTqlax
# pHxyfzwGPs4hR7Gf7zt9seN0GddPNM0cjfp+OstXXSx09UAnO1kwXg5blNzcnloKIHMsDG1pBmSczBck0iTcE7KL10k+LyWfa871
# OcX3DwAGkbbHMouu7mWM2yLIOB1sSNcZWrGPHgiQkdB7ebUE/mc7bbd0RKdxSe0sTLvlGbstrAvMFW/sRJsCK6J2X2IP843LZiN9
# Zqoh2R0wxd7eDXcDF1sJDtLfksixja1b4sLbZ/nIXlPG2LQ6wIvbKxQ3RiRt4Nx6qLrUNLGHUs9VSqzrATLribRJfc8/9Gitg8vS
# sLdCnaDLrpEWzlDe0G7601WPnrTy5nB2AHKbpJmnz9tJ2h7lBBPnBaVQ+xEf6r5KLuac6iFhJA3aobESaGGwYoQZTKMSVdRznG8H
# eNTXqe2eMhbNYBzqNK0NwiMh9wc2gGXc6US4iRLYEckqTDaKfVcWeKdMDiPC96fecEcnU8eXi96sf8rzgSKoQdMzlvq26YRj+G6c
# vu2IUho2Ca5vtPnerrluJi10wsTrbYdikhmRCK3pXlmfKM3TXGrVMgU/2/Ckb6PFcT70R/PjPp8X/em6zXHGMBO7W3zT8XA77bC0
# 5vTK9ATIEAJFt7epv5HX7aV7KgX3tGqtlnRXG+0HFrnv7Q9kZ2DRXeqQnAYogyUbnh0DOxF9vLdqLbO+srZ4SXO6Hg3QnjkwqGTJ
# yPN4NuZNQSLpeRwDMhkIwycUPSAnMkrDhbU0DvahRfSpvY2cgtkeoxaRIkwYYzc/ztfDeLodcqOZs5nOWtuFTollgZ7IWWfen4qz
# SV9fnvpLjS06gSNv58Lc7B52mQMxNGHFpEu35sTc6buydnCYlkbSLEAN+iFPxXhDBHjQSrXlUE9a+UyebSfDgbrcYGRvYu1kbIoi
# 2snXcznda8oxdunjcTsj8nBmaztOXQ58Asab005L5UjjImnbPsx1ry9qu+1CNntsUebjNub0WlJXL/BTV9V60Xzi08MOctDxtHT7
# ttFlEJF3g1OWNVlhtLYDR4x4JmN9YaSyuQ8EkKQjBpbtfJLaUm06ECYtFM9d9MSVmgOSsRWO9VdbB8MDsruIVz5KdikQhmNqYrOy
# gaIbfzUoc3e0I5FATvtHJdHw7dHmj3iH6svyqiNtGByks9ymhGR6FObPdvhKFuaLVYeeT2DKjGHyKG23KZQdbIwmM5R1dUQJQ/6w
# UVNvMiaPObUZqMEahFKDPKwXNtlGc5AbGVqoY9v+st8WpqfhXLACYdaGVY5S0vQxoXVXw75+0BWGK3viMA9zaWTsPGB1JM/4e29F
# xhhGcdoALXQhy+am3GqNkHWeHBES88hRpLW0uT/CBMrVUsUBShwr641FbmfmfAgBFBYNh0BTToVMWS64NHaG24M53K+c3Yjkt3xP
# KNu7lbZsqRN74+fihKS6PmYM5GgloaejRDWlZNrxSUmnhtQhRkfjVs90DbNUFuwqW++TdQExdNux9qkRCrpMlAWzKobq+BRtuVVv
# HQ2ldGoyOq7KmqGwueFqK3Mx0LNoYtGJbi4VYbtauaI1WqN6M0K37mhvc6QSTdtoaHWG1Egaj4fNpgdfzbYyEvU0Q9fyXKZWOKkv
# eGstiJRErLjoNCoDlOqukw0erPb4giPbtDIrUBstRT4VjmtipSOyNl1IzGm3Ryxnhg0mzsFd5p6vjhJ+yK8Rbwu9wEgaDfexQqhz
# Hiv9HjHG0T3j9g/4rlXM2WHUK3dGlOcq5W5bvuqy8928RMf7pT4bRadNtwjtgQfSxfF41yv4jY5ZTcRDmVnJ7bjhpBWbbNGFXqBb
# xmyKdLvdcplaptQq92MloGkp1Fe7/RqfLZqTpaCTx8ierbINEGSUTeaYBQyCGY4lg8xKNDOXIuUT2x7ed5fsTsbnzVZoFxYzFo9K
# ehhB1LkQrflEOK0cfS4sp3GLOLhTCtlTibHiB+34VOhi3qHX5Ww02S+FqLnIewMtxzZ0e3zY0pgauSD+rERjobqrINzm24DTuqy9
# LtpbIZ/TyoiOYcJ+7E21AORWHK6MLZQp+O2CD1FzkDKkmu96e73LiqSh4t4oS+Y9mo/Xah9xgiW/8Put7iFx55zDzwylPyeECU9i
# KRmXpt7G6cju9Toec6QP8IxAYFdLLtIyeWAZwnSirOcTfM+3uDnwkWg4mzs7ZU453ni1Jbeq7TVXu5FAj2xUNkl0jpeysOwfohPf
# NDtGEk0PzWi3XPs056ir3bQjr1i/t2vD6uBw7cpFsxdQx7E/aU1MivAXw4AopkbT2+3Frprj4pI7kqOp0vEdj/H7o+E0sjYW3urv
# 8+F+Qc22+3wqhqmuboLOnMoHnmU3GWGJI8hy1GWkLiCzb9t9/CS7Oj3BTxmC4oQDdGMU9ydClIlOuI/iprWgSh0F+KBYDseUNaFj
# dB+X5NJtrw4C2e4zPSHRkNlko0qjQUzHc/6kKS1CZEDOkiimBH2arbGjYGFsWXvLzxVsqvhNjcMyDI0m6HraQ43C89O0LSkcgpXM
# SW8WmIuVR5HIhkuCsOihR28CaUrigMLYHir9FefxvMcf9f4MAYjYnE8hFuBGRXs9xbV5n5lOiM46sDp6esA4WpoKqBJ6XG7mnmTO
# qSAB2E32nNFAbYcr0lPH4ikPxXEwmg7IMuxkbfog92W3RfNtYaOoHsAcqWjOReihCYnc4cSeOkgkwnfzpakx3Y4ZeMPlVt4gy5N6
# avabICBpR5IXl5g5mi31XmKLzabcNlxzYiw3YD+4xW6Z6yNHIDmmTLtb+tQ5EPJCJSY+EWiADFf0FkMdPwqBs+c8YiI5BNpcFsgy
# bI53ppk19VGfIPrb9IjPHCylDz2HyETjFIEskdawfrNHNgugfjplbDfqMNn7x4TYdYik10Sb4S5uihOYRhmsMlnYDD31WAU31NOy
# ra86h/ZKEA/IfjHFyqbRDDc5sDhg7BK5ae0yZDA8NcdewvIHNUGA422O0+FUDo12p1mclANvJSmCtHJiS849Ac3TqtClqaRnmYfx
# hhoo07GBNfsJ0RdBFBDyrq4eeziXYWWLK7otFQjVtcnD1M62mamPe0ttvDI3I210xLCkUy6JVKe5Ydhj18F0YGWLVqT11xsIbl3g
# Ujrbpb5qT32mlScoNUsAnALg59BPB84MFbcrATUZojNfoKEZmnxLK7RpPIqAbnblEOka+40QYJSw0PsWkY0nu2aRsnHWxktjNOsJ
# EgPB7Xw15xZysjuZmSVpQg/Hog6z4IVJ21srqrXeqOh6s2ytxP3QK3i8xaJrT++sOxu8e4omUzacKU4yXykpTzPopEVHSJfcR644
# maK8TbJeby3CusCJ8HqrcrTjp1Yid/aJIkknZNAVrJF5SGXfpwJBXVBtXVjT432xdlvHrIftyd1EMBD2RMz3NDPKBtIk2TJ9Ct8t
# pPnJwLebUjfHlmQrE3SgQYXGF1mumck6WvHHYe57tD2Y4PRGGbU2I/FUWGWeGVnCt53IGbke1ekYs6Z6yoS5V0x5mvZPuzCej4OM
# OKggfUyleGIfJqgc7BE+92miVLAclob0GZM2y9xYdAipY0bosR21c9KRZE0+LMzAHUvB0SYTjycC/eAke41pFXtjQqtqt9wziEKN
# 8alV4ksZVTeWTGGHSKA6XnLwx3N9M+5lK4SCdjMkKG6DbrJomxFzdBHMZ1tjf9DcKPDVmUwb4mKnCqYQL06dxCE0cmk3KXbimlHB
# rFVk1iaTqPS3Eg6yLC+aJ9GuEHBZcMMRHnf3fFPZdCYDiAWkY59bDPrOrntatEEIXoV4Vyc1rh23+45GIXPZo7v4mhUzLAKTmbow
# XGLZShWRrDfjt5aQj0Bivlljxz05Hi/jbDWX0UPh6vl0smKkaLKF5pm2kz3WbGLZgUpLvdkM8ohNdeKQrw+muBub5MHLepNToLX5
# lpXsC0v35kdrHOcbugQ+WO5oZrf0F8RuPEg7k2l7lG1Lr1TJNX0U8+N6wAs61LSFeXTXC4RlTGmBc7246SYc3eVnmHLQj2HBLyQj
# yQfGwNntydGJXVN7B9lLqrbQJvksXQubZDdVWxM3Wcws1utvw9bEkJc2vaNm0iDOCmpO92ARck93Bj42PfZiJVlavYJ1VIpks5hq
# 4vK2iUmdJkUvB0Yza7lE2mmKYoSinNdusssj4iZ00zdkzhh3nW4beNSDoJhhyepL3lP4ZNyh9PmqDVcznY8Fdm/Ym9ZMctxM3BLB
# ethH25yaHvqDUG/HPbrsBrs2ETsL02J9A/NasqkpWEfQmKy1ZeXN4rDfsuhWYWMUoSb4LpiyxjQO2+RgZqwHwbA69/QJ4Om91YBU
# t7ZAbPFlnCcEqs7bpB+dbHkUWSWxZae+kpFprHdH8rGl+W1F7VuJivjDYunznobsFrLsldEBRMnJbCu2SvaokHOd3iMHuJo55hGD
# 1FriY2o2OIRbcwESlJXQCYzNXKHZ8XaynDCE2ueldDJuFRRPaIrhx+SJNZcHe6oWTWbpTfdpd7e3FxvXGXY3NlBZGWAabjDnioLA
# D7CkmnbyNQLMyab1IjoZSxBU+q2BUPqynRP2YInEA2y+QFRqj9DF9mSRa5fcILjS89XYK0elRenhyLN6zVwb0AdrJM8JXsb7gyGl
# a84mKzINZgTrEXD4TaITiONj5xikS2mqEkJ/OOlxtjATUpvadME+n8ij1FULYp8fpdzcD0uuFc+nGaKbSWew3426K5BSIaaEbx19
# Gc4P7YmzFgV92DpYUwjV+/v+ClP63aItyKxwWKRlk9UOCuvaUR6Q0q6FKmOUW2rmsLVeGctlhBwPzAKl9r5CK1Oq09IHh7w48LjJ
# 7C1qfmr2Uusk7BAMYIOsSE106MI0auSfaOTk7pEmqh6Kfcp23EgpmlPTW/h44c6ZqYYO5pI/2ZCGgaylXrMk0xO/dDbShvaaUmHF
# CDQkxOB9kx5SSAvgiPaKDlnNdrXQGHZ1iKGJKTe0V/PBenEKRpPTYlrul/3uaKwh3AovpNZoBsKrGdA8iSqoUm72Ri8tVFbO5fDI
# cJ0I6Zc9ndggbCDuMXmsdxBMl1CjxZuWy1JhMfFQmLBn3aVwzOgp7U1mS+ADyWOzUJslzeU+wjhLBzjG0hwTdOYj+ZARy7ZjG1p3
# HqbUiFg1l0aHDUIEP3GY7K0Nyyj8DE8TkjCms3awQYQucWzBhD1KTQ9NSVINfGQ8WyH2suif5I7Cqs1Fa9HFhBB3PNkQVyeu2U+3
# NtrU9OnWt/R8Y0rD7lbzZYMijkbsc504NG1c5xnjUO6bAk8Ho2HAByhMCufKYsLk1InvlgDiJGzG4E3qMALc2n1yvqDL5TY1lyQp
# sxpneK3WYG83s5kO0MayIIidvXPyIciIxOVCzdYlxzkDcpkDsGHvnTlGSAOvLe0AGQ8Th8aJiTlriWJRghZ0brUGWqakFM07M9af
# myCNT4ftbIrF/GbU9EtiNi9YKomPvh+249HAU0dxb62M8flgq7H7zQpRTtuRZKBlN0cx0ytgRhAm0qnI8GQgF6Tabi8SzDZ76AY7
# Oa4RM9uDNOinU3J28hecHvlbt8srnjWYO77njriYLNwQQZsBRZGFwHMm1ioSiZ308tUUnR+OwrqbojBIUzu8swpbp2LaCalegI0Q
# Xxy0Dgo3jw1LW7TI2A+ba3sKAoA3N0BUiUazFcpHS48P+a5WosJklrrusmMmGgU8pdnezHjXnVMbCreDDBs2C5itbVuGj29MbznR
# nPYUmx68k18omybdTkZSkApa4K7I6UBFu0nZm/k2pXROdLDiuxzSHVGmEXbZOOFOHK2O5KYpBcOjhJFzbE0IktIPT5vULzJYhxa2
# 4ogK1XSyPmiZdzwSooqyMtIW3dmu1Uy2s8hiDEUlLWOsp+2oT2RE15X4TmY7fURZb5hlSK0psqtHa6uYJ+wJbx7UTm/RDrGV1GuV
# yqiqp5EBgQHly3aLsdFkx/umNtSPi5hq9/OZMLW1Zs8dtvFM8x2FWblNZ3xyvGaqjQxtYRqr9WGRJAOtULe5XHCtlmM1vaU78NsT
# VdNslNBW3SXM1ko1yHm9M7F688zuLnhbZcVk0KTXJOPwfmuv+U1qIEYHrMX72iLc6vnaTQkMOAptd+rLvVUYs8jKVNnt0SKwoUEj
# WLJYIQJw0+MiO/iToQnPCBjUAoii1IXRbOP7Yyth2HBtCwcaC3kzcYOVpyly5Lm7iDRprE/sxTzbx4pxWMRRDyQ2CZexshjyZXcQ
# ytsOlg7nM01tqUyO+sO93W0RGQ/jzXgsZDoQi206J69byo7gTRTXYbPcPxRp5jZjTzMPzR4idU+5y/NFe34Yl5lBEqdUH8rKQm12
# 2PlosvC44WxO9dYDNOBtWptKw9Fiks4GBISDRZI77eTYmqXkscfRhDYZ7bSJ2ZqF835JE+vSNXHzRM/oQ2sxaW920Ygh9uypVGSS
# dsRDHsoGEbcpmbMOc4lKLDwfHpfaehE3ZbRLe7OuwcC6AJ9QEi0nBTWGebvHmrvAkIbNdaGv2211fCSa3T2+EnpGyS4GuHPgW9M2
# xYw1al9y2nJsJC3WGyFUSvInHmCcXWhwGzHWvMEBzQ8rB2GS6RKuJs6LY2e2igm5T/uGdkDW3Rnb77MLStytiemUdNJymFkzNPZd
# wt3r0SJf4N35YjbgfT8YdlkRHQs7sdnb8oM+xuXKfjIxhz17bht49zg8HAyoaWmasOlY5TVUOW67wznjkvRik8xO2Hg5TxabgVwq
# Kwtfo4fIW0xG22yzFVrDRB9zQd8aezIx2qupiwkaaS2j5jw8jns5jWxH/EIJxdZ6Ix87UNM49dBJCIHr8BKhDhIcae6VYO6jyuTA
# TwzC6RldZclIEpOnq7FKIxE6y4pWm8YjfLA+jMlWiE0Z1/MWM7RzbBN+exezrRXW7vkMmhmzvcLTML857DbdQ1xoa8PvT1xN8Idq
# rjbzo0n1p8Z2qsuyKKIsomCWzEbHnREByKdsl0MqF7d8YHP7YbgThK43XB1bRseyZssTDfez0FtLdb7OKdeFKpAlwwm1keOkV6Cs
# upsSvjXfAwSRNbeb03F9PHSpMqV6ZkduDSkRN3qFDnDPcq3kbNbJPfuE2clsyVllOZcnitafu0r3gKJdllbtNoufqCYCyXhqS0n1
# ARm0M8z3S7EkfaHlLnVruFJDGrVsdoTnnEYt047PTrudXsLijH7iNcfyulKg2f1Fqvd26nDAiQDg2M2dSGza6HxHx22CHquBuYdQ
# PTBsdUEveYU+jBKs1+9TUzdQ1H1/IMoulxojLrXsg8Fz/bHrjYMJ3SbW7SaAWEI4iZep6RwUxfJJngxFtKlyJBWvedTmFddahm6p
# 9vTjCDYnZdOtvUi9smt5Ktne5+ujv430AdOeHbCBpXYFZiGb83gpSFhvS/iaZW07a21a2EXcJTS607NXwvTkHAE0DPKRPuc2GdvS
# RTLcY/iB35+KUoD9AgQTWAlPCTFrlwsNHU04o+eLHrNcon5COeGBXO92k2lX7pEk3d4uza1zREcrvBvNOAD9xemqxaNNKQon7ZGw
# jaYmt1SaksHEMp4etn5PAhAZkOklQUti3TyeudNDc7I2lv6OzoNob27p09pnye4+dCZbpFizoS1RxaEA27OIcpsIimmSbfjxaniI
# M4/YTvwtMjC2neX/Q9lVazkObNsPUiCmUMxocSa20GL6+queG96XvDU9Qbu7LTq14dSusv1j1eRVWh9BNkFJHv8aXcBCv0Vkb4X+
# 64QKOb9pout7rwKdpHnBaimSH97Nx7ow4LXnkjCM8evORPhVnfsy44Aw5v5bnTjkBlll+4k9Je53uB9wqQhE1sfkF/0JKPlTMxeP
# +kFu8gOUwIbLLJIwD+uCoFW4sJLuyJHJoVShLw6glfVtisIebgDN3Yzg/8Cfluxy+aOu4DJiMl+/BYGi7P2pQaxUbu1Y6r/P3soL
# K8yb3vh8tXRBQBxx+rCAfx9KbstWYysDoFrMoglV64F9zDo5RrGCQ187h4TenKUF7kPsLzqlNfndNMqir6JupDPZuMUG4JwLzfIP
# 08rFWnawTj0AbUhy38DDHfkv8qjLYolOpH4w7Efz8PQa/s9PgmIMFT6tkOHZtnwI81t8aBjRLEL77lfvfJrH7LlfwYMfNC6DlZIh
# Xs3+3BqvJjkfnqYklYD2PF4r8eQpaeYR6VZwq6aw0JQOQE8pDTE4vnY+wn909Qk00oEeg587oljLYvBJ25X7vdGBlEB+3h4VQPiw
# zQ/kMO4vlhDWS3HhgSYYtJ8bwzy3D0acy66W58hEpSdGQKfgfSdgQERfVcYVHagnHPcpv2NJfT+tZw5BnZW2bY5D97Goj2xRsrN4
# jFEZdipLovNnPPQSJBKsRDD+IhWE568WWsPkKuqHUhWzXtwG+X49FwjUioeoCEs9FVgEo1WkZLQiCmC0e6IuOQlyIbZR4e5NKmhU
# 4xuzzqrC5/KdP/QfrZXJx+y2ueAt0I4XqZTKiluewRIZ42noNsqHganFI3++IB3Mw4sD5l3aisEu9ZK/wG5HXUXmk96/rKR9OMMt
# S0IsCZdn6zsx4ZSu/w7jooUqKOxt5S90+EMRnaiIvEYjJhR9o70QZA4e6XHgl+Thgydk4j2K93HacjTc5sig3lgZj1jo+7B/BX7o
# hK35zwZTp257kllOoC380dpTRsidULV9lCclOTJUG10Ou74M6JxGUs0kEMIrkUMUqwcc/tV+7H1XCc5ict1mtWr8RmU82dz0oeGH
# 03rmldcB+MJVw+msoelvj/sLw+ZxX48vrRPxoLgqE9xdcuAf7HzZIA57RzPTD7OIBCAQ1/p9Icw3zcSDxqa8L6KXBsBe3OBSRsUh
# lxurTdyOaL0yv+KG88Iyg7GU/EumOL7DxhuD2mfEquVrgyt9srhXiOt81/pXhNefA6LI2/ceM0RbkIi+BqaCdq1BdF3HKJs2LWo6
# +3C3cMcC0kfZbUgR03U3NcUKRAj4F/CHv/pQfHiy5MKYbygUOf0Qh4kEV0du9OTP82l3wQKIjBijFN7VtsdwG1AtLvnRN5A90OjV
# wHUJATZfzfjJLzxBT30ZSKQYcemb7t/gL8txba94y3I5w07MfFw3+Wx2H3b6o/Qt/EnPxu3LBkOrXRFDojKePUTrsaga7HVEdvmc
# wiI/bICKfBwz9P5oj88P9eF+dX0K2oBEfUb5I2nvWvDzVT/UK78r3VwEwrWlgs2BVLHopNddtuFdzMr3hoVzY4dPhc0eXTGLkWse
# BHtPzpDcPccWxHR85mnSMrWvqrjyzpq5OLVnyvmbWPm4TfNVBVKbj6XV2brxIoGAjtyl2EgoHDRAgmMK7i/zAPax73ySJvleBmXC
# vXxlYEIma9HHB4kGcq4ANxZlHV+IgfLlJnMjm9BZ/bXvYVDBe50/9nO/vjIQ48NeywsjSscrA6wRigAgG6AnLMhuP9ZXfvxn4Ld5
# XaaMFZEyQ5qv9mqOMFO9r8wizRQOTzij9p5m2BHoXJ0G74n/PRuV3nkGBVe/hZqRq0VrcYRNTWlldUeWRPTaRWucEAkrw7z+c8Ne
# oifh3gj66khqPl39bd5fV1uo29tv1ZlysLgzyCZ15hV3Xr10258WeJXcD5lpHhSJIA3Mmo66b8So4qugLW0NvDX/2Vo4f3ySHPDM
# J0M6X0bgM+lbA1/YZ6amiiInp2sblP6hPy2VLblehulUJmjlEcj5YX9SPdqjGPpJvTm4swYebWcc6DWlGUonocixY/kIGNQN+K+g
# +ovc96XXVeq3xDhZ2PC9KwSYMhAm0aYgHGiEdJ+7QbKWKvttt1HLoTXx/Iv2GnBPZLw3cABM2N2S5btR4EmJomu/fPkhWaIvjJXU
# UrlFxgbSb6fBXdtyBt1Hcgs2dCJ38I436t52OMlf7w6ipoAebT3bLnl8idru/9IPe6zEG81GG/3iXuUqqDQs4glu/bgLv7b4bqM2
# +kXjIa4yhzFH4E0N9pXP75ipPymZyeenXyZI0MqfFrMAL75ijR0gtsVqSuq/9Sc6/lBgvKNmR906mQxNuTEmwdB5T/y41WZqZrVw
# 871muNaPhHnBNCUIn64GH3e46MO7FdI4vGOw/nBnDPbD0rRfDpRooFL/lmHIFJTw7s/760BtPq99dhimPQ6BxsNaZRnCyC/VOJDd
# mWllCbd2ke4r8NTlc8mS0Hm6sOReBhpx0VDH02CHdggG1DVGbYQJngVw/nRCHjtPcVoy2Y1/Bc2fj3q04eHPPs4qQoqgTB3rof3d
# T0EyRy5fvsmrOk1a84kWOdoekeB+LMzYe3SJfPCGlAP0ePEJDwBr/Jptc9DwWCkMFEzrfrVn9U/cKl8vHqB2j0NzzvCE4Q43DYAR
# AgJJU0xupnw07Xaq9uchRNjuS+E/MOF4iSMnl36IaXYWKvATeXFVWKzuOYIa1cSxnPn4kT9aOMw+fzYqNcZjYTKg10yJ0vaed28Z
# H04GTev86/I19bNKOfKWNYzEFGLdSqhI1rqjKfXhn2Lzk+aqBJL2SuaZiey91CTezUu067yc52006Zn+IbTqM8X4Ykqz3bZ+suj6
# LAR8J5PFbnJpNpnepUlDDShenp8X+QKGEKGM/mJMVvqoHMPsr6+yaIDCiSC3tae6jQq3KsieiYMRSfWSQAb/pVQp+3/XFUI7/kQM
# 8RUYxjbg9/Xh/7WucHT7HHX2dLRfKuz/shwIWQcgCVT1+g5IyTF9qLSKvbslPwilpbzwLOrRsCsWJ26UuLuWi+syIXILgCYZ+au+
# zD0SmUMifssBFWehz84QfD9KK/1BKRT6PcBfXuA1pY8eGlQO64hRFV6yf12SF7IB/XiQBr/c2+srnqYZ/n7zaOma5d/CKzKHhqE+
# dK6WGRZ+XvtrraavEEOhFAL3XQC9LtSUla/51P8LJzWuC2Poo/HHJdvIvFzgryDnYK29QdqQ/VMo2PO96C701Q3etyC5RiBx2Qq/
# hqr9oPgoUPz1NSuJwPPimxaje59wannrJkbt+XyiM/tbf1N47jvypUz1TxfNI1OZYoMRGzQPus8yHt7QjLiZy3JXWWNl3PFSpWxp
# qCavtzJe8ca5JgKF0kg+YwYFtZ6Dv0N54snxgqIZD2rM+Hs2L8uVkael+297oBCIXdLAzPKjENd+y9Jxeexm2Q+DrnAtcI+5V7xn
# bh71hH1PnYRuj4xArhSlfiwf8RbUPijjhc+Fsk7kHh9ShsId+YslGOJq2avxQdLzZHkbAZVN1OArxpdE+cFHc8I1F1Gl5LeRIiAs
# f6AmZenwXckXJtyK9AnSlJ5jFxtFKb14fQ3d9hPmxWn7uDR0ql/+3bS69/e21JUCGRhQnx6Zq7Qa4J8EcZ7RIvf2NegXpnBg4VsM
# AJfDpgWvvbw4Bzlo6aAxA9PS8EUifAm/dGPzKvrDfwIADzC9uMDPOIU/42EZ921pjRjH02RSpL6E8B6r8ybj3iJFVWQi1rOW8yDq
# ZwYYrJK8Tr84JYJ6NMEN6TginTS9hVfc0WwH4Rr7ST6g4JrMStJxksjZ/s9GdWVi8oE9sUbDcaSPsZ5uKnSkJDXhZNoz6oydhe8N
# jkvVLvbqac0Vu+DJ4X95La/Ir31lRx4TjeHlQ1fFE45MOiTwzrj9oMlxNVxW/9Z4GIJyOb8J5UKlL0t9W2xdLvFcrQJuSE08TxA4
# CX4QxLRAdCqHObX1wsLfmh+ZllPbuv2iXz9D4y0WxJPpWmtjM+AnYC85yT/c/YtO/pF0t7BJEjIr9WM4HJ1yY9JHp8ycEJhGpHtu
# AfhE3DBp+rebZLPA5zDJPjkWfQduUp2y7r4ltcvAKitsa6Kh521cDkesJ/w0LmjilnPcv0oTGXghfgGQaPTIqDdn+hqGbbukcAbq
# Xnvfhw3+yIaBArZlBks4cHxzth/BO8XnSyzfVUHBIvo88TcoWE+GRz0Unks0bFDC+HDbOH3T/019FyX+ffgXsX9HGxn1VWJnL8HG
# GdxDYOOMb48cPdFgp4wLaCetFoW6AvMMcrsEsyETZk6akwTqkoemqmDxpwuo+t4aJTWYV8OH+vnXTOED2Q8md4t56B1qBTP0N4Cb
# 4K6qvy7N7q7OoH3C7Zs1eFxYXMzt7VN/TTpNBd8JPeKqxefXLe4bINsH6nPCfMFH+oXFwuhVWCg/i/wXGRFAjCCWj87lWhgnXpwB
# n1fiZ1XOHBf3kAG3a2P4u7CTwyhI9FPEqtXzc3H40fmtYaPm7Ousf2jn+fWdrkAY3AmiFUUxo/rQ8DcH8d/f/A01MqnvgsR5fuIT
# EhzQkssm2XtgaQxlr6FYIRnDa0KkR+Z0kFu9pzhq/l0wMr3eIOxOphHSQSqTJMeDDawmAGi17magGPtqnAPvdfu3oIzNblrsn6Mw
# D5tAOap4nNxZvuIRgfh8JitV69JWVLx/qjkv2FqTp9jnsofUBR9JyDgS5TWboVKmpV9r7wr5baYdcve7yzuMdTixWf111anvV2e/
# 9APZtvNqmrjIbAcFioMdwPKnsIriys3qnDGfgYmeV60453XP36oCpaVt9Dt2Fzbalcz+O2mlRKUf1327Lh9e8Twhmm/BhvPHN9sl
# bqsqAOKs3Quw5TXWqISk6qgobpwAb5IJxSYWgVROY6363eFlSIzRkyLDwHRIk74uF1zS8CuZ/vfhncM7Vaauz8YHOVcpAobZ5r9n
# QyKh3v0O7kQZdo2O+GOMUFU5AmtcH0eAv6pTwxPj+55M4NIPk/TK/t3Y8ZKnJBfGrmZnSWOULAYUIpDe0R8mbbVdcYRoIKG8Ch41
# 9y95z4puOn9JXUS4thGa2v9+9JimYlYrQ7K3s3yAvfs2RafsjpGGnG5doeSw/SeRJR0Ki6F4dTskNd9KgKQB9f069AVXWOFLvui0
# mSP+bx2BK1N7uOYOAGArLTobbASAKA+TPZgd9zVT8GVfO8tm+visaJ6VgBFj02s8f72xX5drEFI17d6CiAlJQNZC4dmIbydGkrq3
# 3OgL3gj5RwRoluenyz32kpG7LjFnMFqNg18hkHkxq9yPHA/Zcgr048myFn7myx1/pRa8ysUjutxMP4tId5LWyr+YQ78Xfzwhy2Hq
# p3y8tyaEKi7/FvuJgxoY66uVhicW3GKSg7fMnmOi/5aIFdRRNsW4v3buCHLTTmfxM30wB7ErpHQbyNrBMXgQ9MSt8oT0QRFyEeEv
# XYQnA6SsQARwBYL+BFRFkqdACUduQK8GOyRmq0Uw9bpJKCKKORSLeSjIoBgEO5iShc6Hr5lKhRpnFAopMzKj8wwoUc/TENnXUwfN
# 1b1KfIYr4Ra+7SI4Of8n1c8x4LbxhfRJuWGDhVaZxbI7hOnDT5WrzmK57DOsJZRYRCDITaVQ/k0iXCeIPAlsf+70D38aloSkcK0t
# KUaT2oT0JeAYKWZhkVeVf5ERodM67bA44at/9nN1S1kjV1jIUKL7IVmkySz6eWabbuNZrOewa04k2Mj9weaesVLmVVIxljkQQDan
# Y9kFu/jUd1sg5pmY9Ql6uhbZP4QW3I5pFX7i7tqhRVZHEtydzutpY0qABjYTMcGdtL2DvWM5qiMiNBe0vPGIKtdib4sl1ZDzmrFL
# EK6SV6OWA1caMJH8Gl/n1+o/jDr/uhwIJ9qDddiVUSMgx/J14KUFDkp2+vrGxnHeormZjwg0JrnUDZz0vE0HqS28XIvohaxWWwLs
# rbx9H/cI6YGYRbqP50GQxaVBlHgRN9z9NxWBAZejbs5jI1KJ9R18kH5m6npx4mSdGK4npGYR219b8vWQPU6xdZKnDadec0QV0k/6
# rXl0NwgZYn6FfMajepvfmRrIs2hzbDw54q8Jac+id0b3d2LtzkdMh8bE4LkBKYPIkv9kp3i3H1zSz5uO1KvkMMw9P9ZaxCxr0zL3
# 4t7SsEzAqFmq1szLy7i189DFT+at5Ptpm8zwb9FS/zFw/peImEIAUknOMfdaOZ8c4erHjyzYEa9KAljd6esasc8cNXFd5O17yoCH
# WDWyA+dkIv2YFWR2vmok6AEGyoW2OXGnfwWmdZ/A32FIvGM4Fv0uVELmjGuLq3tBbW2NfT8fmjt84dpqZqDtBoBnbhJmJKkrCpIE
# EP7O2prKIJbrwuZLhxOAJ4aF3d9Y+EDc4iNw6J7Cj+/++gKPp89ox/LcxHnnkqSjNKOp89wBh7cjUNcmfR4W1v3izukPJk5v6dX1
# TLb++paYgxchk6IfeaYcYPUMwVNdSu3XMM4PZyhidvOX+M6/vEAmOa77uDzBmNSMvPzsDaFeoUw85pDH6GE4Jn42zZwalLvwVjMW
# 0iOJpTR2jue2RT7DtCV98hRMq/FEAED8gq0ME0X7SUcVL8fjv96TLIlhLFBl2ZqPAmzJUBz8RavyRcxf9XtNwiuw/zYpeA0619gw
# 5pdLIo7zpdQNsAivq6Wn4ed+affUWVPQye41JUK9hTgJ4kiu/vVa/25aGzZdMoNn4QItpKRogGtt8U28p0rgs1ix07rry/6AsLSm
# k8MxhfLl46Sab101+qm2icU2bMojgkp1G+yc0TvovuaPcZ9z8o5ZYbThj6Q7Bzrnu5Z6bYIkgYKyH27obhhma47pwIz1/fKYBuYd
# EzQVxQEbxa5+EbezK+l3NbOLKfo9w+HjxiqQ7In8aNtCm4cXfemcQyP9NwHD31TEkFLKCccTNhJCM8ECY2UlCINOC5yoHV4So1Ue
# 43Kavz2LWDYfejer9pRT+scdkF2Pj9UyYS4oy7NGTdHjnGsZh+V+emqieXTWlvlvnTRXeLCcpbfCsMnFYlJkVfyNi/tSBzSjW1yi
# nEB7/UQyVqpyjEQ/M+7R9uY4MPgIDm0y69oPmfRjBGhs0DJBT/rajmz5fsFhdnk9LP5hGl2Jw3rmbZL77ztoj8uICTrqwd0DpxgQ
# Ulf+ODblL9nQkgg9DnqQ2phBGyrLrioSxmMJbAPGlp6FIYlSJ16ntKgytCsBng8bCm+Z/8Xg+sGFqtMpUO/3datPn+EAjbnZzSkn
# yk9JDHD76hrxS2js/X1xVm4URmc4HkrrYaWJhrLveveuTsHDF22yY41JcB8E6OEkO2vUmhrxv3GTSgsR06445G6U+hAbpFEI8DTj
# 3Q5L1EmPkpBaatoBEf7RgSXzt2M/3ZrgnU6Gk2eAIFqdksRqA50cogK7y9wc8Us1Jf0CvaG53Fz9jRsb9e0uABzuGLT9Q5+IQOjp
# w5eKJjKEgdhfUORGI359q5rAOM29RKKSxuNVYB2iBNegEM+aeOvrU1QL4VRiIxlB3AcLyXzi5Ll2Yfcv1Oem91F6uD3rjfM+sbZ6
# HxP2+yyOUZo+1lJGcbIEoOEEpOfqMvlJ+dqze6asobLCFi1WKzKPFCtP8b13Ze3vKs6OCHGYhLf6OZ0s/PO3D9SH4YmsNyqmr3wc
# QyigT2ymyPpv2Ulwg4M/ZtzQMgqsdWRfiyyu1iqspOGkklVG5hjCXz6YYdRn3HitBR8PGu0iJ227OKnr9MGIy/0vnyb0FxnFA1Br
# LLhOvslshAPsq2IpCfEXnxnj5nRJ5kPX1KZ+fvzg177irXOjQqGheRJ3rIC9q6aRXOdMtpjprPCgtDophW24tBNNTPB7GDwKgPhT
# O7aW/2gTWjK84tbSxKngEdB5okilcAcHtPPlUcaB1782ts7tJ0tWgpkCQtc7kVxTlfBTuGc/d5qc2/sFpSQQUw1lVqus/pXA8Nri
# pNxPxMurYOpwr8xzZcMoZnZNvZLwOZDKJpIMgtUg1Z12NyNsFN56X5qe3hctP5B3DIUS9PVpgAvyMG49WFjfoAWvufTQocv/OYLN
# fL3bEwnURFB3Hb/Y7zyewUGW5EnQOOC9UbAG5Od1aVOED+rzpilkDqcxYixo+rTDyrIoHQ5lxPEFtjYqw7ynNYv7aDTaPvKcgP2x
# 5xKPEvbc4nvirOH9REfZmiUg1/dhnZWT7zaryEWrAxfUxTKK+lewha3NyvNkZh2vPTDlm+Jav0bzJawKPNP1ChNF7LtVW6CYBKIw
# /OtyBGaS0Wui4OXKpTnmoWIcYhst97pXubDRyH3GAOH2C28aEmWulsckh2nqQ3I3Ed6FC9HC77ZDuOKFU95BVrpa10WihIOSz9/o
# 9p3zz3jkfvfTW1lzKoUVhpGuOshOAJQfqWoRKQqxyQghqzDYXANLk1aQ4iPv06wR0SeVjJBxvFFY0hFsfInAwRHTGFav/VBkPxSy
# iavzOxPmb7GffHx0ZUVdsEykaDz5fdDrqlzsFG8iEwv7zzesrRbFpdReHspXSqms1wyhZhfO2xOzXcBih4quIJQ4SePFJpL4Qak4
# ruTFtJAg2CL+r6UKNWAGSWXXXv7HYSFhZ7fMoDjdfbQGPCjmFfgTqKCJFFoBCd3ebyfmJrzKBb+S/ABET56uH/BjYBBp1rkosSLF
# 4liHndqPRN0uoD85KHY0DAnlzVj2lzp5//OcbJQfXt7voFVXq7azLUin6jCmXEgjKAim4bn+3Nn4ROi+ARO4+dGrIm2bxSgrS6ir
# IsS7/jgX3bihGZ2N8TduPsF3WC7f84CZ8nshodAp8ctok3l8a+nJJtNqJl0S05ZLJhXJDs6xlQYdUKMg6kFt1L/J9YtAshDx8qtE
# 4w8ox7qWAbgfwDZ7rAZU/5b5/D76QSeVOpMNURLGqgR6oTEHIWuV5UZmcVocgIQRLqsUHUheCM0bvcIufCSLZ+eeT3Yl3bGM39kp
# Fg38QeyfpOL1K+SxX56M1Wd7/rQAi4MLUjXlMPWCuWRoseAPYsLkjImHXOZGdtvrBB+ohEVHB02QGovtrBHg9hqt2FxaLANVxdrm
# C6fhnbYdbtm8roNIr/kVRmUznl/+5aHrDwjosa9NzqmpH89brqm8tV83opmW3CGo9La6QllFf2FtFDBM5WAMo7Xfr7vRYBgABt+A
# PEHT/RKMI4hCtVPPiinDeMSDiBHndwz/lcBqkxCH5q4JohqWuLC93JJQCBxrOdANMjgRUYd4gJYsonsEXllj09NScSV1uDRcDsUp
# VESO+j5Fi19ILnotrUHcoywkhSHYUvfSQf8s7s4pJbH3IPM6NeZ0/L+ZDY5htPgHF4I/FoeK2cyretS/6ZC/SRHB/Li+6HuwWjk+
# znpi739804ug3gqEwPCEXnZ9nHc/+JaocIqgyl8f2sVVGocLH3qfNPsUNzwa3xFp1XXpv6E7q+OvMRtnaCERYj7DBdGwG3SU8hN1
# oVoDCosefUzEpFJMu6Q9zE1FL1Iru7sTMwGNi6KR5y/9QBoQaqLlga7XUZEtiR8Hno7Bt9+zb76I6WLcIHhsoGcKObLzyPIjgTMZ
# U/XAJnpJ9ygMqDG4AiBBFg4tEHqfr2KVhd+rzPtMDGAH+LsaE9T56omKKCsufE4R2JNxZZq6k8L6AJ/AgsMxEUO2D2Lpv32cXxLq
# 6/NQXfChrsU37S0mc9Am4NltCUA3YAG6ydeNtXzEIqF6bAdJ/+sLPA/a5YmU2EVgEOuNMSaIORv7QvKLHE9Vy+0HzscRwx6KjoPz
# Ez3QliDXZWESL/rFZiIDtch2mOf4ygA1ZTV3taS9czwOYiC/aPgLjunrY/ztXgJiCvxtjRBR52zwS2odAKJRAETnkXF1g5CrAeDU
# LcUJgyiPszgLFbcy1u9UD95c/KRtxtGGtJ7nwR6bqMerQwq04BtDXqG/SqPSrgobAi1wCr7uvIxTHutPcMUCnJYG+1d5CxPFZTVJ
# LXB5pvQlNALrE5jkfM+HY1ld9zPZ9TjaX4CmgcusbqKskl+5VUaknuzV/olbhKkWDfx98Nf33Mesn02SmUnzWU1IEsHCjsPRC6pC
# ggHALRid/yE9v4J+UD0NJsr3pdsISylFUtkQ4z9xfEmoPNW7aIC8WgV3LMHGX1fdjcp6zjeA3y1W9JpeH+Gpow1R1JeQ5H+ZLmR8
# E2xewcl1kGEKx0pC9NlIlVHuV1k3T0hTbH7uD7NVZ1o900xYjSgwe54t9YSPGJn/29LIZHZeBev35n2PQ1EHvWt1GXIEBMHxL99S
# m97AEHTgsM6/tFZTnUq0u1mOAbDrB3UeZPOX27ASAtttdMQu0Ez4414OFFXEZSV0QP5zaxg4ykjVCrB3COoHJqm2Fncaff/ITQiH
# NPXti7Twy/61wZNv2XdYxZ4JUlggiNEYyABvAX/PhMKOa+fR9Pehi+ZBXe2FJm4Rd4xk+b/0A8BH3OeV26tTmtyZS7zUHftJhLrB
# 2k8s5PshwmZb5ktWcyeTvEcxQ9mYZZeZnfVjCMqdpknk+LVBsscItnFf9jvrkCiiySSFjgxy/W06x7AdOfvSkEjEOsc8Hg/yLliV
# djEm7QLmXOpr3dCQ8WODEJM9M8v6VUM3Idey16fVUnz73+/OzK9ph4btGOGT162dBl7RZravxYHG9i8Ao7bsJjev3/8Ziz9Q5fZh
# kBUkanpB0lhqrpB5HKx8hT/YUcOPrmxaUxdM8o2U44dusjcWM6fl88g/BDd7+H0PCwhnZP+6zMKjxe3Rx9/VkGO6j5bv5IHAo5YW
# tT8vq8XhxFeNclV+E4JR0wvZb2f5Nd3PA31Jk23EPPxF7odwrNJ8f/5TaVmzgFRbdl9d6ZK1htd6GOLrQZZF+Fu6iJ34Zq2Em1np
# NFSg93WSYxf5V20p7MPuGAPXUFzvWszYzdBzsrp1O5kcNXgPcaQ2hxMvGkcPFHP3K5khZbGwk3xIoKEopwecE1ba/7ZsFSwmxGn5
# mu9BwYXOXpsRgVUKycC6e47zumLkGI5dTpSQ8LtkoY5MJnXvzmSBr7k07LDBxPI9dWtgj9Dhu72Ku5VlvPWuZRt+Ti3+zUa584lc
# mM2CdFFXlJN7ZbbojuWCG8L5x1CO0zpzTmseEzao0e2Ask7K9s3omNwxS92kx9z9uoq+Aqjll6UuTLOqju4VavlLKdc3itc/9qzB
# V+WFtj6flPa0a07osUBQ+muYiNiE7CFYFDj+FuRmRgELlsDXkVsvmcTjtNjY6SQkpp2PZixmulE0qA9DKfzsUVe6K/g872Bpxs/f
# msJQ2EyfCvrYF2RJce3yN1cFL6GpKoDlVzXL0ys7TQjxBi2N13yaAtpAlEuUr8fQdUcBtN+aMdx2RIITleZA+O73xxGKPdyJIA9M
# khN/uc4PhbfNurwVPH5i4HPuHWivwxotECp6kqQD5IQv4j0hcQ8xAcmnOvOrh1gGYtXVuug+u1rYT4zoTEx8ikpxFOnMHAzT6DAT
# mBoTkf1vmijbt0V/1ENR2hr9CbibqoHoOePTv2LzkShKRTAouvb8Jnhe+QArN7iWpUS/3g8urD2E712O5leZXoQARQ/MIobK5biP
# EYiCax9KcuSPPWlyT4yz1woGGgnBn7NYnhXe7VV67Itt1/Vflw6j8Pm1wjh9cXw9excXXk5N400+KSWeTuPrOHlIq1pW+PlV4a9D
# izFHlD6cI2q6Df/dNEryNHLr3sF1JRy7T0JEsN5O2SfHB04TwIhaDr23d8oaW4CegbPYuBldfsR+PY2VVD+8Ax5HV75oKAbKJDKM
# BdL5GU/MLfJs56DGI/wLXPZTAfd8zNlZ20hKpnbUtvGH792jlZQlmPm8gxdguc3J2NBgmiUZbs8L7J83VkRi+pdD1I96aQnFOFq1
# h6tRkvM9rEqRlHNM5ty/5D1FfLFMCEHKdhQoLA4QmYBDXi+Qtm8ZhnnyxmDog7gQy91qokMTo0AUP/UGRPWfEyDwKsaxJPSMWNWo
# lvFUQK9gKAp637GwWlEk4d/CGLeI2cm6iiBQ0+LTAPKPrRbTwn8F7pi7GAb5VE+SV4D77khr9HP4x8utU9wzrnpErjZ2YhTbxRte
# +PnV0nVD4is+hZFazk4H87Lpqb8Quf2YpATmz/p0A9QvklwfO6WylQyYsJQ0vhzRyvnHRmHb/tjrfQJwPkwVQNCiO1rRPdPBugW/
# JFj42kwz3FDqePwG6s9WRFhlaiUw/w7D9XDB6ba81KzqTrKMzTHsWrN7fsbbEkrVmia/RsI+Mqix7he0VwO/Wvug07/973bLflJ0
# 7WGY5cWN38PEamACRxgNoiY6HnIUKiH89WyyWKtOkEBhbm+UBQOiA90OBeAokgalZo5mPPQFLG5+kZ6OyffIGDccJg5Mu6E+I9oM
# SspGczEHmVzIGKHRNKZqJ2nscK2suq4reufvaqLJ5bRLb0sTzX5F/m2a3fdFxJE1ZGdA4G4u85kr4ac6WFihGXrVtyOjirEWYIDt
# 07aq0yaZSrY1x9l/wdEffLq3mjw3s+UHizrcQn8xOELriQRbj+6Dk3RmXkQh4WX/hRrfCHseIxd/rK+JdDo0Bl/ngRfILy9u8ib6
# /kCYc13ysNYyN32EiFwHD2XHbpjPE2kV3EmZKlnY9I8IXmuCK6yjYgOldj+Bkezv/V30qZQbNf7hUYRaA7rCNjbKqV0dInb0TXXI
# gYBwVKiidqxW42pVAYmU914CwcxRrz4/C6KfJSvi/OZp/1JDFoEuygi1at68HlPczq+HiylrkXyXWWKl5cuzyVv4RRLs0SMJkqz5
# skgXdb+fdrSTeOg/tQax4meNYPzyXbKvs/svChBcJs/hsNM4fyQNfrHc/Hhtvl0jOaOCk6dGEym4a/gxp4H9oE6Ba01479xk23xC
# igB2L0aVvCi0pJs6JB7wyX8dauGZunB191cyWb3dlA1of7+TqArxr5niBSm4WK1s/H7z6u4C531RTQHic7a0+BvV/sBZc9/5HfiL
# d79TGZ9uvnzfPJOi/BRcvCidUgmVkyZNiCCnw5qL39C8Zqf2W3a1OVTlnxwcwmvoqPMZgCkI0k/6/mYe8MXnVAPrK9euroXWeoJx
# P/ymgMDFQNWHL5yo8fFK6ZRXJ2oRx2NU39rmD9ryFLYzr3x7PSerfJEHO3fqb95TAsgk3YLUyQIA6YznABi98UtwB/cyw6Ri+/Jr
# 7crGsq/ms50DR9MzS7N75M0lGvK77OxUZwb5NXnmtfxK+whBWCGQlRJ1+iZ100esf8YjXevY+o5aGWnAi05TBkMML3IOddyll6TQ
# +Ro8dGv6IzH8iBk/qSNb4Iw0Cxlcc4kf1gU9MQ/hSan5zNTh0IT5gavQg79iYoprw5+NgojMZIdmDLgbuKWucWme0RRvIEgZ7l41
# Quwy+92tbpkoqFE7ZpfjS2zm1dmTfUeCb2FOXN+9F7iSQf1zfzbDat+988u1pBNw7Zqv8Ne2Uyf2NmZqdggvDTywy1VeUdAvcU+e
# gWp6znRJ2bmf6U5lV442hFyX1UeWFnbfaiSORmBLcvoJUGjw8H090H3Lv57uGRsM3eJAsgSon38hCxrMkXsCE7qSty8ARJx7gM/7
# j+8SHYQtgbbinSm2jieJQf84Ai8NBaYYjJcwyM2z8DkfFXtfGYrL9lusAHg8LCWRMnXp3op4xfK3FhcxNj3CzeGOiYEWxbpt9Cr+
# BQw893juR7EX/zBqC3yCZ3xd7JtEwrWJKdVVRb2+zQG+6xMFjXCigcC2ga/L1su1S9hoKVnNSL7D9q/XGROorjQ9U0M9vonSMDrQ
# 7Db0AvwY+Ydf5cicbmvBepZrhWFPgoiYcdqkkeehy8rLZlJLtvl8iKtXS6QYVKhibk4gCVWyJD9ijRL4N4U3fG+bfjJWy1E7xHc+
# nlCV9be/Df3qFnl8CA73dWFbJb2fFSjak5Bus1Sz8ipQ/XsTNJBkDzpHBfES9NYFQWEFKl5cOg7Q4xLvr1n6m/rmKNPEjOE4i6c8
# WG8lU8+J55AIxkVPyjXUQsMqx12IKFk75hSkajioBnBmga5MY/Mbm8OgdRJgOiCNKB6p++nJCS+rbo8ldrl72PbfTcvIYmAx66dr
# Kv+9cR2JKmQ95XsPu+HlSWiz8CHOCNowdZGyfVItCDVV6o1Ru+Mrie63brL2bPrsphIvk1Fvz14fZGWah8nKCtyfcfhbfxNFzGuN
# 0SftiOCw1XkzKuzcqrYwTItU28P1bWiK1/g0v1vXSrdAEwqifJ+qzCfF+XSwkH1Ki6WzdwBso/xR0NNZMgbHt1nfMnw+gfKvQWyu
# hbvjy3ZFSwLDVtwbMyL1v2Aq9k64U5cczPeNyLGnU5ZQM/sRDwE1n4iHXiKi1BkDBkEKtgzVd5/E2Ul7StwTyomZ4S+8bjzkq3/i
# th6GxG8C0+uKoUWpZZKuEo1cVXW+peiE43avGulK9TaoH7tKitVseUL6pK1vd99dTqMGgGAV8e5npvkucPONeWjZBQH8zlUCpZGU
# /2ummE/8RY3vGe7Yegck3vVZAMF84h31VyQ//g3pmii1HvH4tVqSl1HtSEHT0HchZI0VVo+O0QUGwLKKooyOmbQVmBeAAvgO77lM
# d76D/5L3uYmQ8Umt2C+DyxzimxWyFZn6egd81KZVViWweiBJ1/7d3mxionxRLxhanaME40gUNzkNv5KQp4qPdrN/CY1+9k/PkNSq
# ccAEB9z4bzYqjABaMdKH5JWT9lKqnIwEsTwpuJQilcZX9Rqii6Ge5AUaih12VoJ5NWKa//Wd5eGnVxc+bp/2IO+TVzh937F3QLwH
# XAeuXc5Rh8v+RwR3w3jY2J705pbCOS7eZHCdcmi1FtaD43S/a1GBr+HOX2cKrGj+fXT3dT1fMTyA5CPA0dK4Y+lJ/qHtuWwD5hl2
# 50cU73uu1OaufvO/BHFVygIIu6yqKipwgFtXfJPRhrL/43NxIN6wvIcxGMZwlP++zjBxxJ6Z3L2HGIIggA+srf2qLKLJRGSVU8wR
# Mv6a94GLfxx++2mBx7S6NweqUAyAuq26hUBXatILeBSudieJtxX2xOhlRQDm9TxgRJPpHWjFyLV6/qvI7FPTmIoO+1l95m4bE4V0
# Ncn+bH8lsPfNj9eKzyU6U8jSvnPO3xrUluqsQLlo4S66qFe8U7tZnJTKvCYYGydp47AvYo6nTmKNWiFs1sKtVEMfFkoBUYiZklSg
# 7TP6PZBY4d+ctFz+MIRPKz17larsfO5GdujPYLOpZCGUh2xkVlwaAf4IQLADrZe9SmZ58npaabVVwXFsDXLFa/u+UvSHxWKF9HU+
# 7EknrTpLdIf2Uf6g0x6aWZZ4k/A3R45FnXoM42ZituJ+9T1D1AKL7LFNtlra6RqITcxQ4WezBD9USbwlUaBDz+rkFC2c3yG/eGD1
# Cc5SIuFIv5PsVsX13w6XokkWT1h5nNO4CuxC3I5adaPr0sRlOY+Y2Z7pA/BFtgUzTcC2VT/zvl2AHyurg26lmhws1ryj67FA4h+v
# +ejmmNZzwAKAW2nKfVrlH0KDE3R9XDTLqNBZ2Ph2vmfPUnAjxoJiCkNttPew7euztK4mDPnxURPnLwEj3cth3ZafErE91vpo5AId
# 34vzmTWaGnSBDfPr02Wkxxh/2+meFTwTF4gC3xVcaIdJLh4+V45nPRSdRFZcj7LlAKs1dobL5DNEFNPy5JnH0hx5x/B7kSl9g/hp
# sI+AeuRGL0eG9r69ZVvXPDuipp+/SiMhyvVqpnpq9VSzaiGG0R8h4nXlTVLFYTMYv7xBNFIsrJuvmGs+9ZhmXu+TwBQTWsZJQdDQ
# oOGAMkCLkDzsgl7g9BgrHcOk/sRgN/+gM7jHWRtekq0cW9mMZGpJq2tKJxjCD7IX8CbgPj1Ybl0Vup0TnDfjydJCUJjMtWThFHjp
# B2pYCBkFuY9vyESvFb/tvFIRwiverLTK/0xheRp5dKlGKhU61pBTIXxRBMXtfGgquFIXywZiQmllC5F8RgM0EZo58goyNkfS8qkq
# QzgzG3ALmU9wGOSmUvnoVFn1RJcP7vVKv/pfZCSgyi5YCrRUtLQt1WTT8+Q92WpOp7YBUks42guENYYCJIkSiPIL/DTddzhKairl
# yDB81j+FjBO1sAKROBy2FSMY30m9q9p38Y1JEvvrQw/VMk5Uu+CPtNPnHlMiP/OnUDEnRAiZOLdB5eWMYXFs9QUN0Mz0WwI32MBB
# OyFpWyyt5YiDLLYx+pIhYpA+3/Y79V67++FsfUpeT/86t2FgYiU+flbZ/uxE4QkicUv1bp9U0JmtYD9j/Xrw9MEdReKKK69Nu+vv
# Kh1IS2s7YhSEp6xO0fmchiD+YSlTM9ygmdFH+P1yD32//bNRT/2HwtD7n20zBIfyQWwLDp9zhN77wDUzwEAEHUWDiyGQs1d9V4NL
# VDMVXq6fLMl+FNNwzHVbugZ3/sB207mKB3rI+aSuUGAf5ffvaizbHo6kG8G8ZUZ58eTxQV77nel0UWV9Sj4wEA4vSD9Rpu55HSLu
# +Jf88hUNfG1FpTCa+MJicRKNUUIOuEnJ67nJieYLc1/Xtk71589GZd+htP1kOKwBaG/ICFjiHaAePQG9gRsR/BcF4cqv3Mru70m4
# mjvLOKUKuEPtANd/l8/W1mEkaZ8r8PGqa04jftjae82NwOARfObh9/1rQp6lqDXb9EFelRDDn4Mbmd9kzZ3/ihY2+BBhlzaRdzpg
# 9lXCdeBB+3VgDhRjLdkQKu3i5ZJhI17BNgBlwfHx+WhzKoiSgce9HulDdX8F7XTVtDwHPmf8Ed9MCEaFlteSRNCFSQYVOgNohIYZ
# faFkiUTJU6IWeCwdsZfX1UU+O25Mnyf5RvJcOX0LBMHI1fOWL1oIHCJP5Wmtf9CpxfVBehwCrjxxR9mWC7d9tQdSeqHpPjPImDgd
# znBCWVe2Ss9QduKq1LgsjpKhJ7jpXkI1vL6rzDkstqowi/DqEHeOzvvviX+H9eXKvxl2fcROTMUrKeMTplQyD7DzXJAsTcus4Zcr
# LzzbC7IouqjszMDpMrOEtjpQnDsnEypV8ffRhiPtUaGpv2CyhB4WvwV3R47ebwnjFeqf91QmknsJ83m+E/Z5TQf1w4ofs3s/tJED
# W7+eypyswqHWwdtKacT1lWJinkp/ayyRDOp+3qE7FjsirwjL8RSV6ICKBwNV9RSXNnfuluFfJH6tpSkq8c4P97EMzSD0l3u757XD
# Z8uRX8myqSKXBR8xBx91LqaDkTQp45xDkLIcd0OY+86Rm8IzqiepBOuLXItB3bQRh9SPHASmmfytYY/4r+I4UF2dmm8QzDx9ghRu
# 05roUq7uFO2+fYVMLyYd2F4NPhsxq5IWBpt2W+LdrA1hTBx4rufraOfUDY8owaJgssrIckXgYHD2/Lf9x4I6++ipoXYX+RActZcH
# xRwZPbcFv5A4VqqSjgjEpP/VbWjboDgBsjHDmD/wff3fD7NBhNIo6SM06fOhH8oP/vchdWUWZFlkZ9uiA2QPstuXZq6vR3etQzsn
# akdCEAo4RPQztU5kIbuU9f0I38aZhPuT96EBkkeB5iwlIP5AP1MRJk1XM2FDhYCt70wFLn/D84WQPgGN097ty9ves4f9z/GQOJXn
# VQZIbEEqJyb+fHJpEAwZME6GDh43X7QPy34GsGsCOZ0B2ynJ+mjF/lPYdyw5rCzL7fUV2nMBDwKLu4D33hDA5gW894T9eoHzFtLR
# vQoxYmI4CAZ6WKyuzOxOVjdDH8QngH/PTS9b1D6TCfmptei+XaQuZG1T41ktdJ+c0/zqTD2mEgwWXtD7GDEfpXYELhJEymPTIPmd
# 1jvjrl6ecWHdWOSrIqmPBjWXzHjV/bD6uBd7tMLA+re9wp9f4F6QHr/cLAbb9J1840Fobl0ctFyY5rxQ+BOaPZXVvpS3PGW931RP
# LmFNgYbRXdxI7T8lo16cEYLrBkpsDskpgQRTHMHrovodh1Zo/meDw/YYuy7ZdWC6GuGgRqPVwLL0MLUcaDV8WiJdgmvY2/ED87t8
# NzXQDZnv2w01t4qm9Zu8aEEQiUcpyEwBVHta7fJT73Ei+67L7X7in0Xx8COo4Cscb71gsD9S9cVQuByIi1u/JjjDx0dKXu+K7+3g
# BqjjzRQ8+VT5IUYA1u3f4ogQ+iNMSrh2KXdYSGBrXvR32V5Y0bgQcAEO8Vu2w2Bie085MOXF0EKk8L0hWFsmSOAa88JMD66LpGD3
# ARqOpEh49BFp7t1iBrW8rYIhH03MfByRuBKZhfQRkmM+PoIPcQHpoIWyuPHv988MO3A9jn0SQYdwRWd1MboSYsW6inn0Twd0FW4e
# CkyA+lMuM+31YD1EmrtXuC5M8Wn+7l8HiBwEc7i3izJ2Gl9A5xZrhIB6I6c9jd0+/Xs38w7xAXDQ/TD0rpBluakAqThuQpWX2ikY
# VdGvpfmVD/ED33aeFTfLXk1k91xW3ayZGTJ46fUmO21YM/jBXuxLeHnTMApavmg/CgL9eNp68A0Ym9MNJNqjdPRU0RJ7BJnm4Y2D
# 4VJllYrl18RFQaJPNawdTTG4GpAyMy56vi8O+4SEfgztLv9+Z8Yh+oM1VrNCT+1LooPmfNnfNpEe2pGgaXM4ASxWfqrh3Llb1n79
# QG9NYAQUtWnHZoL7Y5CjsBMof4eznfWBube2v74syrQEt1Sz+0K3E8kQCknRyHsLy9aW8eFZ+fjbwrOVZAhLyZh7ZnD7j76yggDv
# OYgZrYgawzsCg0yytK7wepNLmu+GmmfOOp8RZdUkst7pkJzneu335Rck117dyXWepMPoZNq4OgkPY/xRdd9XSg16eK90iEUsRiHb
# g1a6bLaRTQ6YVrfLDjgwv3yiU1NY7DMhLHlEFcFgOm5ikHhGODHQ3asC7r+FL+qYSd+pQ+IIERbG4Uv18TNZVFkVjGWQmFNwC5pC
# RgZ3YaOQm1pSIppWaoTg9roqbr1YIhKLdBJeEotPnAxL+QMqWpVjGtvhAQnDA2/EZj87/ygKzs5hm/m5GZjkBwQY1a65XbW3FMrD
# e7VeTWg0emHfj/YeYJzYmhIw78xAsHfDkkIoE1zO0Exz08kPUVnvmJ/n76xvr0u3rjAI5FFrWnJ9fdjrwwqcGv9scN2tJeJETtT0
# lHdsn0PBYgbgNd5AilXsR1MWyhEdu+kV722PoUboQXscp3s23q9pdmC+X91DmCqua6z43i8y2yLafLlys+7hngT0qv2GUbCqy3YR
# BZgL6bhcHZjw88ISzUTN0qMDCvQ0dFNdQ3Iuyst27WGgD2UMBfAq/W+cFZX/jq3uqxHptw8QAGwBr0cfMlEsLs3s5Z1j6I/ZMIdo
# DN6Ulm2nooFVEYMmnZ8P2mfmJZU9cw9U6UrqWjJeKSKSE/W6xQGW+ZQwxXFjqnPuu9sPQPM8rokQw30V5QwQrkMky5hvO7b+NWXY
# CygYWLx3krO1uyKMQgIt4WjqSWdmY0KRmfjbNkAVEx+Ns6Hzc6EarGuYMSqN232k3rqn/h25Ly+KB36IgsTvyNj/fEuin/MGBhPw
# lwLrgG7QHgHBcPPRsep2/0VgSSHzfesZOBk1icgH7Ipf2HgVj1DSQiDdopzft42MnuoawYdtzgKfKS6dpcwUUCyCvDp3mGP/Cw18
# pPA/E7mZkvNdejFTP5wS2uBbxn03Ym7LBTnKwJSG5EK/Wt63eb0LWyt72ibV9z65YVzQNa7sCEGeEsUQYnjhq26QAr4hFFHkCIJA
# LxFwDew3jEYiCfIFs8RY5ZBHJL6Y7FqIpA/6ILAYsIZ2Zj6YmZHeoDvoTyVomAcLk6VPWG8Cw34VkAONDryOm1q/RVq8VAausJVA
# IMVfHa/Nfuj5sDSp+PK1MVfYJwsrp2ZulSIpCQOVLt7pCdvfOLy6Q2hQt13BpbLcr+o8Zo0xaF+/QLQdOFIyWsDpuaciRsdn4o/C
# AiK/Sqa4RSPyR9XrrHy3cXyCkGTJ2/YgBqvr7aGCE/hpjiABl05v7/ts8eZm8tB+yJ+pIsA2qMAWqFh3QwFVUwdz1cJa/9aZl3Vq
# UaYrLyG8o5O9cPQnCmErH4ZBj8KrlTpKwD+TTGcuhtvgNYlZxitOgcHQebd8Uq5mzjKfdTg/mJhBXvg6DZAKUrqXlSImOgZLuRa2
# zldstS2k9LDTyBSRej86OMYrcvm1AdGb+rqZCFFmmEVZScLQmMxtCpfUh7zHHjr5wz4s0JTRAaaCYe3isF3GbgeGMIN0hUB520Zj
# hxUs8giLlXwwE4t+mGBB/5a7SfqexlxmQBqhNCikSLqgUAYvOBMYfDQMbMD+yg5qySBkulSkHfg4JwdLjDzgrw3p2/JhFgc6qI7l
# PVSbIC4iln16jBYVBCOPat1fm7biwWw6MplVEKq46gX7YQBuETs7jzfF/XrJrdrbUu0FI96zrydq8bmy3HcGuezrKV6Ax5gCo7y/
# rWqiuOCklC+zQYFPu44oUicaaH5+BErOa1JdSXghXjBHG0dOiTQeP6HFdX9JwCPtXdxiXmBJTPsR0SLIKA1esRbnW+KmSEKVChFn
# noCWj4xgrdD3aBrg04DAsJRFNWvVmzD+TvZLN4xe2JhsYOCNFk2ZBZBzugnr2opl8U1NOVOncD6pq93ZYZypnVV+clDtK1K4lKkx
# pRkjNrMRhpvR16Bbdao7iJCJib37VgX99XMNdScNM0DOGmwmj9uhvVLrQOcgN1pN4oPvYms8LWw4+nmoK8M20wOsAhJnOZ+e1lK+
# 3hazv5pbfb32mwD4+2ZW6YP3I3O1Q3V+mjmltd9XfnVvbXSL5qFHfmkU7vMDPTiptVe5vIdoGI7TSCttc77SbvJl+Vpo0ud9ag6u
# dnSETeVP12x/PdUdCfEpln1xp6KMwve3cCtd4Xur4J9LlUovLWmp9ws1q3dqZchwz4FFJp1sWaItZHV2yB0dpUgTf+K2hj46lVO0
# K+srKv66cF9T+b1MKZcFOWxeEl0uYPmFXB9EZ9c+kZywh98CcZuFMHmAyy3LfDvjpMhwkEULc19LsX4OHyC1Hpnf88sxW0xoLvUR
# ZG6wNIzfJCnMh31SNPnqj3qJHcURzT1qMtk8+9G4MzlQ0LD/d2hQmZ3rdtDhwmpLAAMU4p7hxEjbOJKz3FK1pmmhGUE37EfyqQoW
# BOb5Dfh6Hc11pPTAVZ4Jqn2DPuml77dXQD6Jave4cAGmSa5Whdv77RQmj8xSpakbuw0SmBoWt9N51R2Kj4S4W0PrlidDHZx8C9XZ
# G1vtJ9/tsLxQuvsx4h9hEk7a5Yd8cbC+coJmI9rUDjHN5UU2LYzFGyZ/sDYQdEN+sYw9S9Tyja/IXDtlL1xXJdjH6kqREsDDr3ja
# ZL7S/lSFiGugSHi5O6i8RT/sNKboHC3wbaeZkmio6bKudL8Q8nNrllHN6+7n5YDyC3OMb+DB3gNZKeb2XEqsImmo9xuWd9DE3LJd
# nFkwI5mOjcjDC78rEM+o1+wpnjjvC3al3vrxUcv+Ts3xpswjC5VuExaCzfI399dR2TSdW7LigJEsVphTSl8ml6FTS+OapW6Fuh48
# XlqL0eQcs4p5ynBgO0m/5BvItvz1EiDClEW4UTK44avXA6M3VAY0KPP0yeQvnHY6/yc82iRXg0VSF3fDOr4/OwVtUYh5uDGpgB1+
# HJD1QgkBVfQAal3MsthypEFTFOP6o6MkCjtk8xQuu83xb/ZpqtdCvd8fBonrocSRJRiB9MehIYHuFQJWmDsA+qFzk2rEHibvMCnt
# GiBiLiGuZXqUlESCId8OapeezKVhSDfamNk8Du0DBVWiMQOEGsnbpeBXYcSkzAnDZsn5B3uA+0cH2/mNNI1C2Q9f7xrbWWxWGkZ+
# vY3Eo5mX1TD0J51NQpK6/voA5dyHQDa1xqNCMXZKq5Pp1PpNp0bPeqipoKJCt/e8OjSC+jpnMzz862RRHPms1WQxx2zmh2LS5/gI
# qAjLMdBbMoVsXng350y1LD+LKo2iuv4uxCV0b2BCDDU87A7/8VbMre1HHYviar9op2lrjqgK4uB6FvzVtKlX+ZhWQLXtKFviQgq7
# XjMQYaUP+JdLa3U5Qi+vhjjyk2iMdr+IsaQEA3Kk2hja4U3JJ+u1pGR5MwRIqrLL0BMNHJCSA/AG5Zji5vc9gg8sJPJTyi8YBDWg
# 5eEqSRRzzKShuD5C9zlGFlYjLjkluqF/HRnfUQ1vGhmyNUfrJX5ax/i5uZXS82M6tYQI3iGIVFtv3j6qhMDITT9y+75hornfObkm
# 7EZy+gw50Ge1v4IGhpTMzyL6sV42gSjrZYFRRS2vthQlOdbiUQB2/mDPiVVZ5ntg9WLV04hF1UoNC1mYqEbPgWA8s/iXAmOGYX5v
# PXKiBkuxQcVTbVbF7bdw8rK6LofWkTWE9T0LxsbIiA4gW7xPm+VamTtNDa/ah8HsdmiXW4mSsVaHqb7CobSxF7fviU4Fv0yj6S/+
# kfAxh+E0mPCx6IKi55C1myqkRdRa8rTW+RoY/K4lXcCd7Skn1hJSDuzFL/TIGfbRF0ZQrE0N8Z+J3NgbemJT1LGcBulpPzPptwJF
# f4PhTbbfFy7WMH3irxbDJClQcOK0H2qCe+X+WaXS79nNUAjTvTX+wYnlEdaWgBpCxuBaJ3QYZSsQUj68+FM6UO8bQ2BobOKx33PU
# /zr1ob6FsAY1K3DRvxp8Vchq7+Fxbs6vuY1fZz/40VmyAiK8s+aeHIfT/FxiNB8SODHtTrFL1Gf3lPanPDxTe1PZZa/vGZ6Mz1Yu
# M+z81jpx3yLD9nw4iu14Mv0yroJXWdDOPFqkmc2GPF3ySqH2IJ87NdAnsvSFtK/67S4viUvrMevUMNY6l7UeLsl1o3kJ6VNV54cK
# uV+hAiTpb12APbaIqRhiMJGZD3aZfhA0JF/iR8G/866kXWpL7uU2Rj0ND2pj1vLxmmhCcknkBZ638nMn3NRcinXhECLwk6FK8kWa
# bBRci/PQKeG3CGmAHf/uBL6EOcEpFqf3pWhy77DDJtqyHtVClIJ9wJJvUKfSRgacZ+3Db6joGyzqMebecnPi5nb88bDVZsmcjGkm
# i0pM9Ms0PI8mJ/9zd0MebJgfViG99ECc4AmOMEhKcrV1bzM2LRpxHPaMli2aY5VwoUP0x9w4ac/LvH2twTwY0dW/Sg6bZGfGVwbP
# 9vIq9BuKn8T6HIMkYr9d3GdyoVOQviGOaqXxcxKBEsgz0VyuIPj6CVhx7qkEP1zAEnMr4YPqCMqerKusdjtByWAnt3Fe7VZfkTex
# 8gAJOnrKgAGWydzVii/cFvF33prdSlS7ZhsbhvRrVSmAganxVokUp3PomcbmJHpadOAqdbOoTui1wEuvYgquBA0gieNi8HxvNsFH
# OrJY38sqPO2CdtePd/1Ycojqf4v3dN+zSxR0qVVFaYvBsYSH4dd1pD24PcScDhITtwqa4kjzMfNW5I8P9r6Zn8Z9GBxcM7SkjPr3
# 2kg5kdS9JutsMwOAOd7loSI1QijVjwuIYuIgPXWx2KhfDpPnL55KLdE1NhZBdWfyeCL29IN4q7T7WQGvGEDMgL3MzxA6X9ibzfOt
# rB5h1HXTwWUnsM7eguai2xZ6fo05QZs/vLEbQ0gAqcfCr/jNPTrJskKVN1GCIMtzTzj2wRsbGXXyjhBPqOLL0TNjR4rPfyOn4eLJ
# dv0Rr9nRHqdP1o+649lbkANEgKia/fBQZf8NA8TM9+M5IJFGK/xuUz5l1Vdd5anFdtNmBePd5fTe0Hmx9YHFWxpGV7ljBu0C2EBm
# ebswAv3+hpskqV1sBsrNeioFoTS9lucFF3z1/Wftdd7lCWp2jEH6kEqmvbzUkLWs230f4CFNSd+jyOaJhKbH86mqXpWv+G5K1Aaw
# eDtE0pJtdGYTvy6Nn9ZDQDNXpmLoeEJXZ6plD5xb4r+TZEeO9rns/fKsgo1KXtXnrEvIOPwM19gnCTQ7c6jIkqi3NiipCRxlStcj
# SK4vyEF0sGLoL1mbdZbBJ29GTEVp0AFBLkFWW0aqFfL92yxWSD5Y7LBOXzlI06apDM6TmD3bv/e3ljKb4kcTvgloveDa2mOu5Frv
# fVtgaYfVdK+3yQ7Lm9MfDj1BD9y3c6UcWrdmlH1tSAIDSrz98Mbhv5ButxxNNdZoCqB0Lp1bbNt3ZKHldjRjMELRsVzbqrTm2BrK
# u2bzVReWCBq3VdqLbEmHJOepF8hhbBbJETXku6DFt383rUm8SPlnid96qbUGc4cXMHKzGznAFysACUJBhXw6irafOxVFt5gZXOZK
# 78azbg2PyXQrIdZRhU85oBvoJPUsJPVPgN0g6CewNOKS7V3j8IUWmf471g3DrJhlPQS6pXjM3YCXPVqywgFTL/mOhsObky1eCEee
# EMPhSTEGNHtncRUyWwm7vo9Cl3Frz83PI3HzR/W4X3986hrYLvaMtXSl/r4qLzXAvAdLKokbGPSXnTxo/cZfTqNlXt6F5ebLD30H
# ySkbOfXD90f77RxXw2/AYHbMgWaOgmUn6cfXeGqx8LLfMgyQ56PfrVq9m+2q0B9IJwoZUtSiw/17FA19wZO69F8uDqfoV+tPeGCG
# E3DwQZq7eexmiZeQVQvLxQJ3enZAV+hUeObmuy1QQORdHcQVGHCpb/BM7HQNWF8Of3gzG1Z1tz7/JDaBbtwblWbH2YcP9KDgpfgV
# vn6+3otTMB1xGYxO95Q3oV2zysaBd5utCCcfRa+t0HrY2cWWtrnO1wBgF6UYMCDBDPvv8Po86vHSZHUbWjh83LoUAfxp6fW2ayxV
# KqoK/sQJW+zken3kZ15M3yvAXul+qV/veS20bveBgS/R6EJPrGVd0F1j2vGUGaOW8ZicRN2fxGXDw67D0949WVZ4Hc43t0pLX4EJ
# wP1gnYkQWYVUjc3u0MxgysZANdnirPBKNM7QIeWFfB8Gnh7BG1KJry9+KQloMdyA+sjLUYKHmL+eKRKPL2s8EadyVkPt2FKrW5Oe
# F4j5kPgu3wFUiDAdsq2ojCxFEYHcrkrZKT+JfMrUQKEMEfrK954o/aCQ3ghWX3pndePEzEgTA05vx6/YoDUWkanMAm9YNSiESsv1
# Y6SSoYKvdzNILWW5GVwPlKQriwjXwPYGXq5X72aVk3ztf9DPfdAdMRnIZ2We9P80BGF0ga52XuE80VTov2EQt67cNpUuPwoQTqCj
# BJMcBHNWkvi44Rv3H9pXyibSBSHmIqJ6aC8kaGxBtKwA9T9bFtn4Jy0Z1DUr03xSAFyyVeueAKMu6YRxrrLwX2sWGrF4dV15oe3N
# wAQQa0bIR46QYWInSJ2UKjzmq5OdaD5tygzZSmKnkWPkPo3HFlI0r5BV3uNEO6uHTWPuwLeJyqLJSRn6O0n33n6C3cMhuMIiew3O
# c08meZupztEJI5lxQX8BSyWMTRQh6Z4/n9joJjV5deXisgnzYciV/9ZYsV1JkLH4kNX0ar43fJcJT29N+RhhBtqZz69Nmzn1JVlB
# 1gnO7qOVTs4i+eeNXZAc1MZSkrmIjm25z8SZy9gi6u8ieJfkV2YPgEEg2HwtpE8z5XVOfUOsLMATAnwLwAe7C1WaBKLogD8zLGDd
# H7eegR1iPRvuw0UKMPfwY5f/5OgKmGtqyeabCvgvhcwTJn1N4RE5uDhkZ1qp9YDF0ox8n38EV7vbz7rTB6bx9qOazN5zGOT6+vOn
# Oei7Zl9CGBSYjHBDBTwUtTime8gx4lqI1xd+V18IrSKJdoGO/Hd3UNBB6oIhv21888+H+WcN+oYfbIp6//5Zg35mWJjcmojX54fM
# slwCXKsPtcUgyfKw2YolhZv4cf3cuRwrqBHQL5K2nIoXieJBlj3lQL4HcyECPEs0vBBBctnjBSkKNtuR76aDhb7sv00vcv32O4n+
# zsvjMSzlDYjdWxa8c/TtWeOI2ZzwnVXQ9+SCMxwdur8M00U1JtW0x4Aii35N1ZrfAQHrWOGemOF316pTeMbdFi9sU9R8fs57QVxY
# RFweWGjbBcMPe5MUkapoTWQ0YnOnKJr2cTevEwAvM+a6lPFgHkUJtby8W6O5Lfn6jeyki9yXGi3wZ0/NSx5SkA0uMFWAUSP/QDpp
# 8wgzr9BFRmCYk+jeigdeoFl6LU0+S8rkB1+xs0IHDpvb9RmMoWPtG3zEMKZuzdDPFz7GaVkqifB50SS9ksiww0Mj5V1bjVK+S9RP
# 34jJ1HzdkzgZPnRQsAKB8oo5czyls8T4CUfLxvxyQw++1wx5QTAxEFnLSX1FNgI2V35FJrboig5HFLwcq494pMejtaubDqdHwDmz
# 1v1W1Yli/bWhpqnKYv+RQWHDiUMhKb8r4khRDEf94yFR9N9vQb+iDw8miFw82VUlYgfGH/0O4G7LBH9NhO732UQfrIkcbE4hWqUs
# yaPO/3/X6//9YCjKSqefty3t/SoTyCuA+S38nFgmdE0KkVMy2N1f/7RzimB/C2HvN/pfnv8/hrSd7IlZSVAU37bP9erfhnS99zMk
# 67X+wzBJJwB5w/LOv342XMd6ECm7nc273Cnb4FOTQW9LPvYzFTmGp7R/dLf4PiqnJQ6WoliO+e/r/3iUFOc4x//pk+6sP3/av99K
# curqNNPnT9b4fQCs9W+34tzfrZ6pnYlyFf61A9f3pPtPUUB+pr7/5Pz5RyCcyHkCsYWBPWW9Xzw/V/yJMHWgsf+YOv+h+PxW1f+v
# 7PGEJ+wCVCV910eBDqr9dCcw9gTQE/77RSlFH2z6uw3Rj39Xntv861//+p8i818mFT4YzP4Xp7O/S//jfwFQSwMEFAAAAAgAMGSN
# XUfQljTnAQAA/AIAAA0AAABtYW5pZmVzdC5qc29ujZJLa1sxEIX3/RXB69poHnplF4xpAyGFNJuuzEgz07q4N8G+DYTS/15dN90X
# baSFzjdzzvm12j7sbh4/Pexv7m/uvjzebj/vb+8fd3d3tx9299vd5oeurq9WUIhQvCdFN0PVxI6QxEVa8+o51lgMmbqWghE6ZhWq
# HZXHlcPq/dXq43b9xlpfCOsQYP2CmzDO+duFEqNHqYBBRTlVLJSB0INwaYNLyKyaUSqJt9w4NeGUuqmS1KYLRZ6fj6+b59dFj9DQ
# 2UJT1oTceqqxmlVCCNoSNY0JE0UcG2CqkEvlEnJiSaEAyKLXn6b5JH3efD8/TYtoEQzZfMhV6FGcnDR3yTVmNiviGjkTqzfTEMfc
# AaOAZdEGKZeLFf1kMj+d9jLJ8XU+9PP+MM12PB6+2tRtoBZQaDXnEguiWTNswcB79UA6LKFAIKlIxBKU1JyseVFJY08Uc+nwH6DZ
# zvMbbXwRzWZJkgePLLFzd6hGww/gaj1WCJTVLfSWWHMpiS17j4oFeKFNMh9ebP9ip4P/yyACeGrJGvCYj4bpiYOHTIEtxWE2kqIK
# SoE+HqYdOFhInSSKwcWuv4L7btP55/lNd2QEUXIGbZXGgEV09CVWbTKah0Jek1rOxsMvKMXzCHXUYCkwjdqsfr/7A1BLAQIUAxQA
# AAAIADBkjV2z72JAwCgAAIB6AAAhAAAAAAAAAAAAAACAAQAAAABjcmVhdG9yX2FuYWx5dGljc19pbnRlbGxpZ2VuY2UuanNQSwEC
# FAMUAAAACAAwZI1dLuc1wOcRAADzNQAAJgAAAAAAAAAAAAAAgAH/KAAAY3JlYXRvcl9hbmFseXRpY3NfaW50ZWxsaWdlbmNlLnRl
# c3QuanNQSwECFAMUAAAACAAwZI1d1945Uw0QAABrJQAAIQAAAAAAAAAAAAAAgAEqOwAAQ1JFQVRPUl9BTkFMWVRJQ1NfSU5URUxM
# SUdFTkNFLm1kUEsBAhQDFAAAAAgAMGSNXbQMw5PMAwAAxAgAAAgAAAAAAAAAAAAAAIABdksAAGFwcGx5LnB5UEsBAhQDFAAAAAgA
# MGSNXbELMrZHBgAAaQsAAA0AAAAAAAAAAAAAAIABaE8AAGNvbnRyYWN0Lmpzb25QSwECFAMUAAAACAAwZI1dDWkESvAWAADaPwAA
# EAAAAAAAAAAAAAAAgAHaVQAAbmF0aXZlX3ZlcmlmeS5weVBLAQIUAxQAAAAIADBkjV10Pf4pLAcAACYQAAAQAAAAAAAAAAAAAACA
# AfhsAAB2ZXJpZnlfY2Vuc3VzLnB5UEsBAhQDFAAAAAgAMGSNXTr/wc8EkQAAdOkAAB4AAAAAAAAAAAAAAIABUnQAAEhDLUNSRUFU
# T1ItSU5URUwtMDAxLXYyLjAuMC5zaFBLAQIUAxQAAAAIADBkjV1H0JY05wEAAPwCAAANAAAAAAAAAAAAAACAAZIFAQBtYW5pZmVz
# dC5qc29uUEsFBgAAAAAJAAkAZgIAAKQHAQAAAA==
# === HC_PAYLOAD_END ===
