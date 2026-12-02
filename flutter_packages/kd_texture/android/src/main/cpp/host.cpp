#include <jni.h>
#include <dlfcn.h>
#include <cstdint>
#include <mutex>

namespace {
using InputCallback = bool(*)(uint32_t, double, double, const uint8_t*, size_t);
using SetInput = void(*)(InputCallback);
using SetProjection = void(*)(uint32_t, uint32_t, bool);
using SubmitFrame = bool(*)(const uint8_t*, size_t, uint32_t, uint32_t, size_t);
JavaVM* host_vm = nullptr;
std::once_flag vm_once;
jclass input_service = nullptr;
std::mutex service_mutex;
void* core() {
  static void* library = dlopen("libkd_flutter.so", RTLD_NOW | RTLD_LOCAL);
  return library;
}
bool inject(uint32_t kind, double x, double y, const uint8_t* bytes, size_t length) {
  if (!host_vm || length > 65536) return false;
  JNIEnv* env = nullptr;
  bool attached = false;
  if (host_vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK) {
    if (host_vm->AttachCurrentThread(&env, nullptr) != JNI_OK) return false;
    attached = true;
  }
  jclass service = nullptr;
  {
    std::lock_guard<std::mutex> lock(service_mutex);
    if (input_service) service = static_cast<jclass>(env->NewLocalRef(input_service));
  }
  bool accepted = false;
  if (service) {
    jbyteArray data = env->NewByteArray(static_cast<jsize>(length));
    env->SetByteArrayRegion(data, 0, static_cast<jsize>(length), reinterpret_cast<const jbyte*>(bytes));
    jclass string_type = env->FindClass("java/lang/String");
    jstring encoding = env->NewStringUTF("UTF-8");
    jobject text = env->NewObject(string_type,
        env->GetMethodID(string_type, "<init>", "([BLjava/lang/String;)V"), data, encoding);
    jmethodID method = env->GetStaticMethodID(service, "inject", "(IDDLjava/lang/String;)Z");
    if (method) accepted = env->CallStaticBooleanMethod(service, method, jint(kind), jdouble(x), jdouble(y), text);
    if (env->ExceptionCheck()) { env->ExceptionClear(); accepted = false; }
    env->DeleteLocalRef(text); env->DeleteLocalRef(encoding);
    env->DeleteLocalRef(string_type); env->DeleteLocalRef(data); env->DeleteLocalRef(service);
  }
  if (attached) host_vm->DetachCurrentThread();
  return accepted;
}
}
extern "C" JNIEXPORT void JNICALL Java_com_usekube_kubedesk_texture_InputService_nativeSetEnabled(JNIEnv* env, jclass type, jboolean enabled) {
  std::call_once(vm_once, [env] { env->GetJavaVM(&host_vm); });
  auto set_input = reinterpret_cast<SetInput>(core() ? dlsym(core(), "kd_flutter_android_accessibility") : nullptr);
  if (!set_input) return;
  if (!enabled) set_input(nullptr);
  {
    std::lock_guard<std::mutex> lock(service_mutex);
    if (input_service) env->DeleteGlobalRef(input_service);
    input_service = enabled ? static_cast<jclass>(env->NewGlobalRef(type)) : nullptr;
  }
  if (enabled) set_input(inject);
}
extern "C" JNIEXPORT void JNICALL Java_com_usekube_kubedesk_texture_ScreenCaptureService_nativeProjection(JNIEnv*, jclass, jint width, jint height, jboolean active) {
  auto set_projection = reinterpret_cast<SetProjection>(core() ? dlsym(core(), "kd_flutter_android_projection") : nullptr);
  if (set_projection) set_projection(uint32_t(width), uint32_t(height), active);
}
extern "C" JNIEXPORT jboolean JNICALL Java_com_usekube_kubedesk_texture_ScreenCaptureService_nativeFrame(JNIEnv* env, jclass, jobject buffer, jint width, jint height, jint stride) {
  static auto submit = reinterpret_cast<SubmitFrame>(core() ? dlsym(core(), "kd_flutter_android_frame") : nullptr);
  auto* bytes = static_cast<uint8_t*>(env->GetDirectBufferAddress(buffer));
  jlong length = env->GetDirectBufferCapacity(buffer);
  if (!submit || !bytes || length < 0 || width <= 0 || height <= 0 || stride <= 0) return false;
  return submit(bytes, size_t(length), uint32_t(width), uint32_t(height), size_t(stride));
}
extern "C" JNIEXPORT jint JNICALL Java_com_usekube_kubedesk_texture_KdTexturePlugin_nativeHostPort(JNIEnv*, jobject) {
  using Port = uint16_t(*)();
  auto port = reinterpret_cast<Port>(core() ? dlsym(core(), "kd_flutter_android_listen_port") : nullptr);
  return port ? port() : 0;
}
