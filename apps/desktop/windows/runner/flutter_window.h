#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter_windows.h>

#include <string>
#include <string_view>
#include <vector>

#include "win32_window.h"

inline constexpr wchar_t kInstanceMutex[] = L"Local\\" KD_BINARY_NAME L".Desktop";
inline constexpr wchar_t kInstanceWindow[] = L"" KD_BINARY_NAME L".Desktop";
inline constexpr ULONG_PTR kGuestLinkMessage = 0x4B444755;
inline constexpr size_t kMaxGuestLinkLength = 4096;
bool IsGuestLink(std::string_view link);
inline constexpr ULONG_PTR kInstallerOfferMessage = 0x4B44494F;
// The Windows command line limit in UTF-16 code units, encoded as UTF-8.
inline constexpr size_t kMaxInstallerOfferLength = 32767 * 3;
bool IsInstallerOfferPath(std::string_view path);

// The main window. It creates the Flutter engine through the C API so that
// the engine handle stays available: further windows (see window_manager.h)
// host additional views of the same engine.
class FlutterWindow : public Win32Window {
 public:
  // Runs |project| with a main view that can stay hidden until Dart shows it.
  FlutterWindow(const flutter::DartProject& project, bool activate_on_show,
                bool show_on_startup);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Command line arguments passed to the Dart entrypoint.
  std::vector<std::string> dart_arguments_;
  bool activate_on_show_;
  const bool show_on_startup_;

  // Owns the engine until the outer message loop exits. |engine_| is cleared
  // when the native window stops forwarding messages to Flutter.
  FlutterDesktopViewControllerRef controller_ = nullptr;
  FlutterDesktopEngineRef engine_ = nullptr;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
