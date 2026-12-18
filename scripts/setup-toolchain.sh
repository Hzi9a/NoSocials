#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
THEOS_DIR="$REPO_ROOT/.tooling/theos"
THEOS_URL="https://github.com/theos/theos"
TOOLCHAIN_URL="https://github.com/L1ghtmann/llvm-project/releases/download/test-210562a/iOSToolchain-x86_64.tar.xz"
TOOLCHAIN_BIN="$THEOS_DIR/toolchain/linux/iphone/bin"
SDK_URL="https://github.com/theos/sdks/releases/download/master-146e41f/iPhoneOS16.5.sdk.tar.xz"
SDK_NAME="iPhoneOS16.5.sdk"
SDK_DIR="$THEOS_DIR/sdks/$SDK_NAME"

usage() {
    cat <<'EOF'
Usage: scripts/setup-toolchain.sh [--check]

Without options, installs any missing pieces of the repo-local Linux iOS
toolchain into .tooling/theos, then verifies it.

  --check   verify only; exit non-zero if anything is missing
  -h, --help

Pinned sources:
  Theos:     https://github.com/theos/theos
  Toolchain: https://github.com/L1ghtmann/llvm-project/releases/download/test-210562a/iOSToolchain-x86_64.tar.xz
  SDK:       https://github.com/theos/sdks/releases/download/master-146e41f/iPhoneOS16.5.sdk.tar.xz
EOF
}

CHECK_ONLY=0
case "${1:-}" in
    "")
        ;;
    --check)
        CHECK_ONLY=1
        ;;
    -h|--help)
        usage
        exit 0
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac

TMP_DIR=""
cleanup() {
    if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

ensure_tmp() {
    if [ -z "$TMP_DIR" ]; then
        TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/nosocials-setup.XXXXXX")"
    fi
}

download() {
    local url="$1" dest="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$dest" "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -O "$dest" "$url"
    else
        echo "ERROR: curl or wget is required to download $url" >&2
        return 1
    fi
}

install_theos() {
    if [ -f "$THEOS_DIR/makefiles/common.mk" ]; then
        return 0
    fi
    if ! command -v git >/dev/null 2>&1; then
        echo "ERROR: git is required to clone Theos" >&2
        return 1
    fi
    if [ -e "$THEOS_DIR" ] && [ -n "$(ls -A "$THEOS_DIR" 2>/dev/null || true)" ]; then
        echo "ERROR: $THEOS_DIR exists but is not a Theos checkout; remove it and retry" >&2
        return 1
    fi
    ensure_tmp
    echo ">> Cloning Theos into $THEOS_DIR"
    git clone --recursive "$THEOS_URL" "$TMP_DIR/theos"
    mkdir -p "$(dirname "$THEOS_DIR")"
    rmdir "$THEOS_DIR" 2>/dev/null || true
    mv "$TMP_DIR/theos" "$THEOS_DIR"
    echo ">> Theos cloned"
}

install_toolchain() {
    if [ -x "$TOOLCHAIN_BIN/clang" ] && [ -x "$TOOLCHAIN_BIN/ldid" ]; then
        return 0
    fi
    install_theos
    mkdir -p "$THEOS_DIR/toolchain"
    ensure_tmp
    local archive="$TMP_DIR/iOSToolchain-x86_64.tar.xz"
    echo ">> Downloading iOS toolchain"
    download "$TOOLCHAIN_URL" "$archive"
    echo ">> Extracting toolchain into $THEOS_DIR/toolchain"
    tar -xJf "$archive" -C "$THEOS_DIR/toolchain"
    rm -f "$archive"
}

install_sdk() {
    if [ -f "$SDK_DIR/SDKSettings.json" ] && [ -d "$SDK_DIR/usr/include" ]; then
        return 0
    fi
    install_theos
    mkdir -p "$THEOS_DIR/sdks"
    ensure_tmp
    local archive="$TMP_DIR/$SDK_NAME.tar.xz"
    echo ">> Downloading $SDK_NAME"
    download "$SDK_URL" "$archive"
    echo ">> Extracting $SDK_NAME into $THEOS_DIR/sdks"
    tar -xJf "$archive" -C "$THEOS_DIR/sdks"
    rm -f "$archive"
}

run_checks() {
    local failures=0
    local tool

    echo "NoSocials toolchain check"
    echo "  repo:      $REPO_ROOT"
    echo "  THEOS:     $THEOS_DIR"
    echo "  toolchain: $TOOLCHAIN_BIN"
    echo "  SDK dir:   $SDK_DIR"

    if [ -f "$THEOS_DIR/makefiles/common.mk" ]; then
        if [ -d "$THEOS_DIR/.git" ] && command -v git >/dev/null 2>&1; then
            local theos_rev
            theos_rev="$(git -C "$THEOS_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
            echo "PASS: Theos checkout present (git $theos_rev)"
        else
            echo "PASS: Theos makefiles present"
        fi
    else
        echo "FAIL: Theos checkout missing at $THEOS_DIR (missing makefiles/common.mk)" >&2
        failures=$((failures + 1))
    fi

    for tool in clang ld ldid otool llvm-nm; do
        if [ -x "$TOOLCHAIN_BIN/$tool" ]; then
            echo "PASS: toolchain binary present: $tool"
        else
            echo "FAIL: toolchain binary missing: $TOOLCHAIN_BIN/$tool" >&2
            failures=$((failures + 1))
        fi
    done

    if [ -x "$TOOLCHAIN_BIN/clang" ]; then
        local clang_version
        if clang_version="$("$TOOLCHAIN_BIN/clang" --version 2>/dev/null | head -n 1)" && [ -n "$clang_version" ]; then
            echo "PASS: clang version: $clang_version"
        else
            echo "FAIL: clang does not run: $TOOLCHAIN_BIN/clang --version" >&2
            failures=$((failures + 1))
        fi
    fi

    if [ -x "$TOOLCHAIN_BIN/ldid" ]; then
        if "$TOOLCHAIN_BIN/ldid" -h >/dev/null 2>&1; then
            echo "PASS: ldid runs: $TOOLCHAIN_BIN/ldid"
        else
            echo "FAIL: ldid does not run: $TOOLCHAIN_BIN/ldid -h" >&2
            failures=$((failures + 1))
        fi
    fi

    if [ -f "$SDK_DIR/SDKSettings.json" ] && [ -d "$SDK_DIR/usr/include" ]; then
        local sdk_version="unknown"
        if command -v python3 >/dev/null 2>&1; then
            sdk_version="$(python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print("%s (%s)" % (d.get("Version", "?"), d.get("CanonicalName", "?")))' "$SDK_DIR/SDKSettings.json" 2>/dev/null || echo "unknown")"
        fi
        echo "PASS: SDK $SDK_NAME present (SDK Version $sdk_version)"
    else
        echo "FAIL: SDK $SDK_NAME missing at $SDK_DIR" >&2
        failures=$((failures + 1))
    fi

    if [ "$failures" -eq 0 ]; then
        echo "RESULT: PASS (toolchain ready)"
        return 0
    fi
    echo "RESULT: FAIL ($failures check(s) failed)"
    return 1
}

if [ "$CHECK_ONLY" -eq 1 ]; then
    run_checks
else
    install_theos
    install_toolchain
    install_sdk
    run_checks
fi
