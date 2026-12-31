import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/taskbar_models.dart';

class WindowThumbnailSlot {
  const WindowThumbnailSlot({
    required this.hwnd,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  final int hwnd;
  final double left;
  final double top;
  final double width;
  final double height;

  Map<String, Object> toMap() => {
        'hwnd': hwnd,
        'left': left,
        'top': top,
        'width': width,
        'height': height,
      };
}

class ConfigUpdatePayload {
  const ConfigUpdatePayload({
    required this.config,
    this.backdrop,
  });

  final GlassTuningConfig config;
  final BackdropInfo? backdrop;
}

class NativeBridge {
  NativeBridge._() {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static final NativeBridge instance = NativeBridge._();
  static const MethodChannel _channel =
      MethodChannel('liquid_glass_taskbar/native');

  final StreamController<void> _windowsChangedController =
      StreamController<void>.broadcast();
  final StreamController<ConfigUpdatePayload> _configUpdatedController =
      StreamController<ConfigUpdatePayload>.broadcast();
  final StreamController<BackdropInfo> _backdropChangedController =
      StreamController<BackdropInfo>.broadcast();
  final StreamController<SystemStatus> _statusChangedController =
      StreamController<SystemStatus>.broadcast();
  final StreamController<void> _dismissContextMenuController =
      StreamController<void>.broadcast();
  final StreamController<String> _globalHotkeyController =
      StreamController<String>.broadcast();
  final StreamController<ControlCenterState> _controlCenterUpdatedController =
      StreamController<ControlCenterState>.broadcast();
  final StreamController<StartMenuData> _startMenuUpdatedController =
      StreamController<StartMenuData>.broadcast();
  final StreamController<List<TrayIconItem>> _trayIconsUpdatedController =
      StreamController<List<TrayIconItem>>.broadcast();
  final StreamController<EverythingSearchResponse>
      _everythingResultsController =
      StreamController<EverythingSearchResponse>.broadcast();
  final StreamController<DockStateInfo> _dockStateChangedController =
      StreamController<DockStateInfo>.broadcast();

  Stream<void> get onWindowsChanged => _windowsChangedController.stream;
  Stream<ConfigUpdatePayload> get onConfigUpdated =>
      _configUpdatedController.stream;
  Stream<BackdropInfo> get onBackdropChanged =>
      _backdropChangedController.stream;
  Stream<SystemStatus> get onStatusChanged => _statusChangedController.stream;
  Stream<void> get onDismissContextMenu =>
      _dismissContextMenuController.stream;
  Stream<String> get onGlobalHotkey => _globalHotkeyController.stream;
  Stream<ControlCenterState> get onControlCenterUpdated =>
      _controlCenterUpdatedController.stream;
  Stream<StartMenuData> get onStartMenuUpdated =>
      _startMenuUpdatedController.stream;
  Stream<List<TrayIconItem>> get onTrayIconsUpdated =>
      _trayIconsUpdatedController.stream;
  Stream<EverythingSearchResponse> get onEverythingSearchResults =>
      _everythingResultsController.stream;
  Stream<DockStateInfo> get onDockStateChanged =>
      _dockStateChangedController.stream;

  Future<dynamic> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onWindowsChanged':
        _windowsChangedController.add(null);
      case 'onConfigUpdated':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          final jsonStr = args['json'] as String? ?? '';
          final backdropMap = args['backdrop'];
          final config = GlassTuningConfig.tryParseJson(jsonStr);
          final backdrop = backdropMap is Map<Object?, Object?>
              ? BackdropInfo.fromMap(backdropMap)
              : null;
          _configUpdatedController.add(
            ConfigUpdatePayload(config: config, backdrop: backdrop),
          );
        }
      case 'onBackdropChanged':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          _backdropChangedController.add(BackdropInfo.fromMap(args));
        }
      case 'onStatusChanged':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          _statusChangedController.add(SystemStatus.fromMap(args));
        }
      case 'onDismissContextMenu':
        _dismissContextMenuController.add(null);
      case 'onGlobalHotkey':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          final action = args['action'] as String? ?? '';
          if (action.isNotEmpty) {
            _globalHotkeyController.add(action);
          }
        }
      case 'onControlCenterUpdated':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          _controlCenterUpdatedController.add(ControlCenterState.fromMap(args));
        }
      case 'onStartMenuUpdated':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          _startMenuUpdatedController.add(StartMenuData.fromMap(args));
        }
      case 'onTrayIconsUpdated':
        final args = call.arguments;
        if (args is List<Object?>) {
          final items = args
              .whereType<Map<Object?, Object?>>()
              .map(TrayIconItem.fromMap)
              .toList(growable: false);
          _trayIconsUpdatedController.add(items);
        }
      case 'onEverythingSearchResults':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          _everythingResultsController.add(
            EverythingSearchResponse.fromMap(args),
          );
        }
      case 'onDockStateChanged':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          _dockStateChangedController.add(DockStateInfo.fromMap(args));
        }
    }
    return null;
  }

  Future<BackdropInfo> getBackdropInfo() async {
    try {
      final result =
          await _channel.invokeMethod<Map<Object?, Object?>>('getBackdropInfo');
      if (result != null) {
        return BackdropInfo.fromMap(result);
      }
    } catch (_) {}
    return const BackdropInfo();
  }

  Future<DockStateInfo> getDockState() async {
    try {
      final result =
          await _channel.invokeMethod<Map<Object?, Object?>>('getDockState');
      if (result != null) {
        return DockStateInfo.fromMap(result);
      }
    } catch (_) {}
    return const DockStateInfo();
  }

  Future<void> setDockMorphActive(bool active) async {
    try {
      await _channel.invokeMethod<void>('setDockMorphActive', {
        'active': active,
      });
    } catch (_) {}
  }

  Future<List<AppWindowItem>> getRunningWindows() async {
    try {
      final result =
          await _channel.invokeMethod<List<Object?>>('getRunningWindows');
      if (result == null) return const [];
      return result
          .whereType<Map<Object?, Object?>>()
          .map(AppWindowItem.fromMap)
          .where(
            (item) =>
                item.hwnd != 0 ||
                (item.isPinned &&
                    (item.exePath.isNotEmpty || item.aumid.isNotEmpty)),
          )
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<SystemStatus> getSystemStatus() async {
    try {
      final result =
          await _channel.invokeMethod<Map<Object?, Object?>>('getSystemStatus');
      if (result != null) {
        return SystemStatus.fromMap(result);
      }
    } catch (_) {}
    return const SystemStatus();
  }

  Future<void> activateOrMinimizeWindow(int hwnd) async {
    try {
      await _channel.invokeMethod<void>('activateOrMinimizeWindow', {
        'hwnd': hwnd,
      });
    } catch (_) {}
  }

  Future<void> closeWindow(int hwnd) async {
    try {
      await _channel.invokeMethod<void>('closeWindow', {'hwnd': hwnd});
    } catch (_) {}
  }

  Future<void> activateWindow(int hwnd) async {
    try {
      await _channel.invokeMethod<void>('activateWindow', {'hwnd': hwnd});
    } catch (_) {}
  }

  Future<void> minimizeWindowByHwnd(int hwnd) async {
    try {
      await _channel.invokeMethod<void>('minimizeWindowByHwnd', {'hwnd': hwnd});
    } catch (_) {}
  }

  Future<void> toggleMaximizeWindowByHwnd(int hwnd) async {
    try {
      await _channel.invokeMethod<void>(
        'toggleMaximizeWindowByHwnd',
        {'hwnd': hwnd},
      );
    } catch (_) {}
  }

  Future<void> closeWindows(List<int> hwnds) async {
    if (hwnds.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('closeWindows', {'hwnds': hwnds});
    } catch (_) {}
  }

  Future<void> syncWindowThumbnails({
    required List<WindowThumbnailSlot> slots,
    required double opacity,
  }) async {
    try {
      await _channel.invokeMethod<void>('syncWindowThumbnails', {
        'slots': [for (final s in slots) s.toMap()],
        'opacity': opacity.clamp(0.0, 1.0),
      });
    } catch (_) {}
  }

  Future<void> clearWindowThumbnails() async {
    try {
      await _channel.invokeMethod<void>('clearWindowThumbnails');
    } catch (_) {}
  }

  Future<void> openWindowLocation({int hwnd = 0, String exePath = ''}) async {
    try {
      await _channel.invokeMethod<void>('openWindowLocation', {
        'hwnd': hwnd,
        'exePath': exePath,
      });
    } catch (_) {}
  }

  Future<bool> pinApp({
    int hwnd = 0,
    String exePath = '',
    String title = '',
    String aumid = '',
    String shortcutPath = '',
    bool keepOverlayOpen = false,
    String target = 'taskbar',
  }) async {
    try {
      final res = await _channel.invokeMethod<bool>('pinApp', {
        'hwnd': hwnd,
        'exePath': exePath,
        'title': title,
        'aumid': aumid,
        'shortcutPath': shortcutPath,
        'keepOverlayOpen': keepOverlayOpen,
        'target': target,
      });
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<bool> unpinApp({
    int hwnd = 0,
    String exePath = '',
    String aumid = '',
    String shortcutPath = '',
    bool keepOverlayOpen = false,
    String target = 'taskbar',
  }) async {
    try {
      final res = await _channel.invokeMethod<bool>('unpinApp', {
        'hwnd': hwnd,
        'exePath': exePath,
        if (aumid.isNotEmpty) 'aumid': aumid,
        if (shortcutPath.isNotEmpty) 'shortcutPath': shortcutPath,
        'keepOverlayOpen': keepOverlayOpen,
        'target': target,
      });
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<bool> setStartPinnedLayout(List<StartPinnedEntry> layout) async {
    try {
      final jsonStr = jsonEncode([for (final e in layout) e.toJson()]);
      final res = await _channel.invokeMethod<bool>('setStartPinnedLayout', {
        'json': jsonStr,
      });
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<void> launchAppPath(String exePath) async {
    try {
      await _channel.invokeMethod<void>('launchAppPath', {'exePath': exePath});
    } catch (_) {}
  }

  Future<void> launchStartApp({
    required String aumid,
    required String shortcutPath,
    required String targetPath,
    required String launchType,
  }) async {
    try {
      await _channel.invokeMethod<void>('launchStartApp', {
        'aumid': aumid,
        'shortcutPath': shortcutPath,
        'targetPath': targetPath,
        'launchType': launchType,
      });
    } catch (_) {}
  }

  Future<void> openSystemUri(String uri) async {
    try {
      await _channel.invokeMethod<void>('openSystemUri', {'uri': uri});
    } catch (_) {}
  }

  Future<void> launchNewInstance(int hwnd) async {
    try {
      await _channel.invokeMethod<void>('launchNewInstance', {'hwnd': hwnd});
    } catch (_) {}
  }

  Future<void> showWindowContextMenu(int hwnd, double anchorX) async {
    try {
      await _channel.invokeMethod<void>('showWindowContextMenu', {
        'hwnd': hwnd,
        'anchorX': anchorX,
      });
    } catch (_) {}
  }

  Future<void> showTaskbarContextMenu(double anchorX) async {
    try {
      await _channel.invokeMethod<void>('showTaskbarContextMenu', {
        'anchorX': anchorX,
      });
    } catch (_) {}
  }

  Future<void> showTrayContextMenu(String area, double anchorX) async {
    try {
      await _channel.invokeMethod<void>('showTrayContextMenu', {
        'area': area,
        'anchorX': anchorX,
      });
    } catch (_) {}
  }

  Future<void> adjustVolume(double delta) async {
    try {
      await _channel.invokeMethod<void>('adjustVolume', {'delta': delta});
    } catch (_) {}
  }

  Future<void> setVolume(double value) async {
    try {
      await _channel.invokeMethod<void>('setVolume', {
        'value': value.clamp(0.0, 1.0),
      });
    } catch (_) {}
  }

  Future<void> setContextMenuRegion({
    required double left,
    required double top,
    required double width,
    required double height,
    required double radius,
  }) async {
    try {
      await _channel.invokeMethod<void>('setContextMenuRegion', {
        'left': left,
        'top': top,
        'width': width,
        'height': height,
        'radius': radius,
      });
    } catch (_) {}
  }

  Future<void> clearContextMenuRegion() async {
    try {
      await _channel.invokeMethod<void>('clearContextMenuRegion');
    } catch (_) {}
  }

  Future<BackdropInfo?> setOverlayPanel({
    required double left,
    required double bottomOffset,
    required double width,
    required double height,
    required double radius,
    required double requiredHeadroom,
    bool allowFocus = false,
    bool captureFullStrip = false,
  }) async {
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'setOverlayPanel',
        {
          'left': left,
          'bottomOffset': bottomOffset,
          'width': width,
          'height': height,
          'radius': radius,
          'requiredHeadroom': requiredHeadroom,
          'allowFocus': allowFocus,
          'captureFullStrip': captureFullStrip,
        },
      );
      if (res != null && res.isNotEmpty) {
        return BackdropInfo.fromMap(res);
      }
    } catch (_) {}
    return null;
  }

  Future<void> clearOverlayPanel() async {
    try {
      await _channel.invokeMethod<void>('clearOverlayPanel');
    } catch (_) {}
  }

  /// Native Windows "Show desktop" toggle: first call minimizes all app
  /// windows, the next call restores them.
  Future<void> toggleShowDesktop() async {
    try {
      await _channel.invokeMethod<void>('toggleShowDesktop');
    } catch (_) {}
  }

  Future<void> executeWinXAction(String action) async {
    try {
      await _channel.invokeMethod<void>('executeWinXAction', {
        'action': action,
      });
    } catch (_) {}
  }

  Future<ControlCenterState> getControlCenterState() async {
    try {
      final res = await _channel
          .invokeMethod<Map<Object?, Object?>>('getControlCenterState');
      if (res != null) {
        return ControlCenterState.fromMap(res);
      }
    } catch (_) {}
    return const ControlCenterState();
  }

  Future<bool> setDefaultAudioDevice(String id) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        'setDefaultAudioDevice',
        {'id': id},
      );
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<void> toggleMute() async {
    try {
      await _channel.invokeMethod<void>('toggleMute');
    } catch (_) {}
  }

  Future<bool> disconnectWifi() async {
    try {
      final res = await _channel.invokeMethod<bool>('disconnectWifi');
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<bool> setWifiEnabled(bool enabled) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        'setWifiEnabled',
        {'enabled': enabled},
      );
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<bool> setBluetoothEnabled(bool enabled) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        'setBluetoothEnabled',
        {'enabled': enabled},
      );
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<bool> setClashMode(String mode) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        'setClashMode',
        {'mode': mode},
      );
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<List<TrayIconItem>> getTrayIcons() async {
    try {
      final res = await _channel.invokeMethod<List<Object?>>('getTrayIcons');
      if (res == null) return const [];
      return res
          .whereType<Map<Object?, Object?>>()
          .map(TrayIconItem.fromMap)
          .toList(growable: false);
    } catch (_) {}
    return const [];
  }

  Future<List<TrayIconItem>> refreshTrayIcons() async {
    try {
      final res =
          await _channel.invokeMethod<List<Object?>>('refreshTrayIcons');
      if (res == null) return const [];
      return res
          .whereType<Map<Object?, Object?>>()
          .map(TrayIconItem.fromMap)
          .toList(growable: false);
    } catch (_) {}
    return const [];
  }

  Future<({bool ok, bool uipiBlocked})> interactTrayIcon({
    required int id,
    required String action,
    double? anchorX,
    double? anchorY,
    double? tileLeft,
    double? tileTop,
    double? tileWidth,
    double? tileHeight,
  }) async {
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'interactTrayIcon',
        {
          'id': id,
          'action': action,
          'anchorX': ?anchorX,
          'anchorY': ?anchorY,
          'tileLeft': ?tileLeft,
          'tileTop': ?tileTop,
          'tileWidth': ?tileWidth,
          'tileHeight': ?tileHeight,
        },
      );
      if (res != null) {
        return (
          ok: (res['ok'] as bool?) ?? false,
          uipiBlocked: (res['uipiBlocked'] as bool?) ?? false,
        );
      }
    } catch (_) {}
    return (ok: false, uipiBlocked: false);
  }

  Future<void> runControlAction(String action) async {
    try {
      await _channel.invokeMethod<void>('runControlAction', {
        'action': action,
      });
    } catch (_) {}
  }

  Future<StartMenuData?> getStartMenuApps({bool forceRefresh = false}) async {
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'getStartMenuApps',
        {'forceRefresh': forceRefresh},
      );
      if (res != null) {
        return StartMenuData.fromMap(res);
      }
    } catch (_) {}
    return null;
  }

  Future<BackdropInfo?> setVolumePopupRegion({
    required double left,
    required double bottomOffset,
    required double width,
    required double height,
    required double radius,
  }) async {
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'setVolumePopupRegion',
        {
          'left': left,
          'bottomOffset': bottomOffset,
          'width': width,
          'height': height,
          'radius': radius,
        },
      );
      if (res != null && res.isNotEmpty) {
        return BackdropInfo.fromMap(res);
      }
    } catch (_) {}
    return null;
  }

  Future<void> clearVolumePopupRegion() async {
    try {
      await _channel.invokeMethod<void>('clearVolumePopupRegion');
    } catch (_) {}
  }

  Future<void> openTaskManager() async {
    try {
      await _channel.invokeMethod<void>('openTaskManager');
    } catch (_) {}
  }

  Future<void> sendSystemShortcut(String action, {double? anchorX}) async {
    try {
      final args = <String, Object>{'action': action};
      if (anchorX != null) {
        args['anchorX'] = anchorX;
      }
      await _channel.invokeMethod<void>('sendSystemShortcut', args);
    } catch (_) {}
  }

  Future<void> showTooltip({
    required String text,
    required double anchorX,
    required bool isDark,
    double? anchorY,
  }) async {
    try {
      await _channel.invokeMethod<void>('showTooltip', {
        'text': text,
        'anchorX': anchorX,
        'isDark': isDark,
        'anchorY': ?anchorY,
      });
    } catch (_) {}
  }

  Future<void> hideTooltip() async {
    try {
      await _channel.invokeMethod<void>('hideTooltip');
    } catch (_) {}
  }

  Future<void> openSettingsWindow() async {
    try {
      await _channel.invokeMethod<void>('openSettingsWindow');
    } catch (_) {}
  }

  Future<String> loadConfigJson() async {
    try {
      final res = await _channel.invokeMethod<String>('loadConfig');
      return res ?? '';
    } catch (_) {}
    return '';
  }

  Future<BackdropInfo> saveConfigJson(String json) async {
    try {
      final result = await _channel.invokeMethod<Map<Object?, Object?>>(
        'saveConfig',
        {'json': json},
      );
      if (result != null && result.isNotEmpty) {
        return BackdropInfo.fromMap(result);
      }
    } catch (_) {}
    return const BackdropInfo();
  }

  Future<bool> sendTaskbarCommand(String command) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        'sendTaskbarCommand',
        {'command': command},
      );
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<void> setWindowDarkMode(bool isDark) async {
    try {
      await _channel.invokeMethod<void>('setWindowDarkMode', {
        'isDark': isDark,
      });
    } catch (_) {}
  }

  Future<bool> getTaskbarConnected() async {
    try {
      final res = await _channel.invokeMethod<bool>('getTaskbarConnected');
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<ClashHotkeyStatus> getClashHotkeys() async {
    try {
      final res = await _channel
          .invokeMethod<Map<Object?, Object?>>('getClashHotkeys');
      if (res != null) {
        return ClashHotkeyStatus.fromMap(res);
      }
    } catch (_) {}
    return const ClashHotkeyStatus();
  }

  Future<EverythingStatus> getEverythingStatus() async {
    try {
      final res = await _channel
          .invokeMethod<Map<Object?, Object?>>('getEverythingStatus');
      if (res != null) {
        return EverythingStatus.fromMap(res);
      }
    } catch (_) {}
    return const EverythingStatus();
  }

  Future<void> searchEverything({
    required int requestId,
    required String query,
    String filter = 'all',
    String sort = 'runCount',
    int maxResults = 40,
  }) async {
    try {
      await _channel.invokeMethod<void>('searchEverything', {
        'requestId': requestId,
        'query': query,
        'filter': filter,
        'sort': sort,
        'maxResults': maxResults,
      });
    } catch (_) {}
  }

  Future<bool> openSearchResult(String path) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        'openSearchResult',
        {'path': path},
      );
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<bool> revealSearchResult(String path) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        'revealSearchResult',
        {'path': path},
      );
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<bool> launchEverything() async {
    try {
      final res = await _channel.invokeMethod<bool>('launchEverything');
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<bool> openInEverything(String query) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        'openInEverything',
        {'query': query},
      );
      return res ?? false;
    } catch (_) {}
    return false;
  }

  Future<StartupStatus> getStartupStatus() async {
    try {
      final res = await _channel
          .invokeMethod<Map<Object?, Object?>>('getStartupStatus');
      if (res != null) {
        return StartupStatus.fromMap(res);
      }
    } catch (_) {}
    return const StartupStatus();
  }

  Future<StartupStatus> setStartupSettings({
    required bool enabled,
    required bool useScheduledTask,
    bool runElevated = false,
  }) async {
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'setStartupSettings',
        {
          'enabled': enabled,
          'useScheduledTask': useScheduledTask,
          'runElevated': runElevated,
        },
      );
      if (res != null) {
        return StartupStatus.fromMap(res);
      }
    } catch (_) {}
    return StartupStatus(
      enabled: enabled,
      useScheduledTask: useScheduledTask,
      runElevated: runElevated,
      ok: false,
    );
  }

  Future<ElevationStatus> getElevationStatus() async {
    try {
      final res = await _channel
          .invokeMethod<Map<Object?, Object?>>('getElevationStatus');
      if (res != null) {
        return ElevationStatus.fromMap(res);
      }
    } catch (_) {}
    return const ElevationStatus(ok: false);
  }

  Future<ElevationStatus> relaunchWithElevation({
    required bool elevated,
  }) async {
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'relaunchWithElevation',
        {'elevated': elevated},
      );
      if (res != null) {
        return ElevationStatus.fromMap(res);
      }
    } catch (_) {}
    return const ElevationStatus(ok: false);
  }

  Future<void> setNativeTaskbarHidden(bool hidden) async {
    try {
      await _channel.invokeMethod<void>('setNativeTaskbarHidden', {
        'hidden': hidden,
      });
    } catch (_) {}
  }

  Future<void> setExcludeFromCapture(bool exclude) async {
    try {
      await _channel.invokeMethod<void>('setExcludeFromCapture', {
        'exclude': exclude,
      });
    } catch (_) {}
  }

  Future<void> setCaptureEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setCaptureEnabled', {
        'enabled': enabled,
      });
    } catch (_) {}
  }

  Future<BackdropInfo> recenterWindow() async {
    try {
      final result =
          await _channel.invokeMethod<Map<Object?, Object?>>('recenterWindow');
      if (result != null) {
        return BackdropInfo.fromMap(result);
      }
    } catch (_) {}
    return const BackdropInfo();
  }

  Future<void> startWindowDrag() async {
    try {
      await _channel.invokeMethod<void>('startWindowDrag');
    } catch (_) {}
  }

  Future<void> minimizeWindow() async {
    try {
      await _channel.invokeMethod<void>('minimizeWindow');
    } catch (_) {}
  }

  Future<void> toggleMaximizeWindow() async {
    try {
      await _channel.invokeMethod<void>('toggleMaximizeWindow');
    } catch (_) {}
  }

  Future<void> notifyFirstFrameReady() async {
    try {
      await _channel.invokeMethod<void>('notifyFirstFrameReady');
    } catch (_) {}
  }

  Future<void> closeCurrentWindow() async {
    try {
      await _channel.invokeMethod<void>('closeWindow');
    } catch (_) {}
  }

  Future<void> quitApp() async {
    try {
      await _channel.invokeMethod<void>('quitApp');
    } catch (_) {}
  }
}

/// Manages debounced native layered tooltips so hover feedback appears cleanly
/// above the taskbar without clipping against the capsule bounds.
class NativeTooltipHelper {
  NativeTooltipHelper({
    required this.isEnabled,
    this.onShow,
    this.onHide,
  });

  final bool Function() isEnabled;
  final void Function(String text, double anchorX, bool isDark)? onShow;
  final VoidCallback? onHide;

  Timer? _timer;
  bool _visible = false;
  String? _lastText;

  void requestShow(String text, double anchorX, bool isDark) {
    if (!isEnabled() || text.trim().isEmpty) {
      hideImmediate();
      return;
    }

    if (_visible) {
      if (_lastText != text) {
        _lastText = text;
        _dispatchShow(text, anchorX, isDark);
      }
      return;
    }

    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 280), () {
      if (!isEnabled()) return;
      _visible = true;
      _lastText = text;
      _dispatchShow(text, anchorX, isDark);
    });
  }

  void _dispatchShow(String text, double anchorX, bool isDark) {
    if (onShow != null) {
      onShow!(text, anchorX, isDark);
    } else {
      NativeBridge.instance.showTooltip(
        text: text,
        anchorX: anchorX,
        isDark: isDark,
      );
    }
  }

  void hideImmediate() {
    _timer?.cancel();
    _timer = null;
    if (_visible) {
      _visible = false;
      _lastText = null;
      if (onHide != null) {
        onHide!();
      } else {
        NativeBridge.instance.hideTooltip();
      }
    }
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}
