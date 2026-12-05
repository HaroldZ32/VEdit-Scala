#!/bin/sh
set -eu

unset LD_LIBRARY_PATH LD_PRELOAD LOCPATH CLASSPATH
plugin=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
lib="$plugin/usr/lib/scala"
export JAVA_HOME="$lib/jdk"
export PATH="$JAVA_HOME/bin:${PATH:-/usr/bin:/bin}"
export COURSIER_MODE=offline
export COURSIER_REPOSITORIES="$(cat "$lib/maven-repository")"
cache_dir=${XDG_CACHE_HOME:-"$HOME/.cache"}/vedit/scala/$(cat "$lib/cache-key")

fail() {
  printf 'Scala plugin: %s\n' "$*" >&2
  exit 1
}

native() {
  if [ -n "${VEDIT_PLUGIN_EXEC:-}" ]; then
    exec "$VEDIT_PLUGIN_EXEC" -- "$@"
  fi
  exec "$@"
}

profile_selected=false
select_profile() {
  [ "$profile_selected" = false ] || return 0
  profile=${VEDIT_SCALA_SBT_PROFILE:-}
  profile_root=${VEDIT_SCALA_PROFILE_ROOT:-}
  case "$profile_root" in
    /*) ;;
    *) fail 'select an installed sbt profile with its ID and absolute plugin root' ;;
  esac
  config=$(native "$lib/profile-config" "$profile" "$profile_root" "${VEDIT_SCALA_PROFILE_DESCRIPTOR:-}")
  {
    IFS= read -r profile_seed && IFS= read -r profile_key &&
    IFS= read -r profile_common && IFS= read -r profile_example &&
    IFS= read -r profile_tool && IFS= read -r profile_tool_value &&
    IFS= read -r status && [ "$status" = ok ]
  } <<EOF || fail "cannot read launcher settings for $profile"
$config
EOF
  profile_selected=true
}

# Build each writable cache in a sibling temporary directory. A concurrent
# writer can publish its complete copy first without exposing partial contents.
seed_cache() (
  source=$1
  destination=$2
  common=${3:-}
  [ -d "$destination" ] && exit 0
  parent=$(dirname -- "$destination")
  mkdir -p -- "$parent"
  staging=$(mktemp -d -- "$parent/.seed.XXXXXX")
  trap '[ ! -d "$staging" ] || { chmod -R u+rwX -- "${staging:?}"; rm -rf -- "$staging"; }' EXIT
  if [ -n "$common" ] && [ -s "$common" ]; then
    cd -- "$lib/sbt-home"
    while IFS=' ' read -r digest path; do
      case "$path" in
        boot/*|coursier/*|global/*|ivy/*) ;;
        *) fail "invalid common sbt seed path: $path" ;;
      esac
      case "/$path/" in */../*|*//*|*/./*) fail "invalid common sbt seed path: $path" ;; esac
      printf '%s  %s\n' "$digest" "$path" | sha256sum --check --strict --quiet ||
        fail "incompatible shared sbt seed from Scala package: $path"
      mkdir -p -- "$staging/${path%/*}"
      cp --reflink=auto -- "$path" "$staging/$path"
    done < "$common"
  fi
  cp -a --reflink=auto -- "$source/." "$staging/"
  chmod -R u+rwX -- "$staging"
  if ! mv -T -- "$staging" "$destination" 2>/dev/null; then
    [ -d "$destination" ] || fail "cannot install cache at $destination"
  fi
)

run_sbt() {
  if [ -n "${VEDIT_SCALA_SBT_PROFILE:-}${VEDIT_SCALA_PROFILE_ROOT:-}${VEDIT_SCALA_PROFILE_DESCRIPTOR:-}" ]; then
    select_profile
    home="$cache_dir/sbt/profiles/$profile/$profile_key"
    seed_cache "$profile_seed" "$home" "$profile_common"
    if [ -n "$profile_tool" ]; then
      export "$profile_tool=$profile_tool_value"
    fi
  else
    home="$cache_dir/sbt/default"
    seed_cache "$lib/sbt-home" "$home"
  fi
  mkdir -p -- "$home/home"
  export COURSIER_CACHE="$home/coursier"
  exec "$lib/sbt/bin/sbt" -batch --java-home "$JAVA_HOME" \
    -Dsbt.offline=true -Dsbt.boot.lock=false "-Duser.home=$home/home" \
    "-Dsbt.boot.directory=$home/boot" "-Dsbt.ivy.home=$home/ivy" \
    "-Dsbt.coursier.home=$home/coursier" "-Dsbt.global.base=$home/global" \
    "$@"
}

case "${0##*/}" in
  java)
    exec "$JAVA_HOME/bin/java" "$@"
    ;;
  scala-cli)
    seed_cache "$lib/scala-cli-cache" "$cache_dir/scala-cli"
    export COURSIER_CACHE="$cache_dir/scala-cli"
    native "$lib/scala-cli/scala-cli" --power "$@"
    ;;
  sbt)
    run_sbt "$@"
    ;;
  metals)
    seed_cache "$lib/coursier-cache" "$cache_dir/metals/coursier"
    mkdir -p -- "$cache_dir/metals/home"
    export COURSIER_CACHE="$cache_dir/metals/coursier"
    export PATH="$plugin/bin:$PATH"
    native "$lib/cs/cs" launch --repository "$COURSIER_REPOSITORIES" \
      --java-opt "-Duser.home=$cache_dir/metals/home" "$(cat "$lib/metals-coordinate")" -- "$@"
    ;;
  scala-example)
    select_profile
    [ "${1:-}" = "$profile" ] || fail "usage: $0 $profile [sbt arguments]"
    [ -n "$profile_example" ] || fail "$profile does not provide an example"
    shift
    work_base=${VEDIT_SCALA_WORKDIR:-"$cache_dir/examples"}
    mkdir -p -- "$work_base"
    work=$(mktemp -d -- "$work_base/$profile.XXXXXX")
    cp -a --reflink=auto -- "$profile_example/." "$work/"
    chmod -R u+rwX -- "$work"
    printf 'SCALA-EXAMPLE name=%s work=%s\n' "$profile" "$work" >&2
    [ "$#" -gt 0 ] || set -- run
    cd -- "$work"
    run_sbt "$@"
    ;;
  *) fail "unknown launcher ${0##*/}" ;;
esac
