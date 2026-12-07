#!/usr/bin/env python3
"""Generate retro dark-gold camera lens AppIcon PNGs without external dependencies."""

from __future__ import annotations

import math
import pathlib
import struct
import sys
import zlib


def png_chunk(tag: bytes, payload: bytes) -> bytes:
    crc = zlib.crc32(tag + payload) & 0xFFFFFFFF
    return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", crc)


def write_rgba_png(path: pathlib.Path, size: int, pixels: bytearray) -> None:
    raw_rows = bytearray()
    stride = size * 4
    for y in range(size):
        raw_rows.append(0)  # filter type 0 (None)
        raw_rows.extend(pixels[y * stride:(y + 1) * stride])

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    compressed = zlib.compress(bytes(raw_rows), level=9)
    png_bytes = (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", ihdr)
        + png_chunk(b"IDAT", compressed)
        + png_chunk(b"IEND", b"")
    )
    path.write_bytes(png_bytes)


def clamp_byte(v: float) -> int:
    if v <= 0.0:
        return 0
    if v >= 255.0:
        return 255
    return int(round(v))


def render_icon(size: int) -> bytearray:
    buf = bytearray(size * size * 4)
    cx = (size - 1) * 0.5
    cy = (size - 1) * 0.5
    scale = float(size)

    for y in range(size):
        ny = (y - cy) / scale
        for x in range(size):
            nx = (x - cx) / scale
            r_dist = math.hypot(nx, ny)

            # 深炭黑皮纹金属底色 + 顶部微弱暗房暖光渐变
            bg_grad = max(0.0, min(1.0, 0.5 - ny))
            r = 18.0 + 14.0 * bg_grad
            g = 17.0 + 12.0 * bg_grad
            b = 20.0 + 10.0 * bg_grad

            # 外侧机顶微细装饰金线与取景器红点
            if -0.37 <= ny <= -0.355 and abs(nx) <= 0.36:
                r, g, b = 195.0, 145.0, 52.0

            # 右上角取景闪光/测光小窗（琥珀金）
            dx_led = nx - 0.27
            dy_led = ny + 0.26
            d_led = math.hypot(dx_led, dy_led)
            if d_led < 0.042:
                t = max(0.0, 1.0 - d_led / 0.042)
                r = 225.0 + 30.0 * t
                g = 158.0 + 45.0 * t
                b = 45.0 + 25.0 * t

            # 中央机械镜头外环（复古拉丝香槟金）
            if 0.255 <= r_dist <= 0.315:
                ring_angle = math.atan2(ny, nx)
                spec = 0.72 + 0.28 * math.cos(ring_angle + 0.85)
                r = 218.0 * spec
                g = 162.0 * spec
                b = 58.0 * spec
            elif 0.22 <= r_dist < 0.255:
                r, g, b = 28.0, 28.0, 32.0
            elif r_dist < 0.22:
                # 镜片多层镀膜（深邃蓝紫到暖琥珀渐变 + 高光反射）
                lens_t = r_dist / 0.22
                r = 20.0 + 22.0 * (1.0 - lens_t)
                g = 24.0 + 32.0 * (1.0 - lens_t)
                b = 42.0 + 58.0 * (1.0 - lens_t)

                # 内圈光圈环
                if 0.132 <= r_dist <= 0.145:
                    r, g, b = 158.0, 118.0, 48.0

                # 中心镜组反光高光点（左上方）
                d_glint1 = math.hypot(nx + 0.065, ny + 0.065)
                if d_glint1 < 0.055:
                    glow = (1.0 - d_glint1 / 0.055) ** 1.8
                    r += 160.0 * glow
                    g += 195.0 * glow
                    b += 220.0 * glow

                # 次级胶片暖红镀膜反射（右下方）
                d_glint2 = math.hypot(nx - 0.06, ny - 0.06)
                if d_glint2 < 0.07:
                    glow2 = (1.0 - d_glint2 / 0.07) ** 2.0
                    r += 145.0 * glow2
                    g += 75.0 * glow2
                    b += 35.0 * glow2

            idx = (y * size + x) * 4
            buf[idx] = clamp_byte(r)
            buf[idx + 1] = clamp_byte(g)
            buf[idx + 2] = clamp_byte(b)
            buf[idx + 3] = 255
    return buf


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(f"usage: {argv[0]} <output-dir>", file=sys.stderr)
        return 2
    out_dir = pathlib.Path(argv[1])
    out_dir.mkdir(parents=True, exist_ok=True)
    for filename, size in [("AppIcon60x60@2x.png", 120), ("AppIcon60x60@3x.png", 180)]:
        pixels = render_icon(size)
        write_rgba_png(out_dir / filename, size, pixels)
        print(f"Generated {out_dir / filename} ({size}x{size})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
