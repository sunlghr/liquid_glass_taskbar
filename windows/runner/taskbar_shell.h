#ifndef RUNNER_TASKBAR_SHELL_H_
#define RUNNER_TASKBAR_SHELL_H_

#include <dwmapi.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>
#include <flutter_texture_registrar.h>
#include <windows.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <array>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "desktop_capture.h"
#include "everything_search.h"
#include "json_value.h"
#include "shell_panels.h"
#include "taskbar_tooltip.h"
#include "tray_proxy.h"

class TaskbarShell {
 public:
  static constexpr UINT_PTR kWinEventTimerId = 4001;
  static constexpr UINT_PTR kFlyoutRepositionTimerId = 4002;
  static constexpr UINT_PTR kOverflowKeyTimerId = 4003;
  static constexpr UINT_PTR kOverflowWatchTimerId = 4005;
  static constexpr UINT_PTR kFullscreenCheckTimerId = 4006;
  static constexpr UINT_PTR kOverlayRevealTimerId = 4007;
  static constexpr UINT_PTR kOverlayCloseFallbackTimerId = 4008;
  static constexpr UINT_PTR kOverlayRevealPresentTimerId = 4009;
  static constexpr UINT_PTR kStartMenuRescanTimerId = 4010;
  static constexpr UINT_PTR kDockCheckTimerId = 4011;
  static constexpr UINT_PTR kDockMorphFallbackTimerId = 4012;
  static constexpr UINT_PTR kDockDragReleaseTimerId = 4013;
  static constexpr double kMorphElasticHeadroomLogical = 10.0;

  static constexpr UINT kWmOverflowFallback = WM_APP + 12;
  static constexpr UINT kWmStatusUpdated = WM_APP + 13;
  static constexpr UINT kWmDismissContextMenu = WM_APP + 14;
  static constexpr UINT kWmGlobalHotkey = WM_APP + 15;
  static constexpr UINT kWmControlCenterUpdated = WM_APP + 16;
  static constexpr UINT kWmStartAppsUpdated = WM_APP + 17;
  static constexpr UINT kWmTrayIconsUpdated = WM_APP + 18;
  static constexpr UINT kWmRevealFrameReady = WM_APP + 19;
  static constexpr UINT kWmSearchResultsUpdated = WM_APP + 20;
  static constexpr UINT kWmQueryElevated = WM_APP + 21;
  static constexpr UINT kWmFirstFrameReady = WM_APP + 22;
  static constexpr UINT kWmCaptureBackendChanged = WM_APP + 23;
  static constexpr UINT kWmQueryCaptureMode = WM_APP + 24;
  static constexpr UINT kWmShellNotify = WM_APP + 25;
  static constexpr UINT kWmPackageCatalogChanged = WM_APP + 26;
  static constexpr UINT kWmHijackNativeStart = WM_APP + 27;

  static constexpr WPARAM kHotkeyWinX = 1;
  static constexpr WPARAM kHotkeyQuickSettings = 2;
  static constexpr WPARAM kHotkeyStartMenu = 3;
  static constexpr WPARAM kHotkeySearch = 4;
  static constexpr WPARAM kHotkeyLockWorkstation = 5;

  // Full headroom is sized per monitor in LayoutFloatingWindow so big Start
  // Menu presets (up to 900x800) fit without scaling down or side margins.
  // It stays fixed for the monitor lifetime, so opening ANY menu never resizes
  // the Win32 HWND or recreates the ANGLE/D3D11 SwapChain (zero flicker).
  static constexpr int kMenuHeadroomLogical = 640;
  static constexpr int kMenuHeadroomMaxLogical = 840;

  static constexpr ULONG_PTR kCopyDataConfig = 1;
  static constexpr ULONG_PTR kCopyDataCommand = 2;

  static constexpr wchar_t kTaskbarWindowTitle[] = L"Liquid Glass Bar";
  static constexpr wchar_t kSettingsWindowTitle[] =
      L"Liquid Glass Bar Settings";

  TaskbarShell() = default;
  ~TaskbarShell();

  TaskbarShell(const TaskbarShell&) = delete;
  TaskbarShell& operator=(const TaskbarShell&) = delete;

  bool Initialize(flutter::FlutterEngine* engine,
                  FlutterDesktopTextureRegistrarRef tex_registrar,
                  HWND hwnd,
                  DesktopCapture* capture);
  void Shutdown();

  // Positions the taskbar centered horizontally at the bottom of the primary
  // monitor and updates its Win32 clipping region and DXGI capture rect.
  void LayoutFloatingWindow(bool animate_or_repaint = true);

  // Timer and custom message handlers forwarded from FlutterWindow.
  void OnWinEventDebounceTimer();
  void OnFlyoutRepositionTimer();
  void OnOverflowKeyTimer();
  void OnOverflowWatchTimer();
  void OnFullscreenCheckTimer();
  void OnOverlayRevealTimer();
  void OnOverlayRevealPresentTimer();
  void OnOverlayCloseFallbackTimer();
  void OnStartMenuRescanTimer();
  void OnDockCheckTimer();
  void OnDockMorphFallbackTimer();
  void OnDockDragReleaseTimer();
  void OnWorkAreaChanged();
  void OnOverflowFallbackMessage();
  void OnStatusUpdatedMessage();
  void OnDismissContextMenuMessage();
  void OnGlobalHotkeyMessage(WPARAM hotkey_id);
  void OnHijackNativeStartMessage(HWND start_hwnd);
  void OnControlCenterUpdatedMessage();
  void OnStartAppsUpdatedMessage();
  void OnTrayIconsUpdatedMessage();
  void OnRevealFrameReadyMessage();
  void OnSearchResultsUpdatedMessage();
  void OnCaptureBackendChanged();
  void OnShellChangeNotifyMessage(WPARAM wparam, LPARAM lparam);
  void OnPackageCatalogChangedMessage();
  void OnSessionLockChanged(bool locked);
  void OnDisplayStateChanged(bool display_on);
  bool AllowWindowActivation() const { return overlay_allows_focus_; }

  // Handles WM_COPYDATA messages sent from the independent settings window.
  void OnCopyData(const COPYDATASTRUCT* cds);

  // Shared JSON persistence helpers under %LOCALAPPDATA%\LiquidGlassTaskbar.
  static std::string LoadConfigJson();
  static bool SaveConfigJson(const std::string& json);

  // Windows logon auto-start management (Registry Run key or Task Scheduler
  // ONLOGON task for earlier launch, optionally with HighestAvailable run
  // level so UAC prompts are skipped at logon).
  static flutter::EncodableMap QueryStartupStatus();
  static flutter::EncodableMap ApplyStartupSettings(bool enabled,
                                                    bool use_scheduled_task,
                                                    bool run_elevated = false);

  // Installs process-wide crash/terminate handlers (dump + native taskbar
  // restore) early during startup.
  static void InstallCrashHandlers();

  // Ensures the native Windows taskbar is always visible again on exit/crash.
  // When |force| is true, restores Shell_TrayWnd even if called from a
  // separate process (such as --uninstall or --installer).
  static void RestoreNativeTaskbar(bool force = false);

  // Suppresses restoring the native Windows taskbar during a seamless
  // in-place elevation/de-elevation handoff (--replace-running).
  static bool ShouldSuppressRestoreOnExit();
  static void SetSuppressRestoreOnExit(bool suppress);

 private:
  static constexpr int kIconAtlasCols = 16;
  static constexpr int kIconAtlasRows = 16;
  static constexpr int kIconAtlasMaxSlots = kIconAtlasCols * kIconAtlasRows;
  static constexpr int kIconCellSize = 64;
  static constexpr int kIconInnerSize = 60;
  static constexpr int kIconInnerPad = 2;
  static constexpr int kIconAtlasWidth = kIconAtlasCols * kIconCellSize;
  static constexpr int kIconAtlasHeight = kIconAtlasRows * kIconCellSize;
  static constexpr int kStartMenuAtlasCols = 24;
  static constexpr int kStartMenuAtlasRows = 24;
  static constexpr int kStartMenuAtlasMaxSlots =
      kStartMenuAtlasCols * kStartMenuAtlasRows;
  static constexpr int kStartMenuAtlasWidth =
      kStartMenuAtlasCols * kIconCellSize;
  static constexpr int kStartMenuAtlasHeight =
      kStartMenuAtlasRows * kIconCellSize;
  static constexpr size_t kIconAtlasPoolSize = 4;

  struct AtlasFrameBuffer {
    std::vector<uint8_t> pixels;
    size_t width = 0;
    size_t height = 0;
  };

  struct IconAtlasSharedState;

  struct IconAtlasSlot {
    IconAtlasSharedState* owner = nullptr;
    std::shared_ptr<IconAtlasSharedState> self_pin;
    std::shared_ptr<const AtlasFrameBuffer> keep_alive;
    FlutterDesktopPixelBuffer descriptor{};
    bool in_use = false;
  };

  struct IconAtlasSharedState {
    std::mutex mutex;
    std::shared_ptr<const AtlasFrameBuffer> latest_frame;
    std::array<IconAtlasSlot, kIconAtlasPoolSize> pool{};
    std::atomic<bool> shutting_down{false};
    bool alive = true;
  };

  struct CachedIcon {
    HICON icon_handle = nullptr;
    int slot_index = -1;
    ULONGLONG last_check_ms = 0;
  };

  struct CachedWindowMeta {
    std::wstring exe_path;
    std::wstring exe_lower;
    std::wstring aumid_lower;
    std::wstring group_key;
  };

  struct PinnedAppEntry {
    std::wstring exe_path;
    std::wstring exe_lower;
    std::wstring aumid;
    std::wstring aumid_lower;
    std::wstring shortcut_path;
    std::wstring display_name;
    int64_t slot_key = 0;
    int icon_slot = -1;
  };

  // Start Menu pins are fully independent from taskbar pins: an ordered list
  // of top-level entries that are either a single app or an Android-style
  // folder holding one or more apps.
  struct StartPinnedEntry {
    bool is_folder = false;
    PinnedAppEntry app;                    // valid when !is_folder
    std::wstring folder_id;                // valid when is_folder
    std::wstring folder_name;              // valid when is_folder
    std::vector<PinnedAppEntry> children;  // valid when is_folder
  };

  struct StartMenuAtlasSlotInfo {
    int slot = -1;
    uint64_t thumb_id = 0;
  };

  struct CachedSystemStatus {
    double volume = 0.7;
    bool muted = false;
    bool network_connected = true;
    std::string network_type = "wifi";  // "ethernet", "wifi", "none"
    bool update_pending = false;
  };

  struct ThumbnailSlotRequest {
    HWND hwnd = nullptr;
    double left = 0.0;
    double top = 0.0;
    double width = 0.0;
    double height = 0.0;
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  flutter::EncodableMap BuildBackdropMetricsMap() const;
  flutter::EncodableList EnumerateRunningWindows();
  flutter::EncodableMap QuerySystemStatus();

  void ApplyLayoutConfigFromJson(const std::string& json,
                                 bool apply_native_taskbar_toggle);
  void SetNativeTaskbarHidden(bool hidden);
  void SetExcludeFromCapture(bool exclude);
  void ApplyWindowRegion(int width_px,
                         int total_height_px,
                         double dpr,
                         bool bar_only = false,
                         bool redraw = false);
  void RefreshWindowRegion(bool bar_only = false, bool redraw = false);
  bool ComputeActiveOverlayClientRect(int* out_exclude_bottom_px,
                                      RECT* out_rect,
                                      bool expand_full_strip) const;
  uint64_t CaptureSnapshotForActiveOverlay(bool had_previous_overlay,
                                           bool capture_full_strip = false);
  void SetContextMenuRegion(double left_logical,
                            double top_logical,
                            double width_logical,
                            double height_logical,
                            double radius_logical);
  void SetOverlayPanelRegion(
      double left_logical,
      double bottom_offset_logical,
      double width_logical,
      double height_logical,
      double radius_logical,
      double required_headroom_logical,
      bool allow_focus,
      bool capture_full_strip,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void ScheduleNextFrameReveal(uint64_t target_generation);
  void CommitPendingReveals();
  void ClearContextMenuRegion(bool restore_fullscreen_focus = false);
  void PrepareOverlayDismissForAction();
  void ResetWinKeyTracking();
  void SetVolumePopupRegion(double left_logical,
                            double bottom_offset_logical,
                            double width_logical,
                            double height_logical,
                            double radius_logical);
  void ClearVolumePopupRegion();
  void InstallContextMenuDismissHooks();
  void UninstallContextMenuDismissHooks();
  void InstallGlobalHotkeyHook();
  void UninstallGlobalHotkeyHook();
  void ExecuteWinXAction(const std::string& action);
  static LRESULT CALLBACK ContextMenuMouseProc(int code,
                                               WPARAM wparam,
                                               LPARAM lparam);
  static LRESULT CALLBACK ContextMenuKeyProc(int code,
                                             WPARAM wparam,
                                             LPARAM lparam);
  static LRESULT CALLBACK GlobalHotkeyProc(int code,
                                           WPARAM wparam,
                                           LPARAM lparam);

  void InstallFlyoutLocationHook();
  void UninstallFlyoutLocationHook();
  bool AlignFlyoutWindowNow(HWND target, const std::string& action);

  bool ClientLogicalToScreen(double logical_x,
                             int* out_screen_x,
                             int* out_bar_top_y,
                             double* out_dpr = nullptr) const;
  void GuardTrayContextMenuPosition(HWND hwnd);
  void ShowHoverTooltip(const std::string& utf8_text,
                        double anchor_x_logical,
                        bool is_dark,
                        bool has_anchor_y = false,
                        double anchor_y_logical = 0.0);
  void OpenSettingsWindow();

  bool IsFullscreenAppActive() const;
  bool IsWindowFullscreenOnMonitor(HWND hwnd,
                                   const RECT& frame,
                                   const RECT& rc_monitor,
                                   const RECT& rc_work) const;
  void RevealFromFullscreenForHotkey(WPARAM hotkey_id);
  void UpdateFullscreenAutoHide();
  double CurrentBottomZoneLogical() const;
  double CurrentVisualBarTopFromBottomLogical() const;
  bool IsWindowAtHomePosition() const;
  bool IsAnyWindowMaximizedOrSnappedOnBarMonitor(
      HWND* out_trigger_hwnd = nullptr,
      bool* out_deferred_for_drag = nullptr) const;
  bool IsWindowBeingDraggedOrResized(HWND hwnd) const;
  void ArmDockDragReleaseWatch();
  flutter::EncodableMap BuildDockStateMap(bool immediate = false) const;
  void EmitDockState(bool immediate = false);
  void UpdateDockState(bool immediate = false, bool force_emit = false);
  void SetDockMorphActive(bool active);
  void ScheduleDockCheck(UINT delay_ms = 35);
  void SyncLocationChangeHook();
  bool IsTrayOverflowVisible() const;
  void ToggleNativeTrayOverflow(bool has_anchor,
                                int anchor_screen_x,
                                int bar_top_screen_y);
  void PreAlignFlyoutWindow(HWND target,
                            int anchor_screen_x,
                            int bar_top_screen_y) const;
  void SnapshotVisibleFlyouts();
  void ScheduleFlyoutReposition(const std::string& action,
                                int anchor_screen_x,
                                int bar_top_screen_y);
  HWND FindTargetFlyoutWindow(const std::string& action) const;

  void StartStatusWorker();
  void StopStatusWorker();
  void StatusWorkerLoop();
  void StartPanelWorker();
  void StopPanelWorker();
  void PanelWorkerLoop();
  void StartStartMenuWorker();
  void StopStartMenuWorker();
  void StartMenuWorkerLoop();
  void RegisterStartMenuWatchers();
  void UnregisterStartMenuWatchers();
  void ScheduleDebouncedStartMenuRescan();
  void QueueControlCenterRefresh();
  void QueueStartMenuScan(bool force_refresh = false);
  void QueueSetAudioDevice(const std::string& id);
  void QueueDisconnectWifi();
  void QueueSetWifiEnabled(bool enabled);
  void QueueSetBluetoothEnabled(bool enabled);
  void QueueSetClashMode(const std::string& mode);
  void SetUseLiquidTray(bool enabled);
  int EnsureTrayIconSlot(const TrayIconEntry& item);
  flutter::EncodableList QueryTrayIconsList();
  void UpdateCaptureActiveHeight();
  void QueueVolumeDelta(double delta);
  void QueueVolumeSet(double value);
  void QueueMuteToggle();

  bool InitIconAtlas();
  void ShutdownIconAtlas();
  void PublishIconAtlas();
  void ClearIconAtlasSlot(int slot_index);
  bool WriteIconAtlasCellIfChanged(int slot_index,
                                   const std::vector<uint8_t>& cell_rgba,
                                   bool is_new_slot);
  int AllocateIconAtlasSlot(int64_t hwnd_key);
  bool InitStartMenuAtlas();
  void ShutdownStartMenuAtlas();
  void PublishStartMenuAtlas();
  void ClearStartMenuAtlasSlot(int slot_index);
  bool WriteStartMenuAtlasCell(int slot_index,
                               const std::vector<uint8_t>& cell_rgba);
  int AllocateStartMenuAtlasSlot(const std::wstring& key);
  int EnsureWindowIconSlot(HWND target_hwnd);
  int EnsurePinnedAppIconSlot(PinnedAppEntry* entry);
  int EnsureStartPinnedIconSlot(const PinnedAppEntry& entry);
  static std::wstring StartPinIdentityKey(const PinnedAppEntry& pin);
  static std::wstring StartPinSlotKey(const PinnedAppEntry& pin);
  static bool PinnedAppMatchesIdentity(const PinnedAppEntry& pin,
                                       const std::wstring& exe_lower,
                                       const std::wstring& aumid_lower);
  static bool ParseStartPinnedAppJson(const lg_json::Value& value,
                                      PinnedAppEntry* out);
  static lg_json::Value MakeStartPinnedAppJson(const PinnedAppEntry& pin);
  void ReleaseStartPinnedIconSlot(const PinnedAppEntry& entry);
  void LoadStartPinnedEntries();
  void SaveStartPinnedEntries() const;
  bool IsStartPinned(const std::wstring& exe_lower,
                     const std::wstring& aumid_lower) const;
  bool StartPinApp(const PinnedAppEntry& entry);
  bool StartUnpinApp(const std::wstring& exe_lower,
                     const std::wstring& aumid_lower,
                     const std::wstring& shortcut_lower);
  bool ApplyStartPinnedLayoutJson(const std::string& json);
  flutter::EncodableMap BuildStartPinnedAppMap(PinnedAppEntry* entry);
  flutter::EncodableList BuildStartPinnedLayoutList();
  void PushStartMenuPayload();
  void ToggleShowDesktop();
  flutter::EncodableMap QueryControlCenterState();
  flutter::EncodableMap QueryStartMenuApps(bool force_refresh = false);
  flutter::EncodableMap BuildStartMenuPayload();
  void LoadPinnedApps();
  void SavePinnedApps() const;
  bool IsExePinned(const std::wstring& exe_lower) const;
  bool IsAppPinned(const std::wstring& exe_lower,
                   const std::wstring& aumid_lower) const;
  bool PinApp(int64_t hwnd_val,
              const std::string& exe_path_utf8,
              const std::string& fallback_title_utf8,
              const std::string& aumid_utf8 = "",
              const std::string& shortcut_path_utf8 = "");
  bool UnpinApp(int64_t hwnd_val,
                const std::string& exe_path_utf8,
                const std::string& aumid_utf8 = "");
  bool ActivateAppByAumid(const std::wstring& aumid);
  void LaunchStartApp(const std::string& aumid_utf8,
                      const std::string& shortcut_path_utf8,
                      const std::string& target_path_utf8,
                      const std::string& launch_type);
  void LaunchAppPath(const std::string& exe_path_utf8);
  void OpenWindowLocation(int64_t hwnd_val, const std::string& exe_path_utf8);
  bool RasterizeHiconToPrgba(HICON hicon,
                             int target_size,
                             std::vector<uint8_t>* out_pixels);

  static const FlutterDesktopPixelBuffer* CopyIconAtlasCallback(
      size_t width,
      size_t height,
      void* user_data);
  static void ReleaseIconAtlasCallback(void* context);
  static void UnregisterIconAtlasCallback(void* user_data);

  void UpdatePowerPauseState();
  void RegisterPowerAndSessionNotifications();
  void UnregisterPowerAndSessionNotifications();
  void InstallWinEventHooks();
  void UninstallWinEventHooks();
  static void CALLBACK WinEventProc(HWINEVENTHOOK hook,
                                    DWORD event,
                                    HWND hwnd,
                                    LONG id_object,
                                    LONG id_child,
                                    DWORD event_thread,
                                    DWORD event_time);

  void SendSystemShortcut(const std::string& action,
                          bool has_anchor,
                          double anchor_x_logical);
  void ActivateOrMinimizeWindow(int64_t hwnd_val);
  void ActivateWindowOnly(int64_t hwnd_val);
  void MinimizeTargetWindow(int64_t hwnd_val);
  void ToggleMaximizeTargetWindow(int64_t hwnd_val);
  void CloseTargetWindow(int64_t hwnd_val);
  void CloseTargetWindows(const std::vector<int64_t>& hwnds);
  void SyncWindowThumbnails(const std::vector<ThumbnailSlotRequest>& slots,
                            double opacity);
  void HideWindowThumbnails();
  void ClearWindowThumbnails();
  void OpenSystemUri(const std::string& uri);
  void LaunchNewInstanceForWindow(int64_t hwnd_val);
  void ShowWindowContextMenu(int64_t hwnd_val, double anchor_x_logical);
  void ShowTaskbarContextMenu(double anchor_x_logical);
  void ShowTrayContextMenu(const std::string& area, double anchor_x_logical);

  static TaskbarShell* active_instance_;

  flutter::FlutterEngine* engine_ = nullptr;
  HWND self_hwnd_ = nullptr;
  FlutterDesktopTextureRegistrarRef tex_registrar_ = nullptr;
  DesktopCapture* capture_ = nullptr;
  TaskbarTooltip tooltip_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  Microsoft::WRL::ComPtr<IWICImagingFactory> wic_factory_;

  // Single Raster-thread RGBA icon atlas texture (zero Flutter IO-thread PNG
  // decoding, preventing Flutter 3.50 Windows ANGLE concurrency issue #196618).
  int64_t icon_atlas_texture_id_ = -1;
  std::shared_ptr<IconAtlasSharedState> icon_atlas_state_;
  std::weak_ptr<IconAtlasSharedState>* icon_atlas_user_data_ = nullptr;
  std::vector<uint8_t> icon_atlas_pixels_;
  std::array<int64_t, kIconAtlasMaxSlots> icon_atlas_slot_hwnd_{};
  bool icon_atlas_dirty_ = false;

  std::vector<HWINEVENTHOOK> win_event_hooks_;
  HWINEVENTHOOK flyout_location_hook_ = nullptr;
  HHOOK context_menu_mouse_hook_ = nullptr;
  HHOOK context_menu_key_hook_ = nullptr;
  HHOOK global_hotkey_hook_ = nullptr;
  bool lwin_down_ = false;
  bool rwin_down_ = false;
  bool lwin_forwarded_ = false;
  bool rwin_forwarded_ = false;
  bool win_combo_used_ = false;
  bool win_combo_non_mod_ = false;
  DWORD swallowed_combo_vk_ = 0;
  ULONGLONG win_down_tick_ms_ = 0;
  ULONGLONG last_start_hotkey_ms_ = 0;
  ULONGLONG last_native_start_hijack_ms_ = 0;
  bool intercept_winx_ = true;
  bool intercept_quick_settings_ = true;
  bool intercept_start_menu_ = true;
  bool intercept_search_ = true;

  int active_headroom_logical_ = kMenuHeadroomLogical;
  bool context_menu_open_ = false;
  bool overlay_use_bottom_offset_ = false;
  bool overlay_allows_focus_ = false;
  std::vector<HWND> show_desktop_minimized_;
  HWND show_desktop_foreground_ = nullptr;
  double context_menu_left_logical_ = 0.0;
  double context_menu_top_logical_ = 0.0;
  double overlay_bottom_offset_logical_ = 0.0;
  double context_menu_width_logical_ = 0.0;
  double context_menu_height_logical_ = 0.0;
  double context_menu_radius_logical_ = 20.0;
  RECT context_menu_screen_rect_{};
  RECT bar_screen_rect_{};
  bool tray_rightclick_menu_active_ = false;
  DWORD tray_rightclick_pid_ = 0;
  ULONGLONG tray_rightclick_started_ms_ = 0;
  POINT tray_rightclick_anchor_pt_{};
  RECT tray_rightclick_tile_rect_{};
  HWND tray_rightclick_repositioned_hwnd_ = nullptr;

  uint64_t reveal_callback_seq_ = 0;
  uint64_t target_reveal_generation_ = 0;
  bool reveal_waiting_ = false;
  bool pending_overlay_reveal_ = false;
  bool pending_volume_reveal_ = false;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
      pending_overlay_result_;

  bool volume_popup_open_ = false;
  double volume_popup_left_logical_ = 0.0;
  double volume_popup_bottom_offset_logical_ = 0.0;
  double volume_popup_width_logical_ = 0.0;
  double volume_popup_height_logical_ = 0.0;
  double volume_popup_radius_logical_ = 22.0;
  HWND last_foreground_hwnd_ = nullptr;

  // Persistent stable ordering for running taskbar windows so focus switches
  // never reorder or shift icons.
  std::vector<HWND> ordered_windows_;
  std::unordered_map<std::wstring, HWND> last_known_app_hwnds_;
  std::unordered_map<std::wstring, HWND> group_last_active_hwnds_;
  std::unordered_map<HWND, HTHUMBNAIL> dwm_thumbnails_;
  std::vector<PinnedAppEntry> pinned_apps_;
  std::vector<StartPinnedEntry> start_pinned_entries_;
  std::unordered_map<std::wstring, int> start_pin_icon_slots_;
  int64_t next_start_folder_seq_ = 0;
  int64_t next_pinned_slot_key_ = 1000;
  HWND winx_locked_hwnd_ = nullptr;
  int winx_anchor_screen_x_ = 0;
  int winx_bar_top_screen_y_ = 0;

  // Dynamic layout and behavior settings synced from JSON config.
  bool native_taskbar_hidden_ = false;
  bool exclude_from_capture_ = true;
  bool align_system_flyouts_ = true;
  bool use_liquid_tray_ = true;
  bool auto_width_ = true;
  bool dock_on_maximize_ = true;
  bool is_docked_ = false;
  bool dock_morph_active_ = false;
  bool dock_check_pending_ = false;
  bool flyout_location_hook_wanted_ = false;
  HWND tracked_dock_trigger_hwnd_ = nullptr;
  HWND active_movesize_hwnd_ = nullptr;
  ULONGLONG active_movesize_since_ms_ = 0;
  HWND last_location_change_hwnd_ = nullptr;
  ULONGLONG last_location_change_ms_ = 0;
  int drag_release_poll_ticks_ = 0;
  double monitor_width_logical_ = 1920.0;
  double docked_bar_height_logical_ = 48.0;
  int docked_bar_height_px_ = 48;
  int home_x_px_ = 0;
  int home_y_px_ = 0;
  int custom_bar_width_logical_ = 1180;
  int base_bar_width_logical_ = 1280;
  int base_bar_height_logical_ = 58;
  double bar_corner_radius_logical_ = 22.0;
  int bottom_margin_logical_ = 10;

  // Flyout repositioning and overflow tray worker state.
  std::string pending_flyout_action_;
  int flyout_anchor_screen_x_ = 0;
  int flyout_bar_top_screen_y_ = 0;
  int flyout_attempts_ = 0;
  int flyout_stable_ticks_ = 0;
  HWND last_repositioned_flyout_ = nullptr;
  RECT last_applied_flyout_rect_{};
  std::unordered_set<int64_t> pre_flyout_hwnds_;

  std::atomic<bool> shutting_down_{false};
  std::atomic<bool> overflow_op_in_flight_{false};
  ULONGLONG last_overflow_toggle_ms_ = 0;
  bool last_tray_overflow_open_ = false;
  bool overflow_seen_open_ = false;
  int overflow_watch_ticks_ = 0;
  bool hidden_for_fullscreen_ = false;
  ULONGLONG fullscreen_hotkey_grace_until_ms_ = 0;
  HWND fullscreen_hotkey_return_hwnd_ = nullptr;
  std::thread overflow_thread_;

  // Background MTA worker for out-of-process audio & network COM polling.
  std::mutex status_mutex_;
  std::condition_variable status_cv_;
  CachedSystemStatus cached_status_{};
  double pending_volume_delta_ = 0.0;
  bool has_pending_volume_set_ = false;
  double pending_volume_set_ = 0.7;
  bool pending_mute_toggle_ = false;
  bool status_worker_stop_ = false;
  std::thread status_thread_;

  // Dedicated 24x24 (576-slot) Start Menu icon atlas decoupled from the 16x16
  // main taskbar atlas so large Start Menus never exhaust taskbar/tray slots.
  int64_t start_menu_atlas_texture_id_ = -1;
  std::shared_ptr<IconAtlasSharedState> start_menu_atlas_state_;
  std::weak_ptr<IconAtlasSharedState>* start_menu_atlas_user_data_ = nullptr;
  std::vector<uint8_t> start_menu_atlas_pixels_;
  std::array<std::wstring, kStartMenuAtlasMaxSlots> start_menu_atlas_slot_key_{};
  std::unordered_map<std::wstring, StartMenuAtlasSlotInfo>
      start_menu_icon_slots_;
  bool start_menu_atlas_dirty_ = false;

  std::unordered_map<int64_t, CachedIcon> icon_cache_;
  std::unordered_map<int64_t, CachedWindowMeta> window_meta_cache_;
  HPOWERNOTIFY power_notify_handle_ = nullptr;
  bool wts_registered_ = false;
  bool session_locked_ = false;
  bool display_off_ = false;
  std::atomic<bool> power_paused_{false};
  ULONG sh_notify_id_ = 0;
  int64_t start_menu_revision_ = 0;
  std::string cached_user_name_;
  std::string cached_avatar_path_;
  std::vector<flutter::EncodableMap> cached_start_apps_cache_;
  std::vector<flutter::EncodableMap> cached_recent_apps_cache_;
  ULONGLONG last_start_scan_ms_ = 0;

  // Dedicated off-thread MTA worker for Control Center (Core Audio / WLAN /
  // Radios / Clash) and WinRT PackageCatalog change notifications.
  std::mutex panel_mutex_;
  std::condition_variable panel_cv_;
  bool panel_worker_stop_ = false;
  std::shared_ptr<std::atomic<bool>> panel_shutdown_flag_;
  bool pending_cc_refresh_ = false;
  bool pending_disconnect_wifi_ = false;
  bool has_pending_wifi_toggle_ = false;
  bool pending_wifi_enabled_ = true;
  bool has_pending_bt_toggle_ = false;
  bool pending_bt_enabled_ = false;
  std::string pending_clash_mode_;
  shell_panels::ClashHotkeyConfig clash_hotkey_cfg_{};
  std::string pending_audio_device_id_;
  shell_panels::ControlCenterSnapshot cached_cc_snapshot_{};
  std::thread panel_thread_;

  // Dedicated STA (RO_INIT_SINGLETHREADED) worker for FOLDERID_AppsFolder
  // enumeration, Pinyin collation, and IShellItemImageFactory icon extraction.
  std::mutex start_menu_mutex_;
  std::condition_variable start_menu_cv_;
  bool start_menu_worker_stop_ = false;
  bool pending_start_scan_ = false;
  bool pending_start_force_refresh_ = false;
  std::atomic<bool> start_menu_scanning_{false};
  shell_panels::StartMenuScanResult staged_start_scan_{};
  bool has_staged_start_scan_ = false;
  std::thread start_menu_thread_;

  TrayProxy tray_proxy_;
  std::unordered_map<int64_t, std::pair<int, uint64_t>> tray_icon_slots_;
  int64_t next_tray_slot_key_ = 900000;

  EverythingSearch everything_search_;
  std::mutex search_result_mutex_;
  EverythingSearchResult staged_search_result_{};
  bool has_staged_search_result_ = false;
};

#endif  // RUNNER_TASKBAR_SHELL_H_
