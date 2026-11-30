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

inline UINT AuvyQuitMessage() {
  static const UINT message = ::RegisterWindowMessageW(L"Auvy.Desktop.Quit");
  return message;
}

#endif  // RUNNER_APP_MESSAGES_H_
