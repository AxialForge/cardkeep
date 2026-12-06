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

The scanner uses the Flutter `camera` plugin. Out of the box it opens **one physical lens** (the main wide
camera); on Pro iPhones that lens focuses no closer than about 20 cm, and the scanner's size gate (card at least
half the frame) is only met at 11 to 17 cm: the first iPhone scans were blurred. CardKeep now carries a patched
copy of the plugin's iOS side (`packages/third_party/camera_avfoundation`) and its own helper
(`packages/cardkeep_ios_camera`).

| # | What | State |
| --- | --- | --- |
| C1 | **Card zoom**: zoom so the card fills the frame from beyond the closest focus distance (Apple's AVCamBarcode approach), snapped to the sensor's full-detail 2x crop when close. Single and Batch only; Pile and Sweep use the main lens's whole view | Done (`lib/scan/close_focus.dart`) |
| C2 | Near-range, fast (not smooth) autofocus; no face-driven focus | Done |
| C3 | Wait for the lens to stop moving before every shot (auto and shutter button) | Done |
| C4 | **Live focus check**: sharpness of the card in each preview frame (`liveSharpness`, threshold from out-of-focus and sharp shots on the iPhone 18 Pro Max). Blur holds the automatic shot up to 2.5 s; "Move the phone back a little" only when the card is very close. Android unchanged | Done |
| C5 | Focus and exposure on the card's centre when the outline locks (`focusPointOfInterest`) | To do |
| C6 | **Multi-lens camera with automatic macro switching** (`builtInTripleCamera` / `builtInDualWideCamera`): goes to the ultra wide for close-ups like the Camera app. Zoom counted from the main lens (`zoomBase`) | Done, to verify on the phone (`CardKeep shot: ... lens` log) |
| C7 | Photo quality: `photoQualityPrioritization = .quality` (full multi-frame processing) on every shot; `maxPhotoDimensions` was already the format's largest | Done |
| C8 | **Live outline from Apple Vision** (`VNDetectDocumentSegmentationRequest`, rectangles as fallback) on upright frames; OpenCV measures it for the same gates, and stays the fallback and the Pile/Sweep detector. Also fixed: iPhone frames were turned on their side a second time, so the outline was in the wrong place | Done |
| C9 | **Camera Control and volume buttons take the picture** (`AVCaptureEventInteraction`, iOS 17.2+), only while the scanner's camera is on screen | Done |
| C10 | Camera Control light-press controls (zoom slider, `AVCaptureControl`, iOS 18) | To do (needs the capture session, i.e. another plugin patch) |
| C11 | Native iOS scanner screen (AVFoundation end to end) | Not needed for now: C6-C9 brought the native features into the Flutter scanner |

## iOS-only features worth adding

Ordered by value for a card app.

| # | Feature | Why | Effort |
| --- | --- | --- | --- |
| I1 | **Done.** **Apple Vision text recognition** (`VNRecognizeTextRequest`) instead of or alongside ML Kit | On-device, very accurate, no Google pods, ~40 MB smaller app, **fixes the simulator**. Vision also finds the card's edges live (C8) | M |
| I2 | **VisionKit document camera** (`VNDocumentCameraViewController`) | Apple's own scan sheet with auto edge detection, perspective fix and multi-page: a free "Batch" mode | S |
| I3 | **Live Text / DataScanner** (`DataScannerViewController`, iOS 16+) | Point the camera, tap a phone number or email to pick it up live | M |
| I4 | **Save to iPhone Contacts** (`CNContactViewController`) | One tap "Add to Contacts" with the native sheet; still opt-in, never reads the address book | S |
| I5 | **Share Extension** | Share a card photo or .vcf from Photos, Mail, AirDrop straight into Review | M |
| I6 | **Done.** **Widgets** (WidgetKit, `ios/CardKeepWidget`) | "Scan a card" (Home Screen small/medium, Lock Screen) opens the camera for one card; quick actions on the app icon (Scan a card, Batch scan, From photos, Review queue). **Follow-ups** (small, medium, large, Lock Screen): the count due today and overdue, the people by name with company and when, a tap opens the contact; counts only while App lock or Hide in recent apps is on, names redacted on a locked Lock Screen. Data: a snapshot the app writes to the App Group `group.com.axialforge.cardkeep` | M |
| I7 | **Done.** **Control Center / Action button control** (iOS 18+) | "Scan a card" control for Control Center, the Lock Screen and the Action button (same extension) | S |
| I8 | **App Intents / Siri / Shortcuts / Spotlight** | "Scan a business card", "Find Jane at Acme"; contacts show in Spotlight | M |
| I9 | **NameDrop-style handoff via AirDrop** | Share your own card as .vcf by AirDrop | S |
| I10 | **iCloud Drive backup folder** | Optional backups to the user's own iCloud Drive (still no CardKeep server) | S |
| I11 | **Mac app via "Designed for iPad" on Apple Silicon** | The iOS build runs on M-series Macs with almost no work: a quick start for the Mac question | S |

Suggested order: S0 → S1 → S2 → S6 → S7 → I1/I2 → S3 → S4 → S5 → I4 → I7 → S8 → S9, then the other I-items.
