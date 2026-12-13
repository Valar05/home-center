#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
C=HC-CREATOR-INTEL-001; V=2.0.5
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
C='HC-CREATOR-INTEL-001'; V='2.0.5'; PRODUCT='cd3379294f704fde8f6a5a8c311f74f91ebade75'; BASE='49126dc54672b64b860a440f5cbed24f2a86ee7e'; LINEAGE='eeae56052c6bef7c2525a8eacc4c2423e62008c2'; OLD_HASH='fbd31f957a8d1ac8e03dd9e0ffd2e66aaf13c435c8c147e793c429df012336e8'
REMOTE='https://github.com/Valar05/home-center.git'; PROJECT='home-center-dclar'; REGION='us-central1'; READY='https://us-central1-home-center-dclar.cloudfunctions.net/homeCenterMcp/ready'; DIR='tools/campaigns/'+C
REF='refs/heads/campaign/hc-creator-intel-001-v2.0.5-lineage'
PREV_LINEAGE='e1042a0a92f0d89e2fac77b020b6a0d3c38f71a7'; PREV_HASH='51668e7b476c77d104a37d35a457db312934c04467f187adf15f9c989af2c7a9'; VERIFIED_PRODUCT=PRODUCT; LIVE_VERIFIED='f580504d5048002a5a6b9cf9aafd71a194e322c1'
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
        if not rc and phase=='version' and (b'Google Cloud SDK' not in out or (label.startswith('debian-pinned-') and ('Google Cloud SDK '+SDK_VERSION).encode() not in out)):code='SDK_VERSION_PROTOCOL_INVALID'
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
        for arch,(suffix,digest) in SDK_PINS.items():
            sdk=ROOT/'sdk-cache'/('installed-'+SDK_VERSION+'-'+suffix+'-'+digest[:16]); marker=sdk/'hc-archive.json'; binary=sdk/'google-cloud-sdk/bin/gcloud'
            try:
                m=json.loads(marker.read_text())
                if m.get('archiveSha256')==digest and m.get('version')==SDK_VERSION and binary.is_file() and not binary.is_symlink() and sdk.resolve().is_relative_to(home.resolve()):
                    add('debian-pinned-'+SDK_VERSION,[proot,'login','debian','--bind',str(home)+':'+str(home),'--',str(binary)])
            except (OSError,ValueError,TypeError):pass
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
PATCHED_VERIFIER_B64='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'
PATCHED_VERIFIER_SHA256='6f2699b8b26544320fb71bcfc68f69fb8f9be8302c050212a81c48ab73496f68'
ORIGINAL_VERIFIER_SHA256='511f6b6eb14f8d363b640f07304e6507623d2da2a81c762edc140e06c3a5ae10'
def patched_verifier(original_hash):
    if original_hash!=ORIGINAL_VERIFIER_SHA256:raise ValueError('ORIGINAL_NATIVE_VERIFIER_IDENTITY_MISMATCH')
    import zlib
    out=zlib.decompress(base64.b64decode(PATCHED_VERIFIER_B64,validate=True))
    if sha(out)!=PATCHED_VERIFIER_SHA256:raise ValueError('PATCHED_VERIFIER_HASH_MISMATCH')
    return out
def extract_verifier(old):
    if sha(old)!=OLD_HASH:raise ValueError('PREDECESSOR_HASH_MISMATCH')
    raw=old.split(b'\n# === HC_PAYLOAD_START ===\n',1)[1].split(b'\n# === HC_PAYLOAD_END ===',1)[0]
    z=zipfile.ZipFile(io.BytesIO(base64.b64decode(b''.join(l[2:] for l in raw.splitlines()),validate=True)))
    m=json.loads(z.read('manifest.json')); verifier=z.read('native_verify.py')
    if sha(verifier)!=m['native_verify.py']:raise ValueError('NATIVE_VERIFIER_HASH_MISMATCH')
    return patched_verifier(sha(verifier))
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
    # Narrow verifier-only repair, bound to exact remote predecessor and exact new payload; no product edits.
    (RUN/'native_verify.py').write_bytes(extract_verifier(old))
    # Publish only new script on descendant lineage, never main. Reconcile lost ACK.
    git(['fetch','--no-tags','origin','refs/heads/campaign/hc-creator-intel-001-v2.0.4-lineage'],tree)
    if git(['rev-parse','FETCH_HEAD'],tree)[1].decode().strip()!=PREV_LINEAGE or sha(git(['show',PREV_LINEAGE+':'+DIR+'/'+C+'-v2.0.4.sh'],tree)[1])!=PREV_HASH:block('PREVIOUS_RECOVERY_LINEAGE_MISMATCH','Preserve prior packet; no unverified lineage.')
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

def verify_live_only(tree,route,before,runner=run,readycheck=ready):
    global stage,PRODUCT
    stage='live_release_recheck';live=before.get('serviceConfig',{}).get('environmentVariables',{}).get('HOME_CENTER_SOURCE_COMMIT')
    if live!=LIVE_VERIFIED or not protected_product_unchanged(tree,live) or git(['merge-base','--is-ancestor',live,'HEAD'],tree,optional=True)[0]:block('LIVE_PRODUCT_IDENTITY_CHANGED','This is acceptance-only; no deployment attempted. Reconcile live source and protected main history.')
    PRODUCT=live
    manifest=json.loads((tree/'contracts/home-center-public-tool-manifest.v1.json').read_text())['manifestSha256']
    intent=ROOT/'deploy-intent-v2.0.2.json'
    try:
        prior=json.loads(intent.read_text());baseline=prior['baseline']
        if prior.get('product')!=live or prior.get('status')!='verified_live':raise ValueError('prior intent not verified')
    except (OSError,ValueError,KeyError,TypeError):
        baseline=None;emit('PRIOR_RUNTIME_COMPARISON_RECEIPT_UNAVAILABLE',note='Prior runtime config comparison not re-established; live identity and current runtime independently checked. No deployment.')
    if not same_config(before,before,manifest) or not readycheck(manifest):block('LIVE_RUNTIME_READBACK_UNVERIFIED','Live source or manifest readiness mismatch; no deployment attempted.')
    if baseline is not None and same_config(baseline,before,manifest):completed.append('exact_live_release_and_config_verified')
    else:
        completed.append('exact_live_release_verified');emit('PRIOR_CONFIG_COMPARISON_NOT_VERIFIED',note='No configuration mutation; continuing authorized native reads and explicit HMAC approval only.')
    emit('LIVE_RELEASE_REUSED_NO_DEPLOY',commit=live)
    return True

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
    if rc or not s.get('observedProfiles'):
        emit('NATIVE_FAILURE_CLASSIFIED',phase=s.get('phase','unknown'),error=s.get('error','UNKNOWN'),observed=s.get('observedProfiles'))
        block('NATIVE_ACCEPTANCE_NOT_VERIFIED','Live deployment preserved; native phase '+str(s.get('phase','unknown'))+'; '+str(s.get('error','UNKNOWN'))+'. No redeploy or blind auth replay.')
    completed.append('native_targeted_rows_observed');action='Fresh native report verification remains required for missing coverage; no polling or duplicate job creation.'
    if s.get('actualReachDataVerified'):completed.append('native_reach_data_observed')
    if s.get('allAdvertisedBulkTypesSampled'):completed.append('advertised_bulk_types_sampled')
    emit('NATIVE_CHECKPOINT',status=result,observedProfiles=s.get('observedProfiles'),reach=s.get('actualReachDataVerified'),allBulk=s.get('allAdvertisedBulkTypesSampled'),registeredTypes=s.get('registeredTypeCount'),missingTypes=s.get('missingTypeCount'),approval=s.get('jobApproval'),enumerationUnverified=s.get('enumerationUnverifiedCount'),pendingGeneration=s.get('pendingGenerationCount'),writes=s.get('writes'))
    if s.get('missingTypeCount'):
        action='Targeted analytics verified; '+str(s['missingTypeCount'])+' report types remain unregistered. '+str(s.get('jobApproval','Inspect classified registration results; do not replay uncertain writes.'))
    elif s.get('enumerationUnverifiedCount'):action='Report enumeration unresolved for '+str(s['enumerationUnverifiedCount'])+' types after bounded read recovery. Other successful reads preserved; no re-registration or deployment.'
    elif not s.get('actualReachDataVerified'):action='Registered jobs enumerated; provider generation/availability pending for '+str(s.get('pendingGenerationCount',0))+' types. No immediate replay; query fresh after provider has generated reports.'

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

    # Exact new verifier bytes, actual missing-zone fallback, DST edges, corruption and full native main fixture.
    import types, contextlib, builtins
    module=types.ModuleType('native_verifier_fixture');exec(compile(patched_verifier(ORIGINAL_VERIFIER_SHA256),'native_verify.py','exec'),module.__dict__)
    def no_zone(*a,**k):raise module.ZoneInfoNotFoundError('fixture absent system tzdb')
    z,src=module.pacific_timezone(no_zone);assert src=='pinned_tzdata_2026.2_tzif'
    assert datetime.datetime(2026,3,8,9,59,tzinfo=datetime.timezone.utc).astimezone(z).utcoffset()==datetime.timedelta(hours=-8)
    assert datetime.datetime(2026,3,8,10,0,tzinfo=datetime.timezone.utc).astimezone(z).utcoffset()==datetime.timedelta(hours=-7)
    assert datetime.datetime(2026,11,1,8,59,tzinfo=datetime.timezone.utc).astimezone(z).utcoffset()==datetime.timedelta(hours=-7)
    assert datetime.datetime(2026,11,1,9,0,tzinfo=datetime.timezone.utc).astimezone(z).utcoffset()==datetime.timedelta(hours=-8)
    assert datetime.datetime(2026,12,13,7,59,tzinfo=datetime.timezone.utc).astimezone(z).date()==datetime.date(2026,12,12)
    emit('FIXTURE_PASS',id='missing-tzdb-pinned-pacific-dst-and-midnight')
    try:module.pacific_timezone(no_zone,b'bad');raise AssertionError('corrupt TZif accepted')
    except ValueError as e:assert str(e)=='TIMEZONE_TZIF_INTEGRITY_FAILED'
    emit('FIXTURE_PASS',id='corrupt-tzif-rejected-before-provider')
    with tempfile.TemporaryDirectory(dir=RUN) as d:
        tmp=Path(d); seen=[]; orig_pacific=module.pacific_timezone;module.pacific_timezone=lambda:orig_pacific(no_zone)
        class FakeClient:
            def identity(self):return 'fixture@example.invalid'
            def call(self,op,args=None,write=False):
                seen.append((op,args,write));assert not write
                common={'runId':'fixture','retrievedAt':'2026-12-13T15:00:00Z'}
                if op=='creator.accounts.health':return {'accountId':module.ACCOUNT}
                if op=='creator.capabilities':return {'analyticsIntelligenceVersion':'2.0.1','reportDownloadImplemented':True}
                if op=='creator.youtube.analytics.catalog':return {'accountId':module.ACCOUNT,'version':'2.0.1','result':{'profiles':{'daily':{}},'availableReportTypes':[{'id':'channel_reach_basic_a1'}]}}
                if op=='creator.youtube.intelligence':return {**common,'result':{'matched':[],'daily':{}}}
                if op=='creator.youtube.read':return {'result':{'items':[]}}
                if op=='creator.youtube.analytics.query':return {**common,'result':[{'profile':'daily','status':'observed_rows','table':{'rows':[['2026-12-10',3]],'columnHeaders':[{'name':'day'},{'name':'views'}]}}]}
                if op=='creator.youtube.bulk.catalog':return {'result':{'types':[{'id':'channel_reach_basic_a1'}],'coverage':[{'reportTypeId':'channel_reach_basic_a1','jobIds':['job'],'status':'job_exists'}],'jobs':[{'id':'job','reportTypeId':'channel_reach_basic_a1'}]}}
                if op=='creator.youtube.bulk.reports':return {'result':{'reports':[{'id':'report','startTime':'2026-12-10T08:00:00Z','endTime':'2026-12-11T08:00:00Z','createTime':'2026-12-13T00:00:00Z'}]}}
                if op=='creator.youtube.bulk.read':return {'result':{'retrievedAt':'2026-12-13T15:00:00Z','rowCount':1,'columns':['video_id','video_thumbnail_impressions'],'sha256':'a'*64,'byteCount':100}}
                if op=='creator.youtube.reach':assert args['startDate']=='2026-12-10';return {**common,'result':{'status':'observed','groups':[{'impressions':100,'weightedCtrProviderUnits':5}]}}
                raise AssertionError(op)
        module.Client=FakeClient
        with contextlib.redirect_stdout(io.StringIO()):assert module.main(tmp)==0
        state=json.loads((tmp/'native-verification.json').read_text());assert state['timezoneSource']=='pinned_tzdata_2026.2_tzif' and state['observedProfiles']==1 and state['actualReachDataVerified'] and state['registeredTypeCount']==1
        assert any(op=='creator.youtube.reach' for op,_,_ in seen)
        emit('FIXTURE_PASS',id='whole-native-flow-missing-tzdb-through-csv-and-reach')
        # The same main must classify an actual preflight failure, not blame OAuth or invoke any provider.
        seen.clear();module.pacific_timezone=lambda:orig_pacific(no_zone,b'bad')
        with contextlib.redirect_stdout(io.StringIO()):assert module.main(tmp)==1
        state=json.loads((tmp/'native-verification.json').read_text());assert state['phase']=='timezone_preflight' and state['error']=='TIMEZONE_TZIF_INTEGRITY_FAILED' and not seen
        emit('FIXTURE_PASS',id='native-preflight-error-classification-no-provider-call')

    # Exercise the original native registration approval and HMAC path with a missing type.
    with tempfile.TemporaryDirectory(dir=RUN) as d:
        tmp=Path(d); seen=[]; writes=[]; owner=hashlib.sha256(b'fixture@example.invalid').hexdigest();key='a'*64; known_job=False
        class RegistrationClient(FakeClient):
            def call(self,op,args=None,write=False):
                if op=='creator.youtube.bulk.catalog':
                    return {'result':{'types':[{'id':'channel_reach_basic_a1'}],'coverage':[{'reportTypeId':'channel_reach_basic_a1','jobIds':['job'] if writes else [],'status':'job_exists' if writes else 'job_not_found'}],'jobs':[{'id':'job','reportTypeId':'channel_reach_basic_a1'}] if writes else []}}
                if op==module.OP:
                    assert write and args['payload']=={'reportTypeIds':['channel_reach_basic_a1']}
                    body={'owner':owner,'operation':op,'requestId':args['requestId'],'payload':args['payload'],'expiresAt':args['approval']['expiresAt']}
                    import hmac
                    assert hmac.compare_digest(args['approval']['signature'],hmac.new(bytes.fromhex(key),module.canonical(body).encode(),hashlib.sha256).hexdigest())
                    writes.append(1);return {'runId':'fixture-approved','result':[{'reportTypeId':'channel_reach_basic_a1','status':'job_created'}]}
                if op=='creator.youtube.bulk.reports':return {'result':{'reports':[]}}
                return super().call(op,args,write)
        module.Client=RegistrationClient;module.pacific_timezone=lambda:orig_pacific(no_zone)
        old_in=sys.stdin;old_input=builtins.input;old_check=subprocess.check_output
        class FakeTTY:
            def isatty(self):return True
        def fake_secret(argv,**kwargs):
            assert argv[:4]==['gcloud','secrets','versions','access'];return json.dumps({'owner':owner,'accountId':module.ACCOUNT,'platform':'youtube','approvalKey':key}).encode()
        try:
            sys.stdin=FakeTTY();builtins.input=lambda prompt:'APPROVE';subprocess.check_output=fake_secret
            with contextlib.redirect_stdout(io.StringIO()) as output:assert module.main(tmp)==0
            record=(tmp/'native-verification.json').read_text();state=json.loads(record);assert len(writes)==1 and state['registeredTypeCount']==1 and not state['actualReachDataVerified'] and key not in record and key not in output.getvalue()
            with contextlib.redirect_stdout(io.StringIO()):assert module.main(tmp)==0
            assert len(writes)==1
        finally:sys.stdin=old_in;builtins.input=old_input;subprocess.check_output=old_check
        emit('FIXTURE_PASS',id='whole-native-approval-hmac-registration-and-no-duplicate-rerun')
    # Verify the actual acceptance-only gate never invokes deployment, even without a prior local journal.
    old_product,old_git,old_unchanged=PRODUCT,globals()['git'],globals()['protected_product_unchanged']
    with tempfile.TemporaryDirectory(dir=RUN) as d:
        t2=Path(d);(t2/'contracts').mkdir();(t2/'contracts/home-center-public-tool-manifest.v1.json').write_text(json.dumps({'manifestSha256':'a'*64})); desc2=json.loads(json.dumps(fixture));desc2['serviceConfig']['environmentVariables']['HOME_CENTER_SOURCE_COMMIT']=LIVE_VERIFIED
        # A fixture-only ancestry oracle is explicit; production uses real git and prior protected diff.
        globals()['git']=lambda *a,**k:(0,b'');globals()['protected_product_unchanged']=lambda *a,**k:True
        def no_deploy(*args):raise AssertionError('acceptance-only attempted mutation')
        try:
            assert verify_live_only(t2,alt,desc2,no_deploy,lambda m:m=='a'*64)
            assert PRODUCT==LIVE_VERIFIED
            desc2['serviceConfig']['environmentVariables']['HOME_CENTER_SOURCE_COMMIT']='f'*40
            try:verify_live_only(t2,alt,desc2,no_deploy,lambda m:True);raise AssertionError('wrong live identity accepted')
            except Block as e:assert str(e)=='LIVE_PRODUCT_IDENTITY_CHANGED'
        finally:globals()['PRODUCT']=old_product;globals()['git']=old_git;globals()['protected_product_unchanged']=old_unchanged
        emit('FIXTURE_PASS',id='acceptance-only-no-deployment-and-wrong-live-source-rejected')
    # Real cached installation route lookup, independently of archive presence, with exact marker.
    with tempfile.TemporaryDirectory(dir=RUN) as d:
        home=ROOT.parent; suffix,digest=SDK_PINS['aarch64'];sdk=ROOT/'sdk-cache'/('installed-'+SDK_VERSION+'-'+suffix+'-'+digest[:16]);binary=sdk/'google-cloud-sdk/bin/gcloud';binary.parent.mkdir(parents=True,exist_ok=True);binary.write_text('fixture');binary.chmod(0o700);atomic(sdk/'hc-archive.json',{'archiveSha256':digest,'version':SDK_VERSION})
        routes=discover(home=home,which=lambda n:'/fixture/proot-distro' if n=='proot-distro' else None)
        assert any(a[-1]==str(binary) for _,a in routes)
        atomic(sdk/'hc-archive.json',{'archiveSha256':'0'*64,'version':SDK_VERSION})
        assert all(a[-1]!=str(binary) for _,a in discover(home=home,which=lambda n:'/fixture/proot-distro' if n=='proot-distro' else None))
        emit('FIXTURE_PASS',id='existing-pinned-sdk-reused-without-archive-and-invalid-marker-rejected')
    # Actual new read-only follow-up path, with fake provider and injected transport failures.
    import contextlib,types
    v5=types.ModuleType('native_followup_fixture');exec(compile(patched_verifier(ORIGINAL_VERIFIER_SHA256),'native_verify.py','exec'),v5.__dict__)
    err={'jsonrpc':'2.0','id':'x','result':{'isError':True,'content':[{'type':'text','text':'CREATOR_INTEL_HTTP_429 private-token-example'}]}}
    try:v5.parse_rpc(json.dumps(err).encode(),'application/json','x');raise AssertionError('error accepted')
    except ValueError as e:assert str(e)=='CREATOR_INTEL_HTTP_429' and 'private-token' not in str(e)
    emit('FIXTURE_PASS',id='native-safe-error-code-no-credential-echo')
    class FollowClient:
        def __init__(self,kind):self.kind=kind;self.calls=[];self.count=0
        def identity(self):return 'fixture@example.invalid'
        def call(self,op,args=None,write=False):
            assert not write and op!=v5.OP;self.calls.append((op,args));common={'accountId':v5.ACCOUNT,'version':'2.0.1','runId':'fixture','retrievedAt':'2026-12-13T15:00:00Z'};types=[{'id':'channel_reach_basic_a1'}];job={'id':'job','reportTypeId':types[0]['id'],'createTime':'2026-12-13T15:00:00Z'};rep={'id':'report','startTime':'2026-12-10T08:00:00Z','endTime':'2026-12-11T08:00:00Z','createTime':'2026-12-13T15:00:00Z'}
            if op=='creator.capabilities':return {'reportDownloadImplemented':True}
            if op=='creator.youtube.analytics.catalog':return {**common,'result':{'profiles':{'daily':{}},'availableReportTypes':types}}
            if op=='creator.youtube.bulk.catalog':return {**common,'result':{'types':types,'jobs':[] if self.kind=='missing' else [job]}}
            if op=='creator.youtube.bulk.reports':
                self.count+=1
                if self.kind=='denied':raise ValueError('CREATOR_INTEL_HTTP_403')
                if self.kind=='retry' and self.count==1:raise ValueError('CREATOR_INTEL_HTTP_429')
                return {**common,'result':{'job':job,'reports':[rep] if self.kind=='csv' else []}}
            if op=='creator.youtube.bulk.read':return {**common,'result':{'rowCount':1,'columns':['video_thumbnail_impressions','video_thumbnail_impressions_ctr'],'sha256':'a'*64,'byteCount':100,'retrievedAt':common['retrievedAt']}}
            if op=='creator.youtube.reach':return {**common,'result':{'groups':[{'impressions':100,'impressionsWithCtr':100,'weightedCtrProviderUnits':5,'status':'observed'}],'groupCount':1,'nextOffset':None,'coveredDays':['2026-12-10'],'missingDays':[],'errors':[]}}
            if op=='creator.youtube.read':return {'result':{'items':[{'id':'PLfixture'}]}}
            if op=='creator.youtube.analytics.query':
                for q in args['queries'][2:]:assert q['params']['startDate'] and 'playlistSaves' not in q['params']['metrics']
                if len(args['queries'])>2:assert args['queries'][2]['params']['metrics']=='engagedViews,views,estimatedMinutesWatched,averageViewDuration'
                return {**common,'result':[{'status':'observed_rows' if i<2 else 'no_rows_returned','table':{'rows':[[1]] if i<2 else []}} for i in range(len(args['queries']))]}
            if op=='creator.youtube.intelligence':return {**common,'result':{'matched':[]}}
            raise AssertionError(op)
    for kind,case in [('pending','registered-empty-read-only'),('retry','rate-limited-read-retries-after-backoff'),('denied','denied-read-not-retried'),('missing','missing-job-no-implicit-registration'),('csv','real-report-shape-and-partial-window-guard')]:
        with tempfile.TemporaryDirectory(dir=RUN) as d:
            p=Path(d);c=FollowClient(kind);delays=[]
            with contextlib.redirect_stdout(io.StringIO()):assert v5.followup(p,lambda:c,delays.append,datetime.date(2026,12,13))==0
            state=json.loads((p/'native-verification.json').read_text());assert state['writes']==0 and not any(op==v5.OP for op,_ in c.calls)
            assert all(x['status'] in ('observed_rows','no_rows_returned','eligible_live_video_unverified') for x in state['profiles'])
            if kind=='pending':assert state['pendingGenerationCount']==1 and state['enumerationUnverifiedCount']==0 and not delays
            if kind=='retry':assert c.count==2 and delays==[60] and state['pendingGenerationCount']==1
            if kind=='denied':assert c.count==1 and not delays and state['enumerationUnverifiedCount']==1 and state['pendingGenerationCount']==0
            if kind=='missing':assert state['missingTypeCount']==1 and c.count==0
            if kind=='csv':assert state['actualReachDataVerified'] and state['allAdvertisedBulkTypesSampled'] and state['comparisons'][0]['impressions']==100 and not state['comparisons'][1]['completeComparisonCoverage'] and 'impressions' not in state['comparisons'][1]
            emit('FIXTURE_PASS',id=case)
    result='G1_G2_RECOVERY_FIXTURES_PASS'; globals()['action']='Fixture only; live target untouched.'; globals()['completed']=['recovery_fixture_suite_passed']

try:
    if MODE=='selftest':selftest()
    else:
        stage='G2_recovery_fixtures'; # run same exact functions in independent root before any mutation
        fixture_root=RUN/'fixture-state';fixture_root.mkdir();fixture_run=fixture_root/'run';fixture_run.mkdir()
        p=subprocess.run([sys.executable,'-E',str(RUN/'runner.py'),'selftest',str(SELF),HASH,str(fixture_root),str(fixture_run)])
        if p.returncode:block('RECOVERY_FIXTURE_FAILED','No cloud mutation; prior product intact.')
        observed_ids=[json.loads(l)['id'] for l in (fixture_run/'events.jsonl').read_text().splitlines() if json.loads(l).get('event')=='FIXTURE_PASS']
        expected_ids=['missing-primary-alternate-healthy', 'unhealthy-primary-alternate-healthy', 'auth-primary-alternate-healthy', 'describe-denied-alternate-healthy', 'multi-fault-exhausted', 'healthy-primary-no-redundant-alternate', 'wrong-output-protocol', 'transport-timeout-alternate', 'actual-discovery-existing-wrapper-capsule', 'actual-subprocess-alternate-binding', 'runtime-drift-rejected', 'lost-ack-readback-and-no-redeploy', 'unresolved-intent-no-blind-replay', 'whole-flow-absent-sdk-bootstrap-then-functional-target', 'whole-flow-failed-bootstrap-specific-block', 'whole-flow-authz-denial-no-bootstrap', 'nested-capsule-vs-inner-binary-classification', 'archive-hash-and-safe-extraction', 'download-hash-fallback-and-cache-reuse', 'actual-bootstrap-extraction-capsule-subprocess-full-flow', 'whole-flow-repair-resumes-deploy-same-invocation', 'git-descendant-unrelated-allowed-product-drift-denied', 'missing-tzdb-pinned-pacific-dst-and-midnight', 'corrupt-tzif-rejected-before-provider', 'whole-native-flow-missing-tzdb-through-csv-and-reach', 'native-preflight-error-classification-no-provider-call', 'whole-native-approval-hmac-registration-and-no-duplicate-rerun', 'acceptance-only-no-deployment-and-wrong-live-source-rejected', 'existing-pinned-sdk-reused-without-archive-and-invalid-marker-rejected', 'native-safe-error-code-no-credential-echo', 'registered-empty-read-only', 'rate-limited-read-retries-after-backoff', 'denied-read-not-retried', 'missing-job-no-implicit-registration', 'real-report-shape-and-partial-window-guard']
        if len(observed_ids)!=len(expected_ids) or set(observed_ids)!=set(expected_ids):block('FIXTURE_CENSUS_MISMATCH','Required exact fixture identities not executed; no live mutation.')
        emit('G2_FIXTURE_CENSUS_VERIFIED',count=len(observed_ids))
        completed.append('recovery_fixture_suite_passed');tree=checkout()
        stage='cloud_route_discovery';route,before=recover_cloud()
        emit('ROUTE_SELECTED',route=route[0]);completed.append('cloud_route_healthy_target_describe');atomic(RUN/'cloud-before.json',before)
        refresh_main(tree)
        if run(['sh',str(tree/'tools/assert_home_center_mcp_main_release.sh'),str(tree)],60,tree)[0]:block('MAIN_RELEASE_GATE_FAILED','Exact release guard failed after main reconciliation; no deploy.')
        verify_live_only(tree,route,before);native(route)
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
