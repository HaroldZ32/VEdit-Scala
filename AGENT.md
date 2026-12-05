# AGENT.md

Operating instructions for any AI agent working in this repository (`VEdit-Scala`).
Adapted from `VEdit` and `VEdit-Plugin-Template` engineering discipline and the **Plugin Protocol v1** contract.

## 1. Read first

- At the start of every session, read this file, then the paths relevant to your task:
  - [README.md](README.md) / [README-CN.md](README-CN.md)
  - [protocol/v1.json](protocol/v1.json) (canonical machine-readable method catalog, limits, errors, manifest schema)
  - [docs/PLUGIN_PROTOCOL.md](docs/PLUGIN_PROTOCOL.md)
  - [docs/PLUGIN_PACKAGE.md](docs/PLUGIN_PACKAGE.md)
  - [docs/PLUGIN_DEVELOPMENT.md](docs/PLUGIN_DEVELOPMENT.md)
  - [CMakeLists.txt](CMakeLists.txt), [build.sh](build.sh), [test.sh](test.sh), [plugin/plugin.json](plugin/plugin.json), [scripts/versions.env](scripts/versions.env)
- Prefer this repository's own protocol catalog, docs, tests, and scripts over assumptions. When a
  document and the code disagree, report the conflict instead of silently picking one.

## 2. Plan before acting

- State the goal in one sentence, then list the steps you will take.
- Keep a todo list for any task with two or more steps, and update it as steps finish.
- Surface open questions and assumptions before making a large change.

## 3. Small diffs

- Make the smallest change that satisfies the request; no drive-by refactors and no
  reformatting of code you did not need to touch.
- Match the style, naming, and structure already in the tree.

## 4. Commands

This repository is the standalone Linux x86_64 **Scala** plugin (`id: "scala"`) targeting VEdit
**Plugin Protocol v1** (JSON-RPC 2.0 over `stdin`/`stdout`), **Manifest Schema 2**, and runtime
**`vedit-linux-x86_64-v1`**. Default peer builds and tests run natively and offline with CMake 3.25+,
a C++20 compiler, and Python 3.10+ (zero Docker dependency).

- **Build C++20 peer & profile reader**: `bash build.sh peer`
  - Builds `dist/build/vedit-scala` and `dist/build/vedit-scala-profile-config` (Release, `-Wall -Wextra -Wpedantic -Werror`) and checks Linux x86_64 ELF machine headers.
- **Quick conformance & profile check**: `bash build.sh check`
  - Builds the peer, runs CTest (`tests/protocol.sh`, `tests/profile-launcher.sh`), and runs `tests/test_scala_protocol.py` against `protocol/v1.json`.
- **Full local offline self-test suite**: `bash test.sh`
  - Runs 4 lightweight offline stages:
    1. C++20 peer build, x86_64 ELF check, Python `py_compile`, and `bash -n`/`sh -n` syntax checks.
    2. Protocol catalog invariants, `docs/PLUGIN_PROTOCOL.md` sync, Schema 2 manifest validation, and `scripts/versions.env` pin verification (`tests/test_catalog_and_manifest.py`).
    3. CTest native suite (`tests/protocol.sh` + `tests/profile-launcher.sh`).
    4. Python Protocol v1 conformance & edge-case suite (`tests/test_scala_protocol.py`).
- **Stage complete offline `scala/` directory**:
  `bash build.sh stage --out /abs/path/to/stage [--payload /abs/path/to/scala-payload] [--cache /abs/path/to/downloads] [--vepk /abs/path/to/vedit-vepk]`
  - Also accepts upstream-compatible direct flags (`bash build.sh --out ...`).
- **Pack & validate `.vepk` with a VEdit release**:
  `bash build.sh pack /abs/path/to/VEdit-or-AppDir [--payload /abs/path/to/scala-payload] [--staged /abs/path/to/stage/scala]`
  - Writes and validates `dist/packages/scala.vepk`.
- **Full self-test including `.vepk` lifecycle & headless VEdit host startup**:
  `bash test.sh --editor /abs/path/to/VEdit-or-AppDir [--payload /abs/path/to/scala-payload]`
  - Adds Stage 5 (`tests/vepk-lifecycle-test.sh`): deterministic reproducible packing, `validate`/`inspect`, rejection of retired `library`/`abi` and empty manifests, isolated `--root` install/duplicate-reject/atomic-replace, `neutral-hdl` `scala.profile` contribution dependency graph, read-only `pluginRoot` headless `QT_QPA_PLATFORM=offscreen` VEdit startup asserting `PLUGIN loaded id=scala kind=protocol` and `id=neutral-hdl kind=resources` with zero `PLUGIN rejected/stopped`, dependency-ordered removal, and (when `--payload` is supplied) real offline `scala-cli`/`sbt`/`metals` runs via `tests/offline-providers.sh`.

### Upstream contract files (`protocol/`, `check.py`, `docs/`)

- `protocol/v1.json`, `check.py`, and `docs/PLUGIN_*.md` come verbatim from upstream VEdit
  (`scripts/package-plugin-sdk.sh`).
- **Do not modify `protocol/v1.json` or `check.py` to work around a plugin defect.** Treat them as
  upstream contracts; sync them only from a SHA-256-verified `vedit-plugin-sdk-<version>-linux-x86_64.tar.gz`
  matching the target VEdit release.

### Scala Plugin & Protocol v1 invariants

- **Framing & stdio separation**:
  - Exchange one UTF-8 JSON-RPC 2.0 object followed by LF (`\n`) per frame (accept optional CR before LF). Flush after every frame.
  - **`stdout` is exclusively for JSON-RPC frames.** Diagnostics go to `stderr` or VEdit's `output.append`.
  - Respect transport limits from `protocol/v1.json` (`frameBytes`: `1,048,576`, `outgoingBytes`: `2,097,152`, `pendingRequests`: `256`).
- **Lifecycle**:
  - `starting`: register commands `run` (`&Run Scala Project`) and `stop` (`&Stop Scala Run`) before replying `{"protocolVersion":1}` within 5 seconds.
  - `active`: handle `command.invoked` (`run`, `stop`) and `tool.exited`, query `editor.context` and `resource.list({"key":"scala.profile"})`, launch `bin/sbt` or `bin/scala-cli` via `tool.run`, cancel cleanly via `tool.stop`.
  - `stopping`: reply `null` to `shutdown` and exit `0` within 250 ms.
- **Immutable `pluginRoot` & profile security containment**:
  - Treat `pluginRoot` and every contributing extension root as strictly read-only. Store writable caches under `${XDG_CACHE_HOME:-$HOME/.cache}/vedit/scala/<cache-key>`.
  - Every path declared in a `scala.profile` descriptor (`seed`, `cacheKey`, `commonFiles`, `example`, `tool.path`) MUST canonicalize strictly inside the owning plugin root; reject symlink escapes, traversal, and disallowed tool environment variable prefixes (`LD_*`, `VEDIT_*`, `JAVA_*`).
- **Staged package contract for downstream extensions**:
  - Preserve the staged layout expected by `spinalhdl` and `chisel` (`usr/lib/scala/build-sbt-extension.sh`, `usr/lib/scala/prewarm.sh`, `usr/lib/scala/profile-config`, `usr/lib/scala/sbt-home`, `usr/lib/scala/maven-repository`, `bin/{vedit-scala,java,scala-cli,sbt,metals,scala-example}`).
  - Keep the base Scala seed free of HDL artifacts (`*spinalhdl*`, `chisel*.jar`, `*firtool*`).
- **Native ABI v1 is retired**:
  - Never reintroduce `library` / `abi` manifest fields or `.so` loading.

## 5. Verification

- Re-run `bash test.sh` (and `bash test.sh --editor <VEdit-or-AppDir>` when manifests, packaging,
  launchers, or host-facing interactions change) and quote observed output.
- Never weaken or edit a test or gate to make a broken change pass; fix the cause or report the defect.

## 6. Git discipline

- Work lands through pull requests on feature/fix/chore/docs branches rather than rewriting
  published history (no amend/rebase/force-push on shared branches).
- Stage only your task's explicit paths; never `git add -A` and never `git commit -a`.
  If `index.lock` contends, retry instead of deleting the lock.
- Use conventional commit messages such as `<type>(<scope>): <summary>`.
- Keep generated `build/`, `dist/`, and `__pycache__/` artifacts untracked.

## 7. Delegation and evidence

- Split large tasks into bounded steps with separate implementation and verification.
- Record concrete commands and observed output when reporting completion; a claim without
  observed verification is incomplete.

## 8. Security

- Never commit or echo secrets, tokens, or credentials. Keep test logs secret-free.
- Verify all upstream toolchain downloads against SHA-256 pins in `scripts/versions.env`, validate
  profile paths relative to owning plugin roots, and distribute `.vepk` packages with `SHA256SUMS`.
