#include "include/kd_texture/kd_texture_plugin.h"
#include "../native/kd_texture.h"

#include <dlfcn.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

namespace {

struct Frame {
  uint32_t width;
  uint32_t height;
  std::vector<uint8_t> rgba;
};

struct FrameSlot {
  std::mutex mutex;
  std::shared_ptr<const Frame> latest;
  bool dirty = false;
  uint64_t submitted = 0;
  uint64_t consumed = 0;
};

class TexturePlugin;

typedef struct _KdPixelTexture {
  FlPixelBufferTexture parent_instance;
  FrameSlot* slot;
  TexturePlugin* plugin;
} KdPixelTexture;

typedef FlPixelBufferTextureClass KdPixelTextureClass;
G_DEFINE_TYPE(KdPixelTexture, kd_pixel_texture, fl_pixel_buffer_texture_get_type())

std::mutex registry_mutex;
TexturePlugin* current = nullptr;

void Put(FlValue* map, const char* key, FlValue* value) {
  fl_value_set_string_take(map, key, value);
}

bool Is(FlValue* value, FlValueType type) {
  return value && fl_value_get_type(value) == type;
}

class TexturePlugin {
 public:
  explicit TexturePlugin(FlTextureRegistrar* registrar)
      : registrar_(FL_TEXTURE_REGISTRAR(g_object_ref(registrar))) {
    std::lock_guard lock(registry_mutex);
    current = this;
  }

  ~TexturePlugin() {
    Stop();
    // The engine has joined the raster thread before releasing this plugin.
    for (const auto& [id, texture] : textures_) g_object_unref(texture);
    for (auto* texture : retired_) g_object_unref(texture);
    g_object_unref(registrar_);
  }

  void Stop() {
    {
      std::lock_guard lock(registry_mutex);
      current = nullptr;
    }
    if (timer_) {
      g_source_remove(timer_);
      timer_ = 0;
      shutdown_();
    }
    RestoreCursor();
  }

  static int64_t Register() {
    auto* self = current;
    if (!self) return -1;
    auto* texture = static_cast<KdPixelTexture*>(g_object_new(kd_pixel_texture_get_type(), nullptr));
    texture->plugin = self;
    if (!fl_texture_registrar_register_texture(self->registrar_, FL_TEXTURE(texture))) {
      g_object_unref(texture);
      return -1;
    }
    const auto id = fl_texture_get_id(FL_TEXTURE(texture));
    std::lock_guard lock(registry_mutex);
    self->textures_.emplace(id, texture);
    return id;
  }

  static bool Submit(int64_t id, const uint8_t* bytes, size_t length,
                     uint32_t width, uint32_t height, size_t stride) {
    const size_t row = static_cast<size_t>(width) * 4;
    if (!bytes || !width || !height || stride < row || height > length / stride) return false;

    auto frame = std::make_shared<Frame>(Frame{width, height, std::vector<uint8_t>(row * height)});
    for (uint32_t y = 0; y < height; ++y) {
      const auto* src = bytes + static_cast<size_t>(y) * stride;
      auto* dst = frame->rgba.data() + static_cast<size_t>(y) * row;
      for (uint32_t x = 0; x < width; ++x, src += 4, dst += 4) {
        dst[0] = src[2];
        dst[1] = src[1];
        dst[2] = src[0];
        dst[3] = src[3];
      }
    }
    std::lock_guard registry_lock(registry_mutex);
    if (!current) return false;
    auto it = current->textures_.find(id);
    if (it == current->textures_.end()) return false;
    auto* slot = it->second->slot;
    std::lock_guard slot_lock(slot->mutex);
    slot->latest = std::move(frame);
    slot->dirty = true;
    ++slot->submitted;
    return true;
  }

  static void Unregister(int64_t id) {
    auto* self = current;
    if (!self) return;
    KdPixelTexture* texture;
    {
      std::lock_guard lock(registry_mutex);
      auto it = self->textures_.find(id);
      if (it == self->textures_.end()) return;
      texture = it->second;
      self->textures_.erase(it);
      std::lock_guard slot_lock(texture->slot->mutex);
      texture->slot->latest.reset();
    }
    fl_texture_registrar_unregister_texture(self->registrar_, FL_TEXTURE(texture));
    std::lock_guard lock(registry_mutex);
    self->retired_.push_back(texture);
  }

  void ReleaseRetired(KdPixelTexture* in_use) {
    std::lock_guard lock(registry_mutex);
    // GTK's registrar removes the lookup immediately, but an in-flight raster
    // callback may still hold a borrowed object. A later callback on the same
    // raster thread can release prior objects other than its own.
    retired_.erase(std::remove_if(retired_.begin(), retired_.end(), [&](auto* texture) {
      if (texture == in_use) return false;
      g_object_unref(texture);
      return true;
    }), retired_.end());
  }

  static void Handle(FlMethodChannel*, FlMethodCall* call, gpointer data) {
    auto* self = static_cast<TexturePlugin*>(data);
    const std::string method = fl_method_call_get_name(call);
    FlValue* args = fl_method_call_get_args(call);
    g_autoptr(FlValue) result = nullptr;
    if (method == "initialize") {
      g_autoptr(GError) error = nullptr;
      if (!self->Initialize(&error)) {
        fl_method_call_respond_error(call, "native_sdk", error->message, nullptr, nullptr);
        return;
      }
      result = fl_value_new_string(self->library_path_.c_str());
    } else if (method == "permissions") {
      result = fl_value_new_map();
      Put(result, "applicable", fl_value_new_bool(false));
      Put(result, "screenRecording", fl_value_new_bool(true));
      Put(result, "accessibility", fl_value_new_bool(true));
    } else if (method == "diagnostics") {
      result = self->Diagnostics();
    } else if (method == "setCursor") {
      if (!self->SetCursor(args)) {
        fl_method_call_respond_error(call, "cursor", "Unable to set cursor", nullptr, nullptr);
        return;
      }
    } else if (method == "restoreCursor") {
      self->RestoreCursor();
    } else if (method != "openSettings") {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    fl_method_call_respond_success(call, result, nullptr);
  }

 private:
  bool Initialize(GError** error) {
    if (timer_) return true;
    g_autofree gchar* executable = g_file_read_link("/proc/self/exe", error);
    if (!executable) return false;
    g_autofree gchar* directory = g_path_get_dirname(executable);
    g_autofree gchar* path = g_build_filename(directory, "lib", "libkd_flutter.so", nullptr);
    void* library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library) {
      g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_FAILED, dlerror());
      return false;
    }
    auto initialize = reinterpret_cast<KdFlutterInitialize>(dlsym(library, "kd_flutter_initialize"));
    auto poll = reinterpret_cast<KdFlutterPoll>(dlsym(library, "kd_flutter_poll"));
    auto shutdown = reinterpret_cast<KdFlutterShutdown>(dlsym(library, "kd_flutter_shutdown"));
    static const KdTextureCallbacks callbacks = {1, sizeof(KdTextureCallbacks), Register, Submit, Unregister};
    if (!initialize || !poll || !shutdown || !initialize(&callbacks)) {
      dlclose(library);
      g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_FAILED, "Unable to initialize the native SDK");
      return false;
    }
    // Dart shares this library. Keep its code mapped through process shutdown,
    // including workers that finish after the platform executor stops.
    library_path_ = path;
    poll_ = poll;
    shutdown_ = shutdown;
    timer_ = g_timeout_add(8, +[](gpointer data) -> gboolean {
      auto* self = static_cast<TexturePlugin*>(data);
      self->poll_();
      for (const auto& [id, texture] : self->textures_) {
        bool dirty;
        {
          std::lock_guard lock(texture->slot->mutex);
          dirty = std::exchange(texture->slot->dirty, false);
        }
        if (dirty) fl_texture_registrar_mark_texture_frame_available(self->registrar_, FL_TEXTURE(texture));
      }
      return G_SOURCE_CONTINUE;
    }, this);
    return true;
  }

  FlValue* Diagnostics() const {
    auto* result = fl_value_new_map();
    uint64_t submitted = 0;
    uint64_t consumed = 0;
    for (const auto& [id, texture] : textures_) {
      std::lock_guard lock(texture->slot->mutex);
      submitted += texture->slot->submitted;
      consumed += texture->slot->consumed;
    }
    Put(result, "textures", fl_value_new_int(textures_.size()));
    Put(result, "submitted", fl_value_new_int(submitted));
    Put(result, "consumed", fl_value_new_int(consumed));
    Put(result, "dartPixelBytes", fl_value_new_int(0));
    return result;
  }

  bool SetCursor(FlValue* args) {
    if (!Is(args, FL_VALUE_TYPE_MAP)) return false;
    auto* application = GTK_APPLICATION(g_application_get_default());
    auto* window = application ? gtk_application_get_active_window(application) : nullptr;
    GdkWindow* target = window ? gtk_widget_get_window(GTK_WIDGET(window)) : nullptr;
    auto* bytes = fl_value_lookup_string(args, "rgba");
    auto* width = fl_value_lookup_string(args, "width");
    auto* height = fl_value_lookup_string(args, "height");
    auto* x = fl_value_lookup_string(args, "hotspotX");
    auto* y = fl_value_lookup_string(args, "hotspotY");
    auto* image_scale = fl_value_lookup_string(args, "imageScale");
    if (!target || !Is(bytes, FL_VALUE_TYPE_UINT8_LIST) || !Is(width, FL_VALUE_TYPE_INT) ||
        !Is(height, FL_VALUE_TYPE_INT) || !Is(x, FL_VALUE_TYPE_INT) || !Is(y, FL_VALUE_TYPE_INT) ||
        !Is(image_scale, FL_VALUE_TYPE_FLOAT)) return false;
    constexpr auto max_size = 1024;
    const auto w = fl_value_get_int(width), h = fl_value_get_int(height);
    const auto hot_x = fl_value_get_int(x), hot_y = fl_value_get_int(y);
    const double scale = fl_value_get_float(image_scale);
    if (w < 1 || w > max_size || h < 1 || h > max_size || hot_x < 0 || hot_x >= w ||
        hot_y < 0 || hot_y >= h || !std::isfinite(scale) || scale <= 0 ||
        fl_value_get_length(bytes) != static_cast<size_t>(w * h * 4)) return false;

    const int device_scale = gdk_window_get_scale_factor(target);
    const double ratio = device_scale / scale;
    if (w * ratio > max_size || h * ratio > max_size) return false;
    const int pixel_width = std::max(1L, std::lround(w * ratio));
    const int pixel_height = std::max(1L, std::lround(h * ratio));
    cairo_surface_t* surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, pixel_width, pixel_height);
    if (cairo_surface_status(surface) != CAIRO_STATUS_SUCCESS) {
      cairo_surface_destroy(surface);
      return false;
    }
    cairo_surface_set_device_scale(surface, device_scale, device_scale);
    auto* pixels = cairo_image_surface_get_data(surface);
    const auto* rgba = fl_value_get_uint8_list(bytes);
    for (int dy = 0; dy < pixel_height; ++dy) {
      auto* dest = reinterpret_cast<uint32_t*>(pixels + dy * cairo_image_surface_get_stride(surface));
      for (int dx = 0; dx < pixel_width; ++dx) {
        const auto* src = rgba + ((dy * h / pixel_height) * w + dx * w / pixel_width) * 4;
        dest[dx] = (uint32_t{src[3]} << 24) | (uint32_t{src[0]} << 16) | (uint32_t{src[1]} << 8) | src[2];
      }
    }
    cairo_surface_mark_dirty(surface);
    g_autoptr(GdkCursor) cursor = gdk_cursor_new_from_surface(gdk_window_get_display(target), surface,
        std::min(hot_x * ratio, pixel_width - 1.0) / device_scale,
        std::min(hot_y * ratio, pixel_height - 1.0) / device_scale);
    cairo_surface_destroy(surface);
    if (!cursor) return false;

    if (cursor_window_ != target || gdk_window_get_cursor(target) != cursor_) {
      RestoreCursor();
      g_set_object(&cursor_window_, target);
      g_set_object(&previous_cursor_, gdk_window_get_cursor(target));
    }
    g_set_object(&cursor_, cursor);
    gdk_window_set_cursor(cursor_window_, cursor_);
    return true;
  }

  void RestoreCursor() {
    if (cursor_window_ && !gdk_window_is_destroyed(cursor_window_) &&
        gdk_window_get_cursor(cursor_window_) == cursor_) {
      gdk_window_set_cursor(cursor_window_, previous_cursor_);
    }
    g_clear_object(&cursor_window_);
    g_clear_object(&cursor_);
    g_clear_object(&previous_cursor_);
  }

  FlTextureRegistrar* registrar_;
  std::map<int64_t, KdPixelTexture*> textures_;
  std::vector<KdPixelTexture*> retired_;
  std::string library_path_;
  guint timer_ = 0;
  KdFlutterPoll poll_ = nullptr;
  KdFlutterShutdown shutdown_ = nullptr;
  GdkWindow* cursor_window_ = nullptr;
  GdkCursor* cursor_ = nullptr;
  GdkCursor* previous_cursor_ = nullptr;
};

gboolean CopyPixels(FlPixelBufferTexture* texture, const uint8_t** pixels,
                    uint32_t* width, uint32_t* height, GError**) {
  auto* self = reinterpret_cast<KdPixelTexture*>(texture);
  self->plugin->ReleaseRetired(self);
  // Gtk uploads the returned bytes synchronously with glTexImage2D. A raster
  // thread lease also covers unregistration between return and that upload.
  static thread_local std::shared_ptr<const Frame> raster_frame;
  {
    std::lock_guard lock(self->slot->mutex);
    raster_frame = self->slot->latest;
    if (raster_frame) ++self->slot->consumed;
  }
  static constexpr uint8_t empty[] = {0, 0, 0, 255};
  *pixels = raster_frame ? raster_frame->rgba.data() : empty;
  *width = raster_frame ? raster_frame->width : 1;
  *height = raster_frame ? raster_frame->height : 1;
  return TRUE;
}

void kd_pixel_texture_class_init(KdPixelTextureClass* klass) {
  klass->copy_pixels = CopyPixels;
  G_OBJECT_CLASS(klass)->finalize = +[](GObject* object) {
    delete reinterpret_cast<KdPixelTexture*>(object)->slot;
    G_OBJECT_CLASS(kd_pixel_texture_parent_class)->finalize(object);
  };
}

void kd_pixel_texture_init(KdPixelTexture* self) { self->slot = new FrameSlot(); }

void OpenUrl(FlMethodChannel*, FlMethodCall* call, gpointer) {
  if (g_strcmp0(fl_method_call_get_name(call), "openUrl") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  auto* args = fl_method_call_get_args(call);
  const char* url = Is(args, FL_VALUE_TYPE_STRING) ? fl_value_get_string(args) : "";
  const char* scheme = g_uri_peek_scheme(url);
  if (g_strcmp0(scheme, "https") != 0 && g_strcmp0(scheme, "http") != 0) {
    fl_method_call_respond_error(call, "invalid_argument", "Expected a web URL", nullptr, nullptr);
    return;
  }
  g_app_info_launch_default_for_uri_async(url, nullptr, nullptr, +[](
      GObject*, GAsyncResult* result, gpointer data) {
    g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
    g_autoptr(GError) error = nullptr;
    if (g_app_info_launch_default_for_uri_finish(result, &error)) {
      fl_method_call_respond_success(call, nullptr, nullptr);
    } else {
      fl_method_call_respond_error(call, "open_url", error->message, nullptr, nullptr);
    }
  }, g_object_ref(call));
}

void ClipboardImages(FlMethodChannel*, FlMethodCall* call, gpointer) {
  auto* clipboard = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
  const std::string method = fl_method_call_get_name(call);
  if (method == "readPng") {
    gtk_clipboard_request_image(clipboard, +[](GtkClipboard*, GdkPixbuf* image, gpointer data) {
      g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
      g_autofree gchar* bytes = nullptr;
      gsize size = 0;
      g_autoptr(GError) error = nullptr;
      if (image && !gdk_pixbuf_save_to_buffer(image, &bytes, &size, "png", &error, nullptr)) {
        fl_method_call_respond_error(call, "clipboard", error->message, nullptr, nullptr);
        return;
      }
      g_autoptr(FlValue) reply = bytes ? fl_value_new_uint8_list(reinterpret_cast<uint8_t*>(bytes), size) : nullptr;
      fl_method_call_respond_success(call, reply, nullptr);
    }, g_object_ref(call));
  } else if (method == "writePng") {
    auto* value = fl_method_call_get_args(call);
    g_autoptr(GError) error = nullptr;
    g_autoptr(GdkPixbufLoader) loader = gdk_pixbuf_loader_new_with_type("png", &error);
    if (!Is(value, FL_VALUE_TYPE_UINT8_LIST) || !loader ||
        !gdk_pixbuf_loader_write(loader, fl_value_get_uint8_list(value), fl_value_get_length(value), &error) ||
        !gdk_pixbuf_loader_close(loader, &error) || !gdk_pixbuf_loader_get_pixbuf(loader)) {
      fl_method_call_respond_error(call, "clipboard", error ? error->message : "Expected a PNG image", nullptr, nullptr);
      return;
    }
    gtk_clipboard_set_image(clipboard, gdk_pixbuf_loader_get_pixbuf(loader));
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

void AddChannel(FlBinaryMessenger* messenger, const char* name,
                FlMethodChannelMethodCallHandler handler, gpointer data = nullptr) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(messenger, name, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, handler, data, nullptr);
}

}  // namespace

void kd_texture_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  auto* view = fl_plugin_registrar_get_view(registrar);
  auto* engine = fl_view_get_engine(view);
  auto* plugin = new TexturePlugin(fl_plugin_registrar_get_texture_registrar(registrar));
  g_object_set_data_full(G_OBJECT(engine), "kd-texture", plugin, +[](gpointer data) {
    delete static_cast<TexturePlugin*>(data);
  });
  if (auto* application = g_application_get_default()) {
    g_signal_connect_object(application, "shutdown", G_CALLBACK(+[](
        GApplication*, FlEngine* engine) {
      static_cast<TexturePlugin*>(g_object_get_data(G_OBJECT(engine), "kd-texture"))->Stop();
    }), engine, static_cast<GConnectFlags>(0));
  }
  auto* messenger = fl_plugin_registrar_get_messenger(registrar);
  AddChannel(messenger, "kubedesk/texture", TexturePlugin::Handle, plugin);
  AddChannel(messenger, "kubedesk/maintenance", OpenUrl);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) clipboard = fl_method_channel_new(messenger,
      "com.usekube.kubedesk/clipboard_images", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(clipboard, ClipboardImages, nullptr, nullptr);
  auto* display = gtk_widget_get_display(GTK_WIDGET(view));
  g_signal_connect_object(gtk_clipboard_get_for_display(display, GDK_SELECTION_CLIPBOARD),
      "owner-change", G_CALLBACK(+[](FlMethodChannel* channel, GdkEventOwnerChange*, GtkClipboard*) {
    fl_method_channel_invoke_method(channel, "changed", nullptr, nullptr, nullptr, nullptr);
  }), clipboard, G_CONNECT_SWAPPED);
}
