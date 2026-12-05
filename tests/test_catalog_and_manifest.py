#!/usr/bin/env python3
"""Self-tests for protocol/v1.json, docs sync, Schema 2 manifests, and toolchain pins."""

from __future__ import annotations

import json
import os
import re
import stat
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import check as conformance  # noqa: E402

ID_RE = re.compile(r"\A[a-z0-9][a-z0-9_-]{0,127}\Z")
VERSION_RE = re.compile(r"\A(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\Z")
SHA256_RE = re.compile(r"\A[0-9a-f]{64}\Z")


def valid_package_path(path: str) -> bool:
    if not path or len(path.encode("utf-8")) > 4095 or "\\" in path:
        return False
    for part in path.split("/"):
        if not part or part in (".", "..") or len(part.encode("utf-8")) > 255:
            return False
        if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in part):
            return False
    return True


def resolve_regular_inside(root: Path, relative: str) -> Path:
    if not valid_package_path(relative):
        raise AssertionError(f"invalid package-relative path: {relative!r}")
    target = (root / relative).resolve(strict=True)
    target.relative_to(root)
    if not target.is_file():
        raise AssertionError(f"path is not a regular file: {relative!r}")
    return target


def collect_contributions(root: Path, obj: object, prefix: str = "") -> dict[str, Path]:
    if not isinstance(obj, dict):
        raise AssertionError("contributions must be a JSON object")
    found: dict[str, Path] = {}
    for key, value in obj.items():
        if not isinstance(key, str) or not key or "." in key or any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in key):
            raise AssertionError(f"invalid contribution key component: {key!r}")
        full = f"{prefix}.{key}" if prefix else key
        if len(full.encode("utf-8")) > 1024:
            raise AssertionError(f"contribution key exceeds 1024 UTF-8 bytes: {full}")
        if isinstance(value, dict):
            found.update(collect_contributions(root, value, full))
        elif isinstance(value, str):
            found[full] = resolve_regular_inside(root, value)
        else:
            raise AssertionError(f"contribution {full} must map to a package-relative path")
    return found


def assert_schema2_manifest(
    tc: unittest.TestCase,
    manifest_path: Path,
    package_root: Path,
    *,
    require_entrypoint_on_disk: bool,
) -> dict[str, object]:
    tc.assertTrue(manifest_path.is_file() and not manifest_path.is_symlink())
    raw = manifest_path.read_bytes()
    tc.assertLessEqual(len(raw), 65536)
    data = json.loads(raw.decode("utf-8"))
    tc.assertIsInstance(data, dict)

    # Retired native plugin manifest fields must not be present.
    tc.assertNotIn("library", data)
    tc.assertNotIn("abi", data)

    tc.assertEqual(data.get("schema"), 2)
    plugin_id = data.get("id")
    tc.assertIsInstance(plugin_id, str)
    tc.assertRegex(plugin_id, ID_RE)

    name = data.get("name")
    tc.assertIsInstance(name, str)
    tc.assertTrue(name.strip())
    tc.assertNotIn("\x00", name)

    version = data.get("version")
    tc.assertIsInstance(version, str)
    tc.assertRegex(version, VERSION_RE)

    tc.assertEqual(data.get("target"), "linux-x86_64")
    tc.assertEqual(data.get("runtime"), "vedit-linux-x86_64-v1")

    dependencies = data.get("dependencies")
    tc.assertIsInstance(dependencies, list)
    tc.assertLessEqual(len(dependencies), 128)
    seen: set[str] = set()
    for dep in dependencies:
        tc.assertIsInstance(dep, dict)
        dep_id = dep.get("id")
        dep_ver = dep.get("version")
        tc.assertIsInstance(dep_id, str)
        tc.assertIsInstance(dep_ver, str)
        tc.assertRegex(dep_id, ID_RE)
        tc.assertRegex(dep_ver, VERSION_RE)
        tc.assertNotEqual(dep_id, plugin_id)
        tc.assertNotIn(dep_id, seen)
        seen.add(dep_id)

    entrypoint = data.get("entrypoint")
    contributions: dict[str, Path] = {}
    if "contributions" in data:
        contributions = collect_contributions(package_root, data["contributions"])

    tc.assertTrue(
        bool(entrypoint) or bool(contributions),
        "manifest must declare entrypoint or at least one contributed file",
    )

    if entrypoint is not None:
        tc.assertIsInstance(entrypoint, str)
        tc.assertTrue(valid_package_path(entrypoint), f"invalid entrypoint path: {entrypoint!r}")
        if require_entrypoint_on_disk:
            exe = resolve_regular_inside(package_root, entrypoint)
            info = os.stat(exe)
            tc.assertTrue(stat.S_ISREG(info.st_mode))
            tc.assertTrue(os.access(exe, os.X_OK), f"entrypoint is not executable: {exe}")
            tc.assertEqual(info.st_mode & (stat.S_ISUID | stat.S_ISGID), 0)

    return data


def parse_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        key, sep, raw = stripped.partition("=")
        if not sep:
            continue
        # Strip inline comment outside quotes, then outer quotes.
        raw = raw.strip()
        if raw.startswith('"'):
            end = raw.find('"', 1)
            raw = raw[1:end] if end != -1 else raw[1:]
        else:
            raw = raw.split("#", 1)[0].strip()
        values[key.strip()] = raw
    return values


class ProtocolCatalogTests(unittest.TestCase):
    def test_catalog_invariants_and_docs_sync(self) -> None:
        catalog = json.loads((ROOT / "protocol/v1.json").read_text(encoding="utf-8"))
        self.assertEqual(catalog["protocolVersion"], 1)
        self.assertEqual(catalog["jsonrpc"], "2.0")
        self.assertEqual(catalog["limits"]["frameBytes"], 1_048_576)
        self.assertEqual(
            catalog["errors"],
            {
                "parseError": -32700,
                "invalidRequest": -32600,
                "methodNotFound": -32601,
                "invalidParams": -32602,
                "internalError": -32603,
                "unavailable": -32001,
                "conflict": -32002,
                "notFound": -32003,
                "wrongPhase": -32004,
                "limitExceeded": -32005,
            },
        )
        conformance.check_docs(ROOT / "docs/PLUGIN_PROTOCOL.md", catalog["operations"])


class ManifestSchema2Tests(unittest.TestCase):
    def test_scala_manifest_and_compiled_peer(self) -> None:
        plugin_root = (ROOT / "plugin").resolve(strict=True)
        data = assert_schema2_manifest(
            self,
            plugin_root / "plugin.json",
            plugin_root,
            require_entrypoint_on_disk=False,
        )
        self.assertEqual(data["id"], "scala")
        self.assertEqual(data["entrypoint"], "bin/vedit-scala")
        self.assertEqual(data["dependencies"], [])

        # Verify static package assets required for staging exist.
        for rel in (
            "NOTICE.txt",
            "licenses/Apache-2.0.txt",
            "example/build.sbt",
            "example/project/build.properties",
            "example/src/main/scala/Hello.scala",
            "scripts/run-tool.sh",
            "scripts/java.sh",
            "scripts/build-sbt-extension.sh",
            "scripts/prewarm.sh",
        ):
            self.assertTrue((plugin_root / rel).is_file(), f"missing plugin asset: {rel}")

        # Verify compiled binaries if already built (e.g., via test.sh or build.sh peer).
        peer_env = os.environ.get("VEDIT_SCALA_PEER")
        peer_path = Path(peer_env) if peer_env else ROOT / "dist/build/vedit-scala"
        if peer_path.exists():
            info = os.stat(peer_path)
            self.assertTrue(stat.S_ISREG(info.st_mode))
            self.assertTrue(os.access(peer_path, os.X_OK))
            self.assertEqual(info.st_mode & (stat.S_ISUID | stat.S_ISGID), 0)
            self.assertEqual(peer_path.read_bytes()[:4], b"\x7fELF")

    def test_neutral_hdl_fixture_manifest(self) -> None:
        fixture_root = (ROOT / "tests/fixtures/neutral-hdl").resolve(strict=True)
        scala_manifest = json.loads((ROOT / "plugin/plugin.json").read_text(encoding="utf-8"))
        data = assert_schema2_manifest(
            self,
            fixture_root / "plugin.json",
            fixture_root,
            require_entrypoint_on_disk=True,
        )
        self.assertEqual(data["id"], "neutral-hdl")
        self.assertEqual(data["dependencies"], [{"id": "scala", "version": scala_manifest["version"]}])
        self.assertIn("contributions", data)

    def test_versions_env_pins_and_checksums(self) -> None:
        pins = parse_env_file(ROOT / "scripts/versions.env")
        for key in ("SCALA_JDK_SHA256", "SCALA_CLI_SHA256", "SBT_SHA256", "CS_SHA256"):
            self.assertIn(key, pins)
            self.assertRegex(pins[key], SHA256_RE, f"{key} must be a 64-char lowercase hex sha256")
        for key in ("SCALA_JDK_URL", "SCALA_CLI_URL", "SBT_URL", "CS_URL"):
            self.assertTrue(pins.get(key, "").startswith("https://"), f"{key} must use https://")
        for key in (
            "METALS_COORD",
            "BLOOP_COORD",
            "MTAGS_MAIN_COORD",
            "MTAGS_LEGACY_COORD",
            "SCALA_MAIN_VERSION",
            "SCALA_LEGACY_VERSION",
        ):
            self.assertTrue(pins.get(key), f"missing pin {key}")


if __name__ == "__main__":
    unittest.main()
