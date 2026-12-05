# VEdit plugin protocol v1

A VEdit plugin can be an executable in any language. The editor starts it and exchanges JSON-RPC 2.0 messages over stdin and stdout. VEdit owns the editor, commands, docks, and tools. Use [`protocol/v1.json`](../protocol/v1.json) for the machine-readable operation, result, event, and error definitions and [Plugin development](PLUGIN_DEVELOPMENT.md) to build and install a package.

## Package entrypoint

A protocol executable uses the same `.vepk` package layout and dependency graph as a resource contribution. Store `plugin.json` at the package root and use a schema 2 manifest.

```json
{
  "schema": 2,
  "id": "hello-panel",
  "name": "Hello Panel",
  "version": "1.0.0",
  "target": "linux-x86_64",
  "runtime": "vedit-linux-x86_64-v1",
  "dependencies": [],
  "entrypoint": "bin/hello-panel"
}
```

`entrypoint` is a package-relative path to an executable regular file inside the package. Set its execute bit before packing. VEdit checks the resolved target, including any links, at pack, validate, install, discovery, and launch. An executable script requires a working interpreter. An executable may include its runtime in the package. VEdit starts the entrypoint with the package root as the working directory and gives it the package runtime environment. Use `pluginRoot` from `initialize` to locate package files. Store mutable settings and caches in writable user locations.

A contribution package omits `entrypoint` and declares at least one resource file in `contributions`. Nested objects form dotted resource keys. A package with an entrypoint can also declare contributions. Dependencies specify exact package versions and activate before the dependant. Manifest fields `library` and `abi` and unversioned native manifests are rejected. Use [Plugin packages](PLUGIN_PACKAGE.md) for archive, installation, and search order details. A packaged plugin runs with the editor user's permissions.

## Messages and lifecycle

Write one UTF-8 JSON object followed by LF per frame. Optional CR before LF is accepted. Flush each frame when writing. Stdout is the message channel and stderr is available for diagnostics. Batch arrays are outside this protocol. A frame can span reads and a read can contain multiple frames. The maximum payload is 1,048,576 bytes before LF, including CR when present. The host permits at most 2,097,152 bytes of queued outgoing frames per session, including delimiters, and at most 256 pending plugin requests. Exceeding a transport bound terminates the session. Process diagnostics are capped at 4,096 bytes per retained batch. A truncated frame at EOF ends the session.

Each request and notification has `"jsonrpc":"2.0"`, a `method`, and an object `params`. `{}` is the parameter object for an operation with no arguments. Requests additionally carry an `id` that is a nonempty string or a nonnegative integer at most `9007199254740991`. Each sender chooses its own IDs and holds them until a reply arrives. A response echoes the request ID with its original JSON type and contains exactly one of `result` or `error`. Replies can arrive out of order. A notification has no ID and receives no reply. Keep reading messages while awaiting replies, including during startup. Use the ID to route each completion and ignore unknown host notifications for forward compatibility.

1. The host starts the executable and sends `initialize` with `{protocolVersion:1,pluginId,pluginRoot}`. The plugin replies with `{protocolVersion:1}` to accept v1. While waiting, the host handles service requests within the same five-second activation deadline. The plugin can await the replies to its registration calls before replying to `initialize`.
2. The host publishes registered commands and docks after successful activation. Following initial dependency activation, the host sends `editor.projectChanged` and `editor.activeChanged` with current values. Commands, controls, and editor or tool events then use notifications. A rejected or timed-out initialization rolls back registrations and stops the session. A failed dependency prevents the dependant from activating.
3. During normal shutdown the host requests `shutdown` with `{}` and the plugin replies with `null` and exits. The host allows up to 250 ms for graceful shutdown, sends SIGTERM to the session process group, then uses SIGKILL for processes remaining after another 250 ms. EOF, process failure, and forced termination revoke commands and docks and stop owned tools. Late asynchronous completions from a closed session are discarded.

A reply error has integer `code`, string `message`, and optional `data`. Branch on `code`. Codes `-32700`, `-32600`, `-32601`, `-32602`, and `-32603` mean parse error, invalid request, unknown method, invalid parameters, and internal error. A parse error or invalid request with an unrecognizable request ID uses `id:null`. Domain errors are `-32001` unavailable, `-32002` conflict, `-32003` missing or unowned target, `-32004` wrong lifecycle phase, and `-32005` limit exceeded. A duplicate in-flight ID from the same sender terminates the session because a reply would be ambiguous.

## Services

All operations below are plugin-to-host requests. Successful mutations return `null` unless a different result is shown. IDs for registered commands and docks are local to the plugin. A control ID is local to its dock and a row ID is local to its tree or table. Reusing a registered command or dock ID within the same registration scope returns a conflict. VEdit cleans up all of these objects when the owning session ends.

| Method | Parameters | Result |
| --- | --- | --- |
| `command.register` | `{id,title}` | `null` |
| `dock.create` | `{id,title,controls}` | `null` |
| `dock.update` | `{id,controls}` | `null` |
| `dock.show` | `{id}` | `null` |
| `editor.context` | `{}` | `{projectRoot,activePath}` |
| `editor.open` | `{path,position?}` | `null` |
| `editor.getText` | `{path,range?}` | `{text}` |
| `editor.replaceText` | `{path,range,text,expectedText}` | `null` |
| `editor.getSelection` | `{path}` | `{text,range}` |
| `editor.replaceSelection` | `{path,text,expectedText,expectedRange}` | `null` |
| `output.append` | `{text}` | `null` |
| `tool.run` | `{program,args,cwd?,env?}` | `{id}` |
| `tool.stop` | `{id}` | `null` |
| `resource.resolve` | `{pluginId,key}` | `{pluginId,pluginRoot,path}` |
| `resource.list` | `{key}` | `{resources:[{pluginId,pluginRoot,path}, ...]}` |

### Commands and docks

Register commands and create docks during `initialize`. Registration is staged until activation. `dock.update` replaces the complete ordered control list for a dock. Omitted controls are removed. `dock.show` makes an active dock visible. Update a hidden dock before opening it if you want its first rendered frame to contain the new state.

Each label, read-only multiline text, button, and single-line input is `{id,type,text}` with `type` set to `label`, `text`, `button`, or `input`. A tree or table is `{id,type,columns,rows}`. Columns are an array of heading strings. A row is `{id,cells}` with one cell string per column. Trees additionally accept optional `children` with the same row shape. Row IDs must be unique throughout a control, including nested rows. Qt renders these structures and sends control events with their IDs. A user can close a dock and the plugin can reopen it with `dock.show`. The catalog defines per-plugin limits for commands, docks and serialized dock specs, and per-dock limits for controls, columns, cells, tree depth and input length.

### Editor

`editor.context` returns the current absolute `projectRoot` and `activePath`. Each is `null` when absent. `editor.open` takes the absolute path of an existing regular file and can navigate to a position. An invalid position can leave the opened document active. A position is `{line,column}` with zero-based lines and UTF-16 code-unit columns. A range is `{start,end}` with an exclusive end. Positions must be within the document and remain on valid character boundaries.

Read and edit operations target the active editor buffer identified by `path`. An absent or different active buffer produces an error. `editor.getText` reads the given range or the whole buffer without a range. `editor.getSelection` returns empty text and `range:null` with no selection. Rectangular selections return `unavailable` because the wire range is linear. `editor.replaceText` compares the current range with `expectedText` before replacing it. `editor.replaceSelection` uses the non-null `expectedRange` and `expectedText` returned by the read call and verifies they still match the current selection. A changed range or text returns a conflict. Replacements use the editor's input and undo mechanisms and remain in the unsaved buffer. Oversized reads return a limit error.

### Tools, output, and resources

`output.append` adds text to VEdit's output. `tool.run` starts one asynchronous tool at a time per plugin. Pass the executable name or an absolute path as `program` and individual arguments in `args`; the host resolves it using the effective host environment and passes the arguments without a command shell. Packaged VEdit runs dynamic executables through its private runtime launcher. Scripts use their declared interpreter. Use the exported `VEDIT_PLUGIN_EXEC` helper for dynamic descendants that need the packaged runtime. Optional `env` is an object of environment overrides and `cwd` is an absolute working directory. The default working directory is the current project root, or the plugin root when there is no project. The returned `id` is an opaque string scoped to the plugin. The host queues the run response before any events for that ID. Tool output is shown in the editor and delivered as UTF-8 text chunks, with invalid bytes replaced. `tool.stop` requests asynchronous cancellation and the matching `tool.exited` indicates completion. An exit with status `exited` carries the numeric exit code. `failed`, `crashed`, and `cancelled` use `null`.

`resource.resolve` looks up an exact contribution in the caller's own package or an active direct dependency. `resource.list` returns matching contributions from active direct dependants in plugin ID order. This supports an executable such as Scala discovering separate profile packages after activation. An empty list is a valid result. Query after the initial context events to include contributions loaded later in dependency order. Each entry provides canonical absolute package-root and file paths. The file resolves within its owning package.

## Host events

| Notification | Parameters |
| --- | --- |
| `command.invoked` | `{id}` |
| `dock.activated` | `{dockId,controlId,value}` where `value` is `null` for a button, submitted text for an input, or the selected row ID for a tree or table |
| `editor.projectChanged` | `{projectRoot}` with null for no project |
| `editor.activeChanged` | `{path}` with null for no active file |
| `editor.saved` | `{path}` |
| `tool.output` | `{id,stream,text}` with stream `stdout` or `stderr` |
| `tool.exited` | `{id,status,exitCode}` |

## Example exchange

The host sends the first line to the plugin. The plugin sends the registration requests to the host, then sends the initialization result after receiving both replies. The command event prompts the plugin to update and display its dock. The string and integer IDs used here belong to independent sending directions.

```jsonl
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"pluginId":"hello-panel","pluginRoot":"/home/user/.local/share/vedit/plugins/hello-panel"}}
{"jsonrpc":"2.0","id":"create","method":"dock.create","params":{"id":"hello","title":"Hello","controls":[{"id":"status","type":"label","text":"Ready"}]}}
{"jsonrpc":"2.0","id":"register","method":"command.register","params":{"id":"show","title":"Show Hello"}}
{"jsonrpc":"2.0","id":"create","result":null}
{"jsonrpc":"2.0","id":"register","result":null}
{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}
{"jsonrpc":"2.0","method":"command.invoked","params":{"id":"show"}}
{"jsonrpc":"2.0","id":"update","method":"dock.update","params":{"id":"hello","controls":[{"id":"status","type":"label","text":"Hello from VEdit"}]}}
{"jsonrpc":"2.0","id":"update","result":null}
{"jsonrpc":"2.0","id":"show","method":"dock.show","params":{"id":"hello"}}
{"jsonrpc":"2.0","id":"show","result":null}
```

## Internal host integration

The transport owns process lifetime, message validation, the reply ID and session generation, dependency activation, and resource resolution. The Qt service adapter owns all command, dock, editor, output, and tool effects. Work reaches the Qt GUI thread before using editor or widget state. Each dispatched request carries a completion callback bound to the incoming JSON ID and the current session generation. The adapter completes once with a JSON result or RPC error. The transport checks that the generation is still current before writing that result. The adapter emits notifications by session and revokes all owned state on detach. No part of that C++ seam is an author interface.
