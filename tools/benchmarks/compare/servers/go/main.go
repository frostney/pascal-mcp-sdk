package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"github.com/google/jsonschema-go/jsonschema"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const (
	sidecarExtension          = ".video.jsonl"
	sidecarFormatName         = "video-events"
	sidecarFormatVersion      = 1
	defaultSidecarSampleHz    = 30.0
	interpolatedGapSamples    = 15
	minInterpolatedGapSeconds = 0.5
	maxInterpolatedGapSeconds = 2.0
	minBelievableSampleHz     = 0.01
	maxSidecarLineDepth       = 64
	maxSidecarLineBytes       = 1024 * 1024
	renderedFileSuffix        = "-rendered"

	snapshotNativeW = 3600
	snapshotNativeH = 2338
)

type catalogItem struct {
	ID         int    `json:"id"`
	Title      string `json:"title"`
	lowerTitle string
}

type sidecarSample struct {
	Time, X, Y             float64
	SrcX, SrcY, SrcW, SrcH float64
}

type sidecarButton struct {
	Time, X, Y float64
	Button     int
	Down       bool
}

type sidecarHeader struct {
	Version           int
	TargetKind        string
	PixelWidth        int
	PixelHeight       int
	Scale             int
	Fps               int
	SampleHz          float64
	BaseX             float64
	BaseY             float64
	BaseWidth         float64
	BaseHeight        float64
	MenuBarInset      float64
	CursorRender      string
	BakedZoomOnClick  bool
	BakedFollowMouse  bool
	BakedWindowFollow bool
	AudioMode         string
}

type parsedSidecar struct {
	Valid           bool
	LoadError       string
	Header          sidecarHeader
	HasHeader       bool
	HasAnchor       bool
	AnchorHost      float64
	Samples         []sidecarSample
	Buttons         []sidecarButton
	HasTrailer      bool
	TrailerFrames   int64
	TrailerDuration float64
	SkippedLines    int
}

type videoFixture struct {
	Name               string
	MoviePath          string
	SidecarPath        string
	MovieBytes         int64
	HasSidecarFile     bool
	SidecarText        string
	PrecomputedSummary string
	PrecomputedObj     map[string]any
}

type snapshotTrace struct {
	LastImageW       int
	LastImageH       int
	LastImageDisplay string
	ShotFormat       string
	ShotMaxW         int
	ShotMaxH         int
}

type appState struct {
	catalog   []catalogItem
	videoByNm map[string]*videoFixture
	videoByPt map[string]*videoFixture
	pngSmall  []byte
	pngMedium []byte
	pngLarge  []byte
	traceMu   sync.Mutex
	traces    map[string]*snapshotTrace
}

func sidecarPathFor(moviePath string) string {
	if moviePath == "" {
		return ""
	}
	ext := filepath.Ext(moviePath)
	return strings.TrimSuffix(moviePath, ext) + sidecarExtension
}

func defaultMcpRenderPath(inputPath string) string {
	if inputPath == "" {
		return ""
	}
	ext := filepath.Ext(inputPath)
	stem := strings.TrimSuffix(inputPath, ext)
	if strings.HasSuffix(strings.ToLower(stem), "-raw") {
		return stem[:len(stem)-4] + ext
	}
	return stem + renderedFileSuffix + ext
}

func sidecarLineWithinLimits(line string) bool {
	if len(line) > maxSidecarLineBytes {
		return false
	}
	depth := 0
	inStr := false
	esc := false
	for i := 0; i < len(line); i++ {
		c := line[i]
		if inStr {
			if esc {
				esc = false
			} else if c == '\\' {
				esc = true
			} else if c == '"' {
				inStr = false
			}
		} else {
			switch c {
			case '"':
				inStr = true
			case '{', '[':
				depth++
				if depth > maxSidecarLineDepth {
					return false
				}
			case '}', ']':
				if depth > 0 {
					depth--
				}
			}
		}
	}
	return true
}

func isFinite(v float64) bool {
	return !math.IsNaN(v) && !math.IsInf(v, 0)
}

func getStr(m map[string]any, key, def string) string {
	if v, ok := m[key].(string); ok {
		return v
	}
	return def
}

func getFloat(m map[string]any, key string, def float64) float64 {
	if v, ok := m[key].(float64); ok {
		return v
	}
	return def
}

func getInt(m map[string]any, key string, def int) int {
	if v, ok := m[key].(float64); ok {
		return int(v)
	}
	return def
}

func getInt64(m map[string]any, key string, def int64) int64 {
	if v, ok := m[key].(float64); ok {
		return int64(v)
	}
	return def
}

func getBool(m map[string]any, key string, def bool) bool {
	if v, ok := m[key].(bool); ok {
		return v
	}
	return def
}

func parseSidecarText(text string) parsedSidecar {
	res := parsedSidecar{
		Header: sidecarHeader{
			Version:      sidecarFormatVersion,
			SampleHz:     defaultSidecarSampleHz,
			TargetKind:   "display",
			CursorRender: "none",
			AudioMode:    "none",
		},
	}
	var carryX, carryY, carryW, carryH float64
	hasCarry := false
	tooNew := false
	foreignFmt := false
	foreignFmtName := ""

	for _, rawLine := range strings.Split(text, "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" {
			continue
		}
		if !sidecarLineWithinLimits(line) {
			res.SkippedLines++
			continue
		}
		var obj map[string]any
		if err := json.Unmarshal([]byte(line), &obj); err != nil || obj == nil {
			res.SkippedLines++
			continue
		}
		kind := getStr(obj, "k", "")
		switch kind {
		case "header":
			fmtName := getStr(obj, "format", "")
			if fmtName != sidecarFormatName {
				foreignFmt = true
				foreignFmtName = fmtName
				break
			}
			res.Header.Version = getInt(obj, "version", 1)
			if res.Header.Version > sidecarFormatVersion {
				tooNew = true
				break
			}
			res.Header.TargetKind = getStr(obj, "target", "display")
			res.Header.PixelWidth = getInt(obj, "pixelWidth", 0)
			res.Header.PixelHeight = getInt(obj, "pixelHeight", 0)
			res.Header.Scale = getInt(obj, "scale", 1)
			res.Header.Fps = getInt(obj, "fps", 30)
			res.Header.SampleHz = getFloat(obj, "sampleHz", defaultSidecarSampleHz)
			res.Header.BaseX = getFloat(obj, "baseX", 0)
			res.Header.BaseY = getFloat(obj, "baseY", 0)
			res.Header.BaseWidth = getFloat(obj, "baseWidth", 0)
			res.Header.BaseHeight = getFloat(obj, "baseHeight", 0)
			res.Header.MenuBarInset = getFloat(obj, "menuBarInset", 0)
			res.Header.CursorRender = getStr(obj, "cursor", "none")
			res.Header.BakedZoomOnClick = getBool(obj, "bakedZoomOnClick", false)
			res.Header.BakedFollowMouse = getBool(obj, "bakedFollowMouse", false)
			res.Header.BakedWindowFollow = getBool(obj, "bakedWindowFollow", false)
			res.Header.AudioMode = getStr(obj, "audio", "none")
			res.HasHeader = true
		case "anchor":
			h := getFloat(obj, "host", 0)
			if !isFinite(h) {
				res.SkippedLines++
			} else {
				res.AnchorHost = h
				res.HasAnchor = true
			}
		case "cursor":
			if !hasCarry {
				carryX = res.Header.BaseX
				carryY = res.Header.BaseY
				carryW = res.Header.BaseWidth
				carryH = res.Header.BaseHeight
				hasCarry = true
			}
			s := sidecarSample{
				Time: getFloat(obj, "t", 0),
				X:    getFloat(obj, "x", 0),
				Y:    getFloat(obj, "y", 0),
				SrcX: getFloat(obj, "sx", carryX),
				SrcY: getFloat(obj, "sy", carryY),
				SrcW: getFloat(obj, "sw", carryW),
				SrcH: getFloat(obj, "sh", carryH),
			}
			if !isFinite(s.Time) || !isFinite(s.X) || !isFinite(s.Y) ||
				!isFinite(s.SrcX) || !isFinite(s.SrcY) || !isFinite(s.SrcW) || !isFinite(s.SrcH) {
				res.SkippedLines++
				continue
			}
			carryX, carryY, carryW, carryH = s.SrcX, s.SrcY, s.SrcW, s.SrcH
			if len(res.Samples) > 0 && s.Time <= res.Samples[len(res.Samples)-1].Time {
				res.SkippedLines++
				continue
			}
			res.Samples = append(res.Samples, s)
		case "button":
			b := sidecarButton{
				Time:   getFloat(obj, "t", 0),
				X:      getFloat(obj, "x", 0),
				Y:      getFloat(obj, "y", 0),
				Button: getInt(obj, "n", 0),
				Down:   getBool(obj, "d", false),
			}
			if !isFinite(b.Time) || !isFinite(b.X) || !isFinite(b.Y) {
				res.SkippedLines++
				continue
			}
			res.Buttons = append(res.Buttons, b)
		case "trailer":
			dur := getFloat(obj, "duration", 0)
			if !isFinite(dur) {
				res.SkippedLines++
			} else {
				res.TrailerFrames = getInt64(obj, "frames", 0)
				res.TrailerDuration = dur
				res.HasTrailer = true
			}
		default:
			res.SkippedLines++
		}
		if foreignFmt || tooNew {
			break
		}
	}

	if foreignFmt {
		if foreignFmtName == "" {
			res.LoadError = fmt.Sprintf(`Missing event format, expected "%s"`, sidecarFormatName)
		} else {
			res.LoadError = fmt.Sprintf(`Invalid event format "%s", not "%s"`, foreignFmtName, sidecarFormatName)
		}
		return res
	}
	if tooNew {
		res.LoadError = fmt.Sprintf("Event schema version %d differs from version %d", res.Header.Version, sidecarFormatVersion)
		return res
	}
	res.Valid = true
	return res
}

func maxInterpolatedGap(l *parsedSidecar) float64 {
	r := minInterpolatedGapSeconds
	if l.Header.SampleHz >= minBelievableSampleHz {
		r = math.Max(r, float64(interpolatedGapSamples)/l.Header.SampleHz)
	}
	return math.Min(maxInterpolatedGapSeconds, r)
}

func largestSampleGap(l *parsedSidecar) float64 {
	best := 0.0
	for i := 1; i < len(l.Samples); i++ {
		if g := l.Samples[i].Time - l.Samples[i-1].Time; g > best {
			best = g
		}
	}
	return best
}

func framingRectAt(l *parsedSidecar, movieSec float64) (fx, fy, fw, fh float64, stale bool) {
	fx, fy, fw, fh = l.Header.BaseX, l.Header.BaseY, l.Header.BaseWidth, l.Header.BaseHeight
	if !l.HasAnchor || len(l.Samples) == 0 {
		return
	}
	target := l.AnchorHost + movieSec
	lastT := l.Samples[len(l.Samples)-1].Time
	if target > lastT+maxInterpolatedGap(l) {
		stale = true
		return
	}
	if target <= l.Samples[0].Time {
		s := l.Samples[0]
		return s.SrcX, s.SrcY, s.SrcW, s.SrcH, false
	}
	if target >= lastT {
		s := l.Samples[len(l.Samples)-1]
		return s.SrcX, s.SrcY, s.SrcW, s.SrcH, false
	}
	lo, hi := 0, len(l.Samples)-1
	for hi-lo > 1 {
		mid := (lo + hi) / 2
		if l.Samples[mid].Time <= target {
			lo = mid
		} else {
			hi = mid
		}
	}
	s := l.Samples[lo]
	return s.SrcX, s.SrcY, s.SrcW, s.SrcH, false
}

func usableClicksCount(l *parsedSidecar) int {
	if !l.HasAnchor || l.Header.TargetKind == "window" || l.Header.BaseWidth <= 0 || l.Header.BaseHeight <= 0 {
		return 0
	}
	count := 0
	for _, ev := range l.Buttons {
		if !ev.Down || ev.Button != 0 {
			continue
		}
		if ev.Y < l.Header.MenuBarInset {
			continue
		}
		sec := ev.Time - l.AnchorHost
		fx, fy, fw, fh, stale := framingRectAt(l, sec)
		if stale || fw <= 0 || fh <= 0 {
			fx, fy, fw, fh = l.Header.BaseX, l.Header.BaseY, l.Header.BaseWidth, l.Header.BaseHeight
		}
		if ev.X >= fx && ev.X <= fx+fw && ev.Y >= fy && ev.Y <= fy+fh {
			count++
		}
	}
	return count
}

func isRawTake(h sidecarHeader) bool {
	return (h.CursorRender == "none" || h.CursorRender == "smooth") &&
		!h.BakedZoomOnClick && !h.BakedFollowMouse && !h.BakedWindowFollow
}

func buildClipInfoResult(moviePath, sidecarPath string, movieBytes int64, hasLog bool, l *parsedSidecar, loadErr string) (string, map[string]any) {
	cursorAlreadyBaked := false
	canDrawCursor := false
	canZoomOnClick := false
	fullyRenderable := false
	reason, cursorReason, zoomReason := "", "", ""

	if !hasLog {
		reason = "Recording has no event file"
	} else {
		cursorAlreadyBaked = l.Header.CursorRender == "system" || l.Header.CursorRender == "baked"
		mappable := l.Header.TargetKind != "window" && l.HasAnchor &&
			len(l.Samples) > 0 && l.Header.BaseWidth > 0 && l.Header.BaseHeight > 0
		if !mappable {
			if l.Header.TargetKind == "window" {
				reason = "Window coordinates unavailable"
			} else if !l.HasAnchor {
				reason = "Missing time anchor"
			} else if len(l.Samples) == 0 {
				reason = "No pointer samples"
			} else {
				reason = "No display rectangle"
			}
		} else {
			canDrawCursor = !cursorAlreadyBaked
			fullyRenderable = isRawTake(l.Header)
			canZoomOnClick = len(l.Buttons) > 0 && !l.Header.BakedZoomOnClick
			if !canDrawCursor {
				cursorReason = "Cursor embedded in video"
			}
			if l.Header.BakedZoomOnClick {
				zoomReason = "Click zoom already applied"
			} else if len(l.Buttons) == 0 {
				zoomReason = "No clicks recorded"
			}
			if cursorReason != "" {
				reason = cursorReason
			} else if l.Header.BakedZoomOnClick {
				reason = zoomReason
			} else if !fullyRenderable {
				reason = "Fixed framing"
			} else {
				reason = zoomReason
			}
		}
	}

	obj := map[string]any{
		"path":                 moviePath,
		"bytes":                movieBytes,
		"sidecar_path":         sidecarPath,
		"has_sidecar":          hasLog,
		"raw":                  hasLog && isRawTake(l.Header),
		"fully_renderable":     fullyRenderable,
		"can_draw_cursor":      canDrawCursor,
		"can_zoom_on_click":    canZoomOnClick,
		"cursor_already_baked": cursorAlreadyBaked,
		"render_output_path":   defaultMcpRenderPath(moviePath),
	}
	if reason != "" {
		obj["reason"] = reason
	}
	if cursorReason != "" {
		obj["cursor_reason"] = cursorReason
	}
	if zoomReason != "" {
		obj["zoom_reason"] = zoomReason
	}
	if !hasLog && loadErr != "" {
		obj["sidecar_error"] = loadErr
	}

	if !hasLog {
		summary := moviePath + ": Event file unavailable"
		if loadErr != "" {
			summary += " (" + loadErr + ")"
		}
		return summary, obj
	}

	usable := usableClicksCount(l)
	gap := largestSampleGap(l)
	limit := maxInterpolatedGap(l)

	obj["cursor_render"] = l.Header.CursorRender
	obj["target"] = l.Header.TargetKind
	obj["baked_zoom_on_click"] = l.Header.BakedZoomOnClick
	obj["baked_follow_mouse"] = l.Header.BakedFollowMouse
	obj["baked_window_follow"] = l.Header.BakedWindowFollow
	obj["width"] = l.Header.PixelWidth
	obj["height"] = l.Header.PixelHeight
	obj["scale"] = l.Header.Scale
	obj["fps"] = l.Header.Fps
	obj["audio"] = l.Header.AudioMode
	obj["sample_hz"] = l.Header.SampleHz
	obj["pointer_samples"] = len(l.Samples)
	obj["clicks"] = len(l.Buttons)
	obj["usable_clicks"] = usable
	obj["max_sample_gap_seconds"] = gap
	obj["interpolation_limit_seconds"] = limit
	obj["finished"] = l.HasTrailer
	obj["sidecar_skipped_lines"] = l.SkippedLines
	if l.HasTrailer {
		obj["duration_seconds"] = l.TrailerDuration
		obj["frames"] = l.TrailerFrames
	}

	effects := ""
	if canDrawCursor {
		effects = "cursor"
	}
	if canZoomOnClick {
		if effects == "" {
			effects = "zoom"
		} else {
			effects += " and zoom"
		}
	}
	if effects == "" {
		effects = "nothing"
	} else {
		effects += " available for replay"
	}
	summary := fmt.Sprintf("%s: %dx%d, %d pointer samples, %d clicks, cursor %s in this video. %s",
		moviePath, l.Header.PixelWidth, l.Header.PixelHeight, len(l.Samples), len(l.Buttons), l.Header.CursorRender, effects)
	if reason != "" {
		summary += " (" + reason + ")"
	}
	if canDrawCursor && gap > limit {
		summary += fmt.Sprintf(". Sample gap %.1fs exceeds %.1fs", gap, limit)
	}
	if l.SkippedLines == 1 {
		summary += ". 1 invalid event line skipped"
	} else if l.SkippedLines > 1 {
		summary += fmt.Sprintf(". %d invalid event lines skipped", l.SkippedLines)
	}
	return summary, obj
}

func fitDimensions(srcW, srcH, maxW, maxH int) (int, int) {
	if srcW <= 0 || srcH <= 0 {
		return srcW, srcH
	}
	scale := 1.0
	if maxW > 0 {
		scale = float64(maxW) / float64(srcW)
	}
	scaleH := 1.0
	if maxH > 0 {
		scaleH = float64(maxH) / float64(srcH)
	}
	if scaleH < scale {
		scale = scaleH
	}
	if scale >= 1.0 {
		return srcW, srcH
	}
	ow := int(math.Round(float64(srcW) * scale))
	if ow < 1 {
		ow = 1
	}
	oh := int(math.Round(float64(srcH) * scale))
	if oh < 1 {
		oh = 1
	}
	return ow, oh
}

func mapImageToNative(img, imgSize, nativeSize int) int {
	if imgSize <= 0 || nativeSize <= 0 {
		return img
	}
	if img <= 0 {
		return 0
	}
	if img >= imgSize {
		return nativeSize - 1
	}
	r := int((int64(2)*int64(img)*int64(nativeSize) + int64(imgSize)) / (int64(2) * int64(imgSize)))
	if r > nativeSize-1 {
		return nativeSize - 1
	}
	return r
}

func formatScreenshotNote(w, h int, format string) string {
	note := fmt.Sprintf("screenshot %dx%d %s", w, h, format)
	if w != snapshotNativeW || h != snapshotNativeH {
		note += fmt.Sprintf(`. Source size %dx%d (factors %.4fx/%.4fy). Use the displayed image coordinates to select a point.`,
			snapshotNativeW, snapshotNativeH, float64(snapshotNativeW)/float64(w), float64(snapshotNativeH)/float64(h))
	} else {
		note += " (native resolution with a one-to-one coordinate mapping)"
	}
	return note
}

func (st *appState) selectPng(w, h int) []byte {
	if w == 1200 && h == 779 {
		return st.pngSmall
	}
	if w == 2000 && h == 1299 {
		return st.pngMedium
	}
	return st.pngLarge
}

func (st *appState) getOrCreateTrace(id string) *snapshotTrace {
	t, ok := st.traces[id]
	if !ok {
		t = &snapshotTrace{ShotFormat: "png"}
		st.traces[id] = t
	}
	return t
}

func loadFixtures(dir string) (*appState, error) {
	absDir, err := filepath.Abs(dir)
	if err != nil {
		return nil, err
	}
	st := &appState{
		videoByNm: make(map[string]*videoFixture),
		videoByPt: make(map[string]*videoFixture),
		traces:    make(map[string]*snapshotTrace),
	}

	catBytes, err := os.ReadFile(filepath.Join(absDir, "catalog.json"))
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(catBytes, &st.catalog); err != nil {
		return nil, err
	}
	for i := range st.catalog {
		st.catalog[i].lowerTitle = strings.ToLower(st.catalog[i].Title)
	}

	cases := []string{"sparse", "outside_frame", "dense", "missing_sidecar", "incomplete", "fixed_cursor", "no_clicks"}
	for _, name := range cases {
		mp := filepath.Join(absDir, "video", name+".mp4")
		sp := sidecarPathFor(mp)
		fi, err := os.Stat(mp)
		if err != nil {
			return nil, err
		}
		kf := &videoFixture{
			Name:        name,
			MoviePath:   mp,
			SidecarPath: sp,
			MovieBytes:  fi.Size(),
		}
		if scBytes, err := os.ReadFile(sp); err == nil {
			kf.HasSidecarFile = true
			kf.SidecarText = string(scBytes)
		}
		var parsed parsedSidecar
		hasLog := false
		loadErr := ""
		if kf.HasSidecarFile {
			parsed = parseSidecarText(kf.SidecarText)
			hasLog = parsed.Valid
			loadErr = parsed.LoadError
		} else {
			loadErr = "no event sidecar at " + sp
		}
		kf.PrecomputedSummary, kf.PrecomputedObj = buildClipInfoResult(mp, sp, kf.MovieBytes, hasLog, &parsed, loadErr)
		st.videoByNm[name+".mp4"] = kf
		st.videoByPt[mp] = kf
	}

	if st.pngSmall, err = os.ReadFile(filepath.Join(absDir, "snapshot", "snapshot_small_1200x779.png")); err != nil {
		return nil, err
	}
	if st.pngMedium, err = os.ReadFile(filepath.Join(absDir, "snapshot", "snapshot_medium_2000x1299.png")); err != nil {
		return nil, err
	}
	if st.pngLarge, err = os.ReadFile(filepath.Join(absDir, "snapshot", "snapshot_large_3600x2338.png")); err != nil {
		return nil, err
	}
	return st, nil
}

func mustSchema(raw string) *jsonschema.Schema {
	var s jsonschema.Schema
	if err := json.Unmarshal([]byte(raw), &s); err != nil {
		log.Fatalf("invalid schema: %v", err)
	}
	return &s
}

type greetInput struct {
	Name string `json:"name"`
}

type searchInput struct {
	Query string `json:"query"`
	Limit int    `json:"limit"`
}

type searchItem struct {
	Title string `json:"title"`
}

type searchOutput struct {
	Items []searchItem `json:"items"`
	Total int          `json:"total"`
}

type clipInfoInput struct {
	Path string `json:"path"`
}

type screenshotInput struct {
	Format    string `json:"format"`
	MaxWidth  *int   `json:"maxWidth,omitempty"`
	MaxHeight *int   `json:"maxHeight,omitempty"`
	Display   string `json:"display"`
	TraceID   string `json:"trace_id"`
}

type clickInput struct {
	Px             int    `json:"px"`
	Py             int    `json:"py"`
	Button         string `json:"button"`
	Space          string `json:"space"`
	ThenScreenshot bool   `json:"then_screenshot"`
	SettleMs       *int   `json:"settle_ms,omitempty"`
	TraceID        string `json:"trace_id"`
}

func errResult(msg string) *mcp.CallToolResult {
	r := &mcp.CallToolResult{
		Content: []mcp.Content{&mcp.TextContent{Text: msg}},
	}
	r.IsError = true
	return r
}

func buildServer(st *appState, mode string) *mcp.Server {
	s := mcp.NewServer(&mcp.Implementation{Name: "bench-go", Version: "1.9.1"}, nil)
	readOnly := &mcp.ToolAnnotations{ReadOnlyHint: true}

	mcp.AddTool[greetInput, any](s, &mcp.Tool{
		Name:        "greet",
		Description: "Greet a person by name",
		InputSchema: mustSchema(`{"type":"object","properties":{"name":{"type":"string","description":"Name to greet"}},"required":["name"]}`),
		Annotations: readOnly,
	}, func(ctx context.Context, req *mcp.CallToolRequest, in greetInput) (*mcp.CallToolResult, any, error) {
		return &mcp.CallToolResult{
			Content: []mcp.Content{&mcp.TextContent{Text: "Hello, " + in.Name + "!"}},
		}, nil, nil
	})

	if mode == "greet" {
		return s
	}

	mcp.AddTool[searchInput, searchOutput](s, &mcp.Tool{
		Name:         "search",
		Description:  "Search the catalog",
		InputSchema:  mustSchema(`{"type":"object","properties":{"query":{"type":"string","description":"Search terms"},"limit":{"type":"integer","description":"Maximum results","minimum":1,"maximum":200,"default":20}},"required":["query"]}`),
		OutputSchema: mustSchema(`{"type":"object","properties":{"items":{"type":"array","items":{"type":"object","properties":{"title":{"type":"string"}},"required":["title"]}},"total":{"type":"integer"}},"required":["items","total"]}`),
		Annotations:  readOnly,
	}, func(ctx context.Context, req *mcp.CallToolRequest, in searchInput) (*mcp.CallToolResult, searchOutput, error) {
		needle := strings.ToLower(in.Query)
		items := make([]searchItem, 0, in.Limit)
		total := 0
		for i := range st.catalog {
			if needle == "" || strings.Contains(st.catalog[i].lowerTitle, needle) {
				total++
				if len(items) < in.Limit {
					items = append(items, searchItem{Title: st.catalog[i].Title})
				}
			}
		}
		// Generic mcp.AddTool validates searchOutput against OutputSchema,
		// populates StructuredContent, and emits the JSON TextContent block.
		return nil, searchOutput{Items: items, Total: total}, nil
	})

	clipInfoIn := `{"type":"object","properties":{"path":{"type":"string","description":"Path to the movie take"}},"required":["path"]}`
	clipInfoOut := `{"type":"object","properties":{"path":{"type":"string"},"bytes":{"type":"integer"},"sidecar_path":{"type":"string"},"has_sidecar":{"type":"boolean"},"raw":{"type":"boolean"},"fully_renderable":{"type":"boolean"},"can_draw_cursor":{"type":"boolean"},"can_zoom_on_click":{"type":"boolean"},"cursor_already_baked":{"type":"boolean"},"cursor_render":{"type":"string"},"target":{"type":"string"},"baked_zoom_on_click":{"type":"boolean"},"baked_follow_mouse":{"type":"boolean"},"baked_window_follow":{"type":"boolean"},"width":{"type":"integer"},"height":{"type":"integer"},"scale":{"type":"integer"},"fps":{"type":"integer"},"audio":{"type":"string"},"duration_seconds":{"type":"number"},"frames":{"type":"integer"},"pointer_samples":{"type":"integer"},"clicks":{"type":"integer"},"usable_clicks":{"type":"integer"},"sample_hz":{"type":"number"},"max_sample_gap_seconds":{"type":"number"},"interpolation_limit_seconds":{"type":"number"},"finished":{"type":"boolean"},"reason":{"type":"string"},"cursor_reason":{"type":"string"},"zoom_reason":{"type":"string"},"sidecar_error":{"type":"string"},"sidecar_skipped_lines":{"type":"integer"},"render_output_path":{"type":"string"}},"required":["path","bytes","sidecar_path","has_sidecar","raw","fully_renderable","can_draw_cursor","can_zoom_on_click","cursor_already_baked","render_output_path"]}`

	findVideo := func(p string) *videoFixture {
		if kf, ok := st.videoByPt[p]; ok {
			return kf
		}
		return st.videoByNm[filepath.Base(p)]
	}

	mcp.AddTool[clipInfoInput, map[string]any](s, &mcp.Tool{
		Name:         "clip_info",
		Description:  "Inspect a recorded take from preloaded sidecar bytes",
		InputSchema:  mustSchema(clipInfoIn),
		OutputSchema: mustSchema(clipInfoOut),
		Annotations:  readOnly,
	}, func(ctx context.Context, req *mcp.CallToolRequest, in clipInfoInput) (*mcp.CallToolResult, map[string]any, error) {
		if in.Path == "" {
			return errResult(`"path" is required: the movie to describe`), nil, nil
		}
		kf := findVideo(in.Path)
		if kf == nil {
			return errResult("no such file: " + in.Path), nil, nil
		}
		var parsed parsedSidecar
		hasLog := false
		loadErr := ""
		if kf.HasSidecarFile {
			parsed = parseSidecarText(kf.SidecarText)
			hasLog = parsed.Valid
			loadErr = parsed.LoadError
		} else {
			loadErr = "no event sidecar at " + kf.SidecarPath
		}
		summary, obj := buildClipInfoResult(kf.MoviePath, kf.SidecarPath, kf.MovieBytes, hasLog, &parsed, loadErr)
		return &mcp.CallToolResult{
			Content: []mcp.Content{&mcp.TextContent{Text: summary}},
		}, obj, nil
	})

	mcp.AddTool[clipInfoInput, map[string]any](s, &mcp.Tool{
		Name:         "clip_info_precomputed",
		Description:  "Return precomputed clip_info answer",
		InputSchema:  mustSchema(clipInfoIn),
		OutputSchema: mustSchema(clipInfoOut),
		Annotations:  readOnly,
	}, func(ctx context.Context, req *mcp.CallToolRequest, in clipInfoInput) (*mcp.CallToolResult, map[string]any, error) {
		if in.Path == "" {
			return errResult(`"path" is required: the movie to describe`), nil, nil
		}
		kf := findVideo(in.Path)
		if kf == nil {
			return errResult("no such file: " + in.Path), nil, nil
		}
		return &mcp.CallToolResult{
			Content: []mcp.Content{&mcp.TextContent{Text: kf.PrecomputedSummary}},
		}, kf.PrecomputedObj, nil
	})

	mcp.AddTool[clipInfoInput, map[string]any](s, &mcp.Tool{
		Name:         "clip_info_fs",
		Description:  "Inspect a recorded take from disk",
		InputSchema:  mustSchema(clipInfoIn),
		OutputSchema: mustSchema(clipInfoOut),
		Annotations:  readOnly,
	}, func(ctx context.Context, req *mcp.CallToolRequest, in clipInfoInput) (*mcp.CallToolResult, map[string]any, error) {
		if in.Path == "" {
			return errResult(`"path" is required: the movie to describe`), nil, nil
		}
		kf := findVideo(in.Path)
		if kf == nil {
			return errResult("no such file: " + in.Path), nil, nil
		}
		absP := kf.MoviePath
		fi, err := os.Stat(absP)
		if err != nil {
			return errResult("no such file: " + absP), nil, nil
		}
		sp := sidecarPathFor(absP)
		var parsed parsedSidecar
		hasLog := false
		loadErr := ""
		if scBytes, err := os.ReadFile(sp); err == nil {
			parsed = parseSidecarText(string(scBytes))
			hasLog = parsed.Valid
			loadErr = parsed.LoadError
		} else {
			loadErr = "no event sidecar at " + sp
		}
		summary, obj := buildClipInfoResult(absP, sp, fi.Size(), hasLog, &parsed, loadErr)
		return &mcp.CallToolResult{
			Content: []mcp.Content{&mcp.TextContent{Text: summary}},
		}, obj, nil
	})

	mcp.AddTool[screenshotInput, any](s, &mcp.Tool{
		Name:        "screenshot",
		Description: "Capture a still screenshot of the simulated display",
		InputSchema: mustSchema(`{"type":"object","properties":{"format":{"type":"string","enum":["png","jpeg"],"default":"png","description":"Image encoding; default png."},"maxWidth":{"type":"integer","minimum":1,"description":"Optional width bound in pixels, at least 1."},"maxHeight":{"type":"integer","minimum":1,"description":"Optional height bound in pixels, at least 1."},"display":{"type":"string","default":"primary","description":"primary (default) or all."},"trace_id":{"type":"string","default":"default","description":"Benchmark trace isolation key."}}}`),
		Annotations: readOnly,
	}, func(ctx context.Context, req *mcp.CallToolRequest, in screenshotInput) (*mcp.CallToolResult, any, error) {
		format := in.Format
		if format == "" {
			format = "png"
		}
		disp := in.Display
		if disp == "" {
			disp = "primary"
		}
		traceID := in.TraceID
		if traceID == "" {
			traceID = "default"
		}
		maxW, maxH := 0, 0
		if in.MaxWidth != nil {
			maxW = *in.MaxWidth
		}
		if in.MaxHeight != nil {
			maxH = *in.MaxHeight
		}

		outW, outH := fitDimensions(snapshotNativeW, snapshotNativeH, maxW, maxH)
		st.traceMu.Lock()
		tr := st.getOrCreateTrace(traceID)
		tr.LastImageW = outW
		tr.LastImageH = outH
		if disp == "" || disp == "primary" {
			tr.LastImageDisplay = ""
			tr.ShotFormat = format
			tr.ShotMaxW = maxW
			tr.ShotMaxH = maxH
		} else {
			tr.LastImageDisplay = disp
		}
		st.traceMu.Unlock()

		// ImageContent.Data is raw []byte; Go's encoding/json base64-encodes it exactly once during response serialization.
		pngBytes := st.selectPng(outW, outH)
		note := formatScreenshotNote(outW, outH, format)
		return &mcp.CallToolResult{
			Content: []mcp.Content{
				&mcp.ImageContent{Data: pngBytes, MIMEType: "image/png"},
				&mcp.TextContent{Text: note},
			},
		}, nil, nil
	})

	mcp.AddTool[clickInput, any](s, &mcp.Tool{
		Name:        "click",
		Description: "Click at a point in image or native coordinates on the simulated display",
		InputSchema: mustSchema(`{"type":"object","properties":{"px":{"type":"integer","description":"X in the chosen space."},"py":{"type":"integer","description":"Y in the chosen space."},"button":{"type":"string","enum":["left","right","middle"],"default":"left","description":"Mouse button; default left."},"space":{"type":"string","enum":["image","native"],"default":"image","description":"Pixel space of px/py."},"then_screenshot":{"type":"boolean","default":true,"description":"Return a fresh screenshot after the action; default true."},"settle_ms":{"type":"integer","minimum":0,"maximum":5000,"description":"Optional settle wait in ms (0..5000)."},"trace_id":{"type":"string","default":"default","description":"Benchmark trace isolation key."}},"required":["px","py"]}`),
	}, func(ctx context.Context, req *mcp.CallToolRequest, in clickInput) (*mcp.CallToolResult, any, error) {
		px, py := in.Px, in.Py
		space := in.Space
		if space == "" {
			space = "image"
		}
		thenShot := in.ThenScreenshot
		traceID := in.TraceID
		if traceID == "" {
			traceID = "default"
		}

		st.traceMu.Lock()
		tr := st.getOrCreateTrace(traceID)
		lastW, lastH := tr.LastImageW, tr.LastImageH
		shotFmt := tr.ShotFormat
		shotMaxW, shotMaxH := tr.ShotMaxW, tr.ShotMaxH
		if space == "image" && (lastW <= 0 || lastH <= 0) {
			lastW, lastH = fitDimensions(snapshotNativeW, snapshotNativeH, shotMaxW, shotMaxH)
			tr.LastImageW, tr.LastImageH = lastW, lastH
		}
		outW, outH := fitDimensions(snapshotNativeW, snapshotNativeH, shotMaxW, shotMaxH)
		if thenShot {
			tr.LastImageW, tr.LastImageH = outW, outH
		}
		st.traceMu.Unlock()

		nx, ny := px, py
		if space == "image" {
			nx = mapImageToNative(px, lastW, snapshotNativeW)
			ny = mapImageToNative(py, lastH, snapshotNativeH)
		}
		where := fmt.Sprintf("(%d, %d)", nx, ny)
		if nx != px || ny != py {
			where = fmt.Sprintf("image (%d, %d) -> native (%d, %d)", px, py, nx, ny)
		}
		actionNote := "clicked at " + where
		if !thenShot {
			return &mcp.CallToolResult{
				Content: []mcp.Content{&mcp.TextContent{Text: actionNote}},
			}, nil, nil
		}
		pngBytes := st.selectPng(outW, outH)
		shotNote := formatScreenshotNote(outW, outH, shotFmt)
		return &mcp.CallToolResult{
			Content: []mcp.Content{
				&mcp.TextContent{Text: actionNote},
				&mcp.ImageContent{Data: pngBytes, MIMEType: "image/png"},
				&mcp.TextContent{Text: shotNote},
			},
		}, nil, nil
	})

	return s
}

func main() {
	mode := flag.String("mode", "full", "greet|full")
	transport := flag.String("transport", "stdio", "stdio|http")
	port := flag.Int("port", 8080, "HTTP port")
	fixtures := flag.String("fixtures", "", "fixtures directory")
	flag.Parse()

	var st *appState
	var err error
	if *mode != "greet" && *fixtures != "" {
		st, err = loadFixtures(*fixtures)
		if err != nil {
			log.Fatalf("load fixtures: %v", err)
		}
	} else {
		st = &appState{traces: make(map[string]*snapshotTrace)}
	}

	server := buildServer(st, *mode)

	if *transport == "http" {
		handler := mcp.NewStreamableHTTPHandler(func(r *http.Request) *mcp.Server {
			return server
		}, &mcp.StreamableHTTPOptions{
			Stateless:    true,
			JSONResponse: true,
		})
		mux := http.NewServeMux()
		mux.Handle("/mcp", handler)
		addr := fmt.Sprintf("127.0.0.1:%d", *port)
		srv := &http.Server{
			Addr:    addr,
			Handler: mux,
		}
		if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("http serve: %v", err)
		}
		return
	}

	if err := server.Run(context.Background(), &mcp.StdioTransport{}); err != nil {
		log.Fatalf("stdio serve: %v", err)
	}
}
