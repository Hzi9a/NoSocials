# NoSocials — Feasibility

Status: Phases 1–5 complete (audited PASS); Phase 6 on-device validation in progress and awaiting owner testing (updated 2026-12-18). This document separates **verified facts** from **assumptions**, **hypotheses**, **unknowns/limits** and **risks**. Evidence came from discovery on the provided decrypted IPAs, the repo-local toolchain proof of concept, the Phase 2 IPA pipeline PoC on both real inputs (temporary outputs, smoke dylib only), the Phase 3 Instagram tweak build and patched-IPA static verification, the Phase 4 TikTok tweak build and patched-IPA static verification, the Phase 5 end-to-end integration verification (`scripts/build-all.sh`, `scripts/verify-all.sh`, pipeline PoC), and official sources. On-device behavior has not been tested yet.

## 1. Verified facts

### 1.1 Official APIs cannot deliver the goal

- **Instagram**: Official Instagram Platform APIs are for professional (Business/Creator) accounts and do not provide consumer direct-message, Notes, or general profile-editing APIs. Sources:
  - https://developers.facebook.com/docs/instagram-platform
  - https://developers.facebook.com/docs/instagram-platform/content-publishing
- **TikTok**: TikTok for Developers offers Login Kit, Display API and Content Posting API (plus Research API for researchers); there are no standard APIs for consumer DMs, Notes, Stories or profile editing. Sources:
  - https://developers.tiktok.com/docs/en/login-kit-overview
  - https://developers.tiktok.com/docs/en/display-api-overview
  - https://developers.tiktok.com/docs/en/content-posting-api-get-started
  - https://developers.tiktok.com/products/content-posting-api
- **Consequence**: a supported server/API integration is not an option. The project must modify the client UI in memory (pure ObjC runtime hooks) and use real accounts/servers.

### 1.2 TrollStore installation support

- TrollStore README (https://github.com/opa334/TrollStore) states supported versions: **iOS 14.0 beta 2 – 16.6.1, 16.7 RC (20H18), 17.0**. It also states 16.7.x (excluding 16.7 RC) and **17.0.1+ will never be supported** unless a third CoreTrust bug is discovered.
- Therefore an **iPhone 13 on iOS 17.0.1+ cannot install via stock TrollStore**. This is a documented hard limit, not solved in code. The target device is a jailbroken **iPhone 8 Plus (A11, arm64) on iOS 16.0–16.6.1**.

### 1.3 IPA binary evidence

Verified from the decrypted IPAs in `ipas/` (private, read-only inputs):

| App | Version | Arch | Main executable / code location | MinOS | Encryption | ObjC metadata |
| --- | --- | --- | --- | --- | --- | --- |
| Instagram | 459.1.0 | arm64 | `Payload/Instagram.app/Instagram` | 16.3 | Decrypted (`LC_ENCRYPTION_INFO_64` cryptid `0`) | 55,871 classes, 19,442 categories |
| TikTok | 48.2.0 | arm64 | `Payload/TikTok.app/TikTok` is a ~97 KB launcher; code lives in `Frameworks/MusicallyCore.framework/MusicallyCore` (941 MB) | 15.0 | Decrypted | 118,385 classes (in MusicallyCore) |

- Both arm64 slices run on A11 (iPhone 8 Plus) and A15 (iPhone 13) hardware.
- TikTok's launcher/core split means a dylib loaded by the launcher must install hooks lazily once `MusicallyCore` classes exist.

### 1.4 Verified private classes and enum values (binary metadata only)

Found in binary metadata during discovery; selectors and runtime behavior are not yet verified on device.

**Instagram**
- `IGTabBarController`
- `IGMainAppSurfaceIntent` with categories `directInbox`, `explore`, `timeline`, `tabStringFromSurfaceIntent`
- `IGTabBarControllerSwipeCoordinator`
- `_TtC27IGDirectInboxViewController27IGDirectInboxViewController`
- `_TtC34IGDirectInboxListAdapterDataSource34IGDirectInboxListAdapterDataSource`
- `_TtC19IGPortableStoryTray25IGStoryTrayViewController`
- `_TtC25IGMainStoryTrayDataSource25IGMainStoryTrayDataSource`
- `_TtC23IGSundialFeedDataSource23IGSundialFeedDataSource`
- `IGDirectReplySundialFeedViewController`
- `IGSundialDirectThreadFeedNetworkSource`
- `IGSundialFeedViewController`

**TikTok**
- `TTKTabBarController`
- `TTKTabBarManager`
- `TikTokTabBarModuleService`
- `TTKTabBarBizService`
- Tab item classes expose `itemType` values: `0` (Homepage), `1` (Discover), `2` (Shoot), `3` (Inbox), `4` (Profile), `6` (Friends), `7` (Mall)
- `TTKInboxWidgetViewController`

### 1.5 Toolchain and injection proof of concept

- Repo-local Theos checkout at `.tooling/theos` (verified local commit `bdd2cd1d2fb7b749d43e4bd97df2e36fa2343bdd`, cloned from https://github.com/theos/theos).
- Linux x86_64 iOS toolchain from https://github.com/L1ghtmann/llvm-project/releases/download/test-210562a/iOSToolchain-x86_64.tar.xz extracted under `.tooling/theos/toolchain/linux/iphone/bin` (clang 11.1.0, `ldid`, `otool`, `llvm-objdump`, `llvm-nm`, `install_name_tool`, etc.).
- Patched SDK from https://github.com/theos/sdks/releases/download/master-146e41f/iPhoneOS16.5.sdk.tar.xz extracted at `.tooling/theos/sdks/iPhoneOS16.5.sdk` (SDKSettings reports Version 16.4 / `iphoneos16.4`; Theos target string uses SDK 16.5).
- A trivial pure-ObjC arm64 Theos dylib compiled successfully with `TARGET = iphone:clang:16.5:15.0` using the existing toolchain, without libsubstrate.
- Phase 1 smoke dylib `NoSocialsSmoke.dylib` (shared runtime + smoke code) builds for arm64 and passes `scripts/check-dylib.sh` (Mach-O arm64 dylib, install name `@executable_path/Frameworks/NoSocialsSmoke.dylib`, no substrate paths/symbols). Phase 1 verification on this Linux host covers compile/link/static checks only; the smoke dylib's constructor self-check (inherited/direct/class-method hooks, superclass preservation, missing-target rejection, repeated chaining) executes when the dylib is loaded by an Objective-C runtime on device, not on the host. Phase 1 audit note: hook installation is intended to run on the main thread via `NSRunAfterLaunch`; concurrent calls to `NSHookMethod` on the same inherited selector are not supported.
- Proof of concept verified that **LIEF** (`lief==1.0.0` Python package; `lief.__version__` reports `1.0.0-d05b3499b` in this environment) can add an `LC_LOAD_DYLIB` load command to the app binary. Phase 2 exercises this on both real main binaries (see §1.6).
- Proof of concept verified that `ldid` can extract and reapply original entitlements; Phase 2 verifies full entitlements dictionary equality on both real main binaries (see §1.6).
- **Not yet verified**: any modified IPA has been installed or launched on a device. Phase 2 built modified IPAs in temporary directories with the smoke dylib and verified them statically only. Phase 3 builds the Instagram tweak dylib and a patched Instagram IPA (`build/NoSocialsInstagram.ipa`, statically verified on host; see §1.7), and Phase 4 builds the TikTok tweak dylib and a patched TikTok IPA (`build/NoSocialsTikTok.ipa`, statically verified on host; see §1.8). Phase 5 integrates both builds and verifications into one-command scripts and re-verifies both final IPAs end to end on the host (§1.9); no hook has been exercised at runtime yet.

### 1.6 Phase 2 IPA pipeline (verified on host, 2026-12-17)

Pipeline files: `requirements-build.txt` (`lief==1.0.0`), `scripts/build-ipa.py`, `scripts/verify-artifacts.py`, `scripts/ipa_common.py` (stdlib Mach-O reader/config/ldid helpers), `tests/pipeline/test_ipa_common.py` (unit tests), `tests/pipeline/run_pipeline_poc.sh`.

Unit tests: `python3 -m unittest discover -s tests/pipeline -p 'test_*.py'` passes 27 tests (typed entitlements equality including bool-vs-int in nested dicts/lists; work-dir/output containment incl. symlinks and no-write checks; checked cleanup failure reporting; pinned bundle plist validation; fat Mach-O slice bounds/arm64 selection and synthetic x86-first/arm64-second LIEF injection; exact regular-file 0755 zip mode checks; verifier pinned/mode checks).

Verified by running `bash tests/pipeline/run_pipeline_poc.sh` (current working tree, both real private IPAs from `ipas/`, `NoSocialsSmoke.dylib`; temp outputs deleted at exit; wall time ≈1m38s):

| App | Entries in/out | Main executable in/out (bytes) | Output IPA (bytes) | Build / verify time | Verifier result |
| --- | --- | --- | --- | --- | --- |
| Instagram 459.1.0 | 3,799 → 3,800 | 429,953,936 → 422,515,392 | 378,715,139 | 28.3 s / 8.5 s | 23 passed, 0 failed |
| TikTok 48.2.0 | 4,260 → 4,261 | 97,232 → 77,696 (launcher) | 587,399,929 | 35.6 s / 18.7 s | 25 passed, 0 failed |

- **Pinned inputs**: both scripts require `CFBundleIdentifier`, `CFBundleShortVersionString` and `CFBundleExecutable` to match the pinned app config (Instagram `com.burbn.instagram` / `459.1.0` / `Instagram`; TikTok `com.zhiliaoapp.musically` / `48.2.0` / `TikTok`) for input/source and output Info.plist. A synthetic wrong-version IPA is rejected with exit 1 and no output.
- **Injection**: LIEF selects the arm64 slice (not blindly slice 0), adds exactly one `LC_LOAD_DYLIB` entry `@executable_path/Frameworks/NoSocialsSmoke.dylib`, and writes the whole file back (thin or fat). The main executable stays 64-bit arm64 `MH_EXECUTE` with `LC_ENCRYPTION_INFO_64` cryptid 0; the stdlib parser enforces fat slice bounds (`arch_size >= 32`, header/load commands inside `[offset, offset+arch_size)`) and arm64 slice selection. The output contains `Payload/<App>.app/Frameworks/NoSocialsSmoke.dylib` (arm64 dylib, expected install name, no substrate, passes `scripts/check-dylib.sh` after `ldid -S` ad-hoc signing).
- **Entitlements**: `ldid -e` output parsed as a full dictionary equals the source executable's entitlements dictionary for both apps (Instagram 23 keys incl. `application-identifier` `MH9GU9K5PX.com.burbn.instagram`; TikTok 21 keys incl. `MJ797D8U6F.com.zhiliaoapp.musically`), using typed recursive comparison where bool is distinct from int at every nesting level.
- **Preservation**: output zip entry set = source entries + one new dylib entry. All 3,798 Instagram and 4,259 TikTok unmodified entries preserve their entry names, uncompressed bytes, `file_size`, CRC and the ZipInfo fields `compress_type`, `date_time`, `external_attr`, `internal_attr`, `create_system`, `extra`, `comment`. **Not preserved**: unmodified entries are decompressed and recompressed at deflate level 1, so compressed streams and `compress_size` may differ, and `flag_bits` is normalized by Python's zipfile writer (source data-descriptor/UTF-8 bits are dropped; all current output entries have `flag_bits == 0`). For TikTok, `MusicallyCore` uncompressed bytes are byte-identical (985,674,016 bytes, CRC `6b5c9add`, SHA-256 `2ecf6d4bba5f68c5d287e8a298059e3f7d7e20d0782bbf821266219a9e9d83f7`). Main executable bytes differ from source; source bundle ID/version/executable name and zip comment are preserved.
- **Zip modes / signing**: replaced main executable and new dylib entries are verified as regular files with exact mode 0755 and `create_system = 3` (`external_attr = 0o100755 << 16`; `stat.S_ISREG`, `mode & 0o777 == 0o755`); 0700/0600/directory/symlink modes are rejected by unit tests. LIEF `write()` emits mode 0644; the builder chmods 0755 around `ldid -S` (in these tests `ldid -S` preserved an existing 0755 mode; explicit chmods are kept). Re-signing with `ldid` changes the main executable size because the original signature blob is replaced.
- **Repack / hygiene**: only Info.plist, the main executable and entitlements are extracted to a validated, builder-owned temp work dir (`build/tmp`, removed on exit; `--work-dir` must not pre-exist and is refused equal to/inside `ipas/` before anything is created; output equal to/inside the work dir is refused; cleanup failures exit non-zero with the leftover path). All other entries are streamed through without loading the IPA into memory; output is written to a temp file and `os.replace`d atomically. Input IPA SHA-256 stayed unchanged (Instagram `abbcdc663b2e3e2b3dafdb1b6d8149a93c8f1bb5ad20d539558f439aaae5767f`; TikTok `7a441cc9a4514079c7330be689fdb9ce7a777862e89b31b54d38297f3672b54a`).
- **Negative checks**: PoC verifies mismatched dylib basename/install name, missing input IPA, `--work-dir ipas/...` (nothing created; guard path absent afterwards), `--output` inside `--work-dir` (work dir/output not created), and a synthetic wrong pinned Info.plist version; all exit non-zero with no output file left. Outputs under `ipas/` or equal to the input IPA are refused.
- **Still unverified / caveats**: no device installation or launch has been tested. `_CodeSignature/CodeResources` is copied unchanged from the source IPA (not regenerated), so the modified executable and added dylib are not covered by it; whether TrollStore/iOS accepts this artifact is unknown until Phase 6. The PoC used the smoke dylib (whose constructor runs self-checks on load and is not installed on device). Phases 3 and 4 provide the Instagram and TikTok tweak dylibs and statically verified patched IPAs (§1.7, §1.8); Phase 5 integrates and re-verifies both final IPAs end to end (§1.9).

### 1.7 Phase 3 Instagram tweak (complete, audited PASS; statically verified on host, 2026-12-17)

Files: `tweaks/instagram/Makefile`, `tweaks/instagram/NoSocialsInstagram.m` (pure ObjC runtime hooks via `shared/include/NSRuntime.h`, no Logos/substrate; `NSRunAfterLaunch` + `dispatch_once` main-thread lazy install).

Build and static checks (exact results on this Linux host):

- `make -C tweaks/instagram clean && make -C tweaks/instagram` succeeds with no warnings and produces `tweaks/instagram/.theos/obj/NoSocialsInstagram.dylib` (123,872 bytes on the latest clean build; sizes can vary by a few bytes, arm64 Mach-O dylib; only `.o`/`.stamp` files under `tweaks/instagram/.theos/obj`, no stray shared objects). `scripts/check-dylib.sh` PASS: install name `@executable_path/Frameworks/NoSocialsInstagram.dylib`, no substrate/Cydia dependency or undefined substrate symbols.
- `otool -L` links only libobjc, Foundation, CoreFoundation, UIKit, CoreGraphics and libSystem. `llvm-nm -u` contains no Instagram app class symbols and no `MS*`/substrate symbols; source grep for `%hook|substrate|cydia|logos` finds none.
- Static metadata check: all 13 hooked/referenced class names and 25 selectors used by the tweak source (plus `_tabBarSurfaces`, `_subtype` and the preserved Notes tray class name) were found as strings in `Payload/Instagram.app/Instagram` from the decrypted IPA (read-only via temporary extraction under `/tmp`, deleted afterwards). This is metadata string presence only; runtime selector ownership/behavior is unverified.
- `python3 scripts/build-ipa.py --app instagram --dylib tweaks/instagram/.theos/obj/NoSocialsInstagram.dylib --output build/NoSocialsInstagram.ipa` succeeded (about 33 s; `build/NoSocialsInstagram.ipa` 378,731,647 bytes on the latest build — sizes/timings vary slightly between builds; 3,799 → 3,800 entries; main executable 429,953,936 → 422,515,392 bytes). `python3 scripts/verify-artifacts.py --app instagram --ipa build/NoSocialsInstagram.ipa` PASS: 23 passed, 0 failed. The output IPA is kept in gitignored `build/` for Phase 6.
- `python3 -m py_compile scripts/*.py` PASS; `bash scripts/verify-phase1.sh` PASS; `project-management/*.json` valid. Source IPA SHA-256 unchanged: Instagram `abbcdc663b2e3e2b3dafdb1b6d8149a93c8f1bb5ad20d539558f439aaae5767f`; TikTok `7a441cc9a4514079c7330be689fdb9ce7a777862e89b31b54d38297f3672b54a`.

Hooks implemented:

- **Surface allowlist/filtering:** allow if surface == `[IGMainAppSurfaceIntent directInbox]` (pointer equality), or `tabStringFromSurfaceIntent` uppercased is `DIRECT`, `DIRECT_INBOX`, `CREATE` or `PROFILE`, or (only when tab string is nil/empty/non-string) `_subtype` integer == 3; explicit other strings are rejected. If an entire non-empty surfaces array is filtered to zero, logs once and returns the original array as a safety fallback; non-array input is returned unchanged.
- **Tab bar/swipe hooks:** `IGTabBarControllerSwipeCoordinator -initWithSurfaces:parentViewController:enableHaptics:launcherSet:` filters surfaces before calling the original; `-shouldEnableScrollingForCollectionView:` and `-gestureRecognizerShouldBegin:` return `NO`. `IGTabBarController -_layoutTabBar` filters `_tabBarSurfaces` via runtime ivar lookup (with associated-object retention; logs once if ivar missing/not an object) before calling the original; `-_buttonForTabBarSurface:` returns nil when the original result is non-nil and the surface is disallowed; `-_surfacesAllowedByFilter:` filters the original result; `-_resolvedDefaultSurfaceIntentInTabSet` and `+_resolvedDefaultSurfaceIntent:renderedSurfaces:usesNativeTabBarController:fallbackHomeSurface:` return the Direct inbox surface when available; `setSelectedTabBarSurface:animated:`, `...animateIndicator:`, `...skipMainFeedFetch:`, `...skipMainFeedFetch:animateIndicator:`, `-_setSelectedTabBarSurface:isTabBarAction:animated:navigationAction:skipMainFeedFetch:`, its `...animateIndicator:` variant redirect disallowed targets to Direct inbox (skipping the call if Direct is unavailable); `-_setSelectedTabBarSurfaceForHoistedMedia` is a no-op.
- **Cold launch:** `IGTabBarController -viewDidAppear:` calls the original, then attempts to force `setSelectedTabBarSurface:animated:NO` with the Direct inbox surface via the saved original IMP on the first cold-launch appearance only. A never-reset attempt flag is set on the main thread before any attempt; failures (Direct surface unavailable or setter unavailable) are logged and abandoned without scheduling retries, so later appearances/background returns never force. A single 0.35 s main-queue re-check is scheduled only after a successful force and runs once.
- **Feed suppression:** `-objectsForListAdapter:` returns an empty array on `IGMainFeedListAdapterDataSource`, `_TtC22IGMainFeedSwiftHelpers37IGMainFeedListAdapterDataSource_swift`, `IGTempHCImmersiveFeedListAdapterDataSource`, `_TtC15IGGenericSearch25IGSearchListKitDataSource`, `_TtC28IGExploreViewControllerSwift26IGExploreListKitDataSource`. `IGSundialFeedDataSource` is not globally hooked so shared-reel/profile use is preserved.
- **Direct inbox filtering:** `_TtC34IGDirectInboxListAdapterDataSource34IGDirectInboxListAdapterDataSource -objectsForListAdapter:` filters out rows whose class name contains (case-insensitive) `Suggested`, `DiscoverPeople`, `WelcomeUpsell`, `MetaAI`, `AdsBusiness`, `BusinessThreadBucket` or `EmptyStateWelcomeCard`, and `IGDirectInboxHeaderCellViewModel` rows whose `title` is `Suggestions` or starts with `Accounts to follow`/`Suggested`; keeps threads, `_TtC28IGDirectNotesViewModelsSwift29IGDirectNotesTrayRowViewModel` (Notes tray), normal headers/search. Never returns nil (nil original becomes `@[]`; other non-array originals return unchanged), logs install and first active filter.
- **Shared-reel chaining:** `IGSundialDirectThreadFeedNetworkSource -initWithSundialPool:...isHighAdLoadChainingEnabled:` (exact 19-argument prototype matching the runtime encoding) calls the original with `chainReceivedMediaOnly = YES` and `isHighAdLoadChainingEnabled = NO`, preserving all other arguments and logging once. Opening/playing the shared reel itself is not disabled.
- **Stories tray:** `_TtC27IGDirectInboxViewController27IGDirectInboxViewController -viewDidAppear:` and `-viewDidLayoutSubviews` are hooked. Once per inbox VC (associated objects), it reads `userSession`, creates `_TtC19IGPortableStoryTray25IGStoryTrayViewController` with `UIEdgeInsetsZero`, entryPoint 0, `analyticsModule=@"direct_inbox"`, `configureForDSA=NO`, `needsTopPadding=NO`, then follows UIKit containment order: `addChildViewController:` first, `beginAppearanceTransition:YES animated:NO` before loading/adding the tray view and wrapper to the hierarchy, `didMoveToParentViewController:` after adding, then `endAppearanceTransition`. On a mid-embed failure it logs the reason, balances `endAppearanceTransition:` if begun, removes the wrapper and detaches the child so no half-embedded state remains. It finds the largest `UICollectionView` in the inbox subtree (skipping the wrapper). Layout recomputes width = inbox bounds width, top = safe-area top, tray height = clamped `sizeThatFits:` 96–140 (default 118 when non-positive), sets wrapper/tray frames and brings the wrapper to front; it adjusts `contentInset.top` and `verticalScrollIndicatorInsets.top` only when the tray height changes from captured base values (skipping while `refreshControl.isRefreshing`), and shifts top-anchored content so Notes/chats start below the tray. If the user session or tray class/init/view is unavailable, it logs once per distinct failure reason (identical repeated reasons are suppressed) and leaves the inbox usable; the compact-entry fallback is not implemented in Phase 3. Init-family hooks (`initWithSurfaces...`, `initWithSundialPool...`) use `NS_RETURNS_RETAINED` prototypes for ARC ownership consistency (emitted LLVM IR checked during development to confirm no autorelease of the retained init result).

Still unverified: no runtime execution of any hook; surface filtering, cold-launch forcing, tab swiping, inbox filtering/Notes preservation, shared-reel chaining, native Stories tray initialization/layout, and on-device ARC behavior all require Phase 6 testing. Native tray embedding may prove unreliable on device; the agreed compact-entry fallback would then be needed. `_CodeSignature/CodeResources` remains unchanged and TrollStore installation is unverified.

### 1.8 Phase 4 TikTok tweak (complete, audited PASS; statically verified on host, 2026-12-18; runtime unverified)

Files: `tweaks/tiktok/Makefile`, `tweaks/tiktok/NoSocialsTikTok.m` (pure ObjC runtime hooks via `shared/include/NSRuntime.h`, no Logos/substrate; `NSRunAfterLaunch` + main-thread lazy install with retry).

Hooks implemented (exact prototypes/encodings verified against `MusicallyCore` metadata; full behavior list in `docs/REQUIREMENTS.md` §4):

- **Lazy install:** `TTKInstallWhenReady` waits for `TTKTabBarController` and `TTKTabBarManager` (main-thread check; retries every 0.5 s while attempt < 4, i.e. initial attempt plus up to four retries, logging every attempt) and then installs all hooks once via `dispatch_once`.
- **Tab bar controller (`TTKTabBarController`):** `reloadWithButtons:` (`v24@0:8@16`), `reloadWithButtons:forceBackToRoot:forceBackToFeed:` (`v32@0:8@16B24B28`), `buttonForType:` (`@24@0:8q16`), `setSelectedButtonType:` (`v24@0:8q16`), `updateSelectedButtonType:` (`v24@0:8q16`), `viewDidAppear:` (`v20@0:8B16`).
- **Tab bar manager (`TTKTabBarManager`):** `tabBarButtonTypes` (`@16@0:8`), `buttonForType:` (`@24@0:8q16`), `selectTabWithType:` (`v24@0:8q16`), `shouldSelectButtonWithType:previousSelectType:isByTap:` (`B36@0:8q16q24B32`), `trySelectButtonWithType:previousSelectType:isByTap:` (**verified `v36@0:8q16q24B32` → returns void, not BOOL**), `didSelectButtonWithType:previousSelectType:isByTap:` (`v36@0:8q16q24B32`), `tabButtonDidClick:isBySlide:` (`v28@0:8@16B24`), `didSetupTabBar:tabBar:` (`v32@0:8@16@24`).
- **Service/config:** `TikTokTabBarModuleService -tabBarButtonTypes` (`@16@0:8`); `_TtC16TikTokTabBarImpl21TTKTabBarConfigration -initialTab` and `-defaultInitialTab` (`q16@0:8`) return 3 (setters untouched).
- **Type detection:** `TTKTypeOfObject` checks `NSNumber`, integer-returning `type` method (encoded `q16@0:8` on `TTKTabBarButton`), then KVC `type`/`buttonType`/`itemType` under `@try/@catch`; unknown items are kept and logged once; all-filtered fallback keeps original; disallowed sources are allowed only 2 (Shoot), 3 (Inbox), 4 (Profile).
- **Cold launch:** first main-thread attempt only (`sTTKLaunchSelectionAttempted` never reset) from `TTKTabBarController -viewDidAppear:` or `TTKTabBarManager -didSetupTabBar:tabBar:`; responder search order weak manager, controller `dataSource` (`@16@0:8`), `customDelegate` (`@16@0:8`), controller itself; one 0.4 s retry if no responder, then log and give up. Background returns and later appearances never force.
- **Chaining blocks:** `AWENewAwemeDetailTableViewController -scrollToNextVideo` (`v16@0:8`, no-op), `-selectNextItem` (`B16@0:8`, NO), `AWENewFeedTableViewController -scrollToNextVideo` (`v16@0:8`, no-op), `AWEFeedContainerViewController -_onAwemeToNextVideoWithObjectID:` (`v24@0:8@16`, no-op). Other candidate metadata selectors (`scrollToNextBackgroundVideo`, `onAwemeToNextVideo:`) exist in the binary but were intentionally not hooked to keep the chaining block to the specific entry points above and avoid broader feed/background hooks.

Build and static checks (exact results on this Linux host):

- `make -C tweaks/tiktok clean && make -C tweaks/tiktok` succeeds with no warnings and produces `tweaks/tiktok/.theos/obj/NoSocialsTikTok.dylib` (100,480 bytes, arm64 Mach-O dylib; only `.o`/`.stamp` files under `tweaks/tiktok/.theos/obj`, no stray shared objects outside it). `scripts/check-dylib.sh` PASS: install name `@executable_path/Frameworks/NoSocialsTikTok.dylib`, no substrate/Cydia dependency or undefined substrate symbols.
- `otool -L` links only libobjc, Foundation, CoreFoundation, UIKit and libSystem. `llvm-nm -u` contains no TikTok app class symbols and no `MS*`/substrate symbols; source grep for `%hook|substrate|cydia|logos` finds none.
- Static metadata check (read-only temporary extraction of `MusicallyCore` from the decrypted IPA under `/tmp/opencode`, deleted afterwards; 118,385 `__objc_classlist` entries, 118,382 named classes parsed): all 7 hooked class names plus 3 referenced classes (`TTKTabBarButton`, `TTKInboxWidgetViewController`, `TTKTabBarBizService`) and all 24 hooked/referenced method selector/type-encoding pairs are present and match the prototypes used. Confirmed `TTKTabBarManager -trySelectButtonWithType:previousSelectType:isByTap:` encoding is `v36@0:8q16q24B32` (void), `-shouldSelectButtonWithType:previousSelectType:isByTap:` is `B36@0:8q16q24B32` (BOOL), and `-didSelectButtonWithType:previousSelectType:isByTap:` is `v36@0:8q16q24B32` (void). This is metadata/encoding evidence only; runtime behavior is unverified.
- `python3 scripts/build-ipa.py --app tiktok --dylib tweaks/tiktok/.theos/obj/NoSocialsTikTok.dylib --output build/NoSocialsTikTok.ipa` succeeded in 34.2 s (wall 34.41 s): `build/NoSocialsTikTok.ipa` 587,407,650 bytes; entries 4,260 → 4,261; main executable 97,232 → 77,696 bytes; `MusicallyCore` unchanged (985,674,016 bytes, CRC `6b5c9add`, SHA-256 `2ecf6d4bba5f68c5d287e8a298059e3f7d7e20d0782bbf821266219a9e9d83f7`). `python3 scripts/verify-artifacts.py --app tiktok --ipa build/NoSocialsTikTok.ipa` PASS in 20.08 s: 25 passed, 0 failed. The output IPA is kept in gitignored `build/` for Phase 6.
- `python3 -m py_compile scripts/*.py` PASS; `python3 -m unittest discover -s tests/pipeline -p 'test_*.py'` 27 tests OK; `bash scripts/verify-phase1.sh` PASS; `project-management/*.json` valid. Input IPA SHA-256 values unchanged: Instagram `abbcdc663b2e3e2b3dafdb1b6d8149a93c8f1bb5ad20d539558f439aaae5767f`; TikTok `7a441cc9a4514079c7330be689fdb9ce7a777862e89b31b54d38297f3672b54a`.

Phase 4 audit: PASS with non-blocking findings (no code change; recorded for Phase 6 device validation in `docs/ON_DEVICE_TESTING.md`): (a) warning — unknown/unreadable tab-item type objects are kept and all-filtered arrays fall back to the original, so unexpected tabs could remain if type detection fails (numeric types other than 2/3/4 are removed); (b) suggestion — the cold-launch one-shot guard keys off the first observed appearance rather than a launch timestamp if lazy hook installation ever finishes after the initial appearance; (c) suggestion — the `selectTabWithType:` responder selector is validated with `respondsToSelector:` only.

Still unverified: no runtime execution of any TikTok hook; lazy install timing against MusicallyCore loading, tab filtering/selection blocking, cold-launch Inbox forcing, and the shared/DM next-video chaining blocks all require Phase 6 device testing. `_CodeSignature/CodeResources` remains unchanged and TrollStore acceptance of the TikTok IPA is unverified.

### 1.9 Phase 5 integration verification (audited PASS; verified on host, 2026-12-18)

Phase 5 audit: PASS. Re-run from `/tmp` (cwd-independent): `bash scripts/verify-all.sh` PASS in 146 s (`VERIFY ALL PASSED`; Instagram 23 passed / 0 failed, TikTok 25 passed / 0 failed; input hashes unchanged; hygiene checks PASS) and `bash tests/pipeline/run_pipeline_poc.sh` PASS in 113 s. Final artifacts after the audit rebuild: `build/NoSocialsInstagram.ipa` 378,731,648 bytes, SHA-256 `f122f0bdeca719e822d6f3e2f427ca14f23a72b0ba6ec91a8e9d46e7a50062a1`; `build/NoSocialsTikTok.ipa` 587,407,651 bytes, SHA-256 `de4e8a94bdcbf90af517f97d20dff2699bda86a208e43e2676cfab37091741b9` (non-deterministic signing; recompute after rebuilding). One non-blocking tooling suggestion was recorded and not fixed: `scripts/verify-all.sh` hygiene grep treats grep errors (exit 2) like "no match" and its pattern omits `%orig`/non-`.m` sources; this affects only the optional source-hygiene check, not builds or artifacts.

Integration files: `scripts/build-all.sh` (one-command clean build + verification of both tweaks and both IPAs), `scripts/verify-all.sh` (full project verification), `docs/ON_DEVICE_TESTING.md` (Phase 6 handoff). No tweak/shared runtime logic or pipeline logic changed in Phase 5; only integration scripts, docs and state/tasks changed.

- `bash scripts/build-all.sh` (recorded wall ~107 s standalone; ~105 s as called from verify-all): toolchain check PASS; clean builds of `tweaks/instagram` and `tweaks/tiktok` with no compiler warnings; both dylibs pass `scripts/check-dylib.sh`; both IPAs built and verified. Latest recorded artifact sizes: `build/NoSocialsInstagram.ipa` 378,731,648 bytes and `build/NoSocialsTikTok.ipa` 587,407,651 bytes — sizes and SHA-256 values vary by a few bytes between rebuilds due to non-deterministic signing. Verifier results: Instagram 23 passed / 0 failed; TikTok 25 passed / 0 failed. Final line `BUILD ALL PASSED`.
- `bash scripts/verify-all.sh` (recorded wall 143 s, exit 0, final line `VERIFY ALL PASSED`): `bash -n` on `scripts/*.sh` and `tests/pipeline/*.sh`; `python3 -m py_compile` on `scripts/*.py` and `tests/pipeline/*.py`; toolchain check; pipeline unit tests 27 OK; `scripts/verify-phase1.sh` PASS (smoke build + check-dylib); `scripts/build-all.sh` PASS; independent re-verification of both final IPAs PASS (23/0 and 25/0); pinned input SHA-256 values unchanged and `ipas/` contains only the two inputs; state/tasks valid JSON; hygiene checks PASS (no stray `.o`/`.stamp` outside `.theos/obj`, no stray shared-source build dirs, no `build/tmp` leftovers, no leftover temp dirs, no forbidden `%hook|substrate|Cydia|MobileSubstrate|MSHook|logos` in tweaks/shared source, `build/` contains only the two expected IPAs). Optional `RUN_PIPELINE_POC=1` skip was reported explicitly when unset.
- `bash tests/pipeline/run_pipeline_poc.sh` (recorded wall 1m46.6s, exit 0): 27 unit tests OK; all negative checks rejected cleanly; smoke-dylib IPAs built (Instagram 30.1 s / 378,715,140 bytes; TikTok 39.7 s / 587,399,930 bytes) and verified (Instagram 9.3 s, 23/0; TikTok 20.4 s, 25/0); input IPA SHA-256 values unchanged; temp workspace and `build/tmp` cleaned.
- Host-side verification only: no device installation or launch has been performed; runtime behavior remains unverified until Phase 6.

### 1.10 Environment constraints

- Host is Linux; no Mac, Xcode or Apple `codesign` is available. Builds rely on Theos + the pinned Linux toolchain + SDK.
- `ipas/` must remain private and unmodified; build outputs are ignored by git.

## 2. Assumptions

- UI-level Objective-C runtime hooks on the discovered private classes can remove unwanted surfaces and keep DMs, Create/Shoot, Profile and Instagram Notes functional without server changes.
- The discovered classes/categories exist at runtime in these exact builds (Instagram 459.1.0, TikTok 48.2.0) as they do in binary metadata.
- TikTok's `MusicallyCore` classes will be loaded and registered in the ObjC runtime around/after `UIApplicationDidFinishLaunchingNotification`; if classes load later, a lazy/retry hook strategy will find them.
- Installing a re-signed modified IPA with an added `LC_LOAD_DYLIB` pointing at a dylib in `Payload/<App>.app/Frameworks/` works through TrollStore on the iPhone 8 Plus while preserving the original bundle ID, name, icon and entitlements, even with `_CodeSignature/CodeResources` copied unchanged (not regenerated).
- `ldid` can re-sign modified binaries while keeping the entitlements needed for the app to launch on the target device. Phase 2 verified entitlement extraction/signing/re-extraction equality statically, not launch behavior.
- `NSHookMethod` can intercept target behavior without fishhook/CydiaSubstrate-style symbol hooking. It resolves the selector on the target class (or its metaclass for class methods via `object_getClass(cls)`); when the selector is inherited, it adds an override to the target only (`class_addMethod` with the superclass IMP and type encoding) before replacing it with `method_setImplementation`. This preserves the superclass implementation for superclass and sibling instances/classes; `outOriginal` is the superclass IMP for a new override or the target's prior IMP when already implemented directly, so chaining and repeated hooks work.
- The native Instagram Stories tray can be embedded above the DM list via view-controller containment/layout hooks (implemented in Phase 3; runtime unverified); the agreed compact-entry fallback is not implemented yet and will be added only if Phase 6 shows native embedding is unreliable.
- Real accounts are available for device testing and UI-only modifications do not alter server protocols.

## 3. Hypotheses (to verify in later phases)

- Removing tab bar items and forcing the initial surface (Direct inbox / Inbox) prevents feed/discovery access from main navigation; deep links and shared content may still expose feed-like players.
- Best-effort blocks (Instagram shared reel → suggested reels; TikTok DM video → suggested videos) can intercept known feed/view-controller/data-source classes without breaking the shared video itself.
- Disabling `IGTabBarControllerSwipeCoordinator` (or equivalent swipe/scroll hooks) stops horizontal tab swiping without breaking vertical scrolling in the DM list.
- TikTok tab filtering via tab item `itemType` and `TTKTabBarController`/`TTKTabBarManager`/service classes works for cold launch, foregrounding and profile switching.
- Native Stories tray integration via `IGStoryTrayViewController` and `IGMainStoryTrayDataSource` is reliable enough on iOS 16; otherwise the compact-entry fallback satisfies the requirement.

## 4. Unknowns and limits

- **Runtime unverified**: no device or simulator execution yet (no Mac/Xcode). Phase 1 verification covers compile/link/static checks only; Phase 2 pipeline PoC statically verified temporary modified IPAs with the smoke dylib; Phase 3 statically verified the Instagram tweak dylib and patched IPA (`build/NoSocialsInstagram.ipa`), Phase 4 statically verified the TikTok tweak dylib and patched IPA (`build/NoSocialsTikTok.ipa`), and Phase 5 re-verified both final IPAs end to end on the host, but no hook has run at runtime; the smoke self-check runs only when loaded by an ObjC runtime on device. Exact selectors, Swift-mangled runtime names (`_TtC...`), ivars and hook effects must be confirmed in Phase 6 (metadata/encoding presence was checked, not runtime behavior). The compact-entry Stories fallback is not implemented in Phase 3; native tray embedding is unverified until Phase 6. TikTok's lazy install timing against `MusicallyCore` loading is likewise unverified. Phase 4 audit non-blocking risks to check on device: unknown/unreadable tab-item types are kept and all-filtered arrays fall back to the original (numeric types other than 2/3/4 are removed); the cold-launch one-shot guard keys off first observed appearance rather than a launch timestamp; the `selectTabWithType:` responder is `respondsToSelector:`-checked only.
- **Signing/CodeResources/TrollStore behavior unverified**: modified IPAs may be rejected or crash on launch; it is unknown which modified binaries/frameworks must be re-signed and whether `CodeResources` must be regenerated. Phase 2 leaves `_CodeSignature/CodeResources` untouched (not regenerated); both Phase 5 integrated IPAs are statically verified (Instagram 23/0, TikTok 25/0) but still not device-tested. Static checks cannot confirm device acceptance.
- **Tweak runtime concurrency note (Phase 1 audit, non-blocking)**: hook installation is intended to run on the main thread via `NSRunAfterLaunch`, and concurrent calls to `NSHookMethod` on the same inherited selector are not supported.
- **Private API drift**: undocumented classes/selectors can change between app versions; only Instagram 459.1.0 and TikTok 48.2.0 are targeted.
- **API alternative unavailable**: official APIs do not cover consumer DMs/Notes/profile editing; there is no supported API route.
- **iOS 17.0.1+ limit**: iPhone 13 on iOS 17.0.1+ cannot install via stock TrollStore; not solved in code.
- **External toolchain sources**: Theos repo URL, L1ghtmann `test-210562a` toolchain release, and theos/sdks `master-146e41f` SDK release are external artifacts that could move/disappear; `.tooling/` is not committed. Only the current local Theos commit is recorded in check output; the setup script clones the repository URL rather than a commit SHA.
- **Toolchain age**: LLVM 11.1.0-based toolchain is older than the app binaries; only C/Objective-C dylib builds have been exercised (no Swift compilation is planned; Swift classes are hooked via ObjC runtime names). Clang 11 may lack newer ObjC features; shared code stays plain Objective-C/Foundation.
- **Device/hardware scope**: target is iPhone 8 Plus (A11) on iOS 16.0–16.6.1; behavior on other iOS versions/devices is not validated.
- **TikTok Notes**: out of scope; no Notes handling planned.
- **Best-effort items**: shared-content chaining blocks and deep-link coverage are not guaranteed; they must not crash if hooks miss.
- **No allowlist/backend**: behavior applies to all accounts and cannot be rolled back remotely.

## 5. Risks

- **ToS / account bans**: modifying the client and possibly interacting with feed-blocking hooks may violate Instagram/TikTok terms; real accounts could be restricted. Use only accounts whose loss is acceptable.
- **Private API drift**: app updates or hidden runtime behavior can break hooks or crash the app; defensive checks reduce but do not eliminate this.
- **Runtime unverified until device tests**: all class/enum evidence and Phase 3/Phase 4 hook behavior are unverified until exercised on the iPhone 8 Plus.
- **TikTok type-detection fallback risk (Phase 4 audit warning)**: unknown/unreadable tab-item type objects are kept and an all-filtered tab array falls back to the original, so unexpected tabs could remain if type detection fails; numeric tab types other than 2/3/4 are removed.
- **Cold-launch timing and selector drift risk (Phase 4 audit suggestions)**: the TikTok cold-launch guard keys off first observed appearance rather than a launch timestamp if lazy hook installation finishes late, and the `selectTabWithType:` responder signature is only `respondsToSelector:`-checked.
- **Native Stories tray embedding risk**: the embedded `IGStoryTrayViewController` may fail to load data, size incorrectly, or conflict with the inbox scroll view; Phase 6 will determine whether the compact-entry fallback is required.
- **CodeResources / TrollStore install behavior unverified**: an incorrectly signed/injected IPA may fail to install or launch.
- **No Mac/Xcode**: limited debugging tooling (no lldb/Xcode); relies on Theos, ldid, LIEF and device logs.
- **Toolchain/external URL risk**: upstream release assets or repositories could change or be removed.
- **Device hard limit**: iPhone 13 on iOS 17.0.1+ cannot use stock TrollStore.
- **Detection**: a modified client may be detectable by server-side or client integrity checks; no guarantee against account restrictions.
