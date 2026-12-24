#!/bin/bash
# elara-update.sh <version> [--clone]   — Mac side of an OpenClaw update. Run ONLY by the owner, by hand.
#   Never scheduled: no launchd/cron entry exists or may be added for it.
# 1) asks you to retype the version  2) pauses the dead-man switch  3) [--clone] full VM clone as a last-resort
#    rollback (clean stop via the watchdog, hold file, lume clone, restart)  4) copies + runs the guest script over
#    ssh -t (you type the sudo password; it shows release notes and asks for "yes")  5) re-enables the dead-man
#    switch and runs one brain check — always, even after a failure.
# DRY=1: prints the mutating Mac steps, runs the guest script with DRY=1 as the admin user (no sudo, nothing changed).
# Testing: the ORIGINAL drove one real update on the author's Mac. THIS generic version is syntax-checked and stub-tested
# only (tests/stub-test.sh update: U1-U9, guest side stubbed).
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh" 2>/dev/null || . "$HOME/.local/libexec/elara/lib/common.sh"
elara_load_conf || exit 2
VER="${1:-}"; CLONE=0; [ "${2:-}" = "--clone" ] && CLONE=1
DRY="${DRY:-0}"
[[ "$VER" =~ ^20[0-9]{2}\.[0-9]{1,2}\.[0-9]{1,2}$ ]] || { echo "usage: $0 <version like 2026.12.16> [--clone]"; exit 2; }
UID_=$(id -u); LA=~/Library/LaunchAgents; LUME=$LUME_BIN; HOLD=$ELARA_HOLD
DM=${UPD_DM:-$(dirname "$0")/elara-deadman.sh}; GUEST=$(cd "$(dirname "$0")/../guest" 2>/dev/null && pwd)/elara-update-guest.sh
VM=$ELARA_VM; SH=$ELARA_SSH_HOST; RU=$ELARA_RUNTIME_USER
# No time limit on the guest part: it waits for your answers. Keepalives end it if the VM is silent for 5 minutes.
ALIVE=(-o ConnectTimeout=10 -o ServerAliveInterval=30 -o ServerAliveCountMax=10)
TS=$(date +%Y%m%d-%H%M)
run(){ if [ "$DRY" = 1 ]; then echo "  [dry] $*"; else "$@"; fi; }
say(){ echo; echo "== $*"; }

read -r -p "Update Elara's OpenClaw to $VER$([ $CLONE = 1 ] && echo ' (with VM clone)')? Retype the version: " again
[ "$again" = "$VER" ] || { echo "not confirmed — nothing done"; exit 1; }

DM_PAUSED=0; HOLD_SET=0; WD_DOWN=0
finish(){  # runs on any exit: never leave the watchdog unloaded, the hold file set, or the dead-man paused
  if [ "$WD_DOWN" = 1 ]; then run launchctl bootstrap gui/$UID_ $LA/ai.elara.vm.plist; fi
  if [ "$HOLD_SET" = 1 ]; then run rm -f "$HOLD"; fi
  if [ "$DM_PAUSED" = 1 ]; then
    say "re-enable dead-man switch"
    # After a lost connection the guest script is still rolling back: wait until it lets go of its lock (up to 15 min).
    for i in $(seq 1 60); do elara_limit 20 ssh -o ConnectTimeout=3 -o BatchMode=yes "$SH" '[ ! -e /run/elara-update.lock ] || flock -w 10 /run/elara-update.lock true' 2>/dev/null && break; sleep 5; done
    run launchctl bootstrap gui/$UID_ $LA/ai.elara.deadman.plist
    bash "$DM" --brain-now 2>&1 | tail -1
  fi
}
trap finish EXIT

say "pause dead-man switch"
run launchctl bootout gui/$UID_/ai.elara.deadman; DM_PAUSED=1

if [ "$CLONE" = 1 ]; then
  say "VM clone (clean stop → clone → restart)"
  free_gb=$(df -g ~ | awk 'NR==2{print $4}'); used_gb=$(du -sg ~/.lume/$VM | cut -f1)
  echo "  Mac free ${free_gb} GB, $VM uses ${used_gb} GB"
  [ "$free_gb" -gt $((used_gb + 10)) ] || { echo "  not enough free disk for a clone (+10 GB margin) — aborting"; exit 1; }
  run touch "$HOLD"; HOLD_SET=1
  run launchctl bootout gui/$UID_/ai.elara.vm; WD_DOWN=1   # v3: clean guest poweroff, ≤60 s
  if [ "$DRY" != 1 ]; then
    for i in $(seq 1 70); do pgrep -f elara-vm-watchdog.sh >/dev/null || break; sleep 1; done
    $LUME ls 2>/dev/null | awk -v v=$VM '$1==v{print "  lume: "$1" "$7}' | grep -c stopped >/dev/null || { echo "  VM not stopped — aborting"; exit 1; }
  fi
  run $LUME clone $VM "$VM-preupdate-$VER-$TS" || { echo "  lume clone FAILED — aborting (watchdog + hold restored by the exit trap)"; exit 1; }
  run launchctl bootstrap gui/$UID_ $LA/ai.elara.vm.plist; WD_DOWN=0
  run rm -f "$HOLD"; HOLD_SET=0
  if [ "$DRY" != 1 ]; then
    echo "  waiting for the VM + Telegram…"
    for i in $(seq 1 60); do elara_limit 20 ssh -o ConnectTimeout=3 -o BatchMode=yes "$SH" true 2>/dev/null && break; sleep 5; done
    for i in $(seq 1 60); do elara_limit 30 ssh -o BatchMode=yes "$SH" "cd / && sudo -n -u $RU -H timeout -k 5 20 /usr/local/bin/openclaw channels status 2>/dev/null" | grep -c "running, connected" >/dev/null && break; sleep 5; done
    echo "  clone: $VM-preupdate-$VER-$TS"
  fi
fi

say "copy guest script"
elara_limit 60 scp -q "$GUEST" "$SH":elara-update-guest.sh && elara_limit 30 ssh "$SH" 'chmod 700 ~/elara-update-guest.sh' || { echo "  scp FAILED — aborting"; exit 1; }
m1=$(md5 -q "$GUEST"); m2=$(elara_limit 30 ssh "$SH" 'md5sum ~/elara-update-guest.sh' | cut -d' ' -f1)
echo "  md5 Mac:   $m1"; echo "  md5 guest: $m2"
[ -n "$m1" ] && [ "$m1" = "$m2" ] || { echo "  md5 MISMATCH — aborting"; exit 1; }

say "run guest update (sudo password, release notes, then type yes)"
if [ "$DRY" = 1 ]; then ssh "${ALIVE[@]}" -t "$SH" "DRY=1 FAIL_AT=${FAIL_AT:-} bash ~/elara-update-guest.sh $VER"; rc=$?   # FAIL_AT: dry-run test hook only
else ssh "${ALIVE[@]}" -t "$SH" "sudo /usr/bin/bash ~/elara-update-guest.sh $VER"; rc=$?; fi
if [ "$rc" = 255 ]; then stty sane 2>/dev/null; bash "$DM" --notify "Elara update to $VER lost the connection to the VM. If the install had started, the VM rolls back by itself. Check it."; fi
echo; echo "guest script exit code: $rc ($([ $rc = 0 ] && echo success || echo 'FAILED/aborted — see output above; rollback runs automatically inside'))"
exit $rc
