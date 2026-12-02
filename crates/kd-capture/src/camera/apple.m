#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <stdbool.h>

typedef void (*AddDevice)(void *, const char *, const char *, uint32_t, uint32_t);
typedef void (*OnFrame)(void *, const uint8_t *, size_t, uint32_t, uint32_t, size_t);
typedef void (*OnError)(void *, int32_t);

enum {
    CameraPermissionDenied = 1,
    CameraBusy = 2,
    CameraNotFound = 3,
    CameraFailed = 4,
};

static int32_t statusForError(NSError *error) {
    if ([AVFoundationErrorDomain isEqualToString:error.domain]) {
        switch (error.code) {
            case AVErrorApplicationIsNotAuthorized:
            case AVErrorApplicationIsNotAuthorizedToUseDevice:
                return CameraPermissionDenied;
            case AVErrorDeviceAlreadyUsedByAnotherSession:
            case AVErrorDeviceInUseByAnotherApplication:
            case AVErrorDeviceLockedForConfigurationByAnotherProcess:
                return CameraBusy;
            case AVErrorDeviceWasDisconnected:
            case AVErrorDeviceNotConnected:
                return CameraNotFound;
        }
    }
    return CameraFailed;
}

static AVCaptureDeviceDiscoverySession *videoDevices(void) {
    NSArray<AVCaptureDeviceType> *types;
    // A runtime version check instead of the compiler's availability built-in:
    // Rust links without the compiler runtime that the built-in calls into.
    NSOperatingSystemVersion sonoma = {14, 0, 0};
    if ([NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:sonoma]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability-new"
        types = @[AVCaptureDeviceTypeBuiltInWideAngleCamera, AVCaptureDeviceTypeExternal,
                  AVCaptureDeviceTypeContinuityCamera];
#pragma clang diagnostic pop
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        types = @[AVCaptureDeviceTypeBuiltInWideAngleCamera, AVCaptureDeviceTypeExternalUnknown];
#pragma clang diagnostic pop
    }
    return [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:types
        mediaType:AVMediaTypeVideo position:AVCaptureDevicePositionUnspecified];
}

void kd_camera_list(void *context, AddDevice add) {
    @autoreleasepool {
        for (AVCaptureDevice *device in videoDevices().devices) {
            add(context, device.uniqueID.UTF8String, device.localizedName.UTF8String, 0, 0);
            for (AVCaptureDeviceFormat *format in device.formats) {
                CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(format.formatDescription);
                if (size.width > 0 && size.height > 0) {
                    add(context, device.uniqueID.UTF8String, device.localizedName.UTF8String,
                        (uint32_t)size.width, (uint32_t)size.height);
                }
            }
        }
    }
}

void kd_camera_authorize(void *context, void (*reply)(void *, bool)) {
    @autoreleasepool {
        // Detached command-line executables may have no usage description.
        if (![NSBundle.mainBundle objectForInfoDictionaryKey:@"NSCameraUsageDescription"]) {
            reply(context, false);
            return;
        }
        switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]) {
            case AVAuthorizationStatusAuthorized:
                reply(context, true);
                break;
            case AVAuthorizationStatusNotDetermined:
                [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL allowed) {
                    reply(context, allowed);
                }];
                break;
            default:
                reply(context, false);
                break;
        }
    }
}

@interface KDCameraCapture : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property(nonatomic, strong) AVCaptureSession *session;
@property(nonatomic, strong) AVCaptureVideoDataOutput *output;
@property(nonatomic, strong) dispatch_queue_t callbacks;
@property(nonatomic, strong) NSArray *observers;
@property(nonatomic) void *context;
@property(nonatomic) OnFrame frame;
@property(nonatomic) OnError error;
- (void)observe:(AVCaptureDevice *)device;
- (void)close;
@end

@implementation KDCameraCapture
- (void)captureOutput:(AVCaptureOutput *)output
        didOutputSampleBuffer:(CMSampleBufferRef)sample fromConnection:(AVCaptureConnection *)connection {
    (void)output;
    (void)connection;
    if (!self.context) {
        return;
    }
    CVPixelBufferRef buffer = CMSampleBufferGetImageBuffer(sample);
    if (!buffer || CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return;
    }
    self.frame(self.context, CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetDataSize(buffer),
               (uint32_t)CVPixelBufferGetWidth(buffer), (uint32_t)CVPixelBufferGetHeight(buffer),
               CVPixelBufferGetBytesPerRow(buffer));
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
}

- (void)observe:(AVCaptureDevice *)device {
    __weak KDCameraCapture *weakCapture = self;
    void (^report)(int32_t) = ^(int32_t status) {
        KDCameraCapture *capture = weakCapture;
        if (capture) {
            dispatch_async(capture.callbacks, ^{
                if (capture.context) {
                    capture.error(capture.context, status);
                }
            });
        }
    };
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    id failed = [center addObserverForName:AVCaptureSessionRuntimeErrorNotification
        object:self.session queue:nil usingBlock:^(NSNotification *note) {
            report(statusForError(note.userInfo[AVCaptureSessionErrorKey]));
        }];
    id disconnected = [center addObserverForName:AVCaptureDeviceWasDisconnectedNotification
        object:device queue:nil usingBlock:^(__unused NSNotification *note) {
            report(CameraNotFound);
        }];
    id interrupted = [center addObserverForName:AVCaptureSessionWasInterruptedNotification
        object:self.session queue:nil usingBlock:^(__unused NSNotification *note) {
            report(device.isInUseByAnotherApplication ? CameraBusy : CameraFailed);
        }];
    self.observers = @[failed, disconnected, interrupted];
}

- (void)close {
    dispatch_sync(self.callbacks, ^{ self.context = NULL; });
    [self.output setSampleBufferDelegate:nil queue:NULL];
    for (id observer in self.observers) {
        [NSNotificationCenter.defaultCenter removeObserver:observer];
    }
    [self.session stopRunning];
}
@end

static AVCaptureDeviceFormat *selectFormat(AVCaptureDevice *device, CMTime *duration) {
    AVCaptureDeviceFormat *best = nil;
    int32_t bestArea = 0;
    for (AVCaptureDeviceFormat *format in device.formats) {
        CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(format.formatDescription);
        if (size.width <= 0 || size.height <= 0 || size.width > 1280 || size.height > 720) {
            continue;
        }
        int32_t area = size.width * size.height;
        for (AVFrameRateRange *range in format.videoSupportedFrameRateRanges) {
            CMTime frame = CMTimeMaximum(range.minFrameDuration, CMTimeMake(1, 30));
            if (CMTimeCompare(frame, range.maxFrameDuration) <= 0 &&
                CMTimeCompare(frame, CMTimeMake(1001, 15000)) <= 0 &&
                (area > bestArea || (area == bestArea && CMTimeCompare(frame, *duration) < 0))) {
                best = format;
                bestArea = area;
                *duration = frame;
            }
        }
    }
    return best;
}

void *kd_camera_open(const char *uid, void *context, OnFrame frame, OnError error, int32_t *status) {
    @autoreleasepool {
        AVCaptureDevice *device = [AVCaptureDevice deviceWithUniqueID:[NSString stringWithUTF8String:uid]];
        if (!device.isConnected) {
            *status = CameraNotFound;
            return NULL;
        }
        if (device.isInUseByAnotherApplication) {
            *status = CameraBusy;
            return NULL;
        }
        CMTime duration = kCMTimeInvalid;
        AVCaptureDeviceFormat *format = selectFormat(device, &duration);
        *status = CameraFailed;
        if (!format) {
            return NULL;
        }
        NSError *failure = nil;
        AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&failure];
        if (!input || ![device lockForConfiguration:&failure]) {
            *status = statusForError(failure);
            return NULL;
        }
        AVCaptureSession *session = [[AVCaptureSession alloc] init];
        AVCaptureVideoDataOutput *output = [[AVCaptureVideoDataOutput alloc] init];
        [session beginConfiguration];
        if (![session canAddInput:input]) {
            [session commitConfiguration];
            [device unlockForConfiguration];
            return NULL;
        }
        [session addInput:input];
        if (![session canAddOutput:output]) {
            [session commitConfiguration];
            [device unlockForConfiguration];
            return NULL;
        }
        output.videoSettings = @{(NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)};
        output.alwaysDiscardsLateVideoFrames = YES;
        [session addOutput:output];
        device.activeFormat = format;
        device.activeVideoMinFrameDuration = duration;
        device.activeVideoMaxFrameDuration = duration;
        [session commitConfiguration];
        [device unlockForConfiguration];
        KDCameraCapture *capture = [[KDCameraCapture alloc] init];
        capture.session = session;
        capture.output = output;
        capture.callbacks = dispatch_queue_create("camera.frames", DISPATCH_QUEUE_SERIAL);
        capture.context = context;
        capture.frame = frame;
        capture.error = error;
        [capture observe:device];
        [output setSampleBufferDelegate:capture queue:capture.callbacks];
        [session startRunning];
        if (!session.isRunning) {
            [capture close];
            return NULL;
        }
        return (__bridge_retained void *)capture;
    }
}

void kd_camera_close(void *handle) {
    @autoreleasepool {
        KDCameraCapture *capture = (__bridge_transfer KDCameraCapture *)handle;
        [capture close];
    }
}
