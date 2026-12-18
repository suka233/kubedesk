import Cocoa
import CryptoKit
import FlutterMacOS
import ImageIO
import ServiceManagement
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate {
  private static var startsInTray: Bool {
    CommandLine.arguments.contains("--update-start-in-tray")
  }

  static func main() {
    if CommandLine.arguments.dropFirst().first == GuidePermissionProbe.argument {
      GuidePermissionProbe.runAndExit()
    }
    let request = DesktopAppLink.commandLine(Array(CommandLine.arguments.dropFirst()))
    if request.appLinkRequested {
      guard let link = request.link, let url = URL(string: link) else { return }
      if let running = NSRunningApplication.runningApplications(
        withBundleIdentifier: Bundle.main.bundleIdentifier ?? ""
      ).first(where: { $0.processIdentifier != getpid() && !$0.isTerminated }),
        let bundle = running.bundleURL
      {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        var delivered: Bool?
        NSWorkspace.shared.open([url], withApplicationAt: bundle,
                                configuration: configuration) { _, error in
          DispatchQueue.main.async { delivered = error == nil }
        }
        let deadline = Date().addingTimeInterval(5)
        while delivered == nil && Date() < deadline {
          RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.02)))
        }
        if delivered != true { exit(EXIT_FAILURE) }
        return
      }
      DesktopShell.shared.receiveAppLink(link)
      DesktopShell.shared.openedForAppLink = true
    }
    // AppKit reads this before launch. Allow each minimized remote window to
    // provide its own Dock tile image.
    UserDefaults.standard.register(defaults: ["AppleDockIconEnabled": true])
    _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
  }

  override func applicationWillFinishLaunching(_ notification: Notification) {
    super.applicationWillFinishLaunching(notification)
    UNUserNotificationCenter.current().delegate = DesktopShell.shared
    if Self.startsInTray { DesktopShell.shared.showUpdateTrayIcon() }
  }

  override func applicationDidHide(_ notification: Notification) {
    super.applicationDidHide(notification)
    DesktopShell.shared.showUpdateTrayIcon()
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    if ProcessInfo.processInfo.environment["KD_UPDATE_LAUNCH_MODE"] == "window" {
      WindowManager.shared.showMainWindow()
    }
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    let otherURLs = urls.filter { url in
      if let link = DesktopAppLink.canonical(url.absoluteString) {
        DesktopShell.shared.openedForAppLink = true
        DesktopShell.shared.receiveAppLink(link)
        return false
      }
      return url.scheme?.lowercased() != "kubedesk" || url.host?.lowercased() == "guest"
    }
    if !otherURLs.isEmpty {
      super.application(application, open: otherURLs)
      WindowManager.shared.receiveGuestLinks(otherURLs)
    }
  }

  // AppKit requests an untitled window for an ordinary launch. URL launches
  // go through application(_:open:) and can leave the Flutter view hidden.
  override func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
    if !Self.startsInTray && !DesktopShell.shared.openedForAppLink {
      WindowManager.shared.showMainWindow()
    }
    return true
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    // A session banner can be the only visible window, so ask about the main window itself.
    if WindowManager.shared.mainWindowVisible {
      return super.applicationShouldHandleReopen(sender, hasVisibleWindows: flag)
    }
    WindowManager.shared.showMainWindow()
    return false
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

/// The URL boundary used by both Launch Services and command-line activation.
enum DesktopAppLink {
  private static let prefix = "kubedesk://app/"
  private static let unreserved = CharacterSet(charactersIn:
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
  private static let component = #"\A(?:[A-Za-z0-9._~-]|%[0-9A-Fa-f]{2})+\z"#

  static func canonical(_ raw: String) -> String? {
    guard raw.hasPrefix(prefix), raw.utf8.count <= 4096 else { return nil }
    let parts = raw.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    let encoded = parts.compactMap { part -> String? in
      guard part.range(of: component, options: .regularExpression) != nil,
            let id = part.removingPercentEncoding, id != ".", id != "..",
            !id.utf8.contains(where: { $0 < 32 || $0 == 127 || $0 == 47 || $0 == 92 })
      else { return nil }
      return id.addingPercentEncoding(withAllowedCharacters: unreserved)
    }
    return encoded.count == 2 ? prefix + encoded.joined(separator: "/") : nil
  }

  static func commandLine(_ args: [String]) -> (appLinkRequested: Bool, link: String?) {
    if let flag = args.firstIndex(of: "--open") {
      guard flag + 1 < args.count else { return (true, nil) }
      let url = args[flag + 1]
      if URLComponents(string: url)?.host?.lowercased() == "guest",
         url.lowercased().hasPrefix("kubedesk://") { return (false, nil) }
      return (true, canonical(url))
    }
    if let url = args.first(where: {
      $0.lowercased().hasPrefix("kubedesk:") && URLComponents(string: $0)?.host?.lowercased() != "guest"
    }) { return (true, canonical(url)) }
    return (false, nil)
  }
}

private final class DesktopEvents: NSObject, FlutterStreamHandler {
  private var sink: FlutterEventSink?
  private var pending: [String] = []

  func send(_ value: String) {
    if let sink { sink(value) } else { pending.append(value) }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    pending.forEach { events($0) }
    pending.removeAll()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }
}

private enum DesktopShellError: LocalizedError {
  case arguments, icon, shortcutCollision, permission

  var errorDescription: String? {
    switch self {
    case .arguments: return "Invalid desktop integration arguments."
    case .icon: return "The icon could not be decoded or written."
    case .shortcutCollision: return "A different application already uses the shortcut name."
    case .permission: return "Notifications are disabled."
    }
  }
}

/// Native services shared by the views in the desktop engine.
final class DesktopShell: NSObject, UNUserNotificationCenterDelegate {
  static let shared = DesktopShell()
  private let trayActions = DesktopEvents()
  private let notificationClicks = DesktopEvents()
  private let openAppLinks = DesktopEvents()
  private var methods: FlutterMethodChannel?
  private var eventChannels: [FlutterEventChannel] = []
  private var statusItem: NSStatusItem?
  var hasTrayIcon: Bool { statusItem != nil }
  private var badges: [(viewId: Int64, label: String)] = []
  private(set) var keepInTray = false
  var openedForAppLink = false

  func attach(_ messenger: FlutterBinaryMessenger) {
    let name = "kubedesk/desktop"
    methods = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    methods?.setMethodCallHandler { [weak self] call, result in self?.handle(call, result: result) }
    eventChannels = [("trayActions", trayActions), ("notificationClicks", notificationClicks),
                     ("openAppLink", openAppLinks)].map { suffix, events in
      let channel = FlutterEventChannel(name: "\(name)/\(suffix)", binaryMessenger: messenger)
      channel.setStreamHandler(events)
      return channel
    }
  }

  func receiveAppLink(_ link: String) { openAppLinks.send(link) }

  func showUpdateTrayIcon() { _ = ensureStatusItem() }

  func forgetBadge(for viewId: Int64) {
    guard badges.contains(where: { $0.viewId == viewId }) else { return }
    badges.removeAll { $0.viewId == viewId }
    NSApp.dockTile.badgeLabel = badges.last?.label
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let viewId = (args["viewId"] as? NSNumber)?.int64Value
    let png = (args["iconPng"] as? FlutterStandardTypedData)?.data
    do {
      switch call.method {
      case "setTrayMenu":
        guard let items = call.arguments as? [[String: Any]] else { throw DesktopShellError.arguments }
        try setTrayMenu(items)
      case "setKeepInTray":
        guard let value = call.arguments as? Bool else { throw DesktopShellError.arguments }
        if value { _ = ensureStatusItem() }
        keepInTray = value
      case "setWindowGroup":
        guard let viewId, let name = args["name"] as? String, !name.isEmpty,
              let link = args["relaunchLink"] as? String, DesktopAppLink.canonical(link) != nil
        else { throw DesktopShellError.arguments }
        if let png, let bytes = args["iconPng"] as? FlutterStandardTypedData {
          guard NSImage(data: png) != nil else { throw DesktopShellError.icon }
          WindowManager.shared.setDesktopIcon(bytes, viewId: viewId)
        }
      case "setBadge":
        guard let viewId else { throw DesktopShellError.arguments }
        if WindowManager.shared.hasDesktopWindow(viewId) {
          badges.removeAll { $0.viewId == viewId }
          if let label = args["label"] as? String, !label.isEmpty { badges.append((viewId, label)) }
          NSApp.dockTile.badgeLabel = badges.last?.label
        }
      case "showNotification":
        guard let id = args["id"] as? String, !id.isEmpty, id.utf8.count <= 4096,
              let title = args["title"] as? String, let body = args["body"] as? String
        else { throw DesktopShellError.arguments }
        showNotification(id: id, title: title, body: body, png: png, result: result)
        return
      case "createShortcut", "removeShortcut":
        guard let name = args["name"] as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty,
              let raw = args["link"] as? String, let link = DesktopAppLink.canonical(raw)
        else { throw DesktopShellError.arguments }
        try updateShortcut(name: name, link: link, png: png, remove: call.method == "removeShortcut")
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    } catch {
      result(FlutterError(code: "desktop", message: error.localizedDescription, details: nil))
    }
  }

  private func ensureStatusItem() -> NSStatusItem {
    if let statusItem { return statusItem }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle",
                                accessibilityDescription: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
    item.button?.target = self
    item.button?.action = #selector(openMainFromTray)
    statusItem = item
    return item
  }

  @objc private func openMainFromTray() { WindowManager.shared.showMainWindow(activate: true) }

  private func setTrayMenu(_ values: [[String: Any]]) throws {
    let menu = NSMenu()
    menu.autoenablesItems = false
    for value in values {
      if value["separator"] as? Bool == true {
        menu.addItem(.separator())
        continue
      }
      guard let label = value["label"] as? String, let id = value["id"] as? String, !id.isEmpty
      else { throw DesktopShellError.arguments }
      let item = NSMenuItem(title: label, action: #selector(selectTrayItem(_:)), keyEquivalent: "")
      item.target = self
      item.isEnabled = value["enabled"] as? Bool != false
      item.representedObject = id
      menu.addItem(item)
    }
    ensureStatusItem().menu = values.isEmpty ? nil : menu
  }

  @objc private func selectTrayItem(_ item: NSMenuItem) {
    if let id = item.representedObject as? String { trayActions.send(id) }
  }

  private func showNotification(id: String, title: String, body: String, png: Data?,
                                result: @escaping FlutterResult) {
    let center = UNUserNotificationCenter.current()
    let reply: (Error?) -> Void = { error in
      DispatchQueue.main.async {
        result(error.map { FlutterError(code: "notification", message: $0.localizedDescription, details: nil) })
      }
    }
    center.requestAuthorization(options: [.alert]) { allowed, error in
      guard allowed, error == nil else { reply(error ?? DesktopShellError.permission); return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.userInfo = ["notificationId": id]
      let token = UUID().uuidString
      let files = FileManager.default
      let directory = files.temporaryDirectory.appendingPathComponent(token, isDirectory: true)
      do {
        if let png {
          try files.createDirectory(at: directory, withIntermediateDirectories: false)
          let icon = directory.appendingPathComponent("icon.png")
          try png.write(to: icon)
          content.attachments = [try UNNotificationAttachment(identifier: "icon", url: icon)]
        }
        center.add(UNNotificationRequest(identifier: token, content: content, trigger: nil)) { error in
          if png != nil { try? files.removeItem(at: directory) }
          reply(error)
        }
      } catch {
        try? files.removeItem(at: directory)
        reply(error)
      }
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .list])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
       let id = response.notification.request.content.userInfo["notificationId"] as? String {
      DispatchQueue.main.async { self.notificationClicks.send(id) }
    }
    completionHandler()
  }

  private func updateShortcut(name: String, link: String, png: Data?, remove: Bool) throws {
    let files = FileManager.default
    let applications = files.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    let folder = applications.appendingPathComponent("KubeDesk Apps", isDirectory: true)
    guard let owner = Bundle.main.bundleIdentifier else { throw DesktopShellError.arguments }
    let digest = SHA256.hash(data: Data(link.utf8)).map { String(format: "%02x", $0) }.joined()
    let identifier = "\(owner).launcher.\(digest)"
    let allowed = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
    let sanitized = name.components(separatedBy: allowed).joined(separator: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    var base = ""
    for character in sanitized {
      guard base.utf8.count + String(character).utf8.count <= 180 else { break }
      base.append(character)
    }
    guard !base.isEmpty else { throw DesktopShellError.arguments }
    let candidates = [base, "\(base) (\(digest.prefix(12)))"].map {
      folder.appendingPathComponent("\($0).app", isDirectory: true)
    }
    func isOwned(_ bundle: URL) -> Bool {
      guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
            let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
      else { return false }
      return info["CFBundleIdentifier"] as? String == identifier
    }
    let existing = candidates.filter(isOwned)
    if remove {
      for bundle in existing { try files.removeItem(at: bundle) }
      return
    }
    guard let bundle = existing.first ?? candidates.first(where: { !files.fileExists(atPath: $0.path) })
    else { throw DesktopShellError.shortcutCollision }

    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let staged = folder.appendingPathComponent(".\(UUID().uuidString).app", isDirectory: true)
    defer { try? files.removeItem(at: staged) }
    let contents = staged.appendingPathComponent("Contents", isDirectory: true)
    let executables = contents.appendingPathComponent("MacOS", isDirectory: true)
    let resources = contents.appendingPathComponent("Resources", isDirectory: true)
    try files.createDirectory(at: executables, withIntermediateDirectories: true)
    try files.createDirectory(at: resources, withIntermediateDirectories: true)
    var info: [String: Any] = [
      "CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleDisplayName": name,
      "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleExecutable": "Launch",
      "LSUIElement": true,
    ]
    let icon = resources.appendingPathComponent("AppIcon.icns")
    if let png {
      try Self.iconFile(from: png).write(to: icon)
      info["CFBundleIconFile"] = "AppIcon.icns"
    } else if let standardIcon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
      try files.copyItem(at: standardIcon, to: icon)
      info["CFBundleIconFile"] = "AppIcon.icns"
    }
    let executable = executables.appendingPathComponent("Launch")
    let quotedOwner = owner.replacingOccurrences(of: "'", with: "'\\''")
    try "#!\(_PATH_BSHELL)\nexec open -b '\(quotedOwner)' '\(link)'\n"
      .write(to: executable, atomically: true, encoding: .utf8)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    if existing.isEmpty {
      try files.moveItem(at: staged, to: bundle)
    } else {
      _ = try files.replaceItemAt(bundle, withItemAt: staged)
    }
  }

  private static func iconFile(from png: Data) throws -> Data {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
          ] as CFDictionary)
    else { throw DesktopShellError.icon }

    func length(_ value: Int) -> Data {
      withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }
    var entries = Data()
    for (size, type) in [(32, "icp5"), (128, "ic07"), (256, "ic08")] {
      guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                    bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw DesktopShellError.icon }
      let scale = CGFloat(size) / CGFloat(max(image.width, image.height))
      let width = CGFloat(image.width) * scale
      let height = CGFloat(image.height) * scale
      context.interpolationQuality = .high
      context.draw(image, in: CGRect(x: (CGFloat(size) - width) / 2, y: (CGFloat(size) - height) / 2,
                                     width: width, height: height))
      guard let cgImage = context.makeImage(),
            let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
      else { throw DesktopShellError.icon }
      entries.append(contentsOf: type.utf8)
      entries.append(length(data.count + 8))
      entries.append(data)
    }
    return Data("icns".utf8) + length(entries.count + 8) + entries
  }
}

/// Bundle-owned helper registration. Permission queries execute inside the helper.
final class DesktopMaintenancePlugin {
  private let channel: FlutterMethodChannel

  static var helperBundleURL: URL {
    let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""
    return Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/\(name) Agent.app")
  }

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "kubedesk/maintenance", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard #available(macOS 13.0, *) else {
        result(FlutterError(code: "unsupported", message: "macOS 13 or later is required", details: nil))
        return
      }
      let identifier = (Bundle.main.bundleIdentifier ?? "") + ".agent"
      let helper = Self.helperBundleURL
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
                result(Self.agentError(error))
              } else { result(nil) }
            }
          }
        case "registerService":
          let status = try Self.registerService(status: { service.status }, register: service.register)
          result(Self.describe(status, identifier: identifier))
        case "unregisterService":
          if service.status != .notRegistered && service.status != .notFound { try service.unregister() }
          result(Self.describe(service.status, identifier: identifier))
        case "serviceStatus":
          result(Self.describe(service.status, identifier: identifier))
        case "openLoginSettings":
          SMAppService.openSystemSettingsLoginItems()
          result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      } catch {
        result(Self.agentError(error))
      }
    }
  }

  @available(macOS 13.0, *)
  static func registerService(
    status: () -> SMAppService.Status,
    register: () throws -> Void
  ) throws -> SMAppService.Status {
    let current = status()
    guard current == .notFound || current == .notRegistered else { return current }
    do {
      try register()
    } catch {
      // Registration can report an error even when the item is now registered.
      let updated = status()
      if updated == .requiresApproval || updated == .enabled { return updated }
      throw error
    }
    return status()
  }

  @available(macOS 13.0, *)
  private static func describe(_ state: SMAppService.Status, identifier: String) -> [String: Any] {
    let status: String
    switch state {
    case .enabled: status = "enabled"
    case .requiresApproval: status = "requiresApproval"
    case .notFound: status = "notFound"
    case .notRegistered: status = "notRegistered"
    @unknown default: status = "unknown"
    }
    return ["status": status, "bundleId": identifier]
  }

  static func agentError(_ error: Error) -> FlutterError {
    let nativeError = error as NSError
    return FlutterError(
      code: "agent",
      message: nativeError.localizedDescription,
      details: ["domain": nativeError.domain, "code": nativeError.code]
    )
  }
}
