#pragma once
#include <windows.h>
#include <flutter/method_channel.h>

using Channel = flutter::MethodChannel<flutter::EncodableValue>;
constexpr UINT kTray = WM_APP + 42;
constexpr UINT kExit = WM_APP + 43;
class PanelMotion;
void RegisterSwitcher(HWND hwnd, Channel* channel, PanelMotion* motion);
bool TrayIcon(HWND hwnd, DWORD action);
void TrayClick(HWND hwnd, Channel* channel, LPARAM message);
