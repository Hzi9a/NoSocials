# NoSocials — On-Device Testing (Phase 6 Handoff)

Status: Phases 1–5 complete and audited PASS on the host (2026-12-18); Phase 6 on-device validation is in progress and awaiting owner testing. **No modified IPA has been installed or launched on a device yet.** Host-side checks (Mach-O/load-command/entitlement/zip verification) cannot prove runtime behavior; Phase 6 on the iPhone 8 Plus is required before any behavior below is considered verified.

## 1. Target and hard limits

- **Target device:** jailbroken **iPhone 8 Plus (A11, arm64)** on **iOS 16.0–16.6.1** with **TrollStore**.
- **Hard limit:** an **iPhone 13 on iOS 17.0.1+ cannot install via stock TrollStore** (TrollStore supports up to iOS 16.6.1, 16.7 RC and 17.0 only). This is not solved in code; keep the iPhone 13 out of Phase 6.
- **Same identity, not side-by-side:** both modified IPAs keep the original bundle IDs (`com.burbn.instagram`, `com.zhiliaoapp.musically`), display names and icons. They install **in place of** the official apps; you cannot keep both the official and modified copy installed under the same bundle ID.
- **Account / ToS risk:** modifying the real apps violates Instagram/TikTok terms and may trigger account restrictions or bans. Test only with accounts the group can afford to lose. Do **not** share or redistribute either the decrypted source IPAs or the modified IPAs; keep `ipas/` private and treat both inputs as read-only.
- **Static-only signing:** built on Linux with Theos + `ldid`; `_CodeSignature/CodeResources` is copied unchanged from the source IPAs (not regenerated). TrollStore/iOS acceptance is unverified until tested.
- **No allowlist:** changes apply to every account logged into the modified apps.

## 2. Artifacts to test

Build fresh artifacts before testing (from the repo root on Linux, no sudo):

```bash
bash scripts/build-all.sh   # clean-builds both tweaks, builds and verifies both IPAs
bash scripts/verify-all.sh  # full project verification (~2.5 min)
sha256sum build/NoSocialsInstagram.ipa build/NoSocialsTikTok.ipa
```

| App | Artifact | Bundle ID / version | Injected dylib | Latest recorded size | Latest recorded SHA-256 |
| --- | --- | --- | --- | --- | --- |
| Instagram | `build/NoSocialsInstagram.ipa` | `com.burbn.instagram` / 459.1.0 | `Payload/Instagram.app/Frameworks/NoSocialsInstagram.dylib` | 378,731,648 bytes | `f122f0bdeca719e822d6f3e2f427ca14f23a72b0ba6ec91a8e9d46e7a50062a1` |
| TikTok | `build/NoSocialsTikTok.ipa` | `com.zhiliaoapp.musically` / 48.2.0 | `Payload/TikTok.app/Frameworks/NoSocialsTikTok.dylib` | 587,407,651 bytes | `de4e8a94bdcbf90af517f97d20dff2699bda86a208e43e2676cfab37091741b9` |

Sizes and SHA-256 values are from the latest Phase 5 verification run and **vary by a few bytes between rebuilds** (non-deterministic signing); always recompute SHA-256 after rebuilding. Both IPAs are gitignored build outputs left in `build/` for Phase 6.

## 3. Transfer to the iPhone

The IPAs are large (~379 MB Instagram, ~587 MB TikTok). Use whichever method already works for you:

- **AirDrop / Files:** transfer the IPA into Files (or directly to the TrollStore share target).
- **Local HTTP server (same Wi-Fi/LAN only):** from the repo root run `python3 -m http.server 8000 --directory build`, open `http://<linux-host-ip>:8000/NoSocialsInstagram.ipa` in Safari on the phone, then share/download it to TrollStore. Stop the server afterwards and do not expose it to the public internet.
- Any existing private transfer path you already use for IPAs.

## 4. Install via TrollStore

1. Save/keep the decrypted original IPA in `ipas/` (already done; never delete it) before changing anything installed on the phone.
2. Open the modified IPA with TrollStore (AirDrop/Files → Share → TrollStore, or the TrollStore install prompt).
3. Because the bundle ID matches the official app, installation may be refused/conflict if the official app is installed. If so, **uninstall the official app first** (the decrypted IPA is already saved), then install the modified IPA. Expect a possible fresh login and differences in local app data, notifications/push, or caches.
4. **Do not update** either app while testing; the tweaks target Instagram 459.1.0 and TikTok 48.2.0 only.
5. Confirm the home-screen icon and name are unchanged and the app launches.
6. If TrollStore refuses to install or re-signs unexpectedly, capture the exact message/error screenshot and note what happened.

## 5. Phase 6 test checklist

Force-quit the app before each "cold launch" check. Keep screenshots/video of any failure and any layout/gesture oddity. Record results in the last column.

### Instagram (459.1.0)

| Done | Check | Expected / pass criteria | Result / notes |
| --- | --- | --- | --- |
| [ ] | Cold launch | Force-quit, launch: lands on **Messages/Direct** inbox; no Home feed flash or landing | |
| [ ] | Stories tray | Native Stories tray visible at top of Direct inbox, above Notes/DMs; not blank, clipped or overlapping | |
| [ ] | Tabs | Bottom/nav bar shows only **Messages, Create, Profile** | |
| [ ] | Removed surfaces | Home/Reels/Explore/Search are not reachable from main navigation | |
| [ ] | Tab swiping | Horizontal swipe between main tabs does nothing; vertical DM scrolling still works | |
| [ ] | Create flow | Create tab opens and can post a video and a Story | |
| [ ] | Profile | Profile opens, edits and posts work | |
| [ ] | DM reply | Receive/open a DM thread and send a reply | |
| [ ] | DM video/reel playback | Video/reel shared in a DM opens and plays | |
| [ ] | Chaining block (best effort) | No chaining/swiping from a shared reel into suggested reels; shared reel itself still plays | |
| [ ] | Notes | Notes tray visible; posting/editing and replying to Notes work | |
| [ ] | Background return | Switch to Profile, background the app, return: stays on Profile (not forced back to Messages) | |
| [ ] | Deep link | Open a reel/explore deep link (e.g. from Safari/Messages): lands on Messages, not a feed | |

### TikTok (48.2.0)

| Done | Check | Expected / pass criteria | Result / notes |
| --- | --- | --- | --- |
| [ ] | Cold launch | Force-quit, launch: lands on **Inbox**; no Homepage feed flash or landing | |
| [ ] | Tabs | Only **Inbox, + (Shoot/Create), Profile** tabs are shown | |
| [ ] | Removed tabs | No Homepage/Discover/Friends/Mall tabs; tapping/swiping cannot reach them | |
| [ ] | Create (+) | Opens and posts a video, a photo and a Story | |
| [ ] | Profile | Profile opens, edits and posts work | |
| [ ] | DM reply | Receive/open a DM thread and send a reply | |
| [ ] | DM-shared video playback | Video shared in a DM opens and plays | |
| [ ] | Chaining block (best effort) | Next/suggested video chaining from a DM-shared video is blocked; the shared video still plays | |
| [ ] | Background return | Switch to + or Profile, background the app, return: stays on that tab (not forced back to Inbox) | |
| [ ] | No feed reachable | Homepage/feed is not reachable from main navigation | |
| [ ] | Inbox widget | Inbox widget/content renders normally (left untouched by tweak) | |

### Both apps

| Done | Check | Expected / pass criteria | Result / notes |
| --- | --- | --- | --- |
| [ ] | Launch stability | Modified app launches without crash, black screen or immediate exit | |
| [ ] | Layout/gestures | No blank/overlapping Stories tray or broken layout/gestures; note issues with screenshots | |
| [ ] | Launch without build prefix | Installing via TrollStore works with unchanged bundle ID/name/icon | |

## 6. How to report results

- Provide screenshots or a short screen recording for each failed check, plus **precise reproduction steps**.
- State whether the launch was **cold** (force-quit first) or **warm** (returning from background), and what you tapped just before the issue.
- On a crash: note the last action, whether it happens every time, and whether a fresh login/state changes it.
- Log capture (optional but helpful): filter for `[NoSocials]` in **Console.app** on macOS, or on Linux run `idevicesyslog | grep '\[NoSocials\]'` if `libimobiledevice` tools are installed. Include the relevant log lines. If no logs are available, request a diagnostic build.
- Remember: host-side verification cannot prove runtime behavior. Only your device results count as runtime evidence.

## 7. Phase 6 triage and iteration

After results are reported, findings will be triaged, the tweak/runtime code fixed if needed, artifacts rebuilt and re-verified on the host, and the affected checklist items retested on the iPhone 8 Plus. Keep `ipas/` untouched throughout; never redistribute the IPAs.

## 8. Known non-blocking risks and runtime-unverified items

Recorded from the Phase 1–4 audits and static verification; none are fixed in Phase 5:

- **Phase 4 audit warning — TikTok unknown tab types:** tab items whose type is unknown/unreadable are kept, and an array filtered down to zero falls back to the original, so unexpected tabs could remain if type detection fails. Numeric tab types other than 2/3/4 are still removed.
- **Phase 4 audit suggestion — cold-launch timing:** the one-shot cold-launch guard keys off the first observed tab-bar appearance, not a launch timestamp. If lazy hook installation ever finishes after the tab bar's initial appearance, the first force attempt may be late or missed.
- **Phase 4 audit suggestion — responder signature:** the `selectTabWithType:` responder is validated with `respondsToSelector:` only (no type-encoding check). If the signature drifts, it could misbehave; verify on device.
- **Stories tray lifecycle/layout (Instagram):** native `IGStoryTrayViewController` embedding, sizing, scrolling/insets and refresh-control interaction are unverified; the agreed compact-entry fallback is not implemented and may be needed if embedding is unreliable.
- **Lazy-install timing (TikTok):** hooks wait for `MusicallyCore` classes via `NSRunAfterLaunch` + 0.5 s retries (initial attempt plus up to 4); whether this reliably beats the first tab-bar creation on device is unverified.
- **Selector/private API drift:** class/selector/encoding presence was confirmed in binary metadata only; runtime ownership and behavior are unverified. Missing hooks log once with `[NoSocials]` and fail open.
- **CodeResources / TrollStore acceptance:** `_CodeSignature/CodeResources` is copied unchanged from the source IPA; whether TrollStore installs and iOS launches both modified IPAs is unverified.
- **Deep links / chaining blocks:** best effort only; pushes, shared content and future entry points may still reach feed-like players.
- **Account / ToS risk:** real accounts are used; client modification may be detected or restricted server-side. No allowlist means all accounts are affected.
- **TikTok Notes:** out of scope; no Notes handling was added.
- **Device scope:** only iPhone 8 Plus (arm64), iOS 16.0–16.6.1, TrollStore is targeted; other devices/iOS versions (including iPhone 13 on 17.0.1+) are unsupported.
