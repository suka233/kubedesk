#import <AVFoundation/AVFoundation.h>
#import <TargetConditionals.h>

typedef void (*Capture)(void *, const float *, size_t, uint32_t);
typedef void (*Render)(void *, float *, size_t);
typedef void (*Release)(void *);

@interface KDVoiceCallbacks : NSObject
@property(nonatomic, assign) void *context;
@property(nonatomic, assign) Release releaseContext;
@end
@implementation KDVoiceCallbacks
- (void)dealloc {
    if (_releaseContext) _releaseContext(_context);
}
@end

@interface KDVoiceDevice : NSObject
@property(nonatomic, strong) AVAudioEngine *engine;
@property(nonatomic, strong) AVAudioSourceNode *source;
@property(nonatomic, strong) AVAudioSinkNode *sink;
#if TARGET_OS_IOS
@property(nonatomic, copy) NSString *savedCategory;
@property(nonatomic, copy) NSString *savedMode;
@property(nonatomic) AVAudioSessionCategoryOptions savedOptions;
@property(nonatomic) BOOL changedSession;
#endif
- (void)close;
@end

@implementation KDVoiceDevice
- (void)close {
    [_engine stop];
    if (_sink) {
        [_engine detachNode:_sink];
        _sink = nil;
    }
    if (_source) {
        [_engine detachNode:_source];
        _source = nil;
    }
    _engine = nil;
#if TARGET_OS_IOS
    if (_changedSession) {
        AVAudioSession *session = AVAudioSession.sharedInstance;
        if ([session.category isEqualToString:AVAudioSessionCategoryPlayAndRecord]
                && [session.mode isEqualToString:AVAudioSessionModeVoiceChat]) {
            [session setCategory:_savedCategory mode:_savedMode options:_savedOptions error:nil];
        }
        _changedSession = NO;
    }
#endif
}
- (void)dealloc {
    [self close];
}
@end

int kd_voice_apple_permission(void) {
    return (int)[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
}

void kd_voice_apple_request(void *context, void (*done)(void *, bool)) {
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) {
        done(context, granted);
    }];
}

void *kd_voice_apple_open(void *context, Capture capture, Render render, Release release) {
    @autoreleasepool {
        KDVoiceCallbacks *callbacks = [KDVoiceCallbacks new];
        callbacks.context = context;
        callbacks.releaseContext = release;
        KDVoiceDevice *device = [KDVoiceDevice new];
        NSError *error = nil;
        @try {
#if TARGET_OS_IOS
            AVAudioSession *session = AVAudioSession.sharedInstance;
            device.savedCategory = session.category;
            device.savedMode = session.mode;
            device.savedOptions = session.categoryOptions;
            device.changedSession = [session setCategory:AVAudioSessionCategoryPlayAndRecord
                mode:AVAudioSessionModeVoiceChat
                options:AVAudioSessionCategoryOptionMixWithOthers | AVAudioSessionCategoryOptionDefaultToSpeaker
                error:&error];
            if (!device.changedSession || ![session setActive:YES error:&error]) return NULL;
#endif
            AVAudioEngine *engine = [AVAudioEngine new];
            device.engine = engine;
            AVAudioInputNode *input = engine.inputNode;
            // Enabling voice processing switches both I/O nodes to system voice I/O.
            if (![input setVoiceProcessingEnabled:YES error:&error]) return NULL;
            AVAudioFormat *captureFormat = [input outputFormatForBus:0];
            if (captureFormat.sampleRate <= 0 || captureFormat.channelCount == 0 ||
                    captureFormat.commonFormat != AVAudioPCMFormatFloat32 ||
                    captureFormat.isInterleaved) return NULL;

            AVAudioFormat *renderFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:1];
            AVAudioSourceNode *source = [[AVAudioSourceNode alloc] initWithFormat:renderFormat renderBlock:^OSStatus(
                    BOOL *silence, const AudioTimeStamp *time, AVAudioFrameCount count,
                    AudioBufferList *buffers) {
                (void)time;
                AudioBuffer *buffer = &buffers->mBuffers[0];
                if (count && buffer->mData) render(callbacks.context, buffer->mData, count);
                *silence = NO;
                return 0;
            }];
            [engine attachNode:source];
            device.source = source;
            [engine connect:source to:engine.mainMixerNode format:renderFormat];
            uint32_t rate = (uint32_t)captureFormat.sampleRate;
            AVAudioSinkNode *sink = [[AVAudioSinkNode alloc] initWithReceiverBlock:^OSStatus(
                    const AudioTimeStamp *time, AVAudioFrameCount count, const AudioBufferList *buffers) {
                (void)time;
                const AudioBuffer *buffer = &buffers->mBuffers[0];
                if (count && buffer->mData) {
                    capture(callbacks.context, buffer->mData, count, rate);
                }
                return 0;
            }];
            [engine attachNode:sink];
            device.sink = sink;
            [engine connect:input to:sink format:captureFormat];
            if (![engine startAndReturnError:&error]) return NULL;
            return (__bridge_retained void *)device;
        } @catch (NSException *exception) {
            NSLog(@"Voice audio failed: %@", exception.name);
            return NULL;
        }
    }
}

void kd_voice_apple_close(void *handle) {
    @autoreleasepool {
        KDVoiceDevice *device = (__bridge_transfer KDVoiceDevice *)handle;
        [device close];
    }
}
