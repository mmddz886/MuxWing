#pragma once

#include <windows.h>
#include <flutter/encodable_value.h>
#include <flutter/method_result.h>

#include <chrono>
#include <memory>

#include "panel_geometry.h"

class PanelMotion {
 public:
  using Reply = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;
  SIZE Initialize(HWND window);
  void Attach(HWND child);
  void Expand(bool open, bool immediate, bool trace, Reply reply);
  bool HandleMessage(UINT message, WPARAM wparam);
  void Settle();
  void Shutdown();

 private:
  struct Source;
  using Clock = std::chrono::steady_clock;
  void Reflow(bool center);
  void Apply(drawer::Frame frame);
  void Tick(bool timer);
  void Stop();
  void Complete();
  UINT_PTR TimerId() const { return reinterpret_cast<UINT_PTR>(this); }

  HWND window_ = nullptr;
  HWND child_ = nullptr;
  HMONITOR monitor_ = nullptr;
  int anchor_ = 0;
  int offset_ = 0;
  bool open_ = false;
  bool minimized_ = false;
  bool positioning_ = false;
  drawer::Motion motion_;
  Reply pending_;
  std::shared_ptr<Source> source_;
  UINT_PTR generation_ = 0;
  Clock::time_point start_, last_;
  double elapsed_ = 0;
  double max_gap_ = 0;
  int ticks_ = 0;
  bool trace_ = false;
};
