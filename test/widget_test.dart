import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'package:liquid_glass_taskbar/installer/liquid_glass_installer_app.dart';
import 'package:liquid_glass_taskbar/main.dart';
import 'package:liquid_glass_taskbar/models/taskbar_models.dart';
import 'package:liquid_glass_taskbar/settings/liquid_glass_settings_app.dart';
import 'package:liquid_glass_taskbar/utils/pinyin_search.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_bubble_lens.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_context_menu.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_control_center.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_everything_search.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_popup_surface.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_start_menu.dart';
import 'package:liquid_glass_taskbar/widgets/liquid_taskbar_lens_indicator.dart';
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
    // Dynamic bold-width measurement expands cleanly (Ahem test font is 13px/char
    // so 14-char 'Liquid Glass设置' measures ~241px within maxWidth=260px).
    expect(
      taskbarMenuSize.width,
      inInclusiveRange(LiquidTaskbarContextMenu.defaultWidth, 260.0),
    );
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

  testWidgets(
    'LiquidTaskbarTabStrip parks the selection lens on the Start icon while the Start Menu is open and only moves when hovering another icon',
    (WidgetTester tester) async {
      final windows = <AppWindowItem>[
        AppWindowItem(
          hwnd: 101,
          title: 'Edge Browser',
          isActive: true,
          isMinimized: false,
          iconPng: Uint8List(0),
        ),
      ];
      const config = GlassTuningConfig(iconSize: 24.0, iconSpacing: 6.0);
      final slotW = config.slotWidth;

      Widget buildStrip(bool startMenuOpen) {
        return LiquidGlassWidgets.wrap(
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
                      startMenuOpen: startMenuOpen,
                      onSystemShortcut: (_, _) {},
                      onActivateOrMinimizeWindow: (_) {},
                      onLaunchNewInstance: (_) {},
                      onShowWindowContextMenu: (_, _) {},
                      onStartSecondaryTap: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      LiquidTaskbarLensIndicator readIndicator() =>
          tester.widget<LiquidTaskbarLensIndicator>(
            find.byType(LiquidTaskbarLensIndicator),
          );

      // Closed Start Menu at rest: the active-app pill is drawn by the resting
      // selection layer and the hover lens itself stays hidden.
      await tester.pumpWidget(buildStrip(false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      expect(readIndicator().visibility, lessThan(0.05));

      // Open Start Menu without hovering: lens parks on the Start icon (slot 0)
      // and stays clearly visible there.
      await tester.pumpWidget(buildStrip(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      final parked = readIndicator();
      expect(parked.visibility, greaterThan(0.3));
      expect(parked.pillRect.center.dx, lessThan(slotW * 1.2));

      // Hovering another taskbar icon moves the lens there...
      final stripBox = tester.getRect(find.byType(LiquidTaskbarTabStrip));
      final trackLeft = stripBox.center.dx - ((3 * slotW + 8.0) / 2.0);
      final appCenter = Offset(
        trackLeft + 4.0 + 2 * slotW + slotW / 2.0,
        stripBox.center.dy,
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: Offset(stripBox.left - 30, stripBox.center.dy),
      );
      await tester.pump();
      await mouse.moveTo(appCenter);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 700));
      final hoveredAppCenter = readIndicator().pillRect.center.dx;
      expect(hoveredAppCenter, greaterThan(parked.pillRect.center.dx + slotW));

      // ...and leaving the strip returns it to the Start icon while the Start
      // Menu is still open (not to the previously active app window).
      await mouse.moveTo(Offset(stripBox.left - 30, stripBox.center.dy));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 900));
      final backOnStart = readIndicator();
      expect(backOnStart.visibility, greaterThan(0.3));
      expect(
        backOnStart.pillRect.center.dx,
        lessThan(hoveredAppCenter - slotW),
      );
      await mouse.removePointer();
    },
  );

  testWidgets(
    'Multi-window preview keeps the selection lens on the previewed app instead of the focused app',
    (WidgetTester tester) async {
      final focused = AppWindowItem(
        hwnd: 101,
        title: 'Focused Notes',
        groupKey: 'focused-app',
        isActive: true,
        isMinimized: false,
        isRunning: true,
        iconPng: Uint8List(0),
      );
      final previewed = AppWindowItem(
        hwnd: 201,
        title: 'Browser',
        groupKey: 'previewed-app',
        isActive: false,
        isMinimized: false,
        isRunning: true,
        iconPng: Uint8List(0),
        subWindows: const [
          AppWindowInstance(
            hwnd: 201,
            title: 'Browser - Window 1',
            isActive: false,
            isMinimized: false,
          ),
          AppWindowInstance(
            hwnd: 202,
            title: 'Browser - Window 2',
            isActive: false,
            isMinimized: false,
          ),
        ],
      );
      const config = GlassTuningConfig(iconSize: 24.0, iconSpacing: 6.0);
      final slotW = config.slotWidth;

      Widget buildStrip(String? previewGroupKey) {
        return LiquidGlassWidgets.wrap(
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
                      windows: [focused, previewed],
                      isDarkGlass: false,
                      tuning: config,
                      windowPreviewGroupKey: previewGroupKey,
                      onSystemShortcut: (_, _) {},
                      onActivateOrMinimizeWindow: (_) {},
                      onLaunchNewInstance: (_) {},
                      onShowWindowContextMenu: (_, _) {},
                      onStartSecondaryTap: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      LiquidTaskbarLensIndicator readIndicator() =>
          tester.widget<LiquidTaskbarLensIndicator>(
            find.byType(LiquidTaskbarLensIndicator),
          );

      // Resting state: lens hidden, active app owns the resting pill.
      await tester.pumpWidget(buildStrip(null));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      expect(readIndicator().visibility, lessThan(0.05));

      // Window preview opens for "previewed-app" while "focused-app" owns the
      // active window. The jelly lens must park on the previewed app's icon.
      await tester.pumpWidget(buildStrip('previewed-app'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));

      final stripBox = tester.getRect(find.byType(LiquidTaskbarTabStrip));
      // LiquidTaskbarLensIndicator.pillRect is in track-local coordinates.
      double slotCenterLocalX(int slot) => 4.0 + slot * slotW + slotW / 2.0;
      final focusedCenterX = slotCenterLocalX(2);
      final previewedCenterX = slotCenterLocalX(3);
      final parked = readIndicator();
      expect(parked.visibility, greaterThan(0.3));
      expect(
        (parked.pillRect.center.dx - previewedCenterX).abs(),
        lessThan(slotW * 0.55),
      );
      expect(
        (parked.pillRect.center.dx - focusedCenterX).abs(),
        greaterThan(slotW * 0.9),
      );

      // Moving the pointer off the strip into the preview area (no taskbar
      // hover) must not let the lens jump to the focused app either.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: stripBox.center);
      await tester.pump();
      await mouse.moveTo(Offset(stripBox.center.dx, stripBox.top - 120));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 700));
      final afterLeave = readIndicator();
      expect(
        (afterLeave.pillRect.center.dx - previewedCenterX).abs(),
        lessThan(slotW * 0.55),
      );
      expect(
        (afterLeave.pillRect.center.dx - focusedCenterX).abs(),
        greaterThan(slotW * 0.9),
      );
      await mouse.removePointer();
    },
  );

  test('GlassTuningConfig JSON round-trip and presets preserve values', () {
    const custom = GlassTuningConfig(
      autoWidth: false,
      dockOnMaximize: false,
      lockTaskbar: true,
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
      enablePopupJellyAnimation: false,
      enableEverythingSearch: false,
      interceptWinS: false,
      enableClashHotkeyControl: false,
      clashHotkeyRule: 'Ctrl+Alt+R',
      clashHotkeyGlobal: 'Ctrl+Alt+G',
      clashHotkeyDirect: 'Ctrl+Alt+D',
      clashHotkeyCycle: 'Ctrl+Alt+M',
      hiddenRecentAppIds: <String>['recent-1', 'recent-2'],
    );
    final restored = GlassTuningConfig.tryParseJson(custom.toJsonString());
    expect(restored.autoWidth, isFalse);
    expect(restored.dockOnMaximize, isFalse);
    expect(restored.lockTaskbar, isTrue);
    expect(const GlassTuningConfig().lockTaskbar, isFalse);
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
    expect(restored.enablePopupJellyAnimation, isFalse);
    expect(const GlassTuningConfig().enablePopupJellyAnimation, isTrue);
    expect(restored.enableEverythingSearch, isFalse);
    expect(restored.interceptWinS, isFalse);
    expect(restored.enableClashHotkeyControl, isFalse);
    expect(restored.clashHotkeyRule, 'Ctrl+Alt+R');
    expect(restored.clashHotkeyGlobal, 'Ctrl+Alt+G');
    expect(restored.clashHotkeyDirect, 'Ctrl+Alt+D');
    expect(restored.clashHotkeyCycle, 'Ctrl+Alt+M');
    expect(restored.hiddenRecentAppIds, <String>['recent-1', 'recent-2']);
    expect(const GlassTuningConfig().hiddenRecentAppIds, isEmpty);

    final flStatus = ClashHotkeyStatus.fromMap({
      'clashRunning': true,
      'globalHotkeyEnabled': true,
      'uipiBlocked': true,
      'clientName': 'FlClash',
      'cycleHotkey': 'Ctrl+Alt+M',
    });
    expect(flStatus.clashRunning, isTrue);
    expect(flStatus.uipiBlocked, isTrue);
    expect(flStatus.clientName, 'FlClash');
    expect(flStatus.cycleHotkey, 'Ctrl+Alt+M');
    expect(flStatus.hasDirectHotkeys, isFalse);
    expect(flStatus.hasAnyDetectedHotkey, isTrue);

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
    expect(find.text('最大化或分屏时自动平铺'), findsOneWidget);
    expect(find.text('锁定任务栏'), findsOneWidget);
    expect(find.text('防止误触拖动 Dock 栏'), findsOneWidget);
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
      find.text('切换模式循环快捷键 (FlClash)'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('代理客户端快捷键控制'), findsOneWidget);
    expect(find.text('代理模式快捷切换'), findsOneWidget);
    expect(find.text('规则模式快捷键'), findsOneWidget);
    expect(find.text('全局模式快捷键'), findsOneWidget);
    expect(find.text('直连模式快捷键'), findsOneWidget);
    expect(find.text('切换模式循环快捷键 (FlClash)'), findsOneWidget);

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

    // Start Menu size page uses the same preset cards + info card language
    // as the other pages and drops redundant copy.
    await tester.tap(find.text('开始菜单尺寸').first);
    await tester.pumpAndSettle();
    expect(find.text('面板尺寸与图标比例'), findsOneWidget);
    expect(find.text('尺寸档位'), findsOneWidget);
    expect(find.text('当前规格'), findsOneWidget);
    expect(find.text('面板尺寸'), findsOneWidget);
    expect(find.text('圆角'), findsOneWidget);
    expect(find.text('图标与网格'), findsOneWidget);
    expect(find.text('文件夹与索引'), findsOneWidget);
    expect(find.text('紧凑 / 标准 / 大 / 特大'), findsNothing);
    expect(find.text('不同尺寸会同步调整面板大小、图标尺寸、列数与间距'), findsNothing);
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

    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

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
        initialStartMenuData: StartMenuData(
          userName: 'Alex',
          apps: [
            StartMenuAppItem(
              name: 'Visual Studio Code',
              shortcutPath: r'C:\Apps\VSCode.lnk',
              targetPath: r'C:\Apps\Code.exe',
              installedTime: nowSec - 1 * 86400,
            ),
            StartMenuAppItem(
              name: 'Windows Terminal',
              shortcutPath: r'C:\Apps\WT.lnk',
              targetPath: r'C:\Apps\wt.exe',
              installedTime: nowSec - 3 * 86400,
            ),
            StartMenuAppItem(
              name: 'Obsidian',
              shortcutPath: r'C:\Apps\Obsidian.lnk',
              targetPath: r'C:\Apps\Obsidian.exe',
              installedTime: nowSec - 6 * 86400,
            ),
            StartMenuAppItem(
              name: 'Blender',
              shortcutPath: r'C:\Apps\Blender.lnk',
              targetPath: r'C:\Apps\blender.exe',
              installedTime: nowSec - 12 * 86400,
            ),
            StartMenuAppItem(
              name: 'Older Tool',
              shortcutPath: r'C:\Apps\Old.lnk',
              targetPath: r'C:\Apps\old.exe',
              installedTime: nowSec - 90 * 86400,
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
    expect(find.text('关机或注销 (U)'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyU);
    await tester.pump();
    expect(find.textContaining('按 L / S / I / R / U 执行'), findsOneWidget);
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
    expect(find.text('控制中心'), findsNothing);
    expect(find.text('已接通电源'), findsNothing);
    expect(find.text('声音设置'), findsNothing);
    expect(find.text('夜间模式'), findsNothing);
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
    expect(find.text('切换'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(LiquidControlCenter),
        matching: find.byIcon(Icons.chevron_right_rounded),
      ),
      findsOneWidget,
    );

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
    expect(find.text('原生托盘'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(LiquidTrayOverflowPanel),
        matching: find.byIcon(Icons.refresh_rounded),
      ),
      findsNothing,
    );
    expect(find.byType(Tooltip), findsNothing);
    final traySize = tester.getSize(find.byType(LiquidTrayOverflowPanel));
    expect(traySize.width, lessThanOrEqualTo(180.0));
    expect(traySize.height, lessThanOrEqualTo(60.0));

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
    expect(
      find.descendant(
        of: find.byType(LiquidStartMenu),
        matching: find.byIcon(Icons.refresh_rounded),
      ),
      findsNothing,
    );
    expect(find.text('更新并重启'), findsOneWidget);
    expect(find.text('更新并关机'), findsOneWidget);
    expect(find.text('Microsoft Edge'), findsOneWidget);
    expect(find.text('GitHub - Microsoft Edge'), findsNothing);
    expect(find.text('最近安装'), findsOneWidget);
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
    // Search panel shares the Start Menu's liquid selection-box unfold:
    // its own taskbar selection lens spreads toward the upper-right and
    // the panel content stays pinned instead of zooming from a dot.
    final searchScope = tester.widget<LiquidPopupTransitionScope>(
      find.ancestor(
        of: find.byType(LiquidEverythingSearch),
        matching: find.byType(LiquidPopupTransitionScope),
      ),
    );
    expect(searchScope.liquidSelection, isTrue);
    expect(searchScope.scaleContent, isFalse);
    expect(searchScope.anchorWidth, greaterThan(40.0));
    expect(searchScope.anchorHeight, greaterThan(40.0));
    expect(searchScope.anchorPoint, isNotNull);
    expect(searchScope.anchorRadius, greaterThan(10.0));
    expect(find.text('Everything 就绪'), findsNothing);
    expect(find.textContaining('↵ 打开'), findsNothing);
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

  testWidgets(
      'Issue 1: Start Menu supports UWP/AUMID apps, 30-day recency cutoff, A-Z grouping & jump grid, expandable folders, multi-atlas icons, loading/refresh, and Everything UWP routing',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 1. Model deserialization: fallback name, UWP/MSIX fields, multi-atlas BackdropInfo
    final parsed = StartMenuData.fromMap({
      'userName': 'Dev',
      'revision': 5,
      'isScanning': false,
      'apps': [
        {
          'id': 'Microsoft.WindowsCalculator_8wekyb3d8bbwe!App',
          'aumid': 'Microsoft.WindowsCalculator_8wekyb3d8bbwe!App',
          'name': '  计算器  ',
          'launchType': 'uwp',
          'shortcutPath': '',
          'targetPath': '',
          'groupKey': '拼音J',
          'searchAliases': 'calc jisuanqi',
          'iconSlot': 3,
          'installedTime': 0,
          'isSystemApp': true,
        },
        {
          'aumid': 'Contoso.App_12345!MainEntry',
          'name': '   ',
          'launchType': 'msix',
          'iconSlot': 4,
        },
      ],
      'recentApps': const [],
    });
    expect(parsed.revision, 5);
    expect(parsed.apps.length, 2);
    expect(parsed.apps[0].name, '计算器');
    expect(parsed.apps[0].hasLaunchTarget, isTrue);
    expect(parsed.apps[0].normalizedGroupKey, 'J');
    expect(parsed.apps[1].name, 'MainEntry');
    expect(parsed.apps[1].hasLaunchTarget, isTrue);

    final parsedBackdrop = BackdropInfo.fromMap({
      'iconAtlasTextureId': 11,
      'iconAtlasCols': 16,
      'iconAtlasRows': 16,
      'startMenuAtlasTextureId': 22,
      'startMenuAtlasCols': 24,
      'startMenuAtlasRows': 24,
      'searchAtlasTextureId': 33,
      'searchAtlasCols': 8,
      'searchAtlasRows': 8,
    });
    expect(parsedBackdrop.startMenuAtlasTextureId, 22);
    expect(parsedBackdrop.startMenuAtlasCols, 24);
    expect(parsedBackdrop.startMenuAtlasRows, 24);

    // 2. Empty/expired (>30d) & system/auxiliary apps hide '最近安装' cleanly
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final launchedApps = <StartMenuAppItem>[];
    final pinnedApps = <StartMenuAppItem>[];

    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidStartMenu(
                isDarkGlass: true,
                isLoading: true,
                data: const StartMenuData(userName: 'Dev', isScanning: true),
                pinnedWindows: const [],
                iconAtlasTextureId: 101,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                startMenuAtlasTextureId: 202,
                startMenuAtlasCols: 24,
                startMenuAtlasRows: 24,
                onLaunchPath: (_) {},
                onLaunchApp: launchedApps.add,
                onPinApp: (_, _) {},
                onPinStartApp: pinnedApps.add,
                onPowerAction: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('正在加载应用列表…'), findsOneWidget);
    expect(find.text('未找到匹配的应用'), findsNothing);

    // 3. No recent apps within 30 days (old + system + auxiliary) -> section hidden, refresh button works
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidStartMenu(
                isDarkGlass: true,
                data: StartMenuData(
                  userName: 'Dev',
                  apps: [
                    StartMenuAppItem(
                      name: 'Ancient App',
                      shortcutPath: r'C:\Start\Ancient.lnk',
                      targetPath: r'C:\Apps\ancient.exe',
                      installedTime: nowSec - 60 * 86400,
                    ),
                    StartMenuAppItem(
                      name: 'Inbox Store App',
                      aumid: 'Microsoft.Inbox_1!App',
                      launchType: 'uwp',
                      isSystemApp: true,
                      installedTime: nowSec - 1 * 86400,
                    ),
                    StartMenuAppItem(
                      name: 'Uninstall Tool',
                      shortcutPath: r'C:\Start\Uninstall.lnk',
                      targetPath: r'C:\Apps\unins000.exe',
                      isAuxiliary: true,
                      installedTime: nowSec - 1 * 86400,
                    ),
                  ],
                ),
                pinnedWindows: const [],
                iconAtlasTextureId: 101,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                startMenuAtlasTextureId: 202,
                startMenuAtlasCols: 24,
                startMenuAtlasRows: 24,
                onLaunchPath: (_) {},
                onLaunchApp: launchedApps.add,
                onPinApp: (_, _) {},
                onPinStartApp: pinnedApps.add,
                onPowerAction: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('最近安装'), findsNothing);
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);

    // 4. Multi-atlas distinction + A-Z grouping + Jump Grid + expandable folders + UWP launch & pin
    final uwpApp = StartMenuAppItem(
      id: 'Microsoft.Photos_8wekyb3d8bbwe!App',
      aumid: 'Microsoft.Photos_8wekyb3d8bbwe!App',
      name: 'Photos',
      launchType: 'uwp',
      groupKey: 'P',
      searchAliases: 'zhaopian gallery',
      iconSlot: 5,
      installedTime: nowSec - 2 * 86400,
    );
    final suiteApp1 = StartMenuAppItem(
      id: 'suite-1',
      name: 'Builder CLI',
      shortcutPath: r'C:\Start\DevSuite\Builder.lnk',
      targetPath: r'C:\DevSuite\builder.exe',
      folderName: 'DevSuite',
      groupKey: 'B',
      iconSlot: 6,
      installedTime: nowSec - 50 * 86400,
    );
    final suiteApp2 = StartMenuAppItem(
      id: 'suite-2',
      name: 'Debugger UI',
      shortcutPath: r'C:\Start\DevSuite\Debugger.lnk',
      targetPath: r'C:\DevSuite\debugger.exe',
      folderName: 'DevSuite',
      groupKey: 'D',
      iconSlot: 7,
      installedTime: nowSec - 50 * 86400,
    );
    final numApp = StartMenuAppItem(
      id: 'num-1',
      name: '7-Zip File Manager',
      shortcutPath: r'C:\Start\7z.lnk',
      targetPath: r'C:\7z\7zFM.exe',
      groupKey: '#',
      iconSlot: 8,
      installedTime: nowSec - 80 * 86400,
    );

    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidStartMenu(
                isDarkGlass: true,
                data: StartMenuData(
                  userName: 'Dev',
                  apps: [numApp, suiteApp1, suiteApp2, uwpApp],
                ),
                pinnedWindows: [
                  AppWindowItem(
                    hwnd: 0,
                    title: 'Pinned Edge',
                    appName: 'Edge',
                    exePath: r'C:\Edge\msedge.exe',
                    isActive: false,
                    isMinimized: false,
                    isPinned: true,
                    isRunning: false,
                    iconSlot: 2,
                    iconPng: Uint8List(0),
                  ),
                ],
                iconAtlasTextureId: 101,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                startMenuAtlasTextureId: 202,
                startMenuAtlasCols: 24,
                startMenuAtlasRows: 24,
                onLaunchPath: (_) {},
                onLaunchApp: launchedApps.add,
                onPinApp: (_, _) {},
                onPinStartApp: pinnedApps.add,
                onPowerAction: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Verify taskbar atlas (101) is used for pinned window and Start Menu atlas (202) for recent UWP app
    final textures = tester.widgetList<Texture>(find.byType(Texture)).toList();
    expect(textures.map((t) => t.textureId), containsAll([101, 202]));
    expect(find.text('最近安装'), findsOneWidget);
    expect(find.text('Photos'), findsOneWidget);

    // Switch to '所有应用' -> verify '#' / 'D' / 'P' groups, '最近添加', and collapsed folder
    await tester.tap(find.text('所有应用'));
    await tester.pump();
    expect(find.text('最近添加'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(ListView), matching: find.text('#')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(ListView), matching: find.text('D')),
      findsOneWidget,
    );
    expect(find.text('DevSuite'), findsOneWidget);
    expect(find.text('Builder CLI'), findsNothing);

    // Expand 'DevSuite' folder -> children become visible
    await tester.tap(find.text('DevSuite'));
    await tester.pump();
    expect(find.text('Builder CLI'), findsOneWidget);
    expect(find.text('Debugger UI'), findsOneWidget);

    // Tap section header '#' -> opens A-Z Letter Jump Grid overlay
    await tester.tap(find.text('#'));
    await tester.pump();
    expect(find.text('Z'), findsOneWidget);
    expect(find.text('P'), findsOneWidget);

    // Tap available letter 'P' -> closes jump grid and shows 'Photos'
    await tester.tap(find.text('P'));
    await tester.pumpAndSettle();
    expect(find.text('Z'), findsNothing);
    expect(find.text('Photos'), findsWidgets);

    // IME composition must not dispatch search or hijack Enter mid-composition
    final launchedBeforeIme = launchedApps.length;
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: "zhao'pian",
        selection: TextSelection.collapsed(offset: 9),
        composing: TextRange(start: 0, end: 9),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(launchedApps.length, launchedBeforeIme);

    // Search via alias ('gallery') and launch UWP app with Enter
    await tester.enterText(find.byType(TextField), 'gallery');
    await tester.pump();
    expect(find.text('Photos'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(launchedApps.last.aumid, uwpApp.aumid);
    expect(launchedApps.last.launchType, 'uwp');

    // Hover UWP search result -> '固定' appears and routes through onPinStartApp
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.text('Photos')));
    await tester.pump();
    expect(find.text('固定'), findsOneWidget);
    await tester.tap(find.text('固定'));
    await tester.pump();
    await mouse.removePointer();
    expect(pinnedApps.last.aumid, uwpApp.aumid);

    // 5. Everything Search: keeps AUMID-only UWP apps, uses 3-way atlas, routes via onLaunchStartApp, guards Ctrl+Enter
    final everythingLaunchedApps = <(StartMenuAppItem, String)>[];
    final everythingRevealed = <String>[];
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
                startMenuData: StartMenuData(apps: [uwpApp]),
                pinnedWindows: const [],
                everythingStatus: const EverythingStatus(
                  running: true,
                  installed: true,
                ),
                searchResponse: const EverythingSearchResponse(
                  requestId: 1,
                  query: 'photos',
                  everythingRunning: true,
                  succeeded: true,
                  totalCount: 1,
                  items: [
                    EverythingSearchItem(
                      name: 'photos_backup.zip',
                      parentPath: r'D:\Backups',
                      fullPath: r'D:\Backups\photos_backup.zip',
                      isFolder: false,
                      iconSlot: 1,
                    ),
                  ],
                ),
                recentQueries: const [],
                iconAtlasTextureId: 101,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                startMenuAtlasTextureId: 202,
                startMenuAtlasCols: 24,
                startMenuAtlasRows: 24,
                searchAtlasTextureId: 303,
                searchAtlasCols: 8,
                searchAtlasRows: 8,
                onQueryChanged: (_, _, _) {},
                onOpenPath: (_, _) {},
                onLaunchStartApp: (app, q) =>
                    everythingLaunchedApps.add((app, q)),
                onRevealPath: everythingRevealed.add,
                onLaunchEverything: () {},
                onOpenInEverything: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'photos');
    await tester.pump(const Duration(milliseconds: 90));

    // UWP app uses Start Menu atlas (202), Everything file uses Search atlas (303)
    final searchTextures =
        tester.widgetList<Texture>(find.byType(Texture)).toList();
    expect(searchTextures.map((t) => t.textureId), containsAll([202, 303]));

    // Ctrl+Enter on AUMID-only UWP item (index 0) must NOT invoke revealSearchResult
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(everythingRevealed, isEmpty);

    // Enter on AUMID-only UWP item routes through onLaunchStartApp
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(everythingLaunchedApps.length, 1);
    expect(everythingLaunchedApps.single.$1.aumid, uwpApp.aumid);
  });

  testWidgets(
      'Issue 2: LiquidWindowPreviewPanel renders single outer contour with zero inner BoxDecoration borders and borderless multi-window hover fill',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 620);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    void expectNoInnerBorders() {
      final previewElement = tester.element(find.byType(LiquidWindowPreviewPanel));
      void visit(Element element) {
        if (element.widget is LiquidPopupGlassPlate) {
          return;
        }
        final widget = element.widget;
        if (widget is DecoratedBox && widget.decoration is BoxDecoration) {
          final dec = widget.decoration as BoxDecoration;
          expect(
            dec.border,
            isNull,
            reason: 'Inner preview widget must not draw any BoxDecoration border',
          );
        }
        element.visitChildren(visit);
      }

      previewElement.visitChildren(visit);
    }

    // 1. Single-window preview: zero inner borders and transparent card fill even when hovered
    final singleLayout = WindowPreviewLayout.compute(
      windowCount: 1,
      viewportWidth: 1200,
      popupScale: 1.0,
    );
    expect(WindowPreviewLayout.thumbWellInset, 0.0);
    expect(WindowPreviewLayout.cardInnerPad, 4.0);
    expect(WindowPreviewLayout.cardGap, 12.0);

    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidWindowPreviewPanel(
                appItem: AppWindowItem(
                  hwnd: 901,
                  title: 'Single Window',
                  appName: 'Notes',
                  isActive: true,
                  isMinimized: false,
                  iconPng: Uint8List(0),
                ),
                isDarkGlass: false,
                popupLeft: 100,
                popupTop: 100,
                targetWidth: singleLayout.unscaledWidth,
                targetHeight: singleLayout.unscaledHeight,
                targetRadius: WindowPreviewLayout.panelRadius,
                layout: singleLayout,
                iconAtlasTextureId: -1,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                onActivateWindow: (_) {},
                onCloseWindow: (_) {},
                onSecondaryTapWindow: (_, _) {},
                onSyncThumbnails: (_, _) {},
                onClearThumbnails: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expectNoInnerBorders();

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.text('Single Window')));
    await tester.pumpAndSettle();
    expectNoInnerBorders();
    await mouse.removePointer();

    // 2. Multi-window preview: zero inner borders at rest AND on hover, soft borderless wash on hover
    final multiLayout = WindowPreviewLayout.compute(
      windowCount: 2,
      viewportWidth: 1200,
      popupScale: 1.0,
    );
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidWindowPreviewPanel(
                appItem: AppWindowItem(
                  hwnd: 911,
                  title: 'Tab A',
                  appName: 'Browser',
                  isActive: true,
                  isMinimized: false,
                  iconPng: Uint8List(0),
                  subWindows: const [
                    AppWindowInstance(
                      hwnd: 911,
                      title: 'Tab A',
                      isActive: true,
                      isMinimized: false,
                    ),
                    AppWindowInstance(
                      hwnd: 912,
                      title: 'Tab B',
                      isActive: false,
                      isMinimized: false,
                    ),
                  ],
                ),
                isDarkGlass: false,
                popupLeft: 100,
                popupTop: 100,
                targetWidth: multiLayout.unscaledWidth,
                targetHeight: multiLayout.unscaledHeight,
                targetRadius: WindowPreviewLayout.panelRadius,
                layout: multiLayout,
                iconAtlasTextureId: -1,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                onActivateWindow: (_) {},
                onCloseWindow: (_) {},
                onSecondaryTapWindow: (_, _) {},
                onSyncThumbnails: (_, _) {},
                onClearThumbnails: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expectNoInnerBorders();

    final multiMouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await multiMouse.addPointer(location: tester.getCenter(find.text('Tab B')));
    await tester.pumpAndSettle();
    expectNoInnerBorders();
    await multiMouse.removePointer();
  });

  testWidgets(
      'Issue 3: LiquidTaskbarContextMenu dynamically computes bold hover width with zero overflow for all Chinese/mixed labels',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final testLabels = const [
      'Liquid Glass设置',
      '网络和 Internet 设置',
      '关闭所有窗口 (10)',
      '取消固定到任务栏',
    ];

    late BuildContext capturedContext;
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          theme: ThemeData(
            brightness: Brightness.light,
            fontFamily: 'Microsoft YaHei UI',
            fontFamilyFallback: const ['Segoe UI', 'Microsoft YaHei'],
          ),
          home: Builder(
            builder: (context) {
              capturedContext = context;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      ),
    );
    await tester.pump();

    const nonTextOverhead =
        LiquidTaskbarContextMenu.inset * 2 + 20.0 + 15.0 + 8.0; // 51.0 px
    final baseBodyStyle =
        (Theme.of(capturedContext).textTheme.bodyMedium ?? const TextStyle());
    final textScaler = MediaQuery.textScalerOf(capturedContext);

    for (final label in testLabels) {
      final items = [
        LiquidContextMenuAction(
          icon: Icons.tune_rounded,
          label: label,
          onTap: () {},
        ),
      ];
      final width = LiquidTaskbarContextMenu.computeWidth(capturedContext, items);
      final textBudget = width - nonTextOverhead;

      for (final weight in const [FontWeight.w500, FontWeight.w600]) {
        final painter = TextPainter(
          text: TextSpan(
            text: label,
            style: baseBodyStyle.copyWith(
              fontSize: 13,
              fontWeight: weight,
              letterSpacing: 0,
              height: 1.1,
            ),
          ),
          maxLines: 1,
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
        )..layout(maxWidth: textBudget);
        expect(
          painter.didExceedMaxLines,
          isFalse,
          reason: 'Label "$label" overflowed at $weight (width=$width, budget=$textBudget)',
        );
        painter.dispose();
      }
    }

    // Verify hover bolding (FontWeight.w600) is preserved visually on hover
    final menuItems = [
      LiquidContextMenuAction(
        icon: Icons.monitor_heart_outlined,
        label: '任务管理器',
        onTap: () {},
      ),
      LiquidContextMenuAction(
        icon: Icons.tune_rounded,
        label: 'Liquid Glass设置',
        onTap: () {},
      ),
    ];
    final computedW = LiquidTaskbarContextMenu.computeWidth(
      capturedContext,
      menuItems,
    );
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidTaskbarContextMenu(
                isDarkGlass: false,
                tuning: const GlassTuningConfig(),
                menuWidth: computedW,
                items: menuItems,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Taskbar / pinned-icon right-click menus render the exact same
    // LiquidPopupGlassPlate material (and optics) as the taskbar capsule and
    // Control Center.
    expect(find.byType(LiquidPopupGlassPlate), findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(
      location: tester.getCenter(find.text('Liquid Glass设置')),
    );
    await tester.pumpAndSettle();

    final hoveredText = tester.widget<Text>(find.text('Liquid Glass设置'));
    expect(hoveredText.style?.fontWeight, FontWeight.w600);
    expect(hoveredText.style?.letterSpacing, 0);
    await mouse.removePointer();
  });

  testWidgets(
      'Bug #1 & Hardening #6: AUMID pins with non-empty exePath route via launchStartApp across Start Menu, Everything Search, and Taskbar; closed AUMID-only pin hides Open Location',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final uwpPinnedWithExe = AppWindowItem(
      hwnd: 0,
      title: 'Calculator',
      appName: '计算器',
      exePath:
          r'C:\Program Files\WindowsApps\Microsoft.WindowsCalculator_11.0\CalculatorApp.exe',
      aumid: 'Microsoft.WindowsCalculator_8wekyb3d8bbwe!App',
      isActive: false,
      isMinimized: false,
      isPinned: true,
      isRunning: false,
      iconPng: Uint8List(0),
    );
    final closedAumidOnlyPin = AppWindowItem(
      hwnd: 0,
      title: 'Settings',
      appName: '设置',
      exePath: '',
      aumid: 'windows.immersivecontrolpanel_cw5n1h2txyewy!microsoft.windows.immersivecontrolpanel',
      isActive: false,
      isMinimized: false,
      isPinned: true,
      isRunning: false,
      iconPng: Uint8List(0),
    );

    // 1. LiquidStartMenu: tapping pinned UWP app with non-empty exePath routes to onLaunchApp, NOT onLaunchPath
    final startLaunchedApps = <StartMenuAppItem>[];
    final startLaunchedPaths = <String>[];
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidStartMenu(
                isDarkGlass: true,
                data: const StartMenuData(userName: 'Dev', revision: 1),
                pinnedWindows: [uwpPinnedWithExe],
                iconAtlasTextureId: -1,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                onLaunchPath: startLaunchedPaths.add,
                onLaunchApp: startLaunchedApps.add,
                onPinApp: (_, _) {},
                onPowerAction: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('计算器'));
    await tester.pump();
    expect(startLaunchedPaths, isEmpty);
    expect(startLaunchedApps.length, 1);
    expect(startLaunchedApps.single.aumid, uwpPinnedWithExe.aumid);
    expect(startLaunchedApps.single.launchType, 'uwp');

    // 2. LiquidEverythingSearch: Quick Launch pinned UWP app with non-empty exePath routes to onLaunchStartApp, NOT onOpenPath
    final searchLaunchedApps = <StartMenuAppItem>[];
    final searchOpenedPaths = <String>[];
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
                pinnedWindows: [uwpPinnedWithExe],
                everythingStatus: const EverythingStatus(
                  running: true,
                  installed: true,
                ),
                searchResponse: const EverythingSearchResponse(
                  everythingRunning: true,
                ),
                recentQueries: const [],
                iconAtlasTextureId: -1,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                searchAtlasTextureId: -1,
                searchAtlasCols: 8,
                searchAtlasRows: 8,
                onQueryChanged: (_, _, _) {},
                onOpenPath: (path, _) => searchOpenedPaths.add(path),
                onLaunchStartApp: (app, _) => searchLaunchedApps.add(app),
                onRevealPath: (_) {},
                onLaunchEverything: () {},
                onOpenInEverything: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('计算器'));
    await tester.pump();
    expect(searchOpenedPaths, isEmpty);
    expect(searchLaunchedApps.length, 1);
    expect(searchLaunchedApps.single.aumid, uwpPinnedWithExe.aumid);

    // 3. LiquidTaskbarTabStrip: tapping closed AUMID-only pin dispatches onTapAppItem
    final tappedItems = <AppWindowItem>[];
    const config = GlassTuningConfig(iconSize: 24.0, iconSpacing: 6.0);
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                height: 58,
                child: AdaptiveLiquidGlassLayer(
                  quality: GlassQuality.premium,
                  settings: config.toBarSettings(),
                  child: LiquidTaskbarTabStrip(
                    windows: [closedAumidOnlyPin],
                    isDarkGlass: false,
                    tuning: config,
                    onSystemShortcut: (_, _) {},
                    onActivateOrMinimizeWindow: (_) {},
                    onLaunchNewInstance: (_) {},
                    onTapAppItem: (item, _) => tappedItems.add(item),
                    onShowWindowContextMenu: (_, _) {},
                    onStartSecondaryTap: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final tabStripRect = tester.getRect(find.byType(LiquidTaskbarTabStrip));
    final slotW = config.slotWidth;
    final trackW = 3 * slotW + 8.0;
    final slot2Center = Offset(
      tabStripRect.center.dx - trackW / 2 + 4.0 + 2 * slotW + slotW / 2,
      tabStripRect.center.dy,
    );
    await tester.tapAt(slot2Center);
    await tester.pump();
    expect(tappedItems.length, 1);
    expect(tappedItems.single.aumid, closedAumidOnlyPin.aumid);

    // 4. Right-clicking closed AUMID-only pin on taskbar hides '打开所在位置'
    await tester.pumpWidget(
      LiquidGlassTaskbarApp(
        enableNativeBridge: false,
        initialWindows: [closedAumidOnlyPin],
      ),
    );
    await tester.pump();
    final appStripRect = tester.getRect(find.byType(LiquidTaskbarTabStrip));
    final appSlot2Center = Offset(
      appStripRect.center.dx - trackW / 2 + 4.0 + 2 * slotW + slotW / 2,
      appStripRect.center.dy,
    );
    await tester.tapAt(appSlot2Center, buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(LiquidTaskbarContextMenu), findsOneWidget);
    expect(find.text('取消固定到任务栏'), findsOneWidget);
    expect(find.text('打开所在位置'), findsNothing);
    expect(find.text('关闭窗口'), findsNothing);
  });

  testWidgets(
      'Bug #3: revision > 0 with empty recentApps trusts backend and hides recent sections instead of running Dart 30-day fallback',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final freshApp = StartMenuAppItem(
      id: 'fresh-app',
      name: 'Fresh App',
      shortcutPath: r'C:\Start\Fresh.lnk',
      targetPath: r'C:\Apps\fresh.exe',
      groupKey: 'F',
      installedTime: nowSec - 86400,
    );

    Widget buildMenu(StartMenuData data) => LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.dark),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: LiquidStartMenu(
                  isDarkGlass: true,
                  data: data,
                  pinnedWindows: const [],
                  iconAtlasTextureId: -1,
                  iconAtlasCols: 16,
                  iconAtlasRows: 16,
                  onLaunchPath: (_) {},
                  onPinApp: (_, _) {},
                  onPowerAction: (_) {},
                  onDismiss: () {},
                ),
              ),
            ),
          ),
        );

    // Backend revision > 0 with intentionally empty recentApps -> hidden on both Home and All Apps
    await tester.pumpWidget(
      buildMenu(
        StartMenuData(
          userName: 'Dev',
          revision: 3,
          apps: [freshApp],
          recentApps: const [],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('最近安装'), findsNothing);

    await tester.tap(find.text('所有应用'));
    await tester.pump();
    expect(find.text('最近添加'), findsNothing);

    // Legacy / test payload with revision == 0 still uses Dart 30-day fallback
    await tester.pumpWidget(
      buildMenu(
        StartMenuData(
          userName: 'Dev',
          revision: 0,
          apps: [freshApp],
          recentApps: const [],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('最近添加'), findsOneWidget);
  });

  testWidgets(
      'Polish #4: All Apps uses folderGroupKey for Chinese folders, sorts folders into backend-ordered buckets, and counts only visible non-auxiliary apps',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final parsed = StartMenuData.fromMap({
      'userName': 'Dev',
      'revision': 2,
      'isScanning': false,
      'apps': [
        // Child in bucket B belonging to folder 'Visual Studio 2022' (bucket V)
        {
          'id': 'vs-blend',
          'name': 'Blend for Visual Studio',
          'shortcutPath': r'C:\Start\VS\Blend.lnk',
          'targetPath': r'C:\VS\blend.exe',
          'folderName': 'Visual Studio 2022',
          'folderGroupKey': 'V',
          'groupKey': 'B',
          'iconSlot': 1,
        },
        // Children in buckets Q and W belonging to Chinese folder '腾讯软件' (folderGroupKey 'T')
        {
          'id': 'tencent-qq',
          'name': 'QQ',
          'shortcutPath': r'C:\Start\Tencent\QQ.lnk',
          'targetPath': r'C:\Tencent\QQ.exe',
          'folderName': '腾讯软件',
          'folderGroupKey': 'T',
          'groupKey': 'Q',
          'iconSlot': 2,
        },
        {
          'id': 'app-telegram',
          'name': 'Telegram',
          'shortcutPath': r'C:\Start\Telegram.lnk',
          'targetPath': r'C:\Telegram\Telegram.exe',
          'groupKey': 'T',
          'iconSlot': 3,
        },
        // Hidden top-level auxiliary app (must NOT be counted in '全部应用 (N)')
        {
          'id': 'aux-uninstall',
          'name': 'Uninstall Helper',
          'shortcutPath': r'C:\Start\Uninstall.lnk',
          'targetPath': r'C:\Tools\unins000.exe',
          'groupKey': 'U',
          'isAuxiliary': true,
          'iconSlot': 4,
        },
        // Bucket V top-level apps in backend order around 'Visual Studio 2022'
        {
          'id': 'app-vagrant',
          'name': 'Vagrant',
          'shortcutPath': r'C:\Start\Vagrant.lnk',
          'targetPath': r'C:\Vagrant\vagrant.exe',
          'groupKey': 'V',
          'iconSlot': 5,
        },
        {
          'id': 'vs-ide',
          'name': 'Visual Studio 2022',
          'shortcutPath': r'C:\Start\VS\VS.lnk',
          'targetPath': r'C:\VS\devenv.exe',
          'folderName': 'Visual Studio 2022',
          'folderGroupKey': 'V',
          'groupKey': 'V',
          'iconSlot': 6,
        },
        {
          'id': 'app-vlc',
          'name': 'VLC',
          'shortcutPath': r'C:\Start\VLC.lnk',
          'targetPath': r'C:\VLC\vlc.exe',
          'groupKey': 'V',
          'iconSlot': 7,
        },
        {
          'id': 'tencent-wechat',
          'name': '微信',
          'shortcutPath': r'C:\Start\Tencent\WeChat.lnk',
          'targetPath': r'C:\Tencent\WeChat.exe',
          'folderName': '腾讯软件',
          'folderGroupKey': 'T',
          'groupKey': 'W',
          'iconSlot': 8,
        },
      ],
      'recentApps': const [],
    });

    // Verify folderGroupKey parsed from payload
    expect(parsed.apps.length, 8);
    expect(
      parsed.apps.firstWhere((a) => a.id == 'tencent-qq').folderGroupKey,
      'T',
    );
    expect(
      parsed.apps.firstWhere((a) => a.id == 'tencent-wechat').folderGroupKey,
      'T',
    );

    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidStartMenu(
                isDarkGlass: true,
                data: parsed,
                pinnedWindows: const [],
                iconAtlasTextureId: -1,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                startMenuAtlasTextureId: 202,
                startMenuAtlasCols: 24,
                startMenuAtlasRows: 24,
                onLaunchPath: (_) {},
                onPinApp: (_, _) {},
                onPowerAction: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('所有应用'));
    await tester.pump();

    // 1. Header count excludes top-level auxiliary app (7 visible non-auxiliary apps, not 8)
    expect(find.text('全部应用 (7)'), findsOneWidget);
    expect(find.text('全部应用 (8)'), findsNothing);
    expect(find.text('Uninstall Helper'), findsNothing);

    // 2. Chinese multi-letter folder '腾讯软件' buckets under 'T' (NOT '#')
    expect(
      find.descendant(of: find.byType(ListView), matching: find.text('#')),
      findsNothing,
    );
    final tHeaderRect = tester.getRect(
      find.descendant(of: find.byType(ListView), matching: find.text('T')),
    );
    final tencentFolderRect = tester.getRect(find.text('腾讯软件'));
    final vHeaderRect = tester.getRect(
      find.descendant(of: find.byType(ListView), matching: find.text('V')),
    );
    expect(tencentFolderRect.top, greaterThan(tHeaderRect.top));
    expect(tencentFolderRect.top, lessThan(vHeaderRect.top));

    // 3. 'Visual Studio 2022' folder is sorted between 'Vagrant' and 'VLC' in bucket 'V'
    //    even though its child 'Blend' appeared earlier in bucket 'B'.
    final vagrantRect = tester.getRect(find.text('Vagrant'));
    final vsFolderRect = tester.getRect(find.text('Visual Studio 2022'));
    final vlcRect = tester.getRect(find.text('VLC'));
    expect(vagrantRect.top, greaterThan(vHeaderRect.top));
    expect(vsFolderRect.top, greaterThan(vagrantRect.top));
    expect(vlcRect.top, greaterThan(vsFolderRect.top));
  });

  testWidgets(
      'Unified LiquidBubbleSurface glides across tray, Win+X, Control Center, Start Menu, Search, and Context Menu with streamlined UI',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final interacted = <(int, String, Rect, Offset)>[];
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    // 1. Tray Overflow: compact grid with 2D LiquidBubbleSurface, no refresh/native buttons, reports tile geometry
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidTrayOverflowPanel(
                isDarkGlass: true,
                items: const [
                  TrayIconItem(id: 11, hwnd: 101, uid: 1, tooltip: 'WeChat'),
                  TrayIconItem(id: 12, hwnd: 102, uid: 2, tooltip: 'Clash'),
                  TrayIconItem(id: 13, hwnd: 103, uid: 3, tooltip: 'Steam'),
                ],
                iconAtlasTextureId: -1,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                onInteractIcon: (_, _) {},
                onInteractIconAt: (item, action, rect, tapPos) {
                  interacted.add((item.id, action, rect, tapPos));
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LiquidBubbleSurface), findsOneWidget);
    expect(find.text('原生托盘'), findsNothing);
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);

    final tiles = find.byType(LiquidBubbleItem);
    expect(tiles, findsNWidgets(3));
    await mouse.moveTo(tester.getCenter(tiles.at(0)));
    await tester.pump(const Duration(milliseconds: 90));
    await mouse.moveTo(tester.getCenter(tiles.at(2)));
    await tester.pump(const Duration(milliseconds: 140));

    await tester.tapAt(
      tester.getCenter(tiles.at(1)),
      buttons: kSecondaryMouseButton,
    );
    await tester.pump();
    expect(interacted.length, 1);
    expect(interacted.first.$1, 12);
    expect(interacted.first.$2, 'rightClick');
    expect(interacted.first.$3.width, greaterThan(20.0));
    expect(interacted.first.$3.height, greaterThan(20.0));

    // 2. Win+X Menu: cross-column + power strip LiquidBubbleSurface, no resting '关机或注销 (U)'
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidWinXMenu(
                isDarkGlass: true,
                onSelectAction: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LiquidBubbleSurface), findsNWidgets(2));
    expect(find.text('关机或注销 (U)'), findsNothing);
    await mouse.moveTo(tester.getCenter(find.text('设备管理器')));
    await tester.pump(const Duration(milliseconds: 80));
    await mouse.moveTo(tester.getCenter(find.text('任务管理器')));
    await tester.pump(const Duration(milliseconds: 140));

    // 3. Control Center: tiles + Clash segmented bubble, no title/power/sound footer
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.dark),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidControlCenter(
                isDarkGlass: true,
                status: const SystemStatus(),
                controlState: const ControlCenterState(
                  ethernetConnected: true,
                  bluetoothOn: true,
                  clashConnected: true,
                  clashMode: 'rule',
                ),
                volume: 0.5,
                onVolumeChanged: (_) {},
                onToggleMute: () {},
                onSelectAudioDevice: (_) {},
                onDisconnectWifi: () {},
                onRunAction: (_) {},
                onSelectClashMode: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LiquidBubbleSurface), findsNWidgets(2));
    expect(find.text('控制中心'), findsNothing);
    expect(find.text('已接通电源'), findsNothing);
    expect(find.text('声音设置'), findsNothing);
    expect(find.text('夜间模式'), findsNothing);
    await mouse.moveTo(tester.getCenter(find.text('规则')));
    await tester.pump(const Duration(milliseconds: 80));
    await mouse.moveTo(tester.getCenter(find.text('直连')));
    await tester.pump(const Duration(milliseconds: 140));
  });

  test(
      'LiquidBubbleJelly produces two-phase 2D travel stretch and landing squish/bulge with row-safe caps',
      () {
    // 1. Horizontal takeoff stretch (iconGrid): pulls leading right edge forward
    //    and thins vertically for volume preservation.
    final hStretch = LiquidBubbleJelly.resolveRect(
      leadX: 100,
      leadY: 50,
      trailX: 90,
      trailY: 50,
      width: 40,
      height: 40,
      dirX: 1.0,
      dirY: 0.0,
      stretchX: 0.16,
      stretchY: 0.0,
      preset: LiquidBubblePreset.iconGrid,
      enableJelly: true,
    );
    expect(hStretch.width, greaterThan(44.0));
    expect(hStretch.height, lessThan(38.0));
    expect(hStretch.right - 120.0, greaterThan(4.0));

    // 2. Horizontal landing overshoot (trail passes lead in +X travel dir):
    //    compresses width with right edge mostly pinned & bulges height outward.
    final hSquish = LiquidBubbleJelly.resolveRect(
      leadX: 100,
      leadY: 50,
      trailX: 108,
      trailY: 50,
      width: 40,
      height: 40,
      dirX: 1.0,
      dirY: 0.0,
      stretchX: 0.0,
      stretchY: 0.0,
      preset: LiquidBubblePreset.iconGrid,
      enableJelly: true,
    );
    expect(hSquish.width, lessThan(36.0));
    expect(hSquish.height, greaterThan(44.0));
    // Leading edge stays anchored near 120 while trailing edge moves inward.
    expect((120.0 - hSquish.right).abs(), lessThan(1.5));
    expect(hSquish.left - 80.0, greaterThan(4.0));

    // 3. Vertical landing overshoot on wide textRow (512x38): squishes height
    //    while clamping transverse horizontal bulge cleanly within <= 8.5px/side.
    final vRowSquish = LiquidBubbleJelly.resolveRect(
      leadX: 274,
      leadY: 120,
      trailX: 274,
      trailY: 130,
      width: 512,
      height: 38,
      dirX: 0.0,
      dirY: 1.0,
      stretchX: 0.0,
      stretchY: 0.0,
      preset: LiquidBubblePreset.textRow,
      enableJelly: true,
    );
    expect(vRowSquish.height, lessThan(33.0));
    expect(vRowSquish.width, greaterThan(512.0));
    expect(vRowSquish.width, lessThanOrEqualTo(512.0 + 17.01));

    // 4. Disabled jelly returns exact unstretched bounds.
    final disabled = LiquidBubbleJelly.resolveRect(
      leadX: 100,
      leadY: 50,
      trailX: 112,
      trailY: 60,
      width: 40,
      height: 40,
      dirX: 1.0,
      dirY: 1.0,
      stretchX: 0.16,
      stretchY: 0.16,
      preset: LiquidBubblePreset.iconGrid,
      enableJelly: false,
    );
    expect(disabled, const Rect.fromLTWH(80, 30, 40, 40));
  });

  testWidgets(
      'Start Menu keeps shadow breathing room & appTile optics, and light Control Center replaces milky white cards with recessed glass wells',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 1. Start Menu: Pinned Grid uses appTile preset + full-width bubble surface
    //    with 18px horizontal internal padding so edge shadows never clip.
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidStartMenu(
                isDarkGlass: false,
                data: const StartMenuData(
                  userName: 'Alex',
                  apps: [
                    StartMenuAppItem(
                      name: 'Visual Studio Code Insiders Enterprise Edition',
                      shortcutPath: r'C:\Apps\VSCode.lnk',
                      targetPath: r'C:\Apps\Code.exe',
                    ),
                    StartMenuAppItem(
                      name: 'Windows Terminal Preview',
                      shortcutPath: r'C:\Apps\WT.lnk',
                      targetPath: r'C:\Apps\wt.exe',
                    ),
                  ],
                ),
                pinnedWindows: [
                  AppWindowItem(
                    hwnd: 1,
                    title: 'Visual Studio Code Insiders Enterprise Edition',
                    appName: 'Visual Studio Code Insiders Enterprise Edition',
                    exePath: r'C:\Apps\Code.exe',
                    isActive: false,
                    isMinimized: false,
                    isPinned: true,
                    iconPng: Uint8List(0),
                  ),
                ],
                iconAtlasTextureId: -1,
                iconAtlasCols: 16,
                iconAtlasRows: 16,
                onLaunchPath: (_) {},
                onPinApp: (_, _) {},
                onPowerAction: (_) {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final pinnedSurface = tester
        .widgetList<LiquidBubbleSurface>(find.byType(LiquidBubbleSurface))
        .firstWhere((s) => s.preset == LiquidBubblePreset.appTile);
    expect(pinnedSurface.clampToSurface, isFalse);

    final gridView = tester.widget<GridView>(find.byType(GridView).first);
    expect(
      gridView.padding,
      const EdgeInsets.fromLTRB(18, 6, 18, 14),
    );

    // Switch to All Apps: ListView spans full width with 18px horizontal + 16px
    // bottom shadow padding inside ClipRect.
    await tester.tap(find.text('所有应用'));
    await tester.pumpAndSettle();
    final allAppsList = tester.widget<ListView>(find.byType(ListView).first);
    expect(
      allAppsList.padding,
      const EdgeInsets.fromLTRB(18, 8, 18, 16),
    );

    // 2. Light-glass Control Center: cards use recessed cool-slate translucent
    //    wells rather than opaque milky white fill.
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidControlCenter(
                isDarkGlass: false,
                status: const SystemStatus(),
                controlState: const ControlCenterState(
                  ethernetConnected: false,
                  bluetoothOn: false,
                  wifiRadioOn: false,
                  clashConnected: false,
                ),
                volume: 0.5,
                onVolumeChanged: (_) {},
                onToggleMute: () {},
                onSelectAudioDevice: (_) {},
                onDisconnectWifi: () {},
                onRunAction: (_) {},
                onSelectClashMode: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tileContainers = tester.widgetList<Container>(
      find.descendant(
        of: find.byType(LiquidControlCenter),
        matching: find.byType(Container),
      ),
    );
    final recessedCards = tileContainers.where((c) {
      final dec = c.decoration;
      if (dec is! BoxDecoration || dec.color == null) return false;
      final col = dec.color!;
      return col.r < 0.2 && col.g < 0.2 && col.b < 0.3 && col.a > 0.05 && col.a < 0.12;
    }).toList();
    expect(recessedCards.length, greaterThanOrEqualTo(4));
    final milkyWhiteCards = tileContainers.where((c) {
      final dec = c.decoration;
      if (dec is! BoxDecoration || dec.color == null) return false;
      final col = dec.color!;
      return col.r > 0.95 &&
          col.g > 0.95 &&
          col.b > 0.95 &&
          col.a >= 0.35 &&
          col.a < 0.95;
    }).toList();
    expect(milkyWhiteCards, isEmpty);
  });

  test('DockMorphGeometry resolves exact floating, phased mid-morph, and edge-fused docked shapes', () {
    // 1. Resting floating capsule (p = 0.0)
    final floating = DockMorphGeometry.resolve(
      rawProgress: 0.0,
      viewportWidth: 1920,
      floatingWidth: 1180,
      floatingHeight: 58,
      floatingBottom: 10,
      floatingRadius: 22,
      dockedHeight: 48,
    );
    expect(floating.barWidth, closeTo(1180, 0.01));
    expect(floating.barLeft, closeTo(370, 0.01));
    expect(floating.barBottom, closeTo(10, 0.01));
    expect(floating.barHeight, closeTo(58, 0.01));
    expect(floating.topRadius, closeTo(22, 0.01));
    expect(floating.bottomRadius, closeTo(22, 0.01));
    expect(floating.edgeBleed, closeTo(0, 0.01));
    expect(floating.glassShape, isA<LiquidVerticalRoundedSuperellipse>());

    // 2. Mid-morph (p = 0.5): bottom corners flatten ahead of top corners
    final mid = DockMorphGeometry.resolve(
      rawProgress: 0.5,
      viewportWidth: 1920,
      floatingWidth: 1180,
      floatingHeight: 58,
      floatingBottom: 10,
      floatingRadius: 22,
      dockedHeight: 48,
    );
    expect(mid.barWidth, closeTo(1550, 0.5));
    expect(mid.barLeft, closeTo((1920 - mid.barWidth) * 0.5, 0.01));
    expect(mid.barHeight, greaterThan(48.0));
    expect(mid.barHeight, lessThan(58.0));
    expect(mid.bottomRadius, lessThan(mid.topRadius));
    expect(mid.glassShape, isA<LiquidVerticalRoundedSuperellipse>());

    // 3. Resting docked bar (p = 1.0): full width, flush bottom, exact 48px
    //    height, zero corner radius, bezel bleed active while top edge stays exact
    final docked = DockMorphGeometry.resolve(
      rawProgress: 1.0,
      viewportWidth: 1920,
      floatingWidth: 1180,
      floatingHeight: 58,
      floatingBottom: 10,
      floatingRadius: 22,
      dockedHeight: 48,
    );
    expect(docked.barLeft, closeTo(0, 0.01));
    expect(docked.barWidth, closeTo(1920, 0.01));
    expect(docked.barBottom, closeTo(0, 0.01));
    expect(docked.barHeight, closeTo(48, 0.01));
    expect(docked.topRadius, 0.0);
    expect(docked.bottomRadius, 0.0);
    expect(docked.edgeBleed, greaterThan(16.0));
    expect(
      docked.glassBottom + docked.glassHeight,
      closeTo(docked.barTopFromBottom, 0.001),
    );
    expect(docked.glassShape, isA<LiquidVerticalRoundedSuperellipse>());
    // Keep the exact same shape class across floating, mid-morph and settled
    // frames so the shader geometry pipeline never swaps and flashes the
    // taskbar edge after the dock morph completes.
    expect(docked.glassShape.runtimeType, floating.glassShape.runtimeType);
    expect(docked.glassShape.runtimeType, mid.glassShape.runtimeType);
    final dockedLastFrame = DockMorphGeometry.resolve(
      rawProgress: 0.999,
      viewportWidth: 1920,
      floatingWidth: 1180,
      floatingHeight: 58,
      floatingBottom: 10,
      floatingRadius: 22,
      dockedHeight: 48,
      isSettled: false,
    );
    expect(docked.glassShape, dockedLastFrame.glassShape);
  });

  testWidgets(
      'LiquidGlassTaskbarApp smoothly morphs between floating and full-width docked states with interruptible spring and aligned popups',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dockCtrl = StreamController<DockStateInfo>.broadcast();
    addTearDown(dockCtrl.close);

    await tester.pumpWidget(
      LiquidGlassTaskbarApp(
        enableNativeBridge: false,
        initialDockState: const DockStateInfo(
          isDocked: false,
          monitorWidth: 1920,
          floatingWidth: 1180,
          dockedHeight: 48,
          bottomZoneHeight: 68,
          immediate: true,
        ),
        dockStateStream: dockCtrl.stream,
        initialWindows: [
          AppWindowItem(
            hwnd: 777,
            title: 'Code',
            exePath: r'C:\Apps\Code.exe',
            isActive: true,
            isMinimized: false,
            iconPng: Uint8List(0),
          ),
        ],
      ),
    );
    await tester.pump();

    // Floating state: strip centered horizontally and elevated by 10px bottomMargin
    final floatingStripRect =
        tester.getRect(find.byType(LiquidTaskbarTabStrip));
    final floatingTrayRect = tester.getRect(find.byType(SystemTrayArea));
    expect(floatingStripRect.center.dx, closeTo(960, 2.0));
    expect(floatingStripRect.height, closeTo(58, 0.5));
    expect(floatingStripRect.bottom, closeTo(720 - 10, 0.5));
    expect(floatingTrayRect.right, lessThan(1920 - 300));

    // Trigger expand to docked (e.g. window maximized or snapped)
    dockCtrl.add(
      const DockStateInfo(
        isDocked: true,
        monitorWidth: 1920,
        floatingWidth: 1180,
        dockedHeight: 48,
        bottomZoneHeight: 68,
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));

    // Mid-morph: strip stays centered, tray glides rightward, height compresses
    final midStripRect = tester.getRect(find.byType(LiquidTaskbarTabStrip));
    final midTrayRect = tester.getRect(find.byType(SystemTrayArea));
    expect(midStripRect.center.dx, closeTo(960, 2.0));
    expect(midTrayRect.right, greaterThan(floatingTrayRect.right + 40));
    expect(midStripRect.height, lessThan(57.5));
    expect(midStripRect.height, greaterThan(48.0));

    // Settle into docked state
    await tester.pumpAndSettle();
    final dockedStripRect = tester.getRect(find.byType(LiquidTaskbarTabStrip));
    final dockedTrayRect = tester.getRect(find.byType(SystemTrayArea));
    expect(dockedStripRect.center.dx, closeTo(960, 2.0));
    expect(dockedStripRect.height, closeTo(48, 0.5));
    expect(dockedStripRect.bottom, closeTo(720, 0.5));
    expect(dockedTrayRect.right, greaterThan(1920 - 40));

    // Context menu in docked state opens cleanly above the 48px docked bar
    await tester.tapAt(const Offset(120, 700), buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.byType(LiquidTaskbarContextMenu), findsOneWidget);
    expect(
      tester.getRect(find.byType(LiquidTaskbarContextMenu)).bottom,
      lessThan(dockedStripRect.top),
    );

    // Trigger retract back to floating and interrupt mid-flight, then retract again
    dockCtrl.add(
      const DockStateInfo(
        isDocked: false,
        monitorWidth: 1920,
        floatingWidth: 1180,
        dockedHeight: 48,
        bottomZoneHeight: 68,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    dockCtrl.add(
      const DockStateInfo(
        isDocked: true,
        monitorWidth: 1920,
        floatingWidth: 1180,
        dockedHeight: 48,
        bottomZoneHeight: 68,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    dockCtrl.add(
      const DockStateInfo(
        isDocked: false,
        monitorWidth: 1920,
        floatingWidth: 1180,
        dockedHeight: 48,
        bottomZoneHeight: 68,
      ),
    );
    await tester.pumpAndSettle();

    final retractedStripRect =
        tester.getRect(find.byType(LiquidTaskbarTabStrip));
    expect(retractedStripRect.height, closeTo(58, 0.5));
    expect(retractedStripRect.bottom, closeTo(720 - 10, 0.5));
  });

  testWidgets(
      'LiquidTaskbarTabStrip smoothly animates window enter, exit, and rapid reopen resurrection',
      (WidgetTester tester) async {
    const config = GlassTuningConfig(iconSize: 24.0, iconSpacing: 6.0);
    final activatedHwnds = <int>[];
    late StateSetter setHostState;
    var windows = <AppWindowItem>[
      AppWindowItem(
        hwnd: 101,
        title: 'App One',
        groupKey: 'app:1',
        isActive: true,
        isMinimized: false,
        iconPng: Uint8List(0),
      ),
      AppWindowItem(
        hwnd: 102,
        title: 'App Two',
        groupKey: 'app:2',
        isActive: false,
        isMinimized: false,
        iconPng: Uint8List(0),
      ),
    ];

    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return SizedBox(
                    width: 900,
                    height: 58,
                    child: AdaptiveLiquidGlassLayer(
                      quality: GlassQuality.premium,
                      settings: config.toBarSettings(),
                      child: LiquidTaskbarTabStrip(
                        windows: windows,
                        isDarkGlass: false,
                        tuning: config,
                        onSystemShortcut: (_, _) {},
                        onActivateOrMinimizeWindow: activatedHwnds.add,
                        onLaunchNewInstance: (_) {},
                        onShowWindowContextMenu: (_, _) {},
                        onStartSecondaryTap: (_) {},
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final slot1Key = find.byKey(const ValueKey<String>('slot_app:1'));
    final slot2Key = find.byKey(const ValueKey<String>('slot_app:2'));
    final slot3Key = find.byKey(const ValueKey<String>('slot_app:3'));
    expect(tester.getSize(slot1Key).width, closeTo(48.0, 0.5));
    expect(tester.getSize(slot2Key).width, closeTo(48.0, 0.5));
    expect(slot3Key, findsNothing);

    // 1. Add a 3rd window -> smoothly expands from 0 -> 48px
    setHostState(() {
      windows = [
        ...windows,
        AppWindowItem(
          hwnd: 103,
          title: 'App Three',
          groupKey: 'app:3',
          isActive: false,
          isMinimized: false,
          iconPng: Uint8List(0),
        ),
      ];
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final midEnterW = tester.getSize(slot3Key).width;
    expect(midEnterW, greaterThan(4.0));
    expect(midEnterW, lessThan(47.0));

    await tester.pumpAndSettle();
    expect(tester.getSize(slot3Key).width, closeTo(48.0, 0.5));

    // 2. Close window 2 -> keeps collapsing ghost mid-exit, then removes cleanly
    setHostState(() {
      windows = [windows[0], windows[2]];
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(slot2Key, findsOneWidget);
    final midExitW = tester.getSize(slot2Key).width;
    expect(midExitW, greaterThan(4.0));
    expect(midExitW, lessThan(47.0));

    // Tapping a collapsing ghost must never activate the closed HWND (102)
    await tester.tapAt(tester.getCenter(slot2Key));
    await tester.pump();
    expect(activatedHwnds, isNot(contains(102)));

    await tester.pumpAndSettle();
    expect(slot2Key, findsNothing);

    // 3. Rapid reopen resurrection: close window 3, then re-add mid-exit
    setHostState(() {
      windows = [windows[0]];
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(slot3Key, findsOneWidget);

    setHostState(() {
      windows = [
        windows[0],
        AppWindowItem(
          hwnd: 103,
          title: 'App Three Reborn',
          groupKey: 'app:3',
          isActive: true,
          isMinimized: false,
          iconPng: Uint8List(0),
        ),
      ];
    });
    await tester.pump();
    await tester.pumpAndSettle();
    expect(slot3Key, findsOneWidget);
    expect(tester.getSize(slot3Key).width, closeTo(48.0, 0.5));
  });

  testWidgets(
      'LiquidGlassTaskbarApp prevents clipping for 16, 24, and 38+ windows without colliding with SystemTrayArea',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    List<AppWindowItem> makeApps(int count) => [
          for (var i = 0; i < count; i++)
            AppWindowItem(
              hwnd: 500 + i,
              title: 'Window $i',
              groupKey: 'win:$i',
              isActive: i == count - 1,
              isMinimized: false,
              iconPng: Uint8List(0),
            ),
        ];

    // Stage 1 + 2 inside full TaskbarShellPage: 16 and 24 apps must all stay
    // completely inside the bar and strictly to the left of SystemTrayArea.
    for (final count in [16, 24]) {
      await tester.pumpWidget(
        LiquidGlassTaskbarApp(
          key: ValueKey<int>(count),
          enableNativeBridge: false,
          initialWindows: makeApps(count),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      final stripRect = tester.getRect(find.byType(LiquidTaskbarTabStrip));
      final trayRect = tester.getRect(find.byType(SystemTrayArea));
      final firstSlot =
          tester.getRect(find.byKey(const ValueKey<String>('slot_win:0')));
      final lastSlot =
          tester.getRect(find.byKey(ValueKey<String>('slot_win:${count - 1}')));

      expect(firstSlot.left, greaterThanOrEqualTo(stripRect.left));
      expect(lastSlot.right, lessThanOrEqualTo(trayRect.left + 1.0));
      if (count == 24) {
        // Compressed below 48px yet still comfortably >= 30px
        expect(lastSlot.width, lessThan(48.0));
        expect(lastSlot.width, greaterThanOrEqualTo(30.0));
      }
    }

    // Stage 3 extreme overflow (38 -> 39 apps): wheel scroll + auto-scroll newly
    // opened app #38 into view so it is never clipped off-screen.
    const config = GlassTuningConfig(iconSize: 24.0, iconSpacing: 6.0);
    final activated = <int>[];
    late StateSetter setHostState;
    var many = makeApps(38);

    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        adaptiveQuality: false,
        respectSystemAccessibility: false,
        theme: const GlassThemeData.ios27(brightness: Brightness.light),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return SizedBox(
                    width: 820,
                    height: 58,
                    child: AdaptiveLiquidGlassLayer(
                      quality: GlassQuality.premium,
                      settings: config.toBarSettings(),
                      child: LiquidTaskbarTabStrip(
                        windows: many,
                        isDarkGlass: false,
                        tuning: config,
                        leftSafeInset: 24,
                        rightSafeInset: 196,
                        onSystemShortcut: (_, _) {},
                        onActivateOrMinimizeWindow: activated.add,
                        onLaunchNewInstance: (_) {},
                        onShowWindowContextMenu: (_, _) {},
                        onStartSecondaryTap: (_) {},
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final stripBox = tester.getRect(find.byType(LiquidTaskbarTabStrip));
    final visibleRightBound = stripBox.right - 196.0 + 2.0;

    // Open app #38 at the tail -> auto-scrolls into visible viewport
    setHostState(() {
      many = makeApps(39);
    });
    await tester.pump();
    await tester.pumpAndSettle();

    final newestSlotRect =
        tester.getRect(find.byKey(const ValueKey<String>('slot_win:38')));
    expect(newestSlotRect.right, lessThanOrEqualTo(visibleRightBound));
    expect(newestSlotRect.left, greaterThanOrEqualTo(stripBox.left + 20.0));

    // Tapping the newly opened 39th window activates hwnd 538 cleanly
    await tester.tapAt(newestSlotRect.center);
    await tester.pumpAndSettle();
    expect(activated, contains(538));
  });

  test(
      'DockMorphGeometry Q-elastic overshoot stays inside elastic headroom and avoids abrupt late-stage cliffs',
      () {
    const vw = 2560.0;
    const floatW = 1460.0;
    const floatH = 58.0;
    const floatBottom = 10.0;
    const dockedH = 48.0;
    const maxZoneTop = floatH + floatBottom + DockMorphGeometry.elasticHeadroom;

    // Expand overshoot (rawProgress > 1.0): outer glass shell locks 100% flush
    // to monitor width and exact dockedHeight (zero gap below AND zero upward
    // seam detach above maximized windows), while inner content absorbs the
    // Q-elastic momentum via downward cushion + outward horizontal padding.
    final expandPeak = DockMorphGeometry.resolve(
      rawProgress: 1.045,
      viewportWidth: vw,
      floatingWidth: floatW,
      floatingHeight: floatH,
      floatingBottom: floatBottom,
      floatingRadius: 22.0,
      dockedHeight: dockedH,
    );
    expect(expandPeak.barWidth, closeTo(vw, 0.01));
    expect(expandPeak.barBottom, closeTo(0.0, 0.01));
    expect(expandPeak.barHeight, closeTo(dockedH, 0.001));
    expect(expandPeak.barTopFromBottom, closeTo(dockedH, 0.001));
    expect(expandPeak.contentOffsetY, greaterThan(1.0));
    expect(expandPeak.contentOffsetY, lessThanOrEqualTo(1.9));
    expect(expandPeak.horizontalPadding, lessThan(10.0));
    expect(expandPeak.horizontalPadding, greaterThanOrEqualTo(8.0));

    // Monotonic shellProgressOverride keeps the docked shell sealed even if
    // the spring dips slightly below 1.0 on its second half-cycle.
    final reboundTrough = DockMorphGeometry.resolve(
      rawProgress: 0.996,
      shellProgressOverride: 1.0,
      viewportWidth: vw,
      floatingWidth: floatW,
      floatingHeight: floatH,
      floatingBottom: floatBottom,
      floatingRadius: 22.0,
      dockedHeight: dockedH,
    );
    expect(reboundTrough.barWidth, closeTo(vw, 0.01));
    expect(reboundTrough.barBottom, closeTo(0.0, 0.01));
    expect(reboundTrough.barHeight, closeTo(dockedH, 0.001));
    expect(reboundTrough.topRadius, 0.0);

    // Across the entire expand + overshoot trajectory (including compact
    // capsules whose height < dockedHeight), the bar top never drops below
    // dockedHeight to expose a gap beneath a maximized window, and stays
    // locked exactly to dockedHeight for all rawProgress >= 1.0.
    for (final testFloatH in [floatH, 42.0]) {
      for (var i = 0; i <= 112; i++) {
        final rawP = i / 100.0;
        final g = DockMorphGeometry.resolve(
          rawProgress: rawP,
          viewportWidth: vw,
          floatingWidth: floatW,
          floatingHeight: testFloatH,
          floatingBottom: floatBottom,
          floatingRadius: 22.0,
          dockedHeight: dockedH,
        );
        expect(
          g.barTopFromBottom,
          greaterThanOrEqualTo(dockedH - 0.001),
          reason: 'gap opened at rawProgress=$rawP for floatH=$testFloatH',
        );
        if (rawP >= 1.0) {
          expect(g.barTopFromBottom, closeTo(dockedH, 0.001));
        }
      }
    }

    // Retract overshoot (rawProgress < 0.0): surface-tension width pinch +
    // buoyant lift + height plump, strictly bounded within elastic headroom.
    final retractPeak = DockMorphGeometry.resolve(
      rawProgress: -0.08,
      viewportWidth: vw,
      floatingWidth: floatW,
      floatingHeight: floatH,
      floatingBottom: floatBottom,
      floatingRadius: 22.0,
      dockedHeight: dockedH,
    );
    expect(retractPeak.barWidth, lessThan(floatW - 10.0));
    expect(retractPeak.barBottom, greaterThan(floatBottom + 2.0));
    expect(retractPeak.barHeight, greaterThan(floatH + 1.0));
    expect(retractPeak.barTopFromBottom, lessThanOrEqualTo(maxZoneTop));

    // Continuous vertical center trajectory across p = 0.0 .. 1.0 (no early
    // flatline stall at p = 0.82 or discontinuous jump near p = 0.96).
    double? prevCenterY;
    for (var i = 0; i <= 100; i++) {
      final p = i / 100.0;
      final g = DockMorphGeometry.resolve(
        rawProgress: p,
        viewportWidth: vw,
        floatingWidth: floatW,
        floatingHeight: floatH,
        floatingBottom: floatBottom,
        floatingRadius: 22.0,
        dockedHeight: dockedH,
      );
      if (prevCenterY != null) {
        final step = (prevCenterY - g.barCenterYFromBottom).abs();
        expect(step, lessThan(0.35));
      }
      prevCenterY = g.barCenterYFromBottom;
    }
  });

  testWidgets(
      'SystemTrayArea clock glides smoothly during floating -> docked morph without late-stage downward jump or layout height churn',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dockCtrl = StreamController<DockStateInfo>.broadcast();
    addTearDown(dockCtrl.close);

    await tester.pumpWidget(
      LiquidGlassTaskbarApp(
        enableNativeBridge: false,
        initialDockState: const DockStateInfo(
          isDocked: false,
          monitorWidth: 1920,
          floatingWidth: 1180,
          dockedHeight: 48,
          bottomZoneHeight: 68,
          immediate: true,
        ),
        dockStateStream: dockCtrl.stream,
      ),
    );
    await tester.pumpAndSettle();

    final trayFinder = find.byType(SystemTrayArea);
    final initialRect = tester.getRect(trayFinder);
    final initialHeight = initialRect.height;

    dockCtrl.add(
      const DockStateInfo(
        isDocked: true,
        monitorWidth: 1920,
        floatingWidth: 1180,
        dockedHeight: 48,
        bottomZoneHeight: 68,
      ),
    );
    await tester.pump();

    var prevCenterY = initialRect.center.dy;
    var maxTailStep = 0.0;
    for (var frame = 1; frame <= 55; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final rect = tester.getRect(trayFinder);
      // Fixed layout box: tray height never churns mid-morph.
      expect(rect.height, closeTo(initialHeight, 0.2));
      final dy = (rect.center.dy - prevCenterY).abs();
      // Tail frames (after 320ms) must settle smoothly with zero multi-pixel jump.
      if (frame >= 20 && dy > maxTailStep) {
        maxTailStep = dy;
      }
      prevCenterY = rect.center.dy;
    }
    expect(maxTailStep, lessThan(1.5));

    await tester.pumpAndSettle();
    final finalRect = tester.getRect(trayFinder);
    expect(finalRect.center.dy, closeTo(720 - 24.0, 1.0));
  });

  test(
    'StartMenuData parses independent pinned layout, folders and avatar path',
    () {
      final data = StartMenuData.fromMap(<Object?, Object?>{
        'userName': 'Test User',
        'userAvatarPath':
            r'C:\Users\Public\AccountPictures\S-1-5-21\avatar.jpg',
        'revision': 3,
        'apps': <Object?>[],
        'pinnedLayout': <Object?>[
          <Object?, Object?>{
            'type': 'app',
            'id': 'edge',
            'name': 'Edge',
            'targetPath': r'C:\Edge\msedge.exe',
            'iconSlot': 4,
          },
          <Object?, Object?>{
            'type': 'folder',
            'id': 'folder-1',
            'name': '工具',
            'apps': <Object?>[
              <Object?, Object?>{
                'name': 'Terminal',
                'targetPath': r'C:\wt.exe',
                'iconSlot': 5,
              },
              <Object?, Object?>{
                'name': 'Notepad',
                'shortcutPath': r'C:\Start\Notepad.lnk',
                'iconSlot': 6,
              },
            ],
          },
        ],
      });
      expect(data.userName, 'Test User');
      expect(data.userAvatarPath, contains('AccountPictures'));
      expect(data.pinnedLayout, isNotNull);
      expect(data.pinnedLayout!.length, 2);
      expect(data.pinnedLayout![0], isA<StartPinnedApp>());
      final folder = data.pinnedLayout![1] as StartPinnedFolder;
      expect(folder.name, '工具');
      expect(folder.apps.map((a) => a.name), <String>['Terminal', 'Notepad']);
      // Legacy payload without pinnedLayout stays null (falls back to legacy pins).
      expect(
        StartMenuData.fromMap(const <Object?, Object?>{}).pinnedLayout,
        isNull,
      );
      // Layout JSON round-trip preserves folders + apps.
      final encoded = jsonEncode([
        for (final e in data.pinnedLayout!) e.toJson(),
      ]);
      final decoded = (jsonDecode(encoded) as List<Object?>)
          .cast<Map<Object?, Object?>>()
          .map(StartPinnedEntry.fromMap)
          .toList();
      expect(decoded.length, 2);
      expect((decoded[1] as StartPinnedFolder).apps.length, 2);
    },
  );

  testWidgets(
    'Start Menu pinned layout renders folders, context menu actions, and rename flow',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final updatedLayouts = <List<StartPinnedEntry>>[];
      final unpinned = <StartMenuAppItem>[];
      final located = <StartMenuAppItem>[];
      const appA = StartMenuAppItem(
        name: 'Alpha',
        targetPath: r'C:\Apps\alpha.exe',
        iconSlot: 1,
      );
      const appB = StartMenuAppItem(
        name: 'Beta',
        targetPath: r'C:\Apps\beta.exe',
        iconSlot: 2,
      );
      const appC = StartMenuAppItem(
        name: 'Gamma',
        targetPath: r'C:\Apps\gamma.exe',
        iconSlot: 3,
      );
      final layout = <StartPinnedEntry>[
        const StartPinnedApp(app: appA),
        const StartPinnedFolder(
          folderId: 'f1',
          name: '工具',
          apps: <StartMenuAppItem>[appB, appC],
        ),
      ];

      await tester.pumpWidget(
        LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.dark),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: LiquidStartMenu(
                  isDarkGlass: true,
                  data: StartMenuData(
                    userName: 'Test User',
                    pinnedLayout: layout,
                  ),
                  pinnedWindows: const [],
                  iconAtlasTextureId: 101,
                  iconAtlasCols: 16,
                  iconAtlasRows: 16,
                  startMenuAtlasTextureId: 202,
                  startMenuAtlasCols: 24,
                  startMenuAtlasRows: 24,
                  onLaunchPath: (_) {},
                  onPinApp: (_, _) {},
                  onPinStartApp: (_) {},
                  onUnpinStartApp: unpinned.add,
                  onOpenAppLocation: located.add,
                  onUpdatePinnedLayout: updatedLayouts.add,
                  onPowerAction: (_) {},
                  onDismiss: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('工具'), findsOneWidget);
      expect(find.text('Beta'), findsNothing);

      // Right-click pinned app tile: independent Start Menu / taskbar actions.
      await tester.tapAt(
        tester.getCenter(find.text('Alpha')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('从开始菜单取消固定'), findsOneWidget);
      expect(find.text('打开文件位置'), findsOneWidget);
      // In-panel context menu uses the same LiquidPopupGlassPlate liquid glass
      // as the taskbar / Control Center.
      expect(find.byType(LiquidPopupGlassPlate), findsWidgets);
      await tester.tap(find.text('打开文件位置'));
      await tester.pumpAndSettle();
      expect(located.single.name, 'Alpha');

      await tester.tapAt(
        tester.getCenter(find.text('Alpha')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('从开始菜单取消固定'));
      await tester.pumpAndSettle();
      expect(unpinned.single.name, 'Alpha');

      // Tap folder tile -> folder panel with children and header actions.
      await tester.tap(find.text('工具'));
      await tester.pumpAndSettle();
      expect(find.text('Beta'), findsOneWidget);
      expect(find.text('Gamma'), findsOneWidget);
      expect(find.text('返回'), findsOneWidget);

      // Rename the folder.
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      expect(find.text('重命名文件夹'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, '常用工具');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      final last = updatedLayouts.last;
      expect(last.whereType<StartPinnedFolder>().single.name, '常用工具');

      // Move an app out of the folder -> folder dissolves when one app remains,
      // and the extracted app returns to the grid as a standalone pinned tile.
      await tester.tapAt(
        tester.getCenter(find.text('Gamma')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('移出文件夹'), findsOneWidget);
      await tester.tap(find.text('移出文件夹'));
      await tester.pumpAndSettle();
      // One child left -> the folder auto-dissolves and both apps return to the grid.
      expect(updatedLayouts.last.whereType<StartPinnedFolder>(), isEmpty);
      expect(updatedLayouts.last.length, 3);
      expect(
        updatedLayouts.last.whereType<StartPinnedApp>().map((e) => e.app.name),
        <String>['Alpha', 'Beta', 'Gamma'],
      );
      // The dissolved folder returns straight to the pinned grid.
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('Beta'), findsOneWidget);
      expect(find.text('Gamma'), findsOneWidget);
    },
  );

  testWidgets(
    'Start Menu folder apps can be dragged out into standalone pinned tiles',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final updated = <List<StartPinnedEntry>>[];
      const appA = StartMenuAppItem(
        name: 'Alpha',
        targetPath: r'C:\Apps\alpha.exe',
        iconSlot: 1,
      );
      const appB = StartMenuAppItem(
        name: 'Beta',
        targetPath: r'C:\Apps\beta.exe',
        iconSlot: 2,
      );
      const appC = StartMenuAppItem(
        name: 'Gamma',
        targetPath: r'C:\Apps\gamma.exe',
        iconSlot: 3,
      );
      final layout = <StartPinnedEntry>[
        const StartPinnedApp(app: appA),
        const StartPinnedFolder(
          folderId: 'f1',
          name: '工具',
          apps: <StartMenuAppItem>[appB, appC],
        ),
      ];

      await tester.pumpWidget(
        LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.dark),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: LiquidStartMenu(
                  isDarkGlass: true,
                  data: StartMenuData(userName: 'Dev', pinnedLayout: layout),
                  pinnedWindows: const [],
                  iconAtlasTextureId: 101,
                  iconAtlasCols: 16,
                  iconAtlasRows: 16,
                  startMenuAtlasTextureId: 202,
                  startMenuAtlasCols: 24,
                  startMenuAtlasRows: 24,
                  onLaunchPath: (_) {},
                  onPinApp: (_, _) {},
                  onPinStartApp: (_) {},
                  onUpdatePinnedLayout: updated.add,
                  onPowerAction: (_) {},
                  onDismiss: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Search placeholder is simplified to "搜索".
      final searchField = tester.widget<TextField>(
        find.byKey(const ValueKey('start_menu_search_text_field')),
      );
      expect(searchField.decoration?.hintText, '搜索');

      await tester.tap(find.text('工具'));
      await tester.pumpAndSettle();
      expect(find.text('Beta'), findsOneWidget);
      expect(find.text('Gamma'), findsOneWidget);

      // Releasing while still inside the folder grid keeps the app in the folder.
      final insideStart = tester.getCenter(find.text('Beta'));
      final insideGesture = await tester.startGesture(
        insideStart,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await insideGesture.moveBy(const Offset(30, 10));
      await tester.pump();
      await insideGesture.up();
      await tester.pumpAndSettle();
      expect(updated, isEmpty);
      expect(find.text('Beta'), findsOneWidget);

      // Drag Beta up to the folder header (outside the grid) and release.
      final backCenter = tester.getCenter(find.text('返回'));
      final from = tester.getCenter(find.text('Beta'));
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(0, -24));
      await tester.pump();
      await gesture.moveTo(backCenter);
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text('松手移出'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('start_folder_drag_ghost')),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      expect(updated, isNotEmpty);
      final entries = updated.last;
      // Remaining Gamma flattens out of the dissolved folder, followed by the
      // extracted Beta as an independent pinned app.
      expect(entries.whereType<StartPinnedFolder>(), isEmpty);
      expect(
        entries.whereType<StartPinnedApp>().map((e) => e.app.name),
        <String>['Alpha', 'Gamma', 'Beta'],
      );
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('Gamma'), findsOneWidget);
      expect(find.text('Beta'), findsOneWidget);
    },
  );

  testWidgets(
    'Start Menu pinned tiles drag onto each other to create an Android-style folder',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final updated = <List<StartPinnedEntry>>[];
      const appA = StartMenuAppItem(
        name: 'Alpha',
        targetPath: r'C:\Apps\alpha.exe',
        iconSlot: 1,
      );
      const appB = StartMenuAppItem(
        name: 'Beta',
        targetPath: r'C:\Apps\beta.exe',
        iconSlot: 2,
      );
      final layout = <StartPinnedEntry>[
        const StartPinnedApp(app: appA),
        const StartPinnedApp(app: appB),
      ];

      await tester.pumpWidget(
        LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.dark),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: LiquidStartMenu(
                  isDarkGlass: true,
                  data: StartMenuData(userName: 'Dev', pinnedLayout: layout),
                  pinnedWindows: const [],
                  iconAtlasTextureId: 101,
                  iconAtlasCols: 16,
                  iconAtlasRows: 16,
                  startMenuAtlasTextureId: 202,
                  startMenuAtlasCols: 24,
                  startMenuAtlasRows: 24,
                  onLaunchPath: (_) {},
                  onPinApp: (_, _) {},
                  onPinStartApp: (_) {},
                  onUpdatePinnedLayout: updated.add,
                  onPowerAction: (_) {},
                  onDismiss: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final from = tester.getCenter(find.text('Alpha'));
      final to = tester.getCenter(find.text('Beta'));
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(24, 0));
      await tester.pump();
      await gesture.moveTo(to);
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(updated, isNotEmpty);
      final entries = updated.last;
      expect(entries.length, 1);
      expect(entries.single, isA<StartPinnedFolder>());
      final folder = entries.single as StartPinnedFolder;
      expect(folder.apps.map((a) => a.name).toSet(), <String>{'Alpha', 'Beta'});
      // New folder tile appears in the grid.
      expect(find.text('文件夹'), findsOneWidget);
    },
  );

  testWidgets(
    'Background StartMenuData refresh during active tile drag defers layout overwrite until drag ends',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final updated = <List<StartPinnedEntry>>[];
      const appA = StartMenuAppItem(
        name: 'Alpha',
        targetPath: r'C:\Apps\alpha.exe',
        iconSlot: 1,
      );
      const appB = StartMenuAppItem(
        name: 'Beta',
        targetPath: r'C:\Apps\beta.exe',
        iconSlot: 2,
      );
      const appC = StartMenuAppItem(
        name: 'Gamma',
        targetPath: r'C:\Apps\gamma.exe',
        iconSlot: 3,
      );
      var currentLayout = <StartPinnedEntry>[
        const StartPinnedApp(app: appA),
        const StartPinnedApp(app: appB),
      ];
      late StateSetter setHostState;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return LiquidGlassWidgets.wrap(
              adaptiveQuality: false,
              respectSystemAccessibility: false,
              theme: const GlassThemeData.ios27(brightness: Brightness.dark),
              child: MaterialApp(
                home: Scaffold(
                  body: Center(
                    child: LiquidStartMenu(
                      isDarkGlass: true,
                      data: StartMenuData(
                        userName: 'Dev',
                        pinnedLayout: currentLayout,
                      ),
                      pinnedWindows: const [],
                      iconAtlasTextureId: 101,
                      iconAtlasCols: 16,
                      iconAtlasRows: 16,
                      startMenuAtlasTextureId: 202,
                      startMenuAtlasCols: 24,
                      startMenuAtlasRows: 24,
                      onLaunchPath: (_) {},
                      onPinApp: (_, _) {},
                      onPinStartApp: (_) {},
                      onUpdatePinnedLayout: updated.add,
                      onPowerAction: (_) {},
                      onDismiss: () {},
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      final from = tester.getCenter(find.text('Alpha'));
      final to = tester.getCenter(find.text('Beta'));
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(24, 0));
      await tester.pump();

      // Simulate a background refresh arriving while dragging Alpha.
      setHostState(() {
        currentLayout = const <StartPinnedEntry>[
          StartPinnedApp(app: appC),
          StartPinnedApp(app: appA),
          StartPinnedApp(app: appB),
        ];
      });
      await tester.pump();
      // While dragging, Gamma must not jump in and clobber the active drag indices.
      expect(find.text('Gamma'), findsNothing);

      // Finish dropping Alpha onto Beta -> folder is created cleanly.
      await gesture.moveTo(to);
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(updated, isNotEmpty);
      expect(updated.last.single, isA<StartPinnedFolder>());
    },
  );

  testWidgets(
    'Start Menu footer renders the Windows avatar image and display name',
    (WidgetTester tester) async {
      final dir = Directory.systemTemp.createTempSync('lgt_avatar_test');
      addTearDown(() {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final avatarFile = File('${dir.path}${Platform.pathSeparator}avatar.png');
      avatarFile.writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
        ),
      );

      await tester.pumpWidget(
        LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.light),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: LiquidStartMenu(
                  isDarkGlass: false,
                  data: StartMenuData(
                    userName: 'Test User',
                    userAvatarPath: avatarFile.path,
                  ),
                  pinnedWindows: const [],
                  iconAtlasTextureId: 101,
                  iconAtlasCols: 16,
                  iconAtlasRows: 16,
                  startMenuAtlasTextureId: 202,
                  startMenuAtlasCols: 24,
                  startMenuAtlasRows: 24,
                  onLaunchPath: (_) {},
                  onPinApp: (_, _) {},
                  onPowerAction: (_) {},
                  onDismiss: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Test User'), findsOneWidget);
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.image, isA<FileImage>());
      expect((image.image as FileImage).file.path, avatarFile.path);
    },
  );

  test('PinyinSearch indexes full Pinyin and initials for CJK names', () {
    expect(PinyinSearch.score('微信', 'weixin'), 2);
    expect(PinyinSearch.score('微信', 'wx'), 2);
    expect(PinyinSearch.score('微信', 'wei'), 3);
    expect(PinyinSearch.score('给梨加速器', 'geili'), isNotNull);
    expect(PinyinSearch.score('给梨加速器', 'gljsq'), isNotNull);
    expect(PinyinSearch.score('网易云音乐', 'wyy'), isNotNull);
    // Plain ASCII names are matched via substring search, not Pinyin.
    expect(PinyinSearch.score('Microsoft Edge', 'edge'), isNull);
  });

  testWidgets(
    'Start Menu search matches apps by Pinyin full spelling, initials, IME composing, and hybrid multi-token queries',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const weixin = StartMenuAppItem(
        name: '微信',
        targetPath: r'C:\Apps\WeChat.exe',
        iconSlot: 1,
      );
      const weixin2026 = StartMenuAppItem(
        name: '微信 2026',
        targetPath: r'C:\Apps\WeChat2026.exe',
        iconSlot: 4,
      );
      const geili = StartMenuAppItem(
        name: '给梨加速器',
        targetPath: r'C:\Apps\glacc.exe',
        iconSlot: 2,
      );
      const edge = StartMenuAppItem(
        name: 'Microsoft Edge',
        targetPath: r'C:\Apps\msedge.exe',
        iconSlot: 3,
      );

      await tester.pumpWidget(
        LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.dark),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: LiquidStartMenu(
                  isDarkGlass: true,
                  data: StartMenuData(
                    userName: 'Dev',
                    revision: 1,
                    apps: const <StartMenuAppItem>[
                      weixin,
                      weixin2026,
                      geili,
                      edge,
                    ],
                    recentApps: const <StartMenuAppItem>[],
                  ),
                  pinnedWindows: const [],
                  iconAtlasTextureId: 101,
                  iconAtlasCols: 16,
                  iconAtlasRows: 16,
                  startMenuAtlasTextureId: 202,
                  startMenuAtlasCols: 24,
                  startMenuAtlasRows: 24,
                  onLaunchPath: (_) {},
                  onPinApp: (_, _) {},
                  onPowerAction: (_) {},
                  onDismiss: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final searchField = find.byKey(
        const ValueKey('start_menu_search_text_field'),
      );

      await tester.enterText(searchField, 'weixin');
      await tester.pumpAndSettle();
      expect(find.text('微信'), findsOneWidget);
      expect(find.text('微信 2026'), findsOneWidget);
      expect(find.text('给梨加速器'), findsNothing);
      expect(find.text('Microsoft Edge'), findsNothing);
      expect(find.text('搜索结果 (2)'), findsOneWidget);

      // Hybrid Pinyin + ASCII multi-token query narrows to "微信 2026".
      await tester.enterText(searchField, 'wx 2026');
      await tester.pumpAndSettle();
      expect(find.text('微信 2026'), findsOneWidget);
      expect(find.text('微信'), findsNothing);
      expect(find.text('搜索结果 (1)'), findsOneWidget);

      await tester.enterText(searchField, 'gljsq');
      await tester.pumpAndSettle();
      expect(find.text('给梨加速器'), findsOneWidget);
      expect(find.text('微信'), findsNothing);

      await tester.enterText(searchField, 'wx');
      await tester.pumpAndSettle();
      expect(find.text('微信'), findsOneWidget);
      expect(find.text('给梨加速器'), findsNothing);

      await tester.enterText(searchField, 'edge');
      await tester.pumpAndSettle();
      expect(find.text('Microsoft Edge'), findsOneWidget);
      expect(find.text('微信'), findsNothing);

      // IME composing state (Microsoft Pinyin inserts apostrophes between
      // syllables): search still responds live before the candidate is committed.
      final controller = tester.widget<TextField>(searchField).controller!;
      controller.value = const TextEditingValue(
        text: "gei'li",
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 0, end: 6),
      );
      await tester.pumpAndSettle();
      expect(find.text('给梨加速器'), findsOneWidget);
      expect(find.text('微信'), findsNothing);
    },
  );

  testWidgets(
    'Start Menu size presets drive panel size, grid columns and icon scale',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const appA = StartMenuAppItem(
        name: 'Alpha',
        targetPath: r'C:\Apps\alpha.exe',
        iconSlot: 1,
      );
      const appB = StartMenuAppItem(
        name: 'Beta',
        targetPath: r'C:\Apps\beta.exe',
        iconSlot: 2,
      );

      Future<void> pumpMenu(StartMenuSize size) async {
        await tester.pumpWidget(
          LiquidGlassWidgets.wrap(
            adaptiveQuality: false,
            respectSystemAccessibility: false,
            theme: const GlassThemeData.ios27(brightness: Brightness.dark),
            child: MaterialApp(
              home: Scaffold(
                body: Center(
                  child: LiquidStartMenu(
                    isDarkGlass: true,
                    size: size,
                    data: StartMenuData(
                      userName: 'Dev',
                      pinnedLayout: const <StartPinnedEntry>[
                        StartPinnedApp(app: appA),
                        StartPinnedApp(app: appB),
                      ],
                    ),
                    pinnedWindows: const [],
                    iconAtlasTextureId: -1,
                    iconAtlasCols: 16,
                    iconAtlasRows: 16,
                    startMenuAtlasTextureId: -1,
                    startMenuAtlasCols: 24,
                    startMenuAtlasRows: 24,
                    onLaunchPath: (_) {},
                    onPinApp: (_, _) {},
                    onPowerAction: (_) {},
                    onDismiss: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      int columnsOfGrid() {
        final grid = tester.widget<GridView>(find.byType(GridView).first);
        final delegate =
            grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
        return delegate.crossAxisCount;
      }

      // Default widget size stays the compact 548×496 5-column layout.
      await pumpMenu(StartMenuSize.compact);
      expect(
        tester.getSize(find.byType(LiquidStartMenu)),
        const Size(548, 496),
      );
      expect(columnsOfGrid(), 5);

      await pumpMenu(StartMenuSize.standard);
      expect(
        tester.getSize(find.byType(LiquidStartMenu)),
        const Size(668, 600),
      );
      expect(columnsOfGrid(), 6);

      await pumpMenu(StartMenuSize.large);
      expect(
        tester.getSize(find.byType(LiquidStartMenu)),
        const Size(820, 720),
      );
      expect(columnsOfGrid(), 7);

      await pumpMenu(StartMenuSize.extraLarge);
      expect(
        tester.getSize(find.byType(LiquidStartMenu)),
        const Size(900, 800),
      );
      expect(columnsOfGrid(), 8);

      // Larger presets adapt density and layout instead of merely scaling a
      // single fixed 5-column grid up to fill the bigger panel.
      expect(StartMenuLayoutSpec.of(StartMenuSize.compact).recentColumns, 2);
      expect(StartMenuLayoutSpec.of(StartMenuSize.large).recentColumns, 4);
      expect(StartMenuLayoutSpec.of(StartMenuSize.extraLarge).scale, 1.30);

      // Model defaults to the new larger standard size and persists round-trip.
      expect(const GlassTuningConfig().startMenuSize, StartMenuSize.standard);
      final json = const GlassTuningConfig(startMenuSize: StartMenuSize.large)
          .toJsonString();
      expect(
        GlassTuningConfig.tryParseJson(json).startMenuSize,
        StartMenuSize.large,
      );
      expect(StartMenuSize.fromWire('bogus'), StartMenuSize.standard);
      expect(StartMenuLayoutSpec.of(StartMenuSize.standard).width, 668);
      expect(StartMenuLayoutSpec.of(StartMenuSize.extraLarge).columns, 8);
    },
  );

  testWidgets(
    'LiquidPopupShell entrance springs from a tiny anchor dot, overshoots slightly and settles at full size',
    (WidgetTester tester) async {
      final samples = <({double dy, double sx, double sy, double opacity})>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: LiquidPopupShell(
                motion: LiquidPopupMotion.bouncyPop,
                width: 320,
                height: 180,
                radius: 20,
                isDarkGlass: true,
                glassSettings: const LiquidGlassSettings(),
                onMotionFrame: (dy, sx, sy, opacity) =>
                    samples.add((dy: dy, sx: sx, sy: sy, opacity: opacity)),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 72; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(samples.length, greaterThan(8));
      // prism_ui _RenderPopupMorph unfold: starts as a 0.41 × 40 = 16.4px dot
      // centered on the bottom anchor control, not the old near-full scale.
      expect(samples.first.sx, closeTo(16.4 / 320.0, 0.01));
      expect(samples.first.sy, closeTo(16.4 / 180.0, 0.01));
      expect(samples.first.opacity, closeTo(0.0, 0.01));
      expect(samples.any((s) => s.sx > 0.5), isTrue);
      for (final s in samples) {
        // Legacy motion callback clamps scale to 1 and never translates the
        // bottom-anchored shell vertically (prism_ui's raw spring overshoot is
        // covered by the PrismPopupUnfold frame tests).
        expect(s.sx, lessThanOrEqualTo(1.0 + 1e-6));
        expect(s.sy, lessThanOrEqualTo(1.0 + 1e-6));
        expect(s.dy, 0.0);
      }
      final last = samples.last;
      expect(last.sx, closeTo(1.0, 1e-6));
      expect(last.sy, closeTo(1.0, 1e-6));
      expect(last.dy, closeTo(0.0, 1e-6));
      expect(last.opacity, closeTo(1.0, 1e-6));
    },
  );

  testWidgets(
    'Extra-large Start Menu fills constrained height without side margins and keeps context-menu glass aligned',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final app = StartMenuAppItem(
        id: 'recent-align',
        name: 'Align App',
        shortcutPath: r'C:\Start\Align.lnk',
        targetPath: r'C:\Apps\align.exe',
        groupKey: 'A',
        installedTime: nowSec - 3600,
      );
      const targetW = 900.0;
      const targetH = 778.0;
      const left = (1280.0 - targetW) / 2;
      const top = (900.0 - targetH) / 2;

      await tester.pumpWidget(
        LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.light),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: targetW,
                  height: targetH,
                  child: LiquidPopupTransitionScope(
                    visible: true,
                    backdrop: const BackdropInfo(),
                    popupLeft: left,
                    popupTop: top,
                    child: LiquidStartMenu(
                      isDarkGlass: false,
                      size: StartMenuSize.extraLarge,
                      targetWidth: targetW,
                      targetHeight: targetH,
                      tuning: const GlassTuningConfig(),
                      data: StartMenuData(
                        userName: 'Dev',
                        revision: 1,
                        apps: const [],
                        recentApps: [app],
                      ),
                      pinnedWindows: const [],
                      iconAtlasTextureId: -1,
                      iconAtlasCols: 16,
                      iconAtlasRows: 16,
                      onLaunchPath: (_) {},
                      onPinApp: (_, _) {},
                      onPowerAction: (_) {},
                      onDismiss: () {},
                      onPinStartApp: (_) {},
                      onPinToTaskbar: (_) {},
                      onOpenAppLocation: (_) {},
                      onHideRecentApp: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // No FittedBox shrinking the whole panel: the root panel layout keeps the
      // full 900-px overlay width even when height is constrained.
      expect(find.byType(FittedBox), findsNothing);

      await tester.tap(find.text('Align App'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      final plateFinder = find.byType(LiquidPopupGlassPlate);
      expect(plateFinder, findsNWidgets(2));
      final plateWidget = tester.widget<LiquidPopupGlassPlate>(
        plateFinder.last,
      );
      final plateTopLeft = tester.getTopLeft(plateFinder.last);
      // The nested menu glass plate samples the captured backdrop with screen
      // coordinates, so its popupLeft/popupTop must match its actual on-screen
      // position 1:1 (the old FittedBox path broke this and clipped the glass).
      expect(plateWidget.popupLeft, isNotNull);
      expect(plateWidget.popupTop, isNotNull);
      expect(plateWidget.popupLeft!, closeTo(plateTopLeft.dx, 1.0));
      expect(plateWidget.popupTop!, closeTo(plateTopLeft.dy, 1.0));
      expect(plateWidget.height, greaterThan(180.0));
    },
  );

  testWidgets(
    'Large Start Menu uses a 4-column Recent grid with up to 8 items',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final recents = <StartMenuAppItem>[
        for (var i = 0; i < 8; i++)
          StartMenuAppItem(
            id: 'recent-$i',
            name: 'Recent $i',
            shortcutPath: 'C:\\Start\\Recent$i.lnk',
            targetPath: 'C:\\Apps\\recent$i.exe',
            groupKey: 'R',
            installedTime: nowSec - i * 600,
          ),
      ];

      await tester.pumpWidget(
        LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.dark),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: LiquidStartMenu(
                  isDarkGlass: true,
                  size: StartMenuSize.extraLarge,
                  data: StartMenuData(
                    userName: 'Dev',
                    revision: 1,
                    apps: const [],
                    recentApps: recents,
                  ),
                  pinnedWindows: const [],
                  iconAtlasTextureId: -1,
                  iconAtlasCols: 16,
                  iconAtlasRows: 16,
                  onLaunchPath: (_) {},
                  onPinApp: (_, _) {},
                  onPowerAction: (_) {},
                  onDismiss: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('最近安装'), findsOneWidget);
      expect(find.text('Recent 0'), findsOneWidget);
      expect(find.text('Recent 7'), findsOneWidget);
      final firstRowY = tester.getCenter(find.text('Recent 0')).dy;
      for (var i = 1; i < 4; i++) {
        expect(
          (tester.getCenter(find.text('Recent $i')).dy - firstRowY).abs(),
          lessThan(1.0),
        );
      }
      expect(
        tester.getCenter(find.text('Recent 4')).dy,
        greaterThan(firstRowY + 10),
      );
    },
  );

  test('Show-desktop toggle persists in GlassTuningConfig', () {
    expect(const GlassTuningConfig().showDesktopButton, isTrue);
    final json = const GlassTuningConfig(showDesktopButton: false)
        .toJsonString();
    expect(GlassTuningConfig.tryParseJson(json).showDesktopButton, isFalse);
  });

  test('Popup jelly animation toggle persists and defaults on', () {
    expect(const GlassTuningConfig().enablePopupJellyAnimation, isTrue);
    final json = const GlassTuningConfig(enablePopupJellyAnimation: false)
        .toJsonString();
    expect(
      GlassTuningConfig.tryParseJson(json).enablePopupJellyAnimation,
      isFalse,
    );
    expect(
      const GlassTuningConfig()
          .copyWith(enablePopupJellyAnimation: false)
          .enablePopupJellyAnimation,
      isFalse,
    );
  });

  testWidgets(
    'Start Menu unfolds from the Start icon while taskbar right-click menus open above the dock with the Start Menu radius',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const LiquidGlassTaskbarApp(
          enableNativeBridge: false,
          initialWindows: <AppWindowItem>[],
        ),
      );
      await tester.pump(const Duration(milliseconds: 20));

      final startSlot = find.byKey(const ValueKey<String>('slot___start__'));
      expect(startSlot, findsOneWidget);
      final startCenter = tester.getCenter(startSlot);

      await tester.tapAt(startCenter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(LiquidStartMenu), findsOneWidget);
      final startPanelRect = tester.getRect(find.byType(LiquidStartMenu));
      final startScope = tester.widget<LiquidPopupTransitionScope>(
        find.ancestor(
          of: find.byType(LiquidStartMenu),
          matching: find.byType(LiquidPopupTransitionScope),
        ),
      );
      expect(startScope.anchorPoint, isNotNull);
      expect(
        startScope.anchorPoint!.dx,
        closeTo(startCenter.dx - startPanelRect.left, 1.0),
      );
      expect(
        startScope.anchorPoint!.dy,
        closeTo(startCenter.dy - startPanelRect.top, 1.0),
      );
      // Origin is the Start icon below the panel instead of the panel center.
      expect(startScope.anchorPoint!.dy, greaterThan(startPanelRect.height));
      final startRadius = tester
          .widget<LiquidPopupShell>(
            find.descendant(
              of: find.byType(LiquidStartMenu),
              matching: find.byType(LiquidPopupShell),
            ),
          )
          .radius;
      // FlClash / prism_ui PopupMenu card radius: 16 + 8 = 24.
      expect(startRadius, closeTo(24.0, 0.01));
      // Start Menu starts as the Start button's liquid selection box and
      // unfolds toward the upper-right (not a dot with giant corner overshoot).
      expect(startScope.anchorWidth, greaterThan(40.0));
      expect(startScope.anchorHeight, greaterThan(40.0));
      expect(startScope.liquidSelection, isTrue);
      expect(startScope.anchorRadius, closeTo(18.0, 0.01));
      // Start Menu content stays pinned (no zoom/fold-in from the anchor dot).
      expect(startScope.scaleContent, isFalse);

      // Close Start Menu.
      await tester.tapAt(startCenter);
      await tester.pump(const Duration(milliseconds: 260));

      // Right-click the clock at an off-center pointer position.
      final clockCenter = tester.getCenter(
        find.descendant(
          of: find.byType(SystemTrayArea),
          matching: find.byType(Column),
        ),
      );
      final clickPoint = clockCenter + const Offset(9, -4);
      await tester.tapAt(clickPoint, buttons: kSecondaryMouseButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(LiquidTaskbarContextMenu), findsOneWidget);
      final menuRect = tester.getRect(find.byType(LiquidTaskbarContextMenu));
      final menuScope = tester.widget<LiquidPopupTransitionScope>(
        find.ancestor(
          of: find.byType(LiquidTaskbarContextMenu),
          matching: find.byType(LiquidPopupTransitionScope),
        ),
      );
      // Taskbar context menus open from above the dock (not from a cursor point
      // inside the taskbar), keeping the morph animation clear of the dock.
      expect(menuScope.anchorPoint, isNull);
      expect(menuScope.anchorWidth, 40.0);
      expect(menuScope.anchorHeight, 40.0);
      expect(menuScope.scaleContent, isTrue);
      // The settled panel (and its morph box) sits above the taskbar strip.
      final stripTop = tester.getRect(find.byType(LiquidTaskbarTabStrip)).top;
      expect(menuRect.bottom, lessThanOrEqualTo(stripTop));
      final menuShell = tester.widget<LiquidPopupShell>(
        find.descendant(
          of: find.byType(LiquidTaskbarContextMenu),
          matching: find.byType(LiquidPopupShell),
        ),
      );
      expect(menuShell.radius, closeTo(startRadius, 0.01));
    },
  );

  testWidgets('Recently installed apps can be hidden from their context menu', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final recentA = StartMenuAppItem(
      id: 'recent-a',
      name: 'Recent Alpha',
      shortcutPath: r'C:\Start\RecentAlpha.lnk',
      targetPath: r'C:\Apps\alpha.exe',
      groupKey: 'R',
      installedTime: nowSec - 3600,
    );
    final recentB = StartMenuAppItem(
      id: 'recent-b',
      name: 'Recent Beta',
      shortcutPath: r'C:\Start\RecentBeta.lnk',
      targetPath: r'C:\Apps\beta.exe',
      groupKey: 'R',
      installedTime: nowSec - 7200,
    );
    final hidden = <String>{};

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setLocal) => LiquidGlassWidgets.wrap(
          adaptiveQuality: false,
          respectSystemAccessibility: false,
          theme: const GlassThemeData.ios27(brightness: Brightness.dark),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: LiquidStartMenu(
                  isDarkGlass: true,
                  size: StartMenuSize.standard,
                  data: StartMenuData(
                    userName: 'Dev',
                    revision: 1,
                    apps: const [],
                    recentApps: [recentA, recentB],
                  ),
                  pinnedWindows: const [],
                  iconAtlasTextureId: -1,
                  iconAtlasCols: 16,
                  iconAtlasRows: 16,
                  onLaunchPath: (_) {},
                  onPinApp: (_, _) {},
                  onPowerAction: (_) {},
                  onDismiss: () {},
                  hiddenRecentAppIds: hidden,
                  onHideRecentApp: (app) =>
                      setLocal(() => hidden.add(app.effectiveId)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('最近安装'), findsOneWidget);
    expect(find.text('Recent Alpha'), findsOneWidget);
    expect(find.text('Recent Beta'), findsOneWidget);

    await tester.tap(find.text('Recent Alpha'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text('隐藏'), findsOneWidget);
    await tester.tap(find.text('隐藏'));
    await tester.pumpAndSettle();
    expect(hidden, contains('recent-a'));
    expect(find.text('Recent Alpha'), findsNothing);
    expect(find.text('Recent Beta'), findsOneWidget);

    await tester.tap(find.text('Recent Beta'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐藏'));
    await tester.pumpAndSettle();
    expect(find.text('最近安装'), findsNothing);
  });
}
