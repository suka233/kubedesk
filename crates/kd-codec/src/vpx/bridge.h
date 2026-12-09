#ifndef KD_VPX_BRIDGE_H
#define KD_VPX_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

typedef struct kd_vpx_encoder kd_vpx_encoder;
typedef struct kd_vpx_decoder kd_vpx_decoder;

typedef struct {
    uint32_t width, height, framerate, bitrate_kbps;
    uint32_t keyframe_interval, min_quantizer, max_quantizer, threads;
    int32_t cpu_used;
} kd_vpx_config;

typedef struct {
    const unsigned char *data;
    size_t len;
    int64_t pts;
    int32_t keyframe;
} kd_vpx_packet;

typedef struct {
    uint32_t width, height;
    const unsigned char *planes[3];
    int32_t strides[3];
} kd_vpx_image;

kd_vpx_encoder *kd_vpx_encoder_new(int32_t kind, const kd_vpx_config *config,
                                  char *error, size_t error_len);
void kd_vpx_encoder_free(kd_vpx_encoder *encoder);
int32_t kd_vpx_encoder_encode(kd_vpx_encoder *encoder,
                              const unsigned char *const planes[3],
                              const int32_t strides[3], int64_t pts,
                              int32_t keyframe, char *error, size_t error_len);
int32_t kd_vpx_encoder_packet(kd_vpx_encoder *encoder, const void **iter,
                              kd_vpx_packet *packet);
int32_t kd_vpx_encoder_reconfigure(kd_vpx_encoder *encoder, uint32_t bitrate,
                                   uint32_t framerate, char *error,
                                   size_t error_len);
kd_vpx_decoder *kd_vpx_decoder_new(int32_t kind, uint32_t threads, char *error,
                                  size_t error_len);
void kd_vpx_decoder_free(kd_vpx_decoder *decoder);
int32_t kd_vpx_decoder_decode(kd_vpx_decoder *decoder, const unsigned char *data,
                              uint32_t len, kd_vpx_image *image, char *error,
                              size_t error_len);

#endif
