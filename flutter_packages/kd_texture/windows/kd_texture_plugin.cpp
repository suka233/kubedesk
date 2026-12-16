#include "include/kd_texture/kd_texture_plugin_c_api.h"
#include "../native/kd_texture.h"

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <flutter_texture_registrar.h>
#include <windows.h>
#include <commctrl.h>
#include <d3d11.h>
#include <d3d11_4.h>
#include <dxgi1_2.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <iterator>
#include <list>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {
using Microsoft::WRL::ComPtr;

struct DecodeLeaseRelease {
  void (*release)(const void*, bool) = nullptr;
  bool reusable = true;

  void operator()(const void* value) const { release(value, reusable); }
};
using DecodeLease = std::unique_ptr<const void, DecodeLeaseRelease>;

struct Frame {
  explicit Frame(std::shared_ptr<std::atomic_size_t> count) : live(std::move(count)) { ++*live; }
  ~Frame() { --*live; }

  std::shared_ptr<std::atomic_size_t> live;
  std::vector<uint8_t> pixels;
  DecodeLease source;
  void* (*open_source)(const void*, void*) = nullptr;
  size_t width = 0;
  size_t height = 0;
};

struct Shared;
struct PresentationSurface {
  ComPtr<ID3D11Texture2D> texture;
  HANDLE handle = nullptr;
  size_t width = 0;
  size_t height = 0;
};

struct Texture {
  std::mutex mutex;
  bool gpu = false;
  bool stopped = false;
  bool notification_pending = false;
  bool native_failed = false;
  bool upload_failed = false;
  bool latest_consumed = false;
  std::shared_ptr<Frame> latest;
  std::shared_ptr<std::atomic_size_t> live_frames = std::make_shared<std::atomic_size_t>(0);
  uint64_t consumed = 0;
  std::weak_ptr<Shared> registry;
  // Only the raster callback accesses the presentation surface.
  PresentationSurface front;
  bool replace_front = false;
  std::atomic_uint64_t shared_surfaces_created = 0;
};
struct Lease {
  FlutterDesktopPixelBuffer buffer = {};
  std::shared_ptr<Frame> frame;
};

struct Diagnostics {
  std::atomic_uint64_t submitted = 0;
  std::atomic_uint64_t superseded = 0;
  std::atomic_uint64_t native = 0;
  std::atomic_uint64_t cpu_upload = 0;
  std::atomic_uint64_t pixel_buffer = 0;
  std::atomic_uint64_t cpu_submitted_after_native = 0;
  std::atomic_uint64_t surfaces = 0;
  std::atomic_uint64_t upload_timeouts = 0;
  std::atomic_uint64_t upload_blocked = 0;
  std::atomic_uint64_t max_upload_us = 0;
};

struct Shared {
  std::mutex mutex;
  FlutterDesktopTextureRegistrarRef registrar = nullptr;
  std::map<int64_t, std::shared_ptr<Texture>> textures;
  bool active = true;
  ComPtr<IDXGIAdapter> adapter;
  uint64_t luid = 0;
  std::mutex upload_mutex;
  ComPtr<ID3D11Device> upload_device;
  ComPtr<ID3D11DeviceContext> upload_context;
  ComPtr<ID3D11Query> upload_complete;
  std::unique_ptr<void, decltype(&CloseHandle)> upload_event{nullptr, &CloseHandle};
  ComPtr<ID3D11DeviceContext4> fence_context;
  ComPtr<ID3D11Fence> upload_fence;
  uint64_t upload_sequence = 0;
  bool upload_pending = false;
  bool used_fence = false;
  Diagnostics diagnostics;

  bool EnsureUploadDevice() {
    if (upload_complete && SUCCEEDED(upload_device->GetDeviceRemovedReason())) return true;
    if (!adapter) return false;
    upload_pending = false;
    upload_fence.Reset();
    fence_context.Reset();
    upload_event.reset();
    upload_complete.Reset();
    upload_context.Reset();
    upload_device.Reset();
    const D3D11_QUERY_DESC query = {D3D11_QUERY_EVENT, 0};
    if (FAILED(D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
            D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
            &upload_device, nullptr, &upload_context)) ||
        FAILED(upload_device->CreateQuery(&query, &upload_complete))) return false;

    ComPtr<ID3D11Device5> fence_device;
    if (SUCCEEDED(upload_device.As(&fence_device)) &&
        SUCCEEDED(upload_context.As(&fence_context)) &&
        SUCCEEDED(fence_device->CreateFence(0, D3D11_FENCE_FLAG_NONE, IID_PPV_ARGS(&upload_fence)))) {
      upload_event.reset(CreateEventW(nullptr, FALSE, FALSE, nullptr));
      if (!upload_event) upload_fence.Reset();
    }
    return true;
  }

  bool UploadReady() {
    if (!upload_pending) return true;
    if (used_fence) {
      if (upload_fence->GetCompletedValue() < upload_sequence) return false;
    } else {
      BOOL ready = FALSE;
      // Some drivers only report completion when GetData may flush.
      const HRESULT status = upload_context->GetData(upload_complete.Get(), &ready, sizeof(ready), 0);
      if (status != S_OK || !ready) return false;
    }
    if (FAILED(upload_device->GetDeviceRemovedReason())) return false;
    upload_pending = false;
    return true;
  }
};
std::mutex global_mutex;
std::shared_ptr<Shared> current;
KdFlutterPoll poll_sdk = nullptr;

std::shared_ptr<Shared> GetShared() {
  std::lock_guard<std::mutex> lock(global_mutex);
  return current;
}
void CALLBACK Tick(HWND, UINT, UINT_PTR, DWORD) { if (poll_sdk) poll_sdk(); }

const FlutterDesktopPixelBuffer* CopyPixels(size_t, size_t, void* context) {
  auto* texture = static_cast<Texture*>(context);
  std::lock_guard<std::mutex> lock(texture->mutex);
  texture->notification_pending = false;
  if (!texture->latest) return nullptr;
  auto* lease = new Lease();
  lease->frame = texture->latest;
  lease->buffer.buffer = lease->frame->pixels.data();
  lease->buffer.width = lease->frame->width;
  lease->buffer.height = lease->frame->height;
  lease->buffer.release_context = lease;
  lease->buffer.release_callback = [](void* value) { delete static_cast<Lease*>(value); };
  if (!std::exchange(texture->latest_consumed, true)) {
    ++texture->consumed;
    if (auto shared = texture->registry.lock()) {
      ++shared->diagnostics.pixel_buffer;
    }
  }
  return &lease->buffer;
}

bool WaitForUpload(Shared& shared) {
  constexpr auto timeout = std::chrono::milliseconds(50);
  shared.upload_pending = true;
  shared.used_fence = shared.upload_fence &&
      SUCCEEDED(shared.fence_context->Signal(shared.upload_fence.Get(), ++shared.upload_sequence));
  HANDLE event = nullptr;
  if (shared.used_fence) {
    if (ResetEvent(shared.upload_event.get()) &&
        SUCCEEDED(shared.upload_fence->SetEventOnCompletion(shared.upload_sequence, shared.upload_event.get()))) {
      event = shared.upload_event.get();
    }
  } else {
    shared.upload_context->End(shared.upload_complete.Get());
  }
  // The shared surface must be visible and the copy complete before ANGLE reads it.
  shared.upload_context->Flush();
  const auto deadline = std::chrono::steady_clock::now() + timeout;
  while (!shared.UploadReady()) {
    const auto remaining = deadline - std::chrono::steady_clock::now();
    if (remaining <= std::chrono::steady_clock::duration::zero()) return false;
    if (event) {
      const auto wait = std::chrono::ceil<std::chrono::milliseconds>(remaining).count();
      if (WaitForSingleObject(event, static_cast<DWORD>(wait)) != WAIT_OBJECT_0)
        return shared.UploadReady();
    } else {
      std::this_thread::sleep_for(std::chrono::microseconds(150));
    }
  }
  return true;
}

bool CreatePresentationSurface(Shared& shared, PresentationSurface& surface,
                               size_t width, size_t height) {
  D3D11_TEXTURE2D_DESC desc = {};
  desc.Width = static_cast<UINT>(width);
  desc.Height = static_cast<UINT>(height);
  desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
  desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
  ComPtr<IDXGIResource> resource;
  surface.width = width;
  surface.height = height;
  return SUCCEEDED(shared.upload_device->CreateTexture2D(&desc, nullptr, &surface.texture)) &&
      SUCCEEDED(surface.texture.As(&resource)) && SUCCEEDED(resource->GetSharedHandle(&surface.handle));
}

bool UpdatePresentationSurface(Shared& shared, Texture& texture, Frame& frame) {
  const auto started = std::chrono::steady_clock::now();
  std::lock_guard<std::mutex> lock(shared.upload_mutex);
  if (!shared.EnsureUploadDevice()) {
    texture.replace_front = true;
    return false;
  }
  // A timed-out copy can still be executing. Even another texture registration
  // must wait for that copy to retire before submitting more GPU work.
  if (!shared.UploadReady()) {
    ++shared.diagnostics.upload_blocked;
    return false;
  }
  auto& front = texture.front;
  ComPtr<ID3D11Device> owner;
  if (front.texture) front.texture->GetDevice(&owner);
  const bool replace = texture.replace_front || owner.Get() != shared.upload_device.Get() ||
      front.width != frame.width || front.height != frame.height;
  PresentationSurface next;
  auto& destination = replace ? next : front;
  if (replace && !CreatePresentationSurface(shared, next, frame.width, frame.height)) return false;

  if (frame.source) {
    ComPtr<ID3D11Texture2D> source;
    source.Attach(static_cast<ID3D11Texture2D*>(frame.open_source(frame.source.get(), shared.upload_device.Get())));
    if (!source) return false;
    shared.upload_context->CopyResource(destination.texture.Get(), source.Get());
  } else {
    shared.upload_context->UpdateSubresource(destination.texture.Get(), 0, nullptr,
        frame.pixels.data(), static_cast<UINT>(frame.width * 4), 0);
  }
  const bool ready = WaitForUpload(shared);
  const auto elapsed_us = std::chrono::duration_cast<std::chrono::microseconds>(
      std::chrono::steady_clock::now() - started).count();
  shared.diagnostics.max_upload_us.store(std::max(shared.diagnostics.max_upload_us.load(),
      static_cast<uint64_t>(elapsed_us)));
  if (!ready) {
    ++shared.diagnostics.upload_timeouts;
    frame.source.get_deleter().reusable = false;
    if (!replace) texture.replace_front = true;
    return false;
  }
  if (replace) {
    front = std::move(next);
    texture.replace_front = false;
    ++texture.shared_surfaces_created;
    ++shared.diagnostics.surfaces;
  }
  return true;
}

const FlutterDesktopGpuSurfaceDescriptor* CopySurface(size_t, size_t, void* context) {
  auto* texture = static_cast<Texture*>(context);
  std::shared_ptr<Frame> frame;
  {
    std::lock_guard<std::mutex> lock(texture->mutex);
    texture->notification_pending = false;
    if (texture->stopped) return nullptr;
    frame = std::exchange(texture->latest, nullptr);
    if (frame && frame->source && texture->native_failed) frame.reset();
  }
  if (frame) {
    // Update only when the rasterizer asks for a new frame. This keeps one EGL
    // binding for the current size and finishes the producer copy before use.
    const auto shared = texture->registry.lock();
    const bool updated = shared && UpdatePresentationSurface(*shared, *texture, *frame);
    std::lock_guard<std::mutex> lock(texture->mutex);
    if (updated) {
      ++texture->consumed;
      if (frame->source) {
        ++shared->diagnostics.native;
      } else {
        ++shared->diagnostics.cpu_upload;
      }
    }
    if (frame->source) {
      texture->native_failed = !updated;
    } else {
      texture->upload_failed = !updated;
    }
  }
  const auto& front = texture->front;
  if (!front.texture || texture->replace_front) return nullptr;
  // The texture owns the surface through the asynchronous unregister callback.
  // There is no per-frame allocation for the engine to release after import.
  thread_local FlutterDesktopGpuSurfaceDescriptor descriptor;
  descriptor = {};
  descriptor.struct_size = sizeof(descriptor);
  descriptor.handle = front.handle;
  descriptor.width = descriptor.visible_width = front.width;
  descriptor.height = descriptor.visible_height = front.height;
  descriptor.format = kFlutterDesktopPixelFormatBGRA8888;
  return &descriptor;
}

std::shared_ptr<Texture> FindTexture(const std::shared_ptr<Shared>& shared, int64_t id) {
  if (!shared) return {};
  std::lock_guard<std::mutex> lock(shared->mutex);
  const auto entry = shared->textures.find(id);
  return shared->active && entry != shared->textures.end() ? entry->second : nullptr;
}

void UnregisterTexture(Shared& shared, int64_t id, std::shared_ptr<Texture> texture) {
  {
    std::lock_guard<std::mutex> lock(texture->mutex);
    texture->stopped = true;
    texture->latest.reset();
  }
  // The engine may still call into this texture until its raster task runs.
  // Frames already handed to the rasterizer have leases of their own.
  auto* retained = new std::shared_ptr<Texture>(std::move(texture));
  FlutterDesktopTextureRegistrarUnregisterExternalTexture(shared.registrar, id,
      [](void* value) {
        std::unique_ptr<std::shared_ptr<Texture>> registration(static_cast<std::shared_ptr<Texture>*>(value));
        auto& released = **registration;
        if (released.front.texture) {
          released.front.texture.Reset();
          if (const auto registry = released.registry.lock()) {
            std::lock_guard<std::mutex> lock(registry->upload_mutex);
            // There may be no more uploads after the last stream is closed.
            if (registry->upload_context) registry->upload_context->Flush();
          }
        }
      }, retained);
}

bool Publish(Shared& shared, int64_t id, const std::shared_ptr<Texture>& expected,
             std::shared_ptr<Frame> frame, KdTextureSubmissionGuard guard) {
  std::lock_guard<std::mutex> lock(shared.mutex);
  auto entry = shared.textures.find(id);
  if (!shared.active || entry == shared.textures.end() || entry->second != expected) return false;
  auto& texture = *entry->second;
  {
    std::lock_guard<std::mutex> texture_lock(texture.mutex);
    if (guard.is_current && !guard.is_current(guard.context)) return false;
    // A failed native import can recover through BGRA uploads on this ID. If
    // an upload fails, report it once so the viewer can retry or use PixelBuffer.
    if (frame->source ? texture.native_failed : std::exchange(texture.upload_failed, false)) return false;
    if (!frame->source && shared.diagnostics.native.load() != 0)
      ++shared.diagnostics.cpu_submitted_after_native;
    if (texture.latest && !texture.latest_consumed) ++shared.diagnostics.superseded;
    texture.latest = std::move(frame);
    texture.latest_consumed = false;
    ++shared.diagnostics.submitted;
    if (texture.notification_pending) return true;
    texture.notification_pending = true;
  }
  if (FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(shared.registrar, id)) return true;
  std::lock_guard<std::mutex> texture_lock(texture.mutex);
  texture.notification_pending = false;
  return false;
}

int64_t RegisterTexture(bool video) {
  auto shared = GetShared();
  if (!shared) return -1;
  auto texture = std::make_shared<Texture>();
  texture->registry = shared;
  if (video && shared->adapter) {
    std::lock_guard<std::mutex> lock(shared->upload_mutex);
    texture->gpu = shared->EnsureUploadDevice();
  }
  std::lock_guard<std::mutex> lock(shared->mutex);
  if (!shared->active) return -1;
  FlutterDesktopTextureInfo info = {};
  int64_t id = -1;
  if (texture->gpu) {
    info.type = kFlutterDesktopGpuSurfaceTexture;
    info.gpu_surface_config = {sizeof(FlutterDesktopGpuSurfaceTextureConfig),
        kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle, CopySurface, texture.get()};
    id = FlutterDesktopTextureRegistrarRegisterExternalTexture(shared->registrar, &info);
  }
  if (id < 0) {
    texture->gpu = false;
    info.type = kFlutterDesktopPixelBufferTexture;
    info.pixel_buffer_config = {CopyPixels, texture.get()};
    id = FlutterDesktopTextureRegistrarRegisterExternalTexture(shared->registrar, &info);
  }
  if (id >= 0) shared->textures.emplace(id, texture);
  return id;
}

int64_t RegisterVideo() { return RegisterTexture(true); }

uint32_t TextureBackend(int64_t id, uint64_t* adapter) {
  auto shared = GetShared();
  auto texture = FindTexture(shared, id);
  if (!texture || !texture->gpu || !adapter) return KD_TEXTURE_CPU;
  *adapter = shared->luid;
  return KD_TEXTURE_D3D11;
}

bool SubmitDxgi(int64_t id, uint64_t adapter,
                uint32_t width, uint32_t height, KdTextureSubmissionGuard guard,
                KdTextureDxgiLease lease) {
  DecodeLease source(lease.context, {lease.release});
  auto shared = GetShared();
  auto texture = FindTexture(shared, id);
  if (!texture || !texture->gpu || !source || !lease.open || adapter != shared->luid ||
      width == 0 || height == 0 || width > D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION ||
      height > D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION) return false;
  auto frame = std::make_shared<Frame>(texture->live_frames);
  frame->source = std::move(source);
  frame->open_source = lease.open;
  frame->width = width;
  frame->height = height;
  return Publish(*shared, id, texture, std::move(frame), guard);
}

KdTextureResources Resources(int64_t id) {
  auto texture = FindTexture(GetShared(), id);
  if (!texture) return {};
  std::lock_guard<std::mutex> lock(texture->mutex);
  return {texture->live_frames->load(), texture->consumed, texture->shared_surfaces_created.load()};
}

void DiscardDxgi(int64_t id, KdTextureDxgiLeasePredicate predicate) {
  auto texture = FindTexture(GetShared(), id);
  if (!texture) return;
  std::shared_ptr<Frame> discarded;
  {
    std::lock_guard<std::mutex> lock(texture->mutex);
    if (texture->latest && texture->latest->source &&
        (!predicate || predicate(texture->latest->source.get()))) {
      discarded = std::move(texture->latest);
      texture->notification_pending = false;
    }
  }
}

bool SubmitBgra(int64_t id, const uint8_t* bytes, size_t length, uint32_t width, uint32_t height,
                size_t stride, KdTextureSubmissionGuard guard);

struct CursorImage {
  int width;
  int height;
  int x;
  int y;
  double scale;
  std::vector<uint8_t> rgba;
};

constexpr int kMaxCursorSize = 1024;
constexpr size_t kCachedCursorShapes = 8;

HCURSOR CreateScaledCursor(const CursorImage& image, UINT dpi) {
  const double factor = (dpi / double(USER_DEFAULT_SCREEN_DPI)) / image.scale;
  if (image.width * factor > kMaxCursorSize || image.height * factor > kMaxCursorSize) {
    return nullptr;
  }
  const int width = std::max(1, static_cast<int>(std::lround(image.width * factor)));
  const int height = std::max(1, static_cast<int>(std::lround(image.height * factor)));
  BITMAPINFO info = {};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = -height;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  HBITMAP color = CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (!color) return nullptr;

  // The alpha cursor uses premultiplied BGRA. The AND mask covers clear pixels.
  const size_t mask_stride = ((width + 15) / 16) * 2;
  std::vector<uint8_t> mask(mask_stride * height, 0);
  auto* target = static_cast<uint8_t*>(bits);
  for (int y = 0; y < height; ++y) {
    for (int x = 0; x < width; ++x) {
      const int sx = x * image.width / width;
      const int sy = y * image.height / height;
      const auto* source = image.rgba.data() + (sy * image.width + sx) * 4;
      *target++ = source[2];
      *target++ = source[1];
      *target++ = source[0];
      *target++ = source[3];
      if (source[3] == 0) {
        mask[y * mask_stride + x / 8] |= static_cast<uint8_t>(0x80 >> (x % 8));
      }
    }
  }
  HBITMAP and_mask = CreateBitmap(width, height, 1, 1, mask.data());
  HCURSOR cursor = nullptr;
  if (and_mask) {
    ICONINFO icon = {};
    icon.xHotspot = std::min(width - 1, static_cast<int>(std::lround(image.x * factor)));
    icon.yHotspot = std::min(height - 1, static_cast<int>(std::lround(image.y * factor)));
    icon.hbmMask = and_mask;
    icon.hbmColor = color;
    cursor = CreateIconIndirect(&icon);
    DeleteObject(and_mask);
  }
  DeleteObject(color);
  return cursor;
}

class CursorOverride {
 public:
  explicit CursorOverride(HWND window) : window_(window) {}

  ~CursorOverride() {
    Restore();
    if (subclassed_) RemoveWindowSubclass(window_, WindowProc, kSubclassId);
  }

  bool Set(CursorImage image) {
    if (!subclassed_) {
      if (!SetWindowSubclass(window_, WindowProc, kSubclassId, reinterpret_cast<DWORD_PTR>(this))) {
        return false;
      }
      subclassed_ = true;
    }
    auto entry = std::find_if(cache_.begin(), cache_.end(), [&](const CachedCursor& item) {
      const auto& old = item.image;
      return old.width == image.width && old.height == image.height &&
             old.x == image.x && old.y == image.y && old.scale == image.scale &&
             old.rgba == image.rgba;
    });
    if (entry == cache_.end()) {
      cache_.emplace_front(std::move(image));
    } else {
      cache_.splice(cache_.begin(), cache_, entry);
    }
    auto& selected = cache_.front();
    const auto cursor = selected.ForDpi(Dpi());
    if (!cursor) {
      if (&selected != active_ && selected.handles.empty()) cache_.pop_front();
      return false;
    }
    active_ = &selected;
    if (PointerOverView()) Apply(cursor);
    if (cache_.size() > kCachedCursorShapes) {
      auto victim = std::prev(cache_.end());
      if (victim->Owns(GetCursor())) --victim;
      if (victim->Owns(last_applied_)) last_applied_ = nullptr;
      cache_.erase(victim);
    }
    return true;
  }

  void Restore() {
    active_ = nullptr;
    if (last_applied_ && GetCursor() == last_applied_) {
      ::SetCursor(LoadCursorW(nullptr, IDC_ARROW));
    }
    last_applied_ = nullptr;
  }

 private:
  struct CachedCursor {
    explicit CachedCursor(CursorImage image) : image(std::move(image)) {}
    ~CachedCursor() {
      for (const auto& entry : handles) DestroyCursor(entry.second);
    }

    HCURSOR ForDpi(UINT dpi) {
      auto existing = handles.find(dpi);
      if (existing != handles.end()) return existing->second;
      auto cursor = CreateScaledCursor(image, dpi);
      if (cursor) handles.emplace(dpi, cursor);
      return cursor;
    }

    bool Owns(HCURSOR cursor) const {
      return std::any_of(handles.begin(), handles.end(),
                         [cursor](const auto& entry) { return entry.second == cursor; });
    }

    CursorImage image;
    std::map<UINT, HCURSOR> handles;
  };

  UINT Dpi() const {
    const UINT dpi = GetDpiForWindow(window_);
    return dpi ? dpi : USER_DEFAULT_SCREEN_DPI;
  }

  bool PointerOverView() const {
    POINT point = {};
    return GetCapture() == window_ ||
           (GetCursorPos(&point) && WindowFromPoint(point) == window_);
  }

  void Apply(HCURSOR cursor) {
    ::SetCursor(cursor ? cursor : LoadCursorW(nullptr, IDC_ARROW));
    last_applied_ = cursor;
  }

  static LRESULT CALLBACK WindowProc(HWND window, UINT msg, WPARAM wp, LPARAM lp,
                                     UINT_PTR, DWORD_PTR context) {
    auto* self = reinterpret_cast<CursorOverride*>(context);
    if (msg == WM_NCDESTROY) {
      self->Restore();
      RemoveWindowSubclass(window, WindowProc, kSubclassId);
      self->subclassed_ = false;
      self->window_ = nullptr;
    }
    if (msg == WM_SETCURSOR && LOWORD(lp) == HTCLIENT && self->active_) {
      self->Apply(self->active_->ForDpi(self->Dpi()));
      return TRUE;
    }
    const LRESULT result = DefSubclassProc(window, msg, wp, lp);
    if (msg == WM_DPICHANGED_AFTERPARENT && self->active_ && self->PointerOverView()) {
      self->Apply(self->active_->ForDpi(self->Dpi()));
    }
    return result;
  }

  static constexpr UINT_PTR kSubclassId = 1;
  HWND window_;
  bool subclassed_ = false;
  std::list<CachedCursor> cache_;
  CachedCursor* active_ = nullptr;
  HCURSOR last_applied_ = nullptr;
};

template <typename T>
const T* CursorArgument(const flutter::EncodableMap& args, const char* name) {
  auto value = args.find(flutter::EncodableValue(name));
  return value == args.end() ? nullptr : std::get_if<T>(&value->second);
}

class KdTexturePlugin : public flutter::Plugin {
 public:
  KdTexturePlugin(flutter::PluginRegistrarWindows* registrar, FlutterDesktopPluginRegistrarRef raw) {
    shared_ = std::make_shared<Shared>();
    shared_->registrar = FlutterDesktopRegistrarGetTextureRegistrar(raw);
    if (auto view = registrar->GetView()) {
      view_ = view;
      cursor_ = std::make_unique<CursorOverride>(view->GetNativeWindow());
    }
    { std::lock_guard<std::mutex> lock(global_mutex); current = shared_; }
    channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        registrar->messenger(), "kubedesk/texture", &flutter::StandardMethodCodec::GetInstance());
    channel_->SetMethodCallHandler([this](const auto& call, auto result) { Handle(call, std::move(result)); });
  }
  ~KdTexturePlugin() override {
    if (timer_) KillTimer(nullptr, timer_);
    poll_sdk = nullptr;
    if (shutdown_) shutdown_();
    std::lock_guard<std::mutex> lock(shared_->mutex);
    shared_->active = false;
    for (auto& [id, texture] : shared_->textures) {
      UnregisterTexture(*shared_, id, std::move(texture));
    }
    shared_->textures.clear();
    { std::lock_guard<std::mutex> global_lock(global_mutex); current.reset(); }
    // Generated FFI finalizers can outlive the plugin; retain the loaded image.
  }
 private:
  void Handle(const flutter::MethodCall<flutter::EncodableValue>& call,
              std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    using Value = flutter::EncodableValue;
    using Map = flutter::EncodableMap;
    if (call.method_name() == "initialize") {
      wchar_t executable[32768];
      DWORD size = GetModuleFileNameW(nullptr, executable, 32768);
      if (size == 0 || size == 32768) { result->Error("native_library", "Cannot locate executable"); return; }
      std::wstring path(executable, size);
      path = path.substr(0, path.find_last_of(L"\\/") + 1) + L"kd_flutter.dll";
      if (!library_) {
        library_ = LoadLibraryExW(path.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
        if (!library_) { result->Error("native_library", "Cannot load bundled kd_flutter.dll"); return; }
        auto initialize = reinterpret_cast<KdFlutterInitialize>(GetProcAddress(library_, "kd_flutter_initialize"));
        poll_sdk = reinterpret_cast<KdFlutterPoll>(GetProcAddress(library_, "kd_flutter_poll"));
        shutdown_ = reinterpret_cast<KdFlutterShutdown>(GetProcAddress(library_, "kd_flutter_shutdown"));
        const KdTextureCallbacks callbacks = {1, sizeof(KdTextureCallbacks), kd_texture_register, kd_texture_submit_bgra, kd_texture_unregister};
        if (!initialize || !poll_sdk || !shutdown_ || !initialize(&callbacks)) { result->Error("native_abi", "Incompatible native texture ABI"); return; }
        auto set_surfaces = reinterpret_cast<KdFlutterSetTextureSurfaceCallbacks>(
            GetProcAddress(library_, "kd_flutter_set_texture_surface_callbacks"));
        if (set_surfaces) {
          ComPtr<IDXGIAdapter> adapter;
          if (view_) adapter.Attach(view_->GetGraphicsAdapter());
          ComPtr<IDXGIAdapter1> adapter1;
          DXGI_ADAPTER_DESC1 desc = {};
          if (adapter && SUCCEEDED(adapter.As(&adapter1)) && SUCCEEDED(adapter1->GetDesc1(&desc)) &&
              !(desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) {
            shared_->adapter = adapter;
            shared_->luid = (uint64_t(uint32_t(desc.AdapterLuid.HighPart)) << 32) | desc.AdapterLuid.LowPart;
          }
          const KdTextureSurfaceCallbacks surfaces = {
            4, sizeof(KdTextureSurfaceCallbacks), RegisterVideo, TextureBackend, SubmitBgra, nullptr, SubmitDxgi, Resources, DiscardDxgi,
          };
          set_surfaces(&surfaces);
        }
        timer_ = SetTimer(nullptr, 0, 4, Tick);
        if (!timer_) { result->Error("native_timer", "Cannot start SDK executor timer"); return; }
      }
      const int length = WideCharToMultiByte(CP_UTF8, 0, path.data(), static_cast<int>(path.size()), nullptr, 0, nullptr, nullptr);
      std::string utf8(length, '\0');
      WideCharToMultiByte(CP_UTF8, 0, path.data(), static_cast<int>(path.size()), utf8.data(), length, nullptr, nullptr);
      result->Success(Value(utf8));
    } else if (call.method_name() == "setCursor") {
      const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
      const auto* width = args ? CursorArgument<int32_t>(*args, "width") : nullptr;
      const auto* height = args ? CursorArgument<int32_t>(*args, "height") : nullptr;
      const auto* x = args ? CursorArgument<int32_t>(*args, "hotspotX") : nullptr;
      const auto* y = args ? CursorArgument<int32_t>(*args, "hotspotY") : nullptr;
      const auto* scale = args ? CursorArgument<double>(*args, "imageScale") : nullptr;
      const auto* rgba = args ? CursorArgument<std::vector<uint8_t>>(*args, "rgba") : nullptr;
      if (!width || !height || !x || !y || !scale || !rgba ||
          *width < 1 || *height < 1 || *width > kMaxCursorSize || *height > kMaxCursorSize ||
          *x < 0 || *x >= *width || *y < 0 || *y >= *height ||
          !std::isfinite(*scale) || *scale <= 0 || *width / *scale > kMaxCursorSize ||
          *height / *scale > kMaxCursorSize || rgba->size() != size_t(*width) * *height * 4) {
        result->Error("invalid_cursor", "Invalid cursor bitmap");
        return;
      }
      bool visible = false;
      for (size_t i = 3; i < rgba->size() && !visible; i += 4) visible = (*rgba)[i] != 0;
      if (!cursor_ || (visible && !cursor_->Set({*width, *height, *x, *y, *scale, *rgba}))) {
        result->Error("native_cursor", "Cannot create or activate the cursor");
        return;
      }
      if (!visible) cursor_->Restore();
      result->Success();
    } else if (call.method_name() == "restoreCursor") {
      if (cursor_) cursor_->Restore();
      result->Success();
    } else if (call.method_name() == "permissions") {
      result->Success(Value(Map{{Value("applicable"), Value(false)}, {Value("screenRecording"), Value(true)}, {Value("accessibility"), Value(true)}}));
    } else if (call.method_name() == "openSettings") {
      result->Success();
    } else if (call.method_name() == "diagnostics") {
      std::lock_guard<std::mutex> lock(shared_->mutex);
      const auto& counts = shared_->diagnostics;
      const auto native = counts.native.load();
      const auto uploads = counts.cpu_upload.load();
      const auto pixels = counts.pixel_buffer.load();
      result->Success(Value(Map{{Value("textures"), Value(static_cast<int64_t>(shared_->textures.size()))},
          {Value("submitted"), Value(static_cast<int64_t>(counts.submitted.load()))},
          {Value("consumed"), Value(static_cast<int64_t>(native + uploads + pixels))},
          {Value("nativeConsumed"), Value(static_cast<int64_t>(native))},
          {Value("cpuUploadConsumed"), Value(static_cast<int64_t>(uploads))},
          {Value("pixelBufferConsumed"), Value(static_cast<int64_t>(pixels))},
          {Value("cpuSubmittedAfterNative"), Value(static_cast<int64_t>(counts.cpu_submitted_after_native.load()))},
          {Value("sharedSurfacesCreated"), Value(static_cast<int64_t>(counts.surfaces.load()))},
          {Value("superseded"), Value(static_cast<int64_t>(counts.superseded.load()))},
          {Value("uploadTimeouts"), Value(static_cast<int64_t>(counts.upload_timeouts.load()))},
          {Value("uploadBlocked"), Value(static_cast<int64_t>(counts.upload_blocked.load()))},
          {Value("maxUploadUs"), Value(static_cast<int64_t>(counts.max_upload_us.load()))},
          {Value("dartPixelBytes"), Value(int64_t{0})}}));
    } else { result->NotImplemented(); }
  }
  std::shared_ptr<Shared> shared_;
  flutter::FlutterView* view_ = nullptr;
  std::unique_ptr<CursorOverride> cursor_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HMODULE library_ = nullptr;
  KdFlutterShutdown shutdown_ = nullptr;
  UINT_PTR timer_ = 0;
};
}  // namespace

int64_t kd_texture_register(void) {
  return RegisterTexture(false);
}
namespace {
bool SubmitBgra(int64_t id, const uint8_t* bytes, size_t length, uint32_t width, uint32_t height,
                size_t stride, KdTextureSubmissionGuard guard) {
  if (!bytes || width == 0 || height == 0 || width > 16384 || height > 16384 ||
      stride < size_t(width) * 4 || stride > SIZE_MAX / height || length < stride * height) return false;
  auto shared = GetShared();
  auto texture = FindTexture(shared, id);
  if (!texture) return false;
  auto frame = std::make_shared<Frame>(texture->live_frames);
  frame->width = width; frame->height = height;
  const size_t row_bytes = size_t(width) * 4;
  frame->pixels.resize(row_bytes * height);
  if (texture->gpu) {
    for (size_t y = 0; y < height; ++y) {
      std::memcpy(frame->pixels.data() + y * row_bytes, bytes + y * stride, row_bytes);
    }
    return Publish(*shared, id, texture, std::move(frame), guard);
  }
  // PixelBuffer textures use RGBA. The common Rust ABI supplies BGRA.
  for (size_t y = 0; y < height; ++y) {
    for (size_t x = 0; x < width; ++x) {
      const auto* source = bytes + y * stride + x * 4;
      auto* target = frame->pixels.data() + (y * width + x) * 4;
      target[0] = source[2]; target[1] = source[1]; target[2] = source[0]; target[3] = source[3];
    }
  }
  return Publish(*shared, id, texture, std::move(frame), guard);
}
}  // namespace

bool kd_texture_submit_bgra(int64_t id, const uint8_t* bytes, size_t length,
                           uint32_t width, uint32_t height, size_t stride) {
  return SubmitBgra(id, bytes, length, width, height, stride, {});
}
void kd_texture_unregister(int64_t id) {
  auto shared = GetShared();
  if (!shared) return;
  std::lock_guard<std::mutex> lock(shared->mutex);
  auto entry = shared->textures.find(id);
  if (!shared->active || entry == shared->textures.end()) return;
  auto texture = std::move(entry->second);
  shared->textures.erase(entry);
  UnregisterTexture(*shared, id, std::move(texture));
}
void KdTexturePluginCApiRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef registrar) {
  auto* wrapped = flutter::PluginRegistrarManager::GetInstance()->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  wrapped->AddPlugin(std::make_unique<KdTexturePlugin>(wrapped, registrar));
}
