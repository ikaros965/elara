#!/bin/bash
# elara-battery-guard.sh — launchd ai.elara.battery (every 60 s). Pauses the VM cleanly on low battery.
# Uses its OWN hold file ($ELARA_HOLD.battery), so it can never clear a maintenance hold.
# Pause: on battery at <= LOW %. Resume: on AC at >= RESUME %, or at >= RESUME_BATT % even on battery (for example,
# charged while the Mac was off, then started unplugged: the hold must not stay forever).
# Testing: the ORIGINAL ran on the author's MacBook (a desktop Mac never pauses). THIS generic version is syntax-checked
# and stub-tested only (tests/stub-test.sh battery: G1-G8, fake pmset/launchctl).
set -u
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh" 2>/dev/null || . "$HOME/.local/libexec/elara/lib/common.sh"
elara_load_conf || exit 2
export ELARA_LOG_TAG=battery-guard
BH=$ELARA_HOLD.battery
LOW=${BG_LOW:-10}; RESUME=${BG_RESUME:-15}; RESUME_BATT=${BG_RESUME_BATT:-25}   # BG_* overrides: tests only
DM=${BG_DM:-$(dirname "$0")/elara-deadman.sh}   # BG_DM: tests only
b=$(pmset -g batt); pct=$(grep -oE '[0-9]+%' <<<"$b" | head -1 | tr -d %)
src=${BG_SRC:-$(grep -oE "'(AC|Battery) Power'" <<<"$b" | tr -d "'")}
case "$pct" in ''|*[!0-9]*) exit 0;; esac
if [ ! -e "$BH" ] && [ "$src" = "Battery Power" ] && [ "$pct" -le "$LOW" ]; then
  echo "battery $pct% $(date -u +%FT%TZ)" > "$BH"; elara_log "$pct% on battery -> pausing VM"
  launchctl kill TERM "gui/$(id -u)/ai.elara.vm"   # watchdog: clean guest poweroff, then waits on the hold
  bash "$DM" --notify "Elara paused: low battery ($pct%). She comes back by herself on AC power."
elif [ -e "$BH" ] && { { [ "$src" = "AC Power" ] && [ "$pct" -ge "$RESUME" ]; } || [ "$pct" -ge "$RESUME_BATT" ]; }; then
  rm -f "$BH"; elara_log "$src at $pct% -> resuming"
  bash "$DM" --notify "Elara back: $src, $pct%. VM starting."
fi
