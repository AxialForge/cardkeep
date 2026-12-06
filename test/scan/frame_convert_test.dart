import 'dart:typed_data';

import 'package:card_organizer/scan/card_detector.dart';
import 'package:card_organizer/scan/finger_quad.dart';
import 'package:card_organizer/scan/frame_convert.dart';
import 'package:card_organizer/scan/geometry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// A Y plane of [w] x [h] (row stride [stride]) with a bright box at x0..x1, y0..y1.
Uint8List lumaWithBox(int w, int h, int stride, int x0, int y0, int x1, int y1) {
  final y = Uint8List(stride * h)..fillRange(0, stride * h, 40);
  for (var r = y0; r < y1; r++) {
    for (var c = x0; c < x1; c++) {
      y[r * stride + c] = 230;
    }
  }
  return y;
}

/// Where the bright pixels of a grey frame are: (minX, minY, maxX, maxY).
(int, int, int, int) brightBox(GrayFrame g) {
  var x0 = g.width, y0 = g.height, x1 = -1, y1 = -1;
  for (var y = 0; y < g.height; y++) {
    for (var x = 0; x < g.width; x++) {
      if (g.bytes[y * g.width + x] > 200) {
        if (x < x0) x0 = x;
        if (y < y0) y0 = y;
        if (x > x1) x1 = x;
        if (y > y1) y1 = y;
      }
    }
  }
  return (x0, y0, x1, y1);
}

/// The landscape -> portrait turn the scanner used before iPhone support (Android).
GrayFrame oldPortraitGray(Uint8List src, int w, int h, int stride, int sensorOrientation) {
  final step = (w > h ? w : h) ~/ 640 + 1;
  final ow = h ~/ step, oh = w ~/ step;
  final out = Uint8List(ow * oh);
  final cw = sensorOrientation == 270;
  var i = 0;
  for (var v = 0; v < oh; v++) {
    for (var u = 0; u < ow; u++) {
      final sx = cw ? (w - 1 - v * step) : v * step;
      final sy = cw ? u * step : (h - 1 - u * step);
      out[i++] = src[sy * stride + sx];
    }
  }
  return GrayFrame(out, ow, oh);
}

void main() {
  group('iPhone: the frame already stands upright (NV12, two planes)', () {
    // The iOS camera plugin turns its video output to the phone's orientation:
    // a 720 x 1280 buffer for a portrait phone, though it reports sensor 90.
    const w = 720, h = 1280, stride = 768; // rows padded, as CoreVideo does
    final y = lumaWithBox(w, h, stride, 100, 300, 620, 600);
    final uv = Uint8List(stride * h ~/ 2)..fillRange(0, stride * h ~/ 2, 128);
    CameraBuffer buffer() => CameraBuffer.fromPlanes(
      width: w,
      height: h,
      planes: [
        (bytes: y, bytesPerRow: stride, bytesPerPixel: 1),
        (bytes: uv, bytesPerRow: stride, bytesPerPixel: 2),
      ],
      sensorOrientation: 90,
    );

    test('is not turned again: the card stays where it is on screen', () {
      final b = buffer();
      expect(b.turn, 0);
      final g = portraitGray(b);
      const step = 3; // ~640 px on the long edge
      expect((g.width, g.height), (w ~/ step, h ~/ step)); // portrait, not turned
      final (x0, y0, x1, y1) = brightBox(g);
      // The box at 100..620 x 300..600; the old code turned it on its side.
      expect(x0, closeTo(100 / step, 1));
      expect(y0, closeTo(300 / step, 1));
      expect(x1, closeTo(619 / step, 1));
      expect(y1, closeTo(599 / step, 1));
    });

    test('reads skin from the interleaved CbCr plane', () {
      // A finger: Cb 100, Cr 155 over the left of the bright box.
      final skinUv = Uint8List.fromList(uv);
      for (var r = 300 ~/ 2; r < 600 ~/ 2; r++) {
        for (var c = 100 ~/ 2; c < 200 ~/ 2; c++) {
          skinUv[r * stride + c * 2] = 100; // Cb
          skinUv[r * stride + c * 2 + 1] = 155; // Cr
        }
      }
      // Dim the box to skin brightness.
      final skinY = Uint8List.fromList(y);
      for (var i = 0; i < skinY.length; i++) {
        if (skinY[i] == 230) skinY[i] = 170;
      }
      final b = CameraBuffer.fromPlanes(
        width: w,
        height: h,
        planes: [
          (bytes: skinY, bytesPerRow: stride, bytesPerPixel: 1),
          (bytes: skinUv, bytesPerRow: stride, bytesPerPixel: null), // iOS often leaves it null
        ],
        sensorOrientation: 90,
      );
      expect(isSkinYCrCb(170, 100, 155), isTrue);
      final g = portraitGray(b, withSkin: true);
      final skin = g.skin!;
      int at(int x, int y) => skin[(y ~/ 3) * g.width + x ~/ 3]; // full-size position
      expect(at(150, 450), 255, reason: 'the finger');
      expect(at(450, 450), 0, reason: 'the card, neutral colour');
      expect(at(20, 20), 0, reason: 'the background');
    });

    test('a colour copy for Sweep reads Cr from the odd bytes', () {
      // Red over the bright box: Cb low, Cr high.
      final redUv = Uint8List.fromList(uv);
      for (var r = 300 ~/ 2; r < 600 ~/ 2; r++) {
        for (var c = 100 ~/ 2; c < 620 ~/ 2; c++) {
          redUv[r * stride + c * 2] = 90;
          redUv[r * stride + c * 2 + 1] = 200;
        }
      }
      final b = CameraBuffer.fromPlanes(
        width: w,
        height: h,
        planes: [
          (bytes: y, bytesPerRow: stride, bytesPerPixel: 1),
          (bytes: redUv, bytesPerRow: stride, bytesPerPixel: 2),
        ],
        sensorOrientation: 90,
      );
      final f = copyYuv(b);
      expect(f.sensorOrientation, 0);
      // The card in the 240 x 426 detection frame.
      final quad = Quad([const Pt(34, 100), const Pt(206, 100), const Pt(206, 199), const Pt(34, 199)]);
      final crop = img.decodeJpg(cropYuvForSweep((f, quad, 240, 426)))!;
      expect(crop.width, greaterThan(crop.height), reason: 'upright, not turned on its side');
      final mid = crop.getPixel(crop.width ~/ 2, crop.height ~/ 2);
      expect(mid.r, greaterThan(200));
      expect(mid.r, greaterThan(mid.b + 60), reason: 'red, so Cr and Cb were not swapped');
    });
  });

  group('Android: the sensor\'s landscape frame is turned upright as before', () {
    const w = 1280, h = 720, stride = 1280;
    final y = lumaWithBox(w, h, stride, 200, 100, 700, 400);
    final u = Uint8List(stride * h ~/ 4)..fillRange(0, stride * h ~/ 4, 128);
    for (final orientation in [90, 270]) {
      test('sensor $orientation: same pixels as the old conversion', () {
        final b = CameraBuffer.fromPlanes(
          width: w,
          height: h,
          planes: [
            (bytes: y, bytesPerRow: stride, bytesPerPixel: 1),
            (bytes: u, bytesPerRow: stride ~/ 2, bytesPerPixel: 1),
            (bytes: u, bytesPerRow: stride ~/ 2, bytesPerPixel: 1),
          ],
          sensorOrientation: orientation,
        );
        expect(b.turn, orientation);
        final g = portraitGray(b);
        final old = oldPortraitGray(y, w, h, stride, orientation);
        expect((g.width, g.height), (old.width, old.height));
        expect(g.bytes, old.bytes);
      });
    }

    test('bufferPixel matches the old sweep crop turn', () {
      for (final (px, py) in [(0, 0), (10, 500), (719, 1279), (300, 20)]) {
        expect(bufferPixel(px, py, turn: 90, width: w, height: h), (py, h - 1 - px));
        expect(bufferPixel(px, py, turn: 270, width: w, height: h), (w - 1 - py, px));
      }
    });
  });
}
