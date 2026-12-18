#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

KEEP="${PIPELINE_POC_KEEP:-0}"
SMOKE_DYLIB="tests/smoke/.theos/obj/NoSocialsSmoke.dylib"
IG_IN="ipas/com.burbn.instagram_459.1.0.decrypted.ipa"
TT_IN="ipas/com.zhiliaoapp.musically_48.2.0.decrypted.ipa"

if [ ! -f "$SMOKE_DYLIB" ]; then
    echo "==> Building smoke dylib"
    make -C tests/smoke >/dev/null
fi
if [ ! -f "$SMOKE_DYLIB" ]; then
    echo "FAIL: smoke dylib missing: $SMOKE_DYLIB" >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/nosocials-p2.XXXXXX")"
cleanup() {
    if [ "$KEEP" != "1" ] && [ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ]; then
        rm -rf "$TMP_DIR" || echo "ERROR: failed to remove temp directory $TMP_DIR (remove manually)" >&2
    fi
}
trap cleanup EXIT

echo "==> Pipeline PoC temp dir: $TMP_DIR"
sha256sum "$IG_IN" "$TT_IN" > "$TMP_DIR/inputs.before.sha256"

echo "==> Running pipeline unit tests"
python3 -m unittest discover -s tests/pipeline -p 'test_*.py'

elapsed_ms() {
    local start="$1" end="$2"
    echo "$(( (end - start) / 1000000 ))"
}

echo "==> Negative check: dylib basename does not match install name"
WRONG_DYLIB="$TMP_DIR/WrongName.dylib"
cp "$SMOKE_DYLIB" "$WRONG_DYLIB"
NEG_OUT="$TMP_DIR/neg-wrong-dylib.ipa"
set +e
NEG_LOG="$(python3 scripts/build-ipa.py --app instagram --dylib "$WRONG_DYLIB" --output "$NEG_OUT" 2>&1)"
NEG_RC=$?
set -e
if [ "$NEG_RC" -eq 0 ]; then
    echo "FAIL: build-ipa.py accepted a dylib whose install name does not match its basename" >&2
    exit 1
fi
if [ -e "$NEG_OUT" ]; then
    echo "FAIL: failed build left a partial output file: $NEG_OUT" >&2
    exit 1
fi
printf 'PASS: build-ipa.py rejected mismatched dylib basename/install name (exit %s)\n' "$NEG_RC"
printf '%s\n' "$NEG_LOG" | sed 's/^/    /'

echo "==> Negative check: missing input IPA"
NEG_MISSING_OUT="$TMP_DIR/neg-missing-input.ipa"
set +e
NEG_LOG2="$(python3 scripts/build-ipa.py --app instagram --dylib "$SMOKE_DYLIB" \
    --input-ipa "$TMP_DIR/does-not-exist.ipa" --output "$NEG_MISSING_OUT" 2>&1)"
NEG_RC2=$?
set -e
if [ "$NEG_RC2" -eq 0 ]; then
    echo "FAIL: build-ipa.py accepted a missing input IPA" >&2
    exit 1
fi
if [ -e "$NEG_MISSING_OUT" ]; then
    echo "FAIL: failed build left a partial output file: $NEG_MISSING_OUT" >&2
    exit 1
fi
printf 'PASS: build-ipa.py rejected missing input IPA cleanly (exit %s)\n' "$NEG_RC2"
printf '%s\n' "$NEG_LOG2" | sed 's/^/    /'

echo "==> Negative check: --work-dir inside ipas/ refused without creating anything"
IPAS_GUARD="ipas/pipeline-poc-workdir-must-not-exist"
if [ -e "$IPAS_GUARD" ] || [ -L "$IPAS_GUARD" ]; then
    echo "FAIL: guard path already exists: $IPAS_GUARD" >&2
    exit 1
fi
NEG_WD_OUT="$TMP_DIR/neg-workdir-ipas.ipa"
set +e
NEG_LOG3="$(python3 scripts/build-ipa.py --app instagram --dylib "$SMOKE_DYLIB" \
    --work-dir "$IPAS_GUARD" --output "$NEG_WD_OUT" 2>&1)"
NEG_RC3=$?
set -e
if [ "$NEG_RC3" -eq 0 ]; then
    echo "FAIL: build-ipa.py accepted --work-dir inside ipas/" >&2
    exit 1
fi
if [ -e "$IPAS_GUARD" ] || [ -L "$IPAS_GUARD" ]; then
    echo "FAIL: rejected --work-dir was created inside ipas/: $IPAS_GUARD" >&2
    exit 1
fi
if [ -e "$NEG_WD_OUT" ]; then
    echo "FAIL: failed build left a partial output file: $NEG_WD_OUT" >&2
    exit 1
fi
printf 'PASS: build-ipa.py refused --work-dir inside ipas/ without creating it (exit %s)\n' "$NEG_RC3"
printf '%s\n' "$NEG_LOG3" | sed 's/^/    /'

echo "==> Negative check: --output inside --work-dir refused without creating anything"
NEG_WORKDIR="$TMP_DIR/poc-workdir-must-not-exist"
NEG_INSIDE_OUT="$NEG_WORKDIR/out.ipa"
set +e
NEG_LOG4="$(python3 scripts/build-ipa.py --app instagram --dylib "$SMOKE_DYLIB" \
    --work-dir "$NEG_WORKDIR" --output "$NEG_INSIDE_OUT" 2>&1)"
NEG_RC4=$?
set -e
if [ "$NEG_RC4" -eq 0 ]; then
    echo "FAIL: build-ipa.py accepted --output inside --work-dir" >&2
    exit 1
fi
if [ -e "$NEG_WORKDIR" ] || [ -e "$NEG_INSIDE_OUT" ]; then
    echo "FAIL: rejected --work-dir/--output pair created files: $NEG_WORKDIR" >&2
    exit 1
fi
printf 'PASS: build-ipa.py refused --output inside --work-dir without creating it (exit %s)\n' "$NEG_RC4"
printf '%s\n' "$NEG_LOG4" | sed 's/^/    /'

echo "==> Negative check: wrong pinned Info.plist version rejected"
BAD_IPA="$TMP_DIR/bad-version.ipa"
python3 - "$BAD_IPA" <<'PY'
import plistlib, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as zf:
    zf.writestr("Payload/Instagram.app/Info.plist", plistlib.dumps({
        "CFBundleIdentifier": "com.burbn.instagram",
        "CFBundleShortVersionString": "999.0.0",
        "CFBundleExecutable": "Instagram",
    }))
    zf.writestr("Payload/Instagram.app/Instagram", b"not-a-macho")
PY
NEG_BADVER_OUT="$TMP_DIR/neg-bad-version.ipa"
set +e
NEG_LOG5="$(python3 scripts/build-ipa.py --app instagram --dylib "$SMOKE_DYLIB" \
    --input-ipa "$BAD_IPA" --output "$NEG_BADVER_OUT" 2>&1)"
NEG_RC5=$?
set -e
if [ "$NEG_RC5" -eq 0 ]; then
    echo "FAIL: build-ipa.py accepted an IPA with wrong pinned version" >&2
    exit 1
fi
if [ -e "$NEG_BADVER_OUT" ]; then
    echo "FAIL: failed build left a partial output file: $NEG_BADVER_OUT" >&2
    exit 1
fi
if ! printf '%s\n' "$NEG_LOG5" | grep -q 'CFBundleShortVersionString'; then
    echo "FAIL: wrong-version rejection did not mention CFBundleShortVersionString" >&2
    printf '%s\n' "$NEG_LOG5" >&2
    exit 1
fi
printf 'PASS: build-ipa.py rejected wrong pinned Info.plist version (exit %s)\n' "$NEG_RC5"
printf '%s\n' "$NEG_LOG5" | sed 's/^/    /'

if find "$TMP_DIR" -maxdepth 1 -name 'neg-*' -print -quit | grep -q .; then
    echo "FAIL: negative checks left output files in $TMP_DIR" >&2
    exit 1
fi

run_app() {
    local app="$1"
    local input="$2"
    local out="$TMP_DIR/NoSocials-${app}-smoke.ipa"
    local start_ns end_ns ms

    echo "==> Building $app smoke IPA"
    start_ns="$(date +%s%N)"
    python3 scripts/build-ipa.py --app "$app" --dylib "$SMOKE_DYLIB" \
        --input-ipa "$input" --output "$out"
    end_ns="$(date +%s%N)"
    ms="$(elapsed_ms "$start_ns" "$end_ns")"
    echo "==> Built $app in $((ms / 1000)).$((ms % 1000 / 100))s; size $(stat -c '%s' "$out") bytes"

    echo "==> Verifying $app smoke IPA"
    start_ns="$(date +%s%N)"
    python3 scripts/verify-artifacts.py --app "$app" --ipa "$out" \
        --dylib-name NoSocialsSmoke.dylib --source-ipa "$input"
    end_ns="$(date +%s%N)"
    ms="$(elapsed_ms "$start_ns" "$end_ns")"
    echo "==> Verified $app in $((ms / 1000)).$((ms % 1000 / 100))s"
}

run_app instagram "$IG_IN"
run_app tiktok "$TT_IN"

echo "==> Confirming input IPA SHA-256 values are unchanged"
sha256sum -c "$TMP_DIR/inputs.before.sha256"

echo "==> Confirming pipeline work directories were cleaned"
if [ -d build/tmp ] && find build/tmp -maxdepth 1 \
    \( -name 'nosocials-build-*' -o -name 'nosocials-verify-*' \) -print -quit | grep -q .; then
    echo "FAIL: leftover pipeline work directory under build/tmp" >&2
    exit 1
fi
echo "PASS: no leftover pipeline work directories under build/tmp"

if [ "$KEEP" = "1" ]; then
    echo "PIPELINE_POC_KEEP=1: keeping outputs under $TMP_DIR"
    trap - EXIT
else
    rm -rf "$TMP_DIR"
    trap - EXIT
    if [ -e "$TMP_DIR" ]; then
        echo "FAIL: temp workspace still exists after cleanup: $TMP_DIR" >&2
        exit 1
    fi
    echo "==> Removed temp workspace $TMP_DIR"
fi

echo "PASS: Phase 2 pipeline PoC passed for Instagram and TikTok (smoke dylib)"
