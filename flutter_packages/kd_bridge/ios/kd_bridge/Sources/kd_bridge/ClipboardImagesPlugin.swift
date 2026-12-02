import Flutter
import UIKit

public final class ClipboardImagesPlugin: NSObject, FlutterPlugin {
    private static let pngType = "public.png"
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
    private static let maxPngBytes = 8 * 1024 * 1024

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "com.usekube.kubedesk/clipboard_images",
            binaryMessenger: registrar.messenger()
        )
        registrar.addMethodCallDelegate(ClipboardImagesPlugin(), channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let pasteboard = UIPasteboard.general
        switch call.method {
        case "readPng":
            if pasteboard.contains(pasteboardTypes: [Self.pngType]) {
                guard let data = pasteboard.data(forPasteboardType: Self.pngType) else {
                    result(nil)
                    return
                }
                guard data.count <= Self.maxPngBytes else {
                    result(Self.imageTooLarge)
                    return
                }
                guard let image = UIImage(data: data), data.starts(with: Self.pngSignature) else {
                    result(FlutterError(code: "invalid_image", message: "Could not decode the clipboard image", details: nil))
                    return
                }
                guard Self.fits(image) else {
                    result(Self.imageTooLarge)
                    return
                }
                result(FlutterStandardTypedData(bytes: data))
                return
            }
            guard pasteboard.hasImages, let image = pasteboard.image else {
                result(nil)
                return
            }
            guard Self.fits(image) else {
                result(Self.imageTooLarge)
                return
            }
            guard let data = image.pngData() else {
                result(FlutterError(code: "invalid_image", message: "Could not encode the clipboard image", details: nil))
                return
            }
            result(data.count <= Self.maxPngBytes ? FlutterStandardTypedData(bytes: data) : Self.imageTooLarge)
        case "writePng":
            guard let bytes = call.arguments as? FlutterStandardTypedData,
                  bytes.data.count <= Self.maxPngBytes,
                  bytes.data.starts(with: Self.pngSignature),
                  let image = UIImage(data: bytes.data) else {
                result(FlutterError(code: "invalid_png", message: "Expected PNG bytes within the clipboard size limit", details: nil))
                return
            }
            guard Self.fits(image) else {
                result(Self.imageTooLarge)
                return
            }
            pasteboard.setData(bytes.data, forPasteboardType: Self.pngType)
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private static var imageTooLarge: FlutterError {
        FlutterError(code: "image_too_large", message: "Clipboard image exceeds the size limit", details: nil)
    }

    private static func fits(_ image: UIImage) -> Bool {
        let width = image.size.width * image.scale
        let height = image.size.height * image.scale
        return width > 0 && height > 0 && width <= 16384 && height <= 16384
            && width * height * 4 <= 256 * 1024 * 1024
    }
}
