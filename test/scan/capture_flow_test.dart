import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:card_organizer/app/providers.dart';
import 'package:card_organizer/core/images/image_store.dart';
import 'package:card_organizer/features/scan/capture_flow.dart';
import 'package:card_organizer/features/scan/reading_reveal.dart';
import 'package:card_organizer/features/scan/scan_review.dart';
import 'package:card_organizer/scan/scan_pipeline.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

ScannedSide side(String hash) => ScannedSide(
  hash: hash,
  thumb: Uint8List.fromList(img.encodePng(img.Image(width: 40, height: 23))),
  issues: const [],
);

void main() {
  group('homography', () {
    test('maps the four corners of a card outline onto the flat card', () {
      const from = [Offset(120, 300), Offset(610, 260), Offset(650, 560), Offset(90, 600)];
      const to = [Offset(20, 100), Offset(420, 100), Offset(420, 329), Offset(20, 329)];
      final m = homography(from, to);
      for (var i = 0; i < 4; i++) {
        final p = MatrixUtils.transformPoint(m, from[i]);
        expect(p.dx, closeTo(to[i].dx, 1e-6));
        expect(p.dy, closeTo(to[i].dy, 1e-6));
      }
    });

    test('three corners in a line give no warp rather than a broken one', () {
      final m = homography(const [Offset(0, 0), Offset(1, 1), Offset(2, 2), Offset(3, 3)], const [
        Offset(0, 0),
        Offset(1, 0),
        Offset(1, 1),
        Offset(0, 1),
      ]);
      expect(m, Matrix4.identity());
    });
  });

  test('every card is shown with the same long side, a portrait card standing up', () {
    expect(cardBox(400, 1.75), const Size(400, 400 / 1.75)); // US
    expect(cardBox(400, 1.545).width, 400); // EU: same width, a little taller
    final vertical = cardBox(400, 1 / 1.75); // a vertical card
    expect(vertical.width, closeTo(400 / 1.75, 1e-9));
    expect(vertical.height, 400);
  });

  group('review', () {
    late Directory dir;
    late ui.Image photo;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('flow');
    });
    tearDown(() => dir.delete(recursive: true));

    Future<CaptureFlow> start(WidgetTester tester) async {
      photo = (await tester.runAsync(() => createTestImage(width: 300, height: 400)))!;
      return CaptureFlow(photo);
    }

    Future<void> show(WidgetTester tester, CaptureFlow flow, {List<String>? taps}) async {
      tester.view.physicalSize = const Size(440 * 3, 956 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [imageStoreProvider.overrideWith((_) async => ImageStore(dir))],
          child: MaterialApp(
            home: CaptureFlowView(
              flow: flow,
              previewAspect: 3 / 4,
              onUse: () => taps?.add('use'),
              onAddBack: () => taps?.add('addBack'),
              onRetake: () => taps?.add('retake'),
              onClose: () => taps?.add('close'),
              onAdjust: (back) => taps?.add(back ? 'adjustBack' : 'adjust'),
            ),
          ),
        ),
      );
    }

    testWidgets('the photo, then the outline and the card lifting, then the review', (tester) async {
      final flow = await start(tester);
      final taps = <String>[];
      await show(tester, flow, taps: taps);
      await tester.pump();
      expect(find.text('Use this card'), findsNothing, reason: 'still reading');

      flow
        ..outline = const [Offset(0.1, 0.35), Offset(0.9, 0.33), Offset(0.92, 0.62), Offset(0.08, 0.63)]
        ..outlineReady = true;
      await show(tester, flow, taps: taps);
      await tester.pump(const Duration(milliseconds: 300)); // outline
      flow
        ..card = ScanHandoff(cardId: 'c1', front: side('f'))
        ..frontSize = const Size(1400, 800);
      await show(tester, flow, taps: taps);
      await tester.pumpAndSettle();

      expect(find.text('Use this card'), findsOneWidget);
      expect(find.text('Add back'), findsOneWidget);
      expect(find.text('Add the back side'), findsOneWidget);
      // The card, at the review's fixed size: long side as wide as the screen allows.
      final long = reviewCardLong(const Size(440, 956), EdgeInsets.zero);
      expect(tester.getSize(find.byType(CardReadingReveal)), cardBox(long, 1.75));

      await tester.tap(find.text('Retake'));
      await tester.tap(find.text('Add the back side'));
      await tester.tap(find.text('Use this card'));
      expect(taps, ['retake', 'addBack', 'use']);
    });

    testWidgets('a two-sided card: both sides, turned over with a tap', (tester) async {
      final flow = await start(tester);
      flow
        ..outlineReady = true
        ..card = ScanHandoff(cardId: 'c1', front: side('f'), back: side('b'))
        ..frontSize = const Size(1400, 800)
        ..backSize = const Size(1400, 906);
      final taps = <String>[];
      await show(tester, flow, taps: taps);
      await tester.pumpAndSettle();

      expect(find.text('Use both sides'), findsOneWidget);
      expect(find.text('Front of the card'), findsOneWidget);
      expect(find.text('Add the back side'), findsNothing);
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Back of the card'), findsOneWidget);
      expect(find.text('Retake back'), findsOneWidget);
      await tester.tap(find.text('Adjust corners'));
      expect(taps, ['adjustBack']);
    });

    testWidgets('a back just scanned opens on the back', (tester) async {
      final flow = await start(tester);
      final back = CaptureFlow(flow.photo, back: true)
        ..outlineReady = true
        ..card = ScanHandoff(cardId: 'c1', front: side('f'), back: side('b'))
        ..frontSize = const Size(1400, 800)
        ..backSize = const Size(1400, 800);
      await show(tester, back);
      await tester.pumpAndSettle();
      expect(find.text('Back of the card'), findsOneWidget);
    });
  });
}
