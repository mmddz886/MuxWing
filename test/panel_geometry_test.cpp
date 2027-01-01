// Standalone, no Windows SDK needed. Compile with a C++17 compiler.
#include "../windows/runner/panel_geometry.h"

#include <cassert>
#include <iostream>

using drawer::Layout;

int main() {
  const Layout desktop{0, 1920, 16, 96};
  const auto initial = desktop.Initial(100);
  assert(initial.left == 100 && initial.width() == 913 + 16);
  assert(desktop.MinimumWidth() == 640 + 16);
  assert(desktop.Height(drawer::kDefaultHeight, 1080, 39) == 623);
  const auto pinned = desktop.Initial(1919);
  assert(pinned.right == 1920 && pinned.left == 991);

  const Layout narrow{0, 600, 16, 96};
  assert(narrow.Stage() == 584);
  assert(narrow.Initial(500).width() == 600);
  assert(narrow.MinimumWidth() == 600);
  assert(narrow.Height(drawer::kDefaultHeight, 400, 39) == 400);

  int cases = 0;
  for (const int dpi : {96, 120, 144, 168, 192, 216, 240, 288}) {
    for (const int width : {320, 640, 1024, 1280, 1366, 1920, 2560, 3840}) {
      for (const int origin : {-width, 0, 1920}) {
        const Layout layout{origin, origin + width, dpi / 6, dpi};
        for (const int anchor : {origin - width, origin, origin + width / 2,
                                 origin + width, origin + width * 2}) {
          const auto frame = layout.Initial(anchor);
          assert(frame.left >= layout.left && frame.right <= layout.right);
          assert(frame.width() > 0);
          assert(frame.width() == std::min(width,
              layout.Pixels(drawer::kDefaultWidth) + layout.border));
          assert(layout.MinimumWidth() <= width && layout.MinimumWidth() > 0);
          assert(layout.MinimumWidth() <= frame.width());
          assert(layout.Stage() <= layout.Pixels(drawer::kDefaultWidth));
          for (const int work_height : {320, 480, 720, 1080, 2160}) {
            const int decoration = layout.Pixels(39);
            const int height = layout.Height(drawer::kDefaultHeight,
                                              work_height, decoration);
            const int minimum = layout.Height(drawer::kMinimumHeight,
                                               work_height, decoration);
            assert(height > 0 && height <= work_height);
            assert(minimum > 0 && minimum <= height);
          }
          ++cases;
        }
      }
    }
  }
  std::cout << cases << " desktop geometry cases passed\n";
}
