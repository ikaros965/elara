# Elara

**A template for running a private AI assistant on your own Mac: OpenClaw in a small Linux VM, reachable on
Telegram, hardened, monitored and backed up. Free tiers only, no cloud server.**

> **This is a template, not anyone's running assistant.** It contains generic scripts, placeholder rules and
> documentation distilled from one personal setup. It holds no personal data, no memory, no keys and no real
> configuration. Version 0.1: the original scripts ran on the author's machine; **these generic versions and the
> install guide have not been tested on a real machine yet** (details below).

## What it is
- **[OpenClaw](https://github.com/openclaw/openclaw)** (the assistant runtime, MIT) running in a
  **[Lume](https://github.com/trycua/cua)** VM (Ubuntu 24.04 arm64) on an Apple Silicon Mac. Neither is included
  here; you install them from their own projects.
- You talk to it on **Telegram**. It answers text and voice notes, reads photos and PDFs, searches the web and keeps
  memory notes.
- Around it, this repository adds what a 24/7 personal assistant needs: least-privilege hardening, a watchdog, an
  independent dead man's switch, encrypted backups, a safe update procedure and key rotation.

```
 Mac (launchd: watchdog · dead man's switch · battery guard · backup · pf for the VM console)
  └── Lume VM: Ubuntu 24.04 arm64, 3 GB
        └── runtime user (no sudo, no login, no shell tool)
              └── OpenClaw gateway ── Telegram (owner only)
                    ├── models: primary → 3 fallbacks on different backends
                    ├── tools: allowlist, files inside the workspace only
                    └── keys: one private file, outside the backups
 Alerts → macOS banner + a separate Telegram alert bot
```
More in [docs/architecture.md](docs/architecture.md).

## Requirements
- Apple Silicon Mac (M1 or later). Built on a **MacBook Air M3, 8 GB RAM, macOS 26**. The VM uses 3 GB, so 8 GB is
  the practical minimum; 16 GB is comfortable.
- About 30 GB free disk.
- Free accounts: Telegram (two bots: the assistant and an alert bot), Google AI Studio, NVIDIA build, Z.ai, Groq,
  Tavily. See [docs/providers.md](docs/providers.md).
- Comfort with Terminal, SSH and reading shell scripts before you run them.

## What works, and how much it was tested
**Read this carefully.** The scripts here are generic rewrites of scripts that ran on the author's Mac and its VM.
The **originals** ran on that one machine, from mid-December 2026. **These generic versions have not run on a real
machine yet:** they are syntax-checked, checked with ShellCheck, and some are tested against fake commands and fake
data (`tests/stub-test.sh`, macOS; `tests/guest-rollback-test.sh`, the guest scripts' rollback, needs bash 5 and GNU
tools).

The Mac tests pass on the author's Mac (Apple Silicon) but **haven't run on GitHub's Macs yet**: those were often not
available, so these tests are a separate weekly workflow and not part of the pull request checks. If you change a Mac
script, run them on your Mac and say so in the pull request (see CONTRIBUTING.md).

| Part | Original (author's machine) | This generic version |
|---|---|---|
| Watchdog: keeps the VM up, clean stop, recovers a powered-off guest | ran since mid-Dec 2026 | stub-tested (W1–W5) |
| Dead man's switch: VM, gateway, Telegram, missed jobs, brain check, firewall/VNC | ran since mid-Dec 2026 | stub-tested (D1–D16) |
| Daily encrypted backup + restore test | ran daily | stub-tested (B1–B10) |
| Battery guard (MacBooks) | tested once with a simulated low battery | stub-tested (G1–G8) |
| Update driver (Mac side) | drove one real update (2026.12.14 → .16) | stub-tested (U1–U9), guest side stubbed |
| Hidden-input key rotation | ran on the guest | stub-tested (K1–K9) |
| Guest update script with rollback | one real update, many re-checks | rollback and owner check stub-tested (P1–P11); its final checks mostly not |
| pf rule closing the VM console port | ran once | stub-tested (V0–V6) |
| Hardening: runtime user, workspace lock, fsck | each ran once | stub-tested (R1–R10, L1–L16, F1–F7) |
| Hardening: AppArmor, zram | each ran once | rollback stub-tested (A1–A6, Z1–Z7) |
| launchd installer | new | stub-tested (I1) |
| Install guide from zero | — | **not tested**; command blocks syntax-checked, maintenance and restore blocks stub-tested (O1–O4) |

Every script header says the same for that script.

## Known limits
- **Free-tier privacy: read this.** In our setup the primary model is a free tier whose prompts **may be read by
  human reviewers and used for training**, and several fallbacks are free trials that **forbid personal data**. Don't
  send sensitive documents to a free-tier model. Pay for a tier with better terms if your assistant handles personal
  data. Details per provider in [docs/providers.md](docs/providers.md).
- Prompt injection isn't solved; the hardening limits the damage, it doesn't prevent it.
- No start before login when FileVault is on. macOS restarts stop the VM uncleanly (the guest repairs itself).
- Only the author's original setup was tested, on one Mac with one macOS version; this generic version hasn't run on a
  real machine yet. Expect to adapt.
- Full list: [docs/security-model.md](docs/security-model.md#known-limits-be-honest-with-yourself).

## Get started
1. Read [docs/security-model.md](docs/security-model.md) and [docs/providers.md](docs/providers.md).
2. Follow [docs/install.md](docs/install.md), carefully, and report what breaks.
3. Day to day: [docs/operations.md](docs/operations.md). Why things are the way they are: [docs/lessons.md](docs/lessons.md).

## Repository layout
```
docs/        install, architecture, configuration, security model, operations, providers, lessons
scripts/     elara.conf.example (the one settings file), host/ (Mac), guest/ (VM), lib/
templates/   workspace/ (the assistant's own rule files), example OpenClaw config, cron jobs, secrets layout,
             launchd/ agent templates
```
`AGENTS.md` and `CLAUDE.md` at the top level are for **coding agents working on this repository**. The assistant's own
rule files are in `templates/workspace/`.

## Contributing
Bug reports from real installs are the most valuable thing right now. See [CONTRIBUTING.md](CONTRIBUTING.md),
[ROADMAP.md](ROADMAP.md) (good first issues) and [SECURITY.md](SECURITY.md) (private vulnerability reporting).

## License
MIT, see [LICENSE](LICENSE). Third-party notes: [THIRD_PARTY.md](THIRD_PARTY.md).
