#pragma once

#include <algorithm>
#include <cmath>

namespace drawer {

// Coordinates are physical pixels, including the non-client frame. Interpolate
// both edges so an edge pinned to the monitor never moves by a rounding pixel.
struct Frame {
  int left;
  int right;
  int offset;
  int width() const { return right - left; }
};

struct Layout {
  int left;
  int right;
  int border;
  int dpi;

  int Pixels(int logical) const { return (logical * dpi + 48) / 96; }
  int Height(int logical, int work_height, int decoration) const {
    return std::min(work_height, Pixels(logical) + decoration);
  }
  int Available() const { return std::max(1, right - left - border); }
  int Stage() const {
    // At extremely high scaling keep Flutter's single-pane fallback usable.
    return Available() < Pixels(516) ? Available() : Pixels(913);
  }
  Frame Target(int anchor, bool open) const {
    const int client = std::min(Available(), open ? Stage() : Pixels(516));
    const int width = std::min(right - left, client + border);
    const int x = std::clamp(anchor, left, right - width);
    return {x, x + width, open ? client - Stage() : 0};
  }
};

struct Motion {
  Frame start{};
  Frame goal{};
  double duration = 0;

  void Begin(Frame from, Frame to, int panel_width, bool open) {
    start = from;
    goal = to;
    const int distance = std::max(std::abs(goal.width() - start.width()),
                                  std::abs(goal.offset - start.offset));
    duration = std::max(0.085, (open ? 0.255 : 0.205) *
                            std::sqrt(static_cast<double>(distance) / panel_width));
  }

  Frame At(double seconds) const {
    if (seconds >= duration) return goal;
    const double t = std::max(0.0, seconds) / duration;
    const double u = 1.0 - t;
    const double progress = 1.0 - u * u * u * (1.0 + 3.0 * t);
    const auto mix = [progress](int a, int b) {
      return a + static_cast<int>(std::lround((b - a) * progress));
    };
    return {mix(start.left, goal.left), mix(start.right, goal.right),
            mix(start.offset, goal.offset)};
  }
};

}  // namespace drawer
