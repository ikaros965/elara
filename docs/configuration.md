# Configuration

Three places hold settings. None of them holds a secret except the secrets file, which never leaves the guest.

| What | File | Notes |
|---|---|---|
| Script settings (names, paths, ports) | `~/.config/elara/elara.conf` on the Mac, `/etc/elara/elara.conf` in the guest | from `scripts/elara.conf.example` |
| OpenClaw settings | `~runtime/.openclaw/openclaw.json` | see `templates/openclaw.example.json5` |
| Keys and tokens | `~runtime/.config/openclaw-secrets/secrets.json` (600, folder 700) | layout in `templates/secrets.example.json` |
| Alert-bot token | macOS Keychain item `ALERT_KEYCHAIN_ITEM` | entered by hidden prompt |

## OpenClaw settings that matter for safety
Apply them with `openclaw config set` (one value) or `openclaw config patch --file x.json5 --dry-run` first, then
without `--dry-run`. Patches validate before they write, and many changes apply without a restart.

- `channels.telegram.dmPolicy: "allowlist"` and `allowFrom`: only you can instruct the assistant.
- `tools.allow` / `tools.deny`: list real tool names only. A long list of names that don't exist makes the policy
  look stronger than it is. Check what a fresh session actually gets (operations.md).
- `tools.fs.workspaceOnly: true`: file tools can't leave the workspace.
- `security.installPolicy.exec`: the install policy script; installs are blocked unless the update script opens a
  short maintenance window.
- `update.checkOnStart: false`, `update.auto.enabled: false`: no unattended updates.
- `agents.defaults.skills`: an explicit skill list, so an update can't enable new skills.
- `tts.auto: "inbound"` and `tts.modelOverrides.enabled: false`: see lessons.md ("Voice replies"). Leave the `tts` tool out of
  `tools.allow`: together with automatic TTS it gives two voice notes.
- Provider timeouts (`models.providers.<id>.timeoutSeconds`): bound hangs per provider; see lessons.md.

## Keys as SecretRefs
OpenClaw can read each key from a file instead of the config:
```json5
secrets: { providers: { elarafile: { source: "file", path: "/home/<runtime>/.config/openclaw-secrets/secrets.json", mode: "json" } } },
channels: { telegram: { botToken: { source: "file", provider: "elarafile", id: "/telegram/botToken" } } },
```
- The file must be private (600), a single hard link, and owned by the gateway user. Its folder is 700.
- `openclaw secrets audit --check` reports plaintext keys (rc 1) and references that don't resolve (rc 2).
- `openclaw secrets reload` applies new API keys without a restart; the bot token and gateway token need a restart
  (`elara-key-set.sh` handles both).
- **This is not process isolation.** The assistant runs as the same user. It's kept away from the file by having
  no shell tool and file tools limited to the workspace.
- Keep the file **outside `~/.openclaw`**, so the daily backup never contains keys. The cost: a rebuild needs every
  key re-entered from your password manager.

## Scheduled jobs
See `templates/cron.example.json`. Give every job an explicit `toolsAllow` list and timezone, and keep the number
of jobs small on free tiers.
