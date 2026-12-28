#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <shobjidl.h>
#include <wrl/client.h>

#include <chrono>
#include <memory>
#include <string>

#include "media_controls.h"
#include "mini_edge_snap.h"
#include "network_changes.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  class ChildResizeDeferScope;

  void SetFullScreen(bool enabled);
  void SyncChildSize();
  bool ResizeChildView(int left, int top, int width, int height);
  void ScheduleResizeRecovery();
  void CancelResizeRecovery();
  void RecoverStaleSurface();
  void EnterMiniWindow(double aspect, const flutter::EncodableMap& args);
  flutter::EncodableValue ExitMiniWindow();
  void SetMiniPassthrough(bool enabled);
  void AddTrayIcon(const std::wstring& hint_title = {},
                   const std::wstring& hint_body = {});
  void RemoveTrayIcon();
  void ShowTrayMenu();
  void KeepVideoAspect(WPARAM edge, RECT* frame);
  flutter::EncodableValue WindowFrame();
  bool SetWindowFrame(const flutter::EncodableMap& args);
  void ApplyMinimumTrackSize(HWND window, MINMAXINFO* info) const;
  bool SetBossKey(const flutter::EncodableMap* args);
  void ToggleHidden();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> device_channel_;
  std::unique_ptr<NetworkChanges> network_changes_;
  std::unique_ptr<MediaControls> media_controls_;
  Microsoft::WRL::ComPtr<ITaskbarList2> taskbar_;
  bool fullscreen_ = false;
  bool restore_maximized_ = false;
  double minimum_width_ = 0;
  double minimum_height_ = 0;
  double portrait_aspect_ = 0;
  int child_resize_defer_depth_ = 0;
  bool deferred_child_resize_ = false;
  bool in_size_move_ = false;
  bool size_move_sizing_notified_ = false;
  bool size_move_moving_notified_ = false;
  bool has_resize_timeout_ = false;
  std::chrono::steady_clock::time_point last_resize_timeout_{};
  bool resize_recovery_pending_ = false;
  int resize_recovery_attempts_ = 0;
  WINDOWPLACEMENT placement_before_fullscreen_{};
  bool mini_ = false;
  bool mini_always_on_top_ = true;
  bool mini_passthrough_ = false;
  bool mini_had_layered_ = false;
  bool mini_taskbar_hidden_ = false;
  bool tray_added_ = false;
  bool tray_menu_open_ = false;
  UINT taskbar_created_message_ = 0;
  std::wstring tray_passthrough_label_ = L"鼠标穿透";
  std::wstring tray_exit_label_ = L"退出小窗";
  bool fullscreen_before_mini_ = false;
  double mini_aspect_ = 16.0 / 9.0;
  LONG style_before_mini_ = 0;
  WINDOWPLACEMENT placement_before_mini_{};
  mini_edge_snap::Controller edge_snap_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
