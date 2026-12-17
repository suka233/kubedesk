#pragma once

#include <CoreVideo/CoreVideo.h>
#include "../../../../native/kd_texture.h"

uint64_t KdBindVideoDecoder(int64_t texture_id);
void KdUnbindVideoDecoder(int64_t texture_id, uint64_t generation);
bool KdSubmitVideoBuffer(int64_t texture_id, uint64_t generation, CVPixelBufferRef buffer);
KdMobileDecoderCallbacks KdVideoToolboxCallbacks();
