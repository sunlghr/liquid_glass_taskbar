import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'package:liquid_glass_taskbar/installer/liquid_glass_installer_app.dart';
import 'package:liquid_glass_taskbar/main.dart';
import 'package:liquid_glass_taskbar/models/taskbar_models.dart';
import 'package:liquid_glass_taskbar/settings/liquid_glass_settings_app.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_context_menu.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_control_center.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_everything_search.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_start_menu.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_taskbar_tab_strip.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_tray_overflow.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_volume_popup.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_window_preview.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_winx_menu.dart';
import 'package:liquid_glass_taskbar/widgets/system_tray_area.dart';

void main() {
  testWidgets(
      'LiquidGlassTaskbarApp opens compact Liquid Glass context menus for taskbar, app icon, network/volume (no mute), and clock',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 194);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      LiquidGlassTaskbarApp(
        enableNativeBridge: false,
        initialWindows: [
          AppWindowItem(
            hwnd: 505,
            title: 'Notepad',
            exePath: r'C:\Windows\System32\notepad.exe',
            isActive: true,
            isMinimized: false,
            isPinned: false,
            iconPng: Uint8List(0),
          ),
          AppWindowItem(
            hwnd: 0,
            title: 'Calculator',
            exePath: r'C:\Windows\System32\calc.exe',
            isActive: false,
            isMinimized: false,
            isPinned: true,
            isRunning: false,
            iconPng: Uint8List(0),
          ),
        ],
      ),
    );
    await tester.pump();

    expect(find.byType(TaskbarShellPage), findsOneWidget);
    expect(find.byType(LiquidTaskbarTabStrip), findsOneWidget);
    expect(find.byType(SystemTrayArea), findsOneWidget);
    expect(find.byType(Tooltip), findsNothing);
    expect(find.byType(LiquidTaskbarContextMenu), findsNothing);
    // Left taskbar settings icon removed; only taskbar empty right-click opens Settings.
    expect(find.byIcon(Icons.tune_rounded), findsNothing);

    // 1. Right-click empty taskbar space -> compact 2-item Liquid Glass menu
    await tester.tapAt(const Offset(180, 165), buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(LiquidTaskbarContextMenu), findsOneWidget);
    expect(find.text('任务管理器'), findsOneWidget);
    expect(find.text('Liquid Glass设置'), findsOneWidget);
    final taskbarMenuSize = tester.getSize(find.byType(LiquidTaskbarContextMenu));
    expect(taskbarMenuSize.width, lessThanOrEqualTo(164));
    expect(taskbarMenuSize.height, lessThanOrEqualTo(76));

    // 2. Right-click network/volume tray -> 3-item Liquid Glass menu WITHOUT Mute
    final volIconCenter = tester.getCenter(
      find.descendant(
        of: find.byType(SystemTrayArea),
        matching: find.byIcon(Icons.volume_up_rounded),
      ),
    );
    await tester.tapAt(volIconCenter, buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(LiquidTaskbarContextMenu), findsOneWidget);
    expect(find.text('静音'), findsNothing);
    expect(find.text('取消静音'), findsNothing);
    expect(find.text('声音设置'), findsOneWidget);
    expect(find.text('打开音量合成器'), findsOneWidget);
    expect(find.text('网络和 Internet 设置'), findsOneWidget);

    // 3. Right-click clock -> 2-item Liquid Glass menu
    final clockFinder = find.descendant(
      of: find.byType(SystemTrayArea),
      matching: find.byType(Column),
    );
    await tester.tapAt(tester.getCenter(clockFinder), buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(LiquidTaskbarContextMenu), findsOneWidget);
    expect(find.text('调整日期和时间'), findsOneWidget);
    expect(find.text('通知设置'), findsOneWidget);

    // 4. Right-click unpinned running app icon (slot 2) -> 固定到任务栏 + 打开所在位置 + 关闭窗口
    final stripRect = tester.getRect(find.byType(LiquidTaskbarTabStrip));
    const slotW = 48.0;
    const trackW = 4 * slotW + 8.0;
    Offset slotCenter(int slot) => Offset(
          stripRect.center.dx - trackW / 2 + 4.0 + slot * slotW + slotW / 2,
          stripRect.center.dy,
        );

    await tester.tapAt(slotCenter(2), buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(LiquidTaskbarContextMenu), findsOneWidget);
    expect(find.text('固定到任务栏'), findsOneWidget);
    expect(find.text('打开所在位置'), findsOneWidget);
    expect(find.text('关闭窗口'), findsOneWidget);

    // Tap "固定到任务栏" -> next right-click switches to "取消固定到任务栏"
    await tester.tap(find.text('固定到任务栏'));
    await tester.pump();
    await tester.tapAt(slotCenter(2), buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('取消固定到任务栏'), findsOneWidget);

    // 5. Right-click pinned-not-running app icon (slot 3) -> 取消固定到任务栏 + 打开所在位置 (no 关闭窗口)
    await tester.tapAt(slotCenter(3), buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('取消固定到任务栏'), findsOneWidget);
    expect(find.text('打开所在位置'), findsOneWidget);
    expect(find.text('关闭窗口'), findsNothing);
  });

  testWidgets(
      'LiquidTaskbarTabStrip matches native Windows interactions (hover, shortcuts, drag scrub, middle-click new instance, right-click menus)',
      (WidgetTester tester) async {
    final shortcuts = <(String, double)>[];
    final activatedHwnds = <int>[];
    final launchedHwnds = <int>[];
    final windowContextMenus = <(int, double)>[];
    final startSecondaryAnchors = <double>[];
    final hoveredTooltips = <(String, double)>[];
    var hideCount = 0;

    final windows = <AppWindowItem>[
      AppWindowItem(
        hwnd: 101,
        title: 'Edge Browser',
        isActive: false,
        isMinimized: false,
        iconPng: Uint8List(0),
      ),
      AppWindowItem(
        hwnd: 202,
        title: 'VS Code Editor',
        isActive: true,
        isMinimized: false,
        iconPng: Uint8List(0),
      ),
      AppWindowItem(
        hwnd: 303,
        title: 'Windows Terminal',
        isActive: false,
        isMinimized: false,
        iconPng: Uint8List(0),
      ),
    ];

    const config = GlassTuningConfig(iconSize: 24.0, iconSpacing: 6.0);
    final slotW = config.slotWidth; // 48.0

    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 600,
                height: 58,
                child: AdaptiveLiquidGlassLayer(
                  quality: GlassQuality.premium,
                  settings: config.toBarSettings(),
                  child: LiquidTaskbarTabStrip(
                    windows: windows,
                    isDarkGlass: false,
                    tuning: config,
                    onHoverTooltip: (text, anchorX) =>
                        hoveredTooltips.add((text, anchorX)),
                    onHideTooltip: () => hideCount++,
                    onSystemShortcut: (action, anchorX) =>
                        shortcuts.add((action, anchorX)),
                    onActivateOrMinimizeWindow: activatedHwnds.add,
                    onLaunchNewInstance: launchedHwnds.add,
                    onShowWindowContextMenu: (hwnd, anchorX) =>
                        windowContextMenus.add((hwnd, anchorX)),
                    onStartSecondaryTap: startSecondaryAnchors.add,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final stripFinder = find.byType(LiquidTaskbarTabStrip);
    final stripBox = tester.getRect(stripFinder);
    final trackWidth = 5 * slotW + 8.0;
    final trackLeft = stripBox.center.dx - (trackWidth / 2.0);
    final centerY = stripBox.center.dy;
    Offset slotCenter(int slot) =>
        Offset(trackLeft + 4.0 + slot * slotW + slotW / 2.0, centerY);

    // 1. Mouse hover across slots and exit
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: slotCenter(0));
    await tester.pump();
    await mouse.moveTo(slotCenter(2));
    await tester.pump(const Duration(milliseconds: 120));
    await mouse.moveTo(slotCenter(4));
    await tester.pump(const Duration(milliseconds: 120));
    await mouse.moveTo(Offset(stripBox.left - 20, centerY));
    await tester.pump(const Duration(milliseconds: 350));
    await mouse.removePointer();

    expect(hoveredTooltips.map((e) => e.$1), contains('Edge Browser'));
    expect(hoveredTooltips.map((e) => e.$1), contains('Windows Terminal'));
    expect(hideCount, greaterThanOrEqualTo(1));

    // 2. Tap Start (slot 0) with exact X anchor and first window (slot 2 -> 101)
    await tester.tapAt(slotCenter(0));
    await tester.pump(const Duration(milliseconds: 80));
    expect(shortcuts.length, 1);
    expect(shortcuts.first.$1, 'start');
    expect(shortcuts.first.$2, closeTo(slotCenter(0).dx, 1.5));

    await tester.tapAt(slotCenter(2));
    await tester.pump(const Duration(milliseconds: 450));
    expect(activatedHwnds, [101]);

    // 3. Horizontal drag scrub from slot 2 to slot 4 -> hwnd 303
    await tester.dragFrom(
      slotCenter(2),
      Offset(slotCenter(4).dx - slotCenter(2).dx, 0),
    );
    await tester.pump(const Duration(milliseconds: 450));
    expect(activatedHwnds.last, 303);

    // 4. Middle-click on slot 3 -> launches new instance for hwnd 202
    final middleClick = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kMiddleMouseButton,
    );
    await middleClick.down(slotCenter(3));
    await middleClick.up();
    await tester.pump();
    await middleClick.removePointer();
    expect(launchedHwnds, [202]);

    // 5. Right-click on Start (slot 0) -> Win+X menu, and on slot 3 -> app context menu
    await tester.tapAt(slotCenter(0), buttons: kSecondaryMouseButton);
    await tester.pump();
    expect(startSecondaryAnchors.length, 1);
    expect(startSecondaryAnchors.first, closeTo(slotCenter(0).dx, 1.5));

    await tester.tapAt(slotCenter(3), buttons: kSecondaryMouseButton);
    await tester.pump();
    expect(windowContextMenus.length, 1);
    expect(windowContextMenus.first.$1, 202);
    expect(windowContextMenus.first.$2, closeTo(slotCenter(3).dx, 1.5));

    await tester.pump(const Duration(milliseconds: 800));
  });

  test('GlassTuningConfig JSON round-trip and presets preserve values', () {
    const custom = GlassTuningConfig(
      autoWidth: false,
      capsuleWidth: 1240,
      capsuleHeight: 62,
      cornerRadius: 24,
      bottomMargin: 14,
      iconSize: 28,
      iconSpacing: 10,
      popupScale: 1.15,
      refractiveIndex: 1.35,
      isDarkGlass: true,
      hideNativeTaskbar: false,
      alignSystemFlyouts: false,
      useLiquidTray: false,
      enableHoverTooltip: false,
      enableEverythingSearch: false,
      interceptWinS: false,
      enableClashHotkeyControl: false,
      clashHotkeyRule: 'Ctrl+Alt+R',
      clashHotkeyGlobal: 'Ctrl+Alt+G',
      clashHotkeyDirect: 'Ctrl+Alt+D',
    );
    final restored = GlassTuningConfig.tryParseJson(custom.toJsonString());
    expect(restored.autoWidth, isFalse);
    expect(restored.capsuleWidth, 1240);
    expect(restored.capsuleHeight, 62);
    expect(restored.cornerRadius, 24);
    expect(restored.bottomMargin, 14);
    expect(restored.iconSize, 28);
    expect(restored.iconSpacing, 10);
    expect(restored.popupScale, closeTo(1.15, 0.001));
    expect(restored.refractiveIndex, 1.35);
    expect(restored.isDarkGlass, isTrue);
    // Desktop integration items 1, 3, 4 are always forced on.
    expect(restored.hideNativeTaskbar, isTrue);
    expect(restored.alignSystemFlyouts, isTrue);
    expect(restored.useLiquidTray, isTrue);
    final forcedFromLegacy = GlassTuningConfig.tryParseJson(
      '{"hideNativeTaskbar":false,"alignSystemFlyouts":false,"useLiquidTray":false}',
    );
    expect(forcedFromLegacy.hideNativeTaskbar, isTrue);
    expect(forcedFromLegacy.alignSystemFlyouts, isTrue);
    expect(forcedFromLegacy.useLiquidTray, isTrue);
    expect(restored.enableHoverTooltip, isFalse);
    expect(restored.enableEverythingSearch, isFalse);
    expect(restored.interceptWinS, isFalse);
    expect(restored.enableClashHotkeyControl, isFalse);
    expect(restored.clashHotkeyRule, 'Ctrl+Alt+R');
    expect(restored.clashHotkeyGlobal, 'Ctrl+Alt+G');
    expect(restored.clashHotkeyDirect, 'Ctrl+Alt+D');

    final crystal =
        GlassTuningConfig.fromPreset(GlassTuningPreset.crystal, base: custom);
    expect(crystal.capsuleWidth, 1240);
    expect(crystal.iconSize, 28);
    expect(crystal.isDarkGlass, isFalse);
    expect(crystal.refractiveIndex, 1.36);
  });

  testWidgets(
      'LiquidGlassSettingsApp renders iPadOS split-view sidebar and switches all sections cleanly',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(920, 660);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const LiquidGlassSettingsApp(enableNativeBridge: false),
    );
    await tester.pump();

    // iPadOS left index sidebar + default "外观预设" detail pane
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('外观预设'), findsWidgets);
    expect(find.text('光学材质'), findsOneWidget);
    expect(find.text('胶囊与图标'), findsOneWidget);
    expect(find.text('透镜动效'), findsOneWidget);
    expect(find.text('桌面集成'), findsOneWidget);
    expect(find.text('启动与管理'), findsOneWidget);
    expect(find.text('快速风格预设'), findsOneWidget);
    expect(find.text('通透水晶'), findsOneWidget);
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(find.byType(GlassSlider), findsWidgets);
    expect(find.byType(GlassSwitch), findsWidgets);

    // Switch to "胶囊与图标"
    await tester.tap(find.text('胶囊与图标').first);
    await tester.pumpAndSettle();
    expect(find.text('胶囊尺寸'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('呼出菜单大小'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('图标大小'), findsOneWidget);
    expect(find.text('图标间距'), findsOneWidget);
    expect(find.text('呼出菜单大小'), findsOneWidget);

    // Switch to "桌面集成"
    await tester.tap(find.text('桌面集成').first);
    await tester.pumpAndSettle();
    expect(find.text('隐藏原版 Windows 任务栏'), findsNothing);
    expect(find.text('系统菜单对齐点击位置'), findsNothing);
    expect(find.text('液态玻璃系统托盘'), findsNothing);
    expect(find.text('捕获时剔除自身窗口'), findsNothing);
    expect(find.text('Clash Verge Rev 外部控制'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Everything 搜索'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Everything 快捷搜索'), findsOneWidget);
    expect(find.text('接管 Win+S 快捷键'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('直连模式快捷键'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Clash Verge 代理控制'), findsOneWidget);
    expect(find.text('代理模式快捷切换'), findsOneWidget);
    expect(find.text('规则模式快捷键'), findsOneWidget);
    expect(find.text('全局模式快捷键'), findsOneWidget);
    expect(find.text('直连模式快捷键'), findsOneWidget);

    // Record a custom hotkey (Ctrl+Alt+R) on 规则模式快捷键
    await tester.tap(find.text('自动读取').first);
    await tester.pump();
    expect(find.text('请按下组合键…'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.text('Ctrl+Alt+R'), findsOneWidget);

    // Switch to "启动与管理"
    await tester.tap(find.text('启动与管理').first);
    await tester.pumpAndSettle();
    expect(find.text('运行权限'), findsOneWidget);
    expect(find.text('截屏兼容'), findsOneWidget);
    expect(find.text('截图可见'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('以管理员权限静默自启'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('开机自动启动'), findsOneWidget);
    expect(find.text('使用计划任务启动'), findsOneWidget);
    expect(find.text('以管理员权限静默自启'), findsOneWidget);
  });

  testWidgets(
      'SystemTrayArea renders wired Ethernet glyph vs Wi-Fi icon based on networkType',
      (WidgetTester tester) async {
    Widget buildTray(String networkType) => LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.light),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: AdaptiveLiquidGlassLayer(
                  quality: GlassQuality.premium,
                  settings: const GlassTuningConfig().toBarSettings(),
                  child: SystemTrayArea(
                    status: SystemStatus(
                      volume: 0.6,
                      muted: false,
                      networkConnected: networkType != 'none',
                      networkType: networkType,
                    ),
                    now: DateTime(2026, 11, 27, 10, 50),
                    isDarkGlass: false,
                    onOpenTrayOverflow: (_) {},
                    onOpenQuickSettings: (_) {},
                    onOpenNotifications: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(buildTray('wifi'));
    await tester.pump();
    expect(find.byIcon(Icons.wifi_rounded), findsOneWidget);

    await tester.pumpWidget(buildTray('ethernet'));
    await tester.pump();
    expect(find.byIcon(Icons.wifi_rounded), findsNothing);
    expect(find.byIcon(Icons.wifi_off_rounded), findsNothing);

    await tester.pumpWidget(buildTray('none'));
    await tester.pump();
    expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
  });

  testWidgets(
      'SystemTrayArea omits mic/IME, flips overflow chevron, and pops floating Liquid Glass volume window above volume icon on scroll',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 194);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const LiquidGlassTaskbarApp(
        enableNativeBridge: false,
        initialSystemStatus: SystemStatus(
          volume: 0.50,
          muted: false,
          networkConnected: true,
          networkType: 'wifi',
          trayOverflowOpen: false,
        ),
      ),
    );
    await tester.pump();

    // 1. Mic & IME controls are removed and volume popup starts closed
    expect(find.byIcon(Icons.mic_none_rounded), findsNothing);
    expect(find.text('中'), findsNothing);
    expect(find.byType(LiquidVolumePopup), findsNothing);
    expect(find.byType(GlassSlider), findsNothing);

    // 2. Clicking chevron flips AnimatedRotation to 0.5 turns (180 deg)
    final chevronFinder = find.byIcon(Icons.keyboard_arrow_up_rounded);
    expect(chevronFinder, findsOneWidget);
    expect(
      tester.widget<AnimatedRotation>(find.byType(AnimatedRotation)).turns,
      0.0,
    );
    await tester.tap(chevronFinder);
    await tester.pump();
    expect(
      tester.widget<AnimatedRotation>(find.byType(AnimatedRotation)).turns,
      0.5,
    );

    // 3. Scrolling over volume icon pops floating LiquidVolumePopup ABOVE volume icon
    final volIconFinder = find.descendant(
      of: find.byType(SystemTrayArea),
      matching: find.byIcon(Icons.volume_up_rounded),
    );
    final volIconRect = tester.getRect(volIconFinder);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    tester.binding.handlePointerEvent(pointer.hover(volIconRect.center));
    tester.binding.handlePointerEvent(pointer.scroll(const Offset(0, -120)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    expect(find.byType(LiquidVolumePopup), findsOneWidget);
    expect(find.byType(GlassSlider), findsOneWidget);
    expect(find.text('54%'), findsOneWidget);

    final popupRect = tester.getRect(find.byType(LiquidVolumePopup));
    expect(popupRect.bottom, lessThan(volIconRect.top));
    expect((popupRect.center.dx - volIconRect.center.dx).abs(), lessThan(24.0));

    // Scrolling directly on the popup itself also adjusts volume & resets timer
    tester.binding.handlePointerEvent(pointer.hover(popupRect.center));
    tester.binding.handlePointerEvent(pointer.scroll(const Offset(0, -120)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('58%'), findsOneWidget);

    // Wait past auto-hide timeout (1400ms) + smooth spring retract -> unmounts
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byType(LiquidVolumePopup), findsNothing);
    expect(find.byType(GlassSlider), findsNothing);
  });

  testWidgets(
      'Liquid Glass Win+X menu, Control Center, and Start Menu open above taskbar with full interactive flows',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 620);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      LiquidGlassTaskbarApp(
        enableNativeBridge: false,
        initialWindows: [
          AppWindowItem(
            hwnd: 501,
            title: 'GitHub - Microsoft Edge',
            appName: 'Microsoft Edge',
            exePath: r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
            isActive: true,
            isMinimized: false,
            isPinned: true,
            isRunning: true,
            iconPng: Uint8List(0),
          ),
        ],
        initialSystemStatus: const SystemStatus(
          volume: 0.65,
          muted: false,
          networkConnected: true,
          networkType: 'wifi',
          updatePending: true,
        ),
        initialControlCenterState: const ControlCenterState(
          ethernetConnected: true,
          wifiAvailable: true,
          wifiRadioOn: true,
          wifiConnected: true,
          wifiSsid: 'Studio-5G',
          wifiSignal: 92,
          bluetoothAvailable: true,
          bluetoothOn: false,
          clashConnected: true,
          clashMode: 'rule',
          audioDevices: [
            AudioOutputDevice(id: 'dev1', name: '扬声器', isDefault: true),
            AudioOutputDevice(id: 'dev2', name: '蓝牙耳机', isDefault: false),
          ],
        ),
        initialTrayIcons: const [
          TrayIconItem(
            id: 1,
            hwnd: 1001,
            uid: 1,
            tooltip: 'Clash Verge',
            exePath: r'C:\Apps\clash-verge.exe',
            iconSlot: -1,
          ),
          TrayIconItem(
            id: 2,
            hwnd: 1002,
            uid: 2,
            tooltip: 'Antigravity',
            exePath: r'C:\Apps\Antigravity.exe',
            iconSlot: -1,
          ),
        ],
        initialStartMenuData: const StartMenuData(
          userName: 'Alex',
          apps: [
            StartMenuAppItem(
              name: 'Visual Studio Code',
              shortcutPath: r'C:\Apps\VSCode.lnk',
              targetPath: r'C:\Apps\Code.exe',
              installedTime: 1764200000,
            ),
            StartMenuAppItem(
              name: 'Windows Terminal',
              shortcutPath: r'C:\Apps\WT.lnk',
              targetPath: r'C:\Apps\wt.exe',
              installedTime: 1764100000,
            ),
            StartMenuAppItem(
              name: 'Obsidian',
              shortcutPath: r'C:\Apps\Obsidian.lnk',
              targetPath: r'C:\Apps\Obsidian.exe',
              installedTime: 1764000000,
            ),
            StartMenuAppItem(
              name: 'Blender',
              shortcutPath: r'C:\Apps\Blender.lnk',
              targetPath: r'C:\Apps\blender.exe',
              installedTime: 1763900000,
            ),
            StartMenuAppItem(
              name: 'Older Tool',
              shortcutPath: r'C:\Apps\Old.lnk',
              targetPath: r'C:\Apps\old.exe',
              installedTime: 1700000000,
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    final stripRect = tester.getRect(find.byType(LiquidTaskbarTabStrip));
    const slotW = 48.0;
    const trackW = 3 * slotW + 8.0;
    final startCenter = Offset(
      stripRect.center.dx - trackW / 2 + 4.0 + slotW / 2,
      stripRect.center.dy,
    );

    // 1. Right-click Windows logo -> opens LiquidWinXMenu above taskbar with update options & hotkeys
    await tester.tapAt(startCenter, buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.byType(LiquidWinXMenu), findsOneWidget);
    expect(find.text('设备管理器'), findsOneWidget);
    expect(find.text('文件资源管理器'), findsOneWidget);
    expect(find.text('更新并重启'), findsOneWidget);
    expect(find.text('更新并关机'), findsOneWidget);
    expect(
      tester.getRect(find.byType(LiquidWinXMenu)).bottom,
      lessThan(stripRect.top),
    );

    // Press 'U' to activate native power sub-shortcuts, then Esc to leave sub-mode
    await tester.sendKeyEvent(LogicalKeyboardKey.keyU);
    await tester.pump();
    expect(find.textContaining('电源快捷键已激活'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    // 2-step safe power confirmation
    await tester.tap(find.text('更新并关机'));
    await tester.pump();
    expect(find.text('确认?'), findsOneWidget);

    // 2. Click Network/Volume tray -> opens LiquidControlCenter with Ethernet,
    //    direct Bluetooth toggle, direct Wi-Fi toggle, and Clash Verge proxy mode
    final volIcon = find.descendant(
      of: find.byType(SystemTrayArea),
      matching: find.byIcon(Icons.volume_up_rounded),
    );
    await tester.tap(volIcon);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));
    expect(find.byType(LiquidWinXMenu), findsNothing);
    expect(find.byType(LiquidControlCenter), findsOneWidget);
    expect(find.text('控制中心'), findsOneWidget);
    expect(find.text('有线以太网'), findsOneWidget);
    expect(find.text('蓝牙'), findsOneWidget);
    expect(find.text('Studio-5G'), findsOneWidget);
    expect(find.text('代理模式'), findsOneWidget);
    expect(find.text('规则'), findsOneWidget);
    expect(find.text('全局'), findsOneWidget);
    expect(find.text('直连'), findsOneWidget);
    expect(find.text('屏幕截图'), findsNothing);
    expect(find.text('投影显示'), findsNothing);
    expect(find.text('显示器亮度'), findsNothing);
    expect(find.text('液态玻璃设置'), findsNothing);
    expect(find.text('切换'), findsOneWidget);

    // Direct Bluetooth toggle & Clash proxy mode switch update optimistically
    await tester.tap(find.text('蓝牙'));
    await tester.pump();
    expect(find.text('已开启'), findsOneWidget);

    await tester.tap(find.text('全局'));
    await tester.pump();
    expect(find.text('全局'), findsOneWidget);

    // 2.5. Click Tray Overflow chevron -> opens compact LiquidTrayOverflowPanel
    final trayChevron = find.byIcon(Icons.keyboard_arrow_up_rounded);
    await tester.tap(trayChevron);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));
    expect(find.byType(LiquidTrayOverflowPanel), findsOneWidget);
    expect(find.text('系统托盘'), findsNothing);
    expect(find.text('原生托盘'), findsOneWidget);
    expect(find.byType(Tooltip), findsNothing);
    final traySize = tester.getSize(find.byType(LiquidTrayOverflowPanel));
    expect(traySize.width, lessThanOrEqualTo(180.0));
    expect(traySize.height, lessThanOrEqualTo(85.0));

    // Right-clicking a tray icon keeps the overflow panel open (matches native tray)
    final firstTrayIcon = find.descendant(
      of: find.byType(LiquidTrayOverflowPanel),
      matching: find.byIcon(Icons.apps_rounded),
    ).first;
    await tester.tapAt(
      tester.getCenter(firstTrayIcon),
      buttons: kSecondaryMouseButton,
    );
    await tester.pump();
    expect(find.byType(LiquidTrayOverflowPanel), findsOneWidget);

    // Tapping Tray Overflow chevron again smoothly animates & closes the tray
    await tester.tap(trayChevron);
    await tester.pump();
    expect(find.byType(LiquidTrayOverflowPanel), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 420));
    expect(find.byType(LiquidTrayOverflowPanel), findsNothing);

    // 3. Click Start -> opens LiquidStartMenu:
    //    - Pinned open app shows appName ('Microsoft Edge'), NOT window title ('GitHub - Microsoft Edge')
    //    - Recently installed 2x2 section renders top 4 newest apps below Pinned
    await tester.tapAt(startCenter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));
    expect(find.byType(LiquidTrayOverflowPanel), findsNothing);
    expect(find.byType(LiquidControlCenter), findsNothing);
    expect(find.byType(LiquidStartMenu), findsOneWidget);
    expect(find.text('Alex'), findsOneWidget);
    expect(find.text('玻璃设置'), findsNothing);
    expect(find.text('更新并重启'), findsOneWidget);
    expect(find.text('更新并关机'), findsOneWidget);
    expect(find.text('Microsoft Edge'), findsOneWidget);
    expect(find.text('GitHub - Microsoft Edge'), findsNothing);
    expect(find.text('最近安装的应用'), findsOneWidget);
    expect(find.text('Visual Studio Code'), findsOneWidget);
    expect(find.text('Windows Terminal'), findsOneWidget);
    expect(find.text('Obsidian'), findsOneWidget);
    expect(find.text('Blender'), findsOneWidget);
    expect(find.text('Older Tool'), findsNothing);

    await tester.enterText(find.byType(TextField), 'terminal');
    await tester.pump();
    expect(find.text('Windows Terminal'), findsOneWidget);
    expect(find.text('Visual Studio Code'), findsNothing);
  });

  testWidgets(
      'LiquidGlassInstallerApp renders compiled Liquid Glass preview, Neon Neko AI attribution, and install/uninstall flows',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(960, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const LiquidGlassInstallerApp(
        isUninstallMode: false,
        enableNativeBridge: false,
      ),
    );
    await tester.pump();

    expect(find.text('液态玻璃任务栏'), findsOneWidget);
    expect(find.text('实时编译效果预览'), findsOneWidget);
    expect(find.byType(LiquidTaskbarTabStrip), findsOneWidget);
    expect(find.byType(SystemTrayArea), findsOneWidget);
    expect(find.text('Made by Gemini AI'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('一键安装 Liquid Glass Bar'), findsOneWidget);

    // Toggle light/dark Liquid Glass mode live
    await tester.tap(find.text('深色玻璃'));
    await tester.pump();
    expect(find.text('浅色玻璃'), findsOneWidget);

    // Run simulated install flow to completion
    await tester.tap(find.text('一键安装 Liquid Glass Bar'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Liquid Glass Bar 安装完成！'), findsOneWidget);
    expect(find.text('立即启动 Liquid Glass Bar'), findsOneWidget);

    // Verify uninstall mode renders cleanly
    await tester.pumpWidget(
      const LiquidGlassInstallerApp(
        isUninstallMode: true,
        enableNativeBridge: false,
      ),
    );
    await tester.pump();
    expect(find.text('卸载 Liquid Glass Bar'), findsOneWidget);
    expect(find.text('安全卸载并恢复原版任务栏'), findsOneWidget);
  });

  testWidgets(
      'Grouped multi-window icons and single-window apps open LiquidWindowPreviewPanel on hover/click, close sub-windows live, and switch to compact list on overflow',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 620);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 1. Verify WindowPreviewLayout card vs compact-list threshold
    final twoCard = WindowPreviewLayout.compute(
      windowCount: 2,
      viewportWidth: 1200,
      popupScale: 1.0,
    );
    expect(twoCard.isListMode, isFalse);
    final manyList = WindowPreviewLayout.compute(
      windowCount: 9,
      viewportWidth: 1000,
      popupScale: 1.0,
    );
    expect(manyList.isListMode, isTrue);

    await tester.pumpWidget(
      LiquidGlassTaskbarApp(
        enableNativeBridge: false,
        initialWindows: [
          AppWindowItem(
            hwnd: 701,
            groupKey: 'exe:msedge.exe',
            title: 'GitHub - Edge',
            appName: 'Microsoft Edge',
            exePath: r'C:\Edge\msedge.exe',
            isActive: true,
            isMinimized: false,
            isPinned: true,
            isRunning: true,
            iconPng: Uint8List(0),
            subWindows: const [
              AppWindowInstance(
                hwnd: 701,
                title: 'GitHub - Edge',
                isActive: true,
                isMinimized: false,
              ),
              AppWindowInstance(
                hwnd: 702,
                title: 'Docs - Edge',
                isActive: false,
                isMinimized: false,
              ),
            ],
          ),
          AppWindowItem(
            hwnd: 801,
            groupKey: 'exe:notepad.exe',
            title: 'Notes.txt - Notepad',
            appName: 'Notepad',
            exePath: r'C:\Windows\System32\notepad.exe',
            isActive: false,
            isMinimized: false,
            isPinned: false,
            isRunning: true,
            iconPng: Uint8List(0),
          ),
        ],
      ),
    );
    await tester.pump();

    final stripRect = tester.getRect(find.byType(LiquidTaskbarTabStrip));
    const slotW = 48.0;
    const trackW = 4 * slotW + 8.0;
    Offset slotCenter(int slot) => Offset(
          stripRect.center.dx - trackW / 2 + 4.0 + slot * slotW + slotW / 2,
          stripRect.center.dy,
        );

    // 2. Hover single-window running app (slot 3 -> Notepad) -> opens single-card preview
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: slotCenter(3));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.byType(LiquidWindowPreviewPanel), findsOneWidget);
    expect(find.text('Notes.txt - Notepad'), findsOneWidget);
    final initialPreviewState = tester.state(
      find.byType(LiquidWindowPreviewPanel),
    );

    // 3. Glide to multi-window grouped app (slot 2 -> Edge) -> hot-switches
    // preview IN PLACE (reusing the same State/shell without teardown flash)
    await mouse.moveTo(slotCenter(2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.byType(LiquidWindowPreviewPanel), findsOneWidget);
    expect(
      identical(
        tester.state(find.byType(LiquidWindowPreviewPanel)),
        initialPreviewState,
      ),
      isTrue,
    );
    expect(find.text('GitHub - Edge'), findsOneWidget);
    expect(find.text('Docs - Edge'), findsOneWidget);

    // 4. Close one sub-window via its preview close button -> preview stays open for remaining window
    final closeButtons = find.descendant(
      of: find.byType(LiquidWindowPreviewPanel),
      matching: find.byIcon(Icons.close_rounded),
    );
    expect(closeButtons, findsNWidgets(2));
    await tester.tap(closeButtons.last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(LiquidWindowPreviewPanel), findsOneWidget);
    expect(find.text('GitHub - Edge'), findsOneWidget);
    expect(find.text('Docs - Edge'), findsNothing);

    await mouse.moveTo(Offset(stripRect.left - 40, stripRect.center.dy));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 350));
    await mouse.removePointer();
    expect(find.byType(LiquidWindowPreviewPanel), findsNothing);
  });

  testWidgets(
      'Taskbar Search button opens dedicated LiquidEverythingSearch distinct from Start Menu, supports filters, sort, keyboard flow, and offline fallback',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 1. Clicking taskbar Search icon opens LiquidEverythingSearch (NOT LiquidStartMenu)
    await tester.pumpWidget(
      const LiquidGlassTaskbarApp(
        enableNativeBridge: false,
        initialStartMenuData: StartMenuData(
          userName: 'Tester',
          apps: [
            StartMenuAppItem(
              name: 'Visual Studio Code',
              shortcutPath: r'C:\Start\VSCode.lnk',
              targetPath: r'C:\Apps\Code.exe',
            ),
          ],
        ),
        initialEverythingStatus: EverythingStatus(
          running: true,
          installed: true,
        ),
      ),
    );
    await tester.pump();

    final stripRect = tester.getRect(find.byType(LiquidTaskbarTabStrip));
    const slotW = 48.0;
    const trackW = 2 * slotW + 8.0;
    final searchSlotCenter = Offset(
      stripRect.center.dx - trackW / 2 + 4.0 + 1 * slotW + slotW / 2,
      stripRect.center.dy,
    );
    await tester.tapAt(searchSlotCenter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    expect(find.byType(LiquidEverythingSearch), findsOneWidget);
    expect(find.byType(LiquidStartMenu), findsNothing);
    expect(find.text('Everything 就绪'), findsOneWidget);
    expect(find.text('快速启动'), findsOneWidget);

    // 2. Standalone interactive flow: query, hybrid results, filter, sort, keyboard open & reveal
    final queries = <(String, String, String)>[];
    final opened = <(String, String)>[];
    final revealed = <String>[];
    var launchedEverything = 0;

    var liveResponse = const EverythingSearchResponse(everythingRunning: true);
    late StateSetter setHostState;

    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return LiquidEverythingSearch(
                    isDarkGlass: true,
                    startMenuData: const StartMenuData(
                      apps: [
                        StartMenuAppItem(
                          name: 'Report Viewer',
                          shortcutPath: r'C:\Start\ReportViewer.lnk',
                          targetPath: r'C:\Apps\ReportViewer.exe',
                        ),
                      ],
                    ),
                    pinnedWindows: const [],
                    everythingStatus: const EverythingStatus(
                      running: true,
                      installed: true,
                    ),
                    searchResponse: liveResponse,
                    recentQueries: const ['invoice'],
                    iconAtlasTextureId: -1,
                    iconAtlasCols: 16,
                    iconAtlasRows: 16,
                    searchAtlasTextureId: -1,
                    searchAtlasCols: 8,
                    searchAtlasRows: 8,
                    onQueryChanged: (q, f, s) => queries.add((q, f, s)),
                    onOpenPath: (p, rec) => opened.add((p, rec)),
                    onRevealPath: revealed.add,
                    onLaunchEverything: () => launchedEverything++,
                    onOpenInEverything: (_) {},
                    onDismiss: () {},
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('invoice'), findsOneWidget);

    // Regression test: character-by-character English typing & Everything
    // response updates must NEVER unmount EditableText or drop input focus.
    final editableBefore =
        tester.state<EditableTextState>(find.byType(EditableText));
    final focusNode = editableBefore.widget.focusNode;
    expect(focusNode.hasFocus, isTrue);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'r',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    await tester.pump();
    expect(
      identical(
        editableBefore,
        tester.state<EditableTextState>(find.byType(EditableText)),
      ),
      isTrue,
    );
    expect(focusNode.hasFocus, isTrue);

    await tester.pump(const Duration(milliseconds: 80));
    expect(queries.last, ('r', 'all', 'runCount'));
    setHostState(() {
      liveResponse = const EverythingSearchResponse(
        requestId: 1,
        query: 'r',
        everythingRunning: true,
        succeeded: true,
        totalCount: 99,
        items: [],
      );
    });
    await tester.pump();
    expect(find.text('99 项'), findsOneWidget);
    expect(
      identical(
        editableBefore,
        tester.state<EditableTextState>(find.byType(EditableText)),
      ),
      isTrue,
    );
    expect(focusNode.hasFocus, isTrue);

    // Second character while count badge disappears & spinner returns:
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 're',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    expect(
      identical(
        editableBefore,
        tester.state<EditableTextState>(find.byType(EditableText)),
      ),
      isTrue,
    );
    expect(focusNode.hasFocus, isTrue);
    await tester.pump(const Duration(milliseconds: 80));
    expect(queries.last, ('re', 'all', 'runCount'));

    // Regression test: Pinyin IME composition must keep focus, defer IPC search
    // until committed, and never hijack Enter/Escape mid-composition.
    final queriesBeforeIme = queries.length;
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: "ni'hao",
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 0, end: 6),
      ),
    );
    await tester.pump(const Duration(milliseconds: 90));
    expect(
      identical(
        editableBefore,
        tester.state<EditableTextState>(find.byType(EditableText)),
      ),
      isTrue,
    );
    expect(focusNode.hasFocus, isTrue);
    expect(queries.length, queriesBeforeIme);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(opened, isEmpty);

    // Committing Pinyin -> Chinese dispatches search cleanly while keeping focus.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '你好',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump(const Duration(milliseconds: 90));
    expect(focusNode.hasFocus, isTrue);
    expect(queries.last, ('你好', 'all', 'runCount'));

    // Enter query -> debounces 65ms and emits search callback
    await tester.enterText(find.byType(TextField), 'report');
    await tester.pump(const Duration(milliseconds: 90));
    expect(queries.last, ('report', 'all', 'runCount'));
    expect(focusNode.hasFocus, isTrue);

    // Deliver Everything results -> shows both local app & Everything file
    setHostState(() {
      liveResponse = const EverythingSearchResponse(
        requestId: 2,
        query: 'report',
        everythingRunning: true,
        succeeded: true,
        totalCount: 42,
        items: [
          EverythingSearchItem(
            name: 'Q4_report.pdf',
            parentPath: r'D:\Docs\Finance',
            fullPath: r'D:\Docs\Finance\Q4_report.pdf',
            isFolder: false,
            sizeBytes: 245760,
            modifiedSec: 1797733392,
          ),
        ],
      );
    });
    await tester.pump();
    expect(find.text('42 项'), findsOneWidget);
    expect(find.text(r'D:\Docs\Finance'), findsOneWidget);
    expect(focusNode.hasFocus, isTrue);

    // ArrowDown moves selection from local app (index 0) to Everything PDF (index 1)
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(opened.last, (r'D:\Docs\Finance\Q4_report.pdf', 'report'));

    // Switch filter to 文档 -> immediate search with 'docs'
    await tester.tap(find.text('文档'));
    await tester.pump();
    expect(queries.last, ('report', 'docs', 'runCount'));

    // Cycle sort -> immediate search with 'dateModified'
    await tester.tap(find.text('频率优先'));
    await tester.pump();
    expect(find.text('最近修改'), findsOneWidget);
    expect(queries.last, ('report', 'docs', 'dateModified'));

    // Press Enter -> opens selected Everything PDF item
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(opened.last, (r'D:\Docs\Finance\Q4_report.pdf', 'report'));

    // Press Ctrl+Enter -> reveals in Explorer
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(revealed.last, r'D:\Docs\Finance\Q4_report.pdf');

    // Offline state shows Everything launch prompt
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidEverythingSearch(
                isDarkGlass: true,
                startMenuData: const StartMenuData(),
                pinnedWindows: const [],
                everythingStatus: const EverythingStatus(
                  running: false,
                  installed: true,
                ),
                searchResponse: const EverythingSearchResponse(),
                recentQueries: const [],
                iconAtlasTextureId: -1,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                searchAtlasTextureId: -1,
                searchAtlasCols: 8,
                searchAtlasRows: 8,
                onQueryChanged: (_, _, _) {},
                onOpenPath: (_, _) {},
                onRevealPath: (_) {},
                onLaunchEverything: () => launchedEverything++,
                onOpenInEverything: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('启动 Everything'), findsOneWidget);
    await tester.tap(find.text('启动 Everything'));
    await tester.pump();
    expect(launchedEverything, 1);
  });
}
