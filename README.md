# Sticker Vault for iPhone, v3.1 (com.bright.stickervault)

The iOS version of Sticker Vault Keyboard (Android DES-1, v2.0). It's built on Linux and signed when installed.

- **IPA:** `StickerVault-ios-3.1.ipa` (unsigned for distribution). It's pseudo-signed with ldid and carries the App Group entitlement. SideStore or iloader re-signs it with Bright's free Apple ID when it's installed.
- **Source:** `src/` (Swift 6.3.2 compiler in Swift 5 language mode; SwiftUI app plus UIKit extensions).
- **Design spec:** `/workspace/stickervault-design/DESIGN.md`, shared with the Android v3 build.
- **Build:** `src/setup-sdk26.sh` once, then `src/build.sh` (`VERSION=3.1 BUILDNUM=2` are the defaults). Output goes to `work/out/Payload` and the IPA lands here.
- **Tests:** `src/Tests/run-tests.sh` runs 60 pure-logic checks on Linux (32 from 3.0 + 28 new): send gesture, tags/search, ZIP (including interop with Python's zipfile), backup merge rules, index JSON, and for 3.1 the backup scope picker/manifest, per-folder zips, no tombstones in partial backups, cancel, and a cross-platform round trip with real Android 3.2.1 zips (`Tests/fixtures`, made by the Android app's own BackupFile/BackupScope code).
- **Toolchain (3.1):** everything is in `theos/` (not committed). Compiler: Swift 6.3.2 RELEASE for Debian 12 (`theos/swift63`). SDK: **iPhoneOS 26.5** from github.com/xybp888/iOS-SDKs (release iOS26.5-SDKs), because theos/sdks stops at 16.5. ld64-609, ldid and libclang_rt.ios.a still come from kabiroberai swift-toolchain-linux v2.3.0. `setup-sdk26.sh` makes arm64 copies of the SDK's arm64e-only swiftinterfaces, a resource dir without the Linux corelibs headers, and hides the SDK's generated `UIKitCore.tbd` (it lacks the Swift UIKit symbols). Deployment target is **iOS 17.0**; the binaries say SDK 26.5, so iOS 26/27 gives them the Liquid Glass design. No Apple ID, Xcode or Mac is needed.

## What's new in 3.1
- **Backups, same as Android 3.2.1.** Settings › Backup & export › Export backup… always asks first what to back up: Favourites (the default), each folder with its count and approximate size, or Everything. Then you choose one file or one file per folder (`sticker-vault-<folder>-YYYYMMDD.zip`), and Save to Files… (pick a folder) or Share…. Long-press any folder chip for "Back up this folder" (All → "Back up everything"). Partial backups hold only those stickers, their folders, tags and Favourites, never tombstones or settings, so restoring one never deletes anything. Files are streamed one sticker at a time: media STORED, JSON deflated, the same zip as Android. Each file is checked to be bigger than 0 B, and errors show the real reason. The work runs off the main thread with a glass progress card ("Backing up stickers: N of M", file k of n, Cancel). On iOS 26+ it also asks for a `BGContinuedProcessingTask` (system progress UI, keeps going if you leave the app) and always holds a `beginBackgroundTask`. Restore keeps the same merge rules, runs off the main thread, and maps a backup folder onto a local folder with the same name (case-insensitive), so Android per-folder zips don't create duplicates.
- **Liquid Glass (real, compiled against the iOS 26.5 SDK).** `.glassEffect` on chips (inside a `GlassEffectContainer` with `glassEffectID` morphing), toasts, the selection bar (`glassEffectTransition(.matchedGeometry)`), the backup progress card and star badges. `.glassProminent` / `.glass` button styles. The tab bar minimises on scroll (`tabBarMinimizeBehavior(.onScrollDown)`), and the system bars get glass automatically. In the keyboard there's a single `UIGlassEffect` view behind the tool strip, which keeps memory low. iOS 17–25 fall back to materials.
- **Faster chip.** Concurrency image pipeline: ImageIO downsampling to cell size × screen scale, `preparingForDisplay()` off the main thread, in-flight de-duplication (actor), a 192 MB cost-limited cache, and a `withTaskGroup` prefetcher. The prefetcher decodes the next 30 cells across all cores (`activeProcessorCount`), including animated previews. Synchronous cache hits keep 120 Hz scrolling hitch-free. The keyboard decodes thumbnails in detached tasks into a 16 MB cache.
- **Burgundy halo** replaces gold as the accent: ring #6D1A2C with a #8E2A3F inner highlight in light mode, and #B5475F / #D46A80 in dark mode, so it stays visible on the near-black background. The CGColors are re-resolved when the appearance changes.

## What's in the bundle (one app slot, 3 App IDs)
| Bundle | Bundle id (before SideStore adds the team suffix) | Why |
|---|---|---|
| StickerVault.app | com.bright.stickervault | The vault: folders, Favourites, Recent, search, import, tags, backup, export |
| StickerVaultKeyboard.appex | com.bright.stickervault.keyboard | Full typing keyboard with a SwiftKey-style toolbar and the sticker panel (RequestsOpenAccess) |
| StickerVaultShare.appex | com.bright.stickervault.share | "Share → Sticker Vault" from any app, with a folder picker |

There's one App Group, `group.com.bright.stickervault`. At install, iloader/isideload registers `group.<bundle>.<TEAMID>` and writes it into the Info.plist `ALTAppGroups` key. `Shared/AppGroup.swift` reads that key at runtime and falls back to `group.<main id>`. If no group is available, the app uses its own Documents folder, and the keyboard shows a "reinstall with SideStore/iloader" hint.

Free-ID cost: the first install uses **1 of 3 active app slots and 3 of the 10 App IDs per 7 days**. Weekly refreshes reuse the same IDs. I left out an iMessage sticker pack on purpose: it only works inside Messages, not Snapchat, and would take a 4th App ID. No paid-only entitlements are used (no iCloud, push or keychain sharing).

## How sending to Snapchat works on iPhone
iOS doesn't let a keyboard drop an image into another app (there's no equivalent of Android's commitContent). So:
1. In a Snapchat chat, switch to the Sticker Vault keyboard.
2. Hold a sticker: a burgundy ring and a tap at 1 s, then it's copied at 1.5 s. Double-tap or single tap can be chosen in Settings.
3. Tap and hold the message box, then Paste, then send. Animated stickers go on the clipboard as a GIF (an animated WebP uses its GIF copy). Stills go as PNG/JPEG. The clipboard item is local-only and expires after 10 minutes.

This needs **Allow Full Access**, because iOS blocks the clipboard and haptics for keyboards without it. The keyboard has no network code.

Other routes:
- **From the app:** open a sticker, tap Share, pick Snapchat in the share sheet.
- **Snapchat's own sticker drawer:** Settings › Export Favourites to Photos (album "Sticker Vault"), then in Snapchat go to Stickers › ✂︎ › New Sticker. That's one at a time, and animated stickers need Snapchat+.
- If an app pastes only a still frame, switch off "Animated stickers paste as GIF" or use Share.
- Not checked on a real device: whether Snapchat keeps a pasted GIF animated.

## Every next-version suggestion and its iOS status
B/N = from Bright or Noelle; D = from Designer. ✅ done, 🔁 changed to fit iOS, ❌ not possible on iOS (reason given).

| # | Suggestion | From | iOS status |
|---|---|---|---|
| 1 | Save GIFs/images and send them in Snapchat and similar apps | B | 🔁 Copy → paste, plus the share sheet (see above) |
| 2 | Auto-convert animated WebP and other animated imports to GIF on import | B | ✅ ImageIO: animated WebP/APNG/HEICS → looping GIF (≤512 px) |
| 3 | Keep both WebP and GIF | B | ✅ Original kept, plus `companion` GIF; Snapchat always gets the GIF |
| 4 | Hold to send (vibrate + halo at 1 s, send at 1.5 s), the default | B | 🔁 Same timing, 120 Hz halo; it copies at 1.5 s, then you paste |
| 5 | Settings switch to double-tap to send | B | 🔁 Hold / double-tap / tap; all copy |
| 6 | Folders with Default, Favourites and Recent tabs | B | ✅ In the app (tabs + folder chips) and the keyboard (toolbar + chips) |
| 7 | WhatsApp sticker import (Android folder picker) | B | 🔁 iOS can't read WhatsApp's storage. Instead: .wastickers/.zip packs from Files, Share → Sticker Vault, Photos picker, Paste |
| 8 | Share into the app with a folder choice | B | ✅ Share extension with folder list + New folder |
| 9 | Offline auto-tagging + tag search | B | ✅ Apple Vision on the phone: labels ≥0.6 + OCR words, first and middle frame; prefix search on every keystroke |
| 10 | Online tag refresh on Wi-Fi (Cloud Vision upgrade) | B | ✅ Bright's own key (stored in the Keychain, never backed up), Wi-Fi-only switch, quota back-off. 🔁 Runs while the app is open (no WorkManager-style background jobs on iOS) |
| 11 | Favourites never auto-changed; review prompt | B | ✅ Review screen (before/after, approve all / picked / skip) + Settings badge. 🔁 Badge instead of a notification |
| 12 | Google Drive backup and sync | B | 🔁 One-file backup (.zip: stickers, manifest, settings) saved through the Files picker, so Google Drive works; restore merges. ❌ Live two-way Drive sync: an iOS OAuth client is tied to the bundle id, which SideStore changes per team, so it needs Bright's Cloud Console. Possible later |
| 13 | "Super keyboard": full typing keyboard, SwiftKey-style toolbar, Stickers tab opens the vault | B | ✅ Custom keyboard: Stickers · Recent · Favourites · Search · Clipboard · Emoji · ABC/hide |
| 14 | Don't modify SwiftKey, build our own | B (settled 22 Nov) | ✅ All original code |
| 15 | iPhone version: vault, tags, share import, Drive, full keyboard; paste instead of direct send; WhatsApp via Photos/Files; iMessage packs are Messages-only | N (2 Dec) | ✅ Followed exactly |
| 16 | "Export to Photos" button: Favourites as one album for Snapchat's New Sticker | N (2 Dec) | ✅ "Sticker Vault" album; per sticker, per selection, Favourites, or all |
| 17 | How to put stickers in Snapchat's drawer (one at a time, animated needs Snapchat+) | N (2 Dec) | ✅ In-app Snapchat guide |
| 18 | Free Apple ID through SideStore; keyboard can't live inside LiveContainer | N (2 Dec) | ✅ Normal standalone app, one slot |
| 19 | Highest design standard + shared design spec for Android v3 | B (4 Dec) | ✅ DESIGN.md: tokens, type, spacing, springs, icon; used in every screen |
| 20 | Use iPhone 18 Pro Max hardware: 120 Hz, high-res, fast search | B (4 Dec) | ✅ CADisableMinimumFrameDurationOnPhone, CADisplayLink at 120 fps for the halo, 3× downsampled decoding, 5 columns on 6.9", in-memory search; still adapts to smaller phones and iPad |
| 21 | One free-ID slot, extension App IDs within 10/week | B/N | ✅ 1 slot, 3 App IDs |
| 22 | Snapchat routing (Snapchat always gets the GIF; share-sheet fallback) | D | 🔁 Clipboard always gets a Snapchat-friendly GIF/PNG; Share uses the GIF |
| 23 | Duplicate detection on import | D | ✅ SHA-256 |
| 24 | Edit tags with sources; removed tags never come back | D | ✅ Chips labelled you / on-device / online / folder |
| 25 | Folder name counts as a tag | D | ✅ |
| 26 | Search box inside the keyboard, live results | D | ✅ Search mode: one results row above the keys |
| 27 | Ranked word list + learned words; never in password fields; autocorrect off by default; hold a suggestion to forget it | D | ✅ 30k-word SCOWL list; iOS never loads custom keyboards in secure fields; also skipped for email/URL fields |
| 28 | Key preview, long-press accents + number hints, ₦ on the symbols page | D | ✅ |
| 29 | Hold space = keyboard picker; slide on space = move cursor | D | ✅ Slide. 🔁 Picker is on the 🌐 key (iOS's own input-mode list) |
| 30 | Optional key sound; dark/light follows the system | D | ✅ |
| 31 | Clipboard history (pin/delete, skip sensitive) | D | 🔁 Read only when the panel opens, and only with Full Access; hold to pin; unpinned items age out (30 kept). No per-item delete in the keyboard yet |
| 32 | Emoji panel (categories + recent) | D | ✅ |
| 33 | Free up space (cloud-only thumbnails) | D | ❌ Depends on live Drive sync (#12) |
| 34 | Sync rules: newest wins, Favourite has its own clock, 180-day tombstones, Recent merged | D | ✅ Used for backup restore (unit-tested) |
| 35 | Cloud Vision quota back-off | D | ✅ |
| 36 | Automatic sync every 6 h / after changes | D | ❌ iOS doesn't allow reliable scheduled background work for sideloaded apps; manual backup instead |
| 37 | Save to Gallery for Snapchat's New Sticker (Android v3) | D | ✅ Same as #16 |
| 38 | Paste-to-import from the clipboard | D (new for iOS) | ✅ |
| 39 | "Animated stickers paste as GIF" switch | D (new for iOS) | ✅ |
| 40 | iMessage sticker pack | D (considered) | ❌ Skipped on purpose: Messages-only and a 4th App ID |
| 41 | Direct share into Snapchat's camera (Snap Kit Creative Kit) | D (idea) | ❌ Not done: needs Bright to register a Snap Kit client ID; could be added later |
| 42 | Onboarding + keyboard status (Ready / Needs Full Access) | D (new for iOS) | ✅ |
| 43 | Automatic App Group discovery for SideStore/iloader re-signing | D (new for iOS) | ✅ |

## Known limits / untested
- Not run on a real device or simulator; there's no iOS simulator on Linux. What was checked: compile and link of all 3 targets (no Swift 6-mode warnings). Mach-O: SDK 26.5, min OS 17.0, with the iOS 26 symbols (Glass*, GlassEffectContainer, tabBarMinimizeBehavior, BGContinuedProcessingTaskRequest, UIGlassEffect) weak-linked. Also checked: `_NSExtensionMain`, entitlements, plist validity, the 60 Linux checks, and Android 3.2.1 restoring the iOS-made zips (everything, favourites, per-folder).
- `BGContinuedProcessingTask` is untested on a device. Its identifier must match `<bundle id>.backup.*` from Info.plist. If SideStore/iloader rewrites the bundle id (team suffix), the app skips it and keeps going with `beginBackgroundTask` (about 30 s once you leave the app, so stay in the app for big backups).
- Keyboard memory is kept low: static thumbnails only (animation plays in the app), a 16 MB thumbnail cache, a lazy word list and one glass view. iOS caps keyboards at roughly 60 to 70 MB.
- The IPA has no `_CodeSignature/CodeResources`; the installer's signer creates it.
- The 26.5 SDK is a community redistribution (xybp888/iOS-SDKs), as the 16.5 one from theos/sdks was. An official one needs Xcode and an Apple login.
