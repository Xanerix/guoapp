#ifndef RUNNER_NETWORK_CHANGES_H_
#define RUNNER_NETWORK_CHANGES_H_

#include <windows.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <atomic>
#include <memory>

class NetworkChanges {
 public:
  static constexpr UINT kChangeMessage = WM_APP + 0x49;

  NetworkChanges(HWND window, flutter::BinaryMessenger* messenger);
  ~NetworkChanges();

  void HandleChange();

 private:
  struct State;
  static std::unique_ptr<State> ReadState();
  void ScheduleCheck();

  HWND window_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
  std::unique_ptr<State> state_;
  std::atomic<bool> pending_{false};
  HANDLE route_notification_ = nullptr;
  HANDLE interface_notification_ = nullptr;
  HANDLE address_notification_ = nullptr;
};

#endif
