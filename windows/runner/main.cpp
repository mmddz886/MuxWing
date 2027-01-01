#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto args = GetCommandLineArguments();
  const bool preview = std::find(args.begin(), args.end(), "--preview") != args.end();
  const wchar_t* title = preview ? L"MuxWing · 隔离预览" : L"MuxWing";
  // Keep the shared lock for older releases that can still write the same data.
  HANDLE mutex = CreateMutexW(nullptr, FALSE, preview ? L"Local\\BikeMuxWingPreview"
                                                      : L"Local\\BikeChatGPTSwitcher");
  if (!mutex) return EXIT_FAILURE;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND other = FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", title);
    if (other) {
      ShowWindow(other, SW_RESTORE);
      SetForegroundWindow(other);
    }
    CloseHandle(mutex);
    return EXIT_SUCCESS;
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(args));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  // PanelMotion applies the precise client size and monitor bounds before show.
  Win32Window::Size size(929, 623);
  if (!window.Create(title, origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  CloseHandle(mutex);
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
