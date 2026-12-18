"""Shared stdlib-only helpers for the NoSocials IPA pipeline scripts."""

from __future__ import annotations

import os
import plistlib
import shutil
import stat
import struct
import subprocess
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLCHAIN_BIN = REPO_ROOT / ".tooling" / "theos" / "toolchain" / "linux" / "iphone" / "bin"
LDID = TOOLCHAIN_BIN / "ldid"
CHECK_DYLIB = REPO_ROOT / "scripts" / "check-dylib.sh"
IPAS_DIR = REPO_ROOT / "ipas"

APP_CONFIGS = {
    "instagram": {
        "name": "Instagram",
        "version": "459.1.0",
        "bundle_id": "com.burbn.instagram",
        "app_bundle": "Payload/Instagram.app",
        "executable_name": "Instagram",
        "executable_zip": "Payload/Instagram.app/Instagram",
        "frameworks_dir": "Payload/Instagram.app/Frameworks",
        "default_ipa": "ipas/com.burbn.instagram_459.1.0.decrypted.ipa",
        "default_dylib": "NoSocialsInstagram.dylib",
    },
    "tiktok": {
        "name": "TikTok",
        "version": "48.2.0",
        "bundle_id": "com.zhiliaoapp.musically",
        "app_bundle": "Payload/TikTok.app",
        "executable_name": "TikTok",
        "executable_zip": "Payload/TikTok.app/TikTok",
        "frameworks_dir": "Payload/TikTok.app/Frameworks",
        "default_ipa": "ipas/com.zhiliaoapp.musically_48.2.0.decrypted.ipa",
        "default_dylib": "NoSocialsTikTok.dylib",
    },
}

# Mach-O constants used by the minimal header/load-command reader.
MH_MAGIC = 0xFEEDFACE
MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
CPU_TYPE_ARM64 = 0x0100000C
MH_EXECUTE = 2
MH_DYLIB = 6

LC_LOAD_DYLIB = 0x0C
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_REEXPORT_DYLIB = 0x8000001F
LC_LAZY_LOAD_DYLIB = 0x20
LC_LOAD_UPWARD_DYLIB = 0x80000023
LC_ENCRYPTION_INFO_64 = 0x2C

_DYLIB_CMD_NAMES = {
    LC_LOAD_DYLIB: "LC_LOAD_DYLIB",
    LC_LOAD_WEAK_DYLIB: "LC_LOAD_WEAK_DYLIB",
    LC_REEXPORT_DYLIB: "LC_REEXPORT_DYLIB",
    LC_LAZY_LOAD_DYLIB: "LC_LAZY_LOAD_DYLIB",
    LC_LOAD_UPWARD_DYLIB: "LC_LOAD_UPWARD_DYLIB",
}


class PipelineError(Exception):
    """Expected pipeline failure with a user-facing message."""


class MachOError(PipelineError):
    """Invalid or unsupported Mach-O structure."""


def get_app_config(app: str) -> dict:
    try:
        return APP_CONFIGS[app]
    except KeyError:
        raise PipelineError(f"unknown app {app!r} (expected one of: {', '.join(sorted(APP_CONFIGS))})")


def ensure_pipeline_tools() -> None:
    if not LDID.is_file() or not os.access(LDID, os.X_OK):
        raise PipelineError(
            f"toolchain ldid missing or not executable: {LDID} "
            "(run scripts/setup-toolchain.sh)"
        )
    if not CHECK_DYLIB.is_file():
        raise PipelineError(f"dylib check script missing: {CHECK_DYLIB}")


def resolve_path(path) -> Path:
    """Resolve a path (following existing symlink prefixes) without writing."""
    return Path(path).expanduser().resolve(strict=False)


def validate_work_dir_path(work_dir, ipas_dir=IPAS_DIR) -> Path:
    """Refuse a work directory equal to or inside the private ipas/ directory."""
    resolved = resolve_path(work_dir)
    ipas_resolved = resolve_path(ipas_dir)
    if resolved == ipas_resolved or resolved.is_relative_to(ipas_resolved):
        raise PipelineError(
            f"refusing work directory equal to or inside private ipas/ directory: {resolved}"
        )
    return resolved


def validate_output_not_in_work_dir(output_path, work_dir) -> None:
    """Refuse an output path equal to or inside the builder work directory."""
    output_resolved = resolve_path(output_path)
    work_resolved = resolve_path(work_dir)
    if output_resolved == work_resolved or output_resolved.is_relative_to(work_resolved):
        raise PipelineError(
            f"refusing output path equal to or inside work directory: "
            f"{output_resolved} (work dir: {work_resolved})"
        )


def make_temp_dir(prefix: str) -> Path:
    """Create a validated builder-owned temp work dir under build/tmp."""
    base = REPO_ROOT / "build" / "tmp"
    try:
        base.mkdir(parents=True, exist_ok=True)
        path = Path(tempfile.mkdtemp(prefix=prefix, dir=str(base)))
    except OSError:
        try:
            path = Path(tempfile.mkdtemp(prefix=prefix))
        except OSError as exc:
            raise PipelineError(f"cannot create temp work directory: {exc}")
    validate_work_dir_path(path)
    return path


def remove_builder_dir(path, ipas_dir=IPAS_DIR) -> None:
    """Remove a validated builder-owned directory, failing loudly on leftovers."""
    raw = Path(path).expanduser()
    if raw.is_symlink():
        raise PipelineError(f"refusing to remove symlink work path: {raw}")
    resolved = validate_work_dir_path(raw, ipas_dir=ipas_dir)
    if not resolved.exists():
        return
    if resolved.is_symlink() or not resolved.is_dir():
        raise PipelineError(f"refusing to remove non-directory work path: {resolved}")
    try:
        shutil.rmtree(resolved)
    except OSError as exc:
        raise PipelineError(
            f"failed to clean up work directory {resolved}: {exc} "
            "(leftover may contain private extracted data; remove it manually)"
        )
    if resolved.exists():
        raise PipelineError(
            f"work directory still exists after cleanup: {resolved} "
            "(leftover may contain private extracted data; remove it manually)"
        )


def zip_mode_is_regular_0755(mode: int, create_system: int) -> bool:
    """Exact builder contract for replaced/new zip entries."""
    return create_system == 3 and stat.S_ISREG(mode) and (mode & 0o777) == 0o755


def zip_entry_is_regular_0755(zi) -> bool:
    return zip_mode_is_regular_0755(zi.external_attr >> 16, zi.create_system)


def validate_bundle_plist(plist, cfg: dict, label: str = "Info.plist") -> None:
    """Require the pinned bundle id, version and executable name."""
    if not isinstance(plist, dict):
        raise PipelineError(f"{label} is not a dictionary plist")
    checks = (
        ("CFBundleIdentifier", cfg["bundle_id"]),
        ("CFBundleShortVersionString", cfg["version"]),
        ("CFBundleExecutable", cfg["executable_name"]),
    )
    for key, expected in checks:
        actual = plist.get(key)
        if actual != expected:
            raise PipelineError(
                f"{label} {key} {actual!r} does not match expected {expected!r} for {cfg['name']}"
            )


def entitlements_equal(left, right) -> bool:
    """Typed recursive equality: bool is distinct from int at every nesting level."""
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        if left.keys() != right.keys():
            return False
        return all(entitlements_equal(left[key], right[key]) for key in left)
    if isinstance(left, list):
        return len(left) == len(right) and all(
            entitlements_equal(a, b) for a, b in zip(left, right)
        )
    return left == right


def parse_macho(path) -> dict:
    """Parse an arm64 Mach-O slice header and load commands (stdlib only)."""
    path = Path(path)
    try:
        size = path.stat().st_size
        if size < 32:
            raise MachOError(f"{path}: file too short to be a 64-bit Mach-O")
        with open(path, "rb") as fp:
            head4 = fp.read(4)
            if len(head4) != 4:
                raise MachOError(f"{path}: file too short to be Mach-O")
            be_magic = struct.unpack(">I", head4)[0]
            if be_magic in (FAT_MAGIC, FAT_MAGIC_64):
                fp.seek(0)
                header = fp.read(8)
                if len(header) != 8:
                    raise MachOError(f"{path}: truncated universal header")
                arch_count = struct.unpack(">I", header[4:8])[0]
                if arch_count < 1 or arch_count > 64:
                    raise MachOError(f"{path}: invalid universal architecture count {arch_count}")
                entry_size = 20 if be_magic == FAT_MAGIC else 32
                table_end = 8 + arch_count * entry_size
                if table_end > size:
                    raise MachOError(f"{path}: universal arch table extends past end of file")
                fat_entries = []
                for _ in range(arch_count):
                    raw = fp.read(entry_size)
                    if len(raw) != entry_size:
                        raise MachOError(f"{path}: truncated universal arch table")
                    if be_magic == FAT_MAGIC:
                        cputype, _sub, offset, arch_size, _align = struct.unpack(">iiIII", raw)
                    else:
                        cputype, _sub, offset, arch_size, _align, _reserved = struct.unpack(
                            ">iiQQII", raw
                        )
                    if arch_size < 32:
                        raise MachOError(
                            f"{path}: universal slice too small ({arch_size} bytes)"
                        )
                    if offset < table_end or offset > size or arch_size > size - offset:
                        raise MachOError(
                            f"{path}: universal slice out of bounds "
                            f"(offset={offset}, size={arch_size}, file={size})"
                        )
                    fat_entries.append((cputype, offset, arch_size))
                arm_entries = [entry for entry in fat_entries if entry[0] == CPU_TYPE_ARM64]
                if not arm_entries:
                    raise MachOError(f"{path}: universal binary has no arm64 slice")
                _cputype, offset, arch_size = arm_entries[0]
                return _parse_macho_slice(
                    fp, offset, offset + arch_size, f"{path} (arm64 slice)"
                )
            fp.seek(0)
            return _parse_macho_slice(fp, 0, size, str(path))
    except OSError as exc:
        raise MachOError(f"{path}: cannot read Mach-O: {exc}")


def _parse_macho_slice(fp, offset: int, slice_end: int, label: str) -> dict:
    if slice_end < offset or slice_end - offset < 32:
        raise MachOError(f"{label}: slice too small for Mach-O header")
    fp.seek(offset)
    header = fp.read(32)
    if len(header) != 32:
        raise MachOError(f"{label}: truncated Mach-O header")
    (magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds,
     flags, reserved) = struct.unpack("<IIIIIIII", header)
    if magic != MH_MAGIC_64:
        if magic == MH_MAGIC:
            raise MachOError(f"{label}: 32-bit Mach-O is not supported (expected 64-bit arm64)")
        raise MachOError(f"{label}: unsupported Mach-O magic 0x{magic:08x}")
    max_cmd_bytes = slice_end - (offset + 32)
    if sizeofcmds > max_cmd_bytes:
        raise MachOError(
            f"{label}: load commands ({sizeofcmds} bytes) exceed slice bounds "
            f"({max_cmd_bytes} bytes available)"
        )
    if sizeofcmds > 64 * 1024 * 1024:
        raise MachOError(f"{label}: implausible load-command size {sizeofcmds}")
    if ncmds > sizeofcmds // 8:
        raise MachOError(f"{label}: invalid load command count {ncmds} for {sizeofcmds} bytes")
    cmds = fp.read(sizeofcmds)
    if len(cmds) != sizeofcmds:
        raise MachOError(f"{label}: truncated load commands")

    load_dylibs = []
    dylib_loads = []
    has_encryption_info_64 = False
    cryptid = None
    cmd_offset = 0
    for _ in range(ncmds):
        if cmd_offset + 8 > sizeofcmds:
            raise MachOError(f"{label}: truncated load command header at offset {cmd_offset}")
        cmd, cmdsize = struct.unpack_from("<II", cmds, cmd_offset)
        if cmdsize < 8 or cmd_offset + cmdsize > sizeofcmds:
            raise MachOError(f"{label}: invalid load command size {cmdsize} at offset {cmd_offset}")
        if cmd in _DYLIB_CMD_NAMES:
            if cmdsize < 12:
                raise MachOError(f"{label}: truncated dylib load command at offset {cmd_offset}")
            str_offset = struct.unpack_from("<I", cmds, cmd_offset + 8)[0]
            if str_offset < 12 or str_offset >= cmdsize:
                raise MachOError(f"{label}: invalid dylib name offset {str_offset} at {cmd_offset}")
            raw_name = cmds[cmd_offset + str_offset:cmd_offset + cmdsize].split(b"\x00", 1)[0]
            name = raw_name.decode("utf-8", errors="replace")
            dylib_loads.append((_DYLIB_CMD_NAMES[cmd], name))
            if cmd == LC_LOAD_DYLIB:
                load_dylibs.append(name)
        elif cmd == LC_ENCRYPTION_INFO_64:
            if cmdsize < 24:
                raise MachOError(f"{label}: truncated LC_ENCRYPTION_INFO_64 at offset {cmd_offset}")
            _cryptoff, _cryptsize, cryptid_value = struct.unpack_from("<III", cmds, cmd_offset + 8)
            has_encryption_info_64 = True
            if cryptid is None:
                cryptid = cryptid_value
        cmd_offset += cmdsize

    return {
        "path": label,
        "is_64": True,
        "cputype": cputype,
        "cpusubtype": cpusubtype,
        "filetype": filetype,
        "ncmds": ncmds,
        "sizeofcmds": sizeofcmds,
        "load_dylibs": load_dylibs,
        "dylib_loads": dylib_loads,
        "has_encryption_info_64": has_encryption_info_64,
        "cryptid": cryptid,
    }


def extract_zip_entry(zf, name: str, dest) -> object:
    """Extract one required zip entry to dest (streaming); returns its ZipInfo."""
    try:
        zi = zf.getinfo(name)
    except KeyError:
        raise PipelineError(f"IPA is missing required entry: {name}")
    dest = Path(dest)
    try:
        dest.parent.mkdir(parents=True, exist_ok=True)
        with zf.open(zi) as src, open(dest, "wb") as dst:
            while True:
                chunk = src.read(1024 * 1024)
                if not chunk:
                    break
                dst.write(chunk)
    except PipelineError:
        raise
    except Exception as exc:
        raise PipelineError(f"failed to extract {name}: {exc}")
    return zi


def extract_entitlements(binary, ldid=LDID) -> tuple[bytes, dict]:
    """Run ldid -e, require non-empty dict plist, return (raw_xml, dict)."""
    try:
        result = subprocess.run(
            [str(ldid), "-e", str(binary)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
    except OSError as exc:
        raise PipelineError(f"failed to run ldid -e: {exc}")
    if result.returncode != 0:
        stderr = result.stderr.decode("utf-8", errors="replace").strip()
        raise PipelineError(
            f"ldid -e failed for {binary} (exit {result.returncode})"
            + (f": {stderr}" if stderr else "")
        )
    raw = result.stdout
    if not raw.strip():
        raise PipelineError(f"ldid -e returned empty entitlements for {binary}")
    try:
        entitlements = plistlib.loads(raw)
    except Exception as exc:
        raise PipelineError(f"failed to parse entitlements plist for {binary}: {exc}")
    if not isinstance(entitlements, dict):
        raise PipelineError(f"entitlements for {binary} are not a dictionary plist")
    return raw, entitlements


def sign_binary(binary, ldid=LDID, entitlements_path=None) -> None:
    """Sign binary with ldid (with entitlements if given) and force mode 0755."""
    args = [str(ldid)]
    if entitlements_path is not None:
        args.append(f"-S{entitlements_path}")
    else:
        args.append("-S")
    args.append(str(binary))
    try:
        result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    except OSError as exc:
        raise PipelineError(f"failed to run ldid: {exc}")
    if result.returncode != 0:
        output = (result.stdout + result.stderr).decode("utf-8", errors="replace").strip()
        raise PipelineError(
            f"ldid signing failed for {binary} (exit {result.returncode})"
            + (f": {output}" if output else "")
        )
    os.chmod(binary, 0o755)


def has_application_identifier(entitlements) -> bool:
    return (
        isinstance(entitlements, dict)
        and isinstance(entitlements.get("application-identifier"), str)
        and bool(entitlements["application-identifier"])
    )


def describe_entitlement_diff(expected: dict, actual: dict) -> str:
    if entitlements_equal(expected, actual):
        return ""
    parts = []
    for key in sorted(set(expected) | set(actual)):
        if key not in actual:
            parts.append(f"missing key {key}")
        elif key not in expected:
            parts.append(f"unexpected key {key}")
        elif not entitlements_equal(expected[key], actual[key]):
            parts.append(f"changed key {key}")
    return ", ".join(parts) or "values differ"


def inject_dylib_load_command(orig_exec, patched_out, load_path: str) -> None:
    """Add LC_LOAD_DYLIB to the arm64 slice with LIEF and write the whole file."""
    try:
        import lief
    except ImportError as exc:
        raise PipelineError(
            "Python package 'lief' is required for LC_LOAD_DYLIB injection "
            "(run: python3 -m pip install --user -r requirements-build.txt)"
        ) from exc
    patched_out = Path(patched_out)
    try:
        fat = lief.MachO.parse(str(orig_exec))
        if fat is None or len(fat) == 0:
            raise PipelineError(f"LIEF could not parse Mach-O: {orig_exec}")
        arm64_slices = []
        for index in range(len(fat)):
            binary = fat.at(index)
            if binary.header.cpu_type == lief.MachO.Header.CPU_TYPE.ARM64:
                arm64_slices.append(binary)
        if len(arm64_slices) == 0:
            raise PipelineError(f"no arm64 Mach-O slice found in {orig_exec}")
        if len(arm64_slices) > 1:
            raise PipelineError(
                f"multiple arm64 Mach-O slices found in {orig_exec}; refusing ambiguous injection"
            )
        binary = arm64_slices[0]
        libraries = [str(lib.name) for lib in binary.libraries]
        if load_path in libraries:
            raise PipelineError(
                f"input executable already loads {load_path}; input IPA is not pristine"
            )
        binary.add_library(load_path)
        fat.write(str(patched_out))
    except PipelineError:
        raise
    except Exception as exc:
        raise PipelineError(f"LIEF injection failed: {type(exc).__name__}: {exc}")
    if not patched_out.is_file() or patched_out.stat().st_size == 0:
        raise PipelineError(f"LIEF did not produce a patched executable at {patched_out}")


def run_check_dylib(dylib_path, expected_install_name: str, check_script=CHECK_DYLIB) -> tuple[int, str]:
    """Run scripts/check-dylib.sh and return (returncode, combined output)."""
    try:
        result = subprocess.run(
            ["bash", str(check_script), str(dylib_path), expected_install_name],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            check=False,
        )
    except OSError as exc:
        raise PipelineError(f"failed to run {check_script}: {exc}")
    return result.returncode, result.stdout.decode("utf-8", errors="replace")
