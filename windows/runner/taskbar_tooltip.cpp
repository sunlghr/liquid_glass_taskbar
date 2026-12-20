#include "taskbar_tooltip.h"

#include <objidl.h>

#include <algorithm>
#include <cmath>

namespace Gdiplus {
using std::max;
using std::min;
}  // namespace Gdiplus

#include <gdiplus.h>

#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

namespace {

constexpr wchar_t kTooltipWindowClass[] = L"LIQUID_GLASS_TASKBAR_TOOLTIP";

void AddRoundedRectPath(Gdiplus::GraphicsPath* path,
                        const Gdiplus::RectF& rect,
                        Gdiplus::REAL radius) {
  const Gdiplus::REAL d =
      std::min(radius * 2.0f, std::min(rect.Width, rect.Height));
  if (d <= 0.5f) {
    path->AddRectangle(rect);
    return;
  }
  path->AddArc(rect.X, rect.Y, d, d, 180.0f, 90.0f);
  path->AddArc(rect.X + rect.Width - d, rect.Y, d, d, 270.0f, 90.0f);
  path->AddArc(rect.X + rect.Width - d, rect.Y + rect.Height - d, d, d, 0.0f,
               90.0f);
  path->AddArc(rect.X, rect.Y + rect.Height - d, d, d, 90.0f, 90.0f);
  path->CloseFigure();
}

}  // namespace

TaskbarTooltip::~TaskbarTooltip() {
  Shutdown();
}

LRESULT CALLBACK TaskbarTooltip::WndProc(HWND hwnd,
                                         UINT msg,
                                         WPARAM wparam,
                                         LPARAM lparam) {
  if (msg == WM_MOUSEACTIVATE) {
    return MA_NOACTIVATE;
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}

bool TaskbarTooltip::Initialize() {
  if (hwnd_) {
    return true;
  }

  Gdiplus::GdiplusStartupInput startup_input;
  if (Gdiplus::GdiplusStartup(&gdiplus_token_, &startup_input, nullptr) !=
      Gdiplus::Ok) {
    gdiplus_token_ = 0;
    return false;
  }

  HINSTANCE hinst = GetModuleHandleW(nullptr);
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = &TaskbarTooltip::WndProc;
  wc.hInstance = hinst;
  wc.lpszClassName = kTooltipWindowClass;
  if (RegisterClassExW(&wc) != 0) {
    class_registered_ = true;
  }

  hwnd_ = CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE |
          WS_EX_TRANSPARENT | WS_EX_LAYERED,
      kTooltipWindowClass, L"", WS_POPUP, 0, 0, 1, 1, nullptr, nullptr, hinst,
      nullptr);
  if (!hwnd_) {
    Shutdown();
    return false;
  }

  // Keep WDA_NONE by default so external screenshot tools can capture the
  // tooltip pill when excluded via DesktopCapture's Magnification filter list.
  SetWindowDisplayAffinity(hwnd_, WDA_NONE);
  return true;
}

void TaskbarTooltip::SetExcludeFromCapture(bool exclude) {
  if (!hwnd_) {
    return;
  }
  SetWindowDisplayAffinity(hwnd_,
                           exclude ? WDA_EXCLUDEFROMCAPTURE : WDA_NONE);
}

void TaskbarTooltip::Shutdown() {
  if (hwnd_) {
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
  if (class_registered_) {
    UnregisterClassW(kTooltipWindowClass, GetModuleHandleW(nullptr));
    class_registered_ = false;
  }
  if (gdiplus_token_ != 0) {
    Gdiplus::GdiplusShutdown(gdiplus_token_);
    gdiplus_token_ = 0;
  }
}

void TaskbarTooltip::Hide() {
  if (hwnd_ && IsWindowVisible(hwnd_)) {
    ShowWindow(hwnd_, SW_HIDE);
  }
}

void TaskbarTooltip::Show(const std::wstring& text,
                          int anchor_screen_x,
                          int bar_top_screen_y,
                          double dpr,
                          bool is_dark) {
  if (!hwnd_ || text.empty()) {
    Hide();
    return;
  }

  const double scale = std::clamp(dpr, 1.0, 4.0);
  HDC screen_dc = GetDC(nullptr);
  if (!screen_dc) {
    return;
  }

  HDC mem_dc = CreateCompatibleDC(screen_dc);
  if (!mem_dc) {
    ReleaseDC(nullptr, screen_dc);
    return;
  }

  Gdiplus::FontFamily font_family(L"Microsoft YaHei UI");
  const Gdiplus::FontFamily* active_family =
      font_family.GetLastStatus() == Gdiplus::Ok
          ? &font_family
          : Gdiplus::FontFamily::GenericSansSerif();
  const Gdiplus::REAL font_px = static_cast<Gdiplus::REAL>(12.0 * scale);
  Gdiplus::Font font(active_family, font_px, Gdiplus::FontStyleRegular,
                     Gdiplus::UnitPixel);

  Gdiplus::StringFormat format;
  const bool multi_line =
      (text.find(L'\n') != std::wstring::npos) || (text.size() > 36);
  if (!multi_line) {
    format.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
    format.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
    format.SetAlignment(Gdiplus::StringAlignmentCenter);
  } else {
    format.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
    format.SetAlignment(Gdiplus::StringAlignmentNear);
  }
  format.SetLineAlignment(Gdiplus::StringAlignmentCenter);

  const Gdiplus::REAL max_text_w = static_cast<Gdiplus::REAL>(340.0 * scale);
  const Gdiplus::REAL max_text_h =
      static_cast<Gdiplus::REAL>((multi_line ? 130.0 : 40.0) * scale);
  Gdiplus::RectF layout_rect(0.0f, 0.0f, max_text_w, max_text_h);
  Gdiplus::RectF measured{};
  {
    Gdiplus::Graphics measure_g(mem_dc);
    measure_g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
    measure_g.MeasureString(text.c_str(), static_cast<INT>(text.size()), &font,
                            layout_rect, &format, &measured);
  }

  const int pad_x = static_cast<int>(std::ceil(11.0 * scale));
  const int pad_y = static_cast<int>(std::ceil(6.0 * scale));
  const int tip_w = std::min(
      static_cast<int>(std::ceil(366.0 * scale)),
      std::max(static_cast<int>(std::ceil(40.0 * scale)),
               static_cast<int>(std::ceil(measured.Width)) + pad_x * 2 + 4));
  const int tip_h = std::min(
      static_cast<int>(std::ceil(146.0 * scale)),
      std::max(static_cast<int>(std::ceil(28.0 * scale)),
               static_cast<int>(std::ceil(measured.Height)) + pad_y * 2 + 2));

  BITMAPINFO bmi{};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = tip_w;
  bmi.bmiHeader.biHeight = -tip_h;  // top-down
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;

  void* dib_bits = nullptr;
  HBITMAP dib = CreateDIBSection(screen_dc, &bmi, DIB_RGB_COLORS, &dib_bits,
                                 nullptr, 0);
  if (!dib || !dib_bits) {
    if (dib) DeleteObject(dib);
    DeleteDC(mem_dc);
    ReleaseDC(nullptr, screen_dc);
    return;
  }

  std::fill_n(static_cast<uint8_t*>(dib_bits),
              static_cast<size_t>(tip_w) * static_cast<size_t>(tip_h) * 4u,
              uint8_t{0});

  {
    Gdiplus::Bitmap canvas_bmp(tip_w, tip_h, tip_w * 4, PixelFormat32bppPARGB,
                               static_cast<BYTE*>(dib_bits));
    Gdiplus::Graphics g(&canvas_bmp);
    g.SetSmoothingMode(Gdiplus::SmoothingModeHighQuality);
    g.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHighQuality);
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);

    const Gdiplus::RectF pill_rect(
        1.0f, 1.0f, static_cast<Gdiplus::REAL>(tip_w - 2),
        static_cast<Gdiplus::REAL>(tip_h - 2));
    const Gdiplus::REAL radius = static_cast<Gdiplus::REAL>(9.0 * scale);
    Gdiplus::GraphicsPath pill_path;
    AddRoundedRectPath(&pill_path, pill_rect, radius);

    const Gdiplus::Color fill_color =
        is_dark ? Gdiplus::Color(238, 28, 31, 38)
                : Gdiplus::Color(246, 249, 250, 254);
    const Gdiplus::Color border_color =
        is_dark ? Gdiplus::Color(70, 255, 255, 255)
                : Gdiplus::Color(48, 15, 23, 42);
    const Gdiplus::Color text_color =
        is_dark ? Gdiplus::Color(248, 244, 247, 252)
                : Gdiplus::Color(250, 24, 28, 36);

    Gdiplus::SolidBrush fill_brush(fill_color);
    Gdiplus::Pen border_pen(border_color,
                            static_cast<Gdiplus::REAL>(std::max(1.0, scale)));
    g.FillPath(&fill_brush, &pill_path);
    g.DrawPath(&border_pen, &pill_path);

    const Gdiplus::RectF text_rect(
        static_cast<Gdiplus::REAL>(pad_x),
        static_cast<Gdiplus::REAL>(pad_y - 0.5 * scale),
        static_cast<Gdiplus::REAL>(tip_w - pad_x * 2),
        static_cast<Gdiplus::REAL>(tip_h - pad_y * 2));
    Gdiplus::SolidBrush text_brush(text_color);
    g.DrawString(text.c_str(), static_cast<INT>(text.size()), &font, text_rect,
                 &format, &text_brush);
  }

  HGDIOBJ prev_bmp = SelectObject(mem_dc, dib);

  HMONITOR monitor = MonitorFromPoint(
      POINT{anchor_screen_x, bar_top_screen_y}, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  GetMonitorInfoW(monitor, &mi);

  const int edge_margin = static_cast<int>(std::ceil(8.0 * scale));
  const int gap_px = static_cast<int>(std::ceil(10.0 * scale));
  int x = anchor_screen_x - tip_w / 2;
  int min_x = static_cast<int>(mi.rcMonitor.left) + edge_margin;
  int max_x = static_cast<int>(mi.rcMonitor.right) - tip_w - edge_margin;
  if (max_x < min_x) max_x = min_x;
  x = std::clamp(x, min_x, max_x);

  int y = bar_top_screen_y - tip_h - gap_px;
  int min_y = static_cast<int>(mi.rcMonitor.top) + edge_margin;
  if (y < min_y) y = min_y;

  POINT pt_dst{x, y};
  SIZE sz{tip_w, tip_h};
  POINT pt_src{0, 0};
  BLENDFUNCTION bf{};
  bf.BlendOp = AC_SRC_OVER;
  bf.BlendFlags = 0;
  bf.SourceConstantAlpha = 255;
  bf.AlphaFormat = AC_SRC_ALPHA;

  UpdateLayeredWindow(hwnd_, screen_dc, &pt_dst, &sz, mem_dc, &pt_src, 0, &bf,
                      ULW_ALPHA);
  SetWindowPos(hwnd_, HWND_TOPMOST, x, y, tip_w, tip_h,
               SWP_NOACTIVATE | SWP_SHOWWINDOW);

  SelectObject(mem_dc, prev_bmp);
  DeleteObject(dib);
  DeleteDC(mem_dc);
  ReleaseDC(nullptr, screen_dc);
}
