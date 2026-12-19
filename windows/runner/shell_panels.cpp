#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2ipdef.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <windows.h>
#include <objbase.h>

#include "shell_panels.h"

#include <mmdeviceapi.h>
#include <propsys.h>
#include <reason.h>
#include <roapi.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wincodec.h>
#include <windows.devices.radios.h>
#include <windows.foundation.collections.h>
#include <winhttp.h>
#include <winreg.h>
#include <wlanapi.h>
#include <wrl/client.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>

#include <algorithm>
#include <cctype>
#include <cwctype>
#include <unordered_set>

namespace shell_panels {

namespace {

constexpr PROPERTYKEY kPkeyDeviceFriendlyName = {
    {0xa45c254e,
     0xdf1c,
     0x4efd,
     {0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0}},
    14};

struct __declspec(uuid("f8679f50-850a-41cf-9c72-430f290290c8"))
    IPolicyConfig : public IUnknown {
  virtual HRESULT STDMETHODCALLTYPE GetMixFormat(PCWSTR, void**) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetDeviceFormat(PCWSTR, INT, void**) = 0;
  virtual HRESULT STDMETHODCALLTYPE ResetDeviceFormat(PCWSTR) = 0;
  virtual HRESULT STDMETHODCALLTYPE SetDeviceFormat(PCWSTR, void*, void*) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetProcessingPeriod(PCWSTR,
                                                        INT,
                                                        INT64*,
                                                        INT64*) = 0;
  virtual HRESULT STDMETHODCALLTYPE SetProcessingPeriod(PCWSTR, INT64*) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetShareMode(PCWSTR, void*) = 0;
  virtual HRESULT STDMETHODCALLTYPE SetShareMode(PCWSTR, void*) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetPropertyValue(PCWSTR,
                                                     const PROPERTYKEY&,
                                                     PROPVARIANT*) = 0;
  virtual HRESULT STDMETHODCALLTYPE SetPropertyValue(PCWSTR,
                                                     const PROPERTYKEY&,
                                                     PROPVARIANT*) = 0;
  virtual HRESULT STDMETHODCALLTYPE SetDefaultEndpoint(PCWSTR wszDeviceId,
                                                       ERole eRole) = 0;
  virtual HRESULT STDMETHODCALLTYPE SetEndpointVisibility(PCWSTR, INT) = 0;
};

constexpr CLSID kClsidPolicyConfigClient = {
    0x870af99c,
    0x171d,
    0x4f9e,
    {0xaf, 0x0d, 0xe6, 0x3d, 0xf4, 0x0c, 0x2b, 0xc9}};

std::wstring ToLowerW(std::wstring s) {
  for (wchar_t& ch : s) {
    ch = static_cast<wchar_t>(std::towlower(ch));
  }
  return s;
}

bool ShouldSkipDirectoryName(const std::wstring& lower_dir) {
  static constexpr const wchar_t* kSkipDirs[] = {
      L"administrative tools",
      L"windows administrative tools",
      L"maintenance",
      L"accessibility",
      L"ease of access",
      L"startup",
      L"windows kits",
      L"windows software development kit",
      L"启动",
      L"系统工具",
      L"管理工具",
      L"维护",
      L"轻松使用",
      L"辅助功能",
  };
  for (const wchar_t* tok : kSkipDirs) {
    if (lower_dir == tok || lower_dir.find(tok) != std::wstring::npos) {
      return true;
    }
  }
  return false;
}

bool ShouldSkipShortcutName(const std::wstring& lower_name) {
  static constexpr const wchar_t* kSkipTokens[] = {
      L"uninstall",
      L"卸载",
      L"readme",
      L"read me",
      L"help",
      L"帮助",
      L"manual",
      L"手册",
      L"license",
      L"许可",
      L"website",
      L"官网",
      L"homepage",
      L"visit ",
      L"release notes",
      L"documentation",
      L"文档",
      L"changelog",
      L"report a bug",
      L"repair",
      L"修复",
      L"updater",
      L"check for updates",
      L"command prompt",
      L"developer command",
      L"developer powershell",
      L"x64 native",
      L"x86 native",
      L"x64_x86",
      L"x86_x64",
      L"narrator",
      L"讲述人",
      L"magnifier",
      L"放大镜",
      L"on-screen keyboard",
      L"屏幕键盘",
      L"live captions",
      L"实时字幕",
      L"voice access",
      L"语音访问",
      L"speech recognition",
      L"语音识别",
      L"character map",
      L"字符映射表",
      L"steps recorder",
      L"步骤记录器",
      L"iscsi",
      L"odbc",
      L"defragment",
      L"碎片整理",
      L"disk cleanup",
      L"磁盘清理",
      L"component services",
      L"组件服务",
      L"local security",
      L"本地安全策略",
      L"print management",
      L"resource monitor",
      L"资源监视器",
      L"performance monitor",
      L"性能监视器",
      L"windows memory",
      L"内存诊断",
      L"windows defender firewall",
      L"高级安全",
      L"recovery drive",
      L"恢复驱动器",
      L"system configuration",
      L"系统配置",
      L"system information",
      L"系统信息",
      L"windows fax",
      L"传真和扫描",
      L"remote desktop",
      L"远程桌面",
      L"quick assist",
      L"快速助手",
  };
  for (const wchar_t* tok : kSkipTokens) {
    if (lower_name.find(tok) != std::wstring::npos) {
      return true;
    }
  }
  return false;
}

bool ShouldSkipTargetExe(const std::wstring& lower_target) {
  const size_t slash = lower_target.find_last_of(L"\\/");
  const std::wstring fname =
      (slash == std::wstring::npos) ? lower_target : lower_target.substr(slash + 1);
  if (fname.empty()) return true;
  if (fname.find(L"unins") != std::wstring::npos ||
      fname.find(L"uninstall") != std::wstring::npos) {
    return true;
  }
  static constexpr const wchar_t* kStubExes[] = {
      L"msiexec.exe", L"rundll32.exe", L"hh.exe",      L"cmd.exe",
      L"conhost.exe", L"wscript.exe",  L"cscript.exe", L"regsvr32.exe",
      L"schtasks.exe", L"werfault.exe", L"control.exe", L"explorer.exe",
      L"mmc.exe",     L"powershell.exe",
  };
  for (const wchar_t* stub : kStubExes) {
    if (fname == stub) {
      return true;
    }
  }
  return false;
}

int64_t FileTimeToUnixSeconds(const FILETIME& ft) {
  ULARGE_INTEGER uli{};
  uli.LowPart = ft.dwLowDateTime;
  uli.HighPart = ft.dwHighDateTime;
  constexpr uint64_t kEpochDiff100Ns = 116444736000000000ULL;
  if (uli.QuadPart <= kEpochDiff100Ns) {
    return 0;
  }
  return static_cast<int64_t>((uli.QuadPart - kEpochDiff100Ns) / 10000000ULL);
}

bool HasVisibleIconPixels(const std::vector<uint8_t>& prgba) {
  if (prgba.size() < 4u) return false;
  int visible_count = 0;
  for (size_t i = 3; i < prgba.size(); i += 4) {
    if (prgba[i] > 24) {
      if (++visible_count >= 16) {
        return true;
      }
    }
  }
  return false;
}

bool RasterizeIconOffThread(IWICImagingFactory* wic,
                            HICON hicon,
                            int target_size,
                            std::vector<uint8_t>* out_pixels) {
  if (!wic || !hicon || !out_pixels || target_size <= 0) {
    return false;
  }
  Microsoft::WRL::ComPtr<IWICBitmap> bitmap;
  if (FAILED(wic->CreateBitmapFromHICON(hicon, &bitmap)) || !bitmap) {
    return false;
  }
  Microsoft::WRL::ComPtr<IWICBitmapScaler> scaler;
  if (FAILED(wic->CreateBitmapScaler(&scaler)) || !scaler) {
    return false;
  }
  if (FAILED(scaler->Initialize(bitmap.Get(), static_cast<UINT>(target_size),
                                static_cast<UINT>(target_size),
                                WICBitmapInterpolationModeFant))) {
    return false;
  }
  Microsoft::WRL::ComPtr<IWICFormatConverter> converter;
  if (FAILED(wic->CreateFormatConverter(&converter)) || !converter) {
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

  Microsoft::WRL::ComPtr<IWICFormatConverter> bgra_conv;
  if (FAILED(wic->CreateFormatConverter(&bgra_conv)) || !bgra_conv ||
      FAILED(bgra_conv->Initialize(scaler.Get(), GUID_WICPixelFormat32bppBGRA,
                                   WICBitmapDitherTypeNone, nullptr, 0.0,
                                   WICBitmapPaletteTypeCustom)) ||
      FAILED(bgra_conv->CopyPixels(nullptr, stride, buf_size,
                                   out_pixels->data()))) {
    out_pixels->clear();
    return false;
  }

  const size_t count =
      static_cast<size_t>(target_size) * static_cast<size_t>(target_size);
  uint8_t* p = out_pixels->data();
  for (size_t i = 0; i < count; ++i) {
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

void QueryAudioDevices(std::vector<AudioDeviceInfo>* out_devices) {
  if (!out_devices) return;
  out_devices->clear();

  Microsoft::WRL::ComPtr<IMMDeviceEnumerator> enumerator;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                              CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&enumerator))) ||
      !enumerator) {
    return;
  }

  std::wstring default_id;
  Microsoft::WRL::ComPtr<IMMDevice> def_device;
  if (SUCCEEDED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole,
                                                    &def_device)) &&
      def_device) {
    LPWSTR raw_id = nullptr;
    if (SUCCEEDED(def_device->GetId(&raw_id)) && raw_id) {
      default_id = raw_id;
      CoTaskMemFree(raw_id);
    }
  }

  Microsoft::WRL::ComPtr<IMMDeviceCollection> coll;
  if (FAILED(enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE,
                                            &coll)) ||
      !coll) {
    return;
  }

  UINT count = 0;
  if (FAILED(coll->GetCount(&count))) {
    return;
  }

  for (UINT i = 0; i < count; ++i) {
    Microsoft::WRL::ComPtr<IMMDevice> dev;
    if (FAILED(coll->Item(i, &dev)) || !dev) continue;

    LPWSTR raw_id = nullptr;
    if (FAILED(dev->GetId(&raw_id)) || !raw_id) continue;
    std::wstring id(raw_id);
    CoTaskMemFree(raw_id);

    std::wstring friendly;
    Microsoft::WRL::ComPtr<IPropertyStore> props;
    if (SUCCEEDED(dev->OpenPropertyStore(STGM_READ, &props)) && props) {
      PROPVARIANT pv;
      PropVariantInit(&pv);
      if (SUCCEEDED(props->GetValue(kPkeyDeviceFriendlyName, &pv))) {
        if (pv.vt == VT_LPWSTR && pv.pwszVal) {
          friendly = pv.pwszVal;
        }
        PropVariantClear(&pv);
      }
    }
    if (friendly.empty()) {
      friendly = L"Audio Device";
    }

    AudioDeviceInfo info{};
    info.id = id;
    info.name = std::move(friendly);
    info.is_default = (!default_id.empty() && id == default_id);
    out_devices->push_back(std::move(info));
  }
}

void QueryWifiInfo(bool* out_available,
                   bool* out_connected,
                   std::wstring* out_ssid,
                   int* out_signal) {
  if (out_available) *out_available = false;
  if (out_connected) *out_connected = false;
  if (out_ssid) out_ssid->clear();
  if (out_signal) *out_signal = 0;

  DWORD negotiated = 0;
  HANDLE wlan = nullptr;
  if (WlanOpenHandle(2, nullptr, &negotiated, &wlan) != ERROR_SUCCESS ||
      !wlan) {
    return;
  }

  PWLAN_INTERFACE_INFO_LIST if_list = nullptr;
  if (WlanEnumInterfaces(wlan, nullptr, &if_list) == ERROR_SUCCESS && if_list) {
    if (if_list->dwNumberOfItems > 0 && out_available) {
      *out_available = true;
    }
    for (DWORD i = 0; i < if_list->dwNumberOfItems; ++i) {
      const WLAN_INTERFACE_INFO& info = if_list->InterfaceInfo[i];
      if (info.isState != wlan_interface_state_connected) {
        continue;
      }
      DWORD data_size = 0;
      PWLAN_CONNECTION_ATTRIBUTES conn = nullptr;
      WLAN_OPCODE_VALUE_TYPE op_type = wlan_opcode_value_type_invalid;
      if (WlanQueryInterface(wlan, &info.InterfaceGuid,
                             wlan_intf_opcode_current_connection, nullptr,
                             &data_size, reinterpret_cast<PVOID*>(&conn),
                             &op_type) == ERROR_SUCCESS &&
          conn) {
        if (out_connected) *out_connected = true;
        if (out_signal) {
          *out_signal = std::clamp<int>(
              static_cast<int>(conn->wlanAssociationAttributes.wlanSignalQuality),
              0, 100);
        }
        const DOT11_SSID& ssid = conn->wlanAssociationAttributes.dot11Ssid;
        if (ssid.uSSIDLength > 0 && out_ssid) {
          std::string raw(reinterpret_cast<const char*>(ssid.ucSSID),
                          ssid.uSSIDLength);
          int wlen = MultiByteToWideChar(CP_UTF8, 0, raw.data(),
                                         static_cast<int>(raw.size()), nullptr,
                                         0);
          if (wlen > 0) {
            std::wstring w(static_cast<size_t>(wlen), L'\0');
            MultiByteToWideChar(CP_UTF8, 0, raw.data(),
                                static_cast<int>(raw.size()), w.data(), wlen);
            *out_ssid = std::move(w);
          }
        }
        WlanFreeMemory(conn);
        break;
      }
    }
    WlanFreeMemory(if_list);
  }
  WlanCloseHandle(wlan, nullptr);
}

void ScanShortcutsRecursive(const std::wstring& dir,
                            int depth,
                            std::unordered_set<std::wstring>* seen_names,
                            std::unordered_set<std::wstring>* seen_targets,
                            std::vector<StartMenuAppEntry>* out_apps) {
  if (depth > 4 || dir.empty() || !seen_names || !seen_targets || !out_apps ||
      out_apps->size() >= 140) {
    return;
  }

  WIN32_FIND_DATAW fd{};
  HANDLE h = FindFirstFileW((dir + L"\\*").c_str(), &fd);
  if (h == INVALID_HANDLE_VALUE) {
    return;
  }

  do {
    const std::wstring fname(fd.cFileName);
    if (fname == L"." || fname == L"..") {
      continue;
    }
    const std::wstring full = dir + L"\\" + fname;
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      if (!ShouldSkipDirectoryName(ToLowerW(fname))) {
        ScanShortcutsRecursive(full, depth + 1, seen_names, seen_targets,
                               out_apps);
      }
      continue;
    }

    if (fname.size() <= 4) continue;
    std::wstring ext = ToLowerW(fname.substr(fname.size() - 4));
    if (ext != L".lnk") continue;

    std::wstring stem = fname.substr(0, fname.size() - 4);
    std::wstring stem_lower = ToLowerW(stem);
    if (stem_lower.empty() || ShouldSkipShortcutName(stem_lower) ||
        seen_names->find(stem_lower) != seen_names->end()) {
      continue;
    }

    std::wstring target_path;
    Microsoft::WRL::ComPtr<IShellLinkW> link;
    if (SUCCEEDED(CoCreateInstance(CLSID_ShellLink, nullptr,
                                   CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&link))) &&
        link) {
      Microsoft::WRL::ComPtr<IPersistFile> pf;
      if (SUCCEEDED(link.As(&pf)) && pf &&
          SUCCEEDED(pf->Load(full.c_str(), STGM_READ))) {
        wchar_t target_buf[MAX_PATH] = {};
        if (SUCCEEDED(link->GetPath(target_buf, MAX_PATH, nullptr,
                                    SLGP_RAWPATH)) &&
            target_buf[0] != L'\0') {
          wchar_t expanded[MAX_PATH * 2] = {};
          DWORD exp_len =
              ExpandEnvironmentStringsW(target_buf, expanded, ARRAYSIZE(expanded));
          target_path = (exp_len > 0 && exp_len < ARRAYSIZE(expanded))
                            ? std::wstring(expanded)
                            : std::wstring(target_buf);
        }
      }
    }

    // Require an existing, launchable .exe target (filters out broken links,
    // UWP stubs with empty paths, help/chm/url/txt files, and system wrappers).
    if (target_path.size() <= 4) {
      continue;
    }
    const std::wstring target_lower = ToLowerW(target_path);
    if (target_lower.substr(target_lower.size() - 4) != L".exe") {
      continue;
    }
    if (ShouldSkipTargetExe(target_lower)) {
      continue;
    }
    const DWORD attrs = GetFileAttributesW(target_path.c_str());
    if (attrs == INVALID_FILE_ATTRIBUTES ||
        (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      continue;
    }
    if (seen_targets->find(target_lower) != seen_targets->end()) {
      continue;
    }

    // Compute install timestamp from shortcut creation/write time (reflecting
    // when the app was installed onto this machine).
    int64_t ts_sec = std::max(FileTimeToUnixSeconds(fd.ftCreationTime),
                              FileTimeToUnixSeconds(fd.ftLastWriteTime));
    WIN32_FILE_ATTRIBUTE_DATA target_attr{};
    if (GetFileAttributesExW(target_path.c_str(), GetFileExInfoStandard,
                             &target_attr)) {
      const int64_t exe_created =
          FileTimeToUnixSeconds(target_attr.ftCreationTime);
      if (exe_created > ts_sec) {
        ts_sec = exe_created;
      }
    }

    seen_names->insert(stem_lower);
    seen_targets->insert(target_lower);
    StartMenuAppEntry entry{};
    entry.name = std::move(stem);
    entry.shortcut_path = full;
    entry.target_path = std::move(target_path);
    entry.installed_time_sec = ts_sec;
    out_apps->push_back(std::move(entry));
    if (out_apps->size() >= 140) {
      break;
    }
  } while (FindNextFileW(h, &fd));

  FindClose(h);
}

bool QueryEthernetConnected() {
  PMIB_IF_TABLE2 table = nullptr;
  if (GetIfTable2(&table) != NO_ERROR || !table) {
    return false;
  }
  bool connected = false;
  for (ULONG i = 0; i < table->NumEntries; ++i) {
    const MIB_IF_ROW2& r = table->Table[i];
    if (r.OperStatus != IfOperStatusUp ||
        r.MediaConnectState != MediaConnectStateConnected ||
        !r.InterfaceAndOperStatusFlags.HardwareInterface ||
        r.InterfaceAndOperStatusFlags.FilterInterface) {
      continue;
    }
    if (r.Type == IF_TYPE_ETHERNET_CSMACD || r.Type == IF_TYPE_FASTETHER ||
        r.Type == IF_TYPE_FASTETHER_FX || r.Type == IF_TYPE_GIGABITETHERNET) {
      connected = true;
      break;
    }
  }
  FreeMibTable(table);
  return connected;
}

template <typename TOp, typename THandler>
bool WaitWinRtAsyncOp(TOp* op, DWORD timeout_ms = 4000) {
  if (!op) return false;
  HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!ev) return false;
  auto handler = Microsoft::WRL::Callback<THandler>(
      [ev](TOp*, ABI::Windows::Foundation::AsyncStatus) -> HRESULT {
        SetEvent(ev);
        return S_OK;
      });
  HRESULT hr = op->put_Completed(handler.Get());
  bool ok = false;
  if (SUCCEEDED(hr)) {
    ok = (WaitForSingleObject(ev, timeout_ms) == WAIT_OBJECT_0);
  }
  CloseHandle(ev);
  return ok;
}

void QueryWinRtRadios(bool* out_wifi_avail,
                      bool* out_wifi_on,
                      bool* out_bt_avail,
                      bool* out_bt_on) {
  if (out_wifi_avail) *out_wifi_avail = false;
  if (out_wifi_on) *out_wifi_on = false;
  if (out_bt_avail) *out_bt_avail = false;
  if (out_bt_on) *out_bt_on = false;

  const HRESULT ro_hr = RoInitialize(RO_INIT_MULTITHREADED);
  const bool need_uninit = SUCCEEDED(ro_hr);

  using namespace ABI::Windows::Devices::Radios;
  using namespace ABI::Windows::Foundation;
  using namespace ABI::Windows::Foundation::Collections;
  using RadioListOp = IAsyncOperation<IVectorView<Radio*>*>;
  using RadioListHandler = IAsyncOperationCompletedHandler<IVectorView<Radio*>*>;

  Microsoft::WRL::ComPtr<IRadioStatics> statics;
  Microsoft::WRL::Wrappers::HStringReference class_name(
      RuntimeClass_Windows_Devices_Radios_Radio);
  if (SUCCEEDED(RoGetActivationFactory(class_name.Get(),
                                       IID_PPV_ARGS(&statics))) &&
      statics) {
    Microsoft::WRL::ComPtr<RadioListOp> op;
    if (SUCCEEDED(statics->GetRadiosAsync(&op)) && op &&
        WaitWinRtAsyncOp<RadioListOp, RadioListHandler>(op.Get(), 2500)) {
      Microsoft::WRL::ComPtr<IVectorView<Radio*>> list;
      if (SUCCEEDED(op->GetResults(&list)) && list) {
        unsigned int count = 0;
        if (SUCCEEDED(list->get_Size(&count))) {
          for (unsigned int i = 0; i < count; ++i) {
            Microsoft::WRL::ComPtr<IRadio> radio;
            if (FAILED(list->GetAt(i, &radio)) || !radio) continue;
            RadioKind kind = RadioKind_Other;
            RadioState state = RadioState_Unknown;
            if (FAILED(radio->get_Kind(&kind)) ||
                FAILED(radio->get_State(&state))) {
              continue;
            }
            if (kind == RadioKind_WiFi) {
              if (out_wifi_avail) *out_wifi_avail = true;
              if (state == RadioState_On && out_wifi_on) *out_wifi_on = true;
            } else if (kind == RadioKind_Bluetooth) {
              if (out_bt_avail) *out_bt_avail = true;
              if (state == RadioState_On && out_bt_on) *out_bt_on = true;
            }
          }
        }
      }
    }
  }

  if (need_uninit) {
    RoUninitialize();
  }
}

bool SetWinRtRadioKindState(ABI::Windows::Devices::Radios::RadioKind target_kind,
                            bool enabled) {
  const HRESULT ro_hr = RoInitialize(RO_INIT_MULTITHREADED);
  const bool need_uninit = SUCCEEDED(ro_hr);
  bool changed = false;

  using namespace ABI::Windows::Devices::Radios;
  using namespace ABI::Windows::Foundation;
  using namespace ABI::Windows::Foundation::Collections;
  using AccessOp = IAsyncOperation<RadioAccessStatus>;
  using AccessHandler = IAsyncOperationCompletedHandler<RadioAccessStatus>;
  using RadioListOp = IAsyncOperation<IVectorView<Radio*>*>;
  using RadioListHandler = IAsyncOperationCompletedHandler<IVectorView<Radio*>*>;

  Microsoft::WRL::ComPtr<IRadioStatics> statics;
  Microsoft::WRL::Wrappers::HStringReference class_name(
      RuntimeClass_Windows_Devices_Radios_Radio);
  if (SUCCEEDED(RoGetActivationFactory(class_name.Get(),
                                       IID_PPV_ARGS(&statics))) &&
      statics) {
    Microsoft::WRL::ComPtr<AccessOp> access_op;
    if (SUCCEEDED(statics->RequestAccessAsync(&access_op)) && access_op) {
      WaitWinRtAsyncOp<AccessOp, AccessHandler>(access_op.Get(), 2500);
    }

    Microsoft::WRL::ComPtr<RadioListOp> list_op;
    if (SUCCEEDED(statics->GetRadiosAsync(&list_op)) && list_op &&
        WaitWinRtAsyncOp<RadioListOp, RadioListHandler>(list_op.Get(), 2500)) {
      Microsoft::WRL::ComPtr<IVectorView<Radio*>> list;
      if (SUCCEEDED(list_op->GetResults(&list)) && list) {
        unsigned int count = 0;
        if (SUCCEEDED(list->get_Size(&count))) {
          const RadioState desired = enabled ? RadioState_On : RadioState_Off;
          for (unsigned int i = 0; i < count; ++i) {
            Microsoft::WRL::ComPtr<IRadio> radio;
            if (FAILED(list->GetAt(i, &radio)) || !radio) continue;
            RadioKind kind = RadioKind_Other;
            if (FAILED(radio->get_Kind(&kind)) || kind != target_kind) {
              continue;
            }
            Microsoft::WRL::ComPtr<AccessOp> set_op;
            if (SUCCEEDED(radio->SetStateAsync(desired, &set_op)) && set_op &&
                WaitWinRtAsyncOp<AccessOp, AccessHandler>(set_op.Get(), 3500)) {
              RadioAccessStatus st = RadioAccessStatus_Unspecified;
              if (SUCCEEDED(set_op->GetResults(&st)) &&
                  st == RadioAccessStatus_Allowed) {
                changed = true;
              }
            }
          }
        }
      }
    }
  }

  if (need_uninit) {
    RoUninitialize();
  }
  return changed;
}

bool ParseHostAndPort(const std::string& raw,
                      std::wstring* out_host,
                      INTERNET_PORT* out_port) {
  std::string s = raw;
  // Trim whitespace
  while (!s.empty() && std::isspace(static_cast<unsigned char>(s.front()))) {
    s.erase(s.begin());
  }
  while (!s.empty() && std::isspace(static_cast<unsigned char>(s.back()))) {
    s.pop_back();
  }
  if (s.empty()) {
    s = "127.0.0.1:9097";
  }
  if (s.rfind("http://", 0) == 0) {
    s = s.substr(7);
  } else if (s.rfind("https://", 0) == 0) {
    s = s.substr(8);
  }
  const size_t slash = s.find('/');
  if (slash != std::string::npos) {
    s = s.substr(0, slash);
  }
  std::string host = s;
  INTERNET_PORT port = 9097;
  const size_t colon = s.rfind(':');
  if (colon != std::string::npos) {
    host = s.substr(0, colon);
    const std::string port_str = s.substr(colon + 1);
    const long parsed = std::strtol(port_str.c_str(), nullptr, 10);
    if (parsed > 0 && parsed <= 65535) {
      port = static_cast<INTERNET_PORT>(parsed);
    }
  }
  if (host.empty()) {
    host = "127.0.0.1";
  }
  int wlen = MultiByteToWideChar(CP_UTF8, 0, host.data(),
                                 static_cast<int>(host.size()), nullptr, 0);
  if (wlen <= 0) return false;
  out_host->assign(static_cast<size_t>(wlen), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, host.data(), static_cast<int>(host.size()),
                      out_host->data(), wlen);
  *out_port = port;
  return true;
}

std::wstring GetClashVergeConfigDir() {
  PWSTR appdata = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr,
                                  &appdata)) ||
      !appdata) {
    return {};
  }
  std::wstring dir =
      std::wstring(appdata) + L"\\io.github.clash-verge-rev.clash-verge-rev";
  CoTaskMemFree(appdata);
  return dir;
}

std::wstring GetClashVergeYamlPath() {
  const std::wstring dir = GetClashVergeConfigDir();
  return dir.empty() ? std::wstring{} : (dir + L"\\clash-verge.yaml");
}

std::wstring GetVergeSettingsYamlPath() {
  const std::wstring dir = GetClashVergeConfigDir();
  return dir.empty() ? std::wstring{} : (dir + L"\\verge.yaml");
}

std::wstring GetClashConfigYamlPath() {
  const std::wstring dir = GetClashVergeConfigDir();
  return dir.empty() ? std::wstring{} : (dir + L"\\config.yaml");
}

bool TryReadClashVergeYamlConfig(std::string* out_url,
                                 std::string* out_secret) {
  const std::wstring yaml_path = GetClashVergeYamlPath();
  if (yaml_path.empty()) {
    return false;
  }

  HANDLE f = CreateFileW(yaml_path.c_str(), GENERIC_READ,
                         FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                         OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (f == INVALID_HANDLE_VALUE) {
    return false;
  }
  LARGE_INTEGER sz{};
  if (!GetFileSizeEx(f, &sz) || sz.QuadPart <= 0 || sz.QuadPart > 512 * 1024) {
    CloseHandle(f);
    return false;
  }
  std::string content(static_cast<size_t>(sz.QuadPart), '\0');
  DWORD read_bytes = 0;
  BOOL ok = ReadFile(f, content.data(), static_cast<DWORD>(content.size()),
                     &read_bytes, nullptr);
  CloseHandle(f);
  if (!ok || read_bytes == 0) {
    return false;
  }
  content.resize(read_bytes);

  auto trim_yaml_val = [](std::string v) -> std::string {
    while (!v.empty() && (v.front() == ' ' || v.front() == '\t')) {
      v.erase(v.begin());
    }
    while (!v.empty() && (v.back() == ' ' || v.back() == '\t' ||
                          v.back() == '\r' || v.back() == '\n')) {
      v.pop_back();
    }
    if (v.size() >= 2 &&
        ((v.front() == '"' && v.back() == '"') ||
         (v.front() == '\'' && v.back() == '\''))) {
      v = v.substr(1, v.size() - 2);
    }
    return v;
  };

  bool found_any = false;
  size_t pos = 0;
  while (pos < content.size()) {
    size_t eol = content.find('\n', pos);
    std::string line = (eol == std::string::npos)
                           ? content.substr(pos)
                           : content.substr(pos, eol - pos);
    pos = (eol == std::string::npos) ? content.size() : (eol + 1);
    if (line.rfind("external-controller:", 0) == 0 && out_url) {
      std::string v = trim_yaml_val(line.substr(20));
      if (!v.empty()) {
        *out_url = std::move(v);
        found_any = true;
      }
    } else if (line.rfind("secret:", 0) == 0 && out_secret) {
      *out_secret = trim_yaml_val(line.substr(7));
      found_any = true;
    }
  }
  return found_any;
}

bool SendClashHttpRequest(const wchar_t* verb,
                          const wchar_t* path,
                          const std::string& body,
                          const std::string& api_url,
                          const std::string& secret,
                          DWORD* out_status,
                          std::string* out_response) {
  if (out_status) *out_status = 0;
  if (out_response) out_response->clear();

  std::wstring host;
  INTERNET_PORT port = 9097;
  if (!ParseHostAndPort(api_url, &host, &port)) {
    return false;
  }

  // Always bypass system proxy when calling Clash's own localhost controller!
  HINTERNET hSession =
      WinHttpOpen(L"LiquidGlassBar/1.0", WINHTTP_ACCESS_TYPE_NO_PROXY,
                  WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  if (!hSession) return false;
  WinHttpSetTimeouts(hSession, 800, 1000, 1000, 1500);

  HINTERNET hConnect = WinHttpConnect(hSession, host.c_str(), port, 0);
  if (!hConnect) {
    WinHttpCloseHandle(hSession);
    return false;
  }

  HINTERNET hRequest = WinHttpOpenRequest(
      hConnect, verb, path, nullptr, WINHTTP_NO_REFERER,
      WINHTTP_DEFAULT_ACCEPT_TYPES, 0);
  if (!hRequest) {
    WinHttpCloseHandle(hConnect);
    WinHttpCloseHandle(hSession);
    return false;
  }

  WinHttpAddRequestHeaders(
      hRequest, L"Content-Type: application/json", static_cast<DWORD>(-1L),
      WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
  if (!secret.empty()) {
    int slen = MultiByteToWideChar(CP_UTF8, 0, secret.data(),
                                   static_cast<int>(secret.size()), nullptr, 0);
    if (slen > 0) {
      std::wstring wsec(static_cast<size_t>(slen), L'\0');
      MultiByteToWideChar(CP_UTF8, 0, secret.data(),
                          static_cast<int>(secret.size()), wsec.data(), slen);
      std::wstring auth_hdr = L"Authorization: Bearer " + wsec;
      WinHttpAddRequestHeaders(
          hRequest, auth_hdr.c_str(), static_cast<DWORD>(-1L),
          WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
    }
  }

  const DWORD body_len = static_cast<DWORD>(body.size());
  BOOL sent = WinHttpSendRequest(
      hRequest, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
      body_len > 0 ? const_cast<char*>(body.data()) : WINHTTP_NO_REQUEST_DATA,
      body_len, body_len, 0);

  bool ok = false;
  if (sent && WinHttpReceiveResponse(hRequest, nullptr)) {
    DWORD status = 0;
    DWORD status_sz = sizeof(status);
    WinHttpQueryHeaders(hRequest,
                        WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                        WINHTTP_HEADER_NAME_BY_INDEX, &status, &status_sz,
                        WINHTTP_NO_HEADER_INDEX);
    if (out_status) *out_status = status;

    if (out_response) {
      DWORD avail = 0;
      while (WinHttpQueryDataAvailable(hRequest, &avail) && avail > 0) {
        std::string chunk(avail, '\0');
        DWORD read_bytes = 0;
        if (!WinHttpReadData(hRequest, chunk.data(), avail, &read_bytes) ||
            read_bytes == 0) {
          break;
        }
        chunk.resize(read_bytes);
        *out_response += chunk;
        if (out_response->size() > 65536) break;
      }
    }
    ok = (status >= 200 && status < 300);
  }

  WinHttpCloseHandle(hRequest);
  WinHttpCloseHandle(hConnect);
  WinHttpCloseHandle(hSession);
  return ok;
}

bool SendClashHttpWithFallback(const wchar_t* verb,
                               const wchar_t* path,
                               const std::string& body,
                               const std::string& api_url,
                               const std::string& secret,
                               DWORD* out_status,
                               std::string* out_response) {
  DWORD status = 0;
  if (SendClashHttpRequest(verb, path, body, api_url, secret, &status,
                           out_response)) {
    if (out_status) *out_status = status;
    return true;
  }
  // Auto-discover active external-controller & secret from Clash Verge Rev's
  // generated clash-verge.yaml if user credentials differ or returned 401.
  std::string fb_url = api_url;
  std::string fb_secret = secret;
  if (TryReadClashVergeYamlConfig(&fb_url, &fb_secret) &&
      (fb_url != api_url || fb_secret != secret)) {
    if (SendClashHttpRequest(verb, path, body, fb_url, fb_secret, &status,
                             out_response)) {
      if (out_status) *out_status = status;
      return true;
    }
  }
  if (out_status) *out_status = status;
  return false;
}

std::wstring FindMihomoNamedPipe() {
  WIN32_FIND_DATAW fd{};
  HANDLE h = FindFirstFileW(L"\\\\.\\pipe\\verge-mihomo-*", &fd);
  if (h == INVALID_HANDLE_VALUE) {
    return {};
  }
  std::wstring best;
  do {
    std::wstring name(fd.cFileName);
    if (name.find(L"verge-mihomo-") != std::wstring::npos) {
      best = L"\\\\.\\pipe\\" + name;
      if (name.find(L"production") != std::wstring::npos) {
        break;
      }
    }
  } while (FindNextFileW(h, &fd));
  FindClose(h);
  return best;
}

bool SendClashPipeRequest(const char* verb,
                          const char* path,
                          const std::string& body,
                          DWORD* out_status,
                          std::string* out_response) {
  if (out_status) *out_status = 0;
  if (out_response) out_response->clear();

  const std::wstring pipe_path = FindMihomoNamedPipe();
  if (pipe_path.empty()) {
    return false;
  }

  HANDLE pipe = CreateFileW(pipe_path.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
                            nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                            nullptr);
  if (pipe == INVALID_HANDLE_VALUE) {
    if (GetLastError() == ERROR_PIPE_BUSY &&
        WaitNamedPipeW(pipe_path.c_str(), 400)) {
      pipe = CreateFileW(pipe_path.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
                         nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                         nullptr);
    }
  }
  if (pipe == INVALID_HANDLE_VALUE) {
    return false;
  }

  std::string req;
  req.reserve(256 + body.size());
  req += verb;
  req += " ";
  req += path;
  req += " HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\n";
  req += "Content-Length: " + std::to_string(body.size()) + "\r\n";
  req += "Connection: close\r\n\r\n";
  req += body;

  DWORD written = 0;
  const BOOL wrote = WriteFile(pipe, req.data(), static_cast<DWORD>(req.size()),
                               &written, nullptr);
  if (!wrote || written != req.size()) {
    CloseHandle(pipe);
    return false;
  }
  FlushFileBuffers(pipe);

  std::string raw;
  raw.reserve(2048);
  char buf[2048];
  DWORD read_bytes = 0;
  while (ReadFile(pipe, buf, sizeof(buf), &read_bytes, nullptr) &&
         read_bytes > 0) {
    raw.append(buf, read_bytes);
    if (raw.size() > 65536) break;
  }
  CloseHandle(pipe);

  const size_t sp1 = raw.find(' ');
  if (sp1 == std::string::npos || sp1 + 4 > raw.size()) {
    return false;
  }
  const long code = std::strtol(raw.c_str() + sp1 + 1, nullptr, 10);
  if (out_status) *out_status = static_cast<DWORD>(code);

  const size_t hdr_end = raw.find("\r\n\r\n");
  if (out_response && hdr_end != std::string::npos) {
    *out_response = raw.substr(hdr_end + 4);
  }
  return code >= 200 && code < 300;
}

void SyncYamlFileMode(const std::wstring& yaml_path, const std::string& mode) {
  if (yaml_path.empty()) return;

  HANDLE f = CreateFileW(yaml_path.c_str(), GENERIC_READ,
                         FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                         OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (f == INVALID_HANDLE_VALUE) return;
  LARGE_INTEGER sz{};
  if (!GetFileSizeEx(f, &sz) || sz.QuadPart <= 0 || sz.QuadPart > 1024 * 1024) {
    CloseHandle(f);
    return;
  }
  std::string content(static_cast<size_t>(sz.QuadPart), '\0');
  DWORD read_bytes = 0;
  BOOL ok = ReadFile(f, content.data(), static_cast<DWORD>(content.size()),
                     &read_bytes, nullptr);
  CloseHandle(f);
  if (!ok || read_bytes == 0) return;
  content.resize(read_bytes);

  bool replaced = false;
  std::string updated;
  updated.reserve(content.size() + 16);
  size_t pos = 0;
  while (pos < content.size()) {
    size_t eol = content.find('\n', pos);
    const bool has_nl = (eol != std::string::npos);
    std::string line =
        has_nl ? content.substr(pos, eol - pos) : content.substr(pos);
    pos = has_nl ? (eol + 1) : content.size();
    const bool has_cr = (!line.empty() && line.back() == '\r');
    if (!replaced && line.rfind("mode:", 0) == 0) {
      updated += "mode: " + mode;
      if (has_cr) updated.push_back('\r');
      if (has_nl) updated.push_back('\n');
      replaced = true;
    } else {
      updated += line;
      if (has_nl) updated.push_back('\n');
    }
  }
  if (!replaced || updated == content) return;

  HANDLE wf = CreateFileW(yaml_path.c_str(), GENERIC_WRITE,
                          FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                          CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (wf != INVALID_HANDLE_VALUE) {
    DWORD written = 0;
    WriteFile(wf, updated.data(), static_cast<DWORD>(updated.size()), &written,
              nullptr);
    CloseHandle(wf);
  }
}

void SyncClashVergeYamlMode(const std::string& mode) {
  SyncYamlFileMode(GetClashVergeYamlPath(), mode);
  SyncYamlFileMode(GetClashConfigYamlPath(), mode);
}

std::string TrimAscii(std::string s) {
  while (!s.empty() &&
         std::isspace(static_cast<unsigned char>(s.front()))) {
    s.erase(s.begin());
  }
  while (!s.empty() &&
         std::isspace(static_cast<unsigned char>(s.back()))) {
    s.pop_back();
  }
  return s;
}

std::string StripYamlQuotes(std::string s) {
  s = TrimAscii(std::move(s));
  if (s.size() >= 2 &&
      ((s.front() == '"' && s.back() == '"') ||
       (s.front() == '\'' && s.back() == '\''))) {
    s = s.substr(1, s.size() - 2);
  }
  return TrimAscii(std::move(s));
}

bool TryReadClashVergeHotkey(const std::string& action_name,
                             std::string* out_combo) {
  if (out_combo) out_combo->clear();
  const std::wstring path = GetVergeSettingsYamlPath();
  if (path.empty()) return false;

  HANDLE f = CreateFileW(path.c_str(), GENERIC_READ,
                         FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                         OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (f == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER sz{};
  if (!GetFileSizeEx(f, &sz) || sz.QuadPart <= 0 || sz.QuadPart > 512 * 1024) {
    CloseHandle(f);
    return false;
  }
  std::string content(static_cast<size_t>(sz.QuadPart), '\0');
  DWORD read_bytes = 0;
  BOOL ok = ReadFile(f, content.data(), static_cast<DWORD>(content.size()),
                     &read_bytes, nullptr);
  CloseHandle(f);
  if (!ok || read_bytes == 0) return false;
  content.resize(read_bytes);

  bool global_hotkey_enabled = true;
  bool in_hotkeys = false;
  std::string found_combo;
  const std::string prefix = action_name + ",";

  size_t pos = 0;
  while (pos < content.size()) {
    size_t eol = content.find('\n', pos);
    std::string raw_line = (eol == std::string::npos)
                               ? content.substr(pos)
                               : content.substr(pos, eol - pos);
    pos = (eol == std::string::npos) ? content.size() : (eol + 1);
    if (!raw_line.empty() && raw_line.back() == '\r') {
      raw_line.pop_back();
    }

    const std::string trimmed = TrimAscii(raw_line);
    if (trimmed.empty() || trimmed.front() == '#') {
      continue;
    }

    if (raw_line.rfind("enable_global_hotkey:", 0) == 0) {
      std::string v = StripYamlQuotes(raw_line.substr(21));
      for (char& ch : v) {
        ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
      }
      if (v == "false") {
        global_hotkey_enabled = false;
      }
      in_hotkeys = false;
      continue;
    }

    if (raw_line.rfind("hotkeys:", 0) == 0) {
      std::string rest = TrimAscii(raw_line.substr(8));
      in_hotkeys = (rest.empty() || rest == "|");
      continue;
    }

    if (in_hotkeys) {
      if (trimmed.front() == '-') {
        std::string entry = StripYamlQuotes(trimmed.substr(1));
        if (entry.rfind(prefix, 0) == 0) {
          std::string combo = TrimAscii(entry.substr(prefix.size()));
          if (!combo.empty()) {
            found_combo = std::move(combo);
          }
        }
      } else if (!std::isspace(static_cast<unsigned char>(raw_line.front()))) {
        in_hotkeys = false;
      }
    }
  }

  if (!global_hotkey_enabled || found_combo.empty()) {
    return false;
  }
  if (out_combo) {
    *out_combo = std::move(found_combo);
  }
  return true;
}

bool ParseHotkeyComboToVks(const std::string& combo,
                           std::vector<WORD>* out_mods,
                           WORD* out_main_vk) {
  if (!out_mods || !out_main_vk) return false;
  out_mods->clear();
  *out_main_vk = 0;

  auto add_mod = [out_mods](WORD vk) {
    if (std::find(out_mods->begin(), out_mods->end(), vk) == out_mods->end()) {
      out_mods->push_back(vk);
    }
  };

  size_t pos = 0;
  while (pos <= combo.size()) {
    size_t plus = combo.find('+', pos);
    std::string tok;
    if (plus == std::string::npos) {
      tok = combo.substr(pos);
      pos = combo.size() + 1;
    } else if (plus == pos && pos + 1 == combo.size()) {
      tok = "+";
      pos = combo.size() + 1;
    } else {
      tok = combo.substr(pos, plus - pos);
      pos = plus + 1;
    }

    tok = TrimAscii(std::move(tok));
    if (tok.empty()) continue;
    for (char& ch : tok) {
      ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
    }

    if (tok == "CTRL" || tok == "CONTROL" || tok == "CMDORCTRL" ||
        tok == "COMMANDORCONTROL") {
      add_mod(VK_CONTROL);
      continue;
    }
    if (tok == "ALT" || tok == "OPTION") {
      add_mod(VK_MENU);
      continue;
    }
    if (tok == "SHIFT") {
      add_mod(VK_SHIFT);
      continue;
    }
    if (tok == "SUPER" || tok == "META" || tok == "WIN" || tok == "CMD" ||
        tok == "COMMAND") {
      add_mod(VK_LWIN);
      continue;
    }

    WORD vk = 0;
    if (tok.size() == 1 && tok[0] >= 'A' && tok[0] <= 'Z') {
      vk = static_cast<WORD>(tok[0]);
    } else if (tok.size() == 1 && tok[0] >= '0' && tok[0] <= '9') {
      vk = static_cast<WORD>(tok[0]);
    } else if (tok.size() == 4 && tok.rfind("KEY", 0) == 0 && tok[3] >= 'A' &&
               tok[3] <= 'Z') {
      vk = static_cast<WORD>(tok[3]);
    } else if (tok.size() == 6 && tok.rfind("DIGIT", 0) == 0 && tok[5] >= '0' &&
               tok[5] <= '9') {
      vk = static_cast<WORD>(tok[5]);
    } else if (tok.size() == 7 && tok.rfind("NUMPAD", 0) == 0 &&
               tok[6] >= '0' && tok[6] <= '9') {
      vk = static_cast<WORD>(VK_NUMPAD0 + (tok[6] - '0'));
    } else if (tok.size() >= 2 && tok[0] == 'F' &&
               std::isdigit(static_cast<unsigned char>(tok[1]))) {
      const long fn = std::strtol(tok.c_str() + 1, nullptr, 10);
      if (fn >= 1 && fn <= 24) {
        vk = static_cast<WORD>(VK_F1 + (fn - 1));
      }
    } else if (tok == "SPACE") {
      vk = VK_SPACE;
    } else if (tok == "TAB") {
      vk = VK_TAB;
    } else if (tok == "ENTER" || tok == "RETURN") {
      vk = VK_RETURN;
    } else if (tok == "BACKSPACE") {
      vk = VK_BACK;
    } else if (tok == "DELETE" || tok == "DEL") {
      vk = VK_DELETE;
    } else if (tok == "INSERT" || tok == "INS") {
      vk = VK_INSERT;
    } else if (tok == "HOME") {
      vk = VK_HOME;
    } else if (tok == "END") {
      vk = VK_END;
    } else if (tok == "PAGEUP" || tok == "PGUP") {
      vk = VK_PRIOR;
    } else if (tok == "PAGEDOWN" || tok == "PGDN") {
      vk = VK_NEXT;
    } else if (tok == "UP" || tok == "ARROWUP") {
      vk = VK_UP;
    } else if (tok == "DOWN" || tok == "ARROWDOWN") {
      vk = VK_DOWN;
    } else if (tok == "LEFT" || tok == "ARROWLEFT") {
      vk = VK_LEFT;
    } else if (tok == "RIGHT" || tok == "ARROWRIGHT") {
      vk = VK_RIGHT;
    } else if (tok == "COMMA" || tok == ",") {
      vk = VK_OEM_COMMA;
    } else if (tok == "PERIOD" || tok == ".") {
      vk = VK_OEM_PERIOD;
    } else if (tok == "SLASH" || tok == "/") {
      vk = VK_OEM_2;
    } else if (tok == "BACKSLASH" || tok == "\\") {
      vk = VK_OEM_5;
    } else if (tok == "SEMICOLON" || tok == ";") {
      vk = VK_OEM_1;
    } else if (tok == "QUOTE" || tok == "'") {
      vk = VK_OEM_7;
    } else if (tok == "BRACKETLEFT" || tok == "[") {
      vk = VK_OEM_4;
    } else if (tok == "BRACKETRIGHT" || tok == "]") {
      vk = VK_OEM_6;
    } else if (tok == "MINUS" || tok == "-") {
      vk = VK_OEM_MINUS;
    } else if (tok == "EQUAL" || tok == "=" || tok == "PLUS" || tok == "+") {
      vk = VK_OEM_PLUS;
    } else if (tok == "BACKQUOTE" || tok == "GRAVE" || tok == "`") {
      vk = VK_OEM_3;
    }

    if (vk != 0) {
      *out_main_vk = vk;
    }
  }
  return *out_main_vk != 0;
}

bool IsClashVergeHotkeyHostRunning() {
  HWND hwnd = nullptr;
  while ((hwnd = FindWindowExW(nullptr, hwnd, L"global_hotkey_app", nullptr)) !=
         nullptr) {
    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    if (pid == 0) continue;
    HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!proc) continue;
    wchar_t path[MAX_PATH] = {};
    DWORD len = ARRAYSIZE(path);
    bool match = false;
    if (QueryFullProcessImageNameW(proc, 0, path, &len) && len > 0) {
      std::wstring lower = ToLowerW(std::wstring(path, len));
      if (lower.find(L"clash-verge") != std::wstring::npos ||
          lower.find(L"clash verge") != std::wstring::npos) {
        match = true;
      }
    }
    CloseHandle(proc);
    if (match) return true;
  }
  return false;
}

bool TrySwitchModeViaClashVergeHotkey(const std::string& mode,
                                      const std::string& api_url,
                                      const std::string& secret,
                                      void (*query_fn)(const std::string&,
                                                       const std::string&,
                                                       bool*,
                                                       std::string*)) {
  std::string action;
  if (mode == "rule") {
    action = "clash_mode_rule";
  } else if (mode == "global") {
    action = "clash_mode_global";
  } else if (mode == "direct") {
    action = "clash_mode_direct";
  } else {
    return false;
  }

  std::string combo;
  if (!TryReadClashVergeHotkey(action, &combo)) {
    return false;
  }
  std::vector<WORD> mods;
  WORD main_vk = 0;
  if (!ParseHotkeyComboToVks(combo, &mods, &main_vk)) {
    return false;
  }
  if (!IsClashVergeHotkeyHostRunning()) {
    return false;
  }

  static constexpr ULONG_PTR kInjectedKeyTag = 0x4C47544Bu;
  std::vector<INPUT> inputs;
  inputs.reserve(mods.size() * 2 + 2);
  auto push_key = [&inputs](WORD vk, bool key_up) {
    INPUT in{};
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = vk;
    in.ki.dwFlags = key_up ? KEYEVENTF_KEYUP : 0;
    in.ki.dwExtraInfo = kInjectedKeyTag;
    inputs.push_back(in);
  };

  for (WORD m : mods) push_key(m, false);
  push_key(main_vk, false);
  push_key(main_vk, true);
  for (auto it = mods.rbegin(); it != mods.rend(); ++it) {
    push_key(*it, true);
  }

  if (SendInput(static_cast<UINT>(inputs.size()), inputs.data(),
                sizeof(INPUT)) != inputs.size()) {
    return false;
  }

  // Verify Mihomo actually transitioned via Clash Verge Rev's internal
  // feat::change_clash_mode (which syncs Mihomo + GUI + tray + config.yaml).
  for (int attempt = 0; attempt < 5; ++attempt) {
    Sleep(55);
    bool conn = false;
    std::string live_mode;
    query_fn(api_url, secret, &conn, &live_mode);
    if (conn && live_mode == mode) {
      return true;
    }
  }
  return false;
}

void QueryClashProxyMode(const std::string& api_url,
                         const std::string& secret,
                         bool* out_connected,
                         std::string* out_mode) {
  if (out_connected) *out_connected = false;
  if (out_mode) out_mode->clear();

  DWORD status = 0;
  std::string body;
  // Prefer direct local Mihomo named pipe (zero external-controller / secret
  // dependency); fall back to HTTP external controller if pipe is absent.
  bool ok = SendClashPipeRequest("GET", "/configs", "", &status, &body);
  if (!ok) {
    ok = SendClashHttpWithFallback(L"GET", L"/configs", "", api_url, secret,
                                   &status, &body);
  }
  if (!ok) {
    return;
  }
  if (out_connected) *out_connected = true;

  // Match top-level `"mode":"rule"|"global"|"direct"` (skipping `dns-mode`,
  // `find-process-mode`, etc. by verifying delimiter before `"mode"`).
  size_t search_from = 0;
  while (search_from < body.size()) {
    const size_t key_pos = body.find("\"mode\"", search_from);
    if (key_pos == std::string::npos) return;
    const bool valid_prefix =
        (key_pos == 0) || body[key_pos - 1] == '{' ||
        body[key_pos - 1] == ',' ||
        std::isspace(static_cast<unsigned char>(body[key_pos - 1]));
    search_from = key_pos + 6;
    if (!valid_prefix) continue;
    const size_t colon = body.find(':', key_pos + 6);
    if (colon == std::string::npos) return;
    const size_t q1 = body.find('"', colon + 1);
    if (q1 == std::string::npos) return;
    const size_t q2 = body.find('"', q1 + 1);
    if (q2 == std::string::npos || q2 <= q1 + 1) return;
    std::string mode = body.substr(q1 + 1, q2 - q1 - 1);
    for (char& ch : mode) {
      ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    }
    if (mode == "rule" || mode == "global" || mode == "direct" ||
        mode == "script") {
      if (out_mode) *out_mode = std::move(mode);
      return;
    }
  }
}

}  // namespace

ControlCenterSnapshot QueryControlCenterSnapshot(
    const std::string& clash_api_url,
    const std::string& clash_secret) {
  ControlCenterSnapshot snap{};
  QueryAudioDevices(&snap.audio_devices);
  snap.ethernet_connected = QueryEthernetConnected();
  QueryWifiInfo(&snap.wifi_available, &snap.wifi_connected, &snap.wifi_ssid,
                &snap.wifi_signal);

  bool radio_wifi_avail = false;
  bool radio_wifi_on = false;
  QueryWinRtRadios(&radio_wifi_avail, &radio_wifi_on, &snap.bluetooth_available,
                   &snap.bluetooth_on);
  if (radio_wifi_avail) {
    snap.wifi_available = true;
    snap.wifi_radio_on = radio_wifi_on;
  } else {
    snap.wifi_radio_on = snap.wifi_connected;
  }

  QueryClashProxyMode(clash_api_url, clash_secret, &snap.clash_connected,
                      &snap.clash_mode);

  SYSTEM_POWER_STATUS sps{};
  if (GetSystemPowerStatus(&sps)) {
    snap.ac_online = (sps.ACLineStatus != 0);
    snap.has_battery =
        (sps.BatteryFlag != 128 && sps.BatteryFlag != 255 &&
         sps.BatteryLifePercent <= 100);
    snap.battery_percent =
        snap.has_battery ? static_cast<int>(sps.BatteryLifePercent) : 100;
  }
  return snap;
}

bool SetWifiRadioEnabled(bool enabled) {
  return SetWinRtRadioKindState(
      ABI::Windows::Devices::Radios::RadioKind_WiFi, enabled);
}

bool SetBluetoothRadioEnabled(bool enabled) {
  return SetWinRtRadioKindState(
      ABI::Windows::Devices::Radios::RadioKind_Bluetooth, enabled);
}

bool SetClashProxyMode(const std::string& clash_api_url,
                       const std::string& clash_secret,
                       const std::string& mode) {
  if (mode != "rule" && mode != "global" && mode != "direct") {
    return false;
  }
  // Tier 1: Trigger Clash Verge Rev's own configured global hotkey from
  // verge.yaml so Clash Verge executes feat::change_clash_mode() natively —
  // syncing Mihomo kernel, Clash Verge UI, tray checkmark, and config.yaml.
  if (TrySwitchModeViaClashVergeHotkey(mode, clash_api_url, clash_secret,
                                       &QueryClashProxyMode)) {
    return true;
  }

  // Tier 2 fallback (when hotkeys are not bound in Clash Verge Rev yet):
  // patch Mihomo kernel directly via named pipe or HTTP external controller.
  DWORD status = 0;
  const std::string body = "{\"mode\":\"" + mode + "\"}";
  bool used_pipe = SendClashPipeRequest("PATCH", "/configs", body, &status,
                                        nullptr);
  bool patched = used_pipe;
  if (!patched) {
    patched = SendClashHttpWithFallback(L"PATCH", L"/configs", body,
                                        clash_api_url, clash_secret, &status,
                                        nullptr);
  }
  if (patched) {
    // Close active connections so browsers/apps re-route immediately under
    // the new proxy mode (matching Clash Verge Rev's mode-switch behavior).
    DWORD close_status = 0;
    if (used_pipe) {
      SendClashPipeRequest("DELETE", "/connections", "", &close_status,
                           nullptr);
    } else {
      SendClashHttpWithFallback(L"DELETE", L"/connections", "", clash_api_url,
                                clash_secret, &close_status, nullptr);
    }
    // Keep Clash Verge Rev's local YAML mode lines synchronized on disk.
    SyncClashVergeYamlMode(mode);
  }
  return patched;
}

bool SetDefaultAudioOutputDevice(const std::wstring& device_id) {
  if (device_id.empty()) return false;
  Microsoft::WRL::ComPtr<IPolicyConfig> policy;
  if (FAILED(CoCreateInstance(kClsidPolicyConfigClient, nullptr, CLSCTX_ALL,
                              __uuidof(IPolicyConfig),
                              reinterpret_cast<void**>(
                                  policy.GetAddressOf()))) ||
      !policy) {
    return false;
  }
  HRESULT hr1 = policy->SetDefaultEndpoint(device_id.c_str(), eConsole);
  policy->SetDefaultEndpoint(device_id.c_str(), eMultimedia);
  policy->SetDefaultEndpoint(device_id.c_str(), eCommunications);
  return SUCCEEDED(hr1);
}

bool DisconnectActiveWifi() {
  DWORD negotiated = 0;
  HANDLE wlan = nullptr;
  if (WlanOpenHandle(2, nullptr, &negotiated, &wlan) != ERROR_SUCCESS ||
      !wlan) {
    return false;
  }
  bool disconnected = false;
  PWLAN_INTERFACE_INFO_LIST if_list = nullptr;
  if (WlanEnumInterfaces(wlan, nullptr, &if_list) == ERROR_SUCCESS && if_list) {
    for (DWORD i = 0; i < if_list->dwNumberOfItems; ++i) {
      if (if_list->InterfaceInfo[i].isState ==
          wlan_interface_state_connected) {
        if (WlanDisconnect(wlan, &if_list->InterfaceInfo[i].InterfaceGuid,
                           nullptr) == ERROR_SUCCESS) {
          disconnected = true;
        }
      }
    }
    WlanFreeMemory(if_list);
  }
  WlanCloseHandle(wlan, nullptr);
  return disconnected;
}

std::wstring QueryCurrentUserName() {
  wchar_t buf[256] = {};
  DWORD len = ARRAYSIZE(buf);
  if (GetUserNameW(buf, &len) && len > 1) {
    return std::wstring(buf, len - 1);
  }
  return L"Windows User";
}

bool QueryWindowsUpdatePending() {
  auto key_exists = [](const wchar_t* subkey) -> bool {
    HKEY key = nullptr;
    if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, subkey, 0,
                      KEY_READ | KEY_WOW64_64KEY, &key) == ERROR_SUCCESS) {
      RegCloseKey(key);
      return true;
    }
    return false;
  };

  if (key_exists(L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\"
                 L"WindowsUpdate\\Auto Update\\RebootRequired")) {
    return true;
  }
  if (key_exists(L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\"
                 L"Component Based Servicing\\RebootPending")) {
    return true;
  }
  if (key_exists(L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\"
                 L"Component Based Servicing\\PackagesPending")) {
    return true;
  }
  return false;
}

bool InitiatePowerActionWithUpdates(bool restart, bool install_updates) {
  HANDLE token = nullptr;
  if (OpenProcessToken(GetCurrentProcess(),
                       TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token)) {
    TOKEN_PRIVILEGES tkp{};
    if (LookupPrivilegeValueW(nullptr, SE_SHUTDOWN_NAME,
                              &tkp.Privileges[0].Luid)) {
      tkp.PrivilegeCount = 1;
      tkp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
      AdjustTokenPrivileges(token, FALSE, &tkp, 0, nullptr, nullptr);
    }
    CloseHandle(token);
  }

  DWORD flags = restart ? SHUTDOWN_RESTART
                        : (SHUTDOWN_POWEROFF | SHUTDOWN_HYBRID);
  if (install_updates) {
#ifndef SHUTDOWN_INSTALL_UPDATES
    constexpr DWORD kShutdownInstallUpdates = 0x00000040u;
    flags |= kShutdownInstallUpdates;
#else
    flags |= SHUTDOWN_INSTALL_UPDATES;
#endif
  }
  const DWORD reason =
      SHTDN_REASON_MAJOR_OPERATINGSYSTEM |
      (install_updates ? SHTDN_REASON_MINOR_UPGRADE : SHTDN_REASON_MINOR_OTHER);

  const DWORD err =
      InitiateShutdownW(nullptr, nullptr, 0, flags, reason);
  if (err == ERROR_SUCCESS) {
    return true;
  }
  // Clean fallback to shutdown.exe
  const wchar_t* params = restart ? L"/r /t 0" : L"/s /t 0";
  HINSTANCE r =
      ShellExecuteW(nullptr, L"open", L"shutdown.exe", params, nullptr, SW_HIDE);
  return reinterpret_cast<intptr_t>(r) > 32;
}

std::vector<StartMenuAppEntry> EnumerateStartMenuAppsWithIcons(int icon_size) {
  std::vector<StartMenuAppEntry> apps;
  std::unordered_set<std::wstring> seen;
  std::unordered_set<std::wstring> seen_targets;

  auto scan_known = [&](REFKNOWNFOLDERID fid) {
    PWSTR path = nullptr;
    if (SUCCEEDED(SHGetKnownFolderPath(fid, 0, nullptr, &path)) && path) {
      ScanShortcutsRecursive(std::wstring(path), 0, &seen, &seen_targets,
                             &apps);
      CoTaskMemFree(path);
    }
  };

  scan_known(FOLDERID_Programs);
  scan_known(FOLDERID_CommonPrograms);

  std::sort(apps.begin(), apps.end(),
            [](const StartMenuAppEntry& a, const StartMenuAppEntry& b) {
              return ToLowerW(a.name) < ToLowerW(b.name);
            });

  std::vector<StartMenuAppEntry> valid_apps;
  valid_apps.reserve(apps.size());

  Microsoft::WRL::ComPtr<IWICImagingFactory> wic;
  if (SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                 CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic))) &&
      wic) {
    for (auto& app : apps) {
      bool icon_ok = false;
      // Try target executable icon first (avoids generic shortcut overlay/blank
      // icons), then fall back to the .lnk itself for custom-icon shortcuts.
      const std::wstring* sources[2] = {&app.target_path, &app.shortcut_path};
      for (const std::wstring* src : sources) {
        if (!src || src->empty()) continue;
        SHFILEINFOW sfi{};
        if (SHGetFileInfoW(src->c_str(), 0, &sfi, sizeof(sfi),
                           SHGFI_ICON | SHGFI_LARGEICON) &&
            sfi.hIcon) {
          std::vector<uint8_t> pixels;
          const bool ok = RasterizeIconOffThread(wic.Get(), sfi.hIcon,
                                                 icon_size, &pixels);
          DestroyIcon(sfi.hIcon);
          if (ok && HasVisibleIconPixels(pixels)) {
            app.icon_prgba = std::move(pixels);
            icon_ok = true;
            break;
          }
        }
      }
      if (icon_ok) {
        valid_apps.push_back(std::move(app));
      }
    }
  }
  return valid_apps;
}

}  // namespace shell_panels
