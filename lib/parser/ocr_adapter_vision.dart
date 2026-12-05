import 'package:cardkeep_apple_vision/cardkeep_apple_vision.dart';

import 'ocr.dart';

/// On-device OCR on iPhone with Apple Vision (no network, no Google SDK).
/// Kept out of parser imports so the parser stays pure Dart.
class VisionOcrAdapter implements OcrAdapter {
  @override
  Future<OcrPage> recognize(String imagePath) async {
    final lines = await AppleVision.recognizeText(imagePath);
    return OcrPage([
      for (final l in lines)
        OcrLine(
          l.text,
          left: l.left,
          top: l.top,
          width: l.width,
          height: l.height,
          confidence: l.confidence,
          angle: l.angle,
        ),
    ]);
  }
}
