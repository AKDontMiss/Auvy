#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <shobjidl.h>
#include <windows.h>

#include <algorithm>
#include <cstdio>

#include "app_messages.h"
#include "crash_report.h"
#include "hang_report.h"
#include "flutter_window.h"
#include "utils.h"

// Held for the life of the process, so a second launch can tell Auvy is
// already running. The installer checks it too (tool/windows_installer.iss).
constexpr const wchar_t kInstanceMutex[] = L"Local\\Auvy.Desktop.Instance";

// One Auvy per Windows session. Two copies would share %APPDATA%\Auvy, each
// saving its own in-memory library over the other's. A second launch brings
// the running window forward, out of the notification area too, and exits.
//
// A launch while the running Auvy is quitting (it saves first, which takes a
// few seconds) waits for it to end and then starts: before, it showed the
// window of the Auvy that was going away and exited, so the launch was lost.
// The mutex is still the only gate, so two launches that both waited can't
// both start: one creates it, the other finds it and shows that one.
static std::string FindAuvyUrlArg(const std::vector<std::string>& args) {
  for (const auto& a : args) {
    if (a.size() >= 7 && a.size() <= 4096 &&
        _strnicmp(a.c_str(), "auvy://", 7) == 0) {
      return a;
    }
  }
  return {};
}

static bool AnotherInstanceIsRunning() {
  for (int attempt = 0; attempt < 3; ++attempt) {
    HANDLE mutex = ::CreateMutexW(nullptr, FALSE, kInstanceMutex);
    if (::GetLastError() != ERROR_ALREADY_EXISTS) return false;  // held from here on
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Auvy");
    if (existing == nullptr) {
      // The previous Auvy may have just destroyed its window while finishing
      // shutdown (still holding the mutex for a moment): release our handle
      // and retry briefly before giving up.
      ::CloseHandle(mutex);
      ::Sleep(150);
      continue;
    }
    // This launch is the one in front, so it may let the running Auvy come
    // forward; Auvy then shows itself (FlutterWindow::ShowFromTray).
    DWORD process = 0;
    ::GetWindowThreadProcessId(existing, &process);
    if (process != 0) ::AllowSetForegroundWindow(process);
    DWORD_PTR answer = 0;
    if (!::SendMessageTimeoutW(existing, AuvyShowMessage(), 0, 0, SMTO_ABORTIFHUNG, 3000,
                               &answer)) {
      // Busy or not responding: it shows itself once it gets to the message.
      ::PostMessageW(existing, AuvyShowMessage(), 0, 0);
      return true;
    }
    if (answer != static_cast<DWORD_PTR>(kAuvyShowRefusedQuitting)) {
      const std::string deep_link = FindAuvyUrlArg(GetCommandLineArguments());
      if (!deep_link.empty()) {
        COPYDATASTRUCT cds{};
        cds.dwData = kAuvyOpenUrlCopyData;
        cds.cbData = static_cast<DWORD>(deep_link.size());
        cds.lpData = const_cast<char*>(deep_link.data());
        DWORD_PTR copy_answer = 0;
        ::SendMessageTimeoutW(existing, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&cds),
                              SMTO_ABORTIFHUNG, 3000, &copy_answer);
      }
      return true;
    }
    // Quitting: wait for that process to end. Our own handle keeps the
    // mutex's name alive, so it is let go first and asked for again.
    HANDLE running = ::OpenProcess(SYNCHRONIZE, FALSE, process);
    ::CloseHandle(mutex);
    if (running != nullptr) {
      const DWORD waited = ::WaitForSingleObject(running, 30000);
      ::CloseHandle(running);
      // Still saving after half a minute: leave it be rather than start
      // beside it.
      if (waited != WAIT_OBJECT_0) return true;
    }
  }
  return true;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Harden DLL search order against CWD DLL hijacking (e.g. launching from Downloads).
  if (!::SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR |
                                  LOAD_LIBRARY_SEARCH_SYSTEM32)) {
    ::SetDllDirectoryW(L"");
  }
  if (AnotherInstanceIsRunning()) return EXIT_SUCCESS;
  InstallCrashReport();

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // The app's identity to Windows, the same ID tool/install_windows.ps1 puts on
  // its shortcuts. Windows names the app in its media panel and groups its
  // taskbar button through the shortcut carrying this ID; without one the
  // media panel calls it "Unknown app". Set before any window exists.
  ::SetCurrentProcessExplicitAppUserModelID(L"Auvy.Desktop");

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // A desktop window, 1280x800, centred in the work area of the primary
  // screen and shrunk to fit a smaller one. The sizes are logical pixels, which
  // Win32Window scales by the screen's DPI.
  RECT work = {};
  ::SystemParametersInfo(SPI_GETWORKAREA, 0, &work, 0);
  const POINT centre = {(work.left + work.right) / 2, (work.top + work.bottom) / 2};
  const double scale =
      FlutterDesktopGetDpiForMonitor(::MonitorFromPoint(centre, MONITOR_DEFAULTTOPRIMARY)) / 96.0;
  const int work_width = static_cast<int>((work.right - work.left) / scale);
  const int work_height = static_cast<int>((work.bottom - work.top) / scale);
  const int width = (std::min)(1280, work_width - 48);
  const int height = (std::min)(800, work_height - 48);
  Win32Window::Point origin(static_cast<int>(work.left / scale) + (work_width - width) / 2,
                            static_cast<int>(work.top / scale) + (work_height - height) / 2);
  Win32Window::Size size(width, height);
  // The product name, not the CMake target's: the title bar, the Alt-Tab card
  // and the taskbar tooltip show it.
  if (!window.Create(L"Auvy", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  StartHangReport();
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    HangReportDispatchBegin(msg);
    ::DispatchMessage(&msg);
    HangReportDispatchEnd();
  }

  // The window and the engine are gone. What returning would still run is the
  // C runtime's exit: static destructors, among them those of the Firebase
  // C++ SDK linked into this exe, one of which waits for its own worker thread
  // while that thread recurses until its stack runs out. Every exit ended in
  // a stack overflow (0xC00000FD) and several seconds of Windows Error
  // Reporting before the process was gone. Nothing Auvy needs runs there:
  // what it keeps is written as it changes, and Firestore's local store
  // survives an abrupt end. So the process ends here, at once.
  fflush(nullptr);
  ::TerminateProcess(::GetCurrentProcess(), EXIT_SUCCESS);
  return EXIT_SUCCESS;  // not reached
}
