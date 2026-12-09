#ifndef RUNNER_APP_FILE_DROP_H_
#define RUNNER_APP_FILE_DROP_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <functional>
#include <map>
#include <memory>

class AppFileDrops {
 public:
  struct Window {
    HWND frame = nullptr;
    HWND view = nullptr;
  };

  AppFileDrops(flutter::BinaryMessenger* messenger,
               std::function<Window(int64_t)> find_window);
  ~AppFileDrops();

  void Remove(int64_t view_id);

 private:
  class Target;
  using Value = flutter::EncodableValue;
  using Map = flutter::EncodableMap;
  using Result = flutter::MethodResult<Value>;

  void Handle(const flutter::MethodCall<Value>& call,
              std::unique_ptr<Result> result);
  void Report(const char* method, int64_t view_id, Map event);
  HRESULT Configure(int64_t view_id, Window window, bool accept, Map& reply);

  const HRESULT ole_result_;
  const std::function<Window(int64_t)> find_window_;
  flutter::MethodChannel<Value> channel_;
  std::map<int64_t, Target*> targets_;
};

#endif  // RUNNER_APP_FILE_DROP_H_
