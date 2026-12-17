// SPDX-License-Identifier: Apache-2.0
#include "mode.h"

#include <cstring>

namespace display {
namespace {
constexpr uint8_t header[] = {0, 255, 255, 255, 255, 255, 255, 0};
constexpr uint16_t manufacturer = (11 << 10) | (4 << 5) | 24;  // KDX

void word(uint8_t* bytes, uint32_t value) {
    bytes[0] = static_cast<uint8_t>(value);
    bytes[1] = static_cast<uint8_t>(value >> 8);
}

uint32_t word(const uint8_t* bytes) {
    return uint32_t{bytes[0]} | (uint32_t{bytes[1]} << 8);
}

uint8_t sum(const uint8_t* bytes, size_t size) {
    uint8_t value = 0;
    for (size_t i = 0; i < size; ++i) {
        value = static_cast<uint8_t>(value + bytes[i]);
    }
    return value;
}

void checksum(uint8_t* block) { block[127] = static_cast<uint8_t>(0 - sum(block, 127)); }

void detailed_timing(uint8_t* data, Mode mode) {
    const auto hblank = horizontal(mode) - mode.width;
    const auto vblank = vertical(mode) - mode.height;
    word(data, static_cast<uint32_t>(clock(mode) / 10000));
    data[2] = static_cast<uint8_t>(mode.width);
    data[3] = static_cast<uint8_t>(hblank);
    data[4] = static_cast<uint8_t>(((mode.width >> 8) << 4) | (hblank >> 8));
    data[5] = static_cast<uint8_t>(mode.height);
    data[6] = static_cast<uint8_t>(vblank);
    data[7] = static_cast<uint8_t>(((mode.height >> 8) << 4) | (vblank >> 8));
    data[8] = 48;
    data[9] = 32;
    data[10] = 0x35;
    // Use a stable physical size so a mode change does not change the monitor identity.
    data[12] = 0xf4;  // 500 mm
    data[13] = 0x1a;  // 282 mm
    data[14] = 0x11;
    data[17] = 0x1e;  // Progressive, separate positive sync.
}

void display_id(uint8_t* block, Mode mode) {
    block[0] = 0x70;
    block[1] = 0x13;  // DisplayID 1.3
    block[2] = 23;    // Block header plus one Type I Detailed Timing.
    block[3] = 3;     // Standalone display.
    block[5] = 3;
    block[7] = 20;
    auto* timing = block + 8;
    const auto pixel_clock = static_cast<uint32_t>(clock(mode) / 10000 - 1);
    word(timing, pixel_clock);
    timing[2] = static_cast<uint8_t>(pixel_clock >> 16);
    uint8_t aspect = 0;  // Square when no standard frame aspect matches.
    if (mode.width * 10 == mode.height * 16) {
        aspect = 5;
    } else if (mode.width * 9 == mode.height * 16) {
        aspect = 4;
    } else if (mode.width * 3 == mode.height * 4) {
        aspect = 2;
    }
    timing[3] = static_cast<uint8_t>(0x80 | aspect);  // Preferred.
    word(timing + 4, mode.width - 1);
    word(timing + 6, horizontal(mode) - mode.width - 1);
    word(timing + 8, 0x8000 | (48 - 1));
    word(timing + 10, 32 - 1);
    word(timing + 12, mode.height - 1);
    word(timing + 14, vertical(mode) - mode.height - 1);
    word(timing + 16, 0x8000 | (3 - 1));
    word(timing + 18, 5 - 1);
    block[28] = static_cast<uint8_t>(0 - sum(block + 1, 27));  // DisplayID checksum.
    checksum(block);                                           // EDID extension checksum.
}
}  // namespace

Edid make_edid(Record record) {
    Edid edid = {};
    auto* data = edid.bytes;
    std::memcpy(data, header, sizeof(header));
    data[8] = static_cast<uint8_t>(manufacturer >> 8);
    data[9] = static_cast<uint8_t>(manufacturer);
    word(data + 10, record.slot);
    data[12] = static_cast<uint8_t>(record.slot);  // Stable numeric serial.
    data[17] = 36;  // 2026
    data[18] = 1;
    data[19] = 4;
    data[20] = 0xa5;  // Digital, 8 bits per component, DisplayPort.
    data[21] = 50;
    data[22] = 28;
    data[23] = 120;  // Gamma 2.2.
    data[24] = 0x06;  // sRGB and preferred timing.
    constexpr uint8_t srgb[] = {0xee, 0x91, 0xa3, 0x54, 0x4c, 0x99, 0x26, 0x0f, 0x50, 0x54};
    std::memcpy(data + 25, srgb, sizeof(srgb));
    std::memset(data + 38, 1, 16);  // Unused standard timings.

    Mode base = record.mode;
    if (clock(base) > 655350000) {
        base.hz = 60;
        display_id(data + block_size, record.mode);
        data[126] = 1;
    }
    detailed_timing(data + 54, base);
    data[75] = 0xfc;
    std::memcpy(data + 77, "Virtual LCD 1", 13);
    data[89] = static_cast<uint8_t>('0' + record.slot);
    data[93] = 0x10;
    data[111] = 0x10;
    checksum(data);
    edid.size = static_cast<uint32_t>((1 + data[126]) * block_size);
    return edid;
}

bool read_edid(const uint8_t* data, size_t size, Mode& mode) {
    if (data == nullptr || (size != block_size && size != 2 * block_size) ||
        std::memcmp(data, header, sizeof(header)) != 0 || sum(data, block_size) != 0 ||
        data[126] != size / block_size - 1) {
        return false;
    }
    const auto* timing = data + 54;
    mode.width = timing[2] | (uint32_t{timing[4] & 0xf0u} << 4);
    mode.height = timing[5] | (uint32_t{timing[7] & 0xf0u} << 4);
    uint32_t pixel_clock = word(timing);
    if (data[126]) {
        const auto* extension = data + block_size;
        if (extension[0] != 0x70 || extension[1] != 0x13 || extension[2] != 23 ||
            extension[5] != 3 || extension[7] != 20 ||
            sum(extension + 1, 28) != 0 || sum(extension, block_size) != 0) {
            return false;
        }
        pixel_clock = (word(extension + 8) | (uint32_t{extension[10]} << 16)) + 1;
    }
    const auto pixels = horizontal(mode) * vertical(mode);
    const auto hz = uint64_t{pixel_clock} * 10000 / pixels;
    mode.hz = static_cast<uint32_t>(hz);
    return valid(mode) && clock(mode) == uint64_t{pixel_clock} * 10000;
}
}  // namespace display
