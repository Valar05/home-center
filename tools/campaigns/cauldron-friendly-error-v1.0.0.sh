#!/data/data/com.termux/files/usr/bin/bash
# CAULDRON-UX-001 v1.0.0: only the existing command's failure presentation.
set -Eeuo pipefail
umask 077
SELF=$(realpath "$0")
python3 - "$SELF" "${1:-run}" <<'PY'
import hashlib, os, pathlib, shutil, stat, subprocess, sys, tempfile, json, time, pty, errno
SELF=pathlib.Path(sys.argv[1]); MODE=sys.argv[2]
OLD_SHA='c8593a916f251677ccfb1514a05b340abf7bfc8b235cdb54f55e81af3677d972'
OLD=b'''resolve() {
  local output rc
  output="$(python3 "$RESOLVER" 2>"${TMPDIR:-/tmp}/cauldron-resolve-$$.err")"; rc=$?
  if ((rc!=0)); then
    echo "CAULDRON_ERROR=resolution_failed; ssh authentication, Tailscale connectivity, or Windows sshd unavailable" >&2
    cat "${TMPDIR:-/tmp}/cauldron-resolve-$$.err" >&2
    rm -f "${TMPDIR:-/tmp}/cauldron-resolve-$$.err"
    return "$rc"
  fi
  rm -f "${TMPDIR:-/tmp}/cauldron-resolve-$$.err"
  printf '%s' "$output"
}
'''
NEW=b'''resolve() {
  local output rc err logdir saved message
  err="$(mktemp "${TMPDIR:-/tmp}/cauldron-resolve.XXXXXXXX")" || { echo 'CAULDRON_ERROR=diagnostic_temp_failed' >&2; return 3; }
  output="$(python3 "$RESOLVER" 2>"$err")"; rc=$?
  if ((rc!=0)); then
    # Do not claim Tailscale is off. A timeout can also be sleep, firewall or sshd.
    if grep -Eqi 'host key verification failed|remote host identification has changed' "$err"; then
      message='Cauldron: SSH host identity failed. Do not bypass the host-key check.'
    elif grep -Eqi 'permission denied|authentication failed|too many authentication failures' "$err"; then
      message='Cauldron: SSH authentication failed. Check your existing SSH credentials.'
    elif grep -Eqi 'connection timed out|could not resolve hostname|no address associated|network is unreachable|no route to host|connection refused|cauldron_not_found' "$err"; then
      message='Start Tailscale, you dumbass. Check both devices and wake Cauldron, then retry.'
    else
      message='Cauldron could not connect. Check Tailscale and Cauldron first.'
    fi
    logdir="$HOME/.local/state/cauldron-ssh"
    saved="$err"
    if mkdir -p -- "$logdir" && mv -f -- "$err" "$logdir/last-resolver-error.log"; then saved="$logdir/last-resolver-error.log"; fi
    printf '%s\\n' "$message" >&2
    printf 'CAULDRON_ERROR=resolution_failed; rc=%s; details=%s\\n' "$rc" "$saved" >&2
    # Capturing callers keep their machine-readable resolver evidence; interactive users get the short message.
    if [[ ! -t 2 || ${CAULDRON_VERBOSE:-0} == 1 ]]; then cat -- "$saved" >&2; fi
    return "$rc"
  fi
  rm -f -- "$err"
  printf '%s' "$output"
}
'''
def sha(b):return hashlib.sha256(b).hexdigest()
def patch(b):
    if b.count(NEW)==1 and b.count(OLD)==0:return b
    if b.count(OLD)!=1:raise RuntimeError('UNKNOWN_WRAPPER_SOURCE_NO_EDIT')
    return b.replace(OLD,NEW,1)
def run(argv,**kw):return subprocess.run(argv,check=True,**kw)
def check_wrapper(b):
    with tempfile.TemporaryDirectory() as d:
        h=pathlib.Path(d); w=h/'cauldron'; w.write_bytes(b); run(['bash','-n',str(w)])
        r=h/'.local/share/cauldron-ssh/resolve_cauldron_ssh.py';r.parent.mkdir(parents=True)
        env=dict(os.environ,HOME=d,TMPDIR=d,CAULDRON_VERBOSE='0')
        for msg,hint in [('ssh: connect to host example port 22: Connection timed out','Start Tailscale, you dumbass.'),('Permission denied (publickey).','SSH authentication failed'),('Host key verification failed.','SSH host identity failed'),('unexpected resolver error','Cauldron could not connect')]:
            data=json.dumps({'ok':False,'attempts':[{'stderr':msg}]})
            r.write_text('import sys\nprint('+repr(data)+',file=sys.stderr)\nsys.exit(3)\n')
            p=subprocess.run(['bash',str(w),'--doctor'],env=env,capture_output=True,text=True,timeout=10)
            assert p.returncode==3 and hint in p.stderr and data in p.stderr and not p.stdout
            assert (h/'.local/state/cauldron-ssh/last-resolver-error.log').read_text().strip()==data
            if 'timed out' not in msg: assert 'Start Tailscale, you dumbass.' not in p.stderr
        # Check the real wrapper's terminal branch without a network call.
        r.write_text('import sys\nprint("Connection timed out",file=sys.stderr)\nsys.exit(3)\n')
        master,slave=pty.openpty()
        p=subprocess.Popen(['bash',str(w),'hostname'],env=env,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=slave,start_new_session=True)
        os.close(slave);out=b''
        try:
            p.wait(timeout=10)
            while True:
                try:q=os.read(master,4096)
                except OSError as e:
                    if e.errno==errno.EIO:break
                    raise
                if not q:break
                out+=q
        finally:os.close(master)
        assert p.returncode==3 and b'Start Tailscale, you dumbass.' in out and b'Connection timed out' not in out
        r.write_text('print("example@host")\n')
        p=run(['bash',str(w),'--doctor'],env=env,capture_output=True,text=True,timeout=10)
        assert 'CAULDRON_PROBE=PASS endpoint=example@host' in p.stdout and not p.stderr
        # Normal command dispatch preserves argument boundaries and exit status.
        bindir=h/'bin';bindir.mkdir();fake=bindir/'ssh';fake.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$@"\nexit 7\n');fake.chmod(0o700)
        p=subprocess.run(['bash',str(w),'a command with spaces'],env=dict(env,PATH=str(bindir)+os.pathsep+env['PATH']),capture_output=True,text=True,timeout=10)
        assert p.returncode==7 and p.stdout.splitlines()[-1]=='a command with spaces'
    print('FIXTURE_PASS timeout, auth, host-key, unknown, short terminal, private diagnostics, doctor success, command argv/exit',flush=True)
if MODE=='selftest':
    b=pathlib.Path(os.environ['CAULDRON_TEST_ORIGINAL']).read_bytes();assert sha(b)==OLD_SHA;check_wrapper(patch(b));assert patch(patch(b))==patch(b);sys.exit(0)
if MODE!='run':raise SystemExit('Usage: run')
prefix=os.environ.get('PREFIX',''); home=pathlib.Path.home()
if 'com.termux' not in prefix:raise SystemExit('BLOCKED: Run in Termux')
path=pathlib.Path(prefix)/'bin/cauldron'
if not path.is_file() or path.is_symlink():raise SystemExit('BLOCKED: Expected regular installed cauldron wrapper not found')
b=path.read_bytes()
if sha(b)!=OLD_SHA and b.count(NEW)!=1:raise SystemExit('BLOCKED: Wrapper changed; no blind edit')
new=patch(b);check_wrapper(new)
print('CAULDRON-UX-001 v1.0.0 SCRIPT_SHA256='+sha(SELF.read_bytes()),flush=True)
state=home/'.local/state/cauldron-ssh';state.mkdir(parents=True,exist_ok=True,mode=0o700)
backup=state/('cauldron-original-'+sha(b)+'.sh')
if new!=b:
    try:
        with backup.open('xb') as f:f.write(b);f.flush();os.fsync(f.fileno())
    except FileExistsError:
        if backup.read_bytes()!=b:raise RuntimeError('BACKUP_COLLISION')
    fd,tmp=tempfile.mkstemp(prefix='.cauldron-ux-',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f:f.write(new);f.flush();os.fsync(f.fileno())
        os.chmod(tmp,stat.S_IMODE(path.stat().st_mode));run(['bash','-n',tmp])
        if path.read_bytes()!=b:raise RuntimeError('WRAPPER_CHANGED_DURING_INSTALL')
        os.replace(tmp,path)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
assert path.read_bytes()==new
print('INSTALLED_WRAPPER_VERIFIED='+sha(new),flush=True)
print('Next connection timeout: Start Tailscale, you dumbass.',flush=True)
# Publish exact packet and matching canonical installer update in a new isolated checkout.
# Never touch existing checkout, auth configuration, resolver or cloud service.
repo='https://github.com/Valar05/home-center.git'; rel='tools/install_cauldron_command.sh'; hist='tools/campaigns/cauldron-friendly-error-v1.0.0.sh'
receipt={'version':'1.0.0','script_sha256':sha(SELF.read_bytes()),'installed_sha256':sha(new),'state':'INSTALLED_VERIFIED_REMOTE_PENDING'}
def save():
    q=state/'friendly-error-receipt.json'; t=q.with_suffix('.tmp');t.write_text(json.dumps(receipt,indent=2)+'\n');os.replace(t,q)
save()
try:
    if not shutil.which('git') or not shutil.which('gh'):raise RuntimeError('Git or gh unavailable')
    env=dict(os.environ,GIT_TERMINAL_PROMPT='0',GIT_CONFIG_COUNT='3',GIT_CONFIG_KEY_0='credential.helper',GIT_CONFIG_VALUE_0='',GIT_CONFIG_KEY_1='credential.https://github.com.helper',GIT_CONFIG_VALUE_1='!gh auth git-credential',GIT_CONFIG_KEY_2='core.hooksPath',GIT_CONFIG_VALUE_2='/dev/null')
    login=run(['gh','api','user','--jq','.login'],env=env,capture_output=True,text=True,timeout=30).stdout.strip()
    if login.lower()!='valar05':raise RuntimeError('Authenticated owner mismatch')
    with tempfile.TemporaryDirectory(prefix='cauldron-ux-',dir=state) as d:
        def git(*a,**kw):return run(['git','-C',d,*a],env=env,timeout=180,**kw)
        git('init','-q');git('remote','add','origin',repo);git('fetch','--depth=1','--filter=blob:none','origin','refs/heads/main')
        base=git('rev-parse','FETCH_HEAD',capture_output=True,text=True).stdout.strip();git('read-tree',base)
        original=git('show',base+':'+rel,capture_output=True).stdout
        marker=b"<<'WRAPPER'\n";assert original.count(marker)==1
        pre,tail=original.split(marker,1);w,post=tail.split(b'\nWRAPPER\n',1);w+=b'\n'
        if patch(w)!=new:raise RuntimeError('Canonical wrapper differs; no overwrite')
        updated=pre+marker+new+b'WRAPPER\n'+post
        files={rel:updated,hist:SELF.read_bytes()}
        for name,data in files.items():
            q=pathlib.Path(d)/name;q.parent.mkdir(parents=True,exist_ok=True);q.write_bytes(data)
        run(['bash','-n',str(pathlib.Path(d)/rel)])
        prev=subprocess.run(['git','-C',d,'show',base+':'+hist],env=env,capture_output=True,timeout=30)
        if prev.returncode==0 and prev.stdout!=files[hist]:raise RuntimeError('Immutable script path collision')
        for name,data in files.items():
            mode='100755' if name==hist else git('ls-tree',base,'--',name,capture_output=True,text=True).stdout.split()[0]
            blob=git('hash-object','-w','--',name,capture_output=True,text=True).stdout.strip();git('update-index','--add','--cacheinfo',mode+','+blob+','+name)
        tree=git('write-tree',capture_output=True,text=True).stdout.strip()
        if tree==git('rev-parse',base+'^{tree}',capture_output=True,text=True).stdout.strip():commit=base
        else:
            commit=git('-c','user.name=Valar05','-c','user.email=Valar05@users.noreply.github.com','commit-tree',tree,'-p',base,'-m','Cauldron: actionable connectivity failure message',capture_output=True,text=True).stdout.strip()
            git('push','origin',commit+':refs/heads/main')
        git('fetch','--depth=1','--filter=blob:none','origin','refs/heads/main');remote=git('rev-parse','FETCH_HEAD',capture_output=True,text=True).stdout.strip()
        if any(git('show',remote+':'+name,capture_output=True).stdout!=data for name,data in files.items()):raise RuntimeError('Remote verification mismatch')
        receipt.update(state='INSTALLED_AND_REMOTE_VERIFIED',remote_commit=remote);save();print('REMOTE_VERIFIED='+remote,flush=True)
except Exception as e:
    receipt.update(remote_error=type(e).__name__);save();print('LOCAL_FIX_VERIFIED; Git publication pending. Receipt: '+str(state/'friendly-error-receipt.json'),flush=True);sys.exit(1)
PY
