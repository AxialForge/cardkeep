# CardKeep on iOS: status and roadmap

Test device: **iPhone 18 Pro Max** (iOS 27). Build Mac: Xcode 27.2, Flutter 3.47.7, CocoaPods 1.17.
Branch: `ios-port`.

## Where it stands (2026-12-04)

| Area | State |
| --- | --- |
| Device build (arm64, unsigned) | **Builds** (`flutter build ios --release --no-codesign`, 107 MB) |
| Simulator build | **Builds and runs** (arm64) since ML Kit left the iOS build |
| Signing / install on the iPhone | Not done (needs an Apple Developer team) |
| Permission texts (camera, photos, Face ID, local network, NFC) | **Added** in `ios/Runner/Info.plist` |
| Native channel `cardkeep/incoming` | Android only. iOS has no handler, so calls fail |
| Text and QR reading | **Apple Vision** on iPhone (`packages/cardkeep_apple_vision`), ML Kit on Android only. No Google code in the iOS app (37 MB). Checked on a rendered test card on the Mac; not yet on real cards |
| NFC tap cards | `PlatformInfo.canTap` is Android only; no entitlement |
| Reminders | `PlatformInfo.hasReminders` is Android only |
| App lock (local_auth) | Should work once Face ID text is in (done); untested |
| Sync to desktop (phone as server) | Compiles; iOS stops it in the background (see S5) |
| Updates | Not applicable: iOS installs come from TestFlight / App Store / sideload |

### Fixes already made on `ios-port`

1. iOS minimum raised **15.0 → 15.5** (`project.pbxproj`, `Podfile`): `google_mlkit_barcode_scanning` requires it.
2. OpenCV (`dartcv4`) native build forced to the **Ninja** generator (`hooks.user_defines` in `pubspec.yaml`).
   dartcv4 2.2.2 hardcodes `DEPLOYMENT_TARGET=12.0`; with the Xcode generator Xcode 27 rejects that
   (supported range is 15.0+). Ninja skips the Xcode try-compile. Needs `brew install cmake ninja` on the Mac.
   If a build ever says "generator Ninja does not match Xcode", delete `.dart_tool/hooks_runner/shared/dartcv4/build`.
3. Permission strings added to `Info.plist`.
4. `permission_handler` permissions switched on in the `Podfile` (`PERMISSION_CAMERA`, `PERMISSION_NOTIFICATIONS`):
   without them iOS never shows the prompt and the app is told "denied".
5. **ML Kit replaced by Apple Vision on iPhone** (I1). ML Kit's GoogleDataTransport sent usage logs to Google and
   made iOS ask for cellular data at launch. ML Kit stays on Android through Android-only copies in
   `packages/third_party` (see its README), wired with `dependency_overrides`.
6. OpenCV also builds with Ninja for macOS, so `flutter test` runs on the Mac.

## Roadmap

### S0 Run it at all (this week)

| # | Task | Notes |
| --- | --- | --- |
| S0.1 | Apple Developer account (free works for 7-day installs; $99/yr for TestFlight) | Your decision |
| S0.2 | Set `DEVELOPMENT_TEAM` in Xcode → Runner → Signing, plug in the iPhone 18 Pro Max, Developer Mode on (Settings → Privacy & Security) | |
| S0.3 | `flutter run -d <iphone>` and do a first-launch smoke test | |
| S0.4 | ~~Simulator~~ **Done by I1.** Was: Google ML Kit has **no arm64 simulator slice**, so the pods force `EXCLUDED_ARCHS=arm64` and the app is x86_64. iOS 27 simulators no longer run x86_64 apps ("Needs to Be Updated"). Options: (a) test on the phone only, (b) a `simulator` build flavour that swaps ML Kit for Apple Vision (see I1), which also fixes this | Recommend (b) once I1 exists |

### S1 Native glue (`cardkeep/incoming` channel) for iOS

Android implements these in Kotlin; iOS needs Swift in `AppDelegate.swift` (or a small plugin):

| Method | iOS version |
| --- | --- |
| `openExternal` | `UIApplication.shared.open(url)` |
| `copySensitive` | `UIPasteboard.general.setItems(..., options: [.localOnly: true, .expirationDate: +60s])` |
| `setSecure` | Hide content on `sceneWillResignActive` (blur overlay); iOS has no FLAG_SECURE. Optional: hide during screen recording via `UIScreen.isCaptured` |
| `openNfcSettings` | Not possible on iOS; return false and hide the button |
| `takeVcf` (incoming .vcf) | Register `CFBundleDocumentTypes` for `public.vcard`, plus a **Share Extension**, then pass the file through the channel |
| `tel` / `smsto` | Already covered by `url_launcher` |

### S2 Scanning

| # | Task |
| --- | --- |
| S2.1 | Single-card scan on the iPhone 18 Pro Max: camera preview, auto-capture, ML Kit text, OCR parse |
| S2.2 | Batch and Pile modes (OpenCV): check speed and memory on the device |
| S2.3 | Pairing QR reading (barcode ML Kit) |
| S2.4 | Glare / held-in-hand handling on the iPhone camera (exposure lock behaves differently from Android) |
| S2.5 | Record `.ocr.json` fixtures from the iPhone into the test set |

### S3 NFC tap cards

`nfc_manager` supports iOS. Needed: entitlement `com.apple.developer.nfc.readersession.formats` (NDEF, TAG),
a Runner `.entitlements` file, NFC capability on the App ID (paid account), then the iPhone flow from roadmap
S14.4: one system sheet per read, with a "Tap next" button. Set `PlatformInfo.canTap` to include iOS.

### S4 Reminders and notifications

`flutter_local_notifications` works on iOS: add `DarwinInitializationSettings`, ask for permission at the
existing explain-first card, and set `hasReminders` to include iOS. Test the daily digest after a reboot.

### S5 Sync to desktop

The phone runs `HttpServer.bindSecure` while the Sync screen is open. On iOS:
- The first bind triggers the **Local Network** prompt (text added). Test that the Windows PC can reach the phone.
- iOS suspends the server when the app goes to the background or the screen locks. Keep the
  `wakelock_plus` behaviour and say on screen "Keep CardKeep open while syncing".
- Check the PC accepts the iPhone's Wi-Fi address (private range / `.local`).

### S6 Files, backup, import/export

- `ocr_capture_screen.dart` uses `getExternalStorageDirectory()`, which throws on iOS. Use the app Documents folder there.
- Add `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` so backups show in the Files app.
- Check `file_picker`, `share_plus`, `open_filex` and the backup schedule (no background timer on iOS: run the backup when the app opens).

### S7 App lock and privacy

Face ID through `local_auth`, the app-switcher blur (roadmap S15.3 iOS part), and the lock on return from background.

### S8 Polish

App icon set and launch screen in CardKeep colours, Dynamic Type and Dark Mode check, safe areas on the
Dynamic Island, VoiceOver labels.

### S9 Distribution (decision)

| Option | Cost | Notes |
| --- | --- | --- |
| Personal install from Xcode | Free | Expires every 7 days |
| TestFlight | $99/yr | Up to 10,000 testers, 90-day builds |
| App Store | $99/yr + review | Privacy label is easy: no data collected |

## Camera on iPhone

The scanner uses the Flutter `camera` plugin, which opens **one physical lens** (the main wide camera) with
continuous autofocus. On Pro iPhones that lens focuses no closer than about 20 cm, and the scanner's size gate
(card at least half the frame) is only met at 11 to 17 cm: the first iPhone scans were blurred.

| # | What | State |
| --- | --- | --- |
| C1 | **Card zoom**: zoom so the card fills the frame from beyond the closest focus distance (Apple's AVCamBarcode approach), snapped to the sensor's full-detail 2x crop when close. Single and Batch only; Pile and Sweep stay wide | Done (`packages/cardkeep_ios_camera`, `lib/scan/close_focus.dart`) |
| C2 | Near-range, fast (not smooth) autofocus; no face-driven focus | Done |
| C3 | Wait for the lens to stop moving before every shot (auto and shutter button) | Done |
| C4 | Blur holds the automatic shot up to 2.5 s on iPhone with "Move the phone back a little"; Android unchanged | Done |
| C5 | Focus and exposure on the card's centre when the outline locks (`focusPointOfInterest`) | To do |
| C6 | **Virtual camera with automatic macro switching** (`builtInTripleCamera` / `builtInDualWideCamera`, ultra-wide for close-ups like the Camera app). Needs a native camera (the `camera` plugin offers physical lenses only): see I2/C8 | To do |
| C7 | Photo quality: `photoQualityPrioritization = .quality` (Deep Fusion / Photonic Engine on text), `maxPhotoDimensions` 24/48 MP on the 2x crop | To do (native camera) |
| C8 | **Native iOS scanner screen** (AVFoundation + Vision `VNDetectDocumentSegmentationRequest`), replacing the Flutter camera on iPhone: macro switching, focus/exposure on the card, Vision edge detection instead of OpenCV, capture with the **Camera Control button** and volume buttons (`AVCaptureEventInteraction`) | Proposed |

## iOS-only features worth adding

Ordered by value for a card app.

| # | Feature | Why | Effort |
| --- | --- | --- | --- |
| I1 | **Done.** **Apple Vision text recognition** (`VNRecognizeTextRequest`) instead of or alongside ML Kit | On-device, very accurate, no Google pods, ~40 MB smaller app, **fixes the simulator**. Also `VNDetectRectanglesRequest` can find the card edges natively | M |
| I2 | **VisionKit document camera** (`VNDocumentCameraViewController`) | Apple's own scan sheet with auto edge detection, perspective fix and multi-page: a free "Batch" mode | S |
| I3 | **Live Text / DataScanner** (`DataScannerViewController`, iOS 16+) | Point the camera, tap a phone number or email to pick it up live | M |
| I4 | **Save to iPhone Contacts** (`CNContactViewController`) | One tap "Add to Contacts" with the native sheet; still opt-in, never reads the address book | S |
| I5 | **Share Extension** | Share a card photo or .vcf from Photos, Mail, AirDrop straight into Review | M |
| I6 | **Widgets** (WidgetKit) | Home/Lock Screen: "3 follow-ups due", quick Scan button | M |
| I7 | **Control Center / Action button control** (iOS 18+) | "Scan a card" on the iPhone 18 Pro Max's Action button or Camera Control | S |
| I8 | **App Intents / Siri / Shortcuts / Spotlight** | "Scan a business card", "Find Jane at Acme"; contacts show in Spotlight | M |
| I9 | **NameDrop-style handoff via AirDrop** | Share your own card as .vcf by AirDrop | S |
| I10 | **iCloud Drive backup folder** | Optional backups to the user's own iCloud Drive (still no CardKeep server) | S |
| I11 | **Mac app via "Designed for iPad" on Apple Silicon** | The iOS build runs on M-series Macs with almost no work: a quick start for the Mac question | S |

Suggested order: S0 → S1 → S2 → S6 → S7 → I1/I2 → S3 → S4 → S5 → I4 → I7 → S8 → S9, then the other I-items.
