#!/usr/bin/env python3
"""Generate minimalist OLED Dark icons (PNG + Windows multi-size ICO) without external libraries."""

from __future__ import annotations

import math
import pathlib
import struct
import zlib

ASSETS_DIR = pathlib.Path(__file__).resolve().parent.parent / "assets"


def png_chunk(chunk_type: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(chunk_type + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + chunk_type + data + struct.pack(">I", crc)


def encode_rgba_png(size: int, pixels: bytearray) -> bytes:
    raw_rows = bytearray()
    stride = size * 4
    for y in range(size):
        raw_rows.append(0)  # Filter type 0 (None)
        raw_rows.extend(pixels[y * stride : (y + 1) * stride])
    compressed = zlib.compress(bytes(raw_rows), level=9)
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", ihdr)
        + png_chunk(b"IDAT", compressed)
        + png_chunk(b"IEND", b"")
    )


def point_in_rounded_rect(nx: float, ny: float, radius: float) -> float:
    ax = abs(nx) - (1.0 - radius)
    ay = abs(ny) - (1.0 - radius)
    if ax <= 0.0 and ay <= 0.0:
        return -1.0
    dx = max(ax, 0.0)
    dy = max(ay, 0.0)
    return math.hypot(dx, dy) - radius


def dist_point_to_segment(px: float, py: float, ax: float, ay: float, bx: float, by: float) -> float:
    vx = bx - ax
    vy = by - ay
    wx = px - ax
    wy = py - ay
    denom = vx * vx + vy * vy
    t = 0.0 if denom == 0 else max(0.0, min(1.0, (wx * vx + wy * vy) / denom))
    proj_x = ax + t * vx
    proj_y = ay + t * vy
    return math.hypot(px - proj_x, py - proj_y)


def point_in_triangle_signed(px: float, py: float, tri: tuple[tuple[float, float], ...]) -> float:
    (x1, y1), (x2, y2), (x3, y3) = tri

    def sign(ax, ay, bx, by, cx, cy):
        return (ax - cx) * (by - cy) - (bx - cx) * (ay - cy)

    d1 = sign(px, py, x1, y1, x2, y2)
    d2 = sign(px, py, x2, y2, x3, y3)
    d3 = sign(px, py, x3, y3, x1, y1)
    has_neg = (d1 < 0) or (d2 < 0) or (d3 < 0)
    has_pos = (d1 > 0) or (d2 > 0) or (d3 > 0)
    inside = not (has_neg and has_pos)
    edge_dist = min(
        dist_point_to_segment(px, py, x1, y1, x2, y2),
        dist_point_to_segment(px, py, x2, y2, x3, y3),
        dist_point_to_segment(px, py, x3, y3, x1, y1),
    )
    return -edge_dist if inside else edge_dist


def render_oled_icon(size: int) -> bytearray:
    """Render minimalist #000000 squircle with crisp minimalist #F5F5F7 play emblem + subtle accent ring."""
    buf = bytearray(size * size * 4)
    tri = ((-0.26, -0.34), (-0.26, 0.34), (0.36, 0.0))
    aa = max(1.8 / size, 0.012)

    for y in range(size):
        ny = (y + 0.5) / size * 2.0 - 1.0
        for x in range(size):
            nx = (x + 0.5) / size * 2.0 - 1.0
            sd_rect = point_in_rounded_rect(nx, ny, 0.42)
            alpha_outer = max(0.0, min(1.0, 0.5 - sd_rect / aa))
            if alpha_outer <= 0.0:
                continue

            # Subtle OLED dark inner surface (#08090C) with faint border (#252832)
            r, g, b = 6.0, 7.0, 10.0
            border_band = max(0.0, 1.0 - abs(sd_rect + 0.03) / 0.035)
            r = r * (1.0 - border_band * 0.65) + 46.0 * (border_band * 0.65)
            g = g * (1.0 - border_band * 0.65) + 52.0 * (border_band * 0.65)
            b = b * (1.0 - border_band * 0.65) + 66.0 * (border_band * 0.65)

            # Minimalist crisp off-white/red-tinted play glyph
            sd_tri = point_in_triangle_signed(nx, ny, tri)
            tri_cov = max(0.0, min(1.0, 0.5 - sd_tri / (aa * 0.9)))
            if tri_cov > 0.0:
                # Subtle gradient inside play triangle (#FFFFFF -> #EAECEF)
                grad = max(0.0, min(1.0, (nx + 0.26) / 0.62))
                pr = 250.0 - 16.0 * grad
                pg = 250.0 - 14.0 * grad
                pb = 252.0 - 8.0 * grad
                r = r * (1.0 - tri_cov) + pr * tri_cov
                g = g * (1.0 - tri_cov) + pg * tri_cov
                b = b * (1.0 - tri_cov) + pb * tri_cov

            idx = (y * size + x) * 4
            buf[idx] = int(round(max(0, min(255, r))))
            buf[idx + 1] = int(round(max(0, min(255, g))))
            buf[idx + 2] = int(round(max(0, min(255, b))))
            buf[idx + 3] = int(round(max(0, min(255, alpha_outer * 255))))
    return buf


def encode_ico_dib(size: int, rgba: bytearray) -> bytes:
    """Encode classic 32-bit BGRA bottom-up DIB + 1bpp AND mask for <=48px ICO compatibility."""
    xor_rows = bytearray()
    and_row_stride = ((size + 31) // 32) * 4
    and_rows = bytearray()
    for y in range(size - 1, -1, -1):
        for x in range(size):
            idx = (y * size + x) * 4
            xor_rows.extend((rgba[idx + 2], rgba[idx + 1], rgba[idx], rgba[idx + 3]))
        row_mask = bytearray(and_row_stride)
        for x in range(size):
            alpha = rgba[(y * size + x) * 4 + 3]
            if alpha == 0:
                row_mask[x // 8] |= 1 << (7 - (x % 8))
        and_rows.extend(row_mask)

    header = struct.pack(
        "<IIIHHIIIIII",
        40,
        size,
        size * 2,
        1,
        32,
        0,
        len(xor_rows) + len(and_rows),
        0,
        0,
        0,
        0,
    )
    return header + bytes(xor_rows) + bytes(and_rows)


def write_ico(out_path: pathlib.Path, sizes: tuple[int, ...] = (16, 32, 48, 64, 256)) -> None:
    images: list[tuple[int, bytes]] = []
    for s in sizes:
        rgba = render_oled_icon(s)
        if s >= 64:
            payload = encode_rgba_png(s, rgba)
        else:
            payload = encode_ico_dib(s, rgba)
        images.append((s, payload))

    header = struct.pack("<HHH", 0, 1, len(images))
    offset = 6 + 16 * len(images)
    entries = bytearray()
    body = bytearray()
    for s, payload in images:
        dim = 0 if s >= 256 else s
        entries.extend(struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(payload), offset))
        body.extend(payload)
        offset += len(payload)

    out_path.write_bytes(header + bytes(entries) + bytes(body))


def main() -> None:
    ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    png_256 = encode_rgba_png(256, render_oled_icon(256))
    (ASSETS_DIR / "icon.png").write_bytes(png_256)
    png_32 = encode_rgba_png(32, render_oled_icon(32))
    (ASSETS_DIR / "tray-icon.png").write_bytes(png_32)
    write_ico(ASSETS_DIR / "icon.ico")
    print(
        f"Generated icons: icon.png ({(ASSETS_DIR / 'icon.png').stat().st_size} bytes), "
        f"tray-icon.png ({(ASSETS_DIR / 'tray-icon.png').stat().st_size} bytes), "
        f"icon.ico ({(ASSETS_DIR / 'icon.ico').stat().st_size} bytes)"
    )


if __name__ == "__main__":
    main()
