#!/usr/bin/env python3
"""生成工作台应用图标（深色底、金色竖屏）。只用标准库，构建时在 Mac 上再收成 icns。"""
import struct
import zlib
from pathlib import Path

W = H = 1024
BG = (14, 16, 20, 255)
CARD = (23, 27, 34, 255)
GOLD = (245, 197, 24, 255)
INK = (14, 16, 20, 255)


def chunk(tag: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def in_round_rect(x, y, left, top, right, bottom, radius) -> bool:
    if x < left or y < top or x >= right or y >= bottom:
        return False
    r = radius
    if x < left + r and y < top + r:
        dx, dy = (left + r - 1) - x, (top + r - 1) - y
        return dx * dx + dy * dy <= r * r
    if x >= right - r and y < top + r:
        dx, dy = x - (right - r), (top + r - 1) - y
        return dx * dx + dy * dy <= r * r
    if x < left + r and y >= bottom - r:
        dx, dy = (left + r - 1) - x, y - (bottom - r)
        return dx * dx + dy * dy <= r * r
    if x >= right - r and y >= bottom - r:
        dx, dy = x - (right - r), y - (bottom - r)
        return dx * dx + dy * dy <= r * r
    return True


def in_play(x, y) -> bool:
    # 竖屏卡片中部的播放三角，顶点朝右。
    ax, ay = 468, 430
    bx, by = 468, 594
    cx, cy = 600, 512
    # 用重心坐标判断，y 轴向下，公式仍然适用。
    den = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
    if den == 0:
        return False
    a = ((by - cy) * (x - cx) + (cx - bx) * (y - cy)) / den
    b = ((cy - ay) * (x - cx) + (ax - cx) * (y - cy)) / den
    c = 1 - a - b
    return a >= 0 and b >= 0 and c >= 0


def pixel(x, y):
    if not in_round_rect(x, y, 96, 96, 928, 928, 200):
        return BG
    if in_round_rect(x, y, 372, 232, 652, 792, 72):
        if in_play(x, y):
            return INK
        return GOLD
    return CARD


def write_png(path: Path) -> None:
    raw = bytearray()
    for y in range(H):
        raw.append(0)
        for x in range(W):
            raw.extend(pixel(x, y))
    ihdr = struct.pack(">IIBBBBB", W, H, 8, 6, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", ihdr)
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += chunk(b"IEND", b"")
    path.write_bytes(png)


if __name__ == "__main__":
    out = Path(__file__).resolve().parent / "AppIcon.png"
    write_png(out)
    print(out)
