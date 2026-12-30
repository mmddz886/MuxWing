#include "muxwing.h"
#include "win32_window.h"
#include "panel_motion.h"
#include <utility>

#include <flutter/standard_method_codec.h>
#include <psapi.h>
#include <shellapi.h>
#include <tlhelp32.h>
#include <wincrypt.h>
#include <algorithm>
#include <map>
#include <set>
#include <string>
#include <vector>
#include "resource.h"

using V = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using Bytes = std::vector<uint8_t>;

namespace {
std::wstring Wide(const std::string& s) {
  const int n = static_cast<int>(s.size());
  int length = MultiByteToWideChar(CP_UTF8, 0, s.data(), n, nullptr, 0);
  std::wstring out(length, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), n, out.data(), length);
  return out;
}

// Register only for the current user, with a quoted path even for portable builds.
void LoginItem(const Map& args, flutter::MethodResult<V>* reply) {
  constexpr wchar_t run[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
  std::vector<wchar_t> path(32768);
  const DWORD count = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!count || count >= path.size()) return reply->Error("login", "无法获取程序路径。");
  const std::wstring command = L"\"" + std::wstring(path.data(), count) + L"\"";
  const auto enabled = args.find(V("enabled"));
  if (enabled != args.end()) {
    if (std::get<bool>(enabled->second)) {
      if (command.size() > 260) return reply->Error("login", "程序路径过长，请移到较短的路径。");
      if (RegSetKeyValueW(HKEY_CURRENT_USER, run, L"MuxWing", REG_SZ, command.c_str(),
            static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t))) != ERROR_SUCCESS)
        return reply->Error("login", "无法设置登录启动。");
    } else {
      const auto result = RegDeleteKeyValueW(HKEY_CURRENT_USER, run, L"MuxWing");
      if (result != ERROR_SUCCESS && result != ERROR_FILE_NOT_FOUND)
        return reply->Error("login", "无法关闭登录启动。");
    }
  }
  DWORD bytes = static_cast<DWORD>(path.size() * sizeof(wchar_t));
  const auto status = RegGetValueW(HKEY_CURRENT_USER, run, L"MuxWing", RRF_RT_REG_SZ,
                                   nullptr, path.data(), &bytes);
  if (status != ERROR_SUCCESS && status != ERROR_FILE_NOT_FOUND)
    return reply->Error("login", "无法读取登录启动项。");
  reply->Success(V(status == ERROR_SUCCESS && command == path.data() ? "on" : "off"));
}

struct Target { DWORD pid; HWND window; };

BOOL CALLBACK Locate(HWND window, LPARAM param) {
  auto target = reinterpret_cast<Target*>(param);
  DWORD pid = 0;
  GetWindowThreadProcessId(window, &pid);
  if (pid == target->pid && IsWindowVisible(window) && !GetWindow(window, GW_OWNER)) {
    target->window = window;
    return FALSE;
  }
  return TRUE;
}

int64_t Footprint(DWORD root) {
  std::multimap<DWORD, DWORD> children;
  HANDLE list = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (list != INVALID_HANDLE_VALUE) {
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof(entry);
    if (Process32FirstW(list, &entry)) {
      do { children.emplace(entry.th32ParentProcessID, entry.th32ProcessID); }
      while (Process32NextW(list, &entry));
    }
    CloseHandle(list);
  }
  int64_t total = 0;
  std::set<DWORD> seen;
  std::vector<DWORD> todo{root};
  while (!todo.empty()) {
    DWORD pid = todo.back();
    todo.pop_back();
    if (!seen.insert(pid).second) continue;
    HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ, FALSE, pid);
    if (h) {
      PROCESS_MEMORY_COUNTERS mem{};
      if (GetProcessMemoryInfo(h, &mem, sizeof(mem))) total += static_cast<int64_t>(mem.WorkingSetSize);
      CloseHandle(h);
    }
    auto pair = children.equal_range(pid);
    for (auto i = pair.first; i != pair.second; ++i) todo.push_back(i->second);
  }
  return total;
}

// Chromium's process singleton uses a message-only window titled with the
// user-data directory. Never close a PID on the strength of a stored number.
Map Inspect(const Map& a) {
  auto dir = Wide(std::get<std::string>(a.at(V("dir"))));
  HWND lock = FindWindowExW(HWND_MESSAGE, nullptr, L"Chrome_MessageWindow", dir.c_str());
  DWORD pid = 0;
  if (lock) GetWindowThreadProcessId(lock, &pid);
  if (!pid) {
    // If Electron's singleton is unavailable, an open profile lock still
    // blocks import, clearing or relaunch. Never guess which window to close.
    for (const wchar_t* name : {L"\\lockfile", L"\\Local Storage\\leveldb\\LOCK"}) {
      HANDLE file = CreateFileW((dir + name).c_str(), GENERIC_READ, 0, nullptr,
                                OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
      if (file != INVALID_HANDLE_VALUE) {
        CloseHandle(file);
      } else {
        DWORD error = GetLastError();
        if (error != ERROR_FILE_NOT_FOUND && error != ERROR_PATH_NOT_FOUND)
          return {{V("occupied"), V(true)}};
      }
    }
    const auto expected = static_cast<DWORD>(a.at(V("pid")).LongValue());
    if (expected) {
      HANDLE live = OpenProcess(SYNCHRONIZE, FALSE, expected);
      if (live) {
        const bool busy = WaitForSingleObject(live, 0) == WAIT_TIMEOUT;
        CloseHandle(live);
        if (busy) return {{V("occupied"), V(true)}};
      } else if (GetLastError() == ERROR_ACCESS_DENIED) {
        return {{V("occupied"), V(true)}};
      }
    }
    return {};
  }
  HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  FILETIME start{}, end{}, kernel{}, user{};
  wchar_t path[32768]{};
  DWORD length = static_cast<DWORD>(std::size(path));
  const bool ok = h && GetProcessTimes(h, &start, &end, &kernel, &user) &&
      QueryFullProcessImageNameW(h, 0, path, &length) &&
      wcsrchr(path, L'\\') != nullptr &&
      (_wcsicmp(wcsrchr(path, L'\\') + 1, L"Codex.exe") == 0 ||
       _wcsicmp(wcsrchr(path, L'\\') + 1, L"ChatGPT.exe") == 0);
  if (h) CloseHandle(h);
  if (!ok) return {{V("occupied"), V(true)}};
  int64_t stamp = (static_cast<int64_t>(start.dwHighDateTime) << 32) | start.dwLowDateTime;
  return {{V("pid"), V(static_cast<int64_t>(pid))}, {V("started"), V(stamp)},
          {V("verified"), V(true)}, {V("bytes"), V(Footprint(pid))}};
}

// Each open menu owns a stable mapping, even if polling updates the tray
// while TrackPopupMenu is processing window messages.
HMENU BuildTrayMenu(const flutter::EncodableList& items,
                    std::vector<std::string>& commands) {
  HMENU menu = CreatePopupMenu();
  if (!menu) return nullptr;
  for (const auto& value : items) {
    const auto& entry = std::get<Map>(value);
    if (entry.empty()) {
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      continue;
    }
    auto title = Wide(std::get<std::string>(entry.at(V("title"))));
    // Windows treats '&' in user-supplied names as a mnemonic prefix.
    for (size_t pos = 0; (pos = title.find(L'&', pos)) != std::wstring::npos; pos += 2)
      title.insert(pos, 1, L'&');
    const auto children = entry.find(V("children"));
    if (children != entry.end()) {
      HMENU submenu = BuildTrayMenu(std::get<flutter::EncodableList>(children->second), commands);
      if (submenu && !AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(submenu), title.c_str()))
        DestroyMenu(submenu);
      continue;
    }
    const auto action = entry.find(V("action"));
    if (action == entry.end()) {
      AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, title.c_str());
      continue;
    }
    const auto checked = entry.find(V("checked"));
    UINT flags = MF_STRING;
    if (checked != entry.end() && std::get<bool>(checked->second)) flags |= MF_CHECKED;
    commands.push_back(std::get<std::string>(action->second));
    AppendMenuW(menu, flags, commands.size(), title.c_str());
  }
  return menu;
}
}  // namespace

bool TrayIcon(HWND hwnd, DWORD action) {
  NOTIFYICONDATAW icon{};
  icon.cbSize = sizeof(icon);
  icon.hWnd = hwnd;
  icon.uID = 1;
  icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  icon.uCallbackMessage = kTray;
  icon.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(icon.szTip, L"MuxWing");
  return Shell_NotifyIconW(action, &icon) != FALSE;
}

void TrayClick(HWND hwnd, Channel* channel, LPARAM message,
               const flutter::EncodableList& tray_items) {
  if (message == WM_LBUTTONUP) {
    ShowWindow(hwnd, SW_RESTORE);
    SetForegroundWindow(hwnd);
    return;
  }
  if (message != WM_RBUTTONUP) return;
  POINT point{};
  if (!GetCursorPos(&point)) return;
  std::vector<std::string> commands;
  HMENU menu = BuildTrayMenu(tray_items, commands);
  if (!menu) return;
  SetForegroundWindow(hwnd);
  const UINT choice = static_cast<UINT>(TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, point.x, point.y, 0, hwnd, nullptr));
  DestroyMenu(menu);
  if (!IsWindow(hwnd)) return;
  PostMessageW(hwnd, WM_NULL, 0, 0);
  if (!choice || choice > commands.size()) return;
  const auto& command = commands[choice - 1];
  if (command == "show" || command == "quit") {
    ShowWindow(hwnd, SW_RESTORE);
    SetForegroundWindow(hwnd);
    if (command == "quit") channel->InvokeMethod("exit", nullptr);
  } else {
    channel->InvokeMethod("trayAction", std::make_unique<V>(command));
  }
}

void RegisterMuxWing(HWND hwnd, Channel* channel, PanelMotion* motion,
                     flutter::EncodableList* tray_items) {
  *tray_items = {
      V(Map{{V("title"), V("显示主窗口")}, {V("action"), V("show")}}),
      V(Map{{V("title"), V("退出 MuxWing")}, {V("action"), V("quit")}})};
  TrayIcon(hwnd, NIM_ADD);
  channel->SetMethodCallHandler([hwnd, motion, tray_items, shortcut = 0](const flutter::MethodCall<V>& call,
                                       std::unique_ptr<flutter::MethodResult<V>> reply) mutable {
    const auto& method = call.method_name();
    const auto& args = std::get<Map>(*call.arguments());
    if (method == "login") {
      return LoginItem(args, reply.get());
    } else if (method == "appearance") {
      Win32Window::SetAppearance(hwnd, std::get<std::string>(args.at(V("theme"))));
    } else if (method == "hotkey") {
      const auto& key = std::get<std::string>(args.at(V("key")));
      if (!key.empty() && key != "M" && key != "K" && key != "J")
        return reply->Error("hotkey", "无效的快捷键。");
      const int next = key.empty() ? 0 : key.front();
      if (next != shortcut) {
        if (next && !RegisterHotKey(hwnd, kQuickKey + next,
            MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, static_cast<UINT>(next)))
          return reply->Error("hotkey", "快捷键已被占用，请换一个。");
        if (shortcut) UnregisterHotKey(hwnd, kQuickKey + shortcut);
        shortcut = next;
      }
    } else if (method == "openRelease") {
      const auto url = Wide(std::get<std::string>(args.at(V("url"))));
      if (url.rfind(L"https://github.com/mmddz886/MuxWing/releases/", 0) != 0 ||
          reinterpret_cast<INT_PTR>(ShellExecuteW(hwnd, L"open", url.c_str(), nullptr,
              nullptr, SW_SHOWNORMAL)) <= 32)
        return reply->Error("browser", "无法打开浏览器。");
    } else if (method == "tray") {
      *tray_items = std::get<flutter::EncodableList>(args.at(V("items")));
    } else if (method == "panel") {
      const auto flag = [&args](const char* key) {
        const auto it = args.find(V(key));
        return it != args.end() && std::get<bool>(it->second);
      };
      motion->Expand(flag("open"), flag("immediate"), flag("trace"), std::move(reply));
      return;
    } else if (method == "reveal") {
      ShowWindow(hwnd, IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
      SetForegroundWindow(hwnd);
    } else if (method == "hide") {
      ShowWindow(hwnd, SW_HIDE);
    } else if (method == "exit") {
      PostMessageW(hwnd, kExit, 0, 0);
    } else if (method == "encrypt" || method == "decrypt") {
      auto bytes = std::get<Bytes>(args.at(V("data")));
      DATA_BLOB in{static_cast<DWORD>(bytes.size()), bytes.data()}, out{};
      BOOL ok = method == "encrypt"
        ? CryptProtectData(&in, L"MuxWing", nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out)
        : CryptUnprotectData(&in, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out);
      SecureZeroMemory(bytes.data(), bytes.size());
      if (!ok) return reply->Error("keys", "无法使用当前 Windows 账户访问密钥。");
      reply->Success(V(Bytes(out.pbData, out.pbData + out.cbData)));
      SecureZeroMemory(out.pbData, out.cbData);
      LocalFree(out.pbData);
      return;
    } else if (method == "inspect") {
      return reply->Success(V(Inspect(args)));
    } else if (method == "focus" || method == "quit") {
      auto now = Inspect(args);
      if (!now.count(V("pid")) || now.at(V("pid")).LongValue() != args.at(V("pid")).LongValue() ||
          now.at(V("started")).LongValue() != args.at(V("started")).LongValue()) {
        return reply->Error("changed", "窗口状态发生变化，请重试。");
      }
      Target target{static_cast<DWORD>(now.at(V("pid")).LongValue()), nullptr};
      EnumWindows(Locate, reinterpret_cast<LPARAM>(&target));
      if (!target.window) return reply->Error("hidden", "请手动打开或退出该客户端。");
      if (method == "focus") {
        ShowWindowAsync(target.window, SW_RESTORE);
        SetForegroundWindow(target.window);
      } else {
        PostMessageW(target.window, WM_CLOSE, 0, 0);
      }
    } else {
      return reply->NotImplemented();
    }
    reply->Success();
  });
}
