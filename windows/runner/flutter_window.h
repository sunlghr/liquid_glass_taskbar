#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <atomic>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "desktop_capture.h"
#include "installer_backend.h"
#include "taskbar_shell.h"
#include "win32_window.h"

enum class AppWindowMode {
  kTaskbar,
  kSettings,
  kInstaller,
  kUninstall,
};

// A window that hosts either the Liquid Glass taskbar overlay view,
// the independent Liquid Glass Settings Studio (--settings),
// or the Liquid Glass Installer / Uninstaller (--installer / --uninstall).
class FlutterWindow : public Win32Window {
 public:
  static constexpr UINT kWmSettingsAsyncResult = WM_APP + 51;
  static constexpr UINT kWmInstallerProgress = WM_APP + 52;
  static constexpr UINT_PTR kFirstFrameShowTimerId = 4101;

  explicit FlutterWindow(
      const flutter::DartProject& project,
      AppWindowMode mode = AppWindowMode::kTaskbar,
      InstallerLaunchConfig installer_cfg = InstallerLaunchConfig{});
  virtual ~FlutterWindow();

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window,
                         UINT const message,
                         WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  struct PendingSettingsResult {
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
    flutter::EncodableValue value;
  };

  struct PendingProgressEvent {
    double progress = 0.0;
    std::string stage;
    std::string detail;
  };

  struct SettingsAsyncState {
    std::atomic<bool> alive{true};
    std::mutex mutex;
    std::vector<PendingSettingsResult> pending;
    std::vector<PendingProgressEvent> progress_events;
  };

  bool IsStandardChromeWindow() const {
    return mode_ != AppWindowMode::kTaskbar;
  }

  void RevealWindowOnce();
  void UpdateCaptureBounds();
  void SetupSettingsChannel();
  void SetupInstallerChannel();
  void DrainSettingsAsyncResults();
  void DrainInstallerProgressEvents();

  flutter::DartProject project_;
  AppWindowMode mode_ = AppWindowMode::kTaskbar;
  InstallerLaunchConfig installer_cfg_;
  bool window_shown_ = false;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<DesktopCapture> desktop_capture_;
  std::unique_ptr<TaskbarShell> taskbar_shell_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      settings_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      installer_channel_;
  std::shared_ptr<SettingsAsyncState> settings_async_state_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
