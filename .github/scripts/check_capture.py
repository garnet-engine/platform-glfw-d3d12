"""Checks the triangle example's frame capture: a PNG whose corners show the
clear colour and whose centre is covered by the coloured triangle."""
import struct
import sys
import zlib

CLEAR = (20, 23, 36)  # 0.08, 0.09, 0.14 in UNORM8


def read_png(path):
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    pos, idat, width, height = 8, b"", 0, 0
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos:pos + 4])
        kind = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            width, height, depth, colour = struct.unpack(">IIBB", body[:10])
            assert (depth, colour) == (8, 6), "expected 8-bit RGBA"
        elif kind == b"IDAT":
            idat += body
        pos += 12 + length
    raw = zlib.decompress(idat)
    stride = width * 4 + 1
    rows = [raw[y * stride + 1:(y + 1) * stride] for y in range(height)]
    assert all(raw[y * stride] == 0 for y in range(height)), "unexpected PNG filter"
    return width, height, rows


def pixel(rows, x, y):
    return tuple(rows[y][x * 4:x * 4 + 4])


def close(a, b, tolerance=2):
    return all(abs(p - q) <= tolerance for p, q in zip(a, b))


width, height, rows = read_png(sys.argv[1])
print(f"capture {width}x{height}")
assert width >= 100 and height >= 100, "capture too small"
for x, y in [(2, 2), (width - 3, 2), (2, height - 3), (width - 3, height - 3)]:
    p = pixel(rows, x, y)
    assert close(p[:3], CLEAR) and p[3] == 255, f"corner {x},{y} is {p}, expected the clear colour"
centre = pixel(rows, width // 2, height // 2)
print(f"centre pixel {centre}")
assert not close(centre[:3], CLEAR, 10), "triangle missing from the centre"
assert min(centre[:3]) > 60, f"centre {centre} is not the blended triangle colour"
covered = sum(1 for row in rows for x in range(width) if not close(tuple(row[x * 4:x * 4 + 3]), CLEAR, 4))
print(f"triangle covers {covered * 100 // (width * height)}% of the frame")
assert covered > width * height // 20, "triangle too small"
print("capture OK")
