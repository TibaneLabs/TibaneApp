"""Offline tests for the handoff inventory using only temporary fixtures."""

import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

if __package__:
    from . import libwallet_inventory as inventory
else:
    import libwallet_inventory as inventory


class NativeLibrariesTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.apk = self.root / "app.apk"
        self.inputs = self.root / "inputs"
        self.pins = {}
        self.entries = {}
        for abi, arch in inventory.ABIS.items():
            path = f"{abi}/liblibwallet-android-{arch}-v0.5.20.so"
            data = f"unstripped {arch}".encode()
            (self.inputs / abi).mkdir(parents=True)
            (self.inputs / path).write_bytes(data)
            self.entries[f"lib/{path}"] = data
            self.pins[f"liblibwallet-android-{arch}.so"] = inventory.digest(data)

    def measure(self):
        with ZipFile(self.apk, "w") as apk:
            for member, value in self.entries.items():
                apk.writestr(member, value)
        return inventory.android_libraries(self.apk, self.inputs, "llvm-strip", self.pins)

    def test_unmodified_entries_need_no_transform(self):
        with patch.object(inventory.subprocess, "check_output") as transform:
            result = self.measure()
            transform.assert_not_called()
        self.assertEqual(set(result), set(self.entries))
        for record in result.values():
            self.assertEqual(record["input_sha256"], record["apk_entry_sha256"])

    def test_stripped_entry_matches_reproduced_output(self):
        member = next(iter(self.entries))
        self.entries[member] = b"stripped"
        with patch.object(inventory.subprocess, "check_output", return_value=b"stripped") as transform:
            result = self.measure()
            transform.assert_called_once_with([
                "llvm-strip", "--strip-unneeded", "-o", "-", self.inputs / member[4:]
            ])
        self.assertEqual(result[member]["apk_entry_sha256"], inventory.digest(b"stripped"))

    def test_unexpected_transform_fails(self):
        self.entries[next(iter(self.entries))] = b"different"
        with patch.object(inventory.subprocess, "check_output", return_value=b"stripped"):
            with self.assertRaisesRegex(ValueError, "Packaged library mismatch"):
                self.measure()

    def test_missing_abi_fails(self):
        self.entries.popitem()
        with self.assertRaisesRegex(ValueError, "one libwallet library per ABI"):
            self.measure()

    def test_wrong_native_pin_fails_even_if_packaged_unchanged(self):
        self.pins["liblibwallet-android-arm.so"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "Native input mismatch"):
            self.measure()


class DependencyTest(unittest.TestCase):
    def test_resolved_package_and_locked_native_manifest_must_agree(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "ios").mkdir()
            (root / ".dart_tool").mkdir()
            for file in ("pubspec.lock", "ios/Podfile.lock"):
                (root / file).write_bytes((inventory.ROOT / file).read_bytes())
            config = {"packages": [{"name": "libwallet", "rootUri": "../mock/"}]}
            (root / ".dart_tool/package_config.json").write_text(json.dumps(config))
            package = root / "mock"
            package.mkdir()
            (package / "pubspec.yaml").write_text("version: 0.5.20\n")
            data = b'{"version":"0.5.20","assets":{}}'
            manifest = package / "native_checksums.json"
            manifest.write_bytes(data)
            with patch.object(inventory, "MANIFEST_SHA256", inventory.digest(data)):
                packages, resolved, _ = inventory.dependencies(root)
                self.assertEqual(resolved, package)
                self.assertEqual(packages["libwallet"]["sha256"], inventory.PUB_SHA256)
                manifest.write_bytes(b"{}")
                with self.assertRaisesRegex(ValueError, "native_checksums.json"):
                    inventory.dependencies(root)


if __name__ == "__main__":
    unittest.main()
