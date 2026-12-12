#import "include/KdTexturePlugin.h"
#import <ApplicationServices/ApplicationServices.h>
#import <CoreVideo/CoreVideo.h>
#include <cmath>
#include <dlfcn.h>
#include "../../../../native/kd_texture.h"

@interface KdPixelTexture : NSObject <FlutterTexture> {
  CVPixelBufferPoolRef _pool;
  CVPixelBufferRef _latest;
  uint32_t _width;
  uint32_t _height;
  BOOL _notificationPending;
}
@property(nonatomic) uint64_t submitted;
@property(nonatomic) uint64_t consumed;
- (BOOL)submit:(const uint8_t*)bytes width:(uint32_t)width height:(uint32_t)height stride:(size_t)stride;
- (BOOL)submit:(const uint8_t*)bytes width:(uint32_t)width height:(uint32_t)height
        stride:(size_t)stride guard:(KdTextureSubmissionGuard)guard;
- (BOOL)submitPixelBuffer:(CVPixelBufferRef)buffer;
- (BOOL)submitPixelBuffer:(CVPixelBufferRef)buffer guard:(KdTextureSubmissionGuard)guard;
- (BOOL)queueNotification;
- (void)clearNotification;
@end

@implementation KdPixelTexture
- (BOOL)submit:(const uint8_t*)bytes width:(uint32_t)width height:(uint32_t)height stride:(size_t)stride {
  return [self submit:bytes width:width height:height stride:stride guard:KdTextureSubmissionGuard{}];
}
- (BOOL)submit:(const uint8_t*)bytes width:(uint32_t)width height:(uint32_t)height
        stride:(size_t)stride guard:(KdTextureSubmissionGuard)guard {
  @synchronized(self) {
    if (!_pool || _width != width || _height != height) {
      if (_pool) CVPixelBufferPoolRelease(_pool);
      _pool = nullptr;
      NSDictionary* attributes = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferWidthKey: @(width), (id)kCVPixelBufferHeightKey: @(height),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (id)kCVPixelBufferMetalCompatibilityKey: @YES,
      };
      NSDictionary* poolAttributes = @{(id)kCVPixelBufferPoolMinimumBufferCountKey: @3};
      if (CVPixelBufferPoolCreate(kCFAllocatorDefault, (__bridge CFDictionaryRef)poolAttributes,
                                 (__bridge CFDictionaryRef)attributes, &_pool) != kCVReturnSuccess) return NO;
      _width = width; _height = height;
    }
    CVPixelBufferRef next = nullptr;
    NSDictionary* limit = @{(id)kCVPixelBufferPoolAllocationThresholdKey: @4};
    if (CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, _pool,
          (__bridge CFDictionaryRef)limit, &next) != kCVReturnSuccess) return NO;
    if (CVPixelBufferLockBaseAddress(next, 0) != kCVReturnSuccess) { CVPixelBufferRelease(next); return NO; }
    auto* target = static_cast<uint8_t*>(CVPixelBufferGetBaseAddress(next));
    const size_t targetStride = CVPixelBufferGetBytesPerRow(next);
    for (uint32_t row = 0; row < height; ++row) memcpy(target + row * targetStride, bytes + row * stride, size_t(width) * 4);
    CVPixelBufferUnlockBaseAddress(next, 0);
    if (guard.is_current && !guard.is_current(guard.context)) {
      CVPixelBufferRelease(next);
      return NO;
    }
    if (_latest) CVPixelBufferRelease(_latest);
    _latest = next;
    self.submitted++;
    return YES;
  }
}
- (BOOL)submitPixelBuffer:(CVPixelBufferRef)buffer {
  return [self submitPixelBuffer:buffer guard:KdTextureSubmissionGuard{}];
}
- (BOOL)submitPixelBuffer:(CVPixelBufferRef)buffer guard:(KdTextureSubmissionGuard)guard {
  if (!buffer || CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_32BGRA ||
      !CVPixelBufferGetIOSurface(buffer)) return NO;
  @synchronized(self) {
    if (guard.is_current && !guard.is_current(guard.context)) return NO;
    CVPixelBufferRef next = CVPixelBufferRetain(buffer);
    if (_latest) CVPixelBufferRelease(_latest);
    _latest = next;
    self.submitted++;
    return YES;
  }
}
- (BOOL)queueNotification {
  @synchronized(self) {
    if (_notificationPending) return NO;
    _notificationPending = YES;
    return YES;
  }
}
- (void)clearNotification {
  @synchronized(self) { _notificationPending = NO; }
}
- (CVPixelBufferRef)copyPixelBuffer {
  @synchronized(self) {
    if (!_latest) return nullptr;
    self.consumed++;
    return CVPixelBufferRetain(_latest);
  }
}
- (void)dealloc {
  if (_latest) CVPixelBufferRelease(_latest);
  if (_pool) CVPixelBufferPoolRelease(_pool);
}
@end

@interface KdTexturePlugin ()
@property(nonatomic, strong) id<FlutterTextureRegistry> registry;
@property(nonatomic, strong) NSMutableDictionary<NSNumber*, KdPixelTexture*>* textures;
@property(nonatomic, strong) NSTimer* timer;
@property(nonatomic) void* library;
@property(nonatomic) KdFlutterPoll poll;
@property(nonatomic) KdFlutterShutdown shutdown;
@property(nonatomic, weak) NSView* cursorView;
@property(nonatomic, strong) NSCache<NSDictionary*, NSCursor*>* cursorCache;
@property(nonatomic, strong) NSCursor* activeCursor;
@property(nonatomic, strong) NSTrackingArea* cursorTrackingArea;
@end

static __weak KdTexturePlugin* currentPlugin;

static void NotifyFrame(KdTexturePlugin* plugin, KdPixelTexture* texture, int64_t identifier) {
  if (![texture queueNotification]) return;
  dispatch_async(dispatch_get_main_queue(), ^{
    [texture clearNotification];
    @synchronized(plugin.textures) {
      if (plugin.textures[@(identifier)] == texture) [plugin.registry textureFrameAvailable:identifier];
    }
  });
}

static uint32_t TextureBackend(int64_t identifier, uint64_t*) {
  KdTexturePlugin* plugin = currentPlugin;
  if (!plugin) return KD_TEXTURE_CPU;
  @synchronized(plugin.textures) {
    return plugin.textures[@(identifier)] ? KD_TEXTURE_MACOS : KD_TEXTURE_CPU;
  }
}

static bool SubmitPixelBuffer(int64_t identifier, const void* buffer, KdTextureSubmissionGuard guard) {
  @autoreleasepool {
    KdTexturePlugin* plugin = currentPlugin;
    if (!plugin) return false;
    KdPixelTexture* texture;
    @synchronized(plugin.textures) { texture = plugin.textures[@(identifier)]; }
    if (!texture || ![texture submitPixelBuffer:static_cast<CVPixelBufferRef>(const_cast<void*>(buffer))
                                           guard:guard]) return false;
    NotifyFrame(plugin, texture, identifier);
    return true;
  }
}

int64_t kd_texture_register(void) {
  KdTexturePlugin* plugin = currentPlugin;
  if (!plugin || !NSThread.isMainThread) return -1;
  KdPixelTexture* texture = [[KdPixelTexture alloc] init];
  const int64_t identifier = [plugin.registry registerTexture:texture];
  if (identifier == 0) return -1;
  @synchronized(plugin.textures) { plugin.textures[@(identifier)] = texture; }
  return identifier;
}
static bool SubmitBgra(int64_t identifier, const uint8_t* bytes, size_t length,
                       uint32_t width, uint32_t height, size_t stride, KdTextureSubmissionGuard guard) {
  @autoreleasepool {
  if (!bytes || width == 0 || height == 0 || width > 16384 || height > 16384 ||
      stride < size_t(width) * 4 || stride > SIZE_MAX / height || length < stride * height) return false;
  KdTexturePlugin* plugin = currentPlugin;
  if (!plugin) return false;
  KdPixelTexture* texture;
  @synchronized(plugin.textures) { texture = plugin.textures[@(identifier)]; }
  if (!texture || ![texture submit:bytes width:width height:height stride:stride guard:guard]) return false;
  NotifyFrame(plugin, texture, identifier);
  return true;
  }
}
bool kd_texture_submit_bgra(int64_t identifier, const uint8_t* bytes, size_t length,
                            uint32_t width, uint32_t height, size_t stride) {
  return SubmitBgra(identifier, bytes, length, width, height, stride, {});
}
void kd_texture_unregister(int64_t identifier) {
  KdTexturePlugin* plugin = currentPlugin;
  if (!plugin || !NSThread.isMainThread) return;
  @synchronized(plugin.textures) { [plugin.textures removeObjectForKey:@(identifier)]; }
  [plugin.registry unregisterTexture:identifier];
}

@implementation KdTexturePlugin
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
  KdTexturePlugin* plugin = [[self alloc] init];
  plugin.registry = registrar.textures;
  plugin.textures = [NSMutableDictionary dictionary];
  plugin.cursorView = registrar.view;
  plugin.cursorCache = [[NSCache alloc] init];
  plugin.cursorCache.countLimit = 16;
  plugin.cursorCache.totalCostLimit = 8 * 1024 * 1024;
  FlutterMethodChannel* channel = [FlutterMethodChannel methodChannelWithName:@"kubedesk/texture" binaryMessenger:registrar.messenger];
  [registrar addMethodCallDelegate:plugin channel:channel];
  [registrar addApplicationDelegate:plugin];
}

- (void)applyCursor {
  NSView* view = self.cursorView;
  NSWindow* window = view.window;
  if (!window.isKeyWindow || !self.activeCursor) return;
  const NSPoint point = [view convertPoint:window.mouseLocationOutsideOfEventStream fromView:nil];
  if (NSPointInRect(point, view.visibleRect)) [self.activeCursor set];
}

- (void)cursorUpdate:(NSEvent*)event {
  [self applyCursor];
  // AppKit and the Flutter view can also restore their cursor during this event.
  __weak KdTexturePlugin* owner = self;
  dispatch_async(dispatch_get_main_queue(), ^{ [owner applyCursor]; });
}

- (void)restoreCursor {
  if (self.cursorTrackingArea) {
    [self.cursorView removeTrackingArea:self.cursorTrackingArea];
    self.cursorTrackingArea = nil;
  }
  if (self.activeCursor && NSCursor.currentCursor == self.activeCursor) {
    [NSCursor.arrowCursor set];
  }
  self.activeCursor = nil;
}

- (FlutterError*)setCursor:(id)arguments {
  if (![arguments isKindOfClass:NSDictionary.class]) {
    return [FlutterError errorWithCode:@"invalid_cursor" message:@"Expected a cursor image" details:nil];
  }
  NSDictionary* args = arguments;
  for (NSString* name in @[@"width", @"height", @"hotspotX", @"hotspotY", @"imageScale"]) {
    if (![args[name] isKindOfClass:NSNumber.class]) {
      return [FlutterError errorWithCode:@"invalid_cursor" message:@"Invalid cursor dimensions or hotspot" details:nil];
    }
  }
  const NSInteger width = [args[@"width"] integerValue];
  const NSInteger height = [args[@"height"] integerValue];
  const NSInteger x = [args[@"hotspotX"] integerValue];
  const NSInteger y = [args[@"hotspotY"] integerValue];
  const double scale = [args[@"imageScale"] doubleValue];
  FlutterStandardTypedData* rgba = args[@"rgba"];
  if (width < 1 || height < 1 || width > 1024 || height > 1024 ||
      x < 0 || x >= width || y < 0 || y >= height ||
      !std::isfinite(scale) || scale <= 0 || width / scale > 1024 || height / scale > 1024 ||
      ![rgba isKindOfClass:FlutterStandardTypedData.class] ||
      rgba.type != FlutterStandardDataTypeUInt8 || rgba.data.length != (NSUInteger)(width * height * 4)) {
    return [FlutterError errorWithCode:@"invalid_cursor" message:@"Invalid cursor bitmap" details:nil];
  }
  if (!self.cursorView) {
    return [FlutterError errorWithCode:@"native_cursor" message:@"The cursor view is unavailable" details:nil];
  }
  NSData* data = rgba.data;
  NSDictionary* key = @{
    @"rgba": data, @"width": @(width), @"height": @(height), @"x": @(x), @"y": @(y), @"scale": @(scale)
  };
  NSCursor* cursor = [self.cursorCache objectForKey:key];
  if (!cursor) {
    const auto* pixels = static_cast<const uint8_t*>(data.bytes);
    bool visible = false;
    for (NSUInteger i = 3; i < data.length && !visible; i += 4) visible = pixels[i] != 0;
    if (!visible) {
      [self restoreCursor];
      return nil;
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef colors = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef bitmap = CGImageCreate(width, height, 8, 32, width * 4, colors,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big, provider,
        nullptr, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(colors);
    CGDataProviderRelease(provider);
    if (!bitmap) {
      return [FlutterError errorWithCode:@"native_cursor" message:@"Cannot create cursor bitmap" details:nil];
    }
    NSImage* image = [[NSImage alloc] initWithCGImage:bitmap size:NSMakeSize(width / scale, height / scale)];
    CGImageRelease(bitmap);
    cursor = [[NSCursor alloc] initWithImage:image hotSpot:NSMakePoint(x / scale, y / scale)];
    [self.cursorCache setObject:cursor forKey:key cost:data.length];
  }
  self.activeCursor = cursor;
  if (!self.cursorTrackingArea) {
    self.cursorTrackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingCursorUpdate | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self.cursorView addTrackingArea:self.cursorTrackingArea];
  }
  [self applyCursor];
  return nil;
}

- (void)handleMethodCall:(FlutterMethodCall*)call result:(FlutterResult)result {
  if ([call.method isEqualToString:@"initialize"]) {
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"libkd_flutter.dylib"];
    if (!self.library) {
      self.library = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
      if (!self.library) { result([FlutterError errorWithCode:@"native_library" message:@(dlerror()) details:nil]); return; }
      auto initialize = reinterpret_cast<KdFlutterInitialize>(dlsym(self.library, "kd_flutter_initialize"));
      self.poll = reinterpret_cast<KdFlutterPoll>(dlsym(self.library, "kd_flutter_poll"));
      self.shutdown = reinterpret_cast<KdFlutterShutdown>(dlsym(self.library, "kd_flutter_shutdown"));
      currentPlugin = self;
      const KdTextureCallbacks callbacks = {1, sizeof(KdTextureCallbacks), kd_texture_register, kd_texture_submit_bgra, kd_texture_unregister};
      if (!initialize || !self.poll || !self.shutdown || !initialize(&callbacks)) {
        result([FlutterError errorWithCode:@"native_abi" message:@"The native texture ABI is incompatible" details:nil]); return;
      }
      const auto setSurfaces = reinterpret_cast<KdFlutterSetTextureSurfaceCallbacks>(
          dlsym(self.library, "kd_flutter_set_texture_surface_callbacks"));
      if (setSurfaces) {
        const KdTextureSurfaceCallbacks surfaces = {
          1, sizeof(KdTextureSurfaceCallbacks), nullptr, TextureBackend, SubmitBgra, SubmitPixelBuffer, nullptr,
        };
        setSurfaces(&surfaces);
      }
      __weak KdTexturePlugin* weakSelf = self;
      self.timer = [NSTimer timerWithTimeInterval:0.004 repeats:YES block:^(NSTimer*) { KdTexturePlugin* owner = weakSelf; if (owner.poll) owner.poll(); }];
      [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
    }
    result(path);
  } else if ([call.method isEqualToString:@"setCursor"]) {
    result([self setCursor:call.arguments]);
  } else if ([call.method isEqualToString:@"restoreCursor"]) {
    [self restoreCursor]; result(nil);
  } else if ([call.method isEqualToString:@"permissions"]) {
    result(@{@"applicable": @YES, @"screenRecording": (CGPreflightScreenCaptureAccess() ? @YES : @NO), @"accessibility": (AXIsProcessTrusted() ? @YES : @NO)});
  } else if ([call.method isEqualToString:@"openSettings"]) {
    NSString* pane = [call.arguments isEqual:@"screenRecording"] ? @"Privacy_ScreenCapture" : @"Privacy_Accessibility";
    NSURL* url = [NSURL URLWithString:[@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:pane]];
    [NSWorkspace.sharedWorkspace openURL:url]; result(nil);
  } else if ([call.method isEqualToString:@"diagnostics"]) {
    uint64_t submitted = 0, consumed = 0;
    @synchronized(self.textures) { for (KdPixelTexture* texture in self.textures.allValues) { @synchronized(texture) { submitted += texture.submitted; consumed += texture.consumed; } } }
    result(@{@"textures": @(self.textures.count), @"submitted": @(submitted), @"consumed": @(consumed), @"dartPixelBytes": @0});
  } else { result(FlutterMethodNotImplemented); }
}
- (void)applicationWillTerminate:(NSNotification*)notification {
  [self restoreCursor];
  [self.timer invalidate]; self.timer = nil;
  if (self.shutdown) self.shutdown();
  for (NSNumber* identifier in self.textures.allKeys) [self.registry unregisterTexture:identifier.longLongValue];
  [self.textures removeAllObjects];
  currentPlugin = nil;
  // The engine may still retain generated FFI finalizers; keep the image loaded
  // until process exit instead of unloading code beneath them.
}
@end
