#!/usr/bin/env bash
set -euo pipefail

project=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")")
if [[ $(uname -s)-$(uname -m) != Linux-x86_64 ]]; then
    echo "VEdit Scala plugin tests require Linux x86_64" >&2
    exit 2
fi

editor=""
payload=""

usage() {
    cat >&2 <<'EOF'
Usage: test.sh [OPTIONS]
  --editor PATH    Also test .vepk packaging, lifecycle & headless VEdit startup using
                   an executable VEdit AppImage or extracted AppDir
  --payload PATH   With --editor, also build & verify the full offline Scala .vepk
                   (scala-cli, sbt, and Metals) using a compatible prewarmed scala-payload seed
EOF
    exit 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --editor|--appdir)
            [[ $# -ge 2 ]] || usage
            editor=$(realpath -e -- "$2")
            shift 2
            ;;
        --payload)
            [[ $# -ge 2 ]] || usage
            payload=$(realpath -e -- "$2")
            shift 2
            ;;
        -h|--help)
            usage
            ;;
        *)
            usage
            ;;
    esac
done

if [[ -n $payload && -z $editor ]]; then
    echo "--payload requires --editor" >&2
    exit 2
fi

total=4
if [[ -n $editor ]]; then
    total=5
fi

section() {
    printf '\n==> [%s/%s] %s\n' "$1" "$total" "$2"
}

section 1 "C++20 peer build, ELF x86_64 check, and Python/shell syntax checks"
bash "$project/build.sh" peer
pycache_tmp=$(mktemp -d "${TMPDIR:-/tmp}/vedit-scala-pycache.XXXXXXXX")
trap 'rm -rf -- "${pycache_tmp:?}"' EXIT
PYTHONPYCACHEPREFIX="$pycache_tmp" python3 -m py_compile \
    "$project/check.py" \
    "$project/tests/test_catalog_and_manifest.py" \
    "$project/tests/test_scala_protocol.py"
bash -n \
    "$project/build.sh" \
    "$project/test.sh" \
    "$project/scripts/build-peer.sh" \
    "$project/scripts/build-payload.sh" \
    "$project/plugin/scripts/build-sbt-extension.sh" \
    "$project/plugin/scripts/prewarm.sh" \
    "$project/tests/protocol.sh" \
    "$project/tests/profile-launcher.sh" \
    "$project/tests/offline-providers.sh" \
    "$project/tests/vepk-lifecycle-test.sh"
sh -n \
    "$project/plugin/scripts/run-tool.sh" \
    "$project/plugin/scripts/java.sh"
echo "PASS peer build, ELF, Python & shell syntax checks"

section 2 "Protocol catalog, docs sync, Schema 2 manifest, and version pins validation"
VEDIT_SCALA_PEER="$project/dist/build/vedit-scala" \
    python3 -B -m unittest "$project/tests/test_catalog_and_manifest.py" -v

section 3 "CTest native suite (Scala wire protocol E2E & profile launcher containment)"
ctest --test-dir "$project/dist/build" --output-on-failure

section 4 "Protocol v1 conformance & edge-case suite against protocol/v1.json"
VEDIT_SCALA_PEER="$project/dist/build/vedit-scala" \
    python3 -B -m unittest "$project/tests/test_scala_protocol.py" -v

if [[ -n $editor ]]; then
    section 5 ".vepk packaging, lifecycle, and headless VEdit host verification"
    if [[ -n $payload ]]; then
        bash "$project/build.sh" pack "$editor" --payload "$payload"
        bash "$project/tests/vepk-lifecycle-test.sh" "$editor" --package "$project/dist/packages/scala.vepk"
    else
        bash "$project/tests/vepk-lifecycle-test.sh" "$editor"
    fi
fi

printf '\nALL VEDIT-SCALA SELF-TESTS PASSED (%s/%s)\n' "$total" "$total"
