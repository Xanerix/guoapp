// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "video_output.h"

#include <algorithm>
#include <cstring>
#include <exception>
#include <iostream>

#define SW_RENDERING_MAX_WIDTH 1920
#define SW_RENDERING_MAX_HEIGHT 1080
#define SW_RENDERING_PIXEL_BUFFER_SIZE \
  (SW_RENDERING_MAX_WIDTH) * (SW_RENDERING_MAX_HEIGHT) * (4)

int64_t VideoOutput::width() const {
  auto id = texture_id_.load();
  std::lock_guard<std::mutex> lock(state_->mutex);
  if (state_->surface_manager != nullptr && id != 0) {
    return state_->surface_manager->width();
  }
  if (state_->pixel_buffer != nullptr && id != 0) {
    auto it = state_->pixel_buffer_textures.find(id);
    if (it != state_->pixel_buffer_textures.end() &&
        it->second.descriptor != nullptr) {
      return static_cast<int64_t>(it->second.descriptor->width);
    }
  }
  return width_.value_or(1);
}

int64_t VideoOutput::height() const {
  auto id = texture_id_.load();
  std::lock_guard<std::mutex> lock(state_->mutex);
  if (state_->surface_manager != nullptr && id != 0) {
    return state_->surface_manager->height();
  }
  if (state_->pixel_buffer != nullptr && id != 0) {
    auto it = state_->pixel_buffer_textures.find(id);
    if (it != state_->pixel_buffer_textures.end() &&
        it->second.descriptor != nullptr) {
      return static_cast<int64_t>(it->second.descriptor->height);
    }
  }
  return height_.value_or(1);
}

void VideoOutput::EraseTextureEntry(const std::shared_ptr<TextureState>& state,
                                    int64_t id) {
  if (id == 0) {
    return;
  }
  GpuTextureEntry gpu_entry;
  SwTextureEntry sw_entry;
  std::unique_ptr<flutter::TextureVariant> variant;
  {
    std::lock_guard<std::mutex> lock(state->mutex);
    auto var_it = state->texture_variants.find(id);
    if (var_it != state->texture_variants.end()) {
      variant = std::move(var_it->second);
      state->texture_variants.erase(var_it);
    }
    auto gpu_it = state->textures.find(id);
    if (gpu_it != state->textures.end()) {
      gpu_entry = std::move(gpu_it->second);
      state->textures.erase(gpu_it);
    }
    auto sw_it = state->pixel_buffer_textures.find(id);
    if (sw_it != state->pixel_buffer_textures.end()) {
      sw_entry = std::move(sw_it->second);
      state->pixel_buffer_textures.erase(sw_it);
    }
  }
}

void VideoOutput::ClampSoftwareSize(int64_t& width, int64_t& height) {
  if (width <= 0 || height <= 0) {
    return;
  }
  if (width > SW_RENDERING_MAX_WIDTH) {
    height =
        std::max<int64_t>(1, height * SW_RENDERING_MAX_WIDTH / width);
    width = SW_RENDERING_MAX_WIDTH;
  }
  if (height > SW_RENDERING_MAX_HEIGHT) {
    width =
        std::max<int64_t>(1, width * SW_RENDERING_MAX_HEIGHT / height);
    height = SW_RENDERING_MAX_HEIGHT;
  }
}

std::shared_ptr<D3D11SurfaceManager> VideoOutput::GetSurfaceManager() const {
  std::lock_guard<std::mutex> lock(state_->mutex);
  return state_->surface_manager;
}

std::shared_ptr<uint8_t[]> VideoOutput::GetPixelBuffer() const {
  std::lock_guard<std::mutex> lock(state_->mutex);
  return state_->pixel_buffer;
}

bool VideoOutput::InitHardware(int64_t width, int64_t height) {
  try {
    auto sm = D3D11SurfaceManager::Create(
        static_cast<int32_t>(std::max<int64_t>(1, width)),
        static_cast<int32_t>(std::max<int64_t>(1, height)));
    if (sm == nullptr) {
      std::cout << "media_kit: VideoOutput: D3D11 surface creation failed, "
                   "falling back to S/W rendering."
                << std::endl;
      return false;
    }
    mpv_d3d11_init_params d3d11_init_params{
        sm->device(),
    };
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_API_TYPE,
         const_cast<char*>(MPV_RENDER_API_TYPE_D3D11)},
        {MPV_RENDER_PARAM_D3D11_INIT_PARAMS, &d3d11_init_params},
        {MPV_RENDER_PARAM_INVALID, nullptr},
    };
    auto err = mpv_render_context_create(&render_context_, handle_, params);
    if (err != 0) {
      std::cout << "media_kit: VideoOutput: D3D11 render context failed: "
                << mpv_error_string(err) << ", falling back to S/W rendering."
                << std::endl;
      render_context_ = nullptr;
      return false;
    }
    {
      std::lock_guard<std::mutex> lock(state_->mutex);
      state_->surface_manager = sm;
    }
    if (!Resize(width, height)) {
      DestroyRenderContext();
      std::shared_ptr<D3D11SurfaceManager> failed_sm;
      {
        std::lock_guard<std::mutex> lock(state_->mutex);
        failed_sm = std::move(state_->surface_manager);
      }
      return false;
    }
    mpv_render_context_set_update_callback(
        render_context_,
        [](void* context) {
          auto that = reinterpret_cast<VideoOutput*>(context);
          that->NotifyRender();
        },
        reinterpret_cast<void*>(this));
    std::cout << "media_kit: VideoOutput: Using H/W rendering." << std::endl;
    return true;
  } catch (const std::exception& e) {
    std::cout << "media_kit: VideoOutput: D3D11 init failed: " << e.what()
              << ", falling back to S/W rendering." << std::endl;
  } catch (...) {
    std::cout << "media_kit: VideoOutput: D3D11 init failed (unknown), "
                 "falling back to S/W rendering."
              << std::endl;
  }
  DestroyRenderContext();
  std::shared_ptr<D3D11SurfaceManager> failed_sm;
  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    failed_sm = std::move(state_->surface_manager);
  }
  return false;
}

bool VideoOutput::InitSoftware(int64_t width, int64_t height) {
  std::cout << "media_kit: VideoOutput: Using S/W rendering." << std::endl;
  auto buffer = std::shared_ptr<uint8_t[]>(
      new uint8_t[SW_RENDERING_PIXEL_BUFFER_SIZE]());
  std::shared_ptr<D3D11SurfaceManager> old_sm;
  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    old_sm = std::move(state_->surface_manager);
    state_->pixel_buffer = buffer;
  }
  old_sm.reset();

  mpv_render_param params[] = {
      {MPV_RENDER_PARAM_API_TYPE, const_cast<char*>(MPV_RENDER_API_TYPE_SW)},
      {MPV_RENDER_PARAM_INVALID, nullptr},
  };
  auto err = mpv_render_context_create(&render_context_, handle_, params);
  if (err != 0) {
    std::cout << "media_kit: VideoOutput: SW render context failed: "
              << mpv_error_string(err) << std::endl;
    render_context_ = nullptr;
    return false;
  }
  if (!Resize(width, height)) {
    DestroyRenderContext();
    return false;
  }
  mpv_render_context_set_update_callback(
      render_context_,
      [](void* context) {
        auto that = reinterpret_cast<VideoOutput*>(context);
        that->NotifyRender();
      },
      reinterpret_cast<void*>(this));
  return true;
}

void VideoOutput::DestroyRenderContext() {
  if (render_context_ == nullptr) {
    return;
  }
  mpv_render_context_set_update_callback(render_context_, nullptr, nullptr);
  auto sm = GetSurfaceManager();
  if (sm != nullptr) {
    sm->WithLock([this]() { mpv_render_context_free(render_context_); });
  } else {
    mpv_render_context_free(render_context_);
  }
  render_context_ = nullptr;
}

bool VideoOutput::RecoverFromDeviceLoss(int64_t required_width,
                                        int64_t required_height) {
  if (destroyed_.load() || in_recovery_) {
    return false;
  }
  in_recovery_ = true;
  struct RecoveryScope {
    bool& flag;
    ~RecoveryScope() { flag = false; }
  } scope{in_recovery_};

  std::cout << "media_kit: VideoOutput: Recovering from D3D11 device loss."
            << std::endl;
  DestroyRenderContext();
  {
    std::shared_ptr<D3D11SurfaceManager> old_sm;
    {
      std::lock_guard<std::mutex> lock(state_->mutex);
      old_sm = std::move(state_->surface_manager);
    }
  }

  auto target_w = std::max<int64_t>(
      1, required_width > 0 ? required_width : width_.value_or(1));
  auto target_h = std::max<int64_t>(
      1, required_height > 0 ? required_height : height_.value_or(1));

  successful_hw_renders_ = 0;
  consecutive_hw_render_errors_ = 0;
  if (configuration_.enable_hardware_acceleration &&
      hw_recovery_attempts_ < kMaxHwRecoveryAttempts) {
    ++hw_recovery_attempts_;
    if (InitHardware(target_w, target_h)) {
      std::cout << "media_kit: VideoOutput: Rebuilt D3D11 device (attempt "
                << hw_recovery_attempts_ << ")." << std::endl;
      return true;
    }
  }

  std::cout << "media_kit: VideoOutput: Falling back to S/W rendering after "
               "D3D11 failure."
            << std::endl;
  mpv_set_property_string(handle_, "hwdec", "no");
  if (InitSoftware(target_w, target_h)) {
    return true;
  }

  auto stale_id = texture_id_.exchange(0);
  UnregisterTextureAsync(stale_id);
  return false;
}

void VideoOutput::UnregisterTextureAsync(int64_t id) {
  if (id == 0) {
    return;
  }
  auto state = state_;
  registrar_->texture_registrar()->UnregisterTexture(id, [state, id]() {
    std::cout << "media_kit: VideoOutput: Free Texture: " << id << std::endl;
    EraseTextureEntry(state, id);
  });
}

VideoOutput::VideoOutput(int64_t handle,
                         VideoOutputConfiguration configuration,
                         flutter::PluginRegistrarWindows* registrar,
                         ThreadPool* thread_pool_ref)
    : height_(configuration.height),
      width_(configuration.width),
      configuration_(configuration),
      handle_(reinterpret_cast<mpv_handle*>(handle)),
      registrar_(registrar),
      thread_pool_ref_(thread_pool_ref) {
  auto future = thread_pool_ref_->Post([this]() {
    mpv_set_option_string(handle_, "video-sync", "audio");
    mpv_set_option_string(handle_, "video-timing-offset", "0");
    auto init_w = std::max<int64_t>(1, width_.value_or(1));
    auto init_h = std::max<int64_t>(1, height_.value_or(1));
    auto is_hardware_acceleration_enabled = false;
    if (configuration_.enable_hardware_acceleration) {
      is_hardware_acceleration_enabled = InitHardware(init_w, init_h);
    }
    if (!is_hardware_acceleration_enabled) {
      InitSoftware(init_w, init_h);
    }
  });
  future.wait();
}

VideoOutput::~VideoOutput() {
  destroyed_.store(true);
  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    state_->destroyed = true;
  }

  int64_t active_texture_id = 0;
  thread_pool_ref_
      ->Post([this, &active_texture_id]() {
        DestroyRenderContext();
        active_texture_id = texture_id_.exchange(0);
      })
      .wait();

  if (active_texture_id != 0) {
    auto promise = std::make_shared<std::promise<void>>();
    auto future = promise->get_future();
    auto state = state_;
    registrar_->texture_registrar()->UnregisterTexture(
        active_texture_id, [state, id = active_texture_id, promise]() {
          std::cout << "media_kit: VideoOutput: Free Texture: " << id
                    << std::endl;
          EraseTextureEntry(state, id);
          promise->set_value();
        });
    future.wait();
  }

  thread_pool_ref_->Post([]() {}).wait();

  std::cout << "VideoOutput::~VideoOutput: "
            << reinterpret_cast<int64_t>(handle_) << std::endl;

  std::shared_ptr<D3D11SurfaceManager> surface_manager;
  std::shared_ptr<uint8_t[]> pixel_buffer;
  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    surface_manager = std::move(state_->surface_manager);
    pixel_buffer = std::move(state_->pixel_buffer);
  }
}

void VideoOutput::NotifyRender() {
  if (destroyed_.load()) {
    return;
  }
  thread_pool_ref_->Post([this]() {
    CheckAndResize();
    Render();
  });
}

void VideoOutput::Render() {
  auto active_texture_id = texture_id_.load();
  if (destroyed_.load() || active_texture_id == 0 ||
      render_context_ == nullptr) {
    return;
  }
  auto rendered = false;
  auto sm = GetSurfaceManager();
  if (sm != nullptr) {
    auto render_err = 0;
    rendered = sm->Draw([this, &render_err](ID3D11Texture2D* target) {
      mpv_d3d11_fbo fbo{target};
      mpv_render_param params[]{
          {MPV_RENDER_PARAM_D3D11_FBO, &fbo},
          {MPV_RENDER_PARAM_INVALID, nullptr},
      };
      render_err = mpv_render_context_render(render_context_, params);
      if (render_err < 0) {
        std::cout << "media_kit: VideoOutput: mpv_render_context_render(D3D11): "
                  << mpv_error_string(render_err) << std::endl;
        return false;
      }
      return true;
    });
    if (!rendered) {
      if (render_err < 0) {
        ++consecutive_hw_render_errors_;
      }
      if (sm->IsDeviceLost() ||
          consecutive_hw_render_errors_ >= kMaxConsecutiveHwRenderErrors) {
        auto [w, h] = GetVideoSize();
        if (w < 1 || h < 1) {
          w = sm->width();
          h = sm->height();
        }
        RecoverFromDeviceLoss(w, h);
      }
      return;
    }
    consecutive_hw_render_errors_ = 0;
    if (++successful_hw_renders_ >= 60) {
      hw_recovery_attempts_ = 0;
      successful_hw_renders_ = 60;
    }
  } else if (auto pixel_buffer = GetPixelBuffer(); pixel_buffer != nullptr) {
    int32_t size[2]{0, 0};
    {
      std::lock_guard<std::mutex> lock(state_->mutex);
      auto it = state_->pixel_buffer_textures.find(active_texture_id);
      if (it == state_->pixel_buffer_textures.end() ||
          it->second.descriptor == nullptr) {
        return;
      }
      size[0] = static_cast<int32_t>(it->second.descriptor->width);
      size[1] = static_cast<int32_t>(it->second.descriptor->height);
    }
    if (size[0] < 1 || size[1] < 1 || size[0] > SW_RENDERING_MAX_WIDTH ||
        size[1] > SW_RENDERING_MAX_HEIGHT) {
      return;
    }
    auto pitch = 4 * size[0];
    mpv_render_param params[]{
        {MPV_RENDER_PARAM_SW_SIZE, size},
        {MPV_RENDER_PARAM_SW_FORMAT, const_cast<char*>("rgb0")},
        {MPV_RENDER_PARAM_SW_STRIDE, &pitch},
        {MPV_RENDER_PARAM_SW_POINTER, pixel_buffer.get()},
        {MPV_RENDER_PARAM_INVALID, nullptr},
    };
    auto err = mpv_render_context_render(render_context_, params);
    if (err < 0) {
      std::cout << "media_kit: VideoOutput: mpv_render_context_render(SW): "
                << mpv_error_string(err) << std::endl;
      return;
    }
    rendered = true;
  }
  if (!rendered) {
    return;
  }
  try {
    registrar_->texture_registrar()->MarkTextureFrameAvailable(
        active_texture_id);
  } catch (...) {
  }
}

void VideoOutput::SetTextureUpdateCallback(
    std::function<void(int64_t, int64_t, int64_t)> callback) {
  thread_pool_ref_
      ->Post([this, callback = std::move(callback)]() mutable {
        if (destroyed_.load()) {
          return;
        }
        texture_update_callback_ = std::move(callback);
        auto [w, h] = GetVideoSize();
        texture_update_callback_(texture_id_.load(), w, h);
      })
      .wait();
}

void VideoOutput::SetSize(std::optional<int64_t> width,
                          std::optional<int64_t> height) {
  thread_pool_ref_->Post([this, width, height]() {
    if (destroyed_.load()) {
      return;
    }
    width_ = width;
    height_ = height;
  });
}

void VideoOutput::CheckAndResize() {
  if (destroyed_.load() || render_context_ == nullptr) {
    return;
  }
  auto [required_width, required_height] = GetVideoSize();
  if (required_width < 1 || required_height < 1) {
    return;
  }
  auto active_texture_id = texture_id_.load();
  auto sm = GetSurfaceManager();
  if (sm != nullptr) {
    if (sm->IsDeviceLost()) {
      RecoverFromDeviceLoss(required_width, required_height);
      return;
    }
    if (active_texture_id == 0 || required_width != sm->width() ||
        required_height != sm->height()) {
      Resize(required_width, required_height);
    }
    return;
  }
  if (GetPixelBuffer() != nullptr) {
    int64_t current_width = -1;
    int64_t current_height = -1;
    {
      std::lock_guard<std::mutex> lock(state_->mutex);
      auto it = state_->pixel_buffer_textures.find(active_texture_id);
      if (it != state_->pixel_buffer_textures.end() &&
          it->second.descriptor != nullptr) {
        current_width = static_cast<int64_t>(it->second.descriptor->width);
        current_height = static_cast<int64_t>(it->second.descriptor->height);
      }
    }
    if (active_texture_id == 0 || required_width != current_width ||
        required_height != current_height) {
      Resize(required_width, required_height);
    }
  }
}

bool VideoOutput::Resize(int64_t required_width, int64_t required_height) {
  if (destroyed_.load()) {
    return false;
  }
  required_width = std::max<int64_t>(1, required_width);
  required_height = std::max<int64_t>(1, required_height);
  std::cout << required_width << " " << required_height << std::endl;

  auto old_texture_id = texture_id_.load();
  auto sm = GetSurfaceManager();
  if (sm != nullptr) {
    try {
      D3D11SurfaceManager::SurfaceSnapshot snapshot;
      if (!sm->SetSize(static_cast<int32_t>(required_width),
                       static_cast<int32_t>(required_height), &snapshot)) {
        ++consecutive_hw_render_errors_;
        std::cout << "media_kit: VideoOutput: D3D11 SetSize failed"
                  << (sm->IsDeviceLost() ? " (device lost)" : "") << std::endl;
        if (!in_recovery_ &&
            (sm->IsDeviceLost() || old_texture_id == 0 ||
             consecutive_hw_render_errors_ >= kMaxConsecutiveHwRenderErrors)) {
          return RecoverFromDeviceLoss(required_width, required_height);
        }
        return false;
      }

      auto descriptor = std::make_unique<FlutterDesktopGpuSurfaceDescriptor>();
      descriptor->struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
      descriptor->handle = snapshot.handle;
      descriptor->width = descriptor->visible_width =
          static_cast<size_t>(snapshot.width);
      descriptor->height = descriptor->visible_height =
          static_cast<size_t>(snapshot.height);
      descriptor->release_context = nullptr;
      descriptor->release_callback = [](void*) {};
      descriptor->format = kFlutterDesktopPixelFormatBGRA8888;

      auto bound_texture_id = std::make_shared<int64_t>(0);
      auto state = state_;
      auto texture_variant = std::make_unique<flutter::TextureVariant>(
          flutter::GpuSurfaceTexture(
              kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
              [state, bound_texture_id](
                  size_t, size_t) -> const FlutterDesktopGpuSurfaceDescriptor* {
                std::lock_guard<std::mutex> lock(state->mutex);
                auto id = *bound_texture_id;
                auto it = state->textures.find(id);
                if (state->destroyed || id == 0 ||
                    it == state->textures.end() ||
                    it->second.device == nullptr ||
                    FAILED(it->second.device->GetDeviceRemovedReason())) {
                  return nullptr;
                }
                if (state->surface_manager != nullptr &&
                    !state->surface_manager->Read(
                        it->second.shared_texture.Get())) {
                  return nullptr;
                }
                return it->second.descriptor.get();
              }));

      auto id = registrar_->texture_registrar()->RegisterTexture(
          texture_variant.get());
      {
        std::lock_guard<std::mutex> lock(state_->mutex);
        *bound_texture_id = id;
        GpuTextureEntry entry;
        entry.device = std::move(snapshot.device);
        entry.shared_texture = std::move(snapshot.shared_texture);
        entry.descriptor = std::move(descriptor);
        state_->textures.emplace(id, std::move(entry));
        state_->texture_variants.emplace(id, std::move(texture_variant));
      }
      texture_id_.store(id);
      std::cout << "media_kit: VideoOutput: Create Texture: " << id
                << std::endl;
      texture_update_callback_(id, snapshot.width, snapshot.height);
      UnregisterTextureAsync(old_texture_id);
      return true;
    } catch (const std::exception& e) {
      std::cout << "media_kit: VideoOutput: Resize(H/W) exception: " << e.what()
                << std::endl;
      if (!in_recovery_ && (sm->IsDeviceLost() || old_texture_id == 0)) {
        return RecoverFromDeviceLoss(required_width, required_height);
      }
      return false;
    } catch (...) {
      std::cout << "media_kit: VideoOutput: Resize(H/W) unknown exception"
                << std::endl;
      if (!in_recovery_ && (sm->IsDeviceLost() || old_texture_id == 0)) {
        return RecoverFromDeviceLoss(required_width, required_height);
      }
      return false;
    }
  }

  if (auto pixel_buffer = GetPixelBuffer(); pixel_buffer != nullptr) {
    try {
      ClampSoftwareSize(required_width, required_height);
      auto pixel_buffer_texture =
          std::make_unique<FlutterDesktopPixelBuffer>();
      pixel_buffer_texture->buffer = pixel_buffer.get();
      pixel_buffer_texture->width = static_cast<size_t>(required_width);
      pixel_buffer_texture->height = static_cast<size_t>(required_height);
      pixel_buffer_texture->release_context = nullptr;
      pixel_buffer_texture->release_callback = [](void*) {};
      auto bound_texture_id = std::make_shared<int64_t>(0);
      auto state = state_;
      auto texture_variant = std::make_unique<flutter::TextureVariant>(
          flutter::PixelBufferTexture(
              [state, bound_texture_id](
                  size_t, size_t) -> const FlutterDesktopPixelBuffer* {
                std::lock_guard<std::mutex> lock(state->mutex);
                auto id = *bound_texture_id;
                auto it = state->pixel_buffer_textures.find(id);
                if (state->destroyed || id == 0 ||
                    it == state->pixel_buffer_textures.end()) {
                  return nullptr;
                }
                return it->second.descriptor.get();
              }));
      auto id = registrar_->texture_registrar()->RegisterTexture(
          texture_variant.get());
      {
        std::lock_guard<std::mutex> lock(state_->mutex);
        *bound_texture_id = id;
        SwTextureEntry entry;
        entry.pixel_buffer = pixel_buffer;
        entry.descriptor = std::move(pixel_buffer_texture);
        state_->pixel_buffer_textures.emplace(id, std::move(entry));
        state_->texture_variants.emplace(id, std::move(texture_variant));
      }
      texture_id_.store(id);
      std::cout << "media_kit: VideoOutput: Create Texture: " << id
                << std::endl;
      texture_update_callback_(id, required_width, required_height);
      UnregisterTextureAsync(old_texture_id);
      return true;
    } catch (const std::exception& e) {
      std::cout << "media_kit: VideoOutput: Resize(S/W) exception: " << e.what()
                << std::endl;
      return false;
    } catch (...) {
      std::cout << "media_kit: VideoOutput: Resize(S/W) unknown exception"
                << std::endl;
      return false;
    }
  }
  return false;
}

std::pair<int64_t, int64_t> VideoOutput::GetVideoSize() {
  int64_t width = width_.value_or(0);
  int64_t height = height_.value_or(0);
  if (!width_.has_value() || !height_.has_value()) {
    mpv_node params{};
    if (mpv_get_property(handle_, "video-out-params", MPV_FORMAT_NODE,
                         &params) >= 0) {
      int64_t dw = 0;
      int64_t dh = 0;
      int64_t rotate = 0;
      if (params.format == MPV_FORMAT_NODE_MAP && params.u.list != nullptr) {
        for (int32_t i = 0; i < params.u.list->num; i++) {
          const char* key = params.u.list->keys[i];
          auto value = params.u.list->values[i];
          if (key != nullptr && value.format == MPV_FORMAT_INT64) {
            if (strcmp(key, "dw") == 0) {
              dw = value.u.int64;
            } else if (strcmp(key, "dh") == 0) {
              dh = value.u.int64;
            } else if (strcmp(key, "rotate") == 0) {
              rotate = value.u.int64;
            }
          }
        }
      }
      mpv_free_node_contents(&params);
      auto out_w = (rotate == 0 || rotate == 180) ? dw : dh;
      auto out_h = (rotate == 0 || rotate == 180) ? dh : dw;
      if (!width_.has_value()) {
        width = out_w;
      }
      if (!height_.has_value()) {
        height = out_h;
      }
    }
  }
  if (GetSurfaceManager() == nullptr && GetPixelBuffer() != nullptr) {
    ClampSoftwareSize(width, height);
  }
  return {width, height};
}
