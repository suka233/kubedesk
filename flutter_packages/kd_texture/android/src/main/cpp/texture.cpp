#include <jni.h>
#include <android/native_window_jni.h>
#include <dlfcn.h>
#include <cstdint>
#include <atomic>
#include <cstring>
#include <mutex>
#include <unordered_map>
#include "../../../../native/kd_texture.h"

namespace {
JavaVM* vm = nullptr;
jobject plugin = nullptr;
KdFlutterPoll poll_core = nullptr;
KdFlutterShutdown shutdown_core = nullptr;
struct Window { ANativeWindow* window; uint32_t width = 0, height = 0; };
std::mutex windows_mutex;
std::unordered_map<int64_t, Window> windows;
std::atomic<int64_t> submitted{0};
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
  std::lock_guard<std::mutex> lock(windows_mutex);
  auto found = windows.find(id);
  if (found == windows.end()) return false;
  auto& entry = found->second;
  if (entry.width != width || entry.height != height) {
    if (ANativeWindow_setBuffersGeometry(entry.window, width, height, WINDOW_FORMAT_RGBA_8888) != 0) return false;
    entry.width = width; entry.height = height;
  }
  ANativeWindow_Buffer buffer{};
  if (ANativeWindow_lock(entry.window, &buffer, nullptr) != 0) return false;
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
  const bool posted = ANativeWindow_unlockAndPost(entry.window) == 0 && valid;
  if (posted) submitted.fetch_add(1, std::memory_order_relaxed);
  return posted;
}
void unregister_texture(int64_t id) {
  {
    std::lock_guard<std::mutex> lock(windows_mutex);
    auto found = windows.find(id);
    if (found != windows.end()) { ANativeWindow_release(found->second.window); windows.erase(found); }
  }
  JNIEnv* env = environment();
  if (!env || !plugin) return;
  jclass type = env->GetObjectClass(plugin);
  jmethodID method = env->GetMethodID(type, "unregisterTexture", "(J)V");
  env->CallVoidMethod(plugin, method, jlong(id));
  env->DeleteLocalRef(type);
}
}
extern "C" JNIEXPORT jboolean JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativeInitialize(JNIEnv* env, jobject owner, jobject context) {
  env->GetJavaVM(&vm);
  if (!plugin) plugin = env->NewGlobalRef(owner);
  void* library = dlopen("libkd_flutter.so", RTLD_NOW | RTLD_LOCAL);
  if (!library) return false;
  auto initialize = reinterpret_cast<KdFlutterInitialize>(dlsym(library,"kd_flutter_initialize"));
  auto initialize_android = reinterpret_cast<bool(*)(JNIEnv*, jobject)>(dlsym(library,"kd_flutter_android_initialize"));
  poll_core = reinterpret_cast<KdFlutterPoll>(dlsym(library,"kd_flutter_poll"));
  shutdown_core = reinterpret_cast<KdFlutterShutdown>(dlsym(library,"kd_flutter_shutdown"));
  const KdTextureCallbacks callbacks = {1,sizeof(KdTextureCallbacks),register_texture,submit,unregister_texture};
  return initialize && initialize_android && poll_core && shutdown_core && initialize(&callbacks) && initialize_android(env, context);
}
extern "C" JNIEXPORT void JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativeCreate(JNIEnv* env, jobject, jlong id, jobject surface) {
  ANativeWindow* window = ANativeWindow_fromSurface(env,surface);
  if (!window) return;
  std::lock_guard<std::mutex> lock(windows_mutex);
  windows.emplace(id,Window{window});
}
extern "C" JNIEXPORT void JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativePoll(JNIEnv*, jobject) { if (poll_core) poll_core(); }
extern "C" JNIEXPORT void JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativeShutdown(JNIEnv* env, jobject) {
  if (shutdown_core) shutdown_core();
  poll_core = nullptr; shutdown_core = nullptr;
  {
    std::lock_guard<std::mutex> lock(windows_mutex);
    for (auto& entry : windows) ANativeWindow_release(entry.second.window);
    windows.clear();
  }
  if (plugin) { env->DeleteGlobalRef(plugin); plugin = nullptr; }
}
extern "C" JNIEXPORT jobject JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativeDiagnostics(JNIEnv* env, jobject) {
  jclass type = env->FindClass("java/util/HashMap");
  jobject map = env->NewObject(type,env->GetMethodID(type,"<init>","()V"));
  jmethodID put = env->GetMethodID(type, "put", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;");
  jclass number = env->FindClass("java/lang/Long");
  jobject count = env->NewObject(number, env->GetMethodID(number, "<init>", "(J)V"),
                               jlong(submitted.load(std::memory_order_relaxed)));
  jstring key = env->NewStringUTF("submitted");
  env->CallObjectMethod(map, put, key, count);
  env->DeleteLocalRef(key);
  env->DeleteLocalRef(count);
  env->DeleteLocalRef(number);
  env->DeleteLocalRef(type);
  return map;
}
