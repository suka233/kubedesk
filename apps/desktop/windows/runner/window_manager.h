#ifndef RUNNER_WINDOW_MANAGER_H_
#define RUNNER_WINDOW_MANAGER_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <windows.h>

#include <array>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "desktop_integration.h"
#include "app_file_drop.h"
#include "pointer_lock.h"
#include "win32_window.h"
#include "windows_install.h"

// What a window is used for. Mirrors the Dart enum `WindowKind`.
enum class WindowKind { kMain, kSession, kAux, kRemoteApp, kRemoteAppPopup };

// Answers WM_NCCALCSIZE for a window whose title bar the interface draws: the
// view goes up to the top edge, the other edges keep the system's frame.
LRESULT TitleBarCalcSize(HWND hwnd, WPARAM wparam, LPARAM lparam);

// A secondary top-level window that hosts one extra Flutter view of the shared
// engine. The main window is a FlutterWindow (see flutter_window.h).
class ViewWindow : public Win32Window {
 public:
  ViewWindow(FlutterDesktopEngineRef engine, WindowKind kind);
  ~ViewWindow() override;

  int64_t view_id() const { return view_id_; }
  HWND view_hwnd() const;
  const char* create_failure_stage() const { return create_failure_stage_; }

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void DestroyController();

  FlutterDesktopEngineRef engine_;
  WindowKind kind_;
  FlutterDesktopViewControllerRef controller_ = nullptr;
  int64_t view_id_ = -1;
  const char* create_failure_stage_ = nullptr;
};

// Implements the `kubedesk/windows` method channel used by the Dart window
// layer. Coordinates exchanged with Dart are in screen units: physical pixels
// with the origin at the top-left of the primary monitor. Each window reports
// its own `scale` (physical pixels per Flutter logical pixel).
class WindowManager {
 public:
  static WindowManager& Instance();

  // Creates the method channel on |engine|. Must run before the engine starts
  // executing Dart code so the first call from Dart finds a handler.
  void Initialize(FlutterDesktopEngineRef engine);

  // Registers the main window once its view exists.
  void AttachMain(FlutterDesktopViewControllerRef controller, HWND hwnd);

  // Queues a URL until the Dart navigator takes it.
  void ReceiveGuestLink(std::string link);
  DesktopIntegration& desktop() { return desktop_; }

  // Queues an installer path until Dart takes it.
  void ReceiveInstallerOffer(std::string path);

  // Hook for every window procedure. Returns true if the message was fully
  // handled and |result| holds the value to return.
  bool HandleMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam,
                     LRESULT* result);

  // What the frame of a window has at |position|, in screen coordinates: the
  // edges to resize by, and the title bar that the interface draws.
  LRESULT FrameHitTest(HWND hwnd, LPARAM position);

  // Fullscreen and placement restoration use explicit physical bounds.
  bool KeepsBoundsOnDpiChange(HWND hwnd);

  // Checked by the outer message loop after Flutter finishes dispatching.
  bool QuitRequested() const { return quit_requested_; }

  // Destroys all secondary windows. Called before the engine goes away.
  void DestroyAll();

 private:
  struct Entry {
    int64_t view_id = 0;
    HWND hwnd = nullptr;
    HWND view_hwnd = nullptr;
    std::optional<int64_t> ime_owner;
    WindowKind kind = WindowKind::kSession;
    std::unique_ptr<ViewWindow> window;  // null for the main window
    SIZE min_size = {0, 0};              // logical pixels, content area
    bool fullscreen = false;
    bool positioning_fullscreen = false;
    WINDOWPLACEMENT placement = {};
    LONG_PTR style = 0;
    // Icons made from a picture Dart gave the window; owned by the entry.
    HICON icon_big = nullptr;
    HICON icon_small = nullptr;
    bool shell_grouped = false;
    std::optional<bool> visible;
    std::string state = "normal";

    // The title bar that the interface draws, in pixels of the view.
    struct {
      std::vector<RECT> captions;
      std::vector<RECT> holes;  // inside the captions, for the view itself
      std::array<std::vector<RECT>, 3> buttons;  // minimize, maximize, close
      LRESULT hot = HTNOWHERE;  // the button under the pointer
      bool pressed = false;
    } title_bar;

    struct {
      bool geometry_pending = false;
      bool setting_bounds = false;
      std::optional<RECT> last_content;
      double last_scale = 0;
      double corner_radius = 0;
      RECT region_rect = {};
      int region_diameter = 0;
    } remote;
  };

  using Value = flutter::EncodableValue;
  using Map = flutter::EncodableMap;
  using Result = flutter::MethodResult<flutter::EncodableValue>;

  void Handle(const flutter::MethodCall<Value>& call,
              std::unique_ptr<Result> result);
  void CreateWindowFromArgs(const Map& args, std::unique_ptr<Result> result);
  void CreateRemoteWindow(const Map& args, WindowKind kind, Result& result);
  void UpdateRemoteWindow(const Map& args, Entry& entry, Result& result);
  void SetRemoteWindowState(Entry& entry, const std::string& state);
  bool SetRemoteBounds(Entry& entry, POINT origin, SIZE size, UINT flags);
  void QueueRemoteGeometry(Entry& entry);
  void SendRemoteGeometry(Entry& entry);
  void SendState(Entry& entry);
  bool HandleTitleBar(Entry& entry, UINT message, WPARAM wparam, LPARAM lparam,
                      LRESULT* result);
  void SetHotButton(Entry& entry, LRESULT hit, bool pressed = false);
  void SendVisibility(Entry& entry);
  void ApplyRemoteCorners(Entry& entry);
  void RequestQuit() { quit_requested_ = true; }
  Value Snapshot();
  Value Capabilities();
  bool SetImeSuppression(Entry& entry, std::optional<int64_t> owner);
  void SetIcon(Entry& entry, const std::vector<uint8_t>* png);
  void ReleaseIcons(Entry& entry);
  void SetFullscreen(Entry& entry, bool value);
  bool SetFullscreenBounds(Entry& entry, HMONITOR monitor,
                           bool frame_changed = false);
  void Send(const char* method, Map args);
  void RequestQuitIfNoWindows();
  Entry* FindByViewId(int64_t view_id);
  Entry* FindByHwnd(HWND hwnd);

  FlutterDesktopEngineRef engine_ = nullptr;
  int64_t main_view_id_ = 0;
  bool quit_requested_ = false;
  HWND ghost_hwnd_ = nullptr;
  std::unique_ptr<flutter::PluginRegistrarWindows> registrar_;
  std::unique_ptr<flutter::MethodChannel<Value>> channel_;
  std::unique_ptr<flutter::MethodChannel<Value>> guest_link_channel_;
  std::unique_ptr<flutter::MethodChannel<Value>> installer_offer_channel_;
  std::unique_ptr<WindowsInstall> installation_;
  std::unique_ptr<AppFileDrops> app_files_;
  std::unique_ptr<DesktopPointerLock> pointer_lock_;
  flutter::EncodableList guest_links_;
  flutter::EncodableList installer_offers_;
  DesktopIntegration desktop_;
  std::map<int64_t, Entry> entries_;
  // Closed windows are deleted later, never from inside their own window
  // procedure.
  std::vector<std::unique_ptr<ViewWindow>> zombies_;

  friend class ViewWindow;
  friend class DesktopIntegration;
};

#endif  // RUNNER_WINDOW_MANAGER_H_
