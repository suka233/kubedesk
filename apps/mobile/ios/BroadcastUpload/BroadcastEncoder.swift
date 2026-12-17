import Accelerate
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import VideoToolbox

final class BroadcastEncoder {
  enum Failure: Error { case unavailable }
  static let framesPerSecond: Int32 = 15
  private static let longestEdge = 640
  private static let maxPacket = 512 * 1024

  private let codec: CMVideoCodecType
  private let sender: OpaquePointer
  private let transfer: ((CVPixelBuffer, CVPixelBuffer) throws -> Void)?
  private lazy var legacyContext = CIContext(options: [.cacheIntermediates: false])
  private var compression: VTCompressionSession?
  private var scaled: CVPixelBuffer?
  private var rotated: CVPixelBuffer?
  private var dimensions = (0, 0)
  private var lastOrientation: CGImagePropertyOrientation?

  init(codec: UInt32, sender: OpaquePointer) throws {
    self.codec = codec == UInt32(KD_BROADCAST_HEVC) ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
    self.sender = sender
    if #available(iOS 16.0, *) {
      let transfer = try PixelTransfer()
      self.transfer = transfer.copy
    } else {
      transfer = nil
    }
  }

  deinit {
    if let compression { VTCompressionSessionInvalidate(compression) }
  }

  static func availableCodecs() -> UInt32 {
    let formats = [
      (UInt32(KD_BROADCAST_H264), kCMVideoCodecType_H264),
      (UInt32(KD_BROADCAST_HEVC), kCMVideoCodecType_HEVC),
    ]
    return formats.reduce(0) { codecs, format in
      guard let session = try? createSession(codec: format.1, width: 320, height: 240) else {
        return codecs
      }
      VTCompressionSessionInvalidate(session)
      return codecs | format.0
    }
  }

  private static func createSession(
    codec: CMVideoCodecType, width: Int32, height: Int32
  ) throws -> VTCompressionSession {
    var session: VTCompressionSession?
    var specification: CFDictionary?
    if #available(iOS 17.4, *) {
      specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        as CFDictionary
    }
    let created = VTCompressionSessionCreate(
      allocator: nil, width: width, height: height, codecType: codec,
      encoderSpecification: specification,
      imageBufferAttributes: nil,
      compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
      compressionSessionOut: &session
    )
    guard created == noErr, let session else { throw Failure.unavailable }
    return session
  }

  private static func makeSession(
    codec: CMVideoCodecType, width: Int32, height: Int32
  ) throws -> VTCompressionSession {
    let session = try createSession(codec: codec, width: width, height: height)
    let profile = codec == kCMVideoCodecType_HEVC
      ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_Baseline_AutoLevel
    let settings = [
      kVTCompressionPropertyKey_RealTime: true,
      kVTCompressionPropertyKey_AllowFrameReordering: false,
      kVTCompressionPropertyKey_ExpectedFrameRate: framesPerSecond,
      kVTCompressionPropertyKey_AverageBitRate: 2_500_000,
      kVTCompressionPropertyKey_MaxKeyFrameInterval: framesPerSecond * 2,
      kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2,
      kVTCompressionPropertyKey_ProfileLevel: profile,
    ] as CFDictionary
    if codec == kCMVideoCodecType_H264 {
      VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 1 as CFNumber)
    }
    guard VTSessionSetProperties(session, propertyDictionary: settings) == noErr,
          VTCompressionSessionPrepareToEncodeFrames(session) == noErr else {
      VTCompressionSessionInvalidate(session)
      throw Failure.unavailable
    }
    return session
  }

  func submit(
    _ source: CVPixelBuffer, orientation: CGImagePropertyOrientation, pts: UInt64
  ) throws {
    let prepared = try pixels(source, orientation: orientation)
    let size = (CVPixelBufferGetWidth(prepared), CVPixelBufferGetHeight(prepared))
    if dimensions != size || compression == nil {
      if let compression { VTCompressionSessionInvalidate(compression) }
      compression = nil
      compression = try Self.makeSession(codec: codec, width: Int32(size.0), height: Int32(size.1))
      dimensions = size
      lastOrientation = nil
    }
    guard let compression else { throw Failure.unavailable }
    let requested = kd_broadcast_take_keyframe(sender)
    let force = requested || lastOrientation != orientation
    lastOrientation = orientation
    let properties = force ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
    let timestamp = CMTime(value: Int64(pts), timescale: 1_000_000)
    let status = VTCompressionSessionEncodeFrame(
      compression, imageBuffer: prepared, presentationTimeStamp: timestamp,
      duration: CMTime(value: 1, timescale: Self.framesPerSecond), frameProperties: properties,
      infoFlagsOut: nil
    ) { [codec, sender] status, _, sample in
      guard status == noErr, let sample,
            let (packet, keyframe) = Self.annexB(sample, codec: codec) else { return }
      packet.withUnsafeBytes { bytes in
        _ = kd_broadcast_video(
          sender, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
          UInt32(size.0), UInt32(size.1), pts, keyframe
        )
      }
    }
    guard status == noErr,
          VTCompressionSessionCompleteFrames(compression, untilPresentationTimeStamp: timestamp) == noErr else {
      throw Failure.unavailable
    }
  }

  private func pixels(
    _ source: CVPixelBuffer, orientation: CGImagePropertyOrientation
  ) throws -> CVPixelBuffer {
    let width = CVPixelBufferGetWidth(source)
    let height = CVPixelBufferGetHeight(source)
    guard width > 0, height > 0 else { throw Failure.unavailable }
    let scale = min(1, Double(Self.longestEdge) / Double(max(width, height)))
    guard let transfer else { return try legacyPixels(source, orientation: orientation, scale: scale) }
    let w = max(2, Int(Double(width) * scale) & ~1)
    let h = max(2, Int(Double(height) * scale) & ~1)
    let base = try Self.buffer(&scaled, width: w, height: h)
    try transfer(source, base)

    let turn: Int
    let mirrored: Bool
    switch orientation {
    case .up:
      rotated = nil
      return base
    case .down: (turn, mirrored) = (kRotate180DegreesClockwise, false)
    case .left: (turn, mirrored) = (kRotate270DegreesClockwise, false)
    case .right: (turn, mirrored) = (kRotate90DegreesClockwise, false)
    case .upMirrored: (turn, mirrored) = (kRotate0DegreesClockwise, true)
    case .downMirrored: (turn, mirrored) = (kRotate180DegreesClockwise, true)
    case .leftMirrored: (turn, mirrored) = (kRotate90DegreesClockwise, true)
    case .rightMirrored: (turn, mirrored) = (kRotate270DegreesClockwise, true)
    @unknown default:
      return base
    }
    let swapAxes = turn == kRotate90DegreesClockwise || turn == kRotate270DegreesClockwise
    let upright = try Self.buffer(&rotated, width: swapAxes ? h : w, height: swapAxes ? w : h)
    try Self.rotate(base, into: upright, turn: UInt8(turn), mirrored: mirrored)
    return upright
  }

  private static func buffer(
    _ buffer: inout CVPixelBuffer?, width: Int, height: Int,
    format: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
  ) throws -> CVPixelBuffer {
    if let buffer, CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height {
      return buffer
    }
    buffer = nil
    let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
    guard CVPixelBufferCreate(
      nil, width, height, format, attributes, &buffer
    ) == kCVReturnSuccess, let buffer else { throw Failure.unavailable }
    return buffer
  }

  private func legacyPixels(
    _ source: CVPixelBuffer, orientation: CGImagePropertyOrientation, scale: Double
  ) throws -> CVPixelBuffer {
    let image = CIImage(cvPixelBuffer: source).oriented(orientation)
    let extent = image.extent
    let width = max(2, Int(extent.width * scale) & ~1)
    let height = max(2, Int(extent.height * scale) & ~1)
    let normalized = image
      .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
      .transformed(by: CGAffineTransform(
        scaleX: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height
      ))
    let output = try Self.buffer(&scaled, width: width, height: height, format: kCVPixelFormatType_32BGRA)
    legacyContext.render(
      normalized, to: output, bounds: CGRect(x: 0, y: 0, width: width, height: height),
      colorSpace: CGColorSpaceCreateDeviceRGB()
    )
    return output
  }

  private static func plane(_ buffer: CVPixelBuffer, _ index: Int) -> vImage_Buffer {
    vImage_Buffer(
      data: CVPixelBufferGetBaseAddressOfPlane(buffer, index),
      height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(buffer, index)),
      width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(buffer, index)),
      rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, index)
    )
  }

  private static func rotate(
    _ source: CVPixelBuffer, into destination: CVPixelBuffer, turn: UInt8, mirrored: Bool
  ) throws {
    guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else {
      throw Failure.unavailable
    }
    defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
    guard CVPixelBufferLockBaseAddress(destination, []) == kCVReturnSuccess else {
      throw Failure.unavailable
    }
    defer { CVPixelBufferUnlockBaseAddress(destination, []) }
    var luma = plane(source, 0), chroma = plane(source, 1)
    var outLuma = plane(destination, 0), outChroma = plane(destination, 1)
    let flags = vImage_Flags(kvImageNoFlags)
    // Each interleaved CbCr pair is rotated as one 16-bit sample.
    guard vImageRotate90_Planar8(&luma, &outLuma, turn, 0, flags) == kvImageNoError,
          vImageRotate90_Planar16U(&chroma, &outChroma, turn, 0, flags) == kvImageNoError else {
      throw Failure.unavailable
    }
    if mirrored {
      mirror(outLuma, as: UInt8.self)
      mirror(outChroma, as: UInt16.self)
    }
  }

  private static func mirror<T>(_ plane: vImage_Buffer, as type: T.Type) {
    for row in 0..<Int(plane.height) {
      let pixels = plane.data.advanced(by: row * plane.rowBytes).assumingMemoryBound(to: type)
      var line = UnsafeMutableBufferPointer(start: pixels, count: Int(plane.width))
      line.reverse()
    }
  }

  private static func annexB(
    _ sample: CMSampleBuffer, codec: CMVideoCodecType
  ) -> (Data, Bool)? {
    guard let block = CMSampleBufferGetDataBuffer(sample),
          let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
    let length = CMBlockBufferGetDataLength(block)
    guard length > 0, length <= maxPacket else { return nil }
    var input = Data(count: length)
    let copied = input.withUnsafeMutableBytes { bytes in
      CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
    }
    guard copied == noErr else { return nil }

    let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
      as? [[String: Any]]
    let keyframe = attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true
    let parameterSet = codec == kCMVideoCodecType_HEVC
      ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex
      : CMVideoFormatDescriptionGetH264ParameterSetAtIndex
    var count = 0
    var prefix: Int32 = 0
    guard parameterSet(format, 0, nil, nil, &count, &prefix) == noErr,
          (1...4).contains(prefix) else { return nil }
    let startCode: [UInt8] = [0, 0, 0, 1]
    var output = Data()
    if keyframe {
      for index in 0..<count {
        var bytes: UnsafePointer<UInt8>?
        var size = 0
        guard parameterSet(format, index, &bytes, &size, nil, nil) == noErr,
              let bytes else { return nil }
        output.append(contentsOf: startCode)
        output.append(bytes, count: size)
      }
    }
    return input.withUnsafeBytes { raw in
      let bytes = raw.bindMemory(to: UInt8.self)
      var offset = 0
      while offset < bytes.count {
        let end = offset + Int(prefix)
        guard end <= bytes.count else { return nil }
        let size = bytes[offset..<end].reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= bytes.count - end,
              output.count + startCode.count + size <= maxPacket else { return nil }
        output.append(contentsOf: startCode)
        output.append(contentsOf: bytes[end..<end + size])
        offset = end + size
      }
      return (output, keyframe)
    }
  }
}

@available(iOS 16.0, *)
private final class PixelTransfer {
  private let session: VTPixelTransferSession

  init() throws {
    var session: VTPixelTransferSession?
    guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr,
          let session else { throw BroadcastEncoder.Failure.unavailable }
    self.session = session
  }

  deinit { VTPixelTransferSessionInvalidate(session) }

  func copy(_ source: CVPixelBuffer, _ destination: CVPixelBuffer) throws {
    guard VTPixelTransferSessionTransferImage(session, from: source, to: destination) == noErr else {
      throw BroadcastEncoder.Failure.unavailable
    }
  }
}
