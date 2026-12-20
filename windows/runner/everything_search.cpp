#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include "everything_search.h"

#include "process_elevation.h"

#include <objbase.h>
#include <shellapi.h>
#include <shlobj.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstring>
#include <cwctype>
#include <utility>

namespace {

// Official voidtools Everything IPC2 protocol constants (Everything_IPC.h).
constexpr wchar_t kEverythingIpcClassDefault[] =
    L"EVERYTHING_TASKBAR_NOTIFICATION";
constexpr wchar_t kEverythingIpcClassAlpha15[] =
    L"EVERYTHING_TASKBAR_NOTIFICATION_(1.5a)";
constexpr wchar_t kReplyWindowClass[] = L"LIQUID_GLASS_EVERYTHING_IPC_REPLY";

constexpr ULONG_PTR kEverythingCopyDataQuery2W = 18;
constexpr DWORD kReplyCopyDataId = 0x4C474556u;  // 'LGEV'

constexpr DWORD kIpcFlagFolder = 0x00000001u;
constexpr DWORD kIpcFlagDrive = 0x00000002u;

constexpr DWORD kIpcRequestName = 0x00000001u;
constexpr DWORD kIpcRequestPath = 0x00000002u;
constexpr DWORD kIpcRequestSize = 0x00000010u;
constexpr DWORD kIpcRequestDateModified = 0x00000040u;

constexpr DWORD kIpcSortNameAsc = 1u;
constexpr DWORD kIpcSortDateModifiedDesc = 14u;
constexpr DWORD kIpcSortRunCountDesc = 20u;

constexpr UINT kIpcSendTimeoutMs = 1200;

#pragma pack(push, 1)
struct EverythingIpcQuery2Header {
  DWORD reply_hwnd;
  DWORD reply_copydata_message;
  DWORD search_flags;
  DWORD offset;
  DWORD max_results;
  DWORD request_flags;
  DWORD sort_type;
};

struct EverythingIpcList2Header {
  DWORD totitems;
  DWORD numitems;
  DWORD offset;
  DWORD request_flags;
  DWORD sort_type;
};

struct EverythingIpcItem2 {
  DWORD flags;
  DWORD data_offset;
};
#pragma pack(pop)

static_assert(sizeof(EverythingIpcQuery2Header) == 28,
              "Unexpected EVERYTHING_IPC_QUERY2 size");
static_assert(sizeof(EverythingIpcList2Header) == 20,
              "Unexpected EVERYTHING_IPC_LIST2 size");
static_assert(sizeof(EverythingIpcItem2) == 8,
              "Unexpected EVERYTHING_IPC_ITEM2 size");

std::wstring Utf8ToWideLocal(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int len = MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

std::wstring ToLowerWide(std::wstring s) {
  for (wchar_t& ch : s) {
    ch = static_cast<wchar_t>(std::towlower(ch));
  }
  return s;
}

std::wstring TrimWide(std::wstring s) {
  while (!s.empty() && std::iswspace(s.front())) s.erase(s.begin());
  while (!s.empty() && std::iswspace(s.back())) s.pop_back();
  return s;
}

HWND FindEverythingIpcWindow() {
  HWND hwnd = FindWindowW(kEverythingIpcClassDefault, nullptr);
  if (hwnd) return hwnd;
  return FindWindowW(kEverythingIpcClassAlpha15, nullptr);
}

DWORD SortModeToIpcConstant(const std::string& sort_mode) {
  if (sort_mode == "dateModified") return kIpcSortDateModifiedDesc;
  if (sort_mode == "name") return kIpcSortNameAsc;
  return kIpcSortRunCountDesc;
}

std::wstring ApplyCategoryFilter(const std::wstring& raw_query,
                                 const std::string& filter) {
  const std::wstring q = TrimWide(raw_query);
  if (q.empty()) return {};
  if (filter == "apps") {
    return L"ext:exe;lnk;msi;bat;cmd;appref-ms " + q;
  }
  if (filter == "folders") {
    return L"folder: " + q;
  }
  if (filter == "docs") {
    return L"ext:pdf;doc;docx;xls;xlsx;ppt;pptx;txt;md;csv;rtf;epub;json;yaml;yml;xml " +
           q;
  }
  if (filter == "images") {
    return L"ext:png;jpg;jpeg;webp;gif;bmp;svg;ico;psd;heic;raw;tif;tiff " + q;
  }
  if (filter == "videos") {
    return L"ext:mp4;mkv;avi;mov;wmv;flv;webm;m4v;ts;mp3;flac;wav;aac;ogg " + q;
  }
  return q;
}

int64_t FileTime64ToUnixSeconds(uint64_t ft) {
  constexpr uint64_t kEpochDiff100Ns = 116444736000000000ULL;
  if (ft == 0 || ft == 0xFFFFFFFFFFFFFFFFULL || ft <= kEpochDiff100Ns) {
    return 0;
  }
  return static_cast<int64_t>((ft - kEpochDiff100Ns) / 10000000ULL);
}

struct ReplyCaptureContext {
  DWORD expected_reply_id = 0;
  bool received = false;
  uint32_t total_count = 0;
  std::vector<EverythingSearchItem> items;
};

bool ParseEverythingList2(const uint8_t* data,
                          size_t cb_data,
                          uint32_t* out_total,
                          std::vector<EverythingSearchItem>* out_items) {
  if (!data || cb_data < sizeof(EverythingIpcList2Header) || !out_items) {
    return false;
  }
  EverythingIpcList2Header hdr{};
  std::memcpy(&hdr, data, sizeof(hdr));
  if (out_total) {
    *out_total = hdr.totitems;
  }

  const size_t items_offset = sizeof(EverythingIpcList2Header);
  const size_t max_possible =
      (cb_data - items_offset) / sizeof(EverythingIpcItem2);
  const size_t count = std::min<size_t>(hdr.numitems, max_possible);

  out_items->clear();
  out_items->reserve(count);

  auto read_wide_str = [&](size_t* cursor, std::wstring* dst) -> bool {
    if (*cursor + sizeof(DWORD) > cb_data) return false;
    DWORD char_len = 0;
    std::memcpy(&char_len, data + *cursor, sizeof(DWORD));
    *cursor += sizeof(DWORD);
    // Everything IPC2 stores a null-terminated UTF-16 string of (char_len + 1)
    // WCHARs immediately after the DWORD length prefix.
    const size_t byte_len = (static_cast<size_t>(char_len) + 1u) * sizeof(wchar_t);
    if (char_len > 32768 || *cursor + byte_len > cb_data) {
      return false;
    }
    dst->assign(reinterpret_cast<const wchar_t*>(data + *cursor), char_len);
    *cursor += byte_len;
    return true;
  };

  for (size_t i = 0; i < count; ++i) {
    EverythingIpcItem2 rec{};
    std::memcpy(&rec, data + items_offset + i * sizeof(EverythingIpcItem2),
                sizeof(rec));
    if (rec.data_offset >= cb_data) {
      continue;
    }

    size_t cursor = rec.data_offset;
    EverythingSearchItem item{};
    item.is_folder = ((rec.flags & (kIpcFlagFolder | kIpcFlagDrive)) != 0);

    bool ok = true;
    if ((hdr.request_flags & kIpcRequestName) != 0) {
      ok = ok && read_wide_str(&cursor, &item.name);
    }
    if ((hdr.request_flags & kIpcRequestPath) != 0) {
      ok = ok && read_wide_str(&cursor, &item.parent_path);
    }
    if ((hdr.request_flags & kIpcRequestSize) != 0) {
      if (ok && cursor + sizeof(int64_t) <= cb_data) {
        std::memcpy(&item.size_bytes, data + cursor, sizeof(int64_t));
        cursor += sizeof(int64_t);
      } else {
        ok = false;
      }
    }
    if ((hdr.request_flags & kIpcRequestDateModified) != 0) {
      if (ok && cursor + sizeof(uint64_t) <= cb_data) {
        uint64_t ft = 0;
        std::memcpy(&ft, data + cursor, sizeof(uint64_t));
        cursor += sizeof(uint64_t);
        item.modified_sec = FileTime64ToUnixSeconds(ft);
      } else {
        ok = false;
      }
    }

    if (!ok || item.name.empty()) {
      continue;
    }
    if (item.is_folder) {
      item.size_bytes = -1;
    }
    if (item.parent_path.empty()) {
      item.full_path = item.name;
    } else if (item.parent_path.back() == L'\\' ||
               item.parent_path.back() == L'/') {
      item.full_path = item.parent_path + item.name;
    } else {
      item.full_path = item.parent_path + L"\\" + item.name;
    }
    out_items->push_back(std::move(item));
  }
  return true;
}

LRESULT CALLBACK ReplyWndProc(HWND hwnd,
                              UINT msg,
                              WPARAM wparam,
                              LPARAM lparam) {
  if (msg == WM_COPYDATA) {
    auto* ctx = reinterpret_cast<ReplyCaptureContext*>(
        GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    const auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (ctx && cds && cds->dwData == ctx->expected_reply_id && cds->lpData &&
        cds->cbData >= sizeof(EverythingIpcList2Header)) {
      ctx->received = ParseEverythingList2(
          static_cast<const uint8_t*>(cds->lpData), cds->cbData,
          &ctx->total_count, &ctx->items);
      return TRUE;
    }
    return FALSE;
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}

HWND CreateReplyMessageWindow() {
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = &ReplyWndProc;
  wc.hInstance = hinst;
  wc.lpszClassName = kReplyWindowClass;
  RegisterClassExW(&wc);

  HWND hwnd = CreateWindowExW(0, kReplyWindowClass, L"", 0, 0, 0, 0, 0,
                              HWND_MESSAGE, nullptr, hinst, nullptr);
  if (hwnd) {
    ChangeWindowMessageFilterEx(hwnd, WM_COPYDATA, MSGFLT_ALLOW, nullptr);
  }
  return hwnd;
}

bool ExecuteIpc2QueryOnWindow(HWND reply_hwnd,
                              const std::wstring& query,
                              DWORD sort_const,
                              int max_results,
                              EverythingSearchResult* out) {
  if (!reply_hwnd || !out) return false;
  HWND target = FindEverythingIpcWindow();
  if (!target) {
    out->everything_running = false;
    out->succeeded = false;
    return false;
  }
  out->everything_running = true;

  const DWORD clamped_max =
      static_cast<DWORD>(std::clamp(max_results, 1, 100));
  const size_t query_bytes = (query.size() + 1u) * sizeof(wchar_t);
  std::vector<uint8_t> buf(sizeof(EverythingIpcQuery2Header) + query_bytes, 0);

  static std::atomic<uint32_t> s_reply_seq{0};
  const DWORD reply_id =
      (kReplyCopyDataId & 0xFFFF0000u) |
      ((s_reply_seq.fetch_add(1, std::memory_order_relaxed) + 1u) & 0xFFFFu);

  EverythingIpcQuery2Header hdr{};
  hdr.reply_hwnd = static_cast<DWORD>(reinterpret_cast<uintptr_t>(reply_hwnd));
  hdr.reply_copydata_message = reply_id;
  hdr.search_flags = 0;
  hdr.offset = 0;
  hdr.max_results = clamped_max;
  hdr.request_flags = kIpcRequestName | kIpcRequestPath | kIpcRequestSize |
                      kIpcRequestDateModified;
  hdr.sort_type = sort_const;

  std::memcpy(buf.data(), &hdr, sizeof(hdr));
  std::memcpy(buf.data() + sizeof(hdr), query.c_str(), query_bytes);

  ReplyCaptureContext ctx{};
  ctx.expected_reply_id = reply_id;
  SetWindowLongPtrW(reply_hwnd, GWLP_USERDATA,
                    reinterpret_cast<LONG_PTR>(&ctx));

  COPYDATASTRUCT cds{};
  cds.dwData = kEverythingCopyDataQuery2W;
  cds.cbData = static_cast<DWORD>(buf.size());
  cds.lpData = buf.data();

  DWORD_PTR send_result = 0;
  const LRESULT ok = SendMessageTimeoutW(
      target, WM_COPYDATA, reinterpret_cast<WPARAM>(reply_hwnd),
      reinterpret_cast<LPARAM>(&cds), SMTO_ABORTIFHUNG | SMTO_NORMAL,
      kIpcSendTimeoutMs, &send_result);

  if (ok != 0 && send_result != 0 && !ctx.received) {
    // Everything executes queries asynchronously and delivers the result back
    // to |reply_hwnd| via WM_COPYDATA. Pump this thread's message queue until
    // the reply arrives or timeout elapses.
    const ULONGLONG deadline = GetTickCount64() + kIpcSendTimeoutMs;
    while (!ctx.received) {
      const ULONGLONG now = GetTickCount64();
      if (now >= deadline) break;
      const DWORD remaining = static_cast<DWORD>(deadline - now);
      const DWORD wait_rc =
          MsgWaitForMultipleObjects(0, nullptr, FALSE, remaining, QS_ALLINPUT);
      if (wait_rc == WAIT_TIMEOUT || wait_rc == WAIT_FAILED) {
        break;
      }
      MSG msg{};
      while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
        if (msg.message == WM_QUIT) {
          break;
        }
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
      }
    }
  }

  SetWindowLongPtrW(reply_hwnd, GWLP_USERDATA, 0);

  if (ok != 0 && ctx.received) {
    out->succeeded = true;
    out->total_count = ctx.total_count;
    out->items = std::move(ctx.items);
    return true;
  }
  out->succeeded = false;
  return false;
}

bool RasterizeHiconToPrgba(IWICImagingFactory* wic,
                           HICON hicon,
                           int target_size,
                           std::vector<uint8_t>* out_pixels) {
  if (!wic || !hicon || target_size <= 0 || !out_pixels) {
    return false;
  }

  Microsoft::WRL::ComPtr<IWICBitmap> wic_bmp;
  if (FAILED(wic->CreateBitmapFromHICON(hicon, &wic_bmp)) || !wic_bmp) {
    return false;
  }

  Microsoft::WRL::ComPtr<IWICBitmapScaler> scaler;
  if (FAILED(wic->CreateBitmapScaler(&scaler)) || !scaler) {
    return false;
  }
  if (FAILED(scaler->Initialize(wic_bmp.Get(),
                                static_cast<UINT>(target_size),
                                static_cast<UINT>(target_size),
                                WICBitmapInterpolationModeFant))) {
    return false;
  }

  Microsoft::WRL::ComPtr<IWICFormatConverter> converter;
  if (FAILED(wic->CreateFormatConverter(&converter)) || !converter) {
    return false;
  }
  if (FAILED(converter->Initialize(scaler.Get(), GUID_WICPixelFormat32bppPRGBA,
                                   WICBitmapDitherTypeNone, nullptr, 0.0,
                                   WICBitmapPaletteTypeCustom))) {
    return false;
  }

  const UINT stride = static_cast<UINT>(target_size) * 4u;
  const UINT buf_size = stride * static_cast<UINT>(target_size);
  out_pixels->assign(buf_size, 0);
  return SUCCEEDED(converter->CopyPixels(nullptr, stride, buf_size,
                                         out_pixels->data()));
}

std::wstring ExtractExtensionLower(const std::wstring& filename) {
  const size_t dot = filename.find_last_of(L'.');
  if (dot == std::wstring::npos || dot + 1 >= filename.size()) {
    return {};
  }
  return ToLowerWide(filename.substr(dot));
}

bool HasPerFileUniqueIcon(const std::wstring& ext_lower) {
  return ext_lower == L".exe" || ext_lower == L".lnk" || ext_lower == L".ico" ||
         ext_lower == L".url" || ext_lower == L".scr";
}

bool ReadRegStringValue(HKEY root,
                        const wchar_t* subkey,
                        const wchar_t* value_name,
                        std::wstring* out) {
  if (!out) return false;
  wchar_t buf[MAX_PATH * 2] = {};
  DWORD cb = sizeof(buf);
  DWORD type = 0;
  if (RegGetValueW(root, subkey, value_name, RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ,
                   &type, buf, &cb) == ERROR_SUCCESS &&
      buf[0] != L'\0') {
    out->assign(buf);
    return true;
  }
  return false;
}

bool FileExistsW(const std::wstring& path) {
  if (path.empty()) return false;
  const DWORD attr = GetFileAttributesW(path.c_str());
  return attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

}  // namespace

EverythingSearch::~EverythingSearch() {
  Stop();
}

const FlutterDesktopPixelBuffer* EverythingSearch::CopyAtlasCallback(
    size_t /*width*/,
    size_t /*height*/,
    void* user_data) {
  auto* weak_ptr = static_cast<std::weak_ptr<AtlasSharedState>*>(user_data);
  if (!weak_ptr) return nullptr;
  auto state = weak_ptr->lock();
  if (!state || state->shutting_down.load(std::memory_order_acquire)) {
    return nullptr;
  }

  std::lock_guard<std::mutex> lock(state->mutex);
  if (!state->alive || state->shutting_down.load(std::memory_order_acquire) ||
      !state->latest_frame || state->latest_frame->pixels.empty()) {
    return nullptr;
  }

  AtlasSlot* chosen = nullptr;
  for (size_t i = 0; i < state->pool.size(); ++i) {
    if (!state->pool[i].in_use) {
      chosen = &state->pool[i];
      chosen->owner = state.get();
      break;
    }
  }
  if (!chosen) return nullptr;

  chosen->in_use = true;
  chosen->self_pin = state;
  chosen->keep_alive = state->latest_frame;
  chosen->descriptor.buffer = chosen->keep_alive->pixels.data();
  chosen->descriptor.width = chosen->keep_alive->width;
  chosen->descriptor.height = chosen->keep_alive->height;
  chosen->descriptor.release_callback = &EverythingSearch::ReleaseAtlasCallback;
  chosen->descriptor.release_context = chosen;
  return &chosen->descriptor;
}

void EverythingSearch::ReleaseAtlasCallback(void* context) {
  auto* slot = static_cast<AtlasSlot*>(context);
  if (!slot || !slot->owner) return;

  AtlasSharedState* state = slot->owner;
  std::shared_ptr<AtlasSharedState> state_pin;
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

void EverythingSearch::UnregisterAtlasCallback(void* user_data) {
  delete static_cast<std::weak_ptr<AtlasSharedState>*>(user_data);
}

bool EverythingSearch::InitAtlas(
    FlutterDesktopTextureRegistrarRef tex_registrar) {
  if (!tex_registrar) return false;
  tex_registrar_ = tex_registrar;
  atlas_state_ = std::make_shared<AtlasSharedState>();
  for (size_t i = 0; i < kAtlasPoolSize; ++i) {
    atlas_state_->pool[i].owner = atlas_state_.get();
  }

  auto placeholder = std::make_shared<AtlasFrameBuffer>();
  placeholder->width = 1;
  placeholder->height = 1;
  placeholder->pixels.assign(4, 0);
  atlas_state_->latest_frame = std::move(placeholder);

  atlas_user_data_ = new std::weak_ptr<AtlasSharedState>(atlas_state_);
  FlutterDesktopTextureInfo info{};
  info.type = kFlutterDesktopPixelBufferTexture;
  info.pixel_buffer_config.callback = &EverythingSearch::CopyAtlasCallback;
  info.pixel_buffer_config.user_data = atlas_user_data_;

  atlas_texture_id_ =
      FlutterDesktopTextureRegistrarRegisterExternalTexture(tex_registrar_,
                                                            &info);
  if (atlas_texture_id_ < 0) {
    delete atlas_user_data_;
    atlas_user_data_ = nullptr;
    atlas_state_.reset();
    tex_registrar_ = nullptr;
    return false;
  }
  return true;
}

void EverythingSearch::ShutdownAtlas() {
  if (atlas_state_) {
    atlas_state_->shutting_down.store(true, std::memory_order_release);
    std::lock_guard<std::mutex> lock(atlas_state_->mutex);
    atlas_state_->alive = false;
    atlas_state_->latest_frame.reset();
  }
  if (tex_registrar_ && atlas_texture_id_ >= 0) {
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        tex_registrar_, atlas_texture_id_,
        &EverythingSearch::UnregisterAtlasCallback, atlas_user_data_);
    atlas_user_data_ = nullptr;
    atlas_texture_id_ = -1;
  } else if (atlas_user_data_) {
    delete atlas_user_data_;
    atlas_user_data_ = nullptr;
  }
  atlas_state_.reset();
  tex_registrar_ = nullptr;
  atlas_pixels_.clear();
  atlas_pixels_.shrink_to_fit();
  icon_key_to_slot_.clear();
  slot_to_key_.fill({});
  slot_last_used_.fill(0);
  atlas_dirty_ = false;
}

void EverythingSearch::PublishAtlasIfDirty() {
  if (!atlas_dirty_ || !atlas_state_ || !tex_registrar_ ||
      atlas_texture_id_ < 0 || atlas_pixels_.empty()) {
    return;
  }
  auto frame = std::make_shared<AtlasFrameBuffer>();
  frame->width = kAtlasWidth;
  frame->height = kAtlasHeight;
  frame->pixels = atlas_pixels_;
  {
    std::lock_guard<std::mutex> lock(atlas_state_->mutex);
    if (!atlas_state_->alive ||
        atlas_state_->shutting_down.load(std::memory_order_acquire)) {
      return;
    }
    atlas_state_->latest_frame = std::move(frame);
  }
  atlas_dirty_ = false;
  FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
      tex_registrar_, atlas_texture_id_);
}

int EverythingSearch::AllocateLruSlot(const std::wstring& key) {
  auto it = icon_key_to_slot_.find(key);
  if (it != icon_key_to_slot_.end()) {
    const int slot = it->second.slot;
    it->second.last_used = ++lru_clock_;
    slot_last_used_[static_cast<size_t>(slot)] = it->second.last_used;
    return slot;
  }

  int chosen = -1;
  uint64_t oldest_tick = UINT64_MAX;
  for (int i = 0; i < kAtlasMaxSlots; ++i) {
    if (slot_to_key_[static_cast<size_t>(i)].empty()) {
      chosen = i;
      break;
    }
    if (slot_last_used_[static_cast<size_t>(i)] < oldest_tick) {
      oldest_tick = slot_last_used_[static_cast<size_t>(i)];
      chosen = i;
    }
  }
  if (chosen < 0) return -1;

  const std::wstring& prev_key = slot_to_key_[static_cast<size_t>(chosen)];
  if (!prev_key.empty()) {
    icon_key_to_slot_.erase(prev_key);
  }
  const uint64_t tick = ++lru_clock_;
  slot_to_key_[static_cast<size_t>(chosen)] = key;
  slot_last_used_[static_cast<size_t>(chosen)] = tick;
  icon_key_to_slot_[key] = SlotCacheEntry{chosen, tick};
  return chosen;
}

void EverythingSearch::WriteAtlasCell(int slot_index,
                                      const std::vector<uint8_t>& cell_rgba) {
  if (slot_index < 0 || slot_index >= kAtlasMaxSlots ||
      cell_rgba.size() !=
          static_cast<size_t>(kIconInnerSize) * kIconInnerSize * 4u) {
    return;
  }
  if (atlas_pixels_.empty()) {
    atlas_pixels_.assign(
        static_cast<size_t>(kAtlasWidth) * kAtlasHeight * 4u, 0);
  }

  const int col = slot_index % kAtlasCols;
  const int row = slot_index / kAtlasCols;
  const int base_x = col * kIconCellSize;
  const int base_y = row * kIconCellSize;

  // Clear entire 64x64 cell including 2px bleed guard.
  for (int y = 0; y < kIconCellSize; ++y) {
    uint8_t* dst = atlas_pixels_.data() +
                   (static_cast<size_t>(base_y + y) * kAtlasWidth + base_x) * 4u;
    std::memset(dst, 0, static_cast<size_t>(kIconCellSize) * 4u);
  }

  const size_t inner_row_bytes = static_cast<size_t>(kIconInnerSize) * 4u;
  for (int y = 0; y < kIconInnerSize; ++y) {
    const uint8_t* src = cell_rgba.data() + static_cast<size_t>(y) * inner_row_bytes;
    uint8_t* dst =
        atlas_pixels_.data() +
        (static_cast<size_t>(base_y + kIconInnerPad + y) * kAtlasWidth +
         base_x + kIconInnerPad) *
            4u;
    std::memcpy(dst, src, inner_row_bytes);
  }
  atlas_dirty_ = true;
}

int EverythingSearch::EnsureIconSlot(const EverythingSearchItem& item,
                                     void* wic_factory_ptr) {
  if (atlas_texture_id_ < 0 || !wic_factory_ptr) {
    return -1;
  }

  std::wstring key;
  std::wstring ext_lower;
  bool use_unique_path = false;
  if (item.is_folder) {
    key = L"<folder>";
  } else {
    ext_lower = ExtractExtensionLower(item.name);
    if (HasPerFileUniqueIcon(ext_lower)) {
      key = L"file:" + ToLowerWide(item.full_path);
      use_unique_path = true;
    } else {
      key = L"ext:" + ext_lower;
    }
  }

  auto existing = icon_key_to_slot_.find(key);
  if (existing != icon_key_to_slot_.end()) {
    const int slot = existing->second.slot;
    existing->second.last_used = ++lru_clock_;
    slot_last_used_[static_cast<size_t>(slot)] = existing->second.last_used;
    return slot;
  }

  SHFILEINFOW sfi{};
  HICON hicon = nullptr;
  if (item.is_folder) {
    if (SHGetFileInfoW(L"folder", FILE_ATTRIBUTE_DIRECTORY, &sfi, sizeof(sfi),
                       SHGFI_ICON | SHGFI_LARGEICON |
                           SHGFI_USEFILEATTRIBUTES) != 0) {
      hicon = sfi.hIcon;
    }
  } else if (use_unique_path) {
    if (SHGetFileInfoW(item.full_path.c_str(), 0, &sfi, sizeof(sfi),
                       SHGFI_ICON | SHGFI_LARGEICON) != 0) {
      hicon = sfi.hIcon;
    }
    if (!hicon) {
      const std::wstring probe =
          ext_lower.empty() ? L"file" : (L"file" + ext_lower);
      if (SHGetFileInfoW(probe.c_str(), FILE_ATTRIBUTE_NORMAL, &sfi,
                         sizeof(sfi),
                         SHGFI_ICON | SHGFI_LARGEICON |
                             SHGFI_USEFILEATTRIBUTES) != 0) {
        hicon = sfi.hIcon;
      }
    }
  } else {
    const std::wstring probe =
        ext_lower.empty() ? L"file" : (L"file" + ext_lower);
    if (SHGetFileInfoW(probe.c_str(), FILE_ATTRIBUTE_NORMAL, &sfi, sizeof(sfi),
                       SHGFI_ICON | SHGFI_LARGEICON |
                           SHGFI_USEFILEATTRIBUTES) != 0) {
      hicon = sfi.hIcon;
    }
  }

  if (!hicon) {
    return -1;
  }

  std::vector<uint8_t> rgba;
  const bool raster_ok = RasterizeHiconToPrgba(
      static_cast<IWICImagingFactory*>(wic_factory_ptr), hicon, kIconInnerSize,
      &rgba);
  DestroyIcon(hicon);
  if (!raster_ok) {
    return -1;
  }

  const int slot = AllocateLruSlot(key);
  if (slot < 0) return -1;
  WriteAtlasCell(slot, rgba);
  return slot;
}

bool EverythingSearch::Start(FlutterDesktopTextureRegistrarRef tex_registrar,
                             ResultCallback on_result) {
  Stop();
  on_result_ = std::move(on_result);
  if (tex_registrar) {
    InitAtlas(tex_registrar);
  }
  {
    std::lock_guard<std::mutex> lock(mutex_);
    stop_ = false;
    has_pending_ = false;
  }
  worker_thread_ = std::thread(&EverythingSearch::WorkerLoop, this);
  return true;
}

void EverythingSearch::Stop() {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    stop_ = true;
    has_pending_ = false;
  }
  cv_.notify_all();
  if (worker_thread_.joinable()) {
    worker_thread_.join();
  }
  ShutdownAtlas();
  on_result_ = nullptr;
}

void EverythingSearch::RequestSearch(int64_t request_id,
                                     const std::string& query_utf8,
                                     const std::string& filter,
                                     const std::string& sort_mode,
                                     int max_results) {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (stop_) return;
    pending_.request_id = request_id;
    pending_.query_utf8 = query_utf8;
    pending_.filter = filter;
    pending_.sort_mode = sort_mode;
    pending_.max_results = max_results;
    has_pending_ = true;
  }
  cv_.notify_one();
}

void EverythingSearch::WorkerLoop() {
  const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  const bool com_init = SUCCEEDED(com_hr);

  Microsoft::WRL::ComPtr<IWICImagingFactory> wic;
  if (com_init) {
    CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                     IID_PPV_ARGS(&wic));
  }

  HWND reply_hwnd = CreateReplyMessageWindow();

  while (true) {
    PendingQuery req{};
    {
      std::unique_lock<std::mutex> lock(mutex_);
      cv_.wait(lock, [this]() { return stop_ || has_pending_; });
      if (stop_) break;
      req = std::move(pending_);
      has_pending_ = false;
    }

    EverythingSearchResult res{};
    res.request_id = req.request_id;
    res.query = req.query_utf8;

    const std::wstring raw_wide = Utf8ToWideLocal(req.query_utf8);
    const std::wstring effective_query =
        ApplyCategoryFilter(raw_wide, req.filter);

    if (effective_query.empty()) {
      res.everything_running = IsEverythingRunning();
      res.succeeded = res.everything_running;
    } else if (reply_hwnd) {
      ExecuteIpc2QueryOnWindow(reply_hwnd, effective_query,
                               SortModeToIpcConstant(req.sort_mode),
                               req.max_results, &res);

      // Populate icons inside our isolated 8x8 search atlas (skip if a newer
      // query already superseded this one).
      if (res.succeeded && wic && atlas_texture_id_ >= 0) {
        bool superseded = false;
        for (size_t i = 0; i < res.items.size(); ++i) {
          {
            std::lock_guard<std::mutex> lock(mutex_);
            if (stop_ || has_pending_) {
              superseded = true;
              break;
            }
          }
          // Extract real icons for top 32 items; remaining share cached ext/folder icons.
          res.items[i].icon_slot = EnsureIconSlot(res.items[i], wic.Get());
        }
        PublishAtlasIfDirty();
        if (superseded) {
          continue;
        }
      }
    }

    // Drop stale response if user already typed a newer query.
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (stop_ || has_pending_) {
        continue;
      }
    }

    if (on_result_) {
      on_result_(std::move(res));
    }
  }

  if (reply_hwnd) {
    DestroyWindow(reply_hwnd);
  }
  wic.Reset();
  if (com_init) {
    CoUninitialize();
  }
}

EverythingSearchResult EverythingSearch::QuerySync(const std::wstring& query,
                                                   const std::string& sort_mode,
                                                   int max_results) {
  EverythingSearchResult res{};
  HWND reply_hwnd = CreateReplyMessageWindow();
  if (!reply_hwnd) {
    res.everything_running = IsEverythingRunning();
    return res;
  }
  ExecuteIpc2QueryOnWindow(reply_hwnd, query, SortModeToIpcConstant(sort_mode),
                           max_results, &res);
  DestroyWindow(reply_hwnd);
  return res;
}

bool EverythingSearch::IsEverythingRunning() {
  return FindEverythingIpcWindow() != nullptr;
}

std::wstring EverythingSearch::FindEverythingExePath() {
  // 1. Live IPC window process path if already running.
  if (HWND ipc = FindEverythingIpcWindow()) {
    DWORD pid = 0;
    GetWindowThreadProcessId(ipc, &pid);
    if (pid != 0) {
      HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
      if (proc) {
        wchar_t buf[MAX_PATH * 2] = {};
        DWORD len = ARRAYSIZE(buf);
        std::wstring path;
        if (QueryFullProcessImageNameW(proc, 0, buf, &len) && len > 0) {
          path.assign(buf, len);
        }
        CloseHandle(proc);
        if (FileExistsW(path)) return path;
      }
    }
  }

  // 2. Registry App Paths / voidtools Uninstall keys.
  std::wstring reg_path;
  if (ReadRegStringValue(
          HKEY_LOCAL_MACHINE,
          L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\App Paths\\Everything.exe",
          nullptr, &reg_path) &&
      FileExistsW(reg_path)) {
    return reg_path;
  }
  if (ReadRegStringValue(HKEY_LOCAL_MACHINE, L"SOFTWARE\\voidtools\\Everything",
                         L"InstallLocation", &reg_path)) {
    std::wstring candidate = reg_path + L"\\Everything.exe";
    if (FileExistsW(candidate)) return candidate;
  }
  if (ReadRegStringValue(
          HKEY_LOCAL_MACHINE,
          L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Everything",
          L"DisplayIcon", &reg_path)) {
    const size_t comma = reg_path.find(L',');
    if (comma != std::wstring::npos) reg_path.resize(comma);
    if (!reg_path.empty() && reg_path.front() == L'"' &&
        reg_path.back() == L'"') {
      reg_path = reg_path.substr(1, reg_path.size() - 2);
    }
    if (FileExistsW(reg_path)) return reg_path;
  }

  // 3. Common installation directories.
  static constexpr const wchar_t* kCandidates[] = {
      L"C:\\Program Files\\Everything\\Everything.exe",
      L"C:\\Program Files\\Everything 1.5a\\Everything64.exe",
      L"C:\\Program Files (x86)\\Everything\\Everything.exe",
  };
  for (const wchar_t* c : kCandidates) {
    if (FileExistsW(c)) return c;
  }
  return {};
}

bool EverythingSearch::LaunchEverythingBackground() {
  const std::wstring exe = FindEverythingExePath();
  if (exe.empty()) return false;
  return process_elevation::LaunchUnelevated(exe, L"-startup");
}

bool EverythingSearch::OpenInEverythingWindow(const std::wstring& query) {
  const std::wstring exe = FindEverythingExePath();
  if (exe.empty()) return false;
  std::wstring params;
  if (!query.empty()) {
    std::wstring escaped;
    escaped.reserve(query.size() + 4);
    for (wchar_t ch : query) {
      if (ch == L'"') escaped += L"\\\"";
      else escaped.push_back(ch);
    }
    params = L"-s \"" + escaped + L"\"";
  }
  return process_elevation::LaunchUnelevated(exe, params);
}

bool EverythingSearch::OpenResultPath(const std::wstring& full_path) {
  if (full_path.empty()) return false;
  return process_elevation::LaunchUnelevated(full_path);
}

bool EverythingSearch::RevealResultInExplorer(const std::wstring& full_path) {
  if (full_path.empty()) return false;
  PIDLIST_ABSOLUTE pidl = ILCreateFromPathW(full_path.c_str());
  if (pidl) {
    const HRESULT hr = SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
    ILFree(pidl);
    if (SUCCEEDED(hr)) {
      return true;
    }
  }
  const std::wstring arg = L"/select,\"" + full_path + L"\"";
  return process_elevation::LaunchUnelevated(L"explorer.exe", arg);
}
