#ifndef RUNNER_PROCESS_ELEVATION_H_
#define RUNNER_PROCESS_ELEVATION_H_

#include <windows.h>

#include <string>

namespace process_elevation {

// Returns true if the current process is running with an elevated
// (Administrator / High IL) token. Cached for the lifetime of the process.
bool IsCurrentProcessElevated();

// Launches a target (.exe, .lnk, document, folder, or URI such as
// ms-settings:...) at the standard user (Medium IL) level when the current
// process is elevated, preventing privilege bleed to child applications.
//
// Behaviour:
//  1. If the current process is not elevated, or |verb| is "runas", calls
//     ShellExecuteW directly.
//  2. Otherwise proxies ShellExecute through the running Medium-IL Explorer
//     desktop shell via IShellDispatch2 (supports .exe, .lnk, docs, URIs).
//  3. Falls back to CreateProcessWithTokenW using Explorer's primary token for
//     direct .exe targets if the shell COM proxy is unavailable.
//  4. Final fallback to direct ShellExecuteW so launches never silently fail.
bool LaunchUnelevated(const std::wstring& target,
                      const std::wstring& params = L"",
                      const std::wstring& working_dir = L"",
                      const std::wstring& verb = L"open",
                      int show_cmd = SW_SHOWNORMAL);

struct RelaunchResult {
  bool launched = false;
  DWORD win32_error = ERROR_SUCCESS;
  // Optional process handle for early-exit monitoring (caller must CloseHandle).
  HANDLE process_handle = nullptr;
};

struct WindowElevationInfo {
  bool running = false;
  bool elevated = false;
  HWND hwnd = nullptr;
  DWORD pid = 0;
};

// Relaunches the current executable with |extra_args| (typically
// L"--replace-running") either elevated via UAC ("runas") or unelevated via
// Explorer token / shell proxy, returning detailed launch status and an
// optional process handle for monitoring early crashes.
RelaunchResult RelaunchSelfWithElevationEx(
    bool elevated,
    const std::wstring& extra_args = L"--replace-running");

// Convenience wrapper returning whether relaunch succeeded.
bool RelaunchSelfWithElevation(
    bool elevated,
    const std::wstring& extra_args = L"--replace-running");

// Sends a WM_COPYDATA message to the running taskbar window identified by
// |window_title|. Works from Medium IL to High IL once the target window allows
// WM_COPYDATA via ChangeWindowMessageFilterEx.
bool SendCopyDataToWindow(const wchar_t* window_title,
                          ULONG_PTR dw_data,
                          const std::string& payload,
                          HWND sender_hwnd = nullptr,
                          DWORD timeout_ms = 500);

// Queries running state, HWND, PID, and elevation of the window identified by
// |window_title|. When not running, sets running = false and elevated = false.
WindowElevationInfo QueryWindowElevationInfo(const wchar_t* window_title,
                                             UINT query_msg);

// Legacy convenience wrapper.
bool QueryWindowElevation(const wchar_t* window_title,
                          UINT query_msg,
                          bool* out_running = nullptr);

// Appends a timestamped diagnostic line to %LOCALAPPDATA%\LiquidGlassTaskbar\relaunch.log.
void LogRelaunchEvent(const std::string& message);

}  // namespace process_elevation

#endif  // RUNNER_PROCESS_ELEVATION_H_
