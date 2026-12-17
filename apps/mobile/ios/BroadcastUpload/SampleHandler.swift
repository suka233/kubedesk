import CoreMedia
import Foundation
import ImageIO
import ReplayKit

final class SampleHandler: RPBroadcastSampleHandler {
  private let worker = DispatchQueue(label: "com.usekube.kubedesk.broadcast")
  private let origin = DispatchTime.now().uptimeNanoseconds
  private var lastFrame: UInt64 = 0
  private var orientation: CGImagePropertyOrientation = .up
  private var store: BroadcastStore?
  private var id: String?
  private var sender: OpaquePointer?
  private var encoder: BroadcastEncoder?
  private var timer: DispatchSourceTimer?
  private var paused = false
  private var finished = false

  override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
    worker.sync {
      do {
        let store = try BroadcastStore()
        self.store = store
        guard let request = try store.claim() else {
          return end("castCodeExpired", stopReplayKit: true)
        }
        id = request.id
        let codecs = BroadcastEncoder.availableCodecs()
        guard codecs != 0 else { return end("castUnsupported", stopReplayKit: true) }
        let directory = store.directory.appendingPathComponent("Sender", isDirectory: true)
        sender = directory.path.withCString { path in
          request.configuration.withUnsafeBytes { bytes in
            kd_broadcast_start(path, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, codecs)
          }
        }
        guard sender != nil else { return end("castUnreachable", stopReplayKit: true) }
        let timer = DispatchSource.makeTimerSource(queue: worker)
        timer.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.publish() }
        self.timer = timer
        timer.resume()
      } catch {
        end("castUnreachable", stopReplayKit: true)
      }
    }
  }

  override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
    guard sampleBufferType == .video else { return }
    worker.sync {
      autoreleasepool {
        if let value = CMGetAttachment(
          sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil
        ) as? NSNumber, let orientation = CGImagePropertyOrientation(rawValue: value.uint32Value) {
          self.orientation = orientation
        }
        guard !paused, let sender,
              let source = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let codec = kd_broadcast_codec(sender)
        let now = DispatchTime.now().uptimeNanoseconds
        guard codec != 0,
              now - lastFrame >= 1_000_000_000 / UInt64(BroadcastEncoder.framesPerSecond) else { return }
        lastFrame = now
        do {
          if encoder == nil { encoder = try BroadcastEncoder(codec: codec, sender: sender) }
          try encoder?.submit(source, orientation: orientation, pts: (now - origin) / 1_000)
        } catch {
          end("castUnsupported", stopReplayKit: true)
        }
      }
    }
  }

  override func broadcastPaused() {
    worker.sync {
      paused = true
      encoder = nil
    }
  }

  override func broadcastResumed() {
    worker.sync { paused = false }
  }

  override func broadcastFinished() {
    // The user stopped the broadcast from Control Center or the system sheet.
    worker.sync { end("local", stopReplayKit: false) }
  }

  private func publish() {
    guard let store, let id, let sender else { return }
    var data = Data(count: 1024)
    let size = data.withUnsafeMutableBytes { bytes in
      kd_broadcast_status(sender, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
    }
    guard size > 0, let snapshot = try? JSONDecoder().decode(
      BroadcastSnapshot.self, from: data.prefix(size)
    ) else {
      return end("castUnreachable", stopReplayKit: true)
    }
    if snapshot.phase == "ended" {
      end(snapshot.reason ?? "castUnreachable", stopReplayKit: true)
    } else if (try? store.update(id: id, snapshot: snapshot)) == false {
      end("local", stopReplayKit: true)
    }
  }

  private func end(_ reason: String, stopReplayKit: Bool) {
    guard !finished else { return }
    finished = true
    timer?.cancel()
    timer = nil
    // Every compression call drains its output callback before returning.
    encoder = nil
    if let sender {
      kd_broadcast_stop(sender)
      self.sender = nil
    }
    if let store, let id {
      _ = try? store.update(id: id, snapshot: BroadcastSnapshot(phase: "ended", reason: reason))
    }
    guard stopReplayKit else { return }
    let message: String
    switch reason {
    case "local", "normal": message = NSLocalizedString("Screen broadcast ended.", comment: "")
    case "castCodeExpired": message = NSLocalizedString("Prepare a new screen broadcast in the app.", comment: "")
    case "castCodeWrong": message = NSLocalizedString("The cast code is incorrect.", comment: "")
    case "castRejected": message = NSLocalizedString("The receiver declined the screen broadcast.", comment: "")
    case "castBusy": message = NSLocalizedString("The receiver is busy.", comment: "")
    case "castPolicyDenied": message = NSLocalizedString("The current policy blocks screen broadcasting.", comment: "")
    case "castUnsupported": message = NSLocalizedString("A compatible screen encoder is unavailable.", comment: "")
    default: message = NSLocalizedString("The cast receiver could not be reached.", comment: "")
    }
    let error = NSError(
      domain: "com.usekube.kubedesk.broadcast", code: 1, userInfo: [NSLocalizedDescriptionKey: message]
    )
    DispatchQueue.main.async { self.finishBroadcastWithError(error) }
  }
}
