"""Checks the renderer example's frame capture: a PNG whose top corners show
the sRGB-encoded clear colour and whose centre shows the lit 3D scene and
the 2D overlay."""
import struct
import sys
import zlib

CLEAR_LINEAR = (0.08, 0.09, 0.14)


def srgb(value):
    encoded = value * 12.92 if value <= 0.0031308 else 1.055 * value ** (1 / 2.4) - 0.055
    return round(encoded * 255)


CLEAR = tuple(srgb(value) for value in CLEAR_LINEAR)


def read_png(path):
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    pos, idat, width, height = 8, b"", 0, 0
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos:pos + 4])
        kind = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            width, height = struct.unpack(">II", body[:8])
        elif kind == b"IDAT":
            idat += body
        pos += 12 + length
    raw = zlib.decompress(idat)
    stride = width * 4 + 1
    return width, height, [raw[y * stride + 1:(y + 1) * stride] for y in range(height)]


def pixel(rows, x, y):
    return tuple(rows[y][x * 4:x * 4 + 4])


width, height, rows = read_png(sys.argv[1])
print(f"capture {width}x{height}, expected clear {CLEAR}")
assert width >= 100 and height >= 100, "capture too small"
for x, y in [(2, 2), (width - 3, 2)]:
    p = pixel(rows, x, y)
    assert all(abs(a - b) <= 3 for a, b in zip(p[:3], CLEAR)) and p[3] == 255, f"corner {x},{y} is {p}, expected {CLEAR}"
assert all(pixel(rows, x, y)[3] == 255 for y in range(0, height, 7) for x in range(0, width, 7)), "frame is not opaque"
colours = {pixel(rows, x, y)[:3] for y in range(0, height, 3) for x in range(0, width, 3)}
print(f"{len(colours)} distinct sampled colours")
assert len(colours) > 200, "the lit scene is missing"
centre = pixel(rows, width // 2, height // 2)
print(f"centre pixel {centre}")
assert any(abs(a - b) > 20 for a, b in zip(centre[:3], CLEAR)), "nothing drawn at the centre"
print("capture OK")
