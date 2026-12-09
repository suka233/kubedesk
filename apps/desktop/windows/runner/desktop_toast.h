#ifndef RUNNER_DESKTOP_TOAST_H_
#define RUNNER_DESKTOP_TOAST_H_

#include <windows.h>

#include <filesystem>
#include <functional>
#include <string>
#include <vector>

// The toast broker calls the activator in the runner's main STA.
class ToastActivator {
 public:
  ToastActivator() = default;
  ToastActivator(const ToastActivator&) = delete;
  ToastActivator& operator=(const ToastActivator&) = delete;
  ~ToastActivator();
  HRESULT Start(std::function<void(std::string)> on_click);

 private:
  DWORD registration_ = 0;
};

HRESULT InstallToastRegistration(const std::filesystem::path& shortcut);
HRESULT RemoveToastRegistration();
HRESULT ShowDesktopToast(const std::string& id, const std::string& title,
                         const std::string& body, const std::vector<uint8_t>* png);

#endif  // RUNNER_DESKTOP_TOAST_H_
