#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
if [ -n "${VEDIT_PLUGIN_EXEC:-}" ]; then
  exec "$VEDIT_PLUGIN_EXEC" -- "$here/java.bin" -Djdk.lang.Process.launchMechanism=FORK "$@"
fi
exec "$here/java.bin" "$@"
