#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
C=HC-CREATOR-INTEL-001; V=2.0.2
SELF=$(realpath "$0"); HASH=$(sha256sum "$SELF" | cut -d' ' -f1)
MODE=${1:-run}; ROOT=${HC_INTEL_STATE_ROOT:-$HOME/.local/state/home-center/campaigns/$C}
if [[ $MODE == status ]]; then [[ ! -f $ROOT/latest ]] || { read -r r < "$ROOT/latest"; cat "$r/result.txt" 2>/dev/null || tail -n 20 "$r/events.jsonl"; }; exit 0; fi
[[ $MODE == run || $MODE == selftest ]] || { echo 'Usage: run | selftest | status'; exit 2; }
[[ $MODE == selftest || ${HC_EXPECTED_SHA256:-} == "$HASH" ]] || { echo 'BLOCKED: SHA256 guard mismatch'; exit 20; }
for c in python3 git flock sha256sum; do command -v "$c" >/dev/null || { echo "BLOCKED: required $c missing; prior product commit preserved"; exit 21; }; done
mkdir -p "$ROOT/runs"; exec 9>"$ROOT/run.lock"; flock -n 9 || { echo 'BLOCKED: campaign already running'; exit 22; }
RUN=$(mktemp -d "$ROOT/runs/v$V-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX")
printf '%s\n' "$RUN" > "$ROOT/latest.tmp"; mv "$ROOT/latest.tmp" "$ROOT/latest"
printf 'CAMPAIGN=%s VERSION=%s SHA256=%s RUN=%s MODE=%s\n' "$C" "$V" "$HASH" "$RUN" "$MODE"
# Python is already a dependency of the exact previously executed native verifier.
# Extract only this packet's own runner, no remote code eval.
sed -n '/^# PYTHON_RUNNER_BEGIN$/,/^# PYTHON_RUNNER_END$/p' "$SELF" | sed '1d;$d' > "$RUN/runner.py"
if [[ $MODE == selftest ]]; then
  mkdir -p "$RUN/isolated-fixture-state"
  exec python3 "$RUN/runner.py" "$MODE" "$SELF" "$HASH" "$RUN/isolated-fixture-state" "$RUN"
fi
exec python3 "$RUN/runner.py" "$MODE" "$SELF" "$HASH" "$ROOT" "$RUN"
: <<'PYTHON_PAYLOAD_INERT'
# PYTHON_RUNNER_BEGIN
import base64, datetime, hashlib, io, json, os, pathlib, re, shlex, shutil, subprocess, sys, tempfile, time, urllib.request, zipfile
from pathlib import Path
C='HC-CREATOR-INTEL-001'; V='2.0.2'; PRODUCT='cd3379294f704fde8f6a5a8c311f74f91ebade75'; BASE='49126dc54672b64b860a440f5cbed24f2a86ee7e'; LINEAGE='eeae56052c6bef7c2525a8eacc4c2423e62008c2'; OLD_HASH='fbd31f957a8d1ac8e03dd9e0ffd2e66aaf13c435c8c147e793c429df012336e8'
REMOTE='https://github.com/Valar05/home-center.git'; PROJECT='home-center-dclar'; REGION='us-central1'; READY='https://us-central1-home-center-dclar.cloudfunctions.net/homeCenterMcp/ready'; DIR='tools/campaigns/'+C
REF='refs/heads/campaign/hc-creator-intel-001-v2.0.2-lineage'
FIELDS='json(state,serviceConfig.serviceAccountEmail,serviceConfig.uri,serviceConfig.environmentVariables.HOME_CENTER_SOURCE_COMMIT,serviceConfig.environmentVariables.HOME_CENTER_PUBLIC_MANIFEST_SHA256,serviceConfig.service,buildConfig.runtime,buildConfig.entryPoint,serviceConfig.timeoutSeconds,serviceConfig.availableMemory,serviceConfig.maxInstanceCount,serviceConfig.minInstanceCount,serviceConfig.ingressSettings,serviceConfig.availableCpu)'
DESC=['functions','describe','homeCenterMcp','--gen2','--project='+PROJECT,'--region='+REGION,'--format='+FIELDS]
MODE,SELF,HASH,ROOT,RUN=sys.argv[1:]; SELF,ROOT,RUN=map(Path,(SELF,ROOT,RUN)); stage='boot'; completed=['prior_product_G2_and_Git_owner_reported']; attempts=[]; result='UNEXPECTED_FAILURE'; action='Inspect classified terminal result; preserve verified Git checkpoint.'
class Block(Exception): pass
def atomic(p,obj):
    q=p.with_suffix('.tmp'); q.write_text(json.dumps(obj,indent=2)); q.replace(p)
def emit(kind,**data):
    e={'utc':datetime.datetime.now(datetime.timezone.utc).isoformat(),'stage':stage,'event':kind,**data}
    with (RUN/'events.jsonl').open('a') as f: f.write(json.dumps(e)+'\n'); f.flush(); os.fsync(f.fileno())
    print(kind, json.dumps(data,ensure_ascii=False),flush=True)
def block(code,what):
    global result,action
    result=code;action=what; raise Block(code)
def run(argv,seconds=45,cwd=None,env=None,interactive=False):
    try:
        p=subprocess.run(argv,cwd=cwd,env=env,timeout=seconds,stdin=None if interactive else subprocess.DEVNULL,stdout=None if interactive else subprocess.PIPE,stderr=None if interactive else subprocess.PIPE)
        return p.returncode,p.stdout or b'',p.stderr or b''
    except subprocess.TimeoutExpired:return 124,b'',b''
    except OSError:return 127,b'',b''
def classify(rc,err,phase):
    t=err.decode('utf-8','replace').lower()
    if rc==124:return 'TIMEOUT'
    if rc==127:return 'EXECUTABLE_UNAVAILABLE'
    if re.search(r'permission.denied|permission_denied|forbidden|\b403\b|does not have permission',t):return 'RESOURCE_AUTHORIZATION_DENIED' if phase!='auth' else 'AUTHORIZATION_DENIED'
    if re.search(r'not currently have an active account|no active account|reauth|invalid.grant|expired|unauthenticated|\b401\b|login',t):return 'AUTHENTICATION_UNAVAILABLE'
    if re.search(r'network|connection|dns|resolve|ssl|certificate|unreachable|timed out',t):return 'TRANSPORT_FAILURE'
    return {'version':'SDK_FUNCTIONAL_FAILURE','auth':'TOKEN_PROBE_FAILED','describe':'TARGET_DESCRIPTION_FAILED','deploy':'DEPLOY_COMMAND_FAILED'}.get(phase,'UNKNOWN_FAILURE')
def probe(route,runner=run):
    label,argv=route; facts={'route':label}
    for phase,args,secs in [('version',['version'],35),('auth',['auth','print-access-token'],45),('describe',DESC,60)]:
        rc,out,err=runner(argv+args,secs); code=classify(rc,err,phase) if rc else 'OK'
        if not rc and phase=='version' and b'Google Cloud SDK' not in out:code='SDK_VERSION_PROTOCOL_INVALID'
        if not rc and phase=='auth' and (not out.strip() or len(out.strip())<20):code='TOKEN_OUTPUT_INVALID'
        facts[phase]={'rc':rc,'classification':code}
        # Never store tokens or raw credential errors.
        if code!='OK':return facts,None
        if phase=='describe':
            try:
                obj=json.loads(out); sc=obj['serviceConfig']; bc=obj['buildConfig']; source=sc['environmentVariables']['HOME_CENTER_SOURCE_COMMIT']; assert re.fullmatch('[0-9a-f]{40}',source) and bc['runtime']=='nodejs22' and bc['entryPoint']=='homeCenterMcp' and sc['uri'].startswith('https://')
            except (ValueError,KeyError,TypeError,AttributeError,AssertionError):facts[phase]['classification']='TARGET_SCHEMA_OR_IDENTITY_INVALID';return facts,None
            facts['source']=source;facts['state']=obj.get('state');return facts,obj
    return facts,None
def discover(home=None,which=shutil.which):
    home=Path(home or Path.home()); candidates=[]; seen=set()
    def add(label,argv):
        k=tuple(argv)
        if k not in seen:seen.add(k);candidates.append((label,list(argv)))
    # Known Headcrab wrapper, ordinary SDK paths, and alternate existing Debian context.
    p=which('gcloud')
    if p:add('native-PATH',[p])
    for label,p in [('headcrab-wrapper',home/'.local/state/home-center/headcrab-home-center-deploy/bin/gcloud'),('sdk-home',home/'google-cloud-sdk/bin/gcloud'),('sdk-local',home/'.local/google-cloud-sdk/bin/gcloud'),('sdk-share',home/'.local/share/google-cloud-sdk/bin/gcloud'),('sdk-opt',home/'.local/opt/google-cloud-sdk/bin/gcloud')]:
        if p.is_file() and os.access(p,os.X_OK):add(label,[str(p)])
    proot=which('proot-distro')
    if proot:
        add('debian-existing',[proot,'login','debian','--bind',str(home)+':'+str(home),'--','gcloud'])
        # Existing capsule can have credentials inside its own HOME. Bind gives access to pinned source path.
    return candidates
def select(routes,runner=run,record=lambda x:None):
    for route in routes:
        f,b=probe(route,runner);record(f)
        if b is not None:return route,b
    return None,None
def sha(b):return hashlib.sha256(b).hexdigest()
def extract_verifier(old):
    if sha(old)!=OLD_HASH:raise ValueError('PREDECESSOR_HASH_MISMATCH')
    raw=old.split(b'\n# === HC_PAYLOAD_START ===\n',1)[1].split(b'\n# === HC_PAYLOAD_END ===',1)[0]
    z=zipfile.ZipFile(io.BytesIO(base64.b64decode(b''.join(l[2:] for l in raw.splitlines()),validate=True)))
    m=json.loads(z.read('manifest.json')); verifier=z.read('native_verify.py')
    if sha(verifier)!=m['native_verify.py']:raise ValueError('NATIVE_VERIFIER_HASH_MISMATCH')
    return verifier
def git(argv,cwd,timeout=180,optional=False):
    rc,o,e=run(['git']+argv,timeout,cwd,{**os.environ,'GIT_TERMINAL_PROMPT':'0','GIT_LFS_SKIP_SMUDGE':'1'})
    if rc and not optional:block('GIT_'+argv[0].upper()+'_FAILED','Check Git network/auth; no product rewrite; exit '+str(rc))
    return rc,o

def checkout():
    global stage
    stage='source_reconcile'; tree=RUN/'source'; rc,_=git(['-c','core.autocrlf=false','-c','core.filemode=false','clone','--no-tags','--branch','main',REMOTE,str(tree)],RUN,600)
    head=git(['rev-parse','HEAD'],tree)[1].decode().strip(); remote=git(['ls-remote','origin','refs/heads/main'],tree)[1].decode().split()[0]
    if head!=PRODUCT or remote!=PRODUCT:block('MAIN_CHANGED_REVIEW_REQUIRED','Expected exact verified product '+PRODUCT+'; no deployment of changed main.')
    if git(['status','--porcelain=v1','--untracked-files=all'],tree)[1]:block('ISOLATED_CHECKOUT_DIRTY','Preserved new checkout; no destructive cleanup.')
    git(['fetch','--no-tags','origin','refs/heads/campaign/hc-creator-intel-001-v2.0.1-lineage'],tree)
    if git(['rev-parse','FETCH_HEAD'],tree)[1].decode().strip()!=LINEAGE:block('PREDECESSOR_LINEAGE_CHANGED','Inspect remote lineage before deployment.')
    old=git(['show',LINEAGE+':'+DIR+'/'+C+'-v2.0.1.sh'],tree)[1]
    if sha(old)!=OLD_HASH:block('PREDECESSOR_HASH_MISMATCH','No execution of unverified predecessor bytes.')
    completed.append('exact_remote_product_and_predecessor_verified');emit('CHECKPOINT',product=PRODUCT,lineage=LINEAGE)
    # Native verifier comes from exact remote packet; no new product code or verifier substitution.
    (RUN/'native_verify.py').write_bytes(extract_verifier(old))
    # Publish only new script on descendant lineage, never main. Reconcile lost ACK.
    stage='lineage'; lt=RUN/'lineage';git(['worktree','add','--detach',str(lt),LINEAGE],tree)
    dest=lt/DIR/(C+'-v'+V+'.sh');dest.parent.mkdir(parents=True,exist_ok=True)
    remote_ref=git(['ls-remote','origin',REF],tree)[1].decode().split()
    if not remote_ref:
        if dest.exists() and sha(dest.read_bytes())!=HASH:block('IMMUTABLE_LINEAGE_COLLISION','Existing version differs; preserve bytes.')
        shutil.copyfile(SELF,dest);git(['add','--',str(dest.relative_to(lt))],lt)
        if sha(git(['show',':'+str(dest.relative_to(lt))],lt)[1])!=HASH:block('STAGED_SCRIPT_HASH_MISMATCH','Do not publish wrong bytes.')
        if git(['var','GIT_AUTHOR_IDENT'],lt,optional=True)[0]:git(['config','user.name','Home Center Campaign'],lt);git(['config','user.email','home-center-campaign@users.noreply.github.com'],lt)
        git(['commit','-m',C+' v'+V+' cloud recovery lineage'],lt)
        git(['push','origin','HEAD:'+REF],lt,180,optional=True)
    git(['fetch','--no-tags','origin',REF],tree)
    commit=git(['rev-parse','FETCH_HEAD'],tree)[1].decode().strip(); remote_blob=git(['show',commit+':'+str(dest.relative_to(lt))],tree)[1]
    if sha(remote_blob)!=HASH:block('REMOTE_LINEAGE_HASH_MISMATCH','Do not deploy; preserve both versions.')
    completed.append('new_script_remote_lineage_verified');emit('LINEAGE',commit=commit,sha256=HASH)
    # Existing release gate uses clean exact main.
    rc,o,e=run(['sh',str(tree/'tools/assert_home_center_mcp_main_release.sh'),str(tree)],60,tree)
    if rc:block('MAIN_RELEASE_GATE_FAILED','Exact release guard failed; no deploy.')
    emit('MAIN_RELEASE_GATE_PASS',product=PRODUCT)
    return tree

def same_config(b,a,manifest):
    try:
        bs,as_=b['serviceConfig'],a['serviceConfig']; env=as_['environmentVariables']
        if a['state']!='ACTIVE' or env['HOME_CENTER_SOURCE_COMMIT']!=PRODUCT or env['HOME_CENTER_PUBLIC_MANIFEST_SHA256']!=manifest:return False
        return all(bs.get(k)==as_.get(k) for k in ['serviceAccountEmail','timeoutSeconds','availableMemory','maxInstanceCount','minInstanceCount','ingressSettings','availableCpu','service','uri']) and all(b['buildConfig'].get(k)==a['buildConfig'].get(k) for k in ['runtime','entryPoint'])
    except (KeyError,TypeError):return False
def ready(manifest):
    try:
        with urllib.request.urlopen(READY,timeout=20) as f:r=json.loads(f.read(100000))
        x=r['releaseIdentity'];return r['ready'] is True and x['sourceRepository']=='Valar05/home-center' and x['sourceCommit']==PRODUCT and x['publicManifestSha256']==manifest
    except Exception:return False

def deployment(tree,route,before,runner=run,readycheck=ready,wait=time.sleep):
    global stage
    stage='deploy'; manifest=json.loads((tree/'contracts/home-center-public-tool-manifest.v1.json').read_text())['manifestSha256']; assert re.fullmatch('[a-f0-9]{64}',manifest)
    sc=before['serviceConfig']; live=sc['environmentVariables']['HOME_CENTER_SOURCE_COMMIT']; argv=route[1]; intent=ROOT/'deploy-intent-v2.0.2.json'
    baseline=before
    if intent.exists():
        prior=json.loads(intent.read_text()); baseline=prior.get('baseline',before)
    if live not in (BASE,PRODUCT):block('LIVE_SOURCE_CHANGED','Current release is not the preserved expected baseline or product; no overwrite.')
    if before['state']!='ACTIVE':block('FUNCTION_NOT_ACTIVE','Existing cloud operation may be running; reconcile before any deployment.')
    if live!=PRODUCT:
        if intent.exists():
            old=json.loads(intent.read_text())
            if old.get('product')==PRODUCT:block('PRIOR_DEPLOY_ATTEMPT_UNRESOLVED','Prior deploy may have taken effect; no blind replay. Verify cloud operation outcome before retry.')
            block('DEPLOY_INTENT_CONFLICT','Preserve previous intent; no duplicate mutation.')
        atomic(intent,{'product':PRODUCT,'prior':live,'route':route[0],'run':str(RUN),'status':'attempt_started','baseline':before})
        args=['functions','deploy','homeCenterMcp','--gen2','--project='+PROJECT,'--region='+REGION,'--runtime=nodejs22','--source='+str(tree/'functions'),'--entry-point=homeCenterMcp','--trigger-http','--update-env-vars=GOOGLE_CLOUD_PROJECT='+PROJECT+',HOME_CENTER_SOURCE_REPOSITORY=Valar05/home-center,HOME_CENTER_SOURCE_COMMIT='+PRODUCT+',HOME_CENTER_SOURCE_REF=refs/heads/main,HOME_CENTER_PUBLIC_MANIFEST_SHA256='+manifest,'--quiet']
        emit('DEPLOY_START',route=route[0],source=PRODUCT)
        rc,o,e=runner(argv+args,1800); code='OK' if rc==0 else classify(rc,e,'deploy');emit('DEPLOY_RETURN',rc=rc,classification=code)
        # Definitive provider denial can be retried only after a later authorized invocation with changed evidence.
        atomic(intent,{'product':PRODUCT,'prior':live,'route':route[0],'run':str(RUN),'status':'command_returned','rc':rc,'classification':code,'baseline':before})
    else:emit('REUSE_DEPLOYED_SOURCE',source=PRODUCT)
    stage='live_release'
    for n in range(6):
        fact,after=probe(route,runner); emit('READBACK_PROBE',attempt=n+1,**fact)
        if after and same_config(baseline,after,manifest) and readycheck(manifest):
            if intent.exists():atomic(intent,{'product':PRODUCT,'status':'verified_live','run':str(RUN),'baseline':baseline})
            completed.append('exact_live_release_and_config_verified');emit('LIVE_RELEASE_VERIFIED',commit=PRODUCT);return True
        if n<5:wait(10)
    block('DEPLOYMENT_OR_RUNTIME_READBACK_UNVERIFIED','Do not replay deployment; reconcile actual cloud operation and runtime configuration first.')

def native(route):
    global stage,result,action
    stage='native_provider_acceptance'; bindir=RUN/'bin';bindir.mkdir(exist_ok=True); wrapper=bindir/'gcloud';wrapper.write_text('#!/usr/bin/env bash\nexec '+shlex.join(route[1])+' "$@"\n');wrapper.chmod(0o700)
    # Use the same healthy execution context in all calls of the preserved verifier.
    # The shell interpreter is the actual Termux bash, not /usr/bin/env on Android.
    wrapper.write_text('#!'+shutil.which('bash')+'\nexec '+shlex.join(route[1])+' "$@"\n')
    env={**os.environ,'PATH':str(bindir)+os.pathsep+os.environ['PATH']}
    rc,_,_=run([sys.executable,str(RUN/'native_verify.py'),'--selftest'],30,env=env)
    if rc:block('NATIVE_VERIFIER_SELFTEST_FAILED','Live deployment preserved; native verifier fixture failed.')
    rc,_,_=run([sys.executable,str(RUN/'native_verify.py'),str(RUN)],1800,env=env,interactive=True)
    try:s=json.loads((RUN/'native-verification.json').read_text());result=s['status']
    except Exception:block('NATIVE_VERIFIER_RECEIPT_MISSING','Live release preserved; native verification interrupted or missing.')
    if rc or not s.get('observedProfiles'):block(result,'Live deployment preserved; native data/owner OAuth or approval remains unverified.')
    completed.append('native_targeted_rows_observed');action='Fresh native report verification remains required for missing coverage; no polling or duplicate job creation.'
    if s.get('actualReachDataVerified'):completed.append('native_reach_data_observed')
    if s.get('allAdvertisedBulkTypesSampled'):completed.append('advertised_bulk_types_sampled')
    emit('NATIVE_CHECKPOINT',status=result,observedProfiles=s.get('observedProfiles'),reach=s.get('actualReachDataVerified'),allBulk=s.get('allAdvertisedBulkTypesSampled'))

def selftest():
    global stage,result
    stage='recovery_fixtures'; fixture={'state':'ACTIVE','serviceConfig':{'uri':'https://example.invalid','environmentVariables':{'HOME_CENTER_SOURCE_COMMIT':BASE,'HOME_CENTER_PUBLIC_MANIFEST_SHA256':'a'*64}},'buildConfig':{'runtime':'nodejs22','entryPoint':'homeCenterMcp'}}
    def fake(spec):
        def r(argv,secs):
            key=argv[0]; phase='version' if 'version' in argv else 'auth' if 'print-access-token' in argv else 'describe'; failure=spec.get((key,phase))
            if failure:return failure
            return 0,{'version':b'Google Cloud SDK 999','auth':b'fixture-token-never-stored-123456789','describe':json.dumps(fixture).encode()}[phase],b''
        return r
    primary=('primary',['primary']); alt=('alternate',['alternate']); rows=[]
    tests=[('missing-primary-alternate-healthy',[],{},'alternate'),('unhealthy-primary-alternate-healthy',[primary],{('primary','version'):(1,b'',b'broken')},'alternate'),('auth-primary-alternate-healthy',[primary],{('primary','auth'):(1,b'',b'invalid_grant')},'alternate'),('describe-denied-alternate-healthy',[primary],{('primary','describe'):(1,b'',b'403 forbidden')},'alternate'),('multi-fault-exhausted',[primary],{('primary','version'):(127,b'',b''),('alternate','auth'):(1,b'',b'invalid_grant')},None),('healthy-primary-no-redundant-alternate',[primary],{},'primary'),('wrong-output-protocol',[primary],{('primary','version'):(0,b'not sdk',b'')},'alternate'),('transport-timeout-alternate',[primary],{('primary','describe'):(124,b'',b'')},'alternate')]
    for name,p,spec,expected in tests:
        rows=[]; route,_=select(p+[alt],fake(spec),rows.append);assert (route[0] if route else None)==expected,name
        assert 'fixture-token' not in json.dumps(rows),name
        if name=='multi-fault-exhausted':assert rows[0]['version']['classification']=='EXECUTABLE_UNAVAILABLE' and rows[1]['auth']['classification']=='AUTHENTICATION_UNAVAILABLE'
        emit('FIXTURE_PASS',id=name)
    with tempfile.TemporaryDirectory(dir=RUN) as d:
        h=Path(d); q=h/'.local/state/home-center/headcrab-home-center-deploy/bin/gcloud';q.parent.mkdir(parents=True);q.write_text('#!/bin/sh\n');q.chmod(0o700)
        got=discover(h,lambda n:'/fixture/proot-distro' if n=='proot-distro' else None);assert [x[0] for x in got]==['headcrab-wrapper','debian-existing'];emit('FIXTURE_PASS',id='actual-discovery-existing-wrapper-capsule')
    # Actual subprocess execution: primary exits nonzero, existing alternate CLI returns a target descriptor.
    with tempfile.TemporaryDirectory(dir=RUN) as d:
        h=Path(d); p=h/'broken-gcloud'; a=h/'healthy-gcloud'
        p.write_text('#!'+sys.executable+'\nimport sys\nsys.exit(7)\n'); p.chmod(0o700)
        a.write_text('#!'+sys.executable+'\nimport sys\na=sys.argv[1:]\nif a==["version"]:print("Google Cloud SDK fixture")\nelif a==["auth","print-access-token"]:print("fixture-token-never-stored-123456789")\nelif a[:2]==["functions","describe"]:print('+repr(json.dumps(fixture))+')\nelse:sys.exit(9)\n');a.chmod(0o700)
        rows=[]; got,b=select([('broken',[str(p)]),('healthy',[str(a)])],record=rows.append);assert got[0]=='healthy' and b==fixture and rows[0]['version']['rc']==7 and 'fixture-token' not in json.dumps(rows)
        emit('FIXTURE_PASS',id='actual-subprocess-alternate-binding')
    a=json.loads(json.dumps(fixture));a['serviceConfig']['environmentVariables']['HOME_CENTER_SOURCE_COMMIT']=PRODUCT;assert same_config(fixture,a,'a'*64);a['serviceConfig']['timeoutSeconds']=1;assert not same_config(fixture,a,'a'*64);emit('FIXTURE_PASS',id='runtime-drift-rejected')
    # Exercise actual deployment driver, including no-replay after ambiguous return and resume of deployed release.
    t=RUN/'fixture-tree';(t/'contracts').mkdir(parents=True);(t/'contracts/home-center-public-tool-manifest.v1.json').write_text(json.dumps({'manifestSha256':'a'*64}));(t/'functions').mkdir();calls=[]
    after=json.loads(json.dumps(fixture));after['serviceConfig']['environmentVariables']['HOME_CENTER_SOURCE_COMMIT']=PRODUCT
    def dr(argv,secs):
        calls.append(argv)
        if 'deploy' in argv:return 124,b'',b''
        if 'version' in argv:return 0,b'Google Cloud SDK 999',b''
        if 'print-access-token' in argv:return 0,b'fixture-token-never-stored-123456789',b''
        return 0,json.dumps(after).encode(),b''
    # Fixture intent lives in isolated selftest ROOT; run mode invokes selftest in a separate child root.
    assert deployment(t,alt,fixture,dr,lambda m:True,lambda n:None);assert sum('deploy' in a for a in calls)==1
    assert deployment(t,alt,after,dr,lambda m:True,lambda n:None);assert sum('deploy' in a for a in calls)==1;emit('FIXTURE_PASS',id='lost-ack-readback-and-no-redeploy')
    # A second attempt on old state is refused by the actual same intent guard.
    try:deployment(t,alt,fixture,dr,lambda m:True,lambda n:None);raise AssertionError('duplicate deploy')
    except Block as e:assert str(e)=='PRIOR_DEPLOY_ATTEMPT_UNRESOLVED'
    assert sum('deploy' in a for a in calls)==1;emit('FIXTURE_PASS',id='unresolved-intent-no-blind-replay')
    result='G1_G2_RECOVERY_FIXTURES_PASS'; globals()['action']='Fixture only; live target untouched.'; globals()['completed']=['recovery_fixture_suite_passed']

try:
    if MODE=='selftest':selftest()
    else:
        stage='G2_recovery_fixtures'; # run same exact functions in independent root before any mutation
        fixture_root=RUN/'fixture-state';fixture_root.mkdir();fixture_run=fixture_root/'run';fixture_run.mkdir()
        p=subprocess.run([sys.executable,str(RUN/'runner.py'),'selftest',str(SELF),HASH,str(fixture_root),str(fixture_run)])
        if p.returncode:block('RECOVERY_FIXTURE_FAILED','No cloud mutation; prior product intact.')
        completed.append('recovery_fixture_suite_passed');tree=checkout()
        stage='cloud_route_discovery';routes=discover();emit('ROUTE_CANDIDATES',ids=[x[0] for x in routes])
        def record(f):attempts.append(f);emit('ROUTE_PROBE',**f)
        route,before=select(routes,record=record)
        if not route:
            # An owner may already have an installed context but no valid login. Do not auto-enroll or expand IAM.
            # Offer a single explicit reauthorization gesture only for an actual auth failure, using the same SDK.
            auth_failed=[x for x in attempts if x.get('auth',{}).get('classification') in ('AUTHENTICATION_UNAVAILABLE','TOKEN_PROBE_FAILED','TOKEN_OUTPUT_INVALID')]
            if auth_failed and sys.stdin.isatty():
                label=auth_failed[0]['route']; candidate=next(r for r in routes if r[0]==label)
                print('Existing SDK found but authentication is unavailable. Type LOGIN to reauthorize this same Google CLI context (or Enter to leave unchanged): ',end='',flush=True)
                if input().strip()=='LOGIN':
                    rc,_,_=run(candidate[1]+['auth','login','--no-launch-browser'],300,interactive=True);emit('OWNER_AUTH_RECOVERY',route=label,rc=rc)
                    route,before=select(routes,record=record)
            if not route:
                reasons=','.join(f['route']+':'+next((v['classification'] for k,v in f.items() if isinstance(v,dict) and v.get('classification')!='OK'),'UNKNOWN') for f in attempts) or 'NO_EXISTING_SDK_OR_CAPSULE_ROUTE'
                block('CLOUD_ROUTES_EXHAUSTED','Existing route outcomes: '+reasons+'. Restore the specifically failed existing SDK/auth/target permission; no IAM changes or blind install.')
        emit('ROUTE_SELECTED',route=route[0]);completed.append('cloud_route_healthy_target_describe');atomic(RUN/'cloud-before.json',before)
        if git(['ls-remote','origin','refs/heads/main'],tree)[1].decode().split()[0]!=PRODUCT:block('MAIN_ADVANCED_BEFORE_DEPLOY','Reconcile new main; no deployment of stale source.')
        deployment(tree,route,before);native(route)
except Block as e:pass
except (KeyboardInterrupt,EOFError):result='OWNER_INTERRUPTED';action='Resume same hash-guarded script; completed checkpoints preserved.'
except Exception as e:result='UNEXPECTED_'+type(e).__name__.upper();action='Unexpected runner error at '+stage+'; no automatic mutation replay.';emit('UNEXPECTED_ERROR',type=type(e).__name__)
finally:
    ok=result=='G1_G2_RECOVERY_FIXTURES_PASS' or result.startswith('NATIVE_TARGETED_')
    rec={'campaign':C,'version':V,'sha256':HASH,'stage':stage,'result':result,'completed':completed,'attempts':attempts,'next_action':action,'exit':0 if ok else 1}
    atomic(RUN/'result.json',rec);(RUN/'result.txt').write_text('\n'.join(f'{k.upper()}={json.dumps(v) if isinstance(v,(list,dict)) else v}' for k,v in rec.items())+'\n');print((RUN/'result.txt').read_text(),flush=True)
    sys.exit(0 if ok else 1)
# PYTHON_RUNNER_END
PYTHON_PAYLOAD_INERT
