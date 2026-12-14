#include "include/kd_texture/kd_texture_plugin_c_api.h"
#include "../native/kd_texture.h"

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <flutter_texture_registrar.h>
#include <windows.h>
#include <commctrl.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <wrl/client.h>

#include <algorithm>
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
#include <vector>

namespace {
using Microsoft::WRL::ComPtr;

struct Frame {
  std::vector<uint8_t> rgba;
  ComPtr<ID3D11Texture2D> surface;
  HANDLE handle = nullptr;
  size_t width = 0;
  size_t height = 0;
};
struct Texture {
  std::mutex mutex;
  bool gpu = false;
  bool notification_pending = false;
  std::shared_ptr<Frame> latest;
  uint64_t submitted = 0;
  uint64_t consumed = 0;
};
struct Lease {
  FlutterDesktopPixelBuffer buffer = {};
  std::shared_ptr<Frame> frame;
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

  bool EnsureUploadDevice() {
    if (upload_device && SUCCEEDED(upload_device->GetDeviceRemovedReason())) return true;
    if (!adapter) return false;
    upload_device.Reset();
    upload_context.Reset();
    return SUCCEEDED(D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT, nullptr, 0,
        D3D11_SDK_VERSION, &upload_device, nullptr, &upload_context));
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
  lease->buffer.buffer = lease->frame->rgba.data();
  lease->buffer.width = lease->frame->width;
  lease->buffer.height = lease->frame->height;
  lease->buffer.release_context = lease;
  lease->buffer.release_callback = [](void* value) { delete static_cast<Lease*>(value); };
  texture->consumed++;
  return &lease->buffer;
}

const FlutterDesktopGpuSurfaceDescriptor* CopySurface(size_t, size_t, void* context) {
  auto* texture = static_cast<Texture*>(context);
  std::lock_guard<std::mutex> lock(texture->mutex);
  texture->notification_pending = false;
  if (!texture->latest) return nullptr;
  // Flutter may read the descriptor after invoking its release callback.
  thread_local FlutterDesktopGpuSurfaceDescriptor descriptor;
  descriptor = {};
  descriptor.struct_size = sizeof(descriptor);
  descriptor.handle = texture->latest->handle;
  descriptor.width = descriptor.visible_width = texture->latest->width;
  descriptor.height = descriptor.visible_height = texture->latest->height;
  descriptor.format = kFlutterDesktopPixelFormatBGRA8888;
  descriptor.release_context = new std::shared_ptr<Frame>(texture->latest);
  descriptor.release_callback = [](void* value) { delete static_cast<std::shared_ptr<Frame>*>(value); };
  texture->consumed++;
  return &descriptor;
}

bool WaitForUpload(Shared& shared) {
  D3D11_QUERY_DESC desc = {D3D11_QUERY_EVENT, 0};
  ComPtr<ID3D11Query> query;
  if (FAILED(shared.upload_device->CreateQuery(&desc, &query))) return false;
  shared.upload_context->End(query.Get());
  shared.upload_context->Flush();
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(50);
  do {
    BOOL ready = FALSE;
    const HRESULT status = shared.upload_context->GetData(
        query.Get(), &ready, sizeof(ready), D3D11_ASYNC_GETDATA_DONOTFLUSH);
    if (FAILED(status)) return false;
    if (ready) return SUCCEEDED(shared.upload_device->GetDeviceRemovedReason());
    std::this_thread::sleep_for(std::chrono::microseconds(150));
  } while (std::chrono::steady_clock::now() < deadline);
  return false;
}

bool Upload(Shared& shared, Frame& frame, const uint8_t* bytes, size_t stride) {
  std::lock_guard<std::mutex> lock(shared.upload_mutex);
  if (!shared.EnsureUploadDevice() || stride > UINT_MAX) return false;
  D3D11_TEXTURE2D_DESC desc = {};
  desc.Width = static_cast<UINT>(frame.width);
  desc.Height = static_cast<UINT>(frame.height);
  desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
  desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
  D3D11_SUBRESOURCE_DATA input = {bytes, static_cast<UINT>(stride), 0};
  ComPtr<IDXGIResource> resource;
  return SUCCEEDED(shared.upload_device->CreateTexture2D(&desc, &input, &frame.surface)) &&
      SUCCEEDED(frame.surface.As(&resource)) && SUCCEEDED(resource->GetSharedHandle(&frame.handle)) &&
      WaitForUpload(shared);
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
    texture->latest.reset();
  }
  // The engine may still call into this texture until its raster task runs.
  // Frames already handed to the rasterizer have leases of their own.
  auto* retained = new std::shared_ptr<Texture>(std::move(texture));
  FlutterDesktopTextureRegistrarUnregisterExternalTexture(shared.registrar, id,
      [](void* value) { delete static_cast<std::shared_ptr<Texture>*>(value); }, retained);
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
    texture.latest = std::move(frame);
    texture.submitted++;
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
  if (video && shared->adapter) {
    const uint8_t pixels[16] = {};
    Frame probe;
    probe.width = probe.height = 2;
    texture->gpu = Upload(*shared, probe, pixels, 8);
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

bool SubmitDxgi(int64_t id, const void* resource, uintptr_t handle, uint64_t adapter,
                uint32_t width, uint32_t height, KdTextureSubmissionGuard guard) {
  auto shared = GetShared();
  auto texture = FindTexture(shared, id);
  if (!texture || !texture->gpu || !resource || !handle || adapter != shared->luid ||
      width == 0 || height == 0 || width > D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION ||
      height > D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION) return false;
  auto frame = std::make_shared<Frame>();
  frame->surface = static_cast<ID3D11Texture2D*>(const_cast<void*>(resource));
  frame->handle = reinterpret_cast<HANDLE>(handle);
  frame->width = width;
  frame->height = height;
  // Preflight the same shared-handle import that the raster device will use.
  {
    std::lock_guard<std::mutex> lock(shared->upload_mutex);
    ComPtr<ID3D11Texture2D> opened;
    if (!shared->EnsureUploadDevice() ||
        FAILED(shared->upload_device->OpenSharedResource(frame->handle, IID_PPV_ARGS(&opened)))) return false;
  }
  return Publish(*shared, id, texture, std::move(frame), guard);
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
            1, sizeof(KdTextureSurfaceCallbacks), RegisterVideo, TextureBackend, SubmitBgra, nullptr, SubmitDxgi,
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
      int64_t submitted = 0, consumed = 0;
      std::lock_guard<std::mutex> lock(shared_->mutex);
      for (const auto& entry : shared_->textures) {
        std::lock_guard<std::mutex> texture_lock(entry.second->mutex);
        submitted += static_cast<int64_t>(entry.second->submitted);
        consumed += static_cast<int64_t>(entry.second->consumed);
      }
      result->Success(Value(Map{{Value("textures"), Value(static_cast<int64_t>(shared_->textures.size()))},
          {Value("submitted"), Value(submitted)}, {Value("consumed"), Value(consumed)}, {Value("dartPixelBytes"), Value(int64_t{0})}}));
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
  auto frame = std::make_shared<Frame>();
  frame->width = width; frame->height = height;
  if (texture->gpu) {
    // Keep the registered Flutter ID when decoding falls back to system memory.
    return Upload(*shared, *frame, bytes, stride) && Publish(*shared, id, texture, std::move(frame), guard);
  }
  frame->rgba.resize(size_t(width) * height * 4);
  // PixelBuffer textures use RGBA. The common Rust ABI supplies BGRA.
  for (size_t y = 0; y < height; ++y) {
    for (size_t x = 0; x < width; ++x) {
      const auto* source = bytes + y * stride + x * 4;
      auto* target = frame->rgba.data() + (y * width + x) * 4;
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
