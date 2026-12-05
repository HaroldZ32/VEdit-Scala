#!/usr/bin/env bash
set -euo pipefail

project=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")")
if [[ $(uname -s)-$(uname -m) != Linux-x86_64 ]]; then
  echo "VEdit Scala plugin build requires Linux x86_64" >&2
  exit 2
fi

cleanup_dirs=()
cleanup() {
  local dir
  for dir in "${cleanup_dirs[@]}"; do
    if [[ -n $dir && -e $dir ]]; then
      chmod -R u+rwX -- "$dir" 2>/dev/null || true
      rm -rf -- "$dir"
    fi
  done
}
trap cleanup EXIT

usage() {
  cat >&2 <<'EOF'
Usage:
  build.sh peer
      Build C++20 vedit-scala and vedit-scala-profile-config into dist/build
  build.sh check
      Build peer, run CTest (protocol + profile launcher), and verify Protocol v1 conformance
  build.sh stage --out DIR [--payload SEED] [--cache DIR] [--vepk PACKER]
  build.sh --out DIR [--payload SEED] [--cache DIR] [--vepk PACKER]
      Stage complete offline Scala plugin directory into DIR/scala (and DIR/scala.vepk if --vepk is set)
  build.sh pack EDITOR [--payload SEED] [--cache DIR] [--staged DIR] [--out DIR]
      Stage (unless --staged is supplied) and pack + validate scala.vepk using a VEdit AppImage or AppDir
EOF
  exit 2
}

read_manifest_field() {
  python3 - "$project/plugin/plugin.json" "$1" <<'PY'
import json
import re
import sys

with open(sys.argv[1], encoding="utf-8") as manifest:
    data = json.load(manifest)
field = sys.argv[2]
value = data.get(field)
if field == "id":
    if not isinstance(value, str) or re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,127}", value) is None:
        sys.exit("Invalid id in plugin/plugin.json")
elif field == "version":
    if not isinstance(value, str) or re.fullmatch(r"(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})", value) is None:
        sys.exit("Invalid version in plugin/plugin.json")
else:
    if not isinstance(value, str) or not value:
        sys.exit(f"Invalid {field} in plugin/plugin.json")
print(value)
PY
}

build_peer_local() {
  local build_dir=${1:-"$project/dist/build"}
  cmake -S "$project" -B "$build_dir" -DCMAKE_BUILD_TYPE=Release
  cmake --build "$build_dir" --parallel "${VEDIT_SCALA_BUILD_JOBS:-2}"
  for program in vedit-scala vedit-scala-profile-config; do
    LC_ALL=C readelf -h "$build_dir/$program" | grep -E 'Machine:[[:space:]]+Advanced Micro Devices X86-64' >/dev/null
  done
}

stage_plugin() {
  source "$project/scripts/versions.env"
  local payload=${VEDIT_SCALA_PAYLOAD:-} out= cache= packer=
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --payload) payload=$(realpath -e -- "${2:?}") ;;
      --out) out=$(realpath -m -- "${2:?}") ;;
      --cache) cache=$(realpath -m -- "${2:?}") ;;
      --vepk) packer=$(realpath -e -- "${2:?}") ;;
      *) echo "Unknown Scala stage option: $1" >&2; exit 2 ;;
    esac
    shift 2
  done
  if [[ -z "$out" || "$out" == / ]]; then
    echo "Usage: $0 stage --out <directory> [--cache <downloads>] [--payload <existing seed>] [--vepk <installer>]" >&2
    exit 2
  fi
  local plugin_id plugin_version
  plugin_id=$(read_manifest_field id)
  plugin_version=$(read_manifest_field version)

  mkdir -p -- "$out"
  if [[ -e "$out/$plugin_id" || -L "$out/$plugin_id" ]]; then
    echo "Scala output already exists: $out/$plugin_id" >&2
    exit 1
  fi
  local scratch plugin lib repository contamination
  scratch=$(mktemp -d -- "$out/.scala.XXXXXX")
  cleanup_dirs+=("$scratch")
  plugin="$scratch/$plugin_id"
  mkdir -p -- "$plugin"

  bash "$project/scripts/build-peer.sh" "$plugin" "$scratch/peer"

  if [ -z "$payload" ]; then
    payload="$scratch/payload"
    bash "$project/scripts/build-payload.sh" "$payload" "${cache:-"$out/.scala-downloads"}"
  fi
  for pin in SCALA_JDK_SHA256 SCALA_CLI_SHA256 SBT_SHA256 CS_SHA256 METALS_COORD BLOOP_COORD MTAGS_MAIN_COORD MTAGS_LEGACY_COORD; do
    grep -Fxq "$pin=${!pin}" "$payload/PAYLOAD.env" || {
      echo "Scala seed does not match pinned $pin" >&2
      exit 1
    }
  done
  for file in jdk/bin/java jdk/lib/server/libjvm.so scala-cli/scala-cli sbt/bin/sbt cs/cs sbt-home/boot scala-cli-cache/.scala3-prewarmed coursier-cache; do
    test -e "$payload/$file" || {
      echo "Scala seed lacks $file" >&2
      exit 1
    }
  done

  lib="$plugin/usr/lib/scala"
  mkdir -p -- "$plugin/licenses"
  install -m 0644 "$project/plugin/plugin.json" "$project/LICENSE" "$project/plugin/NOTICE.txt" "$plugin/"
  install -m 0644 "$payload/licenses/"*.txt "$project/plugin/licenses/Apache-2.0.txt" "$plugin/licenses/"
  install -m 0644 "$payload/"{PAYLOAD.env,METALS-PAYLOAD.txt,SOURCES.txt} "$lib/"
  printf '%s\n' "$METALS_COORD" > "$lib/metals-coordinate"
  repository=$(sed -n 's/^MAVEN_REPOSITORY=//p' "$payload/PAYLOAD.env")
  # Seeds predating repository metadata used repo1 in their URL-keyed caches.
  printf '%s\n' "${repository:-https://repo1.maven.org/maven2}" > "$lib/maven-repository"
  cp -a --reflink=auto -- "$payload/"{jdk,scala-cli,sbt,cs,sbt-home,scala-cli-cache,coursier-cache} "$lib/"
  find "$lib" -type f \( -name '*.log' -o -name '*.lock' -o -name 'sbt.boot.lock' \) -delete
  contamination=$(find "$lib" -type f \( -iname '*spinalhdl*' -o -iname 'chisel*.jar' -o -iname '*firtool*' \) -print -quit)
  if [ -n "$contamination" ]; then
    echo "Scala base seed contains an HDL artifact: $contamination" >&2
    exit 1
  fi
  mv -- "$lib/jdk/bin/java" "$lib/jdk/bin/java.bin"
  install -m 0755 "$project/plugin/scripts/java.sh" "$lib/jdk/bin/java"
  for tool in java scala-cli sbt metals scala-example; do
    install -m 0755 "$project/plugin/scripts/run-tool.sh" "$plugin/bin/$tool"
  done
  install -m 0755 "$project/plugin/scripts/build-sbt-extension.sh" "$lib/build-sbt-extension.sh"
  install -m 0644 "$project/plugin/scripts/prewarm.sh" "$lib/prewarm.sh"
  install -m 0644 "$project/third_party/picojson/LICENSE" "$plugin/licenses/PicoJSON-BSD-2-Clause.txt"
  cp -a -- "$project/plugin/example" "$plugin/example"
  printf '%s-%s\n' "$plugin_version" \
    "$(sha256sum "$lib/PAYLOAD.env" "$project/plugin/scripts/run-tool.sh" | awk '{print $1}' | sha256sum | cut -c1-16)" \
    > "$lib/cache-key"
  chmod -R a+rX -- "$plugin"
  if [ -n "$packer" ]; then
    "$packer" pack "$plugin" "$out/$plugin_id.vepk"
  fi
  mv -T -- "$plugin" "$out/$plugin_id"
  printf 'STAGED id=%s root=%s bytes=%s\n' "$plugin_id" "$out/$plugin_id" "$(du -sb "$out/$plugin_id" | cut -f1)"
}

pack_plugin() {
  [[ $# -ge 1 ]] || usage
  local editor
  editor=$(realpath -e -- "$1")
  shift

  local -a launch
  if [[ -d $editor && -x $editor/AppRun ]]; then
    launch=("$editor/AppRun")
  elif [[ -f $editor && -x $editor ]]; then
    launch=("$editor" --appimage-extract-and-run)
  else
    echo "Expected an executable AppImage or an AppDir: $editor" >&2
    exit 2
  fi

  local payload=${VEDIT_SCALA_PAYLOAD:-} cache="$project/dist/downloads" staged="" out_dir="$project/dist/packages"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --payload) payload=$(realpath -e -- "${2:?}") ;;
      --cache) cache=$(realpath -m -- "${2:?}") ;;
      --staged) staged=$(realpath -e -- "${2:?}") ;;
      --out) out_dir=$(realpath -m -- "${2:?}") ;;
      *) echo "Unknown pack option: $1" >&2; exit 2 ;;
    esac
    shift 2
  done

  local plugin_id
  plugin_id=$(read_manifest_field id)

  if [[ -z $staged ]]; then
    local stage_parent="$project/dist/stage"
    mkdir -p "$stage_parent"
    if [[ -e "$stage_parent/$plugin_id" || -L "$stage_parent/$plugin_id" ]]; then
      chmod -R u+rwX -- "$stage_parent/$plugin_id" 2>/dev/null || true
      rm -rf -- "$stage_parent/$plugin_id"
    fi
    local -a stage_args=(--out "$stage_parent" --cache "$cache")
    if [[ -n $payload ]]; then
      stage_args+=(--payload "$payload")
    fi
    stage_plugin "${stage_args[@]}"
    staged="$stage_parent/$plugin_id"
  fi

  mkdir -p "$out_dir"
  local package="$out_dir/$plugin_id.vepk"
  "${launch[@]}" --vepk pack "$staged" "$package"
  "${launch[@]}" --vepk validate "$package"
  printf 'Package: %s\n' "$package"
}

if [[ $# -eq 0 ]]; then
  usage
fi

case "$1" in
  peer|build)
    [[ $# -eq 1 ]] || usage
    build_peer_local "$project/dist/build"
    printf 'Built: %s\nBuilt: %s\n' \
      "$project/dist/build/vedit-scala" \
      "$project/dist/build/vedit-scala-profile-config"
    ;;
  check)
    [[ $# -eq 1 ]] || usage
    build_peer_local "$project/dist/build"
    ctest --test-dir "$project/dist/build" --output-on-failure
    VEDIT_SCALA_PEER="$project/dist/build/vedit-scala" \
      python3 -B -m unittest "$project/tests/test_scala_protocol.py" -v
    ;;
  stage)
    shift
    stage_plugin "$@"
    ;;
  pack)
    shift
    pack_plugin "$@"
    ;;
  --*)
    # Backwards-compatible invocation matching upstream plugins/scala/build.sh
    stage_plugin "$@"
    ;;
  -h|--help)
    usage
    ;;
  *)
    usage
    ;;
esac
