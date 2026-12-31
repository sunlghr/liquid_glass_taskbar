import 'dart:ui' as ui;

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_popup_unfold.dart';

/// Purpose-matched popup entrance presets.
enum LiquidPopupMotion {
  /// Lively elastic spring bloom (`GlassSpring.bouncy`) — unified across all popups.
  bouncyPop,

  /// Crisp, agile spring lift (`GlassSpring.snappy`).
  snappyPop,

  /// Calm iOS 26 glass materialization.
  materializeCalm,

  /// Deliberate, architectural iOS 26 materialization + gentle rise.
  materializeGrand,
}

/// Coordinates smooth open & close spring transitions and 1:1 frozen desktop
/// backdrop geometry for any [LiquidPopupShell] without requiring every menu
/// widget to thread visibility or backdrop boilerplate.
class LiquidPopupTransitionScope extends InheritedWidget {
  const LiquidPopupTransitionScope({
    required this.visible,
    required super.child,
    this.onDismissed,
    this.backdrop,
    this.popupLeft,
    this.popupTop,
    this.anchorX,
    this.anchorPoint,
    this.anchorWidth = 40.0,
    this.anchorHeight = 40.0,
    this.jelly = true,
    this.scaleContent = true,
    this.liquidSelection = false,
    this.anchorRadius = 18.0,
    super.key,
  });

  final bool visible;
  final VoidCallback? onDismissed;
  final BackdropInfo? backdrop;
  final double? popupLeft;
  final double? popupTop;
  final double? anchorX;
  final Offset? anchorPoint;
  final double anchorWidth;
  final double anchorHeight;
  final bool jelly;
  final bool scaleContent;
  final bool liquidSelection;
  final double anchorRadius;

  static LiquidPopupTransitionScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LiquidPopupTransitionScope>();

  @override
  bool updateShouldNotify(LiquidPopupTransitionScope oldWidget) =>
      visible != oldWidget.visible ||
      onDismissed != oldWidget.onDismissed ||
      backdrop != oldWidget.backdrop ||
      popupLeft != oldWidget.popupLeft ||
      popupTop != oldWidget.popupTop ||
      anchorX != oldWidget.anchorX ||
      anchorPoint != oldWidget.anchorPoint ||
      anchorWidth != oldWidget.anchorWidth ||
      anchorHeight != oldWidget.anchorHeight ||
      jelly != oldWidget.jelly ||
      scaleContent != oldWidget.scaleContent ||
      liquidSelection != oldWidget.liquidSelection ||
      anchorRadius != oldWidget.anchorRadius;
}

/// Converts bar glass settings into popup-safe optical settings, folding
/// iOS 27 alternating-row [LiquidGlassSettings.frost] into a clean continuous
/// Gaussian blur sigma for zero-lag popup rendering.
LiquidGlassSettings resolveAnimatedPopupGlassSettings(
  LiquidGlassSettings base,
) {
  final combinedBlur =
      (base.blur + base.frost * base.frostOpacity * 1.15).clamp(0.0, 14.0);
  return base.copyWith(
    blur: combinedBlur,
    frost: 0.0,
    frostOpacity: 0.0,
    frostClamp: 0.0,
    frostWeight: 1.0,
  );
}

/// Self-contained, zero-`BackdropFilter`, zero-`toImageSync` Liquid Glass plate
/// rendered directly from the popup's 1:1 cropped desktop capture texture via a
/// single-pass Impeller analytic refraction + chromatic dispersion + specular
/// rim shader (`shaders/popup_liquid_glass.frag`).
///
/// Because this plate uses forward `ImageFiltered` passes over the cropped
/// desktop texture instead of a full-window `BackdropFilterLayer`:
/// - Zero per-frame `picture.toImageSync` SDF rasterization stalls on the UI thread.
/// - Zero 1-frame `GeometryTransformTrackingLayer` refraction lag during spring motion.
/// - Zero full-window blur overdraw (only blurs the popup's exact bounding box).
/// - 100% composable inside hardware `Opacity` + `Transform.translate` + `Transform.scale`
///   for locked 60–144+ FPS entrance and exit animations with zero frame-0 flash.
class LiquidPopupGlassPlate extends StatefulWidget {
  const LiquidPopupGlassPlate({
    required this.width,
    required this.height,
    required this.radius,
    required this.isDarkGlass,
    required this.glassSettings,
    this.backdrop,
    this.popupLeft,
    this.popupTop,
    this.surfaceTint,
    this.rimAlphaLight = 0.46,
    this.rimAlphaDark = 0.18,
    this.rimWidth = 0.9,
    super.key,
  });

  static const String _shaderAssetPath = 'shaders/popup_liquid_glass.frag';
  static ui.FragmentProgram? _cachedProgram;
  static Future<void>? _warmUpFuture;

  /// Pre-compiles `shaders/popup_liquid_glass.frag` at app startup so the very
  /// first menu open renders with zero shader-compilation hitch.
  static Future<void> preWarm() {
    if (_cachedProgram != null) return Future<void>.value();
    return _warmUpFuture ??= _loadProgram();
  }

  static Future<void> _loadProgram() async {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    try {
      _cachedProgram = await ui.FragmentProgram.fromAsset(_shaderAssetPath);
    } catch (_) {
      // Falls back cleanly to standard frosted surface in tests/non-Impeller.
    }
  }

  final double width;
  final double height;
  final double radius;
  final bool isDarkGlass;
  final LiquidGlassSettings glassSettings;
  final BackdropInfo? backdrop;
  final double? popupLeft;
  final double? popupTop;
  final Color? surfaceTint;
  final double rimAlphaLight;
  final double rimAlphaDark;
  final double rimWidth;

  @override
  State<LiquidPopupGlassPlate> createState() => _LiquidPopupGlassPlateState();
}

class _LiquidPopupGlassPlateState extends State<LiquidPopupGlassPlate> {
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    _initShaderIfReady();
  }

  void _initShaderIfReady() {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    final cached = LiquidPopupGlassPlate._cachedProgram;
    if (cached != null) {
      _shader = cached.fragmentShader();
      return;
    }
    LiquidPopupGlassPlate.preWarm().then((_) {
      if (!mounted) return;
      final loaded = LiquidPopupGlassPlate._cachedProgram;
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

  Widget _buildCroppedBackdrop(double dpr) {
    final backdrop = widget.backdrop;
    final popupLeft = widget.popupLeft;
    final popupTop = widget.popupTop;
    final hasValidOverlayTexture = backdrop != null &&
        popupLeft != null &&
        popupTop != null &&
        backdrop.overlayTextureId >= 0 &&
        backdrop.overlayWidth > 0 &&
        backdrop.overlayHeight > 0;

    if (!hasValidOverlayTexture) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: widget.isDarkGlass
                ? const [
                    Color(0xD81D2230),
                    Color(0xD8282E3E),
                    Color(0xD81A1E28),
                  ]
                : const [
                    Color(0xDCEBD9C5),
                    Color(0xDCD6B99B),
                    Color(0xDCF0E1D0),
                  ],
          ),
        ),
        child: const SizedBox.expand(),
      );
    }

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: backdrop.overlayOriginX / dpr - popupLeft,
            top: backdrop.overlayOriginY / dpr - popupTop,
            width: backdrop.overlayWidth / dpr,
            height: backdrop.overlayHeight / dpr,
            child: Texture(
              textureId: backdrop.overlayTextureId,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final settings = resolveAnimatedPopupGlassSettings(widget.glassSettings);
    final blurSigma = settings.blur.clamp(0.0, 14.0);

    Widget backdropContent = _buildCroppedBackdrop(dpr);

    if (blurSigma > 0.05) {
      backdropContent = ClipRect(
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: blurSigma,
            sigmaY: blurSigma,
            tileMode: ui.TileMode.clamp,
          ),
          child: backdropContent,
        ),
      );
    }

    final shader = _shader;
    if (ui.ImageFilter.isShaderFilterSupported && shader != null) {
      final gc = settings.glassColor;
      final st = widget.surfaceTint ?? const Color(0x00000000);
      shader
        // Slots 0-1: uSize (overwritten by Impeller to exact physical input size)
        ..setFloat(0, (widget.width * dpr).clamp(1.0, 16384.0))
        ..setFloat(1, (widget.height * dpr).clamp(1.0, 16384.0))
        // Slots 2-5: uGeom (logicalWidth, logicalHeight, cornerRadius, thickness)
        ..setFloat(2, widget.width)
        ..setFloat(3, widget.height)
        ..setFloat(4, widget.radius)
        ..setFloat(5, settings.thickness)
        // Slots 6-9: uOptics (refractiveIndex, chromaticAberration, saturation, lightIntensity)
        ..setFloat(6, settings.refractiveIndex)
        ..setFloat(7, settings.chromaticAberration)
        ..setFloat(8, settings.saturation)
        ..setFloat(9, settings.lightIntensity)
        // Slots 10-13: uGlassColor RGBA
        ..setFloat(10, gc.r)
        ..setFloat(11, gc.g)
        ..setFloat(12, gc.b)
        ..setFloat(13, gc.a)
        // Slots 14-17: uRim (rimLight, rimShade, fresnelStrength, isDark)
        ..setFloat(14, settings.rimLight)
        ..setFloat(15, settings.rimShade)
        ..setFloat(16, settings.fresnelStrength)
        ..setFloat(17, widget.isDarkGlass ? 1.0 : 0.0)
        // Slots 18-21: uSurfaceTint RGBA
        ..setFloat(18, st.r)
        ..setFloat(19, st.g)
        ..setFloat(20, st.b)
        ..setFloat(21, st.a);

      return ImageFiltered(
        imageFilter: ui.ImageFilter.shader(
          shader,
          filterQuality: FilterQuality.low,
        ),
        child: backdropContent,
      );
    }

    // Clean non-Impeller / test fallback with matching rounded superellipse rim.
    final rimColor = Colors.white.withValues(
      alpha: widget.isDarkGlass ? widget.rimAlphaDark : widget.rimAlphaLight,
    );
    final baseTint = widget.surfaceTint ??
        (widget.isDarkGlass
            ? const Color(0xFF181C26).withValues(alpha: 0.45)
            : Colors.white.withValues(alpha: 0.34));

    return ClipPath(
      clipper: ShapeBorderClipper(
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(widget.radius),
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          backdropContent,
          DecoratedBox(
            decoration: ShapeDecoration(
              color: baseTint,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(widget.radius),
                side: BorderSide(color: rimColor, width: widget.rimWidth),
              ),
            ),
            child: const SizedBox.expand(),
          ),
        ],
      ),
    );
  }
}

/// Shared zero-flash, locked-high-FPS Liquid Glass popup shell powered by
/// [GlassSpring] elastic physics and [LiquidPopupGlassPlate].
class LiquidPopupShell extends StatefulWidget {
  const LiquidPopupShell({
    required this.motion,
    required this.width,
    required this.height,
    required this.radius,
    required this.isDarkGlass,
    required this.glassSettings,
    required this.child,
    this.alignment = Alignment.bottomCenter,
    this.surfaceTint,
    this.rimAlphaLight = 0.46,
    this.rimAlphaDark = 0.18,
    this.rimWidth = 0.9,
    this.onMotionFrame,
    super.key,
  });

  final LiquidPopupMotion motion;
  final double width;
  final double height;
  final double radius;
  final bool isDarkGlass;
  final LiquidGlassSettings glassSettings;
  final Alignment alignment;
  final Color? surfaceTint;
  final double rimAlphaLight;
  final double rimAlphaDark;
  final double rimWidth;
  final void Function(double dy, double sx, double sy, double opacity)?
      onMotionFrame;
  final Widget child;

  @override
  State<LiquidPopupShell> createState() => _LiquidPopupShellState();
}

class _LiquidPopupShellState extends State<LiquidPopupShell> {
  @override
  Widget build(BuildContext context) {
    final scope = LiquidPopupTransitionScope.maybeOf(context);
    final visible = scope?.visible ?? true;
    final backdrop = scope?.backdrop;
    final popupLeft = scope?.popupLeft;
    final popupTop = scope?.popupTop;
    final anchorX = scope?.anchorX;
    final anchorPoint = scope?.anchorPoint;
    final anchorWidth = scope?.anchorWidth ?? 40.0;
    final anchorHeight = scope?.anchorHeight ?? 40.0;
    final jelly = scope?.jelly ?? true;
    final scaleContent = scope?.scaleContent ?? true;
    final liquidSelection = scope?.liquidSelection ?? false;
    final anchorRadius = scope?.anchorRadius ?? 18.0;

    final contentTree = RepaintBoundary(child: widget.child);

    return PrismPopupUnfold(
      width: widget.width,
      height: widget.height,
      radius: widget.radius,
      visible: visible,
      anchorX: anchorX ?? widget.width * 0.5,
      anchorPoint: anchorPoint,
      anchorWidth: anchorWidth,
      anchorHeight: anchorHeight,
      jelly: jelly,
      scaleContent: scaleContent,
      liquidSelection: liquidSelection,
      anchorRadius: anchorRadius,
      onFrame: widget.onMotionFrame,
      onDismissed: scope?.onDismissed,
      surfaceBuilder: (PrismPopupMorphFrame frame) {
        final backdropLeft =
            popupLeft == null ? null : popupLeft + frame.rect.left;
        final backdropTop =
            popupTop == null ? null : popupTop + frame.rect.top;
        return LiquidPopupGlassPlate(
          width: frame.rect.width,
          height: frame.rect.height,
          radius: frame.radius,
          isDarkGlass: widget.isDarkGlass,
          glassSettings: widget.glassSettings,
          backdrop: backdrop,
          popupLeft: backdropLeft,
          popupTop: backdropTop,
          surfaceTint: widget.surfaceTint,
          rimAlphaLight: widget.rimAlphaLight,
          rimAlphaDark: widget.rimAlphaDark,
          rimWidth: widget.rimWidth,
        );
      },
      child: contentTree,
    );
  }
}
