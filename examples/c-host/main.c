#define _POSIX_C_SOURCE 200809L
#include "kubedesk.h"

#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

struct App {
    KdClient *client;
    atomic_bool started;
    atomic_bool failed;
    atomic_bool stopped;
};

static void print_error(KdClient *client) {
    char *message = kd_last_error(client);
    fprintf(stderr, "%s\n", message ? message : "no diagnostic available");
    kd_string_free(message);
}

static void on_event(void *context, const char *json) {
    struct App *app = context;
    puts(json);
    fflush(stdout);
    if (strstr(json, "\"error\":")) {
        atomic_store(&app->failed, true);
        return;
    }
    /* IDs are chosen by this example. A production host should parse JSON. */
    if (strstr(json, "\"id\":1,")) {
        if (kd_client_host_start(app->client, 2,
            "{\"approval\":\"auto\",\"one_time_password\":true,\"permissions\":[\"chat\"]}") != 0) {
            atomic_store(&app->failed, true);
        }
    } else if (strstr(json, "\"id\":2,")) {
        atomic_store(&app->started, true);
    } else if (strstr(json, "\"id\":3,")) {
        atomic_store(&app->stopped, true);
    }
}

static double seconds(void) {
    struct timespec value;
    clock_gettime(CLOCK_MONOTONIC, &value);
    return (double)value.tv_sec + (double)value.tv_nsec / 1000000000.0;
}

int main(int argc, char **argv) {
    if (argc < 2 || argc > 4) {
        fprintf(stderr, "usage: c-host '<initialize JSON>' [seconds] [--pattern]\n");
        return 2;
    }
    const double duration = argc >= 3 ? strtod(argv[2], NULL) : 5.0;
    if (duration <= 0.0 || duration > 3600.0) {
        fprintf(stderr, "seconds must be between 0 and 3600\n");
        return 2;
    }
    const bool pattern = argc == 4 && strcmp(argv[3], "--pattern") == 0;
    if (argc == 4 && !pattern) {
        fprintf(stderr, "unknown option\n");
        return 2;
    }
    struct App app = {0};
    app.client = kd_client_create(pattern);
    if (!app.client) { print_error(NULL); return 1; }
    if (kd_client_set_event_callback(app.client, on_event, &app) != 0 ||
        kd_client_initialize(app.client, 1, argv[1]) != 0) {
        print_error(app.client);
        kd_client_destroy(app.client);
        return 1;
    }
    const double deadline = seconds() + 30.0;
    while (!atomic_load(&app.started) && !atomic_load(&app.failed) && seconds() < deadline) {
        if (kd_client_poll(app.client, 10) < 0) { atomic_store(&app.failed, true); }
    }
    if (!atomic_load(&app.started)) { atomic_store(&app.failed, true); }
    const double end = seconds() + duration;
    while (!atomic_load(&app.failed) && seconds() < end) {
        if (kd_client_poll(app.client, 10) < 0) { atomic_store(&app.failed, true); }
    }
    if (kd_client_shutdown(app.client, 3) != 0) { atomic_store(&app.failed, true); }
    const double shutdown_deadline = seconds() + 15.0;
    while (!atomic_load(&app.stopped) && seconds() < shutdown_deadline) {
        if (kd_client_poll(app.client, 10) < 0) { atomic_store(&app.failed, true); break; }
    }
    if (!atomic_load(&app.stopped)) { atomic_store(&app.failed, true); }
    if (atomic_load(&app.failed)) { print_error(app.client); }
    const int destroyed = kd_client_destroy(app.client);
    return atomic_load(&app.failed) || destroyed != 0 ? 1 : 0;
}
