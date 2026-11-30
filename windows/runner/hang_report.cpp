// clang-format off
#include <windows.h>
#include <dbghelp.h>
#include <shlobj.h>
// clang-format on

#include "hang_report.h"

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <map>
#include <string>
#include <thread>
#include <vector>

namespace {

// The folder auvy.exe is in, where the engine's symbols (flutter_windows.dll.pdb)
// sit beside flutter_windows.dll in a profile build. DbgHelp's default search
// covers only the working directory and the symbol-path variables.
std::string ExeDirectory() {
  char path[MAX_PATH] = {};
  ::GetModuleFileNameA(nullptr, path, MAX_PATH);
  std::string dir(path);
  const size_t slash = dir.find_last_of('\\');
  return slash == std::string::npos ? std::string() : dir.substr(0, slash);
}

constexpr ULONGLONG kThresholdMs = 300;
constexpr int kMaxFrames = 32;

std::atomic<bool> g_enabled{false};
// When the message now being handled started (GetTickCount64), or 0 between
// messages.
std::atomic<ULONGLONG> g_dispatch_start{0};
std::atomic<UINT> g_message{0};

// The window thread's return addresses, innermost first. Walked with the
// thread suspended, using only the unwind tables in the loaded images
// (RtlLookupFunctionEntry / RtlVirtualUnwind allocate nothing, so the walk
// cannot deadlock on a heap lock the suspended thread holds). It stops at the
// first frame without unwind data, which is where Dart's own code begins.
int CaptureStack(HANDLE thread, DWORD64* pcs) {
  if (::SuspendThread(thread) == static_cast<DWORD>(-1)) return 0;
  CONTEXT context = {};
  context.ContextFlags = CONTEXT_FULL;
  int count = 0;
  if (::GetThreadContext(thread, &context)) {
    for (; count < kMaxFrames && context.Rip != 0; ++count) {
      pcs[count] = context.Rip;
      DWORD64 image_base = 0;
      PRUNTIME_FUNCTION function = ::RtlLookupFunctionEntry(context.Rip, &image_base, nullptr);
      if (!function) {
        ++count;
        break;
      }
      PVOID handler_data = nullptr;
      DWORD64 establisher_frame = 0;
      ::RtlVirtualUnwind(UNW_FLAG_NHANDLER, image_base, context.Rip, function, &context,
                         &handler_data, &establisher_frame, nullptr);
    }
  }
  ::ResumeThread(thread);
  return std::min(count, kMaxFrames);
}

std::string Describe(HANDLE process, DWORD64 pc) {
  char module_name[MAX_PATH] = "?";
  HMODULE module = nullptr;
  DWORD64 module_offset = pc;
  if (::GetModuleHandleExA(
          GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
          reinterpret_cast<LPCSTR>(pc), &module)) {
    char path[MAX_PATH] = {};
    ::GetModuleFileNameA(module, path, MAX_PATH);
    const char* slash = strrchr(path, '\\');
    strncpy_s(module_name, slash ? slash + 1 : path, _TRUNCATE);
    module_offset = pc - reinterpret_cast<DWORD64>(module);
  } else {
    // Not in any loaded image: generated code (the app's Dart code).
    strncpy_s(module_name, "(dart code)", _TRUNCATE);
  }
  char symbol_buffer[sizeof(SYMBOL_INFO) + 256] = {};
  auto* symbol = reinterpret_cast<SYMBOL_INFO*>(symbol_buffer);
  symbol->SizeOfStruct = sizeof(SYMBOL_INFO);
  symbol->MaxNameLen = 255;
  DWORD64 displacement = 0;
  char line[512];
  if (module && ::SymFromAddr(process, pc, &displacement, symbol)) {
    snprintf(line, sizeof(line), "%s!%s+0x%llx", module_name, symbol->Name, displacement);
  } else {
    snprintf(line, sizeof(line), "%s+0x%llx", module_name, module_offset);
  }
  return line;
}

FILE* OpenLog() {
  PWSTR local = nullptr;
  FILE* out = nullptr;
  if (SUCCEEDED(::SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local))) {
    const std::wstring dir = std::wstring(local) + L"\\Auvy";
    ::SHCreateDirectoryExW(nullptr, dir.c_str(), nullptr);
    _wfopen_s(&out, (dir + L"\\hangs.log").c_str(), L"a");
  }
  ::CoTaskMemFree(local);
  return out;
}

void Watch(DWORD thread_id) {
  HANDLE thread = ::OpenThread(
      THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, thread_id);
  if (!thread) return;
  HANDLE process = ::GetCurrentProcess();
  ::SymSetOptions(SYMOPT_UNDNAME | SYMOPT_DEFERRED_LOADS);
  ::SymInitialize(process, ExeDirectory().c_str(), TRUE);

  for (;;) {
    ::Sleep(50);
    const ULONGLONG start = g_dispatch_start.load();
    if (start == 0 || ::GetTickCount64() - start < kThresholdMs) continue;

    // Stuck in one message: sample until it is handled (or for at most 15 s).
    const UINT message = g_message.load();
    // Dragging or resizing the window, or its system menu, runs Windows' own
    // loop inside that one message for as long as the mouse is held: expected,
    // not a hang.
    if (message == WM_NCLBUTTONDOWN || message == WM_NCRBUTTONDOWN ||
        message == WM_SYSCOMMAND) {
      while (g_dispatch_start.load() == start) ::Sleep(50);
      continue;
    }
    std::map<std::vector<DWORD64>, int> stacks;
    int samples = 0;
    while (g_dispatch_start.load() == start && ::GetTickCount64() - start < 15000) {
      DWORD64 pcs[kMaxFrames];
      const int count = CaptureStack(thread, pcs);
      if (count > 0) ++stacks[std::vector<DWORD64>(pcs, pcs + count)];
      ++samples;
      ::Sleep(25);
    }
    const ULONGLONG took = ::GetTickCount64() - start;

    std::vector<std::pair<int, const std::vector<DWORD64>*>> ranked;
    for (const auto& entry : stacks) ranked.emplace_back(entry.second, &entry.first);
    std::sort(ranked.begin(), ranked.end(),
              [](const auto& a, const auto& b) { return a.first > b.first; });

    std::string report = "HANG " + std::to_string(took) + "ms in one message (0x";
    char hex[16];
    snprintf(hex, sizeof(hex), "%04X", message);
    report += hex;
    report += ") on the window thread, " + std::to_string(samples) + " samples\n";
    for (size_t i = 0; i < ranked.size() && i < 3; ++i) {
      report += "  stack seen " + std::to_string(ranked[i].first) + "x:\n";
      // A run of the app's own Dart frames is one line: the Dart profiler
      // names those; what matters here is the native code around them.
      int dart_run = 0;
      for (const DWORD64 pc : *ranked[i].second) {
        const std::string frame = Describe(process, pc);
        if (frame.rfind("(dart code)", 0) == 0) {
          ++dart_run;
          continue;
        }
        if (dart_run > 0) {
          report += "    (" + std::to_string(dart_run) + " Dart frames)\n";
          dart_run = 0;
        }
        report += "    " + frame + "\n";
      }
      if (dart_run > 0) report += "    (" + std::to_string(dart_run) + " Dart frames)\n";
    }
    fputs(report.c_str(), stdout);
    fflush(stdout);
    if (FILE* log = OpenLog()) {
      fputs(report.c_str(), log);
      fclose(log);
    }
  }
}

}  // namespace

void StartHangReport() {
  if (::GetEnvironmentVariableW(L"AUVY_HANG_REPORT", nullptr, 0) == 0) return;
  g_enabled = true;
  std::thread(Watch, ::GetCurrentThreadId()).detach();
}

void HangReportDispatchBegin(const MSG& msg) {
  if (!g_enabled.load(std::memory_order_relaxed)) return;
  g_message.store(msg.message, std::memory_order_relaxed);
  g_dispatch_start.store(::GetTickCount64());
}

void HangReportDispatchEnd() {
  if (!g_enabled.load(std::memory_order_relaxed)) return;
  g_dispatch_start.store(0);
}
