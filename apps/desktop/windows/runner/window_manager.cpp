#include "window_manager.h"

#include <dwmapi.h>
#include <imm.h>
#include <shobjidl.h>

#include <algorithm>
#include <cmath>
#include <functional>
#include <utility>

#include "accessibility_gate.h"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr UINT kKeepWindowOrder =
    SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_NOACTIVATE;
constexpr LONG_PTR kWindowShowState = WS_MINIMIZE | WS_MAXIMIZE;

void MarkFullscreenWindow(HWND hwnd, bool fullscreen) {
  ITaskbarList2* taskbar = nullptr;
  if (SUCCEEDED(CoCreateInstance(__uuidof(TaskbarList), nullptr,
                                 CLSCTX_INPROC_SERVER,
                                 IID_PPV_ARGS(&taskbar)))) {
    if (SUCCEEDED(taskbar->HrInit())) {
      taskbar->MarkFullscreenWindow(hwnd, fullscreen);
    }
    taskbar->Release();
  }
}

bool RestoreWindowPlacement(HWND hwnd, LONG_PTR style,
                            const WINDOWPLACEMENT& placement) {
  // Let SetWindowPlacement restore WS_MAXIMIZE or WS_MINIMIZE itself.
  SetWindowLongPtr(hwnd, GWL_STYLE, style & ~kWindowShowState);
  const BOOL placed = SetWindowPlacement(hwnd, &placement);
  const BOOL framed = SetWindowPos(
      hwnd, nullptr, 0, 0, 0, 0,
      kKeepWindowOrder | SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED);
  return placed && framed;
}

// ---------------------------------------------------------------------------
// Access to the engine's multi-view entry point.
//
// `FlutterDesktopEngineCreateViewController` is exported by flutter_windows.dll
// but not declared in the public header of this Flutter release, so it is
// looked up at run time. When it is missing, extra windows are reported as
// unsupported and the Dart side degrades gracefully.
//
// The properties struct is declared with trailing zeroed padding so that a
// larger layout in the engine reads defaults instead of stack garbage.
// UNVERIFIED on a real Windows machine: see the notes in the task report.
// ---------------------------------------------------------------------------
struct ViewControllerProperties {
  int width;
  int height;
  int reserved[14];
};

using CreateViewControllerFn = FlutterDesktopViewControllerRef (*)(
    FlutterDesktopEngineRef engine, const ViewControllerProperties* properties);

CreateViewControllerFn ResolveCreateViewController() {
  static CreateViewControllerFn fn = []() -> CreateViewControllerFn {
    HMODULE dll = GetModuleHandleW(L"flutter_windows.dll");
    if (!dll) return nullptr;
    return reinterpret_cast<CreateViewControllerFn>(
        GetProcAddress(dll, "FlutterDesktopEngineCreateViewController"));
  }();
  return fn;
}

// ---------------------------------------------------------------------------
// Argument helpers.
// ---------------------------------------------------------------------------
const EncodableValue* Find(const EncodableMap& m, const char* key) {
  auto it = m.find(EncodableValue(std::string(key)));
  return it == m.end() ? nullptr : &it->second;
}

double Num(const EncodableMap& m, const char* key, double fallback = 0) {
  const EncodableValue* v = Find(m, key);
  if (!v) return fallback;
  if (const auto* d = std::get_if<double>(v)) return *d;
  if (const auto* i = std::get_if<int32_t>(v)) return static_cast<double>(*i);
  if (const auto* l = std::get_if<int64_t>(v)) return static_cast<double>(*l);
  return fallback;
}

bool Has(const EncodableMap& m, const char* key) { return Find(m, key) != nullptr; }

bool Bool(const EncodableMap& m, const char* key, bool fallback = false) {
  const EncodableValue* v = Find(m, key);
  if (!v) return fallback;
  if (const auto* b = std::get_if<bool>(v)) return *b;
  return fallback;
}

std::string Str(const EncodableMap& m, const char* key) {
  const EncodableValue* v = Find(m, key);
  if (!v) return std::string();
  if (const auto* s = std::get_if<std::string>(v)) return *s;
  return std::string();
}

int64_t Int(const EncodableMap& m, const char* key, int64_t fallback = -1) {
  const EncodableValue* v = Find(m, key);
  if (!v) return fallback;
  if (const auto* i = std::get_if<int32_t>(v)) return *i;
  if (const auto* l = std::get_if<int64_t>(v)) return *l;
  if (const auto* d = std::get_if<double>(v)) return static_cast<int64_t>(*d);
  return fallback;
}

const std::vector<uint8_t>* Bytes(const EncodableMap& m, const char* key) {
  const EncodableValue* v = Find(m, key);
  return v ? std::get_if<std::vector<uint8_t>>(v) : nullptr;
}

// An icon of |size| pixels made from the PNG picture |png|; null where the
// bytes are not a picture the system reads. (Since Vista an icon can be a PNG,
// and the system takes the PNG as the bits of one.)
HICON IconFromPng(const std::vector<uint8_t>& png, int size) {
  return CreateIconFromResourceEx(const_cast<PBYTE>(png.data()),
                                  static_cast<DWORD>(png.size()), TRUE,
                                  0x00030000, size, size, LR_DEFAULTCOLOR);
}

std::wstring Utf16FromUtf8(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), static_cast<int>(s.size()),
                              nullptr, 0);
  std::wstring out(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), static_cast<int>(s.size()),
                      out.data(), n);
  return out;
}

double ScaleOf(HWND hwnd) { return FlutterDesktopGetDpiForHWND(hwnd) / 96.0; }

// ---------------------------------------------------------------------------
// Floating label that follows the pointer while a tab is dragged outside every
// window.
// ---------------------------------------------------------------------------
class Ghost {
 public:
  static constexpr wchar_t kClass[] = L"KubeDeskDragGhost";

  HWND Show(const std::wstring& title) {
    text_ = title;
    if (!hwnd_) {
      static bool registered = false;
      if (!registered) {
        WNDCLASSW wc = {};
        wc.lpfnWndProc = &Ghost::Proc;
        wc.hInstance = GetModuleHandle(nullptr);
        wc.lpszClassName = kClass;
        wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
        RegisterClassW(&wc);
        registered = true;
      }
      const double scale = GetDpiForSystem() / 96.0;
      width_ = static_cast<int>(220 * scale);
      height_ = static_cast<int>(34 * scale);
      hwnd_ = CreateWindowExW(
          WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT |
              WS_EX_LAYERED,
          kClass, L"", WS_POPUP, 0, 0, width_, height_, nullptr, nullptr,
          GetModuleHandle(nullptr), this);
      if (!hwnd_) return nullptr;
      SetLayeredWindowAttributes(hwnd_, 0, 235, LWA_ALPHA);
    }
    InvalidateRect(hwnd_, nullptr, TRUE);
    Follow();
    ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
    SetTimer(hwnd_, 1, 16, nullptr);
    return hwnd_;
  }

  void Hide() {
    if (!hwnd_) return;
    KillTimer(hwnd_, 1);
    ShowWindow(hwnd_, SW_HIDE);
  }

  HWND handle() const { return hwnd_; }

 private:
  void Follow() {
    POINT p;
    GetCursorPos(&p);
    SetWindowPos(hwnd_, HWND_TOPMOST, p.x + 16, p.y + 20, 0, 0,
                 SWP_NOSIZE | SWP_NOACTIVATE);
  }

  static LRESULT CALLBACK Proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCREATE) {
      auto* cs = reinterpret_cast<CREATESTRUCT*>(lp);
      SetWindowLongPtr(hwnd, GWLP_USERDATA,
                       reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    }
    auto* self = reinterpret_cast<Ghost*>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
    if (self) {
      switch (msg) {
        case WM_TIMER:
          self->Follow();
          return 0;
        case WM_ERASEBKGND:
          return 1;
        case WM_PAINT: {
          PAINTSTRUCT ps;
          HDC dc = BeginPaint(hwnd, &ps);
          RECT r;
          GetClientRect(hwnd, &r);
          HBRUSH fill = CreateSolidBrush(RGB(36, 40, 50));
          HPEN pen = CreatePen(PS_SOLID, 1, RGB(90, 100, 130));
          HGDIOBJ old_brush = SelectObject(dc, fill);
          HGDIOBJ old_pen = SelectObject(dc, pen);
          RoundRect(dc, r.left, r.top, r.right, r.bottom, 14, 14);
          SelectObject(dc, old_pen);
          SelectObject(dc, old_brush);
          DeleteObject(pen);
          DeleteObject(fill);
          SetBkMode(dc, TRANSPARENT);
          SetTextColor(dc, RGB(240, 242, 248));
          SelectObject(dc, GetStockObject(DEFAULT_GUI_FONT));
          RECT t = r;
          t.left += 14;
          t.right -= 10;
          DrawTextW(dc, self->text_.c_str(), -1, &t,
                    DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
          EndPaint(hwnd, &ps);
          return 0;
        }
      }
    }
    return DefWindowProc(hwnd, msg, wp, lp);
  }

  HWND hwnd_ = nullptr;
  std::wstring text_;
  int width_ = 0;
  int height_ = 0;
};

Ghost& TheGhost() {
  static Ghost ghost;
  return ghost;
}

bool IsCloaked(HWND hwnd) {
  DWORD cloaked = 0;
  return SUCCEEDED(DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked,
                                         sizeof(cloaked))) &&
         cloaked != 0;
}

struct EnumContext {
  std::function<void(HWND)> visit;
};

BOOL CALLBACK EnumProc(HWND hwnd, LPARAM lparam) {
  reinterpret_cast<EnumContext*>(lparam)->visit(hwnd);
  return TRUE;
}

}  // namespace

// ---------------------------------------------------------------------------
// ViewWindow
// ---------------------------------------------------------------------------
ViewWindow::ViewWindow(FlutterDesktopEngineRef engine, int /*width*/, int /*height*/)
    : engine_(engine) {}

ViewWindow::~ViewWindow() { DestroyController(); }

HWND ViewWindow::view_hwnd() const {
  return FlutterDesktopViewGetHWND(
      FlutterDesktopViewControllerGetView(controller_));
}

bool ViewWindow::OnCreate() {
  if (!Win32Window::OnCreate()) return false;
  CreateViewControllerFn create = ResolveCreateViewController();
  if (!create) return false;

  RECT frame = GetClientArea();
  ViewControllerProperties props = {};
  props.width = frame.right - frame.left;
  props.height = frame.bottom - frame.top;
  controller_ = create(engine_, &props);
  if (!controller_) return false;

  view_id_ = FlutterDesktopViewControllerGetViewId(controller_);
  const HWND content = view_hwnd();
  InstallAccessibilityGate(content);
  SetChildContent(content);
  FlutterDesktopViewControllerForceRedraw(controller_);
  return true;
}

void ViewWindow::OnDestroy() {
  DestroyController();
  Win32Window::OnDestroy();
}

void ViewWindow::DestroyController() {
  // Clear the member first: destroying the view sends WM_PARENTNOTIFY to this
  // window synchronously, and MessageHandler must not forward it to a
  // controller that is being torn down.
  if (FlutterDesktopViewControllerRef controller =
          std::exchange(controller_, nullptr)) {
    FlutterDesktopViewControllerDestroy(controller);
  }
}

LRESULT ViewWindow::MessageHandler(HWND hwnd, UINT const message,
                                   WPARAM const wparam,
                                   LPARAM const lparam) noexcept {
  LRESULT hooked = 0;
  if (WindowManager::Instance().HandleMessage(hwnd, message, wparam, lparam,
                                              &hooked)) {
    return hooked;
  }
  if (controller_) {
    LRESULT result = 0;
    if (FlutterDesktopViewControllerHandleTopLevelWindowProc(
            controller_, hwnd, message, wparam, lparam, &result)) {
      return result;
    }
  }
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

// ---------------------------------------------------------------------------
// WindowManager
// ---------------------------------------------------------------------------
WindowManager& WindowManager::Instance() {
  static WindowManager instance;
  return instance;
}

void WindowManager::Initialize(FlutterDesktopEngineRef engine) {
  engine_ = engine;
  // The wrapper's messenger adapter is only available through a plugin
  // registrar; use one registered under a name of our own.
  registrar_ = std::make_unique<flutter::PluginRegistrarWindows>(
      FlutterDesktopEngineGetPluginRegistrar(engine, "KubeDeskWindowManager"));
  installation_ = std::make_unique<WindowsInstall>(registrar_->messenger());
  channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      registrar_->messenger(), "kubedesk/windows",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<Result> result) { Handle(call, std::move(result)); });
  guest_link_channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      registrar_->messenger(), "kubedesk/guest-links",
      &flutter::StandardMethodCodec::GetInstance());
  guest_link_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<Result> result) {
        if (call.method_name() != "takePending") {
          result->NotImplemented();
          return;
        }
        result->Success(Value(std::exchange(guest_links_, {})));
      });
}

void WindowManager::ReceiveGuestLink(std::string link) {
  guest_links_.emplace_back(std::move(link));
  if (guest_link_channel_) guest_link_channel_->InvokeMethod("pending", nullptr);
}

void WindowManager::AttachMain(FlutterDesktopViewControllerRef controller,
                               HWND hwnd) {
  main_view_id_ = FlutterDesktopViewControllerGetViewId(controller);
  Entry entry;
  entry.view_id = main_view_id_;
  entry.hwnd = hwnd;
  entry.view_hwnd = FlutterDesktopViewGetHWND(
      FlutterDesktopViewControllerGetView(controller));
  entry.kind = WindowKind::kMain;
  entry.min_size = {940, 620};
  entries_.emplace(main_view_id_, std::move(entry));
}

void WindowManager::DestroyAll() {
  std::vector<int64_t> ids;
  for (auto& [id, entry] : entries_) {
    SetImeSuppression(entry, std::nullopt);
    if (entry.window) ids.push_back(id);
  }
  for (int64_t id : ids) {
    auto it = entries_.find(id);
    if (it == entries_.end()) continue;
    std::unique_ptr<ViewWindow> window = std::move(it->second.window);
    entries_.erase(it);
    window->Destroy();
  }
  zombies_.clear();
  if (ghost_hwnd_) {
    DestroyWindow(ghost_hwnd_);
    ghost_hwnd_ = nullptr;
  }
  channel_.reset();
  guest_link_channel_.reset();
  installation_.reset();
  registrar_.reset();
}

WindowManager::Entry* WindowManager::FindByViewId(int64_t view_id) {
  auto it = entries_.find(view_id);
  return it == entries_.end() ? nullptr : &it->second;
}

WindowManager::Entry* WindowManager::FindByHwnd(HWND hwnd) {
  for (auto& [id, entry] : entries_) {
    if (entry.hwnd == hwnd) return &entry;
  }
  return nullptr;
}

bool WindowManager::SetImeSuppression(Entry& entry,
                                      std::optional<int64_t> owner) {
  // The engine receives keyboard and IME messages on its child HWND.
  if (entry.ime_owner.has_value() != owner.has_value() &&
      !ImmAssociateContextEx(entry.view_hwnd, nullptr, owner ? 0 : IACE_DEFAULT)) {
    return false;
  }
  entry.ime_owner = owner;
  return true;
}

bool WindowManager::KeepsBoundsOnDpiChange(HWND hwnd) {
  const Entry* entry = FindByHwnd(hwnd);
  return entry && (entry->fullscreen || entry->positioning_fullscreen);
}

void WindowManager::Send(const char* method, Map args) {
  if (!channel_) return;
  channel_->InvokeMethod(method, std::make_unique<Value>(std::move(args)));
}

bool WindowManager::HandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam, LRESULT* result) {
  if (message == WM_ENDSESSION && wparam) {
    RequestQuit();
    // A sent WM_ENDSESSION can arrive while GetMessage is waiting.
    ::PostMessageW(hwnd, WM_NULL, 0, 0);
    *result = 0;
    return true;
  }

  Entry* entry = FindByHwnd(hwnd);
  if (!entry) return false;
  switch (message) {
    case WM_CLOSE:
      // Dart decides (it may ask first) and then calls closeWindow or quit.
      Send("windowCloseRequested", {{Value("viewId"), Value(entry->view_id)}});
      *result = 0;
      return true;
    case WM_ACTIVATE: {
      const bool focused = LOWORD(wparam) != WA_INACTIVE;
      if (!focused) SetImeSuppression(*entry, std::nullopt);
      Send("windowFocusChanged",
           {{Value("viewId"), Value(entry->view_id)},
            {Value("focused"), Value(focused)}});
      return false;  // the base class moves keyboard focus to the view
    }
    case WM_WINDOWPOSCHANGED:
    case WM_DISPLAYCHANGE:
      if (entry->fullscreen && !entry->positioning_fullscreen &&
          !IsIconic(hwnd)) {
        SetFullscreenBounds(*entry,
                            MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
      }
      return false;  // allow the default WM_MOVE and WM_SIZE dispatch
    case WM_GETMINMAXINFO: {
      if (entry->fullscreen || entry->positioning_fullscreen ||
          entry->min_size.cx == 0) {
        return false;
      }
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      const UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
      RECT r = {0, 0, static_cast<LONG>(std::lround(entry->min_size.cx * dpi / 96.0)),
                static_cast<LONG>(std::lround(entry->min_size.cy * dpi / 96.0))};
      AdjustWindowRectExForDpi(&r, static_cast<DWORD>(GetWindowLongPtr(hwnd, GWL_STYLE)),
                               FALSE,
                               static_cast<DWORD>(GetWindowLongPtr(hwnd, GWL_EXSTYLE)),
                               dpi);
      info->ptMinTrackSize.x = r.right - r.left;
      info->ptMinTrackSize.y = r.bottom - r.top;
      *result = 0;
      return true;
    }
    case WM_DESTROY:
      SetImeSuppression(*entry, std::nullopt);
      ReleaseIcons(*entry);
      if (entry->kind == WindowKind::kMain) {
        entries_.erase(entry->view_id);
      } else {
        const int64_t id = entry->view_id;
        if (entry->window) zombies_.push_back(std::move(entry->window));
        entries_.erase(id);
        Send("windowClosed", {{Value("viewId"), Value(id)}});
      }
      return false;
  }
  return false;
}

void WindowManager::SetIcon(Entry& entry, const std::vector<uint8_t>* png) {
  HICON big = nullptr;
  HICON small_icon = nullptr;
  if (png && !png->empty()) {
    const UINT dpi = FlutterDesktopGetDpiForHWND(entry.hwnd);
    big = IconFromPng(*png, GetSystemMetricsForDpi(SM_CXICON, dpi));
    small_icon = IconFromPng(*png, GetSystemMetricsForDpi(SM_CXSMICON, dpi));
    if (!big || !small_icon) {
      // Not a picture the system can read: the window keeps the icon it has.
      if (big) DestroyIcon(big);
      if (small_icon) DestroyIcon(small_icon);
      return;
    }
  }
  // Without a picture the window has the icon of its class again.
  SendMessageW(entry.hwnd, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(big));
  SendMessageW(entry.hwnd, WM_SETICON, ICON_SMALL,
               reinterpret_cast<LPARAM>(small_icon));
  ReleaseIcons(entry);
  entry.icon_big = big;
  entry.icon_small = small_icon;
}

void WindowManager::ReleaseIcons(Entry& entry) {
  if (entry.icon_big) DestroyIcon(entry.icon_big);
  if (entry.icon_small) DestroyIcon(entry.icon_small);
  entry.icon_big = nullptr;
  entry.icon_small = nullptr;
}

void WindowManager::Handle(const flutter::MethodCall<Value>& call,
                           std::unique_ptr<Result> result) {
  zombies_.clear();
  static const Map kNoArgs;
  const Map* args_ptr = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
  const Map& args = args_ptr ? *args_ptr : kNoArgs;
  const std::string& method = call.method_name();
  Entry* entry = Has(args, "viewId") ? FindByViewId(Int(args, "viewId")) : nullptr;

  if (method == "capabilities") {
    result->Success(Capabilities());
  } else if (method == "createWindow") {
    CreateWindowFromArgs(args, std::move(result));
    return;
  } else if (method == "closeWindow") {
    if (entry && entry->window) {
      // Destroy() triggers WM_DESTROY, which reports windowClosed.
      SetImeSuppression(*entry, std::nullopt);
      entry->window->Destroy();
    } else if (entry && entry->kind == WindowKind::kMain) {
      RequestQuit();
    }
    result->Success();
  } else if (method == "focusWindow") {
    if (entry) {
      if (IsIconic(entry->hwnd)) ShowWindow(entry->hwnd, SW_RESTORE);
      BringWindowToTop(entry->hwnd);
      SetForegroundWindow(entry->hwnd);
    }
    result->Success();
  } else if (method == "setImeSuppressed") {
    const auto* suppressed = std::get_if<bool>(Find(args, "suppressed"));
    const int64_t owner = Int(args, "owner");
    if (!suppressed || owner <= 0) {
      result->Error("bad_arguments", "Expected an IME owner and suppression state.");
    } else if (!entry ||
               (*suppressed && (::GetForegroundWindow() != entry->hwnd ||
                                ::GetFocus() != entry->view_hwnd)) ||
               (!*suppressed && entry->ime_owner != owner)) {
      // A delayed call can arrive after a window or another tab took focus.
      result->Success(Value(false));
    } else if (!SetImeSuppression(*entry, *suppressed ? std::optional(owner)
                                                     : std::nullopt)) {
      result->Error("ime_context", "Could not change the view's input context.");
    } else {
      result->Success(Value(true));
    }
  } else if (method == "setTitle") {
    if (entry) SetWindowTextW(entry->hwnd, Utf16FromUtf8(Str(args, "title")).c_str());
    result->Success();
  } else if (method == "setIcon") {
    // A PNG for the task bar and the window switcher; none for the usual icon.
    if (entry) SetIcon(*entry, Bytes(args, "png"));
    result->Success();
  } else if (method == "setFullscreen") {
    if (entry) SetFullscreen(*entry, Bool(args, "value"));
    result->Success();
  } else if (method == "setMinSize") {
    if (entry) {
      entry->min_size = {static_cast<LONG>(Num(args, "width")),
                         static_cast<LONG>(Num(args, "height"))};
    }
    result->Success();
  } else if (method == "setContentSize") {
    if (entry && !entry->fullscreen) {
      // Content size in logical pixels; the top-left corner stays.
      const UINT dpi = FlutterDesktopGetDpiForHWND(entry->hwnd);
      RECT r = {0, 0, static_cast<LONG>(std::lround(Num(args, "width") * dpi / 96.0)),
                static_cast<LONG>(std::lround(Num(args, "height") * dpi / 96.0))};
      AdjustWindowRectExForDpi(&r, static_cast<DWORD>(GetWindowLongPtr(entry->hwnd, GWL_STYLE)),
                               FALSE,
                               static_cast<DWORD>(GetWindowLongPtr(entry->hwnd, GWL_EXSTYLE)),
                               dpi);
      SetWindowPos(entry->hwnd, nullptr, 0, 0, r.right - r.left, r.bottom - r.top,
                   SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    }
    result->Success();
  } else if (method == "moveWindow") {
    if (entry) {
      const POINT top_left = {static_cast<LONG>(std::lround(Num(args, "x"))),
                              static_cast<LONG>(std::lround(Num(args, "y")))};
      if (entry->fullscreen) {
        SetFullscreenBounds(
            *entry, MonitorFromPoint(top_left, MONITOR_DEFAULTTONEAREST));
      } else {
        SetWindowPos(entry->hwnd, nullptr, top_left.x, top_left.y, 0, 0,
                     SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
      }
    }
    result->Success();
  } else if (method == "startWindowDrag") {
    if (entry) {
      ReleaseCapture();
      SendMessage(entry->hwnd, WM_NCLBUTTONDOWN, HTCAPTION, 0);
    }
    result->Success();
  } else if (method == "zoomWindow") {
    if (entry && !entry->fullscreen) {
      ShowWindow(entry->hwnd, IsZoomed(entry->hwnd) ? SW_RESTORE : SW_MAXIMIZE);
    }
    result->Success();
  } else if (method == "snapshot") {
    result->Success(Snapshot());
  } else if (method == "showGhost") {
    ghost_hwnd_ = TheGhost().Show(Utf16FromUtf8(Str(args, "title")));
    result->Success();
  } else if (method == "hideGhost") {
    TheGhost().Hide();
    result->Success();
  } else if (method == "setAppearance") {
    // Dark or light title bars: `system` follows the user's app mode.
    const std::string value = Str(args, "value");
    for (auto& [id, e] : entries_) {
      BOOL dark = FALSE;
      if (value == "dark") {
        dark = TRUE;
      } else if (value != "light") {
        DWORD light = 1;
        DWORD size = sizeof(light);
        if (RegGetValueW(HKEY_CURRENT_USER,
                         L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                         L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light,
                         &size) == ERROR_SUCCESS) {
          dark = light == 0;
        }
      }
      DwmSetWindowAttribute(e.hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
    }
    result->Success();
  } else if (method == "quit") {
    RequestQuit();
    result->Success();
  } else {
    result->NotImplemented();
  }
}

WindowManager::Value WindowManager::Capabilities() {
  return Value(Map{
      {Value("platform"), Value("windows")},
      {Value("multiView"), Value(ResolveCreateViewController() != nullptr)},
      {Value("ghost"), Value(true)},
      {Value("mainViewId"), Value(main_view_id_)},
      {Value("chromeHeight"), Value(40.0)},
      {Value("leadingInset"), Value(0.0)},
  });
}

void WindowManager::CreateWindowFromArgs(const Map& args,
                                         std::unique_ptr<Result> result) {
  if (!ResolveCreateViewController()) {
    result->Error("unsupported", "The engine cannot host additional views.");
    return;
  }
  const std::string kind_name = Str(args, "kind");
  const WindowKind kind = kind_name == "aux" ? WindowKind::kAux : WindowKind::kSession;
  const int width = static_cast<int>(Num(args, "width", 1100));
  const int height = static_cast<int>(Num(args, "height", 720));
  const bool always_on_top = Bool(args, "alwaysOnTop");
  const bool resizable = Bool(args, "resizable", true);
  const bool minimizable = Bool(args, "minimizable");
  const bool activate = Bool(args, "activate", true);

  auto window = std::make_unique<ViewWindow>(engine_, width, height);
  // Created at the origin; moved below because Win32Window takes unsigned
  // coordinates.
  if (!window->Create(Utf16FromUtf8(Str(args, "title")), Win32Window::Point(0, 0),
                      Win32Window::Size(width, height))) {
    result->Error("create_failed", "The window or its Flutter view could not be created.");
    return;
  }
  HWND hwnd = window->GetHandle();

  if (kind == WindowKind::kAux || !minimizable) {
    LONG_PTR style = GetWindowLongPtr(hwnd, GWL_STYLE);
    if (!minimizable) style &= ~static_cast<LONG_PTR>(WS_MINIMIZEBOX);
    if (kind == WindowKind::kAux) {
      style &= ~static_cast<LONG_PTR>(WS_MAXIMIZEBOX);
      if (!resizable) style &= ~static_cast<LONG_PTR>(WS_THICKFRAME);
      if (minimizable) {
        const LONG_PTR ex_style = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
        SetWindowLongPtr(hwnd, GWL_EXSTYLE, ex_style | WS_EX_APPWINDOW);
      }
    }
    SetWindowLongPtr(hwnd, GWL_STYLE, style);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  }

  RECT outer;
  GetWindowRect(hwnd, &outer);
  int x = 0;
  int y = 0;
  if (Has(args, "x") && Has(args, "y")) {
    x = static_cast<int>(std::lround(Num(args, "x")));
    y = static_cast<int>(std::lround(Num(args, "y")));
    // Keep the title area reachable.
    POINT probe = {x + 60, y + 10};
    HMONITOR monitor = MonitorFromPoint(probe, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi = {sizeof(mi), {}, {}, 0};
    GetMonitorInfo(monitor, &mi);
    x = std::clamp<int>(x, mi.rcWork.left - (outer.right - outer.left) + 120, mi.rcWork.right - 120);
    y = std::clamp<int>(y, mi.rcWork.top, mi.rcWork.bottom - 80);
  } else {
    POINT origin = {0, 0};
    HMONITOR monitor = MonitorFromPoint(origin, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO mi = {sizeof(mi), {}, {}, 0};
    GetMonitorInfo(monitor, &mi);
    x = mi.rcWork.left + ((mi.rcWork.right - mi.rcWork.left) - (outer.right - outer.left)) / 2;
    y = mi.rcWork.top + ((mi.rcWork.bottom - mi.rcWork.top) - (outer.bottom - outer.top)) / 2;
  }
  SetWindowPos(hwnd, always_on_top ? HWND_TOPMOST : nullptr, x, y, 0, 0,
               SWP_NOSIZE | SWP_NOACTIVATE | (always_on_top ? 0 : SWP_NOZORDER));

  Entry entry;
  entry.view_id = window->view_id();
  entry.hwnd = hwnd;
  entry.view_hwnd = window->view_hwnd();
  entry.kind = kind;
  entry.min_size = {static_cast<LONG>(Num(args, "minWidth")),
                    static_cast<LONG>(Num(args, "minHeight"))};
  const int64_t id = entry.view_id;
  entry.window = std::move(window);
  entries_.emplace(id, std::move(entry));

  if (activate) {
    ShowWindow(hwnd, SW_SHOWNORMAL);
    SetForegroundWindow(hwnd);
  } else {
    // Shown, but whatever has the keyboard focus keeps it.
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
  }
  result->Success(Value(Map{{Value("viewId"), Value(id)}}));
}

bool WindowManager::SetFullscreenBounds(Entry& entry, HMONITOR monitor,
                                        bool frame_changed) {
  MONITORINFO info = {sizeof(info), {}, {}, 0};
  if (!GetMonitorInfo(monitor, &info)) return false;
  const RECT& bounds = info.rcMonitor;
  RECT current;
  if (!frame_changed && GetWindowRect(entry.hwnd, &current) &&
      EqualRect(&bounds, &current)) {
    return true;
  }
  const bool was_positioning =
      std::exchange(entry.positioning_fullscreen, true);
  const BOOL placed =
      SetWindowPos(entry.hwnd, nullptr, bounds.left, bounds.top,
                   bounds.right - bounds.left, bounds.bottom - bounds.top,
                   kKeepWindowOrder | (frame_changed ? SWP_FRAMECHANGED : 0));
  entry.positioning_fullscreen = was_positioning;
  return placed != FALSE;
}

void WindowManager::SetFullscreen(Entry& entry, bool value) {
  if (value == entry.fullscreen || entry.positioning_fullscreen) return;
  const HWND hwnd = entry.hwnd;
  // Save the monitor before restoring a maximized or minimized window.
  const HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  if (value) {
    entry.placement.length = sizeof(entry.placement);
    if (!GetWindowPlacement(hwnd, &entry.placement)) return;
    entry.style = GetWindowLongPtr(hwnd, GWL_STYLE);
  }

  const LONG_PTR fullscreen_style =
      (entry.style &
       ~(static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW) | kWindowShowState)) |
      WS_POPUP;
  entry.positioning_fullscreen = true;
  if (IsZoomed(hwnd) || IsIconic(hwnd)) ShowWindow(hwnd, SW_SHOWNOACTIVATE);

  bool changed;
  if (value) {
    SetWindowLongPtr(hwnd, GWL_STYLE, fullscreen_style);
    changed = SetFullscreenBounds(entry, monitor, true);
    if (!changed) RestoreWindowPlacement(hwnd, entry.style, entry.placement);
  } else {
    changed = RestoreWindowPlacement(hwnd, entry.style, entry.placement);
    if (!changed) {
      SetWindowLongPtr(hwnd, GWL_STYLE, fullscreen_style);
      SetFullscreenBounds(entry, monitor, true);
    }
  }
  entry.positioning_fullscreen = false;
  if (!changed) return;

  entry.fullscreen = value;
  MarkFullscreenWindow(hwnd, value);
  Send("fullscreenChanged", {{Value("viewId"), Value(entry.view_id)},
                             {Value("value"), Value(value)}});
}

WindowManager::Value WindowManager::Snapshot() {
  POINT cursor = {0, 0};
  GetCursorPos(&cursor);

  EncodableList windows;
  const HWND ghost = TheGhost().handle();
  EnumContext ctx;
  ctx.visit = [&](HWND hwnd) {
    if (hwnd == ghost || !IsWindowVisible(hwnd) || IsIconic(hwnd)) return;
    RECT frame;
    if (!GetWindowRect(hwnd, &frame)) return;
    if (frame.right <= frame.left || frame.bottom <= frame.top) return;
    Entry* entry = FindByHwnd(hwnd);
    if (entry) {
      POINT top_left = {0, 0};
      ClientToScreen(hwnd, &top_left);
      RECT client;
      GetClientRect(hwnd, &client);
      windows.emplace_back(Map{
          {Value("viewId"), Value(entry->view_id)},
          {Value("kind"), Value(entry->kind == WindowKind::kMain      ? "main"
                                : entry->kind == WindowKind::kSession ? "session"
                                                                      : "aux")},
          {Value("x"), Value(static_cast<double>(top_left.x))},
          {Value("y"), Value(static_cast<double>(top_left.y))},
          {Value("width"), Value(static_cast<double>(client.right - client.left))},
          {Value("height"), Value(static_cast<double>(client.bottom - client.top))},
          {Value("frameX"), Value(static_cast<double>(frame.left))},
          {Value("frameY"), Value(static_cast<double>(frame.top))},
          {Value("frameWidth"), Value(static_cast<double>(frame.right - frame.left))},
          {Value("frameHeight"), Value(static_cast<double>(frame.bottom - frame.top))},
          {Value("scale"), Value(ScaleOf(hwnd))},
          {Value("focused"), Value(hwnd == GetForegroundWindow())},
          {Value("fullscreen"), Value(entry->fullscreen)},
      });
      return;
    }
    // Other applications: they matter only because they can cover our windows.
    if (IsCloaked(hwnd)) return;
    if (GetWindowLongPtr(hwnd, GWL_EXSTYLE) & (WS_EX_TOOLWINDOW | WS_EX_TRANSPARENT)) return;
    windows.emplace_back(Map{
        {Value("viewId"), Value(static_cast<int64_t>(-1))},
        {Value("kind"), Value("foreign")},
        {Value("x"), Value(static_cast<double>(frame.left))},
        {Value("y"), Value(static_cast<double>(frame.top))},
        {Value("width"), Value(static_cast<double>(frame.right - frame.left))},
        {Value("height"), Value(static_cast<double>(frame.bottom - frame.top))},
        {Value("scale"), Value(1.0)},
    });
  };
  // EnumWindows walks the top-level windows from the top of the z-order down.
  EnumWindows(EnumProc, reinterpret_cast<LPARAM>(&ctx));

  return Value(Map{
      {Value("pointer"), Value(Map{{Value("x"), Value(static_cast<double>(cursor.x))},
                                   {Value("y"), Value(static_cast<double>(cursor.y))}})},
      {Value("windows"), Value(std::move(windows))},
  });
}
