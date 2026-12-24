# Security model

What this setup protects against, how, and what it does **not** protect against. Read the limits section before
trusting it with anything sensitive.

## Trust boundaries
- **Who can instruct the assistant:** only the owner's Telegram DMs (`dmPolicy: allowlist`). Everything else (web
  pages, search results, documents, OCR text, images, forwarded messages, tool output) is data. The workspace rules
  say so, and OpenClaw marks web content as untrusted.
- **Runtime user:** the gateway runs as a user with no sudo, a locked password, no login shell, SSH denied, and no
  group access to the admin's files. The admin manages it through one narrow sudo rule (admin → runtime user),
  never the reverse. A second rule lets the admin power the guest off (for the watchdog's clean stop).
- **Agent tools:** an allowlist of real tools; no shell (`exec` denied); file tools jailed to the workspace;
  identity, rules and skills owned by the admin and read-only to the assistant. A tool error is treated as final.
- **Browser:** headless Chromium keeps its own sandbox (seccomp, no-new-privileges, user/pid/net namespaces) under a
  targeted AppArmor profile, while unprivileged user namespaces stay restricted for every other process.
- **Installs and updates:** blocked outside a short, backup-first maintenance window by a root-owned policy script.
- **Keys:** SecretRefs into one private file, outside the data that gets backed up.
- **Mac host:** the VM console (VNC) that lume always opens on all interfaces is closed to the network by a pf
  anchor (loopback only). The dead man's switch tests the real port from the VM.

## Alerts
The dead man's switch alerts on: VM down, gateway down, Telegram stale, missed scheduled jobs, no model answering
or only a fallback answering, watchdog auto-recoveries, key expiry dates, firewall or VNC exposure.

## Known limits (be honest with yourself)
- **Free tiers and privacy.** The primary model in our setup runs on a free tier whose inputs may be reviewed by
  people and used for training. Several fallbacks are free trials that forbid personal data. Don't send sensitive
  documents to a free-tier model. See [providers.md](providers.md).
- **Prompt injection is not solved.** The rules and tool limits reduce the damage; they don't make the model
  immune. A model can still be talked into saying wrong things or misusing an allowed tool.
- **SecretRefs are not isolation.** The assistant runs as the same user as the key file.
- **No unattended start before login.** With FileVault, the assistant returns only after you log in.
- **macOS restarts stop the VM uncleanly.** macOS ends lume before any app hook runs. The guest is set to repair its
  filesystem at boot, SQLite is crash-safe, and there's a daily backup.
- **The lume API** (`lume serve`, loopback) has no authentication. Acceptable on a single-user Mac only.
- **Telegram bot chats are not end-to-end encrypted.**
- **One machine.** Only the original setup was proven, on one Mac, by one person. This generic version hasn't run on a
  real machine yet. See the "Testing" notes in each script.

## Reporting a vulnerability
See [SECURITY.md](../SECURITY.md).
