#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
C=HC-CREATOR-INTEL-001; V=2.0.3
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
  exec python3 -E "$RUN/runner.py" "$MODE" "$SELF" "$HASH" "$RUN/isolated-fixture-state" "$RUN"
fi
exec python3 -E "$RUN/runner.py" "$MODE" "$SELF" "$HASH" "$ROOT" "$RUN"
: <<'PYTHON_PAYLOAD_INERT'
# PYTHON_RUNNER_BEGIN
import base64, datetime, hashlib, io, json, os, pathlib, re, shlex, shutil, subprocess, sys, tempfile, time, urllib.request, zipfile, tarfile
from pathlib import Path
C='HC-CREATOR-INTEL-001'; V='2.0.3'; PRODUCT='cd3379294f704fde8f6a5a8c311f74f91ebade75'; BASE='49126dc54672b64b860a440f5cbed24f2a86ee7e'; LINEAGE='eeae56052c6bef7c2525a8eacc4c2423e62008c2'; OLD_HASH='fbd31f957a8d1ac8e03dd9e0ffd2e66aaf13c435c8c147e793c429df012336e8'
REMOTE='https://github.com/Valar05/home-center.git'; PROJECT='home-center-dclar'; REGION='us-central1'; READY='https://us-central1-home-center-dclar.cloudfunctions.net/homeCenterMcp/ready'; DIR='tools/campaigns/'+C
REF='refs/heads/campaign/hc-creator-intel-001-v2.0.3-lineage'
PREV_LINEAGE='19f8c691250b125d55db00c83630710df10ead23'; PREV_HASH='3e1fbb8ea23f501c443a3d4b38f96194dbd274f32ecfb42bce7d98dbd0b9dca6'; VERIFIED_PRODUCT=PRODUCT
FIELDS='json(state,serviceConfig.serviceAccountEmail,serviceConfig.uri,serviceConfig.environmentVariables.HOME_CENTER_SOURCE_COMMIT,serviceConfig.environmentVariables.HOME_CENTER_PUBLIC_MANIFEST_SHA256,serviceConfig.service,buildConfig.runtime,buildConfig.entryPoint,serviceConfig.timeoutSeconds,serviceConfig.availableMemory,serviceConfig.maxInstanceCount,serviceConfig.minInstanceCount,serviceConfig.ingressSettings,serviceConfig.availableCpu)'
DESC=['functions','describe','homeCenterMcp','--gen2','--project='+PROJECT,'--region='+REGION,'--format='+FIELDS]
MODE,SELF,HASH,ROOT,RUN=sys.argv[1:]; SELF,ROOT,RUN=map(Path,(SELF,ROOT,RUN)); stage='boot'; completed=['prior_product_G2_and_Git_owner_reported']; attempts=[]; result='UNEXPECTED_FAILURE'; action='Inspect classified terminal result; preserve verified Git checkpoint.'
class Block(Exception): pass
def atomic(p,obj):
    q=p.with_suffix('.tmp'); q.write_text(json.dumps(obj,indent=2)); q.replace(p)
def emit(kind,**data):
    e={'utc':datetime.datetime.now(datetime.timezone.utc).isoformat(),'stage':stage,'event':kind,**data}
    with (RUN/'events.jsonl').open('a') as f: f.write(json.dumps(e)+'\n'); f.flush(); os.fsync(f.fileno())
    print(('FIXTURE_' if MODE=='selftest' and not kind.startswith('FIXTURE_') else '')+kind, json.dumps(data,ensure_ascii=False),flush=True)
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

# Verified Google archive, Dec 11 2026: https://docs.cloud.google.com/sdk/docs/downloads-versioned-archives
# 595.0.0, immutable digest; fallback alias accepted only if the SAME digest matches.
SDK_VERSION='595.0.0'
SDK_PINS={'aarch64':('arm','5d4921995f09a83eddd3bb96ac3d5d074d22d204fb7d5a3c6992c1e9163a2af4'),'x86_64':('x86_64','f753f7f907002d1af745f53751e016b96f240e756bb27d939274e018d58d0b2d')}
def file_sha(p):
    h=hashlib.sha256()
    with p.open('rb') as f:
        for b in iter(lambda:f.read(1024*1024),b''):h.update(b)
    return h.hexdigest()
def fetch_sdk(urls,dest,digest,opener=urllib.request.urlopen):
    if dest.is_file() and file_sha(dest)==digest:emit('SDK_ARCHIVE_CACHE_VERIFIED',sha256=digest);return True
    for candidate in sorted(dest.parent.glob(dest.name+'.v*'))[:20]:
        if candidate.is_file() and '.partial-' not in candidate.name and file_sha(candidate)==digest:emit('SDK_ARCHIVE_CACHE_VERIFIED',sha256=digest);return candidate
    if dest.exists():emit('SDK_ARCHIVE_BAD_CACHE_PRESERVED');dest=dest.with_name(dest.name+'.'+RUN.name)
    # Keep invalid/incomplete downloads private, never execute them or overwrite previous bytes.
    for idx,url in enumerate(urls):
        tmp=dest.with_name(dest.name+'.'+str(idx)+'.partial-'+RUN.name)
        try:
            h=hashlib.sha256();size=0;deadline=time.monotonic()+600
            with opener(url,timeout=30) as src,tmp.open('xb') as out:
                while True:
                    b=src.read(1024*1024)
                    if not b:break
                    size+=len(b)
                    if size>140*1024*1024 or time.monotonic()>deadline:raise ValueError('download budget')
                    h.update(b);out.write(b)
                out.flush();os.fsync(out.fileno())
            if h.hexdigest()!=digest:emit('SDK_DOWNLOAD_HASH_REJECTED',candidate=idx,bytes=size);continue
            os.replace(tmp,dest);emit('SDK_ARCHIVE_VERIFIED',sha256=digest,bytes=size);return dest
        except (OSError,ValueError,TimeoutError) as e:emit('SDK_DOWNLOAD_FAILED',candidate=idx,reason=type(e).__name__)
    return None
def unpack_sdk(archive,destination,digest):
    if file_sha(archive)!=digest:raise ValueError('SDK_ARCHIVE_HASH_MISMATCH')
    if not hasattr(tarfile,'data_filter'):raise ValueError('SAFE_TAR_FILTER_UNAVAILABLE')
    if destination.exists():raise ValueError('SDK_DESTINATION_COLLISION')
    destination.mkdir(mode=0o700)
    with tarfile.open(archive,'r:gz') as t:
        members=t.getmembers()
        if len(members)>150000 or sum(x.size for x in members)>1200*1024*1024:raise ValueError('SDK_ARCHIVE_EXTRACTION_BUDGET')
        if any(not (x.name=='google-cloud-sdk' or x.name.startswith('google-cloud-sdk/')) for x in members):raise ValueError('SDK_ARCHIVE_ROOT_INVALID')
        for m in members:tarfile.data_filter(m,str(destination))
        t.extractall(destination,members=members,filter='data')
    binpath=destination/'google-cloud-sdk/bin/gcloud'
    if not binpath.is_file() or not os.access(binpath,os.X_OK):raise ValueError('SDK_EXECUTABLE_NOT_EXTRACTED')
    return binpath
def consent(prompt,word):
    if not sys.stdin.isatty():return False
    print(prompt+' Type '+word+' to continue (Enter declines): ',end='',flush=True)
    try:return input().strip()==word
    except EOFError:return False
def capsule_probe(prefix,runner=run):
    rc,o,e=runner(prefix+['/bin/sh','-c','printf "HC_CAPSULE_OK\\n"; uname -m; command -v gcloud || true'],40)
    lines=o.decode('utf-8','replace').splitlines()
    facts={'rc':rc,'entered':rc==0 and 'HC_CAPSULE_OK' in lines,'architecture':None,'inner_cli_present':None}
    if facts['entered']:
        n=lines.index('HC_CAPSULE_OK');facts['architecture']=lines[n+1].strip() if n+1<len(lines) else None;facts['inner_cli_present']=bool(n+2<len(lines) and lines[n+2].startswith('/'))
    else:facts['classification']=classify(rc,e,'capsule') if rc else 'CAPSULE_PROTOCOL_INVALID'
    return facts
def resolve_debian_image():
    # Modern proot-distro supports content-addressed OCI install. Resolve official library/debian:12-slim
    # over TLS, pin exact returned manifest bytes and require explicit owner consent before install.
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self,*args,**kwargs):return None
    op=urllib.request.build_opener(NoRedirect)
    with op.open('https://auth.docker.io/token?service=registry.docker.io&scope=repository:library/debian:pull',timeout=20) as r:token=json.loads(r.read(65536))['token']
    req=urllib.request.Request('https://registry-1.docker.io/v2/library/debian/manifests/12-slim',headers={'Authorization':'Bearer '+token,'Accept':'application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json'})
    with op.open(req,timeout=30) as r:data=r.read(2*1024*1024+1);digest=r.headers.get('Docker-Content-Digest','')
    if len(data)>2*1024*1024 or digest!='sha256:'+hashlib.sha256(data).hexdigest():raise ValueError('OCI_MANIFEST_DIGEST_MISMATCH')
    obj=json.loads(data);platform={'aarch64':'arm64','x86_64':'amd64'}.get(os.uname().machine)
    if not platform or not any(x.get('platform',{}).get('architecture')==platform and x.get('platform',{}).get('os')=='linux' for x in obj.get('manifests',[])):raise ValueError('OCI_ARCH_UNAVAILABLE')
    emit('DEBIAN_OCI_MANIFEST_PINNED',digest=digest,architecture=platform)
    return 'debian:12-slim@'+digest
def bootstrap_sdk(routes,runner=run,ask=consent,home=None,which=shutil.which,fetcher=fetch_sdk,pins=SDK_PINS,free_bytes=None):
    home=Path(home or Path.home());proot=which('proot-distro')
    if not ROOT.resolve().is_relative_to(home.resolve()):return [],'SDK_CACHE_OUTSIDE_APPROVED_HOME_BIND'
    if not proot:
        # Authorized install only from the existing signed Termux package repository; no repo changes.
        apt=which('apt-get');ac=which('apt-cache')
        if not apt or not ac:return [],'PROOT_LAUNCHER_AND_SIGNED_PACKAGE_TOOLS_UNAVAILABLE'
        rc,o,e=runner([ac,'policy','proot-distro'],20);m=re.search(rb'Candidate:\s*([^\s]+)',o)
        if rc or not m or m[1]==b'(none)':return [],'PROOT_PACKAGE_CANDIDATE_UNAVAILABLE'
        pin='proot-distro='+m[1].decode();
        if not ask('Install missing Termux proot-distro from its existing signed repository at '+pin+'?','INSTALL'):return [],'PROOT_INSTALL_DECLINED_OR_NO_TTY'
        rc,o,e=runner([apt,'-y','--no-remove','--no-upgrade','install',pin],600);emit('PROOT_INSTALL_RESULT',rc=rc)
        proot=which('proot-distro')
        if not proot:return [],'PROOT_INSTALL_NOT_VERIFIED'
    prefix=[proot,'login','debian','--bind',str(home)+':'+str(home),'--']
    fact=capsule_probe(prefix,runner);emit('CAPSULE_PROBE',**fact)
    if not fact['entered']:
        altprefix=[proot,'login','--bind',str(home)+':'+str(home),'debian','--'];altfact=capsule_probe(altprefix,runner);emit('CAPSULE_PROBE_ALTERNATE_ARGV',**altfact)
        if altfact['entered']:prefix,fact=altprefix,altfact
    if not fact['entered']:
        # Do not reinstall over an existing or ambiguous rootfs. Only create a verified missing capsule.
        rootfs=Path(os.environ.get('PREFIX','/data/data/com.termux/files/usr'))/'var/lib/proot-distro/installed-rootfs/debian'
        definition=Path(os.environ.get('PREFIX','/data/data/com.termux/files/usr'))/'etc/proot-distro/debian.sh'
        rc,o,e=runner([proot,'list'],30);listing=o.decode('utf-8','replace')
        # Old proot-distro uses installed-rootfs; require trusted installed definition with pinned tarball digest.
        modern=rootfs.parent.parent/'containers'/'debian'
        if rootfs.exists() or rootfs.is_symlink() or modern.exists() or modern.is_symlink() or rc:return [],'DEBIAN_CAPSULE_ENTRY_FAILED_EXISTENCE_OR_PROVENANCE_UNVERIFIED'
        if definition.is_file():
            d=definition.read_text(errors='replace')
            if not re.search(r'TARBALL_SHA256',d) or not re.search(r'[0-9a-fA-F]{64}',d):return [],'DEBIAN_CAPSULE_PIN_UNAVAILABLE'
            install_args=[proot,'install','debian'];msg='Create missing Debian capsule using installed checksum-pinned definition?'
        else:
            rc,o,e=runner([proot,'install','--help'],20)
            if rc or b'--name' not in o:return [],'DEBIAN_INSTALL_INTERFACE_UNVERIFIED'
            try:ref=resolve_debian_image()
            except Exception as e:emit('DEBIAN_IMAGE_RESOLUTION_FAILED',reason=type(e).__name__);return [],'DEBIAN_OCI_PIN_RESOLUTION_FAILED'
            install_args=[proot,'install',ref,'--name','debian'];msg='Create missing Debian capsule using official Debian 12 OCI image pinned to '+ref+'?'
        if not ask(msg,'INSTALL'):return [],'DEBIAN_INSTALL_DECLINED_OR_NO_TTY'
        rc,o,e=runner(install_args,900);emit('DEBIAN_INSTALL_RESULT',rc=rc)
        fact=capsule_probe(prefix,runner);emit('CAPSULE_RETEST',**fact)
        if not fact['entered']:return [],'DEBIAN_CAPSULE_REPAIR_UNVERIFIED'
    if not hasattr(tarfile,'data_filter'):return [],'SAFE_TAR_FILTER_UNAVAILABLE'
    arch=fact['architecture'];pin=pins.get(arch)
    if not pin:return [],'DEBIAN_ARCHITECTURE_UNSUPPORTED_OR_UNKNOWN'
    suffix,digest=pin;cache=ROOT/'sdk-cache';cache.mkdir(exist_ok=True)
    if (shutil.disk_usage(cache).free if free_bytes is None else free_bytes)<1500*1024*1024 and not (cache/('installed-'+SDK_VERSION+'-'+suffix+'-'+digest[:16])/'hc-archive.json').is_file():return [],'SDK_DISK_BUDGET_INSUFFICIENT_1_5_GIB'
    # SDK archive is a self-contained install in a private new directory; no profile edits or package upgrades.
    dest=cache/(SDK_VERSION+'-'+suffix+'-'+digest[:16]+'.tar.gz');base='https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/'
    name='google-cloud-cli-'+SDK_VERSION+'-linux-'+suffix+'.tar.gz'
    got=fetcher([base+name,'https://storage.googleapis.com/cloud-sdk-release/'+name,base+'google-cloud-cli-linux-'+suffix+'.tar.gz'],dest,digest)
    if not got:return [],'SDK_DOWNLOAD_OR_HASH_VERIFICATION_EXHAUSTED'
    if got is True:got=dest
    # All paths beneath private campaign root are already within HOME bound into capsule.
    if not ROOT.resolve().is_relative_to(home.resolve()):return [],'SDK_CACHE_OUTSIDE_APPROVED_HOME_BIND'
    sdk=cache/('installed-'+SDK_VERSION+'-'+suffix+'-'+digest[:16]);marker=sdk/'hc-archive.json'
    try:
        if sdk.exists():
            if not marker.is_file() or json.loads(marker.read_text()).get('archiveSha256')!=digest:return [],'SDK_EXISTING_INSTALL_IDENTITY_UNVERIFIED'
            binary=sdk/'google-cloud-sdk/bin/gcloud';emit('SDK_INSTALL_REUSED',version=SDK_VERSION)
        else:
            pending=Path(tempfile.mkdtemp(prefix='extract-',dir=cache));pending.rmdir();binary=unpack_sdk(Path(got),pending,digest);atomic(pending/'hc-archive.json',{'archiveSha256':digest,'version':SDK_VERSION});os.rename(pending,sdk);binary=sdk/'google-cloud-sdk/bin/gcloud';emit('SDK_INSTALL_CREATED',version=SDK_VERSION,architecture=arch,sha256=digest)
        # Absolute executable under the known bind; use existing Debian credentials, no config copying.
        route=('debian-pinned-'+SDK_VERSION,prefix+[str(binary)])
        rc,o,e=runner(route[1]+['version'],60);emit('SDK_BOOTSTRAP_FUNCTIONAL_RETEST',rc=rc,version=SDK_VERSION,verified=rc==0 and ('Google Cloud SDK '+SDK_VERSION).encode() in o)
        if rc or ('Google Cloud SDK '+SDK_VERSION).encode() not in o:return [],'SDK_BOOTSTRAP_FUNCTIONAL_RETEST_FAILED'
        return [route],'BOOTSTRAP_VERIFIED'
    except (OSError,ValueError,tarfile.TarError) as e:emit('SDK_EXTRACTION_OR_INSTALL_FAILED',reason=type(e).__name__);return [],'SDK_EXTRACTION_OR_INSTALL_FAILED'
def recover_cloud(discoverer=discover,runner=run,bootstrap=bootstrap_sdk,ask=consent,rec=None):
    # Same orchestration is called by the real entrypoint and end-to-end fixtures.
    facts=[]
    def record(f):
        facts.append(f);attempts.append(f);emit('ROUTE_PROBE',**f)
        if rec:rec(f)
    routes=discoverer();emit('ROUTE_CANDIDATES',ids=[x[0] for x in routes]);route,before=select(routes,runner,record)
    if route:return route,before
    # Repair only when no route achieved a functioning CLI. Auth/target failure requires a different recovery.
    cli_healthy=any(x.get('version',{}).get('classification')=='OK' for x in facts)
    if not cli_healthy:
        emit('BOOTSTRAP_START',reason='NO_FUNCTIONAL_INSTALLED_CLI');new,why=bootstrap(routes,runner,ask);emit('BOOTSTRAP_RESULT',outcome=why);attempts.append({'repair':why})
        if new:
            routes+=new;route,before=select(new,runner,record)
            if route:return route,before
        else:block(why,'No compatible, verified SDK repair completed; prior Git and runtime retained. See classified repair outcome above.')
    auth_failed=[x for x in facts if x.get('auth',{}).get('classification') in ('AUTHENTICATION_UNAVAILABLE','TOKEN_PROBE_FAILED','TOKEN_OUTPUT_INVALID')]
    if auth_failed:
        label=auth_failed[-1]['route'];candidate=next(r for r in routes if r[0]==label)
        if ask('SDK works; reauthorize existing Google CLI context '+label+' without changing IAM?','LOGIN'):
            rc,_,_=run(candidate[1]+['auth','login','--no-launch-browser'],300,interactive=True) if runner is run else runner(candidate[1]+['auth','login','--no-launch-browser'],300);emit('OWNER_AUTH_RECOVERY',route=label,rc=rc)
            route,before=select([candidate],runner,record)
            if route:return route,before
        else:block('OWNER_GOOGLE_AUTHORIZATION_REQUIRED','Google sign-in gesture declined or no terminal; SDK and Git preserved. Rerun same packet and approve LOGIN.')
    reasons=','.join(x['route']+':'+next((v['classification'] for v in x.values() if isinstance(v,dict) and v.get('classification')!='OK'),'UNKNOWN') for x in facts)
    block('CLOUD_RECOVERY_EXHAUSTED','Observed outcomes: '+reasons+'. SDK bootstrap/auth branches evaluated; no IAM changes, no product replay.')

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

def protected_product_unchanged(tree,head,baseline=VERIFIED_PRODUCT):
    return git(['merge-base','--is-ancestor',baseline,head],tree,optional=True)[0]==0 and git(['diff','--quiet',baseline,head,'--','functions','contracts','tools/assert_home_center_mcp_main_release.sh','tools/campaigns/creator_approve.py'],tree,optional=True)[0]==0

def refresh_main(tree):
    global PRODUCT
    for n in range(2):
        if git(['status','--porcelain=v1','--untracked-files=all'],tree)[1]:block('ISOLATED_CHECKOUT_DIRTY','No changes to dirty checkout.')
        git(['fetch','--no-tags','origin','refs/heads/main:refs/remotes/origin/main'],tree,180)
        head=git(['rev-parse','refs/remotes/origin/main'],tree)[1].decode().strip()
        if not protected_product_unchanged(tree,head):block('MAIN_PRODUCT_CHANGED_REVIEW_REQUIRED','Deployable product or protected release source changed; no unreviewed release.')
        git(['merge','--ff-only','refs/remotes/origin/main'],tree)
        actual=git(['rev-parse','HEAD'],tree)[1].decode().strip(); remote=git(['ls-remote','origin','refs/heads/main'],tree)[1].decode().split()
        if remote and actual==remote[0] and actual==head:
            PRODUCT=actual;emit('VERIFIED_PRODUCT_TREE_REUSED',source=PRODUCT,original=VERIFIED_PRODUCT);return
    block('MAIN_MOVED_DURING_FETCH','Two bounded reconciliations exhausted; no deployment of stale source.')

def checkout():
    global stage,PRODUCT
    stage='source_reconcile'; tree=RUN/'source'; rc,_=git(['-c','core.autocrlf=false','-c','core.filemode=false','clone','--no-tags','--branch','main',REMOTE,str(tree)],RUN,600)
    if git(['status','--porcelain=v1','--untracked-files=all'],tree)[1]:
        emit('DIRTY_CLONE_PRESERVED');tree=RUN/'source-recovery';git(['-c','core.autocrlf=false','-c','core.filemode=false','clone','--no-tags','--no-checkout',REMOTE,str(tree)],RUN,600);git(['checkout','main'],tree)
        if git(['status','--porcelain=v1','--untracked-files=all'],tree)[1]:block('ISOLATED_RECOVERY_CHECKOUT_DIRTY','Both original and recovery clones preserved; no destructive cleanup.')
    refresh_main(tree)
    git(['fetch','--no-tags','origin','refs/heads/campaign/hc-creator-intel-001-v2.0.1-lineage'],tree)
    if git(['rev-parse','FETCH_HEAD'],tree)[1].decode().strip()!=LINEAGE:block('PREDECESSOR_LINEAGE_CHANGED','Inspect remote lineage before deployment.')
    old=git(['show',LINEAGE+':'+DIR+'/'+C+'-v2.0.1.sh'],tree)[1]
    if sha(old)!=OLD_HASH:block('PREDECESSOR_HASH_MISMATCH','No execution of unverified predecessor bytes.')
    completed.append('exact_remote_product_and_predecessor_verified');emit('CHECKPOINT',product=PRODUCT,lineage=LINEAGE)
    # Native verifier comes from exact remote packet; no new product code or verifier substitution.
    (RUN/'native_verify.py').write_bytes(extract_verifier(old))
    # Publish only new script on descendant lineage, never main. Reconcile lost ACK.
    git(['fetch','--no-tags','origin','refs/heads/campaign/hc-creator-intel-001-v2.0.2-lineage'],tree)
    if git(['rev-parse','FETCH_HEAD'],tree)[1].decode().strip()!=PREV_LINEAGE or sha(git(['show',PREV_LINEAGE+':'+DIR+'/'+C+'-v2.0.2.sh'],tree)[1])!=PREV_HASH:block('PREVIOUS_RECOVERY_LINEAGE_MISMATCH','Preserve prior packet; no unverified lineage.')
    stage='lineage'; lt=RUN/'lineage';git(['worktree','add','--detach',str(lt),PREV_LINEAGE],tree)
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
    if live not in (BASE,PRODUCT,VERIFIED_PRODUCT):block('LIVE_SOURCE_CHANGED','Current release is not the preserved expected baseline or product; no overwrite.')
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
    rc,_,_=run([sys.executable,'-E',str(RUN/'native_verify.py'),'--selftest'],30,env=env)
    if rc:block('NATIVE_VERIFIER_SELFTEST_FAILED','Live deployment preserved; native verifier fixture failed.')
    rc,_,_=run([sys.executable,'-E',str(RUN/'native_verify.py'),str(RUN)],1800,env=env,interactive=True)
    try:s=json.loads((RUN/'native-verification.json').read_text());result=s['status']
    except Exception:block('NATIVE_VERIFIER_RECEIPT_MISSING','Live release preserved; native verification interrupted or missing.')
    if rc or not s.get('observedProfiles'):block('NATIVE_ACCEPTANCE_NOT_VERIFIED','Live deployment preserved; native data/owner OAuth or approval remains unverified.')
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

    # Whole orchestration uses the production recover_cloud; no initial healthy SDK.
    # Assert bootstrap runs once and returned executable is actually used for version/auth/describe.
    repair_calls=[]; flow_calls=[]
    def flow(argv,secs):
        flow_calls.append(argv)
        if argv[0]=='missing':return 127,b'',b'not found'
        return fake({})(argv,secs)
    def fix(routes,runner,ask):
        repair_calls.append(routes);return [alt],'BOOTSTRAP_VERIFIED'
    got,desc=recover_cloud(lambda:[('missing',['missing'])],flow,fix,lambda *_:False)
    assert got==alt and desc==fixture and len(repair_calls)==1 and any(x[0]=='alternate' and 'describe' in x for x in flow_calls)
    emit('FIXTURE_PASS',id='whole-flow-absent-sdk-bootstrap-then-functional-target')
    try:recover_cloud(lambda:[],flow,lambda *x:([],'SDK_DOWNLOAD_OR_HASH_VERIFICATION_EXHAUSTED'),lambda *_:False);raise AssertionError('exhausted repair accepted')
    except Block as e:assert str(e)=='SDK_DOWNLOAD_OR_HASH_VERIFICATION_EXHAUSTED'
    emit('FIXTURE_PASS',id='whole-flow-failed-bootstrap-specific-block')
    # No dependency repair when a CLI is functional but target authorization is denied.
    try:recover_cloud(lambda:[alt],fake({('alternate','describe'):(1,b'',b'403 forbidden')}),lambda *x:(_ for _ in ()).throw(AssertionError('unnecessary repair')),lambda *_:False);raise AssertionError('denied target accepted')
    except Block as e:assert str(e)=='CLOUD_RECOVERY_EXHAUSTED'
    emit('FIXTURE_PASS',id='whole-flow-authz-denial-no-bootstrap')
    def nested(argv,secs):return 0,b'HC_CAPSULE_OK\naarch64\n',b''
    z=capsule_probe(['fixture-proot'],nested);assert z=={'rc':0,'entered':True,'architecture':'aarch64','inner_cli_present':False}
    z=capsule_probe(['fixture-proot'],lambda *x:(127,b'',b'wrapper error'));assert not z['entered'] and z['inner_cli_present'] is None
    emit('FIXTURE_PASS',id='nested-capsule-vs-inner-binary-classification')
    with tempfile.TemporaryDirectory(dir=RUN) as d:
        h=Path(d);bad=h/'bad.tgz';bad.write_bytes(b'wrong');out=h/'extract'
        try:unpack_sdk(bad,out,'a'*64);raise AssertionError('bad hash accepted')
        except ValueError as e:assert str(e)=='SDK_ARCHIVE_HASH_MISMATCH' and not out.exists()
        archive=h/'ok.tgz';data=b'#!/bin/sh\nexit 0\n'
        with tarfile.open(archive,'w:gz') as tf:
            x=tarfile.TarInfo('google-cloud-sdk/bin/gcloud');x.size=len(data);x.mode=0o755;tf.addfile(x,io.BytesIO(data))
        assert unpack_sdk(archive,out,file_sha(archive)).read_bytes()==data
        traversal=h/'traversal.tgz'
        with tarfile.open(traversal,'w:gz') as tf:
            x=tarfile.TarInfo('google-cloud-sdk/../../escape');x.size=1;tf.addfile(x,io.BytesIO(b'x'))
        try:unpack_sdk(traversal,h/'unsafe',file_sha(traversal));raise AssertionError('traversal accepted')
        except (tarfile.TarError,ValueError):assert not (h/'escape').exists()
        emit('FIXTURE_PASS',id='archive-hash-and-safe-extraction')
        payload=archive.read_bytes();dfile=h/'download.tgz';calls=[]
        def fake_download(url,timeout):calls.append(url);return io.BytesIO(b'bad' if len(calls)==1 else payload)
        assert fetch_sdk(['first','second'],dfile,sha(payload),fake_download)==dfile and file_sha(dfile)==sha(payload)
        assert fetch_sdk(['first'],dfile,sha(payload),lambda *a,**k:(_ for _ in ()).throw(AssertionError('cache not reused'))) is True
        emit('FIXTURE_PASS',id='download-hash-fallback-and-cache-reuse')
    # Actual bootstrap implementation, with a synthetic SDK archive and synthetic capsule launcher.
    # Real archive checks/extraction/argv and subprocess are exercised. No live package or credential mutation.
    with tempfile.TemporaryDirectory(dir=RUN) as d:
        h=Path(d);a=h/'sdk.tgz';marker=h/'fixture-deploy';prog=('#!'+sys.executable+'\nimport sys,pathlib\na=sys.argv[1:];marker=pathlib.Path('+repr(str(marker))+')\nif a==["version"]:print("Google Cloud SDK 595.0.0")\nelif a==["auth","print-access-token"]:print("fixture-token-never-stored-123456789")\nelif a[:2]==["functions","describe"]:print('+repr(json.dumps(after))+' if marker.exists() else '+repr(json.dumps(fixture))+')\nelif a[:2]==["functions","deploy"]:marker.write_text("deployed")\nelse:sys.exit(9)\n').encode()
        with tarfile.open(a,'w:gz') as tf:
            x=tarfile.TarInfo('google-cloud-sdk/bin/gcloud');x.size=len(prog);x.mode=0o755;tf.addfile(x,io.BytesIO(prog))
        launcher=h/'proot-distro';launcher.write_text('#!'+sys.executable+'\nimport os,sys\na=sys.argv[sys.argv.index("--")+1:]\nif a[0]=="/bin/sh":print("HC_CAPSULE_OK\\naarch64")\nelif a[0]=="gcloud":sys.exit(127)\nelse:os.execv(a[0],a)\n');launcher.chmod(0o700)
        dg=file_sha(a);mockpins={'aarch64':('fixture',dg)}
        def fixture_fetch(urls,dest,digest):return fetch_sdk(urls,dest,digest,lambda *aa,**kk:io.BytesIO(a.read_bytes()))
        def real_repair(routes,runner,ask):return bootstrap_sdk(routes,runner,ask,home=ROOT.parent,which=lambda n:str(launcher) if n=='proot-distro' else None,fetcher=fixture_fetch,pins=mockpins,free_bytes=2*1024**3)
        initial=('missing-inner',[str(launcher),'login','debian','--','gcloud'])
        recovered,recovered_desc=recover_cloud(lambda:[initial],run,real_repair,lambda *_:False)
        assert recovered[0]=='debian-pinned-595.0.0' and recovered_desc==fixture and Path(recovered[1][-1]).is_file()
        (ROOT/'deploy-intent-v2.0.2.json').rename(ROOT/'fixture-initial-intent.json')
        assert deployment(t,recovered,recovered_desc,run,lambda m:marker.is_file(),lambda n:None) and marker.read_text()=='deployed'
        emit('FIXTURE_PASS',id='actual-bootstrap-extraction-capsule-subprocess-full-flow')
    # After recovery, exercise the same downstream deployment driver with the selected route.
    # Existing fixture above already tests ambiguous deploy/reconciliation; use a fresh isolated intent.
    fixture_intent=ROOT/'deploy-intent-v2.0.2.json';fixture_intent.rename(ROOT/'fixture-prior-intent.json')
    calls.clear();assert deployment(t,got,desc,dr,lambda m:True,lambda n:None);assert sum('deploy' in a for a in calls)==1 and all(a[0]=='alternate' for a in calls)
    emit('FIXTURE_PASS',id='whole-flow-repair-resumes-deploy-same-invocation')
    with tempfile.TemporaryDirectory(dir=RUN) as d:
        repo=Path(d);git(['init','-q'],repo);git(['config','user.name','Fixture'],repo);git(['config','user.email','fixture@example.invalid'],repo)
        (repo/'functions').mkdir();(repo/'functions/a.js').write_text('original');git(['add','functions'],repo);git(['commit','-qm','product'],repo)
        initial=git(['rev-parse','HEAD'],repo)[1].decode().strip();(repo/'unrelated.txt').write_text('unrelated');git(['add','unrelated.txt'],repo);git(['commit','-qm','unrelated'],repo)
        assert protected_product_unchanged(repo,'HEAD',initial);(repo/'functions/a.js').write_text('changed');git(['add','functions'],repo);git(['commit','-qm','product drift'],repo);assert not protected_product_unchanged(repo,'HEAD',initial)
        emit('FIXTURE_PASS',id='git-descendant-unrelated-allowed-product-drift-denied')
    result='G1_G2_RECOVERY_FIXTURES_PASS'; globals()['action']='Fixture only; live target untouched.'; globals()['completed']=['recovery_fixture_suite_passed']

try:
    if MODE=='selftest':selftest()
    else:
        stage='G2_recovery_fixtures'; # run same exact functions in independent root before any mutation
        fixture_root=RUN/'fixture-state';fixture_root.mkdir();fixture_run=fixture_root/'run';fixture_run.mkdir()
        p=subprocess.run([sys.executable,'-E',str(RUN/'runner.py'),'selftest',str(SELF),HASH,str(fixture_root),str(fixture_run)])
        if p.returncode:block('RECOVERY_FIXTURE_FAILED','No cloud mutation; prior product intact.')
        completed.append('recovery_fixture_suite_passed');tree=checkout()
        stage='cloud_route_discovery';route,before=recover_cloud()
        emit('ROUTE_SELECTED',route=route[0]);completed.append('cloud_route_healthy_target_describe');atomic(RUN/'cloud-before.json',before)
        refresh_main(tree)
        if run(['sh',str(tree/'tools/assert_home_center_mcp_main_release.sh'),str(tree)],60,tree)[0]:block('MAIN_RELEASE_GATE_FAILED','Exact release guard failed after main reconciliation; no deploy.')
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
