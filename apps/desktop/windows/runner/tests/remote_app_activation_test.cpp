#include <cstdio>
#include <cstdlib>

#include "flutter/generated_plugin_registrant.h"
#include "runner/window_manager.h"

namespace {

class RemoteFrame : public ViewWindow {
 public:
  RemoteFrame() : ViewWindow(nullptr, WindowKind::kRemoteApp) {}

  bool Create(const wchar_t* title, LONG left) {
    if (!CreateInPixels(title, {left, 80}, {220, 140}, WS_OVERLAPPEDWINDOW,
                        WS_EX_APPWINDOW)) {
      return false;
    }
    child_ = CreateWindowExW(0, L"EDIT", nullptr, WS_CHILD | WS_VISIBLE,
                            0, 0, 0, 0, GetHandle(), nullptr, nullptr, nullptr);
    if (!child_) return false;
    SetChildContent(child_, false);
    ShowWindow(GetHandle(), SW_SHOWNOACTIVATE);
    return true;
  }

  bool HasKeyboard() {
    return GetForegroundWindow() == GetHandle() && GetFocus() == child_;
  }

 protected:
  bool OnCreate() override { return Win32Window::OnCreate(); }

 private:
  HWND child_ = nullptr;
};

bool CheckActivation(RemoteFrame& foreground, RemoteFrame& background) {
  if (!SetForegroundWindow(foreground.GetHandle()) ||
      !foreground.HasKeyboard()) {
    std::fputs("The foreground remote frame must focus its child.\n", stderr);
    return false;
  }

  for (WPARAM activation : {WA_ACTIVE, WA_CLICKACTIVE}) {
    SendMessageW(background.GetHandle(), WM_ACTIVATE, activation,
                 reinterpret_cast<LPARAM>(foreground.GetHandle()));
    if (!foreground.HasKeyboard()) {
      std::fputs("Stale activation moved focus to a background frame.\n", stderr);
      return false;
    }
  }
  return true;
}

}  // namespace

void RegisterPlugins(flutter::PluginRegistry*) {}

int main() {
  RemoteFrame first;
  RemoteFrame second;
  if (!first.Create(L"First remote frame", 80) ||
      !second.Create(L"Second remote frame", 340)) {
    std::fputs("Could not create the two remote frames.\n", stderr);
    return EXIT_FAILURE;
  }
  if (!CheckActivation(first, second) || !CheckActivation(second, first)) {
    return EXIT_FAILURE;
  }
  std::puts("Remote app activation passed.");
  return EXIT_SUCCESS;
}
