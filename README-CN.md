# VEdit Scala 插件（VEdit-Scala）

[English](README.md) | 简体中文

**VEdit 的独立 Linux x86_64 Scala 语言与离线工具链插件**（`id: "scala"`，`version: "1.0.0"`），基于 **VEdit Plugin Protocol v1**（语言无关的 `stdin`/`stdout` JSON-RPC 2.0 协议）与 **Manifest Schema 2**（`.vepk` 包格式）。

本仓库包含 C++20 协议入口程序（`vedit-scala`）、严格 Profile 描述符校验读取器（`vedit-scala-profile-config`）、固定版本与校验和的离线工具链构建配方（Eclipse Temurin JDK 21、`scala-cli`、`sbt`、Coursier、Metals、Bloop 与预热缓存）、面向下游 HDL/sbt 扩展插件（如 SpinalHDL 与 Chisel）的 `scala.profile` 发现机制，以及无需 Docker 的本地自测套件。

---

## 核心功能与内置离线工具链

### 在 VEdit 中提供的能力

- **菜单命令**：在 `initialize` 阶段注册 **Project → Run Scala Project**（命令 ID：`plugin.scala.run`）与 **Project → Stop Scala Run**（命令 ID：`plugin.scala.stop`），可在 **Preferences → Shortcuts** 中绑定快捷键。
- **工程形态自动识别**：
  - 工程根目录存在 `build.sbt` → 调用随包离线 **`sbt`**（`-Dsbt.offline=true run`）。
  - 工程根目录存在 `project.scala`、`scala-cli.conf` 或 `.scala` 源文件（向下最多扫描 3 层，自动跳过隐藏目录/文件、`target/` 与 `node_modules/`）→ 调用随包离线 **`scala-cli`**（`run --offline --server=false --jvm system`）。
- **可扩展的 `sbt` / HDL Profile 机制**：运行时通过 `resource.list` 发现已激活直接依赖插件声明的 `contributions.scala.profile`，根据根目录 `build.sbt` 字面量（或显式 `.vedit-scala-profile` 文件）自动切换到对应的隔离离线缓存及随包原生工具。
- **可控的进程生命周期**：输出实时流式写入 VEdit 输出面板，并支持在 `Preparing`、`Launching`、`Running` 任意阶段通过 **Stop Scala Run** 安全取消并清理子进程树。
- **只读 `pluginRoot` 与版本化用户缓存**：已安装的插件目录完全只读；可写缓存按插件版本原子初始化到 `${XDG_CACHE_HOME:-$HOME/.cache}/vedit/scala/<cache-key>/`，并发启动不互相破坏。
- **独立命令行启动器**：随包提供 `bin/java`、`bin/scala-cli`、`bin/sbt`、`bin/metals` 与 `bin/scala-example`，可直接离线运行（在打包版 VEdit 中自动通过 `$VEDIT_PLUGIN_EXEC` 兼容 CentOS 7 / glibc 2.17）。

### 固定版本离线工具链（`scripts/versions.env`）

| 组件 | 固定版本 / Maven 坐标 | 说明 |
| --- | --- | --- |
| Eclipse Temurin JDK | `21.0.13_9`（Linux x64） | 兼容 glibc 2.17+；裁剪 `jmods/`、`src.zip`、`man/`；由 `java.sh` 封装 |
| `scala-cli` | `1.18.0`（`x86_64-pc-linux-static`） | 静态二进制；预热 Scala `2.13.18` 与 Scala 3 默认版本（`3.9.0`） |
| `sbt` | `1.13.1` | 1.x 启动器（移除依赖 glibc 2.34 的 `sbtn-*`）；预热 Scala `2.13.18` 的 boot/ivy/coursier 缓存 |
| Coursier `cs` | `2.1.26`（`x86_64-pc-linux-static`） | 静态二进制，用于离线启动 Metals 与解析缓存 |
| Metals | `org.scalameta:metals_2.13:1.6.9` | 随包预热 `2.13.18`（`1.6.9`）与 `2.13.12`（`1.5.1`）的 mtags |
| Bloop | `ch.epfl.scala:bloop-frontend_2.12:1.5.18` | 同时预热 BSP Bloop `2.1.2`、`semanticdb-javac` `0.12.3`、`semanticdb-scalac` `4.17.4` 与 sbt bridge |

### 能力范围与已知边界

- **语法高亮**：`.scala` 与 `.sbt` 的语法高亮内置于 VEdit 主程序，未安装本插件也可使用。
- **Metals LSP**：可通过插件目录内的 `bin/metals` 离线启动 Metals；编辑器内的 Metals 悬停、定义跳转等 LSP 交互尚未接入 VEdit。另外，上游 Metals 执行 `--version` 时会尝试联网检查支持版本，离线状态下可能会先输出一条连接错误再正常打印已安装版本号。
- **额外依赖坐标**：基础快照覆盖 `sbt 1.13.1` + `Scala 2.13.18`、`scala-cli` 默认 Scala 3 以及固定版本的 Metals/Bloop。若工程声明了额外 Maven 依赖，需要准备对应离线缓存或安装对应的 `scala.profile` 扩展插件。

---

## 目录结构

```text
VEdit-Scala/
├── CMakeLists.txt                       # CMake 3.25 + C++20 构建与 CTest 配置
├── src/                                 # C++20 Protocol v1 入口程序与 Profile 读取器
│   ├── scala_plugin.cpp                 # JSON-RPC 2.0 stdin/stdout 主循环与运行状态机
│   ├── project_run.h / project_run.cpp  # 工程形态检测、sbt/scala-cli 运行规划与 Profile 匹配
│   ├── profile.h / profile.cpp          # 严格 profile.json 解析、sbt 字面量扫描与路径防逃逸校验
│   └── profile_config.cpp               # 供 shell 启动器调用的 CLI 辅助程序（usr/lib/scala/profile-config）
├── third_party/picojson/                # 内置 PicoJSON v1.3.0（BSD-2-Clause，适配 GCC 15 -Werror）
├── plugin/                              # 插件清单、静态资源与运行时包装脚本
│   ├── plugin.json                      # Schema 2 清单（id: "scala"，entrypoint: "bin/vedit-scala"）
│   ├── NOTICE.txt                       # 第三方工具链与合规声明
│   ├── licenses/Apache-2.0.txt          # 随包工具链 Apache 2.0 许可文本
│   ├── example/                         # 随包离线 sbt 1.13.1 / Scala 2.13.18 示例工程
│   └── scripts/
│       ├── run-tool.sh                  # bin/{java,scala-cli,sbt,metals,scala-example} 统一 POSIX sh 启动器
│       ├── java.sh                      # JDK 启动包装（按需经 VEDIT_PLUGIN_EXEC 拉起）
│       ├── build-sbt-extension.sh       # 供下游 HDL/sbt 扩展插件复用的增量种子构建脚本
│       └── prewarm.sh                   # Maven 仓库配置与瞬时网络重试预热辅助函数
├── scripts/
│   ├── versions.env                     # 固定工具链下载链接、版本、坐标与 SHA-256 校验和
│   ├── build-peer.sh                    # Release 编译、CTest 与 Linux x86_64 ELF 校验脚本
│   └── build-payload.sh                 # 离线 Scala 工具链下载、SHA-256 校验与缓存预热脚本
├── protocol/v1.json                     # 上游 VEdit Plugin Protocol v1 官方机器可读协议目录
├── docs/                                # 上游 VEdit 协议、开发与打包规范文档
│   ├── PLUGIN_PROTOCOL.md
│   ├── PLUGIN_DEVELOPMENT.md
│   └── PLUGIN_PACKAGE.md
├── check.py                             # 上游 VEdit 官方一致性校验器（用于 catalog/--docs）
├── build.sh                             # 统一构建脚本：peer / check / stage / pack（兼容 --out）
├── test.sh                              # 一键运行全套自工程测试的统一入口
├── tests/
│   ├── test_catalog_and_manifest.py     # 协议目录不变量、文档同步、Schema 2 清单与版本校验和检查
│   ├── test_scala_protocol.py           # 基于 protocol/v1.json 的 Python 线协议一致性与边界测试
│   ├── protocol.sh                      # 线协议 E2E 测试（CLI、sbt、Profile、取消、关停）
│   ├── profile-launcher.sh              # Profile 描述符读取与符号链接防逃逸测试
│   ├── offline-providers.sh             # 完整离线 scala-cli / sbt / Metals / HDL Profile 实测脚本
│   ├── vepk-lifecycle-test.sh           # .vepk 打包/校验/安装/替换/卸载与无头 VEdit 启动加载验证
│   └── fixtures/neutral-hdl/            # Schema 2 scala.profile 资源贡献测试夹具
├── .github/workflows/ci.yml             # 原生 GitHub Actions CI 工作流
├── AGENT.md                             # 工程规范与 AI Agent 操作说明
└── LICENSE                              # 仓库许可证
```

### 打包 / 安装后的 `.vepk` 内部布局

通过 `build.sh stage` 或 `build.sh pack` 生成的 `scala/` 目录结构与上游 VEdit 及下游扩展（`spinalhdl`、`chisel`）的契约完全一致：

```text
scala/
├── plugin.json
├── LICENSE
├── NOTICE.txt
├── licenses/                            # Apache-2.0、PicoJSON BSD-2-Clause、Temurin GPL-2.0 + CE 等
├── example/                             # 示例工程（复制到可写目录运行）
├── bin/
│   ├── vedit-scala                      # Protocol v1 入口可执行文件（C++20 x86_64 ELF）
│   ├── java                             # 离线 JDK 启动器（run-tool.sh）
│   ├── scala-cli                        # 离线 scala-cli 启动器（run-tool.sh）
│   ├── sbt                              # 支持 Profile 的离线 sbt 启动器（run-tool.sh）
│   ├── metals                           # 通过 cs 离线启动 Metals（run-tool.sh）
│   └── scala-example                    # 复制并运行扩展 Profile 自带的示例工程
└── usr/lib/scala/
    ├── profile-config                   # Profile 描述符校验解析器（C++20 x86_64 ELF）
    ├── build-sbt-extension.sh           # 供 SpinalHDL / Chisel 使用的增量扩展打包器
    ├── prewarm.sh                       # 供 build-sbt-extension.sh 引用的预热公共函数
    ├── cache-key                        # 版本化缓存键（<version>-<sha256-16>）
    ├── maven-repository                 # 预热时使用的 Maven 仓库地址
    ├── metals-coordinate                # 固定 Metals Maven 坐标
    ├── PAYLOAD.env / METALS-PAYLOAD.txt / SOURCES.txt
    └── {jdk, scala-cli, sbt, cs, sbt-home, scala-cli-cache, coursier-cache}/
```

---

## 第一部分：本地构建、协议校验与离线自测

### 环境要求

- **平台架构**：Linux `x86_64`（`target: "linux-x86_64"`，`runtime: "vedit-linux-x86_64-v1"`）
- **本地编译与离线自测**：CMake `>= 3.25`、C++20 编译器（`g++` 或 `clang++`）、Python `>= 3.10`、Bash、coreutils、`binutils`（`readelf`）
- **首次从零构建完整离线工具链**：`curl`、`gzip`、`tar` 与网络连接（若已有兼容的预热 `--payload` 目录则全程离线）
- **`.vepk` 打包与 VEdit 无头加载验证**：对应版本的 VEdit Linux `x86_64` 发布包（可执行 `VEdit-<version>-x86_64.AppImage` 或包含 `AppRun` 的解压 `AppDir`）

### 1. 编译 C++20 入口程序并执行协议一致性检查

```bash
bash build.sh check
```

编译 `dist/build/vedit-scala` 与 `dist/build/vedit-scala-profile-config`，检查 x86_64 ELF 目标架构，运行 CTest（`tests/protocol.sh`、`tests/profile-launcher.sh`），并按 `protocol/v1.json` 运行完整的 Python 线协议一致性测试。

### 2. 一键运行本地全套离线自测（零网络、零 Docker）

```bash
bash test.sh
```

数秒内完成 4 个离线阶段校验（C++20 构建与语法检查、协议目录/文档同步/Schema 2 清单/版本校验和校验、CTest 原生测试、Protocol v1 一致性与边界测试）。

### 3. 直接使用 CMake 与 CTest

如仅需开发调试 C++20 入口与 Profile 读取器，也可直接调用 CMake：

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel
ctest --test-dir build --output-on-failure
```

---

## 第二部分：构建与打包完整离线 `.vepk` 插件

完整版 `scala.vepk` 同时打包 C++20 入口程序与预热后的离线 Scala 工具链（展开约 1.1 GB，`.vepk` 压缩包约 677 MB）。

### 方式 A：模板标准打包方式（`build.sh pack`）

`build.sh pack` 同时支持可执行 `VEdit.AppImage` 和解压后的 `AppDir`：

```bash
editor=/absolute/path/to/VEdit-<version>-x86_64.AppImage
chmod +x "$editor"   # 若使用 AppImage，确保有执行权限

# 首次在线构建（下载并预热工具链到 dist/downloads，随后打包并校验）：
bash build.sh pack "$editor"

# 可选：构建预热阶段指定自定义 Maven 镜像：
VEDIT_MAVEN_REPOSITORY=https://maven.aliyun.com/repository/public \
  bash build.sh pack "$editor"

# 复用已通过 scripts/build-payload.sh 生成的兼容 payload 离线快速重打：
bash build.sh pack "$editor" --payload /absolute/path/to/scala-payload

# 直接打包已经 stage 好的 scala/ 目录：
bash build.sh pack "$editor" --staged /absolute/path/to/stage/scala
```

打包并校验后的产物默认输出到 `dist/packages/scala.vepk`（可通过 `--out <目录>` 自定义），也支持通过环境变量 `VEDIT_SCALA_PAYLOAD=/path/to/scala-payload` 指定离线种子。

### 方式 B：兼容上游发布的分步构建方式（`build.sh stage` / `--out`）

`build.sh` 完全兼容上游 `plugins/scala/build.sh` 的参数形态，方便生成供 SpinalHDL / Chisel 扩展构建依赖的展开版 `scala/` 目录：

```bash
# 在线 stage，并直接调用原生 vedit-vepk 或包装脚本打包：
bash build.sh --cache /path/to/downloads --out /path/to/stage --vepk /path/to/vedit-vepk

# 离线复用 payload stage，再通过 AppRun 打包校验：
bash build.sh stage --payload /path/to/scala-payload --out /path/to/stage
/path/to/AppDir/AppRun --vepk pack /path/to/stage/scala /path/to/scala.vepk
/path/to/AppDir/AppRun --vepk validate /path/to/scala.vepk
```

`build.sh stage` 会强制核对 `PAYLOAD.env` 中的全部 8 项版本/哈希锚点、拦截任何 HDL 产物污染（`*spinalhdl*`、`chisel*.jar`、`*firtool*`）、替换 `jdk/bin/java` 包装、生成版本化 `usr/lib/scala/cache-key`，最终输出 `STAGED id=scala root=<dir>/scala bytes=<size>`。

### 运行包含 `.vepk` 生命周期与真实 VEdit 无头加载的完整测试

```bash
# 第 5 阶段：轻量级 peer .vepk + neutral-hdl 依赖图 + 无头 offscreen VEdit 实机加载验证
bash test.sh --editor /absolute/path/to/VEdit-<version>-x86_64.AppImage

# 传入离线 payload：额外验证完整 scala.vepk 的离线 scala-cli / sbt / Metals 实机运行
bash test.sh --editor /absolute/path/to/VEdit-<version>-x86_64.AppImage \
  --payload /absolute/path/to/scala-payload
```

所有安装/替换/卸载测试都在临时隔离的 `--root` 目录中执行，**不会修改你的 `~/.local/share/vedit/plugins`**。

---

## 第三部分：安装并在 VEdit 中使用

### 1. 安装、替换与卸载 `.vepk`

执行安装、替换或卸载前，请先关闭正在运行的 VEdit：

```bash
editor=/absolute/path/to/VEdit-<version>-x86_64.AppImage

# 查看清单并校验归档完整性：
"$editor" --appimage-extract-and-run --vepk inspect dist/packages/scala.vepk
"$editor" --appimage-extract-and-run --vepk validate dist/packages/scala.vepk

# 安装到默认用户插件目录（~/.local/share/vedit/plugins）：
"$editor" --appimage-extract-and-run --vepk install dist/packages/scala.vepk

# 原子替换已安装的同 ID 插件：
"$editor" --appimage-extract-and-run --vepk replace dist/packages/scala.vepk

# 卸载（若安装了 spinalhdl/chisel 等依赖扩展，需先卸载扩展）：
"$editor" --appimage-extract-and-run --vepk remove scala
```

如果使用解压后的 `AppDir`（或 `.tar.gz` / `.run` 安装包），将命令中的 `"$editor" --appimage-extract-and-run` 替换为 `/absolute/path/to/AppDir/AppRun` 即可。

### 2. 免打包快速开发调试（`VEDIT_PLUGIN_PATH`）

VEdit 会扫描 `VEDIT_PLUGIN_PATH` 下与 `plugin.json` 中 `"id"` 同名的直接子目录：

```bash
bash build.sh stage --payload /path/to/scala-payload --out "$PWD/dist/dev"
VEDIT_PLUGIN_PATH="$PWD/dist/dev" /absolute/path/to/AppDir/AppRun
```

### 3. 在 VEdit 中运行与停止 Scala 工程

1. 安装插件后重启 VEdit。
2. 打开包含 `build.sbt`（例如复制一份可写的 `plugin/example/`）或 `project.scala` / `.scala` 源文件的文件夹。
3. 点击菜单 **Project → Run Scala Project**（快捷键配置 ID：`plugin.scala.run`）。
4. 在 VEdit 输出区查看编译日志与程序输出。
5. 需要中止时，点击 **Project → Stop Scala Run**（快捷键配置 ID：`plugin.scala.stop`）。

### 4. 在终端直接调用随包 CLI 工具

假设安装目录为默认路径 `~/.local/share/vedit/plugins/scala`：

```bash
scala_root="${XDG_DATA_HOME:-$HOME/.local/share}/vedit/plugins/scala"

"$scala_root/bin/java" -version
"$scala_root/bin/scala-cli" run --offline --server=false --jvm system /path/to/scala-project
(cd /path/to/sbt-project && "$scala_root/bin/sbt" run)
"$scala_root/bin/metals" --version
```

每次运行都会将只读包内的种子文件原子复制到 `${XDG_CACHE_HOME:-$HOME/.cache}/vedit/scala/<cache-key>/` 下的版本化可写缓存目录，并发运行互不干扰。

---

## 第四部分：通过 `scala.profile` 扩展自定义 `sbt` / HDL 插件

下游语言或硬件描述框架插件（例如 **SpinalHDL**、**Chisel**）无需重新编译 Scala 插件，只需以**纯资源贡献型 `.vepk` 插件**的形式接入。

### 1. 扩展插件清单（`plugin.json`）

声明对 `scala` 的精确版本依赖，并贡献 `scala.profile`：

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

### 2. Profile 描述文件（`profile.json`）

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

| 字段 | 是否必填 | 约束规则 |
| --- | --- | --- |
| `schema` | 是 | 固定为整数 `1` |
| `id` | 是 | 必须与所属插件清单中的 `id` 一致 |
| `detect` | 是 | 根目录 `build.sbt` 中必须同时出现的双引号字面量数组（最多 32 项；留空 `[]` 表示仅允许通过 `.vedit-scala-profile` 手动选中） |
| `seed` | 是 | 指向扩展自身离线 sbt 增量种子的包内相对目录 |
| `cacheKey` | 是 | 包内相对文件，包含单行小写缓存键（`[a-z0-9][a-z0-9.-]*`，不超过 128 字节） |
| `commonFiles` | 可选 | 包内相对 SHA-256 清单，声明可从 Scala 基础 `usr/lib/scala/sbt-home` 复用的共享文件（复制前逐一校验 SHA-256） |
| `example` | 可选 | 包内相对示例工程目录，供 `bin/scala-example <id>` 复制到可写工作目录运行 |
| `tool` | 可选 | 声明随包原生可执行工具：`path`（包内可执行文件）、`environment`（以 `_PATH` 结尾且不以 `LD_`/`VEDIT_`/`JAVA_` 开头的大写环境变量名，长度 `<= 64`）、`value`（`"file"` 或 `"directory"`，且不能解析到 `pluginRoot` 本身） |

所有路径均由 `vedit-scala-profile-config`（`src/profile.cpp`）做规范化与包内包含性检查，任何符号链接逃逸都会被拒绝。

### 3. 运行时匹配规则与 `.vedit-scala-profile`

运行 `build.sbt` 工程时，`vedit-scala` 通过 `resource.list({"key": "scala.profile"})` 获取所有已激活直接依赖扩展的 Profile：

1. **自动匹配**：扫描根目录 `build.sbt` 中的双引号字符串字面量（自动跳过 `//` 单行注释、嵌套 `/* ... */` 块注释与 `"""..."""` 三引号字符串）。当且仅当**唯一一个**扩展的所有 `detect` 标记均命中时，自动启用该 Profile。
2. **显式指定（`.vedit-scala-profile`）**：在工程根目录放置仅含单个插件 ID（如 `spinalhdl` 或 `chisel`）的 `.vedit-scala-profile` 文件即可显式指定；多文件 sbt 工程或多 Profile 同时命中时请使用该文件消歧。
3. **默认回退**：既无 `.vedit-scala-profile` 又无匹配的扩展 Profile 时，使用基础通用离线 `sbt` 缓存运行。

### 4. 使用 `usr/lib/scala/build-sbt-extension.sh` 构建扩展

已安装/展开的 Scala 插件在 `usr/lib/scala/` 下自带 `build-sbt-extension.sh` 与 `prewarm.sh`。扩展构建时会自动将与 Scala 基础 `sbt-home` 相同的文件去重写入 `common-files.sha256`，仅在自身 `seed/` 目录保留增量依赖，并可通过以下命令离线验证扩展自带示例：

```bash
VEDIT_SCALA_SBT_PROFILE=<profile-id> \
VEDIT_SCALA_PROFILE_ROOT=/absolute/plugin/root/<profile-id> \
  /absolute/plugin/root/scala/bin/scala-example <profile-id>
```

---

## 第五部分：自工程测试体系说明

`test.sh` 默认执行 4 个离线测试阶段，传入 `--editor` 时追加第 5 阶段：

| 阶段 | 验证内容 | 对应文件 |
| --- | --- | --- |
| 1. Peer 编译与语法检查 | Release 模式编译 `vedit-scala` 与 `vedit-scala-profile-config`，校验 Linux x86_64 ELF、Python `py_compile` 以及 `bash -n`/`sh -n` 语法 | `build.sh`、`CMakeLists.txt`、`test.sh` |
| 2. 协议目录、文档、清单与版本锚点 | 校验 `protocol/v1.json` 不变量、`docs/PLUGIN_PROTOCOL.md` 操作表同步、`plugin/plugin.json` 与 `neutral-hdl` 夹具的 Schema 2 规则、打包资源完整性及 `scripts/versions.env` SHA-256 锚点 | `tests/test_catalog_and_manifest.py` |
| 3. CTest 原生测试套件 | 覆盖线协议 E2E（初始化、scala-cli、sbt、Profile 自动识别/逃逸拒绝/显式覆盖、启动中取消、优雅退出）以及只读根目录与符号链接逃逸防护 | `tests/protocol.sh`、`tests/profile-launcher.sh` |
| 4. Protocol v1 一致性与边界测试 | 逐条对照 `protocol/v1.json` 校验外发请求（阶段/方向/ID）；测试跨片 UTF-8 `init-😀`、合并通知、CRLF/错误版本/重复初始化拒绝、注册失败传播、超长帧、EOF、空工程/缺失工具链诊断、准备期取消与多 Profile 冲突 | `tests/test_scala_protocol.py` |
| 5. `.vepk` 生命周期与无头 VEdit 加载（`--editor`） | 确定性可复现打包、`validate`/`inspect`、废弃 `library`/`abi` 与空清单拒绝、隔离 `--root` 安装/重复拒绝/原子替换、`neutral-hdl` 依赖图、只读 `pluginRoot` 无头 `QT_QPA_PLATFORM=offscreen` 启动断言（`PLUGIN loaded id=scala kind=protocol` 与 `id=neutral-hdl kind=resources`）、按依赖顺序卸载；传入 `--payload` 时追加完整离线 `scala-cli`/`sbt`/`metals` 实跑验证 | `tests/vepk-lifecycle-test.sh`、`tests/offline-providers.sh` |

---

## 第六部分：协议交互流程、上游同步与排障

### Protocol v1 会话流程

```text
VEdit 以 pluginRoot 为工作目录启动 bin/vedit-scala
  ──▶ initialize {protocolVersion:1, pluginId:"scala", pluginRoot}   [阶段: starting]
  ◀── command.register {id:"run",  title:"&Run Scala Project"}
  ◀── command.register {id:"stop", title:"&Stop Scala Run"}
  ◀── result {protocolVersion:1}                                     [阶段 -> active]
  ──▶ command.invoked {id:"run"}
  ◀── editor.context {}                      ──▶ {projectRoot, activePath}
  ◀── resource.list {key:"scala.profile"}    ──▶ {resources:[...]}   （build.sbt 工程）
  ◀── output.append {text:"..."}
  ◀── tool.run {program, cwd, args, env}     ──▶ {id}
  ──▶ command.invoked {id:"stop"}            （可选）
  ◀── tool.stop {id}
  ──▶ tool.exited {id, status, exitCode}
  ──▶ shutdown {}                                                    [阶段: stopping]
  ◀── result null  ──▶ 进程退出 0
```

### 从新版 VEdit SDK 同步上游协议与参考文档

下载新版 `vedit-plugin-sdk-<version>-linux-x86_64.tar.gz` 与 `SHA256SUMS`，核对哈希后覆盖更新上游契约文件：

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

### 常见问题排查

- **菜单中看不到 `Run Scala Project` 或插件未加载**：在终端以 `VEDIT_STARTUP_TRACE=1` 启动 VEdit，检查 `PLUGIN loaded id=scala kind=protocol`、`PLUGIN rejected` 或 `PLUGIN stopped` 日志。
- **提示 `Cannot run: missing executable .../bin/sbt`**：说明仅安装了 peer 而未打包离线工具链。请通过 `bash build.sh pack "$editor"`（或传入 `--payload <seed>`）重新打包完整 `.vepk` 并替换安装。
- **离线运行提示缺少某个 Maven 依赖坐标**：当前工程使用了基础预热缓存之外的依赖，请安装对应 `scala.profile` 扩展插件（如 `spinalhdl` / `chisel`），或自行制作扩展缓存。
- **构建离线工具链下载缓慢**：执行 `scripts/build-payload.sh` 或 `build.sh pack` 时可设置 `VEDIT_MAVEN_REPOSITORY=<镜像地址>`；该地址会自动写入 `usr/lib/scala/maven-repository`，确保离线缓存路径键与预热阶段一致。

---

## 参考文档与许可说明

- [protocol/v1.json](protocol/v1.json) — VEdit Plugin Protocol v1 机器可读方法目录与 Schema
- [docs/PLUGIN_PROTOCOL.md](docs/PLUGIN_PROTOCOL.md) — VEdit Plugin Protocol v1 完整规范
- [docs/PLUGIN_PACKAGE.md](docs/PLUGIN_PACKAGE.md) — `.vepk` 归档格式、Manifest Schema 2 与包管理规则
- [docs/PLUGIN_DEVELOPMENT.md](docs/PLUGIN_DEVELOPMENT.md) — 多语言开发与语言插件独立拆分指南
- [AGENT.md](AGENT.md) — 工程规范与 AI Agent 操作说明
- [LICENSE](LICENSE) — 仓库许可证
- [plugin/NOTICE.txt](plugin/NOTICE.txt) 与 [third_party/picojson/LICENSE](third_party/picojson/LICENSE) — 第三方工具链声明、Apache 2.0、PicoJSON BSD-2-Clause 以及 Temurin OpenJDK GPLv2+CE 源码要约（构建 payload 时自动生成 `usr/lib/scala/SOURCES.txt`）
