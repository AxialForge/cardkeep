/// Apple Vision text and QR reading for CardKeep on iPhone.
///
/// Everything runs on the phone through Apple's Vision framework: no network,
/// no Google or other third-party SDK. Coordinates are image pixels of the
/// upright image, origin at the top left, like ML Kit's, so the card parser
/// sees the same geometry on Android and iOS.
library;

import 'package:flutter/services.dart';

/// One line of text Vision read.
class VisionTextLine {
  final String text;
  final double left, top, width, height;

  /// Vision's confidence for the best candidate, 0..1.
  final double confidence;

  /// How the line is turned, in degrees (0 = upright, about 180 = upside down),
  /// from the line's top edge.
  final double angle;

  const VisionTextLine(
    this.text, {
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.confidence,
    required this.angle,
  });

  factory VisionTextLine._fromMap(Map<Object?, Object?> m) => VisionTextLine(
    m['text'] as String,
    left: (m['left'] as num).toDouble(),
    top: (m['top'] as num).toDouble(),
    width: (m['width'] as num).toDouble(),
    height: (m['height'] as num).toDouble(),
    confidence: (m['confidence'] as num).toDouble(),
    angle: (m['angle'] as num).toDouble(),
  );
}

/// One QR code Vision found.
class VisionCode {
  final String value;
  final double left, top, width, height;

  const VisionCode(this.value, {required this.left, required this.top, required this.width, required this.height});

  factory VisionCode._fromMap(Map<Object?, Object?> m) => VisionCode(
    m['value'] as String,
    left: (m['left'] as num).toDouble(),
    top: (m['top'] as num).toDouble(),
    width: (m['width'] as num).toDouble(),
    height: (m['height'] as num).toDouble(),
  );
}

class AppleVision {
  AppleVision._();

  static const _channel = MethodChannel('cardkeep/apple_vision');

  /// Reads the text in the image at [imagePath], one entry per line, top to bottom.
  /// [languages] are BCP 47 codes in order of preference (Vision's accurate level).
  static Future<List<VisionTextLine>> recognizeText(
    String imagePath, {
    List<String> languages = const ['en-US', 'fr-FR', 'de-DE', 'es-ES', 'it-IT', 'pt-BR', 'nl-NL'],
  }) async {
    final raw = await _channel.invokeListMethod<Object?>('recognizeText', {'path': imagePath, 'languages': languages});
    return [for (final m in raw ?? const []) VisionTextLine._fromMap(m as Map<Object?, Object?>)];
  }

  /// Finds QR codes in the image at [imagePath].
  static Future<List<VisionCode>> detectQrCodes(String imagePath) async {
    final raw = await _channel.invokeListMethod<Object?>('detectQrCodes', {'path': imagePath});
    return [for (final m in raw ?? const []) VisionCode._fromMap(m as Map<Object?, Object?>)];
  }
}
