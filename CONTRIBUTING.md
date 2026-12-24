# Contributing

Thanks for helping. This project is small and young; the most useful contributions right now are:
1. **Install reports.** Follow docs/install.md on your Mac and open an issue for each step that fails or is unclear.
2. **Fixes to scripts**, with a note on where you tested them (Mac model, macOS, lume, Ubuntu, OpenClaw versions).
3. Corrections to docs/providers.md when a provider changes its limits or terms (with a link).

## Ground rules
- **Never commit secrets or personal data**: no keys, tokens, chat ids, real names, home paths, IP addresses,
  memory files, transcripts or logs. CI runs gitleaks; please also run it locally (`gitleaks dir .`).
- **Settings go in `scripts/elara.conf.example`**, never hard-coded in a script.
- **Scripts:** bash, `set -u` at least; print what they do; back up before changing anything; roll back on failure;
  never print a secret; keys only by file copy or hidden input, never on a command line. Root steps live in one
  script the owner runs, with a preflight, a syntax check, verification and rollback.
- Run `shellcheck -x scripts/**/*.sh` before opening a pull request. CI fails on shellcheck errors; warnings are
  reported (see ROADMAP.md for the open ones).
- **If you change a Mac script** (`scripts/host/`), run `bash tests/stub-test.sh` on your Mac (about 7 minutes) and say
  so in the pull request, with the result. The pull request checks don't run these tests: they pass on the author's Mac
  but haven't run on GitHub's Macs yet.
- Mark honestly what you tested and what you didn't.
- Plain, short English in docs.

## Pull requests
- One topic per pull request. Describe what changed, why, and how you tested it.
- Don't copy text or code from OpenClaw, Lume or other projects into this repository; link to them.

By contributing you agree that your contribution is licensed under the MIT License (see LICENSE).
