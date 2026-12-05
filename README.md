# VEdit Scala Plugin (`VEdit-Scala`)

English | [简体中文](README-CN.md)

The standalone **Linux x86_64 Scala language and offline toolchain plugin** (`id: "scala"`, `version: "1.0.0"`) for **VEdit**, built on **VEdit Plugin Protocol v1** (language-neutral JSON-RPC 2.0 over `stdin`/`stdout`) and **Manifest Schema 2** (`.vepk`).

It ships a C++20 protocol peer (`vedit-scala`), a strict profile descriptor reader (`vedit-scala-profile-config`), pinned offline toolchain recipes (Eclipse Temurin JDK 21, `scala-cli`, `sbt`, Coursier, Metals, Bloop, and prewarmed caches), an extensible `scala.profile` mechanism for downstream HDL/sbt providers (such as SpinalHDL and Chisel), and a fast native self-test suite with zero Docker dependency.

---

## Features & Bundled Offline Toolchain

### What `VEdit-Scala` Provides in VEdit

- **Commands**: Registers **Project → Run Scala Project** (`plugin.scala.run`) and **Project → Stop Scala Run** (`plugin.scala.stop`) during `initialize`. Shortcuts can be bound in **Preferences → Shortcuts**.
- **Automatic Project Detection**:
  - Workspace root contains `build.sbt` → launches bundled offline **`sbt`** (`-Dsbt.offline=true run`).
  - Workspace root contains `project.scala`, `scala-cli.conf`, or `.scala` source files (scanned up to depth 3, skipping hidden entries, `target/`, and `node_modules/`) → launches bundled offline **`scala-cli`** (`run --offline --server=false --jvm system`).
- **Dynamic `sbt` / HDL Profile Extensions**: Discovers active direct dependant plugins declaring `contributions.scala.profile` via `resource.list`, matches root `build.sbt` literals (or explicit `.vedit-scala-profile`), and runs isolated offline profile caches with optional bundled native tools.
- **Process Lifecycle & Cancellation**: Streams output to VEdit's output surface and supports clean cancellation via **Stop Scala Run** at any stage (`Preparing`, `Launching`, or `Running`).
- **Immutable `pluginRoot` & Versioned User Caches**: The installed plugin directory can be completely read-only. Writable per-version caches are seeded atomically under `${XDG_CACHE_HOME:-$HOME/.cache}/vedit/scala/<cache-key>/`.
- **Standalone CLI Launchers**: Provides `bin/java`, `bin/scala-cli`, `bin/sbt`, `bin/metals`, and `bin/scala-example` ready for offline execution (including CentOS 7 / glibc 2.17 hosts via `$VEDIT_PLUGIN_EXEC`).

### Pinned Offline Toolchain (`scripts/versions.env`)

| Component | Pinned Version / Coordinate | Notes |
| --- | --- | --- |
| Eclipse Temurin JDK | `21.0.13_9` (Linux x64) | glibc 2.17+ compatible; `jmods/`, `src.zip`, `man/` stripped; wrapped by `java.sh` |
| `scala-cli` | `1.18.0` (`x86_64-pc-linux-static`) | Static binary; prewarmed for Scala `2.13.18` and Scala 3 default (`3.9.0`) |
| `sbt` | `1.13.1` | 1.x launcher (`sbtn-*` removed for glibc 2.17 compat); boot/ivy/coursier prewarmed for Scala `2.13.18` |
| Coursier `cs` | `2.1.26` (`x86_64-pc-linux-static`) | Static Metals launcher and offline artifact resolver |
| Metals | `org.scalameta:metals_2.13:1.6.9` | Bundled with mtags for `2.13.18` (`1.6.9`) and `2.13.12` (`1.5.1`) |
| Bloop | `ch.epfl.scala:bloop-frontend_2.12:1.5.18` | Plus BSP Bloop `2.1.2`, `semanticdb-javac` `0.12.3`, `semanticdb-scalac` `4.17.4`, and sbt bridges |

### Scope & Known Boundaries

- **Syntax highlighting**: Highlighting for `.scala` and `.sbt` files is built into VEdit core and works even without this plugin.
- **Metals LSP**: `bin/metals` launches Metals offline from the plugin directory; in-editor Metals hover/go-to-definition LSP wiring is not yet integrated into VEdit. Note that Metals' upstream `--version` command checks for newer supported versions online and may print a connection notice offline before reporting its installed version.
- **Extra dependencies**: The base snapshot covers sbt `1.13.1` + Scala `2.13.18`, Scala CLI's Scala 3 default, and pinned Metals/Bloop coordinates. Projects referencing additional Maven coordinates require cached artifacts or a dedicated `scala.profile` extension package.

---

## Repository Layout

```text
VEdit-Scala/
├── CMakeLists.txt                       # CMake 3.25 + C++20 build & CTest definitions
├── src/                                 # C++20 Protocol v1 peer & profile descriptor reader
│   ├── scala_plugin.cpp                 # JSON-RPC 2.0 stdin/stdout loop & run state machine
│   ├── project_run.h / project_run.cpp  # Project detection, sbt/scala-cli planning & profile matching
│   ├── profile.h / profile.cpp          # Strict profile.json parser, sbt string scanner & containment
│   └── profile_config.cpp               # CLI helper (usr/lib/scala/profile-config) for shell launchers
├── third_party/picojson/                # Vendored PicoJSON v1.3.0 (BSD-2-Clause, GCC 15 -Werror safe)
├── plugin/                              # Packaged plugin manifest, assets & runtime wrappers
│   ├── plugin.json                      # Manifest Schema 2 (id: "scala", entrypoint: "bin/vedit-scala")
│   ├── NOTICE.txt                       # Third-party toolchain & legal notice
│   ├── licenses/Apache-2.0.txt          # Apache 2.0 license text for bundled toolchain components
│   ├── example/                         # Offline sbt 1.13.1 / Scala 2.13.18 example project
│   └── scripts/
│       ├── run-tool.sh                  # Unified POSIX sh launcher for bin/{java,scala-cli,sbt,metals,scala-example}
│       ├── java.sh                      # JDK wrapper forwarding via VEDIT_PLUGIN_EXEC when set
│       ├── build-sbt-extension.sh       # Extension seed builder shipped for downstream HDL plugins
│       └── prewarm.sh                   # Shared Maven repository & transient-retry prewarm helpers
├── scripts/
│   ├── versions.env                     # Pinned toolchain URLs, versions, coordinates & SHA-256 checksums
│   ├── build-peer.sh                    # Release CMake build, CTest & x86_64 ELF verification
│   └── build-payload.sh                 # Downloads, SHA-256-verifies & prewarms offline Scala payload
├── protocol/v1.json                     # Canonical upstream VEdit Plugin Protocol v1 catalog
├── docs/                                # Upstream VEdit protocol, development & package references
│   ├── PLUGIN_PROTOCOL.md
│   ├── PLUGIN_DEVELOPMENT.md
│   └── PLUGIN_PACKAGE.md
├── check.py                             # Upstream VEdit protocol conformance checker (catalog/--docs)
├── build.sh                             # Unified CLI: peer / check / stage / pack (and --out compat)
├── test.sh                              # One-command self-project test runner
├── tests/
│   ├── test_catalog_and_manifest.py     # Catalog invariants, docs sync, Schema 2 manifests & version pins
│   ├── test_scala_protocol.py           # Python Protocol v1 wire conformance & edge-case tests
│   ├── protocol.sh                      # Wire protocol E2E test (CLI, sbt, profiles, cancel, shutdown)
│   ├── profile-launcher.sh              # Profile descriptor reader & symlink-escape containment test
│   ├── offline-providers.sh             # Full offline scala-cli, sbt, Metals & HDL profile verification
│   ├── vepk-lifecycle-test.sh           # .vepk pack/validate/install/replace/remove & headless VEdit startup
│   └── fixtures/neutral-hdl/            # Schema 2 scala.profile contribution test fixture
├── .github/workflows/ci.yml             # Native GitHub Actions CI workflow
├── AGENT.md                             # Engineering conventions & AI-agent operating instructions
└── LICENSE                              # Project license
```

### Staged / Installed `.vepk` Package Layout

When staged by `build.sh stage` or `build.sh pack`, the packaged `scala/` directory has the exact layout expected by VEdit and downstream extensions (`spinalhdl`, `chisel`):

```text
scala/
├── plugin.json
├── LICENSE
├── NOTICE.txt
├── licenses/                            # Apache-2.0, PicoJSON BSD-2-Clause, Temurin GPL-2.0 + CE, etc.
├── example/                             # Writable-copied by users or tests
├── bin/
│   ├── vedit-scala                      # Protocol v1 entrypoint (C++20 x86_64 ELF)
│   ├── java                             # Offline JDK launcher (run-tool.sh)
│   ├── scala-cli                        # Offline scala-cli launcher (run-tool.sh)
│   ├── sbt                              # Offline sbt launcher with profile support (run-tool.sh)
│   ├── metals                           # Offline Metals launcher via cs (run-tool.sh)
│   └── scala-example                    # Launches a profile's bundled example project in a writable copy
└── usr/lib/scala/
    ├── profile-config                   # Profile descriptor validator & resolver (C++20 x86_64 ELF)
    ├── build-sbt-extension.sh           # Shared sbt extension packager used by SpinalHDL / Chisel
    ├── prewarm.sh                       # Shared prewarm helpers sourced by build-sbt-extension.sh
    ├── cache-key                        # Versioned cache key (<version>-<sha256-16>)
    ├── maven-repository                 # Seeded Maven repository URL
    ├── metals-coordinate                # Pinned Metals Maven coordinate
    ├── PAYLOAD.env / METALS-PAYLOAD.txt / SOURCES.txt
    └── {jdk, scala-cli, sbt, cs, sbt-home, scala-cli-cache, coursier-cache}/
```

---

## Part 1: Local Build, Protocol Check & Offline Self-Tests

### Prerequisites

- **OS / Arch**: Linux `x86_64` (`target: "linux-x86_64"`, `runtime: "vedit-linux-x86_64-v1"`)
- **Peer build & local tests (offline)**: CMake `>= 3.25`, a C++20 compiler (`g++` or `clang++`), Python `>= 3.10`, Bash, coreutils, and `binutils` (`readelf`)
- **Full offline payload build (first run)**: `curl`, `gzip`, `tar`, and internet access (or a compatible prewarmed `--payload` directory)
- **Packaging & host verification**: A matching VEdit Linux `x86_64` release (`VEdit-<version>-x86_64.AppImage` or an extracted `AppDir` containing `AppRun`)

### 1. Build the C++20 Peer & Run Conformance Checks

```bash
bash build.sh check
```

Compiles `dist/build/vedit-scala` and `dist/build/vedit-scala-profile-config`, verifies x86_64 ELF headers, runs CTest (`tests/protocol.sh` and `tests/profile-launcher.sh`), and runs the Python Protocol v1 wire conformance suite against `protocol/v1.json`.

### 2. Run the Full Local Self-Test Suite (Zero Network, Zero Docker)

```bash
bash test.sh
```

Runs all 4 offline stages (C++20 peer build + syntax checks, catalog/docs/manifest/pins validation, CTest native suite, and Protocol v1 conformance & edge-case tests) in a few seconds.

### 3. Direct CMake & CTest Workflow

To build and test only the C++20 protocol entrypoint and profile reader without `build.sh`:

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel
ctest --test-dir build --output-on-failure
```

---

## Part 2: Building & Packaging the Full Offline `.vepk`

The full `scala.vepk` bundles the C++20 peer together with the prewarmed offline Scala toolchain (~1.1 GB staged, ~677 MB compressed `.vepk`).

### Option A: Template Workflow (`build.sh pack`)

`build.sh pack` accepts either an executable `VEdit.AppImage` or an extracted `AppDir` (with `AppRun`):

```bash
editor=/absolute/path/to/VEdit-<version>-x86_64.AppImage
chmod +x "$editor"   # if using an AppImage

# First build (downloads & prewarms toolchain into dist/downloads, then packs & validates):
bash build.sh pack "$editor"

# Optional: use a custom Maven mirror during prewarm:
VEDIT_MAVEN_REPOSITORY=https://maven.aliyun.com/repository/public \
  bash build.sh pack "$editor"

# Offline rebuild reusing an existing compatible payload seed created by scripts/build-payload.sh:
bash build.sh pack "$editor" --payload /absolute/path/to/scala-payload

# Pack an already-staged scala/ directory directly:
bash build.sh pack "$editor" --staged /absolute/path/to/stage/scala
```

The validated package is written to `dist/packages/scala.vepk` (override with `--out <dir>`). You can also pass the payload path via `VEDIT_SCALA_PAYLOAD=/path/to/scala-payload`.

### Option B: Upstream Release Workflow (`build.sh stage` / `--out`)

`build.sh` remains 100% compatible with upstream `plugins/scala/build.sh` flags for staging an unpacked `scala/` directory (needed when building downstream extensions such as SpinalHDL or Chisel):

```bash
# Online stage + pack with a native vedit-vepk binary or wrapper:
bash build.sh --cache /path/to/downloads --out /path/to/stage --vepk /path/to/vedit-vepk

# Offline stage from a verified payload seed (omit --vepk to pack via AppRun):
bash build.sh stage --payload /path/to/scala-payload --out /path/to/stage
/path/to/AppDir/AppRun --vepk pack /path/to/stage/scala /path/to/scala.vepk
/path/to/AppDir/AppRun --vepk validate /path/to/scala.vepk
```

`build.sh stage` verifies all 8 pins in `PAYLOAD.env`, rejects any HDL artifact contamination (`*spinalhdl*`, `chisel*.jar`, `*firtool*`), wraps `jdk/bin/java` with `java.sh`, generates the versioned `usr/lib/scala/cache-key`, and outputs `STAGED id=scala root=<dir>/scala bytes=<size>`.

### Full `.vepk` Lifecycle & Headless VEdit Verification

```bash
# Stage 5 with lightweight peer .vepk + neutral-hdl dependency + headless offscreen VEdit startup:
bash test.sh --editor /absolute/path/to/VEdit-<version>-x86_64.AppImage

# Full offline verification including real offline scala-cli, sbt & Metals runs:
bash test.sh --editor /absolute/path/to/VEdit-<version>-x86_64.AppImage \
  --payload /absolute/path/to/scala-payload
```

All `.vepk` install/replace/remove checks run in a temporary isolated `--root` directory and never touch your `~/.local/share/vedit/plugins`.

---

## Part 3: Installing & Using in VEdit

### 1. Install, Replace, or Remove `.vepk`

Always close running VEdit windows before modifying installed plugins:

```bash
editor=/absolute/path/to/VEdit-<version>-x86_64.AppImage

# Inspect manifest & validate archive:
"$editor" --appimage-extract-and-run --vepk inspect dist/packages/scala.vepk
"$editor" --appimage-extract-and-run --vepk validate dist/packages/scala.vepk

# Install into default user root (~/.local/share/vedit/plugins):
"$editor" --appimage-extract-and-run --vepk install dist/packages/scala.vepk

# Upgrade / replace an installed version atomically:
"$editor" --appimage-extract-and-run --vepk replace dist/packages/scala.vepk

# Uninstall (remove dependent extensions like spinalhdl/chisel first):
"$editor" --appimage-extract-and-run --vepk remove scala
```

If using an extracted `AppDir` (or `.tar.gz` / `.run` install), replace `"$editor" --appimage-extract-and-run` with `/absolute/path/to/AppDir/AppRun`.

### 2. Fast Development Loop Without Packing (`VEDIT_PLUGIN_PATH`)

VEdit discovers unpacked plugins whose directory name matches `plugin.json`'s `"id"`:

```bash
bash build.sh stage --payload /path/to/scala-payload --out "$PWD/dist/dev"
VEDIT_PLUGIN_PATH="$PWD/dist/dev" /absolute/path/to/AppDir/AppRun
```

### 3. Running Scala Projects Inside VEdit

1. Restart VEdit after installing the plugin.
2. Open a folder containing either `build.sbt` (e.g., a writable copy of `plugin/example/`) or `project.scala` / `.scala` files.
3. Choose **Project → Run Scala Project** (command ID `plugin.scala.run`).
4. Watch compilation and program output in VEdit's output panel.
5. Choose **Project → Stop Scala Run** (command ID `plugin.scala.stop`) to cancel an active run and terminate its process tree.

### 4. Using Bundled CLI Launchers Directly

Given an installed plugin root (default `~/.local/share/vedit/plugins/scala`):

```bash
scala_root="${XDG_DATA_HOME:-$HOME/.local/share}/vedit/plugins/scala"

"$scala_root/bin/java" -version
"$scala_root/bin/scala-cli" run --offline --server=false --jvm system /path/to/scala-project
(cd /path/to/sbt-project && "$scala_root/bin/sbt" run)
"$scala_root/bin/metals" --version
```

Each invocation seeds immutable package files into writable per-version caches under `${XDG_CACHE_HOME:-$HOME/.cache}/vedit/scala/<cache-key>/` using atomic sibling staging so concurrent runs cannot observe partial caches.

---

## Part 4: Extending Scala with Additional `sbt` / HDL Profiles (`scala.profile`)

Downstream language/HDL providers (such as **SpinalHDL** and **Chisel**) plug into `VEdit-Scala` as independent **contribution-only `.vepk` packages** without rebuilding Scala.

### 1. Extension Manifest (`plugin.json`)

Declare an exact dependency on `scala` and contribute `scala.profile`:

```json
{
  "schema": 2,
  "id": "my-hdl",
  "name": "My HDL",
  "version": "1.0.0",
  "target": "linux-x86_64",
  "runtime": "vedit-linux-x86_64-v1",
  "dependencies": [
    { "id": "scala", "version": "1.0.0" }
  ],
  "contributions": {
    "scala": {
      "profile": "profile.json"
    }
  }
}
```

### 2. Profile Descriptor (`profile.json`)

```json
{
  "schema": 1,
  "id": "my-hdl",
  "detect": ["org.example", "my-hdl-core"],
  "seed": "seed",
  "cacheKey": "cache-key",
  "commonFiles": "common-files.sha256",
  "example": "example",
  "tool": {
    "path": "tools/my-tool",
    "environment": "MY_HDL_TOOL_PATH",
    "value": "directory"
  }
}
```

| Field | Required | Rules |
| --- | --- | --- |
| `schema` | Yes | Must be `1` |
| `id` | Yes | Must match the owning plugin's manifest `id` |
| `detect` | Yes | Array (`<= 32`) of required quoted string literals in root `build.sbt` (empty array `[]` disables auto-detect and allows manual `.vedit-scala-profile` selection) |
| `seed` | Yes | Package-relative directory holding the extension's offline sbt seed delta |
| `cacheKey` | Yes | Package-relative file containing one lowercase cache key (`[a-z0-9][a-z0-9.-]*`, `<= 128` bytes) |
| `commonFiles` | Optional | Package-relative SHA-256 manifest of shared files copied from Scala's `usr/lib/scala/sbt-home` (each path is verified by SHA-256 before copying) |
| `example` | Optional | Package-relative directory copied to a writable working directory by `bin/scala-example <id>` |
| `tool` | Optional | Object with executable `path` inside package, `environment` (`[A-Z][A-Z0-9_]*_PATH`, `<= 64` chars, not `LD_*`/`VEDIT_*`/`JAVA_*`), and `value` (`"file"` or `"directory"`, never resolving to `pluginRoot`) |

Every path in `profile.json` is canonicalized and verified by `vedit-scala-profile-config` (`src/profile.cpp`) to stay strictly inside the contributing plugin's root (symlink escapes are rejected).

### 3. Runtime Selection & `.vedit-scala-profile`

When running an `sbt` project, `vedit-scala` queries VEdit with `resource.list({"key": "scala.profile"})`:

1. **Auto-detection**: Scans root `build.sbt` quoted string literals (ignoring `//` line comments, nested `/* ... */` block comments, and `"""..."""` multiline strings). If **exactly one** active profile's `detect` markers all appear, Scala selects that profile automatically.
2. **Explicit override (`.vedit-scala-profile`)**: Place a single provider ID (e.g., `spinalhdl` or `chisel`) in `<project-root>/.vedit-scala-profile` to pin a profile explicitly—required for multi-file sbt builds or when multiple profiles match.
3. **Plain sbt fallback**: With no `.vedit-scala-profile` and no matching extension profile, Scala runs plain offline `sbt` using its base cache.

### 4. Building an Extension Using `usr/lib/scala/build-sbt-extension.sh`

Installed/staged Scala packages ship `usr/lib/scala/build-sbt-extension.sh` and `usr/lib/scala/prewarm.sh`. Extension builds deduplicate files identical to Scala's base `sbt-home` into `common-files.sha256`, carry only their own dependency delta in `seed/`, and run offline examples via:

```bash
VEDIT_SCALA_SBT_PROFILE=<profile-id> \
VEDIT_SCALA_PROFILE_ROOT=/absolute/plugin/root/<profile-id> \
  /absolute/plugin/root/scala/bin/scala-example <profile-id>
```

---

## Part 5: Self-Project Test Suite

`test.sh` runs 4 offline stages by default and adds Stage 5 when `--editor` is supplied:

| Stage | What It Verifies | Files |
| --- | --- | --- |
| 1. Peer Build & Syntax | Release CMake build of `vedit-scala` & `vedit-scala-profile-config`, Linux x86_64 ELF verification, Python `py_compile`, and `bash -n`/`sh -n` syntax checks | `build.sh`, `CMakeLists.txt`, `test.sh` |
| 2. Catalog, Docs, Manifest & Pins | Verifies `protocol/v1.json` invariants, `docs/PLUGIN_PROTOCOL.md` operation sync, Schema 2 rules for `plugin/plugin.json` & `neutral-hdl` fixture, required assets, and `scripts/versions.env` SHA-256 pins | `tests/test_catalog_and_manifest.py` |
| 3. CTest Native Suite | End-to-end wire protocol (initialize, scala-cli, sbt, profile auto-detect/escape-reject/override, cancel-during-launch, shutdown) and profile launcher containment (read-only root & symlink escape rejection) | `tests/protocol.sh`, `tests/profile-launcher.sh` |
| 4. Protocol v1 Conformance & Edge Cases | Validates every outgoing RPC request against `protocol/v1.json` (phase/sender/ID); tests fragmented UTF-8 `init-😀`, coalesced notifications, CRLF/version/duplicate-init rejection, registration error propagation, oversized frames, EOF, unknown project, missing payload diagnostics, cancel-during-preparing, and multi-profile ambiguity | `tests/test_scala_protocol.py` |
| 5. `.vepk` Lifecycle & Headless VEdit *(optional `--editor`)* | Deterministic reproducible `.vepk` packing, `validate`/`inspect`, rejection of retired `library`/`abi` and empty manifests, isolated `--root` install/duplicate-reject/atomic-replace, `neutral-hdl` dependency graph, read-only `pluginRoot` headless `QT_QPA_PLATFORM=offscreen` VEdit startup (`PLUGIN loaded id=scala kind=protocol` & `id=neutral-hdl kind=resources`), dependency-ordered removal, plus real offline `scala-cli`/`sbt`/`metals` execution when `--payload` is provided | `tests/vepk-lifecycle-test.sh`, `tests/offline-providers.sh` |

---

## Part 6: Protocol Flow, Syncing Upstream Contracts & Troubleshooting

### Protocol v1 Session Flow

```text
VEdit starts bin/vedit-scala in pluginRoot
  ──▶ initialize {protocolVersion:1, pluginId:"scala", pluginRoot}   [phase: starting]
  ◀── command.register {id:"run",  title:"&Run Scala Project"}
  ◀── command.register {id:"stop", title:"&Stop Scala Run"}
  ◀── result {protocolVersion:1}                                     [phase -> active]
  ──▶ command.invoked {id:"run"}
  ◀── editor.context {}                      ──▶ {projectRoot, activePath}
  ◀── resource.list {key:"scala.profile"}    ──▶ {resources:[...]}   (for build.sbt projects)
  ◀── output.append {text:"..."}
  ◀── tool.run {program, cwd, args, env}     ──▶ {id}
  ──▶ command.invoked {id:"stop"}            (optional)
  ◀── tool.stop {id}
  ──▶ tool.exited {id, status, exitCode}
  ──▶ shutdown {}                                                    [phase: stopping]
  ◀── result null  ──▶ process exits 0
```

### Syncing Upstream Protocol & Reference Files

When upgrading to a newer VEdit SDK release, verify `SHA256SUMS` and copy the updated upstream contracts verbatim:

```bash
sha256sum --check --ignore-missing SHA256SUMS
tmp=$(mktemp -d)
tar -xzf "/path/to/vedit-plugin-sdk-<version>-linux-x86_64.tar.gz" -C "$tmp"
cp "$tmp/vedit-plugin-sdk/protocol/v1.json" protocol/v1.json
cp "$tmp/vedit-plugin-sdk/check.py" check.py
cp "$tmp/vedit-plugin-sdk/docs/"*.md docs/
rm -rf "$tmp"
bash test.sh
```

### Troubleshooting

- **Commands missing or plugin not loaded**: Run VEdit from a terminal with `VEDIT_STARTUP_TRACE=1` and check for `PLUGIN loaded id=scala kind=protocol` or `PLUGIN rejected` / `PLUGIN stopped`.
- **`Cannot run: missing executable .../bin/sbt`**: Only the C++20 peer was installed without the offline payload. Build with `bash build.sh pack "$editor"` (or `--payload <seed>`) and install the full `.vepk`.
- **Offline run reports a missing Maven coordinate**: The project declares a dependency not present in the base seed. Either install the matching `scala.profile` extension (e.g., `spinalhdl` / `chisel`) or prewarm a custom profile extension.
- **Slow downloads during payload build**: Set `VEDIT_MAVEN_REPOSITORY=<mirror-url>` when running `scripts/build-payload.sh` or `build.sh pack`. The selected repository URL is recorded in `usr/lib/scala/maven-repository` so offline caches match the seeded URL layout.

---

## Reference Documentation & Licenses

- [protocol/v1.json](protocol/v1.json) — Machine-readable VEdit Plugin Protocol v1 catalog & JSON Schema
- [docs/PLUGIN_PROTOCOL.md](docs/PLUGIN_PROTOCOL.md) — Complete VEdit Plugin Protocol v1 specification
- [docs/PLUGIN_PACKAGE.md](docs/PLUGIN_PACKAGE.md) — `.vepk` archive format, Manifest Schema 2 & package manager rules
- [docs/PLUGIN_DEVELOPMENT.md](docs/PLUGIN_DEVELOPMENT.md) — Multi-language development & provider extraction guide
- [AGENT.md](AGENT.md) — Engineering discipline & AI-agent operating instructions
- [LICENSE](LICENSE) — Repository license
- [plugin/NOTICE.txt](plugin/NOTICE.txt) & [third_party/picojson/LICENSE](third_party/picojson/LICENSE) — Bundled toolchain notices, Apache 2.0, PicoJSON BSD-2-Clause, and Temurin OpenJDK GPLv2+CE source offer (`usr/lib/scala/SOURCES.txt` generated during payload build)
