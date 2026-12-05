# cardkeep_apple_vision

CardKeep's text and QR reader on iPhone, built on Apple's **Vision** framework
(`VNRecognizeTextRequest`, `VNDetectBarcodesRequest`).

Why it exists: on iOS, Google ML Kit brings GoogleDataTransport, which sends usage logs to Google and made iOS
ask for cellular data at launch. CardKeep's rule is that nothing leaves the device, so on iPhone the reading is
done by Apple's own on-device framework instead. Android keeps ML Kit.

- iOS only (`flutter.plugin.platforms.ios`). The app picks it in `lib/app/providers.dart` when `Platform.isIOS`.
- No network, no third-party SDK, no model download.
- Output matches ML Kit's shape: one entry per line, image-pixel boxes with the origin at the top left, a
  confidence (0..1) and a line angle in degrees (0 upright, about 180 upside down).
- Language correction is off: it would "correct" names, emails and codes into dictionary words.

App-side adapters: `lib/parser/ocr_adapter_vision.dart` and `lib/scan/qr_reader_vision.dart`.
