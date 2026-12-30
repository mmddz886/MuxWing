#pragma once
#include <windows.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

using Channel = flutter::MethodChannel<flutter::EncodableValue>;
constexpr UINT kTray = WM_APP + 42;
constexpr int kQuickKey = 0x4d00;
constexpr UINT kExit = WM_APP + 43;
class PanelMotion;
void RegisterMuxWing(HWND hwnd, Channel* channel, PanelMotion* motion,
                     flutter::EncodableList* tray_items);
bool TrayIcon(HWND hwnd, DWORD action);
void TrayClick(HWND hwnd, Channel* channel, LPARAM message,
               const flutter::EncodableList& tray_items);
