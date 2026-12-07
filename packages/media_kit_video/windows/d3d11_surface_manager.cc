// packages/media_kit_video/windows/d3d11_surface_manager.cc
#include "d3d11_surface_manager.h"

#include <d3d10.h>

#include <iostream>
#include <utility>
#include <vector>

#define FAIL(message)                                                    \
  std::cout << "media_kit: D3D11SurfaceManager: " << message << std::endl; \
  return false
#define CHECK_HRESULT(message)                                           \
  if (FAILED(hr)) {                                                      \
    std::cout << "media_kit: D3D11SurfaceManager: " << message << " (0x" \
              << std::hex << static_cast<unsigned long>(hr) << std::dec  \
              << ")" << std::endl;                                       \
    return false;                                                        \
  }

std::shared_ptr<D3D11SurfaceManager> D3D11SurfaceManager::Create(
    int32_t width,
    int32_t height) {
  auto manager =
      std::shared_ptr<D3D11SurfaceManager>(new D3D11SurfaceManager());
  if (!manager->SetSize(width, height)) {
    return nullptr;
  }
  return manager;
}

D3D11SurfaceManager::~D3D11SurfaceManager() {
  CleanUp(true);
}

int32_t D3D11SurfaceManager::width() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return width_;
}

int32_t D3D11SurfaceManager::height() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return height_;
}

HANDLE D3D11SurfaceManager::handle() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return handle_;
}

ID3D11Device* D3D11SurfaceManager::device() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return d3d_11_device_.Get();
}

bool D3D11SurfaceManager::IsDeviceLost() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return IsDeviceLostLocked();
}

bool D3D11SurfaceManager::IsDeviceLostLocked() const {
  return d3d_11_device_ == nullptr ||
         FAILED(d3d_11_device_->GetDeviceRemovedReason());
}

bool D3D11SurfaceManager::SetSize(int32_t width,
                                  int32_t height,
                                  SurfaceSnapshot* snapshot) {
  if (width < 1 || height < 1) {
    return false;
  }
  Microsoft::WRL::ComPtr<ID3D11Texture2D> old_external;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> old_internal;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (d3d_11_device_ != nullptr && IsDeviceLostLocked()) {
      return false;
    }
    if (width != width_ || height != height_ ||
        internal_d3d_11_texture_2D_ == nullptr ||
        d3d_11_texture_2D_ == nullptr || handle_ == nullptr) {
      if (!CreateTexturesLocked(width, height, &old_internal, &old_external)) {
        return false;
      }
    }
    if (snapshot != nullptr) {
      snapshot->width = width_;
      snapshot->height = height_;
      snapshot->handle = handle_;
      snapshot->shared_texture = d3d_11_texture_2D_;
      snapshot->device = d3d_11_device_;
    }
  }
  return true;
}

bool D3D11SurfaceManager::Draw(
    const std::function<bool(ID3D11Texture2D*)>& callback) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (d3d_11_device_context_ == nullptr ||
      internal_d3d_11_texture_2D_ == nullptr || IsDeviceLostLocked()) {
    return false;
  }
  if (!callback(internal_d3d_11_texture_2D_.Get())) {
    return false;
  }
  if (IsDeviceLostLocked()) {
    return false;
  }
  d3d_11_device_context_->Flush();
  return true;
}

void D3D11SurfaceManager::WithLock(const std::function<void()>& callback) {
  std::lock_guard<std::mutex> lock(mutex_);
  callback();
}

bool D3D11SurfaceManager::Read(ID3D11Texture2D* expected_shared_texture) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (d3d_11_device_context_ == nullptr || d3d_11_texture_2D_ == nullptr ||
      internal_d3d_11_texture_2D_ == nullptr || IsDeviceLostLocked()) {
    return false;
  }
  if (expected_shared_texture != nullptr &&
      d3d_11_texture_2D_.Get() != expected_shared_texture) {
    return true;
  }
  d3d_11_device_context_->CopyResource(d3d_11_texture_2D_.Get(),
                                       internal_d3d_11_texture_2D_.Get());
  d3d_11_device_context_->Flush();
  return true;
}

bool D3D11SurfaceManager::EnsureDeviceLocked() {
  if (d3d_11_device_ != nullptr) {
    return true;
  }
  const std::vector<D3D_FEATURE_LEVEL> feature_levels = {
      D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1,
      D3D_FEATURE_LEVEL_10_0, D3D_FEATURE_LEVEL_9_3,
  };
  Microsoft::WRL::ComPtr<IDXGIAdapter> adapter;
  D3D_DRIVER_TYPE driver_type = D3D_DRIVER_TYPE_UNKNOWN;
  if (Utils::IsWindows10RTMOrGreater()) {
    driver_type = D3D_DRIVER_TYPE_HARDWARE;
  } else {
    Microsoft::WRL::ComPtr<IDXGIFactory> dxgi;
    if (SUCCEEDED(::CreateDXGIFactory(IID_PPV_ARGS(&dxgi))) &&
        dxgi != nullptr) {
      dxgi->EnumAdapters(0, &adapter);
    }
    if (adapter == nullptr) {
      driver_type = D3D_DRIVER_TYPE_HARDWARE;
    }
  }

  auto hr = ::D3D11CreateDevice(
      adapter.Get(), driver_type, nullptr, D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
      feature_levels.data(), static_cast<UINT>(feature_levels.size()),
      D3D11_SDK_VERSION, &d3d_11_device_, nullptr, &d3d_11_device_context_);
  if (FAILED(hr)) {
    d3d_11_device_.Reset();
    d3d_11_device_context_.Reset();
    hr = ::D3D11CreateDevice(
        adapter.Get(), driver_type, nullptr, 0, feature_levels.data(),
        static_cast<UINT>(feature_levels.size()), D3D11_SDK_VERSION,
        &d3d_11_device_, nullptr, &d3d_11_device_context_);
  }
  CHECK_HRESULT("D3D11CreateDevice");

  Microsoft::WRL::ComPtr<ID3D10Multithread> multithread;
  if (SUCCEEDED(d3d_11_device_.As(&multithread)) && multithread != nullptr) {
    multithread->SetMultithreadProtected(TRUE);
  }

  Microsoft::WRL::ComPtr<IDXGIDevice> dxgi_device;
  if (SUCCEEDED(d3d_11_device_.As(&dxgi_device)) && dxgi_device != nullptr) {
    dxgi_device->SetGPUThreadPriority(5);
  }

  auto level = d3d_11_device_->GetFeatureLevel();
  std::cout << "media_kit: D3D11SurfaceManager: Direct3D Feature Level: "
            << (((unsigned)level) >> 12) << "_"
            << ((((unsigned)level) >> 8) & 0xf) << std::endl;
  return true;
}

bool D3D11SurfaceManager::CreateTexturesLocked(
    int32_t width,
    int32_t height,
    Microsoft::WRL::ComPtr<ID3D11Texture2D>* old_internal,
    Microsoft::WRL::ComPtr<ID3D11Texture2D>* old_external) {
  if (!EnsureDeviceLocked()) {
    return false;
  }
  if (IsDeviceLostLocked()) {
    FAIL("ID3D11Device removed");
  }

  auto desc = D3D11_TEXTURE2D_DESC{0};
  desc.Width = static_cast<UINT>(width);
  desc.Height = static_cast<UINT>(height);
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.MipLevels = 1;
  desc.ArraySize = 1;
  desc.SampleDesc.Count = 1;
  desc.SampleDesc.Quality = 0;
  desc.Usage = D3D11_USAGE_DEFAULT;
  desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
  desc.CPUAccessFlags = 0;

  Microsoft::WRL::ComPtr<ID3D11Texture2D> new_internal;
  desc.MiscFlags = 0;
  auto hr = d3d_11_device_->CreateTexture2D(&desc, nullptr, &new_internal);
  CHECK_HRESULT("ID3D11Device::CreateTexture2D(internal)");

  Microsoft::WRL::ComPtr<ID3D11Texture2D> new_external;
  desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
  hr = d3d_11_device_->CreateTexture2D(&desc, nullptr, &new_external);
  CHECK_HRESULT("ID3D11Device::CreateTexture2D(external)");

  Microsoft::WRL::ComPtr<IDXGIResource> resource;
  hr = new_external.As(&resource);
  CHECK_HRESULT("ID3D11Texture2D::As(IDXGIResource)");
  HANDLE new_handle = nullptr;
  hr = resource->GetSharedHandle(&new_handle);
  CHECK_HRESULT("IDXGIResource::GetSharedHandle");
  if (new_handle == nullptr) {
    FAIL("IDXGIResource::GetSharedHandle returned null");
  }

  *old_internal = std::move(internal_d3d_11_texture_2D_);
  *old_external = std::move(d3d_11_texture_2D_);
  internal_d3d_11_texture_2D_ = std::move(new_internal);
  d3d_11_texture_2D_ = std::move(new_external);
  handle_ = new_handle;
  width_ = width;
  height_ = height;
  return true;
}

void D3D11SurfaceManager::CleanUp(bool release_device) {
  Microsoft::WRL::ComPtr<ID3D11Device> device;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> context;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> external_tex;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> internal_tex;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    internal_tex = std::move(internal_d3d_11_texture_2D_);
    external_tex = std::move(d3d_11_texture_2D_);
    handle_ = nullptr;
    width_ = 0;
    height_ = 0;
    if (release_device) {
      context = std::move(d3d_11_device_context_);
      device = std::move(d3d_11_device_);
    }
  }
}
