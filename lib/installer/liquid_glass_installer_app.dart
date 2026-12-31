import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';
import '../motion/prism_motion.dart';
import '../widgets/liquid_taskbar_tab_strip.dart';
import '../widgets/system_tray_area.dart';

enum _InstallerStage {
  ready,
  running,
  done,
  error,
}

/// Native-bridged Liquid Glass Windows x64 Installer & Uninstaller UI.
///
/// Features:
/// - Authentic Liquid Glass frosted cards, superellipse borders, and live
///   animated aurora backdrop matching Liquid Glass Bar.
/// - Embedded compiled interactive Liquid Glass taskbar preview where users can
///   hover icons, feel jelly lens motion, and switch Dark/Light glass live.
/// - Bottom-right Gemini AI mascot ("氖猫猫" / 模型娘) with interactive speech
///   bubble and clear attribution stating the project was crafted by Gemini AI.
class LiquidGlassInstallerApp extends StatefulWidget {
  const LiquidGlassInstallerApp({
    this.isUninstallMode = false,
    this.enableNativeBridge = true,
    super.key,
  });

  final bool isUninstallMode;
  final bool enableNativeBridge;

  @override
  State<LiquidGlassInstallerApp> createState() =>
      _LiquidGlassInstallerAppState();
}

class _LiquidGlassInstallerAppState extends State<LiquidGlassInstallerApp>
    with TickerProviderStateMixin {
  static const MethodChannel _channel =
      MethodChannel('liquid_glass_taskbar/installer');

  late final AnimationController _ambientCtrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 16),
  )..repeat();

  late final AnimationController _mascotBounceCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
  );

  bool _isDarkGlass = true;
  _InstallerStage _stage = _InstallerStage.ready;

  // Installer context & options
  String _version = '1.0.0';
  String _installDir = r'C:\Users\User\AppData\Local\Programs\LiquidGlassBar';
  String _existingInstallDir = '';
  double _estimatedSizeMB = 31.0;
  bool _createDesktopShortcut = true;
  bool _createStartMenuShortcut = true;
  bool _enableAutoStart = true;
  bool _removeConfigOnUninstall = false;

  // Progress & result state
  double _progress = 0.0;
  String _progressStage = '准备就绪';
  String _progressDetail = '点击下方按钮开始部署液态玻璃任务栏';
  String _errorMessage = '';

  // Interactive compiled taskbar preview state
  int _activeDemoHwnd = 2001;
  String _previewToast = '悬停下方任务栏，体验实时编译的液态玻璃果冻透镜';
  Timer? _toastResetTimer;
  bool _mascotHovered = false;

  List<AppWindowItem> get _demoWindows => [
        AppWindowItem(
          hwnd: 2001,
          title: '文件资源管理器',
          appName: '文件资源管理器',
          exePath: r'C:\Windows\explorer.exe',
          iconSlot: -1,
          iconPng: Uint8List(0),
          isActive: _activeDemoHwnd == 2001,
          isMinimized: false,
          isRunning: true,
          isPinned: true,
        ),
        AppWindowItem(
          hwnd: 2002,
          title: 'Microsoft Edge',
          appName: 'Edge',
          exePath: r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
          iconSlot: -1,
          iconPng: Uint8List(0),
          isActive: _activeDemoHwnd == 2002,
          isMinimized: false,
          isRunning: true,
          isPinned: true,
        ),
        AppWindowItem(
          hwnd: 2003,
          title: 'Visual Studio Code',
          appName: 'VS Code',
          exePath: r'C:\Program Files\Microsoft VS Code\Code.exe',
          iconSlot: -1,
          iconPng: Uint8List(0),
          isActive: _activeDemoHwnd == 2003,
          isMinimized: false,
          isRunning: true,
          isPinned: true,
        ),
        AppWindowItem(
          hwnd: 2004,
          title: 'Windows 终端',
          appName: '终端',
          exePath: r'C:\Windows\System32\wt.exe',
          iconSlot: -1,
          iconPng: Uint8List(0),
          isActive: _activeDemoHwnd == 2004,
          isMinimized: false,
          isRunning: true,
          isPinned: true,
        ),
      ];

  @override
  void initState() {
    super.initState();
    if (widget.enableNativeBridge) {
      _channel.setMethodCallHandler(_handleNativeCall);
      unawaited(_loadContext());
    }
  }

  @override
  void didUpdateWidget(covariant LiquidGlassInstallerApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isUninstallMode != widget.isUninstallMode) {
      _stage = _InstallerStage.ready;
      _progress = 0.0;
      _errorMessage = '';
    }
  }

  @override
  void dispose() {
    _toastResetTimer?.cancel();
    if (widget.enableNativeBridge) {
      _channel.setMethodCallHandler(null);
    }
    _ambientCtrl.dispose();
    _mascotBounceCtrl.dispose();
    super.dispose();
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onInstallProgress' && call.arguments is Map) {
      final map = call.arguments as Map<dynamic, dynamic>;
      if (!mounted) return;
      setState(() {
        _progress = (map['progress'] as num?)?.toDouble().clamp(0.0, 1.0) ??
            _progress;
        _progressStage = (map['stage'] as String?) ?? _progressStage;
        _progressDetail = (map['detail'] as String?) ?? _progressDetail;
      });
    }
  }

  Future<void> _loadContext() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('getInstallerContext');
      if (!mounted || raw is! Map) return;
      setState(() {
        _version = (raw['version'] as String?) ?? _version;
        final defDir = (raw['defaultInstallDir'] as String?) ?? '';
        if (defDir.isNotEmpty) _installDir = defDir;
        _existingInstallDir = (raw['existingInstallDir'] as String?) ?? '';
        _estimatedSizeMB =
            (raw['estimatedSizeMB'] as num?)?.toDouble() ?? _estimatedSizeMB;
      });
    } catch (_) {
      // Fallback defaults stay active in standalone preview/tests.
    }
  }

  Future<void> _browseInstallDir() async {
    if (!widget.enableNativeBridge || _stage == _InstallerStage.running) return;
    try {
      final chosen = await _channel.invokeMethod<String>(
        'browseInstallDir',
        {'initialDir': _installDir},
      );
      if (mounted && chosen != null && chosen.trim().isNotEmpty) {
        setState(() => _installDir = chosen.trim());
      }
    } catch (_) {}
  }

  Future<void> _startInstall() async {
    if (_stage == _InstallerStage.running) return;
    setState(() {
      _stage = _InstallerStage.running;
      _progress = 0.04;
      _progressStage = '正在准备安装环境';
      _progressDetail = '初始化 Liquid Glass Bar 安装流...';
      _errorMessage = '';
    });

    if (!widget.enableNativeBridge) {
      await Future<void>.delayed(const Duration(milliseconds: 220));
      if (!mounted) return;
      setState(() {
        _progress = 1.0;
        _progressStage = '安装完成';
        _progressDetail = 'Liquid Glass Bar 已准备就绪';
        _stage = _InstallerStage.done;
      });
      return;
    }

    try {
      final res = await _channel.invokeMethod<dynamic>('runInstall', {
        'installDir': _installDir,
        'createDesktopShortcut': _createDesktopShortcut,
        'createStartMenuShortcut': _createStartMenuShortcut,
        'enableAutoStart': _enableAutoStart,
      });
      if (!mounted) return;
      final ok = res is Map && res['ok'] == true;
      if (ok) {
        setState(() {
          _progress = 1.0;
          _progressStage = '安装完成';
          _progressDetail = 'Liquid Glass Bar 已成功安装至 $_installDir';
          _stage = _InstallerStage.done;
        });
      } else {
        final err = (res is Map ? res['error'] as String? : null) ?? '安装失败';
        setState(() {
          _errorMessage = err;
          _stage = _InstallerStage.error;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = '安装过程出现异常：$e';
        _stage = _InstallerStage.error;
      });
    }
  }

  Future<void> _startUninstall() async {
    if (_stage == _InstallerStage.running) return;
    setState(() {
      _stage = _InstallerStage.running;
      _progress = 0.08;
      _progressStage = '正在安全卸载';
      _progressDetail = '准备恢复原生 Windows 任务栏...';
      _errorMessage = '';
    });

    if (!widget.enableNativeBridge) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!mounted) return;
      setState(() {
        _progress = 1.0;
        _stage = _InstallerStage.done;
      });
      return;
    }

    try {
      final res = await _channel.invokeMethod<dynamic>('runUninstall', {
        'installDir': _installDir,
        'removeConfig': _removeConfigOnUninstall,
      });
      if (!mounted) return;
      final ok = res is Map && res['ok'] == true;
      setState(() {
        if (ok) {
          _progress = 1.0;
          _stage = _InstallerStage.done;
        } else {
          _errorMessage =
              (res is Map ? res['error'] as String? : null) ?? '卸载失败';
          _stage = _InstallerStage.error;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = '卸载过程出现异常：$e';
        _stage = _InstallerStage.error;
      });
    }
  }

  Future<void> _launchAndExit() async {
    if (widget.enableNativeBridge) {
      try {
        await _channel.invokeMethod<bool>('launchInstalledApp', {
          'installDir': _installDir,
          'extraArgs': '',
        });
      } catch (_) {}
      await _closeWindow();
    }
  }

  Future<void> _closeWindow() async {
    if (!widget.enableNativeBridge) return;
    try {
      await _channel.invokeMethod<void>('closeWindow');
    } catch (_) {}
  }

  Future<void> _minimizeWindow() async {
    if (!widget.enableNativeBridge) return;
    try {
      await _channel.invokeMethod<void>('minimizeWindow');
    } catch (_) {}
  }

  Future<void> _startWindowDrag() async {
    if (!widget.enableNativeBridge) return;
    try {
      await _channel.invokeMethod<void>('startWindowDrag');
    } catch (_) {}
  }

  void _toggleGlassMode() {
    setState(() => _isDarkGlass = !_isDarkGlass);
    if (widget.enableNativeBridge) {
      unawaited(
        _channel.invokeMethod<void>(
          'setWindowDarkMode',
          {'isDark': _isDarkGlass},
        ),
      );
    }
  }

  void _showPreviewToast(String message) {
    _toastResetTimer?.cancel();
    setState(() => _previewToast = message);
    _toastResetTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() {
        _previewToast = '悬停下方任务栏，体验实时编译的液态玻璃果冻透镜';
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = _isDarkGlass;
    final fg = isDark ? Colors.white : const Color(0xFF0F172A);
    final subFg = isDark
        ? Colors.white.withValues(alpha: 0.72)
        : const Color(0xFF0F172A).withValues(alpha: 0.68);
    final accent = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0A84FF);
    final brightness = isDark ? Brightness.dark : Brightness.light;

    return LiquidGlassWidgets.wrap(
      adaptiveQuality: false,
      respectSystemAccessibility: false,
      theme: GlassThemeData.ios27(brightness: brightness),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        title: widget.isUninstallMode
            ? '卸载 Liquid Glass Bar'
            : 'Liquid Glass Bar 安装程序',
        themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
        theme: ThemeData(
          brightness: Brightness.light,
          fontFamily: 'Microsoft YaHei UI',
          fontFamilyFallback: const [
            'Segoe UI Variable',
            'Segoe UI',
            'Microsoft YaHei',
          ],
          scaffoldBackgroundColor: Colors.transparent,
        ),
        darkTheme: ThemeData(
          brightness: Brightness.dark,
          fontFamily: 'Microsoft YaHei UI',
          fontFamilyFallback: const [
            'Segoe UI Variable',
            'Segoe UI',
            'Microsoft YaHei',
          ],
          scaffoldBackgroundColor: Colors.transparent,
        ),
        home: Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            fit: StackFit.expand,
            children: [
              // Animated Liquid Glass Aurora Mesh Background
              AnimatedBuilder(
                animation: _ambientCtrl,
                builder: (context, _) => CustomPaint(
                  painter: _AuroraGlassBackdropPainter(
                    phase: _ambientCtrl.value * math.pi * 2.0,
                    isDark: isDark,
                  ),
                ),
              ),

              // Main content layout
              Column(
                children: [
                  _buildTitleBar(isDark: isDark, fg: fg, subFg: subFg),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(26, 8, 26, 22),
                      child: widget.isUninstallMode
                          ? _buildUninstallBody(
                              isDark: isDark,
                              fg: fg,
                              subFg: subFg,
                              accent: accent,
                            )
                          : _buildInstallBody(
                              isDark: isDark,
                              fg: fg,
                              subFg: subFg,
                              accent: accent,
                            ),
                    ),
                  ),
                ],
              ),

              // Subtle bottom-right Gemini AI corner Easter egg & attribution
              Positioned(
                right: 10,
                bottom: 0,
                child: _buildNeonNekoCorner(
                  isDark: isDark,
                  fg: fg,
                  subFg: subFg,
                  accent: accent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTitleBar({
    required bool isDark,
    required Color fg,
    required Color subFg,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => _startWindowDrag(),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Row(
          children: [
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF38BDF8), Color(0xFF6366F1)],
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF38BDF8).withValues(alpha: 0.35),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: const Icon(
                Icons.auto_awesome_rounded,
                size: 14,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 10),
            Text(
              'Liquid Glass Bar',
              style: TextStyle(
                color: fg,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
              decoration: BoxDecoration(
                color: (isDark ? Colors.white : const Color(0xFF0F172A))
                    .withValues(alpha: isDark ? 0.12 : 0.08),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: Colors.white.withValues(alpha: isDark ? 0.16 : 0.55),
                  width: 0.7,
                ),
              ),
              child: Text(
                widget.isUninstallMode
                    ? '安全卸载向导'
                    : 'Windows x64 · v$_version',
                style: TextStyle(
                  color: subFg,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const Spacer(),
            // Live Dark / Light Liquid Glass preview switch
            _GlassChromeButton(
              isDark: isDark,
              tooltip: isDark ? '切换为浅色液态玻璃' : '切换为深色液态玻璃',
              onTap: _toggleGlassMode,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isDark
                        ? Icons.light_mode_rounded
                        : Icons.dark_mode_rounded,
                    size: 14,
                    color: fg,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    isDark ? '深色玻璃' : '浅色玻璃',
                    style: TextStyle(
                      color: fg,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _GlassChromeButton(
              isDark: isDark,
              tooltip: '最小化',
              onTap: _minimizeWindow,
              child: Icon(Icons.remove_rounded, size: 15, color: fg),
            ),
            const SizedBox(width: 6),
            _GlassChromeButton(
              isDark: isDark,
              tooltip: '关闭',
              destructive: true,
              onTap: _closeWindow,
              child: Icon(Icons.close_rounded, size: 15, color: fg),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInstallBody({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Hero title + subtitle
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '液态玻璃任务栏',
                    style: TextStyle(
                      color: fg,
                      fontSize: 25,
                      fontWeight: FontWeight.w800,
                      height: 1.15,
                      letterSpacing: 0.3,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '为 Windows 11 打造 iOS 27 / macOS 风格实时折射悬浮任务栏，零闪烁原生交互',
                    style: TextStyle(
                      color: subFg,
                      fontSize: 12.5,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Live Compiled Liquid Glass Taskbar Interactive Preview Stage
        _buildLiveTaskbarPreviewStage(
          isDark: isDark,
          fg: fg,
          subFg: subFg,
          accent: accent,
        ),
        const SizedBox(height: 14),

        // Dynamic Installation Control Card (Ready / Installing / Done / Error)
        Expanded(
          child: _FrostedGlassCard(
            isDark: isDark,
            radius: 22,
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            child: switch (_stage) {
              _InstallerStage.ready => _buildReadyControls(
                  isDark: isDark,
                  fg: fg,
                  subFg: subFg,
                  accent: accent,
                ),
              _InstallerStage.running => _buildProgressControls(
                  isDark: isDark,
                  fg: fg,
                  subFg: subFg,
                  accent: accent,
                ),
              _InstallerStage.done => _buildDoneControls(
                  isDark: isDark,
                  fg: fg,
                  subFg: subFg,
                  accent: accent,
                ),
              _InstallerStage.error => _buildErrorControls(
                  isDark: isDark,
                  fg: fg,
                  subFg: subFg,
                  accent: accent,
                ),
            },
          ),
        ),
      ],
    );
  }

  Widget _buildLiveTaskbarPreviewStage({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    final previewTuning = GlassTuningConfig(
      isDarkGlass: isDark,
      capsuleHeight: 50,
      cornerRadius: 21,
      iconSize: 23,
      iconSpacing: 20,
      hoverMagnification: 1.16,
      enableJellyPhysics: true,
    );

    return ClipPath(
      clipper: ShapeBorderClipper(
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(22),
        ),
      ),
      child: Container(
        height: 162,
        decoration: ShapeDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? const [
                    Color(0xFF0E1B3A),
                    Color(0xFF1E1B4B),
                    Color(0xFF0F2F4C),
                  ]
                : const [
                    Color(0xFF7DD3FC),
                    Color(0xFFA5B4FC),
                    Color(0xFFFBCFE8),
                  ],
          ),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(
              color: Colors.white.withValues(alpha: isDark ? 0.22 : 0.65),
              width: 0.9,
            ),
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Decorative translucent refraction orbs behind the preview capsule
            Positioned(
              left: 36,
              top: 24,
              child: Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFF38BDF8).withValues(alpha: 0.65),
                      const Color(0xFF38BDF8).withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              right: 82,
              top: 10,
              child: Container(
                width: 112,
                height: 112,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFFA855F7).withValues(alpha: 0.58),
                      const Color(0xFFA855F7).withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 220,
              bottom: -24,
              child: Container(
                width: 150,
                height: 100,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFFF472B6).withValues(alpha: 0.45),
                      const Color(0xFFF472B6).withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),

            // Top badge + interactive status line
            Positioned(
              left: 14,
              right: 14,
              top: 12,
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black
                          .withValues(alpha: isDark ? 0.34 : 0.14),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.28),
                        width: 0.7,
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.blur_on_rounded,
                          size: 13,
                          color: Color(0xFF7DD3FC),
                        ),
                        SizedBox(width: 5),
                        Text(
                          '实时编译效果预览',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 10.8,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _previewToast,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.90),
                        fontSize: 11.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Live Interactive Compiled Liquid Glass Floating Taskbar Capsule!
            Positioned(
              left: 20,
              right: 20,
              bottom: 14,
              height: 52,
              child: ClipPath(
                clipper: ShapeBorderClipper(
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(21),
                  ),
                ),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                  child: Container(
                    decoration: ShapeDecoration(
                      color: isDark
                          ? const Color(0xFF141926).withValues(alpha: 0.44)
                          : Colors.white.withValues(alpha: 0.48),
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(21),
                        side: BorderSide(
                          color: Colors.white
                              .withValues(alpha: isDark ? 0.26 : 0.78),
                          width: 1.0,
                        ),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        const SizedBox(width: 16),
                        Expanded(
                          child: AdaptiveLiquidGlassLayer(
                            settings: previewTuning.toBarSettings(),
                            quality: GlassQuality.standard,
                            clipExpansion: EdgeInsets.zero,
                            child: LiquidTaskbarTabStrip(
                              windows: _demoWindows,
                              isDarkGlass: isDark,
                              tuning: previewTuning,
                              iconAtlasTextureId: -1,
                              iconAtlasCols: 0,
                              iconAtlasRows: 0,
                              onSystemShortcut: (action, _) {
                                _showPreviewToast(
                                  action == 'start'
                                      ? '已触发液态玻璃开始菜单（安装后自动接管 Win 键）'
                                      : '已触发极速本地应用搜索',
                                );
                              },
                              onActivateOrMinimizeWindow: (hwnd) {
                                final match = _demoWindows
                                    .where((w) => w.hwnd == hwnd)
                                    .firstOrNull;
                                setState(() => _activeDemoHwnd = hwnd);
                                if (match != null) {
                                  _showPreviewToast('已切换窗口焦点：${match.title}');
                                }
                              },
                              onLaunchNewInstance: (_) {},
                              onShowWindowContextMenu: (_, _) {},
                              onStartSecondaryTap: (_) {
                                _showPreviewToast('右键开始按钮将呼出液态玻璃 Win+X 快捷菜单');
                              },
                            ),
                          ),
                        ),
                        SystemTrayArea(
                          status: const SystemStatus(
                            volume: 0.76,
                            muted: false,
                            networkConnected: true,
                            networkType: 'wifi',
                          ),
                          now: DateTime(2026, 11, 27, 19, 0),
                          isDarkGlass: isDark,
                          onOpenTrayOverflow: (_) =>
                              _showPreviewToast('已接入 Windows 原生系统托盘溢出区'),
                          onOpenQuickSettings: (_) =>
                              _showPreviewToast('点击右下角托盘呼出液态玻璃控制中心'),
                          onOpenNotifications: (_) =>
                              _showPreviewToast('支持原生通知中心与日历快捷呼出'),
                          onVolumeScroll: (_, _) =>
                              _showPreviewToast('在音量图标上滚动滚轮可弹出液态玻璃音量条'),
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

  Widget _buildReadyControls({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    final isUpgrade = _existingInstallDir.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.folder_open_rounded, size: 15, color: accent),
            const SizedBox(width: 7),
            Text(
              '安装目录',
              style: TextStyle(
                color: fg,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (isUpgrade) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '检测到已安装 · 自动平滑升级',
                  style: TextStyle(
                    color: accent,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            const Spacer(),
            Text(
              '所需空间约 ${_estimatedSizeMB.toStringAsFixed(1)} MB',
              style: TextStyle(color: subFg, fontSize: 11.2),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: (isDark ? Colors.black : Colors.white)
                      .withValues(alpha: isDark ? 0.26 : 0.62),
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: isDark ? 0.15 : 0.72),
                    width: 0.8,
                  ),
                ),
                child: Text(
                  _installDir,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            _SecondaryGlassButton(
              isDark: isDark,
              fg: fg,
              label: '更改目录',
              onTap: _browseInstallDir,
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Compact toggle checkboxes
        Wrap(
          spacing: 14,
          runSpacing: 8,
          children: [
            _GlassOptionCheck(
              isDark: isDark,
              fg: fg,
              accent: accent,
              label: '创建桌面快捷方式',
              value: _createDesktopShortcut,
              onChanged: (v) => setState(() => _createDesktopShortcut = v),
            ),
            _GlassOptionCheck(
              isDark: isDark,
              fg: fg,
              accent: accent,
              label: '添加到开始菜单',
              value: _createStartMenuShortcut,
              onChanged: (v) => setState(() => _createStartMenuShortcut = v),
            ),
            _GlassOptionCheck(
              isDark: isDark,
              fg: fg,
              accent: accent,
              label: '开机自动启动',
              value: _enableAutoStart,
              onChanged: (v) => setState(() => _enableAutoStart = v),
            ),
          ],
        ),

        const Spacer(),

        // Primary Install Action Row (leaves clean space at bottom-right for corner Easter egg)
        Padding(
          padding: const EdgeInsets.only(right: 218),
          child: Row(
            children: [
              Expanded(
                child: _PrimaryGlassButton(
                  label: isUpgrade
                      ? '立即更新 Liquid Glass Bar'
                      : '一键安装 Liquid Glass Bar',
                  icon: Icons.download_done_rounded,
                  onTap: _startInstall,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildProgressControls({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    final pct = (_progress * 100).round().clamp(0, 100);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: accent,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _progressStage,
                style: TextStyle(
                  color: fg,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Text(
              '$pct%',
              style: TextStyle(
                color: accent,
                fontSize: 15,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: Container(
            height: 10,
            color: (isDark ? Colors.white : const Color(0xFF0F172A))
                .withValues(alpha: isDark ? 0.14 : 0.10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: AnimatedFractionallySizedBox(
                duration: const Duration(milliseconds: 180),
                curve: PrismMotion.decelerate,
                widthFactor: _progress.clamp(0.03, 1.0),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    gradient: const LinearGradient(
                      colors: [Color(0xFF38BDF8), Color(0xFF6366F1)],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF38BDF8).withValues(alpha: 0.45),
                        blurRadius: 8,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          _progressDetail,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: subFg, fontSize: 12),
        ),
      ],
    );
  }

  Widget _buildDoneControls({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF22C55E).withValues(alpha: 0.18),
                border: Border.all(
                  color: const Color(0xFF22C55E).withValues(alpha: 0.55),
                ),
              ),
              child: const Icon(
                Icons.check_rounded,
                size: 20,
                color: Color(0xFF22C55E),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Liquid Glass Bar 安装完成！',
                    style: TextStyle(
                      color: fg,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '安装位置：$_installDir',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: subFg, fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: (isDark ? Colors.white : const Color(0xFF0F172A))
                .withValues(alpha: isDark ? 0.06 : 0.05),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            '小提示：右键任务栏空白处选择「Liquid Glass设置」可自由切换外观预设、折射强度与自启策略。',
            style: TextStyle(color: subFg, fontSize: 11.5, height: 1.4),
          ),
        ),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.only(right: 218),
          child: Row(
            children: [
              Expanded(
                child: _PrimaryGlassButton(
                  label: '立即启动 Liquid Glass Bar',
                  icon: Icons.rocket_launch_rounded,
                  onTap: _launchAndExit,
                ),
              ),
              const SizedBox(width: 10),
              _SecondaryGlassButton(
                isDark: isDark,
                fg: fg,
                label: '完成并退出',
                onTap: _closeWindow,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildErrorControls({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              Icons.error_outline_rounded,
              color: Color(0xFFFF453A),
              size: 22,
            ),
            const SizedBox(width: 8),
            Text(
              '安装未完成',
              style: TextStyle(
                color: fg,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          _errorMessage,
          style: TextStyle(color: subFg, fontSize: 12.2, height: 1.4),
        ),
        const Spacer(),
        Row(
          children: [
            Expanded(
              child: _PrimaryGlassButton(
                label: '返回修改目录重试',
                icon: Icons.refresh_rounded,
                onTap: () => setState(() => _stage = _InstallerStage.ready),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildUninstallBody({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    return _FrostedGlassCard(
      isDark: isDark,
      radius: 22,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '卸载 Liquid Glass Bar',
            style: TextStyle(
              color: fg,
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '卸载过程会自动退出液态玻璃任务栏，并完好恢复 Windows 11 原生任务栏。',
            style: TextStyle(color: subFg, fontSize: 12.5, height: 1.4),
          ),
          const SizedBox(height: 18),
          if (_stage == _InstallerStage.ready) ...[
            _GlassOptionCheck(
              isDark: isDark,
              fg: fg,
              accent: accent,
              label: '同时删除用户外观配置（%LOCALAPPDATA%\\LiquidGlassTaskbar）',
              value: _removeConfigOnUninstall,
              onChanged: (v) => setState(() => _removeConfigOnUninstall = v),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(right: 204),
              child: Row(
                children: [
                  Expanded(
                    child: _PrimaryGlassButton(
                      label: '安全卸载并恢复原版任务栏',
                      icon: Icons.delete_sweep_rounded,
                      destructive: true,
                      onTap: _startUninstall,
                    ),
                  ),
                  const SizedBox(width: 10),
                  _SecondaryGlassButton(
                    isDark: isDark,
                    fg: fg,
                    label: '取消',
                    onTap: _closeWindow,
                  ),
                ],
              ),
            ),
          ] else if (_stage == _InstallerStage.running) ...[
            Expanded(
              child: _buildProgressControls(
                isDark: isDark,
                fg: fg,
                subFg: subFg,
                accent: accent,
              ),
            ),
          ] else if (_stage == _InstallerStage.done) ...[
            const SizedBox(height: 12),
            Text(
              '已成功卸载 Liquid Glass Bar 并恢复原生 Windows 任务栏。',
              style: TextStyle(
                color: fg,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(right: 204),
              child: _PrimaryGlassButton(
                label: '关闭窗口',
                icon: Icons.check_rounded,
                onTap: _closeWindow,
              ),
            ),
          ] else ...[
            Text(
              _errorMessage,
              style: const TextStyle(color: Color(0xFFFF453A)),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(right: 204),
              child: _SecondaryGlassButton(
                isDark: isDark,
                fg: fg,
                label: '关闭',
                onTap: _closeWindow,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Compact bottom-right Gemini AI corner mark & peeking Easter egg.
  Widget _buildNeonNekoCorner({
    required bool isDark,
    required Color fg,
    required Color subFg,
    required Color accent,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12, right: 6),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF151C2F).withValues(alpha: 0.62)
                      : Colors.white.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: isDark ? 0.18 : 0.75),
                    width: 0.75,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 11.5,
                      color: accent,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Made by Gemini AI',
                      style: TextStyle(
                        color: subFg,
                        fontSize: 10.6,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Tooltip(
          message: '由 Gemini AI（氖猫猫）制作',
          preferBelow: false,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _mascotHovered = true),
            onExit: (_) => setState(() => _mascotHovered = false),
            child: GestureDetector(
              onTap: () => _mascotBounceCtrl.forward(from: 0.0),
              child: AnimatedBuilder(
                animation: _mascotBounceCtrl,
                builder: (context, child) {
                  final t = _mascotBounceCtrl.value;
                  final bounceDy = -math.sin(t * math.pi) * 8.0;
                  final hoverDy = _mascotHovered ? -3.0 : 0.0;
                  return Transform.translate(
                    offset: Offset(0, bounceDy + hoverDy),
                    child: child,
                  );
                },
                child: Image.asset(
                  'assets/images/neon_neko_mascot.png',
                  height: 88,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.high,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _FrostedGlassCard extends StatelessWidget {
  const _FrostedGlassCard({
    required this.isDark,
    required this.radius,
    required this.padding,
    required this.child,
  });

  final bool isDark;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipPath(
      clipper: ShapeBorderClipper(
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          padding: padding,
          decoration: ShapeDecoration(
            color: isDark
                ? const Color(0xFF111827).withValues(alpha: 0.56)
                : Colors.white.withValues(alpha: 0.64),
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(radius),
              side: BorderSide(
                color: Colors.white.withValues(alpha: isDark ? 0.18 : 0.78),
                width: 0.9,
              ),
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _GlassChromeButton extends StatefulWidget {
  const _GlassChromeButton({
    required this.isDark,
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.destructive = false,
  });

  final bool isDark;
  final String tooltip;
  final VoidCallback onTap;
  final Widget child;
  final bool destructive;

  @override
  State<_GlassChromeButton> createState() => _GlassChromeButtonState();
}

class _GlassChromeButtonState extends State<_GlassChromeButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = _hovered
        ? (widget.destructive
            ? const Color(0xFFFF453A).withValues(alpha: 0.80)
            : (widget.isDark ? Colors.white : const Color(0xFF0F172A))
                .withValues(alpha: widget.isDark ? 0.18 : 0.10))
        : (widget.isDark ? Colors.white : Colors.white)
            .withValues(alpha: widget.isDark ? 0.08 : 0.45);

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: Colors.white
                    .withValues(alpha: widget.isDark ? 0.16 : 0.65),
                width: 0.7,
              ),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _PrimaryGlassButton extends StatefulWidget {
  const _PrimaryGlassButton({
    required this.label,
    required this.icon,
    required this.onTap,
    this.destructive = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool destructive;

  @override
  State<_PrimaryGlassButton> createState() => _PrimaryGlassButtonState();
}

class _PrimaryGlassButtonState extends State<_PrimaryGlassButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = widget.destructive
        ? const [Color(0xFFEF4444), Color(0xFFDC2626)]
        : const [Color(0xFF0EA5E9), Color(0xFF4F46E5)];

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: 44,
          decoration: ShapeDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors,
            ),
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: Colors.white.withValues(alpha: _hovered ? 0.55 : 0.30),
                width: 0.9,
              ),
            ),
            shadows: [
              BoxShadow(
                color: colors.first.withValues(alpha: _hovered ? 0.45 : 0.28),
                blurRadius: _hovered ? 18 : 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(widget.icon, size: 18, color: Colors.white),
              const SizedBox(width: 8),
              Text(
                widget.label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13.8,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SecondaryGlassButton extends StatefulWidget {
  const _SecondaryGlassButton({
    required this.isDark,
    required this.fg,
    required this.label,
    required this.onTap,
  });

  final bool isDark;
  final Color fg;
  final String label;
  final VoidCallback onTap;

  @override
  State<_SecondaryGlassButton> createState() => _SecondaryGlassButtonState();
}

class _SecondaryGlassButtonState extends State<_SecondaryGlassButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: (widget.isDark ? Colors.white : const Color(0xFF0F172A))
                .withValues(
              alpha: _hovered
                  ? (widget.isDark ? 0.18 : 0.12)
                  : (widget.isDark ? 0.10 : 0.06),
            ),
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(11),
              side: BorderSide(
                color: Colors.white
                    .withValues(alpha: widget.isDark ? 0.18 : 0.65),
                width: 0.8,
              ),
            ),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              color: widget.fg,
              fontSize: 12.2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _GlassOptionCheck extends StatelessWidget {
  const _GlassOptionCheck({
    required this.isDark,
    required this.fg,
    required this.accent,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final bool isDark;
  final Color fg;
  final Color accent;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => onChanged(!value),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 17,
              height: 17,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: value
                    ? accent
                    : (isDark ? Colors.white : const Color(0xFF0F172A))
                        .withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(5.5),
                border: Border.all(
                  color: value
                      ? accent
                      : Colors.white.withValues(alpha: isDark ? 0.25 : 0.65),
                  width: 0.9,
                ),
              ),
              child: value
                  ? const Icon(
                      Icons.check_rounded,
                      size: 12.5,
                      color: Colors.white,
                    )
                  : null,
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  color: fg,
                  fontSize: 12.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AuroraGlassBackdropPainter extends CustomPainter {
  _AuroraGlassBackdropPainter({
    required this.phase,
    required this.isDark,
  });

  final double phase;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final bgGrad = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: isDark
          ? const [Color(0xFF070B18), Color(0xFF0F172A), Color(0xFF14112E)]
          : const [Color(0xFFE0F2FE), Color(0xFFEEF2FF), Color(0xFFFCE7F3)],
    );
    canvas.drawRect(rect, Paint()..shader = bgGrad.createShader(rect));

    void drawOrb(Offset center, double radius, Color color) {
      final orbRect = Rect.fromCircle(center: center, radius: radius);
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [color, color.withValues(alpha: 0.0)],
        ).createShader(orbRect);
      canvas.drawCircle(center, radius, paint);
    }

    drawOrb(
      Offset(
        size.width * (0.18 + 0.04 * math.sin(phase)),
        size.height * (0.20 + 0.04 * math.cos(phase)),
      ),
      size.width * 0.42,
      const Color(0xFF0EA5E9).withValues(alpha: isDark ? 0.24 : 0.30),
    );
    drawOrb(
      Offset(
        size.width * (0.82 + 0.03 * math.cos(phase * 0.8)),
        size.height * (0.28 + 0.05 * math.sin(phase * 0.8)),
      ),
      size.width * 0.38,
      const Color(0xFF8B5CF6).withValues(alpha: isDark ? 0.22 : 0.26),
    );
    drawOrb(
      Offset(
        size.width * (0.62 + 0.04 * math.sin(phase * 1.1)),
        size.height * (0.86 + 0.03 * math.cos(phase * 1.1)),
      ),
      size.width * 0.36,
      const Color(0xFFEC4899).withValues(alpha: isDark ? 0.16 : 0.20),
    );
  }

  @override
  bool shouldRepaint(covariant _AuroraGlassBackdropPainter oldDelegate) {
    return oldDelegate.phase != phase || oldDelegate.isDark != isDark;
  }
}
