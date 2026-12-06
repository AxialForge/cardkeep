import 'dart:math' as math;

import 'geometry.dart';

/// One outline Apple Vision proposed for a live frame (corners in frame pixels).
typedef VisionCandidate = ({List<double> corners, String source});

/// Picks the card among Apple Vision's outlines for one live frame, or null.
///
/// Document segmentation comes first: it is a learned model and on the
/// iPhone test shots it found the whole card where the edge search found
/// only part (or nothing) of a blurry one. Its outline is trusted a little
/// further from a card's exact shape, as the finger-completed outline is. The
/// rectangle detector is a fallback held to the normal card shape: it can lock
/// onto a white panel inside the card.
///
/// Only a whole card counts, clear of the frame's edges: on the phone, over
/// fabric or a dark table, Vision outlined patches of texture running off the
/// picture (and the whole picture itself), shown as "Card cut off".
Quad? pickVisionCard(List<VisionCandidate> candidates, {required int width, required int height}) {
  final area = (width * height).toDouble();
  List<Quad> quads(String source) => [
    for (final c in candidates)
      if (c.source == source && c.corners.length == 8)
        if (Quad([for (var i = 0; i < 8; i += 2) Pt(c.corners[i], c.corners[i + 1])]) case final q
            when !touchesFrame(q, width, height))
          q,
  ];
  return pickCardQuad(quads('document'), frameArea: area, minAreaRatio: 0.02, maxAspectError: 0.22) ??
      pickCardQuad(quads('rectangle'), frameArea: area, minAreaRatio: 0.02);
}

/// True when a corner of [q] lies on the frame's edge (within 1.5%): the outline
/// runs off the picture, so it is not a whole card in view.
bool touchesFrame(Quad q, int width, int height) {
  final tol = math.max(width, height) * 0.015;
  return q.corners.any((c) => c.x <= tol || c.y <= tol || c.x >= width - 1 - tol || c.y >= height - 1 - tol);
}
