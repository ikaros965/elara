# AGENTS.md — for coding agents working on THIS repository

This file is for AI coding agents (and humans) changing the Elara template. It is NOT the assistant's own rule
file; those are in `templates/workspace/` and are only templates.

## What this repository is
A template: docs, shell scripts and config templates for running OpenClaw in a Lume VM on a Mac. There is no
application code to build. OpenClaw and Lume are separate projects; never vendor or copy their code or docs here.

## Hard rules
1. **No secrets, no personal data, ever.** No API keys, tokens, chat ids, real names, e-mail addresses, home paths
   (`/Users/<name>`, `/home/<name>`), IP addresses, MAC addresses, hardware UUIDs, memory files, transcripts or logs.
   Use placeholders like `<YOUR_NUMERIC_TELEGRAM_ID>` or `{{OWNER_NAME}}`.
2. **One settings file.** Every name, path, port and IP comes from `scripts/elara.conf.example` (loaded through
   `scripts/lib/common.sh` on the Mac, `/etc/elara/elara.conf` in the guest). Nothing hard-coded.
3. **Keys never on a command line**, never in environment variables, never printed. Hidden input or file copy only.
4. **Safe scripts:** preflight, backup before change, print each step, verify, roll back on failure (once, in the
   main shell; beware `set -E` ERR traps firing inside command substitutions). Root steps in one script.
5. **Be honest about testing.** Keep the "Ran on / Tested on" line in each script header true. Don't claim a script
   was tested if it wasn't.
6. **Don't weaken the security model** (docs/security-model.md) without saying so plainly in the pull request.

## Checks before you finish
```sh
shellcheck -x -S error scripts/host/*.sh scripts/guest/*.sh scripts/lib/common.sh   # must pass
shellcheck -x scripts/host/*.sh scripts/guest/*.sh scripts/lib/common.sh            # read the warnings
for f in scripts/**/*.sh; do bash -n "$f"; done
python3 -m py_compile scripts/guest/elara-secrets.py
bash tests/test-pipefail.sh
bash tests/stub-test.sh            # macOS; fake commands only, touches nothing outside a temp folder
bash tests/guest-rollback-test.sh  # Linux (bash 5 + GNU tools); fake commands in a fake root folder
gitleaks dir . --config .gitleaks.toml
```

## Style
- Bash for scripts; Python 3 standard library only for helpers.
- Short, plain English in docs and comments. Dates as YYYY-MM-DD.
- Keep CHANGELOG.md updated under "Unreleased".
