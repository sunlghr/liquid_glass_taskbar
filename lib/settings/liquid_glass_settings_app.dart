import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_motion.dart';
import '../services/native_bridge.dart';

enum _SettingsSection {
  appearance,
  optics,
  layout,
  motion,
  startMenuSize,
  desktop,
  startup,
}

class _SidebarEntry {
  const _SidebarEntry({
    required this.section,
    required this.title,
    required this.subtitle,
  });

  final _SettingsSection section;
  final String title;
  final String subtitle;
}

class _SidebarGroup {
  const _SidebarGroup({
    required this.header,
    required this.entries,
  });

  final String header;
  final List<_SidebarEntry> entries;
}

const List<_SidebarGroup> _kSidebarGroups = [
  _SidebarGroup(
    header: '外观与材质',
    entries: [
      _SidebarEntry(
        section: _SettingsSection.appearance,
        title: '外观预设',
        subtitle: '预设与色调',
      ),
      _SidebarEntry(
        section: _SettingsSection.optics,
        title: '光学材质',
        subtitle: '折射、磨砂与高光',
      ),
    ],
  ),
  _SidebarGroup(
    header: '布局与交互',
    entries: [
      _SidebarEntry(
        section: _SettingsSection.layout,
        title: '胶囊与图标',
        subtitle: '尺寸、圆角与间距',
      ),
      _SidebarEntry(
        section: _SettingsSection.motion,
        title: '透镜动效',
        subtitle: '放大倍率与弹性反馈',
      ),
      _SidebarEntry(
        section: _SettingsSection.startMenuSize,
        title: '开始菜单尺寸',
        subtitle: '面板尺寸与图标比例',
      ),
    ],
  ),
  _SidebarGroup(
    header: '系统',
    entries: [
      _SidebarEntry(
        section: _SettingsSection.desktop,
        title: '桌面集成',
        subtitle: '搜索与代理控制',
      ),
      _SidebarEntry(
        section: _SettingsSection.startup,
        title: '启动与管理',
        subtitle: '权限、自启与维护',
      ),
    ],
  ),
];

/// Independent immersive iPadOS-style Liquid Glass settings studio (`--settings`).
///
/// Uses a classic iPadOS split-view layout (left icon-indexed sidebar + right
/// detail pane with far-right full-area scrolling) rendered over a shared
/// `AdaptiveLiquidGlassLayer` on a frameless DWM rounded window.
class LiquidGlassSettingsApp extends StatefulWidget {
  const LiquidGlassSettingsApp({
    this.enableNativeBridge = true,
    super.key,
  });

  final bool enableNativeBridge;

  @override
  State<LiquidGlassSettingsApp> createState() => _LiquidGlassSettingsAppState();
}

class _LiquidGlassSettingsAppState extends State<LiquidGlassSettingsApp> {
  final ScrollController _detailScrollController = ScrollController();
  final ScrollController _sidebarScrollController = ScrollController();

  GlassTuningConfig _config = const GlassTuningConfig();
  _SettingsSection _selectedSection = _SettingsSection.appearance;
  bool _taskbarConnected = false;
  bool _launchAtStartup = false;
  bool _startupUseScheduledTask = false;
  bool _startupRunElevated = false;
  bool _taskbarElevated = false;
  String _captureBackend = 'magnification';
  bool _screenshotVisible = true;
  bool _retryCaptureBusy = false;
  bool _startupBusy = false;
  bool _elevationBusy = false;
  String? _elevationFeedback;
  ClashHotkeyStatus _clashHotkeys = const ClashHotkeyStatus();
  bool _clashHotkeysLoading = false;
  EverythingStatus _everythingStatus = const EverythingStatus();
  Timer? _saveDebounce;
  Timer? _statusTimer;

  _SidebarEntry get _activeEntry {
    for (final group in _kSidebarGroups) {
      for (final entry in group.entries) {
        if (entry.section == _selectedSection) return entry;
      }
    }
    return _kSidebarGroups.first.entries.first;
  }

  @override
  void initState() {
    super.initState();
    if (widget.enableNativeBridge) {
      _loadInitial();
      _statusTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => _refreshConnection(),
      );
    }
  }

  Future<void> _loadInitial() async {
    final results = await Future.wait([
      NativeBridge.instance.loadConfigJson(),
      NativeBridge.instance.getTaskbarConnected(),
    ]);
    if (!mounted) return;
    final jsonStr = results[0] as String;
    final connected = results[1] as bool;
    final parsed = GlassTuningConfig.tryParseJson(jsonStr);
    setState(() {
      _config = parsed;
      _taskbarConnected = connected;
    });
    unawaited(NativeBridge.instance.setWindowDarkMode(parsed.isDarkGlass));
    unawaited(_loadStartupStatus());
    unawaited(_refreshConnection());
    unawaited(_loadClashHotkeys());
    unawaited(_loadEverythingStatus());
  }

  Future<void> _loadEverythingStatus() async {
    if (!widget.enableNativeBridge) return;
    final status = await NativeBridge.instance.getEverythingStatus();
    if (!mounted) return;
    setState(() => _everythingStatus = status);
  }

  Future<void> _loadClashHotkeys() async {
    if (!widget.enableNativeBridge || _clashHotkeysLoading) return;
    setState(() => _clashHotkeysLoading = true);
    final info = await NativeBridge.instance.getClashHotkeys();
    if (!mounted) return;
    setState(() {
      _clashHotkeys = info;
      _clashHotkeysLoading = false;
    });
  }

  void _syncDetectedClashHotkeys() {
    if (!_clashHotkeys.hasAnyDetectedHotkey) return;
    _updateConfig(
      _config.copyWith(
        clashHotkeyRule: _clashHotkeys.ruleHotkey.isNotEmpty
            ? _clashHotkeys.ruleHotkey
            : _config.clashHotkeyRule,
        clashHotkeyGlobal: _clashHotkeys.globalHotkey.isNotEmpty
            ? _clashHotkeys.globalHotkey
            : _config.clashHotkeyGlobal,
        clashHotkeyDirect: _clashHotkeys.directHotkey.isNotEmpty
            ? _clashHotkeys.directHotkey
            : _config.clashHotkeyDirect,
        clashHotkeyCycle: _clashHotkeys.cycleHotkey.isNotEmpty
            ? _clashHotkeys.cycleHotkey
            : _config.clashHotkeyCycle,
      ),
      immediate: true,
    );
  }

  Future<void> _loadStartupStatus() async {
    final startup = await NativeBridge.instance.getStartupStatus();
    if (!mounted) return;
    setState(() {
      _launchAtStartup = startup.enabled;
      _startupUseScheduledTask = startup.useScheduledTask;
      _startupRunElevated = startup.runElevated;
      _taskbarElevated = startup.isElevated;
      _taskbarConnected = startup.taskbarRunning;
    });
  }

  Future<void> _updateStartup({
    required bool enabled,
    required bool useScheduledTask,
    required bool runElevated,
  }) async {
    if (_startupBusy) return;
    final effectiveScheduled = enabled && (useScheduledTask || runElevated);
    final effectiveElevated = enabled && effectiveScheduled && runElevated;
    setState(() {
      _launchAtStartup = enabled;
      _startupUseScheduledTask = effectiveScheduled;
      _startupRunElevated = effectiveElevated;
      _startupBusy = true;
    });

    if (!widget.enableNativeBridge) {
      setState(() => _startupBusy = false);
      return;
    }

    final result = await NativeBridge.instance.setStartupSettings(
      enabled: enabled,
      useScheduledTask: effectiveScheduled,
      runElevated: effectiveElevated,
    );
    if (!mounted) return;
    setState(() {
      _launchAtStartup = result.enabled;
      _startupUseScheduledTask = result.useScheduledTask;
      _startupRunElevated = result.runElevated;
      _taskbarElevated = result.isElevated;
      _taskbarConnected = result.taskbarRunning;
      _startupBusy = false;
    });
  }

  Future<void> _relaunchWithElevation(bool elevated) async {
    if (_elevationBusy) return;
    setState(() {
      _elevationBusy = true;
      _elevationFeedback = null;
    });

    if (!widget.enableNativeBridge) {
      setState(() {
        _taskbarElevated = elevated;
        _elevationBusy = false;
      });
      return;
    }

    final res = await NativeBridge.instance.relaunchWithElevation(
      elevated: elevated,
    );
    if (!mounted) return;
    final succeeded =
        res.ok && res.taskbarRunning && res.isElevated == elevated;
    setState(() {
      _taskbarElevated = res.taskbarRunning && res.isElevated;
      _taskbarConnected = res.taskbarRunning;
      _captureBackend = res.captureBackend;
      _screenshotVisible = res.taskbarRunning && res.screenshotVisible;
      _elevationBusy = false;
      if (succeeded) {
        _elevationFeedback = elevated ? '已切换至管理员权限' : '已切换至标准权限';
      } else {
        _elevationFeedback = switch (res.reason) {
          'cancelled' => '已取消授权',
          'processExited' => '重启过程中任务栏异常退出，请查看日志',
          'timeout' => '重启等待超时，请稍候或重试',
          _ => '切换失败，请重试',
        };
      }
    });
  }

  Future<void> _refreshConnection() async {
    if (_elevationBusy) return;
    final status = await NativeBridge.instance.getElevationStatus();
    if (!mounted || _elevationBusy) return;
    final nextElevated = status.taskbarRunning && status.isElevated;
    final nextBackend =
        status.taskbarRunning ? status.captureBackend : 'offline';
    final nextVisible = status.taskbarRunning && status.screenshotVisible;
    if (status.taskbarRunning != _taskbarConnected ||
        nextElevated != _taskbarElevated ||
        nextBackend != _captureBackend ||
        nextVisible != _screenshotVisible) {
      setState(() {
        _taskbarConnected = status.taskbarRunning;
        _taskbarElevated = nextElevated;
        _captureBackend = nextBackend;
        _screenshotVisible = nextVisible;
      });
    }
  }

  Future<void> _retryMagnificationCapture() async {
    if (_retryCaptureBusy || !widget.enableNativeBridge) return;
    setState(() => _retryCaptureBusy = true);
    await NativeBridge.instance.sendTaskbarCommand('retry_mag');
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (!mounted) return;
    await _refreshConnection();
    if (mounted) {
      setState(() => _retryCaptureBusy = false);
    }
  }

  void _updateConfig(GlassTuningConfig next, {bool immediate = false}) {
    final darkChanged = next.isDarkGlass != _config.isDarkGlass;
    setState(() => _config = next);

    if (!widget.enableNativeBridge) return;
    if (darkChanged) {
      NativeBridge.instance.setWindowDarkMode(next.isDarkGlass);
    }

    _saveDebounce?.cancel();
    if (immediate) {
      NativeBridge.instance.saveConfigJson(next.toJsonString());
    } else {
      _saveDebounce = Timer(const Duration(milliseconds: 50), () {
        NativeBridge.instance.saveConfigJson(next.toJsonString());
      });
    }
  }

  void _applyPreset(GlassTuningPreset preset) {
    final next = GlassTuningConfig.fromPreset(preset, base: _config);
    _updateConfig(next, immediate: true);
  }

  void _resetAll() {
    const defaults = GlassTuningConfig();
    _updateConfig(defaults, immediate: true);
  }

  bool _isPresetActive(GlassTuningPreset preset) {
    final p = GlassTuningConfig.fromPreset(preset, base: _config);
    return p.isDarkGlass == _config.isDarkGlass &&
        (p.refractiveIndex - _config.refractiveIndex).abs() < 0.01 &&
        (p.blur - _config.blur).abs() < 0.2 &&
        (p.frostOpacity - _config.frostOpacity).abs() < 0.03;
  }

  void _selectSection(_SettingsSection section) {
    if (_selectedSection == section) return;
    setState(() => _selectedSection = section);
    if (_detailScrollController.hasClients) {
      _detailScrollController.jumpTo(0.0);
    }
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    _statusTimer?.cancel();
    _detailScrollController.dispose();
    _sidebarScrollController.dispose();
    super.dispose();
  }

  Widget _dragRegion({required Widget child}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) {
        if (widget.enableNativeBridge) {
          NativeBridge.instance.startWindowDrag();
        }
      },
      onDoubleTap: () {
        if (widget.enableNativeBridge) {
          NativeBridge.instance.toggleMaximizeWindow();
        }
      },
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = _config.isDarkGlass;
    final brightness = isDark ? Brightness.dark : Brightness.light;
    final fg = isDark ? const Color(0xFFF6F8FC) : const Color(0xFF0D1117);
    final subFg = isDark
        ? const Color(0xFFF6F8FC).withValues(alpha: 0.72)
        : const Color(0xFF0D1117).withValues(alpha: 0.66);

    return LiquidGlassWidgets.wrap(
      adaptiveQuality: false,
      respectSystemAccessibility: false,
      theme: GlassThemeData.ios27(brightness: brightness),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Liquid Glass Bar Settings',
        themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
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
        home: Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            fit: StackFit.expand,
            children: [
              // Minimalist Apple Studio neutral backdrop
              Positioned.fill(
                child: _AmbientGlassBackdrop(isDark: isDark),
              ),

              // Direct-to-surface iPadOS split-view (text stays OUTSIDE any
              // offscreen AdaptiveLiquidGlassLayer RepaintBoundary for crisp rendering)
              Positioned.fill(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildIPadSidebar(isDark, fg, subFg),
                    Expanded(
                      child: _buildDetailPane(isDark, fg, subFg),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildIPadSidebar(bool isDark, Color fg, Color subFg) {
    final sidebarBg = isDark
        ? const Color(0xFF11141B).withValues(alpha: 0.76)
        : const Color(0xFFFAFBFD).withValues(alpha: 0.72);
    final sidebarEdge = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFF0F172A).withValues(alpha: 0.055);
    final pillFill = isDark
        ? Colors.white.withValues(alpha: 0.07)
        : Colors.white.withValues(alpha: 0.62);
    final pillBorder = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.white.withValues(alpha: 0.84);

    return Container(
      width: 242,
      decoration: BoxDecoration(
        color: sidebarBg,
        border: Border(
          right: BorderSide(color: sidebarEdge, width: 0.8),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top draggable iPadOS "设置" title header
          _dragRegion(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 16, 12),
              child: Row(
                children: [
                  Text(
                    '设置',
                    style: TextStyle(
                      color: fg,
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: pillFill,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: pillBorder, width: 0.7),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _taskbarConnected
                                ? const Color(0xFF30D158)
                                : const Color(0xFFFF9F0A),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _taskbarConnected ? '已同步' : '独立',
                          style: TextStyle(
                            color: subFg,
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Scrollable grouped iPadOS index list
          Expanded(
            child: SingleChildScrollView(
              controller: _sidebarScrollController,
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var g = 0; g < _kSidebarGroups.length; g++) ...[
                    if (g > 0) const SizedBox(height: 14),
                    Padding(
                      padding: const EdgeInsets.only(left: 10, bottom: 6),
                      child: Text(
                        _kSidebarGroups[g].header,
                        style: TextStyle(
                          color: subFg.withValues(alpha: 0.85),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                    for (final entry in _kSidebarGroups[g].entries) ...[
                      _SidebarIndexTile(
                        entry: entry,
                        selected: _selectedSection == entry.section,
                        isDark: isDark,
                        fg: fg,
                        onTap: () => _selectSection(entry.section),
                      ),
                      const SizedBox(height: 3),
                    ],
                  ],
                ],
              ),
            ),
          ),

          // Compact bottom Liquid Glass brand strip
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.05)
                    : Colors.white.withValues(alpha: 0.50),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.09)
                      : Colors.white.withValues(alpha: 0.78),
                  width: 0.8,
                ),
              ),
              child: Row(
                children: [
                  const _IPadOsSettingIcon(
                    section: _SettingsSection.appearance,
                    size: 26,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '液态玻璃任务栏',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: fg,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          _config.isDarkGlass
                              ? 'Liquid Glass Bar · 深色'
                              : 'Liquid Glass Bar · 浅色',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: subFg, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDetailPane(bool isDark, Color fg, Color subFg) {
    final active = _activeEntry;
    final List<Widget> sections = switch (_selectedSection) {
      _SettingsSection.appearance => _buildAppearanceSection(isDark, fg, subFg),
      _SettingsSection.optics => _buildOpticsSection(isDark, fg, subFg),
      _SettingsSection.layout => _buildLayoutSection(isDark, fg, subFg),
      _SettingsSection.motion => _buildMotionSection(isDark, fg, subFg),
      _SettingsSection.startMenuSize => _buildStartMenuSizeSection(
        isDark,
        fg,
        subFg,
      ),
      _SettingsSection.desktop => _buildDesktopSection(isDark, fg, subFg),
      _SettingsSection.startup => _buildStartupSection(isDark, fg, subFg),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Seamless frameless top bar (zero divider line) with drag & window controls
        SizedBox(
          height: 50,
          child: Row(
            children: [
              Expanded(
                child: _dragRegion(child: const SizedBox.expand()),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _WindowControlButton(
                      icon: Icons.remove_rounded,
                      isDark: isDark,
                      onTap: () {
                        if (widget.enableNativeBridge) {
                          NativeBridge.instance.minimizeWindow();
                        }
                      },
                    ),
                    const SizedBox(width: 6),
                    _WindowControlButton(
                      icon: Icons.crop_square_rounded,
                      iconSize: 14,
                      isDark: isDark,
                      onTap: () {
                        if (widget.enableNativeBridge) {
                          NativeBridge.instance.toggleMaximizeWindow();
                        }
                      },
                    ),
                    const SizedBox(width: 6),
                    _WindowControlButton(
                      icon: Icons.close_rounded,
                      isDark: isDark,
                      isClose: true,
                      onTap: () {
                        if (widget.enableNativeBridge) {
                          NativeBridge.instance.closeCurrentWindow();
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // Full-width scrollable detail body with scrollbar pinned to far-right edge
        Expanded(
          child: ScrollbarTheme(
            data: ScrollbarThemeData(
              thumbColor: WidgetStateProperty.resolveWith((states) {
                final hovered = states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.dragged);
                return (isDark ? Colors.white : const Color(0xFF0F172A))
                    .withValues(alpha: hovered ? 0.36 : 0.20);
              }),
              trackColor: WidgetStateProperty.all(Colors.transparent),
              trackBorderColor: WidgetStateProperty.all(Colors.transparent),
              radius: const Radius.circular(999),
              thickness: WidgetStateProperty.all(6.0),
              crossAxisMargin: 3.0,
              mainAxisMargin: 8.0,
            ),
            child: Scrollbar(
              controller: _detailScrollController,
              thumbVisibility: true,
              interactive: true,
              child: SingleChildScrollView(
                controller: _detailScrollController,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                padding: const EdgeInsets.fromLTRB(26, 2, 26, 32),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 660),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // iPadOS detail section header hero
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 18),
                          child: Row(
                            children: [
                              _IPadOsSettingIcon(
                                section: active.section,
                                size: 38,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      active.title,
                                      style: TextStyle(
                                        color: fg,
                                        fontSize: 22,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.2,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      active.subtitle,
                                      style: TextStyle(
                                        color: subFg,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        PrismFadeThroughSwitcher(
                          duration: PrismMotion.common,
                          expand: false,
                          alignment: Alignment.topLeft,
                          child: KeyedSubtree(
                            key: ValueKey<_SettingsSection>(_selectedSection),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: sections,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildAppearanceSection(bool isDark, Color fg, Color subFg) {
    return [
      _SectionTitle('快速风格预设', subFg),
      const SizedBox(height: 10),
      LayoutBuilder(
        builder: (context, constraints) {
          final presets = GlassTuningPreset.values;
          if (constraints.maxWidth >= 520) {
            return Row(
              children: [
                for (var i = 0; i < presets.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(
                    child: _PresetGlassCard(
                      preset: presets[i],
                      selected: _isPresetActive(presets[i]),
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      onTap: () => _applyPreset(presets[i]),
                    ),
                  ),
                ],
              ],
            );
          }
          return Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _PresetGlassCard(
                      preset: presets[0],
                      selected: _isPresetActive(presets[0]),
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      onTap: () => _applyPreset(presets[0]),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _PresetGlassCard(
                      preset: presets[1],
                      selected: _isPresetActive(presets[1]),
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      onTap: () => _applyPreset(presets[1]),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _PresetGlassCard(
                      preset: presets[2],
                      selected: _isPresetActive(presets[2]),
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      onTap: () => _applyPreset(presets[2]),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _PresetGlassCard(
                      preset: presets[3],
                      selected: _isPresetActive(presets[3]),
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      onTap: () => _applyPreset(presets[3]),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
      const SizedBox(height: 22),
      _SectionTitle('主题与着色', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SwitchRow(
            title: '深色液态玻璃',
            value: _config.isDarkGlass,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(isDarkGlass: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '着色不透明度',
            value: _config.tintAlpha,
            min: 0.0,
            max: 0.65,
            valueLabel: '${(_config.tintAlpha * 100).round()}%',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(tintAlpha: v)),
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildOpticsSection(bool isDark, Color fg, Color subFg) {
    return [
      _SectionTitle('核心光学', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SliderRow(
            title: '折射率',
            value: _config.refractiveIndex,
            min: 1.00,
            max: 1.55,
            valueLabel: _config.refractiveIndex.toStringAsFixed(2),
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(refractiveIndex: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '背景模糊',
            value: _config.blur,
            min: 0.0,
            max: 10.0,
            valueLabel: _config.blur.toStringAsFixed(1),
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(blur: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '磨砂浓度',
            value: _config.frostOpacity,
            min: 0.0,
            max: 0.85,
            valueLabel: '${(_config.frostOpacity * 100).round()}%',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(
                frostOpacity: v,
                frost: v <= 0.01 ? 0.0 : (v * 24.0).clamp(2.0, 20.0),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _SectionTitle('质感微调', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SliderRow(
            title: '玻璃厚度',
            value: _config.thickness,
            min: 8.0,
            max: 56.0,
            valueLabel: '${_config.thickness.round()} px',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(thickness: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '色散棱镜',
            value: _config.chromaticAberration,
            min: 0.0,
            max: 0.60,
            valueLabel: _config.chromaticAberration.toStringAsFixed(2),
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) =>
                _updateConfig(_config.copyWith(chromaticAberration: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '镜面高光',
            value: _config.lightIntensity,
            min: 0.0,
            max: 0.80,
            valueLabel: '${(_config.lightIntensity * 100).round()}%',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(lightIntensity: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '色彩饱和度',
            value: _config.saturation,
            min: 0.80,
            max: 1.80,
            valueLabel: '${(_config.saturation * 100).round()}%',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(saturation: v)),
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildLayoutSection(bool isDark, Color fg, Color subFg) {
    return [
      _SectionTitle('胶囊尺寸', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SwitchRow(
            title: '最大化或分屏时自动平铺',
            subtitle: '自动平铺至底部原任务栏空隙，避免遮挡窗口内容',
            value: _config.dockOnMaximize,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(dockOnMaximize: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '显示桌面按钮',
            subtitle: '在任务栏最右侧显示一键最小化或恢复所有窗口的按钮',
            value: _config.showDesktopButton,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(showDesktopButton: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '锁定任务栏',
            subtitle: '防止误触拖动 Dock 栏',
            value: _config.lockTaskbar,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(lockTaskbar: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '自适应屏幕宽度',
            value: _config.autoWidth,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) =>
                _updateConfig(_config.copyWith(autoWidth: v), immediate: true),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '胶囊宽度',
            subtitle: _config.autoWidth ? '自适应已开启' : null,
            value: _config.capsuleWidth,
            min: 680.0,
            max: 2000.0,
            valueLabel: '${_config.capsuleWidth.round()} px',
            enabled: !_config.autoWidth,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(capsuleWidth: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '胶囊高度',
            value: _config.capsuleHeight,
            min: 48.0,
            max: 74.0,
            valueLabel: '${_config.capsuleHeight.round()} px',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(capsuleHeight: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '圆角半径',
            value: _config.cornerRadius,
            min: 12.0,
            max: 32.0,
            valueLabel: '${_config.cornerRadius.round()} px',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(cornerRadius: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '底部悬浮间距',
            value: _config.bottomMargin,
            min: 4.0,
            max: 36.0,
            valueLabel: '${_config.bottomMargin.round()} px',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(bottomMargin: v)),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _SectionTitle('图标排版', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SliderRow(
            title: '图标大小',
            value: _config.iconSize,
            min: 18.0,
            max: 32.0,
            valueLabel: '${_config.iconSize.round()} px',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(iconSize: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '图标间距',
            value: _config.iconSpacing,
            min: 0.0,
            max: 24.0,
            valueLabel: '${_config.iconSpacing.round()} px',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(iconSpacing: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '呼出菜单大小',
            value: _config.popupScale,
            min: 0.75,
            max: 1.25,
            valueLabel: '${(_config.popupScale * 100).round()}%',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(_config.copyWith(popupScale: v)),
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildStartMenuSizeSection(bool isDark, Color fg, Color subFg) {
    final spec = StartMenuLayoutSpec.of(_config.startMenuSize);
    return [
      _SectionTitle('尺寸档位', subFg),
      const SizedBox(height: 10),
      LayoutBuilder(
        builder: (context, constraints) {
          final sizes = StartMenuSize.values;
          Widget card(int index) => _StartMenuSizeCard(
            spec: StartMenuLayoutSpec.of(sizes[index]),
            selected: _config.startMenuSize == sizes[index],
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onTap: () => _updateConfig(
              _config.copyWith(startMenuSize: sizes[index]),
              immediate: true,
            ),
          );
          if (constraints.maxWidth >= 520) {
            return Row(
              children: [
                for (var i = 0; i < sizes.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(child: card(i)),
                ],
              ],
            );
          }
          return Column(
            children: [
              Row(
                children: [
                  Expanded(child: card(0)),
                  const SizedBox(width: 10),
                  Expanded(child: card(1)),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: card(2)),
                  const SizedBox(width: 10),
                  Expanded(child: card(3)),
                ],
              ),
            ],
          );
        },
      ),
      const SizedBox(height: 22),
      _SectionTitle('当前规格', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SpecRow(
            title: '面板尺寸',
            value: '${spec.width.round()} × ${spec.height.round()} px',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
          ),
          _CardDivider(isDark: isDark),
          _SpecRow(
            title: '圆角',
            value: '${spec.radius.round()} px',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
          ),
          _CardDivider(isDark: isDark),
          _SpecRow(
            title: '图标与网格',
            value: '图标 ×${spec.scale.toStringAsFixed(2)} · ${spec.columns} 列',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
          ),
          _CardDivider(isDark: isDark),
          _SpecRow(
            title: '文件夹与索引',
            value: '文件夹 ${spec.folderColumns} 列 · 字母索引 ${spec.letterColumns} 列',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildMotionSection(bool isDark, Color fg, Color subFg) {
    return [
      _SectionTitle('液态透镜', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SliderRow(
            title: '悬停放大倍率',
            value: _config.hoverMagnification,
            min: 1.00,
            max: 1.35,
            valueLabel: '${_config.hoverMagnification.toStringAsFixed(2)}×',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) =>
                _updateConfig(_config.copyWith(hoverMagnification: v)),
          ),
          _CardDivider(isDark: isDark),
          _SliderRow(
            title: '透镜捏合强度',
            value: _config.lensPinchStrength,
            min: 0.0,
            max: 1.0,
            valueLabel: '${(_config.lensPinchStrength * 100).round()}%',
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) =>
                _updateConfig(_config.copyWith(lensPinchStrength: v)),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '果冻弹性形变',
            value: _config.enableJellyPhysics,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(enableJellyPhysics: v),
              immediate: true,
            ),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _SectionTitle('交互反馈', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SwitchRow(
            title: '图标悬停提示标签',
            value: _config.enableHoverTooltip,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(enableHoverTooltip: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '弹出菜单圆角果冻动画',
            subtitle: '从锚点展开并回弹圆角',
            value: _config.enablePopupJellyAnimation,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(enablePopupJellyAnimation: v),
              immediate: true,
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildDesktopSection(bool isDark, Color fg, Color subFg) {
    return [
      _SectionTitle('Everything 搜索', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SwitchRow(
            title: 'Everything 快捷搜索',
            subtitle: !widget.enableNativeBridge
                ? null
                : (_everythingStatus.running
                    ? 'Everything 运行中'
                    : (_everythingStatus.installed
                        ? '已安装，未运行'
                        : '未检测到 Everything')),
            value: _config.enableEverythingSearch,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(enableEverythingSearch: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '接管 Win+S 快捷键',
            subtitle: '全屏应用时自动让行',
            value: _config.interceptWinS,
            enabled: _config.enableEverythingSearch,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(interceptWinS: v),
              immediate: true,
            ),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _SectionTitle('代理客户端快捷键控制', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SwitchRow(
            title: '代理模式快捷切换',
            value: _config.enableClashHotkeyControl,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(enableClashHotkeyControl: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _HotkeyCaptureRow(
            title: '规则模式快捷键',
            value: _config.clashHotkeyRule,
            detectedFallback: _clashHotkeys.ruleHotkey,
            enabled: _config.enableClashHotkeyControl,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(clashHotkeyRule: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _HotkeyCaptureRow(
            title: '全局模式快捷键',
            value: _config.clashHotkeyGlobal,
            detectedFallback: _clashHotkeys.globalHotkey,
            enabled: _config.enableClashHotkeyControl,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(clashHotkeyGlobal: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _HotkeyCaptureRow(
            title: '直连模式快捷键',
            value: _config.clashHotkeyDirect,
            detectedFallback: _clashHotkeys.directHotkey,
            enabled: _config.enableClashHotkeyControl,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(clashHotkeyDirect: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _HotkeyCaptureRow(
            title: '切换模式循环快捷键 (FlClash)',
            value: _config.clashHotkeyCycle,
            detectedFallback: _clashHotkeys.cycleHotkey,
            enabled: _config.enableClashHotkeyControl,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(clashHotkeyCycle: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _ClashHotkeyStatusFooter(
            enabled: _config.enableClashHotkeyControl,
            status: _clashHotkeys,
            loading: _clashHotkeysLoading,
            nativeBridgeEnabled: widget.enableNativeBridge,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onRefresh: _loadClashHotkeys,
            onSyncDetected: _syncDetectedClashHotkeys,
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildStartupSection(bool isDark, Color fg, Color subFg) {
    final bool taskbarOffline =
        widget.enableNativeBridge && !_taskbarConnected && !_elevationBusy;
    final Color statusColor = taskbarOffline
        ? subFg
        : (_taskbarElevated
            ? const Color(0xFF34C759)
            : const Color(0xFFFF9F0A));
    final bool captureOk =
        !taskbarOffline && _captureBackend == 'magnification' && _screenshotVisible;
    final Color captureColor = taskbarOffline
        ? subFg
        : (captureOk ? const Color(0xFF34C759) : const Color(0xFFFF9F0A));
    return [
      _SectionTitle('运行权限', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: statusColor.withValues(
                          alpha: isDark ? 0.18 : 0.12,
                        ),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(
                        taskbarOffline
                            ? Icons.power_off_rounded
                            : (_taskbarElevated
                                ? Icons.verified_user_rounded
                                : Icons.shield_outlined),
                        size: 18,
                        color: statusColor,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            taskbarOffline
                                ? '任务栏未运行'
                                : (_taskbarElevated ? '管理员权限' : '标准权限'),
                            style: TextStyle(
                              color: fg,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            taskbarOffline
                                ? '启动任务栏后可切换'
                                : (_taskbarElevated
                                    ? '支持操控高权限窗口，子应用自动降权'
                                    : '提权后可操控高权限窗口'),
                            style: TextStyle(
                              color: subFg,
                              fontSize: 11.5,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(
                          alpha: isDark ? 0.20 : 0.14,
                        ),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: statusColor.withValues(alpha: 0.42),
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        taskbarOffline
                            ? '未运行'
                            : (_taskbarElevated ? '管理员' : '标准'),
                        style: TextStyle(
                          color: statusColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _GlassActionButton(
                        icon: _elevationBusy
                            ? Icons.hourglass_top_rounded
                            : (_taskbarElevated
                                ? Icons.person_outline_rounded
                                : Icons.admin_panel_settings_rounded),
                        label: _elevationBusy
                            ? '正在重启…'
                            : (_taskbarElevated
                                ? '切换为标准权限'
                                : '以管理员身份重启'),
                        isDark: isDark,
                        fg: _taskbarElevated ? fg : const Color(0xFF0A84FF),
                        onTap: () {
                          if (!_elevationBusy) {
                            _relaunchWithElevation(!_taskbarElevated);
                          }
                        },
                      ),
                    ),
                  ],
                ),
                if (_elevationFeedback != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _elevationFeedback!,
                    style: TextStyle(
                      color: subFg,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _SectionTitle('截屏兼容', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: captureColor.withValues(
                          alpha: isDark ? 0.18 : 0.12,
                        ),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(
                        taskbarOffline
                            ? Icons.screenshot_monitor_rounded
                            : (captureOk
                                ? Icons.screenshot_monitor_rounded
                                : Icons.visibility_off_rounded),
                        size: 18,
                        color: captureColor,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            taskbarOffline
                                ? '任务栏未运行'
                                : (captureOk ? '截图可见' : '截图不可见'),
                            style: TextStyle(
                              color: fg,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            taskbarOffline
                                ? '启动后自动检测'
                                : (captureOk
                                    ? 'Magnification'
                                    : 'GDI 兼容模式'),
                            style: TextStyle(
                              color: subFg,
                              fontSize: 11.5,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: captureColor.withValues(
                          alpha: isDark ? 0.20 : 0.14,
                        ),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: captureColor.withValues(alpha: 0.42),
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        taskbarOffline
                            ? '未运行'
                            : (captureOk ? '正常' : '已降级'),
                        style: TextStyle(
                          color: captureColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                if (!taskbarOffline && !captureOk) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _GlassActionButton(
                          icon: _retryCaptureBusy
                              ? Icons.hourglass_top_rounded
                              : Icons.refresh_rounded,
                          label: _retryCaptureBusy ? '正在检测…' : '重新检测',
                          isDark: isDark,
                          fg: const Color(0xFF0A84FF),
                          onTap: () {
                            if (!_retryCaptureBusy) {
                              _retryMagnificationCapture();
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _SectionTitle('开机启动', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SwitchRow(
            title: '开机自动启动',
            subtitle: _launchAtStartup
                ? (_startupUseScheduledTask
                    ? (_startupRunElevated ? '计划任务 · 管理员' : '计划任务')
                    : '注册表')
                : null,
            value: _launchAtStartup,
            enabled: !_startupBusy,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateStartup(
              enabled: v,
              useScheduledTask: v ? _startupUseScheduledTask : false,
              runElevated: v ? _startupRunElevated : false,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '使用计划任务启动',
            subtitle: '登录后更早加载',
            value: _startupUseScheduledTask,
            enabled: _launchAtStartup && !_startupBusy,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateStartup(
              enabled: true,
              useScheduledTask: v,
              runElevated: v ? _startupRunElevated : false,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '以管理员权限静默自启',
            subtitle: '免 UAC，自动启用计划任务',
            value: _startupRunElevated,
            enabled: !_startupBusy,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateStartup(
              enabled: v ? true : _launchAtStartup,
              useScheduledTask: v ? true : _startupUseScheduledTask,
              runElevated: v,
            ),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _SectionTitle('操作', subFg),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: _GlassActionButton(
              icon: Icons.center_focus_strong_rounded,
              label: '重新居中',
              isDark: isDark,
              fg: fg,
              onTap: () {
                if (widget.enableNativeBridge) {
                  NativeBridge.instance.sendTaskbarCommand('recenter');
                }
              },
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _GlassActionButton(
              icon: Icons.restart_alt_rounded,
              label: '恢复默认',
              isDark: isDark,
              fg: fg,
              onTap: _resetAll,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _GlassActionButton(
              icon: Icons.power_settings_new_rounded,
              label: '退出任务栏',
              isDark: isDark,
              fg: const Color(0xFFFF453A),
              destructive: true,
              onTap: () {
                if (widget.enableNativeBridge) {
                  NativeBridge.instance.sendTaskbarCommand('quit');
                }
              },
            ),
          ),
        ],
      ),
    ];
  }
}

class _SidebarIndexTile extends StatefulWidget {
  const _SidebarIndexTile({
    required this.entry,
    required this.selected,
    required this.isDark,
    required this.fg,
    required this.onTap,
  });

  final _SidebarEntry entry;
  final bool selected;
  final bool isDark;
  final Color fg;
  final VoidCallback onTap;

  @override
  State<_SidebarIndexTile> createState() => _SidebarIndexTileState();
}

class _SidebarIndexTileState extends State<_SidebarIndexTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bgColor = widget.selected
        ? const Color(0xFF0A84FF)
        : (_hovered
            ? (widget.isDark
                ? Colors.white.withValues(alpha: 0.08)
                : const Color(0xFF0F172A).withValues(alpha: 0.06))
            : Colors.transparent);
    final labelColor = widget.selected ? Colors.white : widget.fg;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: PrismMotion.decelerate,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(11),
            boxShadow: widget.selected
                ? [
                    BoxShadow(
                      color: const Color(0xFF0A84FF).withValues(alpha: 0.28),
                      blurRadius: 12,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: Row(
            children: [
              _IPadOsSettingIcon(
                section: widget.entry.section,
                size: 27,
                invertForSelected: widget.selected,
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  widget.entry.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: labelColor,
                    fontSize: 13.5,
                    fontWeight:
                        widget.selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Custom-painted iPadOS-style squircle settings icon with vibrant gradient
/// backing and crisp custom vector artwork.
class _IPadOsSettingIcon extends StatelessWidget {
  const _IPadOsSettingIcon({
    required this.section,
    this.size = 28.0,
    this.invertForSelected = false,
  });

  final _SettingsSection section;
  final double size;
  final bool invertForSelected;

  List<Color> _gradientColors() {
    if (invertForSelected) {
      return [
        Colors.white.withValues(alpha: 0.24),
        Colors.white.withValues(alpha: 0.14),
      ];
    }
    return switch (section) {
      _SettingsSection.appearance => const [
          Color(0xFF38BDF8),
          Color(0xFF007AFF),
        ],
      _SettingsSection.optics => const [
          Color(0xFFA855F7),
          Color(0xFF6366F1),
        ],
      _SettingsSection.layout => const [
          Color(0xFF2DD4BF),
          Color(0xFF059669),
        ],
      _SettingsSection.motion => const [
          Color(0xFFFBBF24),
          Color(0xFFF97316),
        ],
      _SettingsSection.startMenuSize => const [
          Color(0xFF818CF8),
          Color(0xFF4F46E5),
        ],
      _SettingsSection.desktop => const [
          Color(0xFF60A5FA),
          Color(0xFF2563EB),
        ],
      _SettingsSection.startup => const [
          Color(0xFF4ADE80),
          Color(0xFF16A34A),
        ],
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = _gradientColors();
    final radius = size * 0.27;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: Colors.white.withValues(alpha: invertForSelected ? 0.34 : 0.24),
          width: 0.7,
        ),
      ),
      child: CustomPaint(
        painter: _IPadOsGlyphPainter(section: section),
      ),
    );
  }
}

class _IPadOsGlyphPainter extends CustomPainter {
  const _IPadOsGlyphPainter({required this.section});

  final _SettingsSection section;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final strokeW = (s * 0.075).clamp(1.3, 2.2);
    final fill = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    final softFill = Paint()
      ..color = Colors.white.withValues(alpha: 0.40)
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeW
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (section) {
      case _SettingsSection.appearance:
        // Liquid glass droplet with inner specular crescent
        final drop = Path()
          ..moveTo(s * 0.50, s * 0.17)
          ..cubicTo(s * 0.68, s * 0.40, s * 0.76, s * 0.52, s * 0.76, s * 0.62)
          ..arcToPoint(
            Offset(s * 0.24, s * 0.62),
            radius: Radius.circular(s * 0.26),
            clockwise: true,
          )
          ..cubicTo(s * 0.24, s * 0.52, s * 0.32, s * 0.40, s * 0.50, s * 0.17)
          ..close();
        canvas.drawPath(drop, softFill);
        canvas.drawPath(drop, stroke);
        final glint = Path()
          ..moveTo(s * 0.38, s * 0.62)
          ..quadraticBezierTo(s * 0.40, s * 0.72, s * 0.49, s * 0.74);
        canvas.drawPath(glint, stroke);

      case _SettingsSection.optics:
        // Overlapping dual refractive lens circles + prism beam
        canvas.drawCircle(Offset(s * 0.41, s * 0.52), s * 0.21, softFill);
        canvas.drawCircle(Offset(s * 0.41, s * 0.52), s * 0.21, stroke);
        canvas.drawCircle(Offset(s * 0.59, s * 0.48), s * 0.21, stroke);
        canvas.drawCircle(Offset(s * 0.50, s * 0.50), s * 0.055, fill);

      case _SettingsSection.layout:
        // Floating dock capsule + 3 mini app tiles
        final dock = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.14, s * 0.35, s * 0.72, s * 0.32),
          Radius.circular(s * 0.14),
        );
        canvas.drawRRect(dock, softFill);
        canvas.drawRRect(dock, stroke);
        for (var i = 0; i < 3; i++) {
          final tile = RRect.fromRectAndRadius(
            Rect.fromLTWH(
              s * (0.24 + i * 0.20),
              s * 0.44,
              s * 0.12,
              s * 0.14,
            ),
            Radius.circular(s * 0.035),
          );
          canvas.drawRRect(tile, fill);
        }

      case _SettingsSection.motion:
        // Elastic kinetic lens wave + focal sparkle
        canvas.drawCircle(Offset(s * 0.46, s * 0.54), s * 0.14, fill);
        canvas.drawArc(
          Rect.fromCircle(center: Offset(s * 0.46, s * 0.54), radius: s * 0.26),
          -math.pi * 0.72,
          math.pi * 0.85,
          false,
          stroke,
        );
        canvas.drawArc(
          Rect.fromCircle(center: Offset(s * 0.46, s * 0.54), radius: s * 0.35),
          -math.pi * 0.55,
          math.pi * 0.60,
          false,
          stroke,
        );

      case _SettingsSection.startMenuSize:
        // Start menu layout grid with a highlighted size-preset frame
        final frame = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.18, s * 0.18, s * 0.64, s * 0.64),
          Radius.circular(s * 0.13),
        );
        canvas.drawRRect(frame, softFill);
        canvas.drawRRect(frame, stroke);
        for (var r = 0; r < 2; r++) {
          for (var c = 0; c < 2; c++) {
            final tile = RRect.fromRectAndRadius(
              Rect.fromLTWH(
                s * (0.29 + c * 0.24),
                s * (0.29 + r * 0.24),
                s * 0.15,
                s * 0.15,
              ),
              Radius.circular(s * 0.045),
            );
            canvas.drawRRect(tile, r == 0 && c == 0 ? fill : stroke);
          }
        }

      case _SettingsSection.desktop:
        // Layered floating desktop window cards
        final back = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.26, s * 0.20, s * 0.54, s * 0.40),
          Radius.circular(s * 0.09),
        );
        final front = RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.18, s * 0.38, s * 0.54, s * 0.40),
          Radius.circular(s * 0.09),
        );
        canvas.drawRRect(back, stroke);
        canvas.drawRRect(front, softFill);
        canvas.drawRRect(front, stroke);
        canvas.drawLine(
          Offset(s * 0.28, s * 0.50),
          Offset(s * 0.60, s * 0.50),
          stroke,
        );

      case _SettingsSection.startup:
        // Power-launch ring + crisp upward bolt/arrow
        canvas.drawArc(
          Rect.fromCircle(center: Offset(s * 0.50, s * 0.54), radius: s * 0.26),
          -math.pi * 0.25,
          math.pi * 1.50,
          false,
          stroke,
        );
        canvas.drawLine(
          Offset(s * 0.50, s * 0.22),
          Offset(s * 0.50, s * 0.54),
          stroke,
        );
        final tip = Path()
          ..moveTo(s * 0.40, s * 0.33)
          ..lineTo(s * 0.50, s * 0.21)
          ..lineTo(s * 0.60, s * 0.33);
        canvas.drawPath(tip, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _IPadOsGlyphPainter oldDelegate) =>
      oldDelegate.section != section;
}

class _AmbientGlassBackdrop extends StatelessWidget {
  const _AmbientGlassBackdrop({required this.isDark});

  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _AmbientBackdropPainter(isDark: isDark),
    );
  }
}

class _AmbientBackdropPainter extends CustomPainter {
  const _AmbientBackdropPainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // Minimalist Apple Studio neutral gradient — calm, architectural, zero
    // noisy color spots so frosted iPadOS cards & squircle icons stay crisp.
    final baseGradient = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      stops: const [0.0, 0.52, 1.0],
      colors: isDark
          ? const [Color(0xFF0C0E14), Color(0xFF11151F), Color(0xFF0B0E15)]
          : const [Color(0xFFF6F8FB), Color(0xFFEEF1F6), Color(0xFFF4F6FA)],
    );
    canvas.drawRect(rect, Paint()..shader = baseGradient.createShader(rect));

    void drawSheen(Offset centerFrac, double radiusFrac, Color color) {
      final c = Offset(size.width * centerFrac.dx, size.height * centerFrac.dy);
      final r = size.longestSide * radiusFrac;
      final orbRect = Rect.fromCircle(center: c, radius: r);
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [color, color.withValues(alpha: 0.0)],
        ).createShader(orbRect);
      canvas.drawCircle(c, r, paint);
    }

    if (isDark) {
      drawSheen(const Offset(0.18, 0.08), 0.55, const Color(0x1E64748B));
      drawSheen(const Offset(0.86, 0.92), 0.50, const Color(0x16475569));
    } else {
      drawSheen(const Offset(0.16, 0.06), 0.58, const Color(0x38FFFFFF));
      drawSheen(const Offset(0.84, 0.92), 0.52, const Color(0x1694A3B8));
    }
  }

  @override
  bool shouldRepaint(covariant _AmbientBackdropPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text, this.color);

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 12.2,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.35,
        ),
      ),
    );
  }
}

class _GlassSurfaceCard extends StatelessWidget {
  const _GlassSurfaceCard({
    required this.isDark,
    required this.children,
  });

  final bool isDark;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF141B2B).withValues(alpha: 0.62)
            : Colors.white.withValues(alpha: 0.68),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.11)
              : Colors.white.withValues(alpha: 0.88),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.22 : 0.045),
            blurRadius: 18,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}

class _CardDivider extends StatelessWidget {
  const _CardDivider({required this.isDark});

  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 1,
      thickness: 0.75,
      indent: 18,
      endIndent: 18,
      color: isDark
          ? Colors.white.withValues(alpha: 0.08)
          : const Color(0xFF0F172A).withValues(alpha: 0.065),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.title,
    required this.value,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onChanged,
    this.subtitle,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final hasSubtitle = subtitle != null && subtitle!.isNotEmpty;
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 18,
          vertical: hasSubtitle ? 12 : 11,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: fg,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (hasSubtitle) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: TextStyle(color: subFg, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 14),
            GlassSwitch(
              value: value,
              onChanged: enabled ? onChanged : null,
              width: 54,
              height: 28,
              activeColor: const Color(0xFF0A84FF),
              inactiveColor: isDark
                  ? Colors.white.withValues(alpha: 0.16)
                  : const Color(0xFF0F172A).withValues(alpha: 0.14),
              useOwnLayer: true,
              quality: GlassQuality.standard,
            ),
          ],
        ),
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.valueLabel,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onChanged,
    this.subtitle,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final double value;
  final double min;
  final double max;
  final String valueLabel;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final ValueChanged<double> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final hasSubtitle = subtitle != null && subtitle!.isNotEmpty;
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Padding(
        padding: EdgeInsets.fromLTRB(18, hasSubtitle ? 12 : 11, 18, 7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: fg,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (hasSubtitle) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          style: TextStyle(color: subFg, fontSize: 12),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : const Color(0xFF0F172A).withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    valueLabel,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            GlassSlider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              trackHeight: 5.5,
              thumbRadius: 10.5,
              activeColor: const Color(0xFF0A84FF),
              inactiveColor: isDark
                  ? Colors.white.withValues(alpha: 0.14)
                  : const Color(0xFF0F172A).withValues(alpha: 0.12),
              useOwnLayer: true,
              quality: GlassQuality.standard,
              onChanged: enabled ? onChanged : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _SpecRow extends StatelessWidget {
  const _SpecRow({
    required this.title,
    required this.value,
    required this.isDark,
    required this.fg,
    required this.subFg,
  });

  final String title;
  final String value;
  final bool isDark;
  final Color fg;
  final Color subFg;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                color: fg,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Text(
            value,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: subFg,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _StartMenuSizeCard extends StatefulWidget {
  const _StartMenuSizeCard({
    required this.spec,
    required this.selected,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onTap,
  });

  final StartMenuLayoutSpec spec;
  final bool selected;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final VoidCallback onTap;

  @override
  State<_StartMenuSizeCard> createState() => _StartMenuSizeCardState();
}

class _StartMenuSizeCardState extends State<_StartMenuSizeCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF0A84FF);
    final selected = widget.selected;
    final borderColor = selected
        ? accent
        : (widget.isDark
              ? Colors.white.withValues(alpha: _hovered ? 0.24 : 0.12)
              : Colors.white.withValues(alpha: _hovered ? 0.96 : 0.80));
    final fillColor = widget.isDark
        ? const Color(0xFF141B2B).withValues(alpha: _hovered ? 0.74 : 0.60)
        : Colors.white.withValues(alpha: _hovered ? 0.84 : 0.68);
    final dotSize = (2.2 + (widget.spec.scale - 1.0) * 2.6).clamp(2.2, 3.8);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: PrismMotion.emphasizedDecelerate,
          height: 102,
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: fillColor,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: borderColor, width: selected ? 1.8 : 1.0),
            boxShadow: [
              BoxShadow(
                color: selected
                    ? accent.withValues(alpha: 0.18)
                    : Colors.black.withValues(
                        alpha: widget.isDark ? 0.20 : 0.04,
                      ),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 24,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: widget.isDark
                          ? Colors.white.withValues(
                              alpha: selected ? 0.10 : 0.06,
                            )
                          : Colors.white.withValues(
                              alpha: selected ? 0.72 : 0.50,
                            ),
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: selected
                            ? accent.withValues(alpha: 0.55)
                            : widget.subFg.withValues(alpha: 0.28),
                        width: 0.9,
                      ),
                    ),
                    child: Column(
                      children: [
                        for (var r = 0; r < 2; r++)
                          Expanded(
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                              children: [
                                for (var c = 0; c < widget.spec.columns; c++)
                                  Container(
                                    width: dotSize,
                                    height: dotSize,
                                    decoration: BoxDecoration(
                                      color: selected
                                          ? accent
                                          : widget.subFg.withValues(
                                              alpha: 0.62,
                                            ),
                                      borderRadius: BorderRadius.circular(1),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (selected)
                    const Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: accent,
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                widget.spec.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: widget.fg,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: Text(
                  '${widget.spec.width.round()} × ${widget.spec.height.round()} · ${widget.spec.columns} 列',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: widget.subFg,
                    fontSize: 12,
                    height: 1.32,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PresetGlassCard extends StatefulWidget {
  const _PresetGlassCard({
    required this.preset,
    required this.selected,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onTap,
  });

  final GlassTuningPreset preset;
  final bool selected;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final VoidCallback onTap;

  @override
  State<_PresetGlassCard> createState() => _PresetGlassCardState();
}

class _PresetGlassCardState extends State<_PresetGlassCard> {
  bool _hovered = false;

  List<Color> _swatchColors(GlassTuningPreset preset) {
    return switch (preset) {
      GlassTuningPreset.crystal => const [Color(0xFF7DD3FC), Color(0xFFE0F2FE)],
      GlassTuningPreset.ios27 => const [Color(0xFF60A5FA), Color(0xFFDDD6FE)],
      GlassTuningPreset.frosted => const [Color(0xFFE2E8F0), Color(0xFFF8FAFC)],
      GlassTuningPreset.obsidian => const [Color(0xFF1E293B), Color(0xFF312E81)],
    };
  }

  @override
  Widget build(BuildContext context) {
    final borderColor = widget.selected
        ? const Color(0xFF0A84FF)
        : (widget.isDark
            ? Colors.white.withValues(alpha: _hovered ? 0.24 : 0.12)
            : Colors.white.withValues(alpha: _hovered ? 0.96 : 0.80));
    final fillColor = widget.isDark
        ? const Color(0xFF141B2B).withValues(alpha: _hovered ? 0.74 : 0.60)
        : Colors.white.withValues(alpha: _hovered ? 0.84 : 0.68);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: PrismMotion.emphasizedDecelerate,
          height: 102,
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: fillColor,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: borderColor,
              width: widget.selected ? 1.8 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: widget.selected
                    ? const Color(0xFF0A84FF).withValues(alpha: 0.18)
                    : Colors.black
                        .withValues(alpha: widget.isDark ? 0.20 : 0.04),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: _swatchColors(widget.preset),
                      ),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.7),
                        width: 1.2,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (widget.selected)
                    const Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: Color(0xFF0A84FF),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                widget.preset.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: widget.fg,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: Text(
                  widget.preset.subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: widget.subFg,
                    fontSize: 12,
                    height: 1.32,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GlassActionButton extends StatelessWidget {
  const _GlassActionButton({
    required this.icon,
    required this.label,
    required this.isDark,
    required this.fg,
    required this.onTap,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final bool isDark;
  final Color fg;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    return GlassButton.custom(
      onTap: onTap,
      height: 44,
      shape: const LiquidRoundedSuperellipse(borderRadius: 16),
      useOwnLayer: true,
      quality: GlassQuality.standard,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: destructive
              ? const Color(0xFFFF453A).withValues(alpha: isDark ? 0.16 : 0.10)
              : (isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : Colors.white.withValues(alpha: 0.62)),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: destructive
                ? const Color(0xFFFF453A).withValues(alpha: 0.34)
                : (isDark
                    ? Colors.white.withValues(alpha: 0.12)
                    : Colors.white.withValues(alpha: 0.86)),
            width: 0.9,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WindowControlButton extends StatefulWidget {
  const _WindowControlButton({
    required this.icon,
    required this.isDark,
    required this.onTap,
    this.isClose = false,
    this.iconSize = 16.0,
  });

  final IconData icon;
  final bool isDark;
  final VoidCallback onTap;
  final bool isClose;
  final double iconSize;

  @override
  State<_WindowControlButton> createState() => _WindowControlButtonState();
}

class _WindowControlButtonState extends State<_WindowControlButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = _hovered
        ? (widget.isClose
            ? const Color(0xFFFF453A)
            : (widget.isDark
                ? Colors.white.withValues(alpha: 0.14)
                : const Color(0xFF0F172A).withValues(alpha: 0.08)))
        : (widget.isDark
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.white.withValues(alpha: 0.45));
    final fg = _hovered && widget.isClose
        ? Colors.white
        : (widget.isDark ? Colors.white : const Color(0xFF1F2329))
            .withValues(alpha: 0.85);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(widget.icon, size: widget.iconSize, color: fg),
        ),
      ),
    );
  }
}

class _HotkeyCaptureRow extends StatefulWidget {
  const _HotkeyCaptureRow({
    required this.title,
    required this.value,
    required this.detectedFallback,
    required this.enabled,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onChanged,
  });

  final String title;
  final String value;
  final String detectedFallback;
  final bool enabled;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final ValueChanged<String> onChanged;

  @override
  State<_HotkeyCaptureRow> createState() => _HotkeyCaptureRowState();
}

class _HotkeyCaptureRowState extends State<_HotkeyCaptureRow> {
  final FocusNode _focusNode = FocusNode();
  bool _recording = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(() {
      if (!_focusNode.hasFocus && _recording && mounted) {
        setState(() => _recording = false);
      }
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  static bool _isModifierKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight ||
        key == LogicalKeyboardKey.control ||
        key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight ||
        key == LogicalKeyboardKey.alt ||
        key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight ||
        key == LogicalKeyboardKey.shift ||
        key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight ||
        key == LogicalKeyboardKey.meta;
  }

  static String? _logicalKeyToToken(LogicalKeyboardKey key) {
    final id = key.keyId;
    if (id >= LogicalKeyboardKey.keyA.keyId &&
        id <= LogicalKeyboardKey.keyZ.keyId) {
      return String.fromCharCode(65 + (id - LogicalKeyboardKey.keyA.keyId));
    }
    if (id >= LogicalKeyboardKey.digit0.keyId &&
        id <= LogicalKeyboardKey.digit9.keyId) {
      return String.fromCharCode(48 + (id - LogicalKeyboardKey.digit0.keyId));
    }
    if (id >= LogicalKeyboardKey.numpad0.keyId &&
        id <= LogicalKeyboardKey.numpad9.keyId) {
      return 'Numpad${id - LogicalKeyboardKey.numpad0.keyId}';
    }
    if (id >= LogicalKeyboardKey.f1.keyId &&
        id <= LogicalKeyboardKey.f24.keyId) {
      return 'F${1 + (id - LogicalKeyboardKey.f1.keyId)}';
    }
    if (key == LogicalKeyboardKey.space) return 'Space';
    if (key == LogicalKeyboardKey.tab) return 'Tab';
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      return 'Enter';
    }
    if (key == LogicalKeyboardKey.insert) return 'Insert';
    if (key == LogicalKeyboardKey.home) return 'Home';
    if (key == LogicalKeyboardKey.end) return 'End';
    if (key == LogicalKeyboardKey.pageUp) return 'PageUp';
    if (key == LogicalKeyboardKey.pageDown) return 'PageDown';
    if (key == LogicalKeyboardKey.arrowUp) return 'Up';
    if (key == LogicalKeyboardKey.arrowDown) return 'Down';
    if (key == LogicalKeyboardKey.arrowLeft) return 'Left';
    if (key == LogicalKeyboardKey.arrowRight) return 'Right';
    if (key == LogicalKeyboardKey.comma) return ',';
    if (key == LogicalKeyboardKey.period) return '.';
    if (key == LogicalKeyboardKey.slash) return '/';
    if (key == LogicalKeyboardKey.backslash) return r'\';
    if (key == LogicalKeyboardKey.semicolon) return ';';
    if (key == LogicalKeyboardKey.quoteSingle) return "'";
    if (key == LogicalKeyboardKey.bracketLeft) return '[';
    if (key == LogicalKeyboardKey.bracketRight) return ']';
    if (key == LogicalKeyboardKey.minus) return '-';
    if (key == LogicalKeyboardKey.equal) return '=';
    if (key == LogicalKeyboardKey.backquote) return '`';
    return null;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!_recording || !widget.enabled) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) {
      return KeyEventResult.handled;
    }

    final key = event.logicalKey;
    final kb = HardwareKeyboard.instance;
    final hasAnyMod = kb.isControlPressed ||
        kb.isAltPressed ||
        kb.isShiftPressed ||
        kb.isMetaPressed;

    if (key == LogicalKeyboardKey.escape) {
      setState(() => _recording = false);
      _focusNode.unfocus();
      return KeyEventResult.handled;
    }

    if (!hasAnyMod &&
        (key == LogicalKeyboardKey.backspace ||
            key == LogicalKeyboardKey.delete)) {
      setState(() => _recording = false);
      _focusNode.unfocus();
      widget.onChanged('');
      return KeyEventResult.handled;
    }

    if (_isModifierKey(key)) {
      return KeyEventResult.handled;
    }

    final mainToken = _logicalKeyToToken(key);
    if (mainToken == null) {
      return KeyEventResult.handled;
    }

    final parts = <String>[
      if (kb.isControlPressed) 'Ctrl',
      if (kb.isAltPressed) 'Alt',
      if (kb.isShiftPressed) 'Shift',
      if (kb.isMetaPressed) 'Super',
      mainToken,
    ];
    final combo = parts.join('+');
    setState(() => _recording = false);
    _focusNode.unfocus();
    widget.onChanged(combo);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final hasCustom = widget.value.isNotEmpty;
    final hasAuto = widget.detectedFallback.isNotEmpty;
    final labelText = _recording
        ? '请按下组合键…'
        : (hasCustom
            ? widget.value
            : (hasAuto ? '自动: ${widget.detectedFallback}' : '自动读取'));

    final borderColor = _recording
        ? const Color(0xFF0A84FF)
        : (widget.isDark
            ? Colors.white.withValues(alpha: 0.14)
            : const Color(0xFF0F172A).withValues(alpha: 0.12));

    final fillColor = _recording
        ? const Color(0xFF0A84FF).withValues(alpha: widget.isDark ? 0.18 : 0.10)
        : (widget.isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.white.withValues(alpha: 0.72));

    final textColor = _recording
        ? const Color(0xFF0A84FF)
        : (hasCustom
            ? widget.fg
            : (hasAuto
                ? widget.fg.withValues(alpha: 0.78)
                : widget.subFg.withValues(alpha: 0.75)));

    return Opacity(
      opacity: widget.enabled ? 1.0 : 0.45,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 10,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                widget.title,
                style: TextStyle(
                  color: widget.fg,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 14),
            Focus(
              focusNode: _focusNode,
              onKeyEvent: _handleKeyEvent,
              child: MouseRegion(
                cursor: widget.enabled
                    ? SystemMouseCursors.click
                    : SystemMouseCursors.basic,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.enabled
                      ? () {
                          setState(() => _recording = !_recording);
                          if (_recording) {
                            _focusNode.requestFocus();
                          } else {
                            _focusNode.unfocus();
                          }
                        }
                      : null,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    width: 184,
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: fillColor,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: borderColor,
                        width: _recording ? 1.4 : 1.0,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.keyboard_rounded,
                          size: 15,
                          color: _recording
                              ? const Color(0xFF0A84FF)
                              : widget.subFg,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            labelText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: textColor,
                              fontSize: 12.2,
                              fontWeight: (hasCustom || _recording)
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        if (hasCustom && !_recording && widget.enabled)
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => widget.onChanged(''),
                            child: Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: Icon(
                                Icons.close_rounded,
                                size: 15,
                                color: widget.subFg,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClashHotkeyStatusFooter extends StatelessWidget {
  const _ClashHotkeyStatusFooter({
    required this.enabled,
    required this.status,
    required this.loading,
    required this.nativeBridgeEnabled,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onRefresh,
    required this.onSyncDetected,
  });

  final bool enabled;
  final ClashHotkeyStatus status;
  final bool loading;
  final bool nativeBridgeEnabled;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final VoidCallback onRefresh;
  final VoidCallback onSyncDetected;

  @override
  Widget build(BuildContext context) {
    final Color dotColor;
    final String statusText;
    final clientLabel =
        status.clientName.isNotEmpty ? status.clientName : 'Clash / FlClash';
    if (!nativeBridgeEnabled) {
      dotColor = subFg.withValues(alpha: 0.55);
      statusText = '留空时自动读取 Clash Verge / FlClash 本地快捷键';
    } else if (status.clashRunning && status.uipiBlocked) {
      dotColor = const Color(0xFFFF453A);
      statusText = '$clientLabel 以管理员运行，需在「启动与管理」开启管理员权限才能发送快捷键';
    } else if (status.clashRunning && status.globalHotkeyEnabled) {
      if (status.hasDirectHotkeys) {
        dotColor = const Color(0xFF22C55E);
        statusText = '$clientLabel 运行中 · 已读取本地全局快捷键';
      } else if (status.cycleHotkey.isNotEmpty) {
        dotColor = const Color(0xFF22C55E);
        statusText = '$clientLabel 运行中 · 已读取模式循环快捷键';
      } else {
        dotColor = const Color(0xFFF59E0B);
        statusText = '$clientLabel 运行中 · 未配置模式快捷键';
      }
    } else if (status.clashRunning && !status.globalHotkeyEnabled) {
      dotColor = const Color(0xFFF59E0B);
      statusText = '$clientLabel 全局快捷键未开启';
    } else {
      dotColor = subFg.withValues(alpha: 0.55);
      statusText = '代理客户端未运行 (Clash Verge / FlClash)';
    }

    Widget miniButton(String label, VoidCallback? onTap) {
      return MouseRegion(
        cursor:
            onTap != null ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : const Color(0xFF0F172A).withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.12)
                    : const Color(0xFF0F172A).withValues(alpha: 0.08),
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: fg.withValues(alpha: onTap != null ? 0.88 : 0.45),
                fontSize: 11.6,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      );
    }

    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: dotColor,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                statusText,
                style: TextStyle(color: subFg, fontSize: 11.8),
              ),
            ),
            if (nativeBridgeEnabled) ...[
              const SizedBox(width: 10),
              if (status.hasAnyDetectedHotkey) ...[
                miniButton('同步填入', enabled ? onSyncDetected : null),
                const SizedBox(width: 6),
              ],
              miniButton(
                loading ? '检测中…' : '重新检测',
                (enabled && !loading) ? onRefresh : null,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
