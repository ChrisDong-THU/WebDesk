#include "tray_window.h"

namespace {
HANDLE commands = nullptr;

std::wstring HostPath() {
  const auto dir = ClientDirectory();
  return dir.empty() ? std::wstring{} : dir + L"\\WebDeskHost.exe";
}

void DispatchTray(char command) {
  DWORD written;
  if (commands) WriteFile(commands, &command, 1, &written, nullptr);
}

int RunHost(HWND window, bool settings) {
  // An anonymous pipe is the only command path. The job owns all children,
  // including an active media process, even if the tray crashes.
  ScopedHandle job(CreateJobObjectW(nullptr, nullptr));
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
  limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
  if (!job || !SetInformationJobObject(job.get(), JobObjectExtendedLimitInformation,
                                       &limits, sizeof(limits)))
    return EXIT_FAILURE;
  SECURITY_ATTRIBUTES sa{sizeof(sa), nullptr, TRUE};
  HANDLE reader, writer;
  if (!CreatePipe(&reader, &writer, &sa, 0)) return EXIT_FAILURE;
  ScopedHandle input(reader), output(writer);
  if (!SetHandleInformation(output.get(), HANDLE_FLAG_INHERIT, 0))
    return EXIT_FAILURE;
  STARTUPINFOW si{sizeof(si)};
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdInput = input.get();
  ScopedHandle log(CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                               &sa, OPEN_EXISTING, 0, nullptr));
  if (log.get() == INVALID_HANDLE_VALUE) return EXIT_FAILURE;
#ifdef _DEBUG
  // flutter run discovers the VM service through the launcher's stdout.
  HANDLE debug_output;
  if (DuplicateHandle(GetCurrentProcess(), GetStdHandle(STD_OUTPUT_HANDLE),
                      GetCurrentProcess(), &debug_output, 0, TRUE,
                      DUPLICATE_SAME_ACCESS)) {
    log.reset(debug_output);
  }
#endif
  si.hStdOutput = si.hStdError = log.get();
  PROCESS_INFORMATION child{};
  auto host = HostPath();
  if (host.empty()) return EXIT_FAILURE;
  auto args = L"\"" + host + L"\"";
  if (settings) args += L" --settings";
  BOOL started = CreateProcessW(host.c_str(), args.data(), nullptr, nullptr,
                                TRUE, CREATE_NO_WINDOW | CREATE_SUSPENDED,
                                nullptr, nullptr, &si, &child);
  input.reset();
  log.reset();
  if (!started) return EXIT_FAILURE;
  ScopedHandle process(child.hProcess), thread(child.hThread);
  if (!AssignProcessToJobObject(job.get(), process.get()) ||
      ResumeThread(thread.get()) == DWORD(-1)) {
    TerminateProcess(process.get(), EXIT_FAILURE);
    return EXIT_FAILURE;
  }
  thread.reset();
  commands = output.get();
  AttachTray(window);
  // Take over the notification icon after the elevated host is ready.
  if (HWND login = FindWindowW(kLoginClass, nullptr))
    PostMessageW(login, WM_CLOSE, 0, 0);
  while (MsgWaitForMultipleObjectsEx(1, &child.hProcess, INFINITE, QS_ALLINPUT,
                                     MWMO_INPUTAVAILABLE) ==
         WAIT_OBJECT_0 + 1) {
    MSG msg;
    while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
      TranslateMessage(&msg);
      DispatchMessageW(&msg);
    }
  }
  Shell_NotifyIconW(NIM_DELETE, &icon);
  DWORD code = EXIT_FAILURE;
  GetExitCodeProcess(process.get(), &code);
  commands = nullptr;
  return static_cast<int>(code);
}
}  // namespace

// The privileged Flutter worker accepts commands only from a private pipe
// created by the installed sibling host. A command-line flag alone cannot
// turn a WebDesk launch into an input or capture endpoint.
bool IsHostPipe() {
  ULONG pid = 0;
  if (!GetNamedPipeServerProcessId(GetStdHandle(STD_INPUT_HANDLE), &pid))
    return false;
  ScopedHandle parent(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid));
  if (!parent) return false;
  wchar_t path[32768];
  DWORD length = ARRAYSIZE(path);
  return QueryFullProcessImageNameW(parent.get(), 0, path, &length) &&
         _wcsicmp(path, HostPath().c_str()) == 0;
}

int RunTray(HINSTANCE instance, bool settings) {
  ScopedHandle mutex(CreateMutexW(nullptr, FALSE, kMutex));
  if (!mutex) return EXIT_FAILURE;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    if (HWND existing = FindWindowW(kClass, nullptr)) {
      PostMessageW(existing, kShow, settings ? 1 : 0, 0);
    } else if (HWND legacy =
                   FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"WebDesk")) {
      ShowWindow(legacy, SW_RESTORE);
      SetForegroundWindow(legacy);
    }
    return EXIT_SUCCESS;
  }
  HWND window = CreateTray(instance, kClass);
  if (!window) return EXIT_FAILURE;
  int code = RunHost(window, settings);
  DestroyWindow(window);
  mutex.reset();
#ifndef WEBDESK_IDLE_TEST
  if (code != 0)
    MessageBoxW(nullptr, L"WebDesk 后台进程无法运行，请重启或重新安装。",
                L"WebDesk", MB_OK | MB_ICONERROR);
#endif
  return code;
}
