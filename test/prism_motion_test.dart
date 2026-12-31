import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_taskbar/motion/prism_motion.dart';
import 'package:liquid_glass_taskbar/motion/prism_popup_unfold.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_bubble_lens.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/fade_through.dart' show PageTransitionSwitcher;
import 'package:prism_ui/navigation_dock.dart' show ElasticHover, ElasticPress;

void main() {
  test(
    'PrismMotion easing curves are monotonic and spring curves land on 1',
    () {
      for (final curve in <Curve>[
        PrismMotion.standard,
        PrismMotion.decelerate,
        PrismMotion.accelerate,
        PrismMotion.emphasizedDecelerate,
      ]) {
        var previous = -1.0;
        for (var i = 0; i <= 60; i++) {
          final value = curve.transform(i / 60.0);
          expect(value, greaterThanOrEqualTo(previous - 1e-9));
          previous = value;
        }
        expect(previous, closeTo(1.0, 1e-6));
      }

      for (final spring in <Curve>[
        PrismMotion.tabBloomCurve,
        PrismMotion.hoverCurve,
        PrismMotion.popCurve,
      ]) {
        expect(spring.transform(0.0), closeTo(0.0, 1e-6));
        expect(spring.transform(1.0), closeTo(1.0, 1e-6));
      }
    },
  );

  testWidgets(
    'prism_ui supplies elastic press/hover for bubble items and fade-through page switches',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const SizedBox(
                    width: 160,
                    height: 48,
                    child: LiquidBubbleItem(
                      id: 'prism-probe',
                      borderRadius: 12,
                      child: SizedBox.expand(),
                    ),
                  ),
                  SizedBox(
                    width: 180,
                    height: 60,
                    child: PrismFadeThroughSwitcher(
                      child: const KeyedSubtree(
                        key: ValueKey<String>('probe-page'),
                        child: SizedBox.expand(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ElasticPress), findsOneWidget);
      expect(find.byType(ElasticHover), findsOneWidget);
      expect(find.byType(PageTransitionSwitcher), findsOneWidget);
    },
  );

  testWidgets(
    'PrismPopupUnfold matches prism_ui _RenderPopupMorph: anchor dot -> spring platter -> corner spring -> symmetrical reverse collapse back into anchor dot',
    (WidgetTester tester) async {
      final frames = <PrismPopupMorphFrame>[];
      var visible = true;
      var dismissed = 0;
      late StateSetter setHostState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return PrismPopupUnfold(
                    width: 320,
                    height: 180,
                    radius: PrismMotion.popupCardRadius,
                    anchorX: 96,
                    visible: visible,
                    onDismissed: () => dismissed++,
                    surfaceBuilder: (PrismPopupMorphFrame frame) {
                      frames.add(frame);
                      return const SizedBox.expand();
                    },
                    child: const SizedBox.expand(),
                  );
                },
              ),
            ),
          ),
        ),
      );
      expect(frames, isNotEmpty);
      final initial = frames.last;
      // prism_ui starts with a glass dot 0.41 × the anchor's shortest side
      // (40 * 0.41 = 16.4), centered on the bottom anchor control at (96,160).
      final dot = 40.0 * PrismMotion.popupPlatterInControl;
      expect(initial.rect.width, closeTo(dot, 0.01));
      expect(initial.rect.height, closeTo(dot, 0.01));
      expect(initial.rect.center, const Offset(96.0, 160.0));
      expect(initial.radius, closeTo(dot * 0.5, 0.01));
      expect(initial.contentScale, closeTo(dot / 320.0, 0.0001));
      expect(initial.contentOpacity, closeTo(0.0, 0.001));
      expect(initial.contentBlur, closeTo(PrismMotion.popupContentBlur, 0.001));
      expect(initial.opacity, closeTo(1.0, 0.001));
      // Default mode zooms content with the platter (FlClash menu cards).
      expect(initial.contentScale, lessThan(1.0));

      frames.clear();
      // Collect the real 450 ms spring unfold frames.
      for (var i = 0; i < 32; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(frames, isNotEmpty);
      final mid = frames[4];
      expect(mid.rect.width, greaterThan(dot + 0.1));
      expect(mid.rect.width, lessThan(320.0));
      expect(mid.contentBlur, greaterThan(0.05));
      // The open spring overshoots 1 slightly (prism_ui raw `_open.time`)...
      expect(
        frames.any((PrismPopupMorphFrame f) => f.progress > 1.001),
        isTrue,
      );
      // Once the open spring passes 1 it must never dip back below the target
      // (the underdamped tail reversal made every popup's glass border shimmer
      // right after expansion).
      final firstOvershoot = frames.indexWhere(
        (PrismPopupMorphFrame f) => f.progress >= 1.0,
      );
      expect(firstOvershoot, greaterThanOrEqualTo(0));
      for (final frame in frames.skip(firstOvershoot)) {
        expect(frame.progress, greaterThanOrEqualTo(1.0 - 1e-6));
      }
      // Bottom-anchored menus are clamped to their panel box so the animation
      // stays above the dock and never overlaps it.
      for (final frame in frames) {
        expect(frame.rect.left, greaterThanOrEqualTo(-0.001));
        expect(frame.rect.top, greaterThanOrEqualTo(-0.001));
        expect(frame.rect.right, lessThanOrEqualTo(320.001));
        expect(frame.rect.bottom, lessThanOrEqualTo(180.001));
      }
      // The delayed corner spring temporarily stretches the corner radius
      // above the 24px final radius, then settles without ever dipping below
      // the card's final radius ratio (no "square corners then round" phase).
      expect(
        frames.any(
          (PrismPopupMorphFrame f) =>
              f.radius > PrismMotion.popupCardRadius + 0.5,
        ),
        isTrue,
      );
      for (final frame in frames) {
        expect(
          frame.radius,
          greaterThanOrEqualTo(
            PrismMotion.popupCardRadius * frame.contentScale - 0.15,
          ),
        );
      }

      await tester.pumpAndSettle();
      final settled = frames.last;
      expect(settled.rect, const Rect.fromLTWH(0, 0, 320, 180));
      expect(settled.radius, closeTo(PrismMotion.popupCardRadius, 0.01));
      expect(settled.contentScale, closeTo(1.0, 0.001));
      expect(settled.contentOpacity, closeTo(1.0, 0.001));
      expect(settled.contentBlur, closeTo(0.0, 0.001));
      expect(settled.opacity, closeTo(1.0, 0.001));
      expect(settled.closingScale, closeTo(1.0, 0.001));

      // Dismiss: symmetrical reverse morph collapses the platter, corner
      // radius, content scale/opacity/blur smoothly back into the anchor dot.
      frames.clear();
      setHostState(() => visible = false);
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(frames, isNotEmpty);
      final midClose = frames[4];
      expect(midClose.closing, isTrue);
      expect(midClose.rect.width, lessThan(320.0));
      expect(midClose.rect.width, greaterThan(dot));
      expect(midClose.contentScale, lessThan(1.0));
      expect(midClose.contentOpacity, lessThan(1.0));
      expect(midClose.contentBlur, greaterThan(0.05));
      expect(midClose.closingScale, closeTo(1.0, 0.001));
      // Corners smoothly round back up before tucking into the anchor dot.
      expect(
        frames.any(
          (PrismPopupMorphFrame f) =>
              f.radius > PrismMotion.popupCardRadius + 0.5,
        ),
        isTrue,
      );
      // Bottom-anchored close stays inside panel bounds on every frame.
      for (final frame in frames) {
        expect(frame.rect.left, greaterThanOrEqualTo(-0.001));
        expect(frame.rect.top, greaterThanOrEqualTo(-0.001));
        expect(frame.rect.right, lessThanOrEqualTo(320.001));
        expect(frame.rect.bottom, lessThanOrEqualTo(180.001));
      }
      expect(dismissed, 0);
      await tester.pumpAndSettle();
      expect(dismissed, 1);
      final endClose = frames.last;
      expect(endClose.rect.width, closeTo(dot, 0.5));
      expect(endClose.rect.height, closeTo(dot, 0.5));
      expect(endClose.rect.center.dx, closeTo(96.0, 1.0));
      expect(endClose.rect.center.dy, closeTo(160.0, 1.0));
      expect(endClose.opacity, closeTo(0.0, 0.01));
    },
  );

  testWidgets(
    'PrismPopupUnfold starts from a FlClash-style control anchor dot placed outside (below) the panel',
    (WidgetTester tester) async {
      final frames = <PrismPopupMorphFrame>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: PrismPopupUnfold(
                width: 320,
                height: 180,
                radius: PrismMotion.popupCardRadius,
                anchorPoint: const Offset(60, 220),
                surfaceBuilder: (PrismPopupMorphFrame frame) {
                  frames.add(frame);
                  return const SizedBox.expand();
                },
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      expect(frames, isNotEmpty);
      final initial = frames.last;
      final dot = 40.0 * PrismMotion.popupPlatterInControl;
      expect(initial.rect.center, const Offset(60, 220));
      expect(initial.rect.width, closeTo(dot, 0.01));
      expect(initial.rect.height, closeTo(dot, 0.01));
      // Origin sits outside (below) the panel box, like the Start icon.
      expect(initial.rect.top, greaterThan(180.0));

      frames.clear();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 48));
      expect(frames, isNotEmpty);
      final mid = frames.last;
      expect(mid.rect.width, greaterThan(dot));
      expect(mid.rect.height, greaterThan(dot));
      expect(mid.rect.left, lessThan(60.0));
      expect(mid.rect.right, greaterThan(60.0));

      await tester.pumpAndSettle();
      expect(frames.last.rect, const Rect.fromLTWH(0, 0, 320, 180));
      expect(frames.last.radius, closeTo(PrismMotion.popupCardRadius, 0.01));
    },
  );

  testWidgets(
    'Point-anchored menus (FlClash belowPoint context menu) grow from the cursor point',
    (WidgetTester tester) async {
      final frames = <PrismPopupMorphFrame>[];
      double? initialSx;
      double? initialSy;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: PrismPopupUnfold(
                width: 180,
                height: 300,
                radius: PrismMotion.popupCardRadius,
                anchorPoint: const Offset(45, 210),
                anchorWidth: 0,
                anchorHeight: 0,
                onFrame: (dy, sx, sy, opacity) {
                  initialSx ??= sx;
                  initialSy ??= sy;
                },
                surfaceBuilder: (PrismPopupMorphFrame frame) {
                  frames.add(frame);
                  return const SizedBox.expand();
                },
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // A point anchor starts as a zero-size platter at the cursor point.
      expect(initialSx, closeTo(0.0, 0.0001));
      expect(initialSy, closeTo(0.0, 0.0001));

      await tester.pump(const Duration(milliseconds: 16));
      expect(frames, isNotEmpty);
      final early = frames.last;
      expect(early.rect.width, greaterThan(1.0));
      expect(early.rect.center.dx, greaterThan(45.0));
      expect(early.rect.center.dx, lessThan(90.0));
      expect(early.rect.center.dy, lessThan(210.0));
      // Height starts from card width (a circle at p=0) and stretches toward
      // the tall card height, matching prism_ui `_openingOf`.
      expect(early.rect.height, greaterThanOrEqualTo(early.rect.width - 0.01));

      await tester.pumpAndSettle();
      expect(frames.last.rect, const Rect.fromLTWH(0, 0, 180, 300));
      expect(frames.last.radius, closeTo(PrismMotion.popupCardRadius, 0.01));
    },
  );

  testWidgets(
    'PrismPopupUnfold clamps spring overshoot inside panel bounds when clampOvershootToBounds is true',
    (WidgetTester tester) async {
      final frames = <PrismPopupMorphFrame>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: PrismPopupUnfold(
                width: 220,
                height: 160,
                radius: PrismMotion.popupCardRadius,
                anchorPoint: const Offset(40, 200),
                anchorWidth: 0,
                anchorHeight: 0,
                clampOvershootToBounds: true,
                surfaceBuilder: (PrismPopupMorphFrame frame) {
                  frames.add(frame);
                  return const SizedBox.expand();
                },
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );

      for (var i = 0; i < 36; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(
        frames.any((PrismPopupMorphFrame f) => f.progress > 1.001),
        isTrue,
      );
      for (final frame in frames) {
        if (frame.progress > 1.0) {
          expect(frame.rect.left, greaterThanOrEqualTo(-0.001));
          expect(frame.rect.top, greaterThanOrEqualTo(-0.001));
          expect(frame.rect.right, lessThanOrEqualTo(220.001));
          expect(frame.rect.bottom, lessThanOrEqualTo(160.001));
        }
      }
      await tester.pumpAndSettle();
      expect(frames.last.rect, const Rect.fromLTWH(0, 0, 220, 160));
    },
  );

  test('Popup card path uses a continuous rounded superellipse', () {
    const rect = Rect.fromLTWH(0, 0, 180, 300);
    final path = prismPopupCardPath(rect, PrismMotion.popupCardRadius);
    expect(path.getBounds(), rect);
    expect(path.contains(const Offset(90, 150)), isTrue);
    expect(path.contains(const Offset(-1, 150)), isFalse);
    expect(path.contains(const Offset(1, 1)), isFalse);
    // FlClash / prism_ui card radius is AppCorner.md (16) + cardInset (8).
    expect(PrismMotion.popupCardRadius, 24.0);
  });

  testWidgets(
    'PrismPopupUnfold scaleContent=false keeps large panel content pinned while the platter reveals it',
    (WidgetTester tester) async {
      final frames = <PrismPopupMorphFrame>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: PrismPopupUnfold(
                width: 320,
                height: 180,
                radius: PrismMotion.popupCardRadius,
                anchorPoint: const Offset(60, 220),
                scaleContent: false,
                surfaceBuilder: (PrismPopupMorphFrame frame) {
                  frames.add(frame);
                  return const SizedBox.expand();
                },
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      expect(frames, isNotEmpty);
      expect(
        frames.every((PrismPopupMorphFrame f) => f.contentScale == 1.0),
        isTrue,
      );
      expect(frames.last.rect.width, lessThan(320.0));
      await tester.pump(const Duration(milliseconds: 80));
      expect(frames.last.contentScale, 1.0);
      expect(
        frames.any((PrismPopupMorphFrame f) => f.rect.width > 100.0),
        isTrue,
      );
      await tester.pumpAndSettle();
      expect(frames.last.rect, const Rect.fromLTWH(0, 0, 320, 180));
      expect(frames.last.contentScale, 1.0);
    },
  );

  testWidgets(
    'PrismPopupUnfold liquidSelection starts as the Start selection box and unfolds up-right without corner overshoot',
    (WidgetTester tester) async {
      final frames = <PrismPopupMorphFrame>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: PrismPopupUnfold(
                width: 668,
                height: 600,
                radius: PrismMotion.popupCardRadius,
                anchorPoint: const Offset(310, 637),
                anchorWidth: 58,
                anchorHeight: 56.4,
                anchorRadius: 18,
                liquidSelection: true,
                scaleContent: false,
                surfaceBuilder: (PrismPopupMorphFrame frame) {
                  frames.add(frame);
                  return const SizedBox.expand();
                },
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      expect(frames, isNotEmpty);
      final initial = frames.last;
      // Starts as the selection box centered on the Start icon's x, sitting
      // just above the dock at the bottom of the panel box (never covering
      // the taskbar icon itself).
      expect(initial.rect.width, closeTo(58.0, 0.01));
      expect(initial.rect.height, closeTo(56.4, 0.01));
      expect(initial.rect.center.dx, closeTo(310.0, 0.01));
      expect(initial.rect.bottom, closeTo(600.0, 0.01));
      expect(initial.rect.top, closeTo(600.0 - 56.4, 0.01));
      expect(initial.radius, closeTo(18.0, 0.01));
      expect(initial.contentScale, 1.0);
      expect(initial.contentOpacity, closeTo(1.0, 0.001));
      expect(initial.contentBlur, 0.0);

      frames.clear();
      for (var i = 0; i < 32; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(frames, isNotEmpty);
      // Expands toward the upper-right (top edge rises, right edge grows) and
      // the corner radius only morphs 18 -> 24-ish, never ballooning into a
      // giant rounded cut that looks like a folded corner.
      final mid = frames[4];
      expect(mid.rect.top, lessThan(initial.rect.top));
      expect(mid.rect.right, greaterThan(initial.rect.right));
      expect(mid.rect.width, greaterThan(58.0));
      // Liquid corner profile: stays proportionally round through the unfold
      // (swelling well above the final 24px radius) instead of flattening to
      // square corners while the box grows, then eases down to 24px.
      expect(frames.any((PrismPopupMorphFrame f) => f.radius > 60.0), isTrue);
      for (final f in frames) {
        final shortest = f.rect.shortestSide;
        // The platter stays inside the panel box; its rounded corners are
        // never clipped square at the panel edges.
        expect(f.rect.left, greaterThanOrEqualTo(-0.001));
        expect(f.rect.top, greaterThanOrEqualTo(-0.001));
        expect(f.rect.right, lessThanOrEqualTo(668.001));
        expect(f.rect.bottom, lessThanOrEqualTo(600.001));
        expect(f.radius, greaterThanOrEqualTo(17.9));
        expect(f.radius, lessThanOrEqualTo(shortest * 0.5 + 0.01));
        // Relative roundness never drops below the settled card's ratio.
        expect(
          f.radius,
          greaterThanOrEqualTo(
            24.0 * (shortest / 600.0).clamp(0.0, 1.0) - 0.05,
          ),
        );
        expect(f.contentScale, 1.0);
        // Fixed panels must not get per-frame content blur or opacity layers
        // (those offscreen layers drifted raster pixels while unfolding and
        // snapped at the end).
        expect(f.contentBlur, 0.0);
        expect(f.contentOpacity, 1.0);
      }

      await tester.pumpAndSettle();
      final settled = frames.last;
      expect(settled.rect, const Rect.fromLTWH(0, 0, 668, 600));
      expect(settled.radius, closeTo(PrismMotion.popupCardRadius, 0.01));
      expect(settled.contentScale, 1.0);
      expect(settled.contentOpacity, closeTo(1.0, 0.001));
    },
  );

  testWidgets(
    'PrismPopupUnfold liquidSelection folds symmetrically back into the Start selection box on dismiss',
    (WidgetTester tester) async {
      final frames = <PrismPopupMorphFrame>[];
      var visible = true;
      var dismissed = 0;
      late StateSetter setHostState;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return PrismPopupUnfold(
                    width: 668,
                    height: 600,
                    radius: PrismMotion.popupCardRadius,
                    anchorPoint: const Offset(310, 637),
                    anchorWidth: 58,
                    anchorHeight: 56.4,
                    anchorRadius: 18,
                    liquidSelection: true,
                    scaleContent: false,
                    visible: visible,
                    onDismissed: () => dismissed++,
                    surfaceBuilder: (PrismPopupMorphFrame frame) {
                      frames.add(frame);
                      return const SizedBox.expand();
                    },
                    child: const SizedBox.expand(),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      frames.clear();

      setHostState(() => visible = false);
      await tester.pump();
      for (var i = 0; i < 18; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(frames, isNotEmpty);
      expect(frames.any((f) => f.rect.width > 120.0 && f.rect.width < 560.0), isTrue);
      expect(frames.any((f) => f.radius > 60.0), isTrue);
      for (final f in frames) {
        expect(f.closing, isTrue);
        expect(f.contentScale, 1.0);
        expect(f.contentBlur, 0.0);
        expect(f.contentOpacity, 1.0);
        expect(f.rect.left, greaterThanOrEqualTo(-0.001));
        expect(f.rect.top, greaterThanOrEqualTo(-0.001));
        expect(f.rect.right, lessThanOrEqualTo(668.001));
        expect(f.rect.bottom, lessThanOrEqualTo(600.001));
      }
      await tester.pumpAndSettle();
      expect(dismissed, 1);
      final end = frames.last;
      expect(end.rect.width, closeTo(58.0, 0.5));
      expect(end.rect.height, closeTo(56.4, 0.5));
      expect(end.rect.center.dx, closeTo(310.0, 0.5));
      expect(end.rect.bottom, closeTo(600.0, 0.5));
      expect(end.radius, closeTo(18.0, 0.5));
      expect(end.opacity, closeTo(0.0, 0.01));
    },
  );

  testWidgets(
    'PrismPopupUnfold with jelly disabled fades in place with no capsule or corner spring',
    (WidgetTester tester) async {
      final frames = <PrismPopupMorphFrame>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: PrismPopupUnfold(
                width: 240,
                height: 140,
                radius: 18,
                jelly: false,
                anchorPoint: const Offset(30, 210),
                surfaceBuilder: (PrismPopupMorphFrame frame) {
                  frames.add(frame);
                  return const SizedBox.expand();
                },
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      const target = Rect.fromLTWH(0, 0, 240, 140);
      expect(frames, isNotEmpty);
      expect(
        frames.every((PrismPopupMorphFrame f) => f.rect == target),
        isTrue,
      );

      frames.clear();
      await tester.pump(const Duration(milliseconds: 80));
      expect(frames, isNotEmpty);
      final mid = frames.last;
      expect(mid.rect, target);
      expect(mid.radius, closeTo(18.0, 0.01));
      expect(mid.contentBlur, 0.0);
      expect(mid.opacity, greaterThan(0.0));
      expect(mid.opacity, lessThan(1.0));

      await tester.pumpAndSettle();
      final settled = frames.last;
      expect(settled.rect, target);
      expect(settled.radius, closeTo(18.0, 0.01));
      expect(settled.opacity, closeTo(1.0, 0.001));
      expect(settled.contentBlur, 0.0);
    },
  );

  testWidgets(
    'liquidSelection unfold reveals fixed content with pixel-identical rendering on every frame',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 260);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final boundaryKey = GlobalKey();
      final frames = <PrismPopupMorphFrame>[];
      final shots = <(PrismPopupMorphFrame, Uint8List)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: boundaryKey,
              child: PrismPopupUnfold(
                width: 320,
                height: 220,
                radius: 24,
                anchorX: 40,
                anchorWidth: 56,
                anchorHeight: 48,
                anchorRadius: 18,
                liquidSelection: true,
                scaleContent: false,
                surfaceBuilder: (PrismPopupMorphFrame frame) {
                  frames.add(frame);
                  return const SizedBox.shrink();
                },
                child: CustomPaint(painter: _CheckerPainter()),
              ),
            ),
          ),
        ),
      );

      Future<Uint8List> grab() async {
        final bytes = await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1.0);
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          image.dispose();
          return data!.buffer.asUint8List();
        });
        return bytes!;
      }

      shots.add((frames.last, await grab()));
      for (var i = 0; i < 28; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        shots.add((frames.last, await grab()));
      }
      await tester.pumpAndSettle();
      final settledBytes = await grab();

      // A region well inside the panel that gets fully covered part-way
      // through the unfold: from that frame on, its pixels must be byte-for-
      // byte identical to the settled frame (no blur, opacity fade, subpixel
      // layer shift or end-of-animation snap).
      const region = Rect.fromLTRB(200, 130, 260, 190);
      var compared = 0;
      for (final (frame, bytes) in shots) {
        final rect = frame.rect;
        if (rect.left > region.left ||
            rect.top > region.top ||
            rect.right < region.right ||
            rect.bottom < region.bottom) {
          continue;
        }
        compared++;
        for (var y = region.top.toInt(); y < region.bottom.toInt(); y++) {
          for (var x = region.left.toInt(); x < region.right.toInt(); x++) {
            final i = (y * 320 + x) * 4;
            final same =
                bytes[i] == settledBytes[i] &&
                bytes[i + 1] == settledBytes[i + 1] &&
                bytes[i + 2] == settledBytes[i + 2] &&
                bytes[i + 3] == settledBytes[i + 3];
            expect(
              same,
              isTrue,
              reason:
                  'pixel ($x,$y) drifted at progress ${frame.progress} '
                  '(rect ${frame.rect})',
            );
          }
        }
      }
      expect(compared, greaterThan(5));
    },
  );
}

class _CheckerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (var y = 0.0; y < size.height; y += 6) {
      for (var x = 0.0; x < size.width; x += 6) {
        final dark = ((x ~/ 6) + (y ~/ 6)).isEven;
        paint.color = dark ? const Color(0xFFFF0000) : const Color(0xFF0000FF);
        canvas.drawRect(Rect.fromLTWH(x, y, 6, 6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
