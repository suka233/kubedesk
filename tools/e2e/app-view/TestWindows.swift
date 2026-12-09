import AppKit
import Darwin
import UserNotifications

@MainActor
final class EventLog {
    private let file: FileHandle

    init(path: String) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: path),
              manager.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            throw CocoaError(.fileWriteFileExists)
        }
        file = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    }

    func write(_ event: String, _ fields: [String: Any] = [:]) {
        var record = fields
        record["event"] = event
        record["uptime_ms"] = Int(ProcessInfo.processInfo.systemUptime * 1_000)
        do {
            var line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            line.append(0x0A)
            try file.write(contentsOf: line)
        } catch {
            FileHandle.standardError.write(Data("Could not write the test event log\n".utf8))
            NSApp.terminate(nil)
        }
    }
}

final class Editor: NSTextView {
    private let events: EventLog

    init(events: EventLog) {
        self.events = events
        // NSTextView.init(frame:) re-enters init(frame:textContainer:), which this
        // subclass does not inherit, so build the text system and call it directly.
        let frame = NSRect(x: 0, y: 0, width: 420, height: 112)
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: frame.width, height: .greatestFiniteMagnitude))
        layout.addTextContainer(container)
        super.init(frame: frame, textContainer: container)
        isRichText = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        drawsBackground = true
        backgroundColor = NSColor(srgbRed: 0.20, green: 0.82, blue: 0.89, alpha: 1)
        textColor = .black
        font = .monospacedSystemFont(ofSize: 18, weight: .regular)
        textContainerInset = NSSize(width: 14, height: 12)
        textContainer?.widthTracksTextView = true
        setAccessibilityIdentifier("test-editor")
        setAccessibilityLabel("Test input")
    }

    required init?(coder: NSCoder) { fatalError("Editor is created in code") }

    override func mouseDown(with event: NSEvent) {
        events.write("editor_click")
        super.mouseDown(with: event)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        super.insertText(insertString, replacementRange: replacementRange)
        if let text = (insertString as? NSAttributedString)?.string ?? insertString as? String {
            events.write("committed_text", ["text": text, "value": string])
        }
    }

    override func firstRect(forCharacterRange range: NSRange,
                            actualRange: NSRangePointer?) -> NSRect {
        let rect = super.firstRect(forCharacterRange: range, actualRange: actualRange)
        events.write("ime_rect", ["x": rect.minX, "y": rect.minY,
                                  "width": rect.width, "height": rect.height])
        return rect
    }
}

final class FileReceiver: NSView {
    private let events: EventLog

    init(events: EventLog) {
        self.events = events
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        let label = NSTextField(labelWithString: "Paste or drop files here")
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("FileReceiver is created in code") }

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }

    @objc func paste(_ sender: Any?) {
        _ = accept(.general, event: "files_pasted")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.types?.contains(.fileURL) == true ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        accept(sender.draggingPasteboard, event: "files_dropped")
    }

    private func accept(_ board: NSPasteboard, event: String) -> Bool {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        let files = urls.map { url -> [String: Any] in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return ["name": url.lastPathComponent, "size": size]
        }
        events.write(event, ["files": files])
        return true
    }
}

final class FileSource: NSTextField, NSDraggingSource {
    private var file: URL?
    private var directory: URL?
    private var started = false

    init() {
        super.init(frame: .zero)
        stringValue = "Drag sample.txt out"
        isEditable = false
        isSelectable = false
        alignment = .center
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            directory = temp
            let sample = temp.appendingPathComponent("sample.txt")
            try Data("Remote application file drag\n".utf8).write(to: sample)
            file = sample
        } catch {
            stringValue = "Drag sample unavailable"
        }
    }

    required init?(coder: NSCoder) { fatalError("FileSource is created in code") }

    func cleanUp() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    override func mouseDown(with event: NSEvent) { started = false }

    override func mouseDragged(with event: NSEvent) {
        guard !started, let file else { return }
        started = true
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        item.setDraggingFrame(bounds, contents: NSWorkspace.shared.icon(forFile: file.path))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation { .copy }
}

final class ClockView: NSView {
    private var timer: Timer?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        if window != nil {
            let timer = Timer(timeInterval: 1.0 / 60, target: self,
                              selector: #selector(tick), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    @objc private func tick() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let milliseconds = UInt64(Date().timeIntervalSince1970 * 1_000)
        NSColor(white: 0.90, alpha: 1).setFill()
        bounds.fill()

        let cellWidth = bounds.width / 50
        // The green cells bracket 48 epoch-millisecond bits, most significant first.
        NSColor.systemGreen.setFill()
        for index in [0, 49] {
            NSRect(x: CGFloat(index) * cellWidth, y: 0, width: cellWidth, height: 24).fill()
        }
        for index in 0..<48 {
            let bit = (milliseconds >> (47 - index)) & 1
            (bit == 1 ? NSColor.white : NSColor.black).setFill()
            NSRect(x: CGFloat(index + 1) * cellWidth, y: 0, width: cellWidth, height: 24).fill()
        }
        NSColor.systemBlue.setFill()
        let travel = max(0, bounds.width - 36)
        let position = CGFloat(milliseconds % 1_000) / 1_000 * travel
        NSRect(x: position, y: 34, width: 36, height: 22).fill()
    }
}

final class BorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .standardWindow }
}

final class TitleStrip: NSView {
    private var mouseStart = NSPoint.zero
    private var windowStart = NSPoint.zero

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        mouseStart = NSEvent.mouseLocation
        windowStart = window?.frame.origin ?? .zero
    }

    override func mouseDragged(with event: NSEvent) {
        let current = NSEvent.mouseLocation
        window?.setFrameOrigin(NSPoint(x: windowStart.x + current.x - mouseStart.x,
                                       y: windowStart.y + current.y - mouseStart.y))
    }
}

@MainActor
final class TestWindows: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private let events: EventLog
    private var mainWindow: NSWindow!
    private var mainTargets: [String: NSView] = [:]
    private var secondWindow: NSWindow?
    private var eventMonitor: Any?
    private var badgeIsSet = false
    private let fileSource = FileSource()

    init(events: EventLog) { self.events = events }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        UNUserNotificationCenter.current().delegate = self
        installMenu()
        installEventMonitor()
        let (window, targets) = makeMainWindow()
        mainWindow = window
        mainTargets = targets
        mainWindow.center()
        mainWindow.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        recordLayout(window)
        events.write("ready", ["pid": ProcessInfo.processInfo.processIdentifier])
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        NSApp.dockTile.badgeLabel = nil
        fileSource.cleanUp()
    }

    private func installMenu() {
        let bar = NSMenu()
        let application = NSMenuItem()
        application.submenu = NSMenu()
        application.submenu?.addItem(withTitle: "Quit TestWindows",
                                     action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        bar.addItem(application)
        let tests = NSMenuItem()
        tests.submenu = NSMenu(title: "Test Windows")
        tests.submenu?.addItem(menuItem("Open custom title bar window", #selector(showSecond)))
        tests.submenu?.addItem(menuItem("Show sheet", #selector(showSheet)))
        tests.submenu?.addItem(menuItem("Show alert", #selector(showAlert)))
        bar.addItem(tests)
        let edit = NSMenuItem()
        edit.submenu = NSMenu(title: "Edit")
        edit.submenu?.addItem(withTitle: "Paste", action: #selector(FileReceiver.paste(_:)),
                              keyEquivalent: "v")
        bar.addItem(edit)
        NSApp.mainMenu = bar
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func installEventMonitor() {
        let types: NSEvent.EventTypeMask = [
            .keyDown, .keyUp, .flagsChanged, .mouseMoved, .scrollWheel,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        ]
        // A local monitor receives only events delivered to this fixture.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: types) { [weak self] event in
            let window = event.window?.identifier?.rawValue ?? ""
            var fields: [String: Any] = ["window": window, "type": event.type.rawValue]
            switch event.type {
            case .keyDown, .keyUp, .flagsChanged:
                fields["key_code"] = event.keyCode
                fields["modifiers"] = event.modifierFlags.rawValue
                self?.events.write("key", fields)
            default:
                fields["x"] = event.locationInWindow.x
                fields["y"] = event.locationInWindow.y
                if event.type == .leftMouseDown || event.type == .leftMouseUp, let frame = event.window?.frame {
                    fields["window_x"] = frame.origin.x
                    fields["window_y"] = frame.origin.y
                    fields["window_height"] = frame.height
                    if let point = event.cgEvent?.location {
                        fields["quartz_x"] = point.x
                        fields["quartz_y"] = point.y
                    }
                }
                self?.events.write("mouse", fields)
            }
            return event
        }
    }

    private func makeMainWindow() -> (NSWindow, [String: NSView]) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "TestWindows"
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.isRestorable = false
        window.minSize = NSSize(width: 500, height: 360)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.acceptsMouseMovedEvents = true
        window.backgroundColor = NSColor(white: 0.97, alpha: 1)

        let content = NSView()
        window.contentView = content
        let contextMenu = NSMenu()
        contextMenu.addItem(menuItem("Record menu selection", #selector(recordMenu)))
        content.menu = contextMenu
        let editor = Editor(events: events)
        let fileReceiver = FileReceiver(events: events)
        let files = NSStackView(views: [fileReceiver, fileSource])
        files.distribution = .fillEqually
        files.spacing = 8
        let animation = ClockView()
        let choices = NSPopUpButton()
        choices.addItems(withTitles: ["First choice", "Second choice", "Third choice"])
        choices.target = self
        choices.action = #selector(selectChoice(_:))
        let second = NSButton(title: "Second window", target: self, action: #selector(showSecond))
        let actions = NSStackView(views: [
            choices,
            NSButton(title: "Sheet", target: self, action: #selector(showSheet)),
            NSButton(title: "Alert", target: self, action: #selector(showAlert)),
            second,
        ])
        let extras = NSStackView(views: [
            NSButton(title: "Send notification", target: self, action: #selector(sendNotification)),
            NSButton(title: "Toggle Dock badge", target: self, action: #selector(toggleBadge)),
        ])
        for view in [editor, animation, actions, extras, files] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            actions.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            actions.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            extras.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            extras.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 8),
            editor.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            editor.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            editor.widthAnchor.constraint(equalToConstant: 420),
            editor.heightAnchor.constraint(equalToConstant: 112),
            files.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            files.bottomAnchor.constraint(equalTo: animation.topAnchor, constant: -8),
            files.widthAnchor.constraint(equalTo: editor.widthAnchor),
            files.heightAnchor.constraint(equalToConstant: 26),
            animation.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            animation.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            animation.widthAnchor.constraint(equalTo: editor.widthAnchor),
            animation.heightAnchor.constraint(equalToConstant: 64),
        ])
        window.initialFirstResponder = choices
        return (window, ["editor": editor, "popup": choices, "second": second,
                         "file_receiver": fileReceiver, "file_source": fileSource])
    }

    @objc private func showSecond() {
        if let secondWindow {
            secondWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = BorderlessWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 260),
                                      styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        window.title = "Custom title bar"
        window.identifier = NSUserInterfaceItemIdentifier("custom")
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.acceptsMouseMovedEvents = true
        let content = NSView()
        let title = TitleStrip()
        title.wantsLayer = true
        title.layer?.backgroundColor = NSColor(srgbRed: 0.12, green: 0.30, blue: 0.40, alpha: 1).cgColor
        let caption = NSTextField(labelWithString: "Custom title bar")
        caption.textColor = .white
        let close = NSButton(title: "Close", target: self, action: #selector(closeSecond))
        for view in [title, caption, close] { view.translatesAutoresizingMaskIntoConstraints = false }
        content.addSubview(title)
        title.addSubview(caption)
        content.addSubview(close)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: content.topAnchor),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            title.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            title.heightAnchor.constraint(equalToConstant: 40),
            caption.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            caption.leadingAnchor.constraint(equalTo: title.leadingAnchor, constant: 14),
            close.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            close.centerXAnchor.constraint(equalTo: content.centerXAnchor),
        ])
        window.contentView = content
        secondWindow = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        events.write("window_opened", ["window": "custom"])
    }

    @objc private func closeSecond() { secondWindow?.close() }

    @objc private func showSheet() {
        guard mainWindow.attachedSheet == nil else { return }
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 130),
                           styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "Test sheet"
        sheet.identifier = NSUserInterfaceItemIdentifier("sheet")
        sheet.isRestorable = false
        let close = NSButton(title: "Close sheet", target: self, action: #selector(closeSheet))
        close.frame = NSRect(x: 99, y: 45, width: 122, height: 32)
        sheet.contentView?.addSubview(close)
        mainWindow.beginSheet(sheet)
        events.write("dialog_opened", ["style": "sheet"])
    }

    @objc private func closeSheet() {
        if let sheet = mainWindow.attachedSheet { mainWindow.endSheet(sheet) }
    }

    @objc private func showAlert() {
        let alert = NSAlert()
        alert.messageText = "Test alert"
        alert.informativeText = "A standalone alert from TestWindows."
        alert.addButton(withTitle: "Close")
        alert.window.isRestorable = false
        events.write("dialog_opened", ["style": "alert"])
        _ = alert.runModal()
    }

    @objc private func recordMenu() { events.write("context_menu_selected") }

    @objc private func selectChoice(_ sender: NSPopUpButton) {
        events.write("choice", ["index": sender.indexOfSelectedItem])
    }

    @objc private func sendNotification() {
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            let authorization = settings.authorizationStatus
            guard authorization == .authorized || authorization == .provisional else {
                events.write("notification_unavailable", ["authorization": authorization.rawValue])
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "TestWindows notification"
            content.body = "A local notification from the test window."
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            do {
                try await center.add(request)
                events.write("notification_submitted", ["authorization": authorization.rawValue,
                                                          "alert_setting": settings.alertSetting.rawValue])
            } catch {
                events.write("notification_error", ["message": error.localizedDescription])
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    @objc private func toggleBadge() {
        badgeIsSet.toggle()
        NSApp.dockTile.badgeLabel = badgeIsSet ? "7" : nil
        events.write("dock_badge", ["number": badgeIsSet ? 7 : 0])
    }

    private func recordLayout(_ window: NSWindow) {
        guard window === mainWindow else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = window.frame
        let points = mainTargets.mapValues { view in
            let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            let point = view.convert(center, to: nil)
            return ["x": point.x, "y": frame.height - point.y]
        }
        var fields: [String: Any] = ["width": frame.width, "height": frame.height, "targets": points]
        if let screen = window.screen {
            let area = screen.frame
            fields["display"] = ["x": frame.minX - area.minX, "y": area.maxY - frame.maxY,
                                 "width": area.width, "height": area.height,
                                 "scale": screen.backingScaleFactor]
        }
        events.write("layout", fields)
    }

    private func recordGeometry(_ event: String, _ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let frame = window.frame
        events.write(event, ["window": window.identifier?.rawValue ?? "",
                             "x": frame.origin.x, "y": frame.origin.y,
                             "width": frame.width, "height": frame.height])
        recordLayout(window)
    }

    func windowDidMove(_ notification: Notification) { recordGeometry("window_moved", notification) }
    func windowDidResize(_ notification: Notification) { recordGeometry("window_resized", notification) }

    func windowDidChangeScreen(_ notification: Notification) {
        if let window = notification.object as? NSWindow { recordLayout(window) }
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        if let window = notification.object as? NSWindow { recordLayout(window) }
    }
}

@main
enum Application {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, arguments[1] == "--events" else {
            FileHandle.standardError.write(Data("Usage: TestWindows --events FILE\n".utf8))
            exit(2)
        }
        do {
            let app = NSApplication.shared
            let delegate = TestWindows(events: try EventLog(path: arguments[2]))
            app.setActivationPolicy(.regular)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        } catch {
            FileHandle.standardError.write(Data("Cannot open the test event log: \(error)\n".utf8))
            exit(1)
        }
    }
}
