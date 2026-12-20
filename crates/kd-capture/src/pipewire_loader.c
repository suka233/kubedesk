#include <dlfcn.h>
#include <stdarg.h>
#include <stdio.h>
#include <pipewire/pipewire.h>

// Every PipeWire function the pipewire crate calls. A static SDK library keeps
// the crate's unused code, so a C host links all of them even though capture
// reaches only a few. F returns a value, V returns nothing, and X is forwarded
// by hand below because it is variadic.
#define PIPEWIRE_FUNCTIONS(F, V, X) \
    V(pw_init, (int *argc, char **argv[]), (argc, argv)) \
    F(struct pw_main_loop *, pw_main_loop_new, (const struct spa_dict *props), (props)) \
    F(struct pw_loop *, pw_main_loop_get_loop, (struct pw_main_loop *loop), (loop)) \
    V(pw_main_loop_destroy, (struct pw_main_loop *loop), (loop)) \
    F(struct pw_context *, pw_context_new, \
      (struct pw_loop *loop, struct pw_properties *props, size_t size), (loop, props, size)) \
    V(pw_context_destroy, (struct pw_context *context), (context)) \
    F(struct pw_core *, pw_context_connect, \
      (struct pw_context *context, struct pw_properties *props, size_t size), (context, props, size)) \
    F(struct pw_core *, pw_context_connect_fd, \
      (struct pw_context *context, int fd, struct pw_properties *props, size_t size), \
      (context, fd, props, size)) \
    F(struct pw_properties *, pw_properties_new_dict, (const struct spa_dict *dict), (dict)) \
    V(pw_properties_free, (struct pw_properties *props), (props)) \
    F(struct pw_stream *, pw_stream_new, \
      (struct pw_core *core, const char *name, struct pw_properties *props), (core, name, props)) \
    V(pw_stream_add_listener, (struct pw_stream *stream, struct spa_hook *listener, \
       const struct pw_stream_events *events, void *data), (stream, listener, events, data)) \
    F(int, pw_stream_connect, (struct pw_stream *stream, enum pw_direction direction, \
      uint32_t target, enum pw_stream_flags flags, const struct spa_pod **params, uint32_t n_params), \
      (stream, direction, target, flags, params, n_params)) \
    F(enum pw_stream_state, pw_stream_get_state, \
      (struct pw_stream *stream, const char **error), (stream, error)) \
    F(struct pw_buffer *, pw_stream_dequeue_buffer, (struct pw_stream *stream), (stream)) \
    F(int, pw_stream_queue_buffer, (struct pw_stream *stream, struct pw_buffer *buffer), (stream, buffer)) \
    V(pw_deinit, (void), ()) \
    F(struct pw_loop *, pw_loop_new, (const struct spa_dict *props), (props)) \
    V(pw_loop_destroy, (struct pw_loop *loop), (loop)) \
    F(int, pw_main_loop_run, (struct pw_main_loop *loop), (loop)) \
    F(int, pw_main_loop_quit, (struct pw_main_loop *loop), (loop)) \
    F(struct pw_properties *, pw_properties_new_string, (const char *args), (args)) \
    F(struct pw_properties *, pw_properties_copy, (const struct pw_properties *properties), (properties)) \
    V(pw_properties_clear, (struct pw_properties *properties), (properties)) \
    F(int, pw_properties_set, (struct pw_properties *properties, const char *key, const char *value), \
      (properties, key, value)) \
    V(pw_proxy_add_listener, (struct pw_proxy *proxy, struct spa_hook *listener, \
       const struct pw_proxy_events *events, void *data), (proxy, listener, events, data)) \
    V(pw_proxy_destroy, (struct pw_proxy *proxy), (proxy)) \
    F(uint32_t, pw_proxy_get_id, (struct pw_proxy *proxy), (proxy)) \
    F(const char *, pw_proxy_get_type, (struct pw_proxy *proxy, uint32_t *version), (proxy, version)) \
    F(struct pw_stream *, pw_stream_new_simple, (struct pw_loop *loop, const char *name, \
      struct pw_properties *props, const struct pw_stream_events *events, void *data), \
      (loop, name, props, events, data)) \
    F(int, pw_stream_disconnect, (struct pw_stream *stream), (stream)) \
    F(int, pw_stream_flush, (struct pw_stream *stream, bool drain), (stream, drain)) \
    F(const char *, pw_stream_get_name, (struct pw_stream *stream), (stream)) \
    F(uint32_t, pw_stream_get_node_id, (struct pw_stream *stream), (stream)) \
    F(const struct pw_properties *, pw_stream_get_properties, (struct pw_stream *stream), (stream)) \
    F(int, pw_stream_set_active, (struct pw_stream *stream, bool active), (stream, active)) \
    F(int, pw_stream_update_params, (struct pw_stream *stream, const struct spa_pod **params, \
      uint32_t n_params), (stream, params, n_params)) \
    X(pw_stream_set_error)

#define FIELD(result, name, parameters, args) __typeof__(&name) name;
#define VOID_FIELD(name, parameters, args) FIELD(void, name, parameters, args)
#define NAMED_FIELD(name) FIELD(void, name, (), ())
static struct pipewire_api {
    PIPEWIRE_FUNCTIONS(FIELD, VOID_FIELD, NAMED_FIELD)
} api;
#undef FIELD
#undef VOID_FIELD
#undef NAMED_FIELD

// Called once before any wrapper can run. Keep the successful handle open for
// the lifetime of the process, including while PipeWire owns stream callbacks.
const char *kd_pipewire_load(void) {
    void *handle = dlopen("libpipewire-0.3.so.0", RTLD_NOW | RTLD_LOCAL);
    if (handle == NULL) {
        const char *error = dlerror();
        return error != NULL ? error : "cannot open libpipewire-0.3.so.0";
    }

    struct pipewire_api resolved;
#define LOAD(result, name, parameters, args) \
    resolved.name = (__typeof__(resolved.name))dlsym(handle, #name); \
    if (resolved.name == NULL) { \
        dlclose(handle); \
        return "libpipewire-0.3.so.0 is missing symbol " #name; \
    }
#define LOAD_VOID(name, parameters, args) LOAD(void, name, parameters, args)
#define LOAD_NAMED(name) LOAD(void, name, (), ())
    PIPEWIRE_FUNCTIONS(LOAD, LOAD_VOID, LOAD_NAMED)
#undef LOAD
#undef LOAD_VOID
#undef LOAD_NAMED
    api = resolved;
    return NULL;
}

// Keep these definitions local to the executable or SDK so the loaded
// library's own calls resolve to its implementations.
#define FORWARD(result, name, parameters, args) \
    __attribute__((visibility("hidden"))) result name parameters { return api.name args; }
#define FORWARD_VOID(name, parameters, args) \
    __attribute__((visibility("hidden"))) void name parameters { api.name args; }
#define BY_HAND(name)
PIPEWIRE_FUNCTIONS(FORWARD, FORWARD_VOID, BY_HAND)

// A variadic call cannot pass its arguments on, so format the message here.
__attribute__((visibility("hidden"))) int pw_stream_set_error(
    struct pw_stream *stream, int res, const char *error, ...) {
    char message[512];
    va_list args;
    va_start(args, error);
    vsnprintf(message, sizeof message, error, args);
    va_end(args);
    return api.pw_stream_set_error(stream, res, "%s", message);
}
