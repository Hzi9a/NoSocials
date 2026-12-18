#!/usr/bin/env python3
"""Independently verify a modified NoSocials IPA artifact (stdlib only).

Reads the output IPA and (when available) the pristine source IPA; never writes
to ipas/ or the output IPA. Extracted temporary files live under a temp work
directory and are removed on exit; cleanup failures are reported as FAIL.
"""

from __future__ import annotations

import argparse
import hashlib
import plistlib
import sys
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ipa_common as common
from ipa_common import APP_CONFIGS, LDID, REPO_ROOT, PipelineError

MUSICALLY_CORE_ZIP = "Payload/TikTok.app/Frameworks/MusicallyCore.framework/MusicallyCore"
CHUNK_SIZE = 4 * 1024 * 1024
PRESERVED_ZIP_FIELDS = (
    "file_size",
    "CRC",
    "compress_type",
    "date_time",
    "external_attr",
    "create_system",
    "internal_attr",
    "extra",
    "comment",
)


class Verifier:
    def __init__(self) -> None:
        self.passed = 0
        self.failed = 0

    def check(self, condition, ok_msg: str, fail_msg: str) -> bool:
        if condition:
            self.passed += 1
            print(f"PASS: {ok_msg}")
            return True
        self.failed += 1
        print(f"FAIL: {fail_msg}")
        return False

    def fail(self, msg: str) -> None:
        self.failed += 1
        print(f"FAIL: {msg}")

    def skip(self, msg: str) -> None:
        print(f"SKIP: {msg}")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="verify-artifacts.py",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        description=(
            "Verify a NoSocials modified IPA: pinned bundle metadata, main executable\n"
            "Mach-O/load commands/typed entitlements, exact 0755 regular-file zip modes,\n"
            "dylib check-dylib.sh, and source entry comparisons when a source IPA exists.\n"
            "Compressed streams/sizes and flag_bits are not compared (the builder\n"
            "recompresses unmodified entries at deflate level 1; flag_bits is normalized)."
        ),
        epilog=(
            "Examples:\n"
            "  python3 scripts/verify-artifacts.py --app instagram \\\n"
            "      --ipa build/NoSocials-Instagram.ipa\n"
            "  python3 scripts/verify-artifacts.py --app tiktok \\\n"
            "      --ipa /tmp/out.ipa --dylib-name NoSocialsSmoke.dylib \\\n"
            "      --source-ipa ipas/com.zhiliaoapp.musically_48.2.0.decrypted.ipa\n\n"
            "Notes:\n"
            "  - --source-ipa defaults to the app's ipas/ input when that file exists.\n"
            "  - --dylib-name defaults to NoSocialsInstagram.dylib / NoSocialsTikTok.dylib.\n"
            "  - Pinned Info.plist values (bundle ID/version/executable) are required for\n"
            "    output, source and input checks.\n"
            "  - Exit code is 0 only when every check passes (including temp cleanup).\n"
        ),
    )
    parser.add_argument("--app", required=False, choices=sorted(APP_CONFIGS), help="target app (required)")
    parser.add_argument("--ipa", required=False, help="modified output IPA to verify (required)")
    parser.add_argument("--dylib-name", help="dylib basename expected in Frameworks/")
    parser.add_argument("--source-ipa", help="pristine source IPA for comparisons (default: app's ipas/ input if present)")
    return parser


def extract_and_hash(zf: zipfile.ZipFile, zi: zipfile.ZipInfo, dest: Path) -> str:
    digest = hashlib.sha256()
    with zf.open(zi) as src, open(dest, "wb") as dst:
        while True:
            chunk = src.read(CHUNK_SIZE)
            if not chunk:
                break
            digest.update(chunk)
            dst.write(chunk)
    return digest.hexdigest()


def hash_zip_entry(zf: zipfile.ZipFile, zi: zipfile.ZipInfo) -> str:
    digest = hashlib.sha256()
    with zf.open(zi) as src:
        while True:
            chunk = src.read(CHUNK_SIZE)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def parse_plist_entry(zf: zipfile.ZipFile, zi: zipfile.ZipInfo):
    try:
        value = plistlib.loads(zf.read(zi))
    except Exception:
        return None
    return value if isinstance(value, dict) else None


def _verify_plist_pinned(plist: dict, cfg: dict, label: str, v: Verifier) -> None:
    v.check(
        plist.get("CFBundleIdentifier") == cfg["bundle_id"],
        f"{label} CFBundleIdentifier matches pinned {cfg['bundle_id']}",
        f"{label} CFBundleIdentifier {plist.get('CFBundleIdentifier')!r} != pinned {cfg['bundle_id']!r}",
    )
    v.check(
        plist.get("CFBundleShortVersionString") == cfg["version"],
        f"{label} CFBundleShortVersionString matches pinned {cfg['version']}",
        f"{label} CFBundleShortVersionString {plist.get('CFBundleShortVersionString')!r} "
        f"!= pinned {cfg['version']!r}",
    )
    v.check(
        plist.get("CFBundleExecutable") == cfg["executable_name"],
        f"{label} CFBundleExecutable matches pinned {cfg['executable_name']}",
        f"{label} CFBundleExecutable {plist.get('CFBundleExecutable')!r} "
        f"!= pinned {cfg['executable_name']!r}",
    )


def _check_regular_0755_entry(zi: zipfile.ZipInfo, label: str, v: Verifier) -> None:
    mode = zi.external_attr >> 16
    v.check(
        common.zip_mode_is_regular_0755(mode, zi.create_system),
        f"{label} zip entry is a regular file mode 0755 (mode {oct(mode)}, create_system {zi.create_system})",
        f"{label} zip entry must be a regular file mode 0755 with create_system 3 "
        f"(found mode {oct(mode)}, create_system {zi.create_system})",
    )


def _verify_body(args, v: Verifier, cfg: dict, ipa_path: Path, source_path, dylib_name: str, tmp_dir: Path) -> None:
    exec_zip_path = cfg["executable_zip"]
    info_zip_path = f"{cfg['app_bundle']}/Info.plist"
    dylib_zip_path = f"{cfg['frameworks_dir']}/{dylib_name}"
    load_path = f"@executable_path/Frameworks/{dylib_name}"

    with zipfile.ZipFile(ipa_path, "r") as zf:
        out_infos = zf.infolist()
        out_names = [zi.filename for zi in out_infos]
        out_by_name = {zi.filename: zi for zi in out_infos}
        v.check(
            len(out_names) == len(out_by_name),
            f"output IPA has unique entry names ({len(out_names)} entries)",
            f"output IPA has duplicate entry names ({len(out_names)} entries, {len(out_by_name)} unique)",
        )

        out_plist = None
        if info_zip_path in out_by_name:
            out_plist = parse_plist_entry(zf, out_by_name[info_zip_path])
        if out_plist is None:
            v.fail(f"output Info.plist missing or unreadable: {info_zip_path}")
        else:
            v.check(True, f"output Info.plist readable ({info_zip_path})", "")
            _verify_plist_pinned(out_plist, cfg, "output", v)

        out_hash = None
        out_ent = None
        main_zi = out_by_name.get(exec_zip_path)
        if main_zi is None:
            v.fail(f"output IPA missing main executable entry: {exec_zip_path}")
        else:
            _check_regular_0755_entry(main_zi, "main executable", v)
            out_main = tmp_dir / "output-main-executable"
            try:
                try:
                    out_hash = extract_and_hash(zf, main_zi, out_main)
                except Exception as exc:
                    v.fail(f"failed to extract output main executable: {exc}")
                    out_hash = None
                if out_hash is not None:
                    try:
                        macho = common.parse_macho(out_main)
                        is_exec = (
                            macho["is_64"]
                            and macho["cputype"] == common.CPU_TYPE_ARM64
                            and macho["filetype"] == common.MH_EXECUTE
                        )
                        v.check(
                            is_exec,
                            "main executable is Mach-O 64-bit arm64 MH_EXECUTE",
                            "main executable is not Mach-O 64-bit arm64 MH_EXECUTE "
                            f"(cputype=0x{macho['cputype']:x}, filetype={macho['filetype']})",
                        )
                        v.check(
                            macho["has_encryption_info_64"] and macho["cryptid"] == 0,
                            "main executable LC_ENCRYPTION_INFO_64 cryptid == 0",
                            "main executable encryption check failed "
                            f"(LC_ENCRYPTION_INFO_64={macho['has_encryption_info_64']}, "
                            f"cryptid={macho['cryptid']})",
                        )
                        load_cmd_count = macho["load_dylibs"].count(load_path)
                        total_count = sum(1 for _cmd, name in macho["dylib_loads"] if name == load_path)
                        v.check(
                            load_cmd_count == 1 and total_count == 1,
                            f"LC_LOAD_DYLIB includes {load_path} exactly once",
                            f"LC_LOAD_DYLIB expected exactly one {load_path} "
                            f"(found {load_cmd_count} LC_LOAD_DYLIB, {total_count} total dylib loads)",
                        )
                    except common.MachoError as exc:
                        v.fail(f"main executable Mach-O parse failed: {exc}")
                    try:
                        _raw, out_ent = common.extract_entitlements(out_main, LDID)
                        v.check(
                            common.has_application_identifier(out_ent),
                            f"output main executable entitlements include application-identifier "
                            f"({out_ent.get('application-identifier')})",
                            "output main executable entitlements are missing a usable application-identifier key",
                        )
                    except PipelineError as exc:
                        out_ent = None
                        v.fail(f"output main executable entitlements unavailable: {exc}")
            finally:
                out_main.unlink(missing_ok=True)

        dylib_zi = out_by_name.get(dylib_zip_path)
        if dylib_zi is None:
            v.fail(f"output IPA missing dylib entry: {dylib_zip_path}")
        else:
            _check_regular_0755_entry(dylib_zi, "dylib", v)
            dylib_tmp = tmp_dir / dylib_name
            try:
                common.extract_zip_entry(zf, dylib_zip_path, dylib_tmp)
                rc, check_output = common.run_check_dylib(dylib_tmp, load_path)
                if rc == 0:
                    v.check(
                        True,
                        f"dylib passes check-dylib.sh (arm64 dylib, install name {load_path}, no substrate)",
                        "",
                    )
                else:
                    v.fail(f"dylib failed check-dylib.sh:\n{check_output.rstrip()}")
            except Exception as exc:
                v.fail(f"failed to extract/check dylib: {exc}")

        if source_path is not None:
            try:
                with zipfile.ZipFile(source_path, "r") as szf:
                    src_infos = szf.infolist()
                    src_names = [zi.filename for zi in src_infos]
                    src_by_name = {zi.filename: zi for zi in src_infos}

                    src_plist = None
                    if info_zip_path in src_by_name:
                        src_plist = parse_plist_entry(szf, src_by_name[info_zip_path])
                    if src_plist is None:
                        v.fail(f"source Info.plist missing or unreadable: {info_zip_path}")
                    else:
                        _verify_plist_pinned(src_plist, cfg, "source", v)
                        if out_plist is not None:
                            v.check(
                                out_plist.get("CFBundleShortVersionString")
                                == src_plist.get("CFBundleShortVersionString"),
                                f"CFBundleShortVersionString unchanged "
                                f"({src_plist.get('CFBundleShortVersionString')})",
                                "CFBundleShortVersionString changed: "
                                f"source {src_plist.get('CFBundleShortVersionString')!r}, "
                                f"output {out_plist.get('CFBundleShortVersionString')!r}",
                            )
                            v.check(
                                out_plist.get("CFBundleExecutable") == src_plist.get("CFBundleExecutable"),
                                f"CFBundleExecutable unchanged ({src_plist.get('CFBundleExecutable')})",
                                "CFBundleExecutable changed: "
                                f"source {src_plist.get('CFBundleExecutable')!r}, "
                                f"output {out_plist.get('CFBundleExecutable')!r}",
                            )
                            v.check(
                                zf.comment == szf.comment,
                                f"zip comment preserved ({len(zf.comment)} bytes)",
                                f"zip comment changed: source {szf.comment!r}, output {zf.comment!r}",
                            )

                    src_main_zi = src_by_name.get(exec_zip_path)
                    src_hash = None
                    src_ent = None
                    if src_main_zi is None:
                        v.fail(f"source IPA missing main executable entry: {exec_zip_path}")
                    else:
                        src_main = tmp_dir / "source-main-executable"
                        try:
                            try:
                                src_hash = extract_and_hash(szf, src_main_zi, src_main)
                            except Exception as exc:
                                v.fail(f"failed to extract source main executable: {exc}")
                                src_hash = None
                            if src_hash is not None:
                                try:
                                    _raw, src_ent = common.extract_entitlements(src_main, LDID)
                                except PipelineError as exc:
                                    src_ent = None
                                    v.fail(f"source main executable entitlements unavailable: {exc}")
                        finally:
                            src_main.unlink(missing_ok=True)
                    if out_ent is not None and src_ent is not None:
                        v.check(
                            common.entitlements_equal(out_ent, src_ent),
                            f"main executable entitlements equal source ({len(out_ent)} keys, typed comparison)",
                            "main executable entitlements differ from source: "
                            + common.describe_entitlement_diff(src_ent, out_ent),
                        )
                    else:
                        v.fail("cannot compare main executable entitlements (missing output or source entitlements)")
                    if out_hash is not None and src_hash is not None:
                        v.check(
                            out_hash != src_hash,
                            f"main executable bytes changed vs source "
                            f"(sha256 {out_hash[:16]}... != {src_hash[:16]}...)",
                            "main executable bytes are identical to source",
                        )

                    v.check(
                        dylib_zip_path not in src_by_name,
                        f"source IPA has no pre-existing {dylib_zip_path}",
                        f"source IPA already contains {dylib_zip_path}; input was not pristine",
                    )
                    out_set = set(out_names)
                    src_set = set(src_names)
                    expected_set = src_set | {dylib_zip_path}
                    added = sorted(out_set - src_set)
                    missing = sorted(src_set - out_set)
                    v.check(
                        out_set == expected_set and len(out_names) == len(src_names) + 1,
                        f"output entry set equals source entries + 1 new dylib "
                        f"({len(src_names)} -> {len(out_names)})",
                        f"entry set mismatch (added={added[:5]}, missing={missing[:5]}, "
                        f"source={len(src_names)}, output={len(out_names)})",
                    )

                    mismatches = []
                    compared = 0
                    for szi in src_infos:
                        if szi.filename == exec_zip_path:
                            continue
                        ozi = out_by_name.get(szi.filename)
                        if ozi is None:
                            mismatches.append(f"{szi.filename}: missing")
                            continue
                        for field in PRESERVED_ZIP_FIELDS:
                            if getattr(szi, field) != getattr(ozi, field):
                                mismatches.append(
                                    f"{szi.filename}: {field} "
                                    f"{getattr(szi, field)!r} != {getattr(ozi, field)!r}"
                                )
                                break
                        compared += 1
                    v.check(
                        not mismatches,
                        f"all {compared} unmodified entries preserve uncompressed size/CRC and ZipInfo "
                        f"fields ({', '.join(PRESERVED_ZIP_FIELDS)}); compressed streams and flag_bits "
                        "are re-encoded and not compared",
                        f"{len(mismatches)} unmodified entries differ in preserved fields/content: "
                        f"{mismatches[:5]}",
                    )

                    if args.app == "tiktok":
                        core_out = out_by_name.get(MUSICALLY_CORE_ZIP)
                        core_src = src_by_name.get(MUSICALLY_CORE_ZIP)
                        if core_out is None or core_src is None:
                            v.fail(
                                "MusicallyCore entry missing "
                                f"(source={core_src is not None}, output={core_out is not None})"
                            )
                        else:
                            v.check(
                                core_out.file_size == core_src.file_size
                                and core_out.CRC == core_src.CRC,
                                f"MusicallyCore entry uncompressed size/CRC match source "
                                f"({core_src.file_size} bytes, CRC {core_src.CRC:08x})",
                                "MusicallyCore entry size/CRC changed: "
                                f"source {core_src.file_size}/{core_src.CRC:08x}, "
                                f"output {core_out.file_size}/{core_out.CRC:08x}",
                            )
                            try:
                                core_out_hash = hash_zip_entry(zf, core_out)
                                core_src_hash = hash_zip_entry(szf, core_src)
                                v.check(
                                    core_out_hash == core_src_hash,
                                    f"MusicallyCore uncompressed bytes unchanged "
                                    f"(sha256 {core_out_hash})",
                                    "MusicallyCore bytes differ: "
                                    f"source {core_src_hash}, output {core_out_hash}",
                                )
                            except Exception as exc:
                                v.fail(f"failed to hash MusicallyCore entry: {exc}")
            except zipfile.BadZipFile as exc:
                v.fail(f"source IPA is not a readable zip archive: {source_path}: {exc}")


def verify(args, v: Verifier) -> None:
    if not args.app:
        raise PipelineError("--app is required (instagram or tiktok)")
    if not args.ipa:
        raise PipelineError("--ipa is required")
    cfg = common.get_app_config(args.app)
    common.ensure_pipeline_tools()

    ipa_path = Path(args.ipa).expanduser()
    if not ipa_path.exists():
        raise PipelineError(f"output IPA not found: {ipa_path}")
    if not ipa_path.is_file():
        raise PipelineError(f"output IPA is not a regular file: {ipa_path}")
    ipa_path = ipa_path.resolve()

    dylib_name = args.dylib_name if args.dylib_name else cfg["default_dylib"]
    if (
        not dylib_name
        or "/" in dylib_name
        or "\\" in dylib_name
        or not dylib_name.endswith(".dylib")
        or dylib_name == ".dylib"
    ):
        raise PipelineError(f"invalid --dylib-name (must be a basename ending .dylib): {dylib_name!r}")

    if args.source_ipa:
        source_path = Path(args.source_ipa).expanduser()
        if not source_path.exists():
            raise PipelineError(f"source IPA not found: {source_path}")
        if not source_path.is_file():
            raise PipelineError(f"source IPA is not a regular file: {source_path}")
        source_path = source_path.resolve()
    else:
        candidate = REPO_ROOT / cfg["default_ipa"]
        source_path = candidate.resolve() if candidate.is_file() else None
    if source_path is not None and source_path == ipa_path:
        raise PipelineError("source IPA and output IPA are the same file")

    print(f"Verifying {cfg['name']} artifact: {ipa_path}")
    if source_path is not None:
        print(f"Source IPA: {source_path}")
    else:
        v.skip("source IPA not found; skipping source comparisons")

    tmp_dir = common.make_temp_dir("nosocials-verify-")
    try:
        _verify_body(args, v, cfg, ipa_path, source_path, dylib_name, tmp_dir)
    except BaseException:
        try:
            common.remove_builder_dir(tmp_dir)
        except PipelineError as cleanup_exc:
            v.fail(str(cleanup_exc))
        raise
    else:
        try:
            common.remove_builder_dir(tmp_dir)
        except PipelineError as cleanup_exc:
            v.fail(str(cleanup_exc))


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    verifier = Verifier()
    try:
        verify(args, verifier)
    except PipelineError as exc:
        verifier.fail(str(exc))
    except zipfile.BadZipFile as exc:
        verifier.fail(f"output IPA is not a readable zip archive: {exc}")
    except KeyboardInterrupt:
        verifier.fail("interrupted")
        print(f"Summary: {verifier.passed} passed, {verifier.failed} failed")
        print(f"RESULT: FAIL ({verifier.failed} failed)")
        return 130
    except Exception as exc:
        verifier.fail(f"unexpected error: {type(exc).__name__}: {exc}")
    print(f"Summary: {verifier.passed} passed, {verifier.failed} failed")
    if verifier.failed == 0:
        print("RESULT: PASS")
        return 0
    print(f"RESULT: FAIL ({verifier.failed} failed)")
    return 1


if __name__ == "__main__":
    sys.exit(main())
