import 'dart:typed_data';

import 'card_detector.dart';
import 'finger_quad.dart';

/// One camera preview buffer, as the `camera` plugin hands it over, reduced to
/// what the scanner reads. Pure data, so the conversion is testable without a camera.
///
/// Android gives three planes (Y, U, V) in the sensor's landscape orientation.
/// iPhone gives two (Y, interleaved CbCr: NV12) already turned upright, because
/// the iOS plugin rotates its video output to the device orientation.
class CameraBuffer {
  final int width, height;
  final Uint8List y;
  final int yStride;

  /// Cb samples (half size); for NV12 the interleaved CbCr plane.
  final Uint8List? u;

  /// Cr samples (half size); for NV12 the same interleaved plane as [u].
  final Uint8List? v;
  final int uStride, vStride, uPixelStride, vPixelStride;

  /// Where Cr starts within [v]: 1 for NV12, else 0.
  final int vOffset;

  /// 90 or 270 as the plugin reports it (iOS always says 90).
  final int sensorOrientation;

  const CameraBuffer({
    required this.width,
    required this.height,
    required this.y,
    required this.yStride,
    this.u,
    this.v,
    this.uStride = 0,
    this.vStride = 0,
    this.uPixelStride = 1,
    this.vPixelStride = 1,
    this.vOffset = 0,
    required this.sensorOrientation,
  });

  /// Builds a buffer from the plugin's planes: three planes (I420/YUV_420_888)
  /// or two (NV12, iPhone). [bytesPerPixel] is often null on iOS.
  factory CameraBuffer.fromPlanes({
    required int width,
    required int height,
    required List<({Uint8List bytes, int bytesPerRow, int? bytesPerPixel})> planes,
    required int sensorOrientation,
  }) {
    final yp = planes[0];
    if (planes.length >= 3) {
      return CameraBuffer(
        width: width,
        height: height,
        y: yp.bytes,
        yStride: yp.bytesPerRow,
        u: planes[1].bytes,
        v: planes[2].bytes,
        uStride: planes[1].bytesPerRow,
        vStride: planes[2].bytesPerRow,
        uPixelStride: planes[1].bytesPerPixel ?? 1,
        vPixelStride: planes[2].bytesPerPixel ?? 1,
        sensorOrientation: sensorOrientation,
      );
    }
    if (planes.length == 2) {
      final uv = planes[1];
      return CameraBuffer(
        width: width,
        height: height,
        y: yp.bytes,
        yStride: yp.bytesPerRow,
        u: uv.bytes,
        v: uv.bytes,
        uStride: uv.bytesPerRow,
        vStride: uv.bytesPerRow,
        uPixelStride: 2,
        vPixelStride: 2,
        vOffset: 1,
        sensorOrientation: sensorOrientation,
      );
    }
    return CameraBuffer(
      width: width,
      height: height,
      y: yp.bytes,
      yStride: yp.bytesPerRow,
      sensorOrientation: sensorOrientation,
    );
  }

  /// How far the buffer must turn to stand upright: 0 when it already does
  /// (taller than wide, as on iPhone), else the sensor orientation (Android).
  int get turn => height >= width ? 0 : (sensorOrientation == 270 ? 270 : 90);

  /// Upright (portrait) size of the full buffer.
  int get portraitWidth => turn == 0 ? width : height;
  int get portraitHeight => turn == 0 ? height : width;
}

/// Y plane -> upright greyscale, subsampled to ~640 px on the long edge, with
/// an optional skin mask (a finger holding the card) from the colour planes.
GrayFrame portraitGray(CameraBuffer b, {bool withSkin = false}) {
  final turn = b.turn;
  final step = (b.width > b.height ? b.width : b.height) ~/ 640 + 1;
  final ow = b.portraitWidth ~/ step, oh = b.portraitHeight ~/ step;
  final out = Uint8List(ow * oh);
  final colour = withSkin && b.u != null && b.v != null;
  final skin = colour ? Uint8List(ow * oh) : null;
  final ub = b.u, vb = b.v;
  var i = 0;
  for (var oy = 0; oy < oh; oy++) {
    for (var ox = 0; ox < ow; ox++) {
      final (sx, sy) = bufferPixel(ox * step, oy * step, turn: turn, width: b.width, height: b.height);
      final lum = b.y[sy * b.yStride + sx];
      out[i] = lum;
      if (skin != null && lum >= skinYMin && lum <= skinYMax) {
        final cb = ub![(sy >> 1) * b.uStride + (sx >> 1) * b.uPixelStride];
        final cr = vb![(sy >> 1) * b.vStride + (sx >> 1) * b.vPixelStride + b.vOffset];
        if (isSkinYCrCb(lum, cb, cr)) skin[i] = 255;
      }
      i++;
    }
  }
  return GrayFrame(out, ow, oh, skin: skin);
}

/// Copies the colour planes out of the camera buffer (which the plugin reuses
/// once the frame callback returns) for Sweep's colour crops.
YuvFrame copyYuv(CameraBuffer b) {
  final u = Uint8List.fromList(b.u!);
  // NV12: Cr is the odd bytes of the same plane; a view one byte in reads it with the same stride.
  final v = b.vOffset == 0 ? Uint8List.fromList(b.v!) : Uint8List.sublistView(u, b.vOffset);
  return YuvFrame(
    Uint8List.fromList(b.y),
    u,
    v,
    width: b.width,
    height: b.height,
    yRowStride: b.yStride,
    uvRowStride: b.uStride,
    uvPixelStride: b.uPixelStride,
    sensorOrientation: b.turn,
  );
}
