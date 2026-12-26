#include "desktop_capture.h"

#include <dwmapi.h>
#include <objbase.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>

#include "process_elevation.h"

#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

namespace {

// Adaptive live capture pacing:
// - Bottom bar:
//   - Active user interaction / recent window changes: 20 FPS (50 ms)
//   - Continuous live wallpaper while user is idle (>= 5s): 12.5 FPS (80 ms)
//   - Static pixels for >= 8 ticks (~0.5s): 6.7 FPS (150 ms)
//   - Static pixels for >= 20 ticks (~2.2s): 4 FPS (250 ms)
// - Active popup/preview overlay (Magnification mode with dedicated overlay_mag_):
//   - Small/medium (<= 500k px): 20 FPS active (50 ms) / 15 FPS ambient (66 ms)
//   - Large (> 500k px, e.g. Start Menu / Search / 2K-4K preview strip):
//     15 FPS active (66 ms) / 12 FPS ambient (83 ms)
//   - Static backoff: 6.7 FPS (150 ms) -> 4 FPS (250 ms), pixel-diff skips uploads
//   - Open spring grace window (240 ms) preserves full-FPS bloom before live ticks
constexpr auto kMorphBurstCaptureInterval = std::chrono::milliseconds(33);
constexpr auto kActiveCaptureInterval = std::chrono::milliseconds(50);
constexpr auto kAmbientWallpaperInterval = std::chrono::milliseconds(80);
constexpr auto kSmallOverlayAmbientInterval = std::chrono::milliseconds(66);
constexpr auto kLargeOverlayActiveInterval = std::chrono::milliseconds(66);
constexpr auto kLargeOverlayAmbientInterval = std::chrono::milliseconds(83);
constexpr auto kSlowStaticInterval = std::chrono::milliseconds(150);
constexpr auto kDeepIdleInterval = std::chrono::milliseconds(250);
constexpr auto kPausedSleepInterval = std::chrono::milliseconds(160);
constexpr auto kOverlayFailureBackoffInterval = std::chrono::milliseconds(120);
constexpr uint64_t kActiveInteractionWindowMs = 5000;
constexpr uint64_t kOverlayOpenGraceMs = 240;
constexpr uint64_t kGdiAffinityGraceMs = 200;
constexpr int64_t kLargeOverlayPixelThreshold = 500000;

constexpr wchar_t kMagHostWindowClass[] = L"LiquidGlassMagHostWindow";
constexpr int kMagMaxFilterWindows = 25;

thread_local DesktopCapture* tls_mag_capture = nullptr;

// Fast single-pass BGRA -> opaque RGBA conversion that simultaneously detects
// whether any pixel differs from |prev| (optional), avoiding separate scratch
// allocation, memcmp, and memcpy passes.
bool SwizzleBgraToRgbaAndDiff(const uint32_t* src,
                              uint32_t* dst,
                              const uint32_t* prev,
                              size_t pixel_count) {
  bool changed = (prev == nullptr);
  size_t i = 0;

  if (!changed) {
    // Compare 2 pixels at a time in 64-bit chunks while swizzling.
    for (; i + 1 < pixel_count; i += 2) {
      const uint32_t b0 = src[i];
      const uint32_t b1 = src[i + 1];
      const uint32_t r0 = (b0 & 0x0000FF00u) | ((b0 & 0x00FF0000u) >> 16) |
                          ((b0 & 0x000000FFu) << 16) | 0xFF000000u;
      const uint32_t r1 = (b1 & 0x0000FF00u) | ((b1 & 0x00FF0000u) >> 16) |
                          ((b1 & 0x000000FFu) << 16) | 0xFF000000u;
      dst[i] = r0;
      dst[i + 1] = r1;
      if (((r0 ^ prev[i]) | (r1 ^ prev[i + 1])) != 0) {
        changed = true;
        i += 2;
        break;
      }
    }
    if (!changed && i < pixel_count) {
      const uint32_t b = src[i];
      const uint32_t r = (b & 0x0000FF00u) | ((b & 0x00FF0000u) >> 16) |
                         ((b & 0x000000FFu) << 16) | 0xFF000000u;
      dst[i] = r;
      if (r != prev[i]) {
        changed = true;
      }
      ++i;
    }
  }

  // Once a difference is found (or when prev == nullptr), finish swizzling
  // without comparison branches.
  for (; i + 1 < pixel_count; i += 2) {
    const uint32_t b0 = src[i];
    const uint32_t b1 = src[i + 1];
    dst[i] = (b0 & 0x0000FF00u) | ((b0 & 0x00FF0000u) >> 16) |
             ((b0 & 0x000000FFu) << 16) | 0xFF000000u;
    dst[i + 1] = (b1 & 0x0000FF00u) | ((b1 & 0x00FF0000u) >> 16) |
                 ((b1 & 0x000000FFu) << 16) | 0xFF000000u;
  }
  if (i < pixel_count) {
    const uint32_t b = src[i];
    dst[i] = (b & 0x0000FF00u) | ((b & 0x00FF0000u) >> 16) |
             ((b & 0x000000FFu) << 16) | 0xFF000000u;
  }
  return changed;
}

bool SwizzleBgraToRgbaAndDiffStrided(const uint8_t* src,
                                     size_t src_stride,
                                     uint32_t* dst,
                                     const uint32_t* prev,
                                     int width,
                                     int height) {
  const size_t row_bytes = static_cast<size_t>(width) * 4u;
  if (src_stride == row_bytes) {
    return SwizzleBgraToRgbaAndDiff(
        reinterpret_cast<const uint32_t*>(src), dst, prev,
        static_cast<size_t>(width) * static_cast<size_t>(height));
  }

  bool changed = (prev == nullptr);
  for (int y = 0; y < height; ++y) {
    const auto* src_row =
        reinterpret_cast<const uint32_t*>(src + static_cast<size_t>(y) * src_stride);
    uint32_t* dst_row = dst + static_cast<size_t>(y) * static_cast<size_t>(width);
    const uint32_t* prev_row =
        changed ? nullptr
                : (prev + static_cast<size_t>(y) * static_cast<size_t>(width));
    if (SwizzleBgraToRgbaAndDiff(src_row, dst_row, prev_row,
                                 static_cast<size_t>(width))) {
      changed = true;
    }
  }
  return changed;
}

RECT GetMonitorRectForWindow(HWND hwnd) {
  HMONITOR mon =
      hwnd ? MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)
           : MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFOEXW mi{};
  mi.cbSize = sizeof(mi);
  if (mon && GetMonitorInfoW(mon, &mi)) {
    return mi.rcMonitor;
  }
  return RECT{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
}

// Fast grid probe (~64 samples) detecting all-black or lower-half-black DWM
// surfaces that can occur if WC_MAGNIFIER is still reallocating after a resize.
bool IsSampledBlackResizeArtifactRgba(const uint32_t* rgba,
                                      int width,
                                      int height) {
  if (!rgba || width <= 0 || height <= 0) {
    return false;
  }
  auto region_all_black = [&](int y_start, int y_end) -> bool {
    const int rh = y_end - y_start;
    if (rh <= 0) return false;
    const int steps_x = std::min(width, 8);
    const int steps_y = std::min(rh, 8);
    for (int iy = 0; iy < steps_y; ++iy) {
      const int y = y_start + ((iy * 2 + 1) * rh) / (steps_y * 2);
      const uint32_t* row =
          rgba + static_cast<size_t>(std::clamp(y, y_start, y_end - 1)) *
                     static_cast<size_t>(width);
      for (int ix = 0; ix < steps_x; ++ix) {
        const int x = ((ix * 2 + 1) * width) / (steps_x * 2);
        if ((row[std::clamp(x, 0, width - 1)] & 0x00FFFFFFu) != 0u) {
          return false;
        }
      }
    }
    return true;
  };

  if (region_all_black(0, height)) {
    return true;
  }
  if (height >= 128 && region_all_black(height / 2, height)) {
    return true;
  }
  return false;
}

}  // namespace

bool DesktopCapture::MagApi::Load() {
  if (module) {
    return init && uninit && set_window_source && set_window_filter_list &&
           set_image_scaling_callback;
  }
  module = LoadLibraryW(L"Magnification.dll");
  if (!module) {
    return false;
  }
  init = reinterpret_cast<MagInitFn>(GetProcAddress(module, "MagInitialize"));
  uninit =
      reinterpret_cast<MagUninitFn>(GetProcAddress(module, "MagUninitialize"));
  set_window_source = reinterpret_cast<MagSetWindowSourceFn>(
      GetProcAddress(module, "MagSetWindowSource"));
  set_window_filter_list = reinterpret_cast<MagSetWindowFilterListFn>(
      GetProcAddress(module, "MagSetWindowFilterList"));
  set_image_scaling_callback = reinterpret_cast<MagSetImageScalingCallbackFn>(
      GetProcAddress(module, "MagSetImageScalingCallback"));

  if (!init || !uninit || !set_window_source || !set_window_filter_list ||
      !set_image_scaling_callback) {
    Unload();
    return false;
  }
  return true;
}

void DesktopCapture::MagApi::Unload() {
  init = nullptr;
  uninit = nullptr;
  set_window_source = nullptr;
  set_window_filter_list = nullptr;
  set_image_scaling_callback = nullptr;
  if (module) {
    FreeLibrary(module);
    module = nullptr;
  }
}

bool DesktopCapture::DibSurface::Ensure(int w, int h) {
  if (w <= 0 || h <= 0) {
    return false;
  }
  if (mem_dc && bitmap && bits && width == w && height == h) {
    return true;
  }

  Release();

  HDC screen_dc = GetDC(nullptr);
  if (!screen_dc) {
    return false;
  }
  mem_dc = CreateCompatibleDC(screen_dc);
  ReleaseDC(nullptr, screen_dc);
  if (!mem_dc) {
    return false;
  }

  BITMAPINFO bmi{};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = w;
  bmi.bmiHeader.biHeight = -h;  // Top-down 32bpp BGRA DIB.
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;

  bitmap = CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (!bitmap || !bits) {
    Release();
    return false;
  }

  old_bitmap = SelectObject(mem_dc, bitmap);
  width = w;
  height = h;
  return true;
}

void DesktopCapture::DibSurface::Release() {
  if (mem_dc) {
    if (old_bitmap) {
      SelectObject(mem_dc, old_bitmap);
      old_bitmap = nullptr;
    }
    DeleteDC(mem_dc);
    mem_dc = nullptr;
  }
  if (bitmap) {
    DeleteObject(bitmap);
    bitmap = nullptr;
  }
  bits = nullptr;
  width = 0;
  height = 0;
}

DesktopCapture::~DesktopCapture() {
  Stop();
}

BOOL CALLBACK DesktopCapture::MagImageScalingThunk(
    HWND /*hwnd*/,
    void* srcdata,
    MAGIMAGEHEADER srcheader,
    void* /*destdata*/,
    MAGIMAGEHEADER /*destheader*/,
    RECT /*unclipped*/,
    RECT /*clipped*/,
    HRGN /*dirty*/) {
  DesktopCapture* self = tls_mag_capture;
  if (!self || !self->active_mag_sink_) {
    return TRUE;
  }
  MagCaptureSink* sink = self->active_mag_sink_;
  sink->callback_received = true;

  if (!srcdata || !sink->dst || sink->expected_width <= 0 ||
      sink->expected_height <= 0) {
    return TRUE;
  }
  const int w = static_cast<int>(srcheader.width);
  const int h = static_cast<int>(srcheader.height);
  const size_t min_row_bytes = static_cast<size_t>(w) * 4u;
  if (w != sink->expected_width || h != sink->expected_height ||
      srcheader.stride < min_row_bytes ||
      srcheader.cbSize <
          static_cast<size_t>(srcheader.stride) * static_cast<size_t>(h)) {
    return TRUE;
  }

  // Magnification.dll reports 32bpp BGRA pixel order on Windows DWM surfaces.
  sink->changed = SwizzleBgraToRgbaAndDiffStrided(
      static_cast<const uint8_t*>(srcdata),
      static_cast<size_t>(srcheader.stride), sink->dst, sink->prev, w, h);
  sink->format_valid = true;
  return TRUE;
}

void DesktopCapture::ReleasePixelBufferCallback(void* context) {
  auto* slot = static_cast<PixelBufferSlot*>(context);
  if (!slot || !slot->owner) {
    return;
  }

  SharedState* state = slot->owner;
  std::shared_ptr<SharedState> state_pin;
  std::shared_ptr<const FrameBuffer> frame_pin;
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

const FlutterDesktopPixelBuffer* DesktopCapture::CopyPixelBufferCallback(
    size_t /*width*/,
    size_t /*height*/,
    void* user_data) {
  auto* weak_ptr = static_cast<std::weak_ptr<SharedState>*>(user_data);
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

  PixelBufferSlot* chosen = nullptr;
  for (size_t i = 0; i < state->pool.size(); ++i) {
    if (!state->pool[i].in_use) {
      chosen = &state->pool[i];
      chosen->owner = state.get();
      chosen->slot_index = i;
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
  chosen->descriptor.release_callback =
      &DesktopCapture::ReleasePixelBufferCallback;
  chosen->descriptor.release_context = chosen;
  const uint64_t gen = chosen->keep_alive->generation;
  state->consumed_generation.store(gen, std::memory_order_release);
  uint64_t notify_target =
      state->notify_target_generation.load(std::memory_order_acquire);
  if (notify_target > 0 && gen >= notify_target &&
      state->notify_target_generation.compare_exchange_strong(
          notify_target, 0, std::memory_order_acq_rel)) {
    HWND notify_hwnd = state->notify_hwnd.load(std::memory_order_acquire);
    UINT notify_msg = state->notify_msg.load(std::memory_order_acquire);
    if (notify_hwnd && notify_msg != 0 && IsWindow(notify_hwnd)) {
      PostMessageW(notify_hwnd, notify_msg, 0, 0);
    }
  }
  return &chosen->descriptor;
}

uint64_t DesktopCapture::GetConsumedGeneration() const {
  if (!bar_state_) {
    return 0;
  }
  return bar_state_->consumed_generation.load(std::memory_order_acquire);
}

uint64_t DesktopCapture::GetOverlayConsumedGeneration() const {
  if (!overlay_state_) {
    return 0;
  }
  return overlay_state_->consumed_generation.load(std::memory_order_acquire);
}

void DesktopCapture::SetOverlayConsumeNotify(uint64_t target_generation,
                                             HWND hwnd,
                                             UINT msg) {
  if (!overlay_state_ || !hwnd || msg == 0 || target_generation == 0) {
    ClearOverlayConsumeNotify();
    return;
  }
  overlay_state_->notify_hwnd.store(hwnd, std::memory_order_release);
  overlay_state_->notify_msg.store(msg, std::memory_order_release);
  overlay_state_->notify_target_generation.store(target_generation,
                                                 std::memory_order_release);
  if (overlay_state_->consumed_generation.load(std::memory_order_acquire) >=
      target_generation) {
    uint64_t expected = target_generation;
    if (overlay_state_->notify_target_generation.compare_exchange_strong(
            expected, 0, std::memory_order_acq_rel) &&
        IsWindow(hwnd)) {
      PostMessageW(hwnd, msg, 0, 0);
    }
  }
}

void DesktopCapture::ClearOverlayConsumeNotify() {
  if (!overlay_state_) {
    return;
  }
  overlay_state_->notify_target_generation.store(0, std::memory_order_release);
  overlay_state_->notify_hwnd.store(nullptr, std::memory_order_release);
  overlay_state_->notify_msg.store(0, std::memory_order_release);
}

void DesktopCapture::SetBackendFallbackNotify(HWND hwnd, UINT msg) {
  fallback_notify_hwnd_.store(hwnd, std::memory_order_release);
  fallback_notify_msg_.store(msg, std::memory_order_release);
}

void DesktopCapture::NotifyGdiAffinityApplied() {
  gdi_affinity_grace_until_ms_.store(0, std::memory_order_release);
  activity_wake_.store(true, std::memory_order_release);
  wake_cv_.notify_one();
}

void DesktopCapture::SetExcludedWindows(const std::vector<HWND>& hwnds) {
  uint64_t target_epoch = 0;
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    excluded_hwnds_.clear();
    for (HWND h : hwnds) {
      if (h && std::find(excluded_hwnds_.begin(), excluded_hwnds_.end(), h) ==
                   excluded_hwnds_.end()) {
        excluded_hwnds_.push_back(h);
      }
    }
    if (target_hwnd_ &&
        std::find(excluded_hwnds_.begin(), excluded_hwnds_.end(),
                  target_hwnd_) == excluded_hwnds_.end()) {
      excluded_hwnds_.push_back(target_hwnd_);
    }
    target_epoch = ++filter_requested_epoch_;
  }
  wake_cv_.notify_one();

  if (running_.load(std::memory_order_acquire) &&
      using_magnification_.load(std::memory_order_acquire) &&
      !shutting_down_.load(std::memory_order_acquire) &&
      std::this_thread::get_id() != worker_thread_.get_id()) {
    std::unique_lock<std::mutex> lock(geom_mutex_);
    filter_applied_cv_.wait_for(
        lock, std::chrono::milliseconds(150), [this, target_epoch]() {
          return filter_applied_epoch_ >= target_epoch ||
                 !running_.load(std::memory_order_acquire) ||
                 shutting_down_.load(std::memory_order_acquire) ||
                 !using_magnification_.load(std::memory_order_acquire);
        });
  }
}

void DesktopCapture::NotifyTargetWindowShown() {
  const uint64_t now = GetTickCount64();
  uint64_t zero = 0;
  target_shown_since_ms_.compare_exchange_strong(zero, now,
                                                 std::memory_order_acq_rel);
  if (!using_magnification_.load(std::memory_order_acquire) ||
      shutting_down_.load(std::memory_order_acquire)) {
    return;
  }
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    ++filter_requested_epoch_;
    geometry_dirty_ = true;
  }
  mag_verify_after_ms_.store(now + 450, std::memory_order_release);
  unchanged_streak_.store(0, std::memory_order_release);
  wake_cv_.notify_one();
}

void DesktopCapture::NotifyFirstFrameRendered() {
  const bool was_set =
      first_frame_rendered_.exchange(true, std::memory_order_acq_rel);
  if (!was_set && using_magnification_.load(std::memory_order_acquire) &&
      !shutting_down_.load(std::memory_order_acquire)) {
    mag_verify_after_ms_.store(GetTickCount64() + 450,
                               std::memory_order_release);
    wake_cv_.notify_one();
  }
}

void DesktopCapture::RequestRetryMagnification() {
  if (shutting_down_.load(std::memory_order_acquire) ||
      !running_.load(std::memory_order_acquire)) {
    return;
  }
  retry_mag_requested_.store(true, std::memory_order_release);
  unchanged_streak_.store(0, std::memory_order_release);
  wake_cv_.notify_one();
}

void DesktopCapture::UnregisterTextureCallback(void* user_data) {
  delete static_cast<std::weak_ptr<SharedState>*>(user_data);
}

bool DesktopCapture::Start(FlutterDesktopTextureRegistrarRef registrar,
                           HWND target_hwnd,
                           int margin_px) {
  if (!registrar || !target_hwnd) {
    return false;
  }
  Stop();

  registrar_ = registrar;
  target_hwnd_ = target_hwnd;
  margin_px_ = std::max(0, margin_px);
  shutting_down_.store(false, std::memory_order_release);
  using_magnification_.store(false, std::memory_order_release);
  first_frame_rendered_.store(false, std::memory_order_release);
  retry_mag_requested_.store(false, std::memory_order_release);
  target_shown_since_ms_.store(0, std::memory_order_release);
  overlay_active_.store(false, std::memory_order_release);
  overlay_trim_requested_.store(false, std::memory_order_release);
  activity_wake_.store(false, std::memory_order_release);
  morph_burst_active_.store(false, std::memory_order_release);
  gdi_affinity_grace_until_ms_.store(0, std::memory_order_release);
  unchanged_streak_.store(0, std::memory_order_release);
  overlay_unchanged_streak_.store(0, std::memory_order_release);

  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    excluded_hwnds_.clear();
    excluded_hwnds_.push_back(target_hwnd_);
    filter_requested_epoch_ = 0;
    filter_applied_epoch_ = 0;
    overlay_session_epoch_ = 0;
    overlay_req_ = {};
    overlay_live_ = {};
    overlay_live_dirty_ = false;
  }
  {
    std::lock_guard<std::mutex> lock(init_mutex_);
    worker_initialized_ = false;
  }

  bar_state_ = std::make_shared<SharedState>();
  overlay_state_ = std::make_shared<SharedState>();
  for (size_t i = 0; i < kPixelBufferPoolSize; ++i) {
    bar_state_->pool[i].owner = bar_state_.get();
    bar_state_->pool[i].slot_index = i;
    overlay_state_->pool[i].owner = overlay_state_.get();
    overlay_state_->pool[i].slot_index = i;
  }

  bar_user_data_ = new std::weak_ptr<SharedState>(bar_state_);
  FlutterDesktopTextureInfo bar_info{};
  bar_info.type = kFlutterDesktopPixelBufferTexture;
  bar_info.pixel_buffer_config.callback =
      &DesktopCapture::CopyPixelBufferCallback;
  bar_info.pixel_buffer_config.user_data = bar_user_data_;

  texture_id_ = FlutterDesktopTextureRegistrarRegisterExternalTexture(
      registrar_, &bar_info);
  if (texture_id_ < 0) {
    delete bar_user_data_;
    bar_user_data_ = nullptr;
    bar_state_.reset();
    overlay_state_.reset();
    registrar_ = nullptr;
    return false;
  }

  overlay_user_data_ = new std::weak_ptr<SharedState>(overlay_state_);
  FlutterDesktopTextureInfo overlay_info{};
  overlay_info.type = kFlutterDesktopPixelBufferTexture;
  overlay_info.pixel_buffer_config.callback =
      &DesktopCapture::CopyPixelBufferCallback;
  overlay_info.pixel_buffer_config.user_data = overlay_user_data_;

  overlay_texture_id_ = FlutterDesktopTextureRegistrarRegisterExternalTexture(
      registrar_, &overlay_info);
  if (overlay_texture_id_ < 0) {
    delete overlay_user_data_;
    overlay_user_data_ = nullptr;
    overlay_state_.reset();
  } else {
    PublishOverlayPlaceholder();
  }

  RECT cr{};
  POINT tl{0, 0};
  if (GetClientRect(target_hwnd_, &cr) && ClientToScreen(target_hwnd_, &tl)) {
    RECT screen_client{tl.x, tl.y, tl.x + cr.right, tl.y + cr.bottom};
    UpdateCaptureRect(screen_client);
  }

  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    current_metrics_.texture_id = texture_id_;
    current_metrics_.overlay_texture_id = overlay_texture_id_;
  }

  running_.store(true, std::memory_order_release);
  worker_thread_ = std::thread(&DesktopCapture::WorkerLoop, this);

  // Wait briefly (~10-30 ms typical) for worker_thread_ to probe Magnification
  // so callers know immediately whether per-window exclusion is active.
  {
    std::unique_lock<std::mutex> lock(init_mutex_);
    init_cv_.wait_for(lock, std::chrono::milliseconds(1500),
                      [this]() { return worker_initialized_; });
  }
  return true;
}

void DesktopCapture::Stop() {
  shutting_down_.store(true, std::memory_order_release);
  running_.store(false, std::memory_order_release);
  fallback_notify_hwnd_.store(nullptr, std::memory_order_release);
  fallback_notify_msg_.store(0, std::memory_order_release);
  if (bar_state_) {
    bar_state_->shutting_down.store(true, std::memory_order_release);
  }
  if (overlay_state_) {
    overlay_state_->notify_target_generation.store(0, std::memory_order_release);
    overlay_state_->notify_hwnd.store(nullptr, std::memory_order_release);
    overlay_state_->notify_msg.store(0, std::memory_order_release);
    overlay_state_->shutting_down.store(true, std::memory_order_release);
  }
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    ++overlay_session_epoch_;
    overlay_req_.pending = false;
    overlay_req_.completed = true;
    overlay_req_.result_generation = 0;
    overlay_live_ = {};
    overlay_live_dirty_ = false;
  }
  overlay_active_.store(false, std::memory_order_release);
  overlay_trim_requested_.store(false, std::memory_order_release);
  gdi_affinity_grace_until_ms_.store(0, std::memory_order_release);
  wake_cv_.notify_all();
  overlay_req_cv_.notify_all();
  filter_applied_cv_.notify_all();
  if (worker_thread_.joinable()) {
    worker_thread_.join();
  }
  using_magnification_.store(false, std::memory_order_release);

  {
    std::lock_guard<std::mutex> cap_lock(capture_mutex_);
    bar_dib_.Release();
    overlay_dib_.Release();
    for (auto& slot : bar_ring_) {
      slot.reset();
    }
    last_published_bar_frame_.reset();
    for (auto& slot : overlay_ring_) {
      slot.reset();
    }
    last_published_overlay_frame_.reset();
  }

  if (bar_state_) {
    std::lock_guard<std::mutex> lock(bar_state_->mutex);
    bar_state_->alive = false;
    bar_state_->latest_frame.reset();
  }
  if (overlay_state_) {
    std::lock_guard<std::mutex> lock(overlay_state_->mutex);
    overlay_state_->alive = false;
    overlay_state_->latest_frame.reset();
  }

  if (registrar_ && texture_id_ >= 0) {
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        registrar_, texture_id_, &DesktopCapture::UnregisterTextureCallback,
        bar_user_data_);
    bar_user_data_ = nullptr;
    texture_id_ = -1;
  } else if (bar_user_data_) {
    delete bar_user_data_;
    bar_user_data_ = nullptr;
  }

  if (registrar_ && overlay_texture_id_ >= 0) {
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        registrar_, overlay_texture_id_,
        &DesktopCapture::UnregisterTextureCallback, overlay_user_data_);
    overlay_user_data_ = nullptr;
    overlay_texture_id_ = -1;
  } else if (overlay_user_data_) {
    delete overlay_user_data_;
    overlay_user_data_ = nullptr;
  }

  bar_state_.reset();
  overlay_state_.reset();
  registrar_ = nullptr;
}

void DesktopCapture::UpdateCaptureRect(const RECT& client_screen_rect) {
  const int bar_h = bar_height_px_.load(std::memory_order_acquire);
  BarCaptureGeometry geom = ComputeBarGeometry(client_screen_rect, bar_h);
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    const RECT prev_client = target_client_rect_;
    target_client_rect_ = client_screen_rect;
    current_metrics_.texture_id = texture_id_;
    current_metrics_.capture_width =
        std::max<int>(0, geom.capture_rect.right - geom.capture_rect.left);
    current_metrics_.capture_height =
        std::max<int>(0, geom.capture_rect.bottom - geom.capture_rect.top);
    current_metrics_.margin_left = geom.margin_left;
    current_metrics_.margin_top = geom.margin_top;
    current_metrics_.margin_right = geom.margin_right;
    current_metrics_.margin_bottom = geom.margin_bottom;
    current_metrics_.overlay_texture_id = overlay_texture_id_;
    geometry_dirty_ = true;

    // Keep live overlay capture strictly aligned if the taskbar window moves
    // or resizes while a popup is open. Ignore no-op updates (same rect).
    if (overlay_live_.active && !EqualRect(&prev_client, &client_screen_rect)) {
      const LONG prev_w = prev_client.right - prev_client.left;
      const LONG prev_h = prev_client.bottom - prev_client.top;
      const LONG next_w = client_screen_rect.right - client_screen_rect.left;
      const LONG next_h = client_screen_rect.bottom - client_screen_rect.top;
      if (prev_w == next_w && prev_h == next_h) {
        const LONG dx = client_screen_rect.left - prev_client.left;
        const LONG dy = client_screen_rect.top - prev_client.top;
        const LONG cap_w =
            overlay_live_.screen_cap.right - overlay_live_.screen_cap.left;
        const LONG cap_h =
            overlay_live_.screen_cap.bottom - overlay_live_.screen_cap.top;
        RECT shifted{
            overlay_live_.screen_cap.left + dx,
            overlay_live_.screen_cap.top + dy,
            overlay_live_.screen_cap.right + dx,
            overlay_live_.screen_cap.bottom + dy,
        };
        shifted.left = std::clamp(shifted.left, geom.monitor_rect.left,
                                  geom.monitor_rect.right);
        shifted.right = std::clamp(shifted.right, shifted.left,
                                   geom.monitor_rect.right);
        shifted.top = std::clamp(shifted.top, geom.monitor_rect.top,
                                 geom.monitor_rect.bottom);
        shifted.bottom = std::clamp(shifted.bottom, shifted.top,
                                    geom.monitor_rect.bottom);
        if ((shifted.right - shifted.left) == cap_w &&
            (shifted.bottom - shifted.top) == cap_h) {
          overlay_live_.screen_cap = shifted;
          overlay_live_.monitor_rect = geom.monitor_rect;
          overlay_live_.client_rect = client_screen_rect;
          overlay_live_dirty_ = true;
        } else {
          // Clamping changed dimensions; pause until TaskbarShell re-syncs.
          overlay_live_.active = false;
        }
      } else {
        // DPI or resolution resize changed client dimensions; pause live ticks.
        overlay_live_.active = false;
      }
    }
  }
  unchanged_streak_.store(0, std::memory_order_release);
  overlay_unchanged_streak_.store(0, std::memory_order_release);
  last_activity_ms_.store(GetTickCount64(), std::memory_order_release);
  wake_cv_.notify_one();
}

void DesktopCapture::SetBarHeightPx(int bar_height_px) {
  const int clamped = std::max(24, bar_height_px);
  const int prev = bar_height_px_.exchange(clamped, std::memory_order_acq_rel);
  if (prev != clamped) {
    RECT client_rect{};
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      client_rect = target_client_rect_;
    }
    if (client_rect.right > client_rect.left &&
        client_rect.bottom > client_rect.top) {
      UpdateCaptureRect(client_rect);
    } else {
      {
        std::lock_guard<std::mutex> lock(geom_mutex_);
        geometry_dirty_ = true;
      }
      unchanged_streak_.store(0, std::memory_order_release);
      wake_cv_.notify_one();
    }
  }
}

void DesktopCapture::SetVisibleBarRectInClient(const RECT& bar_client_rect_px) {
  std::lock_guard<std::mutex> lock(geom_mutex_);
  visible_bar_client_rect_px_ = bar_client_rect_px;
  has_visible_bar_client_rect_ =
      (bar_client_rect_px.right > bar_client_rect_px.left) &&
      (bar_client_rect_px.bottom > bar_client_rect_px.top);
}

void DesktopCapture::SetEnabled(bool enabled) {
  enabled_.store(enabled, std::memory_order_release);
  if (enabled) {
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      geometry_dirty_ = true;
      if (overlay_live_.active) {
        overlay_live_dirty_ = true;
      }
    }
    unchanged_streak_.store(0, std::memory_order_release);
    overlay_unchanged_streak_.store(0, std::memory_order_release);
    wake_cv_.notify_one();
  }
}

void DesktopCapture::SetPowerPaused(bool paused) {
  const bool prev = power_paused_.exchange(paused, std::memory_order_acq_rel);
  if (!paused && prev) {
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      geometry_dirty_ = true;
      if (overlay_live_.active) {
        overlay_live_dirty_ = true;
      }
    }
    unchanged_streak_.store(0, std::memory_order_release);
    overlay_unchanged_streak_.store(0, std::memory_order_release);
    wake_cv_.notify_one();
  } else if (paused && !prev) {
    wake_cv_.notify_one();
  }
}

void DesktopCapture::NotifyActivity() {
  last_activity_ms_.store(GetTickCount64(), std::memory_order_release);
  const int prev_bar = unchanged_streak_.exchange(0, std::memory_order_acq_rel);
  const int prev_ov =
      overlay_unchanged_streak_.exchange(0, std::memory_order_acq_rel);
  if (prev_bar >= 8 || prev_ov >= 8) {
    activity_wake_.store(true, std::memory_order_release);
    wake_cv_.notify_one();
  }
}

void DesktopCapture::SetMorphBurstActive(bool active) {
  const bool prev =
      morph_burst_active_.exchange(active, std::memory_order_acq_rel);
  if (active) {
    last_activity_ms_.store(GetTickCount64(), std::memory_order_release);
    unchanged_streak_.store(0, std::memory_order_release);
    activity_wake_.store(true, std::memory_order_release);
    wake_cv_.notify_one();
  } else if (prev) {
    last_activity_ms_.store(GetTickCount64(), std::memory_order_release);
  }
}

void DesktopCapture::SetOverlayFrozen(bool frozen) {
  const bool prev =
      overlay_active_.exchange(frozen, std::memory_order_acq_rel);
  if (!frozen) {
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      overlay_live_.active = false;
      overlay_live_dirty_ = false;
      if (prev && !screenshot_frozen_.load(std::memory_order_acquire)) {
        geometry_dirty_ = true;
      }
    }
    if (prev && !screenshot_frozen_.load(std::memory_order_acquire)) {
      unchanged_streak_.store(0, std::memory_order_release);
      wake_cv_.notify_one();
    }
  }
}

void DesktopCapture::SetScreenshotFrozen(bool frozen) {
  const bool prev =
      screenshot_frozen_.exchange(frozen, std::memory_order_acq_rel);
  if (!frozen && prev) {
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      geometry_dirty_ = true;
      if (overlay_live_.active) {
        overlay_live_dirty_ = true;
      }
    }
    unchanged_streak_.store(0, std::memory_order_release);
    overlay_unchanged_streak_.store(0, std::memory_order_release);
    wake_cv_.notify_one();
  }
}

void DesktopCapture::CaptureFullSnapshotAndScreenshotFreeze() {
  screenshot_frozen_.store(true, std::memory_order_release);
  if (shutting_down_.load(std::memory_order_acquire) ||
      !running_.load(std::memory_order_acquire)) {
    return;
  }

  RECT client_rect{};
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    client_rect = target_client_rect_;
  }
  if (client_rect.right <= client_rect.left ||
      client_rect.bottom <= client_rect.top) {
    return;
  }

  const int bar_h = bar_height_px_.load(std::memory_order_acquire);
  BarCaptureGeometry geom = ComputeBarGeometry(client_rect, bar_h);
  const int width = geom.capture_rect.right - geom.capture_rect.left;
  const int height = geom.capture_rect.bottom - geom.capture_rect.top;
  if (width <= 0 || height <= 0 || width > 8192 || height > 4096) {
    return;
  }

  std::lock_guard<std::mutex> cap_lock(capture_mutex_);
  if (shutting_down_.load(std::memory_order_acquire) ||
      !bar_dib_.Ensure(width, height)) {
    return;
  }

  HDC screen_dc = GetDC(nullptr);
  if (!screen_dc) {
    return;
  }
  const BOOL blt_ok = BitBlt(bar_dib_.mem_dc, 0, 0, width, height, screen_dc,
                             geom.capture_rect.left, geom.capture_rect.top,
                             SRCCOPY);
  ReleaseDC(nullptr, screen_dc);
  if (!blt_ok || !bar_dib_.bits) {
    return;
  }

  const size_t pixel_count = static_cast<size_t>(width) * height;
  const size_t byte_count = pixel_count * 4u;
  auto frame = AcquireBarFrameBuffer(byte_count);
  frame->width = static_cast<size_t>(width);
  frame->height = static_cast<size_t>(height);
  SwizzleBgraToRgbaAndDiff(static_cast<const uint32_t*>(bar_dib_.bits),
                           reinterpret_cast<uint32_t*>(frame->pixels.data()),
                           nullptr, pixel_count);
  frame->generation =
      next_bar_generation_.fetch_add(1, std::memory_order_acq_rel) + 1;
  last_published_bar_frame_ = frame;

  if (bar_state_) {
    std::lock_guard<std::mutex> lock(bar_state_->mutex);
    if (bar_state_->alive &&
        !bar_state_->shutting_down.load(std::memory_order_acquire)) {
      bar_state_->latest_frame = std::move(frame);
    }
  }
  if (registrar_ && texture_id_ >= 0 &&
      !shutting_down_.load(std::memory_order_acquire)) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        registrar_, texture_id_);
  }
}

uint64_t DesktopCapture::PublishOverlayViaGdi(const RECT& screen_cap,
                                              const RECT& client_rect,
                                              uint64_t expected_epoch) {
  const int width = screen_cap.right - screen_cap.left;
  const int height = screen_cap.bottom - screen_cap.top;
  if (width <= 0 || height <= 0 || width > 8192 || height > 4096) {
    return 0;
  }

  std::shared_ptr<FrameBuffer> frame;
  {
    std::lock_guard<std::mutex> cap_lock(capture_mutex_);
    if (shutting_down_.load(std::memory_order_acquire) ||
        !overlay_dib_.Ensure(width, height)) {
      return 0;
    }

    HDC screen_dc = GetDC(nullptr);
    if (!screen_dc) {
      return 0;
    }
    const BOOL blt_ok =
        BitBlt(overlay_dib_.mem_dc, 0, 0, width, height, screen_dc,
               screen_cap.left, screen_cap.top, SRCCOPY);
    ReleaseDC(nullptr, screen_dc);
    if (!blt_ok || !overlay_dib_.bits) {
      return 0;
    }

    const size_t pixel_count = static_cast<size_t>(width) * height;
    frame = std::make_shared<FrameBuffer>();
    frame->width = static_cast<size_t>(width);
    frame->height = static_cast<size_t>(height);
    frame->pixels.resize(pixel_count * 4u);
    SwizzleBgraToRgbaAndDiff(static_cast<const uint32_t*>(overlay_dib_.bits),
                             reinterpret_cast<uint32_t*>(frame->pixels.data()),
                             nullptr, pixel_count);
  }

  uint64_t gen = 0;
  bool published = false;
  {
    // Strict lock ordering: geom_mutex_ (outer) -> overlay_state_->mutex (inner).
    std::lock_guard<std::mutex> lock(geom_mutex_);
    if (expected_epoch != 0 && expected_epoch != overlay_session_epoch_) {
      return 0;
    }
    if (shutting_down_.load(std::memory_order_acquire)) {
      return 0;
    }
    gen = next_overlay_generation_.fetch_add(1, std::memory_order_acq_rel) + 1;
    frame->generation = gen;
    current_metrics_.overlay_texture_id = overlay_texture_id_;
    current_metrics_.overlay_origin_x = screen_cap.left - client_rect.left;
    current_metrics_.overlay_origin_y = screen_cap.top - client_rect.top;
    current_metrics_.overlay_width = width;
    current_metrics_.overlay_height = height;

    if (overlay_state_) {
      std::lock_guard<std::mutex> state_lock(overlay_state_->mutex);
      if (overlay_state_->alive &&
          !overlay_state_->shutting_down.load(std::memory_order_acquire)) {
        overlay_state_->latest_frame = std::move(frame);
        published = true;
      }
    }
  }
  if (published && registrar_ && overlay_texture_id_ >= 0 &&
      !shutting_down_.load(std::memory_order_acquire)) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        registrar_, overlay_texture_id_);
  }
  return published ? gen : 0;
}

uint64_t DesktopCapture::CaptureOverlaySnapshotAndFreeze(
    int exclude_bottom_px,
    const RECT* overlay_client_rect) {
  if (shutting_down_.load(std::memory_order_acquire) ||
      !running_.load(std::memory_order_acquire) ||
      overlay_texture_id_ < 0 || !overlay_state_) {
    return 0;
  }

  // Mark an overlay as open. In Magnification mode with a dedicated
  // overlay_mag_ channel, both the bottom bar and this overlay keep refreshing
  // live; in GDI fallback mode, the bottom bar freezes automatically.
  overlay_active_.store(true, std::memory_order_release);
  overlay_trim_requested_.store(false, std::memory_order_release);
  overlay_unchanged_streak_.store(0, std::memory_order_release);
  last_activity_ms_.store(GetTickCount64(), std::memory_order_release);

  RECT client_rect{};
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    client_rect = target_client_rect_;
  }
  if (client_rect.right <= client_rect.left ||
      client_rect.bottom <= client_rect.top) {
    return 0;
  }

  HMONITOR mon = MonitorFromRect(&client_rect, MONITOR_DEFAULTTONEAREST);
  MONITORINFOEXW mi{};
  mi.cbSize = sizeof(mi);
  RECT mon_rect{};
  if (mon && GetMonitorInfoW(mon, &mi)) {
    mon_rect = mi.rcMonitor;
  } else {
    mon_rect = {0, 0, GetSystemMetrics(SM_CXSCREEN),
                GetSystemMetrics(SM_CYSCREEN)};
  }

  // Compute tightly-cropped screen rect for the active overlay (+ small edge
  // blur padding), staying strictly ABOVE the bottom taskbar capsule.
  const int safe_bottom_screen = std::max<int>(
      client_rect.top, client_rect.bottom - std::max(0, exclude_bottom_px));
  RECT screen_cap{};
  if (overlay_client_rect != nullptr) {
    const int pad = std::min(margin_px_, 16);
    screen_cap.left = client_rect.left + overlay_client_rect->left - pad;
    screen_cap.top = client_rect.top + overlay_client_rect->top - pad;
    screen_cap.right = client_rect.left + overlay_client_rect->right + pad;
    screen_cap.bottom = client_rect.top + overlay_client_rect->bottom + pad;
  } else {
    screen_cap = RECT{client_rect.left, client_rect.top, client_rect.right,
                      safe_bottom_screen};
  }

  screen_cap.left = std::clamp(screen_cap.left, mon_rect.left, mon_rect.right);
  screen_cap.right =
      std::clamp(screen_cap.right, screen_cap.left, mon_rect.right);
  screen_cap.top = std::clamp(screen_cap.top, mon_rect.top, mon_rect.bottom);
  const LONG bottom_limit = std::min<LONG>(
      mon_rect.bottom, std::max<LONG>(screen_cap.top, safe_bottom_screen));
  screen_cap.bottom =
      std::clamp<LONG>(screen_cap.bottom, screen_cap.top, bottom_limit);

  // Align overlay snapshot dimensions up to 32px buckets (within monitor &
  // above-bar bounds) so repeated hovers / popups reuse the same ANGLE D3D11
  // texture dimensions instead of thrashing TextureD3D allocations on 1-3px diffs.
  if (overlay_client_rect != nullptr) {
    const LONG cur_w = screen_cap.right - screen_cap.left;
    const LONG cur_h = screen_cap.bottom - screen_cap.top;
    const LONG target_w = ((cur_w + 31) / 32) * 32;
    const LONG target_h = ((cur_h + 31) / 32) * 32;
    if (target_w > cur_w) {
      const LONG extra_w = target_w - cur_w;
      const LONG add_r =
          std::min<LONG>(extra_w, mon_rect.right - screen_cap.right);
      screen_cap.right += add_r;
      const LONG rem_w = extra_w - add_r;
      if (rem_w > 0) {
        screen_cap.left =
            std::max<LONG>(mon_rect.left, screen_cap.left - rem_w);
      }
    }
    if (target_h > cur_h) {
      const LONG extra_h = target_h - cur_h;
      const LONG add_t =
          std::min<LONG>(extra_h, screen_cap.top - mon_rect.top);
      screen_cap.top -= add_t;
      const LONG rem_h = extra_h - add_t;
      if (rem_h > 0) {
        screen_cap.bottom =
            std::min<LONG>(bottom_limit, screen_cap.bottom + rem_h);
      }
    }
  }

  const int width = screen_cap.right - screen_cap.left;
  const int height = screen_cap.bottom - screen_cap.top;
  if (width <= 0 || height <= 0 || width > 8192 || height > 4096) {
    return 0;
  }

  uint64_t req_epoch = 0;
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    req_epoch = ++overlay_session_epoch_;
    overlay_live_.active = false;
    overlay_live_dirty_ = false;
  }

  // In Magnification mode, dispatch the initial frame to the Magnifier worker
  // thread (~4 ms) so self_hwnd_ (WDA_NONE) is cleanly excluded by DWM without
  // cross-thread Magnification API calls, then keep it refreshing live.
  if (using_magnification_.load(std::memory_order_acquire) &&
      std::this_thread::get_id() != worker_thread_.get_id()) {
    std::unique_lock<std::mutex> lock(geom_mutex_);
    if (req_epoch != overlay_session_epoch_) {
      return 0;
    }
    overlay_req_.screen_cap = screen_cap;
    overlay_req_.monitor_rect = mon_rect;
    overlay_req_.client_rect = client_rect;
    overlay_req_.epoch = req_epoch;
    overlay_req_.pending = true;
    overlay_req_.completed = false;
    overlay_req_.result_generation = 0;
    lock.unlock();

    wake_cv_.notify_one();

    lock.lock();
    const bool done = overlay_req_cv_.wait_for(
        lock, std::chrono::milliseconds(300), [this]() {
          return overlay_req_.completed ||
                 shutting_down_.load(std::memory_order_acquire) ||
                 !running_.load(std::memory_order_acquire);
        });
    if (done && overlay_req_.completed && overlay_req_.result_generation > 0) {
      return overlay_req_.result_generation;
    }
    // Clear stale pending flag before falling back.
    overlay_req_.pending = false;
  }

  return PublishOverlayViaGdi(screen_cap, client_rect, req_epoch);
}

bool DesktopCapture::OverlaySnapshotCovers(
    int exclude_bottom_px,
    const RECT& overlay_client_rect) const {
  if (shutting_down_.load(std::memory_order_acquire) ||
      !running_.load(std::memory_order_acquire) ||
      overlay_texture_id_ < 0) {
    return false;
  }

  RECT client_rect{};
  BackdropCaptureMetrics metrics{};
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    client_rect = target_client_rect_;
    metrics = current_metrics_;
  }
  if (metrics.overlay_width <= 1 || metrics.overlay_height <= 1 ||
      client_rect.right <= client_rect.left ||
      client_rect.bottom <= client_rect.top) {
    return false;
  }

  HMONITOR mon = MonitorFromRect(&client_rect, MONITOR_DEFAULTTONEAREST);
  MONITORINFOEXW mi{};
  mi.cbSize = sizeof(mi);
  RECT mon_rect{};
  if (mon && GetMonitorInfoW(mon, &mi)) {
    mon_rect = mi.rcMonitor;
  } else {
    mon_rect = {0, 0, GetSystemMetrics(SM_CXSCREEN),
                GetSystemMetrics(SM_CYSCREEN)};
  }

  const int safe_bottom_screen = std::max<int>(
      client_rect.top, client_rect.bottom - std::max(0, exclude_bottom_px));
  const int pad = std::min(margin_px_, 16);
  RECT need_screen{
      client_rect.left + overlay_client_rect.left - pad,
      client_rect.top + overlay_client_rect.top - pad,
      client_rect.left + overlay_client_rect.right + pad,
      client_rect.top + overlay_client_rect.bottom + pad,
  };
  need_screen.left =
      std::clamp(need_screen.left, mon_rect.left, mon_rect.right);
  need_screen.right =
      std::clamp(need_screen.right, need_screen.left, mon_rect.right);
  need_screen.top = std::clamp(need_screen.top, mon_rect.top, mon_rect.bottom);
  const LONG bottom_limit = std::min<LONG>(
      mon_rect.bottom, std::max<LONG>(need_screen.top, safe_bottom_screen));
  need_screen.bottom =
      std::clamp<LONG>(need_screen.bottom, need_screen.top, bottom_limit);

  const int need_l = need_screen.left - client_rect.left;
  const int need_t = need_screen.top - client_rect.top;
  const int need_r = need_screen.right - client_rect.left;
  const int need_b = need_screen.bottom - client_rect.top;

  const int have_l = metrics.overlay_origin_x;
  const int have_t = metrics.overlay_origin_y;
  const int have_r = metrics.overlay_origin_x + metrics.overlay_width;
  const int have_b = metrics.overlay_origin_y + metrics.overlay_height;

  return have_l <= need_l && have_t <= need_t && have_r >= need_r &&
         have_b >= need_b;
}

void DesktopCapture::PublishOverlayPlaceholderLocked() {
  if (!overlay_state_) return;
  auto tiny = std::make_shared<FrameBuffer>();
  tiny->width = 1;
  tiny->height = 1;
  tiny->pixels.assign(4u, 0);
  tiny->generation =
      next_overlay_generation_.fetch_add(1, std::memory_order_acq_rel) + 1;
  std::lock_guard<std::mutex> lock(overlay_state_->mutex);
  if (overlay_state_->alive &&
      !overlay_state_->shutting_down.load(std::memory_order_acquire)) {
    overlay_state_->latest_frame = std::move(tiny);
  }
}

void DesktopCapture::PublishOverlayPlaceholder() {
  if (!overlay_state_) return;
  PublishOverlayPlaceholderLocked();
  if (registrar_ && overlay_texture_id_ >= 0 &&
      !shutting_down_.load(std::memory_order_acquire)) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        registrar_, overlay_texture_id_);
  }
}

void DesktopCapture::ReleaseOverlayBuffersOnWorker() {
  for (auto& slot : overlay_ring_) {
    slot.reset();
  }
  last_published_overlay_frame_.reset();
  std::lock_guard<std::mutex> cap_lock(capture_mutex_);
  overlay_dib_.Release();
}

void DesktopCapture::ReleaseOverlaySnapshot() {
  bool should_notify_texture = false;
  {
    // Atomically invalidate any in-flight live overlay tick (epoch bump) and
    // swap in the 1x1 placeholder under geom_mutex_ -> overlay_state_->mutex
    // so an in-flight worker frame can never overwrite the placeholder.
    // Heavy buffer reclamation runs asynchronously on worker_thread_ so the UI
    // thread never stalls on MagSetWindowSource / capture_mutex_.
    std::lock_guard<std::mutex> lock(geom_mutex_);
    ++overlay_session_epoch_;
    overlay_live_.active = false;
    overlay_live_dirty_ = false;
    current_metrics_.overlay_origin_x = 0;
    current_metrics_.overlay_origin_y = 0;
    current_metrics_.overlay_width = 0;
    current_metrics_.overlay_height = 0;
    if (!shutting_down_.load(std::memory_order_acquire)) {
      PublishOverlayPlaceholderLocked();
      should_notify_texture = (registrar_ && overlay_texture_id_ >= 0);
    }
  }
  overlay_active_.store(false, std::memory_order_release);
  overlay_trim_requested_.store(true, std::memory_order_release);
  if (should_notify_texture) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        registrar_, overlay_texture_id_);
  }
  wake_cv_.notify_one();
}

BackdropCaptureMetrics DesktopCapture::GetMetrics() const {
  std::lock_guard<std::mutex> lock(geom_mutex_);
  return current_metrics_;
}

DesktopCapture::BarCaptureGeometry DesktopCapture::ComputeBarGeometry(
    const RECT& client_rect,
    int bar_height_px) const {
  BarCaptureGeometry geom;
  geom.monitor = MonitorFromRect(&client_rect, MONITOR_DEFAULTTONEAREST);

  MONITORINFOEXW mi{};
  mi.cbSize = sizeof(mi);
  if (geom.monitor && GetMonitorInfoW(geom.monitor, &mi)) {
    geom.monitor_rect = mi.rcMonitor;
  } else {
    geom.monitor_rect = {0, 0, GetSystemMetrics(SM_CXSCREEN),
                         GetSystemMetrics(SM_CYSCREEN)};
  }

  const int client_h = std::max<int>(0, client_rect.bottom - client_rect.top);
  const int strip_h = std::clamp(bar_height_px, 1, std::max(1, client_h));
  const int bar_top_screen = client_rect.bottom - strip_h;

  RECT expanded{
      client_rect.left - margin_px_,
      bar_top_screen - margin_px_,
      client_rect.right + margin_px_,
      client_rect.bottom + margin_px_,
  };

  geom.capture_rect.left = std::clamp(expanded.left, geom.monitor_rect.left,
                                      geom.monitor_rect.right);
  geom.capture_rect.top = std::clamp(expanded.top, geom.monitor_rect.top,
                                     geom.monitor_rect.bottom);
  geom.capture_rect.right = std::clamp(expanded.right, geom.monitor_rect.left,
                                       geom.monitor_rect.right);
  geom.capture_rect.bottom = std::clamp(expanded.bottom, geom.monitor_rect.top,
                                        geom.monitor_rect.bottom);

  // Preserve signed offsets so LiquidBackdropLayer stays 1:1 aligned even if
  // the user drags the floating taskbar partially beyond a monitor edge.
  geom.margin_left = client_rect.left - geom.capture_rect.left;
  geom.margin_top = bar_top_screen - geom.capture_rect.top;
  geom.margin_right = geom.capture_rect.right - client_rect.right;
  geom.margin_bottom = geom.capture_rect.bottom - client_rect.bottom;

  return geom;
}

std::shared_ptr<DesktopCapture::FrameBuffer>
DesktopCapture::AcquireBarFrameBuffer(size_t byte_count) {
  for (auto& slot : bar_ring_) {
    if (slot && slot.use_count() == 1 && slot != last_published_bar_frame_) {
      if (slot->pixels.size() != byte_count) {
        slot->pixels.resize(byte_count);
      }
      return slot;
    }
  }
  auto fresh = std::make_shared<FrameBuffer>();
  fresh->pixels.resize(byte_count);
  for (auto& slot : bar_ring_) {
    if (!slot || (slot.use_count() == 1 && slot != last_published_bar_frame_)) {
      slot = fresh;
      break;
    }
  }
  return fresh;
}

std::shared_ptr<DesktopCapture::FrameBuffer>
DesktopCapture::AcquireOverlayFrameBuffer(size_t byte_count) {
  for (auto& slot : overlay_ring_) {
    if (slot && slot.use_count() == 1 &&
        slot != last_published_overlay_frame_) {
      if (slot->pixels.size() != byte_count) {
        slot->pixels.resize(byte_count);
      }
      return slot;
    }
  }
  auto fresh = std::make_shared<FrameBuffer>();
  fresh->pixels.resize(byte_count);
  for (auto& slot : overlay_ring_) {
    if (!slot ||
        (slot.use_count() == 1 && slot != last_published_overlay_frame_)) {
      slot = fresh;
      break;
    }
  }
  return fresh;
}

void DesktopCapture::PumpWorkerMessages() {
  MSG msg{};
  while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
    TranslateMessage(&msg);
    DispatchMessageW(&msg);
  }
}

bool DesktopCapture::CreateMagHostOnWorker(MagChannel& channel,
                                           const RECT& monitor_rect,
                                           int width,
                                           int height) {
  DestroyMagChannelOnWorker(channel);
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  const int target_w = std::max(1, width);
  const int target_h = std::max(1, height);

  // Non-topmost, bottom-ordered, invisible (alpha=0), click-through tool window
  // excluded from external capture. Only these invisible helpers carry
  // WDA_EXCLUDEFROMCAPTURE; the visible taskbar itself stays WDA_NONE.
  channel.host_hwnd = CreateWindowExW(
      WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
      kMagHostWindowClass, L"", WS_POPUP, monitor_rect.left, monitor_rect.top,
      target_w, target_h, nullptr, nullptr, hinst, nullptr);
  if (!channel.host_hwnd) {
    return false;
  }

  SetLayeredWindowAttributes(channel.host_hwnd, 0, 0, LWA_ALPHA);
  SetWindowDisplayAffinity(channel.host_hwnd, WDA_EXCLUDEFROMCAPTURE);
  SetWindowPos(channel.host_hwnd, HWND_BOTTOM, monitor_rect.left,
               monitor_rect.top, target_w, target_h, SWP_NOACTIVATE);
  ShowWindow(channel.host_hwnd, SW_SHOWNOACTIVATE);
  channel.host_visible = true;
  channel.host_x = monitor_rect.left;
  channel.host_y = monitor_rect.top;
  channel.host_w = target_w;
  channel.host_h = target_h;
  return true;
}

void DesktopCapture::DestroyMagChannelOnWorker(MagChannel& channel) {
  if (channel.mag_hwnd) {
    DestroyWindow(channel.mag_hwnd);
    channel.mag_hwnd = nullptr;
  }
  if (channel.host_hwnd) {
    DestroyWindow(channel.host_hwnd);
    channel.host_hwnd = nullptr;
  }
  channel.host_visible = false;
  channel.has_captured_once = false;
  channel.host_x = 0;
  channel.host_y = 0;
  channel.host_w = 0;
  channel.host_h = 0;
}

bool DesktopCapture::RecreateMagControlOnWorker(MagChannel& channel,
                                                int width,
                                                int height) {
  if (!channel.host_hwnd || !IsWindow(channel.host_hwnd) || !mag_initialized_) {
    return false;
  }
  if (channel.mag_hwnd) {
    DestroyWindow(channel.mag_hwnd);
    channel.mag_hwnd = nullptr;
  }
  channel.has_captured_once = false;

  const int target_w = std::max(1, width);
  const int target_h = std::max(1, height);
  if (channel.host_w != target_w || channel.host_h != target_h) {
    SetWindowPos(channel.host_hwnd, HWND_BOTTOM, channel.host_x, channel.host_y,
                 target_w, target_h, SWP_NOACTIVATE);
    channel.host_w = target_w;
    channel.host_h = target_h;
  }

  HINSTANCE hinst = GetModuleHandleW(nullptr);
  // Deliberately omit MS_SHOWMAGNIFIEDCURSOR so the mouse cursor is never baked
  // into the taskbar's glass backdrop.
  channel.mag_hwnd = CreateWindowW(WC_MAGNIFIERW, L"LiquidGlassMag",
                                   WS_CHILD | WS_VISIBLE, 0, 0, target_w,
                                   target_h, channel.host_hwnd, nullptr, hinst,
                                   nullptr);
  if (!channel.mag_hwnd) {
    return false;
  }
  if (!mag_api_.set_image_scaling_callback(
          channel.mag_hwnd, &DesktopCapture::MagImageScalingThunk)) {
    DestroyWindow(channel.mag_hwnd);
    channel.mag_hwnd = nullptr;
    return false;
  }
  return true;
}

bool DesktopCapture::ApplyMagFilterToChannelOnWorker(
    MagChannel& channel,
    const std::vector<HWND>& hwnds,
    bool force_recreate_control,
    DWORD* out_err) {
  if (out_err) *out_err = 0;
  if (!mag_initialized_ || !channel.host_hwnd || !IsWindow(channel.host_hwnd) ||
      hwnds.empty()) {
    return false;
  }
  // Recreating the lightweight WC_MAGNIFIER child when updating the filter
  // list after frames have already been captured guarantees zero-frame lag
  // for newly excluded HWNDs (e.g. TaskbarTooltip or newly-shown taskbar).
  if (force_recreate_control && channel.has_captured_once) {
    if (!RecreateMagControlOnWorker(channel, std::max(1, channel.host_w),
                                    std::max(1, channel.host_h))) {
      return false;
    }
  }
  if (!channel.mag_hwnd || !IsWindow(channel.mag_hwnd)) {
    return false;
  }

  SetLastError(0);
  const BOOL ok = mag_api_.set_window_filter_list(
      channel.mag_hwnd, MW_FILTERMODE_EXCLUDE,
      static_cast<int>(hwnds.size()), const_cast<HWND*>(hwnds.data()));
  if (out_err) *out_err = GetLastError();
  return ok != FALSE;
}

bool DesktopCapture::ApplyMagFilterListOnWorker(bool force_recreate_control,
                                                bool include_target_children) {
  std::vector<HWND> list_copy;
  uint64_t epoch = 0;
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    list_copy = excluded_hwnds_;
    epoch = filter_requested_epoch_;
  }

  bool bar_ok = false;
  bool overlay_ok = true;
  DWORD filter_err = 0;
  int applied_count = 0;
  if (mag_initialized_ && bar_mag_.host_hwnd && IsWindow(bar_mag_.host_hwnd)) {
    std::vector<HWND> hwnds;
    hwnds.reserve(kMagMaxFilterWindows);
    auto push_unique = [&](HWND h) {
      if (!h || !IsWindow(h) || h == bar_mag_.host_hwnd ||
          h == bar_mag_.mag_hwnd || h == overlay_mag_.host_hwnd ||
          h == overlay_mag_.mag_hwnd ||
          static_cast<int>(hwnds.size()) >= kMagMaxFilterWindows) {
        return;
      }
      if (std::find(hwnds.begin(), hwnds.end(), h) != hwnds.end()) {
        return;
      }
      hwnds.push_back(h);
    };
    push_unique(target_hwnd_);
    for (HWND h : list_copy) {
      push_unique(h);
    }
    if (include_target_children && target_hwnd_ && IsWindow(target_hwnd_)) {
      std::vector<HWND> children;
      EnumChildWindows(
          target_hwnd_,
          [](HWND child, LPARAM lp) -> BOOL {
            auto* out = reinterpret_cast<std::vector<HWND>*>(lp);
            if (out) out->push_back(child);
            return TRUE;
          },
          reinterpret_cast<LPARAM>(&children));
      for (HWND child : children) {
        push_unique(child);
      }
    }

    applied_count = static_cast<int>(hwnds.size());
    if (!hwnds.empty()) {
      bar_ok = ApplyMagFilterToChannelOnWorker(
          bar_mag_, hwnds, force_recreate_control, &filter_err);
      if (overlay_mag_.host_hwnd && IsWindow(overlay_mag_.host_hwnd)) {
        DWORD ov_err = 0;
        overlay_ok = ApplyMagFilterToChannelOnWorker(
            overlay_mag_, hwnds, force_recreate_control, &ov_err);
        if (!overlay_ok) {
          // Never keep an unfiltered overlay channel alive; fall back safely
          // to sharing bar_mag_ (which still runs post-resize warmup).
          DestroyMagChannelOnWorker(overlay_mag_);
          if (filter_err == 0) filter_err = ov_err;
        }
      }
    }
  }

  {
    char buf[220] = {};
    std::snprintf(
        buf, sizeof(buf),
        "[Mag] ApplyFilter count=%d barOk=%d ovOk=%d err=%lu targetVis=%d children=%d",
        applied_count, bar_ok ? 1 : 0, overlay_ok ? 1 : 0, filter_err,
        (target_hwnd_ && IsWindowVisible(target_hwnd_)) ? 1 : 0,
        include_target_children ? 1 : 0);
    process_elevation::LogRelaunchEvent(buf);
  }

  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    if (epoch > filter_applied_epoch_) {
      filter_applied_epoch_ = epoch;
    }
  }
  filter_applied_cv_.notify_all();
  return bar_ok;
}

bool DesktopCapture::EnsureMagChannelPlacementOnWorker(MagChannel& channel,
                                                       const RECT& monitor_rect,
                                                       int width,
                                                       int height,
                                                       bool* out_resized) {
  if (out_resized) *out_resized = false;
  if (!channel.host_hwnd || !IsWindow(channel.host_hwnd) ||
      !channel.mag_hwnd || !IsWindow(channel.mag_hwnd)) {
    return false;
  }

  const int target_x = monitor_rect.left;
  const int target_y = monitor_rect.top;
  const int target_w = std::max(1, width);
  const int target_h = std::max(1, height);

  if (!channel.host_visible || channel.host_x != target_x ||
      channel.host_y != target_y || channel.host_w != target_w ||
      channel.host_h != target_h) {
    SetWindowPos(channel.host_hwnd, HWND_BOTTOM, target_x, target_y, target_w,
                 target_h, SWP_NOACTIVATE);
    SetWindowPos(channel.mag_hwnd, nullptr, 0, 0, target_w, target_h,
                 SWP_NOZORDER | SWP_NOACTIVATE);
    if (!channel.host_visible) {
      ShowWindow(channel.host_hwnd, SW_SHOWNOACTIVATE);
      channel.host_visible = true;
    }
    channel.host_x = target_x;
    channel.host_y = target_y;
    channel.host_w = target_w;
    channel.host_h = target_h;
    if (out_resized) *out_resized = true;
  }
  return true;
}

bool DesktopCapture::VerifyMagExclusionOnWorker(const BarCaptureGeometry& geom,
                                                const uint32_t* mag_rgba) {
  if (mag_exclusion_verified_ || !mag_rgba || !target_hwnd_ ||
      !IsWindowVisible(target_hwnd_)) {
    return true;
  }
  const uint64_t verify_after =
      mag_verify_after_ms_.load(std::memory_order_acquire);
  const uint64_t now = GetTickCount64();
  if (verify_after == 0 || now < verify_after) {
    return true;
  }

  // Gate the self-check until Flutter has genuinely painted its first visible
  // frame AND sampled at least 3 backdrop frames. During a cold OS logon boot,
  // the 250 ms reveal fallback can show a still-transparent SwapChain before
  // shaders finish compiling; comparing an empty transparent window against the
  // backdrop yields 0.00% diff and must NOT be misclassified as self-capture.
  const uint64_t shown_since =
      target_shown_since_ms_.load(std::memory_order_acquire);
  const bool cold_boot_grace_elapsed =
      shown_since > 0 && (now - shown_since) >= 6000;
  const bool first_frame_ready =
      first_frame_rendered_.load(std::memory_order_acquire) ||
      cold_boot_grace_elapsed;
  const uint64_t consumed = GetConsumedGeneration();
  if (!first_frame_ready || consumed < 3) {
    mag_verify_after_ms_.store(now + 500, std::memory_order_release);
    return true;
  }

  // Compute the active visible taskbar screen rectangle inside capture_rect so
  // both the obstruction probe and Mag-vs-BitBlt comparison stay strictly
  // inside the visible glass + icons (ignoring transparent side/bottom margins).
  RECT check_screen_rc = geom.capture_rect;
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    if (has_visible_bar_client_rect_ &&
        target_client_rect_.right > target_client_rect_.left &&
        target_client_rect_.bottom > target_client_rect_.top) {
      RECT vis_screen{
          target_client_rect_.left + visible_bar_client_rect_px_.left,
          target_client_rect_.top + visible_bar_client_rect_px_.top,
          target_client_rect_.left + visible_bar_client_rect_px_.right,
          target_client_rect_.top + visible_bar_client_rect_px_.bottom,
      };
      RECT clipped{};
      if (IntersectRect(&clipped, &vis_screen, &geom.capture_rect)) {
        check_screen_rc = clipped;
      }
    }
  }

  // Only run the Mag-vs-BitBlt comparison when the taskbar capsule is actually
  // unobstructed on screen (not covered by a fullscreen game / topmost app),
  // otherwise both Mag and BitBlt see the covering window and look identical.
  const POINT probe_pt{
      (check_screen_rc.left + check_screen_rc.right) / 2,
      (check_screen_rc.top + check_screen_rc.bottom) / 2,
  };
  HWND top_at_center = WindowFromPoint(probe_pt);
  if (top_at_center) {
    top_at_center = GetAncestor(top_at_center, GA_ROOT);
  }
  if (top_at_center != target_hwnd_) {
    mag_verify_after_ms_.store(now + 500, std::memory_order_release);
    return true;
  }

  const int width = geom.capture_rect.right - geom.capture_rect.left;
  const int height = geom.capture_rect.bottom - geom.capture_rect.top;
  if (width <= 0 || height <= 0 || !bar_dib_.Ensure(width, height)) {
    return true;
  }

  HDC screen_dc = GetDC(nullptr);
  if (!screen_dc) {
    return true;
  }
  const BOOL blt_ok = BitBlt(bar_dib_.mem_dc, 0, 0, width, height, screen_dc,
                             geom.capture_rect.left, geom.capture_rect.top,
                             SRCCOPY);
  ReleaseDC(nullptr, screen_dc);
  if (!blt_ok || !bar_dib_.bits) {
    return true;
  }

  // Compare Mag output against external BitBlt inside the visible bar body
  // (where the WDA_NONE taskbar glass + icons are visibly drawn). If
  // Magnification is properly excluding self_hwnd_, Mag sees the clean backdrop
  // while BitBlt sees the rendered taskbar, producing a substantial pixel diff.
  const int rel_l = check_screen_rc.left - geom.capture_rect.left;
  const int rel_t = check_screen_rc.top - geom.capture_rect.top;
  const int rel_r = check_screen_rc.right - geom.capture_rect.left;
  const int rel_b = check_screen_rc.bottom - geom.capture_rect.top;
  const int x0 = std::clamp(rel_l + 8, 0, width);
  const int x1 = std::clamp(rel_r - 8, x0, width);
  const int y0 = std::clamp(rel_t + 6, 0, height);
  const int y1 = std::clamp(rel_b - 6, y0, height);
  const auto* blt_bgra = static_cast<const uint32_t*>(bar_dib_.bits);

  int sampled = 0;
  int differed = 0;
  for (int y = y0; y < y1; y += 2) {
    for (int x = x0; x < x1; x += 2) {
      ++sampled;
      const size_t idx = static_cast<size_t>(y) * static_cast<size_t>(width) +
                         static_cast<size_t>(x);
      const uint32_t bpx = blt_bgra[idx];
      const uint32_t mpx = mag_rgba[idx];
      const int br = static_cast<int>((bpx >> 16) & 0xFFu);
      const int bg = static_cast<int>((bpx >> 8) & 0xFFu);
      const int bb = static_cast<int>(bpx & 0xFFu);
      const int mr = static_cast<int>(mpx & 0xFFu);
      const int mg = static_cast<int>((mpx >> 8) & 0xFFu);
      const int mb = static_cast<int>((mpx >> 16) & 0xFFu);
      if (std::abs(br - mr) > 12 || std::abs(bg - mg) > 12 ||
          std::abs(bb - mb) > 12) {
        ++differed;
      }
    }
  }
  bar_dib_.Release();

  if (sampled == 0) {
    return true;
  }
  const double diff_pct = (100.0 * differed) / sampled;
  {
    char buf[200] = {};
    std::snprintf(buf, sizeof(buf),
                  "[Mag] exclusion check: diff=%.2f%% (%d/%d) includeChildren=%d",
                  diff_pct, differed, sampled, mag_include_children_ ? 1 : 0);
    process_elevation::LogRelaunchEvent(buf);
  }

  if (diff_pct >= 1.0) {
    mag_exclusion_verified_ = true;
    mag_leak_suspect_count_ = 0;
    mag_verify_after_ms_.store(0, std::memory_order_release);
    return true;
  }

  // Self-capture leak detected (Mag output matches external BitBlt including
  // the visible taskbar). Give transient cold-boot frames a grace retry first,
  // then try excluding child HWNDs (FLUTTERVIEW), and degrade to GDI only if
  // the leak persists across all stages.
  ++mag_leak_suspect_count_;
  if (mag_leak_suspect_count_ == 1) {
    mag_verify_after_ms_.store(now + 500, std::memory_order_release);
    return true;
  }
  if (!mag_include_children_) {
    mag_include_children_ = true;
    ApplyMagFilterListOnWorker(true, true);
    mag_verify_after_ms_.store(now + 500, std::memory_order_release);
    return false;
  }
  if (mag_leak_suspect_count_ >= 3) {
    process_elevation::LogRelaunchEvent(
        "[Mag] self-capture leak persisted after child exclusion; degrading to GDI");
    DegradeToGdiOnWorker();
    return false;
  }
  mag_verify_after_ms_.store(now + 500, std::memory_order_release);
  return false;
}

bool DesktopCapture::CaptureRectViaMagOnWorker(MagChannel& channel,
                                               const RECT& monitor_rect,
                                               const RECT& screen_rect,
                                               uint32_t* dst_rgba,
                                               const uint32_t* prev_rgba,
                                               bool* out_changed) {
  if (out_changed) *out_changed = false;
  if (!mag_initialized_ || !channel.mag_hwnd || !dst_rgba) {
    return false;
  }

  const int width = screen_rect.right - screen_rect.left;
  const int height = screen_rect.bottom - screen_rect.top;
  if (width <= 0 || height <= 0 || width > 8192 || height > 4096) {
    return false;
  }

  bool resized = false;
  if (!EnsureMagChannelPlacementOnWorker(channel, monitor_rect, width, height,
                                         &resized)) {
    return false;
  }

  // Apply any pending excluded-window changes before capturing.
  bool need_filter = false;
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    need_filter = (filter_requested_epoch_ > filter_applied_epoch_);
  }
  if (need_filter) {
    if (!ApplyMagFilterListOnWorker(true, mag_include_children_)) {
      return false;
    }
    if (!channel.mag_hwnd || !IsWindow(channel.mag_hwnd)) {
      return false;
    }
  }

  MagCaptureSink sink{};
  sink.dst = dst_rgba;
  sink.prev = prev_rgba;
  sink.expected_width = width;
  sink.expected_height = height;

  struct SinkGuard {
    DesktopCapture* self;
    DesktopCapture* prev_tls;
    MagCaptureSink* prev_sink;
    explicit SinkGuard(DesktopCapture* s)
        : self(s), prev_tls(tls_mag_capture), prev_sink(s->active_mag_sink_) {
      tls_mag_capture = s;
    }
    ~SinkGuard() {
      self->active_mag_sink_ = prev_sink;
      tls_mag_capture = prev_tls;
    }
  } guard(this);

  if (resized) {
    // Windows 11 DWM asynchronously reallocates WC_MAGNIFIER's internal
    // surface after SetWindowPos resize: the first MagSetWindowSource call
    // triggers that reallocation and frequently returns all-black or
    // half-black stale pixels. Run one zero-copy warmup pass first
    // (active_mag_sink_ == nullptr) so DWM commits the new surface size before
    // the real capture.
    active_mag_sink_ = nullptr;
    mag_api_.set_window_source(channel.mag_hwnd, screen_rect);
  }

  active_mag_sink_ = &sink;
  BOOL src_ok = mag_api_.set_window_source(channel.mag_hwnd, screen_rect);
  if (!src_ok || !sink.callback_received || !sink.format_valid) {
    return false;
  }

  // Defense-in-depth: if DWM still needed one extra composition beat after a
  // resize or fresh control creation under heavy GPU load, flush once and
  // recapture so frozen overlay snapshots never lock onto a transient
  // all-black buffer.
  if ((resized || !channel.has_captured_once) &&
      IsSampledBlackResizeArtifactRgba(dst_rgba, width, height)) {
    DwmFlush();
    sink.callback_received = false;
    sink.format_valid = false;
    sink.changed = false;
    src_ok = mag_api_.set_window_source(channel.mag_hwnd, screen_rect);
    if (!src_ok || !sink.callback_received || !sink.format_valid) {
      return false;
    }
    char buf[160] = {};
    std::snprintf(buf, sizeof(buf),
                  "[Mag] post-resize DwmFlush settle retry (%dx%d)",
                  width, height);
    process_elevation::LogRelaunchEvent(buf);
  }

  channel.has_captured_once = true;
  if (out_changed) {
    *out_changed = sink.changed;
  }
  return true;
}

bool DesktopCapture::InitMagnificationOnWorker() {
  ShutdownMagnificationOnWorker();
  if (!mag_api_.Load()) {
    return false;
  }
  if (!mag_api_.init()) {
    mag_api_.Unload();
    return false;
  }
  mag_initialized_ = true;

  HINSTANCE hinst = GetModuleHandleW(nullptr);
  WNDCLASSEXW existing{};
  existing.cbSize = sizeof(existing);
  if (!GetClassInfoExW(hinst, kMagHostWindowClass, &existing)) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = DefWindowProcW;
    wc.hInstance = hinst;
    wc.lpszClassName = kMagHostWindowClass;
    RegisterClassExW(&wc);
  }

  const RECT mon_rect = GetMonitorRectForWindow(target_hwnd_);
  constexpr int kInitSize = 64;
  if (!CreateMagHostOnWorker(bar_mag_, mon_rect, kInitSize, kInitSize) ||
      !RecreateMagControlOnWorker(bar_mag_, kInitSize, kInitSize)) {
    ShutdownMagnificationOnWorker();
    return false;
  }

  // Create a dedicated overlay Magnifier channel so opening/closing popups
  // never resizes bar_mag_ (eliminating post-close black flashes on the bar
  // and reusing the last popup size with zero resize warmup).
  if (!CreateMagHostOnWorker(overlay_mag_, mon_rect, kInitSize, kInitSize) ||
      !RecreateMagControlOnWorker(overlay_mag_, kInitSize, kInitSize)) {
    DestroyMagChannelOnWorker(overlay_mag_);
  }

  if (!ApplyMagFilterListOnWorker(false, false)) {
    ShutdownMagnificationOnWorker();
    return false;
  }

  // Self-test a tiny 64x64 capture to guarantee DWM actually invokes our
  // scaling callback on this OS / display driver configuration.
  std::vector<uint32_t> probe_rgba(static_cast<size_t>(kInitSize) * kInitSize);
  RECT probe_rect{mon_rect.left, mon_rect.top, mon_rect.left + kInitSize,
                  mon_rect.top + kInitSize};
  bool probe_changed = false;
  if (!CaptureRectViaMagOnWorker(bar_mag_, mon_rect, probe_rect,
                                 probe_rgba.data(), nullptr, &probe_changed)) {
    ShutdownMagnificationOnWorker();
    return false;
  }

  using_magnification_.store(true, std::memory_order_release);
  return true;
}

void DesktopCapture::ShutdownMagnificationOnWorker() {
  DestroyMagChannelOnWorker(overlay_mag_);
  DestroyMagChannelOnWorker(bar_mag_);
  if (mag_initialized_ && mag_api_.uninit) {
    mag_api_.uninit();
  }
  mag_initialized_ = false;
  mag_include_children_ = false;
  mag_exclusion_verified_ = false;
  mag_leak_suspect_count_ = 0;
  mag_verify_after_ms_.store(0, std::memory_order_release);
  mag_consecutive_failures_ = 0;
  overlay_mag_consecutive_failures_ = 0;
  mag_api_.Unload();
}

void DesktopCapture::DegradeToGdiOnWorker() {
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    overlay_live_.active = false;
    overlay_live_dirty_ = false;
  }
  gdi_affinity_grace_until_ms_.store(GetTickCount64() + kGdiAffinityGraceMs,
                                     std::memory_order_release);
  const bool was_mag =
      using_magnification_.exchange(false, std::memory_order_acq_rel);
  ShutdownMagnificationOnWorker();
  filter_applied_cv_.notify_all();
  if (was_mag) {
    HWND notify_hwnd = fallback_notify_hwnd_.load(std::memory_order_acquire);
    UINT notify_msg = fallback_notify_msg_.load(std::memory_order_acquire);
    if (notify_hwnd && notify_msg != 0 && IsWindow(notify_hwnd)) {
      PostMessageW(notify_hwnd, notify_msg, 0, 0);
    }
  }
}

void DesktopCapture::HandleMagFailureOnWorker() {
  ++mag_consecutive_failures_;
  if (mag_consecutive_failures_ == 3) {
    // Attempt one clean control recovery (handles DWM restarts / mode resets).
    const bool bar_ok = RecreateMagControlOnWorker(
        bar_mag_, std::max(64, bar_mag_.host_w), std::max(64, bar_mag_.host_h));
    if (overlay_mag_.host_hwnd && IsWindow(overlay_mag_.host_hwnd)) {
      RecreateMagControlOnWorker(overlay_mag_,
                                 std::max(64, overlay_mag_.host_w),
                                 std::max(64, overlay_mag_.host_h));
    }
    if (!bar_ok || !ApplyMagFilterListOnWorker(false, mag_include_children_)) {
      DegradeToGdiOnWorker();
    }
  } else if (mag_consecutive_failures_ >= 5) {
    DegradeToGdiOnWorker();
  }
}

void DesktopCapture::HandleOverlayMagFailureOnWorker() {
  ++overlay_mag_consecutive_failures_;
  if (overlay_mag_consecutive_failures_ == 3) {
    // Recover ONLY the overlay Magnifier control without disturbing bar_mag_.
    if (overlay_mag_.host_hwnd && IsWindow(overlay_mag_.host_hwnd)) {
      if (RecreateMagControlOnWorker(overlay_mag_,
                                     std::max(64, overlay_mag_.host_w),
                                     std::max(64, overlay_mag_.host_h))) {
        ApplyMagFilterListOnWorker(false, mag_include_children_);
      }
    }
  } else if (overlay_mag_consecutive_failures_ >= 5) {
    process_elevation::LogRelaunchEvent(
        "[Mag] overlay live capture paused after repeated failures; keeping last clean frame");
    std::lock_guard<std::mutex> lock(geom_mutex_);
    overlay_live_.active = false;
    overlay_live_dirty_ = false;
  }
}

void DesktopCapture::ProcessOverlayRequestOnWorker(OverlayCaptureRequest& req) {
  const int width = req.screen_cap.right - req.screen_cap.left;
  const int height = req.screen_cap.bottom - req.screen_cap.top;
  uint64_t gen = 0;

  bool stale_request = false;
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    stale_request = (req.epoch != 0 && req.epoch != overlay_session_epoch_);
  }

  if (!stale_request && width > 0 && height > 0 && width <= 8192 &&
      height <= 4096 && overlay_state_ && overlay_texture_id_ >= 0 &&
      !shutting_down_.load(std::memory_order_acquire)) {
    if (using_magnification_.load(std::memory_order_acquire)) {
      const size_t pixel_count =
          static_cast<size_t>(width) * static_cast<size_t>(height);
      const size_t byte_count = pixel_count * 4u;
      auto frame = AcquireOverlayFrameBuffer(byte_count);
      frame->width = static_cast<size_t>(width);
      frame->height = static_cast<size_t>(height);

      bool used_dedicated_ov =
          (overlay_mag_.mag_hwnd && IsWindow(overlay_mag_.mag_hwnd));
      MagChannel& ov_channel = used_dedicated_ov ? overlay_mag_ : bar_mag_;
      bool dummy_changed = false;
      bool ok = CaptureRectViaMagOnWorker(
          ov_channel, req.monitor_rect, req.screen_cap,
          reinterpret_cast<uint32_t*>(frame->pixels.data()), nullptr,
          &dummy_changed);
      if (!ok) {
        // Retry once after rebuilding the Magnifier control at target size.
        const bool can_rebuild_ov =
            (overlay_mag_.host_hwnd && IsWindow(overlay_mag_.host_hwnd));
        MagChannel& retry_channel = can_rebuild_ov ? overlay_mag_ : bar_mag_;
        if (RecreateMagControlOnWorker(retry_channel, width, height) &&
            ApplyMagFilterListOnWorker(false, mag_include_children_)) {
          used_dedicated_ov =
              (overlay_mag_.mag_hwnd && IsWindow(overlay_mag_.mag_hwnd));
          MagChannel& active_channel =
              used_dedicated_ov ? overlay_mag_ : bar_mag_;
          ok = CaptureRectViaMagOnWorker(
              active_channel, req.monitor_rect, req.screen_cap,
              reinterpret_cast<uint32_t*>(frame->pixels.data()), nullptr,
              &dummy_changed);
        }
      }
      if (!ok && used_dedicated_ov && bar_mag_.mag_hwnd &&
          IsWindow(bar_mag_.mag_hwnd)) {
        // Dedicated overlay_mag_ failed even after rebuild: tear it down and
        // try a one-shot static capture on bar_mag_ so healthy bar_mag_ is not
        // unnecessarily degraded to GDI.
        DestroyMagChannelOnWorker(overlay_mag_);
        used_dedicated_ov = false;
        ok = CaptureRectViaMagOnWorker(
            bar_mag_, req.monitor_rect, req.screen_cap,
            reinterpret_cast<uint32_t*>(frame->pixels.data()), nullptr,
            &dummy_changed);
      }

      if (ok) {
        overlay_mag_consecutive_failures_ = 0;
        bool published = false;
        {
          // Strict lock ordering: geom_mutex_ -> overlay_state_->mutex.
          std::lock_guard<std::mutex> lock(geom_mutex_);
          const bool epoch_valid =
              (req.epoch == 0 || req.epoch == overlay_session_epoch_) &&
              !shutting_down_.load(std::memory_order_acquire);
          if (epoch_valid) {
            gen = next_overlay_generation_.fetch_add(1,
                                                     std::memory_order_acq_rel) +
                  1;
            frame->generation = gen;
            current_metrics_.overlay_texture_id = overlay_texture_id_;
            current_metrics_.overlay_origin_x =
                req.screen_cap.left - req.client_rect.left;
            current_metrics_.overlay_origin_y =
                req.screen_cap.top - req.client_rect.top;
            current_metrics_.overlay_width = width;
            current_metrics_.overlay_height = height;

            if (used_dedicated_ov) {
              overlay_live_.active = true;
              overlay_live_.epoch = req.epoch;
              overlay_live_.screen_cap = req.screen_cap;
              overlay_live_.monitor_rect = req.monitor_rect;
              overlay_live_.client_rect = req.client_rect;
              overlay_live_.live_after_ms =
                  GetTickCount64() + kOverlayOpenGraceMs;
              overlay_live_dirty_ = true;
            } else {
              overlay_live_.active = false;
              overlay_live_dirty_ = false;
            }

            std::lock_guard<std::mutex> state_lock(overlay_state_->mutex);
            if (overlay_state_->alive &&
                !overlay_state_->shutting_down.load(
                    std::memory_order_acquire)) {
              overlay_state_->latest_frame = frame;
              published = true;
            }
          }
        }
        if (published) {
          last_published_overlay_frame_ = std::move(frame);
          overlay_unchanged_streak_.store(0, std::memory_order_release);
          if (registrar_ && overlay_texture_id_ >= 0 &&
              !shutting_down_.load(std::memory_order_acquire)) {
            FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
                registrar_, overlay_texture_id_);
          }
        }
      } else {
        DegradeToGdiOnWorker();
      }
    }

    if (gen == 0 && !using_magnification_.load(std::memory_order_acquire)) {
      gen = PublishOverlayViaGdi(req.screen_cap, req.client_rect, req.epoch);
    }
  }

  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    overlay_req_.pending = false;
    overlay_req_.completed = true;
    overlay_req_.result_generation = gen;
  }
  overlay_req_cv_.notify_all();
}

bool DesktopCapture::CaptureOverlayLiveOnWorker(const OverlayLiveState& live,
                                                bool* out_changed) {
  if (out_changed) *out_changed = false;
  if (!live.active ||
      !using_magnification_.load(std::memory_order_acquire) ||
      !overlay_mag_.mag_hwnd || !IsWindow(overlay_mag_.mag_hwnd) ||
      shutting_down_.load(std::memory_order_acquire) ||
      !enabled_.load(std::memory_order_acquire) ||
      power_paused_.load(std::memory_order_acquire) ||
      screenshot_frozen_.load(std::memory_order_acquire) ||
      !overlay_state_ || overlay_texture_id_ < 0) {
    return true;
  }

  const int width = live.screen_cap.right - live.screen_cap.left;
  const int height = live.screen_cap.bottom - live.screen_cap.top;
  if (width <= 0 || height <= 0 || width > 8192 || height > 4096) {
    return true;
  }

  const size_t pixel_count =
      static_cast<size_t>(width) * static_cast<size_t>(height);
  const size_t byte_count = pixel_count * 4u;
  auto frame = AcquireOverlayFrameBuffer(byte_count);

  const uint32_t* prev_ptr = nullptr;
  if (last_published_overlay_frame_ &&
      last_published_overlay_frame_->width == static_cast<size_t>(width) &&
      last_published_overlay_frame_->height == static_cast<size_t>(height) &&
      last_published_overlay_frame_->pixels.size() == byte_count) {
    prev_ptr = reinterpret_cast<const uint32_t*>(
        last_published_overlay_frame_->pixels.data());
  }

  bool changed = false;
  if (!CaptureRectViaMagOnWorker(
          overlay_mag_, live.monitor_rect, live.screen_cap,
          reinterpret_cast<uint32_t*>(frame->pixels.data()), prev_ptr,
          &changed)) {
    HandleOverlayMagFailureOnWorker();
    return false;
  }

  overlay_mag_consecutive_failures_ = 0;
  if (!changed) {
    return true;
  }

  bool published = false;
  {
    // Re-verify session epoch under geom_mutex_ -> overlay_state_->mutex so
    // an in-flight capture can never overwrite a closed placeholder or new
    // popup session.
    std::lock_guard<std::mutex> lock(geom_mutex_);
    if (!overlay_live_.active ||
        overlay_live_.epoch != live.epoch ||
        overlay_session_epoch_ != live.epoch ||
        shutting_down_.load(std::memory_order_acquire) ||
        !enabled_.load(std::memory_order_acquire) ||
        power_paused_.load(std::memory_order_acquire) ||
        screenshot_frozen_.load(std::memory_order_acquire)) {
      return true;
    }

    frame->width = static_cast<size_t>(width);
    frame->height = static_cast<size_t>(height);
    frame->generation =
        next_overlay_generation_.fetch_add(1, std::memory_order_acq_rel) + 1;

    std::lock_guard<std::mutex> state_lock(overlay_state_->mutex);
    if (overlay_state_->alive &&
        !overlay_state_->shutting_down.load(std::memory_order_acquire)) {
      overlay_state_->latest_frame = frame;
      published = true;
    }
  }

  if (published) {
    if (out_changed) *out_changed = true;
    last_published_overlay_frame_ = std::move(frame);
    if (registrar_ && overlay_texture_id_ >= 0 &&
        !shutting_down_.load(std::memory_order_acquire)) {
      FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
          registrar_, overlay_texture_id_);
    }
  }
  return true;
}

bool DesktopCapture::CaptureBarBitBltLocked(const BarCaptureGeometry& geom,
                                            bool force_publish,
                                            bool* out_changed) {
  const int width = geom.capture_rect.right - geom.capture_rect.left;
  const int height = geom.capture_rect.bottom - geom.capture_rect.top;
  if (!bar_dib_.Ensure(width, height)) {
    return false;
  }

  HDC screen_dc = GetDC(nullptr);
  if (!screen_dc) {
    return false;
  }
  const BOOL blt_ok = BitBlt(bar_dib_.mem_dc, 0, 0, width, height, screen_dc,
                             geom.capture_rect.left, geom.capture_rect.top,
                             SRCCOPY);
  ReleaseDC(nullptr, screen_dc);
  if (!blt_ok || !bar_dib_.bits) {
    return false;
  }

  const size_t pixel_count = static_cast<size_t>(width) * height;
  const size_t byte_count = pixel_count * 4u;
  auto frame = AcquireBarFrameBuffer(byte_count);

  const uint32_t* prev_ptr = nullptr;
  if (!force_publish && last_published_bar_frame_ &&
      last_published_bar_frame_->width == static_cast<size_t>(width) &&
      last_published_bar_frame_->height == static_cast<size_t>(height) &&
      last_published_bar_frame_->pixels.size() == byte_count) {
    prev_ptr = reinterpret_cast<const uint32_t*>(
        last_published_bar_frame_->pixels.data());
  }

  const bool changed = SwizzleBgraToRgbaAndDiff(
      static_cast<const uint32_t*>(bar_dib_.bits),
      reinterpret_cast<uint32_t*>(frame->pixels.data()), prev_ptr, pixel_count);

  if (!force_publish && !changed) {
    return true;
  }

  if (out_changed) *out_changed = true;
  frame->width = static_cast<size_t>(width);
  frame->height = static_cast<size_t>(height);
  frame->generation =
      next_bar_generation_.fetch_add(1, std::memory_order_acq_rel) + 1;
  last_published_bar_frame_ = frame;

  if (bar_state_) {
    std::lock_guard<std::mutex> lock(bar_state_->mutex);
    if (bar_state_->alive &&
        !bar_state_->shutting_down.load(std::memory_order_acquire)) {
      bar_state_->latest_frame = std::move(frame);
    }
  }
  if (registrar_ && texture_id_ >= 0 &&
      !shutting_down_.load(std::memory_order_acquire)) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        registrar_, texture_id_);
  }
  return true;
}

bool DesktopCapture::CaptureBarOnWorker(const BarCaptureGeometry& geom,
                                        bool force_publish,
                                        bool* out_changed) {
  if (out_changed) *out_changed = false;
  const int width = geom.capture_rect.right - geom.capture_rect.left;
  const int height = geom.capture_rect.bottom - geom.capture_rect.top;
  if (width <= 0 || height <= 0 || width > 8192 || height > 4096) {
    return false;
  }

  std::lock_guard<std::mutex> cap_lock(capture_mutex_);
  const bool using_mag = using_magnification_.load(std::memory_order_acquire);
  const bool has_dedicated_ov =
      using_mag && overlay_mag_.mag_hwnd && IsWindow(overlay_mag_.mag_hwnd);
  const bool bar_blocked_by_overlay =
      overlay_active_.load(std::memory_order_acquire) && !has_dedicated_ov;
  if (bar_blocked_by_overlay ||
      screenshot_frozen_.load(std::memory_order_acquire) ||
      power_paused_.load(std::memory_order_acquire) ||
      shutting_down_.load(std::memory_order_acquire)) {
    return true;
  }

  if (using_mag) {
    const size_t pixel_count = static_cast<size_t>(width) * height;
    const size_t byte_count = pixel_count * 4u;
    auto frame = AcquireBarFrameBuffer(byte_count);

    const uint32_t* prev_ptr = nullptr;
    if (!force_publish && last_published_bar_frame_ &&
        last_published_bar_frame_->width == static_cast<size_t>(width) &&
        last_published_bar_frame_->height == static_cast<size_t>(height) &&
        last_published_bar_frame_->pixels.size() == byte_count) {
      prev_ptr = reinterpret_cast<const uint32_t*>(
          last_published_bar_frame_->pixels.data());
    }

    bool changed = false;
    if (CaptureRectViaMagOnWorker(
            bar_mag_, geom.monitor_rect, geom.capture_rect,
            reinterpret_cast<uint32_t*>(frame->pixels.data()), prev_ptr,
            &changed)) {
      mag_consecutive_failures_ = 0;
      if (!mag_exclusion_verified_) {
        if (!VerifyMagExclusionOnWorker(
                geom,
                reinterpret_cast<const uint32_t*>(frame->pixels.data()))) {
          // Filter adjusted or degraded to GDI; skip publishing this leaked
          // frame so the taskbar never flashes overexposed glass. If degraded,
          // let the UI thread apply WDA_EXCLUDEFROMCAPTURE before the next tick.
          return true;
        }
      }
      if (!force_publish && !changed) {
        return true;
      }
      if (out_changed) *out_changed = true;
      frame->width = static_cast<size_t>(width);
      frame->height = static_cast<size_t>(height);
      frame->generation =
          next_bar_generation_.fetch_add(1, std::memory_order_acq_rel) + 1;
      last_published_bar_frame_ = frame;

      if (bar_state_) {
        std::lock_guard<std::mutex> lock(bar_state_->mutex);
        if (bar_state_->alive &&
            !bar_state_->shutting_down.load(std::memory_order_acquire)) {
          bar_state_->latest_frame = std::move(frame);
        }
      }
      if (registrar_ && texture_id_ >= 0 &&
          !shutting_down_.load(std::memory_order_acquire)) {
        FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
            registrar_, texture_id_);
      }
      return true;
    }

    HandleMagFailureOnWorker();
    // Do NOT fall through straight into GDI BitBlt on the tick where Mag
    // degraded: wait for the UI thread to apply WDA_EXCLUDEFROMCAPTURE first.
    return false;
  }

  return CaptureBarBitBltLocked(geom, force_publish, out_changed);
}

void DesktopCapture::WorkerLoop() {
  const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  InitMagnificationOnWorker();
  {
    std::lock_guard<std::mutex> lock(init_mutex_);
    worker_initialized_ = true;
  }
  init_cv_.notify_all();

  bool trimmed_for_pause = false;
  bool last_captured_was_overlay = false;
  auto next_bar_tp = std::chrono::steady_clock::now();
  auto next_overlay_tp = std::chrono::steady_clock::now();

  while (running_.load(std::memory_order_acquire) &&
         !shutting_down_.load(std::memory_order_acquire)) {
    PumpWorkerMessages();

    // 0. Service explicit in-place Magnification retry requests from Settings.
    if (retry_mag_requested_.exchange(false, std::memory_order_acq_rel)) {
      if (!using_magnification_.load(std::memory_order_acquire)) {
        process_elevation::LogRelaunchEvent(
            "[Mag] Retry requested; attempting in-place Magnification recovery");
        if (InitMagnificationOnWorker()) {
          mag_exclusion_verified_ = false;
          mag_leak_suspect_count_ = 0;
          overlay_mag_consecutive_failures_ = 0;
          gdi_affinity_grace_until_ms_.store(0, std::memory_order_release);
          mag_verify_after_ms_.store(GetTickCount64() + 450,
                                     std::memory_order_release);
          {
            std::lock_guard<std::mutex> lock(geom_mutex_);
            geometry_dirty_ = true;
          }
          next_bar_tp = std::chrono::steady_clock::now();
          next_overlay_tp = next_bar_tp;
          HWND notify_hwnd =
              fallback_notify_hwnd_.load(std::memory_order_acquire);
          UINT notify_msg =
              fallback_notify_msg_.load(std::memory_order_acquire);
          if (notify_hwnd && notify_msg != 0 && IsWindow(notify_hwnd)) {
            PostMessageW(notify_hwnd, notify_msg, 1, 0);
          }
        } else {
          process_elevation::LogRelaunchEvent(
              "[Mag] Retry failed; staying on GDI fallback");
        }
      } else {
        // Already on Magnification: simply refresh filter list & re-verify.
        ApplyMagFilterListOnWorker(true, mag_include_children_);
        HWND notify_hwnd =
            fallback_notify_hwnd_.load(std::memory_order_acquire);
        UINT notify_msg =
            fallback_notify_msg_.load(std::memory_order_acquire);
        if (notify_hwnd && notify_msg != 0 && IsWindow(notify_hwnd)) {
          PostMessageW(notify_hwnd, notify_msg, 1, 0);
        }
      }
    }

    // 1. Apply any pending excluded-window list updates promptly (even while
    //    frozen/paused) so SetExcludedWindows() never stalls.
    bool filter_pending = false;
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      filter_pending = (filter_requested_epoch_ > filter_applied_epoch_);
    }
    if (filter_pending) {
      if (using_magnification_.load(std::memory_order_acquire)) {
        ApplyMagFilterListOnWorker(true, mag_include_children_);
      } else {
        std::lock_guard<std::mutex> lock(geom_mutex_);
        filter_applied_epoch_ = filter_requested_epoch_;
        filter_applied_cv_.notify_all();
      }
    }

    // 2. Reclaim closed overlay buffers asynchronously on the worker thread so
    //    UI-thread popup dismissal never stalls on capture_mutex_.
    if (overlay_trim_requested_.exchange(false, std::memory_order_acq_rel)) {
      bool still_has_overlay = false;
      {
        std::lock_guard<std::mutex> lock(geom_mutex_);
        still_has_overlay = overlay_live_.active || overlay_req_.pending;
      }
      if (!still_has_overlay) {
        ReleaseOverlayBuffersOnWorker();
      }
    }

    // 3. Service high-priority synchronous initial overlay requests before any
    //    periodic live tick so opening/switching popups stays bounded to 1 tick.
    OverlayCaptureRequest active_req{};
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      if (overlay_req_.pending) {
        active_req = overlay_req_;
        overlay_req_.pending = false;
      }
    }
    if (active_req.pending) {
      ProcessOverlayRequestOnWorker(active_req);
      next_overlay_tp = std::chrono::steady_clock::now();
      continue;
    }

    const auto now_tp = std::chrono::steady_clock::now();
    const uint64_t now_ms = GetTickCount64();

    if (activity_wake_.exchange(false, std::memory_order_acq_rel)) {
      if (next_bar_tp > now_tp) next_bar_tp = now_tp;
      if (next_overlay_tp > now_tp) next_overlay_tp = now_tp;
    }

    const bool fully_paused =
        !enabled_.load(std::memory_order_acquire) ||
        power_paused_.load(std::memory_order_acquire);
    const bool screenshot_frozen =
        screenshot_frozen_.load(std::memory_order_acquire);
    const bool using_mag = using_magnification_.load(std::memory_order_acquire);
    const bool has_dedicated_ov_mag =
        using_mag && overlay_mag_.mag_hwnd && IsWindow(overlay_mag_.mag_hwnd);
    const uint64_t gdi_grace_until =
        gdi_affinity_grace_until_ms_.load(std::memory_order_acquire);
    const bool gdi_affinity_waiting =
        !using_mag && gdi_grace_until > 0 && now_ms < gdi_grace_until;

    RECT client_rect{};
    bool bar_force_publish = false;
    OverlayLiveState live_copy{};
    bool overlay_live_just_started = false;
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      client_rect = target_client_rect_;
      bar_force_publish = geometry_dirty_;
      live_copy = overlay_live_;
      overlay_live_just_started = overlay_live_dirty_;
      overlay_live_dirty_ = false;
    }
    if (overlay_live_just_started) {
      next_overlay_tp = now_tp;
    }

    const bool overlay_active =
        overlay_active_.load(std::memory_order_acquire);
    const bool bar_blocked_by_overlay = overlay_active && !has_dedicated_ov_mag;
    const bool bar_allowed =
        !fully_paused && !screenshot_frozen && !gdi_affinity_waiting &&
        !bar_blocked_by_overlay &&
        client_rect.right > client_rect.left &&
        client_rect.bottom > client_rect.top;

    const bool overlay_in_grace =
        live_copy.active && live_copy.live_after_ms > 0 &&
        now_ms < live_copy.live_after_ms;
    const bool overlay_allowed =
        !fully_paused && !screenshot_frozen && has_dedicated_ov_mag &&
        live_copy.active && !overlay_in_grace;

    if (!bar_allowed && !overlay_allowed) {
      // Never SW_HIDE mag_host_hwnd_: hiding a Magnification host can reset its
      // DWM filter list on Windows 11, while leaving the alpha=0 bottom-ordered
      // host idle (without calling MagSetWindowSource) consumes 0 CPU/GPU.
      // Release GDI DIB & spare ring buffers while hidden in fullscreen games
      // or during lock/screen-off so background footprint stays minimal.
      if (fully_paused && !trimmed_for_pause) {
        {
          std::lock_guard<std::mutex> cap_lock(capture_mutex_);
          bar_dib_.Release();
          overlay_dib_.Release();
          for (auto& slot : bar_ring_) {
            if (slot && slot.use_count() == 1 &&
                slot != last_published_bar_frame_) {
              slot.reset();
            }
          }
        }
        for (auto& slot : overlay_ring_) {
          if (slot && slot.use_count() == 1 &&
              slot != last_published_overlay_frame_) {
            slot.reset();
          }
        }
        trimmed_for_pause = true;
      }

      auto sleep_dur = kPausedSleepInterval;
      if (gdi_affinity_waiting) {
        const auto wait_ms =
            std::chrono::milliseconds(gdi_grace_until - now_ms + 2);
        if (wait_ms < sleep_dur) sleep_dur = wait_ms;
      }
      if (overlay_in_grace && !fully_paused && !screenshot_frozen &&
          has_dedicated_ov_mag) {
        const auto wait_ms =
            std::chrono::milliseconds(live_copy.live_after_ms - now_ms + 2);
        if (wait_ms < sleep_dur) sleep_dur = wait_ms;
      }

      std::unique_lock<std::mutex> lock(geom_mutex_);
      wake_cv_.wait_for(lock, sleep_dur, [this]() {
        const bool umag = using_magnification_.load(std::memory_order_acquire);
        const bool has_ov =
            umag && overlay_mag_.mag_hwnd && IsWindow(overlay_mag_.mag_hwnd);
        const bool has_client_rect =
            target_client_rect_.right > target_client_rect_.left &&
            target_client_rect_.bottom > target_client_rect_.top;
        const bool can_run_bar =
            has_client_rect &&
            enabled_.load(std::memory_order_acquire) &&
            !power_paused_.load(std::memory_order_acquire) &&
            !screenshot_frozen_.load(std::memory_order_acquire) &&
            (!overlay_active_.load(std::memory_order_acquire) || has_ov);
        return !running_.load(std::memory_order_acquire) ||
               shutting_down_.load(std::memory_order_acquire) ||
               retry_mag_requested_.load(std::memory_order_acquire) ||
               overlay_trim_requested_.load(std::memory_order_acquire) ||
               activity_wake_.load(std::memory_order_acquire) ||
               overlay_req_.pending || overlay_live_dirty_ ||
               (filter_requested_epoch_ > filter_applied_epoch_) ||
               (can_run_bar &&
                gdi_affinity_grace_until_ms_.load(std::memory_order_acquire) ==
                    0);
      });
      continue;
    }
    trimmed_for_pause = false;

    const bool bar_due =
        bar_allowed && (bar_force_publish || now_tp >= next_bar_tp);
    const bool overlay_due = overlay_allowed && (now_tp >= next_overlay_tp);

    if (bar_due || overlay_due) {
      // Execute at most ONE periodic channel per iteration, fairly alternating
      // when both are due so neither channel starves the other and synchronous
      // overlay_req_ latency remains bounded by a single MagSetWindowSource.
      bool run_overlay = false;
      if (bar_due && overlay_due) {
        run_overlay = bar_force_publish ? false : !last_captured_was_overlay;
      } else {
        run_overlay = overlay_due;
      }

      if (!run_overlay) {
        if (bar_force_publish) {
          std::lock_guard<std::mutex> lock(geom_mutex_);
          geometry_dirty_ = false;
        }
        const auto cap_start = std::chrono::steady_clock::now();
        bool changed = false;
        const int bar_h = bar_height_px_.load(std::memory_order_acquire);
        BarCaptureGeometry geom = ComputeBarGeometry(client_rect, bar_h);
        CaptureBarOnWorker(geom, bar_force_publish, &changed);

        int streak = 0;
        if (changed || bar_force_publish) {
          unchanged_streak_.store(0, std::memory_order_release);
        } else {
          streak = unchanged_streak_.fetch_add(1, std::memory_order_acq_rel) + 1;
        }

        auto target_interval = kActiveCaptureInterval;
        if (morph_burst_active_.load(std::memory_order_acquire)) {
          target_interval = kMorphBurstCaptureInterval;
        } else if (streak >= 20) {
          target_interval = kDeepIdleInterval;
        } else if (streak >= 8) {
          target_interval = kSlowStaticInterval;
        } else {
          const uint64_t last_act =
              last_activity_ms_.load(std::memory_order_acquire);
          if (last_act > 0 &&
              (GetTickCount64() - last_act) >= kActiveInteractionWindowMs) {
            target_interval = kAmbientWallpaperInterval;
          }
        }
        const auto after_tp = std::chrono::steady_clock::now();
        next_bar_tp = std::max(cap_start + target_interval,
                               after_tp + std::chrono::milliseconds(1));
        last_captured_was_overlay = false;
      } else {
        const auto cap_start = std::chrono::steady_clock::now();
        bool changed = false;
        const bool ok = CaptureOverlayLiveOnWorker(live_copy, &changed);

        auto target_interval = kOverlayFailureBackoffInterval;
        if (ok) {
          int streak = 0;
          if (changed) {
            overlay_unchanged_streak_.store(0, std::memory_order_release);
          } else {
            streak = overlay_unchanged_streak_.fetch_add(
                         1, std::memory_order_acq_rel) +
                     1;
          }

          const int64_t ov_w = std::max<int64_t>(
              0, live_copy.screen_cap.right - live_copy.screen_cap.left);
          const int64_t ov_h = std::max<int64_t>(
              0, live_copy.screen_cap.bottom - live_copy.screen_cap.top);
          const bool is_large = (ov_w * ov_h) > kLargeOverlayPixelThreshold;

          if (streak >= 20) {
            target_interval = kDeepIdleInterval;
          } else if (streak >= 8) {
            target_interval = kSlowStaticInterval;
          } else {
            const uint64_t last_act =
                last_activity_ms_.load(std::memory_order_acquire);
            const bool is_ambient =
                last_act > 0 &&
                (GetTickCount64() - last_act) >= kActiveInteractionWindowMs;
            if (is_ambient) {
              target_interval = is_large ? kLargeOverlayAmbientInterval
                                         : kSmallOverlayAmbientInterval;
            } else {
              target_interval = is_large ? kLargeOverlayActiveInterval
                                         : kActiveCaptureInterval;
            }
          }
        }
        const auto after_tp = std::chrono::steady_clock::now();
        next_overlay_tp = std::max(cap_start + target_interval,
                                   after_tp + std::chrono::milliseconds(1));
        last_captured_was_overlay = true;
      }
      continue;
    }

    // Neither channel is due yet: sleep precisely until the earliest deadline.
    auto earliest_tp = now_tp + kDeepIdleInterval;
    if (bar_allowed && next_bar_tp < earliest_tp) {
      earliest_tp = next_bar_tp;
    }
    if (overlay_allowed && next_overlay_tp < earliest_tp) {
      earliest_tp = next_overlay_tp;
    }
    if (overlay_in_grace && !fully_paused && !screenshot_frozen &&
        has_dedicated_ov_mag) {
      const auto grace_tp =
          now_tp + std::chrono::milliseconds(live_copy.live_after_ms - now_ms + 1);
      if (grace_tp < earliest_tp) {
        earliest_tp = grace_tp;
      }
    }
    if (gdi_affinity_waiting) {
      const auto gdi_tp =
          now_tp + std::chrono::milliseconds(gdi_grace_until - now_ms + 1);
      if (gdi_tp < earliest_tp) {
        earliest_tp = gdi_tp;
      }
    }

    std::unique_lock<std::mutex> lock(geom_mutex_);
    wake_cv_.wait_until(lock, earliest_tp, [this]() {
      return !running_.load(std::memory_order_acquire) ||
             shutting_down_.load(std::memory_order_acquire) ||
             retry_mag_requested_.load(std::memory_order_acquire) ||
             overlay_trim_requested_.load(std::memory_order_acquire) ||
             activity_wake_.load(std::memory_order_acquire) ||
             geometry_dirty_ || overlay_live_dirty_ || overlay_req_.pending ||
             (filter_requested_epoch_ > filter_applied_epoch_);
    });
  }

  ShutdownMagnificationOnWorker();
  if (SUCCEEDED(com_hr)) {
    CoUninitialize();
  }

  ReleaseOverlayBuffersOnWorker();
  std::lock_guard<std::mutex> cap_lock(capture_mutex_);
  bar_dib_.Release();
  for (auto& slot : bar_ring_) {
    slot.reset();
  }
  last_published_bar_frame_.reset();
}
