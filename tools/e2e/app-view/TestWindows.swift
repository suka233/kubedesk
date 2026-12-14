import AppKit
import CoreVideo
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
        let uptime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        record["uptime_ms"] = uptime / 1_000_000
        record["uptime_us"] = uptime / 1_000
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

enum LatencyMode: String { case still, cadence, scroll, drag }

final class LatencyView: NSView {
    static let size = NSSize(width: 640, height: 360)
    private let mode: LatencyMode
    private let startFile: String
    private let events: EventLog
    private let updates = DispatchSource.makeUserDataAddSource(queue: .main)
    private var link: CVDisplayLink?
    private var started: UInt64?
    private var stillPhase: UInt64?
    private var stamp: UInt64?
    private var redrawClock = true
    private var draws: UInt64 = 0
    private var lastDrawReport: UInt64?
    private var elapsed: CGFloat = 0
    private var dragOrigin: NSPoint?
    private let lines: [NSAttributedString] = (0..<24).map { line in
        NSAttributedString(
            string: String(format: "%02d  Quick brown fox   I l 1 | 0 O   Thin strokes  2026  [] {}",
                           line),
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: CGFloat(9 + line % 3),
                                                            weight: .regular),
                         .foregroundColor: NSColor(white: 0.10, alpha: 1)]
        )
    }

    init(mode: LatencyMode, startFile: String, events: EventLog) {
        self.mode = mode
        self.startFile = startFile
        self.events = events
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        updates.setEventHandler { [weak self] in self?.tick() }
        updates.activate()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic timing view") }

    deinit {
        if let link { CVDisplayLinkStop(link) }
        updates.cancel()
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        useDisplay(window?.screen)
    }

    func useDisplay(_ screen: NSScreen?) {
        if let link { CVDisplayLinkStop(link) }
        var next: CVDisplayLink?
        guard CVDisplayLinkCreateWithActiveCGDisplays(&next) == kCVReturnSuccess,
              let next else { return }
        if let display = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            CVDisplayLinkSetCurrentCGDisplay(next, display.uint32Value)
        }
        CVDisplayLinkSetOutputHandler(next) { [updates] _, _, _, _, _ in
            updates.add(data: 1)
            return kCVReturnSuccess
        }
        if CVDisplayLinkStart(next) != kCVReturnSuccess,
           let fallback = NSScreen.main?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            CVDisplayLinkSetCurrentCGDisplay(next, fallback.uint32Value)
            CVDisplayLinkStart(next)
        }
        link = next
    }

    private func tick() {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000
        if started == nil {
            guard FileManager.default.fileExists(atPath: startFile) else { return }
            started = now
            dragOrigin = window?.frame.origin
        }
        let milliseconds = now - (started ?? now)
        let phase = milliseconds / 2_000
        if mode == .still && stillPhase == phase { return }
        stillPhase = phase
        elapsed = CGFloat(milliseconds) / 1_000
        if mode == .drag, let window, let screen = window.screen, let dragOrigin {
            let area = screen.visibleFrame
            // Repeated fast drags, with a pause at each end to expose capture recovery.
            let travel = min(1, CGFloat(milliseconds % 1_000) / 400)
            let position = milliseconds / 1_000 % 2 == 0 ? travel : 1 - travel
            let x = dragOrigin.x + 192 * (position - 0.5)
            let y = dragOrigin.y + 96 * (position - 0.5)
            let origin = NSPoint(
                x: max(area.minX, min(x, area.maxX - window.frame.width)),
                y: max(area.minY, min(y, area.maxY - window.frame.height))
            )
            if window.frame.origin != origin { window.setFrameOrigin(origin) }
        }
        if !redrawClock {
            redrawClock = true
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if stamp == nil || redrawClock {
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000
            stamp = now
            redrawClock = false
            if started != nil {
                let previous = lastDrawReport ?? now
                lastDrawReport = previous
                draws += 1
                if now - previous >= 1_000 {
                    events.write("latency_draws", ["count": draws, "elapsed_ms": now - previous])
                    draws = 0
                    lastDrawReport = now
                }
            }
        }
        NSColor.white.setFill()
        bounds.fill()
        drawClock(stamp ?? 0)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: 24, y: 56, width: 456, height: 256)).addClip()
        let scroll = mode == .scroll ? (elapsed * 96).truncatingRemainder(dividingBy: 360) : 0
        for (row, line) in lines.enumerated() {
            let y = (CGFloat(row * 15) - scroll + 360).truncatingRemainder(dividingBy: 360)
            line.draw(at: NSPoint(x: 24, y: 56 + y))
        }
        NSGraphicsContext.restoreGraphicsState()

        NSColor.black.setFill()
        for y in 0..<32 {
            for x in 0..<32 where (x + y) % 2 == 0 {
                NSRect(x: 512 + x * 3, y: 56 + y * 3, width: 3, height: 3).fill()
            }
        }
        if let stillPhase {
            NSColor(white: stillPhase % 2 == 0 ? 0.35 : 0.65, alpha: 1).setFill()
            NSRect(x: 512, y: 176, width: 96, height: 18).fill()
        }
    }

    private func drawClock(_ milliseconds: UInt64) {
        let timestamp = (0..<5).map { UInt8(truncatingIfNeeded: milliseconds >> (32 - 8 * $0)) }
        let checksum = timestamp.reduce(UInt8(0)) { crc, byte in
            var value = crc ^ byte
            for _ in 0..<8 {
                value = (value << 1) ^ (value & 0x80 == 0 ? 0 : 7)
            }
            return value
        }
        // Sync byte, five big-endian monotonic millisecond bytes, and CRC-8.
        for (index, byte) in ([0xa7] + timestamp + [checksum]).enumerated() {
            for bit in 0..<8 {
                (byte & (0x80 >> bit) == 0 ? NSColor.black : NSColor.white).setFill()
                NSRect(x: 24 + 8 * (index * 8 + bit), y: 24, width: 8, height: 8).fill()
            }
        }
    }
}

final class TrackedPopupButton: NSPopUpButton {
    private let events: EventLog

    init(events: EventLog) {
        self.events = events
        super.init(frame: .zero, pullsDown: false)
    }

    required init?(coder: NSCoder) { fatalError("TrackedPopupButton is created in code") }

    override func mouseDown(with event: NSEvent) {
        events.write("popup_mouse_down", ["window_id": window?.windowNumber ?? 0])
        super.mouseDown(with: event)
    }
}

final class MenuMarker: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width / 2
        NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
        NSRect(x: 0, y: 3, width: width, height: bounds.height - 6).fill()
        NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).setFill()
        NSRect(x: width, y: 3, width: width, height: bounds.height - 6).fill()
    }
}

private let stageColors: [(Double, Double, Double)] = [
    (0.83, 0.20, 0.19), (0.18, 0.72, 0.24), (0.21, 0.28, 0.83),
    (0.83, 0.74, 0.17), (0.67, 0.20, 0.75), (0.20, 0.72, 0.79),
]

@MainActor
final class StagePattern: NSView {
    private let color: NSColor
    private var ticking: Timer?
    private var counter = 0
    var toggle: ((Bool) -> Void)?

    init(number: Int) {
        let (r, g, b) = stageColors[(number - 1) % stageColors.count]
        color = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("StagePattern is created in code") }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        dirtyRect.fill()
        guard ticking != nil else { return }
        for y in 0..<12 {
            for x in 0..<16 {
                let value = (x * 107 + y * 71 + counter * (x + y + 11)) & 255
                NSColor(white: Double(value) / 255, alpha: 1).setFill()
                NSRect(x: 18 + x * 8, y: 18 + y * 8, width: 8, height: 8).fill()
            }
        }
    }

    func animate(_ enabled: Bool) {
        ticking?.invalidate()
        ticking = nil
        needsDisplay = true
        if enabled {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.counter += 1
                    self?.needsDisplay = true
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            ticking = timer
        }
    }

    override func mouseDown(with event: NSEvent) {
        toggle?(event.locationInWindow.x > 125)
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let marker = NSMenuItem(title: "Capture marker", action: nil, keyEquivalent: "")
        marker.view = MenuMarker(frame: NSRect(x: 0, y: 0, width: 160, height: 32))
        menu.addItem(marker)
        menu.addItem(withTitle: "Fixture menu", action: nil, keyEquivalent: "")
        NSMenu.popUpContextMenu(menu, with: event, for: self)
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
    private let latency: (LatencyMode, String)?
    private let choiceCount: Int
    private var stageAnimation = false
    private var mainWindow: NSWindow!
    private var mainTargets: [String: NSView] = [:]
    private var secondWindow: NSWindow?
    private var choiceWindows: [NSWindow] = []
    private var eventMonitor: Any?
    private var badgeIsSet = false
    private let fileSource = FileSource()

    init(events: EventLog, latency: (LatencyMode, String)?, choiceCount: Int) {
        self.events = events
        self.latency = latency
        self.choiceCount = choiceCount
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        UNUserNotificationCenter.current().delegate = self
        installMenu()
        installEventMonitor()
        if let (mode, startFile) = latency {
            let window = BorderlessWindow(contentRect: NSRect(origin: .zero, size: LatencyView.size),
                                          styleMask: [.borderless], backing: .buffered, defer: false)
            window.title = "Latency"
            window.identifier = NSUserInterfaceItemIdentifier("latency")
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = LatencyView(mode: mode, startFile: startFile, events: events)
            mainWindow = window
        } else if choiceCount > 0 {
            for _ in 0..<choiceCount { showChoiceWindow() }
            mainWindow = choiceWindows[0]
        } else {
            let (window, targets) = makeMainWindow()
            mainWindow = window
            mainTargets = targets
        }
        if choiceCount == 0 {
            mainWindow.center()
            mainWindow.makeKeyAndOrderFront(nil)
        }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        recordLayout(mainWindow)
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
        if choiceCount > 0 {
            let newWindow = menuItem("New Window", #selector(showChoiceWindow))
            newWindow.keyEquivalent = "n"
            newWindow.keyEquivalentModifierMask = .command
            tests.submenu?.addItem(newWindow)
        }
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

    @objc private func showChoiceWindow() {
        let number = choiceWindows.count + 1
        let screen = NSScreen.screens[0].visibleFrame
        let offset = Double(44 * ((number - 1) % 5))
        let frame = NSRect(x: screen.minX + 54 + offset, y: screen.maxY - 300 - offset,
                           width: 370, height: 230)
        let window = NSWindow(contentRect: frame,
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Choice \(number)"
        window.identifier = NSUserInterfaceItemIdentifier(window.title)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(srgbRed: 0.08, green: 0.71, blue: 0.79, alpha: 1)
        if choiceCount == 6 {
            let pattern = StagePattern(number: number)
            pattern.toggle = { [weak self, weak pattern] all in
                guard let self else { return }
                if all {
                    self.stageAnimation.toggle()
                    for window in self.choiceWindows {
                        (window.contentView as? StagePattern)?.animate(self.stageAnimation)
                    }
                } else {
                    pattern?.animate(true)
                }
            }
            window.contentView = pattern
        }
        window.delegate = self
        choiceWindows.append(window)
        window.makeKeyAndOrderFront(nil)
        events.write("window_opened", ["window": window.title])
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
        let choices = TrackedPopupButton(events: events)
        choices.addItems(withTitles: ["First choice", "Second choice", "Third choice"])
        let marker = NSMenuItem(title: "Capture marker", action: nil, keyEquivalent: "")
        marker.view = MenuMarker(frame: NSRect(x: 0, y: 0, width: 120, height: 22))
        choices.menu?.addItem(marker)
        if let menu = choices.menu {
            NotificationCenter.default.addObserver(self, selector: #selector(popupTrackingStarted),
                                                   name: NSMenu.didBeginTrackingNotification, object: menu)
        }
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

    @objc private func popupTrackingStarted(_ notification: Notification) {
        events.write("popup_tracking_started", ["window_id": mainWindow.windowNumber])
    }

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
        guard latency == nil, window === mainWindow else { return }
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
        guard latency == nil, let window = notification.object as? NSWindow else { return }
        let frame = window.frame
        events.write(event, ["window": window.identifier?.rawValue ?? "",
                             "x": frame.origin.x, "y": frame.origin.y,
                             "width": frame.width, "height": frame.height])
        recordLayout(window)
    }

    func windowDidMove(_ notification: Notification) { recordGeometry("window_moved", notification) }
    func windowDidResize(_ notification: Notification) { recordGeometry("window_resized", notification) }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if let view = window.contentView as? LatencyView { view.useDisplay(window.screen) }
        recordLayout(window)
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
        let latency: (LatencyMode, String)?
        let choiceCount = arguments.count == 4
            ? ["--window-choice": 3, "--shared-stage": 6][arguments[3]] ?? 0
            : 0
        if arguments.count == 6, arguments[3] == "--latency",
           let mode = LatencyMode(rawValue: arguments[4]) {
            latency = (mode, arguments[5])
        } else if arguments.count == 3 || choiceCount > 0 {
            latency = nil
        } else {
            FileHandle.standardError.write(Data("Usage: TestWindows --events FILE [--window-choice | --shared-stage | --latency still|cadence|scroll|drag START_FILE]\n".utf8))
            exit(2)
        }
        guard arguments[1] == "--events" else {
            FileHandle.standardError.write(Data("Expected --events FILE\n".utf8))
            exit(2)
        }
        do {
            let app = NSApplication.shared
            let delegate = TestWindows(events: try EventLog(path: arguments[2]), latency: latency,
                                       choiceCount: choiceCount)
            app.setActivationPolicy(.regular)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        } catch {
            FileHandle.standardError.write(Data("Cannot open the test event log: \(error)\n".utf8))
            exit(1)
        }
    }
}
