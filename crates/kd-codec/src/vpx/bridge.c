#include "bridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vpx/vp8dx.h>
#include <vpx/vpx_decoder.h>

#ifndef KD_VPX_DECODE_ONLY
#include <vpx/vp8cx.h>
#include <vpx/vpx_encoder.h>

struct kd_vpx_encoder {
    vpx_codec_ctx_t codec;
    vpx_codec_enc_cfg_t config;
    vpx_image_t image;
    uint32_t framerate;
};
#endif

struct kd_vpx_decoder {
    vpx_codec_ctx_t codec;
};

static void codec_error(vpx_codec_ctx_t *codec, char *error, size_t len) {
    const char *detail = vpx_codec_error_detail(codec);
    snprintf(error, len, "%s%s%s", vpx_codec_error(codec),
             detail ? ": " : "", detail ? detail : "");
}

#ifndef KD_VPX_DECODE_ONLY
static int tile_columns(uint32_t width, uint32_t threads) {
    int columns = 0;
    while (columns < 6 && (256u << (columns + 1)) <= width &&
           (1u << (columns + 1)) <= threads) {
        ++columns;
    }
    return columns;
}

kd_vpx_encoder *kd_vpx_encoder_new(int32_t kind, const kd_vpx_config *config,
                                  char *error, size_t error_len) {
    kd_vpx_encoder *encoder = calloc(1, sizeof(*encoder));
    if (!encoder) {
        snprintf(error, error_len, "encoder allocation failed");
        return NULL;
    }
    vpx_codec_iface_t *iface = kind == 8 ? vpx_codec_vp8_cx() : vpx_codec_vp9_cx();
    vpx_codec_enc_cfg_t *cfg = &encoder->config;
    vpx_codec_err_t status = vpx_codec_enc_config_default(iface, cfg, 0);
    if (status != VPX_CODEC_OK) {
        snprintf(error, error_len, "%s", vpx_codec_err_to_string(status));
        free(encoder);
        return NULL;
    }
    cfg->g_w = config->width;
    cfg->g_h = config->height;
    cfg->g_threads = config->threads;
    cfg->g_timebase.num = 1;
    cfg->g_timebase.den = 1000000;
    cfg->g_error_resilient = VPX_ERROR_RESILIENT_DEFAULT;
    cfg->g_lag_in_frames = 0;
    cfg->g_pass = VPX_RC_ONE_PASS;
    cfg->rc_end_usage = VPX_CBR;
    cfg->rc_target_bitrate = config->bitrate_kbps;
    cfg->rc_min_quantizer = config->min_quantizer;
    cfg->rc_max_quantizer = config->max_quantizer;
    cfg->rc_dropframe_thresh = 0;
    cfg->rc_resize_allowed = 0;
    cfg->rc_undershoot_pct = 50;
    cfg->rc_overshoot_pct = 50;
    cfg->rc_buf_initial_sz = 500;
    cfg->rc_buf_optimal_sz = 600;
    cfg->rc_buf_sz = 1000;
    cfg->kf_mode = VPX_KF_AUTO;
    cfg->kf_min_dist = 0;
    cfg->kf_max_dist = config->keyframe_interval;
    encoder->framerate = config->framerate;
    if (vpx_codec_enc_init(&encoder->codec, iface, cfg, 0) != VPX_CODEC_OK) {
        codec_error(&encoder->codec, error, error_len);
        if (encoder->codec.priv) vpx_codec_destroy(&encoder->codec);
        free(encoder);
        return NULL;
    }

#define CONTROL(id, value)                                                     \
    do {                                                                       \
        if (vpx_codec_control(&encoder->codec, id, value) != VPX_CODEC_OK)        \
            goto fail;                                                         \
    } while (0)
    CONTROL(VP8E_SET_CPUUSED, config->cpu_used);
    CONTROL(VP8E_SET_ENABLEAUTOALTREF, 0u);
    /* Allow a screen refresh to spend up to nine ordinary frame budgets. */
    CONTROL(VP8E_SET_MAX_INTRA_BITRATE_PCT, 900u);
    if (kind == 9) {
        CONTROL(VP9E_SET_TUNE_CONTENT, VP9E_CONTENT_SCREEN);
        CONTROL(VP9E_SET_ROW_MT, 1u);
        CONTROL(VP9E_SET_TILE_COLUMNS, tile_columns(config->width, config->threads));
        CONTROL(VP9E_SET_COLOR_SPACE, (int)VPX_CS_BT_709);
        CONTROL(VP9E_SET_COLOR_RANGE, (int)VPX_CR_STUDIO_RANGE);
    } else {
        CONTROL(VP8E_SET_SCREEN_CONTENT_MODE, 1u);
    }
#undef CONTROL
    if (!vpx_img_alloc(&encoder->image, VPX_IMG_FMT_I420, config->width,
                       config->height, 32)) {
        snprintf(error, error_len, "image allocation failed");
        kd_vpx_encoder_free(encoder);
        return NULL;
    }
    encoder->image.cs = VPX_CS_BT_709;
    encoder->image.range = VPX_CR_STUDIO_RANGE;
    return encoder;

fail:
    codec_error(&encoder->codec, error, error_len);
    kd_vpx_encoder_free(encoder);
    return NULL;
}

void kd_vpx_encoder_free(kd_vpx_encoder *encoder) {
    vpx_img_free(&encoder->image);
    vpx_codec_destroy(&encoder->codec);
    free(encoder);
}

int32_t kd_vpx_encoder_encode(kd_vpx_encoder *encoder,
                              const unsigned char *const planes[3],
                              const int32_t strides[3], int64_t pts,
                              int32_t keyframe, char *error, size_t error_len) {
    for (int plane = 0; plane < 3; ++plane) {
        uint32_t shift = plane == 0 ? 0 : 1;
        uint32_t width = (encoder->config.g_w + shift) >> shift;
        uint32_t height = (encoder->config.g_h + shift) >> shift;
        size_t stride = (size_t)encoder->image.stride[plane];
        for (uint32_t row = 0; row < height; ++row) {
            unsigned char *target = encoder->image.planes[plane] + row * stride;
            const unsigned char *source = planes[plane] + row * (size_t)strides[plane];
            memcpy(target, source, width);
            memset(target + width, source[width - 1], stride - width);
        }
        /* Extend the final row into the allocator's even-height padding. */
        for (uint32_t row = height; row < (encoder->image.h >> shift); ++row) {
            memcpy(encoder->image.planes[plane] + row * stride,
                   encoder->image.planes[plane] + (height - 1) * stride, stride);
        }
    }
    unsigned long duration = (1000000u + encoder->framerate / 2) / encoder->framerate;
    if (vpx_codec_encode(&encoder->codec, &encoder->image, pts, duration,
                         keyframe ? VPX_EFLAG_FORCE_KF : 0,
                         VPX_DL_REALTIME) != VPX_CODEC_OK) {
        codec_error(&encoder->codec, error, error_len);
        return -1;
    }
    return 0;
}

int32_t kd_vpx_encoder_packet(kd_vpx_encoder *encoder, const void **iter,
                              kd_vpx_packet *packet) {
    const vpx_codec_cx_pkt_t *native;
    while ((native = vpx_codec_get_cx_data(&encoder->codec, iter)) != NULL) {
        if (native->kind != VPX_CODEC_CX_FRAME_PKT) continue;
        packet->data = native->data.frame.buf;
        packet->len = native->data.frame.sz;
        packet->pts = native->data.frame.pts;
        packet->keyframe = (native->data.frame.flags & VPX_FRAME_IS_KEY) != 0;
        return 1;
    }
    return 0;
}

int32_t kd_vpx_encoder_reconfigure(kd_vpx_encoder *encoder, uint32_t bitrate,
                                   uint32_t framerate, char *error,
                                   size_t error_len) {
    vpx_codec_enc_cfg_t updated = encoder->config;
    updated.rc_target_bitrate = bitrate;
    if (vpx_codec_enc_config_set(&encoder->codec, &updated) != VPX_CODEC_OK) {
        codec_error(&encoder->codec, error, error_len);
        return -1;
    }
    encoder->config = updated;
    /* libvpx derives the rate from pts and duration in the fixed timebase. */
    encoder->framerate = framerate;
    return 0;
}
#endif

kd_vpx_decoder *kd_vpx_decoder_new(int32_t kind, uint32_t threads, char *error,
                                  size_t error_len) {
    kd_vpx_decoder *decoder = calloc(1, sizeof(*decoder));
    if (!decoder) {
        snprintf(error, error_len, "decoder allocation failed");
        return NULL;
    }
    vpx_codec_dec_cfg_t cfg = {0};
    cfg.threads = threads;
    vpx_codec_iface_t *iface = kind == 8 ? vpx_codec_vp8_dx() : vpx_codec_vp9_dx();
    /* Decoder flags stay clear of frame threading; VP9 uses row workers below. */
    if (vpx_codec_dec_init(&decoder->codec, iface, &cfg, 0) != VPX_CODEC_OK) {
        codec_error(&decoder->codec, error, error_len);
        if (decoder->codec.priv) vpx_codec_destroy(&decoder->codec);
        free(decoder);
        return NULL;
    }
    if (kind == 9 &&
        vpx_codec_control(&decoder->codec, VP9D_SET_ROW_MT, 1) != VPX_CODEC_OK) {
        codec_error(&decoder->codec, error, error_len);
        kd_vpx_decoder_free(decoder);
        return NULL;
    }
    return decoder;
}

void kd_vpx_decoder_free(kd_vpx_decoder *decoder) {
    vpx_codec_destroy(&decoder->codec);
    free(decoder);
}

int32_t kd_vpx_decoder_decode(kd_vpx_decoder *decoder, const unsigned char *data,
                              uint32_t len, kd_vpx_image *image, char *error,
                              size_t error_len) {
    if (vpx_codec_decode(&decoder->codec, data, len, NULL, 0) != VPX_CODEC_OK) {
        codec_error(&decoder->codec, error, error_len);
        return -1;
    }
    vpx_codec_iter_t iter = NULL;
    vpx_image_t *native = vpx_codec_get_frame(&decoder->codec, &iter);
    if (!native) return 0;
    if (native->fmt != VPX_IMG_FMT_I420 || native->bit_depth != 8) {
        snprintf(error, error_len, "only 8-bit I420 output is supported");
        return -1;
    }
    if (vpx_codec_get_frame(&decoder->codec, &iter)) {
        snprintf(error, error_len, "multiple displayed frames in one packet");
        return -1;
    }
    image->width = native->d_w;
    image->height = native->d_h;
    for (int plane = 0; plane < 3; ++plane) {
        image->planes[plane] = native->planes[plane];
        image->strides[plane] = native->stride[plane];
    }
    return 1;
}
