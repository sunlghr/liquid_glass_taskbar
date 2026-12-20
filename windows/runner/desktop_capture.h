#ifndef RUNNER_DESKTOP_CAPTURE_H_
#define RUNNER_DESKTOP_CAPTURE_H_

#include <flutter_texture_registrar.h>
#include <windows.h>

#include <array>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

struct BackdropCaptureMetrics {
  // Compact live bottom-bar capture texture.
  int64_t texture_id = -1;
  int capture_width = 0;
  int capture_height = 0;
  int margin_left = 0;
  int margin_top = 0;
  int margin_right = 0;
  int margin_bottom = 0;

  // On-demand tightly-cropped overlay snapshot texture (0x0 / 1x1 when idle).
  int64_t overlay_texture_id = -1;
  int overlay_origin_x = 0;  // Physical offset relative to self_hwnd_ client (0,0)
  int overlay_origin_y = 0;
  int overlay_width = 0;
  int overlay_height = 0;
};

// Dual-texture DWM desktop capture engine:
// 1. Compact live bottom-bar texture (only bar height + refraction margin,
//    ~1 MB instead of ~10 MB) updated via a zero-allocation 3-slot ring buffer,
//    single-pass BGRA->RGBA swizzle+diff, and adaptive frame pacing
//    (20 FPS active -> 6.7 FPS -> 4 FPS static backoff; 0 FPS when locked/off).
// 2. On-demand tightly-cropped overlay snapshot texture allocated solely for
//    the active popup's bounding rect and released back to 1x1 on close.
class DesktopCapture {
 public:
  DesktopCapture() = default;
  ~DesktopCapture();

  DesktopCapture(const DesktopCapture&) = delete;
  DesktopCapture& operator=(const DesktopCapture&) = delete;

  // Initializes both Flutter external textures and starts the capture thread.
  bool Start(FlutterDesktopTextureRegistrarRef registrar,
             HWND target_hwnd,
             int margin_px = 24);

  // Stops the worker thread and unregisters both Flutter textures.
  void Stop();

  // Updates the target physical screen rectangle (client area of target_hwnd).
  void UpdateCaptureRect(const RECT& client_screen_rect);

  // Sets the bottom taskbar capsule physical height so live capture allocates
  // and uploads ONLY the compact bottom strip.
  void SetBarHeightPx(int bar_height_px);

  // Legacy alias kept for minimal caller churn.
  void SetActiveBottomHeight(int active_height_px) {
    SetBarHeightPx(active_height_px);
  }

  // Pauses or resumes frame capture without tearing down texture IDs.
  void SetEnabled(bool enabled);
  bool is_enabled() const { return enabled_.load(); }

  // Pauses live capture completely during workstation lock / monitor off.
  void SetPowerPaused(bool paused);

  // Resets adaptive static backoff immediately (e.g. on window focus/move).
  void NotifyActivity();

  // Takes ONE tightly-cropped synchronous GDI snapshot for the active overlay
  // into |overlay_texture_id_| (never touching the bottom taskbar capsule) and
  // freezes the background bar capture loop while the overlay is open.
  // Returns the monotonic generation ID of the published overlay frame.
  uint64_t CaptureOverlaySnapshotAndFreeze(
      int exclude_bottom_px,
      const RECT* overlay_client_rect);

  // Releases the on-demand overlay snapshot buffer and shrinks the GPU texture
  // back to 1x1 transparent once all overlays/popups have closed.
  void ReleaseOverlaySnapshot();

  // Generation IDs consumed by Flutter's raster thread.
  uint64_t GetConsumedGeneration() const;
  uint64_t GetOverlayConsumedGeneration() const;

  // Arms a one-shot Win32 PostMessage notification from the raster thread once
  // the overlay texture has consumed at least |target_generation|. Avoids
  // FlutterEngine::SetNextFrameCallback (which has an unlocked race in
  // flutter_windows.dll that can throw std::bad_function_call).
  void SetOverlayConsumeNotify(uint64_t target_generation,
                               HWND hwnd,
                               UINT msg);
  void ClearOverlayConsumeNotify();

  // Resumes (false) or pauses (true) live bar capture around open overlays.
  void SetOverlayFrozen(bool frozen);

  // Screenshot-friendly mode: captures one clean bar frame while
  // WDA_EXCLUDEFROMCAPTURE is still active and keeps live capture frozen.
  void CaptureFullSnapshotAndScreenshotFreeze();
  void SetScreenshotFrozen(bool frozen);

  int64_t texture_id() const { return texture_id_; }
  int64_t overlay_texture_id() const { return overlay_texture_id_; }
  BackdropCaptureMetrics GetMetrics() const;

 private:
  static constexpr size_t kPixelBufferPoolSize = 4;
  static constexpr size_t kRingBufferCount = 3;

  struct FrameBuffer {
    std::vector<uint8_t> pixels;
    size_t width = 0;
    size_t height = 0;
    uint64_t generation = 0;
  };

  struct SharedState;

  struct PixelBufferSlot {
    SharedState* owner = nullptr;
    size_t slot_index = 0;
    std::shared_ptr<SharedState> self_pin;
    std::shared_ptr<const FrameBuffer> keep_alive;
    FlutterDesktopPixelBuffer descriptor{};
    bool in_use = false;
  };

  struct SharedState {
    std::mutex mutex;
    std::shared_ptr<const FrameBuffer> latest_frame;
    std::array<PixelBufferSlot, kPixelBufferPoolSize> pool{};
    std::atomic<bool> shutting_down{false};
    std::atomic<uint64_t> consumed_generation{0};
    std::atomic<uint64_t> notify_target_generation{0};
    std::atomic<HWND> notify_hwnd{nullptr};
    std::atomic<UINT> notify_msg{0};
    bool alive = true;
  };

  struct DibSurface {
    HDC mem_dc = nullptr;
    HBITMAP bitmap = nullptr;
    HGDIOBJ old_bitmap = nullptr;
    void* bits = nullptr;
    int width = 0;
    int height = 0;

    bool Ensure(int w, int h);
    void Release();
  };

  struct BarCaptureGeometry {
    HMONITOR monitor = nullptr;
    RECT monitor_rect{};
    RECT capture_rect{};  // Physical screen coordinates of compact bottom strip.
    int margin_left = 0;
    int margin_top = 0;
    int margin_right = 0;
    int margin_bottom = 0;
  };

  static const FlutterDesktopPixelBuffer* CopyPixelBufferCallback(
      size_t width,
      size_t height,
      void* user_data);
  static void ReleasePixelBufferCallback(void* context);
  static void UnregisterTextureCallback(void* user_data);

  void WorkerLoop();
  BarCaptureGeometry ComputeBarGeometry(const RECT& client_rect,
                                        int bar_height_px) const;
  std::shared_ptr<FrameBuffer> AcquireBarFrameBuffer(size_t byte_count);
  bool CaptureBarBitBlt(const BarCaptureGeometry& geom,
                        bool force_publish,
                        bool* out_changed);
  void PublishOverlayPlaceholder();

  FlutterDesktopTextureRegistrarRef registrar_ = nullptr;
  HWND target_hwnd_ = nullptr;
  int margin_px_ = 24;

  // Compact live bottom-bar texture
  int64_t texture_id_ = -1;
  std::shared_ptr<SharedState> bar_state_;
  std::weak_ptr<SharedState>* bar_user_data_ = nullptr;

  // On-demand overlay snapshot texture
  int64_t overlay_texture_id_ = -1;
  std::shared_ptr<SharedState> overlay_state_;
  std::weak_ptr<SharedState>* overlay_user_data_ = nullptr;

  mutable std::mutex geom_mutex_;
  std::condition_variable wake_cv_;
  RECT target_client_rect_{};
  BackdropCaptureMetrics current_metrics_{};
  bool geometry_dirty_ = true;

  std::atomic<bool> running_{false};
  std::atomic<bool> shutting_down_{false};
  std::atomic<bool> enabled_{true};
  std::atomic<bool> power_paused_{false};
  std::atomic<bool> overlay_frozen_{false};
  std::atomic<bool> screenshot_frozen_{false};
  std::atomic<int> bar_height_px_{96};
  std::atomic<int> unchanged_streak_{0};
  std::atomic<uint64_t> last_activity_ms_{0};
  std::atomic<uint64_t> next_bar_generation_{0};
  std::atomic<uint64_t> next_overlay_generation_{0};
  std::thread worker_thread_;

  // Protects GDI DIB & reusable ring buffers.
  std::mutex capture_mutex_;
  DibSurface bar_dib_;
  DibSurface overlay_dib_;
  std::array<std::shared_ptr<FrameBuffer>, kRingBufferCount> bar_ring_;
  std::shared_ptr<const FrameBuffer> last_published_bar_frame_;
};

#endif  // RUNNER_DESKTOP_CAPTURE_H_
