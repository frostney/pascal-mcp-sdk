#!/usr/bin/env python3
"""Check wire contracts and semantic answers. Fail closed before timing."""

import argparse
import json
import math
import sys
from pathlib import Path

from plan import CHECKS_PER_BUILD, EXCHANGES, TARGETS, TRANSPORTS

root = Path(__file__).resolve().parents[1]
video_variants = {
    "clip_info": "clip_info_dense",
    "clip_info_precomputed": "clip_info_precomputed",
    "clip_info_fs": "clip_info_fs_dense",
}
inputs = {
    "greet": {"name": "string"},
    "search": {"query": "string", "limit": "integer"},
    **{n: {"path": "string"} for n in video_variants},
    "screenshot": {
        "maxWidth": "integer",
        "maxHeight": "integer",
        "format": "string",
        "display": "string",
        "trace_id": "string",
    },
    "click": {
        "px": "integer",
        "py": "integer",
        "trace_id": "string",
        "space": "string",
        "then_screenshot": "boolean",
        "settle_ms": "integer",
        "button": "string",
    },
}
required = {
    "greet": {"name"},
    "search": {"query"},
    "click": {"px", "py"},
    "screenshot": set(),
    **{name: {"path"} for name in video_variants},
}
video_fields = {
    "string": "path sidecar_path cursor_render target audio reason cursor_reason zoom_reason sidecar_error render_output_path",
    "integer": "bytes width height scale fps frames pointer_samples clicks usable_clicks sidecar_skipped_lines",
    "boolean": "has_sidecar raw fully_renderable can_draw_cursor can_zoom_on_click cursor_already_baked baked_zoom_on_click baked_follow_mouse baked_window_follow finished",
    "number": "duration_seconds sample_hz max_sample_gap_seconds interpolation_limit_seconds",
}
video_props = {f: t for t, fields in video_fields.items() for f in fields.split()}
video_required = set(
    "path bytes sidecar_path has_sidecar raw fully_renderable can_draw_cursor can_zoom_on_click cursor_already_baked render_output_path".split()
)
original = json.loads((root / "protocol/references/video.json").read_text())
catalog = json.loads((root / "fixtures/catalog.json").read_text())
png = json.loads((root / "fixtures/manifest.json").read_text())["snapshot"]


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def norm(value):
    if isinstance(value, dict):
        return {k: norm(v) for k, v in sorted(value.items())}
    if isinstance(value, list):
        return [norm(v) for v in value]
    if type(value) is float:
        if not math.isfinite(value):
            raise ValueError("non-finite result")
        return round(value, 9)
    return value


def compare(a, b, what):
    a, b = norm(a), norm(b)
    if a == b and (type(a) == type(b) or (type(a) in (float, int) and type(b) in (float, int))):
        if isinstance(a, dict):
            for k in a:
                compare(a[k], b[k], what + "." + k)
        elif isinstance(a, list):
            for i in range(len(a)):
                compare(a[i], b[i], what + "[" + str(i) + "]")
        return
    if isinstance(a, dict) and isinstance(b, dict):
        require(
            set(a) == set(b),
            f"{what}: unexpected {sorted(set(a) - set(b))}, missing {sorted(set(b) - set(a))}",
        )
        for k in a:
            compare(a[k], b[k], what + "." + k)
    elif isinstance(a, list) and isinstance(b, list):
        require(len(a) == len(b), f"{what}: {len(a)} items, expected {len(b)}")
        for i in range(len(a)):
            compare(a[i], b[i], what + "[" + str(i) + "]")
    else:
        raise ValueError(f"{what}: {str(a)[:240]!r}, expected {str(b)[:240]!r}")


def resolve(s, top):
    if "$ref" in s:
        ref = s["$ref"]
        require(ref.startswith("#/"), "nonlocal schema reference")
        sub = top
        for k in ref[2:].split("/"):
            sub = sub[k.replace("~1", "/").replace("~0", "~")]
        return resolve(sub, top)
    require(not any(k in s for k in ("anyOf", "oneOf", "allOf")), "unexpected composite schema")
    require(not isinstance(s.get("type"), list), "unexpected schema union")
    return s


def check_object(node, top, props, req, where):
    obj = resolve(node, top)
    require(obj.get("type") == "object", where + " must be an object")
    fields = obj.get("properties", {})
    compare(sorted(fields), sorted(props), where + " properties")
    compare(sorted(obj.get("required", [])), sorted(req), where + " required")
    result = {}
    for k, t in props.items():
        desc = resolve(fields[k], top)
        actual = desc.get("type")
        require(actual == t, f"{where}.{k} field type {actual}, expected {t}")
        result[k] = desc
    return result


def schemas(lst):
    tools = {o["name"]: o for o in lst}
    require(len(lst) == len(inputs) and set(tools) == set(inputs), "tool menu mismatch")
    for name, types in inputs.items():
        tool = tools[name]
        ins = tool["inputSchema"]
        props = check_object(ins, ins, types, required[name], name + " input")
        if name in ("screenshot", "click"):
            compare(props["trace_id"].get("default"), "default", name + " trace_id")
        if name == "screenshot":
            compare(props["format"].get("default"), "png", "default image encoding")
            compare(sorted(props["format"]["enum"]), ["jpeg", "png"], "allowed image encodings")
            compare(props["display"].get("default"), "primary", "default display")
            for key in ("maxWidth", "maxHeight"):
                compare(props[key].get("minimum"), 1, "smallest valid " + key)
        if name == "click":
            compare(sorted(props["button"]["enum"]), ["left", "middle", "right"], "buttons")
            compare(sorted(props["space"]["enum"]), ["image", "native"], "spaces")
            for k, default in [("button", "left"), ("space", "image"), ("then_screenshot", True)]:
                compare(props[k].get("default"), default, "default " + k)
            compare(
                [props["settle_ms"].get(k) for k in ("minimum", "maximum")], [0, 5000], "settle bounds"
            )
        out = tool.get("outputSchema")
        if name == "search":
            lim = props["limit"]
            compare(
                {k: lim.get(k) for k in ("minimum", "maximum", "default")},
                {"minimum": 1, "maximum": 200, "default": 20},
                "search.limit",
            )
            result = check_object(
                out, out, {"items": "array", "total": "integer"}, {"items", "total"}, "search output"
            )
            check_object(result["items"]["items"], out, {"title": "string"}, {"title"}, "search hit")
        if name in video_variants:
            require(bool(out), name + " missing outputSchema")
            check_object(out, out, video_props, video_required, name + " output")
    return tools


def verify_answers(calls, fix):
    refs = {}
    errors = {}
    wire = []
    cases = set()
    images = []
    sizes = {}
    menus = {}
    require(len(calls) == EXCHANGES, f"expected {EXCHANGES} responses")
    compare(
        [r["method"] for r in calls],
        ["server/discover", "tools/list"] + ["tools/call"] * (EXCHANGES - 2),
        "protocol sequence",
    )
    compare(
        [r["id"] for r in calls if r["class"] != "success"],
        [4, 5, *range(14, 22), 43],
        "unexpected rejection set",
    )
    for row in calls:
        require(row["status"] == 200, "unexpected response status")
        if row["transport"] == "http":
            media = row.get("content_type", "").partition(";")[0].strip().lower()
            require(media == "application/json", "expected HTTP JSON")
        name = row.get("name", "")
        args = row.get("args", {})
        kind = row["class"]
        out = row.get("output", {})
        require(row["reply_bytes"] > 0, "empty response")
        if row["method"] == "server/discover":
            require("2026-07-28" in out["supportedVersions"], "unsupported version")
            continue
        if row["method"] == "tools/list":
            menus = schemas(out["tools"])
            continue
        require(row["method"] == "tools/call", "unknown method")
        call = (name, args)
        if kind != "success":
            require(kind in ("rpc:-32602", "tool-error"), f"{name} unexpected error {kind}")
            errors[str(row["id"])] = kind
            wire.append([call, "rejected"])
            continue
        require(not out.get("isError", False), "tool error on valid call")
        content = out["content"]
        value = out.get("structuredContent")
        clean = out
        key = None
        if name == "greet":
            if args == {"name": "Ada"}:
                key = "greet"
            require(
                len(content) == 1 and content[0]["text"] == "Hello, " + args["name"] + "!",
                "unexpected greeting",
            )
        if name == "search":
            allhits = [
                {"title": r["title"]} for r in catalog if args["query"].lower() in r["title"].lower()
            ]
            want = {"items": allhits[: args.get("limit", 20)], "total": len(allhits)}
            compare(value, want, "search structured reply")
            require(len(content) == 1 and content[0]["type"] == "text", "search text block count")
            compare(json.loads(content[0]["text"]), want, "search text reply")
            clean = want
            if args == {"query": "pascal"}:
                key = "search"
        if name in video_variants:
            stem = Path(args["path"]).stem
            want = original[stem]
            way = name + "/" + stem
            actual = {"summary": content[0]["text"], "structured": value}
            require(len(content) == 1 and content[0]["type"] == "text", way + " content shape")
            compare(json.loads(json.dumps(actual).replace(fix, "<fixtures>")), want, way)
            cases.add((name, stem))
            if stem == "dense":
                key = video_variants[name]
        if name in ("screenshot", "click"):
            idx = int(name == "click")
            require(
                [c["type"] for c in content] == ["text"] * idx + ["image", "text"], "image block order"
            )
            require(content[idx]["mimeType"] == "image/png", "image mime type")
            image_key = next(
                (k for k, v in png.items() if "sha256:" + v["sha256"] == content[idx]["data"]), None
            )
            require(image_key is not None, "unknown PNG digest")
            meta = png[image_key]
            dims = str(meta["width"]) + "x" + str(meta["height"])
            require(
                content[idx + 1]["text"].startswith("screenshot " + dims + " png"),
                "wrong dimensions or image description",
            )
            images.append([name, dims])
            if name == "screenshot":
                key = "snapshot_" + image_key.split("_")[0]
            if name == "click" and dims == "2000x1299":
                require(
                    content[0]["text"] == "clicked at image (1678, 937) -> native (3020, 1686)",
                    "medium coordinate mapping",
                )
                key = "snapshot_click_medium"
            elif name == "click":
                expected = {
                    "1200x779": "clicked at image (600, 390) -> native (1800, 1171)",
                    "3600x2338": "clicked at (100, 200)",
                }
                compare(content[0]["text"], expected[dims], "coordinate mapping")
        if key:
            if key in refs:
                compare(refs[key], out, key + " repeated result")
            refs[key] = out
            sizes[key] = row["reply_bytes"]
        wire.append([call, clean])
    require(len(cases) == 3 * len(original), "not every Video case was checked on all paths")
    compare(
        images,
        [
            [action, dims]
            for dims, seq in [("2000x1299", "scc"), ("1200x779", "scc"), ("3600x2338", "sc")]
            for c in seq
            for action in [("screenshot" if c == "s" else "click")]
        ],
        "image cases",
    )
    require(len(errors) == 11, f"expected 11 invalid inputs/missing file, got {len(errors)}")
    require(len(refs) == 9, f"incomplete oracle {list(refs)}")
    require(len(menus) == 7, "no schema evidence")
    return wire, refs, errors, sizes


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("raw", type=Path)
    ap.add_argument("fixtures", type=Path)
    a = ap.parse_args()
    failures = []
    first = None
    index = {}
    total = 0
    oracle = None
    for target in TARGETS:
        data = json.loads((a.raw / f"verify_{target}.json").read_text())
        require(data["failed"] == 0 and data["passed"] == CHECKS_PER_BUILD, target + " failed the driver gate")
        require(len(data["observations"]) == EXCHANGES * len(TRANSPORTS), "missing or extra exchange")
        total += data["passed"]
        index[target] = {}
        for t in TRANSPORTS:
            rows = [x for x in data["observations"] if x["transport"] == t]
            try:
                require([r["id"] for r in rows] == list(range(1, len(rows) + 1)), "missing request")
                wire, refs, errors, sizes = verify_answers(rows, str(a.fixtures))
                expected = "rpc:-32602" if target.startswith("rust-") else "tool-error"
                require(
                    all(kind == ("tool-error" if k == "43" else expected) for k, kind in errors.items()),
                    "unexpected error class",
                )
                if first is None:
                    first = wire
                    oracle = refs
                compare(wire, first, "cross-target and cross-transport results")
                index[target][t] = {
                    "requests": len(rows),
                    "errors_by_request_id": errors,
                    "reply_bytes": sizes,
                }
                print(
                    f"{target:19s} {t:6s} 7 tool contracts, {len(rows)} exchanges, {len(errors)} expected errors"
                )
            except (ValueError, KeyError, TypeError, IndexError) as e:
                failures.append(f"{target}/{t}: {e}")
    if failures:
        sys.exit("\n".join(failures))
    (a.raw / "oracle.json").write_text(json.dumps(oracle, indent=2, sort_keys=True) + "\n")
    evidence = {"driver_assertions": total, "reference_cases": len(original), "targets": index}
    (a.raw / "contracts.json").write_text(json.dumps(evidence, indent=2, sort_keys=True) + "\n")
    print("SEMANTIC_GATE_PASSED")


if __name__ == "__main__":
    main()
