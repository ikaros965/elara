# Install guide

> ⚠️ **This guide has NOT been tested from scratch yet.** It was written from one working setup, built step by step
> over about a week (mid to late December 2026) on one Mac. The generic scripts it uses have only been syntax-checked
> or stub-tested (see README, "What works"). Expect gaps. If a step fails, please open an issue with the step number and the
> error. That is the most useful contribution right now.

Time: an afternoon, plus waiting for downloads. You'll type commands in Terminal on the Mac and, over SSH, in the
Linux VM ("the guest").

## 0. What you need
- An **Apple Silicon Mac** (M1 or later). Only the author's original setup was tested, on a MacBook Air M3 with 8 GB
  RAM and macOS 26; this generic version wasn't. The VM uses 3 GB.
- About **30 GB free disk** (the VM disk uses about 14 GB, plus updates and backups).
- **FileVault on** is fine: the assistant starts after you log in (no unattended start before login).
- Accounts and keys, all free tiers (read [providers.md](providers.md) first, especially the privacy notes):
  Telegram (a bot from @BotFather, plus a **second** bot for alerts), Google AI Studio, NVIDIA build, Z.ai, Groq,
  Tavily.
- A password manager for the keys and the backup key.

Replace everything in `<angle brackets>` before you paste a command. Mac commands are for the normal Terminal (zsh).
They have no comments in them on purpose: zsh doesn't accept `#` comments that you paste.

## 1. Settings file (Mac)
```sh
git clone https://github.com/ikaros965/elara.git ~/elara
cd ~/elara
mkdir -p ~/.config/elara
cp scripts/elara.conf.example ~/.config/elara/elara.conf
chmod 600 ~/.config/elara/elara.conf
open -e ~/.config/elara/elara.conf
```
Set `ALERT_CHAT_ID` and check the names and paths. If your guest admin isn't called `admin`, also change
`ELARA_GUEST_BACKUPS`.

## 2. The VM (Mac)
1. Install **Lume** from its official project: <https://github.com/trycua/cua> (this setup used lume 0.3.14). Don't copy
   binaries from anywhere else. Its background service must be running (the watchdog waits for `LUME_API_PORT`).
   Lume 0.6.0 and later can run without any VM console; see
   [operations.md](operations.md#vm-console-on-lume-060-and-later).
2. Create an **Ubuntu 24.04 arm64** VM named as in `ELARA_VM`, with 3 GB RAM, and an admin user named as in
   `ELARA_ADMIN_USER`. Follow Lume's own docs for this; the commands change between versions.
3. Give the guest an SSH key and an alias in `~/.ssh/config` named as in `ELARA_SSH_HOST`. Check it:
```sh
. ~/.config/elara/elara.conf
ssh "$ELARA_SSH_HOST" true && echo ok
```

## 3. OpenClaw, first as the admin user (guest)
1. Install Node.js 24 and **OpenClaw** from the official project: <https://github.com/openclaw/openclaw>
   (this setup ran 2026.12.14, then 2026.12.16). If you unpack the official Node.js archive yourself, add
   `--no-same-owner` to `sudo tar`: its files are stored as uid 1001, which would later be the assistant's user. Follow OpenClaw's own install and onboarding guide, but install it
   **system-wide under `/usr/local`**, because the scripts expect it there. If your Node.js uses another folder:
```sh
sudo npm install -g --prefix /usr/local openclaw
ls -l /usr/local/bin/openclaw
```
2. Onboard with Telegram, your model providers and the gateway as a **systemd user service**.
3. Install the headless Chromium that matches this OpenClaw version. The hardening script copies it from the admin's
   home and stops without it. (We checked that these commands exist, but didn't run them on a clean guest.)
```sh
sudo node /usr/local/lib/node_modules/openclaw/node_modules/playwright-core/cli.js install-deps chromium
node /usr/local/lib/node_modules/openclaw/node_modules/playwright-core/cli.js install chromium-headless-shell
```
4. Prove it works: send your bot a message and get an answer. Don't continue until this works.

## 4. Copy the scripts, settings and templates (Mac, then guest)
On the Mac:
```sh
cd ~/elara
. ~/.config/elara/elara.conf
scp scripts/guest/* ~/.config/elara/elara.conf "$ELARA_SSH_HOST":
ssh "$ELARA_SSH_HOST" 'mkdir -p ~/elara-templates'
scp templates/workspace/*.md "$ELARA_SSH_HOST":elara-templates/
ssh "$ELARA_SSH_HOST"
```
You are now in the guest:
```sh
sudo install -D -m 644 -o root -g root ~/elara.conf /etc/elara/elara.conf
nano ~/elara-templates/*.md
grep -n '{{' ~/elara-templates/*.md
```
In `nano`, fill in every `{{PLACEHOLDER}}` and delete the template comment at the top of each file. The last command
must print nothing.

Leave the keys where onboarding put them for now. Moving them into a file **before** step 5 makes
`harden-runtime-user.sh` stop, because the config would still point into the admin's home.

## 5. Hardening (guest)
Each script prints what it does and rolls back on a failure, on Ctrl-C and on a dropped SSH session.

First move the gateway to a runtime user with no sudo and no login:
```sh
sudo /usr/bin/bash ~/harden-runtime-user.sh
```
Then put the workspace files in place **before** locking them. The loop moves away the starter files that OpenClaw's
onboarding may have created under names the lock script reserves:
```sh
. /etc/elara/elara.conf
W=/home/$ELARA_RUNTIME_USER/.openclaw/workspace
mkdir -p ~/elara-starter-files
for f in BOOTSTRAP.md TOOLS.md HEARTBEAT.md BOOT.md; do if sudo test -e "$W/$f"; then sudo mv "$W/$f" ~/elara-starter-files/; fi; done
sudo install -o "$ELARA_RUNTIME_USER" -g "$ELARA_RUNTIME_USER" -m 644 ~/elara-templates/*.md "$W"/
```
Then run the rest, one at a time, in this order:
```sh
sudo /usr/bin/bash ~/harden-lock-workspace.sh
sudo /usr/bin/bash ~/harden-chrome-apparmor.sh
sudo /usr/bin/bash ~/harden-zram.sh
sudo /usr/bin/bash ~/harden-fsck.sh
```
| Script | What it does |
|---|---|
| `harden-lock-workspace.sh` | identity files and skills read-only to the assistant |
| `harden-chrome-apparmor.sh` | Chromium's sandbox through a targeted AppArmor profile |
| `harden-zram.sh` | compressed swap for a small VM |
| `harden-fsck.sh` | boots unattended after an unclean stop |

If a script says that a path already exists or isn't empty, look at it, move it away and run the script again.

## 6. Keys out of the config (guest)
Install the helper. It must belong to the runtime user, who can't read your home, so root copies it:
```sh
. /etc/elara/elara.conf
RU=$ELARA_RUNTIME_USER
sudo install -d -o "$RU" -g "$RU" -m 700 "/home/$RU/.local" "/home/$RU/.local/libexec"
sudo install -o "$RU" -g "$RU" -m 700 ~/elara-secrets.py "/home/$RU/.local/libexec/elara-secrets.py"
```
Enter each key by hidden input (the gateway token is generated). For the first entry of the Telegram token you don't
have to revoke anything:
```sh
bash ~/elara-key-set.sh gateway
bash ~/elara-key-set.sh googleai
bash ~/elara-key-set.sh nvidia
bash ~/elara-key-set.sh zai
bash ~/elara-key-set.sh groq
bash ~/elara-key-set.sh tavily
bash ~/elara-key-set.sh telegram
```
Point the config at the file. These are the two tokens; do the same for each provider key, with the paths from
[openclaw.example.json5](../templates/openclaw.example.json5) and [configuration.md](configuration.md):
```sh
oc(){ (cd / && sudo -n -u "$RU" -H env XDG_RUNTIME_DIR="/run/user/$(id -u "$RU")" /usr/local/bin/openclaw "$@"); }
oc config set secrets.providers.elarafile --provider-source file --provider-path "/home/$RU/.config/openclaw-secrets/secrets.json" --provider-mode json
oc config set channels.telegram.botToken --ref-provider elarafile --ref-source file --ref-id /telegram/botToken
oc config set gateway.auth.token --ref-provider elarafile --ref-source file --ref-id /gateway/token
oc gateway restart
oc secrets audit --check && echo "no plaintext keys"
```
The admin's old `~/.openclaw` and `~/elara-move-backup-*.tgz` still hold the keys in plain text. Delete them once
everything has worked for a few days.

Last, create the silent job that the dead man's switch watches, and run it once with the id that the list shows.
Until it has run, the switch alerts that it can't check scheduled jobs.
```sh
oc cron add --name heartbeat --cron "0 */6 * * *" --tz Europe/London --session isolated --light-context --tools "" --no-deliver --message "Heartbeat. Reply with NO_REPLY."
oc cron list
oc cron run <job id>
```

## 7. Mac side
Send your **alert bot** any message first; a bot can't write to you before that. Then:
```sh
cd ~/elara
. ~/.config/elara/elara.conf
bash scripts/host/install-launchd.sh
security add-generic-password -U -a "$USER" -s "$ALERT_KEYCHAIN_ITEM" -w
sudo bash scripts/host/elara-pf-vnc-install.sh
```
The first script copies files and loads nothing. The second command asks for the alert bot's token (hidden). The third
closes the VM console port to the network. Now power the guest off, so the watchdog can start it, and load the agents:
```sh
ssh "$ELARA_SSH_HOST" 'sudo -n /usr/bin/systemctl poweroff'
for l in vm deadman battery backup backup-test; do launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/ai.elara.$l.plist; done
```
Wait about three minutes, then test the alerts (you should get a banner and a Telegram message) and the backup:
```sh
~/.local/libexec/elara/host/elara-deadman.sh --test
~/.local/libexec/elara/host/elara-backup.sh --new-key
~/.local/libexec/elara/host/elara-backup.sh && ~/.local/libexec/elara/host/elara-backup.sh --test
```

## 8. Check
Run the checklist in [operations.md](operations.md#health-check). Save the backup key (`~/.config/elara/backup.key`) in your password manager.
