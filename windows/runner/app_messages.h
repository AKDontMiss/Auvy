#ifndef RUNNER_APP_MESSAGES_H_
#define RUNNER_APP_MESSAGES_H_

#include <windows.h>

// Messages other processes post to Auvy's main window, registered by name so
// they can be found from outside: a second launch asks the running Auvy to
// show itself (main.cpp), and the setup and the uninstaller ask it to quit
// (tool/windows_installer.iss), since closing the window only hides it in the
// notification area. Neither carries data, and either is harmless to receive.
inline UINT AuvyShowMessage() {
  static const UINT message = ::RegisterWindowMessageW(L"Auvy.Desktop.Show");
  return message;
}

// What the show message answers while Auvy is quitting (saving before it
// ends): the window is not brought back, and the second launch waits for
// this Auvy to end and then starts in its place, so a launch during a quit is
// neither lost nor a second Auvy beside the one still saving. An Auvy too old
// to know this answers 0, as for a show.
constexpr LRESULT kAuvyShowRefusedQuitting = 0x41555654;  // "AUVT"

// WM_COPYDATA identifier carrying an external `auvy://` deep-link URL (UTF-8,
// max 4096 bytes) from a second launch to the running Auvy window.
constexpr ULONG_PTR kAuvyOpenUrlCopyData = 0x41555655;  // "AUVU"

inline UINT AuvyQuitMessage() {
  static const UINT message = ::RegisterWindowMessageW(L"Auvy.Desktop.Quit");
  return message;
}

#endif  // RUNNER_APP_MESSAGES_H_
