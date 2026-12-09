"""Check the decoded RGBA PNG produced by the command-line controller."""

import struct
import zlib


def paeth(left, above, corner):
    estimate = left + above - corner
    dl, da, dc = abs(estimate - left), abs(estimate - above), abs(estimate - corner)
    if dl <= da and dl <= dc:
        return left
    return above if da <= dc else corner


def png_rows(path):
    data = path.read_bytes()
    if len(data) < 33 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        raise ValueError("Expected a controller PNG")
    width, height, depth, color, compression, filtering, interlace = struct.unpack_from(
        ">IIBBBBB", data, 16
    )
    if (depth, color, compression, filtering, interlace) != (8, 6, 0, 0, 0):
        raise ValueError("Expected non-interlaced 8-bit RGBA pixels")
    if not (96 <= width <= 4096 and 32 <= height <= 4096):
        raise ValueError("Unexpected PNG dimensions")
    compressed = bytearray()
    offset = 8
    while offset + 12 <= len(data):
        size, kind = struct.unpack_from(">I4s", data, offset)
        if offset + 12 + size > len(data):
            raise ValueError("Truncated PNG chunk")
        if kind == b"IDAT":
            compressed.extend(data[offset + 8:offset + 8 + size])
        if kind == b"IEND":
            break
        offset += 12 + size
    else:
        raise ValueError("Missing PNG IEND")

    stride = width * 4
    expected = (stride + 1) * height
    inflater = zlib.decompressobj()
    try:
        scanlines = inflater.decompress(compressed, expected + 1)
    except zlib.error as error:
        raise ValueError("Could not decompress the controller PNG") from error
    if len(scanlines) != expected or not inflater.eof:
        raise ValueError("Incorrect PNG scanline length")
    rows = []
    above = bytearray(stride)
    for offset in range(0, expected, stride + 1):
        filter_type = scanlines[offset]
        row = bytearray(scanlines[offset + 1:offset + 1 + stride])
        if filter_type > 4:
            raise ValueError("Unknown PNG filter")
        if filter_type:
            for i, value in enumerate(row):
                left = row[i - 4] if i >= 4 else 0
                corner = above[i - 4] if i >= 4 else 0
                if filter_type == 1:
                    predictor = left
                elif filter_type == 2:
                    predictor = above[i]
                elif filter_type == 3:
                    predictor = (left + above[i]) // 2
                else:
                    predictor = paeth(left, above[i], corner)
                row[i] = (value + predictor) & 255
        rows.append(row)
        above = row
    return width, height, rows


def near_black(row, x):
    red, green, blue, alpha = row[x * 4:x * 4 + 4]
    return alpha >= 128 and max(red, green, blue) <= 28


def fixture_color(row, x):
    red, green, blue, alpha = row[x * 4:x * 4 + 4]
    return alpha >= 128 and min(green, blue) >= 150 and min(green, blue) - red >= 55


def check_frame(path, *, check_corners=True):
    width, height, rows = png_rows(path)
    # The turquoise editor is centered and taller than the menu-bar offset.
    expected_scene = any(
        sum(fixture_color(rows[y], x) for x in range(width // 2 - 40, width // 2 + 40, 4)) >= 18
        for y in range(height // 2 - 10, height // 2 + 11, 4)
    )
    samples = range(width // 10, width * 9 // 10, 4)
    longest_band = band = 0
    for row in rows[:min(48, height // 8)]:
        black = sum(near_black(row, x) for x in samples)
        band = band + 1 if black * 10 >= len(samples) * 9 else 0
        longest_band = max(longest_band, band)

    result = {
        "test_window_visible": expected_scene,
        "top_band_rows": longest_band,
        "black_top_band": longest_band >= 4,
    }
    if not check_corners:
        return result

    corners = {}
    for name, right, bottom in [
        ("top-left", False, False),
        ("top-right", True, False),
        ("bottom-left", False, True),
        ("bottom-right", True, True),
    ]:
        corners[name] = sum(
            near_black(rows[height - 1 - y if bottom else y], width - 1 - x if right else x)
            for y in range(8)
            for x in range(8 - y)
        )
    result.update({
        "black_pixels_by_corner": corners,
        "black_corners": [corner for corner, count in corners.items() if count >= 5],
    })
    return result
