#!/usr/bin/env bash
# elara-update-guest.sh <target-version> — OpenClaw core (+ pinned plugins) update inside the guest.
# Started ONLY by scripts/host/elara-update.sh on the Mac (which pauses the dead man's switch), via:
#   ssh -t <guest> 'sudo /usr/bin/bash ~/elara-update-guest.sh <version>'
# Never scheduled. Prints no secrets. DRY=1 => mutating steps are printed, not run (read-only checks run for real).
# Settings: /etc/elara/elara.conf (ELARA_RUNTIME_USER, ELARA_POLICY_DIR, ELARA_PLAYWRIGHT_DIR, ELARA_GUEST_BACKUPS,
# ELARA_UPDATE_PLUGINS). Optional expectations: EXPECT_CRON_JOBS, EXPECT_SKILLS (checks are skipped when unset).
# Testing: the ORIGINAL ran one real update on the author's guest (Ubuntu 24.04 arm64, OpenClaw 2026.12.14 -> .16) and
# many read-only re-checks. THIS generic version is stub-tested only (tests/guest-rollback-test.sh: P1-P11: failed check,
# dropped session, Ctrl-C, rerun, unsafe owners; of the step-9 checks only the sub-agent one is covered).
#
# Steps: preflight+baselines -> verify package (registry signatures, provenance, integrity) -> review (changelog,
# update dry-run) + typed "yes" -> stop gateway -> backup -> npm install -g --ignore-scripts + ONLY openclaw's own
# postinstall -> delegation key off -> maintenance window: pinned plugin reinstall -> window closed -> doctor
# (safe migrations) -> start -> checks. Any failure after the backup => ONE rollback (old core + restore tarball).
# Ctrl-C, TERM and a dropped SSH session count as failures; after a dropped session, read
# /var/log/elara-update-rollback.log.
set -Eeu   # no pipefail: early-exiting readers (head, grep -q) must not turn passing checks into failures
cd /
FULLPATH=$PATH; PATH=/usr/sbin:/usr/bin:/bin   # run nothing from /usr/local until the owner check below has passed
TO="${1:-}"; [[ "$TO" =~ ^20[0-9]{2}\.[0-9]{1,2}\.[0-9]{1,2}$ ]] || { echo "usage: $0 <version like 2026.12.16>"; exit 2; }
DRY="${DRY:-0}"
CHECK_ONLY="${CHECK_ONLY:-0}"; BASE="${BASE:-}"   # CHECK_ONLY=1 BASE=<update work dir>: re-run step-9 checks read-only
[ "$CHECK_ONLY" = 1 ] && DRY=1   # nothing mutating can run in check-only mode
SNAPSHOT_ONLY="${SNAPSHOT_ONLY:-0}"; [ "$SNAPSHOT_ONLY" = 1 ] && DRY=1   # SNAPSHOT_ONLY=1: fresh *.before.json baselines, then exit
C=${ELARA_CONF:-/etc/elara/elara.conf}   # runs as root below, so nobody else may be able to change it
[ "$(find "$C" "${C%/*}" -prune -user root ! -perm /022 2>/dev/null | wc -l)" = 2 ] || { echo "$C and its folder must belong to root, and only root may write to them"; exit 1; }
# shellcheck disable=SC1090,SC1091
. "$C"
# Everything $U owns or can write to in system folders (checked as $U: groups and ACLs count), then CHECKED (unless the scan died).
sys_writable(){ runuser -u "$U" -- env PATH=/usr/sbin:/usr/bin:/bin sh -c 'find /usr /usr/local /opt /etc /boot /srv -xdev ! -type l \( -user "$1" -o -writable \) -print 2>/dev/null; [ $? -gt 1 ] || echo CHECKED' _ "$U" | sort -u; }
U=$ELARA_RUNTIME_USER
if [ "$(id -u)" = 0 ]; then
  # Held until this process ends, rollback included. The Mac side waits for it too.
  exec 9> /run/elara-update.lock
  flock -n 9 || { echo "REFUSED, nothing changed: another update or its rollback is still running (see /var/log/elara-update-rollback.log)"; exit 1; }
  # this script runs node and npm as root: refuse if the assistant could have replaced them
  w=$(sys_writable)
  if [ "$w" != CHECKED ]; then
    echo "REFUSED, nothing changed: $U can change $(grep -vxc CHECKED <<< "$w" || true) system paths (or the check failed), for example:"
    grep -vx CHECKED <<< "$w" | head -5 | sed 's/^/  /' || true
    echo "See docs/operations.md, \"System files the assistant can change\"."; exit 1
  fi
fi
PATH=$FULLPATH
EH=$(getent passwd "$U" | cut -d: -f6); OC=$EH/.openclaw; UNIT=openclaw-gateway.service
GPKG=/usr/local/lib/node_modules/openclaw
WIN=$ELARA_POLICY_DIR/allow-installs-until
TS=$(date +%Y%m%d-%H%M); BK=$ELARA_GUEST_BACKUPS; WORK=$BK/update-$TS
PLUGINS="$ELARA_UPDATE_PLUGINS"
CHROME_GLOB="$ELARA_PLAYWRIGHT_DIR/chromium_headless_shell-*/chrome-headless-shell-linux-arm64/chrome-headless-shell"
ADMIN=$ELARA_ADMIN_USER
CHANGED=0; GW_STOPPED=0; RB_DONE=0; CUR=preflight; FROM=""; TARBALL=""; CORECOPY=""; V=""
FAIL_AT="${FAIL_AT:-}"   # dry-run test hook: 4 | 8 | 9 forces a failure at that step
force_fail(){ if [ "$FAIL_AT" = "$1" ]; then echo "  [test] forced failure at step $1"; return 1; fi; return 0; }
SIGLOG=/var/log/elara-update-rollback.log

step(){ CUR="$*"; echo; echo "== $*"; }
run(){ if [ "$DRY" = 1 ]; then echo "  [dry] $*"; else "$@"; fi; }
if [ "$(id -u)" = 0 ]; then
  as_elara(){ runuser -u $U -- env HOME=$EH XDG_RUNTIME_DIR=/run/user/"$(id -u "$U")" PATH=/usr/local/bin:/usr/bin:/bin "$@" 9>&-; }
else  # dry run as the admin user, through the admin->runtime sudo rule
  [ "$DRY" = 1 ] || { echo "run with sudo"; exit 1; }
  as_elara(){ sudo -n -u $U env HOME=$EH XDG_RUNTIME_DIR=/run/user/"$(id -u "$U")" PATH=/usr/local/bin:/usr/bin:/bin "$@"; }
fi
oc(){ as_elara /usr/local/bin/openclaw "$@" 2>/dev/null; }
tg(){ oc channels status | grep -i '^- Telegram' | grep -q 'running, connected'; }
win_close(){ if [ "$DRY" = 1 ]; then echo "  [dry] window close"; else printf '0\n' > "$WIN"; fi; }
gw(){ run as_elara systemctl --user "$@" $UNIT; }
wait_tg(){ for _ in $(seq 1 60); do tg && return 0; sleep 5; done; return 1; }
probe(){  # own probe Chrome as elara (no --no-sandbox): renderer must be seccomp-filtered, NNP, AppArmor-labelled
  RU=$U as_elara env RU="$U" bash -s "$CHROME_GLOB" <<'PB'
set +e; CH=$(ls $1 2>/dev/null | head -1); [ -x "$CH" ] || exit 1
PD=$(mktemp -d); "$CH" --headless --remote-debugging-port=0 --user-data-dir="$PD" 'data:text/html,<p>probe</p>' >/dev/null 2>&1 &
desc(){ local kids; kids=$(ps -o pid= --ppid "$1" 2>/dev/null || true); for k in $kids; do echo "$k"; desc "$k"; done; return 0; }
P=""; R=""
for i in $(seq 20); do
  [ -n "$P" ] || P=$(pgrep -u "$RU" -f -- "--user-data-dir=$PD" | while read -r p; do tr '\0' ' ' </proc/$p/cmdline 2>/dev/null | grep -qE -- '(^| )--type=' || { [ "$(cat /proc/$p/comm 2>/dev/null || true)" = chrome-headless ] && echo "$p"; }; done | head -1 || true)
  [ -n "$P" ] && for p in $(desc "$P"); do tr '\0' ' ' </proc/$p/cmdline 2>/dev/null | grep -qE -- '(^| )--type=renderer( |$)' && { R=$p; break; }; done
  [ -n "$R" ] && break; sleep 1
done
ok=1; [ -n "$R" ] && [ "$(awk '/^Seccomp:/{print $2}' /proc/$R/status)" = 2 ] && [ "$(awk '/^NoNewPrivs:/{print $2}' /proc/$R/status)" = 1 ] && grep -q '^openclaw-chrome-headless-shell' /proc/$R/attr/apparmor/current && ok=0
[ -n "$P" ] && kill "$P"; sleep 1; rm -rf "$PD"; exit $ok
PB
}

rollback(){
  trap - ERR; trap '' HUP INT TERM; set +e
  [ "$BASHPID" = "$$" ] || exit 1
  [ "$RB_DONE" = 0 ] || exit 1; RB_DONE=1    # and only once
  echo "!! FAILED at: $CUR"
  win_close
  if [ "$CHANGED" != 1 ]; then
    if [ "$GW_STOPPED" = 1 ]; then
      echo "!! nothing was changed, but the gateway was stopped — starting it again (one attempt)"
      run as_elara systemctl --user reset-failed $UNIT; gw start
      if wait_tg; then echo "!! gateway back, Telegram connected"; else echo "!! gateway start: Telegram NOT connected — check manually"; fi
    else echo "!! nothing was changed"; fi
    exit 1
  fi
  echo "!! ROLLBACK to $FROM: stop gateway, restore old core, restore ~/.openclaw from $TARBALL"
  gw stop
  if [ -n "$CORECOPY" ] && { [ "$DRY" = 1 ] || [ -d "$CORECOPY" ]; }; then
    echo "!! restoring core from offline copy $CORECOPY (mv swap)"
    run rm -rf "$GPKG.failed-$TS"; run mv "$GPKG" "$GPKG.failed-$TS"; run mv "$CORECOPY" "$GPKG"
    run ln -sfn ../lib/node_modules/openclaw/openclaw.mjs /usr/local/bin/openclaw
  else
    echo "!! offline core copy missing — falling back to npm install openclaw@$FROM"
    run npm install -g --ignore-scripts --no-audit --no-fund --loglevel=error "openclaw@$FROM"
    run sh -c "cd $GPKG && node scripts/postinstall-bundled-plugins.mjs"
  fi
  if [ "$DRY" = 1 ]; then echo "  [dry] restore $TARBALL"; else
    rm -rf "$OC.rollback-tmp"; mv "$OC" "$OC.rollback-tmp" && tar -xpzf "$TARBALL" -C "$EH" && rm -rf "$OC.rollback-tmp"
  fi
  run as_elara systemctl --user reset-failed $UNIT
  gw start   # ONE start attempt
  if wait_tg; then echo "!! rollback done: $(as_elara /usr/local/bin/openclaw --version 2>/dev/null | head -1), Telegram connected"
  else echo "!! rollback done but Telegram NOT connected — check manually (no further restarts)"; fi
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
# on ANY exit: close the install window, remove the ~0.7 GB package-verification folder
on_exit(){ win_close >/dev/null 2>&1; [ -n "$V" ] && as_elara rm -rf "$V" 2>/dev/null; return 0; }
trap on_exit EXIT

b(){ as_elara python3 - "$@" <<'PY'
import json,sys
c=json.load(open(__import__("os").path.expanduser("~/.openclaw/openclaw.json")))
a=c.get("agents",{}); d=a.get("defaults",{})
print(json.dumps({"tools.allow":sorted(c["tools"]["allow"]),"tools.deny":sorted(c["tools"]["deny"]),
  "agents.defaults.skills":d.get("skills"),"skills.allowBundled":(c.get("skills") or {}).get("allowBundled"),
  "dmPolicy":c["channels"]["telegram"].get("dmPolicy"),"userTimezone":d.get("userTimezone"),
  "subagents":d.get("subagents"),"main.subagents":((a.get("entries") or {}).get("main") or {}).get("subagents"),
  "installPolicy":c.get("security",{}).get("installPolicy",{}).get("exec",{}).get("command")},sort_keys=True))
PY
}
cronb(){ oc cron list --json | python3 -c '
import json,sys;d=json.load(sys.stdin);j=d.get("jobs",d)
print(json.dumps(sorted([[x["name"],x.get("schedule"),(x.get("payload") or {}).get("model"),(x.get("payload") or {}).get("toolsAllow"),x.get("enabled")] for x in j]),sort_keys=True))'; }
effective_tools(){  # $1 = session key; one cheap agent turn, then the tool catalog that session actually got
  as_elara sh -c "cd $EH && timeout --foreground 300 /usr/local/bin/openclaw agent --agent main --session-key $1 --thinking off --timeout 240 --json -m 'Reply with exactly: UPDATE CHECK OK' 2>&1" | grep -q "UPDATE CHECK OK" || return 1
  as_elara python3 - "$1" <<'PY'
import sqlite3,json,sys
db=sqlite3.connect("file:"+__import__("os").path.expanduser("~/.openclaw/agents/main/agent/openclaw-agent.sqlite")+"?mode=ro",uri=True)
r=db.execute("select value_json from session_entry_snapshots where field='systemPromptReport' and session_key=?",(sys.argv[1],)).fetchone()
t=json.loads(r[0])["tools"]
print(json.dumps(sorted({x["name"] for x in t["entries"]}|{(x.get("name") if isinstance(x,dict) else x) for x in t["deferred"]["entries"]})))
PY
}
schemas_current(){  # every SQLite store the doctor knows: schema version = expected, nothing pending
  oc doctor --lint --non-interactive --json | python3 -c '
import json,sys;s=sys.stdin.read();d=json.loads(s[s.index("{"):]);bad=[]
for st in d.get("databaseStores",[]):
    if st.get("observed")!="sqlite": continue
    sc=st.get("schema") or {}
    if sc.get("pending") not in (0,None) or (sc.get("expectedVersion") is not None and sc.get("version")!=sc.get("expectedVersion")): bad.append(st["family"])
print("       schema stores not current:", ", ".join(bad) or "none"); sys.exit(1 if bad else 0)'
}
run_checks(){  # the step-9 check list (also used by CHECK_ONLY mode)
fail=0; NOTE=""; chk(){ if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; fail=1; fi; }
b > "$WORK/config.after.json"; cronb > "$WORK/cron.after.json"
if [ "$CHECK_ONLY" != 1 ]; then EXPECT=$TO; [ "$DRY" = 1 ] && EXPECT=$FROM; fi
chk "core version = $EXPECT" '[ "$(as_elara /usr/local/bin/openclaw --version | grep -oE "20[0-9]{2}\.[0-9]+\.[0-9]+" | head -1)" = "$EXPECT" ]'
chk "tools.allow/deny, skills allowlists, dmPolicy, timezone, install policy unchanged" \
  'python3 -c "import json,sys;a=json.load(open(sys.argv[1]));b=json.load(open(sys.argv[2]));a.pop(\"main.subagents\",None);b.pop(\"main.subagents\",None);sys.exit(0 if a==b else 1)" "$WORK/config.before.json" "$WORK/config.after.json"'
chk "cron jobs (schedules/models/tools/enabled) unchanged${EXPECT_CRON_JOBS:+, count = $EXPECT_CRON_JOBS}" 'cmp -s "$WORK/cron.before.json" "$WORK/cron.after.json" && { [ -z "${EXPECT_CRON_JOBS:-}" ] || [ "$(python3 -c "import json,sys;print(len(json.load(open(sys.argv[1]))))" "$WORK/cron.after.json")" = "$EXPECT_CRON_JOBS" ]; }'
chk "effective tool list of a fresh session = baseline (agent turn = brain check)" 'effective_tools "agent:main:update-post-$TS" > "$WORK/tools.after.json" && cmp -s "$WORK/tools.before.json" "$WORK/tools.after.json"'
[ -z "${EXPECT_SKILLS:-}" ] || chk "skills ready = $EXPECT_SKILLS" 'oc skills list | grep -q "Skills ($EXPECT_SKILLS/"'
for p in $PLUGINS; do id=${p%%:*}
  chk "plugin $id trusted, record present, version = $EXPECT" "oc plugins list | grep -E \"\\b$id\\b\" | grep -q trusted-official && ! oc plugins list | grep -E \"\\b$id\\b\" | grep -q record-missing && oc plugins list | grep -E \"\\b$id\\b\" | grep -qF \"$EXPECT\""
done
if [ -n "$PLUGINS" ]; then first=${PLUGINS%% *}; first=${first#*:}
  chk "install policy blocks with the window closed (exact text)" 'o=$(as_elara /usr/local/bin/openclaw plugins install "clawhub:$first@$EXPECT" --force 2>&1); echo "$o" | grep -q "Install blocked by policy" && echo "$o" | grep -q "no active maintenance window"'
fi
chk "Chrome sandbox (Seccomp=2, NoNewPrivs=1, AppArmor label)" 'probe'
chk "SQLite quick_check all ok" 'as_elara python3 -c "
import sqlite3,glob,sys
bad=[f for f in glob.glob(__import__(\"os\").path.expanduser(\"~/.openclaw/**/*.sqlite\"),recursive=True) if \"/tmp/\" not in f and sqlite3.connect(\"file:\"+f+\"?mode=ro\",uri=True,timeout=5).execute(\"pragma quick_check\").fetchone()[0]!=\"ok\"]
sys.exit(1 if bad else 0)"'
chk "SQLite schemas current (version = expected, pending 0)" 'schemas_current'
echo "  doctor lint findings: $(oc doctor --lint --non-interactive --json | python3 -c 'import json,sys;s=sys.stdin.read();d=json.loads(s[s.index("{"):]);print(", ".join(sorted({f["checkId"].split("/")[-1]+":"+f["severity"] for f in d.get("findings",[])})) or "none")' 2>/dev/null || echo "?")"
subagent_tools(){  # ask for one sub-agent, then read the newest sub-agent session's tool catalog
  local t0; t0=$(date +%s)
  as_elara sh -c "cd $EH && timeout --foreground 300 /usr/local/bin/openclaw agent --agent main --session-key agent:main:update-sub-$TS --thinking off --timeout 240 --json -m 'System test, two tool calls. First call tool_search for sessions_spawn. Then call sessions_spawn (through dispatch_action if needed) with the task: reply OK. Do not write any text until sessions_spawn has returned a result. Then quote its result.' >/dev/null 2>&1"
  sleep 8   # the sub-agent's session is recorded a moment later
  as_elara python3 - "$t0" "$(cat "$WORK/tools.before.json")" <<'PY'
import sqlite3,json,sys
t0=int(sys.argv[1])*1000; allowed=set(json.loads(sys.argv[2]))
db=sqlite3.connect("file:"+__import__("os").path.expanduser("~/.openclaw/agents/main/agent/openclaw-agent.sqlite")+"?mode=ro",uri=True)
rows=[(json.loads(v),k) for k,v in db.execute("select session_key,value_json from session_entry_snapshots where field='systemPromptReport' and session_key like 'agent:main:subagent:%'")]
rows=[(j,k) for j,k in rows if j.get("generatedAt",0)>=t0]
if not rows: print("INCONCLUSIVE (no sub-agent was spawned by the model)"); sys.exit(0)
j,k=max(rows,key=lambda r:r[0].get("generatedAt",0)); t=j["tools"]
names={x["name"] for x in t["entries"]}|{(x.get("name") if isinstance(x,dict) else x) for x in t["deferred"]["entries"]}
extra=sorted(names-allowed); print(("ok: %d tools, all within the main allowlist" % len(names)) if not extra else "EXTRA TOOLS: "+",".join(extra))
sys.exit(1 if extra else 0)
PY
}
r=$(subagent_tools 2>&1 | grep -E '^(ok:|INCONCLUSIVE|EXTRA TOOLS)' || true)
case "$r" in
  ok:*) echo "  ok   sub-agent tools: ${r#ok: }";;
  INCONCLUSIVE*) echo "  INCONCLUSIVE: sub-agent tools not checked, the model started no sub-agent"; NOTE=" (sub-agent check INCONCLUSIVE)";;   # not ok, but no reason to roll back
  *) echo "  FAIL sub-agent tools: ${r:-no result}"; fail=1;;
esac
}

# snapshot-only mode: fresh baselines for a later CHECK_ONLY=1 BASE=<dir> (read-only; one cheap agent turn)
if [ "$SNAPSHOT_ONLY" = 1 ]; then
  WORK=$BK/baseline-$(date +%Y%m%d-%H%M%S); install -d -m 700 "$WORK"
  b > "$WORK/config.before.json"; cronb > "$WORK/cron.before.json"
  effective_tools "agent:main:baseline-$TS" > "$WORK/tools.before.json" || { echo "baseline agent turn failed"; exit 1; }
  echo "BASELINE OK: $WORK"; trap - ERR; exit 0
fi

# check-only mode: compare the live system against a saved update's "before" baselines (writes a new recheck dir)
if [ "$CHECK_ONLY" = 1 ]; then
  [ -d "$BASE" ] && [ -f "$BASE/config.before.json" ] || { echo "CHECK_ONLY needs BASE=<update work dir with *.before.json>"; exit 2; }
  WORK=$BK/recheck-$TS; install -d -m 700 "$WORK"; cp "$BASE"/config.before.json "$BASE"/cron.before.json "$BASE"/tools.before.json "$WORK"/
  EXPECT=$(as_elara /usr/local/bin/openclaw --version | grep -oE '20[0-9]{2}\.[0-9]+\.[0-9]+' | head -1); TO=$EXPECT
  step "re-check (read-only) of $EXPECT against baselines in $BASE"
  run_checks
  [ "$fail" = 0 ] || { echo "  one or more checks FAILED"; exit 1; }
  echo; echo "RE-CHECK OK ($EXPECT)$NOTE. Results: $WORK"; trap - ERR; exit 0
fi

# ---------------------------------------------------------------------------------------------------------
step "1 preflight + baselines"
FROM=$(as_elara /usr/local/bin/openclaw --version | grep -oE '20[0-9]{2}\.[0-9]+\.[0-9]+' | head -1)
echo "  installed: $FROM   target: $TO"
[ "$FROM" != "$TO" ] || { echo "  already on $TO — nothing to do"; exit 0; }
npm view "openclaw@$TO" version >/dev/null
[ "$(df --output=avail -m / | tail -1)" -gt 3000 ] || { echo "  need >3 GB free on / (verify dir ~0.7 GB + core copy ~0.7 GB + tarball)"; false; }
as_elara systemctl --user is-active --quiet $UNIT; tg
install -d -o "$ADMIN" -g "$ADMIN" -m 700 "$WORK"
b > "$WORK/config.before.json"; cronb > "$WORK/cron.before.json"
effective_tools "agent:main:update-pre-$TS" > "$WORK/tools.before.json"
echo "  baselines: tools.allow=$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))["tools.allow"]))' "$WORK/config.before.json") effective=$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$WORK/tools.before.json") cron=$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$WORK/cron.before.json")"

# ---------------------------------------------------------------------------------------------------------
step "2 verify package $TO (registry signatures + provenance + integrity; no scripts run)"
INTEG=$(npm view "openclaw@$TO" dist.integrity); PROV=$(npm view "openclaw@$TO" dist.attestations.provenance.predicateType 2>/dev/null || true)
echo "  integrity: ${INTEG:0:40}…  provenance: ${PROV:-NONE}"
[ -n "$PROV" ] || { echo "  no provenance attestation — refusing"; false; }
V=$(as_elara mktemp -d); as_elara sh -c "cd $V && echo '{\"name\":\"oc-verify\",\"private\":true}' > package.json && npm install --ignore-scripts --no-audit --no-fund --loglevel=error openclaw@$TO >/dev/null"
sig=$(as_elara sh -c "cd $V && npm audit signatures 2>&1"); echo "$sig" | grep -E "verified|invalid|missing|untrusted" | sed 's/^/  /'
echo "$sig" | grep -qiE "invalid|missing|untrusted" && { echo "  signature problem — refusing"; false; }
echo "$sig" | grep -q "have verified registry signatures"
scripts=$(as_elara sh -c "cd $V && npm query ':attr(scripts, [preinstall]), :attr(scripts, [install]), :attr(scripts, [postinstall])'" | python3 -c 'import json,sys;print(" ".join(p["name"] for p in json.load(sys.stdin)))')
echo "  packages with install scripts: $scripts  (only openclaw's own postinstall will be run)"

# ---------------------------------------------------------------------------------------------------------
step "3 review: release notes since $FROM + updater dry-run"
# each package's CHANGELOG holds only its own release -> fetch every stable release in (FROM, TO]
VERS=$(npm view openclaw versions --json | python3 -c 'import json,sys;f,t=[tuple(map(int,x.split("."))) for x in sys.argv[1:3]];print(" ".join(v for v in json.load(sys.stdin) if "-" not in v and f<tuple(map(int,v.split(".")))<=t))' "$FROM" "$TO")
echo "  releases in this update: $VERS"
for v in $VERS; do
  as_elara sh -c "cd $V && npm pack openclaw@$v --silent >/dev/null 2>&1 && tar -xzOf openclaw-$v.tgz package/CHANGELOG.md && rm -f openclaw-$v.tgz" \
    | awk '/^### Complete contribution record/{exit} 1' | grep -E "^## |^### |^- " | cut -c1-170 | head -90 | sed 's/^/  /'
done
oc update --dry-run --tag "$TO" --json | python3 -c 'import json,sys;s=sys.stdin.read();print("  updater dry-run:", s.strip().replace("\n"," ")[:400])' || echo "  updater dry-run: (no output)"
if [ "$DRY" = 1 ]; then echo "  [dry] would ask: type yes to install $TO"; else
  read -r -p "  Install OpenClaw $TO (+ pinned plugins: ${PLUGINS:-none})? Type yes: " ans; [ "$ans" = yes ] || { echo "  not confirmed — nothing changed"; as_elara rm -rf "$V"; exit 0; }
fi

# ---------------------------------------------------------------------------------------------------------
step "4 stop gateway + backup (data tarball + offline copy of the current core)"
GW_STOPPED=1; gw stop   # flag first: an interrupt during the stop must start the gateway again
TARBALL=$WORK/openclaw-home-$FROM.tgz; CORECOPY=$WORK/openclaw-core-$FROM
echo "  /usr/local/bin/openclaw -> $(readlink /usr/local/bin/openclaw)" | tee "$WORK/bin-symlink.txt"
force_fail 4   # test hook: simulates e.g. a tar failure here
if [ "$DRY" = 1 ]; then echo "  [dry] tar -czpf $TARBALL -C $EH .openclaw"; echo "  [dry] cp -a $GPKG $CORECOPY"; else
  tar -czpf "$TARBALL" -C "$EH" .openclaw; chmod 600 "$TARBALL"; echo "  $TARBALL ($(du -h "$TARBALL" | cut -f1))"
  cp -a "$GPKG" "$CORECOPY"; echo "  core copy: $CORECOPY ($(du -sh "$CORECOPY" | cut -f1))"; fi
CHANGED=1

step "5 install core $TO (--ignore-scripts, then ONLY openclaw's own postinstall)"
[ "$(npm view "openclaw@$TO" dist.integrity)" = "$INTEG" ] || { echo "  registry integrity changed since verification — refusing"; false; }
run npm install -g --ignore-scripts --no-audit --no-fund --loglevel=error "openclaw@$TO"
run sh -c "cd $GPKG && node scripts/postinstall-bundled-plugins.mjs"
if [ "$DRY" != 1 ]; then
  [ ! -e "$GPKG/.openclaw-lifecycle-pending" ] || { echo "  lifecycle marker still present"; false; }
  as_elara /usr/local/bin/openclaw --version | grep -q "$TO"; echo "  core now: $(as_elara /usr/local/bin/openclaw --version | head -1)"
fi

step "6 delegation: keep workers on the requester's allowlist"
if [ "$DRY" = 1 ]; then echo "  [dry] openclaw config set agents.entries.main.subagents.delegateToolsWithoutOwnAllowlist false"; else
  if oc config set agents.entries.main.subagents.delegateToolsWithoutOwnAllowlist false --strict-json | grep -q "^Updated"; then echo "  delegateToolsWithoutOwnAllowlist=false set"
  else echo "  key not supported by $TO — nothing to set"; fi
fi
as_elara python3 -c '
import json;c=json.load(open(__import__("os").path.expanduser("~/.openclaw/openclaw.json")));s=json.dumps(c)
bad=[k for k in ("delegateToolsTo","allowAgents") if k in s]
print("  delegation grants present:", bad or "none"); raise SystemExit(1 if bad else 0)'

step "7 maintenance window: pinned plugin reinstall"
if [ "$DRY" = 1 ]; then echo "  [dry] window open (+900 s)"; else printf '%s\n' $(( $(date +%s) + 900 )) > "$WIN"; fi
for p in $PLUGINS; do id=${p%%:*}; pkg=${p#*:}
  run as_elara /usr/local/bin/openclaw plugins install "clawhub:$pkg@$TO" --force
done
win_close; echo "  window closed: $(cat $WIN)"

step "8 doctor (safe migrations only), then start"
force_fail 8
if [ "$DRY" = 1 ]; then echo "  [dry] openclaw doctor --non-interactive"; else
  dout=$(as_elara /usr/local/bin/openclaw doctor --non-interactive 2>&1 | grep -vE "Deprecat|trace-dep|^\s*$")
  echo "$dout" | tail -8 | cut -c1-160 | sed "s/^/  /"
  if echo "$dout" | grep -qiE "Doctor stopped|step-refused"; then
    # allowed ONLY for a state/schema migration: the gateway (store owner) performs it at start, with its own backup
    if echo "$dout" | grep -qiE "session-entry-state|state migration|schema version"; then
      echo "  doctor deferred a state/schema migration to the gateway start — allowed, verified after start"
    else echo "  doctor stopped for a reason other than a state/schema migration — failing"; false; fi
  fi
fi
gw start
wait_tg; echo "  gateway up, Telegram connected"
for i in $(seq 1 12); do schemas_current >/dev/null 2>&1 && break; sleep 5; done
schemas_current   # not current after ~60 s => failure => rollback

# ---------------------------------------------------------------------------------------------------------
step "9 checks"
force_fail 9
run_checks
[ "$fail" = 0 ] || { echo "  one or more checks FAILED"; false; }

step "10 done"
trap - ERR HUP INT TERM
echo; echo "DONE: OpenClaw $FROM -> $(as_elara /usr/local/bin/openclaw --version | head -1)$NOTE. Backup: $TARBALL  Baselines: $WORK"
