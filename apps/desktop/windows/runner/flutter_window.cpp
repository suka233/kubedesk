#include "flutter_window.h"

#include <flutter/plugin_registry.h>

#include <cstdio>
#include <optional>
#include <utility>

#include "accessibility_gate.h"
#include "desktop_shortcuts.h"
#include "flutter/generated_plugin_registrant.h"
#include "window_manager.h"

namespace {

// Hands out plugin registrars of a raw engine handle, so the generated plugin
// registrant can be used without the C++ wrapper's engine class.
class EngineRegistry : public flutter::PluginRegistry {
 public:
  explicit EngineRegistry(FlutterDesktopEngineRef engine) : engine_(engine) {}

  FlutterDesktopPluginRegistrarRef GetRegistrarForPlugin(
      const std::string& plugin_name) override {
    return FlutterDesktopEngineGetPluginRegistrar(engine_, plugin_name.c_str());
  }

 private:
  FlutterDesktopEngineRef engine_;
};

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool activate_on_show, bool show_on_startup)
    : dart_arguments_(project.dart_entrypoint_arguments()),
      activate_on_show_(activate_on_show),
      show_on_startup_(show_on_startup) {}

FlutterWindow::~FlutterWindow() {
  // Extra views must go before the controller that owns their engine.
  engine_ = nullptr;
  WindowManager::Instance().DestroyAll();
  if (controller_) {
    std::fflush(nullptr);
    // Engine shutdown calls the texture plugin's native SDK cleanup.
    FlutterDesktopViewControllerDestroy(std::exchange(controller_, nullptr));
  }
  Destroy();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  std::vector<const char*> argv;
  for (const std::string& arg : dart_arguments_) {
    argv.push_back(arg.c_str());
  }

  // The same layout DartProject(L"data") describes.
  FlutterDesktopEngineProperties properties = {};
  properties.assets_path = L"data\\flutter_assets";
  properties.icu_data_path = L"data\\icudtl.dat";
  properties.aot_library_path = L"data\\app.so";
  properties.dart_entrypoint = nullptr;
  properties.dart_entrypoint_argc = static_cast<int>(argv.size());
  properties.dart_entrypoint_argv = argv.empty() ? nullptr : argv.data();
  properties.gpu_preference = NoPreference;
  properties.ui_thread_policy = Default;
  properties.accessibility_mode = DefaultAccessibilityMode;

  FlutterDesktopEngineRef engine = FlutterDesktopEngineCreate(&properties);
  if (!engine) {
    return false;
  }

  // The window channel must exist before the engine runs any Dart code.
  WindowManager::Instance().Initialize(engine);

  // Takes ownership of |engine| and starts it. The size here must match the
  // window dimensions to avoid unnecessary surface creation / destruction in
  // the startup path.
  controller_ = FlutterDesktopViewControllerCreate(
      frame.right - frame.left, frame.bottom - frame.top, engine);
  if (!controller_) {
    return false;
  }
  engine_ = FlutterDesktopViewControllerGetEngine(controller_);

  const HWND view_hwnd = FlutterDesktopViewGetHWND(
      FlutterDesktopViewControllerGetView(controller_));
  InstallAccessibilityGate(view_hwnd);

  EngineRegistry registry(engine_);
  RegisterPlugins(&registry);

  SetChildContent(view_hwnd);
  WindowManager::Instance().AttachMain(controller_, GetHandle());
  if (!::SetPropW(GetHandle(), kInstanceWindow, this)) {
    return false;
  }

  if (show_on_startup_) {
    FlutterDesktopEngineSetNextFrameCallback(
        engine_,
        [](void* data) {
          auto* window = static_cast<FlutterWindow*>(data);
          window->Show();
          if (window->activate_on_show_) {
            ::SetForegroundWindow(window->GetHandle());
          }
        },
        this);
  }

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  FlutterDesktopViewControllerForceRedraw(controller_);

  return true;
}

void FlutterWindow::OnDestroy() {
  // WM_DESTROY can arrive while Flutter is still dispatching a batch of tasks.
  // Stop forwarding window messages and keep the controller alive until exit.
  engine_ = nullptr;
  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_NCCALCSIZE) return TitleBarCalcSize(hwnd, wparam, lparam);
  if (message == WM_DESTROY) {
    ::RemovePropW(hwnd, kInstanceWindow);
  }
  if (message == WM_COPYDATA) {
    const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (data && (data->dwData == kAppLinkMessage || data->dwData == kNotificationClickMessage)) {
      if (!data->lpData || !data->cbData || data->cbData > kMaxAppLinkLength) return FALSE;
      std::string value(static_cast<const char*>(data->lpData), data->cbData);
      auto& desktop = WindowManager::Instance().desktop();
      if (data->dwData == kAppLinkMessage) {
        auto link = CanonicalAppLink(value);
        if (!link) return FALSE;
        desktop.ReceiveAppLink(std::move(*link));
      } else {
        if (value.find('\0') != std::string::npos || DesktopWide(value).empty()) return FALSE;
        desktop.ReceiveNotificationClick(std::move(value));
      }
      return TRUE;
    }
    if (data && (data->dwData == kGuestLinkMessage ||
                 data->dwData == kInstallerOfferMessage)) {
      if (data->dwData == kGuestLinkMessage) {
        if (data->cbData > kMaxGuestLinkLength) return FALSE;
        if (data->cbData != 0) {
          if (!data->lpData) return FALSE;
          std::string link(static_cast<const char*>(data->lpData), data->cbData);
          if (!IsGuestLink(link)) return FALSE;
          WindowManager::Instance().ReceiveGuestLink(std::move(link));
        }
      } else {
        if (!data->lpData || data->cbData > kMaxInstallerOfferLength) return FALSE;
        const std::string_view path(static_cast<const char*>(data->lpData),
                                    data->cbData);
        if (!IsInstallerOfferPath(path)) return FALSE;
        WindowManager::Instance().ReceiveInstallerOffer(std::string(path));
        // An installer offer may arrive before the first frame.
        activate_on_show_ = true;
      }
      if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);
      else if (!::IsWindowVisible(hwnd)) ::ShowWindow(hwnd, SW_SHOW);
      ::SetForegroundWindow(hwnd);
      return TRUE;
    }
  }

  LRESULT hooked = 0;
  if (WindowManager::Instance().HandleMessage(hwnd, message, wparam, lparam,
                                              &hooked)) {
    return hooked;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (engine_) {
    LRESULT result = 0;
    // The base handler must clear the HWND even if a plugin handles WM_DESTROY.
    if (FlutterDesktopViewControllerHandleTopLevelWindowProc(
            controller_, hwnd, message, wparam, lparam, &result) &&
        message != WM_DESTROY) {
      return result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (engine_) {
        FlutterDesktopEngineReloadSystemFonts(engine_);
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
