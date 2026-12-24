#!/usr/bin/env bash
# harden-runtime-user.sh — move a working OpenClaw gateway from the guest admin user to a dedicated runtime user
# (no sudo, no password, no login shell, SSH denied). Run once, after OpenClaw works as the admin user:
#   ssh -t <guest> 'sudo /usr/bin/bash ~/harden-runtime-user.sh'
# - Settings: /etc/elara/elara.conf (ELARA_ADMIN_USER, ELARA_RUNTIME_USER, ELARA_POLICY_DIR, ELARA_PLAYWRIGHT_DIR).
# - Needs openclaw-install-policy next to this script.
# - Prints no secrets. Keys move only by file copy (cp -a). Nothing is echoed from openclaw.json.
# - The admin's ~/.openclaw and ~/.cache/ms-playwright are COPIED, not moved => instant rollback source.
# - Any error, failed check, Ctrl-C or dropped SSH session from step 3 on => one rollback: the admin's gateway runs
#   again and everything this run created (user, home copy, sudo rules, sshd rule, policy, Chromium copy) is removed,
#   so the script can simply be run again. After a dropped session, read /var/log/harden-runtime-user-rollback.log.
# - System files that the new user would own or could write to are given to root (only in /usr/local), or the script
#   stops. A rollback leaves them with root: before this run they belonged to no user at all.
# Testing: the ORIGINAL ran once on the author's guest (Ubuntu 24.04 arm64). THIS generic version is
# stub-tested only (tests/guest-rollback-test.sh: R1-R10, fake commands).
set -Eeuo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
cd /

C=${ELARA_CONF:-/etc/elara/elara.conf}   # runs as root below, so nobody else may be able to change it
[ "$(find "$C" "${C%/*}" -prune -user root ! -perm /022 2>/dev/null | wc -l)" = 2 ] || { echo "$C and its folder must belong to root, and only root may write to them"; exit 1; }
# shellcheck disable=SC1090,SC1091
. "$C"
HERE=$(cd "$(dirname "$0")" && pwd)
U=$ELARA_RUNTIME_USER; L=$ELARA_ADMIN_USER; LH=$(getent passwd "$L" | cut -d: -f6); EH=/home/$U
LUID=$(id -u "$L"); TS=$(date +%Y%m%d-%H%M)
POL=$ELARA_POLICY_DIR; PW=$ELARA_PLAYWRIGHT_DIR; UNIT=openclaw-gateway.service; PORT=$ELARA_GATEWAY_PORT
CHROME_REL=$(cd "$LH/.cache/ms-playwright" 2>/dev/null && ls -d chromium_headless_shell-*/chrome-headless-shell-linux-arm64/chrome-headless-shell 2>/dev/null | sort -V | tail -1) || CHROME_REL=""
SUDO1=/etc/sudoers.d/admin-as-runtime; SUDO2=/etc/sudoers.d/admin-poweroff; SSHD=/etc/ssh/sshd_config.d/90-deny-runtime-user.conf
CUTOVER=0; CREATING=0; RB_DONE=0; CUR=preflight
SIGLOG=/var/log/harden-runtime-user-rollback.log

step(){ CUR="$*"; echo; echo "== $*"; }
as_admin(){ runuser -u $L -- env HOME=$LH XDG_RUNTIME_DIR=/run/user/$LUID "$@"; }
as_elara(){ runuser -u $U -- env HOME=$EH XDG_RUNTIME_DIR=/run/user/"$(id -u "$U")" PATH=/usr/local/bin:/usr/bin:/bin "$@"; }
must_fail(){ if "$@" >/dev/null 2>&1; then echo "  FAIL (allowed): $*"; return 1; else echo "  ok (denied): $*"; fi; }
# Everything $U owns or can write to in system folders (checked as $U, so groups and ACLs count), then CHECKED (unless the scan died).
sys_writable(){ runuser -u "$U" -- env PATH=/usr/sbin:/usr/bin:/bin sh -c 'find /usr /usr/local /opt /etc /boot /srv -xdev ! -type l \( -user "$1" -o -writable \) -print 2>/dev/null; [ $? -gt 1 ] || echo CHECKED' _ "$U" | sort -u; }
rollback(){
  trap - ERR; trap '' HUP INT TERM; set +e
  [ "$BASHPID" = "$$" ] || exit 1            # only the main shell rolls back
  [ "$RB_DONE" = 0 ] || exit 1; RB_DONE=1    # and only once
  echo "!! FAILED at: $CUR"
  [ "$CREATING" = 1 ] || { echo "!! nothing was changed"; exit 1; }
  if [ "$CUTOVER" = 1 ]; then
    echo "!! rolling back to the admin user's gateway"
    as_elara systemctl --user disable --now $UNIT >/dev/null 2>&1
  fi
  if getent passwd "$U" >/dev/null; then       # end every process of the new user before the admin's gateway starts
    loginctl disable-linger "$U" >/dev/null 2>&1; loginctl terminate-user "$U" >/dev/null 2>&1
    pkill -KILL -u "$U" 2>/dev/null; sleep 2
  fi
  if [ "$CUTOVER" = 1 ]; then
    if as_admin systemctl --user enable --now $UNIT; then echo "!! admin gateway running again"
    else echo "!! admin gateway did NOT start. As $L, run: systemctl --user enable --now $UNIT"; fi
  fi
  # Preflight proved that none of these existed before this run, so removing them only undoes this run.
  rm -f "$SUDO1" "$SUDO2" "$SSHD"
  sshd -t && systemctl try-reload-or-restart ssh
  rm -rf "${POL:?}" "${PW:?}"
  if getent passwd "$U" >/dev/null; then userdel -r "$U" >/dev/null 2>&1; fi
  local left="" x
  for x in "$SUDO1" "$SUDO2" "$SSHD" "$POL" "$PW" "$EH"; do [ ! -e "$x" ] || left="$left $x"; done
  getent passwd "$U" >/dev/null && left="$left user:$U"
  if [ -z "$left" ]; then echo "!! rollback done: everything this run created is removed; you can run the script again"
  else echo "!! rollback INCOMPLETE. Remove these by hand before the next run:$left"; fi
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

step "1 preflight"
stop(){ echo "  $* — stop (nothing changed)"; exit 1; }
! getent passwd $U >/dev/null || stop "user $U already exists"
for p in "$EH" "$SUDO1" "$SUDO2" "$SSHD" "$POL" "$PW"; do [ ! -e "$p" ] || stop "$p already exists"; done
[ -x /usr/local/bin/openclaw ] || stop "/usr/local/bin/openclaw not found (install OpenClaw system-wide, see docs/install.md)"
as_admin systemctl --user is-active --quiet $UNIT || stop "the admin user's $UNIT is not running"
{ [ -n "$CHROME_REL" ] && [ -x "$LH/.cache/ms-playwright/$CHROME_REL" ]; } || stop "no headless Chromium in $LH/.cache/ms-playwright (see docs/install.md, step 3)"
[ -f "$HERE/openclaw-install-policy" ] || stop "openclaw-install-policy is not next to this script"
echo "  ok"

step "2 backup (admin-owned, 600)"
B=$LH/elara-move-backup-$TS.tgz
tar -czf "$B" -C "$LH" .openclaw .config/systemd/user/$UNIT
chown $L:$L "$B"; chmod 600 "$B"; echo "  $B"

step "3 create user $U (no password, nologin shell, no sudo groups)"
CREATING=1
useradd --create-home --home-dir $EH --shell /usr/sbin/nologin --user-group $U
passwd -l $U >/dev/null
chmod 750 $EH

step "3b system files that $U could change"
# The official Node.js archive stores its files as uid 1001. Unpacked as root, they keep that number, and the first new
# user after the admin gets exactly that uid. $U could then replace programs that root runs.
w=$(sys_writable); n=$(grep -vxc CHECKED <<< "$w" || true)
if [ "$n" != 0 ]; then
  echo "  $n found; giving those in /usr/local that belong to $U to root"
  chown -hR --from="$U" root:root /usr/local; chown -hR --from=":$U" root:root /usr/local
  w=$(sys_writable)
fi
if [ "$w" != CHECKED ]; then
  echo "  $U can still change these (or the check failed); fix them by hand, then run this again:"
  grep -vx CHECKED <<< "$w" | head -10 | sed 's/^/    /' || true; false
fi
echo "  ok: none"

step "4 sudoers rule + sshd deny"
echo "$L ALL=($U) NOPASSWD: ALL" > "$SUDO1"
echo "$L ALL=(root) NOPASSWD: /usr/bin/systemctl poweroff" > "$SUDO2"   # watchdog clean stop
chmod 440 "$SUDO1" "$SUDO2"
visudo -cf "$SUDO1"; visudo -cf "$SUDO2"
echo "DenyUsers $U" > "$SSHD"
sshd -t && systemctl try-reload-or-restart ssh

step "5 install policy -> $POL (root-owned script; window file admin-writable, read-only to $U)"
mkdir -p "$POL"
sed "s#^WINDOW_FILE = .*#WINDOW_FILE = \"$POL/allow-installs-until\"#" "$HERE/openclaw-install-policy" > "$POL/openclaw-install-policy"
echo 0 > "$POL/allow-installs-until"
chown root:root "$POL" "$POL/openclaw-install-policy"; chmod 755 "$POL" "$POL/openclaw-install-policy"
chown "$L:$L" "$POL/allow-installs-until"; chmod 644 "$POL/allow-installs-until"
grep -c "$POL/allow-installs-until" $POL/openclaw-install-policy >/dev/null

step "6 chromium -> $PW (root-owned, read-only) [copy, ~680 MB]"
cp -a $LH/.cache/ms-playwright $PW
chown -R root:root $PW; chmod -R u+rwX,go+rX,go-w $PW
test -x "$PW/$CHROME_REL"

step "7 CUTOVER: stop the admin gateway (Telegram allows one poller)"
CUTOVER=1
as_admin systemctl --user disable --now $UNIT

step "8 copy ~/.openclaw -> $EH (file copy only)"
cp -a $LH/.openclaw $EH/.openclaw
rm -rf "${EH:?}"/.openclaw/tmp/*            # uid-specific locks/shims; regenerated
chown -R $U:$U $EH/.openclaw; chmod 700 $EH/.openclaw

step "9 repoint config paths (openclaw config set, validated)"
as_elara openclaw config set agents.defaults.workspace "\"$EH/.openclaw/workspace\"" --strict-json
as_elara openclaw config set browser.executablePath "\"$PW/$CHROME_REL\"" --strict-json
as_elara openclaw config set security.installPolicy.exec.command "\"$POL/openclaw-install-policy\"" --strict-json
as_elara openclaw config set security.installPolicy.exec.trustedDirs "[\"$POL\"]" --strict-json
n=$(grep -c "$LH" "$EH/.openclaw/openclaw.json" || true); echo "  $LH refs left in config: $n"; [ "$n" = 0 ]

step "10 systemd user unit for $U + linger"
mkdir -p $EH/.config/systemd/user
sed -e "s#$LH#$EH#g" -e "s#^Environment=PATH=.*#Environment=PATH=/usr/local/bin:/usr/bin:/bin#" \
  $LH/.config/systemd/user/$UNIT > $EH/.config/systemd/user/$UNIT
chown -R $U:$U $EH/.config
loginctl enable-linger $U
for i in $(seq 30); do [ -S /run/user/$(id -u $U)/bus ] && break; sleep 1; done
as_elara systemctl --user daemon-reload
as_elara systemctl --user enable --now $UNIT

step "11 wait for gateway (port $PORT) + Telegram connected (up to 6 min, else rollback)"
for i in $(seq 120); do ss -ltn | grep -c ":$PORT " >/dev/null && break; sleep 2; done
ss -ltn | grep -c ":$PORT " >/dev/null
tg(){ as_elara openclaw channels status 2>/dev/null | grep -i '^- Telegram' | grep -c 'running, connected' >/dev/null; }
for i in $(seq 24); do tg && break; sleep 5; done
tg   # not connected => ERR => rollback
echo "  gateway process user: $(ps -o user= -p "$(as_elara systemctl --user show -p MainPID --value $UNIT)")"
echo "  telegram: running, connected"

step "11b last-good config holds new paths"
C=$EH/.openclaw/openclaw.json
if cmp -s $C $C.last-good; then echo "  last-good already regenerated by gateway"; else
  install -m 600 -o $U -g $U $C $C.last-good; echo "  last-good refreshed from current config"; fi
echo "  $LH refs in last-good: $(grep -c "$LH" "$C.last-good" || true)"

step "11c scan ALL files (incl. SQLite/binary) for $LH (paths + counts only, no content)"
grep -rlaF "$LH" "$EH/.openclaw" 2>/dev/null | while read -r f; do
  printf '  %4s  %s\n' "$(grep -caF "$LH" "$f")" "${f#$EH/.openclaw/}"; done | sort -k2 | head -60 || true

step "11d openclaw doctor (read-only lint) as $U"
as_elara openclaw doctor --lint --all --non-interactive > /tmp/elara-doctor-$TS.txt 2>&1 || true; chmod 600 /tmp/elara-doctor-$TS.txt
grep -iE 'warn|error|fail|crit|finding|summary|ok' /tmp/elara-doctor-$TS.txt | head -30 | sed 's/^/  /' || true
echo "  full output: /tmp/elara-doctor-$TS.txt"

step "12 isolation proofs"
echo "  passwd: $(passwd -S $U | awk '{print $2}')  (L = locked, no password)"
echo "  shell: $(getent passwd $U | cut -d: -f7)"
if [ -e $EH/.ssh/authorized_keys ]; then echo "  FAIL: authorized_keys exists"; false; fi; echo "  no authorized_keys"
sshd -T -C user=$U,host=localhost,addr=127.0.0.1 | grep -i '^denyusers' | sed 's/^/  sshd: /'
(sudo -l -U $U 2>&1 || true) | tail -1 | sed 's/^/  sudo: /'
echo "  groups: $(id -nG $U)"
must_fail as_elara ls $LH
must_fail as_elara touch $POL/x
must_fail as_elara sh -c "echo 9999999999 > $POL/allow-installs-until"
must_fail as_elara touch $PW/x
must_fail as_elara touch "$PW/$(dirname $CHROME_REL)/x"

step "13 finalize"
trap - ERR HUP INT TERM   # first: without lingering, a rollback could not keep the admin's gateway running
loginctl disable-linger $L || echo "  WARN: could not turn off lingering for $L (harmless)"
echo; echo "DONE. The admin's old ~/.openclaw + ~/.cache/ms-playwright left intact (rollback). Backup: $B"
