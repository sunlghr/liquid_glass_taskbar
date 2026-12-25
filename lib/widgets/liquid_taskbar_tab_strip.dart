import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import 'app_tab_item.dart';
import 'liquid_taskbar_lens_indicator.dart';

enum _SlotKind { start, search, app }

class _TaskbarSlot {
  const _TaskbarSlot._({
    required this.kind,
    required this.tooltip,
    this.window,
  });

  factory _TaskbarSlot.start() => const _TaskbarSlot._(
        kind: _SlotKind.start,
        tooltip: '开始菜单 (Win)',
      );

  factory _TaskbarSlot.search() => const _TaskbarSlot._(
        kind: _SlotKind.search,
        tooltip: '搜索 (Win+S)',
      );

  factory _TaskbarSlot.app(AppWindowItem window) => _TaskbarSlot._(
        kind: _SlotKind.app,
        tooltip: window.title,
        window: window,
      );

  final _SlotKind kind;
  final String tooltip;
  final AppWindowItem? window;
}

/// Interactive taskbar tab strip powered by [AnimatedGlassIndicator] +
/// [JellyClipper] + [IndicatorJelly], bringing the `hero_row1.webp` lifted
/// refractive liquid-glass droplet to Windows desktop hover, click, and
/// horizontal scrub switching.
class LiquidTaskbarTabStrip extends StatefulWidget {
  const LiquidTaskbarTabStrip({
    required this.windows,
    required this.isDarkGlass,
    required this.tuning,
    required this.onSystemShortcut,
    required this.onActivateOrMinimizeWindow,
    required this.onLaunchNewInstance,
    required this.onShowWindowContextMenu,
    required this.onStartSecondaryTap,
    this.barHeightOverride,
    this.onLaunchAppPath,
    this.onTapAppItem,
    this.onHoverAppItem,
    this.onLeaveAppStrip,
    this.onShowItemContextMenu,
    this.iconAtlasTextureId = -1,
    this.iconAtlasCols = 16,
    this.iconAtlasRows = 16,
    this.onSecondaryTapEmpty,
    this.onCloseWindow,
    this.onHoverTooltip,
    this.onHideTooltip,
    super.key,
  });

  final List<AppWindowItem> windows;
  final bool isDarkGlass;
  final GlassTuningConfig tuning;
  final double? barHeightOverride;
  final int iconAtlasTextureId;
  final int iconAtlasCols;
  final int iconAtlasRows;
  final void Function(String action, double anchorX) onSystemShortcut;
  final ValueChanged<int> onActivateOrMinimizeWindow;
  final ValueChanged<int> onLaunchNewInstance;
  final void Function(int hwnd, double anchorX) onShowWindowContextMenu;
  final void Function(AppWindowItem item, double anchorX)? onShowItemContextMenu;
  final ValueChanged<String>? onLaunchAppPath;
  final void Function(AppWindowItem item, double anchorX)? onTapAppItem;
  final void Function(AppWindowItem item, double anchorX)? onHoverAppItem;
  final VoidCallback? onLeaveAppStrip;
  final void Function(double anchorX) onStartSecondaryTap;
  final void Function(double anchorX)? onSecondaryTapEmpty;
  final ValueChanged<int>? onCloseWindow;
  final void Function(String text, double anchorX)? onHoverTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<LiquidTaskbarTabStrip> createState() => _LiquidTaskbarTabStripState();
}

class _LiquidTaskbarTabStripState extends State<LiquidTaskbarTabStrip>
    with TickerProviderStateMixin {
  static const double _trackInset = 4.0;
  static const EdgeInsets _indicatorExpansion =
      EdgeInsets.symmetric(horizontal: 7.0, vertical: 3.2);

  final GlobalKey _trackKey = GlobalKey();
  late final SingleSpringController _trailCtrl;
  late final SingleSpringController _stretchCtrl;

  Timer? _stretchRelaxTimer;
  Timer? _tapPulseTimer;
  Timer? _optimisticTimer;

  int? _hoveredSlot;
  int? _optimisticSelectedSlot;
  int _lastValidSlot = 0;

  bool _isPressed = false;
  bool _isDragging = false;
  bool _tapPulseActive = false;
  double? _dragAlign;
  double _currentTargetAlign = -1.0;
  double _travelDirection = 1.0;
  int _teleportEpoch = 0;

  double get _slotWidth => widget.tuning.slotWidth;
  double get _barHeight => widget.barHeightOverride ?? widget.tuning.capsuleHeight;
  double get _iconSize =>
      math.min(widget.tuning.iconSize, _barHeight - 16.0).clamp(18.0, 32.0);
  double get _indicatorBorderRadius =>
      (widget.tuning.cornerRadius - 4.0).clamp(10.0, (_barHeight * 0.44).clamp(12.0, 28.0));
  double get _magnification => widget.tuning.hoverMagnification;
  double get _pinchStrength => widget.tuning.lensPinchStrength;

  int get _itemCount => 2 + widget.windows.length;
  double get _trackWidth => _itemCount * _slotWidth + _trackInset * 2.0;

  List<_TaskbarSlot> get _slots => [
        _TaskbarSlot.start(),
        _TaskbarSlot.search(),
        for (final w in widget.windows) _TaskbarSlot.app(w),
      ];

  int? get _activeWindowSlot {
    if (_optimisticSelectedSlot != null &&
        _optimisticSelectedSlot! >= 2 &&
        _optimisticSelectedSlot! < _itemCount) {
      return _optimisticSelectedSlot;
    }
    final activeIdx = widget.windows.indexWhere((w) => w.isActive);
    if (activeIdx >= 0) {
      return activeIdx + 2;
    }
    return null;
  }

  static double _computeAlignment(int index, int count) {
    if (count <= 1) return 0.0;
    final rel = (index / (count - 1)).clamp(0.0, 1.0);
    return (rel * 2.0) - 1.0;
  }

  static int _slotFromLocalDx(double dx, double trackWidth, int count) {
    final innerWidth = math.max(1.0, trackWidth - _trackInset * 2.0);
    final fraction = ((dx - _trackInset) / innerWidth).clamp(0.0, 0.9999);
    return (fraction * count).floor().clamp(0, count - 1);
  }

  static double _alignmentFromLocalDx(double dx, double trackWidth, int count) {
    if (count <= 1) return 0.0;
    final indicatorWidth = 1.0 / count;
    final draggableRange = 1.0 - indicatorWidth;
    final padding = indicatorWidth / 2.0;
    final rawRelativeX = (dx / math.max(1.0, trackWidth)).clamp(0.0, 1.0);
    final normalizedX = (rawRelativeX - padding) / draggableRange;

    const resistance = 0.35;
    const maxOverdrag = 0.22;
    final double resisted;
    if (normalizedX < 0.0) {
      resisted = -((-normalizedX) * resistance).clamp(0.0, maxOverdrag);
    } else if (normalizedX > 1.0) {
      resisted = 1.0 + ((normalizedX - 1.0) * resistance).clamp(0.0, maxOverdrag);
    } else {
      resisted = normalizedX;
    }
    return (resisted * 2.0) - 1.0;
  }

  double _slotGlobalCenterX(int slot) {
    final localCenterX = _trackInset + (slot + 0.5) * _slotWidth;
    final renderObject = _trackKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      return renderObject.localToGlobal(Offset(localCenterX, 0.0)).dx;
    }
    return localCenterX;
  }

  int _effectiveTargetSlot() {
    if (_hoveredSlot != null) {
      _lastValidSlot = _hoveredSlot!.clamp(0, _itemCount - 1);
      return _lastValidSlot;
    }
    final activeSlot = _activeWindowSlot;
    if (activeSlot != null) {
      _lastValidSlot = activeSlot.clamp(0, _itemCount - 1);
      return _lastValidSlot;
    }
    _lastValidSlot = _lastValidSlot.clamp(0, _itemCount - 1);
    return _lastValidSlot;
  }

  @override
  void initState() {
    super.initState();
    final initialSlot = _effectiveTargetSlot();
    _currentTargetAlign = _computeAlignment(initialSlot, _itemCount);
    _trailCtrl = SingleSpringController(
      vsync: this,
      spring: SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 560),
        bounce: 0.30,
      ),
      initialValue: _currentTargetAlign,
    );
    _stretchCtrl = SingleSpringController(
      vsync: this,
      spring: SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 360),
        bounce: 0.15,
      ),
      initialValue: 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant LiquidTaskbarTabStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldCount = 2 + oldWidget.windows.length;
    final countChanged = oldCount != _itemCount;

    if (_hoveredSlot != null && _hoveredSlot! >= _itemCount) {
      _hoveredSlot = _itemCount - 1;
    }
    if (_optimisticSelectedSlot != null) {
      if (_optimisticSelectedSlot! >= _itemCount) {
        _optimisticSelectedSlot = null;
      } else {
        final optIdx = _optimisticSelectedSlot! - 2;
        if (optIdx >= 0 &&
            optIdx < widget.windows.length &&
            widget.windows[optIdx].isActive) {
          _optimisticSelectedSlot = null;
          _optimisticTimer?.cancel();
        }
      }
    }

    _updateMotionTargets(snapOnCountChange: countChanged);
  }

  void _updateMotionTargets({bool snapOnCountChange = false}) {
    final newTargetAlign = _isDragging && _dragAlign != null
        ? _dragAlign!
        : _computeAlignment(_effectiveTargetSlot(), _itemCount);

    if (snapOnCountChange && !_isDragging && _hoveredSlot == null) {
      _teleportEpoch++;
      _stretchRelaxTimer?.cancel();
      _stretchCtrl.setValue(0.0);
      _trailCtrl.setValue(newTargetAlign);
      _currentTargetAlign = newTargetAlign;
      return;
    }

    final delta = newTargetAlign - _currentTargetAlign;
    if (delta.abs() <= 1e-5) return;

    if (_isDragging) {
      _stretchRelaxTimer?.cancel();
      _stretchCtrl.spring = GlassSpring.smooth(
        duration: const Duration(milliseconds: 200),
      );
      _stretchCtrl.animateTo(0.0);
      _trailCtrl.spring = GlassSpring.smooth(
        duration: const Duration(milliseconds: 140),
      );
      _trailCtrl.animateTo(newTargetAlign);
    } else {
      final heading = delta.sign;
      if (heading != 0.0) {
        _travelDirection = heading;
      }
      if (delta.abs() > 0.02 && widget.tuning.enableJellyPhysics) {
        _stretchCtrl.spring = SpringDescription.withDurationAndBounce(
          duration: const Duration(milliseconds: 360),
          bounce: 0.15,
        );
        _stretchCtrl.animateTo(heading * 0.17);
        _stretchRelaxTimer?.cancel();
        _stretchRelaxTimer = Timer(const Duration(milliseconds: 110), () {
          if (!mounted) return;
          _stretchCtrl.spring = SpringDescription.withDurationAndBounce(
            duration: const Duration(milliseconds: 280),
            bounce: 0.0,
          );
          _stretchCtrl.animateTo(0.0);
        });
      }
      _trailCtrl.spring = SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 560),
        bounce: 0.30,
      );
      _trailCtrl.animateTo(newTargetAlign);
    }

    _currentTargetAlign = newTargetAlign;
  }

  void _triggerTapPulse() {
    _tapPulseTimer?.cancel();
    _tapPulseActive = true;
    _tapPulseTimer = Timer(const Duration(milliseconds: 380), () {
      if (!mounted) return;
      setState(() => _tapPulseActive = false);
    });
  }

  void _activateSlot(int slot) {
    final safeSlot = slot.clamp(0, _itemCount - 1);
    _lastValidSlot = safeSlot;
    _triggerTapPulse();
    widget.onHideTooltip?.call();

    if (safeSlot == 0) {
      final anchorX = _slotGlobalCenterX(0);
      setState(() {});
      widget.onSystemShortcut('start', anchorX);
      return;
    }
    if (safeSlot == 1) {
      final anchorX = _slotGlobalCenterX(1);
      setState(() {});
      widget.onSystemShortcut('search', anchorX);
      return;
    }

    final win = widget.windows[safeSlot - 2];
    if (!win.isRunning || win.hwnd == 0) {
      setState(() {
        _updateMotionTargets();
      });
      if (widget.onTapAppItem != null) {
        widget.onTapAppItem!(win, _slotGlobalCenterX(safeSlot));
      } else if (win.exePath.isNotEmpty) {
        widget.onLaunchAppPath?.call(win.exePath);
      }
      return;
    }

    if (HardwareKeyboard.instance.isShiftPressed) {
      widget.onLaunchNewInstance(win.hwnd);
      return;
    }

    if (widget.onTapAppItem != null) {
      if (!win.isActive && !win.hasMultipleWindows) {
        _optimisticTimer?.cancel();
        _optimisticSelectedSlot = safeSlot;
        _optimisticTimer = Timer(const Duration(milliseconds: 650), () {
          if (!mounted) return;
          setState(() {
            _optimisticSelectedSlot = null;
            _updateMotionTargets();
          });
        });
      }
      setState(() {
        _updateMotionTargets();
      });
      widget.onTapAppItem!(win, _slotGlobalCenterX(safeSlot));
      return;
    }

    if (!win.isActive) {
      _optimisticTimer?.cancel();
      _optimisticSelectedSlot = safeSlot;
      _optimisticTimer = Timer(const Duration(milliseconds: 650), () {
        if (!mounted) return;
        setState(() {
          _optimisticSelectedSlot = null;
          _updateMotionTargets();
        });
      });
    }
    setState(() {
      _updateMotionTargets();
    });
    widget.onActivateOrMinimizeWindow(win.hwnd);
  }

  void _notifySlotHover(List<_TaskbarSlot> slots, int slotIndex) {
    final slot = slots[slotIndex];
    final anchorX = _slotGlobalCenterX(slotIndex);
    if (slot.kind == _SlotKind.app &&
        slot.window != null &&
        slot.window!.isRunning &&
        slot.window!.effectiveSubWindows.isNotEmpty &&
        widget.onHoverAppItem != null) {
      widget.onHideTooltip?.call();
      widget.onHoverAppItem!(slot.window!, anchorX);
      return;
    }
    widget.onLeaveAppStrip?.call();
    widget.onHoverTooltip?.call(slot.tooltip, anchorX);
  }

  @override
  void dispose() {
    _stretchRelaxTimer?.cancel();
    _tapPulseTimer?.cancel();
    _optimisticTimer?.cancel();
    _trailCtrl.dispose();
    _stretchCtrl.dispose();
    super.dispose();
  }

  static double _tabProximityScale(double pillTabIndex, int i, double scale) {
    final dist = (pillTabIndex - i).abs();
    final t = 1.0 - ((dist - 0.52) / 0.36).clamp(0.0, 1.0);
    final proximity = t * t * (3.0 - 2.0 * t);
    return ui.lerpDouble(1.0, scale, proximity) ?? 1.0;
  }

  /// Computes the exact unsnapped logical bounding rect of the lifted hover
  /// lens after expansion and jelly deformation, keeping a small AA margin
  /// inside the taskbar track so neither `SingleChildScrollView` nor the OS
  /// window bottom edge ever hard-clips the anti-aliased squircle rim.
  Rect _computeLensPillRect({
    required double trackWidth,
    required int itemCount,
    required double leadValue,
    required double thickness,
    required IndicatorJelly jelly,
  }) {
    final innerWidth = math.max(1.0, trackWidth - 2.0 * _trackInset);
    final cellWidth = innerWidth / math.max(1, itemCount);
    final availableWidth = math.max(0.0, innerWidth - cellWidth);
    final rawLeft = _trackInset + ((leadValue + 1.0) * 0.5) * availableWidth;
    final baseRight = rawLeft + cellWidth;

    const edgeMarginX = 1.5;
    final roomLeft = math.max(0.0, rawLeft - edgeMarginX);
    final roomRight = math.max(0.0, trackWidth - edgeMarginX - baseRight);
    final expLeft = math.min(_indicatorExpansion.left, roomLeft) * thickness;
    final expRight = math.min(_indicatorExpansion.right, roomRight) * thickness;
    final expTop = _indicatorExpansion.top * thickness;
    final expBottom = _indicatorExpansion.bottom * thickness;

    final expanded = Rect.fromLTRB(
      rawLeft - expLeft,
      _trackInset - expTop,
      baseRight + expRight,
      _barHeight - _trackInset + expBottom,
    );

    final halfW = math.max(8.0, (expanded.width * 0.5) * jelly.scaleX);
    final maxHalfH = math.max(8.0, (_barHeight * 0.5) - 1.05);
    final halfH = ((expanded.height * 0.5) * jelly.scaleY).clamp(8.0, maxHalfH);
    final cx = expanded.center.dx + jelly.offsetX * expanded.width;
    final cy = expanded.center.dy;

    var left = cx - halfW;
    var right = cx + halfW;
    if (!_isDragging && trackWidth > 20.0) {
      left = left.clamp(1.25, trackWidth - 17.25);
      right = right.clamp(left + 16.0, trackWidth - 1.25);
    }

    return Rect.fromLTRB(left, cy - halfH, right, cy + halfH);
  }

  @override
  Widget build(BuildContext context) {
    final slots = _slots;
    final itemCount = slots.length;
    final trackWidth = _trackWidth;
    final hasActiveSlot = _activeWindowSlot != null;
    final defaultIndicatorColor = widget.isDarkGlass
        ? Colors.white.withValues(alpha: 0.1)
        : Colors.black.withValues(alpha: 0.1);
    final indicatorSettings = widget.tuning.toIndicatorSettings();
    final jellyPhysics = widget.tuning.enableJellyPhysics
        ? IndicatorJellyPhysics.native
        : IndicatorJellyPhysics.disabled;

    return Center(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          key: _trackKey,
          width: trackWidth,
          height: _barHeight,
          child: MouseRegion(
            cursor: _isDragging
                ? SystemMouseCursors.grabbing
                : SystemMouseCursors.click,
            onEnter: (event) {
              if (_isDragging) return;
              final next =
                  _slotFromLocalDx(event.localPosition.dx, trackWidth, itemCount);
              if (_hoveredSlot != next) {
                setState(() {
                  _hoveredSlot = next;
                  _updateMotionTargets();
                });
              }
              _notifySlotHover(slots, next);
            },
            onHover: (event) {
              if (_isDragging) return;
              final next =
                  _slotFromLocalDx(event.localPosition.dx, trackWidth, itemCount);
              if (_hoveredSlot != next) {
                setState(() {
                  _hoveredSlot = next;
                  _updateMotionTargets();
                });
                _notifySlotHover(slots, next);
              }
            },
            onExit: (_) {
              widget.onHideTooltip?.call();
              widget.onLeaveAppStrip?.call();
              if (_hoveredSlot != null) {
                setState(() {
                  _hoveredSlot = null;
                  _isPressed = false;
                  _updateMotionTargets();
                });
              }
            },
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) {
                widget.onHideTooltip?.call();
                if (event.buttons == kMiddleMouseButton) {
                  final slot = _slotFromLocalDx(
                    event.localPosition.dx,
                    trackWidth,
                    itemCount,
                  );
                  if (slot >= 2 && slot < itemCount) {
                    final win = widget.windows[slot - 2];
                    if (win.isRunning && win.hwnd != 0) {
                      widget.onLaunchNewInstance(win.hwnd);
                    } else if (widget.onTapAppItem != null) {
                      widget.onTapAppItem!(win, _slotGlobalCenterX(slot));
                    } else if (win.exePath.isNotEmpty) {
                      widget.onLaunchAppPath?.call(win.exePath);
                    }
                  }
                  return;
                }
                if (event.buttons == kPrimaryMouseButton) {
                  setState(() => _isPressed = true);
                }
              },
              onPointerUp: (_) {
                if (_isPressed) {
                  setState(() => _isPressed = false);
                }
              },
              onPointerCancel: (_) {
                if (_isPressed) {
                  setState(() => _isPressed = false);
                }
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTapUp: (details) {
                  final slot = _slotFromLocalDx(
                    details.localPosition.dx,
                    trackWidth,
                    itemCount,
                  );
                  _activateSlot(slot);
                },
                onSecondaryTapUp: (details) {
                  widget.onHideTooltip?.call();
                  final slot = _slotFromLocalDx(
                    details.localPosition.dx,
                    trackWidth,
                    itemCount,
                  );
                  final anchorX = _slotGlobalCenterX(slot);
                  if (slot == 0) {
                    widget.onStartSecondaryTap(anchorX);
                  } else if (slot >= 2 && slot < itemCount) {
                    final item = widget.windows[slot - 2];
                    if (widget.onShowItemContextMenu != null) {
                      widget.onShowItemContextMenu!(item, anchorX);
                    } else {
                      widget.onShowWindowContextMenu(item.hwnd, anchorX);
                    }
                  } else {
                    widget.onSecondaryTapEmpty?.call(anchorX);
                  }
                },
                onHorizontalDragStart: (details) {
                  widget.onHideTooltip?.call();
                  widget.onLeaveAppStrip?.call();
                  setState(() {
                    _isDragging = true;
                    _hoveredSlot = null;
                    _dragAlign = _alignmentFromLocalDx(
                      details.localPosition.dx,
                      trackWidth,
                      itemCount,
                    );
                    _updateMotionTargets();
                  });
                },
                onHorizontalDragUpdate: (details) {
                  setState(() {
                    _isDragging = true;
                    _dragAlign = _alignmentFromLocalDx(
                      details.localPosition.dx,
                      trackWidth,
                      itemCount,
                    );
                    _updateMotionTargets();
                  });
                },
                onHorizontalDragEnd: (details) {
                  final relX =
                      ((_dragAlign ?? _currentTargetAlign) + 1.0) / 2.0;
                  final velocityRel =
                      details.velocity.pixelsPerSecond.dx / trackWidth;
                  final projected = (relX + velocityRel * 0.12).clamp(0.0, 1.0);
                  final targetSlot = (projected * (itemCount - 1))
                      .round()
                      .clamp(0, itemCount - 1);
                  setState(() {
                    _isDragging = false;
                    _isPressed = false;
                    _dragAlign = null;
                  });
                  _activateSlot(targetSlot);
                },
                onHorizontalDragCancel: () {
                  setState(() {
                    _isDragging = false;
                    _isPressed = false;
                    _dragAlign = null;
                    _updateMotionTargets();
                  });
                },
                child: VelocitySpringBuilder(
                  value: _currentTargetAlign,
                  active: _isDragging,
                  teleportEpoch: _teleportEpoch,
                  springWhenActive: GlassSpring.interactive(),
                  springWhenReleased: GlassSpring.snappy(
                    duration: const Duration(milliseconds: 350),
                  ),
                  builder: (context, leadValue, velocity, _) {
                    return AnimatedBuilder(
                      animation: Listenable.merge([_trailCtrl, _stretchCtrl]),
                      builder: (context, _) {
                        final jelly = jellyPhysics.enabled
                            ? IndicatorJelly.resolve(
                                lead: leadValue,
                                trail: _trailCtrl.value,
                                itemCount: itemCount,
                                travelDirection: _travelDirection,
                                dragging: _isDragging,
                                stretch: _stretchCtrl.value,
                                flatten: _stretchCtrl.value.abs() * 0.18,
                                physics: jellyPhysics,
                              )
                            : IndicatorJelly.identity;

                        final effectiveVisible = hasActiveSlot ||
                            _hoveredSlot != null ||
                            _isDragging ||
                            _isPressed ||
                            _tapPulseActive;
                        final isMoving =
                            (leadValue - _currentTargetAlign).abs() > 0.04;

                        final double thicknessTarget;
                        if (!effectiveVisible) {
                          thicknessTarget = 0.0;
                        } else if (_isDragging ||
                            _isPressed ||
                            _tapPulseActive ||
                            isMoving) {
                          thicknessTarget = 1.0;
                        } else if (_hoveredSlot != null) {
                          thicknessTarget = 0.92;
                        } else {
                          thicknessTarget = 0.0;
                        }

                        return SpringBuilder(
                          spring: GlassSpring.snappy(
                            duration: const Duration(milliseconds: 280),
                          ),
                          value: thicknessTarget,
                          builder: (context, thickness, _) {
                            final clampedThickness = thickness.clamp(0.0, 1.0);
                            final alignment = Alignment(leadValue, 0.0);

                            final pillTabIndex = itemCount <= 1
                                ? 0.0
                                : ((leadValue + 1.0) * 0.5) * (itemCount - 1);
                            final maxScale = effectiveVisible
                                ? (ui.lerpDouble(
                                      1.0,
                                      _magnification,
                                      clampedThickness,
                                    ) ??
                                    1.0)
                                : 1.0;

                            // Single crisp icon row with smooth proximity scale:
                            // eliminates dual ClipPath(JellyClipper) saveLayer
                            // overhead and prevents icons from being sliced in
                            // half along a jagged clip seam during hover glides.
                            final iconRow = Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: _trackInset,
                              ),
                              height: _barHeight,
                              child: _buildSlotRow(
                                slots: slots,
                                itemCount: itemCount,
                                pillTabIndex: pillTabIndex,
                                maxScale: maxScale,
                              ),
                            );

                            final lensPillRect =
                                (effectiveVisible && clampedThickness > 0.02)
                                    ? _computeLensPillRect(
                                        trackWidth: trackWidth,
                                        itemCount: itemCount,
                                        leadValue: leadValue,
                                        thickness: clampedThickness,
                                        jelly: jelly,
                                      )
                                    : Rect.zero;

                            return Stack(
                              clipBehavior: Clip.none,
                              children: [
                                // Layer 1: Resting selection pill behind icons
                                AnimatedGlassIndicator(
                                  velocity: velocity,
                                  jelly: jelly,
                                  itemCount: itemCount,
                                  alignment: alignment,
                                  thickness: clampedThickness,
                                  quality: GlassQuality.premium,
                                  indicatorColor: defaultIndicatorColor,
                                  isBackgroundIndicator: false,
                                  paintBackground: effectiveVisible,
                                  paintGlass: false,
                                  padding: const EdgeInsets.all(_trackInset),
                                  expansion: _indicatorExpansion,
                                  settings: indicatorSettings,
                                  borderRadius: _indicatorBorderRadius,
                                  clampExpansionToTrack: true,
                                ),

                                // Layer 2: Single smooth proximity-scaled icons
                                Positioned.fill(child: iconRow),

                                // Layer 3: Single-pass analytic SDF liquid lens
                                // (kept persistently mounted to avoid per-hover
                                // FragmentShader churn; detaches layers cleanly
                                // when hidden with zero idle GPU cost).
                                Positioned.fill(
                                  child: LiquidTaskbarLensIndicator(
                                    pillRect: lensPillRect,
                                    borderRadius: _indicatorBorderRadius,
                                    visibility:
                                        effectiveVisible ? clampedThickness : 0.0,
                                    pinchStrength: _pinchStrength,
                                    settings: indicatorSettings,
                                    isDarkGlass: widget.isDarkGlass,
                                  ),
                                ),

                                // Layer 4: Crisp active/running underlines rendered
                                // ABOVE the refractive glass lens so hovering never
                                // refracts or merges the indicator bar into the rim.
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: _trackInset,
                                      ),
                                      height: _barHeight,
                                      child: _buildRunningIndicatorsRow(
                                        slots: slots,
                                        hoveredIndex: _hoveredSlot,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSlotRow({
    required List<_TaskbarSlot> slots,
    required int itemCount,
    required double pillTabIndex,
    required double maxScale,
  }) {
    return Row(
      textDirection: TextDirection.ltr,
      children: [
        for (var i = 0; i < itemCount; i++)
          Expanded(
            child: Transform.scale(
              scale: maxScale > 1.001
                  ? _tabProximityScale(pillTabIndex, i, maxScale)
                  : 1.0,
              child: _buildSlotContent(slot: slots[i]),
            ),
          ),
      ],
    );
  }

  Widget _buildRunningIndicatorsRow({
    required List<_TaskbarSlot> slots,
    required int? hoveredIndex,
  }) {
    return Row(
      textDirection: TextDirection.ltr,
      children: [
        for (var i = 0; i < slots.length; i++)
          Expanded(
            child: Builder(
              builder: (_) {
                final win = slots[i].window;
                if (slots[i].kind != _SlotKind.app ||
                    win == null ||
                    !win.isRunning) {
                  return const SizedBox.shrink();
                }
                final isActiveApp = win.isActive;
                final isHovered = hoveredIndex == i;
                final isMulti = win.hasMultipleWindows;
                final indicatorColor = isActiveApp
                    ? const Color(0xFF0A84FF)
                    : (widget.isDarkGlass
                        ? Colors.white
                            .withValues(alpha: isHovered ? 0.90 : 0.68)
                        : Colors.white
                            .withValues(alpha: isHovered ? 0.96 : 0.84));
                final secondaryColor = isActiveApp
                    ? const Color(0xFF0A84FF).withValues(alpha: 0.56)
                    : (widget.isDarkGlass
                        ? Colors.white
                            .withValues(alpha: isHovered ? 0.56 : 0.40)
                        : Colors.white
                            .withValues(alpha: isHovered ? 0.68 : 0.52));
                final pillHeight = isActiveApp ? 3.0 : 2.5;
                final glowShadow = isActiveApp
                    ? [
                        BoxShadow(
                          color: const Color(0xFF0A84FF)
                              .withValues(alpha: 0.36),
                          blurRadius: 3,
                        ),
                      ]
                    : null;

                return Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: EdgeInsets.only(bottom: _barHeight < 46.0 ? 3.5 : 5.5),
                    child: isMulti
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                width: isActiveApp ? 13.5 : (isHovered ? 9.5 : 7.5),
                                height: pillHeight,
                                decoration: BoxDecoration(
                                  color: indicatorColor,
                                  borderRadius: BorderRadius.circular(999),
                                  boxShadow: glowShadow,
                                ),
                              ),
                              const SizedBox(width: 2.5),
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                width: isActiveApp ? 4.5 : (isHovered ? 4.0 : 3.5),
                                height: pillHeight,
                                decoration: BoxDecoration(
                                  color: secondaryColor,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ],
                          )
                        : AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOutCubic,
                            width: isActiveApp ? 16 : (isHovered ? 11 : 8),
                            height: pillHeight,
                            decoration: BoxDecoration(
                              color: indicatorColor,
                              borderRadius: BorderRadius.circular(999),
                              boxShadow: glowShadow,
                            ),
                          ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildSlotContent({
    required _TaskbarSlot slot,
  }) {
    final Widget iconWidget;
    final systemGlyphSize = (_iconSize * 0.80).clamp(15.0, 26.0);

    switch (slot.kind) {
      case _SlotKind.start:
        iconWidget = Center(child: WindowsLogoGlyph(size: systemGlyphSize));
      case _SlotKind.search:
        iconWidget = Center(child: SearchRingGlyph(size: systemGlyphSize));
      case _SlotKind.app:
        final win = slot.window!;
        final isRunningApp = win.isRunning;
        iconWidget = Center(
          child: Padding(
            padding: EdgeInsets.only(
              bottom: isRunningApp ? (_barHeight < 46.0 ? 3.0 : 4.0) : 0.0,
            ),
            child: _buildAppIcon(win),
          ),
        );
    }

    return SizedBox(
      height: _barHeight,
      child: iconWidget,
    );
  }

  Widget _buildAppIcon(AppWindowItem win) {
    final cols = widget.iconAtlasCols;
    final rows = widget.iconAtlasRows;
    if (widget.iconAtlasTextureId >= 0 &&
        win.iconSlot >= 0 &&
        cols > 0 &&
        rows > 0 &&
        win.iconSlot < cols * rows) {
      final col = win.iconSlot % cols;
      final row = win.iconSlot ~/ cols;
      return SizedBox(
        width: _iconSize,
        height: _iconSize,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: -col * _iconSize,
              top: -row * _iconSize,
              width: _iconSize * cols,
              height: _iconSize * rows,
              child: Texture(
                textureId: widget.iconAtlasTextureId,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ],
        ),
      );
    }
    return _fallbackGlyph(win.exePath);
  }

  Widget _fallbackGlyph([String exePath = '']) {
    final lower = exePath.toLowerCase();
    if (lower.endsWith('explorer.exe')) {
      return _demoBadgeIcon(
        Icons.folder_rounded,
        const [Color(0xFFFBBF24), Color(0xFFF59E0B)],
      );
    }
    if (lower.endsWith('msedge.exe')) {
      return _demoBadgeIcon(
        Icons.public_rounded,
        const [Color(0xFF38BDF8), Color(0xFF0284C7)],
      );
    }
    if (lower.endsWith('code.exe')) {
      return _demoBadgeIcon(
        Icons.code_rounded,
        const [Color(0xFF60A5FA), Color(0xFF2563EB)],
      );
    }
    if (lower.endsWith('wt.exe')) {
      return _demoBadgeIcon(
        Icons.terminal_rounded,
        const [Color(0xFF818CF8), Color(0xFF4F46E5)],
      );
    }
    return Icon(
      Icons.apps_rounded,
      size: (_iconSize * 0.92).clamp(16.0, 30.0),
      color: widget.isDarkGlass
          ? Colors.white.withValues(alpha: 0.88)
          : const Color(0xFF1F2329),
    );
  }

  Widget _demoBadgeIcon(IconData icon, List<Color> colors) {
    final dim = _iconSize.clamp(18.0, 30.0);
    return Container(
      width: dim,
      height: dim,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
        borderRadius: BorderRadius.circular(dim * 0.28),
        boxShadow: [
          BoxShadow(
            color: colors.last.withValues(alpha: 0.32),
            blurRadius: 5,
            offset: const Offset(0, 1.5),
          ),
        ],
      ),
      child: Icon(icon, size: dim * 0.62, color: Colors.white),
    );
  }
}
