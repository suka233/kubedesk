import Cocoa
import FlutterMacOS

/// Coordinates the permission guide on the same engine as the desktop windows.
final class PermissionGuide {
  private enum Phase: String {
    case waitingForSettings, dragIntoList, enableToggle, granted, needsRestart
    case settingsClosed, installRequired, failed, ended
  }

  private final class Session {
    let id: Int
    let resume: GuideResume
    let bundle: URL
    var phase: Phase = .waitingForSettings
    var panel: PermissionGuidePanel?
    var grants: GuideGrants?
    var openingAt: TimeInterval = 0
    var lastWindowAt: TimeInterval?
    var grantedAt: TimeInterval?
    var readInFlight = false

    init(id: Int, resume: GuideResume, bundle: URL) {
      self.id = id
      self.resume = resume
      self.bundle = bundle
    }

    var entryKey: String { "\(resume.page.isAgent ? "agent" : "desktop").\(resume.permission.rawValue)" }
  }

  private let engine: FlutterEngine
  private let hasMultiView: Bool
  private let terminate: () -> Void
  private let channel: FlutterMethodChannel
  private let installation = GuideInstallation()
  private let probe = GuidePermissionProbe()
  private let entriesKey = "permissionGuide.observedEntries"
  private lazy var observedEntries = Set(UserDefaults.standard.stringArray(forKey: entriesKey) ?? [])
  private var initialResume = GuideResume.launchRequest()
  private var session: Session?
  private var nextID = 0
  private var followTimer: Timer?
  private var permissionTimer: Timer?
  private var openingSettings = false
  private var relaunching = false

  init(engine: FlutterEngine, hasMultiView: Bool, terminate: @escaping () -> Void) {
    self.engine = engine
    self.hasMultiView = hasMultiView
    self.terminate = terminate
    channel = FlutterMethodChannel(name: "kubedesk/permission-guide", binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result: result) }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let id = (args["guideId"] as? NSNumber)?.intValue
    switch call.method {
    case "start", "restartAndResume", "installAndRelaunch":
      guard let permission = GuidePermission(rawValue: args["permission"] as? String ?? ""),
            let page = GuidePage(rawValue: args["page"] as? String ?? "") else {
        result(error("arguments", "Expected a permission and guide page."))
        return
      }
      let resume = GuideResume(page: page, permission: permission)
      switch call.method {
      case "start": start(resume, result: result)
      case "restartAndResume": restart(resume, result: result)
      default: install(resume, result: result)
      }
    case "end":
      if let session, session.id == id { end(session) }
      result(nil)
    case "getStatus":
      let target = args["target"] as? String
      guard target == "desktop" || target == "agent" else {
        result(error("arguments", "Expected a permission target."))
        return
      }
      if installation.requiresInstall {
        result(status(GuideGrants(screenRecording: false, accessibility: false)))
        return
      }
      readGrants(agent: target == "agent") { grants, failure in
        if let grants { result(self.status(grants)) } else { result(failure) }
      }
    case "setDragRect":
      guard let panel = session?.panel, (args["viewId"] as? NSNumber)?.int64Value == panel.viewId else {
        result(nil)
        return
      }
      if let value = args["rect"] as? [String: Double], let x = value["x"], let y = value["y"],
         let width = value["width"], let height = value["height"],
         [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 {
        panel.setDragRect(NSRect(x: x, y: y, width: width, height: height),
                          label: args["label"] as? String, help: args["help"] as? String)
      } else {
        panel.setDragRect(nil)
      }
      result(nil)
    case "takeResume":
      takeResume(deadline: uptime + 10, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private func error(_ code: String, _ message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  private func status(_ grants: GuideGrants) -> [String: Any] {
    let location = installation.location
    return [
      "screenRecording": grants.screenRecording, "accessibility": grants.accessibility,
      "screenRecordingNeedsRestart": grants.screenRecordingNeedsRestart,
      "accessibilityNeedsRestart": grants.accessibilityNeedsRestart,
      "location": location.rawValue, "installedInApplications": location == .applications,
      "canInstall": installation.canInstall,
    ]
  }

  private func readGrants(agent: Bool, reply: @escaping (GuideGrants?, FlutterError?) -> Void) {
    if agent {
      channel.invokeMethod("getAgentStatus", arguments: nil) { response in
        if let grants = response as? [String: Bool], let screen = grants["screenRecording"],
           let accessibility = grants["accessibility"] {
          reply(GuideGrants(screenRecording: screen, accessibility: accessibility), nil)
        } else {
          reply(nil, response as? FlutterError ?? self.error("agent", "Could not check the host helper permissions."))
        }
      }
    } else {
      probe.read { reply($0, nil) }
    }
  }

  private func start(_ resume: GuideResume, result: @escaping FlutterResult) {
    guard hasMultiView else {
      result(error("unsupported", "The permission guide needs multi-view support."))
      return
    }
    guard !openingSettings else {
      result(error("guideBusy", "System Settings is already opening."))
      return
    }
    if let session { end(session) }
    nextID += 1
    let bundle = resume.page.isAgent ? DesktopMaintenancePlugin.helperBundleURL : Bundle.main.bundleURL
    let current = Session(id: nextID, resume: resume, bundle: bundle)
    session = current
    result(current.id)
    if installation.requiresInstall {
      publish(current, .installRequired)
      return
    }
    publish(current, .waitingForSettings)
    if !resume.page.isAgent { resume.rememberForSystemRelaunch() }
    readGrants(agent: resume.page.isAgent) { grants, failure in
      guard self.session === current else { return }
      guard let grants else {
        self.finish(current, .failed, message: failure?.message)
        return
      }
      current.grants = grants
      if grants.allows(resume.permission) {
        self.rememberEntry(current)
        self.finish(current, grants.needsRestart(resume.permission) ? .needsRestart : .granted)
      } else {
        self.openSettings(current)
      }
    }
  }

  private func openSettings(_ guide: Session) {
    openingSettings = true
    let resume = guide.resume
    if resume.page.isAgent {
      // Request from the independently identified helper. Its RPC opens Settings.
      channel.invokeMethod("requestAgentPermission", arguments: ["permission": resume.permission.rawValue]) { response in
        self.openingSettings = false
        guard self.session === guide else { return }
        if response == nil {
          self.watch(guide)
        } else {
          self.finish(guide, .failed, message: (response as? FlutterError)?.message ?? "Could not open helper settings.")
        }
      }
    } else {
      DispatchQueue.global(qos: .userInitiated).async {
        let opened = resume.permission.requestAndOpenSettings()
        DispatchQueue.main.async {
          self.openingSettings = false
          guard self.session === guide else { return }
          if opened {
            self.watch(guide)
          } else {
            self.finish(guide, .failed, message: "Could not open System Settings.")
          }
        }
      }
    }
  }

  private func publish(_ guide: Session, _ phase: Phase, message: String? = nil) {
    guide.phase = phase
    var payload: [String: Any] = guide.resume.wire
    payload["guideId"] = guide.id
    payload["phase"] = phase.rawValue
    payload["viewId"] = guide.panel?.viewId
    payload["location"] = installation.location.rawValue
    payload["canInstall"] = installation.canInstall
    payload["status"] = guide.grants.map(status)
    payload["message"] = message
    channel.invokeMethod("phaseChanged", arguments: payload)
  }

  private func watch(_ guide: Session) {
    guide.openingAt = uptime
    let follow = Timer(timeInterval: 0.05, repeats: true) { [weak self, weak guide] _ in
      if let self, let guide { self.followSettings(guide) }
    }
    let permissions = Timer(timeInterval: 0.5, repeats: true) { [weak self, weak guide] _ in
      if let self, let guide { self.poll(guide) }
    }
    followTimer = follow
    permissionTimer = permissions
    RunLoop.main.add(follow, forMode: .common)
    RunLoop.main.add(permissions, forMode: .common)
    followSettings(guide)
  }

  private func followSettings(_ guide: Session) {
    let bounds = PermissionSettingsWindow.bounds()
    let now = uptime
    if let bounds {
      guide.lastWindowAt = now
      if guide.panel == nil && guide.phase == .waitingForSettings {
        guide.panel = PermissionGuidePanel(engine: engine, bundle: guide.bundle) { [weak self, weak guide] point in
          guard let self, let guide, self.session === guide,
                guide.phase == .dragIntoList || guide.phase == .enableToggle,
                PermissionSettingsWindow.bounds()?.contains(point) == true else { return }
          self.rememberEntry(guide)
          self.publish(guide, .enableToggle)
        }
        publish(guide, entryPhase(guide))
      }
      guide.panel?.follow(bounds)
    } else {
      guide.panel?.follow(nil)
      // Brief gaps occur while switching panes. A grant already on screen keeps its completion state.
      if guide.grantedAt == nil && (guide.lastWindowAt.map { now - $0 > 0.75 } ?? (now - guide.openingAt > 12)) {
        finish(guide, .settingsClosed)
      }
    }
  }

  private func poll(_ guide: Session) {
    guard !guide.readInFlight else { return }
    guide.readInFlight = true
    readGrants(agent: guide.resume.page.isAgent) { grants, _ in
      guide.readInFlight = false
      guard self.session === guide, self.permissionTimer != nil, let grants else { return }
      let changed = guide.grants != grants
      guide.grants = grants
      let now = self.uptime
      if grants.allows(guide.resume.permission) {
        self.rememberEntry(guide)
        if let grantedAt = guide.grantedAt {
          if now - grantedAt >= 1 {
            self.finish(guide, grants.needsRestart(guide.resume.permission) ? .needsRestart : .granted)
          }
        } else {
          guide.grantedAt = now
          self.publish(guide, .granted)
        }
      } else if guide.grantedAt != nil || changed {
        guide.grantedAt = nil
        self.publish(guide, guide.panel == nil ? .waitingForSettings : self.entryPhase(guide))
      }
    }
  }

  private func rememberEntry(_ guide: Session) {
    if observedEntries.insert(guide.entryKey).inserted {
      UserDefaults.standard.set(observedEntries.sorted(), forKey: entriesKey)
    }
  }

  private func entryPhase(_ guide: Session) -> Phase {
    observedEntries.contains(guide.entryKey) ? .enableToggle : .dragIntoList
  }

  private func finish(_ guide: Session, _ phase: Phase, message: String? = nil) {
    followTimer?.invalidate()
    permissionTimer?.invalidate()
    followTimer = nil
    permissionTimer = nil
    if let panel = guide.panel {
      guide.panel = nil
      panel.close()
      panel.contentViewController = nil
    }
    publish(guide, phase, message: message)
  }

  private func end(_ guide: Session) {
    finish(guide, .ended)
    session = nil
    if !guide.resume.page.isAgent { GuideResume.clearRememberedPage() }
  }

  private func restart(_ resume: GuideResume, result: @escaping FlutterResult) {
    guard !resume.page.isAgent, !relaunching else {
      result(error("restartUnavailable", "This guide cannot restart the desktop app right now."))
      return
    }
    relaunching = true
    probe.read { grants in
      guard grants.needsRestart(resume.permission) else {
        self.relaunching = false
        result(self.error("restartUnavailable", "This permission does not currently need a restart."))
        return
      }
      self.relaunch(resume, bundle: Bundle.main.bundleURL, result: result)
    }
  }

  private func install(_ resume: GuideResume, result: @escaping FlutterResult) {
    guard installation.canInstall, !relaunching else {
      result(error("installUnavailable", "Copy the original app to Applications in Finder and reopen it from there."))
      return
    }
    relaunching = true
    DispatchQueue.global(qos: .userInitiated).async {
      let copy = Result { try self.installation.copyToApplications() }
      DispatchQueue.main.async {
        switch copy {
        case .success(let bundle): self.relaunch(resume, bundle: bundle, result: result)
        case .failure(let failure):
          self.relaunching = false
          result(self.error("installFailed", failure.localizedDescription))
        }
      }
    }
  }

  private func relaunch(_ resume: GuideResume, bundle: URL, result: @escaping FlutterResult) {
    resume.openApplication(at: bundle) { failure in
      if let failure {
        self.relaunching = false
        result(self.error("relaunchFailed", failure.localizedDescription))
      } else {
        result(nil)
        DispatchQueue.main.async { self.terminate() }
      }
    }
  }

  private func takeResume(deadline: TimeInterval, result: @escaping FlutterResult) {
    guard let initialResume else { result(nil); return }
    if let pid = initialResume.previousPID, let previous = NSRunningApplication(processIdentifier: pid),
       previous.bundleIdentifier == Bundle.main.bundleIdentifier, !previous.isTerminated {
      guard uptime < deadline else {
        result(error("relaunchBusy", "The previous app instance is still closing."))
        return
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.takeResume(deadline: deadline, result: result) }
    } else {
      self.initialResume = nil
      result(initialResume.resume.wire)
    }
  }
}
