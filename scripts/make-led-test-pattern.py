# LED wall test pattern for the DEMO-02 showcase demo (SampleDocuments.showcaseDemo): 448x256 px,
# 14x4 cabinets of 0.5x1 m (32x64 px), colour bars, centre circle and cross, greyscale ramp. Pure-Python PNG writer.
# Usage: python3 scripts/make-led-test-pattern.py Packages/VisionStageCore/Sources/VisionStageCore/Resources/ShowcaseLEDTestPattern.png
import struct, zlib, sys, math
W, H, CX, CY = 448, 256, 32, 64
bars = [(235,235,235),(235,235,16),(16,235,235),(16,235,16),(235,16,235),(235,16,16),(16,16,235)]
px = bytearray()
cx, cy, R = W/2, H/2, 100
for y in range(H):
    px.append(0)
    for x in range(W):
        if y < H*0.62:
            c = bars[min(6, x*7//W)]
        elif y < H*0.75:
            c = [(16,16,235),(16,16,16),(235,16,235),(16,16,16),(16,235,235),(16,16,16),(235,235,235)][min(6, x*7//W)]
        else:
            g = int(16 + 219*x/(W-1)); c = (g,g,g)
        d = math.hypot(x+0.5-cx, y+0.5-cy)
        if abs(d-R) < 1.6 or (abs(x+0.5-cx) < 1.1 and abs(y+0.5-cy) < R) or (abs(y+0.5-cy) < 1.1 and abs(x+0.5-cx) < R):
            c = (255,255,255)
        if x % CX == 0 or y % CY == 0 or x == W-1 or y == H-1:
            c = (90,90,90)
        px += bytes(c)
def chunk(t, d): return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t+d) & 0xffffffff)
png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', W, H, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(bytes(px), 9)) + chunk(b'IEND', b'')
open(sys.argv[1], 'wb').write(png)
print(len(png))
