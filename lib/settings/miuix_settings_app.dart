import 'package:flutter_miuix/miuix.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../services/native_bridge.dart';

enum _SettingsSection {
  appearance('基础外观', '尺寸 · 圆角 · 图标', Icons.dashboard_customize_rounded),
  optics('液态光学', '预设 · 折射 · 物理', Icons.auto_awesome_rounded),
  system('系统与行为', '托盘 · 对齐 · 捕获', Icons.tune_rounded);

  const _SettingsSection(this.title, this.subtitle, this.icon);

  final String title;
  final String subtitle;
  final IconData icon;
}

class MiuixSettingsApp extends StatefulWidget {
  const MiuixSettingsApp({
    this.enableNativeBridge = true,
    super.key,
  });

  final bool enableNativeBridge;

  @override
  State<MiuixSettingsApp> createState() => _MiuixSettingsAppState();
}

class _MiuixSettingsAppState extends State<MiuixSettingsApp> {
  GlassTuningConfig _config = const GlassTuningConfig();
  _SettingsSection _section = _SettingsSection.appearance;
  bool _taskbarConnected = false;

  @override
  void initState() {
    super.initState();
    if (widget.enableNativeBridge) {
      _loadInitialState();
    }
  }

  Future<void> _loadInitialState() async {
    final raw = await NativeBridge.instance.loadConfigJson();
    final connected = await NativeBridge.instance.getTaskbarConnected();
    if (!mounted) return;
    final parsed = GlassTuningConfig.tryParseJson(raw);
    setState(() {
      _config = parsed;
      _taskbarConnected = connected;
    });
    await NativeBridge.instance.setWindowDarkMode(parsed.isDarkGlass);
  }

  Future<void> _applyConfig(GlassTuningConfig next) async {
    final darkChanged = next.isDarkGlass != _config.isDarkGlass;
    setState(() => _config = next);
    if (!widget.enableNativeBridge) return;
    if (darkChanged) {
      NativeBridge.instance.setWindowDarkMode(next.isDarkGlass);
    }
    await NativeBridge.instance.saveConfigJson(next.toJsonString());
    final connected = await NativeBridge.instance.getTaskbarConnected();
    if (mounted && connected != _taskbarConnected) {
      setState(() => _taskbarConnected = connected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = _config.isDarkGlass;
    final themeData =
        isDark ? MiuixThemeData.dark() : MiuixThemeData.light();

    return MiuixTheme(
      data: themeData,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Liquid Glass Bar Settings',
        themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.light,
          fontFamily: 'Microsoft YaHei UI',
        ),
        darkTheme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          fontFamily: 'Microsoft YaHei UI',
        ),
        home: Builder(
          builder: (context) => _buildShell(context),
        ),
      ),
    );
  }

  Widget _buildShell(BuildContext context) {
    final theme = MiuixTheme.of(context);
    final colors = theme.colors;

    return Scaffold(
      backgroundColor: colors.background,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSidebar(context, colors),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(context, colors),
                const MiuixHorizontalDivider(),
                Expanded(
                  child: ListView(
                    key: ValueKey<_SettingsSection>(_section),
                    padding: const EdgeInsets.fromLTRB(20, 12, 24, 28),
                    children: switch (_section) {
                      _SettingsSection.appearance =>
                        _buildAppearanceSection(context, colors),
                      _SettingsSection.optics =>
                        _buildOpticsSection(context, colors),
                      _SettingsSection.system =>
                        _buildSystemSection(context, colors),
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSidebar(BuildContext context, MiuixColors colors) {
    return Container(
      width: 228,
      color: colors.surfaceContainer,
      padding: const EdgeInsets.fromLTRB(14, 18, 14, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Brand block
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: ShapeDecoration(
                    color: colors.primary,
                    shape: const MiuixSquircleBorder(cornerRadius: 11),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.blur_on_rounded,
                    size: 20,
                    color: colors.onPrimary,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MiuixText(
                        'Liquid Glass Bar',
                        style: MiuixTheme.of(context).textStyles.headline2,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface,
                      ),
                      MiuixText(
                        '任务栏设置中心',
                        style: MiuixTheme.of(context).textStyles.footnote2,
                        color: colors.onSurfaceVariantSummary,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Live sync pill
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: colors.surfaceVariant,
                shape: const MiuixSquircleBorder(cornerRadius: 10),
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                child: Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _taskbarConnected
                            ? const Color(0xFF34C759)
                            : const Color(0xFFFF9F0A),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: MiuixText(
                        _taskbarConnected ? '已连接 · 实时预览' : '本地配置模式',
                        style: MiuixTheme.of(context).textStyles.footnote2,
                        color: colors.onSurfaceSecondary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),

          // Navigation tabs
          for (final item in _SettingsSection.values) ...[
            _buildNavItem(context, colors, item),
            const SizedBox(height: 6),
          ],

          const Spacer(),

          // Quick footer actions
          MiuixButton(
            onPressed: () {
              if (widget.enableNativeBridge) {
                NativeBridge.instance.sendTaskbarCommand('recenter');
              }
            },
            cornerRadius: 12,
            insideMargin:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.center_focus_strong_rounded, size: 16),
                SizedBox(width: 6),
                Text('居中任务栏', style: TextStyle(fontSize: 13.5)),
              ],
            ),
          ),
          const SizedBox(height: 8),
          MiuixButton(
            onPressed: () => _applyConfig(const GlassTuningConfig()),
            cornerRadius: 12,
            insideMargin:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.restart_alt_rounded, size: 16),
                SizedBox(width: 6),
                Text('恢复默认', style: TextStyle(fontSize: 13.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavItem(
    BuildContext context,
    MiuixColors colors,
    _SettingsSection item,
  ) {
    final selected = _section == item;
    final bgColor = selected ? colors.primaryContainer : colors.surfaceContainer;
    final fgColor =
        selected ? colors.onPrimaryContainer : colors.onSurfaceContainer;
    final subColor = selected
        ? colors.onPrimaryContainer.withValues(alpha: 0.78)
        : colors.onSurfaceVariantSummary;

    return MiuixCard(
      cornerRadius: 14,
      feedbackType: MiuixPressFeedbackType.sink,
      colors: MiuixCardColors(color: bgColor, contentColor: fgColor),
      insideMargin: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      onPressed: () => setState(() => _section = item),
      child: Row(
        children: [
          Icon(
            item.icon,
            size: 19,
            color: selected ? colors.primary : colors.onSurfaceSecondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MiuixText(
                  item.title,
                  style: MiuixTheme.of(context).textStyles.body2,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: fgColor,
                ),
                MiuixText(
                  item.subtitle,
                  style: MiuixTheme.of(context).textStyles.footnote2,
                  color: subColor,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, MiuixColors colors) {
    final theme = MiuixTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MiuixText(
                  _section.title,
                  style: theme.textStyles.title3,
                  fontWeight: FontWeight.w600,
                  color: colors.onBackground,
                ),
                const SizedBox(height: 2),
                MiuixText(
                  '调整参数将即时写入配置并同步至桌面悬浮任务栏',
                  style: theme.textStyles.footnote1,
                  color: colors.onBackgroundVariant,
                ),
              ],
            ),
          ),
          MiuixButton(
            onPressed: () =>
                _applyConfig(_config.copyWith(isDarkGlass: !_config.isDarkGlass)),
            cornerRadius: 12,
            colors: MiuixButtonDefaults.buttonColors(context),
            insideMargin:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _config.isDarkGlass
                      ? Icons.light_mode_rounded
                      : Icons.dark_mode_rounded,
                  size: 16,
                ),
                const SizedBox(width: 6),
                Text(
                  _config.isDarkGlass ? '切换浅色' : '切换深色',
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildAppearanceSection(
    BuildContext context,
    MiuixColors colors,
  ) {
    return [
      const MiuixSmallTitle(
        '胶囊几何与屏幕布局',
        insideMargin: EdgeInsets.fromLTRB(12, 4, 12, 8),
      ),
      MiuixCard(
        cornerRadius: 18,
        child: Column(
          children: [
            MiuixSwitchPreference(
              title: '深色液态玻璃主题',
              summary: '同时切换任务栏玻璃底色与设置窗口深浅色模式',
              value: _config.isDarkGlass,
              onChanged: (v) =>
                  _applyConfig(_config.copyWith(isDarkGlass: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSwitchPreference(
              title: '自适应胶囊宽度',
              summary: '根据主显示器工作区宽度自动计算合适长度 (860–1460 px)',
              value: _config.autoWidth,
              onChanged: (v) => _applyConfig(_config.copyWith(autoWidth: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '自定义胶囊宽度',
              summary: _config.autoWidth ? '已开启自适应宽度，关闭上方开关后可手动指定' : null,
              value: _config.capsuleWidth,
              min: 680,
              max: 1800,
              enabled: !_config.autoWidth,
              valueText: '${_config.capsuleWidth.round()} px',
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(capsuleWidth: v.roundToDouble())),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '胶囊高度',
              value: _config.capsuleHeight,
              min: 48,
              max: 74,
              valueText: '${_config.capsuleHeight.round()} px',
              onValueChange: (v) => _applyConfig(
                _config.copyWith(capsuleHeight: v.roundToDouble()),
              ),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '胶囊圆角半径',
              value: _config.cornerRadius,
              min: 12,
              max: 32,
              valueText: '${_config.cornerRadius.round()} px',
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(cornerRadius: v.roundToDouble())),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '底部悬浮边距',
              value: _config.bottomMargin,
              min: 4,
              max: 36,
              valueText: '${_config.bottomMargin.round()} px',
              onValueChange: (v) => _applyConfig(
                _config.copyWith(bottomMargin: v.roundToDouble()),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      const MiuixSmallTitle(
        '图标与间距',
        insideMargin: EdgeInsets.fromLTRB(12, 4, 12, 8),
      ),
      MiuixCard(
        cornerRadius: 18,
        child: Column(
          children: [
            MiuixSliderPreference(
              title: '任务栏图标大小',
              value: _config.iconSize,
              min: 18,
              max: 32,
              valueText: '${_config.iconSize.round()} px',
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(iconSize: v.roundToDouble())),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '图标间距',
              summary: '同步扩大液态水滴滑动轨道的单格宽度',
              value: _config.iconSpacing,
              min: 0,
              max: 24,
              valueText: '${_config.iconSpacing.round()} px',
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(iconSpacing: v.roundToDouble())),
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildOpticsSection(BuildContext context, MiuixColors colors) {
    return [
      const MiuixSmallTitle(
        '快速光学预设',
        insideMargin: EdgeInsets.fromLTRB(12, 4, 12, 8),
      ),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final preset in GlassTuningPreset.values)
            SizedBox(
              width: 152,
              child: MiuixCard(
                cornerRadius: 16,
                feedbackType: MiuixPressFeedbackType.sink,
                insideMargin: const EdgeInsets.all(12),
                onPressed: () => _applyConfig(
                  GlassTuningConfig.fromPreset(preset, base: _config),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    MiuixText(
                      preset.label,
                      style: MiuixTheme.of(context).textStyles.subtitle,
                      color: colors.onSurface,
                    ),
                    const SizedBox(height: 4),
                    MiuixText(
                      preset.subtitle,
                      style: MiuixTheme.of(context).textStyles.footnote2,
                      color: colors.onSurfaceVariantSummary,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 14),
      const MiuixSmallTitle(
        '玻璃折射与质感参数',
        insideMargin: EdgeInsets.fromLTRB(12, 4, 12, 8),
      ),
      MiuixCard(
        cornerRadius: 18,
        child: Column(
          children: [
            MiuixSliderPreference(
              title: '折射厚度',
              value: _config.thickness,
              min: 6,
              max: 56,
              valueText: _config.thickness.toStringAsFixed(0),
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(thickness: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '折射率 (IOR)',
              value: _config.refractiveIndex,
              min: 1.0,
              max: 1.55,
              valueText: _config.refractiveIndex.toStringAsFixed(2),
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(refractiveIndex: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '边缘色散',
              value: _config.chromaticAberration,
              min: 0.0,
              max: 0.60,
              valueText: _config.chromaticAberration.toStringAsFixed(2),
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(chromaticAberration: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '背景模糊',
              value: _config.blur,
              min: 0.0,
              max: 10.0,
              valueText: _config.blur.toStringAsFixed(1),
              onValueChange: (v) => _applyConfig(_config.copyWith(blur: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '霜雾半径',
              value: _config.frost,
              min: 0.0,
              max: 24.0,
              valueText: _config.frost.toStringAsFixed(1),
              onValueChange: (v) => _applyConfig(_config.copyWith(frost: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '霜雾不透明度',
              value: _config.frostOpacity,
              min: 0.0,
              max: 0.90,
              valueText: _config.frostOpacity.toStringAsFixed(2),
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(frostOpacity: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '玻璃底色浓度',
              value: _config.tintAlpha,
              min: 0.0,
              max: 0.65,
              valueText: _config.tintAlpha.toStringAsFixed(2),
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(tintAlpha: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '高光与饱和度',
              summary:
                  '高光 ${_config.lightIntensity.toStringAsFixed(2)} · 饱和度 ${_config.saturation.toStringAsFixed(2)}',
              value: _config.saturation,
              min: 0.80,
              max: 1.80,
              valueText: _config.saturation.toStringAsFixed(2),
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(saturation: v)),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      const MiuixSmallTitle(
        '交互水滴与果冻物理',
        insideMargin: EdgeInsets.fromLTRB(12, 4, 12, 8),
      ),
      MiuixCard(
        cornerRadius: 18,
        child: Column(
          children: [
            MiuixSwitchPreference(
              title: '启用果冻弹性形变',
              summary: '切换与悬停时的行进拉伸和落位压缩回弹',
              value: _config.enableJellyPhysics,
              onChanged: (v) =>
                  _applyConfig(_config.copyWith(enableJellyPhysics: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '水滴放大倍率',
              value: _config.hoverMagnification,
              min: 1.0,
              max: 1.35,
              valueText: '${_config.hoverMagnification.toStringAsFixed(2)}×',
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(hoverMagnification: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSliderPreference(
              title: '边缘内陷捏合强度',
              value: _config.lensPinchStrength,
              min: 0.0,
              max: 1.0,
              valueText: _config.lensPinchStrength.toStringAsFixed(2),
              onValueChange: (v) =>
                  _applyConfig(_config.copyWith(lensPinchStrength: v)),
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildSystemSection(BuildContext context, MiuixColors colors) {
    return [
      const MiuixSmallTitle(
        'Windows 桌面集成',
        insideMargin: EdgeInsets.fromLTRB(12, 4, 12, 8),
      ),
      MiuixCard(
        cornerRadius: 18,
        child: Column(
          children: [
            MiuixSwitchPreference(
              title: '隐藏原版 Windows 任务栏',
              summary: '开启后隐藏原任务栏并将悬浮栏贴合到底部区域；关闭或退出软件时自动恢复',
              value: _config.hideNativeTaskbar,
              onChanged: (v) =>
                  _applyConfig(_config.copyWith(hideNativeTaskbar: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSwitchPreference(
              title: '系统菜单对齐点击位置',
              summary: '将开始菜单、搜索、快捷面板、通知中心与隐藏图标收纳栏居中对齐对应图标上方',
              value: _config.alignSystemFlyouts,
              onChanged: (v) =>
                  _applyConfig(_config.copyWith(alignSystemFlyouts: v)),
            ),
            const MiuixHorizontalDivider(),
            MiuixSwitchPreference(
              title: '原生悬浮提示条',
              summary: '鼠标悬停任务栏图标时使用独立分层窗口显示完整提示，避免裁切',
              value: _config.enableHoverTooltip,
              onChanged: (v) =>
                  _applyConfig(_config.copyWith(enableHoverTooltip: v)),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      const MiuixSmallTitle(
        'Wallpaper Engine 捕获安全',
        insideMargin: EdgeInsets.fromLTRB(12, 4, 12, 8),
      ),
      MiuixCard(
        cornerRadius: 18,
        child: MiuixSwitchPreference(
          title: '截屏隐藏自身防鬼影 (WDA_EXCLUDEFROMCAPTURE)',
          summary: '防止 DXGI 桌面捕获将玻璃窗口自身重复吸入导致递归重影',
          value: _config.excludeFromCapture,
          onChanged: (v) =>
              _applyConfig(_config.copyWith(excludeFromCapture: v)),
        ),
      ),
      const SizedBox(height: 14),
      const MiuixSmallTitle(
        '任务栏进程管理',
        insideMargin: EdgeInsets.fromLTRB(12, 4, 12, 8),
      ),
      MiuixCard(
        cornerRadius: 18,
        insideMargin: const EdgeInsets.all(16),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MiuixText(
                    '安全退出悬浮任务栏',
                    style: MiuixTheme.of(context).textStyles.headline2,
                    color: colors.onSurface,
                  ),
                  const SizedBox(height: 2),
                  MiuixText(
                    '将自动恢复 Windows 原生任务栏可见性并停止背景桌面捕获',
                    style: MiuixTheme.of(context).textStyles.footnote1,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            MiuixButton(
              onPressed: () {
                if (widget.enableNativeBridge) {
                  NativeBridge.instance.sendTaskbarCommand('quit');
                }
              },
              cornerRadius: 12,
              colors: MiuixButtonColors(
                color: colors.errorContainer,
                disabledColor: colors.disabledSecondaryVariant,
                contentColor: colors.onErrorContainer,
                disabledContentColor: colors.disabledOnSecondaryVariant,
              ),
              insideMargin:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: const Text('退出任务栏', style: TextStyle(fontSize: 13.5)),
            ),
          ],
        ),
      ),
    ];
  }
}
