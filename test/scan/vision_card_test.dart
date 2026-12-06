import 'dart:typed_data';

import 'package:card_organizer/scan/card_detector.dart';
import 'package:card_organizer/scan/geometry.dart';
import 'package:card_organizer/scan/quality.dart';
import 'package:card_organizer/scan/vision_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencv_dart/opencv_dart.dart' as cv;

/// Corners as Vision sends them: x, y pairs, top left first.
List<double> box(double x0, double y0, double x1, double y1) => [x0, y0, x1, y0, x1, y1, x0, y1];

/// A 360 x 640 portrait frame with a business card (white, rows of dark
/// "text") at 40..320 x 220..380, optionally out of focus.
GrayFrame cardFrame({bool blurred = false}) {
  const w = 360, h = 640;
  final m = cv.Mat.zeros(h, w, cv.MatType.CV_8UC1)..setTo(cv.Scalar.all(70));
  cv.rectangle(m, cv.Rect(40, 220, 280, 160), cv.Scalar.all(235), thickness: -1);
  for (var row = 0; row < 6; row++) {
    for (var word = 0; word < 5; word++) {
      final x = 60 + word * 48, y = 240 + row * 22;
      for (var letter = 0; letter < 5; letter++) {
        cv.rectangle(m, cv.Rect(x + letter * 8, y, 4, 9), cv.Scalar.all(30), thickness: -1);
      }
    }
  }
  final out = blurred ? cv.gaussianBlur(m, (21, 21), 6) : m;
  final bytes = Uint8List.fromList(out.data);
  if (blurred) out.dispose();
  m.dispose();
  return GrayFrame(bytes, w, h);
}

void main() {
  group('pickVisionCard', () {
    test("takes Vision's document outline when it is shaped like a card", () {
      final q = pickVisionCard(
        [(corners: box(40, 220, 320, 380), source: 'document'), (corners: box(60, 240, 300, 360), source: 'rectangle')],
        width: 360,
        height: 640,
      );
      expect(q, isNotNull);
      expect(q!.corners.first.x, 40);
      expect(q.corners.first.y, 220);
    });

    test('falls back to a card-shaped rectangle when the document is not a card (a square note)', () {
      final q = pickVisionCard(
        [(corners: box(10, 150, 350, 490), source: 'document'), (corners: box(40, 220, 320, 380), source: 'rectangle')],
        width: 360,
        height: 640,
      );
      expect(q, isNotNull);
      expect(q!.longSide, closeTo(280, 1));
    });

    test('nothing card-shaped: null, so the edge search runs', () {
      expect(pickVisionCard([(corners: box(100, 100, 200, 200), source: 'document')], width: 360, height: 640), isNull);
      expect(pickVisionCard(const [], width: 360, height: 640), isNull);
    });
  });

  group('live focus (iPhone)', () {
    final card = Quad([const Pt(40, 220), const Pt(320, 220), const Pt(320, 380), const Pt(40, 380)]);

    test('a sharp card passes the focus gate, an out-of-focus one does not', () {
      final sharp = measureCard(cardFrame(), card, focus: true);
      final soft = measureCard(cardFrame(blurred: true), card, focus: true);
      expect(sharp.metrics.liveSharpness, greaterThan(Gates.minLiveSharpness));
      expect(soft.metrics.liveSharpness, lessThan(Gates.minLiveSharpness));
      expect(sharp.issues, isNot(contains(QualityIssue.blurry)));
      expect(soft.issues, contains(QualityIssue.blurry));
    });

    test('measuring the outline Vision found gives the same gates as finding it', () {
      final found = detect(cardFrame(), focus: true);
      final measured = measureCard(cardFrame(), card, focus: true);
      expect(found.card, isNotNull);
      expect(measured.card, card);
      expect(measured.metrics.sizeRatio, closeTo(found.metrics.sizeRatio, 0.05));
      expect(measured.metrics.cardCutOff, isFalse);
    });

    test('without focus (Android) nothing is measured and blur never holds the shot', () {
      final d = measureCard(cardFrame(blurred: true), card);
      expect(d.metrics.liveSharpness, isNull);
      expect(d.issues, isNot(contains(QualityIssue.blurry)));
    });
  });
}
