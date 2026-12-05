#!/usr/bin/env bash
set -euo pipefail

root=$(realpath -e -- "$1")
mode=$2
scala="$root/scala"
test -x "$scala/bin/sbt"
work=$(mktemp -d "${TMPDIR:-/tmp}/vedit-scala-offline.XXXXXX")
trap 'chmod -R u+rwX -- "${work:?}"; rm -rf -- "$work"' EXIT
export HOME="$work/home" XDG_CACHE_HOME="$work/cache" XDG_CONFIG_HOME="$work/config"
export JDK_JAVA_OPTIONS="-XX:ActiveProcessorCount=2 -XX:+UseSerialGC -Xms32m -Xmx384m"
unset VEDIT_SCALA_PROFILE_ROOT VEDIT_SCALA_SBT_PROFILE
mkdir -p -- "$HOME" "$work/cli"

run_base() {
  printf '%s\n' '@main def hello() = println("SCALA-CLI-OK")' > "$work/cli/Hello.scala"
  "$scala/bin/scala-cli" run --offline --server=false --jvm system "$work/cli" | tee "$work/scala-cli.log"
  grep -Fxq SCALA-CLI-OK "$work/scala-cli.log"
  cp -a -- "$scala/example" "$work/sbt"
  chmod -R u+rwX -- "$work/sbt"
  (cd -- "$work/sbt" && "$scala/bin/sbt" run) | tee "$work/sbt.log"
  grep -Fxq SCALA-SBT-OK "$work/sbt.log"
  "$scala/bin/metals" --version > "$work/metals.log" 2>&1
  grep -E '^metals [0-9]+' "$work/metals.log"
  test -z "$(find "$scala" "$XDG_CACHE_HOME" -type f \( -iname '*spinalhdl*' -o -iname 'chisel*.jar' -o -iname '*firtool*' \) -print -quit)"
}

run_profile() {
  local id=$1 marker=$2 rtl=$3 compiler=$4 foreign=$5
  VEDIT_SCALA_SBT_PROFILE="$id" VEDIT_SCALA_PROFILE_ROOT="$root/$id" \
    VEDIT_SCALA_WORKDIR="$work/examples" "$scala/bin/scala-example" "$id" | tee "$work/$id.log"
  grep -Fq "$marker" "$work/$id.log"
  local path
  path=$(find "$work/examples" -path "*/$id.*/rtl/$rtl" -type f -print -quit)
  test -s "$path"
  grep -Eq '(^|[[:space:]])module[[:space:]]+Counter' "$path"
  local profile_cache
  profile_cache=$(find "$XDG_CACHE_HOME" -type d -path "*/sbt/profiles/$id" -print -quit)
  test -n "$profile_cache"
  test -z "$(find "$profile_cache" -name "$foreign" -print -quit)"
  test "$(find "$profile_cache" -name 'scala-compiler-2.13.*.jar' -printf '%f\n' | sort -u)" = "scala-compiler-$compiler.jar"
  printf 'OFFLINE RTL id=%s %s\n' "$id" "$(sha256sum "$path")"
}

case "$mode" in
  scala)
    test ! -e "$root/spinalhdl" && test ! -e "$root/chisel"
    run_base
    ;;
  spinalhdl)
    test ! -e "$root/chisel"
    run_profile spinalhdl 'SPINALHDL-OK width=8' Counter.v 2.13.12 'chisel*.jar'
    ;;
  chisel)
    test ! -e "$root/spinalhdl"
    run_profile chisel 'CHISEL-OK width=8' Counter.sv 2.13.18 '*spinalhdl*jar'
    ;;
  combined)
    run_profile spinalhdl 'SPINALHDL-OK width=8' Counter.v 2.13.12 'chisel*.jar'
    run_profile chisel 'CHISEL-OK width=8' Counter.sv 2.13.18 '*spinalhdl*jar'
    ;;
  *) echo "Expected scala, spinalhdl, chisel or combined" >&2; exit 2 ;;
esac
printf 'OFFLINE PASS mode=%s\n' "$mode"
