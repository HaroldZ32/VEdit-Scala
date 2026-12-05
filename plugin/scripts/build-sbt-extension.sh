#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source "$here/prewarm.sh"

provider=$(realpath -e -- "$1")
profile=$2
compiler=$3
required_jar=$4
shift 4
scala= out= input= packer=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --scala) scala=$(realpath -e -- "${2:?}") ;;
    --out) out=$(realpath -m -- "${2:?}") ;;
    --seed) input=$(realpath -e -- "${2:?}") ;;
    --vepk) packer=$(realpath -e -- "${2:?}") ;;
    *) echo "Unknown $profile build option: $1" >&2; exit 2 ;;
  esac
  shift 2
done
if [[ -z "$out" || "$out" == / || -z "$scala" ]]; then
  echo "Usage: $provider/build.sh --scala <Scala plugin root> --out <output root> [--seed <prepared cache>] [--vepk <installer>]" >&2
  exit 2
fi
lib="$scala/usr/lib/scala"
test -x "$lib/jdk/bin/java" && test -x "$lib/sbt/bin/sbt" && test -d "$lib/sbt-home"
mkdir -p -- "$out"
if [[ -e "$out/$profile" || -L "$out/$profile" ]]; then
  echo "$profile output already exists: $out/$profile" >&2
  exit 1
fi
stage=$(mktemp -d -- "$out/.$profile.XXXXXX")
trap 'rm -rf -- "${stage:?}"' EXIT

author_example() {
  local work=$1 home=$2
  local repositories="$home/global/repositories_force"
  mkdir -p -- "$work" "$home/home" "$home/global"
  cp -a -- "$provider/example/." "$work/"
  (
    cd -- "$work"
    unset COURSIER_MODE VEDIT_SCALA_PROFILE_ROOT VEDIT_SCALA_SBT_PROFILE VEDIT_SCALA_PROFILE_DESCRIPTOR
    export JAVA_HOME="$lib/jdk" PATH="$lib/jdk/bin:$PATH"
    export HOME="$home/home" COURSIER_CACHE="$home/coursier"
    # Reuse the repository recorded by the Scala seed, including its mirror.
    COURSIER_REPOSITORIES=$(cat "$lib/maven-repository")
    export COURSIER_REPOSITORIES
    sbt_repositories > "$repositories"
    if [ -n "${VEDIT_SBT_TOOL_NAME:-}" ]; then
      unset "${VEDIT_SBT_TOOL_PATH_ENV:?}"
      export "${VEDIT_SBT_TOOL_CACHE_ENV:?}=$home/${VEDIT_SBT_TOOL_SEED:?}"
    fi
    run_prewarm "$profile sbt prewarm" "$stage/prewarm.log" \
      "$lib/sbt/bin/sbt" -batch --java-home "$JAVA_HOME" \
      -Dsbt.offline=false -Dsbt.override.build.repos=true "-Dsbt.repository.config=$repositories" \
      "-Duser.home=$HOME" "-Dsbt.boot.directory=$home/boot" "-Dsbt.ivy.home=$home/ivy" \
      "-Dsbt.coursier.home=$home/coursier" "-Dsbt.global.base=$home/global" run
  )
}
if [ -z "$input" ]; then
  input="$stage/prewarm"
  author_example "$stage/example-work" "$input"
fi

compilers=$(find "$input" -name 'scala-compiler-2.13.*.jar' -printf '%f\n' | LC_ALL=C sort -u)
if [[ "$compilers" != "scala-compiler-$compiler.jar" || -z "$(find "$input" -name "$required_jar" -print -quit)" ]]; then
  echo "$profile seed must contain $required_jar and only Scala $compiler as the project compiler" >&2
  exit 1
fi
while IFS= read -r pattern; do
  [ -n "$pattern" ] || continue
  match=$(find "$input" -iname "$pattern" -print -quit)
  if [ -n "$match" ]; then
    echo "$profile seed contains an unrelated artifact: $match" >&2
    exit 1
  fi
done <<< "${VEDIT_SBT_EXCLUDED_FILES:-}"

plugin="$stage/$profile"
mkdir -p -- "$plugin/seed"
install -m 0644 "$provider/"{plugin.json,profile.json,LICENSE,NOTICE.txt} "$plugin/"
cp -a -- "$provider/example" "$provider/licenses" "$plugin/"
common="$plugin/common-files.sha256"
: > "$common"
(
  cd -- "$input"
  for tree in boot coursier ivy global; do
    if [ ! -d "$tree" ]; then continue; fi
    find "$tree" -type f ! -name '*.log' ! -name '*.lock' -print0
  done | LC_ALL=C sort -z | while IFS= read -r -d '' file; do
    if [[ "$file" == *$'\n'* || "$file" == *\\* ]]; then
      echo "Unsupported seed path: $file" >&2
      exit 1
    fi
    if [[ -f "$lib/sbt-home/$file" ]] && cmp -s -- "$file" "$lib/sbt-home/$file"; then
      sha256sum -- "$file" >> "$common"
    else
      cp --parents --preserve=mode --reflink=auto -- "$file" "$plugin/seed/"
    fi
  done
)
if [ -n "${VEDIT_SBT_TOOL_NAME:-}" ]; then
  tool_name=$VEDIT_SBT_TOOL_NAME
  tool=$(find "$input/${VEDIT_SBT_TOOL_SEED:?}" -type f -name "$tool_name" -print)
  [[ -n "$tool" && "$tool" != *$'\n'* && -x "$tool" ]] || {
    echo "$profile seed must provide exactly one executable $tool_name" >&2; exit 1;
  }
  printf '%s  %s\n' "${VEDIT_SBT_TOOL_SHA256:?}" "$tool" | sha256sum --check --strict --quiet
  mkdir -p -- "$plugin/tools"
  install -m 0755 "$provider/$tool_name.sh" "$plugin/tools/$tool_name"
  install -m 0755 "$tool" "$plugin/tools/$tool_name.bin"
fi
(
  cd -- "$plugin"
  find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | cut -c1-16
) > "$stage/cache-key"
install -m 0644 "$stage/cache-key" "$plugin/cache-key"
chmod -R a+rX -- "$plugin"
if [ -n "$packer" ]; then
  "$packer" pack "$plugin" "$out/$profile.vepk"
fi
mv -T -- "$plugin" "$out/$profile"
printf 'STAGED id=%s root=%s bytes=%s common-files=%s\n' "$profile" "$out/$profile" "$(du -sb "$out/$profile" | cut -f1)" "$(wc -l < "$out/$profile/common-files.sha256")"
