import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// User-selectable Start Menu size presets. Each preset maps to a distinct
/// panel size, icon scale, grid column count and layout density (defined by
/// [StartMenuLayoutSpec]).
enum StartMenuSize {
  /// Compact 548 x 496 panel with 5 columns (the original Start Menu layout).
  compact('compact'),

  /// Standard 668 x 600 panel with a 6-column grid (default).
  standard('standard'),

  /// Large 820 x 720 panel with a 7-column grid and bigger icons.
  large('large'),

  /// Extra-large 900 x 800 panel with an 8-column grid and the largest icons.
  extraLarge('extraLarge');

  const StartMenuSize(this.wire);

  /// Stable identifier persisted in `config.json`.
  final String wire;

  static StartMenuSize fromWire(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    for (final size in StartMenuSize.values) {
      if (size.wire.toLowerCase() == value) return size;
    }
    return StartMenuSize.standard;
  }
}

/// Layout + visual metrics for one [StartMenuSize]. Shared by the Start Menu
/// widget (panel size, columns, icon/typography scale) and the settings app.
class StartMenuLayoutSpec {
  const StartMenuLayoutSpec({
    required this.size,
    required this.label,
    required this.width,
    required this.height,
    required this.radius,
    required this.scale,
    required this.columns,
    required this.folderColumns,
    required this.letterColumns,
    required this.recentColumns,
    required this.gridAspect,
    required this.folderAspect,
  });

  final StartMenuSize size;
  final String label;
  final double width;
  final double height;
  final double radius;

  /// Uniform multiplier applied to icons, typography, paddings and spacing.
  final double scale;
  final int columns;
  final int folderColumns;
  final int letterColumns;
  final int recentColumns;
  final double gridAspect;
  final double folderAspect;

  String get summary =>
      '$label · ${width.round()} × ${height.round()} · $columns 列 · 图标 ×${scale.toStringAsFixed(2)}';

  static const StartMenuLayoutSpec compact = StartMenuLayoutSpec(
    size: StartMenuSize.compact,
    label: '紧凑',
    width: 548,
    height: 496,
    radius: 24,
    scale: 1.0,
    columns: 5,
    folderColumns: 4,
    letterColumns: 7,
    recentColumns: 2,
    gridAspect: 1.04,
    folderAspect: 0.92,
  );

  static const StartMenuLayoutSpec standard = StartMenuLayoutSpec(
    size: StartMenuSize.standard,
    label: '标准',
    width: 668,
    height: 600,
    radius: 24,
    scale: 1.10,
    columns: 6,
    folderColumns: 5,
    letterColumns: 8,
    recentColumns: 2,
    gridAspect: 1.0,
    folderAspect: 0.95,
  );

  static const StartMenuLayoutSpec large = StartMenuLayoutSpec(
    size: StartMenuSize.large,
    label: '大',
    width: 820,
    height: 720,
    radius: 24,
    scale: 1.20,
    columns: 7,
    folderColumns: 6,
    letterColumns: 10,
    recentColumns: 4,
    gridAspect: 0.94,
    folderAspect: 0.98,
  );

  static const StartMenuLayoutSpec extraLarge = StartMenuLayoutSpec(
    size: StartMenuSize.extraLarge,
    label: '超大',
    width: 900,
    height: 800,
    radius: 24,
    scale: 1.30,
    columns: 8,
    folderColumns: 7,
    letterColumns: 12,
    recentColumns: 4,
    gridAspect: 0.86,
    folderAspect: 1.0,
  );

  static StartMenuLayoutSpec of(StartMenuSize size) => switch (size) {
    StartMenuSize.compact => compact,
    StartMenuSize.standard => standard,
    StartMenuSize.large => large,
    StartMenuSize.extraLarge => extraLarge,
  };
}

class AppWindowInstance {
  const AppWindowInstance({
    required this.hwnd,
    required this.title,
    required this.isActive,
    required this.isMinimized,
    this.iconSlot = -1,
  });

  factory AppWindowInstance.fromMap(Map<Object?, Object?> map) {
    return AppWindowInstance(
      hwnd: (map['hwnd'] as num?)?.toInt() ?? 0,
      title: (map['title'] as String?) ?? '',
      isActive: (map['isActive'] as bool?) ?? false,
      isMinimized: (map['isMinimized'] as bool?) ?? false,
      iconSlot: (map['iconSlot'] as num?)?.toInt() ?? -1,
    );
  }

  final int hwnd;
  final String title;
  final bool isActive;
  final bool isMinimized;
  final int iconSlot;

  bool sameStateAs(AppWindowInstance other) =>
      hwnd == other.hwnd &&
      title == other.title &&
      isActive == other.isActive &&
      isMinimized == other.isMinimized &&
      iconSlot == other.iconSlot;
}

class AppWindowItem {
  const AppWindowItem({
    required this.hwnd,
    required this.title,
    required this.isActive,
    required this.isMinimized,
    required this.iconPng,
    this.groupKey = '',
    this.appName = '',
    this.exePath = '',
    this.aumid = '',
    this.isPinned = false,
    bool? isRunning,
    this.iconSlot = -1,
    this.subWindows = const [],
  }) : isRunning = isRunning ?? (hwnd != 0);

  factory AppWindowItem.fromMap(Map<Object?, Object?> map) {
    final rawPng = map['iconPng'];
    final hwnd = (map['hwnd'] as num?)?.toInt() ?? 0;
    final rawSubs = map['subWindows'];
    final subWindows = rawSubs is List<Object?>
        ? rawSubs
            .whereType<Map<Object?, Object?>>()
            .map(AppWindowInstance.fromMap)
            .where((w) => w.hwnd != 0)
            .toList(growable: false)
        : const <AppWindowInstance>[];
    return AppWindowItem(
      hwnd: hwnd,
      title: (map['title'] as String?) ?? '',
      groupKey: (map['groupKey'] as String?) ?? '',
      appName: (map['appName'] as String?) ?? '',
      exePath: (map['exePath'] as String?) ?? '',
      aumid: (map['aumid'] as String?) ?? '',
      isActive: (map['isActive'] as bool?) ?? false,
      isMinimized: (map['isMinimized'] as bool?) ?? false,
      isPinned: (map['isPinned'] as bool?) ?? false,
      isRunning: (map['isRunning'] as bool?) ??
          (hwnd != 0 || subWindows.isNotEmpty),
      iconPng: rawPng is Uint8List ? rawPng : Uint8List(0),
      iconSlot: (map['iconSlot'] as num?)?.toInt() ?? -1,
      subWindows: subWindows,
    );
  }

  final int hwnd;
  final String title;
  final String groupKey;
  final String appName;
  final String exePath;
  final String aumid;
  final bool isActive;
  final bool isMinimized;
  final bool isPinned;
  final bool isRunning;
  final Uint8List iconPng;
  final int iconSlot;
  final List<AppWindowInstance> subWindows;

  /// Friendly application name (independent of the live window/tab title).
  String get displayAppName => appName.isNotEmpty ? appName : title;

  /// Stable grouping identifier across refreshes.
  String get effectiveGroupKey {
    if (groupKey.isNotEmpty) return groupKey;
    if (exePath.isNotEmpty) return 'exe:${exePath.toLowerCase()}';
    if (aumid.isNotEmpty) return 'aumid:${aumid.toLowerCase()}';
    return 'hwnd:$hwnd';
  }

  /// Normalized list of running top-level windows belonging to this group.
  List<AppWindowInstance> get effectiveSubWindows {
    if (subWindows.isNotEmpty) return subWindows;
    if (isRunning && hwnd != 0) {
      return [
        AppWindowInstance(
          hwnd: hwnd,
          title: title,
          isActive: isActive,
          isMinimized: isMinimized,
          iconSlot: iconSlot,
        ),
      ];
    }
    return const [];
  }

  int get windowCount => effectiveSubWindows.length;
  bool get hasMultipleWindows => windowCount >= 2;

  AppWindowItem copyWith({
    int? hwnd,
    String? title,
    String? groupKey,
    String? appName,
    String? exePath,
    String? aumid,
    bool? isActive,
    bool? isMinimized,
    bool? isPinned,
    bool? isRunning,
    Uint8List? iconPng,
    int? iconSlot,
    List<AppWindowInstance>? subWindows,
  }) {
    return AppWindowItem(
      hwnd: hwnd ?? this.hwnd,
      title: title ?? this.title,
      groupKey: groupKey ?? this.groupKey,
      appName: appName ?? this.appName,
      exePath: exePath ?? this.exePath,
      aumid: aumid ?? this.aumid,
      isActive: isActive ?? this.isActive,
      isMinimized: isMinimized ?? this.isMinimized,
      isPinned: isPinned ?? this.isPinned,
      isRunning: isRunning ?? this.isRunning,
      iconPng: iconPng ?? this.iconPng,
      iconSlot: iconSlot ?? this.iconSlot,
      subWindows: subWindows ?? this.subWindows,
    );
  }

  bool sameStateAs(AppWindowItem other) {
    if (hwnd != other.hwnd ||
        title != other.title ||
        groupKey != other.groupKey ||
        appName != other.appName ||
        exePath != other.exePath ||
        aumid != other.aumid ||
        isActive != other.isActive ||
        isMinimized != other.isMinimized ||
        isPinned != other.isPinned ||
        isRunning != other.isRunning ||
        iconSlot != other.iconSlot ||
        subWindows.length != other.subWindows.length) {
      return false;
    }
    for (var i = 0; i < subWindows.length; i++) {
      if (!subWindows[i].sameStateAs(other.subWindows[i])) {
        return false;
      }
    }
    return true;
  }
}

class SystemStatus {
  const SystemStatus({
    this.volume = 0.7,
    this.muted = false,
    this.networkConnected = true,
    this.networkType = 'wifi',
    this.trayOverflowOpen = false,
    this.updatePending = false,
    this.imeLabel = '',
  });

  factory SystemStatus.fromMap(Map<Object?, Object?> map) {
    return SystemStatus(
      volume: (map['volume'] as num?)?.toDouble() ?? 0.7,
      muted: (map['muted'] as bool?) ?? false,
      networkConnected: (map['networkConnected'] as bool?) ?? true,
      networkType: (map['networkType'] as String?) ?? 'wifi',
      trayOverflowOpen: (map['trayOverflowOpen'] as bool?) ?? false,
      updatePending: (map['updatePending'] as bool?) ?? false,
      imeLabel: (map['imeLabel'] as String?) ?? '',
    );
  }

  final double volume;
  final bool muted;
  final bool networkConnected;
  final String networkType;
  final bool trayOverflowOpen;
  final bool updatePending;
  final String imeLabel;

  SystemStatus copyWith({
    double? volume,
    bool? muted,
    bool? networkConnected,
    String? networkType,
    bool? trayOverflowOpen,
    bool? updatePending,
    String? imeLabel,
  }) {
    return SystemStatus(
      volume: volume ?? this.volume,
      muted: muted ?? this.muted,
      networkConnected: networkConnected ?? this.networkConnected,
      networkType: networkType ?? this.networkType,
      trayOverflowOpen: trayOverflowOpen ?? this.trayOverflowOpen,
      updatePending: updatePending ?? this.updatePending,
      imeLabel: imeLabel ?? this.imeLabel,
    );
  }

  bool sameStateAs(SystemStatus other) =>
      (volume - other.volume).abs() < 0.005 &&
      muted == other.muted &&
      networkConnected == other.networkConnected &&
      networkType == other.networkType &&
      trayOverflowOpen == other.trayOverflowOpen &&
      updatePending == other.updatePending;
}

class ClashHotkeyStatus {
  const ClashHotkeyStatus({
    this.clashRunning = false,
    this.globalHotkeyEnabled = false,
    this.uipiBlocked = false,
    this.clientName = '',
    this.ruleHotkey = '',
    this.globalHotkey = '',
    this.directHotkey = '',
    this.cycleHotkey = '',
  });

  factory ClashHotkeyStatus.fromMap(Map<Object?, Object?> map) {
    return ClashHotkeyStatus(
      clashRunning: (map['clashRunning'] as bool?) ?? false,
      globalHotkeyEnabled: (map['globalHotkeyEnabled'] as bool?) ?? false,
      uipiBlocked: (map['uipiBlocked'] as bool?) ?? false,
      clientName: (map['clientName'] as String?) ?? '',
      ruleHotkey: (map['ruleHotkey'] as String?) ?? '',
      globalHotkey: (map['globalHotkey'] as String?) ?? '',
      directHotkey: (map['directHotkey'] as String?) ?? '',
      cycleHotkey: (map['cycleHotkey'] as String?) ?? '',
    );
  }

  final bool clashRunning;
  final bool globalHotkeyEnabled;
  final bool uipiBlocked;
  final String clientName;
  final String ruleHotkey;
  final String globalHotkey;
  final String directHotkey;
  final String cycleHotkey;

  bool get hasDirectHotkeys =>
      ruleHotkey.isNotEmpty ||
      globalHotkey.isNotEmpty ||
      directHotkey.isNotEmpty;

  bool get hasAnyDetectedHotkey =>
      hasDirectHotkeys || cycleHotkey.isNotEmpty;
}

class StartupStatus {
  const StartupStatus({
    this.enabled = false,
    this.useScheduledTask = false,
    this.runElevated = false,
    this.isElevated = false,
    this.taskbarRunning = false,
    this.ok = true,
  });

  factory StartupStatus.fromMap(Map<Object?, Object?> map) {
    return StartupStatus(
      enabled: (map['enabled'] as bool?) ?? false,
      useScheduledTask: (map['useScheduledTask'] as bool?) ?? false,
      runElevated: (map['runElevated'] as bool?) ?? false,
      isElevated: (map['isElevated'] as bool?) ?? false,
      taskbarRunning: (map['taskbarRunning'] as bool?) ?? false,
      ok: (map['ok'] as bool?) ?? true,
    );
  }

  final bool enabled;
  final bool useScheduledTask;
  final bool runElevated;
  final bool isElevated;
  final bool taskbarRunning;
  final bool ok;
}

class ElevationStatus {
  const ElevationStatus({
    this.ok = true,
    this.isElevated = false,
    this.taskbarRunning = false,
    this.settingsElevated = false,
    this.captureBackend = '',
    this.screenshotVisible = true,
    this.reason = '',
  });

  factory ElevationStatus.fromMap(Map<Object?, Object?> map) {
    return ElevationStatus(
      ok: (map['ok'] as bool?) ?? true,
      isElevated: (map['isElevated'] as bool?) ?? false,
      taskbarRunning: (map['taskbarRunning'] as bool?) ?? false,
      settingsElevated: (map['settingsElevated'] as bool?) ?? false,
      captureBackend: (map['captureBackend'] as String?) ?? '',
      screenshotVisible: (map['screenshotVisible'] as bool?) ?? true,
      reason: (map['reason'] as String?) ?? '',
    );
  }

  final bool ok;
  final bool isElevated;
  final bool taskbarRunning;
  final bool settingsElevated;
  final String captureBackend;
  final bool screenshotVisible;
  final String reason;
}

class AudioOutputDevice {
  const AudioOutputDevice({
    required this.id,
    required this.name,
    required this.isDefault,
  });

  factory AudioOutputDevice.fromMap(Map<Object?, Object?> map) {
    return AudioOutputDevice(
      id: (map['id'] as String?) ?? '',
      name: (map['name'] as String?) ?? '',
      isDefault: (map['isDefault'] as bool?) ?? false,
    );
  }

  final String id;
  final String name;
  final bool isDefault;
}

class TrayIconItem {
  const TrayIconItem({
    required this.id,
    required this.hwnd,
    required this.uid,
    required this.tooltip,
    this.exePath = '',
    this.iconSlot = -1,
  });

  factory TrayIconItem.fromMap(Map<Object?, Object?> map) {
    return TrayIconItem(
      id: (map['id'] as num?)?.toInt() ?? 0,
      hwnd: (map['hwnd'] as num?)?.toInt() ?? 0,
      uid: (map['uid'] as num?)?.toInt() ?? 0,
      tooltip: (map['tooltip'] as String?) ?? '',
      exePath: (map['exePath'] as String?) ?? '',
      iconSlot: (map['iconSlot'] as num?)?.toInt() ?? -1,
    );
  }

  final int id;
  final int hwnd;
  final int uid;
  final String tooltip;
  final String exePath;
  final int iconSlot;
}

class ControlCenterState {
  const ControlCenterState({
    this.audioDevices = const [],
    this.ethernetConnected = false,
    this.wifiAvailable = false,
    this.wifiRadioOn = false,
    this.wifiConnected = false,
    this.wifiSsid = '',
    this.wifiSignal = 0,
    this.bluetoothAvailable = false,
    this.bluetoothOn = false,
    this.clashConnected = false,
    this.clashMode = '',
    this.hasBattery = false,
    this.batteryPercent = 100,
    this.acOnline = true,
  });

  factory ControlCenterState.fromMap(Map<Object?, Object?> map) {
    final rawDevices = map['audioDevices'];
    final devices = rawDevices is List<Object?>
        ? rawDevices
            .whereType<Map<Object?, Object?>>()
            .map(AudioOutputDevice.fromMap)
            .where((d) => d.id.isNotEmpty)
            .toList(growable: false)
        : const <AudioOutputDevice>[];
    final wifiConn = (map['wifiConnected'] as bool?) ?? false;
    return ControlCenterState(
      audioDevices: devices,
      ethernetConnected: (map['ethernetConnected'] as bool?) ?? false,
      wifiAvailable: (map['wifiAvailable'] as bool?) ?? false,
      wifiRadioOn: (map['wifiRadioOn'] as bool?) ?? wifiConn,
      wifiConnected: wifiConn,
      wifiSsid: (map['wifiSsid'] as String?) ?? '',
      wifiSignal: (map['wifiSignal'] as num?)?.toInt() ?? 0,
      bluetoothAvailable: (map['bluetoothAvailable'] as bool?) ?? false,
      bluetoothOn: (map['bluetoothOn'] as bool?) ?? false,
      clashConnected: (map['clashConnected'] as bool?) ?? false,
      clashMode: (map['clashMode'] as String?) ?? '',
      hasBattery: (map['hasBattery'] as bool?) ?? false,
      batteryPercent: (map['batteryPercent'] as num?)?.toInt() ?? 100,
      acOnline: (map['acOnline'] as bool?) ?? true,
    );
  }

  final List<AudioOutputDevice> audioDevices;
  final bool ethernetConnected;
  final bool wifiAvailable;
  final bool wifiRadioOn;
  final bool wifiConnected;
  final String wifiSsid;
  final int wifiSignal;
  final bool bluetoothAvailable;
  final bool bluetoothOn;
  final bool clashConnected;
  final String clashMode;
  final bool hasBattery;
  final int batteryPercent;
  final bool acOnline;

  ControlCenterState copyWith({
    List<AudioOutputDevice>? audioDevices,
    bool? ethernetConnected,
    bool? wifiAvailable,
    bool? wifiRadioOn,
    bool? wifiConnected,
    String? wifiSsid,
    int? wifiSignal,
    bool? bluetoothAvailable,
    bool? bluetoothOn,
    bool? clashConnected,
    String? clashMode,
    bool? hasBattery,
    int? batteryPercent,
    bool? acOnline,
  }) {
    return ControlCenterState(
      audioDevices: audioDevices ?? this.audioDevices,
      ethernetConnected: ethernetConnected ?? this.ethernetConnected,
      wifiAvailable: wifiAvailable ?? this.wifiAvailable,
      wifiRadioOn: wifiRadioOn ?? this.wifiRadioOn,
      wifiConnected: wifiConnected ?? this.wifiConnected,
      wifiSsid: wifiSsid ?? this.wifiSsid,
      wifiSignal: wifiSignal ?? this.wifiSignal,
      bluetoothAvailable: bluetoothAvailable ?? this.bluetoothAvailable,
      bluetoothOn: bluetoothOn ?? this.bluetoothOn,
      clashConnected: clashConnected ?? this.clashConnected,
      clashMode: clashMode ?? this.clashMode,
      hasBattery: hasBattery ?? this.hasBattery,
      batteryPercent: batteryPercent ?? this.batteryPercent,
      acOnline: acOnline ?? this.acOnline,
    );
  }
}

class StartMenuAppItem {
  const StartMenuAppItem({
    required this.name,
    this.shortcutPath = '',
    this.id = '',
    this.aumid = '',
    this.launchType = 'win32',
    this.targetPath = '',
    this.folderName = '',
    this.folderGroupKey = '',
    this.groupKey = '',
    this.sortKey = '',
    this.searchAliases = '',
    this.iconSlot = -1,
    this.installedTime = 0,
    this.isRecentlyAdded = false,
    this.isSystemApp = false,
    this.isAuxiliary = false,
  });

  factory StartMenuAppItem.fromMap(Map<Object?, Object?> map) {
    final shortcutPath = ((map['shortcutPath'] as String?) ?? '').trim();
    final targetPath = ((map['targetPath'] as String?) ?? '').trim();
    final aumid = ((map['aumid'] as String?) ?? '').trim();
    var id = ((map['id'] as String?) ?? '').trim();
    if (id.isEmpty) {
      id = aumid.isNotEmpty
          ? aumid
          : (shortcutPath.isNotEmpty ? shortcutPath : targetPath);
    }

    var name = ((map['name'] as String?) ?? '').trim();
    if (name.isEmpty) {
      name = _fallbackNameFromPaths(
        shortcutPath: shortcutPath,
        targetPath: targetPath,
        aumid: aumid,
        id: id,
      );
    }

    var launchType = ((map['launchType'] as String?) ?? '').trim().toLowerCase();
    if (launchType.isEmpty) {
      launchType = (aumid.isNotEmpty && shortcutPath.isEmpty && targetPath.isEmpty)
          ? 'uwp'
          : 'win32';
    }

    return StartMenuAppItem(
      id: id,
      aumid: aumid,
      name: name,
      launchType: launchType,
      shortcutPath: shortcutPath,
      targetPath: targetPath,
      folderName: ((map['folderName'] as String?) ?? '').trim(),
      folderGroupKey: ((map['folderGroupKey'] as String?) ?? '').trim(),
      groupKey: ((map['groupKey'] as String?) ?? '').trim(),
      sortKey: ((map['sortKey'] as String?) ?? '').trim(),
      searchAliases: ((map['searchAliases'] as String?) ?? '').trim(),
      iconSlot: (map['iconSlot'] as num?)?.toInt() ?? -1,
      installedTime: (map['installedTime'] as num?)?.toInt() ?? 0,
      isRecentlyAdded: (map['isRecentlyAdded'] as bool?) ?? false,
      isSystemApp: (map['isSystemApp'] as bool?) ?? false,
      isAuxiliary: (map['isAuxiliary'] as bool?) ?? false,
    );
  }

  static String _stemFromPath(String path) {
    if (path.isEmpty) return '';
    final sep = path.lastIndexOf(RegExp(r'[\\/]'));
    final file = sep >= 0 ? path.substring(sep + 1) : path;
    final dot = file.lastIndexOf('.');
    return (dot > 0 ? file.substring(0, dot) : file).trim();
  }

  static String _fallbackNameFromPaths({
    required String shortcutPath,
    required String targetPath,
    required String aumid,
    required String id,
  }) {
    final lnkStem = _stemFromPath(shortcutPath);
    if (lnkStem.isNotEmpty) return lnkStem;
    final exeStem = _stemFromPath(targetPath);
    if (exeStem.isNotEmpty) return exeStem;
    if (aumid.isNotEmpty) {
      final bang = aumid.lastIndexOf('!');
      if (bang >= 0 && bang + 1 < aumid.length) {
        final tail = aumid.substring(bang + 1).trim();
        if (tail.isNotEmpty && tail.toLowerCase() != 'app') {
          return tail;
        }
      }
      return aumid;
    }
    return id;
  }

  final String id;
  final String aumid;
  final String name;
  final String launchType;
  final String shortcutPath;
  final String targetPath;
  final String folderName;
  final String folderGroupKey;
  final String groupKey;
  final String sortKey;
  final String searchAliases;
  final int iconSlot;

  /// Unix timestamp (seconds) when the app shortcut / package was installed.
  final int installedTime;
  final bool isRecentlyAdded;
  final bool isSystemApp;
  final bool isAuxiliary;

  bool get hasLaunchTarget =>
      aumid.isNotEmpty || shortcutPath.isNotEmpty || targetPath.isNotEmpty;

  String get effectivePinId {
    if (aumid.isNotEmpty) return aumid;
    if (targetPath.isNotEmpty) return targetPath;
    if (shortcutPath.isNotEmpty) return shortcutPath;
    return id;
  }

  String get effectiveId => id.isNotEmpty ? id : effectivePinId;

  String get effectiveLaunchPath =>
      shortcutPath.isNotEmpty ? shortcutPath : targetPath;

  String get executableStem =>
      _stemFromPath(targetPath.isNotEmpty ? targetPath : shortcutPath);

  /// Normalized `"#"` or `"A".."Z"` bucket key, falling back cleanly when
  /// [groupKey] is omitted in legacy payloads or tests.
  String get normalizedGroupKey => computeGroupKey(groupKey, name);

  static String computeGroupKey(String rawGroupKey, String fallbackLabel) {
    final cleaned = rawGroupKey.replaceAll('拼音', '').trim().toUpperCase();
    if (cleaned.length == 1) {
      final code = cleaned.codeUnitAt(0);
      if (code >= 0x41 && code <= 0x5A) {
        return cleaned;
      }
    }
    if (cleaned == '#') return '#';
    final trimmed = fallbackLabel.trim();
    if (trimmed.isNotEmpty) {
      final first = trimmed.codeUnitAt(0);
      if (first >= 0x41 && first <= 0x5A) {
        return String.fromCharCode(first);
      }
      if (first >= 0x61 && first <= 0x7A) {
        return String.fromCharCode(first - 32);
      }
    }
    return '#';
  }
}

/// One top-level entry in the Start Menu pinned layout: either a single
/// pinned app or an Android-style folder containing one or more apps.
sealed class StartPinnedEntry {
  const StartPinnedEntry();

  String get key;

  Map<String, Object?> toJson();

  factory StartPinnedEntry.fromMap(Map<Object?, Object?> map) {
    final type = ((map['type'] as String?) ?? '').trim().toLowerCase();
    if (type == 'folder') {
      return StartPinnedFolder.fromMap(map);
    }
    return StartPinnedApp.fromMap(map);
  }
}

class StartPinnedApp extends StartPinnedEntry {
  const StartPinnedApp({required this.app});

  factory StartPinnedApp.fromMap(Map<Object?, Object?> map) {
    return StartPinnedApp(app: StartMenuAppItem.fromMap(map));
  }

  final StartMenuAppItem app;

  @override
  String get key => app.effectiveId;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'app',
    'id': app.effectiveId,
    'name': app.name,
    'aumid': app.aumid,
    'shortcutPath': app.shortcutPath,
    'targetPath': app.targetPath,
    'launchType': app.launchType,
    'iconSlot': app.iconSlot,
  };
}

class StartPinnedFolder extends StartPinnedEntry {
  const StartPinnedFolder({
    required this.folderId,
    required this.name,
    required this.apps,
  });

  factory StartPinnedFolder.fromMap(Map<Object?, Object?> map) {
    final rawApps = map['apps'];
    final apps = rawApps is List<Object?>
        ? rawApps
              .whereType<Map<Object?, Object?>>()
              .map(StartMenuAppItem.fromMap)
              .where((a) => a.name.isNotEmpty && a.hasLaunchTarget)
              .toList(growable: false)
        : const <StartMenuAppItem>[];
    final id = ((map['id'] as String?) ?? '').trim();
    final rawName = ((map['name'] as String?) ?? '').trim();
    return StartPinnedFolder(
      folderId: id.isNotEmpty
          ? id
          : 'folder:${apps.map((a) => a.effectiveId).join('|').hashCode}',
      name: rawName.isNotEmpty ? rawName : '文件夹',
      apps: apps,
    );
  }

  final String folderId;
  final String name;
  final List<StartMenuAppItem> apps;

  @override
  String get key => folderId;

  StartPinnedFolder copyWith({String? name, List<StartMenuAppItem>? apps}) {
    return StartPinnedFolder(
      folderId: folderId,
      name: name ?? this.name,
      apps: apps ?? this.apps,
    );
  }

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'folder',
    'id': folderId,
    'name': name,
    'apps': [
      for (final app in apps)
        <String, Object?>{
          'id': app.effectiveId,
          'name': app.name,
          'aumid': app.aumid,
          'shortcutPath': app.shortcutPath,
          'targetPath': app.targetPath,
          'launchType': app.launchType,
          'iconSlot': app.iconSlot,
        },
    ],
  };
}

class StartMenuData {
  const StartMenuData({
    this.userName = 'Windows',
    this.userAvatarPath = '',
    this.revision = 0,
    this.isScanning = false,
    this.apps = const [],
    this.recentApps = const [],
    this.pinnedLayout,
  });

  factory StartMenuData.fromMap(Map<Object?, Object?> map) {
    List<StartMenuAppItem> parseList(Object? raw) {
      if (raw is! List<Object?>) return const <StartMenuAppItem>[];
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(StartMenuAppItem.fromMap)
          .where((a) => a.name.isNotEmpty && a.hasLaunchTarget)
          .toList(growable: false);
    }

    List<StartPinnedEntry>? parseLayout(Object? raw) {
      if (raw is! List<Object?>) return null;
      final entries = <StartPinnedEntry>[];
      for (final item in raw.whereType<Map<Object?, Object?>>()) {
        final entry = StartPinnedEntry.fromMap(item);
        if (entry is StartPinnedApp) {
          if (entry.app.name.isEmpty || !entry.app.hasLaunchTarget) continue;
          entries.add(entry);
        } else if (entry is StartPinnedFolder) {
          if (entry.apps.isNotEmpty) entries.add(entry);
        }
      }
      return entries;
    }

    return StartMenuData(
      userName: ((map['userName'] as String?) ?? 'Windows').trim().isNotEmpty
          ? ((map['userName'] as String?) ?? 'Windows').trim()
          : 'Windows',
      userAvatarPath: ((map['userAvatarPath'] as String?) ?? '').trim(),
      revision: (map['revision'] as num?)?.toInt() ?? 0,
      isScanning: (map['isScanning'] as bool?) ?? false,
      apps: parseList(map['apps']),
      recentApps: parseList(map['recentApps']),
      pinnedLayout: parseLayout(map['pinnedLayout']),
    );
  }

  final String userName;
  final String userAvatarPath;
  final int revision;
  final bool isScanning;
  final List<StartMenuAppItem> apps;
  final List<StartMenuAppItem> recentApps;

  /// Ordered Start Menu pinned layout (apps + folders) owned by the native
  /// start-pin store. `null` means the payload did not carry one (legacy
  /// callers / tests), in which case the widget falls back to [pinnedWindows].
  final List<StartPinnedEntry>? pinnedLayout;
}

class EverythingStatus {
  const EverythingStatus({
    this.running = false,
    this.installed = false,
  });

  factory EverythingStatus.fromMap(Map<Object?, Object?> map) {
    return EverythingStatus(
      running: (map['running'] as bool?) ?? false,
      installed: (map['installed'] as bool?) ?? false,
    );
  }

  final bool running;
  final bool installed;
}

class EverythingSearchItem {
  const EverythingSearchItem({
    required this.name,
    required this.parentPath,
    required this.fullPath,
    required this.isFolder,
    this.sizeBytes = -1,
    this.modifiedSec = 0,
    this.iconSlot = -1,
  });

  factory EverythingSearchItem.fromMap(Map<Object?, Object?> map) {
    return EverythingSearchItem(
      name: (map['name'] as String?) ?? '',
      parentPath: (map['parentPath'] as String?) ?? '',
      fullPath: (map['fullPath'] as String?) ?? '',
      isFolder: (map['isFolder'] as bool?) ?? false,
      sizeBytes: (map['sizeBytes'] as num?)?.toInt() ?? -1,
      modifiedSec: (map['modifiedSec'] as num?)?.toInt() ?? 0,
      iconSlot: (map['iconSlot'] as num?)?.toInt() ?? -1,
    );
  }

  final String name;
  final String parentPath;
  final String fullPath;
  final bool isFolder;
  final int sizeBytes;
  final int modifiedSec;
  final int iconSlot;
}

class EverythingSearchResponse {
  const EverythingSearchResponse({
    this.requestId = 0,
    this.query = '',
    this.everythingRunning = false,
    this.succeeded = false,
    this.totalCount = 0,
    this.items = const [],
  });

  factory EverythingSearchResponse.fromMap(Map<Object?, Object?> map) {
    final rawItems = map['items'];
    final items = rawItems is List<Object?>
        ? rawItems
            .whereType<Map<Object?, Object?>>()
            .map(EverythingSearchItem.fromMap)
            .where((e) => e.name.isNotEmpty)
            .toList(growable: false)
        : const <EverythingSearchItem>[];
    return EverythingSearchResponse(
      requestId: (map['requestId'] as num?)?.toInt() ?? 0,
      query: (map['query'] as String?) ?? '',
      everythingRunning: (map['everythingRunning'] as bool?) ?? false,
      succeeded: (map['succeeded'] as bool?) ?? false,
      totalCount: (map['totalCount'] as num?)?.toInt() ?? 0,
      items: items,
    );
  }

  final int requestId;
  final String query;
  final bool everythingRunning;
  final bool succeeded;
  final int totalCount;
  final List<EverythingSearchItem> items;
}

class BackdropInfo {
  const BackdropInfo({
    this.textureId = -1,
    this.captureWidth = 0,
    this.captureHeight = 0,
    this.marginLeft = 0,
    this.marginTop = 0,
    this.marginRight = 0,
    this.marginBottom = 0,
    this.overlayTextureId = -1,
    this.overlayOriginX = 0,
    this.overlayOriginY = 0,
    this.overlayWidth = 0,
    this.overlayHeight = 0,
    this.nativeTaskbarHidden = false,
    this.excludeFromCapture = true,
    this.iconAtlasTextureId = -1,
    this.iconAtlasCols = 16,
    this.iconAtlasRows = 16,
    this.startMenuAtlasTextureId = -1,
    this.startMenuAtlasCols = 24,
    this.startMenuAtlasRows = 24,
    this.searchAtlasTextureId = -1,
    this.searchAtlasCols = 8,
    this.searchAtlasRows = 8,
    this.isDocked = false,
    this.monitorWidth = 0.0,
    this.floatingWidth = 0.0,
    this.dockedHeight = 48.0,
    this.bottomZoneHeight = 68.0,
    this.headroomHeight = 640.0,
  });

  factory BackdropInfo.fromMap(Map<Object?, Object?> map) {
    return BackdropInfo(
      textureId: (map['textureId'] as num?)?.toInt() ?? -1,
      captureWidth: (map['captureWidth'] as num?)?.toInt() ?? 0,
      captureHeight: (map['captureHeight'] as num?)?.toInt() ?? 0,
      marginLeft: (map['marginLeft'] as num?)?.toInt() ?? 0,
      marginTop: (map['marginTop'] as num?)?.toInt() ?? 0,
      marginRight: (map['marginRight'] as num?)?.toInt() ?? 0,
      marginBottom: (map['marginBottom'] as num?)?.toInt() ?? 0,
      overlayTextureId: (map['overlayTextureId'] as num?)?.toInt() ?? -1,
      overlayOriginX: (map['overlayOriginX'] as num?)?.toInt() ?? 0,
      overlayOriginY: (map['overlayOriginY'] as num?)?.toInt() ?? 0,
      overlayWidth: (map['overlayWidth'] as num?)?.toInt() ?? 0,
      overlayHeight: (map['overlayHeight'] as num?)?.toInt() ?? 0,
      nativeTaskbarHidden: (map['nativeTaskbarHidden'] as bool?) ?? false,
      excludeFromCapture: (map['excludeFromCapture'] as bool?) ?? true,
      iconAtlasTextureId: (map['iconAtlasTextureId'] as num?)?.toInt() ?? -1,
      iconAtlasCols: (map['iconAtlasCols'] as num?)?.toInt() ?? 16,
      iconAtlasRows: (map['iconAtlasRows'] as num?)?.toInt() ?? 16,
      startMenuAtlasTextureId:
          (map['startMenuAtlasTextureId'] as num?)?.toInt() ?? -1,
      startMenuAtlasCols: (map['startMenuAtlasCols'] as num?)?.toInt() ?? 24,
      startMenuAtlasRows: (map['startMenuAtlasRows'] as num?)?.toInt() ?? 24,
      searchAtlasTextureId:
          (map['searchAtlasTextureId'] as num?)?.toInt() ?? -1,
      searchAtlasCols: (map['searchAtlasCols'] as num?)?.toInt() ?? 8,
      searchAtlasRows: (map['searchAtlasRows'] as num?)?.toInt() ?? 8,
      isDocked: (map['isDocked'] as bool?) ?? false,
      monitorWidth: (map['monitorWidth'] as num?)?.toDouble() ?? 0.0,
      floatingWidth: (map['floatingWidth'] as num?)?.toDouble() ?? 0.0,
      dockedHeight: (map['dockedHeight'] as num?)?.toDouble() ?? 48.0,
      bottomZoneHeight: (map['bottomZoneHeight'] as num?)?.toDouble() ?? 68.0,
      headroomHeight: (map['headroomHeight'] as num?)?.toDouble() ?? 640.0,
    );
  }

  final int textureId;
  final int captureWidth;
  final int captureHeight;
  final int marginLeft;
  final int marginTop;
  final int marginRight;
  final int marginBottom;
  final int overlayTextureId;
  final int overlayOriginX;
  final int overlayOriginY;
  final int overlayWidth;
  final int overlayHeight;
  final bool nativeTaskbarHidden;
  final bool excludeFromCapture;
  final int iconAtlasTextureId;
  final int iconAtlasCols;
  final int iconAtlasRows;
  final int startMenuAtlasTextureId;
  final int startMenuAtlasCols;
  final int startMenuAtlasRows;
  final int searchAtlasTextureId;
  final int searchAtlasCols;
  final int searchAtlasRows;
  final bool isDocked;
  final double monitorWidth;
  final double floatingWidth;
  final double dockedHeight;
  final double bottomZoneHeight;
  final double headroomHeight;
}

class DockStateInfo {
  const DockStateInfo({
    this.isDocked = false,
    this.monitorWidth = 0.0,
    this.floatingWidth = 0.0,
    this.dockedHeight = 48.0,
    this.bottomZoneHeight = 68.0,
    this.immediate = false,
  });

  factory DockStateInfo.fromMap(Map<Object?, Object?> map) {
    return DockStateInfo(
      isDocked: (map['isDocked'] as bool?) ?? false,
      monitorWidth: (map['monitorWidth'] as num?)?.toDouble() ?? 0.0,
      floatingWidth: (map['floatingWidth'] as num?)?.toDouble() ?? 0.0,
      dockedHeight: (map['dockedHeight'] as num?)?.toDouble() ?? 48.0,
      bottomZoneHeight: (map['bottomZoneHeight'] as num?)?.toDouble() ?? 68.0,
      immediate: (map['immediate'] as bool?) ?? false,
    );
  }

  factory DockStateInfo.fromBackdrop(
    BackdropInfo info, {
    bool immediate = false,
  }) {
    return DockStateInfo(
      isDocked: info.isDocked,
      monitorWidth: info.monitorWidth,
      floatingWidth: info.floatingWidth,
      dockedHeight: info.dockedHeight,
      bottomZoneHeight: info.bottomZoneHeight,
      immediate: immediate,
    );
  }

  final bool isDocked;
  final double monitorWidth;
  final double floatingWidth;
  final double dockedHeight;
  final double bottomZoneHeight;
  final bool immediate;
}

enum GlassTuningPreset {
  crystal('通透水晶', '清澈高折射'),
  ios27('iOS 27 原生', '均衡通透'),
  frosted('柔焦磨砂', '柔和漫反射'),
  obsidian('深邃曜石', '深色玻璃');

  const GlassTuningPreset(this.label, this.subtitle);

  final String label;
  final String subtitle;
}

class GlassTuningConfig {
  const GlassTuningConfig({
    // Basic layout parameters
    this.autoWidth = true,
    this.dockOnMaximize = true,
    this.showDesktopButton = true,
    this.lockTaskbar = false,
    this.capsuleWidth = 1180.0,
    this.capsuleHeight = 58.0,
    this.cornerRadius = 22.0,
    this.bottomMargin = 10.0,
    this.iconSize = 24.0,
    this.iconSpacing = 6.0,
    this.popupScale = 1.0,
    this.startMenuSize = StartMenuSize.standard,
    this.hiddenRecentAppIds = const <String>[],
    // Liquid glass optical parameters
    this.blur = 1.6,
    this.frost = 7.0,
    this.frostOpacity = 0.28,
    this.thickness = 32.0,
    this.refractiveIndex = 1.28,
    this.chromaticAberration = 0.16,
    this.lightIntensity = 0.30,
    this.saturation = 1.30,
    this.tintAlpha = 0.16,
    this.isDarkGlass = false,
    // Interactive lens physics
    this.hoverMagnification = 1.16,
    this.lensPinchStrength = 0.45,
    this.enableJellyPhysics = true,
    this.enablePopupJellyAnimation = true,
    // System & window behavior
    this.hideNativeTaskbar = true,
    this.excludeFromCapture = true,
    this.alignSystemFlyouts = true,
    this.enableHoverTooltip = true,
    this.useLiquidTray = true,
    this.enableEverythingSearch = true,
    this.interceptWinS = true,
    this.enableClashHotkeyControl = true,
    this.clashHotkeyRule = '',
    this.clashHotkeyGlobal = '',
    this.clashHotkeyDirect = '',
    this.clashHotkeyCycle = '',
  });

  // Basic layout
  final bool autoWidth;
  final bool dockOnMaximize;
  final bool showDesktopButton;
  final bool lockTaskbar;
  final double capsuleWidth;
  final double capsuleHeight;
  final double cornerRadius;
  final double bottomMargin;
  final double iconSize;
  final double iconSpacing;
  final double popupScale;
  final StartMenuSize startMenuSize;
  final List<String> hiddenRecentAppIds;

  // Optics
  final double blur;
  final double frost;
  final double frostOpacity;
  final double thickness;
  final double refractiveIndex;
  final double chromaticAberration;
  final double lightIntensity;
  final double saturation;
  final double tintAlpha;
  final bool isDarkGlass;

  // Motion & lens
  final double hoverMagnification;
  final double lensPinchStrength;
  final bool enableJellyPhysics;
  final bool enablePopupJellyAnimation;

  // System & behavior
  final bool hideNativeTaskbar;
  final bool excludeFromCapture;
  final bool alignSystemFlyouts;
  final bool enableHoverTooltip;
  final bool useLiquidTray;
  final bool enableEverythingSearch;
  final bool interceptWinS;
  final bool enableClashHotkeyControl;
  final String clashHotkeyRule;
  final String clashHotkeyGlobal;
  final String clashHotkeyDirect;
  final String clashHotkeyCycle;

  double get slotWidth => (iconSize + 18.0 + iconSpacing).clamp(40.0, 72.0);

  GlassTuningConfig copyWith({
    bool? autoWidth,
    bool? dockOnMaximize,
    bool? showDesktopButton,
    bool? lockTaskbar,
    double? capsuleWidth,
    double? capsuleHeight,
    double? cornerRadius,
    double? bottomMargin,
    double? iconSize,
    double? iconSpacing,
    double? popupScale,
    StartMenuSize? startMenuSize,
    List<String>? hiddenRecentAppIds,
    double? blur,
    double? frost,
    double? frostOpacity,
    double? thickness,
    double? refractiveIndex,
    double? chromaticAberration,
    double? lightIntensity,
    double? saturation,
    double? tintAlpha,
    bool? isDarkGlass,
    double? hoverMagnification,
    double? lensPinchStrength,
    bool? enableJellyPhysics,
    bool? enablePopupJellyAnimation,
    bool? hideNativeTaskbar,
    bool? excludeFromCapture,
    bool? alignSystemFlyouts,
    bool? enableHoverTooltip,
    bool? useLiquidTray,
    bool? enableEverythingSearch,
    bool? interceptWinS,
    bool? enableClashHotkeyControl,
    String? clashHotkeyRule,
    String? clashHotkeyGlobal,
    String? clashHotkeyDirect,
    String? clashHotkeyCycle,
  }) {
    return GlassTuningConfig(
      autoWidth: autoWidth ?? this.autoWidth,
      dockOnMaximize: dockOnMaximize ?? this.dockOnMaximize,
      showDesktopButton: showDesktopButton ?? this.showDesktopButton,
      lockTaskbar: lockTaskbar ?? this.lockTaskbar,
      capsuleWidth: capsuleWidth ?? this.capsuleWidth,
      capsuleHeight: capsuleHeight ?? this.capsuleHeight,
      cornerRadius: cornerRadius ?? this.cornerRadius,
      bottomMargin: bottomMargin ?? this.bottomMargin,
      iconSize: iconSize ?? this.iconSize,
      iconSpacing: iconSpacing ?? this.iconSpacing,
      popupScale: popupScale ?? this.popupScale,
      startMenuSize: startMenuSize ?? this.startMenuSize,
      hiddenRecentAppIds: hiddenRecentAppIds ?? this.hiddenRecentAppIds,
      blur: blur ?? this.blur,
      frost: frost ?? this.frost,
      frostOpacity: frostOpacity ?? this.frostOpacity,
      thickness: thickness ?? this.thickness,
      refractiveIndex: refractiveIndex ?? this.refractiveIndex,
      chromaticAberration: chromaticAberration ?? this.chromaticAberration,
      lightIntensity: lightIntensity ?? this.lightIntensity,
      saturation: saturation ?? this.saturation,
      tintAlpha: tintAlpha ?? this.tintAlpha,
      isDarkGlass: isDarkGlass ?? this.isDarkGlass,
      hoverMagnification: hoverMagnification ?? this.hoverMagnification,
      lensPinchStrength: lensPinchStrength ?? this.lensPinchStrength,
      enableJellyPhysics: enableJellyPhysics ?? this.enableJellyPhysics,
      enablePopupJellyAnimation:
          enablePopupJellyAnimation ?? this.enablePopupJellyAnimation,
      hideNativeTaskbar: hideNativeTaskbar ?? this.hideNativeTaskbar,
      excludeFromCapture: excludeFromCapture ?? this.excludeFromCapture,
      alignSystemFlyouts: alignSystemFlyouts ?? this.alignSystemFlyouts,
      enableHoverTooltip: enableHoverTooltip ?? this.enableHoverTooltip,
      useLiquidTray: useLiquidTray ?? this.useLiquidTray,
      enableEverythingSearch:
          enableEverythingSearch ?? this.enableEverythingSearch,
      interceptWinS: interceptWinS ?? this.interceptWinS,
      enableClashHotkeyControl:
          enableClashHotkeyControl ?? this.enableClashHotkeyControl,
      clashHotkeyRule: clashHotkeyRule ?? this.clashHotkeyRule,
      clashHotkeyGlobal: clashHotkeyGlobal ?? this.clashHotkeyGlobal,
      clashHotkeyDirect: clashHotkeyDirect ?? this.clashHotkeyDirect,
      clashHotkeyCycle: clashHotkeyCycle ?? this.clashHotkeyCycle,
    );
  }

  static GlassTuningConfig fromPreset(
    GlassTuningPreset preset, {
    GlassTuningConfig? base,
  }) {
    final anchor = base ?? const GlassTuningConfig();
    return switch (preset) {
      GlassTuningPreset.crystal => anchor.copyWith(
          blur: 0.6,
          frost: 2.5,
          frostOpacity: 0.14,
          thickness: 36.0,
          refractiveIndex: 1.36,
          chromaticAberration: 0.24,
          lightIntensity: 0.36,
          saturation: 1.42,
          tintAlpha: 0.10,
          isDarkGlass: false,
        ),
      GlassTuningPreset.ios27 => anchor.copyWith(
          blur: 1.6,
          frost: 7.0,
          frostOpacity: 0.28,
          thickness: 32.0,
          refractiveIndex: 1.28,
          chromaticAberration: 0.16,
          lightIntensity: 0.30,
          saturation: 1.30,
          tintAlpha: 0.16,
          isDarkGlass: false,
        ),
      GlassTuningPreset.frosted => anchor.copyWith(
          blur: 4.5,
          frost: 14.0,
          frostOpacity: 0.52,
          thickness: 26.0,
          refractiveIndex: 1.20,
          chromaticAberration: 0.10,
          lightIntensity: 0.26,
          saturation: 1.22,
          tintAlpha: 0.30,
          isDarkGlass: false,
        ),
      GlassTuningPreset.obsidian => anchor.copyWith(
          blur: 2.2,
          frost: 8.5,
          frostOpacity: 0.32,
          thickness: 34.0,
          refractiveIndex: 1.32,
          chromaticAberration: 0.20,
          lightIntensity: 0.34,
          saturation: 1.35,
          tintAlpha: 0.36,
          isDarkGlass: true,
        ),
    };
  }

  Map<String, dynamic> toJson() => {
        'autoWidth': autoWidth,
        'dockOnMaximize': dockOnMaximize,
        'showDesktopButton': showDesktopButton,
        'lockTaskbar': lockTaskbar,
        'capsuleWidth': capsuleWidth,
        'capsuleHeight': capsuleHeight,
        'cornerRadius': cornerRadius,
        'bottomMargin': bottomMargin,
        'iconSize': iconSize,
        'iconSpacing': iconSpacing,
        'popupScale': popupScale,
        'startMenuSize': startMenuSize.wire,
        'hiddenRecentAppIds': hiddenRecentAppIds,
        'blur': blur,
        'frost': frost,
        'frostOpacity': frostOpacity,
        'thickness': thickness,
        'refractiveIndex': refractiveIndex,
        'chromaticAberration': chromaticAberration,
        'lightIntensity': lightIntensity,
        'saturation': saturation,
        'tintAlpha': tintAlpha,
        'isDarkGlass': isDarkGlass,
        'hoverMagnification': hoverMagnification,
        'lensPinchStrength': lensPinchStrength,
        'enableJellyPhysics': enableJellyPhysics,
        'enablePopupJellyAnimation': enablePopupJellyAnimation,
        'hideNativeTaskbar': true,
        'excludeFromCapture': excludeFromCapture,
        'alignSystemFlyouts': true,
        'enableHoverTooltip': enableHoverTooltip,
        'useLiquidTray': true,
        'enableEverythingSearch': enableEverythingSearch,
        'interceptWinS': interceptWinS,
        'enableClashHotkeyControl': enableClashHotkeyControl,
        'clashHotkeyRule': clashHotkeyRule,
        'clashHotkeyGlobal': clashHotkeyGlobal,
        'clashHotkeyDirect': clashHotkeyDirect,
        'clashHotkeyCycle': clashHotkeyCycle,
      };

  String toJsonString() => jsonEncode(toJson());

  factory GlassTuningConfig.fromJson(Map<String, dynamic> map) {
    bool readBool(String key, bool fallback) {
      final v = map[key];
      return v is bool ? v : fallback;
    }

    double readDouble(String key, double fallback, double min, double max) {
      final v = map[key];
      if (v is num && v.isFinite) {
        return v.toDouble().clamp(min, max);
      }
      return fallback;
    }

    List<String> readStringList(String key) {
      final raw = map[key];
      if (raw is! List) return const <String>[];
      final seen = <String>{};
      final out = <String>[];
      for (final item in raw) {
        if (item is! String) continue;
        final trimmed = item.trim();
        if (trimmed.isNotEmpty && seen.add(trimmed)) {
          out.add(trimmed);
        }
      }
      return List<String>.unmodifiable(out);
    }

    return GlassTuningConfig(
      autoWidth: readBool('autoWidth', true),
      dockOnMaximize: readBool('dockOnMaximize', true),
      showDesktopButton: readBool('showDesktopButton', true),
      lockTaskbar: readBool('lockTaskbar', false),
      capsuleWidth: readDouble('capsuleWidth', 1180.0, 680.0, 2400.0),
      capsuleHeight: readDouble('capsuleHeight', 58.0, 48.0, 74.0),
      cornerRadius: readDouble('cornerRadius', 22.0, 12.0, 32.0),
      bottomMargin: readDouble('bottomMargin', 10.0, 4.0, 36.0),
      iconSize: readDouble('iconSize', 24.0, 18.0, 32.0),
      iconSpacing: readDouble('iconSpacing', 6.0, 0.0, 24.0),
      popupScale: readDouble('popupScale', 1.0, 0.75, 1.25),
      startMenuSize: StartMenuSize.fromWire(map['startMenuSize']),
      hiddenRecentAppIds: readStringList('hiddenRecentAppIds'),
      blur: readDouble('blur', 1.6, 0.0, 10.0),
      frost: readDouble('frost', 7.0, 0.0, 24.0),
      frostOpacity: readDouble('frostOpacity', 0.28, 0.0, 0.90),
      thickness: readDouble('thickness', 32.0, 6.0, 56.0),
      refractiveIndex: readDouble('refractiveIndex', 1.28, 1.0, 1.55),
      chromaticAberration: readDouble('chromaticAberration', 0.16, 0.0, 0.60),
      lightIntensity: readDouble('lightIntensity', 0.30, 0.0, 0.80),
      saturation: readDouble('saturation', 1.30, 0.80, 1.80),
      tintAlpha: readDouble('tintAlpha', 0.16, 0.0, 0.65),
      isDarkGlass: readBool('isDarkGlass', false),
      hoverMagnification: readDouble('hoverMagnification', 1.16, 1.0, 1.35),
      lensPinchStrength: readDouble('lensPinchStrength', 0.45, 0.0, 1.0),
      enableJellyPhysics: readBool('enableJellyPhysics', true),
      enablePopupJellyAnimation: readBool('enablePopupJellyAnimation', true),
      hideNativeTaskbar: true,
      excludeFromCapture: readBool('excludeFromCapture', true),
      alignSystemFlyouts: true,
      enableHoverTooltip: readBool('enableHoverTooltip', true),
      useLiquidTray: true,
      enableEverythingSearch: readBool('enableEverythingSearch', true),
      interceptWinS: readBool('interceptWinS', true),
      enableClashHotkeyControl: readBool('enableClashHotkeyControl', true),
      clashHotkeyRule: ((map['clashHotkeyRule'] as String?) ?? '').trim(),
      clashHotkeyGlobal: ((map['clashHotkeyGlobal'] as String?) ?? '').trim(),
      clashHotkeyDirect: ((map['clashHotkeyDirect'] as String?) ?? '').trim(),
      clashHotkeyCycle: ((map['clashHotkeyCycle'] as String?) ?? '').trim(),
    );
  }

  static GlassTuningConfig tryParseJson(String raw) {
    if (raw.trim().isEmpty) {
      return const GlassTuningConfig();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return GlassTuningConfig.fromJson(decoded);
      }
      if (decoded is Map) {
        return GlassTuningConfig.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
      }
    } catch (_) {}
    return const GlassTuningConfig();
  }

  LiquidGlassSettings toBarSettings() {
    final tint = isDarkGlass
        ? Color.fromRGBO(22, 24, 30, tintAlpha)
        : Color.fromRGBO(250, 250, 255, tintAlpha);

    return LiquidGlassSettings(
      visibility: 1.0,
      glassColor: tint,
      thickness: thickness,
      blur: blur,
      frost: frost,
      frostOpacity: frost > 0 ? frostOpacity : 0.0,
      frostClamp: isDarkGlass ? -0.42 : 0.36,
      frostWeight: isDarkGlass ? 0.65 : 1.5,
      blurWeight: isDarkGlass ? 2.0 : 0.9,
      chromaticAberration: chromaticAberration,
      lightAngle: math.pi * 0.5,
      lightIntensity: lightIntensity,
      ambientStrength: 0.06,
      fresnelStrength: 0.75,
      refractiveIndex: refractiveIndex,
      saturation: saturation,
      edgeAbsorption: 0.03,
      rimShade: 0.55,
      rimShadeEnds: 0.25,
      rimLight: 1.0,
      bodyShade: isDarkGlass ? 0.16 : 0.0,
      lensModel: GlassLensModel.paraxial,
      shadowElevation: 0.0,
    );
  }

  LiquidGlassSettings toPopoverSettings() {
    final tint = isDarkGlass
        ? const Color.fromRGBO(24, 26, 34, 0.52)
        : const Color.fromRGBO(250, 251, 255, 0.55);

    return LiquidGlassSettings(
      visibility: 1.0,
      glassColor: tint,
      thickness: math.max(thickness, 26.0),
      blur: math.max(blur, 3.0),
      frost: 12.0,
      frostOpacity: 0.58,
      frostClamp: isDarkGlass ? -0.45 : 0.40,
      frostWeight: isDarkGlass ? 0.6 : 1.7,
      blurWeight: isDarkGlass ? 2.2 : 0.85,
      chromaticAberration: chromaticAberration,
      lightAngle: math.pi * 0.5,
      lightIntensity: lightIntensity,
      ambientStrength: 0.08,
      fresnelStrength: 0.85,
      refractiveIndex: refractiveIndex,
      saturation: 1.4,
      edgeAbsorption: 0.035,
      rimShade: 0.75,
      rimShadeEnds: 0.25,
      rimLight: 1.0,
      bodyShade: isDarkGlass ? 0.22 : 0.0,
      lensModel: GlassLensModel.paraxial,
      shadowElevation: 0.0,
    );
  }

  /// Lifted paraxial refractive lens settings for [LiquidTaskbarLensIndicator],
  /// matching the iOS 27 `hero_row1.webp` `GlassTabBar.bottom` indicator look.
  LiquidGlassSettings toIndicatorSettings() {
    return LiquidGlassSettings.ios27Indicator.copyWith(
      thickness: thickness.clamp(20.0, 42.0),
      refractiveIndex:
          (1.0 + (refractiveIndex - 1.0) * 0.85).clamp(1.16, 1.38),
      chromaticAberration: chromaticAberration <= 0.001
          ? 0.0
          : math.max(0.12, chromaticAberration * 0.95),
      lightIntensity: lightIntensity.clamp(0.0, 0.80),
      saturation: (1.0 + (saturation - 1.0) * 0.55).clamp(1.0, 1.35),
    );
  }
}
