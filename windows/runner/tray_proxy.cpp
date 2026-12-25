#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include "tray_proxy.h"

#include <psapi.h>
#include <shellapi.h>

#include <algorithm>
#include <cstring>
#include <cwctype>

namespace {

constexpr uint32_t kShellTraySignature = 0x34753423u;
constexpr UINT_PTR kTrayNotifyDebounceTimerId = 9101;
constexpr UINT_PTR kTrayZOrderGuardTimerId = 9102;
constexpr UINT_PTR kTrayDelayedResyncTimerId = 9103;
constexpr UINT kTrayZOrderGuardIntervalMs = 500;
constexpr ULONGLONG kSyntheticResyncWindowMs = 4500;

// Empirically verified Windows 10/11 x64 wire layout inside WM_COPYDATA
// (dwData == 1, lpData starts with dwSignature 0x34753423, dwMessage, then
// 32-bit handle NOTIFYICONDATAW with cbSize == 956 and szTip at offset 32).
#pragma pack(push, 1)
struct NotifyIconDataWire {
  uint32_t cbSize;            // off 0  (956 / 952 / 936 / 504 / 152)
  uint32_t hWnd;              // off 4  (sign-extended 32-bit HWND)
  uint32_t uID;               // off 8
  uint32_t uFlags;            // off 12
  uint32_t uCallbackMessage;  // off 16
  uint32_t hIcon;             // off 20 (sign-extended 32-bit HICON)
  wchar_t szTip[128];         // off 24 (256 bytes)
  uint32_t dwState;           // off 280
  uint32_t dwStateMask;       // off 284
  wchar_t szInfo[256];        // off 288 (512 bytes)
  uint32_t uVersion;          // off 800
  wchar_t szInfoTitle[64];    // off 804 (128 bytes)
  uint32_t dwInfoFlags;       // off 932
  GUID guidItem;              // off 936 (16 bytes)
  uint32_t hBalloonIcon;      // off 952 (4 bytes)
};

struct ShellTrayDataWire {
  uint32_t dwSignature;  // 0x34753423
  uint32_t dwMessage;    // NIM_ADD=0, NIM_MODIFY=1, NIM_DELETE=2, ...
  NotifyIconDataWire nid;
};

// Empirically verified Windows 10/11 x64 wire layout sent by
// shell32!Shell_NotifyIconGetRect via WM_COPYDATA (dwData == 3, cbData == 40):
//   dwMessage == 2 -> returns MAKELONG(width, height)  (int16_t each)
//   dwMessage == 1 -> returns MAKELONG(left, top)      (int16_t each)
// shell32 then computes right = left + width, bottom = top + height.
struct ShellTrayIconRectWire {
  uint32_t dwMagic;     // off 0:  0x34753423
  uint32_t dwMessage;   // off 4:  1 = (left, top), 2 = (width, height)
  uint32_t cbSize;      // off 8:  0x20 (32)
  uint32_t dwReserved;  // off 12: 0
  uint32_t hWnd;        // off 16: 32-bit handle
  uint32_t uID;         // off 20: icon uID
  GUID guidItem;        // off 24: 16-byte GUID
};
#pragma pack(pop)

static_assert(offsetof(ShellTrayDataWire, nid) == 8, "Unexpected nid offset");
static_assert(offsetof(ShellTrayDataWire, nid) +
                      offsetof(NotifyIconDataWire, szTip) ==
                  32,
              "Unexpected szTip offset");
static_assert(sizeof(ShellTrayIconRectWire) == 40,
              "Unexpected ShellTrayIconRectWire size");
static_assert(offsetof(ShellTrayIconRectWire, hWnd) == 16,
              "Unexpected ShellTrayIconRectWire hWnd offset");
static_assert(offsetof(ShellTrayIconRectWire, uID) == 20,
              "Unexpected ShellTrayIconRectWire uID offset");
static_assert(offsetof(ShellTrayIconRectWire, guidItem) == 24,
              "Unexpected ShellTrayIconRectWire guidItem offset");

using PhysicalToLogicalPointForPerMonitorDPIFn = BOOL(WINAPI*)(HWND, LPPOINT);

POINT ConvertPhysicalToTargetDpiPoint(HWND target_hwnd, POINT physical_pt) {
  POINT out = physical_pt;
  if (!target_hwnd || !IsWindow(target_hwnd)) {
    return out;
  }
  static const auto fn = []() -> PhysicalToLogicalPointForPerMonitorDPIFn {
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (!user32) return nullptr;
    return reinterpret_cast<PhysicalToLogicalPointForPerMonitorDPIFn>(
        GetProcAddress(user32, "PhysicalToLogicalPointForPerMonitorDPI"));
  }();
  if (fn) {
    POINT converted = physical_pt;
    if (fn(target_hwnd, &converted)) {
      out = converted;
    }
  }
  return out;
}

WORD PackSignedCoord16(LONG v) {
  const LONG clamped = std::clamp<LONG>(v, -32768, 32767);
  return static_cast<WORD>(static_cast<int16_t>(clamped));
}

void EnsureForegroundHandoff(HWND target_hwnd, DWORD target_pid) {
  if (target_pid != 0) {
    AllowSetForegroundWindow(target_pid);
  }
  if (!target_hwnd || !IsWindow(target_hwnd)) {
    return;
  }
  if (SetForegroundWindow(target_hwnd)) {
    return;
  }
  // When our taskbar window is WS_EX_NOACTIVATE, Windows foreground lock can
  // reject SetForegroundWindow from a non-foreground thread. Briefly attaching
  // to the current foreground thread allows clean focus handoff to the tray
  // app's owner window so TrackPopupMenuEx & custom popups anchor and dismiss
  // reliably.
  const HWND fg = GetForegroundWindow();
  const DWORD fg_tid = fg ? GetWindowThreadProcessId(fg, nullptr) : 0;
  const DWORD cur_tid = GetCurrentThreadId();
  if (fg_tid != 0 && fg_tid != cur_tid) {
    if (AttachThreadInput(cur_tid, fg_tid, TRUE)) {
      SetForegroundWindow(target_hwnd);
      AttachThreadInput(cur_tid, fg_tid, FALSE);
    }
  }
}

HWND WireHandleToHwnd(uint32_t raw) {
  return reinterpret_cast<HWND>(static_cast<uintptr_t>(raw));
}

HICON WireHandleToHicon(uint32_t raw) {
  return reinterpret_cast<HICON>(static_cast<uintptr_t>(raw));
}

HICON CloneTrayHicon(HICON raw_icon) {
  if (!raw_icon) return nullptr;
  HICON cloned = CopyIcon(raw_icon);
  if (cloned) return cloned;
  return static_cast<HICON>(CopyImage(raw_icon, IMAGE_ICON, 0, 0, 0));
}

std::wstring QueryExePathForHwnd(HWND hwnd) {
  if (!hwnd || !IsWindow(hwnd)) return {};
  DWORD pid = 0;
  GetWindowThreadProcessId(hwnd, &pid);
  if (pid == 0) return {};
  HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!proc) return {};
  wchar_t buf[MAX_PATH * 2] = {};
  DWORD len = ARRAYSIZE(buf);
  std::wstring out;
  if (QueryFullProcessImageNameW(proc, 0, buf, &len) && len > 0) {
    out.assign(buf, len);
  }
  CloseHandle(proc);
  return out;
}

bool EndsWithExplorerExe(const std::wstring& path) {
  static constexpr wchar_t kSuffix[] = L"\\explorer.exe";
  const size_t suffix_len = ARRAYSIZE(kSuffix) - 1;
  if (path.size() < suffix_len) return false;
  const size_t start = path.size() - suffix_len;
  for (size_t i = 0; i < suffix_len; ++i) {
    if (std::towlower(path[start + i]) != kSuffix[i]) {
      return false;
    }
  }
  return true;
}

bool IsZeroGuid(const GUID& g) {
  return g.Data1 == 0 && g.Data2 == 0 && g.Data3 == 0 && g.Data4[0] == 0 &&
         g.Data4[1] == 0 && g.Data4[2] == 0 && g.Data4[3] == 0 &&
         g.Data4[4] == 0 && g.Data4[5] == 0 && g.Data4[6] == 0 &&
         g.Data4[7] == 0;
}

bool GuidsEqual(const GUID& a, const GUID& b) {
  return std::memcmp(&a, &b, sizeof(GUID)) == 0;
}

std::wstring ToLowerW(std::wstring s) {
  for (auto& ch : s) {
    ch = static_cast<wchar_t>(std::towlower(ch));
  }
  return s;
}

std::wstring ExtractFileNameLower(const std::wstring& exe_path) {
  if (exe_path.empty()) return {};
  const size_t slash = exe_path.find_last_of(L"\\/");
  return ToLowerW(slash == std::wstring::npos ? exe_path
                                              : exe_path.substr(slash + 1));
}

// Well-known Windows shell tray icon GUIDs that belong on the main taskbar or
// Quick Settings / privacy indicators (never in the overflow icon grid).
constexpr GUID kGuidSystemVolume = {
    0x7820AE73, 0x23E3, 0x4229, {0x82, 0xC1, 0xE4, 0x1C, 0xB6, 0x7D, 0x5B, 0x9C}};
constexpr GUID kGuidSystemNetwork = {
    0x7820AE74, 0x23E3, 0x4229, {0x82, 0xC1, 0xE4, 0x1C, 0xB6, 0x7D, 0x5B, 0x9C}};
constexpr GUID kGuidSystemPower = {
    0x7820AE75, 0x23E3, 0x4229, {0x82, 0xC1, 0xE4, 0x1C, 0xB6, 0x7D, 0x5B, 0x9C}};
constexpr GUID kGuidSystemSafelyRemove = {
    0x7820AE78, 0x23E3, 0x4229, {0x82, 0xC1, 0xE4, 0x1C, 0xB6, 0x7D, 0x5B, 0x9C}};
constexpr GUID kGuidSystemActionCenter = {
    0x7820AE76, 0x23E3, 0x4229, {0x82, 0xC1, 0xE4, 0x1C, 0xB6, 0x7D, 0x5B, 0x9C}};
constexpr GUID kGuidSystemMicrophone = {
    0x7820AE81, 0x23E3, 0x4229, {0x82, 0xC1, 0xE4, 0x1C, 0xB6, 0x7D, 0x5B, 0x9C}};
constexpr GUID kGuidSystemLocation = {
    0x7820AE82, 0x23E3, 0x4229, {0x82, 0xC1, 0xE4, 0x1C, 0xB6, 0x7D, 0x5B, 0x9C}};

bool IsSafelyRemoveIcon(const TrayIconEntry& item) {
  if (item.has_guid && GuidsEqual(item.guid, kGuidSystemSafelyRemove)) {
    return true;
  }
  const std::wstring tip_low = ToLowerW(item.tooltip);
  return tip_low.find(L"安全删除") != std::wstring::npos ||
         tip_low.find(L"safely remove") != std::wstring::npos ||
         tip_low.find(L"eject") != std::wstring::npos;
}

bool ShouldFilterBuiltInSystemTrayIcon(const TrayIconEntry& item) {
  if (IsSafelyRemoveIcon(item)) {
    return false;
  }
  // Filter known Windows system GUIDs (Volume, Network, Power, Microphone,
  // Location, Action Center) and any GUID in Windows' reserved 0x7820AE7x/8x
  // shell notification range.
  if (item.has_guid) {
    if (GuidsEqual(item.guid, kGuidSystemVolume) ||
        GuidsEqual(item.guid, kGuidSystemNetwork) ||
        GuidsEqual(item.guid, kGuidSystemPower) ||
        GuidsEqual(item.guid, kGuidSystemActionCenter) ||
        GuidsEqual(item.guid, kGuidSystemMicrophone) ||
        GuidsEqual(item.guid, kGuidSystemLocation)) {
      return true;
    }
    if ((item.guid.Data1 & 0xFFFFFF00u) == 0x7820AE00u &&
        item.guid.Data2 == 0x23E3 && item.guid.Data3 == 0x4229) {
      return true;
    }
  }

  // Filter built-in Windows shell host processes (Explorer volume/mic/network/
  // power/privacy indicators, ShellExperienceHost, SystemSettingsBroker, etc.).
  const std::wstring fname = ExtractFileNameLower(item.exe_path);
  if (fname == L"explorer.exe" || fname == L"shellexperiencehost.exe" ||
      fname == L"shellhost.exe" || fname == L"systemsettingsbroker.exe" ||
      fname == L"sihost.exe" || fname == L"textinputhost.exe" ||
      fname == L"startmenuexperiencehost.exe" || fname == L"searchhost.exe" ||
      fname == L"sndvol.exe" || fname == L"audiodg.exe" ||
      fname == L"runtimebroker.exe" || fname == L"applicationframehost.exe") {
    return true;
  }

  // Also filter privacy/audio indicators by tooltip keywords when owned by
  // svchost.exe or unidentified system windows.
  if (fname.empty() || fname == L"svchost.exe" || fname == L"rundll32.exe") {
    const std::wstring tip_low = ToLowerW(item.tooltip);
    if (tip_low.find(L"麦克风") != std::wstring::npos ||
        tip_low.find(L"microphone") != std::wstring::npos ||
        tip_low.find(L"扬声器") != std::wstring::npos ||
        tip_low.find(L"音量") != std::wstring::npos ||
        tip_low.find(L"speakers") != std::wstring::npos ||
        tip_low.find(L"volume") != std::wstring::npos) {
      return true;
    }
  }

  return false;
}

std::wstring ExtractFriendlyBaseName(const std::wstring& exe_path) {
  if (exe_path.empty()) return {};
  const size_t slash = exe_path.find_last_of(L"\\/");
  std::wstring name =
      (slash == std::wstring::npos) ? exe_path : exe_path.substr(slash + 1);
  if (name.size() > 4) {
    std::wstring ext = name.substr(name.size() - 4);
    for (auto& ch : ext) ch = static_cast<wchar_t>(std::towlower(ch));
    if (ext == L".exe") {
      name.resize(name.size() - 4);
    }
  }
  return name;
}

}  // namespace

TrayProxy::~TrayProxy() {
  Stop();
}

HWND TrayProxy::FindRealExplorerTrayWnd(HWND exclude_hwnd) {
  const DWORD my_pid = GetCurrentProcessId();
  HWND fallback = nullptr;
  HWND cursor = nullptr;
  while ((cursor = FindWindowExW(nullptr, cursor, L"Shell_TrayWnd", nullptr)) !=
         nullptr) {
    if (cursor == exclude_hwnd) continue;
    DWORD pid = 0;
    GetWindowThreadProcessId(cursor, &pid);
    if (pid == my_pid) continue;
    const std::wstring exe = QueryExePathForHwnd(cursor);
    if (EndsWithExplorerExe(exe)) {
      return cursor;
    }
    if (!fallback) {
      fallback = cursor;
    }
  }
  return fallback;
}

bool TrayProxy::Start(HWND owner_hwnd, UINT notify_message) {
  if (proxy_hwnd_) {
    return true;
  }
  owner_hwnd_ = owner_hwnd;
  notify_message_ = notify_message;
  real_explorer_tray_ = FindRealExplorerTrayWnd(nullptr);

  HINSTANCE inst = GetModuleHandleW(nullptr);
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = &TrayProxy::StaticWndProc;
  wc.hInstance = inst;
  wc.lpszClassName = L"Shell_TrayWnd";
  class_atom_ = RegisterClassExW(&wc);

  // Initialize hidden proxy Shell_TrayWnd at Explorer's real taskbar rectangle
  // (never at (0, 0, 0, 0) top-of-screen!) so apps calling
  // GetWindowRect(FindWindowW(L"Shell_TrayWnd", NULL)) always see a bottom
  // taskbar even before TaskbarShell::LayoutFloatingWindow calls SyncBounds().
  int init_x = 0;
  int init_y = 0;
  int init_w = 0;
  int init_h = 0;
  RECT init_rc{};
  if (real_explorer_tray_ && IsWindow(real_explorer_tray_) &&
      GetWindowRect(real_explorer_tray_, &init_rc) &&
      (init_rc.right - init_rc.left) > 0 &&
      (init_rc.bottom - init_rc.top) > 0) {
    init_x = init_rc.left;
    init_y = init_rc.top;
    init_w = init_rc.right - init_rc.left;
    init_h = init_rc.bottom - init_rc.top;
    proxy_bounds_ = init_rc;
  } else {
    const int sw = GetSystemMetrics(SM_CXSCREEN);
    const int sh = GetSystemMetrics(SM_CYSCREEN);
    if (sw > 0 && sh > 48) {
      init_x = 0;
      init_y = sh - 48;
      init_w = sw;
      init_h = 48;
      proxy_bounds_ = RECT{init_x, init_y, sw, sh};
    }
  }

  // Place TOPMOST + hidden (no WS_VISIBLE) so shell32's
  // FindWindowW(L"Shell_TrayWnd", NULL) delivers Shell_NotifyIcon WM_COPYDATA
  // to us first, while we transparently forward to real_explorer_tray_.
  proxy_hwnd_ = CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, L"Shell_TrayWnd",
      L"", WS_POPUP, init_x, init_y, init_w, init_h, nullptr, nullptr, inst,
      this);
  if (!proxy_hwnd_) {
    return false;
  }

  // Allow elevated applications to send WM_COPYDATA icon updates to our proxy.
  ChangeWindowMessageFilterEx(proxy_hwnd_, WM_COPYDATA, MSGFLT_ALLOW, nullptr);

  // Immediately enforce #1 Shell_TrayWnd Z-order and keep guarding it on a
  // lightweight 500ms timer so Explorer raising its taskbar never cuts off
  // subsequent Shell_NotifyIcon messages.
  EnsureFrontOfExplorer();
  SetTimer(proxy_hwnd_, kTrayZOrderGuardTimerId, kTrayZOrderGuardIntervalMs,
           nullptr);

  // Ask already-running top-level and HWND_MESSAGE apps to re-register their
  // tray icons so our list populates immediately without waiting for restarts.
  BroadcastTaskbarCreated();
  return true;
}

void TrayProxy::Stop() {
  if (proxy_hwnd_) {
    KillTimer(proxy_hwnd_, kTrayNotifyDebounceTimerId);
    KillTimer(proxy_hwnd_, kTrayZOrderGuardTimerId);
    KillTimer(proxy_hwnd_, kTrayDelayedResyncTimerId);
    DestroyWindow(proxy_hwnd_);
    proxy_hwnd_ = nullptr;
  }
  synthetic_resync_until_ms_ = 0;
  for (auto& item : items_) {
    if (item.hicon) {
      DestroyIcon(item.hicon);
      item.hicon = nullptr;
    }
  }
  items_.clear();

  // Re-sync native Explorer tray cleanly after removing our proxy.
  if (real_explorer_tray_ && IsWindow(real_explorer_tray_)) {
    const UINT taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
    if (taskbar_created != 0) {
      SendNotifyMessageW(HWND_BROADCAST, taskbar_created, 0, 0);
    }
  }
}

bool TrayProxy::EnsureFront() {
  bool explorer_restarted = false;
  const bool at_front = EnsureFrontOfExplorer(&explorer_restarted);
  if (explorer_restarted && proxy_hwnd_) {
    SetTimer(proxy_hwnd_, kTrayDelayedResyncTimerId, 600, nullptr);
  }
  return at_front;
}

void TrayProxy::SyncBounds(const RECT& taskbar_rect) {
  if (!proxy_hwnd_ || !IsWindow(proxy_hwnd_)) {
    return;
  }
  const int w = taskbar_rect.right - taskbar_rect.left;
  const int h = taskbar_rect.bottom - taskbar_rect.top;
  if (w <= 0 || h <= 0) {
    return;
  }
  if (EqualRect(&proxy_bounds_, &taskbar_rect)) {
    return;
  }
  proxy_bounds_ = taskbar_rect;
  SetWindowPos(proxy_hwnd_, nullptr, taskbar_rect.left, taskbar_rect.top, w, h,
               SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER |
                   SWP_NOREDRAW);
}

void TrayProxy::RequestResync() {
  if (!proxy_hwnd_) return;
  BroadcastTaskbarCreated();
  NotifyChanged();
}

bool TrayProxy::EnsureFrontOfExplorer(bool* out_explorer_restarted) {
  if (out_explorer_restarted) {
    *out_explorer_restarted = false;
  }
  if (!proxy_hwnd_ || !IsWindow(proxy_hwnd_)) {
    return false;
  }

  const HWND prev_explorer = real_explorer_tray_;
  if (!real_explorer_tray_ || !IsWindow(real_explorer_tray_)) {
    real_explorer_tray_ = FindRealExplorerTrayWnd(proxy_hwnd_);
    if (out_explorer_restarted && real_explorer_tray_ &&
        prev_explorer != nullptr && real_explorer_tray_ != prev_explorer) {
      *out_explorer_restarted = true;
    }
  }

  if (FindWindowW(L"Shell_TrayWnd", nullptr) == proxy_hwnd_) {
    return true;
  }

  constexpr UINT kFlags =
      SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER;
  SetWindowPos(proxy_hwnd_, HWND_TOPMOST, 0, 0, 0, 0, kFlags);
  if (FindWindowW(L"Shell_TrayWnd", nullptr) == proxy_hwnd_) {
    return true;
  }

  // Fallback when Windows skips reordering an already-topmost hidden window:
  // briefly drop out of TOPMOST then re-insert at the head of the topmost band.
  SetWindowPos(proxy_hwnd_, HWND_NOTOPMOST, 0, 0, 0, 0, kFlags);
  SetWindowPos(proxy_hwnd_, HWND_TOPMOST, 0, 0, 0, 0, kFlags);
  return FindWindowW(L"Shell_TrayWnd", nullptr) == proxy_hwnd_;
}

void TrayProxy::BroadcastTaskbarCreated() {
  if (!proxy_hwnd_) return;
  EnsureFrontOfExplorer();

  const UINT taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
  if (taskbar_created == 0) {
    return;
  }

  synthetic_resync_until_ms_ = GetTickCount64() + kSyntheticResyncWindowMs;

  // 1. Standard top-level broadcast.
  SendNotifyMessageW(HWND_BROADCAST, taskbar_created, 0, 0);

  // 2. HWND_BROADCAST skips message-only (HWND_MESSAGE) windows by Win32 spec,
  // yet many modern frameworks (Qt, Electron/Chromium, Tauri/tray-icon, Go/C++)
  // host their tray callback on a message-only window. Post asynchronously to
  // non-shell message-only windows so they re-register too.
  const DWORD my_pid = GetCurrentProcessId();
  DWORD explorer_pid = 0;
  if (real_explorer_tray_ && IsWindow(real_explorer_tray_)) {
    GetWindowThreadProcessId(real_explorer_tray_, &explorer_pid);
  }
  HWND cursor = nullptr;
  for (int guard = 0; guard < 4096; ++guard) {
    cursor = FindWindowExW(HWND_MESSAGE, cursor, nullptr, nullptr);
    if (!cursor) break;
    DWORD pid = 0;
    GetWindowThreadProcessId(cursor, &pid);
    if (pid == 0 || pid == my_pid || (explorer_pid != 0 && pid == explorer_pid)) {
      continue;
    }
    PostMessageW(cursor, taskbar_created, 0, 0);
  }
}

std::vector<TrayIconEntry> TrayProxy::GetSnapshot() {
  PruneDeadItems();
  std::vector<TrayIconEntry> out;
  out.reserve(items_.size());
  for (const auto& item : items_) {
    if (item.hidden) continue;
    if (ShouldFilterBuiltInSystemTrayIcon(item)) continue;
    out.push_back(item);
  }
  return out;
}

bool TrayProxy::Interact(int64_t icon_id,
                         const std::string& action,
                         bool has_anchor,
                         POINT anchor_screen_pt,
                         bool has_tile_rect,
                         RECT tile_screen_rect,
                         bool* out_uipi_blocked) {
  if (out_uipi_blocked) *out_uipi_blocked = false;
  PruneDeadItems();

  TrayIconEntry* target = nullptr;
  for (auto& item : items_) {
    if (item.id == icon_id) {
      target = &item;
      break;
    }
  }
  if (!target || !target->owner_hwnd || !IsWindow(target->owner_hwnd)) {
    return false;
  }

  POINT pt{};
  if (has_anchor) {
    pt = anchor_screen_pt;
  } else {
    GetCursorPos(&pt);
  }

  // Record the exact on-screen rectangle of the interacted tray tile so
  // subsequent Shell_NotifyIconGetRect() calls from Electron / Tauri / Qt /
  // WPF / WinUI tray apps anchor their context menu right on our clicked icon
  // instead of Explorer's hidden/collapsed overflow window.
  if (has_tile_rect && (tile_screen_rect.right - tile_screen_rect.left) > 2 &&
      (tile_screen_rect.bottom - tile_screen_rect.top) > 2) {
    target->last_screen_rect = tile_screen_rect;
  } else {
    target->last_screen_rect = RECT{pt.x - 18, pt.y - 18, pt.x + 18, pt.y + 18};
  }
  target->last_rect_ms = GetTickCount64();

  DWORD target_pid = 0;
  GetWindowThreadProcessId(target->owner_hwnd, &target_pid);
  // Win32 tray contract: bring owner window to foreground before sending
  // WM_RBUTTONUP / WM_CONTEXTMENU so its popup menu auto-dismisses cleanly.
  EnsureForegroundHandoff(target->owner_hwnd, target_pid);

  const UINT cb = target->callback_msg;
  if (cb == 0) {
    // If this entry was discovered via NIM_MODIFY (no NIF_MESSAGE) from an
    // elevated process, surface UIPI guidance instead of silently failing.
    if (out_uipi_blocked &&
        !PostMessageW(target->owner_hwnd, WM_NULL, 0, 0) &&
        GetLastError() == ERROR_ACCESS_DENIED) {
      *out_uipi_blocked = true;
    }
    return false;
  }

  // Convert physical screen coordinates into the target window's DPI awareness
  // space so DPI-Unaware / System-DPI-Aware v4 tray apps do not double-scale
  // coordinates past screen bottom and wrap their popup menu to the top edge.
  const POINT cb_pt = ConvertPhysicalToTargetDpiPoint(target->owner_hwnd, pt);

  auto post_tray = [&](UINT mouse_msg) -> bool {
    WPARAM wp = 0;
    LPARAM lp = 0;
    if (target->version >= 4) {
      wp = MAKEWPARAM(PackSignedCoord16(cb_pt.x), PackSignedCoord16(cb_pt.y));
      lp = MAKELPARAM(static_cast<WORD>(mouse_msg),
                      static_cast<WORD>(target->uid));
    } else {
      wp = static_cast<WPARAM>(target->uid);
      lp = static_cast<LPARAM>(mouse_msg);
    }
    if (!PostMessageW(target->owner_hwnd, cb, wp, lp)) {
      if (GetLastError() == ERROR_ACCESS_DENIED && out_uipi_blocked) {
        *out_uipi_blocked = true;
      }
      return false;
    }
    return true;
  };

  if (action == "rightClick") {
    bool ok = post_tray(WM_RBUTTONDOWN);
    ok = post_tray(WM_RBUTTONUP) || ok;
    if (target->version >= 4) {
      post_tray(WM_CONTEXTMENU);
    }
    return ok;
  }

  if (action == "doubleClick") {
    bool ok = post_tray(WM_LBUTTONDBLCLK);
    ok = post_tray(WM_LBUTTONUP) || ok;
    if (target->version >= 4) {
      post_tray(NIN_SELECT);
    }
    return ok;
  }

  // Default: single left click
  bool ok = post_tray(WM_LBUTTONDOWN);
  ok = post_tray(WM_LBUTTONUP) || ok;
  if (target->version >= 4) {
    post_tray(NIN_SELECT);
  }
  return ok;
}

bool TrayProxy::TryHandleIconRectQuery(WPARAM wparam,
                                       const COPYDATASTRUCT* cds,
                                       LRESULT* out_result) {
  if (!cds || cds->dwData != 3 || !cds->lpData ||
      cds->cbData < sizeof(ShellTrayIconRectWire) || !out_result) {
    return false;
  }

  ShellTrayIconRectWire req{};
  std::memcpy(&req, cds->lpData, sizeof(req));
  if (req.dwMagic != kShellTraySignature ||
      (req.dwMessage != 1 && req.dwMessage != 2)) {
    return false;
  }

  HWND query_hwnd = WireHandleToHwnd(req.hWnd);
  if (!query_hwnd && wparam != 0) {
    query_hwnd = reinterpret_cast<HWND>(wparam);
  }
  const bool has_guid = !IsZeroGuid(req.guidItem);

  const TrayIconEntry* matched = nullptr;
  for (const auto& item : items_) {
    if (has_guid && item.has_guid && GuidsEqual(item.guid, req.guidItem)) {
      matched = &item;
      break;
    }
    if (query_hwnd && item.owner_hwnd == query_hwnd && item.uid == req.uID) {
      matched = &item;
      break;
    }
  }
  // Single-icon HWND fallback when callers omit uID or pass guid-only variants.
  if (!matched && query_hwnd) {
    const TrayIconEntry* candidate = nullptr;
    int count = 0;
    for (const auto& item : items_) {
      if (item.owner_hwnd == query_hwnd) {
        candidate = &item;
        ++count;
      }
    }
    if (count == 1) {
      matched = candidate;
    }
  }

  if (!matched || matched->last_rect_ms == 0) {
    return false;
  }
  const ULONGLONG now = GetTickCount64();
  // Only override Explorer's rect query when the user recently interacted with
  // this icon inside our Liquid Glass tray panel (within 12 seconds).
  if (now < matched->last_rect_ms || (now - matched->last_rect_ms) > 12000) {
    return false;
  }

  const RECT& rc = matched->last_screen_rect;
  const int w = std::max(1, static_cast<int>(rc.right - rc.left));
  const int h = std::max(1, static_cast<int>(rc.bottom - rc.top));
  if (req.dwMessage == 1) {
    *out_result = static_cast<LRESULT>(
        MAKELONG(PackSignedCoord16(rc.left), PackSignedCoord16(rc.top)));
    return true;
  }
  *out_result = static_cast<LRESULT>(
      MAKELONG(PackSignedCoord16(w), PackSignedCoord16(h)));
  return true;
}

LRESULT CALLBACK TrayProxy::StaticWndProc(HWND hwnd,
                                          UINT message,
                                          WPARAM wparam,
                                          LPARAM lparam) {
  TrayProxy* self = nullptr;
  if (message == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    self = static_cast<TrayProxy*>(cs->lpCreateParams);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
  } else {
    self = reinterpret_cast<TrayProxy*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  }
  if (self) {
    return self->HandleMessage(hwnd, message, wparam, lparam);
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

LRESULT TrayProxy::HandleMessage(HWND hwnd,
                                 UINT message,
                                 WPARAM wparam,
                                 LPARAM lparam) {
  if (message == WM_TIMER) {
    if (wparam == kTrayNotifyDebounceTimerId) {
      KillTimer(hwnd, kTrayNotifyDebounceTimerId);
      if (owner_hwnd_ && IsWindow(owner_hwnd_) && notify_message_ != 0) {
        PostMessageW(owner_hwnd_, notify_message_, 0, 0);
      }
      return 0;
    }
    if (wparam == kTrayZOrderGuardTimerId) {
      EnsureFront();
      return 0;
    }
    if (wparam == kTrayDelayedResyncTimerId) {
      KillTimer(hwnd, kTrayDelayedResyncTimerId);
      BroadcastTaskbarCreated();
      return 0;
    }
  }

  if (message == WM_COPYDATA) {
    const auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(lparam);

    // Intercept Shell_NotifyIconGetRect (dwData == 3) for icons recently
    // interacted with in our Liquid Glass tray panel so apps anchor their
    // context menu right onto our tile rather than Explorer's hidden tray.
    LRESULT rect_query_result = 0;
    if (TryHandleIconRectQuery(wparam, cds, &rect_query_result)) {
      return rect_query_result;
    }

    uint32_t tray_msg = UINT32_MAX;
    bool is_tray_notify = false;
    if (cds && cds->dwData == 1 && cds->lpData && cds->cbData >= 32) {
      uint32_t sig = 0;
      std::memcpy(&sig, cds->lpData, sizeof(sig));
      if (sig == kShellTraySignature) {
        std::memcpy(&tray_msg,
                    static_cast<const uint8_t*>(cds->lpData) + 4,
                    sizeof(tray_msg));
        is_tray_notify = true;
      }
    }

    // Transparently forward EVERY WM_COPYDATA to Explorer's genuine
    // Shell_TrayWnd FIRST so Explorer remains the authoritative source of
    // truth for which (HWND, uID) / GUID icons actually exist. Apps such as
    // Mister Download Manager periodically probe the shell with NIM_MODIFY /
    // NIM_ADD calls that Explorer rejects (returning FALSE); forwarding first
    // guarantees rejected probes never create phantom duplicate entries.
    if (!real_explorer_tray_ || !IsWindow(real_explorer_tray_)) {
      real_explorer_tray_ = FindRealExplorerTrayWnd(proxy_hwnd_);
    }

    bool fwd_sent = false;
    DWORD_PTR final_result = 0;
    if (real_explorer_tray_ && IsWindow(real_explorer_tray_)) {
      DWORD_PTR fwd_result = 0;
      if (SendMessageTimeoutW(real_explorer_tray_, WM_COPYDATA, wparam, lparam,
                              SMTO_ABORTIFHUNG | SMTO_NORMAL, 400,
                              &fwd_result)) {
        fwd_sent = true;
        final_result = fwd_result;

        // During our synthetic TaskbarCreated broadcast, Explorer never
        // crashed and still owns existing icons, so it rejects duplicate
        // NIM_ADD with FALSE (0). Convert that duplicate NIM_ADD into a
        // NIM_MODIFY refresh for Explorer so Explorer preserves pinned order
        // AND the calling app gets TRUE to proceed with NIM_SETVERSION/MODIFY.
        if (fwd_result == 0 && is_tray_notify && tray_msg == NIM_ADD &&
            GetTickCount64() <= synthetic_resync_until_ms_ &&
            cds->cbData <= 65536) {
          std::vector<uint8_t> mod_buf(
              static_cast<const uint8_t*>(cds->lpData),
              static_cast<const uint8_t*>(cds->lpData) + cds->cbData);
          const uint32_t mod_msg = NIM_MODIFY;
          std::memcpy(mod_buf.data() + 4, &mod_msg, sizeof(mod_msg));
          COPYDATASTRUCT mod_cds{};
          mod_cds.dwData = cds->dwData;
          mod_cds.cbData = cds->cbData;
          mod_cds.lpData = mod_buf.data();
          DWORD_PTR mod_result = 0;
          if (SendMessageTimeoutW(real_explorer_tray_, WM_COPYDATA, wparam,
                                  reinterpret_cast<LPARAM>(&mod_cds),
                                  SMTO_ABORTIFHUNG | SMTO_NORMAL, 400,
                                  &mod_result) &&
              mod_result != 0) {
            final_result = mod_result;
          }
        }
      }
    }

    if (is_tray_notify) {
      // Always apply NIM_DELETE and NIM_SETVERSION even if Explorer returned 0
      // during a synthetic resync so NOTIFYICON_VERSION_4 state is never lost.
      const bool should_apply = (tray_msg == NIM_DELETE) ||
                                (tray_msg == NIM_SETVERSION) || !fwd_sent ||
                                (final_result != 0);
      if (should_apply) {
        HandleTrayCopyData(cds, fwd_sent && final_result != 0);
      }
    }

    return fwd_sent ? static_cast<LRESULT>(final_result) : TRUE;
  }

  // Since proxy_hwnd_ stays pinned at Z-order #1 for Shell_TrayWnd, forward
  // shell control commands (WM_COMMAND / WM_USER..0xBFFF) transparently to
  // Explorer so third-party shell utilities continue working normally.
  if (message == WM_COMMAND || (message >= WM_USER && message < 0xC000)) {
    if (!real_explorer_tray_ || !IsWindow(real_explorer_tray_)) {
      real_explorer_tray_ = FindRealExplorerTrayWnd(proxy_hwnd_);
    }
    if (real_explorer_tray_ && IsWindow(real_explorer_tray_)) {
      DWORD_PTR fwd_result = 0;
      if (SendMessageTimeoutW(real_explorer_tray_, message, wparam, lparam,
                              SMTO_ABORTIFHUNG | SMTO_NORMAL, 250,
                              &fwd_result)) {
        return static_cast<LRESULT>(fwd_result);
      }
    }
  }

  return DefWindowProcW(hwnd, message, wparam, lparam);
}

void TrayProxy::HandleTrayCopyData(const COPYDATASTRUCT* cds,
                                   bool explorer_confirmed) {
  if (!cds || !cds->lpData || cds->cbData < 32) {
    return;
  }

  uint32_t sig = 0;
  uint32_t msg = 0;
  std::memcpy(&sig, cds->lpData, sizeof(sig));
  std::memcpy(&msg, static_cast<const uint8_t*>(cds->lpData) + 4, sizeof(msg));
  if (sig != kShellTraySignature) {
    return;
  }

  NotifyIconDataWire nid{};
  const size_t available = static_cast<size_t>(cds->cbData) - 8u;
  const size_t to_copy = std::min(available, sizeof(NotifyIconDataWire));
  std::memcpy(&nid, static_cast<const uint8_t*>(cds->lpData) + 8, to_copy);
  const size_t effective_size =
      (nid.cbSize >= 24u && nid.cbSize <= to_copy) ? nid.cbSize : to_copy;

  const HWND target_hwnd = WireHandleToHwnd(nid.hWnd);
  const bool has_guid = (nid.uFlags & NIF_GUID) != 0 &&
                        effective_size >= offsetof(NotifyIconDataWire, hBalloonIcon) &&
                        !IsZeroGuid(nid.guidItem);

  if (!target_hwnd && !has_guid) {
    return;
  }
  // Never list our own process's windows in the tray panel.
  if (target_hwnd) {
    DWORD pid = 0;
    GetWindowThreadProcessId(target_hwnd, &pid);
    if (pid == GetCurrentProcessId()) {
      return;
    }
  }

  auto find_item = [&]() -> std::vector<TrayIconEntry>::iterator {
    for (auto it = items_.begin(); it != items_.end(); ++it) {
      if (has_guid && it->has_guid && GuidsEqual(it->guid, nid.guidItem)) {
        return it;
      }
      if (target_hwnd && it->owner_hwnd == target_hwnd && it->uid == nid.uID) {
        return it;
      }
    }
    return items_.end();
  };

  if (msg == NIM_DELETE) {
    auto it = find_item();
    if (it != items_.end()) {
      if (it->hicon) {
        DestroyIcon(it->hicon);
      }
      items_.erase(it);
      NotifyChanged();
    }
    return;
  }

  if (msg == NIM_SETVERSION) {
    auto it = find_item();
    if (it == items_.end() && target_hwnd) {
      // Fallback: if an app owns exactly one tray icon under target_hwnd and
      // sent NIM_SETVERSION with a slightly different uID/GUID combination,
      // still record its callback protocol version.
      auto single = items_.end();
      int matches = 0;
      for (auto cur = items_.begin(); cur != items_.end(); ++cur) {
        if (cur->owner_hwnd == target_hwnd) {
          single = cur;
          ++matches;
        }
      }
      if (matches == 1) {
        it = single;
      }
    }
    if (it != items_.end() &&
        effective_size >= offsetof(NotifyIconDataWire, szInfoTitle)) {
      it->version = nid.uVersion;
    }
    return;
  }

  if (msg != NIM_ADD && msg != NIM_MODIFY) {
    return;
  }

  auto it = find_item();
  bool changed = false;
  if (it == items_.end()) {
    if (!target_hwnd) {
      return;
    }
    // Never create a brand-new phantom entry from a bare NIM_MODIFY existence
    // probe carrying no icon/tip/message/GUID flags (unless Explorer already
    // confirmed an existing real icon and it carries at least one field).
    const bool has_useful_flags =
        (nid.uFlags & (NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_GUID)) != 0;
    if (msg == NIM_MODIFY && !has_useful_flags && !explorer_confirmed) {
      return;
    }
    if (msg == NIM_MODIFY && nid.uFlags == 0) {
      return;
    }
    TrayIconEntry entry{};
    entry.id = next_id_++;
    entry.owner_hwnd = target_hwnd;
    entry.uid = nid.uID;
    entry.exe_path = QueryExePathForHwnd(target_hwnd);
    entry.tooltip = ExtractFriendlyBaseName(entry.exe_path);
    items_.push_back(std::move(entry));
    it = std::prev(items_.end());
    changed = true;
  }

  if (target_hwnd) {
    it->owner_hwnd = target_hwnd;
  }
  if (!has_guid || nid.uID != 0 || it->uid == 0) {
    it->uid = nid.uID;
  }
  if (has_guid) {
    it->guid = nid.guidItem;
    it->has_guid = true;
  }
  if (msg == NIM_ADD && (nid.uFlags & NIF_STATE) == 0) {
    if (it->hidden) {
      it->hidden = false;
      changed = true;
    }
  }
  if ((nid.uFlags & NIF_MESSAGE) != 0) {
    if (it->callback_msg != nid.uCallbackMessage) {
      it->callback_msg = nid.uCallbackMessage;
      changed = true;
    }
  }
  if ((nid.uFlags & NIF_TIP) != 0 &&
      effective_size >= offsetof(NotifyIconDataWire, szTip) + sizeof(wchar_t)) {
    const size_t max_chars = std::min<size_t>(
        127, (effective_size - offsetof(NotifyIconDataWire, szTip)) /
                 sizeof(wchar_t));
    std::wstring tip(nid.szTip, wcsnlen(nid.szTip, max_chars));
    if (!tip.empty() && it->tooltip != tip) {
      it->tooltip = std::move(tip);
      changed = true;
    }
  }
  if ((nid.uFlags & NIF_STATE) != 0 &&
      effective_size >= offsetof(NotifyIconDataWire, szInfo)) {
    if ((nid.dwStateMask & NIS_HIDDEN) != 0) {
      const bool next_hidden = (nid.dwState & NIS_HIDDEN) != 0;
      if (it->hidden != next_hidden) {
        it->hidden = next_hidden;
        changed = true;
      }
    }
  }
  if ((nid.uFlags & NIF_ICON) != 0) {
    HICON raw_icon = WireHandleToHicon(nid.hIcon);
    if (raw_icon) {
      HICON cloned = CloneTrayHicon(raw_icon);
      if (cloned) {
        if (it->hicon) {
          DestroyIcon(it->hicon);
        }
        it->hicon = cloned;
        it->icon_generation = next_icon_gen_++;
        changed = true;
      }
    }
  }
  if (it->exe_path.empty() && it->owner_hwnd) {
    it->exe_path = QueryExePathForHwnd(it->owner_hwnd);
  }
  if (it->tooltip.empty()) {
    it->tooltip = ExtractFriendlyBaseName(it->exe_path);
  }
  if (changed) {
    NotifyChanged();
  }
}

void TrayProxy::PruneDeadItems() {
  bool removed = false;
  for (auto it = items_.begin(); it != items_.end();) {
    if (!it->owner_hwnd || !IsWindow(it->owner_hwnd)) {
      if (it->hicon) {
        DestroyIcon(it->hicon);
      }
      it = items_.erase(it);
      removed = true;
    } else {
      ++it;
    }
  }
  if (removed) {
    NotifyChanged();
  }
}

void TrayProxy::NotifyChanged() {
  if (proxy_hwnd_) {
    SetTimer(proxy_hwnd_, kTrayNotifyDebounceTimerId, 75, nullptr);
  }
}
