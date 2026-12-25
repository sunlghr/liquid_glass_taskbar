#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <sddl.h>
#include <windows.h>

#include <algorithm>
#include <cstdio>
#include <exception>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "installer_backend.h"
#include "process_elevation.h"
#include "taskbar_shell.h"
#include "utils.h"

namespace {

constexpr wchar_t kMainInstanceMutexName[] =
    L"Local\\LiquidGlassTaskbar_MainInstance";

struct MutexAcquireResult {
  HANDLE handle = nullptr;
  bool already_running = false;
};

// Creates or opens the single-instance mutex with an explicit DACL + Medium
// integrity label so Medium-IL and High-IL instances can always see each other
// cleanly without ERROR_ACCESS_DENIED bypassing the guard.
MutexAcquireResult TryAcquireMainInstanceMutex() {
  MutexAcquireResult res;
  PSECURITY_DESCRIPTOR sd = nullptr;
  SECURITY_ATTRIBUTES sa{};
  SECURITY_ATTRIBUTES* sa_ptr = nullptr;
  if (ConvertStringSecurityDescriptorToSecurityDescriptorW(
          L"D:(A;;GA;;;AU)S:(ML;;NW;;;ME)", SDDL_REVISION_1, &sd, nullptr)) {
    sa.nLength = sizeof(sa);
    sa.lpSecurityDescriptor = sd;
    sa.bInheritHandle = FALSE;
    sa_ptr = &sa;
  }

  SetLastError(ERROR_SUCCESS);
  HANDLE h = CreateMutexW(sa_ptr, FALSE, kMainInstanceMutexName);
  DWORD err = GetLastError();
  if (sd) {
    LocalFree(sd);
  }

  if (!h) {
    if (err == ERROR_ACCESS_DENIED) {
      res.already_running = true;
    }
    return res;
  }
  if (err == ERROR_ALREADY_EXISTS) {
    CloseHandle(h);
    res.already_running = true;
    return res;
  }

  res.handle = h;
  return res;
}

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

  TaskbarShell::InstallCrashHandlers();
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
  const bool replace_running =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--replace-running") != command_line_arguments.end();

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
    if (replace_running) {
      const ULONGLONG start_ms = GetTickCount64();
      const ULONGLONG deadline = start_ms + 12000;
      const ULONGLONG fallback_quit_at = start_ms + 4000;
      ULONGLONG last_send_ms = 0;

      HWND old_hwnd = FindWindowW(nullptr, TaskbarShell::kTaskbarWindowTitle);
      DWORD old_pid = 0;
      HANDLE old_proc = nullptr;
      if (old_hwnd) {
        GetWindowThreadProcessId(old_hwnd, &old_pid);
        if (old_pid != 0 && old_pid != GetCurrentProcessId()) {
          old_proc = OpenProcess(SYNCHRONIZE, FALSE, old_pid);
        }
      }
      {
        char buf[160] = {};
        std::snprintf(buf, sizeof(buf),
                      "--replace-running start: oldHwnd=%p oldPid=%lu",
                      old_hwnd, old_pid);
        process_elevation::LogRelaunchEvent(buf);
      }

      while (true) {
        auto attempt = TryAcquireMainInstanceMutex();
        if (attempt.handle) {
          single_instance_mutex = attempt.handle;
          char buf[160] = {};
          std::snprintf(buf, sizeof(buf),
                        "--replace-running acquired mutex in %llu ms",
                        static_cast<unsigned long long>(GetTickCount64() -
                                                        start_ms));
          process_elevation::LogRelaunchEvent(buf);
          break;
        }
        if (!attempt.already_running) {
          process_elevation::LogRelaunchEvent(
              "--replace-running mutex not already_running; continuing");
          break;
        }

        const ULONGLONG now = GetTickCount64();
        if (now >= deadline) {
          process_elevation::LogRelaunchEvent(
              "--replace-running timed out waiting for mutex (12000 ms); exiting");
          if (old_proc) {
            CloseHandle(old_proc);
          }
          ::CoUninitialize();
          return EXIT_SUCCESS;
        }

        if (last_send_ms == 0 || (now - last_send_ms) >= 250) {
          HWND cur_hwnd =
              FindWindowW(nullptr, TaskbarShell::kTaskbarWindowTitle);
          if (cur_hwnd && IsWindow(cur_hwnd)) {
            const char* cmd =
                (now >= fallback_quit_at) ? "quit" : "quit_replace";
            process_elevation::SendCopyDataToWindow(
                TaskbarShell::kTaskbarWindowTitle,
                TaskbarShell::kCopyDataCommand, cmd);
          }
          last_send_ms = now;
        }

        if (old_proc) {
          if (WaitForSingleObject(old_proc, 50) == WAIT_OBJECT_0) {
            CloseHandle(old_proc);
            old_proc = nullptr;
          }
        } else {
          Sleep(50);
        }
      }
      if (old_proc) {
        CloseHandle(old_proc);
      }
    } else {
      auto attempt = TryAcquireMainInstanceMutex();
      if (attempt.already_running) {
        ::CoUninitialize();
        return EXIT_SUCCESS;
      }
      single_instance_mutex = attempt.handle;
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
      try {
        ::DispatchMessage(&msg);
      } catch (const std::exception& e) {
        process_elevation::LogRelaunchEvent(
            std::string("Caught std::exception in chrome DispatchMessage: ") +
            e.what());
      }
    }
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  MONITORINFO primary_mi{};
  primary_mi.cbSize = sizeof(primary_mi);
  RECT mon_rect = work_area;
  if (primary && GetMonitorInfoW(primary, &primary_mi)) {
    mon_rect = primary_mi.rcMonitor;
  }
  const int mon_w_logical =
      std::max(680, static_cast<int>((mon_rect.right - mon_rect.left) / dpr));
  const int mon_h_logical =
      std::max(400, static_cast<int>((mon_rect.bottom - mon_rect.top) / dpr));
  const int init_w = mon_w_logical;
  const int init_h = (58 + 10) + TaskbarShell::kMenuHeadroomLogical;
  const int init_x = static_cast<int>(mon_rect.left / dpr);
  const int init_y =
      static_cast<int>(mon_rect.top / dpr) + std::max(0, mon_h_logical - init_h);

  FlutterWindow window(project, AppWindowMode::kTaskbar);
  window.SetFramelessOverlay(true);
  Win32Window::Point origin(static_cast<unsigned int>(init_x),
                            static_cast<unsigned int>(init_y));
  Win32Window::Size size(static_cast<unsigned int>(init_w),
                         static_cast<unsigned int>(init_h));
  if (!window.Create(TaskbarShell::kTaskbarWindowTitle, origin, size)) {
    TaskbarShell::RestoreNativeTaskbar(true);
    if (single_instance_mutex) {
      CloseHandle(single_instance_mutex);
    }
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    try {
      ::DispatchMessage(&msg);
    } catch (const std::exception& e) {
      process_elevation::LogRelaunchEvent(
          std::string("Caught std::exception in DispatchMessage: ") + e.what());
    }
  }

  if (!TaskbarShell::ShouldSuppressRestoreOnExit()) {
    TaskbarShell::RestoreNativeTaskbar(true);
  }
  if (single_instance_mutex) {
    CloseHandle(single_instance_mutex);
  }
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
