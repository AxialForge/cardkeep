import 'package:card_organizer/scan/close_focus.dart';
import 'package:card_organizer/scan/quality.dart';
import 'package:flutter_test/flutter_test.dart';

// A Pro iPhone main camera: closest focus 200 mm, 4:3 format, 73.7° wide (24 mm equivalent).
const fov = 73.7;
const w = 4032, h = 3024;

void main() {
  group('cardZoomFor', () {
    test('a lens that focuses at 20 cm gets about 2.3x, snapped to the full-detail 2x crop', () {
      final raw = cardZoomFor(minFocusMm: 200, fieldOfViewDeg: fov, formatWidth: w, formatHeight: h, maxZoom: 10);
      expect(raw, closeTo(2.31, 0.05));
      final snapped = cardZoomFor(
        minFocusMm: 200,
        fieldOfViewDeg: fov,
        formatWidth: w,
        formatHeight: h,
        maxZoom: 10,
        nativeZoomFactors: const [2.0],
      );
      expect(snapped, 2.0);
    });

    test('the card fills enough of the frame where the lens can focus', () {
      final z = cardZoomFor(minFocusMm: 200, fieldOfViewDeg: fov, formatWidth: w, formatHeight: h, maxZoom: 10);
      // Held at 1.25x the closest focus distance it fills 70 % of the frame's short side...
      expect(
        cardFillAt(distanceMm: 250, zoom: z, fieldOfViewDeg: fov, formatWidth: w, formatHeight: h),
        closeTo(0.7, 0.01),
      );
      // ...and it is big enough for the size gate a good way further back.
      expect(
        cardFillAt(distanceMm: 320, zoom: z, fieldOfViewDeg: fov, formatWidth: w, formatHeight: h),
        greaterThanOrEqualTo(Gates.minSizeRatio),
      );
      // Without zoom the size gate is only met closer than the lens can focus (the blurry iPhone shots).
      const unzoomedGateDistance = 85 / (Gates.minSizeRatio * 2 * 0.5625); // mm, tan(fov/2) * 3/4
      expect(unzoomedGateDistance, lessThan(200));
    });

    test('no zoom for a lens that focuses close, an unknown lens, or a bad reading', () {
      expect(cardZoomFor(minFocusMm: 80, fieldOfViewDeg: fov, formatWidth: w, formatHeight: h, maxZoom: 10), 1);
      expect(cardZoomFor(minFocusMm: null, fieldOfViewDeg: fov, formatWidth: w, formatHeight: h, maxZoom: 10), 1);
      expect(cardZoomFor(minFocusMm: -1, fieldOfViewDeg: fov, formatWidth: w, formatHeight: h, maxZoom: 10), 1);
      expect(cardZoomFor(minFocusMm: 200, fieldOfViewDeg: 0, formatWidth: w, formatHeight: h, maxZoom: 10), 1);
    });

    test('never past the cap or what the format allows', () {
      expect(cardZoomFor(minFocusMm: 600, fieldOfViewDeg: fov, formatWidth: w, formatHeight: h, maxZoom: 10), 3);
      expect(cardZoomFor(minFocusMm: 200, fieldOfViewDeg: fov, formatWidth: w, formatHeight: h, maxZoom: 1.5), 1.5);
    });

    test('a native factor far from the needed zoom is not used', () {
      final z = cardZoomFor(
        minFocusMm: 200,
        fieldOfViewDeg: fov,
        formatWidth: w,
        formatHeight: h,
        maxZoom: 10,
        nativeZoomFactors: const [4.0],
      );
      expect(z, closeTo(2.31, 0.05));
    });
  });

  group('AutoCapture holdForBlur', () {
    final t0 = DateTime(2026);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
    const blurry = [QualityIssue.blurry];

    test('off (Android): a blurry card is taken after the soft delay, as before', () {
      final a = AutoCapture();
      expect(a.update(issues: blurry, steady: true, now: at(0)), isFalse);
      expect(a.update(issues: blurry, steady: true, now: at(950)), isTrue);
    });

    test('on (iPhone): a blurry card waits for focus, then is taken anyway', () {
      final a = AutoCapture(holdForBlur: true);
      for (var ms = 0; ms < Gates.blurCaptureMs; ms += 100) {
        expect(a.update(issues: blurry, steady: true, now: at(ms)), isFalse, reason: 'at $ms ms');
      }
      expect(a.update(issues: blurry, steady: true, now: at(Gates.blurCaptureMs)), isTrue);
    });

    test('on (iPhone): once the card is sharp the normal delay applies', () {
      final a = AutoCapture(holdForBlur: true);
      expect(a.update(issues: blurry, steady: true, now: at(0)), isFalse);
      expect(a.update(issues: const [], steady: true, now: at(450)), isTrue);
    });

    test('on (iPhone): glare alone keeps the soft delay', () {
      final a = AutoCapture(holdForBlur: true);
      expect(a.update(issues: const [QualityIssue.glare], steady: true, now: at(0)), isFalse);
      expect(a.update(issues: const [QualityIssue.glare], steady: true, now: at(950)), isTrue);
    });
  });
}
