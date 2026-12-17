// SPDX-License-Identifier: Apache-2.0
#pragma once

#include <cstddef>
#include <cstdint>

namespace display {
constexpr uint32_t slot_count = 4;
constexpr uint32_t version = 1;
constexpr size_t block_size = 128;

struct Mode {
    uint32_t width, height, hz;
};

struct Record {
    uint32_t slot;
    Mode mode;
};

struct Packet {
    uint32_t version;
    Record display;
};

struct Inventory {
    uint32_t version;
    Record displays[slot_count];
};

struct Endpoint {
    Packet packet;
    uint32_t adapter_low;
    int32_t adapter_high;
    uint32_t target;
};

static_assert(sizeof(Packet) == 20 && sizeof(Inventory) == 68 && sizeof(Endpoint) == 32);

constexpr bool valid(Mode mode) {
    return mode.width >= 320 && mode.height >= 320 &&
           mode.width <= 3840 && mode.height <= 3840 &&
           (mode.width <= 2400 || mode.height <= 2400) &&
           mode.width % 2 == 0 && mode.height % 2 == 0 &&
           (mode.hz == 60 || mode.hz == 120 || mode.hz == 144);
}

constexpr uint32_t total(uint32_t active, uint32_t blank) {
    return ((active + blank + 49) / 50) * 50;
}

constexpr uint32_t horizontal(Mode mode) { return total(mode.width, 160); }
constexpr uint32_t vertical(Mode mode) { return total(mode.height, 30); }
constexpr uint64_t clock(Mode mode) {
    return uint64_t{horizontal(mode)} * vertical(mode) * mode.hz;
}

struct Edid {
    uint8_t bytes[2 * block_size];
    uint32_t size;
};

Edid make_edid(Record record);
bool read_edid(const uint8_t* data, size_t size, Mode& mode);
}  // namespace display
