#!/bin/bash
# elara-pf-vnc-install.sh — close lume's VM console (VNC) port to everything except this Mac, with a pf sub-anchor.
#   Install:   sudo bash elara-pf-vnc-install.sh
#   Rollback:  sudo bash elara-pf-vnc-install.sh --rollback
# Touches ONLY pf sub-anchor com.apple/900.elara-vnc and 3 files. Never loads, reloads or flushes the main ruleset,
# /etc/pf.conf, or any Apple anchor. Rolls itself back if any step or verification fails, on Ctrl-C and if the
# Terminal window or SSH session goes away (then read /var/log/elara-pf-vnc-rollback.log). If it was installed before,
# that installation is put back.
# Why: lume 0.3.14 always starts a VNC server on all interfaces, and the macOS Application Firewall did not block it.
# Testing: the ORIGINAL ran on the author's Mac (macOS 26). THIS generic version is stub-tested only
# (tests/stub-test.sh pf: V1-V6, fake pfctl and launchctl). The port comes from ELARA_VNC_PORT in elara.conf (default 5905).
set -u
# settings: $ELARA_CONF, else the invoking user's ~/.config/elara/elara.conf (read-only; only ELARA_VNC_PORT is used)
SU_HOME=""; [ -n "${SUDO_USER:-}" ] && SU_HOME=$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')
for f in "${ELARA_CONF:-}" "${SU_HOME:+$SU_HOME/.config/elara/elara.conf}"; do
  # shellcheck disable=SC1090
  if [ -n "$f" ] && [ -r "$f" ]; then . "$f"; break; fi
done
PORT=${ELARA_VNC_PORT:-5905}
A=com.apple/900.elara-vnc
ANCH=/etc/pf.anchors/elara-vnc
HELP=/usr/local/libexec/elara-pf-vnc
PL=/Library/LaunchDaemons/ai.elara.pf-vnc.plist
LBL=ai.elara.pf-vnc
TOK=/var/run/elara-pf-vnc.token
SIGLOG=/var/log/elara-pf-vnc-rollback.log
OLD=""; TMP=$(mktemp -d /tmp/pfvnc.XXXXXX); trap 'rm -rf "$TMP"' EXIT

[ "$(id -u)" = 0 ] || { echo "Run with sudo."; exit 1; }

rollback() {
  echo "== ROLLBACK (only our anchor + our files)"
  launchctl bootout system/"$LBL" 2>/dev/null
  pfctl -a "$A" -F rules 2>/dev/null
  [ -s "$TOK" ] && pfctl -X "$(cat "$TOK")" 2>/dev/null   # release only OUR pf-enable reference
  rm -f "$PL" "$HELP" "$ANCH" "$TOK"
  echo "   anchor rules now: $(pfctl -a "$A" -sr 2>/dev/null | wc -l | tr -d ' ') (expect 0)"
  echo "== rollback done"
}
fail() {
  trap '' HUP INT TERM
  echo "!! FAILED: $*"
  if [ -n "$OLD" ]; then   # the rule was installed before this run: put exactly that back instead of removing it
    for f in "$ANCH" "$HELP" "$PL"; do cp -p "$OLD/${f##*/}" "$f"; done
    launchctl bootout system/"$LBL" 2>/dev/null; launchctl bootstrap system "$PL"; sleep 3
    if [ "$(pfctl -a "$A" -sr 2>/dev/null | grep -c 'port = ')" = 2 ] && pfctl -s info 2>/dev/null | grep -q 'Status: Enabled'; then
      echo "!! the earlier installation is back; the port is still protected"
    else echo "!! the earlier files are back, but the rule is NOT loaded now; run this script again"; fi
    exit 1
  fi
  rollback
  echo "!! port $PORT is NOT protected by pf now; run this script again"; exit 1
}
on_signal() {
  trap '' HUP INT TERM
  if [ "$1" = HUP ]; then   # the terminal is gone: log to a file
    if { : >> "$SIGLOG"; } 2>/dev/null; then exec >> "$SIGLOG" 2>&1; else exec > /dev/null 2>&1; fi
    date -u +%FT%TZ
  fi
  fail "interrupted (SIG$1)"
}
[ "${1:-}" = "--rollback" ] && { rollback; exit 0; }

echo "== 1. preflight (read-only)"
owner=$(lsof -nP -iTCP:$PORT -sTCP:LISTEN 2>/dev/null | awk 'NR>1{print $1}' | sort -u | tr '\n' ' ')
if [ -n "$owner" ] && [ "$owner" != "lume " ]; then echo "port $PORT is used by: $owner -> abort"; exit 1; fi
echo "   port $PORT: ${owner:-free}"
echo "   pf: $(pfctl -s info 2>/dev/null | grep -m1 -o 'Status: [A-Za-z]*')"
pfctl -sr 2>/dev/null | grep -q 'anchor "com.apple/\*"' || { echo "main ruleset has no anchor \"com.apple/*\" -> our anchor would never be evaluated -> abort (nothing changed)"; exit 1; }
echo "   main ruleset references anchor com.apple/*: yes"
pfctl -a com.apple -sA 2>/dev/null > "$TMP/apple-before"; echo "   Apple sub-anchors now: $(tr '\n' ' ' < "$TMP/apple-before")"

echo "== 2. write + syntax-check the anchor (pfctl -n = parse only, loads nothing)"
cat > "$TMP/anchor" <<EOF
# lume's VM console (VNC): reachable from this Mac (loopback) only; dropped on Wi-Fi, the VM bridge, everything else.
pass in  quick on lo0 proto tcp from any to any port $PORT
block drop in quick proto tcp from any to any port $PORT
EOF
pfctl -n -a "$A" -f "$TMP/anchor" || { echo "syntax error -> abort (nothing changed)"; exit 1; }
echo "   syntax ok"

cat > "$TMP/helper" <<EOF
#!/bin/sh
# Loader for pf anchor $A (LaunchDaemon $LBL: at boot + every 5 min, so macOS's own
# boot-time 'pfctl -f /etc/pf.conf' can come before or after it). Touches only this anchor.
A=$A; F=$ANCH; TOK=$TOK
# Re-enable pf whenever it is off (stale token file, or 'pfctl -d' by anything), not only when the token file is missing.
if [ ! -s "\$TOK" ] || ! /sbin/pfctl -s info 2>/dev/null | grep -q 'Status: Enabled'; then
  [ -s "\$TOK" ] && /sbin/pfctl -X "\$(cat "\$TOK")" >/dev/null 2>&1   # release our old reference, if any
  /sbin/pfctl -E 2>&1 | sed -n 's/^Token : //p' > "\$TOK"
  /sbin/pfctl -s info 2>/dev/null | grep -q 'Status: Enabled' && echo "\$(date -u +%FT%TZ) pf enabled (token refreshed)" || echo "\$(date -u +%FT%TZ) WARNING: pf still NOT enabled"
fi
/sbin/pfctl -a "\$A" -f "\$F" 2>/dev/null || { echo "\$(date -u +%FT%TZ) load FAILED"; exit 1; }
n=\$(/sbin/pfctl -a "\$A" -sr 2>/dev/null | grep -c "port = $PORT")
[ "\$n" = 2 ] || echo "\$(date -u +%FT%TZ) WARNING: anchor has \$n rules (expected 2)"
EOF
cat > "$TMP/plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LBL</string>
  <key>ProgramArguments</key><array><string>$HELP</string></array>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>300</integer>
  <key>StandardOutPath</key><string>/var/log/elara-pf-vnc.log</string>
  <key>StandardErrorPath</key><string>/var/log/elara-pf-vnc.log</string>
</dict></plist>
EOF
plutil -lint "$TMP/plist" >/dev/null || { echo "plist invalid -> abort (nothing changed)"; exit 1; }
sh -n "$TMP/helper" || { echo "helper syntax error -> abort (nothing changed)"; exit 1; }

if [ -e "$ANCH" ] && [ -e "$HELP" ] && [ -e "$PL" ]; then
  mkdir "$TMP/old" && cp -p "$ANCH" "$HELP" "$PL" "$TMP/old/" || { echo "can't save the earlier installation -> abort (nothing changed)"; exit 1; }
  OLD=$TMP/old
fi
echo "== 3. install files"
trap 'on_signal HUP' HUP; trap 'on_signal INT' INT; trap 'on_signal TERM' TERM
mkdir -p /usr/local/libexec
install -o root -g wheel -m 644 "$TMP/anchor" "$ANCH"  || fail "install anchor"
install -o root -g wheel -m 755 "$TMP/helper" "$HELP"  || fail "install helper"
install -o root -g wheel -m 644 "$TMP/plist"  "$PL"    || fail "install plist"

echo "== 4. load (LaunchDaemon runs the helper now, then every 5 min)"
launchctl bootout system/"$LBL" 2>/dev/null
launchctl bootstrap system "$PL" || fail "launchctl bootstrap"
sleep 3

echo "== 5. verify"
pfctl -a "$A" -sr 2>/dev/null | sed 's/^/   /'
[ "$(pfctl -a "$A" -sr 2>/dev/null | grep -c "port = $PORT")" = 2 ] || fail "anchor rules missing"
pfctl -s info 2>/dev/null | grep -q 'Status: Enabled' || fail "pf not enabled"
pfctl -sr 2>/dev/null | grep -q 'anchor "com.apple/\*"' || fail "main ruleset lost anchor com.apple/*"
pfctl -a com.apple -sA 2>/dev/null | grep -v '900.elara-vnc' > "$TMP/apple-after"
grep -v '900.elara-vnc' "$TMP/apple-before" | diff -q - "$TMP/apple-after" >/dev/null || fail "Apple sub-anchors changed"
[ -s "$TOK" ] || fail "no pf enable token recorded"
trap - HUP INT TERM
echo "   pf enabled, 2 rules in $A, Apple anchors unchanged, LaunchDaemon $LBL loaded"
echo "== DONE. Test from the VM that the port is now closed on the Mac's Wi-Fi address (elara-deadman.sh --fw-now)."
