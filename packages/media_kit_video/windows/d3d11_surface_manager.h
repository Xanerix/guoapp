// packages/media_kit_video/windows/d3d11_surface_manager.h
// Based on media_kit_video 2.0.1 (MIT, Hitesh Kumar Saini).
// Modified for guoapp: Windows uses mpv 0.42 MPV_RENDER_API_TYPE_D3D11.
#ifndef D3D11_SURFACE_MANAGER_H_
#define D3D11_SURFACE_MANAGER_H_

#include <Windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <wrl.h>

#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>

#include "utils.h"

class D3D11SurfaceManager {
 public:
  struct SurfaceSnapshot {
    int32_t width = 0;
    int32_t height = 0;
    HANDLE handle = nullptr;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> shared_texture;
    Microsoft::WRL::ComPtr<ID3D11Device> device;
  };

  static std::shared_ptr<D3D11SurfaceManager> Create(int32_t width,
                                                     int32_t height);

  ~D3D11SurfaceManager();

  int32_t width() const;
  int32_t height() const;
  HANDLE handle() const;
  ID3D11Device* device() const;
  bool IsDeviceLost() const;

  bool SetSize(int32_t width,
               int32_t height,
               SurfaceSnapshot* snapshot = nullptr);
  bool Draw(const std::function<bool(ID3D11Texture2D*)>& callback);
  void WithLock(const std::function<void()>& callback);
  bool Read(ID3D11Texture2D* expected_shared_texture = nullptr);

 private:
  D3D11SurfaceManager() = default;

  bool EnsureDeviceLocked();
  bool CreateTexturesLocked(
      int32_t width,
      int32_t height,
      Microsoft::WRL::ComPtr<ID3D11Texture2D>* old_internal,
      Microsoft::WRL::ComPtr<ID3D11Texture2D>* old_external);
  bool IsDeviceLostLocked() const;
  void CleanUp(bool release_device);

  int32_t width_ = 0;
  int32_t height_ = 0;
  HANDLE handle_ = nullptr;
  mutable std::mutex mutex_;

  Microsoft::WRL::ComPtr<ID3D11Device> d3d_11_device_;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> d3d_11_device_context_;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> internal_d3d_11_texture_2D_;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> d3d_11_texture_2D_;
};

#endif  // D3D11_SURFACE_MANAGER_H_