#include "window_manager.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <imm.h>
#include <propkey.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <functional>
#include <iterator>
#include <limits>
#include <type_traits>
#include <utility>

#include "accessibility_gate.h"
#include "desktop_shortcuts.h"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr UINT kKeepWindowOrder =
    SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_NOACTIVATE;
constexpr LONG_PTR kWindowShowState = WS_MINIMIZE | WS_MAXIMIZE;
constexpr UINT_PTR kRemoteGeometryTimer = 0x52;
constexpr UINT kGeometryIntervalMs = 16;
constexpr UINT_PTR kVisibilityTimer = 0x53;
constexpr UINT kVisibilityIntervalMs = 100;

bool IsRemoteApp(WindowKind kind) {
  return kind == WindowKind::kRemoteApp || kind == WindowKind::kRemoteAppPopup;
}

// The interface draws the title bar of these windows, as a part of the view.
bool HasTitleBar(WindowKind kind) {
  return kind == WindowKind::kMain || kind == WindowKind::kSession;
}

struct TitleBarButton {
  const char* name;
  LRESULT hit;
};
constexpr TitleBarButton kTitleBarButtons[] = {
    {"minimize", HTMINBUTTON}, {"maximize", HTMAXBUTTON}, {"close", HTCLOSE}};

const TitleBarButton* TitleBarButtonAt(LRESULT hit) {
  for (const auto& button : kTitleBarButtons) {
    if (button.hit == hit) return &button;
  }
  return nullptr;
}

// Does what the system does after a click on that button of a native caption.
void PressTitleBarButton(HWND hwnd, LRESULT hit) {
  const WPARAM command = hit == HTMINBUTTON  ? SC_MINIMIZE
                         : hit == HTCLOSE    ? SC_CLOSE
                         : IsZoomed(hwnd)    ? SC_RESTORE
                                             : SC_MAXIMIZE;
  PostMessage(hwnd, WM_SYSCOMMAND, command, 0);
}

// The system opens this menu itself only for a caption that it draws.
void ShowSystemMenu(HWND hwnd, LPARAM position) {
  const HMENU menu = GetSystemMenu(hwnd, FALSE);
  const auto enable = [menu](UINT item, bool on) {
    EnableMenuItem(menu, item, MF_BYCOMMAND | (on ? MF_ENABLED : MF_GRAYED));
  };
  const bool zoomed = IsZoomed(hwnd) != FALSE;
  enable(SC_RESTORE, zoomed);
  enable(SC_MOVE, !zoomed);
  enable(SC_SIZE, !zoomed);
  enable(SC_MAXIMIZE, !zoomed);
  const UINT align = GetSystemMetrics(SM_MENUDROPALIGNMENT) ? TPM_RIGHTALIGN : TPM_LEFTALIGN;
  const int command = TrackPopupMenu(menu, TPM_RETURNCMD | align, GET_X_LPARAM(position),
                                     GET_Y_LPARAM(position), 0, hwnd, nullptr);
  if (command) PostMessage(hwnd, WM_SYSCOMMAND, command, 0);
}

bool TracksOcclusion(WindowKind kind) {
  return kind == WindowKind::kRemoteApp || kind == WindowKind::kAux;
}

bool HasWindowSurface(HWND hwnd) {
  DWORD cloaked = 0;
  return IsWindowVisible(hwnd) && !IsIconic(hwnd) &&
         (FAILED(DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked,
                                       sizeof(cloaked))) ||
          cloaked == 0);
}

bool WindowHasVisiblePixels(HWND hwnd) {
  if (!HasWindowSurface(hwnd)) return false;
  RECT bounds = {};
  if (FAILED(DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS,
                                   &bounds, sizeof(bounds)))) {
    return true;
  }
  if (!MonitorFromRect(&bounds, MONITOR_DEFAULTTONULL)) return false;

  using Region = std::unique_ptr<std::remove_pointer_t<HRGN>,
                                 decltype(&DeleteObject)>;
  Region remaining(CreateRectRgnIndirect(&bounds), DeleteObject);
  Region occlusion(CreateRectRgn(0, 0, 0, 0), DeleteObject);
  if (!remaining || !occlusion) return true;

  // Walk windows in front of the target. Several opaque surfaces can cover it
  // together. Layered surfaces do not certify coverage of any pixel here.
  HWND above = GetWindow(hwnd, GW_HWNDPREV);
  for (int scanned = 0; above && scanned < 256;
       ++scanned, above = GetWindow(above, GW_HWNDPREV)) {
    constexpr LONG_PTR kUncertainOpacity =
        WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOREDIRECTIONBITMAP;
    if (!HasWindowSurface(above) || GetAncestor(above, GA_ROOTOWNER) == hwnd ||
        (GetWindowLongPtr(above, GWL_EXSTYLE) & kUncertainOpacity)) {
      continue;
    }
    RECT cover = {};
    RECT overlap = {};
    if (FAILED(DwmGetWindowAttribute(above, DWMWA_EXTENDED_FRAME_BOUNDS,
                                     &cover, sizeof(cover))) ||
        !IntersectRect(&overlap, &bounds, &cover)) {
      continue;
    }
    if (GetWindowRgn(above, occlusion.get()) == ERROR) {
      if (!SetRectRgn(occlusion.get(), cover.left, cover.top, cover.right,
                      cover.bottom)) {
        continue;
      }
    } else {
      RECT window_rect = {};
      if (!GetWindowRect(above, &window_rect) ||
          OffsetRgn(occlusion.get(), window_rect.left, window_rect.top) ==
              ERROR) {
        continue;
      }
    }
    const auto left = CombineRgn(remaining.get(), remaining.get(),
                                 occlusion.get(), RGN_DIFF);
    if (left == NULLREGION) return false;
    if (left == ERROR) return true;
  }
  return true;
}

const char* KindName(WindowKind kind) {
  switch (kind) {
    case WindowKind::kMain: return "main";
    case WindowKind::kSession: return "session";
    case WindowKind::kAux: return "aux";
    case WindowKind::kRemoteApp: return "remoteApp";
    case WindowKind::kRemoteAppPopup: return "remoteAppPopup";
  }
  return "foreign";
}

void RemoteCreateError(flutter::MethodResult<EncodableValue>& result,
                       WindowKind kind, const char* code, const char* message,
                       const char* stage, DWORD win32_error = ERROR_SUCCESS) {
  EncodableMap details{{EncodableValue("stage"), EncodableValue(stage)}};
  std::string line = "app_view event=native_window_create status=failed kind=";
  line += KindName(kind);
  line += std::string(" stage=") + stage + " error_code=" + code;
  if (win32_error != ERROR_SUCCESS) {
    details.emplace("win32_error", static_cast<int64_t>(win32_error));
    line += " win32_error=" + std::to_string(win32_error);
  }
  OutputDebugStringA((line + "\n").c_str());
  result.Error(code, message, EncodableValue(details));
}

// At maximum size the system's outer frame extends past the work area. Keeps
// those invisible pixels, and a taskbar that hides itself, out of |rect|.
void ClipToWorkArea(RECT& rect) {
  MONITORINFO info = {sizeof(info), {}, {}, 0};
  if (!GetMonitorInfo(MonitorFromRect(&rect, MONITOR_DEFAULTTONEAREST), &info)) return;
  RECT area = info.rcWork;
  // Such a taskbar comes out when the pointer reaches the edge of the screen,
  // which it cannot do if the window has those pixels.
  const auto hides_at = [&info](UINT edge) {
    APPBARDATA bar = {};
    bar.cbSize = sizeof(bar);
    bar.uEdge = edge;
    bar.rc = info.rcMonitor;
    return SHAppBarMessage(ABM_GETAUTOHIDEBAREX, &bar) != 0;
  };
  constexpr LONG kReveal = 2;
  if (hides_at(ABE_LEFT)) area.left += kReveal;
  if (hides_at(ABE_TOP)) area.top += kReveal;
  if (hides_at(ABE_RIGHT)) area.right -= kReveal;
  if (hides_at(ABE_BOTTOM)) area.bottom -= kReveal;
  RECT visible;
  if (IntersectRect(&visible, &rect, &area)) rect = visible;
}

LRESULT ResizeHitTest(HWND hwnd, LPARAM position) {
  RECT rect;
  if (IsZoomed(hwnd) || !(GetWindowLongPtr(hwnd, GWL_STYLE) & WS_THICKFRAME) ||
      !GetWindowRect(hwnd, &rect)) {
    return HTCLIENT;
  }
  const UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
  const int padding = GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
  const LONG border_x = std::min<LONG>(
      GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) + padding,
      (rect.right - rect.left) / 2);
  const LONG border_y = std::min<LONG>(
      GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + padding,
      (rect.bottom - rect.top) / 2);
  const int x = GET_X_LPARAM(position);
  const int y = GET_Y_LPARAM(position);
  const bool left = x < rect.left + border_x;
  const bool right = x >= rect.right - border_x;
  if (y < rect.top + border_y) {
    if (left) return HTTOPLEFT;
    if (right) return HTTOPRIGHT;
    return HTTOP;
  }
  if (y >= rect.bottom - border_y) {
    if (left) return HTBOTTOMLEFT;
    if (right) return HTBOTTOMRIGHT;
    return HTBOTTOM;
  }
  if (left) return HTLEFT;
  if (right) return HTRIGHT;
  return HTCLIENT;
}

LRESULT CALLBACK FramedViewProc(HWND hwnd, UINT message, WPARAM wparam,
                                LPARAM lparam, UINT_PTR subclass_id,
                                DWORD_PTR popup) {
  if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(hwnd, FramedViewProc, subclass_id);
  } else if (popup && message == WM_MOUSEACTIVATE) {
    return MA_NOACTIVATE;
  } else if (!popup && message == WM_NCHITTEST) {
    // The Flutter child fills the frame. Let its same-thread parent handle
    // native resize grips and the title bar without taking any pixels away
    // from the view.
    const HWND parent = GetParent(hwnd);
    if (parent && WindowManager::Instance().FrameHitTest(parent, lparam) != HTCLIENT) {
      return HTTRANSPARENT;
    }
  }
  return DefSubclassProc(hwnd, message, wparam, lparam);
}

void SetRemoteTaskbarIdentity(HWND hwnd, int64_t view_id) {
  IPropertyStore* store = nullptr;
  if (FAILED(SHGetPropertyStoreForWindow(hwnd, IID_PPV_ARGS(&store)))) return;
  PROPVARIANT prevent_pinning = {};
  PROPVARIANT identity = {};
  prevent_pinning.vt = VT_BOOL;
  prevent_pinning.boolVal = VARIANT_TRUE;
  store->SetValue(PKEY_AppUserModel_PreventPinning, prevent_pinning);
  // Dart supplies the stable identity and relaunch metadata once it knows the app.
  std::wstring id = L"KubeDesk.RemoteApp." +
                    std::to_wstring(GetCurrentProcessId()) + L"." +
                    std::to_wstring(view_id);
  identity.vt = VT_LPWSTR;
  identity.pwszVal = id.data();
  store->SetValue(PKEY_AppUserModel_ID, identity);
  store->Release();
}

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
  return fallback;
}

// Rectangles as Dart sends them: left, top, right and bottom of each in a row.
std::vector<RECT> Rects(const EncodableMap& m, const char* key) {
  std::vector<RECT> rects;
  const EncodableValue* v = Find(m, key);
  if (const auto* edges = v ? std::get_if<std::vector<int32_t>>(v) : nullptr) {
    for (size_t i = 0; i + 3 < edges->size(); i += 4) {
      rects.push_back({(*edges)[i], (*edges)[i + 1], (*edges)[i + 2], (*edges)[i + 3]});
    }
  }
  return rects;
}

std::optional<LONG> Pixel(double value) {
  // Leave room for adding an extent or delta without overflowing a RECT.
  constexpr double kLimit = std::numeric_limits<LONG>::max() / 2;
  if (!std::isfinite(value) || std::abs(value) > kLimit) return std::nullopt;
  return std::lround(value);
}

std::optional<POINT> PixelPoint(const EncodableMap& args, const char* x_key,
                                const char* y_key) {
  const auto x = Pixel(Num(args, x_key, NAN));
  const auto y = Pixel(Num(args, y_key, NAN));
  if (!x || !y) return std::nullopt;
  return POINT{*x, *y};
}

struct RemoteSpec {
  SIZE size;
  std::optional<POINT> origin;
  double radius;
};

std::optional<RemoteSpec> ReadRemoteSpec(const EncodableMap& args, bool popup) {
  const auto size = PixelPoint(args, "width", "height");
  const auto origin = PixelPoint(args, "x", "y");
  const double radius = Num(args, "cornerRadiusPx", 0);
  if (!size || size->x < 1 || size->y < 1 || !std::isfinite(radius) || radius < 0 ||
      (!origin && (popup || Has(args, "x") || Has(args, "y")))) {
    return std::nullopt;
  }
  return RemoteSpec{{size->x, size->y}, origin, radius};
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

LRESULT TitleBarCalcSize(HWND hwnd, WPARAM wparam, LPARAM lparam) {
  auto& rect = wparam ? reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)->rgrc[0]
                      : *reinterpret_cast<RECT*>(lparam);
  const LONG top = rect.top;
  const LRESULT result = DefWindowProc(hwnd, WM_NCCALCSIZE, wparam, lparam);
  rect.top = top;
  if (IsZoomed(hwnd)) ClipToWorkArea(rect);
  return result;
}

// ---------------------------------------------------------------------------
// ViewWindow
// ---------------------------------------------------------------------------
ViewWindow::ViewWindow(FlutterDesktopEngineRef engine, WindowKind kind)
    : engine_(engine), kind_(kind) {}

ViewWindow::~ViewWindow() { DestroyController(); }

HWND ViewWindow::view_hwnd() const {
  return FlutterDesktopViewGetHWND(
      FlutterDesktopViewControllerGetView(controller_));
}

bool ViewWindow::OnCreate() {
  if (!Win32Window::OnCreate()) return false;
  CreateViewControllerFn create = ResolveCreateViewController();
  if (!create) {
    create_failure_stage_ = "resolve_view_controller";
    return false;
  }

  RECT frame = GetClientArea();
  ViewControllerProperties props = {};
  props.width = frame.right - frame.left;
  props.height = frame.bottom - frame.top;
  controller_ = create(engine_, &props);
  if (!controller_) {
    create_failure_stage_ = "create_view_controller";
    return false;
  }

  view_id_ = FlutterDesktopViewControllerGetViewId(controller_);
  const HWND content = view_hwnd();
  if (!content) {
    create_failure_stage_ = "get_flutter_hwnd";
    return false;
  }
  InstallAccessibilityGate(content);
  if (kind_ != WindowKind::kAux &&
      !SetWindowSubclass(content, FramedViewProc, 3,
                         kind_ == WindowKind::kRemoteAppPopup)) {
    create_failure_stage_ = "subclass_flutter_hwnd";
    return false;
  }
  SetChildContent(content, !IsRemoteApp(kind_));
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
  if (kind_ == WindowKind::kRemoteApp) {
    // The shell can deliver activation after the foreground has moved on.
    // SetFocus on the Flutter child would activate its parent again.
    if (message == WM_ACTIVATE && LOWORD(wparam) != WA_INACTIVE &&
        HIWORD(wparam) == 0 && GetForegroundWindow() != hwnd) {
      return 0;
    }
    if (message == WM_NCCALCSIZE) {
      // Keep the shell's caption and sizing styles, but make the whole window
      // client area.
      if (IsZoomed(hwnd)) {
        ClipToWorkArea(wparam ? reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)->rgrc[0]
                              : *reinterpret_cast<RECT*>(lparam));
      }
      return 0;
    }
    if (message == WM_NCHITTEST) return ResizeHitTest(hwnd, lparam);
  } else if (kind_ == WindowKind::kRemoteAppPopup) {
    if (message == WM_MOUSEACTIVATE) return MA_NOACTIVATE;
    if (message == WM_ACTIVATE) return 0;
  } else if (kind_ == WindowKind::kSession && message == WM_NCCALCSIZE) {
    return TitleBarCalcSize(hwnd, wparam, lparam);
  }
  LRESULT hooked = 0;
  if (WindowManager::Instance().HandleMessage(hwnd, message, wparam, lparam,
                                              &hooked)) {
    return hooked;
  }
  if (controller_) {
    LRESULT result = 0;
    if (FlutterDesktopViewControllerHandleTopLevelWindowProc(
            controller_, hwnd, message, wparam, lparam, &result) &&
        message != WM_DESTROY) {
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
  app_files_ = std::make_unique<AppFileDrops>(registrar_->messenger(), [this](int64_t id) {
    const Entry* entry = FindByViewId(id);
    return entry ? AppFileDrops::Window{entry->hwnd, entry->view_hwnd} : AppFileDrops::Window{};
  });
  pointer_lock_ = std::make_unique<DesktopPointerLock>(registrar_->messenger(), [this](int64_t id) {
    const Entry* entry = FindByViewId(id);
    return entry ? DesktopPointerLock::Window{entry->hwnd, entry->view_hwnd}
                 : DesktopPointerLock::Window{};
  });
  desktop_.Initialize(registrar_->messenger(), this);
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
  installer_offer_channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      registrar_->messenger(), "kubedesk/installer-offers",
      &flutter::StandardMethodCodec::GetInstance());
  installer_offer_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<Result> result) {
        if (call.method_name() != "takePending") {
          result->NotImplemented();
          return;
        }
        result->Success(Value(std::exchange(installer_offers_, {})));
      });
}

void WindowManager::ReceiveGuestLink(std::string link) {
  guest_links_.emplace_back(std::move(link));
  if (guest_link_channel_) guest_link_channel_->InvokeMethod("pending", nullptr);
}

void WindowManager::ReceiveInstallerOffer(std::string path) {
  installer_offers_.emplace_back(std::move(path));
  if (installer_offer_channel_) {
    installer_offer_channel_->InvokeMethod("pending", nullptr);
  }
}

void WindowManager::AttachMain(FlutterDesktopViewControllerRef controller,
                               HWND hwnd) {
  desktop_.AttachMain(hwnd);
  main_view_id_ = FlutterDesktopViewControllerGetViewId(controller);
  Entry entry;
  entry.view_id = main_view_id_;
  entry.hwnd = hwnd;
  entry.view_hwnd = FlutterDesktopViewGetHWND(
      FlutterDesktopViewControllerGetView(controller));
  entry.kind = WindowKind::kMain;
  entry.min_size = {940, 620};
  SetWindowSubclass(entry.view_hwnd, FramedViewProc, 3, FALSE);
  entries_.emplace(main_view_id_, std::move(entry));
}

void WindowManager::DestroyAll() {
  pointer_lock_.reset();
  app_files_.reset();
  std::vector<int64_t> ids;
  for (auto& [id, entry] : entries_) {
    SetImeSuppression(entry, std::nullopt);
    if (entry.kind == WindowKind::kRemoteApp || entry.shell_grouped) ClearRemoteWindowGroup(entry.hwnd);
    if (entry.window) ids.push_back(id);
  }
  for (int64_t id : ids) {
    auto it = entries_.find(id);
    if (it == entries_.end()) continue;
    desktop_.ForgetWindow(it->second.hwnd);
    ReleaseIcons(it->second);
    std::unique_ptr<ViewWindow> window = std::move(it->second.window);
    entries_.erase(it);
    window->Destroy();
  }
  zombies_.clear();
  if (ghost_hwnd_) {
    DestroyWindow(ghost_hwnd_);
    ghost_hwnd_ = nullptr;
  }
  desktop_.Shutdown();
  channel_.reset();
  guest_link_channel_.reset();
  installer_offer_channel_.reset();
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
  return entry && (entry->fullscreen || entry->positioning_fullscreen ||
                   entry->remote.setting_bounds);
}

void WindowManager::Send(const char* method, Map args) {
  if (!channel_) return;
  channel_->InvokeMethod(method, std::make_unique<Value>(std::move(args)));
}

void WindowManager::RequestQuitIfNoWindows() {
  if (!desktop_.keep_in_tray() && FindByViewId(main_view_id_) &&
      std::none_of(entries_.begin(), entries_.end(), [](const auto& item) {
        return item.second.kind != WindowKind::kRemoteAppPopup &&
               IsWindowVisible(item.second.hwnd);
      })) {
    Send("quitRequested", {});
  }
}

LRESULT WindowManager::FrameHitTest(HWND hwnd, LPARAM position) {
  const Entry* entry = FindByHwnd(hwnd);
  if (!entry || !HasTitleBar(entry->kind)) return ResizeHitTest(hwnd, position);
  POINT point = {GET_X_LPARAM(position), GET_Y_LPARAM(position)};
  ScreenToClient(hwnd, &point);
  const auto in = [&point](const std::vector<RECT>& areas) {
    return std::any_of(areas.begin(), areas.end(),
                       [&point](const RECT& area) { return PtInRect(&area, point); });
  };
  const auto& bar = entry->title_bar;
  for (size_t i = 0; i < std::size(kTitleBarButtons); ++i) {
    if (in(bar.buttons[i])) return kTitleBarButtons[i].hit;
  }
  if (in(bar.holes)) return HTCLIENT;
  const LRESULT edge = ResizeHitTest(hwnd, position);
  if (edge != HTCLIENT) return edge;
  return in(bar.captions) ? HTCAPTION : HTCLIENT;
}

void WindowManager::SetHotButton(Entry& entry, LRESULT hit, bool pressed) {
  auto& bar = entry.title_bar;
  const TitleBarButton* button = TitleBarButtonAt(hit);
  if (!button) hit = HTNOWHERE;
  // A press lasts for as long as the pointer stays on the button.
  if (hit == bar.hot && (bar.pressed || !pressed)) return;
  bar.hot = hit;
  bar.pressed = pressed;
  Send("titleBarButtonChanged",
       {{Value("viewId"), Value(entry.view_id)},
        {Value("button"), button ? Value(button->name) : Value()},
        {Value("pressed"), Value(pressed)}});
}

bool WindowManager::HandleTitleBar(Entry& entry, UINT message, WPARAM wparam,
                                   LPARAM lparam, LRESULT* result) {
  const HWND hwnd = entry.hwnd;
  const LRESULT hit = static_cast<LRESULT>(wparam);
  switch (message) {
    case WM_NCHITTEST:
      *result = FrameHitTest(hwnd, lparam);
      return true;
    case WM_NCMOUSEMOVE: {
      SetHotButton(entry, hit);
      TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE | TME_NONCLIENT, hwnd, 0};
      TrackMouseEvent(&track);
      return false;
    }
    case WM_NCMOUSELEAVE:
      SetHotButton(entry, HTNOWHERE);
      return false;
    case WM_NCLBUTTONDOWN:
    case WM_NCLBUTTONDBLCLK:
      if (TitleBarButtonAt(hit)) {
        // The system would draw its own buttons while one is held down.
        SetHotButton(entry, hit, true);
        *result = 0;
        return true;
      }
      if (message == WM_NCLBUTTONDOWN && hit == HTCAPTION) {
        // The view does not see this click, but an open menu closes on it. What
        // the click does there can end |entry|.
        const HWND view = entry.view_hwnd;
        POINT point = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
        ScreenToClient(view, &point);
        const LPARAM position =
            MAKELPARAM(static_cast<WORD>(point.x), static_cast<WORD>(point.y));
        SendMessage(view, WM_LBUTTONDOWN, MK_LBUTTON, position);
        SendMessage(view, WM_LBUTTONUP, 0, position);
        SendMessage(view, WM_MOUSELEAVE, 0, 0);  // or it keeps the pointer's shape
        *result = DefWindowProc(hwnd, message, wparam, lparam);
        return true;
      }
      return false;
    case WM_NCLBUTTONUP:
      if (!TitleBarButtonAt(hit)) return false;
      if (entry.title_bar.pressed && entry.title_bar.hot == hit) {
        PressTitleBarButton(hwnd, hit);
      }
      SetHotButton(entry, HTNOWHERE);
      *result = 0;
      return true;
    case WM_NCRBUTTONUP:
      if (hit != HTCAPTION) return false;
      ShowSystemMenu(hwnd, lparam);
      *result = 0;
      return true;
  }
  return false;
}

bool WindowManager::HandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam, LRESULT* result) {
  if (pointer_lock_ && pointer_lock_->HandleMessage(hwnd, message, wparam, lparam, result)) {
    return true;
  }
  if (message == WM_ENDSESSION && wparam) {
    RequestQuit();
    // A sent WM_ENDSESSION can arrive while GetMessage is waiting.
    ::PostMessageW(hwnd, WM_NULL, 0, 0);
    *result = 0;
    return true;
  }

  if (desktop_.HandleMessage(hwnd, message, wparam, lparam)) {
    *result = 0;
    return true;
  }

  Entry* entry = FindByHwnd(hwnd);
  if (!entry) return false;
  const bool remote = IsRemoteApp(entry->kind);
  const bool title_bar = HasTitleBar(entry->kind);
  if (title_bar && HandleTitleBar(*entry, message, wparam, lparam, result)) return true;
  // The first auxiliary visibility timer tick follows the createWindow reply.
  const bool visibility_ready =
      entry->kind != WindowKind::kAux || entry->visible.has_value();
  switch (message) {
    case WM_CLOSE:
      // Dart decides (it may ask first) and then calls closeWindow or quit.
      if (entry->kind == WindowKind::kMain && desktop_.keep_in_tray()) {
        ShowWindow(hwnd, SW_HIDE);
        SendVisibility(*entry);
      } else {
        Send("windowCloseRequested", {{Value("viewId"), Value(entry->view_id)},
                                      {Value("remoteApp"), Value(remote)}});
      }
      *result = 0;
      return true;
    case WM_ACTIVATE: {
      const bool focused = LOWORD(wparam) != WA_INACTIVE && HIWORD(wparam) == 0;
      if (!focused) SetImeSuppression(*entry, std::nullopt);
      Send("windowFocusChanged",
           {{Value("viewId"), Value(entry->view_id)},
            {Value("focused"), Value(focused)},
            {Value("remoteApp"), Value(remote)}});
      // The remote visibility timer checks occlusion outside activation dispatch.
      if (!remote && visibility_ready) SendVisibility(*entry);
      return false;  // the base class moves keyboard focus to the view
    }
    case WM_WINDOWPOSCHANGED:
    case WM_DISPLAYCHANGE:
      if (!remote && visibility_ready) SendVisibility(*entry);
      if (entry->fullscreen && !entry->positioning_fullscreen &&
          !IsIconic(hwnd)) {
        SetFullscreenBounds(*entry,
                            MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
      }
      return false;  // allow the default WM_MOVE and WM_SIZE dispatch
    case WM_SIZE:
      if (remote || title_bar) SendState(*entry);
      if (remote) ApplyRemoteCorners(*entry);
      if (visibility_ready) SendVisibility(*entry);
      [[fallthrough]];
    case WM_MOVE:
    case WM_DPICHANGED:
      if (remote) QueueRemoteGeometry(*entry);
      return false;
    case WM_EXITSIZEMOVE:
      if (remote) SendRemoteGeometry(*entry);
      return false;
    case WM_TIMER:
      if (wparam == kVisibilityTimer && TracksOcclusion(entry->kind)) {
        SendVisibility(*entry);
        *result = 0;
        return true;
      }
      if (remote && wparam == kRemoteGeometryTimer) {
        KillTimer(hwnd, kRemoteGeometryTimer);
        ApplyRemoteCorners(*entry);  // The DPI may change without a resize.
        entry->remote.geometry_pending = false;
        SendRemoteGeometry(*entry);
        *result = 0;
        return true;
      }
      return false;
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
      if (title_bar) r.top = 0;  // the caption is a part of the content
      info->ptMinTrackSize.x = r.right - r.left;
      info->ptMinTrackSize.y = r.bottom - r.top;
      *result = 0;
      return true;
    }
    case WM_DESTROY:
      if (TracksOcclusion(entry->kind)) KillTimer(hwnd, kVisibilityTimer);
      if (app_files_) app_files_->Remove(entry->view_id);
      SetImeSuppression(*entry, std::nullopt);
      if (entry->kind == WindowKind::kRemoteApp || entry->shell_grouped) ClearRemoteWindowGroup(hwnd);
      desktop_.ForgetWindow(hwnd);
      ReleaseIcons(*entry);
      if (entry->kind == WindowKind::kMain) {
        entries_.erase(entry->view_id);
      } else {
        const int64_t id = entry->view_id;
        if (entry->window) zombies_.push_back(std::move(entry->window));
        entries_.erase(id);
        Send("windowClosed", {{Value("viewId"), Value(id)},
                              {Value("remoteApp"), Value(remote)}});
        // Remote app views allow another window to open before their session ends.
        if (!remote) RequestQuitIfNoWindows();
      }
      return false;
  }
  return false;
}

void WindowManager::SendVisibility(Entry& entry) {
  const bool tracks_occlusion = TracksOcclusion(entry.kind);
  if (!tracks_occlusion && entry.kind != WindowKind::kMain &&
      entry.kind != WindowKind::kSession) return;
  bool visible = tracks_occlusion ? WindowHasVisiblePixels(entry.hwnd)
                                  : HasWindowSurface(entry.hwnd);
  if (entry.kind == WindowKind::kRemoteApp && !visible && HasWindowSurface(entry.hwnd)) {
    for (const auto& item : entries_) {
      const auto& popup = item.second;
      if (popup.kind == WindowKind::kRemoteAppPopup &&
          GetWindow(popup.hwnd, GW_OWNER) == entry.hwnd &&
          WindowHasVisiblePixels(popup.hwnd)) {
        visible = true;
        break;
      }
    }
  }
  if (entry.visible == visible) return;
  entry.visible = visible;
  Send("windowVisibilityChanged",
       {{Value("viewId"), Value(entry.view_id)}, {Value("visible"), Value(visible)}});
}

void WindowManager::QueueRemoteGeometry(Entry& entry) {
  if (!entry.remote.geometry_pending) {
    entry.remote.geometry_pending =
        SetTimer(entry.hwnd, kRemoteGeometryTimer, kGeometryIntervalMs, nullptr) != 0;
  }
}

void WindowManager::SendRemoteGeometry(Entry& entry) {
  RECT client;
  POINT origin = {};
  if (IsIconic(entry.hwnd) || !GetClientRect(entry.hwnd, &client) ||
      !ClientToScreen(entry.hwnd, &origin) || client.right <= 0 ||
      client.bottom <= 0) {
    return;
  }
  const double scale = ScaleOf(entry.hwnd);
  const auto& old = entry.remote.last_content;
  Map args = {{Value("viewId"), Value(entry.view_id)}};
  if (!old || old->left != origin.x || old->top != origin.y) {
    args.emplace(Value("x"), Value(static_cast<double>(origin.x)));
    args.emplace(Value("y"), Value(static_cast<double>(origin.y)));
  }
  if (!old || old->right - old->left != client.right ||
      old->bottom - old->top != client.bottom || entry.remote.last_scale != scale) {
    args.emplace(Value("width"), Value(static_cast<double>(client.right)));
    args.emplace(Value("height"), Value(static_cast<double>(client.bottom)));
    args.emplace(Value("scale"), Value(scale));
  }
  entry.remote.last_content = RECT{origin.x, origin.y, origin.x + client.right,
                                  origin.y + client.bottom};
  entry.remote.last_scale = scale;
  if (args.size() > 1) Send("windowGeometryChanged", std::move(args));
}

void WindowManager::SendState(Entry& entry) {
  if (entry.positioning_fullscreen) return;
  const char* state = IsIconic(entry.hwnd) ? "minimized"
                      : entry.fullscreen  ? "fullscreen"
                      : IsZoomed(entry.hwnd) ? "maximized"
                                            : "normal";
  if (entry.state == state) return;
  entry.state = state;
  Send("windowStateChanged", {{Value("viewId"), Value(entry.view_id)},
                              {Value("state"), Value(state)}});
}

void WindowManager::ApplyRemoteCorners(Entry& entry) {
  const HWND hwnd = entry.hwnd;
  if (IsIconic(hwnd)) return;
  RECT frame;
  RECT client;
  POINT origin = {};
  if (!GetWindowRect(hwnd, &frame) || !GetClientRect(hwnd, &client) ||
      !ClientToScreen(hwnd, &origin)) {
    return;
  }
  const SIZE size = {client.right, client.bottom};
  if (size.cx <= 0 || size.cy <= 0) return;
  const bool round = !entry.fullscreen && !entry.positioning_fullscreen && !IsZoomed(hwnd);
  const double radius = round ? entry.remote.corner_radius : 0;
  const int diameter = static_cast<int>(std::lround(
      std::min(radius * 2, static_cast<double>(std::min(size.cx, size.cy)))));
  // Regions are relative to the outer window, which can extend beyond the
  // visible client area while maximized.
  RECT region_rect = {0, 0, size.cx, size.cy};
  OffsetRect(&region_rect, origin.x - frame.left, origin.y - frame.top);

  // Use numeric values so the runner also compiles with older Windows SDKs.
  // DWM offers two system shapes. A region handles custom sizes and Win10.
  constexpr auto kCornerPreference = static_cast<DWMWINDOWATTRIBUTE>(33);
  const double scale = ScaleOf(hwnd);
  DWORD preference = 1;  // DWMWCP_DONOTROUND
  if (diameter > 0 && radius * 2 <= std::min(size.cx, size.cy)) {
    if (radius == std::round(4 * scale)) preference = 3;  // DWMWCP_ROUNDSMALL
    if (radius == std::round(8 * scale)) preference = 2;  // DWMWCP_ROUND
  }
  const bool native_rounding =
      SUCCEEDED(DwmSetWindowAttribute(hwnd, kCornerPreference, &preference,
                                     sizeof(preference))) &&
      preference != 1;
  const int region_diameter = native_rounding ? 0 : diameter;
  auto& remote = entry.remote;
  if (region_diameter == remote.region_diameter &&
      (region_diameter == 0 || EqualRect(&region_rect, &remote.region_rect))) {
    return;
  }

  HRGN region = nullptr;
  if (region_diameter > 0) {
    region = CreateRoundRectRgn(region_rect.left, region_rect.top, region_rect.right,
                                region_rect.bottom, region_diameter, region_diameter);
    if (!region) return;
  }
  // SetWindowRgn can send position messages synchronously. Cache first so a
  // reentrant size message does not set the region again.
  const RECT previous_rect = std::exchange(remote.region_rect, region_rect);
  const int previous_diameter = std::exchange(remote.region_diameter, region_diameter);
  if (!SetWindowRgn(hwnd, region, TRUE)) {
    remote.region_rect = previous_rect;
    remote.region_diameter = previous_diameter;
    if (region) DeleteObject(region);
  }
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
  } else if (method == "updatePresence") {
    const auto* main = FindByViewId(main_view_id_);
    const bool visible = std::any_of(entries_.begin(), entries_.end(), [](const auto& item) {
      return IsWindowVisible(item.second.hwnd) != FALSE;
    });
    LASTINPUTINFO input{sizeof(LASTINPUTINFO), 0};
    const int64_t idle = GetLastInputInfo(&input) ? GetTickCount() - input.dwTime : 0;
    result->Success(Value(Map{
        {Value("visible"), Value(visible)},
        {Value("mainOpen"), Value(main && IsWindowVisible(main->hwnd))},
        {Value("hasTray"), Value(desktop_.has_tray_icon())},
        {Value("idleMillis"), Value(idle)},
    }));
  } else if (method == "createWindow") {
    CreateWindowFromArgs(args, std::move(result));
    return;
  } else if (method == "updateRemoteAppWindow") {
    if (entry) UpdateRemoteWindow(args, *entry, *result);
    else result->Success();
  } else if (method == "setRemoteAppWindowState") {
    const std::string state = Str(args, "state");
    if ((state != "normal" && state != "minimized" && state != "maximized" &&
         state != "fullscreen") || (entry && !IsRemoteApp(entry->kind))) {
      result->Error("bad_arguments", "Expected a remote app view and window state.");
      return;
    }
    if (entry && entry->kind == WindowKind::kRemoteApp) SetRemoteWindowState(*entry, state);
    result->Success();
  } else if (method == "quitIfNoWindows") {
    RequestQuitIfNoWindows();
    result->Success();
  } else if (method == "closeWindow") {
    if (entry && entry->window) {
      // Destroy() triggers WM_DESTROY, which reports windowClosed.
      SetImeSuppression(*entry, std::nullopt);
      entry->window->Destroy();
    } else if (entry && entry->kind == WindowKind::kMain) {
      if (desktop_.keep_in_tray()) {
        ShowWindow(entry->hwnd, SW_HIDE);
        SendVisibility(*entry);
      } else {
        RequestQuit();
      }
    }
    result->Success();
  } else if (method == "focusWindow") {
    if (entry && entry->kind != WindowKind::kRemoteAppPopup) {
      if (IsIconic(entry->hwnd)) ShowWindow(entry->hwnd, SW_RESTORE);
      else if (!IsWindowVisible(entry->hwnd)) ShowWindow(entry->hwnd, SW_SHOW);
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
    if (entry && entry->kind != WindowKind::kRemoteAppPopup) {
      SetFullscreen(*entry, Bool(args, "value"));
    }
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
      if (HasTitleBar(entry->kind)) r.top = 0;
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
    if (entry && entry->kind != WindowKind::kRemoteAppPopup) {
      const auto id = entry->view_id;
      const bool remote = entry->kind == WindowKind::kRemoteApp;
      POINT mouse = {};
      const int primary_button = GetSystemMetrics(SM_SWAPBUTTON) ? VK_RBUTTON : VK_LBUTTON;
      if (!entry->fullscreen && GetCursorPos(&mouse) &&
          (!remote || (!IsIconic(entry->hwnd) && (GetAsyncKeyState(primary_button) & 0x8000)))) {
        const HWND hwnd = entry->hwnd;
        ReleaseCapture();
        if (remote) {
          // The system move loop can consume the release. End the Flutter
          // pointer sequence before handing the mouse over to that loop.
          POINT local = mouse;
          if (ScreenToClient(entry->view_hwnd, &local)) {
            SendMessageW(entry->view_hwnd, WM_LBUTTONUP, 0,
                         MAKELPARAM(static_cast<WORD>(local.x), static_cast<WORD>(local.y)));
          }
        }
        SendMessage(hwnd, WM_NCLBUTTONDOWN, HTCAPTION,
                    MAKELPARAM(static_cast<WORD>(mouse.x), static_cast<WORD>(mouse.y)));
      }
      // The synchronous move loop can close the window or decline the drag.
      if (remote) {
        if (Entry* dragged = FindByViewId(id)) {
          SendRemoteGeometry(*dragged);
          Send("windowDragEnded", {{Value("viewId"), Value(id)}});
        }
      }
    }
    result->Success();
  } else if (method == "zoomWindow") {
    if (entry && entry->kind != WindowKind::kRemoteAppPopup && !entry->fullscreen) {
      ShowWindow(entry->hwnd, IsZoomed(entry->hwnd) ? SW_RESTORE : SW_MAXIMIZE);
    }
    result->Success();
  } else if (method == "setTitleBar") {
    if (!entry || !HasTitleBar(entry->kind)) {
      result->Success();
      return;
    }
    auto& bar = entry->title_bar;
    bar.captions = Rects(args, "captions");
    bar.holes = Rects(args, "holes");
    for (size_t i = 0; i < std::size(kTitleBarButtons); ++i) {
      bar.buttons[i] = Rects(args, kTitleBarButtons[i].name);
    }
    result->Success(Value(Map{
        {Value("focused"), Value(entry->hwnd == GetForegroundWindow())},
        {Value("maximized"), Value(IsZoomed(entry->hwnd) != FALSE)},
    }));
  } else if (method == "pressTitleBarButton") {
    const std::string name = Str(args, "button");
    for (const auto& button : kTitleBarButtons) {
      if (entry && name == button.name) PressTitleBarButton(entry->hwnd, button.hit);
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
  const std::string kind_name = Str(args, "kind");
  if (kind_name == "remoteApp" || kind_name == "remoteAppPopup") {
    CreateRemoteWindow(args, kind_name == "remoteApp" ? WindowKind::kRemoteApp
                                                       : WindowKind::kRemoteAppPopup,
                       *result);
    return;
  }
  if (!ResolveCreateViewController()) {
    result->Error("unsupported", "The engine cannot host additional views.");
    return;
  }
  const WindowKind kind = kind_name == "aux" ? WindowKind::kAux : WindowKind::kSession;
  const int width = static_cast<int>(Num(args, "width", 1100));
  const int height = static_cast<int>(Num(args, "height", 720));
  const bool always_on_top = Bool(args, "alwaysOnTop");
  const bool resizable = Bool(args, "resizable", true);
  const bool minimizable = Bool(args, "minimizable");
  const bool activate = Bool(args, "activate", true);

  auto window = std::make_unique<ViewWindow>(engine_, kind);
  // Created at the origin; moved below because Win32Window takes unsigned
  // coordinates.
  if (!window->Create(Utf16FromUtf8(Str(args, "title")), Win32Window::Point(0, 0),
                      Win32Window::Size(width, height))) {
    result->Error("create_failed", "The window or its Flutter view could not be created.");
    return;
  }
  HWND hwnd = window->GetHandle();

  // A session window has all three buttons in its title bar.
  if (kind == WindowKind::kAux) {
    LONG_PTR style = GetWindowLongPtr(hwnd, GWL_STYLE);
    style &= ~static_cast<LONG_PTR>(WS_MAXIMIZEBOX);
    if (!minimizable) style &= ~static_cast<LONG_PTR>(WS_MINIMIZEBOX);
    if (!resizable) style &= ~static_cast<LONG_PTR>(WS_THICKFRAME);
    if (minimizable) {
      const LONG_PTR ex_style = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
      SetWindowLongPtr(hwnd, GWL_EXSTYLE, ex_style | WS_EX_APPWINDOW);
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
  if (kind == WindowKind::kAux) {
    SetTimer(hwnd, kVisibilityTimer, kVisibilityIntervalMs, nullptr);
  }
}

void WindowManager::CreateRemoteWindow(const Map& args, WindowKind kind,
                                       Result& result) {
  if (!ResolveCreateViewController()) {
    RemoteCreateError(result, kind, "unsupported",
                      "The engine cannot host additional views.", "resolve_view_controller");
    return;
  }
  const bool popup = kind == WindowKind::kRemoteAppPopup;
  const auto spec = ReadRemoteSpec(args, popup);
  const Entry* owner = popup ? FindByViewId(Int(args, "ownerViewId")) : nullptr;
  if (!spec || (popup && (!owner || owner->kind != WindowKind::kRemoteApp)) ||
      (!popup && Has(args, "ownerViewId"))) {
    RemoteCreateError(result, kind, "bad_arguments",
                      "Expected pixel bounds and a top-level owner for a popup.", "validate_spec");
    return;
  }

  POINT origin = spec->origin.value_or(POINT{});
  if (!spec->origin) {
    MONITORINFO info = {sizeof(info), {}, {}, 0};
    if (GetMonitorInfo(MonitorFromPoint(origin, MONITOR_DEFAULTTOPRIMARY), &info)) {
      origin.x = info.rcWork.left + (info.rcWork.right - info.rcWork.left - spec->size.cx) / 2;
      origin.y = info.rcWork.top + (info.rcWork.bottom - info.rcWork.top - spec->size.cy) / 2;
    }
  }

  const DWORD style = popup ? WS_POPUP : WS_OVERLAPPEDWINDOW;
  const DWORD ex_style = popup ? WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW : WS_EX_APPWINDOW;
  auto window = std::make_unique<ViewWindow>(engine_, kind);
  if (!window->CreateInPixels(Utf16FromUtf8(Str(args, "title")), origin,
                              spec->size, style, ex_style, owner ? owner->hwnd : nullptr)) {
    const DWORD win32_error = GetLastError();
    const char* stage = window->create_failure_stage();
    RemoteCreateError(result, kind, "create_failed",
                      "The window or its Flutter view could not be created.",
                      stage ? stage : "create_win32_window", stage ? ERROR_SUCCESS : win32_error);
    return;
  }

  const HWND hwnd = window->GetHandle();
  Entry entry;
  entry.view_id = window->view_id();
  entry.hwnd = hwnd;
  entry.view_hwnd = window->view_hwnd();
  entry.kind = kind;
  entry.remote.corner_radius = spec->radius;
  entry.window = std::move(window);
  const auto id = entry.view_id;
  Entry& created = entries_.emplace(id, std::move(entry)).first->second;

  constexpr auto kBorderColor = static_cast<DWMWINDOWATTRIBUTE>(34);
  constexpr COLORREF kNoBorder = 0xFFFFFFFE;
  DwmSetWindowAttribute(hwnd, kBorderColor, &kNoBorder, sizeof(kNoBorder));
  ApplyRemoteCorners(created);
  SetIcon(created, Bytes(args, "png"));
  if (!popup) SetRemoteTaskbarIdentity(hwnd, id);
  const bool activate = !popup && Bool(args, "activate", true);
  ShowWindow(hwnd, activate ? SW_SHOWNORMAL : SW_SHOWNOACTIVATE);
  if (activate) SetForegroundWindow(hwnd);
  OutputDebugStringA((std::string("app_view event=native_window_create status=created kind=") +
                      KindName(kind) + " view_id=" + std::to_string(id) + "\n").c_str());
  result.Success(Value(Map{{Value("viewId"), Value(id)}}));
  SendRemoteGeometry(created);
  if (!popup) {
    SendVisibility(created);
    SetTimer(hwnd, kVisibilityTimer, kVisibilityIntervalMs, nullptr);
  }
}

void WindowManager::UpdateRemoteWindow(const Map& args, Entry& entry,
                                       Result& result) {
  const bool popup = entry.kind == WindowKind::kRemoteAppPopup;
  const auto spec = ReadRemoteSpec(args, popup);
  const Entry* owner = popup ? FindByViewId(Int(args, "ownerViewId")) : nullptr;
  if (!IsRemoteApp(entry.kind) || Str(args, "kind") != KindName(entry.kind) ||
      !spec || (popup && (!owner || owner->kind != WindowKind::kRemoteApp)) ||
      (!popup && Has(args, "ownerViewId"))) {
    result.Error("bad_arguments", "Expected the same window role, pixel bounds and a valid owner.");
    return;
  }

  const HWND hwnd = entry.hwnd;
  if (owner && GetWindow(hwnd, GW_OWNER) != owner->hwnd) {
    SetLastError(ERROR_SUCCESS);
    if (!SetWindowLongPtr(hwnd, GWLP_HWNDPARENT, reinterpret_cast<LONG_PTR>(owner->hwnd)) &&
        GetLastError() != ERROR_SUCCESS) {
      result.Error("window_owner", "Could not change the remote popup owner.");
      return;
    }
  }
  if (!entry.fullscreen && !entry.positioning_fullscreen && !IsIconic(hwnd) && !IsZoomed(hwnd)) {
    UINT flags = spec->origin ? 0 : SWP_NOMOVE;
    RECT client;
    if (popup && GetClientRect(hwnd, &client) &&
        client.right == spec->size.cx && client.bottom == spec->size.cy) {
      flags |= SWP_NOSIZE;
    }
    if (!SetRemoteBounds(entry, spec->origin.value_or(POINT{}), spec->size, flags)) {
      result.Error("window_bounds", "Could not place the remote app window.");
      return;
    }
  }
  entry.remote.corner_radius = spec->radius;
  ApplyRemoteCorners(entry);
  SetWindowTextW(hwnd, Utf16FromUtf8(Str(args, "title")).c_str());
  SetIcon(entry, Bytes(args, "png"));
  result.Success();
}

bool WindowManager::SetRemoteBounds(Entry& entry, POINT origin, SIZE size,
                                    UINT flags) {
  // These sizes and positions are explicitly physical. Do not replace them
  // with the logical-size-preserving rectangle suggested by WM_DPICHANGED.
  const bool previous = std::exchange(entry.remote.setting_bounds, true);
  const BOOL placed = SetWindowPos(entry.hwnd, nullptr, origin.x, origin.y,
                                   size.cx, size.cy, kKeepWindowOrder | flags);
  entry.remote.setting_bounds = previous;
  ApplyRemoteCorners(entry);
  QueueRemoteGeometry(entry);
  return placed != FALSE;
}

void WindowManager::SetRemoteWindowState(Entry& entry, const std::string& state) {
  const HWND hwnd = entry.hwnd;
  if (state == "fullscreen") {
    if (entry.fullscreen && IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
    SetFullscreen(entry, true);
    return;
  }
  if (entry.fullscreen) SetFullscreen(entry, false);
  if (state == "minimized") {
    if (!IsIconic(hwnd)) ShowWindow(hwnd, SW_MINIMIZE);
  } else if (state == "maximized") {
    if (!IsZoomed(hwnd) || IsIconic(hwnd)) ShowWindow(hwnd, SW_MAXIMIZE);
  } else {
    if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
    if (IsZoomed(hwnd)) ShowWindow(hwnd, SW_RESTORE);
  }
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
  if (IsRemoteApp(entry.kind)) ApplyRemoteCorners(entry);
  if (entry.kind != WindowKind::kAux) SendState(entry);
  if (IsRemoteApp(entry.kind)) QueueRemoteGeometry(entry);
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
          {Value("kind"), Value(KindName(entry->kind))},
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
