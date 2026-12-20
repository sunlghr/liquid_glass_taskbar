#include "installer_backend.h"

#include <knownfolders.h>
#include <objbase.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

#include "process_elevation.h"
#include "taskbar_shell.h"

namespace {

constexpr wchar_t kUninstallRegSubKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\LiquidGlassBar";
constexpr wchar_t kRunRegSubKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kRunValueName[] = L"LiquidGlassTaskbar";
constexpr wchar_t kExeFileName[] = L"liquid_glass_taskbar.exe";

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

std::wstring GetKnownFolderPathStr(REFKNOWNFOLDERID folder_id) {
  PWSTR raw = nullptr;
  std::wstring result;
  if (SUCCEEDED(SHGetKnownFolderPath(folder_id, 0, nullptr, &raw)) && raw) {
    result.assign(raw);
    CoTaskMemFree(raw);
  }
  return result;
}

std::wstring TrimTrailingSlashes(std::wstring path) {
  while (path.size() > 3 && (path.back() == L'\\' || path.back() == L'/')) {
    path.pop_back();
  }
  return path;
}

bool EndsWithCaseInsensitive(const std::wstring& text,
                             const std::wstring& suffix) {
  if (suffix.size() > text.size()) return false;
  const size_t offset = text.size() - suffix.size();
  for (size_t i = 0; i < suffix.size(); ++i) {
    if (towlower(text[offset + i]) != towlower(suffix[i])) {
      return false;
    }
  }
  return true;
}

bool ShouldSkipPayloadFile(const std::filesystem::path& rel_path) {
  const std::wstring name = rel_path.filename().wstring();
  if (EndsWithCaseInsensitive(name, L".pdb")) return true;
  if (EndsWithCaseInsensitive(name, L".exp")) return true;
  if (EndsWithCaseInsensitive(name, L".lib")) return true;
  return false;
}

bool GracefullyStopRunningTaskbar() {
  bool requested = false;
  if (HWND taskbar = FindWindowW(nullptr, TaskbarShell::kTaskbarWindowTitle)) {
    // Prefer WM_COPYDATA("quit") because the taskbar allows it across UIPI
    // even when running elevated while the installer/uninstaller is Medium IL.
    if (!process_elevation::SendCopyDataToWindow(
            TaskbarShell::kTaskbarWindowTitle, TaskbarShell::kCopyDataCommand,
            "quit")) {
      PostMessageW(taskbar, WM_CLOSE, 0, 0);
    }
    requested = true;
  }
  if (HWND settings =
          FindWindowW(nullptr, TaskbarShell::kSettingsWindowTitle)) {
    PostMessageW(settings, WM_CLOSE, 0, 0);
    requested = true;
  }
  if (!requested) {
    return true;
  }
  for (int i = 0; i < 30; ++i) {
    Sleep(100);
    if (!FindWindowW(nullptr, TaskbarShell::kTaskbarWindowTitle) &&
        !FindWindowW(nullptr, TaskbarShell::kSettingsWindowTitle)) {
      // Give the process a brief moment to release file handles cleanly.
      Sleep(200);
      return true;
    }
  }
  return !FindWindowW(nullptr, TaskbarShell::kTaskbarWindowTitle);
}

bool CreateWindowsShortcut(const std::wstring& shortcut_path,
                           const std::wstring& target_path,
                           const std::wstring& arguments,
                           const std::wstring& working_dir,
                           const std::wstring& description,
                           const std::wstring& icon_path) {
  IShellLinkW* shell_link = nullptr;
  HRESULT hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_IShellLinkW,
                                reinterpret_cast<void**>(&shell_link));
  if (FAILED(hr) || !shell_link) {
    return false;
  }

  shell_link->SetPath(target_path.c_str());
  if (!arguments.empty()) {
    shell_link->SetArguments(arguments.c_str());
  }
  if (!working_dir.empty()) {
    shell_link->SetWorkingDirectory(working_dir.c_str());
  }
  if (!description.empty()) {
    shell_link->SetDescription(description.c_str());
  }
  if (!icon_path.empty()) {
    shell_link->SetIconLocation(icon_path.c_str(), 0);
  }

  IPersistFile* persist_file = nullptr;
  hr = shell_link->QueryInterface(IID_IPersistFile,
                                  reinterpret_cast<void**>(&persist_file));
  bool ok = false;
  if (SUCCEEDED(hr) && persist_file) {
    hr = persist_file->Save(shortcut_path.c_str(), TRUE);
    ok = SUCCEEDED(hr);
    persist_file->Release();
  }
  shell_link->Release();
  return ok;
}

bool WriteRegSz(HKEY key, const wchar_t* name, const std::wstring& value) {
  const DWORD bytes = static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t));
  return RegSetValueExW(key, name, 0, REG_SZ,
                        reinterpret_cast<const BYTE*>(value.c_str()),
                        bytes) == ERROR_SUCCESS;
}

bool WriteRegDword(HKEY key, const wchar_t* name, DWORD value) {
  return RegSetValueExW(key, name, 0, REG_DWORD,
                        reinterpret_cast<const BYTE*>(&value),
                        sizeof(value)) == ERROR_SUCCESS;
}

bool RegisterUninstallEntry(const std::wstring& install_dir,
                            uint64_t total_bytes) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kUninstallRegSubKey, 0, nullptr,
                      REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &key,
                      nullptr) != ERROR_SUCCESS ||
      !key) {
    return false;
  }

  const std::wstring exe_path = install_dir + L"\\" + kExeFileName;
  const std::wstring uninstall_cmd = L"\"" + exe_path + L"\" --uninstall";
  const std::wstring icon_loc = exe_path + L",0";
  const DWORD size_kb =
      static_cast<DWORD>(std::max<uint64_t>(1, (total_bytes + 1023) / 1024));

  WriteRegSz(key, L"DisplayName",
             L"Liquid Glass Bar (\u6db2\u6001\u73bb\u7483\u4efb\u52a1\u680f)");
  WriteRegSz(key, L"DisplayVersion", InstallerBackend::kAppVersion);
  WriteRegSz(key, L"Publisher",
             L"Gemini AI \u00b7 \u6c16\u732b\u732b (Antigravity)");
  WriteRegSz(key, L"InstallLocation", install_dir);
  WriteRegSz(key, L"DisplayIcon", icon_loc);
  WriteRegSz(key, L"UninstallString", uninstall_cmd);
  WriteRegDword(key, L"EstimatedSize", size_kb);
  WriteRegDword(key, L"NoModify", 1);
  WriteRegDword(key, L"NoRepair", 1);

  RegCloseKey(key);
  return true;
}

void ApplyInstalledAutoStart(const std::wstring& install_dir, bool enable) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kRunRegSubKey, 0, nullptr,
                      REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &key,
                      nullptr) != ERROR_SUCCESS ||
      !key) {
    return;
  }
  if (enable) {
    const std::wstring cmd =
        L"\"" + install_dir + L"\\" + kExeFileName + L"\"";
    WriteRegSz(key, kRunValueName, cmd);
  } else {
    RegDeleteValueW(key, kRunValueName);
  }
  RegCloseKey(key);
}

void RemoveShortcuts() {
  std::error_code ec;
  const std::wstring desktop = GetKnownFolderPathStr(FOLDERID_Desktop);
  if (!desktop.empty()) {
    std::filesystem::remove(
        std::filesystem::path(desktop) / L"Liquid Glass Bar.lnk", ec);
  }
  const std::wstring programs = GetKnownFolderPathStr(FOLDERID_Programs);
  if (!programs.empty()) {
    std::filesystem::remove_all(
        std::filesystem::path(programs) / L"Liquid Glass Bar", ec);
  }
}

void ScheduleSelfDeleteDir(const std::wstring& dir) {
  if (dir.size() < 6) return;
  std::wstring cmd =
      L"cmd.exe /C ping 127.0.0.1 -n 3 > nul & rd /S /Q \"" + dir + L"\"";
  STARTUPINFOW si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};
  std::vector<wchar_t> mutable_cmd(cmd.begin(), cmd.end());
  mutable_cmd.push_back(L'\0');
  if (CreateProcessW(nullptr, mutable_cmd.data(), nullptr, nullptr, FALSE,
                     CREATE_NO_WINDOW | DETACHED_PROCESS, nullptr, nullptr, &si,
                     &pi)) {
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
  }
}

}  // namespace

std::wstring InstallerBackend::GetDefaultInstallDir() {
  const std::wstring local_app_data =
      GetKnownFolderPathStr(FOLDERID_LocalAppData);
  if (!local_app_data.empty()) {
    return TrimTrailingSlashes(local_app_data) + L"\\Programs\\LiquidGlassBar";
  }
  return L"C:\\LiquidGlassBar";
}

std::wstring InstallerBackend::GetExistingInstallDir() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kUninstallRegSubKey, 0, KEY_READ,
                    &key) != ERROR_SUCCESS ||
      !key) {
    return {};
  }
  wchar_t buf[MAX_PATH * 2] = {};
  DWORD size = sizeof(buf);
  DWORD type = 0;
  std::wstring result;
  if (RegQueryValueExW(key, L"InstallLocation", nullptr, &type,
                       reinterpret_cast<LPBYTE>(buf), &size) == ERROR_SUCCESS &&
      type == REG_SZ) {
    result.assign(buf);
  }
  RegCloseKey(key);
  return TrimTrailingSlashes(result);
}

std::wstring InstallerBackend::GetCurrentExeDir() {
  wchar_t path[MAX_PATH * 2] = {};
  DWORD len = GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
  if (len == 0 || len >= ARRAYSIZE(path)) {
    return {};
  }
  std::filesystem::path exe_path(path);
  return TrimTrailingSlashes(exe_path.parent_path().wstring());
}

double InstallerBackend::EstimatePayloadSizeMB(
    const std::wstring& payload_dir) {
  namespace fs = std::filesystem;
  std::error_code ec;
  if (payload_dir.empty() || !fs::exists(payload_dir, ec)) {
    return 31.0;
  }
  uint64_t total_bytes = 0;
  fs::recursive_directory_iterator it(
      payload_dir, fs::directory_options::skip_permission_denied, ec);
  fs::recursive_directory_iterator end;
  for (; !ec && it != end; it.increment(ec)) {
    if (!it->is_regular_file(ec)) continue;
    fs::path rel = fs::relative(it->path(), payload_dir, ec);
    if (ShouldSkipPayloadFile(rel)) continue;
    total_bytes += it->file_size(ec);
  }
  if (total_bytes == 0) return 31.0;
  return static_cast<double>(total_bytes) / (1024.0 * 1024.0);
}

bool InstallerBackend::IsTaskbarCurrentlyRunning() {
  return FindWindowW(nullptr, TaskbarShell::kTaskbarWindowTitle) != nullptr;
}

flutter::EncodableMap InstallerBackend::BuildInitialContext(
    const InstallerLaunchConfig& launch_cfg) {
  std::wstring payload = launch_cfg.payload_dir;
  if (payload.empty()) {
    payload = GetCurrentExeDir();
  }
  const std::wstring existing = GetExistingInstallDir();
  const std::wstring default_dir =
      existing.empty() ? GetDefaultInstallDir() : existing;

  flutter::EncodableMap map;
  map[flutter::EncodableValue("mode")] = flutter::EncodableValue(
      launch_cfg.is_uninstall_mode ? "uninstall" : "install");
  map[flutter::EncodableValue("version")] =
      flutter::EncodableValue(WideToUtf8Local(kAppVersion));
  map[flutter::EncodableValue("defaultInstallDir")] =
      flutter::EncodableValue(WideToUtf8Local(default_dir));
  map[flutter::EncodableValue("existingInstallDir")] =
      flutter::EncodableValue(WideToUtf8Local(existing));
  map[flutter::EncodableValue("payloadDir")] =
      flutter::EncodableValue(WideToUtf8Local(payload));
  map[flutter::EncodableValue("estimatedSizeMB")] =
      flutter::EncodableValue(EstimatePayloadSizeMB(payload));
  map[flutter::EncodableValue("isTaskbarRunning")] =
      flutter::EncodableValue(IsTaskbarCurrentlyRunning());
  return map;
}

std::wstring InstallerBackend::BrowseForInstallDir(
    HWND owner,
    const std::wstring& initial_dir) {
  IFileOpenDialog* dialog = nullptr;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                CLSCTX_INPROC_SERVER, IID_IFileOpenDialog,
                                reinterpret_cast<void**>(&dialog));
  if (FAILED(hr) || !dialog) {
    return {};
  }

  DWORD options = 0;
  if (SUCCEEDED(dialog->GetOptions(&options))) {
    dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM |
                       FOS_PATHMUSTEXIST);
  }
  dialog->SetTitle(
      L"\u9009\u62e9 Liquid Glass Bar \u5b89\u88c5\u76ee\u5f55");

  if (!initial_dir.empty()) {
    IShellItem* folder_item = nullptr;
    if (SUCCEEDED(SHCreateItemFromParsingName(
            initial_dir.c_str(), nullptr, IID_IShellItem,
            reinterpret_cast<void**>(&folder_item))) &&
        folder_item) {
      dialog->SetFolder(folder_item);
      folder_item->Release();
    }
  }

  std::wstring chosen;
  if (SUCCEEDED(dialog->Show(owner))) {
    IShellItem* item = nullptr;
    if (SUCCEEDED(dialog->GetResult(&item)) && item) {
      PWSTR path_raw = nullptr;
      if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path_raw)) &&
          path_raw) {
        chosen.assign(path_raw);
        CoTaskMemFree(path_raw);
      }
      item->Release();
    }
  }
  dialog->Release();

  if (!chosen.empty()) {
    chosen = TrimTrailingSlashes(chosen);
    if (!EndsWithCaseInsensitive(chosen, L"\\LiquidGlassBar") &&
        !EndsWithCaseInsensitive(chosen, L"\\Liquid Glass Bar")) {
      chosen += L"\\LiquidGlassBar";
    }
  }
  return chosen;
}

flutter::EncodableMap InstallerBackend::RunInstall(
    const InstallerLaunchConfig& launch_cfg,
    const InstallOptions& options,
    const InstallerProgressCallback& on_progress) {
  namespace fs = std::filesystem;
  flutter::EncodableMap out;

  const HRESULT co_hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  const bool should_uninit = SUCCEEDED(co_hr);

  auto finish = [&](bool ok, const std::string& error_msg) {
    if (should_uninit) {
      CoUninitialize();
    }
    out[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
    out[flutter::EncodableValue("error")] = flutter::EncodableValue(error_msg);
    out[flutter::EncodableValue("installDir")] =
        flutter::EncodableValue(WideToUtf8Local(options.install_dir));
    return out;
  };

  auto report = [&](double progress, const std::string& stage,
                    const std::string& detail) {
    if (on_progress) {
      on_progress(std::clamp(progress, 0.0, 1.0), stage, detail);
    }
  };

  std::wstring source_dir = launch_cfg.payload_dir;
  if (source_dir.empty()) {
    source_dir = GetCurrentExeDir();
  }
  source_dir = TrimTrailingSlashes(source_dir);
  const std::wstring target_dir = TrimTrailingSlashes(options.install_dir);

  if (target_dir.empty()) {
    return finish(false, "安装目录不能为空");
  }

  std::error_code ec;
  if (!fs::exists(source_dir, ec)) {
    return finish(false, "找不到安装数据包目录");
  }

  report(0.05, "正在准备安装环境", "检查运行中的旧版本进程...");
  if (!GracefullyStopRunningTaskbar()) {
    return finish(false, "无法关闭正在运行的 Liquid Glass Bar，请先手动退出后再试");
  }
  TaskbarShell::RestoreNativeTaskbar(true);

  report(0.12, "正在创建安装目录", WideToUtf8Local(target_dir));
  fs::create_directories(target_dir, ec);
  if (ec) {
    return finish(false, "无法创建目标安装目录（可能缺少管理员权限，请选择其他目录）");
  }

  // Collect all runtime files to copy (excluding debug symbols).
  struct CopyItem {
    fs::path src;
    fs::path rel;
    uint64_t size = 0;
  };
  std::vector<CopyItem> files;
  uint64_t total_bytes = 0;

  fs::recursive_directory_iterator it(
      source_dir, fs::directory_options::skip_permission_denied, ec);
  fs::recursive_directory_iterator end;
  for (; !ec && it != end; it.increment(ec)) {
    if (!it->is_regular_file(ec)) continue;
    fs::path rel = fs::relative(it->path(), source_dir, ec);
    if (ec || rel.empty() || ShouldSkipPayloadFile(rel)) continue;
    uint64_t sz = it->file_size(ec);
    if (ec) sz = 0;
    files.push_back(CopyItem{it->path(), rel, sz});
    total_bytes += sz;
  }

  if (files.empty()) {
    return finish(false, "安装源目录中未找到有效程序文件");
  }

  // Check if source and target are identical (in-place repair).
  const bool same_dir =
      fs::equivalent(fs::path(source_dir), fs::path(target_dir), ec);
  ec.clear();

  uint64_t copied_bytes = 0;
  for (size_t i = 0; i < files.size(); ++i) {
    const auto& item = files[i];
    const fs::path dst = fs::path(target_dir) / item.rel;
    if (!same_dir) {
      fs::create_directories(dst.parent_path(), ec);
      ec.clear();
      bool copied = false;
      for (int attempt = 0; attempt < 4; ++attempt) {
        if (CopyFileW(item.src.c_str(), dst.c_str(), FALSE)) {
          copied = true;
          break;
        }
        Sleep(150);
      }
      if (!copied) {
        return finish(false, "写入文件失败：" + WideToUtf8Local(item.rel.wstring()));
      }
    }
    copied_bytes += item.size;
    const double ratio =
        total_bytes > 0
            ? static_cast<double>(copied_bytes) / static_cast<double>(total_bytes)
            : static_cast<double>(i + 1) / static_cast<double>(files.size());
    report(0.14 + ratio * 0.66, "正在解压并部署液态玻璃组件",
           WideToUtf8Local(item.rel.wstring()));
  }

  const std::wstring exe_path = target_dir + L"\\" + kExeFileName;

  if (options.create_start_menu_shortcut) {
    report(0.84, "正在创建开始菜单快捷方式", "Liquid Glass Bar");
    const std::wstring programs = GetKnownFolderPathStr(FOLDERID_Programs);
    if (!programs.empty()) {
      const fs::path menu_dir = fs::path(programs) / L"Liquid Glass Bar";
      fs::create_directories(menu_dir, ec);
      CreateWindowsShortcut(
          (menu_dir / L"Liquid Glass Bar.lnk").wstring(), exe_path, L"",
          target_dir,
          L"Liquid Glass Bar - Windows 11 \u6db2\u6001\u73bb\u7483\u4efb\u52a1\u680f",
          exe_path);
      CreateWindowsShortcut(
          (menu_dir / L"Liquid Glass \u8bbe\u7f6e.lnk").wstring(), exe_path,
          L"--settings", target_dir,
          L"Liquid Glass Bar \u5916\u89c2\u4e0e\u5149\u5b66\u8bbe\u7f6e",
          exe_path);
      CreateWindowsShortcut(
          (menu_dir / L"\u5378\u8f7d Liquid Glass Bar.lnk").wstring(), exe_path,
          L"--uninstall", target_dir,
          L"\u5378\u8f7d Liquid Glass Bar", exe_path);
    }
  }

  if (options.create_desktop_shortcut) {
    report(0.89, "正在创建桌面快捷方式", "Liquid Glass Bar.lnk");
    const std::wstring desktop = GetKnownFolderPathStr(FOLDERID_Desktop);
    if (!desktop.empty()) {
      CreateWindowsShortcut(
          (fs::path(desktop) / L"Liquid Glass Bar.lnk").wstring(), exe_path, L"",
          target_dir,
          L"Liquid Glass Bar - Windows 11 \u6db2\u6001\u73bb\u7483\u4efb\u52a1\u680f",
          exe_path);
    }
  }

  report(0.94, "正在注册 Windows 应用信息", "已安装的应用与卸载入口");
  RegisterUninstallEntry(target_dir, total_bytes);

  report(0.98, "正在配置启动项",
         options.enable_auto_start ? "已启用开机自动启动" : "跳过开机自启");
  ApplyInstalledAutoStart(target_dir, options.enable_auto_start);

  report(1.0, "安装完成", "Liquid Glass Bar 已准备就绪");
  return finish(true, "");
}

flutter::EncodableMap InstallerBackend::RunUninstall(
    const UninstallOptions& options,
    const InstallerProgressCallback& on_progress) {
  namespace fs = std::filesystem;
  flutter::EncodableMap out;

  auto report = [&](double progress, const std::string& stage,
                    const std::string& detail) {
    if (on_progress) {
      on_progress(std::clamp(progress, 0.0, 1.0), stage, detail);
    }
  };

  std::wstring target_dir = TrimTrailingSlashes(options.install_dir);
  if (target_dir.empty()) {
    target_dir = GetExistingInstallDir();
  }
  if (target_dir.empty()) {
    target_dir = GetCurrentExeDir();
  }

  report(0.15, "正在退出运行中的任务栏", "安全恢复原生 Windows 任务栏...");
  GracefullyStopRunningTaskbar();
  TaskbarShell::RestoreNativeTaskbar(true);

  report(0.42, "正在移除快捷方式与启动项", "清理桌面与开始菜单快捷方式");
  RemoveShortcuts();
  ApplyInstalledAutoStart(target_dir, false);
  TaskbarShell::ApplyStartupSettings(false, false);

  report(0.70, "正在移除卸载注册表项", "HKCU\\...\\Uninstall\\LiquidGlassBar");
  RegDeleteTreeW(HKEY_CURRENT_USER, kUninstallRegSubKey);

  if (options.remove_user_config) {
    report(0.84, "正在清理用户偏好设置", "%LOCALAPPDATA%\\LiquidGlassTaskbar");
    const std::wstring local = GetKnownFolderPathStr(FOLDERID_LocalAppData);
    if (!local.empty()) {
      std::error_code ec;
      fs::remove_all(fs::path(local) / L"LiquidGlassTaskbar", ec);
    }
  }

  report(0.95, "正在安排清理安装目录", WideToUtf8Local(target_dir));
  if (!target_dir.empty()) {
    ScheduleSelfDeleteDir(target_dir);
  }

  report(1.0, "卸载完成", "已安全恢复 Windows 原生任务栏");
  out[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
  out[flutter::EncodableValue("error")] = flutter::EncodableValue("");
  return out;
}

bool InstallerBackend::LaunchInstalledApp(const std::wstring& install_dir,
                                          const std::wstring& extra_args) {
  const std::wstring dir = TrimTrailingSlashes(install_dir);
  const std::wstring exe_path = dir + L"\\" + kExeFileName;
  std::wstring cmd = L"\"" + exe_path + L"\"";
  if (!extra_args.empty()) {
    cmd += L" " + extra_args;
  }

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};
  std::vector<wchar_t> mutable_cmd(cmd.begin(), cmd.end());
  mutable_cmd.push_back(L'\0');

  if (!CreateProcessW(exe_path.c_str(), mutable_cmd.data(), nullptr, nullptr,
                      FALSE, DETACHED_PROCESS, nullptr, dir.c_str(), &si,
                      &pi)) {
    return false;
  }
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  return true;
}
