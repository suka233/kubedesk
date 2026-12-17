#ifndef KD_TEXTURE_ABI_H_
#define KD_TEXTURE_ABI_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// One engine owns the registry. Register/unregister and executor lifecycle
// calls run on its platform thread. Submit copies synchronously on any thread.
typedef struct KdTextureCallbacks {
  uint32_t abi_version;
  size_t struct_size;
  int64_t (*register_texture)(void);
  bool (*submit_bgra)(int64_t texture_id, const uint8_t* bytes, size_t length,
                      uint32_t width, uint32_t height, size_t stride);
  void (*unregister_texture)(int64_t texture_id);
} KdTextureCallbacks;

enum {
  KD_TEXTURE_CPU = 0,
  KD_TEXTURE_MACOS = 1,
  KD_TEXTURE_D3D11 = 2,
};

// Borrowed for the synchronous submission call. Check after preparing the
// frame, immediately before replacing the texture's latest frame.
typedef struct KdTextureSubmissionGuard {
  bool (*is_current)(const void* context);
  const void* context;
} KdTextureSubmissionGuard;

#ifdef _WIN32
// Ownership transfers on every submission attempt. Mark a lease nonreusable
// if a GPU read was submitted but its completion could not be confirmed.
typedef struct KdTextureDxgiLease {
  const void* context;
  // Return an owning ID3D11Texture2D reference on the specified device.
  void* (*open)(const void* context, void* device);
  void (*release)(const void* context, bool reusable);
} KdTextureDxgiLease;

typedef struct KdTextureResources {
  size_t frames;
  uint64_t consumed;
  uint64_t shared_surfaces_created;
} KdTextureResources;

typedef bool (*KdTextureDxgiLeasePredicate)(const void* context);
#endif

// Optional desktop capabilities. A DXGI share handle is owned by its texture.
typedef struct KdTextureSurfaceCallbacks {
  uint32_t abi_version;
  size_t struct_size;
  int64_t (*register_video)(void);
  uint32_t (*backend)(int64_t texture_id, uint64_t* adapter);
  bool (*submit_bgra)(int64_t texture_id, const uint8_t* bytes, size_t length,
                      uint32_t width, uint32_t height, size_t stride, KdTextureSubmissionGuard guard);
  bool (*submit_macos)(int64_t texture_id, const void* pixel_buffer, KdTextureSubmissionGuard guard);
#ifdef _WIN32
  bool (*submit_dxgi)(int64_t texture_id, uint64_t adapter,
                      uint32_t width, uint32_t height, KdTextureSubmissionGuard guard,
                      KdTextureDxgiLease lease);
  KdTextureResources (*resources)(int64_t texture_id);
  // Drop a pending DXGI source matching the predicate, or any pending DXGI
  // source when it is null. Leave the front surface and raster work alone.
  void (*discard_dxgi)(int64_t texture_id, KdTextureDxgiLeasePredicate predicate);
#else
  bool (*submit_dxgi)(int64_t texture_id, const void* texture, uintptr_t handle,
                      uint64_t adapter, uint32_t width, uint32_t height, KdTextureSubmissionGuard guard);
#endif
} KdTextureSurfaceCallbacks;
typedef bool (*KdFlutterSetTextureSurfaceCallbacks)(const KdTextureSurfaceCallbacks*);

enum {
  KD_MOBILE_H264 = 1,
  KD_MOBILE_VP9 = 3,
  KD_MOBILE_VP8 = 4,
};

// One mobile decoder bound to a registered texture. Calls run on a codec
// worker. decode takes a borrowed access unit (null to poll) and returns 1
// after publishing a frame, 0 if pending, -2 on input pressure, or -1 on failure.
typedef struct KdMobileDecoderCallbacks {
  uint32_t abi_version;
  size_t struct_size;
  void* (*open)(int64_t texture_id, uint32_t format, uint32_t width, uint32_t height);
  int32_t (*decode)(void* decoder, const uint8_t* bytes, size_t length, int64_t pts, int64_t* presented_pts);
  void (*close)(void* decoder);
} KdMobileDecoderCallbacks;
typedef bool (*KdFlutterSetMobileDecoderCallbacks)(const KdMobileDecoderCallbacks*);

typedef bool (*KdFlutterInitialize)(const KdTextureCallbacks* callbacks);
typedef void (*KdFlutterPoll)(void);
typedef void (*KdFlutterShutdown)(void);

int64_t kd_texture_register(void);
bool kd_texture_submit_bgra(int64_t texture_id, const uint8_t* bytes, size_t length,
                           uint32_t width, uint32_t height, size_t stride);
void kd_texture_unregister(int64_t texture_id);

#ifdef __cplusplus
}
#endif
#endif
