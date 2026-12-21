use std::{
    borrow::Cow,
    collections::HashMap,
    fs,
    path::Path,
    sync::{Arc, Mutex},
};

use anyhow::{Context, Result};
use base64::Engine as _;
use rmcp::{
    ErrorData as McpError, RoleServer, ServerHandler, ServiceExt,
    model::*,
    service::RequestContext,
    transport::{
        stdio,
        streamable_http_server::{
            StreamableHttpServerConfig, StreamableHttpService, session::local::LocalSessionManager,
        },
    },
};
use serde_json::{Map, Value, json};
use tokio_util::sync::CancellationToken;

const SIDECAR_EXTENSION: &str = ".video.jsonl";
const SIDECAR_FORMAT_NAME: &str = "video-events";
const SIDECAR_FORMAT_VERSION: i64 = 1;
const DEFAULT_SIDECAR_SAMPLE_HZ: f64 = 30.0;
const INTERPOLATED_GAP_SAMPLES: f64 = 15.0;
const MIN_INTERPOLATED_GAP_SECONDS: f64 = 0.5;
const MAX_INTERPOLATED_GAP_SECONDS: f64 = 2.0;
const MIN_BELIEVABLE_SAMPLE_HZ: f64 = 0.01;
const MAX_SIDECAR_LINE_DEPTH: usize = 64;
const MAX_SIDECAR_LINE_BYTES: usize = 1024 * 1024;
const RENDERED_FILE_SUFFIX: &str = "-rendered";
const SNAPSHOT_NATIVE_W: i32 = 3600;
const SNAPSHOT_NATIVE_H: i32 = 2338;

struct CatalogItem {
    title: String,
    lower_title: String,
}

#[derive(Clone, Default)]
struct SidecarHeader {
    version: i64,
    target_kind: String,
    pixel_width: i64,
    pixel_height: i64,
    scale: i64,
    fps: i64,
    sample_hz: f64,
    base_x: f64,
    base_y: f64,
    base_width: f64,
    base_height: f64,
    menu_bar_inset: f64,
    cursor_render: String,
    baked_zoom_on_click: bool,
    baked_follow_mouse: bool,
    baked_window_follow: bool,
    audio_mode: String,
}

struct SidecarSample {
    time: f64,
    src_x: f64,
    src_y: f64,
    src_w: f64,
    src_h: f64,
}

struct SidecarButton {
    time: f64,
    x: f64,
    y: f64,
    button: i64,
    down: bool,
}

struct ParsedSidecar {
    valid: bool,
    load_error: String,
    header: SidecarHeader,
    has_anchor: bool,
    anchor_host: f64,
    samples: Vec<SidecarSample>,
    buttons: Vec<SidecarButton>,
    has_trailer: bool,
    trailer_frames: i64,
    trailer_duration: f64,
    skipped_lines: i64,
}

struct VideoFixture {
    movie_path: String,
    sidecar_path: String,
    movie_bytes: i64,
    has_sidecar_file: bool,
    sidecar_text: String,
    precomputed_summary: String,
    precomputed_obj: Value,
}

#[derive(Clone)]
struct SnapshotTrace {
    last_w: i32,
    last_h: i32,
    last_display: String,
    shot_fmt: String,
    shot_max_w: i32,
    shot_max_h: i32,
}

impl Default for SnapshotTrace {
    fn default() -> Self {
        Self {
            last_w: 0,
            last_h: 0,
            last_display: String::new(),
            shot_fmt: "png".to_string(),
            shot_max_w: 0,
            shot_max_h: 0,
        }
    }
}

struct AppState {
    mode: String,
    catalog: Vec<CatalogItem>,
    video_by_name: HashMap<String, usize>,
    video_by_path: HashMap<String, usize>,
    video_fixtures: Vec<VideoFixture>,
    png_small: Vec<u8>,
    png_medium: Vec<u8>,
    png_large: Vec<u8>,
    traces: Mutex<HashMap<String, SnapshotTrace>>,
    tools: Vec<Tool>,
}

fn sidecar_path_for(movie_path: &str) -> String {
    if movie_path.is_empty() {
        return String::new();
    }
    let p = Path::new(movie_path);
    match p.extension().and_then(|e| e.to_str()) {
        Some(ext) => {
            let cut = movie_path.len() - ext.len() - 1;
            format!("{}{}", &movie_path[..cut], SIDECAR_EXTENSION)
        }
        None => format!("{}{}", movie_path, SIDECAR_EXTENSION),
    }
}

fn default_mcp_render_path(input_path: &str) -> String {
    if input_path.is_empty() {
        return String::new();
    }
    let p = Path::new(input_path);
    let ext = p
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| format!(".{}", e))
        .unwrap_or_default();
    let stem = &input_path[..input_path.len() - ext.len()];
    if stem.to_ascii_lowercase().ends_with("-raw") {
        return format!("{}{}", &stem[..stem.len() - 4], ext);
    }
    format!("{}{}{}", stem, RENDERED_FILE_SUFFIX, ext)
}

fn sidecar_line_within_limits(line: &str) -> bool {
    if line.len() > MAX_SIDECAR_LINE_BYTES {
        return false;
    }
    let mut depth = 0usize;
    let mut in_str = false;
    let mut esc = false;
    for b in line.bytes() {
        if in_str {
            if esc {
                esc = false;
            } else if b == b'\\' {
                esc = true;
            } else if b == b'"' {
                in_str = false;
            }
        } else {
            match b {
                b'"' => in_str = true,
                b'{' | b'[' => {
                    depth += 1;
                    if depth > MAX_SIDECAR_LINE_DEPTH {
                        return false;
                    }
                }
                b'}' | b']' => depth = depth.saturating_sub(1),
                _ => {}
            }
        }
    }
    true
}

fn j_str<'a>(m: &'a Map<String, Value>, k: &str, def: &'a str) -> &'a str {
    m.get(k).and_then(|v| v.as_str()).unwrap_or(def)
}

fn j_f64(m: &Map<String, Value>, k: &str, def: f64) -> f64 {
    m.get(k).and_then(|v| v.as_f64()).unwrap_or(def)
}

fn j_i64(m: &Map<String, Value>, k: &str, def: i64) -> i64 {
    m.get(k)
        .and_then(|v| v.as_i64().or_else(|| v.as_f64().map(|f| f as i64)))
        .unwrap_or(def)
}

fn j_bool(m: &Map<String, Value>, k: &str, def: bool) -> bool {
    m.get(k).and_then(|v| v.as_bool()).unwrap_or(def)
}

fn parse_sidecar_text(text: &str) -> ParsedSidecar {
    let mut res = ParsedSidecar {
        valid: false,
        load_error: String::new(),
        header: SidecarHeader {
            version: SIDECAR_FORMAT_VERSION,
            target_kind: "display".to_string(),
            pixel_width: 0,
            pixel_height: 0,
            scale: 1,
            fps: 30,
            sample_hz: DEFAULT_SIDECAR_SAMPLE_HZ,
            base_x: 0.0,
            base_y: 0.0,
            base_width: 0.0,
            base_height: 0.0,
            menu_bar_inset: 0.0,
            cursor_render: "none".to_string(),
            baked_zoom_on_click: false,
            baked_follow_mouse: false,
            baked_window_follow: false,
            audio_mode: "none".to_string(),
        },
        has_anchor: false,
        anchor_host: 0.0,
        samples: Vec::new(),
        buttons: Vec::new(),
        has_trailer: false,
        trailer_frames: 0,
        trailer_duration: 0.0,
        skipped_lines: 0,
    };

    let (mut carry_x, mut carry_y, mut carry_w, mut carry_h) = (0.0, 0.0, 0.0, 0.0);
    let mut has_carry = false;
    let mut too_new = false;
    let mut foreign_fmt = false;
    let mut foreign_fmt_name = String::new();

    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        if !sidecar_line_within_limits(line) {
            res.skipped_lines += 1;
            continue;
        }
        let Ok(Value::Object(obj)) = serde_json::from_str::<Value>(line) else {
            res.skipped_lines += 1;
            continue;
        };
        let kind = j_str(&obj, "k", "");
        match kind {
            "header" => {
                let fmt_name = j_str(&obj, "format", "");
                if fmt_name != SIDECAR_FORMAT_NAME {
                    foreign_fmt = true;
                    foreign_fmt_name = fmt_name.to_string();
                    break;
                }
                let ver = j_i64(&obj, "version", 1);
                res.header.version = ver;
                if ver > SIDECAR_FORMAT_VERSION {
                    too_new = true;
                    break;
                }
                res.header.target_kind = j_str(&obj, "target", "display").to_string();
                res.header.pixel_width = j_i64(&obj, "pixelWidth", 0);
                res.header.pixel_height = j_i64(&obj, "pixelHeight", 0);
                res.header.scale = j_i64(&obj, "scale", 1);
                res.header.fps = j_i64(&obj, "fps", 30);
                res.header.sample_hz = j_f64(&obj, "sampleHz", DEFAULT_SIDECAR_SAMPLE_HZ);
                res.header.base_x = j_f64(&obj, "baseX", 0.0);
                res.header.base_y = j_f64(&obj, "baseY", 0.0);
                res.header.base_width = j_f64(&obj, "baseWidth", 0.0);
                res.header.base_height = j_f64(&obj, "baseHeight", 0.0);
                res.header.menu_bar_inset = j_f64(&obj, "menuBarInset", 0.0);
                res.header.cursor_render = j_str(&obj, "cursor", "none").to_string();
                res.header.baked_zoom_on_click = j_bool(&obj, "bakedZoomOnClick", false);
                res.header.baked_follow_mouse = j_bool(&obj, "bakedFollowMouse", false);
                res.header.baked_window_follow = j_bool(&obj, "bakedWindowFollow", false);
                res.header.audio_mode = j_str(&obj, "audio", "none").to_string();
            }
            "anchor" => {
                let h = j_f64(&obj, "host", 0.0);
                if !h.is_finite() {
                    res.skipped_lines += 1;
                } else {
                    res.anchor_host = h;
                    res.has_anchor = true;
                }
            }
            "cursor" => {
                if !has_carry {
                    carry_x = res.header.base_x;
                    carry_y = res.header.base_y;
                    carry_w = res.header.base_width;
                    carry_h = res.header.base_height;
                    has_carry = true;
                }
                let t = j_f64(&obj, "t", 0.0);
                let x = j_f64(&obj, "x", 0.0);
                let y = j_f64(&obj, "y", 0.0);
                let sx = j_f64(&obj, "sx", carry_x);
                let sy = j_f64(&obj, "sy", carry_y);
                let sw = j_f64(&obj, "sw", carry_w);
                let sh = j_f64(&obj, "sh", carry_h);
                if !t.is_finite()
                    || !x.is_finite()
                    || !y.is_finite()
                    || !sx.is_finite()
                    || !sy.is_finite()
                    || !sw.is_finite()
                    || !sh.is_finite()
                {
                    res.skipped_lines += 1;
                    continue;
                }
                carry_x = sx;
                carry_y = sy;
                carry_w = sw;
                carry_h = sh;
                if let Some(last) = res.samples.last()
                    && t <= last.time
                {
                    res.skipped_lines += 1;
                    continue;
                }
                res.samples.push(SidecarSample {
                    time: t,
                    src_x: sx,
                    src_y: sy,
                    src_w: sw,
                    src_h: sh,
                });
            }
            "button" => {
                let t = j_f64(&obj, "t", 0.0);
                let x = j_f64(&obj, "x", 0.0);
                let y = j_f64(&obj, "y", 0.0);
                let n = j_i64(&obj, "n", 0);
                let d = j_bool(&obj, "d", false);
                if !t.is_finite() || !x.is_finite() || !y.is_finite() {
                    res.skipped_lines += 1;
                    continue;
                }
                res.buttons.push(SidecarButton {
                    time: t,
                    x,
                    y,
                    button: n,
                    down: d,
                });
            }
            "trailer" => {
                let dur = j_f64(&obj, "duration", 0.0);
                if !dur.is_finite() {
                    res.skipped_lines += 1;
                } else {
                    res.trailer_frames = j_i64(&obj, "frames", 0);
                    res.trailer_duration = dur;
                    res.has_trailer = true;
                }
            }
            _ => res.skipped_lines += 1,
        }
    }

    if foreign_fmt {
        res.load_error = if foreign_fmt_name.is_empty() {
            format!(
                r#"Missing event format, expected "{}""#,
                SIDECAR_FORMAT_NAME
            )
        } else {
            format!(
                r#"Invalid event format "{}", not "{}""#,
                foreign_fmt_name, SIDECAR_FORMAT_NAME
            )
        };
        return res;
    }
    if too_new {
        res.load_error = format!(
            "Event schema version {} differs from version {}",
            res.header.version, SIDECAR_FORMAT_VERSION
        );
        return res;
    }
    res.valid = true;
    res
}

fn max_interpolated_gap(log: &ParsedSidecar) -> f64 {
    let mut r = MIN_INTERPOLATED_GAP_SECONDS;
    if log.header.sample_hz >= MIN_BELIEVABLE_SAMPLE_HZ {
        r = r.max(INTERPOLATED_GAP_SAMPLES / log.header.sample_hz);
    }
    r.min(MAX_INTERPOLATED_GAP_SECONDS)
}

fn largest_sample_gap(log: &ParsedSidecar) -> f64 {
    let mut best = 0.0f64;
    for w in log.samples.windows(2) {
        let g = w[1].time - w[0].time;
        if g > best {
            best = g;
        }
    }
    best
}

fn framing_rect_at(log: &ParsedSidecar, movie_sec: f64) -> (f64, f64, f64, f64, bool) {
    let h = &log.header;
    if !log.has_anchor || log.samples.is_empty() {
        return (h.base_x, h.base_y, h.base_width, h.base_height, false);
    }
    let target = log.anchor_host + movie_sec;
    let last = log.samples.last().unwrap();
    if target > last.time + max_interpolated_gap(log) {
        return (h.base_x, h.base_y, h.base_width, h.base_height, true);
    }
    let first = &log.samples[0];
    if target <= first.time {
        return (first.src_x, first.src_y, first.src_w, first.src_h, false);
    }
    if target >= last.time {
        return (last.src_x, last.src_y, last.src_w, last.src_h, false);
    }
    let (mut lo, mut hi) = (0usize, log.samples.len() - 1);
    while hi - lo > 1 {
        let mid = (lo + hi) / 2;
        if log.samples[mid].time <= target {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    let s = &log.samples[lo];
    (s.src_x, s.src_y, s.src_w, s.src_h, false)
}

fn usable_clicks_count(log: &ParsedSidecar) -> i64 {
    let h = &log.header;
    if !log.has_anchor || h.target_kind == "window" || h.base_width <= 0.0 || h.base_height <= 0.0 {
        return 0;
    }
    let mut count = 0i64;
    for ev in &log.buttons {
        if !ev.down || ev.button != 0 {
            continue;
        }
        if ev.y < h.menu_bar_inset {
            continue;
        }
        let sec = ev.time - log.anchor_host;
        let (mut fx, mut fy, mut fw, mut fh, stale) = framing_rect_at(log, sec);
        if stale || fw <= 0.0 || fh <= 0.0 {
            fx = h.base_x;
            fy = h.base_y;
            fw = h.base_width;
            fh = h.base_height;
        }
        if ev.x >= fx && ev.x <= fx + fw && ev.y >= fy && ev.y <= fy + fh {
            count += 1;
        }
    }
    count
}

fn is_raw_take(h: &SidecarHeader) -> bool {
    (h.cursor_render == "none" || h.cursor_render == "smooth")
        && !h.baked_zoom_on_click
        && !h.baked_follow_mouse
        && !h.baked_window_follow
}

fn build_clip_info_result(
    movie_path: &str,
    sidecar_path: &str,
    movie_bytes: i64,
    has_log: bool,
    log: Option<&ParsedSidecar>,
    load_err: &str,
) -> (String, Value) {
    let mut cursor_already_baked = false;
    let mut can_draw_cursor = false;
    let mut can_zoom_on_click = false;
    let mut fully_renderable = false;
    let mut reason = String::new();
    let mut cursor_reason = String::new();
    let mut zoom_reason = String::new();

    if !has_log || log.is_none() {
        reason = "Recording has no event file".to_string();
    } else if let Some(l) = log {
        let h = &l.header;
        cursor_already_baked = h.cursor_render == "system" || h.cursor_render == "baked";
        let mappable = h.target_kind != "window"
            && l.has_anchor
            && !l.samples.is_empty()
            && h.base_width > 0.0
            && h.base_height > 0.0;
        if !mappable {
            if h.target_kind == "window" {
                reason = "Window coordinates unavailable".to_string();
            } else if !l.has_anchor {
                reason = "Missing time anchor".to_string();
            } else if l.samples.is_empty() {
                reason = "No pointer samples".to_string();
            } else {
                reason = "No display rectangle".to_string();
            }
        } else {
            can_draw_cursor = !cursor_already_baked;
            fully_renderable = is_raw_take(h);
            can_zoom_on_click = !l.buttons.is_empty() && !h.baked_zoom_on_click;
            if !can_draw_cursor {
                cursor_reason = "Cursor embedded in video".to_string();
            }
            if h.baked_zoom_on_click {
                zoom_reason = "Click zoom already applied".to_string();
            } else if l.buttons.is_empty() {
                zoom_reason = "No clicks recorded".to_string();
            }
            if !cursor_reason.is_empty() {
                reason = cursor_reason.clone();
            } else if h.baked_zoom_on_click {
                reason = zoom_reason.clone();
            } else if !fully_renderable {
                reason = "Fixed framing".to_string();
            } else {
                reason = zoom_reason.clone();
            }
        }
    }

    let raw = has_log && log.map(|l| is_raw_take(&l.header)).unwrap_or(false);
    let mut obj = Map::new();
    obj.insert("path".into(), json!(movie_path));
    obj.insert("bytes".into(), json!(movie_bytes));
    obj.insert("sidecar_path".into(), json!(sidecar_path));
    obj.insert("has_sidecar".into(), json!(has_log));
    obj.insert("raw".into(), json!(raw));
    obj.insert("fully_renderable".into(), json!(fully_renderable));
    obj.insert("can_draw_cursor".into(), json!(can_draw_cursor));
    obj.insert("can_zoom_on_click".into(), json!(can_zoom_on_click));
    obj.insert("cursor_already_baked".into(), json!(cursor_already_baked));
    obj.insert(
        "render_output_path".into(),
        json!(default_mcp_render_path(movie_path)),
    );
    if !reason.is_empty() {
        obj.insert("reason".into(), json!(reason));
    }
    if !cursor_reason.is_empty() {
        obj.insert("cursor_reason".into(), json!(cursor_reason));
    }
    if !zoom_reason.is_empty() {
        obj.insert("zoom_reason".into(), json!(zoom_reason));
    }
    if !has_log && !load_err.is_empty() {
        obj.insert("sidecar_error".into(), json!(load_err));
    }

    let Some(l) = (if has_log { log } else { None }) else {
        let mut summary = format!("{}: Event file unavailable", movie_path);
        if !load_err.is_empty() {
            summary.push_str(&format!(" ({})", load_err));
        }
        return (summary, Value::Object(obj));
    };

    let h = &l.header;
    let usable = usable_clicks_count(l);
    let gap = largest_sample_gap(l);
    let limit = max_interpolated_gap(l);

    obj.insert("cursor_render".into(), json!(h.cursor_render));
    obj.insert("target".into(), json!(h.target_kind));
    obj.insert("baked_zoom_on_click".into(), json!(h.baked_zoom_on_click));
    obj.insert("baked_follow_mouse".into(), json!(h.baked_follow_mouse));
    obj.insert("baked_window_follow".into(), json!(h.baked_window_follow));
    obj.insert("width".into(), json!(h.pixel_width));
    obj.insert("height".into(), json!(h.pixel_height));
    obj.insert("scale".into(), json!(h.scale));
    obj.insert("fps".into(), json!(h.fps));
    obj.insert("audio".into(), json!(h.audio_mode));
    obj.insert("sample_hz".into(), json!(h.sample_hz));
    obj.insert("pointer_samples".into(), json!(l.samples.len()));
    obj.insert("clicks".into(), json!(l.buttons.len()));
    obj.insert("usable_clicks".into(), json!(usable));
    obj.insert("max_sample_gap_seconds".into(), json!(gap));
    obj.insert("interpolation_limit_seconds".into(), json!(limit));
    obj.insert("finished".into(), json!(l.has_trailer));
    obj.insert("sidecar_skipped_lines".into(), json!(l.skipped_lines));
    if l.has_trailer {
        obj.insert("duration_seconds".into(), json!(l.trailer_duration));
        obj.insert("frames".into(), json!(l.trailer_frames));
    }

    let effects = match (can_draw_cursor, can_zoom_on_click) {
        (true, true) => "cursor and zoom available for replay",
        (true, false) => "cursor available for replay",
        (false, true) => "zoom available for replay",
        (false, false) => "nothing",
    };
    let mut summary = format!(
        "{}: {}x{}, {} pointer samples, {} clicks, cursor {} in this video. {}",
        movie_path,
        h.pixel_width,
        h.pixel_height,
        l.samples.len(),
        l.buttons.len(),
        h.cursor_render,
        effects
    );
    if !reason.is_empty() {
        summary.push_str(&format!(" ({})", reason));
    }
    if can_draw_cursor && gap > limit {
        summary.push_str(&format!(". Sample gap {:.1}s exceeds {:.1}s", gap, limit));
    }
    if l.skipped_lines == 1 {
        summary.push_str(". 1 invalid event line skipped");
    } else if l.skipped_lines > 1 {
        summary.push_str(&format!(
            ". {} invalid event lines skipped",
            l.skipped_lines
        ));
    }
    (summary, Value::Object(obj))
}

fn fit_dimensions(src_w: i32, src_h: i32, max_w: i32, max_h: i32) -> (i32, i32) {
    if src_w <= 0 || src_h <= 0 {
        return (src_w, src_h);
    }
    let mut scale = 1.0f64;
    if max_w > 0 {
        scale = max_w as f64 / src_w as f64;
    }
    let mut scale_h = 1.0f64;
    if max_h > 0 {
        scale_h = max_h as f64 / src_h as f64;
    }
    if scale_h < scale {
        scale = scale_h;
    }
    if scale >= 1.0 {
        return (src_w, src_h);
    }
    let ow = ((src_w as f64 * scale).round() as i32).max(1);
    let oh = ((src_h as f64 * scale).round() as i32).max(1);
    (ow, oh)
}

fn map_image_to_native(img: i32, img_size: i32, native_size: i32) -> i32 {
    if img_size <= 0 || native_size <= 0 {
        return img;
    }
    if img <= 0 {
        return 0;
    }
    if img >= img_size {
        return native_size - 1;
    }
    let r = ((2i64 * img as i64 * native_size as i64 + img_size as i64) / (2i64 * img_size as i64))
        as i32;
    r.min(native_size - 1)
}

fn format_screenshot_note(w: i32, h: i32, fmt: &str) -> String {
    if w != SNAPSHOT_NATIVE_W || h != SNAPSHOT_NATIVE_H {
        format!(
            r#"screenshot {}x{} {}. Source size {}x{} (factors {:.4}x/{:.4}y). Use the displayed image coordinates to select a point."#,
            w,
            h,
            fmt,
            SNAPSHOT_NATIVE_W,
            SNAPSHOT_NATIVE_H,
            SNAPSHOT_NATIVE_W as f64 / w as f64,
            SNAPSHOT_NATIVE_H as f64 / h as f64
        )
    } else {
        format!(
            "screenshot {}x{} {} (native resolution with a one-to-one coordinate mapping)",
            w, h, fmt
        )
    }
}

fn schema_obj(v: Value) -> Arc<JsonObject> {
    match v {
        Value::Object(m) => Arc::new(m),
        _ => panic!("schema must be JSON object"),
    }
}

fn make_tool(name: &str, desc: &str, input: Value, output: Option<Value>, read_only: bool) -> Tool {
    let mut t = Tool::new(
        Cow::Owned(name.to_string()),
        Cow::Owned(desc.to_string()),
        schema_obj(input),
    );
    if let Some(out) = output {
        t.output_schema = Some(schema_obj(out));
    }
    if read_only {
        let mut ann = ToolAnnotations::default();
        ann.read_only_hint = Some(true);
        t.annotations = Some(ann);
    }
    t
}

fn build_tools(mode: &str) -> Vec<Tool> {
    let mut tools = vec![make_tool(
        "greet",
        "Greet a person by name",
        json!({
            "type": "object",
            "properties": {"name": {"type": "string", "description": "Name to greet"}},
            "required": ["name"]
        }),
        None,
        true,
    )];
    if mode == "greet" {
        return tools;
    }
    tools.push(make_tool(
        "search",
        "Search the catalog",
        json!({
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "Search terms"},
                "limit": {"type": "integer", "description": "Maximum results", "minimum": 1, "maximum": 200, "default": 20}
            },
            "required": ["query"]
        }),
        Some(json!({
            "type": "object",
            "properties": {
                "items": {"type": "array", "items": {"type": "object", "properties": {"title": {"type": "string"}}, "required": ["title"]}},
                "total": {"type": "integer"}
            },
            "required": ["items", "total"]
        })),
        true,
    ));

    let take_in = json!({
        "type": "object",
        "properties": {"path": {"type": "string", "description": "Path to the movie take"}},
        "required": ["path"]
    });
    let take_out = json!({
        "type": "object",
        "properties": {
            "path":{"type":"string"},"bytes":{"type":"integer"},"sidecar_path":{"type":"string"},
            "has_sidecar":{"type":"boolean"},"raw":{"type":"boolean"},"fully_renderable":{"type":"boolean"},
            "can_draw_cursor":{"type":"boolean"},"can_zoom_on_click":{"type":"boolean"},
            "cursor_already_baked":{"type":"boolean"},"cursor_render":{"type":"string"},"target":{"type":"string"},
            "baked_zoom_on_click":{"type":"boolean"},"baked_follow_mouse":{"type":"boolean"},
            "baked_window_follow":{"type":"boolean"},"width":{"type":"integer"},"height":{"type":"integer"},
            "scale":{"type":"integer"},"fps":{"type":"integer"},"audio":{"type":"string"},
            "duration_seconds":{"type":"number"},"frames":{"type":"integer"},"pointer_samples":{"type":"integer"},
            "clicks":{"type":"integer"},"usable_clicks":{"type":"integer"},"sample_hz":{"type":"number"},
            "max_sample_gap_seconds":{"type":"number"},"interpolation_limit_seconds":{"type":"number"},
            "finished":{"type":"boolean"},"reason":{"type":"string"},"cursor_reason":{"type":"string"},
            "zoom_reason":{"type":"string"},"sidecar_error":{"type":"string"},
            "sidecar_skipped_lines":{"type":"integer"},"render_output_path":{"type":"string"}
        },
        "required":["path","bytes","sidecar_path","has_sidecar","raw","fully_renderable","can_draw_cursor","can_zoom_on_click","cursor_already_baked","render_output_path"]
    });
    tools.push(make_tool(
        "clip_info",
        "Inspect a recorded take from preloaded sidecar bytes",
        take_in.clone(),
        Some(take_out.clone()),
        true,
    ));
    tools.push(make_tool(
        "clip_info_precomputed",
        "Return precomputed clip_info answer",
        take_in.clone(),
        Some(take_out.clone()),
        true,
    ));
    tools.push(make_tool(
        "clip_info_fs",
        "Inspect a recorded take from disk",
        take_in,
        Some(take_out),
        true,
    ));

    tools.push(make_tool(
        "screenshot",
        "Capture a still screenshot of the simulated display",
        json!({
            "type": "object",
            "properties": {
                "format": {"type": "string", "enum": ["png", "jpeg"], "default": "png", "description": "Image encoding; default png."},
                "maxWidth": {"type": "integer", "minimum": 1, "description": "Optional width bound in pixels, at least 1."},
                "maxHeight": {"type": "integer", "minimum": 1, "description": "Optional height bound in pixels, at least 1."},
                "display": {"type": "string", "default": "primary", "description": "primary (default) or all."},
                "trace_id": {"type": "string", "default": "default", "description": "Benchmark trace isolation key."}
            }
        }),
        None,
        true,
    ));
    tools.push(make_tool(
        "click",
        "Click at a point in image or native coordinates on the simulated display",
        json!({
            "type": "object",
            "properties": {
                "px": {"type": "integer", "description": "X in the chosen space."},
                "py": {"type": "integer", "description": "Y in the chosen space."},
                "button": {"type": "string", "enum": ["left", "right", "middle"], "default": "left", "description": "Mouse button; default left."},
                "space": {"type": "string", "enum": ["image", "native"], "default": "image", "description": "Pixel space of px/py."},
                "then_screenshot": {"type": "boolean", "default": true, "description": "Return a fresh screenshot after the action; default true."},
                "settle_ms": {"type": "integer", "minimum": 0, "maximum": 5000, "description": "Optional settle wait in ms (0..5000)."},
                "trace_id": {"type": "string", "default": "default", "description": "Benchmark trace isolation key."}
            },
            "required": ["px", "py"]
        }),
        None,
        false,
    ));
    tools
}

fn load_state(mode: &str, fixtures_dir: Option<&str>) -> Result<Arc<AppState>> {
    let tools = build_tools(mode);
    if mode == "greet" || fixtures_dir.is_none() || fixtures_dir == Some("") {
        return Ok(Arc::new(AppState {
            mode: mode.to_string(),
            catalog: Vec::new(),
            video_by_name: HashMap::new(),
            video_by_path: HashMap::new(),
            video_fixtures: Vec::new(),
            png_small: Vec::new(),
            png_medium: Vec::new(),
            png_large: Vec::new(),
            traces: Mutex::new(HashMap::new()),
            tools,
        }));
    }
    let abs = std::path::absolute(fixtures_dir.unwrap()).context("resolve fixtures dir")?;
    let cat_text = fs::read_to_string(abs.join("catalog.json"))?;
    let cat_vals: Vec<Value> = serde_json::from_str(&cat_text)?;
    let mut catalog = Vec::with_capacity(cat_vals.len());
    for v in cat_vals {
        let title = v["title"].as_str().unwrap_or("").to_string();
        let lower_title = title.to_lowercase();
        catalog.push(CatalogItem { title, lower_title });
    }

    let cases = [
        "sparse",
        "outside_frame",
        "dense",
        "missing_sidecar",
        "incomplete",
        "fixed_cursor",
        "no_clicks",
    ];
    let mut video_fixtures = Vec::new();
    let mut video_by_name = HashMap::new();
    let mut video_by_path = HashMap::new();
    for name in cases {
        let mp = abs.join("video").join(format!("{}.mp4", name));
        let mp_str = mp.to_string_lossy().to_string();
        let sp_str = sidecar_path_for(&mp_str);
        let movie_bytes = fs::metadata(&mp)?.len() as i64;
        let has_sc = Path::new(&sp_str).exists();
        let sidecar_text = if has_sc {
            fs::read_to_string(&sp_str)?
        } else {
            String::new()
        };
        let parsed = if has_sc {
            Some(parse_sidecar_text(&sidecar_text))
        } else {
            None
        };
        let has_log = parsed.as_ref().map(|p| p.valid).unwrap_or(false);
        let load_err = parsed
            .as_ref()
            .map(|p| p.load_error.clone())
            .unwrap_or_else(|| format!("no event sidecar at {}", sp_str));
        let (summary, obj) = build_clip_info_result(
            &mp_str,
            &sp_str,
            movie_bytes,
            has_log,
            parsed.as_ref(),
            &load_err,
        );
        let idx = video_fixtures.len();
        video_by_name.insert(format!("{}.mp4", name), idx);
        video_by_path.insert(mp_str.clone(), idx);
        video_fixtures.push(VideoFixture {
            movie_path: mp_str,
            sidecar_path: sp_str,
            movie_bytes,
            has_sidecar_file: has_sc,
            sidecar_text,
            precomputed_summary: summary,
            precomputed_obj: obj,
        });
    }

    let png_small = fs::read(abs.join("snapshot").join("snapshot_small_1200x779.png"))?;
    let png_medium = fs::read(abs.join("snapshot").join("snapshot_medium_2000x1299.png"))?;
    let png_large = fs::read(abs.join("snapshot").join("snapshot_large_3600x2338.png"))?;

    Ok(Arc::new(AppState {
        mode: mode.to_string(),
        catalog,
        video_by_name,
        video_by_path,
        video_fixtures,
        png_small,
        png_medium,
        png_large,
        traces: Mutex::new(HashMap::new()),
        tools,
    }))
}

#[derive(Clone)]
struct BenchServer {
    state: Arc<AppState>,
}

impl BenchServer {
    fn select_png(&self, w: i32, h: i32) -> &[u8] {
        if w == 1200 && h == 779 {
            &self.state.png_small
        } else if w == 2000 && h == 1299 {
            &self.state.png_medium
        } else {
            &self.state.png_large
        }
    }

    fn find_video(&self, p: &str) -> Option<&VideoFixture> {
        if let Some(&idx) = self.state.video_by_path.get(p) {
            return Some(&self.state.video_fixtures[idx]);
        }
        let base = Path::new(p).file_name()?.to_str()?;
        self.state
            .video_by_name
            .get(base)
            .map(|&idx| &self.state.video_fixtures[idx])
    }
}

fn exact_i64(v: &Value) -> Option<i64> {
    match v {
        Value::Number(n) => n.as_i64(),
        _ => None,
    }
}

fn is_exact_int(v: &Value) -> bool {
    match v {
        Value::Number(n) => n.is_i64() || n.is_u64(),
        _ => false,
    }
}

fn is_finite_number(v: &Value) -> bool {
    match v {
        Value::Number(n) => n.as_f64().is_some_and(|f| f.is_finite()),
        _ => false,
    }
}

fn req_str<'a>(args: &'a Map<String, Value>, key: &str) -> Result<&'a str, McpError> {
    match args.get(key) {
        Some(Value::String(s)) => Ok(s.as_str()),
        None => Err(McpError::invalid_params(
            format!(r#"Missing required argument "{}""#, key),
            None,
        )),
        Some(_) => Err(McpError::invalid_params(
            format!(r#"Argument "{}" must be a string"#, key),
            None,
        )),
    }
}

fn opt_str<'a>(args: &'a Map<String, Value>, key: &str, def: &'a str) -> Result<&'a str, McpError> {
    match args.get(key) {
        None => Ok(def),
        Some(Value::String(s)) => Ok(s.as_str()),
        Some(_) => Err(McpError::invalid_params(
            format!(r#"Argument "{}" must be a string"#, key),
            None,
        )),
    }
}

fn opt_enum<'a>(
    args: &'a Map<String, Value>,
    key: &str,
    allowed: &[&str],
    def: &'a str,
) -> Result<&'a str, McpError> {
    let v = opt_str(args, key, def)?;
    if allowed.contains(&v) {
        Ok(v)
    } else {
        Err(McpError::invalid_params(
            format!(r#"Argument "{}" must be one of {:?}"#, key, allowed),
            None,
        ))
    }
}

fn opt_bool(args: &Map<String, Value>, key: &str, def: bool) -> Result<bool, McpError> {
    match args.get(key) {
        None => Ok(def),
        Some(Value::Bool(b)) => Ok(*b),
        Some(_) => Err(McpError::invalid_params(
            format!(r#"Argument "{}" must be a boolean"#, key),
            None,
        )),
    }
}

fn req_i32(args: &Map<String, Value>, key: &str) -> Result<i32, McpError> {
    match args.get(key).and_then(exact_i64) {
        Some(n) => i32::try_from(n).map_err(|_| {
            McpError::invalid_params(
                format!(r#"Argument "{}" is out of integer range"#, key),
                None,
            )
        }),
        None => Err(McpError::invalid_params(
            format!(r#"Argument "{}" must be an integer"#, key),
            None,
        )),
    }
}

fn opt_i32_range(
    args: &Map<String, Value>,
    key: &str,
    min: i64,
    max: i64,
) -> Result<Option<i32>, McpError> {
    let Some(raw) = args.get(key) else {
        return Ok(None);
    };
    let Some(n) = exact_i64(raw) else {
        return Err(McpError::invalid_params(
            format!(r#"Argument "{}" must be an integer"#, key),
            None,
        ));
    };
    if n < min || n > max {
        return Err(McpError::invalid_params(
            format!(r#"Argument "{}" must be between {} and {}"#, key, min, max),
            None,
        ));
    }
    let v = i32::try_from(n).map_err(|_| {
        McpError::invalid_params(
            format!(r#"Argument "{}" is out of integer range"#, key),
            None,
        )
    })?;
    Ok(Some(v))
}

// Manual output validation for structured tools: rmcp 3.15.0 advertises output_schema
// on Tool but does not validate CallToolResult.structured_content at runtime.
fn validate_search_output(v: &Value) -> Result<(), McpError> {
    let Some(obj) = v.as_object() else {
        return Err(McpError::internal_error(
            "search output validation failed: root must be an object",
            None,
        ));
    };
    let Some(items) = obj.get("items").and_then(|x| x.as_array()) else {
        return Err(McpError::internal_error(
            "search output validation failed: items must be an array",
            None,
        ));
    };
    for item in items {
        let Some(io) = item.as_object() else {
            return Err(McpError::internal_error(
                "search output validation failed: item must be an object",
                None,
            ));
        };
        if !io.get("title").is_some_and(|t| t.is_string()) {
            return Err(McpError::internal_error(
                "search output validation failed: item.title must be a string",
                None,
            ));
        }
    }
    if !obj.get("total").is_some_and(is_exact_int) {
        return Err(McpError::internal_error(
            "search output validation failed: total must be an integer",
            None,
        ));
    }
    Ok(())
}

fn validate_clip_info_output(v: &Value) -> Result<(), McpError> {
    let Some(obj) = v.as_object() else {
        return Err(McpError::internal_error(
            "clip_info output validation failed: root must be an object",
            None,
        ));
    };
    for k in ["path", "sidecar_path", "render_output_path"] {
        if !obj.get(k).is_some_and(|x| x.is_string()) {
            return Err(McpError::internal_error(
                format!(
                    "clip_info output validation failed: required string field {}",
                    k
                ),
                None,
            ));
        }
    }
    if !obj.get("bytes").is_some_and(is_exact_int) {
        return Err(McpError::internal_error(
            "clip_info output validation failed: required integer field bytes",
            None,
        ));
    }
    for k in [
        "has_sidecar",
        "raw",
        "fully_renderable",
        "can_draw_cursor",
        "can_zoom_on_click",
        "cursor_already_baked",
    ] {
        if !obj.get(k).is_some_and(|x| x.is_boolean()) {
            return Err(McpError::internal_error(
                format!(
                    "clip_info output validation failed: required boolean field {}",
                    k
                ),
                None,
            ));
        }
    }
    for k in [
        "cursor_render",
        "target",
        "audio",
        "reason",
        "cursor_reason",
        "zoom_reason",
        "sidecar_error",
    ] {
        if let Some(val) = obj.get(k)
            && !val.is_string()
        {
            return Err(McpError::internal_error(
                format!(
                    "clip_info output validation failed: optional string field {}",
                    k
                ),
                None,
            ));
        }
    }
    for k in [
        "baked_zoom_on_click",
        "baked_follow_mouse",
        "baked_window_follow",
        "finished",
    ] {
        if let Some(val) = obj.get(k)
            && !val.is_boolean()
        {
            return Err(McpError::internal_error(
                format!(
                    "clip_info output validation failed: optional boolean field {}",
                    k
                ),
                None,
            ));
        }
    }
    for k in [
        "width",
        "height",
        "scale",
        "fps",
        "frames",
        "pointer_samples",
        "clicks",
        "usable_clicks",
        "sidecar_skipped_lines",
    ] {
        if let Some(val) = obj.get(k)
            && !is_exact_int(val)
        {
            return Err(McpError::internal_error(
                format!(
                    "clip_info output validation failed: optional integer field {}",
                    k
                ),
                None,
            ));
        }
    }
    for k in [
        "duration_seconds",
        "sample_hz",
        "max_sample_gap_seconds",
        "interpolation_limit_seconds",
    ] {
        if let Some(val) = obj.get(k)
            && !is_finite_number(val)
        {
            return Err(McpError::internal_error(
                format!(
                    "clip_info output validation failed: optional number field {}",
                    k
                ),
                None,
            ));
        }
    }
    Ok(())
}

fn tool_err(msg: impl Into<String>) -> CallToolResponse {
    CallToolResponse::from(CallToolResult::error(vec![ContentBlock::text(msg.into())]))
}

impl ServerHandler for BenchServer {
    fn get_info(&self) -> ServerConfig {
        let mut info = Implementation::default();
        info.name = "bench-rust".to_string();
        info.version = "3.15.0".to_string();
        let mut cfg = ServerConfig::default();
        cfg.server_info = info;
        cfg.capabilities = ServerCapabilities::builder().enable_tools().build();
        cfg
    }

    async fn list_tools(
        &self,
        _request: Option<PaginatedRequestParams>,
        _context: RequestContext<RoleServer>,
    ) -> Result<ListToolsResult, McpError> {
        let mut res = ListToolsResult::default();
        res.tools = self.state.tools.clone();
        Ok(res)
    }

    fn get_tool(&self, name: &str) -> Option<Tool> {
        self.state.tools.iter().find(|t| t.name == name).cloned()
    }

    async fn call_tool(
        &self,
        request: CallToolRequestParams,
        _context: RequestContext<RoleServer>,
    ) -> Result<CallToolResponse, McpError> {
        let args = request.arguments.unwrap_or_default();
        match request.name.as_ref() {
            "greet" => {
                let name = req_str(&args, "name")?;
                Ok(CallToolResponse::from(CallToolResult::success(vec![
                    ContentBlock::text(format!("Hello, {}!", name)),
                ])))
            }
            "search" if self.state.mode != "greet" => {
                let query = req_str(&args, "query")?;
                let limit = opt_i32_range(&args, "limit", 1, 200)?.unwrap_or(20) as usize;
                let needle = query.to_lowercase();
                let mut items = Vec::with_capacity(limit.min(self.state.catalog.len()));
                let mut total = 0usize;
                for item in &self.state.catalog {
                    if needle.is_empty() || item.lower_title.contains(&needle) {
                        total += 1;
                        if items.len() < limit {
                            items.push(json!({"title": item.title}));
                        }
                    }
                }
                let structured = json!({"items": items, "total": total});
                validate_search_output(&structured)?;
                let mut r = CallToolResult::success(vec![ContentBlock::text(
                    serde_json::to_string(&structured).unwrap(),
                )]);
                r.structured_content = Some(structured);
                Ok(CallToolResponse::from(r))
            }
            "clip_info" if self.state.mode != "greet" => {
                let p = req_str(&args, "path")?;
                if p.is_empty() {
                    return Ok(tool_err(r#""path" is required: the movie to describe"#));
                }
                let Some(kf) = self.find_video(p) else {
                    return Ok(tool_err(format!("no such file: {}", p)));
                };
                let parsed = if kf.has_sidecar_file {
                    Some(parse_sidecar_text(&kf.sidecar_text))
                } else {
                    None
                };
                let has_log = parsed.as_ref().map(|x| x.valid).unwrap_or(false);
                let load_err = parsed.as_ref().map(|x| x.load_error.as_str()).unwrap_or("");
                let missing_err;
                let err_str = if parsed.is_none() {
                    missing_err = format!("no event sidecar at {}", kf.sidecar_path);
                    &missing_err
                } else {
                    load_err
                };
                let (summary, obj) = build_clip_info_result(
                    &kf.movie_path,
                    &kf.sidecar_path,
                    kf.movie_bytes,
                    has_log,
                    parsed.as_ref(),
                    err_str,
                );
                validate_clip_info_output(&obj)?;
                let mut r = CallToolResult::success(vec![ContentBlock::text(summary)]);
                r.structured_content = Some(obj);
                Ok(CallToolResponse::from(r))
            }
            "clip_info_precomputed" if self.state.mode != "greet" => {
                let p = req_str(&args, "path")?;
                if p.is_empty() {
                    return Ok(tool_err(r#""path" is required: the movie to describe"#));
                }
                let Some(kf) = self.find_video(p) else {
                    return Ok(tool_err(format!("no such file: {}", p)));
                };
                validate_clip_info_output(&kf.precomputed_obj)?;
                let mut r = CallToolResult::success(vec![ContentBlock::text(
                    kf.precomputed_summary.clone(),
                )]);
                r.structured_content = Some(kf.precomputed_obj.clone());
                Ok(CallToolResponse::from(r))
            }
            "clip_info_fs" if self.state.mode != "greet" => {
                let p = req_str(&args, "path")?;
                if p.is_empty() {
                    return Ok(tool_err(r#""path" is required: the movie to describe"#));
                }
                let Some(fixture) = self.find_video(p) else {
                    return Ok(tool_err(format!("no such file: {}", p)));
                };
                let abs_str = fixture.movie_path.clone();
                let Ok(meta) = fs::metadata(&abs_str) else {
                    return Ok(tool_err(format!("no such file: {}", abs_str)));
                };
                let sp = sidecar_path_for(&abs_str);
                let parsed = if let Ok(txt) = fs::read_to_string(&sp) {
                    Some(parse_sidecar_text(&txt))
                } else {
                    None
                };
                let has_log = parsed.as_ref().map(|x| x.valid).unwrap_or(false);
                let missing_err;
                let err_str = if let Some(ref ps) = parsed {
                    ps.load_error.as_str()
                } else {
                    missing_err = format!("no event sidecar at {}", sp);
                    &missing_err
                };
                let (summary, obj) = build_clip_info_result(
                    &abs_str,
                    &sp,
                    meta.len() as i64,
                    has_log,
                    parsed.as_ref(),
                    err_str,
                );
                validate_clip_info_output(&obj)?;
                let mut r = CallToolResult::success(vec![ContentBlock::text(summary)]);
                r.structured_content = Some(obj);
                Ok(CallToolResponse::from(r))
            }
            "screenshot" if self.state.mode != "greet" => {
                let fmt = opt_enum(&args, "format", &["png", "jpeg"], "png")?.to_string();
                let disp = opt_str(&args, "display", "primary")?.to_string();
                let raw_trace = opt_str(&args, "trace_id", "default")?;
                let trace_id = if raw_trace.is_empty() {
                    "default"
                } else {
                    raw_trace
                }
                .to_string();
                let max_w = opt_i32_range(&args, "maxWidth", 1, i32::MAX as i64)?.unwrap_or(0);
                let max_h = opt_i32_range(&args, "maxHeight", 1, i32::MAX as i64)?.unwrap_or(0);

                let (out_w, out_h) =
                    fit_dimensions(SNAPSHOT_NATIVE_W, SNAPSHOT_NATIVE_H, max_w, max_h);
                {
                    let mut traces = self.state.traces.lock().unwrap();
                    let tr = traces.entry(trace_id).or_default();
                    tr.last_w = out_w;
                    tr.last_h = out_h;
                    if disp.is_empty() || disp == "primary" {
                        tr.last_display.clear();
                        tr.shot_fmt = fmt.clone();
                        tr.shot_max_w = max_w;
                        tr.shot_max_h = max_h;
                    } else {
                        tr.last_display = disp;
                    }
                }
                let png = self.select_png(out_w, out_h);
                // Exactly one base64 encoding per returned image
                let b64 = base64::engine::general_purpose::STANDARD.encode(png);
                let note = format_screenshot_note(out_w, out_h, &fmt);
                Ok(CallToolResponse::from(CallToolResult::success(vec![
                    ContentBlock::image(b64, "image/png"),
                    ContentBlock::text(note),
                ])))
            }
            "click" if self.state.mode != "greet" => {
                let px = req_i32(&args, "px")?;
                let py = req_i32(&args, "py")?;
                let _button = opt_enum(&args, "button", &["left", "right", "middle"], "left")?;
                let space = opt_enum(&args, "space", &["image", "native"], "image")?;
                let then_shot = opt_bool(&args, "then_screenshot", true)?;
                let _settle_ms = opt_i32_range(&args, "settle_ms", 0, 5000)?;
                let raw_trace = opt_str(&args, "trace_id", "default")?;
                let trace_id = if raw_trace.is_empty() {
                    "default"
                } else {
                    raw_trace
                }
                .to_string();

                let (last_w, last_h, shot_fmt, out_w, out_h) = {
                    let mut traces = self.state.traces.lock().unwrap();
                    let tr = traces.entry(trace_id).or_default();
                    let (mut lw, mut lh) = (tr.last_w, tr.last_h);
                    if space == "image" && (lw <= 0 || lh <= 0) {
                        let (fw, fh) = fit_dimensions(
                            SNAPSHOT_NATIVE_W,
                            SNAPSHOT_NATIVE_H,
                            tr.shot_max_w,
                            tr.shot_max_h,
                        );
                        lw = fw;
                        lh = fh;
                        tr.last_w = lw;
                        tr.last_h = lh;
                    }
                    let (ow, oh) = fit_dimensions(
                        SNAPSHOT_NATIVE_W,
                        SNAPSHOT_NATIVE_H,
                        tr.shot_max_w,
                        tr.shot_max_h,
                    );
                    if then_shot {
                        tr.last_w = ow;
                        tr.last_h = oh;
                    }
                    (lw, lh, tr.shot_fmt.clone(), ow, oh)
                };

                let (nx, ny) = if space == "image" {
                    (
                        map_image_to_native(px, last_w, SNAPSHOT_NATIVE_W),
                        map_image_to_native(py, last_h, SNAPSHOT_NATIVE_H),
                    )
                } else {
                    (px, py)
                };
                let where_s = if nx == px && ny == py {
                    format!("({}, {})", nx, ny)
                } else {
                    format!("image ({}, {}) -> native ({}, {})", px, py, nx, ny)
                };
                let action_note = format!("clicked at {}", where_s);
                if !then_shot {
                    return Ok(CallToolResponse::from(CallToolResult::success(vec![
                        ContentBlock::text(action_note),
                    ])));
                }
                let png = self.select_png(out_w, out_h);
                let b64 = base64::engine::general_purpose::STANDARD.encode(png);
                let shot_note = format_screenshot_note(out_w, out_h, &shot_fmt);
                Ok(CallToolResponse::from(CallToolResult::success(vec![
                    ContentBlock::text(action_note),
                    ContentBlock::image(b64, "image/png"),
                    ContentBlock::text(shot_note),
                ])))
            }
            other => Err(McpError::invalid_params(
                format!("Unknown tool: {}", other),
                None,
            )),
        }
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    let mut mode = "full".to_string();
    let mut transport = "stdio".to_string();
    let mut port: u16 = 8080;
    let mut fixtures = String::new();

    let argv: Vec<String> = std::env::args().skip(1).collect();
    let mut i = 0;
    while i < argv.len() {
        match argv[i].as_str() {
            "--mode" if i + 1 < argv.len() => {
                mode = argv[i + 1].clone();
                i += 2;
            }
            "--transport" if i + 1 < argv.len() => {
                transport = argv[i + 1].clone();
                i += 2;
            }
            "--port" if i + 1 < argv.len() => {
                port = argv[i + 1].parse()?;
                i += 2;
            }
            "--fixtures" if i + 1 < argv.len() => {
                fixtures = argv[i + 1].clone();
                i += 2;
            }
            _ => i += 1,
        }
    }

    let state = load_state(
        &mode,
        if fixtures.is_empty() {
            None
        } else {
            Some(&fixtures)
        },
    )?;
    let server = BenchServer { state };

    if transport == "http" {
        let ct = CancellationToken::new();
        let mut cfg = StreamableHttpServerConfig::default();
        cfg.legacy_session_mode = false;
        cfg.json_response = true;
        cfg.cancellation_token = ct.child_token();
        let srv_clone = server.clone();
        let service = StreamableHttpService::new(
            move || Ok(srv_clone.clone()),
            LocalSessionManager::default().into(),
            cfg,
        );
        let router = axum::Router::new().route_service("/mcp", service);
        let listener = tokio::net::TcpListener::bind(format!("127.0.0.1:{}", port)).await?;
        axum::serve(listener, router).await?;
        return Ok(());
    }

    let running = server.serve(stdio()).await?;
    running.waiting().await?;
    Ok(())
}
