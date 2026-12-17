#include "MobileVideoDecoder.h"

#import <VideoToolbox/VideoToolbox.h>
#include <algorithm>
#include <array>
#include <mutex>
#include <utility>
#include <vector>

namespace {
struct Decoder {
  Decoder(int64_t texture, uint64_t generation, uint32_t width, uint32_t height)
      : texture(texture), generation(generation), width(width), height(height) {}

  ~Decoder() {
    KdUnbindVideoDecoder(texture, generation);
    if (session) {
      VTDecompressionSessionInvalidate(session);
      CFRelease(session);
    }
    if (format) CFRelease(format);
    if (buffer) CVPixelBufferRelease(buffer);
  }

  const int64_t texture;
  const uint64_t generation;
  const uint32_t width;
  const uint32_t height;
  CMVideoFormatDescriptionRef format = nullptr;
  VTDecompressionSessionRef session = nullptr;
  std::array<std::vector<uint8_t>, 2> parameters;
  std::mutex mutex;
  CVPixelBufferRef buffer = nullptr;
  OSStatus output_status = noErr;
  int64_t buffer_pts = -1;
  int64_t presented_pts = -1;
};

void decoded(void* context, void*, OSStatus status, VTDecodeInfoFlags, CVImageBufferRef image,
             CMTime timestamp, CMTime) {
  auto& decoder = *static_cast<Decoder*>(context);
  std::lock_guard<std::mutex> lock(decoder.mutex);
  if (status != noErr) {
    decoder.output_status = status;
  } else if (image && CMTIME_IS_NUMERIC(timestamp)) {
    const auto pts = CMTimeConvertScale(timestamp, 1000000, kCMTimeRoundingMethod_Default).value;
    if (pts <= std::max(decoder.buffer_pts, decoder.presented_pts)) return;
    if (decoder.buffer) CVPixelBufferRelease(decoder.buffer);
    decoder.buffer = CVPixelBufferRetain(image);
    decoder.buffer_pts = pts;
  }
}

bool configure(Decoder& decoder) {
  const auto& sets = decoder.parameters;
  if (sets[0].empty() || sets[1].empty()) return false;
  const uint8_t* const units[] = {sets[0].data(), sets[1].data()};
  const size_t sizes[] = {sets[0].size(), sets[1].size()};
  CMVideoFormatDescriptionRef format = nullptr;
  if (CMVideoFormatDescriptionCreateFromH264ParameterSets(
          kCFAllocatorDefault, 2, units, sizes, 4, &format) != noErr) return false;
  const auto dimensions = CMVideoFormatDescriptionGetDimensions(format);
  if (dimensions.width <= 0 || dimensions.height <= 0 ||
      uint32_t(dimensions.width) > decoder.width + 16 || uint32_t(dimensions.height) > decoder.height + 16) {
    CFRelease(format);
    return false;
  }
  NSDictionary* specification = nil;
  if (@available(iOS 17, *)) {
    specification = @{(__bridge id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES};
  }
  NSDictionary* attributes = @{
    (__bridge id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
    (__bridge id)kCVPixelBufferIOSurfacePropertiesKey: @{},
    (__bridge id)kCVPixelBufferMetalCompatibilityKey: @YES,
  };
  VTDecompressionOutputCallbackRecord callback = {decoded, &decoder};
  VTDecompressionSessionRef session = nullptr;
  const auto status = VTDecompressionSessionCreate(
      kCFAllocatorDefault, format, (__bridge CFDictionaryRef)specification,
      (__bridge CFDictionaryRef)attributes, &callback, &session);
  if (status != noErr) {
    CFRelease(format);
    return false;
  }
  VTSessionSetProperty(session, kVTDecompressionPropertyKey_RealTime, kCFBooleanTrue);
  if (decoder.session) {
    VTDecompressionSessionInvalidate(decoder.session);
    CFRelease(decoder.session);
    CFRelease(decoder.format);
  }
  decoder.format = format;
  decoder.session = session;
  return true;
}

std::pair<size_t, size_t> start_code(const uint8_t* bytes, size_t length, size_t from) {
  for (size_t index = from; index + 2 < length; ++index) {
    if (bytes[index] != 0 || bytes[index + 1] != 0) continue;
    if (bytes[index + 2] == 1) return {index, index + 3};
    if (index + 3 < length && bytes[index + 2] == 0 && bytes[index + 3] == 1) {
      return {index, index + 4};
    }
  }
  return {length, length};
}

bool submit(Decoder& decoder, const uint8_t* bytes, size_t length, int64_t pts) {
  if (length == 0 || length > 16 * 1024 * 1024) return false;
  std::vector<uint8_t> sample;
  sample.reserve(length);
  bool changed = false, picture = false;
  for (size_t begin = start_code(bytes, length, 0).second; begin < length;) {
    const auto [end, next] = start_code(bytes, length, begin);
    if (begin == end) return false;
    const auto size = end - begin;
    const int type = bytes[begin] & 31;
    if (type == 7 || type == 8) {
      if (size > 65536) return false;
      auto& set = decoder.parameters[type - 7];
      if (!std::equal(set.begin(), set.end(), bytes + begin, bytes + end)) {
        set.assign(bytes + begin, bytes + end);
        changed = true;
      }
    } else {
      picture |= type >= 1 && type <= 5;
      for (int shift : {24, 16, 8, 0}) sample.push_back(uint8_t(size >> shift));
      sample.insert(sample.end(), bytes + begin, bytes + end);
    }
    begin = next;
  }
  if (!picture) return false;
  if ((!decoder.session || changed) && !configure(decoder)) return false;
  CMBlockBufferRef block = nullptr;
  if (CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, nullptr, sample.size(),
          kCFAllocatorDefault, nullptr, 0, sample.size(), 0, &block) != noErr) return false;
  CMSampleBufferRef buffer = nullptr;
  const CMSampleTimingInfo time = {kCMTimeInvalid, CMTimeMake(pts, 1000000), kCMTimeInvalid};
  const size_t size = sample.size();
  const bool ready = CMBlockBufferReplaceDataBytes(sample.data(), block, 0, size) == noErr &&
      CMSampleBufferCreateReady(kCFAllocatorDefault, block, decoder.format, 1, 1, &time, 1, &size, &buffer) == noErr;
  CFRelease(block);
  if (!ready) return false;
  // No temporal processing or display-time scheduling. Reference frames remain
  // in the decoder as required by the bitstream.
  const auto status = VTDecompressionSessionDecodeFrame(decoder.session, buffer, 0, nullptr, nullptr);
  CFRelease(buffer);
  return status == noErr;
}

void* open_decoder(int64_t texture, uint32_t format, uint32_t width, uint32_t height) {
  if (format != KD_MOBILE_H264 || !VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)) return nullptr;
  const auto generation = KdBindVideoDecoder(texture);
  return generation != 0 ? new Decoder(texture, generation, width, height) : nullptr;
}

int32_t decode_surface(void* handle, const uint8_t* bytes, size_t length, int64_t pts,
                       int64_t* presented_pts) {
  @autoreleasepool {
    auto& decoder = *static_cast<Decoder*>(handle);
    if (bytes && !submit(decoder, bytes, length, pts)) {
      KdUnbindVideoDecoder(decoder.texture, decoder.generation);
      return -1;
    }
    std::lock_guard<std::mutex> lock(decoder.mutex);
    if (decoder.output_status != noErr) return -1;
    if (!decoder.buffer) return 0;
    auto buffer = std::exchange(decoder.buffer, nullptr);
    const bool posted = CVPixelBufferGetWidth(buffer) == decoder.width &&
        CVPixelBufferGetHeight(buffer) == decoder.height &&
        KdSubmitVideoBuffer(decoder.texture, decoder.generation, buffer);
    CVPixelBufferRelease(buffer);
    if (!posted) return -1;
    decoder.presented_pts = decoder.buffer_pts;
    *presented_pts = decoder.presented_pts;
    return 1;
  }
}
}

KdMobileDecoderCallbacks KdVideoToolboxCallbacks() {
  return {1, sizeof(KdMobileDecoderCallbacks), open_decoder, decode_surface,
          [](void* handle) { delete static_cast<Decoder*>(handle); }};
}
