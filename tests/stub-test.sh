#!/bin/bash
# stub-test.sh — run the generic scripts against FAKE commands and FAKE data. Needs macOS (the host scripts use
# stat -f, md5, pmset formats) plus bash, python3 and openssl. Touches nothing outside a temp folder:
# ssh, scp, lume, launchctl, pmset, pgrep, nc, lsof, ipconfig, getent, sysctl, id (for the fake user), sudo and the
# notifiers (osascript, security, curl) are stubs that only write to log files in the temp folder.
# The VM name is fake and no real host is contacted.
#   bash tests/stub-test.sh            all suites
#   bash tests/stub-test.sh watchdog   one suite: watchdog deadman backup battery update launchd keyset pf docs
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/elara-stub.XXXXXX"); [ -n "${KEEP_TMP:-}" ] || trap 'rm -rf "$T"' EXIT
B=$T/bin; mkdir -p "$B" "$T/state" "$T/logs" "$T/backups" "$T/rh" "$T/guesthome"
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  PASS $*"; }
no(){ FAIL=$((FAIL+1)); echo "  FAIL $*"; why; }
why(){ # the newest output file is the one of the script that was just tested
  local f; f=$(ls -t "$T"/*.log "$T"/*/out 2>/dev/null | grep -vE '/(stub|notify)\.log$' | head -1); [ -s "$f" ] || return 0
  echo "    last lines of the script's output:"; tail -n 15 "$f" | tr -d '\r' | sed 's/^/    | /'; }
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
  ls)   [ -z "${FAKE_LUME_HANG:-}" ] || exec /bin/sleep 20
        echo "name os cpu mem disk display status"; echo "stubvm-not-real linux 2 3GB 14GB - ${FAKE_LUME_STATUS:-running}";;
  stop) exit 0;;
  run)  trap 'echo "lume run got INT" >> "$STUBLOG"; exit 0' INT
        echo "VNC server started: vnc://:${FAKE_VNC_PW:-pw}@127.0.0.1:59905"; echo "VNC again: vnc://:${FAKE_VNC_PW:-pw}@127.0.0.1:59905" >&2
        while :; do sleep 1; done;;
esac
EOF
mk ssh <<'EOF'
#!/bin/bash
echo "$*" >> "$(dirname "$STUBLOG")/sshargs"
args=(); while [ $# -gt 0 ]; do case "$1" in -o) shift 2;; -t|-q) shift;; *) args+=("$1"); shift;; esac; done
cmd="${args[*]:1}"
echo "ssh $cmd" >> "$STUBLOG"
[ -z "${FAKE_STALL:-}" ] || case "$cmd" in *"$FAKE_STALL"*) exec /bin/sleep 40;; esac   # starts, never returns
[ "${FAKE_SSH_FAIL:-0}" = 1 ] && { echo "ssh: connect: Connection refused" >&2; exit 255; }
case "$cmd" in
  *"systemctl poweroff"*) [ "${FAKE_POWEROFF:-ok}" = ok ] && { rm -f "$WD_FAKE_VZ"; echo POWEROFF-OK; exit 0; }; echo "sudo: a password is required" >&2; exit 1;;
  *"is-active openclaw-gateway"*) echo "${FAKE_GW:-active}";;
  *"channels status"*) echo "- Telegram default: enabled, configured, ${FAKE_TG:-running, connected}, transport:${FAKE_TG_AGE:-just now}, mode:polling";;
  *"cron list"*) [ "${FAKE_HB_ROW:-}" = none ] || echo "${FAKE_HB_ROW:-id1 heartbeat cron 0 */6 * * * in 2h ${FAKE_HB_AGO:-30m ago} ok}";;
  *"/proc/uptime"*) echo 99999;;
  *"/dev/tcp"*) [ "${FAKE_TCP:-}" != none ] || exit 255; echo "${FAKE_TCP:-CLOSED}";;
  *"bash -s -- "*) cat >/dev/null; case "${FAKE_BRAIN:-ok}" in ok) echo "ok;googleai/gemini;0;1200;";; fb) echo "ok;zai/glm;1;3000;";; *) echo "fail;?;0;;status=error";; esac;;
  *"bash -s"*) HOME="$FAKE_RH" bash -s;;
  *"md5sum ~/elara-update-guest.sh"*) if [ -n "${FAKE_MD5:-}" ]; then echo "$FAKE_MD5  x"; else echo "$(md5 -q "$FAKE_GUESTHOME/elara-update-guest.sh")  x"; fi;;
  *"elara-update-guest.sh 20"*) sleep "${FAKE_SLOW:-0}"; echo "[stub guest] $cmd"; exit "${FAKE_GUEST_RC:-0}";;
  *elara-update.lock*) n=$(cat "$T_LOCK" 2>/dev/null || echo 0); [ "$n" = 0 ] && { echo "guest finished" >> "$NOTIFYLOG"; exit 0; }; echo $((n-1)) > "$T_LOCK"; exit 1;;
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
case "${FAKE_LSOF:-}" in noports) exit 1;; broken) echo "lsof: can't run" >&2; exit 1;; esac
echo "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME"; [ -z "${FAKE_API_OPEN:-}" ] || echo "lume 1 u 9u IPv4 0 0t0 TCP *:7777 (LISTEN)"; echo "lume 1 u 9u IPv4 0 0t0 TCP *:${FAKE_VNC_LISTEN:-59905} (LISTEN)"
EOF
mk sysctl <<'EOF'
#!/bin/bash
echo "{ sec = 1000000000, usec = 0 }"   # kern.boottime: long ago, however fresh the real Mac is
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
# Strict like the real curl -K parser: every line must be  key = "value"  with \ and " escaped, else exit 26, nothing sent.
mk fake-curl <<'EOF'
#!/bin/bash
cfg=$(cat); if grep -qvE '^[a-z-]+ = "([^"\\]|\\.)*"$' <<< "$cfg"; then echo "curl: config rejected (26)" >> "$STUBLOG"; exit 26; fi
grep -o 'text=.*' <<< "$cfg" | sed 's/^text=/TG: /; s/"$//' >> "$NOTIFYLOG"
EOF
mk fake-socketfilterfw <<'EOF'
#!/bin/bash
case "$1" in --getglobalstate) echo "Firewall is enabled. (State = ${FAKE_FW_STATE:-1})";; --getstealthmode) echo "Firewall stealth mode is ${FAKE_STEALTH:-on}";; esac
EOF
mk fake-dm <<'EOF'
#!/bin/bash
echo "DM $*" >> "$NOTIFYLOG"
EOF
# The same without the executable bit: a fresh clone may have the host scripts as 644.
cp "$B/fake-dm" "$B/fake-dm-644"; chmod 644 "$B/fake-dm-644"
export PATH="$B:$PATH" STUBLOG=$T/stub.log NOTIFYLOG=$T/notify.log FAKE_RH=$T/rh FAKE_GUESTHOME=$T/guesthome
export DM_OSASCRIPT=$B/fake-osascript DM_SECURITY=$B/fake-security DM_CURL=$B/fake-curl FW_BIN=$B/fake-socketfilterfw
# The real ssh against a server that accepts the connection and never says a word.
mkdir -p "$T/mute"
mute_on(){ python3 -c 'import socket,sys,time
s=socket.socket(); s.bind(("127.0.0.1",0)); s.listen(50); open(sys.argv[1],"w").write(str(s.getsockname()[1])); time.sleep(100)' "$T/mute/port" & MUTE=$!
  while [ ! -s "$T/mute/port" ]; do sleep 0.2; done
  printf 'Host *\n  HostName 127.0.0.1\n  Port %s\n  UserKnownHostsFile /dev/null\n  IdentityFile /dev/null\n' "$(cat "$T/mute/port")" > "$T/mute/cfg"
  printf '#!/bin/bash\nexec /usr/bin/ssh -F %s "$@"\n' "$T/mute/cfg" > "$T/mute/ssh"; chmod +x "$T/mute/ssh"; }
mute_off(){ kill "$MUTE" 2>/dev/null; wait "$MUTE" 2>/dev/null; rm -f "$T/mute/port"; }
reset_logs(){ : > "$STUBLOG"; : > "$NOTIFYLOG"; }
want(){ [ "${ONLY:-all}" = all ] || [ "$ONLY" = "$1" ]; }
ONLY=${1:-all}

# ======================================================================================================
if want watchdog; then echo "== watchdog"
# Job control on: a non-interactive shell would start background jobs with SIGINT ignored, which launchd does not do.
set -m
W=$REPO/scripts/host/elara-vm-watchdog.sh; export WD_FAKE_VZ=$T/vz WD_GRACE=2 WD_EVERY=1 WD_NC=$B/nc WD_SSH=$B/ssh WD_LSOF=/usr/bin/false   # no real port is busy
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
unset WD_FAKE_VZ WD_GRACE WD_EVERY WD_NC WD_SSH WD_LSOF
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
reset_logs; FAKE_GW=inactive bash "$D" > "$T/run.log" 2>&1
check "D2 same failure again -> throttled (no second alert)" bash -c "! grep -q gateway_down '$NOTIFYLOG'"
reset_logs; bash "$D" > "$T/run.log" 2>&1
check "D2 back to healthy -> one recovered notice" has "$NOTIFYLOG" "Elara recovered \[gateway_down\]"
reset_logs; FAKE_TG="stopped" bash "$D" > "$T/run.log" 2>&1
check "D3 Telegram not connected -> alert" has "$NOTIFYLOG" "telegram_stale"
for st in "running, disconnected" "running, not connected"; do   # both contain the word "connected"
  rm -f "$T/state/alert_telegram_stale"; reset_logs; FAKE_TG=$st bash "$D" > "$T/run.log" 2>&1
  check "D3 Telegram '$st' -> alert" has "$NOTIFYLOG" "ALERT \[telegram_stale\]"
  reset_logs; FAKE_TG=$st bash "$D" > "$T/run.log" 2>&1
  check "D3 still '$st' -> no false 'recovered'" bash -c "! grep -q recovered '$NOTIFYLOG'"
done
reset_logs; bash "$D" > "$T/run.log" 2>&1
check "D3 connected again -> recovered" has "$NOTIFYLOG" "recovered \[telegram_stale\]"
for a in "45m ago" "23h ago" "1d ago" "Dec 3"; do
  rm -f "$T/state/alert_telegram_stale"; reset_logs; FAKE_TG_AGE=$a bash "$D" > "$T/run.log" 2>&1
  check "D3 connected but transport age '$a' -> alert" has "$NOTIFYLOG" "ALERT \[telegram_stale\]"
done
rm -f "$T/state/alert_telegram_stale"
for a in "just now" "5m ago"; do reset_logs; FAKE_TG_AGE=$a bash "$D" > "$T/run.log" 2>&1
  check "D3 transport age '$a' -> no alert" bash -c "! grep -q ALERT '$NOTIFYLOG'"; done
reset_logs; FAKE_HB_AGO='9h ago' bash "$D" > "$T/run.log" 2>&1
check "D4 heartbeat 9 h old -> missed-jobs alert" has "$NOTIFYLOG" "heartbeat_overdue"
reset_logs; HB_RETRY_SEC=0 FAKE_HB_ROW=none bash "$D" > "$T/run.log" 2>&1
check "D4 heartbeat job gone from the list -> its own alert" has "$NOTIFYLOG" "ALERT \[heartbeat_unknown\]"
check "D4 ... and the overdue alert is NOT reported as recovered" bash -c "! grep -q 'recovered \[heartbeat_overdue\]' '$NOTIFYLOG'"
rm -f "$T/state/alert_heartbeat_unknown"; reset_logs; HB_RETRY_SEC=0 FAKE_HB_AGO="-" bash "$D" > "$T/run.log" 2>&1
check "D4 heartbeat never ran -> alert" has "$NOTIFYLOG" "ALERT \[heartbeat_unknown\]"
reset_logs; FAKE_HB_AGO="just now" bash "$D" > "$T/run.log" 2>&1
check "D4 heartbeat ran just now -> both recovered" bash -c "grep -q 'recovered \[heartbeat_unknown\]' '$NOTIFYLOG' && grep -q 'recovered \[heartbeat_overdue\]' '$NOTIFYLOG'"
reset_logs; rm -f "$T/state/brain_last"; FAKE_BRAIN=fb bash "$D" --brain-now > "$T/run.log" 2>&1
check "D5 fallback answered -> brain_fallback warning" has "$NOTIFYLOG" "brain_fallback"
reset_logs; FAKE_BRAIN=fail bash "$D" --brain-now > "$T/run.log" 2>&1
check "D5 no valid reply -> brain_fail alert" has "$NOTIFYLOG" "brain_fail"
reset_logs; FAKE_TCP=OPEN bash "$D" --fw-now > "$T/run.log" 2>&1
check "D6 VNC port reachable from the VM -> its own alert" has "$NOTIFYLOG" "ALERT \[vnc_open\].*reachable on the Mac"
rm -f "$T/state/vnc_probe_open" "$T/state"/alert_*
reset_logs; FAKE_API_OPEN=1 bash "$D" --fw-now > "$T/run.log" 2>&1; FAKE_API_OPEN=1 FAKE_TCP=OPEN bash "$D" --fw-now > "$T/run.log" 2>&1
check "D15 a port opens after another firewall warning -> alert at once" bash -c "grep -q 'not covered by pf' '$NOTIFYLOG' && grep -q 'TG: .*reachable on the Mac' '$NOTIFYLOG'"
reset_logs; FAKE_TCP=OPEN bash "$D" --fw-now > "$T/run.log" 2>&1
check "D15 no second probe and no repeat within 24 h, nothing cleared" bash -c "! grep -q /dev/tcp '$STUBLOG' && [ ! -s '$NOTIFYLOG' ]"
touch -t 202001010000 "$T/state/vnc_probe_open"; reset_logs; FAKE_TCP=OPEN bash "$D" --fw-now > "$T/run.log" 2>&1
check "D15 still open at the next daily probe -> alert again" has "$NOTIFYLOG" "reachable on the Mac"
touch -t 202001010000 "$T/state/vnc_probe_open"; reset_logs; bash "$D" --fw-now > "$T/run.log" 2>&1
check "D15 closed at the next probe -> recovered" has "$NOTIFYLOG" "recovered \[vnc_open\]"
rm -f "$T/state/vnc_probe_open"
fwold(){ date +%s > "$T/state/alert_mac_firewall"; date +%s > "$T/state/alert_vnc_open"; reset_logs; }   # both warnings are active
fwold; FAKE_LSOF=noports bash "$D" --fw-now > "$T/run.log" 2>&1
check "D16 firewall fine, no open lume port -> both warnings cleared" bash -c "grep -q 'recovered \[mac_firewall\]' '$NOTIFYLOG' && grep -q 'recovered \[vnc_open\]' '$NOTIFYLOG'"
fwold; FAKE_LSOF=broken bash "$D" --fw-now > "$T/run.log" 2>&1
check "D16 the port list could not be read -> nothing cleared" [ ! -s "$NOTIFYLOG" ]
fwold; FAKE_TCP=none bash "$D" --fw-now > "$T/run.log" 2>&1
check "D16 the probe could not run -> nothing cleared" [ ! -s "$NOTIFYLOG" ]
rm -f "$T/state"/alert_*
reset_logs; FAKE_VNC_LISTEN=61234 bash "$D" --fw-now > "$T/run.log" 2>&1
check "D6 lume on a random VNC port -> alert" has "$NOTIFYLOG" "port 61234 (not covered by pf)"
rm -f "$T/state/alert_mac_firewall"
reset_logs; FAKE_API_OPEN=1 bash "$D" --fw-now > "$T/run.log" 2>&1
check "D6 another lume port is open too -> both are probed, the extra one is named" bash -c "grep -q '/dev/tcp/192.0.2.10/59905' '$STUBLOG' && grep -q 'port 7777 (not covered by pf)' '$NOTIFYLOG'"
rm -f "$T/state/alert_mac_firewall"
reset_logs; FAKE_LUME_STATUS=stopped bash "$D" > "$T/run.log" 2>&1
check "D7 VM not running -> vm_down alert" has "$NOTIFYLOG" "vm_down"
reset_logs; touch "$T/hold.battery"; bash "$D" > "$T/dm.log" 2>&1; rm -f "$T/hold.battery"
check "D8 battery pause -> VM checks skipped, no alert" bash -c "grep -q 'paused for low battery' '$T/dm.log' && ! grep -q ALERT '$NOTIFYLOG'"
reset_logs; KEY_EXPIRY="stubkey:$(date -v+5d +%F)" bash -c "sed -i '' 's/^KEY_EXPIRY=.*/KEY_EXPIRY=\"stubkey:$(date -v+5d +%F)\"/' '$ELARA_CONF'; bash '$D' > '$T/run.log' 2>&1"
check "D9 key expiring in 5 days -> reminder" has "$NOTIFYLOG" "expires on"
sed -i '' 's/^KEY_EXPIRY=.*/KEY_EXPIRY=""/' "$ELARA_CONF"
rm -f "$T/state"/alert_* "$T/state/vmrec_count"; echo r1 > "$T/state/vm-recoveries.log"; reset_logs; bash "$D" > "$T/run.log" 2>&1
printf 'r2\nr3\n' >> "$T/state/vm-recoveries.log"; bash "$D" > "$T/run.log" 2>&1; echo 1 > "$T/state/alert_vm_autorecovery" 2>/dev/null; bash "$D" > "$T/run.log" 2>&1
check "D11 recoveries during the 24 h quiet time are counted in the next alert" bash -c "grep -q 'TG: .*(1 new)' '$NOTIFYLOG' && grep -q 'TG: .*(2 new)' '$NOTIFYLOG'"
rm -f "$T/state"/alert_*; reset_logs; t0=$SECONDS; FAKE_STALL="channels status" GUEST_LIMIT=2 HB_RETRY_SEC=0 bash "$D" > "$T/run.log" 2>&1; dt=$((SECONDS-t0))
check "D12 a command in the VM never returns -> cut off, alert, the other checks still run" bash -c "[ $dt -lt 25 ] && grep -q 'TG: Elara ALERT \[vm_timeout\]' '$NOTIFYLOG' && grep -q 'cron list' '$STUBLOG'"
reset_logs; bash "$D" > "$T/run.log" 2>&1; check "D12 the next run works and reports the recovery" has "$NOTIFYLOG" "recovered \[vm_timeout\]"
rm -f "$T/state"/alert_*; reset_logs; mute_on; t0=$SECONDS; GUEST_LIMIT=2 PATH="$T/mute:$PATH" bash "$D" > "$T/run.log" 2>&1; dt=$((SECONDS-t0)); mute_off
check "D13 the VM accepts the connection but never answers (real ssh) -> cut off, alert" bash -c "[ $dt -lt 25 ] && grep -q 'TG: Elara ALERT \[vm_timeout\]' '$NOTIFYLOG'"
rm -f "$T/state"/alert_*; reset_logs; t0=$SECONDS; FAKE_LUME_HANG=1 LUME_LIMIT=2 bash "$D" > "$T/run.log" 2>&1; dt=$((SECONDS-t0))
check "D14 lume hangs -> cut off, its own alert (not 'VM down'), the VM checks still run" bash -c "[ $dt -lt 15 ] && grep -q 'TG: Elara ALERT \[lume_timeout\]' '$NOTIFYLOG' && ! grep -q vm_down '$NOTIFYLOG' && grep -q 'cron list' '$STUBLOG'"
reset_logs; bash "$D" > "$T/run.log" 2>&1; check "D14 the next run works and reports the recovery" has "$NOTIFYLOG" "recovered \[lume_timeout\]"
rm -f "$T/state"/alert_*
reset_logs; bash "$D" --notify "hello stub" > "$T/run.log" 2>&1
check "D10 --notify -> both paths" bash -c "grep -q 'MAC: Elara hello stub' '$NOTIFYLOG' && grep -q 'TG: hello stub' '$NOTIFYLOG'"
reset_logs; bash "$D" --notify 'bad: a.sqlite
b.sqlite "quoted" back\slash' > "$T/run.log" 2>&1
check "D10 text with a line break, quotes and a backslash still reaches Telegram" has "$NOTIFYLOG" 'TG: bad: a.sqlite b.sqlite'
fi

# ======================================================================================================
if want backup; then echo "== backup + restore"
K=$REPO/scripts/host/elara-backup.sh; export BK_DM=$B/fake-dm
rm -rf "$T/rh/.openclaw"; mkdir -p "$T/rh/.openclaw/workspace" "$T/rh/.openclaw/browser" "$T/rh/.openclaw/tmp" "$T/rh/.openclaw/agents"
echo '{"stub":true}' > "$T/rh/.openclaw/openclaw.json"; echo "# rules" > "$T/rh/.openclaw/workspace/AGENTS.md"
mkdir -p "$T/rh/.openclaw/plugins/cache" "$T/rh/.openclaw/cache" "$T/rh/.openclaw/workspace/memory" "$T/rh/.openclaw/workspace/cache"
echo trip > "$T/rh/.openclaw/workspace/memory/geocache-trips.md"; echo n > "$T/rh/.openclaw/workspace/cache/note with space.md"; echo junk > "$T/rh/.openclaw/cache/junk"
echo keep > "$T/rh/.openclaw/agents/cache-settings.json"; python3 -c 'import sqlite3,sys;d=sqlite3.connect(sys.argv[1]);d.execute("create table t(x)");d.commit()' "$T/rh/.openclaw/plugins/cache/index.sqlite"
echo big > "$T/rh/.openclaw/browser/cache.bin"; echo lock > "$T/rh/.openclaw/tmp/x.lock"
python3 -c 'import sqlite3,sys;d=sqlite3.connect(sys.argv[1]);d.execute("create table t(x)");d.execute("insert into t values (42)");d.commit()' "$T/rh/.openclaw/agents/a.sqlite"
mkdir -p "$T/rh/elsewhere"; cp "$T/rh/.openclaw/agents/a.sqlite" "$T/rh/elsewhere/linked.sqlite"
ln -s "$T/rh/elsewhere/linked.sqlite" "$T/rh/.openclaw/agents/linked.sqlite"; ln -s "$T/nowhere" "$T/rh/.openclaw/agents/dangling.sqlite"
rm -f "$T/backups"/* "$T/backup.key"
for a in "" --test; do reset_logs; bash "$K" $a > "$T/bk.log" 2>&1; rc=$?
  check "B8 no key, '${a:-daily run}' -> stops, alerts, creates no key and no backup" bash -c "[ $rc = 1 ] && grep -q 'key.*missing' '$NOTIFYLOG' && [ ! -e '$T/backup.key' ] && [ -z \"\$(ls '$T/backups')\" ]"; done
rm -f "$T/backups"/* "$T/backup.key"; bash "$K" --new-key > "$T/bk.log" 2>&1; rc=$?; cp "$T/backup.key" "$T/key.first"
check "B9 --new-key creates the key and nothing else" bash -c "[ $rc = 0 ] && [ \$(wc -c < '$T/backup.key') -gt 60 ] && [ -z \"\$(ls '$T/backups')\" ]"
bash "$K" --new-key > "$T/bk.log" 2>&1; rc=$?
check "B9 --new-key never overwrites a key" bash -c "[ $rc = 1 ] && cmp -s '$T/backup.key' '$T/key.first'"
reset_logs; rm -f "$T/backups"/*; bash "$K" > "$T/bk.log" 2>&1; rc=$?
f=$(ls "$T/backups"/elara-*.enc 2>/dev/null | head -1)
check "B1 backup rc 0, encrypted file + checksum written" bash -c "[ $rc = 0 ] && [ -s '$f' ] && [ -s '$f.sha256' ]"
check "B1 file is OpenSSL-encrypted (Salted__ header)" bash -c "head -c 8 '$f' | grep -q Salted__"
check "B1 key file created with mode 600" bash -c "[ \"\$(stat -f %Lp '$T/backup.key')\" = 600 ]"
mkdir -p "$T/x"; openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass fd:3 3<"$T/backup.key" -in "$f" | tar -xzf - -C "$T/x"
check "B1 browser/ and tmp/ excluded, data included" bash -c "[ ! -e '$T/x/browser' ] && [ ! -e '$T/x/tmp' ] && [ -s '$T/x/openclaw.json' ]"
check "B1 a SQLite file in a cache folder doesn't break the backup; cache folders left out" bash -c "[ ! -e '$T/x/plugins/cache' ] && [ ! -e '$T/x/cache' ] && [ -d '$T/x/plugins' ]"
check "B1 notes and files that only have 'cache' in their name are kept" bash -c "[ -s '$T/x/workspace/memory/geocache-trips.md' ] && [ -s '$T/x/workspace/cache/note with space.md' ] && [ -s '$T/x/agents/cache-settings.json' ]"
check "B1 SQLite snapshot readable (value 42)" bash -c "[ \"\$(python3 -c 'import sqlite3,sys;print(sqlite3.connect(sys.argv[1]).execute(\"select x from t\").fetchone()[0])' '$T/x/agents/a.sqlite')\" = 42 ]"
check "B7 a database that is a symlink is backed up as a real file; a dangling link breaks nothing" bash -c "[ ! -L '$T/x/agents/linked.sqlite' ] && [ \"\$(python3 -c 'import sqlite3,sys;print(sqlite3.connect(sys.argv[1]).execute(\"select x from t\").fetchone()[0])' '$T/x/agents/linked.sqlite')\" = 42 ]"
reset_logs; bash "$K" --test > "$T/bk.log" 2>&1; rc=$?
check "B2 restore test OK" bash -c "[ $rc = 0 ] && grep -q 'restore test OK' '$T/bk.log'"
cp "$f.sha256" "$T/sha.bak"; echo "0000  $(basename "$f")" > "$f.sha256"
reset_logs; bash "$K" --test > "$T/bk.log" 2>&1; rc=$?; cp "$T/sha.bak" "$f.sha256"
check "B3 bad checksum -> restore test fails and notifies" bash -c "[ $rc = 1 ] && grep -q 'checksum mismatch' '$NOTIFYLOG'"
nb=$(ls "$T/backups" | wc -l); reset_logs; t0=$SECONDS; FAKE_STALL="bash -s" BK_LIMIT=2 bash "$K" > "$T/bk.log" 2>&1; rc=$?; dt=$((SECONDS-t0))
check "B10 the VM never finishes -> cut off, alert, no partial file" bash -c "[ $rc = 1 ] && [ $dt -lt 20 ] && grep -q 'backup FAILED.*timed out' '$NOTIFYLOG' && [ \$(ls '$T/backups' | wc -l) = $nb ]"
reset_logs; mute_on; t0=$SECONDS; BK_LIMIT=2 PATH="$T/mute:$PATH" bash "$K" > "$T/bk.log" 2>&1; rc=$?; dt=$((SECONDS-t0)); mute_off
check "B10 the VM accepts the connection but never answers (real ssh) -> same" bash -c "[ $rc = 1 ] && [ $dt -lt 20 ] && grep -q 'backup FAILED.*timed out' '$NOTIFYLOG'"
reset_logs; FAKE_SSH_FAIL=1 bash "$K" > "$T/bk.log" 2>&1; rc=$?
check "B4 guest unreachable -> rc 1, notifies, no partial file left" bash -c "[ $rc = 1 ] && grep -q 'backup FAILED' '$NOTIFYLOG' && ! ls '$T/backups'/*.part >/dev/null 2>&1"
reset_logs; FAKE_SSH_FAIL=1 BK_DM=$B/fake-dm-644 bash "$K" > "$T/run.log" 2>&1
check "B4 notifies even if the dead man's switch is not executable" has "$NOTIFYLOG" "backup FAILED"
for d in 202601010101 202601020101; do n="$T/backups/elara-${d:0:8}-${d:8:4}.tar.gz.enc"; cp "$f" "$n"; touch -t "$d" "$n"; echo x > "$n.sha256"; done
sleep 61; bash "$K" > "$T/run.log" 2>&1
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
reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=9 bash "$G" > "$T/run.log"
check "G2 9% on battery -> hold file, clean stop requested, notice" bash -c "[ -e '$T/hold.battery' ] && grep -q 'launchctl kill TERM gui/.*/ai.elara.vm' '$STUBLOG' && grep -q 'paused: low battery' '$NOTIFYLOG'"
reset_logs; FAKE_SRC="AC Power" FAKE_PCT=12 bash "$G"
check "G3 AC at 12% -> still paused" [ -e "$T/hold.battery" ]
reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=20 bash "$G"
check "G4 battery at 20% -> still paused" [ -e "$T/hold.battery" ]
reset_logs; FAKE_SRC="AC Power" FAKE_PCT=15 bash "$G" > "$T/run.log"
check "G5 AC at 15% -> resumed" bash -c "[ ! -e '$T/hold.battery' ] && grep -q 'Elara back' '$NOTIFYLOG'"
echo x > "$T/hold.battery"; reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=30 bash "$G" > "$T/run.log"
check "G6 battery at 30% (charged while off) -> resumed" [ ! -e "$T/hold.battery" ]
echo x > "$T/hold"; reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=9 bash "$G" > "$T/run.log"
check "G7 never touches the maintenance hold file" [ -e "$T/hold" ]
rm -f "$T/hold" "$T/hold.battery"; reset_logs; FAKE_SRC="Battery Power" FAKE_PCT=9 BG_DM=$B/fake-dm-644 bash "$G" > "$T/run.log" 2>&1
check "G8 notifies even if the dead man's switch is not executable" has "$NOTIFYLOG" "paused: low battery"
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
reset_logs; echo 2026.12.17 | DRY=1 UPD_DM=$B/fake-dm-644 bash "$U" 2026.12.17 > "$T/up.log" 2>&1
check "U6 brain check runs even if the dead man's switch is not executable" has "$NOTIFYLOG" "DM --brain-now"
export T_LOCK=$T/lockcount; echo 1 > "$T_LOCK"; reset_logs; echo 2026.12.17 | FAKE_GUEST_RC=255 bash "$U" 2026.12.17 > "$T/up.log" 2>&1
check "U7 connection lost, guest still rolling back -> alerts and brain check wait for it" bash -c "grep -E 'guest finished|--brain-now' '$NOTIFYLOG' | head -1 | grep -q 'guest finished'"
reset_logs; mkdir -p "$T/mix"; mute_on; printf '#!/bin/bash\ncase "$*" in *"elara-update-guest.sh 20"*) exec "%s/mute/ssh" -o ConnectTimeout=2 "$@";; esac; exec "%s/ssh" "$@"\n' "$T" "$B" > "$T/mix/ssh"; chmod +x "$T/mix/ssh"
t0=$SECONDS; echo 2026.12.17 | PATH="$T/mix:$PATH" UPD_LIMIT=30 bash "$U" 2026.12.17 > "$T/up.log" 2>&1; rc=$?; dt=$((SECONDS-t0)); mute_off
check "U8 the VM accepts the connection but never answers (real ssh) -> ends, alert, alerts back on" bash -c "[ $rc = 255 ] && [ $dt -lt 25 ] && grep -q 'DM --notify .*lost the connection' '$NOTIFYLOG' && grep -q 'launchctl bootstrap gui/.*/ai.elara.deadman.plist' '$STUBLOG'"
reset_logs; echo 2026.12.17 | FAKE_SLOW=5 UPD_LIMIT=2 bash "$U" 2026.12.17 > "$T/up.log" 2>&1; rc=$?
check "U9 a very late yes -> never cut off, the update finishes" bash -c "[ $rc = 0 ] && grep -q 'stub guest' '$T/up.log' && ! grep -q 'DM --notify' '$NOTIFYLOG'"
check "U9 keepalives notice a dead VM instead" bash -c "grep -qE 'ServerAliveInterval=[0-9]+ .*ServerAliveCountMax=[0-9]+ .*elara-update-guest.sh 20' '$T/sshargs'"
check "U6 host scripts are committed as executable" bash -c "cd '$REPO' && [ -z \"\$(find scripts/host -name '*.sh' ! -perm -100)\" ]"
unset UPD_DM
fi

# ======================================================================================================
if want launchd; then echo "== launchd installer (nothing is loaded)"
mkdir -p "$T/newhome"; sed -e "s#^ELARA_LOG_DIR=.*#ELARA_LOG_DIR=\"$T/newhome/Library/Logs\"#" "$ELARA_CONF" > "$T/new.conf"
reset_logs; HOME=$T/newhome ELARA_CONF=$T/new.conf bash "$REPO/scripts/host/install-launchd.sh" > "$T/li.log" 2>&1; rc=$?
check "I1 new account without ~/Library/LaunchAgents -> rc 0, 5 agents written" bash -c "[ $rc = 0 ] && [ \$(ls '$T/newhome/Library/LaunchAgents' | wc -l) -eq 5 ]"
check "I1 log folder created, load commands shown, nothing loaded" bash -c "[ -d '$T/newhome/Library/Logs' ] && grep -q 'launchctl bootstrap' '$T/li.log' && ! grep -q launchctl '$STUBLOG'"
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
mk openclaw <<'EOF'
#!/bin/bash
echo "openclaw $*" >> "$STUBLOG"; n=$(cat "$T_OC" 2>/dev/null || echo 0); echo $((n+1)) > "$T_OC"
[ "$n" -lt "${FAKE_OC_HANGS:-1}" ] && exec sleep 30
exit 0
EOF
export T_OC=$T/oc.count; rm -f "$T_OC"
printf 'fake-gq-HANG-000004' | env -u ES_FAKE_ACTIVATE ES_RUN_TIMEOUT=10 ES_FAKE_HTTP=200 bash "$S" groq > "$T/ks.log" 2>&1; rc=$?
check "K9 reload hangs -> no crash, old key back in the file and reloaded, rc 1" bash -c "[ $rc = 1 ] && ! grep -q Traceback '$T/ks.log' && grep -q 'old value restored and reloaded' '$T/ks.log' && grep -q fake-gq-OLD-0000001 '$SF'"
rm -f "$T_OC"; printf 'fake-gq-HANG-000005' | env -u ES_FAKE_ACTIVATE FAKE_OC_HANGS=9 ES_RUN_TIMEOUT=4 ES_FAKE_HTTP=200 bash "$S" groq > "$T/ks.log" 2>&1; rc=$?
check "K9 reload hangs twice -> old key in the file, says the gateway did not reload it" bash -c "[ $rc = 1 ] && grep -q 'did not reload it' '$T/ks.log' && grep -q fake-gq-OLD-0000001 '$SF'"
unset T_OC ES_SECRETS ES_RB ES_FAKE_ACTIVATE ES_RETRY_WAIT
fi

# ======================================================================================================
if want pf; then echo "== VNC firewall installer (paths in a temp folder, fake pfctl/launchctl)"
P=$T/pf; PB=$P/bin; mkdir -p "$PB" "$P"/{etc/pf.anchors,usr/local,Library/LaunchDaemons,var/run,var/log,tmp}; export P
pmk(){ { echo '#!/bin/bash'; echo 'echo "$(basename "$0") $*" >> "$STUBLOG"'; cat; } > "$PB/$1"; chmod +x "$PB/$1"; }
pmk id <<< 'echo 0'
pmk lsof <<< 'exit 0'
pmk install <<< 'a=(); while [ $# -gt 0 ]; do case "$1" in -o|-g) shift 2;; *) a+=("$1"); shift;; esac; done; exec /usr/bin/install "${a[@]}"'
pmk pfctl <<'EOF'
case "$*" in
  "-s info") echo "Status: Enabled";; "-sr") echo 'anchor "com.apple/*" all';; "-a com.apple -sA") echo "com.apple/200.AirDrop";;
  *"-F rules") rm -f "$P/loaded";; *"-sr") [ -e "$P/loaded" ] && [ -z "${FAKE_RULES_MISSING:-}" ] && printf 'pass port = 59905\nblock port = 59905\n';;
esac; exit 0
EOF
# launchd finishes the load even if the caller is interrupted (FAKE_HANG: it takes 4 s)
pmk launchctl <<'EOF'
case "$1" in bootstrap) touch "$P/loaded"; echo 1 > "$P/var/run/elara-pf-vnc.token"; [ -n "${FAKE_HANG:-}" ] && { touch "$P/hang"; /bin/sleep 4; };; bootout) rm -f "$P/loaded";; esac; exit 0
EOF
sed -E "s@(^|[^A-Za-z0-9_.}/])/(etc/pf\\.anchors|usr/local|Library/LaunchDaemons|var/run|var/log|tmp)/@\\1$P/\\2/@g; s/^sleep 3$/sleep 1/" "$REPO/scripts/host/elara-pf-vnc-install.sh" > "$P/install.sh"
check "V0 the test copy has no real system paths left" bash -c "! grep -vE '^ *#' '$P/install.sh' | grep -E '(=|[ \"])/(etc/pf.anchors|usr/local|Library/LaunchDaemons|var/run|var/log)/'"
pf(){ rm -f "$P/hang"; reset_logs; env -u SUDO_USER PATH="$PB:$PATH" python3 "$REPO/tests/pty-drive.py" "$1" "$P/out" "$P/hang" /bin/bash "$P/install.sh"; rc=$?; [ "$1" = none ] || /bin/sleep 5; }
files(){ ls "$P"/etc/pf.anchors/* "$P"/usr/local/libexec/* "$P"/Library/LaunchDaemons/* "$P"/var/run/* 2>/dev/null | wc -l | tr -d ' '; }
pf none; check "V1 all good -> rc 0, 3 files + token, rules loaded" [ "$rc:$(files):$(ls "$P/loaded" 2>/dev/null | wc -l | tr -d ' ')" = 0:4:1 ]
rm -rf "$P/loaded" "$P"/etc/pf.anchors/* "$P"/usr/local/libexec "$P"/Library/LaunchDaemons/* "$P"/var/run/*
FAKE_RULES_MISSING=1 pf none; check "V2 failed verification -> rc 1, everything removed" [ "$rc:$(files)" = 1:0 ]
FAKE_HANG=1 pf hangup; check "V3 closed terminal during the load -> files, token and rules removed" bash -c "[ $(files) = 0 ] && [ ! -e '$P/loaded' ]"
check "V3 the rollback is logged once and says the port is unprotected" bash -c "[ \"\$(grep -c 'rollback done' '$P/var/log/elara-pf-vnc-rollback.log')\" = 1 ] && grep -q 'NOT protected' '$P/var/log/elara-pf-vnc-rollback.log'"
FAKE_HANG=1 pf ctrlc; check "V4 Ctrl-C during the load -> rc 1, everything removed, one rollback" bash -c "[ $rc:$(files) = 1:0 ] && [ ! -e '$P/loaded' ] && [ \$(grep -c 'rollback done' '$P/out') = 1 ]"
pf none; check "V5 a second run after that succeeds" [ "$rc:$(files)" = 0:4 ]
FAKE_HANG=1 pf ctrlc; check "V6 Ctrl-C while running it again -> rc 1, the working rule from before stays" [ "$rc:$(files):$(ls "$P/loaded" 2>/dev/null | wc -l | tr -d ' ')" = 1:4:1 ]
FAKE_HANG=1 pf hangup; check "V6 same after a closed terminal, and the log says so" bash -c "[ $(files) = 4 ] && [ -e '$P/loaded' ] && grep -q 'still protected' '$P/var/log/elara-pf-vnc-rollback.log'"
check "V5 only our own anchor was ever changed" bash -c "! grep -E '^pfctl .*(-F|-f)' '$STUBLOG' | grep -v 'com.apple/900.elara-vnc'"
fi

# ======================================================================================================
if want docs; then echo "== docs (the commands a new user pastes into a fresh Terminal)"
python3 - "$REPO" "$T" <<'PY'
import re,sys
repo,t=sys.argv[1:]; bad=[]
for d in ("install","operations"):
    blocks=re.findall(r"^```sh\n(.*?)^```",open(f"{repo}/docs/{d}.md").read(),re.M|re.S)
    for i,b in enumerate(blocks):
        for l in b.splitlines():
            if re.search(r"(^|\s)#",l): bad.append(f"{d}.md block {i+1}: comment (zsh rejects it): {l}")
        open(f"{t}/doc.{d}.{i:02}.sh","w").write(re.sub(r"<([a-z ]+)>",lambda m:m[1].replace(" ","-"),b))
open(f"{t}/doc.bad","w").write("\n".join(bad))
s=open(f"{repo}/docs/operations.md").read()
def sec(h): return "\n".join(re.findall(r"^```sh\n(.*?)^```",s[s.index(h):].split("\n## ")[0] if h!="### Restore" else s[s.index(h):s.index("## Troubleshooting")],re.M|re.S))
start=re.search(r"^```sh\n(.*?)^```",s,re.M|re.S)[1]
open(f"{t}/doc-maint.sh","w").write(start+sec("## Maintenance").split('rm "$ELARA_HOLD"')[0])
open(f"{t}/doc-restore.sh","w").write(start+sec("### Restore"))
PY
check "O1 no comments in pasted command blocks" [ ! -s "$T/doc.bad" ]
check "O1 every block is valid zsh" bash -c "for f in '$T'/doc.*.sh; do zsh -n \"\$f\" || exit 1; done"
DH=$T/dochome; mkdir -p "$DH/.config/elara"; cp "$ELARA_CONF" "$DH/.config/elara/elara.conf"; rm -f "$T/hold"; reset_logs
HOME=$DH zsh -f "$T/doc-maint.sh" > "$T/run.log" 2>&1
check "O2 maintenance block creates the hold file before it stops the VM" bash -c "[ -e '$T/hold' ] && grep -q 'kill TERM' '$STUBLOG'"; rm -f "$T/hold"
# restore block: real openssl + tar, the guest is a local folder
DB=$T/docbin; mkdir -p "$DB" "$T/dg/.openclaw" "$T/src/workspace"; echo old > "$T/dg/.openclaw/openclaw.json"; echo new > "$T/src/openclaw.json"; echo r > "$T/src/workspace/AGENTS.md"
printf '#!/bin/bash\necho "ssh $*" >> "$STUBLOG"\n[ "$1" = -t ] && exit 0\nshift; exec bash -c "$*"\n' > "$DB/ssh"
printf '#!/bin/bash\nshift 4; export HOME=%s; exec "$@"\n' "$T/dg" > "$DB/sudo"
printf '#!/bin/bash\necho "systemctl $*" >> "$STUBLOG"\n' > "$DB/systemctl"; printf '#!/bin/bash\n' > "$DB/sleep"; chmod +x "$DB"/*
echo stubkey > "$T/backup.key"; rm -f "$T/backups"/*; tar -czf - -C "$T/src" . | openssl enc -aes-256-cbc -salt -pbkdf2 -iter 200000 -pass fd:3 3<"$T/backup.key" -out "$T/backups/elara-20260101-0101.tar.gz.enc"
reset_logs; HOME=$DH PATH=$DB:$PATH zsh -f "$T/doc-restore.sh" > "$T/dr.log" 2>&1
check "O3 restore block: backup in place, old data kept" bash -c "grep -qx new '$T/dg/.openclaw/openclaw.json' && grep -qx old '$T/dg/.openclaw.before-restore/openclaw.json'"
check "O3 restore block ends with a re-lock after the gateway start" bash -c "grep -n -E 'systemctl --user start|--relock' '$STUBLOG' | tail -1 | grep -q -- --relock"
rm -rf "$T/dg"; mkdir -p "$T/dg/.openclaw" "$T/dg/.openclaw.restore/workspace"; echo partial > "$T/dg/.openclaw.restore/openclaw.json"; echo r > "$T/dg/.openclaw.restore/workspace/AGENTS.md"
HOME=$DH PATH=$DB:$PATH zsh -f "$T/doc-restore.sh" > "$T/dr.log" 2>&1
check "O4 leftovers of an interrupted restore are never used" bash -c "grep -qx new '$T/dg/.openclaw/openclaw.json' && grep -qx UNPACKED '$T/dr.log'"
bk=$(ls "$T/backups"/*.enc); head -c 100 "$bk" > "$T/cut"; mv "$T/cut" "$bk"; HOME=$DH PATH=$DB:$PATH zsh -f "$T/doc-restore.sh" > "$T/dr.log" 2>&1
check "O4 a backup that doesn't unpack completely gives no go-ahead" bash -c "[ -s '$T/dr.log' ] && ! grep -qx UNPACKED '$T/dr.log'"
fi

echo; echo "stub tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
