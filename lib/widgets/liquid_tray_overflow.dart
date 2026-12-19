import 'dart:math' as math;

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import 'liquid_popup_surface.dart';

/// Compact floating Liquid Glass System Tray Overflow panel matching Windows 11's
/// native overflow tray proportions (36x36 tiles, crisp 16x16 SM_CXSMICON icons),
/// with unclipped native floating tooltips, snappy liquid pop animation, and
/// right-click keep-alive support.
class LiquidTrayOverflowPanel extends StatefulWidget {
  const LiquidTrayOverflowPanel({
    required this.isDarkGlass,
    required this.items,
    required this.iconAtlasTextureId,
    required this.iconAtlasCols,
    required this.iconAtlasRows,
    required this.onInteractIcon,
    required this.onOpenNativeTray,
    this.onRefreshTray,
    this.onHoverTooltip,
    this.onHideTooltip,
    this.glassSettings,
    this.targetWidth,
    this.targetHeight,
    this.targetRadius,
    this.uipiNotice,
    super.key,
  });

  static const double tileSize = 36.0;
  static const double tileGap = 2.0;
  static const double padH = 7.0;
  static const double padTop = 5.0;
  static const double padBottom = 7.0;
  static const double headerHeight = 18.0;
  static const double panelRadius = 15.0;

  static int columnsForCount(int count) {
    if (count <= 0) return 4;
    if (count <= 4) return math.max(4, count);
    return 5;
  }

  static double widthForCount(int count) {
    final cols = columnsForCount(count);
    return cols * tileSize + (cols - 1) * tileGap + padH * 2;
  }

  static double heightForCount(int count, {bool hasNotice = false}) {
    final cols = columnsForCount(count);
    final rows = count <= 0 ? 1 : ((count + cols - 1) ~/ cols).clamp(1, 4);
    return padTop +
        headerHeight +
        4.0 +
        rows * tileSize +
        math.max(0, rows - 1) * tileGap +
        padBottom +
        (hasNotice ? 22.0 : 0.0);
  }

  final bool isDarkGlass;
  final LiquidGlassSettings? glassSettings;
  final List<TrayIconItem> items;
  final int iconAtlasTextureId;
  final int iconAtlasCols;
  final int iconAtlasRows;
  final double? targetWidth;
  final double? targetHeight;
  final double? targetRadius;
  final String? uipiNotice;
  final void Function(TrayIconItem item, String action) onInteractIcon;
  final VoidCallback onOpenNativeTray;
  final VoidCallback? onRefreshTray;
  final void Function(String text, double anchorX, double anchorY)?
      onHoverTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<LiquidTrayOverflowPanel> createState() =>
      _LiquidTrayOverflowPanelState();
}

class _LiquidTrayOverflowPanelState extends State<LiquidTrayOverflowPanel> {
  @override
  void dispose() {
    widget.onHideTooltip?.call();
    super.dispose();
  }

  Widget _buildAtlasIcon(TrayIconItem item, Color fg) {
    final cols = widget.iconAtlasCols;
    final rows = widget.iconAtlasRows;
    // Exact native Windows SM_CXSMICON logical size (16px = 24px @ 150% DPI)
    const size = 16.0;
    if (widget.iconAtlasTextureId >= 0 &&
        item.iconSlot >= 0 &&
        cols > 0 &&
        rows > 0 &&
        item.iconSlot < cols * rows) {
      final col = item.iconSlot % cols;
      final row = item.iconSlot ~/ cols;
      return SizedBox(
        width: size,
        height: size,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: -col * size,
              top: -row * size,
              width: size * cols,
              height: size * rows,
              child: Texture(
                textureId: widget.iconAtlasTextureId,
                filterQuality: FilterQuality.high,
              ),
            ),
          ],
        ),
      );
    }
    return Icon(Icons.apps_rounded, size: 16, color: fg.withValues(alpha: 0.85));
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDarkGlass;
    final fg = isDark
        ? Colors.white.withValues(alpha: 0.96)
        : const Color(0xFF0D1117);
    final subFg = isDark
        ? Colors.white.withValues(alpha: 0.68)
        : const Color(0xFF0D1117).withValues(alpha: 0.64);
    const accent = Color(0xFF0A84FF);
    final layerSettings = widget.glassSettings ?? const LiquidGlassSettings();

    final hasNotice =
        widget.uipiNotice != null && widget.uipiNotice!.isNotEmpty;
    final cols = LiquidTrayOverflowPanel.columnsForCount(widget.items.length);
    final baseWidth = LiquidTrayOverflowPanel.widthForCount(widget.items.length);
    final baseHeight = LiquidTrayOverflowPanel.heightForCount(
      widget.items.length,
      hasNotice: hasNotice,
    );
    final resolvedWidth = widget.targetWidth ?? baseWidth;
    final resolvedHeight = widget.targetHeight ?? baseHeight;
    final resolvedRadius =
        widget.targetRadius ?? LiquidTrayOverflowPanel.panelRadius;
    final needsScale = (resolvedWidth - baseWidth).abs() > 0.5 ||
        (resolvedHeight - baseHeight).abs() > 0.5;

    final panelBody = SizedBox(
      width: baseWidth,
      height: baseHeight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          LiquidTrayOverflowPanel.padH,
          LiquidTrayOverflowPanel.padTop,
          LiquidTrayOverflowPanel.padH,
          LiquidTrayOverflowPanel.padBottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: LiquidTrayOverflowPanel.headerHeight,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (widget.onRefreshTray != null) ...[
                    _HeaderIconAction(
                      icon: Icons.refresh_rounded,
                      tooltip: '重新同步托盘图标',
                      isDark: isDark,
                      fg: subFg,
                      accent: accent,
                      onTap: () {
                        widget.onHideTooltip?.call();
                        widget.onRefreshTray!();
                      },
                      onHoverTooltip: widget.onHoverTooltip,
                      onHideTooltip: widget.onHideTooltip,
                    ),
                    const SizedBox(width: 4),
                  ],
                  _NativeTrayFallbackButton(
                    isDark: isDark,
                    fg: subFg,
                    accent: accent,
                    onTap: () {
                      widget.onHideTooltip?.call();
                      widget.onOpenNativeTray();
                    },
                    onHoverTooltip: widget.onHoverTooltip,
                    onHideTooltip: widget.onHideTooltip,
                  ),
                ],
              ),
            ),
            if (hasNotice) ...[
              const SizedBox(height: 3),
              Text(
                widget.uipiNotice!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFFFF9F0A),
                  fontSize: 9.8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 4),
            Expanded(
              child: widget.items.isEmpty
                  ? Center(
                      child: Text(
                        '暂无隐藏图标',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: subFg, fontSize: 10.5),
                      ),
                    )
                  : GridView.builder(
                      padding: EdgeInsets.zero,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        mainAxisSpacing: LiquidTrayOverflowPanel.tileGap,
                        crossAxisSpacing: LiquidTrayOverflowPanel.tileGap,
                        childAspectRatio: 1.0,
                      ),
                      itemCount: widget.items.length,
                      itemBuilder: (context, idx) {
                        final item = widget.items[idx];
                        return _TrayIconTile(
                          item: item,
                          isDark: isDark,
                          icon: _buildAtlasIcon(item, fg),
                          onHoverTooltip: widget.onHoverTooltip,
                          onHideTooltip: widget.onHideTooltip,
                          onLeftClick: () {
                            widget.onHideTooltip?.call();
                            widget.onInteractIcon(item, 'leftClick');
                          },
                          onDoubleClick: () {
                            widget.onHideTooltip?.call();
                            widget.onInteractIcon(item, 'doubleClick');
                          },
                          onRightClick: () {
                            widget.onHideTooltip?.call();
                            widget.onInteractIcon(item, 'rightClick');
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );

    return LiquidPopupShell(
      motion: LiquidPopupMotion.bouncyPop,
      width: resolvedWidth,
      height: resolvedHeight,
      radius: resolvedRadius,
      isDarkGlass: isDark,
      glassSettings: layerSettings,
      alignment: Alignment.bottomCenter,
      rimWidth: 0.85,
      child: needsScale
          ? FittedBox(fit: BoxFit.contain, child: panelBody)
          : panelBody,
    );
  }
}

class _HeaderIconAction extends StatefulWidget {
  const _HeaderIconAction({
    required this.icon,
    required this.tooltip,
    required this.isDark,
    required this.fg,
    required this.accent,
    required this.onTap,
    this.onHoverTooltip,
    this.onHideTooltip,
  });

  final IconData icon;
  final String tooltip;
  final bool isDark;
  final Color fg;
  final Color accent;
  final VoidCallback onTap;
  final void Function(String text, double anchorX, double anchorY)?
      onHoverTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<_HeaderIconAction> createState() => _HeaderIconActionState();
}

class _HeaderIconActionState extends State<_HeaderIconAction> {
  bool _hovered = false;

  void _reportHover() {
    final cb = widget.onHoverTooltip;
    if (cb == null) return;
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      final topCenter = box.localToGlobal(Offset(box.size.width * 0.5, 0.0));
      cb(widget.tooltip, topCenter.dx, topCenter.dy);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hovered = true);
        _reportHover();
      },
      onExit: (_) {
        setState(() => _hovered = false);
        widget.onHideTooltip?.call();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 18,
          height: 16,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _hovered
                ? widget.accent.withValues(alpha: 0.16)
                : (widget.isDark ? Colors.white : const Color(0xFF0F172A))
                    .withValues(alpha: widget.isDark ? 0.08 : 0.05),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Icon(
            widget.icon,
            size: 11.0,
            color: _hovered ? widget.accent : widget.fg,
          ),
        ),
      ),
    );
  }
}

class _NativeTrayFallbackButton extends StatefulWidget {
  const _NativeTrayFallbackButton({
    required this.isDark,
    required this.fg,
    required this.accent,
    required this.onTap,
    this.onHoverTooltip,
    this.onHideTooltip,
  });

  final bool isDark;
  final Color fg;
  final Color accent;
  final VoidCallback onTap;
  final void Function(String text, double anchorX, double anchorY)?
      onHoverTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<_NativeTrayFallbackButton> createState() =>
      _NativeTrayFallbackButtonState();
}

class _NativeTrayFallbackButtonState extends State<_NativeTrayFallbackButton> {
  bool _hovered = false;

  void _reportHover() {
    final cb = widget.onHoverTooltip;
    if (cb == null) return;
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      final topCenter = box.localToGlobal(Offset(box.size.width * 0.5, 0.0));
      cb('打开原生系统托盘（管理员程序兜底）', topCenter.dx, topCenter.dy);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hovered = true);
        _reportHover();
      },
      onExit: (_) {
        setState(() => _hovered = false);
        widget.onHideTooltip?.call();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: _hovered
                ? widget.accent.withValues(alpha: 0.16)
                : (widget.isDark ? Colors.white : const Color(0xFF0F172A))
                    .withValues(alpha: widget.isDark ? 0.08 : 0.05),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.open_in_new_rounded,
                size: 10.0,
                color: _hovered ? widget.accent : widget.fg,
              ),
              const SizedBox(width: 2.5),
              Text(
                '原生托盘',
                style: TextStyle(
                  color: _hovered ? widget.accent : widget.fg,
                  fontSize: 9.6,
                  fontWeight: FontWeight.w600,
                  height: 1.0,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrayIconTile extends StatefulWidget {
  const _TrayIconTile({
    required this.item,
    required this.isDark,
    required this.icon,
    required this.onLeftClick,
    required this.onDoubleClick,
    required this.onRightClick,
    this.onHoverTooltip,
    this.onHideTooltip,
  });

  final TrayIconItem item;
  final bool isDark;
  final Widget icon;
  final VoidCallback onLeftClick;
  final VoidCallback onDoubleClick;
  final VoidCallback onRightClick;
  final void Function(String text, double anchorX, double anchorY)?
      onHoverTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<_TrayIconTile> createState() => _TrayIconTileState();
}

class _TrayIconTileState extends State<_TrayIconTile> {
  bool _hovered = false;
  bool _pressed = false;

  void _reportHover() {
    final cb = widget.onHoverTooltip;
    if (cb == null) return;
    final tip = widget.item.tooltip.trim();
    if (tip.isEmpty) return;
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      final topCenter = box.localToGlobal(Offset(box.size.width * 0.5, 0.0));
      cb(tip, topCenter.dx, topCenter.dy);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pillBase = widget.isDark ? Colors.white : const Color(0xFF0F172A);
    final bg = _pressed
        ? pillBase.withValues(alpha: widget.isDark ? 0.22 : 0.14)
        : (_hovered
            ? pillBase.withValues(alpha: widget.isDark ? 0.14 : 0.09)
            : Colors.transparent);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hovered = true);
        _reportHover();
      },
      onExit: (_) {
        setState(() {
          _hovered = false;
          _pressed = false;
        });
        widget.onHideTooltip?.call();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: () {
          setState(() => _pressed = false);
          widget.onLeftClick();
        },
        onDoubleTap: () {
          setState(() => _pressed = false);
          widget.onDoubleClick();
        },
        onSecondaryTapUp: (_) {
          setState(() => _pressed = false);
          widget.onRightClick();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(9),
            border: _hovered
                ? Border.all(
                    color: Colors.white.withValues(
                      alpha: widget.isDark ? 0.20 : 0.50,
                    ),
                    width: 0.7,
                  )
                : null,
          ),
          child: widget.icon,
        ),
      ),
    );
  }
}
