import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import 'liquid_bubble_lens.dart';
import 'liquid_popup_surface.dart';

const List<String> _kAlphabetBuckets = [
  '#',
  'A',
  'B',
  'C',
  'D',
  'E',
  'F',
  'G',
  'H',
  'I',
  'J',
  'K',
  'L',
  'M',
  'N',
  'O',
  'P',
  'Q',
  'R',
  'S',
  'T',
  'U',
  'V',
  'W',
  'X',
  'Y',
  'Z',
];

sealed class _AllAppsEntry {
  const _AllAppsEntry(this.height, this.gap);

  final double height;
  final double gap;
}

class _AllAppsHeaderEntry extends _AllAppsEntry {
  const _AllAppsHeaderEntry({
    required this.label,
    this.jumpKey,
    this.clickable = false,
  }) : super(28.0, 3.0);

  final String label;
  final String? jumpKey;
  final bool clickable;
}

class _AllAppsAppEntry extends _AllAppsEntry {
  const _AllAppsAppEntry({
    required this.app,
    this.indented = false,
  }) : super(indented ? 36.0 : 38.0, indented ? 2.0 : 3.0);

  final StartMenuAppItem app;
  final bool indented;
}

class _AllAppsFolderEntry extends _AllAppsEntry {
  const _AllAppsFolderEntry({
    required this.folderKey,
    required this.folderName,
    required this.children,
    required this.expanded,
  }) : super(38.0, 3.0);

  final String folderKey;
  final String folderName;
  final List<StartMenuAppItem> children;
  final bool expanded;
}

class _AllAppsPlan {
  const _AllAppsPlan({
    required this.entries,
    required this.sectionOffsets,
    required this.availableBuckets,
  });

  final List<_AllAppsEntry> entries;
  final Map<String, double> sectionOffsets;
  final Set<String> availableBuckets;
}

/// Floating Liquid Glass Start Menu replacing Windows 11's native Start Menu
/// with instant local app search, pinned apps, Windows 11-style A–Z grouped
/// All Apps with expandable folders and letter jump grid, and safe power
/// controls — all rendered inside the shared single-engine
/// [AdaptiveLiquidGlassLayer] with dedicated Start Menu & taskbar icon atlases.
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
    this.startMenuAtlasTextureId = -1,
    this.startMenuAtlasCols = 24,
    this.startMenuAtlasRows = 24,
    this.onLaunchApp,
    this.onPinStartApp,
    this.onRefreshApps,
    this.isLoading = false,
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

  /// Main taskbar icon atlas (used exclusively for [pinnedWindows]).
  final int iconAtlasTextureId;
  final int iconAtlasCols;
  final int iconAtlasRows;

  /// Dedicated Start Menu icon atlas (used for [StartMenuData.apps],
  /// [StartMenuData.recentApps], fallback tiles, and search results).
  final int startMenuAtlasTextureId;
  final int startMenuAtlasCols;
  final int startMenuAtlasRows;

  final ValueChanged<String> onLaunchPath;
  final ValueChanged<StartMenuAppItem>? onLaunchApp;
  final void Function(String exePath, String name) onPinApp;
  final ValueChanged<StartMenuAppItem>? onPinStartApp;
  final VoidCallback? onRefreshApps;
  final ValueChanged<String> onPowerAction;
  final VoidCallback onDismiss;
  final bool isLoading;
  final bool updatePending;
  final bool autoFocusSearch;

  @override
  State<LiquidStartMenu> createState() => _LiquidStartMenuState();
}

class _LiquidStartMenuState extends State<LiquidStartMenu> {
  static const double _searchRowExtent = 41.0;

  final TextEditingController _searchCtrl = TextEditingController();
  late final FocusNode _searchFocus = FocusNode(onKeyEvent: _handleSearchKeyEvent);
  final FocusNode _keyboardFocus = FocusNode(skipTraversal: true);
  final ScrollController _pinnedScrollCtrl = ScrollController();
  final ScrollController _allAppsScrollCtrl = ScrollController();
  final ScrollController _searchScrollCtrl = ScrollController();
  final LiquidBubbleController _pinnedBubbleCtrl = LiquidBubbleController();
  final LiquidBubbleController _recentBubbleCtrl = LiquidBubbleController();
  final LiquidBubbleController _allAppsBubbleCtrl = LiquidBubbleController();
  final LiquidBubbleController _letterBubbleCtrl = LiquidBubbleController();
  final LiquidBubbleController _searchBubbleCtrl = LiquidBubbleController();
  final LiquidBubbleController _powerBubbleCtrl = LiquidBubbleController();

  bool _showAllApps = false;
  bool _showLetterJumpGrid = false;
  final Set<String> _expandedFolders = <String>{};
  String _query = '';
  int _selectedSearchIndex = 0;
  String? _confirmingPower;

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(_handleSearchControllerChanged);
    _searchScrollCtrl.addListener(_syncSearchRestingBubble);
    _pinnedScrollCtrl.addListener(_handlePinnedScrolled);
    _allAppsScrollCtrl.addListener(_handleAllAppsScrolled);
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
    _searchCtrl.removeListener(_handleSearchControllerChanged);
    _searchScrollCtrl.removeListener(_syncSearchRestingBubble);
    _pinnedScrollCtrl.removeListener(_handlePinnedScrolled);
    _allAppsScrollCtrl.removeListener(_handleAllAppsScrolled);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _keyboardFocus.dispose();
    _pinnedScrollCtrl.dispose();
    _allAppsScrollCtrl.dispose();
    _searchScrollCtrl.dispose();
    _pinnedBubbleCtrl.dispose();
    _recentBubbleCtrl.dispose();
    _allAppsBubbleCtrl.dispose();
    _letterBubbleCtrl.dispose();
    _searchBubbleCtrl.dispose();
    _powerBubbleCtrl.dispose();
    super.dispose();
  }

  void _handlePinnedScrolled() {
    _pinnedBubbleCtrl.clearHover();
  }

  void _handleAllAppsScrolled() {
    _allAppsBubbleCtrl.clearHover();
  }

  void _syncSearchRestingBubble() {
    if (!mounted) return;
    if (_query.trim().isEmpty) {
      _searchBubbleCtrl.setRestingTarget(null);
      return;
    }
    final items = _filteredApps;
    if (items.isEmpty) {
      _searchBubbleCtrl.setRestingTarget(null);
      return;
    }
    final surfaceObj =
        _searchBubbleCtrl.surfaceKey.currentContext?.findRenderObject();
    if (surfaceObj is! RenderBox || !surfaceObj.hasSize) return;
    final safeIdx = _selectedSearchIndex.clamp(0, items.length - 1);
    final scrollOffset =
        _searchScrollCtrl.hasClients ? _searchScrollCtrl.offset : 0.0;
    const padH = 18.0;
    const padTop = 8.0;
    final top = padTop + safeIdx * _searchRowExtent - scrollOffset;
    const rowH = 38.0;
    final viewportH = surfaceObj.size.height;
    if (top + rowH <= 0 || top >= viewportH) {
      _searchBubbleCtrl.setRestingTarget(null);
      return;
    }
    final rowW =
        (surfaceObj.size.width - padH * 2.0).clamp(0.0, double.infinity);
    _searchBubbleCtrl.setRestingTarget(
      LiquidBubbleTarget(
        rect: Rect.fromLTWH(padH, top, rowW, rowH),
        borderRadius: 11.0,
        tintColor: const Color(0xFF0A84FF).withValues(alpha: 0.16),
        restingOnly: true,
      ),
    );
  }

  bool get _isComposing {
    final c = _searchCtrl.value.composing;
    return c.isValid && !c.isCollapsed;
  }

  void _handleSearchControllerChanged() {
    if (_isComposing) {
      return;
    }
    final next = _searchCtrl.text;
    if (next == _query) return;
    setState(() {
      _query = next;
      _selectedSearchIndex = 0;
      if (_query.trim().isNotEmpty) {
        _showLetterJumpGrid = false;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSearchRestingBubble());
  }

  void _clearSearch() {
    _searchCtrl.value = const TextEditingValue(
      text: '',
      selection: TextSelection.collapsed(offset: 0),
      composing: TextRange.empty,
    );
    setState(() {
      _query = '';
      _selectedSearchIndex = 0;
    });
    _searchBubbleCtrl.setRestingTarget(null);
    _searchFocus.requestFocus();
  }

  void _launchStartApp(StartMenuAppItem app) {
    if (widget.onLaunchApp != null) {
      widget.onLaunchApp!(app);
      return;
    }
    final path = app.effectiveLaunchPath;
    if (path.isNotEmpty) {
      widget.onLaunchPath(path);
    }
  }

  void _launchPinnedWindow(AppWindowItem w, String displayName) {
    final useAumidLaunch =
        w.aumid.contains('!') || (w.aumid.isNotEmpty && w.exePath.isEmpty);
    if (useAumidLaunch && widget.onLaunchApp != null) {
      widget.onLaunchApp!(
        StartMenuAppItem(
          name: displayName,
          aumid: w.aumid,
          launchType: 'uwp',
        ),
      );
      return;
    }
    if (w.exePath.isNotEmpty) {
      widget.onLaunchPath(w.exePath);
    }
  }

  bool _canPinStartApp(StartMenuAppItem app) =>
      app.targetPath.isNotEmpty || app.aumid.isNotEmpty;

  void _pinStartApp(StartMenuAppItem app) {
    if (widget.onPinStartApp != null) {
      widget.onPinStartApp!(app);
      return;
    }
    if (app.targetPath.isNotEmpty) {
      widget.onPinApp(app.targetPath, app.name);
    }
  }

  void _ensureSearchItemVisible(int index) {
    if (!_searchScrollCtrl.hasClients) return;
    final targetTop = index * _searchRowExtent;
    final targetBottom = targetTop + _searchRowExtent;
    final viewportTop = _searchScrollCtrl.offset;
    final viewportBottom =
        viewportTop + _searchScrollCtrl.position.viewportDimension;
    if (targetTop < viewportTop) {
      _searchScrollCtrl.animateTo(
        targetTop.clamp(0.0, _searchScrollCtrl.position.maxScrollExtent),
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
      );
    } else if (targetBottom > viewportBottom) {
      final next = (targetBottom - _searchScrollCtrl.position.viewportDimension)
          .clamp(0.0, _searchScrollCtrl.position.maxScrollExtent);
      _searchScrollCtrl.animateTo(
        next,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
      );
    }
  }

  KeyEventResult _handleSearchKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_isComposing) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.escape) {
      if (_searchCtrl.text.isNotEmpty || _query.isNotEmpty) {
        _clearSearch();
      } else if (_showLetterJumpGrid) {
        setState(() => _showLetterJumpGrid = false);
      } else {
        widget.onDismiss();
      }
      return KeyEventResult.handled;
    }

    if (_query.trim().isEmpty) {
      return KeyEventResult.ignored;
    }

    final filtered = _filteredApps;
    if (filtered.isEmpty) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      final next = (_selectedSearchIndex + 1) % filtered.length;
      setState(() => _selectedSearchIndex = next);
      _ensureSearchItemVisible(next);
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncSearchRestingBubble());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      final next = (_selectedSearchIndex - 1 + filtered.length) % filtered.length;
      setState(() => _selectedSearchIndex = next);
      _ensureSearchItemVisible(next);
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncSearchRestingBubble());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final safeIdx = _selectedSearchIndex.clamp(0, filtered.length - 1);
      _launchStartApp(filtered[safeIdx]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  List<StartMenuAppItem> get _filteredApps {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.data.apps;
    final tokens = q
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    if (tokens.isEmpty) return widget.data.apps;

    final ranked = <(int score, StartMenuAppItem app)>[];
    for (final app in widget.data.apps) {
      final nameLow = app.name.toLowerCase();
      final aliasesLow = app.searchAliases.toLowerCase();
      final folderLow = app.folderName.toLowerCase();
      final stemLow = app.executableStem.toLowerCase();
      final combined = '$nameLow $aliasesLow $folderLow $stemLow';
      if (!tokens.every(combined.contains)) {
        continue;
      }

      int score;
      if (nameLow == q) {
        score = 0;
      } else if (nameLow.startsWith(q)) {
        score = 1;
      } else if (nameLow.contains(q)) {
        score = 2;
      } else if (aliasesLow == q ||
          aliasesLow.startsWith(q) ||
          stemLow == q ||
          stemLow.startsWith(q)) {
        score = 3;
      } else if (aliasesLow.contains(q) || stemLow.contains(q)) {
        score = 4;
      } else if (folderLow.contains(q)) {
        score = 5;
      } else {
        score = 6;
      }
      if (app.isAuxiliary) {
        score += 10;
      }
      ranked.add((score, app));
    }

    ranked.sort((a, b) {
      final cmp = a.$1.compareTo(b.$1);
      if (cmp != 0) return cmp;
      return a.$2.name.toLowerCase().compareTo(b.$2.name.toLowerCase());
    });
    return ranked.map((e) => e.$2).toList(growable: false);
  }

  List<StartMenuAppItem> get _recentInstalledApps {
    if (widget.data.revision > 0 || widget.data.recentApps.isNotEmpty) {
      return widget.data.recentApps
          .where((a) => a.hasLaunchTarget && !a.isAuxiliary)
          .take(4)
          .toList(growable: false);
    }
    if (widget.data.apps.isEmpty) return const [];

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    bool isSystemBinary(StartMenuAppItem a) {
      if (a.isSystemApp || a.isAuxiliary) return true;
      final t = a.targetPath.toLowerCase();
      return t.contains(r'\windows\system32\') ||
          t.contains(r'\windows\syswow64\');
    }

    bool isWithin30Days(int installedTimeSec) {
      if (installedTimeSec <= 0) return false;
      final installed =
          DateTime.fromMillisecondsSinceEpoch(installedTimeSec * 1000);
      final day = DateTime(installed.year, installed.month, installed.day);
      final diffDays = today.difference(day).inDays;
      return diffDays >= 0 && diffDays <= 30;
    }

    final candidates = widget.data.apps
        .where(
          (a) =>
              a.hasLaunchTarget &&
              !isSystemBinary(a) &&
              isWithin30Days(a.installedTime),
        )
        .toList(growable: true)
      ..sort((a, b) {
        final cmp = b.installedTime.compareTo(a.installedTime);
        if (cmp != 0) return cmp;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

    final result = <StartMenuAppItem>[];
    final seenIds = <String>{};
    final seenAumids = <String>{};
    final seenTargets = <String>{};
    final seenShortcuts = <String>{};
    final seenFolders = <String>{};

    for (final app in candidates) {
      final idKey = app.id.trim().toLowerCase();
      final aumidKey = app.aumid.trim().toLowerCase();
      final targetKey = app.targetPath.trim().toLowerCase();
      final shortcutKey = app.shortcutPath.trim().toLowerCase();
      final folderKey = app.folderName.trim().toLowerCase();

      if (idKey.isNotEmpty && seenIds.contains(idKey)) continue;
      if (aumidKey.isNotEmpty && seenAumids.contains(aumidKey)) continue;
      if (targetKey.isNotEmpty && seenTargets.contains(targetKey)) continue;
      if (shortcutKey.isNotEmpty && seenShortcuts.contains(shortcutKey)) {
        continue;
      }
      if (folderKey.isNotEmpty && seenFolders.contains(folderKey)) continue;

      if (idKey.isNotEmpty) seenIds.add(idKey);
      if (aumidKey.isNotEmpty) seenAumids.add(aumidKey);
      if (targetKey.isNotEmpty) seenTargets.add(targetKey);
      if (shortcutKey.isNotEmpty) seenShortcuts.add(shortcutKey);
      if (folderKey.isNotEmpty) seenFolders.add(folderKey);

      result.add(app);
      if (result.length >= 4) break;
    }
    return result;
  }

  String _resolvePinnedDisplayName(AppWindowItem item) {
    final raw = item.displayAppName.trim();
    final aumidLower = item.aumid.toLowerCase();
    if (aumidLower.isNotEmpty && widget.data.apps.isNotEmpty) {
      for (final app in widget.data.apps) {
        if (app.aumid.toLowerCase() == aumidLower && app.name.isNotEmpty) {
          return app.name;
        }
      }
    }

    final exeLower = item.exePath.toLowerCase();
    if (exeLower.isNotEmpty && widget.data.apps.isNotEmpty) {
      // If a matching Start Menu shortcut exists and the stored name looks like
      // a bare lowercase exe stem (e.g. "msedge"), prefer the friendly app name.
      final sep = exeLower.lastIndexOf(RegExp(r'[\\/]'));
      final file = sep >= 0 ? exeLower.substring(sep + 1) : exeLower;
      final stem =
          file.endsWith('.exe') ? file.substring(0, file.length - 4) : file;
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
    if (installedTimeSec <= 0) return '';
    final installed =
        DateTime.fromMillisecondsSinceEpoch(installedTimeSec * 1000);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(installed.year, installed.month, installed.day);
    final diffDays = today.difference(day).inDays;
    if (diffDays < 0) {
      return installed.year != now.year
          ? '${installed.year}年${installed.month}月${installed.day}日'
          : '${installed.month}月${installed.day}日';
    }
    if (diffDays == 0) return '今天安装';
    if (diffDays == 1) return '昨天安装';
    if (diffDays < 30) return '$diffDays 天前安装';
    if (installed.year != now.year) {
      return '${installed.year}年${installed.month}月${installed.day}日安装';
    }
    return '${installed.month}月${installed.day}日安装';
  }

  int get _visibleAllAppsCount =>
      widget.data.apps.where((a) => !a.isAuxiliary).length;

  String _resolveFolderGroupKey(
    String folderName,
    List<StartMenuAppItem> children,
  ) {
    for (final child in children) {
      if (child.folderGroupKey.isNotEmpty) {
        return StartMenuAppItem.computeGroupKey(
          child.folderGroupKey,
          folderName,
        );
      }
    }
    final trimmed = folderName.trim();
    if (trimmed.isNotEmpty) {
      final first = trimmed.codeUnitAt(0);
      if ((first >= 0x41 && first <= 0x5A) ||
          (first >= 0x61 && first <= 0x7A)) {
        return String.fromCharCode(first >= 0x61 ? first - 32 : first);
      }
    }
    final childKeys = children
        .where((c) => !c.isAuxiliary && c.groupKey.isNotEmpty)
        .map((c) => c.normalizedGroupKey)
        .toSet();
    if (childKeys.length == 1) {
      return childKeys.first;
    }
    if (trimmed.isNotEmpty) {
      final firstChar = trimmed.characters.first;
      for (final child in children) {
        if (child.name.trim().isNotEmpty &&
            child.name.trim().characters.first == firstChar &&
            child.groupKey.isNotEmpty) {
          return child.normalizedGroupKey;
        }
      }
    }
    return '#';
  }

  _AllAppsPlan _buildAllAppsPlan() {
    final entries = <_AllAppsEntry>[];
    final sectionOffsets = <String, double>{};
    final availableBuckets = <String>{};
    double offset = 0.0;

    void addEntry(_AllAppsEntry entry) {
      entries.add(entry);
      offset += entry.height + entry.gap;
    }

    // 1. Optional top '最近添加' section (up to 3 items, matching Windows 11).
    final recentTop = _recentInstalledApps.take(3).toList(growable: false);
    if (recentTop.isNotEmpty) {
      addEntry(const _AllAppsHeaderEntry(label: '最近添加'));
      for (final app in recentTop) {
        addEntry(_AllAppsAppEntry(app: app));
      }
    }

    // 2. Group apps sharing a non-empty folderName (>= 2 non-auxiliary items).
    final folderGroups = <String, List<StartMenuAppItem>>{};
    final folderDisplayNames = <String, String>{};
    for (final app in widget.data.apps) {
      if (app.folderName.isEmpty) continue;
      final key = app.folderName.toLowerCase();
      folderDisplayNames.putIfAbsent(key, () => app.folderName);
      folderGroups.putIfAbsent(key, () => <StartMenuAppItem>[]).add(app);
    }

    final qualifyingFolders = <String>{};
    for (final entry in folderGroups.entries) {
      final nonAuxCount = entry.value.where((a) => !a.isAuxiliary).length;
      if (nonAuxCount >= 2) {
        qualifyingFolders.add(entry.key);
      }
    }

    // Bucket items into '#' and 'A'..'Z', keeping apps and folders separate so
    // folders can be inserted in proper sorted position without breaking native
    // backend collation order of top-level apps.
    final bucketApps = <String, List<StartMenuAppItem>>{};
    final bucketFolders = <String, List<_AllAppsFolderEntry>>{};
    final emittedFolders = <String>{};

    for (final app in widget.data.apps) {
      final fKey = app.folderName.toLowerCase();
      if (fKey.isNotEmpty && qualifyingFolders.contains(fKey)) {
        if (emittedFolders.add(fKey)) {
          final folderName = folderDisplayNames[fKey]!;
          final children = List<StartMenuAppItem>.from(folderGroups[fKey]!)
            ..sort((a, b) {
              if (a.isAuxiliary != b.isAuxiliary) {
                return a.isAuxiliary ? 1 : -1;
              }
              return a.name.toLowerCase().compareTo(b.name.toLowerCase());
            });
          final bucket = _resolveFolderGroupKey(folderName, children);
          bucketFolders
              .putIfAbsent(bucket, () => <_AllAppsFolderEntry>[])
              .add(
                _AllAppsFolderEntry(
                  folderKey: fKey,
                  folderName: folderName,
                  children: children,
                  expanded: _expandedFolders.contains(fKey),
                ),
              );
        }
        continue;
      }

      if (app.isAuxiliary) continue;
      final bucket = app.normalizedGroupKey;
      bucketApps.putIfAbsent(bucket, () => <StartMenuAppItem>[]).add(app);
    }

    // 3. Emit sections in '#' then 'A'..'Z' order while tracking exact offsets.
    for (final bucket in _kAlphabetBuckets) {
      final apps = bucketApps[bucket] ?? const <StartMenuAppItem>[];
      final folders = bucketFolders[bucket] ?? const <_AllAppsFolderEntry>[];
      if (apps.isEmpty && folders.isEmpty) continue;

      final sortedApps = List<StartMenuAppItem>.from(apps);
      final hasBackendOrder = sortedApps.any((app) => app.groupKey.isNotEmpty);
      if (!hasBackendOrder) {
        sortedApps.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
      }

      final sortedFolders = List<_AllAppsFolderEntry>.from(folders)
        ..sort(
          (a, b) =>
              a.folderName.toLowerCase().compareTo(b.folderName.toLowerCase()),
        );

      final items = <Object>[...sortedApps];
      for (final folder in sortedFolders) {
        final folderLow = folder.folderName.toLowerCase();
        var insertIdx = items.length;
        for (var i = 0; i < items.length; i++) {
          final existing = items[i];
          final existingLow = existing is _AllAppsFolderEntry
              ? existing.folderName.toLowerCase()
              : (existing as StartMenuAppItem).name.toLowerCase();
          if (existingLow.compareTo(folderLow) > 0) {
            insertIdx = i;
            break;
          }
        }
        items.insert(insertIdx, folder);
      }

      availableBuckets.add(bucket);
      sectionOffsets[bucket] = offset;
      addEntry(
        _AllAppsHeaderEntry(
          label: bucket,
          jumpKey: bucket,
          clickable: true,
        ),
      );

      for (final item in items) {
        if (item is _AllAppsFolderEntry) {
          addEntry(item);
          if (item.expanded) {
            for (final child in item.children) {
              addEntry(_AllAppsAppEntry(app: child, indented: true));
            }
          }
        } else if (item is StartMenuAppItem) {
          addEntry(_AllAppsAppEntry(app: item));
        }
      }
    }

    return _AllAppsPlan(
      entries: entries,
      sectionOffsets: sectionOffsets,
      availableBuckets: availableBuckets,
    );
  }

  void _jumpToBucket(String bucket, _AllAppsPlan plan) {
    final targetOffset = plan.sectionOffsets[bucket] ?? 0.0;
    setState(() => _showLetterJumpGrid = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_allAppsScrollCtrl.hasClients) return;
      final clamped = targetOffset.clamp(
        0.0,
        _allAppsScrollCtrl.position.maxScrollExtent,
      );
      _allAppsScrollCtrl.animateTo(
        clamped,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _handlePowerTap(String id, {bool requiresConfirm = false}) {
    if (requiresConfirm && _confirmingPower != id) {
      setState(() => _confirmingPower = id);
      return;
    }
    widget.onPowerAction(id);
  }

  Widget _buildAtlasIcon({
    required int iconSlot,
    required int textureId,
    required int cols,
    required int rows,
    required double size,
    required String fallbackName,
    required Color fg,
  }) {
    if (textureId >= 0 &&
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
                textureId: textureId,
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

  Widget _buildStartAppIcon(StartMenuAppItem app, double size, Color fg) =>
      _buildAtlasIcon(
        iconSlot: app.iconSlot,
        textureId: widget.startMenuAtlasTextureId,
        cols: widget.startMenuAtlasCols,
        rows: widget.startMenuAtlasRows,
        size: size,
        fallbackName: app.name,
        fg: fg,
      );

  Widget _buildTaskbarPinnedIcon(int iconSlot, double size, String name, Color fg) =>
      _buildAtlasIcon(
        iconSlot: iconSlot,
        textureId: widget.iconAtlasTextureId,
        cols: widget.iconAtlasCols,
        rows: widget.iconAtlasRows,
        size: size,
        fallbackName: name,
        fg: fg,
      );

  Widget _buildLoadingView(Color subFg, Color accent) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2.2,
              color: accent,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '正在加载应用列表…',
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
        .where((w) => w.isPinned && (w.exePath.isNotEmpty || w.aumid.isNotEmpty))
        .toList(growable: false);
    final filtered = _filteredApps;
    final recentApps = _recentInstalledApps;
    final searching = _query.trim().isNotEmpty;
    final showLoading =
        (widget.isLoading || widget.data.isScanning) && widget.data.apps.isEmpty;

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
        padding: const EdgeInsets.fromLTRB(0, 16, 0, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top Liquid Glass Search Input (invariant child structure for IME safety)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Container(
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
                      key: const ValueKey('start_menu_search_input_slot'),
                      child: TextField(
                        key: const ValueKey('start_menu_search_text_field'),
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        style: TextStyle(
                          color: fg,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                        cursorColor: accent,
                        decoration: InputDecoration(
                          hintText: '搜索应用',
                          hintStyle: TextStyle(color: subFg, fontSize: 13),
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                        ),
                        onSubmitted: (_) {
                          if (_isComposing) return;
                          if (filtered.isNotEmpty) {
                            final idx = _selectedSearchIndex.clamp(
                              0,
                              filtered.length - 1,
                            );
                            _launchStartApp(filtered[idx]);
                          }
                        },
                      ),
                    ),
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _searchCtrl,
                      builder: (context, value, _) {
                        if (value.text.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _clearSearch,
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: subFg,
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Section header & view toggle
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                children: [
                  Text(
                    searching
                        ? '搜索结果 (${filtered.length})'
                        : (_showAllApps
                            ? '全部应用 ($_visibleAllAppsCount)'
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
                        onTap: () => setState(() {
                          _showAllApps = !_showAllApps;
                          _showLetterJumpGrid = false;
                        }),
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
            ),
            const SizedBox(height: 4),

            // Main grid / All Apps (with A–Z grouping & jump grid) / Search list.
            // Scrollable areas span the full panel width with internal 18px
            // horizontal and generous vertical padding so outer bubble lift
            // shadows and 2D jelly bulge never hit a tight ClipRect edge.
            Expanded(
              child: searching
                  ? _buildSearchResultsList(
                      items: filtered,
                      showLoading: showLoading,
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      accent: accent,
                    )
                  : (_showAllApps
                      ? _buildAllAppsView(
                          showLoading: showLoading,
                          isDark: isDark,
                          fg: fg,
                          subFg: subFg,
                          surfaceBg: surfaceBg,
                          surfaceBorder: surfaceBorder,
                          accent: accent,
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: _buildPinnedGrid(
                                pinnedItems: pinnedItems,
                                fallbackApps: widget.data.apps,
                                showLoading: showLoading,
                                isDark: isDark,
                                fg: fg,
                                subFg: subFg,
                                accent: accent,
                              ),
                            ),
                            if (recentApps.isNotEmpty) ...[
                              Container(
                                height: 0.8,
                                margin: const EdgeInsets.fromLTRB(
                                  18,
                                  0,
                                  18,
                                  8,
                                ),
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.08)
                                    : const Color(0xFF0F172A)
                                        .withValues(alpha: 0.07),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                ),
                                child: _buildRecentInstalledSection(
                                  items: recentApps,
                                  isDark: isDark,
                                  fg: fg,
                                  subFg: subFg,
                                ),
                              ),
                            ],
                          ],
                        )),
            ),

            // Bottom divider + User & Power bar
            Container(
              height: 0.8,
              margin: const EdgeInsets.fromLTRB(18, 6, 18, 10),
              color: isDark
                  ? Colors.white.withValues(alpha: 0.10)
                  : const Color(0xFF0F172A).withValues(alpha: 0.08),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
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
                  LiquidBubbleSurface(
                    controller: _powerBubbleCtrl,
                    isDarkGlass: isDark,
                    preset: LiquidBubblePreset.segmentedPill,
                    clampToSurface: false,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _StartFooterIcon(
                          id: 'lock',
                          icon: Icons.lock_outline_rounded,
                          label: '锁定',
                          fg: subFg,
                          onTap: () => _handlePowerTap('lock'),
                        ),
                        const SizedBox(width: 4),
                        _StartFooterIcon(
                          id: 'sleep',
                          icon: Icons.bedtime_outlined,
                          label: '睡眠',
                          fg: subFg,
                          onTap: () => _handlePowerTap('sleep'),
                        ),
                        const SizedBox(width: 4),
                        _StartFooterIcon(
                          id: 'restart',
                          icon: Icons.restart_alt_rounded,
                          label: _confirmingPower ==
                                  (widget.updatePending
                                      ? 'updateAndRestart'
                                      : 'restart')
                              ? '确认?'
                              : (widget.updatePending ? '更新并重启' : '重启'),
                          fg: _confirmingPower ==
                                  (widget.updatePending
                                      ? 'updateAndRestart'
                                      : 'restart')
                              ? const Color(0xFFFF9F0A)
                              : (widget.updatePending
                                  ? const Color(0xFFFF9F0A)
                                  : subFg),
                          activeHighlight: _confirmingPower ==
                              (widget.updatePending
                                  ? 'updateAndRestart'
                                  : 'restart'),
                          onTap: () => _handlePowerTap(
                            widget.updatePending
                                ? 'updateAndRestart'
                                : 'restart',
                            requiresConfirm: true,
                          ),
                        ),
                        const SizedBox(width: 4),
                        _StartFooterIcon(
                          id: 'shutdown',
                          icon: Icons.power_settings_new_rounded,
                          label: _confirmingPower ==
                                  (widget.updatePending
                                      ? 'updateAndShutdown'
                                      : 'shutdown')
                              ? '确认?'
                              : (widget.updatePending ? '更新并关机' : '关机'),
                          fg: _confirmingPower ==
                                  (widget.updatePending
                                      ? 'updateAndShutdown'
                                      : 'shutdown')
                              ? const Color(0xFFFF453A)
                              : (widget.updatePending
                                  ? const Color(0xFFFF9F0A)
                                  : subFg),
                          activeHighlight: _confirmingPower ==
                              (widget.updatePending
                                  ? 'updateAndShutdown'
                                  : 'shutdown'),
                          destructive: true,
                          onTap: () => _handlePowerTap(
                            widget.updatePending
                                ? 'updateAndShutdown'
                                : 'shutdown',
                            requiresConfirm: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    return KeyboardListener(
      focusNode: _keyboardFocus,
      onKeyEvent: (event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            !_isComposing) {
          if (_showLetterJumpGrid) {
            setState(() => _showLetterJumpGrid = false);
          } else {
            widget.onDismiss();
          }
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
    required bool showLoading,
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    final usePinned = pinnedItems.isNotEmpty;
    final visibleFallback = usePinned
        ? const <StartMenuAppItem>[]
        : fallbackApps
            .where((a) => !a.isAuxiliary && a.hasLaunchTarget)
            .take(15)
            .toList(growable: false);
    final count = usePinned ? pinnedItems.length : visibleFallback.length;

    if (count == 0) {
      if (showLoading) {
        return _buildLoadingView(subFg, accent);
      }
      return Center(
        child: Text(
          '暂无固定应用',
          style: TextStyle(
            color: fg.withValues(alpha: 0.55),
            fontSize: 12.5,
          ),
        ),
      );
    }

    return ClipRect(
      child: LiquidBubbleSurface(
        controller: _pinnedBubbleCtrl,
        isDarkGlass: isDark,
        preset: LiquidBubblePreset.appTile,
        clampToSurface: false,
        child: GridView.builder(
          controller: _pinnedScrollCtrl,
          padding: const EdgeInsets.fromLTRB(18, 6, 18, 14),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 5,
            mainAxisSpacing: 6,
            crossAxisSpacing: 8,
            childAspectRatio: 1.04,
          ),
          itemCount: count,
          itemBuilder: (context, idx) {
            if (usePinned) {
              final w = pinnedItems[idx];
              final name = _resolvePinnedDisplayName(w);
              return _StartGridTile(
                id: 'pin_${w.effectiveGroupKey}_$idx',
                name: name,
                fg: fg,
                icon: _buildTaskbarPinnedIcon(w.iconSlot, 30, name, fg),
                onTap: () => _launchPinnedWindow(w, name),
              );
            }
            final app = visibleFallback[idx];
            return _StartGridTile(
              id: 'fb_${app.effectiveId}_$idx',
              name: app.name,
              fg: fg,
              icon: _buildStartAppIcon(app, 30, fg),
              onTap: () => _launchStartApp(app),
            );
          },
        ),
      ),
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

    Widget buildRow(List<StartMenuAppItem> pair, int rowOffset) {
      return Row(
        children: [
          Expanded(
            child: _RecentAppTile(
              id: 'recent_${pair[0].effectiveId}_$rowOffset',
              name: pair[0].name,
              subtitle: _formatInstallSubtitle(pair[0].installedTime),
              isDark: isDark,
              fg: fg,
              subFg: subFg,
              icon: _buildStartAppIcon(pair[0], 26, fg),
              onTap: () => _launchStartApp(pair[0]),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: pair.length > 1
                ? _RecentAppTile(
                    id: 'recent_${pair[1].effectiveId}_${rowOffset + 1}',
                    name: pair[1].name,
                    subtitle: _formatInstallSubtitle(pair[1].installedTime),
                    isDark: isDark,
                    fg: fg,
                    subFg: subFg,
                    icon: _buildStartAppIcon(pair[1], 26, fg),
                    onTap: () => _launchStartApp(pair[1]),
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
            '最近安装',
            style: TextStyle(
              color: fg,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        LiquidBubbleSurface(
          controller: _recentBubbleCtrl,
          isDarkGlass: isDark,
          preset: LiquidBubblePreset.cardTile,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (row1.isNotEmpty) buildRow(row1, 0),
              if (row2.isNotEmpty) ...[
                const SizedBox(height: 6),
                buildRow(row2, 2),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAllAppsView({
    required bool showLoading,
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color surfaceBg,
    required Color surfaceBorder,
    required Color accent,
  }) {
    if (showLoading) {
      return _buildLoadingView(subFg, accent);
    }

    final plan = _buildAllAppsPlan();
    if (plan.entries.isEmpty) {
      return Center(
        child: Text(
          '未找到匹配的应用',
          style: TextStyle(color: subFg, fontSize: 13),
        ),
      );
    }

    if (_showLetterJumpGrid) {
      return _buildLetterJumpGrid(
        plan: plan,
        isDark: isDark,
        fg: fg,
        subFg: subFg,
        surfaceBg: surfaceBg,
        surfaceBorder: surfaceBorder,
        accent: accent,
      );
    }

    return ClipRect(
      child: LiquidBubbleSurface(
        controller: _allAppsBubbleCtrl,
        isDarkGlass: isDark,
        preset: LiquidBubblePreset.textRow,
        clampToSurface: false,
        child: Scrollbar(
          controller: _allAppsScrollCtrl,
          thickness: 4.0,
          radius: const Radius.circular(999),
          child: ListView.builder(
            controller: _allAppsScrollCtrl,
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 16),
            itemCount: plan.entries.length,
            itemBuilder: (context, idx) {
              final entry = plan.entries[idx];
              Widget row;
              switch (entry) {
                case _AllAppsHeaderEntry():
                  row = _StartSectionHeader(
                    id: 'hdr_${entry.label}_$idx',
                    label: entry.label,
                    clickable: entry.clickable,
                    fg: fg,
                    subFg: subFg,
                    accent: accent,
                    onTap: entry.clickable
                        ? () => setState(() => _showLetterJumpGrid = true)
                        : null,
                  );
                case _AllAppsFolderEntry():
                  row = _StartFolderRow(
                    id: 'fld_${entry.folderKey}',
                    folderName: entry.folderName,
                    itemCount: entry.children.length,
                    expanded: entry.expanded,
                    isDark: isDark,
                    fg: fg,
                    subFg: subFg,
                    onToggle: () => setState(() {
                      if (_expandedFolders.contains(entry.folderKey)) {
                        _expandedFolders.remove(entry.folderKey);
                      } else {
                        _expandedFolders.add(entry.folderKey);
                      }
                    }),
                  );
                case _AllAppsAppEntry():
                  final app = entry.app;
                  final canPin = _canPinStartApp(app);
                  row = Padding(
                    padding: EdgeInsets.only(left: entry.indented ? 18.0 : 0.0),
                    child: _StartListRow(
                      id: 'app_${app.effectiveId}_$idx',
                      name: app.name,
                      height: entry.height,
                      fg: fg,
                      accent: accent,
                      highlighted: false,
                      icon: _buildStartAppIcon(
                        app,
                        entry.indented ? 20 : 22,
                        fg,
                      ),
                      canPin: canPin,
                      onTap: () => _launchStartApp(app),
                      onPin: canPin ? () => _pinStartApp(app) : null,
                    ),
                  );
              }

              return Padding(
                padding: EdgeInsets.only(bottom: entry.gap),
                child: SizedBox(height: entry.height, child: row),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildLetterJumpGrid({
    required _AllAppsPlan plan,
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color surfaceBg,
    required Color surfaceBorder,
    required Color accent,
  }) {
    final pillBase = isDark ? Colors.white : const Color(0xFF0F172A);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _showLetterJumpGrid = false),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: surfaceBg,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: surfaceBorder, width: 0.75),
                      ),
                      child: Text(
                        '返回',
                        style: TextStyle(
                          color: fg,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: LiquidBubbleSurface(
              controller: _letterBubbleCtrl,
              isDarkGlass: isDark,
              preset: LiquidBubblePreset.iconGrid,
              child: GridView.builder(
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 7,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 1.18,
                ),
                itemCount: _kAlphabetBuckets.length,
                itemBuilder: (context, idx) {
                  final bucket = _kAlphabetBuckets[idx];
                  final available = plan.availableBuckets.contains(bucket);
                  return _LetterJumpTile(
                    label: bucket,
                    available: available,
                    isDark: isDark,
                    fg: fg,
                    accent: accent,
                    pillBase: pillBase,
                    onTap: available ? () => _jumpToBucket(bucket, plan) : null,
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchResultsList({
    required List<StartMenuAppItem> items,
    required bool showLoading,
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    if (showLoading) {
      return _buildLoadingView(subFg, accent);
    }
    if (items.isEmpty) {
      return Center(
        child: Text(
          '未找到匹配的应用',
          style: TextStyle(color: subFg, fontSize: 13),
        ),
      );
    }

    final safeSelected = _selectedSearchIndex.clamp(0, items.length - 1);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSearchRestingBubble());
    return ClipRect(
      child: LiquidBubbleSurface(
        controller: _searchBubbleCtrl,
        isDarkGlass: isDark,
        preset: LiquidBubblePreset.textRow,
        clampToSurface: false,
        child: Scrollbar(
          controller: _searchScrollCtrl,
          thickness: 4.0,
          radius: const Radius.circular(999),
          child: ListView.builder(
            controller: _searchScrollCtrl,
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 16),
            itemExtent: _searchRowExtent,
            itemCount: items.length,
            itemBuilder: (context, idx) {
              final app = items[idx];
              final canPin = _canPinStartApp(app);
              return Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: _StartListRow(
                  id: 'search_${app.effectiveId}_$idx',
                  name: app.name,
                  height: 38.0,
                  fg: fg,
                  accent: accent,
                  highlighted: idx == safeSelected,
                  icon: _buildStartAppIcon(app, 22, fg),
                  canPin: canPin,
                  onTap: () => _launchStartApp(app),
                  onPin: canPin ? () => _pinStartApp(app) : null,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _StartSectionHeader extends StatefulWidget {
  const _StartSectionHeader({
    required this.id,
    required this.label,
    required this.clickable,
    required this.fg,
    required this.subFg,
    required this.accent,
    this.onTap,
  });

  final String id;
  final String label;
  final bool clickable;
  final Color fg;
  final Color subFg;
  final Color accent;
  final VoidCallback? onTap;

  @override
  State<_StartSectionHeader> createState() => _StartSectionHeaderState();
}

class _StartSectionHeaderState extends State<_StartSectionHeader> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final pill = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: widget.clickable ? 8 : 6,
        vertical: 3,
      ),
      child: Text(
        widget.label,
        style: TextStyle(
          color: widget.clickable
              ? (_hovered ? widget.accent : widget.fg)
              : widget.subFg,
          fontSize: widget.clickable ? 12.5 : 11.5,
          fontWeight: FontWeight.w700,
          height: 1.1,
        ),
      ),
    );

    if (!widget.clickable || widget.onTap == null) {
      return Align(alignment: Alignment.centerLeft, child: pill);
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: LiquidBubbleItem(
        id: widget.id,
        borderRadius: 8.0,
        onHoverChanged: (v) => setState(() => _hovered = v),
        onTap: widget.onTap,
        child: pill,
      ),
    );
  }
}

class _StartFolderRow extends StatelessWidget {
  const _StartFolderRow({
    required this.id,
    required this.folderName,
    required this.itemCount,
    required this.expanded,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.onToggle,
  });

  final String id;
  final String folderName;
  final int itemCount;
  final bool expanded;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final pillBase = isDark ? Colors.white : const Color(0xFF0F172A);
    final bg = expanded
        ? pillBase.withValues(alpha: isDark ? 0.06 : 0.04)
        : Colors.transparent;

    return LiquidBubbleItem(
      id: id,
      borderRadius: 11.0,
      onTap: onToggle,
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Row(
          children: [
            Icon(
              expanded ? Icons.folder_open_rounded : Icons.folder_rounded,
              size: 21,
              color: const Color(0xFFF59E0B),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                folderName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 12.8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              '$itemCount',
              style: TextStyle(
                color: subFg.withValues(alpha: 0.78),
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 4),
            AnimatedRotation(
              turns: expanded ? 0.5 : 0.0,
              duration: const Duration(milliseconds: 140),
              child: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 16,
                color: subFg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LetterJumpTile extends StatefulWidget {
  const _LetterJumpTile({
    required this.label,
    required this.available,
    required this.isDark,
    required this.fg,
    required this.accent,
    required this.pillBase,
    this.onTap,
  });

  final String label;
  final bool available;
  final bool isDark;
  final Color fg;
  final Color accent;
  final Color pillBase;
  final VoidCallback? onTap;

  @override
  State<_LetterJumpTile> createState() => _LetterJumpTileState();
}

class _LetterJumpTileState extends State<_LetterJumpTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = !widget.available
        ? Colors.transparent
        : widget.pillBase.withValues(alpha: widget.isDark ? 0.08 : 0.05);
    final textColor = !widget.available
        ? widget.fg.withValues(alpha: 0.26)
        : (_hovered ? widget.accent : widget.fg);

    final tile = Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        widget.label,
        style: TextStyle(
          color: textColor,
          fontSize: 15,
          fontWeight: widget.available ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );

    if (!widget.available || widget.onTap == null) {
      return tile;
    }
    return LiquidBubbleItem(
      id: 'letter_${widget.label}',
      borderRadius: 12.0,
      tintColor: widget.accent.withValues(alpha: widget.isDark ? 0.24 : 0.14),
      hoverScale: 1.08,
      onHoverChanged: (v) => setState(() => _hovered = v),
      onTap: widget.onTap,
      child: tile,
    );
  }
}

class _StartGridTile extends StatefulWidget {
  const _StartGridTile({
    required this.id,
    required this.name,
    required this.fg,
    required this.icon,
    required this.onTap,
  });

  final String id;
  final String name;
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
    return LiquidBubbleItem(
      id: widget.id,
      borderRadius: 14.0,
      // Expand bubble slightly outward while keeping generous 10px horizontal
      // label inset so long app names sit >=12px clear of the curved meniscus
      // lip (eliminating dark-glyph edge-refraction smears) and only the icon
      // lifts smoothly on hover.
      expansion: const EdgeInsets.symmetric(horizontal: 2.0, vertical: 1.0),
      onHoverChanged: (v) => setState(() => _hovered = v),
      onTap: widget.onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedScale(
              scale: _hovered ? 1.08 : 1.0,
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              child: widget.icon,
            ),
            const SizedBox(height: 6),
            Text(
              widget.name,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: widget.fg,
                fontSize: 10.8,
                fontWeight: FontWeight.w500,
                height: 1.16,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecentAppTile extends StatelessWidget {
  const _RecentAppTile({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.isDark,
    required this.fg,
    required this.subFg,
    required this.icon,
    required this.onTap,
  });

  final String id;
  final String name;
  final String subtitle;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final Widget icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pillBase = isDark ? Colors.white : const Color(0xFF0F172A);
    return LiquidBubbleItem(
      id: id,
      borderRadius: 12.0,
      onTap: onTap,
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: pillBase.withValues(alpha: isDark ? 0.04 : 0.03),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            icon,
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: subFg,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        height: 1.1,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StartListRow extends StatefulWidget {
  const _StartListRow({
    required this.id,
    required this.name,
    required this.fg,
    required this.accent,
    required this.highlighted,
    required this.icon,
    required this.canPin,
    required this.onTap,
    this.height = 38,
    this.onPin,
  });

  final String id;
  final String name;
  final double height;
  final Color fg;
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
    return LiquidBubbleItem(
      id: widget.id,
      borderRadius: 11.0,
      tintColor:
          widget.highlighted ? widget.accent.withValues(alpha: 0.18) : null,
      onHoverChanged: (v) => setState(() => _hovered = v),
      onTap: widget.onTap,
      child: SizedBox(
        height: widget.height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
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
                    fontWeight: (widget.highlighted || _hovered)
                        ? FontWeight.w600
                        : FontWeight.w500,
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
    required this.id,
    required this.icon,
    required this.label,
    required this.fg,
    required this.onTap,
    this.activeHighlight = false,
    this.destructive = false,
  });

  final String id;
  final IconData icon;
  final String label;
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

    return LiquidBubbleItem(
      id: widget.id,
      borderRadius: 10.0,
      destructive: widget.destructive,
      tintColor:
          widget.activeHighlight ? widget.fg.withValues(alpha: 0.18) : null,
      onHoverChanged: (v) => setState(() => _hovered = v),
      onTap: widget.onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: widget.activeHighlight
              ? widget.fg.withValues(alpha: 0.18)
              : Colors.transparent,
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
    );
  }
}
