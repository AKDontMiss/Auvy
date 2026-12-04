#include "crash_report.h"

// clang-format off
#include <windows.h>
#include <dbghelp.h>
#include <shlobj.h>
// clang-format on

#include <cstdio>
#include <exception>
#include <string>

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

constexpr DWORD kCppException = 0xE06D7363;  // 'msc' | 0xE0000000

std::wstring CrashDir() {
  PWSTR local = nullptr;
  std::wstring dir;
  if (SUCCEEDED(::SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local))) {
    dir = std::wstring(local) + L"\\Auvy\\crashes";
  }
  ::CoTaskMemFree(local);
  return dir;
}

// The MSVC structures that describe a thrown C++ object (x64: offsets are
// relative to the throwing module's image base, passed as the 4th parameter).
struct TypeDescriptor {
  const void* vftable;
  void* spare;
  char name[1];
};
struct PMD {
  int mdisp;
  int pdisp;
  int vdisp;
};
struct CatchableType {
  unsigned int properties;
  int type;  // -> TypeDescriptor
  PMD this_displacement;
  int size;
  int copy_function;
};
struct CatchableTypeArray {
  int count;
  int types[1];  // -> CatchableType
};
struct ThrowInfo {
  unsigned int attributes;
  int unwind;
  int forward_compat;
  int catchable_types;  // -> CatchableTypeArray
};

// The thrown object's type names (most derived first) and, when it is a
// std::exception, what() says.
void DescribeCppException(const EXCEPTION_RECORD* record, FILE* out) {
  if (record->NumberParameters < 4) return;
  const auto* info = reinterpret_cast<const ThrowInfo*>(record->ExceptionInformation[2]);
  const auto base = static_cast<uintptr_t>(record->ExceptionInformation[3]);
  if (!info || !base) return;
  __try {
    const auto* types =
        reinterpret_cast<const CatchableTypeArray*>(base + info->catchable_types);
    for (int i = 0; i < types->count; ++i) {
      const auto* type = reinterpret_cast<const CatchableType*>(base + types->types[i]);
      const auto* descriptor = reinterpret_cast<const TypeDescriptor*>(base + type->type);
      // Log only the C++ exception type name, never e->what(), which can carry
      // HTTP/Firebase/WebView2 URLs, cookies, or local paths in plaintext.
      fprintf(out, "  thrown type: %s\n", descriptor->name);
    }
  } __except (EXCEPTION_EXECUTE_HANDLER) {
    fprintf(out, "  (the thrown object could not be read)\n");
  }
}

void WriteStack(CONTEXT context, FILE* out) {
  HANDLE process = ::GetCurrentProcess();
  HANDLE thread = ::GetCurrentThread();
  ::SymSetOptions(SYMOPT_UNDNAME | SYMOPT_DEFERRED_LOADS | SYMOPT_LOAD_LINES);
  ::SymInitialize(process, ExeDirectory().c_str(), TRUE);

  STACKFRAME64 frame = {};
  frame.AddrPC.Offset = context.Rip;
  frame.AddrPC.Mode = AddrModeFlat;
  frame.AddrFrame.Offset = context.Rbp;
  frame.AddrFrame.Mode = AddrModeFlat;
  frame.AddrStack.Offset = context.Rsp;
  frame.AddrStack.Mode = AddrModeFlat;

  char symbol_buffer[sizeof(SYMBOL_INFO) + 512] = {};
  auto* symbol = reinterpret_cast<SYMBOL_INFO*>(symbol_buffer);
  for (int i = 0; i < 48; ++i) {
    if (!::StackWalk64(IMAGE_FILE_MACHINE_AMD64, process, thread, &frame, &context, nullptr,
                       ::SymFunctionTableAccess64, ::SymGetModuleBase64, nullptr) ||
        frame.AddrPC.Offset == 0) {
      break;
    }
    const DWORD64 pc = frame.AddrPC.Offset;
    char module_name[MAX_PATH] = "?";
    HMODULE module = nullptr;
    DWORD64 module_offset = 0;
    if (::GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                 GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                             reinterpret_cast<LPCSTR>(pc), &module)) {
      char path[MAX_PATH] = {};
      ::GetModuleFileNameA(module, path, MAX_PATH);
      const char* slash = strrchr(path, '\\');
      strncpy_s(module_name, slash ? slash + 1 : path, _TRUNCATE);
      module_offset = pc - reinterpret_cast<DWORD64>(module);
    }
    symbol->SizeOfStruct = sizeof(SYMBOL_INFO);
    symbol->MaxNameLen = 511;
    DWORD64 displacement = 0;
    if (::SymFromAddr(process, pc, &displacement, symbol)) {
      fprintf(out, "  #%02d %s!%s+0x%llx\n", i, module_name, symbol->Name, displacement);
    } else {
      fprintf(out, "  #%02d %s+0x%llx\n", i, module_name, module_offset);
    }
  }
  ::SymCleanup(process);
}

LONG WINAPI OnUnhandledException(EXCEPTION_POINTERS* pointers) {
  static volatile LONG reporting = 0;
  if (::InterlockedExchange(&reporting, 1) != 0) return EXCEPTION_CONTINUE_SEARCH;

  const std::wstring dir = CrashDir();
  if (dir.empty()) return EXCEPTION_CONTINUE_SEARCH;
  ::SHCreateDirectoryExW(nullptr, dir.c_str(), nullptr);
  SYSTEMTIME now;
  ::GetLocalTime(&now);
  wchar_t stem[64];
  swprintf_s(stem, L"\\crash-%04d%02d%02d-%02d%02d%02d", now.wYear, now.wMonth, now.wDay,
             now.wHour, now.wMinute, now.wSecond);
  const std::wstring base = dir + stem;

  FILE* out = nullptr;
  if (_wfopen_s(&out, (base + L".txt").c_str(), L"w") == 0 && out) {
    const EXCEPTION_RECORD* record = pointers->ExceptionRecord;
    fprintf(out, "Auvy native crash\n");
    fprintf(out, "exception code: 0x%08lX at %p\n", record->ExceptionCode,
            record->ExceptionAddress);
    fprintf(out, "thread: %lu\n", ::GetCurrentThreadId());
    if (record->ExceptionCode == kCppException) DescribeCppException(record, out);
    fprintf(out, "stack:\n");
    WriteStack(*pointers->ContextRecord, out);
    fclose(out);
  }

  // Only write raw thread-stack minidumps when explicitly opted in via
  // AUVY_CRASH_DUMP=1 so Release crashes never persist live session cookies or
  // tokens from native thread stacks to disk.
  wchar_t want_dump[8] = {};
  if (::GetEnvironmentVariableW(L"AUVY_CRASH_DUMP", want_dump, 8) > 0 &&
      want_dump[0] == L'1') {
    HANDLE dump = ::CreateFileW((base + L".dmp").c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                                FILE_ATTRIBUTE_NORMAL, nullptr);
    if (dump != INVALID_HANDLE_VALUE) {
      MINIDUMP_EXCEPTION_INFORMATION info = {};
      info.ThreadId = ::GetCurrentThreadId();
      info.ExceptionPointers = pointers;
      info.ClientPointers = FALSE;
      ::MiniDumpWriteDump(::GetCurrentProcess(), ::GetCurrentProcessId(), dump,
                          MiniDumpWithThreadInfo, &info, nullptr, nullptr);
      ::CloseHandle(dump);
    }
  }
  // Windows' own handling (its error report) still runs.
  return EXCEPTION_CONTINUE_SEARCH;
}

}  // namespace

void InstallCrashReport() { ::SetUnhandledExceptionFilter(OnUnhandledException); }
