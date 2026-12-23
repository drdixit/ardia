#!/usr/bin/env bash
set -euo pipefail
exec dbus-run-session -- bash -c '
  gnome-keyring-daemon --unlock --components=secrets <"${TEST_WORD:?}" >/dev/null || exit 70
  exec "$@"
' session "$@"
