import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../services/native_bridge.dart';
import 'liquid_popup_surface.dart';

class WindowPreviewLayout {
  const WindowPreviewLayout({
    required this.isListMode,
    required this.unscaledWidth,
    required this.unscaledHeight,
    required this.cardWidth,
    required this.cardHeight,
    required this.windowCount,
  });

  final bool isListMode;
  final double unscaledWidth;
  final double unscaledHeight;
  final double cardWidth;
  final double cardHeight;
  final int windowCount;

  static const double outerPad = 10.0;
  static const double cardGap = 8.0;
  static const double cardInnerPad = 6.0;
  static const double headerHeight = 28.0;
  static const double headerThumbGap = 4.0;
  static const double thumbWellInset = 2.0;
  static const double panelRadius = 18.0;

  static const double singleCardWidth = 232.0;
  static const double defaultCardWidth = 216.0;
  static const double minCardWidth = 172.0;
  static const double singleCardHeight = 166.0;
  static const double multiCardHeight = 160.0;

  static const double listWidth = 286.0;
  static const double listRowHeight = 34.0;
  static const double listRowGap = 2.0;
  static const double maxListHeight = 396.0;

  static WindowPreviewLayout compute({
    required int windowCount,
    required double viewportWidth,
    required double popupScale,
  }) {
    final safeCount = math.max(1, windowCount);
    final safeScale = popupScale.clamp(0.75, 1.25);
    final maxUnscaledW =
        ((viewportWidth - 20.0) / safeScale).clamp(240.0, 1440.0);

    final neededMinW =
        outerPad * 2 + safeCount * minCardWidth + (safeCount - 1) * cardGap;

    if (neededMinW <= maxUnscaledW) {
      final preferredW =
          safeCount == 1 ? singleCardWidth : defaultCardWidth;
      final availW =
          (maxUnscaledW - outerPad * 2 - (safeCount - 1) * cardGap) /
              safeCount;
      final cardW = math.min(preferredW, availW).floorToDouble();
      final cardH = safeCount == 1 ? singleCardHeight : multiCardHeight;
      final totalW =
          outerPad * 2 + safeCount * cardW + (safeCount - 1) * cardGap;
      final totalH = outerPad * 2 + cardH;
      return WindowPreviewLayout(
        isListMode: false,
        unscaledWidth: totalW,
        unscaledHeight: totalH,
        cardWidth: cardW,
        cardHeight: cardH,
        windowCount: safeCount,
      );
    }

    final rowsH = safeCount * listRowHeight + (safeCount - 1) * listRowGap;
    final totalH = (outerPad * 2 + rowsH).clamp(54.0, maxListHeight);
    return WindowPreviewLayout(
      isListMode: true,
      unscaledWidth: listWidth,
      unscaledHeight: totalH,
      cardWidth: listWidth - outerPad * 2,
      cardHeight: listRowHeight,
      windowCount: safeCount,
    );
  }

  /// Exact unscaled thumbnail well rect for card [index] in card mode.
  Rect localThumbRect(int index) {
    final cardLeft = outerPad + index * (cardWidth + cardGap);
    const cardTop = outerPad;
    final left = cardLeft + cardInnerPad + thumbWellInset;
    final top =
        cardTop + cardInnerPad + headerHeight + headerThumbGap + thumbWellInset;
    final width =
        math.max(1.0, cardWidth - (cardInnerPad + thumbWellInset) * 2);
    final height = math.max(
      1.0,
      cardHeight -
          (cardInnerPad +
              headerHeight +
              headerThumbGap +
              cardInnerPad +
              thumbWellInset * 2),
    );
    return Rect.fromLTWH(left, top, width, height);
  }
}

/// Floating Liquid Glass window preview bar (both single-window and grouped
/// multi-window) paired with live 60 FPS Windows DWM thumbnails.
///
/// Renders the Liquid Glass container, interactive card hover states, crisp
/// header bars (window icon + title + close button), and recessed thumbnail
/// wells in Flutter while synchronizing live DWM thumbnail destinations &
/// opacity on every spring animation frame.
class LiquidWindowPreviewPanel extends StatefulWidget {
  const LiquidWindowPreviewPanel({
    required this.appItem,
    required this.isDarkGlass,
    required this.popupLeft,
    required this.popupTop,
    required this.targetWidth,
    required this.targetHeight,
    required this.targetRadius,
    required this.layout,
    required this.iconAtlasTextureId,
    required this.iconAtlasCols,
    required this.iconAtlasRows,
    required this.onActivateWindow,
    required this.onCloseWindow,
    required this.onSecondaryTapWindow,
    required this.onSyncThumbnails,
    required this.onClearThumbnails,
    this.onPointerEnterPanel,
    this.onPointerExitPanel,
    this.glassSettings,
    super.key,
  });

  final AppWindowItem appItem;
  final bool isDarkGlass;
  final double popupLeft;
  final double popupTop;
  final double targetWidth;
  final double targetHeight;
  final double targetRadius;
  final WindowPreviewLayout layout;
  final int iconAtlasTextureId;
  final int iconAtlasCols;
  final int iconAtlasRows;
  final LiquidGlassSettings? glassSettings;
  final ValueChanged<int> onActivateWindow;
  final ValueChanged<int> onCloseWindow;
  final void Function(AppWindowInstance window, double anchorX)
      onSecondaryTapWindow;
  final void Function(List<WindowThumbnailSlot> slots, double opacity)
      onSyncThumbnails;
  final VoidCallback onClearThumbnails;
  final VoidCallback? onPointerEnterPanel;
  final VoidCallback? onPointerExitPanel;

  @override
  State<LiquidWindowPreviewPanel> createState() =>
      _LiquidWindowPreviewPanelState();
}

class _LiquidWindowPreviewPanelState extends State<LiquidWindowPreviewPanel> {
  double _lastDy = 14.0;
  double _lastSx = 0.92;
  double _lastSy = 0.84;
  double _lastOpacity = 0.0;

  List<WindowThumbnailSlot> _sentSlots = const [];
  double _sentOpacity = -1.0;

  @override
  void didUpdateWidget(covariant LiquidWindowPreviewPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final geometryChanged =
        (oldWidget.popupLeft - widget.popupLeft).abs() > 0.25 ||
            (oldWidget.popupTop - widget.popupTop).abs() > 0.25 ||
            (oldWidget.targetWidth - widget.targetWidth).abs() > 0.25 ||
            (oldWidget.targetHeight - widget.targetHeight).abs() > 0.25 ||
            oldWidget.layout.isListMode != widget.layout.isListMode ||
            !oldWidget.appItem.sameStateAs(widget.appItem);
    if (geometryChanged) {
      // Push updated DWM thumbnail slots immediately in the same frame so
      // hot-switching across apps with different window counts never leaves
      // previous thumbnails lingering for 1 frame in stale card bounds.
      _pushThumbnails(_lastDy, _lastSx, _lastSy, _lastOpacity, force: true);
    }
  }

  @override
  void dispose() {
    widget.onClearThumbnails();
    super.dispose();
  }

  void _handleMotionFrame(double dy, double sx, double sy, double opacity) {
    _lastDy = dy;
    _lastSx = sx;
    _lastSy = sy;
    _lastOpacity = opacity;
    _pushThumbnails(dy, sx, sy, opacity);
  }

  void _pushThumbnails(
    double dy,
    double sx,
    double sy,
    double opacity, {
    bool force = false,
  }) {
    final windows = widget.appItem.effectiveSubWindows;
    if (widget.layout.isListMode || windows.isEmpty || opacity < 0.03) {
      if (_sentSlots.isNotEmpty || _sentOpacity > 0.0 || force) {
        _sentSlots = const [];
        _sentOpacity = 0.0;
        widget.onSyncThumbnails(const [], 0.0);
      }
      return;
    }

    final fitScale = math.min(
      widget.targetWidth / widget.layout.unscaledWidth,
      widget.targetHeight / widget.layout.unscaledHeight,
    );
    final offsetX =
        (widget.targetWidth - widget.layout.unscaledWidth * fitScale) * 0.5;
    final offsetY =
        (widget.targetHeight - widget.layout.unscaledHeight * fitScale) * 0.5;

    final pivotX = widget.targetWidth * 0.5;
    final pivotY = widget.targetHeight;

    final nextSlots = <WindowThumbnailSlot>[];
    for (var i = 0; i < windows.length; i++) {
      final w = windows[i];
      if (w.hwnd == 0) continue;
      final local = widget.layout.localThumbRect(i);
      final rawL = offsetX + local.left * fitScale;
      final rawT = offsetY + local.top * fitScale;
      final rawR = offsetX + local.right * fitScale;
      final rawB = offsetY + local.bottom * fitScale;

      final x0 = widget.popupLeft + pivotX + (rawL - pivotX) * sx;
      final x1 = widget.popupLeft + pivotX + (rawR - pivotX) * sx;
      final y0 = widget.popupTop + pivotY + (rawT - pivotY) * sy + dy;
      final y1 = widget.popupTop + pivotY + (rawB - pivotY) * sy + dy;

      nextSlots.add(
        WindowThumbnailSlot(
          hwnd: w.hwnd,
          left: x0,
          top: y0,
          width: math.max(0.0, x1 - x0),
          height: math.max(0.0, y1 - y0),
        ),
      );
    }

    if (!force && _isSimilar(_sentSlots, nextSlots, _sentOpacity, opacity)) {
      return;
    }

    _sentSlots = nextSlots;
    _sentOpacity = opacity;
    widget.onSyncThumbnails(nextSlots, opacity);
  }

  static bool _isSimilar(
    List<WindowThumbnailSlot> a,
    List<WindowThumbnailSlot> b,
    double opA,
    double opB,
  ) {
    if (a.length != b.length) return false;
    final hitEdge = (opB >= 0.995 && opA < 0.995) || (opB <= 0.01 && opA > 0.01);
    if (hitEdge || (opA - opB).abs() >= 0.018) return false;
    for (var i = 0; i < a.length; i++) {
      final sa = a[i];
      final sb = b[i];
      if (sa.hwnd != sb.hwnd ||
          (sa.left - sb.left).abs() >= 0.45 ||
          (sa.top - sb.top).abs() >= 0.45 ||
          (sa.width - sb.width).abs() >= 0.45 ||
          (sa.height - sb.height).abs() >= 0.45) {
        return false;
      }
    }
    return true;
  }

  Widget _buildWindowIcon(int iconSlot, double size, Color fg) {
    final cols = widget.iconAtlasCols;
    final rows = widget.iconAtlasRows;
    final resolvedSlot =
        iconSlot >= 0 ? iconSlot : widget.appItem.iconSlot;
    if (widget.iconAtlasTextureId >= 0 &&
        resolvedSlot >= 0 &&
        cols > 0 &&
        rows > 0 &&
        resolvedSlot < cols * rows) {
      final col = resolvedSlot % cols;
      final row = resolvedSlot ~/ cols;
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
                filterQuality: FilterQuality.medium,
              ),
            ),
          ],
        ),
      );
    }
    return Icon(
      Icons.web_asset_rounded,
      size: size,
      color: fg.withValues(alpha: 0.78),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDarkGlass;
    final fg = isDark ? const Color(0xFFF6F7FB) : const Color(0xFF151820);
    final windows = widget.appItem.effectiveSubWindows;
    final layout = widget.layout;
    final layerSettings = widget.glassSettings ??
        const GlassTuningConfig().toBarSettings();

    final needsScale = (widget.targetWidth - layout.unscaledWidth).abs() > 0.5 ||
        (widget.targetHeight - layout.unscaledHeight).abs() > 0.5;

    final Widget panelBody = SizedBox(
      width: layout.unscaledWidth,
      height: layout.unscaledHeight,
      child: Padding(
        padding: const EdgeInsets.all(WindowPreviewLayout.outerPad),
        child: layout.isListMode
            ? _buildCompactList(windows, isDark, fg)
            : _buildCardRow(windows, layout, isDark, fg),
      ),
    );

    return MouseRegion(
      onEnter: (_) => widget.onPointerEnterPanel?.call(),
      onExit: (_) => widget.onPointerExitPanel?.call(),
      child: LiquidPopupShell(
        motion: LiquidPopupMotion.bouncyPop,
        width: widget.targetWidth,
        height: widget.targetHeight,
        radius: widget.targetRadius,
        isDarkGlass: isDark,
        glassSettings: layerSettings,
        alignment: Alignment.bottomCenter,
        rimWidth: 0.85,
        onMotionFrame: _handleMotionFrame,
        child: needsScale
            ? FittedBox(fit: BoxFit.contain, child: panelBody)
            : panelBody,
      ),
    );
  }

  Widget _buildCardRow(
    List<AppWindowInstance> windows,
    WindowPreviewLayout layout,
    bool isDark,
    Color fg,
  ) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < windows.length; i++) ...[
          if (i > 0) const SizedBox(width: WindowPreviewLayout.cardGap),
          _WindowPreviewCard(
            key: ValueKey<int>(windows[i].hwnd),
            window: windows[i],
            fallbackAppName: widget.appItem.displayAppName,
            width: layout.cardWidth,
            height: layout.cardHeight,
            isDark: isDark,
            fg: fg,
            smallIcon: _buildWindowIcon(windows[i].iconSlot, 15.0, fg),
            placeholderIcon: _buildWindowIcon(windows[i].iconSlot, 32.0, fg),
            onActivate: () => widget.onActivateWindow(windows[i].hwnd),
            onClose: () => widget.onCloseWindow(windows[i].hwnd),
            onSecondaryTap: (globalX) =>
                widget.onSecondaryTapWindow(windows[i], globalX),
          ),
        ],
      ],
    );
  }

  Widget _buildCompactList(
    List<AppWindowInstance> windows,
    bool isDark,
    Color fg,
  ) {
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < windows.length; i++) ...[
            if (i > 0) const SizedBox(height: WindowPreviewLayout.listRowGap),
            _WindowPreviewListRow(
              key: ValueKey<int>(windows[i].hwnd),
              window: windows[i],
              fallbackAppName: widget.appItem.displayAppName,
              height: WindowPreviewLayout.listRowHeight,
              isDark: isDark,
              fg: fg,
              smallIcon: _buildWindowIcon(windows[i].iconSlot, 16.0, fg),
              onActivate: () => widget.onActivateWindow(windows[i].hwnd),
              onClose: () => widget.onCloseWindow(windows[i].hwnd),
              onSecondaryTap: (globalX) =>
                  widget.onSecondaryTapWindow(windows[i], globalX),
            ),
          ],
        ],
      ),
    );
  }
}

class _WindowPreviewCard extends StatefulWidget {
  const _WindowPreviewCard({
    required this.window,
    required this.fallbackAppName,
    required this.width,
    required this.height,
    required this.isDark,
    required this.fg,
    required this.smallIcon,
    required this.placeholderIcon,
    required this.onActivate,
    required this.onClose,
    required this.onSecondaryTap,
    super.key,
  });

  final AppWindowInstance window;
  final String fallbackAppName;
  final double width;
  final double height;
  final bool isDark;
  final Color fg;
  final Widget smallIcon;
  final Widget placeholderIcon;
  final VoidCallback onActivate;
  final VoidCallback onClose;
  final ValueChanged<double> onSecondaryTap;

  @override
  State<_WindowPreviewCard> createState() => _WindowPreviewCardState();
}

class _WindowPreviewCardState extends State<_WindowPreviewCard> {
  bool _hovered = false;
  bool _closeHovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    final isActive = widget.window.isActive;
    final title = widget.window.title.trim().isNotEmpty
        ? widget.window.title.trim()
        : widget.fallbackAppName;

    final cardFill = _hovered
        ? (isDark
            ? Colors.white.withValues(alpha: 0.14)
            : Colors.white.withValues(alpha: 0.36))
        : isActive
            ? (isDark
                ? const Color(0xFF0A84FF).withValues(alpha: 0.12)
                : const Color(0xFF0A84FF).withValues(alpha: 0.10))
            : (isDark
                ? Colors.white.withValues(alpha: 0.05)
                : Colors.white.withValues(alpha: 0.16));

    final borderColor = _hovered
        ? (isActive
            ? const Color(0xFF0A84FF).withValues(alpha: 0.62)
            : (isDark
                ? Colors.white.withValues(alpha: 0.28)
                : Colors.white.withValues(alpha: 0.64)))
        : isActive
            ? const Color(0xFF0A84FF).withValues(alpha: 0.38)
            : (isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.white.withValues(alpha: 0.28));

    final wellFill = isDark
        ? Colors.black.withValues(alpha: 0.24)
        : Colors.black.withValues(alpha: 0.06);
    final wellBorder = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.08);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _closeHovered = false;
      }),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (event.buttons == kMiddleMouseButton) {
            widget.onClose();
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onActivate,
          onSecondaryTapUp: (details) =>
              widget.onSecondaryTap(details.globalPosition.dx),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            curve: Curves.easeOutCubic,
            width: widget.width,
            height: widget.height,
            padding: const EdgeInsets.all(WindowPreviewLayout.cardInnerPad),
            decoration: BoxDecoration(
              color: cardFill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor, width: 0.9),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top header bar (strictly above DWM thumbnail rect so live
                // composition never covers title or close button).
                SizedBox(
                  height: WindowPreviewLayout.headerHeight,
                  child: Row(
                    children: [
                      const SizedBox(width: 2),
                      widget.smallIcon,
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: widget.fg,
                            fontSize: 11.5,
                            fontWeight: isActive
                                ? FontWeight.w600
                                : FontWeight.w500,
                            height: 1.15,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      _ClosePreviewButton(
                        visible: _hovered || isActive,
                        hovered: _closeHovered,
                        isDark: isDark,
                        fg: widget.fg,
                        onHoverChanged: (v) =>
                            setState(() => _closeHovered = v),
                        onTap: widget.onClose,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: WindowPreviewLayout.headerThumbGap),
                // Bottom recessed thumbnail well where live 60 FPS DWM
                // thumbnail renders seamlessly.
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: wellFill,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: wellBorder, width: 0.7),
                    ),
                    alignment: Alignment.center,
                    child: Opacity(
                      opacity: 0.32,
                      child: widget.placeholderIcon,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WindowPreviewListRow extends StatefulWidget {
  const _WindowPreviewListRow({
    required this.window,
    required this.fallbackAppName,
    required this.height,
    required this.isDark,
    required this.fg,
    required this.smallIcon,
    required this.onActivate,
    required this.onClose,
    required this.onSecondaryTap,
    super.key,
  });

  final AppWindowInstance window;
  final String fallbackAppName;
  final double height;
  final bool isDark;
  final Color fg;
  final Widget smallIcon;
  final VoidCallback onActivate;
  final VoidCallback onClose;
  final ValueChanged<double> onSecondaryTap;

  @override
  State<_WindowPreviewListRow> createState() => _WindowPreviewListRowState();
}

class _WindowPreviewListRowState extends State<_WindowPreviewListRow> {
  bool _hovered = false;
  bool _closeHovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    final isActive = widget.window.isActive;
    final title = widget.window.title.trim().isNotEmpty
        ? widget.window.title.trim()
        : widget.fallbackAppName;

    final rowBg = _hovered
        ? (isDark
            ? Colors.white.withValues(alpha: 0.14)
            : Colors.white.withValues(alpha: 0.42))
        : isActive
            ? const Color(0xFF0A84FF).withValues(alpha: isDark ? 0.16 : 0.12)
            : Colors.transparent;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _closeHovered = false;
      }),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (event.buttons == kMiddleMouseButton) {
            widget.onClose();
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onActivate,
          onSecondaryTapUp: (details) =>
              widget.onSecondaryTap(details.globalPosition.dx),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            height: widget.height,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: rowBg,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                if (isActive)
                  Container(
                    width: 3,
                    height: 14,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0A84FF),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                widget.smallIcon,
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: widget.fg,
                      fontSize: 12,
                      fontWeight:
                          isActive ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                _ClosePreviewButton(
                  visible: _hovered || isActive,
                  hovered: _closeHovered,
                  isDark: isDark,
                  fg: widget.fg,
                  onHoverChanged: (v) => setState(() => _closeHovered = v),
                  onTap: widget.onClose,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ClosePreviewButton extends StatelessWidget {
  const _ClosePreviewButton({
    required this.visible,
    required this.hovered,
    required this.isDark,
    required this.fg,
    required this.onHoverChanged,
    required this.onTap,
  });

  final bool visible;
  final bool hovered;
  final bool isDark;
  final Color fg;
  final ValueChanged<bool> onHoverChanged;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHoverChanged(true),
      onExit: (_) => onHoverChanged(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 120),
          opacity: visible ? 1.0 : 0.45,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            width: 21,
            height: 21,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hovered
                  ? const Color(0xFFE81123)
                  : (isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.black.withValues(alpha: 0.06)),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              Icons.close_rounded,
              size: 13,
              color: hovered ? Colors.white : fg.withValues(alpha: 0.80),
            ),
          ),
        ),
      ),
    );
  }
}
