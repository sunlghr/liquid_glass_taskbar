import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_motion.dart';
import 'liquid_bubble_lens.dart';

class SystemTrayArea extends StatefulWidget {
  const SystemTrayArea({
    required this.status,
    required this.now,
    required this.isDarkGlass,
    required this.onOpenTrayOverflow,
    required this.onOpenQuickSettings,
    required this.onOpenNotifications,
    this.barHeight,
    this.volumeOverride,
    this.onTrayContextMenu,
    this.onTraySecondaryTapGlobal,
    this.onVolumeScroll,
    this.onAdjustVolume,
    this.onHoverTooltip,
    this.onHideTooltip,
    super.key,
  });

  final SystemStatus status;
  final DateTime now;
  final bool isDarkGlass;
  final double? barHeight;
  final double? volumeOverride;
  final void Function(double anchorX) onOpenTrayOverflow;
  final void Function(double anchorX) onOpenQuickSettings;
  final void Function(double anchorX) onOpenNotifications;
  final void Function(String area, double anchorX)? onTrayContextMenu;
  final ValueChanged<Offset>? onTraySecondaryTapGlobal;
  final void Function(double delta, double anchorX)? onVolumeScroll;
  final ValueChanged<double>? onAdjustVolume;
  final void Function(String text, double anchorX)? onHoverTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<SystemTrayArea> createState() => _SystemTrayAreaState();
}

class _SystemTrayAreaState extends State<SystemTrayArea> {
  final GlobalKey _volumeIconKey = GlobalKey();
  final LiquidBubbleController _bubbleCtrl = LiquidBubbleController();

  bool? _optimisticOverflowOpen;
  Timer? _overflowOptimisticTimer;

  bool get _effectiveOverflowOpen =>
      _optimisticOverflowOpen ?? widget.status.trayOverflowOpen;

  double get _effectiveVolume {
    if (widget.volumeOverride != null) {
      return widget.volumeOverride!.clamp(0.0, 1.0);
    }
    return widget.status.muted ? 0.0 : widget.status.volume.clamp(0.0, 1.0);
  }

  @override
  void didUpdateWidget(covariant SystemTrayArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_optimisticOverflowOpen != null &&
        widget.status.trayOverflowOpen == _optimisticOverflowOpen) {
      _optimisticOverflowOpen = null;
      _overflowOptimisticTimer?.cancel();
    }
  }

  @override
  void dispose() {
    _overflowOptimisticTimer?.cancel();
    _bubbleCtrl.dispose();
    super.dispose();
  }

  double _volumeAnchorX(double fallbackX) {
    final renderObject = _volumeIconKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      return renderObject
          .localToGlobal(Offset(renderObject.size.width / 2.0, 0.0))
          .dx;
    }
    return fallbackX;
  }

  void _handleVolumeScroll(double delta, double fallbackX) {
    widget.onHideTooltip?.call();
    final anchorX = _volumeAnchorX(fallbackX);
    widget.onVolumeScroll?.call(delta, anchorX);
    widget.onAdjustVolume?.call(delta);
  }

  void _handleOverflowTap(double anchorX) {
    final nextOpen = !_effectiveOverflowOpen;
    setState(() {
      _optimisticOverflowOpen = nextOpen;
    });
    _overflowOptimisticTimer?.cancel();
    _overflowOptimisticTimer = Timer(const Duration(milliseconds: 650), () {
      if (!mounted) return;
      setState(() => _optimisticOverflowOpen = null);
    });
    widget.onOpenTrayOverflow(anchorX);
  }

  Widget _buildNetworkIcon(Color fg) {
    if (!widget.status.networkConnected ||
        widget.status.networkType == 'none') {
      return const Icon(
        Icons.wifi_off_rounded,
        size: 16,
        color: Color(0xFFFF453A),
      );
    }
    if (widget.status.networkType == 'ethernet') {
      return _EthernetGlyph(size: 16, color: fg);
    }
    return Icon(
      Icons.wifi_rounded,
      size: 16,
      color: fg,
    );
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.isDarkGlass
        ? Colors.white.withValues(alpha: 0.96)
        : const Color(0xFF0D1117);

    final timeStr =
        '${widget.now.hour.toString().padLeft(2, '0')}:${widget.now.minute.toString().padLeft(2, '0')}';
    final dateStr =
        '${widget.now.year}/${widget.now.month.toString().padLeft(2, '0')}/${widget.now.day.toString().padLeft(2, '0')}';

    final displayedVol = _effectiveVolume;
    final isMutedVisual =
        (widget.status.muted && widget.volumeOverride == null) ||
            displayedVol <= 0.005;
    final volumeIcon = isMutedVisual
        ? Icons.volume_off_rounded
        : (displayedVol < 0.45
            ? Icons.volume_down_rounded
            : Icons.volume_up_rounded);

    final barH = widget.barHeight ?? 58.0;
    final compactT = ((44.0 - barH) / 4.0).clamp(0.0, 1.0);
    final clockVerticalPad = ui.lerpDouble(4.0, 2.0, compactT) ?? 4.0;
    final timeFontSize = ui.lerpDouble(13.0, 12.0, compactT) ?? 13.0;
    final dateFontSize = ui.lerpDouble(12.0, 11.0, compactT) ?? 12.0;

    return LiquidBubbleSurface(
      controller: _bubbleCtrl,
      isDarkGlass: widget.isDarkGlass,
      preset: LiquidBubblePreset.segmentedPill,
      clampToSurface: false,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _TrayChipButton(
            id: 'overflow',
            tooltip: _effectiveOverflowOpen ? '收起隐藏图标' : '隐藏的图标',
            onHoverTooltip: widget.onHoverTooltip,
            onHideTooltip: widget.onHideTooltip,
            onTap: _handleOverflowTap,
            child: AnimatedRotation(
              turns: _effectiveOverflowOpen ? 0.5 : 0.0,
              duration: const Duration(milliseconds: 220),
              curve: PrismMotion.popCurve,
              child: Icon(
                Icons.keyboard_arrow_up_rounded,
                size: 16,
                color: fg,
              ),
            ),
          ),
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerSignal: (event) {
              if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
                _handleVolumeScroll(
                  event.scrollDelta.dy < 0 ? 0.04 : -0.04,
                  event.position.dx,
                );
              }
            },
            child: _TrayChipButton(
              id: 'audioNetwork',
              tooltip: !widget.status.networkConnected ||
                      widget.status.networkType == 'none'
                  ? '网络未连接'
                  : (widget.status.networkType == 'ethernet'
                      ? '有线网络与音量'
                      : 'Wi-Fi 与音量'),
              onHoverTooltip: widget.onHoverTooltip,
              onHideTooltip: widget.onHideTooltip,
              onTap: widget.onOpenQuickSettings,
              onSecondaryTap: widget.onTrayContextMenu == null
                  ? null
                  : (anchorX) =>
                      widget.onTrayContextMenu!('audioNetwork', anchorX),
              onSecondaryTapGlobal: widget.onTraySecondaryTapGlobal,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildNetworkIcon(fg),
                  const SizedBox(width: 8),
                  Icon(
                    volumeIcon,
                    key: _volumeIconKey,
                    size: 17,
                    color: fg,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 2),
          _TrayChipButton(
            id: 'clock',
            tooltip: '通知与日历',
            onHoverTooltip: widget.onHoverTooltip,
            onHideTooltip: widget.onHideTooltip,
            onTap: widget.onOpenNotifications,
            onSecondaryTap: widget.onTrayContextMenu == null
                ? null
                : (anchorX) => widget.onTrayContextMenu!('clock', anchorX),
            onSecondaryTapGlobal: widget.onTraySecondaryTapGlobal,
            padding: EdgeInsets.symmetric(
              horizontal: 9,
              vertical: clockVerticalPad,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  timeStr,
                  style: TextStyle(
                    color: fg,
                    fontSize: timeFontSize,
                    fontWeight: FontWeight.w600,
                    height: 1.15,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  dateStr,
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.88),
                    fontSize: dateFontSize,
                    fontWeight: FontWeight.w500,
                    height: 1.15,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TrayChipButton extends StatefulWidget {
  const _TrayChipButton({
    required this.id,
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.onSecondaryTap,
    this.onSecondaryTapGlobal,
    this.onHoverTooltip,
    this.onHideTooltip,
    this.padding = const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
  });

  final String id;
  final String tooltip;
  final void Function(double anchorX) onTap;
  final void Function(double anchorX)? onSecondaryTap;
  final ValueChanged<Offset>? onSecondaryTapGlobal;
  final void Function(String text, double anchorX)? onHoverTooltip;
  final VoidCallback? onHideTooltip;
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  State<_TrayChipButton> createState() => _TrayChipButtonState();
}

class _TrayChipButtonState extends State<_TrayChipButton> {
  final GlobalKey _chipKey = GlobalKey();

  double _centerX() {
    final renderObject = _chipKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      return renderObject
          .localToGlobal(Offset(renderObject.size.width / 2.0, 0.0))
          .dx;
    }
    return 0.0;
  }

  @override
  Widget build(BuildContext context) {
    return LiquidBubbleItem(
      key: _chipKey,
      id: widget.id,
      borderRadius: 12.0,
      expansion: const EdgeInsets.symmetric(horizontal: 1.0, vertical: 1.0),
      onHoverChanged: (hovered) {
        if (hovered) {
          widget.onHoverTooltip?.call(widget.tooltip, _centerX());
        } else {
          widget.onHideTooltip?.call();
        }
      },
      onTap: () {
        widget.onHideTooltip?.call();
        widget.onTap(_centerX());
      },
      onSecondaryTapUp: widget.onSecondaryTap == null
          ? null
          : (details) {
              widget.onHideTooltip?.call();
              widget.onSecondaryTapGlobal?.call(details.globalPosition);
              widget.onSecondaryTap!(_centerX());
            },
      child: Padding(
        padding: widget.padding,
        child: widget.child,
      ),
    );
  }
}

/// Crisp Windows 11-style wired Ethernet glyph (monitor + LAN connector).
class _EthernetGlyph extends StatelessWidget {
  const _EthernetGlyph({
    required this.size,
    required this.color,
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _EthernetGlyphPainter(color: color),
    );
  }
}

class _EthernetGlyphPainter extends CustomPainter {
  const _EthernetGlyphPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (s * 0.085).clamp(1.15, 1.65)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Left monitor screen outline
    final monitor = RRect.fromRectAndRadius(
      Rect.fromLTWH(s * 0.06, s * 0.16, s * 0.56, s * 0.44),
      Radius.circular(s * 0.08),
    );
    canvas.drawRRect(monitor, stroke);

    // Monitor stand neck & base
    canvas.drawLine(
      Offset(s * 0.34, s * 0.60),
      Offset(s * 0.34, s * 0.78),
      stroke,
    );
    canvas.drawLine(
      Offset(s * 0.18, s * 0.78),
      Offset(s * 0.50, s * 0.78),
      stroke,
    );

    // Right Ethernet plug & cable
    final plug = RRect.fromRectAndRadius(
      Rect.fromLTWH(s * 0.72, s * 0.24, s * 0.22, s * 0.32),
      Radius.circular(s * 0.05),
    );
    canvas.drawRRect(plug, stroke);
    canvas.drawLine(
      Offset(s * 0.83, s * 0.12),
      Offset(s * 0.83, s * 0.24),
      stroke,
    );
    canvas.drawLine(
      Offset(s * 0.83, s * 0.56),
      Offset(s * 0.83, s * 0.82),
      stroke,
    );
    canvas.drawLine(
      Offset(s * 0.62, s * 0.42),
      Offset(s * 0.72, s * 0.42),
      stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _EthernetGlyphPainter oldDelegate) =>
      oldDelegate.color != color;
}
