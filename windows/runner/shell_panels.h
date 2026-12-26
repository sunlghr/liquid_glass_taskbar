#ifndef RUNNER_SHELL_PANELS_H_
#define RUNNER_SHELL_PANELS_H_

#include <windows.h>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

struct IWICImagingFactory;

namespace shell_panels {

struct AudioDeviceInfo {
  std::wstring id;
  std::wstring name;
  bool is_default = false;
};

struct ControlCenterSnapshot {
  std::vector<AudioDeviceInfo> audio_devices;
  bool ethernet_connected = false;
  bool wifi_available = false;
  bool wifi_radio_on = false;
  bool wifi_connected = false;
  std::wstring wifi_ssid;
  int wifi_signal = 0;
  bool bluetooth_available = false;
  bool bluetooth_on = false;
  bool clash_connected = false;
  std::string clash_mode;  // "rule", "global", "direct", or ""
  bool has_battery = false;
  int battery_percent = 100;
  bool ac_online = true;
};

struct ClashHotkeyConfig {
  bool enabled = true;
  std::string rule_hotkey;    // Empty => auto-read from Clash Verge / FlClash
  std::string global_hotkey;  // Empty => auto-read from Clash Verge / FlClash
  std::string direct_hotkey;  // Empty => auto-read from Clash Verge / FlClash
  std::string cycle_hotkey;   // Empty => auto-read FlClash HotAction.mode
};

struct ClashVergeHotkeyInfo {
  bool clash_running = false;
  bool global_hotkey_enabled = false;
  bool uipi_blocked = false;
  std::string client_name;  // "Clash Verge", "FlClash", or ""
  std::string rule_hotkey;
  std::string global_hotkey;
  std::string direct_hotkey;
  std::string cycle_hotkey;
};

struct StartMenuAppEntry {
  std::wstring id;                  // Canonical unique id (AUMID or fallback)
  std::wstring aumid;               // System.AppUserModel.ID
  std::wstring name;                // Localized display name (SIGDN_NORMALDISPLAY)
  std::string launch_type;          // "win32" | "uwp" | "msix" | "shell"
  std::wstring shortcut_path;       // BestShortcut .lnk path (if any)
  std::wstring target_path;         // TargetParsingPath / install path
  std::wstring folder_name;         // SuiteDisplayName (>=2 non-aux items only)
  std::string folder_group_key;     // "#" or "A".."Z" for folder_name (empty if none)
  std::string group_key;            // "#" or "A".."Z"
  std::wstring sort_key;            // Stable locale-collated sort key
  std::wstring search_aliases;      // Space-separated aliases (exe/lnk/folder/pinyin)
  int64_t installed_time_sec = 0;   // Unix epoch seconds for "Recently Installed"
  bool is_recently_added = false;
  bool is_system_app = false;
  bool is_auxiliary = false;
  uint64_t thumbnail_cache_id = 0;
  std::vector<uint8_t> icon_prgba;  // icon_size x icon_size premultiplied RGBA
  bool icon_reused_from_cache = false;
};

struct StartMenuCachedIcon {
  uint64_t thumbnail_cache_id = 0;
  bool has_icon = false;
  std::vector<uint8_t> prgba;
};

using StartMenuIconCache =
    std::unordered_map<std::wstring, StartMenuCachedIcon>;

struct StartMenuScanResult {
  std::wstring user_name;
  std::vector<StartMenuAppEntry> apps;
  std::vector<size_t> recent_indices;
};

ControlCenterSnapshot QueryControlCenterSnapshot(
    const ClashHotkeyConfig& clash_hotkeys);
bool SetDefaultAudioOutputDevice(const std::wstring& device_id);
bool DisconnectActiveWifi();
bool SetWifiRadioEnabled(bool enabled);
bool SetBluetoothRadioEnabled(bool enabled);
bool SetClashProxyMode(const ClashHotkeyConfig& clash_hotkeys,
                       const std::string& mode);
ClashVergeHotkeyInfo QueryClashVergeHotkeyInfo();

std::wstring QueryCurrentUserName();
bool QueryWindowsUpdatePending();
bool InitiatePowerActionWithUpdates(bool restart, bool install_updates);

// Enumerates FOLDERID_AppsFolder on a dedicated STA thread (with RoInitialize
// single-threaded), resolving localized display names, Pinyin group keys,
// true install timestamps (with first-seen persistence), and alpha-safe PRGBA
// icons via IShellItemImageFactory.
StartMenuScanResult EnumerateStartMenuAppsOnSta(int icon_size,
                                                bool force_refresh,
                                                StartMenuIconCache* icon_cache);

// Extracts an alpha-safe icon for a single FOLDERID_AppsFolder item by AUMID
// (must be called on an STA thread, such as the UI thread for pinned apps).
bool ExtractAppsFolderIconPrgba(const std::wstring& aumid,
                                int icon_size,
                                IWICImagingFactory* wic,
                                std::vector<uint8_t>* out_pixels);

}  // namespace shell_panels

#endif  // RUNNER_SHELL_PANELS_H_
