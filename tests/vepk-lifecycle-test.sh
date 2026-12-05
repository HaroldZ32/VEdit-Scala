#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<'EOF'
Usage: tests/vepk-lifecycle-test.sh EDITOR_APPIMAGE_OR_APPDIR [--package SCALA_VEPK]
EOF
    exit 2
}

[[ $# -ge 1 ]] || usage
project=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/..")
editor=$(realpath -e -- "$1")
shift

full_package=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --package)
            [[ $# -ge 2 ]] || usage
            full_package=$(realpath -e -- "$2")
            shift 2
            ;;
        *)
            usage
            ;;
    esac
done

work=$(mktemp -d "${TMPDIR:-/tmp}/vedit-scala-vepk.XXXXXXXX")
trap 'chmod -R u+rwX -- "${work:?}" 2>/dev/null || true; rm -rf -- "$work"' EXIT

if [[ -d $editor && -x $editor/AppRun ]]; then
    app=$editor
elif [[ -f $editor && -x $editor ]]; then
    (cd "$work" && "$editor" --appimage-extract >/dev/null)
    app=$work/squashfs-root
else
    echo "Expected an executable VEdit AppImage or an extracted AppDir: $editor" >&2
    exit 2
fi

read -r plugin_id plugin_ver < <(python3 - "$project/plugin/plugin.json" <<'PY'
import json
import sys

data = json.loads(open(sys.argv[1], encoding="utf-8").read())
print(data["id"], data["version"])
PY
)

vepk() {
    "$app/AppRun" --vepk "$@"
}

reject() {
    local desc=$1
    shift
    if "$@" >"$work/reject.log" 2>&1; then
        echo "FAIL $desc (command unexpectedly succeeded)" >&2
        return 1
    fi
    printf 'PASS %s\n' "$desc"
}

# Build a lightweight peer-only stage for deterministic reproducibility checks (and default --editor testing).
peer_stage=$work/stage/$plugin_id
mkdir -p "$peer_stage/bin" "$peer_stage/usr/lib/scala" "$peer_stage/licenses"
install -m 0644 "$project/plugin/plugin.json" "$project/LICENSE" "$project/plugin/NOTICE.txt" "$peer_stage/"
install -m 0644 "$project/plugin/licenses/Apache-2.0.txt" "$peer_stage/licenses/"
install -m 0644 "$project/third_party/picojson/LICENSE" "$peer_stage/licenses/PicoJSON-BSD-2-Clause.txt"
cp -a "$project/plugin/example" "$peer_stage/example"

peer_bin=$project/dist/build/vedit-scala
profile_bin=$project/dist/build/vedit-scala-profile-config
if [[ ! -x $peer_bin || ! -x $profile_bin ]]; then
    bash "$project/build.sh" peer
fi
install -m 0755 "$peer_bin" "$peer_stage/bin/vedit-scala"
install -m 0755 "$profile_bin" "$peer_stage/usr/lib/scala/profile-config"

# 1. Deterministic reproducible packing & manifest round-trip.
peer_pkg=$work/$plugin_id-peer.vepk
vepk pack "$peer_stage" "$peer_pkg"
copy_dir=$work/repro/$plugin_id
mkdir -p "$copy_dir"
cp -R "$peer_stage/." "$copy_dir/"
touch -t 200101010101 "$copy_dir/plugin.json"
vepk pack "$copy_dir" "$work/$plugin_id-repro.vepk"
cmp "$peer_pkg" "$work/$plugin_id-repro.vepk"
vepk validate "$peer_pkg"
vepk inspect "$peer_pkg" > "$work/$plugin_id-peer-inspect.json"
cmp "$project/plugin/plugin.json" "$work/$plugin_id-peer-inspect.json"
printf 'PASS .vepk deterministic pack, validate & inspect (peer) :: %s (%s)\n' "$plugin_id" "$plugin_ver"

package=$peer_pkg
if [[ -n $full_package ]]; then
    vepk validate "$full_package"
    vepk inspect "$full_package" > "$work/$plugin_id-full-inspect.json"
    cmp "$project/plugin/plugin.json" "$work/$plugin_id-full-inspect.json"
    package=$full_package
    printf 'PASS .vepk validate & inspect (full offline payload) :: %s\n' "$full_package"
fi

# 2. Retired native manifest fields and empty manifests are rejected.
retired_dir=$work/bad/retired-native
mkdir -p "$retired_dir"
printf 'not a plugin\n' > "$retired_dir/libvedit_scala.so"
cat > "$retired_dir/plugin.json" <<'JSON'
{
  "schema": 2,
  "id": "retired-scala",
  "name": "Retired Native Scala",
  "version": "1.0.0",
  "target": "linux-x86_64",
  "runtime": "vedit-linux-x86_64-v1",
  "abi": 1,
  "dependencies": [],
  "library": "libvedit_scala.so"
}
JSON
reject "retired native library/abi manifest rejected" \
    vepk pack "$retired_dir" "$work/retired.vepk"

empty_dir=$work/bad/empty-plugin
mkdir -p "$empty_dir"
cat > "$empty_dir/plugin.json" <<'JSON'
{
  "schema": 2,
  "id": "empty-plugin",
  "name": "Empty Plugin",
  "version": "1.0.0",
  "target": "linux-x86_64",
  "runtime": "vedit-linux-x86_64-v1",
  "dependencies": []
}
JSON
reject "manifest without entrypoint or contributions rejected" \
    vepk pack "$empty_dir" "$work/empty.vepk"

# 3. Isolated install, duplicate rejection, atomic replace, and dependency graph checks
#    using the real scala.profile contribution fixture (neutral-hdl).
root=$work/xdg/vedit/plugins
mkdir -p "$root" "$work/home" "$work/cache" "$work/state"

vepk pack "$project/tests/fixtures/neutral-hdl" "$work/neutral-hdl.vepk"
vepk validate "$work/neutral-hdl.vepk"

reject "dependent profile extension refused before scala installed" \
    vepk --root "$root" install "$work/neutral-hdl.vepk"
test ! -e "$root/neutral-hdl"

vepk --root "$root" install "$package"
test -f "$root/$plugin_id/plugin.json"
test -x "$root/$plugin_id/bin/vedit-scala"
reject "duplicate install rejected :: $plugin_id" vepk --root "$root" install "$package"
vepk --root "$root" replace "$package"
printf 'PASS .vepk install & atomic replace :: %s\n' "$plugin_id"

vepk --root "$root" install "$work/neutral-hdl.vepk"
test -f "$root/neutral-hdl/metadata/lang-profile.json"
printf 'PASS .vepk dependency install & scala.profile contribution :: neutral-hdl\n'

# Make installed plugin directories read-only to confirm immutable pluginRoot compliance.
chmod -R u-w "$root/$plugin_id" "$root/neutral-hdl"

# 4. Headless real VEdit host startup check (offscreen Qt, isolated XDG data home).
startup_log=$work/vedit-startup.log
env -u VEDIT_PLUGIN_PATH \
    HOME="$work/home" \
    XDG_DATA_HOME="$work/xdg" \
    VEDIT_HOST_XDG_DATA_HOME="$work/xdg" \
    XDG_CACHE_HOME="$work/cache" \
    QT_QPA_PLATFORM=offscreen \
    VEDIT_NO_ENV_AUTOCAPTURE=1 \
    VEDIT_STARTUP_TRACE=1 \
    "$app/AppRun" --state-dir "$work/state" --no-session-restore --hold 1500 \
    >"$startup_log" 2>&1 || {
        cat "$startup_log" >&2
        exit 1
    }
grep -Fq 'launch-ready' "$startup_log"
grep -Eq "PLUGIN loaded id=$plugin_id kind=protocol( |$)" "$startup_log"
grep -Eq 'PLUGIN loaded id=neutral-hdl kind=resources( |$)' "$startup_log"
if grep -Eq 'PLUGIN (rejected|stopped)' "$startup_log"; then
    cat "$startup_log" >&2
    echo "FAIL unexpected PLUGIN rejected/stopped line during headless startup" >&2
    exit 1
fi
printf 'PASS headless VEdit startup loaded %s (protocol) & neutral-hdl (resources)\n' "$plugin_id"

# 5. If a full offline payload package was tested, exercise real offline scala-cli, sbt & metals.
if [[ -n $full_package ]]; then
    env VEDIT_PLUGIN_EXEC="$app/bin/vedit-plugin-exec" \
        bash "$project/tests/offline-providers.sh" "$root" scala
fi

# 6. Dependency-ordered removal checks.
chmod -R u+w "$root/$plugin_id" "$root/neutral-hdl"
reject "removing scala blocked while neutral-hdl depends on it" \
    vepk --root "$root" remove "$plugin_id"

vepk --root "$root" remove neutral-hdl
vepk --root "$root" remove "$plugin_id"
test ! -e "$root/neutral-hdl"
test ! -e "$root/$plugin_id"
printf 'PASS .vepk clean dependency-ordered removal\n'
