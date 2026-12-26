import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// Single-pass, zero-`toImageSync`, analytic-SDF Liquid Glass hover lens for
/// the taskbar tab strip (`shaders/taskbar_indicator_lens.frag`).
///
/// Replaces `AnimatedGlassIndicator(paintGlass: true)` on Windows desktop:
/// - Evaluates an exact Euclidean-normalized continuous-curvature squircle SDF
///   in real physical pixels per fragment (no 8-bit pre-baked geometry matte,
///   no non-uniform jelly texture stretching, and no `.snapToPixels` jitter).
/// - Guarantees Nyquist-safe physical-pixel anti-aliasing and rim transition
///   bandwidths even at 100% (96 DPI / 1.0x) Windows display scaling.
/// - Folds soft outer lift shadow and top inner bevel shadow directly into the
///   same SDF pass, eliminating stencil-clipped `LensInnerShadowPainter` passes.
class LiquidTaskbarLensIndicator extends StatefulWidget {
  const LiquidTaskbarLensIndicator({
    required this.pillRect,
    required this.borderRadius,
    required this.visibility,
    required this.pinchStrength,
    required this.settings,
    required this.isDarkGlass,
    this.tightVerticalClip = false,
    this.clipBounds,
    super.key,
  });

  static const String _shaderAssetPath = 'shaders/taskbar_indicator_lens.frag';
  static ui.FragmentProgram? _cachedProgram;
  static Future<void>? _warmUpFuture;

  /// Pre-compiles `shaders/taskbar_indicator_lens.frag` during app startup so
  /// the first taskbar hover has zero shader-compilation hitch.
  static Future<void> preWarm() {
    if (_cachedProgram != null) return Future<void>.value();
    return _warmUpFuture ??= _loadProgram();
  }

  static Future<void> _loadProgram() async {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    try {
      _cachedProgram = await ui.FragmentProgram.fromAsset(_shaderAssetPath);
    } catch (_) {
      // Falls back cleanly to anti-aliased CustomPaint in tests / Skia.
    }
  }

  /// Deformed bubble rectangle in the parent strip's logical coordinates.
  final Rect pillRect;

  /// Corner radius in logical pixels (clamped in shader to half-minor-axis).
  final double borderRadius;

  /// Animated lens presence in [0.0, 1.0].
  final double visibility;

  /// Concave rim pinch strength in [0.0, 1.0].
  final double pinchStrength;

  /// Resolved optical parameters for the indicator lens.
  final LiquidGlassSettings settings;

  /// Whether the taskbar is currently in dark glass appearance.
  final bool isDarkGlass;

  /// When true, quantizes BOTH width and height of the BackdropFilter clip
  /// rect tightly around [pillRect] in 16px buckets instead of spanning the
  /// full parent height. Essential for tall submenus & 2D grids.
  final bool tightVerticalClip;

  /// Optional local-coordinate viewport clamp (e.g., for scrollable lists so
  /// the bubble lens and outer shadow never spill outside the scroll viewport).
  final Rect? clipBounds;

  @override
  State<LiquidTaskbarLensIndicator> createState() =>
      _LiquidTaskbarLensIndicatorState();
}

class _LiquidTaskbarLensIndicatorState
    extends State<LiquidTaskbarLensIndicator> {
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    _initShaderIfReady();
  }

  void _initShaderIfReady() {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    final cached = LiquidTaskbarLensIndicator._cachedProgram;
    if (cached != null) {
      _shader = cached.fragmentShader();
      return;
    }
    LiquidTaskbarLensIndicator.preWarm().then((_) {
      if (!mounted) return;
      final loaded = LiquidTaskbarLensIndicator._cachedProgram;
      if (loaded != null && _shader == null) {
        setState(() {
          _shader = loaded.fragmentShader();
        });
      }
    });
  }

  @override
  void dispose() {
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vis = widget.visibility.clamp(0.0, 1.0);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final shader = _shader;
    if (ui.ImageFilter.isShaderFilterSupported && shader != null) {
      // Keep the RenderBox persistently mounted across hover cycles so the
      // FragmentShader and layer handles are never churned on pointer leave.
      return _AnalyticLensRenderWidget(
        shader: shader,
        pillRect: vis <= 0.005 ? Rect.zero : widget.pillRect,
        borderRadius: widget.borderRadius,
        visibility: vis,
        pinchStrength: widget.pinchStrength,
        settings: widget.settings,
        isDarkGlass: widget.isDarkGlass,
        devicePixelRatio: dpr,
        tightVerticalClip: widget.tightVerticalClip,
        clipBounds: widget.clipBounds,
      );
    }

    if (vis <= 0.005 || widget.pillRect.isEmpty) {
      return const SizedBox.expand();
    }

    Widget fallback = IgnorePointer(
      child: CustomPaint(
        painter: _FallbackGlassLensPainter(
          pillRect: widget.pillRect,
          borderRadius: widget.borderRadius,
          visibility: vis,
          isDarkGlass: widget.isDarkGlass,
        ),
        child: const SizedBox.expand(),
      ),
    );
    if (widget.clipBounds != null) {
      fallback = ClipRect(
        clipper: _FixedRectClipper(widget.clipBounds!),
        child: fallback,
      );
    }
    return fallback;
  }
}

class _FixedRectClipper extends CustomClipper<Rect> {
  const _FixedRectClipper(this.rect);

  final Rect rect;

  @override
  Rect getClip(Size size) => rect;

  @override
  bool shouldReclip(_FixedRectClipper oldClipper) => oldClipper.rect != rect;
}

class _AnalyticLensRenderWidget extends LeafRenderObjectWidget {
  const _AnalyticLensRenderWidget({
    required this.shader,
    required this.pillRect,
    required this.borderRadius,
    required this.visibility,
    required this.pinchStrength,
    required this.settings,
    required this.isDarkGlass,
    required this.devicePixelRatio,
    required this.tightVerticalClip,
    this.clipBounds,
  });

  final ui.FragmentShader shader;
  final Rect pillRect;
  final double borderRadius;
  final double visibility;
  final double pinchStrength;
  final LiquidGlassSettings settings;
  final bool isDarkGlass;
  final double devicePixelRatio;
  final bool tightVerticalClip;
  final Rect? clipBounds;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderAnalyticLens(
      shader: shader,
      pillRect: pillRect,
      borderRadius: borderRadius,
      visibility: visibility,
      pinchStrength: pinchStrength,
      settings: settings,
      isDarkGlass: isDarkGlass,
      devicePixelRatio: devicePixelRatio,
      tightVerticalClip: tightVerticalClip,
      clipBounds: clipBounds,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderAnalyticLens renderObject,
  ) {
    renderObject
      ..shader = shader
      ..pillRect = pillRect
      ..borderRadius = borderRadius
      ..visibility = visibility
      ..pinchStrength = pinchStrength
      ..settings = settings
      ..isDarkGlass = isDarkGlass
      ..devicePixelRatio = devicePixelRatio
      ..tightVerticalClip = tightVerticalClip
      ..clipBounds = clipBounds;
  }
}

class _RenderAnalyticLens extends RenderBox {
  _RenderAnalyticLens({
    required this._shader,
    required this._pillRect,
    required this._borderRadius,
    required this._visibility,
    required this._pinchStrength,
    required this._settings,
    required this._isDarkGlass,
    required this._devicePixelRatio,
    required this._tightVerticalClip,
    required this._clipBounds,
  });

  ui.FragmentShader _shader;
  set shader(ui.FragmentShader value) {
    if (identical(_shader, value)) return;
    _shader = value;
    markNeedsPaint();
  }

  Rect _pillRect;
  set pillRect(Rect value) {
    if (_pillRect == value) return;
    _pillRect = value;
    markNeedsPaint();
  }

  double _borderRadius;
  set borderRadius(double value) {
    if (_borderRadius == value) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  double _visibility;
  set visibility(double value) {
    if (_visibility == value) return;
    _visibility = value;
    markNeedsPaint();
  }

  double _pinchStrength;
  set pinchStrength(double value) {
    if (_pinchStrength == value) return;
    _pinchStrength = value;
    markNeedsPaint();
  }

  LiquidGlassSettings _settings;
  set settings(LiquidGlassSettings value) {
    if (_settings == value) return;
    _settings = value;
    markNeedsPaint();
  }

  bool _isDarkGlass;
  set isDarkGlass(bool value) {
    if (_isDarkGlass == value) return;
    _isDarkGlass = value;
    markNeedsPaint();
  }

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (_devicePixelRatio == value) return;
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  bool _tightVerticalClip;
  set tightVerticalClip(bool value) {
    if (_tightVerticalClip == value) return;
    _tightVerticalClip = value;
    markNeedsPaint();
  }

  Rect? _clipBounds;
  set clipBounds(Rect? value) {
    if (_clipBounds == value) return;
    _clipBounds = value;
    markNeedsPaint();
  }

  final _clipRectHandle = LayerHandle<ClipRectLayer>();
  final _backdropHandle = LayerHandle<BackdropFilterLayer>();

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  bool hitTestSelf(Offset position) => false;

  /// Returns `(passOriginPx, insidePartialOpacitySubpass)`.
  /// When an enclosing `RenderOpacity` is actively fading (`opacity < 0.999`),
  /// Impeller allocates a tight transformed subpass whose origin shifts frame
  /// to frame during spring scale/translate; skipping the backdrop shader pass
  /// for those ~120ms avoids subpass coordinate mismatch and doubles popup
  /// open/close framerate.
  (Offset, bool) _enclosingPassState(double dpr) {
    RenderObject? node = parent;
    Offset passOrigin = Offset.zero;
    bool foundBackdrop = false;
    while (node != null) {
      if (node is RenderOpacity && node.opacity < 0.999) {
        return (Offset.zero, true);
      }
      if (!foundBackdrop &&
          (node is RenderBackdropFilter || node is RenderShaderMask)) {
        final box = node as RenderBox;
        if (box.hasSize) {
          final global = MatrixUtils.transformRect(
            box.getTransformTo(null),
            Offset.zero & box.size,
          );
          passOrigin = Offset(
            (global.left * dpr).floorToDouble(),
            (global.top * dpr).floorToDouble(),
          );
          foundBackdrop = true;
        }
      }
      node = node.parent;
    }
    return (passOrigin, false);
  }

  void _clearLayers() {
    _backdropHandle.layer?.filter = null;
    _clipRectHandle.layer = null;
    _backdropHandle.layer = null;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!attached || _visibility <= 0.005 || _pillRect.isEmpty) {
      _clearLayers();
      return;
    }

    final dpr = _devicePixelRatio.clamp(1.0, 4.0);
    final (passOriginPx, inPartialOpacity) = _enclosingPassState(dpr);
    if (inPartialOpacity) {
      _clearLayers();
      return;
    }

    final screenTransform = getTransformTo(null);
    final globalPill = MatrixUtils.transformRect(screenTransform, _pillRect);
    final effectiveScale =
        screenTransform.getMaxScaleOnAxis().clamp(0.5, 3.0);

    // Unsnapped sub-pixel physical coordinates eliminate 1x pixel-snapping
    // step jitter while sliding smoothly across icons.
    final centerPx = globalPill.center * dpr - passOriginPx;
    final halfWPx = math.max(globalPill.width * 0.5 * dpr, 2.0);
    final halfHPx = math.max(globalPill.height * 0.5 * dpr, 2.0);

    final rootSize = switch (owner?.rootNode) {
      final RenderView rv => rv.size,
      final RenderBox rb => rb.size,
      _ => size,
    };

    // Stabilise pinch distortion against tiny spring settling oscillations.
    final f = _visibility.clamp(0.0, 1.0);
    final stablePinch = (1.0 - (1.0 - f) * (1.0 - f)) * _pinchStrength;

    _shader
      // Slot 0-1: uSize (overwritten by Impeller to backdrop texture size)
      ..setFloat(0, (rootSize.width * dpr).clamp(1.0, 16384.0))
      ..setFloat(1, (rootSize.height * dpr).clamp(1.0, 16384.0))
      // Slot 2-5: uPillRect (centerX, centerY, halfW, halfH) in physical px
      ..setFloat(2, centerPx.dx)
      ..setFloat(3, centerPx.dy)
      ..setFloat(4, halfWPx)
      ..setFloat(5, halfHPx)
      // Slot 6-9: uShapeParams (cornerRadiusPx, dpr, thicknessLogical, vis)
      ..setFloat(6, _borderRadius * dpr * effectiveScale)
      ..setFloat(7, dpr)
      ..setFloat(8, _settings.thickness * effectiveScale)
      ..setFloat(9, f)
      // Slot 10-13: uOptics (ior, chromaticAberration, pinch, lightIntensity)
      ..setFloat(10, _settings.refractiveIndex)
      ..setFloat(11, _settings.chromaticAberration)
      ..setFloat(12, stablePinch.clamp(0.0, 1.0))
      ..setFloat(13, _settings.lightIntensity)
      // Slot 14-17: uStyle (isDarkGlass, saturation, rimLight, rimShade)
      ..setFloat(14, _isDarkGlass ? 1.0 : 0.0)
      ..setFloat(15, _settings.saturation)
      ..setFloat(16, _settings.rimLight)
      ..setFloat(17, _settings.rimShade);

    // Hardware bilinear sampling on uInput for silky refraction & dispersion.
    final filter = ui.ImageFilter.shader(
      _shader,
      filterQuality: FilterQuality.low,
    );

    // Tightly bound the BackdropFilter pass to the bubble + soft lift shadow
    // halo, quantized to fixed 16px buckets so Impeller / ANGLE D3D11 reuses
    // 1-2 offscreen render targets across all 60-144 FPS jelly frames instead
    // of allocating dozens of unique texture sizes into shared GPU memory.
    // Compensate for effectiveScale < 1.0 (e.g. popupScale < 1.0 inside
    // FittedBox) so the 3*sigma Gaussian lift shadow never clips internally.
    final shadowScale = effectiveScale < 1.0 ? (1.0 / effectiveScale) : 1.0;
    final padX = (38.0 * shadowScale).ceilToDouble();
    final padY = (44.0 * shadowScale).ceilToDouble();
    final snappedW = ((_pillRect.width + padX) / 16.0).ceil() * 16.0;
    final clipLeft = (_pillRect.center.dx - snappedW * 0.5).floorToDouble();
    Rect clipRect;
    if (_tightVerticalClip) {
      final snappedH = ((_pillRect.height + padY) / 16.0).ceil() * 16.0;
      final clipTop =
          (_pillRect.center.dy + 3.5 * shadowScale - snappedH * 0.5)
              .floorToDouble();
      clipRect = Rect.fromLTWH(clipLeft, clipTop, snappedW, snappedH);
    } else {
      clipRect = Rect.fromLTRB(
        clipLeft,
        -8.0 * shadowScale,
        clipLeft + snappedW,
        size.height + 16.0 * shadowScale,
      );
    }
    if (_clipBounds != null) {
      clipRect = clipRect.intersect(_clipBounds!);
      if (clipRect.isEmpty) {
        _clearLayers();
        return;
      }
    }

    final backdropLayer = (_backdropHandle.layer ??= BackdropFilterLayer())
      ..filter = filter;

    _clipRectHandle.layer = context.pushClipRect(
      needsCompositing,
      offset,
      clipRect,
      (context, offset) {
        context.pushLayer(
          backdropLayer,
          (context, offset) {},
          offset,
        );
      },
      clipBehavior: Clip.hardEdge,
      oldLayer: _clipRectHandle.layer,
    );
  }

  @override
  void dispose() {
    _backdropHandle.layer?.filter = ui.ImageFilter.blur(sigmaX: 0, sigmaY: 0);
    _backdropHandle.layer = null;
    _clipRectHandle.layer = null;
    super.dispose();
  }
}

class _FallbackGlassLensPainter extends CustomPainter {
  const _FallbackGlassLensPainter({
    required this.pillRect,
    required this.borderRadius,
    required this.visibility,
    required this.isDarkGlass,
  });

  final Rect pillRect;
  final double borderRadius;
  final double visibility;
  final bool isDarkGlass;

  @override
  void paint(Canvas canvas, Size size) {
    if (visibility <= 0.005 || pillRect.isEmpty) return;
    final maxR = pillRect.shortestSide * 0.5;
    final r = Radius.circular(math.min(borderRadius, maxR));
    final rrect = RRect.fromRectAndRadius(pillRect, r);

    final fillPaint = Paint()
      ..isAntiAlias = true
      ..color = const Color(0xFFFFFFFF)
          .withValues(alpha: (isDarkGlass ? 0.14 : 0.20) * visibility);
    canvas.drawRRect(rrect, fillPaint);

    final strokePaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = (isDarkGlass ? const Color(0xFFFFFFFF) : const Color(0xFF000000))
          .withValues(alpha: (isDarkGlass ? 0.24 : 0.12) * visibility);
    canvas.drawRRect(rrect.deflate(0.5), strokePaint);
  }

  @override
  bool shouldRepaint(_FallbackGlassLensPainter oldDelegate) =>
      oldDelegate.pillRect != pillRect ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.visibility != visibility ||
      oldDelegate.isDarkGlass != isDarkGlass;
}
