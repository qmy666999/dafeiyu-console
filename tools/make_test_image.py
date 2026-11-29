import struct, zlib
W = H = 320
px = [[(255, 255, 255) for _ in range(W)] for _ in range(H)]
def box(x0, y0, x1, y1, c):
    for y in range(max(0, y0), min(H, y1)):
        for x in range(max(0, x0), min(W, x1)):
            px[y][x] = c
# 红圆
cx, cy, r2 = 100, 100, 60 * 60
for y in range(H):
    for x in range(W):
        if (x - cx) ** 2 + (y - cy) ** 2 <= r2:
            px[y][x] = (220, 40, 40)
# 蓝三角
for y in range(60, 160):
    half = int((y - 60) * 50 / 100)
    box(250 - half, y, 250 + half, y + 1, (40, 80, 220))
# 绿条
box(40, 220, 280, 280, (30, 160, 90))
raw = b"".join(b"\x00" + bytes(v for p in row for v in p) for row in px)
def chunk(t, d):
    return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n"
png += chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0))
png += chunk(b"IDAT", zlib.compress(raw, 9))
png += chunk(b"IEND", b"")
open(r"C:\Users\QMYU\Documents\deepseek-harness\default-workspace\.tmp_shape.png", "wb").write(png)
print("ok", len(png))