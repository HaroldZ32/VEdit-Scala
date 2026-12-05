#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )); then
  echo "Usage: $0 STAGED_SCALA_ROOT CMAKE_BUILD_DIR" >&2
  exit 2
fi
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
plugin=$(realpath -e -- "$1")
build=$(realpath -m -- "$2")

cmake -S "$root" -B "$build" -DCMAKE_BUILD_TYPE=Release
cmake --build "$build" --parallel "${VEDIT_SCALA_BUILD_JOBS:-2}"
ctest --test-dir "$build" --output-on-failure
for program in vedit-scala vedit-scala-profile-config; do
  LC_ALL=C readelf -h "$build/$program" | grep -E 'Machine:[[:space:]]+Advanced Micro Devices X86-64'
done
install -D -m 0755 "$build/vedit-scala" "$plugin/bin/vedit-scala"
install -D -m 0755 "$build/vedit-scala-profile-config" "$plugin/usr/lib/scala/profile-config"
