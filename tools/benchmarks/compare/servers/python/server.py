from __future__ import annotations

import argparse
import base64
import json
import math
import os
import threading
from pathlib import Path
from typing import Annotated, Any, Literal, NotRequired, TypedDict

import uvicorn
from mcp import types
from mcp.server.mcpserver import MCPServer
from pydantic import BaseModel, ConfigDict, Field, StrictBool, StrictInt, StrictStr

SIDECAR_EXTENSION = ".video.jsonl"
SIDECAR_FORMAT_NAME = "video-events"
SIDECAR_FORMAT_VERSION = 1
DEFAULT_SIDECAR_SAMPLE_HZ = 30.0
INTERPOLATED_GAP_SAMPLES = 15
MIN_INTERPOLATED_GAP_SECONDS = 0.5
MAX_INTERPOLATED_GAP_SECONDS = 2.0
MIN_BELIEVABLE_SAMPLE_HZ = 0.01
MAX_SIDECAR_LINE_DEPTH = 64
MAX_SIDECAR_LINE_BYTES = 1024 * 1024
RENDERED_FILE_SUFFIX = "-rendered"
SNAPSHOT_NATIVE_W = 3600
SNAPSHOT_NATIVE_H = 2338


def sidecar_path_for(movie_path: str) -> str:
    if not movie_path:
        return ""
    p = Path(movie_path)
    return str(p.with_suffix(SIDECAR_EXTENSION))


def default_mcp_render_path(input_path: str) -> str:
    if not input_path:
        return ""
    p = Path(input_path)
    ext = p.suffix
    stem_full = input_path[: len(input_path) - len(ext)] if ext else input_path
    if stem_full.lower().endswith("-raw"):
        return stem_full[:-4] + ext
    return stem_full + RENDERED_FILE_SUFFIX + ext


def sidecar_line_within_limits(line: str) -> bool:
    if len(line.encode("utf-8")) > MAX_SIDECAR_LINE_BYTES:
        return False
    depth = 0
    in_str = False
    esc = False
    for ch in line:
        if in_str:
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
        else:
            if ch == '"':
                in_str = True
            elif ch in "{[":
                depth += 1
                if depth > MAX_SIDECAR_LINE_DEPTH:
                    return False
            elif ch in "}]":
                if depth > 0:
                    depth -= 1
    return True


def _is_num(val: Any) -> bool:
    return isinstance(val, (int, float)) and not isinstance(val, bool)


def parse_sidecar_text(text: str) -> dict[str, Any]:
    res: dict[str, Any] = {
        "valid": False,
        "load_error": "",
        "header": {
            "version": SIDECAR_FORMAT_VERSION,
            "target_kind": "display",
            "pixel_width": 0,
            "pixel_height": 0,
            "scale": 1,
            "fps": 30,
            "sample_hz": DEFAULT_SIDECAR_SAMPLE_HZ,
            "base_x": 0.0,
            "base_y": 0.0,
            "base_width": 0.0,
            "base_height": 0.0,
            "menu_bar_inset": 0.0,
            "cursor_render": "none",
            "baked_zoom_on_click": False,
            "baked_follow_mouse": False,
            "baked_window_follow": False,
            "audio_mode": "none",
        },
        "has_header": False,
        "has_anchor": False,
        "anchor_host": 0.0,
        "samples": [],
        "buttons": [],
        "has_trailer": False,
        "trailer_frames": 0,
        "trailer_duration": 0.0,
        "skipped_lines": 0,
    }
    carry_x = carry_y = carry_w = carry_h = 0.0
    has_carry = False
    too_new = False
    foreign_fmt = False
    foreign_fmt_name = ""

    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if not sidecar_line_within_limits(line):
            res["skipped_lines"] += 1
            continue
        try:
            obj = json.loads(line)
        except Exception:
            res["skipped_lines"] += 1
            continue
        if not isinstance(obj, dict):
            res["skipped_lines"] += 1
            continue
        kind = obj.get("k") if isinstance(obj.get("k"), str) else ""
        if kind == "header":
            fmt_name = obj.get("format") if isinstance(obj.get("format"), str) else ""
            if fmt_name != SIDECAR_FORMAT_NAME:
                foreign_fmt = True
                foreign_fmt_name = fmt_name
                break
            ver = int(obj["version"]) if _is_num(obj.get("version")) else 1
            res["header"]["version"] = ver
            if ver > SIDECAR_FORMAT_VERSION:
                too_new = True
                break
            h = res["header"]
            if isinstance(obj.get("target"), str):
                h["target_kind"] = obj["target"]
            if _is_num(obj.get("pixelWidth")):
                h["pixel_width"] = int(obj["pixelWidth"])
            if _is_num(obj.get("pixelHeight")):
                h["pixel_height"] = int(obj["pixelHeight"])
            if _is_num(obj.get("scale")):
                h["scale"] = int(obj["scale"])
            if _is_num(obj.get("fps")):
                h["fps"] = int(obj["fps"])
            if _is_num(obj.get("sampleHz")):
                h["sample_hz"] = float(obj["sampleHz"])
            if _is_num(obj.get("baseX")):
                h["base_x"] = float(obj["baseX"])
            if _is_num(obj.get("baseY")):
                h["base_y"] = float(obj["baseY"])
            if _is_num(obj.get("baseWidth")):
                h["base_width"] = float(obj["baseWidth"])
            if _is_num(obj.get("baseHeight")):
                h["base_height"] = float(obj["baseHeight"])
            if _is_num(obj.get("menuBarInset")):
                h["menu_bar_inset"] = float(obj["menuBarInset"])
            if isinstance(obj.get("cursor"), str):
                h["cursor_render"] = obj["cursor"]
            if isinstance(obj.get("bakedZoomOnClick"), bool):
                h["baked_zoom_on_click"] = obj["bakedZoomOnClick"]
            if isinstance(obj.get("bakedFollowMouse"), bool):
                h["baked_follow_mouse"] = obj["bakedFollowMouse"]
            if isinstance(obj.get("bakedWindowFollow"), bool):
                h["baked_window_follow"] = obj["bakedWindowFollow"]
            if isinstance(obj.get("audio"), str):
                h["audio_mode"] = obj["audio"]
            res["has_header"] = True
        elif kind == "anchor":
            hv = float(obj["host"]) if _is_num(obj.get("host")) else 0.0
            if not math.isfinite(hv):
                res["skipped_lines"] += 1
            else:
                res["anchor_host"] = hv
                res["has_anchor"] = True
        elif kind == "cursor":
            if not has_carry:
                h = res["header"]
                carry_x, carry_y, carry_w, carry_h = (
                    h["base_x"],
                    h["base_y"],
                    h["base_width"],
                    h["base_height"],
                )
                has_carry = True
            t = float(obj["t"]) if _is_num(obj.get("t")) else 0.0
            x = float(obj["x"]) if _is_num(obj.get("x")) else 0.0
            y = float(obj["y"]) if _is_num(obj.get("y")) else 0.0
            sx = float(obj["sx"]) if _is_num(obj.get("sx")) else carry_x
            sy = float(obj["sy"]) if _is_num(obj.get("sy")) else carry_y
            sw = float(obj["sw"]) if _is_num(obj.get("sw")) else carry_w
            sh = float(obj["sh"]) if _is_num(obj.get("sh")) else carry_h
            if not all(math.isfinite(v) for v in (t, x, y, sx, sy, sw, sh)):
                res["skipped_lines"] += 1
                continue
            carry_x, carry_y, carry_w, carry_h = sx, sy, sw, sh
            if res["samples"] and t <= res["samples"][-1][0]:
                res["skipped_lines"] += 1
                continue
            res["samples"].append((t, x, y, sx, sy, sw, sh))
        elif kind == "button":
            t = float(obj["t"]) if _is_num(obj.get("t")) else 0.0
            x = float(obj["x"]) if _is_num(obj.get("x")) else 0.0
            y = float(obj["y"]) if _is_num(obj.get("y")) else 0.0
            n = int(obj["n"]) if _is_num(obj.get("n")) else 0
            d = bool(obj["d"]) if isinstance(obj.get("d"), bool) else False
            if not all(math.isfinite(v) for v in (t, x, y)):
                res["skipped_lines"] += 1
                continue
            res["buttons"].append((t, x, y, n, d))
        elif kind == "trailer":
            dur = float(obj["duration"]) if _is_num(obj.get("duration")) else 0.0
            if not math.isfinite(dur):
                res["skipped_lines"] += 1
            else:
                res["trailer_frames"] = int(obj["frames"]) if _is_num(obj.get("frames")) else 0
                res["trailer_duration"] = dur
                res["has_trailer"] = True
        else:
            res["skipped_lines"] += 1

    if foreign_fmt:
        if not foreign_fmt_name:
            res["load_error"] = f'Missing event format, expected "{SIDECAR_FORMAT_NAME}"'
        else:
            res["load_error"] = f'Invalid event format "{foreign_fmt_name}", not "{SIDECAR_FORMAT_NAME}"'
        return res
    if too_new:
        res["load_error"] = (
            f"Event schema version {res['header']['version']} differs from version {SIDECAR_FORMAT_VERSION}"
        )
        return res
    res["valid"] = True
    return res


def max_interpolated_gap(log: dict[str, Any]) -> float:
    r = MIN_INTERPOLATED_GAP_SECONDS
    hz = log["header"]["sample_hz"]
    if hz >= MIN_BELIEVABLE_SAMPLE_HZ:
        r = max(r, INTERPOLATED_GAP_SAMPLES / hz)
    return min(MAX_INTERPOLATED_GAP_SECONDS, r)


def largest_sample_gap(log: dict[str, Any]) -> float:
    samples = log["samples"]
    best = 0.0
    for i in range(1, len(samples)):
        g = samples[i][0] - samples[i - 1][0]
        if g > best:
            best = g
    return best


def framing_rect_at(log: dict[str, Any], movie_sec: float) -> tuple[float, float, float, float, bool]:
    h = log["header"]
    samples = log["samples"]
    if not log["has_anchor"] or not samples:
        return h["base_x"], h["base_y"], h["base_width"], h["base_height"], False
    target = log["anchor_host"] + movie_sec
    last_t = samples[-1][0]
    if target > last_t + max_interpolated_gap(log):
        return h["base_x"], h["base_y"], h["base_width"], h["base_height"], True
    if target <= samples[0][0]:
        s = samples[0]
        return s[3], s[4], s[5], s[6], False
    if target >= last_t:
        s = samples[-1]
        return s[3], s[4], s[5], s[6], False
    lo, hi = 0, len(samples) - 1
    while hi - lo > 1:
        mid = (lo + hi) // 2
        if samples[mid][0] <= target:
            lo = mid
        else:
            hi = mid
    s = samples[lo]
    return s[3], s[4], s[5], s[6], False


def usable_clicks_count(log: dict[str, Any]) -> int:
    h = log["header"]
    if (
        not log["has_anchor"]
        or h["target_kind"] == "window"
        or h["base_width"] <= 0
        or h["base_height"] <= 0
    ):
        return 0
    count = 0
    for t, x, y, n, d in log["buttons"]:
        if not d or n != 0:
            continue
        if y < h["menu_bar_inset"]:
            continue
        sec = t - log["anchor_host"]
        fx, fy, fw, fh, stale = framing_rect_at(log, sec)
        if stale or fw <= 0 or fh <= 0:
            fx, fy, fw, fh = h["base_x"], h["base_y"], h["base_width"], h["base_height"]
        if fx <= x <= fx + fw and fy <= y <= fy + fh:
            count += 1
    return count


def is_raw_take(h: dict[str, Any]) -> bool:
    return (
        h["cursor_render"] in ("none", "smooth")
        and not h["baked_zoom_on_click"]
        and not h["baked_follow_mouse"]
        and not h["baked_window_follow"]
    )


def build_clip_info_result(
    movie_path: str,
    sidecar_path: str,
    movie_bytes: int,
    has_log: bool,
    log: dict[str, Any] | None,
    load_err: str,
) -> tuple[str, dict[str, Any]]:
    cursor_already_baked = False
    can_draw_cursor = False
    can_zoom_on_click = False
    fully_renderable = False
    reason = cursor_reason = zoom_reason = ""

    if not has_log or log is None:
        reason = "Recording has no event file"
    else:
        h = log["header"]
        cursor_already_baked = h["cursor_render"] in ("system", "baked")
        mappable = (
            h["target_kind"] != "window"
            and log["has_anchor"]
            and len(log["samples"]) > 0
            and h["base_width"] > 0
            and h["base_height"] > 0
        )
        if not mappable:
            if h["target_kind"] == "window":
                reason = "Window coordinates unavailable"
            elif not log["has_anchor"]:
                reason = "Missing time anchor"
            elif len(log["samples"]) == 0:
                reason = "No pointer samples"
            else:
                reason = "No display rectangle"
        else:
            can_draw_cursor = not cursor_already_baked
            fully_renderable = is_raw_take(h)
            can_zoom_on_click = len(log["buttons"]) > 0 and not h["baked_zoom_on_click"]
            if not can_draw_cursor:
                cursor_reason = "Cursor embedded in video"
            if h["baked_zoom_on_click"]:
                zoom_reason = "Click zoom already applied"
            elif len(log["buttons"]) == 0:
                zoom_reason = "No clicks recorded"
            if cursor_reason:
                reason = cursor_reason
            elif h["baked_zoom_on_click"]:
                reason = zoom_reason
            elif not fully_renderable:
                reason = "Fixed framing"
            else:
                reason = zoom_reason

    obj: dict[str, Any] = {
        "path": movie_path,
        "bytes": movie_bytes,
        "sidecar_path": sidecar_path,
        "has_sidecar": has_log,
        "raw": bool(has_log and log is not None and is_raw_take(log["header"])),
        "fully_renderable": fully_renderable,
        "can_draw_cursor": can_draw_cursor,
        "can_zoom_on_click": can_zoom_on_click,
        "cursor_already_baked": cursor_already_baked,
        "render_output_path": default_mcp_render_path(movie_path),
    }
    if reason:
        obj["reason"] = reason
    if cursor_reason:
        obj["cursor_reason"] = cursor_reason
    if zoom_reason:
        obj["zoom_reason"] = zoom_reason
    if not has_log and load_err:
        obj["sidecar_error"] = load_err

    if not has_log or log is None:
        summary = f"{movie_path}: Event file unavailable"
        if load_err:
            summary += f" ({load_err})"
        return summary, obj

    h = log["header"]
    usable = usable_clicks_count(log)
    gap = largest_sample_gap(log)
    limit = max_interpolated_gap(log)

    obj.update(
        {
            "cursor_render": h["cursor_render"],
            "target": h["target_kind"],
            "baked_zoom_on_click": h["baked_zoom_on_click"],
            "baked_follow_mouse": h["baked_follow_mouse"],
            "baked_window_follow": h["baked_window_follow"],
            "width": h["pixel_width"],
            "height": h["pixel_height"],
            "scale": h["scale"],
            "fps": h["fps"],
            "audio": h["audio_mode"],
            "sample_hz": h["sample_hz"],
            "pointer_samples": len(log["samples"]),
            "clicks": len(log["buttons"]),
            "usable_clicks": usable,
            "max_sample_gap_seconds": gap,
            "interpolation_limit_seconds": limit,
            "finished": log["has_trailer"],
            "sidecar_skipped_lines": log["skipped_lines"],
        }
    )
    if log["has_trailer"]:
        obj["duration_seconds"] = log["trailer_duration"]
        obj["frames"] = log["trailer_frames"]

    effects = ""
    if can_draw_cursor:
        effects = "cursor"
    if can_zoom_on_click:
        effects = f"{effects} and zoom" if effects else "zoom"
    effects = f"{effects} available for replay" if effects else "nothing"
    summary = f"{movie_path}: {h['pixel_width']}x{h['pixel_height']}, {len(log['samples'])} pointer samples, {len(log['buttons'])} clicks, cursor {h['cursor_render']} in this video. {effects}"
    if reason:
        summary += f" ({reason})"
    if can_draw_cursor and gap > limit:
        summary += f". Sample gap {gap:.1f}s exceeds {limit:.1f}s"
    if log["skipped_lines"] == 1:
        summary += ". 1 invalid event line skipped"
    elif log["skipped_lines"] > 1:
        summary += f". {log['skipped_lines']} invalid event lines skipped"
    return summary, obj


def fit_dimensions(src_w: int, src_h: int, max_w: int, max_h: int) -> tuple[int, int]:
    if src_w <= 0 or src_h <= 0:
        return src_w, src_h
    scale = 1.0
    if max_w > 0:
        scale = max_w / src_w
    scale_h = 1.0
    if max_h > 0:
        scale_h = max_h / src_h
    if scale_h < scale:
        scale = scale_h
    if scale >= 1.0:
        return src_w, src_h
    return max(1, round(src_w * scale)), max(1, round(src_h * scale))


def map_image_to_native(img: int, img_size: int, native_size: int) -> int:
    if img_size <= 0 or native_size <= 0:
        return img
    if img <= 0:
        return 0
    if img >= img_size:
        return native_size - 1
    r = (2 * img * native_size + img_size) // (2 * img_size)
    return min(r, native_size - 1)


def format_screenshot_note(w: int, h: int, fmt: str) -> str:
    note = f"screenshot {w}x{h} {fmt}"
    if w != SNAPSHOT_NATIVE_W or h != SNAPSHOT_NATIVE_H:
        note += f". Source size {SNAPSHOT_NATIVE_W}x{SNAPSHOT_NATIVE_H} (factors {SNAPSHOT_NATIVE_W / w:.4f}x/{SNAPSHOT_NATIVE_H / h:.4f}y). Use the displayed image coordinates to select a point."
    else:
        note += " (native resolution with a one-to-one coordinate mapping)"
    return note


def _drop_null_default(schema: dict[str, Any]) -> None:
    if schema.get("default") is None:
        schema.pop("default", None)


class SearchItem(BaseModel):
    model_config = ConfigDict(strict=True)
    title: StrictStr


class SearchResult(BaseModel):
    model_config = ConfigDict(strict=True)
    items: list[SearchItem]
    total: StrictInt


class ClipInfoOutput(TypedDict):
    __pydantic_config__ = ConfigDict(strict=True, allow_inf_nan=False)  # type: ignore[misc]
    path: str
    bytes: int
    sidecar_path: str
    has_sidecar: bool
    raw: bool
    fully_renderable: bool
    can_draw_cursor: bool
    can_zoom_on_click: bool
    cursor_already_baked: bool
    render_output_path: str
    cursor_render: NotRequired[str]
    target: NotRequired[str]
    baked_zoom_on_click: NotRequired[bool]
    baked_follow_mouse: NotRequired[bool]
    baked_window_follow: NotRequired[bool]
    width: NotRequired[int]
    height: NotRequired[int]
    scale: NotRequired[int]
    fps: NotRequired[int]
    audio: NotRequired[str]
    duration_seconds: NotRequired[float]
    frames: NotRequired[int]
    pointer_samples: NotRequired[int]
    clicks: NotRequired[int]
    usable_clicks: NotRequired[int]
    sample_hz: NotRequired[float]
    max_sample_gap_seconds: NotRequired[float]
    interpolation_limit_seconds: NotRequired[float]
    finished: NotRequired[bool]
    reason: NotRequired[str]
    cursor_reason: NotRequired[str]
    zoom_reason: NotRequired[str]
    sidecar_error: NotRequired[str]
    sidecar_skipped_lines: NotRequired[int]


class AppState:
    def __init__(self, fixtures_dir: str | None) -> None:
        self.catalog: list[tuple[int, str, str]] = []
        self.video_by_name: dict[str, dict[str, Any]] = {}
        self.video_by_path: dict[str, dict[str, Any]] = {}
        self.png_small: bytes = b""
        self.png_medium: bytes = b""
        self.png_large: bytes = b""
        self._trace_lock = threading.Lock()
        self.traces: dict[str, dict[str, Any]] = {}
        if fixtures_dir:
            self._load(Path(os.path.abspath(fixtures_dir)))

    def _load(self, base: Path) -> None:
        raw_cat = json.loads((base / "catalog.json").read_text(encoding="utf-8"))
        self.catalog = [(item["id"], item["title"], item["title"].lower()) for item in raw_cat]

        cases = [
            "sparse",
            "outside_frame",
            "dense",
            "missing_sidecar",
            "incomplete",
            "fixed_cursor",
            "no_clicks",
        ]
        for name in cases:
            mp = str(base / "video" / f"{name}.mp4")
            sp = sidecar_path_for(mp)
            movie_bytes = os.path.getsize(mp)
            has_sc = os.path.exists(sp)
            sc_text = Path(sp).read_text(encoding="utf-8") if has_sc else ""
            parsed = parse_sidecar_text(sc_text) if has_sc else None
            has_log = bool(parsed and parsed["valid"])
            load_err = parsed["load_error"] if parsed else f"no event sidecar at {sp}"
            summary, obj = build_clip_info_result(mp, sp, movie_bytes, has_log, parsed, load_err)
            entry = {
                "name": name,
                "movie_path": mp,
                "sidecar_path": sp,
                "movie_bytes": movie_bytes,
                "has_sidecar_file": has_sc,
                "sidecar_text": sc_text,
                "precomputed_summary": summary,
                "precomputed_obj": obj,
            }
            self.video_by_name[f"{name}.mp4"] = entry
            self.video_by_path[mp] = entry

        self.png_small = (base / "snapshot" / "snapshot_small_1200x779.png").read_bytes()
        self.png_medium = (base / "snapshot" / "snapshot_medium_2000x1299.png").read_bytes()
        self.png_large = (base / "snapshot" / "snapshot_large_3600x2338.png").read_bytes()

    def select_png(self, w: int, h: int) -> bytes:
        if w == 1200 and h == 779:
            return self.png_small
        if w == 2000 and h == 1299:
            return self.png_medium
        return self.png_large

    def _get_trace_unlocked(self, trace_id: str) -> dict[str, Any]:
        tr = self.traces.get(trace_id)
        if tr is None:
            tr = {
                "last_w": 0,
                "last_h": 0,
                "last_display": "",
                "shot_fmt": "png",
                "shot_max_w": 0,
                "shot_max_h": 0,
            }
            self.traces[trace_id] = tr
        return tr

    def update_screenshot_trace(
        self, trace_id: str, out_w: int, out_h: int, display: str, fmt: str, mw: int, mh: int
    ) -> None:
        with self._trace_lock:
            tr = self._get_trace_unlocked(trace_id)
            tr["last_w"] = out_w
            tr["last_h"] = out_h
            if not display or display == "primary":
                tr["last_display"] = ""
                tr["shot_fmt"] = fmt
                tr["shot_max_w"] = mw
                tr["shot_max_h"] = mh
            else:
                tr["last_display"] = display

    def advance_click_trace(
        self, trace_id: str, space: str, then_screenshot: bool
    ) -> tuple[int, int, str, int, int]:
        with self._trace_lock:
            tr = self._get_trace_unlocked(trace_id)
            last_w, last_h = tr["last_w"], tr["last_h"]
            if space == "image" and (last_w <= 0 or last_h <= 0):
                last_w, last_h = fit_dimensions(
                    SNAPSHOT_NATIVE_W, SNAPSHOT_NATIVE_H, tr["shot_max_w"], tr["shot_max_h"]
                )
                tr["last_w"], tr["last_h"] = last_w, last_h
            out_w, out_h = fit_dimensions(
                SNAPSHOT_NATIVE_W, SNAPSHOT_NATIVE_H, tr["shot_max_w"], tr["shot_max_h"]
            )
            if then_screenshot:
                tr["last_w"], tr["last_h"] = out_w, out_h
            return last_w, last_h, tr["shot_fmt"], out_w, out_h

    def find_video(self, p: str) -> dict[str, Any] | None:
        return self.video_by_path.get(p) or self.video_by_name.get(os.path.basename(p))


def build_server(state: AppState, mode: str) -> MCPServer:
    mcp = MCPServer("bench-python", log_level="WARNING")
    read_only = types.ToolAnnotations(readOnlyHint=True)

    @mcp.tool(description="Greet a person by name", annotations=read_only)
    def greet(name: StrictStr = Field(description="Name to greet")) -> types.CallToolResult:
        return types.CallToolResult(content=[types.TextContent(type="text", text=f"Hello, {name}!")])

    if mode == "greet":
        return mcp

    @mcp.tool(description="Search the catalog", annotations=read_only)
    def search(
        query: StrictStr = Field(description="Search terms"),
        limit: StrictInt = Field(default=20, ge=1, le=200, description="Maximum results"),
    ) -> SearchResult:
        needle = query.lower()
        items: list[SearchItem] = []
        total = 0
        for _, title, lower_title in state.catalog:
            if not needle or needle in lower_title:
                total += 1
                if len(items) < limit:
                    items.append(SearchItem(title=title))
        return SearchResult(items=items, total=total)

    @mcp.tool(description="Inspect a recorded take from preloaded sidecar bytes", annotations=read_only)
    def clip_info(
        path: StrictStr = Field(description="Path to the movie take"),
    ) -> Annotated[types.CallToolResult, ClipInfoOutput]:
        if not path:
            return types.CallToolResult(
                is_error=True,
                content=[
                    types.TextContent(type="text", text='"path" is required: the movie to describe')
                ],
            )
        kf = state.find_video(path)
        if kf is None:
            return types.CallToolResult(
                is_error=True, content=[types.TextContent(type="text", text=f"no such file: {path}")]
            )
        parsed = parse_sidecar_text(kf["sidecar_text"]) if kf["has_sidecar_file"] else None
        has_log = bool(parsed and parsed["valid"])
        load_err = parsed["load_error"] if parsed else f"no event sidecar at {kf['sidecar_path']}"
        summary, obj = build_clip_info_result(
            kf["movie_path"], kf["sidecar_path"], kf["movie_bytes"], has_log, parsed, load_err
        )
        return types.CallToolResult(
            content=[types.TextContent(type="text", text=summary)], structured_content=obj
        )

    @mcp.tool(description="Return precomputed clip_info answer", annotations=read_only)
    def clip_info_precomputed(
        path: StrictStr = Field(description="Path to the movie take"),
    ) -> Annotated[types.CallToolResult, ClipInfoOutput]:
        if not path:
            return types.CallToolResult(
                is_error=True,
                content=[
                    types.TextContent(type="text", text='"path" is required: the movie to describe')
                ],
            )
        kf = state.find_video(path)
        if kf is None:
            return types.CallToolResult(
                is_error=True, content=[types.TextContent(type="text", text=f"no such file: {path}")]
            )
        return types.CallToolResult(
            content=[types.TextContent(type="text", text=kf["precomputed_summary"])],
            structured_content=kf["precomputed_obj"],
        )

    @mcp.tool(description="Inspect a recorded take from disk", annotations=read_only)
    def clip_info_fs(
        path: StrictStr = Field(description="Path to the movie take"),
    ) -> Annotated[types.CallToolResult, ClipInfoOutput]:
        if not path:
            return types.CallToolResult(
                is_error=True,
                content=[
                    types.TextContent(type="text", text='"path" is required: the movie to describe')
                ],
            )
        fixture = state.find_video(path)
        if fixture is None:
            return types.CallToolResult(
                is_error=True, content=[types.TextContent(type="text", text=f"no such file: {path}")]
            )
        abs_p = fixture["movie_path"]
        if not os.path.exists(abs_p):
            return types.CallToolResult(
                is_error=True, content=[types.TextContent(type="text", text=f"no such file: {abs_p}")]
            )
        movie_bytes = os.path.getsize(abs_p)
        sp = sidecar_path_for(abs_p)
        parsed = parse_sidecar_text(Path(sp).read_text(encoding="utf-8")) if os.path.exists(sp) else None
        has_log = bool(parsed and parsed["valid"])
        load_err = parsed["load_error"] if parsed else f"no event sidecar at {sp}"
        summary, obj = build_clip_info_result(abs_p, sp, movie_bytes, has_log, parsed, load_err)
        return types.CallToolResult(
            content=[types.TextContent(type="text", text=summary)], structured_content=obj
        )

    @mcp.tool(description="Capture a still screenshot of the simulated display", annotations=read_only)
    def screenshot(
        format: Literal["png", "jpeg"] = Field(
            default="png", description="Image encoding; default png."
        ),
        maxWidth: Annotated[
            StrictInt,
            Field(
                ge=1,
                description="Optional width bound in pixels, at least 1.",
                json_schema_extra=_drop_null_default,
            ),
        ] = None,  # type: ignore[assignment]
        maxHeight: Annotated[
            StrictInt,
            Field(
                ge=1,
                description="Optional height bound in pixels, at least 1.",
                json_schema_extra=_drop_null_default,
            ),
        ] = None,  # type: ignore[assignment]
        display: StrictStr = Field(default="primary", description="primary (default) or all."),
        trace_id: StrictStr = Field(default="default", description="Benchmark trace isolation key."),
    ) -> types.CallToolResult:
        mw = maxWidth or 0
        mh = maxHeight or 0
        out_w, out_h = fit_dimensions(SNAPSHOT_NATIVE_W, SNAPSHOT_NATIVE_H, mw, mh)
        state.update_screenshot_trace(trace_id or "default", out_w, out_h, display, format, mw, mh)
        png_bytes = state.select_png(out_w, out_h)
        b64 = base64.b64encode(png_bytes).decode("ascii")
        note = format_screenshot_note(out_w, out_h, format)
        return types.CallToolResult(
            content=[
                types.ImageContent(type="image", data=b64, mime_type="image/png"),
                types.TextContent(type="text", text=note),
            ]
        )

    @mcp.tool(description="Click at a point in image or native coordinates on the simulated display")
    def click(
        px: StrictInt = Field(description="X in the chosen space."),
        py: StrictInt = Field(description="Y in the chosen space."),
        button: Literal["left", "right", "middle"] = Field(
            default="left", description="Mouse button; default left."
        ),
        space: Literal["image", "native"] = Field(default="image", description="Pixel space of px/py."),
        then_screenshot: StrictBool = Field(
            default=True, description="Return a fresh screenshot after the action; default true."
        ),
        settle_ms: Annotated[
            StrictInt,
            Field(
                ge=0,
                le=5000,
                description="Optional settle wait in ms (0..5000).",
                json_schema_extra=_drop_null_default,
            ),
        ] = None,  # type: ignore[assignment]
        trace_id: StrictStr = Field(default="default", description="Benchmark trace isolation key."),
    ) -> types.CallToolResult:
        last_w, last_h, shot_fmt, out_w, out_h = state.advance_click_trace(
            trace_id or "default", space, then_screenshot
        )
        nx, ny = px, py
        if space == "image":
            nx = map_image_to_native(px, last_w, SNAPSHOT_NATIVE_W)
            ny = map_image_to_native(py, last_h, SNAPSHOT_NATIVE_H)
        where = (
            f"({nx}, {ny})" if (nx == px and ny == py) else f"image ({px}, {py}) -> native ({nx}, {ny})"
        )
        action_note = f"clicked at {where}"
        if not then_screenshot:
            return types.CallToolResult(content=[types.TextContent(type="text", text=action_note)])
        png_bytes = state.select_png(out_w, out_h)
        b64 = base64.b64encode(png_bytes).decode("ascii")
        shot_note = format_screenshot_note(out_w, out_h, shot_fmt)
        return types.CallToolResult(
            content=[
                types.TextContent(type="text", text=action_note),
                types.ImageContent(type="image", data=b64, mime_type="image/png"),
                types.TextContent(type="text", text=shot_note),
            ]
        )

    return mcp


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", default="full", choices=["greet", "full"])
    parser.add_argument("--transport", default="stdio", choices=["stdio", "http"])
    parser.add_argument("--port", type=int, default=8080)
    parser.add_argument("--fixtures", default="")
    args = parser.parse_args()

    state = AppState(args.fixtures if args.mode != "greet" and args.fixtures else None)
    mcp = build_server(state, args.mode)

    if args.transport == "http":
        app = mcp.streamable_http_app(
            streamable_http_path="/mcp",
            stateless_http=True,
            json_response=True,
        )
        uvicorn.run(app, host="127.0.0.1", port=args.port, log_level="warning", access_log=False)
    else:
        mcp.run(transport="stdio")


if __name__ == "__main__":
    main()
