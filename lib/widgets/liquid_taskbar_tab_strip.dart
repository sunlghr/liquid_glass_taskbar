import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_motion.dart';
import 'app_tab_item.dart';
import 'liquid_taskbar_lens_indicator.dart';

const String _kStartSlotKey = '__start__';
const String _kSearchSlotKey = '__search__';

enum _SlotKind { start, search, app }

class _TaskbarSlot {
  const _TaskbarSlot._({
    required this.kind,
    required this.key,
    required this.tooltip,
    this.window,
  });

  factory _TaskbarSlot.start() => const _TaskbarSlot._(
        kind: _SlotKind.start,
        key: _kStartSlotKey,
        tooltip: '开始菜单 (Win)',
      );

  factory _TaskbarSlot.search() => const _TaskbarSlot._(
        kind: _SlotKind.search,
        key: _kSearchSlotKey,
        tooltip: '搜索 (Win+S)',
      );

  factory _TaskbarSlot.app(String key, AppWindowItem window) => _TaskbarSlot._(
        kind: _SlotKind.app,
        key: key,
        tooltip: window.title,
        window: window,
      );

  final _SlotKind kind;
  final String key;
  final String tooltip;
  final AppWindowItem? window;
}

/// Stateful animated representation of one taskbar app slot (entering, steady,
/// or exiting) so newly opened and closed windows glide smoothly into/out of
/// the taskbar without snapping neighbors or breaking hit-testing.
class _AnimatedTabEntry {
  _AnimatedTabEntry({
    required this.key,
    required this.window,
    required this.controller,
  });

  final String key;
  AppWindowItem window;
  final AnimationController controller;
  bool isExiting = false;

  /// Monotonic [0.0, 1.0] layout width factor (never overshoots/negative).
  double get widthFactor {
    final t = controller.value.clamp(0.0, 1.0);
    return isExiting
        ? PrismMotion.accelerate.transform(t)
        : PrismMotion.emphasizedDecelerate.transform(t);
  }

  /// Tactile iOS 27 icon bloom on enter and soft shrink on exit.
  double get iconScale {
    final t = controller.value.clamp(0.0, 1.0);
    if (isExiting) {
      return ui.lerpDouble(0.42, 1.0, PrismMotion.accelerate.transform(t)) ??
          1.0;
    }
    final curved = PrismMotion.tabBloomCurve.transform(t);
    return (0.42 + 0.58 * curved).clamp(0.42, 1.08);
  }

  /// Subtle vertical lift on enter (+9 -> 0) and gentle settle down on exit.
  double get iconTranslateY {
    final t = controller.value.clamp(0.0, 1.0);
    if (isExiting) {
      return (1.0 - PrismMotion.accelerate.transform(t)) * 8.0;
    }
    return (1.0 - PrismMotion.emphasizedDecelerate.transform(t)) * 9.0;
  }

  /// Crisp opacity transition reaching full visibility slightly ahead of width.
  double get iconOpacity {
    final t = controller.value.clamp(0.0, 1.0);
    if (isExiting) {
      return PrismMotion.accelerate.transform(t).clamp(0.0, 1.0);
    }
    return PrismMotion.emphasizedDecelerate.transform(
      (t * 1.45).clamp(0.0, 1.0),
    );
  }
}

class _VisualSlotGeom {
  const _VisualSlotGeom({
    required this.slot,
    required this.left,
    required this.width,
    required this.widthFactor,
    required this.isExiting,
    required this.liveIndex,
    this.entry,
  });

  final _TaskbarSlot slot;
  final double left;
  final double width;
  final double widthFactor;
  final bool isExiting;
  final int liveIndex; // -1 when exiting
  final _AnimatedTabEntry? entry;

  double get right => left + width;
  double get centerX => left + width * 0.5;
}

class _TrackLayoutSnapshot {
  const _TrackLayoutSnapshot({
    required this.maxWidth,
    required this.availTrackWidth,
    required this.contentTrackWidth,
    required this.viewportTrackWidth,
    required this.actualTrackLeft,
    required this.effectiveSlotWidth,
    required this.effectiveIconSize,
    required this.needsScroll,
    required this.visualSlots,
    required this.liveSlots,
  });

  final double maxWidth;
  final double availTrackWidth;
  final double contentTrackWidth;
  final double viewportTrackWidth;
  final double actualTrackLeft;
  final double effectiveSlotWidth;
  final double effectiveIconSize;
  final bool needsScroll;
  final List<_VisualSlotGeom> visualSlots;
  final List<_VisualSlotGeom> liveSlots;

  int get liveCount => liveSlots.length;
}

/// Interactive taskbar tab strip powered by analytic-SDF
/// [LiquidTaskbarLensIndicator] + [IndicatorJelly], supporting:
/// - Smooth enter/exit slot animations (with rapid re-open resurrection and
///   animated pinned-app running indicator transitions).
/// - 3-stage overflow protection: dead-center -> leftward empty-space reclaim
///   -> continuous slot/icon compression -> wheel scroll & auto-scroll into view.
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
    this.leftSafeInset = 0.0,
    this.rightSafeInset = 0.0,
    this.emptyAreaBackground,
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
    this.onStartAnchorChanged,
    this.onSearchAnchorChanged,
    this.onSecondaryTapGlobal,
    this.startMenuOpen = false,
    this.windowPreviewGroupKey,
    super.key,
  });

  final List<AppWindowItem> windows;
  final bool isDarkGlass;
  final GlassTuningConfig tuning;
  final double? barHeightOverride;

  /// Horizontal safety inset on the left edge (e.g. minimal drag breathing room).
  final double leftSafeInset;

  /// Horizontal safety inset on the right edge (e.g. measured SystemTrayArea width).
  final double rightSafeInset;

  /// Optional background sibling rendered behind the interactive icon track for
  /// empty-bar drag / double-click recenter without interfering with icon clicks.
  final Widget? emptyAreaBackground;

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
  final ValueChanged<Offset>? onStartAnchorChanged;
  final ValueChanged<Offset>? onSearchAnchorChanged;
  final ValueChanged<Offset>? onSecondaryTapGlobal;
  final bool startMenuOpen;
  final String? windowPreviewGroupKey;

  @override
  State<LiquidTaskbarTabStrip> createState() => _LiquidTaskbarTabStripState();
}

class _LiquidTaskbarTabStripState extends State<LiquidTaskbarTabStrip>
    with TickerProviderStateMixin {
  static const double _trackInset = 4.0;
  static const double _minSlotWidth = 30.0;
  static const Duration _enterDuration = Duration(milliseconds: 270);
  static const Duration _exitDuration = Duration(milliseconds: 210);
  static const EdgeInsets _indicatorExpansion =
      EdgeInsets.symmetric(horizontal: 7.0, vertical: 3.2);

  final GlobalKey _trackKey = GlobalKey();
  final ScrollController _scrollCtrl = ScrollController();
  final ValueNotifier<int> _entryAnimTick = ValueNotifier<int>(0);
  final ValueNotifier<double> _scrollOffsetNotifier = ValueNotifier<double>(0.0);

  late final SingleSpringController _trailCtrl;
  late final SingleSpringController _stretchCtrl;

  final List<_AnimatedTabEntry> _entries = [];
  Offset? _reportedStartAnchor;
  Offset? _reportedSearchAnchor;
  bool _initialEmptyBootstrap = false;
  bool _searchAnchorReportScheduled = false;
  String? _pendingScrollIntoViewKey;
  String? _lastActiveAppKey;
  _TrackLayoutSnapshot? _lastLayout;

  Timer? _stretchRelaxTimer;
  Timer? _tapPulseTimer;
  Timer? _optimisticTimer;

  String? _hoveredKey;
  String? _optimisticSelectedKey;
  String _lastValidKey = _kStartSlotKey;

  bool _isPressed = false;
  bool _isDragging = false;
  bool _tapPulseActive = false;
  double? _dragAlign;
  double _currentTargetAlign = -1.0;
  double _travelDirection = 1.0;
  int _teleportEpoch = 0;

  double get _preferredSlotWidth => widget.tuning.slotWidth;
  double get _barHeight =>
      widget.barHeightOverride ?? widget.tuning.capsuleHeight;
  double get _baseIconSize =>
      math.min(widget.tuning.iconSize, _barHeight - 16.0).clamp(18.0, 32.0);
  double get _indicatorBorderRadius => (widget.tuning.cornerRadius - 4.0)
      .clamp(10.0, (_barHeight * 0.44).clamp(12.0, 28.0));
  double get _magnification => widget.tuning.hoverMagnification;
  double get _pinchStrength => widget.tuning.lensPinchStrength;

  List<String> _computeUniqueKeys(List<AppWindowItem> windows) {
    final counts = <String, int>{};
    final result = <String>[];
    for (final w in windows) {
      final base = w.effectiveGroupKey;
      final seen = counts[base] ?? 0;
      counts[base] = seen + 1;
      result.add(seen == 0 ? base : '$base#$seen');
    }
    return result;
  }

  List<_AnimatedTabEntry> get _liveAppEntries =>
      _entries.where((e) => !e.isExiting).toList(growable: false);

  int get _liveItemCount => 2 + _entries.where((e) => !e.isExiting).length;

  int? _resolveLiveIndexForKey(String? key) {
    if (key == null) return null;
    if (key == _kStartSlotKey) return 0;
    if (key == _kSearchSlotKey) return 1;
    var liveIdx = 2;
    for (final e in _entries) {
      if (e.isExiting) continue;
      if (e.key == key) return liveIdx;
      liveIdx++;
    }
    return null;
  }

  int? get _activeWindowLiveIndex {
    if (_optimisticSelectedKey != null) {
      final optIdx = _resolveLiveIndexForKey(_optimisticSelectedKey);
      if (optIdx != null && optIdx >= 2) {
        return optIdx;
      }
    }
    var liveIdx = 2;
    for (final e in _entries) {
      if (e.isExiting) continue;
      if (e.window.isActive) return liveIdx;
      liveIdx++;
    }
    return null;
  }

  String? get _activeWindowKey {
    for (final e in _entries) {
      if (!e.isExiting && e.window.isActive) {
        return e.key;
      }
    }
    return null;
  }

  static double _computeAlignment(int index, int count) {
    if (count <= 1) return 0.0;
    final rel = (index / (count - 1)).clamp(0.0, 1.0);
    return (rel * 2.0) - 1.0;
  }

  int _liveSlotFromLocalDx(double dx, _TrackLayoutSnapshot layout) {
    final live = layout.liveSlots;
    if (live.isEmpty) return 0;
    for (var i = 0; i < live.length; i++) {
      final slot = live[i];
      if (dx >= slot.left && dx <= slot.right) {
        return i;
      }
    }
    // Nearest live slot when pointer is over edge padding or a collapsing exit gap.
    var bestIdx = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < live.length; i++) {
      final d = (dx - live[i].centerX).abs();
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i;
      }
    }
    return bestIdx;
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

  double _liveSlotGlobalCenterX(int liveIndex, _TrackLayoutSnapshot? layout) {
    final resolvedLayout = layout ?? _lastLayout;
    final double localCenterX;
    if (resolvedLayout != null &&
        liveIndex >= 0 &&
        liveIndex < resolvedLayout.liveSlots.length) {
      localCenterX = resolvedLayout.liveSlots[liveIndex].centerX;
    } else {
      localCenterX = _trackInset + (liveIndex + 0.5) * _preferredSlotWidth;
    }
    final renderObject = _trackKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      return renderObject.localToGlobal(Offset(localCenterX, 0.0)).dx;
    }
    return localCenterX;
  }

  void _scheduleStartAnchorReport(_TrackLayoutSnapshot layout) {
    if (widget.onStartAnchorChanged == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final renderObject = _trackKey.currentContext?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) return;
      final localX = layout.liveSlots.isNotEmpty
          ? layout.liveSlots.first.centerX
          : _trackInset + _preferredSlotWidth * 0.5;
      final anchor = renderObject.localToGlobal(
        Offset(localX, _barHeight * 0.5),
      );
      final prev = _reportedStartAnchor;
      if (prev != null && (prev - anchor).distance < 0.25) return;
      _reportedStartAnchor = anchor;
      widget.onStartAnchorChanged?.call(anchor);
    });
  }

  (_AnimatedTabEntry, int)? _previewPinnedEntry() {
    final groupKey = widget.windowPreviewGroupKey;
    if (groupKey == null) return null;
    var liveIdx = 2;
    for (final e in _entries) {
      if (e.isExiting) continue;
      if (e.window.effectiveGroupKey == groupKey) {
        return (e, liveIdx);
      }
      liveIdx++;
    }
    return null;
  }

  void _scheduleSearchAnchorReport(_TrackLayoutSnapshot layout) {
    if (widget.onSearchAnchorChanged == null || _searchAnchorReportScheduled) {
      return;
    }
    _searchAnchorReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _searchAnchorReportScheduled = false;
      if (!mounted) return;
      final renderObject = _trackKey.currentContext?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) return;
      final localX = layout.liveSlots.length > 1
          ? layout.liveSlots[1].centerX
          : _trackInset + _preferredSlotWidth * 1.5;
      final anchor = renderObject.localToGlobal(
        Offset(localX, _barHeight * 0.5),
      );
      final prev = _reportedSearchAnchor;
      if (prev != null && (prev - anchor).distance < 0.25) return;
      _reportedSearchAnchor = anchor;
      widget.onSearchAnchorChanged?.call(anchor);
    });
  }

  int _effectiveTargetLiveIndex() {
    final hoveredIdx = _resolveLiveIndexForKey(_hoveredKey);
    if (hoveredIdx != null) {
      _lastValidKey = _hoveredKey!;
      return hoveredIdx;
    }
    if (widget.startMenuOpen) {
      _lastValidKey = _kStartSlotKey;
      return 0;
    }
    final previewPinned = _previewPinnedEntry();
    if (previewPinned != null) {
      _lastValidKey = previewPinned.$1.key;
      return previewPinned.$2;
    }
    final activeIdx = _activeWindowLiveIndex;
    if (activeIdx != null) {
      _lastValidKey = _optimisticSelectedKey ?? _activeWindowKey ?? _kStartSlotKey;
      return activeIdx;
    }
    final lastIdx = _resolveLiveIndexForKey(_lastValidKey);
    if (lastIdx != null) return lastIdx;
    _lastValidKey = _kStartSlotKey;
    return 0;
  }

  _AnimatedTabEntry _createEntry(
    String key,
    AppWindowItem window, {
    required double initialValue,
  }) {
    final ctrl = AnimationController(
      vsync: this,
      duration: _enterDuration,
      reverseDuration: _exitDuration,
      value: initialValue,
    );
    final entry = _AnimatedTabEntry(
      key: key,
      window: window,
      controller: ctrl,
    );
    ctrl.addListener(_onEntryAnimationTick);
    ctrl.addStatusListener((status) => _onEntryAnimationStatus(entry, status));
    return entry;
  }

  void _onEntryAnimationTick() {
    if (!mounted) return;
    _entryAnimTick.value = _entryAnimTick.value + 1;
    if (_pendingScrollIntoViewKey != null) {
      _scheduleScrollIntoView();
    }
  }

  void _onEntryAnimationStatus(_AnimatedTabEntry entry, AnimationStatus status) {
    if (!entry.isExiting) {
      if (status == AnimationStatus.completed &&
          _pendingScrollIntoViewKey == entry.key) {
        _scheduleScrollIntoView();
      }
      return;
    }
    if (status == AnimationStatus.dismissed || entry.controller.value <= 0.001) {
      final removed = _entries.remove(entry);
      if (removed) {
        entry.controller.dispose();
        if (mounted) {
          _entryAnimTick.value = _entryAnimTick.value + 1;
          _updateMotionTargets(snapOnCountChange: true);
        }
      }
    }
  }

  void _handleScrollChanged() {
    if (!_scrollCtrl.hasClients) return;
    final next = _scrollCtrl.offset;
    if ((next - _scrollOffsetNotifier.value).abs() > 0.25) {
      _scrollOffsetNotifier.value = next;
    }
  }

  void _syncEntries(List<AppWindowItem> nextWindows, {required bool isInitial}) {
    final nextKeys = _computeUniqueKeys(nextWindows);
    if (isInitial) {
      _initialEmptyBootstrap = nextWindows.isEmpty;
      for (var i = 0; i < nextWindows.length; i++) {
        _entries.add(
          _createEntry(nextKeys[i], nextWindows[i], initialValue: 1.0),
        );
      }
      _lastActiveAppKey = _activeWindowKey;
      return;
    }

    // Avoid a chaotic 10-icon wave on cold boot / --replace-running when the
    // initial empty [] list hydrates with all pinned + open apps at once.
    final snapHydration =
        _initialEmptyBootstrap && _entries.isEmpty && nextWindows.length > 1;
    if (nextWindows.isNotEmpty) {
      _initialEmptyBootstrap = false;
    }

    final nextKeySet = nextKeys.toSet();
    final oldByKey = <String, _AnimatedTabEntry>{
      for (final e in _entries) e.key: e,
    };

    // Remember which surviving live key preceded each departing entry so it
    // collapses gracefully right in place.
    final exitingAfterKey = <String?, List<_AnimatedTabEntry>>{};
    String? lastSurvivingKey;
    for (final e in _entries) {
      if (nextKeySet.contains(e.key)) {
        lastSurvivingKey = e.key;
      } else {
        if (!e.isExiting) {
          e.isExiting = true;
          e.controller.reverse();
        }
        (exitingAfterKey[lastSurvivingKey] ??= []).add(e);
      }
    }

    String? newlyEnteredKey;
    final merged = <_AnimatedTabEntry>[];
    final leadingExiting = exitingAfterKey[null];
    if (leadingExiting != null) {
      merged.addAll(leadingExiting);
    }

    for (var i = 0; i < nextWindows.length; i++) {
      final key = nextKeys[i];
      final win = nextWindows[i];
      final existing = oldByKey[key];
      if (existing != null) {
        existing.window = win;
        if (existing.isExiting) {
          // Resurrect rapidly reopened app smoothly in place.
          existing.isExiting = false;
          existing.controller.forward();
          newlyEnteredKey = key;
        }
        merged.add(existing);
      } else {
        final created = _createEntry(
          key,
          win,
          initialValue: snapHydration ? 1.0 : 0.0,
        );
        if (!snapHydration) {
          created.controller.forward();
          newlyEnteredKey = key;
        }
        merged.add(created);
      }

      final trailingExiting = exitingAfterKey[key];
      if (trailingExiting != null) {
        merged.addAll(trailingExiting);
      }
    }

    _entries
      ..clear()
      ..addAll(merged);

    final nextActiveKey = _activeWindowKey;
    if (newlyEnteredKey != null) {
      _pendingScrollIntoViewKey = newlyEnteredKey;
      _scheduleScrollIntoView();
    } else if (nextActiveKey != null && nextActiveKey != _lastActiveAppKey) {
      _pendingScrollIntoViewKey = nextActiveKey;
      _scheduleScrollIntoView();
    }
    _lastActiveAppKey = nextActiveKey;
  }

  bool _scrollIntoViewScheduled = false;

  void _scheduleScrollIntoView() {
    if (_scrollIntoViewScheduled) return;
    _scrollIntoViewScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollIntoViewScheduled = false;
      if (!mounted) return;
      final targetKey = _pendingScrollIntoViewKey;
      if (targetKey == null) return;

      _AnimatedTabEntry? targetEntry;
      for (final e in _entries) {
        if (!e.isExiting && e.key == targetKey) {
          targetEntry = e;
          break;
        }
      }
      final stillEntering = targetEntry != null &&
          (targetEntry.controller.isAnimating ||
              targetEntry.controller.value < 0.999);
      if (!stillEntering) {
        _pendingScrollIntoViewKey = null;
      }

      if (!_scrollCtrl.hasClients) return;
      final layout = _lastLayout;
      if (layout == null || !layout.needsScroll) return;

      final liveIdx = _resolveLiveIndexForKey(targetKey);
      if (liveIdx == null || liveIdx >= layout.liveSlots.length) return;

      final slot = layout.liveSlots[liveIdx];
      final slotLeft = slot.left;
      final slotRight = slot.right;
      final curOffset = _scrollCtrl.offset;
      final maxExtent = _scrollCtrl.position.maxScrollExtent;
      final viewW = layout.viewportTrackWidth;
      if (maxExtent <= 0.5) return;

      double? desiredOffset;
      if (slotRight > curOffset + viewW - 4.0) {
        desiredOffset = (slotRight - viewW + 8.0).clamp(0.0, maxExtent);
      } else if (slotLeft < curOffset + 4.0) {
        desiredOffset = (slotLeft - 8.0).clamp(0.0, maxExtent);
      }
      if (desiredOffset != null && (desiredOffset - curOffset).abs() > 0.5) {
        if (stillEntering) {
          // Follow the expanding enter animation smoothly frame-by-frame.
          _scrollCtrl.jumpTo(desiredOffset);
        } else {
          _scrollCtrl.animateTo(
            desiredOffset,
            duration: const Duration(milliseconds: 220),
            curve: PrismMotion.decelerate,
          );
        }
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _syncEntries(widget.windows, isInitial: true);
    _scrollCtrl.addListener(_handleScrollChanged);

    final initialIdx = _effectiveTargetLiveIndex();
    _currentTargetAlign = _computeAlignment(initialIdx, _liveItemCount);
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
    final oldLiveCount = _liveItemCount;
    _syncEntries(widget.windows, isInitial: false);
    final countChanged = oldLiveCount != _liveItemCount;

    if (_hoveredKey != null && _resolveLiveIndexForKey(_hoveredKey) == null) {
      _hoveredKey = null;
    }
    if (_optimisticSelectedKey != null) {
      final optIdx = _resolveLiveIndexForKey(_optimisticSelectedKey);
      if (optIdx == null) {
        _optimisticSelectedKey = null;
        _optimisticTimer?.cancel();
      } else if (optIdx >= 2) {
        final liveApps = _liveAppEntries;
        final appIdx = optIdx - 2;
        if (appIdx >= 0 &&
            appIdx < liveApps.length &&
            liveApps[appIdx].window.isActive) {
          _optimisticSelectedKey = null;
          _optimisticTimer?.cancel();
        }
      }
    }

    _updateMotionTargets(snapOnCountChange: countChanged);
  }

  void _updateMotionTargets({bool snapOnCountChange = false}) {
    final liveCount = _liveItemCount;
    final newTargetAlign = _isDragging && _dragAlign != null
        ? _dragAlign!
        : _computeAlignment(_effectiveTargetLiveIndex(), liveCount);

    if (snapOnCountChange && !_isDragging && _hoveredKey == null) {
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

  void _activateLiveSlot(int liveIndex, _TrackLayoutSnapshot layout) {
    if (layout.liveSlots.isEmpty) return;
    final safeIdx = liveIndex.clamp(0, layout.liveSlots.length - 1);
    final slotGeom = layout.liveSlots[safeIdx];
    final slot = slotGeom.slot;
    _lastValidKey = slot.key;
    _triggerTapPulse();
    widget.onHideTooltip?.call();

    final anchorX = _liveSlotGlobalCenterX(safeIdx, layout);
    if (slot.kind == _SlotKind.start) {
      setState(() {});
      widget.onSystemShortcut('start', anchorX);
      return;
    }
    if (slot.kind == _SlotKind.search) {
      setState(() {});
      widget.onSystemShortcut('search', anchorX);
      return;
    }

    final win = slot.window!;
    if (!win.isRunning || win.hwnd == 0) {
      setState(() {
        _updateMotionTargets();
      });
      if (widget.onTapAppItem != null) {
        widget.onTapAppItem!(win, anchorX);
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
        _optimisticSelectedKey = slot.key;
        _optimisticTimer = Timer(const Duration(milliseconds: 650), () {
          if (!mounted) return;
          setState(() {
            _optimisticSelectedKey = null;
            _updateMotionTargets();
          });
        });
      }
      setState(() {
        _updateMotionTargets();
      });
      widget.onTapAppItem!(win, anchorX);
      return;
    }

    if (!win.isActive) {
      _optimisticTimer?.cancel();
      _optimisticSelectedKey = slot.key;
      _optimisticTimer = Timer(const Duration(milliseconds: 650), () {
        if (!mounted) return;
        setState(() {
          _optimisticSelectedKey = null;
          _updateMotionTargets();
        });
      });
    }
    setState(() {
      _updateMotionTargets();
    });
    widget.onActivateOrMinimizeWindow(win.hwnd);
  }

  void _notifyLiveSlotHover(int liveIndex, _TrackLayoutSnapshot layout) {
    if (liveIndex < 0 || liveIndex >= layout.liveSlots.length) return;
    final slot = layout.liveSlots[liveIndex].slot;
    final anchorX = _liveSlotGlobalCenterX(liveIndex, layout);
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
    _scrollCtrl.removeListener(_handleScrollChanged);
    _scrollCtrl.dispose();
    _entryAnimTick.dispose();
    _scrollOffsetNotifier.dispose();
    for (final entry in _entries) {
      entry.controller.dispose();
    }
    _entries.clear();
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

  _TrackLayoutSnapshot _resolveLayout(double maxWidth) {
    final safeMaxW = math.max(1.0, maxWidth);
    final leftInset = widget.leftSafeInset.clamp(0.0, safeMaxW * 0.45);
    final rightInset = widget.rightSafeInset.clamp(0.0, safeMaxW * 0.45);
    final minAvail = _minSlotWidth * 2.0 + _trackInset * 2.0;
    final availTrackW = math.max(
      math.min(safeMaxW, minAvail),
      safeMaxW - leftInset - rightInset,
    );

    double totalUnits = 2.0;
    for (final e in _entries) {
      totalUnits += e.widthFactor;
    }

    final preferredSlotW = _preferredSlotWidth;
    final fitSlotW = totalUnits > 0.0
        ? (availTrackW - 2.0 * _trackInset) / totalUnits
        : preferredSlotW;
    final effectiveSlotW = fitSlotW.clamp(_minSlotWidth, preferredSlotW);
    final effectiveIconSize = math.min(
      _baseIconSize,
      (effectiveSlotW - 10.0).clamp(16.0, _baseIconSize),
    );

    final contentTrackW = totalUnits * effectiveSlotW + 2.0 * _trackInset;
    final needsScroll = contentTrackW > availTrackW + 0.5;
    final viewportTrackW = math.min(contentTrackW, availTrackW);

    final idealLeft = (safeMaxW - viewportTrackW) * 0.5;
    final maxLeftBeforeTray =
        math.max(leftInset, safeMaxW - rightInset - viewportTrackW);
    final actualTrackLeft = idealLeft.clamp(leftInset, maxLeftBeforeTray);

    final visualSlots = <_VisualSlotGeom>[];
    final liveSlots = <_VisualSlotGeom>[];
    double cursor = _trackInset;

    final startGeom = _VisualSlotGeom(
      slot: _TaskbarSlot.start(),
      left: cursor,
      width: effectiveSlotW,
      widthFactor: 1.0,
      isExiting: false,
      liveIndex: 0,
    );
    visualSlots.add(startGeom);
    liveSlots.add(startGeom);
    cursor += effectiveSlotW;

    final searchGeom = _VisualSlotGeom(
      slot: _TaskbarSlot.search(),
      left: cursor,
      width: effectiveSlotW,
      widthFactor: 1.0,
      isExiting: false,
      liveIndex: 1,
    );
    visualSlots.add(searchGeom);
    liveSlots.add(searchGeom);
    cursor += effectiveSlotW;

    for (final e in _entries) {
      final wf = e.widthFactor;
      final w = wf * effectiveSlotW;
      final liveIdx = e.isExiting ? -1 : liveSlots.length;
      final geom = _VisualSlotGeom(
        slot: _TaskbarSlot.app(e.key, e.window),
        left: cursor,
        width: w,
        widthFactor: wf,
        isExiting: e.isExiting,
        liveIndex: liveIdx,
        entry: e,
      );
      visualSlots.add(geom);
      if (!e.isExiting) {
        liveSlots.add(geom);
      }
      cursor += w;
    }

    return _TrackLayoutSnapshot(
      maxWidth: safeMaxW,
      availTrackWidth: availTrackW,
      contentTrackWidth: contentTrackW,
      viewportTrackWidth: viewportTrackW,
      actualTrackLeft: actualTrackLeft,
      effectiveSlotWidth: effectiveSlotW,
      effectiveIconSize: effectiveIconSize,
      needsScroll: needsScroll,
      visualSlots: visualSlots,
      liveSlots: liveSlots,
    );
  }

  /// Resolves the exact logical horizontal bounds [rawLeft, rawRight] for the
  /// continuous [leadValue] across live slots (staying magnetically locked to
  /// target icons even while neighboring slots animate in or out).
  (double, double) _resolveRawPillSpan({
    required _TrackLayoutSnapshot layout,
    required double leadValue,
  }) {
    final live = layout.liveSlots;
    final liveCount = live.length;
    if (liveCount == 0) {
      return (_trackInset, _trackInset + layout.effectiveSlotWidth);
    }
    if (liveCount == 1) {
      return (live[0].left, live[0].right);
    }

    final rawTab = ((leadValue + 1.0) * 0.5) * (liveCount - 1);
    final baseIndex = rawTab.floor();
    double rawLeft;
    double rawRight;
    if (baseIndex < 0) {
      final overshoot = rawTab * layout.effectiveSlotWidth;
      rawLeft = live.first.left + overshoot;
      rawRight = live.first.right + overshoot;
    } else if (baseIndex >= liveCount - 1) {
      final overshoot = (rawTab - (liveCount - 1)) * layout.effectiveSlotWidth;
      rawLeft = live.last.left + overshoot;
      rawRight = live.last.right + overshoot;
    } else {
      final frac = rawTab - baseIndex;
      rawLeft = ui.lerpDouble(live[baseIndex].left, live[baseIndex + 1].left, frac)!;
      rawRight =
          ui.lerpDouble(live[baseIndex].right, live[baseIndex + 1].right, frac)!;
    }

    // Keep pill visually well-proportioned if targeting a just-entering slot.
    final minPillW = layout.effectiveSlotWidth * 0.65;
    if ((rawRight - rawLeft) < minPillW) {
      final c = (rawLeft + rawRight) * 0.5;
      rawLeft = c - minPillW * 0.5;
      rawRight = c + minPillW * 0.5;
    }
    return (rawLeft, rawRight);
  }

  /// Computes the exact unsnapped logical bounding rect of the pill (used both
  /// for Layer 1 resting selection background and Layer 3 analytic SDF lens).
  Rect _computePillRect({
    required _TrackLayoutSnapshot layout,
    required double leadValue,
    required double thickness,
    required IndicatorJelly jelly,
  }) {
    final trackWidth = layout.contentTrackWidth;
    final (rawLeft, baseRight) = _resolveRawPillSpan(
      layout: layout,
      leadValue: leadValue,
    );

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
      left = left.clamp(1.25, math.max(1.25, trackWidth - 17.25));
      right = right.clamp(left + 16.0, math.max(left + 16.0, trackWidth - 1.25));
    }

    return Rect.fromLTRB(left, cy - halfH, right, cy + halfH);
  }

  Widget _maybeWrapIconEdgeFade({
    required Widget child,
    required _TrackLayoutSnapshot layout,
    required double scrollOffset,
  }) {
    if (!layout.needsScroll) return child;
    final contentW = layout.contentTrackWidth;
    final viewW = layout.viewportTrackWidth;
    if (contentW <= 1.0 || viewW <= 1.0) return child;
    final maxExtent = math.max(0.0, contentW - viewW);
    final canLeft = scrollOffset > 1.5;
    final canRight = scrollOffset < maxExtent - 1.5;
    if (!canLeft && !canRight) return child;

    final vLeft = (scrollOffset / contentW).clamp(0.0, 1.0);
    final vRight = ((scrollOffset + viewW) / contentW).clamp(0.0, 1.0);
    final fadeFrac =
        (16.0 / contentW).clamp(0.004, math.max(0.004, (vRight - vLeft) * 0.22));
    // Applied ONLY to icon/indicator layers (never wrapping the BackdropFilter
    // lens layer) so Impeller backdrop sampling stays 100% aligned.
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          if (canLeft) Colors.transparent else Colors.white,
          Colors.white,
          Colors.white,
          if (canRight) Colors.transparent else Colors.white,
        ],
        stops: [
          canLeft ? vLeft : 0.0,
          canLeft ? (vLeft + fadeFrac).clamp(0.0, 1.0) : 0.0,
          canRight ? (vRight - fadeFrac).clamp(0.0, 1.0) : 1.0,
          canRight ? vRight : 1.0,
        ],
      ).createShader(bounds),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final defaultIndicatorColor = widget.isDarkGlass
        ? Colors.white.withValues(alpha: 0.1)
        : Colors.black.withValues(alpha: 0.1);
    final indicatorSettings = widget.tuning.toIndicatorSettings();
    final jellyPhysics = widget.tuning.enableJellyPhysics
        ? IndicatorJellyPhysics.native
        : IndicatorJellyPhysics.disabled;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : (_liveItemCount * _preferredSlotWidth + _trackInset * 2.0);

        return AnimatedBuilder(
          animation: Listenable.merge([_entryAnimTick, _scrollOffsetNotifier]),
          builder: (context, _) {
            final layout = _resolveLayout(maxWidth);
            _lastLayout = layout;
            _scheduleStartAnchorReport(layout);
            _scheduleSearchAnchorReport(layout);
            final liveCount = layout.liveCount;
            final trackWidth = layout.contentTrackWidth;
            final hasActiveSlot = _activeWindowLiveIndex != null;
            final scrollOffset =
                _scrollCtrl.hasClients ? _scrollCtrl.offset : 0.0;

            final Rect? lensClipBounds = layout.needsScroll
                ? Rect.fromLTRB(
                    scrollOffset,
                    -16.0,
                    scrollOffset + layout.viewportTrackWidth,
                    _barHeight + 24.0,
                  )
                : null;

            final interactiveTrack = SizedBox(
              key: _trackKey,
              width: trackWidth,
              height: _barHeight,
              child: MouseRegion(
                cursor: _isDragging
                    ? SystemMouseCursors.grabbing
                    : SystemMouseCursors.click,
                onEnter: (event) {
                  if (_isDragging) return;
                  final nextIdx =
                      _liveSlotFromLocalDx(event.localPosition.dx, layout);
                  final nextKey = layout.liveSlots[nextIdx].slot.key;
                  if (_hoveredKey != nextKey) {
                    setState(() {
                      _hoveredKey = nextKey;
                      _updateMotionTargets();
                    });
                  }
                  _notifyLiveSlotHover(nextIdx, layout);
                },
                onHover: (event) {
                  if (_isDragging) return;
                  final nextIdx =
                      _liveSlotFromLocalDx(event.localPosition.dx, layout);
                  final nextKey = layout.liveSlots[nextIdx].slot.key;
                  if (_hoveredKey != nextKey) {
                    setState(() {
                      _hoveredKey = nextKey;
                      _updateMotionTargets();
                    });
                    _notifyLiveSlotHover(nextIdx, layout);
                  }
                },
                onExit: (_) {
                  widget.onHideTooltip?.call();
                  widget.onLeaveAppStrip?.call();
                  if (_hoveredKey != null) {
                    setState(() {
                      _hoveredKey = null;
                      _isPressed = false;
                      _updateMotionTargets();
                    });
                  }
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerSignal: (event) {
                    if (event is PointerScrollEvent &&
                        layout.needsScroll &&
                        _scrollCtrl.hasClients &&
                        _scrollCtrl.position.maxScrollExtent > 0.5) {
                      final delta = event.scrollDelta.dx != 0.0
                          ? event.scrollDelta.dx
                          : event.scrollDelta.dy;
                      if (delta != 0.0) {
                        widget.onHideTooltip?.call();
                        final nextOffset = (_scrollCtrl.offset + delta * 1.15)
                            .clamp(0.0, _scrollCtrl.position.maxScrollExtent);
                        _scrollCtrl.jumpTo(nextOffset);
                      }
                    }
                  },
                  onPointerDown: (event) {
                    widget.onHideTooltip?.call();
                    if (event.buttons == kMiddleMouseButton) {
                      final liveIdx =
                          _liveSlotFromLocalDx(event.localPosition.dx, layout);
                      final slot = layout.liveSlots[liveIdx].slot;
                      if (slot.kind == _SlotKind.app && slot.window != null) {
                        final win = slot.window!;
                        if (win.isRunning && win.hwnd != 0) {
                          widget.onLaunchNewInstance(win.hwnd);
                        } else if (widget.onTapAppItem != null) {
                          widget.onTapAppItem!(
                            win,
                            _liveSlotGlobalCenterX(liveIdx, layout),
                          );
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
                      final liveIdx = _liveSlotFromLocalDx(
                        details.localPosition.dx,
                        layout,
                      );
                      _activateLiveSlot(liveIdx, layout);
                    },
                    onSecondaryTapUp: (details) {
                      widget.onHideTooltip?.call();
                      widget.onSecondaryTapGlobal?.call(details.globalPosition);
                      final liveIdx = _liveSlotFromLocalDx(
                        details.localPosition.dx,
                        layout,
                      );
                      final slot = layout.liveSlots[liveIdx].slot;
                      final anchorX = _liveSlotGlobalCenterX(liveIdx, layout);
                      if (slot.kind == _SlotKind.start) {
                        widget.onStartSecondaryTap(anchorX);
                      } else if (slot.kind == _SlotKind.app &&
                          slot.window != null) {
                        final item = slot.window!;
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
                        _hoveredKey = null;
                        _dragAlign = _alignmentFromLocalDx(
                          details.localPosition.dx,
                          trackWidth,
                          liveCount,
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
                          liveCount,
                        );
                        _updateMotionTargets();
                      });
                    },
                    onHorizontalDragEnd: (details) {
                      final relX =
                          ((_dragAlign ?? _currentTargetAlign) + 1.0) / 2.0;
                      final velocityRel =
                          details.velocity.pixelsPerSecond.dx / trackWidth;
                      final projected =
                          (relX + velocityRel * 0.12).clamp(0.0, 1.0);
                      final targetSlot = (projected * (liveCount - 1))
                          .round()
                          .clamp(0, liveCount - 1);
                      setState(() {
                        _isDragging = false;
                        _isPressed = false;
                        _dragAlign = null;
                      });
                      _activateLiveSlot(targetSlot, layout);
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
                          animation:
                              Listenable.merge([_trailCtrl, _stretchCtrl]),
                          builder: (context, _) {
                            final jelly = jellyPhysics.enabled
                                ? IndicatorJelly.resolve(
                                    lead: leadValue,
                                    trail: _trailCtrl.value,
                                    itemCount: liveCount,
                                    travelDirection: _travelDirection,
                                    dragging: _isDragging,
                                    stretch: _stretchCtrl.value,
                                    flatten: _stretchCtrl.value.abs() * 0.18,
                                    physics: jellyPhysics,
                                  )
                                : IndicatorJelly.identity;

                            final previewPinned = _previewPinnedEntry() != null;
                            final effectiveVisible =
                                widget.startMenuOpen ||
                                previewPinned ||
                                hasActiveSlot ||
                                _hoveredKey != null ||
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
                            } else if (_hoveredKey != null ||
                                widget.startMenuOpen ||
                                previewPinned) {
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
                                final clampedThickness =
                                    thickness.clamp(0.0, 1.0);
                                final pillTabIndex = liveCount <= 1
                                    ? 0.0
                                    : ((leadValue + 1.0) * 0.5) *
                                        (liveCount - 1);
                                final maxScale = effectiveVisible
                                    ? (ui.lerpDouble(
                                          1.0,
                                          _magnification,
                                          clampedThickness,
                                        ) ??
                                        1.0)
                                    : 1.0;

                                final restingPillRect = effectiveVisible
                                    ? _computePillRect(
                                        layout: layout,
                                        leadValue: leadValue,
                                        thickness: clampedThickness,
                                        jelly: jelly,
                                      )
                                    : Rect.zero;
                                final lensPillRect =
                                    (effectiveVisible &&
                                            clampedThickness > 0.02)
                                        ? restingPillRect
                                        : Rect.zero;

                                final iconRow = _maybeWrapIconEdgeFade(
                                  layout: layout,
                                  scrollOffset: scrollOffset,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: _trackInset,
                                    ),
                                    height: _barHeight,
                                    child: _buildSlotRow(
                                      layout: layout,
                                      pillTabIndex: pillTabIndex,
                                      maxScale: maxScale,
                                    ),
                                  ),
                                );

                                return Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    // Layer 1: Exact resting selection pill behind icons
                                    // (stays locked to live slot bounds even mid-enter/exit).
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: CustomPaint(
                                          painter: _RestingSelectionPillPainter(
                                            pillRect: restingPillRect,
                                            borderRadius:
                                                _indicatorBorderRadius,
                                            color: defaultIndicatorColor,
                                            visible: effectiveVisible,
                                          ),
                                        ),
                                      ),
                                    ),

                                    // Layer 2: Smoothly animated & proximity-scaled icons
                                    Positioned.fill(child: iconRow),

                                    // Layer 3: Single-pass analytic SDF liquid lens
                                    Positioned.fill(
                                      child: LiquidTaskbarLensIndicator(
                                        pillRect: lensPillRect,
                                        borderRadius: _indicatorBorderRadius,
                                        visibility: effectiveVisible
                                            ? clampedThickness
                                            : 0.0,
                                        pinchStrength: _pinchStrength,
                                        settings: indicatorSettings,
                                        isDarkGlass: widget.isDarkGlass,
                                        clipBounds: lensClipBounds,
                                      ),
                                    ),

                                    // Layer 4: Crisp active/running underlines rendered
                                    // ABOVE the refractive glass lens in lockstep width.
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: _maybeWrapIconEdgeFade(
                                          layout: layout,
                                          scrollOffset: scrollOffset,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: _trackInset,
                                            ),
                                            height: _barHeight,
                                            child: _buildRunningIndicatorsRow(
                                              layout: layout,
                                              hoveredKey: _hoveredKey,
                                            ),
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
            );

            final scrollableTrack = SingleChildScrollView(
              controller: _scrollCtrl,
              scrollDirection: Axis.horizontal,
              physics: layout.needsScroll
                  ? const ClampingScrollPhysics()
                  : const NeverScrollableScrollPhysics(),
              child: interactiveTrack,
            );

            return SizedBox(
              width: maxWidth,
              height: _barHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  if (widget.emptyAreaBackground != null)
                    Positioned.fill(child: widget.emptyAreaBackground!),
                  Positioned(
                    left: layout.actualTrackLeft,
                    top: 0.0,
                    width: layout.viewportTrackWidth,
                    height: _barHeight,
                    child: scrollableTrack,
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSlotRow({
    required _TrackLayoutSnapshot layout,
    required double pillTabIndex,
    required double maxScale,
  }) {
    final slotW = layout.effectiveSlotWidth;
    final iconSize = layout.effectiveIconSize;
    return Row(
      textDirection: TextDirection.ltr,
      children: [
        for (final v in layout.visualSlots)
          SizedBox(
            key: ValueKey<String>('slot_${v.slot.key}'),
            width: v.width,
            height: _barHeight,
            child: v.width <= 0.5
                ? const SizedBox.shrink()
                : OverflowBox(
                    minWidth: 0.0,
                    maxWidth: math.max(slotW, v.width),
                    minHeight: 0.0,
                    maxHeight: _barHeight,
                    child: SizedBox(
                      width: slotW,
                      height: _barHeight,
                      child: _buildAnimatedSlotVisual(
                        v: v,
                        iconSize: iconSize,
                        pillTabIndex: pillTabIndex,
                        maxScale: maxScale,
                      ),
                    ),
                  ),
          ),
      ],
    );
  }

  Widget _buildAnimatedSlotVisual({
    required _VisualSlotGeom v,
    required double iconSize,
    required double pillTabIndex,
    required double maxScale,
  }) {
    final proximityScale = (!v.isExiting && maxScale > 1.001 && v.liveIndex >= 0)
        ? _tabProximityScale(pillTabIndex, v.liveIndex, maxScale)
        : 1.0;

    final entry = v.entry;
    if (entry == null) {
      return Transform.scale(
        scale: proximityScale,
        child: _buildSlotContent(slot: v.slot, iconSize: iconSize),
      );
    }

    final animScale = entry.iconScale;
    final animDy = entry.iconTranslateY;
    final animOpacity = entry.iconOpacity;
    Widget content = _buildSlotContent(slot: v.slot, iconSize: iconSize);
    final combinedScale = proximityScale * animScale;
    if ((combinedScale - 1.0).abs() > 0.001) {
      content = Transform.scale(scale: combinedScale, child: content);
    }
    if (animDy.abs() > 0.05) {
      content = Transform.translate(offset: Offset(0.0, animDy), child: content);
    }
    if (animOpacity < 0.999) {
      content = Opacity(opacity: animOpacity, child: content);
    }
    return content;
  }

  Widget _buildRunningIndicatorsRow({
    required _TrackLayoutSnapshot layout,
    required String? hoveredKey,
  }) {
    final slotW = layout.effectiveSlotWidth;
    return Row(
      textDirection: TextDirection.ltr,
      children: [
        for (final v in layout.visualSlots)
          SizedBox(
            key: ValueKey<String>('ind_${v.slot.key}'),
            width: v.width,
            height: _barHeight,
            child: v.width < 6.0
                ? const SizedBox.shrink()
                : OverflowBox(
                    minWidth: 0.0,
                    maxWidth: math.max(slotW, v.width),
                    minHeight: 0.0,
                    maxHeight: _barHeight,
                    child: SizedBox(
                      width: slotW,
                      height: _barHeight,
                      child: _buildRunningIndicatorForSlot(
                        v: v,
                        isHovered: !v.isExiting && hoveredKey == v.slot.key,
                      ),
                    ),
                  ),
          ),
      ],
    );
  }

  Widget _buildRunningIndicatorForSlot({
    required _VisualSlotGeom v,
    required bool isHovered,
  }) {
    final win = v.slot.window;
    if (v.slot.kind != _SlotKind.app || win == null) {
      return const SizedBox.shrink();
    }

    final isRunning = win.isRunning;
    final isActiveApp = isRunning && win.isActive;
    final isMulti = isRunning && win.hasMultipleWindows;
    final entryOpacity = v.entry?.iconOpacity ?? 1.0;

    final indicatorColor = isActiveApp
        ? const Color(0xFF0A84FF)
        : (widget.isDarkGlass
            ? Colors.white.withValues(alpha: isHovered ? 0.90 : 0.68)
            : Colors.white.withValues(alpha: isHovered ? 0.96 : 0.84));
    final secondaryColor = isActiveApp
        ? const Color(0xFF0A84FF).withValues(alpha: 0.56)
        : (widget.isDarkGlass
            ? Colors.white.withValues(alpha: isHovered ? 0.56 : 0.40)
            : Colors.white.withValues(alpha: isHovered ? 0.68 : 0.52));
    final pillHeight = isActiveApp ? 3.0 : 2.5;
    final glowShadow = isActiveApp
        ? [
            BoxShadow(
              color: const Color(0xFF0A84FF).withValues(alpha: 0.36),
              blurRadius: 3,
            ),
          ]
        : null;

    final pill = isMulti
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: PrismMotion.emphasizedDecelerate,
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
                curve: PrismMotion.emphasizedDecelerate,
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
            curve: PrismMotion.emphasizedDecelerate,
            width: isRunning
                ? (isActiveApp ? 16.0 : (isHovered ? 11.0 : 8.0))
                : 0.0,
            height: pillHeight,
            decoration: BoxDecoration(
              color: indicatorColor,
              borderRadius: BorderRadius.circular(999),
              boxShadow: glowShadow,
            ),
          );

    Widget animatedPill = AnimatedOpacity(
      duration: const Duration(milliseconds: 190),
      curve: PrismMotion.decelerate,
      opacity: isRunning ? 1.0 : 0.0,
      child: AnimatedScale(
        duration: const Duration(milliseconds: 200),
        curve: PrismMotion.popCurve,
        scale: isRunning ? 1.0 : 0.4,
        child: pill,
      ),
    );
    if (entryOpacity < 0.999) {
      animatedPill = Opacity(opacity: entryOpacity, child: animatedPill);
    }

    final compactT = ((48.0 - _barHeight) / 6.0).clamp(0.0, 1.0);
    final pillBottomPad = ui.lerpDouble(5.5, 3.5, compactT) ?? 5.5;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.only(bottom: pillBottomPad),
        child: animatedPill,
      ),
    );
  }

  Widget _buildSlotContent({
    required _TaskbarSlot slot,
    required double iconSize,
  }) {
    final Widget iconWidget;
    final systemGlyphSize = (iconSize * 0.80).clamp(14.0, 26.0);

    switch (slot.kind) {
      case _SlotKind.start:
        iconWidget = Center(child: WindowsLogoGlyph(size: systemGlyphSize));
      case _SlotKind.search:
        iconWidget = Center(child: SearchRingGlyph(size: systemGlyphSize));
      case _SlotKind.app:
        final win = slot.window!;
        final isRunningApp = win.isRunning;
        final compactT = ((48.0 - _barHeight) / 6.0).clamp(0.0, 1.0);
        final iconBottomPad = ui.lerpDouble(4.0, 3.0, compactT) ?? 4.0;
        iconWidget = Center(
          child: AnimatedPadding(
            duration: const Duration(milliseconds: 180),
            curve: PrismMotion.emphasizedDecelerate,
            padding: EdgeInsets.only(
              bottom: isRunningApp ? iconBottomPad : 0.0,
            ),
            child: _buildAppIcon(win, iconSize),
          ),
        );
    }

    return SizedBox(
      height: _barHeight,
      child: iconWidget,
    );
  }

  Widget _buildAppIcon(AppWindowItem win, double iconSize) {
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
        width: iconSize,
        height: iconSize,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: -col * iconSize,
              top: -row * iconSize,
              width: iconSize * cols,
              height: iconSize * rows,
              child: Texture(
                textureId: widget.iconAtlasTextureId,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ],
        ),
      );
    }
    return _fallbackGlyph(win.exePath, iconSize);
  }

  Widget _fallbackGlyph(String exePath, double iconSize) {
    final lower = exePath.toLowerCase();
    if (lower.endsWith('explorer.exe')) {
      return _demoBadgeIcon(
        Icons.folder_rounded,
        const [Color(0xFFFBBF24), Color(0xFFF59E0B)],
        iconSize,
      );
    }
    if (lower.endsWith('msedge.exe')) {
      return _demoBadgeIcon(
        Icons.public_rounded,
        const [Color(0xFF38BDF8), Color(0xFF0284C7)],
        iconSize,
      );
    }
    if (lower.endsWith('code.exe')) {
      return _demoBadgeIcon(
        Icons.code_rounded,
        const [Color(0xFF60A5FA), Color(0xFF2563EB)],
        iconSize,
      );
    }
    if (lower.endsWith('wt.exe')) {
      return _demoBadgeIcon(
        Icons.terminal_rounded,
        const [Color(0xFF818CF8), Color(0xFF4F46E5)],
        iconSize,
      );
    }
    return Icon(
      Icons.apps_rounded,
      size: (iconSize * 0.92).clamp(15.0, 30.0),
      color: widget.isDarkGlass
          ? Colors.white.withValues(alpha: 0.88)
          : const Color(0xFF1F2329),
    );
  }

  Widget _demoBadgeIcon(IconData icon, List<Color> colors, double iconSize) {
    final dim = iconSize.clamp(16.0, 30.0);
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

class _RestingSelectionPillPainter extends CustomPainter {
  const _RestingSelectionPillPainter({
    required this.pillRect,
    required this.borderRadius,
    required this.color,
    required this.visible,
  });

  final Rect pillRect;
  final double borderRadius;
  final Color color;
  final bool visible;

  @override
  void paint(Canvas canvas, Size size) {
    if (!visible || pillRect.isEmpty) return;
    final maxR = pillRect.shortestSide * 0.5;
    final r = Radius.circular(math.min(borderRadius, maxR));
    final paint = Paint()
      ..isAntiAlias = true
      ..color = color;
    canvas.drawRRect(RRect.fromRectAndRadius(pillRect, r), paint);
  }

  @override
  bool shouldRepaint(_RestingSelectionPillPainter oldDelegate) =>
      oldDelegate.pillRect != pillRect ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.color != color ||
      oldDelegate.visible != visible;
}
