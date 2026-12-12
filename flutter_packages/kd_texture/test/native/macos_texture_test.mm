#include "../../macos/kd_texture/Sources/kd_texture/KdTexturePlugin.mm"

#include <cassert>

static CVPixelBufferRef MakeBuffer(bool iosurface) {
  NSDictionary* attributes = iosurface ? @{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}} : nil;
  CVPixelBufferRef result = nullptr;
  assert(CVPixelBufferCreate(kCFAllocatorDefault, 2, 2, kCVPixelFormatType_32BGRA,
                             (__bridge CFDictionaryRef)attributes, &result) == kCVReturnSuccess);
  return result;
}

int main() {
  @autoreleasepool {
    KdPixelTexture* texture = [[KdPixelTexture alloc] init];
    CVPixelBufferRef first = MakeBuffer(true);
    assert([texture submitPixelBuffer:first]);
    CVPixelBufferRelease(first);
    CVPixelBufferRef inFlight = [texture copyPixelBuffer];
    assert(inFlight == first);

    CVPixelBufferRef last = MakeBuffer(true);
    assert([texture submitPixelBuffer:last]);
    CVPixelBufferRelease(last);
    CVPixelBufferRef invalid = MakeBuffer(false);
    assert(![texture submitPixelBuffer:invalid]);
    CVPixelBufferRelease(invalid);
    CVPixelBufferRef newest = [texture copyPixelBuffer];
    assert(newest == last);
    assert(CVPixelBufferGetIOSurface(inFlight) != nullptr);
    CVPixelBufferRelease(inFlight);
    CVPixelBufferRelease(newest);

    assert([texture queueNotification]);
    assert(![texture queueNotification]);
    [texture clearNotification];
    assert([texture queueNotification]);

    const uint8_t pixels[16] = {};
    const KdTextureSubmissionGuard stale = {[](const void*) { return false; }, nullptr};
    assert(![texture submit:pixels width:2 height:2 stride:8 guard:stale]);
    CVPixelBufferRef stillNewest = [texture copyPixelBuffer];
    assert(stillNewest == last);
    CVPixelBufferRelease(stillNewest);
    assert([texture submit:pixels width:2 height:2 stride:8]);
    CVPixelBufferRef cpu = [texture copyPixelBuffer];
    assert(cpu && cpu != last);
    assert(texture.submitted == 3);
    assert(texture.consumed == 4);
    CVPixelBufferRelease(cpu);
  }
}
