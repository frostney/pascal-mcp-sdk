#!/usr/bin/env python3
"""Build a synthetic catalog, seven recording cases and three RGB screenshots."""

from __future__ import annotations

import hashlib
import json
import struct
import sys
import zlib
from pathlib import Path


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def make_png_rgb(width: int, height: int, noise_rows: int, seed: int) -> bytes:
    """Encode colored stripes and seeded texture with a fixed PNG layout."""
    raw = bytearray()
    state = seed & 0xFFFFFFFF

    # Pre-build a few crisp UI scanline templates for speed
    ui_rows: list[bytes] = []
    for band in range(8):
        row = bytearray(1 + width * 3)
        row[0] = 0  # filter type 0 (None)
        base_r = (24 + band * 25) & 0xFF
        base_g = (32 + band * 21) & 0xFF
        base_b = (48 + band * 19) & 0xFF
        for x in range(width):
            idx = 1 + x * 3
            if x % 120 < 4:
                row[idx] = 220
                row[idx + 1] = 224
                row[idx + 2] = 230
            else:
                row[idx] = base_r
                row[idx + 1] = base_g
                row[idx + 2] = base_b
        ui_rows.append(bytes(row))

    clean_rows = max(0, height - noise_rows)
    for y in range(clean_rows):
        raw.extend(ui_rows[(y // 40) % len(ui_rows)])

    # Deterministic noise rows for realistic PNG payload size
    # Generate 4-byte chunks per step using xorshift32
    row_bytes = width * 3
    for _ in range(height - clean_rows):
        raw.append(0)  # filter type 0
        chunk = bytearray(row_bytes)
        pos = 0
        while pos + 4 <= row_bytes:
            state ^= (state << 13) & 0xFFFFFFFF
            state ^= (state >> 17) & 0xFFFFFFFF
            state ^= (state << 5) & 0xFFFFFFFF
            struct.pack_into("<I", chunk, pos, state)
            pos += 4
        while pos < row_bytes:
            state = (state * 1664525 + 1013904223) & 0xFFFFFFFF
            chunk[pos] = (state >> 24) & 0xFF
            pos += 1
        raw.extend(chunk)

    def png_chunk(chunk_type: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(chunk_type + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + chunk_type + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    idat = zlib.compress(bytes(raw), level=6)
    return (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", ihdr)
        + png_chunk(b"IDAT", idat)
        + png_chunk(b"IEND", b"")
    )


def generate_catalog(out_dir: Path) -> dict:
    topics = [
        ("Pascal", "compiler"),
        ("Stream", "transport"),
        ("Schema", "validation"),
        ("Video", "recording"),
        ("Snapshot", "desktop"),
        ("Buffer", "runtime"),
        ("Dispatch", "protocol"),
        ("Fixture", "testing"),
    ]
    items = []
    pascal_count = 0
    stream_count = 0
    for i in range(1, 251):
        if i <= 64:
            title = f"Pascal MCP SDK Guide #{i:03d}: Typed Tool Pattern"
            pascal_count += 1
        elif i <= 92:
            title = f"Streamable HTTP Transport Note #{i:03d}"
            stream_count += 1
        else:
            word, cat = topics[(i - 93) % (len(topics) - 2) + 2]
            title = f"{word} Reference Entry #{i:03d} ({cat})"
        items.append({"id": i, "title": title})

    path = out_dir / "catalog.json"
    blob = json.dumps(items, separators=(",", ":")).encode("utf-8")
    path.write_bytes(blob)
    return {
        "file": "catalog.json",
        "count": len(items),
        "pascal_matches": pascal_count,
        "stream_matches": stream_count,
        "bytes": len(blob),
        "sha256": sha256_bytes(blob),
    }


def make_video_header(cursor: str = "smooth", menu_bar_inset: float = 0.0) -> str:
    hdr = {
        "k": "header",
        "format": "video-events",
        "version": 1,
        "video": "0.1.0",
        "movie": "demo.mp4",
        "created": "2026-08-27T09:15:00Z",
        "target": "display",
        "pid": 0,
        "pixelWidth": 1280,
        "pixelHeight": 800,
        "scale": 2,
        "fps": 30,
        "sampleHz": 30,
        "displayId": 1,
        "displayWidth": 1440,
        "displayHeight": 900,
        "baseX": 0,
        "baseY": 0,
        "baseWidth": 640,
        "baseHeight": 400,
        "cursor": cursor,
        "bakedZoomOnClick": False,
        "bakedFollowMouse": False,
        "audio": "none",
    }
    if menu_bar_inset > 0:
        hdr["menuBarInset"] = menu_bar_inset
    return json.dumps(hdr, separators=(",", ":"))


def generate_video(out_dir: Path) -> dict:
    kdir = out_dir / "video"
    kdir.mkdir(parents=True, exist_ok=True)
    meta = {}

    def write_case(name: str, movie_size: int, sidecar_text: str | None) -> None:
        mp4_path = kdir / f"{name}.mp4"
        # Deterministic dummy MP4 header + padding
        payload = (b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom" + b"\x00" * movie_size)[
            :movie_size
        ]
        mp4_path.write_bytes(payload)
        entry = {
            "movie_file": f"video/{name}.mp4",
            "movie_bytes": len(payload),
            "movie_sha256": sha256_bytes(payload),
            "sidecar_file": None,
            "sidecar_bytes": 0,
            "sidecar_sha256": None,
        }
        if sidecar_text is not None:
            sc_path = kdir / f"{name}.video.jsonl"
            sc_bytes = sidecar_text.encode("utf-8")
            sc_path.write_bytes(sc_bytes)
            entry["sidecar_file"] = f"video/{name}.video.jsonl"
            entry["sidecar_bytes"] = len(sc_bytes)
            entry["sidecar_sha256"] = sha256_bytes(sc_bytes)
        meta[name] = entry

    # Two samples separated by a 3.5 s gap.
    sparse_lines = [
        make_video_header("smooth"),
        '{"k":"anchor","host":100.0}',
        '{"k":"cursor","t":100.0,"x":10,"y":20,"b":0}',
        '{"k":"cursor","t":103.5,"x":30,"y":40,"b":0}',
        '{"k":"button","t":101.0,"x":20,"y":30,"n":0,"d":true}',
        '{"k":"trailer","t":104.0,"frames":90,"duration":4.0,"samples":2}',
    ]
    write_case("sparse", 4096, "\n".join(sparse_lines) + "\n")

    # 2. outside_frame: click moved from (20, 30) to (9000, 9000)
    outside_lines = [
        make_video_header("smooth"),
        '{"k":"anchor","host":100.0}',
        '{"k":"cursor","t":100.0,"x":10,"y":20,"b":0}',
        '{"k":"cursor","t":103.5,"x":30,"y":40,"b":0}',
        '{"k":"button","t":101.0,"x":9000,"y":9000,"n":0,"d":true}',
        '{"k":"trailer","t":104.0,"frames":90,"duration":4.0,"samples":2}',
    ]
    write_case("outside_frame", 4096, "\n".join(outside_lines) + "\n")

    # 3. dense: 600 samples at 30 Hz + 12 button events (8 usable, 4 filtered)
    dense_lines = [
        make_video_header("smooth", menu_bar_inset=24.0),
        '{"k":"anchor","host":100.0}',
    ]
    for i in range(600):
        t = 100.0 + i / 30.0
        x = 40.0 + (i % 500)
        y = 50.0 + ((i * 3) % 300)
        dense_lines.append(f'{{"k":"cursor","t":{t:.6f},"x":{x:.1f},"y":{y:.1f},"b":0}}')
    # 8 usable clicks (left button n=0, d=true, inside 640x400, y >= 24)
    for c in range(8):
        t = 101.0 + c * 2.0
        x = 80.0 + c * 50.0
        y = 80.0 + c * 25.0
        dense_lines.append(f'{{"k":"button","t":{t:.3f},"x":{x:.1f},"y":{y:.1f},"n":0,"d":true}}')
    # 4 unusable button events: right button, release, menu-bar, outside rect
    dense_lines.append('{"k":"button","t":102.5,"x":100,"y":100,"n":1,"d":true}')
    dense_lines.append('{"k":"button","t":103.5,"x":100,"y":100,"n":0,"d":false}')
    dense_lines.append('{"k":"button","t":104.5,"x":100,"y":10,"n":0,"d":true}')
    dense_lines.append('{"k":"button","t":105.5,"x":9000,"y":9000,"n":0,"d":true}')
    dense_lines.append('{"k":"trailer","t":120.0,"frames":600,"duration":20.0,"samples":600}')
    write_case("dense", 131072, "\n".join(dense_lines) + "\n")

    # 4. missing_sidecar: movie exists, no sidecar file
    write_case("missing_sidecar", 4096, None)

    # 5. incomplete: no trailer + 3 skipped lines (non-advancing time, array line, truncated JSON)
    incomplete_lines = [
        make_video_header("smooth"),
        '{"k":"anchor","host":100.0}',
        '{"k":"cursor","t":100.0,"x":10,"y":20,"b":0}',
        '{"k":"cursor","t":100.5,"x":20,"y":30,"b":0}',
        '{"k":"cursor","t":100.5,"x":25,"y":35,"b":0}',  # skipped: non-advancing stamp
        "[1,2,3]",  # skipped: non-object
        '{"k":"cursor","t":101.0,"x":30,"y":40,"b":0}',
        '{"k":"button","t":100.8,"x":20,"y":30,"n":0,"d":true}',
        '{"k":"cursor","t":101.5,"x":',  # skipped: truncated JSON
    ]
    write_case("incomplete", 4096, "\n".join(incomplete_lines) + "\n")

    # 6. fixed_cursor: cursor="system", 1 click
    baked_lines = [
        make_video_header("system"),
        '{"k":"anchor","host":100.0}',
        '{"k":"cursor","t":100.0,"x":10,"y":20,"b":0}',
        '{"k":"cursor","t":100.1,"x":30,"y":40,"b":0}',
        '{"k":"button","t":100.05,"x":20,"y":30,"n":0,"d":true}',
        '{"k":"trailer","t":101.0,"frames":30,"duration":1.0,"samples":2}',
    ]
    write_case("fixed_cursor", 4096, "\n".join(baked_lines) + "\n")

    # 7. no_clicks: cursor="smooth", 0 clicks
    noclick_lines = [
        make_video_header("smooth"),
        '{"k":"anchor","host":100.0}',
        '{"k":"cursor","t":100.0,"x":10,"y":20,"b":0}',
        '{"k":"cursor","t":100.1,"x":30,"y":40,"b":0}',
        '{"k":"trailer","t":101.0,"frames":30,"duration":1.0,"samples":2}',
    ]
    write_case("no_clicks", 4096, "\n".join(noclick_lines) + "\n")

    return meta


def generate_snapshot(out_dir: Path) -> dict:
    ldir = out_dir / "snapshot"
    ldir.mkdir(parents=True, exist_ok=True)
    specs = [
        # (key, width, height, noise_rows, seed)
        ("small_1200x779", 1200, 779, 9, 0x13572468),
        ("medium_2000x1299", 2000, 1299, 43, 0x24681357),
        ("large_3600x2338", 3600, 2338, 115, 0x9ABCDEF1),
    ]
    meta = {}
    for key, w, h, nrows, seed in specs:
        png_bytes = make_png_rgb(w, h, nrows, seed)
        fname = f"snapshot_{key}.png"
        fpath = ldir / fname
        fpath.write_bytes(png_bytes)
        meta[key] = {
            "file": f"snapshot/{fname}",
            "width": w,
            "height": h,
            "bytes": len(png_bytes),
            "sha256": sha256_bytes(png_bytes),
        }
    return meta


def main() -> None:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <output_dir>", file=sys.stderr)
        sys.exit(2)
    out_dir = Path(sys.argv[1])
    out_dir.mkdir(parents=True)

    manifest = {
        "catalog": generate_catalog(out_dir),
        "video": generate_video(out_dir),
        "snapshot": generate_snapshot(out_dir),
    }
    (out_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
