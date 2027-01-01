#pragma once

#include <algorithm>

namespace drawer {

constexpr int kDefaultWidth = 913;
// Match the Flutter area below the 28-point macOS title bar in a 612-point window.
constexpr int kDefaultHeight = 584;
constexpr int kMinimumWidth = 640;
constexpr int kMinimumHeight = 452;

struct Frame {
  int left;
  int right;
  int width() const { return right - left; }
};

// Coordinates are physical pixels, including the non-client frame.
struct Layout {
  int left;
  int right;
  int border;
  int dpi;

  int Pixels(int logical) const { return (logical * dpi + 48) / 96; }
  int Height(int logical, int work_height, int decoration) const {
    return std::max(1, std::min(work_height, Pixels(logical) + decoration));
  }
  int Available() const { return std::max(1, right - left - border); }
  int Stage() const { return std::min(Available(), Pixels(kDefaultWidth)); }
  int MinimumWidth() const {
    return std::min(right - left, Pixels(kMinimumWidth) + border);
  }
  Frame Initial(int anchor) const {
    const int width = std::min(right - left, Stage() + border);
    const int x = std::clamp(anchor, left, right - width);
    return {x, x + width};
  }
};

}  // namespace drawer
