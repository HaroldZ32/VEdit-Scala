#!/usr/bin/env bash
set -euo pipefail

reader=$(realpath -e -- "$1")
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/vedit-profile-launcher.XXXXXX")
trap 'chmod -R u+rwX -- "${work:?}"; rm -rf -- "$work"' EXIT
export HOME="$work/home" XDG_CACHE_HOME="$work/cache" VEDIT_SCALA_WORKDIR="$work/work"
unset VEDIT_PLUGIN_EXEC VEDIT_SCALA_PROFILE_DESCRIPTOR
scala="$work/scala"
lib="$scala/usr/lib/scala"
mkdir -p "$HOME" "$scala/bin" "$lib/sbt/bin"
install -m 0755 "$reader" "$lib/profile-config"
install -m 0755 "$here/../plugin/scripts/run-tool.sh" "$scala/bin/scala-example"
printf 'fixture-scala\n' > "$lib/cache-key"
printf 'https://example.invalid\n' > "$lib/maven-repository"
cat > "$lib/sbt/bin/sbt" <<'SBT'
#!/bin/sh
set -eu
[ "$PWD" != "${VEDIT_SCALA_PROFILE_ROOT}/samples/counter" ]
grep -Fq 'org.example.neutral' build.sbt
[ "$(cat "${COURSIER_CACHE%/*}/marker")" = neutral-profile-seed ]
[ "$NEUTRAL_TOOL_PATH" = "$VEDIT_SCALA_PROFILE_ROOT/native/neutral-tool" ]
[ "$("$NEUTRAL_TOOL_PATH")" = NEUTRAL-TOOL-OK ]
printf '%s\n' 'NEUTRAL-LAUNCHER-OK'
SBT
chmod 0755 "$lib/sbt/bin/sbt"
cp -a "$here/fixtures/neutral-hdl" "$work/"
export VEDIT_SCALA_PROFILE_ROOT="$work/neutral-hdl" VEDIT_SCALA_SBT_PROFILE=neutral-hdl
chmod -R a-w "$VEDIT_SCALA_PROFILE_ROOT"
"$scala/bin/scala-example" neutral-hdl
test -f "$XDG_CACHE_HOME/vedit/scala/fixture-scala/sbt/profiles/neutral-hdl/fixture-1/marker"

chmod u+w "$VEDIT_SCALA_PROFILE_ROOT/state"
ln -s "$HOME" "$VEDIT_SCALA_PROFILE_ROOT/state/escape"
chmod u+w "$VEDIT_SCALA_PROFILE_ROOT/metadata"
sed -i 's@state/offline-snapshot@state/escape@' "$VEDIT_SCALA_PROFILE_ROOT/metadata/lang-profile.json"
if "$scala/bin/scala-example" neutral-hdl; then
  echo 'Profile resource outside the extension was accepted' >&2
  exit 1
fi
printf '%s\n' PROFILE-CONTAINMENT-OK
