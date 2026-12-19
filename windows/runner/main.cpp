#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "installer_backend.h"
#include "taskbar_shell.h"
#include "utils.h"

namespace {

std::wstring Utf8ArgToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

std::wstring FindArgValue(const std::vector<std::string>& args,
                          const std::string& flag) {
  const std::string prefix = flag + "=";
  for (size_t i = 0; i < args.size(); ++i) {
    if (args[i] == flag && i + 1 < args.size()) {
      return Utf8ArgToWide(args[i + 1]);
    }
    if (args[i].rfind(prefix, 0) == 0) {
      return Utf8ArgToWide(args[i].substr(prefix.size()));
    }
  }
  return {};
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance,
                      _In_opt_ HINSTANCE prev,
                      _In_ wchar_t* command_line,
                      _In_ int show_command) {
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  const bool is_settings_mode =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--settings") != command_line_arguments.end();
  const bool is_installer_mode =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--installer") != command_line_arguments.end();
  const bool is_uninstall_mode =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--uninstall") != command_line_arguments.end();

  AppWindowMode mode = AppWindowMode::kTaskbar;
  if (is_uninstall_mode) {
    mode = AppWindowMode::kUninstall;
  } else if (is_installer_mode) {
    mode = AppWindowMode::kInstaller;
  } else if (is_settings_mode) {
    mode = AppWindowMode::kSettings;
  }

  InstallerLaunchConfig installer_cfg;
  installer_cfg.is_installer_mode = (mode == AppWindowMode::kInstaller);
  installer_cfg.is_uninstall_mode = (mode == AppWindowMode::kUninstall);
  installer_cfg.payload_dir =
      FindArgValue(command_line_arguments, "--payload-dir");
  installer_cfg.setup_exe_path =
      FindArgValue(command_line_arguments, "--setup-exe");

  HANDLE single_instance_mutex = nullptr;
  if (mode == AppWindowMode::kSettings) {
    if (HWND existing =
            FindWindowW(nullptr, TaskbarShell::kSettingsWindowTitle)) {
      ShowWindow(existing, SW_RESTORE);
      SetForegroundWindow(existing);
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  } else if (mode == AppWindowMode::kInstaller ||
             mode == AppWindowMode::kUninstall) {
    const wchar_t* title = (mode == AppWindowMode::kUninstall)
                               ? InstallerBackend::kUninstallWindowTitle
                               : InstallerBackend::kInstallerWindowTitle;
    if (HWND existing = FindWindowW(nullptr, title)) {
      ShowWindow(existing, SW_RESTORE);
      SetForegroundWindow(existing);
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  } else {
    single_instance_mutex =
        CreateMutexW(nullptr, FALSE, L"Local\\LiquidGlassTaskbar_MainInstance");
    if (single_instance_mutex && GetLastError() == ERROR_ALREADY_EXISTS) {
      CloseHandle(single_instance_mutex);
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  }

  flutter::DartProject project(L"data");
  // Enable Impeller for the main Liquid Glass Bar overlay (real-time glass
  // refraction & frost shaders). Keep Settings Studio and Installer on Windows
  // Skia for instant startup with zero ANGLE shader compilation stalls.
  if (mode == AppWindowMode::kTaskbar) {
    project.set_impeller_switch(flutter::ImpellerSwitch::Enabled);
  }
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  RECT work_area{};
  SystemParametersInfoW(SPI_GETWORKAREA, 0, &work_area, 0);
  HMONITOR primary = MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  UINT dpi = FlutterDesktopGetDpiForMonitor(primary);
  double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;

  int work_w_logical =
      static_cast<int>((work_area.right - work_area.left) / dpr);
  int work_h_logical =
      static_cast<int>((work_area.bottom - work_area.top) / dpr);

  if (mode != AppWindowMode::kTaskbar) {
    int win_w = 920;
    int win_h = 660;
    const wchar_t* win_title = TaskbarShell::kSettingsWindowTitle;
    if (mode == AppWindowMode::kSettings) {
      win_w = std::min(920, std::max(760, work_w_logical - 80));
      win_h = std::min(660, std::max(540, work_h_logical - 80));
      win_title = TaskbarShell::kSettingsWindowTitle;
    } else if (mode == AppWindowMode::kInstaller) {
      win_w = std::min(960, std::max(840, work_w_logical - 80));
      win_h = std::min(640, std::max(560, work_h_logical - 80));
      win_title = InstallerBackend::kInstallerWindowTitle;
    } else if (mode == AppWindowMode::kUninstall) {
      win_w = std::min(680, std::max(560, work_w_logical - 120));
      win_h = std::min(460, std::max(400, work_h_logical - 120));
      win_title = InstallerBackend::kUninstallWindowTitle;
    }

    int win_x = static_cast<int>(work_area.left / dpr) +
                std::max(0, (work_w_logical - win_w) / 2);
    int win_y = static_cast<int>(work_area.top / dpr) +
                std::max(0, (work_h_logical - win_h) / 2);

    FlutterWindow window(project, mode, installer_cfg);
    window.SetFramelessOverlay(false);
    Win32Window::Point origin(static_cast<unsigned int>(win_x),
                              static_cast<unsigned int>(win_y));
    Win32Window::Size size(static_cast<unsigned int>(win_w),
                           static_cast<unsigned int>(win_h));
    if (!window.Create(win_title, origin, size)) {
      ::CoUninitialize();
      return EXIT_FAILURE;
    }
    window.SetQuitOnClose(true);

    ::MSG msg;
    while (::GetMessage(&msg, nullptr, 0, 0)) {
      ::TranslateMessage(&msg);
      ::DispatchMessage(&msg);
    }
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  int init_w = std::clamp(work_w_logical - 160, 860, 1460);
  int init_h = 58 + TaskbarShell::kMenuHeadroomLogical;
  int init_x = static_cast<int>(work_area.left / dpr) +
               std::max(0, (work_w_logical - init_w) / 2);
  int init_y = static_cast<int>(work_area.top / dpr) +
               std::max(0, work_h_logical - init_h - 10);

  FlutterWindow window(project, AppWindowMode::kTaskbar);
  window.SetFramelessOverlay(true);
  Win32Window::Point origin(static_cast<unsigned int>(init_x),
                            static_cast<unsigned int>(init_y));
  Win32Window::Size size(static_cast<unsigned int>(init_w),
                         static_cast<unsigned int>(init_h));
  if (!window.Create(TaskbarShell::kTaskbarWindowTitle, origin, size)) {
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  TaskbarShell::RestoreNativeTaskbar(true);
  if (single_instance_mutex) {
    CloseHandle(single_instance_mutex);
  }
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
