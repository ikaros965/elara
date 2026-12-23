#!/usr/bin/env bash
# harden-runtime-user.sh — move a working OpenClaw gateway from the guest admin user to a dedicated runtime user
# (no sudo, no password, no login shell, SSH denied). Run once, after OpenClaw works as the admin user:
#   ssh -t <guest> 'sudo bash ~/harden-runtime-user.sh'
# - Settings: /etc/elara/elara.conf (ELARA_ADMIN_USER, ELARA_RUNTIME_USER, ELARA_POLICY_DIR, ELARA_PLAYWRIGHT_DIR).
# - Needs openclaw-install-policy next to this script.
# - Prints no secrets. Keys move only by file copy (cp -a). Nothing is echoed from openclaw.json.
# - The admin's ~/.openclaw and ~/.cache/ms-playwright are COPIED, not moved => instant rollback source.
# - Any error after cutover => auto-rollback (runtime unit stopped, admin unit restarted).
# Testing: the ORIGINAL ran once on the author's guest (Ubuntu 24.04 arm64). THIS generic version is syntax-checked only.
set -Eeuo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
cd /

# shellcheck disable=SC1090,SC1091
. "${ELARA_CONF:-/etc/elara/elara.conf}" || { echo "missing ${ELARA_CONF:-/etc/elara/elara.conf}"; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
U=$ELARA_RUNTIME_USER; L=$ELARA_ADMIN_USER; LH=$(getent passwd "$L" | cut -d: -f6); EH=/home/$U
LUID=$(id -u "$L"); TS=$(date +%Y%m%d-%H%M)
POL=$ELARA_POLICY_DIR; PW=$ELARA_PLAYWRIGHT_DIR; UNIT=openclaw-gateway.service; PORT=$ELARA_GATEWAY_PORT
CHROME_REL=$(cd "$LH/.cache/ms-playwright" 2>/dev/null && ls -d chromium_headless_shell-*/chrome-headless-shell-linux-arm64/chrome-headless-shell 2>/dev/null | sort -V | tail -1)
CUTOVER=0; CUR=preflight

step(){ CUR="$*"; echo; echo "== $*"; }
as_admin(){ runuser -u $L -- env HOME=$LH XDG_RUNTIME_DIR=/run/user/$LUID "$@"; }
as_elara(){ runuser -u $U -- env HOME=$EH XDG_RUNTIME_DIR=/run/user/"$(id -u "$U")" PATH=/usr/local/bin:/usr/bin:/bin "$@"; }
must_fail(){ if "$@" >/dev/null 2>&1; then echo "  FAIL (allowed): $*"; exit 1; else echo "  ok (denied): $*"; fi; }
rollback(){
  echo "!! FAILED at: $CUR"
  if [ "$CUTOVER" = 1 ]; then
    echo "!! rolling back to the admin user's gateway"
    as_elara systemctl --user disable --now $UNIT >/dev/null 2>&1 || true
    as_admin systemctl --user enable --now $UNIT && echo "!! admin gateway running again (rollback OK)"
  fi
}
trap rollback ERR

step "1 preflight"
! getent passwd $U >/dev/null || { echo "user $U already exists — stop"; exit 1; }
as_admin systemctl --user is-active --quiet $UNIT
[ -n "$CHROME_REL" ] && test -x "$LH/.cache/ms-playwright/$CHROME_REL"
test -f "$HERE/openclaw-install-policy"
echo "  ok"

step "2 backup (admin-owned, 600)"
B=$LH/elara-move-backup-$TS.tgz
tar -czf "$B" -C "$LH" .openclaw .config/systemd/user/$UNIT
chown $L:$L "$B"; chmod 600 "$B"; echo "  $B"

step "3 create user $U (no password, nologin shell, no sudo groups)"
useradd --create-home --home-dir $EH --shell /usr/sbin/nologin --user-group $U
passwd -l $U >/dev/null
chmod 750 $EH

step "4 sudoers rule + sshd deny"
echo "$L ALL=($U) NOPASSWD: ALL" > /etc/sudoers.d/admin-as-runtime
echo "$L ALL=(root) NOPASSWD: /usr/bin/systemctl poweroff" > /etc/sudoers.d/admin-poweroff   # watchdog clean stop
chmod 440 /etc/sudoers.d/admin-as-runtime /etc/sudoers.d/admin-poweroff
visudo -cf /etc/sudoers.d/admin-as-runtime; visudo -cf /etc/sudoers.d/admin-poweroff
echo "DenyUsers $U" > /etc/ssh/sshd_config.d/90-deny-runtime-user.conf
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
if [ -e $EH/.ssh/authorized_keys ]; then echo "  FAIL: authorized_keys exists"; exit 1; fi; echo "  no authorized_keys"
sshd -T -C user=$U,host=localhost,addr=127.0.0.1 | grep -i '^denyusers' | sed 's/^/  sshd: /'
(sudo -l -U $U 2>&1 || true) | tail -1 | sed 's/^/  sudo: /'
echo "  groups: $(id -nG $U)"
must_fail as_elara ls $LH
must_fail as_elara touch $POL/x
must_fail as_elara sh -c "echo 9999999999 > $POL/allow-installs-until"
must_fail as_elara touch $PW/x
must_fail as_elara touch "$PW/$(dirname $CHROME_REL)/x"

step "13 finalize"
loginctl disable-linger $L
trap - ERR
echo; echo "DONE. The admin's old ~/.openclaw + ~/.cache/ms-playwright left intact (rollback). Backup: $B"
