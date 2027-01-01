#include "panel_motion.h"

namespace {
constexpr UINT kReflow = WM_APP + 45;
constexpr UINT kPosition = SWP_NOZORDER | SWP_NOACTIVATE;

struct Metrics {
  RECT rect{};
  RECT client{};
  RECT work{};
  drawer::Layout layout{};
  int decoration_height;

  explicit Metrics(HWND window) {
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    GetWindowRect(window, &rect);
    GetClientRect(window, &client);
    const auto monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
    work = GetMonitorInfoW(monitor, &info) ? info.rcWork : rect;
    const UINT dpi = GetDpiForWindow(window);
    layout = {static_cast<int>(work.left), static_cast<int>(work.right),
              static_cast<int>(rect.right - rect.left - client.right),
              dpi ? static_cast<int>(dpi) : 96};
    decoration_height = rect.bottom - rect.top - client.bottom;
  }
};
}  // namespace

SIZE PanelMotion::Initialize(HWND window) {
  window_ = window;
  Reflow(true);
  RECT client{};
  GetClientRect(window_, &client);
  return {client.right, client.bottom};
}

void PanelMotion::Attach(HWND child) {
  child_ = child;
  FitChild();
}

void PanelMotion::FitChild() {
  if (!window_ || !child_ || IsIconic(window_)) return;
  RECT client{};
  GetClientRect(window_, &client);
  SetWindowPos(child_, nullptr, 0, 0, client.right, client.bottom, kPosition);
}

void PanelMotion::Reflow(bool initial) {
  if (!window_ || positioning_ || IsIconic(window_)) return;
  if (IsZoomed(window_)) {
    FitChild();
    return;
  }
  positioning_ = true;
  const Metrics m(window_);
  const auto& layout = m.layout;
  const int work_width = m.work.right - m.work.left;
  const int work_height = m.work.bottom - m.work.top;
  const int width = initial ? layout.Initial(layout.left).width()
                            : std::min(work_width, static_cast<int>(m.rect.right - m.rect.left));
  const int height = initial
      ? layout.Height(drawer::kDefaultHeight, work_height, m.decoration_height)
      : std::min(work_height, static_cast<int>(m.rect.bottom - m.rect.top));
  const int left = initial ? m.work.left + (work_width - width) / 2
                           : std::clamp(static_cast<int>(m.rect.left),
                                        static_cast<int>(m.work.left),
                                        static_cast<int>(m.work.right) - width);
  const int top = initial ? m.work.top + (work_height - height) / 2
                          : std::clamp(static_cast<int>(m.rect.top),
                                       static_cast<int>(m.work.top),
                                       static_cast<int>(m.work.bottom) - height);
  SetWindowPos(window_, nullptr, left, top, width, height, kPosition);
  positioning_ = false;
  FitChild();
}

void PanelMotion::Expand(bool open, bool immediate, bool trace, Reply reply) {
  FitChild();
  if (trace) {
    using Value = flutter::EncodableValue;
    reply->Success(Value(flutter::EncodableMap{
        {Value("motionMs"), Value(0.0)},
        {Value("maxGapMs"), Value(0.0)},
        {Value("ticks"), Value(0)}}));
  } else {
    reply->Success();
  }
}

void PanelMotion::Settle() { FitChild(); }

bool PanelMotion::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  if (!window_) return false;
  if (message == kReflow) {
    Reflow(false);
    return true;
  }
  if (message == WM_GETMINMAXINFO) {
    const Metrics m(window_);
    auto* sizes = reinterpret_cast<MINMAXINFO*>(lparam);
    sizes->ptMinTrackSize.x = m.layout.MinimumWidth();
    sizes->ptMinTrackSize.y = m.layout.Height(
        drawer::kMinimumHeight, m.work.bottom - m.work.top, m.decoration_height);
    return true;
  }
  if (message == WM_SIZE && wparam != SIZE_MINIMIZED) {
    FitChild();
  } else if (message == WM_EXITSIZEMOVE) {
    Reflow(false);
  } else if (message == WM_DPICHANGED || message == WM_DISPLAYCHANGE ||
             (message == WM_SETTINGCHANGE && wparam == SPI_SETWORKAREA)) {
    // Let the standard DPI handler apply its suggested rectangle first.
    PostMessageW(window_, kReflow, 0, 0);
  }
  return false;
}

void PanelMotion::Shutdown() {
  child_ = nullptr;
  window_ = nullptr;
}
