#!/usr/bin/env bash
# harden-zram.sh — compressed RAM swap (zram) via systemd-zram-generator, for a small VM (3 GB here).
# Run:  ssh -t <guest> 'sudo /usr/bin/bash ~/harden-zram.sh'
# - zram0 = min(ram/4, 768) MB, zstd, swap priority 100; vm.swappiness=100, vm.page-cluster=0.
# - No reboot, no gateway restart. Prints no secrets.
# - Any error, Ctrl-C or dropped session => rollback once (swap off, package removed if we installed it, files removed, old sysctl values back).
# Testing: the ORIGINAL ran once on the author's guest. THIS generic version is syntax-checked;
# only its rollback is stub-tested (tests/guest-rollback-test.sh: Z1-Z7).
set -Eeuo pipefail
PATH=/usr/sbin:/usr/bin:/bin   # nothing from /usr/local: root must not run what the assistant may have put there
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
cd /

CONF=/etc/systemd/zram-generator.conf; SYSF=/etc/sysctl.d/99-zram.conf
C=${ELARA_CONF:-/etc/elara/elara.conf}   # runs as root below, so nobody else may be able to change it
[ "$(find "$C" "${C%/*}" -prune -user root ! -perm /022 2>/dev/null | wc -l)" = 2 ] || { echo "$C and its folder must belong to root, and only root may write to them"; exit 1; }
# shellcheck disable=SC1090,SC1091
. "$C"
BK=$ELARA_GUEST_BACKUPS; A=$ELARA_ADMIN_USER; TS=$(date +%Y%m%d-%H%M)
OLD_SW=$(cat /proc/sys/vm/swappiness); OLD_PC=$(cat /proc/sys/vm/page-cluster)
CHANGED=0; PKG_NEW=0; RB_DONE=0; CUR=preflight
SIGLOG=/var/log/harden-zram-rollback.log

step(){ CUR="$*"; echo; echo "== $*"; }
rollback(){
  trap - ERR; trap '' HUP INT TERM; set +e
  [ "$BASHPID" = "$$" ] || exit 1            # only the main shell rolls back
  [ "$RB_DONE" = 0 ] || exit 1; RB_DONE=1    # and only once
  echo "!! FAILED at: $CUR"
  [ "$CHANGED" = 1 ] || exit 1
  echo "!! rolling back"
  swapoff /dev/zram0 2>/dev/null
  systemctl stop dev-zram0.swap systemd-zram-setup@zram0.service 2>/dev/null
  [ "$PKG_NEW" = 1 ] && apt-get remove -y -o DPkg::Lock::Timeout=120 systemd-zram-generator >/dev/null 2>&1
  rm -f "$CONF" "$SYSF"
  modprobe -r zram 2>/dev/null               # else /dev/zram0 stays and the next run stops at preflight
  systemctl daemon-reload
  sysctl -qw vm.swappiness="$OLD_SW" vm.page-cluster="$OLD_PC"
  echo "!! rollback done: swap $(swapon --noheadings | wc -l) devices, swappiness=$(cat /proc/sys/vm/swappiness), page-cluster=$(cat /proc/sys/vm/page-cluster)"
  exit 1
}
# A dropped SSH session (HUP), Ctrl-C (INT) or TERM rolls back too. After a HUP the terminal is gone: log to a file.
on_signal(){
  trap '' HUP INT TERM
  if [ "$1" = HUP ]; then
    if { : >> "$SIGLOG"; } 2>/dev/null; then exec >> "$SIGLOG" 2>&1; else exec > /dev/null 2>&1; fi
    date -u +%FT%TZ
  fi
  echo "!! interrupted (SIG$1)"; rollback; exit 1
}
trap rollback ERR
trap 'on_signal HUP' HUP; trap 'on_signal INT' INT; trap 'on_signal TERM' TERM

step "1 preflight"
[ "$(swapon --noheadings | wc -l)" = 0 ] || { echo "  swap already active — stop (review first)"; swapon --show; exit 1; }
[ ! -e /dev/zram0 ] || { echo "  /dev/zram0 already exists — stop"; exit 1; }
[ ! -e "$CONF" ] && [ ! -e "$SYSF" ] || { echo "  config already present — stop"; exit 1; }
modinfo zram >/dev/null
[ "$(df --output=avail -m / | tail -1)" -gt 200 ]
echo "  ok (swappiness=$OLD_SW page-cluster=$OLD_PC, RAM $(free -m | awk '/Mem:/{print $2}') MB)"

step "2 backup current values"
install -d -o "$A" -g "$A" -m 700 "$BK"
printf 'vm.swappiness=%s\nvm.page-cluster=%s\n' "$OLD_SW" "$OLD_PC" > "$BK/sysctl-before-zram-$TS.txt"
chown "$A:$A" "$BK/sysctl-before-zram-$TS.txt"; chmod 600 "$BK/sysctl-before-zram-$TS.txt"
echo "  $BK/sysctl-before-zram-$TS.txt"
CHANGED=1

step "3 install systemd-zram-generator"
if dpkg -s systemd-zram-generator >/dev/null 2>&1; then echo "  already installed"; else
  PKG_NEW=1
  apt-get install -y --no-install-recommends -o DPkg::Lock::Timeout=120 systemd-zram-generator >/dev/null
  echo "  installed $(dpkg-query -W -f='${Version}' systemd-zram-generator)"
fi

step "4 config + sysctl"
cat > "$CONF" <<'EOF'
# zram swap (harden-zram.sh); zstd; the only swap device.
[zram0]
zram-size = min(ram / 4, 768)
compression-algorithm = zstd
swap-priority = 100
fs-type = swap
EOF
cat > "$SYSF" <<'EOF'
# zram is compressed RAM: swapping cold pages there is cheap; no readahead benefit.
vm.swappiness = 100
vm.page-cluster = 0
EOF
chmod 644 "$CONF" "$SYSF"

step "5 activate (no reboot)"
systemctl daemon-reload
systemctl start systemd-zram-setup@zram0.service
systemctl start dev-zram0.swap
sysctl -q -p "$SYSF"

step "6 proofs"
swapon --show | sed 's/^/  /'
swapon --noheadings --show=NAME,PRIO | grep -cE '^/dev/zram0[[:space:]]+100$' >/dev/null
zramctl | sed 's/^/  /'
alg=$(zramctl --noheadings --output ALGORITHM /dev/zram0 | tr -d ' ')
size=$(zramctl --noheadings --bytes --output DISKSIZE /dev/zram0 | tr -d ' ')
echo "  algorithm=$alg disksize=$((size/1024/1024)) MB"
[ "$alg" = zstd ]
want=$(( $(awk '/^MemTotal:/{print $2}' /proc/meminfo) / 4 * 1024 )); [ "$want" -le $((768*1024*1024)) ] || want=$((768*1024*1024))   # as in step 4
[ "$size" -ge $((want - 1024*1024)) ]   # 1 MB for rounding
[ "$size" -le $((want + 1024*1024)) ]
echo "  swappiness=$(cat /proc/sys/vm/swappiness) page-cluster=$(cat /proc/sys/vm/page-cluster)"
[ "$(cat /proc/sys/vm/swappiness)" = 100 ]
[ "$(cat /proc/sys/vm/page-cluster)" = 0 ]
echo "  setup unit: $(systemctl is-active systemd-zram-setup@zram0.service), swap unit: $(systemctl is-active dev-zram0.swap)"
[ "$(systemctl is-active dev-zram0.swap)" = active ]

step "7 finalize"
trap - ERR HUP INT TERM
echo; echo "DONE. zram0 active (zstd, prio 100). Persists via $CONF + $SYSF; verify at the next planned reboot."
