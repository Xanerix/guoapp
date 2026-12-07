// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#ifndef VIDEO_OUTPUT_H_
#define VIDEO_OUTPUT_H_

#include <atomic>
#include <functional>
#include <future>
#include <memory>
#include <mutex>
#include <optional>
#include <unordered_map>
#include <utility>

#include <client.h>
#include <render.h>
#include <render_d3d11.h>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include "d3d11_surface_manager.h"
#include "thread_pool.h"

typedef struct _VideoOutputConfiguration {
  std::optional<int64_t> width;
  std::optional<int64_t> height;
  bool enable_hardware_acceleration;

  _VideoOutputConfiguration(std::optional<int64_t> width = std::nullopt,
                            std::optional<int64_t> height = std::nullopt,
                            bool enable_hardware_acceleration = true)
      : width(width),
        height(height),
        enable_hardware_acceleration(enable_hardware_acceleration) {}
} VideoOutputConfiguration;

class VideoOutput {
 public:
  int64_t texture_id() const { return texture_id_.load(); }
  int64_t width() const;
  int64_t height() const;

  VideoOutput(int64_t handle,
              VideoOutputConfiguration configuration,
              flutter::PluginRegistrarWindows* registrar,
              ThreadPool* thread_pool_ref);

  ~VideoOutput();

  void SetTextureUpdateCallback(
      std::function<void(int64_t, int64_t, int64_t)> callback);

  void SetSize(std::optional<int64_t> width, std::optional<int64_t> height);

 private:
  struct GpuTextureEntry {
    Microsoft::WRL::ComPtr<ID3D11Device> device;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> shared_texture;
    std::unique_ptr<FlutterDesktopGpuSurfaceDescriptor> descriptor;
  };

  struct SwTextureEntry {
    std::shared_ptr<uint8_t[]> pixel_buffer;
    std::unique_ptr<FlutterDesktopPixelBuffer> descriptor;
  };

  struct TextureState {
    std::mutex mutex;
    bool destroyed = false;
    std::unordered_map<int64_t, std::unique_ptr<flutter::TextureVariant>>
        texture_variants;
    std::unordered_map<int64_t, GpuTextureEntry> textures;
    std::unordered_map<int64_t, SwTextureEntry> pixel_buffer_textures;
    std::shared_ptr<D3D11SurfaceManager> surface_manager;
    std::shared_ptr<uint8_t[]> pixel_buffer;
  };

  static constexpr int32_t kMaxHwRecoveryAttempts = 3;
  static constexpr int32_t kMaxConsecutiveHwRenderErrors = 5;

  static void EraseTextureEntry(const std::shared_ptr<TextureState>& state,
                                int64_t id);
  static void ClampSoftwareSize(int64_t& width, int64_t& height);

  std::shared_ptr<D3D11SurfaceManager> GetSurfaceManager() const;
  std::shared_ptr<uint8_t[]> GetPixelBuffer() const;

  bool InitHardware(int64_t width, int64_t height);
  bool InitSoftware(int64_t width, int64_t height);
  void DestroyRenderContext();
  bool RecoverFromDeviceLoss(int64_t required_width, int64_t required_height);
  void UnregisterTextureAsync(int64_t id);

  void NotifyRender();
  void Render();
  void CheckAndResize();
  bool Resize(int64_t required_width, int64_t required_height);
  std::pair<int64_t, int64_t> GetVideoSize();

  std::optional<int64_t> height_ = std::nullopt;
  std::optional<int64_t> width_ = std::nullopt;
  VideoOutputConfiguration configuration_ = VideoOutputConfiguration{};

  mpv_handle* handle_ = nullptr;
  mpv_render_context* render_context_ = nullptr;
  std::atomic<int64_t> texture_id_{0};
  flutter::PluginRegistrarWindows* registrar_ = nullptr;
  ThreadPool* thread_pool_ref_ = nullptr;
  std::atomic<bool> destroyed_{false};
  bool in_recovery_ = false;
  int32_t hw_recovery_attempts_ = 0;
  int32_t successful_hw_renders_ = 0;
  int32_t consecutive_hw_render_errors_ = 0;

  std::shared_ptr<TextureState> state_ = std::make_shared<TextureState>();

  std::function<void(int64_t, int64_t, int64_t)> texture_update_callback_ =
      [](int64_t, int64_t, int64_t) {};
};

#endif  // VIDEO_OUTPUT_H_
