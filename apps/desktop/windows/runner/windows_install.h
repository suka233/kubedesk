#ifndef RUNNER_WINDOWS_INSTALL_H_
#define RUNNER_WINDOWS_INSTALL_H_

#include <flutter/method_channel.h>
#include <windows.h>

#include <filesystem>
#include <future>
#include <memory>
#include <string>

class WindowsInstall {
 public:
  explicit WindowsInstall(flutter::BinaryMessenger* messenger);

 private:
  using Value = flutter::EncodableValue;
  using Handle = std::unique_ptr<void, decltype(&::CloseHandle)>;
  struct Launch {
    Handle process{nullptr, &::CloseHandle};
    DWORD error = 0;
  };

  void HandleCall(const flutter::MethodCall<Value>& call,
                  std::unique_ptr<flutter::MethodResult<Value>> result);
  Value Poll();
  static Launch Elevate(const std::filesystem::path& executable,
                        const std::wstring& arguments);

  flutter::MethodChannel<Value> channel_;
  std::future<Launch> launching_;
  Handle process_{nullptr, &::CloseHandle};
  Handle install_approval_{nullptr, &::CloseHandle};
  Handle app_exit_{nullptr, &::CloseHandle};
  std::filesystem::path status_path_;
  std::filesystem::path legacy_desktop_;
  DWORD launch_error_ = 0;
};

#endif  // RUNNER_WINDOWS_INSTALL_H_
