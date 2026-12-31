import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'installer/liquid_glass_installer_app.dart';
import 'models/taskbar_models.dart';
import 'motion/prism_motion.dart';
import 'services/native_bridge.dart';
import 'settings/liquid_glass_settings_app.dart';
import 'widgets/liquid_backdrop_layer.dart';
import 'widgets/liquid_bubble_lens.dart';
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
      _BarMorphMaskShader.preWarm(),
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
    required this.anchorGlobalX,
    this.anchorGlobalPoint,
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

  /// Global screen x of the taskbar icon / cursor the popup unfolds from.
  final double anchorGlobalX;

  /// Exact global pointer/origin point for radial popup unfold (Start icon
  /// center or right-click cursor). Null keeps bottom-anchored expansion.
  final Offset? anchorGlobalPoint;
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
    this.initialDockState,
    this.dockStateStream,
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
  final DockStateInfo? initialDockState;
  final Stream<DockStateInfo>? dockStateStream;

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
          initialDockState: widget.initialDockState,
          dockStateStream: widget.dockStateStream,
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
    this.initialDockState,
    this.dockStateStream,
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
  final DockStateInfo? initialDockState;
  final Stream<DockStateInfo>? dockStateStream;
  final GlassTuningConfig tuning;
  final ValueChanged<GlassTuningConfig> onTuningChanged;

  @override
  State<TaskbarShellPage> createState() => _TaskbarShellPageState();
}

/// Pre-warmed analytic squircle SDF mask shader used with
/// `ShaderMask(blendMode: BlendMode.dstIn)` around the bottom morph zone's
/// glass background shell so pixels outside the morphing glass silhouette stay
/// 100% transparent (`alpha = 0`) while keeping unclipped backdrop pixels inside
/// the SaveLayer for halo-free refraction and frost blur.
class _BarMorphMaskShader {
  static const String _assetPath = 'shaders/bar_morph_mask.frag';
  static ui.FragmentProgram? _cachedProgram;
  static Future<void>? _warmUpFuture;

  static ui.FragmentProgram? get program => _cachedProgram;

  static Future<void> preWarm() {
    if (_cachedProgram != null) return Future<void>.value();
    return _warmUpFuture ??= _load();
  }

  static Future<void> _load() async {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    try {
      _cachedProgram = await ui.FragmentProgram.fromAsset(_assetPath);
    } catch (_) {
      // Tests / non-Impeller environments fall back cleanly to ClipPath.
    }
  }
}

/// Pure immutable geometry snapshot for a single frame of the iOS 27
/// floating-capsule <-> edge-docked Liquid Glass morph animation.
class DockMorphGeometry {
  const DockMorphGeometry({
    required this.progress,
    required this.barLeft,
    required this.barWidth,
    required this.barBottom,
    required this.barHeight,
    required this.topRadius,
    required this.bottomRadius,
    required this.edgeBleed,
    required this.horizontalPadding,
    required this.contentOffsetY,
    required this.viewportWidth,
    required this.isSettled,
  });

  /// Extra vertical headroom reserved inside the morph container above the
  /// resting floating capsule so elastic retract lift never clips the top rim.
  static const double elasticHeadroom = 10.0;

  factory DockMorphGeometry.resolve({
    required double rawProgress,
    required double viewportWidth,
    required double floatingWidth,
    required double floatingHeight,
    required double floatingBottom,
    required double floatingRadius,
    required double dockedHeight,
    double? shellProgressOverride,
    bool isSettled = true,
  }) {
    final safeVw = math.max(1.0, viewportWidth);
    final safeFloatW = floatingWidth.clamp(math.min(320.0, safeVw), safeVw);
    final p = (shellProgressOverride ?? rawProgress).clamp(0.0, 1.0);

    double smoothstep(double e0, double e1, double x) {
      final t = ((x - e0) / (e1 - e0)).clamp(0.0, 1.0);
      return t * t * (3.0 - 2.0 * t);
    }

    // Q-elastic over/under-shoot terms from the underdamped spring:
    // - Expand overshoot (rawProgress > 1): the outer glass shell locks flush
    //   against the monitor bezels and maximized window edge (barTop ==
    //   dockedHeight with zero gap and zero upward seam bounce), while inner
    //   icons & tray carry soft horizontal + downward cushion inertia inside
    //   the stationary 48dp bar.
    // - Retract overshoot (rawProgress < 0): volume-preserving droplet surface
    //   tension pulls the floating capsule narrower while lifting & plumping.
    final expandOver = math.max(0.0, rawProgress - 1.0).clamp(0.0, 0.14);
    final retractUnder = math.max(0.0, -rawProgress).clamp(0.0, 0.16);

    final baseWidth = ui.lerpDouble(safeFloatW, safeVw, p) ?? safeFloatW;
    final widthSpan = math.max(0.0, safeVw - safeFloatW);
    final retractPinch = math.min(widthSpan * 0.28 * retractUnder, 26.0);
    final minWidth = math.max(240.0, math.min(safeFloatW, safeVw) - 30.0);
    final barWidth = (baseWidth - retractPinch).clamp(minWidth, safeVw);
    final barLeft = ((safeVw - barWidth) * 0.5).clamp(0.0, safeVw);

    // Zero-velocity-landing C1 vertical drop (d/dp -> 0 as p -> 1) so the
    // bottom edge glides smoothly onto the monitor shelf with no brick-wall
    // slam, plus buoyant elastic lift on retract landing.
    final bottomT = 1.0 - math.pow(1.0 - p, 1.65).toDouble();
    final liftBounce = math.min(retractUnder * 62.0, 5.5);
    final rawBottom =
        (ui.lerpDouble(floatingBottom, 0.0, bottomT) ?? 0.0) + liftBounce;

    // Zero-velocity-landing height curve with volume-preserving plump on
    // retract and an exact flush lock at dockedHeight on expand (never dips
    // below dockedHeight and never bounces away from the maximized window).
    final heightT = 1.0 - math.pow(1.0 - p, 1.25).toDouble();
    final minTopFloor = math.min(floatingHeight + floatingBottom, dockedHeight);
    final rawBaseHeight =
        ui.lerpDouble(floatingHeight, dockedHeight, heightT) ?? floatingHeight;
    final baseHeight = math.max(rawBaseHeight, minTopFloor - rawBottom);
    final retractPlump = math.min(retractUnder * 34.0, 2.8);
    final minH = math.min(floatingHeight, dockedHeight);
    final maxH = math.max(floatingHeight, dockedHeight);
    final barHeight = (baseHeight + retractPlump)
        .clamp(math.max(36.0, minH - 3.5), maxH + 3.5)
        .toDouble();

    // Guarantee elastic retract bounce stays strictly inside morph container
    // headroom so the top glass specular rim is never hard-clipped.
    final maxAllowedTop =
        math.max(floatingHeight + floatingBottom, dockedHeight) +
            elasticHeadroom -
            1.0;
    final barBottom = rawBottom
        .clamp(0.0, math.max(0.0, maxAllowedTop - barHeight))
        .toDouble();

    // Continuous iOS 27 surface-tension corner flattening tuned so top corners
    // flatten cleanly above rcWork.bottom before full docking (zero corner
    // notch gap against maximized windows).
    final rawBottomR = floatingRadius * math.pow(1.0 - p, 1.65).toDouble();
    final rawTopR = floatingRadius * math.pow(1.0 - p, 1.45).toDouble();
    final bottomRadius = rawBottomR < 0.08 ? 0.0 : rawBottomR;
    final topRadius = rawTopR < 0.08 ? 0.0 : rawTopR;

    // Seamless bezel fusion at the final stretch of docking: bleed only the
    // left, right, and bottom glass walls past the clipped viewport so those
    // three edges merge invisibly into the monitor bezel while the top edge
    // retains the full iOS 27 refractive bevel & specular hairline divider.
    final edgeBleed = smoothstep(0.76, 1.0, p) * 22.0;
    final basePad = ui.lerpDouble(14.0, 12.0, p) ?? 14.0;
    final expandPadImpulse = math.min(expandOver * 88.0, 4.0);
    final horizontalPadding = (basePad - expandPadImpulse).clamp(8.0, 16.0);

    // Internal Q-elastic downward cushion for icons & clock inside the docked
    // bar (same-sign continuation of the floating -> docked descent, then soft
    // spring-back to vertical center without moving the outer glass top rim).
    final contentOffsetY = math.min(expandOver * 38.0, 1.9);

    return DockMorphGeometry(
      progress: p,
      barLeft: barLeft,
      barWidth: barWidth,
      barBottom: barBottom,
      barHeight: barHeight,
      topRadius: topRadius,
      bottomRadius: bottomRadius,
      edgeBleed: edgeBleed,
      horizontalPadding: horizontalPadding,
      contentOffsetY: contentOffsetY,
      viewportWidth: safeVw,
      isSettled: isSettled,
    );
  }

  final double progress;
  final double barLeft;
  final double barWidth;
  final double barBottom;
  final double barHeight;
  final double topRadius;
  final double bottomRadius;
  final double edgeBleed;
  final double horizontalPadding;
  final double contentOffsetY;
  final double viewportWidth;
  final bool isSettled;

  double get barRight => barLeft + barWidth;
  double get barTopFromBottom => barBottom + barHeight;
  double get barCenterYFromBottom => barBottom + barHeight * 0.5;

  double get glassLeft => barLeft - edgeBleed;
  double get glassRight => (viewportWidth - barRight) - edgeBleed;
  double get glassBottom => barBottom - edgeBleed;
  double get glassHeight => barHeight + edgeBleed;
  double get glassWidth => barWidth + edgeBleed * 2.0;

  LiquidShape get glassShape {
    // Always use one shape class (superellipse with per-corner radii) through
    // floating, mid-morph, and settled docked states so the shader geometry
    // pipeline never swaps on the settled frame and flashes the taskbar edge.
    return LiquidVerticalRoundedSuperellipse(
      topRadius: topRadius,
      bottomRadius: bottomRadius,
    );
  }

  OutlinedBorder get contentClipShape {
    if (topRadius <= 0.0 && bottomRadius <= 0.0) {
      return const RoundedRectangleBorder(borderRadius: BorderRadius.zero);
    }
    return RoundedSuperellipseBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(topRadius),
        bottom: Radius.circular(bottomRadius),
      ),
    );
  }

  Rect visualRectInBottomZone(double bottomZoneHeight) {
    final top = (bottomZoneHeight - barBottom - barHeight)
        .clamp(0.0, bottomZoneHeight);
    return Rect.fromLTWH(barLeft, top, barWidth, barHeight);
  }
}

class _TaskbarShellPageState extends State<TaskbarShellPage>
    with SingleTickerProviderStateMixin {
  static const double _baseHeadroom = 640.0;
  static const double _menuGapAboveBar = 10.0;
  static const Duration _volumeAutoHideDelay = Duration(milliseconds: 1400);

  /// Real monitor headroom reported by the native shell (grown on large
  /// monitors so the 900x800 Start Menu fits without being scaled down).
  double get _availableHeadroom {
    final native = _overlayBackdrop.headroomHeight;
    return native > 1.0 ? native : _baseHeadroom;
  }

  double get _maxOverlayHeight =>
      math.max(40.0, _availableHeadroom - _menuGapAboveBar - 8.0);

  // Q-elastic iOS 27 continuous interruptible springs:
  // - Expand: snappy spread with sealed outer shell + internal icon/tray
  //   momentum cushion so zero gap ever appears against maximized windows.
  // - Retract: crisp droplet surface-tension pull-in with buoyant elastic settle.
  static final SpringDescription _dockExpandSpring =
      SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 430),
    bounce: 0.30,
  );
  static final SpringDescription _dockRetractSpring =
      SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 470),
    bounce: 0.36,
  );
  static const Tolerance _dockSpringTolerance = Tolerance(
    distance: 0.0015,
    velocity: 0.006,
  );

  // Two-slot ping-pong FragmentShader pool for ShaderMask so ShaderMaskLayer
  // always receives a distinct Shader instance (triggering markNeedsAddToScene)
  // and the UI thread never mutates a uniform buffer currently read by Raster.
  final List<ui.FragmentShader> _barMorphMaskShaders = <ui.FragmentShader>[];
  int _barMorphMaskShaderSlot = 0;

  BackdropInfo _backdrop = const BackdropInfo();
  BackdropInfo _overlayBackdrop = const BackdropInfo();
  final ValueNotifier<int> _overlayRevision = ValueNotifier<int>(0);
  final ValueNotifier<double> _trayReservedWidth = ValueNotifier<double>(196.0);
  late DockStateInfo _dockState =
      widget.initialDockState ?? const DockStateInfo();
  late bool _isDocked = widget.initialDockState?.isDocked ?? false;
  late final AnimationController _dockMorphCtrl;
  bool _dockMorphNotifiedActive = false;
  double _expandShellMaxP = 0.0;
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
  double _lastViewportHeight = 720.0;
  Offset? _startIconAnchorGlobal;
  Offset? _searchIconAnchorGlobal;
  Offset? _lastSecondaryTapGlobal;
  _ActiveOverlay? _activeOverlay;
  _OverlayKind? _pendingOverlayKind;
  bool _overlayVisible = false;
  Timer? _overlayCloseFallbackTimer;
  int _overlaySeq = 0;

  bool _isOverlayLogicallyOpen(_OverlayKind kind) =>
      (_activeOverlay?.kind == kind && _overlayVisible) ||
      _pendingOverlayKind == kind;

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
  StreamSubscription<DockStateInfo>? _dockStateSub;
  Timer? _pollTimer;
  Timer? _clockTimer;

  double get _effectiveDockedHeight =>
      _dockState.dockedHeight > 24.0 ? _dockState.dockedHeight : 48.0;

  double _resolveFloatingWidth(double viewportWidth) {
    final safeVw = math.max(1.0, viewportWidth);
    if (_dockState.floatingWidth > 200.0) {
      return _dockState.floatingWidth.clamp(math.min(320.0, safeVw), safeVw);
    }
    if (widget.tuning.autoWidth) {
      return (safeVw - 160.0).clamp(math.min(860.0, safeVw), math.min(1460.0, safeVw));
    }
    final maxW = math.max(math.min(680.0, safeVw), safeVw - 24.0);
    return widget.tuning.capsuleWidth.clamp(math.min(680.0, safeVw), maxW);
  }

  double _resolveBottomZoneHeight() {
    final floatingTop =
        widget.tuning.capsuleHeight + widget.tuning.bottomMargin;
    final computed = math.max(floatingTop, _effectiveDockedHeight);
    if (_dockState.bottomZoneHeight > 24.0) {
      return math.max(_dockState.bottomZoneHeight, computed);
    }
    return computed;
  }

  DockMorphGeometry _resolveCurrentMorphGeometry(double viewportWidth) {
    final raw = _dockMorphCtrl.value;
    double? shellProgressOverride;
    if (_isDocked) {
      final clamped = raw.clamp(0.0, 1.0);
      if (clamped > _expandShellMaxP) {
        _expandShellMaxP = clamped;
      }
      shellProgressOverride = _expandShellMaxP;
    }
    return DockMorphGeometry.resolve(
      rawProgress: raw,
      viewportWidth: viewportWidth,
      floatingWidth: _resolveFloatingWidth(viewportWidth),
      floatingHeight: widget.tuning.capsuleHeight,
      floatingBottom: widget.tuning.bottomMargin,
      floatingRadius: widget.tuning.cornerRadius,
      dockedHeight: _effectiveDockedHeight,
      shellProgressOverride: shellProgressOverride,
      isSettled: !_dockMorphCtrl.isAnimating,
    );
  }

  double get _currentVisualBarTopFromBottom {
    final p = _dockMorphCtrl.value.clamp(0.0, 1.0);
    final floatingTop =
        widget.tuning.capsuleHeight + widget.tuning.bottomMargin;
    return ui.lerpDouble(floatingTop, _effectiveDockedHeight, p) ?? floatingTop;
  }

  double get _currentPopupBottom =>
      _currentVisualBarTopFromBottom + _menuGapAboveBar;

  /// Base (unscaled) corner radius of the current Start Menu preset. Right-click
  /// menus use the same value so their curvature matches the Start Menu.
  double get _startMenuPresetRadius =>
      StartMenuLayoutSpec.of(widget.tuning.startMenuSize).radius;

  Offset _fallbackBarIconGlobal(double x) {
    final progress = _dockMorphCtrl.value.clamp(0.0, 1.0);
    final barHeight =
        ui.lerpDouble(
          widget.tuning.capsuleHeight,
          _effectiveDockedHeight,
          progress,
        ) ??
        widget.tuning.capsuleHeight;
    final centerFromBottom = _currentVisualBarTopFromBottom - barHeight * 0.5;
    return Offset(x, _lastViewportHeight - centerFromBottom);
  }

  Offset? _takeSecondaryTapGlobal() {
    final point = _lastSecondaryTapGlobal;
    _lastSecondaryTapGlobal = null;
    return point;
  }

  bool _isStartMenuPinnedItem(AppWindowItem item) {
    final layout = _startMenuData.pinnedLayout;
    if (layout == null) return false;
    final aumid = item.aumid.toLowerCase();
    final exe = item.exePath.toLowerCase();
    bool matches(StartMenuAppItem app) {
      final appAumid = app.aumid.toLowerCase();
      if (aumid.isNotEmpty && appAumid.isNotEmpty && aumid == appAumid) {
        return true;
      }
      if (exe.isNotEmpty) {
        final target = app.targetPath.toLowerCase();
        final shortcut = app.shortcutPath.toLowerCase();
        if (target == exe || shortcut == exe) return true;
      }
      return false;
    }

    for (final entry in layout) {
      if (entry is StartPinnedApp && matches(entry.app)) return true;
      if (entry is StartPinnedFolder && entry.apps.any(matches)) return true;
    }
    return false;
  }

  void _hideRecentStartApp(StartMenuAppItem app) {
    final id = app.effectiveId.trim();
    if (id.isEmpty) return;
    final current = widget.tuning.hiddenRecentAppIds;
    if (current.contains(id)) return;
    final nextHidden = List<String>.unmodifiable(<String>[...current, id]);
    final nextTuning = widget.tuning.copyWith(hiddenRecentAppIds: nextHidden);
    widget.onTuningChanged(nextTuning);
    if (widget.enableNativeBridge) {
      unawaited(NativeBridge.instance.saveConfigJson(nextTuning.toJsonString()));
    }
  }

  void _setNativeDockMorphActive(bool active) {
    if (_dockMorphNotifiedActive == active) return;
    _dockMorphNotifiedActive = active;
    if (widget.enableNativeBridge) {
      unawaited(NativeBridge.instance.setDockMorphActive(active));
    }
  }

  void _handleDockMorphStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed &&
        status != AnimationStatus.dismissed) {
      return;
    }
    final target = _isDocked ? 1.0 : 0.0;
    if ((_dockMorphCtrl.value - target).abs() <= 0.015) {
      if (_dockMorphCtrl.value != target) {
        _dockMorphCtrl.value = target;
      }
      _setNativeDockMorphActive(false);
      _syncOpenOverlayAfterDockSettle();
    }
  }

  void _syncOpenOverlayAfterDockSettle() {
    final active = _activeOverlay;
    if (active == null || !_overlayVisible || !widget.enableNativeBridge) {
      return;
    }
    unawaited(
      NativeBridge.instance
          .setOverlayPanel(
        left: active.left,
        bottomOffset: _currentPopupBottom,
        width: active.width,
        height: active.height,
        radius: active.radius,
        requiredHeadroom: _availableHeadroom,
        allowFocus: active.kind == _OverlayKind.winX ||
            active.kind == _OverlayKind.startMenu ||
            active.kind == _OverlayKind.everythingSearch,
        captureFullStrip: active.kind == _OverlayKind.windowPreview,
      )
          .then((updated) {
        if (mounted && updated != null) {
          _applyBackdropFromNative(updated);
        }
      }),
    );
  }

  void _applyDockState(DockStateInfo next) {
    final targetDocked = widget.tuning.dockOnMaximize && next.isDocked;
    final stateChanged = targetDocked != _isDocked;
    final metricsChanged =
        (next.floatingWidth - _dockState.floatingWidth).abs() > 0.5 ||
            (next.dockedHeight - _dockState.dockedHeight).abs() > 0.5 ||
            (next.bottomZoneHeight - _dockState.bottomZoneHeight).abs() > 0.5 ||
            (next.monitorWidth - _dockState.monitorWidth).abs() > 0.5;

    _dockState = next;
    _isDocked = targetDocked;

    if (metricsChanged || stateChanged) {
      if (mounted) {
        setState(() {});
      }
    }

    final targetVal = targetDocked ? 1.0 : 0.0;
    if (next.immediate) {
      _dockMorphCtrl.stop();
      _dockMorphCtrl.value = targetVal;
      _expandShellMaxP = targetDocked ? 1.0 : 0.0;
      _setNativeDockMorphActive(false);
      return;
    }

    if (stateChanged) {
      _expandShellMaxP =
          targetDocked ? _dockMorphCtrl.value.clamp(0.0, 1.0) : 0.0;
    }

    if ((_dockMorphCtrl.value - targetVal).abs() < 0.002 &&
        !_dockMorphCtrl.isAnimating) {
      _dockMorphCtrl.value = targetVal;
      _expandShellMaxP = targetDocked ? 1.0 : 0.0;
      _setNativeDockMorphActive(false);
      return;
    }

    _tooltip.hideImmediate();
    if (_isOverlayLogicallyOpen(_OverlayKind.windowPreview)) {
      _closeOverlay(immediate: true);
    }
    _setNativeDockMorphActive(true);
    final spring = targetDocked ? _dockExpandSpring : _dockRetractSpring;
    _dockMorphCtrl.animateWith(
      SpringSimulation(
        spring,
        _dockMorphCtrl.value,
        targetVal,
        _dockMorphCtrl.velocity,
        tolerance: _dockSpringTolerance,
      ),
    );
  }

  @override
  void didUpdateWidget(covariant TaskbarShellPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tuning.dockOnMaximize != widget.tuning.dockOnMaximize) {
      if (!widget.tuning.dockOnMaximize && _isDocked) {
        _applyDockState(
          DockStateInfo(
            isDocked: false,
            monitorWidth: _dockState.monitorWidth,
            floatingWidth: _dockState.floatingWidth,
            dockedHeight: _dockState.dockedHeight,
            bottomZoneHeight: _dockState.bottomZoneHeight,
            immediate: false,
          ),
        );
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _expandShellMaxP = _isDocked ? 1.0 : 0.0;
    _dockMorphCtrl = AnimationController.unbounded(
      vsync: this,
      value: _isDocked ? 1.0 : 0.0,
    )..addStatusListener(_handleDockMorphStatus);
    _initBarMorphMaskShader();
    _tooltip = NativeTooltipHelper(
      isEnabled: () =>
          widget.enableNativeBridge && widget.tuning.enableHoverTooltip,
    );
    if (widget.dockStateStream != null) {
      _dockStateSub = widget.dockStateStream!.listen((state) {
        if (mounted) {
          _applyDockState(state);
        }
      });
    }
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
    final initialDock = await NativeBridge.instance.getDockState();
    if (mounted) {
      _applyDockState(initialDock);
    }
    await _refreshWindowsAndStatus();

    _dockStateSub ??= NativeBridge.instance.onDockStateChanged.listen((state) {
      if (!mounted) return;
      _applyDockState(state);
    });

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
      final geom = _resolveCurrentMorphGeometry(vw);
      switch (action) {
        case 'winX':
          _toggleWinXMenu(vw * 0.5 - 110.0, vw);
        case 'quickSettings':
          _toggleControlCenter(geom.barRight - 118.0, vw);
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
      a.startMenuAtlasRows != b.startMenuAtlasRows ||
      (a.floatingWidth - b.floatingWidth).abs() > 0.5 ||
      (a.dockedHeight - b.dockedHeight).abs() > 0.5 ||
      (a.bottomZoneHeight - b.bottomZoneHeight).abs() > 0.5;

  void _notifyOverlayChanged() {
    if (!mounted) return;
    _overlayRevision.value = _overlayRevision.value + 1;
  }

  void _applyBackdropFromNative(BackdropInfo next, {bool updateOverlay = true}) {
    _overlayBackdrop = next;
    if (next.floatingWidth > 0 || next.dockedHeight > 0) {
      _dockState = DockStateInfo(
        isDocked: _isDocked,
        monitorWidth: next.monitorWidth > 0
            ? next.monitorWidth
            : _dockState.monitorWidth,
        floatingWidth: next.floatingWidth > 0
            ? next.floatingWidth
            : _dockState.floatingWidth,
        dockedHeight: next.dockedHeight > 0
            ? next.dockedHeight
            : _dockState.dockedHeight,
        bottomZoneHeight: next.bottomZoneHeight > 0
            ? next.bottomZoneHeight
            : _dockState.bottomZoneHeight,
      );
    }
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
        .clamp(40.0, _maxOverlayHeight);
    if ((nextHeight - active.height).abs() < 1.0 &&
        (nextWidth - active.width).abs() < 1.0) {
      return;
    }
    final maxLeft =
        (_lastViewportWidth - nextWidth - 8.0).clamp(8.0, double.infinity);
    final nextLeft = (_lastTrayAnchorX - nextWidth * 0.5).clamp(8.0, maxLeft);
    final bottomOffset = _currentPopupBottom;
    if (widget.enableNativeBridge) {
      unawaited(
        NativeBridge.instance
            .setOverlayPanel(
          left: nextLeft,
          bottomOffset: bottomOffset,
          width: nextWidth,
          height: nextHeight,
          radius: active.radius,
          requiredHeadroom: _availableHeadroom,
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
      anchorGlobalX: active.anchorGlobalX,
      anchorGlobalPoint: active.anchorGlobalPoint,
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
        .clamp(40.0, _maxOverlayHeight)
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
      final bottomOffset = _currentPopupBottom;
      unawaited(
        NativeBridge.instance
            .setOverlayPanel(
          left: nextLeft,
          bottomOffset: bottomOffset,
          width: nextWidth,
          height: nextHeight,
          radius: active.radius,
          requiredHeadroom: _availableHeadroom,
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
      anchorGlobalX: anchorX,
      anchorGlobalPoint: active.anchorGlobalPoint,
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
      anchorGlobalPoint: _takeSecondaryTapGlobal(),
      viewportWidth: viewportWidth,
      width: LiquidTaskbarContextMenu.computeWidth(context, items),
      height: LiquidTaskbarContextMenu.heightForCount(items.length),
      radius: _startMenuPresetRadius,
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

  /// Native Windows-style "Show desktop": first invocation minimizes every
  /// open app window, the next invocation restores them.
  void _toggleShowDesktop() {
    _tooltip.hideImmediate();
    _dismissVolumePopupImmediate();
    _closeOverlay();
    if (widget.enableNativeBridge) {
      NativeBridge.instance.toggleShowDesktop();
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
    Offset? anchorGlobalPoint,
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
        .clamp(40.0, _maxOverlayHeight)
        .ceilToDouble();
    final scaledRadius = (radius * scale).clamp(10.0, 34.0);
    final bottomOffset = _currentPopupBottom;
    final maxLeft = (viewportWidth - scaledW - 8.0).clamp(8.0, double.infinity);
    final left = (anchorX - scaledW * 0.5).clamp(8.0, maxLeft).roundToDouble();

    final reqId = ++_overlaySeq;
    _pendingOverlayKind = kind;
    _overlayCloseFallbackTimer?.cancel();
    BackdropInfo? updatedBackdrop;
    if (widget.enableNativeBridge) {
      updatedBackdrop = await NativeBridge.instance.setOverlayPanel(
        left: left,
        bottomOffset: bottomOffset,
        width: scaledW,
        height: scaledH,
        radius: scaledRadius,
        requiredHeadroom: _availableHeadroom,
        allowFocus: allowFocus,
        captureFullStrip: kind == _OverlayKind.windowPreview,
      );
      if (!mounted || reqId != _overlaySeq) return;
    }

    _pendingOverlayKind = null;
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
      anchorGlobalX: anchorGlobalPoint?.dx ?? anchorX,
      anchorGlobalPoint: anchorGlobalPoint,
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
    final hadPending = _pendingOverlayKind != null;
    _pendingOverlayKind = null;
    _overlaySeq++;
    _cancelPreviewTimers();
    _pointerInPreview = false;
    final active = _activeOverlay;
    if (active == null) {
      if ((immediate || hadPending) &&
          notifyNative &&
          widget.enableNativeBridge) {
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
    _overlayCloseFallbackTimer = Timer(const Duration(milliseconds: 420), () {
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
    // Win+X opens from above the dock like the other taskbar menus.
    _lastSecondaryTapGlobal = null;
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

  void _toggleStartMenu(
    double viewportWidth, {
    bool forceOpen = false,
    Offset? anchorGlobalPoint,
  }) {
    if (!forceOpen && _isOverlayLogicallyOpen(_OverlayKind.startMenu)) {
      _closeOverlay();
      return;
    }
    final startSpec = StartMenuLayoutSpec.of(widget.tuning.startMenuSize);
    final origin =
        anchorGlobalPoint ??
        _startIconAnchorGlobal ??
        _fallbackBarIconGlobal(viewportWidth * 0.5);
    _showOverlay(
      kind: _OverlayKind.startMenu,
      anchorX: viewportWidth * 0.5,
      anchorGlobalPoint: origin,
      viewportWidth: viewportWidth,
      width: startSpec.width,
      height: startSpec.height,
      radius: startSpec.radius,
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
    final baseAnchor =
        _startIconAnchorGlobal ?? _fallbackBarIconGlobal(viewportWidth * 0.5);
    final origin =
        _searchIconAnchorGlobal ??
        Offset(baseAnchor.dx + widget.tuning.slotWidth, baseAnchor.dy);
    _showOverlay(
      kind: _OverlayKind.everythingSearch,
      anchorX: viewportWidth * 0.5,
      anchorGlobalPoint: origin,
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
    // Open from the top edge of the dock so the morph stays clear of the bar.
    _lastSecondaryTapGlobal = null;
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
      radius: _startMenuPresetRadius,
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
      LiquidContextMenuAction(
        icon: _isStartMenuPinnedItem(item)
            ? Icons.remove_circle_outline_rounded
            : Icons.push_pin_outlined,
        label: _isStartMenuPinnedItem(item) ? '从开始菜单取消固定' : '固定到开始菜单',
        onTap: () {
          _closeOverlay();
          if (!widget.enableNativeBridge) return;
          if (_isStartMenuPinnedItem(item)) {
            unawaited(
              NativeBridge.instance.unpinApp(
                hwnd: item.hwnd,
                exePath: item.exePath,
                aumid: item.aumid,
                target: 'start',
              ),
            );
          } else {
            unawaited(
              NativeBridge.instance.pinApp(
                hwnd: item.hwnd,
                exePath: item.exePath,
                title: item.displayAppName,
                aumid: item.aumid,
                target: 'start',
              ),
            );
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

    // Open above the dock at the clicked icon's x, like the other taskbar menus.
    _lastSecondaryTapGlobal = null;
    _showOverlay(
      kind: _OverlayKind.contextMenu,
      anchorX: anchorX,
      viewportWidth: viewportWidth,
      width: LiquidTaskbarContextMenu.computeWidth(context, items),
      height: LiquidTaskbarContextMenu.heightForCount(items.length),
      radius: _startMenuPresetRadius,
      contextMenuItems: items,
    );
  }

  void _openTrayContextMenuAt(
    String area,
    double anchorX,
    double viewportWidth,
  ) {
    _lastSecondaryTapGlobal = null;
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
        radius: _startMenuPresetRadius,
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
        radius: _startMenuPresetRadius,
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
    final bottomOffset = _currentPopupBottom;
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
    _dockStateSub?.cancel();
    _pollTimer?.cancel();
    _clockTimer?.cancel();
    _volumeHideTimer?.cancel();
    _volumeOptimisticClearTimer?.cancel();
    _overlayCloseFallbackTimer?.cancel();
    _overlayRevision.dispose();
    _trayReservedWidth.dispose();
    _dockMorphCtrl.removeStatusListener(_handleDockMorphStatus);
    _dockMorphCtrl.dispose();
    for (final shader in _barMorphMaskShaders) {
      shader.dispose();
    }
    _barMorphMaskShaders.clear();
    _cancelPreviewTimers();
    _tooltip.dispose();
    super.dispose();
  }

  void _initBarMorphMaskShader() {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    final cached = _BarMorphMaskShader.program;
    if (cached != null) {
      _allocateMorphMaskPool(cached);
      return;
    }
    _BarMorphMaskShader.preWarm().then((_) {
      if (!mounted) return;
      final loaded = _BarMorphMaskShader.program;
      if (loaded != null && _barMorphMaskShaders.isEmpty) {
        setState(() {
          _allocateMorphMaskPool(loaded);
        });
      }
    });
  }

  void _allocateMorphMaskPool(ui.FragmentProgram program) {
    if (_barMorphMaskShaders.isNotEmpty) return;
    _barMorphMaskShaders
      ..add(program.fragmentShader())
      ..add(program.fragmentShader());
  }

  Widget _buildMaskedGlassShell({
    required DockMorphGeometry geom,
    required double morphZoneHeight,
    required double dpr,
    required Widget child,
  }) {
    if (ui.ImageFilter.isShaderFilterSupported &&
        _barMorphMaskShaders.isNotEmpty) {
      final shader = _barMorphMaskShaders[_barMorphMaskShaderSlot];
      _barMorphMaskShaderSlot =
          (_barMorphMaskShaderSlot + 1) % _barMorphMaskShaders.length;
      final glassTopInZone =
          morphZoneHeight - geom.glassBottom - geom.glassHeight;
      final centerX = geom.glassLeft + geom.glassWidth * 0.5;
      final centerY = glassTopInZone + geom.glassHeight * 0.5;
      final halfW = math.max(1.0, geom.glassWidth * 0.5);
      final halfH = math.max(1.0, geom.glassHeight * 0.5);
      final edgePadLogical = (0.75 / dpr).clamp(0.25, 1.0);
      shader
        ..setFloat(0, centerX)
        ..setFloat(1, centerY)
        ..setFloat(2, halfW)
        ..setFloat(3, halfH)
        ..setFloat(4, geom.topRadius)
        ..setFloat(5, geom.bottomRadius)
        ..setFloat(6, dpr)
        ..setFloat(7, edgePadLogical);
      return ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (_) => shader,
        child: child,
      );
    }
    return ClipPath(
      clipper: _MorphBarPathClipper(
        rect: geom.visualRectInBottomZone(morphZoneHeight),
        topRadius: geom.topRadius,
        bottomRadius: geom.bottomRadius,
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.tuning.isDarkGlass;
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 4.0);
    final bottomZoneHeight = _resolveBottomZoneHeight();
    // Snap morphZoneHeight up to whole physical pixels so ShaderMask's
    // maskRect.top matches AdaptiveLiquidGlassLayer's passPhysical.top to 0px.
    final morphZoneHeight =
        ((bottomZoneHeight + DockMorphGeometry.elasticHeadroom) * dpr)
                .ceilToDouble() /
            dpr;
    final steadyTrayHeight = _effectiveDockedHeight.clamp(36.0, 74.0);
    final steadyTrayBarHeight =
        math.min(widget.tuning.capsuleHeight, _effectiveDockedHeight);
    const dockedRightPad = 12.0;

    final barGlassSettings = widget.tuning.toBarSettings();
    final popupScale = widget.tuning.popupScale.clamp(0.75, 1.25);

    return LiquidBubbleTuningScope(
      tuning: widget.tuning,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: LayoutBuilder(
          builder: (context, constraints) {
            final viewportWidth = constraints.maxWidth;
            final viewportHeight = constraints.maxHeight;
            _lastViewportWidth = viewportWidth;
            _lastViewportHeight = viewportHeight;
            final volPopupW =
                (LiquidVolumePopup.popupWidth * popupScale).roundToDouble();
            final volPopupH =
                (LiquidVolumePopup.popupHeight * popupScale).roundToDouble();

            // Pre-built static SystemTrayArea subtree: moved purely via GPU
            // Transform.translate during dock morphs so the clock never
            // re-layouts or snaps integer text baselines mid-animation.
            final staticTrayChrome = RepaintBoundary(
              child: Align(
                alignment: Alignment.centerRight,
                child: _buildBarForegroundChrome(
                  isDark,
                  viewportWidth,
                  steadyTrayBarHeight,
                ),
              ),
            );

            return AnimatedBuilder(
              animation: _dockMorphCtrl,
              builder: (context, trayChrome) {
                final geom = _resolveCurrentMorphGeometry(viewportWidth);
                final popupBottom = geom.barTopFromBottom + _menuGapAboveBar;
                final barTopInZone = (morphZoneHeight -
                        geom.barBottom -
                        geom.barHeight)
                    .clamp(0.0, morphZoneHeight);
                final dockedTopInZone =
                    (morphZoneHeight - _effectiveDockedHeight)
                        .clamp(0.0, morphZoneHeight);
                final dockedClampWeight =
                    ((geom.progress - 0.85) / 0.15).clamp(0.0, 1.0);
                final safeTopClampTarget = math.max(
                  barTopInZone,
                  ui.lerpDouble(
                        barTopInZone,
                        dockedTopInZone,
                        dockedClampWeight,
                      ) ??
                      barTopInZone,
                );
                final topClampBlend = (geom.progress * 3.0).clamp(0.0, 1.0);
                final effectiveTopClampY = geom.progress > 0.001
                    ? (ui.lerpDouble(0.0, safeTopClampTarget, topClampBlend) ??
                        0.0)
                    : 0.0;

                // Continuous GPU subpixel offset anchoring SystemTrayArea to
                // the morphing bar's right inset & exact vertical center, plus
                // synchronized internal Q-elastic cushion on expand impact.
                final rawTrayDx = (geom.barRight - geom.horizontalPadding) -
                    (viewportWidth - dockedRightPad);
                final rawTrayDy =
                    -(geom.barCenterYFromBottom - steadyTrayHeight * 0.5) +
                        geom.contentOffsetY;
                final isAnimating = _dockMorphCtrl.isAnimating;
                final trayDx = isAnimating
                    ? rawTrayDx
                    : (rawTrayDx * dpr).roundToDouble() / dpr;
                final trayDy = isAnimating
                    ? rawTrayDy
                    : (rawTrayDy * dpr).roundToDouble() / dpr;

                return Stack(
                  fit: StackFit.expand,
                  children: [
                    // Bottom fixed-height morph zone with elastic retract
                    // headroom. The glass shell is masked via dstIn ShaderMask
                    // so unclipped backdrop pixels inside the SaveLayer provide
                    // halo-free refraction/frost while everything outside the
                    // morphing glass silhouette stays 100% transparent (alpha=0)
                    // with zero opaque ghost strips during DWM window transitions.
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: morphZoneHeight,
                      child: ClipRect(
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Positioned.fill(
                              child: _buildMaskedGlassShell(
                                geom: geom,
                                morphZoneHeight: morphZoneHeight,
                                dpr: dpr,
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    Positioned.fill(
                                      child: RepaintBoundary(
                                        child: LiquidBackdropLayer(
                                          backdrop: _backdrop,
                                          isDarkGlass: isDark,
                                          topClampY: effectiveTopClampY,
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
                                            Positioned(
                                              left: geom.glassLeft,
                                              right: geom.glassRight,
                                              bottom: geom.glassBottom,
                                              height: geom.glassHeight,
                                              child: AdaptiveGlass.grouped(
                                                quality: GlassQuality.premium,
                                                shape: geom.glassShape,
                                                child: const SizedBox.expand(),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),

                            // Interactive taskbar strip & tap glow rendered in
                            // the root pass above the masked glass shell so the
                            // analytic hover lens refracts glass + icons cleanly.
                            Positioned(
                              left: geom.barLeft,
                              width: geom.barWidth,
                              bottom: geom.barBottom,
                              height: geom.barHeight,
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onTap: _closeOverlay,
                                onSecondaryTapUp: (details) {
                                  _openTaskbarContextMenuAt(
                                    details.globalPosition.dx,
                                    viewportWidth,
                                  );
                                },
                                child: GlassGlow(
                                  clipper: ShapeBorderClipper(
                                    shape: geom.contentClipShape,
                                  ),
                                  glowColor: isDark
                                      ? const Color(0x1AFFFFFF)
                                      : const Color(0x20FFFFFF),
                                  glowRadius: 1.1,
                                  glowOnTapOnly: true,
                                  hitTestBehavior: HitTestBehavior.translucent,
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: geom.horizontalPadding,
                                    ),
                                    child: Transform.translate(
                                      offset: Offset(0.0, geom.contentOffsetY),
                                      child: _buildBarGlassStrip(
                                        isDark,
                                        viewportWidth,
                                        geom.barHeight,
                                        allowDrag:
                                            !_isDocked &&
                                            !widget.tuning.lockTaskbar,
                                        dockProgress: geom.progress,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),

                            // Crisp direct-rendered System Tray & Clock moving
                            // purely via GPU Transform.translate (0 per-frame
                            // layout churn, 0 end-of-morph pixel jump).
                            Positioned(
                              right: dockedRightPad,
                              bottom: 0.0,
                              height: steadyTrayHeight,
                              child: Transform.translate(
                                offset: Offset(trayDx, trayDy),
                                child: trayChrome!,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Active floating Liquid Glass overlay isolated via
                    // ValueNotifier so switching previews / popups never rebuilds
                    // the bottom taskbar glass capsule, icon strip, or hover lens.
                    Positioned.fill(
                      child: ValueListenableBuilder<int>(
                        valueListenable: _overlayRevision,
                        builder: (context, _, _) {
                          final activeOverlay = _activeOverlay;
                          if (activeOverlay == null) {
                            return const SizedBox.shrink();
                          }
                          final overlayTop = viewportHeight -
                              popupBottom -
                              activeOverlay.height;
                          final isStartMenuOverlay =
                              activeOverlay.kind == _OverlayKind.startMenu ||
                              activeOverlay.kind ==
                                  _OverlayKind.everythingSearch;
                          final isCursorContext =
                              activeOverlay.kind == _OverlayKind.contextMenu &&
                              activeOverlay.anchorGlobalPoint != null;
                          final startSelectionW =
                              (widget.tuning.slotWidth + 10.0)
                                  .clamp(40.0, 84.0)
                                  .toDouble();
                          final startSelectionH = (geom.barHeight - 1.6)
                              .clamp(32.0, 68.0)
                              .toDouble();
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
                                    anchorX:
                                        (activeOverlay.anchorGlobalX -
                                                activeOverlay.left)
                                            .clamp(0.0, activeOverlay.width),
                                    anchorPoint:
                                        activeOverlay.anchorGlobalPoint == null
                                        ? null
                                        : activeOverlay.anchorGlobalPoint! -
                                              Offset(
                                                activeOverlay.left,
                                                overlayTop,
                                              ),
                                    anchorWidth: isCursorContext
                                        ? 0.0
                                        : (isStartMenuOverlay
                                              ? startSelectionW
                                              : 40.0),
                                    anchorHeight: isCursorContext
                                        ? 0.0
                                        : (isStartMenuOverlay
                                              ? startSelectionH
                                              : 40.0),
                                    jelly:
                                        widget.tuning.enablePopupJellyAnimation,
                                    scaleContent: !isStartMenuOverlay,
                                    liquidSelection: isStartMenuOverlay,
                                    anchorRadius:
                                        (widget.tuning.cornerRadius - 4.0)
                                            .clamp(10.0, 28.0)
                                            .toDouble(),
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
                            muted: _systemStatus.muted &&
                                _optimisticVolume == null,
                            isDragging: _isDraggingVolumeSlider,
                            isDarkGlass: isDark,
                            glassSettings: barGlassSettings,
                            backdrop: _overlayBackdrop,
                            popupLeft: _volumePopupLeft,
                            popupTop: viewportHeight - popupBottom - volPopupH,
                            scale: popupScale,
                            enablePopupJellyAnimation:
                                widget.tuning.enablePopupJellyAnimation,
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
              child: staticTrayChrome,
            );
          },
        ),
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
          glassSettings: widget.tuning.toBarSettings(),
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
            await _handleTrayInteract(item, action);
          },
          onInteractIconAt: (item, action, tileRect, tapPos) async {
            await _handleTrayInteract(
              item,
              action,
              tileRect: tileRect,
              tapPos: tapPos,
            );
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
          size: widget.tuning.startMenuSize,
          tuning: widget.tuning,
          hiddenRecentAppIds: widget.tuning.hiddenRecentAppIds.toSet(),
          onHideRecentApp: _hideRecentStartApp,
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
                  target: 'start',
                ),
              );
            }
          },
          onUnpinStartApp: (app) {
            if (!widget.enableNativeBridge) return;
            unawaited(
              NativeBridge.instance.unpinApp(
                exePath: app.targetPath.isNotEmpty
                    ? app.targetPath
                    : app.shortcutPath,
                aumid: app.aumid,
                shortcutPath: app.shortcutPath,
                keepOverlayOpen: true,
                target: 'start',
              ),
            );
          },
          onPinToTaskbar: (app) {
            if (!widget.enableNativeBridge) return;
            unawaited(
              NativeBridge.instance.pinApp(
                exePath: app.targetPath.isNotEmpty
                    ? app.targetPath
                    : app.shortcutPath,
                title: app.name,
                aumid: app.aumid,
                shortcutPath: app.shortcutPath,
                keepOverlayOpen: true,
                target: 'taskbar',
              ),
            );
          },
          onUnpinFromTaskbar: (app) {
            if (!widget.enableNativeBridge) return;
            unawaited(
              NativeBridge.instance.unpinApp(
                exePath: app.targetPath.isNotEmpty
                    ? app.targetPath
                    : app.shortcutPath,
                aumid: app.aumid,
                shortcutPath: app.shortcutPath,
                keepOverlayOpen: true,
                target: 'taskbar',
              ),
            );
          },
          onOpenAppLocation: (app) {
            _closeOverlay();
            if (!widget.enableNativeBridge) return;
            final target = app.targetPath.isNotEmpty
                ? app.targetPath
                : app.shortcutPath;
            if (target.isEmpty) return;
            NativeBridge.instance.openWindowLocation(hwnd: 0, exePath: target);
          },
          onUpdatePinnedLayout: (layout) {
            if (!widget.enableNativeBridge) return;
            unawaited(NativeBridge.instance.setStartPinnedLayout(layout));
          },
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
          onSecondaryTapWindowGlobal: (position) =>
              _lastSecondaryTapGlobal = position,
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

  Future<void> _handleTrayInteract(
    TrayIconItem item,
    String action, {
    Rect? tileRect,
    Offset? tapPos,
  }) async {
    if (!widget.enableNativeBridge) {
      if (action != 'rightClick') {
        _closeOverlay();
      }
      return;
    }
    final res = await NativeBridge.instance.interactTrayIcon(
      id: item.id,
      action: action,
      anchorX: tapPos?.dx,
      anchorY: tapPos?.dy,
      tileLeft: (tileRect != null && !tileRect.isEmpty) ? tileRect.left : null,
      tileTop: (tileRect != null && !tileRect.isEmpty) ? tileRect.top : null,
      tileWidth:
          (tileRect != null && !tileRect.isEmpty) ? tileRect.width : null,
      tileHeight:
          (tileRect != null && !tileRect.isEmpty) ? tileRect.height : null,
    );
    if (!mounted) return;
    if (res.uipiBlocked) {
      _trayUipiNotice = '需管理员权限运行';
      _notifyOverlayChanged();
      _syncOpenTrayOverlayGeometry();
      return;
    }
    // Match native Windows tray overflow: right-click keeps the tray open
    // while the app's native context menu displays on top; only left-click /
    // double-click closes the tray immediately.
    if (action != 'rightClick') {
      _closeOverlay();
    }
  }

  Widget _buildBarGlassStrip(
    bool isDark,
    double viewportWidth,
    double effectiveBarHeight, {
    required bool allowDrag,
    required double dockProgress,
  }) {
    final leftSafeInset =
        ui.lerpDouble(32.0, 12.0, dockProgress.clamp(0.0, 1.0)) ?? 32.0;
    final emptyDragLayer = allowDrag
        ? GestureDetector(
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
          )
        : null;

    return ValueListenableBuilder<int>(
      valueListenable: _overlayRevision,
      builder: (context, _, _) {
        final startMenuOpen = _isOverlayLogicallyOpen(_OverlayKind.startMenu);
        return ValueListenableBuilder<double>(
          valueListenable: _trayReservedWidth,
          builder: (context, trayReserve, _) => LiquidTaskbarTabStrip(
            windows: _windows,
            isDarkGlass: isDark,
            tuning: widget.tuning,
            startMenuOpen: startMenuOpen,
            windowPreviewGroupKey:
                _activeOverlay?.kind == _OverlayKind.windowPreview
                ? _activeOverlay?.previewGroupKey
                : null,
            barHeightOverride: effectiveBarHeight,
            leftSafeInset: leftSafeInset,
            rightSafeInset: trayReserve,
            emptyAreaBackground: emptyDragLayer,
            iconAtlasTextureId: _backdrop.iconAtlasTextureId,
            iconAtlasCols: _backdrop.iconAtlasCols,
            iconAtlasRows: _backdrop.iconAtlasRows,
            onHoverTooltip: (text, anchorX) =>
                _tooltip.requestShow(text, anchorX, isDark),
            onHideTooltip: _tooltip.hideImmediate,
            onStartAnchorChanged: (anchor) => _startIconAnchorGlobal = anchor,
            onSearchAnchorChanged: (anchor) => _searchIconAnchorGlobal = anchor,
            onSecondaryTapGlobal: (position) =>
                _lastSecondaryTapGlobal = position,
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
        );
      },
    );
  }

  Widget _buildBarForegroundChrome(
    bool isDark,
    double viewportWidth,
    double effectiveBarHeight,
  ) {
    return _TrayWidthReporter(
      onWidthChanged: (w) {
        if (!mounted) return;
        final next = (w + 10.0).clamp(150.0, 360.0);
        if ((_trayReservedWidth.value - next).abs() > 1.0) {
          _trayReservedWidth.value = next;
        }
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ValueListenableBuilder<int>(
            valueListenable: _overlayRevision,
            builder: (context, _, _) => SystemTrayArea(
              status: _isOverlayLogicallyOpen(_OverlayKind.trayOverflow)
                  ? _systemStatus.copyWith(trayOverflowOpen: true)
                  : _systemStatus,
              volumeOverride: _optimisticVolume,
              now: _now,
              isDarkGlass: isDark,
              barHeight: effectiveBarHeight,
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
              onTraySecondaryTapGlobal: (position) =>
                  _lastSecondaryTapGlobal = position,
              onVolumeScroll: (delta, anchorX) =>
                  _handleVolumeScroll(delta, anchorX, viewportWidth),
            ),
          ),
          if (widget.tuning.showDesktopButton)
            _ShowDesktopButton(
              isDarkGlass: isDark,
              barHeight: effectiveBarHeight,
              onTap: _toggleShowDesktop,
              onHoverTooltip: (text, anchorX) =>
                  _tooltip.requestShow(text, anchorX, isDark),
              onHideTooltip: _tooltip.hideImmediate,
            ),
        ],
      ),
    );
  }
}

/// Native Windows 11-style "Show desktop" sliver pinned to the far right of
/// the taskbar (after the system tray & clock).
class _ShowDesktopButton extends StatefulWidget {
  const _ShowDesktopButton({
    required this.isDarkGlass,
    required this.barHeight,
    required this.onTap,
    this.onHoverTooltip,
    this.onHideTooltip,
  });

  final bool isDarkGlass;
  final double barHeight;
  final VoidCallback onTap;
  final void Function(String text, double anchorX)? onHoverTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<_ShowDesktopButton> createState() => _ShowDesktopButtonState();
}

class _ShowDesktopButtonState extends State<_ShowDesktopButton> {
  final GlobalKey _key = GlobalKey();
  bool _hovered = false;
  bool _pressed = false;

  double _centerX() {
    final renderObject = _key.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      return renderObject
          .localToGlobal(Offset(renderObject.size.width * 0.5, 0.0))
          .dx;
    }
    return 0.0;
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.isDarkGlass
        ? Colors.white.withValues(alpha: 0.94)
        : const Color(0xFF0D1117);
    final barH = widget.barHeight.clamp(36.0, 74.0);
    final restingH = (barH * 0.34).clamp(13.0, 21.0);
    return MouseRegion(
      key: _key,
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hovered = true);
        widget.onHoverTooltip?.call('显示桌面', _centerX());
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
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: () {
          widget.onHideTooltip?.call();
          widget.onTap();
        },
        child: SizedBox(
          width: 18,
          height: barH,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              curve: PrismMotion.decelerate,
              width: _hovered ? 11.0 : 3.5,
              height: _hovered ? barH - 16.0 : restingH,
              decoration: BoxDecoration(
                color: fg.withValues(
                  alpha: _pressed ? 0.62 : (_hovered ? 0.30 : 0.50),
                ),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: Colors.white.withValues(alpha: _hovered ? 0.34 : 0.10),
                  width: 0.7,
                ),
                boxShadow: _hovered
                    ? <BoxShadow>[
                        BoxShadow(
                          color: Colors.white.withValues(alpha: 0.16),
                          blurRadius: 8,
                          spreadRadius: 0.5,
                        ),
                      ]
                    : const <BoxShadow>[],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Non-Impeller / unit-test fallback silhouette clipper matching
/// `shaders/bar_morph_mask.frag`.
class _MorphBarPathClipper extends CustomClipper<Path> {
  const _MorphBarPathClipper({
    required this.rect,
    required this.topRadius,
    required this.bottomRadius,
  });

  final Rect rect;
  final double topRadius;
  final double bottomRadius;

  @override
  Path getClip(Size size) {
    final path = Path();
    if (topRadius <= 0.0 && bottomRadius <= 0.0) {
      path.addRect(rect);
    } else {
      path.addRRect(
        RRect.fromRectAndCorners(
          rect,
          topLeft: Radius.circular(topRadius),
          topRight: Radius.circular(topRadius),
          bottomLeft: Radius.circular(bottomRadius),
          bottomRight: Radius.circular(bottomRadius),
        ),
      );
    }
    return path;
  }

  @override
  bool shouldReclip(_MorphBarPathClipper oldClipper) =>
      oldClipper.rect != rect ||
      oldClipper.topRadius != topRadius ||
      oldClipper.bottomRadius != bottomRadius;
}

/// Reports the rendered logical width of [SystemTrayArea] via post-frame
/// callback so [LiquidTaskbarTabStrip] dynamically reserves the exact tray
/// clearance across all DPI scales, system text sizes, and fonts.
class _TrayWidthReporter extends SingleChildRenderObjectWidget {
  const _TrayWidthReporter({
    required this.onWidthChanged,
    required super.child,
  });

  final ValueChanged<double> onWidthChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTrayWidthReporter(onWidthChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderTrayWidthReporter renderObject,
  ) {
    renderObject.onWidthChanged = onWidthChanged;
  }
}

class _RenderTrayWidthReporter extends RenderProxyBox {
  _RenderTrayWidthReporter(this.onWidthChanged);

  ValueChanged<double> onWidthChanged;
  double? _lastReportedWidth;

  @override
  void performLayout() {
    super.performLayout();
    final w = size.width;
    if (_lastReportedWidth == null || (_lastReportedWidth! - w).abs() > 0.5) {
      _lastReportedWidth = w;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        onWidthChanged(w);
      });
    }
  }
}
