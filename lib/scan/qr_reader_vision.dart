import 'package:cardkeep_apple_vision/cardkeep_apple_vision.dart';

import 'scan_pipeline.dart';

/// On-device QR reading on iPhone with Apple Vision.
class VisionQrReader implements QrReader {
  @override
  Future<List<String>> read(String imagePath) async => [
    for (final c in await AppleVision.detectQrCodes(imagePath)) c.value,
  ];

  @override
  Future<List<(String, QrBox?)>> readWithBoxes(String imagePath) async => [
    for (final c in await AppleVision.detectQrCodes(imagePath)) (c.value, (c.left, c.top, c.width, c.height)),
  ];
}
