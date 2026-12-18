# NoSocials — Agreed Requirements

Status: Phases 1–5 complete (audited PASS); Phase 6 on-device validation in progress and awaiting owner testing (updated 2026-12-18). On-device runtime behavior is not verified yet (Phase 6); see `docs/FEASIBILITY.md` and `docs/ON_DEVICE_TESTING.md`.

## 1. Goal and deliverables

Two self-contained tweaks injected into decrypted IPAs of real iPhone apps:

| App | Version | Bundle ID | Private input (read-only) |
| --- | --- | --- | --- |
| Instagram | 459.1.0 | `com.burbn.instagram` | `ipas/com.burbn.instagram_459.1.0.decrypted.ipa` |
| TikTok | 48.2.0 | `com.zhiliaoapp.musically` | `ipas/com.zhiliaoapp.musically_48.2.0.decrypted.ipa` |

- Each tweak is an arm64 dylib linked only against system frameworks and loaded by the app (the Phase 2 pipeline injects `LC_LOAD_DYLIB` into the app binary).
- Same bundle IDs, app names and icons as the original apps.
- Real accounts and real servers; **no new backend** and no server/API protocol changes.
- Installed via **TrollStore** on a jailbroken **iPhone 8 Plus (A11, arm64) running iOS 16.0–16.6.1**.
- **No allowlist**: the modified behavior applies to all accounts; no per-account or remote gating.
- **Hard limit**: an iPhone 13 on iOS 17.0.1+ cannot install via stock TrollStore. This is documented and not solved in code.
- Phase 1 deliverable is foundation: docs/state tracking, toolchain setup/check script, shared runtime library, arm64 smoke build and dylib check. Phase 2 adds the offline IPA injection and verification pipeline (`scripts/build-ipa.py`, `scripts/verify-artifacts.py`, `tests/pipeline/run_pipeline_poc.sh`). Phase 3 adds the Instagram tweak (`tweaks/instagram/`, `NoSocialsInstagram.dylib`) and a patched Instagram IPA (`build/NoSocialsInstagram.ipa`, gitignored). Phase 4 adds the TikTok tweak (`tweaks/tiktok/`, `NoSocialsTikTok.dylib`) and a patched TikTok IPA (`build/NoSocialsTikTok.ipa`, gitignored). Phase 5 adds the one-command integration scripts (`scripts/build-all.sh`, `scripts/verify-all.sh`) and the Phase 6 handoff (`docs/ON_DEVICE_TESTING.md`).

## 2. Global product rules

- **UI-only**: modify client UI/navigation in memory; do not change server APIs, account data or backend services.
- **No feeds anywhere**: remove feed/discovery surfaces from main navigation; cold launch never lands on a feed.
- **Keep** Messages/Inbox, Create/Shoot and Profile.
- **Cold launch** always lands on Messages/Inbox only.
- **Keep Notes**: Instagram Notes editing/posting stays functional. TikTok Notes are out of scope (no Notes-related work).
- **Keep DMs and shared videos** functional; chaining blocks are best effort and must not prevent opening the shared item itself.
- **Lazy install after launch**: hook installation runs after `UIApplicationDidFinishLaunchingNotification` with a ~2 s fallback via the shared runtime, so hooks can find classes that load after the dylib (critical for TikTok). Hook installation is intended to run on the main thread via `NSRunAfterLaunch`; concurrent calls to `NSHookMethod` on the same inherited selector are not supported (Phase 1 audit note).
- **Defensive behavior**: missing classes/methods log once with `[NoSocials]` and return `NO`; replacements validate inputs and degrade gracefully instead of crashing.
- **No substrate**: pure Objective-C runtime swizzling, no Logos/`%hook`, no libsubstrate/CydiaSubstrate/MobileSubstrate or other jailbreak library dependencies.

## 3. Instagram (459.1.0)

### Required behavior
- **Keep surfaces**: `DIRECT` (Messages/Inbox), `CREATE`, `PROFILE`.
- **Remove surfaces**: `FEED`, `CLIPS`, `SEARCH`, and any other main surfaces/tabs outside the kept three.
- **Disable tab swiping** between main tabs.
- **Cold launch** lands on the Direct inbox only (never feed).
- **Stories above DMs**: embed the native Stories tray above the DM list using Instagram's own story-tray classes. If native embedding cannot be made reliable, fall back to the agreed compact-entry fallback rather than building a non-native tray.
- **Keep working**: Instagram Notes editing/posting, direct messages, and shared videos in DMs.
- **Best-effort chaining block**: when a shared reel is opened from Direct, block chaining/swiping into suggested reels feed. Opening the shared reel itself must still work.

### Verified metadata (binary evidence only; runtime unverified)
Class names and categories found in the Instagram 459.1.0 — 55,871 classes / 19,442 categories — binary metadata:

- `IGTabBarController` — main tab bar controller.
- `IGMainAppSurfaceIntent` with categories `directInbox`, `explore`, `timeline`, `tabStringFromSurfaceIntent` — surface intent and tab string mapping.
- `IGTabBarControllerSwipeCoordinator` — tab swipe coordinator used to disable horizontal tab switching.
- `_TtC27IGDirectInboxViewController27IGDirectInboxViewController` — Direct inbox view controller (cold-launch landing surface).
- `_TtC34IGDirectInboxListAdapterDataSource34IGDirectInboxListAdapterDataSource` — Direct inbox list data source (host for native Stories tray above the DM list).
- `_TtC19IGPortableStoryTray25IGStoryTrayViewController` — native Stories tray view controller to embed.
- `_TtC25IGMainStoryTrayDataSource25IGMainStoryTrayDataSource` — stories data source for the native tray.
- `_TtC23IGSundialFeedDataSource23IGSundialFeedDataSource` — reels feed data source (best-effort suggested-reel chaining block).
- `IGDirectReplySundialFeedViewController` — shared reel viewer opened from Direct (best-effort chaining block).
- `IGSundialDirectThreadFeedNetworkSource` — network source for Direct reel thread feed (best-effort chaining block).
- `IGSundialFeedViewController` — reels feed view controller (best-effort chaining block).

### Phase 3 implementation (statically verified on host, 2026-12-17; runtime unverified)

`tweaks/instagram/NoSocialsInstagram.m` implements pure-ObjC runtime hooks through `NSRuntime` (`NSRunAfterLaunch` + `dispatch_once`, lazy after launch, main-thread install):

- **Surfaces:** allowlist uses pointer equality with `+[IGMainAppSurfaceIntent directInbox]`, `-tabStringFromSurfaceIntent` uppercase in `{DIRECT, DIRECT_INBOX, CREATE, PROFILE}`, or `_subtype == 3` only when the tab string is unavailable; explicit other strings are rejected. Filters `IGTabBarControllerSwipeCoordinator -initWithSurfaces:parentViewController:enableHaptics:launcherSet:`, `IGTabBarController` `_tabBarSurfaces` (runtime ivar + associated retention before `_layoutTabBar`), `-_buttonForTabBarSurface:` (nil for disallowed), `-_surfacesAllowedByFilter:`, `-_resolvedDefaultSurfaceIntentInTabSet`, class method `+_resolvedDefaultSurfaceIntent:renderedSurfaces:usesNativeTabBarController:fallbackHomeSurface:`, all six `setSelectedTabBarSurface...`/`_setSelectedTabBarSurface...` variants (disallowed targets redirect to Direct inbox; call skipped if Direct unavailable), and no-ops `-_setSelectedTabBarSurfaceForHoistedMedia`.
- **Swiping:** `IGTabBarControllerSwipeCoordinator -shouldEnableScrollingForCollectionView:` and `-gestureRecognizerShouldBegin:` return `NO`.
- **Cold launch:** `IGTabBarController -viewDidAppear:` calls the original, then attempts to force Direct inbox via the saved original `setSelectedTabBarSurface:animated:` with `animated:NO` on the **first** cold-launch appearance only (a never-reset attempt flag is set before any attempt); later appearances/background returns never retry, even after a failed attempt (failures are logged and abandoned). A single 0.35 s main-queue re-check is scheduled only after a successful force and runs once.
- **Feed suppression:** `-objectsForListAdapter:` returns an empty array on `IGMainFeedListAdapterDataSource`, `_TtC22IGMainFeedSwiftHelpers37IGMainFeedListAdapterDataSource_swift`, `IGTempHCImmersiveFeedListAdapterDataSource`, `_TtC15IGGenericSearch25IGSearchListKitDataSource` and `_TtC28IGExploreViewControllerSwift26IGExploreListKitDataSource`. `IGSundialFeedDataSource` is not globally hooked.
- **Direct inbox:** `_TtC34IGDirectInboxListAdapterDataSource34IGDirectInboxListAdapterDataSource -objectsForListAdapter:` filters rows whose class name contains (case-insensitive) `Suggested`, `DiscoverPeople`, `WelcomeUpsell`, `MetaAI`, `AdsBusiness`, `BusinessThreadBucket` or `EmptyStateWelcomeCard`, plus `IGDirectInboxHeaderCellViewModel` titles equal to `Suggestions` or beginning with `Accounts to follow`/`Suggested`. Thread cells, `_TtC28IGDirectNotesViewModelsSwift29IGDirectNotesTrayRowViewModel` (Notes tray), normal headers and search are kept.
- **Shared reel chaining:** `IGSundialDirectThreadFeedNetworkSource -initWithSundialPool:...isHighAdLoadChainingEnabled:` calls the original with `chainReceivedMediaOnly = YES` and `isHighAdLoadChainingEnabled = NO`, preserving all other arguments; opening/playing the shared reel itself is untouched.
- **Stories tray:** `_TtC27IGDirectInboxViewController27IGDirectInboxViewController` hooks `viewDidAppear:` and `viewDidLayoutSubviews`. Once per inbox VC it creates `_TtC19IGPortableStoryTray25IGStoryTrayViewController` with `UIEdgeInsetsZero`, entryPoint `0`, analytics module `direct_inbox`, the VC's `userSession`, configureForDSA `NO`, needsTopPadding `NO`; embeds it in an opaque wrapper above the inbox collection following UIKit containment order (`addChildViewController:` and `beginAppearanceTransition:YES animated:NO` before loading/adding the tray view; `didMoveToParentViewController:` then `endAppearanceTransition`); on a mid-embed failure it balances `endAppearanceTransition:` if begun, removes the wrapper and detaches the child, leaving the inbox usable. It lays the tray out at safe-area top with width = inbox width and height `sizeThatFits:` clamped to 96–140 (default 118); and adjusts the main `UICollectionView` `contentInset.top` and `verticalScrollIndicatorInsets.top` once per height change from captured base values (skipping while a refresh control is refreshing) so Notes and chats start below the tray. If the user session or tray class/init/view is unavailable it logs once per distinct failure reason and leaves the inbox usable. The compact-entry fallback is not implemented in Phase 3; it is deferred unless Phase 6 shows native embedding is unreliable.

All hooked class/selector names above were confirmed present in the Instagram 459.1.0 executable metadata; build/static results are recorded in `docs/FEASIBILITY.md` §1.7. Runtime behavior is unverified until Phase 6.

## 4. TikTok (48.2.0)

### Required behavior
- **Keep tab types**: `Inbox = 3`, `Shoot = 2`, `Profile = 4`.
- **Remove tab types**: `Homepage = 0`, `Discover = 1`, `Friends = 6`, `Mall = 7`, and all other non-kept tab types.
- **Cold launch** lands on Inbox only (never Homepage).
- **Keep working**: posting videos and Stories, profile editing, and DMs.
- **Best-effort chaining block**: viewing a shared video in DMs must not chain into suggested videos; the shared video itself must still open.
- **TikTok Notes are out of scope** — no Notes work.
- **No allowlist**.

### Verified metadata (binary evidence only; runtime unverified)
- Tab bar stack: `TTKTabBarController`, `TTKTabBarManager`, `TikTokTabBarModuleService`, `TTKTabBarBizService`.
- Tab item classes expose `itemType` values: `0` (Homepage), `1` (Discover), `2` (Shoot), `3` (Inbox), `4` (Profile), `6` (Friends), `7` (Mall). Keep `3`, `2`, `4`; remove `0`, `1`, `6`, `7`, and others.
- `TTKInboxWidgetViewController` — inbox widget/view controller.
- **Lazy-load constraint**: `Payload/TikTok.app/TikTok` is a ~97 KB launcher; app code lives in `Frameworks/MusicallyCore.framework/MusicallyCore` (941 MB, 118,385 ObjC classes). The tweak dylib loads into the launcher before MusicallyCore is necessarily available, so hooks must install lazily after launch and re-check targets if a class is not yet registered.

### Phase 4 implementation (complete, audited PASS; statically verified on host, 2026-12-18; runtime unverified)

`tweaks/tiktok/NoSocialsTikTok.m` implements pure-ObjC runtime hooks through `NSRuntime` (no Logos/substrate), installed lazily on the main thread via `NSRunAfterLaunch`:

- **Lazy install for MusicallyCore:** after launch, `TTKInstallWhenReady` checks `NSClassFromString(@"TTKTabBarManager")` and `NSClassFromString(@"TTKTabBarController")`, logging each attempt; if either is missing it retries on the main queue every 0.5 s while attempt < 4 (initial attempt plus up to 4 retries) and gives up with a log. Once both exist, a `dispatch_once` installs all hooks once; missing classes/selectors are skipped and logged once by `NSHookInstanceMethod`.
- **Tab filtering:** shared predicate allows only `Shoot=2`, `Inbox=3`, `Profile=4`. `TTKTabBarController` hooks `reloadWithButtons:` (`v24@0:8@16`), `reloadWithButtons:forceBackToRoot:forceBackToFeed:` (`v32@0:8@16B24B28`), `buttonForType:` (`@24@0:8q16`, nil for disallowed), `setSelectedButtonType:` and `updateSelectedButtonType:` (`v24@0:8q16`, disallowed calls dropped), and `viewDidAppear:` (`v20@0:8B16`). `TTKTabBarManager` hooks `tabBarButtonTypes` (`@16@0:8`), `buttonForType:` (`@24@0:8q16`, nil for disallowed), `selectTabWithType:` (`v24@0:8q16`), `shouldSelectButtonWithType:previousSelectType:isByTap:` (`B36@0:8q16q24B32`, NO for disallowed), `trySelectButtonWithType:previousSelectType:isByTap:` (verified binary encoding `v36@0:8q16q24B32`, returns void; disallowed calls dropped), `didSelectButtonWithType:previousSelectType:isByTap:` (`v36@0:8q16q24B32`), `tabButtonDidClick:isBySlide:` (`v28@0:8@16B24`, blocks only known disallowed button types; unknown types pass through and log once), and `didSetupTabBar:tabBar:` (`v32@0:8@16@24`). `TikTokTabBarModuleService -tabBarButtonTypes` is filtered the same way. `_TtC16TikTokTabBarImpl21TTKTabBarConfigration -initialTab` and `-defaultInitialTab` (`q16@0:8`) return 3; setters are untouched.
- **Type detection and safety:** `TTKTypeOfObject` reads an `NSNumber` integer value, an integer-returning `type` instance method (checked via method type encoding; verified `TTKTabBarButton -type` is `q16@0:8`), or KVC `type`/`buttonType`/`itemType`, wrapped in `@try/@catch`, returning `NSNotFound` when unknown. Unknown-type array elements are kept and logged once; if filtering removes every item from a non-empty array the original array is returned as a safety fallback with a one-time log; non-array input is passed through unchanged. Disallowed selections are logged once per source/type. `TTKInboxWidgetViewController` is untouched.
- **Cold launch:** only the first cold-launch attempt forces Inbox (type 3). `TTKForceInboxOnLaunchIfNeeded` runs on the main thread, sets a never-reset attempt flag before attempting, and is called from `TTKTabBarController -viewDidAppear:` (after the original) and `TTKTabBarManager -didSetupTabBar:tabBar:` (after the original, storing a weak manager reference). It looks for a `selectTabWithType:` responder in order: stored weak manager, controller `dataSource` (`@16@0:8`), controller `customDelegate` (`@16@0:8`), controller itself. If none is available it schedules one main-queue retry after 0.4 s (second and final try) and then logs and gives up. Later appearances, background returns and user switches to Shoot/Profile never force a tab change.
- **Shared/DM video chaining block (best effort):** no-op `AWENewAwemeDetailTableViewController -scrollToNextVideo` (`v16@0:8`), `NO`-returning `-selectNextItem` (`B16@0:8`), no-op `AWENewFeedTableViewController -scrollToNextVideo` (`v16@0:8`), and no-op `AWEFeedContainerViewController -_onAwemeToNextVideoWithObjectID:` (`v24@0:8@16`). Only these specific next-video entry points are hooked; no generic scroll/feed/playback hooks or Create/Profile hooks are added, so opening/playing the shared item itself is untouched.

All 7 hooked class names plus 3 referenced classes (`TTKTabBarButton`, `TTKInboxWidgetViewController`, `TTKTabBarBizService`) and all 24 hooked/referenced selector/encoding pairs above were confirmed in the TikTok 48.2.0 `MusicallyCore` binary metadata (read-only extraction under a temporary directory, deleted afterwards). Build/static results are recorded in `docs/FEASIBILITY.md` §1.8. Runtime behavior is unverified until Phase 6.

Phase 4 audit: PASS with non-blocking findings (no code change; recorded for Phase 6 device validation in `docs/ON_DEVICE_TESTING.md`): (a) warning — unknown/unreadable tab-item type objects are kept and an all-filtered array falls back to the original, so unexpected tabs could remain if type detection fails, while numeric tab types other than 2/3/4 are removed; (b) suggestion — the cold-launch one-shot guard keys off the first observed appearance rather than a launch timestamp if lazy hook installation ever finishes after the initial appearance; (c) suggestion — the `selectTabWithType:` responder selector is validated with `respondsToSelector:` only (no type-encoding check).

## 5. Out of scope

- New backend, server changes, API protocol changes, account migration.
- Changing bundle IDs, app display names or icons.
- Allowlist / per-account toggles.
- TikTok Notes.
- Workarounds for installing on iOS 17.0.1+ / iPhone 13 with stock TrollStore.
- Guaranteeing every possible feed entry point (deep links, shared content, pushes) is blocked; shared-content chaining blocks are best effort.
- Regenerating or validating Apple `CodeResources` in Phase 2; the pipeline leaves `_CodeSignature/CodeResources` unchanged and device acceptance is tested in Phase 6.

## 6. Testing and acceptance workflow

### Linux static/build checks
- Phase 1: `bash scripts/verify-phase1.sh` runs shell syntax checks, `scripts/setup-toolchain.sh --check`, JSON validation, a clean arm64 smoke build, and `scripts/check-dylib.sh`.
- Later phases: every tweak dylib must build cleanly for arm64 and pass `scripts/check-dylib.sh` (Mach-O arm64 dylib, install name `@executable_path/Frameworks/<Name>.dylib`, no substrate/Cydia library paths or undefined substrate symbols).
- Phase 2 pipeline checks:
  - `python3 -m unittest discover -s tests/pipeline -p 'test_*.py'` runs focused unit tests: typed entitlements equality (bool vs int in nested dicts/lists), work-dir/output containment (including symlinks and no-write checks), pinned bundle plist validation, fat Mach-O slice bounds/arm64 selection and synthetic x86-first/arm64-second LIEF injection, exact 0755 regular-file zip mode checks, and verifier pinned/mode checks.
  - `python3 -m py_compile scripts/build-ipa.py scripts/verify-artifacts.py scripts/ipa_common.py tests/pipeline/test_ipa_common.py`.
  - `bash tests/pipeline/run_pipeline_poc.sh` runs the unit tests and negative checks, builds temporary modified IPAs for both real inputs with the smoke dylib, verifies each output with `scripts/verify-artifacts.py`, confirms source IPA SHA-256 values are unchanged, checks pipeline work-dir cleanup, and removes temp outputs (see `docs/FEASIBILITY.md` §1.6 for recorded results).
  - `scripts/build-ipa.py` requires pinned Info.plist bundle ID/version/executable (Instagram `com.burbn.instagram`/`459.1.0`/`Instagram`; TikTok `com.zhiliaoapp.musically`/`48.2.0`/`TikTok`), decrypted arm64 executable (`LC_ENCRYPTION_INFO_64` cryptid 0), arm64 dylib basename/install name/no substrate via `scripts/check-dylib.sh`; refuses outputs inside `ipas/` or equal to input/dylib, refuses `--work-dir` equal to/inside `ipas/` (checked before creating anything), refuses output equal to/inside `--work-dir`, requires `--work-dir` not to pre-exist (builder-created), extracts only Info.plist/main executable/entitlements, injects `LC_LOAD_DYLIB` into the selected arm64 Mach-O slice with LIEF (fat-safe), re-signs the main executable with `ldid` using original entitlements and typed plist comparison, signs the copied dylib ad-hoc, sets exact regular-file 0755 zip mode (`0o100755 << 16`, `create_system = 3`) on replaced/new entries, streams other entries (uncompressed data, entry names, size/CRC and ZipInfo fields `compress_type`/`date_time`/`external_attr`/`internal_attr`/`create_system`/`extra`/`comment` preserved; recompressed at deflate level 1 so compressed streams/sizes may differ; `flag_bits` normalized), writes atomically, and fails non-zero with the leftover path if validated builder work-dir cleanup fails.
  - `scripts/verify-artifacts.py` requires pinned bundle ID/version/executable for source and output Info.plist (plus output==source version/executable comparisons), main executable Mach-O arm64/cryptid 0/`LC_LOAD_DYLIB` exactly once, typed entitlements equality with source via `ldid -e`, exact regular-file 0755 + `create_system = 3` zip modes on replaced main executable/dylib, dylib presence + `scripts/check-dylib.sh`, output entry set = source entries + one new dylib, all unmodified entries match source uncompressed size/CRC and the listed preserved ZipInfo fields (compressed streams/sizes and `flag_bits` are not compared), main executable bytes differ from source, TikTok `MusicallyCore` uncompressed bytes byte-identical (size/CRC/SHA-256), and verifier temp-cleanup failures fail verification.
  - Caveat: `_CodeSignature/CodeResources` is left untouched (not regenerated); device signing/TrollStore behavior is unverified until Phase 6.
- Phase 3 Instagram tweak checks:
  - `make -C tweaks/instagram clean && make -C tweaks/instagram` builds `tweaks/instagram/.theos/obj/NoSocialsInstagram.dylib` (arm64, no warnings); `bash scripts/check-dylib.sh tweaks/instagram/.theos/obj/NoSocialsInstagram.dylib` passes.
  - `python3 scripts/build-ipa.py --app instagram --dylib tweaks/instagram/.theos/obj/NoSocialsInstagram.dylib --output build/NoSocialsInstagram.ipa` and `python3 scripts/verify-artifacts.py --app instagram --ipa build/NoSocialsInstagram.ipa` pass (23 passed, 0 failed), leaving `build/NoSocialsInstagram.ipa` for Phase 6.
  - Static checks confirm every hooked class/selector string appears in the Instagram 459.1.0 executable metadata, only system libraries are linked, there are no substrate/Logos references, `python3 -m py_compile scripts/*.py` passes, `bash scripts/verify-phase1.sh` passes, and input IPA SHA-256 values are unchanged (see `docs/FEASIBILITY.md` §1.7).
- Phase 4 TikTok tweak checks:
  - `make -C tweaks/tiktok clean && make -C tweaks/tiktok` builds `tweaks/tiktok/.theos/obj/NoSocialsTikTok.dylib` (arm64, 100,480 bytes, no warnings); `bash scripts/check-dylib.sh tweaks/tiktok/.theos/obj/NoSocialsTikTok.dylib` passes; only system libraries are linked and there are no substrate/Logos references.
  - `python3 scripts/build-ipa.py --app tiktok --dylib tweaks/tiktok/.theos/obj/NoSocialsTikTok.dylib --output build/NoSocialsTikTok.ipa` and `python3 scripts/verify-artifacts.py --app tiktok --ipa build/NoSocialsTikTok.ipa` pass (25 passed, 0 failed), leaving `build/NoSocialsTikTok.ipa` (587,407,650 bytes) for Phase 6; `MusicallyCore` remains byte-identical (985,674,016 bytes, CRC `6b5c9add`, SHA-256 `2ecf6d4bba5f68c5d287e8a298059e3f7d7e20d0782bbf821266219a9e9d83f7`).
  - Static metadata checks confirm all hooked/referenced TikTok classes and selector/encoding pairs appear in `MusicallyCore` metadata (including `trySelectButtonWithType:previousSelectType:isByTap:` as `v36@0:8q16q24B32`, void), `python3 -m py_compile scripts/*.py` and the pipeline unit tests pass, `bash scripts/verify-phase1.sh` passes, and input IPA SHA-256 values are unchanged (see `docs/FEASIBILITY.md` §1.8).
- Phase 5 integration checks:
  - `bash scripts/build-all.sh` checks the toolchain, clean-builds both tweak dylibs (fails on errors; `scripts/check-dylib.sh` on each), builds `build/NoSocialsInstagram.ipa` and `build/NoSocialsTikTok.ipa` with `scripts/build-ipa.py`, runs `scripts/verify-artifacts.py` on both, and prints artifact paths/sizes/SHA-256 and `BUILD ALL PASSED`. Recorded Phase 5 run: no compiler warnings; Instagram verifier 23 passed / 0 failed, TikTok 25 passed / 0 failed.
  - `bash scripts/verify-all.sh` runs `bash -n` on `scripts/*.sh` and `tests/pipeline/*.sh`, `python3 -m py_compile` on `scripts/*.py` and `tests/pipeline/*.py`, `scripts/setup-toolchain.sh --check`, pipeline unit tests (27 OK), `scripts/verify-phase1.sh`, `scripts/build-all.sh`, independent re-verification of both final IPAs, pinned input SHA-256 checks (Instagram `abbcdc663b2e3e2b3dafdb1b6d8149a93c8f1bb5ad20d539558f439aaae5767f`, TikTok `7a441cc9a4514079c7330be689fdb9ce7a777862e89b31b54d38297f3672b54a`; `ipas/` contains only the two inputs), JSON validity for state/tasks, and hygiene checks (no stray `.o`/`.stamp` outside `.theos/obj`, no stray shared-source build dirs, empty `build/tmp`, no leftover temp dirs, no forbidden `%hook|substrate|Cydia|MobileSubstrate|MSHook|logos` in tweaks/shared source, `build/` contains only the two expected IPAs). `RUN_PIPELINE_POC=1` optionally also runs the pipeline PoC; otherwise the skip is reported explicitly. Recorded Phase 5 run: PASS in ~143 s (`VERIFY ALL PASSED`); `bash tests/pipeline/run_pipeline_poc.sh` also passes separately.
  - `docs/ON_DEVICE_TESTING.md` is the Phase 6 handoff (target/limits, artifacts, transfer/install via TrollStore, per-app checklists, reporting, known non-blocking risks).

### On-device validation (Phase 6)
Detailed install, checklist, reporting and known-risk instructions are in `docs/ON_DEVICE_TESTING.md`. Summary: on the jailbroken iPhone 8 Plus (iOS 16.0–16.6.1, arm64) with TrollStore and real accounts:
- Install each modified IPA via TrollStore; verify launch with unchanged bundle ID, name and icon.
- Instagram: cold launch lands on Direct inbox; only Direct/Create/Profile tabs remain; tab swiping disabled; FEED/CLIPS/SEARCH and other removed surfaces are not reachable from main navigation; native Stories tray appears above DM list or compact fallback is shown; Notes editing/posting, DMs and shared videos work; shared reel does not chain into suggested reels (best effort).
- TikTok: cold launch lands on Inbox; only Inbox/Shoot/Profile tabs remain; Homepage/Discover/Friends/Mall are gone; posting videos/Stories and profile editing work; DMs work; shared DM video does not chain into suggested videos (best effort).
- Record results, failures and required runtime hook corrections; update `project-management/state.json` and `TASKS.json`.

### Evidence standard
- Runtime/on-device behavior must be reported as verified only after it is actually exercised on the target device. Until then, label it unverified.
- No fabricated test results; failures and hard limits are reported as-is.

## 7. Phase roadmap

1. **Foundation** (complete, audited PASS) — repo docs/state, toolchain setup/check, shared runtime, arm64 smoke build and checks.
2. **IPA pipeline** (complete, audited PASS) — `build-ipa.py` (LIEF `LC_LOAD_DYLIB` injection, `ldid` signing/entitlements, streaming packaging), `verify-artifacts.py`, real-IPA PoC; statically verified with the smoke dylib, no device validation yet.
3. **Instagram tweak** (complete, audited PASS) — Instagram behaviors implemented in `tweaks/instagram/`; dylib and patched IPA statically verified, runtime unverified until Phase 6.
4. **TikTok tweak** (complete, audited PASS) — TikTok behaviors implemented in `tweaks/tiktok/`; dylib and patched IPA statically verified; non-blocking audit findings recorded; runtime unverified until Phase 6.
5. **Integration and full verification** (complete, audited PASS) — `scripts/build-all.sh` and `scripts/verify-all.sh` build and statically verify both modified IPAs end to end; `docs/ON_DEVICE_TESTING.md` is the Phase 6 handoff; runtime unverified until Phase 6.
6. **On-device validation** (in progress — awaiting owner device testing) — install and verify on the iPhone 8 Plus following `docs/ON_DEVICE_TESTING.md`; record results, fix findings, rebuild and retest.
