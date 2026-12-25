import 'dart:async';
import 'dart:typed_data';

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'installer/liquid_glass_installer_app.dart';
import 'models/taskbar_models.dart';
import 'services/native_bridge.dart';
import 'settings/liquid_glass_settings_app.dart';
import 'widgets/liquid_backdrop_layer.dart';
import 'widgets/liquid_context_menu.dart';
import 'widgets/liquid_control_center.dart';
import 'widgets/liquid_everything_search.dart';
import 'widgets/liquid_popup_surface.dart';
import 'widgets/liquid_start_menu.dart';
import 'widgets/liquid_taskbar_lens_indicator.dart';
import 'widgets/liquid_taskbar_tab_strip.dart';
import 'widgets/liquid_tray_overflow.dart';
import 'widgets/liquid_volume_popup.dart';
import 'widgets/liquid_window_preview.dart';
import 'widgets/liquid_winx_menu.dart';
import 'widgets/system_tray_area.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Cap decoded image cache tightly (taskbar uses native GPU texture atlas).
  PaintingBinding.instance.imageCache
    ..maximumSize = 40
    ..maximumSizeBytes = 16 << 20;
  final isSettings = args.contains('--settings');
  final isInstaller = args.contains('--installer');
  final isUninstall = args.contains('--uninstall');

  await Future.wait([
    LiquidGlassWidgets.initialize(
      warmUpMode: GlassWarmUpMode.auto,
      enablePerformanceMonitor: false,
    ),
    if (!isSettings && !isInstaller && !isUninstall) ...[
      LiquidPopupGlassPlate.preWarm(),
      LiquidTaskbarLensIndicator.preWarm(),
    ],
  ]);

  if (isInstaller || isUninstall) {
    runApp(LiquidGlassInstallerApp(isUninstallMode: isUninstall));
    return;
  }

  if (isSettings) {
    runApp(const LiquidGlassSettingsApp());
    return;
  }

  runApp(
    const LiquidGlassTaskbarApp(),
  );
}

enum _OverlayKind {
  contextMenu,
  winX,
  controlCenter,
  startMenu,
  everythingSearch,
  trayOverflow,
  windowPreview,
}

class _ActiveOverlay {
  const _ActiveOverlay({
    required this.id,
    required this.kind,
    required this.left,
    required this.width,
    required this.height,
    required this.baseWidth,
    required this.baseHeight,
    required this.radius,
    this.contextMenuItems = const [],
    this.previewGroupKey,
    this.previewAnchorX,
    this.previewLayout,
    this.previewFallbackItem,
  });

  final int id;
  final _OverlayKind kind;
  final double left;
  final double width;
  final double height;
  final double baseWidth;
  final double baseHeight;
  final double radius;
  final List<LiquidContextMenuAction> contextMenuItems;
  final String? previewGroupKey;
  final double? previewAnchorX;
  final WindowPreviewLayout? previewLayout;
  final AppWindowItem? previewFallbackItem;
}

class LiquidGlassTaskbarApp extends StatefulWidget {
  const LiquidGlassTaskbarApp({
    this.enableNativeBridge = true,
    this.initialSystemStatus = const SystemStatus(),
    this.initialWindows = const [],
    this.initialControlCenterState = const ControlCenterState(),
    this.initialStartMenuData = const StartMenuData(),
    this.initialTrayIcons = const [],
    this.initialEverythingStatus = const EverythingStatus(),
    this.initialEverythingResponse = const EverythingSearchResponse(),
    super.key,
  });

  final bool enableNativeBridge;
  final SystemStatus initialSystemStatus;
  final List<AppWindowItem> initialWindows;
  final ControlCenterState initialControlCenterState;
  final StartMenuData initialStartMenuData;
  final List<TrayIconItem> initialTrayIcons;
  final EverythingStatus initialEverythingStatus;
  final EverythingSearchResponse initialEverythingResponse;

  @override
  State<LiquidGlassTaskbarApp> createState() => _LiquidGlassTaskbarAppState();
}

class _LiquidGlassTaskbarAppState extends State<LiquidGlassTaskbarApp> {
  GlassTuningConfig _tuning = const GlassTuningConfig();

  @override
  Widget build(BuildContext context) {
    final brightness =
        _tuning.isDarkGlass ? Brightness.dark : Brightness.light;
    return LiquidGlassWidgets.wrap(
      adaptiveQuality: false,
      respectSystemAccessibility: false,
      theme: GlassThemeData.ios27(brightness: brightness),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Liquid Glass Bar',
        themeMode: _tuning.isDarkGlass ? ThemeMode.dark : ThemeMode.light,
        theme: ThemeData(
          brightness: Brightness.light,
          fontFamily: 'Microsoft YaHei UI',
          fontFamilyFallback: const [
            'Segoe UI Variable',
            'Segoe UI',
            'Microsoft YaHei',
          ],
          scaffoldBackgroundColor: Colors.transparent,
        ),
        darkTheme: ThemeData(
          brightness: Brightness.dark,
          fontFamily: 'Microsoft YaHei UI',
          fontFamilyFallback: const [
            'Segoe UI Variable',
            'Segoe UI',
            'Microsoft YaHei',
          ],
          scaffoldBackgroundColor: Colors.transparent,
        ),
        home: TaskbarShellPage(
          enableNativeBridge: widget.enableNativeBridge,
          initialSystemStatus: widget.initialSystemStatus,
          initialWindows: widget.initialWindows,
          initialControlCenterState: widget.initialControlCenterState,
          initialStartMenuData: widget.initialStartMenuData,
          initialTrayIcons: widget.initialTrayIcons,
          initialEverythingStatus: widget.initialEverythingStatus,
          initialEverythingResponse: widget.initialEverythingResponse,
          tuning: _tuning,
          onTuningChanged: (next) => setState(() => _tuning = next),
        ),
      ),
    );
  }
}

class TaskbarShellPage extends StatefulWidget {
  const TaskbarShellPage({
    required this.enableNativeBridge,
    required this.tuning,
    required this.onTuningChanged,
    this.initialSystemStatus = const SystemStatus(),
    this.initialWindows = const [],
    this.initialControlCenterState = const ControlCenterState(),
    this.initialStartMenuData = const StartMenuData(),
    this.initialTrayIcons = const [],
    this.initialEverythingStatus = const EverythingStatus(),
    this.initialEverythingResponse = const EverythingSearchResponse(),
    super.key,
  });

  final bool enableNativeBridge;
  final SystemStatus initialSystemStatus;
  final List<AppWindowItem> initialWindows;
  final ControlCenterState initialControlCenterState;
  final StartMenuData initialStartMenuData;
  final List<TrayIconItem> initialTrayIcons;
  final EverythingStatus initialEverythingStatus;
  final EverythingSearchResponse initialEverythingResponse;
  final GlassTuningConfig tuning;
  final ValueChanged<GlassTuningConfig> onTuningChanged;

  @override
  State<TaskbarShellPage> createState() => _TaskbarShellPageState();
}

class _TaskbarShellPageState extends State<TaskbarShellPage> {
  static const double _baseHeadroom = 640.0;
  static const double _menuGapAboveBar = 10.0;
  static const Duration _volumeAutoHideDelay = Duration(milliseconds: 1400);

  BackdropInfo _backdrop = const BackdropInfo();
  BackdropInfo _overlayBackdrop = const BackdropInfo();
  final ValueNotifier<int> _overlayRevision = ValueNotifier<int>(0);
  late List<AppWindowItem> _windows = widget.initialWindows;
  late SystemStatus _systemStatus = widget.initialSystemStatus;
  late ControlCenterState _controlState = widget.initialControlCenterState;
  late StartMenuData _startMenuData = widget.initialStartMenuData;
  bool _startMenuLoading = false;
  late List<TrayIconItem> _trayIcons = widget.initialTrayIcons;
  late EverythingStatus _everythingStatus = widget.initialEverythingStatus;
  late EverythingSearchResponse _everythingResponse =
      widget.initialEverythingResponse;
  final List<String> _recentSearchQueries = [];
  int _searchRequestSeq = 0;
  String? _trayUipiNotice;
  double _lastTrayAnchorX = 0.0;
  DateTime _now = DateTime.now();

  double _lastViewportWidth = 1280.0;
  _ActiveOverlay? _activeOverlay;
  bool _overlayVisible = false;
  Timer? _overlayCloseFallbackTimer;
  int _overlaySeq = 0;

  bool _isOverlayLogicallyOpen(_OverlayKind kind) =>
      _activeOverlay?.kind == kind && _overlayVisible;

  bool get _hasBlockingNonPreviewOverlay =>
      _overlayVisible &&
      _activeOverlay != null &&
      _activeOverlay!.kind != _OverlayKind.windowPreview;

  Timer? _previewShowTimer;
  Timer? _previewHideTimer;
  String? _hoveredPreviewGroupKey;
  double _hoveredPreviewAnchorX = 0.0;
  String? _suppressedPreviewGroupKey;
  bool _pointerInPreview = false;

  bool _volumePopupMounted = false;
  bool _volumePopupVisible = false;
  double _volumePopupLeft = 0.0;
  bool _isDraggingVolumeSlider = false;
  double? _optimisticVolume;
  Timer? _volumeHideTimer;
  Timer? _volumeOptimisticClearTimer;

  bool _refreshInFlight = false;
  late final NativeTooltipHelper _tooltip;

  double get _effectiveVolume {
    if (_optimisticVolume != null) {
      return _optimisticVolume!.clamp(0.0, 1.0);
    }
    return _systemStatus.muted ? 0.0 : _systemStatus.volume.clamp(0.0, 1.0);
  }

  StreamSubscription<void>? _winEventsSub;
  StreamSubscription<ConfigUpdatePayload>? _configSub;
  StreamSubscription<BackdropInfo>? _backdropSub;
  StreamSubscription<SystemStatus>? _statusSub;
  StreamSubscription<void>? _dismissMenuSub;
  StreamSubscription<String>? _hotkeySub;
  StreamSubscription<ControlCenterState>? _ccUpdatedSub;
  StreamSubscription<StartMenuData>? _startUpdatedSub;
  StreamSubscription<List<TrayIconItem>>? _trayIconsSub;
  StreamSubscription<EverythingSearchResponse>? _everythingSearchSub;
  Timer? _pollTimer;
  Timer? _clockTimer;

  @override
  void initState() {
    super.initState();
    _tooltip = NativeTooltipHelper(
      isEnabled: () =>
          widget.enableNativeBridge && widget.tuning.enableHoverTooltip,
    );
    if (widget.enableNativeBridge) {
      _initNative();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(NativeBridge.instance.notifyFirstFrameReady());
        }
      });
    }
    _scheduleNextMinuteTick();
  }

  void _scheduleNextMinuteTick() {
    _clockTimer?.cancel();
    final now = DateTime.now();
    final remainingMs = ((60 - now.second) * 1000 - now.millisecond + 80)
        .clamp(1000, 61000);
    _clockTimer = Timer(Duration(milliseconds: remainingMs), () {
      if (!mounted) return;
      final tick = DateTime.now();
      if (tick.minute != _now.minute || tick.day != _now.day) {
        setState(() => _now = tick);
      }
      _scheduleNextMinuteTick();
    });
  }

  Future<void> _initNative() async {
    final savedJson = await NativeBridge.instance.loadConfigJson();
    if (savedJson.isNotEmpty && mounted) {
      widget.onTuningChanged(GlassTuningConfig.tryParseJson(savedJson));
    }

    await _refreshBackdrop();
    await _refreshWindowsAndStatus();

    _winEventsSub = NativeBridge.instance.onWindowsChanged.listen((_) {
      _refreshWindowsAndStatus();
    });

    _configSub = NativeBridge.instance.onConfigUpdated.listen((payload) {
      if (!mounted) return;
      if ((payload.config.popupScale - widget.tuning.popupScale).abs() >
          0.001) {
        _closeOverlay(immediate: true);
        _dismissVolumePopupImmediate();
      }
      widget.onTuningChanged(payload.config);
      if (payload.backdrop != null) {
        _applyBackdropFromNative(payload.backdrop!);
      }
    });

    _backdropSub = NativeBridge.instance.onBackdropChanged.listen((info) {
      if (!mounted) return;
      _applyBackdropFromNative(info);
    });

    _statusSub = NativeBridge.instance.onStatusChanged.listen((status) {
      if (!mounted) return;
      setState(() {
        _systemStatus = status;
        if (!_isDraggingVolumeSlider &&
            _optimisticVolume != null &&
            (status.volume - _optimisticVolume!).abs() < 0.015) {
          _optimisticVolume = null;
          _volumeOptimisticClearTimer?.cancel();
        }
      });
    });

    _dismissMenuSub = NativeBridge.instance.onDismissContextMenu.listen((_) {
      _closeOverlay(notifyNative: false);
    });

    _hotkeySub = NativeBridge.instance.onGlobalHotkey.listen((action) {
      if (!mounted) return;
      final vw = _lastViewportWidth;
      switch (action) {
        case 'winX':
          _toggleWinXMenu(vw * 0.5 - 110.0, vw);
        case 'quickSettings':
          _toggleControlCenter(vw - 118.0, vw);
        case 'startMenu':
          _toggleStartMenu(vw);
        case 'search':
          _toggleEverythingSearch(vw);
      }
    });

    _ccUpdatedSub =
        NativeBridge.instance.onControlCenterUpdated.listen((state) {
      if (!mounted) return;
      setState(() => _controlState = state);
    });

    _startUpdatedSub = NativeBridge.instance.onStartMenuUpdated.listen((data) {
      if (!mounted) return;
      _applyStartMenuData(data);
    });

    _trayIconsSub = NativeBridge.instance.onTrayIconsUpdated.listen((icons) {
      if (!mounted) return;
      setState(() => _trayIcons = icons);
      _syncOpenTrayOverlayGeometry();
    });

    _everythingSearchSub =
        NativeBridge.instance.onEverythingSearchResults.listen((res) {
      if (!mounted || res.requestId < _searchRequestSeq) return;
      setState(() {
        _everythingResponse = res;
        _everythingStatus = EverythingStatus(
          running: res.everythingRunning,
          installed: _everythingStatus.installed || res.everythingRunning,
        );
      });
    });

    unawaited(_refreshTrayIcons());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_refreshStartMenuApps());
      }
    });

    // WinEventProc pushes onWindowsChanged and StatusWorkerLoop pushes
    // onStatusChanged on changes; keep a low-frequency 5s fallback only.
    _pollTimer = Timer.periodic(const Duration(milliseconds: 5000), (_) {
      _refreshWindowsOnly();
    });
  }

  Future<void> _refreshWindowsOnly() async {
    if (_refreshInFlight) return;
    _refreshInFlight = true;
    try {
      final nextWindows = await NativeBridge.instance.getRunningWindows();
      if (!mounted) return;
      bool windowsEqual = nextWindows.length == _windows.length;
      if (windowsEqual) {
        for (var i = 0; i < nextWindows.length; i++) {
          if (!nextWindows[i].sameStateAs(_windows[i])) {
            windowsEqual = false;
            break;
          }
        }
      }
      if (windowsEqual) return;
      setState(() {
        _windows = nextWindows;
      });
      _syncOpenPreviewOverlayGeometry();
    } finally {
      _refreshInFlight = false;
    }
  }

  Future<void> _refreshBackdrop() async {
    final info = await NativeBridge.instance.getBackdropInfo();
    if (!mounted) return;
    _applyBackdropFromNative(info);
  }

  Future<void> _refreshWindowsAndStatus() async {
    if (_refreshInFlight) return;
    _refreshInFlight = true;
    try {
      final results = await Future.wait([
        NativeBridge.instance.getRunningWindows(),
        NativeBridge.instance.getSystemStatus(),
      ]);
      if (!mounted) return;
      final nextWindows = results[0] as List<AppWindowItem>;
      final nextStatus = results[1] as SystemStatus;

      bool windowsEqual = nextWindows.length == _windows.length;
      if (windowsEqual) {
        for (var i = 0; i < nextWindows.length; i++) {
          if (!nextWindows[i].sameStateAs(_windows[i])) {
            windowsEqual = false;
            break;
          }
        }
      }
      final statusEqual = nextStatus.sameStateAs(_systemStatus);
      if (windowsEqual && statusEqual) {
        return;
      }

      setState(() {
        _windows = nextWindows;
        _systemStatus = nextStatus;
      });
      _syncOpenPreviewOverlayGeometry();
    } finally {
      _refreshInFlight = false;
    }
  }

  Future<void> _refreshControlCenterState() async {
    if (!widget.enableNativeBridge) return;
    final state = await NativeBridge.instance.getControlCenterState();
    if (!mounted) return;
    setState(() => _controlState = state);
  }

  void _applyStartMenuData(StartMenuData data) {
    if (data.revision != 0 && data.revision < _startMenuData.revision) {
      return;
    }
    setState(() {
      _startMenuData = data;
      _startMenuLoading = data.isScanning && data.apps.isEmpty;
    });
  }

  Future<void> _refreshStartMenuApps({bool forceRefresh = false}) async {
    if (!widget.enableNativeBridge) return;
    if (_startMenuData.apps.isEmpty && !_startMenuLoading && mounted) {
      setState(() => _startMenuLoading = true);
    }
    final data = await NativeBridge.instance.getStartMenuApps(
      forceRefresh: forceRefresh,
    );
    if (!mounted) return;
    if (data == null) {
      if (_startMenuLoading) {
        setState(() => _startMenuLoading = false);
      }
      return;
    }
    _applyStartMenuData(data);
  }

  Future<void> _refreshEverythingStatus() async {
    if (!widget.enableNativeBridge) return;
    final status = await NativeBridge.instance.getEverythingStatus();
    if (!mounted) return;
    setState(() => _everythingStatus = status);
  }

  void _recordRecentSearchQuery(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    _recentSearchQueries.removeWhere(
      (e) => e.toLowerCase() == trimmed.toLowerCase(),
    );
    _recentSearchQueries.insert(0, trimmed);
    if (_recentSearchQueries.length > 8) {
      _recentSearchQueries.removeRange(8, _recentSearchQueries.length);
    }
  }

  Future<void> _refreshTrayIcons() async {
    if (!widget.enableNativeBridge) return;
    final icons = await NativeBridge.instance.getTrayIcons();
    if (!mounted) return;
    setState(() => _trayIcons = icons);
    _syncOpenTrayOverlayGeometry();
  }

  bool _barBackdropChanged(BackdropInfo a, BackdropInfo b) =>
      a.textureId != b.textureId ||
      a.captureWidth != b.captureWidth ||
      a.captureHeight != b.captureHeight ||
      a.marginLeft != b.marginLeft ||
      a.marginTop != b.marginTop ||
      a.marginRight != b.marginRight ||
      a.marginBottom != b.marginBottom ||
      a.iconAtlasTextureId != b.iconAtlasTextureId ||
      a.iconAtlasCols != b.iconAtlasCols ||
      a.iconAtlasRows != b.iconAtlasRows ||
      a.startMenuAtlasTextureId != b.startMenuAtlasTextureId ||
      a.startMenuAtlasCols != b.startMenuAtlasCols ||
      a.startMenuAtlasRows != b.startMenuAtlasRows;

  void _notifyOverlayChanged() {
    if (!mounted) return;
    _overlayRevision.value = _overlayRevision.value + 1;
  }

  void _applyBackdropFromNative(BackdropInfo next, {bool updateOverlay = true}) {
    _overlayBackdrop = next;
    if (_barBackdropChanged(_backdrop, next)) {
      if (mounted) {
        setState(() => _backdrop = next);
      } else {
        _backdrop = next;
      }
    } else if (updateOverlay) {
      _notifyOverlayChanged();
    }
  }

  void _syncOpenTrayOverlayGeometry() {
    final active = _activeOverlay;
    if (active == null ||
        !_overlayVisible ||
        active.kind != _OverlayKind.trayOverflow) {
      return;
    }
    final scale = widget.tuning.popupScale.clamp(0.75, 1.25);
    final nextWidth = (LiquidTrayOverflowPanel.widthForCount(
              _trayIcons.length,
            ) *
            scale)
        .clamp(110.0, _lastViewportWidth - 16.0);
    final nextHeight = (LiquidTrayOverflowPanel.heightForCount(
              _trayIcons.length,
              hasNotice: _trayUipiNotice != null && _trayUipiNotice!.isNotEmpty,
            ) *
            scale)
        .clamp(40.0, _baseHeadroom - _menuGapAboveBar - 8.0);
    if ((nextHeight - active.height).abs() < 1.0 &&
        (nextWidth - active.width).abs() < 1.0) {
      return;
    }
    final maxLeft =
        (_lastViewportWidth - nextWidth - 8.0).clamp(8.0, double.infinity);
    final nextLeft = (_lastTrayAnchorX - nextWidth * 0.5).clamp(8.0, maxLeft);
    final bottomOffset = widget.tuning.capsuleHeight + _menuGapAboveBar;
    if (widget.enableNativeBridge) {
      unawaited(
        NativeBridge.instance
            .setOverlayPanel(
          left: nextLeft,
          bottomOffset: bottomOffset,
          width: nextWidth,
          height: nextHeight,
          radius: active.radius,
          requiredHeadroom: _baseHeadroom,
          allowFocus: false,
        )
            .then((updated) {
          if (mounted && updated != null) {
            _applyBackdropFromNative(updated);
          }
        }),
      );
    }
    final baseW = LiquidTrayOverflowPanel.widthForCount(_trayIcons.length);
    final baseH = LiquidTrayOverflowPanel.heightForCount(
      _trayIcons.length,
      hasNotice: _trayUipiNotice != null && _trayUipiNotice!.isNotEmpty,
    );
    _activeOverlay = _ActiveOverlay(
      id: active.id,
      kind: active.kind,
      left: nextLeft,
      width: nextWidth,
      height: nextHeight,
      baseWidth: baseW,
      baseHeight: baseH,
      radius: active.radius,
    );
    _notifyOverlayChanged();
  }

  AppWindowItem? _findWindowGroupByKey(String? groupKey) {
    if (groupKey == null || groupKey.isEmpty) return null;
    for (final w in _windows) {
      if (w.effectiveGroupKey == groupKey) {
        return w;
      }
    }
    return null;
  }

  void _syncOpenPreviewOverlayGeometry() {
    final active = _activeOverlay;
    if (active == null ||
        !_overlayVisible ||
        active.kind != _OverlayKind.windowPreview) {
      return;
    }
    final live = _findWindowGroupByKey(active.previewGroupKey);
    if (live == null || !live.isRunning || live.effectiveSubWindows.isEmpty) {
      _closeOverlay(immediate: true);
      return;
    }
    final scale = widget.tuning.popupScale.clamp(0.75, 1.25);
    final layout = WindowPreviewLayout.compute(
      windowCount: live.windowCount,
      viewportWidth: _lastViewportWidth,
      popupScale: scale,
    );
    final nextWidth = (layout.unscaledWidth * scale)
        .clamp(110.0, _lastViewportWidth - 16.0)
        .roundToDouble();
    final nextHeight = (layout.unscaledHeight * scale)
        .clamp(40.0, _baseHeadroom - _menuGapAboveBar - 8.0)
        .roundToDouble();
    final anchorX = active.previewAnchorX ?? (active.left + active.width * 0.5);
    final maxLeft =
        (_lastViewportWidth - nextWidth - 8.0).clamp(8.0, double.infinity);
    final nextLeft =
        (anchorX - nextWidth * 0.5).clamp(8.0, maxLeft).roundToDouble();
    final sizeChanged = (nextWidth - active.width).abs() >= 1.0 ||
        (nextHeight - active.height).abs() >= 1.0 ||
        (nextLeft - active.left).abs() >= 1.0;

    if (sizeChanged && widget.enableNativeBridge) {
      final bottomOffset = widget.tuning.capsuleHeight + _menuGapAboveBar;
      unawaited(
        NativeBridge.instance
            .setOverlayPanel(
          left: nextLeft,
          bottomOffset: bottomOffset,
          width: nextWidth,
          height: nextHeight,
          radius: active.radius,
          requiredHeadroom: _baseHeadroom,
          allowFocus: false,
          captureFullStrip: true,
        )
            .then((updated) {
          if (mounted && updated != null) {
            _applyBackdropFromNative(updated);
          }
        }),
      );
    }

    _activeOverlay = _ActiveOverlay(
      id: active.id,
      kind: active.kind,
      left: nextLeft,
      width: nextWidth,
      height: nextHeight,
      baseWidth: layout.unscaledWidth,
      baseHeight: layout.unscaledHeight,
      radius: active.radius,
      previewGroupKey: live.effectiveGroupKey,
      previewAnchorX: anchorX,
      previewLayout: layout,
      previewFallbackItem: live,
    );
    _notifyOverlayChanged();
  }

  void _cancelPreviewTimers() {
    _previewShowTimer?.cancel();
    _previewShowTimer = null;
    _previewHideTimer?.cancel();
    _previewHideTimer = null;
  }

  void _handleHoverAppItem(
    AppWindowItem item,
    double anchorX,
    double viewportWidth,
  ) {
    final key = item.effectiveGroupKey;
    if (_suppressedPreviewGroupKey != null && _suppressedPreviewGroupKey != key) {
      _suppressedPreviewGroupKey = null;
    }
    _hoveredPreviewGroupKey = key;
    _hoveredPreviewAnchorX = anchorX;
    _previewHideTimer?.cancel();
    _previewHideTimer = null;

    if (!item.isRunning || item.effectiveSubWindows.isEmpty) {
      return;
    }
    if (_hasBlockingNonPreviewOverlay || _suppressedPreviewGroupKey == key) {
      return;
    }

    final previewOpen = _isOverlayLogicallyOpen(_OverlayKind.windowPreview);
    if (previewOpen && _activeOverlay?.previewGroupKey == key) {
      return;
    }

    _previewShowTimer?.cancel();
    // Instant hot-switch (60ms) when gliding between apps while preview is
    // already open; deliberate 280ms hover-intent delay on initial entry.
    final delay = previewOpen
        ? const Duration(milliseconds: 60)
        : const Duration(milliseconds: 280);
    _previewShowTimer = Timer(delay, () {
      if (!mounted) return;
      if (_hoveredPreviewGroupKey != key || _hasBlockingNonPreviewOverlay) {
        return;
      }
      final live = _findWindowGroupByKey(key) ?? item;
      if (!live.isRunning || live.effectiveSubWindows.isEmpty) return;
      _openWindowPreviewForApp(live, _hoveredPreviewAnchorX, _lastViewportWidth);
    });
  }

  void _handleLeaveAppStrip() {
    _hoveredPreviewGroupKey = null;
    _suppressedPreviewGroupKey = null;
    _previewShowTimer?.cancel();
    _previewShowTimer = null;
    if (_isOverlayLogicallyOpen(_OverlayKind.windowPreview) &&
        !_pointerInPreview) {
      _schedulePreviewHide();
    }
  }

  void _schedulePreviewHide() {
    _previewHideTimer?.cancel();
    _previewHideTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      if (_pointerInPreview || _hoveredPreviewGroupKey != null) return;
      if (_isOverlayLogicallyOpen(_OverlayKind.windowPreview)) {
        _closeOverlay();
      }
    });
  }

  void _openWindowPreviewForApp(
    AppWindowItem item,
    double anchorX,
    double viewportWidth,
  ) {
    final windows = item.effectiveSubWindows;
    if (!item.isRunning || windows.isEmpty) return;
    final scale = widget.tuning.popupScale.clamp(0.75, 1.25);
    final layout = WindowPreviewLayout.compute(
      windowCount: windows.length,
      viewportWidth: viewportWidth,
      popupScale: scale,
    );
    _showOverlay(
      kind: _OverlayKind.windowPreview,
      anchorX: anchorX,
      viewportWidth: viewportWidth,
      width: layout.unscaledWidth,
      height: layout.unscaledHeight,
      radius: WindowPreviewLayout.panelRadius,
      previewGroupKey: item.effectiveGroupKey,
      previewAnchorX: anchorX,
      previewLayout: layout,
      previewFallbackItem: item,
    );
  }

  void _handleTapAppItem(
    AppWindowItem item,
    double anchorX,
    double viewportWidth,
  ) {
    _cancelPreviewTimers();
    if (!item.isRunning || item.effectiveSubWindows.isEmpty) {
      _closeOverlay();
      if (widget.enableNativeBridge) {
        final useAumidLaunch =
            item.aumid.contains('!') ||
            (item.aumid.isNotEmpty && item.exePath.isEmpty);
        if (useAumidLaunch) {
          unawaited(
            NativeBridge.instance.launchStartApp(
              aumid: item.aumid,
              shortcutPath: '',
              targetPath: '',
              launchType: 'uwp',
            ),
          );
        } else if (item.exePath.isNotEmpty) {
          NativeBridge.instance.launchAppPath(item.exePath);
        }
      }
      return;
    }

    if (item.hasMultipleWindows) {
      final key = item.effectiveGroupKey;
      if (_isOverlayLogicallyOpen(_OverlayKind.windowPreview) &&
          _activeOverlay?.previewGroupKey == key) {
        _suppressedPreviewGroupKey = key;
        _closeOverlay();
        return;
      }
      _suppressedPreviewGroupKey = null;
      _openWindowPreviewForApp(item, anchorX, viewportWidth);
      return;
    }

    _suppressedPreviewGroupKey = item.effectiveGroupKey;
    _closeOverlay(immediate: _isOverlayLogicallyOpen(_OverlayKind.windowPreview));
    if (widget.enableNativeBridge) {
      NativeBridge.instance.activateOrMinimizeWindow(item.hwnd);
    }
  }

  void _closePreviewSubWindow(AppWindowItem appItem, int hwnd) {
    final remaining =
        appItem.effectiveSubWindows.where((w) => w.hwnd != hwnd).toList();
    if (remaining.isEmpty) {
      _closeOverlay(immediate: true);
    }
    if (widget.enableNativeBridge) {
      NativeBridge.instance.closeWindow(hwnd);
    } else {
      setState(() {
        _windows = _windows
            .map((w) {
              if (w.effectiveGroupKey != appItem.effectiveGroupKey) return w;
              final nextSubs =
                  w.effectiveSubWindows.where((s) => s.hwnd != hwnd).toList();
              if (nextSubs.isEmpty) {
                return w.copyWith(
                  hwnd: 0,
                  isRunning: false,
                  isActive: false,
                  isMinimized: false,
                  subWindows: const [],
                );
              }
              return w.copyWith(
                hwnd: nextSubs.first.hwnd,
                title: nextSubs.first.title,
                isActive: nextSubs.any((s) => s.isActive),
                subWindows: nextSubs,
              );
            })
            .where((w) => w.isRunning || w.isPinned)
            .toList(growable: false);
      });
      _syncOpenPreviewOverlayGeometry();
    }
  }

  void _openSubWindowContextMenuAt(
    AppWindowInstance subWin,
    double anchorX,
    double viewportWidth,
  ) {
    final items = <LiquidContextMenuAction>[
      LiquidContextMenuAction(
        icon: subWin.isMinimized
            ? Icons.open_in_full_rounded
            : Icons.minimize_rounded,
        label: subWin.isMinimized ? '还原窗口' : '最小化',
        onTap: () {
          _closeOverlay();
          if (widget.enableNativeBridge) {
            if (subWin.isMinimized) {
              NativeBridge.instance.activateWindow(subWin.hwnd);
            } else {
              NativeBridge.instance.minimizeWindowByHwnd(subWin.hwnd);
            }
          }
        },
      ),
      LiquidContextMenuAction(
        icon: Icons.crop_square_rounded,
        label: '最大化 / 还原',
        onTap: () {
          _closeOverlay();
          if (widget.enableNativeBridge) {
            NativeBridge.instance.toggleMaximizeWindowByHwnd(subWin.hwnd);
          }
        },
      ),
      LiquidContextMenuAction(
        icon: Icons.close_rounded,
        label: '关闭窗口',
        destructive: true,
        onTap: () {
          _closeOverlay();
          if (widget.enableNativeBridge) {
            NativeBridge.instance.closeWindow(subWin.hwnd);
          }
        },
      ),
    ];
    _showOverlay(
      kind: _OverlayKind.contextMenu,
      anchorX: anchorX,
      viewportWidth: viewportWidth,
      width: LiquidTaskbarContextMenu.computeWidth(context, items),
      height: LiquidTaskbarContextMenu.heightForCount(items.length),
      radius: LiquidTaskbarContextMenu.menuRadius,
      contextMenuItems: items,
    );
  }

  void _openSettings() {
    _tooltip.hideImmediate();
    _closeOverlay();
    if (widget.enableNativeBridge) {
      NativeBridge.instance.openSettingsWindow();
    }
  }

  void _openTaskManager() {
    _tooltip.hideImmediate();
    _closeOverlay();
    if (widget.enableNativeBridge) {
      NativeBridge.instance.openTaskManager();
    }
  }

  void _openSystemUri(String uri) {
    _tooltip.hideImmediate();
    _closeOverlay();
    if (widget.enableNativeBridge) {
      NativeBridge.instance.openSystemUri(uri);
    }
  }

  Future<void> _showOverlay({
    required _OverlayKind kind,
    required double anchorX,
    required double viewportWidth,
    required double width,
    required double height,
    required double radius,
    bool allowFocus = false,
    List<LiquidContextMenuAction> contextMenuItems = const [],
    String? previewGroupKey,
    double? previewAnchorX,
    WindowPreviewLayout? previewLayout,
    AppWindowItem? previewFallbackItem,
  }) async {
    _tooltip.hideImmediate();
    _dismissVolumePopupImmediate();
    if (kind != _OverlayKind.windowPreview) {
      _cancelPreviewTimers();
      _pointerInPreview = false;
      if (widget.enableNativeBridge) {
        unawaited(NativeBridge.instance.clearWindowThumbnails());
      }
    }
    final scale = widget.tuning.popupScale.clamp(0.75, 1.25);
    final scaledW =
        (width * scale).clamp(110.0, viewportWidth - 16.0).ceilToDouble();
    final scaledH = (height * scale)
        .clamp(40.0, _baseHeadroom - _menuGapAboveBar - 8.0)
        .ceilToDouble();
    final scaledRadius = (radius * scale).clamp(10.0, 34.0);
    final barHeight = widget.tuning.capsuleHeight;
    final bottomOffset = barHeight + _menuGapAboveBar;
    final maxLeft = (viewportWidth - scaledW - 8.0).clamp(8.0, double.infinity);
    final left = (anchorX - scaledW * 0.5).clamp(8.0, maxLeft).roundToDouble();

    final reqId = ++_overlaySeq;
    _overlayCloseFallbackTimer?.cancel();
    BackdropInfo? updatedBackdrop;
    if (widget.enableNativeBridge) {
      // Capture tightly-cropped on-demand overlay snapshot (or full horizontal
      // preview strip for windowPreview so adjacent icon glides reuse the GPU
      // texture with zero stall) before mounting LiquidPopupGlassPlate.
      updatedBackdrop = await NativeBridge.instance.setOverlayPanel(
        left: left,
        bottomOffset: bottomOffset,
        width: scaledW,
        height: scaledH,
        radius: scaledRadius,
        requiredHeadroom: _baseHeadroom,
        allowFocus: allowFocus,
        captureFullStrip: kind == _OverlayKind.windowPreview,
      );
      if (!mounted || reqId != _overlaySeq) return;
    }

    if (updatedBackdrop != null) {
      _applyBackdropFromNative(updatedBackdrop, updateOverlay: false);
    }
    _activeOverlay = _ActiveOverlay(
      id: reqId,
      kind: kind,
      left: left,
      width: scaledW,
      height: scaledH,
      baseWidth: width,
      baseHeight: height,
      radius: scaledRadius,
      contextMenuItems: contextMenuItems,
      previewGroupKey: previewGroupKey,
      previewAnchorX: previewAnchorX,
      previewLayout: previewLayout,
      previewFallbackItem: previewFallbackItem,
    );
    _overlayVisible = true;
    _notifyOverlayChanged();
  }

  void _closeOverlay({bool notifyNative = true, bool immediate = false}) {
    // Bump sequence so any in-flight async _showOverlay is cancelled cleanly.
    _overlaySeq++;
    _cancelPreviewTimers();
    _pointerInPreview = false;
    final active = _activeOverlay;
    if (active == null) {
      if (immediate && notifyNative && widget.enableNativeBridge) {
        NativeBridge.instance.clearWindowThumbnails();
        NativeBridge.instance.clearOverlayPanel();
      }
      return;
    }
    if (immediate) {
      _overlayCloseFallbackTimer?.cancel();
      _activeOverlay = null;
      _overlayVisible = false;
      _trayUipiNotice = null;
      _notifyOverlayChanged();
      if (notifyNative && widget.enableNativeBridge) {
        if (active.kind == _OverlayKind.windowPreview) {
          NativeBridge.instance.clearWindowThumbnails();
        }
        NativeBridge.instance.clearOverlayPanel();
      }
      return;
    }
    if (!_overlayVisible) return;
    final closingId = active.id;
    _overlayVisible = false;
    _notifyOverlayChanged();
    _overlayCloseFallbackTimer?.cancel();
    _overlayCloseFallbackTimer = Timer(const Duration(milliseconds: 340), () {
      _onOverlayDismissed(closingId);
    });
  }

  void _onOverlayDismissed(int overlayId) {
    final active = _activeOverlay;
    if (active == null || active.id != overlayId || _overlayVisible) return;
    _overlayCloseFallbackTimer?.cancel();
    final wasPreview = active.kind == _OverlayKind.windowPreview;
    _activeOverlay = null;
    _trayUipiNotice = null;
    _notifyOverlayChanged();
    if (widget.enableNativeBridge) {
      if (wasPreview) {
        NativeBridge.instance.clearWindowThumbnails();
      }
      NativeBridge.instance.clearOverlayPanel();
    }
  }

  void _toggleTrayOverflow(double anchorX, double viewportWidth) {
    _lastTrayAnchorX = anchorX;
    if (!widget.tuning.useLiquidTray) {
      _closeOverlay(immediate: true);
      _dismissVolumePopupImmediate();
      if (widget.enableNativeBridge) {
        NativeBridge.instance.sendSystemShortcut(
          'trayOverflow',
          anchorX: anchorX,
        );
      }
      return;
    }
    if (_isOverlayLogicallyOpen(_OverlayKind.trayOverflow)) {
      _closeOverlay();
      return;
    }
    _trayUipiNotice = null;
    _showOverlay(
      kind: _OverlayKind.trayOverflow,
      anchorX: anchorX,
      viewportWidth: viewportWidth,
      width: LiquidTrayOverflowPanel.widthForCount(_trayIcons.length),
      height: LiquidTrayOverflowPanel.heightForCount(_trayIcons.length),
      radius: LiquidTrayOverflowPanel.panelRadius,
    );
    _refreshTrayIcons();
  }

  void _toggleWinXMenu(double anchorX, double viewportWidth) {
    if (_isOverlayLogicallyOpen(_OverlayKind.winX)) {
      _closeOverlay();
      return;
    }
    _showOverlay(
      kind: _OverlayKind.winX,
      anchorX: anchorX,
      viewportWidth: viewportWidth,
      width: LiquidWinXMenu.panelWidth,
      height: LiquidWinXMenu.panelHeight,
      radius: LiquidWinXMenu.panelRadius,
      allowFocus: true,
    );
  }

  void _toggleControlCenter(double anchorX, double viewportWidth) {
    if (_isOverlayLogicallyOpen(_OverlayKind.controlCenter)) {
      _closeOverlay();
      return;
    }
    _showOverlay(
      kind: _OverlayKind.controlCenter,
      anchorX: anchorX,
      viewportWidth: viewportWidth,
      width: LiquidControlCenter.panelWidth,
      height: LiquidControlCenter.panelHeight,
      radius: LiquidControlCenter.panelRadius,
    );
    _refreshControlCenterState();
  }

  void _toggleStartMenu(double viewportWidth, {bool forceOpen = false}) {
    if (!forceOpen && _isOverlayLogicallyOpen(_OverlayKind.startMenu)) {
      _closeOverlay();
      return;
    }
    _showOverlay(
      kind: _OverlayKind.startMenu,
      anchorX: viewportWidth * 0.5,
      viewportWidth: viewportWidth,
      width: LiquidStartMenu.panelWidth,
      height: LiquidStartMenu.panelHeight,
      radius: LiquidStartMenu.panelRadius,
      allowFocus: true,
    );
    _refreshStartMenuApps();
  }

  void _toggleEverythingSearch(double viewportWidth, {bool forceOpen = false}) {
    if (!widget.tuning.enableEverythingSearch) {
      _toggleStartMenu(viewportWidth, forceOpen: forceOpen);
      return;
    }
    if (!forceOpen && _isOverlayLogicallyOpen(_OverlayKind.everythingSearch)) {
      _closeOverlay();
      return;
    }
    setState(() {
      _everythingResponse = EverythingSearchResponse(
        everythingRunning: _everythingStatus.running,
      );
    });
    _showOverlay(
      kind: _OverlayKind.everythingSearch,
      anchorX: viewportWidth * 0.5,
      viewportWidth: viewportWidth,
      width: LiquidEverythingSearch.panelWidth,
      height: LiquidEverythingSearch.panelHeight,
      radius: LiquidEverythingSearch.panelRadius,
      allowFocus: true,
    );
    _refreshStartMenuApps();
    _refreshEverythingStatus();
  }

  void _openTaskbarContextMenuAt(double anchorX, double viewportWidth) {
    final items = [
      LiquidContextMenuAction(
        icon: Icons.monitor_heart_outlined,
        label: '任务管理器',
        onTap: _openTaskManager,
      ),
      LiquidContextMenuAction(
        icon: Icons.tune_rounded,
        label: 'Liquid Glass设置',
        onTap: _openSettings,
      ),
    ];
    _showOverlay(
      kind: _OverlayKind.contextMenu,
      anchorX: anchorX,
      viewportWidth: viewportWidth,
      width: LiquidTaskbarContextMenu.computeWidth(context, items),
      height: LiquidTaskbarContextMenu.heightForCount(items.length),
      radius: LiquidTaskbarContextMenu.menuRadius,
      contextMenuItems: items,
    );
  }

  void _openWindowIconContextMenuAt(
    AppWindowItem item,
    double anchorX,
    double viewportWidth,
  ) {
    final items = <LiquidContextMenuAction>[
      LiquidContextMenuAction(
        icon: item.isPinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
        label: item.isPinned ? '取消固定到任务栏' : '固定到任务栏',
        onTap: () {
          _closeOverlay();
          if (widget.enableNativeBridge) {
            if (item.isPinned) {
              NativeBridge.instance.unpinApp(
                hwnd: item.hwnd,
                exePath: item.exePath,
                aumid: item.aumid,
              );
            } else {
              NativeBridge.instance.pinApp(
                hwnd: item.hwnd,
                exePath: item.exePath,
                title: item.displayAppName,
                aumid: item.aumid,
              );
            }
          } else {
            setState(() {
              _windows = _windows
                  .map((w) {
                    final same = (item.hwnd != 0 && w.hwnd == item.hwnd) ||
                        (item.exePath.isNotEmpty &&
                            w.exePath.toLowerCase() ==
                                item.exePath.toLowerCase()) ||
                        (item.aumid.isNotEmpty &&
                            w.aumid.toLowerCase() ==
                                item.aumid.toLowerCase());
                    if (!same) return w;
                    return w.copyWith(isPinned: !item.isPinned);
                  })
                  .where((w) => w.isRunning || w.isPinned)
                  .toList(growable: false);
            });
          }
        },
      ),
      if (item.hwnd != 0 || item.exePath.isNotEmpty)
        LiquidContextMenuAction(
          icon: Icons.folder_open_rounded,
          label: '打开所在位置',
          onTap: () {
            _closeOverlay();
            if (widget.enableNativeBridge) {
              NativeBridge.instance.openWindowLocation(
                hwnd: item.hwnd,
                exePath: item.exePath,
              );
            }
          },
        ),
      if (item.hasMultipleWindows && item.hwnd != 0)
        LiquidContextMenuAction(
          icon: Icons.add_box_outlined,
          label: '新建窗口',
          onTap: () {
            _closeOverlay();
            if (widget.enableNativeBridge) {
              NativeBridge.instance.launchNewInstance(item.hwnd);
            }
          },
        ),
      if (item.isRunning && item.hwnd != 0)
        LiquidContextMenuAction(
          icon: Icons.close_rounded,
          label: item.hasMultipleWindows
              ? '关闭所有窗口 (${item.windowCount})'
              : '关闭窗口',
          destructive: true,
          onTap: () {
            _closeOverlay();
            if (widget.enableNativeBridge) {
              if (item.hasMultipleWindows) {
                NativeBridge.instance.closeWindows(
                  item.effectiveSubWindows.map((w) => w.hwnd).toList(),
                );
              } else {
                NativeBridge.instance.closeWindow(item.hwnd);
              }
            }
          },
        ),
    ];

    _showOverlay(
      kind: _OverlayKind.contextMenu,
      anchorX: anchorX,
      viewportWidth: viewportWidth,
      width: LiquidTaskbarContextMenu.computeWidth(context, items),
      height: LiquidTaskbarContextMenu.heightForCount(items.length),
      radius: LiquidTaskbarContextMenu.menuRadius,
      contextMenuItems: items,
    );
  }

  void _openTrayContextMenuAt(
    String area,
    double anchorX,
    double viewportWidth,
  ) {
    if (area == 'audioNetwork') {
      final items = [
        LiquidContextMenuAction(
          icon: Icons.volume_up_rounded,
          label: '声音设置',
          onTap: () => _openSystemUri('ms-settings:sound'),
        ),
        LiquidContextMenuAction(
          icon: Icons.equalizer_rounded,
          label: '打开音量合成器',
          onTap: () => _openSystemUri('ms-settings:apps-volume'),
        ),
        LiquidContextMenuAction(
          icon: Icons.language_rounded,
          label: '网络和 Internet 设置',
          onTap: () => _openSystemUri('ms-settings:network'),
        ),
      ];
      _showOverlay(
        kind: _OverlayKind.contextMenu,
        anchorX: anchorX,
        viewportWidth: viewportWidth,
        width: LiquidTaskbarContextMenu.computeWidth(context, items),
        height: LiquidTaskbarContextMenu.heightForCount(items.length),
        radius: LiquidTaskbarContextMenu.menuRadius,
        contextMenuItems: items,
      );
      return;
    }

    if (area == 'clock') {
      final items = [
        LiquidContextMenuAction(
          icon: Icons.schedule_rounded,
          label: '调整日期和时间',
          onTap: () => _openSystemUri('ms-settings:dateandtime'),
        ),
        LiquidContextMenuAction(
          icon: Icons.notifications_none_rounded,
          label: '通知设置',
          onTap: () => _openSystemUri('ms-settings:notifications'),
        ),
      ];
      _showOverlay(
        kind: _OverlayKind.contextMenu,
        anchorX: anchorX,
        viewportWidth: viewportWidth,
        width: LiquidTaskbarContextMenu.computeWidth(context, items),
        height: LiquidTaskbarContextMenu.heightForCount(items.length),
        radius: LiquidTaskbarContextMenu.menuRadius,
        contextMenuItems: items,
      );
      return;
    }

    _openTaskbarContextMenuAt(anchorX, viewportWidth);
  }

  void _scheduleVolumePopupHide() {
    _volumeHideTimer?.cancel();
    if (_isDraggingVolumeSlider) return;
    _volumeHideTimer = Timer(_volumeAutoHideDelay, () {
      if (!mounted || _isDraggingVolumeSlider) return;
      setState(() => _volumePopupVisible = false);
    });
  }

  void _handleVolumeScroll(
    double delta,
    double anchorX,
    double viewportWidth,
  ) {
    _tooltip.hideImmediate();
    _closeOverlay(immediate: true);
    final scale = widget.tuning.popupScale.clamp(0.75, 1.25);
    final popupW = (LiquidVolumePopup.popupWidth * scale).roundToDouble();
    final popupH = (LiquidVolumePopup.popupHeight * scale).roundToDouble();
    final popupRadius = LiquidVolumePopup.popupRadius * scale;
    final barHeight = widget.tuning.capsuleHeight;
    final bottomOffset = barHeight + _menuGapAboveBar;
    final maxLeft = (viewportWidth - popupW - 8.0).clamp(8.0, double.infinity);
    final left = (anchorX - popupW * 0.5).clamp(8.0, maxLeft).roundToDouble();

    final base = _optimisticVolume ??
        (_systemStatus.muted ? 0.0 : _systemStatus.volume.clamp(0.0, 1.0));
    final next = (base + delta).clamp(0.0, 1.0);
    final regionChanged =
        !_volumePopupMounted || (left - _volumePopupLeft).abs() > 0.5;

    if (regionChanged && widget.enableNativeBridge) {
      unawaited(
        NativeBridge.instance
            .setVolumePopupRegion(
          left: left,
          bottomOffset: bottomOffset,
          width: popupW,
          height: popupH,
          radius: popupRadius,
        )
            .then((updated) {
          if (mounted && updated != null) {
            _applyBackdropFromNative(updated);
          }
        }),
      );
    }

    setState(() {
      _optimisticVolume = next;
      _volumePopupMounted = true;
      _volumePopupVisible = true;
      _volumePopupLeft = left;
    });

    _volumeOptimisticClearTimer?.cancel();
    _volumeOptimisticClearTimer = Timer(const Duration(milliseconds: 650), () {
      if (!mounted || _isDraggingVolumeSlider) return;
      setState(() => _optimisticVolume = null);
    });
    _scheduleVolumePopupHide();

    if (widget.enableNativeBridge) {
      NativeBridge.instance.adjustVolume(delta);
    }
  }

  void _handleVolumeSliderChanged(double value) {
    final clamped = value.clamp(0.0, 1.0);
    _volumeHideTimer?.cancel();
    setState(() {
      _optimisticVolume = clamped;
      if (_volumePopupMounted) {
        _volumePopupVisible = true;
      }
    });
    if (widget.enableNativeBridge) {
      NativeBridge.instance.setVolume(clamped);
    }
  }

  void _onVolumePopupDismissed() {
    if (_volumePopupVisible) return;
    if (mounted) {
      setState(() => _volumePopupMounted = false);
    } else {
      _volumePopupMounted = false;
    }
    if (widget.enableNativeBridge) {
      NativeBridge.instance.clearVolumePopupRegion();
    }
  }

  void _dismissVolumePopupImmediate() {
    _volumeHideTimer?.cancel();
    if (!_volumePopupMounted && !_volumePopupVisible) return;
    if (mounted) {
      setState(() {
        _volumePopupVisible = false;
        _volumePopupMounted = false;
        _isDraggingVolumeSlider = false;
      });
    } else {
      _volumePopupVisible = false;
      _volumePopupMounted = false;
      _isDraggingVolumeSlider = false;
    }
    if (widget.enableNativeBridge) {
      NativeBridge.instance.clearVolumePopupRegion();
    }
  }

  @override
  void dispose() {
    _winEventsSub?.cancel();
    _configSub?.cancel();
    _backdropSub?.cancel();
    _statusSub?.cancel();
    _dismissMenuSub?.cancel();
    _hotkeySub?.cancel();
    _ccUpdatedSub?.cancel();
    _startUpdatedSub?.cancel();
    _trayIconsSub?.cancel();
    _everythingSearchSub?.cancel();
    _pollTimer?.cancel();
    _clockTimer?.cancel();
    _volumeHideTimer?.cancel();
    _volumeOptimisticClearTimer?.cancel();
    _overlayCloseFallbackTimer?.cancel();
    _overlayRevision.dispose();
    _cancelPreviewTimers();
    _tooltip.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.tuning.isDarkGlass;
    final barHeight = widget.tuning.capsuleHeight;
    final barRadius = widget.tuning.cornerRadius;
    final popupBottom = barHeight + _menuGapAboveBar;

    final barGlassSettings = widget.tuning.toBarSettings();
    final popupScale = widget.tuning.popupScale.clamp(0.75, 1.25);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final viewportWidth = constraints.maxWidth;
          final viewportHeight = constraints.maxHeight;
          _lastViewportWidth = viewportWidth;
          final volPopupW =
              (LiquidVolumePopup.popupWidth * popupScale).roundToDouble();
          final volPopupH =
              (LiquidVolumePopup.popupHeight * popupScale).roundToDouble();

          return Stack(
            fit: StackFit.expand,
            children: [
              // Bottom floating taskbar capsule: live compact bar-only desktop
              // capture sits strictly inside the bottom capsule height so idle
              // Impeller frames never shade or composite the 640px menu headroom.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: barHeight,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _closeOverlay,
                  onSecondaryTapUp: (details) {
                    _openTaskbarContextMenuAt(
                      details.globalPosition.dx,
                      viewportWidth,
                    );
                  },
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: LiquidBackdropLayer(
                            backdrop: _backdrop,
                            isDarkGlass: isDark,
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: AdaptiveLiquidGlassLayer(
                          settings: barGlassSettings,
                          quality: GlassQuality.premium,
                          blendAmount: 10.0,
                          clipExpansion: EdgeInsets.zero,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned.fill(
                                child: AdaptiveGlass.grouped(
                                  quality: GlassQuality.premium,
                                  shape: LiquidRoundedSuperellipse(
                                    borderRadius: barRadius,
                                  ),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                              Positioned.fill(
                                child: GlassGlow(
                                  clipper: ShapeBorderClipper(
                                    shape: LiquidRoundedSuperellipse(
                                      borderRadius: barRadius,
                                    ),
                                  ),
                                  glowColor: isDark
                                      ? const Color(0x1AFFFFFF)
                                      : const Color(0x20FFFFFF),
                                  glowRadius: 1.1,
                                  glowOnTapOnly: true,
                                  hitTestBehavior: HitTestBehavior.translucent,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                    ),
                                    child: _buildBarGlassStrip(
                                      isDark,
                                      viewportWidth,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      // Foreground left drag handle & crisp direct-rendered tray/clock
                      Positioned.fill(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: _buildBarForegroundChrome(
                            isDark,
                            viewportWidth,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Active floating Liquid Glass overlay isolated via ValueNotifier
              // so switching previews / popups never rebuilds the bottom taskbar
              // glass capsule, icon strip, or hover lens indicator.
              Positioned.fill(
                child: ValueListenableBuilder<int>(
                  valueListenable: _overlayRevision,
                  builder: (context, _, _) {
                    final activeOverlay = _activeOverlay;
                    if (activeOverlay == null) {
                      return const SizedBox.shrink();
                    }
                    final overlayTop =
                        viewportHeight - popupBottom - activeOverlay.height;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Positioned(
                          left: activeOverlay.left,
                          bottom: popupBottom,
                          width: activeOverlay.width,
                          height: activeOverlay.height,
                          child: IgnorePointer(
                            ignoring: !_overlayVisible,
                            child: LiquidPopupTransitionScope(
                              visible: _overlayVisible,
                              onDismissed: () =>
                                  _onOverlayDismissed(activeOverlay.id),
                              backdrop: _overlayBackdrop,
                              popupLeft: activeOverlay.left,
                              popupTop: overlayTop,
                              child: _buildOverlayWidget(
                                activeOverlay,
                                isDark,
                                viewportWidth,
                                overlayTop,
                                barGlassSettings,
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),

              // Floating Liquid Glass volume popup above volume icon
              if (_volumePopupMounted)
                Positioned(
                  left: _volumePopupLeft,
                  bottom: popupBottom,
                  width: volPopupW,
                  height: volPopupH,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _overlayRevision,
                    builder: (context, _, _) => LiquidVolumePopup(
                      visible: _volumePopupVisible,
                      volume: _effectiveVolume,
                      muted: _systemStatus.muted && _optimisticVolume == null,
                      isDragging: _isDraggingVolumeSlider,
                      isDarkGlass: isDark,
                      glassSettings: barGlassSettings,
                      backdrop: _overlayBackdrop,
                      popupLeft: _volumePopupLeft,
                      popupTop: viewportHeight - popupBottom - volPopupH,
                      scale: popupScale,
                      onScrollDelta: (delta) => _handleVolumeScroll(
                        delta,
                        _volumePopupLeft + volPopupW * 0.5,
                        viewportWidth,
                      ),
                      onDragStart: () {
                        setState(() => _isDraggingVolumeSlider = true);
                        _volumeHideTimer?.cancel();
                      },
                      onSliderChanged: _handleVolumeSliderChanged,
                      onDragEnd: () {
                        setState(() => _isDraggingVolumeSlider = false);
                        _scheduleVolumePopupHide();
                      },
                      onDismissed: _onVolumePopupDismissed,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildOverlayWidget(
    _ActiveOverlay overlay,
    bool isDark,
    double viewportWidth,
    double popupTop,
    LiquidGlassSettings glassSettings,
  ) {
    final scale = widget.tuning.popupScale.clamp(0.75, 1.25);
    switch (overlay.kind) {
      case _OverlayKind.contextMenu:
        return LiquidTaskbarContextMenu(
          key: ValueKey(overlay.id),
          isDarkGlass: isDark,
          tuning: widget.tuning,
          glassSettings: glassSettings,
          menuWidth: overlay.baseWidth,
          targetWidth: overlay.width,
          targetHeight: overlay.height,
          targetRadius: overlay.radius,
          items: overlay.contextMenuItems,
        );

      case _OverlayKind.winX:
        return LiquidWinXMenu(
          key: ValueKey(overlay.id),
          isDarkGlass: isDark,
          glassSettings: glassSettings,
          targetWidth: overlay.width,
          targetHeight: overlay.height,
          targetRadius: overlay.radius,
          updatePending: _systemStatus.updatePending,
          onDismiss: _closeOverlay,
          onSelectAction: (action) {
            if (action == 'search') {
              _toggleEverythingSearch(viewportWidth, forceOpen: true);
              return;
            }
            _closeOverlay();
            if (widget.enableNativeBridge) {
              NativeBridge.instance.executeWinXAction(action);
            }
          },
        );

      case _OverlayKind.controlCenter:
        return LiquidControlCenter(
          key: ValueKey(overlay.id),
          isDarkGlass: isDark,
          glassSettings: glassSettings,
          targetWidth: overlay.width,
          targetHeight: overlay.height,
          targetRadius: overlay.radius,
          status: _systemStatus,
          controlState: _controlState,
          volume: _effectiveVolume,
          onVolumeChanged: _handleVolumeSliderChanged,
          onToggleMute: () {
            if (widget.enableNativeBridge) {
              NativeBridge.instance.toggleMute();
            }
          },
          onSelectAudioDevice: (id) async {
            if (widget.enableNativeBridge) {
              await NativeBridge.instance.setDefaultAudioDevice(id);
            }
          },
          onDisconnectWifi: () async {
            if (widget.enableNativeBridge) {
              await NativeBridge.instance.disconnectWifi();
            }
          },
          onToggleWifi: (enabled) {
            setState(() {
              _controlState = _controlState.copyWith(
                wifiRadioOn: enabled,
                wifiConnected: enabled ? _controlState.wifiConnected : false,
              );
            });
            if (widget.enableNativeBridge) {
              unawaited(NativeBridge.instance.setWifiEnabled(enabled));
            }
          },
          onToggleBluetooth: (enabled) {
            setState(() {
              _controlState = _controlState.copyWith(bluetoothOn: enabled);
            });
            if (widget.enableNativeBridge) {
              unawaited(NativeBridge.instance.setBluetoothEnabled(enabled));
            }
          },
          onSelectClashMode: widget.tuning.enableClashHotkeyControl
              ? (mode) {
                  setState(() {
                    _controlState = _controlState.copyWith(
                      clashConnected: true,
                      clashMode: mode,
                    );
                  });
                  if (widget.enableNativeBridge) {
                    unawaited(NativeBridge.instance.setClashMode(mode));
                  }
                }
              : null,
          onRunAction: (action) {
            _closeOverlay();
            if (widget.enableNativeBridge) {
              NativeBridge.instance.runControlAction(action);
            }
          },
        );

      case _OverlayKind.trayOverflow:
        return LiquidTrayOverflowPanel(
          key: ValueKey(overlay.id),
          isDarkGlass: isDark,
          glassSettings: glassSettings,
          targetWidth: overlay.width,
          targetHeight: overlay.height,
          targetRadius: overlay.radius,
          items: _trayIcons,
          iconAtlasTextureId: _overlayBackdrop.iconAtlasTextureId,
          iconAtlasCols: _overlayBackdrop.iconAtlasCols,
          iconAtlasRows: _overlayBackdrop.iconAtlasRows,
          uipiNotice: _trayUipiNotice,
          onHoverTooltip: (text, anchorX, anchorY) {
            if (!widget.enableNativeBridge) return;
            unawaited(
              NativeBridge.instance.showTooltip(
                text: text,
                anchorX: anchorX,
                anchorY: anchorY,
                isDark: isDark,
              ),
            );
          },
          onHideTooltip: () {
            if (!widget.enableNativeBridge) return;
            unawaited(NativeBridge.instance.hideTooltip());
          },
          onInteractIcon: (item, action) async {
            if (!widget.enableNativeBridge) {
              if (action != 'rightClick') {
                _closeOverlay();
              }
              return;
            }
            final res = await NativeBridge.instance.interactTrayIcon(
              id: item.id,
              action: action,
            );
            if (!mounted) return;
            if (res.uipiBlocked) {
              _trayUipiNotice = '该应用为管理员权限，可点「原生托盘」或在设置中提权运行';
              _notifyOverlayChanged();
              _syncOpenTrayOverlayGeometry();
              return;
            }
            // Match native Windows tray overflow: right-click keeps the tray
            // open while the app's native context menu displays on top; only
            // left-click / double-click closes the tray immediately.
            if (action != 'rightClick') {
              _closeOverlay();
            }
          },
          onRefreshTray: () {
            if (!widget.enableNativeBridge) return;
            unawaited(() async {
              final icons = await NativeBridge.instance.refreshTrayIcons();
              if (!mounted) return;
              setState(() {
                _trayUipiNotice = null;
                _trayIcons = icons;
              });
              _syncOpenTrayOverlayGeometry();
            }());
          },
          onOpenNativeTray: () {
            _closeOverlay(immediate: true);
            if (widget.enableNativeBridge) {
              NativeBridge.instance.sendSystemShortcut(
                'trayOverflow',
                anchorX: _lastTrayAnchorX,
              );
            }
          },
        );

      case _OverlayKind.startMenu:
        return LiquidStartMenu(
          key: ValueKey(overlay.id),
          isDarkGlass: isDark,
          glassSettings: glassSettings,
          targetWidth: overlay.width,
          targetHeight: overlay.height,
          targetRadius: overlay.radius,
          data: _startMenuData,
          pinnedWindows: _windows,
          isLoading: _startMenuLoading,
          updatePending: _systemStatus.updatePending,
          iconAtlasTextureId: _overlayBackdrop.iconAtlasTextureId,
          iconAtlasCols: _overlayBackdrop.iconAtlasCols,
          iconAtlasRows: _overlayBackdrop.iconAtlasRows,
          startMenuAtlasTextureId: _overlayBackdrop.startMenuAtlasTextureId,
          startMenuAtlasCols: _overlayBackdrop.startMenuAtlasCols,
          startMenuAtlasRows: _overlayBackdrop.startMenuAtlasRows,
          onLaunchPath: (path) {
            _closeOverlay();
            if (widget.enableNativeBridge) {
              NativeBridge.instance.launchAppPath(path);
            }
          },
          onLaunchApp: (app) {
            _closeOverlay();
            if (widget.enableNativeBridge) {
              unawaited(
                NativeBridge.instance.launchStartApp(
                  aumid: app.aumid,
                  shortcutPath: app.shortcutPath,
                  targetPath: app.targetPath,
                  launchType: app.launchType,
                ),
              );
            }
          },
          onPinApp: (exePath, name) {
            if (widget.enableNativeBridge) {
              unawaited(
                NativeBridge.instance.pinApp(
                  exePath: exePath,
                  title: name,
                  keepOverlayOpen: true,
                ),
              );
            }
          },
          onPinStartApp: (app) {
            if (widget.enableNativeBridge) {
              unawaited(
                NativeBridge.instance.pinApp(
                  exePath: app.targetPath,
                  title: app.name,
                  aumid: app.aumid,
                  shortcutPath: app.shortcutPath,
                  keepOverlayOpen: true,
                ),
              );
            }
          },
          onRefreshApps: () => unawaited(
            _refreshStartMenuApps(forceRefresh: true),
          ),
          onPowerAction: (action) {
            _closeOverlay();
            if (widget.enableNativeBridge) {
              NativeBridge.instance.executeWinXAction(action);
            }
          },
          onDismiss: _closeOverlay,
        );

      case _OverlayKind.everythingSearch:
        return LiquidEverythingSearch(
          key: ValueKey(overlay.id),
          isDarkGlass: isDark,
          glassSettings: glassSettings,
          targetWidth: overlay.width,
          targetHeight: overlay.height,
          targetRadius: overlay.radius,
          startMenuData: _startMenuData,
          pinnedWindows: _windows,
          everythingStatus: _everythingStatus,
          searchResponse: _everythingResponse,
          recentQueries: _recentSearchQueries,
          iconAtlasTextureId: _overlayBackdrop.iconAtlasTextureId,
          iconAtlasCols: _overlayBackdrop.iconAtlasCols,
          iconAtlasRows: _overlayBackdrop.iconAtlasRows,
          startMenuAtlasTextureId: _overlayBackdrop.startMenuAtlasTextureId,
          startMenuAtlasCols: _overlayBackdrop.startMenuAtlasCols,
          startMenuAtlasRows: _overlayBackdrop.startMenuAtlasRows,
          searchAtlasTextureId: _overlayBackdrop.searchAtlasTextureId,
          searchAtlasCols: _overlayBackdrop.searchAtlasCols,
          searchAtlasRows: _overlayBackdrop.searchAtlasRows,
          onQueryChanged: (query, filter, sort) {
            final reqId = ++_searchRequestSeq;
            if (query.trim().isEmpty) {
              setState(() {
                _everythingResponse = EverythingSearchResponse(
                  requestId: reqId,
                  everythingRunning: _everythingStatus.running,
                );
              });
              return;
            }
            if (widget.enableNativeBridge) {
              unawaited(
                NativeBridge.instance.searchEverything(
                  requestId: reqId,
                  query: query,
                  filter: filter,
                  sort: sort,
                  maxResults: 40,
                ),
              );
            }
          },
          onOpenPath: (path, queryToRecord) {
            _recordRecentSearchQuery(queryToRecord);
            _closeOverlay();
            if (widget.enableNativeBridge) {
              unawaited(NativeBridge.instance.openSearchResult(path));
            }
          },
          onLaunchStartApp: (app, queryToRecord) {
            _recordRecentSearchQuery(queryToRecord);
            _closeOverlay();
            if (widget.enableNativeBridge) {
              unawaited(
                NativeBridge.instance.launchStartApp(
                  aumid: app.aumid,
                  shortcutPath: app.shortcutPath,
                  targetPath: app.targetPath,
                  launchType: app.launchType,
                ),
              );
            }
          },
          onRevealPath: (path) {
            _closeOverlay();
            if (widget.enableNativeBridge) {
              unawaited(NativeBridge.instance.revealSearchResult(path));
            }
          },
          onLaunchEverything: () {
            if (!widget.enableNativeBridge) return;
            unawaited(
              NativeBridge.instance.launchEverything().then((_) async {
                await Future<void>.delayed(const Duration(milliseconds: 700));
                if (mounted) {
                  await _refreshEverythingStatus();
                }
              }),
            );
          },
          onOpenInEverything: (query) {
            _recordRecentSearchQuery(query);
            _closeOverlay();
            if (widget.enableNativeBridge) {
              unawaited(NativeBridge.instance.openInEverything(query));
            }
          },
          onDismiss: _closeOverlay,
        );

      case _OverlayKind.windowPreview:
        final item = _findWindowGroupByKey(overlay.previewGroupKey) ??
            overlay.previewFallbackItem ??
            AppWindowItem(
              hwnd: 0,
              title: '',
              isActive: false,
              isMinimized: false,
              iconPng: Uint8List(0),
            );
        final layout = overlay.previewLayout ??
            WindowPreviewLayout.compute(
              windowCount: item.windowCount,
              viewportWidth: viewportWidth,
              popupScale: scale,
            );
        // Keep a stable key across windowPreview hot-switches so the popup
        // shell, shader, and DWM thumbnail pipeline update in place without
        // tearing down the panel or replaying a 0->1 fade flash.
        return LiquidWindowPreviewPanel(
          key: const ValueKey<String>('window_preview_panel'),
          appItem: item,
          isDarkGlass: isDark,
          glassSettings: glassSettings,
          popupLeft: overlay.left,
          popupTop: popupTop,
          targetWidth: overlay.width,
          targetHeight: overlay.height,
          targetRadius: overlay.radius,
          layout: layout,
          iconAtlasTextureId: _overlayBackdrop.iconAtlasTextureId,
          iconAtlasCols: _overlayBackdrop.iconAtlasCols,
          iconAtlasRows: _overlayBackdrop.iconAtlasRows,
          onPointerEnterPanel: () {
            _pointerInPreview = true;
            _previewHideTimer?.cancel();
            _previewHideTimer = null;
          },
          onPointerExitPanel: () {
            _pointerInPreview = false;
            if (_hoveredPreviewGroupKey == null &&
                _isOverlayLogicallyOpen(_OverlayKind.windowPreview)) {
              _schedulePreviewHide();
            }
          },
          onActivateWindow: (hwnd) {
            _suppressedPreviewGroupKey = item.effectiveGroupKey;
            _closeOverlay(immediate: true);
            if (widget.enableNativeBridge) {
              NativeBridge.instance.activateWindow(hwnd);
            }
          },
          onCloseWindow: (hwnd) => _closePreviewSubWindow(item, hwnd),
          onSecondaryTapWindow: (subWin, anchorX) {
            _openSubWindowContextMenuAt(subWin, anchorX, viewportWidth);
          },
          onSyncThumbnails: (slots, opacity) {
            if (!widget.enableNativeBridge) return;
            unawaited(
              NativeBridge.instance.syncWindowThumbnails(
                slots: slots,
                opacity: opacity,
              ),
            );
          },
          onClearThumbnails: () {
            if (!widget.enableNativeBridge) return;
            unawaited(NativeBridge.instance.clearWindowThumbnails());
          },
        );
    }
  }

  Widget _buildBarGlassStrip(bool isDark, double viewportWidth) {
    return Row(
      children: [
        const Expanded(flex: 3, child: SizedBox.expand()),

        // Centered Start + Search + Pinned & Running App Tabs
        Expanded(
          flex: 6,
          child: LiquidTaskbarTabStrip(
            windows: _windows,
            isDarkGlass: isDark,
            tuning: widget.tuning,
            iconAtlasTextureId: _backdrop.iconAtlasTextureId,
            iconAtlasCols: _backdrop.iconAtlasCols,
            iconAtlasRows: _backdrop.iconAtlasRows,
            onHoverTooltip: (text, anchorX) =>
                _tooltip.requestShow(text, anchorX, isDark),
            onHideTooltip: _tooltip.hideImmediate,
            onHoverAppItem: (item, anchorX) =>
                _handleHoverAppItem(item, anchorX, viewportWidth),
            onLeaveAppStrip: _handleLeaveAppStrip,
            onTapAppItem: (item, anchorX) =>
                _handleTapAppItem(item, anchorX, viewportWidth),
            onSystemShortcut: (action, anchorX) {
              if (action == 'start') {
                _toggleStartMenu(viewportWidth);
                return;
              }
              if (action == 'search') {
                _toggleEverythingSearch(viewportWidth);
                return;
              }
              _closeOverlay();
              if (widget.enableNativeBridge) {
                NativeBridge.instance.sendSystemShortcut(
                  action,
                  anchorX: anchorX,
                );
              }
            },
            onActivateOrMinimizeWindow: (hwnd) {
              _closeOverlay();
              if (widget.enableNativeBridge) {
                NativeBridge.instance.activateOrMinimizeWindow(hwnd);
              }
            },
            onLaunchNewInstance: (hwnd) {
              _closeOverlay();
              if (widget.enableNativeBridge) {
                NativeBridge.instance.launchNewInstance(hwnd);
              }
            },
            onLaunchAppPath: (exePath) {
              _closeOverlay();
              if (widget.enableNativeBridge) {
                NativeBridge.instance.launchAppPath(exePath);
              }
            },
            onShowWindowContextMenu: (hwnd, anchorX) {
              final match = _windows.where((w) => w.hwnd == hwnd);
              if (match.isNotEmpty) {
                _openWindowIconContextMenuAt(
                  match.first,
                  anchorX,
                  viewportWidth,
                );
              }
            },
            onShowItemContextMenu: (item, anchorX) {
              _openWindowIconContextMenuAt(item, anchorX, viewportWidth);
            },
            onStartSecondaryTap: (anchorX) {
              _toggleWinXMenu(anchorX, viewportWidth);
            },
            onSecondaryTapEmpty: (anchorX) {
              _openTaskbarContextMenuAt(anchorX, viewportWidth);
            },
            onCloseWindow: (hwnd) {
              _closeOverlay();
              if (widget.enableNativeBridge) {
                NativeBridge.instance.closeWindow(hwnd);
              }
            },
          ),
        ),

        const Expanded(flex: 3, child: SizedBox.expand()),
      ],
    );
  }

  Widget _buildBarForegroundChrome(bool isDark, double viewportWidth) {
    return Row(
      children: [
        // Left breathing space: drag handle + double-click recenter (right-click opens Settings)
        Expanded(
          flex: 3,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) {
              _tooltip.hideImmediate();
              _closeOverlay();
              if (widget.enableNativeBridge) {
                NativeBridge.instance.startWindowDrag();
              }
            },
            onDoubleTap: () {
              _closeOverlay();
              if (widget.enableNativeBridge) {
                NativeBridge.instance.recenterWindow();
              }
            },
            child: const SizedBox.expand(),
          ),
        ),

        // Pass all pointer events cleanly down to the centered tab strip
        const Expanded(
          flex: 6,
          child: IgnorePointer(child: SizedBox.expand()),
        ),

        // Right System Tray & Clock rendered directly to the main framebuffer
        Expanded(
          flex: 3,
          child: Align(
            alignment: Alignment.centerRight,
            child: ValueListenableBuilder<int>(
              valueListenable: _overlayRevision,
              builder: (context, _, _) => SystemTrayArea(
                status: _isOverlayLogicallyOpen(_OverlayKind.trayOverflow)
                    ? _systemStatus.copyWith(trayOverflowOpen: true)
                    : _systemStatus,
                volumeOverride: _optimisticVolume,
                now: _now,
                isDarkGlass: isDark,
                onHoverTooltip: (text, anchorX) =>
                    _tooltip.requestShow(text, anchorX, isDark),
                onHideTooltip: _tooltip.hideImmediate,
                onOpenTrayOverflow: (anchorX) {
                  _toggleTrayOverflow(anchorX, viewportWidth);
                },
                onOpenQuickSettings: (anchorX) {
                  _toggleControlCenter(anchorX, viewportWidth);
                },
                onOpenNotifications: (anchorX) {
                  _closeOverlay();
                  _dismissVolumePopupImmediate();
                  if (widget.enableNativeBridge) {
                    NativeBridge.instance.sendSystemShortcut(
                      'notifications',
                      anchorX: anchorX,
                    );
                  }
                },
                onTrayContextMenu: (area, anchorX) {
                  _openTrayContextMenuAt(area, anchorX, viewportWidth);
                },
                onVolumeScroll: (delta, anchorX) =>
                    _handleVolumeScroll(delta, anchorX, viewportWidth),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
