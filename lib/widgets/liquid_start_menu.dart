import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_motion.dart';
import '../motion/prism_popup_unfold.dart';
import '../utils/pinyin_search.dart';
import 'liquid_bubble_lens.dart';
import 'liquid_popup_surface.dart';

/// One row in the Start Menu in-panel context menu.
class _StartMenuAction {
  const _StartMenuAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;
}

class _StartContextMenuState {
  const _StartContextMenuState({
    required this.position,
    required this.actions,
    this.anchorLocal = Offset.zero,
  });

  final Offset position;
  final List<_StartMenuAction> actions;

  /// Mouse cursor position relative to the menu box, so the unfold spreads
  /// outward from the click point rather than from an arbitrary corner.
  final Offset anchorLocal;
}

class _RenameFolderState {
  const _RenameFolderState({required this.folderId, required this.controller});

  final String folderId;
  final TextEditingController controller;
}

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
  _AllAppsHeaderEntry({
    required this.label,
    this.jumpKey,
    this.clickable = false,
    double scale = 1.0,
  }) : super(28.0 * scale, 3.0 * scale);

  final String label;
  final String? jumpKey;
  final bool clickable;
}

class _AllAppsAppEntry extends _AllAppsEntry {
  _AllAppsAppEntry({
    required this.app,
    this.indented = false,
    double scale = 1.0,
  }) : super((indented ? 36.0 : 38.0) * scale, (indented ? 2.0 : 3.0) * scale);

  final StartMenuAppItem app;
  final bool indented;
}

class _AllAppsFolderEntry extends _AllAppsEntry {
  _AllAppsFolderEntry({
    required this.folderKey,
    required this.folderName,
    required this.children,
    required this.expanded,
    double scale = 1.0,
  }) : super(38.0 * scale, 3.0 * scale);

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
    this.onUnpinStartApp,
    this.onPinToTaskbar,
    this.onUnpinFromTaskbar,
    this.onOpenAppLocation,
    this.onUpdatePinnedLayout,
    this.onRefreshApps,
    this.isLoading = false,
    this.glassSettings,
    this.targetWidth,
    this.targetHeight,
    this.targetRadius,
    this.updatePending = false,
    this.autoFocusSearch = true,
    this.size = StartMenuSize.compact,
    this.tuning,
    this.hiddenRecentAppIds = const <String>{},
    this.onHideRecentApp,
    super.key,
  });

  static const double panelWidth = 548.0;
  static const double panelHeight = 496.0;
  static const double panelRadius = 24.0;

  /// Selectable Start Menu size preset; drives panel dimensions, grid column
  /// count and the global icon / typography / spacing scale.
  final StartMenuSize size;

  /// Taskbar glass tuning; when present, in-panel context menus reuse the
  /// taskbar's exact Liquid Glass optics ([LiquidTaskbarMaterialGlass]).
  final GlassTuningConfig? tuning;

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
  final ValueChanged<StartMenuAppItem>? onUnpinStartApp;
  final ValueChanged<StartMenuAppItem>? onPinToTaskbar;
  final ValueChanged<StartMenuAppItem>? onUnpinFromTaskbar;
  final ValueChanged<StartMenuAppItem>? onOpenAppLocation;
  final ValueChanged<List<StartPinnedEntry>>? onUpdatePinnedLayout;
  final VoidCallback? onRefreshApps;
  final ValueChanged<String> onPowerAction;
  final Set<String> hiddenRecentAppIds;
  final ValueChanged<StartMenuAppItem>? onHideRecentApp;
  final VoidCallback onDismiss;
  final bool isLoading;
  final bool updatePending;
  final bool autoFocusSearch;

  @override
  State<LiquidStartMenu> createState() => _LiquidStartMenuState();
}

class _LiquidStartMenuState extends State<LiquidStartMenu> {
  StartMenuLayoutSpec get _spec => StartMenuLayoutSpec.of(widget.size);

  /// Actual laid-out panel size (matches the overlay window). The height can
  /// be smaller than [StartMenuLayoutSpec.height] on short monitors, but the
  /// panel still fills its full width instead of being uniformly shrunk inside
  /// a FittedBox (which produced wide empty side margins in large presets).
  double get _panelWidth {
    final w = widget.targetWidth;
    return (w != null && w > 0) ? w : _spec.width;
  }

  double get _panelHeight {
    final h = widget.targetHeight;
    return (h != null && h > 0) ? h : _spec.height;
  }

  double get _s {
    final spec = _spec;
    final widthRatio = (_panelWidth / spec.width).clamp(0.70, 1.25);
    final heightRatio = _panelHeight / spec.height;
    final fit = heightRatio < 0.86
        ? math.min(widthRatio, heightRatio)
        : widthRatio;
    return spec.scale * fit;
  }

  double get _searchRowExtent => 41.0 * _s;

  final TextEditingController _searchCtrl = TextEditingController();
  late final FocusNode _searchFocus = FocusNode(
    onKeyEvent: _handleSearchKeyEvent,
  );
  final FocusNode _keyboardFocus = FocusNode(skipTraversal: true);
  final LiquidBubbleController _ctxMenuBubbleCtrl = LiquidBubbleController();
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

  // Pinned layout editing (independent Start Menu pins + folders).
  List<StartPinnedEntry>? _localLayout;
  List<StartPinnedEntry>? _pendingLayoutFromWidget;
  String? _openFolderId;
  final GlobalKey _panelRootKey = GlobalKey();
  final GlobalKey _pinnedStackKey = GlobalKey();

  // Drag-to-reorder / folder-creation state.
  int? _dragIndex;
  String? _dragKey;
  Offset? _dragLocal;
  double _dragCellW = 0.0;
  double _dragCellH = 0.0;
  String? _hoverMergeKey;
  int? _insertIndex;
  String? _poppingKey;
  Timer? _popTimer;

  // Drag-an-app-out-of-a-folder state.
  StartMenuAppItem? _folderDragApp;
  String? _folderDragFolderId;
  Offset? _folderDragLocal;
  bool _folderDragOutside = false;
  final GlobalKey _folderGridKey = GlobalKey();

  _StartContextMenuState? _contextMenu;
  bool _contextMenuVisible = false;
  int _contextMenuSeq = 0;
  _RenameFolderState? _renameFolder;

  @override
  void didUpdateWidget(covariant LiquidStartMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextLayout = widget.data.pinnedLayout;
    final isDragging = _dragIndex != null || _folderDragApp != null;
    if (nextLayout != null &&
        !identical(nextLayout, oldWidget.data.pinnedLayout)) {
      if (isDragging) {
        _localLayout ??= oldWidget.data.pinnedLayout;
        _pendingLayoutFromWidget = nextLayout;
      } else {
        _pendingLayoutFromWidget = null;
        _localLayout = nextLayout;
      }
    } else if (nextLayout == null && !isDragging) {
      _pendingLayoutFromWidget = null;
      _localLayout = null;
    }
    if (_openFolderId != null && !isDragging) {
      final layout = _localLayout ?? nextLayout ?? const <StartPinnedEntry>[];
      final stillExists = layout.any(
        (e) => e is StartPinnedFolder && e.folderId == _openFolderId,
      );
      if (!stillExists) {
        final closedFolderId = _openFolderId;
        _openFolderId = null;
        if (_folderDragFolderId == closedFolderId) {
          _resetFolderDragState();
        }
      }
    }
  }

  void _flushPendingLayoutIfIdle() {
    if (_dragIndex != null || _folderDragApp != null) return;
    final pending = _pendingLayoutFromWidget;
    if (pending == null) return;
    _pendingLayoutFromWidget = null;
    _localLayout = pending;
    if (_openFolderId != null) {
      final stillExists = pending.any(
        (e) => e is StartPinnedFolder && e.folderId == _openFolderId,
      );
      if (!stillExists) {
        _openFolderId = null;
      }
    }
  }

  void _resetFolderDragState() {
    _folderDragApp = null;
    _folderDragFolderId = null;
    _folderDragLocal = null;
    _folderDragOutside = false;
  }

  @override
  void initState() {
    super.initState();
    _localLayout = widget.data.pinnedLayout;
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
    _ctxMenuBubbleCtrl.dispose();
    _popTimer?.cancel();
    _renameFolder?.controller.dispose();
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
    final surfaceObj = _searchBubbleCtrl.surfaceKey.currentContext
        ?.findRenderObject();
    if (surfaceObj is! RenderBox || !surfaceObj.hasSize) return;
    final safeIdx = _selectedSearchIndex.clamp(0, items.length - 1);
    final scrollOffset = _searchScrollCtrl.hasClients
        ? _searchScrollCtrl.offset
        : 0.0;
    final padH = 18.0 * _s;
    final padTop = 8.0 * _s;
    final top = padTop + safeIdx * _searchRowExtent - scrollOffset;
    final rowH = 38.0 * _s;
    final viewportH = surfaceObj.size.height;
    if (top + rowH <= 0 || top >= viewportH) {
      _searchBubbleCtrl.setRestingTarget(null);
      return;
    }
    final rowW = (surfaceObj.size.width - padH * 2.0).clamp(
      0.0,
      double.infinity,
    );
    _searchBubbleCtrl.setRestingTarget(
      LiquidBubbleTarget(
        rect: Rect.fromLTWH(padH, top, rowW, rowH),
        borderRadius: 11.0 * _s,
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
    // Search live even while an IME is composing: Flutter's TextEditingValue
    // text already includes the raw Pinyin letters being composed (Microsoft
    // Pinyin emits them with apostrophe separators such as `g'l'j's'q`), so
    // Pinyin results update without waiting for a candidate commit.
    final next = _searchCtrl.text;
    if (next == _query) return;
    setState(() {
      _query = next;
      _selectedSearchIndex = 0;
      if (_query.trim().isNotEmpty) {
        _showLetterJumpGrid = false;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _syncSearchRestingBubble(),
    );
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
        StartMenuAppItem(name: displayName, aumid: w.aumid, launchType: 'uwp'),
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

  // ---------------------------------------------------------------------------
  // Independent Start Menu pinned layout: ordering, folders, context menus.
  // ---------------------------------------------------------------------------
  List<StartPinnedEntry> get _layout =>
      _localLayout ?? widget.data.pinnedLayout ?? const <StartPinnedEntry>[];

  bool get _hasNativeLayout => widget.data.pinnedLayout != null;

  bool get _canEditLayout =>
      widget.data.pinnedLayout != null && widget.onUpdatePinnedLayout != null;

  void _commitLayout(List<StartPinnedEntry> next, {String? closeFolderId}) {
    if (widget.data.pinnedLayout == null) return;
    // Drop any hovered bubble before tiles are removed/reordered so a
    // disposing LiquidBubbleItem never notifies while the tree is locked.
    _pinnedBubbleCtrl.clearHover();
    setState(() {
      _localLayout = next;
      _contextMenuVisible = false;
      if (closeFolderId != null && _openFolderId == closeFolderId) {
        _openFolderId = null;
      }
    });
    widget.onUpdatePinnedLayout?.call(next);
  }

  void _closeFolder() {
    if (_openFolderId == null) return;
    _pinnedBubbleCtrl.clearHover();
    setState(() {
      _openFolderId = null;
      _resetFolderDragState();
    });
  }

  void _markPopping(String key) {
    _popTimer?.cancel();
    setState(() => _poppingKey = key);
    _popTimer = Timer(const Duration(milliseconds: 260), () {
      if (!mounted) return;
      setState(() {
        if (_poppingKey == key) _poppingKey = null;
      });
    });
  }

  bool _sameStartApp(StartMenuAppItem a, StartMenuAppItem b) {
    if (a.effectiveId.isNotEmpty && a.effectiveId == b.effectiveId) {
      return true;
    }
    final aa = a.aumid.toLowerCase();
    final ba = b.aumid.toLowerCase();
    if (aa.isNotEmpty && ba.isNotEmpty && aa == ba) return true;
    final at = a.targetPath.toLowerCase();
    final bt = b.targetPath.toLowerCase();
    if (at.isNotEmpty && bt.isNotEmpty && at == bt) return true;
    final as = a.shortcutPath.toLowerCase();
    final bs = b.shortcutPath.toLowerCase();
    if (as.isNotEmpty && bs.isNotEmpty && as == bs) return true;
    return false;
  }

  bool _isStartPinnedApp(StartMenuAppItem app) {
    for (final entry in _layout) {
      if (entry is StartPinnedApp && _sameStartApp(entry.app, app)) {
        return true;
      }
      if (entry is StartPinnedFolder) {
        for (final child in entry.apps) {
          if (_sameStartApp(child, app)) return true;
        }
      }
    }
    return false;
  }

  bool _isTaskbarPinnedApp(StartMenuAppItem app) {
    final target = app.targetPath.toLowerCase();
    final aumid = app.aumid.toLowerCase();
    final shortcut = app.shortcutPath.toLowerCase();
    for (final w in widget.pinnedWindows) {
      if (!w.isPinned) continue;
      final wAumid = w.aumid.toLowerCase();
      if (aumid.isNotEmpty && wAumid.isNotEmpty && aumid == wAumid) {
        return true;
      }
      final wExe = w.exePath.toLowerCase();
      if (wExe.isNotEmpty && (wExe == target || wExe == shortcut)) {
        return true;
      }
    }
    return false;
  }

  void _dismissContextMenu({bool immediate = false}) {
    if (_contextMenu == null) return;
    if (immediate) {
      setState(() {
        _contextMenu = null;
        _contextMenuVisible = false;
      });
      return;
    }
    if (!_contextMenuVisible) return;
    setState(() => _contextMenuVisible = false);
  }

  void _openContextMenuAt(
    Offset globalPosition,
    List<_StartMenuAction> actions,
  ) {
    if (actions.isEmpty) return;
    final s = _s;
    final box = _panelRootKey.currentContext?.findRenderObject();
    Offset local = const Offset(40, 40);
    Size panelSize = Size(_panelWidth, _panelHeight);
    if (box is RenderBox && box.hasSize) {
      local = box.globalToLocal(globalPosition);
      panelSize = box.size;
    }
    final menuW = 190.0 * s;
    final menuH = (10.0 + 31.0 * actions.length) * s;
    final maxLeft = (panelSize.width - menuW - 8.0).clamp(8.0, 9999.0);
    final maxTop = (panelSize.height - menuH - 8.0).clamp(8.0, 9999.0);
    final left = local.dx.clamp(8.0, maxLeft);
    final top = local.dy.clamp(8.0, maxTop);
    _pinnedBubbleCtrl.clearHover();
    _ctxMenuBubbleCtrl.clearHover();
    setState(() {
      _contextMenuSeq++;
      _contextMenuVisible = true;
      _contextMenu = _StartContextMenuState(
        position: Offset(left, top),
        actions: actions,
        anchorLocal: local - Offset(left, top),
      );
    });
  }

  List<_StartMenuAction> _appMenuActions(
    StartMenuAppItem app, {
    required bool startPinned,
    bool inFolder = false,
    bool hideableRecent = false,
    StartPinnedFolder? folder,
  }) {
    final actions = <_StartMenuAction>[
      _StartMenuAction(
        icon: Icons.open_in_new_rounded,
        label: '打开',
        onTap: () {
          _dismissContextMenu();
          _launchStartApp(app);
        },
      ),
    ];
    if (inFolder && folder != null) {
      actions.add(
        _StartMenuAction(
          icon: Icons.drive_file_move_outline,
          label: '移出文件夹',
          onTap: () {
            _dismissContextMenu();
            _removeAppFromFolder(folder, app);
          },
        ),
      );
    }
    if (startPinned) {
      if (widget.onUnpinStartApp != null) {
        actions.add(
          _StartMenuAction(
            icon: Icons.remove_circle_outline_rounded,
            label: '从开始菜单取消固定',
            onTap: () {
              _dismissContextMenu();
              widget.onUnpinStartApp!(app);
            },
          ),
        );
      }
    } else if (widget.onPinStartApp != null && _canPinStartApp(app)) {
      actions.add(
        _StartMenuAction(
          icon: Icons.push_pin_outlined,
          label: '固定到开始菜单',
          onTap: () {
            _dismissContextMenu();
            _pinStartApp(app);
          },
        ),
      );
    }
    if (_isTaskbarPinnedApp(app)) {
      if (widget.onUnpinFromTaskbar != null) {
        actions.add(
          _StartMenuAction(
            icon: Icons.remove_circle_outline_rounded,
            label: '从任务栏取消固定',
            onTap: () {
              _dismissContextMenu();
              widget.onUnpinFromTaskbar!(app);
            },
          ),
        );
      }
    } else if (widget.onPinToTaskbar != null) {
      actions.add(
        _StartMenuAction(
          icon: Icons.push_pin_rounded,
          label: '固定到任务栏',
          onTap: () {
            _dismissContextMenu();
            widget.onPinToTaskbar!(app);
          },
        ),
      );
    }
    if (widget.onOpenAppLocation != null &&
        (app.targetPath.isNotEmpty || app.shortcutPath.isNotEmpty)) {
      actions.add(
        _StartMenuAction(
          icon: Icons.folder_open_rounded,
          label: '打开文件位置',
          onTap: () {
            _dismissContextMenu();
            widget.onOpenAppLocation!(app);
          },
        ),
      );
    }
    if (hideableRecent && widget.onHideRecentApp != null) {
      actions.add(
        _StartMenuAction(
          icon: Icons.visibility_off_outlined,
          label: '隐藏',
          onTap: () {
            _dismissContextMenu();
            widget.onHideRecentApp!(app);
          },
        ),
      );
    }
    return actions;
  }

  List<_StartMenuAction> _folderMenuActions(StartPinnedFolder folder) {
    return <_StartMenuAction>[
      _StartMenuAction(
        icon: Icons.folder_open_rounded,
        label: '打开文件夹',
        onTap: () {
          _dismissContextMenu();
          _pinnedBubbleCtrl.clearHover();
          setState(() => _openFolderId = folder.folderId);
        },
      ),
      _StartMenuAction(
        icon: Icons.drive_file_rename_outline_rounded,
        label: '重命名',
        onTap: () {
          _dismissContextMenu();
          _startRenameFolder(folder);
        },
      ),
      _StartMenuAction(
        icon: Icons.folder_delete_outlined,
        label: '解散文件夹',
        destructive: true,
        onTap: () {
          _dismissContextMenu();
          _dissolveFolder(folder);
        },
      ),
    ];
  }

  List<StartPinnedEntry> _replaceFolderAt(
    List<StartPinnedEntry> layout,
    int index,
    List<StartMenuAppItem> remaining, {
    bool forceFlatten = false,
  }) {
    final next = <StartPinnedEntry>[];
    for (var i = 0; i < layout.length; i++) {
      if (i != index) {
        next.add(layout[i]);
        continue;
      }
      final folder = layout[index] as StartPinnedFolder;
      if (forceFlatten || remaining.length <= 1) {
        for (final app in remaining) {
          next.add(StartPinnedApp(app: app));
        }
      } else {
        next.add(folder.copyWith(apps: remaining));
      }
    }
    return next;
  }

  void _removeAppFromFolder(StartPinnedFolder folder, StartMenuAppItem app) {
    _extractAppFromFolder(
      folder.folderId,
      app,
      closeFolder: _openFolderId == folder.folderId,
      popExtracted: true,
    );
  }

  // Removes [app] from the folder and promotes it to a standalone pinned tile
  // right after the folder (or replaces the folder with the remaining app(s)
  // followed by the extracted app when only one child would be left behind).
  void _extractAppFromFolder(
    String folderId,
    StartMenuAppItem app, {
    bool closeFolder = false,
    bool popExtracted = false,
  }) {
    final layout = List<StartPinnedEntry>.from(_layout);
    final index = layout.indexWhere(
      (e) => e is StartPinnedFolder && e.folderId == folderId,
    );
    if (index < 0) return;
    final latest = layout[index] as StartPinnedFolder;
    if (!latest.apps.any((a) => _sameStartApp(a, app))) return;
    final remaining = latest.apps
        .where((a) => !_sameStartApp(a, app))
        .toList(growable: false);
    final next = <StartPinnedEntry>[];
    for (var i = 0; i < layout.length; i++) {
      if (i != index) {
        next.add(layout[i]);
        continue;
      }
      if (remaining.length >= 2) {
        next.add(latest.copyWith(apps: remaining));
        next.add(StartPinnedApp(app: app));
      } else {
        for (final rem in remaining) {
          next.add(StartPinnedApp(app: rem));
        }
        next.add(StartPinnedApp(app: app));
      }
    }
    _commitLayout(next, closeFolderId: closeFolder ? folderId : null);
    if (popExtracted) {
      _markPopping(StartPinnedApp(app: app).key);
    }
  }

  void _dissolveFolder(StartPinnedFolder folder) {
    final layout = List<StartPinnedEntry>.from(_layout);
    final index = layout.indexWhere(
      (e) => e is StartPinnedFolder && e.folderId == folder.folderId,
    );
    if (index < 0) return;
    final latest = layout[index] as StartPinnedFolder;
    _pinnedBubbleCtrl.clearHover();
    setState(() {
      if (_openFolderId == folder.folderId) _openFolderId = null;
    });
    _commitLayout(
      _replaceFolderAt(layout, index, latest.apps, forceFlatten: true),
    );
  }

  void _startRenameFolder(StartPinnedFolder folder) {
    final old = _renameFolder;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        old.controller.dispose();
      });
    }
    setState(() {
      _renameFolder = _RenameFolderState(
        folderId: folder.folderId,
        controller: TextEditingController(text: folder.name)
          ..selection = TextSelection(
            baseOffset: 0,
            extentOffset: folder.name.length,
          ),
      );
    });
  }

  void _cancelRenameFolder() {
    final old = _renameFolder;
    if (old == null) return;
    setState(() => _renameFolder = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old.controller.dispose();
    });
  }

  void _confirmRenameFolder() {
    final ren = _renameFolder;
    if (ren == null) return;
    var newName = ren.controller.text.trim();
    if (newName.characters.length > 24) {
      newName = newName.characters.take(24).toString();
    }
    final layout = _layout;
    final next = <StartPinnedEntry>[
      for (final entry in layout)
        if (entry is StartPinnedFolder && entry.folderId == ren.folderId)
          entry.copyWith(name: newName.isEmpty ? entry.name : newName)
        else
          entry,
    ];
    setState(() => _renameFolder = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ren.controller.dispose();
    });
    _commitLayout(next);
  }

  // Drag-to-reorder / drag-onto-app (create folder) / drag-onto-folder (add).
  void _handleTilePanStart(int index, DragStartDetails details, Size cell) {
    if (!_canEditLayout || _openFolderId != null) return;
    final layout = _layout;
    if (index < 0 || index >= layout.length) return;
    final stackBox = _pinnedStackKey.currentContext?.findRenderObject();
    Offset? local;
    if (stackBox is RenderBox && stackBox.hasSize) {
      local = stackBox.globalToLocal(details.globalPosition);
    }
    _pinnedBubbleCtrl.clearHover();
    setState(() {
      _dragIndex = index;
      _dragKey = layout[index].key;
      _dragLocal = local;
      _dragCellW = cell.width;
      _dragCellH = cell.height;
      _insertIndex = index;
      _hoverMergeKey = null;
    });
    _updateDragTargets(details.globalPosition);
  }

  void _handleTilePanUpdate(DragUpdateDetails details) {
    if (_dragIndex == null) return;
    final pointer = details.globalPosition;
    final stackBox = _pinnedStackKey.currentContext?.findRenderObject();
    Offset? local;
    if (stackBox is RenderBox && stackBox.hasSize) {
      local = stackBox.globalToLocal(pointer);
    }
    _updateDragTargets(pointer);
    setState(() {
      _dragLocal = local;
    });
  }

  void _updateDragTargets(Offset pointer) {
    final stackBox = _pinnedStackKey.currentContext?.findRenderObject();
    if (stackBox is! RenderBox || !stackBox.hasSize) return;
    final local = stackBox.globalToLocal(pointer);
    final layout = _layout;
    if (layout.isEmpty || _dragIndex == null) return;

    final spec = _spec;
    final padH = 18.0 * _s;
    final padTop = 6.0 * _s;
    final crossSpacing = 8.0 * _s;
    final mainSpacing = 6.0 * _s;
    final cols = spec.columns;
    final usableW = stackBox.size.width - padH * 2.0;
    if (usableW <= 10) return;
    final cellW = (usableW - crossSpacing * (cols - 1)) / cols;
    final cellH = cellW / spec.gridAspect;
    final strideX = cellW + crossSpacing;
    final strideY = cellH + mainSpacing;
    final scroll = _pinnedScrollCtrl.hasClients
        ? _pinnedScrollCtrl.offset
        : 0.0;
    final gx = local.dx - padH;
    final gy = local.dy - padTop + scroll;
    final col = (gx / strideX).floor().clamp(0, cols - 1);
    final row = (gy / strideY).floor().clamp(0, 999);
    final cellIndex = row * cols + col;
    final dxInCell = gx - col * strideX;
    final dyInCell = gy - row * strideY;

    String? mergeKey;
    int? insertion;
    if (cellIndex < layout.length) {
      final withinX = dxInCell >= cellW * 0.20 && dxInCell <= cellW * 0.80;
      final withinY = dyInCell >= cellH * 0.16 && dyInCell <= cellH * 0.84;
      final hovered = layout[cellIndex];
      if (cellIndex != _dragIndex && withinX && withinY) {
        final dragging = layout[_dragIndex!];
        if (dragging is StartPinnedApp && hovered is StartPinnedApp) {
          mergeKey = hovered.key;
        } else if (dragging is StartPinnedApp && hovered is StartPinnedFolder) {
          mergeKey = hovered.key;
        }
      }
      if (mergeKey == null) {
        final before = dxInCell < cellW * 0.5;
        insertion = cellIndex + (before ? 0 : 1);
      }
    } else {
      insertion = layout.length;
    }
    if (insertion != null) {
      if (insertion > _dragIndex!) insertion -= 1;
      insertion = insertion.clamp(0, layout.length - 1);
    }
    _hoverMergeKey = mergeKey;
    _insertIndex = insertion;
  }

  void _handleTilePanEnd(DragEndDetails details) {
    final dragIndex = _dragIndex;
    if (dragIndex == null) return;
    final layout = _layout;
    final dragging = dragIndex < layout.length ? layout[dragIndex] : null;
    final mergeKey = _hoverMergeKey;
    final insertIndex = _insertIndex;
    setState(() {
      _dragIndex = null;
      _dragKey = null;
      _dragLocal = null;
      _hoverMergeKey = null;
      _insertIndex = null;
    });
    if (dragging == null) return;

    if (mergeKey != null && mergeKey != dragging.key) {
      final targetIndex = layout.indexWhere((e) => e.key == mergeKey);
      if (targetIndex >= 0) {
        final target = layout[targetIndex];
        List<StartPinnedEntry>? next;
        String? popKey;
        if (target is StartPinnedApp && dragging is StartPinnedApp) {
          final folder = StartPinnedFolder(
            folderId: 'folder-${DateTime.now().microsecondsSinceEpoch}',
            name: '文件夹',
            apps: <StartMenuAppItem>[target.app, dragging.app],
          );
          next = <StartPinnedEntry>[];
          for (var i = 0; i < layout.length; i++) {
            if (i == dragIndex) continue;
            next.add(i == targetIndex ? folder : layout[i]);
          }
          popKey = folder.folderId;
        } else if (target is StartPinnedFolder && dragging is StartPinnedApp) {
          final exists = target.apps.any((a) => _sameStartApp(a, dragging.app));
          if (!exists) {
            final updated = target.copyWith(
              apps: <StartMenuAppItem>[...target.apps, dragging.app],
            );
            next = <StartPinnedEntry>[];
            for (var i = 0; i < layout.length; i++) {
              if (i == dragIndex) continue;
              next.add(i == targetIndex ? updated : layout[i]);
            }
            popKey = updated.folderId;
          }
        }
        if (next != null) {
          _pendingLayoutFromWidget = null;
          _commitLayout(next);
          if (popKey != null) _markPopping(popKey);
          return;
        }
      }
    }

    if (insertIndex != null) {
      final target = insertIndex.clamp(0, layout.length - 1);
      if (target != dragIndex) {
        final next = List<StartPinnedEntry>.from(layout);
        final item = next.removeAt(dragIndex);
        next.insert(target.clamp(0, next.length), item);
        _pendingLayoutFromWidget = null;
        _commitLayout(next);
        _markPopping(item.key);
        return;
      }
    }
    setState(_flushPendingLayoutIfIdle);
  }

  void _handleTilePanCancel() {
    if (_dragIndex == null) return;
    setState(() {
      _dragIndex = null;
      _dragKey = null;
      _dragLocal = null;
      _hoverMergeKey = null;
      _insertIndex = null;
      _flushPendingLayoutIfIdle();
    });
  }

  Offset? _panelLocalFromGlobal(Offset globalPosition) {
    final box = _panelRootKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.globalToLocal(globalPosition);
  }

  bool _isPointerOutsideFolderGrid(Offset globalPosition) {
    final box = _folderGridKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final local = box.globalToLocal(globalPosition);
    return !(Offset.zero & box.size).contains(local);
  }

  void _handleFolderAppPanStart(
    StartPinnedFolder folder,
    StartMenuAppItem app,
    DragStartDetails details,
  ) {
    if (!_canEditLayout) return;
    _pinnedBubbleCtrl.clearHover();
    final local = _panelLocalFromGlobal(details.globalPosition);
    final outside = _isPointerOutsideFolderGrid(details.globalPosition);
    setState(() {
      _contextMenu = null;
      _contextMenuVisible = false;
      _folderDragApp = app;
      _folderDragFolderId = folder.folderId;
      _folderDragLocal = local;
      _folderDragOutside = outside;
    });
  }

  void _handleFolderAppPanUpdate(DragUpdateDetails details) {
    if (_folderDragApp == null) return;
    final local = _panelLocalFromGlobal(details.globalPosition);
    final outside = _isPointerOutsideFolderGrid(details.globalPosition);
    setState(() {
      _folderDragLocal = local;
      _folderDragOutside = outside;
    });
  }

  void _handleFolderAppPanEnd(DragEndDetails details) {
    final app = _folderDragApp;
    final folderId = _folderDragFolderId;
    final outside = _folderDragOutside;
    if (app == null) return;
    setState(() {
      _resetFolderDragState();
      if (!(outside && folderId != null)) {
        _flushPendingLayoutIfIdle();
      }
    });
    if (outside && folderId != null) {
      _pendingLayoutFromWidget = null;
      _extractAppFromFolder(
        folderId,
        app,
        closeFolder: true,
        popExtracted: true,
      );
    }
  }

  void _handleFolderAppPanCancel() {
    if (_folderDragApp == null) return;
    setState(() {
      _resetFolderDragState();
      _flushPendingLayoutIfIdle();
    });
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
        curve: PrismMotion.decelerate,
      );
    } else if (targetBottom > viewportBottom) {
      final next = (targetBottom - _searchScrollCtrl.position.viewportDimension)
          .clamp(0.0, _searchScrollCtrl.position.maxScrollExtent);
      _searchScrollCtrl.animateTo(
        next,
        duration: const Duration(milliseconds: 110),
        curve: PrismMotion.decelerate,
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
      if (_contextMenu != null && _contextMenuVisible) {
        _dismissContextMenu();
      } else if (_renameFolder != null) {
        _cancelRenameFolder();
      } else if (_searchCtrl.text.isNotEmpty || _query.isNotEmpty) {
        _clearSearch();
      } else if (_openFolderId != null && !_showAllApps) {
        _closeFolder();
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
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _syncSearchRestingBubble(),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      final next =
          (_selectedSearchIndex - 1 + filtered.length) % filtered.length;
      setState(() => _selectedSearchIndex = next);
      _ensureSearchItemVisible(next);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _syncSearchRestingBubble(),
      );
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
      final rawAll = tokens.every(combined.contains);

      int? pinyinTier(String token) {
        // IMEs like Microsoft Pinyin separate composed syllables with
        // apostrophes (`wei'xin`); strip them (and similar separators) before
        // comparing against toneless Pinyin.
        final cleaned = token.replaceAll(RegExp(r"['\u2019\u002d]"), '');
        final candidates = cleaned.isEmpty || cleaned == token
            ? <String>[token]
            : <String>[token, cleaned];
        int? best;
        void consider(int? tier) {
          if (tier != null && (best == null || tier < best!)) {
            best = tier;
          }
        }

        for (final t in candidates) {
          consider(PinyinSearch.score(app.name, t));
          final aliasScore = PinyinSearch.score(app.searchAliases, t);
          if (aliasScore != null) consider(aliasScore + 2);
          final stemScore = PinyinSearch.score(app.executableStem, t);
          if (stemScore != null) consider(stemScore + 2);
          final folderScore = PinyinSearch.score(app.folderName, t);
          if (folderScore != null) consider(folderScore + 3);
        }
        return best;
      }

      int score;
      if (rawAll) {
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
      } else {
        // Hybrid Pinyin + literal search: every whitespace token must match
        // either the raw text/aliases or full/initial Pinyin.
        int? bestTier;
        var allMatched = true;
        for (final token in tokens) {
          int? tier = pinyinTier(token);
          if (combined.contains(token)) {
            final directTier = nameLow.contains(token) ? 2 : 4;
            if (tier == null || directTier < tier) {
              tier = directTier;
            }
          }
          if (tier == null) {
            allMatched = false;
            break;
          }
          if (bestTier == null || tier < bestTier) bestTier = tier;
        }
        if (!allMatched || bestTier == null) continue;
        score = bestTier;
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
    bool visible(StartMenuAppItem a) =>
        a.hasLaunchTarget &&
        !a.isAuxiliary &&
        !widget.hiddenRecentAppIds.contains(a.effectiveId);
    final limit = _spec.recentColumns * 2;
    if (widget.data.revision > 0 || widget.data.recentApps.isNotEmpty) {
      return widget.data.recentApps
          .where(visible)
          .take(limit)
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
      final installed = DateTime.fromMillisecondsSinceEpoch(
        installedTimeSec * 1000,
      );
      final day = DateTime(installed.year, installed.month, installed.day);
      final diffDays = today.difference(day).inDays;
      return diffDays >= 0 && diffDays <= 30;
    }

    final candidates =
        widget.data.apps
            .where(
              (a) =>
                  visible(a) &&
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
      if (result.length >= limit) break;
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
    if (installedTimeSec <= 0) return '';
    final installed = DateTime.fromMillisecondsSinceEpoch(
      installedTimeSec * 1000,
    );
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
      addEntry(_AllAppsHeaderEntry(label: '最近添加', scale: _s));
      for (final app in recentTop) {
        addEntry(_AllAppsAppEntry(app: app, scale: _s));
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
                  scale: _s,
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
          scale: _s,
        ),
      );

      for (final item in items) {
        if (item is _AllAppsFolderEntry) {
          addEntry(item);
          if (item.expanded) {
            for (final child in item.children) {
              addEntry(_AllAppsAppEntry(app: child, indented: true, scale: _s));
            }
          }
        } else if (item is StartMenuAppItem) {
          addEntry(_AllAppsAppEntry(app: item, scale: _s));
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
        duration: PrismMotion.fast,
        curve: PrismMotion.decelerate,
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

  Widget _buildTaskbarPinnedIcon(
    int iconSlot,
    double size,
    String name,
    Color fg,
  ) => _buildAtlasIcon(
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
            child: CircularProgressIndicator(strokeWidth: 2.2, color: accent),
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
        .where(
          (w) => w.isPinned && (w.exePath.isNotEmpty || w.aumid.isNotEmpty),
        )
        .toList(growable: false);
    final usingLayout = _hasNativeLayout;
    final layoutEntries = _layout;
    final hasPinnedItems = usingLayout
        ? layoutEntries.isNotEmpty
        : pinnedItems.isNotEmpty;
    final filtered = _filteredApps;
    final recentApps = _recentInstalledApps;
    final searching = _query.trim().isNotEmpty;
    final showLoading =
        (widget.isLoading || widget.data.isScanning) &&
        widget.data.apps.isEmpty;

    final spec = _spec;
    final s = _s;
    final resolvedWidth = _panelWidth;
    final resolvedHeight = _panelHeight;
    final resolvedRadius = widget.targetRadius ?? spec.radius;

    final panelBody = SizedBox(
      width: resolvedWidth,
      height: resolvedHeight,
      child: Stack(
        key: _panelRootKey,
        children: [
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.fromLTRB(0, 16 * s, 0, 12 * s),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Top Liquid Glass Search Input (invariant child structure for IME safety)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 18 * s),
                    child: Container(
                      height: 40 * s,
                      padding: EdgeInsets.symmetric(horizontal: 13 * s),
                      decoration: BoxDecoration(
                        color: surfaceBg,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: surfaceBorder, width: 0.9),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.search_rounded,
                            size: 18 * s,
                            color: subFg,
                          ),
                          SizedBox(width: 9 * s),
                          Expanded(
                            key: const ValueKey('start_menu_search_input_slot'),
                            child: TextField(
                              key: const ValueKey(
                                'start_menu_search_text_field',
                              ),
                              controller: _searchCtrl,
                              focusNode: _searchFocus,
                              style: TextStyle(
                                color: fg,
                                fontSize: 14 * s,
                                fontWeight: FontWeight.w500,
                              ),
                              cursorColor: accent,
                              decoration: InputDecoration(
                                hintText: '搜索',
                                hintStyle: TextStyle(
                                  color: subFg,
                                  fontSize: 13 * s,
                                ),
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
                                    size: 16 * s,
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
                  SizedBox(height: 14 * s),

                  // Section header & view toggle
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 18 * s),
                    child: Row(
                      children: [
                        Text(
                          searching
                              ? '搜索结果 (${filtered.length})'
                              : (_showAllApps
                                    ? '全部应用 ($_visibleAllAppsCount)'
                                    : (hasPinnedItems ? '已固定' : '常用应用')),
                          style: TextStyle(
                            color: fg,
                            fontSize: 13 * s,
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
                                _openFolderId = null;
                                _contextMenu = null;
                                _contextMenuVisible = false;
                              }),
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 10 * s,
                                  vertical: 5 * s,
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
                                        size: 14 * s,
                                        color: fg,
                                      ),
                                      SizedBox(width: 2 * s),
                                    ],
                                    Text(
                                      _showAllApps ? '返回' : '所有应用',
                                      style: TextStyle(
                                        color: fg,
                                        fontSize: 11.5 * s,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    if (!_showAllApps) ...[
                                      SizedBox(width: 2 * s),
                                      Icon(
                                        Icons.chevron_right_rounded,
                                        size: 14 * s,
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
                  SizedBox(height: 4 * s),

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
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: _buildPinnedGrid(
                                        layout: layoutEntries,
                                        usingLayout: usingLayout,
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
                                        margin: EdgeInsets.fromLTRB(
                                          18 * s,
                                          0,
                                          18 * s,
                                          8 * s,
                                        ),
                                        color: isDark
                                            ? Colors.white.withValues(
                                                alpha: 0.08,
                                              )
                                            : const Color(0xFF0F172A)
                                                  .withValues(alpha: 0.07),
                                      ),
                                      Padding(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: 18 * s,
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
                    margin: EdgeInsets.fromLTRB(18 * s, 6 * s, 18 * s, 10 * s),
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.10)
                        : const Color(0xFF0F172A).withValues(alpha: 0.08),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 18 * s),
                    child: Row(
                      children: [
                        _StartUserAvatar(
                          avatarPath: widget.data.userAvatarPath,
                          userName: widget.data.userName,
                          size: 28 * s,
                        ),
                        SizedBox(width: 9 * s),
                        Expanded(
                          child: Text(
                            widget.data.userName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: fg,
                              fontSize: 12.8 * s,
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
                                scale: s,
                                onTap: () => _handlePowerTap('lock'),
                              ),
                              SizedBox(width: 4 * s),
                              _StartFooterIcon(
                                id: 'sleep',
                                icon: Icons.bedtime_outlined,
                                label: '睡眠',
                                fg: subFg,
                                scale: s,
                                onTap: () => _handlePowerTap('sleep'),
                              ),
                              SizedBox(width: 4 * s),
                              _StartFooterIcon(
                                id: 'restart',
                                icon: Icons.restart_alt_rounded,
                                scale: s,
                                label:
                                    _confirmingPower ==
                                        (widget.updatePending
                                            ? 'updateAndRestart'
                                            : 'restart')
                                    ? '确认?'
                                    : (widget.updatePending ? '更新并重启' : '重启'),
                                fg:
                                    _confirmingPower ==
                                        (widget.updatePending
                                            ? 'updateAndRestart'
                                            : 'restart')
                                    ? const Color(0xFFFF9F0A)
                                    : (widget.updatePending
                                          ? const Color(0xFFFF9F0A)
                                          : subFg),
                                activeHighlight:
                                    _confirmingPower ==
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
                              SizedBox(width: 4 * s),
                              _StartFooterIcon(
                                id: 'shutdown',
                                icon: Icons.power_settings_new_rounded,
                                scale: s,
                                label:
                                    _confirmingPower ==
                                        (widget.updatePending
                                            ? 'updateAndShutdown'
                                            : 'shutdown')
                                    ? '确认?'
                                    : (widget.updatePending ? '更新并关机' : '关机'),
                                fg:
                                    _confirmingPower ==
                                        (widget.updatePending
                                            ? 'updateAndShutdown'
                                            : 'shutdown')
                                    ? const Color(0xFFFF453A)
                                    : (widget.updatePending
                                          ? const Color(0xFFFF9F0A)
                                          : subFg),
                                activeHighlight:
                                    _confirmingPower ==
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
          ),
          if (_contextMenu != null)
            _buildContextMenuOverlay(
              isDark: isDark,
              fg: fg,
              subFg: subFg,
              surfaceBorder: surfaceBorder,
            ),
          if (_renameFolder != null)
            _buildRenameOverlay(
              isDark: isDark,
              fg: fg,
              subFg: subFg,
              surfaceBg: surfaceBg,
              surfaceBorder: surfaceBorder,
              accent: accent,
            ),
          if (_folderDragApp != null && _folderDragLocal != null)
            _buildFolderDragGhost(isDark: isDark, fg: fg, accent: accent),
        ],
      ),
    );

    return KeyboardListener(
      focusNode: _keyboardFocus,
      onKeyEvent: (event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            !_isComposing) {
          if (_contextMenu != null && _contextMenuVisible) {
            _dismissContextMenu();
          } else if (_renameFolder != null) {
            _cancelRenameFolder();
          } else if (_showLetterJumpGrid) {
            setState(() => _showLetterJumpGrid = false);
          } else if (_openFolderId != null && !_showAllApps) {
            _closeFolder();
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
        child: panelBody,
      ),
    );
  }

  Widget _buildPinnedGrid({
    required List<StartPinnedEntry> layout,
    required bool usingLayout,
    required List<AppWindowItem> pinnedItems,
    required List<StartMenuAppItem> fallbackApps,
    required bool showLoading,
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    if (usingLayout) {
      if (layout.isEmpty) {
        if (showLoading) return _buildLoadingView(subFg, accent);
        return Center(
          child: Text(
            '暂无固定应用',
            style: TextStyle(color: fg.withValues(alpha: 0.55), fontSize: 12.5),
          ),
        );
      }
      StartPinnedFolder? openFolder;
      if (_openFolderId != null) {
        for (final entry in layout) {
          if (entry is StartPinnedFolder && entry.folderId == _openFolderId) {
            openFolder = entry;
            break;
          }
        }
      }
      return ClipRect(
        child: LiquidBubbleSurface(
          controller: _pinnedBubbleCtrl,
          isDarkGlass: isDark,
          preset: LiquidBubblePreset.appTile,
          clampToSurface: false,
          child: PrismFadeThroughSwitcher(
            duration: PrismMotion.common,
            child: openFolder != null
                ? KeyedSubtree(
                    key: ValueKey<String>(
                      'start_folder_panel_${openFolder.folderId}',
                    ),
                    child: _buildFolderPanel(
                      folder: openFolder,
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      accent: accent,
                    ),
                  )
                : KeyedSubtree(
                    key: const ValueKey<String>('start_pinned_grid'),
                    child: _buildPinnedLayoutGrid(
                      layout: layout,
                      isDark: isDark,
                      fg: fg,
                      subFg: subFg,
                      accent: accent,
                    ),
                  ),
          ),
        ),
      );
    }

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
          style: TextStyle(color: fg.withValues(alpha: 0.55), fontSize: 12.5),
        ),
      );
    }

    final spec = _spec;
    final s = _s;
    return ClipRect(
      child: LiquidBubbleSurface(
        controller: _pinnedBubbleCtrl,
        isDarkGlass: isDark,
        preset: LiquidBubblePreset.appTile,
        clampToSurface: false,
        child: GridView.builder(
          controller: _pinnedScrollCtrl,
          padding: EdgeInsets.fromLTRB(18 * s, 6 * s, 18 * s, 14 * s),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: spec.columns,
            mainAxisSpacing: 6 * s,
            crossAxisSpacing: 8 * s,
            childAspectRatio: spec.gridAspect,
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
                scale: s,
                icon: _buildTaskbarPinnedIcon(w.iconSlot, 30 * s, name, fg),
                onTap: () => _launchPinnedWindow(w, name),
              );
            }
            final app = visibleFallback[idx];
            return _StartGridTile(
              id: 'fb_${app.effectiveId}_$idx',
              name: app.name,
              fg: fg,
              scale: s,
              icon: _buildStartAppIcon(app, 30 * s, fg),
              onTap: () => _launchStartApp(app),
            );
          },
        ),
      ),
    );
  }

  Widget _buildPinnedLayoutGrid({
    required List<StartPinnedEntry> layout,
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    final spec = _spec;
    final s = _s;
    final padH = 18.0 * s;
    final padTop = 6.0 * s;
    final crossSpacing = 8.0 * s;
    final mainSpacing = 6.0 * s;
    final cols = spec.columns;
    return LayoutBuilder(
      builder: (context, constraints) {
        final usableW = constraints.maxWidth - padH * 2.0;
        final cellW = (usableW - crossSpacing * (cols - 1)) / cols;
        final cellH = cellW / spec.gridAspect;
        final dragIndex = _dragIndex;
        return Stack(
          key: _pinnedStackKey,
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned.fill(
              child: GridView.builder(
                controller: _pinnedScrollCtrl,
                padding: EdgeInsets.fromLTRB(padH, padTop, padH, 14 * s),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: mainSpacing,
                  crossAxisSpacing: crossSpacing,
                  childAspectRatio: spec.gridAspect,
                ),
                itemCount: layout.length,
                itemBuilder: (context, idx) {
                  return _buildLayoutTile(
                    entry: layout[idx],
                    index: idx,
                    cell: Size(cellW, cellH),
                    isDark: isDark,
                    fg: fg,
                    subFg: subFg,
                    accent: accent,
                  );
                },
              ),
            ),
            if (dragIndex != null &&
                _hoverMergeKey == null &&
                _insertIndex != null)
              _buildInsertionIndicator(_insertIndex!, cellW, cellH, accent),
            if (dragIndex != null &&
                dragIndex < layout.length &&
                _dragLocal != null &&
                _dragCellW > 0 &&
                _dragCellH > 0)
              Positioned(
                left: _dragLocal!.dx - cellW * 0.5,
                top: _dragLocal!.dy - cellH * 0.5,
                width: cellW,
                height: cellH,
                child: IgnorePointer(
                  child: Transform.scale(
                    scale: 1.08,
                    child: Opacity(
                      opacity: 0.95,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.08)
                              : Colors.white.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(14 * s),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.55),
                            width: 1.1 * s,
                          ),
                        ),
                        child: _buildTileVisual(
                          layout[dragIndex],
                          isDark: isDark,
                          fg: fg,
                          subFg: subFg,
                          accent: accent,
                          interactive: false,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildInsertionIndicator(
    int index,
    double cellW,
    double cellH,
    Color accent,
  ) {
    final spec = _spec;
    final s = _s;
    final padH = 18.0 * s;
    final padTop = 6.0 * s;
    final crossSpacing = 8.0 * s;
    final mainSpacing = 6.0 * s;
    final cols = spec.columns;
    final row = index ~/ cols;
    final col = index % cols;
    final scroll = _pinnedScrollCtrl.hasClients
        ? _pinnedScrollCtrl.offset
        : 0.0;
    final left = padH + col * (cellW + crossSpacing);
    final top = padTop + row * (cellH + mainSpacing) - scroll;
    return Positioned(
      left: left,
      top: top,
      width: cellW,
      height: cellH,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.09),
            borderRadius: BorderRadius.circular(14 * s),
            border: Border.all(
              color: accent.withValues(alpha: 0.55),
              width: 1.2 * s,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLayoutTile({
    required StartPinnedEntry entry,
    required int index,
    required Size cell,
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    final visual = _buildTileVisual(
      entry,
      isDark: isDark,
      fg: fg,
      subFg: subFg,
      accent: accent,
      interactive: true,
      index: index,
    );
    if (!_canEditLayout) return visual;
    return GestureDetector(
      onPanStart: (d) => _handleTilePanStart(index, d, cell),
      onPanUpdate: _handleTilePanUpdate,
      onPanEnd: _handleTilePanEnd,
      onPanCancel: _handleTilePanCancel,
      child: visual,
    );
  }

  Widget _buildTileVisual(
    StartPinnedEntry entry, {
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
    required bool interactive,
    int index = 0,
  }) {
    final isDragging = interactive && _dragKey == entry.key;
    final isMergeHover = interactive && _hoverMergeKey == entry.key;
    final isPopping = interactive && _poppingKey == entry.key;
    final s = _s;
    if (entry is StartPinnedApp) {
      final app = entry.app;
      return _LayoutAppTile(
        id: 'lpin_${app.effectiveId}_$index',
        app: app,
        icon: _buildStartAppIcon(app, 30 * s, fg),
        scale: s,
        fg: fg,
        dimmed: isDragging,
        highlighted: isMergeHover,
        popping: isPopping,
        onTap: interactive ? () => _launchStartApp(app) : null,
        onSecondaryTapUp: interactive
            ? (d) => _openContextMenuAt(
                d.globalPosition,
                _appMenuActions(app, startPinned: true),
              )
            : null,
      );
    }
    if (entry is StartPinnedFolder) {
      final previewIcons = <Widget>[
        for (final child in entry.apps.take(4))
          _buildStartAppIcon(child, 14 * s, fg),
      ];
      return _LayoutFolderTile(
        id: 'lfolder_${entry.folderId}_$index',
        folder: entry,
        previewIcons: previewIcons,
        scale: s,
        fg: fg,
        dimmed: isDragging,
        highlighted: isMergeHover,
        popping: isPopping,
        onTap: interactive
            ? () {
                _pinnedBubbleCtrl.clearHover();
                setState(() {
                  _contextMenu = null;
                  _contextMenuVisible = false;
                  _openFolderId = entry.folderId;
                });
              }
            : null,
        onSecondaryTapUp: interactive
            ? (d) => _openContextMenuAt(
                d.globalPosition,
                _folderMenuActions(entry),
              )
            : null,
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildFolderPanel({
    required StartPinnedFolder folder,
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    final spec = _spec;
    final s = _s;
    final draggingFromThisFolder =
        _folderDragApp != null && _folderDragFolderId == folder.folderId;
    return Padding(
      padding: EdgeInsets.fromLTRB(18 * s, 2 * s, 18 * s, 8 * s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (draggingFromThisFolder)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  curve: PrismMotion.decelerate,
                  padding: EdgeInsets.symmetric(
                    horizontal: 8 * s,
                    vertical: 5 * s,
                  ),
                  decoration: BoxDecoration(
                    color: _folderDragOutside
                        ? accent.withValues(alpha: 0.20)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9 * s),
                    border: Border.all(
                      color: _folderDragOutside
                          ? accent.withValues(alpha: 0.72)
                          : Colors.transparent,
                      width: 0.9 * s,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.drive_file_move_outline,
                        size: 14 * s,
                        color: accent,
                      ),
                      SizedBox(width: 3 * s),
                      Text(
                        _folderDragOutside ? '松手移出' : '拖出文件夹',
                        style: TextStyle(
                          color: accent,
                          fontSize: 11.5 * s,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                )
              else
                _FolderHeaderButton(
                  icon: Icons.arrow_back_rounded,
                  label: '返回',
                  fg: accent,
                  scale: s,
                  onTap: _closeFolder,
                ),
              SizedBox(width: 8 * s),
              Expanded(
                child: Text(
                  folder.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontSize: 14 * s,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              _FolderHeaderButton(
                icon: Icons.drive_file_rename_outline_rounded,
                label: '重命名',
                fg: subFg,
                scale: s,
                onTap: () => _startRenameFolder(folder),
              ),
              SizedBox(width: 6 * s),
              _FolderHeaderButton(
                icon: Icons.folder_delete_outlined,
                label: '解散',
                fg: subFg,
                scale: s,
                onTap: () => _dissolveFolder(folder),
              ),
            ],
          ),
          SizedBox(height: 6 * s),
          Expanded(
            child: GridView.builder(
              key: _folderGridKey,
              padding: EdgeInsets.fromLTRB(6 * s, 8 * s, 6 * s, 14 * s),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: spec.folderColumns,
                mainAxisSpacing: 4 * s,
                crossAxisSpacing: 6 * s,
                childAspectRatio: spec.folderAspect,
              ),
              itemCount: folder.apps.length,
              itemBuilder: (context, idx) {
                final app = folder.apps[idx];
                final isDraggingThis =
                    _folderDragApp != null &&
                    _folderDragFolderId == folder.folderId &&
                    _sameStartApp(_folderDragApp!, app);
                final tile = _LayoutAppTile(
                  id: 'folder_app_${app.effectiveId}_$idx',
                  app: app,
                  icon: _buildStartAppIcon(app, 38 * s, fg),
                  scale: s,
                  fg: fg,
                  dimmed: isDraggingThis,
                  highlighted: isDraggingThis && _folderDragOutside,
                  popping: false,
                  onTap: () => _launchStartApp(app),
                  onSecondaryTapUp: (d) => _openContextMenuAt(
                    d.globalPosition,
                    _appMenuActions(
                      app,
                      startPinned: true,
                      inFolder: true,
                      folder: folder,
                    ),
                  ),
                );
                if (!_canEditLayout) return tile;
                return GestureDetector(
                  onPanStart: (d) => _handleFolderAppPanStart(folder, app, d),
                  onPanUpdate: _handleFolderAppPanUpdate,
                  onPanEnd: _handleFolderAppPanEnd,
                  onPanCancel: _handleFolderAppPanCancel,
                  child: tile,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFolderDragGhost({
    required bool isDark,
    required Color fg,
    required Color accent,
  }) {
    final s = _s;
    final app = _folderDragApp!;
    final outside = _folderDragOutside;
    final ghostW = 86.0 * s;
    final ghostH = (outside ? 112.0 : 92.0) * s;
    final center =
        _folderDragLocal ?? Offset(_panelWidth * 0.5, _panelHeight * 0.5);
    final left = (center.dx - ghostW * 0.5)
        .clamp(4.0, math.max(4.0, _panelWidth - ghostW - 4.0))
        .toDouble();
    final top = (center.dy - 46.0 * s)
        .clamp(4.0, math.max(4.0, _panelHeight - ghostH - 4.0))
        .toDouble();
    return Positioned(
      left: left,
      top: top,
      width: ghostW,
      child: IgnorePointer(
        key: const ValueKey('start_folder_drag_ghost'),
        child: Transform.scale(
          scale: 1.06,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                curve: PrismMotion.decelerate,
                width: 58 * s,
                height: 58 * s,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.10)
                      : Colors.white.withValues(alpha: 0.62),
                  borderRadius: BorderRadius.circular(16 * s),
                  border: Border.all(
                    color: outside
                        ? accent.withValues(alpha: 0.88)
                        : accent.withValues(alpha: 0.45),
                    width: (outside ? 1.5 : 1.0) * s,
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.20),
                      blurRadius: 16 * s,
                      offset: Offset(0, 6 * s),
                    ),
                  ],
                ),
                child: _buildStartAppIcon(app, 38 * s, fg),
              ),
              SizedBox(height: 4 * s),
              Text(
                app.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 10.8 * s,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (outside)
                Padding(
                  padding: EdgeInsets.only(top: 2 * s),
                  child: Text(
                    '松手移出文件夹',
                    style: TextStyle(
                      color: accent,
                      fontSize: 10.0 * s,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContextMenuOverlay({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color surfaceBorder,
  }) {
    final menu = _contextMenu!;
    final menuSeq = _contextMenuSeq;
    final s = _s;
    final transition = LiquidPopupTransitionScope.maybeOf(context);
    final double? menuPopupLeft = transition?.popupLeft == null
        ? null
        : transition!.popupLeft! + menu.position.dx;
    final double? menuPopupTop = transition?.popupTop == null
        ? null
        : transition!.popupTop! + menu.position.dy;
    final menuWidth = 190.0 * s;
    // 31px rows (*scale) + 5px vertical padding top/bottom, matching the
    // _StartContextMenuRow metrics below so the glass plate fits 1:1.
    final menuHeight = (menu.actions.length * 31.0 + 10.0) * s;
    // Match the Start Menu panel's own corner curvature/radius.
    final menuRadius =
        widget.targetRadius ?? StartMenuLayoutSpec.of(widget.size).radius;
    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !_contextMenuVisible,
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _dismissContextMenu,
                onSecondaryTap: _dismissContextMenu,
              ),
            ),
            Positioned(
              left: menu.position.dx,
              top: menu.position.dy,
              width: menuWidth,
              height: menuHeight,
              child: PrismPopupUnfold(
                key: ValueKey<int>(menuSeq),
                width: menuWidth,
                height: menuHeight,
                radius: menuRadius,
                visible: _contextMenuVisible,
                jelly: widget.tuning?.enablePopupJellyAnimation ?? true,
                anchorPoint: menu.anchorLocal,
                anchorWidth: 0,
                anchorHeight: 0,
                onDismissed: () {
                  if (!mounted ||
                      _contextMenuVisible ||
                      _contextMenuSeq != menuSeq) {
                    return;
                  }
                  setState(() => _contextMenu = null);
                },
                surfaceBuilder: (PrismPopupMorphFrame frame) {
                  return _StartGlassSurface(
                    isDark: isDark,
                    radius: frame.radius,
                    glassWidth: frame.rect.width,
                    glassHeight: frame.rect.height,
                    glassSettings: (widget.tuning ?? const GlassTuningConfig())
                        .toBarSettings(),
                    backdrop: transition?.backdrop,
                    popupLeft: menuPopupLeft == null
                        ? null
                        : menuPopupLeft + frame.rect.left,
                    popupTop: menuPopupTop == null
                        ? null
                        : menuPopupTop + frame.rect.top,
                    child: const SizedBox.expand(),
                  );
                },
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    vertical: 5 * s,
                    horizontal: 5 * s,
                  ),
                  child: LiquidBubbleSurface(
                    controller: _ctxMenuBubbleCtrl,
                    isDarkGlass: isDark,
                    preset: LiquidBubblePreset.textRow,
                    clampToSurface: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        for (var i = 0; i < menu.actions.length; i++)
                          _StartContextMenuRow(
                            id: 'start_ctx_${menu.actions[i].label}_$i',
                            action: menu.actions[i],
                            fg: fg,
                            subFg: subFg,
                            scale: s,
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

  Widget _buildRenameOverlay({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color surfaceBg,
    required Color surfaceBorder,
    required Color accent,
  }) {
    final ren = _renameFolder!;
    final s = _s;
    return Positioned.fill(
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _cancelRenameFolder,
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.16)),
            ),
          ),
          Center(
            child: PrismPopupScaleIn(
              enabled: widget.tuning?.enablePopupJellyAnimation ?? true,
              child: SizedBox(
                width: 286 * s,
                child: _StartGlassSurface(
                  isDark: isDark,
                  radius: 16 * s,
                  blurSigma: 16.0,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      16 * s,
                      14 * s,
                      14 * s,
                      12 * s,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Text(
                          '重命名文件夹',
                          style: TextStyle(
                            color: fg,
                            fontSize: 13 * s,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        SizedBox(height: 10 * s),
                        Container(
                          height: 36 * s,
                          padding: EdgeInsets.symmetric(horizontal: 10 * s),
                          alignment: Alignment.centerLeft,
                          decoration: BoxDecoration(
                            color: surfaceBg,
                            borderRadius: BorderRadius.circular(9 * s),
                            border: Border.all(
                              color: surfaceBorder,
                              width: 0.8,
                            ),
                          ),
                          child: TextField(
                            controller: ren.controller,
                            autofocus: true,
                            maxLength: 24,
                            style: TextStyle(
                              color: fg,
                              fontSize: 13 * s,
                              fontWeight: FontWeight.w500,
                            ),
                            cursorColor: accent,
                            decoration: InputDecoration(
                              hintText: '文件夹名称',
                              hintStyle: TextStyle(
                                color: subFg,
                                fontSize: 12.5 * s,
                              ),
                              border: InputBorder.none,
                              isDense: true,
                              counterText: '',
                              contentPadding: EdgeInsets.zero,
                            ),
                            onSubmitted: (_) => _confirmRenameFolder(),
                          ),
                        ),
                        SizedBox(height: 12 * s),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: <Widget>[
                            _RenameDialogButton(
                              label: '取消',
                              fg: subFg,
                              scale: s,
                              onTap: _cancelRenameFolder,
                            ),
                            SizedBox(width: 8 * s),
                            _RenameDialogButton(
                              label: '确定',
                              fg: Colors.white,
                              scale: s,
                              background: accent,
                              onTap: _confirmRenameFolder,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentInstalledSection({
    required List<StartMenuAppItem> items,
    required bool isDark,
    required Color fg,
    required Color subFg,
  }) {
    final s = _s;
    final columns = _spec.recentColumns;
    final rows = <List<StartMenuAppItem>>[];
    for (var i = 0; i < items.length; i += columns) {
      rows.add(items.sublist(i, math.min(i + columns, items.length)));
    }

    Widget buildTile(StartMenuAppItem app, int index) {
      return _RecentAppTile(
        id: 'recent_${app.effectiveId}_$index',
        name: app.name,
        subtitle: _formatInstallSubtitle(app.installedTime),
        isDark: isDark,
        fg: fg,
        subFg: subFg,
        scale: s,
        icon: _buildStartAppIcon(app, 26 * s, fg),
        onTap: () => _launchStartApp(app),
        onSecondaryTapUp: (d) => _openContextMenuAt(
          d.globalPosition,
          _appMenuActions(
            app,
            startPinned: _isStartPinnedApp(app),
            hideableRecent: true,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.only(bottom: 7 * s),
          child: Text(
            '最近安装',
            style: TextStyle(
              color: fg,
              fontSize: 13 * s,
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
              for (var r = 0; r < rows.length; r++) ...[
                if (r > 0) SizedBox(height: 6 * s),
                Row(
                  children: [
                    for (var c = 0; c < columns; c++) ...[
                      if (c > 0) SizedBox(width: 8 * s),
                      Expanded(
                        child: c < rows[r].length
                            ? buildTile(rows[r][c], r * columns + c)
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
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

    final s = _s;
    final plan = _buildAllAppsPlan();
    if (plan.entries.isEmpty) {
      return Center(
        child: Text(
          '未找到匹配的应用',
          style: TextStyle(color: subFg, fontSize: 13 * s),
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
            padding: EdgeInsets.fromLTRB(18 * s, 8 * s, 18 * s, 16 * s),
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
                    scale: s,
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
                    scale: s,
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
                    padding: EdgeInsets.only(
                      left: entry.indented ? 18.0 * s : 0.0,
                    ),
                    child: _StartListRow(
                      id: 'app_${app.effectiveId}_$idx',
                      name: app.name,
                      height: entry.height,
                      fg: fg,
                      accent: accent,
                      highlighted: false,
                      scale: s,
                      icon: _buildStartAppIcon(
                        app,
                        (entry.indented ? 20 : 22) * s,
                        fg,
                      ),
                      canPin: canPin,
                      onTap: () => _launchStartApp(app),
                      onPin: canPin ? () => _pinStartApp(app) : null,
                      onSecondaryTapUp: (d) => _openContextMenuAt(
                        d.globalPosition,
                        _appMenuActions(
                          app,
                          startPinned: _isStartPinnedApp(app),
                        ),
                      ),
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
    final s = _s;
    final spec = _spec;
    return Padding(
      padding: EdgeInsets.fromLTRB(18 * s, 6 * s, 18 * s, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: 10 * s),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _showLetterJumpGrid = false),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: 9 * s,
                        vertical: 4 * s,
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
                          fontSize: 11 * s,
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
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: spec.letterColumns,
                  mainAxisSpacing: 8 * s,
                  crossAxisSpacing: 8 * s,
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
                    scale: s,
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
    final s = _s;
    if (items.isEmpty) {
      return Center(
        child: Text(
          '未找到匹配的应用',
          style: TextStyle(color: subFg, fontSize: 13 * s),
        ),
      );
    }

    final safeSelected = _selectedSearchIndex.clamp(0, items.length - 1);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _syncSearchRestingBubble(),
    );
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
            padding: EdgeInsets.fromLTRB(18 * s, 8 * s, 18 * s, 16 * s),
            itemExtent: _searchRowExtent,
            itemCount: items.length,
            itemBuilder: (context, idx) {
              final app = items[idx];
              final canPin = _canPinStartApp(app);
              return Padding(
                padding: EdgeInsets.only(bottom: 3 * s),
                child: _StartListRow(
                  id: 'search_${app.effectiveId}_$idx',
                  name: app.name,
                  height: 38.0 * s,
                  fg: fg,
                  accent: accent,
                  highlighted: idx == safeSelected,
                  scale: s,
                  icon: _buildStartAppIcon(app, 22 * s, fg),
                  canPin: canPin,
                  onTap: () => _launchStartApp(app),
                  onPin: canPin ? () => _pinStartApp(app) : null,
                  onSecondaryTapUp: (d) => _openContextMenuAt(
                    d.globalPosition,
                    _appMenuActions(app, startPinned: _isStartPinnedApp(app)),
                  ),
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
    this.scale = 1.0,
    this.onTap,
  });

  final String id;
  final String label;
  final bool clickable;
  final Color fg;
  final Color subFg;
  final Color accent;
  final double scale;
  final VoidCallback? onTap;

  @override
  State<_StartSectionHeader> createState() => _StartSectionHeaderState();
}

class _StartSectionHeaderState extends State<_StartSectionHeader> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    final pill = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: (widget.clickable ? 8 : 6) * s,
        vertical: 3 * s,
      ),
      child: Text(
        widget.label,
        style: TextStyle(
          color: widget.clickable
              ? (_hovered ? widget.accent : widget.fg)
              : widget.subFg,
          fontSize: (widget.clickable ? 12.5 : 11.5) * s,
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
        borderRadius: 8.0 * s,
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
    this.scale = 1.0,
  });

  final String id;
  final String folderName;
  final int itemCount;
  final bool expanded;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final double scale;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final pillBase = isDark ? Colors.white : const Color(0xFF0F172A);
    final s = scale;
    final bg = expanded
        ? pillBase.withValues(alpha: isDark ? 0.06 : 0.04)
        : Colors.transparent;

    return LiquidBubbleItem(
      id: id,
      borderRadius: 11.0 * s,
      onTap: onToggle,
      child: Container(
        height: 38 * s,
        padding: EdgeInsets.symmetric(horizontal: 10 * s),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(11 * s),
        ),
        child: Row(
          children: [
            Icon(
              expanded ? Icons.folder_open_rounded : Icons.folder_rounded,
              size: 21 * s,
              color: const Color(0xFFF59E0B),
            ),
            SizedBox(width: 11 * s),
            Expanded(
              child: Text(
                folderName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 12.8 * s,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              '$itemCount',
              style: TextStyle(
                color: subFg.withValues(alpha: 0.78),
                fontSize: 11 * s,
                fontWeight: FontWeight.w500,
              ),
            ),
            SizedBox(width: 4 * s),
            AnimatedRotation(
              turns: expanded ? 0.5 : 0.0,
              duration: const Duration(milliseconds: 140),
              child: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 16 * s,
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
    this.scale = 1.0,
    this.onTap,
  });

  final String label;
  final bool available;
  final bool isDark;
  final Color fg;
  final Color accent;
  final Color pillBase;
  final double scale;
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
        borderRadius: BorderRadius.circular(12 * widget.scale),
      ),
      child: Text(
        widget.label,
        style: TextStyle(
          color: textColor,
          fontSize: 15 * widget.scale,
          fontWeight: widget.available ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );

    if (!widget.available || widget.onTap == null) {
      return tile;
    }
    return LiquidBubbleItem(
      id: 'letter_${widget.label}',
      borderRadius: 12.0 * widget.scale,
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
    this.scale = 1.0,
  });

  final String id;
  final String name;
  final Color fg;
  final Widget icon;
  final VoidCallback onTap;
  final double scale;

  @override
  State<_StartGridTile> createState() => _StartGridTileState();
}

class _StartGridTileState extends State<_StartGridTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    return LiquidBubbleItem(
      id: widget.id,
      borderRadius: 14.0 * s,
      // Expand bubble slightly outward while keeping generous 10px horizontal
      // label inset so long app names sit >=12px clear of the curved meniscus
      // lip (eliminating dark-glyph edge-refraction smears) and only the icon
      // lifts smoothly on hover.
      expansion: EdgeInsets.symmetric(horizontal: 2.0 * s, vertical: 1.0 * s),
      onHoverChanged: (v) => setState(() => _hovered = v),
      onTap: widget.onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 6 * s),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedScale(
              scale: _hovered ? 1.08 : 1.0,
              duration: const Duration(milliseconds: 160),
              curve: PrismMotion.hoverCurve,
              child: widget.icon,
            ),
            SizedBox(height: 6 * s),
            Text(
              widget.name,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: widget.fg,
                fontSize: 10.8 * s,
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
    this.onSecondaryTapUp,
    this.scale = 1.0,
  });

  final String id;
  final String name;
  final String subtitle;
  final bool isDark;
  final Color fg;
  final Color subFg;
  final Widget icon;
  final VoidCallback onTap;
  final GestureTapUpCallback? onSecondaryTapUp;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final pillBase = isDark ? Colors.white : const Color(0xFF0F172A);
    final s = scale;
    return LiquidBubbleItem(
      id: id,
      borderRadius: 12.0 * s,
      onTap: onTap,
      onSecondaryTapUp: onSecondaryTapUp,
      child: Container(
        height: 44 * s,
        padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 6 * s),
        decoration: BoxDecoration(
          color: pillBase.withValues(alpha: isDark ? 0.04 : 0.03),
          borderRadius: BorderRadius.circular(12 * s),
        ),
        child: Row(
          children: [
            icon,
            SizedBox(width: 10 * s),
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
                      fontSize: 12 * s,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    SizedBox(height: 2 * s),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: subFg,
                        fontSize: 11 * s,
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
    this.scale = 1.0,
    this.onPin,
    this.onSecondaryTapUp,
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
  final double scale;
  final VoidCallback? onPin;
  final GestureTapUpCallback? onSecondaryTapUp;

  @override
  State<_StartListRow> createState() => _StartListRowState();
}

class _StartListRowState extends State<_StartListRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    return LiquidBubbleItem(
      id: widget.id,
      borderRadius: 11.0 * s,
      tintColor: widget.highlighted
          ? widget.accent.withValues(alpha: 0.18)
          : null,
      onHoverChanged: (v) => setState(() => _hovered = v),
      onTap: widget.onTap,
      onSecondaryTapUp: widget.onSecondaryTapUp,
      child: SizedBox(
        height: widget.height,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 10 * s),
          child: Row(
            children: [
              widget.icon,
              SizedBox(width: 11 * s),
              Expanded(
                child: Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: widget.fg,
                    fontSize: 12.8 * s,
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
                    padding: EdgeInsets.symmetric(
                      horizontal: 7 * s,
                      vertical: 3 * s,
                    ),
                    decoration: BoxDecoration(
                      color: widget.accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(7 * s),
                    ),
                    child: Text(
                      '固定',
                      style: TextStyle(
                        color: widget.accent,
                        fontSize: 10.5 * s,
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
    this.scale = 1.0,
  });

  final String id;
  final IconData icon;
  final String label;
  final Color fg;
  final VoidCallback onTap;
  final bool activeHighlight;
  final bool destructive;
  final double scale;

  @override
  State<_StartFooterIcon> createState() => _StartFooterIconState();
}

class _StartFooterIconState extends State<_StartFooterIcon> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    final color = widget.activeHighlight
        ? widget.fg
        : (widget.destructive && _hovered
              ? const Color(0xFFFF453A)
              : widget.fg);

    return LiquidBubbleItem(
      id: widget.id,
      borderRadius: 10.0 * s,
      destructive: widget.destructive,
      tintColor: widget.activeHighlight
          ? widget.fg.withValues(alpha: 0.18)
          : null,
      onHoverChanged: (v) => setState(() => _hovered = v),
      onTap: widget.onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 8 * s, vertical: 6 * s),
        decoration: BoxDecoration(
          color: widget.activeHighlight
              ? widget.fg.withValues(alpha: 0.18)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10 * s),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(widget.icon, size: 14 * s, color: color),
            SizedBox(width: 4 * s),
            Text(
              widget.label,
              style: TextStyle(
                color: color,
                fontSize: 11.2 * s,
                fontWeight: widget.activeHighlight
                    ? FontWeight.w700
                    : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StartUserAvatar extends StatelessWidget {
  const _StartUserAvatar({
    required this.avatarPath,
    required this.userName,
    this.size = 28,
  });

  final String avatarPath;
  final String userName;
  final double size;

  @override
  Widget build(BuildContext context) {
    final initial = userName.isNotEmpty
        ? userName.characters.first.toUpperCase()
        : 'U';
    final fallback = Text(
      initial,
      style: TextStyle(
        color: Colors.white,
        fontSize: 12.5 * (size / 28.0),
        fontWeight: FontWeight.w700,
      ),
    );
    final hasAvatar = avatarPath.trim().isNotEmpty;
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          colors: [Color(0xFF38BDF8), Color(0xFF6366F1)],
        ),
      ),
      foregroundDecoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.34),
          width: 1.0,
        ),
      ),
      child: hasAvatar
          ? Image.file(
              File(avatarPath),
              width: size,
              height: size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => fallback,
            )
          : fallback,
    );
  }
}

class _LayoutAppTile extends StatefulWidget {
  const _LayoutAppTile({
    required this.id,
    required this.app,
    required this.icon,
    required this.fg,
    required this.dimmed,
    required this.highlighted,
    required this.popping,
    this.onTap,
    this.onSecondaryTapUp,
    this.scale = 1.0,
  });

  final String id;
  final StartMenuAppItem app;
  final Widget icon;
  final Color fg;
  final bool dimmed;
  final bool highlighted;
  final bool popping;
  final VoidCallback? onTap;
  final GestureTapUpCallback? onSecondaryTapUp;
  final double scale;

  @override
  State<_LayoutAppTile> createState() => _LayoutAppTileState();
}

class _LayoutAppTileState extends State<_LayoutAppTile> {
  static const Color _accent = Color(0xFF0A84FF);
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    final radius = 14.0 * s;
    Widget body = Padding(
      padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 6 * s),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          AnimatedScale(
            scale: _hovered ? 1.08 : 1.0,
            duration: const Duration(milliseconds: 160),
            curve: PrismMotion.hoverCurve,
            child: widget.icon,
          ),
          SizedBox(height: 6 * s),
          Text(
            widget.app.name,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: widget.fg,
              fontSize: 10.8 * s,
              fontWeight: FontWeight.w500,
              height: 1.16,
            ),
          ),
        ],
      ),
    );
    body = AnimatedScale(
      scale: widget.highlighted ? 1.07 : (widget.popping ? 1.1 : 1.0),
      duration: const Duration(milliseconds: 190),
      curve: PrismMotion.popCurve,
      child: AnimatedOpacity(
        opacity: widget.dimmed ? 0.28 : 1.0,
        duration: const Duration(milliseconds: 110),
        child: body,
      ),
    );
    return LiquidBubbleItem(
      id: widget.id,
      borderRadius: radius,
      enabled: widget.onTap != null,
      expansion: EdgeInsets.symmetric(horizontal: 2.0 * s, vertical: 1.0 * s),
      tintColor: widget.highlighted ? _accent.withValues(alpha: 0.2) : null,
      onHoverChanged: (v) {
        if (mounted) setState(() => _hovered = v);
      },
      onTap: widget.onTap,
      onSecondaryTapUp: widget.onSecondaryTapUp,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: widget.highlighted
                ? _accent.withValues(alpha: 0.78)
                : Colors.transparent,
            width: 1.3 * s,
          ),
        ),
        child: body,
      ),
    );
  }
}

class _LayoutFolderTile extends StatefulWidget {
  const _LayoutFolderTile({
    required this.id,
    required this.folder,
    required this.previewIcons,
    required this.fg,
    required this.dimmed,
    required this.highlighted,
    required this.popping,
    this.onTap,
    this.onSecondaryTapUp,
    this.scale = 1.0,
  });

  final String id;
  final StartPinnedFolder folder;
  final List<Widget> previewIcons;
  final Color fg;
  final bool dimmed;
  final bool highlighted;
  final bool popping;
  final VoidCallback? onTap;
  final GestureTapUpCallback? onSecondaryTapUp;
  final double scale;

  @override
  State<_LayoutFolderTile> createState() => _LayoutFolderTileState();
}

class _LayoutFolderTileState extends State<_LayoutFolderTile> {
  static const Color _accent = Color(0xFF0A84FF);
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    final radius = 14.0 * s;
    final preview = Container(
      width: 38 * s,
      height: 38 * s,
      padding: EdgeInsets.all(4 * s),
      decoration: BoxDecoration(
        color: widget.highlighted
            ? _accent.withValues(alpha: 0.24)
            : widget.fg.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(11 * s),
        border: Border.all(
          color: widget.highlighted
              ? _accent.withValues(alpha: 0.8)
              : widget.fg.withValues(alpha: 0.14),
          width: (widget.highlighted ? 1.3 : 0.8) * s,
        ),
      ),
      child: Wrap(
        spacing: 2 * s,
        runSpacing: 2 * s,
        children: widget.previewIcons,
      ),
    );
    Widget body = Padding(
      padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 6 * s),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          AnimatedScale(
            scale: _hovered ? 1.08 : 1.0,
            duration: const Duration(milliseconds: 160),
            curve: PrismMotion.hoverCurve,
            child: preview,
          ),
          SizedBox(height: 6 * s),
          Text(
            widget.folder.name,
            maxLines: 1,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: widget.fg,
              fontSize: 10.8 * s,
              fontWeight: FontWeight.w600,
              height: 1.16,
            ),
          ),
        ],
      ),
    );
    body = AnimatedScale(
      scale: widget.highlighted ? 1.07 : (widget.popping ? 1.12 : 1.0),
      duration: const Duration(milliseconds: 190),
      curve: PrismMotion.popCurve,
      child: AnimatedOpacity(
        opacity: widget.dimmed ? 0.28 : 1.0,
        duration: const Duration(milliseconds: 110),
        child: body,
      ),
    );
    return LiquidBubbleItem(
      id: widget.id,
      borderRadius: radius,
      enabled: widget.onTap != null,
      expansion: EdgeInsets.symmetric(horizontal: 2.0 * s, vertical: 1.0 * s),
      tintColor: widget.highlighted ? _accent.withValues(alpha: 0.2) : null,
      onHoverChanged: (v) {
        if (mounted) setState(() => _hovered = v);
      },
      onTap: widget.onTap,
      onSecondaryTapUp: widget.onSecondaryTapUp,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: widget.highlighted
                ? _accent.withValues(alpha: 0.78)
                : Colors.transparent,
            width: 1.3 * s,
          ),
        ),
        child: body,
      ),
    );
  }
}

class _FolderHeaderButton extends StatefulWidget {
  const _FolderHeaderButton({
    required this.icon,
    required this.label,
    required this.fg,
    required this.onTap,
    this.scale = 1.0,
  });

  final IconData icon;
  final String label;
  final Color fg;
  final VoidCallback onTap;
  final double scale;

  @override
  State<_FolderHeaderButton> createState() => _FolderHeaderButtonState();
}

class _FolderHeaderButtonState extends State<_FolderHeaderButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: EdgeInsets.symmetric(horizontal: 8 * s, vertical: 5 * s),
          decoration: BoxDecoration(
            color: _hovered
                ? widget.fg.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9 * s),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(widget.icon, size: 14 * s, color: widget.fg),
              SizedBox(width: 3 * s),
              Text(
                widget.label,
                style: TextStyle(
                  color: widget.fg,
                  fontSize: 11.5 * s,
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

/// Frosted Liquid Glass surface used for in-panel popovers (Start Menu context
/// menus and the folder-rename dialog): real backdrop blur + translucent tint
/// gradient + specular rim + soft elevation shadow.
class _StartGlassSurface extends StatelessWidget {
  const _StartGlassSurface({
    required this.isDark,
    required this.radius,
    required this.child,
    this.blurSigma = 18.0,
    this.glassWidth,
    this.glassHeight,
    this.glassSettings,
    this.backdrop,
    this.popupLeft,
    this.popupTop,
  });

  final bool isDark;
  final double radius;
  final double blurSigma;

  /// When provided together with [glassWidth]/[glassHeight], the surface
  /// renders with [LiquidPopupGlassPlate] using the taskbar's Liquid Glass
  /// optics ([glassSettings]) over the captured desktop snapshot — identical
  /// to the taskbar capsule / Control Center material.
  final double? glassWidth;
  final double? glassHeight;
  final LiquidGlassSettings? glassSettings;
  final BackdropInfo? backdrop;
  final double? popupLeft;
  final double? popupTop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final gs = glassSettings;
    final gw = glassWidth;
    final gh = glassHeight;
    if (gs != null && gw != null && gh != null) {
      return DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.46 : 0.24),
              blurRadius: radius * 1.9,
              spreadRadius: 0.5,
              offset: Offset(0, radius * 0.52),
            ),
          ],
        ),
        child: SizedBox(
          width: gw,
          height: gh,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              LiquidPopupGlassPlate(
                width: gw,
                height: gh,
                radius: radius,
                isDarkGlass: isDark,
                glassSettings: gs,
                backdrop: backdrop,
                popupLeft: popupLeft,
                popupTop: popupTop,
                rimAlphaDark: 0.28,
                rimWidth: 0.9,
              ),
              child,
            ],
          ),
        ),
      );
    }
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(radius),
    );
    final topColor = isDark
        ? const Color(0xFF2C3550).withValues(alpha: 0.74)
        : Colors.white.withValues(alpha: 0.80);
    final bottomColor = isDark
        ? const Color(0xFF10141F).withValues(alpha: 0.64)
        : const Color(0xFFE8EDFF).withValues(alpha: 0.64);
    final rim = Colors.white.withValues(alpha: isDark ? 0.28 : 0.88);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.50 : 0.20),
            blurRadius: radius * 1.7,
            offset: Offset(0, radius * 0.55),
          ),
        ],
      ),
      child: ClipPath(
        clipper: ShapeBorderClipper(shape: shape),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(
            sigmaX: blurSigma,
            sigmaY: blurSigma,
            tileMode: ui.TileMode.clamp,
          ),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[topColor, bottomColor],
              ),
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(radius),
                side: BorderSide(color: rim, width: 0.9),
              ),
            ),
            child: Stack(
              children: <Widget>[
                Positioned(
                  left: radius * 0.8,
                  right: radius * 0.8,
                  top: 0.7,
                  height: 1.0,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(1),
                      gradient: LinearGradient(
                        colors: <Color>[
                          Colors.white.withValues(alpha: 0.0),
                          Colors.white.withValues(alpha: isDark ? 0.42 : 0.9),
                          Colors.white.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StartContextMenuRow extends StatefulWidget {
  const _StartContextMenuRow({
    required this.action,
    required this.fg,
    required this.subFg,
    this.id = 'ctx_row',
    this.scale = 1.0,
  });

  final String id;
  final _StartMenuAction action;
  final Color fg;
  final Color subFg;
  final double scale;

  @override
  State<_StartContextMenuRow> createState() => _StartContextMenuRowState();
}

class _StartContextMenuRowState extends State<_StartContextMenuRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    final destructive = widget.action.destructive;
    final hoverAccent = destructive ? const Color(0xFFFF453A) : widget.fg;
    final iconColor = destructive
        ? (_hovered ? const Color(0xFFFF453A) : widget.subFg)
        : widget.fg;
    final textColor = destructive && _hovered
        ? const Color(0xFFFF453A)
        : widget.fg;
    return LiquidBubbleItem(
      id: widget.id,
      borderRadius: 9.0 * s,
      destructive: destructive,
      tintColor: _hovered
          ? (destructive
                ? const Color(0xFFFF453A).withValues(alpha: 0.14)
                : hoverAccent.withValues(alpha: 0.10))
          : null,
      onHoverChanged: (v) => setState(() => _hovered = v),
      onTap: widget.action.onTap,
      child: Container(
        height: 31 * s,
        padding: EdgeInsets.symmetric(horizontal: 9 * s),
        child: Row(
          children: <Widget>[
            Icon(widget.action.icon, size: 14 * s, color: iconColor),
            SizedBox(width: 8 * s),
            Expanded(
              child: Text(
                widget.action.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: textColor,
                  fontSize: 12 * s,
                  fontWeight: _hovered ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RenameDialogButton extends StatefulWidget {
  const _RenameDialogButton({
    required this.label,
    required this.fg,
    required this.onTap,
    this.background,
    this.scale = 1.0,
  });

  final String label;
  final Color fg;
  final VoidCallback onTap;
  final Color? background;
  final double scale;

  @override
  State<_RenameDialogButton> createState() => _RenameDialogButtonState();
}

class _RenameDialogButtonState extends State<_RenameDialogButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.background;
    final s = widget.scale;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          padding: EdgeInsets.symmetric(horizontal: 14 * s, vertical: 7 * s),
          decoration: BoxDecoration(
            color: bg != null
                ? bg.withValues(alpha: _hovered ? 0.88 : 1.0)
                : widget.fg.withValues(alpha: _hovered ? 0.14 : 0.06),
            borderRadius: BorderRadius.circular(9 * s),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              color: widget.fg,
              fontSize: 12 * s,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
