import 'dart:async';
import 'dart:math' as math;

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_motion.dart';
import 'liquid_popup_surface.dart';
import 'liquid_taskbar_lens_indicator.dart';

/// Exposes the active [GlassTuningConfig] to all floating submenus and tray
/// regions so every [LiquidBubbleSurface] inherits the user's live refractive
/// index, pinch strength, chromatic aberration, and jelly physics toggles.
class LiquidBubbleTuningScope extends InheritedWidget {
  const LiquidBubbleTuningScope({
    required this.tuning,
    required super.child,
    super.key,
  });

  final GlassTuningConfig tuning;

  static GlassTuningConfig of(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<LiquidBubbleTuningScope>()
            ?.tuning ??
        const GlassTuningConfig();
  }

  @override
  bool updateShouldNotify(LiquidBubbleTuningScope oldWidget) =>
      tuning.isDarkGlass != oldWidget.tuning.isDarkGlass ||
      tuning.thickness != oldWidget.tuning.thickness ||
      tuning.refractiveIndex != oldWidget.tuning.refractiveIndex ||
      tuning.chromaticAberration != oldWidget.tuning.chromaticAberration ||
      tuning.lightIntensity != oldWidget.tuning.lightIntensity ||
      tuning.saturation != oldWidget.tuning.saturation ||
      tuning.lensPinchStrength != oldWidget.tuning.lensPinchStrength ||
      tuning.enableJellyPhysics != oldWidget.tuning.enableJellyPhysics ||
      tuning.hoverMagnification != oldWidget.tuning.hoverMagnification;
}

/// Optical density and 2D jelly deformation profiles tuned per menu layout so
/// pure icon tiles get full crystal refraction while text-bearing tiles and
/// 11–13px CJK text rows stay razor-sharp with zero edge-smear artifacts.
enum LiquidBubblePreset {
  /// Compact pure-icon grids (System Tray overflow, A–Z jump).
  iconGrid,

  /// Icon + multi-line label tiles (Start Menu pinned apps): playful 2D jelly
  /// wobble paired with shorter meniscus reach so long labels stay spotless.
  appTile,

  /// Medium rounded cards (Control Center tiles, Recent Apps, Quick Launch).
  cardTile,

  /// Dense single-line text rows (Win+X, Context Menu, All Apps, Search rows).
  textRow,

  /// Horizontal pills / segmented controls (Clash mode, Search filters, Power
  /// strips, right-side taskbar tray chips).
  segmentedPill,
}

/// Pure 2D two-phase iOS 27 jelly deformation solver matching the main taskbar's
/// `IndicatorJelly` motion:
/// 1. Takeoff travel stretch pulls the leading edge forward while thinning the
///    perpendicular axis (volume preservation).
/// 2. Slower bouncy trailing spring overshoots lead on landing, pinning the
///    leading edge (`squishAnchor`) to compress along the travel axis while
///    bulging outward perpendicularly.
class LiquidBubbleJelly {
  const LiquidBubbleJelly._();

  static ({
    double travelStretch,
    double travelThinning,
    double travelFlatten,
    double compressionBulge,
    double maxCompression,
    double squishAnchor,
    double maxDeformX,
    double maxDeformY,
  }) profileFor(LiquidBubblePreset preset) => switch (preset) {
        LiquidBubblePreset.iconGrid => (
            travelStretch: 0.17,
            travelThinning: 0.52,
            travelFlatten: 0.16,
            compressionBulge: 1.05,
            maxCompression: 0.30,
            squishAnchor: 0.90,
            maxDeformX: 16.0,
            maxDeformY: 16.0,
          ),
        LiquidBubblePreset.appTile => (
            travelStretch: 0.16,
            travelThinning: 0.48,
            travelFlatten: 0.14,
            compressionBulge: 0.95,
            maxCompression: 0.28,
            squishAnchor: 0.90,
            maxDeformX: 15.0,
            maxDeformY: 15.0,
          ),
        LiquidBubblePreset.cardTile => (
            travelStretch: 0.13,
            travelThinning: 0.42,
            travelFlatten: 0.12,
            compressionBulge: 0.78,
            maxCompression: 0.22,
            squishAnchor: 0.88,
            maxDeformX: 11.0,
            maxDeformY: 11.0,
          ),
        LiquidBubblePreset.segmentedPill => (
            travelStretch: 0.16,
            travelThinning: 0.50,
            travelFlatten: 0.15,
            compressionBulge: 0.92,
            maxCompression: 0.26,
            squishAnchor: 0.90,
            maxDeformX: 14.0,
            maxDeformY: 10.0,
          ),
        LiquidBubblePreset.textRow => (
            travelStretch: 0.15,
            travelThinning: 0.46,
            travelFlatten: 0.14,
            compressionBulge: 0.85,
            maxCompression: 0.24,
            squishAnchor: 0.88,
            maxDeformX: 8.5,
            maxDeformY: 11.0,
          ),
      };

  /// Computes the deformed bubble rectangle from the current 2D lead/trail
  /// springs, takeoff stretch springs, latched travel directions, and press.
  static Rect resolveRect({
    required double leadX,
    required double leadY,
    required double trailX,
    required double trailY,
    required double width,
    required double height,
    required double dirX,
    required double dirY,
    required double stretchX,
    required double stretchY,
    required LiquidBubblePreset preset,
    required bool enableJelly,
    double press = 0.0,
    bool clampToSurface = false,
    Size? surfaceSize,
  }) {
    if (width <= 1.0 || height <= 1.0) return Rect.zero;

    var dLeft = 0.0;
    var dRight = 0.0;
    var dTop = 0.0;
    var dBottom = 0.0;

    if (enableJelly) {
      final p = profileFor(preset);
      final refW = width.clamp(34.0, 140.0);
      final refH = height.clamp(30.0, 110.0);
      final sepX = ((leadX - trailX) / refW).clamp(-2.0, 2.0);
      final sepY = ((leadY - trailY) / refH).clamp(-2.0, 2.0);

      // Phase 1: Signed takeoff stretch + perpendicular thinning.
      final sxPx = (stretchX * refW).clamp(-p.maxDeformX, p.maxDeformX);
      if (sxPx >= 0.0) {
        dRight += sxPx;
      } else {
        dLeft += sxPx;
      }
      final thinYFromX = ((p.travelThinning + p.travelFlatten) *
              stretchX.abs() *
              (height * 0.5))
          .clamp(0.0, math.min(height * 0.24, p.maxDeformY));
      dTop += thinYFromX;
      dBottom -= thinYFromX;

      final syPx = (stretchY * refH).clamp(-p.maxDeformY, p.maxDeformY);
      if (syPx >= 0.0) {
        dBottom += syPx;
      } else {
        dTop += syPx;
      }
      final thinXFromY = ((p.travelThinning + p.travelFlatten) *
              stretchY.abs() *
              (width * 0.5))
          .clamp(0.0, math.min(width * 0.24, p.maxDeformX));
      dLeft += thinXFromY;
      dRight -= thinXFromY;

      // Phase 2: Trailing-edge overshoot squish + perpendicular outward bulge.
      if (dirX != 0.0) {
        final overshootX = -sepX * dirX;
        if (overshootX > 0.0) {
          final squishX = math.min(overshootX, p.maxCompression);
          final totalPx = (squishX * refW)
              .clamp(0.0, math.min(width * 0.34, p.maxDeformX * 1.45));
          final trailingPx = totalPx * (1.0 + p.squishAnchor) * 0.5;
          final leadingPx = totalPx * (1.0 - p.squishAnchor) * 0.5;
          if (dirX > 0.0) {
            dLeft += trailingPx;
            dRight -= leadingPx;
          } else {
            dRight -= trailingPx;
            dLeft += leadingPx;
          }
          final bulgeYPx = (p.compressionBulge * squishX * (height * 0.5))
              .clamp(0.0, p.maxDeformY);
          dTop -= bulgeYPx;
          dBottom += bulgeYPx;
        }
      }

      if (dirY != 0.0) {
        final overshootY = -sepY * dirY;
        if (overshootY > 0.0) {
          final squishY = math.min(overshootY, p.maxCompression);
          final totalPx = (squishY * refH)
              .clamp(0.0, math.min(height * 0.34, p.maxDeformY * 1.45));
          final trailingPx = totalPx * (1.0 + p.squishAnchor) * 0.5;
          final leadingPx = totalPx * (1.0 - p.squishAnchor) * 0.5;
          if (dirY > 0.0) {
            dTop += trailingPx;
            dBottom -= leadingPx;
          } else {
            dBottom -= trailingPx;
            dTop += leadingPx;
          }
          final bulgeXPx = (p.compressionBulge * squishY * (width * 0.5))
              .clamp(0.0, p.maxDeformX);
          dLeft -= bulgeXPx;
          dRight += bulgeXPx;
        }
      }
    }

    final pressClamped = press.clamp(0.0, 1.0);
    final pressScaleX = 1.0 - pressClamped * 0.042;
    final pressScaleY = 1.0 - pressClamped * 0.052;
    final halfW = math.max(4.0, width * 0.5 * pressScaleX);
    final halfH = math.max(4.0, height * 0.5 * pressScaleY);

    var left = leadX - halfW + dLeft;
    var right = leadX + halfW + dRight;
    var top = leadY - halfH + dTop;
    var bottom = leadY + halfH + dBottom;

    // Guarantee non-degenerate minimum droplet size under extreme deformation.
    const minExtent = 10.0;
    if (right - left < minExtent) {
      final midX = (left + right) * 0.5;
      left = midX - minExtent * 0.5;
      right = midX + minExtent * 0.5;
    }
    if (bottom - top < minExtent) {
      final midY = (top + bottom) * 0.5;
      top = midY - minExtent * 0.5;
      bottom = midY + minExtent * 0.5;
    }

    if (clampToSurface &&
        surfaceSize != null &&
        surfaceSize.width > 12.0 &&
        surfaceSize.height > 12.0) {
      const margin = 1.0;
      left = left.clamp(margin, surfaceSize.width - margin - 8.0);
      right = right.clamp(left + 8.0, surfaceSize.width - margin);
      top = top.clamp(margin, surfaceSize.height - margin - 8.0);
      bottom = bottom.clamp(top + 8.0, surfaceSize.height - margin);
    }

    return Rect.fromLTRB(left, top, right, bottom);
  }
}

/// Target geometry & style descriptor tracked by [LiquidBubbleController].
class LiquidBubbleTarget {
  const LiquidBubbleTarget({
    required this.rect,
    required this.borderRadius,
    this.tintColor,
    this.destructive = false,
    this.expansion = EdgeInsets.zero,
    this.restingOnly = false,
  });

  final Rect rect;
  final double borderRadius;
  final Color? tintColor;
  final bool destructive;
  final EdgeInsets expansion;

  /// When true, the bubble tracks a non-hovered selection (e.g. active filter
  /// chip or keyboard-focused list row): blooms full liquid glass refraction
  /// while gliding, then relaxes to the crisp resting underlay once settled so
  /// stationary popups incur zero idle BackdropFilter GPU cost.
  final bool restingOnly;

  Rect get expandedRect => Rect.fromLTRB(
        rect.left - expansion.left,
        rect.top - expansion.top,
        rect.right + expansion.right,
        rect.bottom + expansion.bottom,
      );
}

/// Controller coordinating a single 1D/2D elastic liquid glass hover/selection
/// bubble inside a [LiquidBubbleSurface].
class LiquidBubbleController extends ChangeNotifier {
  final GlobalKey _surfaceKey = GlobalKey();

  Object? _hoverId;
  LiquidBubbleTarget? _hoverTarget;
  LiquidBubbleTarget? _restingTarget;
  bool _pressed = false;
  Rect? _clipBounds;

  GlobalKey get surfaceKey => _surfaceKey;
  Object? get hoverId => _hoverId;
  LiquidBubbleTarget? get hoverTarget => _hoverTarget;
  LiquidBubbleTarget? get restingTarget => _restingTarget;
  LiquidBubbleTarget? get effectiveTarget => _hoverTarget ?? _restingTarget;
  bool get isPressed => _pressed;
  Rect? get clipBounds => _clipBounds;

  /// Resolves [itemContext]'s bounding box in this surface's local coordinates.
  Rect? resolveRectForContext(BuildContext itemContext) {
    final surfaceObj = _surfaceKey.currentContext?.findRenderObject();
    final itemObj = itemContext.findRenderObject();
    if (surfaceObj is! RenderBox ||
        !surfaceObj.hasSize ||
        itemObj is! RenderBox ||
        !itemObj.hasSize) {
      return null;
    }
    final topLeft = itemObj.localToGlobal(Offset.zero, ancestor: surfaceObj);
    return topLeft & itemObj.size;
  }

  /// Sets the active hovered target from an explicit local [Rect].
  void setHoverRect(
    Object id,
    Rect rect, {
    required double borderRadius,
    Color? tintColor,
    bool destructive = false,
    EdgeInsets expansion = EdgeInsets.zero,
  }) {
    if (rect.isEmpty) return;
    _hoverId = id;
    _hoverTarget = LiquidBubbleTarget(
      rect: rect,
      borderRadius: borderRadius,
      tintColor: tintColor,
      destructive: destructive,
      expansion: expansion,
    );
    notifyListeners();
  }

  /// Sets the active hovered target by measuring [itemContext] inside this
  /// surface.
  void hoverContext(
    Object id,
    BuildContext itemContext, {
    required double borderRadius,
    Color? tintColor,
    bool destructive = false,
    EdgeInsets expansion = EdgeInsets.zero,
  }) {
    final rect = resolveRectForContext(itemContext);
    if (rect == null) return;
    setHoverRect(
      id,
      rect,
      borderRadius: borderRadius,
      tintColor: tintColor,
      destructive: destructive,
      expansion: expansion,
    );
  }

  /// Clears hover state. Passing [id] prevents race flicker when a neighbor's
  /// `onEnter` arrives before the previous tile's `onExit`.
  void clearHover([Object? id]) {
    if (id != null && _hoverId != id) return;
    if (_hoverId == null && _hoverTarget == null && !_pressed) return;
    _hoverId = null;
    _hoverTarget = null;
    _pressed = false;
    notifyListeners();
  }

  /// Sets a non-hovered resting/selected target (e.g., active filter pill or
  /// keyboard-selected list row).
  void setRestingTarget(LiquidBubbleTarget? target) {
    final prev = _restingTarget;
    if (prev == null && target == null) return;
    if (prev != null &&
        target != null &&
        prev.rect == target.rect &&
        (prev.borderRadius - target.borderRadius).abs() < 0.1 &&
        prev.tintColor == target.tintColor &&
        prev.destructive == target.destructive &&
        prev.expansion == target.expansion) {
      return;
    }
    _restingTarget = target;
    notifyListeners();
  }

  void setPressed(bool pressed) {
    if (_pressed == pressed) return;
    _pressed = pressed;
    notifyListeners();
  }

  void setClipBounds(Rect? bounds) {
    if (_clipBounds == bounds) return;
    _clipBounds = bounds;
    notifyListeners();
  }
}

class _LiquidBubbleHostScope extends InheritedWidget {
  const _LiquidBubbleHostScope({
    required this.controller,
    required this.preset,
    required super.child,
  });

  final LiquidBubbleController controller;
  final LiquidBubblePreset preset;

  static _LiquidBubbleHostScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LiquidBubbleHostScope>();

  @override
  bool updateShouldNotify(_LiquidBubbleHostScope oldWidget) =>
      controller != oldWidget.controller || preset != oldWidget.preset;
}

/// Shared single-pass analytic-SDF Liquid Glass bubble hover & selection layer
/// matching the main taskbar's refractive droplet physics across 1D rows, 1D
/// columns, segmented pills, and 2D grids.
class LiquidBubbleSurface extends StatefulWidget {
  const LiquidBubbleSurface({
    required this.isDarkGlass,
    required this.child,
    this.controller,
    this.preset = LiquidBubblePreset.iconGrid,
    this.tuning,
    this.clipBounds,
    this.clampToSurface = false,
    this.showLens = true,
    this.underlayOnly = false,
    super.key,
  });

  final bool isDarkGlass;
  final Widget child;
  final LiquidBubbleController? controller;
  final LiquidBubblePreset preset;
  final GlassTuningConfig? tuning;
  final Rect? clipBounds;
  final bool clampToSurface;
  final bool showLens;

  /// When true (e.g., multi-window DWM thumbnail cards where native DWM
  /// surfaces composite directly over Flutter), renders the smooth gliding
  /// jelly highlight purely behind the content without a foreground lens pass.
  final bool underlayOnly;

  @override
  State<LiquidBubbleSurface> createState() => _LiquidBubbleSurfaceState();
}

class _LiquidBubbleSurfaceState extends State<LiquidBubbleSurface>
    with TickerProviderStateMixin {
  late LiquidBubbleController _controller;
  bool _ownsController = false;

  late final SingleSpringController _cxLead;
  late final SingleSpringController _cyLead;
  late final SingleSpringController _cxTrail;
  late final SingleSpringController _cyTrail;
  late final SingleSpringController _stretchXCtrl;
  late final SingleSpringController _stretchYCtrl;
  late final SingleSpringController _wCtrl;
  late final SingleSpringController _hCtrl;
  late final SingleSpringController _rCtrl;
  late final SingleSpringController _visCtrl;
  late final SingleSpringController _lensCtrl;
  late final SingleSpringController _pressCtrl;

  Timer? _stretchRelaxTimer;

  bool _hasGeometry = false;
  bool _popupVisible = true;
  Color? _lastTintColor;
  bool _lastDestructive = false;
  Offset? _lastTargetCenter;
  double _dirX = 0.0;
  double _dirY = 0.0;

  static final SpringDescription _leadSpring = GlassSpring.snappy(
    duration: const Duration(milliseconds: 320),
  );
  static final SpringDescription _trailSpring = PrismMotion.dropletSpring;
  static final SpringDescription _stretchKickSpring =
      SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 360),
    bounce: 0.15,
  );
  static final SpringDescription _stretchRelaxSpring =
      SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 280),
    bounce: 0.0,
  );
  static final SpringDescription _sizeSpring = GlassSpring.snappy(
    duration: const Duration(milliseconds: 280),
  );
  static final SpringDescription _visSpring = GlassSpring.snappy(
    duration: const Duration(milliseconds: 230),
  );
  static final SpringDescription _pressSpring = PrismMotion.pressSpring;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? LiquidBubbleController();
    _controller.addListener(_syncFromController);

    _cxLead = SingleSpringController(
      vsync: this,
      spring: _leadSpring,
      initialValue: 0.0,
    );
    _cyLead = SingleSpringController(
      vsync: this,
      spring: _leadSpring,
      initialValue: 0.0,
    );
    _cxTrail = SingleSpringController(
      vsync: this,
      spring: _trailSpring,
      initialValue: 0.0,
    );
    _cyTrail = SingleSpringController(
      vsync: this,
      spring: _trailSpring,
      initialValue: 0.0,
    );
    _stretchXCtrl = SingleSpringController(
      vsync: this,
      spring: _stretchKickSpring,
      initialValue: 0.0,
    );
    _stretchYCtrl = SingleSpringController(
      vsync: this,
      spring: _stretchKickSpring,
      initialValue: 0.0,
    );
    _wCtrl = SingleSpringController(
      vsync: this,
      spring: _sizeSpring,
      initialValue: 0.0,
    );
    _hCtrl = SingleSpringController(
      vsync: this,
      spring: _sizeSpring,
      initialValue: 0.0,
    );
    _rCtrl = SingleSpringController(
      vsync: this,
      spring: _sizeSpring,
      initialValue: 10.0,
    );
    _visCtrl = SingleSpringController(
      vsync: this,
      spring: _visSpring,
      initialValue: 0.0,
    );
    _lensCtrl = SingleSpringController(
      vsync: this,
      spring: _visSpring,
      initialValue: 0.0,
    );
    _pressCtrl = SingleSpringController(
      vsync: this,
      spring: _pressSpring,
      initialValue: 0.0,
    );

    _syncFromController(immediate: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = LiquidPopupTransitionScope.maybeOf(context);
    final nextVisible = scope?.visible ?? true;
    if (nextVisible != _popupVisible) {
      _popupVisible = nextVisible;
      if (!_popupVisible) {
        _visCtrl.animateTo(0.0);
        _lensCtrl.animateTo(0.0);
      } else {
        _syncFromController();
      }
    }
  }

  @override
  void didUpdateWidget(covariant LiquidBubbleSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _controller.removeListener(_syncFromController);
      if (_ownsController) {
        _controller.dispose();
      }
      _ownsController = widget.controller == null;
      _controller = widget.controller ?? LiquidBubbleController();
      _controller.addListener(_syncFromController);
      _syncFromController();
    }
  }

  @override
  void dispose() {
    _stretchRelaxTimer?.cancel();
    _controller.removeListener(_syncFromController);
    if (_ownsController) {
      _controller.dispose();
    }
    _cxLead.dispose();
    _cyLead.dispose();
    _cxTrail.dispose();
    _cyTrail.dispose();
    _stretchXCtrl.dispose();
    _stretchYCtrl.dispose();
    _wCtrl.dispose();
    _hCtrl.dispose();
    _rCtrl.dispose();
    _visCtrl.dispose();
    _lensCtrl.dispose();
    _pressCtrl.dispose();
    super.dispose();
  }

  bool get _jellyEnabled {
    final cfg = widget.tuning ??
        (mounted ? LiquidBubbleTuningScope.of(context) : null);
    return cfg?.enableJellyPhysics ?? true;
  }

  void _syncFromController({bool immediate = false}) {
    final target = _controller.effectiveTarget;
    final pressTarget = _controller.isPressed ? 1.0 : 0.0;
    if (immediate) {
      _pressCtrl.setValue(pressTarget);
    } else {
      _pressCtrl.animateTo(pressTarget);
    }

    if (!_popupVisible || target == null || target.rect.isEmpty) {
      _stretchRelaxTimer?.cancel();
      if (immediate) {
        _visCtrl.setValue(0.0);
        _lensCtrl.setValue(0.0);
        _stretchXCtrl.setValue(0.0);
        _stretchYCtrl.setValue(0.0);
      } else {
        _visCtrl.animateTo(0.0);
        _lensCtrl.animateTo(0.0);
        _stretchXCtrl.spring = _stretchRelaxSpring;
        _stretchYCtrl.spring = _stretchRelaxSpring;
        _stretchXCtrl.animateTo(0.0);
        _stretchYCtrl.animateTo(0.0);
      }
      return;
    }

    final rect = target.expandedRect;
    _lastTintColor = target.tintColor;
    _lastDestructive = target.destructive;

    final shouldTeleport = immediate || !_hasGeometry || _visCtrl.value <= 0.04;
    if (shouldTeleport) {
      _hasGeometry = true;
      _stretchRelaxTimer?.cancel();
      _cxLead.setValue(rect.center.dx);
      _cyLead.setValue(rect.center.dy);
      _cxTrail.setValue(rect.center.dx);
      _cyTrail.setValue(rect.center.dy);
      _stretchXCtrl.setValue(0.0);
      _stretchYCtrl.setValue(0.0);
      _wCtrl.setValue(rect.width);
      _hCtrl.setValue(rect.height);
      _rCtrl.setValue(target.borderRadius);
      _lastTargetCenter = rect.center;
      _dirX = 0.0;
      _dirY = 0.0;
    } else {
      final prevCenter =
          _lastTargetCenter ?? Offset(_cxLead.value, _cyLead.value);
      final targetShift = rect.center - prevCenter;
      final movedMeaningfully = targetShift.distance > 2.0;

      if (movedMeaningfully) {
        _lastTargetCenter = rect.center;
        final dx = rect.center.dx - _cxLead.value;
        final dy = rect.center.dy - _cyLead.value;
        final dist = math.sqrt(dx * dx + dy * dy);

        // Latch travel direction per axis so trailing-edge overshoot produces
        // authentic signed landing squish & perpendicular bulge.
        if (dx.abs() > 3.5) {
          _dirX = dx.sign;
        } else if ((_cxLead.value - _cxTrail.value).abs() < 1.5) {
          _dirX = 0.0;
        }
        if (dy.abs() > 3.5) {
          _dirY = dy.sign;
        } else if ((_cyLead.value - _cyTrail.value).abs() < 1.5) {
          _dirY = 0.0;
        }

        if (dist > 4.0 && _jellyEnabled) {
          final profile = LiquidBubbleJelly.profileFor(widget.preset);
          final distGain = (dist / 24.0).clamp(0.45, 1.0);
          final amp = profile.travelStretch * distGain;
          final hx = dx / dist;
          final hy = dy / dist;

          _stretchXCtrl.spring = _stretchKickSpring;
          _stretchYCtrl.spring = _stretchKickSpring;
          _stretchXCtrl.animateTo(hx * amp);
          _stretchYCtrl.animateTo(hy * amp);

          _stretchRelaxTimer?.cancel();
          _stretchRelaxTimer = Timer(const Duration(milliseconds: 110), () {
            if (!mounted) return;
            _stretchXCtrl.spring = _stretchRelaxSpring;
            _stretchYCtrl.spring = _stretchRelaxSpring;
            _stretchXCtrl.animateTo(0.0);
            _stretchYCtrl.animateTo(0.0);
          });
        }

        _cxLead.animateTo(rect.center.dx);
        _cyLead.animateTo(rect.center.dy);
        _cxTrail.animateTo(rect.center.dx);
        _cyTrail.animateTo(rect.center.dy);
      }

      if ((rect.width - _wCtrl.value).abs() > 0.5) {
        _wCtrl.animateTo(rect.width);
      }
      if ((rect.height - _hCtrl.value).abs() > 0.5) {
        _hCtrl.animateTo(rect.height);
      }
      if ((target.borderRadius - _rCtrl.value).abs() > 0.2) {
        _rCtrl.animateTo(target.borderRadius);
      }
    }

    const targetVis = 1.0;
    final targetLens = target.restingOnly ? 0.0 : 0.94;
    if (immediate) {
      _visCtrl.setValue(targetVis);
      _lensCtrl.setValue(targetLens);
    } else {
      _visCtrl.animateTo(targetVis);
      _lensCtrl.animateTo(targetLens);
    }
  }

  (LiquidGlassSettings, double) _resolveOptics(GlassTuningConfig tuning) {
    final base = tuning.toIndicatorSettings();
    final basePinch = tuning.lensPinchStrength.clamp(0.0, 1.0);
    return switch (widget.preset) {
      LiquidBubblePreset.iconGrid => (
          base.copyWith(
            thickness: base.thickness.clamp(18.0, 32.0),
          ),
          basePinch,
        ),
      LiquidBubblePreset.appTile => (
          base.copyWith(
            thickness: (base.thickness * 0.64).clamp(15.0, 21.0),
            refractiveIndex:
                (1.0 + (base.refractiveIndex - 1.0) * 0.68).clamp(1.10, 1.24),
            chromaticAberration: base.chromaticAberration * 0.78,
          ),
          basePinch * 0.56,
        ),
      LiquidBubblePreset.cardTile => (
          base.copyWith(
            thickness: (base.thickness * 0.76).clamp(16.0, 24.0),
            refractiveIndex:
                (1.0 + (base.refractiveIndex - 1.0) * 0.76).clamp(1.12, 1.28),
          ),
          basePinch * 0.68,
        ),
      LiquidBubblePreset.textRow => (
          base.copyWith(
            thickness: (base.thickness * 0.56).clamp(13.0, 19.0),
            refractiveIndex:
                (1.0 + (base.refractiveIndex - 1.0) * 0.55).clamp(1.08, 1.22),
            chromaticAberration: base.chromaticAberration * 0.65,
          ),
          basePinch * 0.42,
        ),
      LiquidBubblePreset.segmentedPill => (
          base.copyWith(
            thickness: (base.thickness * 0.68).clamp(15.0, 23.0),
            refractiveIndex:
                (1.0 + (base.refractiveIndex - 1.0) * 0.72).clamp(1.10, 1.26),
          ),
          basePinch * 0.60,
        ),
    };
  }

  Rect _computeDeformedRect({
    required double leadX,
    required double leadY,
    required double trailX,
    required double trailY,
    required double w,
    required double h,
    required bool enableJelly,
    required double press,
    Size? surfaceSize,
  }) {
    return LiquidBubbleJelly.resolveRect(
      leadX: leadX,
      leadY: leadY,
      trailX: trailX,
      trailY: trailY,
      width: w,
      height: h,
      dirX: _dirX,
      dirY: _dirY,
      stretchX: _stretchXCtrl.value,
      stretchY: _stretchYCtrl.value,
      preset: widget.preset,
      enableJelly: enableJelly,
      press: press,
      clampToSurface: widget.clampToSurface,
      surfaceSize: surfaceSize,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tuning = widget.tuning ?? LiquidBubbleTuningScope.of(context);
    final (indicatorSettings, pinchStrength) = _resolveOptics(tuning);
    final animListenable = Listenable.merge([
      _cxLead,
      _cyLead,
      _cxTrail,
      _cyTrail,
      _stretchXCtrl,
      _stretchYCtrl,
      _wCtrl,
      _hCtrl,
      _rCtrl,
      _visCtrl,
      _lensCtrl,
      _pressCtrl,
      _controller,
    ]);

    return _LiquidBubbleHostScope(
      controller: _controller,
      preset: widget.preset,
      child: Stack(
        key: _controller.surfaceKey,
        clipBehavior: Clip.none,
        children: [
          // Layer 1: Smooth gliding underlay tint pill behind content
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: animListenable,
                builder: (context, _) {
                  final vis = _visCtrl.value.clamp(0.0, 1.0);
                  if (vis <= 0.005 || !_hasGeometry) {
                    return const SizedBox.expand();
                  }
                  final surfaceBox =
                      _controller.surfaceKey.currentContext?.findRenderObject();
                  final surfaceSize =
                      surfaceBox is RenderBox && surfaceBox.hasSize
                          ? surfaceBox.size
                          : null;
                  final rect = _computeDeformedRect(
                    leadX: _cxLead.value,
                    leadY: _cyLead.value,
                    trailX: _cxTrail.value,
                    trailY: _cyTrail.value,
                    w: _wCtrl.value,
                    h: _hCtrl.value,
                    enableJelly: tuning.enableJellyPhysics,
                    press: _pressCtrl.value,
                    surfaceSize: surfaceSize,
                  );
                  final clip = widget.clipBounds ?? _controller.clipBounds;
                  return CustomPaint(
                    painter: _BubbleUnderlayPainter(
                      pillRect: rect,
                      borderRadius: _rCtrl.value.clamp(4.0, 32.0),
                      visibility: vis,
                      isDarkGlass: widget.isDarkGlass,
                      tintColor: _lastTintColor,
                      destructive: _lastDestructive,
                      clipBounds: clip,
                      underlayOnly: widget.underlayOnly,
                    ),
                    child: const SizedBox.expand(),
                  );
                },
              ),
            ),
          ),

          // Layer 2: Interactive menu items / tiles / rows
          widget.child,

          // Layer 3: Single-pass analytic SDF refractive liquid glass lens
          if (widget.showLens && !widget.underlayOnly)
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: animListenable,
                  builder: (context, _) {
                    final vis = _visCtrl.value.clamp(0.0, 1.0);
                    final lagDist = math.sqrt(
                      math.pow(_cxLead.value - _cxTrail.value, 2) +
                          math.pow(_cyLead.value - _cyTrail.value, 2),
                    );
                    // For resting-only targets (e.g. keyboard selection or
                    // segmented control switch), bloom the refractive droplet
                    // during motion and settle cleanly to zero GPU cost at rest.
                    final motionBloom =
                        ((lagDist - 1.2) / 14.0).clamp(0.0, 1.0);
                    final lensVis = (_popupVisible && _hasGeometry)
                        ? math.max(_lensCtrl.value, motionBloom * 0.96) * vis
                        : 0.0;

                    final surfaceBox = _controller.surfaceKey.currentContext
                        ?.findRenderObject();
                    final surfaceSize =
                        surfaceBox is RenderBox && surfaceBox.hasSize
                            ? surfaceBox.size
                            : null;
                    final rect = lensVis > 0.005
                        ? _computeDeformedRect(
                            leadX: _cxLead.value,
                            leadY: _cyLead.value,
                            trailX: _cxTrail.value,
                            trailY: _cyTrail.value,
                            w: _wCtrl.value,
                            h: _hCtrl.value,
                            enableJelly: tuning.enableJellyPhysics,
                            press: _pressCtrl.value,
                            surfaceSize: surfaceSize,
                          )
                        : Rect.zero;
                    final clip = widget.clipBounds ?? _controller.clipBounds;

                    return LiquidTaskbarLensIndicator(
                      pillRect: rect,
                      borderRadius: _rCtrl.value.clamp(4.0, 32.0),
                      visibility: lensVis.clamp(0.0, 1.0),
                      pinchStrength: pinchStrength,
                      settings: indicatorSettings,
                      isDarkGlass: widget.isDarkGlass,
                      tightVerticalClip: true,
                      clipBounds: clip,
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _BubbleUnderlayPainter extends CustomPainter {
  const _BubbleUnderlayPainter({
    required this.pillRect,
    required this.borderRadius,
    required this.visibility,
    required this.isDarkGlass,
    required this.destructive,
    required this.underlayOnly,
    this.tintColor,
    this.clipBounds,
  });

  final Rect pillRect;
  final double borderRadius;
  final double visibility;
  final bool isDarkGlass;
  final Color? tintColor;
  final bool destructive;
  final Rect? clipBounds;
  final bool underlayOnly;

  @override
  void paint(Canvas canvas, Size size) {
    if (visibility <= 0.005 || pillRect.isEmpty) return;

    if (clipBounds != null) {
      canvas.save();
      canvas.clipRect(clipBounds!);
    }

    final maxR = pillRect.shortestSide * 0.5;
    final r = Radius.circular(math.min(borderRadius, maxR));
    final rrect = RRect.fromRectAndRadius(pillRect, r);

    final Color fillColor;
    if (destructive) {
      fillColor = const Color(0xFFFF453A).withValues(alpha: 0.18 * visibility);
    } else if (tintColor != null) {
      fillColor = tintColor!.withValues(alpha: tintColor!.a * visibility);
    } else {
      final base = isDarkGlass ? Colors.white : const Color(0xFF0F172A);
      final alpha = underlayOnly
          ? (isDarkGlass ? 0.13 : 0.085)
          : (isDarkGlass ? 0.11 : 0.07);
      fillColor = base.withValues(alpha: alpha * visibility);
    }

    canvas.drawRRect(
      rrect,
      Paint()
        ..isAntiAlias = true
        ..color = fillColor,
    );

    if (destructive || underlayOnly) {
      final strokeColor = destructive
          ? const Color(0xFFFF453A).withValues(alpha: 0.34 * visibility)
          : Colors.white.withValues(
              alpha: (isDarkGlass ? 0.22 : 0.48) * visibility,
            );
      canvas.drawRRect(
        rrect.deflate(0.45),
        Paint()
          ..isAntiAlias = true
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.85
          ..color = strokeColor,
      );
    }

    if (clipBounds != null) {
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_BubbleUnderlayPainter oldDelegate) =>
      oldDelegate.pillRect != pillRect ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.visibility != visibility ||
      oldDelegate.isDarkGlass != isDarkGlass ||
      oldDelegate.tintColor != tintColor ||
      oldDelegate.destructive != destructive ||
      oldDelegate.clipBounds != clipBounds ||
      oldDelegate.underlayOnly != underlayOnly;
}

/// Interactive wrapper that automatically registers hover, press, and optional
/// proximity icon scale with the nearest enclosing [LiquidBubbleSurface].
class LiquidBubbleItem extends StatefulWidget {
  const LiquidBubbleItem({
    required this.id,
    required this.borderRadius,
    required this.child,
    this.enabled = true,
    this.tintColor,
    this.destructive = false,
    this.expansion = EdgeInsets.zero,
    this.hoverScale = 1.0,
    this.cursor = SystemMouseCursors.click,
    this.onHoverChanged,
    this.onTap,
    this.onDoubleTap,
    this.onSecondaryTap,
    this.onSecondaryTapUp,
    this.onTapDown,
    this.onTapUp,
    this.onTapCancel,
    this.elastic = true,
    this.elasticMaxGrowth = 5.0,
    super.key,
  });

  final Object id;
  final double borderRadius;
  final Widget child;
  final bool enabled;
  final Color? tintColor;
  final bool destructive;
  final EdgeInsets expansion;
  final double hoverScale;
  final MouseCursor cursor;
  final ValueChanged<bool>? onHoverChanged;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onSecondaryTap;
  final GestureTapUpCallback? onSecondaryTapUp;
  final GestureTapDownCallback? onTapDown;
  final GestureTapUpCallback? onTapUp;
  final VoidCallback? onTapCancel;
  final bool elastic;
  final double elasticMaxGrowth;

  @override
  State<LiquidBubbleItem> createState() => _LiquidBubbleItemState();
}

class _LiquidBubbleItemState extends State<LiquidBubbleItem> {
  bool _hovered = false;
  LiquidBubbleController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller = _LiquidBubbleHostScope.maybeOf(context)?.controller;
  }

  @override
  void didUpdateWidget(covariant LiquidBubbleItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_hovered &&
        (!widget.enabled ||
            oldWidget.id != widget.id ||
            oldWidget.tintColor != widget.tintColor ||
            oldWidget.destructive != widget.destructive)) {
      if (!widget.enabled) {
        _hovered = false;
        _controller?.clearHover(oldWidget.id);
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _hovered) {
            _reportHover();
          }
        });
      }
    }
  }

  @override
  void dispose() {
    if (_hovered) {
      _controller?.clearHover(widget.id);
    }
    super.dispose();
  }

  void _reportHover() {
    if (!widget.enabled) return;
    _controller?.hoverContext(
      widget.id,
      context,
      borderRadius: widget.borderRadius,
      tintColor: widget.tintColor,
      destructive: widget.destructive,
      expansion: widget.expansion,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      return widget.child;
    }

    Widget content = widget.child;
    if (widget.hoverScale > 1.001) {
      content = AnimatedScale(
        scale: _hovered ? widget.hoverScale : 1.0,
        duration: const Duration(milliseconds: 160),
        curve: PrismMotion.hoverCurve,
        child: content,
      );
    }
    if (widget.elastic) {
      content = PrismElastic(
        maxGrowth: widget.elasticMaxGrowth,
        child: content,
      );
    }

    return MouseRegion(
      cursor: widget.cursor,
      onEnter: (_) {
        setState(() => _hovered = true);
        _reportHover();
        widget.onHoverChanged?.call(true);
      },
      onHover: (_) {
        // Re-sync in case a scrollable container moved beneath the pointer.
        if (_controller?.hoverId == widget.id) {
          _reportHover();
        }
      },
      onExit: (_) {
        setState(() => _hovered = false);
        _controller?.clearHover(widget.id);
        widget.onHoverChanged?.call(false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) {
          _controller?.setPressed(true);
          widget.onTapDown?.call(d);
        },
        onTapCancel: () {
          _controller?.setPressed(false);
          widget.onTapCancel?.call();
        },
        onTapUp: (d) {
          _controller?.setPressed(false);
          widget.onTapUp?.call(d);
        },
        onTap: widget.onTap,
        onDoubleTap: widget.onDoubleTap,
        onSecondaryTap: widget.onSecondaryTap,
        onSecondaryTapUp: widget.onSecondaryTapUp,
        child: content,
      ),
    );
  }
}
