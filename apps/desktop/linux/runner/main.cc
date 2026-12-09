#include <flutter_linux/flutter_linux.h>
#include <gdk/gdkx.h>
#include <gtk/gtk.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "brand.h"
#include "flutter/generated_plugin_registrant.h"

namespace {

void Put(FlValue* map, const char* key, FlValue* value) {
  fl_value_set_string_take(map, key, value);
}

FlValue* Field(FlValue* map, const char* key) {
  return map && fl_value_get_type(map) == FL_VALUE_TYPE_MAP
             ? fl_value_lookup_string(map, key) : nullptr;
}

double Number(FlValue* map, const char* key, double fallback = 0) {
  FlValue* value = Field(map, key);
  if (!value) return fallback;
  if (fl_value_get_type(value) == FL_VALUE_TYPE_INT) return fl_value_get_int(value);
  if (fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT) return fl_value_get_float(value);
  return fallback;
}

bool Boolean(FlValue* map, const char* key, bool fallback) {
  FlValue* value = Field(map, key);
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL
             ? fl_value_get_bool(value) : fallback;
}

const char* String(FlValue* value, const char* fallback) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(value) : fallback;
}

void SetMinSize(GtkWindow* window, FlValue* args, const char* width, const char* height) {
  GdkGeometry geometry = {};
  geometry.min_width = std::max(1, static_cast<int>(Number(args, width)));
  geometry.min_height = std::max(1, static_cast<int>(Number(args, height)));
  gtk_window_set_geometry_hints(window, nullptr, &geometry, GDK_HINT_MIN_SIZE);
}

class DesktopApplication {
 public:
  DesktopApplication() : application_(gtk_application_new(
      KD_APPLICATION_ID, G_APPLICATION_HANDLES_COMMAND_LINE)) {
    g_signal_connect(application_, "command-line", G_CALLBACK(+[](
        GApplication*, GApplicationCommandLine* command, gpointer data) -> int {
      auto* self = static_cast<DesktopApplication*>(data);
      g_auto(GStrv) args = g_application_command_line_get_arguments(command, nullptr);
      self->Activate(args + 1);
      return 0;
    }), this);
    g_signal_connect(application_, "activate", G_CALLBACK(+[](GApplication*, gpointer data) {
      static_cast<DesktopApplication*>(data)->Activate(nullptr);
    }), this);
    g_autoptr(GSimpleAction) quit = g_simple_action_new("quit", nullptr);
    g_signal_connect(quit, "activate", G_CALLBACK(+[](GSimpleAction*, GVariant*, gpointer data) {
      auto* self = static_cast<DesktopApplication*>(data);
      if (self->ready_) {
        fl_method_channel_invoke_method(self->windows_channel_, "quitRequested", nullptr,
                                        nullptr, nullptr, nullptr);
      } else {
        self->Quit();
      }
    }), this);
    g_action_map_add_action(G_ACTION_MAP(application_), G_ACTION(quit));
  }

  ~DesktopApplication() {
    closing_ = true;
    if (windows_channel_) fl_method_channel_set_method_call_handler(windows_channel_, nullptr, nullptr, nullptr);
    if (guest_channel_) fl_method_channel_set_method_call_handler(guest_channel_, nullptr, nullptr, nullptr);
    for (const auto& [id, window] : windows_) {
      g_signal_handlers_disconnect_by_data(window->widget, window.get());
    }
    g_clear_object(&windows_channel_);
    g_clear_object(&guest_channel_);
    g_object_unref(application_);
  }

  int Run(int argc, char** argv) {
    return g_application_run(G_APPLICATION(application_), argc, argv);
  }

 private:
  struct Window {
    DesktopApplication* application;
    GtkWindow* widget;
    FlView* view;
    int64_t id;
    std::string kind;
  };

  bool HasScreenPositions() const {
    return GDK_IS_X11_DISPLAY(gdk_display_get_default());
  }

  void Quit() {
    if (closing_) return;
    closing_ = true;
    // Follow Flutter's GTK application exit path. Destroying an implicit
    // FlView here can dispose its compositor while raster is presenting.
    for (const auto& [id, window] : windows_) {
      gtk_window_set_application(window->widget, nullptr);
    }
    g_application_quit(G_APPLICATION(application_));
  }

  void Activate(char** args) {
    if (auto* main = Find(main_id_)) {
      for (auto** arg = args; arg && *arg; ++arg) pending_arguments_.emplace_back(*arg);
      if (!pending_arguments_.empty()) {
        fl_method_channel_invoke_method(guest_channel_, "pending", nullptr, nullptr, nullptr, nullptr);
      }
      gtk_window_present(main->widget);
      return;
    }

    g_autoptr(FlDartProject) project = fl_dart_project_new();
    if (args) fl_dart_project_set_dart_entrypoint_arguments(project, args);
    FlView* view = fl_view_new(project);
    main_id_ = fl_view_get_id(view);
    auto* window = AddWindow(view, "main", nullptr);
    FlEngine* engine = fl_view_get_engine(view);
    engine_ = engine;
    auto* messenger = fl_engine_get_binary_messenger(engine);
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    windows_channel_ = fl_method_channel_new(messenger, "kubedesk/windows", FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(windows_channel_, +[](
        FlMethodChannel*, FlMethodCall* call, gpointer data) {
      static_cast<DesktopApplication*>(data)->WindowCall(call);
    }, this, nullptr);

    guest_channel_ = fl_method_channel_new(messenger, "kubedesk/guest-links", FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(guest_channel_, +[](
        FlMethodChannel*, FlMethodCall* call, gpointer data) {
      auto* self = static_cast<DesktopApplication*>(data);
      if (g_strcmp0(fl_method_call_get_name(call), "takePending") != 0) {
        fl_method_call_respond_not_implemented(call, nullptr);
        return;
      }
      g_autoptr(FlValue) args = fl_value_new_list();
      for (const auto& arg : self->pending_arguments_) {
        fl_value_append_take(args, fl_value_new_string(arg.c_str()));
      }
      self->pending_arguments_.clear();
      fl_method_call_respond_success(call, args, nullptr);
    }, this, nullptr);

    fl_register_plugins(FL_PLUGIN_REGISTRY(view));
    gtk_widget_grab_focus(GTK_WIDGET(view));
    gtk_window_present(window->widget);
  }

  Window* Find(int64_t id) const {
    auto found = windows_.find(id);
    return found == windows_.end() ? nullptr : found->second.get();
  }

  Window* AddWindow(FlView* view, const char* kind, FlValue* args) {
    auto* widget = GTK_WINDOW(gtk_application_window_new(application_));
    const auto id = fl_view_get_id(view);
    auto entry = std::make_unique<Window>(Window{this, widget, view, id, kind});
    Window* window = entry.get();
    windows_.emplace(id, std::move(entry));
    const char* title = String(Field(args, "title"), KD_PRODUCT_NAME);
    gtk_window_set_title(widget, *title ? title : KD_PRODUCT_NAME);
    G_GNUC_BEGIN_IGNORE_DEPRECATIONS
    gtk_window_set_wmclass(widget, KD_APPLICATION_ID, KD_APPLICATION_ID);
    G_GNUC_END_IGNORE_DEPRECATIONS

    if (!HasScreenPositions()) {
      auto* header = GTK_HEADER_BAR(gtk_header_bar_new());
      gtk_header_bar_set_show_close_button(header, TRUE);
      gtk_window_set_titlebar(widget, GTK_WIDGET(header));
      gtk_header_bar_set_title(header, gtk_window_get_title(widget));
      gtk_widget_show(GTK_WIDGET(header));
    }
    gtk_window_set_default_size(widget, Number(args, "width", 1200), Number(args, "height", 760));
    gtk_window_set_resizable(widget, Boolean(args, "resizable", true));
    gtk_window_set_keep_above(widget, Boolean(args, "alwaysOnTop", false));
    gtk_window_set_type_hint(widget, Boolean(args, "minimizable", args == nullptr)
                                         ? GDK_WINDOW_TYPE_HINT_NORMAL : GDK_WINDOW_TYPE_HINT_DIALOG);
    if (args) SetMinSize(widget, args, "minWidth", "minHeight");
    if (HasScreenPositions() && Field(args, "x") && Field(args, "y")) {
      gtk_window_move(widget, Number(args, "x"), Number(args, "y"));
    } else {
      gtk_window_set_position(widget, GTK_WIN_POS_CENTER);
    }
    gtk_window_set_focus_on_map(widget, Boolean(args, "activate", true));

    // Observe delete-event before the embedding registers its default exit handler.
    g_signal_connect(widget, "delete-event", G_CALLBACK(+[](
        GtkWidget*, GdkEvent*, gpointer data) -> gboolean {
      auto* window = static_cast<Window*>(data);
      auto* self = window->application;
      if (self->ready_) {
        self->SendWindowEvent(window, "windowCloseRequested");
      } else {
        self->Quit();
      }
      return TRUE;
    }), window);
    g_signal_connect(widget, "notify::is-active", G_CALLBACK(+[](
        GtkWindow* widget, GParamSpec*, gpointer data) {
      auto* window = static_cast<Window*>(data);
      window->application->SendWindowEvent(window, "windowFocusChanged", "focused",
                                           gtk_window_is_active(widget));
    }), window);
    g_signal_connect(widget, "window-state-event", G_CALLBACK(+[](
        GtkWidget*, GdkEventWindowState* state, gpointer data) -> gboolean {
      auto* window = static_cast<Window*>(data);
      if (state->changed_mask & GDK_WINDOW_STATE_FULLSCREEN) {
        window->application->SendWindowEvent(window, "fullscreenChanged", "value",
            (state->new_window_state & GDK_WINDOW_STATE_FULLSCREEN) != 0);
      }
      return FALSE;
    }), window);
    g_signal_connect(widget, "destroy", G_CALLBACK(+[](GtkWidget* widget, gpointer data) {
      auto* window = static_cast<Window*>(data);
      auto* self = window->application;
      self->SendWindowEvent(window, "windowClosed");
      g_signal_handlers_disconnect_by_data(widget, window);
      self->windows_.erase(window->id);
    }), window);
    gtk_container_add(GTK_CONTAINER(widget), GTK_WIDGET(view));
    gtk_widget_show(GTK_WIDGET(view));
    return window;
  }

  void SendWindowEvent(Window* window, const char* method, const char* key = nullptr, bool value = false) {
    if (!ready_ || closing_) return;
    g_autoptr(FlValue) args = fl_value_new_map();
    Put(args, "viewId", fl_value_new_int(window->id));
    if (key) Put(args, key, fl_value_new_bool(value));
    fl_method_channel_invoke_method(windows_channel_, method, args, nullptr, nullptr, nullptr);
  }

  void AddSnapshot(FlValue* list, GdkWindow* gdk_window, Window* window) const {
    GdkRectangle frame = {};
    gdk_window_get_frame_extents(gdk_window, &frame);
    int x = 0, y = 0;
    gdk_window_get_origin(gdk_window, &x, &y);
    int width = gdk_window_get_width(gdk_window);
    int height = gdk_window_get_height(gdk_window);
    if (window) {
      auto* view = GTK_WIDGET(window->view);
      int view_x = 0, view_y = 0;
      gtk_widget_translate_coordinates(view, GTK_WIDGET(window->widget), 0, 0, &view_x, &view_y);
      x += view_x;
      y += view_y;
      width = gtk_widget_get_allocated_width(view);
      height = gtk_widget_get_allocated_height(view);
    }
    auto* item = fl_value_new_map();
    Put(item, "viewId", fl_value_new_int(window ? window->id : -1));
    Put(item, "kind", fl_value_new_string(window ? window->kind.c_str() : "foreign"));
    Put(item, "x", fl_value_new_int(x));
    Put(item, "y", fl_value_new_int(y));
    Put(item, "width", fl_value_new_int(width));
    Put(item, "height", fl_value_new_int(height));
    Put(item, "frameX", fl_value_new_int(frame.x));
    Put(item, "frameY", fl_value_new_int(frame.y));
    Put(item, "frameWidth", fl_value_new_int(frame.width));
    Put(item, "frameHeight", fl_value_new_int(frame.height));
    Put(item, "scale", fl_value_new_float(1));
    Put(item, "focused", fl_value_new_bool(window && gtk_window_is_active(window->widget)));
    Put(item, "fullscreen", fl_value_new_bool((gdk_window_get_state(gdk_window) & GDK_WINDOW_STATE_FULLSCREEN) != 0));
    fl_value_append_take(list, item);
  }

  FlValue* Snapshot() const {
    auto* value = fl_value_new_map();
    auto* stack = fl_value_new_list();
    auto* pointer = fl_value_new_map();
    int x = 0, y = 0;
    std::map<GdkWindow*, Window*> visible;
    for (const auto& [id, window] : windows_) {
      auto* gdk_window = gtk_widget_get_window(GTK_WIDGET(window->widget));
      if (gdk_window && gdk_window_is_viewable(gdk_window)) visible.emplace(gdk_window, window.get());
    }
    if (HasScreenPositions()) {
      auto* display = gdk_display_get_default();
      GdkScreen* screen = nullptr;
      auto* device = gdk_seat_get_pointer(gdk_display_get_default_seat(display));
      if (device) gdk_device_get_position(device, &screen, &x, &y);
      if (screen) {
        GList* windows = gdk_screen_get_window_stack(screen);
        for (auto* element = g_list_last(windows); element; element = element->prev) {
          auto* gdk_window = GDK_WINDOW(element->data);
          auto entry = visible.find(gdk_window);
          if (gdk_window_is_viewable(gdk_window)) {
            AddSnapshot(stack, gdk_window, entry == visible.end() ? nullptr : entry->second);
          }
          if (entry != visible.end()) visible.erase(entry);
        }
        g_list_free_full(windows, g_object_unref);
      }
    }
    for (const auto& [gdk_window, window] : visible) AddSnapshot(stack, gdk_window, window);
    Put(pointer, "x", fl_value_new_int(x));
    Put(pointer, "y", fl_value_new_int(y));
    Put(value, "pointer", pointer);
    Put(value, "windows", stack);
    return value;
  }

  void WindowCall(FlMethodCall* call) {
    const std::string method = fl_method_call_get_name(call);
    FlValue* args = fl_method_call_get_args(call);
    g_autoptr(FlValue) result = nullptr;
    if (method == "capabilities") {
      ready_ = true;
      result = fl_value_new_map();
      Put(result, "platform", fl_value_new_string("linux"));
      Put(result, "multiView", fl_value_new_bool(true));
      Put(result, "mainViewId", fl_value_new_int(main_id_));
      Put(result, "chromeHeight", fl_value_new_float(40));
      Put(result, "screenPositions", fl_value_new_bool(HasScreenPositions()));
    } else if (method == "snapshot") {
      result = Snapshot();
    } else if (method == "createWindow") {
      FlView* view = fl_view_new_for_engine(engine_);
      auto* window = AddWindow(view, String(Field(args, "kind"), "aux"), args);
      gtk_widget_grab_focus(GTK_WIDGET(view));
      gtk_widget_show(GTK_WIDGET(window->widget));
      if (Boolean(args, "activate", true)) gtk_window_present(window->widget);
      result = fl_value_new_map();
      Put(result, "viewId", fl_value_new_int(window->id));
    } else if (method == "setAppearance") {
      auto* settings = gtk_settings_get_default();
      const char* appearance = String(Field(args, "value"), "system");
      if (g_str_equal(appearance, "system")) {
        gtk_settings_reset_property(settings, "gtk-application-prefer-dark-theme");
      } else {
        g_object_set(settings, "gtk-application-prefer-dark-theme", g_str_equal(appearance, "dark"), nullptr);
      }
    } else if (method == "quit") {
      fl_method_call_respond_success(call, nullptr, nullptr);
      Quit();
      return;
    } else if (method == "setImeSuppressed") {
      result = fl_value_new_bool(false);
    } else if (method != "showGhost" && method != "hideGhost") {
      auto* entry = Find(Number(args, "viewId", -1));
      if (entry) {
        auto* window = entry->widget;
        if (method == "closeWindow") {
          g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, +[](gpointer data) -> gboolean {
            gtk_widget_destroy(GTK_WIDGET(data));
            return G_SOURCE_REMOVE;
          }, g_object_ref(window), g_object_unref);
        } else if (method == "focusWindow") {
          gtk_window_present(window);
        } else if (method == "setTitle") {
          const char* title = String(Field(args, "title"), KD_PRODUCT_NAME);
          gtk_window_set_title(window, title);
          auto* header = gtk_window_get_titlebar(window);
          if (GTK_IS_HEADER_BAR(header)) gtk_header_bar_set_title(GTK_HEADER_BAR(header), title);
        } else if (method == "setFullscreen") {
          if (Boolean(args, "value", false)) gtk_window_fullscreen(window);
          else gtk_window_unfullscreen(window);
        } else if (method == "setMinSize") {
          SetMinSize(window, args, "width", "height");
        } else if (method == "setContentSize") {
          gtk_window_resize(window, std::max(1, static_cast<int>(Number(args, "width"))),
                                     std::max(1, static_cast<int>(Number(args, "height"))));
        } else if (method == "moveWindow") {
          if (HasScreenPositions()) gtk_window_move(window, Number(args, "x"), Number(args, "y"));
        } else if (method == "zoomWindow") {
          if (gtk_window_is_maximized(window)) gtk_window_unmaximize(window);
          else gtk_window_maximize(window);
        } else if (method == "startWindowDrag") {
          auto* display = gtk_widget_get_display(GTK_WIDGET(window));
          auto* device = gdk_seat_get_pointer(gdk_display_get_default_seat(display));
          int x = 0, y = 0;
          if (HasScreenPositions() && device) gdk_device_get_position(device, nullptr, &x, &y);
          gtk_window_begin_move_drag(window, 1, x, y, gtk_get_current_event_time());
        } else {
          fl_method_call_respond_not_implemented(call, nullptr);
          return;
        }
      }
    }
    fl_method_call_respond_success(call, result, nullptr);
  }

  GtkApplication* application_;
  FlEngine* engine_ = nullptr;
  FlMethodChannel* windows_channel_ = nullptr;
  FlMethodChannel* guest_channel_ = nullptr;
  int64_t main_id_ = -1;
  bool ready_ = false;
  bool closing_ = false;
  std::map<int64_t, std::unique_ptr<Window>> windows_;
  std::vector<std::string> pending_arguments_;
};

}  // namespace

int main(int argc, char** argv) {
  g_set_prgname(KD_APPLICATION_ID);
  g_set_application_name(KD_PRODUCT_NAME);
  return DesktopApplication().Run(argc, argv);
}
