#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
C=HC-CREATOR-INTEL-001; V=2.0.4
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
C='HC-CREATOR-INTEL-001'; V='2.0.4'; PRODUCT='cd3379294f704fde8f6a5a8c311f74f91ebade75'; BASE='49126dc54672b64b860a440f5cbed24f2a86ee7e'; LINEAGE='eeae56052c6bef7c2525a8eacc4c2423e62008c2'; OLD_HASH='fbd31f957a8d1ac8e03dd9e0ffd2e66aaf13c435c8c147e793c429df012336e8'
REMOTE='https://github.com/Valar05/home-center.git'; PROJECT='home-center-dclar'; REGION='us-central1'; READY='https://us-central1-home-center-dclar.cloudfunctions.net/homeCenterMcp/ready'; DIR='tools/campaigns/'+C
REF='refs/heads/campaign/hc-creator-intel-001-v2.0.4-lineage'
PREV_LINEAGE='374672fd6725bfa66c6fde5a7db56808edb8bcd2'; PREV_HASH='73a351c150e59aeb9c1b2f3ff4332a8db8b5c56de545674b4602ca5cc0c4f5bf'; VERIFIED_PRODUCT=PRODUCT; LIVE_VERIFIED='f580504d5048002a5a6b9cf9aafd71a194e322c1'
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
PATCHED_VERIFIER_SHA256='df387a002921c9fe2cdad84d692697208852b5fe2e47f20a00becdadb57fd5c6'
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
    git(['fetch','--no-tags','origin','refs/heads/campaign/hc-creator-intel-001-v2.0.3-lineage'],tree)
    if git(['rev-parse','FETCH_HEAD'],tree)[1].decode().strip()!=PREV_LINEAGE or sha(git(['show',PREV_LINEAGE+':'+DIR+'/'+C+'-v2.0.3.sh'],tree)[1])!=PREV_HASH:block('PREVIOUS_RECOVERY_LINEAGE_MISMATCH','Preserve prior packet; no unverified lineage.')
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
    emit('NATIVE_CHECKPOINT',status=result,observedProfiles=s.get('observedProfiles'),reach=s.get('actualReachDataVerified'),allBulk=s.get('allAdvertisedBulkTypesSampled'),registeredTypes=s.get('registeredTypeCount'),missingTypes=s.get('missingTypeCount'),approval=s.get('jobApproval'))
    if s.get('missingTypeCount'):
        action='Targeted analytics verified; '+str(s['missingTypeCount'])+' report types remain unregistered. '+str(s.get('jobApproval','Inspect classified registration results; do not replay uncertain writes.'))
    elif not s.get('actualReachDataVerified'):action='Report jobs registered; provider generation/reach readback remains pending. Rerun same packet to query fresh reports; no re-registration.'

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
    result='G1_G2_RECOVERY_FIXTURES_PASS'; globals()['action']='Fixture only; live target untouched.'; globals()['completed']=['recovery_fixture_suite_passed']

try:
    if MODE=='selftest':selftest()
    else:
        stage='G2_recovery_fixtures'; # run same exact functions in independent root before any mutation
        fixture_root=RUN/'fixture-state';fixture_root.mkdir();fixture_run=fixture_root/'run';fixture_run.mkdir()
        p=subprocess.run([sys.executable,'-E',str(RUN/'runner.py'),'selftest',str(SELF),HASH,str(fixture_root),str(fixture_run)])
        if p.returncode:block('RECOVERY_FIXTURE_FAILED','No cloud mutation; prior product intact.')
        observed_ids=[json.loads(l)['id'] for l in (fixture_run/'events.jsonl').read_text().splitlines() if json.loads(l).get('event')=='FIXTURE_PASS']
        expected_ids=['missing-primary-alternate-healthy', 'unhealthy-primary-alternate-healthy', 'auth-primary-alternate-healthy', 'describe-denied-alternate-healthy', 'multi-fault-exhausted', 'healthy-primary-no-redundant-alternate', 'wrong-output-protocol', 'transport-timeout-alternate', 'actual-discovery-existing-wrapper-capsule', 'actual-subprocess-alternate-binding', 'runtime-drift-rejected', 'lost-ack-readback-and-no-redeploy', 'unresolved-intent-no-blind-replay', 'whole-flow-absent-sdk-bootstrap-then-functional-target', 'whole-flow-failed-bootstrap-specific-block', 'whole-flow-authz-denial-no-bootstrap', 'nested-capsule-vs-inner-binary-classification', 'archive-hash-and-safe-extraction', 'download-hash-fallback-and-cache-reuse', 'actual-bootstrap-extraction-capsule-subprocess-full-flow', 'whole-flow-repair-resumes-deploy-same-invocation', 'git-descendant-unrelated-allowed-product-drift-denied', 'missing-tzdb-pinned-pacific-dst-and-midnight', 'corrupt-tzif-rejected-before-provider', 'whole-native-flow-missing-tzdb-through-csv-and-reach', 'native-preflight-error-classification-no-provider-call', 'whole-native-approval-hmac-registration-and-no-duplicate-rerun', 'acceptance-only-no-deployment-and-wrong-live-source-rejected', 'existing-pinned-sdk-reused-without-archive-and-invalid-marker-rejected']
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
