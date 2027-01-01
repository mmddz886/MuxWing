#pragma once

#include <windows.h>
#include <flutter/encodable_value.h>
#include <flutter/method_result.h>

#include <memory>

#include "panel_geometry.h"

// The channel name is kept for compatibility. Workspace changes do not move
// the outer window; only native resize and monitor changes affect its size.
class PanelMotion {
 public:
  using Reply = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;
  SIZE Initialize(HWND window);
  void Attach(HWND child);
  void Expand(bool open, bool immediate, bool trace, Reply reply);
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);
  void Settle();
  void Shutdown();

 private:
  void Reflow(bool initial);
  void FitChild();

  HWND window_ = nullptr;
  HWND child_ = nullptr;
  bool positioning_ = false;
};
