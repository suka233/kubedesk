#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

#define ALSA_SYMBOL(name) #name,
static const char *const symbols[] = {
#include "alsa_symbols.h"
};
#undef ALSA_SYMBOL

enum { SYMBOL_COUNT = sizeof(symbols) / sizeof(symbols[0]) };

extern __attribute__((visibility("hidden")))
void *kd_alsa_functions[SYMBOL_COUNT];

__attribute__((visibility("hidden")))
int kd_alsa_load(const char *library, char *error, size_t error_size) {
    void *handle = dlopen(library, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        // dlerror() names the library.
        snprintf(error, error_size, "%s", dlerror());
        return -1;
    }

    void *resolved[SYMBOL_COUNT];
    dlerror();
    for (size_t i = 0; i < SYMBOL_COUNT; ++i) {
        resolved[i] = dlsym(handle, symbols[i]);
        if (!resolved[i]) {
            const char *reason = dlerror();
            snprintf(error, error_size, "%s: missing symbol %s (%s)",
                     library, symbols[i], reason ? reason : "resolved to a null address");
            dlclose(handle);
            return -1;
        }
    }

    // The caller publishes readiness after this copy. Keep the handle open
    // for the lifetime of the function pointers.
    memcpy(kd_alsa_functions, resolved, sizeof(resolved));
    return 0;
}
