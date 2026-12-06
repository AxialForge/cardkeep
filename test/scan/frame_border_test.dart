import 'dart:typed_data';

import 'package:card_organizer/scan/card_detector.dart';
import 'package:card_organizer/scan/geometry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencv_dart/opencv_dart.dart' as cv;

void main() {
  test("the picture's own border is not a card", () {
    expect(
      isFrameBorder(Quad([const Pt(9, 40), const Pt(1475, 12), const Pt(1484, 1990), const Pt(6, 1987)]), 1500, 2000),
      isTrue,
      reason: 'the box the edge search closed round a photo of a card on fabric (iPhone test)',
    );
    expect(
      isFrameBorder(
        Quad([const Pt(73, 609), const Pt(1375, 578), const Pt(1427, 1344), const Pt(42, 1352)]),
        1500,
        2000,
      ),
      isFalse,
      reason: 'the card in that photo',
    );
  });

  test('live, a blank dark table: outlines along the preview edges are not a card', () {
    // What Apple Vision and the edge search sent for a 320 x 426 frame (iPhone, 2026-12-06).
    final vision = Quad([const Pt(4.4, 11.6), const Pt(317.8, 26.6), const Pt(317.8, 424.3), const Pt(2.2, 424.3)]);
    final edges = Quad([const Pt(130, 2), const Pt(317, 2), const Pt(317, 421), const Pt(122, 372)]);
    expect(isFrameBorder(vision, 320, 426), isTrue, reason: 'all four sides, a little skewed');
    expect(isFrameBorder(edges, 320, 426), isTrue, reason: 'top, right and bottom');
  });

  test('a real card cut off by the picture still counts (one or two sides)', () {
    final rightEdge = Quad([const Pt(120, 150), const Pt(319, 140), const Pt(319, 280), const Pt(118, 290)]);
    final corner = Quad([const Pt(160, 260), const Pt(319, 255), const Pt(319, 425), const Pt(150, 425)]);
    final wide = Quad([const Pt(0, 150), const Pt(319, 150), const Pt(319, 330), const Pt(0, 330)]);
    expect(isFrameBorder(rightEdge, 320, 426), isFalse);
    expect(isFrameBorder(corner, 320, 426), isFalse);
    expect(isFrameBorder(wide, 320, 426), isFalse, reason: 'wider than the view: left and right only');
  });

  test('a card on a surface that fills the photo is found, not the photo border', () {
    // Noisy dark "fabric" up to the picture's edge with a light frame line
    // round it (what made the edge search close a box), and a card in the middle.
    const w = 750, h = 1000;
    final m = cv.Mat.zeros(h, w, cv.MatType.CV_8UC3);
    final noise = cv.Mat.zeros(h, w, cv.MatType.CV_8UC3);
    cv.randu(noise, cv.Scalar.all(30), cv.Scalar.all(90));
    noise.copyTo(m);
    cv.rectangle(m, cv.Rect(2, 2, w - 5, h - 5), cv.Scalar.all(150), thickness: 3);
    cv.rectangle(m, cv.Rect(40, 300, 660, 380), cv.Scalar(225, 240, 245), thickness: -1);
    final (_, jpg) = cv.imencode('.jpg', m);
    final r = processStill(Uint8List.fromList(jpg));
    final q = r.cards.first.quad;
    expect(r.cards.first.manualCrop, isFalse);
    // The card spans 660 of the photo's 750 px width (photo kept at 750 x 1000).
    expect(q.longSide, closeTo(660 * r.width / w, 40));
    expect(isFrameBorder(q, r.width, r.height), isFalse);
  });

  test('an outline from Vision (normalised) is used as the card', () {
    const w = 750, h = 1000;
    final m = cv.Mat.zeros(h, w, cv.MatType.CV_8UC3)..setTo(cv.Scalar.all(60));
    cv.rectangle(m, cv.Rect(75, 300, 600, 343), cv.Scalar.all(235), thickness: -1);
    final (_, jpg) = cv.imencode('.jpg', m);
    final outline = Quad([const Pt(0.1, 0.3), const Pt(0.9, 0.3), const Pt(0.9, 0.643), const Pt(0.1, 0.643)]);
    final r = processStill(Uint8List.fromList(jpg), outline: outline);
    final q = r.cards.first.quad;
    expect(r.cards.first.manualCrop, isFalse);
    expect(q.corners.first.x, closeTo(0.1 * (r.width - 1), 1));
    expect(q.corners.first.y, closeTo(0.3 * (r.height - 1), 1));
  });
}
