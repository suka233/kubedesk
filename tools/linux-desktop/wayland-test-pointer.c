/* Give the headless test compositor a pointer for its local approval dialog. */
#include <stdio.h>
#include <string.h>
#include <wayland-client.h>

/* The test only needs to create the device. Sway IPC moves and clicks it. */
static const struct wl_interface pointer = {
    .name = "zwlr_virtual_pointer_v1",
    .version = 1,
};
static const struct wl_interface *create_args[] = {&wl_seat_interface, &pointer};
static const struct wl_message manager_methods[] = {
    {"create_virtual_pointer", "?on", create_args},
};
static const struct wl_interface manager = {
    .name = "zwlr_virtual_pointer_manager_v1",
    .version = 1,
    .method_count = 1,
    .methods = manager_methods,
};

static void global(void *data, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version) {
    if (version >= 1 && strcmp(interface, manager.name) == 0) {
        struct wl_proxy **device_manager = data;
        *device_manager = wl_registry_bind(registry, name, &manager, 1);
    }
}

static void global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data;
    (void)registry;
    (void)name;
}

int main(void) {
    struct wl_display *display = wl_display_connect(NULL);
    if (!display) {
        fputs("Could not connect to the test Wayland socket\n", stderr);
        return 1;
    }
    struct wl_proxy *device_manager = NULL;
    struct wl_registry *registry = wl_display_get_registry(display);
    const struct wl_registry_listener listener = {global, global_remove};
    wl_registry_add_listener(registry, &listener, &device_manager);
    if (wl_display_roundtrip(display) < 0 || !device_manager ||
        !wl_proxy_marshal_flags(device_manager, 0, &pointer, 1, 0, NULL, NULL) ||
        wl_display_roundtrip(display) < 0) {
        fputs("Could not create the test pointer on the Wayland seat\n", stderr);
        return 1;
    }
    puts("test pointer ready");
    fflush(stdout);
    while (wl_display_dispatch(display) >= 0) {
    }
    return 0;
}
