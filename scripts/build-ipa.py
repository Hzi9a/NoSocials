#!/usr/bin/env python3
"""Build a modified NoSocials IPA: inject a tweak dylib and re-sign it.

The input IPA in ipas/ is treated as read-only. Only the original Info.plist,
main executable and entitlements are extracted to a temporary builder-owned
work directory; all other zip entries are streamed through to the output IPA
(decompressed and recompressed at deflate level 1).
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import shutil
import sys
import tempfile
import time
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ipa_common as common
from ipa_common import APP_CONFIGS, CHECK_DYLIB, IPAS_DIR, LDID, REPO_ROOT, PipelineError

# Streaming deflate level 1 keeps the PoC repack fast. Uncompressed bytes,
# sizes, CRCs and the ZipInfo fields listed in verify-artifacts.py are kept,
# but compressed streams/sizes and flag_bits are re-encoded by zipfile.
REPACK_COMPRESSLEVEL = 1
MODE_0755 = 0o100755 << 16
CHUNK_SIZE = 1024 * 1024


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="build-ipa.py",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        description=(
            "Inject a tweak dylib (LC_LOAD_DYLIB) into a pinned decrypted NoSocials IPA,\n"
            "re-sign the main executable with its original entitlements using ldid,\n"
            "and repackage a TrollStore-installable unsigned IPA."
        ),
        epilog=(
            "Examples:\n"
            "  python3 scripts/build-ipa.py --print-config\n"
            "  python3 scripts/build-ipa.py --app instagram \\\n"
            "      --dylib tests/smoke/.theos/obj/NoSocialsSmoke.dylib \\\n"
            "      --output build/NoSocials-Instagram.ipa\n\n"
            "Notes:\n"
            "  - The default input IPA is the app's file in ipas/ (never modified).\n"
            "  - Input Info.plist must match the pinned bundle ID, version and executable.\n"
            "  - The dylib basename (ending .dylib) becomes Payload/<App>.app/Frameworks/<name>\n"
            "    and the load path @executable_path/Frameworks/<name>.\n"
            "  - Unmodified entries are decompressed and recompressed at deflate level 1:\n"
            "    uncompressed data, size/CRC and listed ZipInfo fields are preserved, but\n"
            "    compressed streams/sizes and flag_bits are not.\n"
            "  - The output is written atomically and must not be equal to or inside the\n"
            "    work directory. Work directories inside ipas/ are refused; --work-dir\n"
            "    must not already exist and is removed on exit unless --keep-work.\n"
            "  - Cleanup failures are reported as errors with a non-zero exit status.\n"
        ),
    )
    parser.add_argument(
        "--app",
        choices=sorted(APP_CONFIGS),
        help="target app (required unless --print-config is used)",
    )
    parser.add_argument("--dylib", help="path to the arm64 tweak dylib")
    parser.add_argument("--output", help="output IPA path (must not be the input IPA or under ipas/)")
    parser.add_argument(
        "--input-ipa",
        help="override the default private input IPA path for --app",
    )
    parser.add_argument(
        "--keep-work",
        action="store_true",
        help="keep the temporary work directory for inspection (skip cleanup)",
    )
    parser.add_argument(
        "--work-dir",
        help="explicit work directory path that must not yet exist (builder-created; "
             "refused inside ipas/; removed on exit unless --keep-work)",
    )
    parser.add_argument(
        "--print-config",
        action="store_true",
        help="print pinned app/tool configuration as JSON and exit",
    )
    return parser


def print_config() -> None:
    data = {
        "repoRoot": str(REPO_ROOT),
        "ldid": str(LDID),
        "checkDylib": str(CHECK_DYLIB),
        "apps": APP_CONFIGS,
    }
    print(json.dumps(data, indent=2))


def validate_dylib(dylib_arg: str):
    dylib = Path(dylib_arg).expanduser()
    if not dylib.exists():
        raise PipelineError(f"dylib not found: {dylib}")
    if not dylib.is_file():
        raise PipelineError(f"dylib is not a regular file: {dylib}")
    dylib = dylib.resolve()
    basename = dylib.name
    if not basename.endswith(".dylib") or basename == ".dylib":
        raise PipelineError(f"dylib basename must end with .dylib: {basename!r}")
    load_path = f"@executable_path/Frameworks/{basename}"
    rc, output = common.run_check_dylib(dylib, load_path)
    if rc != 0:
        raise PipelineError(
            f"dylib check failed for {dylib} (expected install name {load_path}):\n"
            + output.rstrip()
        )
    return dylib, basename, load_path


def resolve_input_ipa(args, cfg: dict) -> Path:
    input_arg = args.input_ipa if args.input_ipa else str(REPO_ROOT / cfg["default_ipa"])
    input_ipa = Path(input_arg).expanduser()
    if not input_ipa.exists():
        raise PipelineError(f"input IPA not found: {input_ipa}")
    if not input_ipa.is_file():
        raise PipelineError(f"input IPA is not a regular file: {input_ipa}")
    input_ipa = input_ipa.resolve()
    if not os.access(input_ipa, os.R_OK):
        raise PipelineError(f"input IPA is not readable: {input_ipa}")
    return input_ipa


def resolve_output_ipa(output_arg: str, input_ipa: Path, dylib: Path) -> Path:
    output_ipa = Path(output_arg).expanduser().resolve(strict=False)
    ipas_dir = IPAS_DIR.resolve()
    if output_ipa == ipas_dir or output_ipa.is_relative_to(ipas_dir):
        raise PipelineError(f"refusing to write output inside private ipas/ directory: {output_ipa}")
    if output_ipa == input_ipa:
        raise PipelineError(f"refusing to overwrite input IPA: {output_ipa}")
    if output_ipa == dylib:
        raise PipelineError(f"refusing to overwrite the input dylib: {output_ipa}")
    if output_ipa.exists() and output_ipa.is_dir():
        raise PipelineError(f"output path is a directory: {output_ipa}")
    return output_ipa


def validate_input_zip(zf: zipfile.ZipFile, cfg: dict, dylib_zip_path: str):
    infos = zf.infolist()
    names = [zi.filename for zi in infos]
    info_zip_path = f"{cfg['app_bundle']}/Info.plist"
    exec_zip_path = cfg["executable_zip"]
    if info_zip_path not in names:
        raise PipelineError(
            f"input IPA is missing {info_zip_path} (expected {cfg['name']} bundle {cfg['app_bundle']})"
        )
    if exec_zip_path not in names:
        raise PipelineError(f"input IPA is missing main executable entry {exec_zip_path}")
    if names.count(exec_zip_path) != 1:
        raise PipelineError(f"input IPA has duplicate entries for {exec_zip_path}")
    if dylib_zip_path in names:
        raise PipelineError(f"input IPA already contains {dylib_zip_path}; input is not pristine")
    try:
        plist = plistlib.loads(zf.read(info_zip_path))
    except Exception as exc:
        raise PipelineError(f"failed to parse {info_zip_path}: {exc}")
    common.validate_bundle_plist(plist, cfg, info_zip_path)
    return exec_zip_path, info_zip_path


def prepare_work_dir(args) -> Path:
    """Create a validated, builder-owned work directory."""
    if args.work_dir:
        raw = Path(args.work_dir).expanduser()
        work_dir = common.validate_work_dir_path(raw)
        if raw.exists() or raw.is_symlink() or work_dir.exists() or work_dir.is_symlink():
            raise PipelineError(
                f"--work-dir must not already exist (the builder creates and removes it): {work_dir}"
            )
        try:
            work_dir.mkdir(parents=True)
        except OSError as exc:
            raise PipelineError(f"cannot create --work-dir {work_dir}: {exc}")
        return work_dir
    return common.make_temp_dir("nosocials-build-")


def precheck_executable(exec_path: Path, load_path: str) -> dict:
    try:
        info = common.parse_macho(exec_path)
    except common.MachoError as exc:
        raise PipelineError(f"input executable is not a valid Mach-O: {exc}")
    if info["cputype"] != common.CPU_TYPE_ARM64 or info["filetype"] != common.MH_EXECUTE:
        raise PipelineError(
            "input executable must be a 64-bit arm64 MH_EXECUTE Mach-O "
            f"(cputype=0x{info['cputype']:x}, filetype={info['filetype']})"
        )
    if not info["has_encryption_info_64"]:
        raise PipelineError("input executable has no LC_ENCRYPTION_INFO_64; cannot confirm it is decrypted")
    if info["cryptid"] != 0:
        raise PipelineError(
            f"input executable is still encrypted (LC_ENCRYPTION_INFO_64 cryptid={info['cryptid']}); "
            "only decrypted IPAs are supported"
        )
    if any(name == load_path for _cmd, name in info["dylib_loads"]):
        raise PipelineError(
            f"input executable already loads {load_path}; input IPA is not pristine"
        )
    return info


def extract_original_entitlements(exec_path: Path, work_dir: Path) -> tuple[Path, dict]:
    raw, entitlements = common.extract_entitlements(exec_path, LDID)
    if not common.has_application_identifier(entitlements):
        raise PipelineError("original entitlements do not contain a usable application-identifier key")
    ent_path = work_dir / "entitlements.plist"
    ent_path.write_bytes(raw)
    return ent_path, entitlements


def verify_patched_executable(exec_path: Path, load_path: str, original_entitlements: dict) -> None:
    try:
        info = common.parse_macho(exec_path)
    except common.MachoError as exc:
        raise PipelineError(f"patched executable is not a valid Mach-O: {exc}")
    if info["cputype"] != common.CPU_TYPE_ARM64 or info["filetype"] != common.MH_EXECUTE:
        raise PipelineError("patched executable is not a 64-bit arm64 MH_EXECUTE Mach-O")
    if not info["has_encryption_info_64"] or info["cryptid"] != 0:
        raise PipelineError("patched executable LC_ENCRYPTION_INFO_64 cryptid is not 0")
    load_cmd_count = info["load_dylibs"].count(load_path)
    total_count = sum(1 for _cmd, name in info["dylib_loads"] if name == load_path)
    if load_cmd_count != 1 or total_count != 1:
        raise PipelineError(
            f"patched executable has unexpected dylib load commands for {load_path} "
            f"(LC_LOAD_DYLIB={load_cmd_count}, total={total_count})"
        )
    _raw, entitlements = common.extract_entitlements(exec_path, LDID)
    if not common.entitlements_equal(entitlements, original_entitlements):
        raise PipelineError(
            "re-signed entitlements differ from original entitlements: "
            + common.describe_entitlement_diff(original_entitlements, entitlements)
        )


def prepare_signed_dylib(dylib: Path, basename: str, work_dir: Path) -> Path:
    dest_dir = work_dir / "Frameworks"
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest = dest_dir / basename
    shutil.copyfile(dylib, dest)
    os.chmod(dest, 0o755)
    common.sign_binary(dest, LDID)
    load_path = f"@executable_path/Frameworks/{basename}"
    rc, output = common.run_check_dylib(dest, load_path)
    if rc != 0:
        raise PipelineError(
            "signed dylib failed check-dylib.sh:\n" + output.rstrip()
        )
    return dest


def _copy_zipinfo(zi: zipfile.ZipInfo) -> zipfile.ZipInfo:
    new_zi = zipfile.ZipInfo(filename=zi.filename, date_time=zi.date_time)
    new_zi.compress_type = zi.compress_type
    new_zi.comment = zi.comment
    new_zi.extra = zi.extra
    new_zi.create_system = zi.create_system
    new_zi.external_attr = zi.external_attr
    new_zi.internal_attr = zi.internal_attr
    new_zi.create_version = zi.create_version
    new_zi.extract_version = zi.extract_version
    new_zi.reserved = zi.reserved
    new_zi.volume = zi.volume
    new_zi.file_size = zi.file_size
    new_zi.compress_level = REPACK_COMPRESSLEVEL
    return new_zi


def _replacement_zipinfo(zi: zipfile.ZipInfo, file_size: int) -> zipfile.ZipInfo:
    new_zi = zipfile.ZipInfo(filename=zi.filename, date_time=zi.date_time)
    new_zi.compress_type = zipfile.ZIP_DEFLATED
    new_zi.comment = zi.comment
    new_zi.extra = zi.extra
    new_zi.create_system = 3
    new_zi.external_attr = MODE_0755
    new_zi.internal_attr = zi.internal_attr
    new_zi.create_version = zi.create_version
    new_zi.extract_version = zi.extract_version
    new_zi.reserved = zi.reserved
    new_zi.volume = zi.volume
    new_zi.file_size = file_size
    new_zi.compress_level = REPACK_COMPRESSLEVEL
    return new_zi


def _new_zipinfo(name: str, file_size: int) -> zipfile.ZipInfo:
    new_zi = zipfile.ZipInfo(filename=name, date_time=time.localtime()[:6])
    new_zi.compress_type = zipfile.ZIP_DEFLATED
    new_zi.create_system = 3
    new_zi.external_attr = MODE_0755
    new_zi.file_size = file_size
    new_zi.compress_level = REPACK_COMPRESSLEVEL
    return new_zi


def _stream_file_into_zip(zout: zipfile.ZipFile, zinfo: zipfile.ZipInfo, src_path: Path) -> None:
    with open(src_path, "rb") as src, zout.open(zinfo, "w") as dst:
        while True:
            chunk = src.read(CHUNK_SIZE)
            if not chunk:
                break
            dst.write(chunk)


def repack_ipa(
    input_ipa: Path,
    output_ipa: Path,
    exec_zip_path: str,
    patched_exec: Path,
    dylib_zip_path: str,
    signed_dylib: Path,
) -> tuple[int, int]:
    try:
        output_ipa.parent.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        raise PipelineError(f"cannot create output directory {output_ipa.parent}: {exc}")

    try:
        fd, tmp_name = tempfile.mkstemp(
            prefix=f".{output_ipa.name}.",
            suffix=".tmp",
            dir=str(output_ipa.parent),
        )
        os.close(fd)
    except OSError as exc:
        raise PipelineError(f"cannot create temporary output file in {output_ipa.parent}: {exc}")
    tmp_path = Path(tmp_name)

    try:
        with zipfile.ZipFile(input_ipa, "r") as zin:
            source_infos = zin.infolist()
            source_names = [zi.filename for zi in source_infos]
            if dylib_zip_path in source_names:
                raise PipelineError(f"input IPA already contains {dylib_zip_path}; input is not pristine")
            if source_names.count(exec_zip_path) != 1:
                raise PipelineError(f"input IPA must contain exactly one {exec_zip_path}")

            with zipfile.ZipFile(
                tmp_path,
                "w",
                compression=zipfile.ZIP_DEFLATED,
                compresslevel=REPACK_COMPRESSLEVEL,
                allowZip64=True,
            ) as zout:
                zout.comment = zin.comment
                for zi in source_infos:
                    if zi.filename == exec_zip_path:
                        new_zi = _replacement_zipinfo(zi, patched_exec.stat().st_size)
                        _stream_file_into_zip(zout, new_zi, patched_exec)
                    else:
                        saved_external_attr = zi.external_attr
                        new_zi = _copy_zipinfo(zi)
                        with zin.open(zi) as src, zout.open(new_zi, "w") as dst:
                            while True:
                                chunk = src.read(CHUNK_SIZE)
                                if not chunk:
                                    break
                                dst.write(chunk)
                        # ZipFile.open(zi, "w") substitutes 0600<<16 when
                        # external_attr is 0; restore the source metadata
                        # before the central directory is written on close().
                        new_zi.external_attr = saved_external_attr

                dylib_zi = _new_zipinfo(dylib_zip_path, signed_dylib.stat().st_size)
                _stream_file_into_zip(zout, dylib_zi, signed_dylib)

        os.chmod(tmp_path, 0o644)
        os.replace(tmp_path, output_ipa)
        return len(source_infos) + 1, len(source_infos)
    except BaseException:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def build(args) -> None:
    start = time.monotonic()
    if not args.app:
        raise PipelineError("--app is required (instagram or tiktok)")
    if not args.dylib:
        raise PipelineError("--dylib is required")
    if not args.output:
        raise PipelineError("--output is required")
    cfg = common.get_app_config(args.app)
    common.ensure_pipeline_tools()

    dylib, basename, load_path = validate_dylib(args.dylib)
    input_ipa = resolve_input_ipa(args, cfg)
    output_ipa = resolve_output_ipa(args.output, input_ipa, dylib)
    if args.work_dir:
        work_dir_arg = common.validate_work_dir_path(args.work_dir)
        common.validate_output_not_in_work_dir(output_ipa, work_dir_arg)
    dylib_zip_path = f"{cfg['frameworks_dir']}/{basename}"

    try:
        with zipfile.ZipFile(input_ipa, "r") as zf:
            exec_zip_path, info_zip_path = validate_input_zip(zf, cfg, dylib_zip_path)
    except zipfile.BadZipFile as exc:
        raise PipelineError(f"input IPA is not a readable zip archive: {input_ipa}: {exc}")

    work_dir = prepare_work_dir(args)
    try:
        common.validate_output_not_in_work_dir(output_ipa, work_dir)
        with zipfile.ZipFile(input_ipa, "r") as zf:
            common.extract_zip_entry(zf, info_zip_path, work_dir / "Info.plist")
            orig_exec = work_dir / "original-executable"
            exec_info = common.extract_zip_entry(zf, exec_zip_path, orig_exec)
            before_size = exec_info.file_size
        if orig_exec.stat().st_size != before_size:
            raise PipelineError(
                f"extracted main executable size {orig_exec.stat().st_size} != zip entry size {before_size}"
            )

        precheck_executable(orig_exec, load_path)
        ent_path, original_entitlements = extract_original_entitlements(orig_exec, work_dir)

        patched_tmp = work_dir / "patched-executable"
        common.inject_dylib_load_command(orig_exec, patched_tmp, load_path)
        os.replace(patched_tmp, orig_exec)
        os.chmod(orig_exec, 0o755)
        common.sign_binary(orig_exec, LDID, ent_path)
        verify_patched_executable(orig_exec, load_path, original_entitlements)
        after_size = orig_exec.stat().st_size

        signed_dylib = prepare_signed_dylib(dylib, basename, work_dir)

        total_entries, source_entries = repack_ipa(
            input_ipa=input_ipa,
            output_ipa=output_ipa,
            exec_zip_path=exec_zip_path,
            patched_exec=orig_exec,
            dylib_zip_path=dylib_zip_path,
            signed_dylib=signed_dylib,
        )
    except BaseException:
        if not args.keep_work:
            try:
                common.remove_builder_dir(work_dir)
            except Exception as cleanup_exc:
                print(f"ERROR: {cleanup_exc}", file=sys.stderr)
        raise

    if not args.keep_work:
        common.remove_builder_dir(work_dir)

    elapsed = time.monotonic() - start
    print("Summary:")
    print(f"  app: {cfg['name']} ({cfg['bundle_id']})")
    print(f"  input IPA: {input_ipa}")
    print(f"  output IPA: {output_ipa} ({output_ipa.stat().st_size} bytes)")
    print(f"  dylib: {dylib} -> {dylib_zip_path}")
    print(f"  load path: {load_path}")
    print(f"  main executable: {before_size} -> {after_size} bytes")
    print(f"  entries: {source_entries} -> {total_entries}")
    print(f"  elapsed: {elapsed:.1f}s")
    if args.keep_work:
        print(f"  work dir (kept): {work_dir}")
    print(f"PASS: built {output_ipa}")


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    if args.print_config:
        print_config()
        return 0
    try:
        build(args)
        return 0
    except PipelineError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("ERROR: interrupted", file=sys.stderr)
        return 130
    except Exception as exc:
        print(f"ERROR: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
