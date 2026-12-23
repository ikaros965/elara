# Operations and troubleshooting

Run the commands on this page in the Mac's Terminal. **Start each new Terminal window with this block**; it loads your
settings and defines `g`, which runs a command in the guest as the runtime user:
```sh
. ~/.config/elara/elara.conf
g(){ ssh "$ELARA_SSH_HOST" "cd / && sudo -n -u $ELARA_RUNTIME_USER -H env XDG_RUNTIME_DIR=/run/user/\$(id -u $ELARA_RUNTIME_USER) $*"; }
```

## Health check
Run these after install, after an update and after anything odd. All are read-only.
```sh
"$LUME_BIN" ls
g systemctl --user is-active openclaw-gateway
g openclaw channels status
g openclaw secrets audit --check && echo "no plaintext keys"
~/.local/libexec/elara/host/elara-deadman.sh --brain-now
~/.local/libexec/elara/host/elara-deadman.sh --fw-now
```
Expect: the VM `running`; `active`; Telegram `running, connected`; `no plaintext keys`; `brain ok` with a model name;
and no output from the last one (firewall on, VM console port closed).

**Effective tools.** The tool allowlist is only half the story; check what a fresh session really gets. The update
script does this (`effective_tools`): one cheap agent turn, then read the session's tool catalog.

**"Ready" is not "active".** After a gateway restart, systemd says `active` about 15 s before the gateway logs
`[gateway] ready` and Telegram connects. Scripts must wait for the ready signal before checking anything.

## Maintenance (VM down on purpose)
While the hold file exists, the watchdog keeps the VM down. This pauses the alerts and powers the guest off cleanly:
```sh
touch "$ELARA_HOLD"
launchctl bootout "gui/$(id -u)/ai.elara.deadman"
launchctl kill TERM "gui/$(id -u)/ai.elara.vm"
```
When you're done:
```sh
rm "$ELARA_HOLD"
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/ai.elara.deadman.plist
```

## Updating OpenClaw
Never automatic. Read the release notes, then run this yourself:
```sh
cd ~/elara
scripts/host/elara-update.sh <version>
```
It verifies the package (registry signatures, provenance, integrity), shows the notes, asks for "yes", backs up,
installs, runs checks and rolls back on any failure, on Ctrl-C and on a dropped connection. After a dropped
connection, wait a few minutes, then read `/var/log/elara-update-rollback.log` in the guest. `--clone` after the
version also makes a full VM clone first. `DRY=1` in front changes nothing.

### System files the assistant can change
The update runs `node` and `npm` as root, so it refuses to start while the runtime user owns or can write to anything in
`/usr`, `/opt`, `/etc`, `/boot` or `/srv`. The usual cause: Node.js was unpacked from its official archive, whose files
are stored as uid 1001, and the runtime user got that uid. **First compare the files with the official release** (the
assistant could have changed them; don't run them as root). Then, in the guest:
```sh
. /etc/elara/elara.conf
sudo /usr/bin/chown -hR --from="$ELARA_RUNTIME_USER" root:root /usr/local
sudo /usr/bin/chown -hR --from=":$ELARA_RUNTIME_USER" root:root /usr/local
```
Anything the update still lists needs a look by hand.

## VM console on Lume 0.6.0 and later
**Not tested by us** (this setup runs lume 0.3.14). From 0.6.0, `lume run --vnc disabled` starts the VM with no VNC
server at all. On those versions that is the better option: no open port is safer than a port closed by a firewall.
`--vnc disabled` can't be combined with `--vnc-port`, so in `scripts/host/elara-vm-watchdog.sh` replace
`--vnc-port "$VNC_PORT"` with `--vnc disabled`, add `--vnc disabled` to the other `lume run` line, and run
`install-launchd.sh` again. Then check that nothing listens: `lsof -nP -a -c lume -iTCP -sTCP:LISTEN` must show no
`*:<port>` line. Keep the pf rule until you've seen that. You lose the VM's screen, so SSH must work first.

## Rotating a key
```sh
ssh -t "$ELARA_SSH_HOST" 'bash ~/elara-key-set.sh <name>'
```
It tests the new key before storing it. Revoke the old key
only when it says OK. For Telegram, revoke at @BotFather first, then paste the new token.

## Backups
- Daily encrypted copy on the Mac; monthly automatic restore test; 7 kept.
- `elara-backup.sh --new-key` creates the backup key once, during setup. **Copy it to your password manager.** If the key
  goes missing, backups stop with an alert: put your saved copy back. Don't make a new one, it can't open the old backups.
- Keys are not in the backup (they live outside `~/.openclaw`), so a restore onto a new guest needs them re-entered.

### Restore
**A restore removes the workspace lock**: every restored file belongs to the runtime user, so the assistant could edit
its own rules. The last step locks it again. Don't skip it, and don't chat with the assistant before it's done.

Unpack the newest backup next to the current data (nothing is stored unencrypted on the Mac):
```sh
f=$(ls -t "$ELARA_BACKUP_DIR"/elara-*.enc | head -1); echo "$f"
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass fd:3 3<"$ELARA_BACKUP_KEY" -in "$f" | g "sh -c 'umask 077; rm -rf ~/.openclaw.restore && mkdir ~/.openclaw.restore && tar -xzf - -C ~/.openclaw.restore && ls ~/.openclaw.restore/openclaw.json ~/.openclaw.restore/workspace/AGENTS.md && echo UNPACKED'"
```
Continue only if the last line is `UNPACKED`. Swap the folders, then lock again:
```sh
launchctl bootout "gui/$(id -u)/ai.elara.deadman"
g systemctl --user stop openclaw-gateway
g "sh -c 'mv ~/.openclaw ~/.openclaw.before-restore && mv ~/.openclaw.restore ~/.openclaw'"
g systemctl --user start openclaw-gateway
sleep 60
ssh -t "$ELARA_SSH_HOST" 'sudo /usr/bin/bash ~/harden-lock-workspace.sh --relock'
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/ai.elara.deadman.plist
```
Run the health check. The old data stays in `~/.openclaw.before-restore` in the runtime user's home until you delete
it as root. `--relock` has only been tested against fake commands.

## Troubleshooting
| Symptom | Likely cause | What to do |
|---|---|---|
| "AI service couldn't accept this request (400)" | a degraded hosted model answered 400, which doesn't trigger failover | brain check shows it; move a healthy model to primary |
| Replies stop after a macOS restart | you haven't logged in yet (FileVault) | log in; the watchdog starts the VM |
| VM won't start, lume says port in use | VNC port busy | watchdog falls back to a random port; the dead man's switch alerts; free the port |
| Voice reply arrives as text with a stray word | model wrote a `[[tts:...]]` tag | `tts.modelOverrides.enabled=false` and the voice line in AGENTS.md (lessons.md) |
| Install refused | the install policy (by design) | use the update script, which opens a maintenance window |
| A check fails right after a restart | gateway not ready yet | wait for `[gateway] ready`, then retry a limited number of times |
| The assistant claims it can run commands | light models describe themselves wrongly | keep SYSTEM.md and AGENTS.md "Your setup" accurate |
