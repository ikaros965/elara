#!/bin/bash
# elara-key-set.sh <name> — rotate ONE of the assistant's keys by hidden input. Lives in the guest admin's home.
# Run from the Mac:  ssh -t <guest> 'bash ~/elara-key-set.sh <name>'
#   names: googleai nvidia zai groq tavily telegram gateway   (gateway = generated, no input)
# The key never appears on screen, on a command line, in an environment variable or in a log:
# read -rs (hidden) -> printf builtin into a pipe -> helper (as the runtime user). The helper tests the new key
# FIRST (a rejected key changes nothing), then stores it, records the rotation, reloads and re-checks.
# Exit: 0 = done (revoke the old key now), 1 = failed (old key still in use; do NOT revoke), 3 = UNKNOWN (do NOT revoke yet).
# Testing: the ORIGINAL ran on the author's guest. THIS generic version is syntax-checked and stub-tested only
# (tests/stub-test.sh keyset: K1-K9, fake sudo, fake HTTP).
set -u
# shellcheck disable=SC1090,SC1091
. "${ELARA_CONF:-/etc/elara/elara.conf}" || { echo "missing ${ELARA_CONF:-/etc/elara/elara.conf}"; exit 2; }
RU=$ELARA_RUNTIME_USER
RH=$(getent passwd "$RU" | cut -d: -f6)
H=$RH/.local/libexec/elara-secrets.py
name=${1:-}
case "$name" in googleai|nvidia|zai|groq|tavily|telegram|gateway) ;; *) echo "usage: $0 googleai|nvidia|zai|groq|tavily|telegram|gateway"; exit 2;; esac
as_ru(){ cd / && sudo -n -u "$RU" -H env XDG_RUNTIME_DIR="/run/user/$(id -u "$RU")" "$@"; }
if [ "$name" = gateway ]; then as_ru python3 "$H" set gateway --generate < /dev/null; exit $?; fi
[ "$name" = telegram ] && echo "Telegram: first send /revoke to @BotFather for the assistant's bot, then paste the NEW token here."
read -rsp "New $name key (hidden): " K; echo
[ -n "$K" ] || { echo "empty - nothing changed"; exit 1; }
printf '%s' "$K" | as_ru python3 "$H" set "$name"; rc=$?
unset K
[ $rc = 3 ] && echo ">> UNKNOWN: do NOT revoke the old $name key yet."
exit $rc
