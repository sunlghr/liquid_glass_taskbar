import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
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

/// Compact floating Liquid Glass context menu whose glass backdrop plate is
/// isolated from its crisp direct-rendered foreground text & hover pill.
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
  int? _hoveredIndex;
  bool _pressed = false;
  double _targetAlignY = -1.0;

  int _indexFromDy(double dy) {
    final local = dy - LiquidTaskbarContextMenu.inset;
    return (local / LiquidTaskbarContextMenu.rowHeight)
        .floor()
        .clamp(0, widget.items.length - 1);
  }

  double _alignForIndex(int index) {
    final count = widget.items.length;
    if (count <= 1) return 0.0;
    return -1.0 + (2.0 * index) / (count - 1);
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
    final pillBase =
        widget.isDarkGlass ? const Color(0xFFFFFFFF) : const Color(0xFF0F172A);
    final layerSettings = widget.glassSettings ?? widget.tuning.toBarSettings();

    final interactiveBody = SizedBox(
      width: baseWidth,
      height: baseHeight,
      child: Padding(
        padding: const EdgeInsets.all(LiquidTaskbarContextMenu.inset),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (e) {
            final idx = _indexFromDy(e.localPosition.dy);
            setState(() {
              _hoveredIndex = idx;
              _targetAlignY = _alignForIndex(idx);
            });
          },
          onHover: (e) {
            final idx = _indexFromDy(e.localPosition.dy);
            if (_hoveredIndex != idx) {
              setState(() {
                _hoveredIndex = idx;
                _targetAlignY = _alignForIndex(idx);
              });
            }
          },
          onExit: (_) {
            setState(() {
              _hoveredIndex = null;
              _pressed = false;
            });
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) {
              final idx = _indexFromDy(d.localPosition.dy);
              setState(() {
                _hoveredIndex = idx;
                _targetAlignY = _alignForIndex(idx);
                _pressed = true;
              });
            },
            onTapCancel: () => setState(() => _pressed = false),
            onTapUp: (d) {
              final idx = _indexFromDy(d.localPosition.dy);
              setState(() => _pressed = false);
              items[idx].onTap();
            },
            child: VelocitySpringBuilder(
              value: _targetAlignY,
              active: false,
              springWhenActive: GlassSpring.interactive(),
              springWhenReleased: GlassSpring.snappy(
                duration: const Duration(milliseconds: 280),
              ),
              builder: (context, alignY, velocity, _) {
                final hoverTarget = _hoveredIndex != null ? 1.0 : 0.0;
                final stretchY = widget.tuning.enableJellyPhysics
                    ? (1.0 + (velocity.abs() * 0.032).clamp(0.0, 0.13))
                    : 1.0;
                final squashX = widget.tuning.enableJellyPhysics
                    ? (1.0 - (velocity.abs() * 0.014).clamp(0.0, 0.05))
                    : 1.0;

                return SpringBuilder(
                  spring: GlassSpring.snappy(
                    duration: const Duration(milliseconds: 210),
                  ),
                  value: hoverTarget,
                  builder: (context, visibility, _) {
                    final vis = visibility.clamp(0.0, 1.0);
                    final pressScale = _pressed ? 0.97 : 1.0;
                    final hoveredFloat = items.length <= 1
                        ? 0.0
                        : ((alignY + 1.0) * 0.5) * (items.length - 1);
                    final activeIsDestructive = _hoveredIndex != null &&
                        items[_hoveredIndex!].destructive;
                    final activePillBase =
                        activeIsDestructive ? destructiveColor : pillBase;

                    return Stack(
                      children: [
                        // Gliding Liquid Glass hover pill with jelly squash/stretch
                        if (vis > 0.01)
                          Align(
                            alignment: Alignment(0.0, alignY),
                            child: Transform.scale(
                              scaleX: squashX * pressScale,
                              scaleY: stretchY * pressScale,
                              child: Container(
                                height: LiquidTaskbarContextMenu.rowHeight,
                                decoration: BoxDecoration(
                                  color: activePillBase.withValues(
                                    alpha: (activeIsDestructive
                                            ? 0.18
                                            : (widget.isDarkGlass
                                                ? 0.16
                                                : 0.09)) *
                                        vis,
                                  ),
                                  borderRadius: BorderRadius.circular(11),
                                  border: Border.all(
                                    color: (activeIsDestructive
                                            ? destructiveColor
                                            : Colors.white)
                                        .withValues(
                                      alpha: (activeIsDestructive
                                              ? 0.34
                                              : (widget.isDarkGlass
                                                  ? 0.24
                                                  : 0.44)) *
                                          vis,
                                    ),
                                    width: 0.75,
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // Compact menu rows with subtle proximity lift
                        Column(
                          mainAxisSize: MainAxisSize.max,
                          children: [
                            for (var i = 0; i < items.length; i++)
                              Expanded(
                                child: _buildRow(
                                  item: items[i],
                                  fg: fg,
                                  accent: items[i].destructive
                                      ? destructiveColor
                                      : accent,
                                  proximity: vis *
                                      (1.0 - (hoveredFloat - i).abs())
                                          .clamp(0.0, 1.0),
                                ),
                              ),
                          ],
                        ),
                      ],
                    );
                  },
                );
              },
            ),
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
    required double proximity,
  }) {
    final iconColor = Color.lerp(fg.withValues(alpha: 0.88), accent, proximity);
    final textColor = item.destructive
        ? Color.lerp(fg, accent, proximity)
        : fg;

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
                fontWeight:
                    proximity > 0.5 ? FontWeight.w600 : FontWeight.w500,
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
