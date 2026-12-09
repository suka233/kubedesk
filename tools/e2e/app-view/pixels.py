"""Check the decoded RGBA PNG produced by the command-line controller."""

import math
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


def raw_rows(path):
    with path.open("rb") as file:
        width, height, stride = map(int, file.readline(100).split())
        if not (640 <= width <= 4096 and 360 <= height <= 4096 and width * 4 <= stride <= 32768):
            raise ValueError("Unexpected raw window dimensions")
        data = file.read()
    if len(data) != stride * height:
        raise ValueError("Truncated raw window frame")
    rows = [data[offset:offset + width * 4] for offset in range(0, len(data), stride)]
    return width, height, rows


def timecode(width, rows):
    scale = lambda point: point * width // 640
    row = rows[scale(28)]
    fields = bytearray(7)
    for index in range(56):
        green = row[scale(28 + index * 8) * 4 + 1]
        if 95 < green < 160:
            return None
        fields[index // 8] = (fields[index // 8] << 1) | (green >= 160)
    crc = 0
    for value in fields[1:6]:
        crc ^= value
        for _ in range(8):
            crc = ((crc << 1) & 255) ^ (7 if crc & 128 else 0)
    if fields[0] != 0xa7 or fields[-1] != crc:
        return None
    return int.from_bytes(fields[1:6], "big")


def text_psnr(width, raw, decoded):
    # The fixture draws neutral, fine text in this rectangle. Luma still
    # accounts for any tints introduced by the capture or codec.
    x1, y1, x2, y2 = (point * width // 640 for point in (24, 56, 480, 312))
    error = 0.0
    for y in range(y1, y2):
        reference, comparison = raw[y], decoded[y]
        for offset in range(x1 * 4, x2 * 4, 4):
            red = reference[offset + 2] - comparison[offset]
            green = reference[offset + 1] - comparison[offset + 1]
            blue = reference[offset] - comparison[offset + 2]
            error += (0.2126 * red + 0.7152 * green + 0.0722 * blue) ** 2
    mse = error / ((x2 - x1) * (y2 - y1))
    return {"text_psnr_db": 10 * math.log10(255 ** 2 / mse) if mse else None, "text_exact": mse == 0}


def latency_quality(output, references):
    pairs, rejected = [], []
    for reference in references:
        rw, rh, raw = raw_rows(output / reference["raw"])
        dw, dh, decoded = png_rows(output / reference["decoded"])
        stamp = reference["timecode_ms"]
        if ((rw, rh) != (dw, dh)
                or stamp is None or timecode(rw, raw) != stamp or timecode(dw, decoded) != stamp):
            rejected.append(reference)
            continue
        pairs.append(dict(reference, **text_psnr(rw, raw, decoded)))
    if not pairs:
        raise ValueError("No raw and decoded frames have the same checked timecode")
    return {"matched": pairs, "rejected": rejected}
