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
    result_ = object->GetData(&format, &medium_);
  }

  ~DropFiles() {
    if (SUCCEEDED(result_)) ReleaseStgMedium(&medium_);
  }

  HRESULT result() const { return result_; }

  UINT Count() const {
    return SUCCEEDED(result_) && medium_.tymed == TYMED_HGLOBAL && medium_.hGlobal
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
  HRESULT result_;
};

const char* DragBlocker(HWND frame) {
  if (!frame) return "no_window";
  if (!(GetAsyncKeyState(VK_LBUTTON) & 0x8000)) return "button_released";
  if (GetForegroundWindow() != frame) return "not_foreground";
  POINT cursor;
  RECT bounds;
  if (!GetCursorPos(&cursor) || !GetWindowRect(frame, &bounds)) {
    return "pointer_unavailable";
  }
  return PtInRect(&bounds, cursor) ? "inside_window" : nullptr;
}

Map StartDrag(AppFileDrops::Window window, uint64_t token) {
  if (const char* blocked = DragBlocker(window.frame)) {
    return {{Value("status"), Value(blocked)}};
  }
  const HMODULE library = GetModuleHandleW(L"kd_flutter.dll");
  if (!library) {
    const DWORD error = GetLastError();
    return {{Value("status"), Value("no_library")},
            {Value("win32_error"), Value(static_cast<int64_t>(error))}};
  }
  using Start = int (*)(uint64_t);
  const auto start = reinterpret_cast<Start>(
      GetProcAddress(library, "kd_app_view_start_file_drag"));
  if (!start) {
    const DWORD error = GetLastError();
    return {{Value("status"), Value("no_entry_point")},
            {Value("win32_error"), Value(static_cast<int64_t>(error))}};
  }

  // OLE consumes the actual release. Balance Flutter's captured pointer first.
  POINT cursor;
  if (GetCursorPos(&cursor) && ScreenToClient(window.view, &cursor)) {
    SendMessageW(window.view, WM_LBUTTONUP, 0, MAKELPARAM(cursor.x, cursor.y));
  }
  if (GetCapture() == window.view) ReleaseCapture();
  const int outcome = start(token);
  const char* status = "failed";
  switch (outcome) {
    case 1:
      status = "dropped";
      break;
    case 0:
      status = "cancelled";
      break;
    case -2:
      status = "no_selection";
      break;
  }
  return {{Value("status"), Value(status)},
          {Value("result_code"), Value(outcome)}};
}

}  // namespace

class AppFileDrops::Target final : public IDropTarget {
 public:
  Target(AppFileDrops& owner, int64_t view_id, Window window)
      : owner_(owner), view_id_(view_id), window_(window) {}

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
    const DropFiles files(object);
    count_ = files.Count();
    owner_.Report("dragEnter", view_id_, {
        {Value("count"), Value(static_cast<int64_t>(count_))},
        {Value("hresult"), Value(static_cast<int64_t>(files.result()))},
        {Value("accept"), Value(Accepts(count_, *effect))},
    });
    return DragOver(0, point, effect);
  }

  HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL point, DWORD* effect) override {
    const bool accepted = Accepts(count_, *effect);
    *effect = accepted ? DROPEFFECT_COPY : DROPEFFECT_NONE;
    if (count_) {
      POINT local = {point.x, point.y};
      ScreenToClient(window_.view, &local);
      const double scale = FlutterDesktopGetDpiForHWND(window_.view) / 96.0;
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
    const DropFiles files(object);
    const UINT count = files.Count();
    POINT local = {point.x, point.y};
    auto paths = Accepts(count, *effect) && ScreenToClient(window_.view, &local)
        ? files.Paths() : flutter::EncodableList{};
    DragLeave();
    *effect = paths.empty() ? DROPEFFECT_NONE : DROPEFFECT_COPY;
    owner_.Report("dropResult", view_id_, {
        {Value("count"), Value(static_cast<int64_t>(count))},
        {Value("hresult"), Value(static_cast<int64_t>(files.result()))},
        {Value("accept"), Value(!paths.empty())},
    });
    if (paths.empty()) return S_OK;
    const double scale = FlutterDesktopGetDpiForHWND(window_.view) / 96.0;
    owner_.Report("drop", view_id_, {
        {Value("paths"), Value(std::move(paths))},
        {Value("x"), Value(local.x / scale)},
        {Value("y"), Value(local.y / scale)},
    });
    return S_OK;
  }

  Window window() const { return window_; }
  void SetAccept(bool accept) { accept_ = accept; }

 private:
  bool Accepts(UINT count, DWORD effect) const {
    return accept_ && count > 0 && count <= 4096 && (effect & DROPEFFECT_COPY);
  }

  std::atomic<ULONG> references_{1};
  AppFileDrops& owner_;
  const int64_t view_id_;
  const Window window_;
  UINT count_ = 0;
  bool accept_ = false;
};

AppFileDrops::AppFileDrops(flutter::BinaryMessenger* messenger,
                           std::function<Window(int64_t)> find_window)
    : ole_result_(OleInitialize(nullptr)),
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
  if (SUCCEEDED(ole_result_)) OleUninitialize();
}

void AppFileDrops::Remove(int64_t view_id) {
  const auto found = targets_.find(view_id);
  if (found == targets_.end()) return;
  auto* target = found->second;
  targets_.erase(found);
  const Window window = target->window();
  if (window.view != window.frame) RevokeDragDrop(window.view);
  RevokeDragDrop(window.frame);
  target->Release();
}

HRESULT AppFileDrops::Configure(int64_t view_id, Window window, bool accept,
                                Map& reply) {
  if (FAILED(ole_result_)) return ole_result_;
  if (!window.frame || !window.view) return DRAGDROP_E_INVALIDHWND;
  const auto found = targets_.find(view_id);
  if (found != targets_.end()) {
    found->second->SetAccept(accept);
    return S_FALSE;
  }
  auto* target = new Target(*this, view_id, window);
  target->SetAccept(accept);
  // The frame can receive hit tests through the Flutter child at resize grips.
  // Use the view's coordinates for both registrations.
  const HRESULT frame_result = RegisterDragDrop(window.frame, target);
  reply.emplace(Value("frame_hresult"), Value(static_cast<int64_t>(frame_result)));
  if (FAILED(frame_result)) {
    target->Release();
    return frame_result;
  }
  const HRESULT view_result = window.frame == window.view
      ? S_OK : RegisterDragDrop(window.view, target);
  reply.emplace(Value("view_hresult"), Value(static_cast<int64_t>(view_result)));
  if (FAILED(view_result)) {
    RevokeDragDrop(window.frame);
    target->Release();
    return view_result;
  }
  targets_.emplace(view_id, target);
  return S_OK;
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
    Map reply{{Value("ole_hresult"), Value(static_cast<int64_t>(ole_result_))}};
    if (Flag(*args, "registered")) {
      const HRESULT registration = Configure(view_id, window, Flag(*args, "accept"), reply);
      const char* status = FAILED(registration) ? "failed"
          : registration == S_FALSE ? "updated" : "registered";
      reply.emplace(Value("status"), Value(status));
      reply.emplace(Value("hresult"), Value(static_cast<int64_t>(registration)));
    } else {
      Remove(view_id);
      reply.emplace(Value("status"), Value("removed"));
    }
    result->Success(Value(std::move(reply)));
  } else if (method == "pressedOutside") {
    result->Success(Value(DragBlocker(window.frame) == nullptr));
  } else if (method == "startDrag") {
    const int64_t token = Number(*args, "token");
    if (FAILED(ole_result_)) {
      result->Success(Value(Map{{Value("status"), Value("ole_init_failed")},
                                {Value("ole_hresult"), Value(static_cast<int64_t>(ole_result_))}}));
    } else if (!window.view || token <= 0) {
      result->Success(Value(Map{{Value("status"), Value("invalid_request")}}));
    } else {
      result->Success(Value(StartDrag(window, static_cast<uint64_t>(token))));
    }
  } else {
    result->NotImplemented();
  }
}

void AppFileDrops::Report(const char* method, int64_t view_id, Map event) {
  event.emplace(Value("viewId"), Value(view_id));
  channel_.InvokeMethod(method, std::make_unique<Value>(std::move(event)));
}
