# Liquid Glass Taskbar（液态玻璃任务栏）

<div align="center">

**基于 Flutter + Windows 原生 Win32 / Shader 构建的液态玻璃风格 Windows 桌面任务栏。**

[![Platform: Windows](https://img.shields.io/badge/Windows-10%2F11%20x64-0078D4.svg)](#环境要求)
[![Flutter](https://img.shields.io/badge/Flutter-Windows-02569B.svg)](#从源码构建)

</div>

---

## 核心特性

### 1. 实时液态玻璃渲染与光学调节
- 基于 `liquid_glass_widgets` 与自定义 GLSL Fragment Shaders（`shaders/popup_liquid_glass.frag`、`shaders/taskbar_indicator_lens.frag`）实现折射、磨砂、色散与高光边缘效果。
- 内置 4 套光学预设：
  - **iOS 27**（默认）
  - **Crystal**（通透水晶）
  - **Frosted**（柔雾磨砂）
  - **Obsidian**（暗色黑曜石）
- 支持实时调节模糊、磨砂与不透明度、厚度、折射率、色散、光照强度、饱和度、染色透明度及深/浅玻璃外观。

### 2. 胶囊任务栏与透镜果冻交互
- 可自定义胶囊宽度（含自动宽度）、高度、圆角半径、底部边距、图标大小与间距、弹窗缩放。
- 图标悬停放大与透镜捏合效应（`hoverMagnification` / `lensPinchStrength`）、**2D 果冻物理弹性动画**（`enableJellyPhysics`），以及基于 `prism_ui` 的统一弹窗展开果冻动效（`enablePopupJellyAnimation`，24px 连续超椭圆圆角）。
- 开始菜单与 Everything 搜索栏采用从任务栏选框向右上展开的液态展开动效，同时在打开开始菜单或悬停多窗口预览时自动停驻任务栏透镜指示器。
- 支持锁定任务栏防误拖（`lockTaskbar`）、任务栏右侧「显示桌面」按钮开关（`showDesktopButton`）、应用窗口分组、多实例子窗口预览（`liquid_window_preview.dart`）、悬停提示（`taskbar_tooltip.cpp`）与固定应用管理。

### 3. 全套液态玻璃桌面弹窗与系统集成
- **开始菜单**（`liquid_start_menu.dart`）：
  - 显示当前 Windows 真实账户显示名与系统账户头像。
  - 独立于任务栏的开始菜单固定布局（`start_pinned_apps.json`），支持拖拽排序、拖拽合并创建 Android 风格应用文件夹、文件夹重命名、拖出/右键移出并自动解散。
  - 内置 `lpinyin` 离线中文拼音搜索（全拼、首字母、混合多词与输入法实时匹配），支持隐藏「最近安装」应用并持久化至 `config.json`。
  - 提供 4 档开始菜单尺寸预设（紧凑 / 标准 / 大 / 特大，默认标准）及动态面板高度适配，并在设置页提供独立配置分区。
  - 快捷方式图标提取去除原生小箭头角标并保留 `.lnk` 自定义图标索引。
- **Everything 全盘搜索框**（`liquid_everything_search.dart`、`everything_search.cpp`）：零外置 DLL 直连 Everything IPC2，支持任务栏搜索图标与 `Win+S` 全局呼出、分类筛选、排序切换及本地应用混排
- **控制中心**（`liquid_control_center.dart`）
- **音量弹窗与音频输出设备切换**（`liquid_volume_popup.dart`）
- **系统托盘与溢出面板代理**（`system_tray_area.dart`、`liquid_tray_overflow.dart`、`tray_proxy.cpp`）
- **Win+X 快捷菜单与右键菜单**（`liquid_winx_menu.dart`、`liquid_context_menu.dart`）
- 支持隐藏原生任务栏（`hideNativeTaskbar`）、对齐系统浮窗（`alignSystemFlyouts`）、从截图采集排除（`excludeFromCapture`），以及通过全局快捷键联动 Clash Verge Rev 代理模式切换。

### 4. 独立设置面板与自解压安装器
- 内置独立液态玻璃设置界面（`lib/settings/liquid_glass_settings_app.dart`）。
- `installer/` 目录提供基于 C++ 的自解压安装器打包源码（`sfx_bootstrapper.cpp`、`pack_installer.cpp`）与安装界面（`lib/installer/liquid_glass_installer_app.dart`）。

---

## 环境要求

- **操作系统**：Windows 10 / 11（`x64`）
- **开发环境**（从源码构建）：
  - Flutter SDK（Dart SDK `^3.14.0`，见 [pubspec.yaml](pubspec.yaml)）
  - Visual Studio（含「使用 C++ 的桌面开发」工作负载）

---

## 从源码构建与运行

```powershell
# 获取依赖
flutter pub get

# 运行静态检查与测试
flutter analyze
flutter test

# 构建 Windows Release 版本
flutter build windows --release

# 启动已构建的 Release 程序
.\run_taskbar.ps1
```

---

## 目录结构

```text
lib/
  main.dart                             程序入口
  models/taskbar_models.dart            窗口、托盘、控制中心与光学参数模型
  motion/                               prism_ui 弹窗展开与弹簧动效封装
  services/native_bridge.dart           Dart ↔ Windows 原生桥接通信
  utils/pinyin_search.dart              离线中文拼音匹配工具
  widgets/                              任务栏、透镜指示器、开始菜单、控制中心、托盘与弹窗组件
  settings/                             液态玻璃设置中心界面
  installer/                            安装向导界面
shaders/
  popup_liquid_glass.frag               弹窗液态玻璃着色器
  taskbar_indicator_lens.frag           任务栏指示器透镜着色器
windows/runner/
  desktop_capture.*                     桌面背景采集
  everything_search.*                   Everything IPC2 后台全盘搜索与搜索图标图集
  taskbar_shell.*                       任务栏壳与窗口枚举管理
  shell_panels.*                        系统面板协同与对齐
  tray_proxy.*                          系统托盘代理
  taskbar_tooltip.*                     原生悬停提示
  installer_backend.*                   安装/卸载后端逻辑
installer/                              自解压安装器（SFX）打包工具与引导源码
assets/                                 图片与图标资源
```

---

## 仓库说明

- 编译产物（`/build/`、`/dist/`）与本地开发缓存已在 [.gitignore](.gitignore) 中忽略。
- 控制中心代理模式切换仅通过全局快捷键触发 Clash Verge Rev（默认自动读取其 `verge.yaml` 快捷键配置，亦可在设置页自定义录制），不依赖外部控制 HTTP 接口或明文密钥。
