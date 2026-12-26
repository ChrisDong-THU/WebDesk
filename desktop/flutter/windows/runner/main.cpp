#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shellapi.h>

#include "flutter_window.h"
#include "utils.h"

#ifdef WEBDESK_STANDBY
int RunTray(HINSTANCE instance, bool settings);
bool IsHostPipe();
#endif

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
#ifdef WEBDESK_STANDBY
  if (wcscmp(command_line, L"--flutter-worker") != 0) {
    int count = 0;
    auto args = CommandLineToArgvW(GetCommandLineW(), &count);
    const bool settings = args && count == 2 && wcscmp(args[1], L"--settings") == 0;
    if (args) LocalFree(args);
    return RunTray(instance, settings);
  }
  if (!IsHostPipe()) return EXIT_FAILURE;
#else
#ifdef WEBDESK_FILE_SELECTION_TEST
  HANDLE instance_mutex = CreateMutexW(nullptr, FALSE, L"Local\\WebDesk.Flutter.FileSelectionTest");
#elif defined(WEBDESK_AUDIO_TEST)
  HANDLE instance_mutex = CreateMutexW(nullptr, FALSE, L"Local\\WebDesk.Flutter.AudioTest");
#else
  HANDLE instance_mutex = CreateMutexW(nullptr, FALSE, L"Local\\WebDesk.Flutter.Host");
#endif
  if (!instance_mutex) return EXIT_FAILURE;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
#ifdef WEBDESK_AUDIO_TEST
    // Isolated regressions must never activate an installed host window.
    CloseHandle(instance_mutex);
    return EXIT_FAILURE;
#else
    HWND existing = FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"WebDesk");
    if (existing) {
      ShowWindow(existing, SW_RESTORE);
      SetForegroundWindow(existing);
    }
    CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
#endif
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }
#endif

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  // Skia keeps this small host UI economical while idle. Native desktop
  // capture and hardware encoding use their own rendering/device paths.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);
  project.set_gpu_preference(flutter::GpuPreference::LowPowerPreference);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(860, 620);
  if (!window.Create(L"WebDesk", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
#ifndef WEBDESK_STANDBY
  CloseHandle(instance_mutex);
#endif
  return EXIT_SUCCESS;
}
