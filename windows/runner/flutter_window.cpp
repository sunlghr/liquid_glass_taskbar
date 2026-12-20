#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <flutter_plugin_registrar.h>

#include <optional>
#include <string>
#include <thread>
#include <utility>

#include "flutter/generated_plugin_registrant.h"
#include "json_value.h"
#include "shell_panels.h"

namespace {

std::wstring Utf8ToWideLocal(const std::string& utf8) {
  if (utf8.empty()) return {};
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

std::string WideToUtf8Local(const std::wstring& wide) {
  if (wide.empty()) return {};
  int len = WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                static_cast<int>(wide.size()), nullptr, 0,
                                nullptr, nullptr);
  if (len <= 0) return {};
  std::string out(static_cast<size_t>(len), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      out.data(), len, nullptr, nullptr);
  return out;
}

std::string ExtractStringMap(const flutter::EncodableMap* args,
                             const char* key) {
  if (!args) return {};
  auto it = args->find(flutter::EncodableValue(key));
  if (it != args->end()) {
    if (const auto* s = std::get_if<std::string>(&it->second)) {
      return *s;
    }
  }
  return {};
}

bool ExtractBoolMap(const flutter::EncodableMap* args,
                    const char* key,
                    bool fallback) {
  if (!args) return fallback;
  auto it = args->find(flutter::EncodableValue(key));
  if (it != args->end()) {
    if (const auto* b = std::get_if<bool>(&it->second)) {
      return *b;
    }
  }
  return fallback;
}

#ifndef WTS_SESSION_LOCK
#define WTS_SESSION_LOCK 0x7
#endif
#ifndef WTS_SESSION_UNLOCK
#define WTS_SESSION_UNLOCK 0x8
#endif

constexpr GUID kGuidConsoleDisplayStateLocal = {
    0x6FE69556,
    0x704A,
    0x47A0,
    {0x8F, 0x24, 0xC2, 0x8D, 0x93, 0x6F, 0xDA, 0x47}};

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             AppWindowMode mode,
                             InstallerLaunchConfig installer_cfg)
    : project_(project),
      mode_(mode),
      installer_cfg_(std::move(installer_cfg)) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  if (mode_ == AppWindowMode::kSettings) {
    lg_json::Value cfg_json;
    bool is_dark_glass = false;
    if (lg_json::Parse(TaskbarShell::LoadConfigJson(), &cfg_json) &&
        cfg_json.GetBool("isDarkGlass", &is_dark_glass) && is_dark_glass) {
      SetDarkTitleBar(true);
    }
    SetupSettingsChannel();
  } else if (mode_ == AppWindowMode::kInstaller ||
             mode_ == AppWindowMode::kUninstall) {
    SetDarkTitleBar(true);
    SetupInstallerChannel();
  } else {
    FlutterDesktopPluginRegistrarRef raw_registrar =
        flutter_controller_->engine()->GetRegistrarForPlugin(
            "LiquidGlassTaskbarNative");
    FlutterDesktopTextureRegistrarRef tex_registrar =
        raw_registrar
            ? FlutterDesktopRegistrarGetTextureRegistrar(raw_registrar)
            : nullptr;

    desktop_capture_ = std::make_unique<DesktopCapture>();
    if (tex_registrar) {
      desktop_capture_->Start(tex_registrar, GetHandle(), 24);
    }

    taskbar_shell_ = std::make_unique<TaskbarShell>();
    taskbar_shell_->Initialize(flutter_controller_->engine(), tex_registrar,
                               GetHandle(), desktop_capture_.get());
    UpdateCaptureBounds();
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() { this->Show(); });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupSettingsChannel() {
  if (!flutter_controller_ || !flutter_controller_->engine() ||
      !flutter_controller_->engine()->messenger()) {
    return;
  }

  settings_async_state_ = std::make_shared<SettingsAsyncState>();

  settings_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "liquid_glass_taskbar/native",
          &flutter::StandardMethodCodec::GetInstance());

  settings_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();

        if (method == "loadConfig") {
          result->Success(
              flutter::EncodableValue(TaskbarShell::LoadConfigJson()));
          return;
        }

        if (method == "getTaskbarConnected") {
          HWND taskbar =
              FindWindowW(nullptr, TaskbarShell::kTaskbarWindowTitle);
          result->Success(flutter::EncodableValue(taskbar != nullptr));
          return;
        }

        if (method == "getClashHotkeys") {
          auto state = settings_async_state_;
          HWND hwnd = GetHandle();
          std::thread([state, hwnd, res = std::move(result)]() mutable {
            const auto info = shell_panels::QueryClashVergeHotkeyInfo();
            flutter::EncodableMap map;
            map[flutter::EncodableValue("clashRunning")] =
                flutter::EncodableValue(info.clash_running);
            map[flutter::EncodableValue("globalHotkeyEnabled")] =
                flutter::EncodableValue(info.global_hotkey_enabled);
            map[flutter::EncodableValue("ruleHotkey")] =
                flutter::EncodableValue(info.rule_hotkey);
            map[flutter::EncodableValue("globalHotkey")] =
                flutter::EncodableValue(info.global_hotkey);
            map[flutter::EncodableValue("directHotkey")] =
                flutter::EncodableValue(info.direct_hotkey);
            auto payload = flutter::EncodableValue(std::move(map));
            if (!state || !state->alive.load(std::memory_order_acquire)) {
              return;
            }
            {
              std::lock_guard<std::mutex> lock(state->mutex);
              if (!state->alive.load(std::memory_order_acquire)) {
                return;
              }
              state->pending.push_back(
                  PendingSettingsResult{std::move(res), std::move(payload)});
            }
            if (hwnd && IsWindow(hwnd)) {
              PostMessageW(hwnd, kWmSettingsAsyncResult, 0, 0);
            }
          }).detach();
          return;
        }

        if (method == "getStartupStatus") {
          auto state = settings_async_state_;
          HWND hwnd = GetHandle();
          std::thread([state, hwnd, res = std::move(result)]() mutable {
            auto payload =
                flutter::EncodableValue(TaskbarShell::QueryStartupStatus());
            if (!state || !state->alive.load(std::memory_order_acquire)) {
              return;
            }
            {
              std::lock_guard<std::mutex> lock(state->mutex);
              if (!state->alive.load(std::memory_order_acquire)) {
                return;
              }
              state->pending.push_back(
                  PendingSettingsResult{std::move(res), std::move(payload)});
            }
            if (hwnd && IsWindow(hwnd)) {
              PostMessageW(hwnd, kWmSettingsAsyncResult, 0, 0);
            }
          }).detach();
          return;
        }

        if (method == "setStartupSettings") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          const bool enabled = ExtractBoolMap(args, "enabled", false);
          const bool use_task = ExtractBoolMap(args, "useScheduledTask", false);
          auto state = settings_async_state_;
          HWND hwnd = GetHandle();
          std::thread([state, hwnd, enabled, use_task,
                       res = std::move(result)]() mutable {
            auto payload = flutter::EncodableValue(
                TaskbarShell::ApplyStartupSettings(enabled, use_task));
            if (!state || !state->alive.load(std::memory_order_acquire)) {
              return;
            }
            {
              std::lock_guard<std::mutex> lock(state->mutex);
              if (!state->alive.load(std::memory_order_acquire)) {
                return;
              }
              state->pending.push_back(
                  PendingSettingsResult{std::move(res), std::move(payload)});
            }
            if (hwnd && IsWindow(hwnd)) {
              PostMessageW(hwnd, kWmSettingsAsyncResult, 0, 0);
            }
          }).detach();
          return;
        }

        if (method == "setWindowDarkMode") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          SetDarkTitleBar(ExtractBoolMap(args, "isDark", false));
          result->Success();
          return;
        }

        if (method == "saveConfig") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          std::string json = ExtractStringMap(args, "json");
          if (!json.empty()) {
            TaskbarShell::SaveConfigJson(json);
            lg_json::Value cfg_json;
            bool is_dark_glass = false;
            if (lg_json::Parse(json, &cfg_json) &&
                cfg_json.GetBool("isDarkGlass", &is_dark_glass)) {
              SetDarkTitleBar(is_dark_glass);
            }

            if (HWND taskbar =
                    FindWindowW(nullptr, TaskbarShell::kTaskbarWindowTitle)) {
              COPYDATASTRUCT cds{};
              cds.dwData = TaskbarShell::kCopyDataConfig;
              cds.cbData = static_cast<DWORD>(json.size() + 1);
              cds.lpData = const_cast<char*>(json.c_str());
              DWORD_PTR unused = 0;
              SendMessageTimeoutW(taskbar, WM_COPYDATA,
                                  reinterpret_cast<WPARAM>(GetHandle()),
                                  reinterpret_cast<LPARAM>(&cds),
                                  SMTO_ABORTIFHUNG, 250, &unused);
            }
          }
          result->Success(flutter::EncodableValue(flutter::EncodableMap{}));
          return;
        }

        if (method == "sendTaskbarCommand") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          std::string cmd = ExtractStringMap(args, "command");
          bool sent = false;
          if (!cmd.empty()) {
            if (HWND taskbar =
                    FindWindowW(nullptr, TaskbarShell::kTaskbarWindowTitle)) {
              COPYDATASTRUCT cds{};
              cds.dwData = TaskbarShell::kCopyDataCommand;
              cds.cbData = static_cast<DWORD>(cmd.size() + 1);
              cds.lpData = const_cast<char*>(cmd.c_str());
              DWORD_PTR unused = 0;
              SendMessageTimeoutW(taskbar, WM_COPYDATA,
                                  reinterpret_cast<WPARAM>(GetHandle()),
                                  reinterpret_cast<LPARAM>(&cds),
                                  SMTO_ABORTIFHUNG, 250, &unused);
              sent = true;
            }
          }
          result->Success(flutter::EncodableValue(sent));
          return;
        }

        if (method == "startWindowDrag") {
          if (GetHandle()) {
            ReleaseCapture();
            SendMessageW(GetHandle(), WM_NCLBUTTONDOWN, HTCAPTION, 0);
          }
          result->Success();
          return;
        }

        if (method == "minimizeWindow") {
          if (GetHandle()) {
            ShowWindow(GetHandle(), SW_MINIMIZE);
          }
          result->Success();
          return;
        }

        if (method == "toggleMaximizeWindow") {
          if (GetHandle()) {
            ShowWindow(GetHandle(),
                       IsZoomed(GetHandle()) ? SW_RESTORE : SW_MAXIMIZE);
          }
          result->Success();
          return;
        }

        if (method == "closeWindow") {
          if (GetHandle()) {
            PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
          }
          result->Success();
          return;
        }

        result->NotImplemented();
      });
}

void FlutterWindow::SetupInstallerChannel() {
  if (!flutter_controller_ || !flutter_controller_->engine() ||
      !flutter_controller_->engine()->messenger()) {
    return;
  }

  settings_async_state_ = std::make_shared<SettingsAsyncState>();

  installer_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "liquid_glass_taskbar/installer",
          &flutter::StandardMethodCodec::GetInstance());

  installer_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());

        if (method == "getInstallerContext") {
          result->Success(flutter::EncodableValue(
              InstallerBackend::BuildInitialContext(installer_cfg_)));
          return;
        }

        if (method == "browseInstallDir") {
          const std::wstring initial =
              Utf8ToWideLocal(ExtractStringMap(args, "initialDir"));
          const std::wstring chosen =
              InstallerBackend::BrowseForInstallDir(GetHandle(), initial);
          result->Success(flutter::EncodableValue(WideToUtf8Local(chosen)));
          return;
        }

        if (method == "runInstall") {
          InstallOptions opts;
          opts.install_dir =
              Utf8ToWideLocal(ExtractStringMap(args, "installDir"));
          opts.create_desktop_shortcut =
              ExtractBoolMap(args, "createDesktopShortcut", true);
          opts.create_start_menu_shortcut =
              ExtractBoolMap(args, "createStartMenuShortcut", true);
          opts.enable_auto_start =
              ExtractBoolMap(args, "enableAutoStart", true);

          auto state = settings_async_state_;
          HWND hwnd = GetHandle();
          InstallerLaunchConfig cfg_copy = installer_cfg_;

          std::thread([state, hwnd, cfg_copy, opts,
                       res = std::move(result)]() mutable {
            auto progress_cb = [state, hwnd](double progress,
                                             const std::string& stage,
                                             const std::string& detail) {
              if (!state || !state->alive.load(std::memory_order_acquire)) {
                return;
              }
              {
                std::lock_guard<std::mutex> lock(state->mutex);
                if (!state->alive.load(std::memory_order_acquire)) {
                  return;
                }
                state->progress_events.push_back(
                    PendingProgressEvent{progress, stage, detail});
              }
              if (hwnd && IsWindow(hwnd)) {
                PostMessageW(hwnd, kWmInstallerProgress, 0, 0);
              }
            };

            auto payload = flutter::EncodableValue(
                InstallerBackend::RunInstall(cfg_copy, opts, progress_cb));

            if (!state || !state->alive.load(std::memory_order_acquire)) {
              return;
            }
            {
              std::lock_guard<std::mutex> lock(state->mutex);
              if (!state->alive.load(std::memory_order_acquire)) {
                return;
              }
              state->pending.push_back(
                  PendingSettingsResult{std::move(res), std::move(payload)});
            }
            if (hwnd && IsWindow(hwnd)) {
              PostMessageW(hwnd, kWmSettingsAsyncResult, 0, 0);
            }
          }).detach();
          return;
        }

        if (method == "runUninstall") {
          UninstallOptions opts;
          opts.install_dir =
              Utf8ToWideLocal(ExtractStringMap(args, "installDir"));
          opts.remove_user_config =
              ExtractBoolMap(args, "removeConfig", false);

          auto state = settings_async_state_;
          HWND hwnd = GetHandle();

          std::thread([state, hwnd, opts, res = std::move(result)]() mutable {
            auto progress_cb = [state, hwnd](double progress,
                                             const std::string& stage,
                                             const std::string& detail) {
              if (!state || !state->alive.load(std::memory_order_acquire)) {
                return;
              }
              {
                std::lock_guard<std::mutex> lock(state->mutex);
                if (!state->alive.load(std::memory_order_acquire)) {
                  return;
                }
                state->progress_events.push_back(
                    PendingProgressEvent{progress, stage, detail});
              }
              if (hwnd && IsWindow(hwnd)) {
                PostMessageW(hwnd, kWmInstallerProgress, 0, 0);
              }
            };

            auto payload = flutter::EncodableValue(
                InstallerBackend::RunUninstall(opts, progress_cb));

            if (!state || !state->alive.load(std::memory_order_acquire)) {
              return;
            }
            {
              std::lock_guard<std::mutex> lock(state->mutex);
              if (!state->alive.load(std::memory_order_acquire)) {
                return;
              }
              state->pending.push_back(
                  PendingSettingsResult{std::move(res), std::move(payload)});
            }
            if (hwnd && IsWindow(hwnd)) {
              PostMessageW(hwnd, kWmSettingsAsyncResult, 0, 0);
            }
          }).detach();
          return;
        }

        if (method == "launchInstalledApp") {
          const std::wstring dir =
              Utf8ToWideLocal(ExtractStringMap(args, "installDir"));
          const std::wstring extra =
              Utf8ToWideLocal(ExtractStringMap(args, "extraArgs"));
          const bool ok = InstallerBackend::LaunchInstalledApp(dir, extra);
          result->Success(flutter::EncodableValue(ok));
          return;
        }

        if (method == "setWindowDarkMode") {
          SetDarkTitleBar(ExtractBoolMap(args, "isDark", true));
          result->Success();
          return;
        }

        if (method == "startWindowDrag") {
          if (GetHandle()) {
            ReleaseCapture();
            SendMessageW(GetHandle(), WM_NCLBUTTONDOWN, HTCAPTION, 0);
          }
          result->Success();
          return;
        }

        if (method == "minimizeWindow") {
          if (GetHandle()) {
            ShowWindow(GetHandle(), SW_MINIMIZE);
          }
          result->Success();
          return;
        }

        if (method == "closeWindow") {
          if (GetHandle()) {
            PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
          }
          result->Success();
          return;
        }

        result->NotImplemented();
      });
}

void FlutterWindow::DrainSettingsAsyncResults() {
  if (!settings_async_state_ ||
      !settings_async_state_->alive.load(std::memory_order_acquire)) {
    return;
  }
  std::vector<PendingSettingsResult> ready;
  {
    std::lock_guard<std::mutex> lock(settings_async_state_->mutex);
    ready.swap(settings_async_state_->pending);
  }
  for (auto& item : ready) {
    if (item.result) {
      item.result->Success(item.value);
    }
  }
}

void FlutterWindow::DrainInstallerProgressEvents() {
  if (!settings_async_state_ || !installer_channel_ ||
      !settings_async_state_->alive.load(std::memory_order_acquire)) {
    return;
  }
  std::vector<PendingProgressEvent> ready;
  {
    std::lock_guard<std::mutex> lock(settings_async_state_->mutex);
    ready.swap(settings_async_state_->progress_events);
  }
  for (const auto& ev : ready) {
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("progress")] =
        flutter::EncodableValue(ev.progress);
    payload[flutter::EncodableValue("stage")] =
        flutter::EncodableValue(ev.stage);
    payload[flutter::EncodableValue("detail")] =
        flutter::EncodableValue(ev.detail);
    installer_channel_->InvokeMethod(
        "onInstallProgress",
        std::make_unique<flutter::EncodableValue>(std::move(payload)));
  }
}

void FlutterWindow::OnDestroy() {
  if (settings_async_state_) {
    settings_async_state_->alive.store(false, std::memory_order_release);
    std::lock_guard<std::mutex> lock(settings_async_state_->mutex);
    settings_async_state_->pending.clear();
    settings_async_state_->progress_events.clear();
  }
  if (settings_channel_) {
    settings_channel_->SetMethodCallHandler(nullptr);
    settings_channel_.reset();
  }
  if (installer_channel_) {
    installer_channel_->SetMethodCallHandler(nullptr);
    installer_channel_.reset();
  }
  if (taskbar_shell_) {
    taskbar_shell_->Shutdown();
    taskbar_shell_.reset();
  }
  if (desktop_capture_) {
    desktop_capture_->Stop();
    desktop_capture_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::UpdateCaptureBounds() {
  if (!desktop_capture_ || !GetHandle()) {
    return;
  }
  RECT cr{};
  POINT tl{0, 0};
  if (GetClientRect(GetHandle(), &cr) && ClientToScreen(GetHandle(), &tl)) {
    RECT screen_client{tl.x, tl.y, tl.x + cr.right, tl.y + cr.bottom};
    desktop_capture_->UpdateCaptureRect(screen_client);
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd,
                              UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (IsStandardChromeWindow() && message == kWmSettingsAsyncResult) {
    DrainSettingsAsyncResults();
    return 0;
  }

  if (IsStandardChromeWindow() && message == kWmInstallerProgress) {
    DrainInstallerProgressEvents();
    return 0;
  }

  if (!IsStandardChromeWindow() && message == WM_MOUSEACTIVATE) {
    if (taskbar_shell_ && taskbar_shell_->AllowWindowActivation()) {
      return MA_ACTIVATE;
    }
    return MA_NOACTIVATE;
  }

  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (!IsStandardChromeWindow()) {
    switch (message) {
      case WM_FONTCHANGE:
        if (flutter_controller_ && flutter_controller_->engine()) {
          flutter_controller_->engine()->ReloadSystemFonts();
        }
        break;

      case WM_MOVE:
        UpdateCaptureBounds();
        break;

      case WM_SIZE: {
        LRESULT lr = Win32Window::MessageHandler(hwnd, message, wparam, lparam);
        UpdateCaptureBounds();
        return lr;
      }

      case WM_DPICHANGED: {
        LRESULT lr = Win32Window::MessageHandler(hwnd, message, wparam, lparam);
        if (taskbar_shell_) {
          taskbar_shell_->LayoutFloatingWindow(true);
        }
        return lr;
      }

      case WM_DISPLAYCHANGE:
        if (taskbar_shell_) {
          taskbar_shell_->LayoutFloatingWindow(true);
        }
        break;

      case WM_WTSSESSION_CHANGE:
        if (taskbar_shell_) {
          if (wparam == WTS_SESSION_LOCK) {
            taskbar_shell_->OnSessionLockChanged(true);
          } else if (wparam == WTS_SESSION_UNLOCK) {
            taskbar_shell_->OnSessionLockChanged(false);
          }
        }
        break;

      case WM_POWERBROADCAST:
        if (taskbar_shell_ && wparam == PBT_POWERSETTINGCHANGE && lparam != 0) {
          const auto* setting =
              reinterpret_cast<const POWERBROADCAST_SETTING*>(lparam);
          if (setting &&
              IsEqualGUID(setting->PowerSetting,
                          kGuidConsoleDisplayStateLocal) &&
              setting->DataLength >= sizeof(DWORD)) {
            const DWORD state = *reinterpret_cast<const DWORD*>(setting->Data);
            // 0 = display off, 1 = display on, 2 = display dimmed
            taskbar_shell_->OnDisplayStateChanged(state != 0);
          }
        }
        break;

      case WM_COPYDATA:
        if (taskbar_shell_) {
          taskbar_shell_->OnCopyData(
              reinterpret_cast<const COPYDATASTRUCT*>(lparam));
          return TRUE;
        }
        break;

      case TaskbarShell::kWmOverflowFallback:
        if (taskbar_shell_) {
          taskbar_shell_->OnOverflowFallbackMessage();
          return 0;
        }
        break;

      case TaskbarShell::kWmStatusUpdated:
        if (taskbar_shell_) {
          taskbar_shell_->OnStatusUpdatedMessage();
          return 0;
        }
        break;

      case TaskbarShell::kWmDismissContextMenu:
        if (taskbar_shell_) {
          taskbar_shell_->OnDismissContextMenuMessage();
          return 0;
        }
        break;

      case TaskbarShell::kWmGlobalHotkey:
        if (taskbar_shell_) {
          taskbar_shell_->OnGlobalHotkeyMessage(wparam);
          return 0;
        }
        break;

      case TaskbarShell::kWmControlCenterUpdated:
        if (taskbar_shell_) {
          taskbar_shell_->OnControlCenterUpdatedMessage();
          return 0;
        }
        break;

      case TaskbarShell::kWmStartAppsUpdated:
        if (taskbar_shell_) {
          taskbar_shell_->OnStartAppsUpdatedMessage();
          return 0;
        }
        break;

      case TaskbarShell::kWmTrayIconsUpdated:
        if (taskbar_shell_) {
          taskbar_shell_->OnTrayIconsUpdatedMessage();
          return 0;
        }
        break;

      case TaskbarShell::kWmRevealFrameReady:
        if (taskbar_shell_) {
          taskbar_shell_->OnRevealFrameReadyMessage();
          return 0;
        }
        break;

      case WM_TIMER:
        if (taskbar_shell_) {
          if (wparam == TaskbarShell::kWinEventTimerId) {
            taskbar_shell_->OnWinEventDebounceTimer();
            return 0;
          }
          if (wparam == TaskbarShell::kFlyoutRepositionTimerId) {
            taskbar_shell_->OnFlyoutRepositionTimer();
            return 0;
          }
          if (wparam == TaskbarShell::kOverflowKeyTimerId) {
            taskbar_shell_->OnOverflowKeyTimer();
            return 0;
          }
          if (wparam == TaskbarShell::kOverflowWatchTimerId) {
            taskbar_shell_->OnOverflowWatchTimer();
            return 0;
          }
          if (wparam == TaskbarShell::kFullscreenCheckTimerId) {
            taskbar_shell_->OnFullscreenCheckTimer();
            return 0;
          }
          if (wparam == TaskbarShell::kOverlayRevealTimerId) {
            taskbar_shell_->OnOverlayRevealTimer();
            return 0;
          }
          if (wparam == TaskbarShell::kOverlayCloseFallbackTimerId) {
            taskbar_shell_->OnOverlayCloseFallbackTimer();
            return 0;
          }
        }
        break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
