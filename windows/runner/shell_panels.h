#ifndef RUNNER_SHELL_PANELS_H_
#define RUNNER_SHELL_PANELS_H_

#include <windows.h>

#include <cstdint>
#include <string>
#include <vector>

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
  std::string rule_hotkey;    // Empty => auto-read clash_mode_rule from verge.yaml
  std::string global_hotkey;  // Empty => auto-read clash_mode_global from verge.yaml
  std::string direct_hotkey;  // Empty => auto-read clash_mode_direct from verge.yaml
};

struct ClashVergeHotkeyInfo {
  bool clash_running = false;
  bool global_hotkey_enabled = false;
  std::string rule_hotkey;
  std::string global_hotkey;
  std::string direct_hotkey;
};

struct StartMenuAppEntry {
  std::wstring name;
  std::wstring shortcut_path;
  std::wstring target_path;
  int64_t installed_time_sec = 0;   // Unix epoch seconds for "Recently Installed"
  std::vector<uint8_t> icon_prgba;  // 60x60 premultiplied RGBA rasterized off-thread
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
std::vector<StartMenuAppEntry> EnumerateStartMenuAppsWithIcons(int icon_size);

}  // namespace shell_panels

#endif  // RUNNER_SHELL_PANELS_H_
