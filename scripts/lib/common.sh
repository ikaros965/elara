#!/bin/bash
# common.sh — sourced by every script in scripts/. Loads elara.conf and defines small helpers.
# shellcheck disable=SC2034  # variables are used by the scripts that source this file

elara_load_conf() {
  local f
  for f in "${ELARA_CONF:-}" "$HOME/.config/elara/elara.conf" /etc/elara/elara.conf; do
    if [ -n "$f" ] && [ -r "$f" ]; then
      # shellcheck disable=SC1090
      . "$f"; ELARA_CONF_LOADED="$f"; return 0
    fi
  done
  echo "elara: no settings file found (copy scripts/elara.conf.example to ~/.config/elara/elara.conf)" >&2
  return 2
}

# Require that each named variable is set and non-empty.
elara_require() {
  local v
  for v in "$@"; do
    if [ -z "${!v:-}" ]; then echo "elara: $v is not set in ${ELARA_CONF_LOADED:-elara.conf}" >&2; return 2; fi
  done
}

elara_log() { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ${ELARA_LOG_TAG:-elara}: $*"; }

# elara_limit <seconds> <command...>: end the command after that time, whatever it is waiting for (exit code 142).
# macOS has no "timeout" command.
elara_limit() { /usr/bin/perl -e 'alarm shift; exec @ARGV; exit 127' "$@"; }

# Run a command as the guest runtime user (guest side, as root or through the admin->runtime sudo rule).
elara_as_runtime() {
  local u="${ELARA_RUNTIME_USER:?}" h uid
  h=$(getent passwd "$u" | cut -d: -f6); uid=$(id -u "$u")
  if [ "$(id -u)" = 0 ]; then
    runuser -u "$u" -- env HOME="$h" XDG_RUNTIME_DIR="/run/user/$uid" PATH=/usr/local/bin:/usr/bin:/bin "$@"
  else
    sudo -n -u "$u" env HOME="$h" XDG_RUNTIME_DIR="/run/user/$uid" PATH=/usr/local/bin:/usr/bin:/bin "$@"
  fi
}
