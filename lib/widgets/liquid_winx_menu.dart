import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'liquid_popup_surface.dart';

class _WinXEntry {
  const _WinXEntry({
    required this.id,
    required this.icon,
    required this.label,
    required this.hotkey,
    this.badge,
  });

  final String id;
  final IconData icon;
  final String label;
  final String hotkey;
  final String? badge;
}

class _PowerAction {
  const _PowerAction({
    required this.id,
    required this.icon,
    required this.label,
    required this.hotkey,
    this.requiresConfirm = false,
    this.destructive = false,
    this.isUpdateAction = false,
  });

  final String id;
  final IconData icon;
  final String label;
  final String hotkey;
  final bool requiresConfirm;
  final bool destructive;
  final bool isUpdateAction;
}

/// Floating Liquid Glass replacement for Windows 11's native Win+X Power User
/// menu with full native single-key mnemonic shortcuts (F/O/V/Y/M/W/K/G/I/A/T/
/// N/E/S/R/D + U power sub-shortcuts) and live Windows Update power actions.
class LiquidWinXMenu extends StatefulWidget {
  const LiquidWinXMenu({
    required this.isDarkGlass,
    required this.onSelectAction,
    required this.onDismiss,
    this.glassSettings,
    this.targetWidth,
    this.targetHeight,
    this.targetRadius,
    this.updatePending = false,
    super.key,
  });

  static const double panelWidth = 368.0;
  static const double panelHeight = 352.0;
  static const double panelRadius = 20.0;

  final bool isDarkGlass;
  final LiquidGlassSettings? glassSettings;
  final double? targetWidth;
  final double? targetHeight;
  final double? targetRadius;
  final bool updatePending;
  final ValueChanged<String> onSelectAction;
  final VoidCallback onDismiss;

  @override
  State<LiquidWinXMenu> createState() => _LiquidWinXMenuState();
}

class _LiquidWinXMenuState extends State<LiquidWinXMenu> {
  static const List<_WinXEntry> _leftColumn = [
    _WinXEntry(
      id: 'appsFeatures',
      icon: Icons.apps_rounded,
      label: '已安装的应用',
      hotkey: 'F',
    ),
    _WinXEntry(
      id: 'powerOptions',
      icon: Icons.bolt_rounded,
      label: '电源选项',
      hotkey: 'O',
    ),
    _WinXEntry(
      id: 'eventViewer',
      icon: Icons.article_outlined,
      label: '事件查看器',
      hotkey: 'V',
    ),
    _WinXEntry(
      id: 'system',
      icon: Icons.computer_rounded,
      label: '系统',
      hotkey: 'Y',
    ),
    _WinXEntry(
      id: 'deviceManager',
      icon: Icons.memory_rounded,
      label: '设备管理器',
      hotkey: 'M',
    ),
    _WinXEntry(
      id: 'networkConnections',
      icon: Icons.wifi_rounded,
      label: '网络连接',
      hotkey: 'W',
    ),
    _WinXEntry(
      id: 'diskManagement',
      icon: Icons.storage_rounded,
      label: '磁盘管理',
      hotkey: 'K',
    ),
    _WinXEntry(
      id: 'computerManagement',
      icon: Icons.admin_panel_settings_outlined,
      label: '计算机管理',
      hotkey: 'G',
    ),
  ];

  static const List<_WinXEntry> _rightColumn = [
    _WinXEntry(
      id: 'terminal',
      icon: Icons.terminal_rounded,
      label: '终端',
      hotkey: 'I',
    ),
    _WinXEntry(
      id: 'terminalAdmin',
      icon: Icons.security_rounded,
      label: '终端',
      hotkey: 'A',
      badge: '管理员',
    ),
    _WinXEntry(
      id: 'taskManager',
      icon: Icons.monitor_heart_outlined,
      label: '任务管理器',
      hotkey: 'T',
    ),
    _WinXEntry(
      id: 'settings',
      icon: Icons.settings_rounded,
      label: '设置',
      hotkey: 'N',
    ),
    _WinXEntry(
      id: 'explorer',
      icon: Icons.folder_open_rounded,
      label: '文件资源管理器',
      hotkey: 'E',
    ),
    _WinXEntry(
      id: 'search',
      icon: Icons.search_rounded,
      label: '搜索',
      hotkey: 'S',
    ),
    _WinXEntry(
      id: 'run',
      icon: Icons.play_arrow_rounded,
      label: '运行',
      hotkey: 'R',
    ),
    _WinXEntry(
      id: 'desktop',
      icon: Icons.desktop_windows_rounded,
      label: '桌面',
      hotkey: 'D',
    ),
  ];

  final FocusNode _focusNode = FocusNode();
  bool _powerSubMode = false;
  String? _confirmingPowerId;

  List<_PowerAction> get _powerActions => [
        const _PowerAction(
          id: 'lock',
          icon: Icons.lock_outline_rounded,
          label: '锁定',
          hotkey: 'L',
        ),
        const _PowerAction(
          id: 'sleep',
          icon: Icons.bedtime_outlined,
          label: '睡眠',
          hotkey: 'S',
        ),
        const _PowerAction(
          id: 'signOut',
          icon: Icons.logout_rounded,
          label: '注销',
          hotkey: 'I',
        ),
        _PowerAction(
          id: widget.updatePending ? 'updateAndRestart' : 'restart',
          icon: Icons.restart_alt_rounded,
          label: widget.updatePending ? '更新并重启' : '重启',
          hotkey: 'R',
          requiresConfirm: true,
          isUpdateAction: widget.updatePending,
        ),
        _PowerAction(
          id: widget.updatePending ? 'updateAndShutdown' : 'shutdown',
          icon: Icons.power_settings_new_rounded,
          label: widget.updatePending ? '更新并关机' : '关机',
          hotkey: 'U',
          requiresConfirm: true,
          destructive: true,
          isUpdateAction: widget.updatePending,
        ),
      ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_powerSubMode) {
        setState(() => _powerSubMode = false);
      } else {
        widget.onDismiss();
      }
      return KeyEventResult.handled;
    }

    final label = event.logicalKey.keyLabel.toUpperCase();
    if (label.length != 1) return KeyEventResult.ignored;

    if (_powerSubMode) {
      for (final p in _powerActions) {
        if (p.hotkey == label) {
          widget.onSelectAction(p.id);
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    }

    if (label == 'U') {
      setState(() {
        _powerSubMode = true;
        _confirmingPowerId = null;
      });
      return KeyEventResult.handled;
    }

    for (final item in [..._leftColumn, ..._rightColumn]) {
      if (item.hotkey == label) {
        widget.onSelectAction(item.id);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _handlePowerTap(_PowerAction action) {
    if (action.requiresConfirm && _confirmingPowerId != action.id) {
      setState(() => _confirmingPowerId = action.id);
      return;
    }
    widget.onSelectAction(action.id);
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
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.10)
        : const Color(0xFF0F172A).withValues(alpha: 0.08);
    final accent =
        isDark ? const Color(0xFF60A5FA) : const Color(0xFF0A84FF);
    final powerActions = _powerActions;
    final layerSettings = widget.glassSettings ?? const LiquidGlassSettings();
    final resolvedWidth = widget.targetWidth ?? LiquidWinXMenu.panelWidth;
    final resolvedHeight = widget.targetHeight ?? LiquidWinXMenu.panelHeight;
    final resolvedRadius = widget.targetRadius ?? LiquidWinXMenu.panelRadius;
    final needsScale =
        (resolvedWidth - LiquidWinXMenu.panelWidth).abs() > 0.5 ||
            (resolvedHeight - LiquidWinXMenu.panelHeight).abs() > 0.5;

    final panelBody = SizedBox(
      width: LiquidWinXMenu.panelWidth,
      height: LiquidWinXMenu.panelHeight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Two-column compact Win+X grid with native hotkeys
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (final item in _leftColumn)
                          _WinXTile(
                            entry: item,
                            isDark: isDark,
                            fg: fg,
                            subFg: subFg,
                            accent: accent,
                            onTap: () => widget.onSelectAction(item.id),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    width: 0.8,
                    margin: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    color: dividerColor,
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (final item in _rightColumn)
                          _WinXTile(
                            entry: item,
                            isDark: isDark,
                            fg: fg,
                            subFg: subFg,
                            accent: accent,
                            onTap: () => widget.onSelectAction(item.id),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Hairline separator + power strip header
            Container(
              height: 0.8,
              margin: const EdgeInsets.fromLTRB(4, 6, 4, 5),
              color: dividerColor,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _powerSubMode
                          ? '电源快捷键已激活：按 L / S / I / R / U 执行，Esc 返回'
                          : (widget.updatePending
                              ? '检测到系统更新待安装 · 按 U 进入电源快捷键'
                              : '关机或注销 (U)'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _powerSubMode
                            ? accent
                            : (widget.updatePending
                                ? const Color(0xFFFF9F0A)
                                : subFg),
                        fontSize: 11,
                        fontWeight: (_powerSubMode || widget.updatePending)
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Row(
              children: [
                for (var i = 0; i < powerActions.length; i++) ...[
                  if (i > 0) const SizedBox(width: 4),
                  Expanded(
                    flex: powerActions[i].isUpdateAction ? 13 : 10,
                    child: _PowerPillButton(
                      action: powerActions[i],
                      confirming: _confirmingPowerId == powerActions[i].id,
                      showHotkey: _powerSubMode,
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      onTap: () => _handlePowerTap(powerActions[i]),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: LiquidPopupShell(
        motion: LiquidPopupMotion.bouncyPop,
        width: resolvedWidth,
        height: resolvedHeight,
        radius: resolvedRadius,
        isDarkGlass: isDark,
        glassSettings: layerSettings,
        alignment: Alignment.bottomLeft,
        rimAlphaLight: 0.44,
        child: needsScale
            ? FittedBox(
                fit: BoxFit.contain,
                child: panelBody,
              )
            : panelBody,
      ),
    );
  }
}

class _WinXTile extends StatefulWidget {
  const _WinXTile({
    required this.entry,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.accent,
    required this.onTap,
  });

  final _WinXEntry entry;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final Color accent;
  final VoidCallback onTap;

  @override
  State<_WinXTile> createState() => _WinXTileState();
}

class _WinXTileState extends State<_WinXTile> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final pillBase = widget.isDark ? Colors.white : const Color(0xFF0F172A);
    final bg = _pressed
        ? pillBase.withValues(alpha: widget.isDark ? 0.19 : 0.12)
        : (_hovered
            ? pillBase.withValues(alpha: widget.isDark ? 0.13 : 0.08)
            : pillBase.withValues(alpha: 0.0));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) {
          setState(() => _pressed = false);
          widget.onTap();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(
                widget.entry.icon,
                size: 14.5,
                color: _hovered
                    ? widget.accent
                    : widget.fg.withValues(alpha: 0.84),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  widget.entry.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: widget.fg,
                    fontSize: 12,
                    fontWeight: _hovered ? FontWeight.w600 : FontWeight.w500,
                    height: 1.1,
                  ),
                ),
              ),
              if (widget.entry.badge != null) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: widget.accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    widget.entry.badge!,
                    style: TextStyle(
                      color: widget.accent,
                      fontSize: 9.2,
                      fontWeight: FontWeight.w600,
                      height: 1.0,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 5),
              Text(
                widget.entry.hotkey,
                style: TextStyle(
                  color: _hovered
                      ? widget.accent
                      : widget.subFg.withValues(alpha: 0.65),
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  height: 1.0,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PowerPillButton extends StatefulWidget {
  const _PowerPillButton({
    required this.action,
    required this.confirming,
    required this.showHotkey,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onTap,
  });

  final _PowerAction action;
  final bool confirming;
  final bool showHotkey;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final VoidCallback onTap;

  @override
  State<_PowerPillButton> createState() => _PowerPillButtonState();
}

class _PowerPillButtonState extends State<_PowerPillButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    const danger = Color(0xFFFF453A);
    const warn = Color(0xFFFF9F0A);
    final highlightColor = widget.action.destructive
        ? danger
        : (widget.confirming || widget.action.isUpdateAction
            ? warn
            : (widget.isDark ? Colors.white : const Color(0xFF0F172A)));

    final bg = widget.confirming
        ? (widget.action.destructive ? danger : warn).withValues(alpha: 0.24)
        : (widget.showHotkey
            ? const Color(0xFF0A84FF).withValues(alpha: 0.14)
            : (_hovered
                ? highlightColor.withValues(
                    alpha: widget.action.destructive
                        ? 0.18
                        : (widget.isDark ? 0.14 : 0.08),
                  )
                : (widget.isDark ? Colors.white : const Color(0xFF0F172A))
                    .withValues(alpha: widget.isDark ? 0.05 : 0.04)));

    final contentColor = widget.confirming
        ? (widget.action.destructive ? danger : warn)
        : (widget.action.destructive && _hovered ? danger : widget.fg);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: (widget.confirming || widget.showHotkey)
                ? Border.all(
                    color: (widget.confirming
                            ? (widget.action.destructive ? danger : warn)
                            : const Color(0xFF0A84FF))
                        .withValues(alpha: 0.50),
                    width: 0.8,
                  )
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(widget.action.icon, size: 13, color: contentColor),
                  if (widget.action.isUpdateAction && !widget.confirming)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: warn,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 3),
              Flexible(
                child: Text(
                  widget.confirming
                      ? '确认?'
                      : (widget.showHotkey
                          ? '${widget.action.label}(${widget.action.hotkey})'
                          : widget.action.label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: contentColor,
                    fontSize: 11,
                    fontWeight:
                        widget.confirming ? FontWeight.w700 : FontWeight.w500,
                    height: 1.1,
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
