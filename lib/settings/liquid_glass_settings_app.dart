import 'dart:async';
import 'dart:math' as math;

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../services/native_bridge.dart';

enum _SettingsSection {
  appearance,
  optics,
  layout,
  motion,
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
        subtitle: '风格预设、深浅模式与玻璃着色',
      ),
      _SidebarEntry(
        section: _SettingsSection.optics,
        title: '光学材质',
        subtitle: '折射率、模糊磨砂、色散棱镜与高光',
      ),
    ],
  ),
  _SidebarGroup(
    header: '布局与交互',
    entries: [
      _SidebarEntry(
        section: _SettingsSection.layout,
        title: '胶囊与图标',
        subtitle: '悬浮任务栏尺寸、圆角边距与图标排版',
      ),
      _SidebarEntry(
        section: _SettingsSection.motion,
        title: '透镜动效',
        subtitle: '悬停光学放大、果冻弹性与提示标签',
      ),
    ],
  ),
  _SidebarGroup(
    header: '系统',
    entries: [
      _SidebarEntry(
        section: _SettingsSection.desktop,
        title: '桌面集成',
        subtitle: '原版任务栏隐藏、采样剔除与弹窗对齐',
      ),
      _SidebarEntry(
        section: _SettingsSection.startup,
        title: '启动与管理',
        subtitle: '开机自启、计划任务及任务栏快捷操作',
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
  late final TextEditingController _clashUrlController =
      TextEditingController(text: _config.clashApiUrl);
  late final TextEditingController _clashSecretController =
      TextEditingController(text: _config.clashSecret);

  GlassTuningConfig _config = const GlassTuningConfig();
  _SettingsSection _selectedSection = _SettingsSection.appearance;
  bool _taskbarConnected = false;
  bool _launchAtStartup = false;
  bool _startupUseScheduledTask = false;
  bool _startupBusy = false;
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
    _syncClashControllers(parsed);
    setState(() {
      _config = parsed;
      _taskbarConnected = connected;
    });
    unawaited(NativeBridge.instance.setWindowDarkMode(parsed.isDarkGlass));
    unawaited(_loadStartupStatus());
  }

  Future<void> _loadStartupStatus() async {
    final startup = await NativeBridge.instance.getStartupStatus();
    if (!mounted) return;
    setState(() {
      _launchAtStartup = startup.enabled;
      _startupUseScheduledTask = startup.useScheduledTask;
    });
  }

  Future<void> _updateStartup({
    required bool enabled,
    required bool useScheduledTask,
  }) async {
    if (_startupBusy) return;
    setState(() {
      _launchAtStartup = enabled;
      _startupUseScheduledTask = enabled ? useScheduledTask : false;
      _startupBusy = true;
    });

    if (!widget.enableNativeBridge) {
      setState(() => _startupBusy = false);
      return;
    }

    final result = await NativeBridge.instance.setStartupSettings(
      enabled: enabled,
      useScheduledTask: enabled && useScheduledTask,
    );
    if (!mounted) return;
    setState(() {
      _launchAtStartup = result.enabled;
      _startupUseScheduledTask = result.useScheduledTask;
      _startupBusy = false;
    });
  }

  Future<void> _refreshConnection() async {
    final connected = await NativeBridge.instance.getTaskbarConnected();
    if (!mounted || connected == _taskbarConnected) return;
    setState(() => _taskbarConnected = connected);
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

  void _syncClashControllers(GlassTuningConfig cfg) {
    if (_clashUrlController.text != cfg.clashApiUrl) {
      _clashUrlController.text = cfg.clashApiUrl;
    }
    if (_clashSecretController.text != cfg.clashSecret) {
      _clashSecretController.text = cfg.clashSecret;
    }
  }

  void _resetAll() {
    const defaults = GlassTuningConfig();
    _syncClashControllers(defaults);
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
    _clashUrlController.dispose();
    _clashSecretController.dispose();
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
                        ...sections,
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
            subtitle: '切换深邃暗色折射玻璃与浅色高亮图标文字',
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
            subtitle: '叠加在玻璃表层的半透明着色比例',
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
            subtitle: '控制边缘透镜对动态壁纸的弯曲折射强度',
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
            subtitle: '数值越低动态壁纸纹理越清晰通透',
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
            subtitle: '柔和化复杂壁纸背景，提升图标对比度',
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
      _SectionTitle('高级质感微调', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SliderRow(
            title: '玻璃厚度',
            subtitle: '决定液态边缘曲面的光学体积感',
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
            subtitle: '玻璃边缘 RGB 彩虹色散效果',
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
            subtitle: '顶部菲涅尔边缘高光亮度',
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
            subtitle: '增强透过液态玻璃呈现的壁纸鲜艳度',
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
      _SectionTitle('胶囊尺寸与位置', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SwitchRow(
            title: '自适应屏幕宽度',
            subtitle: '根据当前显示器分辨率自动匹配胶囊宽度',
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
            subtitle: _config.autoWidth ? '关闭“自适应屏幕宽度”后可手动调节' : '自定义悬浮胶囊逻辑宽度',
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
            subtitle: '调节悬浮任务栏整体厚度',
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
            subtitle: '控制超椭圆胶囊边角弧度',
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
            subtitle: '任务栏与屏幕底部的留白高度',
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
            title: '任务栏图标大小',
            subtitle: '同步调节开始、搜索与应用图标尺寸',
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
            subtitle: '调整相邻图标槽位之间的留白密度',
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
            subtitle: '整体缩放右键菜单、控制中心、Win+X、开始菜单与音量浮窗',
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

  List<Widget> _buildMotionSection(bool isDark, Color fg, Color subFg) {
    return [
      _SectionTitle('液态透镜动效', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SliderRow(
            title: '悬停放大倍率',
            subtitle: '悬浮液滴划过图标时的光学放大比例',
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
            subtitle: '悬停液滴边缘的曲面折射挤压程度',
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
            subtitle: '切换应用与拖动划过时启用弹簧拉伸效果',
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
            subtitle: '悬停应用图标时在任务栏上方弹出悬浮标题',
            value: _config.enableHoverTooltip,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(enableHoverTooltip: v),
              immediate: true,
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildDesktopSection(bool isDark, Color fg, Color subFg) {
    return [
      _SectionTitle('桌面与系统集成', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SwitchRow(
            title: '隐藏原版 Windows 任务栏',
            subtitle: '透明穿透隐藏原生任务栏，退出或异常时自动恢复',
            value: _config.hideNativeTaskbar,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(hideNativeTaskbar: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '捕获时剔除自身窗口',
            subtitle: '开启时实时折射动态壁纸；关闭后允许截图捕获任务栏，并自动冻结当前干净背景避免玻璃重影',
            value: _config.excludeFromCapture,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(excludeFromCapture: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '系统菜单对齐点击位置',
            subtitle: '自动将开始、搜索、Win+X、快捷设置与托盘收纳对齐至按钮正上方',
            value: _config.alignSystemFlyouts,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(alignSystemFlyouts: v),
              immediate: true,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '液态玻璃系统托盘',
            subtitle: '以液态玻璃托盘面板接管系统隐藏图标区，保留右上角原生托盘一键兜底',
            value: _config.useLiquidTray,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(useLiquidTray: v),
              immediate: true,
            ),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _SectionTitle('Clash Verge Rev 外部控制', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _TextInputRow(
            title: '外部控制地址',
            subtitle: '用于 Win+A 控制中心直接切换规则 / 全局 / 直连模式',
            hintText: '127.0.0.1:9097',
            controller: _clashUrlController,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(clashApiUrl: v.trim()),
            ),
          ),
          _CardDivider(isDark: isDark),
          _TextInputRow(
            title: '控制密钥 (Secret)',
            subtitle: '与 Clash Verge Rev 设置中的外部控制密钥保持一致',
            hintText: 'set-your-secret',
            controller: _clashSecretController,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateConfig(
              _config.copyWith(clashSecret: v.trim()),
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildStartupSection(bool isDark, Color fg, Color subFg) {
    return [
      _SectionTitle('启动管理', subFg),
      const SizedBox(height: 10),
      _GlassSurfaceCard(
        isDark: isDark,
        children: [
          _SwitchRow(
            title: '开机自动启动',
            subtitle: _launchAtStartup
                ? (_startupUseScheduledTask
                    ? '当前方式：Windows 计划任务（登录后优先拉起）'
                    : '当前方式：系统注册表启动项')
                : '登录 Windows 桌面后自动启动液态玻璃任务栏',
            value: _launchAtStartup,
            enabled: !_startupBusy,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateStartup(
              enabled: v,
              useScheduledTask: v ? _startupUseScheduledTask : false,
            ),
          ),
          _CardDivider(isDark: isDark),
          _SwitchRow(
            title: '使用计划任务更早启动',
            subtitle: '通过 ONLOGON 计划任务比常规启动项更早加载，减少开机等待',
            value: _startupUseScheduledTask,
            enabled: _launchAtStartup && !_startupBusy,
            isDark: isDark,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => _updateStartup(
              enabled: true,
              useScheduledTask: v,
            ),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _SectionTitle('快捷操作', subFg),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: _GlassActionButton(
              icon: Icons.center_focus_strong_rounded,
              label: '重新居中任务栏',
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
              label: '恢复默认参数',
              isDark: isDark,
              fg: fg,
              onTap: _resetAll,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _GlassActionButton(
              icon: Icons.power_settings_new_rounded,
              label: '安全退出任务栏',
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
          curve: Curves.easeOutCubic,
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
    required this.subtitle,
    required this.value,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onChanged,
    this.enabled = true,
  });

  final String title;
  final String subtitle;
  final bool value;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: fg,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(color: subFg, fontSize: 12),
                  ),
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
    required this.subtitle,
    required this.value,
    required this.min,
    required this.max,
    required this.valueLabel,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onChanged,
    this.enabled = true,
  });

  final String title;
  final String subtitle;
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
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 13, 18, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: fg,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(color: subFg, fontSize: 12),
                      ),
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
          curve: Curves.easeOutCubic,
          height: 122,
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

class _TextInputRow extends StatelessWidget {
  const _TextInputRow({
    required this.title,
    required this.subtitle,
    required this.hintText,
    required this.controller,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final String hintText;
  final TextEditingController controller;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: fg,
                    fontSize: 13.8,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: subFg,
                    fontSize: 11.8,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          SizedBox(
            width: 190,
            height: 34,
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              style: TextStyle(
                color: fg,
                fontSize: 12.6,
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                isDense: true,
                hintText: hintText,
                hintStyle: TextStyle(
                  color: subFg.withValues(alpha: 0.65),
                  fontSize: 12.2,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                filled: true,
                fillColor: isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.white.withValues(alpha: 0.72),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.14)
                        : const Color(0xFF0F172A).withValues(alpha: 0.12),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(
                    color: Color(0xFF0A84FF),
                    width: 1.4,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
