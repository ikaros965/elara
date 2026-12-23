# Install guide

> ⚠️ **This guide has NOT been tested from scratch yet.** It was written from one working setup, built step by step
> over about a week (mid to late December 2026) on one Mac. The generic scripts it uses have only been syntax-checked
> or stub-tested (see README, "What works"). Expect gaps. If a step fails, please open an issue with the step number and the
> error. That is the most useful contribution right now.

Time: an afternoon, plus waiting for downloads. You'll type commands in Terminal on the Mac and, over SSH, in the
Linux VM ("the guest").

## 0. What you need
- An **Apple Silicon Mac** (M1 or later). Tested on a MacBook Air M3 with 8 GB RAM on macOS 26. The VM uses 3 GB.
- About **30 GB free disk** (the VM disk uses about 14 GB, plus updates and backups).
- **FileVault on** is fine: the assistant starts after you log in (no unattended start before login).
- Accounts and keys, all free tiers (read [providers.md](providers.md) first, especially the privacy notes):
  Telegram (a bot from @BotFather, plus a **second** bot for alerts), Google AI Studio, NVIDIA build, Z.ai, Groq,
  Tavily.
- A password manager for the keys and the backup key.

## 1. Settings file (Mac)
```sh
git clone <this repository> ~/elara && cd ~/elara
mkdir -p ~/.config/elara && cp scripts/elara.conf.example ~/.config/elara/elara.conf && chmod 600 ~/.config/elara/elara.conf
open -e ~/.config/elara/elara.conf      # set ALERT_CHAT_ID; check the names and paths
```

## 2. The VM (Mac)
1. Install **Lume** from its official project: <https://github.com/trycua/cua> (this setup used lume 0.3.14). Don't copy
   binaries from anywhere else.
2. Create an **Ubuntu 24.04 arm64** VM named as in `ELARA_VM`, with 3 GB RAM, and an admin user named as in
   `ELARA_ADMIN_USER`. Follow Lume's own docs for this; the commands change between versions.
3. Give the guest an SSH key and an alias in `~/.ssh/config` named as in `ELARA_SSH_HOST`. Check: `ssh <alias> true`.

## 3. OpenClaw, first as the admin user (guest)
1. Install Node.js 24 and **OpenClaw** from the official project: <https://github.com/openclaw/openclaw>
   (this setup ran 2026.12.14, then 2026.12.16). Follow OpenClaw's own install and onboarding guide.
2. Onboard with Telegram, your model providers and the gateway as a **systemd user service**.
3. Prove it works: send your bot a message and get an answer. Don't continue until this works.

## 4. Keys out of the config (guest)
1. Copy the settings file into the guest: `scp ~/.config/elara/elara.conf <alias>:` then, in the guest,
   `sudo install -D -m 644 -o root -g root ~/elara.conf /etc/elara/elara.conf`.
2. Plan your SecretRefs from [templates/secrets.example.json](../templates/secrets.example.json) and
   [configuration.md](configuration.md). You can do this before or after step 5. Doing it after step 5 means the
   file lands directly in the runtime user's home.

## 5. Hardening (guest, each script prints what it does and rolls back on failure)
Copy `scripts/guest/` into the admin's home, then run in this order:
```sh
sudo bash ~/harden-runtime-user.sh       # gateway moves to a no-sudo, no-login runtime user
sudo bash ~/harden-lock-workspace.sh     # identity files and skills read-only to the assistant
sudo bash ~/harden-chrome-apparmor.sh    # Chromium sandbox via a targeted AppArmor profile
sudo bash ~/harden-zram.sh               # compressed swap for a small VM
sudo bash ~/harden-fsck.sh               # boot unattended after an unclean stop
```
Then put the workspace templates in place (as the admin user, who owns them after locking): copy
`templates/workspace/*.md` into the runtime user's `~/.openclaw/workspace/`, fill in every `{{PLACEHOLDER}}`, and
keep the owner/mode that `harden-lock-workspace.sh` set.

## 6. Keys (guest)
Install the helper as the runtime user and enter each key by hidden input:
```sh
sudo -u <runtime-user> install -D -m 700 ~/elara-secrets.py /home/<runtime-user>/.local/libexec/elara-secrets.py
bash ~/elara-key-set.sh gateway      # generated
bash ~/elara-key-set.sh googleai     # and nvidia, zai, groq, tavily; telegram last
```
Then point the config at the file (see configuration.md) and check:
`openclaw secrets audit --check` must report no plaintext.

## 7. Mac side
```sh
bash scripts/host/install-launchd.sh            # copies scripts, writes launchd agents, loads nothing
security add-generic-password -U -a "$USER" -s elara-alert-bot -w     # alert-bot token, hidden prompt
sudo bash scripts/host/elara-pf-vnc-install.sh  # close the VM console port to the network
```
Load the agents in the order the installer prints. Then:
```sh
~/.local/libexec/elara/host/elara-deadman.sh --test      # you should get a banner and a Telegram message
~/.local/libexec/elara/host/elara-backup.sh && ~/.local/libexec/elara/host/elara-backup.sh --test
```

## 8. Check
Run the checklist in [operations.md](operations.md#health-check). Save the backup key in your password manager.
