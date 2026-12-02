// Lists on-screen windows of processes whose name contains the first argument.
// Output, one per line, front to back: <windowNumber> <x> <y> <width> <height> <title>
// An optional second argument limits the output to one process id.
// usage: swift tool/dev/windows.swift "KubeDesk Dev" [pid]
import CoreGraphics
import Foundation

let needle = CommandLine.arguments.count > 1 ? CommandLine.arguments[1].lowercased() : ""
let onlyPid = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2]) : nil
let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { exit(1) }
for w in list {
    let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
    guard owner.lowercased().contains(needle) else { continue }
    if let only = onlyPid, (w[kCGWindowOwnerPID as String] as? Int) != only { continue }
    let number = w[kCGWindowNumber as String] as? Int ?? 0
    let layer = w[kCGWindowLayer as String] as? Int ?? 0
    let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
    let title = (w[kCGWindowName as String] as? String) ?? ""
    if layer != 0 && onlyPid == nil { continue }
    print("\(number) \(Int(b["X"] ?? 0)) \(Int(b["Y"] ?? 0)) \(Int(b["Width"] ?? 0)) \(Int(b["Height"] ?? 0)) \(title)")
}
