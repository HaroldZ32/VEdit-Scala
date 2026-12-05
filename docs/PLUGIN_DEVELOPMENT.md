# Develop and verify a VEdit plugin

A plugin is an executable that calls VEdit services and handles editor events. Use the matching editor and `vedit-plugin-template-<version>-linux-x86_64.tar.gz` from the release. The template includes one working plugin, the method catalog and the checks. The separate `vedit-plugin-sdk-<version>-linux-x86_64.tar.gz` contains the same reference files, checker and reusable Python helper for existing projects. Verify downloads against the release's `SHA256SUMS`.

## Build and run the starter

In an empty directory, set `version` to the release version and set `editor` to its executable AppImage or extracted AppDir.

```sh
tar -xzf "/path/to/vedit-plugin-template-$version-linux-x86_64.tar.gz"
cd vedit-plugin-template
bash build.sh check
bash build.sh pack "$editor"
```

The installed starter uses the Python runtime bundled with the matching VEdit release. The development commands use a local Python 3.10 or later. `check` runs the shared protocol scenario, and `pack` uses VEdit to write and validate `dist/packages/hello-panel.vepk`. Install it with `--vepk install dist/packages/hello-panel.vepk` through the editor launcher, start VEdit and choose **Project → Show Hello Panel**. Click **Say Hello** to update the dock. See the template README for the exact launcher commands and the Docker procedure. The Docker test runs offline using a prepared local image and installs only this package in a fresh profile. Generate both release archives from a VEdit checkout with `bash scripts/package-plugin-sdk.sh <version> <output-directory>`.

## Call the same services from any language

In the Python starter, `call` returns the service result and `on` registers a notification handler. The helper starts the session and delivers events while keeping the wire details outside the plugin's behavior.

```python
def show_command(event):
    if event["id"] == "show":
        vedit.call("dock.show", {"id": "hello"})

vedit.on("command.invoked", show_command)
```

C++ and Rust use the same `command.register`, `dock.create` and `dock.show` requests and the same `command.invoked` event. Implement the session loop with your JSON parser and stdio, or reuse a JSON-RPC client that supports the framing in the reference. For example, read incoming lines with `std::getline` in C++ or `BufRead::read_line` in Rust, and serialize each outgoing JSON object with a newline and a flush. Each implementation sends the same object to show this dock.

```json
{"jsonrpc":"2.0","id":"show-1","method":"dock.show","params":{"id":"hello"}}
```

For Python, edit `plugin/bin/plugin.py` and use `plugin/bin/vedit.py` for the session. The template's `plugin/bin/plugin` launcher uses VEdit's bundled Python when installed, and `build.sh check` uses the Python on your development machine. For C++ or Rust, compile your program into an executable for Linux x86_64, use it to replace `plugin/bin/plugin`, and remove `plugin/bin/plugin.py` and `plugin/bin/vedit.py`. Build against a userspace compatible with your target machines or include the runtime files your entrypoint needs. Keep dependencies local for offline builds. Keep the same `plugin.json` entrypoint and run the same `check` and `pack` commands. The shared check expects the starter's `show` command and `hello` dock. Adapt the test scenario once you change them. See the [protocol reference](PLUGIN_PROTOCOL.md) and [method catalog](../protocol/v1.json) for the common lifecycle, operations and event shapes.

## Move a language provider to its own repository

Export the tracked files from each provider directory into a separate checkout. From the VEdit checkout at the desired revision, the following command creates three directories with each provider's files at its root.

```bash
provider_root=/absolute/path/to/independent-providers
for provider in scala spinalhdl chisel; do
    mkdir -p "$provider_root/$provider"
    git archive "HEAD:plugins/$provider" | tar -x -C "$provider_root/$provider"
done
```

Each provider uses its own `build.sh`, manifest and payload. The editor AppDir's `AppRun --vepk` can provide the packaging command through a wrapper on your `PATH`.

```bash
#!/usr/bin/env bash
exec /absolute/path/to/AppDir/AppRun --vepk "$@"
```

Name the wrapper `vedit-vepk`, make it executable and add its directory to `PATH`. Provide its absolute path or use the native `vedit-vepk` executable from a compatible VEdit build. The commands below assume a verified Scala payload and previously prepared profile caches are available at the paths shown. Supply the payload and profile paths for offline builds.

| Provider checkout | Command from its root |
| --- | --- |
| `plugins/scala` | `bash build.sh --vepk /path/to/vedit-vepk --out /path/to/output --payload /path/to/scala-payload` |
| `plugins/spinalhdl` | `bash build.sh --scala /path/to/output/scala --vepk /path/to/vedit-vepk --out /path/to/output --seed /path/to/spinalhdl-seed` |
| `plugins/chisel` | `bash build.sh --scala /path/to/output/scala --vepk /path/to/vedit-vepk --out /path/to/output --seed /path/to/chisel-seed` |

Build and install Scala first. The staged Scala directory supplies the exact-version dependency for each extension. Install either extension or both with the same `vedit-vepk install` command. See the provider-specific READMEs for payload preparation and the [package reference](PLUGIN_PACKAGE.md) for installation details.
