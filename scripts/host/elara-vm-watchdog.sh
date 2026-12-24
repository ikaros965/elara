#!/bin/bash
# elara-vm-watchdog.sh — launchd job ai.elara.vm (KeepAlive, per-login user agent). Keeps the Lume VM running.
#
# - Hold file: while $ELARA_HOLD (or $ELARA_HOLD.battery) exists, do nothing (VM stays down for maintenance).
# - Clean stop on TERM/INT (launchctl bootout, logout): ask the guest to power off over SSH (needs the guest sudo
#   rule "<admin> ALL=(root) NOPASSWD: /usr/bin/systemctl poweroff"), wait for the VM process to go, then stop
#   `lume run`. In lume 0.3.14 SIGINT to `lume run` is a HARD stop, so it must come after the guest is down.
#   Worst case 10 + 38 + 8 = 56 s, under launchd's ExitTimeOut of 60 s.
# - Dead-VM detection: `lume run` (0.3.14) does not exit when the guest powers itself off. After a 90 s boot grace,
#   check every 30 s for the VM's Virtualization.framework process; after 2 misses, `lume stop` so launchd
#   relaunches us. At most one auto-recovery per 10 min (never loops); each one is logged for the dead man's switch.
# - Log redaction: lume prints its VNC URL with the password. Both output streams go through redact().
# - Fixed VNC port so a pf anchor can restrict it (scripts/host/elara-pf-vnc-install.sh). If the port is busy, or a
#   fixed-port run died within 60 s less than 30 min ago, start on a random port instead (the dead man's switch alerts).
#
# Testing: the ORIGINAL ran on the author's Mac (macOS 26, lume 0.3.14). THIS generic version is syntax-checked and
# stub-tested only (tests/stub-test.sh watchdog: W1-W5, fake lume/ssh). Test hooks: WD_* variables (stub tests only).
set -u
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh" 2>/dev/null || . "$HOME/.local/libexec/elara/lib/common.sh"
elara_load_conf || exit 2
export ELARA_LOG_TAG=watchdog

VM=${WD_VM:-$ELARA_VM}
LUME=${WD_LUME:-$LUME_BIN}
HOLD=${WD_HOLD:-$ELARA_HOLD}
STATE=${WD_STATE:-$ELARA_STATE_DIR}
mkdir -p "$STATE"
RECLOG=$STATE/vm-recoveries.log
LAST=$STATE/vm-last-recovery
GRACE=${WD_GRACE:-90}; EVERY=${WD_EVERY:-30}; MISSES=2; MIN_GAP=600; STOP_WAIT=${WD_STOP_WAIT:-45}
VNC_PORT=${WD_VNC_PORT:-$ELARA_VNC_PORT}; VNC_FAIL=$STATE/vnc-port-fallback; FIXED=0; RECOVERED=0
SSH_HOST=${WD_SSH_HOST:-$ELARA_SSH_HOST}; SSH=${WD_SSH:-/usr/bin/ssh}; SSH_BUDGET=10; GUEST_OFF_WAIT=38; SIG_STOP_WAIT=8
LP=""
log(){ elara_log "$@"; }
# lsof only lists listening sockets; it doesn't connect to the port.
port_busy(){ "${WD_LSOF:-/usr/sbin/lsof}" -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; }
redact(){ /usr/bin/sed -l -E 's#(vnc://[^:@/[:space:]]*:)[^@[:space:]]+@#\1<redacted>@#g'; }

vz_alive(){  # true if a Virtualization.framework process has this VM's bundle open
  if [ -n "${WD_FAKE_VZ:-}" ]; then [ -e "$WD_FAKE_VZ" ]; return; fi
  local p
  for p in $(pgrep -f com.apple.Virtualization.VirtualMachine); do
    /usr/sbin/lsof -p "$p" 2>/dev/null | grep -q "/.lume/$VM/" && return 0
  done
  return 1
}

stop_child(){  # SIGINT to lume run, wait up to STOP_WAIT s, then SIGKILL
  if [ -z "$LP" ] || ! kill -0 "$LP" 2>/dev/null; then return 0; fi
  log "stopping: SIGINT to lume run pid $LP"
  kill -INT "$LP" 2>/dev/null
  local i
  for i in $(seq 1 "$STOP_WAIT"); do kill -0 "$LP" 2>/dev/null || { log "lume run exited after ${i}s"; return 0; }; sleep 1; done
  log "lume run still alive after ${STOP_WAIT}s - SIGKILL"; kill -KILL "$LP" 2>/dev/null; wait "$LP" 2>/dev/null
}

guest_poweroff(){  # returns 0 once the VM process is gone
  vz_alive || { log "clean stop: VM process already gone"; return 0; }
  local out="$STATE/.wd-ssh.$$" sp i
  log "clean stop: ssh $SSH_HOST sudo -n systemctl poweroff (budget ${SSH_BUDGET}s)"
  "$SSH" -o BatchMode=yes -o ConnectTimeout=5 "$SSH_HOST" 'sudo -n /usr/bin/systemctl poweroff && echo POWEROFF-OK' >"$out" 2>&1 &
  sp=$!
  for i in $(seq 1 "$SSH_BUDGET"); do kill -0 "$sp" 2>/dev/null || break; grep -q POWEROFF-OK "$out" 2>/dev/null && break; sleep 1; done
  kill "$sp" 2>/dev/null
  if ! grep -q POWEROFF-OK "$out" 2>/dev/null; then
    # A real failure (auth/sudo/unreachable) -> hard stop now. Otherwise poweroff may have cut the session first.
    if grep -qiE "denied|password is required|not allowed|could not resolve|refused|timed out|no route|host key" "$out" 2>/dev/null; then
      log "clean stop: ssh/sudo failed - falling back to hard stop"; rm -f "$out"; return 1
    fi
    log "clean stop: no confirmation from ssh (session may have been cut by poweroff) - waiting for the VM to go"
  fi
  rm -f "$out"
  for i in $(seq 1 "$GUEST_OFF_WAIT"); do vz_alive || { log "clean stop: guest powered off after ${i}s"; return 0; }; sleep 1; done
  log "clean stop: guest still running after ${GUEST_OFF_WAIT}s - falling back to hard stop"; return 1
}
on_signal(){
  log "received $1"
  if [ -n "$LP" ] && kill -0 "$LP" 2>/dev/null; then guest_poweroff; fi
  STOP_WAIT=$SIG_STOP_WAIT; stop_child; exit 0
}
trap 'on_signal TERM' TERM
trap 'on_signal INT' INT

# 1. Maintenance hold
held(){ [ -e "$HOLD" ] || [ -e "$HOLD.battery" ]; }
while held; do sleep 10 & wait $!; done

# 2. Pre-run cleanup: wait for the lume daemon, stop the VM, kill a stray VM process of this VM
for _ in $(seq 1 60); do "${WD_NC:-/usr/bin/nc}" -z 127.0.0.1 "$LUME_API_PORT" 2>/dev/null && break; sleep 2; done
sleep 3; "$LUME" stop "$VM" 2>/dev/null; sleep 2
for p in $(pgrep -f com.apple.Virtualization.VirtualMachine); do
  /usr/sbin/lsof -p "$p" 2>/dev/null | grep -q "/.lume/$VM/" && kill "$p" 2>/dev/null
done
sleep 3

# 3. Run the VM as a supervised child. set -m: without job control bash starts background children with SIGINT
#    ignored, which would make the graceful SIGINT a no-op.
log "starting lume run $VM"
for _ in $(seq 1 15); do port_busy "$VNC_PORT" || break; sleep 2; done
fail_age=999999; [ -e "$VNC_FAIL" ] && fail_age=$(( $(date +%s) - $(stat -f %m "$VNC_FAIL") ))
if port_busy "$VNC_PORT"; then log "WARN: VNC port $VNC_PORT still in use after 30 s - using a RANDOM port (not covered by pf)"
elif [ "$fail_age" -lt 1800 ]; then log "WARN: a fixed-port run failed ${fail_age}s ago - using a RANDOM port (not covered by pf)"
else FIXED=1; fi
if [ "$FIXED" = 1 ]; then
  set -m; "$LUME" run "$VM" --no-display --vnc-port "$VNC_PORT" > >(redact) 2> >(redact >&2) & LP=$!; set +m
else
  set -m; "$LUME" run "$VM" --no-display > >(redact) 2> >(redact >&2) & LP=$!; set +m
fi
log "lume run pid $LP (VNC port: $([ "$FIXED" = 1 ] && echo "$VNC_PORT fixed" || echo random))"
START=$(date +%s); miss=0

# 4. Supervise
while kill -0 "$LP" 2>/dev/null; do
  sleep "$EVERY" & wait $!
  kill -0 "$LP" 2>/dev/null || break
  [ $(( $(date +%s) - START )) -ge "$GRACE" ] || continue
  if vz_alive; then miss=0; continue; fi
  miss=$((miss+1)); log "VM process for $VM not found ($miss/$MISSES) while lume run $LP is alive"
  [ "$miss" -ge "$MISSES" ] || continue
  now=$(date +%s); last=$(cat "$LAST" 2>/dev/null || echo 0); case "$last" in ''|*[!0-9]*) last=0;; esac
  if [ $((now - last)) -lt "$MIN_GAP" ]; then log "auto-recovery suppressed (last one $((now-last))s ago)"; miss=0; continue; fi
  echo "$now" > "$LAST"
  line="$(date -u +%Y-%m-%dT%H:%M:%SZ) RECOVERY vm=$VM reason=VM process missing for $MISSES checks; action=lume stop + relaunch"
  echo "$line" >> "$RECLOG"; log "$line"
  RECOVERED=1; "$LUME" stop "$VM" 2>&1 | tail -1
  stop_child
  break
done
wait "$LP" 2>/dev/null; rc=$?
if [ "$FIXED" = 1 ] && [ "$RECOVERED" = 0 ] && [ $(( $(date +%s) - START )) -lt 60 ]; then
  touch "$VNC_FAIL"; log "lume run with fixed VNC port exited within 60 s - next start uses a random port (for 30 min)"
fi
log "lume run exited (rc=$rc); exiting so launchd relaunches"
exit 1
