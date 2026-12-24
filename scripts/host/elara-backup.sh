#!/bin/bash
# elara-backup.sh — daily encrypted copy of the runtime user's ~/.openclaw (minus browser, tmp and cache folders) on the Mac.
#   elara-backup.sh          back up now (launchd ai.elara.backup, daily)
#   elara-backup.sh --new-key   setup, once: create the backup key. Never replaces one; no other run creates one.
#   elara-backup.sh --test   restore test: decrypt the newest copy into a temp folder, verify, delete it.
#                            Never touches the VM. Any failure exits non-zero and notifies.
# The key is random, created once from /dev/urandom into $ELARA_BACKUP_KEY (600) and passed to openssl through a
# file descriptor, never on a command line. Keep a copy of it OFF this Mac (password manager).
# Provider keys are NOT in this backup if you keep them in the SecretRef file outside ~/.openclaw (recommended).
# Testing: the ORIGINAL ran daily on the author's Mac. THIS generic version is syntax-checked and stub-tested only
# (tests/stub-test.sh backup: B1-B10, fake ssh and fake data).
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh" 2>/dev/null || . "$HOME/.local/libexec/elara/lib/common.sh"
elara_load_conf || exit 2
export ELARA_LOG_TAG=backup
DEST=${BK_DEST:-$ELARA_BACKUP_DIR}; KEY=${BK_KEY:-$ELARA_BACKUP_KEY}; KEEP=${ELARA_BACKUP_KEEP:-7}
LIMIT=${BK_LIMIT:-900}   # seconds for the whole copy from the VM; a normal one takes well under a minute
DM=${BK_DM:-$(dirname "$0")/elara-deadman.sh}
RU=$ELARA_RUNTIME_USER
umask 077; mkdir -p "$DEST" "$(dirname "$KEY")"
if [ "${1:-}" = "--new-key" ]; then   # set -C: never replaces a file that exists
  if (set -C; head -c 48 /dev/urandom | base64 > "$KEY") 2>/dev/null && [ -s "$KEY" ]; then
    echo "created $KEY - copy it to your password manager now. It can't open backups made with another key."; exit 0
  else echo "not created: $KEY exists already or can't be written"; exit 1; fi
fi
if [ ! -s "$KEY" ]; then
  elara_log "FAILED: backup key $KEY is missing"
  bash "$DM" --notify "Elara backup STOPPED: the backup key is missing on this Mac. Put your saved copy back in $KEY"; exit 1
fi
dec(){ openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass fd:3 3<"$KEY" -in "$1"; }

if [ "${1:-}" = "--test" ]; then
  tfail(){ elara_log "RESTORE TEST FAILED: $*"; bash "$DM" --notify "Elara backup restore test FAILED: $*"; exit 1; }
  f=$(find "$DEST" -maxdepth 1 -name 'elara-*.enc' -print0 2>/dev/null | xargs -0 ls -1t 2>/dev/null | head -1)
  [ -n "$f" ] || tfail "no backup found"
  (cd "$DEST" && shasum -a 256 -c "$(basename "$f").sha256" >/dev/null 2>&1) || tfail "checksum mismatch on $(basename "$f")"
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  dec "$f" | tar -xzf - -C "$T" || tfail "decrypt/extract failed for $(basename "$f")"
  for must in openclaw.json workspace/AGENTS.md; do [ -e "$T/$must" ] || tfail "missing $must"; done
  bad=$(find "$T" -name '*.sqlite' | while read -r db; do
    r=$(python3 -c 'import sqlite3,sys;print(sqlite3.connect(sys.argv[1]).execute("pragma integrity_check").fetchone()[0])' "$db" 2>&1)
    [ "$r" = ok ] || echo "${db#"$T"/}"; done)
  [ -z "$bad" ] || tfail "SQLite integrity check failed: $bad"
  elara_log "restore test OK: $(basename "$f"), $(find "$T" -type f | wc -l | tr -d ' ') files"
  exit 0
fi

[ -e "$ELARA_HOLD.battery" ] && { elara_log "VM paused for low battery; skip"; exit 0; }
out="$DEST/elara-$(date +%Y%m%d-%H%M).tar.gz.enc"; tmp="$out.part"
# The guest side copies ~/.openclaw, takes consistent online SQLite snapshots, and streams a tar.gz to stdout.
elara_limit "$LIMIT" ssh -o BatchMode=yes -o ConnectTimeout=10 "$ELARA_SSH_HOST" "cd / && sudo -n -u $RU -H timeout -k 10 $LIMIT bash -s" <<'GUEST' \
  | openssl enc -aes-256-cbc -salt -pbkdf2 -iter 200000 -pass fd:3 3<"$KEY" -out "$tmp"
set -e; S=$(mktemp -d); trap 'rm -rf "$S"' EXIT; cd ~/.openclaw
# ONE list decides what is left out, for the files and for the SQLite snapshots: ./browser, ./tmp, and folders that are
# caches by their exact name. Never by a pattern like *cache*, and never inside ./workspace (the assistant's notes).
keep(){ find . \( -path ./browser -o -path ./tmp -o \( -type d \( -name cache -o -name .cache \) ! -path './workspace/*' \) \) -prune -o "$@"; }
keep ! -name '*.sqlite' ! -name '*.sqlite-wal' ! -name '*.sqlite-shm' -print0 | tar --no-recursion --null -cf - -T - | tar -xf - -C "$S"
keep -name '*.sqlite' -print | while read -r f; do
  [ -f "$f" ] || continue   # follows links: a linked database is stored as a real file
  python3 -c 'import sqlite3,sys;s=sqlite3.connect("file:"+sys.argv[1]+"?mode=ro",uri=True);d=sqlite3.connect(sys.argv[2]);s.backup(d);d.close()' "$f" "$S/$f"
done
tar -czf - -C "$S" .
GUEST
rc=$?
if [ "$rc" -ne 0 ] || [ ! -s "$tmp" ]; then rm -f "$tmp"; case $rc in 124|142) why="timed out after $LIMIT s";; *) why="rc=$rc";; esac; elara_log "FAILED ($why)"; bash "$DM" --notify "Elara backup FAILED $(date +%F) ($why)"; exit 1; fi
mv "$tmp" "$out"; (cd "$DEST" && shasum -a 256 "$(basename "$out")" > "$(basename "$out").sha256")
find "$DEST" -maxdepth 1 -name 'elara-*.enc' -print0 | xargs -0 ls -1t | tail -n +$((KEEP+1)) | while read -r old; do rm -f "$old" "$old.sha256"; done
elara_log "ok: $(basename "$out") $(du -h "$out" | cut -f1)"
