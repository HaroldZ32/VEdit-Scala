#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "Usage: $0 <base-payload-out> <download-cache>" >&2
  exit 2
fi
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
OUT=$(realpath -m -- "$1")
CACHE=$(realpath -m -- "$2")
if [[ "$OUT/" == "$CACHE/"* || "$CACHE/" == "$OUT/"* ]]; then
  echo 'Scala payload output and download cache must be disjoint directories' >&2
  exit 2
fi
LICENCES="$root/plugin/licenses"
log() { printf '[scala-payload] %s\n' "$*"; }
source "$root/scripts/versions.env"
source "$root/plugin/scripts/prewarm.sh"
mkdir -p "$CACHE" "$OUT" "$OUT/licenses"
# sbt's Unix socket must live in a writable, short path independent of the host
# session and the potentially long workspace path.
XDG_RUNTIME_DIR=$(mktemp -d "${TMPDIR:-/tmp}/vedit-scala.XXXXXX")
export XDG_RUNTIME_DIR
export COURSIER_REPOSITORIES="${VEDIT_MAVEN_REPOSITORY:-https://repo.maven.apache.org/maven2}"
export COURSIER_JVM_CACHE="$CACHE/jvm"
trap 'rm -rf -- "$XDG_RUNTIME_DIR"' EXIT
export XDG_CACHE_HOME="$CACHE/host-cache" XDG_CONFIG_HOME="$CACHE/host-config"

# Pinned download with a hard sha256 check.
fetch() {
  local url=$1 sha=$2 dest=$3
  if [ -f "$dest" ] && [ "$(sha256sum "$dest" | cut -d' ' -f1)" = "$sha" ]; then
    log "cached $(basename "$dest") sha256=$sha"
    return 0
  fi
  log "fetch $url"
  curl --fail --silent --show-error --location --retry 3 --retry-delay 2 -o "$dest" "$url" || {
    echo "ERROR: download failed: $url" >&2; return 1; }
  local actual
  actual=$(sha256sum "$dest" | cut -d' ' -f1)
  [ "$actual" = "$sha" ] || {
    echo "ERROR: sha256 mismatch for $dest: expected $sha got $actual" >&2; return 1; }
  log "sha256 OK $(basename "$dest")"
}

# --- JDK 21 (Temurin) --------------------------------------------------------
fetch "$SCALA_JDK_URL" "$SCALA_JDK_SHA256" "$CACHE/jdk.tar.gz"
rm -rf "$OUT/jdk"
mkdir -p "$OUT/jdk"
tar xzf "$CACHE/jdk.tar.gz" -C "$OUT/jdk" --strip-components=1
[ -x "$OUT/jdk/bin/java" ] || { echo "ERROR: jdk/bin/java missing" >&2; exit 1; }
# Build-only parts of the JDK: jmods/ is for jlink, src.zip for IDEs. Neither is
# used at runtime, and together they are ~150 MB of the payload.
rm -rf "$OUT/jdk/jmods" "$OUT/jdk/lib/src.zip" "$OUT/jdk/man"
log "JDK $("$OUT/jdk/bin/java" -version 2>&1 | head -1)"

# --- scala-cli (static) ------------------------------------------------------
fetch "$SCALA_CLI_URL" "$SCALA_CLI_SHA256" "$CACHE/scala-cli.gz"
rm -rf "$OUT/scala-cli"
mkdir -p "$OUT/scala-cli"
gzip -dc "$CACHE/scala-cli.gz" > "$OUT/scala-cli/scala-cli"
chmod 0755 "$OUT/scala-cli/scala-cli"
log "scala-cli $("$OUT/scala-cli/scala-cli" version --offline 2>/dev/null | head -1 || echo '<version offline>')"

# --- coursier `cs` (static) --------------------------------------------------
fetch "$CS_URL" "$CS_SHA256" "$CACHE/cs.gz"
rm -rf "$OUT/cs"
mkdir -p "$OUT/cs"
gzip -dc "$CACHE/cs.gz" > "$OUT/cs/cs"
chmod 0755 "$OUT/cs/cs"
log "cs $("$OUT/cs/cs" version 2>/dev/null | head -1)"

# --- sbt 1.x ----------------------------------------------------------------
fetch "$SBT_URL" "$SBT_SHA256" "$CACHE/sbt.tgz"
rm -rf "$OUT/sbt"
mkdir -p "$OUT/sbt"
tar xzf "$CACHE/sbt.tgz" -C "$OUT/sbt" --strip-components=1
[ -x "$OUT/sbt/bin/sbt" ] || { echo "ERROR: sbt/bin/sbt missing" >&2; exit 1; }
# sbtn is the thin CLIENT for attaching to a running sbt server. It is built
# against glibc 2.34 (readelf -V: GLIBC_2.34), so it cannot run on the CentOS 7
# baseline, and nothing in this plugin uses it (`sbt` without --client drives
# the launcher directly). Shipping a binary that cannot start would fail the
# symbol gate for no benefit.
rm -f "$OUT/sbt/bin/sbtn-"*
log "sbt launcher $(grep -m1 '^sbt.version\|^version' "$OUT/sbt/conf/sbtopts" 2>/dev/null || echo "$SBT_VERSION")"

JAVA_HOME="$OUT/jdk"
export JAVA_HOME
export PATH="$OUT/jdk/bin:$PATH"

# --- prewarm the sbt boot / ivy / coursier homes -----------------------------
# A throwaway project with the SAME sbt and Scala version the product lane uses.
# The three homes are redirected INTO the payload, which is exactly what the
# plugin wrappers set at run time (`SBT_OPTS` + `-Dsbt.boot.directory` ...).
SBT_HOME="$OUT/sbt-home"
PREWARM="$CACHE/prewarm-sbt"
SBT_REPOSITORIES="$SBT_HOME/global/repositories_force"
# Coursier's cache keys include the repository URL. Rewarm on a mirror change.
if ! cmp -s "$SBT_REPOSITORIES" <(sbt_repositories); then
  rm -f -- "$OUT"/{sbt-home/.prewarmed,scala-cli-cache/.prewarmed,scala-cli-cache/.scala3-prewarmed,coursier-cache/.prewarmed,coursier-cache/.gaps-preloaded}
fi
if [ -f "$SBT_HOME/.prewarmed" ]; then
  log "sbt homes already prewarmed at $SBT_HOME"
else
  rm -rf "$SBT_HOME" "$PREWARM"
  mkdir -p "$SBT_HOME/home" "$SBT_HOME/global" "$PREWARM/project" "$PREWARM/src/main/scala"
  printf 'sbt.version=%s\n' "$SBT_VERSION" > "$PREWARM/project/build.properties"
  printf 'scalaVersion := "%s"\n' "$SCALA_MAIN_VERSION" > "$PREWARM/build.sbt"
  printf 'object Hello { def main(args: Array[String]): Unit = println("hello") }\n' \
    > "$PREWARM/src/main/scala/Hello.scala"
  # The launcher's repositories_force also keeps offline sbt on the seeded URL.
  sbt_repositories > "$SBT_REPOSITORIES"
  log "prewarming sbt (boot/ivy/coursier)"
  ( cd "$PREWARM"
    export HOME="$SBT_HOME/home" COURSIER_CACHE="$SBT_HOME/coursier"
    run_prewarm "sbt prewarm" "$SBT_HOME/prewarm.log" \
      "$OUT/sbt/bin/sbt" -batch -Duser.home="$SBT_HOME/home" \
      -Dsbt.boot.directory="$SBT_HOME/boot" \
      -Dsbt.ivy.home="$SBT_HOME/ivy" \
      -Dsbt.coursier.home="$SBT_HOME/coursier" \
      -Dsbt.global.base="$SBT_HOME/global" \
      -Dsbt.override.build.repos=true "-Dsbt.repository.config=$SBT_REPOSITORIES" compile
  )
  : > "$SBT_HOME/.prewarmed"
  log "sbt homes consumed: $(du -sh "$SBT_HOME" | cut -f1)"
fi

# --- prewarm the scala-cli cache --------------------------------------------
# scala-cli resolves the compiler/library through a coursier cache; shipping that
# cache is what makes `scala-cli run --offline` work with no network.
SCALA_CLI_CACHE="$OUT/scala-cli-cache"
if [ -f "$SCALA_CLI_CACHE/.prewarmed" ]; then
  log "scala-cli cache already prewarmed"
else
  rm -rf "$SCALA_CLI_CACHE" "$CACHE/prewarm-scala-cli"
  mkdir -p "$SCALA_CLI_CACHE" "$CACHE/prewarm-scala-cli"
  printf 'object Hello { def main(args: Array[String]): Unit = println("hello") }\n' \
    > "$CACHE/prewarm-scala-cli/Hello.scala"
  printf '//> using scala %s\n' "$SCALA_MAIN_VERSION" \
    > "$CACHE/prewarm-scala-cli/project.scala"
  log "prewarming scala-cli cache (one online compile)"
  ( cd "$CACHE/prewarm-scala-cli"
    export COURSIER_CACHE="$SCALA_CLI_CACHE"
    run_prewarm "scala-cli prewarm" "$SCALA_CLI_CACHE/prewarm.log" \
      "$OUT/scala-cli/scala-cli" compile --server=false --jvm system .
  )
  : > "$SCALA_CLI_CACHE/.prewarmed"
  log "scala-cli cache consumed: $(du -sh "$SCALA_CLI_CACHE" | cut -f1)"
fi

# --- Metals payload (metals + Bloop + mtags for both Scala versions) --------
CS_CACHE="$OUT/coursier-cache"
if [ -f "$CS_CACHE/.prewarmed" ]; then
  log "coursier cache already prewarmed"
else
  rm -rf "$CS_CACHE"
  mkdir -p "$CS_CACHE"
  export COURSIER_CACHE="$CS_CACHE"
  log "resolving the Metals payload"
  run_prewarm "coursier fetch" "$CS_CACHE/fetch.log" \
    "$OUT/cs/cs" fetch --repository "$COURSIER_REPOSITORIES" \
      "$METALS_COORD" "$BLOOP_COORD" "$MTAGS_MAIN_COORD" "$MTAGS_LEGACY_COORD"
  # `cs fetch` resolves the classpath; `cs launch` (the exact command the plugin
  # wrapper runs) resolves what a LAUNCH needs, and the two graphs can ask for
  # different versions of the same artifact (observed: unroll-annotation 0.3.0
  # vs 0.1.12). Prewarming the launch itself is what makes the shipped cache
  # sufficient — without it the offline launch fails on that missing pom.
  log "prewarming the Metals launcher exactly as bin/metals runs it"
  run_prewarm "Metals launcher prewarm" "$CS_CACHE/launch.log" \
    "$OUT/cs/cs" launch --repository "$COURSIER_REPOSITORIES" "$METALS_COORD" -- --version
  # And prove the SAME cache answers with no network, at build time.
  COURSIER_CACHE="$CS_CACHE" COURSIER_MODE=offline "$OUT/cs/cs" launch \
      --repository "$COURSIER_REPOSITORIES" "$METALS_COORD" -- --version \
      > "$CS_CACHE/launch-offline.log" 2>&1 || {
    echo "ERROR: the prewarmed cache is not enough for an offline Metals launch" >&2
    tail -30 "$CS_CACHE/launch-offline.log" >&2
    exit 1
  }
  : > "$CS_CACHE/.prewarmed"
  log "coursier cache consumed: $(du -sh "$CS_CACHE" | cut -f1)"
fi

# --- the T20 spike's gap preloads (#2-#5 of its network-point sweep) ---------
# Resolving the Metals coordinates alone does NOT bring in what the
# Metals <-> scala-cli BSP path resolves LATER, at session time; offline each of
# these used to fail with "Error downloading …". They are resolved into the SAME
# shipped cache that the bin/metals wrapper exports (COURSIER_CACHE), so the
# offline session never asks Maven Central for them:
#
#   #2 com.sourcegraph:semanticdb-javac      — Java semanticdb, resolved by
#      Metals itself; the embedded-coursier fallback is then never needed.
#   #3 ch.epfl.scala:bloop-frontend_2.12:2.1.2 — the Bloop that scala-cli's BSP
#      launches (a DIFFERENT build than the bundled 1.5.18).
#   #4 org.scalameta:semanticdb-scalac_2.13.18 + org.scala-lang:scala2-sbt-bridge
#      — the Scala 2.13.18 compile bridge and its semanticdb plugin.
#   #5 org.scala-lang:scala3-compiler_3/scala3-sbt-bridge — the Scala 3 default
#      scala-cli picks for a project that pins no version (3.9.0 for scala-cli
#      1.18.0).
#
# The versions live here and move with METALS_VERSION / SCALA_CLI_VERSION: they
# are the coordinates THOSE two versions ask for, not independent upgrades.
: "${SEMANTICDB_JAVAC_VERSION:=0.12.3}"
: "${BLOOP_BSP_VERSION:=2.1.2}"
: "${SEMANTICDB_SCALAC_VERSION:=4.17.4}"
: "${SCALA3_DEFAULT_VERSION:=3.9.0}"
GAP_COORDS=(
  "com.sourcegraph:semanticdb-javac:${SEMANTICDB_JAVAC_VERSION}"
  "ch.epfl.scala:bloop-frontend_2.12:${BLOOP_BSP_VERSION}"
  "org.scalameta:semanticdb-scalac_${SCALA_MAIN_VERSION}:${SEMANTICDB_SCALAC_VERSION}"
  "org.scala-lang:scala2-sbt-bridge:${SCALA_MAIN_VERSION}"
  "org.scala-lang:scala3-compiler_3:${SCALA3_DEFAULT_VERSION}"
  "org.scala-lang:scala3-sbt-bridge:${SCALA3_DEFAULT_VERSION}"
)
# The Bloop BSP launcher's OWN runtime pieces. They belong to a launcher graph,
# not to bloop-frontend's compile graph (its POM leaves them out), so a plain
# `cs fetch` downloads their POMs and NOT their jars — and without the jars
# scala-cli's BSP dies with `Error getting Bloop class path` before it can
# answer `build/initialize`. They are therefore fetched `--intransitive`, which
# asks for the artifact itself.
GAP_RUNTIME_COORDS=(
  "org.scala-lang:scala-library:2.12.21"
  "org.scala-lang:scala2-sbt-bridge:${SCALA_LEGACY_VERSION}"
  "io.get-coursier:interface:1.0.28"
  "org.jline:jline-terminal:3.27.1"
  "org.jline:jline-terminal-jni:3.27.1"
  "org.jline:jline-native:3.27.1"
)
if [ -f "$CS_CACHE/.gaps-preloaded" ]; then
  log "T20 gap coordinates already present in $CS_CACHE"
else
  log "preloading the T20 gap coordinates (semanticdb-javac, BSP Bloop, both sbt bridges, Scala 3 default)"
  # Resolve into a FRESH cache, then merge it into the shipped one. Resolving
  # directly into a cache that already holds Metals/mtags lets conflict
  # resolution pick the versions ALREADY there and fetch only the POMs of these
  # (observed: scala-library 2.12.21 / jline 3.27.1 pom-only, no jar), which is
  # exactly the failure this block exists to remove.
  GAP_CACHE="$CACHE/preload-gaps"
  rm -rf "$GAP_CACHE"
  mkdir -p "$GAP_CACHE"
  COURSIER_CACHE="$GAP_CACHE" run_prewarm "gap preload" "$CS_CACHE/preload-gaps.log" \
    "$OUT/cs/cs" fetch --repository "$COURSIER_REPOSITORIES" "${GAP_COORDS[@]}"
  COURSIER_CACHE="$GAP_CACHE" run_prewarm "gap runtime preload" "$CS_CACHE/preload-gaps-runtime.log" \
    "$OUT/cs/cs" fetch --repository "$COURSIER_REPOSITORIES" --intransitive "${GAP_RUNTIME_COORDS[@]}"
  # Same URL-keyed layout as the shipped cache, so a plain merge is safe.
  ( cd "$GAP_CACHE" && tar cf - . ) | ( cd "$CS_CACHE" && tar xf - )
  : > "$CS_CACHE/.gaps-preloaded"
fi

# #5's run lane: scala-cli's OWN cache must answer the same default too, so an
# offline `scala-cli run` of a project with no `using scala` directive works.
# Compiling the unpinned project IS the prewarm — no version is assumed here.
if [ -f "$SCALA_CLI_CACHE/.scala3-prewarmed" ]; then
  log "scala-cli Scala-3 default already prewarmed"
else
  rm -rf "$CACHE/prewarm-scala-cli3"
  mkdir -p "$CACHE/prewarm-scala-cli3"
  cat > "$CACHE/prewarm-scala-cli3/Hello3.scala" <<'SCALA'
// Deliberately NO `using scala` directive: this project must resolve whatever
// Scala 3 version scala-cli defaults to, which is exactly the offline gap.
object Hello3 { def main(args: Array[String]): Unit = println("hello3") }
SCALA
  log "prewarming the scala-cli Scala-3 default (one online compile)"
  ( cd "$CACHE/prewarm-scala-cli3"
    export COURSIER_CACHE="$SCALA_CLI_CACHE"
    run_prewarm "scala-cli Scala-3 prewarm" "$SCALA_CLI_CACHE/prewarm-scala3.log" \
      "$OUT/scala-cli/scala-cli" compile --server=false --jvm system .
  )
  : > "$SCALA_CLI_CACHE/.scala3-prewarmed"
fi

# Record WHICH mtags each Scala version really got (the two pin at different
# Metals versions on purpose — mtags is published per Scala version).
{
  echo "# Metals payload (resolved at build time)"
  echo "$METALS_COORD"
  echo "$BLOOP_COORD"
  echo "$MTAGS_MAIN_COORD"
  echo "$MTAGS_LEGACY_COORD"
  echo "# T20 gap preloads (#2-#5), resolved into the same cache"
  printf '%s\n' "${GAP_COORDS[@]}"
  echo "# jars in the coursier cache"
  find "$CS_CACHE" -name '*.jar' -printf '%f\n' | sort | sed -n '1,400p'
} > "$OUT/METALS-PAYLOAD.txt"

# --- licences ----------------------------------------------------------------
# Temurin ships the GPLv2 + Classpath Exception texts inside legal/.
mkdir -p "$OUT/licenses"
if [ -f "$OUT/jdk/legal/java.base/LICENSE" ]; then
  install -m 0644 "$OUT/jdk/legal/java.base/LICENSE" "$OUT/licenses/temurin-GPL-2.0.txt"
fi
if [ -f "$OUT/jdk/legal/java.base/ASSEMBLY_EXCEPTION" ]; then
  install -m 0644 "$OUT/jdk/legal/java.base/ASSEMBLY_EXCEPTION" \
    "$OUT/licenses/temurin-Classpath-Exception.txt"
fi
install -m 0644 "$LICENCES/Apache-2.0.txt" "$OUT/licenses/scala-cli-Apache-2.0.txt"
install -m 0644 "$LICENCES/Apache-2.0.txt" "$OUT/licenses/sbt-Apache-2.0.txt"
install -m 0644 "$LICENCES/Apache-2.0.txt" "$OUT/licenses/coursier-Apache-2.0.txt"
install -m 0644 "$LICENCES/Apache-2.0.txt" "$OUT/licenses/metals-Apache-2.0.txt"
install -m 0644 "$LICENCES/Apache-2.0.txt" "$OUT/licenses/bloop-Apache-2.0.txt"
install -m 0644 "$LICENCES/Apache-2.0.txt" "$OUT/licenses/scala-Apache-2.0.txt"

# --- source offer (GPLv2+CE requires one) ------------------------------------
cat > "$OUT/SOURCES.txt" <<SRC
# Source offer for the GPLv2 + Classpath Exception component (Temurin JDK 21).
# The plugin ships binaries; the corresponding sources are the upstream
# OpenJDK/Temurin source releases named below, available for at least three
# years from the URLs on the same page as the binary.
JDK=${SCALA_JDK_VERSION}
JDK_BINARY_URL=${SCALA_JDK_URL}
JDK_SOURCE_URL=https://github.com/adoptium/jdk21u/tree/jdk-${SCALA_JDK_VERSION/_/+}
JDK_SOURCE_OFFER="the Temurin/OpenJDK 21 source tree at the tag of this release (jdk-21.0.13+9), obtainable from Adoptium/OpenJDK for at least three years"
SRC

# --- manifest ---------------------------------------------------------------
{
  echo "SCALA_JDK_VERSION=$SCALA_JDK_VERSION"
  echo "SCALA_JDK_SHA256=$SCALA_JDK_SHA256"
  echo "SCALA_CLI_VERSION=$SCALA_CLI_VERSION"
  echo "SCALA_CLI_SHA256=$SCALA_CLI_SHA256"
  echo "SBT_VERSION=$SBT_VERSION"
  echo "SBT_SHA256=$SBT_SHA256"
  echo "CS_VERSION=$CS_VERSION"
  echo "CS_SHA256=$CS_SHA256"
  echo "METALS_VERSION=$METALS_VERSION"
  echo "BLOOP_VERSION=$BLOOP_VERSION"
  echo "METALS_COORD=$METALS_COORD"
  echo "BLOOP_COORD=$BLOOP_COORD"
  echo "MTAGS_MAIN_COORD=$MTAGS_MAIN_COORD"
  echo "MTAGS_LEGACY_COORD=$MTAGS_LEGACY_COORD"
  echo "SCALA_MAIN_VERSION=$SCALA_MAIN_VERSION"
  echo "SCALA_LEGACY_VERSION=$SCALA_LEGACY_VERSION"
  echo "MAVEN_REPOSITORY=$COURSIER_REPOSITORIES"
} > "$OUT/PAYLOAD.env"
