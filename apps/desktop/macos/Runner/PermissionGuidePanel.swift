import Cocoa
import FlutterMacOS

/// Finds the visible Settings window using window server metadata.
enum PermissionSettingsWindow {
  static func bounds() -> NSRect? {
    guard let settings = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
      .first(where: { !$0.isTerminated && !$0.isHidden }),
      let primary = NSScreen.screens.first,
      let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] else { return nil }
    let frames = windows.compactMap { window -> NSRect? in
      guard window[kCGWindowOwnerPID as String] as? pid_t == settings.processIdentifier,
            window[kCGWindowLayer as String] as? Int == 0,
            let raw = window[kCGWindowBounds as String] as? [String: Any],
            let frame = CGRect(dictionaryRepresentation: raw as CFDictionary),
            frame.width >= 360, frame.height >= 360 else { return nil }
      return NSRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }
    return frames.max { $0.area < $1.area }
  }
}

private extension CGRect {
  var area: CGFloat { isNull ? 0 : width * height }
}

/// Hosts a Flutter view on the desktop engine, with a native file drag source over it.
final class PermissionGuidePanel: NSPanel {
  /// Keep both in step with `PermissionGuidePanel.size` and `.cornerRadius` in the Dart widget.
  static let size = NSSize(width: 304, height: 224)
  static let cornerRadius: CGFloat = 14

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  let viewId: Int64
  private let dragView: PermissionGuideDragView

  init(engine: FlutterEngine, bundle: URL, onDrop: @escaping (NSPoint) -> Void) {
    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    viewId = controller.viewIdentifier
    dragView = PermissionGuideDragView(bundle: bundle, onDrop: onDrop)
    super.init(contentRect: NSRect(origin: .zero, size: Self.size),
               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isFloatingPanel = true
    level = .floating
    hidesOnDeactivate = false
    isExcludedFromWindowsMenu = true
    isMovable = false
    isRestorable = false
    // The corners are cut out of the Flutter view, so the window behind it has to be see-through.
    // The shadow then follows the rounded shape.
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
    contentViewController = controller
    setContentSize(Self.size)
    controller.view.wantsLayer = true
    if let layer = controller.view.layer {
      layer.cornerRadius = Self.cornerRadius
      layer.cornerCurve = .continuous
      layer.masksToBounds = true
    }
    controller.view.addSubview(dragView, positioned: .above, relativeTo: nil)
  }

  /// Moves and shows the app icon that can be dragged, or hides it. [label] and [help] are what a
  /// screen reader says about it, in the language of the app.
  func setDragRect(_ rect: NSRect?, label: String? = nil, help: String? = nil) {
    if let rect, let host = dragView.superview {
      let y = host.isFlipped ? rect.minY : host.bounds.height - rect.maxY
      dragView.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: rect.height)
    }
    dragView.spokenLabel = label
    dragView.spokenHelp = help
    dragView.isHidden = rect == nil
    NSAccessibility.post(element: dragView, notification: .layoutChanged)
  }

  func follow(_ anchor: NSRect?) {
    guard let anchor,
          let display = NSScreen.screens.max(by: {
            $0.frame.intersection(anchor).area < $1.frame.intersection(anchor).area
          }) else {
      if isVisible { orderOut(nil) }
      return
    }
    let available = display.visibleFrame
    let gap: CGFloat = 8
    let size = frame.size
    let x = min(max(available.minX, anchor.minX), available.maxX - size.width)
    let y = min(max(available.minY, anchor.maxY - size.height), available.maxY - size.height)
    let origin: NSPoint
    if anchor.maxX + gap + size.width <= available.maxX {
      origin = NSPoint(x: anchor.maxX + gap, y: y)
    } else if anchor.minX - gap - size.width >= available.minX {
      origin = NSPoint(x: anchor.minX - gap - size.width, y: y)
    } else if anchor.minY - gap - size.height >= available.minY {
      origin = NSPoint(x: x, y: anchor.minY - gap - size.height)
    } else if anchor.maxY + gap + size.height <= available.maxY {
      origin = NSPoint(x: x, y: anchor.maxY + gap)
    } else {
      // Keep the list on the right reachable even on a small display.
      origin = NSPoint(x: available.minX, y: y)
    }
    if frame.origin != origin { setFrameOrigin(origin) }
    if !isVisible {
      orderFrontRegardless()
      // The first frames of the Flutter view arrive after the window is shown.
      for delay in [0.1, 0.4] {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.invalidateShadow() }
      }
    }
  }
}

private final class PermissionGuideDragView: NSView, NSDraggingSource {
  private let bundle: URL
  private let icon: NSImage
  private let onDrop: (NSPoint) -> Void
  private var pressLocation: NSPoint?

  /// What a screen reader says about the icon, as the Flutter side words it.
  var spokenLabel: String?
  var spokenHelp: String?

  init(bundle: URL, onDrop: @escaping (NSPoint) -> Void) {
    self.bundle = bundle
    icon = NSWorkspace.shared.icon(forFile: bundle.path)
    self.onDrop = onDrop
    super.init(frame: .zero)
    isHidden = true
  }

  required init?(coder: NSCoder) { nil }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    pressLocation = event.locationInWindow
    NSCursor.closedHand.set()
  }

  override func mouseUp(with event: NSEvent) {
    pressLocation = nil
    restoreCursor()
  }

  // The panel never becomes the key window and the app is usually not active, so a cursor rect
  // would not be honoured; a tracking area that is always active is.
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect],
                                   owner: self, userInfo: nil))
  }

  override func cursorUpdate(with event: NSEvent) { NSCursor.openHand.set() }

  /// The hand while the pointer is over the icon, the arrow once the drag ended elsewhere.
  private func restoreCursor() {
    guard let window else { return }
    let inside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    (inside ? NSCursor.openHand : NSCursor.arrow).set()
  }

  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .image }
  override func accessibilityLabel() -> String? {
    spokenLabel ?? bundle.deletingPathExtension().lastPathComponent
  }
  override func accessibilityHelp() -> String? { spokenHelp }

  private var iconRect: NSRect {
    let size = min(bounds.width, bounds.height)
    return NSRect(x: bounds.midX - size / 2, y: bounds.midY - size / 2, width: size, height: size)
  }

  override func draw(_ dirtyRect: NSRect) {
    icon.draw(in: iconRect)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let pressLocation,
          hypot(event.locationInWindow.x - pressLocation.x, event.locationInWindow.y - pressLocation.y) >= 3 else { return }
    self.pressLocation = nil
    let item = NSDraggingItem(pasteboardWriter: bundle as NSURL)
    item.setDraggingFrame(iconRect, contents: icon)
    beginDraggingSession(with: [item], event: event, source: self)
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .link] : []
  }

  func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    restoreCursor()
    if !operation.isEmpty { onDrop(screenPoint) }
  }
}
