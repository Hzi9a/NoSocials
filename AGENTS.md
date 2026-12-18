# NoSocials — Agent Conventions

Project-level rules for anyone (human or agent) editing this repository. Read `docs/REQUIREMENTS.md`, `docs/FEASIBILITY.md`, and `project-management/state.json` before changing behavior.

## Build environment
- **Linux-only build.** No Mac or Xcode is available; do not assume Xcode, `xcodebuild`, `codesign` or Apple tooling.
- Use the repo-local Theos toolchain at `.tooling/theos` (Theos checkout + Linux iOS toolchain + `iPhoneOS16.5.sdk`). Never hand-edit `.tooling/`; recreate missing pieces with `scripts/setup-toolchain.sh` (`--check` verifies only). Do not use sudo, install system packages, or modify global shell configuration.
- Target is arm64 iOS. Dylib targets use `TARGET = iphone:clang:16.5:15.0` and `ARCHS := arm64`.

## Repository hygiene
- **No git commits or pushes** unless the owner explicitly asks.
- `ipas/` holds private decrypted IPA inputs and is **read-only**: never modify, extract into, delete, or commit anything in `ipas/`, and never commit `*.ipa` files.
- Build outputs (`build/`, `packages/`, `.theos/`, `*.deb`, `compile_commands.json`) and `.tooling/` stay untracked.
- Keep `project-management/state.json` and `project-management/TASKS.json` valid JSON and consistent with actual progress (ISO dates, honest statuses). Update them when tasks complete or decisions change.

## Tweak code rules
- **Pure Objective-C runtime swizzling** (Foundation/UIKit/objc runtime). No Logos/`%hook`, no libsubstrate/CydiaSubstrate/MobileSubstrate, and no dependency on jailbreak libraries. Tweak dylibs may link only system frameworks/libraries and must pass `scripts/check-dylib.sh`.
- **One owner per shared behavior.** Hooking, logging and lazy-launch helpers live only in `shared/` (`shared/include/NSRuntime.h`, `shared/src/NSRuntime.m`). App tweaks must use them instead of duplicating swizzling helpers; extend `shared/` only for genuinely shared behavior. App-specific hook logic stays in its own tweak target.
- **Lazy install after launch.** Install hooks through `NSRunAfterLaunch` so classes loaded after the dylib (notably TikTok's `MusicallyCore` after the tiny launcher) are available. Guard each hook site so it installs once (static flag or `dispatch_once`); `NSHookMethod` replaces the current implementation on every call and returns the previous IMP for chaining.
- **Defensive checks.** Hook helpers must tolerate missing classes/selectors/methods (return NO, log once with the `[NoSocials]` prefix, never crash). Replacement implementations must validate arguments/types and degrade gracefully if private APIs drift; do not force-unwrap or assume a method exists.
- **No allowlist.** Changes apply uniformly to all accounts/users; do not add per-account gating.
- Scope discipline: implement only the current phase's scope. Do not add IPA pipeline code, app-specific hook logic, or backend changes ahead of their phase; keep the same bundle IDs, names and icons.

## Evidence and documentation
- Distinguish verified facts from assumptions, hypotheses and unknowns; cite official URLs, binary metadata, or build/check output. Never claim on-device behavior until it has been tested on the iPhone 8 Plus.
- Keep `README.md` quickstart commands working. If a script or path changes, update README and docs in the same change.
