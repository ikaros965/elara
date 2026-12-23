# Changelog

All notable changes are listed here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
versions follow [Semantic Versioning](https://semver.org/).

## [0.1.0] — unreleased
First public draft, extracted from one working personal setup. **Testing:** the original scripts ran on the
author's Mac and VM; these generic versions are syntax-checked, ShellCheck-clean at error level, and partly
stub-tested against fake commands (`tests/stub-test.sh`, 64 checks). None has run on a real machine yet.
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
### Fixed
- 21 pipelines ending in `grep -q` under `set -o pipefail` could fail although the text matched (the producer died of
  SIGPIPE). They now use `grep -c ... >/dev/null`, which reads all input.
