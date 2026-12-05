# Linux plugin packages

A `.vepk` is a checksummed tar.xz package for Linux x86_64. The VEdit release includes the package utility and the libraries it needs. Run it through the VEdit entry point on the target system.

```sh
./VEdit.AppImage --vepk inspect vedit-scala.vepk
./VEdit.AppImage --vepk install vedit-scala.vepk
./VEdit.AppImage --vepk install vedit-chisel.vepk
./VEdit.AppImage --vepk remove chisel
```

An extracted AppDir, `.tar.gz` or `.run` release accepts the same `--vepk` arguments through its launcher. In a native development build, run `<qt-build>/src/plugins/vedit-vepk` directly. CMake exposes the `vedit-vepk` target. The tool uses Qt6 Core, libarchive and liblzma.

## Commands

| Command | Result |
| --- | --- |
| `pack <plugin-dir> <output.vepk>` | Validate the source and write a deterministic package. Pass the directory containing `plugin.json`. |
| `inspect <package.vepk>` | Validate the archive and print its manifest JSON. |
| `validate <package.vepk>` | Validate the archive, manifest and declared resource paths. |
| `install <package.vepk>` | Install a new plugin ID. |
| `replace <package.vepk>` | Replace the installed directory for this ID after validating the incoming package and resulting dependency graph. |
| `remove <id>` | Remove the plugin after verifying that the remaining plugins can still resolve their dependencies. |

For install, replace and remove, put `--root <absolute-dir>` before the command to manage one isolated root. With no override, the tool writes to `vedit/plugins` under `VEDIT_HOST_XDG_DATA_HOME`, then `XDG_DATA_HOME`, then `$HOME/.local/share`. The first two directories must be absolute.

For a default-root operation, the tool checks dependencies across `VEDIT_PLUGIN_PATH` and the managed root in the editor's discovery order. Roots listed in `VEDIT_PLUGIN_PATH` are searched from left to right, and a root present under more than one name keeps its first position. A replacement or removal must preserve previously satisfied dependencies for other plugins. A newly installed or replaced package must also have satisfied dependencies. Unrelated candidates that already had unresolved dependencies do not block a change. An explicit `--root` limits this check to that root, even when it names the default directory. The tool knows only the roots visible in its own environment at the time of the command and performs no downloads.

Close the editor before installing, replacing or removing a plugin. Install and replace stage the package on the same filesystem. A locked directory rename publishes the install or removal. Replacement exchanges directories atomically and requires Linux and filesystem support for `renameat2(RENAME_EXCHANGE)`. The command fails before touching the installed directory when that capability is unavailable. Restart VEdit to load the new plugin catalog.

## Manifest schema 2

The archive has a single top-level directory named after the plugin ID and contains a regular `plugin.json` immediately inside it. A package that starts the Hello Panel plugin uses this manifest.

```json
{
  "schema": 2,
  "id": "hello-panel",
  "name": "Hello Panel",
  "version": "1.0.0",
  "target": "linux-x86_64",
  "runtime": "vedit-linux-x86_64-v1",
  "dependencies": [],
  "entrypoint": "bin/plugin"
}
```

IDs match `[a-z0-9][a-z0-9_-]{0,127}`. Versions are canonical `MAJOR.MINOR.PATCH` with up to nine digits per component. `dependencies` is an array of objects containing `id` and `version`. Dependencies require exact versions, and the editor activates dependencies before their dependants. `spinalhdl` and `chisel` both start at `1.0.0` and require `scala` `1.0.0`.

`entrypoint` names a package-relative executable file. VEdit starts it in the package root and exchanges requests and events over stdin and stdout. In a contribution-only package, omit `entrypoint` and declare at least one resource file in `contributions`. Executable plugins can declare contributions as well.

The `contributions` object maps resource names to package-relative files. Nested objects form dotted lookup keys. For example, `{"scala":{"profile":"profile.json"}}` declares `scala.profile`, and `{"editor":{"palette":"assets/colors.txt"}}` declares `editor.palette`. Each key component must be nonempty and contain neither dots nor control characters. A full dotted key can use up to 1,024 UTF-8 bytes. Every entrypoint and resource must resolve to a regular file within its owning package. See the [plugin protocol](PLUGIN_PROTOCOL.md) for lifecycle and runtime services.

## Archive format

The writer uses PAX tar and single-threaded XZ LZMA2 compression. File order, timestamps, ownership and permissions are normalized. The archive preserves the distinction between executable and non-executable files. The pack preset defaults to 8. Developers can set `VEDIT_VEPK_XZ_PRESET` to a value from 6 to 9 to compare size and encoding time.

Allowed entries are directories, regular files and relative symbolic links. A symbolic link may use `..` to reach a sibling directory within the same plugin, as the JDK license links do. Every chain must reach an existing entry within the plugin root. The archive must list directories explicitly, and entries beneath a symbolic link are refused. Duplicate paths, hardlinks, special files, escaping paths and cycles are refused. A package is limited to 200,000 entries, 4 GiB per file and 16 GiB of regular file data. XZ decoding uses a 128 MiB decoder memory limit and requires an integrity check. The package manager creates links only after validating the archive.
