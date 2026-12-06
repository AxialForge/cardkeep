/// Apple Vision text, QR and live card-outline reading for CardKeep on iPhone.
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

/// A possible card outline in a live frame.
class VisionQuad {
  /// Corners as x, y pairs in frame pixels (origin top left): top left, top
  /// right, bottom right, bottom left as Vision names them.
  final List<double> corners;
  final double confidence;

  /// `document` (Vision's document segmentation) or `rectangle`.
  final String source;

  const VisionQuad(this.corners, {required this.confidence, required this.source});

  factory VisionQuad._fromMap(Map<Object?, Object?> m) => VisionQuad(
    [for (final v in m['corners'] as List<Object?>) (v as num).toDouble()],
    confidence: (m['confidence'] as num).toDouble(),
    source: m['source'] as String,
  );
}

/// What Vision saw in one live frame.
class VisionCardFrame {
  final List<VisionQuad> candidates;

  /// Time Vision took, in milliseconds.
  final double ms;

  /// The previous frame was still in Vision, so this one was skipped.
  final bool busy;

  /// Size of the image Vision looked at (photos: a small upright copy).
  final int width, height;

  const VisionCardFrame(this.candidates, {this.ms = 0, this.busy = false, this.width = 0, this.height = 0});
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

  /// Finds card outlines in an upright greyscale preview frame ([width] x
  /// [height], one byte per pixel, no row padding). One frame at a time: a
  /// call made while the last is still running returns `busy` with nothing.
  static Future<VisionCardFrame> detectCard(Uint8List gray, int width, int height) async {
    final raw = await _channel.invokeMapMethod<String, Object?>('detectCard', {
      'bytes': gray,
      'width': width,
      'height': height,
    });
    if (raw == null) return const VisionCardFrame([]);
    if (raw['busy'] == true) return const VisionCardFrame([], busy: true);
    return VisionCardFrame(
      [for (final m in raw['candidates'] as List<Object?>? ?? const []) VisionQuad._fromMap(m as Map<Object?, Object?>)],
      ms: (raw['ms'] as num?)?.toDouble() ?? 0,
    );
  }

  /// Finds card outlines in a photo ([jpeg]: JPEG or HEIC bytes, EXIF
  /// orientation applied). Corners are normalised: 0..1 of the upright photo's
  /// width and height, origin top left. [VisionCardFrame.width] / `height` give
  /// the size Vision looked at (for shape checks).
  static Future<VisionCardFrame> detectCardInPhoto(Uint8List jpeg) async {
    final raw = await _channel.invokeMapMethod<String, Object?>('detectCardInPhoto', {'bytes': jpeg});
    if (raw == null) return const VisionCardFrame([]);
    return VisionCardFrame(
      [for (final m in raw['candidates'] as List<Object?>? ?? const []) VisionQuad._fromMap(m as Map<Object?, Object?>)],
      ms: (raw['ms'] as num?)?.toDouble() ?? 0,
      width: (raw['width'] as num?)?.toInt() ?? 0,
      height: (raw['height'] as num?)?.toInt() ?? 0,
    );
  }

  /// Finds QR codes in the image at [imagePath].
  static Future<List<VisionCode>> detectQrCodes(String imagePath) async {
    final raw = await _channel.invokeListMethod<Object?>('detectQrCodes', {'path': imagePath});
    return [for (final m in raw ?? const []) VisionCode._fromMap(m as Map<Object?, Object?>)];
  }
}
