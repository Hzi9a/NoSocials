#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLCHAIN_BIN="$REPO_ROOT/.tooling/theos/toolchain/linux/iphone/bin"
OTOOL="$TOOLCHAIN_BIN/otool"
NM="$TOOLCHAIN_BIN/llvm-nm"

usage() {
    echo "Usage: $0 <dylib> [expected-install-name]" >&2
    echo "  expected-install-name defaults to @executable_path/Frameworks/<basename>" >&2
}

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    usage
    exit 2
fi

DYLIB="$1"
EXPECTED_INSTALL_NAME="${2:-@executable_path/Frameworks/$(basename "$DYLIB")}"
failures=0

pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); }

if [ ! -f "$DYLIB" ]; then
    fail "file not found: $DYLIB"
    echo "RESULT: FAIL"
    exit 1
fi
pass "file exists: $DYLIB"

if [ ! -x "$OTOOL" ] || [ ! -x "$NM" ]; then
    fail "toolchain otool/llvm-nm missing under $TOOLCHAIN_BIN (run scripts/setup-toolchain.sh)"
    echo "RESULT: FAIL"
    exit 1
fi
pass "toolchain inspection tools available"

header="$("$OTOOL" -hv "$DYLIB" 2>/dev/null || true)"
if printf '%s\n' "$header" | grep -q 'MH_MAGIC_64' \
    && printf '%s\n' "$header" | grep -q 'ARM64' \
    && printf '%s\n' "$header" | grep -q 'DYLIB'; then
    pass "Mach-O 64-bit arm64 dylib"
else
    fail "not a Mach-O 64-bit arm64 dylib"
    printf '%s\n' "$header" | sed 's/^/      /'
fi

install_name="$("$OTOOL" -D "$DYLIB" 2>/dev/null | sed -n '2p' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' || true)"
if [ "$install_name" = "$EXPECTED_INSTALL_NAME" ]; then
    pass "install name: $install_name"
elif [ -z "$install_name" ]; then
    fail "install name missing (expected $EXPECTED_INSTALL_NAME)"
else
    fail "install name '$install_name' != expected '$EXPECTED_INSTALL_NAME'"
fi

libs="$("$OTOOL" -L "$DYLIB" 2>/dev/null | sed '1d' || true)"
bad_libs="$(printf '%s\n' "$libs" | grep -Ei 'substrate|cydia' || true)"
if [ -n "$bad_libs" ]; then
    fail "links substrate/Cydia library(s):"
    printf '%s\n' "$bad_libs" | sed 's/^/      /'
else
    pass "no libsubstrate/CydiaSubstrate/MobileSubstrate dependency"
fi

undefined="$("$NM" -u "$DYLIB" 2>/dev/null || true)"
bad_symbols="$(printf '%s\n' "$undefined" | grep -E '(^|_)MS[A-Z]|([Ss]ubstrate|[Cc]ydia)' || true)"
if [ -n "$bad_symbols" ]; then
    fail "undefined substrate symbols:"
    printf '%s\n' "$bad_symbols" | sed 's/^/      /'
else
    pass "no undefined substrate symbols"
fi

if [ "$failures" -eq 0 ]; then
    echo "RESULT: PASS ($DYLIB)"
    exit 0
fi
echo "RESULT: FAIL ($failures check(s) failed)"
exit 1
