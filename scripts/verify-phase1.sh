#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

echo "==> Syntax check scripts"
bash -n scripts/setup-toolchain.sh
bash -n scripts/check-dylib.sh
bash -n scripts/verify-phase1.sh

echo "==> Toolchain check"
bash scripts/setup-toolchain.sh --check

echo "==> Project management JSON"
python3 -m json.tool project-management/state.json >/dev/null
python3 -m json.tool project-management/TASKS.json >/dev/null
echo "PASS: state.json and TASKS.json are valid JSON"

echo "==> Required files"
for f in \
    .gitignore \
    AGENTS.md \
    README.md \
    docs/REQUIREMENTS.md \
    docs/FEASIBILITY.md \
    project-management/state.json \
    project-management/TASKS.json \
    shared/include/NSRuntime.h \
    shared/src/NSRuntime.m \
    tests/smoke/Makefile \
    tests/smoke/Smoke.m \
    scripts/setup-toolchain.sh \
    scripts/check-dylib.sh; do
    if [ ! -f "$f" ]; then
        echo "FAIL: missing $f" >&2
        exit 1
    fi
done
echo "PASS: all Phase 1 files present"

echo "==> Clean smoke build (arm64)"
echo "NOTE: Phase 1 verification on Linux covers compile/link/static checks only."
echo "NOTE: NoSocialsSmoke's constructor self-check runs when the dylib is loaded by the ObjC runtime (device); it is not executed on this host."
make -C tests/smoke clean >/dev/null
make -C tests/smoke

stray="$(find tests/smoke -path 'tests/smoke/.theos/obj' -prune -o \( -name '*.o' -o -name '*.stamp' \) -print)"
if [ -n "$stray" ]; then
    echo "FAIL: stray build artifacts outside tests/smoke/.theos/obj:" >&2
    printf '%s\n' "$stray" >&2
    exit 1
fi
echo "PASS: no stray objects/stamps outside tests/smoke/.theos/obj"

echo "==> Dylib inspection"
bash scripts/check-dylib.sh tests/smoke/.theos/obj/NoSocialsSmoke.dylib

echo "==> Phase 1 verification PASSED"
