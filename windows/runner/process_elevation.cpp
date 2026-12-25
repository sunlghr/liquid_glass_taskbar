#include "process_elevation.h"

#include <exdisp.h>
#include <oleauto.h>
#include <shellapi.h>
#include <shldisp.h>
#include <shlguid.h>
#include <shlobj.h>
#include <userenv.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstdio>
#include <cwctype>
#include <filesystem>
#include <vector>

namespace process_elevation {

namespace {

class ScopedComInit {
 public:
  ScopedComInit() {
    HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (hr == S_OK || hr == S_FALSE) {
      should_uninit_ = true;
      ok_ = true;
    } else if (hr == RPC_E_CHANGED_MODE) {
      // COM is already initialized on this thread (e.g., MTA).
      ok_ = true;
    }
  }

  ~ScopedComInit() {
    if (should_uninit_) {
      CoUninitialize();
    }
  }

  bool ok() const { return ok_; }

 private:
  bool ok_ = false;
  bool should_uninit_ = false;
};

class ScopedVariant {
 public:
  ScopedVariant() { VariantInit(&v_); }
  ~ScopedVariant() { VariantClear(&v_); }

  VARIANT* ptr() { return &v_; }
  const VARIANT& get() const { return v_; }

  void SetInt(long val) {
    VariantClear(&v_);
    v_.vt = VT_I4;
    v_.lVal = val;
  }

  void SetBstrIfNonEmpty(const std::wstring& s) {
    VariantClear(&v_);
    if (!s.empty()) {
      v_.vt = VT_BSTR;
      v_.bstrVal = SysAllocString(s.c_str());
    }
  }

 private:
  VARIANT v_{};
};

bool EqualsIgnoreCase(const std::wstring& a, const wchar_t* b) {
  return _wcsicmp(a.c_str(), b) == 0;
}

bool EndsWithIgnoreCase(const std::wstring& s, const wchar_t* suffix) {
  const size_t suffix_len = wcslen(suffix);
  if (s.size() < suffix_len) return false;
  return _wcsicmp(s.c_str() + (s.size() - suffix_len), suffix) == 0;
}

std::wstring GetCurrentExePath() {
  wchar_t buf[MAX_PATH * 2] = {};
  DWORD len = GetModuleFileNameW(nullptr, buf, ARRAYSIZE(buf));
  if (len == 0 || len >= ARRAYSIZE(buf)) {
    return {};
  }
  return std::wstring(buf, len);
}

bool DirectShellExecute(const std::wstring& target,
                        const std::wstring& params,
                        const std::wstring& working_dir,
                        const std::wstring& verb,
                        int show_cmd) {
  AllowSetForegroundWindow(ASFW_ANY);
  HINSTANCE res = ShellExecuteW(
      nullptr, verb.empty() ? nullptr : verb.c_str(), target.c_str(),
      params.empty() ? nullptr : params.c_str(),
      working_dir.empty() ? nullptr : working_dir.c_str(), show_cmd);
  return reinterpret_cast<intptr_t>(res) > 32;
}

// Raymond Chen's recommended approach: proxy ShellExecute through the running
// Medium-IL Explorer desktop window via IShellDispatch2.
bool LaunchViaShellDispatch(const std::wstring& target,
                            const std::wstring& params,
                            const std::wstring& working_dir,
                            const std::wstring& verb,
                            int show_cmd) {
  ScopedComInit com;
  if (!com.ok()) {
    return false;
  }

  Microsoft::WRL::ComPtr<IShellWindows> shell_windows;
  HRESULT hr = CoCreateInstance(CLSID_ShellWindows, nullptr, CLSCTX_LOCAL_SERVER,
                                IID_PPV_ARGS(&shell_windows));
  if (FAILED(hr) || !shell_windows) {
    return false;
  }

  ScopedVariant vt_loc;
  vt_loc.SetInt(CSIDL_DESKTOP);
  ScopedVariant vt_empty;
  long desktop_hwnd = 0;
  Microsoft::WRL::ComPtr<IDispatch> disp_window;
  hr = shell_windows->FindWindowSW(vt_loc.ptr(), vt_empty.ptr(), SWC_DESKTOP,
                                   &desktop_hwnd, SWFO_NEEDDISPATCH,
                                   &disp_window);
  if (FAILED(hr) || !disp_window) {
    return false;
  }

  Microsoft::WRL::ComPtr<IServiceProvider> service_provider;
  hr = disp_window.As(&service_provider);
  if (FAILED(hr) || !service_provider) {
    return false;
  }

  Microsoft::WRL::ComPtr<IShellBrowser> shell_browser;
  hr = service_provider->QueryService(SID_STopLevelBrowser,
                                      IID_PPV_ARGS(&shell_browser));
  if (FAILED(hr) || !shell_browser) {
    return false;
  }

  Microsoft::WRL::ComPtr<IShellView> shell_view;
  hr = shell_browser->QueryActiveShellView(&shell_view);
  if (FAILED(hr) || !shell_view) {
    return false;
  }

  Microsoft::WRL::ComPtr<IDispatch> disp_view;
  hr = shell_view->GetItemObject(SVGIO_BACKGROUND, IID_PPV_ARGS(&disp_view));
  if (FAILED(hr) || !disp_view) {
    return false;
  }

  Microsoft::WRL::ComPtr<IShellFolderViewDual> folder_view;
  hr = disp_view.As(&folder_view);
  if (FAILED(hr) || !folder_view) {
    return false;
  }

  Microsoft::WRL::ComPtr<IDispatch> disp_app;
  hr = folder_view->get_Application(&disp_app);
  if (FAILED(hr) || !disp_app) {
    return false;
  }

  Microsoft::WRL::ComPtr<IShellDispatch2> shell_dispatch;
  hr = disp_app.As(&shell_dispatch);
  if (FAILED(hr) || !shell_dispatch) {
    return false;
  }

  BSTR bstr_file = SysAllocString(target.c_str());
  if (!bstr_file) {
    return false;
  }

  ScopedVariant vt_args;
  vt_args.SetBstrIfNonEmpty(params);
  ScopedVariant vt_dir;
  vt_dir.SetBstrIfNonEmpty(working_dir);
  ScopedVariant vt_verb;
  vt_verb.SetBstrIfNonEmpty(verb);
  ScopedVariant vt_show;
  vt_show.SetInt(show_cmd);

  AllowSetForegroundWindow(ASFW_ANY);
  hr = shell_dispatch->ShellExecute(bstr_file, vt_args.get(), vt_dir.get(),
                                    vt_verb.get(), vt_show.get());
  SysFreeString(bstr_file);
  return SUCCEEDED(hr);
}

bool EnableProcessPrivilege(const wchar_t* privilege_name) {
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(),
                        TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token) ||
      !token) {
    return false;
  }
  LUID luid{};
  bool ok = false;
  if (LookupPrivilegeValueW(nullptr, privilege_name, &luid)) {
    TOKEN_PRIVILEGES tp{};
    tp.PrivilegeCount = 1;
    tp.Privileges[0].Luid = luid;
    tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    ok = AdjustTokenPrivileges(token, FALSE, &tp, sizeof(tp), nullptr,
                               nullptr) != FALSE &&
         GetLastError() == ERROR_SUCCESS;
  }
  CloseHandle(token);
  return ok;
}

// Secondary fallback for direct .exe targets when COM ShellWindows is
// unavailable: duplicate the desktop shell's primary Medium-IL token.
bool LaunchViaExplorerToken(const std::wstring& target,
                            const std::wstring& params,
                            const std::wstring& working_dir,
                            const std::wstring& verb,
                            int show_cmd,
                            HANDLE* out_process_handle = nullptr) {
  if (out_process_handle) {
    *out_process_handle = nullptr;
  }
  if (!verb.empty() && !EqualsIgnoreCase(verb, L"open")) {
    return false;
  }
  if (!EndsWithIgnoreCase(target, L".exe")) {
    return false;
  }
  std::wstring resolved_target = target;
  if (resolved_target.find_first_of(L"\\/") == std::wstring::npos) {
    wchar_t found[MAX_PATH * 2] = {};
    DWORD found_len = SearchPathW(nullptr, resolved_target.c_str(), nullptr,
                                  ARRAYSIZE(found), found, nullptr);
    if (found_len > 0 && found_len < ARRAYSIZE(found)) {
      resolved_target.assign(found, found_len);
    }
  }
  DWORD attrs = GetFileAttributesW(resolved_target.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES || (attrs & FILE_ATTRIBUTE_DIRECTORY)) {
    return false;
  }

  HWND shell_wnd = GetShellWindow();
  if (!shell_wnd) {
    return false;
  }
  DWORD shell_pid = 0;
  GetWindowThreadProcessId(shell_wnd, &shell_pid);
  if (shell_pid == 0) {
    return false;
  }

  EnableProcessPrivilege(SE_INCREASE_QUOTA_NAME);
  EnableProcessPrivilege(SE_IMPERSONATE_NAME);

  HANDLE shell_proc =
      OpenProcess(PROCESS_QUERY_INFORMATION, FALSE, shell_pid);
  if (!shell_proc) {
    return false;
  }

  HANDLE shell_token = nullptr;
  BOOL opened = OpenProcessToken(shell_proc, TOKEN_DUPLICATE, &shell_token);
  CloseHandle(shell_proc);
  if (!opened || !shell_token) {
    return false;
  }

  HANDLE primary_token = nullptr;
  const DWORD access = TOKEN_ASSIGN_PRIMARY | TOKEN_DUPLICATE | TOKEN_QUERY |
                       TOKEN_ADJUST_DEFAULT | TOKEN_ADJUST_SESSIONID;
  BOOL duplicated = DuplicateTokenEx(shell_token, access, nullptr,
                                     SecurityImpersonation, TokenPrimary,
                                     &primary_token);
  CloseHandle(shell_token);
  if (!duplicated || !primary_token) {
    return false;
  }

  LPVOID env_block = nullptr;
  const BOOL has_env = CreateEnvironmentBlock(&env_block, primary_token, FALSE);

  std::wstring cmd = L"\"" + resolved_target + L"\"";
  if (!params.empty()) {
    cmd += L" " + params;
  }
  std::vector<wchar_t> mutable_cmd(cmd.begin(), cmd.end());
  mutable_cmd.push_back(L'\0');

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = static_cast<WORD>(show_cmd);
  PROCESS_INFORMATION pi{};

  AllowSetForegroundWindow(ASFW_ANY);
  const DWORD flags =
      has_env ? CREATE_UNICODE_ENVIRONMENT : static_cast<DWORD>(0);
  BOOL created = CreateProcessWithTokenW(
      primary_token, LOGON_WITH_PROFILE, resolved_target.c_str(),
      mutable_cmd.data(), flags, has_env ? env_block : nullptr,
      working_dir.empty() ? nullptr : working_dir.c_str(), &si, &pi);

  if (has_env && env_block) {
    DestroyEnvironmentBlock(env_block);
  }
  CloseHandle(primary_token);

  if (!created) {
    return false;
  }
  CloseHandle(pi.hThread);
  if (out_process_handle) {
    *out_process_handle = pi.hProcess;
  } else {
    CloseHandle(pi.hProcess);
  }
  return true;
}

std::wstring GetRelaunchLogPath() {
  wchar_t local_app[MAX_PATH] = {};
  DWORD len = GetEnvironmentVariableW(L"LOCALAPPDATA", local_app,
                                      ARRAYSIZE(local_app));
  std::wstring dir;
  if (len > 0 && len < ARRAYSIZE(local_app)) {
    dir = std::wstring(local_app, len) + L"\\LiquidGlassTaskbar";
  } else {
    dir = L".";
  }
  CreateDirectoryW(dir.c_str(), nullptr);
  return dir + L"\\relaunch.log";
}

bool QueryProcessElevatedByPid(DWORD pid, bool* out_elevated) {
  if (pid == 0 || !out_elevated) {
    return false;
  }
  HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!proc) {
    if (GetLastError() == ERROR_ACCESS_DENIED && !IsCurrentProcessElevated()) {
      *out_elevated = true;
      return true;
    }
    return false;
  }
  HANDLE token = nullptr;
  BOOL opened = OpenProcessToken(proc, TOKEN_QUERY, &token);
  CloseHandle(proc);
  if (!opened || !token) {
    if (GetLastError() == ERROR_ACCESS_DENIED && !IsCurrentProcessElevated()) {
      *out_elevated = true;
      return true;
    }
    return false;
  }
  TOKEN_ELEVATION elevation{};
  DWORD size = 0;
  bool ok = GetTokenInformation(token, TokenElevation, &elevation,
                                sizeof(elevation), &size) != FALSE;
  CloseHandle(token);
  if (ok) {
    *out_elevated = (elevation.TokenIsElevated != 0);
  }
  return ok;
}

}  // namespace

bool IsCurrentProcessElevated() {
  static const bool cached = []() -> bool {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token) || !token) {
      return false;
    }
    TOKEN_ELEVATION elevation{};
    DWORD size = 0;
    bool elevated = false;
    if (GetTokenInformation(token, TokenElevation, &elevation,
                            sizeof(elevation), &size) != FALSE) {
      elevated = (elevation.TokenIsElevated != 0);
    }
    CloseHandle(token);
    return elevated;
  }();
  return cached;
}

bool LaunchUnelevated(const std::wstring& target,
                      const std::wstring& params,
                      const std::wstring& working_dir,
                      const std::wstring& verb,
                      int show_cmd) {
  if (target.empty()) {
    return false;
  }

  // If already standard user, or caller explicitly requests UAC ("runas"),
  // execute directly without downgrading.
  if (!IsCurrentProcessElevated() || EqualsIgnoreCase(verb, L"runas")) {
    return DirectShellExecute(target, params, working_dir, verb, show_cmd);
  }

  if (LaunchViaShellDispatch(target, params, working_dir, verb, show_cmd)) {
    return true;
  }

  if (LaunchViaExplorerToken(target, params, working_dir, verb, show_cmd)) {
    return true;
  }

  return DirectShellExecute(target, params, working_dir, verb, show_cmd);
}

RelaunchResult RelaunchSelfWithElevationEx(bool elevated,
                                           const std::wstring& extra_args) {
  RelaunchResult out{};
  const std::wstring exe_path = GetCurrentExePath();
  if (exe_path.empty()) {
    out.win32_error = ERROR_FILE_NOT_FOUND;
    LogRelaunchEvent("RelaunchSelfWithElevationEx: failed to resolve exe path");
    return out;
  }
  const std::wstring working_dir =
      std::filesystem::path(exe_path).parent_path().wstring();

  if (elevated) {
    SHELLEXECUTEINFOW sei{};
    sei.cbSize = sizeof(sei);
    sei.fMask = SEE_MASK_NOASYNC | SEE_MASK_NOCLOSEPROCESS;
    sei.lpVerb = L"runas";
    sei.lpFile = exe_path.c_str();
    sei.lpParameters = extra_args.empty() ? nullptr : extra_args.c_str();
    sei.lpDirectory = working_dir.empty() ? nullptr : working_dir.c_str();
    sei.nShow = SW_SHOWNORMAL;
    SetLastError(ERROR_SUCCESS);
    if (ShellExecuteExW(&sei) != FALSE) {
      out.launched = true;
      out.process_handle = sei.hProcess;
      char buf[160] = {};
      std::snprintf(buf, sizeof(buf),
                    "Relaunch(elevated=1): launched handle=%p",
                    sei.hProcess);
      LogRelaunchEvent(buf);
      return out;
    }
    out.win32_error = GetLastError();
    char buf[160] = {};
    std::snprintf(buf, sizeof(buf),
                  "Relaunch(elevated=1): ShellExecuteExW failed err=%lu",
                  out.win32_error);
    LogRelaunchEvent(buf);
    return out;
  }

  // De-elevated relaunch:
  // If current process is already standard user, launch directly with a
  // process handle so the caller can monitor early exit cleanly.
  if (!IsCurrentProcessElevated()) {
    std::wstring cmd = L"\"" + exe_path + L"\"";
    if (!extra_args.empty()) {
      cmd += L" " + extra_args;
    }
    std::vector<wchar_t> mutable_cmd(cmd.begin(), cmd.end());
    mutable_cmd.push_back(L'\0');
    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    SetLastError(ERROR_SUCCESS);
    if (CreateProcessW(exe_path.c_str(), mutable_cmd.data(), nullptr, nullptr,
                       FALSE, 0, nullptr,
                       working_dir.empty() ? nullptr : working_dir.c_str(), &si,
                       &pi)) {
      CloseHandle(pi.hThread);
      out.launched = true;
      out.process_handle = pi.hProcess;
      char buf[160] = {};
      std::snprintf(buf, sizeof(buf),
                    "Relaunch(elevated=0, standard-caller): launched pid=%lu",
                    pi.dwProcessId);
      LogRelaunchEvent(buf);
      return out;
    }
    out.win32_error = GetLastError();
    char buf[160] = {};
    std::snprintf(buf, sizeof(buf),
                  "Relaunch(elevated=0, standard-caller): CreateProcessW failed err=%lu",
                  out.win32_error);
    LogRelaunchEvent(buf);
    return out;
  }

  // Elevated caller requesting de-elevated relaunch: prefer Explorer primary
  // token first so we receive a monitorable process handle, then fall back to
  // Explorer IShellDispatch2 COM proxy. Never fall back to DirectShellExecute
  // here (which would inherit the elevated token).
  HANDLE proc_handle = nullptr;
  if (LaunchViaExplorerToken(exe_path, extra_args, working_dir, L"open",
                             SW_SHOWNORMAL, &proc_handle)) {
    out.launched = true;
    out.process_handle = proc_handle;
    LogRelaunchEvent("Relaunch(elevated=0): launched via Explorer token");
    return out;
  }
  if (LaunchViaShellDispatch(exe_path, extra_args, working_dir, L"open",
                             SW_SHOWNORMAL)) {
    out.launched = true;
    LogRelaunchEvent("Relaunch(elevated=0): launched via IShellDispatch2");
    return out;
  }
  out.win32_error = GetLastError();
  char buf[160] = {};
  std::snprintf(buf, sizeof(buf),
                "Relaunch(elevated=0): Explorer token & COM proxy both failed err=%lu",
                out.win32_error);
  LogRelaunchEvent(buf);
  return out;
}

bool RelaunchSelfWithElevation(bool elevated, const std::wstring& extra_args) {
  RelaunchResult res = RelaunchSelfWithElevationEx(elevated, extra_args);
  if (res.process_handle) {
    CloseHandle(res.process_handle);
  }
  return res.launched;
}

bool SendCopyDataToWindow(const wchar_t* window_title,
                          ULONG_PTR dw_data,
                          const std::string& payload,
                          HWND sender_hwnd,
                          DWORD timeout_ms) {
  if (!window_title || payload.empty()) {
    return false;
  }
  HWND target = FindWindowW(nullptr, window_title);
  if (!target || !IsWindow(target)) {
    return false;
  }
  COPYDATASTRUCT cds{};
  cds.dwData = dw_data;
  cds.cbData = static_cast<DWORD>(payload.size() + 1);
  cds.lpData = const_cast<char*>(payload.c_str());
  DWORD_PTR unused = 0;
  return SendMessageTimeoutW(target, WM_COPYDATA,
                             reinterpret_cast<WPARAM>(sender_hwnd),
                             reinterpret_cast<LPARAM>(&cds), SMTO_ABORTIFHUNG,
                             timeout_ms, &unused) != 0;
}

WindowElevationInfo QueryWindowElevationInfo(const wchar_t* window_title,
                                             UINT query_msg) {
  WindowElevationInfo info{};
  HWND target = window_title ? FindWindowW(nullptr, window_title) : nullptr;
  if (!target || !IsWindow(target)) {
    return info;
  }
  info.running = true;
  info.hwnd = target;
  GetWindowThreadProcessId(target, &info.pid);

  DWORD_PTR result = 0;
  if (SendMessageTimeoutW(target, query_msg, 0, 0, SMTO_ABORTIFHUNG, 350,
                          &result) != 0) {
    info.elevated = (result != 0);
    return info;
  }

  // Fallback if the target window is temporarily busy or an older build has not
  // whitelisted |query_msg|: inspect process elevation directly.
  if (GetLastError() == ERROR_ACCESS_DENIED && !IsCurrentProcessElevated()) {
    info.elevated = true;
    return info;
  }
  bool by_pid = false;
  if (QueryProcessElevatedByPid(info.pid, &by_pid)) {
    info.elevated = by_pid;
    return info;
  }
  info.elevated = IsCurrentProcessElevated();
  return info;
}

bool QueryWindowElevation(const wchar_t* window_title,
                          UINT query_msg,
                          bool* out_running) {
  WindowElevationInfo info = QueryWindowElevationInfo(window_title, query_msg);
  if (out_running) {
    *out_running = info.running;
  }
  return info.running ? info.elevated : false;
}

void LogRelaunchEvent(const std::string& message) {
  if (message.empty()) {
    return;
  }
  const std::wstring path = GetRelaunchLogPath();
  // Keep log bounded (~128 KB): truncate when oversized.
  WIN32_FILE_ATTRIBUTE_DATA attrs{};
  const bool reset =
      GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &attrs) &&
      attrs.nFileSizeLow > 128 * 1024;
  HANDLE file = CreateFileW(path.c_str(), FILE_APPEND_DATA,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                            reset ? CREATE_ALWAYS : OPEN_ALWAYS,
                            FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return;
  }
  SYSTEMTIME st{};
  GetLocalTime(&st);
  char prefix[128] = {};
  std::snprintf(prefix, sizeof(prefix),
                "[%04u-%02u-%02u %02u:%02u:%02u.%03u][pid=%lu][elev=%d] ",
                st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond,
                st.wMilliseconds, GetCurrentProcessId(),
                IsCurrentProcessElevated() ? 1 : 0);
  std::string line = std::string(prefix) + message + "\r\n";
  DWORD written = 0;
  WriteFile(file, line.data(), static_cast<DWORD>(line.size()), &written,
            nullptr);
  CloseHandle(file);
}

}  // namespace process_elevation
