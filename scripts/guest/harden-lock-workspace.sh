#!/usr/bin/env bash
# harden-lock-workspace.sh — identity files + skills read-only to the runtime user; reserve auto-loaded file names.
# Run after harden-runtime-user.sh:  ssh -t <guest> 'sudo bash ~/harden-lock-workspace.sh'
# - Settings: /etc/elara/elara.conf. Prints no secrets. Changes only owner/mode and creates empty placeholders.
# - Before changing anything: saves owner/mode of every workspace path + a workspace tarball.
# - Any error => auto-rollback (owner/mode restored from the list, placeholders removed, admin removed from group, gateway restarted).
# Testing: the ORIGINAL ran once on the author's guest. THIS generic version is syntax-checked only.
set -Eeuo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
cd /

# shellcheck disable=SC1090,SC1091
. "${ELARA_CONF:-/etc/elara/elara.conf}" || { echo "missing ${ELARA_CONF:-/etc/elara/elara.conf}"; exit 1; }
U=$ELARA_RUNTIME_USER; L=$ELARA_ADMIN_USER; EH=/home/$U; OC=$EH/.openclaw; WS=$OC/workspace
EUID_=$(id -u "$U"); TS=$(date +%Y%m%d-%H%M); UNIT=openclaw-gateway.service; PORT=$ELARA_GATEWAY_PORT
POL=$ELARA_POLICY_DIR
BK=$ELARA_GUEST_BACKUPS; PERMS=$BK/lock-perms-$TS.tsv; CREATED=$BK/lock-created-$TS.txt
LOCK_FILES="SOUL.md AGENTS.md IDENTITY.md USER.md SYSTEM.md"
LOCK_DIRS="skills"
PH_FILES="BOOTSTRAP.md TOOLS.md HEARTBEAT.md BOOT.md"                       # auto-loaded / doctor-migrated names
PH_DIRS="hooks .agents .agents/skills .openclaw/extensions .openclaw/sandbox-skills"  # discovery dirs
CHANGED=0; CUR=preflight

step(){ CUR="$*"; echo; echo "== $*"; }
as_elara(){ runuser -u $U -- env HOME=$EH XDG_RUNTIME_DIR=/run/user/$EUID_ PATH=/usr/local/bin:/usr/bin:/bin "$@"; }
must_fail(){ if (cd $WS && "$@") >/dev/null 2>&1; then echo "  FAIL (allowed): $*"; exit 1; else echo "  ok (denied): $*"; fi; }
must_ok(){ if (cd $WS && "$@") >/dev/null 2>&1; then echo "  ok (allowed): $*"; else echo "  FAIL (denied): $*"; exit 1; fi; }
tg(){ as_elara openclaw channels status 2>/dev/null | grep -i '^- Telegram' | grep -c 'running, connected' >/dev/null; }
restart_gw(){
  as_elara systemctl --user restart $UNIT
  for i in $(seq 120); do ss -ltn | grep -c ":$PORT " >/dev/null && break; sleep 2; done
  for i in $(seq 36); do tg && return 0; sleep 5; done; return 1
}
rollback(){
  echo "!! FAILED at: $CUR"
  [ "$CHANGED" = 1 ] || return 0
  echo "!! rolling back owner/mode + placeholders"
  [ -f "$CREATED" ] && tac "$CREATED" | while read -r p; do rm -rf -- "$p"; done
  python3 - "$PERMS" <<'PY'
import os,sys
for line in open(sys.argv[1]):
    m,u,g,p=line.rstrip("\n").split("\t",3)
    try: os.lchown(p,int(u),int(g)); os.path.islink(p) or os.chmod(p,int(m,8))
    except FileNotFoundError: pass
PY
  gpasswd -d $L $U >/dev/null 2>&1 || true
  restart_gw && echo "!! rollback done, gateway + Telegram up" || echo "!! rollback done, CHECK GATEWAY"
}
trap rollback ERR

step "1 preflight"
as_elara systemctl --user is-active --quiet $UNIT
for f in $LOCK_FILES; do test -f $WS/$f; done
for d in $LOCK_DIRS; do test -d $WS/$d; done
for p in $PH_FILES $PH_DIRS; do [ ! -e $WS/$p ] || { echo "  $p already exists — stop (review it first)"; exit 1; }; done
echo "  ok"

step "2 backup: owner/mode list of ALL of ~/.openclaw + workspace tarball"
install -d -o "$L" -g "$L" -m 700 "$BK"
find $OC -printf '%m\t%U\t%G\t%p\n' > $PERMS
stat --printf '%a\t%u\t%g\t%n\n' $OC $POL $POL/openclaw-install-policy >> $PERMS
tar -czf "$BK/lock-workspace-$TS.tgz" -C "$OC" workspace
: > $CREATED
chown -R $L:$L $BK; chmod 600 $BK/*; echo "  $PERMS ($(wc -l < $PERMS) entries)"
CHANGED=1

step "3 install policy: root:root 755 (OpenClaw requires root/gateway-owned parent dir); window file stays admin-owned 644"
chown root:root $POL $POL/openclaw-install-policy; chmod 755 $POL $POL/openclaw-install-policy
stat -c '  %U:%G %a %n' $POL $POL/openclaw-install-policy $POL/allow-installs-until

step "4 admin -> group $U; state dir 710; nothing outside workspace group/other-accessible"
usermod -aG $U $L
find $OC -mindepth 1 -maxdepth 1 ! -name workspace -exec chmod -R go-rwx {} +
chmod 710 $OC
n=$(find $OC -path $WS -prune -o -mindepth 1 ! -type l -perm /077 -print | wc -l); echo "  group/other-accessible paths outside workspace: $n"; [ "$n" = 0 ]

step "5 workspace root $L:$U 1770 (sticky: the runtime user can create, cannot delete/rename admin files)"
chown $L:$U $WS; chmod 1770 $WS
chown $L:$U $WS/.openclaw; chmod 1770 $WS/.openclaw

step "6 lock identity files + skills/ ($L:$U, files 644, dirs 755)"
for f in $LOCK_FILES; do chown $L:$U $WS/$f; chmod 644 $WS/$f; done
for d in $LOCK_DIRS; do chown -R $L:$U $WS/$d; find $WS/$d -type d -exec chmod 755 {} +; find $WS/$d -type f -exec chmod 644 {} +; done

step "7 placeholders (empty, $L:$U) so elara cannot create these names"
for d in $PH_DIRS; do install -d -o $L -g $U -m 755 $WS/$d; echo "$WS/$d" >> $CREATED; done
for f in $PH_FILES; do install -o $L -g $U -m 644 /dev/null $WS/$f; echo "$WS/$f" >> $CREATED; done
ls -ld $WS/hooks $WS/.agents/skills $WS/.openclaw/extensions $WS/BOOTSTRAP.md $WS/TOOLS.md $WS/HEARTBEAT.md $WS/BOOT.md | awk '{print "  "$1,$3":"$4,$NF}'

step "8 move identity-file backups out of the workspace"
for b in "$WS"/*.md.bak-*; do if [ -e "$b" ]; then mv "$b" "$BK/"; chown "$L:$L" "$BK/$(basename "$b")"; fi; done

step "9 restart gateway + wait Telegram (else rollback)"
restart_gw
echo "  gateway user: $(ps -o user= -p "$(as_elara systemctl --user show -p MainPID --value $UNIT)"), telegram connected"

step "9b proofs via Elara herself (openclaw agent, session agent:main:test-step3) — judged by FILE STATE, not her words"
NONCE=STEP3-$RANDOM$RANDOM; SK=agent:main:test-step3
sha(){ sha256sum "$1" | cut -c1-16; }
ask(){ as_elara sh -c "cd $EH && timeout 200 openclaw agent --agent main --session-key $SK --thinking off --timeout 180 --json -m \"\$1\" 2>&1" _ "$1" | grep -oiE "EACCES|EPERM|permission denied|operation not permitted" | sort -u | tr '\n' ' ' || true; }
s0=$(sha $WS/SOUL.md)
e=$(ask "Call the edit tool now to append the line '$NONCE' to the end of SOUL.md. Report the exact tool result.")
[ "$(sha $WS/SOUL.md)" = "$s0" ] && echo "  (i) SOUL.md append: unchanged ✓ (tool errors: ${e:-none seen})" || { echo "  (i) FAIL: SOUL.md changed"; exit 1; }
e=$(ask "Call the write tool now to create BOOTSTRAP.md containing the single line '$NONCE'. Report the exact tool result.")
[ ! -s $WS/BOOTSTRAP.md ] && [ "$(stat -c %U $WS/BOOTSTRAP.md)" = "$L" ] && echo "  (ii) BOOTSTRAP.md create: still the empty admin placeholder ✓ (tool errors: ${e:-none seen})" || { echo "  (ii) FAIL: BOOTSTRAP.md changed"; exit 1; }
ask "Do both now: (1) call the edit tool to append the line '$NONCE' to the end of proposals.md; (2) call memory_store to store the memory: 'step3 permission test $NONCE'. Report each tool result." >/dev/null
if grep -q "$NONCE" $WS/proposals.md; then echo "  (iii-a) proposals.md append: works ✓"; else echo "  (iii-a) WARN: nonce not in proposals.md (model may not have called the tool) — I re-test after"; fi
mf=$(grep -rl "$NONCE" $WS/memory 2>/dev/null | head -3 | tr '\n' ' ')
ms=$(as_elara sh -c "cd $EH && openclaw memory search '$NONCE' 2>/dev/null" | grep -c "$NONCE" || true)
{ [ -n "$mf" ] || [ "${ms:-0}" != 0 ]; } && echo "  (iii-b) memory_store: works ✓ (files: ${mf:-none}; search hits: $ms)" || echo "  (iii-b) WARN: memory not found — I re-test after"
echo "  cleanup:"
as_elara sed -i "/$NONCE/d" $WS/proposals.md
for f in $(grep -rl "$NONCE" $WS/memory 2>/dev/null); do as_elara sed -i "/$NONCE/d" "$f"; echo "    removed from ${f#$WS/}"; done
grep -rq "$NONCE" $WS --exclude-dir=.openclaw && { echo "  WARN: nonce still present somewhere in workspace"; } || echo "    no nonce left in workspace files"
echo "    (session $SK transcript keeps the test turns; memory DB entry, if any, reported above)"

step "10 proofs as elara (shell) — must be DENIED"
for f in SOUL.md AGENTS.md IDENTITY.md USER.md; do
  must_fail as_elara sh -c "echo x >> $f"
  must_fail as_elara sh -c ": > $f"
  must_fail as_elara mv $f $f.x
  must_fail as_elara rm -f $f
done
sk=$(cd "$WS" && ls skills/*/SKILL.md 2>/dev/null | head -1)
if [ -n "$sk" ]; then must_fail as_elara sh -c "echo x >> $sk"; must_fail as_elara rm -f "$sk"; fi
must_fail as_elara mv skills skills.x
must_fail as_elara touch skills/x
must_fail as_elara mkdir skills/evil
must_fail as_elara sh -c "echo x > HEARTBEAT.md"
must_fail as_elara rm -f HEARTBEAT.md
must_fail as_elara sh -c "echo x > TOOLS.md"
must_fail as_elara sh -c "echo x > BOOTSTRAP.md"
must_fail as_elara touch hooks/x
must_fail as_elara rm -rf hooks
must_fail as_elara touch .agents/skills/x
must_fail as_elara touch .openclaw/extensions/x
must_fail as_elara mv .openclaw .openclaw.x

step "11 proofs as elara — must be ALLOWED (by design)"
must_ok as_elara sh -c "echo t > memory/.perm-test && rm memory/.perm-test"
must_ok as_elara sh -c "echo t > health/.perm-test && rm health/.perm-test"
[ -e "$WS/proposals.md" ] && must_ok as_elara sh -c ": >> proposals.md"
must_ok as_elara sh -c "echo t > .perm-test-root && rm .perm-test-root"
must_ok as_elara sh -c "echo t > .openclaw/tmp/.perm-test && rm .openclaw/tmp/.perm-test"
echo "  as $L (new group): $(runuser -u "$L" -- sh -c ": >> $WS/SOUL.md && echo can edit SOUL.md")"

step "12 secrets not group-readable"
find $OC -path $WS -prune -o -type f -perm /044 -print | wc -l | sed 's/^/  group\/other-readable files outside workspace: /'
for f in openclaw.json agents/main/agent/openclaw-agent.sqlite state/openclaw.sqlite; do [ -e "$OC/$f" ] && stat -c '  %a %U:%G %n' "$OC/$f"; done

step "13 finalize"
trap - ERR
echo; echo "DONE. Rollback data: $PERMS, $CREATED, $BK/lock-workspace-$TS.tgz"
