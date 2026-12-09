import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

/// A Flutter window that can temporarily act as an AppKit file drag destination.
class AppFileWindow: NSWindow, NSDraggingDestination {
  private var downEvent: NSEvent?
  private var paths: [String] = []
  private var acceptsFiles = false
  private var report: ((String, [String: Any]) -> Void)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown { downEvent = event }
    if event.type == .leftMouseUp { downEvent = nil }
    super.sendEvent(event)
  }

  func takeLeftPress() -> NSEvent? {
    guard isKeyWindow, NSEvent.pressedMouseButtons & 1 != 0, let event = downEvent else {
      return nil
    }
    downEvent = nil
    return event
  }

  var pressedOutside: Bool {
    isKeyWindow && downEvent != nil && NSEvent.pressedMouseButtons & 1 != 0
      && !frame.contains(NSEvent.mouseLocation)
  }

  func balanceFlutterPress(_ event: NSEvent) {
    if let release = NSEvent.mouseEvent(
      with: .leftMouseUp, location: mouseLocationOutsideOfEventStream,
      modifierFlags: event.modifierFlags, timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: windowNumber, context: nil, eventNumber: event.eventNumber,
      clickCount: event.clickCount, pressure: 0)
    {
      contentViewController?.mouseUp(with: release)
    }
  }

  func configureFiles(accept: Bool, report: ((String, [String: Any]) -> Void)?) {
    let registered = self.report != nil
    acceptsFiles = accept
    self.report = report
    if !registered && report != nil { registerForDraggedTypes([.fileURL]) }
    if registered && report == nil {
      unregisterDraggedTypes()
      paths = []
    }
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options)
      as? [URL] ?? []
    paths = urls.filter { $0.isFileURL && (($0.host?.isEmpty ?? true) || $0.host == "localhost") }
      .compactMap { ($0 as NSURL).filePathURL?.path }
    return draggingUpdated(sender)
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard !paths.isEmpty, let report else { return [] }
    let accept = acceptsFiles && sender.draggingSourceOperationMask.contains(.copy)
    if let view = contentView {
      let local = view.convert(sender.draggingLocation, from: nil)
      let y = view.isFlipped ? local.y : view.bounds.height - local.y
      report("hover", ["x": local.x, "y": y, "count": paths.count, "accept": accept])
    }
    return accept ? .copy : []
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    paths = []
    report?("leave", [:])
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let report, let view = contentView, acceptsFiles, !paths.isEmpty,
      sender.draggingSourceOperationMask.contains(.copy)
    else {
      draggingExited(sender)
      return false
    }
    let files = paths
    let local = view.convert(sender.draggingLocation, from: nil)
    let y = view.isFlipped ? local.y : view.bounds.height - local.y
    draggingExited(sender)
    report("drop", ["paths": files, "x": local.x, "y": y])
    return true
  }
}

final class DesktopAppFiles {
  private let channel: FlutterMethodChannel
  private var drags: [Int64: AppFilePromises] = [:]

  init(messenger: FlutterBinaryMessenger, window: @escaping (Int64) -> AppFileWindow?) {
    channel = FlutterMethodChannel(name: "kubedesk/app-view-files", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, let args = call.arguments as? [String: Any],
        let viewId = (args["viewId"] as? NSNumber)?.int64Value, let window = window(viewId)
      else { result(false); return }
      switch call.method {
      case "configure":
        let registered = args["registered"] as? Bool == true
        window.configureFiles(accept: args["accept"] as? Bool == true, report: registered ? {
          [weak self] method, payload in
          var event = payload
          event["viewId"] = viewId
          self?.channel.invokeMethod(method, arguments: event)
        } : nil)
        result(true)
      case "pressedOutside":
        result(window.pressedOutside)
      case "startDrag":
        self.start(window: window, viewId: viewId, args: args, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func start(
    window: AppFileWindow, viewId: Int64, args: [String: Any], result: @escaping FlutterResult
  ) {
    guard drags[viewId] == nil, window.pressedOutside, let view = window.contentView,
      let entries = args["files"] as? [[String: Any]],
      let id = (args["id"] as? NSNumber)?.int64Value,
      let event = window.takeLeftPress()
    else { result(false); return }
    let files = entries.compactMap { values -> AppFilePromises.File? in
      guard let name = values["name"] as? String else { return nil }
      return .init(name: name, directory: values["directory"] as? Bool == true)
    }
    guard !files.isEmpty else { result(false); return }

    let source = AppFilePromises(
      files: files, requestPath: { [weak self] name, reply in
        guard let self else { reply(nil); return }
        self.channel.invokeMethod(
          "promise", arguments: ["viewId": viewId, "id": id, "name": name]
        ) { value in reply(value as? String) }
      },
      finished: { [weak self] dropped in
        self?.drags.removeValue(forKey: viewId)
        result(dropped)
      })
    drags[viewId] = source
    let origin = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    window.balanceFlutterPress(event)
    let session = view.beginDraggingSession(with: source.items(at: origin), event: event, source: source)
    session.animatesToStartingPositionsOnCancelOrFail = false
  }
}

private final class AppFilePromises: NSObject, NSDraggingSource, NSFilePromiseProviderDelegate {
  struct File {
    let name: String
    let directory: Bool

    var type: UTType {
      if directory { return .folder }
      return UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
    }
  }

  private let files: [File]
  private let requestPath: (String, @escaping (String?) -> Void) -> Void
  private var finished: ((Bool) -> Void)?
  private var didEnd = false
  private var completed = 0
  private var pending = 0
  private var failed = false
  private var timeout: Timer?

  init(
    files: [File], requestPath: @escaping (String, @escaping (String?) -> Void) -> Void,
    finished: @escaping (Bool) -> Void
  ) {
    self.files = files
    self.requestPath = requestPath
    self.finished = finished
  }

  func items(at origin: NSPoint) -> [NSDraggingItem] {
    files.map { file in
      let promise = NSFilePromiseProvider(fileType: file.type.identifier, delegate: self)
      promise.userInfo = file.name
      let item = NSDraggingItem(pasteboardWriter: promise)
      item.setDraggingFrame(
        NSRect(x: origin.x - 16, y: origin.y - 16, width: 32, height: 32),
        contents: NSWorkspace.shared.icon(for: file.type))
      return item
    }
  }

  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation { context == .outsideApplication ? .copy : [] }

  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    didEnd = true
    if operation.isEmpty {
      finish(false)
    } else {
      settle()
    }
  }

  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String)
    -> String { provider.userInfo as? String ?? "" }

  func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { .main }

  func filePromiseProvider(
    _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
    completionHandler: @escaping (Error?) -> Void
  ) {
    guard finished != nil, let name = provider.userInfo as? String else {
      completionHandler(CocoaError(.fileWriteUnknown))
      return
    }
    pending += 1
    timeout?.invalidate()
    requestPath(name) { [self] path in
      DispatchQueue.global(qos: .userInitiated).async {
        let error: Error?
        do {
          guard let path else { throw CocoaError(.fileReadUnknown) }
          try Self.copy(URL(fileURLWithPath: path), to: url)
          error = nil
        } catch let failure {
          error = failure
        }
        DispatchQueue.main.async { [self] in
          pending -= 1
          completed += 1
          failed = failed || error != nil
          completionHandler(error)
          settle()
        }
      }
    }
  }

  private func settle() {
    guard didEnd, pending == 0 else { return }
    timeout?.invalidate()
    if completed == files.count {
      finish(!failed)
    } else {
      timeout = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
        self?.finish(false)
      }
    }
  }

  private func finish(_ dropped: Bool) {
    timeout?.invalidate()
    let callback = finished
    finished = nil
    callback?(dropped)
  }

  private static func copy(_ source: URL, to destination: URL) throws {
    let files = FileManager.default
    let temporary = destination.deletingLastPathComponent()
      .appendingPathComponent(".app-file-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: temporary, withIntermediateDirectories: false,
                              attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: temporary) }
    let staged = temporary.appendingPathComponent("item")
    try files.copyItem(at: source, to: staged)
    try files.moveItem(at: staged, to: destination)
  }
}
