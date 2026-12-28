#include "process_exit.h"

#include <dlfcn.h>
#include <limits.h>
#include <signal.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <fstream>
#include <memory>
#include <string>

namespace {

struct sd_journal;

std::string executable_path() {
  char path[PATH_MAX];
  const ssize_t size = readlink("/proc/self/exe", path, sizeof(path));
  if (size <= 0 || size == PATH_MAX) return {};
  return std::string(path, size);
}

std::string executable_identity(std::string path) {
  const std::string suffix = "/usr/bin/guoapp";
  const size_t mount = path.rfind("/.mount_");
  if (mount != std::string::npos &&
      path.size() > mount + 8 + 6 + suffix.size()) {
    const size_t end = path.size() - suffix.size();
    if (path.compare(end, suffix.size(), suffix) == 0 &&
        path.find('/', mount + 1) == end) {
      path.erase(end - 6, 6);
    }
  }
  return path;
}

std::string boot_id() {
  std::string id;
  std::ifstream("/proc/sys/kernel/random/boot_id") >> id;
  id.erase(std::remove(id.begin(), id.end(), '-'), id.end());
  return id.size() == 32 ? id : std::string();
}

int64_t number(const std::string& value) {
  if (value.empty() || value.size() > 18 ||
      value.find_first_not_of("0123456789") != std::string::npos) {
    return 0;
  }
  return std::stoll(value);
}

}

SignalExit last_signal_exit(const ExitQuery& query) {
  if (query.pid <= 0 || query.pid == getpid() || query.previous_run <= 0 ||
      query.previous_run >= query.current_run) {
    return {};
  }
  timespec uptime = {};
  if (clock_gettime(CLOCK_BOOTTIME, &uptime) != 0 ||
      query.previous_run / 1000000 < time(nullptr) - uptime.tv_sec - 1) {
    return {};
  }
  const auto boot = boot_id();
  const auto exe = executable_path();
  if (boot.empty() || exe.empty()) return {};

  std::unique_ptr<void, int (*)(void*)> library(
      dlopen("libsystemd.so.0", RTLD_NOW | RTLD_LOCAL), dlclose);
  if (!library) return {};
  const auto open = reinterpret_cast<int (*)(sd_journal**, int)>(
      dlsym(library.get(), "sd_journal_open"));
  const auto close = reinterpret_cast<void (*)(sd_journal*)>(
      dlsym(library.get(), "sd_journal_close"));
  const auto match =
      reinterpret_cast<int (*)(sd_journal*, const void*, size_t)>(
          dlsym(library.get(), "sd_journal_add_match"));
  const auto seek = reinterpret_cast<int (*)(sd_journal*, uint64_t)>(
      dlsym(library.get(), "sd_journal_seek_realtime_usec"));
  const auto next = reinterpret_cast<int (*)(sd_journal*)>(
      dlsym(library.get(), "sd_journal_next"));
  const auto get = reinterpret_cast<int (*)(sd_journal*, const char*,
                                            const void**, size_t*)>(
      dlsym(library.get(), "sd_journal_get_data"));
  if (!open || !close || !match || !seek || !next || !get) return {};

  constexpr int kJournalLocalOnly = 1;
  sd_journal* journal = nullptr;
  if (open(&journal, kJournalLocalOnly) < 0) return {};
  std::unique_ptr<sd_journal, decltype(close)> owner(journal, close);
  const auto filter = [&](const std::string& condition) {
    return match(journal, condition.data(), condition.size()) >= 0;
  };
  if (!filter("MESSAGE_ID=fc2e22bc6ee647b6b90729ab34a250b1") ||
      !filter("_BOOT_ID=" + boot) ||
      !filter("COREDUMP_UID=" + std::to_string(getuid())) ||
      !filter("COREDUMP_PID=" + std::to_string(query.pid)) ||
      seek(journal, query.previous_run) < 0 || next(journal) <= 0) {
    return {};
  }
  const auto field = [&](const std::string& key) -> std::string {
    const void* data = nullptr;
    size_t length = 0;
    if (get(journal, key.c_str(), &data, &length) < 0 ||
        length <= key.size() + 1 || length > PATH_MAX + key.size()) {
      return {};
    }
    return std::string(static_cast<const char*>(data) + key.size() + 1,
                       length - key.size() - 1);
  };
  const int64_t time = number(field("COREDUMP_TIMESTAMP"));
  const int64_t signal = number(field("COREDUMP_SIGNAL"));
  if (time < query.previous_run || time >= query.current_run || signal <= 0 ||
      signal >= NSIG ||
      executable_identity(field("COREDUMP_EXE")) != executable_identity(exe)) {
    return {};
  }
  return {time / 1000, static_cast<int>(signal)};
}
