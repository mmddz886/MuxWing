#include "compact_strip.h"
#include <algorithm>
#include <cstring>

// Flutter renders once per snapshot. Repositioning does not redraw the text.
namespace {
struct Strip {
  HWND view = nullptr;
  HWINEVENTHOOK location_hook = nullptr;
  DWORD pid = 0;
  POINT drag{};
  RECT area{};
  double x = -1, y = -1;
  int width = 0, height = 0, shown_width = 0, shown_height = 0;
  std::vector<uint8_t> pixels;
  void Hide() {
    if (view && IsWindowVisible(view)) ShowWindow(view, SW_HIDE);
  }
  void Paint(POINT point, SIZE size) {
    HDC screen = GetDC(nullptr);
    HDC dc = CreateCompatibleDC(screen);
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = size.cx;
    info.bmiHeader.biHeight = -size.cy;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void* bits = nullptr;
    HBITMAP bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (bitmap && bits) {
      auto old = SelectObject(dc, bitmap);
      auto out = static_cast<uint8_t*>(bits);
      for (int j = 0; j < size.cy; ++j) {
        for (int i = 0; i < size.cx; ++i) {
          auto at = (j * height * 2 / size.cy * width * 2 + i * width * 2 / size.cx) * 4;
          *out++ = pixels[at+2];
          *out++ = pixels[at+1];
          *out++ = pixels[at];
          *out++ = pixels[at+3];
        }
      }
      POINT zero{};
      BLENDFUNCTION blend{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
      if (UpdateLayeredWindow(view, screen, &point, &size, dc, &zero, 0, &blend, ULW_ALPHA)) {
        shown_width = size.cx;
        shown_height = size.cy;
      }
      SelectObject(dc, old);
    }
    if (bitmap) DeleteObject(bitmap);
    DeleteDC(dc);
    ReleaseDC(nullptr, screen);
  }
  void Follow() {
    HWND target = GetForegroundWindow();
    DWORD active = 0;
    GetWindowThreadProcessId(target, &active);
    if (!pid || active != pid || IsIconic(target) || GetWindow(target, GW_OWNER) ||
        !GetClientRect(target, &area)) { Hide(); return; }
    const int dpi = static_cast<int>(GetDpiForWindow(target));
    const auto scale = [dpi](int n) { return MulDiv(n, std::clamp(dpi, 96, 288), 96); };
    SIZE size{scale(width),scale(height)};
    if (area.right < size.cx + scale(28) || area.bottom < scale(240)) { Hide(); return; }
    MapWindowPoints(target, nullptr, reinterpret_cast<POINT*>(&area), 2);
    LONG dx = area.right - area.left - size.cx;
    LONG dy = area.bottom - area.top - size.cy;
    POINT pt{area.left + (x < 0 ? scale(14) : static_cast<LONG>(x * dx)),
             area.top + (y < 0 ? dy - scale(62) : static_cast<LONG>(y * dy))};
    if (shown_width != size.cx || shown_height != size.cy) Paint(pt,size);
    if (!shown_width) return;
    SetWindowPos(view, HWND_TOP, pt.x, pt.y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
  }
};
Strip strip;
// Only observe the selected client's window geometry. Out-of-context WinEvents
// run on the installing UI thread and need no code in the client process.
void CALLBACK LocationChanged(HWINEVENTHOOK hook, DWORD, HWND window,
                              LONG object, LONG child, DWORD, DWORD) {
  if (hook == strip.location_hook && object == OBJID_WINDOW && child == 0 &&
      window && window == GetForegroundWindow()) {
    strip.Follow();
  }
}
void StopFollowing() {
  if (strip.view) KillTimer(strip.view, 1);
  if (strip.location_hook) {
    UnhookWinEvent(strip.location_hook);
    strip.location_hook = nullptr;
  }
  strip.pid = 0;
  strip.Hide();
}
LRESULT CALLBACK Procedure(HWND window, UINT msg, WPARAM wp, LPARAM lp) {
  switch (msg) {
    case WM_MOUSEACTIVATE: return MA_NOACTIVATE;
    case WM_TIMER: strip.Follow(); return 0;
    case WM_DESTROY: StopFollowing(); strip.view = nullptr; return 0;
    case WM_LBUTTONDOWN:
      GetCursorPos(&strip.drag);
      ScreenToClient(window,&strip.drag);
      SetCapture(window);
      return 0;
    case WM_MOUSEMOVE:
      if (GetCapture() == window) {
        POINT p{};
        GetCursorPos(&p);
        const RECT& r = strip.area;
        const double dx = std::max(1L, r.right-r.left-strip.shown_width);
        const double dy = std::max(1L, r.bottom-r.top-strip.shown_height);
        strip.x = std::clamp((p.x-strip.drag.x-r.left)/dx, 0.0, 1.0);
        strip.y = std::clamp((p.y-strip.drag.y-r.top)/dy, 0.0, 1.0);
        strip.Follow();
      }
      return 0;
    case WM_LBUTTONUP: if (GetCapture()==window) ReleaseCapture(); return 0;
    case WM_RBUTTONUP: strip.x = strip.y = -1; strip.Follow(); return 0;
  }
  return DefWindowProcW(window,msg,wp,lp);
}
}  // namespace

void SetCompactStrip(DWORD pid, int width, const std::vector<uint8_t>& rgba) {
  if (!pid || width < 100 || width > 672 ||
      (rgba.size() != static_cast<size_t>(width*16*88) &&
       rgba.size() != static_cast<size_t>(width*16*58))) {
    StopFollowing();
    return;
  }
  if (!strip.view) {
    WNDCLASSW wc{};
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"SwitcherCompactStrip";
    wc.lpfnWndProc = Procedure;
    wc.hCursor = LoadCursorW(nullptr, IDC_SIZEALL);
    RegisterClassW(&wc);
    strip.view = CreateWindowExW(WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        wc.lpszClassName, L"", WS_POPUP, 0,0,0,0,nullptr,nullptr,wc.hInstance,nullptr);
    if (!strip.view) return;
  }
  if (strip.pid != pid) {
    StopFollowing();
    strip.pid = pid;
    strip.location_hook = SetWinEventHook(
        EVENT_OBJECT_LOCATIONCHANGE, EVENT_OBJECT_LOCATIONCHANGE, nullptr,
        LocationChanged, pid, 0, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
    // Keep a fallback for focus, minimize/restore, and unavailable event delivery.
    SetTimer(strip.view, 1, strip.location_hook ? 100 : 16, nullptr);
  }
  strip.width = width;
  strip.height = static_cast<int>(rgba.size()) / (width*16);
  strip.pixels = rgba;
  strip.shown_width = 0;
  strip.Follow();
}
