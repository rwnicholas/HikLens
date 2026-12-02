#!/usr/bin/env python3
"""Render an SVG application icon into a multi-resolution Windows .ico file."""

from __future__ import annotations

import os
import struct
import sys
from pathlib import Path

ICON_SIZES = (16, 32, 48, 64, 128, 256)


def pack_pngs_as_ico(sized_pngs: list[tuple[int, bytes]]) -> bytes:
    """Pack a list of (size_px, png_bytes) pairs into a Windows ICO container."""
    if not sized_pngs:
        raise ValueError("At least one PNG image is required to build an ICO file.")

    count = len(sized_pngs)
    header = struct.pack("<HHH", 0, 1, count)
    offset = 6 + 16 * count
    entries = []
    payloads = []

    for size, png_data in sized_pngs:
        if not (1 <= size <= 256):
            raise ValueError(f"Unsupported ICO icon dimension: {size}")
        dim = 0 if size == 256 else size
        entries.append(
            struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(png_data), offset)
        )
        payloads.append(png_data)
        offset += len(png_data)

    return header + b"".join(entries) + b"".join(payloads)


def render_svg_to_ico(
    svg_path: Path,
    ico_path: Path,
    sizes: tuple[int, ...] = ICON_SIZES,
) -> Path:
    """Render an SVG file with PySide6 QSvgRenderer and write a .ico file."""
    os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

    from PySide6.QtCore import QBuffer, QIODevice, Qt
    from PySide6.QtGui import QGuiApplication, QImage, QPainter
    from PySide6.QtSvg import QSvgRenderer

    app = QGuiApplication.instance() or QGuiApplication([])
    _ = app  # keep alive during rendering

    renderer = QSvgRenderer(str(svg_path))
    if not renderer.isValid():
        raise RuntimeError(f"Invalid SVG icon: {svg_path}")

    sized_pngs: list[tuple[int, bytes]] = []
    for size in sizes:
        image = QImage(size, size, QImage.Format_ARGB32)
        image.fill(Qt.transparent)
        painter = QPainter(image)
        try:
            renderer.render(painter)
        finally:
            painter.end()

        buf = QBuffer()
        buf.open(QIODevice.WriteOnly)
        if not image.save(buf, "PNG"):
            raise RuntimeError(f"Failed to encode {size}x{size} PNG for ICO.")
        sized_pngs.append((size, bytes(buf.data())))

    ico_path.parent.mkdir(parents=True, exist_ok=True)
    ico_path.write_bytes(pack_pngs_as_ico(sized_pngs))
    return ico_path


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 2:
        print("Usage: make_ico.py <input.svg> <output.ico>", file=sys.stderr)
        return 2
    render_svg_to_ico(Path(args[0]), Path(args[1]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
