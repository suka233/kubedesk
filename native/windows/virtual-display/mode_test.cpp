// SPDX-License-Identifier: Apache-2.0
#include "mode.h"

#include <cassert>
#include <cstdio>
#include <cstring>
#include <initializer_list>

int main(int argc, char** argv) {
    using namespace display;
    if (argc == 2 && std::strcmp(argv[1], "--edid-3840x2400-144") == 0) {
        const auto edid = make_edid({1, {3840, 2400, 144}});
        for (uint32_t i = 0; i < edid.size; ++i) {
            std::printf("%02x", static_cast<unsigned>(edid.bytes[i]));
        }
        std::puts("");
        return 0;
    }
    for (const auto size : {Mode{1920, 1080, 60}, Mode{2560, 1440, 60},
                            Mode{3840, 2400, 60}, Mode{2400, 3840, 60}}) {
        for (uint32_t hz : {60u, 120u, 144u}) {
            const Mode mode = {size.width, size.height, hz};
            assert(valid(mode));
            for (uint32_t slot = 1; slot <= slot_count; ++slot) {
                auto edid = make_edid({slot, mode});
                assert(edid.bytes[10] == slot && edid.bytes[12] == slot);
                assert(edid.size == (clock(mode) > 655350000 ? 256u : 128u));
                Mode parsed = {};
                assert(read_edid(edid.bytes, edid.size, parsed));
                assert(parsed.width == mode.width && parsed.height == mode.height && parsed.hz == hz);
                edid.bytes[edid.size - 1] ^= 1;
                assert(!read_edid(edid.bytes, edid.size, parsed));
            }
        }
    }
    assert(!valid({3840, 2402, 60}) && !valid({5120, 2880, 60}));
    assert(!valid({1921, 1080, 60}) && !valid({1920, 1080, 59}));
}
