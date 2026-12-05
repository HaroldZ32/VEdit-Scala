#!/usr/bin/env bash
set -euo pipefail

peer=$(realpath -e -- "$1")
fixtures=$(realpath -e -- "$2")
work=$(mktemp -d "${TMPDIR:-/tmp}/vedit-scala-wire.XXXXXX")
trap 'rm -rf -- "${work:?}"' EXIT
project="$work/Scala project"
plugin="$work/plugin"
mkdir -p -- "$project" "$plugin/bin"
install -m 0755 /dev/null "$plugin/bin/sbt"
install -m 0755 /dev/null "$plugin/bin/scala-cli"

coproc SCALA { exec "$peer"; }
pid=$SCALA_PID
exec {input}>&"${SCALA[1]}" {output}<&"${SCALA[0]}"

send() { printf '%s\n' "$1" >&"$input"; }
expect() {
  local match
  IFS= read -r -t 5 -u "$output" frame || { echo 'Scala peer reply timed out' >&2; exit 1; }
  frame=${frame//\\\//\/}
  for match in "$@"; do
    [[ "$frame" == *"$match"* ]] || { printf 'Expected %s in %s\n' "$match" "$frame" >&2; exit 1; }
  done
}
reply() {
  local request_id='"id":"(scala-[0-9]+)"'
  [[ "$frame" =~ $request_id ]]
  send "{\"jsonrpc\":\"2.0\",\"id\":\"${BASH_REMATCH[1]}\",\"result\":${1:-null}}"
}
command_event() { send "{\"jsonrpc\":\"2.0\",\"method\":\"command.invoked\",\"params\":{\"id\":\"$1\"}}"; }
context() {
  command_event run
  expect '"method":"editor.context"'
  reply "{\"projectRoot\":$1,\"activePath\":null}"
}
resources() {
  expect '"method":"resource.list"' '"key":"scala.profile"'
  reply "{\"resources\":$1}"
}
exited() {
  send "{\"jsonrpc\":\"2.0\",\"method\":\"tool.exited\",\"params\":{\"id\":\"$1\",\"status\":\"$2\",\"exitCode\":$3}}"
}
logged() {
  expect '"method":"output.append"' "$1"
  reply
}

send "{\"jsonrpc\":\"2.0\",\"id\":19,\"method\":\"initialize\",\"params\":{\"protocolVersion\":1,\"pluginId\":\"scala\",\"pluginRoot\":\"$plugin\"}}"
expect '"method":"command.register"' '"id":"run"' '&Run Scala Project'
reply
expect '"method":"command.register"' '"id":"stop"' '&Stop Scala Run'
reply
expect '"id":19' '"result":{"protocolVersion":1}'

context null
logged 'Open a project folder'
printf '%s\n' '@main def hello() = ()' > "$project/Hello.scala"
context "\"$project\""
logged 'Running scala-cli offline.'
expect '"method":"tool.run"' "\"program\":\"$plugin/bin/scala-cli\"" "\"cwd\":\"$project\"" \
  "\"args\":[\"run\",\"--offline\",\"--server=false\",\"--jvm\",\"system\",\"$project\"]" \
  '"COURSIER_MODE":"offline"' '"VEDIT_SCALA_SBT_PROFILE":""'
reply '{"id":"cli-1"}'
exited cli-1 exited 0
logged 'Run exited with code 0.'

neutral="$fixtures/neutral-hdl"
descriptor="$neutral/metadata/lang-profile.json"
provider="{\"pluginId\":\"neutral-hdl\",\"pluginRoot\":\"$neutral\",\"path\":\"$descriptor\"}"
escaping="{\"pluginId\":\"neutral-hdl\",\"pluginRoot\":\"$plugin\",\"path\":\"$descriptor\"}"
base_sbt() {
  logged 'Running sbt offline.'
  expect '"method":"tool.run"' '"args":["-Dsbt.offline=true","run"]' '"VEDIT_SCALA_SBT_PROFILE":""'
  reply '{"id":"base-1"}'
  exited base-1 exited 3
  logged 'Run exited with code 3.'
}
printf '%s\n' 'libraryDependencies += "org.example.neutral" %% "neutral-core" % "1.0.0"' > "$project/build.sbt"
context "\"$project\""
resources '[]'
base_sbt
context "\"$project\""
resources "[$escaping]"
base_sbt
context "\"$project\""
resources "[$provider]"
logged 'Using offline profile neutral-hdl.'
logged 'Running sbt offline.'
expect '"method":"tool.run"' "\"program\":\"$plugin/bin/sbt\"" "\"cwd\":\"$project\"" \
  '"VEDIT_SCALA_SBT_PROFILE":"neutral-hdl"' "\"VEDIT_SCALA_PROFILE_ROOT\":\"$neutral\"" \
  "\"VEDIT_SCALA_PROFILE_DESCRIPTOR\":\"$descriptor\""
# A Stop arriving before the run response must cancel the real job once its ID is known.
launch_frame=$frame
command_event stop
frame=$launch_frame
reply '{"id":"hdl-2"}'
expect '"method":"tool.stop"' '"params":{"id":"hdl-2"}'
reply
logged 'Cancelling the Scala run.'
exited other exited 0
exited hdl-2 cancelled null
logged 'Scala run cancelled.'

printf '%s\n' '/* outer /* nested */ "org.example.neutral" "neutral-core" */' > "$project/build.sbt"
context "\"$project\""
resources "[$provider]"
base_sbt
printf '%s\n' 'missing-provider' > "$project/.vedit-scala-profile"
context "\"$project\""
resources "[$provider]"
logged 'No valid active profile for missing-provider.'
printf '%s\n' 'neutral-hdl' > "$project/.vedit-scala-profile"
context "\"$project\""
resources "[$provider]"
logged 'Using offline profile neutral-hdl.'
logged 'Running sbt offline.'
expect '"method":"tool.run"' '"VEDIT_SCALA_SBT_PROFILE":"neutral-hdl"'
reply '{"id":"hdl-3"}'
exited hdl-3 failed null
logged 'Scala run failed to start or terminated unexpectedly.'
command_event stop
logged 'No Scala run is active.'

send '{"jsonrpc":"2.0","id":"host-shutdown","method":"shutdown","params":{}}'
expect '"id":"host-shutdown"' '"result":null'
wait "$pid"
printf 'SCALA PROTOCOL PASS lifecycle CLI sbt profiles containment cancellation shutdown\n'
