#ifndef RUNNER_CRASH_REPORT_H_
#define RUNNER_CRASH_REPORT_H_

// Writes a report when the process dies of an unhandled native exception: what
// was thrown (the exception code; for a C++ exception, its type and message)
// and the native stack, by module and function, as a .txt next to a minidump,
// in %LOCALAPPDATA%\Auvy\crashes. Windows' own record names only the module
// that raised it (KERNELBASE.dll for every C++ exception), which says nothing
// about where it came from.
void InstallCrashReport();

#endif  // RUNNER_CRASH_REPORT_H_
