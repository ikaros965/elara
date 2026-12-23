# Changelog

All notable changes are listed here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
versions follow [Semantic Versioning](https://semver.org/).

## [0.1.0] — unreleased
First public draft, extracted from one working personal setup. **Testing:** the original scripts ran on the
author's Mac and VM; these generic versions are syntax-checked, ShellCheck-clean at error level, and partly
stub-tested against fake commands. None has run on a real machine yet.
### Added
- Docs: install guide (not yet tested from scratch), architecture, configuration, security model, operations and
  troubleshooting, providers (free-tier limits and privacy, snapshot December 2026), lessons learned.
- Host scripts (Mac): VM watchdog, dead man's switch, encrypted backup with restore test, battery guard, update
  driver, pf rule for the VM console port, launchd installer.
- Guest scripts (VM): runtime-user move, workspace lock, Chromium AppArmor profile, zram, fsck, backup-first update
  with rollback, install policy, hidden-input key rotation.
- One settings file (`scripts/elara.conf.example`) used by all scripts.
- Templates: the assistant's workspace files with placeholders, an illustrative OpenClaw config, cron jobs, the
  secrets file layout, launchd agents.
- Tests: `tests/stub-test.sh` (watchdog, dead man's switch, backup + restore, battery guard, update driver,
  key rotation, against fake commands) and `tests/test-pipefail.sh`.
- CI: shellcheck, the tests, and a gitleaks secret scan.
- Tests for the guest scripts' rollback (`tests/guest-rollback-test.sh`): failed check, dropped SSH session, Ctrl-C
  and a second run after a failure.
- `harden-lock-workspace.sh --relock`, to lock the workspace again after restoring a backup.
- Docs: `lume run --vnc disabled` (Lume 0.6.0+) as the better option, not tested by us.
- The runtime-user script gives system files that the assistant would own back to root, or stops; the update script
  refuses to run as root while the assistant can change any system path.
### Fixed
- Dead man's switch: "disconnected" counted as connected; ages in days and unreadable ages counted as fresh; a missing
  heartbeat job counted as healthy; alerts with a line break or quote were never sent to Telegram.
- Guest scripts: a failed proof now rolls back; a dropped SSH session or Ctrl-C rolls back too, also during an
  assistant turn; rollback runs once; `harden-runtime-user.sh` and `harden-zram.sh` can be run again after a failure;
  `harden-fsck.sh` no longer overwrites later edits; the workspace lock no longer undoes itself when no memory is found.
- Workspace lock: root no longer follows symlinks in the runtime user's folder (their targets outside it could lose
  permissions or change owner).
- Backup: leaves out cache folders by exact name only, and never inside the workspace (notes with "cache" in the name
  were skipped); a database in a cache folder no longer breaks it.
- VNC firewall installer: Ctrl-C or a closed Terminal now rolls back too.
- Key rotation: a hanging reload restores the old key instead of crashing.
- Host scripts are executable, and the brain check after an update runs; `install-launchd.sh` works on a new account.
- Install and operations guides: re-ordered, and commands that failed in a fresh Terminal corrected.
- 21 pipelines ending in `grep -q` under `set -o pipefail` could fail although the text matched (the producer died of
  SIGPIPE). They now use `grep -c ... >/dev/null`, which reads all input.
