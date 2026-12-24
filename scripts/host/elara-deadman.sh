#!/bin/bash
# elara-deadman.sh — host-side dead man's switch (launchd ai.elara.deadman, every 15 min).
# ALERT-ONLY: it never starts or stops the VM (the watchdog does that). It tells you when something is wrong,
# through a macOS notification and a message from a SEPARATE Telegram alert bot (token in the Keychain, read at
# runtime, never on a command line). Throttled: one alert per failure type per 2 h, plus a one-time "recovered".
#
#   elara-deadman.sh               run all checks
#   elara-deadman.sh --test        send one test alert through both paths
#   elara-deadman.sh --notify TXT  send TXT through both paths (used by the battery guard and the backup)
#   elara-deadman.sh --brain-now   run only the brain check
#   elara-deadman.sh --fw-now      run only the firewall / VNC check
#
# Store the alert token once (hidden prompt):  security add-generic-password -U -a "$USER" -s "$ALERT_KEYCHAIN_ITEM" -w
# Testing: the ORIGINAL ran every 15 min on the author's Mac. THIS generic version is syntax-checked and stub-tested only
# (tests/stub-test.sh deadman: D1-D16, fake ssh/lume/notifiers).
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh" 2>/dev/null || . "$HOME/.local/libexec/elara/lib/common.sh"
elara_load_conf || exit 2
elara_require ELARA_VM ELARA_SSH_HOST ALERT_KEYCHAIN_ITEM ALERT_CHAT_ID ELARA_RUNTIME_USER || exit 2

RU=$ELARA_RUNTIME_USER
STATE_DIR=$ELARA_STATE_DIR; mkdir -p "$STATE_DIR"
LUME=$LUME_BIN
THROTTLE_SEC="${THROTTLE_SEC:-7200}"
GRACE_SEC="${GRACE_SEC:-300}"
SSHO=(-o ConnectTimeout=8 -o BatchMode=yes)
# Test hooks (stub tests only): DM_OSASCRIPT, DM_SECURITY, DM_CURL replace the real notifiers.
OSASCRIPT=${DM_OSASCRIPT:-/usr/bin/osascript}; SECURITY=${DM_SECURITY:-/usr/bin/security}; CURL=${DM_CURL:-/usr/bin/curl}

# Guest-derived text is sanitized before use: printable ASCII, no quotes/backtick/$/backslash, max 200 chars.
san() { LC_ALL=C tr -cd '[:print:]' | tr -d '"'"'"'\140\044\134' | cut -c1-200; }
isnum() { case "${1:-}" in ''|*[!0-9]*) return 1;; *) return 0;; esac; }
# OpenClaw prints ages as "just now", "12m ago", "3h ago" or "2d ago" (older ones as a date). Prints the first age in
# $1 as whole minutes, or nothing if there is none: "unreadable" must never be mistaken for "fresh".
age_min() {
  local t n
  t=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | grep -oE 'just now|[0-9]+[smhdw] ago' | head -1)
  n=${t%%[!0-9]*}
  case "$t" in 'just now'|*'s ago') echo 0;; *'m ago') echo "$n";; *'h ago') echo $((n*60));;
               *'d ago') echo $((n*1440));; *'w ago') echo $((n*10080));; esac
}

# Text goes in as argv, never into the AppleScript source, so guest text can't inject AppleScript.
notify_mac() {
  "$OSASCRIPT" -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
# The token is fed to curl through a -K config on stdin, so it never appears in ps/argv.
notify_tg() {
  local tok txt
  # A line break or a bare quote inside a quoted -K value makes curl reject the whole config (exit 26).
  txt=$(printf '%s' "$1" | tr '\r\n\t' '   ' | sed 's/[\\"]/\\&/g')
  tok="$("$SECURITY" find-generic-password -w -s "$ALERT_KEYCHAIN_ITEM" -a "$USER" 2>/dev/null)"
  [ -n "$tok" ] || return 0
  printf 'url = "https://api.telegram.org/bot%s/sendMessage"\ndata-urlencode = "chat_id=%s"\ndata-urlencode = "text=%s"\n' \
    "$tok" "$ALERT_CHAT_ID" "$txt" | "$CURL" -s --max-time 10 -K - >/dev/null 2>&1 || true
}
fire() {  # fire <type> <msg> [throttle-seconds]; returns 1 if it stayed quiet
  local type="$1" msg="$2" thr="${3:-$THROTTLE_SEC}" f="$STATE_DIR/alert_$1" now last
  now=$(date +%s)
  if [ -f "$f" ]; then last=$(cat "$f" 2>/dev/null || echo 0); [ $((now-last)) -lt "$thr" ] && return 1; fi
  echo "$now" > "$f"
  echo "deadman: ALERT [$type] $msg" >&2
  notify_mac "Elara ALERT: $type" "$msg"
  notify_tg "Elara ALERT [$type]: $msg"
}
recover() {
  local type="$1" f="$STATE_DIR/alert_$1"
  if [ -f "$f" ]; then rm -f "$f"; echo "deadman: recovered [$type]" >&2
    notify_mac "Elara recovered: $type" "OK again"; notify_tg "Elara recovered [$type]"; fi
}
GUEST_LIMIT="${GUEST_LIMIT:-30}"; TMO=$STATE_DIR/vm_timed_out   # seconds per call; normal ones take under 3
guest() {   # one command in the VM. No answer in time: cut off + alert, so that the next run can always start
  elara_limit "$GUEST_LIMIT" ssh "${SSHO[@]}" "$ELARA_SSH_HOST" "$@"; local rc=$?
  [ "$rc" != 142 ] || { touch "$TMO"; fire vm_timeout "The VM did not answer within ${GUEST_LIMIT} s; a check was cut off"; }
  return "$rc"
}

if [ "${1:-}" = "--notify" ]; then notify_mac "Elara" "${2:-}"; notify_tg "${2:-}"; exit 0; fi
if [ "${1:-}" = "--test" ]; then
  notify_mac "Elara ALERT: test" "Dead man's switch test."
  notify_tg "Elara ALERT [test]: dead man's switch test. Safe to ignore."
  echo "deadman: sent test alert"; exit 0
fi

# --- Brain check: one cheap real completion through the agent's normal model chain (no model override, no
#     delivery, a daily-rotated session key). A random nonce must come back, which proves a fresh answer.
BRAIN_INTERVAL_SEC="${BRAIN_INTERVAL_SEC:-20700}"   # about 4 a day
BRAIN_BACKOFF_SEC="${BRAIN_BACKOFF_SEC:-43200}"     # after 3 fallback answers in a row
BRAIN_TIMEOUT="${BRAIN_TIMEOUT:-60}"
BRAIN_WALL_SEC="${BRAIN_WALL_SEC:-90}"
BRAIN_FALLBACK_THROTTLE="${BRAIN_FALLBACK_THROTTLE:-86400}"
brain_probe() {  # prints: ok|fail;provider/model;fallback(0/1);ms;reason
  local nonce="$1" key
  key="agent:main:brain-check-$(date +%Y%m%d)"
  elara_limit "$BRAIN_WALL_SEC" \
    ssh "${SSHO[@]}" "$ELARA_SSH_HOST" "cd / && sudo -n -u $RU -H bash -s -- $nonce $BRAIN_TIMEOUT $key" 2>/dev/null <<'REMOTE'
export PATH=/usr/local/bin:$PATH
n="$1"; to="$2"; key="$3"
out=$(timeout $((to+20)) openclaw agent --agent main --session-key "$key" --thinking off \
      --timeout "$to" --json -m "Reply with exactly: BRAIN OK $n" 2>&1); rc=$?
printf '%s' "$out" | python3 -c '
import json,sys
n,rc=sys.argv[1],sys.argv[2]; s=sys.stdin.read()
try:
    d=json.loads(s[s.index("{"):]); r=d.get("result") or {}; m=r.get("meta") or {}
    et=m.get("executionTrace") or {}
    txt=" ".join((p.get("text") or "") for p in (r.get("payloads") or []))
    pm=str(et.get("winnerProvider","?"))+"/"+str(et.get("winnerModel","?"))
    ok=d.get("status")=="ok" and ("BRAIN OK "+n) in txt
    why="" if ok else "status="+str(d.get("status"))
    print(";".join(["ok" if ok else "fail",pm,"1" if et.get("fallbackUsed") else "0",str(m.get("durationMs","")),why]))
except Exception:
    print(";".join(["fail","?","0","","rc="+rc+(" timeout" if rc=="124" else "")]))
' "$n" "$rc"
REMOTE
}
brain_check() {  # $1=1 -> ignore the interval
  local now last=0 interval="$BRAIN_INTERVAL_SEC" streak=0 nonce line res pm fb ms why
  now=$(date +%s)
  [ -f "$STATE_DIR/brain_last" ] && last=$(cat "$STATE_DIR/brain_last" 2>/dev/null || echo 0)
  [ -f "$STATE_DIR/brain_fb_streak" ] && streak=$(cat "$STATE_DIR/brain_fb_streak" 2>/dev/null || echo 0)
  isnum "$last" || last=0; isnum "$streak" || streak=0
  [ "$streak" -ge 3 ] && interval="$BRAIN_BACKOFF_SEC"
  if [ "${1:-0}" != 1 ] && [ $((now-last)) -lt "$interval" ]; then return 0; fi
  echo "$now" > "$STATE_DIR/brain_last"
  nonce=$(od -An -N4 -tu4 /dev/urandom | tr -dc '0-9')
  line="$( (brain_probe "$nonce") 2>/dev/null | san)"
  IFS=';' read -r res pm fb ms why <<< "$line"
  if [ -z "${res:-}" ]; then res=fail; pm="?"; fb=0; ms=""; why="no reply within ${BRAIN_WALL_SEC}s"; fi
  printf '%s;%s;%s;%s;%s\n' "$(date '+%F %T')" "$res" "$pm" "$fb" "$ms" >> "$STATE_DIR/brain.tsv"
  echo "deadman: brain $res model=$pm fallback=$fb ${ms}ms ${why:-}"
  if [ "$res" = ok ]; then
    recover brain_fail
    if [ "$fb" = 1 ]; then
      echo $((streak+1)) > "$STATE_DIR/brain_fb_streak"
      fire brain_fallback "Primary model failed; answered by fallback $pm" "$BRAIN_FALLBACK_THROTTLE"
    else echo 0 > "$STATE_DIR/brain_fb_streak"; recover brain_fallback; fi
  else fire brain_fail "No valid model reply: ${why:-unknown}"; fi
}
if [ "${1:-}" = "--brain-now" ]; then brain_check 1; exit 0; fi

# --- Watchdog auto-recoveries (host file; runs before the boot grace exits below)
vmrec_check() {
  local f="$STATE_DIR/vmrec_count" log="$STATE_DIR/vm-recoveries.log" last cnt line
  last=$(cat "$f" 2>/dev/null || echo 0); isnum "$last" || last=0
  [ -f "$log" ] || { echo 0 > "$f"; return 0; }
  cnt=$(wc -l < "$log" | tr -cd '0-9'); line=$(tail -1 "$log" | san)
  isnum "$cnt" || return 0
  [ "$cnt" -le "$last" ] || fire vm_autorecovery "INFO: watchdog auto-recovered the VM ($((cnt-last)) new). Latest: ${line}" 86400 || return 0   # quiet for now: count them in the next alert
  echo "$cnt" > "$f"
}
rm -f "$TMO"
vmrec_check

# --- Key expiry reminders (KEY_EXPIRY="name:YYYY-MM-DD|none ..."; names and dates only)
keyexp_check() {
  local now pair name date exp left
  now=$(date +%s)
  for pair in ${KEY_EXPIRY:-}; do
    name=${pair%%:*}; date=${pair#*:}; [ "$date" = none ] && continue
    exp=$(date -j -f %Y-%m-%d "$date" +%s 2>/dev/null) || { fire "key_expiry_$name" "KEY_EXPIRY entry for $name is not a valid date" 86400; continue; }
    left=$(( (exp - now) / 86400 ))
    if [ "$left" -lt 0 ]; then fire "key_expiry_$name" "API key '$name' EXPIRED on $date" 86400
    elif [ "$left" -le 14 ]; then fire "key_expiry_$name" "API key '$name' expires on $date (in $left days)" 86400
    else recover "key_expiry_$name"; fi
  done
}
keyexp_check

# --- macOS firewall + VM console (VNC) reachability. lume's VNC server listens on all interfaces; pf closes it
#     (elara-pf-vnc-install.sh). The probe runs FROM the VM to the Mac's Wi-Fi address. If the port is ever found
#     open, probing pauses for 24 h (one alert per day is enough).
FW_BIN="${FW_BIN:-/usr/libexec/ApplicationFirewall/socketfilterfw}"
fw_check() {
  local bad="" st lst ports port open="" unk="" ip pm="$STATE_DIR/vnc_probe_open" page
  st=$("$FW_BIN" --getglobalstate 2>/dev/null | grep -oE 'State = [0-9]+' | grep -oE '[0-9]+')
  case "$st" in 1) ;; 2) bad="firewall is in block-all mode";; *) bad="firewall is OFF";; esac
  "$FW_BIN" --getstealthmode 2>/dev/null | grep -c "stealth mode is on" >/dev/null || bad="${bad:+$bad; }stealth mode is off"
  page=999999; [ -f "$pm" ] && page=$(( $(date +%s) - $(stat -f %m "$pm") ))
  lst=$(lsof -nP -a -c lume -iTCP -sTCP:LISTEN 2>&1); case "$?:$lst" in 0:*|1:) ;; *) unk=1;; esac   # "1:" = no open port; else lsof failed
  ports=$(awk '$9 ~ /^\*:[0-9]+$/{sub(/^\*:/,"",$9); print $9}' <<<"$lst" | sort -u)
  ip=$(ipconfig getifaddr "${WIFI_IF:-en0}" 2>/dev/null)
  if [ -n "$ports" ] && [ "$page" -lt 86400 ]; then unk=1   # found open less than 24 h ago: already reported, no new probe yet
  else
    for port in $ports; do   # every lume port that listens on all interfaces
      [ "$port" = "$ELARA_VNC_PORT" ] || bad="${bad:+$bad; }lume also listens on port $port (not covered by pf)"
      [ -n "$ip" ] || { unk=1; continue; }
      case "$(guest "timeout 5 bash -c 'echo > /dev/tcp/$ip/$port' 2>/dev/null && echo OPEN || echo CLOSED" 2>/dev/null)" in
        OPEN) open="$open $port";; CLOSED) ;; *) unk=1;; esac
    done
    # Its own alert, so that no other firewall warning can hide it. No throttle: the probe itself runs once per 24 h then.
    if [ -n "$open" ]; then touch "$pm"; fire vnc_open "lume port$open is reachable on the Mac's Wi-Fi address (tested from the VM)" 0; fi
  fi
  # all-clear only if every check gave an answer
  if [ -z "$open$unk" ]; then rm -f "$pm"; recover vnc_open; fi
  if [ -n "$bad" ]; then fire mac_firewall "$bad" 86400
  elif [ -z "$open$unk" ]; then recover mac_firewall; fi
}
if [ "${1:-}" = "--fw-now" ]; then fw_check; exit 0; fi
fw_check

# --- Low-battery pause: the VM is down on purpose
if [ -e "$ELARA_HOLD.battery" ]; then echo "deadman: VM paused for low battery (expected)"; exit 0; fi

# --- Grace period after host or VM boot
now=$(date +%s)
host_boot=$(sysctl -n kern.boottime 2>/dev/null | grep -oE 'sec = [0-9]+' | grep -oE '[0-9]+' | head -1 || true)
if isnum "$host_boot" && [ $((now-host_boot)) -lt "$GRACE_SEC" ]; then echo "deadman: host just booted; skip"; exit 0; fi
vm_up=$(guest 'cut -d. -f1 /proc/uptime' 2>/dev/null || true)
if isnum "$vm_up" && [ "$vm_up" -lt "$GRACE_SEC" ]; then echo "deadman: VM just booted; skip"; exit 0; fi

# 1. VM running?
lst=$(elara_limit "${LUME_LIMIT:-30}" "$LUME" ls 2>/dev/null); rc=$?   # normal: under 1 s
if [ "$rc" = 142 ]; then fire lume_timeout "lume did not answer within ${LUME_LIMIT:-30} s; can't tell from the Mac if the VM is running"   # go on: the VM may be fine
elif awk -v n="$ELARA_VM" '$1==n' <<<"$lst" | grep -c running >/dev/null; then recover lume_timeout; recover vm_down
else fire vm_down "VM '$ELARA_VM' is not running (lume ls)"; exit 0; fi

# 2. Gateway unit active?
if guest "sudo -n -u $RU env XDG_RUNTIME_DIR=/run/user/\$(id -u $RU) timeout -k 5 20 systemctl --user is-active openclaw-gateway" 2>/dev/null | grep -c '^active$' >/dev/null; then
  recover gateway_down
else fire gateway_down "openclaw-gateway not active (or SSH unreachable)"; exit 0; fi

# 3. Telegram freshness, tokenless, from the gateway's own channel status
cs="$(guest "cd / && sudo -n -u $RU -H timeout -k 5 20 /usr/local/bin/openclaw channels status 2>/dev/null | grep -i telegram" 2>/dev/null | san || true)"
# "running, connected" exactly: a bare "connected" also matches "disconnected" and "not connected".
if echo "$cs" | grep -c 'running, connected' >/dev/null; then
  tr_field=$(echo "$cs" | grep -oiE 'transport:[^,]*' | head -1)
  age=$(age_min "$tr_field")
  if [ -z "$tr_field" ]; then recover telegram_stale   # this version/mode reports no transport age
  elif ! isnum "$age"; then fire telegram_stale "Telegram transport age unreadable ($tr_field)"
  elif [ "$age" -gt "$STALE_TRANSPORT_MIN" ]; then fire telegram_stale "Telegram transport stale (~${age}m)"
  else recover telegram_stale; fi
else fire telegram_stale "Telegram not connected: ${cs:-<no status>}"; fi

# 4. Missed scheduled jobs: the heartbeat cron's last run
#    No readable last run is its own alert, never "healthy". One retry, because the CLI can fail during a restart.
hb_row() { guest "cd / && sudo -n -u $RU -H timeout -k 5 20 /usr/local/bin/openclaw cron list 2>/dev/null | grep -i '$HEARTBEAT_CRON_NAME'" 2>/dev/null | san || true; }
row=$(hb_row); hb=$(age_min "$row")
if ! isnum "$hb"; then sleep "${HB_RETRY_SEC:-15}"; row=$(hb_row); hb=$(age_min "$row"); fi
if [ -z "$row" ]; then
  fire heartbeat_unknown "Can't check scheduled jobs: no '$HEARTBEAT_CRON_NAME' job in the cron list, or the list failed"
elif ! isnum "$hb"; then
  fire heartbeat_unknown "Can't check scheduled jobs: '$HEARTBEAT_CRON_NAME' has no readable last run (never ran, or over a week ago)"
else
  recover heartbeat_unknown
  if [ "$hb" -gt "$HEARTBEAT_OVERDUE_MIN" ]; then
    fire heartbeat_overdue "Missed scheduled jobs: '$HEARTBEAT_CRON_NAME' last ran ${hb}m ago"
  else recover heartbeat_overdue; fi
fi

# 5. Brain check (interval-gated)
brain_check 0
[ -e "$TMO" ] || recover vm_timeout
exit 0
