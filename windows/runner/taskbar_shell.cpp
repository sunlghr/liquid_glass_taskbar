#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2ipdef.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <objbase.h>

#include "taskbar_shell.h"
#include "json_value.h"
#include "process_elevation.h"
#include "shell_panels.h"

#include <dbghelp.h>
#include <dwmapi.h>
#include <endpointvolume.h>
#include <exdisp.h>
#include <flutter/standard_method_codec.h>
#include <imm.h>
#include <mmdeviceapi.h>
#include <netlistmgr.h>
#include <powrprof.h>
#include <propsys.h>
#include <psapi.h>
#include <roapi.h>
#include <sddl.h>
#include <shellapi.h>
#include <shldisp.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <taskschd.h>
#include <uiautomation.h>
#include <windows.applicationmodel.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cwctype>
#include <exception>

#ifndef DWMWA_CLOAKED
#define DWMWA_CLOAKED 14
#endif

#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

#ifndef WDA_NONE
#define WDA_NONE 0x00000000
#endif

#ifndef IMC_GETCONVERSIONMODE
#define IMC_GETCONVERSIONMODE 0x0001
#endif

#ifndef IMC_GETOPENSTATUS
#define IMC_GETOPENSTATUS 0x0005
#endif

#ifndef IME_CMODE_NATIVE
#define IME_CMODE_NATIVE 0x0001
#endif

namespace {

std::atomic<bool> g_native_taskbar_hidden{false};
std::atomic<bool> g_suppress_restore_on_exit{false};
std::atomic<bool> g_has_saved_primary_exstyle{false};
std::atomic<LONG_PTR> g_saved_primary_exstyle{0};
std::atomic<bool> g_handling_crash{false};
LPTOP_LEVEL_EXCEPTION_FILTER g_prev_exception_filter = nullptr;

std::wstring GetAppDataDir() {
  wchar_t local_app[MAX_PATH] = {};
  DWORD len = GetEnvironmentVariableW(L"LOCALAPPDATA", local_app,
                                      ARRAYSIZE(local_app));
  std::wstring dir;
  if (len > 0 && len < ARRAYSIZE(local_app)) {
    dir = std::wstring(local_app, len) + L"\\LiquidGlassTaskbar";
  } else {
    wchar_t exe_path[MAX_PATH] = {};
    DWORD exe_len = GetModuleFileNameW(nullptr, exe_path, ARRAYSIZE(exe_path));
    std::wstring full(exe_path, exe_len);
    size_t slash = full.find_last_of(L"\\/");
    dir = (slash == std::wstring::npos) ? L"." : full.substr(0, slash);
  }
  CreateDirectoryW(dir.c_str(), nullptr);
  return dir;
}

std::wstring GetConfigFilePath() {
  return GetAppDataDir() + L"\\config.json";
}

std::wstring GetPinnedAppsFilePath() {
  return GetAppDataDir() + L"\\pinned_apps.json";
}

std::wstring GetStartPinnedFilePath() {
  return GetAppDataDir() + L"\\start_pinned_apps.json";
}

std::wstring TrimWideStartPin(std::wstring s) {
  while (!s.empty() && std::iswspace(s.front())) {
    s.erase(s.begin());
  }
  while (!s.empty() && std::iswspace(s.back())) {
    s.pop_back();
  }
  return s;
}

// Truncates a UTF-16 wide string without splitting a surrogate pair.
std::wstring TruncateWideSafe(std::wstring s, size_t max_units) {
  if (s.size() <= max_units) return s;
  size_t cut = max_units;
  if (cut > 0) {
    const wchar_t last = s[cut - 1];
    if (last >= 0xD800 && last <= 0xDBFF) {
      --cut;
    }
  }
  s.resize(cut);
  return s;
}

std::wstring ResolveFriendlyAppName(const std::wstring& exe_path,
                                    const std::wstring& fallback_title) {
  if (!exe_path.empty()) {
    SHFILEINFOW sfi{};
    if (SHGetFileInfoW(exe_path.c_str(), 0, &sfi, sizeof(sfi),
                       SHGFI_DISPLAYNAME) &&
        sfi.szDisplayName[0] != L'\0') {
      std::wstring name(sfi.szDisplayName);
      if (name.size() > 4) {
        std::wstring tail = name.substr(name.size() - 4);
        for (wchar_t& ch : tail) {
          ch = static_cast<wchar_t>(std::towlower(ch));
        }
        if (tail == L".exe") {
          name.erase(name.size() - 4);
        }
      }
      if (!name.empty()) {
        return name;
      }
    }
    size_t slash = exe_path.find_last_of(L"\\/");
    std::wstring file =
        (slash == std::wstring::npos) ? exe_path : exe_path.substr(slash + 1);
    size_t dot = file.find_last_of(L'.');
    if (dot != std::wstring::npos && dot > 0) {
      file.erase(dot);
    }
    if (!file.empty()) {
      return file;
    }
  }
  return fallback_title;
}

constexpr wchar_t kStartupRunSubkey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kStartupValueName[] = L"LiquidGlassTaskbar";
constexpr wchar_t kScheduledTaskName[] = L"LiquidGlassTaskbar";

std::wstring GetCurrentExePath() {
  wchar_t exe_path[MAX_PATH] = {};
  DWORD len = GetModuleFileNameW(nullptr, exe_path, ARRAYSIZE(exe_path));
  if (len == 0 || len >= ARRAYSIZE(exe_path)) {
    return {};
  }
  return std::wstring(exe_path, len);
}

bool RunHiddenProcess(const std::wstring& cmd_line, DWORD* out_exit_code) {
  std::vector<wchar_t> cmd_buf(cmd_line.begin(), cmd_line.end());
  cmd_buf.push_back(L'\0');

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = SW_HIDE;
  PROCESS_INFORMATION pi{};
  if (!CreateProcessW(nullptr, cmd_buf.data(), nullptr, nullptr, FALSE,
                      CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
    return false;
  }
  WaitForSingleObject(pi.hProcess, 5000);
  DWORD exit_code = 1;
  GetExitCodeProcess(pi.hProcess, &exit_code);
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  if (out_exit_code) {
    *out_exit_code = exit_code;
  }
  return true;
}

bool RunElevatedHidden(const std::wstring& exe,
                       const std::wstring& params,
                       DWORD* out_exit_code) {
  SHELLEXECUTEINFOW sei{};
  sei.cbSize = sizeof(sei);
  sei.fMask = SEE_MASK_NOCLOSEPROCESS;
  sei.lpVerb = L"runas";
  sei.lpFile = exe.c_str();
  sei.lpParameters = params.c_str();
  sei.nShow = SW_HIDE;
  if (!ShellExecuteExW(&sei) || !sei.hProcess) {
    return false;
  }
  WaitForSingleObject(sei.hProcess, 10000);
  DWORD exit_code = 1;
  GetExitCodeProcess(sei.hProcess, &exit_code);
  CloseHandle(sei.hProcess);
  if (out_exit_code) {
    *out_exit_code = exit_code;
  }
  return true;
}

bool HasRegistryRunEntry() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kStartupRunSubkey, 0, KEY_READ, &key) !=
      ERROR_SUCCESS) {
    return false;
  }
  DWORD type = 0;
  DWORD size = 0;
  const LSTATUS st = RegQueryValueExW(key, kStartupValueName, nullptr, &type,
                                      nullptr, &size);
  RegCloseKey(key);
  return st == ERROR_SUCCESS && size > 0;
}

bool SetRegistryRunEntry(bool enabled) {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kStartupRunSubkey, 0, KEY_WRITE, &key) !=
      ERROR_SUCCESS) {
    return false;
  }
  bool ok = false;
  if (enabled) {
    const std::wstring exe = GetCurrentExePath();
    if (!exe.empty()) {
      const std::wstring val = L"\"" + exe + L"\"";
      const DWORD bytes =
          static_cast<DWORD>((val.size() + 1) * sizeof(wchar_t));
      ok = (RegSetValueExW(key, kStartupValueName, 0, REG_SZ,
                           reinterpret_cast<const BYTE*>(val.c_str()),
                           bytes) == ERROR_SUCCESS);
    }
  } else {
    const LSTATUS st = RegDeleteValueW(key, kStartupValueName);
    ok = (st == ERROR_SUCCESS || st == ERROR_FILE_NOT_FOUND);
  }
  RegCloseKey(key);
  return ok;
}

std::wstring EscapeXmlText(const std::wstring& input) {
  std::wstring out;
  out.reserve(input.size() + 16);
  for (wchar_t ch : input) {
    switch (ch) {
      case L'&':
        out += L"&amp;";
        break;
      case L'<':
        out += L"&lt;";
        break;
      case L'>':
        out += L"&gt;";
        break;
      case L'"':
        out += L"&quot;";
        break;
      case L'\'':
        out += L"&apos;";
        break;
      default:
        out.push_back(ch);
        break;
    }
  }
  return out;
}

std::wstring GetCurrentUserSidString() {
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token) || !token) {
    return {};
  }
  DWORD len = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &len);
  std::wstring sid_str;
  if (len > 0) {
    std::vector<uint8_t> buf(len);
    if (GetTokenInformation(token, TokenUser, buf.data(), len, &len)) {
      const auto* user = reinterpret_cast<const TOKEN_USER*>(buf.data());
      LPWSTR raw_sid = nullptr;
      if (user->User.Sid && ConvertSidToStringSidW(user->User.Sid, &raw_sid) &&
          raw_sid) {
        sid_str.assign(raw_sid);
        LocalFree(raw_sid);
      }
    }
  }
  CloseHandle(token);
  return sid_str;
}

void QueryScheduledTaskState(bool* out_exists, bool* out_highest) {
  if (out_exists) *out_exists = false;
  if (out_highest) *out_highest = false;

  // Fast <0.1ms registry pre-check in TaskCache so non-existent tasks avoid
  // COM activation completely.
  HKEY key = nullptr;
  const std::wstring tree_path =
      std::wstring(L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\"
                   L"Schedule\\TaskCache\\Tree\\") +
      kScheduledTaskName;
  const LSTATUS st = RegOpenKeyExW(
      HKEY_LOCAL_MACHINE, tree_path.c_str(), 0,
      KEY_READ | KEY_WOW64_64KEY, &key);
  bool registry_confirmed = false;
  if (st == ERROR_SUCCESS) {
    RegCloseKey(key);
    registry_confirmed = true;
  } else if (st == ERROR_FILE_NOT_FOUND || st == ERROR_PATH_NOT_FOUND) {
    return;
  }

  // Query Task Scheduler 2.0 COM for exact existence and RunLevel.
  const HRESULT co_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool should_uninit = (co_hr == S_OK || co_hr == S_FALSE);
  bool com_resolved = false;

  if (SUCCEEDED(co_hr) || co_hr == RPC_E_CHANGED_MODE) {
    Microsoft::WRL::ComPtr<ITaskService> service;
    if (SUCCEEDED(CoCreateInstance(CLSID_TaskScheduler, nullptr,
                                   CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&service))) &&
        service) {
      VARIANT empty;
      VariantInit(&empty);
      if (SUCCEEDED(service->Connect(empty, empty, empty, empty))) {
        BSTR root_path = SysAllocString(L"\\");
        Microsoft::WRL::ComPtr<ITaskFolder> root_folder;
        if (root_path &&
            SUCCEEDED(service->GetFolder(root_path, &root_folder)) &&
            root_folder) {
          BSTR task_name = SysAllocString(kScheduledTaskName);
          Microsoft::WRL::ComPtr<IRegisteredTask> reg_task;
          const HRESULT get_hr =
              task_name ? root_folder->GetTask(task_name, &reg_task) : E_FAIL;
          if (task_name) SysFreeString(task_name);

          if (SUCCEEDED(get_hr) && reg_task) {
            if (out_exists) *out_exists = true;
            Microsoft::WRL::ComPtr<ITaskDefinition> def;
            Microsoft::WRL::ComPtr<IPrincipal> principal;
            TASK_RUNLEVEL_TYPE run_level = TASK_RUNLEVEL_LUA;
            if (SUCCEEDED(reg_task->get_Definition(&def)) && def &&
                SUCCEEDED(def->get_Principal(&principal)) && principal &&
                SUCCEEDED(principal->get_RunLevel(&run_level))) {
              if (out_highest) {
                *out_highest = (run_level == TASK_RUNLEVEL_HIGHEST);
              }
            }
            com_resolved = true;
          } else if (get_hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND) ||
                     get_hr == HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND)) {
            if (out_exists) *out_exists = false;
            if (out_highest) *out_highest = false;
            com_resolved = true;
          } else if (get_hr == E_ACCESSDENIED && registry_confirmed) {
            // Admin-created HighestAvailable task unreadable from Medium IL.
            if (out_exists) *out_exists = true;
            if (out_highest) *out_highest = true;
            com_resolved = true;
          }
        }
        if (root_path) SysFreeString(root_path);
      }
    }
  }

  if (should_uninit) {
    CoUninitialize();
  }

  if (!com_resolved && registry_confirmed) {
    if (out_exists) *out_exists = true;
  }
}

bool HasScheduledTaskEntry() {
  bool exists = false;
  QueryScheduledTaskState(&exists, nullptr);
  return exists;
}

bool WriteUtf16LeFile(const std::wstring& path, const std::wstring& content) {
  HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }
  const uint16_t bom = 0xFEFFu;
  DWORD written = 0;
  BOOL ok = WriteFile(file, &bom, sizeof(bom), &written, nullptr);
  if (ok && !content.empty()) {
    const DWORD bytes =
        static_cast<DWORD>(content.size() * sizeof(wchar_t));
    ok = WriteFile(file, content.data(), bytes, &written, nullptr) &&
         written == bytes;
  }
  CloseHandle(file);
  if (!ok) {
    DeleteFileW(path.c_str());
  }
  return ok != FALSE;
}

bool SetScheduledTaskEntry(bool enabled, bool run_elevated) {
  if (enabled) {
    const std::wstring exe = GetCurrentExePath();
    if (exe.empty()) {
      return false;
    }
    const std::wstring sid = GetCurrentUserSidString();
    const size_t slash = exe.find_last_of(L"\\/");
    const std::wstring work_dir =
        (slash == std::wstring::npos) ? L"" : exe.substr(0, slash);

    // Build a clean Task Scheduler 1.2 XML definition so laptops on battery
    // still auto-start and Windows never kills the taskbar after 72 hours.
    const std::wstring run_level =
        run_elevated ? L"HighestAvailable" : L"LeastPrivilege";
    std::wstring xml;
    xml.reserve(1600);
    xml += L"<?xml version=\"1.0\" encoding=\"UTF-16\"?>\r\n";
    xml += L"<Task version=\"1.2\" "
           L"xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">\r\n";
    xml += L"  <RegistrationInfo>\r\n";
    xml += L"    <Description>Liquid Glass Bar Logon Launcher</Description>\r\n";
    xml += L"  </RegistrationInfo>\r\n";
    xml += L"  <Triggers>\r\n";
    xml += L"    <LogonTrigger>\r\n";
    xml += L"      <Enabled>true</Enabled>\r\n";
    if (!sid.empty()) {
      xml += L"      <UserId>" + EscapeXmlText(sid) + L"</UserId>\r\n";
    }
    xml += L"    </LogonTrigger>\r\n";
    xml += L"  </Triggers>\r\n";
    xml += L"  <Principals>\r\n";
    xml += L"    <Principal id=\"Author\">\r\n";
    if (!sid.empty()) {
      xml += L"      <UserId>" + EscapeXmlText(sid) + L"</UserId>\r\n";
    }
    xml += L"      <LogonType>InteractiveToken</LogonType>\r\n";
    xml += L"      <RunLevel>" + run_level + L"</RunLevel>\r\n";
    xml += L"    </Principal>\r\n";
    xml += L"  </Principals>\r\n";
    xml += L"  <Settings>\r\n";
    xml += L"    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>\r\n";
    xml += L"    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>\r\n";
    xml += L"    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>\r\n";
    xml += L"    <AllowHardTerminate>false</AllowHardTerminate>\r\n";
    xml += L"    <StartWhenAvailable>true</StartWhenAvailable>\r\n";
    xml += L"    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>\r\n";
    xml += L"    <IdleSettings>\r\n";
    xml += L"      <StopOnIdleEnd>false</StopOnIdleEnd>\r\n";
    xml += L"      <RestartOnIdle>false</RestartOnIdle>\r\n";
    xml += L"    </IdleSettings>\r\n";
    xml += L"    <AllowStartOnDemand>true</AllowStartOnDemand>\r\n";
    xml += L"    <Enabled>true</Enabled>\r\n";
    xml += L"    <Hidden>false</Hidden>\r\n";
    xml += L"    <RunOnlyIfIdle>false</RunOnlyIfIdle>\r\n";
    xml += L"    <WakeToRun>false</WakeToRun>\r\n";
    xml += L"    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>\r\n";
    xml += L"    <Priority>5</Priority>\r\n";
    xml += L"  </Settings>\r\n";
    xml += L"  <Actions Context=\"Author\">\r\n";
    xml += L"    <Exec>\r\n";
    xml += L"      <Command>" + EscapeXmlText(exe) + L"</Command>\r\n";
    if (!work_dir.empty()) {
      xml += L"      <WorkingDirectory>" + EscapeXmlText(work_dir) +
             L"</WorkingDirectory>\r\n";
    }
    xml += L"    </Exec>\r\n";
    xml += L"  </Actions>\r\n";
    xml += L"</Task>\r\n";

    const std::wstring xml_path = GetAppDataDir() + L"\\startup_task.xml";
    if (!WriteUtf16LeFile(xml_path, xml)) {
      return false;
    }

    const std::wstring params =
        std::wstring(L"/Create /F /TN \"") + kScheduledTaskName +
        L"\" /XML \"" + xml_path + L"\"";
    DWORD code = 1;
    bool ok = false;
    if (run_elevated && !process_elevation::IsCurrentProcessElevated()) {
      ok = RunElevatedHidden(L"schtasks.exe", params, &code) && code == 0;
    } else {
      ok = RunHiddenProcess(L"schtasks.exe " + params, &code) && code == 0;
      if (!ok) {
        ok = RunElevatedHidden(L"schtasks.exe", params, &code) && code == 0;
      }
    }
    DeleteFileW(xml_path.c_str());
    return ok;
  } else {
    if (!HasScheduledTaskEntry()) {
      return true;
    }
    const std::wstring params =
        std::wstring(L"/Delete /F /TN \"") + kScheduledTaskName + L"\"";
    DWORD code = 1;
    if (RunHiddenProcess(L"schtasks.exe " + params, &code) && code == 0) {
      return true;
    }
    return RunElevatedHidden(L"schtasks.exe", params, &code) && code == 0;
  }
}

std::string DetectActiveNetworkType(bool network_connected) {
  if (!network_connected) {
    return "none";
  }

  auto classify_if_type = [](IFTYPE type) -> const char* {
    if (type == IF_TYPE_IEEE80211) {
      return "wifi";
    }
    if (type == IF_TYPE_ETHERNET_CSMACD || type == IF_TYPE_GIGABITETHERNET ||
        type == IF_TYPE_FASTETHER || type == IF_TYPE_IEEE8023AD_LAG) {
      return "ethernet";
    }
    return nullptr;
  };

  // 1. Check the active default-route interface first.
  DWORD best_idx = 0;
  if (GetBestInterface(0x08080808u, &best_idx) == NO_ERROR && best_idx != 0) {
    MIB_IF_ROW2 row{};
    row.InterfaceIndex = best_idx;
    if (GetIfEntry2(&row) == NO_ERROR &&
        row.InterfaceAndOperStatusFlags.HardwareInterface &&
        !row.InterfaceAndOperStatusFlags.FilterInterface) {
      if (const char* kind = classify_if_type(row.Type)) {
        return kind;
      }
    }
  }

  // 2. Fallback when VPN / TUN virtual adapter owns the default route: inspect
  // connected physical NICs (prefer Ethernet over Wi-Fi, matching Windows 11).
  PMIB_IF_TABLE2 table = nullptr;
  if (GetIfTable2(&table) == NO_ERROR && table) {
    bool has_ethernet = false;
    bool has_wifi = false;
    for (ULONG i = 0; i < table->NumEntries; ++i) {
      const MIB_IF_ROW2& r = table->Table[i];
      if (r.OperStatus != IfOperStatusUp ||
          r.MediaConnectState != MediaConnectStateConnected ||
          !r.InterfaceAndOperStatusFlags.HardwareInterface ||
          r.InterfaceAndOperStatusFlags.FilterInterface) {
        continue;
      }
      if (const char* kind = classify_if_type(r.Type)) {
        if (std::strcmp(kind, "ethernet") == 0) {
          has_ethernet = true;
        } else if (std::strcmp(kind, "wifi") == 0) {
          has_wifi = true;
        }
      }
    }
    FreeMibTable(table);
    if (has_ethernet) return "ethernet";
    if (has_wifi) return "wifi";
  }

  return "wifi";
}

void RestoreTaskbarWindowsImpl(bool force = false) {
  const bool was_hidden = g_native_taskbar_hidden.exchange(false);
  const bool had_saved_style = g_has_saved_primary_exstyle.exchange(false);
  if (!force && !was_hidden && !had_saved_style) {
    return;
  }

  if (HWND primary = TrayProxy::FindRealExplorerTrayWnd()) {
    SetWindowRgn(primary, nullptr, TRUE);
    const LONG_PTR current_ex = GetWindowLongPtrW(primary, GWL_EXSTYLE);
    BYTE current_alpha = 255;
    DWORD current_lwa_flags = 0;
    const bool has_lwa =
        (current_ex & WS_EX_LAYERED) != 0 &&
        GetLayeredWindowAttributes(primary, nullptr, &current_alpha,
                                   &current_lwa_flags) != FALSE;
    if ((current_ex & WS_EX_LAYERED) != 0) {
      SetLayeredWindowAttributes(primary, 0, 255, LWA_ALPHA);
    }

    if (had_saved_style) {
      // Never re-apply a stale WS_EX_TRANSPARENT flag.
      LONG_PTR restored_ex = g_saved_primary_exstyle.load() &
                             ~static_cast<LONG_PTR>(WS_EX_TRANSPARENT);
      SetWindowLongPtrW(primary, GWL_EXSTYLE, restored_ex);
    } else {
      LONG_PTR cleaned_ex =
          current_ex & ~static_cast<LONG_PTR>(WS_EX_TRANSPARENT);
      // If a prior crash/hide left Shell_TrayWnd layered with alpha=0, strip
      // WS_EX_LAYERED as well so Windows 11 restores stock taskbar hit-testing.
      if (has_lwa && (current_lwa_flags & LWA_ALPHA) != 0 &&
          current_alpha < 255) {
        cleaned_ex &= ~static_cast<LONG_PTR>(WS_EX_LAYERED);
      }
      SetWindowLongPtrW(primary, GWL_EXSTYLE, cleaned_ex);
    }
    SetWindowPos(primary, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                     SWP_FRAMECHANGED);
    ShowWindow(primary, SW_SHOWNA);
    RedrawWindow(primary, nullptr, nullptr,
                 RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
  }

  HWND secondary = nullptr;
  while ((secondary = FindWindowExW(nullptr, secondary,
                                    L"Shell_SecondaryTrayWnd", nullptr)) !=
         nullptr) {
    SetWindowRgn(secondary, nullptr, TRUE);
    ShowWindow(secondary, SW_SHOWNA);
    RedrawWindow(secondary, nullptr, nullptr,
                 RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
  }
}

void WriteCrashDiagnostics(EXCEPTION_POINTERS* info) {
  if (!info || !info->ExceptionRecord) {
    return;
  }

  const std::wstring dir = GetAppDataDir();
  const std::wstring dmp_path = dir + L"\\crash.dmp";
  const std::wstring log_path = dir + L"\\crash.log";

  HANDLE dmp_file = CreateFileW(dmp_path.c_str(), GENERIC_WRITE, 0, nullptr,
                                CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (dmp_file != INVALID_HANDLE_VALUE) {
    MINIDUMP_EXCEPTION_INFORMATION mdei{};
    mdei.ThreadId = GetCurrentThreadId();
    mdei.ExceptionPointers = info;
    mdei.ClientPointers = FALSE;
    MiniDumpWriteDump(GetCurrentProcess(), GetCurrentProcessId(), dmp_file,
                      MiniDumpNormal, &mdei, nullptr, nullptr);
    CloseHandle(dmp_file);
  }

  HANDLE log_file = CreateFileW(log_path.c_str(), GENERIC_WRITE, FILE_SHARE_READ,
                                nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL,
                                nullptr);
  if (log_file == INVALID_HANDLE_VALUE) {
    return;
  }

  auto write_str = [log_file](const std::string& s) {
    DWORD written = 0;
    WriteFile(log_file, s.data(), static_cast<DWORD>(s.size()), &written,
              nullptr);
  };

  auto format_addr = [](DWORD64 addr) -> std::string {
    char line[512] = {};
    HMODULE mod = nullptr;
    if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                               GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                           reinterpret_cast<LPCSTR>(static_cast<uintptr_t>(addr)),
                           &mod) &&
        mod) {
      char path[MAX_PATH] = {};
      DWORD len = GetModuleFileNameA(mod, path, ARRAYSIZE(path));
      const char* base_name = path;
      if (len > 0) {
        for (DWORD i = len; i > 0; --i) {
          if (path[i - 1] == '\\' || path[i - 1] == '/') {
            base_name = path + i;
            break;
          }
        }
      }
      const DWORD64 rva = addr - reinterpret_cast<DWORD64>(mod);
      std::snprintf(line, sizeof(line), "0x%016llX (%s+0x%llX)",
                    static_cast<unsigned long long>(addr), base_name,
                    static_cast<unsigned long long>(rva));
    } else {
      std::snprintf(line, sizeof(line), "0x%016llX (<unknown>)",
                    static_cast<unsigned long long>(addr));
    }
    return std::string(line);
  };

  SYSTEMTIME st{};
  GetLocalTime(&st);

  char header[1024] = {};
  const auto* rec = info->ExceptionRecord;
  std::snprintf(
      header, sizeof(header),
      "LiquidGlassTaskbar Crash Report\r\n"
      "Time: %04u-%02u-%02u %02u:%02u:%02u.%03u\r\n"
      "PID: %lu, TID: %lu, Elevated: %d\r\n"
      "ExceptionCode: 0x%08lX, Flags: 0x%08lX\r\n"
      "ExceptionAddress: %s\r\n"
      "NumParams: %lu, Param0: 0x%llX, Param1: 0x%llX\r\n"
      "Stack Trace:\r\n",
      st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond,
      st.wMilliseconds, GetCurrentProcessId(), GetCurrentThreadId(),
      process_elevation::IsCurrentProcessElevated() ? 1 : 0,
      rec->ExceptionCode, rec->ExceptionFlags,
      format_addr(reinterpret_cast<DWORD64>(rec->ExceptionAddress)).c_str(),
      rec->NumberParameters,
      rec->NumberParameters > 0
          ? static_cast<unsigned long long>(rec->ExceptionInformation[0])
          : 0ULL,
      rec->NumberParameters > 1
          ? static_cast<unsigned long long>(rec->ExceptionInformation[1])
          : 0ULL);
  write_str(header);

#ifdef _M_AMD64
  if (info->ContextRecord) {
    HANDLE process = GetCurrentProcess();
    HANDLE thread = GetCurrentThread();
    SymInitialize(process, nullptr, TRUE);

    CONTEXT ctx = *info->ContextRecord;
    STACKFRAME64 frame{};
    frame.AddrPC.Offset = ctx.Rip;
    frame.AddrPC.Mode = AddrModeFlat;
    frame.AddrFrame.Offset = ctx.Rbp;
    frame.AddrFrame.Mode = AddrModeFlat;
    frame.AddrStack.Offset = ctx.Rsp;
    frame.AddrStack.Mode = AddrModeFlat;

    for (int i = 0; i < 32; ++i) {
      if (!StackWalk64(IMAGE_FILE_MACHINE_AMD64, process, thread, &frame, &ctx,
                       nullptr, SymFunctionTableAccess64, SymGetModuleBase64,
                       nullptr) ||
          frame.AddrPC.Offset == 0) {
        break;
      }
      char line[600] = {};
      std::snprintf(line, sizeof(line), "  #%02d %s\r\n", i,
                    format_addr(frame.AddrPC.Offset).c_str());
      write_str(line);
    }

    SymCleanup(process);
  }
#endif

  CloseHandle(log_file);
}

void __cdecl OnAtExitRestoreTaskbar() {
  if (!g_suppress_restore_on_exit.load(std::memory_order_acquire)) {
    RestoreTaskbarWindowsImpl();
  }
}

LONG WINAPI OnUnhandledExceptionRestoreTaskbar(EXCEPTION_POINTERS* info) {
  RestoreTaskbarWindowsImpl();
  if (!g_handling_crash.exchange(true)) {
    WriteCrashDiagnostics(info);
  }
  if (g_prev_exception_filter) {
    return g_prev_exception_filter(info);
  }
  return EXCEPTION_CONTINUE_SEARCH;
}

void OnCppTerminate() {
  std::string what_msg = "std::terminate called";
  if (auto ex = std::current_exception()) {
    try {
      std::rethrow_exception(ex);
    } catch (const std::exception& e) {
      what_msg = std::string("std::terminate: ") + e.what();
    } catch (...) {
      what_msg = "std::terminate: unknown C++ exception";
    }
  }
  process_elevation::LogRelaunchEvent(what_msg);
  RestoreTaskbarWindowsImpl();
  // Raise a non-continuable exception so the unhandled filter writes a dump.
  RaiseException(0xE04C4754u, EXCEPTION_NONCONTINUABLE, 0, nullptr);
  std::abort();
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) {
    return {};
  }
  int len = WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                static_cast<int>(wide.size()), nullptr, 0,
                                nullptr, nullptr);
  if (len <= 0) {
    return {};
  }
  std::string out(static_cast<size_t>(len), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      out.data(), len, nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return {};
  }
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) {
    return {};
  }
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

std::wstring GetWindowClassNameStr(HWND hwnd) {
  wchar_t buf[256] = {};
  int len = GetClassNameW(hwnd, buf, ARRAYSIZE(buf));
  if (len <= 0) {
    return {};
  }
  return std::wstring(buf, static_cast<size_t>(len));
}

std::wstring GetWindowTitleStr(HWND hwnd) {
  int len = GetWindowTextLengthW(hwnd);
  if (len <= 0) {
    return {};
  }
  std::wstring buf(static_cast<size_t>(len) + 1, L'\0');
  int copied = GetWindowTextW(hwnd, buf.data(), len + 1);
  if (copied <= 0) {
    return {};
  }
  buf.resize(static_cast<size_t>(copied));
  return buf;
}

std::wstring ToLowerStr(std::wstring s) {
  for (wchar_t& ch : s) {
    ch = static_cast<wchar_t>(std::towlower(ch));
  }
  return s;
}

std::wstring GetProcessFullPathByPid(DWORD pid) {
  if (pid == 0) {
    return {};
  }
  HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!proc) {
    return {};
  }
  wchar_t path[MAX_PATH] = {};
  DWORD sz = ARRAYSIZE(path);
  std::wstring result;
  if (QueryFullProcessImageNameW(proc, 0, path, &sz) && sz > 0) {
    result.assign(path, sz);
  }
  CloseHandle(proc);
  return result;
}

std::wstring GetWindowExecutablePath(HWND hwnd) {
  DWORD pid = 0;
  GetWindowThreadProcessId(hwnd, &pid);
  std::wstring path = GetProcessFullPathByPid(pid);

  // Unwrap UWP ApplicationFrameHost to the hosted CoreWindow process if found.
  const std::wstring lower = ToLowerStr(path);
  if (lower.size() >= 24 &&
      lower.compare(lower.size() - 24, 24, L"applicationframehost.exe") == 0) {
    struct ChildSearch {
      DWORD host_pid;
      DWORD child_pid;
    } cs{pid, 0};
    EnumChildWindows(
        hwnd,
        [](HWND child, LPARAM lparam) -> BOOL {
          auto* s = reinterpret_cast<ChildSearch*>(lparam);
          DWORD cpid = 0;
          GetWindowThreadProcessId(child, &cpid);
          if (cpid != 0 && cpid != s->host_pid) {
            s->child_pid = cpid;
            return FALSE;
          }
          return TRUE;
        },
        reinterpret_cast<LPARAM>(&cs));
    if (cs.child_pid != 0) {
      std::wstring real_path = GetProcessFullPathByPid(cs.child_pid);
      if (!real_path.empty()) {
        return real_path;
      }
    }
  }
  return path;
}

std::wstring GetProcessExeLower(HWND hwnd) {
  std::wstring full = GetWindowExecutablePath(hwnd);
  if (full.empty()) {
    return {};
  }
  size_t pos = full.find_last_of(L"\\/");
  return ToLowerStr(pos == std::wstring::npos ? full : full.substr(pos + 1));
}

// Inline PKEY_AppUserModel_ID so no extra propsys.lib linkage is required.
constexpr PROPERTYKEY kPkeyAppUserModelId = {
    {0x9F4C2855,
     0x9F79,
     0x4B39,
     {0xA8, 0xD0, 0xE1, 0xD4, 0x2D, 0xE1, 0xD5, 0xF3}},
    5};

std::wstring GetWindowAppUserModelId(HWND hwnd) {
  if (!hwnd || !IsWindow(hwnd)) {
    return {};
  }
  Microsoft::WRL::ComPtr<IPropertyStore> store;
  if (FAILED(SHGetPropertyStoreForWindow(hwnd, IID_PPV_ARGS(&store))) ||
      !store) {
    return {};
  }
  PROPVARIANT pv;
  PropVariantInit(&pv);
  std::wstring result;
  if (SUCCEEDED(store->GetValue(kPkeyAppUserModelId, &pv))) {
    if (pv.vt == VT_LPWSTR && pv.pwszVal && pv.pwszVal[0] != L'\0') {
      result.assign(pv.pwszVal);
    }
    PropVariantClear(&pv);
  }
  return result;
}

std::wstring BuildWindowGroupKey(HWND hwnd,
                                 const std::wstring& exe_lower,
                                 std::wstring* out_aumid_lower = nullptr) {
  const std::wstring aumid = GetWindowAppUserModelId(hwnd);
  const std::wstring aumid_lower = ToLowerStr(aumid);
  if (out_aumid_lower) {
    *out_aumid_lower = aumid_lower;
  }
  if (!aumid_lower.empty()) {
    return L"aumid:" + aumid_lower;
  }
  if (!exe_lower.empty()) {
    return L"exe:" + exe_lower;
  }
  return L"hwnd:" +
         std::to_wstring(reinterpret_cast<uintptr_t>(hwnd));
}

bool IsLikelyWebAppAumid(const std::wstring& aumid_lower) {
  return aumid_lower.find(L"._crx_") != std::wstring::npos ||
         aumid_lower.find(L"webapp") != std::wstring::npos ||
         aumid_lower.find(L"pwa") != std::wstring::npos;
}

bool IsPackagedOrHostPinExe(const std::wstring& exe_lower,
                            const std::wstring& aumid) {
  if (aumid.find(L'!') != std::wstring::npos) {
    return true;
  }
  if (exe_lower.empty()) {
    return false;
  }
  if (exe_lower.find(L"\\windowsapps\\") != std::wstring::npos) {
    return true;
  }
  const size_t slash = exe_lower.find_last_of(L"\\/");
  const std::wstring file =
      (slash == std::wstring::npos) ? exe_lower : exe_lower.substr(slash + 1);
  return file == L"applicationframehost.exe" || file == L"systemsettings.exe";
}

std::wstring ResolveAppsFolderDisplayName(const std::wstring& aumid) {
  if (aumid.empty()) {
    return {};
  }
  Microsoft::WRL::ComPtr<IShellItem> item;
  if (FAILED(SHCreateItemInKnownFolder(FOLDERID_AppsFolder, 0, aumid.c_str(),
                                       IID_PPV_ARGS(&item))) ||
      !item) {
    return {};
  }
  PWSTR raw_name = nullptr;
  std::wstring result;
  if (SUCCEEDED(item->GetDisplayName(SIGDN_NORMALDISPLAY, &raw_name)) &&
      raw_name) {
    result.assign(raw_name);
    CoTaskMemFree(raw_name);
  }
  return result;
}

bool IsWindowCloaked(HWND hwnd) {
  DWORD cloaked = 0;
  if (SUCCEEDED(DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked,
                                      sizeof(cloaked)))) {
    return cloaked != 0;
  }
  return false;
}

constexpr ULONG_PTR kInjectedKeyTag = 0x4C47544Bu;

void SendKeyStroke(WORD vk, bool key_up) {
  INPUT input{};
  input.type = INPUT_KEYBOARD;
  input.ki.wVk = vk;
  input.ki.dwFlags = key_up ? KEYEVENTF_KEYUP : 0;
  input.ki.dwExtraInfo = kInjectedKeyTag;
  SendInput(1, &input, sizeof(INPUT));
}

void InjectWinSuppressDummyKey() {
  INPUT inputs[2] = {};
  inputs[0].type = INPUT_KEYBOARD;
  inputs[0].ki.wVk = 0xE8;
  inputs[0].ki.dwExtraInfo = kInjectedKeyTag;
  inputs[1].type = INPUT_KEYBOARD;
  inputs[1].ki.wVk = 0xE8;
  inputs[1].ki.dwFlags = KEYEVENTF_KEYUP;
  inputs[1].ki.dwExtraInfo = kInjectedKeyTag;
  SendInput(2, inputs, sizeof(INPUT));
}

void SendWinCombo(WORD vk) {
  INPUT inputs[4] = {};
  inputs[0].type = INPUT_KEYBOARD;
  inputs[0].ki.wVk = VK_LWIN;
  inputs[0].ki.dwExtraInfo = kInjectedKeyTag;
  inputs[1].type = INPUT_KEYBOARD;
  inputs[1].ki.wVk = vk;
  inputs[1].ki.dwExtraInfo = kInjectedKeyTag;
  inputs[2].type = INPUT_KEYBOARD;
  inputs[2].ki.wVk = vk;
  inputs[2].ki.dwFlags = KEYEVENTF_KEYUP;
  inputs[2].ki.dwExtraInfo = kInjectedKeyTag;
  inputs[3].type = INPUT_KEYBOARD;
  inputs[3].ki.wVk = VK_LWIN;
  inputs[3].ki.dwFlags = KEYEVENTF_KEYUP;
  inputs[3].ki.dwExtraInfo = kInjectedKeyTag;
  SendInput(4, inputs, sizeof(INPUT));
}

// Runs strictly on an MTA background worker thread so synchronous out-of-proc
// UIA calls never block or re-enter the Flutter STA UI thread.
bool InvokeTrayChevronUiaOnMtaThread() {
  HWND tray = TrayProxy::FindRealExplorerTrayWnd();
  if (!tray) {
    return false;
  }

  Microsoft::WRL::ComPtr<IUIAutomation> uia;
  if (FAILED(CoCreateInstance(CLSID_CUIAutomation, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&uia))) ||
      !uia) {
    return false;
  }

  Microsoft::WRL::ComPtr<IUIAutomationElement> root;
  if (FAILED(uia->ElementFromHandle(tray, &root)) || !root) {
    return false;
  }

  VARIANT btn_var;
  VariantInit(&btn_var);
  btn_var.vt = VT_I4;
  btn_var.lVal = UIA_ButtonControlTypeId;
  Microsoft::WRL::ComPtr<IUIAutomationCondition> cond;
  if (FAILED(uia->CreatePropertyCondition(UIA_ControlTypePropertyId, btn_var,
                                          &cond)) ||
      !cond) {
    VariantClear(&btn_var);
    return false;
  }
  VariantClear(&btn_var);

  Microsoft::WRL::ComPtr<IUIAutomationElementArray> buttons;
  if (FAILED(root->FindAll(TreeScope_Descendants, cond.Get(), &buttons)) ||
      !buttons) {
    return false;
  }

  int count = 0;
  buttons->get_Length(&count);
  for (int i = 0; i < count; ++i) {
    Microsoft::WRL::ComPtr<IUIAutomationElement> elem;
    if (FAILED(buttons->GetElement(i, &elem)) || !elem) {
      continue;
    }

    BSTR cls_bstr = nullptr;
    BSTR auto_bstr = nullptr;
    BSTR name_bstr = nullptr;
    elem->get_CurrentClassName(&cls_bstr);
    elem->get_CurrentAutomationId(&auto_bstr);
    elem->get_CurrentName(&name_bstr);

    std::wstring cls = cls_bstr ? ToLowerStr(cls_bstr) : L"";
    std::wstring auto_id = auto_bstr ? ToLowerStr(auto_bstr) : L"";
    std::wstring name = name_bstr ? ToLowerStr(name_bstr) : L"";

    if (cls_bstr) SysFreeString(cls_bstr);
    if (auto_bstr) SysFreeString(auto_bstr);
    if (name_bstr) SysFreeString(name_bstr);

    const bool is_chevron =
        (cls.find(L"chevron") != std::wstring::npos) ||
        (auto_id == L"systemtrayicon" &&
         (name.find(L"隐藏") != std::wstring::npos ||
          name.find(L"hidden") != std::wstring::npos ||
          name.find(L"overflow") != std::wstring::npos)) ||
        (name.find(L"显示隐藏的图标") != std::wstring::npos) ||
        (name.find(L"show hidden icons") != std::wstring::npos);

    if (!is_chevron) {
      continue;
    }

    Microsoft::WRL::ComPtr<IUIAutomationInvokePattern> invoke;
    if (SUCCEEDED(elem->GetCurrentPatternAs(UIA_InvokePatternId,
                                            IID_PPV_ARGS(&invoke))) &&
        invoke) {
      if (SUCCEEDED(invoke->Invoke())) {
        return true;
      }
    }
  }
  return false;
}

bool ExtractInt64Arg(const flutter::EncodableMap* args,
                     const char* key,
                     int64_t* out) {
  if (!args) {
    return false;
  }
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return false;
  }
  if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
    *out = *v64;
    return true;
  }
  if (const auto* v32 = std::get_if<int32_t>(&it->second)) {
    *out = static_cast<int64_t>(*v32);
    return true;
  }
  return false;
}

bool ExtractDoubleArg(const flutter::EncodableMap* args,
                      const char* key,
                      double* out) {
  if (!args) {
    return false;
  }
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return false;
  }
  if (const auto* d = std::get_if<double>(&it->second)) {
    *out = *d;
    return true;
  }
  if (const auto* i32 = std::get_if<int32_t>(&it->second)) {
    *out = static_cast<double>(*i32);
    return true;
  }
  if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
    *out = static_cast<double>(*i64);
    return true;
  }
  return false;
}

}  // namespace

TaskbarShell* TaskbarShell::active_instance_ = nullptr;

TaskbarShell::~TaskbarShell() {
  Shutdown();
}

void TaskbarShell::InstallCrashHandlers() {
  static std::atomic<bool> installed{false};
  if (installed.exchange(true)) {
    return;
  }
  std::atexit(OnAtExitRestoreTaskbar);
  if (!g_prev_exception_filter) {
    g_prev_exception_filter =
        SetUnhandledExceptionFilter(OnUnhandledExceptionRestoreTaskbar);
  }
  std::set_terminate(OnCppTerminate);
}

void TaskbarShell::RestoreNativeTaskbar(bool force) {
  RestoreTaskbarWindowsImpl(force);
}

bool TaskbarShell::ShouldSuppressRestoreOnExit() {
  return g_suppress_restore_on_exit.load(std::memory_order_acquire);
}

void TaskbarShell::SetSuppressRestoreOnExit(bool suppress) {
  g_suppress_restore_on_exit.store(suppress, std::memory_order_release);
}

flutter::EncodableMap TaskbarShell::QueryStartupStatus() {
  bool has_task = false;
  bool task_highest = false;
  QueryScheduledTaskState(&has_task, &task_highest);
  const bool has_reg = HasRegistryRunEntry();
  bool taskbar_running = false;
  const bool taskbar_elevated = process_elevation::QueryWindowElevation(
      kTaskbarWindowTitle, kWmQueryElevated, &taskbar_running);

  flutter::EncodableMap map;
  map[flutter::EncodableValue("enabled")] =
      flutter::EncodableValue(has_task || has_reg);
  map[flutter::EncodableValue("useScheduledTask")] =
      flutter::EncodableValue(has_task);
  map[flutter::EncodableValue("runElevated")] =
      flutter::EncodableValue(has_task && task_highest);
  map[flutter::EncodableValue("isElevated")] =
      flutter::EncodableValue(taskbar_elevated);
  map[flutter::EncodableValue("taskbarRunning")] =
      flutter::EncodableValue(taskbar_running);
  map[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
  return map;
}

flutter::EncodableMap TaskbarShell::ApplyStartupSettings(
    bool enabled,
    bool use_scheduled_task,
    bool run_elevated) {
  bool ok = true;
  if (!enabled) {
    ok = SetRegistryRunEntry(false) && SetScheduledTaskEntry(false, false);
  } else if (use_scheduled_task || run_elevated) {
    ok = SetScheduledTaskEntry(true, run_elevated);
    if (ok) {
      SetRegistryRunEntry(false);
    }
  } else {
    ok = SetRegistryRunEntry(true);
    if (ok) {
      SetScheduledTaskEntry(false, false);
    }
  }

  flutter::EncodableMap res = QueryStartupStatus();
  res[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
  return res;
}

std::string TaskbarShell::LoadConfigJson() {
  std::wstring path = GetConfigFilePath();
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                            nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                            nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return {};
  }
  LARGE_INTEGER size{};
  if (!GetFileSizeEx(file, &size) || size.QuadPart <= 0 ||
      size.QuadPart > 1024 * 1024) {
    CloseHandle(file);
    return {};
  }
  std::string out(static_cast<size_t>(size.QuadPart), '\0');
  DWORD read_bytes = 0;
  BOOL ok = ReadFile(file, out.data(), static_cast<DWORD>(out.size()),
                     &read_bytes, nullptr);
  CloseHandle(file);
  if (!ok) {
    return {};
  }
  out.resize(read_bytes);
  return out;
}

bool TaskbarShell::SaveConfigJson(const std::string& json) {
  if (json.empty() || json.size() > 1024 * 1024) {
    return false;
  }
  std::wstring path = GetConfigFilePath();
  std::wstring tmp_path = path + L".tmp";
  HANDLE file = CreateFileW(tmp_path.c_str(), GENERIC_WRITE, 0, nullptr,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }
  DWORD written = 0;
  BOOL ok = WriteFile(file, json.data(), static_cast<DWORD>(json.size()),
                      &written, nullptr);
  CloseHandle(file);
  if (!ok || written != json.size()) {
    DeleteFileW(tmp_path.c_str());
    return false;
  }
  return MoveFileExW(tmp_path.c_str(), path.c_str(),
                     MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
}

bool TaskbarShell::Initialize(flutter::FlutterEngine* engine,
                              FlutterDesktopTextureRegistrarRef tex_registrar,
                              HWND hwnd,
                              DesktopCapture* capture) {
  if (!engine || !hwnd || !capture) {
    return false;
  }

  shutting_down_.store(false, std::memory_order_release);
  g_suppress_restore_on_exit.store(false, std::memory_order_release);
  engine_ = engine;
  self_hwnd_ = hwnd;
  tex_registrar_ = tex_registrar;
  capture_ = capture;
  active_instance_ = this;

  ChangeWindowMessageFilterEx(self_hwnd_, WM_COPYDATA, MSGFLT_ALLOW, nullptr);
  ChangeWindowMessageFilterEx(self_hwnd_, kWmQueryElevated, MSGFLT_ALLOW,
                              nullptr);

  InstallCrashHandlers();

  CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                   IID_PPV_ARGS(&wic_factory_));
  InitIconAtlas();
  InitStartMenuAtlas();
  LoadPinnedApps();
  LoadStartPinnedEntries();
  {
    const shell_panels::UserDisplayInfo user_info =
        shell_panels::QueryCurrentUserDisplayInfo();
    cached_user_name_ = WideToUtf8(
        user_info.display_name.empty() ? user_info.account_name
                                       : user_info.display_name);
    cached_avatar_path_ = WideToUtf8(user_info.avatar_path);
  }
  tooltip_.Initialize();

  if (capture_) {
    capture_->SetBackendFallbackNotify(self_hwnd_, kWmCaptureBackendChanged);
    std::vector<HWND> excluded;
    if (self_hwnd_) excluded.push_back(self_hwnd_);
    if (tooltip_.GetHandle()) excluded.push_back(tooltip_.GetHandle());
    capture_->SetExcludedWindows(excluded);
  }

  if (!engine->messenger()) {
    return false;
  }

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), "liquid_glass_taskbar/native",
      &flutter::StandardMethodCodec::GetInstance());

  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });

  HWND fg = GetForegroundWindow();
  if (fg && fg != self_hwnd_) {
    last_foreground_hwnd_ = fg;
  }

  std::string initial_json = LoadConfigJson();
  if (!initial_json.empty()) {
    ApplyLayoutConfigFromJson(initial_json, false);
  }

  // Always-on desktop integration behaviors (native taskbar hidden, flyout
  // alignment, and Liquid Glass system tray).
  align_system_flyouts_ = true;
  use_liquid_tray_ = true;

  StartStatusWorker();
  StartPanelWorker();
  StartStartMenuWorker();
  RegisterStartMenuWatchers();
  QueueStartMenuScan(false);
  everything_search_.Start(
      tex_registrar_, [this](EverythingSearchResult res) {
        if (shutting_down_.load(std::memory_order_acquire)) return;
        {
          std::lock_guard<std::mutex> lock(search_result_mutex_);
          staged_search_result_ = std::move(res);
          has_staged_search_result_ = true;
        }
        if (self_hwnd_ && !shutting_down_.load(std::memory_order_acquire)) {
          PostMessageW(self_hwnd_, kWmSearchResultsUpdated, 0, 0);
        }
      });
  SetUseLiquidTray(true);
  SetNativeTaskbarHidden(true);
  InstallWinEventHooks();
  InstallGlobalHotkeyHook();
  RegisterPowerAndSessionNotifications();
  LayoutFloatingWindow(false);
  UpdateDockState(true, false);
  UpdateCaptureActiveHeight();
  SetExcludeFromCapture(exclude_from_capture_);
  SetTimer(self_hwnd_, kFullscreenCheckTimerId, 500, nullptr);
  return true;
}

void TaskbarShell::Shutdown() {
  shutting_down_.store(true, std::memory_order_release);
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    if (panel_shutdown_flag_) {
      panel_shutdown_flag_->store(true, std::memory_order_release);
    }
  }
  ++reveal_callback_seq_;
  reveal_waiting_ = false;
  pending_overlay_reveal_ = false;
  pending_volume_reveal_ = false;
  pending_overlay_result_.reset();
  if (capture_) {
    capture_->ClearOverlayConsumeNotify();
  }
  tray_proxy_.Stop();
  tray_icon_slots_.clear();
  UnregisterPowerAndSessionNotifications();
  UnregisterStartMenuWatchers();
  UninstallGlobalHotkeyHook();
  UninstallContextMenuDismissHooks();
  UninstallFlyoutLocationHook();
  UninstallWinEventHooks();
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kWinEventTimerId);
    KillTimer(self_hwnd_, kFlyoutRepositionTimerId);
    KillTimer(self_hwnd_, kOverflowKeyTimerId);
    KillTimer(self_hwnd_, kOverflowWatchTimerId);
    KillTimer(self_hwnd_, kFullscreenCheckTimerId);
    KillTimer(self_hwnd_, kOverlayRevealTimerId);
    KillTimer(self_hwnd_, kOverlayRevealPresentTimerId);
    KillTimer(self_hwnd_, kOverlayCloseFallbackTimerId);
    KillTimer(self_hwnd_, kStartMenuRescanTimerId);
    KillTimer(self_hwnd_, kDockCheckTimerId);
    KillTimer(self_hwnd_, kDockMorphFallbackTimerId);
    KillTimer(self_hwnd_, kDockDragReleaseTimerId);
  }

  everything_search_.Stop();
  StopStartMenuWorker();
  StopPanelWorker();
  StopStatusWorker();
  if (overflow_thread_.joinable()) {
    overflow_thread_.join();
  }

  tooltip_.Shutdown();
  if (!g_suppress_restore_on_exit.load(std::memory_order_acquire)) {
    SetNativeTaskbarHidden(false);
    RestoreNativeTaskbar(true);
  }

  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
  ShutdownIconAtlas();
  ShutdownStartMenuAtlas();
  ClearWindowThumbnails();
  ordered_windows_.clear();
  group_last_active_hwnds_.clear();
  pinned_apps_.clear();
  start_pinned_entries_.clear();
  start_pin_icon_slots_.clear();
  icon_cache_.clear();
  window_meta_cache_.clear();
  start_menu_icon_slots_.clear();
  cached_start_apps_cache_.clear();
  cached_recent_apps_cache_.clear();
  winx_locked_hwnd_ = nullptr;
  wic_factory_.Reset();

  if (active_instance_ == this) {
    active_instance_ = nullptr;
  }
  engine_ = nullptr;
  self_hwnd_ = nullptr;
  tex_registrar_ = nullptr;
  capture_ = nullptr;
}

void TaskbarShell::StartStatusWorker() {
  StopStatusWorker();
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    status_worker_stop_ = false;
  }
  status_thread_ = std::thread(&TaskbarShell::StatusWorkerLoop, this);
}

void TaskbarShell::StopStatusWorker() {
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    status_worker_stop_ = true;
  }
  status_cv_.notify_all();
  if (status_thread_.joinable()) {
    status_thread_.join();
  }
}

void TaskbarShell::QueueVolumeDelta(double delta) {
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    if (has_pending_volume_set_) {
      pending_volume_set_ = std::clamp(pending_volume_set_ + delta, 0.0, 1.0);
    } else {
      pending_volume_delta_ += delta;
    }
  }
  status_cv_.notify_one();
}

void TaskbarShell::QueueVolumeSet(double value) {
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    has_pending_volume_set_ = true;
    pending_volume_set_ = std::clamp(value, 0.0, 1.0);
    pending_volume_delta_ = 0.0;
  }
  status_cv_.notify_one();
}

void TaskbarShell::QueueMuteToggle() {
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    pending_mute_toggle_ = !pending_mute_toggle_;
  }
  status_cv_.notify_one();
}

void TaskbarShell::StatusWorkerLoop() {
  const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool com_init = SUCCEEDED(com_hr);

  Microsoft::WRL::ComPtr<IMMDeviceEnumerator> enumerator;
  Microsoft::WRL::ComPtr<IMMDevice> cached_audio_device;
  Microsoft::WRL::ComPtr<IAudioEndpointVolume> cached_endpoint_vol;
  Microsoft::WRL::ComPtr<INetworkListManager> nlm;

  if (com_init) {
    CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                     CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&enumerator));
    CoCreateInstance(CLSID_NetworkListManager, nullptr, CLSCTX_ALL,
                     IID_PPV_ARGS(&nlm));
  }

  ULONGLONG last_audio_refresh_ms = 0;
  ULONGLONG last_update_check_ms = 0;
  bool cached_update_pending = false;
  bool have_prev_status = false;
  CachedSystemStatus prev_pushed{};

  while (true) {
    double vol_delta = 0.0;
    bool has_vol_set = false;
    double vol_set = 0.7;
    bool toggle_mute = false;
    {
      std::lock_guard<std::mutex> lock(status_mutex_);
      if (status_worker_stop_ ||
          shutting_down_.load(std::memory_order_acquire)) {
        break;
      }
      vol_delta = pending_volume_delta_;
      pending_volume_delta_ = 0.0;
      has_vol_set = has_pending_volume_set_;
      vol_set = pending_volume_set_;
      has_pending_volume_set_ = false;
      toggle_mute = pending_mute_toggle_;
      pending_mute_toggle_ = false;
    }

    const bool had_audio_action =
        has_vol_set || (std::abs(vol_delta) > 1e-4) || toggle_mute;

    // Sleep cleanly without COM/RPC/registry polling while screen is locked or off.
    if (!had_audio_action && power_paused_.load(std::memory_order_acquire)) {
      std::unique_lock<std::mutex> lock(status_mutex_);
      status_cv_.wait_for(lock, std::chrono::milliseconds(4000), [this]() {
        return status_worker_stop_ ||
               shutting_down_.load(std::memory_order_acquire) ||
               !power_paused_.load(std::memory_order_acquire) ||
               has_pending_volume_set_ ||
               std::abs(pending_volume_delta_) > 1e-4 || pending_mute_toggle_;
      });
      continue;
    }

    const ULONGLONG now_ms = GetTickCount64();
    double volume = prev_pushed.volume;
    bool muted = prev_pushed.muted;
    bool network_connected = prev_pushed.network_connected;

    if (enumerator) {
      // Reuse cached IAudioEndpointVolume across polls; refresh endpoint every
      // 20s or immediately if a call fails (e.g. headphones plugged/unplugged).
      const bool need_rebind =
          !cached_endpoint_vol || (now_ms - last_audio_refresh_ms) >= 20000;
      if (need_rebind) {
        cached_endpoint_vol.Reset();
        cached_audio_device.Reset();
        if (SUCCEEDED(enumerator->GetDefaultAudioEndpoint(
                eRender, eConsole, &cached_audio_device)) &&
            cached_audio_device) {
          cached_audio_device->Activate(__uuidof(IAudioEndpointVolume),
                                        CLSCTX_INPROC_SERVER, nullptr,
                                        &cached_endpoint_vol);
        }
        last_audio_refresh_ms = now_ms;
      }

      if (cached_endpoint_vol) {
        float scalar = 0.7f;
        BOOL is_muted = FALSE;
        const HRESULT hr_vol =
            cached_endpoint_vol->GetMasterVolumeLevelScalar(&scalar);
        const HRESULT hr_mute = cached_endpoint_vol->GetMute(&is_muted);
        if (FAILED(hr_vol) || FAILED(hr_mute)) {
          cached_endpoint_vol.Reset();
          cached_audio_device.Reset();
          last_audio_refresh_ms = 0;
        } else {
          volume = std::clamp(static_cast<double>(scalar), 0.0, 1.0);
          muted = (is_muted != FALSE);

          if (has_vol_set || std::abs(vol_delta) > 1e-4) {
            const double target_vol =
                has_vol_set ? std::clamp(vol_set, 0.0, 1.0)
                            : std::clamp(volume + vol_delta, 0.0, 1.0);
            const float next = static_cast<float>(target_vol);
            if (SUCCEEDED(cached_endpoint_vol->SetMasterVolumeLevelScalar(
                    next, nullptr))) {
              volume = static_cast<double>(next);
              if (next > 0.005f && muted) {
                if (SUCCEEDED(cached_endpoint_vol->SetMute(FALSE, nullptr))) {
                  muted = false;
                }
              }
            }
          }

          if (toggle_mute) {
            const BOOL next_mute = muted ? FALSE : TRUE;
            if (SUCCEEDED(cached_endpoint_vol->SetMute(next_mute, nullptr))) {
              muted = (next_mute != FALSE);
            }
          }
        }
      }
    }

    if (nlm) {
      NLM_CONNECTIVITY conn = NLM_CONNECTIVITY_DISCONNECTED;
      if (SUCCEEDED(nlm->GetConnectivity(&conn))) {
        network_connected =
            (conn & (NLM_CONNECTIVITY_IPV4_INTERNET |
                     NLM_CONNECTIVITY_IPV6_INTERNET |
                     NLM_CONNECTIVITY_IPV4_SUBNET |
                     NLM_CONNECTIVITY_IPV6_SUBNET)) != 0;
      }
    }

    const std::string network_type = DetectActiveNetworkType(network_connected);
    // Windows Update pending-reboot registry keys rarely change; poll every 5m.
    if (last_update_check_ms == 0 ||
        (now_ms - last_update_check_ms) >= 300000) {
      cached_update_pending = shell_panels::QueryWindowsUpdatePending();
      last_update_check_ms = now_ms;
    }
    const bool update_pending = cached_update_pending;

    {
      std::lock_guard<std::mutex> lock(status_mutex_);
      cached_status_.volume = volume;
      cached_status_.muted = muted;
      cached_status_.network_connected = network_connected;
      cached_status_.network_type = network_type;
      cached_status_.update_pending = update_pending;
    }

    const bool status_changed =
        !have_prev_status ||
        std::abs(volume - prev_pushed.volume) >= 0.005 ||
        muted != prev_pushed.muted ||
        network_connected != prev_pushed.network_connected ||
        network_type != prev_pushed.network_type ||
        update_pending != prev_pushed.update_pending;

    if ((had_audio_action || status_changed) &&
        !shutting_down_.load(std::memory_order_acquire) && self_hwnd_) {
      prev_pushed.volume = volume;
      prev_pushed.muted = muted;
      prev_pushed.network_connected = network_connected;
      prev_pushed.network_type = network_type;
      prev_pushed.update_pending = update_pending;
      have_prev_status = true;
      PostMessageW(self_hwnd_, kWmStatusUpdated, 0, 0);
    }

    std::unique_lock<std::mutex> lock(status_mutex_);
    status_cv_.wait_for(lock, std::chrono::milliseconds(4000), [this]() {
      return status_worker_stop_ ||
             shutting_down_.load(std::memory_order_acquire) ||
             has_pending_volume_set_ ||
             std::abs(pending_volume_delta_) > 1e-4 || pending_mute_toggle_;
    });
  }

  cached_endpoint_vol.Reset();
  cached_audio_device.Reset();
  nlm.Reset();
  enumerator.Reset();
  if (com_init) {
    CoUninitialize();
  }
}

void TaskbarShell::OnStatusUpdatedMessage() {
  if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
    channel_->InvokeMethod(
        "onStatusChanged",
        std::make_unique<flutter::EncodableValue>(QuerySystemStatus()));
  }
}

void TaskbarShell::ApplyLayoutConfigFromJson(const std::string& json,
                                             bool apply_native_taskbar_toggle) {
  lg_json::Value root;
  if (!lg_json::Parse(json, &root) || !root.IsObject()) {
    LayoutFloatingWindow(true);
    return;
  }

  bool b_val = false;
  double d_val = 0.0;
  std::string s_val;

  if (root.GetBool("autoWidth", &b_val)) {
    auto_width_ = b_val;
  }
  if (root.GetBool("dockOnMaximize", &b_val)) {
    dock_on_maximize_ = b_val;
  }
  if (root.GetNumber("capsuleWidth", &d_val)) {
    custom_bar_width_logical_ =
        std::clamp(static_cast<int>(std::lround(d_val)), 680, 2400);
  }
  if (root.GetNumber("capsuleHeight", &d_val)) {
    base_bar_height_logical_ =
        std::clamp(static_cast<int>(std::lround(d_val)), 48, 74);
  }
  if (root.GetNumber("cornerRadius", &d_val)) {
    bar_corner_radius_logical_ = std::clamp(d_val, 12.0, 32.0);
  }
  if (root.GetNumber("bottomMargin", &d_val)) {
    bottom_margin_logical_ =
        std::clamp(static_cast<int>(std::lround(d_val)), 4, 36);
  }
  // Desktop integration features 1, 3, and 4 are always enabled by default
  // (native taskbar remains restored automatically on normal exit or crash).
  align_system_flyouts_ = true;
  if (!use_liquid_tray_) {
    SetUseLiquidTray(true);
  }
  if (root.GetBool("interceptWinS", &b_val)) {
    intercept_search_ = b_val;
  }
  bool clash_cfg_changed = false;
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    if (root.GetBool("enableClashHotkeyControl", &b_val) &&
        b_val != clash_hotkey_cfg_.enabled) {
      clash_hotkey_cfg_.enabled = b_val;
      clash_cfg_changed = true;
    }
    if (root.GetString("clashHotkeyRule", &s_val) &&
        s_val != clash_hotkey_cfg_.rule_hotkey) {
      clash_hotkey_cfg_.rule_hotkey = s_val;
      clash_cfg_changed = true;
    }
    if (root.GetString("clashHotkeyGlobal", &s_val) &&
        s_val != clash_hotkey_cfg_.global_hotkey) {
      clash_hotkey_cfg_.global_hotkey = s_val;
      clash_cfg_changed = true;
    }
    if (root.GetString("clashHotkeyDirect", &s_val) &&
        s_val != clash_hotkey_cfg_.direct_hotkey) {
      clash_hotkey_cfg_.direct_hotkey = s_val;
      clash_cfg_changed = true;
    }
    if (root.GetString("clashHotkeyCycle", &s_val) &&
        s_val != clash_hotkey_cfg_.cycle_hotkey) {
      clash_hotkey_cfg_.cycle_hotkey = s_val;
      clash_cfg_changed = true;
    }
  }
  if (clash_cfg_changed) {
    QueueControlCenterRefresh();
  }
  if (root.GetBool("excludeFromCapture", &b_val)) {
    // Keep Magnification mode always screenshot-friendly with live refraction.
    // Only honor legacy GDI toggle if Magnification is unavailable.
    if (!capture_ || !capture_->IsUsingMagnification()) {
      SetExcludeFromCapture(b_val);
    }
  }
  if (apply_native_taskbar_toggle && !native_taskbar_hidden_) {
    SetNativeTaskbarHidden(true);
    SyncLocationChangeHook();
    UpdateDockState(false, true);
    return;  // SetNativeTaskbarHidden calls LayoutFloatingWindow(true).
  }
  LayoutFloatingWindow(true);
  if (apply_native_taskbar_toggle) {
    SyncLocationChangeHook();
    UpdateDockState(false, true);
  }
}

void TaskbarShell::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "getBackdropInfo") {
    result->Success(flutter::EncodableValue(BuildBackdropMetricsMap()));
    return;
  }

  if (method == "getDockState") {
    result->Success(flutter::EncodableValue(BuildDockStateMap(true)));
    return;
  }

  if (method == "setDockMorphActive") {
    bool active = false;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      auto it = args->find(flutter::EncodableValue("active"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          active = *b;
        }
      }
    }
    SetDockMorphActive(active);
    result->Success();
    return;
  }

  if (method == "getRunningWindows") {
    result->Success(flutter::EncodableValue(EnumerateRunningWindows()));
    return;
  }

  if (method == "getSystemStatus") {
    result->Success(flutter::EncodableValue(QuerySystemStatus()));
    return;
  }

  if (method == "loadConfig") {
    result->Success(flutter::EncodableValue(LoadConfigJson()));
    return;
  }

  if (method == "saveConfig") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string json;
    if (args) {
      auto it = args->find(flutter::EncodableValue("json"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          json = *s;
        }
      }
    }
    if (!json.empty()) {
      SaveConfigJson(json);
      ApplyLayoutConfigFromJson(json, true);
    }
    result->Success(flutter::EncodableValue(BuildBackdropMetricsMap()));
    return;
  }

  if (method == "openSettingsWindow") {
    tooltip_.Hide();
    fullscreen_hotkey_return_hwnd_ = nullptr;
    OpenSettingsWindow();
    result->Success();
    return;
  }

  if (method == "showTooltip") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string text;
    double anchor_x = 0.0;
    double anchor_y = 0.0;
    bool has_anchor_y = false;
    bool is_dark = false;
    if (args) {
      auto it_text = args->find(flutter::EncodableValue("text"));
      if (it_text != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_text->second)) {
          text = *s;
        }
      }
      ExtractDoubleArg(args, "anchorX", &anchor_x);
      has_anchor_y = ExtractDoubleArg(args, "anchorY", &anchor_y);
      auto it_dark = args->find(flutter::EncodableValue("isDark"));
      if (it_dark != args->end()) {
        if (const auto* b = std::get_if<bool>(&it_dark->second)) {
          is_dark = *b;
        }
      }
    }
    ShowHoverTooltip(text, anchor_x, is_dark, has_anchor_y, anchor_y);
    result->Success();
    return;
  }

  if (method == "hideTooltip") {
    tooltip_.Hide();
    result->Success();
    return;
  }

  if (method == "activateOrMinimizeWindow") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    ExtractInt64Arg(args, "hwnd", &target);
    ActivateOrMinimizeWindow(target);
    result->Success();
    return;
  }

  if (method == "closeWindow") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    ExtractInt64Arg(args, "hwnd", &target);
    CloseTargetWindow(target);
    result->Success();
    return;
  }

  if (method == "activateWindow") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    ExtractInt64Arg(args, "hwnd", &target);
    ActivateWindowOnly(target);
    result->Success();
    return;
  }

  if (method == "minimizeWindowByHwnd") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    ExtractInt64Arg(args, "hwnd", &target);
    MinimizeTargetWindow(target);
    result->Success();
    return;
  }

  if (method == "toggleMaximizeWindowByHwnd") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    ExtractInt64Arg(args, "hwnd", &target);
    ToggleMaximizeTargetWindow(target);
    result->Success();
    return;
  }

  if (method == "closeWindows") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::vector<int64_t> hwnds;
    if (args) {
      auto it = args->find(flutter::EncodableValue("hwnds"));
      if (it != args->end()) {
        if (const auto* list = std::get_if<flutter::EncodableList>(&it->second)) {
          hwnds.reserve(list->size());
          for (const auto& elem : *list) {
            if (const auto* v64 = std::get_if<int64_t>(&elem)) {
              hwnds.push_back(*v64);
            } else if (const auto* v32 = std::get_if<int32_t>(&elem)) {
              hwnds.push_back(static_cast<int64_t>(*v32));
            }
          }
        }
      }
    }
    CloseTargetWindows(hwnds);
    result->Success();
    return;
  }

  if (method == "syncWindowThumbnails") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    double opacity = 1.0;
    ExtractDoubleArg(args, "opacity", &opacity);
    std::vector<ThumbnailSlotRequest> slots;
    if (args) {
      auto it = args->find(flutter::EncodableValue("slots"));
      if (it != args->end()) {
        if (const auto* list = std::get_if<flutter::EncodableList>(&it->second)) {
          slots.reserve(list->size());
          for (const auto& elem : *list) {
            const auto* m = std::get_if<flutter::EncodableMap>(&elem);
            if (!m) continue;
            int64_t hwnd_val = 0;
            ThumbnailSlotRequest req{};
            if (ExtractInt64Arg(m, "hwnd", &hwnd_val) && hwnd_val != 0) {
              req.hwnd = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
              ExtractDoubleArg(m, "left", &req.left);
              ExtractDoubleArg(m, "top", &req.top);
              ExtractDoubleArg(m, "width", &req.width);
              ExtractDoubleArg(m, "height", &req.height);
              slots.push_back(req);
            }
          }
        }
      }
    }
    SyncWindowThumbnails(slots, opacity);
    result->Success();
    return;
  }

  if (method == "clearWindowThumbnails") {
    ClearWindowThumbnails();
    result->Success();
    return;
  }

  if (method == "openWindowLocation") {
    tooltip_.Hide();
    PrepareOverlayDismissForAction();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    std::string exe_path;
    ExtractInt64Arg(args, "hwnd", &target);
    if (args) {
      auto it = args->find(flutter::EncodableValue("exePath"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          exe_path = *s;
        }
      }
    }
    OpenWindowLocation(target, exe_path);
    result->Success();
    return;
  }

  if (method == "pinApp") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    std::string exe_path;
    std::string title;
    std::string aumid;
    std::string shortcut_path;
    std::string pin_target = "taskbar";
    bool keep_overlay_open = false;
    ExtractInt64Arg(args, "hwnd", &target);
    if (args) {
      auto it_exe = args->find(flutter::EncodableValue("exePath"));
      if (it_exe != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_exe->second)) {
          exe_path = *s;
        }
      }
      auto it_title = args->find(flutter::EncodableValue("title"));
      if (it_title != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_title->second)) {
          title = *s;
        }
      }
      auto it_aumid = args->find(flutter::EncodableValue("aumid"));
      if (it_aumid != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_aumid->second)) {
          aumid = *s;
        }
      }
      auto it_shortcut = args->find(flutter::EncodableValue("shortcutPath"));
      if (it_shortcut != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_shortcut->second)) {
          shortcut_path = *s;
        }
      }
      auto it_keep = args->find(flutter::EncodableValue("keepOverlayOpen"));
      if (it_keep != args->end()) {
        if (const auto* b = std::get_if<bool>(&it_keep->second)) {
          keep_overlay_open = *b;
        }
      }
      auto it_target = args->find(flutter::EncodableValue("target"));
      if (it_target != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_target->second)) {
          pin_target = *s;
        }
      }
    }
    if (!keep_overlay_open) {
      PrepareOverlayDismissForAction();
    }
    bool ok = false;
    if (pin_target == "start") {
      PinnedAppEntry entry{};
      entry.exe_path = Utf8ToWide(exe_path);
      if (entry.exe_path.empty() && target != 0) {
        HWND hwnd_target = reinterpret_cast<HWND>(static_cast<intptr_t>(target));
        if (hwnd_target && IsWindow(hwnd_target)) {
          entry.exe_path = GetWindowExecutablePath(hwnd_target);
          if (aumid.empty()) {
            const std::wstring raw_aumid = GetWindowAppUserModelId(hwnd_target);
            if (!raw_aumid.empty()) aumid = WideToUtf8(raw_aumid);
          }
          if (title.empty()) title = WideToUtf8(GetWindowTitleStr(hwnd_target));
        }
      }
      entry.aumid = Utf8ToWide(aumid);
      entry.shortcut_path = Utf8ToWide(shortcut_path);
      if (IsPackagedOrHostPinExe(ToLowerStr(entry.exe_path), entry.aumid)) {
        entry.exe_path.clear();
      }
      if (entry.exe_path.empty() && entry.aumid.empty() &&
          !entry.shortcut_path.empty()) {
        entry.exe_path = entry.shortcut_path;
      }
      entry.exe_lower = ToLowerStr(entry.exe_path);
      entry.aumid_lower = ToLowerStr(entry.aumid);
      if (!entry.exe_path.empty() || !entry.aumid.empty()) {
        entry.display_name =
            !title.empty() ? Utf8ToWide(title)
                           : ResolveFriendlyAppName(entry.exe_path, entry.aumid);
        ok = StartPinApp(entry);
        if (ok) {
          PushStartMenuPayload();
        }
      }
    } else {
      ok = PinApp(target, exe_path, title, aumid, shortcut_path);
      if (ok && channel_) {
        channel_->InvokeMethod("onWindowsChanged", nullptr);
      }
    }
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "unpinApp") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    std::string exe_path;
    std::string aumid;
    std::string shortcut_path;
    std::string unpin_target = "taskbar";
    bool keep_overlay_open = false;
    ExtractInt64Arg(args, "hwnd", &target);
    if (args) {
      auto it_exe = args->find(flutter::EncodableValue("exePath"));
      if (it_exe != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_exe->second)) {
          exe_path = *s;
        }
      }
      auto it_aumid = args->find(flutter::EncodableValue("aumid"));
      if (it_aumid != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_aumid->second)) {
          aumid = *s;
        }
      }
      auto it_shortcut = args->find(flutter::EncodableValue("shortcutPath"));
      if (it_shortcut != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_shortcut->second)) {
          shortcut_path = *s;
        }
      }
      auto it_target = args->find(flutter::EncodableValue("target"));
      if (it_target != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_target->second)) {
          unpin_target = *s;
        }
      }
      auto it_keep = args->find(flutter::EncodableValue("keepOverlayOpen"));
      if (it_keep != args->end()) {
        if (const auto* b = std::get_if<bool>(&it_keep->second)) {
          keep_overlay_open = *b;
        }
      }
    }
    if (unpin_target == "start") {
      std::wstring exe_w = Utf8ToWide(exe_path);
      std::wstring aumid_w = Utf8ToWide(aumid);
      std::wstring shortcut_w = Utf8ToWide(shortcut_path);
      if (exe_w.empty() && target != 0) {
        HWND hwnd_target = reinterpret_cast<HWND>(static_cast<intptr_t>(target));
        if (hwnd_target && IsWindow(hwnd_target)) {
          exe_w = GetWindowExecutablePath(hwnd_target);
          if (aumid_w.empty()) {
            const std::wstring raw_aumid = GetWindowAppUserModelId(hwnd_target);
            if (!raw_aumid.empty()) aumid_w = raw_aumid;
          }
        }
      }
      if (IsPackagedOrHostPinExe(ToLowerStr(exe_w), aumid_w)) {
        exe_w.clear();
      }
      const std::wstring shortcut_low =
          !shortcut_w.empty() ? ToLowerStr(shortcut_w) : ToLowerStr(exe_w);
      const bool ok =
          StartUnpinApp(ToLowerStr(exe_w), ToLowerStr(aumid_w), shortcut_low);
      if (ok) {
        PushStartMenuPayload();
      }
      result->Success(flutter::EncodableValue(ok));
      return;
    }
    if (!keep_overlay_open) {
      PrepareOverlayDismissForAction();
    }
    bool ok = UnpinApp(target, exe_path, aumid);
    if (ok && channel_) {
      channel_->InvokeMethod("onWindowsChanged", nullptr);
    }
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "setStartPinnedLayout") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string layout_json;
    if (args) {
      auto it = args->find(flutter::EncodableValue("json"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          layout_json = *s;
        }
      }
    }
    const bool ok = ApplyStartPinnedLayoutJson(layout_json);
    if (ok) {
      PushStartMenuPayload();
    }
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "launchAppPath") {
    tooltip_.Hide();
    PrepareOverlayDismissForAction();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string exe_path;
    if (args) {
      auto it = args->find(flutter::EncodableValue("exePath"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          exe_path = *s;
        }
      }
    }
    LaunchAppPath(exe_path);
    result->Success();
    return;
  }

  if (method == "launchStartApp") {
    tooltip_.Hide();
    PrepareOverlayDismissForAction();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string aumid;
    std::string shortcut_path;
    std::string target_path;
    std::string launch_type;
    if (args) {
      auto read_str = [args](const char* key, std::string* dst) {
        auto it = args->find(flutter::EncodableValue(key));
        if (it != args->end()) {
          if (const auto* s = std::get_if<std::string>(&it->second)) {
            *dst = *s;
          }
        }
      };
      read_str("aumid", &aumid);
      read_str("shortcutPath", &shortcut_path);
      read_str("targetPath", &target_path);
      read_str("launchType", &launch_type);
    }
    LaunchStartApp(aumid, shortcut_path, target_path, launch_type);
    result->Success();
    return;
  }

  if (method == "openSystemUri") {
    tooltip_.Hide();
    PrepareOverlayDismissForAction();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string uri;
    if (args) {
      auto it = args->find(flutter::EncodableValue("uri"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          uri = *s;
        }
      }
    }
    OpenSystemUri(uri);
    result->Success();
    return;
  }

  if (method == "launchNewInstance") {
    tooltip_.Hide();
    fullscreen_hotkey_return_hwnd_ = nullptr;
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    ExtractInt64Arg(args, "hwnd", &target);
    LaunchNewInstanceForWindow(target);
    result->Success();
    return;
  }

  if (method == "showWindowContextMenu") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t target = 0;
    double anchor_x = 0.0;
    ExtractInt64Arg(args, "hwnd", &target);
    ExtractDoubleArg(args, "anchorX", &anchor_x);
    ShowWindowContextMenu(target, anchor_x);
    result->Success();
    return;
  }

  if (method == "showTaskbarContextMenu") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    double anchor_x = 0.0;
    ExtractDoubleArg(args, "anchorX", &anchor_x);
    ShowTaskbarContextMenu(anchor_x);
    result->Success();
    return;
  }

  if (method == "showTrayContextMenu") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string area;
    double anchor_x = 0.0;
    if (args) {
      auto it = args->find(flutter::EncodableValue("area"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          area = *s;
        }
      }
    }
    ExtractDoubleArg(args, "anchorX", &anchor_x);
    ShowTrayContextMenu(area, anchor_x);
    result->Success();
    return;
  }

  if (method == "adjustVolume") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    double delta = 0.0;
    if (ExtractDoubleArg(args, "delta", &delta)) {
      QueueVolumeDelta(std::clamp(delta, -0.25, 0.25));
    }
    result->Success();
    return;
  }

  if (method == "setVolume") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    double value = 0.0;
    if (ExtractDoubleArg(args, "value", &value)) {
      QueueVolumeSet(std::clamp(value, 0.0, 1.0));
    }
    result->Success();
    return;
  }

  if (method == "setContextMenuRegion") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    double left = 0.0;
    double top = 0.0;
    double width = 0.0;
    double height = 0.0;
    double radius = 20.0;
    ExtractDoubleArg(args, "left", &left);
    ExtractDoubleArg(args, "top", &top);
    ExtractDoubleArg(args, "width", &width);
    ExtractDoubleArg(args, "height", &height);
    ExtractDoubleArg(args, "radius", &radius);
    SetContextMenuRegion(left, top, width, height, radius);
    result->Success();
    return;
  }

  if (method == "clearContextMenuRegion" || method == "clearOverlayPanel") {
    ClearContextMenuRegion(true);
    result->Success();
    return;
  }

  if (method == "setOverlayPanel") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    double left = 0.0;
    double bottom_offset = 68.0;
    double width = 0.0;
    double height = 0.0;
    double radius = 20.0;
    double required_headroom = static_cast<double>(kMenuHeadroomLogical);
    bool allow_focus = false;
    bool capture_full_strip = false;
    ExtractDoubleArg(args, "left", &left);
    ExtractDoubleArg(args, "bottomOffset", &bottom_offset);
    ExtractDoubleArg(args, "width", &width);
    ExtractDoubleArg(args, "height", &height);
    ExtractDoubleArg(args, "radius", &radius);
    ExtractDoubleArg(args, "requiredHeadroom", &required_headroom);
    if (args) {
      auto it = args->find(flutter::EncodableValue("allowFocus"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          allow_focus = *b;
        }
      }
      auto strip_it = args->find(flutter::EncodableValue("captureFullStrip"));
      if (strip_it != args->end()) {
        if (const auto* b = std::get_if<bool>(&strip_it->second)) {
          capture_full_strip = *b;
        }
      }
    }
    SetOverlayPanelRegion(left, bottom_offset, width, height, radius,
                          required_headroom, allow_focus, capture_full_strip,
                          std::move(result));
    return;
  }

  if (method == "toggleShowDesktop") {
    ToggleShowDesktop();
    result->Success();
    return;
  }

  if (method == "executeWinXAction") {
    tooltip_.Hide();
    PrepareOverlayDismissForAction();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string action;
    if (args) {
      auto it = args->find(flutter::EncodableValue("action"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          action = *s;
        }
      }
    }
    ExecuteWinXAction(action);
    result->Success();
    return;
  }

  if (method == "getControlCenterState") {
    QueueControlCenterRefresh();
    result->Success(flutter::EncodableValue(QueryControlCenterState()));
    return;
  }

  if (method == "setDefaultAudioDevice") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string id;
    if (args) {
      auto it = args->find(flutter::EncodableValue("id"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          id = *s;
        }
      }
    }
    if (!id.empty()) {
      QueueSetAudioDevice(id);
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "toggleMute") {
    QueueMuteToggle();
    result->Success();
    return;
  }

  if (method == "disconnectWifi") {
    QueueDisconnectWifi();
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "setWifiEnabled") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    bool enabled = true;
    if (args) {
      auto it = args->find(flutter::EncodableValue("enabled"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          enabled = *b;
        }
      }
    }
    QueueSetWifiEnabled(enabled);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "setBluetoothEnabled") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    bool enabled = false;
    if (args) {
      auto it = args->find(flutter::EncodableValue("enabled"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          enabled = *b;
        }
      }
    }
    QueueSetBluetoothEnabled(enabled);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "setClashMode") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string mode;
    if (args) {
      auto it = args->find(flutter::EncodableValue("mode"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          mode = *s;
        }
      }
    }
    if (!mode.empty()) {
      QueueSetClashMode(mode);
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "getTrayIcons") {
    if (tray_proxy_.IsRunning()) {
      tray_proxy_.EnsureFront();
    }
    result->Success(flutter::EncodableValue(QueryTrayIconsList()));
    return;
  }

  if (method == "refreshTrayIcons") {
    if (tray_proxy_.IsRunning()) {
      tray_proxy_.RequestResync();
    }
    result->Success(flutter::EncodableValue(QueryTrayIconsList()));
    return;
  }

  if (method == "interactTrayIcon") {
    tooltip_.Hide();
    fullscreen_hotkey_return_hwnd_ = nullptr;
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t icon_id = 0;
    std::string action = "leftClick";
    bool has_anchor_logical = false;
    double anchor_x_logical = 0.0;
    double anchor_y_logical = 0.0;
    bool has_tile_logical = false;
    double tile_left_logical = 0.0;
    double tile_top_logical = 0.0;
    double tile_width_logical = 0.0;
    double tile_height_logical = 0.0;

    auto read_double = [&](const char* key, double* out) -> bool {
      if (!args) return false;
      auto it = args->find(flutter::EncodableValue(key));
      if (it == args->end()) return false;
      if (const auto* d = std::get_if<double>(&it->second)) {
        *out = *d;
        return true;
      }
      if (const auto* i32 = std::get_if<int32_t>(&it->second)) {
        *out = static_cast<double>(*i32);
        return true;
      }
      if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
        *out = static_cast<double>(*i64);
        return true;
      }
      return false;
    };

    if (args) {
      auto it_id = args->find(flutter::EncodableValue("id"));
      if (it_id != args->end()) {
        if (const auto* v64 = std::get_if<int64_t>(&it_id->second)) {
          icon_id = *v64;
        } else if (const auto* v32 = std::get_if<int32_t>(&it_id->second)) {
          icon_id = *v32;
        }
      }
      auto it_act = args->find(flutter::EncodableValue("action"));
      if (it_act != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it_act->second)) {
          action = *s;
        }
      }
      has_anchor_logical = read_double("anchorX", &anchor_x_logical) &&
                           read_double("anchorY", &anchor_y_logical);
      has_tile_logical = read_double("tileLeft", &tile_left_logical) &&
                         read_double("tileTop", &tile_top_logical) &&
                         read_double("tileWidth", &tile_width_logical) &&
                         read_double("tileHeight", &tile_height_logical) &&
                         tile_width_logical > 1.0 && tile_height_logical > 1.0;
    }

    bool has_anchor_screen = false;
    POINT anchor_screen_pt{};
    bool has_tile_screen = false;
    RECT tile_screen_rect{};
    if (self_hwnd_ && (has_anchor_logical || has_tile_logical)) {
      HMONITOR monitor =
          MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTONEAREST);
      UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
      const double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;
      POINT tl{0, 0};
      if (ClientToScreen(self_hwnd_, &tl)) {
        if (has_anchor_logical) {
          anchor_screen_pt.x =
              tl.x + static_cast<int>(std::lround(anchor_x_logical * dpr));
          anchor_screen_pt.y =
              tl.y + static_cast<int>(std::lround(anchor_y_logical * dpr));
          has_anchor_screen = true;
        }
        if (has_tile_logical) {
          tile_screen_rect.left =
              tl.x + static_cast<int>(std::floor(tile_left_logical * dpr));
          tile_screen_rect.top =
              tl.y + static_cast<int>(std::floor(tile_top_logical * dpr));
          tile_screen_rect.right =
              tl.x +
              static_cast<int>(
                  std::ceil((tile_left_logical + tile_width_logical) * dpr));
          tile_screen_rect.bottom =
              tl.y +
              static_cast<int>(
                  std::ceil((tile_top_logical + tile_height_logical) * dpr));
          has_tile_screen = true;
        }
      }
    }

    if (!has_anchor_screen) {
      GetCursorPos(&anchor_screen_pt);
      has_anchor_screen = true;
    }
    if (!has_tile_screen) {
      tile_screen_rect =
          RECT{anchor_screen_pt.x - 18, anchor_screen_pt.y - 18,
               anchor_screen_pt.x + 18, anchor_screen_pt.y + 18};
    }

    bool uipi_blocked = false;
    if (action == "rightClick") {
      // Remember the target process & clicked tile geometry so our mouse hook
      // lets the user interact with its spawned menu AND our drift guard can
      // rescue stray menus that mistakenly anchor to (0, 0) / top-of-screen.
      tray_rightclick_menu_active_ = true;
      tray_rightclick_pid_ = 0;
      tray_rightclick_started_ms_ = GetTickCount64();
      tray_rightclick_anchor_pt_ = anchor_screen_pt;
      tray_rightclick_tile_rect_ = tile_screen_rect;
      tray_rightclick_repositioned_hwnd_ = nullptr;
      const auto snap = tray_proxy_.GetSnapshot();
      for (const auto& entry : snap) {
        if (entry.id == icon_id && entry.owner_hwnd &&
            IsWindow(entry.owner_hwnd)) {
          GetWindowThreadProcessId(entry.owner_hwnd, &tray_rightclick_pid_);
          break;
        }
      }
    } else {
      tray_rightclick_menu_active_ = false;
      tray_rightclick_pid_ = 0;
      tray_rightclick_started_ms_ = 0;
      tray_rightclick_repositioned_hwnd_ = nullptr;
    }
    const bool ok = tray_proxy_.Interact(
        icon_id, action, has_anchor_screen, anchor_screen_pt, has_tile_screen,
        tile_screen_rect, &uipi_blocked);
    if (!ok && action == "rightClick") {
      tray_rightclick_menu_active_ = false;
      tray_rightclick_pid_ = 0;
      tray_rightclick_started_ms_ = 0;
      tray_rightclick_repositioned_hwnd_ = nullptr;
    }
    flutter::EncodableMap out;
    out[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
    out[flutter::EncodableValue("uipiBlocked")] =
        flutter::EncodableValue(uipi_blocked);
    result->Success(flutter::EncodableValue(std::move(out)));
    return;
  }

  if (method == "runControlAction") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string action;
    if (args) {
      auto it = args->find(flutter::EncodableValue("action"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          action = *s;
        }
      }
    }
    if (action == "screenshot") {
      ClearContextMenuRegion();
      process_elevation::LaunchUnelevated(L"ms-screenclip:");
    } else if (action == "project") {
      ClearContextMenuRegion();
      process_elevation::LaunchUnelevated(L"DisplaySwitch.exe");
    } else if (action == "bluetooth") {
      ClearContextMenuRegion();
      process_elevation::LaunchUnelevated(L"ms-settings:bluetooth");
    } else if (action == "nightLight") {
      ClearContextMenuRegion();
      process_elevation::LaunchUnelevated(L"ms-settings:nightlight");
    } else if (action == "wifiSettings") {
      ClearContextMenuRegion();
      process_elevation::LaunchUnelevated(L"ms-settings:network-wifi");
    } else if (action == "networkSettings") {
      ClearContextMenuRegion();
      process_elevation::LaunchUnelevated(L"ms-settings:network");
    } else if (action == "soundSettings") {
      ClearContextMenuRegion();
      process_elevation::LaunchUnelevated(L"ms-settings:sound");
    } else if (action == "powerSettings") {
      ClearContextMenuRegion();
      process_elevation::LaunchUnelevated(L"ms-settings:powersleep");
    }
    result->Success();
    return;
  }

  if (method == "getStartMenuApps") {
    bool force_refresh = false;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      auto it = args->find(flutter::EncodableValue("forceRefresh"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          force_refresh = *b;
        }
      }
    }
    result->Success(flutter::EncodableValue(QueryStartMenuApps(force_refresh)));
    return;
  }

  if (method == "setVolumePopupRegion") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    double left = 0.0;
    double bottom_offset = CurrentVisualBarTopFromBottomLogical() + 10.0;
    double width = 0.0;
    double height = 0.0;
    double radius = 22.0;
    ExtractDoubleArg(args, "left", &left);
    if (!ExtractDoubleArg(args, "bottomOffset", &bottom_offset)) {
      double top = 0.0;
      if (ExtractDoubleArg(args, "top", &top) &&
          ExtractDoubleArg(args, "height", &height)) {
        bottom_offset =
            (static_cast<double>(active_headroom_logical_) +
             CurrentBottomZoneLogical()) -
            (top + height);
      }
    }
    ExtractDoubleArg(args, "width", &width);
    ExtractDoubleArg(args, "height", &height);
    ExtractDoubleArg(args, "radius", &radius);
    SetVolumePopupRegion(left, bottom_offset, width, height, radius);
    result->Success(flutter::EncodableValue(BuildBackdropMetricsMap()));
    return;
  }

  if (method == "clearVolumePopupRegion") {
    ClearVolumePopupRegion();
    result->Success();
    return;
  }

  if (method == "openTaskManager") {
    tooltip_.Hide();
    ClearContextMenuRegion();
    process_elevation::LaunchUnelevated(L"taskmgr.exe");
    result->Success();
    return;
  }

  if (method == "sendSystemShortcut") {
    tooltip_.Hide();
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string action;
    double anchor_x = 0.0;
    bool has_anchor = false;
    if (args) {
      auto it = args->find(flutter::EncodableValue("action"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          action = *s;
        }
      }
      has_anchor = ExtractDoubleArg(args, "anchorX", &anchor_x);
    }
    SendSystemShortcut(action, has_anchor, anchor_x);
    result->Success();
    return;
  }

  if (method == "setNativeTaskbarHidden") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    bool hidden = false;
    if (args) {
      auto it = args->find(flutter::EncodableValue("hidden"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          hidden = *b;
        }
      }
    }
    SetNativeTaskbarHidden(hidden);
    result->Success();
    return;
  }

  if (method == "setExcludeFromCapture") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    bool exclude = true;
    if (args) {
      auto it = args->find(flutter::EncodableValue("exclude"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          exclude = *b;
        }
      }
    }
    SetExcludeFromCapture(exclude);
    result->Success();
    return;
  }

  if (method == "setCaptureEnabled") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    bool enabled = true;
    if (args) {
      auto it = args->find(flutter::EncodableValue("enabled"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          enabled = *b;
        }
      }
    }
    if (capture_) {
      capture_->SetEnabled(enabled);
    }
    result->Success();
    return;
  }

  if (method == "recenterWindow") {
    LayoutFloatingWindow(true);
    result->Success(flutter::EncodableValue(BuildBackdropMetricsMap()));
    return;
  }

  if (method == "startWindowDrag") {
    tooltip_.Hide();
    if (self_hwnd_ && !is_docked_) {
      ReleaseCapture();
      SendMessageW(self_hwnd_, WM_NCLBUTTONDOWN, HTCAPTION, 0);
    }
    result->Success();
    return;
  }

  if (method == "getEverythingStatus") {
    flutter::EncodableMap status;
    status[flutter::EncodableValue("running")] =
        flutter::EncodableValue(EverythingSearch::IsEverythingRunning());
    status[flutter::EncodableValue("installed")] = flutter::EncodableValue(
        !EverythingSearch::FindEverythingExePath().empty());
    result->Success(flutter::EncodableValue(std::move(status)));
    return;
  }

  if (method == "searchEverything") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    int64_t request_id = 0;
    std::string query;
    std::string filter = "all";
    std::string sort_mode = "runCount";
    int64_t max_results = 40;
    if (args) {
      ExtractInt64Arg(args, "requestId", &request_id);
      ExtractInt64Arg(args, "maxResults", &max_results);
      auto q_it = args->find(flutter::EncodableValue("query"));
      if (q_it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&q_it->second)) {
          query = *s;
        }
      }
      auto f_it = args->find(flutter::EncodableValue("filter"));
      if (f_it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&f_it->second)) {
          filter = *s;
        }
      }
      auto s_it = args->find(flutter::EncodableValue("sort"));
      if (s_it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&s_it->second)) {
          sort_mode = *s;
        }
      }
    }
    everything_search_.RequestSearch(
        request_id, query, filter, sort_mode,
        static_cast<int>(std::clamp<int64_t>(max_results, 1, 100)));
    result->Success();
    return;
  }

  if (method == "openSearchResult") {
    fullscreen_hotkey_return_hwnd_ = nullptr;
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string path;
    if (args) {
      auto it = args->find(flutter::EncodableValue("path"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          path = *s;
        }
      }
    }
    const bool ok =
        !path.empty() && EverythingSearch::OpenResultPath(Utf8ToWide(path));
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "revealSearchResult") {
    fullscreen_hotkey_return_hwnd_ = nullptr;
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string path;
    if (args) {
      auto it = args->find(flutter::EncodableValue("path"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          path = *s;
        }
      }
    }
    const bool ok = !path.empty() &&
                    EverythingSearch::RevealResultInExplorer(Utf8ToWide(path));
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "launchEverything") {
    result->Success(
        flutter::EncodableValue(EverythingSearch::LaunchEverythingBackground()));
    return;
  }

  if (method == "openInEverything") {
    fullscreen_hotkey_return_hwnd_ = nullptr;
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string query;
    if (args) {
      auto it = args->find(flutter::EncodableValue("query"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          query = *s;
        }
      }
    }
    result->Success(flutter::EncodableValue(
        EverythingSearch::OpenInEverythingWindow(Utf8ToWide(query))));
    return;
  }

  if (method == "getElevationStatus") {
    const bool using_mag = capture_ && capture_->IsUsingMagnification();
    DWORD aff = WDA_NONE;
    const bool screenshot_visible =
        self_hwnd_ ? (GetWindowDisplayAffinity(self_hwnd_, &aff) &&
                      aff == WDA_NONE)
                   : using_mag;
    flutter::EncodableMap map;
    map[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
    map[flutter::EncodableValue("isElevated")] =
        flutter::EncodableValue(process_elevation::IsCurrentProcessElevated());
    map[flutter::EncodableValue("taskbarRunning")] =
        flutter::EncodableValue(true);
    map[flutter::EncodableValue("settingsElevated")] =
        flutter::EncodableValue(process_elevation::IsCurrentProcessElevated());
    map[flutter::EncodableValue("captureBackend")] =
        flutter::EncodableValue(std::string(using_mag ? "magnification" : "gdi"));
    map[flutter::EncodableValue("screenshotVisible")] =
        flutter::EncodableValue(screenshot_visible);
    map[flutter::EncodableValue("reason")] =
        flutter::EncodableValue(std::string());
    result->Success(flutter::EncodableValue(std::move(map)));
    return;
  }

  if (method == "relaunchWithElevation") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    bool elevated = true;
    if (args) {
      auto it = args->find(flutter::EncodableValue("elevated"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          elevated = *b;
        }
      }
    }
    auto launch = process_elevation::RelaunchSelfWithElevationEx(
        elevated, L"--replace-running");
    if (launch.process_handle) {
      CloseHandle(launch.process_handle);
    }
    std::string reason;
    if (!launch.launched) {
      reason = (launch.win32_error == ERROR_CANCELLED) ? "cancelled"
                                                       : "launchFailed";
    }
    flutter::EncodableMap map;
    map[flutter::EncodableValue("ok")] =
        flutter::EncodableValue(launch.launched);
    map[flutter::EncodableValue("isElevated")] =
        flutter::EncodableValue(process_elevation::IsCurrentProcessElevated());
    map[flutter::EncodableValue("taskbarRunning")] =
        flutter::EncodableValue(true);
    map[flutter::EncodableValue("reason")] = flutter::EncodableValue(reason);
    result->Success(flutter::EncodableValue(std::move(map)));
    return;
  }

  if (method == "notifyFirstFrameReady") {
    if (self_hwnd_) {
      PostMessageW(self_hwnd_, kWmFirstFrameReady, 0, 0);
    }
    result->Success();
    return;
  }

  if (method == "quitApp") {
    tooltip_.Hide();
    SetNativeTaskbarHidden(false);
    if (self_hwnd_) {
      PostMessageW(self_hwnd_, WM_CLOSE, 0, 0);
    }
    result->Success();
    return;
  }

  result->NotImplemented();
}

flutter::EncodableMap TaskbarShell::BuildBackdropMetricsMap() const {
  BackdropCaptureMetrics metrics{};
  if (capture_) {
    metrics = capture_->GetMetrics();
  }
  flutter::EncodableMap map;
  map[flutter::EncodableValue("textureId")] =
      flutter::EncodableValue(metrics.texture_id);
  map[flutter::EncodableValue("captureWidth")] =
      flutter::EncodableValue(metrics.capture_width);
  map[flutter::EncodableValue("captureHeight")] =
      flutter::EncodableValue(metrics.capture_height);
  map[flutter::EncodableValue("marginLeft")] =
      flutter::EncodableValue(metrics.margin_left);
  map[flutter::EncodableValue("marginTop")] =
      flutter::EncodableValue(metrics.margin_top);
  map[flutter::EncodableValue("marginRight")] =
      flutter::EncodableValue(metrics.margin_right);
  map[flutter::EncodableValue("marginBottom")] =
      flutter::EncodableValue(metrics.margin_bottom);
  map[flutter::EncodableValue("overlayTextureId")] =
      flutter::EncodableValue(metrics.overlay_texture_id);
  map[flutter::EncodableValue("overlayOriginX")] =
      flutter::EncodableValue(metrics.overlay_origin_x);
  map[flutter::EncodableValue("overlayOriginY")] =
      flutter::EncodableValue(metrics.overlay_origin_y);
  map[flutter::EncodableValue("overlayWidth")] =
      flutter::EncodableValue(metrics.overlay_width);
  map[flutter::EncodableValue("overlayHeight")] =
      flutter::EncodableValue(metrics.overlay_height);
  map[flutter::EncodableValue("nativeTaskbarHidden")] =
      flutter::EncodableValue(native_taskbar_hidden_);
  map[flutter::EncodableValue("excludeFromCapture")] =
      flutter::EncodableValue(exclude_from_capture_);
  map[flutter::EncodableValue("iconAtlasTextureId")] =
      flutter::EncodableValue(icon_atlas_texture_id_);
  map[flutter::EncodableValue("iconAtlasCols")] =
      flutter::EncodableValue(kIconAtlasCols);
  map[flutter::EncodableValue("iconAtlasRows")] =
      flutter::EncodableValue(kIconAtlasRows);
  map[flutter::EncodableValue("startMenuAtlasTextureId")] =
      flutter::EncodableValue(start_menu_atlas_texture_id_);
  map[flutter::EncodableValue("startMenuAtlasCols")] =
      flutter::EncodableValue(kStartMenuAtlasCols);
  map[flutter::EncodableValue("startMenuAtlasRows")] =
      flutter::EncodableValue(kStartMenuAtlasRows);
  map[flutter::EncodableValue("searchAtlasTextureId")] =
      flutter::EncodableValue(everything_search_.atlas_texture_id());
  map[flutter::EncodableValue("searchAtlasCols")] =
      flutter::EncodableValue(EverythingSearch::kAtlasCols);
  map[flutter::EncodableValue("searchAtlasRows")] =
      flutter::EncodableValue(EverythingSearch::kAtlasRows);
  map[flutter::EncodableValue("isDocked")] =
      flutter::EncodableValue(is_docked_);
  map[flutter::EncodableValue("monitorWidth")] =
      flutter::EncodableValue(monitor_width_logical_);
  map[flutter::EncodableValue("floatingWidth")] =
      flutter::EncodableValue(static_cast<double>(base_bar_width_logical_));
  map[flutter::EncodableValue("dockedHeight")] =
      flutter::EncodableValue(docked_bar_height_logical_);
  map[flutter::EncodableValue("bottomZoneHeight")] =
      flutter::EncodableValue(CurrentBottomZoneLogical());
  map[flutter::EncodableValue("headroomHeight")] =
      flutter::EncodableValue(static_cast<double>(active_headroom_logical_));
  return map;
}

double TaskbarShell::CurrentBottomZoneLogical() const {
  const double floating_top =
      static_cast<double>(base_bar_height_logical_ + bottom_margin_logical_);
  return std::max(floating_top, docked_bar_height_logical_);
}

double TaskbarShell::CurrentVisualBarTopFromBottomLogical() const {
  if (is_docked_) {
    return docked_bar_height_logical_;
  }
  return static_cast<double>(base_bar_height_logical_ + bottom_margin_logical_);
}

bool TaskbarShell::IsWindowAtHomePosition() const {
  if (!self_hwnd_) {
    return true;
  }
  RECT wr{};
  if (!GetWindowRect(self_hwnd_, &wr)) {
    return true;
  }
  return std::abs(wr.left - home_x_px_) <= 2 &&
         std::abs(wr.top - home_y_px_) <= 2;
}

void TaskbarShell::LayoutFloatingWindow(bool /*animate_or_repaint*/) {
  if (!self_hwnd_) {
    return;
  }

  HMONITOR monitor = MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!GetMonitorInfoW(monitor, &mi)) {
    return;
  }

  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;

  const int monitor_width_px =
      std::max<int>(1, mi.rcMonitor.right - mi.rcMonitor.left);
  const int monitor_logical_w =
      std::max(680, static_cast<int>(std::lround(monitor_width_px / dpr)));
  monitor_width_logical_ = static_cast<double>(monitor_width_px) / dpr;

  if (auto_width_) {
    base_bar_width_logical_ = std::clamp(monitor_logical_w - 160, 860, 1460);
  } else {
    int max_w = std::max(680, monitor_logical_w - 24);
    base_bar_width_logical_ =
        std::clamp(custom_bar_width_logical_, 680, max_w);
  }

  // Match the exact native Windows taskbar reservation (rcMonitor.bottom -
  // rcWork.bottom, typically 48 logical px on Win11 / 40 px on Win10) so the
  // docked bar fills the bottom empty strip with 0 px overlap and 0 px gap.
  const int work_bottom_gap_px =
      std::max<int>(0, mi.rcMonitor.bottom - mi.rcWork.bottom);
  const double work_bottom_gap_logical =
      static_cast<double>(work_bottom_gap_px) / dpr;
  if (work_bottom_gap_logical >= 32.0 && work_bottom_gap_logical <= 96.0) {
    docked_bar_height_px_ = work_bottom_gap_px;
    docked_bar_height_logical_ = work_bottom_gap_logical;
  } else {
    docked_bar_height_logical_ =
        std::clamp(static_cast<double>(base_bar_height_logical_), 44.0, 48.0);
    docked_bar_height_px_ =
        static_cast<int>(std::lround(docked_bar_height_logical_ * dpr));
  }

  const int bottom_zone_px =
      static_cast<int>(std::ceil(CurrentBottomZoneLogical() * dpr));

  int bottom_anchor_px =
      native_taskbar_hidden_ ? mi.rcMonitor.bottom : mi.rcWork.bottom;
  if (!native_taskbar_hidden_ && mi.rcWork.bottom == mi.rcMonitor.bottom) {
    bottom_anchor_px = mi.rcMonitor.bottom;
  }

  // Reserve enough upward headroom for the largest Start Menu preset while
  // never exceeding the current monitor's available height.
  const int max_headroom_px =
      std::max<int>(0, bottom_anchor_px - mi.rcMonitor.top - bottom_zone_px);
  const int desired_headroom_px =
      static_cast<int>(std::lround(kMenuHeadroomMaxLogical * dpr));
  const int headroom_px = std::min(desired_headroom_px, max_headroom_px);
  active_headroom_logical_ =
      std::max(0, static_cast<int>(std::floor(headroom_px / dpr)));
  const int total_height_px = bottom_zone_px + headroom_px;

  const int x_px = mi.rcMonitor.left;
  int y_px = bottom_anchor_px - total_height_px;
  if (y_px < mi.rcMonitor.top) {
    y_px = mi.rcMonitor.top;
  }
  home_x_px_ = x_px;
  home_y_px_ = y_px;

  if (hidden_for_fullscreen_) {
    SetWindowPos(self_hwnd_, nullptr, x_px, y_px, monitor_width_px,
                 total_height_px, SWP_NOACTIVATE | SWP_NOZORDER);
  } else {
    SetWindowPos(self_hwnd_, HWND_TOPMOST, x_px, y_px, monitor_width_px,
                 total_height_px, SWP_NOACTIVATE);
  }
  if (tray_proxy_.IsRunning()) {
    tray_proxy_.EnsureFront();
  }
  ApplyWindowRegion(monitor_width_px, total_height_px, dpr);

  if (capture_) {
    RECT cr{};
    POINT tl{0, 0};
    if (GetClientRect(self_hwnd_, &cr) && ClientToScreen(self_hwnd_, &tl)) {
      RECT screen_client{tl.x, tl.y, tl.x + cr.right, tl.y + cr.bottom};
      capture_->UpdateCaptureRect(screen_client);
      UpdateCaptureActiveHeight();
    }
  }
}

void TaskbarShell::ApplyWindowRegion(int width_px,
                                     int total_height_px,
                                     double dpr,
                                     bool bar_only,
                                     bool redraw) {
  if (!self_hwnd_ || width_px <= 0 || total_height_px <= 0) {
    return;
  }

  // A superellipse of radius R insets ~0.214*R at 45 deg, whereas a GDI
  // circular CreateRoundRectRgn of radius r insets ~0.293*r. Using
  // r = max(0, R*0.65 - 4) guarantees the 1-bit GDI click-through HRGN stays
  // ~1.5-2px strictly OUTSIDE Flutter's GPU anti-aliased superellipse edge so
  // it never chops jagged stair-steps into any glass corner.
  auto gdi_diam_for_superellipse = [dpr](double radius_logical) -> int {
    const double gdi_r = std::max(0.0, radius_logical * 0.65 - 4.0);
    return static_cast<int>(gdi_r * 2.0 * dpr + 0.5);
  };

  // Compute exact client-space rectangle of the target visible bar (floating
  // centered capsule vs full-width bottom docked bar) for click-through,
  // outside-click dismissal, and Magnification self-check probing.
  RECT visible_bar_rc{};
  if (is_docked_) {
    const int dock_h_px =
        docked_bar_height_px_ > 0
            ? docked_bar_height_px_
            : static_cast<int>(std::lround(docked_bar_height_logical_ * dpr));
    const int bar_top_px = std::max(0, total_height_px - dock_h_px);
    visible_bar_rc = RECT{0, bar_top_px, width_px, total_height_px};
  } else {
    const int float_w_px = std::min(
        width_px, static_cast<int>(std::lround(base_bar_width_logical_ * dpr)));
    const int float_h_px =
        static_cast<int>(std::lround(base_bar_height_logical_ * dpr));
    const int margin_px =
        static_cast<int>(std::lround(bottom_margin_logical_ * dpr));
    const int float_left_px = std::max(0, (width_px - float_w_px) / 2);
    const int float_right_px = std::min(width_px, float_left_px + float_w_px);
    const int float_bottom_px = std::max(1, total_height_px - margin_px);
    const int float_top_px = std::max(0, float_bottom_px - float_h_px);
    visible_bar_rc =
        RECT{float_left_px, float_top_px, float_right_px, float_bottom_px};
  }

  HRGN rgn = nullptr;
  if (dock_morph_active_) {
    // During the elastic spring morph, expose the union bottom strip + elastic
    // retract headroom once so Flutter's ShaderMask per-pixel alpha animates
    // smoothly with zero per-frame SetWindowRgn churn or top-rim clipping.
    const int bottom_zone_px = static_cast<int>(std::ceil(
        (CurrentBottomZoneLogical() + kMorphElasticHeadroomLogical) * dpr));
    const int union_top_px = std::max(0, total_height_px - bottom_zone_px);
    rgn = CreateRectRgn(0, union_top_px, width_px, total_height_px);
  } else if (is_docked_) {
    // Keep 1 logical px of anti-aliased top-rim headroom in the HRGN so the
    // settled docked region does not chop Flutter's bright top rim pixel row
    // when the morph ends.
    const int aa_pad_px = std::max(1, static_cast<int>(std::ceil(dpr)));
    const int rgn_top_px =
        std::max(0, static_cast<int>(visible_bar_rc.top) - aa_pad_px);
    rgn = CreateRectRgn(visible_bar_rc.left, rgn_top_px,
                        visible_bar_rc.right, visible_bar_rc.bottom);
  } else {
    const int bar_diam = gdi_diam_for_superellipse(bar_corner_radius_logical_);
    const int aa_pad_px = std::max(1, static_cast<int>(std::ceil(dpr)));
    const int rgn_left_px =
        std::max(0, static_cast<int>(visible_bar_rc.left) - aa_pad_px);
    const int rgn_top_px =
        std::max(0, static_cast<int>(visible_bar_rc.top) - aa_pad_px);
    const int rgn_right_px = std::min(
        width_px + 1, static_cast<int>(visible_bar_rc.right) + 1 + aa_pad_px);
    const int rgn_bottom_px =
        std::min(total_height_px + 1,
                 static_cast<int>(visible_bar_rc.bottom) + 1 + aa_pad_px);
    rgn = CreateRoundRectRgn(rgn_left_px, rgn_top_px, rgn_right_px,
                             rgn_bottom_px, bar_diam, bar_diam);
  }
  if (!rgn) {
    return;
  }

  if (capture_) {
    capture_->SetVisibleBarRectInClient(visible_bar_rc);
  }

  POINT bar_tl{0, 0};
  if (ClientToScreen(self_hwnd_, &bar_tl)) {
    bar_screen_rect_ = RECT{
        bar_tl.x + visible_bar_rc.left,
        bar_tl.y + visible_bar_rc.top,
        bar_tl.x + visible_bar_rc.right,
        bar_tl.y + visible_bar_rc.bottom,
    };
    if (tray_proxy_.IsRunning()) {
      tray_proxy_.SyncBounds(bar_screen_rect_);
    }
  }

  if (!bar_only && context_menu_open_ && context_menu_width_logical_ > 1.0 &&
      context_menu_height_logical_ > 1.0) {
    const int ml =
        static_cast<int>(std::floor(context_menu_left_logical_ * dpr));
    const int mr = static_cast<int>(
        std::ceil((context_menu_left_logical_ + context_menu_width_logical_) *
                  dpr));
    int mt = 0;
    int mb = 0;
    if (overlay_use_bottom_offset_) {
      mb = total_height_px -
           static_cast<int>(std::floor(overlay_bottom_offset_logical_ * dpr));
      mt = mb -
           static_cast<int>(std::ceil(context_menu_height_logical_ * dpr));
    } else {
      mt = static_cast<int>(std::floor(context_menu_top_logical_ * dpr));
      mb = static_cast<int>(
          std::ceil((context_menu_top_logical_ + context_menu_height_logical_) *
                    dpr));
    }
    mt = std::max(0, mt);
    mb = std::clamp(mb, mt + 1, total_height_px);
    const int mdiam = gdi_diam_for_superellipse(context_menu_radius_logical_);
    HRGN menu_rgn = CreateRoundRectRgn(ml, mt, mr + 1, mb + 1, mdiam, mdiam);
    if (menu_rgn) {
      CombineRgn(rgn, rgn, menu_rgn, RGN_OR);
      DeleteObject(menu_rgn);
    }

    POINT tl{0, 0};
    if (ClientToScreen(self_hwnd_, &tl)) {
      context_menu_screen_rect_ =
          RECT{tl.x + ml, tl.y + mt, tl.x + mr, tl.y + mb};
    }
  } else if (!bar_only) {
    SetRectEmpty(&context_menu_screen_rect_);
  }

  if (!bar_only && volume_popup_open_ && volume_popup_width_logical_ > 1.0 &&
      volume_popup_height_logical_ > 1.0) {
    const int vl =
        static_cast<int>(std::floor(volume_popup_left_logical_ * dpr));
    const int vr = static_cast<int>(
        std::ceil((volume_popup_left_logical_ + volume_popup_width_logical_) *
                  dpr));
    const int vb = std::clamp(
        total_height_px -
            static_cast<int>(
                std::floor(volume_popup_bottom_offset_logical_ * dpr)),
        1, total_height_px);
    const int vt = std::max(
        0, vb - static_cast<int>(std::ceil(volume_popup_height_logical_ * dpr)));
    const int vdiam = gdi_diam_for_superellipse(volume_popup_radius_logical_);
    HRGN vol_rgn = CreateRoundRectRgn(vl, vt, vr + 1, vb + 1, vdiam, vdiam);
    if (vol_rgn) {
      CombineRgn(rgn, rgn, vol_rgn, RGN_OR);
      DeleteObject(vol_rgn);
    }
  }

  if (!SetWindowRgn(self_hwnd_, rgn, redraw ? TRUE : FALSE)) {
    DeleteObject(rgn);
  }
}

void TaskbarShell::RefreshWindowRegion(bool bar_only, bool redraw) {
  if (!self_hwnd_) {
    return;
  }
  RECT cr{};
  if (GetClientRect(self_hwnd_, &cr)) {
    HMONITOR monitor = MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTONEAREST);
    UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
    double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;
    ApplyWindowRegion(cr.right - cr.left, cr.bottom - cr.top, dpr, bar_only,
                      redraw);
  }
}

bool TaskbarShell::ComputeActiveOverlayClientRect(
    int* out_exclude_bottom_px,
    RECT* out_rect,
    bool expand_full_strip) const {
  if (!self_hwnd_) {
    return false;
  }
  HMONITOR monitor = MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;
  const int bar_top_from_bottom_px = static_cast<int>(
      std::lround(CurrentVisualBarTopFromBottomLogical() * dpr));
  const int exclude_bottom_px = bar_top_from_bottom_px + 2;
  if (out_exclude_bottom_px) {
    *out_exclude_bottom_px = exclude_bottom_px;
  }

  RECT client_cr{};
  if (!GetClientRect(self_hwnd_, &client_cr)) {
    return false;
  }
  const int client_w_px = client_cr.right - client_cr.left;
  const int total_h_px = client_cr.bottom - client_cr.top;
  const int safe_bottom_px = std::max(0, total_h_px - exclude_bottom_px);

  RECT overlay_rc{};
  bool has_overlay_rc = false;
  if (context_menu_open_ && context_menu_width_logical_ > 1.0 &&
      context_menu_height_logical_ > 1.0) {
    const int l = static_cast<int>(std::floor(context_menu_left_logical_ * dpr));
    const int r = static_cast<int>(std::ceil(
        (context_menu_left_logical_ + context_menu_width_logical_) * dpr));
    int b = 0;
    int t = 0;
    if (overlay_use_bottom_offset_) {
      b = total_h_px -
          static_cast<int>(std::floor(overlay_bottom_offset_logical_ * dpr));
      t = b - static_cast<int>(std::ceil(context_menu_height_logical_ * dpr));
    } else {
      t = static_cast<int>(std::floor(context_menu_top_logical_ * dpr));
      b = static_cast<int>(std::ceil(
          (context_menu_top_logical_ + context_menu_height_logical_) * dpr));
    }
    overlay_rc = RECT{l, t, r, b};
    has_overlay_rc = true;
  } else if (volume_popup_open_ && volume_popup_width_logical_ > 1.0 &&
             volume_popup_height_logical_ > 1.0) {
    const int l = static_cast<int>(std::floor(volume_popup_left_logical_ * dpr));
    const int r = static_cast<int>(std::ceil(
        (volume_popup_left_logical_ + volume_popup_width_logical_) * dpr));
    const int b = total_h_px -
        static_cast<int>(std::floor(volume_popup_bottom_offset_logical_ * dpr));
    const int t =
        b - static_cast<int>(std::ceil(volume_popup_height_logical_ * dpr));
    overlay_rc = RECT{l, t, r, b};
    has_overlay_rc = true;
  }

  if (!has_overlay_rc) {
    return false;
  }

  if (expand_full_strip) {
    // Capture a full-width horizontal preview band above the taskbar so
    // gliding across adjacent icons with differing window counts (1 <-> 2/3/4)
    // reuses the exact same GPU texture with zero recapture or reallocation.
    const LONG min_strip_h = static_cast<LONG>(std::ceil(220.0 * dpr));
    overlay_rc.left = 0;
    overlay_rc.right =
        std::max<LONG>(overlay_rc.right, static_cast<LONG>(client_w_px));
    overlay_rc.bottom =
        std::max<LONG>(overlay_rc.bottom, static_cast<LONG>(safe_bottom_px));
    overlay_rc.top = std::min<LONG>(
        overlay_rc.top, std::max<LONG>(0L, overlay_rc.bottom - min_strip_h));
  }

  if (out_rect) {
    *out_rect = overlay_rc;
  }
  return true;
}

uint64_t TaskbarShell::CaptureSnapshotForActiveOverlay(
    bool had_previous_overlay,
    bool capture_full_strip) {
  if (!capture_ || !self_hwnd_) {
    return 0;
  }
  if (had_previous_overlay && !capture_->IsUsingMagnification()) {
    // Legacy GDI fallback only: hide DWM thumbnails and shrink HRGN back to
    // the bottom capsule before one DWM vsync so BitBlt never captures the
    // previous overlay. Use redraw=false to prevent synchronous GDI flash.
    // In Magnification mode self_hwnd_ is already excluded by DWM directly.
    HideWindowThumbnails();
    RefreshWindowRegion(true, false);
    DwmFlush();
  }

  int exclude_bottom_px = 0;
  RECT overlay_rc{};
  const bool has_overlay_rc = ComputeActiveOverlayClientRect(
      &exclude_bottom_px, &overlay_rc, capture_full_strip);

  return capture_->CaptureOverlaySnapshotAndFreeze(
      exclude_bottom_px, has_overlay_rc ? &overlay_rc : nullptr);
}

void TaskbarShell::SetContextMenuRegion(double left_logical,
                                        double top_logical,
                                        double width_logical,
                                        double height_logical,
                                        double radius_logical) {
  if (!self_hwnd_) {
    return;
  }
  ClearWindowThumbnails();
  const bool had_overlay = context_menu_open_ || volume_popup_open_;
  context_menu_open_ = true;
  overlay_use_bottom_offset_ = false;
  overlay_allows_focus_ = false;
  context_menu_left_logical_ = left_logical;
  context_menu_top_logical_ = top_logical;
  context_menu_width_logical_ = width_logical;
  context_menu_height_logical_ = height_logical;
  context_menu_radius_logical_ = std::clamp(radius_logical, 8.0, 32.0);
  CaptureSnapshotForActiveOverlay(had_overlay);
  RefreshWindowRegion(false);
  InstallContextMenuDismissHooks();
}

void TaskbarShell::UpdateCaptureActiveHeight() {
  if (!capture_ || !self_hwnd_) {
    return;
  }
  HMONITOR monitor = MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;
  // Compact live capture strictly matches the bottom morph zone + elastic
  // headroom (+ internal margin_px_ inside DesktopCapture), keeping live
  // buffer ~1 MB and preventing any Magnifier resize during morphs.
  const int zone_px = static_cast<int>(std::ceil(
      (CurrentBottomZoneLogical() + kMorphElasticHeadroomLogical) * dpr));
  capture_->SetBarHeightPx(zone_px);
}

void TaskbarShell::ScheduleNextFrameReveal(uint64_t target_generation) {
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kOverlayRevealTimerId);
    KillTimer(self_hwnd_, kOverlayRevealPresentTimerId);
    SetTimer(self_hwnd_, kOverlayRevealTimerId, 140, nullptr);
  }
  target_reveal_generation_ = target_generation;
  ++reveal_callback_seq_;
  reveal_waiting_ = true;
  if (shutting_down_.load(std::memory_order_acquire) || !self_hwnd_) {
    CommitPendingReveals();
    return;
  }
  if (capture_ && target_generation > 0) {
    // Wait for the raster thread to sample |target_generation| via an atomic
    // PostMessage hook instead of FlutterEngine::SetNextFrameCallback.
    capture_->SetOverlayConsumeNotify(target_generation, self_hwnd_,
                                      kWmRevealFrameReady);
  } else {
    SetTimer(self_hwnd_, kOverlayRevealPresentTimerId, 16, nullptr);
  }
}

void TaskbarShell::OnRevealFrameReadyMessage() {
  if (shutting_down_.load(std::memory_order_acquire) || !reveal_waiting_) {
    return;
  }
  if (capture_ && target_reveal_generation_ > 0 &&
      capture_->GetOverlayConsumedGeneration() < target_reveal_generation_) {
    capture_->SetOverlayConsumeNotify(target_reveal_generation_, self_hwnd_,
                                      kWmRevealFrameReady);
    return;
  }
  // Allow one frame (~16 ms) for the rasterized SwapChain buffer to present
  // before DwmFlush + SetWindowRgn exposes the overlay region.
  if (self_hwnd_) {
    SetTimer(self_hwnd_, kOverlayRevealPresentTimerId, 16, nullptr);
  } else {
    CommitPendingReveals();
  }
}

void TaskbarShell::OnOverlayRevealPresentTimer() {
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kOverlayRevealPresentTimerId);
  }
  if (shutting_down_.load(std::memory_order_acquire) || !reveal_waiting_) {
    return;
  }
  // Avoid synchronous DwmFlush() here: blocking the Flutter UI thread for an
  // extra VSync stalls the bottom taskbar's spring lens animation.
  CommitPendingReveals();
}

void TaskbarShell::OnOverlayRevealTimer() {
  CommitPendingReveals();
}

void TaskbarShell::OnOverlayCloseFallbackTimer() {
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kOverlayCloseFallbackTimerId);
  }
  ClearContextMenuRegion();
}

void TaskbarShell::CommitPendingReveals() {
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kOverlayRevealTimerId);
    KillTimer(self_hwnd_, kOverlayRevealPresentTimerId);
  }
  if (capture_) {
    capture_->ClearOverlayConsumeNotify();
  }
  ++reveal_callback_seq_;
  reveal_waiting_ = false;
  target_reveal_generation_ = 0;

  const bool do_overlay = pending_overlay_reveal_;
  const bool do_volume = pending_volume_reveal_;
  pending_overlay_reveal_ = false;
  pending_volume_reveal_ = false;

  auto pending_res = std::move(pending_overlay_result_);

  if (self_hwnd_ && !shutting_down_.load(std::memory_order_acquire)) {
    if ((do_overlay && context_menu_open_) || (do_volume && volume_popup_open_)) {
      // Pass redraw=false when expanding over an already-fresh DirectComposition
      // SwapChain buffer so Win32 never forces a synchronous GDI erase/flash.
      RefreshWindowRegion(false, false);
    }

    if (do_overlay && context_menu_open_) {
      LONG_PTR ex = GetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE);
      if (overlay_allows_focus_) {
        if ((ex & WS_EX_NOACTIVATE) != 0) {
          SetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE, ex & ~WS_EX_NOACTIVATE);
        }
        HWND fg = GetForegroundWindow();
        if (fg != self_hwnd_) {
          const DWORD fg_tid = fg ? GetWindowThreadProcessId(fg, nullptr) : 0;
          const DWORD cur_tid = GetCurrentThreadId();
          const bool attached =
              (fg_tid != 0 && fg_tid != cur_tid) &&
              (AttachThreadInput(fg_tid, cur_tid, TRUE) != FALSE);
          BringWindowToTop(self_hwnd_);
          SetForegroundWindow(self_hwnd_);
          if (attached) {
            AttachThreadInput(fg_tid, cur_tid, FALSE);
          }
        }
        if (HWND child = GetWindow(self_hwnd_, GW_CHILD)) {
          SetFocus(child);
        }
      } else if ((ex & WS_EX_NOACTIVATE) == 0) {
        SetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE, ex | WS_EX_NOACTIVATE);
      }
      InstallContextMenuDismissHooks();
    }
  }

  if (pending_res) {
    pending_res->Success();
  }
}

void TaskbarShell::SetOverlayPanelRegion(
    double left_logical,
    double bottom_offset_logical,
    double width_logical,
    double height_logical,
    double radius_logical,
    double /*required_headroom_logical*/,
    bool allow_focus,
    bool capture_full_strip,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (!self_hwnd_) {
    if (result) result->Success();
    return;
  }
  KillTimer(self_hwnd_, kOverlayCloseFallbackTimerId);
  const bool had_overlay = context_menu_open_ || volume_popup_open_;
  const bool rect_changed =
      !context_menu_open_ || !overlay_use_bottom_offset_ ||
      std::abs(context_menu_left_logical_ - left_logical) > 0.5 ||
      std::abs(overlay_bottom_offset_logical_ - std::max(0.0, bottom_offset_logical)) > 0.5 ||
      std::abs(context_menu_width_logical_ - width_logical) > 0.5 ||
      std::abs(context_menu_height_logical_ - height_logical) > 0.5;

  context_menu_open_ = true;
  overlay_use_bottom_offset_ = true;
  overlay_allows_focus_ = allow_focus;
  context_menu_left_logical_ = left_logical;
  overlay_bottom_offset_logical_ = std::max(0.0, bottom_offset_logical);
  context_menu_width_logical_ = width_logical;
  context_menu_height_logical_ = height_logical;
  context_menu_radius_logical_ = std::clamp(radius_logical, 8.0, 36.0);

  if (pending_overlay_result_) {
    auto stale = std::move(pending_overlay_result_);
    stale->Success();
  }

  int exclude_bottom_px = 0;
  RECT exact_rc{};
  const bool snapshot_covers =
      had_overlay && capture_ &&
      ComputeActiveOverlayClientRect(&exclude_bottom_px, &exact_rc, false) &&
      capture_->OverlaySnapshotCovers(exclude_bottom_px, exact_rc);

  if (rect_changed || !snapshot_covers) {
    if (snapshot_covers) {
      // Existing overlay strip already covers the new bounds: update
      // SetWindowRgn immediately with zero recapture, zero GPU texture churn,
      // and zero UI-thread stalls, while waking adaptive capture cadence.
      if (capture_) {
        capture_->NotifyActivity();
      }
      pending_overlay_reveal_ = true;
      if (!reveal_waiting_) {
        CommitPendingReveals();
      }
      if (result) {
        result->Success(flutter::EncodableValue(BuildBackdropMetricsMap()));
      }
      return;
    }

    // Capture ONE clean, uncovered snapshot (full horizontal preview strip for
    // window previews so subsequent icon-to-icon glides hit the fast reuse path)
    // BEFORE SetWindowRgn expands, immediately return updated overlay metrics,
    // and defer SetWindowRgn until Flutter's raster thread has sampled this
    // generation (zero flash, zero deadlock).
    const uint64_t target_gen =
        CaptureSnapshotForActiveOverlay(had_overlay, capture_full_strip);
    pending_overlay_reveal_ = true;
    if (result) {
      result->Success(flutter::EncodableValue(BuildBackdropMetricsMap()));
    }
    ScheduleNextFrameReveal(target_gen);
    return;
  }

  pending_overlay_reveal_ = true;
  CommitPendingReveals();
  if (result) {
    result->Success(flutter::EncodableValue(BuildBackdropMetricsMap()));
  }
}

void TaskbarShell::ToggleShowDesktop() {
  if (shutting_down_.load(std::memory_order_acquire)) return;
  // Close transient overlays first so the desktop toggle is shown cleanly.
  if (context_menu_open_ || volume_popup_open_) {
    PrepareOverlayDismissForAction();
    if (channel_) {
      channel_->InvokeMethod("onDismissContextMenu", nullptr);
    }
  }
  // Prefer Explorer's own "Show desktop" toggle: it minimizes all app windows
  // and restores them on the next call with native Windows semantics.
  IShellDispatch* shell = nullptr;
  HRESULT hr = CoCreateInstance(CLSID_Shell, nullptr, CLSCTX_LOCAL_SERVER,
                                IID_PPV_ARGS(&shell));
  if (SUCCEEDED(hr) && shell) {
    IShellDispatch4* shell4 = nullptr;
    hr = shell->QueryInterface(__uuidof(IShellDispatch4),
                               reinterpret_cast<void**>(&shell4));
    shell->Release();
    if (SUCCEEDED(hr) && shell4) {
      hr = shell4->ToggleDesktop();
      shell4->Release();
      if (SUCCEEDED(hr)) {
        return;
      }
    }
  }

  // Fallback: enumerate top-level app windows and minimize / restore them.
  std::vector<HWND> still_minimized;
  for (HWND h : show_desktop_minimized_) {
    if (h && IsWindow(h) && IsIconic(h)) {
      still_minimized.push_back(h);
    }
  }
  if (!still_minimized.empty()) {
    for (HWND h : still_minimized) {
      if (IsWindow(h)) {
        ShowWindowAsync(h, SW_RESTORE);
      }
    }
    if (show_desktop_foreground_ && IsWindow(show_desktop_foreground_)) {
      SetForegroundWindow(show_desktop_foreground_);
    }
    show_desktop_minimized_.clear();
    show_desktop_foreground_ = nullptr;
    return;
  }

  show_desktop_minimized_.clear();
  show_desktop_foreground_ = nullptr;
  const DWORD self_pid = GetCurrentProcessId();
  HWND fg = GetForegroundWindow();
  struct EnumCtx {
    DWORD self_pid;
    std::vector<HWND>* out;
  } ctx{self_pid, &show_desktop_minimized_};
  EnumWindows(
      [](HWND hwnd, LPARAM lparam) -> BOOL {
        auto* c = reinterpret_cast<EnumCtx*>(lparam);
        if (!hwnd || !IsWindowVisible(hwnd) || IsIconic(hwnd)) return TRUE;
        DWORD pid = 0;
        GetWindowThreadProcessId(hwnd, &pid);
        if (pid == 0 || pid == c->self_pid) return TRUE;
        if (hwnd == GetShellWindow() || hwnd == GetDesktopWindow()) {
          return TRUE;
        }
        LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        if ((ex & WS_EX_TOOLWINDOW) != 0) return TRUE;
        HWND owner = GetWindow(hwnd, GW_OWNER);
        if (owner != nullptr && (ex & WS_EX_APPWINDOW) == 0) return TRUE;
        if (IsWindowCloaked(hwnd)) return TRUE;
        wchar_t cls[128] = {};
        GetClassNameW(hwnd, cls, 128);
        if (wcscmp(cls, L"Shell_TrayWnd") == 0 ||
            wcscmp(cls, L"Shell_SecondaryTrayWnd") == 0 ||
            wcscmp(cls, L"WorkerW") == 0 ||
            wcscmp(cls, L"Progman") == 0) {
          return TRUE;
        }
        RECT rc{};
        if (!GetWindowRect(hwnd, &rc)) return TRUE;
        if (rc.right - rc.left < 80 || rc.bottom - rc.top < 50) {
          return TRUE;
        }
        c->out->push_back(hwnd);
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&ctx));

  if (show_desktop_minimized_.empty()) return;
  if (fg && fg != self_hwnd_ && fg != GetDesktopWindow() &&
      fg != GetShellWindow()) {
    show_desktop_foreground_ = fg;
  }
  for (HWND h : show_desktop_minimized_) {
    ShowWindowAsync(h, SW_MINIMIZE);
  }
}

void TaskbarShell::PrepareOverlayDismissForAction() {
  UninstallContextMenuDismissHooks();
  tray_rightclick_menu_active_ = false;
  tray_rightclick_pid_ = 0;
  fullscreen_hotkey_return_hwnd_ = nullptr;
  if (self_hwnd_ && overlay_allows_focus_) {
    overlay_allows_focus_ = false;
    LONG_PTR ex = GetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE);
    if ((ex & WS_EX_NOACTIVATE) == 0) {
      SetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE, ex | WS_EX_NOACTIVATE);
    }
  }
  if (context_menu_open_ && self_hwnd_) {
    KillTimer(self_hwnd_, kOverlayCloseFallbackTimerId);
    SetTimer(self_hwnd_, kOverlayCloseFallbackTimerId, 520, nullptr);
  }
}

void TaskbarShell::ClearContextMenuRegion(bool restore_fullscreen_focus) {
  ClearWindowThumbnails();
  UninstallContextMenuDismissHooks();
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kOverlayCloseFallbackTimerId);
  }
  pending_overlay_reveal_ = false;
  if (pending_overlay_result_) {
    auto stale = std::move(pending_overlay_result_);
    stale->Success();
  }
  if (!pending_volume_reveal_) {
    ++reveal_callback_seq_;
    reveal_waiting_ = false;
    target_reveal_generation_ = 0;
    if (capture_) {
      capture_->ClearOverlayConsumeNotify();
    }
    if (self_hwnd_) {
      KillTimer(self_hwnd_, kOverlayRevealTimerId);
      KillTimer(self_hwnd_, kOverlayRevealPresentTimerId);
    }
  }
  const bool was_open = context_menu_open_;
  const bool had_focus = overlay_allows_focus_;
  HWND return_hwnd = fullscreen_hotkey_return_hwnd_;
  fullscreen_hotkey_return_hwnd_ = nullptr;
  context_menu_open_ = false;
  overlay_use_bottom_offset_ = false;
  overlay_allows_focus_ = false;
  tray_rightclick_menu_active_ = false;
  tray_rightclick_pid_ = 0;
  tray_rightclick_started_ms_ = 0;
  tray_rightclick_repositioned_hwnd_ = nullptr;
  fullscreen_hotkey_grace_until_ms_ = 0;
  SetRectEmpty(&context_menu_screen_rect_);

  if (self_hwnd_ && had_focus) {
    LONG_PTR ex = GetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE);
    if ((ex & WS_EX_NOACTIVATE) == 0) {
      SetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE, ex | WS_EX_NOACTIVATE);
    }
  }

  if (was_open) {
    RefreshWindowRegion(false, false);
    UpdateCaptureActiveHeight();
    if (!volume_popup_open_ && capture_) {
      capture_->ReleaseOverlaySnapshot();
      capture_->SetOverlayFrozen(false);
    }
  }

  if (restore_fullscreen_focus && self_hwnd_ &&
      !shutting_down_.load(std::memory_order_acquire)) {
    if (return_hwnd && return_hwnd != self_hwnd_ &&
        GetForegroundWindow() == self_hwnd_ && IsWindow(return_hwnd) &&
        IsWindowVisible(return_hwnd) && !IsIconic(return_hwnd)) {
      SetForegroundWindow(return_hwnd);
      // If UIPI prevented a Medium-IL taskbar from directly calling
      // SetForegroundWindow() on an elevated fullscreen game, hiding our
      // foreground HWND lets win32k return focus directly to the game below.
      if (GetForegroundWindow() == self_hwnd_) {
        HMONITOR bar_mon =
            MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTOPRIMARY);
        HMONITOR ret_mon =
            MonitorFromWindow(return_hwnd, MONITOR_DEFAULTTONEAREST);
        MONITORINFO mi{};
        mi.cbSize = sizeof(mi);
        RECT frame{};
        const bool have_frame =
            SUCCEEDED(DwmGetWindowAttribute(return_hwnd,
                                            DWMWA_EXTENDED_FRAME_BOUNDS, &frame,
                                            sizeof(frame))) ||
            (GetWindowRect(return_hwnd, &frame) != FALSE);
        if (bar_mon && ret_mon == bar_mon && GetMonitorInfoW(bar_mon, &mi) &&
            have_frame &&
            IsWindowFullscreenOnMonitor(return_hwnd, frame, mi.rcMonitor,
                                        mi.rcWork)) {
          hidden_for_fullscreen_ = true;
          tooltip_.Hide();
          ShowWindow(self_hwnd_, SW_HIDE);
          if (capture_) {
            capture_->SetEnabled(false);
          }
          return;
        }
      }
    }
    UpdateFullscreenAutoHide();
  }
}

void TaskbarShell::SetVolumePopupRegion(double left_logical,
                                        double bottom_offset_logical,
                                        double width_logical,
                                        double height_logical,
                                        double radius_logical) {
  if (!self_hwnd_) {
    return;
  }
  ClearWindowThumbnails();
  const bool had_overlay = context_menu_open_ || volume_popup_open_;
  const bool rect_changed =
      !volume_popup_open_ ||
      std::abs(volume_popup_left_logical_ - left_logical) > 0.5 ||
      std::abs(volume_popup_bottom_offset_logical_ - std::max(0.0, bottom_offset_logical)) > 0.5 ||
      std::abs(volume_popup_width_logical_ - width_logical) > 0.5 ||
      std::abs(volume_popup_height_logical_ - height_logical) > 0.5;

  volume_popup_open_ = true;
  volume_popup_left_logical_ = left_logical;
  volume_popup_bottom_offset_logical_ = std::max(0.0, bottom_offset_logical);
  volume_popup_width_logical_ = width_logical;
  volume_popup_height_logical_ = height_logical;
  volume_popup_radius_logical_ = std::clamp(radius_logical, 8.0, 32.0);
  int exclude_bottom_px = 0;
  RECT exact_rc{};
  const bool snapshot_covers =
      had_overlay && capture_ &&
      ComputeActiveOverlayClientRect(&exclude_bottom_px, &exact_rc, false) &&
      capture_->OverlaySnapshotCovers(exclude_bottom_px, exact_rc);
  if (rect_changed || !snapshot_covers) {
    const uint64_t target_gen = CaptureSnapshotForActiveOverlay(had_overlay);
    pending_volume_reveal_ = true;
    ScheduleNextFrameReveal(target_gen);
    return;
  }
  RefreshWindowRegion(false, false);
}

void TaskbarShell::ClearVolumePopupRegion() {
  pending_volume_reveal_ = false;
  if (!pending_overlay_reveal_) {
    ++reveal_callback_seq_;
    reveal_waiting_ = false;
    target_reveal_generation_ = 0;
    if (capture_) {
      capture_->ClearOverlayConsumeNotify();
    }
    if (self_hwnd_) {
      KillTimer(self_hwnd_, kOverlayRevealTimerId);
      KillTimer(self_hwnd_, kOverlayRevealPresentTimerId);
    }
  }
  if (!volume_popup_open_) {
    return;
  }
  volume_popup_open_ = false;
  RefreshWindowRegion(false, false);
  UpdateCaptureActiveHeight();
  if (!context_menu_open_ && capture_) {
    capture_->ReleaseOverlaySnapshot();
    capture_->SetOverlayFrozen(false);
  }
}

void TaskbarShell::InstallContextMenuDismissHooks() {
  if (!context_menu_mouse_hook_) {
    context_menu_mouse_hook_ = SetWindowsHookExW(
        WH_MOUSE_LL, &TaskbarShell::ContextMenuMouseProc, nullptr, 0);
  }
  if (!context_menu_key_hook_) {
    context_menu_key_hook_ = SetWindowsHookExW(
        WH_KEYBOARD_LL, &TaskbarShell::ContextMenuKeyProc, nullptr, 0);
  }
}

void TaskbarShell::UninstallContextMenuDismissHooks() {
  if (context_menu_mouse_hook_) {
    UnhookWindowsHookEx(context_menu_mouse_hook_);
    context_menu_mouse_hook_ = nullptr;
  }
  if (context_menu_key_hook_) {
    UnhookWindowsHookEx(context_menu_key_hook_);
    context_menu_key_hook_ = nullptr;
  }
}

LRESULT CALLBACK TaskbarShell::ContextMenuMouseProc(int code,
                                                    WPARAM wparam,
                                                    LPARAM lparam) {
  if (code == HC_ACTION &&
      (wparam == WM_LBUTTONDOWN || wparam == WM_RBUTTONDOWN ||
       wparam == WM_MBUTTONDOWN || wparam == WM_LBUTTONUP)) {
    TaskbarShell* self = active_instance_;
    if (self && self->context_menu_open_ && self->self_hwnd_) {
      const auto* ms = reinterpret_cast<const MSLLHOOKSTRUCT*>(lparam);
      if (ms && !PtInRect(&self->context_menu_screen_rect_, ms->pt)) {
        if (self->tray_rightclick_menu_active_) {
          HWND under = WindowFromPoint(ms->pt);
          HWND root = under ? GetAncestor(under, GA_ROOT) : nullptr;
          DWORD under_pid = 0;
          if (root) {
            GetWindowThreadProcessId(root, &under_pid);
          }
          const std::wstring cls = root ? GetWindowClassNameStr(root) : L"";
          const bool is_tray_popup_menu =
              (cls == L"#32768") ||
              (cls == L"Xaml_WindowedPopupClass") ||
              (self->tray_rightclick_pid_ != 0 &&
               under_pid == self->tray_rightclick_pid_);
          if (wparam == WM_LBUTTONDOWN && is_tray_popup_menu) {
            // Let the user's click land cleanly on the tray app's context menu
            // item first; dismiss our overflow panel on WM_LBUTTONUP instead.
            return CallNextHookEx(nullptr, code, wparam, lparam);
          }
          if (wparam == WM_LBUTTONUP) {
            if (is_tray_popup_menu) {
              self->tray_rightclick_menu_active_ = false;
              self->tray_rightclick_pid_ = 0;
              PostMessageW(self->self_hwnd_, kWmDismissContextMenu, 0, 0);
            }
            return CallNextHookEx(nullptr, code, wparam, lparam);
          }
        }
        // Let clicks inside our own taskbar capsule pass straight to Flutter so
        // toggle buttons (Tray chevron / Start / Control Center) can cleanly
        // toggle-close on WM_LBUTTONUP instead of being dismissed on
        // WM_LBUTTONDOWN and immediately re-opened on WM_LBUTTONUP.
        if (PtInRect(&self->bar_screen_rect_, ms->pt) &&
            (wparam == WM_LBUTTONDOWN || wparam == WM_RBUTTONDOWN ||
             wparam == WM_LBUTTONUP)) {
          if (wparam != WM_LBUTTONUP) {
            self->tray_rightclick_menu_active_ = false;
            self->tray_rightclick_pid_ = 0;
          }
          return CallNextHookEx(nullptr, code, wparam, lparam);
        }
        if (wparam != WM_LBUTTONUP) {
          // Clicking an IME candidate window (e.g. Microsoft Pinyin / Sogou /
          // WeType / Rime) floating outside the popup bounds must NOT dismiss
          // a focusable search or Start Menu overlay.
          if (self->overlay_allows_focus_) {
            HWND under = WindowFromPoint(ms->pt);
            HWND root = under ? GetAncestor(under, GA_ROOT) : nullptr;
            if (root && root != self->self_hwnd_) {
              const std::wstring cls = GetWindowClassNameStr(root);
              const std::wstring exe = GetProcessExeLower(root);
              const bool is_ime_popup =
                  (exe == L"textinputhost.exe" || exe == L"ctfmon.exe" ||
                   exe.find(L"sogou") != std::wstring::npos ||
                   exe.find(L"wetype") != std::wstring::npos ||
                   exe.find(L"weasel") != std::wstring::npos ||
                   exe.find(L"baiduime") != std::wstring::npos ||
                   exe.find(L"qqpinyin") != std::wstring::npos ||
                   exe.find(L"qqpy") != std::wstring::npos ||
                   cls.find(L"IME") != std::wstring::npos ||
                   cls.find(L"Candidate") != std::wstring::npos ||
                   cls.find(L"CiceroUI") != std::wstring::npos ||
                   cls.find(L"Sogou") != std::wstring::npos ||
                   cls.find(L"WeType") != std::wstring::npos ||
                   cls.find(L"Weasel") != std::wstring::npos ||
                   cls == L"IPTip_Main_Window");
              if (is_ime_popup) {
                return CallNextHookEx(nullptr, code, wparam, lparam);
              }
            }
          }
          self->tray_rightclick_menu_active_ = false;
          self->tray_rightclick_pid_ = 0;
          PostMessageW(self->self_hwnd_, kWmDismissContextMenu, 0, 0);
        }
      }
    }
  }
  return CallNextHookEx(nullptr, code, wparam, lparam);
}

LRESULT CALLBACK TaskbarShell::ContextMenuKeyProc(int code,
                                                  WPARAM wparam,
                                                  LPARAM lparam) {
  if (code == HC_ACTION &&
      (wparam == WM_KEYDOWN || wparam == WM_SYSKEYDOWN)) {
    TaskbarShell* self = active_instance_;
    if (self && self->context_menu_open_ && self->self_hwnd_) {
      const auto* ks = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lparam);
      if (ks && ks->dwExtraInfo == kInjectedKeyTag) {
        return CallNextHookEx(nullptr, code, wparam, lparam);
      }
      if (ks && ks->vkCode == VK_ESCAPE) {
        // When a focusable popup (Everything Search / Start Menu / WinX) owns
        // foreground focus, let the active IME and Flutter key handler process
        // Escape (cancel IME composition -> clear query -> dismiss popup).
        if (self->overlay_allows_focus_ &&
            GetForegroundWindow() == self->self_hwnd_) {
          return CallNextHookEx(nullptr, code, wparam, lparam);
        }
        PostMessageW(self->self_hwnd_, kWmDismissContextMenu, 0, 0);
      }
    }
  }
  return CallNextHookEx(nullptr, code, wparam, lparam);
}

void TaskbarShell::OnDismissContextMenuMessage() {
  // Uninstall hooks and release activation immediately so the user's outside
  // click lands cleanly, while keeping SetWindowRgn alive long enough for
  // Flutter's ~210ms smooth exit animation (which then calls clearOverlayPanel;
  // kOverlayCloseFallbackTimerId guarantees cleanup even if Dart is busy).
  UninstallContextMenuDismissHooks();
  tray_rightclick_menu_active_ = false;
  tray_rightclick_pid_ = 0;
  if (self_hwnd_ && overlay_allows_focus_) {
    overlay_allows_focus_ = false;
    LONG_PTR ex = GetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE);
    if ((ex & WS_EX_NOACTIVATE) == 0) {
      SetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE, ex | WS_EX_NOACTIVATE);
    }
  }
  if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
    if (self_hwnd_) {
      KillTimer(self_hwnd_, kOverlayCloseFallbackTimerId);
      SetTimer(self_hwnd_, kOverlayCloseFallbackTimerId, 520, nullptr);
    }
    channel_->InvokeMethod("onDismissContextMenu", nullptr);
  } else {
    ClearContextMenuRegion();
  }
}

void TaskbarShell::ResetWinKeyTracking() {
  lwin_down_ = false;
  rwin_down_ = false;
  lwin_forwarded_ = false;
  rwin_forwarded_ = false;
  win_combo_used_ = false;
  win_combo_non_mod_ = false;
  swallowed_combo_vk_ = 0;
  win_down_tick_ms_ = 0;
}

void TaskbarShell::InstallGlobalHotkeyHook() {
  if (!global_hotkey_hook_) {
    global_hotkey_hook_ = SetWindowsHookExW(
        WH_KEYBOARD_LL, &TaskbarShell::GlobalHotkeyProc, nullptr, 0);
  }
}

void TaskbarShell::UninstallGlobalHotkeyHook() {
  if (global_hotkey_hook_) {
    UnhookWindowsHookEx(global_hotkey_hook_);
    global_hotkey_hook_ = nullptr;
  }
  ResetWinKeyTracking();
}

LRESULT CALLBACK TaskbarShell::GlobalHotkeyProc(int code,
                                                WPARAM wparam,
                                                LPARAM lparam) {
  TaskbarShell* self = active_instance_;
  if (code != HC_ACTION || !self || !self->self_hwnd_ ||
      self->shutting_down_.load(std::memory_order_acquire)) {
    return CallNextHookEx(nullptr, code, wparam, lparam);
  }

  const auto* ks = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lparam);
  if (!ks || ks->dwExtraInfo == kInjectedKeyTag) {
    return CallNextHookEx(nullptr, code, wparam, lparam);
  }

  const bool is_down = (wparam == WM_KEYDOWN || wparam == WM_SYSKEYDOWN);
  const bool is_up = (wparam == WM_KEYUP || wparam == WM_SYSKEYUP);
  const DWORD vk = ks->vkCode;

  auto is_modifier_vk = [](DWORD v) -> bool {
    return v == VK_SHIFT || v == VK_LSHIFT || v == VK_RSHIFT ||
           v == VK_CONTROL || v == VK_LCONTROL || v == VK_RCONTROL ||
           v == VK_MENU || v == VK_LMENU || v == VK_RMENU;
  };

  // Swallow-on-DOWN strategy for VK_LWIN/VK_RWIN:
  // - Solo Win and our intercepted combos (Win+X / Win+A / Win+S / Win+L) NEVER
  //   reach win32k at all (zero SendInput required, immune to game anti-cheat
  //   LLKHF_INJECTED filtering and RIT timing races).
  // - Any other system Win combo (Win+D/E/R/Tab/Space/Arrow/Shift+S/etc.)
  //   atomically replays [VK_LWIN DOWN, vk DOWN] via SendInput and preserves
  //   the strict invariant: win32k sees Win UP iff win32k saw Win DOWN.
  if (vk == VK_LWIN || vk == VK_RWIN) {
    const bool any_intercept =
        self->intercept_start_menu_ || self->intercept_winx_ ||
        self->intercept_quick_settings_ || self->intercept_search_;
    if (!any_intercept) {
      return CallNextHookEx(nullptr, code, wparam, lparam);
    }

    if (is_down) {
      const bool was_down = self->lwin_down_ || self->rwin_down_;
      self->win_down_tick_ms_ = GetTickCount64();
      if (!was_down) {
        self->win_combo_used_ = false;
        self->win_combo_non_mod_ = false;
        self->swallowed_combo_vk_ = 0;
        const bool other_mods_already_down =
            (GetAsyncKeyState(VK_CONTROL) & 0x8000) != 0 ||
            (GetAsyncKeyState(VK_MENU) & 0x8000) != 0 ||
            (GetAsyncKeyState(VK_SHIFT) & 0x8000) != 0;
        if (other_mods_already_down) {
          // Chord initiated with Ctrl/Alt/Shift first (e.g. Ctrl+Win+Left,
          // Shift+Win+S, Ctrl+Shift+Win+B): forward natively immediately.
          if (vk == VK_LWIN) {
            self->lwin_down_ = true;
            self->lwin_forwarded_ = true;
          } else {
            self->rwin_down_ = true;
            self->rwin_forwarded_ = true;
          }
          self->win_combo_used_ = true;
          return CallNextHookEx(nullptr, code, wparam, lparam);
        }
      }

      if (vk == VK_LWIN) self->lwin_down_ = true;
      if (vk == VK_RWIN) self->rwin_down_ = true;

      if (self->lwin_forwarded_ || self->rwin_forwarded_) {
        if (vk == VK_LWIN) self->lwin_forwarded_ = true;
        if (vk == VK_RWIN) self->rwin_forwarded_ = true;
        return CallNextHookEx(nullptr, code, wparam, lparam);
      }
      return 1;
    }

    if (is_up) {
      const bool this_down =
          (vk == VK_LWIN) ? self->lwin_down_ : self->rwin_down_;
      const bool this_forwarded =
          (vk == VK_LWIN) ? self->lwin_forwarded_ : self->rwin_forwarded_;
      const bool was_solo =
          (self->lwin_down_ || self->rwin_down_) && !self->win_combo_used_;
      const bool mod_only_combo =
          self->win_combo_used_ && !self->win_combo_non_mod_;

      if (vk == VK_LWIN) {
        self->lwin_down_ = false;
        self->lwin_forwarded_ = false;
      } else {
        self->rwin_down_ = false;
        self->rwin_forwarded_ = false;
      }
      if (!self->lwin_down_ && !self->rwin_down_) {
        self->win_combo_used_ = false;
        self->win_combo_non_mod_ = false;
        self->lwin_forwarded_ = false;
        self->rwin_forwarded_ = false;
        self->win_down_tick_ms_ = 0;
      }

      if (was_solo && self->intercept_start_menu_) {
        PostMessageW(self->self_hwnd_, kWmGlobalHotkey, kHotkeyStartMenu, 0);
        if (!this_forwarded) {
          return 1;
        }
        InjectWinSuppressDummyKey();
        return CallNextHookEx(nullptr, code, wparam, lparam);
      }

      if (this_forwarded) {
        if (mod_only_combo && !self->lwin_forwarded_ && !self->rwin_forwarded_) {
          InjectWinSuppressDummyKey();
        }
        return CallNextHookEx(nullptr, code, wparam, lparam);
      }

      if (this_down) {
        return 1;
      }
      return CallNextHookEx(nullptr, code, wparam, lparam);
    }
  }

  if (is_up && self->swallowed_combo_vk_ != 0 &&
      vk == self->swallowed_combo_vk_) {
    self->swallowed_combo_vk_ = 0;
    return 1;
  }

  const bool win_held = self->lwin_down_ || self->rwin_down_;
  if (win_held && is_down) {
    // Self-heal if a secure desktop / UAC / mode switch dropped Win KEYUP.
    if (self->lwin_forwarded_ || self->rwin_forwarded_) {
      const bool phys_win_down =
          ((GetAsyncKeyState(VK_LWIN) & 0x8000) != 0) ||
          ((GetAsyncKeyState(VK_RWIN) & 0x8000) != 0);
      if (!phys_win_down) {
        self->ResetWinKeyTracking();
        return CallNextHookEx(nullptr, code, wparam, lparam);
      }
    } else if (self->win_down_tick_ms_ != 0 &&
               (GetTickCount64() - self->win_down_tick_ms_) > 8000) {
      self->ResetWinKeyTracking();
      return CallNextHookEx(nullptr, code, wparam, lparam);
    }

    // Ignore hardware auto-repeat of keys that were ALREADY held before Win was
    // pressed (e.g., holding W/A/S/D while walking in a game and tapping Win).
    if (!self->lwin_forwarded_ && !self->rwin_forwarded_ &&
        (GetAsyncKeyState(static_cast<int>(vk)) & 0x8000) != 0) {
      return CallNextHookEx(nullptr, code, wparam, lparam);
    }

    self->win_combo_used_ = true;
    if (!is_modifier_vk(vk)) {
      self->win_combo_non_mod_ = true;
    }
    if (self->swallowed_combo_vk_ == vk) {
      self->swallowed_combo_vk_ = 0;
    }

    if (!self->lwin_forwarded_ && !self->rwin_forwarded_) {
      const bool other_mods =
          (GetAsyncKeyState(VK_CONTROL) & 0x8000) != 0 ||
          (GetAsyncKeyState(VK_MENU) & 0x8000) != 0 ||
          (GetAsyncKeyState(VK_SHIFT) & 0x8000) != 0;
      if (!other_mods) {
        if (vk == 'X' && self->intercept_winx_) {
          self->swallowed_combo_vk_ = vk;
          PostMessageW(self->self_hwnd_, kWmGlobalHotkey, kHotkeyWinX, 0);
          return 1;
        }
        if (vk == 'A' && self->intercept_quick_settings_) {
          self->swallowed_combo_vk_ = vk;
          PostMessageW(self->self_hwnd_, kWmGlobalHotkey, kHotkeyQuickSettings,
                       0);
          return 1;
        }
        if (vk == 'S' && self->intercept_search_) {
          self->swallowed_combo_vk_ = vk;
          PostMessageW(self->self_hwnd_, kWmGlobalHotkey, kHotkeySearch, 0);
          return 1;
        }
        if (vk == 'L') {
          // Synthetic SendInput Win+L is ignored by Winlogon for security;
          // invoke LockWorkStation() directly on the UI thread instead.
          self->ResetWinKeyTracking();
          self->swallowed_combo_vk_ = vk;
          PostMessageW(self->self_hwnd_, kWmGlobalHotkey,
                       kHotkeyLockWorkstation, 0);
          return 1;
        }
      }

      // Forward any other system Win combo (Win+D/E/R/Tab/Space/Arrow/Shift+S)
      // atomically in exact [Win DOWN, vk DOWN] order.
      const WORD win_vk = self->lwin_down_ ? VK_LWIN : VK_RWIN;
      INPUT inputs[2] = {};
      inputs[0].type = INPUT_KEYBOARD;
      inputs[0].ki.wVk = win_vk;
      inputs[0].ki.wScan =
          static_cast<WORD>(MapVirtualKeyW(win_vk, MAPVK_VK_TO_VSC));
      inputs[0].ki.dwFlags = KEYEVENTF_EXTENDEDKEY;
      inputs[0].ki.dwExtraInfo = kInjectedKeyTag;

      inputs[1].type = INPUT_KEYBOARD;
      inputs[1].ki.wVk = static_cast<WORD>(vk);
      inputs[1].ki.wScan = static_cast<WORD>(ks->scanCode);
      inputs[1].ki.dwFlags =
          ((ks->flags & LLKHF_EXTENDED) != 0) ? KEYEVENTF_EXTENDEDKEY : 0;
      inputs[1].ki.dwExtraInfo = kInjectedKeyTag;

      const UINT sent = SendInput(2, inputs, sizeof(INPUT));
      if (sent == 2) {
        if (win_vk == VK_LWIN) {
          self->lwin_forwarded_ = true;
        } else {
          self->rwin_forwarded_ = true;
        }
        return 1;
      }
      if (sent == 1) {
        if (win_vk == VK_LWIN) {
          self->lwin_forwarded_ = true;
        } else {
          self->rwin_forwarded_ = true;
        }
      }
    }
  }

  return CallNextHookEx(nullptr, code, wparam, lparam);
}

void TaskbarShell::RevealFromFullscreenForHotkey(WPARAM hotkey_id) {
  if (!self_hwnd_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }

  HWND fg_before = GetForegroundWindow();
  HWND return_candidate = nullptr;
  if (fg_before && fg_before != self_hwnd_ &&
      GetProcessExeLower(fg_before) != L"startmenuexperiencehost.exe") {
    return_candidate = fg_before;
  } else if (last_foreground_hwnd_ && last_foreground_hwnd_ != self_hwnd_ &&
             GetProcessExeLower(last_foreground_hwnd_) !=
                 L"startmenuexperiencehost.exe") {
    return_candidate = last_foreground_hwnd_;
  }
  if (return_candidate && IsWindow(return_candidate) &&
      IsWindowVisible(return_candidate) && !IsIconic(return_candidate)) {
    fullscreen_hotkey_return_hwnd_ = return_candidate;
  }

  fullscreen_hotkey_grace_until_ms_ = GetTickCount64() + 1200;
  hidden_for_fullscreen_ = false;

  // Keep the taskbar in floating capsule mode over fullscreen games/videos and
  // pull exclusive fullscreen (D3D/Vulkan FSE) windows cleanly back to desktop
  // composition so our Liquid Glass bar + Start/Search/WinX/Control Center
  // appear immediately on top with fresh live refraction.
  UpdateDockState(true, true);
  LayoutFloatingWindow(false);

  const bool need_activate =
      (hotkey_id == kHotkeyStartMenu || hotkey_id == kHotkeySearch ||
       hotkey_id == kHotkeyWinX || hotkey_id == kHotkeyQuickSettings);
  if (need_activate) {
    LONG_PTR ex = GetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE);
    if ((ex & WS_EX_NOACTIVATE) != 0) {
      SetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE, ex & ~WS_EX_NOACTIVATE);
    }
    ShowWindow(self_hwnd_, SW_SHOW);
    HWND fg = GetForegroundWindow();
    if (fg != self_hwnd_) {
      const DWORD fg_tid = fg ? GetWindowThreadProcessId(fg, nullptr) : 0;
      const DWORD cur_tid = GetCurrentThreadId();
      const bool attached =
          (fg_tid != 0 && fg_tid != cur_tid) &&
          (AttachThreadInput(fg_tid, cur_tid, TRUE) != FALSE);
      BringWindowToTop(self_hwnd_);
      SetForegroundWindow(self_hwnd_);
      if (attached) {
        AttachThreadInput(fg_tid, cur_tid, FALSE);
      }
    }
  } else {
    ShowWindow(self_hwnd_, SW_SHOWNOACTIVATE);
  }

  if (capture_) {
    capture_->SetEnabled(true);
    capture_->NotifyTargetWindowShown();
  }
  if (tray_proxy_.IsRunning()) {
    tray_proxy_.EnsureFront();
  }
}

void TaskbarShell::OnHijackNativeStartMessage(HWND start_hwnd) {
  if (!self_hwnd_ || shutting_down_.load(std::memory_order_acquire) ||
      !intercept_start_menu_) {
    return;
  }
  if (!start_hwnd || !IsWindow(start_hwnd) || !IsWindowVisible(start_hwnd) ||
      IsWindowCloaked(start_hwnd)) {
    return;
  }

  const ULONGLONG now = GetTickCount64();

  // Preserve the fullscreen game HWND even if the 500 ms fullscreen check timer
  // happened to unhide self_hwnd_ right as StartMenuExperienceHost opened.
  if (!fullscreen_hotkey_return_hwnd_ && last_foreground_hwnd_ &&
      last_foreground_hwnd_ != self_hwnd_ &&
      IsWindow(last_foreground_hwnd_) &&
      IsWindowVisible(last_foreground_hwnd_) &&
      !IsIconic(last_foreground_hwnd_) &&
      GetProcessExeLower(last_foreground_hwnd_) !=
          L"startmenuexperiencehost.exe") {
    HMONITOR bar_mon = MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTOPRIMARY);
    HMONITOR prev_mon =
        MonitorFromWindow(last_foreground_hwnd_, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    RECT frame{};
    const bool have_frame =
        SUCCEEDED(DwmGetWindowAttribute(last_foreground_hwnd_,
                                        DWMWA_EXTENDED_FRAME_BOUNDS, &frame,
                                        sizeof(frame))) ||
        (GetWindowRect(last_foreground_hwnd_, &frame) != FALSE);
    if (bar_mon && prev_mon == bar_mon && GetMonitorInfoW(bar_mon, &mi) &&
        have_frame &&
        IsWindowFullscreenOnMonitor(last_foreground_hwnd_, frame, mi.rcMonitor,
                                    mi.rcWork)) {
      fullscreen_hotkey_return_hwnd_ = last_foreground_hwnd_;
      fullscreen_hotkey_grace_until_ms_ = now + 1200;
    }
  }

  // Take foreground AWAY from StartMenuExperienceHost FIRST (while it is the
  // Medium-IL/AppContainer foreground window, so SetForegroundWindow succeeds
  // even when our taskbar is unelevated and the underlying game is elevated!).
  // Losing foreground naturally dismisses Windows 11 Start Menu cleanly
  // without ever handing focus back to the elevated game.
  const bool was_hidden = hidden_for_fullscreen_ || !IsWindowVisible(self_hwnd_);
  bool cleared_noactivate = false;
  if (was_hidden) {
    RevealFromFullscreenForHotkey(kHotkeyStartMenu);
  } else {
    LONG_PTR ex = GetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE);
    if ((ex & WS_EX_NOACTIVATE) != 0) {
      SetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE, ex & ~WS_EX_NOACTIVATE);
      cleared_noactivate = true;
    }
    HWND fg = GetForegroundWindow();
    if (fg != self_hwnd_) {
      const DWORD fg_tid = fg ? GetWindowThreadProcessId(fg, nullptr) : 0;
      const DWORD cur_tid = GetCurrentThreadId();
      const bool attached =
          (fg_tid != 0 && fg_tid != cur_tid) &&
          (AttachThreadInput(fg_tid, cur_tid, TRUE) != FALSE);
      BringWindowToTop(self_hwnd_);
      SetForegroundWindow(self_hwnd_);
      if (attached) {
        AttachThreadInput(fg_tid, cur_tid, FALSE);
      }
    }
  }

  // Fallback only if StartMenuExperienceHost still holds foreground focus.
  if (GetForegroundWindow() == start_hwnd && IsWindowVisible(start_hwnd)) {
    SendKeyStroke(VK_ESCAPE, false);
    SendKeyStroke(VK_ESCAPE, true);
  }

  const bool recent_hotkey =
      (last_start_hotkey_ms_ != 0 && (now - last_start_hotkey_ms_) <= 500);
  const bool recent_hijack =
      (last_native_start_hijack_ms_ != 0 &&
       (now - last_native_start_hijack_ms_) <= 350);
  if (!recent_hotkey && !recent_hijack && !context_menu_open_) {
    last_native_start_hijack_ms_ = now;
    OnGlobalHotkeyMessage(kHotkeyStartMenu);
  } else if (cleared_noactivate && !overlay_allows_focus_ && !recent_hotkey) {
    LONG_PTR ex = GetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE);
    if ((ex & WS_EX_NOACTIVATE) == 0) {
      SetWindowLongPtrW(self_hwnd_, GWL_EXSTYLE, ex | WS_EX_NOACTIVATE);
    }
  }
}

void TaskbarShell::OnGlobalHotkeyMessage(WPARAM hotkey_id) {
  if (shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  if (hotkey_id == kHotkeyLockWorkstation) {
    LockWorkStation();
    return;
  }
  if (!channel_) {
    return;
  }
  std::string name;
  switch (hotkey_id) {
    case kHotkeyWinX:
      name = "winX";
      break;
    case kHotkeyQuickSettings:
      name = "quickSettings";
      break;
    case kHotkeyStartMenu:
      name = "startMenu";
      last_start_hotkey_ms_ = GetTickCount64();
      break;
    case kHotkeySearch:
      name = "search";
      break;
    default:
      return;
  }
  if (hidden_for_fullscreen_ || (self_hwnd_ && !IsWindowVisible(self_hwnd_))) {
    RevealFromFullscreenForHotkey(hotkey_id);
  }
  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("action")] = flutter::EncodableValue(name);
  channel_->InvokeMethod(
      "onGlobalHotkey",
      std::make_unique<flutter::EncodableValue>(std::move(payload)));
}

void TaskbarShell::ExecuteWinXAction(const std::string& action) {
  auto launch = [](const wchar_t* verb, const wchar_t* file,
                   const wchar_t* params = nullptr) -> bool {
    return process_elevation::LaunchUnelevated(
        file ? std::wstring(file) : std::wstring(),
        params ? std::wstring(params) : std::wstring(), L"",
        verb ? std::wstring(verb) : std::wstring(L"open"), SW_SHOWNORMAL);
  };

  if (action == "appsFeatures") {
    launch(L"open", L"ms-settings:appsfeatures");
  } else if (action == "powerOptions") {
    launch(L"open", L"ms-settings:powersleep");
  } else if (action == "eventViewer") {
    launch(L"open", L"eventvwr.msc");
  } else if (action == "system") {
    launch(L"open", L"ms-settings:about");
  } else if (action == "deviceManager") {
    launch(L"open", L"devmgmt.msc");
  } else if (action == "networkConnections") {
    launch(L"open", L"ms-settings:network");
  } else if (action == "diskManagement") {
    launch(L"open", L"diskmgmt.msc");
  } else if (action == "computerManagement") {
    launch(L"open", L"compmgmt.msc");
  } else if (action == "terminal") {
    if (!launch(L"open", L"wt.exe")) {
      launch(L"open", L"powershell.exe");
    }
  } else if (action == "terminalAdmin") {
    if (!launch(L"runas", L"wt.exe")) {
      launch(L"runas", L"powershell.exe");
    }
  } else if (action == "taskManager") {
    launch(L"open", L"taskmgr.exe");
  } else if (action == "settings") {
    launch(L"open", L"ms-settings:");
  } else if (action == "explorer") {
    launch(L"open", L"explorer.exe");
  } else if (action == "search") {
    SendWinCombo('S');
  } else if (action == "run") {
    Microsoft::WRL::ComPtr<IShellDispatch2> shell;
    if (SUCCEEDED(CoCreateInstance(CLSID_Shell, nullptr, CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&shell))) &&
        shell) {
      shell->FileRun();
    } else {
      SendWinCombo('R');
    }
  } else if (action == "desktop") {
    Microsoft::WRL::ComPtr<IShellDispatch4> shell;
    if (SUCCEEDED(CoCreateInstance(CLSID_Shell, nullptr, CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&shell))) &&
        shell) {
      shell->ToggleDesktop();
    } else {
      SendWinCombo('D');
    }
  } else if (action == "lock") {
    LockWorkStation();
  } else if (action == "sleep") {
    SetSuspendState(FALSE, FALSE, FALSE);
  } else if (action == "signOut") {
    ExitWindowsEx(EWX_LOGOFF, 0);
  } else if (action == "restart") {
    shell_panels::InitiatePowerActionWithUpdates(true, false);
  } else if (action == "shutdown") {
    shell_panels::InitiatePowerActionWithUpdates(false, false);
  } else if (action == "updateAndRestart") {
    shell_panels::InitiatePowerActionWithUpdates(true, true);
  } else if (action == "updateAndShutdown") {
    shell_panels::InitiatePowerActionWithUpdates(false, true);
  }
}

void TaskbarShell::SetNativeTaskbarHidden(bool hidden) {
  native_taskbar_hidden_ = hidden;

  if (hidden) {
    g_native_taskbar_hidden.store(true);
    if (HWND primary = TrayProxy::FindRealExplorerTrayWnd()) {
      if (!g_has_saved_primary_exstyle.exchange(true)) {
        LONG_PTR orig_ex = GetWindowLongPtrW(primary, GWL_EXSTYLE) &
                           ~static_cast<LONG_PTR>(WS_EX_TRANSPARENT);
        BYTE cur_alpha = 255;
        DWORD cur_flags = 0;
        if ((orig_ex & WS_EX_LAYERED) != 0 &&
            GetLayeredWindowAttributes(primary, nullptr, &cur_alpha,
                                       &cur_flags) != FALSE &&
            (cur_flags & LWA_ALPHA) != 0 && cur_alpha < 255) {
          orig_ex &= ~static_cast<LONG_PTR>(WS_EX_LAYERED);
        }
        g_saved_primary_exstyle.store(orig_ex);
      }
      LONG_PTR base_ex = g_saved_primary_exstyle.load();
      SetWindowLongPtrW(primary, GWL_EXSTYLE,
                        base_ex | WS_EX_LAYERED | WS_EX_TRANSPARENT);
      SetLayeredWindowAttributes(primary, 0, 0, LWA_ALPHA);
      HRGN empty_rgn = CreateRectRgn(0, 0, 0, 0);
      if (empty_rgn && !SetWindowRgn(primary, empty_rgn, FALSE)) {
        DeleteObject(empty_rgn);
      }
      // Keep Shell_TrayWnd WS_VISIBLE while alpha=0 & region=empty so Explorer's
      // XAML overflow island opens smoothly with zero visual taskbar flash.
      if (!IsWindowVisible(primary)) {
        ShowWindow(primary, SW_SHOWNA);
      }
      if (tray_proxy_.IsRunning()) {
        tray_proxy_.EnsureFront();
      }
    }

    HWND secondary = nullptr;
    while ((secondary = FindWindowExW(nullptr, secondary,
                                      L"Shell_SecondaryTrayWnd", nullptr)) !=
           nullptr) {
      ShowWindow(secondary, SW_HIDE);
    }
  } else {
    RestoreTaskbarWindowsImpl();
  }

  LayoutFloatingWindow(true);
}

void TaskbarShell::OnCaptureBackendChanged() {
  if (!self_hwnd_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  // Synchronize WDA_NONE (Magnification) vs WDA_EXCLUDEFROMCAPTURE (GDI
  // fallback) whenever the capture backend transitions in either direction.
  SetExcludeFromCapture(true);
}

void TaskbarShell::SetExcludeFromCapture(bool exclude) {
  exclude_from_capture_ = exclude;
  if (!self_hwnd_) {
    return;
  }
  if (capture_ && capture_->IsUsingMagnification()) {
    // Magnification excludes self_hwnd_ & tooltip_hwnd_ purely inside DWM for
    // our own capture control, so both windows stay WDA_NONE (always visible
    // to third-party screenshot/recording tools) while keeping live refraction.
    SetWindowDisplayAffinity(self_hwnd_, WDA_NONE);
    tooltip_.SetExcludeFromCapture(false);
    capture_->SetScreenshotFrozen(false);
    return;
  }
  if (!exclude) {
    // Legacy GDI fallback screenshot-friendly mode: capture ONE clean snapshot
    // while WDA_EXCLUDEFROMCAPTURE is still active and freeze background
    // capture BEFORE exposing the taskbar to screenshots.
    SetWindowDisplayAffinity(self_hwnd_, WDA_EXCLUDEFROMCAPTURE);
    tooltip_.SetExcludeFromCapture(true);
    if (capture_) {
      capture_->CaptureFullSnapshotAndScreenshotFreeze();
    }
    SetWindowDisplayAffinity(self_hwnd_, WDA_NONE);
    tooltip_.SetExcludeFromCapture(false);
  } else {
    SetWindowDisplayAffinity(self_hwnd_, WDA_EXCLUDEFROMCAPTURE);
    tooltip_.SetExcludeFromCapture(true);
    if (capture_) {
      capture_->NotifyGdiAffinityApplied();
      capture_->SetScreenshotFrozen(false);
    }
  }
}

bool TaskbarShell::ClientLogicalToScreen(double logical_x,
                                         int* out_screen_x,
                                         int* out_bar_top_y,
                                         double* out_dpr) const {
  if (!self_hwnd_) {
    return false;
  }
  HMONITOR monitor = MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;

  POINT tl{0, 0};
  RECT cr{};
  if (!ClientToScreen(self_hwnd_, &tl) || !GetClientRect(self_hwnd_, &cr)) {
    return false;
  }
  const int total_h_px = cr.bottom - cr.top;
  const int visual_bar_top_from_bottom_px = static_cast<int>(
      std::lround(CurrentVisualBarTopFromBottomLogical() * dpr));
  *out_screen_x = tl.x + static_cast<int>(std::lround(logical_x * dpr));
  *out_bar_top_y = tl.y + std::max(0, total_h_px - visual_bar_top_from_bottom_px);
  if (out_dpr) {
    *out_dpr = dpr;
  }
  return true;
}

void TaskbarShell::GuardTrayContextMenuPosition(HWND hwnd) {
  if (!hwnd || !IsWindow(hwnd) || !IsWindowVisible(hwnd) ||
      hwnd == self_hwnd_ || hwnd == tray_rightclick_repositioned_hwnd_) {
    return;
  }
  const HWND root = GetAncestor(hwnd, GA_ROOT);
  if (!root || root == self_hwnd_ || root == tray_rightclick_repositioned_hwnd_) {
    return;
  }

  DWORD pid = 0;
  GetWindowThreadProcessId(root, &pid);
  if (pid == GetCurrentProcessId()) {
    return;
  }

  const std::wstring cls = GetWindowClassNameStr(root);
  const bool is_standard_menu =
      (cls == L"#32768") || (cls == L"Xaml_WindowedPopupClass");
  const bool is_target_pid =
      (tray_rightclick_pid_ != 0 && pid == tray_rightclick_pid_);
  if (!is_standard_menu && !is_target_pid) {
    return;
  }
  // Ignore unrelated system chrome / shadow / tooltip windows.
  if (cls == L"SysShadow" || cls == L"Shell_TrayWnd" ||
      cls == L"Shell_SecondaryTrayWnd" || cls == L"tooltips_class32" ||
      cls == L"LIQUID_GLASS_TASKBAR_TOOLTIP") {
    return;
  }

  RECT mr{};
  if (!GetWindowRect(root, &mr)) {
    return;
  }
  const int mw = mr.right - mr.left;
  const int mh = mr.bottom - mr.top;
  if (mw < 40 || mh < 24 || mw > 620 || mh > 860) {
    return;
  }

  if (!is_standard_menu) {
    // Only rescue frameless popup / menu windows, never normal top-level app
    // windows that happened to appear after clicking a tray icon.
    const LONG_PTR style = GetWindowLongPtrW(root, GWL_STYLE);
    const bool is_popup_menu =
        ((style & WS_POPUP) != 0) && ((style & WS_CAPTION) == 0);
    if (!is_popup_menu) {
      return;
    }
  }

  HMONITOR monitor =
      MonitorFromPoint(tray_rightclick_anchor_pt_, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!monitor || !GetMonitorInfoW(monitor, &mi)) {
    return;
  }

  // Shortest distance from the menu rectangle to the clicked anchor point.
  const LONG nearest_x =
      std::clamp(tray_rightclick_anchor_pt_.x, mr.left, mr.right);
  const LONG nearest_y =
      std::clamp(tray_rightclick_anchor_pt_.y, mr.top, mr.bottom);
  const int dx = static_cast<int>(tray_rightclick_anchor_pt_.x - nearest_x);
  const int dy = static_cast<int>(tray_rightclick_anchor_pt_.y - nearest_y);
  const int dist_sq = dx * dx + dy * dy;

  const int mon_h = mi.rcMonitor.bottom - mi.rcMonitor.top;
  const bool anchor_in_lower_half =
      tray_rightclick_anchor_pt_.y > mi.rcMonitor.top + mon_h / 2;
  const bool drifted_to_screen_top =
      anchor_in_lower_half && (mr.top <= mi.rcMonitor.top + 80) && (dy > 160);
  const bool wildly_displaced = dist_sq > (320 * 320);

  if (!drifted_to_screen_top && !wildly_displaced) {
    return;
  }

  // Anchor the rescued menu cleanly right above the clicked tray tile (falling
  // back to just below if screen top is tight) within the monitor work area.
  const RECT& work = mi.rcWork;
  const int anchor_x = tray_rightclick_anchor_pt_.x;
  const int anchor_top =
      (tray_rightclick_tile_rect_.bottom > tray_rightclick_tile_rect_.top)
          ? tray_rightclick_tile_rect_.top
          : tray_rightclick_anchor_pt_.y;
  const int anchor_bottom =
      (tray_rightclick_tile_rect_.bottom > tray_rightclick_tile_rect_.top)
          ? tray_rightclick_tile_rect_.bottom
          : tray_rightclick_anchor_pt_.y;

  int tx = anchor_x;
  if (tx + mw > work.right - 4) {
    tx = anchor_x - mw;
  }
  tx = std::clamp<int>(tx, work.left + 4,
                       std::max<int>(work.left + 4, work.right - mw - 4));

  int ty = anchor_top - mh - 4;
  if (ty < work.top + 4) {
    ty = anchor_bottom + 4;
  }
  ty = std::clamp<int>(ty, work.top + 4,
                       std::max<int>(work.top + 4, work.bottom - mh - 4));

  SetWindowPos(root, HWND_TOPMOST, tx, ty, 0, 0,
               SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
  tray_rightclick_repositioned_hwnd_ = root;
}

void TaskbarShell::ShowHoverTooltip(const std::string& utf8_text,
                                    double anchor_x_logical,
                                    bool is_dark,
                                    bool has_anchor_y,
                                    double anchor_y_logical) {
  int screen_x = 0;
  int bar_top_y = 0;
  double dpr = 1.0;
  if (!ClientLogicalToScreen(anchor_x_logical, &screen_x, &bar_top_y, &dpr)) {
    return;
  }
  int anchor_y_px = bar_top_y;
  if (has_anchor_y && self_hwnd_) {
    POINT tl{0, 0};
    if (ClientToScreen(self_hwnd_, &tl)) {
      anchor_y_px = tl.y + static_cast<int>(std::lround(anchor_y_logical * dpr));
    }
  }
  tooltip_.Show(Utf8ToWide(utf8_text), screen_x, anchor_y_px, dpr, is_dark);
}

void TaskbarShell::OpenSettingsWindow() {
  if (HWND existing = FindWindowW(nullptr, kSettingsWindowTitle)) {
    ShowWindow(existing, SW_RESTORE);
    SetForegroundWindow(existing);
    return;
  }

  wchar_t exe_path[MAX_PATH] = {};
  DWORD len = GetModuleFileNameW(nullptr, exe_path, ARRAYSIZE(exe_path));
  if (len == 0 || len >= ARRAYSIZE(exe_path)) {
    return;
  }

  std::wstring cmd = std::wstring(L"\"") + exe_path + L"\" --settings";
  std::vector<wchar_t> cmd_buf(cmd.begin(), cmd.end());
  cmd_buf.push_back(L'\0');

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};
  if (CreateProcessW(exe_path, cmd_buf.data(), nullptr, nullptr, FALSE, 0,
                     nullptr, nullptr, &si, &pi)) {
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
  }
}

void TaskbarShell::OnCopyData(const COPYDATASTRUCT* cds) {
  if (!cds || !cds->lpData || cds->cbData == 0) {
    return;
  }
  std::string payload(static_cast<const char*>(cds->lpData),
                      static_cast<size_t>(cds->cbData));
  while (!payload.empty() && payload.back() == '\0') {
    payload.pop_back();
  }
  if (cds->dwData == kCopyDataConfig) {
    SaveConfigJson(payload);
    ApplyLayoutConfigFromJson(payload, true);
    if (channel_) {
      flutter::EncodableMap args;
      args[flutter::EncodableValue("json")] = flutter::EncodableValue(payload);
      args[flutter::EncodableValue("backdrop")] =
          flutter::EncodableValue(BuildBackdropMetricsMap());
      channel_->InvokeMethod(
          "onConfigUpdated",
          std::make_unique<flutter::EncodableValue>(std::move(args)));
    }
  } else if (cds->dwData == kCopyDataCommand) {
    if (payload == "recenter") {
      LayoutFloatingWindow(true);
      if (channel_) {
        channel_->InvokeMethod(
            "onBackdropChanged",
            std::make_unique<flutter::EncodableValue>(
                BuildBackdropMetricsMap()));
      }
    } else if (payload == "retry_mag") {
      if (capture_) {
        capture_->RequestRetryMagnification();
      }
    } else if (payload == "quit") {
      tooltip_.Hide();
      SetNativeTaskbarHidden(false);
      if (self_hwnd_) {
        PostMessageW(self_hwnd_, WM_CLOSE, 0, 0);
      }
    } else if (payload == "quit_replace") {
      tooltip_.Hide();
      SetSuppressRestoreOnExit(true);
      if (self_hwnd_) {
        PostMessageW(self_hwnd_, WM_CLOSE, 0, 0);
      }
    }
  }
}

void TaskbarShell::SnapshotVisibleFlyouts() {
  pre_flyout_hwnds_.clear();
  EnumWindows(
      [](HWND hwnd, LPARAM lparam) -> BOOL {
        auto* set = reinterpret_cast<std::unordered_set<int64_t>*>(lparam);
        if (IsWindowVisible(hwnd) && !IsWindowCloaked(hwnd)) {
          set->insert(static_cast<int64_t>(reinterpret_cast<intptr_t>(hwnd)));
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&pre_flyout_hwnds_));
}

void TaskbarShell::PreAlignFlyoutWindow(HWND target,
                                        int anchor_screen_x,
                                        int bar_top_screen_y) const {
  if (!target || !IsWindow(target)) {
    return;
  }
  RECT r{};
  if (!GetWindowRect(target, &r)) {
    return;
  }
  const int w = r.right - r.left;
  const int h = r.bottom - r.top;
  if (w < 40 || h < 40) {
    return;
  }

  HMONITOR monitor = MonitorFromPoint(POINT{anchor_screen_x, bar_top_screen_y},
                                      MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!GetMonitorInfoW(monitor, &mi)) {
    return;
  }
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;

  const int margin = static_cast<int>(10.0 * dpr);
  const int gap = static_cast<int>(10.0 * dpr);
  int min_x = static_cast<int>(mi.rcMonitor.left) + margin;
  int max_x = std::max(min_x, static_cast<int>(mi.rcMonitor.right) - w - margin);
  int new_x = std::clamp(anchor_screen_x - w / 2, min_x, max_x);

  int min_y = static_cast<int>(mi.rcMonitor.top) + margin;
  int max_y =
      std::max(min_y, static_cast<int>(mi.rcMonitor.bottom) - h - margin);
  int new_y = std::clamp(bar_top_screen_y - h - gap, min_y, max_y);

  SetWindowPos(target, nullptr, new_x, new_y, 0, 0,
               SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

bool TaskbarShell::IsFullscreenAppActive() const {
  if (!self_hwnd_ || power_paused_.load(std::memory_order_acquire)) {
    return false;
  }

  // Always verify the ACTUAL foreground window FIRST. Windows frequently keeps
  // reporting QUNS_RUNNING_D3D_FULL_SCREEN even after the user Alt-Tabs out of
  // a borderless/DXGI game (e.g. VALORANT) onto a normal desktop window; blindly
  // trusting SHQueryUserNotificationState strands the taskbar hidden.
  HWND fg = GetForegroundWindow();
  if (!fg || fg == self_hwnd_ || !IsWindowVisible(fg) || IsIconic(fg)) {
    return false;
  }

  // Fast-path geometry rejection (<1 us) BEFORE any DWM / OpenProcess syscalls:
  // 99% of normal desktop windows do not cover the entire taskbar monitor.
  HMONITOR bar_mon = MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTOPRIMARY);
  HMONITOR fg_mon = MonitorFromWindow(fg, MONITOR_DEFAULTTONEAREST);
  if (!bar_mon || fg_mon != bar_mon) {
    return false;
  }

  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!GetMonitorInfoW(bar_mon, &mi)) {
    return false;
  }

  RECT fg_rect{};
  if (!GetWindowRect(fg, &fg_rect)) {
    return false;
  }

  const bool covers_monitor =
      fg_rect.left <= mi.rcMonitor.left + 1 &&
      fg_rect.top <= mi.rcMonitor.top + 1 &&
      fg_rect.right >= mi.rcMonitor.right - 1 &&
      fg_rect.bottom >= mi.rcMonitor.bottom - 1;
  if (!covers_monitor) {
    return false;
  }

  if (IsWindowCloaked(fg)) {
    return false;
  }

  const std::wstring cls = GetWindowClassNameStr(fg);
  if (cls == L"Progman" || cls == L"WorkerW" || cls == L"SHELLDLL_DefView" ||
      cls == L"Shell_TrayWnd" || cls == L"Shell_SecondaryTrayWnd" ||
      cls == L"TopLevelWindowForOverflowXamlIsland" ||
      cls == L"NotifyIconOverflowWindow" ||
      cls == L"LIQUID_GLASS_TASKBAR_TOOLTIP" ||
      cls == L"ApplicationManager_ImmersiveShellWindow") {
    return false;
  }

  const std::wstring exe = GetProcessExeLower(fg);
  if (exe == L"startmenuexperiencehost.exe" || exe == L"searchhost.exe" ||
      exe == L"searchapp.exe" || exe == L"shellexperiencehost.exe" ||
      exe == L"shellhost.exe" || exe == L"textinputhost.exe") {
    return false;
  }

  // 1. Exclusive Direct3D / Vulkan / OpenGL fullscreen game (confirmed to be
  //    the active foreground window covering this monitor).
  QUERY_USER_NOTIFICATION_STATE quns = QUNS_ACCEPTS_NOTIFICATIONS;
  if (SUCCEEDED(SHQueryUserNotificationState(&quns))) {
    if (quns == QUNS_RUNNING_D3D_FULL_SCREEN) {
      return true;
    }
  }

  // 2. Borderless-fullscreen game, F11 browser, and fullscreen video detection.
  const LONG_PTR style = GetWindowLongPtrW(fg, GWL_STYLE);
  const bool has_standard_frame =
      ((style & WS_CAPTION) == WS_CAPTION) &&
      ((style & WS_THICKFRAME) == WS_THICKFRAME);

  // Borderless fullscreen games / F11 video players lack a standard window
  // caption+thickframe, or explicitly span past the work area without WS_MAXIMIZE.
  if (!has_standard_frame) {
    return true;
  }
  if (mi.rcWork.bottom < mi.rcMonitor.bottom && !IsZoomed(fg)) {
    return true;
  }
  return false;
}

bool TaskbarShell::IsWindowFullscreenOnMonitor(HWND hwnd,
                                               const RECT& frame,
                                               const RECT& rc_monitor,
                                               const RECT& rc_work) const {
  if (!hwnd) {
    return false;
  }
  const bool covers_monitor =
      frame.left <= rc_monitor.left + 2 &&
      frame.top <= rc_monitor.top + 2 &&
      frame.right >= rc_monitor.right - 2 &&
      frame.bottom >= rc_monitor.bottom - 2;
  if (!covers_monitor) {
    return false;
  }

  // When the monitor work area reserves space for the taskbar (default), any
  // visible app window whose frame spans the entire monitor all the way to
  // rc_monitor does NOT yield taskbar space (fullscreen games, F11 browsers,
  // HTML5/player fullscreen videos) and must keep the taskbar floating.
  const bool has_work_area_margin =
      (rc_work.bottom < rc_monitor.bottom - 4) ||
      (rc_work.top > rc_monitor.top + 4) ||
      (rc_work.left > rc_monitor.left + 4) ||
      (rc_work.right < rc_monitor.right - 4);
  if (has_work_area_margin) {
    return true;
  }

  // Fallback if Windows native taskbar auto-hide makes rc_work == rc_monitor:
  // distinguish fullscreen games/players from standard maximized windows.
  if (IsZoomed(hwnd) == FALSE) {
    return true;
  }
  const LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_STYLE);
  const bool has_standard_frame =
      ((style & WS_CAPTION) == WS_CAPTION) &&
      ((style & WS_THICKFRAME) == WS_THICKFRAME);
  if (!has_standard_frame) {
    return true;
  }
  if (hwnd == GetForegroundWindow()) {
    QUERY_USER_NOTIFICATION_STATE quns = QUNS_ACCEPTS_NOTIFICATIONS;
    if (SUCCEEDED(SHQueryUserNotificationState(&quns)) &&
        quns == QUNS_RUNNING_D3D_FULL_SCREEN) {
      return true;
    }
  }
  return false;
}

void TaskbarShell::UpdateFullscreenAutoHide() {
  if (!self_hwnd_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }

  const bool overlay_protect =
      context_menu_open_ || volume_popup_open_ ||
      (fullscreen_hotkey_grace_until_ms_ != 0 &&
       GetTickCount64() < fullscreen_hotkey_grace_until_ms_);
  const bool fullscreen = !overlay_protect && IsFullscreenAppActive();
  if (fullscreen && !hidden_for_fullscreen_) {
    hidden_for_fullscreen_ = true;
    tooltip_.Hide();
    ShowWindow(self_hwnd_, SW_HIDE);
    if (capture_) {
      capture_->SetEnabled(false);
    }
  } else if (!fullscreen && hidden_for_fullscreen_) {
    hidden_for_fullscreen_ = false;
    ShowWindow(self_hwnd_, SW_SHOWNOACTIVATE);
    LayoutFloatingWindow(false);
    UpdateDockState(true, true);
    if (capture_) {
      capture_->SetEnabled(true);
      capture_->NotifyTargetWindowShown();
    }
  } else if (!fullscreen && !hidden_for_fullscreen_ &&
             !power_paused_.load(std::memory_order_acquire) &&
             !IsWindowVisible(self_hwnd_)) {
    // Self-heal if an external fullscreen mode switch hid our HWND.
    ShowWindow(self_hwnd_, SW_SHOWNOACTIVATE);
    LayoutFloatingWindow(false);
    UpdateDockState(true, true);
    if (capture_) {
      capture_->SetEnabled(true);
      capture_->NotifyTargetWindowShown();
    }
  }
}

void TaskbarShell::OnFullscreenCheckTimer() {
  UpdateFullscreenAutoHide();
  UpdateDockState(false, false);
  if (tray_proxy_.IsRunning()) {
    tray_proxy_.EnsureFront();
  }
}

bool TaskbarShell::IsWindowBeingDraggedOrResized(HWND hwnd) const {
  if (!hwnd || !IsWindow(hwnd)) {
    return false;
  }
  const DWORD tid = GetWindowThreadProcessId(hwnd, nullptr);
  if (tid != 0) {
    GUITHREADINFO gti{};
    gti.cbSize = sizeof(gti);
    if (GetGUIThreadInfo(tid, &gti) && (gti.flags & GUI_INMOVESIZE) != 0) {
      return true;
    }
  }
  const bool lbutton_down = (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;
  const ULONGLONG now_ms = GetTickCount64();
  if (hwnd == active_movesize_hwnd_) {
    if (lbutton_down || (now_ms - active_movesize_since_ms_) < 350) {
      return true;
    }
  }
  // Custom-chrome Chromium / Electron / WPF windows sometimes drag via pointer
  // capture + SetWindowPos without firing WM_ENTERSIZEMOVE. Treat the active
  // foreground window as dragging while LBUTTON is held and its rect recently
  // moved.
  if (lbutton_down && hwnd == GetForegroundWindow() &&
      hwnd == last_location_change_hwnd_ &&
      (now_ms - last_location_change_ms_) <= 450) {
    return true;
  }
  return false;
}

void TaskbarShell::ArmDockDragReleaseWatch() {
  if (!self_hwnd_ || !dock_on_maximize_ ||
      shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  if (drag_release_poll_ticks_ == 0) {
    drag_release_poll_ticks_ = 1;
    SetTimer(self_hwnd_, kDockDragReleaseTimerId, 80, nullptr);
  }
}

bool TaskbarShell::IsAnyWindowMaximizedOrSnappedOnBarMonitor(
    HWND* out_trigger_hwnd,
    bool* out_deferred_for_drag) const {
  if (out_trigger_hwnd) {
    *out_trigger_hwnd = nullptr;
  }
  if (out_deferred_for_drag) {
    *out_deferred_for_drag = false;
  }
  if (!self_hwnd_ || !dock_on_maximize_ ||
      power_paused_.load(std::memory_order_acquire)) {
    return false;
  }

  HMONITOR bar_mon = MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTOPRIMARY);
  if (!bar_mon) {
    return false;
  }
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!GetMonitorInfoW(bar_mon, &mi)) {
    return false;
  }
  UINT dpi = FlutterDesktopGetDpiForMonitor(bar_mon);
  const double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;

  struct ScanCtx {
    const TaskbarShell* shell;
    HWND self_hwnd;
    HMONITOR bar_mon;
    RECT rc_monitor;
    RECT rc_work;
    int snap_tol_px;
    bool currently_docked;
    HWND matched_hwnd;
    bool deferred_for_drag;
  };

  ScanCtx ctx{
      this,
      self_hwnd_,
      bar_mon,
      mi.rcMonitor,
      mi.rcWork,
      static_cast<int>(std::ceil(8.0 * dpr)),
      is_docked_,
      nullptr,
      false,
  };

  EnumWindows(
      [](HWND hwnd, LPARAM lparam) -> BOOL {
        auto* c = reinterpret_cast<ScanCtx*>(lparam);
        if (!hwnd || hwnd == c->self_hwnd || !IsWindowVisible(hwnd)) {
          return TRUE;
        }

        const std::wstring cls = GetWindowClassNameStr(hwnd);
        if (cls == L"Progman" || cls == L"WorkerW") {
          // Reaching the desktop icons layer in Z-order means any normal
          // window below it is hidden behind Show Desktop (Win+D).
          if (FindWindowExW(hwnd, nullptr, L"SHELLDLL_DefView", nullptr) !=
              nullptr) {
            return FALSE;
          }
          return TRUE;
        }

        if (IsIconic(hwnd) || IsWindowCloaked(hwnd)) {
          return TRUE;
        }

        if (cls == L"Shell_TrayWnd" || cls == L"Shell_SecondaryTrayWnd" ||
            cls == L"SHELLDLL_DefView" ||
            cls == L"Windows.UI.Core.CoreWindow" ||
            cls == L"TopLevelWindowForOverflowXamlIsland" ||
            cls == L"NotifyIconOverflowWindow" ||
            cls == L"LIQUID_GLASS_TASKBAR_TOOLTIP" ||
            cls == L"LiquidGlassMagHostWindow" ||
            cls == L"ApplicationManager_ImmersiveShellWindow" ||
            cls == L"Xaml_WindowedPopupClass" || cls == L"#32768") {
          return TRUE;
        }

        const LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        // Ignore click-through transparent overlays (FPS counters, dimmers,
        // screen-recording frames) so they never block docking of real windows.
        if ((ex & WS_EX_LAYERED) != 0 && (ex & WS_EX_TRANSPARENT) != 0) {
          return TRUE;
        }
        const bool is_app_window = (ex & WS_EX_APPWINDOW) != 0;
        if (!is_app_window) {
          if ((ex & WS_EX_TOOLWINDOW) != 0 || (ex & WS_EX_NOACTIVATE) != 0) {
            return TRUE;
          }
          if (GetWindow(hwnd, GW_OWNER) != nullptr) {
            return TRUE;
          }
        }

        if (GetWindowTextLengthW(hwnd) <= 0) {
          return TRUE;
        }

        if (MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) != c->bar_mon) {
          return TRUE;
        }

        // Ignore Windows shell experience host overlays (Start/Search/Flyouts).
        const std::wstring exe = GetProcessExeLower(hwnd);
        if (exe == L"startmenuexperiencehost.exe" || exe == L"searchhost.exe" ||
            exe == L"searchapp.exe" || exe == L"shellexperiencehost.exe" ||
            exe == L"shellhost.exe" || exe == L"textinputhost.exe") {
          return TRUE;
        }

        RECT frame{};
        if (FAILED(DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS,
                                         &frame, sizeof(frame)))) {
          if (!GetWindowRect(hwnd, &frame)) {
            return TRUE;
          }
        }

        // 0. Fullscreen game / video window covering the full monitor without
        //    yielding taskbar space: stop Z-order scan immediately (leaving
        //    matched_hwnd = nullptr) so neither it nor any maximized window
        //    occluded behind it triggers tiled/docked taskbar mode.
        if (c->shell->IsWindowFullscreenOnMonitor(
                hwnd, frame, c->rc_monitor, c->rc_work)) {
          return FALSE;
        }

        // 1. Standard maximized window (Win32 / Chromium / Electron / UWP)
        //    that respects the monitor work area.
        if (IsZoomed(hwnd) != FALSE) {
          c->matched_hwnd = hwnd;
          return FALSE;
        }

        // 2. Custom frameless maximized window or Windows 11 Snap / Split-Screen
        //    window whose bottom edge meets the work-area bottom.
        const LONG work_w =
            std::max<LONG>(1, c->rc_work.right - c->rc_work.left);
        const LONG work_h =
            std::max<LONG>(1, c->rc_work.bottom - c->rc_work.top);
        const LONG win_w = frame.right - frame.left;
        const LONG win_h = frame.bottom - frame.top;
        if (win_w <= 1 || win_h <= 1) {
          return TRUE;
        }

        const int tol = c->snap_tol_px;
        const LONG bottom_cap =
            (c->rc_work.bottom < c->rc_monitor.bottom - 4)
                ? (c->rc_work.bottom + tol)
                : (c->rc_monitor.bottom + tol);
        const bool touches_bottom =
            frame.bottom >= c->rc_work.bottom - tol &&
            frame.bottom <= bottom_cap;
        if (!touches_bottom) {
          return TRUE;
        }

        // Strict two-sided edge alignment prevents large windows partially
        // dragged off the left/right/top edges of the monitor from falsely
        // tripping split-screen snap detection.
        const bool touches_top =
            frame.top >= c->rc_work.top - tol &&
            frame.top <= c->rc_work.top + tol;
        const bool touches_left =
            frame.left >= c->rc_work.left - tol &&
            frame.left <= c->rc_work.left + tol;
        const bool touches_right =
            frame.right >= c->rc_work.right - tol &&
            frame.right <= c->rc_work.right + tol;

        const bool is_full_work_area =
            touches_top && touches_left && touches_right;
        const bool is_full_height_snap =
            touches_top && win_w >= work_w / 5;
        const bool is_edge_bottom_snap =
            frame.top >= c->rc_work.top - tol &&
            (touches_left || touches_right) && win_w >= work_w / 4 &&
            win_h >= (work_h * 3) / 10;

        if (is_full_work_area || is_full_height_snap || is_edge_bottom_snap) {
          // Never transition floating -> docked from a geometric snap match
          // while the user is actively dragging/resizing a non-maximized
          // window; defer until mouse release / MOVESIZEEND.
          if (!c->currently_docked &&
              c->shell->IsWindowBeingDraggedOrResized(hwnd)) {
            c->deferred_for_drag = true;
            return TRUE;
          }
          c->matched_hwnd = hwnd;
          return FALSE;
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&ctx));

  if (out_trigger_hwnd) {
    *out_trigger_hwnd = ctx.matched_hwnd;
  }
  if (out_deferred_for_drag) {
    *out_deferred_for_drag = ctx.deferred_for_drag;
  }
  return ctx.matched_hwnd != nullptr;
}

flutter::EncodableMap TaskbarShell::BuildDockStateMap(bool immediate) const {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("isDocked")] =
      flutter::EncodableValue(is_docked_);
  map[flutter::EncodableValue("monitorWidth")] =
      flutter::EncodableValue(monitor_width_logical_);
  map[flutter::EncodableValue("floatingWidth")] =
      flutter::EncodableValue(static_cast<double>(base_bar_width_logical_));
  map[flutter::EncodableValue("dockedHeight")] =
      flutter::EncodableValue(docked_bar_height_logical_);
  map[flutter::EncodableValue("bottomZoneHeight")] =
      flutter::EncodableValue(CurrentBottomZoneLogical());
  map[flutter::EncodableValue("immediate")] =
      flutter::EncodableValue(immediate);
  return map;
}

void TaskbarShell::EmitDockState(bool immediate) {
  if (!channel_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  channel_->InvokeMethod(
      "onDockStateChanged",
      std::make_unique<flutter::EncodableValue>(BuildDockStateMap(immediate)));
}

void TaskbarShell::UpdateDockState(bool immediate, bool force_emit) {
  if (!self_hwnd_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  // Self-heal stale active_movesize_hwnd_ if a window died or missed END.
  if (active_movesize_hwnd_ &&
      (!IsWindow(active_movesize_hwnd_) ||
       ((GetAsyncKeyState(VK_LBUTTON) & 0x8000) == 0 &&
        !IsWindowBeingDraggedOrResized(active_movesize_hwnd_)))) {
    active_movesize_hwnd_ = nullptr;
    active_movesize_since_ms_ = 0;
  }

  HWND trigger = nullptr;
  bool deferred_for_drag = false;
  const bool next_docked =
      dock_on_maximize_ &&
      IsAnyWindowMaximizedOrSnappedOnBarMonitor(&trigger, &deferred_for_drag);
  tracked_dock_trigger_hwnd_ = trigger;
  if (deferred_for_drag && !next_docked) {
    ArmDockDragReleaseWatch();
  }

  const bool effective_immediate = immediate || hidden_for_fullscreen_;
  const bool changed = (next_docked != is_docked_);
  if (effective_immediate && dock_morph_active_) {
    dock_morph_active_ = false;
    KillTimer(self_hwnd_, kDockMorphFallbackTimerId);
    if (capture_) {
      capture_->SetMorphBurstActive(false);
    }
    RefreshWindowRegion(false, false);
  }
  if (!changed && !force_emit) {
    return;
  }

  is_docked_ = next_docked;

  // If the user previously dragged the floating taskbar off-home, smoothly
  // re-anchor the HWND to the monitor bottom edge before docking.
  if (is_docked_ && !IsWindowAtHomePosition()) {
    LayoutFloatingWindow(false);
  }

  if (changed && !effective_immediate) {
    // Open the union bottom HRGN right away so the very first animation frame
    // in Flutter is never clipped while expanding from floating to docked.
    dock_morph_active_ = true;
    KillTimer(self_hwnd_, kDockMorphFallbackTimerId);
    SetTimer(self_hwnd_, kDockMorphFallbackTimerId, 1400, nullptr);
    if (capture_) {
      capture_->SetMorphBurstActive(true);
    }
  } else if (effective_immediate) {
    dock_morph_active_ = false;
    KillTimer(self_hwnd_, kDockMorphFallbackTimerId);
    if (capture_) {
      capture_->SetMorphBurstActive(false);
    }
  }

  RefreshWindowRegion(false, false);
  if (capture_) {
    capture_->NotifyActivity();
  }
  EmitDockState(effective_immediate);
}

void TaskbarShell::SetDockMorphActive(bool active) {
  if (!self_hwnd_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  if (active) {
    KillTimer(self_hwnd_, kDockMorphFallbackTimerId);
    SetTimer(self_hwnd_, kDockMorphFallbackTimerId, 1400, nullptr);
  } else {
    KillTimer(self_hwnd_, kDockMorphFallbackTimerId);
  }
  if (capture_) {
    capture_->SetMorphBurstActive(active);
  }
  if (dock_morph_active_ == active) {
    return;
  }
  dock_morph_active_ = active;
  RefreshWindowRegion(false, false);
}

void TaskbarShell::ScheduleDockCheck(UINT delay_ms) {
  if (!self_hwnd_ || !dock_on_maximize_ ||
      shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  if (dock_check_pending_) {
    return;
  }
  dock_check_pending_ = true;
  SetTimer(self_hwnd_, kDockCheckTimerId, delay_ms, nullptr);
}

void TaskbarShell::OnDockCheckTimer() {
  dock_check_pending_ = false;
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kDockCheckTimerId);
  }
  UpdateDockState(false, false);
}

void TaskbarShell::OnDockMorphFallbackTimer() {
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kDockMorphFallbackTimerId);
  }
  if (capture_) {
    capture_->SetMorphBurstActive(false);
  }
  if (dock_morph_active_) {
    dock_morph_active_ = false;
    RefreshWindowRegion(false, false);
  }
}

void TaskbarShell::OnDockDragReleaseTimer() {
  if (!self_hwnd_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  const bool lbutton_down = (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;
  const bool movesize_active =
      active_movesize_hwnd_ != nullptr &&
      IsWindowBeingDraggedOrResized(active_movesize_hwnd_);
  if ((lbutton_down || movesize_active) && drag_release_poll_ticks_ < 125) {
    ++drag_release_poll_ticks_;
    return;
  }
  KillTimer(self_hwnd_, kDockDragReleaseTimerId);
  drag_release_poll_ticks_ = 0;
  if (!movesize_active) {
    active_movesize_hwnd_ = nullptr;
    active_movesize_since_ms_ = 0;
  }
  UpdateDockState(false, false);
}

void TaskbarShell::OnWorkAreaChanged() {
  if (!self_hwnd_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  LayoutFloatingWindow(true);
  UpdateDockState(true, true);
  if (channel_) {
    channel_->InvokeMethod(
        "onBackdropChanged",
        std::make_unique<flutter::EncodableValue>(BuildBackdropMetricsMap()));
  }
}

bool TaskbarShell::IsTrayOverflowVisible() const {
  HWND overflow = FindWindowW(L"TopLevelWindowForOverflowXamlIsland", nullptr);
  if (!overflow) {
    overflow = FindWindowW(L"NotifyIconOverflowWindow", nullptr);
  }
  return overflow != nullptr && IsWindowVisible(overflow) &&
         !IsWindowCloaked(overflow);
}

void TaskbarShell::ToggleNativeTrayOverflow(bool has_anchor,
                                            int anchor_screen_x,
                                            int bar_top_screen_y) {
  const ULONGLONG now_ms = GetTickCount64();
  if (now_ms - last_overflow_toggle_ms_ < 220 ||
      overflow_op_in_flight_.load(std::memory_order_acquire)) {
    return;
  }
  last_overflow_toggle_ms_ = now_ms;

  HWND existing = FindWindowW(L"TopLevelWindowForOverflowXamlIsland", nullptr);
  if (!existing) {
    existing = FindWindowW(L"NotifyIconOverflowWindow", nullptr);
  }

  if (existing && IsWindowVisible(existing) && !IsWindowCloaked(existing)) {
    if (self_hwnd_) {
      KillTimer(self_hwnd_, kFlyoutRepositionTimerId);
      KillTimer(self_hwnd_, kOverflowWatchTimerId);
    }
    pending_flyout_action_.clear();
    ShowWindowAsync(existing, SW_HIDE);
    PostMessageW(existing, WM_ACTIVATE, WA_INACTIVE, 0);
    last_tray_overflow_open_ = false;
    overflow_seen_open_ = false;
    if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
      auto status_map = QuerySystemStatus();
      status_map[flutter::EncodableValue("trayOverflowOpen")] =
          flutter::EncodableValue(false);
      channel_->InvokeMethod(
          "onStatusChanged",
          std::make_unique<flutter::EncodableValue>(std::move(status_map)));
    }
    return;
  }

  // Ensure Shell_TrayWnd remains invisible/click-through yet WS_VISIBLE so
  // Explorer opens the overflow island without ever flashing the native bar.
  if (native_taskbar_hidden_) {
    if (HWND tray =
            TrayProxy::FindRealExplorerTrayWnd(tray_proxy_.GetProxyHwnd())) {
      if (!IsWindowVisible(tray)) {
        SetLayeredWindowAttributes(tray, 0, 0, LWA_ALPHA);
        ShowWindow(tray, SW_SHOWNA);
      }
      if (tray_proxy_.IsRunning()) {
        tray_proxy_.EnsureFront();
      }
    }
  }

  if (existing && has_anchor) {
    PreAlignFlyoutWindow(existing, anchor_screen_x, bar_top_screen_y);
  }

  SnapshotVisibleFlyouts();

  if (overflow_thread_.joinable()) {
    overflow_thread_.join();
  }

  overflow_op_in_flight_.store(true, std::memory_order_release);
  HWND notify_hwnd = self_hwnd_;
  overflow_thread_ = std::thread([this, notify_hwnd]() {
    const HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const bool com_ok = SUCCEEDED(hr);
    bool invoked = false;
    if (com_ok) {
      invoked = InvokeTrayChevronUiaOnMtaThread();
      CoUninitialize();
    }
    overflow_op_in_flight_.store(false, std::memory_order_release);
    if (!invoked && !shutting_down_.load(std::memory_order_acquire) &&
        notify_hwnd) {
      PostMessageW(notify_hwnd, kWmOverflowFallback, 0, 0);
    }
  });

  if (self_hwnd_) {
    overflow_seen_open_ = false;
    overflow_watch_ticks_ = 0;
    KillTimer(self_hwnd_, kOverflowWatchTimerId);
    SetTimer(self_hwnd_, kOverflowWatchTimerId, 90, nullptr);
  }

  if (has_anchor) {
    ScheduleFlyoutReposition("trayOverflow", anchor_screen_x, bar_top_screen_y);
  }
}

void TaskbarShell::OnOverflowWatchTimer() {
  if (shutting_down_.load(std::memory_order_acquire)) {
    if (self_hwnd_) {
      KillTimer(self_hwnd_, kOverflowWatchTimerId);
    }
    return;
  }

  const bool is_open = IsTrayOverflowVisible();
  if (is_open) {
    overflow_seen_open_ = true;
  }

  if (is_open != last_tray_overflow_open_) {
    last_tray_overflow_open_ = is_open;
    OnStatusUpdatedMessage();
  }

  if (overflow_seen_open_ && !is_open) {
    if (self_hwnd_) {
      KillTimer(self_hwnd_, kOverflowWatchTimerId);
    }
    overflow_seen_open_ = false;
    return;
  }

  if (!overflow_seen_open_ && ++overflow_watch_ticks_ > 26) {
    if (self_hwnd_) {
      KillTimer(self_hwnd_, kOverflowWatchTimerId);
    }
    if (last_tray_overflow_open_) {
      last_tray_overflow_open_ = false;
      OnStatusUpdatedMessage();
    }
  }
}

void TaskbarShell::OnOverflowFallbackMessage() {
  if (shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  HWND existing = FindWindowW(L"TopLevelWindowForOverflowXamlIsland", nullptr);
  if (!existing) {
    existing = FindWindowW(L"NotifyIconOverflowWindow", nullptr);
  }
  if (existing && IsWindowVisible(existing) && !IsWindowCloaked(existing)) {
    return;
  }

  // Shell_TrayWnd is already WS_VISIBLE with alpha=0, so Win+B + Space opens
  // the overflow popup cleanly with zero taskbar flash.
  SendWinCombo('B');
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kOverflowKeyTimerId);
    SetTimer(self_hwnd_, kOverflowKeyTimerId, 55, nullptr);
  }
}

void TaskbarShell::OnOverflowKeyTimer() {
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kOverflowKeyTimerId);
  }
  SendKeyStroke(VK_SPACE, false);
  SendKeyStroke(VK_SPACE, true);
}

void TaskbarShell::SyncLocationChangeHook() {
  const bool need_hook =
      !shutting_down_.load(std::memory_order_acquire) &&
      (dock_on_maximize_ || flyout_location_hook_wanted_);
  if (need_hook && !flyout_location_hook_) {
    flyout_location_hook_ = SetWinEventHook(
        EVENT_OBJECT_LOCATIONCHANGE, EVENT_OBJECT_LOCATIONCHANGE, nullptr,
        &TaskbarShell::WinEventProc, 0, 0,
        WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  } else if (!need_hook && flyout_location_hook_) {
    UnhookWinEvent(flyout_location_hook_);
    flyout_location_hook_ = nullptr;
  }
}

void TaskbarShell::InstallFlyoutLocationHook() {
  flyout_location_hook_wanted_ = true;
  SyncLocationChangeHook();
}

void TaskbarShell::UninstallFlyoutLocationHook() {
  flyout_location_hook_wanted_ = false;
  SyncLocationChangeHook();
}

void TaskbarShell::ScheduleFlyoutReposition(const std::string& action,
                                            int anchor_screen_x,
                                            int bar_top_screen_y) {
  if (!self_hwnd_) {
    return;
  }
  KillTimer(self_hwnd_, kFlyoutRepositionTimerId);
  pending_flyout_action_ = action;
  flyout_anchor_screen_x_ = anchor_screen_x;
  flyout_bar_top_screen_y_ = bar_top_screen_y;
  flyout_attempts_ = 0;
  flyout_stable_ticks_ = 0;
  last_repositioned_flyout_ = nullptr;
  SetRectEmpty(&last_applied_flyout_rect_);
  InstallFlyoutLocationHook();
  SetTimer(self_hwnd_, kFlyoutRepositionTimerId, 8, nullptr);
}

HWND TaskbarShell::FindTargetFlyoutWindow(const std::string& action) const {
  auto is_quick_settings_window = [](HWND hwnd, const std::wstring& cls,
                                     const std::wstring& exe) -> bool {
    if (cls == L"TopLevelWindowForOverflowXamlIsland" ||
        cls == L"NotifyIconOverflowWindow" || cls == L"Shell_TrayWnd") {
      return false;
    }
    if (cls == L"ControlCenterWindow") {
      return true;
    }
    const std::wstring title = ToLowerStr(GetWindowTitleStr(hwnd));
    if (title.find(L"快速设置") != std::wstring::npos ||
        title.find(L"quick settings") != std::wstring::npos ||
        title.find(L"control center") != std::wstring::npos) {
      return true;
    }
    if (exe == L"shellhost.exe" && cls == L"Windows.UI.Core.CoreWindow") {
      return true;
    }
    return false;
  };

  // For Quick Settings (Win+A), Windows 11 always activates the popup as the
  // foreground window — check it first so pre-existing ShellExperienceHost
  // windows never shadow the real Quick Settings flyout.
  if (action == "quickSettings") {
    HWND fg = GetForegroundWindow();
    if (fg && fg != self_hwnd_ && IsWindowVisible(fg) && !IsWindowCloaked(fg)) {
      RECT fr{};
      if (GetWindowRect(fg, &fr) && (fr.right - fr.left) >= 180 &&
          (fr.bottom - fr.top) >= 160) {
        const std::wstring cls = GetWindowClassNameStr(fg);
        const std::wstring exe = GetProcessExeLower(fg);
        if (is_quick_settings_window(fg, cls, exe) ||
            exe == L"shellhost.exe" || exe == L"shellexperiencehost.exe") {
          return fg;
        }
      }
    }
  }

  // For Win+X (Windows logo right-click menu), check active menu / foreground
  // popup first so SysShadow or hidden Explorer windows never shadow the real
  // power-user menu.
  if (action == "winX") {
    HMONITOR mon = MonitorFromPoint(
        POINT{flyout_anchor_screen_x_, flyout_bar_top_screen_y_},
        MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    GetMonitorInfoW(mon, &mi);
    UINT dpi = FlutterDesktopGetDpiForMonitor(mon);
    double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;
    const int min_w = static_cast<int>(100.0 * dpr);
    const int min_h = static_cast<int>(150.0 * dpr);
    const int max_popup_w =
        static_cast<int>((mi.rcMonitor.right - mi.rcMonitor.left) * 0.65);

    auto is_valid_winx = [&](HWND candidate) -> bool {
      if (!candidate || candidate == self_hwnd_ || !IsWindowVisible(candidate) ||
          IsWindowCloaked(candidate)) {
        return false;
      }
      const std::wstring cls = GetWindowClassNameStr(candidate);
      if (cls == L"SysShadow" || cls == L"Shell_TrayWnd" ||
          cls == L"Shell_SecondaryTrayWnd" || cls == L"Progman" ||
          cls == L"WorkerW" || cls == L"CabinetWClass" ||
          cls == L"ExploreWClass" ||
          cls == L"TopLevelWindowForOverflowXamlIsland" ||
          cls == L"NotifyIconOverflowWindow" ||
          cls == L"LIQUID_GLASS_TASKBAR_TOOLTIP") {
        return false;
      }
      RECT r{};
      if (!GetWindowRect(candidate, &r)) {
        return false;
      }
      const int w = r.right - r.left;
      const int h = r.bottom - r.top;
      if (w < min_w || h < min_h) {
        return false;
      }
      const std::wstring exe = GetProcessExeLower(candidate);
      const bool shell_exe =
          (exe == L"explorer.exe" || exe == L"shellhost.exe" ||
           exe == L"shellexperiencehost.exe" ||
           exe == L"startmenuexperiencehost.exe");
      if (!shell_exe) {
        return false;
      }
      if (cls == L"Xaml_WindowedPopupClass" || cls == L"#32768" ||
          cls == L"LauncherTipWnd") {
        return w <= max_popup_w || cls == L"LauncherTipWnd";
      }
      const bool is_fresh =
          pre_flyout_hwnds_.find(static_cast<int64_t>(
              reinterpret_cast<intptr_t>(candidate))) == pre_flyout_hwnds_.end();
      if (cls == L"Windows.UI.Core.CoreWindow" && is_fresh) {
        return true;
      }
      return is_fresh && w <= max_popup_w;
    };

    GUITHREADINFO gti{};
    gti.cbSize = sizeof(gti);
    if (GetGUIThreadInfo(0, &gti)) {
      if (is_valid_winx(gti.hwndMenuOwner)) return gti.hwndMenuOwner;
      if (is_valid_winx(gti.hwndActive)) return gti.hwndActive;
      if (is_valid_winx(gti.hwndFocus)) return gti.hwndFocus;
    }
    HWND fg = GetForegroundWindow();
    if (is_valid_winx(fg)) {
      return fg;
    }
  }

  struct SearchCtx {
    HWND self_hwnd;
    const std::string* action;
    const std::unordered_set<int64_t>* pre_visible;
    int min_winx_w;
    int min_winx_h;
    int max_winx_w;
    HWND matched;
    bool matched_is_fresh;
  } ctx{self_hwnd_, &action, &pre_flyout_hwnds_, 100, 150, 900, nullptr, false};

  if (action == "winX") {
    HMONITOR mon = MonitorFromPoint(
        POINT{flyout_anchor_screen_x_, flyout_bar_top_screen_y_},
        MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (GetMonitorInfoW(mon, &mi)) {
      UINT dpi = FlutterDesktopGetDpiForMonitor(mon);
      double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;
      ctx.min_winx_w = static_cast<int>(100.0 * dpr);
      ctx.min_winx_h = static_cast<int>(150.0 * dpr);
      ctx.max_winx_w =
          static_cast<int>((mi.rcMonitor.right - mi.rcMonitor.left) * 0.65);
    }
  }

  EnumWindows(
      [](HWND hwnd, LPARAM lparam) -> BOOL {
        auto* c = reinterpret_cast<SearchCtx*>(lparam);
        if (hwnd == c->self_hwnd || !IsWindowVisible(hwnd) ||
            IsWindowCloaked(hwnd)) {
          return TRUE;
        }
        RECT r{};
        if (!GetWindowRect(hwnd, &r)) {
          return TRUE;
        }
        const int w = r.right - r.left;
        const int h = r.bottom - r.top;
        if (w < 40 || h < 40) {
          return TRUE;
        }

        const std::wstring cls = GetWindowClassNameStr(hwnd);
        const std::wstring exe = GetProcessExeLower(hwnd);
        const bool is_fresh =
            c->pre_visible->find(static_cast<int64_t>(
                reinterpret_cast<intptr_t>(hwnd))) == c->pre_visible->end();

        bool match = false;
        if (*c->action == "trayOverflow") {
          match = (cls == L"TopLevelWindowForOverflowXamlIsland" ||
                   cls == L"NotifyIconOverflowWindow");
        } else if (*c->action == "start") {
          match = (exe == L"startmenuexperiencehost.exe" && w >= 200 &&
                   h >= 200);
        } else if (*c->action == "search") {
          match = ((exe == L"searchhost.exe" || exe == L"searchapp.exe") &&
                   w >= 200 && h >= 200);
        } else if (*c->action == "winX") {
          const bool excluded_cls =
              (cls == L"SysShadow" || cls == L"Shell_TrayWnd" ||
               cls == L"Shell_SecondaryTrayWnd" || cls == L"Progman" ||
               cls == L"WorkerW" || cls == L"CabinetWClass" ||
               cls == L"ExploreWClass" ||
               cls == L"TopLevelWindowForOverflowXamlIsland" ||
               cls == L"NotifyIconOverflowWindow" ||
               cls == L"LIQUID_GLASS_TASKBAR_TOOLTIP");
          if (!excluded_cls && w >= c->min_winx_w && h >= c->min_winx_h) {
            const bool is_popup_cls =
                (cls == L"Xaml_WindowedPopupClass" || cls == L"#32768" ||
                 cls == L"LauncherTipWnd");
            const bool is_shell_exe =
                (exe == L"explorer.exe" || exe == L"shellhost.exe" ||
                 exe == L"shellexperiencehost.exe" ||
                 exe == L"startmenuexperiencehost.exe");
            if (is_shell_exe &&
                ((is_popup_cls && (w <= c->max_winx_w || cls == L"LauncherTipWnd")) ||
                 (is_fresh && (cls == L"Windows.UI.Core.CoreWindow" ||
                               w <= c->max_winx_w)))) {
              match = true;
            }
          }
        } else if (*c->action == "quickSettings") {
          if (cls != L"TopLevelWindowForOverflowXamlIsland" && w >= 180 &&
              h >= 160) {
            const std::wstring title = ToLowerStr(GetWindowTitleStr(hwnd));
            const bool named_qs =
                (cls == L"ControlCenterWindow") ||
                (title.find(L"快速设置") != std::wstring::npos) ||
                (title.find(L"quick settings") != std::wstring::npos);
            if (named_qs ||
                ((exe == L"shellhost.exe" ||
                  exe == L"shellexperiencehost.exe") &&
                 is_fresh)) {
              match = true;
            }
          }
        }

        if (match) {
          if (!c->matched || (is_fresh && !c->matched_is_fresh)) {
            c->matched = hwnd;
            c->matched_is_fresh = is_fresh;
          }
          if (is_fresh) {
            return FALSE;
          }
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&ctx));

  return ctx.matched;
}

bool TaskbarShell::AlignFlyoutWindowNow(HWND target,
                                        const std::string& action) {
  if (!target || !IsWindow(target)) {
    return false;
  }

  RECT r{};
  if (!GetWindowRect(target, &r)) {
    return false;
  }
  const int w = r.right - r.left;
  const int h = r.bottom - r.top;
  if (w < 40 || h < 40) {
    return false;
  }

  const bool is_winx = (action == "winX");
  const int anchor_x = is_winx && winx_anchor_screen_x_ > 0
                           ? winx_anchor_screen_x_
                           : flyout_anchor_screen_x_;
  const int bar_top_y = is_winx && winx_bar_top_screen_y_ > 0
                            ? winx_bar_top_screen_y_
                            : flyout_bar_top_screen_y_;

  HMONITOR monitor =
      MonitorFromPoint(POINT{anchor_x, bar_top_y}, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!GetMonitorInfoW(monitor, &mi)) {
    return false;
  }
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;

  // Use DWM extended frame bounds for Start/Search/QuickSettings, but use
  // direct GetWindowRect for Win+X so mid-animation shadow bounds never cause
  // frame-to-frame Y oscillation/flickering.
  int vis_bottom = r.bottom;
  int bottom_shadow_pad = 0;
  if (!is_winx) {
    RECT vis_rect{};
    if (SUCCEEDED(DwmGetWindowAttribute(target, DWMWA_EXTENDED_FRAME_BOUNDS,
                                        &vis_rect, sizeof(vis_rect)))) {
      vis_bottom = vis_rect.bottom;
      bottom_shadow_pad =
          std::clamp<int>(static_cast<int>(r.bottom - vis_rect.bottom), 0,
                          static_cast<int>(48.0 * dpr));
    }
  }

  const bool is_tall_menu =
      (action == "start" || action == "search" || is_winx);
  const bool is_quick_settings = (action == "quickSettings");
  const int margin = static_cast<int>(8.0 * dpr);
  const int gap = static_cast<int>(
      (is_tall_menu ? 28.0 : (is_quick_settings ? 18.0 : 14.0)) * dpr);
  const int mon_w = mi.rcMonitor.right - mi.rcMonitor.left;
  const int mon_h = mi.rcMonitor.bottom - mi.rcMonitor.top;

  int new_x = r.left;
  if (w < static_cast<int>(mon_w * 0.92)) {
    int min_x = static_cast<int>(mi.rcMonitor.left) + margin;
    int max_x =
        std::max(min_x, static_cast<int>(mi.rcMonitor.right) - w - margin);
    new_x = std::clamp(anchor_x - w / 2, min_x, max_x);
  }

  const int desired_bottom = bar_top_y - gap;
  int new_y = r.top;
  if (h < static_cast<int>(mon_h * 0.90)) {
    int min_y = static_cast<int>(mi.rcMonitor.top) + margin;
    int max_y =
        std::max(min_y, static_cast<int>(mi.rcMonitor.bottom) - h - margin);
    new_y = std::clamp(desired_bottom - h + bottom_shadow_pad, min_y, max_y);
  } else if (is_tall_menu || is_quick_settings) {
    // Full-height Windows 11 CoreWindow: shift the transparent host upward
    // idempotently until its bottom clears our floating capsule.
    const int shift_up = vis_bottom - desired_bottom;
    if (shift_up > 2) {
      const int min_top =
          static_cast<int>(mi.rcMonitor.top) - static_cast<int>(180.0 * dpr);
      new_y = std::max(min_top, static_cast<int>(r.top) - shift_up);
    }
  }

  if (std::abs(r.left - new_x) <= 3 && std::abs(r.top - new_y) <= 3) {
    if (is_winx) {
      winx_locked_hwnd_ = target;
    }
    return false;
  }

  const int dx = new_x - r.left;
  const int dy = new_y - r.top;

  // If Win+X popup is owned by LauncherTipWnd, shift the owner anchor with it
  // so WinUI XAML does not snap the popup back down over the taskbar.
  if (is_winx) {
    HWND owner = GetWindow(target, GW_OWNER);
    if (owner && owner != self_hwnd_ &&
        GetWindowClassNameStr(owner) == L"LauncherTipWnd") {
      RECT orct{};
      if (GetWindowRect(owner, &orct)) {
        SetWindowPos(owner, nullptr, orct.left + dx, orct.top + dy, 0, 0,
                     SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
      }
    }
    winx_locked_hwnd_ = target;
  }

  last_repositioned_flyout_ = target;
  last_applied_flyout_rect_ = RECT{new_x, new_y, new_x + w, new_y + h};
  SetWindowPos(target, nullptr, new_x, new_y, 0, 0,
               SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
  return true;
}

void TaskbarShell::OnFlyoutRepositionTimer() {
  ++flyout_attempts_;
  const bool is_winx = (pending_flyout_action_ == "winX");
  const bool is_tall_menu =
      (pending_flyout_action_ == "start" || pending_flyout_action_ == "search" ||
       is_winx);
  const int max_attempts = is_tall_menu ? 90 : 60;
  if (flyout_attempts_ > max_attempts || pending_flyout_action_.empty()) {
    if (self_hwnd_) {
      KillTimer(self_hwnd_, kFlyoutRepositionTimerId);
    }
    if (!(winx_locked_hwnd_ && IsWindow(winx_locked_hwnd_) &&
          IsWindowVisible(winx_locked_hwnd_))) {
      winx_locked_hwnd_ = nullptr;
      UninstallFlyoutLocationHook();
    }
    pending_flyout_action_.clear();
    return;
  }

  HWND target = FindTargetFlyoutWindow(pending_flyout_action_);
  if (!target || !IsWindow(target)) {
    return;
  }

  const bool moved = AlignFlyoutWindowNow(target, pending_flyout_action_);
  if (!moved && target == last_repositioned_flyout_) {
    ++flyout_stable_ticks_;
    const int required_stable =
        (pending_flyout_action_ == "trayOverflow") ? 6 : (is_tall_menu ? 16 : 10);
    if (flyout_stable_ticks_ >= required_stable) {
      if (self_hwnd_) {
        KillTimer(self_hwnd_, kFlyoutRepositionTimerId);
      }
      if (!(is_winx && winx_locked_hwnd_ && IsWindow(winx_locked_hwnd_) &&
            IsWindowVisible(winx_locked_hwnd_))) {
        UninstallFlyoutLocationHook();
      }
      pending_flyout_action_.clear();
    }
  } else {
    last_repositioned_flyout_ = target;
    flyout_stable_ticks_ = 0;
  }
}

namespace {

HWND ResolveActivationTarget(HWND root) {
  if (!root || !IsWindow(root)) {
    return nullptr;
  }
  HWND popup = GetLastActivePopup(root);
  if (popup && popup != root && IsWindow(popup) && IsWindowVisible(popup) &&
      IsWindowEnabled(popup)) {
    return popup;
  }
  return root;
}

bool IsTargetWindowActive(HWND root, HWND activate_target, HWND fg) {
  if (!fg || !root) {
    return false;
  }
  if (fg == activate_target || fg == root) {
    return true;
  }
  if (GetAncestor(fg, GA_ROOTOWNER) == root ||
      GetAncestor(fg, GA_ROOT) == root) {
    return true;
  }
  return false;
}

bool IsTargetInForeground(HWND root, HWND activate_target) {
  return IsTargetWindowActive(root, activate_target, GetForegroundWindow());
}

}  // namespace

flutter::EncodableList TaskbarShell::EnumerateRunningWindows() {
  struct EnumContext {
    TaskbarShell* self;
    HWND active_hwnd;
    std::vector<HWND> windows;
  };

  HWND fg = GetForegroundWindow();
  if (fg && fg != self_hwnd_) {
    last_foreground_hwnd_ = fg;
  }
  HWND active = (fg && fg != self_hwnd_) ? fg : last_foreground_hwnd_;

  EnumContext ctx{this, active, {}};
  EnumWindows(
      [](HWND hwnd, LPARAM lparam) -> BOOL {
        auto* c = reinterpret_cast<EnumContext*>(lparam);
        if (hwnd == c->self->self_hwnd_ || !IsWindowVisible(hwnd)) {
          return TRUE;
        }
        LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        const bool is_app_window = (ex & WS_EX_APPWINDOW) != 0;
        if (!is_app_window) {
          if ((ex & WS_EX_TOOLWINDOW) != 0 || (ex & WS_EX_NOACTIVATE) != 0) {
            return TRUE;
          }
          if (GetWindow(hwnd, GW_OWNER) != nullptr) {
            return TRUE;
          }
        }

        if (GetWindowTextLengthW(hwnd) <= 0) {
          return TRUE;
        }

        std::wstring cls = GetWindowClassNameStr(hwnd);
        if (cls == L"Shell_TrayWnd" || cls == L"Shell_SecondaryTrayWnd" ||
            cls == L"Progman" || cls == L"WorkerW" ||
            cls == L"Windows.UI.Core.CoreWindow" ||
            cls == L"TopLevelWindowForOverflowXamlIsland" ||
            cls == L"NotifyIconOverflowWindow" ||
            cls == L"LIQUID_GLASS_TASKBAR_TOOLTIP") {
          return TRUE;
        }

        if (IsWindowCloaked(hwnd)) {
          return TRUE;
        }

        if (!IsIconic(hwnd)) {
          RECT r{};
          if (!GetWindowRect(hwnd, &r) || (r.right - r.left) <= 1 ||
              (r.bottom - r.top) <= 1) {
            return TRUE;
          }
        }

        c->windows.push_back(hwnd);
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&ctx));

  // Maintain stable icon ordering matching native Windows taskbar: prune closed
  // windows and append newly opened windows at the end without ever reordering
  // when focus changes.
  std::unordered_set<HWND> current_set(ctx.windows.begin(), ctx.windows.end());
  ordered_windows_.erase(
      std::remove_if(ordered_windows_.begin(), ordered_windows_.end(),
                     [&current_set](HWND w) {
                       return current_set.find(w) == current_set.end();
                     }),
      ordered_windows_.end());

  if (ordered_windows_.empty()) {
    // On first discovery, reverse EnumWindows Z-order so older windows sit left
    // and the most recently used window sits right.
    ordered_windows_.assign(ctx.windows.rbegin(), ctx.windows.rend());
  } else {
    std::unordered_set<HWND> existing_set(ordered_windows_.begin(),
                                          ordered_windows_.end());
    for (HWND hwnd : ctx.windows) {
      if (existing_set.find(hwnd) == existing_set.end()) {
        ordered_windows_.push_back(hwnd);
        existing_set.insert(hwnd);
      }
    }
  }

  // Prune dead HWNDs from icon cache and reclaim their atlas slots.
  for (auto it = icon_cache_.begin(); it != icon_cache_.end();) {
    if (!IsWindow(reinterpret_cast<HWND>(static_cast<intptr_t>(it->first)))) {
      const int slot = it->second.slot_index;
      if (slot >= 0 && slot < kIconAtlasMaxSlots &&
          icon_atlas_slot_hwnd_[static_cast<size_t>(slot)] == it->first) {
        icon_atlas_slot_hwnd_[static_cast<size_t>(slot)] = 0;
        ClearIconAtlasSlot(slot);
      }
      it = icon_cache_.erase(it);
    } else {
      ++it;
    }
  }

  // Group all running windows by stable application identity (AUMID first,
  // falling back to normalized executable path) while preserving discovery
  // order of groups and opening order of sub-windows within each group.
  struct WindowGroup {
    std::wstring key;
    std::wstring exe_path;
    std::wstring exe_lower;
    std::wstring aumid_lower;
    std::vector<HWND> hwnds;
  };

  std::vector<WindowGroup> groups;
  std::unordered_map<std::wstring, size_t> group_index_by_key;
  groups.reserve(ordered_windows_.size());

  for (auto it = window_meta_cache_.begin(); it != window_meta_cache_.end();) {
    if (!IsWindow(reinterpret_cast<HWND>(static_cast<intptr_t>(it->first)))) {
      it = window_meta_cache_.erase(it);
    } else {
      ++it;
    }
  }

  for (HWND hwnd : ordered_windows_) {
    const int64_t hwnd_key =
        static_cast<int64_t>(reinterpret_cast<intptr_t>(hwnd));
    auto meta_it = window_meta_cache_.find(hwnd_key);
    if (meta_it == window_meta_cache_.end()) {
      CachedWindowMeta meta;
      meta.exe_path = GetWindowExecutablePath(hwnd);
      meta.exe_lower = ToLowerStr(meta.exe_path);
      meta.group_key =
          BuildWindowGroupKey(hwnd, meta.exe_lower, &meta.aumid_lower);
      meta_it = window_meta_cache_.emplace(hwnd_key, std::move(meta)).first;
    }
    const CachedWindowMeta& meta = meta_it->second;
    if (!meta.exe_lower.empty()) {
      last_known_app_hwnds_[meta.exe_lower] = hwnd;
    }

    auto it = group_index_by_key.find(meta.group_key);
    if (it == group_index_by_key.end()) {
      const size_t idx = groups.size();
      WindowGroup grp;
      grp.key = meta.group_key;
      grp.exe_path = meta.exe_path;
      grp.exe_lower = meta.exe_lower;
      grp.aumid_lower = meta.aumid_lower;
      grp.hwnds.push_back(hwnd);
      group_index_by_key[grp.key] = idx;
      groups.push_back(std::move(grp));
    } else {
      WindowGroup& grp = groups[it->second];
      grp.hwnds.push_back(hwnd);
      if (grp.exe_path.empty() && !meta.exe_path.empty()) {
        grp.exe_path = meta.exe_path;
        grp.exe_lower = meta.exe_lower;
      }
    }
  }

  for (auto it = last_known_app_hwnds_.begin();
       it != last_known_app_hwnds_.end();) {
    if (!it->second || !IsWindow(it->second)) {
      it = last_known_app_hwnds_.erase(it);
    } else {
      ++it;
    }
  }
  for (auto it = group_last_active_hwnds_.begin();
       it != group_last_active_hwnds_.end();) {
    if (!it->second || !IsWindow(it->second)) {
      it = group_last_active_hwnds_.erase(it);
    } else {
      ++it;
    }
  }

  auto build_group_item = [&](const WindowGroup& grp,
                              PinnedAppEntry* pin) -> flutter::EncodableMap {
    flutter::EncodableList sub_windows;
    sub_windows.reserve(grp.hwnds.size());

    HWND active_member = nullptr;
    HWND last_active_member = nullptr;
    auto last_it = group_last_active_hwnds_.find(grp.key);
    if (last_it != group_last_active_hwnds_.end()) {
      last_active_member = last_it->second;
    }
    bool last_active_still_in_group = false;
    bool all_minimized = true;
    int active_icon_slot = -1;
    int first_icon_slot = -1;

    for (HWND h : grp.hwnds) {
      const int64_t h_id = static_cast<int64_t>(reinterpret_cast<intptr_t>(h));
      const bool member_active =
          IsTargetWindowActive(h, ResolveActivationTarget(h), ctx.active_hwnd);
      const bool member_min = IsIconic(h) != FALSE;
      if (!member_min) {
        all_minimized = false;
      }
      if (member_active) {
        active_member = h;
        group_last_active_hwnds_[grp.key] = h;
      }
      if (h == last_active_member) {
        last_active_still_in_group = true;
      }

      std::wstring w_title = GetWindowTitleStr(h);
      if (w_title.empty() && pin && !pin->display_name.empty()) {
        w_title = pin->display_name;
      }
      int w_icon = EnsureWindowIconSlot(h);
      if (w_icon < 0 && pin) {
        w_icon = EnsurePinnedAppIconSlot(pin);
      }
      if (first_icon_slot < 0 && w_icon >= 0) {
        first_icon_slot = w_icon;
      }
      if (member_active && w_icon >= 0) {
        active_icon_slot = w_icon;
      }

      flutter::EncodableMap sub;
      sub[flutter::EncodableValue("hwnd")] = flutter::EncodableValue(h_id);
      sub[flutter::EncodableValue("title")] =
          flutter::EncodableValue(WideToUtf8(w_title));
      sub[flutter::EncodableValue("isActive")] =
          flutter::EncodableValue(member_active);
      sub[flutter::EncodableValue("isMinimized")] =
          flutter::EncodableValue(member_min);
      sub[flutter::EncodableValue("iconSlot")] =
          flutter::EncodableValue(w_icon);
      sub_windows.push_back(flutter::EncodableValue(std::move(sub)));
    }

    HWND rep_hwnd = active_member
                        ? active_member
                        : (last_active_still_in_group ? last_active_member
                                                      : grp.hwnds.front());
    const int64_t rep_id =
        static_cast<int64_t>(reinterpret_cast<intptr_t>(rep_hwnd));
    std::wstring rep_title = GetWindowTitleStr(rep_hwnd);
    if (rep_title.empty() && pin && !pin->display_name.empty()) {
      rep_title = pin->display_name;
    }

    const std::wstring& exe_path =
        (pin && !pin->exe_path.empty()) ? pin->exe_path : grp.exe_path;
    const std::wstring app_name =
        (pin && !pin->display_name.empty())
            ? pin->display_name
            : ResolveFriendlyAppName(exe_path, rep_title);

    int rep_icon_slot =
        active_icon_slot >= 0 ? active_icon_slot : EnsureWindowIconSlot(rep_hwnd);
    if (rep_icon_slot < 0) {
      rep_icon_slot = first_icon_slot;
    }
    if (rep_icon_slot < 0 && pin) {
      rep_icon_slot = EnsurePinnedAppIconSlot(pin);
    }

    const bool pinned =
        (pin != nullptr) || IsAppPinned(grp.exe_lower, grp.aumid_lower);
    const std::wstring item_aumid =
        (pin && !pin->aumid.empty()) ? pin->aumid : grp.aumid_lower;

    flutter::EncodableMap item;
    item[flutter::EncodableValue("groupKey")] =
        flutter::EncodableValue(WideToUtf8(grp.key));
    item[flutter::EncodableValue("hwnd")] = flutter::EncodableValue(rep_id);
    item[flutter::EncodableValue("title")] =
        flutter::EncodableValue(WideToUtf8(rep_title));
    item[flutter::EncodableValue("appName")] =
        flutter::EncodableValue(WideToUtf8(app_name));
    item[flutter::EncodableValue("exePath")] =
        flutter::EncodableValue(WideToUtf8(exe_path));
    item[flutter::EncodableValue("aumid")] =
        flutter::EncodableValue(WideToUtf8(item_aumid));
    item[flutter::EncodableValue("isActive")] =
        flutter::EncodableValue(active_member != nullptr);
    item[flutter::EncodableValue("isMinimized")] =
        flutter::EncodableValue(all_minimized);
    item[flutter::EncodableValue("isPinned")] = flutter::EncodableValue(pinned);
    item[flutter::EncodableValue("isRunning")] = flutter::EncodableValue(true);
    item[flutter::EncodableValue("iconSlot")] =
        flutter::EncodableValue(rep_icon_slot);
    item[flutter::EncodableValue("iconPng")] =
        flutter::EncodableValue(std::vector<uint8_t>{});
    item[flutter::EncodableValue("subWindows")] =
        flutter::EncodableValue(std::move(sub_windows));
    return item;
  };

  std::vector<bool> group_consumed(groups.size(), false);
  flutter::EncodableList list;

  // 1. Pinned apps first (in user-pinned order), merging their entire matching
  // running window group into a single grouped slot.
  for (auto& pin : pinned_apps_) {
    int matched_group = -1;
    int fallback_group = -1;
    for (size_t g = 0; g < groups.size(); ++g) {
      if (group_consumed[g]) {
        continue;
      }
      const bool aumid_match =
          !pin.aumid_lower.empty() && !groups[g].aumid_lower.empty() &&
          groups[g].aumid_lower == pin.aumid_lower;
      const bool exe_match =
          !pin.exe_lower.empty() && !groups[g].exe_lower.empty() &&
          groups[g].exe_lower == pin.exe_lower;
      if (!aumid_match && !exe_match) {
        continue;
      }
      if (aumid_match || !IsLikelyWebAppAumid(groups[g].aumid_lower)) {
        matched_group = static_cast<int>(g);
        break;
      }
      if (fallback_group < 0) {
        fallback_group = static_cast<int>(g);
      }
    }
    if (matched_group < 0) {
      matched_group = fallback_group;
    }

    if (matched_group >= 0) {
      group_consumed[static_cast<size_t>(matched_group)] = true;
      list.push_back(flutter::EncodableValue(
          build_group_item(groups[static_cast<size_t>(matched_group)], &pin)));
    } else {
      const int icon_slot = EnsurePinnedAppIconSlot(&pin);
      const std::wstring app_name =
          !pin.display_name.empty()
              ? pin.display_name
              : ResolveFriendlyAppName(pin.exe_path, pin.aumid);
      const std::wstring pin_group_key =
          !pin.exe_lower.empty() ? (L"exe:" + pin.exe_lower)
                                 : (L"aumid:" + pin.aumid_lower);
      std::wstring pin_launch_path;
      if (pin.aumid.find(L'!') == std::wstring::npos) {
        if (!pin.shortcut_path.empty()) {
          const DWORD shortcut_attrs =
              GetFileAttributesW(pin.shortcut_path.c_str());
          if (shortcut_attrs != INVALID_FILE_ATTRIBUTES &&
              (shortcut_attrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
            pin_launch_path = pin.shortcut_path;
          }
        }
        if (pin_launch_path.empty()) {
          pin_launch_path =
              !pin.exe_path.empty() ? pin.exe_path : pin.shortcut_path;
        }
      }
      flutter::EncodableMap item;
      item[flutter::EncodableValue("groupKey")] =
          flutter::EncodableValue(WideToUtf8(pin_group_key));
      item[flutter::EncodableValue("hwnd")] =
          flutter::EncodableValue(static_cast<int64_t>(0));
      item[flutter::EncodableValue("title")] =
          flutter::EncodableValue(WideToUtf8(app_name));
      item[flutter::EncodableValue("appName")] =
          flutter::EncodableValue(WideToUtf8(app_name));
      item[flutter::EncodableValue("exePath")] =
          flutter::EncodableValue(WideToUtf8(pin_launch_path));
      item[flutter::EncodableValue("aumid")] =
          flutter::EncodableValue(WideToUtf8(pin.aumid));
      item[flutter::EncodableValue("isActive")] =
          flutter::EncodableValue(false);
      item[flutter::EncodableValue("isMinimized")] =
          flutter::EncodableValue(false);
      item[flutter::EncodableValue("isPinned")] = flutter::EncodableValue(true);
      item[flutter::EncodableValue("isRunning")] =
          flutter::EncodableValue(false);
      item[flutter::EncodableValue("iconSlot")] =
          flutter::EncodableValue(icon_slot);
      item[flutter::EncodableValue("iconPng")] =
          flutter::EncodableValue(std::vector<uint8_t>{});
      item[flutter::EncodableValue("subWindows")] =
          flutter::EncodableValue(flutter::EncodableList{});
      list.push_back(flutter::EncodableValue(std::move(item)));
    }
  }

  // 2. Remaining running app groups in their stable discovery order.
  for (size_t g = 0; g < groups.size(); ++g) {
    if (group_consumed[g]) {
      continue;
    }
    list.push_back(flutter::EncodableValue(build_group_item(groups[g], nullptr)));
  }

  if (icon_atlas_dirty_) {
    PublishIconAtlas();
    icon_atlas_dirty_ = false;
  }

  return list;
}

void TaskbarShell::ReleaseIconAtlasCallback(void* context) {
  auto* slot = static_cast<IconAtlasSlot*>(context);
  if (!slot || !slot->owner) {
    return;
  }
  IconAtlasSharedState* state = slot->owner;
  std::shared_ptr<IconAtlasSharedState> state_pin;
  std::shared_ptr<const AtlasFrameBuffer> frame_pin;
  {
    std::lock_guard<std::mutex> lock(state->mutex);
    frame_pin = std::move(slot->keep_alive);
    state_pin = std::move(slot->self_pin);
    slot->descriptor.buffer = nullptr;
    slot->descriptor.width = 0;
    slot->descriptor.height = 0;
    slot->in_use = false;
  }
  frame_pin.reset();
  state_pin.reset();
}

const FlutterDesktopPixelBuffer* TaskbarShell::CopyIconAtlasCallback(
    size_t /*width*/,
    size_t /*height*/,
    void* user_data) {
  auto* weak_ptr = static_cast<std::weak_ptr<IconAtlasSharedState>*>(user_data);
  if (!weak_ptr) {
    return nullptr;
  }
  auto state = weak_ptr->lock();
  if (!state || state->shutting_down.load(std::memory_order_acquire)) {
    return nullptr;
  }

  std::lock_guard<std::mutex> lock(state->mutex);
  if (!state->alive || state->shutting_down.load(std::memory_order_acquire) ||
      !state->latest_frame || state->latest_frame->pixels.empty()) {
    return nullptr;
  }

  IconAtlasSlot* chosen = nullptr;
  for (size_t i = 0; i < state->pool.size(); ++i) {
    if (!state->pool[i].in_use) {
      chosen = &state->pool[i];
      chosen->owner = state.get();
      break;
    }
  }
  if (!chosen) {
    return nullptr;
  }

  chosen->in_use = true;
  chosen->self_pin = state;
  chosen->keep_alive = state->latest_frame;
  chosen->descriptor.buffer = chosen->keep_alive->pixels.data();
  chosen->descriptor.width = chosen->keep_alive->width;
  chosen->descriptor.height = chosen->keep_alive->height;
  chosen->descriptor.release_callback = &TaskbarShell::ReleaseIconAtlasCallback;
  chosen->descriptor.release_context = chosen;
  return &chosen->descriptor;
}

void TaskbarShell::UnregisterIconAtlasCallback(void* user_data) {
  delete static_cast<std::weak_ptr<IconAtlasSharedState>*>(user_data);
}

bool TaskbarShell::InitIconAtlas() {
  ShutdownIconAtlas();
  if (!tex_registrar_) {
    return false;
  }

  icon_atlas_pixels_.assign(
      static_cast<size_t>(kIconAtlasWidth) * kIconAtlasHeight * 4u,
      uint8_t{0});
  icon_atlas_slot_hwnd_.fill(0);
  icon_atlas_dirty_ = false;

  icon_atlas_state_ = std::make_shared<IconAtlasSharedState>();
  for (auto& slot : icon_atlas_state_->pool) {
    slot.owner = icon_atlas_state_.get();
  }

  icon_atlas_user_data_ =
      new std::weak_ptr<IconAtlasSharedState>(icon_atlas_state_);

  FlutterDesktopTextureInfo info{};
  info.type = kFlutterDesktopPixelBufferTexture;
  info.pixel_buffer_config.callback = &TaskbarShell::CopyIconAtlasCallback;
  info.pixel_buffer_config.user_data = icon_atlas_user_data_;

  icon_atlas_texture_id_ =
      FlutterDesktopTextureRegistrarRegisterExternalTexture(tex_registrar_,
                                                            &info);
  if (icon_atlas_texture_id_ < 0) {
    delete icon_atlas_user_data_;
    icon_atlas_user_data_ = nullptr;
    icon_atlas_state_.reset();
    return false;
  }

  PublishIconAtlas();
  return true;
}

void TaskbarShell::ShutdownIconAtlas() {
  if (icon_atlas_state_) {
    icon_atlas_state_->shutting_down.store(true, std::memory_order_release);
    std::lock_guard<std::mutex> lock(icon_atlas_state_->mutex);
    icon_atlas_state_->alive = false;
    icon_atlas_state_->latest_frame.reset();
  }

  if (tex_registrar_ && icon_atlas_texture_id_ >= 0) {
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        tex_registrar_, icon_atlas_texture_id_,
        &TaskbarShell::UnregisterIconAtlasCallback, icon_atlas_user_data_);
    icon_atlas_user_data_ = nullptr;
    icon_atlas_texture_id_ = -1;
  } else if (icon_atlas_user_data_) {
    delete icon_atlas_user_data_;
    icon_atlas_user_data_ = nullptr;
  }

  icon_atlas_state_.reset();
  icon_atlas_pixels_.clear();
  icon_atlas_slot_hwnd_.fill(0);
  icon_atlas_dirty_ = false;
}

void TaskbarShell::PublishIconAtlas() {
  if (!icon_atlas_state_ || icon_atlas_pixels_.empty()) {
    return;
  }
  auto frame = std::make_shared<AtlasFrameBuffer>();
  frame->width = static_cast<size_t>(kIconAtlasWidth);
  frame->height = static_cast<size_t>(kIconAtlasHeight);
  frame->pixels = icon_atlas_pixels_;
  {
    std::lock_guard<std::mutex> lock(icon_atlas_state_->mutex);
    if (icon_atlas_state_->alive &&
        !icon_atlas_state_->shutting_down.load(std::memory_order_acquire)) {
      icon_atlas_state_->latest_frame = std::move(frame);
    }
  }
  if (tex_registrar_ && icon_atlas_texture_id_ >= 0 &&
      !shutting_down_.load(std::memory_order_acquire)) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        tex_registrar_, icon_atlas_texture_id_);
  }
}

void TaskbarShell::ClearIconAtlasSlot(int slot_index) {
  if (slot_index < 0 || slot_index >= kIconAtlasMaxSlots ||
      icon_atlas_pixels_.empty()) {
    return;
  }
  const int col = slot_index % kIconAtlasCols;
  const int row = slot_index / kIconAtlasCols;
  const int base_x = col * kIconCellSize;
  const int base_y = row * kIconCellSize;
  for (int y = 0; y < kIconCellSize; ++y) {
    uint8_t* dst = icon_atlas_pixels_.data() +
                   (static_cast<size_t>(base_y + y) * kIconAtlasWidth +
                    static_cast<size_t>(base_x)) *
                       4u;
    std::fill_n(dst, static_cast<size_t>(kIconCellSize) * 4u, uint8_t{0});
  }
  icon_atlas_dirty_ = true;
}

bool TaskbarShell::WriteIconAtlasCellIfChanged(
    int slot_index,
    const std::vector<uint8_t>& cell_rgba,
    bool is_new_slot) {
  if (slot_index < 0 || slot_index >= kIconAtlasMaxSlots ||
      icon_atlas_pixels_.empty() ||
      cell_rgba.size() !=
          static_cast<size_t>(kIconInnerSize) * kIconInnerSize * 4u) {
    return false;
  }

  const int col = slot_index % kIconAtlasCols;
  const int row = slot_index / kIconAtlasCols;
  const int dst_x = col * kIconCellSize + kIconInnerPad;
  const int dst_y = row * kIconCellSize + kIconInnerPad;
  const size_t row_bytes = static_cast<size_t>(kIconInnerSize) * 4u;

  if (!is_new_slot) {
    bool identical = true;
    for (int y = 0; y < kIconInnerSize; ++y) {
      const uint8_t* src_row =
          cell_rgba.data() + static_cast<size_t>(y) * row_bytes;
      const uint8_t* dst_row =
          icon_atlas_pixels_.data() +
          (static_cast<size_t>(dst_y + y) * kIconAtlasWidth +
           static_cast<size_t>(dst_x)) *
              4u;
      if (std::memcmp(src_row, dst_row, row_bytes) != 0) {
        identical = false;
        break;
      }
    }
    if (identical) {
      return false;
    }
  }

  ClearIconAtlasSlot(slot_index);
  for (int y = 0; y < kIconInnerSize; ++y) {
    const uint8_t* src_row =
        cell_rgba.data() + static_cast<size_t>(y) * row_bytes;
    uint8_t* dst_row = icon_atlas_pixels_.data() +
                       (static_cast<size_t>(dst_y + y) * kIconAtlasWidth +
                        static_cast<size_t>(dst_x)) *
                           4u;
    std::copy_n(src_row, row_bytes, dst_row);
  }
  icon_atlas_dirty_ = true;
  return true;
}

int TaskbarShell::AllocateIconAtlasSlot(int64_t hwnd_key) {
  for (int i = 0; i < kIconAtlasMaxSlots; ++i) {
    if (icon_atlas_slot_hwnd_[static_cast<size_t>(i)] == hwnd_key) {
      return i;
    }
  }
  for (int i = 0; i < kIconAtlasMaxSlots; ++i) {
    if (icon_atlas_slot_hwnd_[static_cast<size_t>(i)] == 0) {
      icon_atlas_slot_hwnd_[static_cast<size_t>(i)] = hwnd_key;
      return i;
    }
  }
  return -1;
}

bool TaskbarShell::InitStartMenuAtlas() {
  ShutdownStartMenuAtlas();
  if (!tex_registrar_) {
    return false;
  }

  start_menu_atlas_pixels_.assign(
      static_cast<size_t>(kStartMenuAtlasWidth) * kStartMenuAtlasHeight * 4u,
      uint8_t{0});
  for (auto& key : start_menu_atlas_slot_key_) {
    key.clear();
  }
  start_menu_icon_slots_.clear();
  start_pin_icon_slots_.clear();
  start_menu_atlas_dirty_ = false;

  start_menu_atlas_state_ = std::make_shared<IconAtlasSharedState>();
  for (auto& slot : start_menu_atlas_state_->pool) {
    slot.owner = start_menu_atlas_state_.get();
  }

  start_menu_atlas_user_data_ =
      new std::weak_ptr<IconAtlasSharedState>(start_menu_atlas_state_);

  FlutterDesktopTextureInfo info{};
  info.type = kFlutterDesktopPixelBufferTexture;
  info.pixel_buffer_config.callback = &TaskbarShell::CopyIconAtlasCallback;
  info.pixel_buffer_config.user_data = start_menu_atlas_user_data_;

  start_menu_atlas_texture_id_ =
      FlutterDesktopTextureRegistrarRegisterExternalTexture(tex_registrar_,
                                                            &info);
  if (start_menu_atlas_texture_id_ < 0) {
    delete start_menu_atlas_user_data_;
    start_menu_atlas_user_data_ = nullptr;
    start_menu_atlas_state_.reset();
    return false;
  }

  PublishStartMenuAtlas();
  return true;
}

void TaskbarShell::ShutdownStartMenuAtlas() {
  if (start_menu_atlas_state_) {
    start_menu_atlas_state_->shutting_down.store(true,
                                                 std::memory_order_release);
    std::lock_guard<std::mutex> lock(start_menu_atlas_state_->mutex);
    start_menu_atlas_state_->alive = false;
    start_menu_atlas_state_->latest_frame.reset();
  }

  if (tex_registrar_ && start_menu_atlas_texture_id_ >= 0) {
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        tex_registrar_, start_menu_atlas_texture_id_,
        &TaskbarShell::UnregisterIconAtlasCallback,
        start_menu_atlas_user_data_);
    start_menu_atlas_user_data_ = nullptr;
    start_menu_atlas_texture_id_ = -1;
  } else if (start_menu_atlas_user_data_) {
    delete start_menu_atlas_user_data_;
    start_menu_atlas_user_data_ = nullptr;
  }

  start_menu_atlas_state_.reset();
  start_menu_atlas_pixels_.clear();
  for (auto& key : start_menu_atlas_slot_key_) {
    key.clear();
  }
  start_menu_icon_slots_.clear();
  start_pin_icon_slots_.clear();
  start_menu_atlas_dirty_ = false;
}

void TaskbarShell::PublishStartMenuAtlas() {
  if (!start_menu_atlas_state_ || start_menu_atlas_pixels_.empty()) {
    return;
  }
  auto frame = std::make_shared<AtlasFrameBuffer>();
  frame->width = static_cast<size_t>(kStartMenuAtlasWidth);
  frame->height = static_cast<size_t>(kStartMenuAtlasHeight);
  frame->pixels = start_menu_atlas_pixels_;
  {
    std::lock_guard<std::mutex> lock(start_menu_atlas_state_->mutex);
    if (start_menu_atlas_state_->alive &&
        !start_menu_atlas_state_->shutting_down.load(
            std::memory_order_acquire)) {
      start_menu_atlas_state_->latest_frame = std::move(frame);
    }
  }
  if (tex_registrar_ && start_menu_atlas_texture_id_ >= 0 &&
      !shutting_down_.load(std::memory_order_acquire)) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        tex_registrar_, start_menu_atlas_texture_id_);
  }
}

void TaskbarShell::ClearStartMenuAtlasSlot(int slot_index) {
  if (slot_index < 0 || slot_index >= kStartMenuAtlasMaxSlots ||
      start_menu_atlas_pixels_.empty()) {
    return;
  }
  const int col = slot_index % kStartMenuAtlasCols;
  const int row = slot_index / kStartMenuAtlasCols;
  const int base_x = col * kIconCellSize;
  const int base_y = row * kIconCellSize;
  for (int y = 0; y < kIconCellSize; ++y) {
    uint8_t* dst =
        start_menu_atlas_pixels_.data() +
        (static_cast<size_t>(base_y + y) * kStartMenuAtlasWidth +
         static_cast<size_t>(base_x)) *
            4u;
    std::fill_n(dst, static_cast<size_t>(kIconCellSize) * 4u, uint8_t{0});
  }
  start_menu_atlas_dirty_ = true;
}

bool TaskbarShell::WriteStartMenuAtlasCell(
    int slot_index,
    const std::vector<uint8_t>& cell_rgba) {
  if (slot_index < 0 || slot_index >= kStartMenuAtlasMaxSlots ||
      start_menu_atlas_pixels_.empty() ||
      cell_rgba.size() !=
          static_cast<size_t>(kIconInnerSize) * kIconInnerSize * 4u) {
    return false;
  }

  ClearStartMenuAtlasSlot(slot_index);
  const int col = slot_index % kStartMenuAtlasCols;
  const int row = slot_index / kStartMenuAtlasCols;
  const int dst_x = col * kIconCellSize + kIconInnerPad;
  const int dst_y = row * kIconCellSize + kIconInnerPad;
  const size_t row_bytes = static_cast<size_t>(kIconInnerSize) * 4u;
  for (int y = 0; y < kIconInnerSize; ++y) {
    const uint8_t* src_row =
        cell_rgba.data() + static_cast<size_t>(y) * row_bytes;
    uint8_t* dst_row =
        start_menu_atlas_pixels_.data() +
        (static_cast<size_t>(dst_y + y) * kStartMenuAtlasWidth +
         static_cast<size_t>(dst_x)) *
            4u;
    std::copy_n(src_row, row_bytes, dst_row);
  }
  start_menu_atlas_dirty_ = true;
  return true;
}

int TaskbarShell::AllocateStartMenuAtlasSlot(const std::wstring& key) {
  if (key.empty()) {
    return -1;
  }
  for (int i = 0; i < kStartMenuAtlasMaxSlots; ++i) {
    if (start_menu_atlas_slot_key_[static_cast<size_t>(i)] == key) {
      return i;
    }
  }
  for (int i = 0; i < kStartMenuAtlasMaxSlots; ++i) {
    if (start_menu_atlas_slot_key_[static_cast<size_t>(i)].empty()) {
      start_menu_atlas_slot_key_[static_cast<size_t>(i)] = key;
      return i;
    }
  }
  return -1;
}

int TaskbarShell::EnsureWindowIconSlot(HWND target_hwnd) {
  if (icon_atlas_texture_id_ < 0 || icon_atlas_pixels_.empty()) {
    return -1;
  }

  const int64_t hwnd_key =
      static_cast<int64_t>(reinterpret_cast<intptr_t>(target_hwnd));
  const ULONGLONG now_ms = GetTickCount64();
  auto cache_it = icon_cache_.find(hwnd_key);

  // Fast-path cache hit: avoid cross-process SendMessageTimeoutW(WM_GETICON)
  // IPC on every window enumeration; re-verify at most every 15 seconds.
  if (cache_it != icon_cache_.end() && cache_it->second.slot_index >= 0 &&
      (now_ms - cache_it->second.last_check_ms) < 15000) {
    return cache_it->second.slot_index;
  }

  HICON icon = nullptr;
  bool owns_icon = false;
  DWORD_PTR msg_result = 0;

  if (SendMessageTimeoutW(target_hwnd, WM_GETICON, ICON_BIG, 0,
                          SMTO_ABORTIFHUNG, 35, &msg_result) &&
      msg_result != 0) {
    icon = reinterpret_cast<HICON>(msg_result);
  }
  if (!icon &&
      SendMessageTimeoutW(target_hwnd, WM_GETICON, ICON_SMALL2, 0,
                          SMTO_ABORTIFHUNG, 35, &msg_result) &&
      msg_result != 0) {
    icon = reinterpret_cast<HICON>(msg_result);
  }
  if (!icon) {
    icon = reinterpret_cast<HICON>(GetClassLongPtrW(target_hwnd, GCLP_HICON));
  }
  if (!icon) {
    icon = reinterpret_cast<HICON>(GetClassLongPtrW(target_hwnd, GCLP_HICONSM));
  }

  if (icon && cache_it != icon_cache_.end() &&
      cache_it->second.icon_handle == icon && cache_it->second.slot_index >= 0) {
    cache_it->second.last_check_ms = now_ms;
    return cache_it->second.slot_index;
  }

  if (!icon) {
    // Reuse already-rasterized shell fallback icon for this HWND if present.
    if (cache_it != icon_cache_.end() && cache_it->second.slot_index >= 0) {
      cache_it->second.last_check_ms = now_ms;
      return cache_it->second.slot_index;
    }
    std::wstring exe_path = GetWindowExecutablePath(target_hwnd);
    if (!exe_path.empty()) {
      SHFILEINFOW sfi{};
      if (SHGetFileInfoW(exe_path.c_str(), 0, &sfi, sizeof(sfi),
                         SHGFI_ICON | SHGFI_LARGEICON) &&
          sfi.hIcon) {
        icon = sfi.hIcon;
        owns_icon = true;
      }
    }
  }

  if (!icon) {
    return (cache_it != icon_cache_.end()) ? cache_it->second.slot_index : -1;
  }

  std::vector<uint8_t> cell_rgba;
  const bool rasterized =
      RasterizeHiconToPrgba(icon, kIconInnerSize, &cell_rgba);
  if (owns_icon) {
    DestroyIcon(icon);
  }
  if (!rasterized ||
      cell_rgba.size() !=
          static_cast<size_t>(kIconInnerSize) * kIconInnerSize * 4u) {
    return (cache_it != icon_cache_.end()) ? cache_it->second.slot_index : -1;
  }

  const bool reused_slot =
      (cache_it != icon_cache_.end() && cache_it->second.slot_index >= 0);
  int slot = reused_slot ? cache_it->second.slot_index
                         : AllocateIconAtlasSlot(hwnd_key);
  if (slot < 0) {
    return -1;
  }

  WriteIconAtlasCellIfChanged(slot, cell_rgba, !reused_slot);

  icon_cache_[hwnd_key] = CachedIcon{owns_icon ? nullptr : icon, slot, now_ms};
  return slot;
}

bool TaskbarShell::RasterizeHiconToPrgba(HICON hicon,
                                         int target_size,
                                         std::vector<uint8_t>* out_pixels) {
  if (!hicon || !wic_factory_ || !out_pixels || target_size <= 0) {
    return false;
  }

  Microsoft::WRL::ComPtr<IWICBitmap> bitmap;
  if (FAILED(wic_factory_->CreateBitmapFromHICON(hicon, &bitmap)) || !bitmap) {
    // Fallback to GDI DrawIconEx matte recovery for legacy/non-WIC HICONs.
    HDC screen_dc = GetDC(nullptr);
    HDC mem_dc = CreateCompatibleDC(screen_dc);
    if (screen_dc) ReleaseDC(nullptr, screen_dc);
    if (!mem_dc) return false;

    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = target_size;
    bmi.bmiHeader.biHeight = -target_size;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    uint8_t* bits_black = nullptr;
    HBITMAP bmp_black = CreateDIBSection(
        mem_dc, &bmi, DIB_RGB_COLORS, reinterpret_cast<void**>(&bits_black),
        nullptr, 0);
    if (!bmp_black || !bits_black) {
      if (bmp_black) DeleteObject(bmp_black);
      DeleteDC(mem_dc);
      return false;
    }

    const size_t px_count =
        static_cast<size_t>(target_size) * static_cast<size_t>(target_size);
    const size_t byte_count = px_count * 4u;
    std::memset(bits_black, 0, byte_count);
    HGDIOBJ old_obj = SelectObject(mem_dc, bmp_black);
    const BOOL drew_black =
        DrawIconEx(mem_dc, 0, 0, hicon, target_size, target_size, 0, nullptr,
                   DI_NORMAL);
    SelectObject(mem_dc, old_obj);
    if (!drew_black) {
      DeleteObject(bmp_black);
      DeleteDC(mem_dc);
      return false;
    }

    bool has_alpha = false;
    for (size_t i = 0; i < px_count; ++i) {
      if (bits_black[i * 4u + 3u] != 0) {
        has_alpha = true;
        break;
      }
    }

    out_pixels->resize(byte_count);
    uint8_t* dst = out_pixels->data();
    if (has_alpha) {
      for (size_t i = 0; i < px_count; ++i) {
        const uint8_t b = bits_black[i * 4u + 0u];
        const uint8_t g = bits_black[i * 4u + 1u];
        const uint8_t r = bits_black[i * 4u + 2u];
        const uint8_t a = bits_black[i * 4u + 3u];
        dst[i * 4u + 0u] = std::min(r, a);
        dst[i * 4u + 1u] = std::min(g, a);
        dst[i * 4u + 2u] = std::min(b, a);
        dst[i * 4u + 3u] = a;
      }
    } else {
      uint8_t* bits_white = nullptr;
      HBITMAP bmp_white = CreateDIBSection(
          mem_dc, &bmi, DIB_RGB_COLORS, reinterpret_cast<void**>(&bits_white),
          nullptr, 0);
      if (!bmp_white || !bits_white) {
        if (bmp_white) DeleteObject(bmp_white);
        DeleteObject(bmp_black);
        DeleteDC(mem_dc);
        return false;
      }
      std::memset(bits_white, 0xFF, byte_count);
      old_obj = SelectObject(mem_dc, bmp_white);
      DrawIconEx(mem_dc, 0, 0, hicon, target_size, target_size, 0, nullptr,
                 DI_NORMAL);
      SelectObject(mem_dc, old_obj);
      for (size_t i = 0; i < px_count; ++i) {
        const int bb = bits_black[i * 4u + 0u];
        const int gb = bits_black[i * 4u + 1u];
        const int rb = bits_black[i * 4u + 2u];
        const int bw = bits_white[i * 4u + 0u];
        const int gw = bits_white[i * 4u + 1u];
        const int rw = bits_white[i * 4u + 2u];
        const int diff = ((rw - rb) + (gw - gb) + (bw - bb)) / 3;
        const uint8_t a = static_cast<uint8_t>(std::clamp(255 - diff, 0, 255));
        dst[i * 4u + 0u] = static_cast<uint8_t>(std::min(rb, static_cast<int>(a)));
        dst[i * 4u + 1u] = static_cast<uint8_t>(std::min(gb, static_cast<int>(a)));
        dst[i * 4u + 2u] = static_cast<uint8_t>(std::min(bb, static_cast<int>(a)));
        dst[i * 4u + 3u] = a;
      }
      DeleteObject(bmp_white);
    }

    DeleteObject(bmp_black);
    DeleteDC(mem_dc);
    return true;
  }

  UINT src_w = 0;
  UINT src_h = 0;
  bitmap->GetSize(&src_w, &src_h);
  const bool is_upscaling =
      (src_w > 0 && src_w < static_cast<UINT>(target_size)) ||
      (src_h > 0 && src_h < static_cast<UINT>(target_size));

  Microsoft::WRL::ComPtr<IWICBitmapScaler> scaler;
  if (FAILED(wic_factory_->CreateBitmapScaler(&scaler)) || !scaler) {
    return false;
  }
  // Fant is optimized for downscaling but softens small 16x16/24x24 tray icons
  // when upscaling; HighQualityCubic preserves crisp edges on small tray icons.
  if (FAILED(scaler->Initialize(
          bitmap.Get(), static_cast<UINT>(target_size),
          static_cast<UINT>(target_size),
          is_upscaling ? WICBitmapInterpolationModeHighQualityCubic
                       : WICBitmapInterpolationModeFant))) {
    return false;
  }

  Microsoft::WRL::ComPtr<IWICFormatConverter> converter;
  if (FAILED(wic_factory_->CreateFormatConverter(&converter)) || !converter) {
    return false;
  }

  const UINT stride = static_cast<UINT>(target_size) * 4u;
  const UINT buf_size = stride * static_cast<UINT>(target_size);
  out_pixels->resize(buf_size);

  if (SUCCEEDED(converter->Initialize(scaler.Get(), GUID_WICPixelFormat32bppPRGBA,
                                      WICBitmapDitherTypeNone, nullptr, 0.0,
                                      WICBitmapPaletteTypeCustom))) {
    return SUCCEEDED(
        converter->CopyPixels(nullptr, stride, buf_size, out_pixels->data()));
  }

  // Fallback: convert to 32bpp BGRA and premultiply + swizzle to PRGBA.
  Microsoft::WRL::ComPtr<IWICFormatConverter> bgra_conv;
  if (FAILED(wic_factory_->CreateFormatConverter(&bgra_conv)) || !bgra_conv ||
      FAILED(bgra_conv->Initialize(scaler.Get(), GUID_WICPixelFormat32bppBGRA,
                                   WICBitmapDitherTypeNone, nullptr, 0.0,
                                   WICBitmapPaletteTypeCustom))) {
    return false;
  }
  if (FAILED(bgra_conv->CopyPixels(nullptr, stride, buf_size,
                                   out_pixels->data()))) {
    return false;
  }
  const size_t pixel_count =
      static_cast<size_t>(target_size) * static_cast<size_t>(target_size);
  uint8_t* p = out_pixels->data();
  for (size_t i = 0; i < pixel_count; ++i) {
    const uint8_t b = p[0];
    const uint8_t g = p[1];
    const uint8_t r = p[2];
    const uint8_t a = p[3];
    p[0] = static_cast<uint8_t>((static_cast<uint32_t>(r) * a + 127u) / 255u);
    p[1] = static_cast<uint8_t>((static_cast<uint32_t>(g) * a + 127u) / 255u);
    p[2] = static_cast<uint8_t>((static_cast<uint32_t>(b) * a + 127u) / 255u);
    p[3] = a;
    p += 4;
  }
  return true;
}

namespace {

void ForceBringWindowToForeground(HWND target, HWND self_hwnd = nullptr) {
  if (!target || !IsWindow(target)) {
    return;
  }
  HWND activate_target = ResolveActivationTarget(target);
  if (!activate_target || !IsWindow(activate_target)) {
    activate_target = target;
  }

  DWORD target_pid = 0;
  DWORD target_tid = GetWindowThreadProcessId(activate_target, &target_pid);
  if (target_pid != 0) {
    AllowSetForegroundWindow(target_pid);
  }

  // Step 0: Restore if hidden or minimized (never alter a non-minimized
  // window's maximized/snapped placement).
  if (!IsWindowVisible(target)) {
    ShowWindow(target, IsIconic(target) ? SW_RESTORE : SW_SHOW);
  } else if (IsIconic(target)) {
    ShowWindow(target, SW_RESTORE);
  }
  if (activate_target != target && IsIconic(activate_target)) {
    ShowWindow(activate_target, SW_RESTORE);
  }

  auto ensure_taskbar_on_top = [self_hwnd]() {
    if (self_hwnd && IsWindow(self_hwnd)) {
      SetWindowPos(self_hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    }
  };

  // Tier 1: Direct Win32 activation — ALWAYS verify GetForegroundWindow()
  // instead of trusting SetForegroundWindow's BOOL return (Windows 11 can
  // return TRUE while only flashing the taskbar button under foreground lock).
  BringWindowToTop(activate_target);
  SetForegroundWindow(activate_target);
  if (IsTargetInForeground(target, activate_target)) {
    ensure_taskbar_on_top();
    return;
  }

  // Tier 2: Official User32 Alt+Tab shell switcher API — raises overlapping
  // windows across processes (including UWP/WinUI3/Electron) cleanly even from
  // a WS_EX_NOACTIVATE taskbar window.
  SwitchToThisWindow(activate_target, TRUE);
  if (IsTargetInForeground(target, activate_target)) {
    ensure_taskbar_on_top();
    return;
  }

  // Tier 3: Briefly attach input queue to both the current foreground thread
  // and the target thread, then raise Z-order and activate.
  HWND fg = GetForegroundWindow();
  DWORD cur_tid = GetCurrentThreadId();
  DWORD fg_tid = fg ? GetWindowThreadProcessId(fg, nullptr) : 0;
  bool attached_fg =
      (fg_tid != 0 && fg_tid != cur_tid)
          ? (AttachThreadInput(cur_tid, fg_tid, TRUE) != FALSE)
          : false;
  bool attached_target =
      (target_tid != 0 && target_tid != cur_tid && target_tid != fg_tid)
          ? (AttachThreadInput(cur_tid, target_tid, TRUE) != FALSE)
          : false;

  SetWindowPos(activate_target, HWND_TOP, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
  BringWindowToTop(activate_target);
  SetForegroundWindow(activate_target);

  if (attached_target) {
    AttachThreadInput(cur_tid, target_tid, FALSE);
  }
  if (attached_fg) {
    AttachThreadInput(cur_tid, fg_tid, FALSE);
  }
  if (IsTargetInForeground(target, activate_target)) {
    ensure_taskbar_on_top();
    return;
  }

  // Tier 4: Guaranteed Z-order lift above all overlapping non-topmost windows
  // without synthetic keyboard injection (avoiding UIPI-split stuck VK_RMENU
  // when transitioning focus to elevated or anti-cheat protected windows).
  const bool was_topmost =
      (GetWindowLongPtrW(activate_target, GWL_EXSTYLE) & WS_EX_TOPMOST) != 0;
  if (!was_topmost && !IsHungAppWindow(activate_target)) {
    SetWindowPos(activate_target, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    SetWindowPos(activate_target, HWND_NOTOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
  } else {
    SetWindowPos(activate_target, HWND_TOP, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
  }
  BringWindowToTop(activate_target);
  SetForegroundWindow(activate_target);
  SwitchToThisWindow(activate_target, TRUE);

  ensure_taskbar_on_top();
}

struct ShortcutLinkInfo {
  std::wstring target_path;
  std::wstring arguments;
};

ShortcutLinkInfo ResolveShortcutInfo(const std::wstring& path) {
  ShortcutLinkInfo info{};
  if (path.size() < 4) {
    return info;
  }
  const std::wstring tail = ToLowerStr(path.substr(path.size() - 4));
  if (tail != L".lnk") {
    info.target_path = path;
    return info;
  }
  IShellLinkW* link = nullptr;
  if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                              IID_IShellLinkW,
                              reinterpret_cast<void**>(&link))) ||
      !link) {
    return info;
  }
  IPersistFile* pf = nullptr;
  if (SUCCEEDED(link->QueryInterface(IID_IPersistFile,
                                     reinterpret_cast<void**>(&pf))) &&
      pf) {
    if (SUCCEEDED(pf->Load(path.c_str(), STGM_READ))) {
      wchar_t target_buf[MAX_PATH * 2] = {};
      if (SUCCEEDED(link->GetPath(target_buf, ARRAYSIZE(target_buf), nullptr,
                                  SLGP_RAWPATH)) &&
          target_buf[0] != L'\0') {
        wchar_t expanded[MAX_PATH * 4] = {};
        const DWORD exp_len = ExpandEnvironmentStringsW(target_buf, expanded,
                                                        ARRAYSIZE(expanded));
        info.target_path = (exp_len > 0 && exp_len < ARRAYSIZE(expanded))
                               ? std::wstring(expanded)
                               : std::wstring(target_buf);
      }
      wchar_t args_buf[2048] = {};
      if (SUCCEEDED(link->GetArguments(args_buf, ARRAYSIZE(args_buf))) &&
          args_buf[0] != L'\0') {
        std::wstring args(args_buf);
        while (!args.empty() && std::iswspace(args.front())) {
          args.erase(args.begin());
        }
        while (!args.empty() && std::iswspace(args.back())) {
          args.pop_back();
        }
        info.arguments = std::move(args);
      }
    }
    pf->Release();
  }
  link->Release();
  return info;
}

bool IsMultiInstanceHostExe(const std::wstring& exe_lower) {
  if (exe_lower.empty()) {
    return false;
  }
  const size_t slash = exe_lower.find_last_of(L"\\/");
  const std::wstring fname =
      (slash == std::wstring::npos) ? exe_lower : exe_lower.substr(slash + 1);
  static constexpr const wchar_t* kMultiInstanceHosts[] = {
      L"cmd.exe",      L"powershell.exe", L"pwsh.exe",
      L"mmc.exe",      L"explorer.exe",   L"wt.exe",
      L"python.exe",   L"pythonw.exe",    L"rundll32.exe",
  };
  for (const wchar_t* host : kMultiInstanceHosts) {
    if (fname == host) {
      return true;
    }
  }
  return false;
}

std::wstring GetFullExplorerExePath() {
  wchar_t win_dir[MAX_PATH] = {};
  const UINT len = GetWindowsDirectoryW(win_dir, ARRAYSIZE(win_dir));
  if (len > 0 && len < ARRAYSIZE(win_dir)) {
    std::wstring path(win_dir, len);
    if (!path.empty() && path.back() != L'\\') {
      path.push_back(L'\\');
    }
    return path + L"explorer.exe";
  }
  return L"C:\\Windows\\explorer.exe";
}

bool IsIgnoredHelperWindowClass(const std::wstring& cls) {
  return cls == L"Shell_TrayWnd" || cls == L"Shell_SecondaryTrayWnd" ||
         cls == L"Progman" || cls == L"WorkerW" ||
         cls == L"Windows.UI.Core.CoreWindow" ||
         cls == L"TopLevelWindowForOverflowXamlIsland" ||
         cls == L"NotifyIconOverflowWindow" ||
         cls == L"LIQUID_GLASS_TASKBAR_TOOLTIP" || cls == L"IME" ||
         cls == L"MSCTFIME UI" || cls == L"GDI+ Hook Window Class" ||
         cls == L"Chrome_SystemMessageWindow" ||
         cls == L"Chrome_WidgetWin_0" || cls == L"tooltips_class32" ||
         cls == L"DummyDWMListenerWindow";
}

HWND FindTrayHiddenOrExistingMainWindow(const std::wstring& exe_lower,
                                        HWND self_hwnd) {
  if (exe_lower.empty()) {
    return nullptr;
  }
  struct SearchCtx {
    const std::wstring* exe_lower;
    HWND self_hwnd;
    HWND best_visible;
    int64_t best_visible_area;
    HWND best_hidden;
    int64_t best_hidden_area;
  };
  SearchCtx ctx{&exe_lower, self_hwnd, nullptr, -1, nullptr, -1};

  EnumWindows(
      [](HWND hwnd, LPARAM lparam) -> BOOL {
        auto* c = reinterpret_cast<SearchCtx*>(lparam);
        if (hwnd == c->self_hwnd) {
          return TRUE;
        }
        if (GetWindow(hwnd, GW_OWNER) != nullptr) {
          return TRUE;
        }
        const LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        const LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_STYLE);
        const bool is_app_window = (ex & WS_EX_APPWINDOW) != 0;
        if (!is_app_window &&
            ((ex & WS_EX_TOOLWINDOW) != 0 || (ex & WS_EX_NOACTIVATE) != 0)) {
          return TRUE;
        }
        const bool has_main_chrome =
            is_app_window ||
            (style & (WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX |
                      WS_MAXIMIZEBOX | WS_SYSMENU)) != 0;
        if (!has_main_chrome) {
          return TRUE;
        }
        if (GetWindowTextLengthW(hwnd) <= 0) {
          return TRUE;
        }

        const std::wstring cls = GetWindowClassNameStr(hwnd);
        if (IsIgnoredHelperWindowClass(cls)) {
          return TRUE;
        }

        const bool iconic = IsIconic(hwnd) != FALSE;
        RECT r{};
        int64_t area = 0;
        if (iconic) {
          area = 640LL * 480LL;
        } else {
          if (!GetWindowRect(hwnd, &r)) {
            return TRUE;
          }
          const int64_t w = static_cast<int64_t>(r.right) - r.left;
          const int64_t h = static_cast<int64_t>(r.bottom) - r.top;
          if (w < 200 || h < 140) {
            return TRUE;
          }
          area = w * h;
        }

        const std::wstring hwnd_exe = ToLowerStr(GetWindowExecutablePath(hwnd));
        if (hwnd_exe != *c->exe_lower) {
          return TRUE;
        }

        if (IsWindowVisible(hwnd) && !IsWindowCloaked(hwnd)) {
          if (area > c->best_visible_area) {
            c->best_visible = hwnd;
            c->best_visible_area = area;
          }
        } else {
          if (area > c->best_hidden_area) {
            c->best_hidden = hwnd;
            c->best_hidden_area = area;
          }
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&ctx));

  return ctx.best_visible ? ctx.best_visible : ctx.best_hidden;
}

std::wstring ExtractParentDir(const std::wstring& path) {
  const size_t pos = path.find_last_of(L"\\/");
  if (pos == std::wstring::npos || pos == 0) {
    return {};
  }
  return path.substr(0, pos);
}

}  // namespace

void TaskbarShell::ActivateOrMinimizeWindow(int64_t hwnd_val) {
  fullscreen_hotkey_return_hwnd_ = nullptr;
  HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
  if (!target || !IsWindow(target)) {
    return;
  }

  HWND activate_target = ResolveActivationTarget(target);
  HWND fg = GetForegroundWindow();

  // Only minimize when the target window (or its owned popup) is ACTUALLY the
  // current foreground window — never minimize based on a stale cached handle
  // when focus is on another overlapping window, the desktop, or our menu.
  if (fg && fg != self_hwnd_ && !IsIconic(target) &&
      IsTargetWindowActive(target, activate_target, fg)) {
    ShowWindowAsync(target, SW_MINIMIZE);
    return;
  }

  ForceBringWindowToForeground(target, self_hwnd_);
  HWND new_fg = GetForegroundWindow();
  if (new_fg && new_fg != self_hwnd_) {
    last_foreground_hwnd_ = new_fg;
  } else if (IsTargetInForeground(target, activate_target)) {
    last_foreground_hwnd_ = target;
  }
  if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
    channel_->InvokeMethod("onWindowsChanged", nullptr);
  }
}

void TaskbarShell::CloseTargetWindow(int64_t hwnd_val) {
  HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
  if (target && IsWindow(target)) {
    PostMessageW(target, WM_CLOSE, 0, 0);
  }
}

void TaskbarShell::ActivateWindowOnly(int64_t hwnd_val) {
  fullscreen_hotkey_return_hwnd_ = nullptr;
  HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
  if (!target || !IsWindow(target)) {
    return;
  }
  HWND activate_target = ResolveActivationTarget(target);
  ForceBringWindowToForeground(target, self_hwnd_);
  HWND new_fg = GetForegroundWindow();
  if (new_fg && new_fg != self_hwnd_) {
    last_foreground_hwnd_ = new_fg;
  } else if (IsTargetInForeground(target, activate_target)) {
    last_foreground_hwnd_ = target;
  }
  if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
    channel_->InvokeMethod("onWindowsChanged", nullptr);
  }
}

void TaskbarShell::MinimizeTargetWindow(int64_t hwnd_val) {
  HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
  if (target && IsWindow(target) && !IsIconic(target)) {
    ShowWindowAsync(target, SW_MINIMIZE);
  }
}

void TaskbarShell::ToggleMaximizeTargetWindow(int64_t hwnd_val) {
  HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
  if (!target || !IsWindow(target)) {
    return;
  }
  if (IsZoomed(target)) {
    ShowWindowAsync(target, SW_RESTORE);
  } else {
    ShowWindowAsync(target, SW_MAXIMIZE);
  }
  ForceBringWindowToForeground(target, self_hwnd_);
}

void TaskbarShell::CloseTargetWindows(const std::vector<int64_t>& hwnds) {
  for (int64_t hwnd_val : hwnds) {
    HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
    if (target && IsWindow(target)) {
      PostMessageW(target, WM_CLOSE, 0, 0);
    }
  }
}

void TaskbarShell::SyncWindowThumbnails(
    const std::vector<ThumbnailSlotRequest>& slots,
    double opacity) {
  if (!self_hwnd_ || slots.empty()) {
    ClearWindowThumbnails();
    return;
  }

  HMONITOR monitor = MonitorFromWindow(self_hwnd_, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const double dpr = dpi > 0 ? (dpi / 96.0) : 1.0;

  RECT client_rc{};
  if (!GetClientRect(self_hwnd_, &client_rc)) {
    return;
  }
  const int client_w = client_rc.right - client_rc.left;
  const int client_h = client_rc.bottom - client_rc.top;
  const BYTE alpha =
      static_cast<BYTE>(std::clamp(opacity, 0.0, 1.0) * 255.0 + 0.5);

  std::unordered_set<HWND> desired;
  desired.reserve(slots.size());
  for (const auto& s : slots) {
    if (s.hwnd && s.hwnd != self_hwnd_ && IsWindow(s.hwnd)) {
      desired.insert(s.hwnd);
    }
  }

  // Unregister thumbnails that are no longer displayed or whose HWND died.
  for (auto it = dwm_thumbnails_.begin(); it != dwm_thumbnails_.end();) {
    if (desired.find(it->first) == desired.end() || !IsWindow(it->first)) {
      if (it->second) {
        DwmUnregisterThumbnail(it->second);
      }
      it = dwm_thumbnails_.erase(it);
    } else {
      ++it;
    }
  }

  for (const auto& s : slots) {
    if (!s.hwnd || s.hwnd == self_hwnd_ || !IsWindow(s.hwnd)) {
      continue;
    }

    HTHUMBNAIL thumb = nullptr;
    auto it = dwm_thumbnails_.find(s.hwnd);
    if (it != dwm_thumbnails_.end()) {
      thumb = it->second;
    } else {
      if (SUCCEEDED(DwmRegisterThumbnail(self_hwnd_, s.hwnd, &thumb)) &&
          thumb) {
        dwm_thumbnails_[s.hwnd] = thumb;
      } else {
        continue;
      }
    }

    SIZE src_size{};
    if (FAILED(DwmQueryThumbnailSourceSize(thumb, &src_size)) ||
        src_size.cx <= 0 || src_size.cy <= 0) {
      RECT ef{};
      if (SUCCEEDED(DwmGetWindowAttribute(s.hwnd, DWMWA_EXTENDED_FRAME_BOUNDS,
                                          &ef, sizeof(ef))) &&
          (ef.right - ef.left) > 0 && (ef.bottom - ef.top) > 0) {
        src_size.cx = ef.right - ef.left;
        src_size.cy = ef.bottom - ef.top;
      } else {
        RECT wr{};
        if (GetWindowRect(s.hwnd, &wr) && (wr.right - wr.left) > 0 &&
            (wr.bottom - wr.top) > 0) {
          src_size.cx = wr.right - wr.left;
          src_size.cy = wr.bottom - wr.top;
        }
      }
    }

    const int slot_l =
        std::clamp(static_cast<int>(std::round(s.left * dpr)), 0, client_w);
    const int slot_t =
        std::clamp(static_cast<int>(std::round(s.top * dpr)), 0, client_h);
    const int slot_r = std::clamp(
        static_cast<int>(std::round((s.left + s.width) * dpr)), slot_l,
        client_w);
    const int slot_b = std::clamp(
        static_cast<int>(std::round((s.top + s.height) * dpr)), slot_t,
        client_h);
    const int slot_w = slot_r - slot_l;
    const int slot_h = slot_b - slot_t;

    DWM_THUMBNAIL_PROPERTIES props{};
    props.dwFlags = DWM_TNP_RECTDESTINATION | DWM_TNP_VISIBLE |
                    DWM_TNP_OPACITY | DWM_TNP_SOURCECLIENTAREAONLY;
    props.fSourceClientAreaOnly = FALSE;
    props.opacity = alpha;

    if (alpha == 0 || slot_w <= 2 || slot_h <= 2 || src_size.cx <= 0 ||
        src_size.cy <= 0) {
      props.fVisible = FALSE;
      props.rcDestination = RECT{slot_l, slot_t, slot_l, slot_t};
    } else {
      const double scale_x = static_cast<double>(slot_w) / src_size.cx;
      const double scale_y = static_cast<double>(slot_h) / src_size.cy;
      // Preserve aspect ratio and avoid over-enlarging tiny dialog windows.
      const double fit_scale = std::min(1.0, std::min(scale_x, scale_y));
      const int dst_w =
          std::max(1, static_cast<int>(std::round(src_size.cx * fit_scale)));
      const int dst_h =
          std::max(1, static_cast<int>(std::round(src_size.cy * fit_scale)));
      const int dst_l = slot_l + (slot_w - dst_w) / 2;
      const int dst_t = slot_t + (slot_h - dst_h) / 2;
      props.fVisible = TRUE;
      props.rcDestination = RECT{dst_l, dst_t, dst_l + dst_w, dst_t + dst_h};
    }

    DwmUpdateThumbnailProperties(thumb, &props);
  }
}

void TaskbarShell::HideWindowThumbnails() {
  for (auto& kv : dwm_thumbnails_) {
    if (!kv.second) continue;
    DWM_THUMBNAIL_PROPERTIES props{};
    props.dwFlags = DWM_TNP_VISIBLE | DWM_TNP_OPACITY;
    props.fVisible = FALSE;
    props.opacity = 0;
    DwmUpdateThumbnailProperties(kv.second, &props);
  }
}

void TaskbarShell::ClearWindowThumbnails() {
  for (auto& kv : dwm_thumbnails_) {
    if (kv.second) {
      DwmUnregisterThumbnail(kv.second);
    }
  }
  dwm_thumbnails_.clear();
}

void TaskbarShell::OpenWindowLocation(int64_t hwnd_val,
                                      const std::string& exe_path_utf8) {
  std::wstring exe_path;
  if (hwnd_val != 0) {
    HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
    if (target && IsWindow(target)) {
      exe_path = GetWindowExecutablePath(target);
    }
  }
  if (exe_path.empty() && !exe_path_utf8.empty()) {
    exe_path = Utf8ToWide(exe_path_utf8);
  }
  if (exe_path.empty()) {
    return;
  }
  const std::wstring params = L"/select,\"" + exe_path + L"\"";
  process_elevation::LaunchUnelevated(L"explorer.exe", params);
}

int TaskbarShell::EnsurePinnedAppIconSlot(PinnedAppEntry* entry) {
  if (!entry || icon_atlas_texture_id_ < 0 || icon_atlas_pixels_.empty()) {
    return -1;
  }
  if (entry->icon_slot >= 0 && entry->icon_slot < kIconAtlasMaxSlots &&
      icon_atlas_slot_hwnd_[static_cast<size_t>(entry->icon_slot)] ==
          entry->slot_key) {
    return entry->icon_slot;
  }
  if (entry->exe_path.empty() && entry->aumid.empty() &&
      entry->shortcut_path.empty()) {
    return -1;
  }

  std::vector<uint8_t> cell_rgba;
  // Overlay-free extraction: resolves .lnk targets / custom icon locations
  // (preserving icon indices) and uses ExtractIconExW /
  // IShellItemImageFactory(SIIGBF_ICONONLY) so pinned shortcuts never show the
  // link-arrow overlay badge.
  const bool rasterized =
      wic_factory_ &&
      shell_panels::ExtractPinnedIconPrgba(
          entry->exe_path, entry->aumid, entry->shortcut_path, kIconInnerSize,
          wic_factory_.Get(), &cell_rgba);

  if (!rasterized ||
      cell_rgba.size() !=
          static_cast<size_t>(kIconInnerSize) * kIconInnerSize * 4u) {
    return -1;
  }

  if (entry->slot_key >= 0) {
    entry->slot_key = -(++next_pinned_slot_key_);
  }
  int slot = AllocateIconAtlasSlot(entry->slot_key);
  if (slot < 0) {
    return -1;
  }

  ClearIconAtlasSlot(slot);
  const int col = slot % kIconAtlasCols;
  const int row = slot / kIconAtlasCols;
  const int dst_x = col * kIconCellSize + kIconInnerPad;
  const int dst_y = row * kIconCellSize + kIconInnerPad;
  const size_t row_bytes = static_cast<size_t>(kIconInnerSize) * 4u;
  for (int y = 0; y < kIconInnerSize; ++y) {
    const uint8_t* src_row =
        cell_rgba.data() + static_cast<size_t>(y) * row_bytes;
    uint8_t* dst_row = icon_atlas_pixels_.data() +
                       (static_cast<size_t>(dst_y + y) * kIconAtlasWidth +
                        static_cast<size_t>(dst_x)) *
                           4u;
    std::copy_n(src_row, row_bytes, dst_row);
  }
  icon_atlas_dirty_ = true;
  entry->icon_slot = slot;
  return slot;
}

bool TaskbarShell::IsExePinned(const std::wstring& exe_lower) const {
  return IsAppPinned(exe_lower, L"");
}

bool TaskbarShell::IsAppPinned(const std::wstring& exe_lower,
                               const std::wstring& aumid_lower) const {
  if (exe_lower.empty() && aumid_lower.empty()) {
    return false;
  }
  for (const auto& pin : pinned_apps_) {
    if (!aumid_lower.empty() && !pin.aumid_lower.empty() &&
        pin.aumid_lower == aumid_lower) {
      return true;
    }
    if (!exe_lower.empty() && !pin.exe_lower.empty() &&
        pin.exe_lower == exe_lower) {
      return true;
    }
  }
  return false;
}

void TaskbarShell::LoadPinnedApps() {
  pinned_apps_.clear();
  const std::wstring path = GetPinnedAppsFilePath();
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                            nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                            nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return;
  }
  LARGE_INTEGER size{};
  if (!GetFileSizeEx(file, &size) || size.QuadPart <= 0 ||
      size.QuadPart > 512 * 1024) {
    CloseHandle(file);
    return;
  }
  std::string content(static_cast<size_t>(size.QuadPart), '\0');
  DWORD read_bytes = 0;
  BOOL ok = ReadFile(file, content.data(), static_cast<DWORD>(content.size()),
                     &read_bytes, nullptr);
  CloseHandle(file);
  if (!ok) {
    return;
  }
  content.resize(read_bytes);

  lg_json::Value root;
  if (!lg_json::Parse(content, &root) || !root.IsArray()) {
    return;
  }

  for (const auto& item : root.AsArray()) {
    if (!item.IsObject()) {
      continue;
    }
    std::string exe_utf8;
    std::string name_utf8;
    std::string aumid_utf8;
    std::string shortcut_utf8;
    item.GetString("exe", &exe_utf8);
    item.GetString("name", &name_utf8);
    item.GetString("aumid", &aumid_utf8);
    item.GetString("shortcutPath", &shortcut_utf8);

    std::wstring exe_w = Utf8ToWide(exe_utf8);
    std::wstring exe_low = ToLowerStr(exe_w);
    std::wstring aumid_w = Utf8ToWide(aumid_utf8);
    std::wstring aumid_low = ToLowerStr(aumid_w);
    std::wstring shortcut_w = Utf8ToWide(shortcut_utf8);

    if (IsPackagedOrHostPinExe(exe_low, aumid_w)) {
      exe_w.clear();
      exe_low.clear();
    }

    const bool has_aumid = !aumid_low.empty();
    const DWORD exe_attrs =
        exe_low.empty() ? INVALID_FILE_ATTRIBUTES
                        : GetFileAttributesW(exe_w.c_str());
    const bool has_valid_exe =
        exe_attrs != INVALID_FILE_ATTRIBUTES &&
        (exe_attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;

    if ((has_aumid || has_valid_exe) && !IsAppPinned(exe_low, aumid_low)) {
      PinnedAppEntry entry{};
      if (has_valid_exe) {
        entry.exe_path = exe_w;
        entry.exe_lower = exe_low;
      }
      entry.aumid = aumid_w;
      entry.aumid_lower = aumid_low;
      entry.shortcut_path = shortcut_w;
      entry.display_name =
          name_utf8.empty()
              ? ResolveFriendlyAppName(entry.exe_path, aumid_w)
              : Utf8ToWide(name_utf8);
      entry.slot_key = -(++next_pinned_slot_key_);
      entry.icon_slot = -1;
      pinned_apps_.push_back(std::move(entry));
    }
  }
}

void TaskbarShell::SavePinnedApps() const {
  lg_json::Value arr = lg_json::Value::Array();
  for (const auto& pin : pinned_apps_) {
    lg_json::Value obj = lg_json::Value::Object();
    obj.Set("exe", lg_json::Value::String(WideToUtf8(pin.exe_path)));
    obj.Set("name", lg_json::Value::String(WideToUtf8(pin.display_name)));
    if (!pin.aumid.empty()) {
      obj.Set("aumid", lg_json::Value::String(WideToUtf8(pin.aumid)));
    }
    if (!pin.shortcut_path.empty()) {
      obj.Set("shortcutPath",
              lg_json::Value::String(WideToUtf8(pin.shortcut_path)));
    }
    arr.PushBack(std::move(obj));
  }
  std::string out = lg_json::Serialize(arr, true) + "\n";

  const std::wstring path = GetPinnedAppsFilePath();
  const std::wstring tmp_path = path + L".tmp";
  HANDLE file = CreateFileW(tmp_path.c_str(), GENERIC_WRITE, 0, nullptr,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return;
  }
  DWORD written = 0;
  BOOL ok = WriteFile(file, out.data(), static_cast<DWORD>(out.size()),
                      &written, nullptr);
  CloseHandle(file);
  if (!ok || written != out.size()) {
    DeleteFileW(tmp_path.c_str());
    return;
  }
  MoveFileExW(tmp_path.c_str(), path.c_str(),
              MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH);
}

bool TaskbarShell::PinApp(int64_t hwnd_val,
                          const std::string& exe_path_utf8,
                          const std::string& fallback_title_utf8,
                          const std::string& aumid_utf8,
                          const std::string& shortcut_path_utf8) {
  std::wstring exe_path;
  std::wstring aumid = Utf8ToWide(aumid_utf8);
  std::wstring shortcut_path = Utf8ToWide(shortcut_path_utf8);
  std::wstring fallback_title = Utf8ToWide(fallback_title_utf8);
  if (hwnd_val != 0) {
    HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
    if (target && IsWindow(target)) {
      exe_path = GetWindowExecutablePath(target);
      if (fallback_title.empty()) {
        fallback_title = GetWindowTitleStr(target);
      }
      if (aumid.empty()) {
        const std::wstring raw_aumid = GetWindowAppUserModelId(target);
        const std::wstring aumid_low_tmp = ToLowerStr(raw_aumid);
        if (!aumid_low_tmp.empty() && !IsLikelyWebAppAumid(aumid_low_tmp)) {
          aumid = raw_aumid;
        }
      }
    }
  }
  if (exe_path.empty() && !exe_path_utf8.empty()) {
    exe_path = Utf8ToWide(exe_path_utf8);
  }
  if (!exe_path.empty()) {
    const DWORD attrs = GetFileAttributesW(exe_path.c_str());
    if (attrs != INVALID_FILE_ATTRIBUTES &&
        (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      exe_path.clear();
    }
  }
  if (IsPackagedOrHostPinExe(ToLowerStr(exe_path), aumid)) {
    exe_path.clear();
  }
  if (exe_path.empty() && aumid.empty() && !shortcut_path.empty()) {
    exe_path = shortcut_path;
  }
  if (exe_path.empty() && aumid.empty()) {
    return false;
  }
  const std::wstring exe_low = ToLowerStr(exe_path);
  const std::wstring aumid_low = ToLowerStr(aumid);
  if (IsAppPinned(exe_low, aumid_low)) {
    return true;
  }

  PinnedAppEntry entry{};
  entry.exe_path = exe_path;
  entry.exe_lower = exe_low;
  entry.aumid = aumid;
  entry.aumid_lower = aumid_low;
  entry.shortcut_path = shortcut_path;
  if (hwnd_val != 0 && !exe_path.empty()) {
    entry.display_name = ResolveFriendlyAppName(exe_path, fallback_title);
  } else {
    std::wstring resolved_name = fallback_title;
    if (hwnd_val != 0 && !aumid.empty()) {
      const std::wstring apps_folder_name =
          ResolveAppsFolderDisplayName(aumid);
      if (!apps_folder_name.empty()) {
        resolved_name = apps_folder_name;
      }
    }
    entry.display_name =
        !resolved_name.empty()
            ? resolved_name
            : ResolveFriendlyAppName(exe_path, aumid);
  }
  entry.slot_key = -(++next_pinned_slot_key_);
  entry.icon_slot = -1;
  pinned_apps_.push_back(std::move(entry));
  EnsurePinnedAppIconSlot(&pinned_apps_.back());
  if (icon_atlas_dirty_) {
    PublishIconAtlas();
    icon_atlas_dirty_ = false;
  }
  SavePinnedApps();
  return true;
}

bool TaskbarShell::UnpinApp(int64_t hwnd_val,
                            const std::string& exe_path_utf8,
                            const std::string& aumid_utf8) {
  std::wstring exe_path;
  std::wstring aumid = Utf8ToWide(aumid_utf8);
  if (!exe_path_utf8.empty()) {
    exe_path = Utf8ToWide(exe_path_utf8);
  }
  if (hwnd_val != 0) {
    HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
    if (target && IsWindow(target)) {
      if (exe_path.empty()) {
        exe_path = GetWindowExecutablePath(target);
      }
      if (aumid.empty()) {
        std::wstring tmp_aumid;
        BuildWindowGroupKey(target, ToLowerStr(exe_path), &tmp_aumid);
        aumid = tmp_aumid;
      }
    }
  }
  if (!aumid.empty() && IsPackagedOrHostPinExe(ToLowerStr(exe_path), aumid)) {
    exe_path.clear();
  }
  if (exe_path.empty() && aumid.empty()) {
    return false;
  }
  const std::wstring exe_low = ToLowerStr(exe_path);
  const std::wstring aumid_low = ToLowerStr(aumid);
  bool removed = false;
  for (auto it = pinned_apps_.begin(); it != pinned_apps_.end();) {
    const bool match_aumid =
        !aumid_low.empty() && !it->aumid_lower.empty() &&
        it->aumid_lower == aumid_low;
    const bool match_exe =
        !exe_low.empty() && !it->exe_lower.empty() &&
        it->exe_lower == exe_low;
    const bool match_shortcut =
        !exe_low.empty() && !it->shortcut_path.empty() &&
        ToLowerStr(it->shortcut_path) == exe_low;
    if (match_aumid || match_exe || match_shortcut) {
      const int slot = it->icon_slot;
      if (slot >= 0 && slot < kIconAtlasMaxSlots &&
          icon_atlas_slot_hwnd_[static_cast<size_t>(slot)] == it->slot_key) {
        icon_atlas_slot_hwnd_[static_cast<size_t>(slot)] = 0;
        ClearIconAtlasSlot(slot);
      }
      it = pinned_apps_.erase(it);
      removed = true;
    } else {
      ++it;
    }
  }
  if (removed) {
    if (icon_atlas_dirty_) {
      PublishIconAtlas();
      icon_atlas_dirty_ = false;
    }
    SavePinnedApps();
  }
  return removed;
}

std::wstring TaskbarShell::StartPinIdentityKey(const PinnedAppEntry& pin) {
  if (!pin.aumid_lower.empty()) return L"a:" + pin.aumid_lower;
  if (!pin.exe_lower.empty()) return L"e:" + pin.exe_lower;
  const std::wstring shortcut_low = ToLowerStr(pin.shortcut_path);
  if (!shortcut_low.empty()) return L"s:" + shortcut_low;
  return {};
}

std::wstring TaskbarShell::StartPinSlotKey(const PinnedAppEntry& pin) {
  const std::wstring id = StartPinIdentityKey(pin);
  return id.empty() ? std::wstring{} : (L"pin:" + id);
}

bool TaskbarShell::PinnedAppMatchesIdentity(const PinnedAppEntry& pin,
                                            const std::wstring& exe_lower,
                                            const std::wstring& aumid_lower) {
  if (!aumid_lower.empty() && !pin.aumid_lower.empty() &&
      pin.aumid_lower == aumid_lower) {
    return true;
  }
  if (!exe_lower.empty() && !pin.exe_lower.empty() &&
      pin.exe_lower == exe_lower) {
    return true;
  }
  return false;
}

bool TaskbarShell::ParseStartPinnedAppJson(const lg_json::Value& value,
                                           PinnedAppEntry* out) {
  if (!out || !value.IsObject()) return false;
  std::string exe_utf8;
  std::string name_utf8;
  std::string aumid_utf8;
  std::string shortcut_utf8;
  if (!value.GetString("exe", &exe_utf8)) {
    value.GetString("targetPath", &exe_utf8);
  }
  value.GetString("name", &name_utf8);
  value.GetString("aumid", &aumid_utf8);
  value.GetString("shortcutPath", &shortcut_utf8);

  PinnedAppEntry entry{};
  entry.exe_path = Utf8ToWide(exe_utf8);
  entry.aumid = Utf8ToWide(aumid_utf8);
  entry.shortcut_path = Utf8ToWide(shortcut_utf8);
  if (IsPackagedOrHostPinExe(ToLowerStr(entry.exe_path), entry.aumid)) {
    entry.exe_path.clear();
  }
  if (entry.exe_path.empty() && entry.aumid.empty() &&
      !entry.shortcut_path.empty()) {
    entry.exe_path = entry.shortcut_path;
  }
  entry.exe_lower = ToLowerStr(entry.exe_path);
  entry.aumid_lower = ToLowerStr(entry.aumid);
  if (entry.exe_lower.empty() && entry.aumid_lower.empty()) {
    return false;
  }
  entry.display_name = TrimWideStartPin(Utf8ToWide(name_utf8));
  if (entry.display_name.empty()) {
    entry.display_name = ResolveFriendlyAppName(entry.exe_path, entry.aumid);
  }
  entry.icon_slot = -1;
  *out = std::move(entry);
  return true;
}

lg_json::Value TaskbarShell::MakeStartPinnedAppJson(
    const PinnedAppEntry& pin) {
  lg_json::Value obj = lg_json::Value::Object();
  obj.Set("exe", lg_json::Value::String(WideToUtf8(pin.exe_path)));
  obj.Set("name", lg_json::Value::String(WideToUtf8(pin.display_name)));
  if (!pin.aumid.empty()) {
    obj.Set("aumid", lg_json::Value::String(WideToUtf8(pin.aumid)));
  }
  if (!pin.shortcut_path.empty()) {
    obj.Set("shortcutPath",
            lg_json::Value::String(WideToUtf8(pin.shortcut_path)));
  }
  return obj;
}

void TaskbarShell::LoadStartPinnedEntries() {
  start_pinned_entries_.clear();
  const std::wstring path = GetStartPinnedFilePath();
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                            nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                            nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    // First run after upgrading: seed the independent Start Menu pin list from
    // the existing taskbar pins so users keep their pinned shortcuts.
    for (const auto& pin : pinned_apps_) {
      StartPinnedEntry entry{};
      entry.is_folder = false;
      entry.app = pin;
      entry.app.icon_slot = -1;
      entry.app.slot_key = 0;
      start_pinned_entries_.push_back(std::move(entry));
    }
    if (!start_pinned_entries_.empty()) {
      SaveStartPinnedEntries();
    }
    return;
  }
  LARGE_INTEGER size{};
  if (!GetFileSizeEx(file, &size) || size.QuadPart <= 0 ||
      size.QuadPart > 1024 * 1024) {
    CloseHandle(file);
    return;
  }
  std::string content(static_cast<size_t>(size.QuadPart), '\0');
  DWORD read_bytes = 0;
  const BOOL ok = ReadFile(file, content.data(),
                           static_cast<DWORD>(content.size()), &read_bytes,
                           nullptr);
  CloseHandle(file);
  if (!ok) return;
  content.resize(read_bytes);
  lg_json::Value root;
  if (!lg_json::Parse(content, &root) || !root.IsArray()) return;

  std::unordered_set<std::wstring> seen_folder_ids;
  for (const lg_json::Value& item : root.AsArray()) {
    if (!item.IsObject()) continue;
    std::string type;
    item.GetString("type", &type);
    if (type == "folder") {
      StartPinnedEntry entry{};
      entry.is_folder = true;
      std::string id_utf8;
      std::string name_utf8;
      item.GetString("id", &id_utf8);
      item.GetString("name", &name_utf8);
      entry.folder_id = TrimWideStartPin(Utf8ToWide(id_utf8));
      while (entry.folder_id.empty() ||
             !seen_folder_ids.insert(entry.folder_id).second) {
        entry.folder_id =
            L"folder-" + std::to_wstring(++next_start_folder_seq_);
      }
      entry.folder_name =
          TruncateWideSafe(TrimWideStartPin(Utf8ToWide(name_utf8)), 24);
      if (entry.folder_name.empty()) entry.folder_name = L"文件夹";
      const lg_json::Value* apps = item.Find("apps");
      if (apps && apps->IsArray()) {
        for (const lg_json::Value& app_val : apps->AsArray()) {
          PinnedAppEntry app{};
          if (!ParseStartPinnedAppJson(app_val, &app)) continue;
          if (IsStartPinned(app.exe_lower, app.aumid_lower)) continue;
          entry.children.push_back(std::move(app));
        }
      }
      if (!entry.children.empty()) {
        start_pinned_entries_.push_back(std::move(entry));
      }
      continue;
    }
    PinnedAppEntry app{};
    if (!ParseStartPinnedAppJson(item, &app)) continue;
    if (IsStartPinned(app.exe_lower, app.aumid_lower)) continue;
    StartPinnedEntry entry{};
    entry.is_folder = false;
    entry.app = std::move(app);
    start_pinned_entries_.push_back(std::move(entry));
  }
}

void TaskbarShell::SaveStartPinnedEntries() const {
  lg_json::Value arr = lg_json::Value::Array();
  for (const auto& entry : start_pinned_entries_) {
    if (entry.is_folder) {
      lg_json::Value obj = lg_json::Value::Object();
      obj.Set("type", lg_json::Value::String("folder"));
      obj.Set("id", lg_json::Value::String(WideToUtf8(entry.folder_id)));
      obj.Set("name", lg_json::Value::String(WideToUtf8(entry.folder_name)));
      lg_json::Value apps = lg_json::Value::Array();
      for (const auto& child : entry.children) {
        apps.PushBack(MakeStartPinnedAppJson(child));
      }
      obj.Set("apps", std::move(apps));
      arr.PushBack(std::move(obj));
    } else {
      lg_json::Value obj = MakeStartPinnedAppJson(entry.app);
      obj.Set("type", lg_json::Value::String("app"));
      arr.PushBack(std::move(obj));
    }
  }
  const std::string out = lg_json::Serialize(arr, true) + "\n";
  const std::wstring path = GetStartPinnedFilePath();
  const std::wstring tmp_path = path + L".tmp";
  HANDLE file = CreateFileW(tmp_path.c_str(), GENERIC_WRITE, 0, nullptr,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;
  DWORD written = 0;
  const BOOL ok = WriteFile(file, out.data(), static_cast<DWORD>(out.size()),
                            &written, nullptr);
  CloseHandle(file);
  if (!ok || written != out.size()) {
    DeleteFileW(tmp_path.c_str());
    return;
  }
  MoveFileExW(tmp_path.c_str(), path.c_str(),
              MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH);
}

bool TaskbarShell::IsStartPinned(const std::wstring& exe_lower,
                                 const std::wstring& aumid_lower) const {
  if (exe_lower.empty() && aumid_lower.empty()) return false;
  for (const auto& entry : start_pinned_entries_) {
    if (!entry.is_folder) {
      if (PinnedAppMatchesIdentity(entry.app, exe_lower, aumid_lower)) {
        return true;
      }
    } else {
      for (const auto& child : entry.children) {
        if (PinnedAppMatchesIdentity(child, exe_lower, aumid_lower)) {
          return true;
        }
      }
    }
  }
  return false;
}

bool TaskbarShell::StartPinApp(const PinnedAppEntry& entry) {
  if (entry.exe_lower.empty() && entry.aumid_lower.empty()) return false;
  if (IsStartPinned(entry.exe_lower, entry.aumid_lower)) return true;
  StartPinnedEntry start_entry{};
  start_entry.is_folder = false;
  start_entry.app = entry;
  start_entry.app.icon_slot = -1;
  start_entry.app.slot_key = 0;
  start_pinned_entries_.push_back(std::move(start_entry));
  SaveStartPinnedEntries();
  return true;
}

bool TaskbarShell::StartUnpinApp(const std::wstring& exe_lower,
                                 const std::wstring& aumid_lower,
                                 const std::wstring& shortcut_lower) {
  auto matches = [&](const PinnedAppEntry& pin) -> bool {
    if (!aumid_lower.empty() && !pin.aumid_lower.empty() &&
        pin.aumid_lower == aumid_lower) {
      return true;
    }
    const std::wstring pin_shortcut_low = ToLowerStr(pin.shortcut_path);
    if (!exe_lower.empty()) {
      if (pin.exe_lower == exe_lower) return true;
      if (!pin_shortcut_low.empty() && pin_shortcut_low == exe_lower) {
        return true;
      }
    }
    if (!shortcut_lower.empty()) {
      if (!pin_shortcut_low.empty() && pin_shortcut_low == shortcut_lower) {
        return true;
      }
      if (!pin.exe_lower.empty() && pin.exe_lower == shortcut_lower) {
        return true;
      }
    }
    return false;
  };

  bool removed = false;
  for (auto it = start_pinned_entries_.begin();
       it != start_pinned_entries_.end();) {
    if (!it->is_folder) {
      if (matches(it->app)) {
        ReleaseStartPinnedIconSlot(it->app);
        it = start_pinned_entries_.erase(it);
        removed = true;
        continue;
      }
      ++it;
    } else {
      for (auto cit = it->children.begin(); cit != it->children.end();) {
        if (matches(*cit)) {
          ReleaseStartPinnedIconSlot(*cit);
          cit = it->children.erase(cit);
          removed = true;
        } else {
          ++cit;
        }
      }
      if (it->children.empty()) {
        it = start_pinned_entries_.erase(it);
        continue;
      }
      ++it;
    }
  }
  if (removed) {
    SaveStartPinnedEntries();
  }
  return removed;
}

bool TaskbarShell::ApplyStartPinnedLayoutJson(const std::string& json) {
  lg_json::Value root;
  if (!lg_json::Parse(json, &root) || !root.IsArray()) return false;

  std::vector<StartPinnedEntry> next_entries;
  std::unordered_set<std::wstring> seen_ids;
  std::unordered_set<std::wstring> seen_folder_ids;
  auto accept_app = [&](PinnedAppEntry* app) -> bool {
    const std::wstring id_key = StartPinIdentityKey(*app);
    if (id_key.empty() || !seen_ids.insert(id_key).second) return false;
    return true;
  };

  for (const lg_json::Value& item : root.AsArray()) {
    if (!item.IsObject()) continue;
    std::string type;
    item.GetString("type", &type);
    if (type == "folder") {
      StartPinnedEntry entry{};
      entry.is_folder = true;
      std::string id_utf8;
      std::string name_utf8;
      item.GetString("id", &id_utf8);
      item.GetString("name", &name_utf8);
      entry.folder_id = TrimWideStartPin(Utf8ToWide(id_utf8));
      while (entry.folder_id.empty() ||
             !seen_folder_ids.insert(entry.folder_id).second) {
        entry.folder_id =
            L"folder-" + std::to_wstring(GetTickCount64()) + L"-" +
            std::to_wstring(++next_start_folder_seq_);
      }
      entry.folder_name =
          TruncateWideSafe(TrimWideStartPin(Utf8ToWide(name_utf8)), 24);
      if (entry.folder_name.empty()) entry.folder_name = L"文件夹";
      const lg_json::Value* apps = item.Find("apps");
      if (apps && apps->IsArray()) {
        for (const lg_json::Value& app_val : apps->AsArray()) {
          PinnedAppEntry app{};
          if (!ParseStartPinnedAppJson(app_val, &app)) continue;
          if (!accept_app(&app)) continue;
          entry.children.push_back(std::move(app));
        }
      }
      if (!entry.children.empty()) {
        next_entries.push_back(std::move(entry));
      }
      continue;
    }
    PinnedAppEntry app{};
    if (!ParseStartPinnedAppJson(item, &app)) continue;
    if (!accept_app(&app)) continue;
    StartPinnedEntry entry{};
    entry.is_folder = false;
    entry.app = std::move(app);
    next_entries.push_back(std::move(entry));
  }

  // Reclaim icon slots of removed apps.
  std::unordered_set<std::wstring> alive_slot_keys;
  auto collect_keys = [&alive_slot_keys](const PinnedAppEntry& pin) {
    const std::wstring slot_key = StartPinSlotKey(pin);
    if (!slot_key.empty()) alive_slot_keys.insert(slot_key);
  };
  for (const auto& entry : next_entries) {
    if (entry.is_folder) {
      for (const auto& child : entry.children) collect_keys(child);
    } else {
      collect_keys(entry.app);
    }
  }
  for (auto it = start_pin_icon_slots_.begin();
       it != start_pin_icon_slots_.end();) {
    if (alive_slot_keys.find(it->first) == alive_slot_keys.end()) {
      const int slot = it->second;
      if (slot >= 0 && slot < kStartMenuAtlasMaxSlots &&
          start_menu_atlas_slot_key_[static_cast<size_t>(slot)] == it->first) {
        start_menu_atlas_slot_key_[static_cast<size_t>(slot)].clear();
        ClearStartMenuAtlasSlot(slot);
      }
      it = start_pin_icon_slots_.erase(it);
    } else {
      ++it;
    }
  }

  start_pinned_entries_ = std::move(next_entries);
  SaveStartPinnedEntries();
  return true;
}

void TaskbarShell::ReleaseStartPinnedIconSlot(const PinnedAppEntry& entry) {
  const std::wstring slot_key = StartPinSlotKey(entry);
  if (slot_key.empty()) return;
  auto it = start_pin_icon_slots_.find(slot_key);
  if (it == start_pin_icon_slots_.end()) return;
  const int slot = it->second;
  if (slot >= 0 && slot < kStartMenuAtlasMaxSlots &&
      start_menu_atlas_slot_key_[static_cast<size_t>(slot)] == slot_key) {
    start_menu_atlas_slot_key_[static_cast<size_t>(slot)].clear();
    ClearStartMenuAtlasSlot(slot);
  }
  start_pin_icon_slots_.erase(it);
}

int TaskbarShell::EnsureStartPinnedIconSlot(const PinnedAppEntry& entry) {
  if (start_menu_atlas_texture_id_ < 0 ||
      start_menu_atlas_pixels_.empty()) {
    return -1;
  }
  const std::wstring slot_key = StartPinSlotKey(entry);
  if (slot_key.empty()) return -1;
  auto existing = start_pin_icon_slots_.find(slot_key);
  if (existing != start_pin_icon_slots_.end()) {
    const int slot = existing->second;
    if (slot >= 0 && slot < kStartMenuAtlasMaxSlots &&
        start_menu_atlas_slot_key_[static_cast<size_t>(slot)] == slot_key) {
      return slot;
    }
  }
  std::vector<uint8_t> cell_rgba;
  const bool rasterized =
      wic_factory_ &&
      shell_panels::ExtractPinnedIconPrgba(
          entry.exe_path, entry.aumid, entry.shortcut_path, kIconInnerSize,
          wic_factory_.Get(), &cell_rgba);
  const size_t expected_bytes =
      static_cast<size_t>(kIconInnerSize) * kIconInnerSize * 4u;
  if (!rasterized || cell_rgba.size() != expected_bytes) return -1;
  const int slot = AllocateStartMenuAtlasSlot(slot_key);
  if (slot < 0) return -1;
  WriteStartMenuAtlasCell(slot, cell_rgba);
  start_pin_icon_slots_[slot_key] = slot;
  return slot;
}

flutter::EncodableMap TaskbarShell::BuildStartPinnedAppMap(
    PinnedAppEntry* entry) {
  flutter::EncodableMap m;
  if (!entry) return m;
  const std::wstring canonical_id =
      !entry->aumid.empty()
          ? entry->aumid
          : (!entry->shortcut_path.empty() ? entry->shortcut_path
                                           : entry->exe_path);
  const int slot = EnsureStartPinnedIconSlot(*entry);
  const bool use_aumid_launch =
      !entry->aumid.empty() &&
      (entry->aumid.find(L'!') != std::wstring::npos ||
       entry->exe_path.empty());
  m[flutter::EncodableValue("id")] =
      flutter::EncodableValue(WideToUtf8(canonical_id));
  m[flutter::EncodableValue("name")] =
      flutter::EncodableValue(WideToUtf8(entry->display_name));
  m[flutter::EncodableValue("aumid")] =
      flutter::EncodableValue(WideToUtf8(entry->aumid));
  m[flutter::EncodableValue("shortcutPath")] =
      flutter::EncodableValue(WideToUtf8(entry->shortcut_path));
  m[flutter::EncodableValue("targetPath")] =
      flutter::EncodableValue(WideToUtf8(entry->exe_path));
  m[flutter::EncodableValue("launchType")] =
      flutter::EncodableValue(use_aumid_launch ? "uwp" : "win32");
  m[flutter::EncodableValue("iconSlot")] = flutter::EncodableValue(slot);
  return m;
}

flutter::EncodableList TaskbarShell::BuildStartPinnedLayoutList() {
  flutter::EncodableList layout;
  for (auto& entry : start_pinned_entries_) {
    if (entry.is_folder) {
      flutter::EncodableMap folder;
      folder[flutter::EncodableValue("type")] =
          flutter::EncodableValue("folder");
      folder[flutter::EncodableValue("id")] =
          flutter::EncodableValue(WideToUtf8(entry.folder_id));
      folder[flutter::EncodableValue("name")] =
          flutter::EncodableValue(WideToUtf8(entry.folder_name));
      flutter::EncodableList children;
      for (auto& child : entry.children) {
        children.push_back(
            flutter::EncodableValue(BuildStartPinnedAppMap(&child)));
      }
      folder[flutter::EncodableValue("apps")] =
          flutter::EncodableValue(std::move(children));
      layout.push_back(flutter::EncodableValue(std::move(folder)));
    } else {
      flutter::EncodableMap app = BuildStartPinnedAppMap(&entry.app);
      app[flutter::EncodableValue("type")] =
          flutter::EncodableValue("app");
      layout.push_back(flutter::EncodableValue(std::move(app)));
    }
  }
  if (start_menu_atlas_dirty_) {
    PublishStartMenuAtlas();
    start_menu_atlas_dirty_ = false;
  }
  return layout;
}

void TaskbarShell::PushStartMenuPayload() {
  if (!channel_ || shutting_down_.load(std::memory_order_acquire)) return;
  channel_->InvokeMethod(
      "onStartMenuUpdated",
      std::make_unique<flutter::EncodableValue>(BuildStartMenuPayload()));
}

bool TaskbarShell::ActivateAppByAumid(const std::wstring& aumid) {
  if (aumid.empty()) {
    return false;
  }
  AllowSetForegroundWindow(ASFW_ANY);

  // When running as standard user (Medium IL), IApplicationActivationManager
  // on the UI STA thread activates UWP/MSIX/shell apps directly and reliably.
  if (!process_elevation::IsCurrentProcessElevated()) {
    Microsoft::WRL::ComPtr<IApplicationActivationManager> aam;
    if (SUCCEEDED(CoCreateInstance(CLSID_ApplicationActivationManager, nullptr,
                                   CLSCTX_LOCAL_SERVER, IID_PPV_ARGS(&aam))) &&
        aam) {
      DWORD pid = 0;
      if (SUCCEEDED(aam->ActivateApplication(aumid.c_str(), nullptr, AO_NONE,
                                             &pid))) {
        return true;
      }
    }
  }

  // Elevated (High IL) or fallback: launch via full <WindowsDir>\explorer.exe
  // path so LaunchViaExplorerToken's GetFileAttributesW check never fails.
  const std::wstring explorer_exe = GetFullExplorerExePath();
  const std::wstring args = L"\"shell:AppsFolder\\" + aumid + L"\"";
  return process_elevation::LaunchUnelevated(explorer_exe, args);
}

void TaskbarShell::LaunchStartApp(const std::string& aumid_utf8,
                                  const std::string& shortcut_path_utf8,
                                  const std::string& target_path_utf8,
                                  const std::string& launch_type) {
  const std::wstring aumid = Utf8ToWide(aumid_utf8);
  const bool prefer_aumid =
      launch_type == "uwp" || launch_type == "msix" || launch_type == "shell" ||
      (shortcut_path_utf8.empty() && target_path_utf8.empty());

  if (prefer_aumid && !aumid.empty()) {
    if (ActivateAppByAumid(aumid)) {
      return;
    }
  }
  if (!shortcut_path_utf8.empty()) {
    LaunchAppPath(shortcut_path_utf8);
    return;
  }
  if (!target_path_utf8.empty()) {
    LaunchAppPath(target_path_utf8);
    return;
  }
  if (!aumid.empty()) {
    ActivateAppByAumid(aumid);
  }
}

void TaskbarShell::LaunchAppPath(const std::string& exe_path_utf8) {
  if (exe_path_utf8.empty()) {
    return;
  }
  const std::wstring launch_path = Utf8ToWide(exe_path_utf8);
  if (launch_path.empty()) {
    return;
  }

  // Handle shell:AppsFolder\<aumid> or pinned AUMID targets cleanly.
  const std::wstring launch_lower = ToLowerStr(launch_path);
  constexpr wchar_t kShellAppsPrefix[] = L"shell:appsfolder\\";
  if (launch_lower.rfind(kShellAppsPrefix, 0) == 0) {
    ActivateAppByAumid(launch_path.substr(wcslen(kShellAppsPrefix)));
    return;
  }
  if (GetFileAttributesW(launch_path.c_str()) == INVALID_FILE_ATTRIBUTES) {
    for (const auto& pin : pinned_apps_) {
      if (!pin.aumid_lower.empty() && pin.aumid_lower == launch_lower) {
        ActivateAppByAumid(pin.aumid);
        return;
      }
    }
  }

  const ShortcutLinkInfo lnk_info = ResolveShortcutInfo(launch_path);
  const std::wstring exe_lower = ToLowerStr(
      lnk_info.target_path.empty() ? launch_path : lnk_info.target_path);
  const bool skip_window_wakeup =
      !lnk_info.arguments.empty() || IsMultiInstanceHostExe(exe_lower);

  auto try_wake_window = [this, &exe_lower](HWND candidate) -> bool {
    if (!candidate || !IsWindow(candidate)) {
      return false;
    }
    ForceBringWindowToForeground(candidate, self_hwnd_);
    if (IsWindowVisible(candidate)) {
      last_foreground_hwnd_ = candidate;
      if (!exe_lower.empty()) {
        last_known_app_hwnds_[exe_lower] = candidate;
      }
      if (channel_) {
        channel_->InvokeMethod("onWindowsChanged", nullptr);
      }
      return true;
    }
    return false;
  };

  // Tier 0 / Tier 1: Wake existing or tray-hidden window ONLY when the target
  // is not a parameterized shortcut or multi-instance host (cmd/powershell/mmc/etc.).
  if (!skip_window_wakeup && !exe_lower.empty()) {
    auto it = last_known_app_hwnds_.find(exe_lower);
    if (it != last_known_app_hwnds_.end()) {
      HWND cached = it->second;
      if (cached && IsWindow(cached) &&
          ToLowerStr(GetWindowExecutablePath(cached)) == exe_lower) {
        if (try_wake_window(cached)) {
          return;
        }
      } else {
        last_known_app_hwnds_.erase(it);
      }
    }

    HWND found = FindTrayHiddenOrExistingMainWindow(exe_lower, self_hwnd_);
    if (found && try_wake_window(found)) {
      return;
    }
  }

  // Tier 2: Launch the shortcut (.lnk) or executable directly so shortcut
  // arguments and working directory are always respected.
  AllowSetForegroundWindow(ASFW_ANY);
  const std::wstring working_dir = ExtractParentDir(launch_path);
  process_elevation::LaunchUnelevated(launch_path, L"", working_dir);
}

void TaskbarShell::StartPanelWorker() {
  StopPanelWorker();
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    panel_worker_stop_ = false;
    pending_cc_refresh_ = false;
    pending_disconnect_wifi_ = false;
    pending_audio_device_id_.clear();
    panel_shutdown_flag_ = std::make_shared<std::atomic<bool>>(false);
  }
  panel_thread_ = std::thread(&TaskbarShell::PanelWorkerLoop, this);
}

void TaskbarShell::StopPanelWorker() {
  std::shared_ptr<std::atomic<bool>> flag;
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    panel_worker_stop_ = true;
    flag = panel_shutdown_flag_;
  }
  if (flag) {
    flag->store(true, std::memory_order_release);
  }
  panel_cv_.notify_all();
  if (panel_thread_.joinable()) {
    panel_thread_.join();
  }
}

void TaskbarShell::StartStartMenuWorker() {
  StopStartMenuWorker();
  {
    std::lock_guard<std::mutex> lock(start_menu_mutex_);
    start_menu_worker_stop_ = false;
    pending_start_scan_ = false;
    pending_start_force_refresh_ = false;
    has_staged_start_scan_ = false;
  }
  start_menu_scanning_.store(false, std::memory_order_release);
  start_menu_thread_ = std::thread(&TaskbarShell::StartMenuWorkerLoop, this);
}

void TaskbarShell::StopStartMenuWorker() {
  {
    std::lock_guard<std::mutex> lock(start_menu_mutex_);
    start_menu_worker_stop_ = true;
  }
  start_menu_cv_.notify_all();
  if (start_menu_thread_.joinable()) {
    start_menu_thread_.join();
  }
  start_menu_scanning_.store(false, std::memory_order_release);
}

void TaskbarShell::RegisterStartMenuWatchers() {
  UnregisterStartMenuWatchers();
  if (!self_hwnd_) {
    return;
  }
  PIDLIST_ABSOLUTE pidl_user = nullptr;
  PIDLIST_ABSOLUTE pidl_common = nullptr;
  SHGetKnownFolderIDList(FOLDERID_Programs, 0, nullptr, &pidl_user);
  SHGetKnownFolderIDList(FOLDERID_CommonPrograms, 0, nullptr, &pidl_common);

  SHChangeNotifyEntry entries[2]{};
  int count = 0;
  if (pidl_user) {
    entries[count].pidl = pidl_user;
    entries[count].fRecursive = TRUE;
    ++count;
  }
  if (pidl_common) {
    entries[count].pidl = pidl_common;
    entries[count].fRecursive = TRUE;
    ++count;
  }
  if (count > 0) {
    const LONG events = SHCNE_CREATE | SHCNE_DELETE | SHCNE_RENAMEITEM |
                        SHCNE_UPDATEDIR | SHCNE_MKDIR | SHCNE_RMDIR |
                        SHCNE_RENAMEFOLDER | SHCNE_ASSOCCHANGED;
    sh_notify_id_ = SHChangeNotifyRegister(
        self_hwnd_,
        SHCNRF_ShellLevel | SHCNRF_InterruptLevel | SHCNRF_NewDelivery, events,
        kWmShellNotify, count, entries);
  }
  if (pidl_user) {
    CoTaskMemFree(pidl_user);
  }
  if (pidl_common) {
    CoTaskMemFree(pidl_common);
  }
}

void TaskbarShell::UnregisterStartMenuWatchers() {
  if (sh_notify_id_ != 0) {
    SHChangeNotifyDeregister(sh_notify_id_);
    sh_notify_id_ = 0;
  }
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kStartMenuRescanTimerId);
  }
}

void TaskbarShell::ScheduleDebouncedStartMenuRescan() {
  if (!self_hwnd_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  SetTimer(self_hwnd_, kStartMenuRescanTimerId, 1500, nullptr);
}

void TaskbarShell::OnShellChangeNotifyMessage(WPARAM wparam, LPARAM lparam) {
  PIDLIST_ABSOLUTE* pidls = nullptr;
  LONG event = 0;
  HANDLE lock = SHChangeNotification_Lock(reinterpret_cast<HANDLE>(wparam),
                                          static_cast<DWORD>(lparam), &pidls,
                                          &event);
  if (lock) {
    SHChangeNotification_Unlock(lock);
  }
  ScheduleDebouncedStartMenuRescan();
}

void TaskbarShell::OnPackageCatalogChangedMessage() {
  ScheduleDebouncedStartMenuRescan();
}

void TaskbarShell::OnStartMenuRescanTimer() {
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kStartMenuRescanTimerId);
  }
  if (!shutting_down_.load(std::memory_order_acquire)) {
    QueueStartMenuScan(false);
  }
}

void TaskbarShell::QueueControlCenterRefresh() {
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    pending_cc_refresh_ = true;
  }
  panel_cv_.notify_one();
}

void TaskbarShell::QueueStartMenuScan(bool force_refresh) {
  {
    std::lock_guard<std::mutex> lock(start_menu_mutex_);
    pending_start_scan_ = true;
    if (force_refresh) {
      pending_start_force_refresh_ = true;
    }
  }
  start_menu_scanning_.store(true, std::memory_order_release);
  start_menu_cv_.notify_one();
}

void TaskbarShell::QueueSetAudioDevice(const std::string& id) {
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    pending_audio_device_id_ = id;
    pending_cc_refresh_ = true;
  }
  panel_cv_.notify_one();
}

void TaskbarShell::QueueDisconnectWifi() {
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    pending_disconnect_wifi_ = true;
    pending_cc_refresh_ = true;
  }
  panel_cv_.notify_one();
}

void TaskbarShell::QueueSetWifiEnabled(bool enabled) {
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    has_pending_wifi_toggle_ = true;
    pending_wifi_enabled_ = enabled;
    pending_cc_refresh_ = true;
  }
  panel_cv_.notify_one();
}

void TaskbarShell::QueueSetBluetoothEnabled(bool enabled) {
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    has_pending_bt_toggle_ = true;
    pending_bt_enabled_ = enabled;
    pending_cc_refresh_ = true;
  }
  panel_cv_.notify_one();
}

void TaskbarShell::QueueSetClashMode(const std::string& mode) {
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    pending_clash_mode_ = mode;
    pending_cc_refresh_ = true;
  }
  panel_cv_.notify_one();
}

void TaskbarShell::SetUseLiquidTray(bool enabled) {
  use_liquid_tray_ = enabled;
  if (!self_hwnd_) {
    return;
  }
  if (enabled) {
    if (!tray_proxy_.IsRunning()) {
      tray_proxy_.Start(self_hwnd_, kWmTrayIconsUpdated);
      if ((bar_screen_rect_.right - bar_screen_rect_.left) > 0 &&
          (bar_screen_rect_.bottom - bar_screen_rect_.top) > 0) {
        tray_proxy_.SyncBounds(bar_screen_rect_);
      }
    }
  } else {
    if (tray_proxy_.IsRunning()) {
      tray_proxy_.Stop();
      tray_icon_slots_.clear();
    }
  }
}

int TaskbarShell::EnsureTrayIconSlot(const TrayIconEntry& item) {
  if (icon_atlas_texture_id_ < 0 || icon_atlas_pixels_.empty()) {
    return -1;
  }
  auto existing = tray_icon_slots_.find(item.id);
  if (existing != tray_icon_slots_.end() &&
      existing->second.second == item.icon_generation &&
      existing->second.first >= 0) {
    return existing->second.first;
  }

  HICON icon_to_use = item.hicon;
  HICON temp_fallback = nullptr;
  if (!icon_to_use && item.owner_hwnd && IsWindow(item.owner_hwnd)) {
    auto query_win_icon = [](HWND hwnd, WPARAM kind) -> HICON {
      DWORD_PTR res = 0;
      if (SendMessageTimeoutW(hwnd, WM_GETICON, kind, 0,
                              SMTO_ABORTIFHUNG | SMTO_BLOCK, 100, &res) &&
          res != 0) {
        return reinterpret_cast<HICON>(res);
      }
      return nullptr;
    };
    icon_to_use = query_win_icon(item.owner_hwnd, ICON_SMALL2);
    if (!icon_to_use) {
      icon_to_use = query_win_icon(item.owner_hwnd, ICON_SMALL);
    }
    if (!icon_to_use) {
      icon_to_use = query_win_icon(item.owner_hwnd, ICON_BIG);
    }
    if (!icon_to_use) {
      icon_to_use = reinterpret_cast<HICON>(
          GetClassLongPtrW(item.owner_hwnd, GCLP_HICONSM));
    }
    if (!icon_to_use) {
      icon_to_use = reinterpret_cast<HICON>(
          GetClassLongPtrW(item.owner_hwnd, GCLP_HICON));
    }
  }
  if (!icon_to_use && !item.exe_path.empty()) {
    SHFILEINFOW sfi{};
    if (SHGetFileInfoW(item.exe_path.c_str(), 0, &sfi, sizeof(sfi),
                       SHGFI_ICON | SHGFI_LARGEICON) &&
        sfi.hIcon) {
      temp_fallback = sfi.hIcon;
      icon_to_use = temp_fallback;
    }
  }
  if (!icon_to_use) {
    return -1;
  }

  std::vector<uint8_t> cell_rgba;
  const bool rasterized =
      RasterizeHiconToPrgba(icon_to_use, kIconInnerSize, &cell_rgba);
  if (temp_fallback) {
    DestroyIcon(temp_fallback);
  }
  if (!rasterized ||
      cell_rgba.size() !=
          static_cast<size_t>(kIconInnerSize) * kIconInnerSize * 4u) {
    return -1;
  }

  const bool reused_slot =
      (existing != tray_icon_slots_.end() && existing->second.first >= 0);
  int slot = -1;
  if (reused_slot) {
    slot = existing->second.first;
  } else {
    const int64_t slot_key = -(++next_tray_slot_key_);
    slot = AllocateIconAtlasSlot(slot_key);
  }
  if (slot < 0) {
    return -1;
  }

  WriteIconAtlasCellIfChanged(slot, cell_rgba, !reused_slot);
  tray_icon_slots_[item.id] = {slot, item.icon_generation};
  return slot;
}

flutter::EncodableList TaskbarShell::QueryTrayIconsList() {
  flutter::EncodableList list;
  const auto items = tray_proxy_.GetSnapshot();
  std::unordered_set<int64_t> alive_ids;
  alive_ids.reserve(items.size());

  for (const auto& item : items) {
    alive_ids.insert(item.id);
    const int slot = EnsureTrayIconSlot(item);
    flutter::EncodableMap m;
    m[flutter::EncodableValue("id")] = flutter::EncodableValue(item.id);
    m[flutter::EncodableValue("hwnd")] = flutter::EncodableValue(
        static_cast<int64_t>(reinterpret_cast<intptr_t>(item.owner_hwnd)));
    m[flutter::EncodableValue("uid")] =
        flutter::EncodableValue(static_cast<int64_t>(item.uid));
    m[flutter::EncodableValue("tooltip")] =
        flutter::EncodableValue(WideToUtf8(item.tooltip));
    m[flutter::EncodableValue("exePath")] =
        flutter::EncodableValue(WideToUtf8(item.exe_path));
    m[flutter::EncodableValue("iconSlot")] = flutter::EncodableValue(slot);
    list.push_back(flutter::EncodableValue(std::move(m)));
  }

  for (auto it = tray_icon_slots_.begin(); it != tray_icon_slots_.end();) {
    if (alive_ids.find(it->first) == alive_ids.end()) {
      const int slot = it->second.first;
      if (slot >= 0 && slot < kIconAtlasMaxSlots) {
        icon_atlas_slot_hwnd_[static_cast<size_t>(slot)] = 0;
        ClearIconAtlasSlot(slot);
      }
      it = tray_icon_slots_.erase(it);
    } else {
      ++it;
    }
  }

  if (icon_atlas_dirty_) {
    PublishIconAtlas();
    icon_atlas_dirty_ = false;
  }
  return list;
}

void TaskbarShell::OnTrayIconsUpdatedMessage() {
  if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
    channel_->InvokeMethod(
        "onTrayIconsUpdated",
        std::make_unique<flutter::EncodableValue>(QueryTrayIconsList()));
  }
}

void TaskbarShell::PanelWorkerLoop() {
  const HRESULT ro_hr = RoInitialize(RO_INIT_MULTITHREADED);
  const bool ro_init = SUCCEEDED(ro_hr);
  bool com_init = false;
  if (!ro_init && ro_hr != RPC_E_CHANGED_MODE) {
    com_init = SUCCEEDED(CoInitializeEx(nullptr, COINIT_MULTITHREADED));
  }

  // Subscribe to WinRT PackageCatalog change events on this MTA worker so
  // Microsoft Store / MSIX installs, updates, and uninstalls trigger live
  // Start Menu refreshes automatically.
  using namespace ABI::Windows::ApplicationModel;
  using namespace ABI::Windows::Foundation;
  Microsoft::WRL::ComPtr<IPackageCatalog> pkg_catalog;
  EventRegistrationToken tok_installing{};
  EventRegistrationToken tok_uninstalling{};
  EventRegistrationToken tok_updating{};
  bool has_tok_installing = false;
  bool has_tok_uninstalling = false;
  bool has_tok_updating = false;

  std::shared_ptr<std::atomic<bool>> shut_flag;
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    if (!panel_shutdown_flag_) {
      panel_shutdown_flag_ = std::make_shared<std::atomic<bool>>(false);
    }
    shut_flag = panel_shutdown_flag_;
  }

  if (ro_init || ro_hr == RPC_E_CHANGED_MODE) {
    Microsoft::WRL::ComPtr<IPackageCatalogStatics> cat_statics;
    Microsoft::WRL::Wrappers::HStringReference cat_cls(
        RuntimeClass_Windows_ApplicationModel_PackageCatalog);
    if (SUCCEEDED(RoGetActivationFactory(cat_cls.Get(),
                                         IID_PPV_ARGS(&cat_statics))) &&
        cat_statics &&
        SUCCEEDED(cat_statics->OpenForCurrentUser(&pkg_catalog)) &&
        pkg_catalog) {
      HWND notify_hwnd = self_hwnd_;

      using InstallingHandler =
          ITypedEventHandler<PackageCatalog*, PackageInstallingEventArgs*>;
      auto on_installing = Microsoft::WRL::Callback<InstallingHandler>(
          [notify_hwnd, shut_flag](IPackageCatalog*,
                                   IPackageInstallingEventArgs* args) -> HRESULT {
            boolean done = FALSE;
            if (args && SUCCEEDED(args->get_IsComplete(&done)) && done &&
                notify_hwnd && !shut_flag->load(std::memory_order_acquire)) {
              PostMessageW(notify_hwnd, kWmPackageCatalogChanged, 0, 0);
            }
            return S_OK;
          });
      if (SUCCEEDED(pkg_catalog->add_PackageInstalling(on_installing.Get(),
                                                       &tok_installing))) {
        has_tok_installing = true;
      }

      using UninstallingHandler =
          ITypedEventHandler<PackageCatalog*, PackageUninstallingEventArgs*>;
      auto on_uninstalling = Microsoft::WRL::Callback<UninstallingHandler>(
          [notify_hwnd, shut_flag](
              IPackageCatalog*,
              IPackageUninstallingEventArgs* args) -> HRESULT {
            boolean done = FALSE;
            if (args && SUCCEEDED(args->get_IsComplete(&done)) && done &&
                notify_hwnd && !shut_flag->load(std::memory_order_acquire)) {
              PostMessageW(notify_hwnd, kWmPackageCatalogChanged, 0, 0);
            }
            return S_OK;
          });
      if (SUCCEEDED(pkg_catalog->add_PackageUninstalling(
              on_uninstalling.Get(), &tok_uninstalling))) {
        has_tok_uninstalling = true;
      }

      using UpdatingHandler =
          ITypedEventHandler<PackageCatalog*, PackageUpdatingEventArgs*>;
      auto on_updating = Microsoft::WRL::Callback<UpdatingHandler>(
          [notify_hwnd, shut_flag](IPackageCatalog*,
                                   IPackageUpdatingEventArgs* args) -> HRESULT {
            boolean done = FALSE;
            if (args && SUCCEEDED(args->get_IsComplete(&done)) && done &&
                notify_hwnd && !shut_flag->load(std::memory_order_acquire)) {
              PostMessageW(notify_hwnd, kWmPackageCatalogChanged, 0, 0);
            }
            return S_OK;
          });
      if (SUCCEEDED(pkg_catalog->add_PackageUpdating(on_updating.Get(),
                                                     &tok_updating))) {
        has_tok_updating = true;
      }
    }
  }

  while (true) {
    bool do_cc = false;
    bool do_disconnect_wifi = false;
    bool do_wifi_toggle = false;
    bool wifi_target = true;
    bool do_bt_toggle = false;
    bool bt_target = false;
    std::string clash_mode_target;
    shell_panels::ClashHotkeyConfig clash_hotkeys{};
    std::string audio_id;
    {
      std::unique_lock<std::mutex> lock(panel_mutex_);
      panel_cv_.wait(lock, [this]() {
        return panel_worker_stop_ ||
               shutting_down_.load(std::memory_order_acquire) ||
               pending_cc_refresh_ || pending_disconnect_wifi_ ||
               has_pending_wifi_toggle_ || has_pending_bt_toggle_ ||
               !pending_clash_mode_.empty() || !pending_audio_device_id_.empty();
      });
      if (panel_worker_stop_ ||
          shutting_down_.load(std::memory_order_acquire)) {
        break;
      }
      do_cc = pending_cc_refresh_;
      pending_cc_refresh_ = false;
      do_disconnect_wifi = pending_disconnect_wifi_;
      pending_disconnect_wifi_ = false;
      do_wifi_toggle = has_pending_wifi_toggle_;
      wifi_target = pending_wifi_enabled_;
      has_pending_wifi_toggle_ = false;
      do_bt_toggle = has_pending_bt_toggle_;
      bt_target = pending_bt_enabled_;
      has_pending_bt_toggle_ = false;
      clash_mode_target = std::move(pending_clash_mode_);
      pending_clash_mode_.clear();
      clash_hotkeys = clash_hotkey_cfg_;
      audio_id = std::move(pending_audio_device_id_);
      pending_audio_device_id_.clear();
    }

    if (!audio_id.empty()) {
      shell_panels::SetDefaultAudioOutputDevice(Utf8ToWide(audio_id));
      do_cc = true;
    }

    if (do_disconnect_wifi) {
      shell_panels::DisconnectActiveWifi();
      do_cc = true;
    }

    if (do_wifi_toggle) {
      shell_panels::SetWifiRadioEnabled(wifi_target);
      Sleep(250);
      do_cc = true;
    }

    if (do_bt_toggle) {
      shell_panels::SetBluetoothRadioEnabled(bt_target);
      Sleep(250);
      do_cc = true;
    }

    if (!clash_mode_target.empty()) {
      shell_panels::SetClashProxyMode(clash_hotkeys, clash_mode_target);
      do_cc = true;
    }

    if (do_cc && !shutting_down_.load(std::memory_order_acquire)) {
      auto snap = shell_panels::QueryControlCenterSnapshot(clash_hotkeys);
      {
        std::lock_guard<std::mutex> lock(panel_mutex_);
        cached_cc_snapshot_ = std::move(snap);
      }
      if (self_hwnd_ && !shutting_down_.load(std::memory_order_acquire)) {
        PostMessageW(self_hwnd_, kWmControlCenterUpdated, 0, 0);
      }
    }
  }

  if (shut_flag) {
    shut_flag->store(true, std::memory_order_release);
  }
  if (pkg_catalog) {
    if (has_tok_installing) {
      pkg_catalog->remove_PackageInstalling(tok_installing);
    }
    if (has_tok_uninstalling) {
      pkg_catalog->remove_PackageUninstalling(tok_uninstalling);
    }
    if (has_tok_updating) {
      pkg_catalog->remove_PackageUpdating(tok_updating);
    }
    pkg_catalog.Reset();
  }

  if (ro_init) {
    RoUninitialize();
  } else if (com_init) {
    CoUninitialize();
  }
}

void TaskbarShell::StartMenuWorkerLoop() {
  // Dedicated STA thread (RO_INIT_SINGLETHREADED initializes both STA COM for
  // Shell FOLDERID_AppsFolder + IShellItemImageFactory AND WinRT for
  // CharacterGroupings Pinyin collation).
  const HRESULT ro_hr = RoInitialize(RO_INIT_SINGLETHREADED);
  const bool ro_init = SUCCEEDED(ro_hr);
  bool com_init = false;
  if (!ro_init && ro_hr != RPC_E_CHANGED_MODE) {
    com_init = SUCCEEDED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED));
  }

  shell_panels::StartMenuIconCache icon_cache;

  while (true) {
    bool force_refresh = false;
    {
      std::unique_lock<std::mutex> lock(start_menu_mutex_);
      start_menu_cv_.wait(lock, [this]() {
        return start_menu_worker_stop_ ||
               shutting_down_.load(std::memory_order_acquire) ||
               pending_start_scan_;
      });
      if (start_menu_worker_stop_ ||
          shutting_down_.load(std::memory_order_acquire)) {
        break;
      }
      pending_start_scan_ = false;
      force_refresh = pending_start_force_refresh_;
      pending_start_force_refresh_ = false;
    }

    start_menu_scanning_.store(true, std::memory_order_release);
    if (shutting_down_.load(std::memory_order_acquire)) {
      break;
    }

    auto scan = shell_panels::EnumerateStartMenuAppsOnSta(
        kIconInnerSize, force_refresh, &icon_cache);

    bool more_pending = false;
    {
      std::lock_guard<std::mutex> lock(start_menu_mutex_);
      staged_start_scan_ = std::move(scan);
      has_staged_start_scan_ = true;
      more_pending = pending_start_scan_;
    }
    if (!more_pending) {
      start_menu_scanning_.store(false, std::memory_order_release);
    }
    if (self_hwnd_ && !shutting_down_.load(std::memory_order_acquire)) {
      PostMessageW(self_hwnd_, kWmStartAppsUpdated, 0, 0);
    }
  }

  start_menu_scanning_.store(false, std::memory_order_release);
  if (ro_init) {
    RoUninitialize();
  } else if (com_init) {
    CoUninitialize();
  }
}

void TaskbarShell::OnControlCenterUpdatedMessage() {
  if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
    channel_->InvokeMethod(
        "onControlCenterUpdated",
        std::make_unique<flutter::EncodableValue>(QueryControlCenterState()));
  }
}

void TaskbarShell::OnSearchResultsUpdatedMessage() {
  EverythingSearchResult res{};
  {
    std::lock_guard<std::mutex> lock(search_result_mutex_);
    if (!has_staged_search_result_) return;
    res = std::move(staged_search_result_);
    has_staged_search_result_ = false;
  }
  if (!channel_ || shutting_down_.load(std::memory_order_acquire)) {
    return;
  }

  flutter::EncodableList list;
  list.reserve(res.items.size());
  for (const auto& item : res.items) {
    flutter::EncodableMap m;
    m[flutter::EncodableValue("name")] =
        flutter::EncodableValue(WideToUtf8(item.name));
    m[flutter::EncodableValue("parentPath")] =
        flutter::EncodableValue(WideToUtf8(item.parent_path));
    m[flutter::EncodableValue("fullPath")] =
        flutter::EncodableValue(WideToUtf8(item.full_path));
    m[flutter::EncodableValue("isFolder")] =
        flutter::EncodableValue(item.is_folder);
    m[flutter::EncodableValue("sizeBytes")] =
        flutter::EncodableValue(item.size_bytes);
    m[flutter::EncodableValue("modifiedSec")] =
        flutter::EncodableValue(item.modified_sec);
    m[flutter::EncodableValue("iconSlot")] =
        flutter::EncodableValue(item.icon_slot);
    list.push_back(flutter::EncodableValue(std::move(m)));
  }

  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("requestId")] =
      flutter::EncodableValue(res.request_id);
  payload[flutter::EncodableValue("query")] =
      flutter::EncodableValue(res.query);
  payload[flutter::EncodableValue("everythingRunning")] =
      flutter::EncodableValue(res.everything_running);
  payload[flutter::EncodableValue("succeeded")] =
      flutter::EncodableValue(res.succeeded);
  payload[flutter::EncodableValue("totalCount")] =
      flutter::EncodableValue(static_cast<int64_t>(res.total_count));
  payload[flutter::EncodableValue("items")] =
      flutter::EncodableValue(std::move(list));

  channel_->InvokeMethod(
      "onEverythingSearchResults",
      std::make_unique<flutter::EncodableValue>(std::move(payload)));
}

void TaskbarShell::OnStartAppsUpdatedMessage() {
  if (shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  shell_panels::StartMenuScanResult scan{};
  {
    std::lock_guard<std::mutex> lock(start_menu_mutex_);
    if (!has_staged_start_scan_) {
      return;
    }
    scan = std::move(staged_start_scan_);
    has_staged_start_scan_ = false;
  }

  const shell_panels::UserDisplayInfo user_info =
      shell_panels::QueryCurrentUserDisplayInfo();
  const std::string user_name =
      WideToUtf8(user_info.display_name.empty() ? scan.user_name
                                                : user_info.display_name);
  if (!user_name.empty()) {
    cached_user_name_ = user_name;
  }
  cached_avatar_path_ = WideToUtf8(user_info.avatar_path);

  if (scan.apps.empty() && !cached_start_apps_cache_.empty()) {
    if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
      channel_->InvokeMethod(
          "onStartMenuUpdated",
          std::make_unique<flutter::EncodableValue>(BuildStartMenuPayload()));
    }
    return;
  }

  // Reclaim Start Menu atlas slots belonging to uninstalled apps before
  // allocating slots for newly installed apps.
  std::unordered_set<std::wstring> alive_keys;
  alive_keys.reserve(scan.apps.size());
  for (const auto& app : scan.apps) {
    alive_keys.insert(ToLowerStr(app.id));
  }
  for (auto it = start_menu_icon_slots_.begin();
       it != start_menu_icon_slots_.end();) {
    if (alive_keys.find(it->first) == alive_keys.end()) {
      const int slot = it->second.slot;
      if (slot >= 0 && slot < kStartMenuAtlasMaxSlots &&
          start_menu_atlas_slot_key_[static_cast<size_t>(slot)] == it->first) {
        start_menu_atlas_slot_key_[static_cast<size_t>(slot)].clear();
        ClearStartMenuAtlasSlot(slot);
      }
      it = start_menu_icon_slots_.erase(it);
    } else {
      ++it;
    }
  }

  cached_start_apps_cache_.clear();
  cached_start_apps_cache_.reserve(scan.apps.size());
  const size_t expected_bytes =
      static_cast<size_t>(kIconInnerSize) * kIconInnerSize * 4u;

  for (const auto& app : scan.apps) {
    const std::wstring key = ToLowerStr(app.id);
    int slot = -1;
    auto existing = start_menu_icon_slots_.find(key);
    if (app.icon_prgba.size() == expected_bytes &&
        !start_menu_atlas_pixels_.empty()) {
      if (existing != start_menu_icon_slots_.end() &&
          existing->second.slot >= 0 &&
          existing->second.slot < kStartMenuAtlasMaxSlots) {
        slot = existing->second.slot;
        if (!app.icon_reused_from_cache ||
            existing->second.thumb_id != app.thumbnail_cache_id) {
          WriteStartMenuAtlasCell(slot, app.icon_prgba);
          existing->second.thumb_id = app.thumbnail_cache_id;
        }
      } else {
        slot = AllocateStartMenuAtlasSlot(key);
        if (slot >= 0) {
          WriteStartMenuAtlasCell(slot, app.icon_prgba);
          start_menu_icon_slots_[key] =
              StartMenuAtlasSlotInfo{slot, app.thumbnail_cache_id};
        }
      }
    } else if (existing != start_menu_icon_slots_.end() &&
               existing->second.slot >= 0 && app.icon_reused_from_cache) {
      slot = existing->second.slot;
    }

    flutter::EncodableMap item;
    item[flutter::EncodableValue("id")] =
        flutter::EncodableValue(WideToUtf8(app.id));
    item[flutter::EncodableValue("aumid")] =
        flutter::EncodableValue(WideToUtf8(app.aumid));
    item[flutter::EncodableValue("name")] =
        flutter::EncodableValue(WideToUtf8(app.name));
    item[flutter::EncodableValue("launchType")] =
        flutter::EncodableValue(app.launch_type);
    item[flutter::EncodableValue("shortcutPath")] =
        flutter::EncodableValue(WideToUtf8(app.shortcut_path));
    item[flutter::EncodableValue("targetPath")] =
        flutter::EncodableValue(WideToUtf8(app.target_path));
    item[flutter::EncodableValue("folderName")] =
        flutter::EncodableValue(WideToUtf8(app.folder_name));
    item[flutter::EncodableValue("folderGroupKey")] =
        flutter::EncodableValue(app.folder_group_key);
    item[flutter::EncodableValue("groupKey")] =
        flutter::EncodableValue(app.group_key);
    item[flutter::EncodableValue("sortKey")] =
        flutter::EncodableValue(WideToUtf8(app.sort_key));
    item[flutter::EncodableValue("searchAliases")] =
        flutter::EncodableValue(WideToUtf8(app.search_aliases));
    item[flutter::EncodableValue("iconSlot")] = flutter::EncodableValue(slot);
    item[flutter::EncodableValue("installedTime")] =
        flutter::EncodableValue(app.installed_time_sec);
    item[flutter::EncodableValue("isRecentlyAdded")] =
        flutter::EncodableValue(app.is_recently_added);
    item[flutter::EncodableValue("isSystemApp")] =
        flutter::EncodableValue(app.is_system_app);
    item[flutter::EncodableValue("isAuxiliary")] =
        flutter::EncodableValue(app.is_auxiliary);
    cached_start_apps_cache_.push_back(std::move(item));
  }

  cached_recent_apps_cache_.clear();
  cached_recent_apps_cache_.reserve(scan.recent_indices.size());
  for (size_t idx : scan.recent_indices) {
    if (idx < cached_start_apps_cache_.size()) {
      cached_recent_apps_cache_.push_back(cached_start_apps_cache_[idx]);
    }
  }

  if (start_menu_atlas_dirty_) {
    PublishStartMenuAtlas();
    start_menu_atlas_dirty_ = false;
  }

  ++start_menu_revision_;
  last_start_scan_ms_ = GetTickCount64();

  if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
    channel_->InvokeMethod(
        "onStartMenuUpdated",
        std::make_unique<flutter::EncodableValue>(BuildStartMenuPayload()));
  }
}

flutter::EncodableMap TaskbarShell::BuildStartMenuPayload() {
  flutter::EncodableList app_list;
  app_list.reserve(cached_start_apps_cache_.size());
  for (const auto& entry : cached_start_apps_cache_) {
    app_list.push_back(flutter::EncodableValue(entry));
  }

  flutter::EncodableList recent_list;
  recent_list.reserve(cached_recent_apps_cache_.size());
  for (const auto& entry : cached_recent_apps_cache_) {
    recent_list.push_back(flutter::EncodableValue(entry));
  }

  flutter::EncodableMap res;
  res[flutter::EncodableValue("userName")] =
      flutter::EncodableValue(cached_user_name_.empty() ? "Windows"
                                                        : cached_user_name_);
  res[flutter::EncodableValue("userAvatarPath")] =
      flutter::EncodableValue(cached_avatar_path_);
  res[flutter::EncodableValue("revision")] =
      flutter::EncodableValue(start_menu_revision_);
  res[flutter::EncodableValue("isScanning")] = flutter::EncodableValue(
      start_menu_scanning_.load(std::memory_order_acquire));
  res[flutter::EncodableValue("apps")] =
      flutter::EncodableValue(std::move(app_list));
  res[flutter::EncodableValue("recentApps")] =
      flutter::EncodableValue(std::move(recent_list));
  res[flutter::EncodableValue("pinnedLayout")] =
      flutter::EncodableValue(BuildStartPinnedLayoutList());
  return res;
}

flutter::EncodableMap TaskbarShell::QueryControlCenterState() {
  shell_panels::ControlCenterSnapshot snap{};
  {
    std::lock_guard<std::mutex> lock(panel_mutex_);
    snap = cached_cc_snapshot_;
  }
  flutter::EncodableMap res;
  flutter::EncodableList devices;
  for (const auto& d : snap.audio_devices) {
    flutter::EncodableMap m;
    m[flutter::EncodableValue("id")] =
        flutter::EncodableValue(WideToUtf8(d.id));
    m[flutter::EncodableValue("name")] =
        flutter::EncodableValue(WideToUtf8(d.name));
    m[flutter::EncodableValue("isDefault")] =
        flutter::EncodableValue(d.is_default);
    devices.push_back(flutter::EncodableValue(std::move(m)));
  }
  res[flutter::EncodableValue("audioDevices")] =
      flutter::EncodableValue(std::move(devices));
  res[flutter::EncodableValue("ethernetConnected")] =
      flutter::EncodableValue(snap.ethernet_connected);
  res[flutter::EncodableValue("wifiAvailable")] =
      flutter::EncodableValue(snap.wifi_available);
  res[flutter::EncodableValue("wifiRadioOn")] =
      flutter::EncodableValue(snap.wifi_radio_on);
  res[flutter::EncodableValue("wifiConnected")] =
      flutter::EncodableValue(snap.wifi_connected);
  res[flutter::EncodableValue("wifiSsid")] =
      flutter::EncodableValue(WideToUtf8(snap.wifi_ssid));
  res[flutter::EncodableValue("wifiSignal")] =
      flutter::EncodableValue(snap.wifi_signal);
  res[flutter::EncodableValue("bluetoothAvailable")] =
      flutter::EncodableValue(snap.bluetooth_available);
  res[flutter::EncodableValue("bluetoothOn")] =
      flutter::EncodableValue(snap.bluetooth_on);
  res[flutter::EncodableValue("clashConnected")] =
      flutter::EncodableValue(snap.clash_connected);
  res[flutter::EncodableValue("clashMode")] =
      flutter::EncodableValue(snap.clash_mode);
  res[flutter::EncodableValue("hasBattery")] =
      flutter::EncodableValue(snap.has_battery);
  res[flutter::EncodableValue("batteryPercent")] =
      flutter::EncodableValue(snap.battery_percent);
  res[flutter::EncodableValue("acOnline")] =
      flutter::EncodableValue(snap.ac_online);
  return res;
}

flutter::EncodableMap TaskbarShell::QueryStartMenuApps(bool force_refresh) {
  const ULONGLONG now = GetTickCount64();
  if (force_refresh) {
    QueueStartMenuScan(true);
  } else if (!start_menu_scanning_.load(std::memory_order_acquire) &&
             (cached_start_apps_cache_.empty() ||
              (now - last_start_scan_ms_) > 300000)) {
    QueueStartMenuScan(false);
  }
  return BuildStartMenuPayload();
}

void TaskbarShell::OpenSystemUri(const std::string& uri) {
  if (uri.rfind("ms-settings:", 0) != 0) {
    return;
  }
  const std::wstring wide_uri = Utf8ToWide(uri);
  if (wide_uri.empty()) {
    return;
  }
  process_elevation::LaunchUnelevated(wide_uri);
}

void TaskbarShell::LaunchNewInstanceForWindow(int64_t hwnd_val) {
  HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
  if (!target || !IsWindow(target)) {
    return;
  }
  std::wstring exe_path = GetWindowExecutablePath(target);
  if (exe_path.empty()) {
    return;
  }
  const std::wstring working_dir = ExtractParentDir(exe_path);
  process_elevation::LaunchUnelevated(exe_path, L"", working_dir);
}

void TaskbarShell::ShowWindowContextMenu(int64_t hwnd_val,
                                         double anchor_x_logical) {
  HWND target = reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd_val));
  if (!self_hwnd_ || !target || !IsWindow(target)) {
    return;
  }

  int screen_x = 0;
  int bar_top_y = 0;
  double dpr = 1.0;
  if (!ClientLogicalToScreen(anchor_x_logical, &screen_x, &bar_top_y, &dpr)) {
    return;
  }

  enum CmdId : UINT {
    kCmdRestoreOrMinimize = 1001,
    kCmdMaximizeOrRestore = 1002,
    kCmdNewInstance = 1003,
    kCmdOpenLocation = 1004,
    kCmdClose = 1005,
  };

  const bool is_iconic = (IsIconic(target) != FALSE);
  const bool is_zoomed = (IsZoomed(target) != FALSE);
  const std::wstring exe_path = GetWindowExecutablePath(target);

  HMENU menu = CreatePopupMenu();
  if (!menu) {
    return;
  }

  AppendMenuW(menu, MF_STRING, kCmdRestoreOrMinimize,
              is_iconic ? L"还原窗口" : L"最小化");
  AppendMenuW(menu, MF_STRING, kCmdMaximizeOrRestore,
              is_zoomed ? L"向下还原" : L"最大化");
  if (!exe_path.empty()) {
    AppendMenuW(menu, MF_STRING, kCmdNewInstance, L"打开新窗口");
    AppendMenuW(menu, MF_STRING, kCmdOpenLocation, L"打开文件所在位置");
  }
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdClose, L"关闭窗口");

  SetForegroundWindow(self_hwnd_);
  const int popup_y = bar_top_y - static_cast<int>(6.0 * dpr);
  UINT cmd = static_cast<UINT>(TrackPopupMenuEx(
      menu, TPM_BOTTOMALIGN | TPM_CENTERALIGN | TPM_RETURNCMD | TPM_RIGHTBUTTON,
      screen_x, popup_y, self_hwnd_, nullptr));
  DestroyMenu(menu);
  PostMessageW(self_hwnd_, WM_NULL, 0, 0);

  if (!IsWindow(target)) {
    return;
  }

  switch (cmd) {
    case kCmdRestoreOrMinimize:
      if (is_iconic) {
        ShowWindowAsync(target, SW_RESTORE);
        SetForegroundWindow(target);
        last_foreground_hwnd_ = target;
      } else {
        ShowWindowAsync(target, SW_MINIMIZE);
      }
      break;
    case kCmdMaximizeOrRestore:
      ShowWindowAsync(target, is_zoomed ? SW_RESTORE : SW_MAXIMIZE);
      SetForegroundWindow(target);
      last_foreground_hwnd_ = target;
      break;
    case kCmdNewInstance:
      if (!exe_path.empty()) {
        process_elevation::LaunchUnelevated(exe_path, L"",
                                            ExtractParentDir(exe_path));
      }
      break;
    case kCmdOpenLocation:
      if (!exe_path.empty()) {
        std::wstring params = L"/select,\"" + exe_path + L"\"";
        process_elevation::LaunchUnelevated(L"explorer.exe", params);
      }
      break;
    case kCmdClose:
      PostMessageW(target, WM_CLOSE, 0, 0);
      break;
    default:
      break;
  }
}

void TaskbarShell::ShowTaskbarContextMenu(double anchor_x_logical) {
  if (!self_hwnd_) {
    return;
  }

  int screen_x = 0;
  int bar_top_y = 0;
  double dpr = 1.0;
  if (!ClientLogicalToScreen(anchor_x_logical, &screen_x, &bar_top_y, &dpr)) {
    return;
  }

  enum CmdId : UINT {
    kCmdTaskManager = 2001,
    kCmdWinTaskbarSettings = 2002,
    kCmdShowDesktop = 2003,
    kCmdRecenter = 2004,
    kCmdGlassSettings = 2005,
  };

  HMENU menu = CreatePopupMenu();
  if (!menu) {
    return;
  }

  AppendMenuW(menu, MF_STRING, kCmdTaskManager, L"任务管理器");
  AppendMenuW(menu, MF_STRING, kCmdWinTaskbarSettings, L"Windows 任务栏设置");
  AppendMenuW(menu, MF_STRING, kCmdShowDesktop, L"显示桌面");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdRecenter, L"居中悬浮任务栏");
  AppendMenuW(menu, MF_STRING, kCmdGlassSettings, L"Liquid Glass设置");

  SetForegroundWindow(self_hwnd_);
  const int popup_y = bar_top_y - static_cast<int>(6.0 * dpr);
  UINT cmd = static_cast<UINT>(TrackPopupMenuEx(
      menu, TPM_BOTTOMALIGN | TPM_CENTERALIGN | TPM_RETURNCMD | TPM_RIGHTBUTTON,
      screen_x, popup_y, self_hwnd_, nullptr));
  DestroyMenu(menu);
  PostMessageW(self_hwnd_, WM_NULL, 0, 0);

  switch (cmd) {
    case kCmdTaskManager:
      process_elevation::LaunchUnelevated(L"taskmgr.exe");
      break;
    case kCmdWinTaskbarSettings:
      process_elevation::LaunchUnelevated(L"ms-settings:taskbar");
      break;
    case kCmdShowDesktop:
      SendWinCombo('D');
      break;
    case kCmdRecenter:
      LayoutFloatingWindow(true);
      if (channel_) {
        channel_->InvokeMethod(
            "onBackdropChanged",
            std::make_unique<flutter::EncodableValue>(
                BuildBackdropMetricsMap()));
      }
      break;
    case kCmdGlassSettings:
      OpenSettingsWindow();
      break;
    default:
      break;
  }
}

void TaskbarShell::ShowTrayContextMenu(const std::string& area,
                                       double anchor_x_logical) {
  if (!self_hwnd_) {
    return;
  }

  int screen_x = 0;
  int bar_top_y = 0;
  double dpr = 1.0;
  if (!ClientLogicalToScreen(anchor_x_logical, &screen_x, &bar_top_y, &dpr)) {
    return;
  }

  enum CmdId : UINT {
    kCmdToggleMute = 3001,
    kCmdSoundSettings = 3002,
    kCmdVolumeMixer = 3003,
    kCmdNetworkSettings = 3004,
    kCmdDateTimeSettings = 3005,
    kCmdNotificationSettings = 3006,
  };

  HMENU menu = CreatePopupMenu();
  if (!menu) {
    return;
  }

  if (area == "audioNetwork") {
    bool is_muted = false;
    {
      std::lock_guard<std::mutex> lock(status_mutex_);
      is_muted = cached_status_.muted;
    }
    AppendMenuW(menu, MF_STRING, kCmdToggleMute,
                is_muted ? L"取消静音" : L"静音");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, kCmdSoundSettings, L"声音设置");
    AppendMenuW(menu, MF_STRING, kCmdVolumeMixer, L"打开音量合成器");
    AppendMenuW(menu, MF_STRING, kCmdNetworkSettings, L"网络和 Internet 设置");
  } else if (area == "clock") {
    AppendMenuW(menu, MF_STRING, kCmdDateTimeSettings, L"调整日期和时间");
    AppendMenuW(menu, MF_STRING, kCmdNotificationSettings, L"通知设置");
  } else {
    DestroyMenu(menu);
    ShowTaskbarContextMenu(anchor_x_logical);
    return;
  }

  SetForegroundWindow(self_hwnd_);
  const int popup_y = bar_top_y - static_cast<int>(6.0 * dpr);
  UINT cmd = static_cast<UINT>(TrackPopupMenuEx(
      menu, TPM_BOTTOMALIGN | TPM_CENTERALIGN | TPM_RETURNCMD | TPM_RIGHTBUTTON,
      screen_x, popup_y, self_hwnd_, nullptr));
  DestroyMenu(menu);
  PostMessageW(self_hwnd_, WM_NULL, 0, 0);

  switch (cmd) {
    case kCmdToggleMute:
      QueueMuteToggle();
      break;
    case kCmdSoundSettings:
      process_elevation::LaunchUnelevated(L"ms-settings:sound");
      break;
    case kCmdVolumeMixer:
      process_elevation::LaunchUnelevated(L"ms-settings:apps-volume");
      break;
    case kCmdNetworkSettings:
      process_elevation::LaunchUnelevated(L"ms-settings:network");
      break;
    case kCmdDateTimeSettings:
      process_elevation::LaunchUnelevated(L"ms-settings:dateandtime");
      break;
    case kCmdNotificationSettings:
      process_elevation::LaunchUnelevated(L"ms-settings:notifications");
      break;
    default:
      break;
  }
}

void TaskbarShell::SendSystemShortcut(const std::string& action,
                                      bool has_anchor,
                                      double anchor_x_logical) {
  int anchor_screen_x = 0;
  int bar_top_y = 0;
  bool anchor_valid =
      has_anchor && ClientLogicalToScreen(anchor_x_logical, &anchor_screen_x,
                                          &bar_top_y, nullptr);

  if (action == "trayOverflow") {
    ToggleNativeTrayOverflow(anchor_valid, anchor_screen_x, bar_top_y);
    return;
  }

  if (action == "toggleIme") {
    if (last_foreground_hwnd_ && IsWindow(last_foreground_hwnd_)) {
      SetForegroundWindow(last_foreground_hwnd_);
    }
    SendWinCombo(VK_SPACE);
    return;
  }

  if (action == "showDesktop") {
    SendWinCombo('D');
    return;
  }

  if (action == "notifications") {
    // Keep Notification Center & Calendar sliding naturally from the right edge.
    SendWinCombo('N');
    return;
  }

  if (align_system_flyouts_ && anchor_valid) {
    SnapshotVisibleFlyouts();
  }

  if (action == "start") {
    winx_locked_hwnd_ = nullptr;
    SendKeyStroke(VK_LWIN, false);
    SendKeyStroke(VK_LWIN, true);
  } else if (action == "search") {
    winx_locked_hwnd_ = nullptr;
    SendWinCombo('S');
  } else if (action == "quickSettings") {
    winx_locked_hwnd_ = nullptr;
    SendWinCombo('A');
  } else if (action == "winX") {
    winx_locked_hwnd_ = nullptr;
    winx_anchor_screen_x_ = anchor_screen_x;
    winx_bar_top_screen_y_ = bar_top_y;
    SendWinCombo('X');
  } else {
    return;
  }

  if (align_system_flyouts_ && anchor_valid) {
    ScheduleFlyoutReposition(action, anchor_screen_x, bar_top_y);
  }
}

flutter::EncodableMap TaskbarShell::QuerySystemStatus() {
  CachedSystemStatus snap{};
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    snap = cached_status_;
  }

  const bool overflow_open = IsTrayOverflowVisible();
  last_tray_overflow_open_ = overflow_open;

  flutter::EncodableMap map;
  map[flutter::EncodableValue("volume")] = flutter::EncodableValue(snap.volume);
  map[flutter::EncodableValue("muted")] = flutter::EncodableValue(snap.muted);
  map[flutter::EncodableValue("networkConnected")] =
      flutter::EncodableValue(snap.network_connected);
  map[flutter::EncodableValue("networkType")] =
      flutter::EncodableValue(snap.network_type);
  map[flutter::EncodableValue("trayOverflowOpen")] =
      flutter::EncodableValue(overflow_open);
  map[flutter::EncodableValue("updatePending")] =
      flutter::EncodableValue(snap.update_pending);
  map[flutter::EncodableValue("imeLabel")] = flutter::EncodableValue("");
  return map;
}

#ifndef NOTIFY_FOR_THIS_SESSION
#define NOTIFY_FOR_THIS_SESSION 0
#endif

// GUID_CONSOLE_DISPLAY_STATE ({6FE69556-704A-47A0-8F24-C28D936FDA47})
constexpr GUID kGuidConsoleDisplayState = {
    0x6FE69556,
    0x704A,
    0x47A0,
    {0x8F, 0x24, 0xC2, 0x8D, 0x93, 0x6F, 0xDA, 0x47}};

void TaskbarShell::RegisterPowerAndSessionNotifications() {
  if (!self_hwnd_) return;
  if (!power_notify_handle_) {
    power_notify_handle_ = RegisterPowerSettingNotification(
        self_hwnd_, &kGuidConsoleDisplayState, DEVICE_NOTIFY_WINDOW_HANDLE);
  }
  if (!wts_registered_) {
    using WtsRegFn = BOOL(WINAPI*)(HWND, DWORD);
    if (HMODULE wts = LoadLibraryW(L"wtsapi32.dll")) {
      auto fn = reinterpret_cast<WtsRegFn>(
          GetProcAddress(wts, "WTSRegisterSessionNotification"));
      if (fn && fn(self_hwnd_, NOTIFY_FOR_THIS_SESSION)) {
        wts_registered_ = true;
      }
    }
  }
}

void TaskbarShell::UnregisterPowerAndSessionNotifications() {
  if (power_notify_handle_) {
    UnregisterPowerSettingNotification(power_notify_handle_);
    power_notify_handle_ = nullptr;
  }
  if (wts_registered_ && self_hwnd_) {
    using WtsUnregFn = BOOL(WINAPI*)(HWND);
    if (HMODULE wts = GetModuleHandleW(L"wtsapi32.dll")) {
      auto fn = reinterpret_cast<WtsUnregFn>(
          GetProcAddress(wts, "WTSUnRegisterSessionNotification"));
      if (fn) {
        fn(self_hwnd_);
      }
    }
    wts_registered_ = false;
  }
}

void TaskbarShell::UpdatePowerPauseState() {
  const bool paused = session_locked_ || display_off_;
  const bool prev = power_paused_.exchange(paused, std::memory_order_acq_rel);
  if (capture_) {
    capture_->SetPowerPaused(paused);
  }
  if (!paused && prev) {
    status_cv_.notify_one();
  }
}

void TaskbarShell::OnSessionLockChanged(bool locked) {
  session_locked_ = locked;
  if (locked) {
    ResetWinKeyTracking();
  }
  UpdatePowerPauseState();
  if (!locked && tray_proxy_.IsRunning()) {
    tray_proxy_.EnsureFront();
  }
}

void TaskbarShell::OnDisplayStateChanged(bool display_on) {
  display_off_ = !display_on;
  if (!display_on) {
    ResetWinKeyTracking();
  }
  UpdatePowerPauseState();
  if (display_on && tray_proxy_.IsRunning()) {
    tray_proxy_.EnsureFront();
  }
}

void TaskbarShell::InstallWinEventHooks() {
  UninstallWinEventHooks();
  auto hook_range = [this](DWORD ev_min, DWORD ev_max) {
    HWINEVENTHOOK h = SetWinEventHook(
        ev_min, ev_max, nullptr, &TaskbarShell::WinEventProc, 0, 0,
        WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
    if (h) {
      win_event_hooks_.push_back(h);
    }
  };
  hook_range(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND);
  hook_range(EVENT_SYSTEM_MENUPOPUPSTART, EVENT_SYSTEM_MENUPOPUPSTART);
  hook_range(EVENT_SYSTEM_MOVESIZESTART, EVENT_SYSTEM_MOVESIZEEND);
  hook_range(EVENT_SYSTEM_MINIMIZESTART, EVENT_SYSTEM_MINIMIZEEND);
  hook_range(EVENT_OBJECT_SHOW, EVENT_OBJECT_HIDE);
  hook_range(EVENT_OBJECT_NAMECHANGE, EVENT_OBJECT_NAMECHANGE);
  SyncLocationChangeHook();
}

void TaskbarShell::UninstallWinEventHooks() {
  for (HWINEVENTHOOK h : win_event_hooks_) {
    if (h) {
      UnhookWinEvent(h);
    }
  }
  win_event_hooks_.clear();
  flyout_location_hook_wanted_ = false;
  if (flyout_location_hook_) {
    UnhookWinEvent(flyout_location_hook_);
    flyout_location_hook_ = nullptr;
  }
}

void CALLBACK TaskbarShell::WinEventProc(HWINEVENTHOOK /*hook*/,
                                         DWORD event,
                                         HWND hwnd,
                                         LONG id_object,
                                         LONG id_child,
                                         DWORD /*event_thread*/,
                                         DWORD /*event_time*/) {
  TaskbarShell* self = active_instance_;
  if (!self || !self->self_hwnd_ ||
      self->shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  if (id_object != OBJID_WINDOW || id_child != CHILDID_SELF || !hwnd) {
    return;
  }
  if (hwnd == self->self_hwnd_) {
    return;
  }
  if (event == EVENT_OBJECT_HIDE && self->active_movesize_hwnd_ &&
      hwnd == self->active_movesize_hwnd_) {
    self->active_movesize_hwnd_ = nullptr;
    self->active_movesize_since_ms_ = 0;
  }
  if (event == EVENT_OBJECT_HIDE && self->winx_locked_hwnd_ &&
      hwnd == self->winx_locked_hwnd_) {
    self->winx_locked_hwnd_ = nullptr;
    if (self->pending_flyout_action_.empty()) {
      self->UninstallFlyoutLocationHook();
    }
  }

  if (event == EVENT_OBJECT_LOCATIONCHANGE && self->winx_locked_hwnd_ &&
      hwnd == self->winx_locked_hwnd_ && IsWindowVisible(hwnd)) {
    self->AlignFlyoutWindowNow(hwnd, "winX");
    return;
  }

  if (event == EVENT_OBJECT_SHOW || event == EVENT_OBJECT_LOCATIONCHANGE ||
      event == EVENT_SYSTEM_FOREGROUND || event == EVENT_SYSTEM_MENUPOPUPSTART) {
    if ((event == EVENT_OBJECT_SHOW || event == EVENT_SYSTEM_MENUPOPUPSTART) &&
        self->tray_rightclick_menu_active_ &&
        self->tray_rightclick_started_ms_ != 0 &&
        (GetTickCount64() - self->tray_rightclick_started_ms_) <= 450) {
      self->GuardTrayContextMenuPosition(hwnd);
    }
    if (!self->pending_flyout_action_.empty()) {
      const std::wstring cls = GetWindowClassNameStr(hwnd);
      if (self->pending_flyout_action_ == "trayOverflow" &&
          (cls == L"TopLevelWindowForOverflowXamlIsland" ||
           cls == L"NotifyIconOverflowWindow")) {
        self->AlignFlyoutWindowNow(hwnd, "trayOverflow");
      } else if (self->pending_flyout_action_ == "start" ||
                 self->pending_flyout_action_ == "search") {
        const std::wstring exe = GetProcessExeLower(hwnd);
        if ((self->pending_flyout_action_ == "start" &&
             exe == L"startmenuexperiencehost.exe") ||
            (self->pending_flyout_action_ == "search" &&
             (exe == L"searchhost.exe" || exe == L"searchapp.exe"))) {
          self->AlignFlyoutWindowNow(hwnd, self->pending_flyout_action_);
        }
      } else if (self->pending_flyout_action_ == "winX") {
        const std::wstring exe = GetProcessExeLower(hwnd);
        RECT wr{};
        if (GetWindowRect(hwnd, &wr)) {
          const int ww = wr.right - wr.left;
          const int wh = wr.bottom - wr.top;
          const bool excluded_cls =
              (cls == L"SysShadow" || cls == L"Shell_TrayWnd" ||
               cls == L"Shell_SecondaryTrayWnd" || cls == L"Progman" ||
               cls == L"WorkerW" || cls == L"CabinetWClass" ||
               cls == L"ExploreWClass" ||
               cls == L"TopLevelWindowForOverflowXamlIsland" ||
               cls == L"NotifyIconOverflowWindow" ||
               cls == L"LIQUID_GLASS_TASKBAR_TOOLTIP");
          const bool shell_exe =
              (exe == L"explorer.exe" || exe == L"shellhost.exe" ||
               exe == L"shellexperiencehost.exe" ||
               exe == L"startmenuexperiencehost.exe");
          if (!excluded_cls && shell_exe && ww >= 100 && wh >= 150 &&
              (cls == L"Xaml_WindowedPopupClass" || cls == L"#32768" ||
               cls == L"LauncherTipWnd" ||
               cls == L"Windows.UI.Core.CoreWindow")) {
            self->AlignFlyoutWindowNow(hwnd, "winX");
          }
        }
      } else if (self->pending_flyout_action_ == "quickSettings") {
        const std::wstring exe = GetProcessExeLower(hwnd);
        if (cls != L"TopLevelWindowForOverflowXamlIsland" &&
            (cls == L"ControlCenterWindow" || exe == L"shellhost.exe" ||
             exe == L"shellexperiencehost.exe")) {
          self->AlignFlyoutWindowNow(hwnd, "quickSettings");
        }
      }
    }
    if (event == EVENT_OBJECT_LOCATIONCHANGE) {
      // Lightweight top-level maximize/snap detector: skip child/tool windows
      // in <1 us, suppress mid-drag floating -> docked false positives while
      // keeping instant docked -> floating restore and maximize responsiveness.
      if (self->dock_on_maximize_ && GetAncestor(hwnd, GA_ROOT) == hwnd) {
        const LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        const bool likely_app =
            ((ex & WS_EX_APPWINDOW) != 0) ||
            ((ex & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)) == 0);
        if (likely_app || hwnd == self->tracked_dock_trigger_hwnd_) {
          self->last_location_change_hwnd_ = hwnd;
          self->last_location_change_ms_ = GetTickCount64();
          const bool zoomed = IsZoomed(hwnd) != FALSE;
          const bool dragging_non_zoomed =
              !zoomed &&
              (hwnd == self->active_movesize_hwnd_ ||
               (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0);
          if (!self->is_docked_ && dragging_non_zoomed) {
            self->ArmDockDragReleaseWatch();
          } else {
            self->ScheduleDockCheck((zoomed || self->is_docked_) ? 25 : 95);
          }
        }
      }
      return;
    }
    if (event == EVENT_SYSTEM_MENUPOPUPSTART) {
      return;
    }
  }

  if (event == EVENT_SYSTEM_MOVESIZESTART) {
    if (GetAncestor(hwnd, GA_ROOT) == hwnd) {
      self->active_movesize_hwnd_ = hwnd;
      self->active_movesize_since_ms_ = GetTickCount64();
    }
    return;
  }

  if (event == EVENT_SYSTEM_MOVESIZEEND) {
    if (hwnd == self->active_movesize_hwnd_) {
      self->active_movesize_hwnd_ = nullptr;
      self->active_movesize_since_ms_ = 0;
    }
    if (self->self_hwnd_) {
      KillTimer(self->self_hwnd_, kDockDragReleaseTimerId);
    }
    self->drag_release_poll_ticks_ = 0;
    if (self->dock_on_maximize_) {
      self->UpdateDockState(false, false);
    }
    return;
  }

  if (event == EVENT_SYSTEM_FOREGROUND) {
    if (self->active_movesize_hwnd_ && self->active_movesize_hwnd_ != hwnd) {
      self->active_movesize_hwnd_ = nullptr;
      self->active_movesize_since_ms_ = 0;
    }
    const std::wstring exe =
        (hwnd && hwnd != self->self_hwnd_) ? GetProcessExeLower(hwnd) : L"";
    const bool is_native_start = (exe == L"startmenuexperiencehost.exe");
    if (hwnd && hwnd != self->self_hwnd_ && !is_native_start) {
      self->last_foreground_hwnd_ = hwnd;
    }
    if (self->dock_on_maximize_) {
      self->ScheduleDockCheck(25);
    }
    if (is_native_start) {
      if (self->intercept_start_menu_ &&
          self->pending_flyout_action_ != "start") {
        RECT wr{};
        if (IsWindowVisible(hwnd) && !IsWindowCloaked(hwnd) &&
            GetWindowRect(hwnd, &wr) && (wr.right - wr.left) >= 200 &&
            (wr.bottom - wr.top) >= 200) {
          PostMessageW(self->self_hwnd_, kWmHijackNativeStart, 0,
                       reinterpret_cast<LPARAM>(hwnd));
        }
      } else if (self->align_system_flyouts_ &&
                 self->pending_flyout_action_.empty()) {
        int center_x = 0;
        int bar_top_y = 0;
        if (self->ClientLogicalToScreen(self->monitor_width_logical_ * 0.5,
                                        &center_x, &bar_top_y, nullptr)) {
          self->ScheduleFlyoutReposition("start", center_x, bar_top_y);
          self->AlignFlyoutWindowNow(hwnd, "start");
        }
      }
    }
  } else if (event == EVENT_SYSTEM_MINIMIZESTART ||
             event == EVENT_SYSTEM_MINIMIZEEND ||
             event == EVENT_OBJECT_SHOW || event == EVENT_OBJECT_HIDE) {
    if (self->dock_on_maximize_) {
      self->ScheduleDockCheck(25);
    }
  }
  SetTimer(self->self_hwnd_, kWinEventTimerId, 55, nullptr);
}

void TaskbarShell::OnWinEventDebounceTimer() {
  if (self_hwnd_) {
    KillTimer(self_hwnd_, kWinEventTimerId);
  }
  if (capture_) {
    capture_->NotifyActivity();
  }
  UpdateFullscreenAutoHide();
  UpdateDockState(false, false);
  if (tray_proxy_.IsRunning()) {
    tray_proxy_.EnsureFront();
  }
  if (channel_ && !shutting_down_.load(std::memory_order_acquire)) {
    const bool overflow_open = IsTrayOverflowVisible();
    if (overflow_open != last_tray_overflow_open_) {
      last_tray_overflow_open_ = overflow_open;
      OnStatusUpdatedMessage();
    }
    channel_->InvokeMethod("onWindowsChanged", nullptr);
  }
}
