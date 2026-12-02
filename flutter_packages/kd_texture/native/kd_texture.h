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
