#!/usr/bin/env bash

sbt_repositories() {
  printf '[repositories]\nlocal\nvedit-maven: %s\n' "$COURSIER_REPOSITORIES"
}

run_prewarm() {
  local description=$1 output=$2
  shift 2
  local attempt status delay=5
  local transient='(HTTP( response)?|status)( code)?[ :=]+(408|429|500|502|503|504)([^0-9]|$)|java\.net\.SocketTimeoutException|Connection (reset|timed out)|Read timed out'

  for attempt in 1 2 3; do
    if "$@" > "$output" 2>&1; then
      return 0
    else
      status=$?
    fi
    if (( attempt == 3 )) || ! grep -Eiq "$transient" "$output"; then
      printf 'ERROR: %s failed on attempt %d/3 (exit %d, log: %s)\n' \
        "$description" "$attempt" "$status" "$output" >&2
      tail -30 "$output" >&2
      return "$status"
    fi
    printf '%s: transient network failure on attempt %d/3 (exit %d), retrying in %ds\n' \
      "$description" "$attempt" "$status" "$delay" >&2
    sleep "$delay"
    delay=$((delay * 2))
  done
}
