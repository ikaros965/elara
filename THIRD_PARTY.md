# Third-party content

**Nothing in this repository is copied from another project.** Every file was written for this project and is
covered by the MIT License in LICENSE. The scripts and docs refer to, but do not include, the projects below.

## Referenced, not included (install them from their own projects)
| Project | Used for | License (as stated by the project, checked 2026-12-23) | Link |
|---|---|---|---|
| OpenClaw | the assistant runtime | MIT | https://github.com/openclaw/openclaw |
| Lume (part of trycua/cua) | the macOS VM layer | MIT | https://github.com/trycua/cua |
| Ubuntu 24.04 LTS | guest OS | various (Canonical / Debian packages) | https://ubuntu.com |
| Playwright Chromium headless shell | browser, downloaded by OpenClaw | Apache-2.0 (Playwright), BSD-style (Chromium) | https://github.com/microsoft/playwright |
| systemd-zram-generator | zram swap | MIT | https://github.com/systemd/zram-generator |
| ShellCheck | CI lint | GPL-3.0 (tool only, not distributed here) | https://github.com/koalaman/shellcheck |
| gitleaks | CI secret scan | MIT | https://github.com/gitleaks/gitleaks |

## Notes on specific files
- `scripts/guest/harden-chrome-apparmor.sh` writes an AppArmor profile that follows the **pattern** of Ubuntu 24.04's
  stock browser profiles (`flags=(unconfined)` plus `userns,`). The profile text is our own; no Ubuntu file is copied.
- `templates/launchd/*.plist.in` use Apple's standard property-list header (a format declaration, not creative content).
- `templates/openclaw.example.json5` and `templates/cron.example.json` use OpenClaw's setting **names** so they work
  with OpenClaw; the values and comments are ours. OpenClaw's own docs remain the reference.
- `docs/providers.md` quotes short passages from provider terms (NVIDIA API Trial Terms) for commentary, each with
  a link to the source.

## Deliberately left out
- OpenClaw's bundled or plugin skills (for example weather, tavily), and its generated systemd unit: they come with
  OpenClaw and belong to it.
- The author's own custom skills and reading library: personal, and their sources and licenses are not clear enough
  to publish.
