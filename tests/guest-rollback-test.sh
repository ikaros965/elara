#!/bin/bash
# guest-rollback-test.sh — run the GUEST scripts against FAKE commands in a FAKE root folder and check their rollback:
# a failed check, a dropped SSH session, Ctrl-C, and a second run after a failure.
# How: each script is copied with its absolute paths (/etc, /home, /opt, /run, /root, /usr/local, ...) pointed into a
# temp folder. Everything that needs root or a real system (runuser, useradd, systemctl, sshd, npm, openclaw, ...) is a
# stub. The scripts run on a real pseudo-terminal: "dropped session" closes it (the kernel sends SIGHUP and later
# writes fail), "Ctrl-C" types the interrupt character. Nothing outside the temp folder is touched, no network.
# NOT covered: real sudo and sshd in between, real file ownership, real systemd, a real reboot.
# Needs bash 5 and GNU tools (Ubuntu; that is also what the guest runs). On a Mac, put GNU versions first in PATH.
#   bash tests/guest-rollback-test.sh            all suites
#   bash tests/guest-rollback-test.sh lock       one suite: runtime lock update fsck apparmor zram path
set -u
[ -n "${BASHPID:-}" ] && sed --version >/dev/null 2>&1 && find --version >/dev/null 2>&1 && stat --version >/dev/null 2>&1 \
  || { echo "guest-rollback-test: needs bash 5 + GNU sed/find/coreutils (run it on Linux)"; exit 2; }
REPO=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/elara-guest.XXXXXX"); T=$(cd "$T" && pwd -P); [ -n "${KEEP_TMP:-}" ] || trap 'rm -rf "$T"' EXIT
ONLY=${1:-all}; want(){ [ "$ONLY" = all ] || [ "$ONLY" = "$1" ]; }
PASS=0; FAIL=0
check(){ local d=$1; shift; if "$@" 2>/dev/null; then PASS=$((PASS+1)); echo "  PASS $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; why; fi; }
why(){ [ ! -s "${R:-}/all" ] || { echo "    last lines of the script's output:"; tail -n 15 "$R/all" | tr -d '\r' | sed 's/^/    | /'; }; }
has(){ grep -q -- "$2" "$1" 2>/dev/null; }
hasnt(){ ! grep -q -- "$2" "$1" 2>/dev/null; }
count(){ [ "$(grep -c -- "$2" "$1" 2>/dev/null)" = "$3" ]; }
ME=$(id -un); BASH5=$BASH; export REALPATH=$PATH


# ---------- a fresh fake root ----------
fresh(){
  R=$T/$1; rm -rf "$R"; B=$R/usr/local/bin; export R B
  mkdir -p "$B" "$R"/{etc/elara,etc/sudoers.d,etc/ssh/sshd_config.d,etc/systemd,etc/sysctl.d,etc/apparmor.d,etc/default,home/admin,opt,run,root,tmp,var/log,boot/grub,proc/sys/vm,sys/kernel/security/apparmor,dev,state}
  export LOG=$R/state/calls.log MARK=$R/state/hanging; : > "$LOG"; echo "admin" > "$R/state/users"; echo "admin" > "$R/state/groups"
  cat > "$R/etc/elara/elara.conf" <<CONF
ELARA_ADMIN_USER="$ME"
ELARA_RUNTIME_USER="stubrt"
ELARA_GATEWAY_PORT="18789"
ELARA_POLICY_DIR="$R/opt/openclaw-policy"
ELARA_PLAYWRIGHT_DIR="$R/opt/ms-playwright"
ELARA_GUEST_BACKUPS="$R/home/admin/elara-backups"
ELARA_UPDATE_PLUGINS=""
CONF
  stubs
}
# Copy a guest script with its absolute paths pointed into the fake root (one pass, so nothing is rewritten twice).
port(){
  local c; mkdir -p "$R/home/admin/s"
  c=$(sed -E "s@(^|[^A-Za-z0-9_.}/])/(etc|home|opt|run|root|usr/local|var/log|boot/grub|proc|sys|tmp|dev/zram0)(/|[^A-Za-z0-9_-]|\$)@\1$R/\2\3@g" "$REPO/scripts/guest/$1")
  # No path to the real machine may be left (GitHub's runners have a real /dev/zram0, for example).
  if grep -vE '^ *#' <<< "${c//"$R/"/fake:}" | grep -oE '(^|[^A-Za-z0-9_.}/])/(dev|etc|home|proc|root|run|sys|tmp|var)/[A-Za-z0-9_./-]*' | grep -vE '/dev/(null|stdin|stdout|stderr|tty|fd/[0-9]+)$'; then
    echo "$1 still uses the real paths above; add them to port()"; exit 2; fi
  sed "s@PATH=/usr/sbin:/usr/bin:/bin@PATH=$B:$REALPATH@g; s@:/usr/bin:/bin@:$REALPATH@g" <<< "$c" > "$R/home/admin/s/$1"
}
go(){ # go <none|hangup|ctrlc|term> <script> [args]; output in $R/out, exit code in $rc
  local how=$1 s=$2; shift 2; rm -f "$MARK"; port "$s"
  ELARA_CONF="$R/etc/elara/elara.conf" PATH="$B:$REALPATH" python3 "$REPO/tests/pty-drive.py" "$how" "$R/out" "$MARK" "$BASH5" "$R/home/admin/s/$s" "$@"; rc=$?
  # A script that dies at once leaves its running command behind; judge the result only after that has finished too.
  [ "$how" = none ] || /bin/sleep 5
  cat "$R/out" "$R"/var/log/*-rollback.log > "$R/all" 2>/dev/null; return 0
}
# The stub programs are written once and linked into every fake root (macOS scans each NEW executable for ~0.5 s).
# What they do depends only on exported variables (R, LOG, MARK, FAKE_*) and on files under $R/state.
SB=$T/stubs; mkdir -p "$SB"
mk(){ { echo "#!$BASH5"; cat; } > "$SB/$1"; chmod +x "$SB/$1"; }
stubs(){
  # FAKE_HANG=<text>: the first stub call whose command line contains it takes 4 s (once) and then does its
  # work and SUCCEEDS, so only
  # the signal can cause a rollback. On a hangup the kernel signals just the session leader: the running command
  # finishes first, then the script's trap runs.
  cat > "$R/state/lib" <<'S'
echo "${STUB_USER:-root}: $(basename "$0") $*" >> "$LOG"
if [ -n "${FAKE_HANG:-}" ] && [ ! -e "$MARK" ]; then case "$(basename "$0") $*" in *"$FAKE_HANG"*) touch "$MARK"; [ "$(basename "$0")" != systemctl ] || trap '' HUP   # systemd finishes a job even if the caller dies
  /bin/sleep 4;; esac; fi
S
  CORE=$R/usr/local/lib/node_modules/openclaw; mkdir -p "$CORE/scripts"; echo 2026.12.16 > "$CORE/VERSION"; : > "$CORE/scripts/postinstall-bundled-plugins.mjs"
  local f; for f in "$SB"/*; do [ "${f##*/}" = openclaw ] || ln -s "$f" "$B/"; done
  # openclaw lives inside the fake npm core, so that an update and its rollback really swap it
  ln -s "$SB/openclaw" "$CORE/openclaw.mjs"; ln -sfn ../lib/node_modules/openclaw/openclaw.mjs "$B/openclaw"
}
make_stubs(){
  local q='. "$R/state/lib"'
  for c in passwd usermod gpasswd visudo loginctl pkill apparmor_parser modinfo modprobe aa-enabled swapoff unshare; do echo "$q" | mk $c; done
  mk sshd <<< "$q"'; [ "$1" = -T ] && echo "denyusers stubrt"; exit 0'
  mk sleep <<< 'exit 0'
  # System paths the runtime user could change: $R/state/writable has lines "own <path>" (fixed by chown --from) or
  # "mode <path>" (not fixed by that). Real file owners can't be faked without root.
  mk chown <<< "$q"'; case "$*" in *--from=stubrt*) sed -i "/^own /d" "$R/state/writable" 2>/dev/null;; esac; exit 0'
  mk find <<< 'case "${STUB_USER:-} $*" in "stubrt "*-writable*) [ -z "${FAKE_SCAN_DIES:-}" ] || exit 137; cut -d" " -f2- "$R/state/writable" 2>/dev/null; exit 0;; esac
a=(); for x; do [ "$x" != root ] || x=$(command -p id -un); a+=("$x"); done; PATH=$REALPATH exec find "${a[@]}"'   # "root" = whoever runs the test
  mk flock <<< 'exec python3 -c "import fcntl,sys
try: fcntl.flock(int(sys.argv[1]),fcntl.LOCK_EX|fcntl.LOCK_NB)
except OSError: sys.exit(1)" "${@: -1}"'
  mk id <<< 'case "$1" in -u) [ -n "${2:-}" ] && echo 1001 || echo 0;; -nG) cat "$R/state/groups" | tr "\n" " "; echo;; *) echo stub;; esac'
  mk getent <<< 'n=$2; [ "$n" = "$(command -p id -un)" ] && { echo "$n:x:1000:1000::$R/home/admin:/bin/bash"; exit 0; }; grep -qx "$n" "$R/state/users" && echo "$n:x:1001:1001::$R/home/$n:/usr/sbin/nologin"'
  mk useradd <<< "$q"'; for u; do :; done; grep -qx "$u" "$R/state/users" && exit 9; echo "$u" >> "$R/state/users"; mkdir -p "$R/home/$u"'
  mk userdel <<< "$q"'; for u; do :; done; grep -vx "$u" "$R/state/users" > "$R/state/u2"; mv "$R/state/u2" "$R/state/users"; rm -rf "$R/home/$u"'
  mk usermod <<< "$q"'; echo "$2" >> "$R/state/groups"'
  mk gpasswd <<< "$q"'; grep -vx "$3" "$R/state/groups" > "$R/state/g2"; mv "$R/state/g2" "$R/state/groups"'
  mk install <<< "$q"'; a=(); while [ $# -gt 0 ]; do case "$1" in -o|-g) shift 2;; *) a+=("$1"); shift;; esac; done; PATH=$REALPATH exec install "${a[@]}"'
  # FAKE_ISOLATION=ok: writes that real file ownership would refuse are refused here (the proof commands only).
  mk runuser <<'S'
u=$2; shift 3; export STUB_USER=$u
if [ "${FAKE_ISOLATION:-ok}" = ok ] && [ "$u" = stubrt ]; then
  while [ "$1" = env ] || [[ "$1" == *=* ]]; do [[ "$1" == *=* ]] && export "${1?}"; shift; done
  case "$*" in "sh -c echo x "*|"sh -c : > "*|"sh -c echo 9999999999"*|"mv "*|"rm -f "*|"rm -rf hooks"|"touch $R/opt/"*|"touch "*/x|"mkdir skills/evil"|"ls $R/home/admin") echo "denied: $*" >> "$LOG"; exit 1;; esac
fi
exec "$@"
S
  mk systemctl <<'S'
. "$R/state/lib"
g=$R/state/gw-${STUB_USER:-root}; [ -n "${STUB_USER:-}" ] && [ "$STUB_USER" != stubrt ] && g=$R/state/gw-admin
case "$*" in
  "--user is-active"*) [ -e "$g" ];;
  "--user enable --now"*|"--user start"*|"--user restart"*) touch "$g";;
  "--user disable --now"*|"--user stop"*) rm -f "$g";;
  "is-active"*) echo active;;
  "stop user@1001.service") rm -f "$R/state/gw-stubrt";;
  "start user@1001.service") touch "$R/state/gw-stubrt";;
esac
S
  mk ss <<< 'echo "LISTEN 0 1 127.0.0.1:18789 "'
  mk df <<< 'echo Avail; echo 99999'
  mk ps <<< 'echo stub'
  mk pgrep <<< 'exit 1'
  mk sudo <<< 'echo "User is not allowed to run sudo"'
  mk openclaw <<'S'
. "$R/state/lib"
case "$*" in
  --version) echo "OpenClaw $(cat "$R/usr/local/lib/node_modules/openclaw/VERSION")";;
  "channels status"*) s=stopped; { [ -e "$R/state/gw-stubrt" ] || [ -e "$R/state/gw-admin" ]; } && s=connected; [ -n "${FAKE_TG_DOWN:-}" ] && [ "${STUB_USER:-}" = stubrt ] && s=disconnected
     echo "- Telegram default: enabled, configured, running, $s";;
  "cron list --json"*) echo '{"jobs":[{"name":"heartbeat"}]}';;
  "config set"*) p=$3; v=$4; f=$HOME/.openclaw/openclaw.json; [ -e "$f" ] && sed -i "s#$R/home/admin#$HOME#g" "$f"; echo "Updated $p";;
  *"agent --agent main"*) while [ $# -gt 0 ]; do [ "$1" = --session-key ] && k=$2; m=$1; shift; done
     [ -n "${FAKE_MODEL_WRITES:-}" ] && n=$(grep -oE 'STEP3-[0-9]+' <<< "$m" | head -1) && echo "$n" >> "$HOME/.openclaw/workspace/SOUL.md"
     [ -z "${FAKE_SWAP:-}" ] || [ -L "$HOME/.openclaw/workspace/memory" ] || { mv "$HOME/.openclaw/workspace/memory" "$HOME/m"; ln -s "$R/victim" "$HOME/.openclaw/workspace/memory"; }
     d=$HOME/.openclaw/agents/main/agent; [ -d "$d" ] && python3 - "$d/openclaw-agent.sqlite" "$k" <<'P'
import sqlite3,sys
d=sqlite3.connect(sys.argv[1]);d.execute("create table if not exists session_entry_snapshots(session_key,field,value_json)")
d.execute("insert into session_entry_snapshots values(?,'systemPromptReport','{\"tools\":{\"entries\":[{\"name\":\"read\"}],\"deferred\":{\"entries\":[]}}}')",(sys.argv[2],))
import json,os,time
if os.environ.get("FAKE_SUBTOOL") and "update-sub" in sys.argv[2]:
    d.execute("insert into session_entry_snapshots values('agent:main:subagent:x','systemPromptReport',?)",(json.dumps({"generatedAt":(time.time()+5)*1000,"tools":{"entries":[{"name":os.environ["FAKE_SUBTOOL"]}],"deferred":{"entries":[]}}}),))
d.commit()
P
     echo "UPDATE CHECK OK";;
  doctor*) echo '{"databaseStores":[]}';;
esac
exit 0
S
  mk node <<< "$q"
  mk findmnt <<< "$q"
  mk update-grub <<< "$q"'; [ -n "${FAKE_GRUB_FAIL:-}" ] && exit 1; cp "$R/etc/default/grub" "$R/boot/grub/grub.cfg"'
  mk sysctl <<< "$q"'; f=$R/state/sysctl; case "$1" in -n) cat "$f" 2>/dev/null || echo 0;; -qw) echo "${2#*=}" > "$f";; esac'
  mk swapon <<< '[ "${1:-}" = --noheadings ] && [ -n "${2:-}" ] && echo "$R/dev/zram0 100"; exit 0'
  mk free <<< 'echo "Mem: 3000"'; mk dpkg <<< 'exit 1'; mk dpkg-query <<< 'echo 1'; mk apt-get <<< "$q"
  mk zramctl <<< 'case "$*" in *ALGORITHM*) echo "${FAKE_ALG:-lzo}";; *DISKSIZE*) echo "${FAKE_SIZE:-0}";; esac'
  mk npm <<'S'
. "$R/state/lib"
case "$*" in
  *dist.integrity) echo sha512-stub;; *predicateType) echo https://slsa.dev/provenance/v1;; "view openclaw versions"*) echo '["2026.12.16","2026.12.17"]';;
  "audit signatures"*) echo "1 package has verified registry signatures" | sed 's/ has / have /';; query*) echo '[]';;
  "install -g"*) echo "${*##*@}" > "$R/usr/local/lib/node_modules/openclaw/VERSION";;
esac
exit 0
S
}
make_stubs
ws(){ # a runtime user with a workspace, gateway running
  echo stubrt >> "$R/state/users"; touch "$R/state/gw-stubrt"; O=$R/home/stubrt/.openclaw; W=$O/workspace; mkdir -p "$W" "$O/agents/main/agent" "$R/opt/openclaw-policy"
  echo '{"tools":{"allow":["read"],"deny":["exec"]},"channels":{"telegram":{}}}' > "$O/openclaw.json"
  touch "$R/opt/openclaw-policy/openclaw-install-policy"; echo 0 > "$R/opt/openclaw-policy/allow-installs-until"
  for f in SOUL AGENTS IDENTITY USER SYSTEM; do echo "# $f" > "$W/$f.md"; done
}

# ======================================================================================================
if want runtime; then echo "== harden-runtime-user"
S=harden-runtime-user.sh; REL=chromium_headless_shell-1/chrome-headless-shell-linux-arm64
rt_fresh(){ fresh "$1"; touch "$R/state/gw-admin"; A=$R/home/admin; mkdir -p "$A/.cache/ms-playwright/$REL" "$A/.openclaw/tmp" "$A/.config/systemd/user"
  printf '#!/bin/sh\n' > "$A/.cache/ms-playwright/$REL/chrome-headless-shell"; chmod +x "$A/.cache/ms-playwright/$REL/chrome-headless-shell"
  echo "{\"workspace\":\"$A/.openclaw/workspace\"}" > "$A/.openclaw/openclaw.json"; echo "Environment=PATH=/usr/bin" > "$A/.config/systemd/user/openclaw-gateway.service"
  port openclaw-install-policy; mkdir -p "$R/run/user/1001"; python3 -c 'import os,socket,sys;os.chdir(sys.argv[1]);socket.socket(socket.AF_UNIX).bind("bus")' "$R/run/user/1001"; }
undone(){ [ -e "$R/state/gw-admin" ] && [ ! -e "$R/state/gw-stubrt" ] && ! grep -qx stubrt "$R/state/users" && [ ! -e "$R/home/stubrt" ] && [ ! -e "$R/opt/ms-playwright" ] \
  && [ ! -e "$R/opt/openclaw-policy" ] && [ -z "$(ls "$R/etc/sudoers.d" "$R/etc/ssh/sshd_config.d" | grep -v :)" ] && [ -s "$A/.openclaw/openclaw.json" ]; }
rt_fresh rt1; go none $S
check "R1 all good -> rc 0, runtime user's gateway runs, admin's is off" bash -c "[ $rc = 0 ] && [ -e '$R/state/gw-stubrt' ] && [ ! -e '$R/state/gw-admin' ]"
rt_fresh rt2; FAKE_ISOLATION=broken go none $S
check "R2 failed isolation proof -> rc 1, admin gateway back, everything created is gone" bash -c "[ $rc = 1 ] && $(declare -f undone); R='$R' A='$A' undone"
check "R2 rollback ran exactly once" count "$R/all" '!! FAILED at: 12' 1
go none $S
check "R3 second run after the failure succeeds" bash -c "[ $rc = 0 ] && [ -e '$R/state/gw-stubrt' ]"
rt_fresh rt4; FAKE_HANG="config set browser" go hangup $S
check "R4 dropped session after the cutover -> rolled back" undone
check "R4 the rollback is written to a log, once" count "$R/var/log/harden-runtime-user-rollback.log" '!! rollback done' 1
go none $S; check "R4 second run succeeds" [ "$rc" = 0 ]
rt_fresh rt5; FAKE_HANG="config set browser" go ctrlc $S
check "R5 Ctrl-C after the cutover -> rolled back, rc 1" bash -c "[ $rc = 1 ] && $(declare -f undone); R='$R' A='$A' undone"
go none $S; check "R5 second run succeeds" [ "$rc" = 0 ]
rt_fresh rt6; echo mine > "$R/etc/sudoers.d/admin-poweroff"; go none $S
check "R6 a file that was there before is named and never deleted" bash -c "[ $rc = 1 ] && grep -q 'admin-poweroff already exists' '$R/all' && [ -s '$R/etc/sudoers.d/admin-poweroff' ]"
rt_fresh rt7; printf 'own %s\n' "$R/usr/local/bin" "$R/usr/local/bin/node" > "$R/state/writable"; go none $S
check "R7 Node files that the new user would own -> given to root before the gateway moves, rc 0" bash -c "[ $rc = 0 ] && [ ! -s '$R/state/writable' ] && [ \$(grep -n -m1 'chown.*--from=stubrt' '$LOG' | cut -d: -f1) -lt \$(grep -n -m1 'disable --now' '$LOG' | cut -d: -f1) ]"
rt_fresh rt8; echo "mode $R/opt/shared/tool" > "$R/state/writable"; go none $S
check "R8 a system file the new user can write to for another reason -> named, rc 1, rolled back" bash -c "[ $rc = 1 ] && grep -q 'opt/shared/tool' '$R/all' && $(declare -f undone); R='$R' A='$A' undone"
rt_fresh rt9; FAKE_SCAN_DIES=1 go none $S
check "R9 the scan for unsafe system files is killed -> counts as failed, rolled back" bash -c "[ $rc = 1 ] && $(declare -f undone); R='$R' A='$A' undone"
rt_fresh rt10; FAKE_HANG="disable-linger" go hangup $S
check "R10 dropped session in the last step -> the move stays; the admin's gateway is not brought back without lingering" bash -c "[ -e '$R/state/gw-stubrt' ] && [ ! -e '$R/state/gw-admin' ] && ! grep -q '!! ' '$R/all'"
fi

# ======================================================================================================
if want lock; then echo "== harden-lock-workspace"
S=harden-lock-workspace.sh
unlocked(){ [ ! -e "$W/BOOTSTRAP.md" ] && [ ! -e "$W/hooks" ] && [ "$(stat -c %a "$W")" != 1770 ] && [ -e "$R/state/gw-stubrt" ] && ! grep -qx stubrt "$R/state/groups"; }
locked(){ [ -e "$W/BOOTSTRAP.md" ] && [ -d "$W/hooks" ] && [ "$(stat -c %a "$W")" = 1770 ]; }
fresh l1; ws; go none $S
check "L1 new workspace (no skills, proposals.md, health/), model stores no memory -> locked, rc 0" bash -c "[ $rc = 0 ] && $(declare -f locked); W='$W' locked"
check "L1 the missing memory is only a WARN, no rollback" bash -c "grep -q 'WARN: memory not found' '$R/all' && ! grep -q '!! ' '$R/all'"
fresh l9; ws; mkdir -p "$W"/{skills,memory,health,.openclaw/tmp}; touch "$W/proposals.md"; mkdir -p "$R/home/admin/elara-backups/update-1"; chmod 700 "$R/home/admin/elara-backups/update-1"; go none $S
check "L16 older backup folders stay usable for the admin" [ "$(stat -c %a "$R/home/admin/elara-backups/update-1")" = 700 ]
check "L9 complete workspace, no memory stored, no skills -> locked, no rollback" bash -c "[ $rc = 0 ] && ! grep -q '!! ' '$R/all' && $(declare -f locked); W='$W' locked"
fresh l2; ws; FAKE_ISOLATION=broken go none $S
check "L2 failed proof (step 10) -> rc 1, unlocked again" bash -c "[ $rc = 1 ] && $(declare -f unlocked); W='$W' R='$R' unlocked"
check "L2 rollback ran exactly once" count "$R/all" '!! FAILED at' 1
fresh l3; ws; FAKE_MODEL_WRITES=1 go none $S
check "L3 the assistant could edit SOUL.md (step 9b) -> rc 1, unlocked again" bash -c "[ $rc = 1 ] && grep -q 'FAIL: SOUL.md changed' '$R/all' && $(declare -f unlocked); W='$W' R='$R' unlocked"
go none $S; check "L4 second run after a failure succeeds" bash -c "[ $rc = 0 ] && $(declare -f locked); W='$W' locked"
fresh l5; ws; FAKE_HANG="agent --agent main" go hangup $S
check "L5 dropped session -> unlocked again, logged once" bash -c "grep -c '!! rollback done' '$R/var/log/harden-lock-workspace-rollback.log' | grep -qx 1 && $(declare -f unlocked); W='$W' R='$R' unlocked"
fresh l6; ws; FAKE_HANG="agent --agent main" go ctrlc $S
check "L6 Ctrl-C -> unlocked again, rc 1, one rollback" bash -c "[ $rc = 1 ] && [ \$(grep -c '!! rollback done' '$R/all') = 1 ] && $(declare -f unlocked); W='$W' R='$R' unlocked"
fresh l7; ws; rm "$W/SYSTEM.md"; go none $S
check "L7 missing template is named" bash -c "[ $rc = 1 ] && grep -q 'SYSTEM.md is missing' '$R/all'"
fresh l8; ws; go none $S; find "$W" -type f -exec chmod 600 {} +; chmod 700 "$W"   # what a restore does: the lock is gone
go none $S; check "L8 after a restore a plain run stops and points to --relock" bash -c "[ $rc = 1 ] && grep -q -- '--relock' '$R/all'"
go none $S --relock; check "L8 --relock locks again" bash -c "[ $rc = 0 ] && [ \$(stat -c %a '$W/SOUL.md') = 644 ] && $(declare -f locked); W='$W' locked"
FAKE_ISOLATION=broken go none $S --relock
check "L8 failed --relock keeps the existing placeholders and group" bash -c "[ $rc = 1 ] && [ -e '$W/BOOTSTRAP.md' ] && grep -qx stubrt '$R/state/groups'"
echo "do evil" > "$W/BOOTSTRAP.md"; go none $S --relock
check "L8 --relock refuses a placeholder with content" bash -c "[ $rc = 1 ] && grep -q 'BOOTSTRAP.md is not empty' '$R/all'"
fresh l10; ws; mkdir -m 755 "$R/victim"; ln -s "$R/victim" "$O/link"; go none $S
check "L10 symlink directly in ~/.openclaw -> locked, its target keeps its permissions" bash -c "[ $rc = 0 ] && [ \$(stat -c %a '$R/victim') = 755 ]"
fresh l11; ws; mkdir -m 755 "$R/victim"; ln -s "$R/victim" "$W/.openclaw"; go none $S
check "L11 workspace/.openclaw is a symlink -> refuses, target untouched" bash -c "[ $rc = 1 ] && [ \$(stat -c %a '$R/victim') = 755 ] && [ -z \"\$(ls -A '$R/victim')\" ]"
fresh l12; ws; go none $S; mkdir "$W/.agents/skills/evil"; go none $S --relock
check "L12 --relock refuses an empty folder inside a reserved folder; gateway still runs" bash -c "[ $rc = 1 ] && grep -q '.agents is not empty' '$R/all' && [ -e '$R/state/gw-stubrt' ]"
rmdir "$W/.agents/skills/evil"; : > "$W/hooks/x.js"; go none $S --relock
check "L12 --relock refuses an empty file inside a reserved folder" bash -c "[ $rc = 1 ] && grep -q 'hooks is not empty' '$R/all'"
fresh l13; ws; mkdir "$W/memory" "$R/victim"; echo n > "$W/memory/shadow"; chmod 644 "$W/memory/shadow"; echo s > "$R/victim/shadow"; chmod 600 "$R/victim/shadow"
FAKE_SWAP=1 FAKE_ISOLATION=broken go none $S
check "L13 the assistant swaps a folder for a symlink while it runs -> rollback leaves the target alone" bash -c "[ $rc = 1 ] && [ -L '$W/memory' ] && [ \$(stat -c %a '$R/victim/shadow') = 600 ]"
check "L13 nothing of the runtime user runs while owners change" bash -c "[ \$(grep -n -m1 'systemctl stop user@1001' '$LOG' | cut -d: -f1) -lt \$(grep -n -m1 'root: chown' '$LOG' | cut -d: -f1) ]"
fresh l15; ws; echo s > "$R/victim"; ln -s "$R/victim" "$W/SOUL.md.bak-1"; echo b > "$W/SOUL.md.bak-2"; go none $S
check "L15 a symlink named like an identity backup is left alone, a real one is moved out" bash -c "[ $rc = 0 ] && [ -L '$W/SOUL.md.bak-1' ] && [ ! -e '$W/SOUL.md.bak-2' ]"
fresh l14; ws; FAKE_HANG="pkill" go ctrlc $S
check "L14 Ctrl-C while the assistant is stopped, before any change -> it is started again" bash -c "[ $rc = 1 ] && [ -e '$R/state/gw-stubrt' ] && grep -q 'nothing was locked' '$R/all'"
fi

# ======================================================================================================
if want update; then echo "== elara-update-guest"
S=elara-update-guest.sh
restored(){ [ "$(cat "$R/usr/local/lib/node_modules/openclaw/VERSION")" = 2026.12.16 ] && [ -e "$R/state/gw-stubrt" ] && [ -s "$O/openclaw.json" ] && [ ! -e "$O.rollback-tmp" ] && [ "$(cat "$R/opt/openclaw-policy/allow-installs-until")" = 0 ]; }
up(){ local how=$1; go "$how" $S 2026.12.17; }
yes_stub(){ # the script asks for "yes": answer it through BASH_ENV instead of typing
  echo 'read(){ local v; for v; do :; done; case "$*" in *"Type yes"*) printf -v "$v" yes;; *) builtin read "$@";; esac; }' > "$R/state/yes"; export BASH_ENV=$R/state/yes; }
fresh u1; ws; yes_stub; FAIL_AT=8 up none
check "P1 failed step after the install -> rc 1, old core + data back, gateway runs" bash -c "[ $rc = 1 ] && grep -q 'npm install -g' '$LOG' && $(declare -f restored); R='$R' O='$O' restored"
check "P1 one rollback" count "$R/all" '!! ROLLBACK to' 1
fresh u2; ws; yes_stub; FAKE_HANG="install -g" up hangup
check "P2 dropped session during npm install -> old core + data back, gateway runs" restored
check "P2 rollback logged, once" count "$R/var/log/elara-update-rollback.log" '!! rollback done: .*Telegram connected' 1
FAIL_AT=8 up none; check "P3 a second run gets past the same step (no stale lock)" bash -c "grep -q '== 7 maintenance' '$R/all'"
fresh u4; ws; yes_stub; FAKE_HANG="install -g" up ctrlc
check "P4 Ctrl-C during npm install -> rc 1, old core + data back, gateway runs" bash -c "[ $rc = 1 ] && $(declare -f restored); R='$R' O='$O' restored"
fresh u5; ws; yes_stub; FAKE_HANG="--user stop" up hangup
check "P5 dropped session while the gateway stops (nothing changed yet) -> gateway started again" restored
fresh u6; ws; yes_stub; printf 'own %s\n' "$R/usr/local/bin" "$R/usr/local/bin/npm" > "$R/state/writable"; FAIL_AT=8 up none
check "P6 the assistant could have replaced npm -> refused before anything runs as root, gateway untouched" bash -c "[ $rc = 1 ] && grep -q 'REFUSED, nothing changed: stubrt can change 2 ' '$R/all' && ! grep -qE '^root: (npm|node|openclaw|install|systemctl)|--user stop' '$LOG' && $(declare -f restored); R='$R' O='$O' restored"
fresh u7; ws; yes_stub; FAKE_SCAN_DIES=1 FAIL_AT=8 up none
check "P7 the scan for unsafe system files is killed -> refused" bash -c "[ $rc = 1 ] && grep -q 'REFUSED, nothing changed' '$R/all'"
fresh u8; ws; yes_stub; exec 8> "$R/run/elara-update.lock"; "$SB/flock" 8; FAIL_AT=8 up none; exec 8>&-
check "P8 another update (or its rollback) is still running -> refused before anything else" bash -c "[ $rc = 1 ] && grep -q 'still running' '$R/all' && ! grep -q 'npm\|openclaw' '$LOG'"
fresh u9; ws; yes_stub; echo "touch $R/state/pwned" >> "$R/etc/elara/elara.conf"; chmod 666 "$R/etc/elara/elara.conf"; FAIL_AT=8 up none
check "P9 a settings file that others can write to is never run as root" bash -c "[ $rc != 0 ] && [ ! -e '$R/state/pwned' ] && grep -q 'must belong to root' '$R/all'"
recheck(){ fresh "$1"; ws; BS=$R/home/admin/base; mkdir -p "$BS"; echo '{}' > "$BS/config.before.json"; echo '[]' > "$BS/cron.before.json"; echo '["read"]' > "$BS/tools.before.json"; CHECK_ONLY=1 BASE=$BS up none; }
recheck u10
check "P10 no sub-agent started -> its own result, neither ok nor FAIL" bash -c "grep -q 'INCONCLUSIVE.*sub-agent' '$R/all' && ! grep -qE '^  (ok  |FAIL) .*sub-agent' '$R/all'"
FAKE_SUBTOOL=read recheck u11; check "P11 sub-agent with allowed tools -> ok" grep -qE '^  ok   .*sub-agent' "$R/all"
FAKE_SUBTOOL=exec recheck u12; check "P11 sub-agent with an extra tool -> FAIL" grep -qE '^  FAIL .*sub-agent.*exec' "$R/all"
unset BASH_ENV
fi

# ======================================================================================================
if want fsck; then echo "== harden-fsck"
S=harden-fsck.sh
fs_fresh(){ fresh "$1"; G=$R/etc/default/grub; F=$R/etc/fstab; printf 'GRUB_TIMEOUT=0\nGRUB_CMDLINE_LINUX_DEFAULT=""\n' > "$G"; printf 'UUID=1 / ext4 defaults 0 1\nUUID=2 /boot/efi vfat defaults 0 1\n' > "$F"; }
fs_fresh f1; go none $S
check "F1 first run -> both settings in" bash -c "[ $rc = 0 ] && grep -q 'fsck.repair=yes' '$G' && grep -q 'defaults,nofail' '$F'"
echo "UUID=3 /data ext4 defaults 0 2" >> "$F"; echo 'GRUB_GFXMODE=text' >> "$G"
cp "$F" "$R/f.want"; cp "$G" "$R/g.want"; FAKE_GRUB_FAIL=1 go none $S
check "F2 a later failed run keeps newer edits (new disk, GRUB line)" bash -c "[ $rc = 1 ] && cmp -s '$F' '$R/f.want' && cmp -s '$G' '$R/g.want'"
go none $S; check "F3 run again after the failure -> rc 0" [ "$rc" = 0 ]
go none $S --rollback
check "F4 --rollback months later removes only our two settings" bash -c "[ $rc = 0 ] && grep -q '^UUID=3 /data' '$F' && grep -q GFXMODE '$G' && ! grep -q nofail '$F' && ! grep -q fsck.repair '$G' && grep -qx 'GRUB_CMDLINE_LINUX_DEFAULT=\"\"' '$G'"
fs_fresh f7; sed -i 's/defaults 0 1$/defaults,nofail 0 1/' "$F"; cp "$F" "$R/f.want"; go none $S --rollback
check "F7 --rollback without a record of our changes says so, rc 1, changes nothing" bash -c "[ $rc = 1 ] && grep -q 'nothing to undo' '$R/all' && ! grep -q 'rollback done' '$R/all' && cmp -s '$F' '$R/f.want'"
fs_fresh f5; cp "$F" "$R/f.want"; cp "$G" "$R/g.want"; FAKE_HANG=update-grub go hangup $S
check "F5 dropped session -> both files as before" bash -c "cmp -s '$F' '$R/f.want' && cmp -s '$G' '$R/g.want'"
FAKE_HANG=update-grub go ctrlc $S
check "F6 Ctrl-C -> rc 1, both files as before" bash -c "[ $rc = 1 ] && cmp -s '$F' '$R/f.want' && cmp -s '$G' '$R/g.want'"
fi

# ======================================================================================================
if want apparmor; then echo "== harden-chrome-apparmor (rollback only)"
S=harden-chrome-apparmor.sh
aa_fresh(){ fresh "$1"; ws; C=$R/opt/ms-playwright/chromium_headless_shell-1/chrome-headless-shell-linux-arm64; mkdir -p "$C"; printf '#!/bin/sh\n' > "$C/chrome-headless-shell"; chmod +x "$C/chrome-headless-shell"
  echo "openclaw-chrome-headless-shell (unconfined)" > "$R/sys/kernel/security/apparmor/profiles"; }
clean(){ [ ! -e "$R/etc/apparmor.d/openclaw-chrome-headless-shell" ] && [ ! -e "$R/etc/sysctl.d/99-chromium-userns.conf" ] && [ "$(cat "$R/state/sysctl")" = 0 ] && [ -e "$R/state/gw-stubrt" ]; }
aa_fresh a1; go none $S   # the unshare stub succeeds, so the "must be denied" proof fails
check "A1 failed proof -> rc 1, profile and sysctl undone, one rollback" bash -c "[ $rc = 1 ] && [ \$(grep -c '!! rollback done' '$R/all') = 1 ] && $(declare -f clean); R='$R' clean"
aa_fresh a2; FAKE_HANG="unshare -Ur" go hangup $S; check "A2 dropped session -> undone" clean
aa_fresh a3; FAKE_HANG="unshare -Ur" go ctrlc $S; check "A3 Ctrl-C -> undone" clean
go none $S; check "A3 a second run is not blocked by leftovers" hasnt "$R/all" "already exists"
aa_fresh a5; rm -rf "$R/opt/ms-playwright"; go none $S
check "A5 no Chromium -> says so, nothing changed" bash -c "[ $rc = 1 ] && grep -q 'no headless Chromium' '$R/all' && [ ! -e '$R/etc/apparmor.d/openclaw-chrome-headless-shell' ]"
aa_fresh a6; : > "$R/sys/kernel/security/apparmor/profiles"; go none $S
check "A6 profile not loaded -> fails at that step, undone" bash -c "[ $rc = 1 ] && grep -q '!! FAILED at: 3' '$R/all' && $(declare -f clean); R='$R' clean"
aa_fresh a4; exec 8> "$R/run/elara-apparmor.lock"; "$SB/flock" 8; go none $S; exec 8>&-
check "A4 another run or its rollback is still going -> refused, nothing changed" bash -c "[ $rc = 1 ] && grep -q 'still going' '$R/all' && [ ! -e '$R/etc/apparmor.d/openclaw-chrome-headless-shell' ]"
fi

# ======================================================================================================
if want zram; then echo "== harden-zram (rollback only)"
S=harden-zram.sh
zr_fresh(){ fresh "$1"; echo 60 > "$R/proc/sys/vm/swappiness"; echo 3 > "$R/proc/sys/vm/page-cluster"; echo "MemTotal: ${2:-0} kB" > "$R/proc/meminfo"; }   # zr_fresh <name> [RAM in kB]
zr_ok(){ echo 100 > "$R/proc/sys/vm/swappiness"; echo 0 > "$R/proc/sys/vm/page-cluster"; }   # as if sysctl had set them
zclean(){ [ ! -e "$R/etc/systemd/zram-generator.conf" ] && [ ! -e "$R/etc/sysctl.d/99-zram.conf" ] && grep -q 'apt-get remove' "$LOG" && grep -q 'modprobe -r zram' "$LOG"; }
zr_fresh z1; go none $S
check "Z1 failed proof -> rc 1, undone, one rollback" bash -c "[ $rc = 1 ] && [ \$(grep -c '!! rollback done' '$R/all') = 1 ] && $(declare -f zclean); R='$R' LOG='$LOG' zclean"
zr_fresh z4 2967796; zr_ok; FAKE_ALG=zstd FAKE_SIZE=600000000 go none $S
check "Z4 swap smaller than expected -> counts as failed, undone" bash -c "[ $rc = 1 ] && $(declare -f zclean); R='$R' LOG='$LOG' zclean"
zr_fresh z5 2967796; FAKE_ALG=zstd FAKE_SIZE=759693312 go none $S
check "Z5 swappiness not applied -> counts as failed, undone" bash -c "[ $rc = 1 ] && $(declare -f zclean); R='$R' LOG='$LOG' zclean"
for v in "2:2015232:515899392" "3:2967796:759693312" "8:8142848:805306368"; do IFS=: read -r gb kb sz <<< "$v"
  zr_fresh "z6-$gb" "$kb"; zr_ok; FAKE_ALG=zstd FAKE_SIZE=$sz go none $S; check "Z6 $gb GB VM, the size the script asked for -> succeeds" [ "$rc" = 0 ]; done
zr_fresh z7; : > "$R/dev/zram0"; go none $S
check "Z7 the machine has a /dev/zram0 already -> refuses, nothing changed" bash -c "[ $rc = 1 ] && grep -q 'zram0 already exists' '$R/all' && ! grep -qE 'apt-get|systemctl|swapoff|modprobe' '$LOG' && [ ! -e '$R/etc/systemd/zram-generator.conf' ]"
zr_fresh z2; FAKE_HANG="apt-get install" go hangup $S; check "Z2 dropped session during apt-get -> undone" zclean
zr_fresh z3; FAKE_HANG="apt-get install" go ctrlc $S; check "Z3 Ctrl-C during apt-get -> undone" zclean
fi

if want path; then echo "== root scripts never run a program planted in /usr/local"
# Real scripts, not as root: they stop at their first line. A planted "id" that comes first in PATH must not run.
E=$T/evil; R=$E; mkdir -p "$E"; printf '#!/bin/sh\ntouch "%s/ran"\necho 1000\n' "$E" > "$E/id"; chmod +x "$E/id"
[ "$(id -u)" = 0 ] || for s in harden-lock-workspace harden-chrome-apparmor harden-zram harden-fsck; do
  rm -f "$E/ran"; PATH="$E:$PATH" "$BASH5" "$REPO/scripts/guest/$s.sh" > "$E/all" 2>&1
  check "S1 $s ignores it" [ ! -e "$E/ran" ]
done
fi

echo; echo "guest rollback tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
