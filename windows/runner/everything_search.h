#ifndef RUNNER_EVERYTHING_SEARCH_H_
#define RUNNER_EVERYTHING_SEARCH_H_

#include <flutter_texture_registrar.h>
#include <windows.h>

#include <array>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

struct EverythingSearchItem {
  std::wstring name;
  std::wstring parent_path;
  std::wstring full_path;
  bool is_folder = false;
  int64_t size_bytes = -1;       // -1 when unknown or folder
  int64_t modified_sec = 0;      // Unix epoch seconds (0 if unavailable)
  int icon_slot = -1;            // Slot inside SearchIconAtlas (8x8), or -1
};

struct EverythingSearchResult {
  int64_t request_id = 0;
  std::string query;
  bool everything_running = false;
  bool succeeded = false;
  uint32_t total_count = 0;
  std::vector<EverythingSearchItem> items;
};

// Native zero-DLL Everything IPC2 (WM_COPYDATA) background search engine with
// its own isolated 8x8 GPU external-texture icon atlas so full-disk search
// never blocks the UI thread or exhausts the main taskbar icon atlas.
class EverythingSearch {
 public:
  static constexpr int kAtlasCols = 8;
  static constexpr int kAtlasRows = 8;
  static constexpr int kAtlasMaxSlots = kAtlasCols * kAtlasRows;
  static constexpr int kIconCellSize = 64;
  static constexpr int kIconInnerSize = 60;
  static constexpr int kIconInnerPad = 2;
  static constexpr int kAtlasWidth = kAtlasCols * kIconCellSize;
  static constexpr int kAtlasHeight = kAtlasRows * kIconCellSize;

  using ResultCallback = std::function<void(EverythingSearchResult)>;

  EverythingSearch() = default;
  ~EverythingSearch();

  EverythingSearch(const EverythingSearch&) = delete;
  EverythingSearch& operator=(const EverythingSearch&) = delete;

  // Initializes the isolated 8x8 search icon atlas texture (optional when
  // |tex_registrar| is null, e.g. in standalone unit tests) and starts the
  // background IPC worker thread.
  bool Start(FlutterDesktopTextureRegistrarRef tex_registrar,
             ResultCallback on_result);
  void Stop();

  // Enqueues an asynchronous Everything query. If multiple queries arrive
  // while one is in flight, only the latest query is executed (coalescing).
  void RequestSearch(int64_t request_id,
                     const std::string& query_utf8,
                     const std::string& filter,
                     const std::string& sort_mode,
                     int max_results = 40);

  // Executes a single synchronous IPC2 query on the calling thread's temporary
  // message window (primarily for standalone diagnostics/tests).
  static EverythingSearchResult QuerySync(const std::wstring& query,
                                          const std::string& sort_mode,
                                          int max_results = 40);

  int64_t atlas_texture_id() const { return atlas_texture_id_; }

  static bool IsEverythingRunning();
  static std::wstring FindEverythingExePath();
  static bool LaunchEverythingBackground();
  static bool OpenInEverythingWindow(const std::wstring& query);
  static bool OpenResultPath(const std::wstring& full_path);
  static bool RevealResultInExplorer(const std::wstring& full_path);

 private:
  static constexpr size_t kAtlasPoolSize = 4;

  struct AtlasFrameBuffer {
    std::vector<uint8_t> pixels;
    size_t width = 0;
    size_t height = 0;
  };

  struct AtlasSharedState;

  struct AtlasSlot {
    AtlasSharedState* owner = nullptr;
    std::shared_ptr<AtlasSharedState> self_pin;
    std::shared_ptr<const AtlasFrameBuffer> keep_alive;
    FlutterDesktopPixelBuffer descriptor{};
    bool in_use = false;
  };

  struct AtlasSharedState {
    std::mutex mutex;
    std::shared_ptr<const AtlasFrameBuffer> latest_frame;
    std::array<AtlasSlot, kAtlasPoolSize> pool{};
    std::atomic<bool> shutting_down{false};
    bool alive = true;
  };

  struct PendingQuery {
    int64_t request_id = 0;
    std::string query_utf8;
    std::string filter;
    std::string sort_mode;
    int max_results = 40;
  };

  struct SlotCacheEntry {
    int slot = -1;
    uint64_t last_used = 0;
  };

  void WorkerLoop();
  bool InitAtlas(FlutterDesktopTextureRegistrarRef tex_registrar);
  void ShutdownAtlas();
  void PublishAtlasIfDirty();
  int EnsureIconSlot(const EverythingSearchItem& item,
                     void* wic_factory_ptr);
  int AllocateLruSlot(const std::wstring& key);
  void WriteAtlasCell(int slot_index, const std::vector<uint8_t>& cell_rgba);

  static const FlutterDesktopPixelBuffer* CopyAtlasCallback(size_t width,
                                                            size_t height,
                                                            void* user_data);
  static void ReleaseAtlasCallback(void* context);
  static void UnregisterAtlasCallback(void* user_data);

  FlutterDesktopTextureRegistrarRef tex_registrar_ = nullptr;
  int64_t atlas_texture_id_ = -1;
  std::shared_ptr<AtlasSharedState> atlas_state_;
  std::weak_ptr<AtlasSharedState>* atlas_user_data_ = nullptr;
  std::vector<uint8_t> atlas_pixels_;
  bool atlas_dirty_ = false;

  std::unordered_map<std::wstring, SlotCacheEntry> icon_key_to_slot_;
  std::array<std::wstring, kAtlasMaxSlots> slot_to_key_{};
  std::array<uint64_t, kAtlasMaxSlots> slot_last_used_{};
  uint64_t lru_clock_ = 0;

  ResultCallback on_result_;
  std::mutex mutex_;
  std::condition_variable cv_;
  bool stop_ = false;
  bool has_pending_ = false;
  PendingQuery pending_{};
  std::thread worker_thread_;
};

#endif  // RUNNER_EVERYTHING_SEARCH_H_
