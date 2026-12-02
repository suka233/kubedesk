"""Pixel grids, resampling and image encoders. Standard library only.

An Image is a flat RGBA byte buffer (straight, not premultiplied alpha).
Resampling and colour compositing use integer arithmetic.
"""

import math
import struct
import zlib
from operator import mul


class Image:
    __slots__ = ("w", "h", "px")

    def __init__(self, w, h, px=None):
        self.w = w
        self.h = h
        self.px = px if px is not None else bytearray(w * h * 4)

    def copy(self):
        return Image(self.w, self.h, bytearray(self.px))

    def get(self, x, y):
        i = (y * self.w + x) * 4
        return tuple(self.px[i : i + 4])

    def fill_rect(self, x0, y0, x1, y1, rgba):
        """Set the pixels of [x0, x1) x [y0, y1) to rgba."""
        row = bytes(rgba) * (x1 - x0)
        for y in range(y0, y1):
            i = (y * self.w + x0) * 4
            self.px[i : i + len(row)] = row


# ---------------------------------------------------------------- master ---


class Master:
    """The text description of an icon: a palette plus named pixel grids."""

    def __init__(self, name, colors, background, background_bottom, grids):
        self.name = name
        self.colors = colors  # char -> (r, g, b, a)
        self.background = background  # top of the plate, as (r, g, b, a)
        self.background_bottom = background_bottom
        self.grids = grids  # name -> list of equal-length strings

    def size(self, grid):
        return len(self.grids[grid])


def parse_master(text):
    """Parse a master file.

    Lines starting with ';' and blank lines are ignored outside grids.
      name <text>
      color <char> <rrggbb>
      background <top-char> [<bottom-char>]
      grid <name> <rows>      -- followed by <rows> rows of <rows> characters
    A single background colour makes a solid plate.
    In a grid, '.' is transparent and every other character is a palette key.
    """
    colors = {}
    name = ""
    background = None
    grids = {}
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        line = lines[i].strip()
        i += 1
        if not line or line.startswith(";"):
            continue
        parts = line.split()
        if parts[0] == "name":
            name = " ".join(parts[1:])
        elif parts[0] == "color":
            c = parts[2].lstrip("#")
            colors[parts[1]] = (int(c[0:2], 16), int(c[2:4], 16), int(c[4:6], 16), 255)
        elif parts[0] == "background":
            background = parts[1:]
            if len(background) not in (1, 2):
                raise ValueError("background needs one or two palette colours")
        elif parts[0] == "grid":
            n = int(parts[2])
            rows = [lines[i + k].strip() for k in range(n)]
            i += n
            for r in rows:
                if len(r) != n:
                    raise ValueError(f"grid {parts[1]}: row {r!r} is not {n} wide")
                for ch in r:
                    if ch != "." and ch not in colors:
                        raise ValueError(f"grid {parts[1]}: unknown colour {ch!r}")
            grids[parts[1]] = rows
        else:
            raise ValueError(f"unknown line: {line!r}")
    if background is None:
        raise ValueError("background colour missing")
    for key in background:
        if key not in colors:
            raise ValueError(f"background: unknown colour {key!r}")
    return Master(name, colors, colors[background[0]], colors[background[-1]], grids)


def render_grid(rows, colors):
    """One pixel per cell; '.' stays transparent."""
    n = len(rows)
    img = Image(len(rows[0]), n)
    for y, r in enumerate(rows):
        for x, ch in enumerate(r):
            if ch != ".":
                i = (y * img.w + x) * 4
                img.px[i : i + 4] = bytes(colors[ch])
    return img


def vertical_gradient(w, h, top, bottom):
    """Interpolate the plate colours between the first and last pixel rows."""
    img = Image(w, h)
    if top == bottom:
        img.fill_rect(0, 0, w, h, top)
        return img
    span = max(1, h - 1)
    for y in range(h):
        color = tuple((a * (span - y) + b * y + span // 2) // span for a, b in zip(top, bottom))
        img.fill_rect(0, y, w, y + 1, color)
    return img


# ------------------------------------------------------------ resampling ---


def scale_nearest(img, k):
    """Integer enlargement, every pixel becomes a k x k block."""
    if k == 1:
        return img.copy()
    out = Image(img.w * k, img.h * k)
    stride = img.w * 4
    for y in range(img.h):
        row = bytearray()
        for x in range(img.w):
            row += bytes(img.px[y * stride + x * 4 : y * stride + x * 4 + 4]) * k
        block = bytes(row) * k
        o = y * k * out.w * 4
        out.px[o : o + len(block)] = block
    return out


def _axis_weights(src, dst):
    """For each destination index, the (source index, weight) pairs covering it.

    Weights are integers; they add up to `src` for every destination pixel,
    because each destination pixel spans src/dst source pixels.
    """
    table = []
    for d in range(dst):
        lo = d * src
        hi = (d + 1) * src
        first = lo // dst
        last = (hi - 1) // dst
        pairs = []
        for s in range(first, last + 1):
            w = min(hi, (s + 1) * dst) - max(lo, s * dst)
            if w > 0:
                pairs.append((s, w))
        table.append(pairs)
    return table


def area_resize(img, w, h):
    """Area-average resampling, in premultiplied alpha, exact integer maths."""
    xs = _axis_weights(img.w, w)
    ys = _axis_weights(img.h, h)
    # Premultiplied channels of the source: (r*a, g*a, b*a, a).
    sw, sh = img.w, img.h
    src = img.px
    pre = [None] * (sw * sh)
    for i in range(sw * sh):
        r, g, b, a = src[i * 4 : i * 4 + 4]
        pre[i] = (r * a, g * a, b * a, a)
    # Horizontal pass: keep integer sums, scaled by sw.
    mid = [None] * (w * sh)
    for y in range(sh):
        base = y * sw
        for x, pairs in enumerate(xs):
            cr = cg = cb = ca = 0
            for s, wt in pairs:
                p = pre[base + s]
                cr += p[0] * wt
                cg += p[1] * wt
                cb += p[2] * wt
                ca += p[3] * wt
            mid[y * w + x] = (cr, cg, cb, ca)
    out = Image(w, h)
    div = sw * sh
    for y, pairs in enumerate(ys):
        for x in range(w):
            cr = cg = cb = ca = 0
            for s, wt in pairs:
                p = mid[s * w + x]
                cr += p[0] * wt
                cg += p[1] * wt
                cb += p[2] * wt
                ca += p[3] * wt
            i = (y * w + x) * 4
            if ca == 0:
                continue
            # ca = sum(alpha * weight); colours are premultiplied by alpha.
            out.px[i] = min(255, (cr + ca // 2) // ca)
            out.px[i + 1] = min(255, (cg + ca // 2) // ca)
            out.px[i + 2] = min(255, (cb + ca // 2) // ca)
            out.px[i + 3] = (ca + div // 2) // div
    return out


def fit(img, size):
    """Resize a square pixel-art image to size x size.

    A whole-number multiple is a plain nearest-neighbour enlargement, which
    keeps every edge sharp. Any other size is resampled by averaging the area
    each destination pixel covers on the source grid.
    """
    if size == img.w:
        return img.copy()
    if size % img.w == 0:
        return scale_nearest(img, size // img.w)
    return area_resize(img, size, size)


def over(dst, src, ox=0, oy=0):
    """Composite src over dst (straight alpha), at offset (ox, oy)."""
    for y in range(src.h):
        dy = y + oy
        if dy < 0 or dy >= dst.h:
            continue
        for x in range(src.w):
            dx = x + ox
            if dx < 0 or dx >= dst.w:
                continue
            si = (y * src.w + x) * 4
            sa = src.px[si + 3]
            if sa == 0:
                continue
            di = (dy * dst.w + dx) * 4
            if sa == 255:
                dst.px[di : di + 4] = src.px[si : si + 4]
                continue
            da = dst.px[di + 3]
            oa = sa * 255 + da * (255 - sa)  # alpha * 255
            if oa == 0:
                continue
            for c in range(3):
                num = src.px[si + c] * sa * 255 + dst.px[di + c] * da * (255 - sa)
                dst.px[di + c] = (num + oa // 2) // oa
            dst.px[di + 3] = (oa + 127) // 255


# ------------------------------------------------------------------ shape ---


def plate_mask(size, radius, supersample=4):
    """Coverage (0-255) of a size x size rounded square, one byte per pixel."""
    mask = bytearray(b"\xff" * (size * size))
    r = radius
    reach = int(r) + 1
    total = supersample * supersample

    def inside(px, py):
        dx = max(r - px, 0, px - (size - r))
        dy = max(r - py, 0, py - (size - r))
        return dx * dx + dy * dy <= r * r

    near = list(range(reach)) + list(range(size - reach, size))
    for y in near:
        for x in near:
            hits = 0
            for sy in range(supersample):
                for sx in range(supersample):
                    if inside(x + (sx + 0.5) / supersample, y + (sy + 0.5) / supersample):
                        hits += 1
            mask[y * size + x] = (hits * 255 + total // 2) // total
    return mask


def superellipse_mask(size, exponent, supersample=4):
    """Coverage of abs(x)**exponent + abs(y)**exponent <= 1 in a square."""
    radius = size / 2
    axis = [
        [abs((p + (s + 0.5) / supersample - radius) / radius) ** exponent for s in range(supersample)]
        for p in range((size + 1) // 2)
    ]
    total = supersample * supersample
    mask = bytearray(size * size)
    for y, vertical in enumerate(axis):
        row = bytearray(b"\xff" * size)
        for x, horizontal in enumerate(axis):
            # The first sample is furthest from the centre. Once the pixel
            # is fully covered, so is the rest of the row between its mirrors.
            if horizontal[0] + vertical[0] <= 1:
                break
            hits = sum(dx + dy <= 1 for dx in horizontal for dy in vertical)
            row[x] = row[size - 1 - x] = (hits * 255 + total // 2) // total
        mirror = size - 1 - y
        mask[y * size : (y + 1) * size] = row
        mask[mirror * size : (mirror + 1) * size] = row
    return mask


def apply_mask(img, mask):
    for i in range(img.w * img.h):
        m = mask[i]
        if m != 255:
            img.px[i * 4 + 3] = (img.px[i * 4 + 3] * m + 127) // 255


def _gaussian_kernel(sigma, fraction=0):
    radius = math.ceil(4 * sigma)
    weights = [math.exp(-0.5 * ((i + fraction) / sigma) ** 2) for i in range(-radius, radius + 1)]
    total = sum(weights)
    return [weight / total for weight in weights]


def _blur_line(line, weights, shift=0):
    """Convolve a line with transparent padding and an optional positive offset."""
    if not any(line):
        return [0] * len(line)
    width = len(weights)
    radius = width // 2
    padded = [0] * (radius + shift) + list(line) + [0] * radius
    return [sum(map(mul, weights, padded[i : i + width])) for i in range(len(line))]


def shadow(size, mask, dy, sigma, opacity):
    """Shift a coverage mask down by dy and apply a separable Gaussian blur."""
    shift = int(dy)
    horizontal = _gaussian_kernel(sigma)
    vertical = _gaussian_kernel(sigma, dy - shift)
    rows = [_blur_line(mask[y * size : (y + 1) * size], horizontal) for y in range(size)]
    cols = [_blur_line(col, vertical, shift) for col in zip(*rows)]
    img = Image(size, size)
    img.px[3::4] = bytes(int(coverage * opacity + 0.5) for row in zip(*cols) for coverage in row)
    return img


# --------------------------------------------------------------- encoders ---


def _chunk(kind, data):
    body = kind + data
    return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)


def encode_png(img, alpha=True):
    """PNG bytes. alpha=False writes 8-bit RGB and drops the alpha channel."""
    if alpha:
        stride = img.w * 4
        pixels = img.px
        colour_type = 6
    else:
        stride = img.w * 3
        pixels = bytearray()
        for i in range(0, len(img.px), 4):
            pixels += img.px[i : i + 3]
        colour_type = 2
    raw = bytearray()
    prev = bytes(stride)
    for y in range(img.h):
        row = bytes(pixels[y * stride : (y + 1) * stride])
        raw.append(2)  # filter: up
        raw += bytes((a - b) & 0xFF for a, b in zip(row, prev))
        prev = row
    return (
        b"\x89PNG\r\n\x1a\n"
        + _chunk(b"IHDR", struct.pack(">IIBBBBB", img.w, img.h, 8, colour_type, 0, 0, 0))
        + _chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + _chunk(b"IEND", b"")
    )


def decode_png(data):
    """Read back a PNG written by encode_png (8-bit RGB or RGBA, any filter)."""
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    pos = 8
    idat = b""
    w = h = ctype = None
    while pos < len(data):
        (n,) = struct.unpack(">I", data[pos : pos + 4])
        kind = data[pos + 4 : pos + 8]
        body = data[pos + 8 : pos + 8 + n]
        pos += 12 + n
        if kind == b"IHDR":
            w, h, depth, ctype, _, _, _ = struct.unpack(">IIBBBBB", body)
            assert depth == 8 and ctype in (2, 6)
        elif kind == b"IDAT":
            idat += body
    bpp = 4 if ctype == 6 else 3
    raw = zlib.decompress(idat)
    stride = w * bpp
    rows = []
    prev = bytearray(stride)
    p = 0
    for _ in range(h):
        f = raw[p]
        line = bytearray(raw[p + 1 : p + 1 + stride])
        p += 1 + stride
        for i in range(stride):
            left = line[i - bpp] if i >= bpp else 0
            up = prev[i]
            ul = prev[i - bpp] if i >= bpp else 0
            if f == 1:
                line[i] = (line[i] + left) & 255
            elif f == 2:
                line[i] = (line[i] + up) & 255
            elif f == 3:
                line[i] = (line[i] + (left + up) // 2) & 255
            elif f == 4:
                pa, pb, pc = abs(up - ul), abs(left - ul), abs(left + up - 2 * ul)
                pr = left if pa <= pb and pa <= pc else (up if pb <= pc else ul)
                line[i] = (line[i] + pr) & 255
        rows.append(line)
        prev = line
    img = Image(w, h)
    for y, line in enumerate(rows):
        for x in range(w):
            i = (y * w + x) * 4
            if bpp == 4:
                img.px[i : i + 4] = line[x * 4 : x * 4 + 4]
            else:
                img.px[i : i + 3] = line[x * 3 : x * 3 + 3]
                img.px[i + 3] = 255
    return img


def png_info(data):
    """(width, height, colour type) from the header of a PNG."""
    w, h, _, ctype = struct.unpack(">IIBB", data[16:26])
    return w, h, ctype


def encode_ico(entries):
    """ICO bytes from [(Image, uses_png)]. Entries of 256 pixels are PNG-coded,
    smaller ones are 32-bit BMP, as classic Windows icon files do."""
    blobs = []
    for img in entries:
        if img.w >= 256:
            blobs.append(encode_png(img))
            continue
        header = struct.pack("<IiiHHIIiiII", 40, img.w, img.h * 2, 1, 32, 0, 0, 0, 0, 0, 0)
        pixels = bytearray()
        for y in range(img.h - 1, -1, -1):
            for x in range(img.w):
                r, g, b, a = img.get(x, y)
                pixels += bytes((b, g, r, a))
        mask_stride = ((img.w + 31) // 32) * 4
        blobs.append(header + bytes(pixels) + bytes(mask_stride * img.h))
    out = struct.pack("<HHH", 0, 1, len(entries))
    offset = 6 + 16 * len(entries)
    for img, blob in zip(entries, blobs):
        out += struct.pack(
            "<BBBBHHII",
            0 if img.w >= 256 else img.w,
            0 if img.h >= 256 else img.h,
            0,
            0,
            1,
            32,
            len(blob),
            offset,
        )
        offset += len(blob)
    return out + b"".join(blobs)


def parse_ico(data):
    """[(width, height, bit count, is_png)] for each entry of an ICO file."""
    reserved, kind, count = struct.unpack("<HHH", data[:6])
    assert reserved == 0 and kind == 1
    out = []
    for i in range(count):
        w, h, _, _, _, bits, size, offset = struct.unpack("<BBBBHHII", data[6 + 16 * i : 22 + 16 * i])
        blob = data[offset : offset + size]
        is_png = blob[:8] == b"\x89PNG\r\n\x1a\n"
        if is_png:
            pw, ph, _ = png_info(blob)
        else:
            pw, ph = struct.unpack("<ii", blob[4:12])
            ph //= 2
        out.append((pw, ph, bits, is_png))
        assert (w or 256) == pw and (h or 256) == ph
    return out
