#include "panel_motion.h"

#include <dxgi.h>
#include <wrl/client.h>
#include <atomic>
#include <utility>

namespace {
using Microsoft::WRL::ComPtr;
constexpr UINT kFrame = WM_APP + 44;
constexpr UINT kReflow = WM_APP + 45;
constexpr UINT kPosition = SWP_NOZORDER | SWP_NOACTIVATE;

struct Metrics {
  RECT rect{};
  RECT work{};
  HMONITOR monitor;
  drawer::Layout layout{};
  int decoration_height;

  explicit Metrics(HWND window) {
    monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    GetWindowRect(window, &rect);
    RECT client{};
    GetClientRect(window, &client);
    work = GetMonitorInfoW(monitor, &info) ? info.rcWork : rect;
    const UINT dpi = GetDpiForWindow(window);
    layout = {static_cast<int>(work.left), static_cast<int>(work.right),
              static_cast<int>(rect.right - rect.left - client.right),
              dpi ? static_cast<int>(dpi) : 96};
    decoration_height = rect.bottom - rect.top - client.bottom;
  }
};

ComPtr<IDXGIOutput> FindDisplay(HMONITOR monitor) {
  ComPtr<IDXGIFactory1> factory;
  if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(factory.GetAddressOf())))) return {};
  for (UINT i = 0;; ++i) {
    ComPtr<IDXGIAdapter1> adapter;
    if (FAILED(factory->EnumAdapters1(i, adapter.GetAddressOf()))) break;
    for (UINT j = 0;; ++j) {
      ComPtr<IDXGIOutput> output;
      if (FAILED(adapter->EnumOutputs(j, output.GetAddressOf()))) break;
      DXGI_OUTPUT_DESC desc{};
      if (SUCCEEDED(output->GetDesc(&desc)) && desc.Monitor == monitor) {
        return output;
      }
    }
  }
  return {};
}

bool AnimationsEnabled() {
  BOOL enabled = TRUE;
  return !SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &enabled, 0) ||
         enabled != FALSE;
}
}  // namespace

// Wait for the actual monitor on a worker. Only the window thread touches
// Flutter or moves HWNDs. Never queue more than one outstanding frame.
struct PanelMotion::Source {
  HWND window;
  HMONITOR monitor;
  UINT_PTR generation;
  std::atomic<bool> queued{false};
  std::atomic<bool> cancelled{false};
  bool synchronized = false;

  Source(HWND hwnd, HMONITOR screen, UINT_PTR id)
      : window(hwnd), monitor(screen), generation(id) {}

  static DWORD WINAPI Run(void* context) {
    std::unique_ptr<std::shared_ptr<Source>> owner(
        static_cast<std::shared_ptr<Source>*>(context));
    auto& source = **owner;
    auto display = FindDisplay(source.monitor);
    if (!display) return 0;
    int immediate = 0;
    while (!source.cancelled) {
      const auto before = Clock::now();
      if (FAILED(display->WaitForVBlank()) || source.cancelled) break;
      // Some virtual displays return success immediately. Avoid spinning.
      if (Clock::now() - before < std::chrono::milliseconds(1)) {
        if (++immediate >= 3) break;
      } else {
        immediate = 0;
      }
      if (!source.queued.exchange(true) &&
          !PostMessageW(source.window, kFrame, source.generation, 0)) break;
    }
    return 0;
  }
};

SIZE PanelMotion::Initialize(HWND window) {
  window_ = window;
  Reflow(true);
  RECT client{};
  GetClientRect(window_, &client);
  return {Metrics(window_).layout.Stage(), client.bottom};
}

void PanelMotion::Attach(HWND child) {
  child_ = child;
  Reflow(false);
}

void PanelMotion::Reflow(bool center) {
  if (!window_ || positioning_ || IsIconic(window_)) return;
  positioning_ = true;
  const Metrics m(window_);
  const auto& layout = m.layout;
  const int height = std::min(static_cast<int>(m.work.bottom - m.work.top),
                              layout.Pixels(584) + m.decoration_height);
  const int top = center ? m.work.top + (m.work.bottom - m.work.top - height) / 2
                         : std::clamp(m.rect.top, m.work.top, m.work.bottom - height);
  const int x = center ? layout.left + (layout.right - layout.left -
                              layout.Target(layout.left, false).width()) / 2 : m.rect.left;
  const auto target = layout.Target(x, open_);
  SetWindowPos(window_, nullptr, target.left, top, target.width(), height, kPosition);
  if (monitor_ != m.monitor || !open_ ||
      std::abs(layout.Target(anchor_, true).left - target.left) > 1) {
    anchor_ = target.left;
  }
  monitor_ = m.monitor;
  offset_ = target.offset;
  if (child_) {
    RECT client{};
    GetClientRect(window_, &client);
    SetWindowPos(child_, nullptr, offset_, 0, layout.Stage(), client.bottom, kPosition);
  }
  positioning_ = false;
  Complete();
}

void PanelMotion::Expand(bool open, bool immediate, bool trace, Reply reply) {
  const bool reversing = source_ && open != open_;
  if (source_ && open == open_ && !immediate) {
    // An editor change should wait for the existing motion without restarting it.
    auto previous = std::move(pending_);
    pending_ = std::move(reply);
    if (previous) previous->Success();
    return;
  }
  if (!source_ && open == open_) {
    reply->Success();
    return;
  }
  Stop();
  pending_ = std::move(reply);
  open_ = open;
  if (IsIconic(window_)) {
    minimized_ = true;
    Complete();
    return;
  }
  const Metrics m(window_);
  const auto& layout = m.layout;
  const drawer::Frame from{static_cast<int>(m.rect.left),
                           static_cast<int>(m.rect.right), offset_};
  // Preserve the pre-open anchor on a reversal. Respect a manual move while open.
  if (!reversing && (open || std::abs(layout.Target(anchor_, true).left - from.left) > 1)) {
    anchor_ = from.left;
  }
  const auto goal = layout.Target(anchor_, open);
  motion_.Begin(from, goal, layout.Pixels(397), open);
  if (immediate || !IsWindowVisible(window_) || !AnimationsEnabled() ||
      (from.left == goal.left && from.right == goal.right && from.offset == goal.offset)) {
    Apply(goal);
    Complete();
    return;
  }

  trace_ = trace;
  elapsed_ = max_gap_ = 0;
  ticks_ = 0;
  start_ = last_ = Clock::now();
  source_ = std::make_shared<Source>(window_, m.monitor, ++generation_);
  // The UI timer also completes transitions if the display sleeps or DXGI
  // is unavailable (for example in a remote desktop session).
  if (!SetTimer(window_, TimerId(), 16, nullptr)) {
    Settle();
    return;
  }
  auto* job = new std::shared_ptr<Source>(source_);
  if (!QueueUserWorkItem(Source::Run, job, WT_EXECUTEDEFAULT)) delete job;
}

void PanelMotion::Apply(drawer::Frame frame) {
  RECT rect{};
  GetWindowRect(window_, &rect);
  if (child_ && offset_ != frame.offset) {
    offset_ = frame.offset;
    SetWindowPos(child_, nullptr, offset_, 0, 0, 0, kPosition | SWP_NOSIZE);
  }
  if (rect.left != frame.left || rect.right != frame.right) {
    SetWindowPos(window_, nullptr, frame.left, rect.top, frame.width(),
                 rect.bottom - rect.top, kPosition);
  }
}

void PanelMotion::Tick(bool timer) {
  if (!source_) return;
  const auto now = Clock::now();
  const double delta = std::chrono::duration<double>(now - last_).count();
  if (timer && source_->synchronized && delta < 0.028) return;
  source_->synchronized = !timer;
  if (delta < 0.001) return;
  last_ = now;
  ++ticks_;
  max_gap_ = std::max(max_gap_, delta);
  // Bound jumps on a delayed tick, but finish after sleep or a modal pause.
  elapsed_ += std::min(delta, 1.0 / 48);
  if (elapsed_ >= motion_.duration || now - start_ > std::chrono::milliseconds(500)) {
    Settle();
  } else {
    Apply(motion_.At(elapsed_));
  }
}

void PanelMotion::Complete() {
  if (source_) {
    source_->cancelled = true;
    source_.reset();
    KillTimer(window_, TimerId());
  }
  auto reply = std::move(pending_);
  if (!reply) return;
  if (trace_) {
    trace_ = false;
    using Value = flutter::EncodableValue;
    const auto ms = std::chrono::duration<double, std::milli>(Clock::now() - start_);
    reply->Success(Value(flutter::EncodableMap{
        {Value("motionMs"), Value(ms.count())},
        {Value("maxGapMs"), Value(max_gap_ * 1000)},
        {Value("ticks"), Value(ticks_)}}));
  } else {
    reply->Success();
  }
}

void PanelMotion::Stop() {
  trace_ = false;
  Complete();
}

void PanelMotion::Settle() {
  if (!source_) return;
  if (!IsIconic(window_)) Apply(motion_.goal);
  Complete();
}

bool PanelMotion::HandleMessage(UINT message, WPARAM wparam) {
  if (!window_) return false;
  if (message == kFrame) {
    if (source_ && wparam == generation_) {
      source_->queued = false;
      Tick(false);
    }
    return true;
  }
  if (message == WM_TIMER && wparam == TimerId()) {
    Tick(true);
    return true;
  }
  if (message == kReflow) {
    Reflow(false);
    return true;
  }
  if (message == WM_ENTERSIZEMOVE || (message == WM_SHOWWINDOW && !wparam)) {
    Settle();
  } else if (message == WM_SIZE && wparam == SIZE_MINIMIZED) {
    minimized_ = true;
    Stop();
  } else if (message == WM_SIZE && minimized_ && wparam == SIZE_RESTORED) {
    minimized_ = false;
    PostMessageW(window_, kReflow, 0, 0);
  } else if (message == WM_EXITSIZEMOVE) {
    if (MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST) != monitor_) {
      PostMessageW(window_, kReflow, 0, 0);
    }
  } else if (message == WM_DPICHANGED || message == WM_DISPLAYCHANGE ||
             (message == WM_SETTINGCHANGE && wparam == SPI_SETWORKAREA)) {
    // Let the standard DPI handler apply its suggested rectangle first.
    PostMessageW(window_, kReflow, 0, 0);
  }
  return false;
}

void PanelMotion::Shutdown() {
  Stop();
  child_ = nullptr;
  window_ = nullptr;
}
