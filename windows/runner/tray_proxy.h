#ifndef RUNNER_TRAY_PROXY_H_
#define RUNNER_TRAY_PROXY_H_

#include <windows.h>

#include <cstdint>
#include <string>
#include <vector>

struct TrayIconEntry {
  int64_t id = 0;
  HWND owner_hwnd = nullptr;
  UINT uid = 0;
  GUID guid{};
  bool has_guid = false;
  UINT callback_msg = 0;
  UINT version = 0;
  bool hidden = false;
  HICON hicon = nullptr;
  uint64_t icon_generation = 0;
  std::wstring tooltip;
  std::wstring exe_path;
  RECT last_screen_rect{};
  ULONGLONG last_rect_ms = 0;
};

/// Lightweight Shell_TrayWnd message proxy (ManagedShell / YASB / Zebar pattern)
/// that intercepts Shell_NotifyIcon WM_COPYDATA payloads, copies live HICONs
/// and tooltips for our Liquid Glass tray panel, and transparently forwards
/// every message to Explorer's real Shell_TrayWnd so native Windows tray state
/// remains 100% intact.
class TrayProxy {
 public:
  TrayProxy() = default;
  ~TrayProxy();

  TrayProxy(const TrayProxy&) = delete;
  TrayProxy& operator=(const TrayProxy&) = delete;

  /// Locates Explorer's genuine Shell_TrayWnd (never returning |exclude_hwnd|
  /// or any Shell_TrayWnd owned by the current process).
  static HWND FindRealExplorerTrayWnd(HWND exclude_hwnd = nullptr);

  bool Start(HWND owner_hwnd, UINT notify_message);
  void Stop();
  bool IsRunning() const { return proxy_hwnd_ != nullptr; }
  HWND GetProxyHwnd() const { return proxy_hwnd_; }

  /// Re-asserts our proxy Shell_TrayWnd ahead of Explorer's Shell_TrayWnd in
  /// Z-order so shell32!Shell_NotifyIcon always reaches us first.
  bool EnsureFront();

  /// Synchronizes the hidden proxy Shell_TrayWnd bounds with our real bottom
  /// taskbar screen rect so tray apps calling GetWindowRect(FindWindow("Shell_TrayWnd"))
  /// never mistake the taskbar for being docked at (0, 0, 0, 0) top-of-screen.
  void SyncBounds(const RECT& taskbar_rect);

  /// Re-asserts Z-order and asks running top-level + HWND_MESSAGE tray apps
  /// to re-register their notification icons without disturbing Explorer.
  void RequestResync();

  /// Removes dead-window entries and returns visible tray icons.
  std::vector<TrayIconEntry> GetSnapshot();

  /// Sends leftClick / doubleClick / rightClick callback to a tray icon owner.
  /// Records |tile_screen_rect| so subsequent Shell_NotifyIconGetRect queries
  /// resolve to the exact clicked tile on our Liquid Glass tray panel, and
  /// converts |anchor_screen_pt| to the target window's DPI coordinate space.
  /// Sets |out_uipi_blocked| to true when Windows UIPI blocks posting to an
  /// elevated target process.
  bool Interact(int64_t icon_id,
                const std::string& action,
                bool has_anchor,
                POINT anchor_screen_pt,
                bool has_tile_rect,
                RECT tile_screen_rect,
                bool* out_uipi_blocked);

 private:
  static LRESULT CALLBACK StaticWndProc(HWND hwnd,
                                        UINT message,
                                        WPARAM wparam,
                                        LPARAM lparam);
  LRESULT HandleMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam);
  bool TryHandleIconRectQuery(WPARAM wparam,
                              const COPYDATASTRUCT* cds,
                              LRESULT* out_result);
  bool EnsureFrontOfExplorer(bool* out_explorer_restarted = nullptr);
  void BroadcastTaskbarCreated();
  void HandleTrayCopyData(const COPYDATASTRUCT* cds, bool explorer_confirmed);
  void PruneDeadItems();
  void NotifyChanged();

  HWND owner_hwnd_ = nullptr;
  UINT notify_message_ = 0;
  HWND proxy_hwnd_ = nullptr;
  HWND real_explorer_tray_ = nullptr;
  ATOM class_atom_ = 0;
  int64_t next_id_ = 1;
  uint64_t next_icon_gen_ = 1;
  ULONGLONG synthetic_resync_until_ms_ = 0;
  RECT proxy_bounds_{};
  std::vector<TrayIconEntry> items_;
};

#endif  // RUNNER_TRAY_PROXY_H_
