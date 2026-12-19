#ifndef RUNNER_INSTALLER_BACKEND_H_
#define RUNNER_INSTALLER_BACKEND_H_

#include <flutter/encodable_value.h>
#include <windows.h>

#include <functional>
#include <string>

struct InstallerLaunchConfig {
  bool is_installer_mode = false;
  bool is_uninstall_mode = false;
  std::wstring payload_dir;
  std::wstring setup_exe_path;
};

struct InstallOptions {
  std::wstring install_dir;
  bool create_desktop_shortcut = true;
  bool create_start_menu_shortcut = true;
  bool enable_auto_start = true;
};

struct UninstallOptions {
  std::wstring install_dir;
  bool remove_user_config = false;
};

using InstallerProgressCallback =
    std::function<void(double progress,
                       const std::string& stage,
                       const std::string& detail)>;

class InstallerBackend {
 public:
  static constexpr wchar_t kInstallerWindowTitle[] =
      L"Liquid Glass Bar \u5b89\u88c5\u7a0b\u5e8f";
  static constexpr wchar_t kUninstallWindowTitle[] =
      L"\u5378\u8f7d Liquid Glass Bar";
  static constexpr wchar_t kAppVersion[] = L"1.0.0";

  static std::wstring GetDefaultInstallDir();
  static std::wstring GetExistingInstallDir();
  static std::wstring GetCurrentExeDir();
  static double EstimatePayloadSizeMB(const std::wstring& payload_dir);
  static bool IsTaskbarCurrentlyRunning();

  static flutter::EncodableMap BuildInitialContext(
      const InstallerLaunchConfig& launch_cfg);

  static std::wstring BrowseForInstallDir(HWND owner,
                                          const std::wstring& initial_dir);

  static flutter::EncodableMap RunInstall(
      const InstallerLaunchConfig& launch_cfg,
      const InstallOptions& options,
      const InstallerProgressCallback& on_progress);

  static flutter::EncodableMap RunUninstall(
      const UninstallOptions& options,
      const InstallerProgressCallback& on_progress);

  static bool LaunchInstalledApp(const std::wstring& install_dir,
                                 const std::wstring& extra_args = L"");
};

#endif  // RUNNER_INSTALLER_BACKEND_H_
