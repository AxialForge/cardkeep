# Third-party plugins CardKeep carries itself

## Android-only copies of Google ML Kit

Unchanged copies (MIT licence, see each LICENSE) of `google_mlkit_commons` 0.13.0,
`google_mlkit_text_recognition` 0.17.1 and `google_mlkit_barcode_scanning` 0.16.1 from pub.dev, with the
**iOS platform removed** (no `ios/` folder, no `ios:` entry in `pubspec.yaml`; `example/` and `test/` dropped).

Why: Flutter links every plugin a package depends on into every platform it declares. On iOS ML Kit brings
GoogleDataTransport, which sends usage logs to Google (iOS asked for cellular data at launch). CardKeep reads
text and QR codes on iPhone with Apple Vision instead (`packages/cardkeep_apple_vision`), so the iPhone build
must not contain ML Kit at all. Android is unchanged.

Wired in with `dependency_overrides` in the app's `pubspec.yaml`. To update ML Kit: copy the new versions from
the pub cache, delete `ios/`, `example/`, `test/`, remove the `ios:` lines, bump the versions here.

## camera_avfoundation 0.10.3+1, patched (iPhone camera)

A copy of the `camera` plugin's iOS implementation (BSD licence, see its LICENSE) from pub.dev, with
`example/`, `test/` and `darwin/Tests/` dropped and these changes, each marked `CardKeep patch` in the source:

- `CameraPlugin.swift`: the camera list also offers the multi-lens (virtual) back cameras,
  `builtInTripleCamera` and `builtInDualWideCamera`, reported as `wide`. Only a virtual camera switches lenses
  by itself; on a Pro iPhone it moves to the ultra wide when a card is closer than the main lens can focus
  (macro), as the Camera app does. CardKeep picks it by unique id (`IosCardCamera.preferredBackCamera`).
- `CaptureOutput.swift` / `DefaultCamera.swift`: `maxPhotoQualityPrioritization = .quality` on the photo
  output (set before the session runs) and `photoQualityPrioritization` on each shot, so iOS uses its full
  multi-frame processing. The plugin left both at `.balanced`.

On a virtual camera zoom 1.0 is the widest lens; CardKeep zooms to the main lens itself (`zoomBase`).

Wired in with `dependency_overrides`. To update: copy the new version from the pub cache, drop the same folders,
re-apply the patches (search the old copy for `CardKeep patch`), bump the version here.
