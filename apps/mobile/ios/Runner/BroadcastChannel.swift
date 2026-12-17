import CoreFoundation
import Flutter
import ReplayKit
import UIKit

final class BroadcastChannel {
  private let channel: FlutterMethodChannel
  private let store = try? BroadcastStore()
  private var timer: Timer?
  private var publishedId: String?
  private var publishedSnapshot: BroadcastSnapshot?

  init(registrar: FlutterPluginRegistrar) {
    channel = FlutterMethodChannel(
      name: "com.usekube.kubedesk/broadcast", binaryMessenger: registrar.messenger()
    )
    registrar.register(BroadcastPickerFactory(), withId: "com.usekube.kubedesk/broadcast_picker")
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      self.handle(call, result: result)
    }
    if let store {
      CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
        { _, observer, _, _, _ in
          guard let observer else { return }
          let relay = Unmanaged<BroadcastChannel>.fromOpaque(observer).takeUnretainedValue()
          DispatchQueue.main.async { [weak relay] in relay?.publish() }
        },
        store.notification.rawValue, nil, .deliverImmediately
      )
    }
    // Recover foreground state after suspension or after an extension is killed.
    let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.publish() }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  deinit {
    timer?.invalidate()
    if let store {
      CFNotificationCenterRemoveObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        Unmanaged.passUnretained(self).toOpaque(), store.notification, nil
      )
    }
  }

  private func json(_ record: BroadcastRecord?) throws -> String? {
    guard let record else { return nil }
    return String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
  }

  private func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    guard let store else {
      return result(FlutterError(
        code: "castUnreachable", message: "The shared broadcast container is unavailable.",
        details: nil
      ))
    }
    let arguments = call.arguments as? [String: Any]
    do {
      switch call.method {
      case "prepare":
        guard let id = arguments?["id"] as? String,
              let configuration = arguments?["configuration"] as? String,
              let metadata = arguments?["metadata"] as? String else {
          throw BroadcastStore.Failure.invalid
        }
        result(try json(store.prepare(id: id, configuration: configuration, metadata: metadata)))
      case "status":
        result(try json(store.status()))
      case "stop":
        guard let id = arguments?["id"] as? String else { throw BroadcastStore.Failure.invalid }
        result(try json(store.stop(id: id)))
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch BroadcastStore.Failure.busy {
      result(FlutterError(code: "castBusy", message: "A screen broadcast is already prepared or running.", details: nil))
    } catch {
      result(FlutterError(code: "castUnreachable", message: "The screen broadcast could not be prepared or updated.", details: nil))
    }
  }

  private func publish() {
    guard UIApplication.shared.applicationState == .active,
          let store, let record = try? store.status(),
          record.id != publishedId || record.snapshot != publishedSnapshot,
          let value = try? json(record) else { return }
    publishedId = record.id
    publishedSnapshot = record.snapshot
    channel.invokeMethod("statusChanged", arguments: value)
  }
}

private final class BroadcastPickerFactory: NSObject, FlutterPlatformViewFactory {
  func create(
    withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?
  ) -> FlutterPlatformView {
    BroadcastPicker(frame: frame)
  }
}

private final class BroadcastPicker: NSObject, FlutterPlatformView {
  private let picker: RPSystemBroadcastPickerView

  init(frame: CGRect) {
    picker = RPSystemBroadcastPickerView(frame: frame)
    picker.preferredExtension =
      Bundle.main.object(forInfoDictionaryKey: "BroadcastExtensionIdentifier") as? String
    picker.showsMicrophoneButton = false
    super.init()
  }

  func view() -> UIView { picker }
}
