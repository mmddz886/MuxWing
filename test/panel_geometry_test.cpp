// Standalone, no Windows SDK needed. Compile with a C++17 compiler.
#include "../windows/runner/panel_geometry.h"

#include <cassert>
#include <iostream>

using drawer::Frame;
using drawer::Layout;
using drawer::Motion;

void Check(const Layout& layout, int hz, int anchor) {
  const auto closed = layout.Target(anchor, false);
  const auto opened = layout.Target(closed.left, true);
  Motion open;
  open.Begin(closed, opened, layout.Pixels(397), true);
  Frame last = closed;
  for (int tick = 0; tick <= hz; ++tick) {
    const auto now = open.At(static_cast<double>(tick) / hz);
    assert(now.left <= last.left && now.right >= last.right);
    assert(now.left >= layout.left && now.right <= layout.right);
    assert(now.offset <= last.offset);
    if (closed.right == layout.right) assert(now.right == layout.right);
    if (closed.left == opened.left) assert(now.left == closed.left);
    last = now;
  }
  assert(last.left == opened.left && last.right == opened.right);
  assert(last.offset == opened.offset);
  assert(opened.width() - layout.border - opened.offset == layout.Stage());
  Motion close;
  close.Begin(opened, closed, layout.Pixels(397), false);
  last = opened;
  for (int tick = 0; tick <= hz; ++tick) {
    const auto now = close.At(static_cast<double>(tick) / hz);
    assert(now.left >= last.left && now.right <= last.right);
    assert(now.offset >= last.offset);
    last = now;
  }
  assert(last.left == closed.left && last.right == closed.right && last.offset == 0);

  const auto partial = open.At(0.075);
  close.Begin(partial, closed, layout.Pixels(397), false);
  assert(close.At(0).left == partial.left && close.At(0).right == partial.right);
  assert(close.At(0).offset == partial.offset);
  assert(close.duration >= 0.085 && close.duration <= 0.206);
  const auto mid = close.At(0.045);
  open.Begin(mid, opened, layout.Pixels(397), true);
  assert(open.At(0).left == mid.left && open.At(0).right == mid.right);
  assert(open.At(0).offset == mid.offset && open.At(1).width() == opened.width());
}

int main() {
  const Layout desktop{0, 1920, 16, 96};
  Motion motion;
  const auto a = desktop.Target(100, false);
  const auto b = desktop.Target(100, true);
  motion.Begin(a, b, 397, true);
  assert(motion.duration == 0.255);
  assert(motion.At(0.1275).width() == 516 + 16 + 273);
  motion.Begin(b, a, 397, false);
  assert(motion.duration == 0.205);
  int cases = 0;
  for (const int dpi : {96, 120, 144, 168, 192, 216, 240, 288}) {
    const Layout scaled{0, 1920, 16, dpi};
    const int decoration = scaled.Pixels(38);
    assert(scaled.Height(584, 2160, decoration) == scaled.Pixels(584) + decoration);
    assert(scaled.Height(584, 480, decoration) == 480);
    for (const int hz : {60, 75, 90, 120, 144, 165, 240}) {
      for (const int width : {1024, 1280, 1366, 1920, 2560, 3840}) {
        const Layout layout{-width, 0, dpi / 6, dpi};
        for (const int anchor : {-width, -width / 2, -1}) {
          Check(layout, hz, anchor);
          ++cases;
        }
      }
    }
  }
  std::cout << cases << " motion cases passed\n";
}
