#include <android/api-level.h>
#include <android/log.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaCodecStore.h>
#include <media/NdkMediaFormat.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// Request linear 8-bit YUV for the shared I420 conversion path.
enum { YUV420_PLANAR = 19, YUV420_SEMIPLANAR = 21, MAX_PACKET_SIZE = 16 * 1024 * 1024 };

// Rust links this library without compiler runtime helpers. Check the device
// API level before calling newer NDK functions through weak references.
#pragma clang diagnostic ignored "-Wunguarded-availability"
static bool api_at_least(int level) {
  static int device = 0;
  if (device == 0) device = android_get_device_api_level();
  return device >= level;
}

typedef struct {
  AMediaCodec* codec;
  const char* mime;
  const char* requested_name;
  bool started;
} Decoder;

typedef void (*FrameCallback)(void*, uint32_t, uint32_t, int64_t,
                             const uint8_t*, size_t, const uint8_t*, size_t,
                             const uint8_t*, size_t, size_t);

void* kd_android_decoder_new(const char* mime, const char* name) {
  Decoder* decoder = calloc(1, sizeof(Decoder));
  if (!decoder) return NULL;
  decoder->mime = mime;
  decoder->requested_name = name;
  decoder->codec = name ? AMediaCodec_createCodecByName(name) : AMediaCodec_createDecoderByType(mime);
  if (!decoder->codec) {
    free(decoder);
    return NULL;
  }
  return decoder;
}

void kd_android_decoder_free(void* pointer) {
  Decoder* decoder = pointer;
  if (decoder->started) AMediaCodec_stop(decoder->codec);
  AMediaCodec_delete(decoder->codec);
  free(decoder);
}

static const char* backend(const char* name) {
  if (api_at_least(36)) {
    const AMediaCodecInfo* info = NULL;
    if (AMediaCodecStore_getCodecInfo(name, &info) == AMEDIA_OK && info) {
      switch (AMediaCodecInfo_getMediaCodecInfoType(info)) {
        case AMediaCodecType_HARDWARE_ACCELERATED: return "hardware";
        case AMediaCodecType_SOFTWARE_ONLY:
        case AMediaCodecType_SOFTWARE_WITH_DEVICE_ACCESS: return "software";
        default: break;
      }
    }
  }
  if (strncmp(name, "c2.android.", 11) == 0 || strncmp(name, "OMX.google.", 11) == 0) {
    return "software";
  }
  return "unknown";
}

static void log_decoder(const Decoder* decoder) {
  char* name = NULL;
  if (api_at_least(28)) {
    if (AMediaCodec_getName(decoder->codec, &name) == AMEDIA_OK && name) {
      __android_log_print(ANDROID_LOG_INFO, "KdCodec",
                          "MediaCodec decoder selected component=%s backend=%s mime=%s",
                          name, backend(name), decoder->mime);
      AMediaCodec_releaseName(decoder->codec, name);
      return;
    }
  }
  const char* component = decoder->requested_name ? decoder->requested_name : "unknown";
  __android_log_print(ANDROID_LOG_INFO, "KdCodec",
                      "MediaCodec decoder selected component=%s backend=%s mime=%s",
                      component, backend(component), decoder->mime);
}

static int codec_error(const char* operation, int status) {
  __android_log_print(ANDROID_LOG_WARN, "KdCodec", "MediaCodec %s failed status=%d", operation, status);
  return status;
}

static int start(Decoder* decoder) {
  log_decoder(decoder);
  AMediaFormat* format = AMediaFormat_new();
  if (!format) return AMEDIA_ERROR_UNKNOWN;
  AMediaFormat_setString(format, AMEDIAFORMAT_KEY_MIME, decoder->mime);
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_WIDTH, 1920);
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_HEIGHT, 1080);
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_COLOR_FORMAT, YUV420_PLANAR);
  AMediaFormat_setInt32(format, "low-latency", 1);
  AMediaFormat_setInt32(format, "vendor.qti-ext-dec-low-latency.enable", 1);
  AMediaFormat_setInt32(format, "vendor.qti-ext-dec-picture-order.enable", 1);
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_MAX_INPUT_SIZE, MAX_PACKET_SIZE);

  media_status_t result = AMediaCodec_configure(decoder->codec, format, NULL, NULL, 0);
  AMediaFormat_delete(format);
  if (result != AMEDIA_OK) return codec_error("configure", result);
  result = AMediaCodec_start(decoder->codec);
  if (result != AMEDIA_OK) return codec_error("start", result);
  decoder->started = true;
  return AMEDIA_OK;
}

// 0 means the caller should retain the input and retry after draining.
int kd_android_decoder_queue(void* pointer, const uint8_t* data, size_t length, int64_t pts) {
  Decoder* decoder = pointer;
  if (!data || length == 0 || length > MAX_PACKET_SIZE) return AMEDIA_ERROR_INVALID_PARAMETER;
  if (!decoder->started) {
    int result = start(decoder);
    if (result != AMEDIA_OK) return result;
  }
  ssize_t input = AMediaCodec_dequeueInputBuffer(decoder->codec, 0);
  if (input == AMEDIACODEC_INFO_TRY_AGAIN_LATER) return 0;
  if (input < 0) return codec_error("dequeue input", (int)input);
  size_t capacity;
  uint8_t* buffer = AMediaCodec_getInputBuffer(decoder->codec, input, &capacity);
  if (!buffer || length > capacity) return codec_error("get input buffer", AMEDIA_ERROR_INVALID_PARAMETER);
  memcpy(buffer, data, length);
  media_status_t result = AMediaCodec_queueInputBuffer(decoder->codec, input, 0, length, pts, 0);
  return result == AMEDIA_OK ? 1 : codec_error("queue input", result);
}

static int32_t field(AMediaFormat* format, const char* name, int32_t fallback) {
  int32_t value;
  return AMediaFormat_getInt32(format, name, &value) ? value : fallback;
}

static bool frame(AMediaCodec* codec, size_t index, const AMediaCodecBufferInfo* info,
                  void* context, FrameCallback callback) {
  size_t capacity = 0;
  const uint8_t* bytes = AMediaCodec_getOutputBuffer(codec, index, &capacity);
  AMediaFormat* format = NULL;
  if (api_at_least(28)) {
    format = AMediaCodec_getBufferFormat(codec, index);
  } else {
    format = AMediaCodec_getOutputFormat(codec);
  }
  if (!format) return false;
  const int32_t width = field(format, "width", 0), height = field(format, "height", 0);
  const int32_t stride = field(format, "stride", width);
  const int32_t slice_height = field(format, "slice-height", height);
  int32_t left = field(format, "crop-left", 0), top = field(format, "crop-top", 0);
  int32_t right = field(format, "crop-right", width > 0 ? width - 1 : 0);
  int32_t bottom = field(format, "crop-bottom", height > 0 ? height - 1 : 0);
  if (api_at_least(28)) {
    int32_t crop[4];
    if (AMediaFormat_getRect(format, "crop", &crop[0], &crop[1], &crop[2], &crop[3])) {
      left = crop[0];
      top = crop[1];
      right = crop[2];
      bottom = crop[3];
    }
  }
  const int32_t color = field(format, "color-format", 0);
  // The pointer already includes the offset. Up through API 35, only info.size is valid.
  const size_t frame_size = info->size;
  bool valid = bytes && width > 0 && height > 0 && width <= 16383 && height <= 16383
      && stride >= width && stride <= 32768 && slice_height >= height && slice_height <= 32768
      && left >= 0 && top >= 0 && left % 2 == 0 && top % 2 == 0
      && right >= left && bottom >= top && right < width && bottom < height;
  if (api_at_least(36)) {
    valid = valid && capacity >= frame_size;
  }

  bool copied = false;
  if (valid) {
    const size_t y_size = (size_t)stride * slice_height;
    const size_t chroma_height = (slice_height + 1) / 2;
    const size_t y_offset = (size_t)top * stride + left;
    if (color == YUV420_PLANAR) {
      const size_t chroma_stride = (stride + 1) / 2;
      const size_t chroma_size = chroma_stride * chroma_height;
      if (frame_size >= y_size + 2 * chroma_size) {
        const uint8_t* u = bytes + y_size + (size_t)(top / 2) * chroma_stride + left / 2;
        callback(context, right - left + 1, bottom - top + 1, info->presentationTimeUs,
                 bytes + y_offset, stride, u, chroma_stride, u + chroma_size, chroma_stride, 1);
        copied = true;
      }
    } else if (color == YUV420_SEMIPLANAR && stride >= ((width + 1) / 2) * 2
               && frame_size >= y_size + (size_t)stride * chroma_height) {
      const uint8_t* u = bytes + y_size + (size_t)(top / 2) * stride + left;
      callback(context, right - left + 1, bottom - top + 1, info->presentationTimeUs,
               bytes + y_offset, stride, u, stride, u + 1, stride, 2);
      copied = true;
    }
  }
  if (!copied) {
    __android_log_print(ANDROID_LOG_WARN, "KdCodec",
                        "Rejected decoder output format=%s size=%d stride=%d slice=%d color=%d",
                        AMediaFormat_toString(format), info->size, stride, slice_height, color);
  }
  AMediaFormat_delete(format);
  return copied;
}

int kd_android_decoder_drain(void* pointer, int64_t wait_us, void* context, FrameCallback callback) {
  Decoder* decoder = pointer;
  if (!decoder->started) return 0;
  AMediaCodec* codec = decoder->codec;
  ssize_t latest = -1;
  AMediaCodecBufferInfo selected = {0};
  int result = 0;
  for (;;) {
    AMediaCodecBufferInfo info = {0};
    ssize_t output = AMediaCodec_dequeueOutputBuffer(codec, &info, wait_us);
    wait_us = 0;
    if (output == AMEDIACODEC_INFO_TRY_AGAIN_LATER) break;
    if (output == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED
        || output == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) continue;
    if (output < 0) {
      result = codec_error("dequeue output", (int)output);
      break;
    }
    if (info.size > 0 && !(info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG)
        && (latest < 0 || info.presentationTimeUs >= selected.presentationTimeUs)) {
      ssize_t older = latest;
      latest = output;
      selected = info;
      output = older;
    }
    if (output >= 0) {
      media_status_t status = AMediaCodec_releaseOutputBuffer(codec, output, false);
      if (status != AMEDIA_OK) {
        result = codec_error("release output", status);
        break;
      }
    }
  }
  if (latest >= 0) {
    if (result == 0) {
      result = frame(codec, latest, &selected, context, callback) ? 1 : AMEDIA_ERROR_MALFORMED;
    }
    media_status_t status = AMediaCodec_releaseOutputBuffer(codec, latest, false);
    if (status != AMEDIA_OK) return codec_error("release output", status);
  }
  return result;
}
