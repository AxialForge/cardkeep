# cardkeep_apple_vision

CardKeep's text and QR reader and live card finder on iPhone, built on Apple's **Vision** framework
(`VNRecognizeTextRequest`, `VNDetectBarcodesRequest`, `VNDetectDocumentSegmentationRequest`,
`VNDetectRectanglesRequest`).

Why it exists: on iOS, Google ML Kit brings GoogleDataTransport, which sends usage logs to Google and made iOS
ask for cellular data at launch. CardKeep's rule is that nothing leaves the device, so on iPhone the reading is
done by Apple's own on-device framework instead. Android keeps ML Kit.

- iOS only (`flutter.plugin.platforms.ios`). The app picks it in `lib/app/providers.dart` when `Platform.isIOS`.
- No network, no third-party SDK, no model download.
- Output matches ML Kit's shape: one entry per line, image-pixel boxes with the origin at the top left, a
  confidence (0..1) and a line angle in degrees (0 upright, about 180 upside down).
- Language correction is off: it would "correct" names, emails and codes into dictionary words.

- `detectCard` takes an upright greyscale preview frame (~640 px) and returns candidate outlines: document
  segmentation first (it found the whole card on blurry test shots where edge search failed), then rectangles. The
  app keeps the one shaped like a card (`lib/scan/vision_card.dart`). One frame at a time; a call made while one is
  running answers `busy`.

App-side adapters: `lib/parser/ocr_adapter_vision.dart` and `lib/scan/qr_reader_vision.dart`.
