#include "diagnostics.h"

#include <windows.h>
#include <dbghelp.h>
#include <dxgi1_4.h>
#include <processsnapshot.h>
#include <psapi.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <bit>
#include <cstdio>
#include <string_view>

#include "utils.h"

namespace diagnostics {
namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;
using WriteDump = decltype(&MiniDumpWriteDump);

struct Configuration {
  wchar_t directory[MAX_PATH];
  wchar_t summary[MAX_PATH];
  wchar_t dump[MAX_PATH];
  char run[21];
  WriteDump write_dump;
};

struct Crash {
  DWORD generation;
  DWORD thread;
  FILETIME time;
  ULONGLONG deadline;
  EXCEPTION_RECORD record;
  CONTEXT context;
};

SRWLOCK config_lock = SRWLOCK_INIT;
Configuration config{};
std::atomic<DWORD> enabled_generation{0};
std::atomic_flag reporting = ATOMIC_FLAG_INIT;
Crash crash{};
HANDLE requested = nullptr;
HANDLE completed = nullptr;
std::atomic<LPTOP_LEVEL_EXCEPTION_FILTER> previous_filter{nullptr};

bool IsArtifact(std::wstring_view name, std::wstring_view prefix,
                std::wstring_view suffix) {
  if (!name.starts_with(prefix) || !name.ends_with(suffix) ||
      name.size() <= prefix.size() + suffix.size()) {
    return false;
  }
  name.remove_prefix(prefix.size());
  name.remove_suffix(suffix.size());
  return name.size() <= 20 && name.find_first_not_of(L"0123456789") == name.npos;
}

bool RemoveArtifacts(const wchar_t* directory, bool include_summaries,
                     const wchar_t* keep = nullptr) {
  wchar_t path[MAX_PATH];
  if (swprintf_s(path, L"%s\\*", directory) < 0) return false;
  WIN32_FIND_DATAW entry{};
  HANDLE search = FindFirstFileW(path, &entry);
  if (search == INVALID_HANDLE_VALUE) return GetLastError() == ERROR_FILE_NOT_FOUND;
  bool success = true;
  do {
    if (entry.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) {
      continue;
    }
    const auto* name = entry.cFileName;
    if (IsArtifact(name, L"crash-", L".dmp") ||
        (include_summaries && IsArtifact(name, L"native-", L".json"))) {
      swprintf_s(path, L"%s\\%s", directory, name);
      if (keep && wcscmp(path, keep) == 0) continue;
      if (!DeleteFileW(path) && GetLastError() != ERROR_FILE_NOT_FOUND) {
        success = false;
      }
    }
  } while (FindNextFileW(search, &entry));
  success = success && GetLastError() == ERROR_NO_MORE_FILES;
  FindClose(search);
  return success;
}

void WriteSummary() {
  const auto address = crash.record.ExceptionAddress;
  MEMORY_BASIC_INFORMATION region{};
  char module[97] = "unknown";
  uintptr_t offset = 0;
  if (VirtualQuery(address, &region, sizeof(region)) && region.Type == MEM_IMAGE) {
    offset = reinterpret_cast<uintptr_t>(address) -
             reinterpret_cast<uintptr_t>(region.AllocationBase);
    wchar_t path[1024];
    const DWORD length = GetMappedFileNameW(GetCurrentProcess(), address, path,
                                             ARRAYSIZE(path));
    if (length && length < ARRAYSIZE(path)) {
      std::wstring_view name(path, length);
      name.remove_prefix(name.find_last_of(L"\\/") + 1);
      constexpr auto safe = L"abcdefghijklmnopqrstuvwxyz"
                            L"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-";
      if (!name.empty() && name.size() < sizeof(module) &&
          name.find_first_not_of(safe) == name.npos) {
        std::transform(name.begin(), name.end(), module,
                       [](wchar_t c) { return static_cast<char>(c); });
        module[name.size()] = '\0';
      }
    }
  }
  ULARGE_INTEGER ticks{};
  ticks.LowPart = crash.time.dwLowDateTime;
  ticks.HighPart = crash.time.dwHighDateTime;
  const auto milliseconds = ticks.QuadPart / 10000 - 11644473600000ULL;
  char json[384];
  const int length = sprintf_s(json,
      "{\"run\":\"%s\",\"time\":%llu,\"kind\":\"windows.exception\","
      "\"detail\":\"code=0x%08lX module=%s offset=0x%llX thread=%lu\"}",
      config.run, milliseconds, crash.record.ExceptionCode, module,
      static_cast<unsigned long long>(offset), crash.thread);
  if (length <= 0 || enabled_generation != crash.generation) return;
  HANDLE file = CreateFileW(config.summary, GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                            FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;
  DWORD written = 0;
  const auto size = static_cast<DWORD>(length);
  const bool success = WriteFile(file, json, size, &written, nullptr) && written == size;
  CloseHandle(file);
  if (!success || enabled_generation != crash.generation) DeleteFileW(config.summary);
}

bool DumpAllowed() {
  return enabled_generation == crash.generation && GetTickCount64() < crash.deadline;
}

BOOL CALLBACK CheckDump(PVOID, PMINIDUMP_CALLBACK_INPUT input,
                        PMINIDUMP_CALLBACK_OUTPUT output) {
  if (input->CallbackType == CancelCallback) {
    output->CheckCancel = TRUE;
    output->Cancel = !DumpAllowed();
  }
  return TRUE;
}

void WriteMinidump() {
  if (!config.write_dump || !DumpAllowed()) return;
  HANDLE file = CreateFileW(config.dump, GENERIC_WRITE | DELETE, 0, nullptr,
                            CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;
  FILE_DISPOSITION_INFO disposition{TRUE};
  if (SetFileInformationByHandle(file, FileDispositionInfo, &disposition,
                                 sizeof(disposition))) {
    EXCEPTION_POINTERS pointers{&crash.record, &crash.context};
    MINIDUMP_EXCEPTION_INFORMATION exception{crash.thread, &pointers, FALSE};
    MINIDUMP_CALLBACK_INFORMATION callback{CheckDump, nullptr};
    const auto flags = static_cast<MINIDUMP_TYPE>(MiniDumpFilterMemory |
        MiniDumpFilterModulePaths | MiniDumpWithoutOptionalData);
    if (config.write_dump(GetCurrentProcess(), GetCurrentProcessId(), file,
                          flags, &exception, nullptr, &callback) && DumpAllowed()) {
      disposition.DeleteFile = FALSE;
      if (SetFileInformationByHandle(file, FileDispositionInfo, &disposition,
                                     sizeof(disposition))) {
        if (CloseHandle(file) && DumpAllowed()) {
          RemoveArtifacts(config.directory, false, config.dump);
        }
        return;
      }
    }
  } else {
    CloseHandle(file);
    DeleteFileW(config.dump);
    return;
  }
  CloseHandle(file);
}

DWORD WINAPI ReportCrashes(void*) {
  while (WaitForSingleObject(requested, INFINITE) == WAIT_OBJECT_0) {
    if (TryAcquireSRWLockShared(&config_lock)) {
      if (enabled_generation == crash.generation) {
        WriteSummary();
        WriteMinidump();
      }
      ReleaseSRWLockShared(&config_lock);
    }
    SetEvent(completed);
  }
  return 0;
}

LONG WINAPI ExceptionFilter(EXCEPTION_POINTERS* pointers) {
  const DWORD generation = enabled_generation.load();
  if (generation && pointers && pointers->ExceptionRecord &&
      pointers->ContextRecord && !reporting.test_and_set()) {
    crash.generation = generation;
    crash.thread = GetCurrentThreadId();
    GetSystemTimeAsFileTime(&crash.time);
    crash.deadline = GetTickCount64() + 1200;
    crash.record = *pointers->ExceptionRecord;
    crash.record.ExceptionRecord = nullptr;
    crash.context = *pointers->ContextRecord;
    if (SetEvent(requested) && WaitForSingleObject(completed, 1500) == WAIT_OBJECT_0) {
      reporting.clear();
    }
  }
  const auto previous = previous_filter.load();
  return previous && previous != ExceptionFilter ? previous(pointers)
                                                 : EXCEPTION_CONTINUE_SEARCH;
}

bool InstallFilter() {
  if (requested) return true;
  requested = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  completed = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  HANDLE worker = requested && completed
                      ? CreateThread(nullptr, 0, ReportCrashes, nullptr, 0, nullptr)
                      : nullptr;
  if (!worker) {
    if (requested) CloseHandle(requested);
    if (completed) CloseHandle(completed);
    requested = completed = nullptr;
    return false;
  }
  CloseHandle(worker);
  previous_filter = SetUnhandledExceptionFilter(ExceptionFilter);
  return true;
}

WriteDump LoadDumpWriter() {
  static const HMODULE library = LoadLibraryExW(
      L"dbghelp.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
  return library ? std::bit_cast<WriteDump>(GetProcAddress(library, "MiniDumpWriteDump"))
                 : nullptr;
}

bool ConfigureLocked(std::wstring& directory, const std::string& run, bool enabled,
                     bool clear, bool allow_dump) {
  config = {};
  if (!enabled && !clear) return true;
  std::replace(directory.begin(), directory.end(), L'/', L'\\');
  while (directory.ends_with(L'\\')) directory.pop_back();
  if (directory.size() < 4 || directory.size() + 34 > MAX_PATH ||
      directory.substr(1, 2) != L":\\" || directory.find(L':', 2) != directory.npos ||
      directory.find(L'\0') != directory.npos || run.empty() || run.size() > 20 ||
      run.find_first_not_of("0123456789") != run.npos) {
    return false;
  }
  if (GetDriveTypeW(directory.substr(0, 3).c_str()) != DRIVE_FIXED ||
      !GetFullPathNameW(directory.c_str(), MAX_PATH, config.directory, nullptr) ||
      directory != config.directory) {
    return false;
  }
  if (enabled) CreateDirectoryW(config.directory, nullptr);
  const DWORD attributes = GetFileAttributesW(config.directory);
  if (attributes == INVALID_FILE_ATTRIBUTES) {
    const DWORD error = GetLastError();
    return !enabled && (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND);
  }
  if (!(attributes & FILE_ATTRIBUTE_DIRECTORY) || (attributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
    return false;
  }
  if (clear && !RemoveArtifacts(config.directory, true)) return false;
  if (!enabled) return true;
  if (allow_dump) {
    config.write_dump = LoadDumpWriter();
    if (!config.write_dump) return false;
  }
  strcpy_s(config.run, run.c_str());
  swprintf_s(config.summary, L"%s\\native-%S.json", config.directory, config.run);
  swprintf_s(config.dump, L"%s\\crash-%S.dmp", config.directory, config.run);
  return InstallFilter();
}

}

bool Configure(std::wstring directory, const std::string& run, bool enabled,
               bool clear, bool allow_dump) {
  enabled_generation = 0;
  if (!TryAcquireSRWLockExclusive(&config_lock)) return false;
  const bool success = ConfigureLocked(directory, run, enabled, clear, allow_dump);
  static DWORD generation = 0;
  if (success && enabled) enabled_generation = ++generation;
  ReleaseSRWLockExclusive(&config_lock);
  return success;
}

flutter::EncodableMap Environment(IDXGIAdapter* adapter) {
  EncodableMap values;
  if (!enabled_generation) return values;
  wchar_t cpu[160]{};
  DWORD size = sizeof(cpu);
  if (RegGetValueW(HKEY_LOCAL_MACHINE,
                   L"HARDWARE\\DESCRIPTION\\System\\CentralProcessor\\0",
                   L"ProcessorNameString", RRF_RT_REG_SZ, nullptr, cpu, &size) == ERROR_SUCCESS) {
    values[EncodableValue("cpu")] = EncodableValue(Utf8FromUtf16(cpu));
  }
  using GetVersion = LONG(WINAPI*)(OSVERSIONINFOW*);
  const HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
  const auto version = ntdll ? std::bit_cast<GetVersion>(
                                   GetProcAddress(ntdll, "RtlGetVersion"))
                             : nullptr;
  OSVERSIONINFOW os{};
  os.dwOSVersionInfoSize = sizeof(os);
  if (version && version(&os) == 0) {
    values[EncodableValue("osVersion")] = EncodableValue(
        "Windows " + std::to_string(os.dwMajorVersion) + "." +
        std::to_string(os.dwMinorVersion) + "." + std::to_string(os.dwBuildNumber));
  }
  DXGI_ADAPTER_DESC desc{};
  if (adapter && SUCCEEDED(adapter->GetDesc(&desc))) {
    values[EncodableValue("gpu")] = EncodableValue(Utf8FromUtf16(desc.Description));
  }
  MEMORYSTATUSEX memory{};
  memory.dwLength = sizeof(memory);
  if (GlobalMemoryStatusEx(&memory)) {
    values[EncodableValue("totalMemoryKB")] = EncodableValue(
        static_cast<int64_t>(memory.ullTotalPhys / 1024));
  }
  return values;
}

flutter::EncodableMap Resources(IDXGIAdapter* adapter) {
  EncodableMap values;
  if (!enabled_generation) return values;
  HANDLE process = GetCurrentProcess();
  PROCESS_MEMORY_COUNTERS counters{};
  if (GetProcessMemoryInfo(process, &counters, sizeof(counters))) {
    values[EncodableValue("rssKB")] = EncodableValue(
        static_cast<int64_t>(counters.WorkingSetSize / 1024));
  }
  MEMORYSTATUSEX memory{};
  memory.dwLength = sizeof(memory);
  if (GlobalMemoryStatusEx(&memory)) {
    values[EncodableValue("availableMemoryKB")] = EncodableValue(
        static_cast<int64_t>(memory.ullAvailPhys / 1024));
  }
  DWORD handles = 0;
  if (GetProcessHandleCount(process, &handles)) {
    values[EncodableValue("handles")] = EncodableValue(static_cast<int64_t>(handles));
  }
  HPSS snapshot = nullptr;
  if (PssCaptureSnapshot(process, PSS_CAPTURE_THREADS, 0, &snapshot) == ERROR_SUCCESS) {
    PSS_THREAD_INFORMATION threads{};
    if (PssQuerySnapshot(snapshot, PSS_QUERY_THREAD_INFORMATION, &threads,
                         sizeof(threads)) == ERROR_SUCCESS) {
      values[EncodableValue("threads")] = EncodableValue(
          static_cast<int64_t>(threads.ThreadsCaptured));
    }
    PssFreeSnapshot(process, snapshot);
  }
  Microsoft::WRL::ComPtr<IDXGIAdapter3> gpu;
  DXGI_QUERY_VIDEO_MEMORY_INFO usage{};
  if (adapter && SUCCEEDED(adapter->QueryInterface(IID_PPV_ARGS(&gpu))) &&
      SUCCEEDED(gpu->QueryVideoMemoryInfo(0, DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &usage))) {
    values[EncodableValue("gpuMemoryKB")] = EncodableValue(
        static_cast<int64_t>(usage.CurrentUsage / 1024));
  }
  return values;
}

}
