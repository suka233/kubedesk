#ifndef KD_BROADCAST_SENDER_H
#define KD_BROADCAST_SENDER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define KD_BROADCAST_H264 1
#define KD_BROADCAST_HEVC 2

typedef struct KdBroadcast KdBroadcast;

// Start copies both inputs. Codec flags describe the extension's available encoders.
KdBroadcast *kd_broadcast_start(const char *directory, const uint8_t *configuration,
                                size_t length, uint32_t codecs);
size_t kd_broadcast_status(const KdBroadcast *sender, uint8_t *output, size_t capacity);
uint32_t kd_broadcast_codec(const KdBroadcast *sender);
bool kd_broadcast_take_keyframe(const KdBroadcast *sender);
bool kd_broadcast_video(const KdBroadcast *sender, const uint8_t *annex_b, size_t length,
                        uint32_t width, uint32_t height, uint64_t pts_us, bool keyframe);
// This version does not negotiate an audio stream.
bool kd_broadcast_audio(const KdBroadcast *sender, const uint8_t *packet, size_t length,
                        uint64_t pts_us);
// Stop consumes the handle. Finish any encoder callbacks before calling it.
void kd_broadcast_stop(KdBroadcast *sender);

#endif
