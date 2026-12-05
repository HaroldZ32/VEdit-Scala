#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = []
# ///
# Run with python3 check.py --catalog PATH --peer EXECUTABLE.

from __future__ import annotations

import json
import os
import re
import selectors
import subprocess
import sys
from pathlib import Path
from time import monotonic
from typing import Final, TypeAlias

Json: TypeAlias = "None | bool | int | float | str | list[Json] | dict[str, Json]"
Message: TypeAlias = dict[str, Json]

DEADLINE: Final = 5.0


class ConformanceError(RuntimeError):
    """A peer exchange or catalog invariant failed."""


def require(condition: bool, detail: str) -> None:
    if not condition:
        raise ConformanceError(detail)


def mapping(value: Json) -> Message:
    match value:
        case dict():
            return value
        case _:
            raise ConformanceError("expected a JSON object")


def request(method: str, params: Message, identifier: str | int) -> Message:
    return {"jsonrpc": "2.0", "id": identifier, "method": method, "params": params}


def notify(method: str, params: Message) -> Message:
    return {"jsonrpc": "2.0", "method": method, "params": params}


def result(identifier: Json, value: Json = None) -> Message:
    return {"jsonrpc": "2.0", "id": identifier, "result": value}


def line(message: Message) -> bytes:
    return json.dumps(message, ensure_ascii=False, separators=(",", ":")).encode() + b"\n"


class Channel:
    """Bounded reader for an independent peer subprocess."""

    def __init__(self, child: subprocess.Popen[bytes], frame_limit: int) -> None:
        self.child = child
        self.frame_limit = frame_limit
        self.buffer = bytearray()

    def send(self, payload: bytes) -> None:
        pipe = self.child.stdin
        if pipe is None:
            raise ConformanceError("peer stdin is unavailable")
        pipe.write(payload)
        pipe.flush()

    def receive(self) -> Message:
        pipe = self.child.stdout
        if pipe is None:
            raise ConformanceError("peer stdout is unavailable")
        deadline = monotonic() + DEADLINE
        with selectors.DefaultSelector() as selector:
            selector.register(pipe, selectors.EVENT_READ)
            while b"\n" not in self.buffer:
                if monotonic() >= deadline or not selector.select(deadline - monotonic()):
                    raise ConformanceError("timed out waiting for a peer frame")
                chunk = os.read(pipe.fileno(), 8192)
                if not chunk:
                    raise ConformanceError("peer closed stdout before replying")
                self.buffer.extend(chunk)
                require(self.buffer.find(b"\n") != -1 or len(self.buffer) <= self.frame_limit,
                        "peer emitted an oversized frame")
        frame, _, rest = self.buffer.partition(b"\n")
        self.buffer = rest
        require(len(frame) <= self.frame_limit, "peer emitted an oversized frame")
        raw: Json = json.loads(frame.decode("utf-8"))
        message = mapping(raw)
        require(message.get("jsonrpc") == "2.0", f"invalid JSON-RPC envelope: {message}")
        return message


def observed_request(channel: Channel, operations: Message, phase: str) -> tuple[str, Message, Json]:
    message = channel.receive()
    method = message.get("method")
    match method:
        case str():
            operation = mapping(operations[method])
            phases = operation.get("phases")
            require(operation["sender"] == "plugin" and operation["kind"] == "request",
                    f"{method} is not a plugin request")
            require(phase in (phases or []), f"{method} cannot run in {phase}")
            identifier = message.get("id")
            require(type(identifier) in (str, int) and identifier != "", "invalid peer request ID")
            return method, mapping(message.get("params")), identifier
        case _:
            raise ConformanceError(f"expected a plugin request, got {message}")


def exercise_editor(channel: Channel, operations: Message, conflict: Json) -> None:
    path = "/fixture/active.sv"
    start: Message = {"line": 0, "column": 0}
    selection: Message = {"start": start, "end": {"line": 0, "column": 1}}
    emoji: Message = {"start": selection["end"], "end": {"line": 0, "column": 3}}
    steps: list[tuple[str, Message, Json]] = [
        ("editor.context", {}, {"activePath": path, "projectRoot": "/fixture"}),
        ("editor.getSelection", {"path": path}, {"text": "A", "range": selection}),
        ("editor.replaceSelection", {"path": path, "text": "Z", "expectedText": "A", "expectedRange": selection}, None),
        ("editor.getText", {"path": path, "range": emoji}, {"text": "😀"}),
        ("editor.replaceText", {"path": path, "range": emoji, "text": "Ω", "expectedText": "stale"}, None),
        ("editor.replaceText", {"path": path, "range": emoji, "text": "Ω", "expectedText": "😀"}, None),
        ("editor.open", {"path": path, "position": start}, None),
    ]
    channel.send(line(notify("dock.activated", {"dockId": "hello", "controlId": "edit", "value": None})))
    for expected_method, expected_params, response in steps:
        method, params, identifier = observed_request(channel, operations, "active")
        require((method, params) == (expected_method, expected_params), f"unexpected editor request: {method} {params}")
        if params.get("expectedText") == "stale":
            channel.send(line({"jsonrpc": "2.0", "id": identifier,
                               "error": {"code": conflict, "message": "fixture stale edit"}}))
        else:
            channel.send(line(result(identifier, response)))
    method, params, identifier = observed_request(channel, operations, "active")
    require(method == "dock.update" and params.get("id") == "hello", "edit did not update dock status")
    channel.send(line(result(identifier)))


def exercise(channel: Channel, operations: Message, peer: Path, *, conflict: Json = None) -> None:
    greeting = request("initialize", {
        "protocolVersion": 1, "pluginId": "conformance", "pluginRoot": str(peer.parent),
    }, "init-😀")
    encoded = line(greeting)
    split = encoded.index("😀".encode()) + 1
    channel.send(encoded[:split])
    channel.send(encoded[split:])

    startup: set[str] = set()
    while startup != {"command.register", "dock.create"}:
        method, params, identifier = observed_request(channel, operations, "starting")
        require(method not in startup, f"duplicate startup request {method}")
        require(method in ("command.register", "dock.create"), f"unexpected startup request {method}")
        startup.add(method)
        if method == "command.register":
            require(params.get("id") == "show" and bool(params.get("title")), "missing Show command")
        else:
            require(params.get("id") == "hello" and isinstance(params.get("controls"), list),
                    "missing Hello dock")
        channel.send(line(result(identifier)))
    require(channel.receive() == result("init-😀", {"protocolVersion": 1}), "initialize reply mismatch")

    channel.send(line(notify("editor.projectChanged", {"projectRoot": None})) +
                 line(notify("editor.activeChanged", {"path": None})) +
                 line(notify("future.notification", {})) +
                 line(notify("command.invoked", {"id": "show"})))
    method, params, identifier = observed_request(channel, operations, "active")
    require(method == "dock.update" and params.get("id") == "hello", "command did not update dock")
    channel.send(line(result(identifier)))
    method, params, identifier = observed_request(channel, operations, "active")
    require(method == "dock.show" and params == {"id": "hello"}, "command did not show dock")
    channel.send(line(result(identifier)))
    if conflict is not None:
        exercise_editor(channel, operations, conflict)
    channel.send(line(request("shutdown", {}, 9007199254740991)))
    require(channel.receive() == result(9007199254740991), "shutdown did not echo the largest valid ID")
    require(channel.child.wait(timeout=DEADLINE) == 0, "peer shutdown failed")


def reject_version(channel: Channel, peer: Path, code: Json) -> None:
    channel.send(line(request("initialize", {
        "protocolVersion": 2, "pluginId": "conformance", "pluginRoot": str(peer.parent),
    }, 1)).replace(b"\n", b"\r\n"))
    reply = channel.receive()
    require(reply.get("id") == 1 and "result" not in reply, "version rejection did not echo the ID")
    require(mapping(reply.get("error")).get("code") == code, "unexpected negotiation error code")
    require(channel.child.wait(timeout=DEADLINE) == 0, "peer failed to exit after version rejection")


def reject_registration(channel: Channel, operations: Message, peer: Path, code: Json) -> None:
    channel.send(line(request("initialize", {
        "protocolVersion": 1, "pluginId": "conformance", "pluginRoot": str(peer.parent),
    }, 1)))
    first, _, first_id = observed_request(channel, operations, "starting")
    second, _, second_id = observed_request(channel, operations, "starting")
    require({first, second} == {"command.register", "dock.create"}, "missing independent startup calls")
    require(first_id == 1, "fixture did not exercise overlapping IDs in opposite directions")
    error: Message = {"code": code, "message": "fixture command or dock collision"}
    channel.send(line(result(second_id)) + line({"jsonrpc": "2.0", "id": first_id, "error": error}))
    reply = channel.receive()
    require(reply.get("id") == 1 and reply.get("error") == error and "result" not in reply,
            "out-of-order rejection did not propagate to initialize")


def reject_oversize(channel: Channel) -> None:
    channel.send(b" " * (channel.frame_limit + 1) + b"\n")
    require(channel.child.wait(timeout=DEADLINE) != 0, "peer accepted an oversized frame")


def check_docs(reference: Path, operations: Message) -> None:
    documented = set(re.findall(r"^\| `([^`]+)` \|", reference.read_text(encoding="utf-8"), re.M))
    require(documented == set(operations) - {"initialize", "shutdown"},
            f"reference and catalog operation inventory differ: {documented ^ set(operations)}")


def run(catalog_path: Path, peer: Path, docs: Path | None, *, full: bool) -> None:
    raw: Json = json.loads(catalog_path.read_text(encoding="utf-8"))
    catalog = mapping(raw)
    operations = mapping(catalog["operations"])
    errors = mapping(catalog["errors"])
    frame_limit = mapping(catalog["limits"])["frameBytes"]
    require(catalog.get("protocolVersion") == 1 and catalog.get("jsonrpc") == "2.0", "unexpected catalog version")
    if docs is not None:
        check_docs(docs, operations)
    if type(frame_limit) is not int or frame_limit <= 0:
        raise ConformanceError("catalog requires a positive frameBytes limit")
    executable = peer.resolve(strict=True)
    cases = ["main", "version", "registration", "oversize"] if full else ["main"]
    for case in cases:
        with subprocess.Popen([str(executable)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL) as child:
            channel = Channel(child, frame_limit)
            try:
                match case:
                    case "main":
                        exercise(channel, operations, executable, conflict=errors["conflict"] if full else None)
                    case "version":
                        reject_version(channel, executable, errors["invalidParams"])
                    case "registration":
                        reject_registration(channel, operations, executable, errors["conflict"])
                    case "oversize":
                        reject_oversize(channel)
            finally:
                if child.poll() is None:
                    child.kill()
    print(f"PASS {peer} initialize/register, fragmented UTF-8, coalesced events, update/show, shutdown")
    if full:
        print(f"PASS {peer} CRLF/version rejection, out-of-order startup error, oversized frame, UTF-16 edit and conflict recovery")


def main() -> None:
    values: dict[str, Path] = {}
    arguments = sys.argv[1:]
    full = "--full" in arguments
    if full:
        arguments.remove("--full")
    if len(arguments) % 2:
        raise SystemExit("usage: check.py [--full] --catalog PATH --peer EXECUTABLE [--docs PATH]")
    for key, value in zip(arguments[::2], arguments[1::2], strict=True):
        if key not in {"--catalog", "--peer", "--docs"} or key in values:
            raise SystemExit(f"invalid option: {key}")
        values[key] = Path(value)
    if "--catalog" not in values or "--peer" not in values:
        raise SystemExit("usage: check.py --catalog PATH --peer EXECUTABLE [--docs PATH]")
    try:
        run(values["--catalog"], values["--peer"], values.get("--docs"), full=full)
    except (ConformanceError, OSError, KeyError, ValueError, subprocess.TimeoutExpired) as error:
        raise SystemExit(f"FAIL {error}") from error


if __name__ == "__main__":
    main()
