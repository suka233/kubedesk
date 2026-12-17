#include <jni.h>
#include <android/native_window_jni.h>
#include <android/log.h>
#include <media/NdkMediaCodec.h>
#include <dlfcn.h>
#include <algorithm>
#include <cstdint>
#include <atomic>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>
#include "../../../../native/kd_texture.h"

namespace {
JavaVM* vm = nullptr;
jobject plugin = nullptr;
std::mutex plugin_mutex;
KdFlutterPoll poll_core = nullptr;
KdFlutterShutdown shutdown_core = nullptr;
struct SurfaceDecoder;
struct Window {
  explicit Window(ANativeWindow* surface) : surface(surface) {}
  ~Window() { if (surface) ANativeWindow_release(surface); }
  ANativeWindow* surface;
  std::mutex mutex;
  std::atomic<bool> registered{true};
  SurfaceDecoder* decoder = nullptr;
  uint32_t width = 0, height = 0;
};
std::mutex windows_mutex;
std::unordered_map<int64_t, std::shared_ptr<Window>> windows;
std::atomic<int64_t> submitted{0};
std::atomic<int64_t> surface_submitted{0};
std::atomic<int64_t> surface_dropped{0};
ANativeWindow* new_video_surface(int64_t id);

std::shared_ptr<Window> find_window(int64_t id) {
  std::lock_guard<std::mutex> lock(windows_mutex);
  auto found = windows.find(id);
  return found == windows.end() ? nullptr : found->second;
}

JNIEnv* environment() {
  JNIEnv* env = nullptr;
  if (vm && vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) == JNI_OK) return env;
  return nullptr;
}
int64_t register_texture() {
  JNIEnv* env = environment();
  if (!env || !plugin) return -1;
  jclass type = env->GetObjectClass(plugin);
  jmethodID method = env->GetMethodID(type, "registerTexture", "()J");
  jlong id = env->CallLongMethod(plugin, method);
  env->DeleteLocalRef(type);
  if (env->ExceptionCheck()) { env->ExceptionClear(); return -1; }
  return id;
}
bool submit(int64_t id, const uint8_t* bytes, size_t length, uint32_t width, uint32_t height, size_t stride) {
  if (!bytes || !width || !height || width > 16384 || height > 16384 || stride < size_t(width)*4 || stride > SIZE_MAX/height || length < stride*height) return false;
  auto entry = find_window(id);
  if (!entry) return false;
  std::lock_guard<std::mutex> lock(entry->mutex);
  if (!entry->registered.load() || entry->decoder) return false;
  if (!entry->surface) entry->surface = new_video_surface(id);
  if (!entry->surface) return false;
  if (entry->width != width || entry->height != height) {
    if (ANativeWindow_setBuffersGeometry(entry->surface, width, height, WINDOW_FORMAT_RGBA_8888) != 0) return false;
    entry->width = width; entry->height = height;
  }
  ANativeWindow_Buffer buffer{};
  if (ANativeWindow_lock(entry->surface, &buffer, nullptr) != 0) return false;
  bool valid = buffer.width >= int32_t(width) && buffer.height >= int32_t(height) && buffer.stride >= int32_t(width);
  if (valid) {
    auto* target = static_cast<uint8_t*>(buffer.bits);
    for (uint32_t y=0; y<height; ++y) {
      const uint8_t* source = bytes+y*stride;
      uint8_t* row = target+size_t(y)*buffer.stride*4;
      for (uint32_t x=0; x<width; ++x) {
        row[x*4]=source[x*4+2]; row[x*4+1]=source[x*4+1]; row[x*4+2]=source[x*4]; row[x*4+3]=source[x*4+3];
      }
    }
  }
  const bool posted = ANativeWindow_unlockAndPost(entry->surface) == 0 && valid;
  if (posted) submitted.fetch_add(1, std::memory_order_relaxed);
  return posted;
}
void unregister_texture(int64_t id) {
  {
    std::lock_guard<std::mutex> lock(windows_mutex);
    auto found = windows.find(id);
    if (found != windows.end()) {
      found->second->registered.store(false);
      windows.erase(found);
    }
  }
  JNIEnv* env = environment();
  if (!env || !plugin) return;
  jclass type = env->GetObjectClass(plugin);
  jmethodID method = env->GetMethodID(type, "unregisterTexture", "(J)V");
  env->CallVoidMethod(plugin, method, jlong(id));
  env->DeleteLocalRef(type);
}

struct ScopedEnv {
  JNIEnv* env = environment();
  bool attached = false;
  ScopedEnv() {
    if (!env && vm && vm->AttachCurrentThread(&env, nullptr) == JNI_OK) attached = true;
  }
  ~ScopedEnv() { if (attached) vm->DetachCurrentThread(); }
};

jobject plugin_ref(JNIEnv* env) {
  std::lock_guard<std::mutex> lock(plugin_mutex);
  return env->NewLocalRef(plugin);
}

ANativeWindow* new_video_surface(int64_t id) {
  ScopedEnv scope;
  JNIEnv* env = scope.env;
  if (!env) return nullptr;
  auto owner = plugin_ref(env);
  if (!owner) return nullptr;
  auto type = env->GetObjectClass(owner);
  auto method = env->GetMethodID(type, "newVideoSurface", "(J)Landroid/view/Surface;");
  auto surface = method ? env->CallObjectMethod(owner, method, jlong(id)) : nullptr;
  ANativeWindow* window = nullptr;
  if (surface && !env->ExceptionCheck()) {
    auto surface_type = env->GetObjectClass(surface);
    auto release = env->GetMethodID(surface_type, "release", "()V");
    window = ANativeWindow_fromSurface(env, surface);
    if (release) env->CallVoidMethod(surface, release);
    env->DeleteLocalRef(surface_type);
  }
  if (env->ExceptionCheck()) env->ExceptionClear();
  env->DeleteLocalRef(surface);
  env->DeleteLocalRef(type);
  env->DeleteLocalRef(owner);
  return window;
}

std::vector<std::pair<std::string, bool>> hardware_decoders(const char* mime, int width, int height) {
  ScopedEnv scope;
  JNIEnv* env = scope.env;
  if (!env) return {};
  auto owner = plugin_ref(env);
  if (!owner) return {};
  auto type = env->GetObjectClass(owner);
  auto method = env->GetMethodID(type, "hardwareDecoders", "(Ljava/lang/String;II)[Ljava/lang/String;");
  auto name = env->NewStringUTF(mime);
  auto choices = method && name
      ? static_cast<jobjectArray>(env->CallObjectMethod(owner, method, name, jint(width), jint(height)))
      : nullptr;
  std::vector<std::pair<std::string, bool>> result;
  if (choices && !env->ExceptionCheck()) {
    const jsize count = env->GetArrayLength(choices);
    for (jsize index = 0; index + 1 < count; index += 2) {
      auto component = static_cast<jstring>(env->GetObjectArrayElement(choices, index));
      auto low_latency = static_cast<jstring>(env->GetObjectArrayElement(choices, index + 1));
      if (component && low_latency) {
        const char* text = env->GetStringUTFChars(component, nullptr);
        if (text) {
          result.emplace_back(text, env->GetStringUTFLength(low_latency) != 0);
          env->ReleaseStringUTFChars(component, text);
        }
      }
      env->DeleteLocalRef(low_latency);
      env->DeleteLocalRef(component);
    }
  }
  if (env->ExceptionCheck()) env->ExceptionClear();
  env->DeleteLocalRef(choices);
  env->DeleteLocalRef(name);
  env->DeleteLocalRef(type);
  env->DeleteLocalRef(owner);
  return result;
}

struct SurfaceDecoder {
  std::shared_ptr<Window> window;
  const char* mime;
  uint32_t width;
  uint32_t height;
  std::vector<std::pair<std::string, bool>> choices;
  AMediaCodec* codec = nullptr;
  int64_t last_pts = -1;

  // All access to a decoder's surface and active producer is serialized by the window.
  void retire() {
    if (codec) {
      AMediaCodec_stop(codec);
      AMediaCodec_delete(codec);
      codec = nullptr;
    }
    if (window->decoder == this) window->decoder = nullptr;
  }
};

std::pair<size_t, size_t> start_code(const uint8_t* bytes, size_t length, size_t from) {
  for (size_t index = from; index + 2 < length; ++index) {
    if (bytes[index] != 0 || bytes[index + 1] != 0) continue;
    if (bytes[index + 2] == 1) return {index, index + 3};
    if (index + 3 < length && bytes[index + 2] == 0 && bytes[index + 3] == 1) {
      return {index, index + 4};
    }
  }
  return {length, length};
}

void avc_config(AMediaFormat* config, const uint8_t* bytes, size_t length) {
  auto unit = start_code(bytes, length, 0);
  while (unit.second < length) {
    const auto next = start_code(bytes, length, unit.second);
    const auto size = next.first - unit.second;
    if (size > 0 && size <= 65536) {
      const int type = bytes[unit.second] & 31;
      if (type == 7 || type == 8) {
        std::vector<uint8_t> parameter{0, 0, 0, 1};
        parameter.insert(parameter.end(), bytes + unit.second, bytes + next.first);
        AMediaFormat_setBuffer(config, type == 7 ? "csd-0" : "csd-1",
                              parameter.data(), parameter.size());
      }
    }
    unit = next;
  }
}

AMediaCodec* start_decoder(const SurfaceDecoder& decoder, const uint8_t* bytes, size_t length) {
  for (const auto& [name, low_latency] : decoder.choices) {
    for (int enable = low_latency ? 1 : 0; enable >= 0; --enable) {
      auto* codec = AMediaCodec_createCodecByName(name.c_str());
      if (!codec) break;
      auto* config = AMediaFormat_new();
      if (!config) {
        AMediaCodec_delete(codec);
        return nullptr;
      }
      AMediaFormat_setString(config, AMEDIAFORMAT_KEY_MIME, decoder.mime);
      AMediaFormat_setInt32(config, AMEDIAFORMAT_KEY_WIDTH, decoder.width);
      AMediaFormat_setInt32(config, AMEDIAFORMAT_KEY_HEIGHT, decoder.height);
      AMediaFormat_setInt32(config, AMEDIAFORMAT_KEY_MAX_INPUT_SIZE,
                            std::clamp<uint64_t>(uint64_t(decoder.width) * decoder.height,
                                                 1 << 20, 16 << 20));
      if (std::strcmp(decoder.mime, "video/avc") == 0) avc_config(config, bytes, length);
      if (enable) AMediaFormat_setInt32(config, "low-latency", 1);
      AMediaFormat_setInt32(config, "allow-frame-drop", 1);
      const auto status = AMediaCodec_configure(codec, config, decoder.window->surface, nullptr, 0);
      AMediaFormat_delete(config);
      if (status == AMEDIA_OK && AMediaCodec_start(codec) == AMEDIA_OK) {
        __android_log_print(ANDROID_LOG_INFO, "KdTexture", "surface decoder %s low latency=%d",
                            name.c_str(), enable);
        return codec;
      }
      AMediaCodec_delete(codec);
    }
  }
  return nullptr;
}

void* open_decoder(int64_t id, uint32_t format, uint32_t width, uint32_t height) {
  const char* mime;
  switch (format) {
    case KD_MOBILE_H264: mime = "video/avc"; break;
    case KD_MOBILE_VP9: mime = "video/x-vnd.on2.vp9"; break;
    case KD_MOBILE_VP8: mime = "video/x-vnd.on2.vp8"; break;
    default: return nullptr;
  }
  auto window = find_window(id);
  if (!window) return nullptr;
  auto choices = hardware_decoders(mime, width, height);
  if (choices.empty()) return nullptr;
  std::lock_guard<std::mutex> lock(window->mutex);
  if (!window->registered.load()) return nullptr;
  if (window->decoder) window->decoder->retire();
  // Locking an ANativeWindow connects a CPU producer. Drop that Surface object
  // before MediaCodec connects to the same Flutter texture as a new producer.
  if (window->width != 0 && window->surface) {
    ANativeWindow_release(window->surface);
    window->surface = nullptr;
  }
  window->width = window->height = 0;
  if (!window->surface) window->surface = new_video_surface(id);
  if (!window->surface) return nullptr;
  auto* decoder = new SurfaceDecoder{window, mime, width, height, std::move(choices)};
  window->decoder = decoder;
  return decoder;
}

int32_t decode_surface(void* handle, const uint8_t* bytes, size_t length, int64_t pts,
                       int64_t* presented_pts) {
  auto* decoder = static_cast<SurfaceDecoder*>(handle);
  auto& window = *decoder->window;
  std::lock_guard<std::mutex> lock(window.mutex);
  if (window.decoder != decoder || !window.registered.load()) return -1;
  const auto fail = [&](int status) {
    decoder->retire();
    return status;
  };
  if (!decoder->codec) {
    if (!bytes) return 0;
    if (length == 0 || length > 16 * 1024 * 1024) return fail(-1);
    decoder->codec = start_decoder(*decoder, bytes, length);
    if (!decoder->codec) return fail(-1);
  }
  auto* codec = decoder->codec;
  if (bytes) {
    const auto input = AMediaCodec_dequeueInputBuffer(codec, 2000);
    if (input == AMEDIACODEC_INFO_TRY_AGAIN_LATER) return fail(-2);
    if (input < 0) return fail(-1);
    size_t capacity = 0;
    auto* buffer = AMediaCodec_getInputBuffer(codec, input, &capacity);
    if (!buffer || length == 0 || length > capacity) return fail(-1);
    memcpy(buffer, bytes, length);
    if (AMediaCodec_queueInputBuffer(codec, input, 0, length, pts, 0) != AMEDIA_OK) return fail(-1);
  }
  ssize_t newest = -1;
  int64_t newest_pts = decoder->last_pts;
  for (;;) {
    AMediaCodecBufferInfo info{};
    const auto output = AMediaCodec_dequeueOutputBuffer(codec, &info, 0);
    if (output == AMEDIACODEC_INFO_TRY_AGAIN_LATER) break;
    if (output == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED ||
        output == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) continue;
    if (output < 0) return fail(-1);
    if (info.flags & (AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG | AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM)
        || info.presentationTimeUs <= newest_pts) {
      AMediaCodec_releaseOutputBuffer(codec, output, false);
      surface_dropped.fetch_add(1, std::memory_order_relaxed);
      continue;
    }
    if (newest >= 0) {
      AMediaCodec_releaseOutputBuffer(codec, newest, false);
      surface_dropped.fetch_add(1, std::memory_order_relaxed);
    }
    newest = output;
    newest_pts = info.presentationTimeUs;
  }
  if (newest < 0) return 0;
  const bool present = window.registered.load();
  if (AMediaCodec_releaseOutputBuffer(codec, newest, present) != AMEDIA_OK) return fail(-1);
  if (!present) return fail(-1);
  decoder->last_pts = newest_pts;
  *presented_pts = newest_pts;
  submitted.fetch_add(1, std::memory_order_relaxed);
  surface_submitted.fetch_add(1, std::memory_order_relaxed);
  return 1;
}

void close_decoder(void* handle) {
  std::unique_ptr<SurfaceDecoder> decoder(static_cast<SurfaceDecoder*>(handle));
  std::lock_guard<std::mutex> lock(decoder->window->mutex);
  decoder->retire();
}
}
extern "C" JNIEXPORT jboolean JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativeInitialize(JNIEnv* env, jobject owner, jobject context) {
  env->GetJavaVM(&vm);
  {
    std::lock_guard<std::mutex> lock(plugin_mutex);
    if (!plugin) plugin = env->NewGlobalRef(owner);
  }
  void* library = dlopen("libkd_flutter.so", RTLD_NOW | RTLD_LOCAL);
  if (!library) return false;
  auto initialize = reinterpret_cast<KdFlutterInitialize>(dlsym(library,"kd_flutter_initialize"));
  auto initialize_android = reinterpret_cast<bool(*)(JNIEnv*, jobject)>(dlsym(library,"kd_flutter_android_initialize"));
  poll_core = reinterpret_cast<KdFlutterPoll>(dlsym(library,"kd_flutter_poll"));
  shutdown_core = reinterpret_cast<KdFlutterShutdown>(dlsym(library,"kd_flutter_shutdown"));
  const KdTextureCallbacks callbacks = {1,sizeof(KdTextureCallbacks),register_texture,submit,unregister_texture};
  if (!initialize || !initialize_android || !poll_core || !shutdown_core ||
      !initialize(&callbacks) || !initialize_android(env, context)) return false;
  if (auto set_decoder = reinterpret_cast<KdFlutterSetMobileDecoderCallbacks>(
          dlsym(library, "kd_flutter_set_mobile_decoder_callbacks"))) {
    const KdMobileDecoderCallbacks decoder = {1, sizeof(decoder), open_decoder, decode_surface, close_decoder};
    set_decoder(&decoder);
  }
  return true;
}
extern "C" JNIEXPORT void JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativeCreate(JNIEnv* env, jobject, jlong id, jobject surface) {
  ANativeWindow* window = ANativeWindow_fromSurface(env,surface);
  if (!window) return;
  std::lock_guard<std::mutex> lock(windows_mutex);
  windows.emplace(id, std::make_shared<Window>(window));
}
extern "C" JNIEXPORT void JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativePoll(JNIEnv*, jobject) { if (poll_core) poll_core(); }
extern "C" JNIEXPORT void JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativeShutdown(JNIEnv* env, jobject) {
  if (shutdown_core) shutdown_core();
  poll_core = nullptr; shutdown_core = nullptr;
  {
    std::lock_guard<std::mutex> lock(windows_mutex);
    for (auto& entry : windows) entry.second->registered.store(false);
    windows.clear();
  }
  std::lock_guard<std::mutex> lock(plugin_mutex);
  if (plugin) { env->DeleteGlobalRef(plugin); plugin = nullptr; }
}
extern "C" JNIEXPORT jobject JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativeDiagnostics(JNIEnv* env, jobject) {
  jclass type = env->FindClass("java/util/HashMap");
  jobject map = env->NewObject(type,env->GetMethodID(type,"<init>","()V"));
  jmethodID put = env->GetMethodID(type, "put", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;");
  jclass number = env->FindClass("java/lang/Long");
  auto put_count = [&](const char* name, const std::atomic<int64_t>& value) {
    jobject count = env->NewObject(number, env->GetMethodID(number, "<init>", "(J)V"),
                                  jlong(value.load(std::memory_order_relaxed)));
    jstring key = env->NewStringUTF(name);
    env->CallObjectMethod(map, put, key, count);
    env->DeleteLocalRef(key);
    env->DeleteLocalRef(count);
  };
  put_count("submitted", submitted);
  put_count("surfaceSubmitted", surface_submitted);
  put_count("surfaceDropped", surface_dropped);
  env->DeleteLocalRef(number);
  env->DeleteLocalRef(type);
  return map;
}
