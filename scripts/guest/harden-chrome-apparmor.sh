#!/usr/bin/env bash
# harden-chrome-apparmor.sh — targeted AppArmor profile for OpenClaw's headless Chromium, and restore Ubuntu's
# system-wide restriction on unprivileged user namespaces (so only Chromium gets the userns exception).
# Run after harden-runtime-user.sh:  ssh -t <guest> 'sudo /usr/bin/bash ~/harden-chrome-apparmor.sh'
# - Settings: /etc/elara/elara.conf. Prints no secrets. Any error, Ctrl-C or dropped session => auto-rollback (sysctl back to its old value,
#   profile unloaded and removed, gateway restarted once).
# - Step 6 asks the agent to browse quotes.toscrape.com/js (a public scraping sandbox) as an end-to-end proof.
# Testing: the ORIGINAL ran once on the author's guest (Ubuntu 24.04 arm64) and held across a cold boot. THIS generic
# version is syntax-checked; only its rollback is stub-tested (tests/guest-rollback-test.sh: A1-A6).
set -Eeuo pipefail
PATH=/usr/sbin:/usr/bin:/bin   # nothing from /usr/local: root must not run what the assistant may have put there
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
cd /

C=${ELARA_CONF:-/etc/elara/elara.conf}   # runs as root below, so nobody else may be able to change it
[ "$(find "$C" "${C%/*}" -prune -user root ! -perm /022 2>/dev/null | wc -l)" = 2 ] || { echo "$C and its folder must belong to root, and only root may write to them"; exit 1; }
# shellcheck disable=SC1090,SC1091
. "$C"
U=$ELARA_RUNTIME_USER; EH=/home/$U; EUID_=$(id -u "$U"); UNIT=openclaw-gateway.service; PORT=$ELARA_GATEWAY_PORT
CHROME=$(ls -d "$ELARA_PLAYWRIGHT_DIR"/chromium_headless_shell-*/chrome-headless-shell-linux-arm64/chrome-headless-shell 2>/dev/null | sort -V | tail -1) || CHROME=""
PROF=/etc/apparmor.d/openclaw-chrome-headless-shell; PNAME=openclaw-chrome-headless-shell
SYS=/etc/sysctl.d/99-chromium-userns.conf; BK=$ELARA_GUEST_BACKUPS/99-chromium-userns.conf.bak-apparmor; OLD_VAL=1
KEY=kernel.apparmor_restrict_unprivileged_userns
CHANGED=0; RB_DONE=0; CUR=preflight
SIGLOG=/var/log/harden-chrome-apparmor-rollback.log

step(){ CUR="$*"; echo; echo "== $*"; }
as_elara(){ runuser -u $U -- env HOME=$EH XDG_RUNTIME_DIR=/run/user/$EUID_ PATH=/usr/local/bin:/usr/bin:/bin "$@" 9>&-; }
tg(){ as_elara openclaw channels status 2>/dev/null | grep -i '^- Telegram' | grep -c 'running, connected' >/dev/null; }
restart_gw(){
  as_elara systemctl --user restart $UNIT
  for i in $(seq 120); do ss -ltn | grep -c ":$PORT " >/dev/null && break; sleep 2; done
  for i in $(seq 36); do tg && return 0; sleep 5; done; return 1
}
rollback(){
  trap - ERR; trap '' HUP INT TERM; set +e
  # Only the main script may roll back: a failure inside a subshell / command substitution just ends that subshell.
  [ "$BASHPID" = "$$" ] || exit 1
  [ "$RB_DONE" = 0 ] || exit 1; RB_DONE=1    # and only once
  echo "!! FAILED at: $CUR"
  if [ "$CHANGED" != 1 ]; then exit 1; fi
  [ -n "${PROBE:-}" ] && kill "$PROBE" 2>/dev/null
  echo "!! rolling back: sysctl=$OLD_VAL, profile removed"
  if [ -f "$BK" ]; then cp -p "$BK" "$SYS"; else rm -f "$SYS"; fi
  sysctl -qw $KEY="$OLD_VAL"
  apparmor_parser -R "$PROF" 2>/dev/null; rm -f "$PROF"
  # ONE restart attempt, no retries.
  as_elara systemctl --user reset-failed $UNIT 2>/dev/null
  if as_elara systemctl --user restart $UNIT; then
    for i in $(seq 36); do tg && break; sleep 5; done
    tg && echo "!! rollback done, gateway + Telegram up" || echo "!! rollback done, Telegram NOT connected after 3 min — check gateway (no further restarts)"
  else
    echo "!! rollback done, gateway restart FAILED — check it manually (no further restarts)"
  fi
  exit 1
}
# A dropped SSH session (HUP), Ctrl-C (INT) or TERM rolls back too. After a HUP the terminal is gone: log to a file.
on_signal(){
  trap '' HUP INT TERM
  if [ "$1" = HUP ]; then
    if { : >> "$SIGLOG"; } 2>/dev/null; then exec >> "$SIGLOG" 2>&1; else exec > /dev/null 2>&1; fi
    date -u +%FT%TZ
  fi
  echo "!! interrupted (SIG$1)"; rollback; exit 1
}
trap rollback ERR
trap 'on_signal HUP' HUP; trap 'on_signal INT' INT; trap 'on_signal TERM' TERM

exec 9> /run/elara-apparmor.lock   # held until this process ends, rollback included
flock -n 9 || { echo "another run or its rollback is still going - stop (nothing changed)"; exit 1; }

step "1 preflight"
[ -x "$CHROME" ] || { echo "  no headless Chromium in $ELARA_PLAYWRIGHT_DIR (run harden-runtime-user.sh first) - stop (nothing changed)"; exit 1; }
aa-enabled -q
OLD_VAL=$(sysctl -n $KEY)
as_elara systemctl --user is-active --quiet $UNIT
echo "  $KEY now: $OLD_VAL   file: $( [ -f "$SYS" ] && grep -v '^#' "$SYS" | tr -d ' ' || echo none)"
[ ! -e "$PROF" ] || { echo "  $PROF already exists — stop (review it first)"; exit 1; }

step "2 backup sysctl file"
install -d -o "$ELARA_ADMIN_USER" -g "$ELARA_ADMIN_USER" -m 700 "$ELARA_GUEST_BACKUPS"
if [ -f "$SYS" ]; then cp -p "$SYS" "$BK"; chown "$ELARA_ADMIN_USER:$ELARA_ADMIN_USER" "$BK"; echo "  $BK"; else echo "  (no $SYS yet)"; fi
CHANGED=1

step "3 AppArmor profile (Ubuntu stock browser pattern: unconfined + userns)"
cat > "$PROF" <<'EOF'
# OpenClaw's headless Chromium (Playwright build). Grants only `userns` so Chrome's own sandbox
# (user/pid/net namespaces + seccomp) works while unprivileged user namespaces stay restricted
# system-wide. Same pattern as Ubuntu 24.04's stock chrome/brave/msedge profiles.
abi <abi/4.0>,
include <tunables/global>

profile openclaw-chrome-headless-shell @PWDIR@/chromium_headless_shell-*/chrome-headless-shell-linux-arm64/chrome-headless-shell flags=(unconfined) {
  userns,

  # Site-specific additions and overrides. See local/README for details.
  include if exists <local/openclaw-chrome-headless-shell>
}
EOF
sed -i "s#@PWDIR@#$ELARA_PLAYWRIGHT_DIR#" "$PROF"
chmod 644 "$PROF"
apparmor_parser -Q "$PROF"; echo "  syntax ok"
apparmor_parser -r "$PROF"
grep -q "^$PNAME (unconfined)" /sys/kernel/security/apparmor/profiles; echo "  loaded: $PNAME (unconfined)"

step "4 restore system-wide restriction ($KEY=1) and persist it"
cat > "$SYS" <<EOF
# Unprivileged user namespaces restricted system-wide (harden-chrome-apparmor.sh).
# Chromium gets its exception from /etc/apparmor.d/$PNAME instead of this global switch.
# Previous content backed up at $BK (if there was any)
$KEY=1
EOF
sysctl -qw $KEY=1; echo "  $KEY now: $(sysctl -n $KEY)"

step "5 restart gateway so Chrome relaunches under the profile (wait Telegram, else rollback)"
restart_gw; echo "  gateway + Telegram up"

step "6 proofs"
as_elara unshare -U true >/dev/null 2>&1 && echo "  info: plain 'unshare -U true' rc=0 (namespace created but confined to unprivileged_userns: no capabilities)" || echo "  ok: plain 'unshare -U true' DENIED"
if as_elara unshare -Ur true >/dev/null 2>&1; then echo "  FAIL: 'unshare -Ur true' (map root) allowed"; false; else echo "  ok (denied): unshare -Ur true (map root in new userns)"; fi
if as_elara unshare -Urn true >/dev/null 2>&1; then echo "  FAIL: 'unshare -Urn true' allowed"; false; else echo "  ok (denied): unshare -Urn true"; fi
D=$(as_elara mktemp -d)
out=$(as_elara timeout 60 "$CHROME" --headless --user-data-dir="$D" --dump-dom 'data:text/html,<script>document.write("JS-OK-"+(1+1))</script>' 2>/dev/null || true)
as_elara rm -rf "$D"
echo "$out" | grep -c JS-OK-2 >/dev/null && echo "  ok: Chrome (no --no-sandbox) starts + runs JS as elara" || { echo "  FAIL: Chrome did not start sandboxed"; false; }

echo "  agent browse turn (quotes.toscrape.com/js):"
r=$(as_elara sh -c "cd $EH && timeout --foreground 400 openclaw agent --agent main --session-key agent:main:test-apparmor --thinking off --timeout 360 --json -m 'Use the browser tool: open https://quotes.toscrape.com/js/ and tell me the author of the first quote. Reply in one line: BROWSER OK <author>.' 2>&1" || true)
echo "$r" | grep -c "Einstein" >/dev/null && echo "  ok: agent browse returned Albert Einstein" || { echo "  FAIL: agent browse"; false; }

echo "  live processes (own probe Chrome as elara, page stays open, no --no-sandbox):"
PD=$(as_elara mktemp -d)
as_elara "$CHROME" --headless --remote-debugging-port=0 --user-data-dir="$PD" 'data:text/html,<title>sandbox-probe</title><p>probe</p>' >/dev/null 2>&1 &
PROBE=""; RENDERER=""
desc(){ local kids; kids=$(ps -o pid= --ppid "$1" 2>/dev/null || true); for k in $kids; do echo "$k"; desc "$k"; done; return 0; }   # leaf PIDs: ps exits 1 -> must not trip the ERR trap
for i in $(seq 20); do
  [ -n "$PROBE" ] || PROBE=$(pgrep -u "$U" -f -- "--user-data-dir=$PD" | while read -r p; do tr '\0' ' ' </proc/$p/cmdline 2>/dev/null | grep -cE -- '(^| )--type=' >/dev/null || { [ "$(cat /proc/$p/comm 2>/dev/null || true)" = chrome-headless ] && echo "$p"; }; done | head -1 || true)
  if [ -n "$PROBE" ]; then
    for p in $(desc "$PROBE"); do tr '\0' ' ' </proc/$p/cmdline 2>/dev/null | grep -cE -- '(^| )--type=renderer( |$)' >/dev/null && { RENDERER=$p; break; }; done; true
  fi
  [ -n "$RENDERER" ] && break; sleep 1
done
echo "  probe browser pid: ${PROBE:-NOT FOUND}  renderer pid: ${RENDERER:-NOT FOUND} (after ${i}s)"
nos=0; lbl=""
for p in $(pgrep -u "$U" -f chrome-headless-shell); do
  c=$(cat /proc/$p/comm 2>/dev/null) || continue; case "$c" in chrome-headless*) ;; *) continue;; esac
  tr '\0' ' ' </proc/$p/cmdline | grep -cE -- '(^| )--no-sandbox( |$)' >/dev/null && nos=$((nos+1))
  lbl="$lbl$(cat /proc/$p/attr/apparmor/current 2>/dev/null || cat /proc/$p/attr/current)\n"
done
echo "  chrome procs with --no-sandbox: $nos"; [ "$nos" = 0 ]
printf "$lbl" | sort | uniq -c | sed 's/^/  apparmor label: /'
printf "$lbl" | grep -c "^$PNAME" >/dev/null || { echo "  FAIL: no chrome process under $PNAME"; false; }
[ -n "$RENDERER" ] || { echo "  FAIL: no renderer under probe within 20s"; false; }
p=$RENDERER
rcheck="Seccomp=$(awk '/^Seccomp:/{print $2}' /proc/$p/status) NoNewPrivs=$(awk '/^NoNewPrivs:/{print $2}' /proc/$p/status) own-userns=$([ "$(readlink /proc/$p/ns/user)" != "$(readlink /proc/1/ns/user)" ] && echo yes || echo no) own-pidns=$([ "$(readlink /proc/$p/ns/pid)" != "$(readlink /proc/1/ns/pid)" ] && echo yes || echo no) own-netns=$([ "$(readlink /proc/$p/ns/net)" != "$(readlink /proc/1/ns/net)" ] && echo yes || echo no)"
rlabel=$(cat /proc/$p/attr/apparmor/current 2>/dev/null || cat /proc/$p/attr/current)
echo "  renderer: $rcheck label=$rlabel"
kill "$PROBE" 2>/dev/null || true; sleep 2; as_elara rm -rf "$PD"; PROBE=""
echo "$rcheck" | grep -c "Seccomp=2 NoNewPrivs=1 own-userns=yes own-pidns=yes own-netns=yes" >/dev/null || { echo "  FAIL: renderer sandbox"; false; }
case "$rlabel" in "$PNAME"*) ;; *) echo "  FAIL: renderer label is not $PNAME"; false;; esac

step "7 finalize"
trap - ERR HUP INT TERM
echo; echo "DONE. Profile $PROF loaded, $KEY=1 persisted in $SYS. Backup: $BK"
