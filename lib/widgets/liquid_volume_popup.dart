import 'package:flutter/gestures.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_popup_unfold.dart';
import 'liquid_popup_surface.dart';

/// Floating Liquid Glass volume HUD with prism_ui popup unfold spring and
/// zero-lag single-pass [LiquidPopupGlassPlate].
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
    this.enablePopupJellyAnimation = true,
    super.key,
  });

  static const double popupWidth = 204.0;
  static const double popupHeight = 50.0;
  static const double popupRadius = 24.0;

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
  final bool enablePopupJellyAnimation;
  final ValueChanged<double> onScrollDelta;
  final VoidCallback onDragStart;
  final ValueChanged<double> onSliderChanged;
  final VoidCallback onDragEnd;
  final VoidCallback onDismissed;

  @override
  State<LiquidVolumePopup> createState() => _LiquidVolumePopupState();
}

class _LiquidVolumePopupState extends State<LiquidVolumePopup> {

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

    final content = SizedBox(
      width: resolvedWidth,
      height: resolvedHeight,
      child: needsScale
          ? FittedBox(fit: BoxFit.contain, child: popupBody)
          : popupBody,
    );

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: (event) {
        if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
          widget.onScrollDelta(event.scrollDelta.dy < 0 ? 0.04 : -0.04);
        }
      },
      child: PrismPopupUnfold(
        width: resolvedWidth,
        height: resolvedHeight,
        radius: resolvedRadius,
        visible: widget.visible,
        jelly: widget.enablePopupJellyAnimation,
        onDismissed: widget.onDismissed,
        surfaceBuilder: (PrismPopupMorphFrame frame) {
          return LiquidPopupGlassPlate(
            width: frame.rect.width,
            height: frame.rect.height,
            radius: frame.radius,
            isDarkGlass: widget.isDarkGlass,
            glassSettings: layerSettings,
            backdrop: widget.backdrop,
            popupLeft: widget.popupLeft == null
                ? null
                : widget.popupLeft! + frame.rect.left,
            popupTop: widget.popupTop == null
                ? null
                : widget.popupTop! + frame.rect.top,
            rimAlphaLight: 0.46,
            rimAlphaDark: 0.20,
            rimWidth: 0.9,
          );
        },
        child: content,
      ),
    );
  }
}
