import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { createMcpHandler, McpServer, preloadSchemas } from '@modelcontextprotocol/server';
import { serveStdio } from '@modelcontextprotocol/server/stdio';
import {
  localhostHostValidation,
  localhostOriginValidation,
  toNodeHandler,
} from '@modelcontextprotocol/node';
import * as z from 'zod/v4';

const SIDECAR_EXTENSION = '.video.jsonl';
const SIDECAR_FORMAT_NAME = 'video-events';
const SIDECAR_FORMAT_VERSION = 1;
const DEFAULT_SIDECAR_SAMPLE_HZ = 30.0;
const INTERPOLATED_GAP_SAMPLES = 15;
const MIN_INTERPOLATED_GAP_SECONDS = 0.5;
const MAX_INTERPOLATED_GAP_SECONDS = 2.0;
const MIN_BELIEVABLE_SAMPLE_HZ = 0.01;
const MAX_SIDECAR_LINE_DEPTH = 64;
const MAX_SIDECAR_LINE_BYTES = 1024 * 1024;
const RENDERED_FILE_SUFFIX = '-rendered';
const SNAPSHOT_NATIVE_W = 3600;
const SNAPSHOT_NATIVE_H = 2338;

function parseArgs(argv) {
  const opts = {
    mode: 'full',
    transport: 'stdio',
    port: 8080,
    fixtures: '',
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--mode' && i + 1 < argv.length) opts.mode = argv[++i];
    else if (a === '--transport' && i + 1 < argv.length) opts.transport = argv[++i];
    else if (a === '--port' && i + 1 < argv.length) opts.port = Number(argv[++i]);
    else if (a === '--fixtures' && i + 1 < argv.length) opts.fixtures = argv[++i];
  }
  return opts;
}

function sidecarPathFor(moviePath) {
  if (!moviePath) return '';
  const ext = path.extname(moviePath);
  return moviePath.slice(0, moviePath.length - ext.length) + SIDECAR_EXTENSION;
}

function defaultMcpRenderPath(inputPath) {
  if (!inputPath) return '';
  const ext = path.extname(inputPath);
  const stem = inputPath.slice(0, inputPath.length - ext.length);
  if (stem.toLowerCase().endsWith('-raw')) {
    return stem.slice(0, stem.length - 4) + ext;
  }
  return stem + RENDERED_FILE_SUFFIX + ext;
}

function sidecarLineWithinLimits(line) {
  if (Buffer.byteLength(line, 'utf8') > MAX_SIDECAR_LINE_BYTES) return false;
  let depth = 0;
  let inStr = false;
  let esc = false;
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (inStr) {
      if (esc) esc = false;
      else if (c === '\\') esc = true;
      else if (c === '"') inStr = false;
    } else {
      if (c === '"') inStr = true;
      else if (c === '{' || c === '[') {
        depth++;
        if (depth > MAX_SIDECAR_LINE_DEPTH) return false;
      } else if (c === '}' || c === ']') {
        if (depth > 0) depth--;
      }
    }
  }
  return true;
}

function parseSidecarText(text) {
  const res = {
    valid: false,
    loadError: '',
    header: {
      version: SIDECAR_FORMAT_VERSION,
      targetKind: 'display',
      pixelWidth: 0,
      pixelHeight: 0,
      scale: 1,
      fps: 30,
      sampleHz: DEFAULT_SIDECAR_SAMPLE_HZ,
      baseX: 0,
      baseY: 0,
      baseWidth: 0,
      baseHeight: 0,
      menuBarInset: 0,
      cursorRender: 'none',
      bakedZoomOnClick: false,
      bakedFollowMouse: false,
      bakedWindowFollow: false,
      audioMode: 'none',
    },
    hasHeader: false,
    hasAnchor: false,
    anchorHost: 0,
    samples: [],
    buttons: [],
    hasTrailer: false,
    trailerFrames: 0,
    trailerDuration: 0,
    skippedLines: 0,
  };
  let carryX = 0, carryY = 0, carryW = 0, carryH = 0;
  let hasCarry = false;
  let tooNew = false;
  let foreignFmt = false;
  let foreignFmtName = '';

  const lines = text.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (!line) continue;
    if (!sidecarLineWithinLimits(line)) {
      res.skippedLines++;
      continue;
    }
    let obj;
    try {
      obj = JSON.parse(line);
    } catch {
      res.skippedLines++;
      continue;
    }
    if (!obj || typeof obj !== 'object' || Array.isArray(obj)) {
      res.skippedLines++;
      continue;
    }
    const kind = typeof obj.k === 'string' ? obj.k : '';
    if (kind === 'header') {
      const fmtName = typeof obj.format === 'string' ? obj.format : '';
      if (fmtName !== SIDECAR_FORMAT_NAME) {
        foreignFmt = true;
        foreignFmtName = fmtName;
        break;
      }
      const ver = typeof obj.version === 'number' ? Math.trunc(obj.version) : 1;
      res.header.version = ver;
      if (ver > SIDECAR_FORMAT_VERSION) {
        tooNew = true;
        break;
      }
      if (typeof obj.target === 'string') res.header.targetKind = obj.target;
      if (typeof obj.pixelWidth === 'number') res.header.pixelWidth = Math.trunc(obj.pixelWidth);
      if (typeof obj.pixelHeight === 'number') res.header.pixelHeight = Math.trunc(obj.pixelHeight);
      if (typeof obj.scale === 'number') res.header.scale = Math.trunc(obj.scale);
      if (typeof obj.fps === 'number') res.header.fps = Math.trunc(obj.fps);
      if (typeof obj.sampleHz === 'number') res.header.sampleHz = obj.sampleHz;
      if (typeof obj.baseX === 'number') res.header.baseX = obj.baseX;
      if (typeof obj.baseY === 'number') res.header.baseY = obj.baseY;
      if (typeof obj.baseWidth === 'number') res.header.baseWidth = obj.baseWidth;
      if (typeof obj.baseHeight === 'number') res.header.baseHeight = obj.baseHeight;
      if (typeof obj.menuBarInset === 'number') res.header.menuBarInset = obj.menuBarInset;
      if (typeof obj.cursor === 'string') res.header.cursorRender = obj.cursor;
      if (typeof obj.bakedZoomOnClick === 'boolean') res.header.bakedZoomOnClick = obj.bakedZoomOnClick;
      if (typeof obj.bakedFollowMouse === 'boolean') res.header.bakedFollowMouse = obj.bakedFollowMouse;
      if (typeof obj.bakedWindowFollow === 'boolean') res.header.bakedWindowFollow = obj.bakedWindowFollow;
      if (typeof obj.audio === 'string') res.header.audioMode = obj.audio;
      res.hasHeader = true;
    } else if (kind === 'anchor') {
      const h = typeof obj.host === 'number' ? obj.host : 0;
      if (!Number.isFinite(h)) res.skippedLines++;
      else {
        res.anchorHost = h;
        res.hasAnchor = true;
      }
    } else if (kind === 'cursor') {
      if (!hasCarry) {
        carryX = res.header.baseX;
        carryY = res.header.baseY;
        carryW = res.header.baseWidth;
        carryH = res.header.baseHeight;
        hasCarry = true;
      }
      const s = {
        t: typeof obj.t === 'number' ? obj.t : 0,
        x: typeof obj.x === 'number' ? obj.x : 0,
        y: typeof obj.y === 'number' ? obj.y : 0,
        sx: typeof obj.sx === 'number' ? obj.sx : carryX,
        sy: typeof obj.sy === 'number' ? obj.sy : carryY,
        sw: typeof obj.sw === 'number' ? obj.sw : carryW,
        sh: typeof obj.sh === 'number' ? obj.sh : carryH,
      };
      if (
        !Number.isFinite(s.t) || !Number.isFinite(s.x) || !Number.isFinite(s.y) ||
        !Number.isFinite(s.sx) || !Number.isFinite(s.sy) || !Number.isFinite(s.sw) || !Number.isFinite(s.sh)
      ) {
        res.skippedLines++;
        continue;
      }
      carryX = s.sx; carryY = s.sy; carryW = s.sw; carryH = s.sh;
      if (res.samples.length > 0 && s.t <= res.samples[res.samples.length - 1].t) {
        res.skippedLines++;
        continue;
      }
      res.samples.push(s);
    } else if (kind === 'button') {
      const b = {
        t: typeof obj.t === 'number' ? obj.t : 0,
        x: typeof obj.x === 'number' ? obj.x : 0,
        y: typeof obj.y === 'number' ? obj.y : 0,
        n: typeof obj.n === 'number' ? Math.trunc(obj.n) : 0,
        d: typeof obj.d === 'boolean' ? obj.d : false,
      };
      if (!Number.isFinite(b.t) || !Number.isFinite(b.x) || !Number.isFinite(b.y)) {
        res.skippedLines++;
        continue;
      }
      res.buttons.push(b);
    } else if (kind === 'trailer') {
      const dur = typeof obj.duration === 'number' ? obj.duration : 0;
      if (!Number.isFinite(dur)) res.skippedLines++;
      else {
        res.trailerFrames = typeof obj.frames === 'number' ? Math.trunc(obj.frames) : 0;
        res.trailerDuration = dur;
        res.hasTrailer = true;
      }
    } else {
      res.skippedLines++;
    }
  }

  if (foreignFmt) {
    res.loadError = foreignFmtName === ''
      ? `Missing event format, expected "${SIDECAR_FORMAT_NAME}"`
      : `Invalid event format "${foreignFmtName}", not "${SIDECAR_FORMAT_NAME}"`;
    return res;
  }
  if (tooNew) {
    res.loadError = `Event schema version ${res.header.version} differs from version ${SIDECAR_FORMAT_VERSION}`;
    return res;
  }
  res.valid = true;
  return res;
}

function maxInterpolatedGap(log) {
  let r = MIN_INTERPOLATED_GAP_SECONDS;
  if (log.header.sampleHz >= MIN_BELIEVABLE_SAMPLE_HZ) {
    r = Math.max(r, INTERPOLATED_GAP_SAMPLES / log.header.sampleHz);
  }
  return Math.min(MAX_INTERPOLATED_GAP_SECONDS, r);
}

function largestSampleGap(log) {
  let best = 0.0;
  for (let i = 1; i < log.samples.length; i++) {
    const g = log.samples[i].t - log.samples[i - 1].t;
    if (g > best) best = g;
  }
  return best;
}

function framingRectAt(log, movieSec) {
  let fx = log.header.baseX;
  let fy = log.header.baseY;
  let fw = log.header.baseWidth;
  let fh = log.header.baseHeight;
  if (!log.hasAnchor || log.samples.length === 0) return { fx, fy, fw, fh, stale: false };
  const target = log.anchorHost + movieSec;
  const lastT = log.samples[log.samples.length - 1].t;
  if (target > lastT + maxInterpolatedGap(log)) return { fx, fy, fw, fh, stale: true };
  if (target <= log.samples[0].t) {
    const s = log.samples[0];
    return { fx: s.sx, fy: s.sy, fw: s.sw, fh: s.sh, stale: false };
  }
  if (target >= lastT) {
    const s = log.samples[log.samples.length - 1];
    return { fx: s.sx, fy: s.sy, fw: s.sw, fh: s.sh, stale: false };
  }
  let lo = 0, hi = log.samples.length - 1;
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    if (log.samples[mid].t <= target) lo = mid;
    else hi = mid;
  }
  const s = log.samples[lo];
  return { fx: s.sx, fy: s.sy, fw: s.sw, fh: s.sh, stale: false };
}

function usableClicksCount(log) {
  if (!log.hasAnchor || log.header.targetKind === 'window' || log.header.baseWidth <= 0 || log.header.baseHeight <= 0) {
    return 0;
  }
  let count = 0;
  for (const ev of log.buttons) {
    if (!ev.d || ev.n !== 0) continue;
    if (ev.y < log.header.menuBarInset) continue;
    const sec = ev.t - log.anchorHost;
    let fr = framingRectAt(log, sec);
    if (fr.stale || fr.fw <= 0 || fr.fh <= 0) {
      fr = { fx: log.header.baseX, fy: log.header.baseY, fw: log.header.baseWidth, fh: log.header.baseHeight, stale: false };
    }
    if (ev.x >= fr.fx && ev.x <= fr.fx + fr.fw && ev.y >= fr.fy && ev.y <= fr.fy + fr.fh) {
      count++;
    }
  }
  return count;
}

function isRawTake(h) {
  return (h.cursorRender === 'none' || h.cursorRender === 'smooth') &&
    !h.bakedZoomOnClick && !h.bakedFollowMouse && !h.bakedWindowFollow;
}

function buildClipInfoResult(moviePath, sidecarPath, movieBytes, hasLog, log, loadErr) {
  let cursorAlreadyBaked = false;
  let canDrawCursor = false;
  let canZoomOnClick = false;
  let fullyRenderable = false;
  let reason = '', cursorReason = '', zoomReason = '';

  if (!hasLog) {
    reason = 'Recording has no event file';
  } else {
    cursorAlreadyBaked = log.header.cursorRender === 'system' || log.header.cursorRender === 'baked';
    const mappable = log.header.targetKind !== 'window' && log.hasAnchor &&
      log.samples.length > 0 && log.header.baseWidth > 0 && log.header.baseHeight > 0;
    if (!mappable) {
      if (log.header.targetKind === 'window') {
        reason = 'Window coordinates unavailable';
      } else if (!log.hasAnchor) {
        reason = 'Missing time anchor';
      } else if (log.samples.length === 0) {
        reason = 'No pointer samples';
      } else {
        reason = "No display rectangle";
      }
    } else {
      canDrawCursor = !cursorAlreadyBaked;
      fullyRenderable = isRawTake(log.header);
      canZoomOnClick = log.buttons.length > 0 && !log.header.bakedZoomOnClick;
      if (!canDrawCursor) cursorReason = "Cursor embedded in video";
      if (log.header.bakedZoomOnClick) zoomReason = 'Click zoom already applied';
      else if (log.buttons.length === 0) zoomReason = 'No clicks recorded';
      if (cursorReason) reason = cursorReason;
      else if (log.header.bakedZoomOnClick) reason = zoomReason;
      else if (!fullyRenderable) reason = "Fixed framing";
      else reason = zoomReason;
    }
  }

  const obj = {
    path: moviePath,
    bytes: movieBytes,
    sidecar_path: sidecarPath,
    has_sidecar: hasLog,
    raw: hasLog && isRawTake(log.header),
    fully_renderable: fullyRenderable,
    can_draw_cursor: canDrawCursor,
    can_zoom_on_click: canZoomOnClick,
    cursor_already_baked: cursorAlreadyBaked,
    render_output_path: defaultMcpRenderPath(moviePath),
  };
  if (reason) obj.reason = reason;
  if (cursorReason) obj.cursor_reason = cursorReason;
  if (zoomReason) obj.zoom_reason = zoomReason;
  if (!hasLog && loadErr) obj.sidecar_error = loadErr;

  if (!hasLog) {
    let summary = `${moviePath}: Event file unavailable`;
    if (loadErr) summary += ` (${loadErr})`;
    return { summary, obj };
  }

  const usable = usableClicksCount(log);
  const gap = largestSampleGap(log);
  const limit = maxInterpolatedGap(log);

  obj.cursor_render = log.header.cursorRender;
  obj.target = log.header.targetKind;
  obj.baked_zoom_on_click = log.header.bakedZoomOnClick;
  obj.baked_follow_mouse = log.header.bakedFollowMouse;
  obj.baked_window_follow = log.header.bakedWindowFollow;
  obj.width = log.header.pixelWidth;
  obj.height = log.header.pixelHeight;
  obj.scale = log.header.scale;
  obj.fps = log.header.fps;
  obj.audio = log.header.audioMode;
  obj.sample_hz = log.header.sampleHz;
  obj.pointer_samples = log.samples.length;
  obj.clicks = log.buttons.length;
  obj.usable_clicks = usable;
  obj.max_sample_gap_seconds = gap;
  obj.interpolation_limit_seconds = limit;
  obj.finished = log.hasTrailer;
  obj.sidecar_skipped_lines = log.skippedLines;
  if (log.hasTrailer) {
    obj.duration_seconds = log.trailerDuration;
    obj.frames = log.trailerFrames;
  }

  let effects = '';
  if (canDrawCursor) effects = 'cursor';
  if (canZoomOnClick) effects = effects ? `${effects} and zoom` : 'zoom';
  effects = effects ? `${effects} available for replay` : 'nothing';
  let summary = `${moviePath}: ${log.header.pixelWidth}x${log.header.pixelHeight}, ${log.samples.length} pointer samples, ${log.buttons.length} clicks, cursor ${log.header.cursorRender} in this video. ${effects}`;
  if (reason) summary += ` (${reason})`;
  if (canDrawCursor && gap > limit) {
    summary += `. Sample gap ${gap.toFixed(1)}s exceeds ${limit.toFixed(1)}s`;
  }
  if (log.skippedLines === 1) {
    summary += ". 1 invalid event line skipped";
  } else if (log.skippedLines > 1) {
    summary += `. ${log.skippedLines} invalid event lines skipped`;
  }
  return { summary, obj };
}

function fitDimensions(srcW, srcH, maxW, maxH) {
  if (srcW <= 0 || srcH <= 0) return [srcW, srcH];
  let scale = 1.0;
  if (maxW > 0) scale = maxW / srcW;
  let scaleH = 1.0;
  if (maxH > 0) scaleH = maxH / srcH;
  if (scaleH < scale) scale = scaleH;
  if (scale >= 1.0) return [srcW, srcH];
  return [Math.max(1, Math.round(srcW * scale)), Math.max(1, Math.round(srcH * scale))];
}

function mapImageToNative(img, imgSize, nativeSize) {
  if (imgSize <= 0 || nativeSize <= 0) return img;
  if (img <= 0) return 0;
  if (img >= imgSize) return nativeSize - 1;
  const r = Math.floor((2 * img * nativeSize + imgSize) / (2 * imgSize));
  return Math.min(r, nativeSize - 1);
}

function formatScreenshotNote(w, h, format) {
  let note = `screenshot ${w}x${h} ${format}`;
  if (w !== SNAPSHOT_NATIVE_W || h !== SNAPSHOT_NATIVE_H) {
    const fx = (SNAPSHOT_NATIVE_W / w).toFixed(4);
    const fy = (SNAPSHOT_NATIVE_H / h).toFixed(4);
    note += `. Source size ${SNAPSHOT_NATIVE_W}x${SNAPSHOT_NATIVE_H} (factors ${fx}x/${fy}y). Use the displayed image coordinates to select a point.`;
  } else {
    note += ' (native resolution with a one-to-one coordinate mapping)';
  }
  return note;
}

function loadFixtures(dir) {
  const absDir = path.resolve(dir);
  const catalogRaw = JSON.parse(fs.readFileSync(path.join(absDir, 'catalog.json'), 'utf8'));
  const catalog = catalogRaw.map((item) => ({
    id: item.id,
    title: item.title,
    lowerTitle: item.title.toLowerCase(),
  }));

  const videoByName = new Map();
  const videoByPath = new Map();
  const cases = ['sparse', 'outside_frame', 'dense', 'missing_sidecar', 'incomplete', 'fixed_cursor', 'no_clicks'];
  for (const name of cases) {
    const mp = path.join(absDir, 'video', `${name}.mp4`);
    const sp = sidecarPathFor(mp);
    const movieBytes = fs.statSync(mp).size;
    const hasSidecarFile = fs.existsSync(sp);
    const sidecarText = hasSidecarFile ? fs.readFileSync(sp, 'utf8') : '';
    let parsed = null;
    let hasLog = false;
    let loadErr = '';
    if (hasSidecarFile) {
      parsed = parseSidecarText(sidecarText);
      hasLog = parsed.valid;
      loadErr = parsed.loadError;
    } else {
      loadErr = `no event sidecar at ${sp}`;
    }
    const pre = buildClipInfoResult(mp, sp, movieBytes, hasLog, parsed, loadErr);
    const entry = {
      name,
      moviePath: mp,
      sidecarPath: sp,
      movieBytes,
      hasSidecarFile,
      sidecarText,
      precomputedSummary: pre.summary,
      precomputedObj: pre.obj,
    };
    videoByName.set(`${name}.mp4`, entry);
    videoByPath.set(mp, entry);
  }

  return {
    catalog,
    videoByName,
    videoByPath,
    pngSmall: fs.readFileSync(path.join(absDir, 'snapshot', 'snapshot_small_1200x779.png')),
    pngMedium: fs.readFileSync(path.join(absDir, 'snapshot', 'snapshot_medium_2000x1299.png')),
    pngLarge: fs.readFileSync(path.join(absDir, 'snapshot', 'snapshot_large_3600x2338.png')),
    traces: new Map(),
  };
}

const clipInfoOutSchema = z.object({
  path: z.string(),
  bytes: z.number().int(),
  sidecar_path: z.string(),
  has_sidecar: z.boolean(),
  raw: z.boolean(),
  fully_renderable: z.boolean(),
  can_draw_cursor: z.boolean(),
  can_zoom_on_click: z.boolean(),
  cursor_already_baked: z.boolean(),
  render_output_path: z.string(),
  cursor_render: z.string().optional(),
  target: z.string().optional(),
  baked_zoom_on_click: z.boolean().optional(),
  baked_follow_mouse: z.boolean().optional(),
  baked_window_follow: z.boolean().optional(),
  width: z.number().int().optional(),
  height: z.number().int().optional(),
  scale: z.number().int().optional(),
  fps: z.number().int().optional(),
  audio: z.string().optional(),
  duration_seconds: z.number().optional(),
  frames: z.number().int().optional(),
  pointer_samples: z.number().int().optional(),
  clicks: z.number().int().optional(),
  usable_clicks: z.number().int().optional(),
  sample_hz: z.number().optional(),
  max_sample_gap_seconds: z.number().optional(),
  interpolation_limit_seconds: z.number().optional(),
  finished: z.boolean().optional(),
  reason: z.string().optional(),
  cursor_reason: z.string().optional(),
  zoom_reason: z.string().optional(),
  sidecar_error: z.string().optional(),
  sidecar_skipped_lines: z.number().int().optional(),
});

const greetInputSchema = z.object({
  name: z.string().describe('Name to greet'),
});

const searchInputSchema = z.object({
  query: z.string().describe('Search terms'),
  limit: z.number().int().min(1).max(200).default(20).describe('Maximum results'),
});

const searchOutSchema = z.object({
  items: z.array(z.object({ title: z.string() })),
  total: z.number().int(),
});

const clipInfoInputSchema = z.object({
  path: z.string().describe('Path to the movie take'),
});

const screenshotInputSchema = z.object({
  format: z.enum(['png', 'jpeg']).default('png').describe('Image encoding; default png.'),
  maxWidth: z.number().int().min(1).optional().describe('Optional width bound in pixels, at least 1.'),
  maxHeight: z.number().int().min(1).optional().describe('Optional height bound in pixels, at least 1.'),
  display: z.string().default('primary').describe('primary (default) or all.'),
  trace_id: z.string().default('default').describe('Benchmark trace isolation key.'),
});

const clickInputSchema = z.object({
  px: z.number().int().describe('X in the chosen space.'),
  py: z.number().int().describe('Y in the chosen space.'),
  button: z.enum(['left', 'right', 'middle']).default('left').describe('Mouse button; default left.'),
  space: z.enum(['image', 'native']).default('image').describe('Pixel space of px/py.'),
  then_screenshot: z.boolean().default(true).describe('Return a fresh screenshot after the action; default true.'),
  settle_ms: z.number().int().min(0).max(5000).optional().describe('Optional settle wait in ms (0..5000).'),
  trace_id: z.string().default('default').describe('Benchmark trace isolation key.'),
});

const READ_ONLY_ANNOTATIONS = { readOnlyHint: true };

function createServerFactory(state, mode) {
  const selectPng = (w, h) => {
    if (w === 1200 && h === 779) return state.pngSmall;
    if (w === 2000 && h === 1299) return state.pngMedium;
    return state.pngLarge;
  };
  const getOrCreateTrace = (id) => {
    let t = state.traces.get(id);
    if (!t) {
      t = { lastImageW: 0, lastImageH: 0, lastImageDisplay: '', shotFormat: 'png', shotMaxW: 0, shotMaxH: 0 };
      state.traces.set(id, t);
    }
    return t;
  };
  const findVideo = (p) => state.videoByPath.get(p) ?? state.videoByName.get(path.basename(p));

  const greetHandler = async ({ name }) => ({
    content: [{ type: 'text', text: `Hello, ${name}!` }],
  });

  const searchHandler = async ({ query, limit }) => {
    const needle = query.toLowerCase();
    const items = [];
    let total = 0;
    for (let i = 0; i < state.catalog.length; i++) {
      const item = state.catalog[i];
      if (!needle || item.lowerTitle.includes(needle)) {
        total++;
        if (items.length < limit) items.push({ title: item.title });
      }
    }
    const structured = { items, total };
    return {
      content: [{ type: 'text', text: JSON.stringify(structured) }],
      structuredContent: structured,
    };
  };

  const clipInfoHandler = async ({ path: p }) => {
    if (!p) return { isError: true, content: [{ type: 'text', text: '"path" is required: the movie to describe' }] };
    const kf = findVideo(p);
    if (!kf) return { isError: true, content: [{ type: 'text', text: `no such file: ${p}` }] };
    let parsed = null;
    let hasLog = false;
    let loadErr = '';
    if (kf.hasSidecarFile) {
      parsed = parseSidecarText(kf.sidecarText);
      hasLog = parsed.valid;
      loadErr = parsed.loadError;
    } else {
      loadErr = `no event sidecar at ${kf.sidecarPath}`;
    }
    const { summary, obj } = buildClipInfoResult(kf.moviePath, kf.sidecarPath, kf.movieBytes, hasLog, parsed, loadErr);
    return {
      content: [{ type: 'text', text: summary }],
      structuredContent: obj,
    };
  };

  const clipInfoPrecomputedHandler = async ({ path: p }) => {
    if (!p) return { isError: true, content: [{ type: 'text', text: '"path" is required: the movie to describe' }] };
    const kf = findVideo(p);
    if (!kf) return { isError: true, content: [{ type: 'text', text: `no such file: ${p}` }] };
    return {
      content: [{ type: 'text', text: kf.precomputedSummary }],
      structuredContent: kf.precomputedObj,
    };
  };

  const clipInfoFsHandler = async ({ path: p }) => {
    if (!p) return { isError: true, content: [{ type: 'text', text: '"path" is required: the movie to describe' }] };
    const fixture = findVideo(p);
    if (!fixture) return { isError: true, content: [{ type: 'text', text: `no such file: ${p}` }] };
    const absP = fixture.moviePath;
    if (!fs.existsSync(absP)) return { isError: true, content: [{ type: 'text', text: `no such file: ${absP}` }] };
    const movieBytes = fs.statSync(absP).size;
    const sp = sidecarPathFor(absP);
    let parsed = null;
    let hasLog = false;
    let loadErr = '';
    if (fs.existsSync(sp)) {
      parsed = parseSidecarText(fs.readFileSync(sp, 'utf8'));
      hasLog = parsed.valid;
      loadErr = parsed.loadError;
    } else {
      loadErr = `no event sidecar at ${sp}`;
    }
    const { summary, obj } = buildClipInfoResult(absP, sp, movieBytes, hasLog, parsed, loadErr);
    return {
      content: [{ type: 'text', text: summary }],
      structuredContent: obj,
    };
  };

  const screenshotHandler = async ({ format = 'png', maxWidth = 0, maxHeight = 0, display = 'primary', trace_id = 'default' }) => {
    const [outW, outH] = fitDimensions(SNAPSHOT_NATIVE_W, SNAPSHOT_NATIVE_H, maxWidth, maxHeight);
    const tr = getOrCreateTrace(trace_id || 'default');
    tr.lastImageW = outW;
    tr.lastImageH = outH;
    if (!display || display === 'primary') {
      tr.lastImageDisplay = '';
      tr.shotFormat = format;
      tr.shotMaxW = maxWidth;
      tr.shotMaxH = maxHeight;
    } else {
      tr.lastImageDisplay = display;
    }
    const pngBuf = selectPng(outW, outH);
    const note = formatScreenshotNote(outW, outH, format);
    // Exactly one base64 encoding per returned image
    return {
      content: [
        { type: 'image', data: pngBuf.toString('base64'), mimeType: 'image/png' },
        { type: 'text', text: note },
      ],
    };
  };

  const clickHandler = async ({ px, py, space = 'image', then_screenshot = true, trace_id = 'default' }) => {
    const tr = getOrCreateTrace(trace_id || 'default');
    let lastW = tr.lastImageW;
    let lastH = tr.lastImageH;
    if (space === 'image' && (lastW <= 0 || lastH <= 0)) {
      [lastW, lastH] = fitDimensions(SNAPSHOT_NATIVE_W, SNAPSHOT_NATIVE_H, tr.shotMaxW, tr.shotMaxH);
      tr.lastImageW = lastW;
      tr.lastImageH = lastH;
    }
    const [outW, outH] = fitDimensions(SNAPSHOT_NATIVE_W, SNAPSHOT_NATIVE_H, tr.shotMaxW, tr.shotMaxH);
    if (then_screenshot) {
      tr.lastImageW = outW;
      tr.lastImageH = outH;
    }
    let nx = px, ny = py;
    if (space === 'image') {
      nx = mapImageToNative(px, lastW, SNAPSHOT_NATIVE_W);
      ny = mapImageToNative(py, lastH, SNAPSHOT_NATIVE_H);
    }
    const where = nx === px && ny === py ? `(${nx}, ${ny})` : `image (${px}, ${py}) -> native (${nx}, ${ny})`;
    const actionNote = `clicked at ${where}`;
    if (!then_screenshot) {
      return { content: [{ type: 'text', text: actionNote }] };
    }
    const pngBuf = selectPng(outW, outH);
    const shotNote = formatScreenshotNote(outW, outH, tr.shotFormat);
    return {
      content: [
        { type: 'text', text: actionNote },
        { type: 'image', data: pngBuf.toString('base64'), mimeType: 'image/png' },
        { type: 'text', text: shotNote },
      ],
    };
  };

  return () => {
    const server = new McpServer({ name: 'bench-typescript', version: '2.5.0' });

    server.registerTool(
      'greet',
      {
        description: 'Greet a person by name',
        inputSchema: greetInputSchema,
        annotations: READ_ONLY_ANNOTATIONS,
      },
      greetHandler
    );

    if (mode === 'greet') return server;

    server.registerTool(
      'search',
      {
        description: 'Search the catalog',
        inputSchema: searchInputSchema,
        outputSchema: searchOutSchema,
        annotations: READ_ONLY_ANNOTATIONS,
      },
      searchHandler
    );

    server.registerTool(
      'clip_info',
      {
        description: 'Inspect a recorded take from preloaded sidecar bytes',
        inputSchema: clipInfoInputSchema,
        outputSchema: clipInfoOutSchema,
        annotations: READ_ONLY_ANNOTATIONS,
      },
      clipInfoHandler
    );

    server.registerTool(
      'clip_info_precomputed',
      {
        description: 'Return precomputed clip_info answer',
        inputSchema: clipInfoInputSchema,
        outputSchema: clipInfoOutSchema,
        annotations: READ_ONLY_ANNOTATIONS,
      },
      clipInfoPrecomputedHandler
    );

    server.registerTool(
      'clip_info_fs',
      {
        description: 'Inspect a recorded take from disk',
        inputSchema: clipInfoInputSchema,
        outputSchema: clipInfoOutSchema,
        annotations: READ_ONLY_ANNOTATIONS,
      },
      clipInfoFsHandler
    );

    server.registerTool(
      'screenshot',
      {
        description: 'Capture a still screenshot of the simulated display',
        inputSchema: screenshotInputSchema,
        annotations: READ_ONLY_ANNOTATIONS,
      },
      screenshotHandler
    );

    server.registerTool(
      'click',
      {
        description: 'Click at a point in image or native coordinates on the simulated display',
        inputSchema: clickInputSchema,
      },
      clickHandler
    );

    return server;
  };
}

// Reuses idle McpServer instances across stateless HTTP exchanges on createMcpHandler.
// PerRequestHTTPServerTransport closes after sending the terminal response, clearing
// server.transport before invoking server.onclose (tested in SDK createMcpHandler.test.ts).
// Under concurrency c, at most c instances are constructed and then reused with cached
// tool registrations and JSON-Schema conversions.
function createPooledServerFactory(createServer, maxIdle = 128) {
  const idle = [];
  const inPool = new WeakSet();
  return () => {
    while (idle.length > 0) {
      const candidate = idle.pop();
      inPool.delete(candidate);
      if (candidate.server.transport === undefined) {
        return candidate;
      }
    }
    const server = createServer();
    server.server.onclose = () => {
      if (!inPool.has(server) && server.server.transport === undefined && idle.length < maxIdle) {
        inPool.add(server);
        idle.push(server);
      }
    };
    return server;
  };
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const state = opts.mode !== 'greet' && opts.fixtures ? loadFixtures(opts.fixtures) : { traces: new Map() };
  const factory = createServerFactory(state, opts.mode);

  if (opts.transport === 'http') {
    preloadSchemas();
    const pooledFactory = createPooledServerFactory(factory);
    const handler = createMcpHandler(pooledFactory, { legacy: 'reject' });
    const nodeHandler = toNodeHandler(handler);
    const validateHost = localhostHostValidation();
    const validateOrigin = localhostOriginValidation();
    const srv = http.createServer((req, res) => {
      if (req.url !== '/mcp') {
        res.statusCode = 404;
        res.end();
        return;
      }
      if (!validateHost(req, res) || !validateOrigin(req, res)) return;
      void nodeHandler(req, res);
    });
    srv.listen(opts.port, '127.0.0.1');
    return;
  }

  await serveStdio(factory, { legacy: 'reject' });
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
