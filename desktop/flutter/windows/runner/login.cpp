#include "tray_window.h"

// A normal interactive user process, with no Dart, RTC, service access or
// credentials. Opening the actual client uses its normal Windows manifest.
namespace {
void CALLBACK RetryIcon(HWND, UINT, UINT_PTR, DWORD) { RestoreIcon(); }

void DispatchTray(char command) {
  // Explorer can still be starting at sign-in. Do not turn a tray-only
  // preference into a request to open the administrator window.
  static int attempts = 0;
  if (command == 'F' || command == 'T') {
    if (command == 'F' && ++attempts <= 10) {
      SetTimer(icon.hWnd, 1, 1500, RetryIcon);
    } else {
      KillTimer(icon.hWnd, 1);
      attempts = 0;
    }
    return;
  }
  if (command == 'Q') {
    PostQuitMessage(0);
    return;
  }
  if (command != 'S' && command != 'G') return;
  static bool opening = false;
  if (opening) return;
  opening = true;
  const auto dir = ClientDirectory();
  if (!dir.empty()) {
    const auto client = dir + L"\\WebDesk.exe";
    ShellExecuteW(nullptr, L"open", client.c_str(),
                  command == 'G' ? L"--settings" : nullptr, dir.c_str(),
                  SW_SHOWNORMAL);
  }
  opening = false;
}
}  // namespace

int APIENTRY wWinMain(HINSTANCE instance, HINSTANCE, wchar_t*, int) {
  int count = 0;
  auto args = CommandLineToArgvW(GetCommandLineW(), &count);
  if (!args) return ERROR_INVALID_PARAMETER;
  const bool show = count == 2 && wcscmp(args[1], L"--startup-window") == 0;
  const bool tray = count == 2 && wcscmp(args[1], L"--startup-tray") == 0;
  LocalFree(args);
  if (!show && !tray) return ERROR_BAD_ARGUMENTS;
  const auto name = std::wstring(kMutex) + L".Login";
  ScopedHandle mutex(CreateMutexW(nullptr, FALSE, name.c_str()));
  if (!mutex) return static_cast<int>(GetLastError());
  if (GetLastError() == ERROR_ALREADY_EXISTS) return EXIT_SUCCESS;
  const HRESULT init = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  HWND window = CreateTray(instance, kLoginClass);
  const DWORD created = window ? ERROR_SUCCESS : GetLastError();
  if (window && !FindWindowW(kClass, nullptr)) {
    AttachTray(window);
    if (show) DispatchTray('S');
    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
      TranslateMessage(&msg);
      DispatchMessageW(&msg);
    }
    Shell_NotifyIconW(NIM_DELETE, &icon);
  }
  if (window) DestroyWindow(window);
  if (SUCCEEDED(init)) CoUninitialize();
  return static_cast<int>(created);
}
