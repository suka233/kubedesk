import Cocoa
import FlutterMacOS
import ServiceManagement

@main
class AppDelegate: FlutterAppDelegate {
  static func main() {
    // AppKit reads this before launch. Allow each minimized remote window to
    // provide its own Dock tile image.
    UserDefaults.standard.register(defaults: ["AppleDockIconEnabled": true])
    _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    super.application(application, open: urls)
    WindowManager.shared.receiveGuestLinks(urls)
  }

  // The Dart side decides when the application quits (it may ask first).
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    return WindowManager.shared.shouldTerminate()
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}

/// Bundle-owned helper registration. Permission queries execute inside the helper.
final class DesktopMaintenancePlugin {
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "kubedesk/maintenance", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard #available(macOS 13.0, *) else {
        result(FlutterError(code: "unsupported", message: "macOS 13 or later is required", details: nil))
        return
      }
      let identifier = (Bundle.main.bundleIdentifier ?? "") + ".agent"
      let product = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""
      let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/\(product) Agent.app")
      let service = SMAppService.loginItem(identifier: identifier)
      do {
        switch call.method {
        case "startHelper":
          guard FileManager.default.fileExists(atPath: helper.path) else {
            result(FlutterError(code: "unavailable", message: "Host helper is missing", details: nil))
            return
          }
          let config = NSWorkspace.OpenConfiguration()
          config.activates = false
          if let args = call.arguments as? [String: String], let directory = args["dataDir"] {
            config.arguments = ["--permissions", "--data-dir", directory]
          }
          NSWorkspace.shared.openApplication(at: helper, configuration: config) { _, error in
            DispatchQueue.main.async {
              if let error = error {
                result(FlutterError(code: "agent", message: error.localizedDescription, details: nil))
              } else { result(nil) }
            }
          }
        case "registerService":
          if service.status == .notRegistered { try service.register() }
          result(Self.describe(service, identifier: identifier))
        case "unregisterService":
          if service.status != .notRegistered && service.status != .notFound { try service.unregister() }
          result(Self.describe(service, identifier: identifier))
        case "serviceStatus":
          result(Self.describe(service, identifier: identifier))
        case "openLoginSettings":
          SMAppService.openSystemSettingsLoginItems()
          result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      } catch {
        result(FlutterError(code: "agent", message: error.localizedDescription, details: nil))
      }
    }
  }

  @available(macOS 13.0, *)
  private static func describe(_ service: SMAppService, identifier: String) -> [String: Any] {
    let status: String
    switch service.status {
    case .enabled: status = "enabled"
    case .requiresApproval: status = "requiresApproval"
    case .notFound: status = "notFound"
    default: status = "notRegistered"
    }
    return ["status": status, "bundleId": identifier]
  }
}
