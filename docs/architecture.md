# Architecture

```
┌──────────────────────────── Mac (Apple Silicon, macOS) ─────────────────────────────┐
│  launchd user agents (run after login)                                              │
│   ai.elara.vm ───────── watchdog: keeps the VM running, clean stop, self-healing    │
│   ai.elara.deadman ──── dead man's switch: checks every 15 min, alerts only         │
│   ai.elara.battery ──── pauses the VM on low battery, resumes on power              │
│   ai.elara.backup ───── daily encrypted backup of the assistant's data (+ test)     │
│  root LaunchDaemon ai.elara.pf-vnc ── pf anchor: VM console port on loopback only   │
│                                                                                     │
│   ┌──────────────── Lume VM: Ubuntu 24.04 arm64, 3 GB ──────────────────────────┐   │
│   │  admin user (sudo with password) ── manages; owns the assistant's rules     │   │
│   │  runtime user (no sudo, no login, no SSH)                                   │   │
│   │   └─ systemd user unit: OpenClaw gateway                                    │   │
│   │        ├─ Telegram channel (DM allowlist: owner only)                       │   │
│   │        ├─ model chain: primary → fallback 1 → 2 → 3 (different backends)    │   │
│   │        ├─ tools: allowlist, no shell, files inside the workspace only       │   │
│   │        ├─ headless Chromium: own sandbox + AppArmor profile                 │   │
│   │        └─ keys: SecretRefs into one private file (not in backups)           │   │
│   └─────────────────────────────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────────────────────────┘
          │ alerts: macOS banner + a SEPARATE Telegram alert bot (token in Keychain)
          ▼
        Owner's phone
```

## Why it's built this way
- **Local first.** Personal data stays on hardware you own. No cloud server, no monthly bill.
- **A VM, not the Mac itself.** The assistant can be tricked by what it reads. In a VM, with a runtime user that
  has no sudo and no shell tool, a mistake stays small.
- **Two users in the guest.** The admin owns the assistant's identity, rules and skills; the runtime user can read
  them but not change them. The runtime user can write only memory, notes and its own state.
- **The monitor lives outside the thing it monitors.** The dead man's switch runs on the Mac, uses its own bot and
  token, and only alerts. The watchdog is the only thing that restarts the VM, so two mechanisms never fight.
- **Redundancy means different backends.** Two model names on the same hosted backend fail together. Each
  fallback must run somewhere else, and an hourly-ish "brain check" proves a model really answers.
- **No automatic updates.** Updates are a deliberate, scripted event: backup, verify the package, maintenance window,
  update, checks, automatic rollback.

## Data flow for one message
1. Telegram → gateway (polling). Only the owner's user id is accepted.
2. The gateway builds the prompt: rules from the workspace files, memory, the message.
3. The primary model answers, or the chain falls through to the next backend on errors, timeouts or 429s.
4. Tool calls run under the allowlist. Web content comes back marked as untrusted.
5. The reply goes back to Telegram; a voice note gets a spoken reply.

## What runs where
| Piece | Where | Owner | Notes |
|---|---|---|---|
| Watchdog, dead man's switch, battery guard, backup | Mac, `~/.local/libexec/elara` | you | `scripts/host/` |
| pf anchor for the VM console | Mac, root | root | `scripts/host/elara-pf-vnc-install.sh` |
| OpenClaw gateway | guest, runtime user | runtime user | installed with OpenClaw's own installer |
| Rules, identity, skills | guest workspace | admin (read-only to runtime) | `templates/workspace/` |
| Keys | guest, `~runtime/.config/openclaw-secrets/` | runtime user, 600 | `scripts/guest/elara-key-set.sh` |
| Install policy | guest, `/opt/openclaw-policy` | root | blocks installs outside a window |
