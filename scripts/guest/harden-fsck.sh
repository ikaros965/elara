#!/bin/bash
# harden-fsck.sh — run IN THE GUEST as root:  sudo bash ~/harden-fsck.sh      (undo: --rollback)
# Why: macOS restarts end the VM uncleanly; the guest must boot unattended afterwards.
# 1) GRUB: fsck.repair=yes  -> boot-time fsck repairs by itself instead of stopping at a console prompt.
# 2) fstab: /boot/efi nofail -> a damaged EFI partition can't force emergency mode (only needed for boot-loader updates).
# Backs up both files first, checks that each edit really changed the file, verifies fstab, rolls back on any error.
# Testing: the ORIGINAL ran once on the author's guest (Ubuntu 24.04 arm64; expects GRUB_CMDLINE_LINUX_DEFAULT="" and a
# 'defaults 0 1' /boot/efi line). THIS version is the same apart from comments; syntax-checked only.
set -u
G=/etc/default/grub; F=/etc/fstab; B=/root/fsck-edit-backup
[ "$(id -u)" = 0 ] || { echo "Run with sudo."; exit 1; }
rollback() {
  echo "== ROLLBACK"
  [ -f "$B/grub" ]  && cp -p "$B/grub"  "$G" && echo "   restored $G"
  [ -f "$B/fstab" ] && cp -p "$B/fstab" "$F" && echo "   restored $F"
  update-grub >/dev/null 2>&1 && echo "   grub.cfg regenerated"
  systemctl daemon-reload; findmnt --verify >/dev/null 2>&1 && echo "   fstab verifies"
  echo "== rollback done (takes effect at the next boot)"
}
fail() { echo "!! FAILED: $*"; rollback; exit 1; }
[ "${1:-}" = "--rollback" ] && { rollback; exit 0; }

echo "== 1. preflight"
findmnt --verify >/dev/null 2>&1 || { echo "findmnt --verify already fails BEFORE any change -> abort (nothing changed)"; findmnt --verify; exit 1; }
mkdir -p "$B"; [ -f "$B/grub" ] || cp -p "$G" "$B/grub"; [ -f "$B/fstab" ] || cp -p "$F" "$B/fstab"
echo "   backups: $B/grub, $B/fstab"

echo "== 2. GRUB: fsck.repair=yes"
if grep -q 'fsck.repair=yes' "$G"; then echo "   already set"
else
  cp -p "$G" "$B/grub.before"
  sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=""$/GRUB_CMDLINE_LINUX_DEFAULT="fsck.repair=yes"/' "$G"
  cmp -s "$G" "$B/grub.before" && fail "grub: file unchanged (GRUB_CMDLINE_LINUX_DEFAULT was not \"\")"
  grep -q '^GRUB_CMDLINE_LINUX_DEFAULT="fsck.repair=yes"$' "$G" || fail "grub: expected line not present"
fi
update-grub || fail "update-grub"
grep -q 'fsck.repair=yes' /boot/grub/grub.cfg || fail "grub.cfg has no fsck.repair=yes"
echo "   ok"

echo "== 3. fstab: /boot/efi nofail"
if grep -qE '^\S+\s+/boot/efi\s+vfat\s+\S*nofail' "$F"; then echo "   already set"
else
  cp -p "$F" "$B/fstab.before"
  sed -i -E 's#^(\S+\s+/boot/efi\s+vfat\s+)defaults(\s+0\s+1)$#\1defaults,nofail\2#' "$F"
  cmp -s "$F" "$B/fstab.before" && fail "fstab: file unchanged (unexpected /boot/efi line format)"
  grep -qE '^\S+\s+/boot/efi\s+vfat\s+defaults,nofail\s+0\s+1$' "$F" || fail "fstab: expected line not present"
fi
systemctl daemon-reload
findmnt --verify || fail "findmnt --verify"
echo "   ok"

echo "== 4. changes vs backup"
diff "$B/grub" "$G"; diff "$B/fstab" "$F"
echo "== DONE. Takes effect at the next boot. Check then: grep -c fsck.repair=yes /proc/cmdline  (expect 1)"
