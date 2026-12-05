# Android-only copies of Google ML Kit

Unchanged copies (MIT licence, see each LICENSE) of `google_mlkit_commons` 0.13.0,
`google_mlkit_text_recognition` 0.17.1 and `google_mlkit_barcode_scanning` 0.16.1 from pub.dev, with the
**iOS platform removed** (no `ios/` folder, no `ios:` entry in `pubspec.yaml`; `example/` and `test/` dropped).

Why: Flutter links every plugin a package depends on into every platform it declares. On iOS ML Kit brings
GoogleDataTransport, which sends usage logs to Google (iOS asked for cellular data at launch). CardKeep reads
text and QR codes on iPhone with Apple Vision instead (`packages/cardkeep_apple_vision`), so the iPhone build
must not contain ML Kit at all. Android is unchanged.

Wired in with `dependency_overrides` in the app's `pubspec.yaml`. To update ML Kit: copy the new versions from
the pub cache, delete `ios/`, `example/`, `test/`, remove the `ios:` lines, bump the versions here.
