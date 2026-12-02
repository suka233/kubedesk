#include "../../../kd_texture/native/kd_texture.h"

#include <array>
#include <atomic>
#include <chrono>
#include <future>
#include <pthread.h>
#include <thread>

namespace {
struct Texture {
  std::atomic<bool> registered{false};
  std::atomic<uint64_t> size{0};
  std::atomic<uint64_t> submitted{0};
};

constexpr int64_t kTextureLimit = 8;
std::array<Texture, kTextureLimit> textures;
int64_t next_texture = 1;
std::atomic<bool> running{false};
pthread_t platform_thread;
bool platform_started = false;

struct Executor {
  KdFlutterInitialize initialize;
  KdFlutterPoll poll;
  KdFlutterShutdown shutdown;
  std::promise<bool> started;
};
Executor executor;

uint64_t Size(uint32_t width, uint32_t height) {
  return (uint64_t{width} << 32) | height;
}

int64_t Register() {
  if (next_texture == kTextureLimit) return -1;
  const auto id = next_texture++;
  textures[id].registered = true;
  return id;
}

bool Submit(int64_t id, const uint8_t* pixels, size_t length, uint32_t width,
            uint32_t height, size_t stride) {
  if (id <= 0 || id >= kTextureLimit || !pixels || stride != size_t{width} * 4 ||
      length != stride * height || !textures[id].registered) return false;
  textures[id].size = Size(width, height);
  ++textures[id].submitted;
  return true;
}

void Unregister(int64_t id) {
  textures[id].registered = false;
}

void* PollExecutor(void*) {
  const KdTextureCallbacks callbacks = {1, sizeof(KdTextureCallbacks), Register, Submit, Unregister};
  const bool initialized = executor.initialize(&callbacks);
  executor.started.set_value(initialized);
  if (initialized) {
    while (running) {
      executor.poll();
      std::this_thread::sleep_for(std::chrono::milliseconds(4));
    }
    executor.shutdown();
  }
  return nullptr;
}
}  // namespace

// Drive the real executor on one platform thread without creating a window.
extern "C" bool start_display_texture_test(KdFlutterInitialize initialize, KdFlutterPoll poll,
                                            KdFlutterShutdown shutdown) {
  executor = {initialize, poll, shutdown, {}};
  auto ready = executor.started.get_future();
  pthread_attr_t attributes;
  if (pthread_attr_init(&attributes) != 0) return false;
  // Allow the debug Rust executor to use a stack the size of the main thread's.
  if (pthread_attr_setstacksize(&attributes, 8 * 1024 * 1024) == 0) {
    running = true;
    platform_started = pthread_create(&platform_thread, &attributes, PollExecutor, nullptr) == 0;
  }
  pthread_attr_destroy(&attributes);
  return platform_started && ready.get();
}

extern "C" void stop_display_texture_test() {
  running = false;
  if (platform_started) pthread_join(platform_thread, nullptr);
}

extern "C" uint64_t submitted_display_frames(int64_t id, uint32_t width, uint32_t height) {
  if (id <= 0 || id >= kTextureLimit || textures[id].size != Size(width, height)) return 0;
  return textures[id].submitted;
}
