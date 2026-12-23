#!/bin/bash
# harden-fsck.sh — run IN THE GUEST as root:  sudo /usr/bin/bash ~/harden-fsck.sh      (undo: --rollback)
# Why: macOS restarts end the VM uncleanly; the guest must boot unattended afterwards.
# 1) GRUB: fsck.repair=yes  -> boot-time fsck repairs by itself instead of stopping at a console prompt.
# 2) fstab: /boot/efi nofail -> a damaged EFI partition can't force emergency mode (only needed for boot-loader updates).
# Each run makes a NEW backup of both files. A failed or interrupted run puts back exactly what was there when it
# started. --rollback, possibly months later, takes out only the two settings this script added, so your own later
# edits to /etc/fstab and the GRUB settings stay.
# Testing: the ORIGINAL ran once on the author's guest (Ubuntu 24.04 arm64; expects GRUB_CMDLINE_LINUX_DEFAULT="" and a
# 'defaults 0 1' /boot/efi line). THIS version is stub-tested only (tests/guest-rollback-test.sh: F1-F7, fake files).
set -u
PATH=/usr/sbin:/usr/bin:/bin   # nothing from /usr/local: root must not run what the assistant may have put there
G=/etc/default/grub; F=/etc/fstab; B=/root/fsck-edit-backup
SIGLOG=/var/log/harden-fsck-rollback.log
[ "$(id -u)" = 0 ] || { echo "Run with sudo."; exit 1; }
RUN=""; ADDED_G=0; ADDED_F=0

new_backup() { mkdir -p "$B" && RUN=$(mktemp -d "$B/$(date +%Y%m%d-%H%M%S).XXXXXX") && cp -p "$G" "$RUN/grub" && cp -p "$F" "$RUN/fstab"; }
refresh() {
  update-grub >/dev/null 2>&1 && echo "   grub.cfg regenerated"
  systemctl daemon-reload; findmnt --verify >/dev/null 2>&1 && echo "   fstab verifies"
}
fail() {
  trap '' HUP INT TERM
  echo "!! FAILED: $*"; echo "== putting back both files as they were when this run started"
  cp -p "$RUN/grub" "$G" && echo "   restored $G"
  cp -p "$RUN/fstab" "$F" && echo "   restored $F"
  refresh; echo "== rollback done"; exit 1
}
# A dropped SSH session (HUP), Ctrl-C (INT) or TERM rolls back too. After a HUP the terminal is gone: log to a file.
on_signal() {
  trap '' HUP INT TERM
  if [ "$1" = HUP ]; then
    if { : >> "$SIGLOG"; } 2>/dev/null; then exec >> "$SIGLOG" 2>&1; else exec > /dev/null 2>&1; fi
    date -u +%FT%TZ
  fi
  fail "interrupted (SIG$1)"
}
arm() { trap 'on_signal HUP' HUP; trap 'on_signal INT' INT; trap 'on_signal TERM' TERM; }

undo_edits() {
  [ -e "$B/added-grub" ] || [ -e "$B/added-fstab" ] || { echo "nothing to undo: no record that this script added either setting (nothing changed)"; exit 1; }
  echo "== ROLLBACK: take out only what this script added"
  new_backup || { echo "backup failed -> abort (nothing changed)"; exit 1; }
  echo "   backups: $RUN"; arm
  if [ -e "$B/added-grub" ]; then
    sed -i -E '/^GRUB_CMDLINE_LINUX_DEFAULT=/ { s/ fsck\.repair=yes//; s/fsck\.repair=yes ?// }' "$G" || fail "edit $G"
    echo "   $G: fsck.repair=yes removed"
  else echo "   $G: no record that this script changed it - left alone"; fi
  if [ -e "$B/added-fstab" ]; then
    sed -i -E '/^\S+\s+\/boot\/efi\s/ s/,nofail//' "$F" || fail "edit $F"
    echo "   $F: nofail removed from the /boot/efi line"
  else echo "   $F: no record that this script changed it - left alone"; fi
  update-grub || fail "update-grub"
  systemctl daemon-reload; findmnt --verify || fail "findmnt --verify"
  trap - HUP INT TERM; rm -f "$B/added-grub" "$B/added-fstab"
  echo "== rollback done (takes effect at the next boot)"
}
case "${1:-}" in "") ;; --rollback) undo_edits; exit 0;; *) echo "usage: $0 [--rollback]"; exit 2;; esac

echo "== 1. preflight"
findmnt --verify >/dev/null 2>&1 || { echo "findmnt --verify already fails BEFORE any change -> abort (nothing changed)"; findmnt --verify; exit 1; }
new_backup || { echo "backup failed -> abort (nothing changed)"; exit 1; }
echo "   backups: $RUN/grub, $RUN/fstab"
arm

echo "== 2. GRUB: fsck.repair=yes"
if grep -q 'fsck.repair=yes' "$G"; then echo "   already set"
else
  sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=""$/GRUB_CMDLINE_LINUX_DEFAULT="fsck.repair=yes"/' "$G"
  cmp -s "$G" "$RUN/grub" && fail "grub: file unchanged (GRUB_CMDLINE_LINUX_DEFAULT was not \"\")"
  grep -q '^GRUB_CMDLINE_LINUX_DEFAULT="fsck.repair=yes"$' "$G" || fail "grub: expected line not present"
  ADDED_G=1
fi
update-grub || fail "update-grub"
grep -q 'fsck.repair=yes' /boot/grub/grub.cfg || fail "grub.cfg has no fsck.repair=yes"
echo "   ok"

echo "== 3. fstab: /boot/efi nofail"
if grep -qE '^\S+\s+/boot/efi\s+vfat\s+\S*nofail' "$F"; then echo "   already set"
else
  sed -i -E 's#^(\S+\s+/boot/efi\s+vfat\s+)defaults(\s+0\s+1)$#\1defaults,nofail\2#' "$F"
  cmp -s "$F" "$RUN/fstab" && fail "fstab: file unchanged (unexpected /boot/efi line format)"
  grep -qE '^\S+\s+/boot/efi\s+vfat\s+defaults,nofail\s+0\s+1$' "$F" || fail "fstab: expected line not present"
  ADDED_F=1
fi
systemctl daemon-reload
findmnt --verify || fail "findmnt --verify"
echo "   ok"

trap - HUP INT TERM
[ "$ADDED_G" = 0 ] || touch "$B/added-grub"      # --rollback undoes only what is recorded here
[ "$ADDED_F" = 0 ] || touch "$B/added-fstab"
echo "== 4. changes in this run"
diff "$RUN/grub" "$G"; diff "$RUN/fstab" "$F"
echo "== DONE. Takes effect at the next boot. Check then: grep -c fsck.repair=yes /proc/cmdline  (expect 1)"
