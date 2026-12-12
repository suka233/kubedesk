#include "pointer_lock.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>

#include <algorithm>
#include <cmath>
#include <limits>
#include <optional>
#include <utility>

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

const EncodableValue* Arg(const EncodableMap& args, const char* name) {
  const auto arg = args.find(EncodableValue(name));
  return arg == args.end() ? nullptr : &arg->second;
}

std::optional<int64_t> Integer(const EncodableMap& args, const char* name) {
  const auto* value = Arg(args, name);
  if (const auto* n = value ? std::get_if<int64_t>(value) : nullptr) return *n;
  if (const auto* n = value ? std::get_if<int32_t>(value) : nullptr) return *n;
  return std::nullopt;
}

double Coordinate(const EncodableMap& args, const char* name) {
  const auto* value = Arg(args, name);
  if (const auto* n = value ? std::get_if<double>(value) : nullptr) return *n;
  return std::numeric_limits<double>::quiet_NaN();
}

bool RegisterMouse(HWND window) {
  const RAWINPUTDEVICE mouse{0x01, 0x02, window ? 0u : RIDEV_REMOVE, window};
  return RegisterRawInputDevices(&mouse, 1, sizeof(mouse)) != FALSE;
}

}  // namespace

DesktopPointerLock::DesktopPointerLock(flutter::BinaryMessenger* messenger,
                                       FindWindow find_window)
    : channel_(messenger, "kubedesk/pointer-lock",
               &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler(
      [this, find_window = std::move(find_window)](
          const flutter::MethodCall<Value>& call,
          std::unique_ptr<flutter::MethodResult<Value>> result) {
        const auto& method = call.method_name();
        if (method != "lock" && method != "unlock" && method != "update") {
          result->NotImplemented();
          return;
        }
        const auto* args = call.arguments() ? std::get_if<EncodableMap>(call.arguments()) : nullptr;
        if (!args) {
          result->Success(Value(false));
          return;
        }
        const int64_t request = Integer(*args, "requestId").value_or(0);
        if (request <= 0) {
          result->Success(Value(false));
          return;
        }
        if (method == "unlock") {
          if (request == request_) Release(false);
          result->Success(Value(true));
          return;
        }
        const Bounds bounds{Coordinate(*args, "left"), Coordinate(*args, "top"),
                            Coordinate(*args, "right"), Coordinate(*args, "bottom")};
        if (method == "lock") {
          const auto handle = Integer(*args, "inputHandle").value_or(0);
          const auto view = Integer(*args, "viewId");
          const bool acquired = view && handle > 0 &&
              Lock(find_window(*view), bounds, request, static_cast<uint64_t>(handle));
          result->Success(Value(acquired));
        } else if (request == request_) {
          bounds_ = bounds;
          const bool confined = Confine();
          if (!confined) Release(true);
          result->Success(Value(confined));
        } else {
          result->Success(Value(false));
        }
      });
}

DesktopPointerLock::~DesktopPointerLock() {
  channel_.SetMethodCallHandler(nullptr);
  Release(false);
}

bool DesktopPointerLock::Lock(Window window, Bounds bounds, int64_t request,
                              uint64_t handle) {
  if (!window.frame || !window.view || GetForegroundWindow() != window.frame ||
      IsIconic(window.frame)) {
    return false;
  }
  const HMODULE library = GetModuleHandleW(L"kd_flutter.dll");
  const auto send = library ? reinterpret_cast<SendRelative>(
                                  GetProcAddress(library, "kd_flutter_send_relative_mouse"))
                            : nullptr;
  if (!send) return false;

  Release(true);
  window_ = window;
  bounds_ = bounds;
  // Keep legacy messages enabled so Flutter still receives buttons and wheels.
  if (!RegisterMouse(window.frame)) {
    window_ = {};
    return false;
  }
  if (!Confine()) {
    RegisterMouse(nullptr);
    window_ = {};
    return false;
  }
  do {
    ++cursor_hides_;
  } while (ShowCursor(FALSE) >= 0);
  handle_ = handle;
  send_relative_ = send;
  request_ = request;
  return true;
}

bool DesktopPointerLock::Confine() {
  if (!std::isfinite(bounds_.left) || !std::isfinite(bounds_.top) ||
      !std::isfinite(bounds_.right) || !std::isfinite(bounds_.bottom)) {
    return false;
  }
  RECT client{};
  POINT origin{};
  if (!GetClientRect(window_.view, &client) || client.right <= 0 || client.bottom <= 0 ||
      !ClientToScreen(window_.view, &origin)) {
    return false;
  }
  // Flutter supplies logical coordinates relative to the child view.
  const double scale = FlutterDesktopGetDpiForHWND(window_.view) / 96.0;
  const auto pixel = [scale](double logical, LONG limit, bool start) {
    const double value = std::clamp(logical * scale, 0.0, static_cast<double>(limit));
    return static_cast<LONG>(start ? std::ceil(value) : std::floor(value));
  };
  const RECT picture{origin.x + pixel(bounds_.left, client.right, true),
                     origin.y + pixel(bounds_.top, client.bottom, true),
                     origin.x + pixel(bounds_.right, client.right, false),
                     origin.y + pixel(bounds_.bottom, client.bottom, false)};
  if (picture.left >= picture.right || picture.top >= picture.bottom) return false;
  // Anchor legacy clicks and wheels within the picture so they cannot land on
  // the controls around it. Raw Input still reports movement at this point.
  const LONG x = picture.left + (picture.right - picture.left) / 2;
  const LONG y = picture.top + (picture.bottom - picture.top) / 2;
  const RECT clip{x, y, x + 1, y + 1};
  return ClipCursor(&clip) != FALSE;
}

void DesktopPointerLock::ReadMouse(HRAWINPUT raw) {
  RAWINPUT input{};
  UINT size = sizeof(input);
  if (GetRawInputData(raw, RID_INPUT, &input, &size, sizeof(input.header)) ==
          static_cast<UINT>(-1) ||
      input.header.dwType != RIM_TYPEMOUSE) {
    return;
  }
  const auto& mouse = input.data.mouse;
  if ((mouse.usFlags & MOUSE_MOVE_ABSOLUTE) || (mouse.lLastX == 0 && mouse.lLastY == 0)) return;
  const auto status = send_relative_(handle_, mouse.lLastX, mouse.lLastY);
  // A full queue drops this delta. A stopped session must give the mouse back.
  if (status != 0 && status != 4) Release(true);
}

bool DesktopPointerLock::HandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                       LPARAM lparam, LRESULT* result) {
  if (request_ == 0 || hwnd != window_.frame) return false;
  switch (message) {
    case WM_INPUT:
      if (GET_RAWINPUT_CODE_WPARAM(wparam) == RIM_INPUT) {
        if (GetForegroundWindow() == hwnd) {
          ReadMouse(reinterpret_cast<HRAWINPUT>(lparam));
        } else {
          Release(true);
        }
        DefWindowProcW(hwnd, message, wparam, lparam);
      }
      *result = 0;
      return true;
    case WM_ACTIVATE:
      if (LOWORD(wparam) == WA_INACTIVE || HIWORD(wparam) != 0) Release(true);
      break;
    case WM_SHOWWINDOW:
      if (!wparam) Release(true);
      break;
    case WM_MOVE:
      if (!Confine()) Release(true);
      break;
    case WM_SIZE:
      if (wparam == SIZE_MINIMIZED || !Confine()) Release(true);
      break;
    case WM_CANCELMODE:
    case WM_DESTROY:
      Release(true);
      break;
  }
  return false;
}

void DesktopPointerLock::Release(bool notify) {
  if (request_ == 0) return;
  const int64_t request = request_;
  request_ = 0;
  window_ = {};
  send_relative_ = nullptr;
  RegisterMouse(nullptr);
  ClipCursor(nullptr);
  while (cursor_hides_ > 0) {
    ShowCursor(TRUE);
    --cursor_hides_;
  }
  if (notify) {
    channel_.InvokeMethod("unlocked", std::make_unique<Value>(request));
  }
}
