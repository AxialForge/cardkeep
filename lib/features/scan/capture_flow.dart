import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../scan/geometry.dart';
import '../../scan/scan_pipeline.dart';
import 'reading_reveal.dart';
import 'scan_review.dart';

/// The perspective warp that takes the four points [from] onto [to], as a
/// matrix for [Canvas.transform]: a card outline in a photo onto a flat
/// rectangle is exactly how the card is cut out, so the animation shows it.
Matrix4 homography(List<Offset> from, List<Offset> to) {
  // x' = (h0 x + h1 y + h2) / (h6 x + h7 y + 1), y' = (h3 x + h4 y + h5) / (...)
  final a = List.generate(8, (_) => List<double>.filled(9, 0));
  for (var i = 0; i < 4; i++) {
    final (x, y) = (from[i].dx, from[i].dy);
    final (u, v) = (to[i].dx, to[i].dy);
    a[2 * i]
      ..setAll(0, [x, y, 1, 0, 0, 0, -x * u, -y * u])
      ..[8] = u;
    a[2 * i + 1]
      ..setAll(0, [0, 0, 0, x, y, 1, -x * v, -y * v])
      ..[8] = v;
  }
  // Gaussian elimination with partial pivoting.
  for (var c = 0; c < 8; c++) {
    var p = c;
    for (var r = c + 1; r < 8; r++) {
      if (a[r][c].abs() > a[p][c].abs()) p = r;
    }
    if (a[p][c].abs() < 1e-12) return Matrix4.identity(); // degenerate: three corners in a line
    final t = a[c];
    a[c] = a[p];
    a[p] = t;
    for (var r = 0; r < 8; r++) {
      if (r == c) continue;
      final f = a[r][c] / a[c][c];
      if (f == 0) continue;
      for (var k = c; k < 9; k++) {
        a[r][k] -= f * a[c][k];
      }
    }
  }
  final h = [for (var i = 0; i < 8; i++) a[i][8] / a[i][i]];
  // Column-major; z passes through.
  return Matrix4(h[0], h[3], 0, h[6], h[1], h[4], 0, h[7], 0, 0, 1, 0, h[2], h[5], 0, 1);
}

/// Decodes a photo for the capture animation (EXIF turn applied), at most
/// about [maxWidth] px wide: enough for the screen, quick to decode.
Future<ui.Image> decodePhoto(Uint8List bytes, {int maxWidth = 1600}) async {
  final codec = await ui.instantiateImageCodec(bytes, targetWidth: maxWidth, allowUpscaling: false);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// Long side of the card on the review screen: the same for every card on a
/// given phone, whatever the photo looked like.
double reviewCardLong(Size screen, EdgeInsets padding) =>
    math.min(math.min(screen.width - 48, 420), (screen.height - padding.vertical) * 0.36);

/// One single-card capture on its way to review: the photo, the card's
/// outline in it, and (once read) the card. Owned by the scan screen.
class CaptureFlow {
  final ui.Image photo;

  /// Live outline when the shutter fired, normalised (0..1 of the photo), so
  /// the outline glides from where it was onto the card in the photo.
  final List<Offset>? start;

  /// The card in the photo, normalised; null when none was found.
  List<Offset>? outline;
  bool outlineReady = false;

  /// The card once read: front, and back when there is one.
  ScanHandoff? card;
  Size? frontSize, backSize; // rectified image sizes, so the card box never jumps

  /// This capture is the back of [card]'s front.
  final bool back;

  CaptureFlow(this.photo, {this.start, this.back = false});
}

/// The capture, from the shutter to the review: the photo stays where the
/// preview was, the card's outline snaps onto it, the card lifts out of the
/// photo and lands flat in a card-sized slot (the same size for every card),
/// is read, and the review (front and back, what to do next) appears.
class CaptureFlowView extends StatefulWidget {
  final CaptureFlow flow;

  /// Width / height of the camera preview box, which the photo fills.
  final double previewAspect;

  /// "Done" (back to the screen that asked for the back) instead of "Use this card".
  final bool returnsBack;

  final VoidCallback onUse, onAddBack, onRetake, onClose;

  /// Adjust the corners of the side shown (true: the back).
  final void Function(bool back) onAdjust;

  const CaptureFlowView({
    super.key,
    required this.flow,
    required this.previewAspect,
    this.returnsBack = false,
    required this.onUse,
    required this.onAddBack,
    required this.onRetake,
    required this.onClose,
    required this.onAdjust,
  });

  @override
  State<CaptureFlowView> createState() => _CaptureFlowViewState();
}

class _CaptureFlowViewState extends State<CaptureFlowView> with TickerProviderStateMixin {
  late final _outline = AnimationController(vsync: this, duration: const Duration(milliseconds: 260));
  late final _lift = AnimationController(vsync: this, duration: const Duration(milliseconds: 460));
  late final _reading = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  late final _reveal = AnimationController(vsync: this, duration: const Duration(milliseconds: 320));
  late final _flip = AnimationController(vsync: this, duration: const Duration(milliseconds: 480));
  bool _started = false;

  CaptureFlow get f => widget.flow;
  bool get _still => MediaQuery.of(context).disableAnimations;

  @override
  void initState() {
    super.initState();
    _flip.value = f.back ? 1 : 0;
    _lift.addStatusListener((s) {
      if (s == AnimationStatus.completed) _maybeReveal();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _advance());
  }

  @override
  void didUpdateWidget(CaptureFlowView old) {
    super.didUpdateWidget(old);
    _advance();
  }

  void _advance() {
    if (!mounted) return;
    if (f.outlineReady && !_started) {
      _started = true;
      if (_still) {
        _outline.value = 1;
        _lift.value = 1;
      } else if (f.outline != null) {
        HapticFeedback.lightImpact();
        _outline.forward().then((_) => Future.delayed(const Duration(milliseconds: 90))).then((_) {
          if (mounted) _lift.forward();
        });
      } else {
        _lift.forward();
      }
    }
    _maybeReveal();
  }

  void _maybeReveal() {
    if (!mounted) return;
    if (f.card == null) {
      if (_lift.isCompleted && !_reading.isAnimating && !_still) _reading.repeat();
      return;
    }
    if (_lift.isCompleted && _reveal.status == AnimationStatus.dismissed) {
      _reading.stop();
      _still ? _reveal.value = 1 : _reveal.forward();
      setState(() {});
    }
  }

  @override
  void dispose() {
    _outline.dispose();
    _lift.dispose();
    _reading.dispose();
    _reveal.dispose();
    _flip.dispose();
    super.dispose();
  }

  void _showSide(bool back) {
    if (back == (_flip.value > 0.5) || f.card?.back == null) return;
    HapticFeedback.selectionClick();
    if (_still) {
      setState(() => _flip.value = back ? 1 : 0);
    } else {
      back ? _flip.forward() : _flip.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final screen = box.biggest;
        // Where the camera preview was: the photo goes exactly there.
        final previewSize = screen.width / screen.height < widget.previewAspect
            ? Size(screen.width, screen.width / widget.previewAspect)
            : Size(screen.height * widget.previewAspect, screen.height);
        final dst = Alignment.center.inscribe(previewSize, Offset.zero & screen);
        final photoSize = Size(f.photo.width.toDouble(), f.photo.height.toDouble());
        final fit = applyBoxFit(BoxFit.cover, photoSize, dst.size);
        final src = Alignment.center.inscribe(fit.source, Offset.zero & photoSize);
        final scale = dst.width / src.width;
        Offset toScreen(Offset n) =>
            dst.topLeft +
            Offset((n.dx * photoSize.width - src.left) * scale, (n.dy * photoSize.height - src.top) * scale);

        final card = f.outline == null ? null : [for (final p in f.outline!) toScreen(p)];
        final start = f.start == null ? null : [for (final p in f.start!) toScreen(p)];
        final long = reviewCardLong(screen, mq.padding);
        final slot = _slotRect(screen, mq.padding, long, card, dst);
        final from = card ?? [dst.topLeft, dst.topRight, dst.bottomRight, dst.bottomLeft];

        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && f.card != null) widget.onClose();
          },
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // The photo, the outline snapping onto the card, the card lifting out.
                AnimatedBuilder(
                  animation: Listenable.merge([_outline, _lift, _reveal]),
                  builder: (_, _) => Opacity(
                    opacity: 1 - _reveal.value,
                    child: CustomPaint(
                      size: screen,
                      painter: _LiftPainter(
                        photo: f.photo,
                        src: src,
                        dst: dst,
                        start: start,
                        card: from,
                        outlined: card != null,
                        slot: _corners(slot),
                        outline: _outline.value,
                        lift: _lift.value,
                      ),
                    ),
                  ),
                ),
                // Reading: a light sweeps the card until the text is in.
                AnimatedBuilder(
                  animation: Listenable.merge([_reading, _lift, _reveal]),
                  builder: (_, _) => _lift.isCompleted && _reveal.value < 1
                      ? Positioned.fromRect(
                          rect: slot,
                          child: IgnorePointer(
                            child: _ReadingSweep(t: _reading.value, fade: 1 - _reveal.value),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                if (f.card != null) _review(context, screen, mq, slot, long),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The card's place on the review screen, centred under the top bar. Its
  /// long side is the same for every card; the shape is the card's own (from
  /// the read image, else from the outline in the photo).
  Rect _slotRect(Size screen, EdgeInsets padding, double long, List<Offset>? card, Rect photo) {
    final c = f.card;
    final showBack = c != null && (f.back || (c.back != null && _flip.value > 0.5));
    final size = c == null ? null : (showBack ? (f.backSize ?? f.frontSize) : f.frontSize);
    double aspect;
    if (size != null) {
      aspect = size.width / size.height;
    } else if (card != null) {
      final q = Quad([for (final p in card) Pt(p.dx, p.dy)]);
      final a = bestAspect(q.aspect).format.aspect;
      aspect = q.isPortrait ? 1 / a : a;
    } else {
      aspect = photo.width / photo.height;
    }
    final s = cardBox(long, aspect);
    // Centred in a long x long area under the top bar, as the review shows it.
    return Rect.fromLTWH((screen.width - s.width) / 2, padding.top + 72 + (long - s.height) / 2, s.width, s.height);
  }

  static List<Offset> _corners(Rect r) => [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];

  Widget _review(BuildContext context, Size screen, MediaQueryData mq, Rect slot, double long) {
    final card = f.card!;
    final hasBack = card.back != null;
    return FadeTransition(
      opacity: _reveal,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Top bar.
          Positioned(
            top: mq.padding.top + 8,
            left: 8,
            right: 8,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Close: keep in the review queue',
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close, color: Colors.white),
                ),
                Expanded(
                  child: AnimatedBuilder(
                    animation: _flip,
                    builder: (_, _) => Text(
                      hasBack ? (_flip.value > 0.5 ? 'Back of the card' : 'Front of the card') : 'Your card',
                      textAlign: TextAlign.center,
                      style: AppText.bodyStrong.copyWith(color: Colors.white),
                    ),
                  ),
                ),
                const SizedBox(width: 48),
              ],
            ),
          ),
          // The card, same size every time; tap or swipe to turn it over.
          Positioned(
            top: mq.padding.top + 72,
            left: 0,
            right: 0,
            height: long,
            child: Center(
              child: GestureDetector(
                onTap: hasBack ? () => _showSide(_flip.value < 0.5) : null,
                onHorizontalDragEnd: hasBack
                    ? (d) {
                        if ((d.primaryVelocity ?? 0).abs() > 150) _showSide(_flip.value < 0.5);
                      }
                    : null,
                child: _FlipCard(
                  flip: _flip,
                  front: _side(card.front, f.frontSize, long),
                  back: hasBack ? _side(card.back!, f.backSize, long) : null,
                ),
              ),
            ),
          ),
          // Front / back.
          Positioned(
            top: mq.padding.top + 72 + long + 14,
            left: 0,
            right: 0,
            child: Center(
              child: AnimatedBuilder(
                animation: _flip,
                builder: (_, _) => _SideTabs(
                  back: _flip.value > 0.5,
                  hasBack: hasBack,
                  onFront: () => _showSide(false),
                  onBack: hasBack ? () => _showSide(true) : widget.onAddBack,
                ),
              ),
            ),
          ),
          // What was read, and what to do next.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: AnimatedBuilder(
              animation: _flip,
              builder: (_, _) {
                final back = hasBack && _flip.value > 0.5;
                return _Sheet(
                  side: back ? card.back! : card.front,
                  back: back,
                  hasBack: hasBack,
                  returnsBack: widget.returnsBack,
                  onUse: widget.onUse,
                  onAddBack: widget.onAddBack,
                  onRetake: widget.onRetake,
                  onAdjust: () => widget.onAdjust(back),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _side(ScannedSide side, Size? size, double long) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: cardRadius(long),
      boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 24, offset: Offset(0, 10))],
    ),
    child: CardReadingReveal(key: ValueKey(side.hash), side: side, long: long, imageSize: size),
  );
}

/// Draws the photo, the outline gliding onto the card, and the card lifting
/// out of the photo into [slot] (a perspective warp: the same cut as the
/// scanner's). The rest of the photo dims away behind it.
class _LiftPainter extends CustomPainter {
  final ui.Image photo;
  final Rect src, dst;
  final List<Offset>? start;
  final List<Offset> card, slot;
  final bool outlined;
  final double outline, lift;

  _LiftPainter({
    required this.photo,
    required this.src,
    required this.dst,
    required this.start,
    required this.card,
    required this.outlined,
    required this.slot,
    required this.outline,
    required this.lift,
  });

  static Path _poly(List<Offset> p) => Path()..addPolygon(p, true);

  @override
  void paint(Canvas canvas, Size size) {
    final image = Paint()..filterQuality = FilterQuality.medium;
    canvas.drawImageRect(photo, src, dst, image);
    final l = Curves.easeInOutCubic.transform(lift);
    if (lift > 0) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = Colors.black.withValues(alpha: 0.92 * Curves.easeOut.transform(lift)),
      );
    }
    if (outlined && lift < 1) {
      final o = Curves.easeOutCubic.transform(outline);
      // From the live outline, or from a little larger (a focusing bracket closing in).
      final c = card.fold(Offset.zero, (a, p) => a + p) / 4;
      final from = start ?? [for (final p in card) c + (p - c) * 1.12];
      final pts = [for (var i = 0; i < 4; i++) Offset.lerp(from[i], card[i], o)!];
      final alpha = (start == null ? o : 1.0) * (1 - l);
      final path = _poly(pts);
      canvas.drawPath(path, Paint()..color = Tokens.brandOrange.withValues(alpha: 0.16 * alpha));
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeJoin = StrokeJoin.round
          ..color = Tokens.brandOrange.withValues(alpha: alpha),
      );
      for (final p in pts) {
        canvas.drawCircle(p, 6, Paint()..color = Tokens.brandOrange.withValues(alpha: alpha));
        canvas.drawCircle(p, 3.5, Paint()..color = Colors.white.withValues(alpha: alpha));
      }
    }
    if (lift > 0) {
      final q = [for (var i = 0; i < 4; i++) Offset.lerp(card[i], slot[i], l)!];
      final path = _poly(q);
      canvas.drawShadow(path, Colors.black, 24 * l, false);
      canvas
        ..save()
        ..clipPath(path)
        ..transform(homography(card, q).storage)
        ..drawImageRect(photo, src, dst, image)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_LiftPainter old) =>
      old.outline != outline || old.lift != lift || old.photo != photo || old.dst != dst || old.slot != slot;
}

/// A soft band of light passing down the card while it is being read.
class _ReadingSweep extends StatelessWidget {
  final double t, fade;
  const _ReadingSweep({required this.t, required this.fade});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final y = Curves.easeInOut.transform(t) * (box.maxHeight + 40) - 20;
      return Opacity(
        opacity: fade,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              top: y - 20,
              height: 22,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Tokens.brandOrange.withValues(alpha: 0), Tokens.brandOrange.withValues(alpha: 0.35)],
                  ),
                  border: const Border(bottom: BorderSide(color: Tokens.brandOrange, width: 2)),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// Turns the card over in 3D between [front] and [back] as [flip] runs 0 -> 1.
/// Both sides stay built, so each side's reading animation plays only once.
class _FlipCard extends StatelessWidget {
  final Animation<double> flip;
  final Widget front;
  final Widget? back;
  const _FlipCard({required this.flip, required this.front, this.back});

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: flip,
    builder: (context, _) {
      final angle = Curves.easeInOutCubic.transform(flip.value) * math.pi;
      final showBack = back != null && angle > math.pi / 2;
      return Transform(
        alignment: Alignment.center,
        transform: Matrix4.identity()
          ..setEntry(3, 2, 0.0012)
          ..rotateY(back == null ? 0 : angle),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Visibility(visible: !showBack, maintainState: true, maintainAnimation: true, child: front),
            if (back != null)
              Visibility(
                visible: showBack,
                maintainState: true,
                maintainAnimation: true,
                child: Transform(alignment: Alignment.center, transform: Matrix4.rotationY(math.pi), child: back),
              ),
          ],
        ),
      );
    },
  );
}

class _SideTabs extends StatelessWidget {
  final bool back, hasBack;
  final VoidCallback onFront, onBack;
  const _SideTabs({required this.back, required this.hasBack, required this.onFront, required this.onBack});

  @override
  Widget build(BuildContext context) {
    Widget tab(String label, bool on, VoidCallback tap, {IconData? icon}) => Semantics(
      button: true,
      selected: on,
      child: GestureDetector(
        onTap: tap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: on ? Colors.white : Colors.white.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: on ? Colors.black : Colors.white),
                const SizedBox(width: 4),
              ],
              Text(label, style: AppText.label.copyWith(color: on ? Colors.black : Colors.white)),
            ],
          ),
        ),
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        tab('Front', !back, onFront),
        const SizedBox(width: 8),
        hasBack ? tab('Back', back, onBack) : tab('Add back', false, onBack, icon: Icons.add),
      ],
    );
  }
}

class _Sheet extends StatelessWidget {
  final ScannedSide side;
  final bool back, hasBack, returnsBack;
  final VoidCallback onUse, onAddBack, onRetake, onAdjust;
  const _Sheet({
    required this.side,
    required this.back,
    required this.hasBack,
    required this.returnsBack,
    required this.onUse,
    required this.onAddBack,
    required this.onRetake,
    required this.onAdjust,
  });

  @override
  Widget build(BuildContext context) => Material(
    color: Tokens.surface,
    borderRadius: const BorderRadius.vertical(top: Radius.circular(Tokens.radius)),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CaptureSummary(side),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onUse,
              icon: const Icon(Icons.check),
              label: Text(returnsBack ? 'Done' : (hasBack ? 'Use both sides' : 'Use this card')),
            ),
            const SizedBox(height: 8),
            if (!hasBack)
              OutlinedButton.icon(
                onPressed: onAddBack,
                icon: const Icon(Icons.flip),
                label: const Text('Add the back side'),
              ),
            Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    onPressed: onAdjust,
                    icon: const Icon(Icons.crop_free),
                    label: const Text('Adjust corners'),
                  ),
                ),
                Expanded(
                  child: TextButton.icon(
                    onPressed: onRetake,
                    icon: const Icon(Icons.refresh),
                    label: Text(back ? 'Retake back' : 'Retake'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
