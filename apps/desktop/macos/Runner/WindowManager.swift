import Cocoa
import FlutterMacOS

/// Creates and tracks the application's windows. All windows share one Flutter
/// engine; each window hosts one additional Flutter view. The Dart side talks
/// to this class through the `kubedesk/windows` method channel.
///
/// The tabbed workspace uses screen points. Remote app geometry uses backing
/// pixels and reports the current pixel ratio separately.
final class WindowManager: NSObject, NSWindowDelegate {
  static let shared = WindowManager()

  private enum Kind: String {
    case main, session, aux, remoteApp, remoteAppPopup

    var isRemoteApp: Bool { self == .remoteApp || self == .remoteAppPopup }
    var hasTabChrome: Bool { self == .main || self == .session }
  }

  private enum RemoteState: String {
    case normal, minimized, maximized, fullscreen
  }

  private struct Geometry {
    let origin: NSPoint
    let size: NSSize
    let scale: CGFloat
  }

  private final class Entry {
    let window: NSWindow
    let controller: FlutterViewController
    let kind: Kind
    var cornerRadiusPx: CGFloat = 0
    var geometryTimer: Timer?
    var lastGeometry: Geometry?
    var visibilityReady: Bool
    var reportedVisibility: Bool?
    var state = RemoteState.normal
    var pendingState: RemoteState?
    var fullScreenTransition = false
    var closing = false

    init(window: NSWindow, controller: FlutterViewController, kind: Kind) {
      self.window = window
      self.controller = controller
      self.kind = kind
      self.visibilityReady = kind != .aux
    }

    var allowsRemotePlacement: Bool {
      kind == .remoteAppPopup ||
        (!fullScreenTransition && !window.isMiniaturized && !window.isZoomed &&
          !window.styleMask.contains(.fullScreen))
    }
  }

  private var engine: FlutterEngine?
  private var channel: FlutterMethodChannel?
  private var appFiles: DesktopAppFiles?
  private var pointerLock: DesktopPointerLock?
  private var guestLinkChannel: FlutterMethodChannel?
  private var guestLinks: [String] = []
  private var maintenance: DesktopMaintenancePlugin?
  private var permissionGuide: PermissionGuide?
  private var entries: [Int64: Entry] = [:]
  private var mainViewId: Int64 = 0
  private var forceQuit = false
  private var showMainOnAttach = false
  private let ghost = GhostPanel()

  /// Development aid (debug builds only): when the process is started with
  /// KUBEDESK_E2E set, the Dart test driver can post synthetic mouse events into
  /// the application's own event queue and pin the pointer position reported by
  /// `snapshot`.
  private var pointerOverride: NSPoint?
  private var eventCounter = 0
  #if DEBUG
    private let e2eEnabled = ProcessInfo.processInfo.environment["KUBEDESK_E2E"] != nil
  #endif

  /// Height of the strip the Dart side draws inside the title bar area.
  private let chromeHeight: CGFloat = 40

  /// False when the embedder lacks multi-view support; the application then
  /// works with a single window.
  private var multiView = false

  // MARK: Setup

  /// Creates the one engine all windows share and switches it to multi-view
  /// mode. Must run before any view controller is created: the embedder only
  /// accepts the switch while the engine has no views. The selector is not in
  /// the public header of this Flutter release (it is what the framework's own
  /// windowing support uses), so its presence is checked and, when missing,
  /// the application stays single-window.
  func prepareEngine() -> FlutterEngine {
    let engine = FlutterEngine(name: "kubedesk", project: nil, allowHeadlessExecution: true)
    let enable = NSSelectorFromString("enableMultiView")
    if engine.responds(to: enable) {
      _ = engine.perform(enable)
      multiView = true
    }
    self.engine = engine
    // The channel exists before Dart code starts running.
    let channel = FlutterMethodChannel(
      name: "kubedesk/windows", binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    self.appFiles = DesktopAppFiles(messenger: engine.binaryMessenger) { [weak self] id in
      guard let entry = self?.entries[id], !entry.closing else { return nil }
      return entry.window as? AppFileWindow
    }
    self.pointerLock = DesktopPointerLock(messenger: engine.binaryMessenger) { [weak self] id in
      guard let entry = self?.entries[id], !entry.closing else { return nil }
      return entry.controller.view
    }
    self.maintenance = DesktopMaintenancePlugin(messenger: engine.binaryMessenger)
    self.permissionGuide = PermissionGuide(engine: engine, hasMultiView: multiView) { [weak self] in
      self?.terminate()
    }
    DesktopShell.shared.attach(engine.binaryMessenger)
    receiveGuestLinks(CommandLine.arguments.dropFirst().compactMap { URL(string: $0) })
    let guestLinkChannel = FlutterMethodChannel(
      name: "kubedesk/guest-links", binaryMessenger: engine.binaryMessenger)
    guestLinkChannel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "takePending", let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      let pending = self.guestLinks
      self.guestLinks.removeAll()
      result(pending)
    }
    self.guestLinkChannel = guestLinkChannel
    // The engine has to be running before the first view can be added.
    engine.run(withEntrypoint: nil)
    return engine
  }

  func receiveGuestLinks(_ urls: [URL]) {
    let links = urls.filter {
      $0.scheme?.lowercased() == "kubedesk" && $0.host?.lowercased() == "guest"
    }.map(\.absoluteString)
    guard !links.isEmpty else { return }
    guestLinks.append(contentsOf: links)
    guestLinkChannel?.invokeMethod("pending", arguments: nil)
    showMainWindow()
  }

  func attachMain(window: NSWindow, controller: FlutterViewController) {
    mainViewId = controller.viewIdentifier
    entries[mainViewId] = Entry(window: window, controller: controller, kind: .main)
    window.delegate = self
    window.collectionBehavior.insert(.fullScreenPrimary)
    ghost.pointer = { [weak self] in self?.currentPointer() ?? NSEvent.mouseLocation }
    applyTabChrome(window)
    window.setContentSize(NSSize(width: 1100, height: 720))
    window.contentMinSize = NSSize(width: 940, height: 620)
    window.center()
    if showMainOnAttach { showMainWindow() }
  }

  var mainWindowVisible: Bool { entries[mainViewId]?.window.isVisible ?? false }

  func showMainWindow(activate: Bool = false) {
    guard let window = entries[mainViewId]?.window else { showMainOnAttach = true; return }
    showMainOnAttach = false
    if window.isMiniaturized { window.deminiaturize(nil) }
    if activate { NSApp.activate(ignoringOtherApps: true) }
    window.makeKeyAndOrderFront(nil)
  }

  func hasDesktopWindow(_ viewId: Int64) -> Bool {
    guard let entry = entries[viewId] else { return false }
    return !entry.closing && entry.kind != .remoteAppPopup && entry.kind != .aux
  }

  func setDesktopIcon(_ png: FlutterStandardTypedData, viewId: Int64) {
    if hasDesktopWindow(viewId), let entry = entries[viewId] { setIcon(png, entry: entry) }
  }

  private func applyTabChrome(_ window: NSWindow) {
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.styleMask.insert(.fullSizeContentView)
    window.isReleasedWhenClosed = false
    layoutTrafficLights(window)
  }

  /// Vertically centres the window buttons in the strip the Dart side draws
  /// in the title area, and gives them a little more room on the left.
  private func layoutTrafficLights(_ window: NSWindow) {
    guard !window.styleMask.contains(.fullScreen),
      let close = window.standardWindowButton(.closeButton),
      let mini = window.standardWindowButton(.miniaturizeButton),
      let zoom = window.standardWindowButton(.zoomButton),
      let titlebar = close.superview,
      let container = titlebar.superview
    else { return }
    // AppKit lays the title bar out again on resize and similar events;
    // nothing to do while our layout still holds.
    if container.frame.height == chromeHeight && close.frame.origin.x == 16 { return }
    var frame = container.frame
    frame.size.height = chromeHeight
    frame.origin.y = window.frame.height - chromeHeight
    container.frame = frame
    var tf = titlebar.frame
    tf.size.height = chromeHeight
    tf.origin.y = 0
    titlebar.frame = tf
    let spacing = mini.frame.minX - close.frame.minX
    let y = (chromeHeight - close.frame.height) / 2
    for (i, b) in [close, mini, zoom].enumerated() {
      b.setFrameOrigin(NSPoint(x: 16 + CGFloat(i) * spacing, y: y))
    }
  }

  // MARK: Method channel

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    func viewId() -> Int64? { (args["viewId"] as? NSNumber)?.int64Value }

    switch call.method {
    case "capabilities":
      result([
        "platform": "macos",
        "multiView": multiView,
        "ghost": true,
        "mainViewId": mainViewId,
        "chromeHeight": chromeHeight,
        "leadingInset": trafficLightInset(),
      ])
    case "updatePresence":
      func isOpen(_ window: NSWindow) -> Bool { window.isVisible || window.isMiniaturized }
      // CoreGraphics defines all input event types as the all-bits-set value.
      let anyInput = unsafeBitCast(UInt32.max, to: CGEventType.self)
      let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
      let openWindow = entries.values.contains { isOpen($0.window) } ||
        (NSApp.modalWindow.map(isOpen) ?? false)
      result([
        "visible": !NSApp.isHidden && openWindow,
        "mainOpen": !NSApp.isHidden && (entries[mainViewId].map { isOpen($0.window) } ?? false),
        "hasTray": DesktopShell.shared.hasTrayIcon,
        "idleMillis": Int(min(idle, 86400) * 1000),
      ])
    case "updateLaunchReady":
      do {
        if let path = ProcessInfo.processInfo.environment["KD_UPDATE_READY_FILE"] {
          try Data(String(getpid()).utf8).write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        result(nil)
      } catch {
        result(FlutterError(code: "update", message: error.localizedDescription, details: nil))
      }
    case "createWindow":
      createWindow(args, result: result)
    case "updateRemoteAppWindow":
      if let id = viewId(), let e = entries[id], !e.closing {
        updateRemoteWindow(e, args: args, result: result)
      } else { result(nil) }
    case "setRemoteAppWindowState":
      guard let name = args["state"] as? String, let state = RemoteState(rawValue: name) else {
        result(badArguments("Expected a remote app window state."))
        return
      }
      if let id = viewId(), let e = entries[id], !e.closing {
        guard e.kind.isRemoteApp else {
          result(badArguments("Expected a remote app view."))
          return
        }
        if e.kind == .remoteApp { setRemoteState(state, entry: e) }
      }
      result(nil)
    case "closeWindow":
      if let id = viewId(), let e = entries[id], !e.closing {
        if e.kind == .main && DesktopShell.shared.keepInTray {
          e.window.orderOut(nil)
          sendVisibility(e.window)
        } else {
          // Decide while closing this window, before any other cleanup can leave the app empty.
          let shouldQuit = e.kind != .main && e.kind != .remoteAppPopup &&
            Self.shouldQuitAfterClosingWindow(
              userInitiated: args["userInitiated"] as? Bool == true,
              keepInTray: DesktopShell.shared.keepInTray,
              hasOtherOpenWindow: hasOpenWindow(excluding: id))
          e.window.close()
          if shouldQuit {
            DispatchQueue.main.async { [weak self] in self?.requestQuitIfNoWindows() }
          }
        }
      }
      result(nil)
    case "focusWindow":
      if let id = viewId(), let e = entries[id], e.kind != .remoteAppPopup, !e.closing {
        if e.window.isMiniaturized { e.window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        e.window.makeKeyAndOrderFront(nil)
      }
      result(nil)
    case "setTitle":
      if let id = viewId(), let e = entries[id], let t = args["title"] as? String {
        setTitle(t, entry: e)
      }
      result(nil)
    case "setIcon":
      if let id = viewId(), let e = entries[id] {
        setIcon(args["png"] as? FlutterStandardTypedData, entry: e)
      }
      result(nil)
    case "setFullscreen":
      if let id = viewId(), let e = entries[id], let v = args["value"] as? Bool,
        e.kind != .remoteAppPopup
      {
        if e.kind == .remoteApp {
          setRemoteState(v ? .fullscreen : .normal, entry: e)
        } else if e.window.styleMask.contains(.fullScreen) != v {
          e.window.toggleFullScreen(nil)
        }
      }
      result(nil)
    case "setMinSize":
      if let id = viewId(), let e = entries[id] {
        let w = (args["width"] as? NSNumber)?.doubleValue ?? 0
        let h = (args["height"] as? NSNumber)?.doubleValue ?? 0
        e.window.contentMinSize = NSSize(width: w, height: h)
      }
      result(nil)
    case "setContentSize":
      if let id = viewId(), let e = entries[id] {
        let w = (args["width"] as? NSNumber)?.doubleValue ?? 0
        let h = (args["height"] as? NSNumber)?.doubleValue ?? 0
        // Resize around the top edge, so a window that grows or shrinks stays
        // where it is on the screen.
        let size = e.window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: w, height: h)).size
        var frame = e.window.frame
        frame.origin.y = frame.maxY - size.height
        frame.size = size
        e.window.setFrame(frame, display: true, animate: false)
      }
      result(nil)
    case "moveWindow":
      if let id = viewId(), let e = entries[id] {
        let x = (args["x"] as? NSNumber)?.doubleValue ?? 0
        let y = (args["y"] as? NSNumber)?.doubleValue ?? 0
        e.window.setFrameOrigin(cocoaOrigin(forTopLeft: NSPoint(x: x, y: y), height: e.window.frame.height))
      }
      result(nil)
    case "startWindowDrag":
      if let id = viewId(), let e = entries[id] {
        if let window = e.window as? RemoteAppWindow {
          let ended = { [weak self, weak e] in
            guard let self, let e, !e.closing else { return }
            self.sendRemoteGeometry(id: id, entry: e)
            self.send("windowDragEnded", ["viewId": id])
          }
          if !e.fullScreenTransition && !window.styleMask.contains(.fullScreen) {
            window.startNativeDrag(onEnded: ended)
          } else {
            ended()
          }
        } else if e.kind != .remoteAppPopup, let event = NSApp.currentEvent {
          e.window.performDrag(with: event)
        }
      }
      result(nil)
    case "zoomWindow":
      if let id = viewId(), let e = entries[id], e.kind != .remoteAppPopup {
        if e.kind == .remoteApp {
          setRemoteState(e.window.isZoomed ? .normal : .maximized, entry: e)
        } else {
          e.window.performZoom(nil)
        }
      }
      result(nil)
    case "snapshot":
      result(snapshot())
    case "showGhost":
      ghost.show(title: (args["title"] as? String) ?? "")
      result(nil)
    case "hideGhost":
      ghost.hide()
      result(nil)
    case "debugMouse":
      #if DEBUG
        if e2eEnabled {
          debugMouse(args)
          result(nil)
          return
        }
      #endif
      result(FlutterMethodNotImplemented)
    case "setAppearance":
      switch args["value"] as? String {
      case "light": NSApp.appearance = NSAppearance(named: .aqua)
      case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
      default: NSApp.appearance = nil
      }
      result(nil)
    case "quit":
      terminate()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: Window creation

  private func createWindow(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let engine = engine, multiView else {
      result(FlutterError(code: "unsupported", message: "multi-view is not available", details: nil))
      return
    }
    let kind = Kind(rawValue: (args["kind"] as? String) ?? "") ?? .session
    if kind.isRemoteApp {
      createRemoteWindow(kind: kind, engine: engine, args: args, result: result)
      return
    }
    let width = (args["width"] as? NSNumber)?.doubleValue ?? 1100
    let height = (args["height"] as? NSNumber)?.doubleValue ?? 720
    let minW = (args["minWidth"] as? NSNumber)?.doubleValue ?? 0
    let minH = (args["minHeight"] as? NSNumber)?.doubleValue ?? 0
    let title = (args["title"] as? String) ?? ""
    let alwaysOnTop = (args["alwaysOnTop"] as? Bool) ?? false
    let resizable = (args["resizable"] as? Bool) ?? true
    let minimizable = (args["minimizable"] as? Bool) ?? false
    let activate = (args["activate"] as? Bool) ?? true

    var style: NSWindow.StyleMask = [.titled, .closable]
    if kind != .aux || resizable { style.insert(.resizable) }
    if minimizable { style.insert(.miniaturizable) }

    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    let window = AppFileWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height),
      styleMask: style, backing: .buffered, defer: false)
    window.contentViewController = controller
    window.setContentSize(NSSize(width: width, height: height))
    window.title = title
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.collectionBehavior.insert(.fullScreenPrimary)
    if kind.hasTabChrome { applyTabChrome(window) }
    if kind == .aux { window.collectionBehavior.insert(.moveToActiveSpace) }
    if alwaysOnTop { window.level = .floating }
    window.contentMinSize = NSSize(width: minW, height: minH)

    if let x = (args["x"] as? NSNumber)?.doubleValue, let y = (args["y"] as? NSNumber)?.doubleValue {
      let frame = window.frame
      window.setFrameOrigin(
        clamped(origin: cocoaOrigin(forTopLeft: NSPoint(x: x, y: y), height: frame.height), size: frame.size))
    } else {
      window.center()
    }

    let id = controller.viewIdentifier
    let entry = Entry(window: window, controller: controller, kind: kind)
    entries[id] = entry
    if activate {
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    } else {
      // Shown, but whatever has the keyboard focus keeps it.
      window.orderFrontRegardless()
    }
    result(["viewId": id])
    if kind == .aux {
      // Give Dart the view ID before reporting the window's initial visibility.
      DispatchQueue.main.async { [weak self, weak entry] in
        guard let self, let entry else { return }
        entry.visibilityReady = true
        self.sendVisibility(entry.window)
      }
    }
  }

  private struct RemoteSpec {
    let size: NSSize
    let position: NSPoint?
    let radius: CGFloat
    let owner: NSWindow?
  }

  private func badArguments(_ message: String) -> FlutterError {
    FlutterError(code: "bad_arguments", message: message, details: nil)
  }

  private func pixelPoint(_ args: [String: Any], x: String, y: String) -> NSPoint? {
    guard let px = (args[x] as? NSNumber)?.doubleValue,
      let py = (args[y] as? NSNumber)?.doubleValue,
      abs(px) <= Double(Int32.max / 2), abs(py) <= Double(Int32.max / 2)
    else { return nil }
    return NSPoint(x: px.rounded(), y: py.rounded())
  }

  private func remoteSpec(_ args: [String: Any], kind: Kind) -> RemoteSpec? {
    guard let size = pixelPoint(args, x: "width", y: "height"), size.x > 0, size.y > 0,
      let radius = (args["cornerRadiusPx"] ?? 0) as? NSNumber, radius.doubleValue.isFinite,
      radius.doubleValue >= 0
    else { return nil }
    let position = pixelPoint(args, x: "x", y: "y")
    if position == nil && (args["x"] != nil || args["y"] != nil) { return nil }
    var owner: NSWindow?
    if kind == .remoteAppPopup {
      guard position != nil, let ownerId = (args["ownerViewId"] as? NSNumber)?.int64Value,
        let entry = entries[ownerId], entry.kind == .remoteApp, !entry.closing
      else { return nil }
      owner = entry.window
    } else if args["ownerViewId"] != nil {
      return nil
    }
    return RemoteSpec(size: NSSize(width: size.x, height: size.y), position: position,
                      radius: CGFloat(radius.doubleValue), owner: owner)
  }

  private func createRemoteWindow(
    kind: Kind, engine: FlutterEngine, args: [String: Any], result: FlutterResult
  ) {
    guard let spec = remoteSpec(args, kind: kind) else {
      result(badArguments("Expected pixel bounds and a top-level owner for a popup."))
      return
    }
    let screen = spec.owner?.screen ?? NSScreen.main
    let frame = remoteFrame(size: spec.size, position: spec.position,
                            fallback: .zero, scale: screen?.backingScaleFactor ?? 1)
    let window: NSWindow
    if kind == .remoteAppPopup {
      let panel = RemoteAppPopup(
        contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      panel.isFloatingPanel = false
      panel.hidesOnDeactivate = false
      panel.isExcludedFromWindowsMenu = true
      panel.collectionBehavior = [.fullScreenAuxiliary]
      window = panel
    } else {
      window = RemoteAppWindow(
        contentRect: frame, styleMask: [.borderless, .resizable, .closable, .miniaturizable],
        backing: .buffered, defer: false)
      window.isMovable = true
      window.tabbingMode = .disallowed
      window.animationBehavior = .documentWindow
      window.collectionBehavior = [.fullScreenPrimary, .fullScreenAllowsTiling]
    }

    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    window.contentViewController = controller
    window.isReleasedWhenClosed = false
    window.setFrame(frame, display: false)
    if spec.position == nil { window.center() }
    let entry = Entry(window: window, controller: controller, kind: kind)
    entry.cornerRadiusPx = spec.radius
    let id = controller.viewIdentifier
    entries[id] = entry
    window.delegate = self
    setTitle((args["title"] as? String) ?? "", entry: entry)
    setIcon(args["png"] as? FlutterStandardTypedData, entry: entry)
    applyRemoteCorners(entry)
    if let owner = spec.owner {
      owner.addChildWindow(window, ordered: .above)
      if owner.isVisible && !owner.isMiniaturized {
        window.order(.above, relativeTo: owner.windowNumber)
      }
    } else if args["activate"] as? Bool ?? true {
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    } else {
      window.orderFrontRegardless()
    }
    setRemoteFrame(entry, size: spec.size, position: spec.position)
    result(["viewId": id])
    sendRemoteGeometry(id: id, entry: entry)
    sendVisibility(window)
  }

  private func updateRemoteWindow(_ entry: Entry, args: [String: Any], result: FlutterResult) {
    guard entry.kind.isRemoteApp, args["kind"] as? String == entry.kind.rawValue,
      let spec = remoteSpec(args, kind: entry.kind)
    else {
      result(badArguments("Expected the same window role, pixel bounds and a valid owner."))
      return
    }
    let window = entry.window
    if let owner = spec.owner, window.parent !== owner {
      window.parent?.removeChildWindow(window)
      owner.addChildWindow(window, ordered: .above)
    }

    entry.cornerRadiusPx = spec.radius
    if entry.allowsRemotePlacement {
      setRemoteFrame(entry, size: spec.size, position: spec.position)
    }
    applyRemoteCorners(entry)
    setTitle((args["title"] as? String) ?? "", entry: entry)
    setIcon(args["png"] as? FlutterStandardTypedData, entry: entry)
    result(nil)
  }

  private func setTitle(_ title: String, entry: Entry) {
    entry.window.title = title
    if entry.kind == .remoteApp {
      NSApp.addWindowsItem(entry.window, title: title, filename: false)
    }
  }

  private func setIcon(_ png: FlutterStandardTypedData?, entry: Entry) {
    guard entry.kind == .remoteApp else { return }
    guard let png, !png.data.isEmpty else {
      entry.window.miniwindowImage = nil
      return
    }
    if let image = NSImage(data: png.data) { entry.window.miniwindowImage = image }
  }

  private func applyRemoteCorners(_ entry: Entry) {
    let window = entry.window
    guard let content = window.contentView else { return }
    let round = entry.kind == .remoteAppPopup ||
      (!entry.fullScreenTransition && !window.styleMask.contains(.fullScreen) && !window.isZoomed)
    let radius = min(round ? entry.cornerRadiusPx / window.backingScaleFactor : 0,
                     min(content.bounds.width, content.bounds.height) / 2)
    content.wantsLayer = true
    if let layer = content.layer, layer.cornerRadius != radius || layer.masksToBounds != (radius > 0) {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.cornerRadius = radius
      layer.masksToBounds = radius > 0
      CATransaction.commit()
      window.invalidateShadow()
    }
    if window.isOpaque == (radius > 0) {
      window.isOpaque = radius == 0
      window.backgroundColor = radius > 0 ? .clear : .windowBackgroundColor
    }
  }

  private func setRemoteState(_ state: RemoteState, entry: Entry) {
    let window = entry.window
    if entry.fullScreenTransition {
      entry.pendingState = state
      return
    }
    let fullscreen = window.styleMask.contains(.fullScreen)
    if fullscreen != (state == .fullscreen) {
      if window.isMiniaturized { window.deminiaturize(nil) }
      entry.pendingState = state == .fullscreen ? nil : state
      entry.fullScreenTransition = true
      window.toggleFullScreen(nil)
      return
    }
    switch state {
    case .minimized:
      if !window.isMiniaturized { window.miniaturize(nil) }
    case .normal, .maximized:
      if window.isMiniaturized { window.deminiaturize(nil) }
      if window.isZoomed != (state == .maximized) { window.zoom(nil) }
    case .fullscreen:
      break
    }
  }

  /// Keeps a new window's title area reachable on the screen under [origin].
  private func clamped(origin: NSPoint, size: NSSize) -> NSPoint {
    let probe = NSRect(origin: origin, size: size)
    let screen =
      NSScreen.screens.first(where: { $0.frame.intersects(probe) }) ?? NSScreen.main
    guard let visible = screen?.visibleFrame else { return origin }
    var o = origin
    o.x = min(max(o.x, visible.minX - size.width + 120), visible.maxX - 120)
    o.y = min(max(o.y, visible.minY), visible.maxY - size.height)
    return o
  }

  // MARK: Development driver

  #if DEBUG
  /// Posts a mouse event of the given kind (down, drag, up, move) at a global
  /// screen position (top-left origin) into the event queue of the window with
  /// `viewId`. Because the event enters through AppKit, the whole embedder
  /// pointer path runs, including the window that received the mouse-down
  /// keeping the drag while the pointer is over another window.
  private func debugMouse(_ args: [String: Any]) {
    guard let id = (args["viewId"] as? NSNumber)?.int64Value, let entry = entries[id] else { return }
    let x = (args["x"] as? NSNumber)?.doubleValue ?? 0
    let y = (args["y"] as? NSNumber)?.doubleValue ?? 0
    let kind = (args["type"] as? String) ?? "move"
    let screenPoint = NSPoint(x: x, y: primaryHeight - y)
    pointerOverride = kind == "release" ? nil : screenPoint
    if kind == "release" { return }
    let window = entry.window
    let local = window.convertPoint(fromScreen: screenPoint)
    let type: NSEvent.EventType
    var pressure: Float = 0
    switch kind {
    case "down": type = .leftMouseDown; pressure = 1
    case "drag": type = .leftMouseDragged; pressure = 1
    case "up": type = .leftMouseUp
    default: type = .mouseMoved
    }
    eventCounter += 1
    if let event = NSEvent.mouseEvent(
      with: type, location: local, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: eventCounter, clickCount: 1, pressure: pressure)
    {
      NSApp.postEvent(event, atStart: false)
    }
  }
  #endif

  private func currentPointer() -> NSPoint { pointerOverride ?? NSEvent.mouseLocation }

  // MARK: Coordinates

  private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

  private func topLeft(of rect: NSRect) -> NSPoint {
    NSPoint(x: rect.minX, y: primaryHeight - rect.maxY)
  }

  private func cocoaOrigin(forTopLeft p: NSPoint, height: CGFloat) -> NSPoint {
    NSPoint(x: p.x, y: primaryHeight - p.y - height)
  }

  private struct RemoteScreen {
    let points: NSRect
    let pixels: NSRect
    let scale: CGFloat
  }

  private func remoteScreens() -> [RemoteScreen] {
    let screens = NSScreen.screens
    let desktopScale = screens.map(\.backingScaleFactor).max() ?? 1
    return screens.map { screen in
      let origin = topLeft(of: screen.frame)
      let scale = screen.backingScaleFactor
      // Use a common scale for the display origins so their pixel rectangles
      // cannot overlap. Within each display the offsets are real backing pixels.
      return RemoteScreen(
        points: NSRect(origin: origin, size: screen.frame.size),
        pixels: NSRect(x: origin.x * desktopScale, y: origin.y * desktopScale,
                       width: screen.frame.width * scale, height: screen.frame.height * scale),
        scale: scale)
    }
  }

  private func remoteScreen(at point: NSPoint, in space: KeyPath<RemoteScreen, NSRect>) -> RemoteScreen? {
    let screens = remoteScreens()
    if let screen = screens.first(where: { $0[keyPath: space].contains(point) }) {
      return screen
    }
    func distance(_ rect: NSRect) -> CGFloat {
      let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
      let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
      return dx * dx + dy * dy
    }
    return screens.min { distance($0[keyPath: space]) < distance($1[keyPath: space]) }
  }

  private func remoteScreenPosition(_ point: NSPoint) -> NSPoint {
    guard let screen = remoteScreen(at: point, in: \.points) else { return point }
    return NSPoint(
      x: (screen.pixels.minX + (point.x - screen.points.minX) * screen.scale).rounded(),
      y: (screen.pixels.minY + (point.y - screen.points.minY) * screen.scale).rounded())
  }

  private func remoteFrame(
    size: NSSize, position: NSPoint?, fallback: NSPoint, scale: CGFloat
  ) -> NSRect {
    var origin = position ?? fallback
    var ratio = scale
    if let position, let screen = remoteScreen(at: position, in: \.pixels) {
      ratio = screen.scale
      origin = NSPoint(x: screen.points.minX + (position.x - screen.pixels.minX) / ratio,
                       y: screen.points.minY + (position.y - screen.pixels.minY) / ratio)
    }
    let frameSize = NSSize(width: size.width / ratio, height: size.height / ratio)
    return NSRect(origin: cocoaOrigin(forTopLeft: origin, height: frameSize.height), size: frameSize)
  }

  private func setRemoteFrame(_ entry: Entry, size: NSSize, position: NSPoint?) {
    let window = entry.window
    let frame = remoteFrame(size: size, position: position, fallback: topLeft(of: window.frame),
                            scale: window.backingScaleFactor)
    if window.frame != frame { window.setFrame(frame, display: true) }
    // A window that straddles two displays can use the backing scale of the
    // display holding most of its frame, even when its top-left is elsewhere.
    let scale = window.backingScaleFactor
    if frame.width * scale != size.width || frame.height * scale != size.height {
      let corrected = remoteFrame(size: size, position: nil, fallback: topLeft(of: window.frame),
                                  scale: scale)
      window.setFrame(corrected, display: true)
    }
  }

  private func trafficLightInset() -> CGFloat {
    guard let window = entries[mainViewId]?.window,
      let zoom = window.standardWindowButton(.zoomButton)
    else { return 80 }
    layoutTrafficLights(window)
    // Right edge of the last button in window coordinates plus breathing room.
    let frame = zoom.convert(zoom.bounds, to: nil)
    return frame.maxX + 14
  }

  private func snapshot() -> [String: Any] {
    let mouse = currentPointer()
    var windows: [[String: Any]] = []
    var front = 0
    for w in NSApp.orderedWindows where w.isVisible && !w.isMiniaturized {
      guard let (id, entry) = entries.first(where: { $0.value.window === w }) else { continue }
      let content = w.contentView?.frame ?? .zero
      let screenRect = w.convertToScreen(content)
      let tl = topLeft(of: screenRect)
      let frameTL = topLeft(of: w.frame)
      windows.append([
        "viewId": id,
        "kind": entry.kind.rawValue,
        "x": tl.x, "y": tl.y,
        "width": screenRect.width, "height": screenRect.height,
        "frameX": frameTL.x, "frameY": frameTL.y,
        "frameWidth": w.frame.width, "frameHeight": w.frame.height,
        "scale": 1.0,
        "focused": w.isKeyWindow,
        "frontIndex": front,
        "fullscreen": w.styleMask.contains(.fullScreen),
      ])
      front += 1
    }
    return [
      "pointer": ["x": mouse.x, "y": primaryHeight - mouse.y],
      "windows": windows,
    ]
  }

  // MARK: Events to Dart

  private func entry(for window: NSWindow) -> (Int64, Entry)? {
    entries.first(where: { $0.value.window === window }).map { ($0.key, $0.value) }
  }

  private func send(_ method: String, _ args: [String: Any]) {
    channel?.invokeMethod(method, arguments: args)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if let (id, entry) = entry(for: sender) {
      if entry.kind == .main && DesktopShell.shared.keepInTray {
        sender.orderOut(nil)
        sendVisibility(sender)
      } else {
        send("windowCloseRequested", ["viewId": id, "remoteApp": entry.kind.isRemoteApp])
      }
    }
    return false
  }

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, let (id, entry) = entry(for: window) else {
      return
    }
    pointerLock?.windowLostFocus(window)
    entry.closing = true
    (window as? AppFileWindow)?.configureFiles(accept: false, report: nil)
    DesktopShell.shared.forgetBadge(for: id)
    entry.geometryTimer?.invalidate()
    (window as? RemoteAppWindow)?.finishNativeDrag()
    if entry.kind == .remoteApp {
      for child in window.childWindows ?? [] { child.close() }
      NSApp.removeWindowsItem(window)
    } else if entry.kind == .remoteAppPopup {
      if let owner = window.parent {
        owner.removeChildWindow(window)
        sendVisibility(owner)
      }
    }
    send("windowClosed", ["viewId": id, "remoteApp": entry.kind.isRemoteApp])
    // Release the controller after the close finished so the engine can drop the view.
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.entries.removeValue(forKey: id)
      window.contentViewController = nil
    }
  }

  static func shouldQuitAfterClosingWindow(
    userInitiated: Bool, keepInTray: Bool, hasOtherOpenWindow: @autoclosure () -> Bool
  ) -> Bool {
    userInitiated && !keepInTray && !hasOtherOpenWindow()
  }

  private func hasOpenWindow(excluding viewId: Int64? = nil) -> Bool {
    entries.contains { id, entry in
      id != viewId && entry.kind != .remoteAppPopup && !entry.closing &&
        (entry.window.isVisible || entry.window.isMiniaturized)
    }
  }

  private func requestQuitIfNoWindows() {
    if !DesktopShell.shared.keepInTray, entries[mainViewId] != nil, !hasOpenWindow() {
      send("quitRequested", [:])
    }
  }

  func windowDidUpdate(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (_, e) = entry(for: w), e.kind.hasTabChrome {
      layoutTrafficLights(w)
    }
  }

  func windowDidResize(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, e) = entry(for: w) {
      pointerLock?.windowMoved(w)
      if e.kind.hasTabChrome { layoutTrafficLights(w) }
      if e.kind.isRemoteApp {
        sendRemoteState(id: id, entry: e)
        applyRemoteCorners(e)
        queueRemoteGeometry(id: id, entry: e)
      }
    }
  }

  func windowDidMove(_ notification: Notification) {
    guard let w = notification.object as? NSWindow else { return }
    pointerLock?.windowMoved(w)
    if let (id, e) = entry(for: w), e.kind.isRemoteApp {
      queueRemoteGeometry(id: id, entry: e)
    }
  }

  func windowDidChangeScreen(_ notification: Notification) {
    windowDidMove(notification)
  }

  func windowDidChangeBackingProperties(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, e) = entry(for: w), e.kind.isRemoteApp {
      applyRemoteCorners(e)
      queueRemoteGeometry(id: id, entry: e)
    }
  }

  func windowDidMiniaturize(_ notification: Notification) {
    guard let w = notification.object as? NSWindow else { return }
    pointerLock?.windowLostFocus(w)
    if let (id, e) = entry(for: w), e.kind.isRemoteApp {
      sendRemoteState(id: id, entry: e)
    }
    sendVisibility(w)
  }

  func windowDidDeminiaturize(_ notification: Notification) {
    windowDidResize(notification)
    windowDidChangeOcclusionState(notification)
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    if let window = notification.object as? NSWindow { sendVisibility(window) }
  }

  private func sendVisibility(_ window: NSWindow) {
    let root = window.parent ?? window
    guard let (id, entry) = entry(for: root), !entry.closing, entry.visibilityReady,
      entry.kind == .remoteApp || entry.kind == .aux || entry.kind.hasTabChrome else {
      return
    }
    let children = entry.kind == .remoteApp ? (root.childWindows ?? []) : []
    let visible = !root.isMiniaturized && (entry.kind.hasTabChrome
      ? root.isVisible && !NSApp.isHidden
      : ([root] + children).contains {
        $0.isVisible && $0.occlusionState.contains(.visible)
      })
    guard entry.reportedVisibility != visible else { return }
    entry.reportedVisibility = visible
    send("windowVisibilityChanged", ["viewId": id, "visible": visible])
  }

  private func queueRemoteGeometry(id: Int64, entry: Entry) {
    guard !entry.closing, entry.geometryTimer == nil else { return }
    let timer = Timer(timeInterval: 0.016, repeats: false) { [weak self, weak entry] _ in
      guard let self, let entry else { return }
      entry.geometryTimer = nil
      self.sendRemoteGeometry(id: id, entry: entry)
    }
    entry.geometryTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private func sendRemoteGeometry(id: Int64, entry: Entry) {
    let window = entry.window
    guard !window.isMiniaturized, let view = window.contentView else { return }
    let screen = window.convertToScreen(view.convert(view.bounds, to: nil))
    let position = remoteScreenPosition(topLeft(of: screen))
    let backingSize = view.convertToBacking(view.bounds).size
    let size = NSSize(width: backingSize.width.rounded(), height: backingSize.height.rounded())
    guard size.width > 0, size.height > 0 else { return }
    let scale = window.backingScaleFactor
    let previous = entry.lastGeometry
    var args: [String: Any] = ["viewId": id]
    if previous?.origin != position {
      args["x"] = position.x
      args["y"] = position.y
    }
    if previous?.size != size || previous?.scale != scale {
      args["width"] = size.width
      args["height"] = size.height
      args["scale"] = scale
    }
    entry.lastGeometry = Geometry(origin: position, size: size, scale: scale)
    if args.count > 1 { send("windowGeometryChanged", args) }
  }

  private func sendRemoteState(id: Int64, entry: Entry) {
    guard !entry.fullScreenTransition, !entry.closing else { return }
    let window = entry.window
    let state: RemoteState
    if window.isMiniaturized { state = .minimized }
    else if window.styleMask.contains(.fullScreen) { state = .fullscreen }
    else if window.isZoomed { state = .maximized }
    else { state = .normal }
    if state != entry.state {
      entry.state = state
      send("windowStateChanged", ["viewId": id, "state": state.rawValue])
    }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, e) = entry(for: w) {
      if e.kind.hasTabChrome { layoutTrafficLights(w) }
      send("windowFocusChanged", ["viewId": id, "focused": true, "remoteApp": e.kind.isRemoteApp])
    }
  }

  func windowDidResignKey(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, e) = entry(for: w) {
      pointerLock?.windowLostFocus(w)
      send("windowFocusChanged", ["viewId": id, "focused": false, "remoteApp": e.kind.isRemoteApp])
    }
  }

  func window(
    _ window: NSWindow,
    willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions
  ) -> NSApplication.PresentationOptions {
    proposedOptions.subtracting([.hideDock, .hideMenuBar]).union([.autoHideDock, .autoHideMenuBar])
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, e) = entry(for: w) {
      send("fullscreenChanged", ["viewId": id, "value": true])
      finishRemoteFullScreen(id: id, entry: e)
    }
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, e) = entry(for: w) {
      if e.kind.hasTabChrome { layoutTrafficLights(w) }
      send("fullscreenChanged", ["viewId": id, "value": false])
      finishRemoteFullScreen(id: id, entry: e)
    }
  }

  func windowWillEnterFullScreen(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (_, e) = entry(for: w), e.kind.isRemoteApp {
      e.fullScreenTransition = true
    }
  }

  func windowWillExitFullScreen(_ notification: Notification) {
    windowWillEnterFullScreen(notification)
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    if let (id, entry) = entry(for: window) {
      entry.pendingState = nil
      finishRemoteFullScreen(id: id, entry: entry)
    }
  }

  func windowDidFailToExitFullScreen(_ window: NSWindow) {
    windowDidFailToEnterFullScreen(window)
  }

  private func finishRemoteFullScreen(id: Int64, entry: Entry) {
    guard entry.kind.isRemoteApp, !entry.closing else { return }
    entry.fullScreenTransition = false
    let pending = entry.pendingState
    entry.pendingState = nil
    sendRemoteState(id: id, entry: entry)
    applyRemoteCorners(entry)
    queueRemoteGeometry(id: id, entry: entry)
    if let pending { setRemoteState(pending, entry: entry) }
  }

  // MARK: Quit

  private func terminate() {
    forceQuit = true
    NSApp.terminate(nil)
  }

  /// Called from the application delegate. Returns whether termination may go ahead.
  func shouldTerminate() -> NSApplication.TerminateReply {
    if forceQuit || channel == nil {
      pointerLock?.release(notify: false)
      return .terminateNow
    }
    send("quitRequested", [:])
    return .terminateCancel
  }
}

private final class RemoteAppWindow: AppFileWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  private var dragReleaseTimer: Timer?
  private var dragEnded: (() -> Void)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown || event.type == .leftMouseUp {
      finishNativeDrag()
    }
    super.sendEvent(event)
  }

  func startNativeDrag(onEnded: @escaping () -> Void) {
    // AppKit needs the original mouse-down even when Flutter asks after an
    // asynchronous hit test or after mouse movement has already begun.
    guard let event = takeLeftPress() else {
      onEnded()
      return
    }
    dragEnded = onEnded
    // The window server may consume mouse-up. Balance the press in Flutter now
    // so the next click can start a fresh Flutter pointer sequence.
    balanceFlutterPress(event)
    performDrag(with: event)
    guard dragEnded != nil else { return }
    let timer = Timer(timeInterval: 0.016, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      if NSEvent.pressedMouseButtons & 1 == 0 { self.finishNativeDrag() }
    }
    dragReleaseTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func finishNativeDrag() {
    dragReleaseTimer?.invalidate()
    dragReleaseTimer = nil
    let ended = dragEnded
    dragEnded = nil
    ended?()
  }

  override func performClose(_ sender: Any?) {
    if delegate?.windowShouldClose?(self) != false { close() }
  }

  override func performMiniaturize(_ sender: Any?) {
    miniaturize(sender)
  }
}

private final class RemoteAppPopup: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// Small borderless label that follows the mouse while a tab is dragged
/// outside every window.
final class GhostPanel {
  /// Where the pointer is; replaceable so a test driver can steer the label.
  var pointer: () -> NSPoint = { NSEvent.mouseLocation }
  private var panel: NSPanel?
  private var timer: Timer?
  private let label = NSTextField(labelWithString: "")

  func show(title: String) {
    if panel == nil {
      let p = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 34),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      p.isOpaque = false
      p.backgroundColor = .clear
      p.hasShadow = true
      p.level = .floating
      p.ignoresMouseEvents = true
      p.collectionBehavior = [.canJoinAllSpaces, .transient]
      let box = NSVisualEffectView(frame: p.contentView!.bounds)
      box.autoresizingMask = [.width, .height]
      box.material = .menu
      box.state = .active
      box.wantsLayer = true
      box.layer?.cornerRadius = 10
      box.layer?.masksToBounds = true
      label.font = .systemFont(ofSize: 13, weight: .medium)
      label.lineBreakMode = .byTruncatingTail
      label.frame = NSRect(x: 12, y: 8, width: 176, height: 18)
      label.autoresizingMask = [.width]
      box.addSubview(label)
      p.contentView = box
      panel = p
    }
    label.stringValue = title
    follow()
    panel?.orderFrontRegardless()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      self?.follow()
    }
    RunLoop.main.add(timer!, forMode: .common)
  }

  func hide() {
    timer?.invalidate()
    timer = nil
    panel?.orderOut(nil)
  }

  private func follow() {
    guard let p = panel else { return }
    let m = pointer()
    p.setFrameOrigin(NSPoint(x: m.x + 12, y: m.y - p.frame.height - 8))
  }
}
