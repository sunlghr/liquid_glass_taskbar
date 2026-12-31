import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_motion.dart';
import 'liquid_bubble_lens.dart';
import 'liquid_popup_surface.dart';

/// Compact iPadOS / macOS-inspired Liquid Glass Control Center replacing
/// Windows 11's native Quick Settings (`Win+A`) flyout:
/// - Top-Left: Wired Ethernet connection status
/// - Top-Right: Direct Bluetooth radio ON/OFF toggle
/// - Bottom-Left: Direct Wi-Fi radio ON/OFF toggle
/// - Bottom-Right: Clash Verge Rev proxy mode segmented bubble (规则 / 全局 / 直连)
/// - Bottom Card: Volume slider + inline audio output device picker
class LiquidControlCenter extends StatefulWidget {
  const LiquidControlCenter({
    required this.isDarkGlass,
    required this.status,
    required this.controlState,
    required this.volume,
    required this.onVolumeChanged,
    required this.onToggleMute,
    required this.onSelectAudioDevice,
    required this.onDisconnectWifi,
    required this.onRunAction,
    this.onToggleWifi,
    this.onToggleBluetooth,
    this.onSelectClashMode,
    this.glassSettings,
    this.targetWidth,
    this.targetHeight,
    this.targetRadius,
    super.key,
  });

  static const double panelWidth = 352.0;
  static const double panelHeight = 242.0;
  static const double panelRadius = 24.0;

  final bool isDarkGlass;
  final LiquidGlassSettings? glassSettings;
  final double? targetWidth;
  final double? targetHeight;
  final double? targetRadius;
  final SystemStatus status;
  final ControlCenterState controlState;
  final double volume;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onToggleMute;
  final ValueChanged<String> onSelectAudioDevice;
  final VoidCallback onDisconnectWifi;
  final ValueChanged<String> onRunAction;
  final ValueChanged<bool>? onToggleWifi;
  final ValueChanged<bool>? onToggleBluetooth;
  final ValueChanged<String>? onSelectClashMode;

  @override
  State<LiquidControlCenter> createState() => _LiquidControlCenterState();
}

class _LiquidControlCenterState extends State<LiquidControlCenter> {
  final LiquidBubbleController _tilesBubbleCtrl = LiquidBubbleController();
  final LiquidBubbleController _audioBubbleCtrl = LiquidBubbleController();
  bool _showAudioDevices = false;

  @override
  void dispose() {
    _tilesBubbleCtrl.dispose();
    _audioBubbleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDarkGlass;
    final fg = isDark
        ? Colors.white.withValues(alpha: 0.96)
        : const Color(0xFF0D1117);
    final subFg = isDark
        ? Colors.white.withValues(alpha: 0.72)
        : const Color(0xFF0D1117).withValues(alpha: 0.70);
    // Recessed translucent glass wells (cool smoked-slate in light glass, deep
    // obsidian well in dark glass) so the sliding liquid glass bubble's bright
    // specular rim, Fresnel sheen, and prismatic refraction pop crisply instead
    // of washing out against milky white cards.
    final cardBg = isDark
        ? const Color(0xFF070A10).withValues(alpha: 0.26)
        : const Color(0xFF0F172A).withValues(alpha: 0.075);
    final cardBorder = isDark
        ? Colors.white.withValues(alpha: 0.10)
        : const Color(0xFF0F172A).withValues(alpha: 0.09);
    const accent = Color(0xFF0A84FF);
    final layerSettings = widget.glassSettings ?? const LiquidGlassSettings();

    // 1. Wired Ethernet state (Top-Left)
    final ethernetConnected = widget.controlState.ethernetConnected ||
        (widget.status.networkConnected &&
            widget.status.networkType == 'ethernet');
    final ethernetSub = ethernetConnected ? '已连接' : '未连接';

    // 2. Wi-Fi direct toggle state (Bottom-Left)
    final wifiOn =
        widget.controlState.wifiRadioOn || widget.controlState.wifiConnected;
    final wifiTitle = widget.controlState.wifiConnected &&
            widget.controlState.wifiSsid.isNotEmpty
        ? widget.controlState.wifiSsid
        : 'Wi-Fi';
    final wifiSub = !wifiOn
        ? '已关闭'
        : (widget.controlState.wifiConnected
            ? '信号 ${widget.controlState.wifiSignal}%'
            : '已开启 · 未连接');

    // 3. Bluetooth direct toggle state (Top-Right)
    final btOn = widget.controlState.bluetoothOn;
    final btSub = btOn ? '已开启' : '已关闭';

    // 4. Volume & Audio Devices
    final displayedVol = widget.volume.clamp(0.0, 1.0);
    final isMuted = widget.status.muted || displayedVol <= 0.005;
    final volIcon = isMuted
        ? Icons.volume_off_rounded
        : (displayedVol < 0.45
            ? Icons.volume_down_rounded
            : Icons.volume_up_rounded);

    final activeDeviceName = widget.controlState.audioDevices
        .where((d) => d.isDefault)
        .map((d) => d.name)
        .firstOrNull;

    final resolvedWidth =
        widget.targetWidth ?? LiquidControlCenter.panelWidth;
    final resolvedHeight =
        widget.targetHeight ?? LiquidControlCenter.panelHeight;
    final resolvedRadius =
        widget.targetRadius ?? LiquidControlCenter.panelRadius;
    final needsScale =
        (resolvedWidth - LiquidControlCenter.panelWidth).abs() > 0.5 ||
            (resolvedHeight - LiquidControlCenter.panelHeight).abs() > 0.5;

    final panelBody = SizedBox(
      width: LiquidControlCenter.panelWidth,
      height: LiquidControlCenter.panelHeight,
      child: Padding(
        padding: const EdgeInsets.all(13),
        child: PrismFadeThroughSwitcher(
          duration: PrismMotion.common,
          child: KeyedSubtree(
            key: ValueKey<String>(
              _showAudioDevices
                  ? 'control_center_audio_devices'
                  : 'control_center_home',
            ),
            child: _showAudioDevices
                ? _buildAudioDevicePicker(
                    isDark: isDark,
                    fg: fg,
                    subFg: subFg,
                    cardBg: cardBg,
                    cardBorder: cardBorder,
                    accent: accent,
                  )
                : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 2×2 Quick Tiles with shared 2D liquid glass bubble glide
                  LiquidBubbleSurface(
                    controller: _tilesBubbleCtrl,
                    isDarkGlass: isDark,
                    preset: LiquidBubblePreset.cardTile,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: _QuickTile(
                                id: 'ethernet',
                                icon: Icons.settings_ethernet_rounded,
                                title: '有线以太网',
                                subtitle: ethernetSub,
                                active: ethernetConnected,
                                isDark: isDark,
                                fg: fg,
                                subFg: subFg,
                                cardBg: cardBg,
                                cardBorder: cardBorder,
                                accent: accent,
                                onTap: () =>
                                    widget.onRunAction('networkSettings'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _QuickTile(
                                id: 'bluetooth',
                                icon: btOn
                                    ? Icons.bluetooth_rounded
                                    : Icons.bluetooth_disabled_rounded,
                                title: '蓝牙',
                                subtitle: btSub,
                                active: btOn,
                                isDark: isDark,
                                fg: fg,
                                subFg: subFg,
                                cardBg: cardBg,
                                cardBorder: cardBorder,
                                accent: accent,
                                onTap: () {
                                  if (widget.onToggleBluetooth != null) {
                                    widget.onToggleBluetooth!(!btOn);
                                  } else {
                                    widget.onRunAction('bluetooth');
                                  }
                                },
                                onSecondaryTap: () =>
                                    widget.onRunAction('bluetooth'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: _QuickTile(
                                id: 'wifi',
                                icon: wifiOn
                                    ? Icons.wifi_rounded
                                    : Icons.wifi_off_rounded,
                                title: wifiTitle,
                                subtitle: wifiSub,
                                active: wifiOn,
                                isDark: isDark,
                                fg: fg,
                                subFg: subFg,
                                cardBg: cardBg,
                                cardBorder: cardBorder,
                                accent: accent,
                                onTap: () {
                                  if (widget.onToggleWifi != null) {
                                    widget.onToggleWifi!(!wifiOn);
                                  } else {
                                    widget.onRunAction('wifiSettings');
                                  }
                                },
                                onSecondaryTap: () =>
                                    widget.onRunAction('wifiSettings'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _ClashProxyModeTile(
                                connected: widget.controlState.clashConnected,
                                mode: widget.controlState.clashMode,
                                isDark: isDark,
                                fg: fg,
                                subFg: subFg,
                                cardBg: cardBg,
                                cardBorder: cardBorder,
                                accent: accent,
                                onSelectMode: widget.onSelectClashMode,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),

                  // Volume Control Card
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: cardBorder, width: 0.75),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              GestureDetector(
                                onTap: widget.onToggleMute,
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: Icon(
                                    volIcon,
                                    size: 16,
                                    color:
                                        isMuted ? const Color(0xFFFF453A) : fg,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  activeDeviceName ?? '系统声音',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: fg,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                '${(displayedVol * 100).round()}%',
                                style: TextStyle(
                                  color: subFg,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              if (widget.controlState.audioDevices.length >
                                  1) ...[
                                const SizedBox(width: 6),
                                _AudioPickerIconButton(
                                  accent: accent,
                                  isDark: isDark,
                                  onTap: () => setState(
                                    () => _showAudioDevices = true,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          GlassSlider(
                            value: displayedVol,
                            trackHeight: 5.5,
                            thumbRadius: 9.0,
                            activeColor: accent,
                            inactiveColor: isDark
                                ? Colors.white.withValues(alpha: 0.18)
                                : const Color(0xFF0F172A)
                                    .withValues(alpha: 0.16),
                            thumbColor: Colors.white,
                            thumbShadow: const [],
                            useOwnLayer: false,
                            quality: GlassQuality.standard,
                            onChanged: widget.onVolumeChanged,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
          ),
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
      alignment: Alignment.bottomRight,
      surfaceTint: isDark
          ? const Color(0xFF121620).withValues(alpha: 0.20)
          : Colors.white.withValues(alpha: 0.06),
      rimAlphaLight: 0.46,
      child: needsScale
          ? FittedBox(
              fit: BoxFit.contain,
              child: panelBody,
            )
          : panelBody,
    );
  }

  Widget _buildAudioDevicePicker({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color cardBg,
    required Color cardBorder,
    required Color accent,
  }) {
    final devices = widget.controlState.audioDevices;
    return Container(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 4),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder, width: 0.75),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                GestureDetector(
                  onTap: () => setState(() => _showAudioDevices = false),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.chevron_left_rounded,
                          size: 17,
                          color: accent,
                        ),
                        Text(
                          '返回',
                          style: TextStyle(
                            color: accent,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '声音输出设备',
                  style: TextStyle(
                    color: fg,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: ClipRect(
              child: LiquidBubbleSurface(
                controller: _audioBubbleCtrl,
                isDarkGlass: isDark,
                preset: LiquidBubblePreset.textRow,
                clampToSurface: false,
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
                  itemCount: devices.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: (context, index) {
                    final dev = devices[index];
                    return LiquidBubbleItem(
                      id: dev.id,
                      borderRadius: 11.0,
                      tintColor: dev.isDefault
                          ? accent.withValues(alpha: 0.22)
                          : (isDark
                              ? Colors.white.withValues(alpha: 0.08)
                              : Colors.white.withValues(alpha: 0.20)),
                      onTap: () {
                        widget.onSelectAudioDevice(dev.id);
                        setState(() => _showAudioDevices = false);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: dev.isDefault
                              ? accent.withValues(alpha: 0.16)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              dev.isDefault
                                  ? Icons.check_circle_rounded
                                  : Icons.speaker_rounded,
                              size: 15,
                              color: dev.isDefault ? accent : subFg,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                dev.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: fg,
                                  fontSize: 12,
                                  fontWeight: dev.isDefault
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AudioPickerIconButton extends StatefulWidget {
  const _AudioPickerIconButton({
    required this.accent,
    required this.isDark,
    required this.onTap,
  });

  final Color accent;
  final bool isDark;
  final VoidCallback onTap;

  @override
  State<_AudioPickerIconButton> createState() => _AudioPickerIconButtonState();
}

class _AudioPickerIconButtonState extends State<_AudioPickerIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.accent.withValues(alpha: _hovered ? 0.26 : 0.15),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Icon(
            Icons.chevron_right_rounded,
            size: 15,
            color: widget.accent,
          ),
        ),
      ),
    );
  }
}

class _ClashProxyModeTile extends StatefulWidget {
  const _ClashProxyModeTile({
    required this.connected,
    required this.mode,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.cardBg,
    required this.cardBorder,
    required this.accent,
    required this.onSelectMode,
  });

  final bool connected;
  final String mode;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final Color cardBg;
  final Color cardBorder;
  final Color accent;
  final ValueChanged<String>? onSelectMode;

  @override
  State<_ClashProxyModeTile> createState() => _ClashProxyModeTileState();
}

class _ClashProxyModeTileState extends State<_ClashProxyModeTile> {
  static const List<(String id, String label)> _modes = [
    ('rule', '规则'),
    ('global', '全局'),
    ('direct', '直连'),
  ];

  final LiquidBubbleController _segCtrl = LiquidBubbleController();
  final Map<String, GlobalKey> _pillKeys = {
    'rule': GlobalKey(),
    'global': GlobalKey(),
    'direct': GlobalKey(),
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncRestingPill());
  }

  @override
  void didUpdateWidget(covariant _ClashProxyModeTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode != widget.mode ||
        oldWidget.onSelectMode != widget.onSelectMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncRestingPill());
    }
  }

  void _syncRestingPill() {
    if (!mounted) return;
    final enabled = widget.onSelectMode != null;
    final normalized = widget.mode.toLowerCase();
    if (!enabled || !_pillKeys.containsKey(normalized)) {
      _segCtrl.setRestingTarget(null);
      return;
    }
    final ctx = _pillKeys[normalized]?.currentContext;
    if (ctx == null) return;
    final rect = _segCtrl.resolveRectForContext(ctx);
    if (rect == null || rect.isEmpty) return;
    _segCtrl.setRestingTarget(
      LiquidBubbleTarget(
        rect: rect,
        borderRadius: 7.5,
        tintColor: widget.accent,
        restingOnly: true,
      ),
    );
  }

  @override
  void dispose() {
    _segCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onSelectMode != null;
    final normalized = widget.mode.toLowerCase();
    final isActive = enabled && widget.connected && normalized.isNotEmpty;
    final bg = isActive
        ? widget.accent.withValues(alpha: widget.isDark ? 0.20 : 0.13)
        : widget.cardBg;
    final border = isActive
        ? widget.accent.withValues(alpha: widget.isDark ? 0.36 : 0.26)
        : widget.cardBorder;

    return Opacity(
      opacity: enabled ? 1.0 : 0.52,
      child: Container(
        height: 58,
        padding: const EdgeInsets.fromLTRB(9, 6, 9, 6),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: border, width: 0.75),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.shield_outlined,
                  size: 13.5,
                  color: isActive ? widget.accent : widget.subFg,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    !enabled
                        ? '代理 · 已停用'
                        : (widget.connected ? '代理模式' : '代理 · 未连接'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: widget.fg,
                      fontSize: 11.4,
                      fontWeight: FontWeight.w600,
                      height: 1.0,
                    ),
                  ),
                ),
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: (enabled && widget.connected)
                        ? const Color(0xFF22C55E)
                        : widget.subFg.withValues(alpha: 0.45),
                  ),
                ),
              ],
            ),
            Container(
              height: 22,
              decoration: BoxDecoration(
                color: (widget.isDark ? Colors.black : const Color(0xFF0F172A))
                    .withValues(alpha: widget.isDark ? 0.22 : 0.075),
                borderRadius: BorderRadius.circular(7.5),
              ),
              child: LiquidBubbleSurface(
                controller: _segCtrl,
                isDarkGlass: widget.isDark,
                preset: LiquidBubblePreset.segmentedPill,
                child: Row(
                  children: [
                    for (var i = 0; i < _modes.length; i++) ...[
                      if (i > 0) const SizedBox(width: 3),
                      Expanded(
                        child: LiquidBubbleItem(
                          key: _pillKeys[_modes[i].$1],
                          id: _modes[i].$1,
                          enabled: enabled,
                          borderRadius: 7.5,
                          tintColor: normalized == _modes[i].$1
                              ? widget.accent
                              : null,
                          onTap: enabled
                              ? () => widget.onSelectMode!(_modes[i].$1)
                              : null,
                          child: SizedBox(
                            height: 22,
                            child: Center(
                              child: Text(
                                _modes[i].$2,
                                style: TextStyle(
                                  color: (enabled &&
                                          normalized == _modes[i].$1)
                                      ? Colors.white
                                      : widget.fg.withValues(alpha: 0.85),
                                  fontSize: 10.6,
                                  fontWeight: (enabled &&
                                          normalized == _modes[i].$1)
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  height: 1.0,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickTile extends StatelessWidget {
  const _QuickTile({
    required this.id,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.active,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.cardBg,
    required this.cardBorder,
    required this.accent,
    required this.onTap,
    this.onSecondaryTap,
  });

  final String id;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool active;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final Color cardBg;
  final Color cardBorder;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback? onSecondaryTap;

  @override
  Widget build(BuildContext context) {
    final bg = active
        ? accent.withValues(alpha: isDark ? 0.22 : 0.14)
        : cardBg;
    final border = active
        ? accent.withValues(alpha: isDark ? 0.38 : 0.28)
        : cardBorder;

    return LiquidBubbleItem(
      id: id,
      borderRadius: 15.0,
      tintColor: active
          ? accent.withValues(alpha: isDark ? 0.24 : 0.18)
          : (isDark
              ? Colors.white.withValues(alpha: 0.09)
              : Colors.white.withValues(alpha: 0.22)),
      onTap: onTap,
      onSecondaryTap: onSecondaryTap,
      child: Container(
        height: 58,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: border, width: 0.75),
        ),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active
                    ? accent
                    : (isDark
                        ? Colors.white.withValues(alpha: 0.11)
                        : const Color(0xFF0F172A).withValues(alpha: 0.10)),
              ),
              child: Icon(
                icon,
                size: 16,
                color: active ? Colors.white : fg,
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12.2,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: subFg,
                      fontSize: 10.5,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
