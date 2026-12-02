#ifndef KD_TEXTURE_PLUGIN_C_API_H_
#define KD_TEXTURE_PLUGIN_C_API_H_
#include <flutter_plugin_registrar.h>
#ifdef FLUTTER_PLUGIN_IMPL
#define KD_TEXTURE_EXPORT __declspec(dllexport)
#else
#define KD_TEXTURE_EXPORT __declspec(dllimport)
#endif
#ifdef __cplusplus
extern "C" {
#endif
KD_TEXTURE_EXPORT void KdTexturePluginCApiRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef registrar);
#ifdef __cplusplus
}
#endif
#endif
