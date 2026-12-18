#!/usr/bin/env python3
"""Focused unit tests for the Phase 2 IPA pipeline helpers and verifier checks."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import shutil
import struct
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "scripts"))
import ipa_common as common  # noqa: E402

VERIFY_PATH = REPO_ROOT / "scripts" / "verify-artifacts.py"
_spec = importlib.util.spec_from_file_location("verify_artifacts", VERIFY_PATH)
verify_artifacts = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(verify_artifacts)

CPU_X86_64 = 0x01000007
CPU_ARM64 = 0x0100000C
MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
MH_EXECUTE = 2


class EntitlementsTypedEqualityTest(unittest.TestCase):
    def test_bool_vs_int_rejected(self):
        self.assertFalse(common.entitlements_equal({"flag": True}, {"flag": 1}))
        self.assertFalse(common.entitlements_equal({"flag": False}, {"flag": 0}))
        self.assertTrue(common.entitlements_equal({"flag": True}, {"flag": True}))
        diff = common.describe_entitlement_diff({"flag": True}, {"flag": 1})
        self.assertIn("changed key flag", diff)

    def test_nested_dict_bool_vs_int_rejected(self):
        left = {"com.apple.developer.nested": {"enabled": True, "items": [1, 2]}}
        right = {"com.apple.developer.nested": {"enabled": 1, "items": [1, 2]}}
        self.assertFalse(common.entitlements_equal(left, right))
        self.assertIn("changed key com.apple.developer.nested",
                      common.describe_entitlement_diff(left, right))

    def test_nested_list_bool_vs_int_rejected(self):
        left = {"list": [True, {"inner": False}, 3]}
        right = {"list": [1, {"inner": 0}, 3]}
        self.assertFalse(common.entitlements_equal(left, right))
        self.assertFalse(common.entitlements_equal(left, {"list": [True, {"inner": False}, 3.0]}))
        self.assertTrue(common.entitlements_equal(left, {"list": [True, {"inner": False}, 3]}))

    def test_equal_nested_and_key_order(self):
        left = {"a": [1, True, {"b": "x"}], "c": {"d": False}, "e": b"raw"}
        right = {"e": b"raw", "c": {"d": False}, "a": [1, True, {"b": "x"}]}
        self.assertTrue(common.entitlements_equal(left, right))
        self.assertEqual(common.describe_entitlement_diff(left, right), "")

    def test_structure_mismatches_rejected(self):
        self.assertFalse(common.entitlements_equal({"x": [1, 2]}, {"x": [1, 2, 3]}))
        self.assertFalse(common.entitlements_equal({"x": {"a": 1}}, {"x": {"a": 1, "b": 2}}))
        self.assertFalse(common.entitlements_equal({"x": 1}, {"x": 1.0}))
        self.assertFalse(common.entitlements_equal({"x": {}}, {"y": {}}))


class PathValidationTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="nosocials-test-paths-"))
        self.addCleanup(shutil.rmtree, self.root, True)

    def test_workdir_inside_nonexistent_ipas_rejected_without_creating(self):
        ipas_dir = self.root / "ipas"
        work_dir = ipas_dir / "nested" / "work"
        with self.assertRaises(common.PipelineError):
            common.validate_work_dir_path(work_dir, ipas_dir=ipas_dir)
        self.assertFalse(ipas_dir.exists())
        self.assertFalse(work_dir.exists())

    def test_workdir_equal_ipas_rejected(self):
        ipas_dir = self.root / "ipas"
        ipas_dir.mkdir()
        marker = ipas_dir / "keep.txt"
        marker.write_text("private")
        with self.assertRaises(common.PipelineError):
            common.validate_work_dir_path(ipas_dir, ipas_dir=ipas_dir)
        self.assertEqual(marker.read_text(), "private")

    def test_workdir_symlink_into_ipas_rejected_without_creating(self):
        ipas_dir = self.root / "ipas"
        ipas_dir.mkdir()
        link = self.root / "link-to-ipas"
        link.symlink_to(ipas_dir, target_is_directory=True)
        work_dir = link / "work"
        with self.assertRaises(common.PipelineError):
            common.validate_work_dir_path(work_dir, ipas_dir=ipas_dir)
        self.assertFalse((ipas_dir / "work").exists())

    def test_workdir_outside_ipas_allowed(self):
        ipas_dir = self.root / "ipas"
        work_dir = self.root / "work"
        resolved = common.validate_work_dir_path(work_dir, ipas_dir=ipas_dir)
        self.assertEqual(resolved, work_dir.resolve(strict=False))

    def test_output_equal_or_inside_workdir_rejected(self):
        work_dir = self.root / "work"
        with self.assertRaises(common.PipelineError):
            common.validate_output_not_in_work_dir(work_dir, work_dir)
        with self.assertRaises(common.PipelineError):
            common.validate_output_not_in_work_dir(work_dir / "out.ipa", work_dir)
        with self.assertRaises(common.PipelineError):
            common.validate_output_not_in_work_dir(work_dir / "sub" / "out.ipa", work_dir)
        common.validate_output_not_in_work_dir(self.root / "out.ipa", work_dir)
        common.validate_output_not_in_work_dir(self.root / "work2" / "out.ipa", work_dir)

    def test_output_inside_symlinked_workdir_rejected(self):
        work_dir = self.root / "work"
        work_dir.mkdir()
        link = self.root / "work-link"
        link.symlink_to(work_dir, target_is_directory=True)
        with self.assertRaises(common.PipelineError):
            common.validate_output_not_in_work_dir(link / "out.ipa", work_dir)

    def test_remove_builder_dir_refuses_ipas_and_checks_removal(self):
        ipas_dir = self.root / "ipas"
        ipas_dir.mkdir()
        marker = ipas_dir / "keep.txt"
        marker.write_text("private")
        with self.assertRaises(common.PipelineError):
            common.remove_builder_dir(ipas_dir, ipas_dir=ipas_dir)
        self.assertTrue(marker.exists())

        work_dir = self.root / "work"
        work_dir.mkdir()
        private = work_dir / "private.bin"
        private.write_bytes(b"secret")
        common.remove_builder_dir(work_dir, ipas_dir=ipas_dir)
        self.assertFalse(work_dir.exists())

        file_path = self.root / "not-a-dir"
        file_path.write_text("x")
        with self.assertRaises(common.PipelineError):
            common.remove_builder_dir(file_path, ipas_dir=ipas_dir)
        self.assertTrue(file_path.exists())

        target = self.root / "target-dir"
        target.mkdir()
        target_marker = target / "keep.txt"
        target_marker.write_text("keep")
        link = self.root / "linked-work"
        link.symlink_to(target, target_is_directory=True)
        with self.assertRaises(common.PipelineError):
            common.remove_builder_dir(link, ipas_dir=ipas_dir)
        self.assertTrue(target_marker.exists())

    def test_remove_builder_dir_reports_cleanup_failures(self):
        ipas_dir = self.root / "ipas"
        work_dir = self.root / "work"
        work_dir.mkdir()
        with mock.patch.object(common.shutil, "rmtree", side_effect=OSError("boom")):
            with self.assertRaises(common.PipelineError) as ctx:
                common.remove_builder_dir(work_dir, ipas_dir=ipas_dir)
        self.assertIn(str(work_dir.resolve()), str(ctx.exception))
        self.assertTrue(work_dir.exists())
        with mock.patch.object(common.shutil, "rmtree", return_value=None):
            with self.assertRaises(common.PipelineError) as ctx2:
                common.remove_builder_dir(work_dir, ipas_dir=ipas_dir)
        self.assertIn("still exists after cleanup", str(ctx2.exception))
        self.assertIn(str(work_dir.resolve()), str(ctx2.exception))
        self.assertTrue(work_dir.exists())


class PinnedBundlePlistTest(unittest.TestCase):
    def test_valid_plists_pass_for_both_apps(self):
        ig = {
            "CFBundleIdentifier": "com.burbn.instagram",
            "CFBundleShortVersionString": "459.1.0",
            "CFBundleExecutable": "Instagram",
            "Extra": "allowed",
        }
        tt = {
            "CFBundleIdentifier": "com.zhiliaoapp.musically",
            "CFBundleShortVersionString": "48.2.0",
            "CFBundleExecutable": "TikTok",
        }
        common.validate_bundle_plist(ig, common.APP_CONFIGS["instagram"])
        common.validate_bundle_plist(tt, common.APP_CONFIGS["tiktok"])

    def test_wrong_bundle_id_version_executable_rejected(self):
        cfg = common.APP_CONFIGS["instagram"]
        base = {
            "CFBundleIdentifier": "com.burbn.instagram",
            "CFBundleShortVersionString": "459.1.0",
            "CFBundleExecutable": "Instagram",
        }
        for key, bad_value in (
            ("CFBundleIdentifier", "com.example.wrong"),
            ("CFBundleShortVersionString", "460.0.0"),
            ("CFBundleExecutable", "WrongName"),
        ):
            bad = dict(base)
            bad[key] = bad_value
            with self.subTest(key=key):
                with self.assertRaises(common.PipelineError):
                    common.validate_bundle_plist(bad, cfg, "Payload/Instagram.app/Info.plist")

    def test_missing_fields_and_non_dict_rejected(self):
        cfg = common.APP_CONFIGS["tiktok"]
        with self.assertRaises(common.PipelineError):
            common.validate_bundle_plist([], cfg)
        with self.assertRaises(common.PipelineError):
            common.validate_bundle_plist({"CFBundleIdentifier": cfg["bundle_id"]}, cfg)


class ZipModeCheckTest(unittest.TestCase):
    def test_mode_helper_exact_regular_0755(self):
        self.assertTrue(common.zip_mode_is_regular_0755(0o100755, 3))
        for mode in (0o100700, 0o100600, 0o100644, 0o100775, 0o40755, 0o120755, 0o0):
            with self.subTest(mode=oct(mode)):
                self.assertFalse(common.zip_mode_is_regular_0755(mode, 3))
        self.assertFalse(common.zip_mode_is_regular_0755(0o100755, 0))
        self.assertFalse(common.zip_mode_is_regular_0755(0o100755, 2))

    def test_zipinfo_wrapper(self):
        zi = zipfile.ZipInfo("entry", (2024, 1, 1, 0, 0, 0))
        zi.create_system = 3
        zi.external_attr = 0o100755 << 16
        self.assertTrue(common.zip_entry_is_regular_0755(zi))
        for bad_mode in (0o100700, 0o100600, 0o40755, 0o120755):
            zi.external_attr = bad_mode << 16
            self.assertFalse(common.zip_entry_is_regular_0755(zi))
        zi.external_attr = 0o100755 << 16
        zi.create_system = 0
        self.assertFalse(common.zip_entry_is_regular_0755(zi))

    def test_verifier_mode_checker_rejects_0700_and_0600(self):
        v = verify_artifacts.Verifier()
        buf = io.StringIO()
        good = zipfile.ZipInfo("good", (2024, 1, 1, 0, 0, 0))
        good.create_system = 3
        good.external_attr = 0o100755 << 16
        with contextlib.redirect_stdout(buf):
            verify_artifacts._check_regular_0755_entry(good, "test", v)
        self.assertEqual((v.passed, v.failed), (1, 0))

        for bad_mode in (0o100700, 0o100600, 0o40755):
            v2 = verify_artifacts.Verifier()
            bad = zipfile.ZipInfo("bad", (2024, 1, 1, 0, 0, 0))
            bad.create_system = 3
            bad.external_attr = bad_mode << 16
            with contextlib.redirect_stdout(io.StringIO()):
                verify_artifacts._check_regular_0755_entry(bad, "test", v2)
            with self.subTest(mode=oct(bad_mode)):
                self.assertEqual(v2.failed, 1)
                self.assertEqual(v2.passed, 0)

    def test_verifier_pinned_plist_checks(self):
        cfg = common.APP_CONFIGS["instagram"]
        good = {
            "CFBundleIdentifier": "com.burbn.instagram",
            "CFBundleShortVersionString": "459.1.0",
            "CFBundleExecutable": "Instagram",
        }
        v = verify_artifacts.Verifier()
        with contextlib.redirect_stdout(io.StringIO()):
            verify_artifacts._verify_plist_pinned(good, cfg, "output", v)
        self.assertEqual((v.passed, v.failed), (3, 0))

        bad = dict(good)
        bad["CFBundleShortVersionString"] = "460.0.0"
        bad["CFBundleExecutable"] = "Wrong"
        v2 = verify_artifacts.Verifier()
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            verify_artifacts._verify_plist_pinned(bad, cfg, "output", v2)
        self.assertEqual(v2.passed, 1)
        self.assertEqual(v2.failed, 2)
        self.assertIn("FAIL: output CFBundleShortVersionString", out.getvalue())
        self.assertIn("FAIL: output CFBundleExecutable", out.getvalue())


class MachOParsingTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="nosocials-test-macho-"))
        self.addCleanup(shutil.rmtree, self.root, True)

    @staticmethod
    def _segment_text_cmd() -> bytes:
        return struct.pack(
            "<II16sQQQQIIII",
            0x19,
            72,
            b"__TEXT".ljust(16, b"\x00"),
            0x100000000,
            0x4000,
            0,
            0x4000,
            7,
            5,
            0,
            0,
        )

    @staticmethod
    def _encryption_cmd() -> bytes:
        return struct.pack("<IIIIII", 0x2C, 24, 0, 0, 0, 0)

    @staticmethod
    def _load_dylib_cmd(name: str) -> bytes:
        raw = name.encode("utf-8") + b"\x00"
        pad = (-(24 + len(raw))) % 8
        cmdsize = 24 + len(raw) + pad
        return struct.pack("<IIIIII", 0x0C, cmdsize, 24, 2, 0, 0) + raw + b"\x00" * pad

    @classmethod
    def _macho_with_commands(cls, cpu: int, cmds: list[bytes], filetype: int = MH_EXECUTE) -> bytes:
        joined = b"".join(cmds)
        header = struct.pack(
            "<IIIIIIII", MH_MAGIC_64, cpu, 0, filetype, len(cmds), len(joined), 0, 0
        )
        return header + joined

    @classmethod
    def _minimal_lief_executable(cls, cpu: int) -> bytes:
        cmds = cls._segment_text_cmd() + cls._encryption_cmd()
        data = bytearray(0x4000)
        data[:32] = struct.pack(
            "<IIIIIIII", MH_MAGIC_64, cpu, 0, MH_EXECUTE, 2, len(cmds), 0, 0
        )
        data[32:32 + len(cmds)] = cmds
        return bytes(data)

    @staticmethod
    def _build_fat(arch_entries, slice_blobs, total_size: int) -> bytes:
        buf = bytearray(total_size)
        buf[:8] = struct.pack(">II", FAT_MAGIC, len(arch_entries))
        for index, (cpu, subtype, offset, size) in enumerate(arch_entries):
            start = 8 + index * 20
            buf[start:start + 20] = struct.pack(">iiIII", cpu, subtype, offset, size, 12)
        for offset, data in slice_blobs:
            if offset + len(data) <= len(buf):
                buf[offset:offset + len(data)] = data
        return bytes(buf)

    @classmethod
    def _valid_fat(cls, slices) -> bytes:
        cursor = 0x1000
        arch_entries = []
        blobs = []
        for cpu, subtype, data in slices:
            arch_entries.append((cpu, subtype, cursor, len(data)))
            blobs.append((cursor, data))
            cursor = (cursor + len(data) + 0xFFF) & ~0xFFF
        return cls._build_fat(arch_entries, blobs, max(cursor, 0x1000))

    def _write(self, name: str, data: bytes) -> Path:
        path = self.root / name
        path.write_bytes(data)
        return path

    def test_parse_selects_arm64_slice_after_x86(self):
        x86 = self._macho_with_commands(CPU_X86_64, [self._load_dylib_cmd("@x86.dylib")])
        arm64 = self._macho_with_commands(CPU_ARM64, [self._load_dylib_cmd("@arm64.dylib")])
        path = self._write("fat.bin", self._valid_fat([
            (CPU_X86_64, 3, x86),
            (CPU_ARM64, 0, arm64),
        ]))
        info = common.parse_macho(path)
        self.assertEqual(info["cputype"], CPU_ARM64)
        self.assertEqual(info["load_dylibs"], ["@arm64.dylib"])
        self.assertNotIn("@x86.dylib", [name for _cmd, name in info["dylib_loads"]])

    def test_fat_rejects_arch_size_zero_or_eight(self):
        for bad_size in (0, 8):
            with self.subTest(size=bad_size):
                data = self._build_fat([(CPU_ARM64, 0, 0x1000, bad_size)], [], 0x2000)
                path = self._write(f"bad-size-{bad_size}.bin", data)
                with self.assertRaises(common.MachOError):
                    common.parse_macho(path)

    def test_fat_rejects_load_commands_beyond_slice_even_with_trailing_bytes(self):
        arm_data = self._macho_with_commands(CPU_ARM64, [self._load_dylib_cmd("@arm.dylib")])
        offset = 0x1000
        trailing = arm_data + b"\x00" * 0x400
        buffer_size = offset + len(trailing)
        # Declared slice is only the 32-byte header; valid load-command bytes
        # follow later in the file and must not be read.
        truncated = self._build_fat(
            [(CPU_ARM64, 0, offset, 32)],
            [(offset, trailing)],
            buffer_size,
        )
        path_bad = self._write("fat-short-slice.bin", truncated)
        with self.assertRaises(common.MachOError):
            common.parse_macho(path_bad)

        # Same bytes with the correct slice size are accepted.
        correct = self._build_fat(
            [(CPU_ARM64, 0, offset, len(arm_data))],
            [(offset, trailing)],
            buffer_size,
        )
        path_good = self._write("fat-good-slice.bin", correct)
        info = common.parse_macho(path_good)
        self.assertEqual(info["load_dylibs"], ["@arm.dylib"])

    def test_fat_rejects_out_of_bounds_offsets_and_sizes(self):
        good = self._macho_with_commands(CPU_ARM64, [self._load_dylib_cmd("@arm.dylib")])
        offset = 0x1000
        total = offset + len(good)
        cases = {
            "offset-past-eof": (CPU_ARM64, 0, total + 1, 32),
            "offset-huge": (CPU_ARM64, 0, 0xFFFFFFFF, 32),
            "size-past-eof": (CPU_ARM64, 0, offset, len(good) + 1),
            "offset-in-table": (CPU_ARM64, 0, 0, 32),
        }
        for name, entry in cases.items():
            with self.subTest(case=name):
                data = self._build_fat([entry], [], total)
                path = self._write(f"{name}.bin", data)
                with self.assertRaises(common.MachOError):
                    common.parse_macho(path)

    def test_load_command_bounds_inside_slice(self):
        # cmdsize extends past sizeofcmds/slice.
        bad_cmd = struct.pack("<II", 0x0C, 0x100)
        data = self._macho_with_commands(CPU_ARM64, [bad_cmd])
        with self.assertRaises(common.MachOError):
            common.parse_macho(self._write("bad-cmdsize.bin", data))

        # Header claims more load-command bytes than the file/slice holds.
        header = struct.pack("<IIIIIIII", MH_MAGIC_64, CPU_ARM64, 0, 2, 1, 64, 0, 0)
        truncated = header + struct.pack("<II", 0x0C, 64)
        with self.assertRaises(common.MachOError):
            common.parse_macho(self._write("truncated-cmds.bin", truncated))

        # Thin slice smaller than a Mach-O header.
        with self.assertRaises(common.MachOError):
            common.parse_macho(self._write("tiny.bin", b"\x00" * 16))

    def test_inject_fat_targets_arm64_slice_with_lief(self):
        try:
            import lief
        except ImportError:
            self.skipTest("lief not installed")
        x86 = self._minimal_lief_executable(CPU_X86_64)
        arm64 = self._minimal_lief_executable(CPU_ARM64)
        src = self._write("fat-exec.bin", self._valid_fat([
            (CPU_X86_64, 3, x86),
            (CPU_ARM64, 0, arm64),
        ]))
        out = self.root / "fat-exec-out.bin"
        load_path = "@executable_path/Frameworks/NoSocialsTest.dylib"
        common.inject_dylib_load_command(src, out, load_path)

        parsed = common.parse_macho(out)
        self.assertEqual(parsed["cputype"], CPU_ARM64)
        self.assertEqual(parsed["filetype"], MH_EXECUTE)
        self.assertEqual(parsed["cryptid"], 0)
        self.assertEqual(parsed["load_dylibs"].count(load_path), 1)

        fat = lief.MachO.parse(str(out))
        self.assertEqual(len(fat), 2)
        arm_slices = [
            fat.at(i) for i in range(len(fat))
            if fat.at(i).header.cpu_type == lief.MachO.Header.CPU_TYPE.ARM64
        ]
        x86_slices = [
            fat.at(i) for i in range(len(fat))
            if fat.at(i).header.cpu_type == lief.MachO.Header.CPU_TYPE.X86_64
        ]
        self.assertEqual(len(arm_slices), 1)
        self.assertEqual(len(x86_slices), 1)
        self.assertIn(load_path, [str(lib.name) for lib in arm_slices[0].libraries])
        self.assertNotIn(load_path, [str(lib.name) for lib in x86_slices[0].libraries])

        again = self.root / "again.bin"
        with self.assertRaises(common.PipelineError):
            common.inject_dylib_load_command(out, again, load_path)
        self.assertFalse(again.exists())


class VerifierEqualityAndOutputTest(unittest.TestCase):
    def test_typed_entitlements_check_used_for_diff(self):
        expected = {"aps-environment": "production", "flag": True}
        actual = {"aps-environment": "production", "flag": 1}
        self.assertFalse(common.entitlements_equal(actual, expected))
        self.assertIn("changed key flag", common.describe_entitlement_diff(expected, actual))


if __name__ == "__main__":
    unittest.main()
