#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

START_SECONDS="$(date +%s)"
RUN_PIPELINE_POC="${RUN_PIPELINE_POC:-0}"

IG_INPUT="ipas/com.burbn.instagram_459.1.0.decrypted.ipa"
TT_INPUT="ipas/com.zhiliaoapp.musically_48.2.0.decrypted.ipa"
IG_INPUT_SHA256="abbcdc663b2e3e2b3dafdb1b6d8149a93c8f1bb5ad20d539558f439aaae5767f"
TT_INPUT_SHA256="7a441cc9a4514079c7330be689fdb9ce7a777862e89b31b54d38297f3672b54a"
IG_IPA="build/NoSocialsInstagram.ipa"
TT_IPA="build/NoSocialsTikTok.ipa"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

trap 'echo "VERIFY ALL FAILED (line $LINENO): $BASH_COMMAND" >&2' ERR

echo "==> Shell syntax checks"
for f in scripts/*.sh tests/pipeline/*.sh; do
    bash -n "$f"
done
echo "PASS: bash -n on scripts/*.sh and tests/pipeline/*.sh"

echo "==> Python compile checks"
python3 -m py_compile scripts/*.py tests/pipeline/*.py
echo "PASS: py_compile on scripts/*.py and tests/pipeline/*.py"

echo "==> Toolchain check"
bash scripts/setup-toolchain.sh --check

echo "==> Pipeline unit tests"
python3 -m unittest discover -s tests/pipeline -p 'test_*.py'

echo "==> Phase 1 verification (smoke build, JSON, toolchain, checks)"
bash scripts/verify-phase1.sh

echo "==> Full tweak + IPA build and artifact verification"
bash scripts/build-all.sh

echo "==> Independent re-verification of final IPAs"
python3 scripts/verify-artifacts.py --app instagram --ipa "$IG_IPA"
python3 scripts/verify-artifacts.py --app tiktok --ipa "$TT_IPA"

echo "==> Private input IPA integrity"
check_input_hash() {
    local path="$1" expected="$2" actual
    [ -f "$path" ] || fail "missing input IPA: $path"
    actual="$(sha256sum "$path" | awk '{print $1}')"
    if [ "$actual" != "$expected" ]; then
        fail "input IPA changed: $path (expected $expected, got $actual)"
    fi
    echo "PASS: unchanged: $path"
}
check_input_hash "$IG_INPUT" "$IG_INPUT_SHA256"
check_input_hash "$TT_INPUT" "$TT_INPUT_SHA256"

unexpected_ipas="$(find ipas -mindepth 1 -maxdepth 1 \
    ! -name "$(basename "$IG_INPUT")" \
    ! -name "$(basename "$TT_INPUT")" -print)"
if [ -n "$unexpected_ipas" ]; then
    fail "unexpected entries in ipas/: $unexpected_ipas"
fi
echo "PASS: ipas/ contains only the two pinned inputs"

echo "==> Project management JSON validity"
python3 -m json.tool project-management/state.json >/dev/null
python3 -m json.tool project-management/TASKS.json >/dev/null
echo "PASS: state.json and TASKS.json are valid JSON"

echo "==> Repository hygiene"
stray="$(find tests/smoke tweaks -path '*/.theos/obj' -prune -o \
    \( -name '*.o' -o -name '*.stamp' \) -print)"
if [ -n "$stray" ]; then
    fail "stray object/stamp files outside .theos/obj: $stray"
fi
echo "PASS: no stray .o/.stamp outside .theos/obj"

stray_shared="$(find tweaks tests/smoke \
    \( -path '*/.theos/shared' -o -path '*/shared' \) -print)"
if [ -n "$stray_shared" ]; then
    fail "stray shared-source build directories: $stray_shared"
fi
echo "PASS: no stray shared-source build directories"

if [ -d build/tmp ] && [ -n "$(find build/tmp -mindepth 1 -print -quit)" ]; then
    fail "leftover files under build/tmp: $(find build/tmp -mindepth 1 -maxdepth 1 -print)"
fi
echo "PASS: build/tmp has no leftover content"

stray_tmp_dirs="$(find . \( -path ./.tooling -o -path ./ipas \) -prune -o \
    -type d -name 'nosocials-*' -print)"
if [ -n "$stray_tmp_dirs" ]; then
    fail "leftover temporary directories in repo: $stray_tmp_dirs"
fi
echo "PASS: no leftover temp directories in repo"

source_files=()
while IFS= read -r f; do
    source_files+=("$f")
done < <(find tweaks shared -path '*/.theos' -prune -o -type f \
    \( -name '*.m' -o -name '*.h' -o -name 'Makefile' \) -print | sort)
if [ "${#source_files[@]}" -eq 0 ]; then
    fail "no tweak/shared source files found for substrate/Logos check"
fi
if grep -EinH '%hook|substrate|cydia|mobilesubstrate|mshook|logos' "${source_files[@]}"; then
    fail "forbidden %hook/substrate/Cydia/Logos reference in tweaks/ or shared/ source"
fi
echo "PASS: no forbidden substrate/Logos usage in tweaks/ and shared/ source"

for ipa in "$IG_IPA" "$TT_IPA"; do
    [ -f "$ipa" ] || fail "missing artifact: $ipa"
done
extra_build="$(find build -mindepth 1 -maxdepth 1 \
    ! -name "$(basename "$IG_IPA")" \
    ! -name "$(basename "$TT_IPA")" \
    ! -name 'tmp' -print)"
if [ -n "$extra_build" ]; then
    fail "unexpected entries in build/: $extra_build"
fi
echo "PASS: build/ contains the two expected IPAs"

if [ "$RUN_PIPELINE_POC" = "1" ]; then
    echo "==> Pipeline PoC (RUN_PIPELINE_POC=1)"
    bash tests/pipeline/run_pipeline_poc.sh
else
    echo "==> Skipping optional pipeline PoC (set RUN_PIPELINE_POC=1 to include it)"
fi

echo "==> Final artifacts"
for ipa in "$IG_IPA" "$TT_IPA"; do
    size="$(stat -c '%s' "$ipa")"
    hash="$(sha256sum "$ipa" | awk '{print $1}')"
    printf '%s\n  size:   %s bytes\n  sha256: %s\n' "$ipa" "$size" "$hash"
done

END_SECONDS="$(date +%s)"
echo "==> Total elapsed: $((END_SECONDS - START_SECONDS))s"
echo "VERIFY ALL PASSED"
