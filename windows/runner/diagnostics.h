#ifndef RUNNER_DIAGNOSTICS_H_
#define RUNNER_DIAGNOSTICS_H_

#include <flutter/encodable_value.h>

#include <string>

struct IDXGIAdapter;

namespace diagnostics {

bool Configure(std::wstring directory, const std::string& run, bool enabled,
               bool clear, bool allow_dump);
flutter::EncodableMap Environment(IDXGIAdapter* adapter);
flutter::EncodableMap Resources(IDXGIAdapter* adapter);

}

#endif
