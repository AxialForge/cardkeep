import 'dart:math' as math;

/// The zoom that lets a camera which cannot focus close still fill the frame
/// with a card (Apple's approach for close-up scanning, WWDC21 AVCamBarcode).
///
/// Pro iPhones' main lens focuses no closer than about 20 cm. Without zoom a
/// card fills half the frame only at 11 to 17 cm: too close, so the photo is
/// soft. With the zoom from here the card fills [fill] of the frame's short side
/// (the scanner's `sizeRatio`) at [margin] times the closest focus distance.
///
/// [fieldOfViewDeg] is the active format's horizontal (long-side) field of
/// view; the portrait frame's width is the sensor's short side. Returns 1 when
/// no zoom is needed or the lens is unknown. When a full-detail sensor crop
/// ([nativeZoomFactors], e.g. 2.0 on 48 MP sensors) is within 15 % of the
/// computed zoom, that factor is used instead: same framing, sharper picture.
double cardZoomFor({
  required int? minFocusMm,
  required double fieldOfViewDeg,
  required int formatWidth,
  required int formatHeight,
  required double maxZoom,
  List<double> nativeZoomFactors = const [],
  double cardMm = 85, // the narrower common size (ISO ID-1 85.6 mm; US cards are 88.9 mm)
  double fill = 0.7,
  double margin = 1.25,
  double cap = 3,
}) {
  if (minFocusMm == null || minFocusMm <= 0 || fieldOfViewDeg <= 0 || formatWidth <= 0 || formatHeight <= 0) {
    return 1;
  }
  final long = math.max(formatWidth, formatHeight), short = math.min(formatWidth, formatHeight);
  final tanShort = math.tan(fieldOfViewDeg * math.pi / 360) * short / long;
  final distance = margin * minFocusMm;
  var zoom = fill * 2 * distance * tanShort / cardMm;
  if (zoom < 1.05) return 1;
  for (final f in [...nativeZoomFactors]..sort()) {
    if (f >= zoom * 0.85 && f <= zoom * 1.15) {
      zoom = f;
      break;
    }
  }
  return zoom.clamp(1.0, math.min(cap, maxZoom)).toDouble();
}

/// How much of the frame's short side a card of [cardMm] covers at [distanceMm] with [zoom]:
/// the scanner's `sizeRatio` (see `Gates.minSizeRatio`).
double cardFillAt({
  required double distanceMm,
  required double zoom,
  required double fieldOfViewDeg,
  required int formatWidth,
  required int formatHeight,
  double cardMm = 85,
}) {
  final long = math.max(formatWidth, formatHeight), short = math.min(formatWidth, formatHeight);
  final tanShort = math.tan(fieldOfViewDeg * math.pi / 360) * short / long;
  return cardMm * zoom / (2 * distanceMm * tanShort);
}
