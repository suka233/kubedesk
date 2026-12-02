import Cocoa
import FlutterMacOS

/// Creates and tracks the application's windows. All windows share one Flutter
/// engine; each window hosts one additional Flutter view. The Dart side talks
/// to this class through the `kubedesk/windows` method channel.
///
/// Coordinates sent to Dart are "screen points" with the origin at the top-left
/// of the primary screen (y grows downwards). On macOS one point equals one
/// Flutter logical pixel, so the per-window scale is always 1.
final class WindowManager: NSObject, NSWindowDelegate {
  static let shared = WindowManager()

  private struct Entry {
    let window: NSWindow
    let controller: FlutterViewController
    let kind: String
  }

  private var engine: FlutterEngine?
  private var channel: FlutterMethodChannel?
  private var guestLinkChannel: FlutterMethodChannel?
  private var guestLinks: [String] = []
  private var maintenance: DesktopMaintenancePlugin?
  private var entries: [Int64: Entry] = [:]
  private var mainViewId: Int64 = 0
  private var forceQuit = false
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
    self.maintenance = DesktopMaintenancePlugin(messenger: engine.binaryMessenger)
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
    if let window = entries[mainViewId]?.window {
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
    }
  }

  func attachMain(window: NSWindow, controller: FlutterViewController) {
    mainViewId = controller.viewIdentifier
    entries[mainViewId] = Entry(window: window, controller: controller, kind: "main")
    window.delegate = self
    window.collectionBehavior.insert(.fullScreenPrimary)
    ghost.pointer = { [weak self] in self?.currentPointer() ?? NSEvent.mouseLocation }
    applyTabChrome(window)
    window.setContentSize(NSSize(width: 1100, height: 720))
    window.contentMinSize = NSSize(width: 940, height: 620)
    window.center()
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
    case "createWindow":
      createWindow(args, result: result)
    case "closeWindow":
      if let id = viewId(), let e = entries[id] { e.window.close() }
      result(nil)
    case "focusWindow":
      if let id = viewId(), let e = entries[id] {
        if e.window.isMiniaturized { e.window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        e.window.makeKeyAndOrderFront(nil)
      }
      result(nil)
    case "setTitle":
      if let id = viewId(), let e = entries[id], let t = args["title"] as? String {
        e.window.title = t
      }
      result(nil)
    case "setFullscreen":
      if let id = viewId(), let e = entries[id], let v = args["value"] as? Bool {
        let isFull = e.window.styleMask.contains(.fullScreen)
        if isFull != v { e.window.toggleFullScreen(nil) }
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
      if let id = viewId(), let e = entries[id], let ev = NSApp.currentEvent {
        e.window.performDrag(with: ev)
      }
      result(nil)
    case "zoomWindow":
      if let id = viewId(), let e = entries[id] { e.window.performZoom(nil) }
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
      forceQuit = true
      NSApp.terminate(nil)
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
    let kind = (args["kind"] as? String) ?? "session"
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
    if kind != "aux" || resizable { style.insert(.resizable) }
    if minimizable { style.insert(.miniaturizable) }

    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height),
      styleMask: style, backing: .buffered, defer: false)
    window.contentViewController = controller
    window.setContentSize(NSSize(width: width, height: height))
    window.title = title
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.collectionBehavior.insert(.fullScreenPrimary)
    if kind != "aux" { applyTabChrome(window) }
    if kind == "aux" { window.collectionBehavior.insert(.moveToActiveSpace) }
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
    entries[id] = Entry(window: window, controller: controller, kind: kind)
    if activate {
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    } else {
      // Shown, but whatever has the keyboard focus keeps it.
      window.orderFrontRegardless()
    }
    result(["viewId": id])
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
        "kind": entry.kind,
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
    if let (id, _) = entry(for: sender) {
      send("windowCloseRequested", ["viewId": id])
    }
    return false
  }

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, let (id, _) = entry(for: window) else {
      return
    }
    send("windowClosed", ["viewId": id])
    // Release the controller after the close finished so the engine can drop the view.
    DispatchQueue.main.async { [weak self] in
      self?.entries.removeValue(forKey: id)
      window.contentViewController = nil
    }
  }

  func windowDidUpdate(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (_, e) = entry(for: w), e.kind != "aux" {
      layoutTrafficLights(w)
    }
  }

  func windowDidResize(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (_, e) = entry(for: w), e.kind != "aux" {
      layoutTrafficLights(w)
    }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, e) = entry(for: w) {
      if e.kind != "aux" { layoutTrafficLights(w) }
      send("windowFocusChanged", ["viewId": id, "focused": true])
    }
  }

  func windowDidResignKey(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, _) = entry(for: w) {
      send("windowFocusChanged", ["viewId": id, "focused": false])
    }
  }

  func window(
    _ window: NSWindow,
    willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions
  ) -> NSApplication.PresentationOptions {
    proposedOptions.subtracting([.hideDock, .hideMenuBar]).union([.autoHideDock, .autoHideMenuBar])
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, _) = entry(for: w) {
      send("fullscreenChanged", ["viewId": id, "value": true])
    }
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    if let w = notification.object as? NSWindow, let (id, e) = entry(for: w) {
      if e.kind != "aux" { layoutTrafficLights(w) }
      send("fullscreenChanged", ["viewId": id, "value": false])
    }
  }

  // MARK: Quit

  /// Called from the application delegate. Returns whether termination may go ahead.
  func shouldTerminate() -> NSApplication.TerminateReply {
    if forceQuit || channel == nil { return .terminateNow }
    send("quitRequested", [:])
    return .terminateCancel
  }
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
