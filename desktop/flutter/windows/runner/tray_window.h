#pragma once

#include <windows.h>

#include <shellapi.h>

#include <memory>
#include <string>

#include "resource.h"
#include "tray_menu.h"

namespace {
struct CloseNativeHandle {
  void operator()(HANDLE handle) const noexcept {
    if (handle != INVALID_HANDLE_VALUE) CloseHandle(handle);
  }
};
using ScopedHandle = std::unique_ptr<void, CloseNativeHandle>;

std::wstring ClientDirectory() {
  wchar_t path[32768];
  const DWORD length = GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
  if (!length || length >= ARRAYSIZE(path)) return {};
  const std::wstring exe(path, length);
  return exe.substr(0, exe.find_last_of(L'\\'));
}

#ifdef WEBDESK_IDLE_TEST
constexpr wchar_t kClass[] = L"WebDesk.IdleTest.Tray";
constexpr wchar_t kLoginClass[] = L"WebDesk.IdleTest.Login";
constexpr wchar_t kMutex[] = L"Local\\WebDesk.Flutter.IdleTest";
#else
constexpr wchar_t kClass[] = L"WebDesk.Tray";
constexpr wchar_t kLoginClass[] = L"WebDesk.Login";
constexpr wchar_t kMutex[] = L"Local\\WebDesk.Flutter.Host";
#endif
constexpr UINT kTray = WM_APP + 1;
constexpr UINT kShow = WM_APP + 2;
const UINT kCreated = RegisterWindowMessageW(L"TaskbarCreated");
NOTIFYICONDATAW icon{};
void DispatchTray(char command);
bool menu_open = false;

void RestoreIcon() {
  bool ok =
      Shell_NotifyIconW(NIM_MODIFY, &icon) || Shell_NotifyIconW(NIM_ADD, &icon);
  // If the shell is unavailable, leave an accessible window with an exit.
  DispatchTray(ok ? 'T' : 'F');
}

LRESULT CALLBACK TrayProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == kShow) {
    DispatchTray(wp == 1 ? 'G' : 'S');
    return 0;
  }
  if (msg == kTray) {
    if (lp == WM_LBUTTONUP) DispatchTray('S');
    if (lp == WM_RBUTTONUP && !menu_open) {
      menu_open = true;
      HMENU menu = CreatePopupMenu();
      AppendMenuW(menu, MF_STRING, 1, L"打开 WebDesk");
      AppendMenuW(menu, MF_STRING, 3, L"设置");
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(menu, MF_STRING, 2, L"退出 WebDesk");
      POINT pt{};
      GetCursorPos(&pt);
      UINT action = ShowTrayContextMenu(hwnd, menu, pt);
      DestroyMenu(menu);
      menu_open = false;
      if (action == 1) DispatchTray('S');
      if (action == 3) DispatchTray('G');
      if (action == 2) DispatchTray('Q');
    }
    return 0;
  }
  if (msg == WM_CLOSE) {
    DispatchTray('Q');
    return 0;
  }
  if (msg == WM_POWERBROADCAST) {
    if (wp == PBT_APMSUSPEND) DispatchTray('P');
    if (wp == PBT_APMRESUMEAUTOMATIC || wp == PBT_APMRESUMESUSPEND) {
      DispatchTray('R');
      RestoreIcon();
    }
  }
  if (msg == kCreated && kCreated && icon.hWnd) RestoreIcon();
  return DefWindowProcW(hwnd, msg, wp, lp);
}

HWND CreateTray(HINSTANCE instance, const wchar_t* name) {
  WNDCLASSW wc{};
  wc.lpfnWndProc = TrayProc;
  wc.hInstance = instance;
  wc.lpszClassName = name;
  if (!RegisterClassW(&wc)) return nullptr;
  return CreateWindowW(name, L"WebDesk", WS_POPUP, 0, 0, 0, 0, nullptr,
                       nullptr, instance, nullptr);
}

void AttachTray(HWND window) {
  icon.cbSize = sizeof(icon);
  icon.hWnd = window;
  icon.uID = 1;
  icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  icon.uCallbackMessage = kTray;
  icon.hIcon =
      LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(icon.szTip, L"WebDesk");
  RestoreIcon();
}
}  // namespace
