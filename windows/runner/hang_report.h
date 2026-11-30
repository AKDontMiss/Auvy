#ifndef RUNNER_HANG_REPORT_H_
#define RUNNER_HANG_REPORT_H_

#include <windows.h>

// Reports what the window's thread is doing when it stops responding.
//
// On Windows that one thread runs the window, the plugins and the app's Dart
// code, so anything there that blocks freezes the whole app, and the Dart
// profiler cannot see inside a blocking native call. When one message takes
// longer than a threshold to handle, a watchdog thread samples the window
// thread's native stack until it finishes, then prints how long it took, the
// message being handled and the stacks it saw, by module and function.
//
// Diagnostic only: it starts only when the AUVY_HANG_REPORT environment
// variable is set, and costs two atomic stores per message otherwise.
void StartHangReport();

// Called around DispatchMessage in the message loop.
void HangReportDispatchBegin(const MSG& msg);
void HangReportDispatchEnd();

#endif  // RUNNER_HANG_REPORT_H_
