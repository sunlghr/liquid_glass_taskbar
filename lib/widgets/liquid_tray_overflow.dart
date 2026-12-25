import 'dart:math' as math;

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import 'liquid_bubble_lens.dart';
import 'liquid_popup_surface.dart';

/// Compact floating Liquid Glass System Tray Overflow panel matching Windows 11's
/// native overflow tray proportions (36x36 tiles, crisp 16x16 SM_CXSMICON icons),
/// with 2D refractive bubble lens glide, unclipped native floating tooltips,
/// snappy liquid pop animation, and right-click keep-alive support.
class LiquidTrayOverflowPanel extends StatefulWidget {
  const LiquidTrayOverflowPanel({
    required this.isDarkGlass,
    required this.items,
    required this.iconAtlasTextureId,
    required this.iconAtlasCols,
    required this.iconAtlasRows,
    required this.onInteractIcon,
    this.onInteractIconAt,
    this.onOpenNativeTray,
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
  static const double padV = 7.0;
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
    return padV * 2 +
        rows * tileSize +
        math.max(0, rows - 1) * tileGap +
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
  final void Function(
    TrayIconItem item,
    String action,
    Rect tileGlobalRect,
    Offset tapGlobalPos,
  )? onInteractIconAt;
  final VoidCallback? onOpenNativeTray;
  final VoidCallback? onRefreshTray;
  final void Function(String text, double anchorX, double anchorY)?
      onHoverTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<LiquidTrayOverflowPanel> createState() =>
      _LiquidTrayOverflowPanelState();
}

class _LiquidTrayOverflowPanelState extends State<LiquidTrayOverflowPanel> {
  final LiquidBubbleController _bubbleCtrl = LiquidBubbleController();

  @override
  void dispose() {
    widget.onHideTooltip?.call();
    _bubbleCtrl.dispose();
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

  void _dispatchInteract(
    TrayIconItem item,
    String action,
    Rect tileGlobalRect,
    Offset tapGlobalPos,
  ) {
    widget.onHideTooltip?.call();
    if (widget.onInteractIconAt != null) {
      widget.onInteractIconAt!(item, action, tileGlobalRect, tapGlobalPos);
    } else {
      widget.onInteractIcon(item, action);
    }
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
        padding: const EdgeInsets.symmetric(
          horizontal: LiquidTrayOverflowPanel.padH,
          vertical: LiquidTrayOverflowPanel.padV,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasNotice) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Text(
                  widget.uipiNotice!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFFFF9F0A),
                    fontSize: 10.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            Expanded(
              child: widget.items.isEmpty
                  ? Center(
                      child: Text(
                        '暂无隐藏图标',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: subFg, fontSize: 10.5),
                      ),
                    )
                  : LiquidBubbleSurface(
                      controller: _bubbleCtrl,
                      isDarkGlass: isDark,
                      preset: LiquidBubblePreset.iconGrid,
                      child: GridView.builder(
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
                            icon: _buildAtlasIcon(item, fg),
                            onHoverTooltip: widget.onHoverTooltip,
                            onHideTooltip: widget.onHideTooltip,
                            onInteract: (action, tileRect, tapPos) =>
                                _dispatchInteract(
                              item,
                              action,
                              tileRect,
                              tapPos,
                            ),
                          );
                        },
                      ),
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

class _TrayIconTile extends StatefulWidget {
  const _TrayIconTile({
    required this.item,
    required this.icon,
    required this.onInteract,
    this.onHoverTooltip,
    this.onHideTooltip,
  });

  final TrayIconItem item;
  final Widget icon;
  final void Function(String action, Rect tileGlobalRect, Offset tapGlobalPos)
      onInteract;
  final void Function(String text, double anchorX, double anchorY)?
      onHoverTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<_TrayIconTile> createState() => _TrayIconTileState();
}

class _TrayIconTileState extends State<_TrayIconTile> {
  Rect _globalTileRect() {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      final tl = box.localToGlobal(Offset.zero);
      return tl & box.size;
    }
    return Rect.zero;
  }

  void _reportHover() {
    final cb = widget.onHoverTooltip;
    if (cb == null) return;
    final tip = widget.item.tooltip.trim();
    if (tip.isEmpty) return;
    final rect = _globalTileRect();
    if (!rect.isEmpty) {
      cb(tip, rect.center.dx, rect.top);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LiquidBubbleItem(
      id: widget.item.id,
      borderRadius: 10.0,
      expansion: const EdgeInsets.all(1.5),
      hoverScale: 1.10,
      onHoverChanged: (hovered) {
        if (hovered) {
          _reportHover();
        } else {
          widget.onHideTooltip?.call();
        }
      },
      onTapUp: (details) {
        final rect = _globalTileRect();
        widget.onInteract('leftClick', rect, details.globalPosition);
      },
      onDoubleTap: () {
        final rect = _globalTileRect();
        widget.onInteract('doubleClick', rect, rect.center);
      },
      onSecondaryTapUp: (details) {
        final rect = _globalTileRect();
        widget.onInteract('rightClick', rect, details.globalPosition);
      },
      child: Center(child: widget.icon),
    );
  }
}
