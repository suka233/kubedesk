#include <cstdio>
#include <cstdlib>

#include "flutter/generated_plugin_registrant.h"
#include "runner/flutter_window.h"

int APIENTRY wWinMain(HINSTANCE instance, HINSTANCE previous,
                      wchar_t* command_line, int show_command);

namespace {

int engine_destructions = 0;
bool destroyed_window = false;
bool engine_alive_after_close = false;

BOOL CALLBACK FindMainWindow(HWND hwnd, LPARAM data) {
  if (!::GetPropW(hwnd, kInstanceWindow)) return TRUE;
  *reinterpret_cast<HWND*>(data) = hwnd;
  return FALSE;
}

void CALLBACK CloseDuringDispatch(HWND, UINT, UINT_PTR timer, DWORD) {
  ::KillTimer(nullptr, timer);
  HWND window = nullptr;
  ::EnumThreadWindows(::GetCurrentThreadId(), FindMainWindow,
                      reinterpret_cast<LPARAM>(&window));
  destroyed_window = window && ::DestroyWindow(window);
  engine_alive_after_close = engine_destructions == 0;
  if (!destroyed_window) ::PostQuitMessage(0);
}

void OnEngineDestroyed(FlutterDesktopPluginRegistrarRef) {
  ++engine_destructions;
}

}  // namespace

void RegisterPlugins(flutter::PluginRegistry* registry) {
  FlutterDesktopPluginRegistrarSetDestructionHandler(
      registry->GetRegistrarForPlugin("WindowShutdownTest"), OnEngineDestroyed);
  if (!::SetTimer(nullptr, 0, USER_TIMER_MINIMUM, CloseDuringDispatch)) {
    ::PostQuitMessage(0);
  }
}

int main() {
  if (!::SetEnvironmentVariableW(L"KD_MOCK", L"1")) {
    std::fputs("Could not enable mock mode.\n", stderr);
    return EXIT_FAILURE;
  }
  ::SetEnvironmentVariableW(L"KD_DATA_DIR", nullptr);
  const int status = wWinMain(::GetModuleHandleW(nullptr), nullptr,
                              ::GetCommandLineW(), SW_SHOWDEFAULT);
  if (status != EXIT_SUCCESS || !destroyed_window ||
      !engine_alive_after_close || engine_destructions != 1) {
    std::fprintf(stderr,
                 "Window shutdown failed (exit=%d, closed=%d, "
                 "engine alive after close=%d, engine destructions=%d).\n",
                 status, destroyed_window, engine_alive_after_close,
                 engine_destructions);
    return EXIT_FAILURE;
  }
  std::puts("Window shutdown passed.");
  return EXIT_SUCCESS;
}
