import ApplicationServices
import Cocoa
import CoreGraphics
import Darwin

enum GuidePermission: String {
  case screenRecording, accessibility

  func requestAndOpenSettings() -> Bool {
    guard let library = Bundle.main.privateFrameworksURL?.appendingPathComponent("libkd_sdk.dylib"),
          let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL) else { return false }
    defer { dlclose(handle) }
    guard let entry = dlsym(handle, "kd_macos_permission_request") else { return false }
    typealias Request = @convention(c) (Int32) -> Int32
    let request = unsafeBitCast(entry, to: Request.self)
    return request(self == .screenRecording ? 0 : 1) == 0
  }
}

struct GuideGrants: Equatable {
  let screenRecording: Bool
  let accessibility: Bool
  var screenRecordingNeedsRestart = false
  var accessibilityNeedsRestart = false

  func allows(_ permission: GuidePermission) -> Bool {
    permission == .screenRecording ? screenRecording : accessibility
  }

  func needsRestart(_ permission: GuidePermission) -> Bool {
    permission == .screenRecording ? screenRecordingNeedsRestart : accessibilityNeedsRestart
  }

  static func current() -> GuideGrants {
    GuideGrants(screenRecording: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted())
  }
}

/// A fresh instance of this executable can see grants cached by the running process.
final class GuidePermissionProbe {
  static let argument = "--probe-desktop-permissions"
  private var screenUsableSinceLaunch = CGPreflightScreenCaptureAccess()
  private var replies: [(GuideGrants) -> Void] = []
  private var runningProbe: Process?

  static func runAndExit() -> Never {
    let grants = GuideGrants.current()
    exit((grants.screenRecording ? 1 : 0) | (grants.accessibility ? 2 : 0))
  }

  func read(_ reply: @escaping (GuideGrants) -> Void) {
    replies.append(reply)
    guard runningProbe == nil else { return }
    let child = Process()
    runningProbe = child
    child.executableURL = Bundle.main.executableURL
    child.arguments = [Self.argument]
    child.standardInput = FileHandle.nullDevice
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    child.terminationHandler = { [weak self] process in
      let flags = process.terminationStatus
      let live = process.terminationReason == .exit && (0...3).contains(flags)
        ? GuideGrants(screenRecording: flags & 1 != 0, accessibility: flags & 2 != 0) : nil
      DispatchQueue.main.async { self?.finish(live) }
    }
    do {
      try child.run()
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak child] in
        if let child, child.isRunning { child.terminate() }
      }
    } catch {
      finish(nil)
    }
  }

  private func finish(_ live: GuideGrants?) {
    let local = GuideGrants.current()
    var grants = live ?? local
    if !grants.screenRecording { screenUsableSinceLaunch = false }
    grants.screenRecordingNeedsRestart = grants.screenRecording && (!screenUsableSinceLaunch || !local.screenRecording)
    grants.accessibilityNeedsRestart = grants.accessibility && !local.accessibility
    let pending = replies
    replies.removeAll()
    runningProbe = nil
    pending.forEach { $0(grants) }
  }
}

enum GuidePage: String {
  case onboarding, desktopDialog, agentDialog

  var isAgent: Bool { self == .agentDialog }
}

struct GuideResume {
  static let argument = "--resume-permission-guide"
  private static let defaultsKey = "permissionGuide.resume"
  let page: GuidePage
  let permission: GuidePermission

  var wire: [String: String] { ["page": page.rawValue, "permission": permission.rawValue] }

  func rememberForSystemRelaunch() {
    UserDefaults.standard.set([
      "page": page.rawValue, "permission": permission.rawValue,
      "expires": Date().addingTimeInterval(600),
    ], forKey: Self.defaultsKey)
  }

  static func clearRememberedPage() { UserDefaults.standard.removeObject(forKey: defaultsKey) }

  static func launchRequest() -> (resume: GuideResume, previousPID: pid_t?)? {
    let arguments = CommandLine.arguments.dropFirst()
    if let index = arguments.firstIndex(of: argument) {
      let values = Array(arguments.suffix(from: arguments.index(after: index)))
      if values.count == 3, let page = GuidePage(rawValue: values[0]),
         let permission = GuidePermission(rawValue: values[1]), let pid = pid_t(values[2]), pid > 0 {
        clearRememberedPage()
        return (GuideResume(page: page, permission: permission), pid)
      }
    }
    let remembered = UserDefaults.standard.dictionary(forKey: defaultsKey)
    clearRememberedPage()
    guard let remembered, let expires = remembered["expires"] as? Date, expires > Date(),
          let page = GuidePage(rawValue: remembered["page"] as? String ?? ""), !page.isAgent,
          let permission = GuidePermission(rawValue: remembered["permission"] as? String ?? ""),
          GuideGrants.current().allows(permission) else { return nil }
    return (GuideResume(page: page, permission: permission), nil)
  }

  func openApplication(at bundle: URL, completion: @escaping (Error?) -> Void) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.arguments = [Self.argument, page.rawValue, permission.rawValue, String(getpid())]
    configuration.environment = ProcessInfo.processInfo.environment.filter {
      ["KD_DATA_DIR", "KD_SERVER", "KD_SERVER_KEY"].contains($0.key)
    }
    NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, error in
      DispatchQueue.main.async { completion(error) }
    }
  }
}

struct GuideInstallation {
  enum Location: String { case applications, other, mountedVolume, translocated }

  private let bundle = Bundle.main.bundleURL
  private let applications = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)[0]

  var location: Location {
    let path = bundle.resolvingSymlinksInPath().path
    if path.hasPrefix("/private/var/folders/") && path.contains("/AppTranslocation/") { return .translocated }
    if path.hasPrefix("/Volumes/") { return .mountedVolume }
    let folders = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
    return folders.contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
      ? .applications : .other
  }

  var requiresInstall: Bool { location == .mountedVolume || location == .translocated }

  private var destination: URL { applications.appendingPathComponent(bundle.lastPathComponent) }

  var canInstall: Bool {
    let files = FileManager.default
    return location == .mountedVolume && files.isWritableFile(atPath: applications.path) &&
      !files.fileExists(atPath: destination.path)
  }

  func copyToApplications() throws -> URL {
    guard canInstall else { throw CocoaError(.fileWriteNoPermission) }
    let files = FileManager.default
    let staging = applications.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: staging) }
    let stagedBundle = staging.appendingPathComponent(bundle.lastPathComponent)
    try files.copyItem(at: bundle, to: stagedBundle)
    // An existing installation may appear while the copy is in progress.
    let renamed = stagedBundle.withUnsafeFileSystemRepresentation { source in
      destination.withUnsafeFileSystemRepresentation { target in
        renamex_np(source, target, UInt32(RENAME_EXCL))
      }
    }
    guard renamed == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    return destination
  }
}
