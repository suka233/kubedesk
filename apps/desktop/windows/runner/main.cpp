#include <flutter/dart_project.h>
#include <windows.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <memory>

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

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto arguments = GetCommandLineArguments();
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
  const std::unique_ptr<void, decltype(&::CloseHandle)> mutex(
      ::CreateMutexW(nullptr, TRUE, kInstanceMutex), &::CloseHandle);
  const bool already_running = ::GetLastError() == ERROR_ALREADY_EXISTS;
  if (!mutex) return EXIT_FAILURE;
  const auto handoff_arg = std::find(arguments.begin(), arguments.end(),
                                     "--wait-for-instance");
  const bool handoff = handoff_arg != arguments.end();
  if (handoff) {
    arguments.erase(handoff_arg);
    if (already_running) {
      const DWORD state = ::WaitForSingleObject(mutex.get(), 60000);
      if (state != WAIT_OBJECT_0 && state != WAIT_ABANDONED) return EXIT_FAILURE;
    }
  } else if (already_running) {
    const auto link = std::find_if(arguments.begin(), arguments.end(), IsGuestLink);
    const auto deadline = ::GetTickCount64() + 5000;
    // The first instance may still be creating its main window.
    for (;;) {
      if (HWND hwnd = FindPrimaryWindow()) {
        if (!installer_offer.empty()) {
          return ForwardToPrimary(hwnd, kInstallerOfferMessage, installer_offer)
                     ? EXIT_SUCCESS
                     : EXIT_FAILURE;
        }
        const std::string_view target = link == arguments.end() ? std::string_view() : *link;
        return ForwardToPrimary(hwnd, kGuestLinkMessage, target) ? EXIT_SUCCESS
                                                                : EXIT_FAILURE;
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

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  const auto directory = ExecutablePath().parent_path();
  if (directory.empty() || !::SetCurrentDirectoryW(directory.c_str())) {
    return EXIT_FAILURE;
  }

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(arguments));
  const bool activate_on_show = handoff || !installer_offer.empty();
  if (!installer_offer.empty()) {
    WindowManager::Instance().ReceiveInstallerOffer(std::move(installer_offer));
  }

  int exit_code = EXIT_FAILURE;
  {
    FlutterWindow window(project, activate_on_show);
    Win32Window::Point origin(10, 10);
    Win32Window::Size size(1100, 720);
    if (window.Create(L"" KD_PRODUCT_NAME, origin, size)) {
      window.SetQuitOnClose(true);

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
  ::CoUninitialize();
  ::ReleaseMutex(mutex.get());
  return exit_code;
}
