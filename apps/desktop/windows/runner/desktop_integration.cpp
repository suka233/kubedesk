#include "desktop_integration.h"

#include <flutter/event_stream_handler_functions.h>
#include <flutter/standard_method_codec.h>
#include <gdiplus.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <windowsx.h>
#include <wrl/client.h>

#include <optional>
#include <utility>

#include "desktop_shortcuts.h"
#include "desktop_toast.h"
#include "resource.h"
#include "window_manager.h"

namespace {

using Microsoft::WRL::ComPtr;
using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr UINT kTrayMessage = WM_APP + 41;
constexpr UINT kTrayId = 1;

template <class T>
const T* Field(const EncodableMap& map, const char* key) {
  const auto item = map.find(EncodableValue(key));
  return item == map.end() ? nullptr : std::get_if<T>(&item->second);
}

std::optional<int64_t> ViewId(const EncodableMap& map) {
  if (const auto* id = Field<int64_t>(map, "viewId")) return *id;
  if (const auto* id = Field<int32_t>(map, "viewId")) return *id;
  return std::nullopt;
}

HICON BadgeIcon(std::wstring label) {
  if (label.size() > 64) {
    label.resize(64);
    if (label.back() >= 0xd800 && label.back() <= 0xdbff) label.pop_back();
  }
  ULONG_PTR token = 0;
  Gdiplus::GdiplusStartupInput settings;
  if (Gdiplus::GdiplusStartup(&token, &settings, nullptr) != Gdiplus::Ok) return nullptr;
  HICON icon = nullptr;
  {
    Gdiplus::Bitmap badge(32, 32, PixelFormat32bppARGB);
    {
      Gdiplus::Graphics drawing(&badge);
      drawing.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
      drawing.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
      drawing.Clear(Gdiplus::Color(0, 0, 0, 0));
      Gdiplus::SolidBrush red(Gdiplus::Color(255, 178, 34, 44));
      Gdiplus::SolidBrush white(Gdiplus::Color(255, 255, 255, 255));
      drawing.FillEllipse(&red, 0, 0, 32, 32);
      const float size = label.size() <= 2 ? 19.f : (label.size() == 3 ? 14.f : 11.f);
      Gdiplus::Font font(L"Segoe UI", size,
                          Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
      Gdiplus::StringFormat format;
      format.SetAlignment(Gdiplus::StringAlignmentCenter);
      format.SetLineAlignment(Gdiplus::StringAlignmentCenter);
      format.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
      format.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
      drawing.DrawString(label.c_str(), -1, &font, Gdiplus::RectF(0, 0, 32, 32), &format, &white);
    }
    badge.GetHICON(&icon);
  }
  Gdiplus::GdiplusShutdown(token);
  return icon;
}

HRESULT ApplyBadge(HWND hwnd, const std::wstring& label) {
  ComPtr<ITaskbarList3> taskbar;
  HRESULT hr = CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&taskbar));
  if (FAILED(hr) || FAILED(hr = taskbar->HrInit())) return hr;
  HICON icon = label.empty() ? nullptr : BadgeIcon(label);
  if (!label.empty() && !icon) return E_FAIL;
  hr = taskbar->SetOverlayIcon(hwnd, icon, label.empty() ? nullptr : label.c_str());
  if (icon) DestroyIcon(icon);
  return hr;
}

}  // namespace

void DesktopIntegration::Events::Attach(flutter::BinaryMessenger* messenger, const char* name) {
  channel_ = std::make_unique<flutter::EventChannel<Value>>(
      messenger, name, &flutter::StandardMethodCodec::GetInstance());
  channel_->SetStreamHandler(std::make_unique<flutter::StreamHandlerFunctions<Value>>(
      [this](const Value*, std::unique_ptr<flutter::EventSink<Value>>&& sink) {
        sink_ = std::move(sink);
        for (auto& event : pending_) sink_->Success(Value(std::move(event)));
        pending_.clear();
        return nullptr;
      },
      [this](const Value*) {
        sink_.reset();
        return nullptr;
      }));
}

void DesktopIntegration::Events::Detach() {
  if (channel_) channel_->SetStreamHandler(nullptr);
  sink_.reset();
  channel_.reset();
}

void DesktopIntegration::Events::Send(std::string value) {
  if (sink_) sink_->Success(Value(std::move(value)));
  else pending_.emplace_back(std::move(value));
}

void DesktopIntegration::Initialize(flutter::BinaryMessenger* messenger, WindowManager* windows) {
  windows_ = windows;
  taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
  taskbar_button_created_ = RegisterWindowMessageW(L"TaskbarButtonCreated");
  tray_actions_.Attach(messenger, "kubedesk/desktop/trayActions");
  notification_clicks_.Attach(messenger, "kubedesk/desktop/notificationClicks");
  app_links_.Attach(messenger, "kubedesk/desktop/openAppLink");
  channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      messenger, "kubedesk/desktop", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) { Handle(call, *result); });
}

void DesktopIntegration::AttachMain(HWND hwnd) { main_ = hwnd; }

void DesktopIntegration::Shutdown() {
  if (main_) ForgetWindow(main_);
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  channel_.reset();
  tray_actions_.Detach();
  notification_clicks_.Detach();
  app_links_.Detach();
}

void DesktopIntegration::ForgetWindow(HWND hwnd) {
  badges_.erase(hwnd);
  taskbar_buttons_.erase(hwnd);
  if (hwnd == main_) {
    if (tray_added_) {
      NOTIFYICONDATAW icon = {};
      icon.cbSize = sizeof(icon);
      icon.hWnd = main_;
      icon.uID = kTrayId;
      Shell_NotifyIconW(NIM_DELETE, &icon);
    }
    tray_added_ = false;
    main_ = nullptr;
  }
}

void DesktopIntegration::ReceiveAppLink(std::string link) { app_links_.Send(std::move(link)); }

void DesktopIntegration::ReceiveNotificationClick(std::string id) {
  notification_clicks_.Send(std::move(id));
}

HRESULT DesktopIntegration::AddTrayIcon() {
  if (tray_added_) return S_OK;
  if (!main_) return E_UNEXPECTED;
  NOTIFYICONDATAW icon = {};
  icon.cbSize = sizeof(icon);
  icon.hWnd = main_;
  icon.uID = kTrayId;
  icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  icon.uCallbackMessage = kTrayMessage;
  icon.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  if (!icon.hIcon) icon.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
  wcscpy_s(icon.szTip, _countof(icon.szTip), L"" KD_PRODUCT_NAME);
  if (!Shell_NotifyIconW(NIM_ADD, &icon)) return E_FAIL;
  tray_added_ = true;
  icon.uVersion = NOTIFYICON_VERSION_4;
  tray_v4_ = Shell_NotifyIconW(NIM_SETVERSION, &icon) != FALSE;
  return S_OK;
}

void DesktopIntegration::ShowTrayMenu(POINT point) {
  if (menu_.empty()) {
    ShowWindow(main_, IsIconic(main_) ? SW_RESTORE : SW_SHOW);
    SetForegroundWindow(main_);
    return;
  }
  HMENU handle = CreatePopupMenu();
  if (!handle) return;
  const auto menu = menu_;  // The native menu loop can dispatch a Dart menu update.
  for (size_t i = 0; i < menu.size(); ++i) {
    const auto& item = menu[i];
    if (item.separator) AppendMenuW(handle, MF_SEPARATOR, 0, nullptr);
    else AppendMenuW(handle, MF_STRING | (item.enabled ? MF_ENABLED : MF_GRAYED), i + 1, item.label.c_str());
  }
  SetForegroundWindow(main_);
  const auto chosen = static_cast<size_t>(TrackPopupMenu(handle, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                                                        point.x, point.y, 0, main_, nullptr));
  PostMessageW(main_, WM_NULL, 0, 0);
  DestroyMenu(handle);
  if (chosen && chosen <= menu.size() && menu[chosen - 1].enabled) tray_actions_.Send(menu[chosen - 1].id);
}

HRESULT DesktopIntegration::SetBadge(HWND hwnd, const std::wstring& label) {
  badges_[hwnd] = label;
  return IsWindowVisible(hwnd) && taskbar_buttons_.count(hwnd) ? ApplyBadge(hwnd, label) : S_OK;
}

bool DesktopIntegration::HandleMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  if (hwnd == main_ && message == kTrayMessage) {
    const UINT event = tray_v4_ ? LOWORD(lparam) : static_cast<UINT>(lparam);
    if (event == WM_CONTEXTMENU || event == NIN_SELECT || event == NIN_KEYSELECT ||
        (!tray_v4_ && (event == WM_LBUTTONUP || event == WM_RBUTTONUP))) {
      POINT point{GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam)};
      if (!tray_v4_ || (point.x == -1 && point.y == -1)) GetCursorPos(&point);
      ShowTrayMenu(point);
    }
    return true;
  }
  if (taskbar_created_ && hwnd == main_ && message == taskbar_created_) {
    if (tray_added_) {
      tray_added_ = false;
      AddTrayIcon();
    }
    return true;
  }
  if (taskbar_button_created_ && message == taskbar_button_created_) {
    taskbar_buttons_.insert(hwnd);
    const auto badge = badges_.find(hwnd);
    if (badge != badges_.end()) ApplyBadge(hwnd, badge->second);
  }
  return false;
}

void DesktopIntegration::Handle(const flutter::MethodCall<Value>& call, Result& result) {
  const auto& method = call.method_name();
  const auto* value = call.arguments();
  const auto* args = value ? std::get_if<EncodableMap>(value) : nullptr;
  HRESULT hr = E_INVALIDARG;
  if (method == "setKeepInTray") {
    if (const auto* keep = value ? std::get_if<bool>(value) : nullptr) {
      hr = *keep ? AddTrayIcon() : S_OK;
      if (SUCCEEDED(hr)) keep_in_tray_ = *keep;
    }
  } else if (method == "setTrayMenu") {
    if (const auto* items = value ? std::get_if<EncodableList>(value) : nullptr) {
      std::vector<TrayItem> updated;
      for (const auto& entry : *items) {
        const auto* item = std::get_if<EncodableMap>(&entry);
        if (!item) break;
        if (const auto* separator = Field<bool>(*item, "separator"); separator && *separator) {
          updated.push_back({{}, {}, false, true});
        } else {
          const auto* id = Field<std::string>(*item, "id");
          const auto* label = Field<std::string>(*item, "label");
          const auto* enabled = Field<bool>(*item, "enabled");
          if (!label || !id || id->empty()) break;
          auto text = DesktopWide(*label);
          for (size_t index = 0; (index = text.find(L'&', index)) != std::wstring::npos; index += 2) {
            text.insert(index, 1, L'&');
          }
          updated.push_back({std::move(text), *id, !enabled || *enabled, false});
        }
      }
      if (updated.size() == items->size()) {
        hr = AddTrayIcon();
        if (SUCCEEDED(hr)) menu_ = std::move(updated);
      }
    }
  } else if (method == "setWindowGroup" || method == "setBadge") {
    const auto view_id = args ? ViewId(*args) : std::nullopt;
    if (view_id) {
      auto* entry = windows_->FindByViewId(*view_id);
      hr = S_OK;  // A previously closed view can still have an update in flight.
      if (entry && entry->kind != WindowKind::kRemoteAppPopup && entry->kind != WindowKind::kAux) {
        if (method == "setBadge") {
          const auto* label = Field<std::string>(*args, "label");
          hr = SetBadge(entry->hwnd, label ? DesktopWide(*label) : std::wstring());
        } else {
          const auto* link = Field<std::string>(*args, "relaunchLink");
          const auto* name = Field<std::string>(*args, "name");
          const auto* png = Field<std::vector<uint8_t>>(*args, "iconPng");
          RemoteLaunch launch;
          hr = link && name ? MakeRemoteLaunch(*link, png, &launch) : E_INVALIDARG;
          if (SUCCEEDED(hr)) {
            entry->shell_grouped = true;
            hr = SetRemoteWindowGroup(entry->hwnd, launch, DesktopWide(*name));
          }
          if (SUCCEEDED(hr)) {
            if (png && !png->empty()) windows_->SetIcon(*entry, png);
            const auto badge = badges_.find(entry->hwnd);
            if (badge != badges_.end() && taskbar_buttons_.count(entry->hwnd)) ApplyBadge(entry->hwnd, badge->second);
          }
        }
      }
    }
  } else if (method == "showNotification") {
    if (!toast_available_) {
      result.Error("notification", "The Windows notification activator is unavailable.");
      return;
    }
    if (args) {
      const auto* id = Field<std::string>(*args, "id");
      const auto* title = Field<std::string>(*args, "title");
      const auto* body = Field<std::string>(*args, "body");
      const auto* png = Field<std::vector<uint8_t>>(*args, "iconPng");
      if (id && title && body) hr = ShowDesktopToast(*id, *title, *body, png);
      if (hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)) {
        result.Error("notification", "Install the application to register its Start menu notification shortcut.");
        return;
      }
    }
  } else if (method == "createShortcut" || method == "removeShortcut") {
    if (args) {
      const auto* link = Field<std::string>(*args, "link");
      const auto* name = Field<std::string>(*args, "name");
      const auto* desktop = Field<bool>(*args, "desktop");
      const bool remove = method == "removeShortcut";
      const auto* png = remove ? nullptr : Field<std::vector<uint8_t>>(*args, "iconPng");
      RemoteLaunch launch;
      if (link && name) hr = MakeRemoteLaunch(*link, png, &launch);
      if (SUCCEEDED(hr)) hr = UpdateRemoteShortcut(launch, DesktopWide(*name), desktop && *desktop, remove);
    }
  } else {
    result.NotImplemented();
    return;
  }
  if (SUCCEEDED(hr)) result.Success();
  else result.Error("desktop", "The desktop operation failed: " + method, Value(static_cast<int32_t>(hr)));
}
