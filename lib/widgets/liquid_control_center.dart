import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import 'liquid_popup_surface.dart';

/// iPadOS / macOS-inspired Liquid Glass Control Center replacing Windows 11's
/// native Quick Settings (`Win+A`) flyout:
/// - Top-Left: Wired Ethernet connection status
/// - Bottom-Left: Direct Wi-Fi radio ON/OFF toggle (no Settings jump)
/// - Top-Right: Direct Bluetooth radio ON/OFF toggle (no Settings jump)
/// - Bottom-Right: Clash Verge Rev proxy mode switcher (规则 / 全局 / 直连)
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
  static const double panelHeight = 304.0;
  static const double panelRadius = 22.0;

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
  bool _showAudioDevices = false;

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDarkGlass;
    final fg = isDark
        ? Colors.white.withValues(alpha: 0.96)
        : const Color(0xFF0D1117);
    final subFg = isDark
        ? Colors.white.withValues(alpha: 0.72)
        : const Color(0xFF0D1117).withValues(alpha: 0.70);
    final cardBg = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.white.withValues(alpha: 0.44);
    final cardBorder = Colors.white.withValues(alpha: isDark ? 0.14 : 0.66);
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
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top header
            Row(
              children: [
                Text(
                  '控制中心',
                  style: TextStyle(
                    color: fg,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),

            if (_showAudioDevices)
              Expanded(
                child: _buildAudioDevicePicker(
                  isDark: isDark,
                  fg: fg,
                  subFg: subFg,
                  cardBg: cardBg,
                  cardBorder: cardBorder,
                  accent: accent,
                ),
              )
            else ...[
              // Row 1: Top-Left Wired Ethernet | Top-Right Direct Bluetooth Toggle
              Row(
                children: [
                  Expanded(
                    child: _QuickTile(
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
                      onTap: () => widget.onRunAction('networkSettings'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _QuickTile(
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
                      onSecondaryTap: () => widget.onRunAction('bluetooth'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Row 2: Bottom-Left Direct Wi-Fi Toggle | Bottom-Right Clash Proxy Mode
              Row(
                children: [
                  Expanded(
                    child: _QuickTile(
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
                      onSecondaryTap: () => widget.onRunAction('wifiSettings'),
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
              const SizedBox(height: 10),

              // Volume Control Card
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: cardBorder, width: 0.8),
                ),
                child: Column(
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
                              color: isMuted ? const Color(0xFFFF453A) : fg,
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
                        if (widget.controlState.audioDevices.length > 1) ...[
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => setState(
                              () => _showAudioDevices = true,
                            ),
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Text(
                                  '切换',
                                  style: TextStyle(
                                    color: accent,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    GlassSlider(
                      value: displayedVol,
                      trackHeight: 5.5,
                      thumbRadius: 9.0,
                      activeColor: accent,
                      inactiveColor: isDark
                          ? Colors.white.withValues(alpha: 0.18)
                          : const Color(0xFF0F172A).withValues(alpha: 0.14),
                      thumbColor: Colors.white,
                      thumbShadow: const [],
                      useOwnLayer: false,
                      quality: GlassQuality.standard,
                      onChanged: widget.onVolumeChanged,
                    ),
                  ],
                ),
              ),
            ],

            const Spacer(),
            // Bottom Power & Settings strip
            Row(
              children: [
                Icon(
                  widget.controlState.hasBattery
                      ? (widget.controlState.acOnline
                          ? Icons.battery_charging_full_rounded
                          : Icons.battery_std_rounded)
                      : Icons.power_rounded,
                  size: 14,
                  color: subFg,
                ),
                const SizedBox(width: 4),
                Text(
                  widget.controlState.hasBattery
                      ? '电池 ${widget.controlState.batteryPercent}%'
                      : '已接通电源',
                  style: TextStyle(
                    color: subFg,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const Spacer(),
                _FooterLink(
                  label: '声音设置',
                  color: subFg,
                  onTap: () => widget.onRunAction('soundSettings'),
                ),
                const SizedBox(width: 10),
                _FooterLink(
                  label: '夜间模式',
                  color: subFg,
                  onTap: () => widget.onRunAction('nightLight'),
                ),
              ],
            ),
          ],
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
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              GestureDetector(
                onTap: () => setState(() => _showAudioDevices = false),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.chevron_left_rounded, size: 17, color: accent),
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
                '选择声音输出设备',
                style: TextStyle(
                  color: fg,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.separated(
              itemCount: devices.length,
              separatorBuilder: (_, _) => const SizedBox(height: 4),
              itemBuilder: (context, index) {
                final dev = devices[index];
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    widget.onSelectAudioDevice(dev.id);
                    setState(() => _showAudioDevices = false);
                  },
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: dev.isDefault
                            ? accent.withValues(alpha: 0.18)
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
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _ClashProxyModeTile extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final enabled = onSelectMode != null;
    final normalized = mode.toLowerCase();
    final isActive = enabled && connected && normalized.isNotEmpty;
    final bg = isActive ? accent.withValues(alpha: 0.14) : cardBg;
    final border = isActive ? accent.withValues(alpha: 0.42) : cardBorder;

    Widget buildPill(String id, String label) {
      final selected = enabled && normalized == id;
      return Expanded(
        child: MouseRegion(
          cursor:
              enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? () => onSelectMode!(id) : null,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? accent
                    : (isDark ? Colors.white : const Color(0xFF0F172A))
                        .withValues(alpha: isDark ? 0.09 : 0.06),
                borderRadius: BorderRadius.circular(7),
              ),
              child: Text(
                label,
                style: TextStyle(
                  color: selected ? Colors.white : fg.withValues(alpha: 0.85),
                  fontSize: 10.6,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  height: 1.0,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Opacity(
      opacity: enabled ? 1.0 : 0.52,
      child: Container(
        height: 58,
        padding: const EdgeInsets.fromLTRB(9, 6, 9, 6),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: border, width: 0.8),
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
                  color: isActive ? accent : subFg,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    !enabled
                        ? '代理 · 已停用'
                        : (connected ? '代理模式' : '代理 · 未连接'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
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
                    color: (enabled && connected)
                        ? const Color(0xFF22C55E)
                        : subFg.withValues(alpha: 0.45),
                  ),
                ),
              ],
            ),
            Row(
              children: [
                buildPill('rule', '规则'),
                const SizedBox(width: 4),
                buildPill('global', '全局'),
                const SizedBox(width: 4),
                buildPill('direct', '直连'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickTile extends StatefulWidget {
  const _QuickTile({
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
  State<_QuickTile> createState() => _QuickTileState();
}

class _QuickTileState extends State<_QuickTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.active
        ? widget.accent.withValues(alpha: _hovered ? 0.28 : 0.20)
        : (_hovered
            ? (widget.isDark
                ? Colors.white.withValues(alpha: 0.14)
                : Colors.white.withValues(alpha: 0.64))
            : widget.cardBg);
    final border = widget.active
        ? widget.accent.withValues(alpha: 0.45)
        : widget.cardBorder;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTap: widget.onSecondaryTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 58,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(15),
            border: Border.all(color: border, width: 0.8),
          ),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.active
                      ? widget.accent
                      : (widget.isDark
                          ? Colors.white.withValues(alpha: 0.12)
                          : const Color(0xFF0F172A).withValues(alpha: 0.08)),
                ),
                child: Icon(
                  widget.icon,
                  size: 16,
                  color: widget.active ? Colors.white : widget.fg,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: widget.fg,
                        fontSize: 12.2,
                        fontWeight: FontWeight.w600,
                        height: 1.15,
                      ),
                    ),
                    Text(
                      widget.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: widget.subFg,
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
      ),
    );
  }
}

class _FooterLink extends StatelessWidget {
  const _FooterLink({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 11.2,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
