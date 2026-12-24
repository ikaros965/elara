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
- CI: shellcheck, the guest script tests, and a gitleaks secret scan, on pull requests and on pushes to main. Actions
  are pinned to a commit.
- The Mac tests have their own workflow, weekly and by hand, because GitHub's hosted Macs were often not available.
  They pass on the author's Mac but haven't run on GitHub's Macs yet.
- Tests for the guest scripts' rollback (`tests/guest-rollback-test.sh`): failed check, dropped SSH session, Ctrl-C
  and a second run after a failure.
- Tests no longer depend on the machine they run on: `/dev/zram0`, running processes, the boot time and the console port
  are faked too, and a real system path left in a guest script stops its test. A failed test prints the script's last
  lines. (The zram tests failed on GitHub runners that use zram themselves.)
- `harden-lock-workspace.sh --relock`, to lock the workspace again after restoring a backup.
- Docs: `lume run --vnc disabled` (Lume 0.6.0+) as the better option, not tested by us.
- The runtime-user script gives system files that the assistant would own back to root, or stops; the update script
  refuses to run as root while the assistant can change any system path.
### Fixed
- Docs: the real clone address; clearer that only the original setup was tested on a Mac; no mention of a release yet.
- Template: the `tts` tool is no longer allowed; together with automatic TTS it sent every voice reply twice.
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
- Every unattended call from the Mac to the VM has a hard time limit. A VM that stops answering now causes an alert instead of
  silencing the dead man's switch and the backups.
- Update: no time limit while it waits for your answers; SSH keepalives notice a dead VM and cause an alert.
- Dead man's switch: a reachable VNC port has its own alert, so another firewall warning can't hide it. Firewall warnings
  clear once the firewall is fine and no Lume port is open, but not if a check couldn't run.
- zram: the size check compares with the size the script asks for, so it also works on small VMs.
- Dead man's switch: `lume ls` has a time limit too; a hanging Lume causes its own alert.
- Backup: only `--new-key` creates the backup key, and it never replaces one. A missing key stops the backup and alerts.
- Dead man's switch: checks every open Lume port, not just the first; VM recoveries during the quiet time are counted in
  the next alert.
- zram and AppArmor scripts: some failed checks were ignored; a missing Chromium is named. Workspace lock: older backup
  folders stay readable for the admin. The example weekly report no longer reads a file that doesn't exist.
- Workspace lock: `--relock` refuses anything inside the reserved folders (empty subfolders and files too); the
  assistant's processes are stopped while root changes its files, and a rollback never follows a swapped symlink.
- Update: one lock covers the whole run and its rollback. A second start is refused, and the Mac waits for it before it
  turns the alerts back on. The sub-agent check asks more clearly; "inconclusive" is its own result, not ok.
- Root scripts in the guest: refuse a settings file that others can write to, and run nothing from `/usr/local`; the
  scan for unsafe system files no longer passes when it dies.
- VNC firewall installer: a failed or interrupted re-run puts the earlier rule back instead of removing it.
- `harden-runtime-user.sh`: an interruption in the last step no longer leaves the gateway stopped.
- `harden-fsck.sh --rollback` says so when there is nothing to undo.
- Backup: databases that are symlinks are included. Restore guide: never uses leftovers of an interrupted try.
- Key rotation: a hanging reload restores the old key instead of crashing.
- Host scripts are executable, and the brain check after an update runs; `install-launchd.sh` works on a new account.
- Install and operations guides: re-ordered, and commands that failed in a fresh Terminal corrected.
- 21 pipelines ending in `grep -q` under `set -o pipefail` could fail although the text matched (the producer died of
  SIGPIPE). They now use `grep -c ... >/dev/null`, which reads all input.
