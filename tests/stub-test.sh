#!/bin/bash
# stub-test.sh — run the generic scripts against FAKE commands and FAKE data. Needs macOS (the host scripts use
# stat -f, md5, pmset formats) plus bash, python3 and openssl. Touches nothing outside a temp folder:
# ssh, scp, lume, launchctl, pmset, pgrep, nc, lsof, ipconfig, getent, id (for the fake user), sudo and the
# notifiers (osascript, security, curl) are stubs that only write to log files in the temp folder.
# The VM name is fake and no real host is contacted.
#   bash tests/stub-test.sh            all suites
#   bash tests/stub-test.sh watchdog   one suite: watchdog deadman backup battery update keyset
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/elara-stub.XXXXXX"); [ -n "${KEEP_TMP:-}" ] || trap 'rm -rf "$T"' EXIT
B=$T/bin; mkdir -p "$B" "$T/state" "$T/logs" "$T/backups" "$T/rh" "$T/guesthome"
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  PASS $*"; }
no(){ FAIL=$((FAIL+1)); echo "  FAIL $*"; }
check(){ local d=$1; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
has(){ grep -q -- "$2" "$1" 2>/dev/null; }

# ---------- fake settings ----------
cat > "$T/elara.conf" <<EOF
ELARA_VM="stubvm-not-real"
ELARA_SSH_HOST="stub-guest.invalid"
LUME_BIN="$B/lume"
LUME_API_PORT="7777"
ELARA_VNC_PORT="59905"
WIFI_IF="en0"
ELARA_HOLD="$T/hold"
ELARA_STATE_DIR="$T/state"
ELARA_LOG_DIR="$T/logs"
ELARA_LIBEXEC="$T/libexec"
ELARA_BACKUP_DIR="$T/backups"
ELARA_BACKUP_KEY="$T/backup.key"
ELARA_BACKUP_KEEP="2"
ALERT_KEYCHAIN_ITEM="stub-alert"
ALERT_CHAT_ID="123"
HEARTBEAT_CRON_NAME="heartbeat"
HEARTBEAT_OVERDUE_MIN="420"
STALE_TRANSPORT_MIN="20"
KEY_EXPIRY=""
ELARA_ADMIN_USER="stubadmin"
ELARA_RUNTIME_USER="stubrt"
ELARA_GATEWAY_PORT="18789"
ELARA_POLICY_DIR="$T/policy"
ELARA_PLAYWRIGHT_DIR="$T/pw"
ELARA_GUEST_BACKUPS="$T/guestbk"
ELARA_UPDATE_PLUGINS=""
EOF
export ELARA_CONF=$T/elara.conf

# ---------- stubs ----------
mk(){ cat > "$B/$1"; chmod +x "$B/$1"; }
mk lume <<'EOF'
#!/bin/bash
echo "lume $*" >> "$STUBLOG"
case "$1" in
  ls)   echo "name os cpu mem disk display status"; echo "stubvm-not-real linux 2 3GB 14GB - ${FAKE_LUME_STATUS:-running}";;
  stop) exit 0;;
  run)  trap 'echo "lume run got INT" >> "$STUBLOG"; exit 0' INT
        echo "VNC server started: vnc://:${FAKE_VNC_PW:-pw}@127.0.0.1:59905"; echo "VNC again: vnc://:${FAKE_VNC_PW:-pw}@127.0.0.1:59905" >&2
        while :; do sleep 1; done;;
esac
EOF
mk ssh <<'EOF'
#!/bin/bash
args=(); while [ $# -gt 0 ]; do case "$1" in -o) shift 2;; -t|-q) shift;; *) args+=("$1"); shift;; esac; done
cmd="${args[*]:1}"
echo "ssh $cmd" >> "$STUBLOG"
[ "${FAKE_SSH_FAIL:-0}" = 1 ] && { echo "ssh: connect: Connection refused" >&2; exit 255; }
case "$cmd" in
  *"systemctl poweroff"*) [ "${FAKE_POWEROFF:-ok}" = ok ] && { rm -f "$WD_FAKE_VZ"; echo POWEROFF-OK; exit 0; }; echo "sudo: a password is required" >&2; exit 1;;
  *"is-active openclaw-gateway"*) echo "${FAKE_GW:-active}";;
  *"channels status"*) echo "- Telegram default: enabled, configured, ${FAKE_TG:-running, connected}, transport:${FAKE_TG_AGE:-1m} ago";;
  *"cron list"*) echo "id1 heartbeat cron 0 */6 * * * in 2h ${FAKE_HB_AGO:-30m} ago ok";;
  *"/proc/uptime"*) echo 99999;;
  *"/dev/tcp"*) echo "${FAKE_TCP:-CLOSED}";;
  *"bash -s -- "*) cat >/dev/null; case "${FAKE_BRAIN:-ok}" in ok) echo "ok;googleai/gemini;0;1200;";; fb) echo "ok;zai/glm;1;3000;";; *) echo "fail;?;0;;status=error";; esac;;
  *"-H bash -s"*) HOME="$FAKE_RH" bash -s;;
  *"md5sum ~/elara-update-guest.sh"*) if [ -n "${FAKE_MD5:-}" ]; then echo "$FAKE_MD5  x"; else echo "$(md5 -q "$FAKE_GUESTHOME/elara-update-guest.sh")  x"; fi;;
  *"elara-update-guest.sh 20"*) echo "[stub guest] $cmd"; exit "${FAKE_GUEST_RC:-0}";;
  *) exit 0;;
esac
EOF
mk scp <<'EOF'
#!/bin/bash
echo "scp $*" >> "$STUBLOG"; src=""; for a in "$@"; do case "$a" in -*) ;; *:*) dst=${a#*:};; *) src=$a;; esac; done
cp "$src" "$FAKE_GUESTHOME/$(basename "${dst:-$src}")"
EOF
mk launchctl <<'EOF'
#!/bin/bash
echo "launchctl $*" >> "$STUBLOG"
EOF
mk pmset <<'EOF'
#!/bin/bash
printf "Now drawing from '%s'\n -InternalBattery-0 (id=1)\t%s%%; discharging; 2:00 remaining present: true\n" "${FAKE_SRC:-AC Power}" "${FAKE_PCT:-80}"
EOF
mk pgrep <<'EOF'
#!/bin/bash
exit 1
EOF
mk nc <<'EOF'
#!/bin/bash
exit 0
EOF
mk lsof <<'EOF'
#!/bin/bash
echo "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME"; echo "lume 1 u 9u IPv4 0 0t0 TCP *:${FAKE_VNC_LISTEN:-59905} (LISTEN)"
EOF
mk ipconfig <<'EOF'
#!/bin/bash
echo 192.0.2.10
EOF
mk getent <<'EOF'
#!/bin/bash
echo "$2:x:1001:1001::$FAKE_RH:/bin/sh"
EOF
mk id <<'EOF'
#!/bin/bash
[ "${1:-}" = -u ] && [ -n "${2:-}" ] && { echo 1001; exit 0; }
exec /usr/bin/id "$@"
EOF
mk sudo <<'EOF'
#!/bin/bash
echo "sudo $*" >> "$STUBLOG"
while [ $# -gt 0 ] && [ "$1" != env ]; do shift; done
exec "$@"
EOF
mk fake-osascript <<'EOF'
#!/bin/bash
echo "MAC: ${*: -2}" >> "$NOTIFYLOG"
EOF
mk fake-security <<'EOF'
#!/bin/bash
echo "stub-token-value"
EOF
mk fake-curl <<'EOF'
#!/bin/bash
grep -o 'text=.*' | sed 's/^text=/TG: /; s/"$//' >> "$NOTIFYLOG"
EOF
mk fake-socketfilterfw <<'EOF'
#!/bin/bash
case "$1" in --getglobalstate) echo "Firewall is enabled. (State = ${FAKE_FW_STATE:-1})";; --getstealthmode) echo "Firewall stealth mode is ${FAKE_STEALTH:-on}";; esac
EOF
mk fake-dm <<'EOF'
#!/bin/bash
echo "DM $*" >> "$NOTIFYLOG"
EOF
export PATH="$B:$PATH" STUBLOG=$T/stub.log NOTIFYLOG=$T/notify.log FAKE_RH=$T/rh FAKE_GUESTHOME=$T/guesthome
export DM_OSASCRIPT=$B/fake-osascript DM_SECURITY=$B/fake-security DM_CURL=$B/fake-curl FW_BIN=$B/fake-socketfilterfw
reset_logs(){ : > "$STUBLOG"; : > "$NOTIFYLOG"; }
want(){ [ "${ONLY:-all}" = all ] || [ "$ONLY" = "$1" ]; }
ONLY=${1:-all}

# ======================================================================================================
if want watchdog; then echo "== watchdog"
# Job control on: a non-interactive shell would start background jobs with SIGINT ignored, which launchd does not do.
set -m
W=$REPO/scripts/host/elara-vm-watchdog.sh; export WD_FAKE_VZ=$T/vz WD_GRACE=2 WD_EVERY=1 WD_NC=$B/nc WD_SSH=$B/ssh
wd_wait(){ local i; for i in $(seq 1 "$2"); do has "$T/wd.log" "$1" && return 0; sleep 1; done; return 1; }
# W1 clean stop on TERM
reset_logs; touch "$WD_FAKE_VZ"; FAKE_VNC_PW=SeCrEtPw123 bash "$W" > "$T/wd.log" 2>&1 & p=$!
check "W1 starts lume run on the fixed VNC port" wd_wait "VNC port: 59905 fixed" 30
kill -TERM "$p"; wait "$p"; rc=$?
check "W1 TERM -> guest powered off over ssh first" has "$T/wd.log" "clean stop: guest powered off"
check "W1 then lume run stopped with SIGINT" has "$STUBLOG" "lume run got INT"
check "W1 exits 0 after a clean stop" [ "$rc" = 0 ]
check "W1 VNC password redacted in the log" bash -c "grep -q '<redacted>' '$T/wd.log' && ! grep -q SeCrEtPw123 '$T/wd.log'"
# W2 dead VM -> one recovery, logged, exit 1
reset_logs; rm -f "$T/state/vm-last-recovery" "$T/state/vm-recoveries.log"; touch "$WD_FAKE_VZ"
bash "$W" > "$T/wd.log" 2>&1 & p=$!; wd_wait "lume run pid" 30; sleep 3; rm -f "$WD_FAKE_VZ"
for _ in $(seq 1 20); do kill -0 "$p" 2>/dev/null || break; sleep 1; done; wait "$p"; rc=$?
check "W2 missing VM process -> RECOVERY logged" has "$T/state/vm-recoveries.log" "RECOVERY vm=stubvm-not-real"
check "W2 exits 1 so launchd relaunches" [ "$rc" = 1 ]
# W3 a second loss within 10 min -> recovery suppressed
touch "$WD_FAKE_VZ"; bash "$W" > "$T/wd.log" 2>&1 & p=$!; wd_wait "lume run pid" 30; sleep 3; rm -f "$WD_FAKE_VZ"
check "W3 second recovery within 10 min suppressed" wd_wait "auto-recovery suppressed" 15
kill -TERM "$p"; wait "$p"
# W4 guest sudo refused -> hard stop fallback
reset_logs; touch "$WD_FAKE_VZ"; FAKE_POWEROFF=fail bash "$W" > "$T/wd.log" 2>&1 & p=$!; wd_wait "lume run pid" 30
kill -TERM "$p"; wait "$p"
check "W4 ssh/sudo refused -> falls back to hard stop" has "$T/wd.log" "falling back to hard stop"
# W5 hold file -> lume run never started
reset_logs; touch "$T/hold"; bash "$W" > "$T/wd.log" 2>&1 & p=$!; sleep 4
check "W5 hold file keeps the VM down" bash -c "! grep -q 'lume run' '$STUBLOG'"
kill -TERM "$p"; wait "$p"; rm -f "$T/hold"
unset WD_FAKE_VZ WD_GRACE WD_EVERY WD_NC WD_SSH
set +m
fi

# ======================================================================================================
if want deadman; then echo "== dead man's switch"
D=$REPO/scripts/host/elara-deadman.sh; rm -rf "$T/state"; mkdir -p "$T/state"
reset_logs; bash "$D" > "$T/dm.log" 2>&1
check "D1 healthy: no alert sent" bash -c "! grep -q ALERT '$NOTIFYLOG'"
check "D1 healthy: brain check ok, model logged" has "$T/dm.log" "brain ok model=googleai/gemini"
check "D1 the alert token never appears in any log" bash -c "! grep -rq stub-token-value '$T/dm.log' '$NOTIFYLOG' '$STUBLOG'"
reset_logs; FAKE_GW=inactive bash "$D" > "$T/dm.log" 2>&1
check "D2 gateway down -> Telegram + Mac alert" bash -c "grep -q 'TG: Elara ALERT \[gateway_down\]' '$NOTIFYLOG' && grep -q 'MAC: Elara ALERT: gateway_down' '$NOTIFYLOG'"
reset_logs; FAKE_GW=inactive bash "$D" > /dev/null 2>&1
check "D2 same failure again -> throttled (no second alert)" bash -c "! grep -q gateway_down '$NOTIFYLOG'"
reset_logs; bash "$D" > /dev/null 2>&1
check "D2 back to healthy -> one recovered notice" has "$NOTIFYLOG" "Elara recovered \[gateway_down\]"
reset_logs; FAKE_TG="stopped" bash "$D" > /dev/null 2>&1
check "D3 Telegram not connected -> alert" has "$NOTIFYLOG" "telegram_stale"
reset_logs; FAKE_HB_AGO=9h bash "$D" > /dev/null 2>&1
check "D4 heartbeat 9 h old -> missed-jobs alert" has "$NOTIFYLOG" "heartbeat_overdue"
reset_logs; rm -f "$T/state/brain_last"; FAKE_BRAIN=fb bash "$D" --brain-now > /dev/null 2>&1
check "D5 fallback answered -> brain_fallback warning" has "$NOTIFYLOG" "brain_fallback"
reset_logs; FAKE_BRAIN=fail bash "$D" --brain-now > /dev/null 2>&1
check "D5 no valid reply -> brain_fail alert" has "$NOTIFYLOG" "brain_fail"
reset_logs; FAKE_TCP=OPEN bash "$D" --fw-now > /dev/null 2>&1
check "D6 VNC port reachable from the VM -> firewall alert" has "$NOTIFYLOG" "reachable on the Mac"
rm -f "$T/state/vnc_probe_open" "$T/state/alert_mac_firewall"
reset_logs; FAKE_VNC_LISTEN=61234 bash "$D" --fw-now > /dev/null 2>&1
check "D6 lume on a random VNC port -> alert" has "$NOTIFYLOG" "random VNC port 61234"
rm -f "$T/state/alert_mac_firewall"
reset_logs; FAKE_LUME_STATUS=stopped bash "$D" > /dev/null 2>&1
check "D7 VM not running -> vm_down alert" has "$NOTIFYLOG" "vm_down"
reset_logs; touch "$T/hold.battery"; bash "$D" > "$T/dm.log" 2>&1; rm -f "$T/hold.battery"
check "D8 battery pause -> VM checks skipped, no alert" bash -c "grep -q 'paused for low battery' '$T/dm.log' && ! grep -q ALERT '$NOTIFYLOG'"
reset_logs; KEY_EXPIRY="stubkey:$(date -v+5d +%F)" bash -c "sed -i '' 's/^KEY_EXPIRY=.*/KEY_EXPIRY=\"stubkey:$(date -v+5d +%F)\"/' '$ELARA_CONF'; bash '$D' > /dev/null 2>&1"
check "D9 key expiring in 5 days -> reminder" has "$NOTIFYLOG" "expires on"
sed -i '' 's/^KEY_EXPIRY=.*/KEY_EXPIRY=""/' "$ELARA_CONF"
reset_logs; bash "$D" --notify "hello stub" > /dev/null 2>&1
check "D10 --notify -> both paths" bash -c "grep -q 'MAC: Elara hello stub' '$NOTIFYLOG' && grep -q 'TG: hello stub' '$NOTIFYLOG'"
fi

# ======================================================================================================
if want backup; then echo "== backup + restore"
K=$REPO/scripts/host/elara-backup.sh; export BK_DM=$B/fake-dm
rm -rf "$T/rh/.openclaw"; mkdir -p "$T/rh/.openclaw/workspace" "$T/rh/.openclaw/browser" "$T/rh/.openclaw/tmp" "$T/rh/.openclaw/agents"
echo '{"stub":true}' > "$T/rh/.openclaw/openclaw.json"; echo "# rules" > "$T/rh/.openclaw/workspace/AGENTS.md"
echo big > "$T/rh/.openclaw/browser/cache.bin"; echo lock > "$T/rh/.openclaw/tmp/x.lock"
python3 -c 'import sqlite3,sys;d=sqlite3.connect(sys.argv[1]);d.execute("create table t(x)");d.execute("insert into t values (42)");d.commit()' "$T/rh/.openclaw/agents/a.sqlite"
reset_logs; rm -f "$T/backups"/*; bash "$K" > "$T/bk.log" 2>&1; rc=$?
f=$(ls "$T/backups"/elara-*.enc 2>/dev/null | head -1)
check "B1 backup rc 0, encrypted file + checksum written" bash -c "[ $rc = 0 ] && [ -s '$f' ] && [ -s '$f.sha256' ]"
check "B1 file is OpenSSL-encrypted (Salted__ header)" bash -c "head -c 8 '$f' | grep -q Salted__"
check "B1 key file created with mode 600" bash -c "[ \"\$(stat -f %Lp '$T/backup.key')\" = 600 ]"
mkdir -p "$T/x"; openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass fd:3 3<"$T/backup.key" -in "$f" | tar -xzf - -C "$T/x"
check "B1 browser/ and tmp/ excluded, data included" bash -c "[ ! -e '$T/x/browser' ] && [ ! -e '$T/x/tmp' ] && [ -s '$T/x/openclaw.json' ]"
check "B1 SQLite snapshot readable (value 42)" bash -c "[ \"\$(python3 -c 'import sqlite3,sys;print(sqlite3.connect(sys.argv[1]).execute(\"select x from t\").fetchone()[0])' '$T/x/agents/a.sqlite')\" = 42 ]"
reset_logs; bash "$K" --test > "$T/bk.log" 2>&1; rc=$?
check "B2 restore test OK" bash -c "[ $rc = 0 ] && grep -q 'restore test OK' '$T/bk.log'"
cp "$f.sha256" "$T/sha.bak"; echo "0000  $(basename "$f")" > "$f.sha256"
reset_logs; bash "$K" --test > "$T/bk.log" 2>&1; rc=$?; cp "$T/sha.bak" "$f.sha256"
check "B3 bad checksum -> restore test fails and notifies" bash -c "[ $rc = 1 ] && grep -q 'checksum mismatch' '$NOTIFYLOG'"
reset_logs; FAKE_SSH_FAIL=1 bash "$K" > "$T/bk.log" 2>&1; rc=$?
check "B4 guest unreachable -> rc 1, notifies, no partial file left" bash -c "[ $rc = 1 ] && grep -q 'backup FAILED' '$NOTIFYLOG' && ! ls '$T/backups'/*.part >/dev/null 2>&1"
for d in 202601010101 202601020101; do n="$T/backups/elara-${d:0:8}-${d:8:4}.tar.gz.enc"; cp "$f" "$n"; touch -t "$d" "$n"; echo x > "$n.sha256"; done
sleep 61; bash "$K" > /dev/null 2>&1
check "B5 keeps only ELARA_BACKUP_KEEP=2 copies" bash -c "[ \$(ls '$T/backups'/elara-*.enc | wc -l) -eq 2 ] && [ ! -e '$T/backups/elara-20260101-0101.tar.gz.enc' ]"
touch "$T/hold.battery"; reset_logs; bash "$K" > "$T/bk.log" 2>&1; rm -f "$T/hold.battery"
check "B6 battery pause -> backup skipped" bash -c "grep -q 'low battery; skip' '$T/bk.log' && ! grep -q 'bash -s' '$STUBLOG'"
unset BK_DM
fi

# ======================================================================================================
if want battery; then echo "== battery guard"
G=$REPO/scripts/host/elara-battery-guard.sh; export BG_DM=$B/fake-dm; rm -f "$T/hold.battery"
reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=50 bash "$G"
check "G1 50% on battery -> nothing" bash -c "[ ! -e '$T/hold.battery' ] && [ ! -s '$STUBLOG' ]"
reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=9 bash "$G" > /dev/null
check "G2 9% on battery -> hold file, clean stop requested, notice" bash -c "[ -e '$T/hold.battery' ] && grep -q 'launchctl kill TERM gui/.*/ai.elara.vm' '$STUBLOG' && grep -q 'paused: low battery' '$NOTIFYLOG'"
reset_logs; FAKE_SRC="AC Power" FAKE_PCT=12 bash "$G"
check "G3 AC at 12% -> still paused" [ -e "$T/hold.battery" ]
reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=20 bash "$G"
check "G4 battery at 20% -> still paused" [ -e "$T/hold.battery" ]
reset_logs; FAKE_SRC="AC Power" FAKE_PCT=15 bash "$G" > /dev/null
check "G5 AC at 15% -> resumed" bash -c "[ ! -e '$T/hold.battery' ] && grep -q 'Elara back' '$NOTIFYLOG'"
echo x > "$T/hold.battery"; reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=30 bash "$G" > /dev/null
check "G6 battery at 30% (charged while off) -> resumed" [ ! -e "$T/hold.battery" ]
echo x > "$T/hold"; reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=9 bash "$G" > /dev/null
check "G7 never touches the maintenance hold file" [ -e "$T/hold" ]
rm -f "$T/hold" "$T/hold.battery"; unset BG_DM
fi

# ======================================================================================================
if want update; then echo "== update (host driver, guest side stubbed)"
U=$REPO/scripts/host/elara-update.sh; export UPD_DM=$B/fake-dm
reset_logs; bash "$U" 2026.1 > "$T/up.log" 2>&1; rc=$?
check "U1 bad version format -> rc 2, nothing done" bash -c "[ $rc = 2 ] && [ ! -s '$STUBLOG' ]"
reset_logs; echo 2026.12.99 | bash "$U" 2026.12.17 > "$T/up.log" 2>&1; rc=$?
check "U2 retyped version differs -> not confirmed, nothing done" bash -c "[ $rc = 1 ] && grep -q 'not confirmed' '$T/up.log' && [ ! -s '$STUBLOG' ]"
reset_logs; echo 2026.12.17 | DRY=1 bash "$U" 2026.12.17 > "$T/up.log" 2>&1; rc=$?
check "U3 DRY run: dead man paused and re-enabled as [dry] steps" bash -c "grep -q '\[dry\] launchctl bootout gui/.*/ai.elara.deadman' '$T/up.log' && grep -q '\[dry\] launchctl bootstrap gui/.*/ai.elara.deadman.plist' '$T/up.log'"
check "U3 guest script copied and md5-verified" bash -c "grep -q 'md5 Mac' '$T/up.log' && ! grep -q MISMATCH '$T/up.log'"
check "U3 guest dry run called, rc 0 reported" bash -c "grep -q 'DRY=1 .*elara-update-guest.sh 2026.12.17' '$STUBLOG' && grep -q 'exit code: 0' '$T/up.log' && [ $rc = 0 ]"
check "U3 brain check after the run" has "$NOTIFYLOG" "DM --brain-now"
check "U3 no real launchctl change in DRY mode" bash -c "! grep -q '^launchctl' '$STUBLOG'"
reset_logs; echo 2026.12.17 | FAKE_MD5=deadbeef bash "$U" 2026.12.17 > "$T/up.log" 2>&1; rc=$?
check "U4 md5 mismatch -> abort rc 1" bash -c "[ $rc = 1 ] && grep -q 'md5 MISMATCH' '$T/up.log'"
check "U4 dead man re-enabled even after the abort" has "$STUBLOG" "launchctl bootstrap gui/.*/ai.elara.deadman.plist"
reset_logs; echo 2026.12.17 | FAKE_GUEST_RC=1 bash "$U" 2026.12.17 > "$T/up.log" 2>&1; rc=$?
check "U5 guest script fails -> rc 1 reported, dead man re-enabled" bash -c "[ $rc = 1 ] && grep -q 'exit code: 1' '$T/up.log' && grep -q 'launchctl bootstrap gui/.*/ai.elara.deadman.plist' '$STUBLOG'"
unset UPD_DM
fi

# ======================================================================================================
if want keyset; then echo "== key-set (helper with fake HTTP and fake activation)"
S=$REPO/scripts/guest/elara-key-set.sh
mkdir -p "$T/rh/.local/libexec" "$T/rh/.config/openclaw-secrets"; cp "$REPO/scripts/guest/elara-secrets.py" "$T/rh/.local/libexec/"
SF=$T/rh/.config/openclaw-secrets/secrets.json
cat > "$SF" <<'EOF'
{"gateway":{"token":"fake-gateway-token-0001"},"telegram":{"botToken":"111111:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"},"tavily":{"apiKey":"fake-tv-OLD-0000001"},"providers":{"googleai":"fake-go-OLD-0000001","nvidia":"fake-nv-OLD-0000001","zai":"OLDOLDOLDOLDOLD.zai","groq":"fake-gq-OLD-0000001"}}
EOF
chmod 600 "$SF"; export ES_SECRETS=$SF ES_RB=$T/rh/.config/openclaw-secrets ES_FAKE_ACTIVATE=ok ES_RETRY_WAIT=0
val(){ python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(d[sys.argv[2]][sys.argv[3]])' "$SF" "$1" "$2"; }
bash "$S" bogus > "$T/ks.log" 2>&1; check "K1 unknown name -> rc 2" [ $? = 2 ]
printf 'fake-tv-NEW-0000002' | ES_FAKE_HTTP=200 bash "$S" tavily > "$T/ks.log" 2>&1; rc=$?
check "K2 accepted key -> rc 0, stored, says revoke old" bash -c "[ $rc = 0 ] && [ \"\$(python3 -c 'import json;print(json.load(open(\"$SF\"))[\"tavily\"][\"apiKey\"])')\" = fake-tv-NEW-0000002 ] && grep -q 'revoke the OLD key' '$T/ks.log'"
check "K2 new key never printed" bash -c "! grep -q NEW-0000002 '$T/ks.log'"
check "K2 rotation recorded (name + time only)" bash -c "grep -q ' tavily stored' '$ES_RB/rotated.log' && ! grep -q NEW-0000002 '$ES_RB/rotated.log'"
check "K2 secrets file still 600, single link" bash -c "[ \"\$(stat -f '%Lp %l' '$SF')\" = '600 1' ]"
printf 'fake-gq-REJ-0000002' | ES_FAKE_HTTP=401 bash "$S" groq > "$T/ks.log" 2>&1; rc=$?
check "K3 rejected key -> rc 1, old key kept" bash -c "[ $rc = 1 ] && [ \"\$(python3 -c 'import json;print(json.load(open(\"$SF\"))[\"providers\"][\"groq\"])')\" = fake-gq-OLD-0000001 ]"
printf 'OLDOLDOLDOLDOLD.zaiXX' | ES_FAKE_HTTP=429 bash "$S" zai > "$T/ks.log" 2>&1; rc=$?
check "K4 provider busy (429) -> rc 3 UNKNOWN, do not revoke" bash -c "[ $rc = 3 ] && grep -q 'do NOT revoke' '$T/ks.log'"
printf '222222:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB' | ES_FAKE_HTTP=200 bash "$S" telegram > "$T/ks.log" 2>&1; rc=$?
check "K5 token from a different bot -> refused, unchanged" bash -c "[ $rc = 1 ] && grep -q 'DIFFERENT bot' '$T/ks.log'"
old=$(val gateway token); ES_FAKE_HTTP=200 bash "$S" gateway > "$T/ks.log" 2>&1; rc=$?
check "K6 gateway token generated and changed" bash -c "[ $rc = 0 ] && [ \"\$(python3 -c 'import json;print(json.load(open(\"$SF\"))[\"gateway\"][\"token\"])')\" != '$old' ]"
printf '' | bash "$S" nvidia > "$T/ks.log" 2>&1; rc=$?
check "K7 empty input -> rc 1, nothing changed" bash -c "[ $rc = 1 ] && grep -q 'nothing changed' '$T/ks.log'"
printf 'fake-tv-FAIL-000003' | ES_FAKE_HTTP=200 ES_FAKE_ACTIVATE=fail bash "$S" tavily > "$T/ks.log" 2>&1; rc=$?
check "K8 fails after loading -> old key restored" bash -c "[ $rc = 1 ] && [ \"\$(python3 -c 'import json;print(json.load(open(\"$SF\"))[\"tavily\"][\"apiKey\"])')\" = fake-tv-NEW-0000002 ]"
unset ES_SECRETS ES_RB ES_FAKE_ACTIVATE ES_RETRY_WAIT
fi

echo; echo "stub tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
