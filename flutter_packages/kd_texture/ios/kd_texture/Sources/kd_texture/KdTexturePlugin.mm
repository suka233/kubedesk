#import "include/KdTexturePlugin.h"
#import <UIKit/UIKit.h>
#import <CoreVideo/CoreVideo.h>
#include <dlfcn.h>
#include "../../../../native/kd_texture.h"

@interface KdPixelTexture : NSObject <FlutterTexture> {
  CVPixelBufferPoolRef _pool;
  CVPixelBufferRef _latest;
  uint32_t _width;
  uint32_t _height;
}
@property(nonatomic) uint64_t submitted;
@property(nonatomic) uint64_t consumed;
- (BOOL)submit:(const uint8_t*)bytes width:(uint32_t)width height:(uint32_t)height stride:(size_t)stride;
@end

@implementation KdPixelTexture
- (BOOL)submit:(const uint8_t*)bytes width:(uint32_t)width height:(uint32_t)height stride:(size_t)stride {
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
    if (_latest) CVPixelBufferRelease(_latest);
    _latest = next;
    self.submitted++;
    return YES;
  }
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
@end

static __weak KdTexturePlugin* currentPlugin;

int64_t kd_texture_register(void) {
  KdTexturePlugin* plugin = currentPlugin;
  if (!plugin || !NSThread.isMainThread) return -1;
  KdPixelTexture* texture = [[KdPixelTexture alloc] init];
  const int64_t identifier = [plugin.registry registerTexture:texture];
  if (identifier < 0) return -1;
  @synchronized(plugin.textures) { plugin.textures[@(identifier)] = texture; }
  return identifier;
}
bool kd_texture_submit_bgra(int64_t identifier, const uint8_t* bytes, size_t length,
                            uint32_t width, uint32_t height, size_t stride) {
  @autoreleasepool {
  if (!bytes || width == 0 || height == 0 || width > 16384 || height > 16384 ||
      stride < size_t(width) * 4 || stride > SIZE_MAX / height || length < stride * height) return false;
  KdTexturePlugin* plugin = currentPlugin;
  if (!plugin) return false;
  KdPixelTexture* texture;
  @synchronized(plugin.textures) { texture = plugin.textures[@(identifier)]; }
  if (!texture || ![texture submit:bytes width:width height:height stride:stride]) return false;
  dispatch_async(dispatch_get_main_queue(), ^{
    @synchronized(plugin.textures) {
      if (plugin.textures[@(identifier)] == texture) [plugin.registry textureFrameAvailable:identifier];
    }
  });
  return true;
  }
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
  FlutterMethodChannel* channel = [FlutterMethodChannel methodChannelWithName:@"kubedesk/texture" binaryMessenger:registrar.messenger];
  [registrar addMethodCallDelegate:plugin channel:channel];
  [NSNotificationCenter.defaultCenter addObserver:plugin selector:@selector(applicationWillTerminate:) name:UIApplicationWillTerminateNotification object:nil];
}
- (void)handleMethodCall:(FlutterMethodCall*)call result:(FlutterResult)result {
  if ([call.method isEqualToString:@"initialize"]) {
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"KdCore.framework/KdCore"];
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
      __weak KdTexturePlugin* weakSelf = self;
      self.timer = [NSTimer timerWithTimeInterval:0.004 repeats:YES block:^(NSTimer*) { KdTexturePlugin* owner = weakSelf; if (owner.poll) owner.poll(); }];
      [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
    }
    result(path);
  } else if ([call.method isEqualToString:@"dataDirectory"]) {
    NSURL* directory = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    result(directory.path);
  } else if ([call.method isEqualToString:@"permissions"]) {
    result(@{@"applicable": @NO, @"screenRecording": @NO, @"accessibility": @NO});
  } else if ([call.method isEqualToString:@"openSettings"]) {
    result([FlutterError errorWithCode:@"unsupported" message:@"This build supports controller mode" details:nil]);
  } else if ([call.method isEqualToString:@"diagnostics"]) {
    uint64_t submitted = 0, consumed = 0;
    @synchronized(self.textures) { for (KdPixelTexture* texture in self.textures.allValues) { @synchronized(texture) { submitted += texture.submitted; consumed += texture.consumed; } } }
    result(@{@"textures": @(self.textures.count), @"submitted": @(submitted), @"consumed": @(consumed), @"dartPixelBytes": @0});
  } else { result(FlutterMethodNotImplemented); }
}
- (void)applicationWillTerminate:(NSNotification*)notification {
  (void)notification;
  [self.timer invalidate]; self.timer = nil;
  if (self.shutdown) self.shutdown();
  for (NSNumber* identifier in self.textures.allKeys) [self.registry unregisterTexture:identifier.longLongValue];
  [self.textures removeAllObjects];
  currentPlugin = nil;
  [NSNotificationCenter.defaultCenter removeObserver:self];
  // The engine may still retain generated FFI finalizers; keep the image loaded
  // until process exit instead of unloading code beneath them.
}
@end
