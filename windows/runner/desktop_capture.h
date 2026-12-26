#ifndef RUNNER_DESKTOP_CAPTURE_H_
#define RUNNER_DESKTOP_CAPTURE_H_

#include <flutter_texture_registrar.h>
#include <magnification.h>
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

// Dual-texture DWM desktop capture engine with two backends:
// 1. Primary backend: Windows Magnification API (MagSetWindowFilterList +
//    MagSetImageScalingCallback) loaded dynamically from Magnification.dll.
//    Excludes only the taskbar + tooltip HWNDs inside DWM composition while
//    keeping those windows WDA_NONE so external screenshot/recording tools can
//    capture the taskbar at any time without freezing live refraction.
// 2. Fallback backend: GDI BitBlt (used automatically if Magnification.dll is
//    unavailable or stops producing frames, paired with WDA_EXCLUDEFROMCAPTURE).
//
// Texture layout:
// - Compact live bottom-bar texture (bar height + refraction margin, ~1 MB)
//   updated via a zero-allocation 3-slot ring buffer, single-pass BGRA->RGBA
//   swizzle+diff, and adaptive frame pacing (20 -> 12.5 -> 6.7 -> 4 FPS; 0 FPS
//   when locked/off/fullscreen).
// - On-demand tightly-cropped overlay texture allocated solely for the active
//   popup's bounding rect and released back to 1x1 on close. In Magnification
//   mode (with dedicated overlay_mag_), BOTH the bottom bar and the active
//   popup/preview overlay refresh continuously via interleaved adaptive pacing
//   with zero-allocation 3-slot ring buffers and pixel-diff upload skipping.
class DesktopCapture {
 public:
  DesktopCapture() = default;
  ~DesktopCapture();

  DesktopCapture(const DesktopCapture&) = delete;
  DesktopCapture& operator=(const DesktopCapture&) = delete;

  // Initializes both Flutter external textures and starts the capture thread.
  // Waits briefly for the worker thread to probe the Magnification backend so
  // IsUsingMagnification() is accurate immediately after Start() returns.
  bool Start(FlutterDesktopTextureRegistrarRef registrar,
             HWND target_hwnd,
             int margin_px = 24);

  // Stops the worker thread and unregisters both Flutter textures.
  void Stop();

  // Returns true if the Magnification per-window exclusion backend is active.
  bool IsUsingMagnification() const {
    return using_magnification_.load(std::memory_order_acquire);
  }

  // Configures a one-shot Win32 PostMessage notification if the Magnification
  // backend degrades to GDI at runtime so the owner can re-enable
  // WDA_EXCLUDEFROMCAPTURE to prevent glass mirror echo.
  void SetBackendFallbackNotify(HWND hwnd, UINT msg);

  // Signals that the UI thread has applied WDA_EXCLUDEFROMCAPTURE after a
  // runtime Magnification -> GDI fallback, ending the transition grace guard.
  void NotifyGdiAffinityApplied();

  // Updates the list of top-level HWNDs excluded by the Magnification backend
  // (e.g. main taskbar window + native tooltip window). Safe to call from the
  // UI thread; waits briefly for the worker thread to apply the updated list.
  void SetExcludedWindows(const std::vector<HWND>& hwnds);

  // Notifies DesktopCapture that target_hwnd_ has just become visible (initial
  // reveal or resume from fullscreen auto-hide) so Magnification can re-apply
  // its filter list on the now-visible HWND and verify zero self-capture echo.
  void NotifyTargetWindowShown();

  // Marks that Flutter has actually rendered its first visible frame
  // (notifyFirstFrameReady from Dart), unlocking the Mag-vs-BitBlt exclusion
  // self-check so cold-boot transparent frames never trigger false fallback.
  void NotifyFirstFrameRendered();

  // Requests the worker thread to re-initialize the Magnification backend in
  // place if it previously degraded to GDI.
  void RequestRetryMagnification();

  // Updates the target physical screen rectangle (client area of target_hwnd).
  void UpdateCaptureRect(const RECT& client_screen_rect);

  // Sets the bottom taskbar capsule physical height so live capture allocates
  // and uploads ONLY the compact bottom strip.
  void SetBarHeightPx(int bar_height_px);

  // Records the currently visible taskbar bar rect in target_hwnd client
  // physical pixels so Magnification exclusion verification always probes
  // inside the visible glass/icons (whether floating or docked).
  void SetVisibleBarRectInClient(const RECT& bar_client_rect_px);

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

  // Enables a brief ~30 FPS capture burst with immediate worker wake during
  // floating <-> docked morph animations so pre-maximize overlapped window
  // pixels clear out immediately without lingering ghost frames.
  void SetMorphBurstActive(bool active);

  // Takes ONE tightly-cropped synchronous initial frame for the active overlay
  // into |overlay_texture_id_|. In Magnification mode with a dedicated
  // overlay Magnifier channel, both the bottom bar and the active overlay
  // continue refreshing live on interleaved adaptive schedules (with a brief
  // open-spring grace window on the overlay channel). In legacy GDI fallback
  // mode, freezes the background bar loop and keeps the overlay static.
  // Returns the monotonic generation ID of the published overlay frame.
  uint64_t CaptureOverlaySnapshotAndFreeze(
      int exclude_bottom_px,
      const RECT* overlay_client_rect);

  // Returns true if the currently published overlay snapshot texture already
  // covers |overlay_client_rect| (including edge blur padding, clamped to the
  // monitor and above-bar bounds) so horizontal preview hot-switches can reuse
  // the existing GPU texture with zero capture stall or texture reallocation.
  bool OverlaySnapshotCovers(int exclude_bottom_px,
                             const RECT& overlay_client_rect) const;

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

  // Legacy GDI screenshot-friendly mode (only needed when Magnification is
  // unavailable): captures one clean bar frame while WDA_EXCLUDEFROMCAPTURE is
  // active and keeps live capture frozen.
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

  struct MagApi {
    using MagInitFn = BOOL(WINAPI*)();
    using MagUninitFn = BOOL(WINAPI*)();
    using MagSetWindowSourceFn = BOOL(WINAPI*)(HWND, RECT);
    using MagSetWindowFilterListFn = BOOL(WINAPI*)(HWND, DWORD, int, HWND*);
    using MagSetImageScalingCallbackFn =
        BOOL(WINAPI*)(HWND, MagImageScalingCallback);

    HMODULE module = nullptr;
    MagInitFn init = nullptr;
    MagUninitFn uninit = nullptr;
    MagSetWindowSourceFn set_window_source = nullptr;
    MagSetWindowFilterListFn set_window_filter_list = nullptr;
    MagSetImageScalingCallbackFn set_image_scaling_callback = nullptr;

    bool Load();
    void Unload();
  };

  struct MagChannel {
    HWND host_hwnd = nullptr;
    HWND mag_hwnd = nullptr;
    bool host_visible = false;
    bool has_captured_once = false;
    int host_x = 0;
    int host_y = 0;
    int host_w = 0;
    int host_h = 0;
  };

  struct MagCaptureSink {
    uint32_t* dst = nullptr;
    const uint32_t* prev = nullptr;
    int expected_width = 0;
    int expected_height = 0;
    bool callback_received = false;
    bool format_valid = false;
    bool changed = false;
  };

  struct OverlayCaptureRequest {
    RECT screen_cap{};
    RECT monitor_rect{};
    RECT client_rect{};
    uint64_t epoch = 0;
    bool pending = false;
    bool completed = false;
    uint64_t result_generation = 0;
  };

  struct OverlayLiveState {
    bool active = false;
    uint64_t epoch = 0;
    RECT screen_cap{};
    RECT monitor_rect{};
    RECT client_rect{};
    uint64_t live_after_ms = 0;
  };

  static const FlutterDesktopPixelBuffer* CopyPixelBufferCallback(
      size_t width,
      size_t height,
      void* user_data);
  static void ReleasePixelBufferCallback(void* context);
  static void UnregisterTextureCallback(void* user_data);
  static BOOL CALLBACK MagImageScalingThunk(HWND hwnd,
                                            void* srcdata,
                                            MAGIMAGEHEADER srcheader,
                                            void* destdata,
                                            MAGIMAGEHEADER destheader,
                                            RECT unclipped,
                                            RECT clipped,
                                            HRGN dirty);

  void WorkerLoop();
  void PumpWorkerMessages();
  bool InitMagnificationOnWorker();
  void ShutdownMagnificationOnWorker();
  bool CreateMagHostOnWorker(MagChannel& channel,
                             const RECT& monitor_rect,
                             int width,
                             int height);
  void DestroyMagChannelOnWorker(MagChannel& channel);
  bool RecreateMagControlOnWorker(MagChannel& channel, int width, int height);
  bool ApplyMagFilterToChannelOnWorker(MagChannel& channel,
                                       const std::vector<HWND>& hwnds,
                                       bool force_recreate_control,
                                       DWORD* out_err);
  bool ApplyMagFilterListOnWorker(bool force_recreate_control,
                                  bool include_target_children);
  bool EnsureMagChannelPlacementOnWorker(MagChannel& channel,
                                         const RECT& monitor_rect,
                                         int width,
                                         int height,
                                         bool* out_resized);
  bool VerifyMagExclusionOnWorker(const BarCaptureGeometry& geom,
                                  const uint32_t* mag_rgba);
  bool CaptureRectViaMagOnWorker(MagChannel& channel,
                                 const RECT& monitor_rect,
                                 const RECT& screen_rect,
                                 uint32_t* dst_rgba,
                                 const uint32_t* prev_rgba,
                                 bool* out_changed);
  void HandleMagFailureOnWorker();
  void HandleOverlayMagFailureOnWorker();
  void DegradeToGdiOnWorker();
  bool CaptureBarOnWorker(const BarCaptureGeometry& geom,
                          bool force_publish,
                          bool* out_changed);
  bool CaptureOverlayLiveOnWorker(const OverlayLiveState& live,
                                  bool* out_changed);
  bool CaptureBarBitBltLocked(const BarCaptureGeometry& geom,
                              bool force_publish,
                              bool* out_changed);
  uint64_t PublishOverlayViaGdi(const RECT& screen_cap,
                                const RECT& client_rect,
                                uint64_t expected_epoch);
  void ProcessOverlayRequestOnWorker(OverlayCaptureRequest& req);
  void ReleaseOverlayBuffersOnWorker();

  BarCaptureGeometry ComputeBarGeometry(const RECT& client_rect,
                                        int bar_height_px) const;
  std::shared_ptr<FrameBuffer> AcquireBarFrameBuffer(size_t byte_count);
  std::shared_ptr<FrameBuffer> AcquireOverlayFrameBuffer(size_t byte_count);
  void PublishOverlayPlaceholderLocked();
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
  std::condition_variable overlay_req_cv_;
  std::condition_variable filter_applied_cv_;
  RECT target_client_rect_{};
  RECT visible_bar_client_rect_px_{};
  bool has_visible_bar_client_rect_ = false;
  BackdropCaptureMetrics current_metrics_{};
  bool geometry_dirty_ = true;

  std::vector<HWND> excluded_hwnds_;
  uint64_t filter_requested_epoch_ = 0;
  uint64_t filter_applied_epoch_ = 0;
  uint64_t overlay_session_epoch_ = 0;
  OverlayCaptureRequest overlay_req_{};
  OverlayLiveState overlay_live_{};
  bool overlay_live_dirty_ = false;

  std::mutex init_mutex_;
  std::condition_variable init_cv_;
  bool worker_initialized_ = false;

  std::atomic<bool> using_magnification_{false};
  std::atomic<bool> first_frame_rendered_{false};
  std::atomic<bool> retry_mag_requested_{false};
  std::atomic<uint64_t> target_shown_since_ms_{0};
  std::atomic<HWND> fallback_notify_hwnd_{nullptr};
  std::atomic<UINT> fallback_notify_msg_{0};

  std::atomic<bool> running_{false};
  std::atomic<bool> shutting_down_{false};
  std::atomic<bool> enabled_{true};
  std::atomic<bool> power_paused_{false};
  std::atomic<bool> overlay_active_{false};
  std::atomic<bool> overlay_trim_requested_{false};
  std::atomic<bool> activity_wake_{false};
  std::atomic<bool> morph_burst_active_{false};
  std::atomic<bool> screenshot_frozen_{false};
  std::atomic<uint64_t> gdi_affinity_grace_until_ms_{0};
  std::atomic<int> bar_height_px_{96};
  std::atomic<int> unchanged_streak_{0};
  std::atomic<int> overlay_unchanged_streak_{0};
  std::atomic<uint64_t> last_activity_ms_{0};
  std::atomic<uint64_t> next_bar_generation_{0};
  std::atomic<uint64_t> next_overlay_generation_{0};
  std::thread worker_thread_;

  // Worker-thread-exclusive Magnification resources (never touched off-thread).
  // Separate bottom-bar and overlay channels avoid resizing the live bar
  // magnifier whenever a popup opens or closes.
  MagApi mag_api_{};
  bool mag_initialized_ = false;
  bool mag_include_children_ = false;
  bool mag_exclusion_verified_ = false;
  int mag_leak_suspect_count_ = 0;
  std::atomic<uint64_t> mag_verify_after_ms_{0};
  MagChannel bar_mag_{};
  MagChannel overlay_mag_{};
  int mag_consecutive_failures_ = 0;
  int overlay_mag_consecutive_failures_ = 0;
  MagCaptureSink* active_mag_sink_ = nullptr;

  // Protects GDI DIB & reusable ring buffers.
  std::mutex capture_mutex_;
  DibSurface bar_dib_;
  DibSurface overlay_dib_;
  std::array<std::shared_ptr<FrameBuffer>, kRingBufferCount> bar_ring_;
  std::shared_ptr<const FrameBuffer> last_published_bar_frame_;
  std::array<std::shared_ptr<FrameBuffer>, kRingBufferCount> overlay_ring_;
  std::shared_ptr<const FrameBuffer> last_published_overlay_frame_;
};

#endif  // RUNNER_DESKTOP_CAPTURE_H_
