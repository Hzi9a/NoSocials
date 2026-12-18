# NoSocials

NoSocials is a personal, local-only project that builds two self-contained Objective-C tweaks injected into decrypted IPAs of the real iOS apps **Instagram 459.1.0** and **TikTok 48.2.0**. The goal is a feed-free client: keep Messages/Inbox, Create/Shoot and Profile, remove feed/discovery surfaces, and install the resulting IPAs with TrollStore on a jailbroken **iPhone 8 Plus (iOS 16.0–16.6.1, arm64)**. Bundle IDs, app names and icons stay unchanged; there is no new backend and the apps use real accounts/servers.

## Current status

**Phase 1 — Foundation (complete, audited PASS).** Repository scaffolding, discovery documentation, the shared pure-ObjC runtime (`shared/`), the reproducible toolchain script and an arm64 smoke dylib exist and pass `scripts/verify-phase1.sh`.

**Phase 2 — IPA pipeline (complete, audited PASS).** `requirements-build.txt`, `scripts/build-ipa.py`, `scripts/verify-artifacts.py`, `scripts/ipa_common.py`, `tests/pipeline/test_ipa_common.py` and `tests/pipeline/run_pipeline_poc.sh` implement and verify offline dylib injection with LIEF (`LC_LOAD_DYLIB` on the arm64 slice), original-entitlement re-signing with `ldid`, streaming IPA repackaging and independent artifact verification. The PoC passed on both real IPAs with the smoke dylib; input IPA SHA-256 hashes stayed unchanged. Unmodified entries are decompressed and recompressed at deflate level 1: uncompressed bytes, sizes/CRCs and the listed ZipInfo fields are preserved, while compressed streams/sizes and `flag_bits` are not. `_CodeSignature/CodeResources` is left untouched and device behavior is unverified until Phase 6.

**Phase 3 — Instagram tweak (complete, audited PASS).** `tweaks/instagram/Makefile` and `tweaks/instagram/NoSocialsInstagram.m` build the arm64 `NoSocialsInstagram.dylib` using the shared `NSRuntime` helpers and pure ObjC runtime hooks (no Logos/substrate). The tweak filters main tab surfaces to DIRECT/DIRECT_INBOX/CREATE/PROFILE, disables tab swiping, forces cold launch to the Direct inbox, suppresses main feed/search/explore list data sources, filters suggested/upsell rows in the Direct inbox while keeping Notes and threads, restricts Direct shared-reel chaining to received media, and embeds Instagram's native Stories tray above the DM list (failure-safe logging leaves the inbox usable if init fails). On-device behavior is unverified until Phase 6; the compact-entry fallback is not implemented and will be revisited if device testing shows native tray embedding is unreliable.

**Phase 4 — TikTok tweak (complete, audited PASS).** `tweaks/tiktok/Makefile` and `tweaks/tiktok/NoSocialsTikTok.m` build the arm64 `NoSocialsTikTok.dylib` using the shared `NSRuntime` helpers and pure ObjC runtime hooks (no Logos/substrate). Hooks install lazily after launch via `NSRunAfterLaunch`, retrying every 0.5 s (up to 4 retries) until `TTKTabBarController`/`TTKTabBarManager` are registered from `MusicallyCore`. The tweak keeps only Shoot=2, Inbox=3 and Profile=4 tab types across the tab bar controller/manager/service and config initial tabs, blocks selecting/clicking removed tabs, forces cold launch to Inbox on the first appearance only, and best-effort blocks next-video entry points without touching the shared item's own playback/opening. Non-blocking audit findings (recorded for Phase 6 validation, no code changes): unknown/unreadable tab-item types are kept and all-filtered arrays fall back to the original; the cold-launch one-shot guard keys off first observed appearance rather than a launch timestamp; the `selectTabWithType:` responder check is `respondsToSelector:` only. `TTKInboxWidgetViewController` stays native/untouched. On-device behavior is unverified until Phase 6.

**Phase 5 — Integration and full verification (complete, audited PASS; 2026-12-18).** `scripts/build-all.sh` clean-builds both tweaks, checks each dylib, builds both IPAs and runs `verify-artifacts.py` on each. `scripts/verify-all.sh` runs the full check from syntax/compile/toolchain through unit tests, Phase 1 checks, `build-all.sh`, independent re-verification, input-integrity hashes, JSON validity and repository hygiene (~2.5 minutes). `docs/ON_DEVICE_TESTING.md` is the Phase 6 install/test/reporting handoff. Latest recorded run passed end to end (Instagram verifier 23 passed / 0 failed, TikTok 25 passed / 0 failed; sizes/hashes vary slightly between rebuilds; inputs unchanged).

**Phase 6 — On-device validation (in progress — awaiting owner device testing).** Install and test both IPAs on the jailbroken iPhone 8 Plus using [docs/ON_DEVICE_TESTING.md](docs/ON_DEVICE_TESTING.md). No modified IPA has been installed or launched on a device yet; runtime behavior, `_CodeSignature/CodeResources` acceptance and TrollStore installation are unverified.

## Public repository — source only

This repository contains **source code, scripts, tests and documentation only**. It does **not** include or distribute any TikTok/Instagram IPA, decrypted or modified. `ipas/`, `build/` and `.tooling/` are git-ignored and local. Building the modified IPAs requires your own decrypted input IPAs in `ipas/`; the modified IPAs stay local in `build/` for installation with TrollStore. Do not redistribute app binaries; client modification violates the apps' terms and risks account action.

## Repository layout

- `docs/REQUIREMENTS.md` — agreed requirements, per-app behavior, verified class/enum metadata, verification workflow.
- `docs/FEASIBILITY.md` — verified facts, assumptions, hypotheses, unknowns/limits and risks with sources/evidence.
- `docs/ON_DEVICE_TESTING.md` — Phase 6 handoff: target/limits, artifacts, TrollStore install, test checklist, reporting and known risks.
- `shared/` — `NSRuntime.h`/`NSRuntime.m`: single owner of hooking, logging and lazy-launch helpers (no substrate).
- `tweaks/instagram/` — Instagram arm64 tweak (`Makefile`, `NoSocialsInstagram.m`).
- `tweaks/tiktok/` — TikTok arm64 tweak (`Makefile`, `NoSocialsTikTok.m`).
- `tests/smoke/` — Theos arm64 smoke dylib that links and exercises the shared runtime.
- `tests/pipeline/` — pipeline unit tests (`test_ipa_common.py`) and real-IPA PoC (`run_pipeline_poc.sh`).
- `scripts/setup-toolchain.sh` — installs/verifies the repo-local Theos toolchain under `.tooling/theos` (`--check` verifies only).
- `scripts/check-dylib.sh` — verifies a dylib is an arm64 Mach-O dylib with the expected install name and no substrate dependency/symbols.
- `scripts/ipa_common.py` — shared stdlib helpers (app config, minimal Mach-O parser, `ldid`/`check-dylib.sh` wrappers).
- `scripts/build-ipa.py` — offline IPA builder: validates input/dylib, injects `LC_LOAD_DYLIB` with LIEF, re-signs with original entitlements via `ldid`, repackages atomically.
- `scripts/verify-artifacts.py` — independent artifact verifier (pinned bundle metadata, Mach-O/load commands/typed entitlements, dylib check, source entry/metadata preservation).
- `scripts/build-all.sh` — one-command clean build + verification of both tweaks and both IPAs.
- `scripts/verify-all.sh` — one-command full project verification (optional `RUN_PIPELINE_POC=1` also runs the pipeline PoC).
- `scripts/verify-phase1.sh` — runs all Phase 1 verification steps.
- `requirements-build.txt` — pinned build-time Python dependency (`lief==1.0.0`).
- `project-management/` — `state.json` and `TASKS.json` tracking phases, decisions and tasks.
- `ipas/` — private decrypted IPA inputs (read-only; ignored by git; never committed).
- `.tooling/` — repo-local Theos toolchain (ignored by git; recreated by `scripts/setup-toolchain.sh`).
- `build/` — gitignored final artifacts: `build/NoSocialsInstagram.ipa` and `build/NoSocialsTikTok.ipa` (for Phase 6).

## Hard limits

- Stock TrollStore supports iOS 14.0 beta 2–16.6.1, 16.7 RC and 17.0. **iPhone 13 on iOS 17.0.1+ cannot install via stock TrollStore**; this is a documented hard limit and is not solved in code. The target device is an iPhone 8 Plus (A11) on iOS 16.0–16.6.1, arm64.
- Official Instagram/TikTok APIs do not cover consumer DMs/Notes/general profile editing; NoSocials is a UI-only client modification with real accounts and no new backend. Client modification may violate ToS and risks account restrictions; private APIs can drift between app builds.
- Linux-only toolchain (Theos + pinned LLVM 11-based iOS toolchain + `iPhoneOS16.5.sdk`); no Mac/Xcode.
- Runtime behavior, code signing/`_CodeSignature/CodeResources` handling and TrollStore installation of modified IPAs have **not** been validated on a device yet (Phase 6). Phases 3–5 static verification covers both tweak dylibs and both patched IPAs on the host; `_CodeSignature/CodeResources` is copied unchanged from the source IPAs and is not regenerated.

## Quickstart

Prerequisites: Linux with `bash`, `git`, `curl` (or `wget`), `tar`, `xz`, `make`, `python3` (3.14 tested here) and `python3 -m pip`. No sudo is needed.

```bash
# Verify the repo-local toolchain (omit --check to download/extract missing pieces)
bash scripts/setup-toolchain.sh --check
# bash scripts/setup-toolchain.sh

# Install the pinned build-time Python dependency (LIEF)
python3 -m pip install --user -r requirements-build.txt

# One-command clean build + verification of both tweaks and IPAs (~2 min)
# Leaves build/NoSocialsInstagram.ipa and build/NoSocialsTikTok.ipa for Phase 6.
bash scripts/build-all.sh

# One-command full verification (~2.5 min): syntax/compile, toolchain, unit tests,
# Phase 1 checks, build-all, independent artifact re-verification, input SHA-256
# integrity, JSON validity and repository hygiene.
bash scripts/verify-all.sh
# Include the ~100 s real-IPA PoC as well:
# RUN_PIPELINE_POC=1 bash scripts/verify-all.sh

# End-to-end real-IPA PoC for both apps (temp outputs cleaned on exit;
# PIPELINE_POC_KEEP=1 keeps them for inspection). Takes about two minutes.
bash tests/pipeline/run_pipeline_poc.sh
```

### Individual commands (inspection/debugging)

```bash
# Clean-build the arm64 smoke dylib and inspect it
make -C tests/smoke clean && make -C tests/smoke
bash scripts/check-dylib.sh tests/smoke/.theos/obj/NoSocialsSmoke.dylib

# Run all Phase 1 checks
bash scripts/verify-phase1.sh

# Clean-build either tweak dylib and inspect it
make -C tweaks/instagram clean && make -C tweaks/instagram
bash scripts/check-dylib.sh tweaks/instagram/.theos/obj/NoSocialsInstagram.dylib
make -C tweaks/tiktok clean && make -C tweaks/tiktok
bash scripts/check-dylib.sh tweaks/tiktok/.theos/obj/NoSocialsTikTok.dylib

# Manual pipeline example (smoke dylib; output kept outside build/ so build/
# stays limited to the two final IPAs). The dylib basename sets
# Frameworks/<name> and @executable_path/Frameworks/<name>.
python3 scripts/build-ipa.py --app instagram \
    --dylib tests/smoke/.theos/obj/NoSocialsSmoke.dylib \
    --output /tmp/NoSocials-Instagram-smoke.ipa
python3 scripts/verify-artifacts.py --app instagram \
    --ipa /tmp/NoSocials-Instagram-smoke.ipa \
    --dylib-name NoSocialsSmoke.dylib
rm -f /tmp/NoSocials-Instagram-smoke.ipa

# Rebuild/re-verify a single final IPA manually (same as build-all.sh does)
python3 scripts/build-ipa.py --app instagram \
    --dylib tweaks/instagram/.theos/obj/NoSocialsInstagram.dylib \
    --output build/NoSocialsInstagram.ipa
python3 scripts/verify-artifacts.py --app instagram \
    --ipa build/NoSocialsInstagram.ipa
python3 scripts/verify-artifacts.py --app tiktok \
    --ipa build/NoSocialsTikTok.ipa

# Run the pipeline unit tests (stdlib unittest)
python3 -m unittest discover -s tests/pipeline -p 'test_*.py'
```

Notes: `--work-dir` defaults to a builder-owned temp dir under `build/tmp` (removed on exit); it is refused inside `ipas/`, must not already exist, and output must not be inside it. The default input IPAs are read-only files in `ipas/`.

More detail: [docs/ON_DEVICE_TESTING.md](docs/ON_DEVICE_TESTING.md) · [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) · [docs/FEASIBILITY.md](docs/FEASIBILITY.md) · [AGENTS.md](AGENTS.md) · [project-management/state.json](project-management/state.json)

## License

[MIT](LICENSE) © 2026 Hzi9a. The license covers this project's source code and documentation only; it does not grant any rights to TikTok, Instagram or their binaries.
