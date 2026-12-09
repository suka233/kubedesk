#include "app_file_drop.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <ole2.h>
#include <shellapi.h>

#include <atomic>
#include <cstdint>
#include <utility>

#include "utils.h"

namespace {

using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;

const Value* Find(const Map& args, const char* name) {
  const auto found = args.find(Value(name));
  return found == args.end() ? nullptr : &found->second;
}

bool Flag(const Map& args, const char* name) {
  const auto* value = Find(args, name);
  const auto* flag = value ? std::get_if<bool>(value) : nullptr;
  return flag && *flag;
}

int64_t Number(const Map& args, const char* name) {
  const auto* value = Find(args, name);
  if (!value) return -1;
  if (const auto* large = std::get_if<int64_t>(value)) return *large;
  if (const auto* integer = std::get_if<int32_t>(value)) return *integer;
  return -1;
}

class DropFiles {
 public:
  explicit DropFiles(IDataObject* object) {
    FORMATETC format = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    available_ = SUCCEEDED(object->GetData(&format, &medium_));
  }

  ~DropFiles() {
    if (available_) ReleaseStgMedium(&medium_);
  }

  UINT Count() const {
    return available_ && medium_.tymed == TYMED_HGLOBAL && medium_.hGlobal
        ? DragQueryFileW(Drop(), 0xFFFFFFFFu, nullptr, 0) : 0;
  }

  flutter::EncodableList Paths() const {
    flutter::EncodableList paths;
    const UINT count = Count();
    if (count > 4096) return {};
    for (UINT index = 0; index < count; ++index) {
      const UINT length = DragQueryFileW(Drop(), index, nullptr, 0);
      if (!length || length > 32767) return {};
      std::wstring path(static_cast<size_t>(length) + 1, L'\0');
      if (DragQueryFileW(Drop(), index, path.data(), length + 1) != length) {
        return {};
      }
      std::string utf8 = Utf8FromUtf16(path.c_str());
      if (utf8.empty()) return {};
      paths.emplace_back(std::move(utf8));
    }
    return paths;
  }

 private:
  HDROP Drop() const { return reinterpret_cast<HDROP>(medium_.hGlobal); }

  STGMEDIUM medium_{};
  bool available_ = false;
};

bool PressedOutside(HWND frame) {
  POINT cursor;
  RECT bounds;
  return GetForegroundWindow() == frame && (GetAsyncKeyState(VK_LBUTTON) & 0x8000)
      && GetCursorPos(&cursor) && GetWindowRect(frame, &bounds)
      && !PtInRect(&bounds, cursor);
}

int StartDrag(AppFileDrops::Window window, uint64_t token) {
  if (!PressedOutside(window.frame)) return 0;
  const HMODULE library = GetModuleHandleW(L"kd_flutter.dll");
  if (!library) return -1;
  using Start = int (*)(uint64_t);
  const auto start = reinterpret_cast<Start>(
      GetProcAddress(library, "kd_app_view_start_file_drag"));
  if (!start) return -1;

  // OLE consumes the actual release. Balance Flutter's captured pointer first.
  POINT cursor;
  if (GetCursorPos(&cursor) && ScreenToClient(window.view, &cursor)) {
    SendMessageW(window.view, WM_LBUTTONUP, 0, MAKELPARAM(cursor.x, cursor.y));
  }
  if (GetCapture() == window.view) ReleaseCapture();
  return start(token);
}

}  // namespace

class AppFileDrops::Target final : public IDropTarget {
 public:
  Target(AppFileDrops& owner, int64_t view_id, HWND hwnd)
      : owner_(owner), view_id_(view_id), hwnd_(hwnd) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** object) override {
    *object = nullptr;
    if (iid != IID_IUnknown && iid != IID_IDropTarget) return E_NOINTERFACE;
    *object = static_cast<IDropTarget*>(this);
    AddRef();
    return S_OK;
  }

  ULONG STDMETHODCALLTYPE AddRef() override { return ++references_; }

  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG remaining = --references_;
    if (remaining == 0) delete this;
    return remaining;
  }

  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* object, DWORD, POINTL point,
                                      DWORD* effect) override {
    count_ = DropFiles(object).Count();
    return DragOver(0, point, effect);
  }

  HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL point, DWORD* effect) override {
    const bool accepted = Accepts(*effect);
    *effect = accepted ? DROPEFFECT_COPY : DROPEFFECT_NONE;
    if (count_) {
      POINT local = {point.x, point.y};
      ScreenToClient(hwnd_, &local);
      const double scale = FlutterDesktopGetDpiForHWND(hwnd_) / 96.0;
      owner_.Report("hover", view_id_, {
          {Value("x"), Value(local.x / scale)},
          {Value("y"), Value(local.y / scale)},
          {Value("count"), Value(static_cast<int64_t>(count_))},
          {Value("accept"), Value(accepted)},
      });
    }
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE DragLeave() override {
    if (count_) owner_.Report("leave", view_id_, {});
    count_ = 0;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE Drop(IDataObject* object, DWORD, POINTL point,
                                 DWORD* effect) override {
    const bool accepted = Accepts(*effect);
    DragLeave();
    *effect = DROPEFFECT_NONE;
    if (!accepted) return S_OK;
    auto paths = DropFiles(object).Paths();
    if (paths.empty()) return S_OK;
    POINT local = {point.x, point.y};
    if (!ScreenToClient(hwnd_, &local)) return S_OK;
    const double scale = FlutterDesktopGetDpiForHWND(hwnd_) / 96.0;
    owner_.Report("drop", view_id_, {
        {Value("paths"), Value(std::move(paths))},
        {Value("x"), Value(local.x / scale)},
        {Value("y"), Value(local.y / scale)},
    });
    *effect = DROPEFFECT_COPY;
    return S_OK;
  }

  HWND hwnd() const { return hwnd_; }
  void SetAccept(bool accept) { accept_ = accept; }

 private:
  bool Accepts(DWORD effect) const {
    return accept_ && count_ > 0 && count_ <= 4096 && (effect & DROPEFFECT_COPY);
  }

  std::atomic<ULONG> references_{1};
  AppFileDrops& owner_;
  const int64_t view_id_;
  const HWND hwnd_;
  UINT count_ = 0;
  bool accept_ = false;
};

AppFileDrops::AppFileDrops(flutter::BinaryMessenger* messenger,
                           std::function<Window(int64_t)> find_window)
    : ole_ready_(SUCCEEDED(OleInitialize(nullptr))),
      find_window_(std::move(find_window)),
      channel_(messenger, "kubedesk/app-view-files",
               &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    Handle(call, std::move(result));
  });
}

AppFileDrops::~AppFileDrops() {
  channel_.SetMethodCallHandler(nullptr);
  while (!targets_.empty()) Remove(targets_.begin()->first);
  if (ole_ready_) OleUninitialize();
}

void AppFileDrops::Remove(int64_t view_id) {
  const auto found = targets_.find(view_id);
  if (found == targets_.end()) return;
  auto* target = found->second;
  targets_.erase(found);
  RevokeDragDrop(target->hwnd());
  target->Release();
}

bool AppFileDrops::Configure(int64_t view_id, Window window, bool accept) {
  if (!ole_ready_ || !window.view) return false;
  const auto found = targets_.find(view_id);
  if (found != targets_.end()) {
    found->second->SetAccept(accept);
    return true;
  }
  auto* target = new Target(*this, view_id, window.view);
  target->SetAccept(accept);
  if (FAILED(RegisterDragDrop(window.view, target))) {
    target->Release();
    return false;
  }
  targets_.emplace(view_id, target);
  return true;
}

void AppFileDrops::Handle(const flutter::MethodCall<Value>& call,
                          std::unique_ptr<Result> result) {
  const auto* args = std::get_if<Map>(call.arguments());
  const int64_t view_id = args ? Number(*args, "viewId") : -1;
  if (!args || view_id < 0) {
    result->Success(Value(false));
    return;
  }
  const Window window = find_window_(view_id);
  const auto& method = call.method_name();
  if (method == "configure") {
    if (Flag(*args, "registered")) {
      result->Success(Value(Configure(view_id, window, Flag(*args, "accept"))));
    } else {
      Remove(view_id);
      result->Success(Value(true));
    }
  } else if (method == "pressedOutside") {
    result->Success(Value(window.frame && PressedOutside(window.frame)));
  } else if (method == "startDrag") {
    const int64_t token = Number(*args, "token");
    if (!ole_ready_ || !window.frame || !window.view || token <= 0) {
      result->Success(Value(false));
      return;
    }
    const int outcome = StartDrag(window, static_cast<uint64_t>(token));
    if (outcome < 0) {
      result->Error("file_drag", "Could not start a native file drag.");
    } else {
      result->Success(Value(outcome != 0));
    }
  } else {
    result->NotImplemented();
  }
}

void AppFileDrops::Report(const char* method, int64_t view_id, Map event) {
  event.emplace(Value("viewId"), Value(view_id));
  channel_.InvokeMethod(method, std::make_unique<Value>(std::move(event)));
}
