#!/usr/bin/env bash
# Termux-only installer for a stable 'cauldron' command. No SSH server changes.
set -euo pipefail
if [[ -z "${PREFIX:-}" || "${PREFIX}" != *com.termux* ]]; then
  echo "ERROR: Run this in Termux, not Windows or a generic Linux host." >&2; exit 2
fi
command -v ssh >/dev/null || { echo "ERROR: OpenSSH client missing. Install the Termux openssh package." >&2; exit 2; }
command -v python3 >/dev/null || { echo "ERROR: Python missing. Install the Termux python package." >&2; exit 2; }
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
RESOLVER="$ROOT/tools/resolve_cauldron_ssh.py"
[[ -r "$RESOLVER" ]] || { echo "ERROR: Missing existing Home Center resolver: $RESOLVER" >&2; exit 2; }
INSTALL_DIR="$HOME/.local/share/cauldron-ssh"
mkdir -p "$INSTALL_DIR" "$PREFIX/bin"
cp "$RESOLVER" "$INSTALL_DIR/resolve_cauldron_ssh.py.tmp"
python3 -m py_compile "$INSTALL_DIR/resolve_cauldron_ssh.py.tmp"
mv -f "$INSTALL_DIR/resolve_cauldron_ssh.py.tmp" "$INSTALL_DIR/resolve_cauldron_ssh.py"
# Atomic installer; no alteration of ~/.ssh, guardians, Tailscale, or relay watchdogs.
cat > "$PREFIX/bin/cauldron.tmp" <<'WRAPPER'
#!/usr/bin/env bash
set -u
RESOLVER="$HOME/.local/share/cauldron-ssh/resolve_cauldron_ssh.py"
STATE="$HOME/.local/state/fortress-online/cauldron-ssh-endpoint.json"
usage() { echo 'Usage: cauldron [--doctor|--retry|--] [remote shell args...]'; }
if [[ ${1:-} == --help || ${1:-} == -h ]]; then usage; exit 0; fi
if [[ ! -r "$RESOLVER" ]]; then echo "CAULDRON_ERROR=resolver_missing" >&2; exit 3; fi
doctor=false
retry=false
if [[ ${1:-} == --doctor ]]; then doctor=true; shift; fi
if [[ ${1:-} == --retry ]]; then retry=true; shift; fi
# Resolver first requires authenticated SSH to THECAULDRON and writes verified endpoint.
resolve() {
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
    printf '%s\n' "$message" >&2
    printf 'CAULDRON_ERROR=resolution_failed; rc=%s; details=%s\n' "$rc" "$saved" >&2
    # Capturing callers keep their machine-readable resolver evidence; interactive users get the short message.
    if [[ ! -t 2 || ${CAULDRON_VERBOSE:-0} == 1 ]]; then cat -- "$saved" >&2; fi
    return "$rc"
  fi
  rm -f -- "$err"
  printf '%s' "$output"
}
endpoint="$(resolve)" || exit $?
if $doctor; then
  echo "CAULDRON_PROBE=PASS endpoint=$endpoint"
  echo "NOTE: this proves an authenticated hostname probe, not an interactive session or remote shell persistence."
  exit 0
fi
if [[ "$endpoint" =~ ^([^@]+)@([^:]+)(:([0-9]+))?$ ]]; then
  user="${BASH_REMATCH[1]}"; host="${BASH_REMATCH[2]}"; port="${BASH_REMATCH[4]:-22}"
else echo "CAULDRON_ERROR=bad_endpoint" >&2; exit 3; fi
command=(ssh -tt -p "$port" -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o TCPKeepAlive=yes -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes -- "$user@$host")
if (($#)); then command+=("$@"); fi
attempt=0
while :; do
  "${command[@]}"
  code=$?
  if ! $retry || ((code!=255)); then exit "$code"; fi
  attempt=$((attempt+1))
  if ((attempt>12)); then echo "CAULDRON_ERROR=retry_limit_reached" >&2; exit 255; fi
  delay=$((attempt*2)); ((delay>20)) && delay=20
  echo "Cauldron SSH transport interrupted (exit 255); reconnecting in ${delay}s (attempt ${attempt}/12)." >&2
  sleep "$delay"
  endpoint="$(resolve)" || continue
  if [[ "$endpoint" =~ ^([^@]+)@([^:]+)(:([0-9]+))?$ ]]; then
    user="${BASH_REMATCH[1]}"; host="${BASH_REMATCH[2]}"; port="${BASH_REMATCH[4]:-22}"
    command=(ssh -tt -p "$port" -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o TCPKeepAlive=yes -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes -- "$user@$host")
    if (($#)); then command+=("$@"); fi
  fi
done
WRAPPER
chmod 700 "$PREFIX/bin/cauldron.tmp"
mv -f "$PREFIX/bin/cauldron.tmp" "$PREFIX/bin/cauldron"
command -v cauldron || { echo "ERROR: command not on PATH" >&2; exit 4; }
echo "CAULDRON_INSTALL=OK"
echo "Run 'cauldron --doctor' for a live authenticated probe; run 'cauldron' to connect."
echo "Optional 'cauldron --retry' reconnects transport on SSH failure, but does NOT resume a terminated remote shell."
