import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import 'liquid_bubble_lens.dart';
import 'liquid_popup_surface.dart';

class LiquidContextMenuAction {
  const LiquidContextMenuAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;
}

/// Compact floating Liquid Glass context menu powered by the unified analytic
/// SDF refractive [LiquidBubbleSurface] matching the main taskbar's droplet.
class LiquidTaskbarContextMenu extends StatefulWidget {
  const LiquidTaskbarContextMenu({
    required this.isDarkGlass,
    required this.tuning,
    required this.items,
    this.glassSettings,
    this.menuWidth = defaultWidth,
    this.targetWidth,
    this.targetHeight,
    this.targetRadius,
    super.key,
  });

  static const double defaultWidth = 158.0;
  static const double compactWidth = 148.0;
  static const double wideWidth = 170.0;
  static const double menuRadius = 15.0;
  static const double inset = 4.0;
  static const double rowHeight = 31.0;

  static double heightForCount(int count) => inset * 2 + rowHeight * count;

  /// Measures every menu label using the hovered bold style (`FontWeight.w600`,
  /// `letterSpacing: 0`) merged onto [Theme.of(context).textTheme.bodyMedium]
  /// so hover bolding never truncates any label at any system text scale.
  static double computeWidth(
    BuildContext context,
    List<LiquidContextMenuAction> items, {
    double minWidth = defaultWidth,
    double maxWidth = 260.0,
  }) {
    final baseStyle =
        (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0,
      height: 1.1,
    );
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection =
        Directionality.maybeOf(context) ?? TextDirection.ltr;
    double maxTextWidth = 0.0;
    final painter = TextPainter(
      maxLines: 1,
      textDirection: textDirection,
      textScaler: textScaler,
    );
    for (final item in items) {
      painter
        ..text = TextSpan(text: item.label, style: baseStyle)
        ..layout();
      if (painter.width > maxTextWidth) {
        maxTextWidth = painter.width;
      }
    }
    painter.dispose();
    // Horizontal overhead: outer inset*2 (8) + row horizontal padding (20) +
    // icon (15) + icon-text gap (8) + safety buffer (8).
    final requiredWidth =
        maxTextWidth.ceilToDouble() + inset * 2 + 20.0 + 15.0 + 8.0 + 8.0;
    return requiredWidth.clamp(minWidth, maxWidth).ceilToDouble();
  }

  final bool isDarkGlass;
  final GlassTuningConfig tuning;
  final LiquidGlassSettings? glassSettings;
  final List<LiquidContextMenuAction> items;
  final double menuWidth;
  final double? targetWidth;
  final double? targetHeight;
  final double? targetRadius;

  @override
  State<LiquidTaskbarContextMenu> createState() =>
      _LiquidTaskbarContextMenuState();
}

class _LiquidTaskbarContextMenuState extends State<LiquidTaskbarContextMenu> {
  final LiquidBubbleController _bubbleCtrl = LiquidBubbleController();
  int? _hoveredIndex;

  @override
  void dispose() {
    _bubbleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final baseWidth = widget.menuWidth;
    final baseHeight = LiquidTaskbarContextMenu.heightForCount(items.length);
    final resolvedWidth = widget.targetWidth ?? baseWidth;
    final resolvedHeight = widget.targetHeight ?? baseHeight;
    final resolvedRadius =
        widget.targetRadius ?? LiquidTaskbarContextMenu.menuRadius;
    final needsScale = (resolvedWidth - baseWidth).abs() > 0.5 ||
        (resolvedHeight - baseHeight).abs() > 0.5;
    final fg = widget.isDarkGlass
        ? Colors.white.withValues(alpha: 0.96)
        : const Color(0xFF0D1117);
    final accent =
        widget.isDarkGlass ? const Color(0xFF60A5FA) : const Color(0xFF0A84FF);
    const destructiveColor = Color(0xFFFF453A);
    final layerSettings = widget.glassSettings ?? widget.tuning.toBarSettings();

    final interactiveBody = SizedBox(
      width: baseWidth,
      height: baseHeight,
      child: Padding(
        padding: const EdgeInsets.all(LiquidTaskbarContextMenu.inset),
        child: LiquidBubbleSurface(
          controller: _bubbleCtrl,
          isDarkGlass: widget.isDarkGlass,
          tuning: widget.tuning,
          preset: LiquidBubblePreset.textRow,
          child: Column(
            mainAxisSize: MainAxisSize.max,
            children: [
              for (var i = 0; i < items.length; i++)
                Expanded(
                  child: LiquidBubbleItem(
                    id: i,
                    borderRadius: 11.0,
                    destructive: items[i].destructive,
                    onHoverChanged: (hovered) {
                      if (hovered) {
                        setState(() => _hoveredIndex = i);
                      } else if (_hoveredIndex == i) {
                        setState(() => _hoveredIndex = null);
                      }
                    },
                    onTap: items[i].onTap,
                    child: _buildRow(
                      item: items[i],
                      fg: fg,
                      accent:
                          items[i].destructive ? destructiveColor : accent,
                      hovered: _hoveredIndex == i,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    return LiquidPopupShell(
      motion: LiquidPopupMotion.bouncyPop,
      width: resolvedWidth,
      height: resolvedHeight,
      radius: resolvedRadius,
      isDarkGlass: widget.isDarkGlass,
      glassSettings: layerSettings,
      alignment: Alignment.bottomCenter,
      rimAlphaLight: 0.42,
      rimWidth: 0.85,
      child: GlassGlow(
        clipper: ShapeBorderClipper(
          shape: LiquidRoundedSuperellipse(
            borderRadius: resolvedRadius,
          ),
        ),
        glowColor: widget.isDarkGlass
            ? const Color(0x1CFFFFFF)
            : const Color(0x22FFFFFF),
        glowRadius: 0.95,
        glowOnTapOnly: true,
        hitTestBehavior: HitTestBehavior.translucent,
        child: needsScale
            ? FittedBox(
                fit: BoxFit.contain,
                child: interactiveBody,
              )
            : interactiveBody,
      ),
    );
  }

  Widget _buildRow({
    required LiquidContextMenuAction item,
    required Color fg,
    required Color accent,
    required bool hovered,
  }) {
    final iconColor = hovered ? accent : fg.withValues(alpha: 0.88);
    final textColor = item.destructive && hovered ? accent : fg;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        children: [
          Icon(item.icon, size: 15, color: iconColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: textColor,
                fontSize: 13,
                fontWeight: hovered ? FontWeight.w600 : FontWeight.w500,
                letterSpacing: 0,
                height: 1.1,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
