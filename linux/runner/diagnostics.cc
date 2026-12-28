#include "diagnostics.h"

#include <dirent.h>
#include <gdk/gdk.h>
#include <limits.h>

#include <algorithm>
#include <fstream>
#include <string>

#include "process_exit.h"

namespace {

char environment_tag;

struct Diagnostics {
  GCancellable* active = nullptr;
  ExitQuery exit = {};

  void reset() {
    if (active) g_cancellable_cancel(active);
    g_clear_object(&active);
    exit = {};
  }

  ~Diagnostics() { reset(); }
};

FlValue* argument(FlValue* args, const char* key, FlValueType type) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return nullptr;
  FlValue* value = fl_value_lookup_string(args, key);
  return value && fl_value_get_type(value) == type ? value : nullptr;
}

int64_t run_time(FlValue* args, const char* key) {
  FlValue* value = argument(args, key, FL_VALUE_TYPE_STRING);
  gint64 time = 0;
  if (value) {
    g_ascii_string_to_signed(fl_value_get_string(value), 10, 1, G_MAXINT64,
                             &time, nullptr);
  }
  return time;
}

int previous_pid(FlValue* args) {
  FlValue* value = argument(args, "previousPid", FL_VALUE_TYPE_INT);
  const int64_t pid = value ? fl_value_get_int(value) : 0;
  return pid > 0 && pid <= INT_MAX ? static_cast<int>(pid) : 0;
}

bool configure(Diagnostics* state, FlValue* args) {
  state->reset();
  FlValue* enabled = argument(args, "enabled", FL_VALUE_TYPE_BOOL);
  FlValue* clear = argument(args, "clear", FL_VALUE_TYPE_BOOL);
  if (!enabled || !clear) return false;
  if (!fl_value_get_bool(enabled)) return true;
  const int64_t run = run_time(args, "run");
  if (run <= 0) return false;
  state->active = g_cancellable_new();
  if (!fl_value_get_bool(clear)) {
    state->exit = {run_time(args, "previousRun"), run, previous_pid(args)};
  }
  return true;
}

std::string proc_field(const char* path, const char* key) {
  std::ifstream file(path);
  std::string line;
  while (std::getline(file, line)) {
    const auto colon = line.find(':');
    if (colon == std::string::npos) continue;
    std::string name = line.substr(0, colon);
    name.erase(name.find_last_not_of(" \t") + 1);
    if (name != key) continue;
    const auto start = line.find_first_not_of(" \t", colon + 1);
    if (start != std::string::npos) return line.substr(start);
  }
  return {};
}

void add_number(FlValue* map, const char* field, const char* path,
                const char* key) {
  const std::string text = proc_field(path, key);
  gint64 value = 0;
  if (g_ascii_string_to_signed(text.substr(0, text.find(' ')).c_str(), 10, 0,
                               G_MAXINT64, &value, nullptr)) {
    fl_value_set_string_take(map, field, fl_value_new_int(value));
  }
}

void add_text(FlValue* map, const char* field, const std::string& text) {
  if (!text.empty() && text.size() <= 160 &&
      std::all_of(text.begin(), text.end(),
                  [](char c) { return g_ascii_isprint(c); })) {
    fl_value_set_string_take(map, field, fl_value_new_string(text.c_str()));
  }
}

std::string pci_id(const std::string& path) {
  std::string id;
  std::ifstream(path) >> id;
  if (id.size() != 6 || id.compare(0, 2, "0x") != 0 ||
      id.find_first_not_of("0123456789abcdefABCDEF", 2) != std::string::npos) {
    return {};
  }
  return id.substr(2);
}

FlValue* environment() {
  FlValue* map = fl_value_new_map();
  add_number(map, "totalMemoryKB", "/proc/meminfo", "MemTotal");
  add_text(map, "cpu", proc_field("/proc/cpuinfo", "model name"));
  std::string release;
  std::ifstream("/proc/sys/kernel/osrelease") >> release;
  release = release.substr(0, release.find_first_not_of("0123456789."));
  if (!release.empty()) add_text(map, "osVersion", "Linux " + release);

  std::string gpu;
  for (int i = 0; i < 16; ++i) {
    const auto path = "/sys/class/drm/card" + std::to_string(i) + "/device/";
    const auto vendor = pci_id(path + "vendor");
    if (vendor.empty()) continue;
    const auto device = pci_id(path + "device");
    if (device.empty()) continue;
    if (!gpu.empty()) gpu += ", ";
    gpu += vendor + ":" + device;
  }
  add_text(map, "gpu", gpu);
  return map;
}

FlValue* resources() {
  FlValue* map = fl_value_new_map();
  add_number(map, "rssKB", "/proc/self/status", "VmRSS");
  add_number(map, "threads", "/proc/self/status", "Threads");
  add_number(map, "availableMemoryKB", "/proc/meminfo", "MemAvailable");
  DIR* directory = opendir("/proc/self/fd");
  if (directory) {
    int64_t count = 0;
    while (const auto* entry = readdir(directory)) {
      if (g_ascii_isdigit(entry->d_name[0])) ++count;
    }
    closedir(directory);
    if (count > 0) {
      fl_value_set_string_take(map, "handles", fl_value_new_int(count - 1));
    }
  }
  return map;
}

FlValue* exit_report(const ExitQuery& query) {
  const auto result = last_signal_exit(query);
  if (!result.signal) return nullptr;
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "time", fl_value_new_int(result.time_ms));
  add_text(map, "kind", "linux.signal");
  add_text(map, "detail",
           "signal=" + std::to_string(result.signal) +
               " pid=" + std::to_string(query.pid));
  return map;
}

void collect(GTask* task, gpointer, gpointer data, GCancellable*) {
  if (g_task_return_error_if_cancelled(task)) return;
  FlValue* result = nullptr;
  if (data) {
    result = exit_report(*static_cast<ExitQuery*>(data));
  } else if (g_task_get_source_tag(task) == &environment_tag) {
    result = environment();
  } else {
    result = resources();
  }
  g_task_return_pointer(task, result, [](gpointer value) {
    if (value) fl_value_unref(static_cast<FlValue*>(value));
  });
}

void respond(GObject* source, GAsyncResult* async_result, gpointer) {
  GTask* task = G_TASK(async_result);
  g_autoptr(FlValue) result =
      static_cast<FlValue*>(g_task_propagate_pointer(task, nullptr));
  if (result && g_task_get_source_tag(task) == &environment_tag) {
    GdkDisplay* display = gdk_display_get_default();
    const std::string type = display ? G_OBJECT_TYPE_NAME(display) : "";
    if (type == "GdkWaylandDisplay") {
      add_text(result, "displayServer", "Wayland");
    } else if (type == "GdkX11Display") {
      add_text(result, "displayServer", "X11");
    }
  }
  fl_method_call_respond_success(FL_METHOD_CALL(source), result, nullptr);
}

void handle_call(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  auto* state = static_cast<Diagnostics*>(data);
  const std::string method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlValue) result = nullptr;
  if (method == "diagnosticPing") {
    result = fl_value_new_bool(true);
  } else if (method == "configureDiagnostics") {
    result = fl_value_new_bool(configure(state, args));
  } else if (method == "getDiagnosticEnvironment" ||
             method == "getDiagnosticResources" ||
             method == "getLastProcessExit") {
    const bool exit = method == "getLastProcessExit";
    if (state->active &&
        (!exit ||
         (state->exit.pid > 0 && state->exit.pid == previous_pid(args) &&
          state->exit.previous_run == run_time(args, "previousRun")))) {
      g_autoptr(GTask) task = g_task_new(call, state->active, respond, nullptr);
      if (exit) {
        g_task_set_task_data(
            task, new ExitQuery(state->exit),
            [](gpointer item) { delete static_cast<ExitQuery*>(item); });
      } else if (method == "getDiagnosticEnvironment") {
        g_task_set_source_tag(task, &environment_tag);
      }
      g_task_run_in_thread(task, collect);
      return;
    }
    if (!exit) result = fl_value_new_map();
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, result, nullptr);
}

}

void register_diagnostics(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel =
      fl_method_channel_new(messenger, "duanju/device", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      channel, handle_call, new Diagnostics(),
      [](gpointer data) { delete static_cast<Diagnostics*>(data); });
}
