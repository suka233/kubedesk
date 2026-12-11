#include <flutter/dart_project.h>
#include <roapi.h>
#include <shobjidl.h>
#include <windows.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <memory>
#include <optional>

#include "desktop_shortcuts.h"
#include "desktop_toast.h"
#include "flutter_window.h"
#include "utils.h"
#include "window_manager.h"

bool IsGuestLink(std::string_view link) {
  constexpr std::string_view prefix = "kubedesk://guest";
  return link.size() >= prefix.size() && link.size() <= kMaxGuestLinkLength &&
         _strnicmp(link.data(), prefix.data(), prefix.size()) == 0;
}

bool IsInstallerOfferPath(std::string_view path) {
  return !path.empty() && path.size() <= kMaxInstallerOfferLength &&
         path.find('\0') == std::string_view::npos &&
         ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path.data(),
                               static_cast<int>(path.size()), nullptr, 0) > 0;
}

namespace {

class DesktopApartment {
 public:
  DesktopApartment() : initialized_(SUCCEEDED(RoInitialize(RO_INIT_SINGLETHREADED))) {}
  ~DesktopApartment() { if (initialized_) RoUninitialize(); }
  bool initialized() const { return initialized_; }

 private:
  const bool initialized_;
};

HWND FindPrimaryWindow() {
  HWND result = nullptr;
  ::EnumWindows(
      [](HWND hwnd, LPARAM opaque) -> BOOL {
        if (!::GetPropW(hwnd, kInstanceWindow)) return TRUE;
        *reinterpret_cast<HWND*>(opaque) = hwnd;
        return FALSE;
      },
      reinterpret_cast<LPARAM>(&result));
  return result;
}

bool ForwardToPrimary(HWND hwnd, ULONG_PTR type, std::string_view payload) {
  DWORD pid = 0;
  ::GetWindowThreadProcessId(hwnd, &pid);
  if (pid) ::AllowSetForegroundWindow(pid);
  COPYDATASTRUCT data{type, static_cast<DWORD>(payload.size()),
                      const_cast<char*>(payload.data())};
  DWORD_PTR handled = 0;
  return ::SendMessageTimeoutW(hwnd, WM_COPYDATA, 0,
                               reinterpret_cast<LPARAM>(&data),
                               SMTO_ABORTIFHUNG | SMTO_BLOCK, 5000, &handled) &&
         handled == TRUE;
}

// A secondary COM launch can race the first instance's class registration.
// Serve that activation and deliver it to the instance that owns the engine.
int RelayToastActivation() {
  DesktopApartment apartment;
  if (!apartment.initialized()) return EXIT_FAILURE;
  std::optional<std::string> clicked;
  ToastActivator activator;
  if (FAILED(activator.Start([&](std::string id) { clicked = std::move(id); }))) return EXIT_FAILURE;
  const auto deadline = GetTickCount64() + 10000;
  while (GetTickCount64() < deadline) {
    MSG message;
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
      TranslateMessage(&message);
      DispatchMessageW(&message);
    }
    if (clicked) {
      if (const auto hwnd = FindPrimaryWindow()) {
        return ForwardToPrimary(hwnd, kNotificationClickMessage, *clicked) ? EXIT_SUCCESS : EXIT_FAILURE;
      }
    }
    MsgWaitForMultipleObjectsEx(0, nullptr, 50, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
  }
  return EXIT_FAILURE;
}

bool IsUrlArgument(std::string_view argument) {
  constexpr std::string_view scheme = "kubedesk:";
  return argument.size() >= scheme.size() && _strnicmp(argument.data(), scheme.data(), scheme.size()) == 0;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto arguments = GetCommandLineArguments();
  if (!arguments.empty() && (arguments.front() == "--register-notification-shortcut" ||
                             arguments.front() == "--unregister-toast-activator")) {
    DesktopApartment apartment;
    if (!apartment.initialized()) return EXIT_FAILURE;
    HRESULT hr = E_INVALIDARG;
    if (arguments.front() == "--unregister-toast-activator" && arguments.size() == 1) {
      hr = RemoveToastRegistration();
    } else if (arguments.size() == 2 && arguments.front() == "--register-notification-shortcut") {
      hr = InstallToastRegistration(DesktopWide(arguments.back()));
    }
    return SUCCEEDED(hr) ? EXIT_SUCCESS : EXIT_FAILURE;
  }
  std::string installer_offer;
  const auto offer_arg = std::find(arguments.begin(), arguments.end(),
                                   "--installer-offer");
  if (offer_arg != arguments.end()) {
    const auto path = std::next(offer_arg);
    if (path == arguments.end() || !IsInstallerOfferPath(*path) ||
        *path == "--installer-offer" ||
        std::find(std::next(path), arguments.end(), "--installer-offer") !=
            arguments.end()) {
      return EXIT_FAILURE;
    }
    installer_offer = std::move(*path);
    arguments.erase(offer_arg, std::next(path));
  }
  const bool has_installer_offer = !installer_offer.empty();
  const auto handoff_arg = std::find(arguments.begin(), arguments.end(),
                                     "--wait-for-instance");
  const bool handoff = handoff_arg != arguments.end();
  if (handoff) arguments.erase(handoff_arg);

  const bool toast_launch = std::find(arguments.begin(), arguments.end(),
                                      "--toast-activated") != arguments.end();
  std::optional<std::string> app_link;
  std::string_view guest_link;
  const auto open = std::find(arguments.begin(), arguments.end(), "--open");
  const auto url = open == arguments.end()
                       ? std::find_if(arguments.begin(), arguments.end(), IsUrlArgument)
                       : std::next(open);
  if (url != arguments.end()) {
    if (IsGuestLink(*url)) guest_link = *url;
    else app_link = CanonicalAppLink(*url);
  }
  if ((open != arguments.end() || url != arguments.end()) && !app_link &&
      guest_link.empty() && !has_installer_offer && !toast_launch) {
    return EXIT_SUCCESS;
  }

  const std::unique_ptr<void, decltype(&::CloseHandle)> mutex(
      ::CreateMutexW(nullptr, TRUE, kInstanceMutex), &::CloseHandle);
  const bool already_running = ::GetLastError() == ERROR_ALREADY_EXISTS;
  if (!mutex) return EXIT_FAILURE;
  if (handoff) {
    if (already_running) {
      const DWORD state = ::WaitForSingleObject(mutex.get(), 60000);
      if (state != WAIT_OBJECT_0 && state != WAIT_ABANDONED) return EXIT_FAILURE;
    }
  } else if (already_running) {
    if (toast_launch && !app_link && guest_link.empty() && !has_installer_offer) {
      return RelayToastActivation();
    }
    const auto deadline = ::GetTickCount64() + 5000;
    // The first instance may still be creating its main window.
    for (;;) {
      if (HWND hwnd = FindPrimaryWindow()) {
        bool sent = true;
        if (app_link) {
          sent = ForwardToPrimary(hwnd, kAppLinkMessage, *app_link);
        }
        if (!guest_link.empty() || (!app_link && !has_installer_offer)) {
          sent = ForwardToPrimary(hwnd, kGuestLinkMessage, guest_link);
        }
        if (has_installer_offer &&
            !ForwardToPrimary(hwnd, kInstallerOfferMessage, installer_offer)) {
          sent = false;
        }
        if (toast_launch && RelayToastActivation() != EXIT_SUCCESS) sent = false;
        return sent ? EXIT_SUCCESS : EXIT_FAILURE;
      }
      const DWORD state = ::WaitForSingleObject(mutex.get(), 50);
      if (state == WAIT_OBJECT_0 || state == WAIT_ABANDONED) break;
      if (state != WAIT_TIMEOUT || ::GetTickCount64() >= deadline) return EXIT_FAILURE;
    }
  }

  // Pass the runner's build mode to the optimized native library.
#ifdef _DEBUG
  ::SetEnvironmentVariableW(L"KD_FLUTTER_DEBUG_STDERR", L"1");
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }
#else
  ::SetEnvironmentVariableW(L"KD_FLUTTER_DEBUG_STDERR", L"0");
#endif

  DesktopApartment apartment;
  if (!apartment.initialized()) return EXIT_FAILURE;
  SetCurrentProcessExplicitAppUserModelID(kDesktopAppId);
  auto& desktop = WindowManager::Instance().desktop();
  if (app_link) desktop.ReceiveAppLink(*app_link);
  ToastActivator activator;
  const HRESULT activation = activator.Start([&desktop](std::string id) {
    desktop.ReceiveNotificationClick(std::move(id));
  });
  desktop.set_toast_available(SUCCEEDED(activation));
  if (toast_launch && FAILED(activation)) return EXIT_FAILURE;

  const auto directory = ExecutablePath().parent_path();
  if (directory.empty() || !::SetCurrentDirectoryW(directory.c_str())) {
    return EXIT_FAILURE;
  }

  flutter::DartProject project(L"data");

  const bool start_update_in_tray =
      std::find(arguments.begin(), arguments.end(), "--update-start-in-tray") != arguments.end();
  const bool show_on_startup =
      has_installer_offer || (!app_link && !toast_launch && !start_update_in_tray);
  if (app_link && !show_on_startup) arguments.emplace_back("--app-link-launch");
  project.set_dart_entrypoint_arguments(std::move(arguments));
  const bool activate_on_show = handoff || has_installer_offer;
  if (has_installer_offer) {
    WindowManager::Instance().ReceiveInstallerOffer(std::move(installer_offer));
  }

  int exit_code = EXIT_FAILURE;
  {
    FlutterWindow window(project, activate_on_show, show_on_startup);
    Win32Window::Point origin(10, 10);
    Win32Window::Size size(1100, 720);
    if (window.Create(L"" KD_PRODUCT_NAME, origin, size)) {
      window.SetQuitOnClose(true);
      if (start_update_in_tray && FAILED(desktop.AddTrayIcon())) window.Show();

      const auto& window_manager = WindowManager::Instance();
      ::MSG msg;
      BOOL status = 0;
      while (window.GetHandle() && !window_manager.QuitRequested()) {
        status = ::GetMessage(&msg, nullptr, 0, 0);
        // GetMessage can deliver sent messages before returning a queued one.
        if (status <= 0 || !window.GetHandle() ||
            window_manager.QuitRequested()) {
          break;
        }
        ::TranslateMessage(&msg);
        ::DispatchMessage(&msg);
      }
      if (status != -1) exit_code = EXIT_SUCCESS;
    }
  }
  ::ReleaseMutex(mutex.get());
  return exit_code;
}
