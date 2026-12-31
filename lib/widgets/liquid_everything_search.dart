import 'dart:async';

import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_motion.dart';
import 'app_tab_item.dart';
import 'liquid_bubble_lens.dart';
import 'liquid_popup_surface.dart';

enum EverythingSearchFilter {
  all('all', '全部'),
  apps('apps', '应用'),
  folders('folders', '文件夹'),
  docs('docs', '文档'),
  images('images', '图片'),
  videos('videos', '视频');

  const EverythingSearchFilter(this.id, this.label);

  final String id;
  final String label;
}

enum EverythingSearchSort {
  runCount('runCount', '频率优先'),
  dateModified('dateModified', '最近修改'),
  name('name', '按名称');

  const EverythingSearchSort(this.id, this.label);

  final String id;
  final String label;

  EverythingSearchSort get next {
    final idx = (index + 1) % values.length;
    return values[idx];
  }
}

enum _ResultIconAtlas {
  taskbar,
  startMenu,
  search,
}

class _UnifiedResultEntry {
  const _UnifiedResultEntry({
    required this.title,
    required this.subtitle,
    required this.fullPath,
    required this.isApp,
    required this.isFolder,
    required this.iconSlot,
    required this.atlas,
    this.startApp,
    this.sizeBytes = -1,
    this.modifiedSec = 0,
  });

  final String title;
  final String subtitle;
  final String fullPath;
  final bool isApp;
  final bool isFolder;
  final int iconSlot;
  final _ResultIconAtlas atlas;
  final StartMenuAppItem? startApp;
  final int sizeBytes;
  final int modifiedSec;

  bool get hasFilesystemPath => fullPath.isNotEmpty;
}

/// Spotlight-inspired iOS 27 Liquid Glass Everything search popup.
///
/// Combines instant 0 ms local Start Menu app matching with asynchronous
/// native Everything IPC2 full-disk file/folder search, rendered over the
/// single-pass [LiquidPopupShell] glass plate with isolated 8×8 search icons
/// and dedicated Start Menu / taskbar icon atlases.
class LiquidEverythingSearch extends StatefulWidget {
  const LiquidEverythingSearch({
    required this.isDarkGlass,
    required this.startMenuData,
    required this.pinnedWindows,
    required this.everythingStatus,
    required this.searchResponse,
    required this.recentQueries,
    required this.iconAtlasTextureId,
    required this.iconAtlasCols,
    required this.iconAtlasRows,
    required this.searchAtlasTextureId,
    required this.searchAtlasCols,
    required this.searchAtlasRows,
    required this.onQueryChanged,
    required this.onOpenPath,
    required this.onRevealPath,
    required this.onLaunchEverything,
    required this.onOpenInEverything,
    required this.onDismiss,
    this.startMenuAtlasTextureId = -1,
    this.startMenuAtlasCols = 24,
    this.startMenuAtlasRows = 24,
    this.onLaunchStartApp,
    this.glassSettings,
    this.targetWidth,
    this.targetHeight,
    this.targetRadius,
    this.autoFocusSearch = true,
    super.key,
  });

  static const double panelWidth = 620.0;
  static const double panelHeight = 468.0;
  static const double panelRadius = 24.0;

  final bool isDarkGlass;
  final LiquidGlassSettings? glassSettings;
  final double? targetWidth;
  final double? targetHeight;
  final double? targetRadius;
  final StartMenuData startMenuData;
  final List<AppWindowItem> pinnedWindows;
  final EverythingStatus everythingStatus;
  final EverythingSearchResponse searchResponse;
  final List<String> recentQueries;
  final int iconAtlasTextureId;
  final int iconAtlasCols;
  final int iconAtlasRows;
  final int startMenuAtlasTextureId;
  final int startMenuAtlasCols;
  final int startMenuAtlasRows;
  final int searchAtlasTextureId;
  final int searchAtlasCols;
  final int searchAtlasRows;
  final void Function(String query, String filter, String sort) onQueryChanged;
  final void Function(String path, String queryToRecord) onOpenPath;
  final void Function(StartMenuAppItem app, String queryToRecord)?
      onLaunchStartApp;
  final ValueChanged<String> onRevealPath;
  final VoidCallback onLaunchEverything;
  final ValueChanged<String> onOpenInEverything;
  final VoidCallback onDismiss;
  final bool autoFocusSearch;

  @override
  State<LiquidEverythingSearch> createState() => _LiquidEverythingSearchState();
}

class _LiquidEverythingSearchState extends State<LiquidEverythingSearch> {
  static const double _rowExtent = 48.0;

  final TextEditingController _searchCtrl = TextEditingController();
  late final FocusNode _searchFocus = FocusNode(onKeyEvent: _handleKeyEvent);
  late final FocusNode _panelFocus = FocusNode(
    skipTraversal: true,
    canRequestFocus: false,
    onKeyEvent: _handleFallbackKeyEvent,
  );
  final ScrollController _scrollCtrl = ScrollController();
  final LiquidBubbleController _filterBubbleCtrl = LiquidBubbleController();
  final LiquidBubbleController _quickBubbleCtrl = LiquidBubbleController();
  final LiquidBubbleController _recentBubbleCtrl = LiquidBubbleController();
  final LiquidBubbleController _resultsBubbleCtrl = LiquidBubbleController();
  final Map<EverythingSearchFilter, GlobalKey> _filterKeys = {
    for (final f in EverythingSearchFilter.values) f: GlobalKey(),
  };

  String _query = '';
  EverythingSearchFilter _filter = EverythingSearchFilter.all;
  EverythingSearchSort _sort = EverythingSearchSort.runCount;
  int _selectedIndex = 0;
  int? _hoveredIndex;
  bool _searching = false;
  Timer? _debounce;
  Timer? _copyBannerTimer;
  String? _copiedPathNotice;

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(_handleControllerChanged);
    _scrollCtrl.addListener(_syncResultRestingBubble);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        if (widget.autoFocusSearch) {
          _searchFocus.requestFocus();
        }
        _syncFilterRestingBubble();
      }
    });
  }

  @override
  void didUpdateWidget(covariant LiquidEverythingSearch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.searchResponse.requestId != oldWidget.searchResponse.requestId ||
        widget.searchResponse.query != oldWidget.searchResponse.query) {
      if (widget.searchResponse.query.trim() == _query.trim()) {
        _searching = false;
      }
      final len = _buildUnifiedResults().length;
      if (_selectedIndex >= len) {
        _selectedIndex = len > 0 ? len - 1 : 0;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _syncResultRestingBubble();
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _copyBannerTimer?.cancel();
    _searchCtrl.removeListener(_handleControllerChanged);
    _scrollCtrl.removeListener(_syncResultRestingBubble);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _panelFocus.dispose();
    _scrollCtrl.dispose();
    _filterBubbleCtrl.dispose();
    _quickBubbleCtrl.dispose();
    _recentBubbleCtrl.dispose();
    _resultsBubbleCtrl.dispose();
    super.dispose();
  }

  void _syncFilterRestingBubble() {
    if (!mounted) return;
    final ctx = _filterKeys[_filter]?.currentContext;
    if (ctx == null) return;
    final rect = _filterBubbleCtrl.resolveRectForContext(ctx);
    if (rect == null || rect.isEmpty) return;
    _filterBubbleCtrl.setRestingTarget(
      LiquidBubbleTarget(
        rect: rect,
        borderRadius: 999.0,
        tintColor: const Color(0xFF0A84FF),
        restingOnly: true,
      ),
    );
  }

  void _syncResultRestingBubble() {
    if (!mounted) return;
    if (_query.trim().isEmpty) {
      _resultsBubbleCtrl.setRestingTarget(null);
      return;
    }
    final results = _buildUnifiedResults();
    if (results.isEmpty) {
      _resultsBubbleCtrl.setRestingTarget(null);
      return;
    }
    final surfaceObj =
        _resultsBubbleCtrl.surfaceKey.currentContext?.findRenderObject();
    if (surfaceObj is! RenderBox || !surfaceObj.hasSize) return;
    final safeIdx = _selectedIndex.clamp(0, results.length - 1);
    final scrollOffset = _scrollCtrl.hasClients ? _scrollCtrl.offset : 0.0;
    const padH = 16.0;
    const padTop = 6.0;
    final top = padTop + safeIdx * _rowExtent - scrollOffset + 1.5;
    const rowH = _rowExtent - 3.0;
    if (top + rowH <= 0 || top >= surfaceObj.size.height) {
      _resultsBubbleCtrl.setRestingTarget(null);
      return;
    }
    final rowW =
        (surfaceObj.size.width - padH * 2.0).clamp(0.0, double.infinity);
    _resultsBubbleCtrl.setRestingTarget(
      LiquidBubbleTarget(
        rect: Rect.fromLTWH(padH, top, rowW, rowH),
        borderRadius: 12.0,
        tintColor: const Color(0xFF0A84FF)
            .withValues(alpha: widget.isDarkGlass ? 0.22 : 0.14),
        restingOnly: true,
      ),
    );
  }

  bool get _everythingOnline =>
      widget.everythingStatus.running || widget.searchResponse.everythingRunning;

  void _handleControllerChanged() {
    final val = _searchCtrl.value;
    // Wait until CJK/Pinyin IME composition commits before dispatching IPC
    // queries or triggering full-panel rebuilds, preventing broken preedit
    // strings (e.g. "ni'hao") and preserving active IME state cleanly.
    if (val.isComposingRangeValid) {
      return;
    }
    if (val.text == _query) {
      return;
    }
    _query = val.text;
    _dispatchQuery();
  }

  void _dispatchQuery({bool immediate = false}) {
    _debounce?.cancel();
    final trimmed = _query.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _searching = false;
        _selectedIndex = 0;
      });
      widget.onQueryChanged('', _filter.id, _sort.id);
      return;
    }

    setState(() {
      _searching = true;
      _selectedIndex = 0;
    });

    if (immediate) {
      widget.onQueryChanged(trimmed, _filter.id, _sort.id);
    } else {
      _debounce = Timer(const Duration(milliseconds: 65), () {
        if (!mounted) return;
        widget.onQueryChanged(trimmed, _filter.id, _sort.id);
      });
    }
  }

  void _setQueryText(String next, {bool immediate = false}) {
    _query = next;
    _searchCtrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
      composing: TextRange.empty,
    );
    _dispatchQuery(immediate: immediate);
    _searchFocus.requestFocus();
  }

  void _setFilter(EverythingSearchFilter next) {
    if (_filter == next) return;
    setState(() {
      _filter = next;
      _selectedIndex = 0;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncFilterRestingBubble());
    if (_query.trim().isNotEmpty) {
      _dispatchQuery(immediate: true);
    }
    _searchFocus.requestFocus();
  }

  void _cycleSort() {
    setState(() {
      _sort = _sort.next;
      _selectedIndex = 0;
    });
    if (_query.trim().isNotEmpty) {
      _dispatchQuery(immediate: true);
    }
    _searchFocus.requestFocus();
  }

  void _copyFullPath(String path) {
    if (path.isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: path)));
    _copyBannerTimer?.cancel();
    setState(() => _copiedPathNotice = '已复制路径到剪贴板');
    _copyBannerTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        setState(() => _copiedPathNotice = null);
      }
    });
  }

  void _openEntry(_UnifiedResultEntry entry, String queryToRecord) {
    if (entry.isApp && entry.startApp != null && widget.onLaunchStartApp != null) {
      widget.onLaunchStartApp!(entry.startApp!, queryToRecord);
      return;
    }
    if (entry.fullPath.isNotEmpty) {
      widget.onOpenPath(entry.fullPath, queryToRecord);
    }
  }

  void _revealEntry(_UnifiedResultEntry entry) {
    if (!entry.hasFilesystemPath) return;
    widget.onRevealPath(entry.fullPath);
  }

  List<_UnifiedResultEntry> _buildUnifiedResults() {
    final trimmed = _query.trim();
    if (trimmed.isEmpty) return const [];

    final qLower = trimmed.toLowerCase();
    final tokens = qLower
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);

    final results = <_UnifiedResultEntry>[];
    final seenKeys = <String>{};

    // 1. Instant 0 ms local Start Menu app hits when filter allows apps.
    if (_filter == EverythingSearchFilter.all ||
        _filter == EverythingSearchFilter.apps) {
      final matchedApps = <(int score, StartMenuAppItem app)>[];
      for (final app in widget.startMenuData.apps) {
        if (!app.hasLaunchTarget) continue;
        final nameLow = app.name.toLowerCase();
        final aliasesLow = app.searchAliases.toLowerCase();
        final folderLow = app.folderName.toLowerCase();
        final stemLow = app.executableStem.toLowerCase();
        final combined = '$nameLow $aliasesLow $folderLow $stemLow';
        if (tokens.every(combined.contains)) {
          int score;
          if (nameLow == qLower) {
            score = 0;
          } else if (nameLow.startsWith(qLower)) {
            score = 1;
          } else if (nameLow.contains(qLower)) {
            score = 2;
          } else if (aliasesLow.contains(qLower) || stemLow.contains(qLower)) {
            score = 3;
          } else {
            score = 4;
          }
          if (app.isAuxiliary) score += 10;
          matchedApps.add((score, app));
        }
      }
      matchedApps.sort((a, b) {
        final c = a.$1.compareTo(b.$1);
        if (c != 0) return c;
        return a.$2.name.toLowerCase().compareTo(b.$2.name.toLowerCase());
      });

      final cap = _filter == EverythingSearchFilter.apps ? 10 : 4;
      for (final entry in matchedApps.take(cap)) {
        final app = entry.$2;
        final launchPath = app.effectiveLaunchPath;
        final dedupKey = app.effectivePinId.toLowerCase();
        if (dedupKey.isNotEmpty && !seenKeys.add(dedupKey)) continue;
        if (launchPath.isNotEmpty) {
          seenKeys.add(launchPath.toLowerCase());
        }
        if (app.targetPath.isNotEmpty) {
          seenKeys.add(app.targetPath.toLowerCase());
        }
        results.add(
          _UnifiedResultEntry(
            title: app.name,
            subtitle: app.targetPath.isNotEmpty
                ? app.targetPath
                : (app.folderName.isNotEmpty ? app.folderName : '已安装应用'),
            fullPath: launchPath,
            isApp: true,
            isFolder: false,
            iconSlot: app.iconSlot,
            atlas: _ResultIconAtlas.startMenu,
            startApp: app,
          ),
        );
      }
    }

    // 2. Live Everything IPC2 results (only when response matches current query).
    if (widget.searchResponse.query.trim() == trimmed) {
      for (final item in widget.searchResponse.items) {
        final low = item.fullPath.toLowerCase();
        if (seenKeys.contains(low)) continue;
        seenKeys.add(low);
        results.add(
          _UnifiedResultEntry(
            title: item.name,
            subtitle: item.parentPath.isNotEmpty ? item.parentPath : item.fullPath,
            fullPath: item.fullPath,
            isApp: false,
            isFolder: item.isFolder,
            iconSlot: item.iconSlot,
            atlas: _ResultIconAtlas.search,
            sizeBytes: item.sizeBytes,
            modifiedSec: item.modifiedSec,
          ),
        );
      }
    }

    return results;
  }

  List<_UnifiedResultEntry> _buildQuickLaunchApps() {
    final quick = <_UnifiedResultEntry>[];
    final seen = <String>{};

    for (final w in widget.pinnedWindows) {
      if (!w.isPinned || (w.exePath.isEmpty && w.aumid.isEmpty)) continue;
      final useAumidLaunch =
          w.aumid.contains('!') || (w.aumid.isNotEmpty && w.exePath.isEmpty);
      final key = (useAumidLaunch
              ? w.aumid
              : (w.exePath.isNotEmpty ? w.exePath : w.aumid))
          .toLowerCase();
      if (!seen.add(key)) continue;
      quick.add(
        _UnifiedResultEntry(
          title: w.displayAppName,
          subtitle: !useAumidLaunch && w.exePath.isNotEmpty
              ? w.exePath
              : '已安装应用',
          fullPath: useAumidLaunch ? '' : w.exePath,
          isApp: true,
          isFolder: false,
          iconSlot: w.iconSlot,
          atlas: _ResultIconAtlas.taskbar,
          startApp: useAumidLaunch
              ? StartMenuAppItem(
                  name: w.displayAppName,
                  aumid: w.aumid,
                  launchType: 'uwp',
                )
              : null,
        ),
      );
      if (quick.length >= 8) return quick;
    }

    for (final app in widget.startMenuData.apps) {
      if (!app.hasLaunchTarget || app.isAuxiliary) continue;
      final path = app.effectiveLaunchPath;
      final key = (app.targetPath.isNotEmpty
              ? app.targetPath
              : (path.isNotEmpty ? path : app.effectivePinId))
          .toLowerCase();
      if (!seen.add(key)) continue;
      quick.add(
        _UnifiedResultEntry(
          title: app.name,
          subtitle: app.targetPath.isNotEmpty
              ? app.targetPath
              : (path.isNotEmpty ? path : '已安装应用'),
          fullPath: path,
          isApp: true,
          isFolder: false,
          iconSlot: app.iconSlot,
          atlas: _ResultIconAtlas.startMenu,
          startApp: app,
        ),
      );
      if (quick.length >= 8) break;
    }
    return quick;
  }

  void _ensureSelectedVisible(int index) {
    if (!_scrollCtrl.hasClients) return;
    final targetTop = index * _rowExtent;
    final targetBottom = targetTop + _rowExtent;
    final viewportTop = _scrollCtrl.offset;
    final viewportBottom = viewportTop + _scrollCtrl.position.viewportDimension;
    if (targetTop < viewportTop) {
      _scrollCtrl.animateTo(
        targetTop.clamp(0.0, _scrollCtrl.position.maxScrollExtent),
        duration: const Duration(milliseconds: 110),
        curve: PrismMotion.decelerate,
      );
    } else if (targetBottom > viewportBottom) {
      final next =
          (targetBottom - _scrollCtrl.position.viewportDimension).clamp(
        0.0,
        _scrollCtrl.position.maxScrollExtent,
      );
      _scrollCtrl.animateTo(
        next,
        duration: const Duration(milliseconds: 110),
        curve: PrismMotion.decelerate,
      );
    }
  }

  KeyEventResult _handleFallbackKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        !_searchCtrl.value.isComposingRangeValid) {
      if (_searchCtrl.text.isNotEmpty || _query.isNotEmpty) {
        _setQueryText('', immediate: true);
      } else {
        widget.onDismiss();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // Never hijack navigation/Enter/Esc while an IME (e.g. Pinyin) is actively
    // composing a candidate string.
    if (_searchCtrl.value.isComposingRangeValid) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final kb = HardwareKeyboard.instance;

    if (key == LogicalKeyboardKey.escape) {
      if (_searchCtrl.text.isNotEmpty || _query.isNotEmpty) {
        _setQueryText('', immediate: true);
      } else {
        widget.onDismiss();
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.tab && !kb.isControlPressed && !kb.isAltPressed) {
      final vals = EverythingSearchFilter.values;
      final dir = kb.isShiftPressed ? -1 : 1;
      final nextIdx = (_filter.index + dir + vals.length) % vals.length;
      _setFilter(vals[nextIdx]);
      return KeyEventResult.handled;
    }

    final results = _buildUnifiedResults();
    if (results.isEmpty) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      final next = (_selectedIndex + 1) % results.length;
      setState(() => _selectedIndex = next);
      _ensureSelectedVisible(next);
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncResultRestingBubble());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      final next = (_selectedIndex - 1 + results.length) % results.length;
      setState(() => _selectedIndex = next);
      _ensureSelectedVisible(next);
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncResultRestingBubble());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final safeIdx = _selectedIndex.clamp(0, results.length - 1);
      final target = results[safeIdx];
      if (kb.isControlPressed) {
        _revealEntry(target);
      } else {
        _openEntry(target, _query.trim());
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyC &&
        kb.isControlPressed &&
        !kb.isAltPressed &&
        !kb.isShiftPressed &&
        _searchCtrl.selection.isCollapsed) {
      final safeIdx = _selectedIndex.clamp(0, results.length - 1);
      if (results[safeIdx].hasFilesystemPath) {
        _copyFullPath(results[safeIdx].fullPath);
      }
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  static String _formatSize(int bytes) {
    if (bytes < 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(bytes < 10 * 1024 ? 1 : 0)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  static String _formatModified(int unixSec) {
    if (unixSec <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(unixSec * 1000);
    final now = DateTime.now();
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      final hh = dt.hour.toString().padLeft(2, '0');
      final mm = dt.minute.toString().padLeft(2, '0');
      return '今天 $hh:$mm';
    }
    if (dt.year == now.year) {
      return '${dt.month}/${dt.day}';
    }
    return '${dt.year}/${dt.month}/${dt.day}';
  }

  static String _formatCount(int count) {
    if (count >= 1000000) {
      return '${(count / 1000000).toStringAsFixed(1)}M 项';
    }
    if (count >= 10000) {
      return '${(count / 1000).toStringAsFixed(1)}K 项';
    }
    return '$count 项';
  }

  Widget _buildIcon(_UnifiedResultEntry entry, double size) {
    final (int texId, int cols, int rows) = switch (entry.atlas) {
      _ResultIconAtlas.taskbar => (
          widget.iconAtlasTextureId,
          widget.iconAtlasCols,
          widget.iconAtlasRows,
        ),
      _ResultIconAtlas.startMenu => (
          widget.startMenuAtlasTextureId,
          widget.startMenuAtlasCols,
          widget.startMenuAtlasRows,
        ),
      _ResultIconAtlas.search => (
          widget.searchAtlasTextureId,
          widget.searchAtlasCols,
          widget.searchAtlasRows,
        ),
    };

    if (texId >= 0 &&
        entry.iconSlot >= 0 &&
        cols > 0 &&
        rows > 0 &&
        entry.iconSlot < cols * rows) {
      final col = entry.iconSlot % cols;
      final row = entry.iconSlot ~/ cols;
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
                textureId: texId,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ],
        ),
      );
    }

    if (entry.isFolder) {
      return Icon(
        Icons.folder_rounded,
        size: size * 0.92,
        color: const Color(0xFFF59E0B),
      );
    }
    if (entry.isApp) {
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
          entry.title.trim().isNotEmpty
              ? entry.title.trim().characters.first.toUpperCase()
              : 'A',
          style: TextStyle(
            color: Colors.white,
            fontSize: size * 0.48,
            fontWeight: FontWeight.w700,
            height: 1.0,
          ),
        ),
      );
    }

    final low = entry.title.toLowerCase();
    final IconData icon;
    final Color color;
    if (low.endsWith('.png') ||
        low.endsWith('.jpg') ||
        low.endsWith('.jpeg') ||
        low.endsWith('.webp') ||
        low.endsWith('.gif')) {
      icon = Icons.image_rounded;
      color = const Color(0xFFEC4899);
    } else if (low.endsWith('.mp4') ||
        low.endsWith('.mkv') ||
        low.endsWith('.mov') ||
        low.endsWith('.avi')) {
      icon = Icons.movie_rounded;
      color = const Color(0xFF8B5CF6);
    } else if (low.endsWith('.pdf') ||
        low.endsWith('.doc') ||
        low.endsWith('.docx') ||
        low.endsWith('.md') ||
        low.endsWith('.txt')) {
      icon = Icons.description_rounded;
      color = const Color(0xFF3B82F6);
    } else if (low.endsWith('.zip') ||
        low.endsWith('.rar') ||
        low.endsWith('.7z')) {
      icon = Icons.folder_zip_rounded;
      color = const Color(0xFF10B981);
    } else {
      icon = Icons.insert_drive_file_rounded;
      color = const Color(0xFF64748B);
    }
    return Icon(icon, size: size * 0.88, color: color);
  }

  TextSpan _highlightTitle(String text, Color fg, Color accent) {
    final q = _query.trim();
    if (q.isEmpty) {
      return TextSpan(
        text: text,
        style: TextStyle(
          color: fg,
          fontSize: 13.2,
          fontWeight: FontWeight.w600,
        ),
      );
    }

    // Highlight first matching non-operator token cleanly.
    final tokens = q
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty && !t.contains(':') && !t.startsWith('*'))
        .toList(growable: false);
    if (tokens.isEmpty) {
      return TextSpan(
        text: text,
        style: TextStyle(
          color: fg,
          fontSize: 13.2,
          fontWeight: FontWeight.w600,
        ),
      );
    }

    final lower = text.toLowerCase();
    int bestIdx = -1;
    int bestLen = 0;
    for (final tok in tokens) {
      final idx = lower.indexOf(tok.toLowerCase());
      if (idx >= 0 && (bestIdx < 0 || idx < bestIdx)) {
        bestIdx = idx;
        bestLen = tok.length;
      }
    }
    if (bestIdx < 0 || bestLen <= 0) {
      return TextSpan(
        text: text,
        style: TextStyle(
          color: fg,
          fontSize: 13.2,
          fontWeight: FontWeight.w600,
        ),
      );
    }

    return TextSpan(
      style: TextStyle(
        color: fg,
        fontSize: 13.2,
        fontWeight: FontWeight.w500,
      ),
      children: [
        if (bestIdx > 0) TextSpan(text: text.substring(0, bestIdx)),
        TextSpan(
          text: text.substring(bestIdx, bestIdx + bestLen),
          style: TextStyle(
            color: accent,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (bestIdx + bestLen < text.length)
          TextSpan(text: text.substring(bestIdx + bestLen)),
      ],
    );
  }

  Widget _buildEmptyState(
    bool isDark,
    Color fg,
    Color subFg,
    Color surfaceBg,
    Color surfaceBorder,
    Color accent,
  ) {
    final quickApps = _buildQuickLaunchApps();

    return SingleChildScrollView(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_everythingOnline) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFF59E0B)
                    .withValues(alpha: isDark ? 0.14 : 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.34),
                  width: 0.85,
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.bolt_rounded,
                    size: 16,
                    color: Color(0xFFF59E0B),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Everything 未运行',
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.92),
                        fontSize: 12.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  _SmallGlassPillButton(
                    label: '启动 Everything',
                    isDark: isDark,
                    fg: Colors.white,
                    fillColor: accent,
                    onTap: widget.onLaunchEverything,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (widget.recentQueries.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 7),
              child: Text(
                '最近搜索',
                style: TextStyle(
                  color: subFg,
                  fontSize: 11.6,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            LiquidBubbleSurface(
              controller: _recentBubbleCtrl,
              isDarkGlass: isDark,
              preset: LiquidBubblePreset.segmentedPill,
              child: Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final recent in widget.recentQueries.take(6))
                    LiquidBubbleItem(
                      id: 'recent_$recent',
                      borderRadius: 999.0,
                      onTap: () => _setQueryText(recent, immediate: true),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: surfaceBg,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: surfaceBorder, width: 0.8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.history_rounded,
                              size: 13,
                              color: fg.withValues(alpha: 0.90),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              recent,
                              style: TextStyle(
                                color: fg.withValues(alpha: 0.90),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                height: 1.1,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              '快速启动',
              style: TextStyle(
                color: subFg,
                fontSize: 11.6,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (quickApps.isEmpty)
            Container(
              height: 110,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: surfaceBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: surfaceBorder, width: 0.8),
              ),
              child: Text(
                '输入关键词开始搜索',
                style: TextStyle(color: subFg, fontSize: 12.5),
              ),
            )
          else
            LiquidBubbleSurface(
              controller: _quickBubbleCtrl,
              isDarkGlass: isDark,
              preset: LiquidBubblePreset.cardTile,
              child: GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: quickApps.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 1.52,
                ),
                itemBuilder: (context, index) {
                  final item = quickApps[index];
                  return _QuickAppTile(
                    id: 'quick_${item.title}_$index',
                    label: item.title,
                    icon: _buildIcon(item, 28),
                    fg: fg,
                    surfaceBg: surfaceBg,
                    surfaceBorder: surfaceBorder,
                    onTap: () => _openEntry(item, ''),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildResultsList(
    List<_UnifiedResultEntry> results,
    bool isDark,
    Color fg,
    Color subFg,
    Color surfaceBg,
    Color surfaceBorder,
    Color accent,
  ) {
    if (results.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _searching
                  ? Icons.hourglass_top_rounded
                  : (_everythingOnline
                      ? Icons.search_off_rounded
                      : Icons.bolt_rounded),
              size: 30,
              color: subFg.withValues(alpha: 0.72),
            ),
            const SizedBox(height: 10),
            Text(
              _searching
                  ? '正在检索全盘索引…'
                  : (!_everythingOnline &&
                          _filter != EverythingSearchFilter.apps
                      ? 'Everything 未在运行，无法搜索全盘文件'
                      : '未找到与 "$_query" 匹配的结果'),
              style: TextStyle(
                color: fg.withValues(alpha: 0.86),
                fontSize: 13.2,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 12),
            if (!_everythingOnline)
              _SmallGlassPillButton(
                label: '启动 Everything',
                isDark: isDark,
                fg: Colors.white,
                fillColor: accent,
                onTap: widget.onLaunchEverything,
              )
            else if (!_searching)
              _SmallGlassPillButton(
                label: '在 Everything 主窗口中搜索',
                icon: Icons.open_in_new_rounded,
                isDark: isDark,
                fg: fg,
                fillColor: surfaceBg,
                borderColor: surfaceBorder,
                onTap: () => widget.onOpenInEverything(_query.trim()),
              ),
          ],
        ),
      );
    }

    final safeSelected = _selectedIndex.clamp(0, results.length - 1);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncResultRestingBubble());

    return ClipRect(
      child: LiquidBubbleSurface(
        controller: _resultsBubbleCtrl,
        isDarkGlass: isDark,
        preset: LiquidBubblePreset.textRow,
        clampToSurface: false,
        child: ListView.builder(
          controller: _scrollCtrl,
          itemExtent: _rowExtent,
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
          itemCount: results.length,
          itemBuilder: (context, index) {
            final item = results[index];
            final isSelected = index == safeSelected;
            final isHovered = _hoveredIndex == index;
            final showActions = isSelected || isHovered;

            final sizeStr = item.isApp ? '' : _formatSize(item.sizeBytes);
            final dateStr = item.isApp ? '' : _formatModified(item.modifiedSec);

            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 1.5),
              child: LiquidBubbleItem(
                id: 'res_${item.fullPath}_${item.title}_$index',
                borderRadius: 12.0,
                tintColor: isSelected
                    ? accent.withValues(alpha: isDark ? 0.24 : 0.15)
                    : null,
                onHoverChanged: (hovered) {
                  if (hovered) {
                    setState(() => _hoveredIndex = index);
                  } else if (_hoveredIndex == index) {
                    setState(() => _hoveredIndex = null);
                  }
                },
                onTap: () {
                  setState(() => _selectedIndex = index);
                  _openEntry(item, _query.trim());
                },
                onSecondaryTap:
                    item.hasFilesystemPath ? () => _revealEntry(item) : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      _buildIcon(item, 26),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: RichText(
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    text: _highlightTitle(
                                      item.title,
                                      fg,
                                      accent,
                                    ),
                                  ),
                                ),
                                if (item.isApp || item.isFolder) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5.5,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: (item.isApp
                                              ? accent
                                              : const Color(0xFFF59E0B))
                                          .withValues(
                                        alpha: isDark ? 0.22 : 0.14,
                                      ),
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Text(
                                      item.isApp ? '应用' : '文件夹',
                                      style: TextStyle(
                                        color: item.isApp
                                            ? accent
                                            : const Color(0xFFD97706),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                        height: 1.1,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: subFg.withValues(alpha: 0.82),
                                fontSize: 11.2,
                                height: 1.1,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      if (showActions && item.hasFilesystemPath) ...[
                        _RowActionIconButton(
                          icon: Icons.folder_open_rounded,
                          tooltip: '定位所在文件夹',
                          fg: fg,
                          isDark: isDark,
                          onTap: () => _revealEntry(item),
                        ),
                        const SizedBox(width: 4),
                        _RowActionIconButton(
                          icon: Icons.content_copy_rounded,
                          tooltip: '复制路径',
                          fg: fg,
                          isDark: isDark,
                          onTap: () => _copyFullPath(item.fullPath),
                        ),
                      ] else if (sizeStr.isNotEmpty || dateStr.isNotEmpty) ...[
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            if (sizeStr.isNotEmpty)
                              Text(
                                sizeStr,
                                style: TextStyle(
                                  color: fg.withValues(alpha: 0.78),
                                  fontSize: 11.2,
                                  fontWeight: FontWeight.w500,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            if (dateStr.isNotEmpty)
                              Text(
                                dateStr,
                                style: TextStyle(
                                  color: subFg.withValues(alpha: 0.76),
                                  fontSize: 10.6,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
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
        : const Color(0xFF0D1117).withValues(alpha: 0.68);
    final surfaceBg = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.white.withValues(alpha: 0.46);
    final surfaceBorder = Colors.white.withValues(alpha: isDark ? 0.14 : 0.68);
    const accent = Color(0xFF0A84FF);
    final layerSettings = widget.glassSettings ?? const LiquidGlassSettings();

    final resolvedWidth =
        widget.targetWidth ?? LiquidEverythingSearch.panelWidth;
    final resolvedHeight =
        widget.targetHeight ?? LiquidEverythingSearch.panelHeight;
    final resolvedRadius =
        widget.targetRadius ?? LiquidEverythingSearch.panelRadius;
    final needsScale =
        (resolvedWidth - LiquidEverythingSearch.panelWidth).abs() > 0.5 ||
            (resolvedHeight - LiquidEverythingSearch.panelHeight).abs() > 0.5;

    final trimmed = _query.trim();
    final results = _buildUnifiedResults();
    final matchedTotal = widget.searchResponse.query.trim() == trimmed
        ? widget.searchResponse.totalCount
        : 0;

    final panelBody = SizedBox(
      width: LiquidEverythingSearch.panelWidth,
      height: LiquidEverythingSearch.panelHeight,
      child: Focus(
        focusNode: _panelFocus,
        canRequestFocus: false,
        skipTraversal: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 15, 0, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. Top illuminated Liquid Glass search capsule
              // Keep Row child structure and keys invariant across _searching /
              // result-count transitions so Flutter NEVER unmounts TextField
              // (which would drop focus and tear down the active Windows IME).
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: surfaceBg,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: surfaceBorder, width: 0.95),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        key: const ValueKey('everything_search_leading_slot'),
                        width: 18,
                        height: 18,
                        child: Center(
                          child: _searching
                              ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.0,
                                    color: accent,
                                  ),
                                )
                              : const SearchRingGlyph(size: 18),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        key: const ValueKey('everything_search_input_slot'),
                        child: TextField(
                          key: const ValueKey('everything_search_text_field'),
                          controller: _searchCtrl,
                          focusNode: _searchFocus,
                          style: TextStyle(
                            color: fg,
                            fontSize: 14.8,
                            fontWeight: FontWeight.w500,
                          ),
                          cursorColor: accent,
                          decoration: InputDecoration(
                            hintText: '搜索文件与应用',
                            hintStyle: TextStyle(
                              color: subFg.withValues(alpha: 0.80),
                              fontSize: 13.0,
                            ),
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                          onSubmitted: (_) {
                            if (_searchCtrl.value.isComposingRangeValid) return;
                            if (results.isNotEmpty) {
                              final idx =
                                  _selectedIndex.clamp(0, results.length - 1);
                              _openEntry(results[idx], trimmed);
                            }
                          },
                        ),
                      ),
                      Row(
                        key: const ValueKey('everything_search_trailing_slot'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (trimmed.isNotEmpty && matchedTotal > 0) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: accent.withValues(
                                  alpha: isDark ? 0.22 : 0.12,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                _formatCount(matchedTotal),
                                style: const TextStyle(
                                  color: accent,
                                  fontSize: 11.0,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _searchCtrl,
                            builder: (context, value, _) {
                              if (value.text.isEmpty) {
                                return const SizedBox.shrink();
                              }
                              return MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () =>
                                      _setQueryText('', immediate: true),
                                  child: Padding(
                                    padding: const EdgeInsets.all(2),
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 17,
                                      color: subFg,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // 2. Category filter pills with sliding liquid bubble + Sort cycle button
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: LiquidBubbleSurface(
                          controller: _filterBubbleCtrl,
                          isDarkGlass: isDark,
                          preset: LiquidBubblePreset.segmentedPill,
                          clampToSurface: false,
                          child: Row(
                            children: [
                              for (final f in EverythingSearchFilter.values) ...[
                                _FilterChipPill(
                                  key: _filterKeys[f],
                                  id: f.id,
                                  label: f.label,
                                  selected: _filter == f,
                                  isDark: isDark,
                                  fg: fg,
                                  accent: accent,
                                  onTap: () => _setFilter(f),
                                ),
                                const SizedBox(width: 6),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _SmallGlassPillButton(
                      label: _sort.label,
                      icon: Icons.sort_rounded,
                      isDark: isDark,
                      fg: fg.withValues(alpha: 0.86),
                      fillColor: surfaceBg,
                      borderColor: surfaceBorder,
                      onTap: _cycleSort,
                    ),
                  ],
                ),
              ),
              SizedBox(height: trimmed.isEmpty ? 8 : 4),

              // 3. Main Results / Empty state area
              Expanded(
                child: trimmed.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: _buildEmptyState(
                          isDark,
                          fg,
                          subFg,
                          surfaceBg,
                          surfaceBorder,
                          accent,
                        ),
                      )
                    : _buildResultsList(
                        results,
                        isDark,
                        fg,
                        subFg,
                        surfaceBg,
                        surfaceBorder,
                        accent,
                      ),
              ),

              // 4. Contextual toast notice (only shown when path copied)
              if (_copiedPathNotice != null) ...[
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.check_circle_rounded,
                        size: 13.5,
                        color: Color(0xFF22C55E),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _copiedPathNotice!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: fg.withValues(alpha: 0.90),
                            fontSize: 11.4,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    return LiquidPopupShell(
      width: resolvedWidth,
      height: resolvedHeight,
      radius: resolvedRadius,
      isDarkGlass: isDark,
      glassSettings: layerSettings,
      motion: LiquidPopupMotion.bouncyPop,
      alignment: Alignment.bottomCenter,
      surfaceTint: isDark
          ? const Color(0xFF141821).withValues(alpha: 0.42)
          : Colors.white.withValues(alpha: 0.30),
      rimAlphaLight: 0.56,
      rimAlphaDark: 0.22,
      child: needsScale
          ? FittedBox(
              fit: BoxFit.contain,
              alignment: Alignment.center,
              child: panelBody,
            )
          : panelBody,
    );
  }
}

class _FilterChipPill extends StatelessWidget {
  const _FilterChipPill({
    required this.id,
    required this.label,
    required this.selected,
    required this.isDark,
    required this.fg,
    required this.accent,
    required this.onTap,
    super.key,
  });

  final String id;
  final String label;
  final bool selected;
  final bool isDark;
  final Color fg;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bg = selected
        ? Colors.transparent
        : (isDark
            ? Colors.white.withValues(alpha: 0.07)
            : Colors.white.withValues(alpha: 0.36));

    return LiquidBubbleItem(
      id: id,
      borderRadius: 999.0,
      tintColor: selected ? accent : null,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? Colors.transparent
                : Colors.white.withValues(alpha: isDark ? 0.12 : 0.56),
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : fg.withValues(alpha: 0.88),
            fontSize: 11.8,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            height: 1.1,
          ),
        ),
      ),
    );
  }
}

class _SmallGlassPillButton extends StatefulWidget {
  const _SmallGlassPillButton({
    required this.label,
    required this.isDark,
    required this.fg,
    required this.fillColor,
    required this.onTap,
    this.icon,
    this.borderColor,
  });

  final String label;
  final IconData? icon;
  final bool isDark;
  final Color fg;
  final Color fillColor;
  final Color? borderColor;
  final VoidCallback onTap;

  @override
  State<_SmallGlassPillButton> createState() => _SmallGlassPillButtonState();
}

class _SmallGlassPillButtonState extends State<_SmallGlassPillButton> {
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
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: _hovered
                ? widget.fillColor.withValues(
                    alpha: (widget.fillColor.a + 0.12).clamp(0.0, 1.0),
                  )
                : widget.fillColor,
            borderRadius: BorderRadius.circular(999),
            border: widget.borderColor != null
                ? Border.all(color: widget.borderColor!, width: 0.8)
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 13, color: widget.fg),
                const SizedBox(width: 5),
              ],
              Text(
                widget.label,
                style: TextStyle(
                  color: widget.fg,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  height: 1.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickAppTile extends StatelessWidget {
  const _QuickAppTile({
    required this.id,
    required this.label,
    required this.icon,
    required this.fg,
    required this.surfaceBg,
    required this.surfaceBorder,
    required this.onTap,
  });

  final String id;
  final String label;
  final Widget icon;
  final Color fg;
  final Color surfaceBg;
  final Color surfaceBorder;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return LiquidBubbleItem(
      id: id,
      borderRadius: 14.0,
      hoverScale: 1.04,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: surfaceBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: surfaceBorder, width: 0.85),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            icon,
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: 11.6,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RowActionIconButton extends StatefulWidget {
  const _RowActionIconButton({
    required this.icon,
    required this.tooltip,
    required this.fg,
    required this.isDark,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final Color fg;
  final bool isDark;
  final VoidCallback onTap;

  @override
  State<_RowActionIconButton> createState() => _RowActionIconButtonState();
}

class _RowActionIconButtonState extends State<_RowActionIconButton> {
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
          duration: const Duration(milliseconds: 100),
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _hovered
                ? (widget.isDark
                    ? Colors.white.withValues(alpha: 0.16)
                    : Colors.white.withValues(alpha: 0.72))
                : (widget.isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.white.withValues(alpha: 0.36)),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            widget.icon,
            size: 15,
            color: widget.fg.withValues(alpha: 0.88),
          ),
        ),
      ),
    );
  }
}
