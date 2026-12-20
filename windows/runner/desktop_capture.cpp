#include "desktop_capture.h"

#include <algorithm>
#include <chrono>
#include <cstring>

namespace {

// Adaptive live capture pacing:
// - Active user interaction / recent window changes: 20 FPS (50 ms)
// - Continuous live wallpaper while user is idle (>= 5s): 12.5 FPS (80 ms)
// - Static pixels for >= 8 ticks (~0.5s): 6.7 FPS (150 ms)
// - Static pixels for >= 20 ticks (~2.2s): 4 FPS (250 ms)
constexpr auto kActiveCaptureInterval = std::chrono::milliseconds(50);
constexpr auto kAmbientWallpaperInterval = std::chrono::milliseconds(80);
constexpr auto kSlowStaticInterval = std::chrono::milliseconds(150);
constexpr auto kDeepIdleInterval = std::chrono::milliseconds(250);
constexpr auto kPausedSleepInterval = std::chrono::milliseconds(160);
constexpr uint64_t kActiveInteractionWindowMs = 5000;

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

}  // namespace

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
  return true;
}

void DesktopCapture::Stop() {
  shutting_down_.store(true, std::memory_order_release);
  running_.store(false, std::memory_order_release);
  if (bar_state_) {
    bar_state_->shutting_down.store(true, std::memory_order_release);
  }
  if (overlay_state_) {
    overlay_state_->notify_target_generation.store(0, std::memory_order_release);
    overlay_state_->notify_hwnd.store(nullptr, std::memory_order_release);
    overlay_state_->notify_msg.store(0, std::memory_order_release);
    overlay_state_->shutting_down.store(true, std::memory_order_release);
  }
  wake_cv_.notify_all();
  if (worker_thread_.joinable()) {
    worker_thread_.join();
  }

  {
    std::lock_guard<std::mutex> cap_lock(capture_mutex_);
    bar_dib_.Release();
    overlay_dib_.Release();
    for (auto& slot : bar_ring_) {
      slot.reset();
    }
    last_published_bar_frame_.reset();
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
  }
  unchanged_streak_.store(0, std::memory_order_release);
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

void DesktopCapture::SetEnabled(bool enabled) {
  enabled_.store(enabled, std::memory_order_release);
  if (enabled) {
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      geometry_dirty_ = true;
    }
    unchanged_streak_.store(0, std::memory_order_release);
    wake_cv_.notify_one();
  }
}

void DesktopCapture::SetPowerPaused(bool paused) {
  const bool prev = power_paused_.exchange(paused, std::memory_order_acq_rel);
  if (!paused && prev) {
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      geometry_dirty_ = true;
    }
    unchanged_streak_.store(0, std::memory_order_release);
    wake_cv_.notify_one();
  }
}

void DesktopCapture::NotifyActivity() {
  last_activity_ms_.store(GetTickCount64(), std::memory_order_release);
  if (unchanged_streak_.exchange(0, std::memory_order_acq_rel) >= 8) {
    wake_cv_.notify_one();
  }
}

void DesktopCapture::SetOverlayFrozen(bool frozen) {
  const bool prev =
      overlay_frozen_.exchange(frozen, std::memory_order_acq_rel);
  if (!frozen && prev &&
      !screenshot_frozen_.load(std::memory_order_acquire)) {
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      geometry_dirty_ = true;
    }
    unchanged_streak_.store(0, std::memory_order_release);
    wake_cv_.notify_one();
  }
}

void DesktopCapture::SetScreenshotFrozen(bool frozen) {
  const bool prev =
      screenshot_frozen_.exchange(frozen, std::memory_order_acq_rel);
  if (!frozen && prev && !overlay_frozen_.load(std::memory_order_acquire)) {
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      geometry_dirty_ = true;
    }
    unchanged_streak_.store(0, std::memory_order_release);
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

uint64_t DesktopCapture::CaptureOverlaySnapshotAndFreeze(
    int exclude_bottom_px,
    const RECT* overlay_client_rect) {
  if (shutting_down_.load(std::memory_order_acquire) ||
      !running_.load(std::memory_order_acquire) ||
      overlay_texture_id_ < 0 || !overlay_state_) {
    return 0;
  }

  // Freeze the background live bar loop while an overlay is open.
  overlay_frozen_.store(true, std::memory_order_release);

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
  // blur padding), staying strictly ABOVE the bottom taskbar capsule so BitBlt
  // never hits self_hwnd_'s bottom HRGN (zero WDA exclusion pass / flicker).
  const int safe_bottom_screen =
      std::max<int>(client_rect.top, client_rect.bottom - std::max(0, exclude_bottom_px));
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
  const LONG bottom_limit =
      std::min<LONG>(mon_rect.bottom,
                     std::max<LONG>(screen_cap.top, safe_bottom_screen));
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
      const LONG add_r = std::min<LONG>(extra_w, mon_rect.right - screen_cap.right);
      screen_cap.right += add_r;
      const LONG rem_w = extra_w - add_r;
      if (rem_w > 0) {
        screen_cap.left = std::max<LONG>(mon_rect.left, screen_cap.left - rem_w);
      }
    }
    if (target_h > cur_h) {
      const LONG extra_h = target_h - cur_h;
      const LONG add_t = std::min<LONG>(extra_h, screen_cap.top - mon_rect.top);
      screen_cap.top -= add_t;
      const LONG rem_h = extra_h - add_t;
      if (rem_h > 0) {
        screen_cap.bottom = std::min<LONG>(bottom_limit, screen_cap.bottom + rem_h);
      }
    }
  }

  const int width = screen_cap.right - screen_cap.left;
  const int height = screen_cap.bottom - screen_cap.top;
  if (width <= 0 || height <= 0 || width > 8192 || height > 4096) {
    return 0;
  }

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
  const uint64_t gen =
      next_overlay_generation_.fetch_add(1, std::memory_order_acq_rel) + 1;
  auto frame = std::make_shared<FrameBuffer>();
  frame->width = static_cast<size_t>(width);
  frame->height = static_cast<size_t>(height);
  frame->pixels.resize(pixel_count * 4u);
  SwizzleBgraToRgbaAndDiff(static_cast<const uint32_t*>(overlay_dib_.bits),
                           reinterpret_cast<uint32_t*>(frame->pixels.data()),
                           nullptr, pixel_count);
  frame->generation = gen;

  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    current_metrics_.overlay_texture_id = overlay_texture_id_;
    current_metrics_.overlay_origin_x = screen_cap.left - client_rect.left;
    current_metrics_.overlay_origin_y = screen_cap.top - client_rect.top;
    current_metrics_.overlay_width = width;
    current_metrics_.overlay_height = height;
  }

  {
    std::lock_guard<std::mutex> lock(overlay_state_->mutex);
    if (overlay_state_->alive &&
        !overlay_state_->shutting_down.load(std::memory_order_acquire)) {
      overlay_state_->latest_frame = std::move(frame);
    }
  }
  if (registrar_ && overlay_texture_id_ >= 0 &&
      !shutting_down_.load(std::memory_order_acquire)) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        registrar_, overlay_texture_id_);
  }
  return gen;
}

void DesktopCapture::PublishOverlayPlaceholder() {
  if (!overlay_state_) return;
  auto tiny = std::make_shared<FrameBuffer>();
  tiny->width = 1;
  tiny->height = 1;
  tiny->pixels.assign(4u, 0);
  tiny->generation =
      next_overlay_generation_.fetch_add(1, std::memory_order_acq_rel) + 1;
  {
    std::lock_guard<std::mutex> lock(overlay_state_->mutex);
    if (overlay_state_->alive &&
        !overlay_state_->shutting_down.load(std::memory_order_acquire)) {
      overlay_state_->latest_frame = std::move(tiny);
    }
  }
  if (registrar_ && overlay_texture_id_ >= 0 &&
      !shutting_down_.load(std::memory_order_acquire)) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
        registrar_, overlay_texture_id_);
  }
}

void DesktopCapture::ReleaseOverlaySnapshot() {
  {
    std::lock_guard<std::mutex> cap_lock(capture_mutex_);
    overlay_dib_.Release();
  }
  {
    std::lock_guard<std::mutex> lock(geom_mutex_);
    current_metrics_.overlay_origin_x = 0;
    current_metrics_.overlay_origin_y = 0;
    current_metrics_.overlay_width = 0;
    current_metrics_.overlay_height = 0;
  }
  if (!shutting_down_.load(std::memory_order_acquire)) {
    PublishOverlayPlaceholder();
  }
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

  geom.margin_left =
      std::max<int>(0, client_rect.left - geom.capture_rect.left);
  geom.margin_top = std::max<int>(0, bar_top_screen - geom.capture_rect.top);
  geom.margin_right =
      std::max<int>(0, geom.capture_rect.right - client_rect.right);
  geom.margin_bottom =
      std::max<int>(0, geom.capture_rect.bottom - client_rect.bottom);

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

bool DesktopCapture::CaptureBarBitBlt(const BarCaptureGeometry& geom,
                                      bool force_publish,
                                      bool* out_changed) {
  if (out_changed) *out_changed = false;
  const int width = geom.capture_rect.right - geom.capture_rect.left;
  const int height = geom.capture_rect.bottom - geom.capture_rect.top;
  if (width <= 0 || height <= 0 || width > 8192 || height > 4096) {
    return false;
  }

  std::lock_guard<std::mutex> cap_lock(capture_mutex_);
  if (overlay_frozen_.load(std::memory_order_acquire) ||
      screenshot_frozen_.load(std::memory_order_acquire) ||
      power_paused_.load(std::memory_order_acquire) ||
      shutting_down_.load(std::memory_order_acquire)) {
    return true;
  }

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

void DesktopCapture::WorkerLoop() {
  bool trimmed_for_pause = false;
  while (running_.load(std::memory_order_acquire) &&
         !shutting_down_.load(std::memory_order_acquire)) {
    const auto frame_start = std::chrono::steady_clock::now();

    const bool fully_paused =
        !enabled_.load(std::memory_order_acquire) ||
        power_paused_.load(std::memory_order_acquire);
    if (fully_paused ||
        overlay_frozen_.load(std::memory_order_acquire) ||
        screenshot_frozen_.load(std::memory_order_acquire)) {
      // Release GDI DIB & spare ring buffers while hidden in fullscreen games
      // or during lock/screen-off so background footprint stays minimal.
      if (fully_paused && !trimmed_for_pause) {
        std::lock_guard<std::mutex> cap_lock(capture_mutex_);
        bar_dib_.Release();
        overlay_dib_.Release();
        for (auto& slot : bar_ring_) {
          if (slot && slot.use_count() == 1 &&
              slot != last_published_bar_frame_) {
            slot.reset();
          }
        }
        trimmed_for_pause = true;
      }
      std::unique_lock<std::mutex> lock(geom_mutex_);
      wake_cv_.wait_for(lock, kPausedSleepInterval, [this]() {
        return !running_.load(std::memory_order_acquire) ||
               shutting_down_.load(std::memory_order_acquire) ||
               (enabled_.load(std::memory_order_acquire) &&
                !power_paused_.load(std::memory_order_acquire) &&
                !overlay_frozen_.load(std::memory_order_acquire) &&
                !screenshot_frozen_.load(std::memory_order_acquire));
      });
      continue;
    }
    trimmed_for_pause = false;

    RECT client_rect{};
    bool force_publish = false;
    {
      std::lock_guard<std::mutex> lock(geom_mutex_);
      client_rect = target_client_rect_;
      force_publish = geometry_dirty_;
      geometry_dirty_ = false;
    }

    bool changed = false;
    if (client_rect.right > client_rect.left &&
        client_rect.bottom > client_rect.top) {
      const int bar_h = bar_height_px_.load(std::memory_order_acquire);
      BarCaptureGeometry geom = ComputeBarGeometry(client_rect, bar_h);
      CaptureBarBitBlt(geom, force_publish, &changed);
    }

    int streak = 0;
    if (changed || force_publish) {
      unchanged_streak_.store(0, std::memory_order_release);
    } else {
      streak = unchanged_streak_.fetch_add(1, std::memory_order_acq_rel) + 1;
    }

    auto target_interval = kActiveCaptureInterval;
    if (streak >= 20) {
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

    const auto elapsed = std::chrono::steady_clock::now() - frame_start;
    const auto remaining =
        elapsed < target_interval
            ? std::chrono::duration_cast<std::chrono::milliseconds>(
                  target_interval - elapsed)
            : std::chrono::milliseconds(1);

    std::unique_lock<std::mutex> lock(geom_mutex_);
    wake_cv_.wait_for(lock, remaining, [this]() {
      return !running_.load(std::memory_order_acquire) ||
             shutting_down_.load(std::memory_order_acquire) || geometry_dirty_;
    });
  }

  std::lock_guard<std::mutex> cap_lock(capture_mutex_);
  bar_dib_.Release();
  overlay_dib_.Release();
  for (auto& slot : bar_ring_) {
    slot.reset();
  }
  last_published_bar_frame_.reset();
}
