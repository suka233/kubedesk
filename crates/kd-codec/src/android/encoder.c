#include <media/NdkMediaCodec.h>
#include <media/NdkMediaFormat.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  AMediaCodec* codec;
  uint8_t* configuration;
  size_t configuration_size;
} Encoder;
typedef void (*PacketCallback)(void*, const uint8_t*, size_t, bool, int64_t);

void kd_android_encoder_free(void* pointer) {
  Encoder* encoder = pointer;
  if (!encoder) return;
  if (encoder->codec) {
    AMediaCodec_stop(encoder->codec);
    AMediaCodec_delete(encoder->codec);
  }
  free(encoder->configuration);
  free(encoder);
}

void* kd_android_encoder_new(int32_t width, int32_t height, int32_t fps,
                             int32_t bitrate, int32_t interval) {
  Encoder* encoder = calloc(1, sizeof(Encoder));
  if (!encoder) return NULL;
  encoder->codec = AMediaCodec_createEncoderByType("video/avc");
  if (!encoder->codec) { free(encoder); return NULL; }
  AMediaFormat* format = AMediaFormat_new();
  AMediaFormat_setString(format, AMEDIAFORMAT_KEY_MIME, "video/avc");
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_WIDTH, width);
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_HEIGHT, height);
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_FRAME_RATE, fps);
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_BIT_RATE, bitrate);
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_I_FRAME_INTERVAL, interval);
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_COLOR_FORMAT, 19);
  AMediaFormat_setInt32(format, "color-standard", 1);
  AMediaFormat_setInt32(format, "color-range", 2);
  AMediaFormat_setInt32(format, "color-transfer", 3);
  media_status_t result = AMediaCodec_configure(encoder->codec, format, NULL, NULL,
                                                AMEDIACODEC_CONFIGURE_FLAG_ENCODE);
  AMediaFormat_delete(format);
  if (result != AMEDIA_OK || AMediaCodec_start(encoder->codec) != AMEDIA_OK) {
    kd_android_encoder_free(encoder);
    return NULL;
  }
  return encoder;
}

int kd_android_encoder_bitrate(void* pointer, int32_t bitrate) {
  Encoder* encoder = pointer;
  AMediaFormat* format = AMediaFormat_new();
  AMediaFormat_setInt32(format, "video-bitrate", bitrate);
  media_status_t status = AMediaCodec_setParameters(encoder->codec, format);
  AMediaFormat_delete(format);
  return status == AMEDIA_OK ? 0 : -1;
}

static int drain(Encoder* encoder, void* context, PacketCallback callback, int64_t timeout) {
  for (int tries = 0; tries < 8; ++tries) {
    AMediaCodecBufferInfo info = {0};
    ssize_t output = AMediaCodec_dequeueOutputBuffer(encoder->codec, &info, timeout);
    if (output == AMEDIACODEC_INFO_TRY_AGAIN_LATER) return 0;
    if (output == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED ||
        output == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) continue;
    if (output < 0) return -5;
    size_t size = 0;
    uint8_t* data = AMediaCodec_getOutputBuffer(encoder->codec, output, &size);
    int result = 0;
    if (!data || info.offset < 0 || info.size < 0 || (size_t)info.offset > size ||
        (size_t)info.size > size - (size_t)info.offset) {
      result = -6;
    } else if (info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG) {
      if (info.size <= 0 || info.size > 65536) result = -7;
      else {
        uint8_t* next = malloc((size_t)info.size);
        if (!next) result = -8;
        else {
          memcpy(next, data + info.offset, (size_t)info.size);
          free(encoder->configuration);
          encoder->configuration = next;
          encoder->configuration_size = (size_t)info.size;
        }
      }
    } else if (info.size > 0) {
      const bool keyframe = (info.flags & 1) != 0;
      if (keyframe && encoder->configuration_size) {
        size_t combined_size = encoder->configuration_size + (size_t)info.size;
        uint8_t* combined = malloc(combined_size);
        if (!combined) result = -8;
        else {
          memcpy(combined, encoder->configuration, encoder->configuration_size);
          memcpy(combined + encoder->configuration_size, data + info.offset, (size_t)info.size);
          callback(context, combined, combined_size, keyframe, info.presentationTimeUs);
          free(combined);
        }
      } else callback(context, data + info.offset, (size_t)info.size, keyframe, info.presentationTimeUs);
    }
    AMediaCodec_releaseOutputBuffer(encoder->codec, output, false);
    if (result < 0) return result;
  }
  return 0;
}

int kd_android_encoder_encode(void* pointer, const uint8_t* bytes, size_t length,
                              int64_t pts, bool force, void* context,
                              PacketCallback callback) {
  Encoder* encoder = pointer;
  // Release pending output before waiting for another input slot. Otherwise a
  // full output pool can keep every input buffer busy indefinitely.
  int result = drain(encoder, context, callback, 0);
  if (result < 0) return result;
  if (force) {
    AMediaFormat* parameters = AMediaFormat_new();
    AMediaFormat_setInt32(parameters, "request-sync", 0);
    media_status_t status = AMediaCodec_setParameters(encoder->codec, parameters);
    AMediaFormat_delete(parameters);
    if (status != AMEDIA_OK) return -1;
  }
  ssize_t input = AMediaCodec_dequeueInputBuffer(encoder->codec, 10000);
  // Backpressure drops this raw sample; packets drained above still reach Rust.
  if (input == AMEDIACODEC_INFO_TRY_AGAIN_LATER) return 1;
  if (input < 0) return -2;
  size_t capacity = 0;
  uint8_t* buffer = AMediaCodec_getInputBuffer(encoder->codec, input, &capacity);
  if (!buffer || length > capacity) return -3;
  memcpy(buffer, bytes, length);
  if (AMediaCodec_queueInputBuffer(encoder->codec, input, 0, length, pts, 0) != AMEDIA_OK) return -4;
  return drain(encoder, context, callback, 10000);
}
