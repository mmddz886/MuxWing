#include "flutter_window.h"

#include <optional>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  const SIZE stage = motion_.Initialize(GetHandle());
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      stage.cx, stage.cy, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  channel_ = std::make_unique<Channel>(flutter_controller_->engine()->messenger(),
      "muxwing", &flutter::StandardMethodCodec::GetInstance());
  const HWND child = flutter_controller_->view()->GetNativeWindow();
  SetChildContent(child);
  motion_.Attach(child);
  RegisterMuxWing(GetHandle(), channel_.get(), &motion_, &tray_items_);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  motion_.Shutdown();
  channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (motion_.HandleMessage(message, wparam)) return 0;
  static const UINT taskbar = RegisterWindowMessageW(L"TaskbarCreated");
  if (message == taskbar) TrayIcon(hwnd, NIM_ADD);
  if (message == WM_DESTROY) {
    for (const int key : {'M', 'J', 'K'}) UnregisterHotKey(hwnd, kQuickKey + key);
    TrayIcon(hwnd, NIM_DELETE);
  }
  if (channel_) {
    if (message == WM_HOTKEY && wparam >= kQuickKey && wparam < kQuickKey + 128) {
      channel_->InvokeMethod("trayAction",
          std::make_unique<flutter::EncodableValue>(std::string("quick")));
      return 0;
    }
    if (message == kTray) {
      TrayClick(hwnd, channel_.get(), lparam, tray_items_);
      return 0;
    }
    if (message == kExit) {
      DestroyWindow(hwnd);
      return 0;
    }
    if (message == WM_CLOSE) {
      channel_->InvokeMethod("close", nullptr);
      return 0;
    }
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
