import Cocoa
import CoreGraphics
import Darwin
import FlutterMacOS

/// One foreground Flutter view can own the mouse at a time.
final class DesktopPointerLock {
  private typealias SendRelative = @convention(c) (UInt64, Int32, Int32) -> Int32

  private struct Capture {
    let request: Int64
    let handle: UInt64
    let window: NSWindow
    let view: NSView
    let originalPosition: CGPoint
    let coalescing: Bool
    let library: UnsafeMutableRawPointer
    let send: SendRelative
    var bounds: CGRect
  }

  private let channel: FlutterMethodChannel
  private var capture: Capture?
  private var monitor: Any?
  private var resignObserver: NSObjectProtocol?

  init(messenger: FlutterBinaryMessenger, findView: @escaping (Int64) -> NSView?) {
    channel = FlutterMethodChannel(name: "kubedesk/pointer-lock", binaryMessenger: messenger)
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willResignActiveNotification, object: NSApp, queue: nil
    ) { [weak self] _ in self?.release(notify: true) }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, let args = call.arguments as? [String: Any],
        let request = (args["requestId"] as? NSNumber)?.int64Value
      else { result(false); return }
      switch call.method {
      case "lock":
        guard request > 0, let handle = (args["inputHandle"] as? NSNumber)?.int64Value,
          handle > 0, let id = (args["viewId"] as? NSNumber)?.int64Value,
          let view = findView(id), let bounds = Self.readBounds(args)
        else { result(false); return }
        result(self.lock(view: view, bounds: bounds, request: request, handle: UInt64(handle)))
      case "unlock":
        if self.capture?.request == request { self.release(notify: false) }
        result(true)
      case "update":
        guard self.capture?.request == request, let bounds = Self.readBounds(args)
        else { result(false); return }
        self.capture?.bounds = bounds
        self.updateAnchor()
        result(self.capture != nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  deinit {
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    release(notify: false)
  }

  private static func readBounds(_ args: [String: Any]) -> CGRect? {
    guard let left = args["left"] as? Double, let top = args["top"] as? Double,
      let right = args["right"] as? Double, let bottom = args["bottom"] as? Double,
      left.isFinite, top.isFinite, right.isFinite, bottom.isFinite,
      left < right, top < bottom
    else { return nil }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }

  private static func anchor(in view: NSView, bounds: CGRect) -> CGPoint? {
    guard let window = view.window, let primary = NSScreen.screens.first else { return nil }
    let visible = bounds.intersection(CGRect(origin: .zero, size: view.bounds.size))
    guard !visible.isEmpty else { return nil }
    let point = CGPoint(
      x: view.bounds.minX + visible.midX,
      y: view.isFlipped ? view.bounds.minY + visible.midY : view.bounds.maxY - visible.midY)
    let screen = window.convertPoint(toScreen: view.convert(point, to: nil))
    return CGPoint(x: screen.x, y: primary.frame.maxY - screen.y)
  }

  private func lock(view: NSView, bounds: CGRect, request: Int64, handle: UInt64) -> Bool {
    guard NSApp.isActive, let window = view.window, window.isKeyWindow,
      let anchor = Self.anchor(in: view, bounds: bounds),
      let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("libkd_flutter.dylib"),
      let library = dlopen(url.path, RTLD_NOW | RTLD_LOCAL)
    else { return false }
    release(notify: true)
    guard let symbol = dlsym(library, "kd_flutter_send_relative_mouse"),
      let original = CGEvent(source: nil)?.location,
      CGAssociateMouseAndMouseCursorPosition(0) == .success
    else { dlclose(library); return false }

    guard CGDisplayHideCursor(CGMainDisplayID()) == .success else {
      CGAssociateMouseAndMouseCursorPosition(1)
      dlclose(library)
      return false
    }
    capture = Capture(
      request: request, handle: handle, window: window, view: view,
      originalPosition: original, coalescing: NSEvent.isMouseCoalescingEnabled,
      library: library, send: unsafeBitCast(symbol, to: SendRelative.self), bounds: bounds)
    // Anchor the legacy click and wheel events inside the Flutter picture.
    guard CGWarpMouseCursorPosition(anchor) == .success else {
      release(notify: false)
      return false
    }
    NSEvent.isMouseCoalescingEnabled = false
    monitor = NSEvent.addLocalMonitorForEvents(matching: [
      .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
    ]) { [weak self] event in
      self?.sendMovement(event)
      return event
    }
    if monitor == nil {
      release(notify: false)
      return false
    }
    return true
  }

  private func sendMovement(_ event: NSEvent) {
    guard let capture, event.window === capture.window, let mouse = event.cgEvent else { return }
    guard NSApp.isActive, capture.window.isKeyWindow else { release(notify: true); return }
    let dx = Int32(clamping: mouse.getIntegerValueField(.mouseEventDeltaX))
    let dy = Int32(clamping: mouse.getIntegerValueField(.mouseEventDeltaY))
    if dx == 0 && dy == 0 { return }
    let status = capture.send(capture.handle, dx, dy)
    // A full queue drops this delta. A stopped session must give the mouse back.
    if status != 0 && status != 4 { release(notify: true) }
  }

  func windowMoved(_ window: NSWindow) {
    if capture?.window === window { updateAnchor() }
  }

  private func updateAnchor() {
    guard let capture else { return }
    guard let anchor = Self.anchor(in: capture.view, bounds: capture.bounds),
      CGWarpMouseCursorPosition(anchor) == .success
    else { release(notify: true); return }
  }

  func windowLostFocus(_ window: NSWindow) {
    if capture?.window === window { release(notify: true) }
  }

  func release(notify: Bool) {
    guard let capture else { return }
    self.capture = nil
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    NSEvent.isMouseCoalescingEnabled = capture.coalescing
    CGAssociateMouseAndMouseCursorPosition(1)
    CGWarpMouseCursorPosition(capture.originalPosition)
    CGDisplayShowCursor(CGMainDisplayID())
    dlclose(capture.library)
    if notify { channel.invokeMethod("unlocked", arguments: capture.request) }
  }
}
