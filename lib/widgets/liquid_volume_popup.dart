import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import 'liquid_popup_surface.dart';

/// Floating Liquid Glass volume HUD with lively elastic spring bloom
/// (`GlassSpring.bouncy`) and zero-lag single-pass [LiquidPopupGlassPlate].
class LiquidVolumePopup extends StatefulWidget {
  const LiquidVolumePopup({
    required this.visible,
    required this.volume,
    required this.muted,
    required this.isDragging,
    required this.isDarkGlass,
    required this.onScrollDelta,
    required this.onDragStart,
    required this.onSliderChanged,
    required this.onDragEnd,
    required this.onDismissed,
    this.glassSettings,
    this.backdrop,
    this.popupLeft,
    this.popupTop,
    this.scale = 1.0,
    super.key,
  });

  static const double popupWidth = 204.0;
  static const double popupHeight = 50.0;
  static const double popupRadius = 22.0;

  final bool visible;
  final double volume;
  final bool muted;
  final bool isDragging;
  final bool isDarkGlass;
  final LiquidGlassSettings? glassSettings;
  final BackdropInfo? backdrop;
  final double? popupLeft;
  final double? popupTop;
  final double scale;
  final ValueChanged<double> onScrollDelta;
  final VoidCallback onDragStart;
  final ValueChanged<double> onSliderChanged;
  final VoidCallback onDragEnd;
  final VoidCallback onDismissed;

  @override
  State<LiquidVolumePopup> createState() => _LiquidVolumePopupState();
}

class _LiquidVolumePopupState extends State<LiquidVolumePopup>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );

  static final SpringDescription _openSpring = GlassSpring.bouncy(
    duration: const Duration(milliseconds: 340),
  );
  static final SpringDescription _closeSpring = GlassSpring.smooth(
    duration: const Duration(milliseconds: 200),
  );

  @override
  void initState() {
    super.initState();
    _ctrl.addStatusListener(_handleAnimationStatus);
    if (widget.visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.visible) {
          _ctrl.animateWith(SpringSimulation(_openSpring, 0.0, 1.0, 0.0));
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant LiquidVolumePopup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !oldWidget.visible) {
      _ctrl.animateWith(
        SpringSimulation(_openSpring, _ctrl.value, 1.0, _ctrl.velocity),
      );
    } else if (!widget.visible && oldWidget.visible) {
      _ctrl.animateWith(
        SpringSimulation(_closeSpring, _ctrl.value, 0.0, _ctrl.velocity),
      );
    }
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (!widget.visible &&
        (status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) &&
        _ctrl.value <= 0.02) {
      widget.onDismissed();
    }
  }

  @override
  void dispose() {
    _ctrl.removeStatusListener(_handleAnimationStatus);
    _ctrl.dispose();
    super.dispose();
  }

  IconData _volumeIcon(double volume, bool muted) {
    if (muted || volume <= 0.005) {
      return Icons.volume_off_rounded;
    }
    if (volume < 0.45) {
      return Icons.volume_down_rounded;
    }
    return Icons.volume_up_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final displayedVol = widget.muted ? 0.0 : widget.volume.clamp(0.0, 1.0);
    final fg = widget.isDarkGlass
        ? Colors.white.withValues(alpha: 0.96)
        : const Color(0xFF0D1117);
    final accent =
        widget.isDarkGlass ? const Color(0xFF60A5FA) : const Color(0xFF0A84FF);
    final inactiveTrack = widget.isDarkGlass
        ? Colors.white.withValues(alpha: 0.22)
        : const Color(0xFF0F172A).withValues(alpha: 0.16);
    final layerSettings = widget.glassSettings ?? const LiquidGlassSettings();
    final scale = widget.scale.clamp(0.75, 1.25);
    final resolvedWidth = LiquidVolumePopup.popupWidth * scale;
    final resolvedHeight = LiquidVolumePopup.popupHeight * scale;
    final resolvedRadius =
        (LiquidVolumePopup.popupRadius * scale).clamp(10.0, 34.0);
    final needsScale = (scale - 1.0).abs() > 0.005;

    final popupBody = SizedBox(
      width: LiquidVolumePopup.popupWidth,
      height: LiquidVolumePopup.popupHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13),
        child: Row(
          children: [
            Icon(
              _volumeIcon(displayedVol, widget.muted),
              size: 16,
              color: (widget.muted || displayedVol <= 0.005)
                  ? const Color(0xFFFF453A)
                  : fg,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: GlassSlider(
                value: displayedVol,
                min: 0.0,
                max: 1.0,
                trackHeight: 5.5,
                thumbRadius: 9.0,
                activeColor: accent,
                inactiveColor: inactiveTrack,
                thumbColor: Colors.white,
                thumbShadow: const [],
                useOwnLayer: false,
                quality: GlassQuality.standard,
                onChangeStart: (_) => widget.onDragStart(),
                onChanged: widget.onSliderChanged,
                onChangeEnd: (_) => widget.onDragEnd(),
              ),
            ),
            const SizedBox(width: 7),
            SizedBox(
              width: 34,
              child: Text(
                '${(displayedVol * 100).round()}%',
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: fg,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  height: 1.0,
                  fontFeatures: const [
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final popupSurface = RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: LiquidPopupGlassPlate(
              width: resolvedWidth,
              height: resolvedHeight,
              radius: resolvedRadius,
              isDarkGlass: widget.isDarkGlass,
              glassSettings: layerSettings,
              backdrop: widget.backdrop,
              popupLeft: widget.popupLeft,
              popupTop: widget.popupTop,
              rimAlphaLight: 0.46,
              rimAlphaDark: 0.20,
              rimWidth: 0.9,
            ),
          ),
          ClipPath(
            clipper: ShapeBorderClipper(
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(resolvedRadius),
              ),
            ),
            child: needsScale
                ? FittedBox(fit: BoxFit.contain, child: popupBody)
                : popupBody,
          ),
        ],
      ),
    );

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: (event) {
        if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
          widget.onScrollDelta(event.scrollDelta.dy < 0 ? 0.04 : -0.04);
        }
      },
      child: SizedBox(
        width: resolvedWidth,
        height: resolvedHeight,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, child) {
            final v = _ctrl.value;
            final dy = ((1.0 - v) * 14.0).clamp(0.0, 20.0);
            final sx = (0.92 + 0.08 * v).clamp(0.86, 1.002);
            final sy = (0.84 + 0.16 * v).clamp(0.80, 1.002);
            final opacity = widget.visible
                ? Curves.easeOut.transform((v * 1.45).clamp(0.0, 1.0))
                : Curves.easeIn.transform(v.clamp(0.0, 1.0));
            return Opacity(
              opacity: opacity,
              child: Transform.translate(
                offset: Offset(0, dy),
                child: Transform.scale(
                  scaleX: sx,
                  scaleY: sy,
                  alignment: Alignment.bottomCenter,
                  child: child,
                ),
              ),
            );
          },
          child: popupSurface,
        ),
      ),
    );
  }
}
