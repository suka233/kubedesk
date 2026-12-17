import CoreFoundation
import Darwin
import Foundation

struct BroadcastSnapshot: Codable, Equatable {
  struct Screen: Codable, Equatable {
    let pixel_width: UInt32
    let pixel_height: UInt32
    let scale: Double
    let refresh_hz: Double
    let platform: String
    let touch: Bool
  }

  let phase: String
  var reason: String? = nil
  var screen: Screen? = nil
}

struct BroadcastRecord: Codable {
  let id: String
  let metadata: String
  var snapshot: BroadcastSnapshot
  var updatedAt: TimeInterval
  var stopRequested = false
}

final class BroadcastStore {
  enum Failure: Error {
    case unavailable
    case busy
    case invalid
  }

  static let pendingLifetime: TimeInterval = 120
  static let heartbeatLifetime: TimeInterval = 15

  let directory: URL
  let notification: CFNotificationName
  private var lock: URL { directory.appendingPathComponent("lock") }
  private var stateFile: URL { directory.appendingPathComponent("state.json") }
  private var requestFile: URL { directory.appendingPathComponent("request.json") }

  convenience init() throws {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "BroadcastAppGroup") as? String,
          let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: group
          ) else { throw Failure.unavailable }
    var directory = container.appendingPathComponent("Broadcast", isDirectory: true)
    try self.init(directory: directory, notification: group + ".status")
    var resources = URLResourceValues()
    resources.isExcludedFromBackup = true
    try? directory.setResourceValues(resources)
  }

  init(directory: URL, notification: String) throws {
    self.directory = directory
    self.notification = CFNotificationName(rawValue: notification as CFString)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
  }

  private func locked<T>(_ action: () throws -> T) throws -> T {
    let fd = open(lock.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { throw Failure.unavailable }
    defer { close(fd) }
    // A suspended app must not hold the upload extension's thread indefinitely.
    for _ in 0..<20 {
      if flock(fd, LOCK_EX | LOCK_NB) == 0 {
        defer { flock(fd, LOCK_UN) }
        return try action()
      }
      guard errno == EWOULDBLOCK || errno == EINTR else { throw Failure.unavailable }
      usleep(5_000)
    }
    throw Failure.unavailable
  }

  private func write(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  private func notify() {
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(), notification, nil, nil, true
    )
  }

  private func save(_ record: BroadcastRecord) throws {
    try write(JSONEncoder().encode(record), to: stateFile)
  }

  private func removeRequest() throws {
    do {
      try FileManager.default.removeItem(at: requestFile)
    } catch CocoaError.fileNoSuchFile {
      return
    }
  }

  private func current() throws -> BroadcastRecord? {
    guard let data = try? Data(contentsOf: stateFile) else { return nil }
    var record = try JSONDecoder().decode(BroadcastRecord.self, from: data)
    guard record.snapshot.phase != "ended" else { return record }
    let pending = record.snapshot.phase == "waitingBroadcast"
    let now = Date().timeIntervalSince1970
    let age = now - record.updatedAt
    let lifetime = pending ? Self.pendingLifetime : Self.heartbeatLifetime
    if age < 0 || age >= lifetime {
      try removeRequest()
      record.snapshot = BroadcastSnapshot(
        phase: "ended",
        reason: pending ? "castCodeExpired" : "castUnreachable",
        screen: record.snapshot.screen
      )
      record.updatedAt = now
      try save(record)
    }
    return record
  }

  func status() throws -> BroadcastRecord? {
    try locked { try current() }
  }

  func prepare(id: String, configuration: String, metadata: String) throws -> BroadcastRecord {
    guard id.utf8.count == 32, id.utf8.allSatisfy({
      (48...57).contains($0) || (97...102).contains($0)
    }), configuration.utf8.count <= 16 * 1024, metadata.utf8.count <= 8 * 1024 else {
      throw Failure.invalid
    }
    let record = try locked {
      if let existing = try current(), existing.snapshot.phase != "ended" {
        throw Failure.busy
      }
      try removeRequest()
      let record = BroadcastRecord(
        id: id, metadata: metadata, snapshot: BroadcastSnapshot(phase: "waitingBroadcast"),
        updatedAt: Date().timeIntervalSince1970
      )
      try save(record)
      do {
        try write(Data(configuration.utf8), to: requestFile)
      } catch {
        var failed = record
        failed.snapshot = BroadcastSnapshot(phase: "ended", reason: "castUnreachable")
        try? save(failed)
        throw error
      }
      return record
    }
    notify()
    return record
  }

  /// Claims the only pending request and unlinks its credentials before returning.
  func claim() throws -> (id: String, configuration: Data)? {
    let request: (String, Data)? = try locked {
      guard var record = try current(), record.snapshot.phase == "waitingBroadcast" else {
        return nil
      }
      let configuration = try Data(contentsOf: requestFile)
      try removeRequest()
      record.snapshot = BroadcastSnapshot(phase: "connecting")
      record.updatedAt = Date().timeIntervalSince1970
      try save(record)
      return (record.id, configuration)
    }
    if request != nil { notify() }
    return request
  }

  func stop(id: String) throws -> BroadcastRecord? {
    let record: BroadcastRecord? = try locked {
      guard var record = try current(), record.id == id else { return nil }
      guard record.snapshot.phase != "ended" else { return record }
      if record.snapshot.phase == "waitingBroadcast" {
        try removeRequest()
        record.snapshot = BroadcastSnapshot(phase: "ended", reason: "local")
        record.updatedAt = Date().timeIntervalSince1970
      } else {
        record.stopRequested = true
      }
      try save(record)
      return record
    }
    if record != nil { notify() }
    return record
  }

  /// Returns false when the app requested a stop or the attempt has expired.
  func update(id: String, snapshot: BroadcastSnapshot) throws -> Bool {
    let (keepGoing, changed) = try locked {
      guard var record = try current(), record.id == id, record.snapshot.phase != "ended" else {
        return (false, false)
      }
      if record.stopRequested && snapshot.phase != "ended" { return (false, false) }
      let changed = record.snapshot != snapshot
      let now = Date().timeIntervalSince1970
      if changed || now - record.updatedAt >= 2 {
        record.snapshot = snapshot
        record.updatedAt = now
        try save(record)
      }
      return (true, changed)
    }
    if changed { notify() }
    return keepGoing
  }
}
