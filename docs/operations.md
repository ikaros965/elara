# Operations and troubleshooting

## Health check
Run these after install, after an update and after anything odd. All are read-only.
```sh
lume ls                                                     # VM "running"
ssh <guest> 'sudo -n -u <runtime> env XDG_RUNTIME_DIR=/run/user/$(id -u <runtime>) systemctl --user is-active openclaw-gateway'
ssh <guest> 'cd / && sudo -n -u <runtime> -H openclaw channels status'      # Telegram: running, connected
ssh <guest> 'cd / && sudo -n -u <runtime> -H openclaw secrets audit --check'   # rc 0
~/.local/libexec/elara/host/elara-deadman.sh --brain-now     # a model really answers
~/.local/libexec/elara/host/elara-deadman.sh --fw-now        # firewall + VNC port closed
```
**Effective tools.** The tool allowlist is only half the story; check what a fresh session really gets. The update
script does this (`effective_tools`): one cheap agent turn, then read the session's tool catalog.

**"Ready" is not "active".** After a gateway restart, systemd says `active` about 15 s before the gateway logs
`[gateway] ready` and Telegram connects. Scripts must wait for the ready signal before checking anything.

## Maintenance (VM down on purpose)
```sh
touch "$ELARA_HOLD"                                     # watchdog keeps the VM down while this exists
launchctl bootout gui/$(id -u)/ai.elara.deadman         # pause alerts
launchctl kill TERM gui/$(id -u)/ai.elara.vm            # clean guest power-off, then the watchdog waits
# ... work ...
rm "$ELARA_HOLD"; launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/ai.elara.deadman.plist
```

## Updating OpenClaw
Never automatic. Read the release notes, then run `scripts/host/elara-update.sh <version>` yourself. It verifies
the package (registry signatures, provenance, integrity), shows the notes, asks for "yes", backs up, installs,
runs checks and rolls back on any failure. `--clone` also makes a full VM clone first. `DRY=1` changes nothing.

## Rotating a key
`ssh -t <guest> 'bash ~/elara-key-set.sh <name>'`. It tests the new key before storing it. Revoke the old key
only when it says OK. For Telegram, revoke at @BotFather first, then paste the new token.

## Backups
- Daily encrypted copy on the Mac; monthly automatic restore test; 7 kept.
- The backup key is created on first run. **Copy it to your password manager.**
- Keys are not in the backup (they live outside `~/.openclaw`), so a restore onto a new guest needs them re-entered.
- Restore: decrypt (`openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass fd:3 3<keyfile -in backup.enc`), stop
  the gateway, move the old `~/.openclaw` aside, extract, start, run the health check.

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
