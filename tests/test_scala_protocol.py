#!/usr/bin/env python3
"""Protocol v1 wire conformance and edge-case tests for vedit-scala against protocol/v1.json."""

from __future__ import annotations

import json
import os
import selectors
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from time import monotonic
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
CATALOG = json.loads((ROOT / "protocol/v1.json").read_text(encoding="utf-8"))
OPERATIONS: dict[str, dict[str, Any]] = CATALOG["operations"]
ERRORS: dict[str, int] = CATALOG["errors"]
FRAME_LIMIT: int = CATALOG["limits"]["frameBytes"]
FIXTURES = ROOT / "tests/fixtures"
DEADLINE = 5.0


def peer_binary() -> Path:
    configured = os.environ.get("VEDIT_SCALA_PEER")
    path = Path(configured) if configured else ROOT / "dist/build/vedit-scala"
    if not path.is_file() or not os.access(path, os.X_OK):
        raise RuntimeError(f"Built vedit-scala executable not found at {path}; run 'bash build.sh peer' first")
    return path.resolve()


def encode_frame(message: dict[str, Any], *, crlf: bool = False) -> bytes:
    payload = json.dumps({"jsonrpc": "2.0", **message}, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return payload + (b"\r\n" if crlf else b"\n")


class ScalaPeerSession:
    """Bounded stdio harness validating every outgoing plugin request against protocol/v1.json."""

    def __init__(self, executable: Path, cwd: Path) -> None:
        self.child = subprocess.Popen(
            [str(executable)],
            cwd=str(cwd),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        self._buf = bytearray()

    def __enter__(self) -> "ScalaPeerSession":
        return self

    def __exit__(self, *_: object) -> None:
        if self.child.poll() is None:
            self.child.kill()
            self.child.wait(timeout=DEADLINE)
        for pipe in (self.child.stdin, self.child.stdout, self.child.stderr):
            if pipe is not None:
                pipe.close()

    def send_raw(self, payload: bytes) -> None:
        assert self.child.stdin is not None
        self.child.stdin.write(payload)
        self.child.stdin.flush()

    def send(self, message: dict[str, Any], *, crlf: bool = False) -> None:
        self.send_raw(encode_frame(message, crlf=crlf))

    def recv(self) -> dict[str, Any]:
        assert self.child.stdout is not None
        deadline = monotonic() + DEADLINE
        with selectors.DefaultSelector() as selector:
            selector.register(self.child.stdout, selectors.EVENT_READ)
            while b"\n" not in self._buf:
                remaining = deadline - monotonic()
                if remaining <= 0 or not selector.select(remaining):
                    stderr = self.child.stderr.read().decode("utf-8", errors="replace") if self.child.stderr else ""
                    raise TimeoutError(f"timed out waiting for peer frame; stderr={stderr!r}")
                chunk = os.read(self.child.stdout.fileno(), 8192)
                if not chunk:
                    raise EOFError("peer closed stdout")
                self._buf.extend(chunk)
                if b"\n" not in self._buf and len(self._buf) > FRAME_LIMIT:
                    raise AssertionError("peer emitted an oversized frame")
        raw, _, rest = self._buf.partition(b"\n")
        self._buf = rest
        if len(raw) > FRAME_LIMIT:
            raise AssertionError("peer emitted an oversized frame")
        message = json.loads(raw.decode("utf-8"))
        assert isinstance(message, dict)
        assert message.get("jsonrpc") == "2.0", f"invalid JSON-RPC envelope: {message}"
        return message

    def expect_request(self, phase: str) -> tuple[str, dict[str, Any], str | int]:
        msg = self.recv()
        method = msg.get("method")
        assert isinstance(method, str), f"expected plugin request, got {msg}"
        op = OPERATIONS[method]
        assert op["sender"] == "plugin" and op["kind"] == "request", f"{method} is not a plugin request"
        assert phase in op["phases"], f"{method} is not allowed in phase {phase}"
        req_id = msg.get("id")
        assert type(req_id) in (str, int) and req_id != "", f"invalid request ID: {req_id!r}"
        params = msg.get("params")
        assert isinstance(params, dict), f"expected object params: {msg}"
        return method, params, req_id

    def initialize(self, plugin_root: Path, init_id: str | int = "init-😀", *, fragment_utf8: bool = True) -> None:
        frame = encode_frame(
            {
                "id": init_id,
                "method": "initialize",
                "params": {"protocolVersion": 1, "pluginId": "scala", "pluginRoot": str(plugin_root)},
            }
        )
        if fragment_utf8 and isinstance(init_id, str) and "😀" in init_id:
            split = frame.index("😀".encode("utf-8")) + 1
            self.send_raw(frame[:split])
            self.send_raw(frame[split:])
        else:
            self.send_raw(frame)

        commands: dict[str, str] = {}
        while len(commands) < 2:
            method, params, req_id = self.expect_request("starting")
            assert method == "command.register", f"unexpected startup method: {method}"
            cmd_id = params["id"]
            assert cmd_id not in commands, f"duplicate command registration: {cmd_id}"
            commands[cmd_id] = params["title"]
            self.send({"id": req_id, "result": None})
        assert commands == {"run": "&Run Scala Project", "stop": "&Stop Scala Run"}, commands
        reply = self.recv()
        assert reply == {"jsonrpc": "2.0", "id": init_id, "result": {"protocolVersion": 1}}, reply

    def shutdown(self, shutdown_id: str | int = 9_007_199_254_740_991) -> None:
        self.send({"id": shutdown_id, "method": "shutdown", "params": {}})
        reply = self.recv()
        assert reply == {"jsonrpc": "2.0", "id": shutdown_id, "result": None}, reply
        assert self.child.wait(timeout=DEADLINE) == 0


def make_stub_plugin_root(base: Path, *, with_tools: bool = True) -> Path:
    root = base / "scala-plugin"
    (root / "bin").mkdir(parents=True)
    if with_tools:
        for tool in ("sbt", "scala-cli"):
            path = root / "bin" / tool
            path.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            path.chmod(0o755)
    return root


class ScalaProtocolConformanceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.executable = peer_binary()
        self.tmp = Path(tempfile.mkdtemp(prefix="vedit-scala-py-"))
        self.addCleanup(lambda: shutil.rmtree(self.tmp, ignore_errors=True))

    def test_fragmented_utf8_init_coalesced_events_unknown_request_and_max_id_shutdown(self) -> None:
        plugin_root = make_stub_plugin_root(self.tmp)
        with ScalaPeerSession(self.executable, plugin_root) as peer:
            peer.initialize(plugin_root, init_id="init-😀", fragment_utf8=True)

            # Coalesced initial context events + forward-compatible unknown notification + unknown command.
            peer.send_raw(
                encode_frame({"method": "editor.projectChanged", "params": {"projectRoot": None}})
                + encode_frame({"method": "editor.activeChanged", "params": {"path": None}})
                + encode_frame({"method": "future.notification", "params": {"extra": True}})
                + encode_frame({"method": "command.invoked", "params": {"id": "nonexistent"}})
                + encode_frame({"id": "unknown-req", "method": "host.unknown", "params": {}})
            )
            err = peer.recv()
            self.assertEqual(err["id"], "unknown-req")
            self.assertEqual(err["error"]["code"], ERRORS["methodNotFound"])

            # Shutdown with max safe JS integer ID.
            peer.shutdown(9_007_199_254_740_991)

    def test_rejects_invalid_initialize_params_and_duplicate_initialize(self) -> None:
        plugin_root = make_stub_plugin_root(self.tmp)
        with ScalaPeerSession(self.executable, plugin_root) as peer:
            # Wrong protocol version over CRLF.
            peer.send(
                {
                    "id": 1,
                    "method": "initialize",
                    "params": {"protocolVersion": 2, "pluginId": "scala", "pluginRoot": str(plugin_root)},
                },
                crlf=True,
            )
            reply = peer.recv()
            self.assertEqual(reply["id"], 1)
            self.assertEqual(reply["error"]["code"], ERRORS["invalidParams"])

            # Relative pluginRoot must also be rejected.
            peer.send(
                {
                    "id": 2,
                    "method": "initialize",
                    "params": {"protocolVersion": 1, "pluginId": "scala", "pluginRoot": "relative/path"},
                }
            )
            reply2 = peer.recv()
            self.assertEqual(reply2["id"], 2)
            self.assertEqual(reply2["error"]["code"], ERRORS["invalidParams"])

            # Valid initialization still succeeds, and a second initialize is rejected.
            peer.initialize(plugin_root, init_id="ok-init", fragment_utf8=False)
            peer.send(
                {
                    "id": "dup-init",
                    "method": "initialize",
                    "params": {"protocolVersion": 1, "pluginId": "scala", "pluginRoot": str(plugin_root)},
                }
            )
            dup_reply = peer.recv()
            self.assertEqual(dup_reply["id"], "dup-init")
            self.assertEqual(dup_reply["error"]["code"], ERRORS["invalidParams"])
            peer.shutdown("done")

    def test_startup_command_registration_failure_propagates_to_initialize(self) -> None:
        plugin_root = make_stub_plugin_root(self.tmp)
        with ScalaPeerSession(self.executable, plugin_root) as peer:
            peer.send(
                {
                    "id": "init-fail",
                    "method": "initialize",
                    "params": {"protocolVersion": 1, "pluginId": "scala", "pluginRoot": str(plugin_root)},
                }
            )
            method, params, req_id = peer.expect_request("starting")
            self.assertEqual(method, "command.register")
            self.assertEqual(params["id"], "run")
            peer.send({"id": req_id, "error": {"code": ERRORS["conflict"], "message": "duplicate"}})
            reply = peer.recv()
            self.assertEqual(reply["id"], "init-fail")
            self.assertEqual(reply["error"]["code"], ERRORS["internalError"])
            peer.shutdown("bye")

    def test_rejects_oversized_frame_and_exits_cleanly_on_eof(self) -> None:
        plugin_root = make_stub_plugin_root(self.tmp)
        with ScalaPeerSession(self.executable, plugin_root) as peer:
            peer.send_raw(b" " * (FRAME_LIMIT + 1) + b"\n")
            self.assertNotEqual(peer.child.wait(timeout=DEADLINE), 0)

        with ScalaPeerSession(self.executable, plugin_root) as peer:
            assert peer.child.stdin is not None
            peer.child.stdin.close()
            self.assertEqual(peer.child.wait(timeout=DEADLINE), 0)

    def test_unknown_project_missing_payload_and_concurrent_run_guards(self) -> None:
        # Missing bin/sbt & bin/scala-cli reports actionable install diagnostic.
        bare_root = make_stub_plugin_root(self.tmp / "bare", with_tools=False)
        empty_proj = self.tmp / "empty-proj"
        empty_proj.mkdir()
        (empty_proj / "target").mkdir()
        (empty_proj / "target" / "Ignored.scala").write_text("object Ignored\n", encoding="utf-8")
        (empty_proj / ".hidden.scala").write_text("object Hidden\n", encoding="utf-8")

        with ScalaPeerSession(self.executable, bare_root) as peer:
            peer.initialize(bare_root, init_id=10, fragment_utf8=False)

            # Empty project (only hidden/target .scala files) -> Unknown project diagnostic.
            peer.send({"method": "command.invoked", "params": {"id": "run"}})
            method, _, req_id = peer.expect_request("active")
            self.assertEqual(method, "editor.context")
            peer.send({"id": req_id, "result": {"projectRoot": str(empty_proj), "activePath": None}})
            method, params, req_id = peer.expect_request("active")
            self.assertEqual(method, "output.append")
            self.assertIn("No Scala project here", params["text"])
            peer.send({"id": req_id, "result": None})

            # Adding project.scala triggers scala-cli detection, which reports missing payload executable.
            (empty_proj / "project.scala").write_text("//> using scala 2.13.18\n", encoding="utf-8")
            peer.send({"method": "command.invoked", "params": {"id": "run"}})
            method, _, req_id = peer.expect_request("active")
            self.assertEqual(method, "editor.context")
            peer.send({"id": req_id, "result": {"projectRoot": str(empty_proj), "activePath": None}})
            method, params, req_id = peer.expect_request("active")
            self.assertEqual(method, "output.append")
            self.assertIn("Install the Scala plugin with its offline payload", params["text"])
            peer.send({"id": req_id, "result": None})
            peer.shutdown(11)

    def test_cancel_during_preparing_and_ambiguous_profile_conflict(self) -> None:
        plugin_root = make_stub_plugin_root(self.tmp)
        project = self.tmp / "ambiguous-sbt"
        project.mkdir()
        (project / "build.sbt").write_text(
            'libraryDependencies += "org.example.neutral" %% "neutral-core" % "1.0.0"\n',
            encoding="utf-8",
        )

        # Build two matching profiles (neutral-hdl and a cloned second-hdl with same markers).
        second = self.tmp / "second-hdl"
        shutil.copytree(FIXTURES / "neutral-hdl", second)
        second_desc = second / "metadata/lang-profile.json"
        desc_obj = json.loads(second_desc.read_text(encoding="utf-8"))
        desc_obj["id"] = "second-hdl"
        second_desc.write_text(json.dumps(desc_obj), encoding="utf-8")

        neutral_root = (FIXTURES / "neutral-hdl").resolve()
        neutral_desc = neutral_root / "metadata/lang-profile.json"

        with ScalaPeerSession(self.executable, plugin_root) as peer:
            peer.initialize(plugin_root, init_id="p1", fragment_utf8=False)

            # Stop arriving while Preparing (before editor.context replies) cancels before tool.run.
            peer.send({"method": "command.invoked", "params": {"id": "run"}})
            method, _, ctx_id = peer.expect_request("active")
            self.assertEqual(method, "editor.context")
            peer.send({"method": "command.invoked", "params": {"id": "run"}})  # concurrent run rejected
            method, params, out_id = peer.expect_request("active")
            self.assertEqual(method, "output.append")
            self.assertIn("already active", params["text"])
            peer.send({"id": out_id, "result": None})
            peer.send({"method": "command.invoked", "params": {"id": "stop"}})
            peer.send({"id": ctx_id, "result": {"projectRoot": str(project), "activePath": None}})
            method, params, out_id = peer.expect_request("active")
            self.assertEqual(method, "output.append")
            self.assertIn("Scala run cancelled.", params["text"])
            peer.send({"id": out_id, "result": None})

            # Ambiguous profile detection asks user to disambiguate with .vedit-scala-profile.
            peer.send({"method": "command.invoked", "params": {"id": "run"}})
            method, _, ctx_id = peer.expect_request("active")
            self.assertEqual(method, "editor.context")
            peer.send({"id": ctx_id, "result": {"projectRoot": str(project), "activePath": None}})
            method, params, res_id = peer.expect_request("active")
            self.assertEqual(method, "resource.list")
            self.assertEqual(params, {"key": "scala.profile"})
            peer.send(
                {
                    "id": res_id,
                    "result": {
                        "resources": [
                            {"pluginId": "second-hdl", "pluginRoot": str(second), "path": str(second_desc)},
                            {"pluginId": "neutral-hdl", "pluginRoot": str(neutral_root), "path": str(neutral_desc)},
                        ]
                    },
                }
            )
            method, params, out_id = peer.expect_request("active")
            self.assertEqual(method, "output.append")
            self.assertIn("Multiple offline profiles match: neutral-hdl second-hdl.", params["text"])
            peer.send({"id": out_id, "result": None})

            # Invalid .vedit-scala-profile content is rejected cleanly.
            (project / ".vedit-scala-profile").write_text("INVALID PROFILE!!\n", encoding="utf-8")
            peer.send({"method": "command.invoked", "params": {"id": "run"}})
            method, _, ctx_id = peer.expect_request("active")
            peer.send({"id": ctx_id, "result": {"projectRoot": str(project), "activePath": None}})
            method, _, res_id = peer.expect_request("active")
            peer.send({"id": res_id, "result": {"resources": []}})
            method, params, out_id = peer.expect_request("active")
            self.assertEqual(method, "output.append")
            self.assertIn(".vedit-scala-profile must contain one provider ID.", params["text"])
            peer.send({"id": out_id, "result": None})

            peer.shutdown("p2")


if __name__ == "__main__":
    unittest.main()
