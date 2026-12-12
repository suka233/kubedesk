#ifndef RUNNER_POINTER_LOCK_H_
#define RUNNER_POINTER_LOCK_H_

#include <flutter/method_channel.h>
#include <windows.h>

#include <cstdint>
#include <functional>

// One foreground Flutter view can own the mouse at a time.
class DesktopPointerLock {
 public:
  struct Window {
    HWND frame = nullptr;
    HWND view = nullptr;
  };
  using FindWindow = std::function<Window(int64_t)>;

  DesktopPointerLock(flutter::BinaryMessenger* messenger, FindWindow find_window);
  ~DesktopPointerLock();

  bool HandleMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam,
                     LRESULT* result);

 private:
  using Value = flutter::EncodableValue;
  using SendRelative = int32_t (*)(uint64_t, int32_t, int32_t);

  struct Bounds {
    double left;
    double top;
    double right;
    double bottom;
  };

  bool Lock(Window window, Bounds bounds, int64_t request, uint64_t handle);
  bool Confine();
  void ReadMouse(HRAWINPUT input);
  void Release(bool notify);

  flutter::MethodChannel<Value> channel_;
  Window window_;
  Bounds bounds_{};
  int64_t request_ = 0;
  uint64_t handle_ = 0;
  SendRelative send_relative_ = nullptr;
  int cursor_hides_ = 0;
};

#endif  // RUNNER_POINTER_LOCK_H_
