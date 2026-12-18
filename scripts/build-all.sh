#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

START_SECONDS="$(date +%s)"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

trap 'echo "BUILD ALL FAILED (line $LINENO): $BASH_COMMAND" >&2' ERR

IG_DYLIB="tweaks/instagram/.theos/obj/NoSocialsInstagram.dylib"
TT_DYLIB="tweaks/tiktok/.theos/obj/NoSocialsTikTok.dylib"
IG_IPA="build/NoSocialsInstagram.ipa"
TT_IPA="build/NoSocialsTikTok.ipa"

echo "==> Toolchain check"
bash scripts/setup-toolchain.sh --check

echo "==> Clean build Instagram tweak"
make -C tweaks/instagram clean
make -C tweaks/instagram
[ -f "$IG_DYLIB" ] || fail "missing Instagram dylib: $IG_DYLIB"
bash scripts/check-dylib.sh "$IG_DYLIB"

echo "==> Clean build TikTok tweak"
make -C tweaks/tiktok clean
make -C tweaks/tiktok
[ -f "$TT_DYLIB" ] || fail "missing TikTok dylib: $TT_DYLIB"
bash scripts/check-dylib.sh "$TT_DYLIB"

echo "==> Build Instagram IPA"
python3 scripts/build-ipa.py --app instagram --dylib "$IG_DYLIB" --output "$IG_IPA"

echo "==> Verify Instagram IPA"
python3 scripts/verify-artifacts.py --app instagram --ipa "$IG_IPA"

echo "==> Build TikTok IPA"
python3 scripts/build-ipa.py --app tiktok --dylib "$TT_DYLIB" --output "$TT_IPA"

echo "==> Verify TikTok IPA"
python3 scripts/verify-artifacts.py --app tiktok --ipa "$TT_IPA"

echo "==> Artifacts"
for ipa in "$IG_IPA" "$TT_IPA"; do
    [ -f "$ipa" ] || fail "missing artifact: $ipa"
    size="$(stat -c '%s' "$ipa")"
    hash="$(sha256sum "$ipa" | awk '{print $1}')"
    printf '%s\n  size:   %s bytes\n  sha256: %s\n' "$ipa" "$size" "$hash"
done

END_SECONDS="$(date +%s)"
echo "==> Total elapsed: $((END_SECONDS - START_SECONDS))s"
echo "BUILD ALL PASSED"
