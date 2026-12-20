#ifndef RUNNER_TASKBAR_TOOLTIP_H_
#define RUNNER_TASKBAR_TOOLTIP_H_

#include <windows.h>

#include <cstdint>
#include <string>

// Topmost, non-activating, click-through layered Win32 tooltip pill rendered via
// GDI+ into a premultiplied ARGB DIB so long window titles never clip against
// the taskbar capsule window bounds.
class TaskbarTooltip {
 public:
  TaskbarTooltip() = default;
  ~TaskbarTooltip();

  TaskbarTooltip(const TaskbarTooltip&) = delete;
  TaskbarTooltip& operator=(const TaskbarTooltip&) = delete;

  bool Initialize();
  void Shutdown();

  HWND GetHandle() const { return hwnd_; }
  void SetExcludeFromCapture(bool exclude);

  void Show(const std::wstring& text,
            int anchor_screen_x,
            int bar_top_screen_y,
            double dpr,
            bool is_dark);
  void Hide();

 private:
  static LRESULT CALLBACK WndProc(HWND hwnd,
                                  UINT msg,
                                  WPARAM wparam,
                                  LPARAM lparam);

  HWND hwnd_ = nullptr;
  ULONG_PTR gdiplus_token_ = 0;
  bool class_registered_ = false;
};

#endif  // RUNNER_TASKBAR_TOOLTIP_H_
