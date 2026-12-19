import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import 'liquid_popup_surface.dart';

/// Floating Liquid Glass Start Menu replacing Windows 11's native Start Menu
/// with instant local app search, pinned apps, full Start Menu shortcut list,
/// and safe power controls — all rendered inside the shared single-engine
/// [AdaptiveLiquidGlassLayer] with zero IO-thread GPU texture uploads.
class LiquidStartMenu extends StatefulWidget {
  const LiquidStartMenu({
    required this.isDarkGlass,
    required this.data,
    required this.pinnedWindows,
    required this.iconAtlasTextureId,
    required this.iconAtlasCols,
    required this.iconAtlasRows,
    required this.onLaunchPath,
    required this.onPinApp,
    required this.onPowerAction,
    required this.onDismiss,
    this.glassSettings,
    this.targetWidth,
    this.targetHeight,
    this.targetRadius,
    this.updatePending = false,
    this.autoFocusSearch = true,
    super.key,
  });

  static const double panelWidth = 548.0;
  static const double panelHeight = 496.0;
  static const double panelRadius = 24.0;

  final bool isDarkGlass;
  final LiquidGlassSettings? glassSettings;
  final double? targetWidth;
  final double? targetHeight;
  final double? targetRadius;
  final StartMenuData data;
  final List<AppWindowItem> pinnedWindows;
  final int iconAtlasTextureId;
  final int iconAtlasCols;
  final int iconAtlasRows;
  final ValueChanged<String> onLaunchPath;
  final void Function(String exePath, String name) onPinApp;
  final ValueChanged<String> onPowerAction;
  final VoidCallback onDismiss;
  final bool updatePending;
  final bool autoFocusSearch;

  @override
  State<LiquidStartMenu> createState() => _LiquidStartMenuState();
}

class _LiquidStartMenuState extends State<LiquidStartMenu> {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final FocusNode _keyboardFocus = FocusNode(skipTraversal: true);

  bool _showAllApps = false;
  String _query = '';
  String? _confirmingPower;

  @override
  void initState() {
    super.initState();
    if (widget.autoFocusSearch) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _searchFocus.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  List<StartMenuAppItem> get _filteredApps {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.data.apps;
    return widget.data.apps
        .where((a) => a.name.toLowerCase().contains(q))
        .toList(growable: false);
  }

  List<StartMenuAppItem> get _recentInstalledApps {
    if (widget.data.apps.isEmpty) return const [];
    bool isSystemBinary(StartMenuAppItem a) {
      final t = a.targetPath.toLowerCase();
      return t.contains(r'\windows\system32\') ||
          t.contains(r'\windows\syswow64\');
    }

    final userApps = widget.data.apps
        .where((a) => !isSystemBinary(a))
        .toList(growable: true);
    userApps.sort((a, b) {
      final cmp = b.installedTime.compareTo(a.installedTime);
      if (cmp != 0) return cmp;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    if (userApps.length >= 4) {
      return userApps.take(4).toList(growable: false);
    }

    final result = List<StartMenuAppItem>.from(userApps);
    final chosen = result.map((e) => e.shortcutPath.toLowerCase()).toSet();
    final rest = widget.data.apps
        .where((a) => !chosen.contains(a.shortcutPath.toLowerCase()))
        .toList(growable: true)
      ..sort((a, b) {
        final cmp = b.installedTime.compareTo(a.installedTime);
        if (cmp != 0) return cmp;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    for (final item in rest) {
      if (result.length >= 4) break;
      result.add(item);
    }
    return result;
  }

  String _resolvePinnedDisplayName(AppWindowItem item) {
    final raw = item.displayAppName.trim();
    final exeLower = item.exePath.toLowerCase();
    if (exeLower.isNotEmpty && widget.data.apps.isNotEmpty) {
      // If a matching Start Menu shortcut exists and the stored name looks like
      // a bare lowercase exe stem (e.g. "msedge"), prefer the friendly app name.
      final sep = exeLower.lastIndexOf(RegExp(r'[\\/]'));
      final file = sep >= 0 ? exeLower.substring(sep + 1) : exeLower;
      final stem = file.endsWith('.exe')
          ? file.substring(0, file.length - 4)
          : file;
      if (raw.isEmpty || raw.toLowerCase() == stem) {
        for (final app in widget.data.apps) {
          if (app.targetPath.isNotEmpty &&
              app.targetPath.toLowerCase() == exeLower &&
              app.name.isNotEmpty) {
            return app.name;
          }
        }
      }
    }
    return raw.isNotEmpty ? raw : item.title;
  }

  String _formatInstallSubtitle(int installedTimeSec) {
    if (installedTimeSec <= 0) return '最近添加';
    final installed =
        DateTime.fromMillisecondsSinceEpoch(installedTimeSec * 1000);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(installed.year, installed.month, installed.day);
    final diffDays = today.difference(day).inDays;
    if (diffDays <= 0) return '今天安装';
    if (diffDays == 1) return '昨天安装';
    if (diffDays < 30) return '$diffDays 天前安装';
    return '${installed.month}月${installed.day}日安装';
  }

  void _handlePowerTap(String id, {bool requiresConfirm = false}) {
    if (requiresConfirm && _confirmingPower != id) {
      setState(() => _confirmingPower = id);
      return;
    }
    widget.onPowerAction(id);
  }

  Widget _buildAtlasIcon(int iconSlot, double size, String fallbackName, Color fg) {
    final cols = widget.iconAtlasCols;
    final rows = widget.iconAtlasRows;
    if (widget.iconAtlasTextureId >= 0 &&
        iconSlot >= 0 &&
        cols > 0 &&
        rows > 0 &&
        iconSlot < cols * rows) {
      final col = iconSlot % cols;
      final row = iconSlot ~/ cols;
      return SizedBox(
        width: size,
        height: size,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: -col * size,
              top: -row * size,
              width: size * cols,
              height: size * rows,
              child: Texture(
                textureId: widget.iconAtlasTextureId,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ],
        ),
      );
    }
    final initial = fallbackName.trim().isNotEmpty
        ? fallbackName.trim().characters.first.toUpperCase()
        : 'A';
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF38BDF8), Color(0xFF0A84FF)],
        ),
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Text(
        initial,
        style: TextStyle(
          color: Colors.white,
          fontSize: size * 0.48,
          fontWeight: FontWeight.w700,
          height: 1.0,
        ),
      ),
    );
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
    final surfaceBg = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.white.withValues(alpha: 0.46);
    final surfaceBorder = Colors.white.withValues(alpha: isDark ? 0.14 : 0.68);
    const accent = Color(0xFF0A84FF);
    final layerSettings = widget.glassSettings ?? const LiquidGlassSettings();

    final pinnedItems = widget.pinnedWindows
        .where((w) => w.isPinned && w.exePath.isNotEmpty)
        .toList(growable: false);
    final filtered = _filteredApps;
    final searching = _query.trim().isNotEmpty;
    final resolvedWidth = widget.targetWidth ?? LiquidStartMenu.panelWidth;
    final resolvedHeight = widget.targetHeight ?? LiquidStartMenu.panelHeight;
    final resolvedRadius = widget.targetRadius ?? LiquidStartMenu.panelRadius;
    final needsScale =
        (resolvedWidth - LiquidStartMenu.panelWidth).abs() > 0.5 ||
            (resolvedHeight - LiquidStartMenu.panelHeight).abs() > 0.5;

    final panelBody = SizedBox(
      width: LiquidStartMenu.panelWidth,
      height: LiquidStartMenu.panelHeight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top Liquid Glass Search Input
            Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 13),
              decoration: BoxDecoration(
                color: surfaceBg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: surfaceBorder, width: 0.9),
              ),
              child: Row(
                children: [
                  Icon(Icons.search_rounded, size: 18, color: subFg),
                  const SizedBox(width: 9),
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      focusNode: _searchFocus,
                      style: TextStyle(
                        color: fg,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                      cursorColor: accent,
                      decoration: InputDecoration(
                        hintText: '搜索应用与工具...',
                        hintStyle: TextStyle(color: subFg, fontSize: 13),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                      onChanged: (v) => setState(() => _query = v),
                      onSubmitted: (_) {
                        if (filtered.isNotEmpty) {
                          widget.onLaunchPath(
                            filtered.first.shortcutPath,
                          );
                        }
                      },
                    ),
                  ),
                  if (searching)
                    GestureDetector(
                      onTap: () {
                        _searchCtrl.clear();
                        setState(() => _query = '');
                      },
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: subFg,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Section header & view toggle
            Row(
              children: [
                Text(
                  searching
                      ? '搜索结果 (${filtered.length})'
                      : (_showAllApps
                          ? '全部应用 (${widget.data.apps.length})'
                          : (pinnedItems.isNotEmpty ? '已固定' : '常用应用')),
                  style: TextStyle(
                    color: fg,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (!searching)
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () => setState(
                        () => _showAllApps = !_showAllApps,
                      ),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: surfaceBg,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: surfaceBorder,
                            width: 0.75,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_showAllApps) ...[
                              Icon(
                                Icons.chevron_left_rounded,
                                size: 14,
                                color: fg,
                              ),
                              const SizedBox(width: 2),
                            ],
                            Text(
                              _showAllApps ? '返回' : '所有应用',
                              style: TextStyle(
                                color: fg,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            if (!_showAllApps) ...[
                              const SizedBox(width: 2),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 14,
                                color: fg,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),

            // Main grid / list (+ Recently Installed 2x2 below Pinned)
            Expanded(
              child: searching
                  ? _buildAppList(
                      items: filtered,
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      accent: accent,
                      highlightFirst: true,
                    )
                  : (_showAllApps
                      ? _buildAppList(
                          items: widget.data.apps,
                          isDark: isDark,
                          fg: fg,
                          subFg: subFg,
                          accent: accent,
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: _buildPinnedGrid(
                                pinnedItems: pinnedItems,
                                fallbackApps: widget.data.apps,
                                isDark: isDark,
                                fg: fg,
                              ),
                            ),
                            if (_recentInstalledApps.isNotEmpty) ...[
                              Container(
                                height: 0.8,
                                margin: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.08)
                                    : const Color(0xFF0F172A)
                                        .withValues(alpha: 0.07),
                              ),
                              _buildRecentInstalledSection(
                                items: _recentInstalledApps,
                                isDark: isDark,
                                fg: fg,
                                subFg: subFg,
                              ),
                            ],
                          ],
                        )),
            ),

            // Bottom divider + User & Power bar
            Container(
              height: 0.8,
              margin: const EdgeInsets.symmetric(vertical: 10),
              color: isDark
                  ? Colors.white.withValues(alpha: 0.10)
                  : const Color(0xFF0F172A).withValues(alpha: 0.08),
            ),
            Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: [
                        Color(0xFF38BDF8),
                        Color(0xFF6366F1),
                      ],
                    ),
                  ),
                  child: Text(
                    widget.data.userName.isNotEmpty
                        ? widget.data.userName.characters.first.toUpperCase()
                        : 'U',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    widget.data.userName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12.8,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                _StartFooterIcon(
                  icon: Icons.lock_outline_rounded,
                  label: '锁定',
                  isDark: isDark,
                  fg: subFg,
                  onTap: () => _handlePowerTap('lock'),
                ),
                const SizedBox(width: 4),
                _StartFooterIcon(
                  icon: Icons.bedtime_outlined,
                  label: '睡眠',
                  isDark: isDark,
                  fg: subFg,
                  onTap: () => _handlePowerTap('sleep'),
                ),
                const SizedBox(width: 4),
                _StartFooterIcon(
                  icon: Icons.restart_alt_rounded,
                  label: _confirmingPower ==
                          (widget.updatePending
                              ? 'updateAndRestart'
                              : 'restart')
                      ? '确认?'
                      : (widget.updatePending ? '更新并重启' : '重启'),
                  isDark: isDark,
                  fg: _confirmingPower ==
                          (widget.updatePending
                              ? 'updateAndRestart'
                              : 'restart')
                      ? const Color(0xFFFF9F0A)
                      : (widget.updatePending
                          ? const Color(0xFFFF9F0A)
                          : subFg),
                  activeHighlight: _confirmingPower ==
                      (widget.updatePending ? 'updateAndRestart' : 'restart'),
                  onTap: () => _handlePowerTap(
                    widget.updatePending ? 'updateAndRestart' : 'restart',
                    requiresConfirm: true,
                  ),
                ),
                const SizedBox(width: 4),
                _StartFooterIcon(
                  icon: Icons.power_settings_new_rounded,
                  label: _confirmingPower ==
                          (widget.updatePending
                              ? 'updateAndShutdown'
                              : 'shutdown')
                      ? '确认?'
                      : (widget.updatePending ? '更新并关机' : '关机'),
                  isDark: isDark,
                  fg: _confirmingPower ==
                          (widget.updatePending
                              ? 'updateAndShutdown'
                              : 'shutdown')
                      ? const Color(0xFFFF453A)
                      : (widget.updatePending
                          ? const Color(0xFFFF9F0A)
                          : subFg),
                  activeHighlight: _confirmingPower ==
                      (widget.updatePending ? 'updateAndShutdown' : 'shutdown'),
                  destructive: true,
                  onTap: () => _handlePowerTap(
                    widget.updatePending ? 'updateAndShutdown' : 'shutdown',
                    requiresConfirm: true,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );

    return KeyboardListener(
      focusNode: _keyboardFocus,
      onKeyEvent: (event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          widget.onDismiss();
        }
      },
      child: LiquidPopupShell(
        motion: LiquidPopupMotion.bouncyPop,
        width: resolvedWidth,
        height: resolvedHeight,
        radius: resolvedRadius,
        isDarkGlass: isDark,
        glassSettings: layerSettings,
        alignment: Alignment.bottomCenter,
        surfaceTint: isDark
            ? const Color(0xFF121620).withValues(alpha: 0.20)
            : Colors.white.withValues(alpha: 0.16),
        rimAlphaLight: 0.48,
        child: needsScale
            ? FittedBox(
                fit: BoxFit.contain,
                child: panelBody,
              )
            : panelBody,
      ),
    );
  }

  Widget _buildPinnedGrid({
    required List<AppWindowItem> pinnedItems,
    required List<StartMenuAppItem> fallbackApps,
    required bool isDark,
    required Color fg,
  }) {
    final usePinned = pinnedItems.isNotEmpty;
    final count = usePinned
        ? pinnedItems.length
        : fallbackApps.length.clamp(0, 15);

    if (count == 0) {
      return Center(
        child: Text(
          '右键任务栏图标可固定常用应用',
          style: TextStyle(
            color: fg.withValues(alpha: 0.55),
            fontSize: 12.5,
          ),
        ),
      );
    }

    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 5,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 0.96,
      ),
      itemCount: count,
      itemBuilder: (context, idx) {
        final String name;
        final String launchPath;
        final int iconSlot;
        if (usePinned) {
          final w = pinnedItems[idx];
          name = _resolvePinnedDisplayName(w);
          launchPath = w.exePath;
          iconSlot = w.iconSlot;
        } else {
          final a = fallbackApps[idx];
          name = a.name;
          launchPath = a.shortcutPath;
          iconSlot = a.iconSlot;
        }
        return _StartGridTile(
          name: name,
          isDark: isDark,
          fg: fg,
          icon: _buildAtlasIcon(iconSlot, 30, name, fg),
          onTap: () => widget.onLaunchPath(launchPath),
        );
      },
    );
  }

  Widget _buildRecentInstalledSection({
    required List<StartMenuAppItem> items,
    required bool isDark,
    required Color fg,
    required Color subFg,
  }) {
    final row1 = items.take(2).toList(growable: false);
    final row2 = items.skip(2).take(2).toList(growable: false);

    Widget buildRow(List<StartMenuAppItem> pair) {
      return Row(
        children: [
          Expanded(
            child: _RecentAppTile(
              name: pair[0].name,
              subtitle: _formatInstallSubtitle(pair[0].installedTime),
              isDark: isDark,
              fg: fg,
              subFg: subFg,
              icon: _buildAtlasIcon(pair[0].iconSlot, 26, pair[0].name, fg),
              onTap: () => widget.onLaunchPath(pair[0].shortcutPath),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: pair.length > 1
                ? _RecentAppTile(
                    name: pair[1].name,
                    subtitle: _formatInstallSubtitle(pair[1].installedTime),
                    isDark: isDark,
                    fg: fg,
                    subFg: subFg,
                    icon:
                        _buildAtlasIcon(pair[1].iconSlot, 26, pair[1].name, fg),
                    onTap: () => widget.onLaunchPath(pair[1].shortcutPath),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 7),
          child: Text(
            '最近安装的应用',
            style: TextStyle(
              color: fg,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (row1.isNotEmpty) buildRow(row1),
        if (row2.isNotEmpty) ...[
          const SizedBox(height: 6),
          buildRow(row2),
        ],
      ],
    );
  }

  Widget _buildAppList({
    required List<StartMenuAppItem> items,
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
    bool highlightFirst = false,
  }) {
    if (items.isEmpty) {
      return Center(
        child: Text(
          '未找到匹配的应用',
          style: TextStyle(color: subFg, fontSize: 13),
        ),
      );
    }

    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 3),
      itemBuilder: (context, idx) {
        final app = items[idx];
        final isTop = highlightFirst && idx == 0;
        return _StartListRow(
          name: app.name,
          isDark: isDark,
          fg: fg,
          subFg: subFg,
          accent: accent,
          highlighted: isTop,
          icon: _buildAtlasIcon(app.iconSlot, 22, app.name, fg),
          canPin: app.targetPath.isNotEmpty,
          onTap: () => widget.onLaunchPath(app.shortcutPath),
          onPin: app.targetPath.isNotEmpty
              ? () => widget.onPinApp(app.targetPath, app.name)
              : null,
        );
      },
    );
  }
}

class _StartGridTile extends StatefulWidget {
  const _StartGridTile({
    required this.name,
    required this.isDark,
    required this.fg,
    required this.icon,
    required this.onTap,
  });

  final String name;
  final bool isDark;
  final Color fg;
  final Widget icon;
  final VoidCallback onTap;

  @override
  State<_StartGridTile> createState() => _StartGridTileState();
}

class _StartGridTileState extends State<_StartGridTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final pillBase = widget.isDark ? Colors.white : const Color(0xFF0F172A);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          decoration: BoxDecoration(
            color: _hovered
                ? pillBase.withValues(alpha: widget.isDark ? 0.13 : 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              widget.icon,
              const SizedBox(height: 7),
              Text(
                widget.name,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: widget.fg,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  height: 1.18,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentAppTile extends StatefulWidget {
  const _RecentAppTile({
    required this.name,
    required this.subtitle,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.icon,
    required this.onTap,
  });

  final String name;
  final String subtitle;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final Widget icon;
  final VoidCallback onTap;

  @override
  State<_RecentAppTile> createState() => _RecentAppTileState();
}

class _RecentAppTileState extends State<_RecentAppTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final pillBase = widget.isDark ? Colors.white : const Color(0xFF0F172A);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: _hovered
                ? pillBase.withValues(alpha: widget.isDark ? 0.13 : 0.08)
                : pillBase.withValues(alpha: widget.isDark ? 0.04 : 0.03),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              widget.icon,
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: widget.fg,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      widget.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: widget.subFg,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        height: 1.1,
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

class _StartListRow extends StatefulWidget {
  const _StartListRow({
    required this.name,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.accent,
    required this.highlighted,
    required this.icon,
    required this.canPin,
    required this.onTap,
    this.onPin,
  });

  final String name;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final Color accent;
  final bool highlighted;
  final Widget icon;
  final bool canPin;
  final VoidCallback onTap;
  final VoidCallback? onPin;

  @override
  State<_StartListRow> createState() => _StartListRowState();
}

class _StartListRowState extends State<_StartListRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final pillBase = widget.isDark ? Colors.white : const Color(0xFF0F172A);
    final bg = widget.highlighted
        ? widget.accent.withValues(alpha: 0.16)
        : (_hovered
            ? pillBase.withValues(alpha: widget.isDark ? 0.12 : 0.07)
            : Colors.transparent);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Row(
            children: [
              widget.icon,
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: widget.fg,
                    fontSize: 12.8,
                    fontWeight:
                        widget.highlighted ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              if (_hovered && widget.canPin && widget.onPin != null)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onPin,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: widget.accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      '固定',
                      style: TextStyle(
                        color: widget.accent,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                )
              else if (widget.highlighted)
                Text(
                  'Enter',
                  style: TextStyle(
                    color: widget.accent,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StartFooterIcon extends StatefulWidget {
  const _StartFooterIcon({
    required this.icon,
    required this.label,
    required this.isDark,
    required this.fg,
    required this.onTap,
    this.activeHighlight = false,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final bool isDark;
  final Color fg;
  final VoidCallback onTap;
  final bool activeHighlight;
  final bool destructive;

  @override
  State<_StartFooterIcon> createState() => _StartFooterIconState();
}

class _StartFooterIconState extends State<_StartFooterIcon> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.activeHighlight
        ? widget.fg
        : (widget.destructive && _hovered
            ? const Color(0xFFFF453A)
            : widget.fg);
    final bg = widget.activeHighlight
        ? widget.fg.withValues(alpha: 0.18)
        : (_hovered
            ? (widget.isDark ? Colors.white : const Color(0xFF0F172A))
                .withValues(alpha: widget.isDark ? 0.12 : 0.08)
            : Colors.transparent);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 14, color: color),
              const SizedBox(width: 4),
              Text(
                widget.label,
                style: TextStyle(
                  color: color,
                  fontSize: 11.2,
                  fontWeight:
                      widget.activeHighlight ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
