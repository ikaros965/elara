#!/bin/bash
# install-launchd.sh — copy the host scripts to $ELARA_LIBEXEC and write the launchd user agents from
# templates/launchd/*.plist.in (paths filled in from elara.conf). Prints what it does.
#   install-launchd.sh            write files, then print the bootstrap commands (it does NOT load anything)
#   install-launchd.sh --dry-run  print what would be written
# Testing: new for this template. Stub-tested only (tests/stub-test.sh launchd: I1, a throwaway home folder); a
# real install on a clean Mac has NOT been tested.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); repo=$(cd "$here/../.." && pwd)
# shellcheck source=../lib/common.sh
. "$here/../lib/common.sh"
elara_load_conf
elara_require ELARA_LIBEXEC ELARA_LOG_DIR ELARA_STATE_DIR
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
LA="$HOME/Library/LaunchAgents"
run(){ if [ "$DRY" = 1 ]; then echo "  [dry] $*"; else "$@"; fi; }

echo "== scripts -> $ELARA_LIBEXEC"
run mkdir -p "$ELARA_LIBEXEC/host" "$ELARA_LIBEXEC/lib" "$ELARA_STATE_DIR" "$ELARA_LOG_DIR" "$LA"
for f in elara-vm-watchdog.sh elara-deadman.sh elara-backup.sh elara-battery-guard.sh; do
  run install -m 755 "$here/$f" "$ELARA_LIBEXEC/host/$f"
done
run install -m 644 "$here/../lib/common.sh" "$ELARA_LIBEXEC/lib/common.sh"

echo "== launchd agents -> $LA"
for t in "$repo"/templates/launchd/*.plist.in; do
  name=$(basename "$t" .in); out="$LA/$name"
  if [ "$DRY" = 1 ]; then echo "  [dry] write $out"; continue; fi
  sed -e "s#@LIBEXEC@#$ELARA_LIBEXEC#g" -e "s#@LOGDIR@#$ELARA_LOG_DIR#g" -e "s#@HOME@#$HOME#g" "$t" > "$out"
  plutil -lint "$out" >/dev/null && echo "  $out"
done
echo
echo "Nothing is loaded yet. Load in this order when the VM works by hand:"
for l in vm deadman battery backup backup-test; do echo "  launchctl bootstrap gui/\$(id -u) $LA/ai.elara.$l.plist"; done
