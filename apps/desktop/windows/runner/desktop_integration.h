#ifndef RUNNER_DESKTOP_INTEGRATION_H_
#define RUNNER_DESKTOP_INTEGRATION_H_

#include <flutter/encodable_value.h>
#include <flutter/event_channel.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

class WindowManager;

// The operating-system shell services of the desktop Flutter engine.
class DesktopIntegration {
 public:
  void Initialize(flutter::BinaryMessenger* messenger, WindowManager* windows);
  void AttachMain(HWND hwnd);
  void Shutdown();
  void ForgetWindow(HWND hwnd);
  bool HandleMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam);

  void ReceiveAppLink(std::string link);
  void ReceiveNotificationClick(std::string id);
  HRESULT AddTrayIcon();
  bool has_tray_icon() const { return tray_added_; }
  bool keep_in_tray() const { return keep_in_tray_; }
  void set_toast_available(bool available) { toast_available_ = available; }

 private:
  using Value = flutter::EncodableValue;
  using Result = flutter::MethodResult<Value>;

  class Events {
   public:
    void Attach(flutter::BinaryMessenger* messenger, const char* name);
    void Detach();
    void Send(std::string value);

   private:
    std::unique_ptr<flutter::EventChannel<Value>> channel_;
    std::unique_ptr<flutter::EventSink<Value>> sink_;
    std::vector<std::string> pending_;
  };

  struct TrayItem {
    std::wstring label;
    std::string id;
    bool enabled;
    bool separator;
  };

  void Handle(const flutter::MethodCall<Value>& call, Result& result);
  void ShowTrayMenu(POINT point);
  HRESULT SetBadge(HWND hwnd, const std::wstring& label);

  HWND main_ = nullptr;
  WindowManager* windows_ = nullptr;
  UINT taskbar_created_ = 0;
  UINT taskbar_button_created_ = 0;
  bool tray_added_ = false;
  bool tray_v4_ = false;
  bool keep_in_tray_ = false;
  bool toast_available_ = false;
  std::vector<TrayItem> menu_;
  std::map<HWND, std::wstring> badges_;
  std::set<HWND> taskbar_buttons_;
  std::unique_ptr<flutter::MethodChannel<Value>> channel_;
  Events tray_actions_;
  Events notification_clicks_;
  Events app_links_;
};

#endif  // RUNNER_DESKTOP_INTEGRATION_H_
