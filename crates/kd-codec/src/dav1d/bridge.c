#include <dav1d/dav1d.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    Dav1dContext *context;
    Dav1dPicture picture;
} Decoder;

typedef struct {
    uint32_t width, height;
    const uint8_t *planes[3];
    ptrdiff_t strides[3];
    int64_t pts;
} Image;

int kd_dav1d_sequence(const uint8_t *bytes, size_t len, uint32_t *dimensions,
                      uint8_t *config) {
    Dav1dSequenceHeader header;
    int status = dav1d_parse_sequence_header(&header, bytes, len);
    if (status < 0) return status;
    if (header.hbd || header.layout != DAV1D_PIXEL_LAYOUT_I420)
        return DAV1D_ERR(ENOTSUP);
    dimensions[0] = (uint32_t)header.max_width;
    dimensions[1] = (uint32_t)header.max_height;
    config[0] = 0x81;
    config[1] = (uint8_t)((header.profile << 5) |
        ((header.operating_points[0].major_level - 2) << 2) |
        header.operating_points[0].minor_level);
    config[2] = (uint8_t)((header.operating_points[0].tier << 7) |
        (header.monochrome << 4) | (header.ss_hor << 3) |
        (header.ss_ver << 2) | header.chr);
    config[3] = 0;
    return 0;
}

void *kd_dav1d_new(unsigned threads, int *status) {
    Decoder *decoder = calloc(1, sizeof(*decoder));
    if (!decoder) { *status = DAV1D_ERR(ENOMEM); return NULL; }
    Dav1dSettings settings;
    dav1d_default_settings(&settings);
    settings.n_threads = (int)threads;
    /* Keep intra-frame workers without buffering frames for frame threading. */
    settings.max_frame_delay = 1;
    settings.all_layers = 0;
    settings.frame_size_limit = 16383u * 16383u;
    settings.logger.callback = NULL;
    *status = dav1d_open(&decoder->context, &settings);
    if (*status < 0) { free(decoder); return NULL; }
    return decoder;
}

void kd_dav1d_free(void *handle) {
    Decoder *decoder = handle;
    dav1d_picture_unref(&decoder->picture);
    dav1d_close(&decoder->context);
    free(decoder);
}

int kd_dav1d_decode(void *handle, const uint8_t *bytes, size_t len,
                    int64_t pts, Image *image) {
    Decoder *decoder = handle;
    dav1d_picture_unref(&decoder->picture);
    Dav1dData input = {0};
    uint8_t *owned = dav1d_data_create(&input, len);
    if (!owned) return DAV1D_ERR(ENOMEM);
    memcpy(owned, bytes, len);
    input.m.timestamp = pts;
    int status = dav1d_send_data(decoder->context, &input);
    dav1d_data_unref(&input);
    if (status < 0) { dav1d_flush(decoder->context); return status; }
    status = dav1d_get_picture(decoder->context, &decoder->picture);
    if (status == DAV1D_ERR(EAGAIN)) return 0;
    if (status < 0) return status;
    Dav1dPicture extra = {0};
    status = dav1d_get_picture(decoder->context, &extra);
    if (status != DAV1D_ERR(EAGAIN)) {
        dav1d_picture_unref(&extra);
        dav1d_picture_unref(&decoder->picture);
        dav1d_flush(decoder->context);
        return status < 0 ? status : DAV1D_ERR(EINVAL);
    }
    const Dav1dPicture *picture = &decoder->picture;
    if (picture->p.bpc != 8 || picture->p.layout != DAV1D_PIXEL_LAYOUT_I420)
        return DAV1D_ERR(ENOTSUP);
    image->width = (uint32_t)picture->p.w;
    image->height = (uint32_t)picture->p.h;
    image->pts = picture->m.timestamp;
    for (int i = 0; i < 3; ++i) {
        image->planes[i] = picture->data[i];
        image->strides[i] = picture->stride[i != 0];
    }
    return 1;
}
