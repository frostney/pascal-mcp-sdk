package main

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"net/http/httptrace"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const (
	protocolVersion = "2026-07-28"
)

type fixtureManifest struct {
	Catalog struct {
		Count         int `json:"count"`
		PascalMatches int `json:"pascal_matches"`
		StreamMatches int `json:"stream_matches"`
	} `json:"catalog"`
	Video map[string]struct {
		MovieFile   string `json:"movie_file"`
		MovieBytes  int64  `json:"movie_bytes"`
		SidecarFile string `json:"sidecar_file"`
	} `json:"video"`
	Snapshot map[string]struct {
		File   string `json:"file"`
		Width  int    `json:"width"`
		Height int    `json:"height"`
		Bytes  int    `json:"bytes"`
		SHA256 string `json:"sha256"`
	} `json:"snapshot"`
}

func makeMeta() map[string]any {
	return map[string]any{
		"io.modelcontextprotocol/protocolVersion":    protocolVersion,
		"io.modelcontextprotocol/clientInfo":         map[string]any{"name": "bench-driver", "version": "1.0.0"},
		"io.modelcontextprotocol/clientCapabilities": map[string]any{},
	}
}

func buildRPC(id int64, method string, params map[string]any) []byte {
	if params == nil {
		params = map[string]any{}
	}
	params["_meta"] = makeMeta()
	msg := map[string]any{
		"jsonrpc": "2.0",
		"id":      id,
		"method":  method,
		"params":  params,
	}
	b, _ := json.Marshal(msg)
	return b
}

func buildToolCall(id int64, name string, args map[string]any) []byte {
	return buildRPC(id, "tools/call", map[string]any{
		"name":      name,
		"arguments": args,
	})
}

// ── Linux /proc process-tree RSS, Peak RSS (VmHWM), and CPU ticks ────────────

type procStats struct {
	Procs     int   `json:"procs"`
	RSSKB     int64 `json:"rss_kb"`
	PeakRSSKB int64 `json:"peak_rss_kb"`
	CPUTicks  int64 `json:"cpu_ticks"`
}

func collectProcessTree(rootPID int) procStats {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return procStats{}
	}
	children := make(map[int][]int)
	ticksByPID := make(map[int]int64)
	for _, e := range entries {
		pid, err := strconv.Atoi(e.Name())
		if err != nil {
			continue
		}
		b, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
		if err != nil {
			continue
		}
		s := string(b)
		rp := strings.LastIndexByte(s, ')')
		if rp < 0 || rp+2 >= len(s) {
			continue
		}
		fields := strings.Fields(s[rp+2:])
		if len(fields) < 15 {
			continue
		}
		ppid, _ := strconv.Atoi(fields[1])
		utime, _ := strconv.ParseInt(fields[11], 10, 64)
		stime, _ := strconv.ParseInt(fields[12], 10, 64)
		children[ppid] = append(children[ppid], pid)
		ticksByPID[pid] = utime + stime
	}

	// BFS from rootPID
	visited := map[int]bool{rootPID: true}
	queue := []int{rootPID}
	var res procStats
	for len(queue) > 0 {
		p := queue[0]
		queue = queue[1:]
		statusBytes, err := os.ReadFile(fmt.Sprintf("/proc/%d/status", p))
		if err != nil {
			continue
		}
		res.Procs++
		res.CPUTicks += ticksByPID[p]
		for _, line := range strings.Split(string(statusBytes), "\n") {
			if strings.HasPrefix(line, "VmRSS:") {
				f := strings.Fields(line)
				if len(f) >= 2 {
					v, _ := strconv.ParseInt(f[1], 10, 64)
					res.RSSKB += v
				}
			} else if strings.HasPrefix(line, "VmHWM:") {
				f := strings.Fields(line)
				if len(f) >= 2 {
					v, _ := strconv.ParseInt(f[1], 10, 64)
					res.PeakRSSKB += v
				}
			}
		}
		for _, ch := range children[p] {
			if !visited[ch] {
				visited[ch] = true
				queue = append(queue, ch)
			}
		}
	}
	return res
}

func driverCPUTimeSeconds() float64 {
	var ru syscall.Rusage
	if err := syscall.Getrusage(syscall.RUSAGE_SELF, &ru); err != nil {
		return 0
	}
	u := float64(ru.Utime.Sec) + float64(ru.Utime.Usec)/1e6
	s := float64(ru.Stime.Sec) + float64(ru.Stime.Usec)/1e6
	return u + s
}

// ── JSON-RPC / SSE response parsing ──────────────────────────────────────────

type rpcEnvelope struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      any             `json:"id"`
	Result  json.RawMessage `json:"result"`
	Error   *struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    any    `json:"data"`
	} `json:"error"`
}

type toolResult struct {
	Content           []contentBlock `json:"content"`
	StructuredContent map[string]any `json:"structuredContent"`
	IsError           bool           `json:"isError"`
}

type contentBlock struct {
	Type     string `json:"type"`
	Text     string `json:"text"`
	Data     string `json:"data"`
	MimeType string `json:"mimeType"`
}

func extractJSONFromHTTP(contentType string, body []byte) ([]byte, error) {
	ct := strings.ToLower(contentType)
	if strings.Contains(ct, "text/event-stream") {
		// Parse SSE data lines; pick the last JSON-RPC message containing result or error
		var lastData []byte
		scanner := bufio.NewScanner(bytes.NewReader(body))
		scanner.Buffer(make([]byte, 64*1024), 16*1024*1024)
		var cur bytes.Buffer
		flush := func() {
			if cur.Len() > 0 {
				b := bytes.TrimSpace(cur.Bytes())
				if len(b) > 0 && b[0] == '{' {
					cp := make([]byte, len(b))
					copy(cp, b)
					lastData = cp
				}
				cur.Reset()
			}
		}
		for scanner.Scan() {
			line := scanner.Text()
			if line == "" {
				flush()
				continue
			}
			if strings.HasPrefix(line, "data:") {
				if cur.Len() > 0 {
					cur.WriteByte('\n')
				}
				cur.WriteString(strings.TrimSpace(line[5:]))
			}
		}
		flush()
		if len(lastData) == 0 {
			return nil, fmt.Errorf("empty SSE body")
		}
		return lastData, nil
	}
	return bytes.TrimSpace(body), nil
}

// ── Stdio session wrapper ────────────────────────────────────────────────────

type stdioSession struct {
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	reader *bufio.Reader
}

func startStdio(cmdArgs []string) (*stdioSession, error) {
	cmd := exec.Command(cmdArgs[0], cmdArgs[1:]...)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	sess := &stdioSession{cmd: cmd, stdin: stdin, reader: bufio.NewReaderSize(stdout, 256*1024)}
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	return sess, nil
}

func (s *stdioSession) call(req []byte, timeout time.Duration) ([]byte, error) {
	line := append(append([]byte(nil), req...), '\n')
	if _, err := s.stdin.Write(line); err != nil {
		return nil, err
	}
	type readRes struct {
		b   []byte
		err error
	}
	ch := make(chan readRes, 1)
	go func() {
		b, err := s.reader.ReadBytes('\n')
		ch <- readRes{b, err}
	}()
	select {
	case r := <-ch:
		if r.err != nil {
			return nil, fmt.Errorf("read stdout: %w", r.err)
		}
		return bytes.TrimSpace(r.b), nil
	case <-time.After(timeout):
		_ = s.cmd.Process.Kill()
		<-ch
		return nil, fmt.Errorf("stdio timeout after %s", timeout)
	}
}

func (s *stdioSession) close() {
	_ = s.stdin.Close()
	done := make(chan error, 1)
	go func() { done <- s.cmd.Wait() }()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		_ = s.cmd.Process.Kill()
		<-done
	}
}

// ── HTTP transport helpers ───────────────────────────────────────────────────

func newHTTPClient(fresh bool, maxConns int, timeout time.Duration) *http.Client {
	tr := &http.Transport{
		DisableKeepAlives:   fresh,
		MaxIdleConns:        maxConns * 2,
		MaxIdleConnsPerHost: maxConns * 2,
		MaxConnsPerHost:     0,
		IdleConnTimeout:     60 * time.Second,
		DialContext: (&net.Dialer{
			Timeout:   5 * time.Second,
			KeepAlive: 30 * time.Second,
		}).DialContext,
	}
	return &http.Client{Transport: tr, Timeout: timeout}
}

var tries, reused atomic.Int64
var tracing = &httptrace.ClientTrace{GotConn: func(info httptrace.GotConnInfo) {
	tries.Add(1)
	if info.Reused {
		reused.Add(1)
	}
}}

func httpCall(client *http.Client, url string, payload []byte, method, toolName string, fresh bool) (int, string, []byte, error) {
	req, err := http.NewRequest("POST", url, bytes.NewReader(payload))
	if err != nil {
		return 0, "", nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	req.Header.Set("MCP-Protocol-Version", protocolVersion)
	if method != "" {
		req.Header.Set("Mcp-Method", method)
	}
	if toolName != "" {
		req.Header.Set("Mcp-Name", toolName)
	}
	if fresh {
		req.Close = true
		req.Header.Set("Connection", "close")
	}
	req = req.WithContext(httptrace.WithClientTrace(req.Context(), tracing))
	resp, err := client.Do(req)
	if err != nil {
		return 0, "", nil, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return resp.StatusCode, resp.Header.Get("Content-Type"), nil, err
	}
	return resp.StatusCode, resp.Header.Get("Content-Type"), body, nil
}

func waitHTTPReady(url string, timeout time.Duration) error {
	deadline := time.Now().Add(timeout)
	client := newHTTPClient(true, 2, 2*time.Second)
	probe := buildRPC(1, "server/discover", nil)
	for time.Now().Before(deadline) {
		code, ct, body, err := httpCall(client, url, probe, "server/discover", "", true)
		if err == nil && code == 200 {
			if raw, err2 := extractJSONFromHTTP(ct, body); err2 == nil {
				var env rpcEnvelope
				if json.Unmarshal(raw, &env) == nil && env.Error == nil && len(env.Result) > 0 {
					return nil
				}
			}
		}
		time.Sleep(25 * time.Millisecond)
	}
	return fmt.Errorf("HTTP server at %s not ready after %s", url, timeout)
}

// ── Workload Validators ──────────────────────────────────────────────────────

func decodeToolResult(raw []byte) (*toolResult, *rpcEnvelope, error) {
	var env rpcEnvelope
	if err := json.Unmarshal(raw, &env); err != nil {
		return nil, nil, fmt.Errorf("json decode envelope: %w", err)
	}
	if env.Error != nil {
		return nil, &env, fmt.Errorf("rpc error %d: %s", env.Error.Code, env.Error.Message)
	}
	var tr toolResult
	if err := json.Unmarshal(env.Result, &tr); err != nil {
		return nil, &env, fmt.Errorf("json decode toolResult: %w", err)
	}
	return &tr, &env, nil
}

func sha256Hex(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

func validateWorkloadReply(workload string, raw []byte, manifest *fixtureManifest, wantID ...int64) error {
	// Decode the envelope and body in one pass after the receive timer stops.
	var reply struct {
		ID      int64
		JSONRPC string
		Result  *toolResult
		Error   json.RawMessage
	}
	if err := json.Unmarshal(raw, &reply); err != nil {
		return err
	}
	if reply.JSONRPC != "2.0" || reply.Result == nil || len(reply.Error) > 0 || (len(wantID) > 0 && reply.ID != wantID[0]) {
		return errors.New("invalid RPC envelope or mismatched id")
	}
	tr := reply.Result
	if tr.IsError {
		msg := ""
		if len(tr.Content) > 0 {
			msg = tr.Content[0].Text
		}
		return fmt.Errorf("tool returned isError=true: %s", msg)
	}
	switch workload {
	case "greet":
		if len(tr.Content) != 1 || tr.Content[0].Type != "text" || tr.Content[0].Text != "Hello, Ada!" {
			return fmt.Errorf("unexpected greet result: %+v", tr.Content)
		}
	case "search":
		if tr.StructuredContent == nil {
			return errors.New("missing structuredContent")
		}
		totalF, _ := tr.StructuredContent["total"].(float64)
		items, _ := tr.StructuredContent["items"].([]any)
		if int(totalF) != manifest.Catalog.PascalMatches || len(items) != 20 {
			return fmt.Errorf("search mismatch: total=%v len=%d", totalF, len(items))
		}
	case "clip_info_dense", "clip_info_precomputed", "clip_info_fs_dense":
		sc := tr.StructuredContent
		if sc == nil {
			return errors.New("missing structuredContent")
		}
		if ps, _ := sc["pointer_samples"].(float64); int(ps) != 600 {
			return fmt.Errorf("dense pointer_samples=%v want 600", ps)
		}
		if uc, _ := sc["usable_clicks"].(float64); int(uc) != 8 {
			return fmt.Errorf("dense usable_clicks=%v want 8", uc)
		}
		if cl, _ := sc["clicks"].(float64); int(cl) != 12 {
			return fmt.Errorf("dense clicks=%v want 12", cl)
		}
	case "clip_info_sparse":
		sc := tr.StructuredContent
		if sc == nil {
			return errors.New("missing structuredContent")
		}
		if uc, _ := sc["usable_clicks"].(float64); int(uc) != 1 {
			return fmt.Errorf("sparse usable_clicks=%v want 1", uc)
		}
		if gap, _ := sc["max_sample_gap_seconds"].(float64); math.Abs(gap-3.5) > 1e-6 {
			return fmt.Errorf("sparse gap=%v want 3.5", gap)
		}
	case "snapshot_small", "snapshot_medium", "snapshot_large":
		var key, dimPrefix string
		switch workload {
		case "snapshot_small":
			key = "small_1200x779"
			dimPrefix = "screenshot 1200x779 png"
		case "snapshot_medium":
			key = "medium_2000x1299"
			dimPrefix = "screenshot 2000x1299 png"
		case "snapshot_large":
			key = "large_3600x2338"
			dimPrefix = "screenshot 3600x2338 png"
		}
		if len(tr.Content) != 2 || tr.Content[0].Type != "image" || tr.Content[1].Type != "text" {
			return fmt.Errorf("unexpected screenshot content blocks: %d", len(tr.Content))
		}
		if tr.Content[0].MimeType != "image/png" {
			return fmt.Errorf("unexpected mimeType: %s", tr.Content[0].MimeType)
		}
		if !strings.HasPrefix(tr.Content[1].Text, dimPrefix) {
			return fmt.Errorf("unexpected dim note: %s", tr.Content[1].Text)
		}
		decoded, err := base64.StdEncoding.DecodeString(tr.Content[0].Data)
		if err != nil {
			return fmt.Errorf("base64 decode: %w", err)
		}
		wantSHA := manifest.Snapshot[key].SHA256
		if got := sha256Hex(decoded); got != wantSHA {
			return fmt.Errorf("PNG sha256 mismatch: got %s want %s", got, wantSHA)
		}
	case "snapshot_click_medium":
		if len(tr.Content) != 3 || tr.Content[0].Type != "text" || tr.Content[1].Type != "image" || tr.Content[2].Type != "text" {
			return fmt.Errorf("unexpected click content blocks: %d", len(tr.Content))
		}
		if tr.Content[1].MimeType != "image/png" {
			return errors.New("unexpected click image type")
		}
		if tr.Content[0].Text != "clicked at image (1678, 937) -> native (3020, 1686)" {
			return fmt.Errorf("unexpected click note: %s", tr.Content[0].Text)
		}
		decoded, err := base64.StdEncoding.DecodeString(tr.Content[1].Data)
		if err != nil {
			return fmt.Errorf("base64 decode: %w", err)
		}
		if got := sha256Hex(decoded); got != manifest.Snapshot["medium_2000x1299"].SHA256 {
			return fmt.Errorf("click follow-up PNG sha256 mismatch")
		}
	default:
		return fmt.Errorf("unknown workload %s", workload)
	}
	return compareOracle(workload, tr)
}

func toolNameForWorkload(workload string) string {
	switch workload {
	case "greet":
		return "greet"
	case "search":
		return "search"
	case "clip_info_dense", "clip_info_sparse":
		return "clip_info"
	case "clip_info_precomputed":
		return "clip_info_precomputed"
	case "clip_info_fs_dense":
		return "clip_info_fs"
	case "snapshot_small", "snapshot_medium", "snapshot_large":
		return "screenshot"
	case "snapshot_click_medium":
		return "click"
	default:
		return ""
	}
}

func payloadForWorkload(id int64, workload, fixturesDir, traceID string) []byte {
	switch workload {
	case "greet":
		return buildToolCall(id, "greet", map[string]any{"name": "Ada"})
	case "search":
		return buildToolCall(id, "search", map[string]any{"query": "pascal"})
	case "clip_info_dense":
		return buildToolCall(id, "clip_info", map[string]any{"path": "dense.mp4"})
	case "clip_info_precomputed":
		return buildToolCall(id, "clip_info_precomputed", map[string]any{"path": "dense.mp4"})
	case "clip_info_fs_dense":
		return buildToolCall(id, "clip_info_fs", map[string]any{"path": filepath.Join(fixturesDir, "video", "dense.mp4")})
	case "clip_info_sparse":
		return buildToolCall(id, "clip_info", map[string]any{"path": "sparse.mp4"})
	case "snapshot_small":
		return buildToolCall(id, "screenshot", map[string]any{"maxWidth": 1200, "trace_id": traceID})
	case "snapshot_medium":
		return buildToolCall(id, "screenshot", map[string]any{"maxWidth": 2000, "trace_id": traceID})
	case "snapshot_large":
		return buildToolCall(id, "screenshot", map[string]any{"trace_id": traceID})
	case "snapshot_click_medium":
		return buildToolCall(id, "click", map[string]any{"px": 1678, "py": 937, "trace_id": traceID})
	default:
		panic("unknown workload: " + workload)
	}
}

// ── Statistics helpers ───────────────────────────────────────────────────────

type latSummary struct {
	Count  int     `json:"count"`
	MinMs  float64 `json:"min_ms"`
	P50Ms  float64 `json:"p50_ms"`
	P95Ms  float64 `json:"p95_ms"`
	P99Ms  float64 `json:"p99_ms"`
	MaxMs  float64 `json:"max_ms"`
	MeanMs float64 `json:"mean_ms"`
	StdMs  float64 `json:"stddev_ms"`
}

func summarizeNs(ns []int64) latSummary {
	if len(ns) == 0 {
		return latSummary{}
	}
	cp := make([]int64, len(ns))
	copy(cp, ns)
	sort.Slice(cp, func(i, j int) bool { return cp[i] < cp[j] })
	var sum float64
	for _, v := range cp {
		sum += float64(v) / 1e6
	}
	mean := sum / float64(len(cp))
	var sq float64
	for _, v := range cp {
		d := float64(v)/1e6 - mean
		sq += d * d
	}
	std := 0.0
	if len(cp) > 1 {
		std = math.Sqrt(sq / float64(len(cp)-1))
	}
	pct := func(p float64) float64 {
		idx := int(math.Floor(p * float64(len(cp)-1)))
		if idx < 0 {
			idx = 0
		}
		if idx >= len(cp) {
			idx = len(cp) - 1
		}
		return float64(cp[idx]) / 1e6
	}
	return latSummary{
		Count:  len(cp),
		MinMs:  float64(cp[0]) / 1e6,
		P50Ms:  pct(0.50),
		P95Ms:  pct(0.95),
		P99Ms:  pct(0.99),
		MaxMs:  float64(cp[len(cp)-1]) / 1e6,
		MeanMs: mean,
		StdMs:  std,
	}
}

// ── Mode 1: Strict Cross-SDK Equivalence Verification ────────────────────────

// Cross-transport record for untimed conformance. Discard all image data
// after hashing its decoded bytes. No measured latency includes this work.
type observation struct {
	Transport string `json:"transport"`
	ID        int64  `json:"id"`
	Method    string `json:"method"`
	Name      string `json:"name,omitempty"`
	Args      any    `json:"args,omitempty"`
	HTTP      int    `json:"status"`
	Size      int    `json:"reply_bytes"`
	Output    any    `json:"output,omitempty"`
	Class     string `json:"class"`
}

var records []observation
var expected map[string]toolResult

func capture(label string, id int64, method, name string, args any, raw []byte, code int) error {
	var env rpcEnvelope
	if err := json.Unmarshal(raw, &env); err != nil {
		return err
	}
	if env.JSONRPC != "2.0" || env.ID != float64(id) {
		return fmt.Errorf("reply id/version mismatch on %d", id)
	}
	r := observation{label, id, method, name, args, code, len(raw), nil, "success"}
	switch {
	case env.Error != nil:
		if env.Error.Code != -32602 {
			return fmt.Errorf("unexpected protocol error %d", env.Error.Code)
		}
		r.Class = "rpc:-32602"
	case code != 200:
		return fmt.Errorf("unexpected HTTP %d", code)
	case method == "tools/call":
		var tr toolResult
		if err := json.Unmarshal(env.Result, &tr); err != nil {
			return err
		}
		if tr.IsError {
			r.Class = "tool-error"
		}
		for i, c := range tr.Content {
			if c.Type == "image" {
				data, err := base64.StdEncoding.DecodeString(c.Data)
				if err != nil {
					return err
				}
				tr.Content[i].Data = "sha256:" + sha256Hex(data)
			}
		}
		r.Output = tr
	default:
		r.Output = env.Result
	}
	records = append(records, r)
	return nil
}

func checkHandshake(discovery, list []byte, minimal bool) error {
	var d, l rpcEnvelope
	if json.Unmarshal(discovery, &d) != nil || json.Unmarshal(list, &l) != nil || d.JSONRPC != "2.0" || l.JSONRPC != "2.0" || d.ID != float64(1) || l.ID != float64(2) || d.Error != nil || l.Error != nil {
		return errors.New("invalid discovery or list response")
	}
	var info struct{ SupportedVersions []string }
	var tools struct {
		Tools []struct {
			Name        string
			InputSchema struct {
				Properties map[string]struct{ Type string }
				Required   []string
			}
		}
	}
	if json.Unmarshal(d.Result, &info) != nil || json.Unmarshal(l.Result, &tools) != nil || !slices.Contains(info.SupportedVersions, protocolVersion) {
		return errors.New("missing version/invalid tools list")
	}
	want := 7
	if minimal {
		want = 1
	}
	if len(tools.Tools) != want {
		return fmt.Errorf("tool count %d, expected %d", len(tools.Tools), want)
	}
	for _, t := range tools.Tools {
		if t.Name == "greet" && t.InputSchema.Properties["name"].Type == "string" && slices.Contains(t.InputSchema.Required, "name") {
			return nil
		}
	}
	return errors.New("greet schema missing")
}

func compareOracle(workload string, actual *toolResult) error {
	if expected == nil {
		return nil
	}
	want, ok := expected[workload]
	if !ok {
		return fmt.Errorf("missing oracle: %s", workload)
	}
	if !reflect.DeepEqual(want.StructuredContent, actual.StructuredContent) || len(want.Content) != len(actual.Content) {
		return fmt.Errorf("structured response mismatch %s", workload)
	}
	for i, c := range actual.Content {
		w := want.Content[i]
		if c.Type != w.Type || c.MimeType != w.MimeType {
			return errors.New("content type mismatch")
		}
		if c.Type == "image" {
			continue
		} // digest checked directly against manifest
		if c.Type != "text" {
			return errors.New("unexpected content block")
		}
		if workload == "search" {
			var text any
			if json.Unmarshal([]byte(c.Text), &text) != nil || !reflect.DeepEqual(text, actual.StructuredContent) {
				return errors.New("search text mismatch")
			}
		} else if c.Text != w.Text {
			return fmt.Errorf("text mismatch on %s", workload)
		}
	}
	return nil
}

type checkResult struct {
	Name   string `json:"name"`
	Pass   bool   `json:"pass"`
	Detail string `json:"detail,omitempty"`
}

func runVerifyTransport(label string, callFn func(req []byte, method, toolName string) ([]byte, string, int, error), fixturesDir string, manifest *fixtureManifest) []checkResult {
	var checks []checkResult
	var nextID int64 = 1
	rec := func(name string, ok bool, detail string) {
		checks = append(checks, checkResult{Name: label + ":" + name, Pass: ok, Detail: detail})
	}
	doCall := func(method string, params map[string]any) ([]byte, string, int, error) {
		id := nextID
		nextID++
		tName := ""
		if method == "tools/call" && params != nil {
			tName, _ = params["name"].(string)
		}
		raw, ct, code, err := callFn(buildRPC(id, method, params), method, tName)
		if err == nil {
			err = capture(label, id, method, tName, params["arguments"], raw, code)
		}
		return raw, ct, code, err
	}
	doTool := func(name string, args map[string]any) ([]byte, string, int, error) {
		return doCall("tools/call", map[string]any{"name": name, "arguments": args})
	}

	// 1. server/discover
	raw, ct, code, err := doCall("server/discover", nil)
	if err != nil {
		rec("server/discover", false, err.Error())
		return checks
	}
	var env rpcEnvelope
	_ = json.Unmarshal(raw, &env)
	var disc map[string]any
	_ = json.Unmarshal(env.Result, &disc)
	vers, _ := disc["supportedVersions"].([]any)
	has2026 := false
	for _, v := range vers {
		if s, _ := v.(string); s == protocolVersion {
			has2026 = true
		}
	}
	rec("server/discover", env.Error == nil && has2026, fmt.Sprintf("http=%d ct=%s versions=%v", code, ct, vers))

	// 2. tools/list
	raw, _, _, err = doCall("tools/list", nil)
	if err != nil {
		rec("tools/list", false, err.Error())
		return checks
	}
	var listEnv rpcEnvelope
	_ = json.Unmarshal(raw, &listEnv)
	var listRes struct {
		Tools []map[string]any `json:"tools"`
	}
	_ = json.Unmarshal(listEnv.Result, &listRes)
	toolNames := map[string]map[string]any{}
	for _, t := range listRes.Tools {
		if nm, ok := t["name"].(string); ok {
			toolNames[nm] = t
		}
	}
	wantTools := []string{"greet", "search", "clip_info", "clip_info_precomputed", "clip_info_fs", "screenshot", "click"}
	missing := []string{}
	for _, w := range wantTools {
		if _, ok := toolNames[w]; !ok {
			missing = append(missing, w)
		}
	}
	rec("tools/list", len(listRes.Tools) == len(wantTools) && len(missing) == 0, fmt.Sprintf("count=%d missing=%v", len(toolNames), missing))

	// 3. greet valid + invalid
	raw, _, _, err = doTool("greet", map[string]any{"name": "Ada"})
	if err != nil {
		rec("greet_valid", false, err.Error())
	} else {
		ve := validateWorkloadReply("greet", raw, manifest)
		rec("greet_valid", ve == nil, fmt.Sprintf("%v", ve))
	}
	for _, bad := range []struct {
		name string
		args map[string]any
	}{
		{"greet_missing_name", map[string]any{}},
		{"greet_int_name", map[string]any{"name": 123}},
	} {
		raw, _, _, err = doTool("greet", bad.args)
		rejected := false
		detail := ""
		if err != nil {
			detail = err.Error()
		} else {
			tr, e, derr := decodeToolResult(raw)
			if e != nil && e.Error != nil {
				rejected = true
				detail = fmt.Sprintf("rpc_error(%d): %s", e.Error.Code, e.Error.Message)
			} else if derr == nil && tr.IsError {
				rejected = true
				detail = "tool_isError"
			} else {
				detail = "ACCEPTED_UNEXPECTEDLY: " + string(raw)
			}
		}
		rec(bad.name, rejected, detail)
	}

	raw, _, _, err = doTool("greet", map[string]any{"name": "Zoë 🪁"})
	if err == nil {
		tr, _, derr := decodeToolResult(raw)
		rec("greet_utf8", derr == nil && !tr.IsError && len(tr.Content) == 1 && tr.Content[0].Text == "Hello, Zoë 🪁!", fmt.Sprintf("%v", derr))
	} else {
		rec("greet_utf8", false, err.Error())
	}

	// 4. search valid + defaults + no-match + strict invalid rejection
	raw, _, _, err = doTool("search", map[string]any{"query": "pascal"})
	rec("search_default_limit", err == nil && validateWorkloadReply("search", raw, manifest) == nil, fmt.Sprintf("err=%v", err))

	for _, tc := range []struct {
		name, query       string
		limit, all, count int
	}{
		{"search_limit_min", "pascal", 1, 64, 1},
		{"search_explicit_default", "pascal", 20, 64, 20},
		{"search_other_query", "stream", 20, 28, 20},
		{"search_explicit_limit_5", "pascal", 5, 64, 5},
		{"search_explicit_limit_200", "pascal", 200, 64, 64},
		{"search_no_match", "zzzz-no-match", 0, 0, 0},
	} {
		args := map[string]any{"query": tc.query}
		if tc.limit > 0 {
			args["limit"] = tc.limit
		}
		raw, _, _, err = doTool("search", args)
		if err != nil {
			rec(tc.name, false, err.Error())
			continue
		}
		tr, _, derr := decodeToolResult(raw)
		if derr != nil || tr.IsError {
			rec(tc.name, false, "error in valid search")
			continue
		}
		items, ok := tr.StructuredContent["items"].([]any)
		rec(tc.name, ok && tr.StructuredContent["total"] == float64(tc.all) && len(items) == tc.count, "")
	}

	badSearch := []struct {
		name string
		args map[string]any
	}{
		{"search_limit_0", map[string]any{"query": "pascal", "limit": 0}},
		{"search_limit_201", map[string]any{"query": "pascal", "limit": 201}},
		{"search_limit_string", map[string]any{"query": "pascal", "limit": "10"}},
		{"search_limit_float", map[string]any{"query": "pascal", "limit": 10.5}},
		{"search_limit_bool", map[string]any{"query": "pascal", "limit": true}},
		{"search_limit_null", map[string]any{"query": "pascal", "limit": nil}},
		{"search_missing_query", map[string]any{"limit": 10}},
		{"search_query_int", map[string]any{"query": 123}},
	}
	for _, bc := range badSearch {
		raw, _, _, err = doTool("search", bc.args)
		rejected := false
		detail := ""
		if err != nil {
			detail = err.Error()
		} else {
			tr, e, derr := decodeToolResult(raw)
			if e != nil && e.Error != nil {
				rejected = true
				detail = fmt.Sprintf("rpc_error(%d)", e.Error.Code)
			} else if derr == nil && tr.IsError {
				rejected = true
				detail = "tool_isError"
			} else {
				detail = "ACCEPTED_UNEXPECTEDLY: " + string(raw)
			}
		}
		rec(bc.name, rejected, detail)
	}

	// 5. Video clip_info cases + preloaded == precomputed == fs equality
	videoCases := []string{"sparse", "outside_frame", "dense", "missing_sidecar", "incomplete", "fixed_cursor", "no_clicks"}
	for _, kc := range videoCases {
		mp := filepath.Join(fixturesDir, "video", kc+".mp4")
		rPre, _, _, e1 := doTool("clip_info", map[string]any{"path": mp})
		rCmp, _, _, e2 := doTool("clip_info_precomputed", map[string]any{"path": mp})
		rFs, _, _, e3 := doTool("clip_info_fs", map[string]any{"path": mp})
		if e1 != nil || e2 != nil || e3 != nil {
			rec("video_"+kc, false, fmt.Sprintf("errs=%v,%v,%v", e1, e2, e3))
			continue
		}
		t1, _, d1 := decodeToolResult(rPre)
		t2, _, d2 := decodeToolResult(rCmp)
		t3, _, d3 := decodeToolResult(rFs)
		if d1 != nil || d2 != nil || d3 != nil || t1.IsError || t2.IsError || t3.IsError {
			rec("video_"+kc, false, fmt.Sprintf("decode errs=%v,%v,%v", d1, d2, d3))
			continue
		}
		b1, _ := json.Marshal(t1.StructuredContent)
		b2, _ := json.Marshal(t2.StructuredContent)
		b3, _ := json.Marshal(t3.StructuredContent)
		same := string(b1) == string(b2) && string(b1) == string(b3) &&
			t1.Content[0].Text == t2.Content[0].Text && t1.Content[0].Text == t3.Content[0].Text

		sc := t1.StructuredContent
		semOk := true
		switch kc {
		case "sparse":
			semOk = sc["raw"] == true && sc["can_draw_cursor"] == true && sc["can_zoom_on_click"] == true &&
				int(sc["clicks"].(float64)) == 1 && int(sc["usable_clicks"].(float64)) == 1 &&
				math.Abs(sc["max_sample_gap_seconds"].(float64)-3.5) < 1e-6 &&
				strings.Contains(t1.Content[0].Text, "Sample gap 3.5s exceeds 0.5s")
		case "outside_frame":
			semOk = int(sc["clicks"].(float64)) == 1 && sc["can_zoom_on_click"] == true &&
				int(sc["usable_clicks"].(float64)) == 0
		case "dense":
			semOk = int(sc["pointer_samples"].(float64)) == 600 && int(sc["clicks"].(float64)) == 12 &&
				int(sc["usable_clicks"].(float64)) == 8 && sc["finished"] == true &&
				int(sc["sidecar_skipped_lines"].(float64)) == 0
		case "missing_sidecar":
			semOk = sc["has_sidecar"] == false && sc["raw"] == false && sc["can_draw_cursor"] == false &&
				sc["can_zoom_on_click"] == false && len(sc["reason"].(string)) > 0
		case "incomplete":
			semOk = sc["finished"] == false && int(sc["sidecar_skipped_lines"].(float64)) == 3
		case "fixed_cursor":
			semOk = sc["raw"] == false && sc["can_draw_cursor"] == false &&
				sc["cursor_already_baked"] == true && sc["can_zoom_on_click"] == true
		case "no_clicks":
			semOk = sc["can_draw_cursor"] == true && sc["can_zoom_on_click"] == false &&
				int(sc["clicks"].(float64)) == 0
		}
		rec("video_"+kc, same && semOk, fmt.Sprintf("same=%v semOk=%v", same, semOk))
	}
	// Missing movie -> isError=true
	raw, _, _, err = doTool("clip_info", map[string]any{"path": filepath.Join(fixturesDir, "video", "does_not_exist.mp4")})
	if err == nil {
		tr, _, derr := decodeToolResult(raw)
		rec("video_missing_movie", derr == nil && tr.IsError && strings.Contains(tr.Content[0].Text, "no such file"), "")
	} else {
		rec("video_missing_movie", false, err.Error())
	}

	// 6. Snapshot screenshot(maxWidth=2000) -> click(1678,937) x2 + scale 1200 + native
	raw, _, _, err = doTool("screenshot", map[string]any{"maxWidth": 2000, "trace_id": "eq1"})
	rec("snapshot_shot_2000", err == nil && validateWorkloadReply("snapshot_medium", raw, manifest) == nil, fmt.Sprintf("err=%v", err))

	raw, _, _, err = doTool("click", map[string]any{"px": 1678, "py": 937, "trace_id": "eq1"})
	rec("snapshot_click1_2000", err == nil && validateWorkloadReply("snapshot_click_medium", raw, manifest) == nil, fmt.Sprintf("err=%v", err))

	raw, _, _, err = doTool("click", map[string]any{"px": 1678, "py": 937, "trace_id": "eq1"})
	rec("snapshot_click2_2000", err == nil && validateWorkloadReply("snapshot_click_medium", raw, manifest) == nil, fmt.Sprintf("err=%v", err))

	raw, _, _, err = doTool("screenshot", map[string]any{"maxWidth": 1200, "trace_id": "eq2"})
	rec("snapshot_shot_1200", err == nil && validateWorkloadReply("snapshot_small", raw, manifest) == nil, fmt.Sprintf("err=%v", err))

	for _, check := range []string{"snapshot_click_1200", "snapshot_click2_1200"} {
		raw, _, _, err = doTool("click", map[string]any{"px": 600, "py": 390, "trace_id": "eq2"})
		if err == nil {
			tr, _, derr := decodeToolResult(raw)
			ok := derr == nil && !tr.IsError && len(tr.Content) == 3 &&
				tr.Content[0].Text == "clicked at image (600, 390) -> native (1800, 1171)"
			if ok {
				dec, _ := base64.StdEncoding.DecodeString(tr.Content[1].Data)
				ok = sha256Hex(dec) == manifest.Snapshot["small_1200x779"].SHA256
			}
			rec(check, ok, "")
		} else {
			rec(check, false, err.Error())
		}

	}
	raw, _, _, err = doTool("screenshot", map[string]any{"trace_id": "eq3"})
	rec("snapshot_shot_native", err == nil && validateWorkloadReply("snapshot_large", raw, manifest) == nil, fmt.Sprintf("err=%v", err))

	raw, _, _, err = doTool("click", map[string]any{"px": 100, "py": 200, "trace_id": "eq3"})
	if err == nil {
		tr, _, derr := decodeToolResult(raw)
		ok := derr == nil && !tr.IsError && len(tr.Content) == 3 &&
			tr.Content[0].Text == "clicked at (100, 200)"
		if ok {
			dec, _ := base64.StdEncoding.DecodeString(tr.Content[1].Data)
			ok = sha256Hex(dec) == manifest.Snapshot["large_3600x2338"].SHA256
		}
		rec("snapshot_click_native", ok, "")
	} else {
		rec("snapshot_click_native", false, err.Error())
	}

	return checks
}

// ── Mode 2: Local Cold Startup (launch -> discover -> list -> first call) ───

type coldSample struct {
	Run              int     `json:"run"`
	LaunchDiscoverMs float64 `json:"launch_discover_ms"`
	ListMs           float64 `json:"list_ms"`
	FirstCallMs      float64 `json:"first_call_ms"`
	TotalTTFRMs      float64 `json:"total_ttfr_ms"`
	IdleRSSKB        int64   `json:"idle_rss_kb"`
	PeakRSSKB        int64   `json:"peak_rss_kb"`
	Procs            int     `json:"procs"`
	OK               bool    `json:"ok"`
	Error            string  `json:"error,omitempty"`
}

func runLocalCold(cmdArgs []string, workload, fixturesDir string, manifest *fixtureManifest, reps int) map[string]any {
	samples := make([]coldSample, 0, reps)
	var discNs, listNs, callNs, totalNs []int64
	var idleRSS, peakRSS []int64
	okCount, errCount := 0, 0

	for r := 0; r < reps; r++ {
		cs := coldSample{Run: r + 1}
		t0 := time.Now()
		sess, err := startStdio(cmdArgs)
		if err != nil {
			cs.Error = err.Error()
			errCount++
			samples = append(samples, cs)
			continue
		}

		// 1. server/discover (zero /proc scanning inside the timed cold-start window)
		rawDisc, err := sess.call(buildRPC(1, "server/discover", nil), 30*time.Second)
		tDisc := time.Now()
		if err != nil {
			cs.Error = "discover: " + err.Error()
			sess.close()
			errCount++
			samples = append(samples, cs)
			continue
		}

		// 2. tools/list
		tList0 := time.Now()
		rawList, err := sess.call(buildRPC(2, "tools/list", nil), 30*time.Second)
		tList1 := time.Now()
		if err != nil {
			cs.Error = "list: " + err.Error()
			sess.close()
			errCount++
			samples = append(samples, cs)
			continue
		}

		// 3. first verified call
		req := payloadForWorkload(3, workload, fixturesDir, "cold")
		tCall0 := time.Now()
		rawCall, err := sess.call(req, 30*time.Second)
		tCall1 := time.Now()
		if err != nil {
			cs.Error = "call: " + err.Error()
			sess.close()
			errCount++
			samples = append(samples, cs)
			continue
		}
		afterStats := processUsage(sess.cmd.Process.Pid)
		sess.close()
		afterStats.PeakRSSKB = peakAtExit(sess)

		// Validate AFTER stopping all timers
		mode := slices.Index(cmdArgs, "--mode")
		minimal := mode >= 0 && mode+1 < len(cmdArgs) && cmdArgs[mode+1] == "greet"
		if err := checkHandshake(rawDisc, rawList, minimal); err != nil {
			cs.Error = err.Error()
			errCount++
			samples = append(samples, cs)
			continue
		}
		if verr := validateWorkloadReply(workload, rawCall, manifest, 3); verr != nil {
			cs.Error = "validate: " + verr.Error()
			errCount++
			samples = append(samples, cs)
			continue
		}

		d1 := tDisc.Sub(t0).Nanoseconds()
		d2 := tList1.Sub(tList0).Nanoseconds()
		d3 := tCall1.Sub(tCall0).Nanoseconds()
		dt := tCall1.Sub(t0).Nanoseconds()

		cs.LaunchDiscoverMs = float64(d1) / 1e6
		cs.ListMs = float64(d2) / 1e6
		cs.FirstCallMs = float64(d3) / 1e6
		cs.TotalTTFRMs = float64(dt) / 1e6
		cs.IdleRSSKB = afterStats.RSSKB
		cs.PeakRSSKB = afterStats.PeakRSSKB
		if cs.PeakRSSKB < afterStats.RSSKB {
			cs.PeakRSSKB = afterStats.RSSKB
		}
		cs.Procs = afterStats.Procs
		cs.OK = true
		okCount++

		discNs = append(discNs, d1)
		listNs = append(listNs, d2)
		callNs = append(callNs, d3)
		totalNs = append(totalNs, dt)
		idleRSS = append(idleRSS, cs.IdleRSSKB)
		peakRSS = append(peakRSS, cs.PeakRSSKB)
		samples = append(samples, cs)
	}

	sort.Slice(idleRSS, func(i, j int) bool { return idleRSS[i] < idleRSS[j] })
	sort.Slice(peakRSS, func(i, j int) bool { return peakRSS[i] < peakRSS[j] })
	med := func(a []int64) int64 {
		if len(a) == 0 {
			return 0
		}
		return a[len(a)/2]
	}

	return map[string]any{
		"mode":            "local-cold",
		"workload":        workload,
		"reps":            reps,
		"ok":              okCount,
		"errors":          errCount,
		"launch_discover": summarizeNs(discNs),
		"list":            summarizeNs(listNs),
		"first_call":      summarizeNs(callNs),
		"total_ttfr":      summarizeNs(totalNs),
		"idle_rss_med_kb": med(idleRSS),
		"peak_rss_med_kb": med(peakRSS),
		"samples":         samples,
	}
}

// ── Mode 3: Local Warm Stdio Calls (one process) ─────────────────────────────

// Keep the three dependent actions together on the same simulated desktop.
// Record each wire round trip, and stop before verifying the three full replies.
func localImageTrace(sess *stdioSession, fixturesDir string, manifest *fixtureManifest, warmup, iters int, idle procStats) map[string]any {
	samples := make([]int64, 0, iters)
	parts := make([][3]int64, 0, iters)
	work := []string{"snapshot_medium", "snapshot_click_medium", "snapshot_click_medium"}
	nerrors := 0
	lastErr := ""
	var start time.Time
	for i := 0; i < iters+warmup; i++ {
		if i == warmup {
			start = time.Now()
		}
		var req, resp [3][]byte
		var delta [3]int64
		id := int64(10 + 3*i)
		key := fmt.Sprintf("trace-%d", i)
		for j, w := range work {
			req[j] = payloadForWorkload(id+int64(j), w, fixturesDir, key)
		}
		begin := time.Now()
		prev := begin
		var err error
		for j := range req {
			resp[j], err = sess.call(req[j], 30*time.Second)
			now := time.Now()
			delta[j] = now.Sub(prev).Nanoseconds()
			prev = now
			if err != nil {
				break
			}
		}
		if err == nil {
			for j, w := range work {
				if err = validateWorkloadReply(w, resp[j], manifest, id+int64(j)); err != nil {
					break
				}
			}
		}
		if err != nil {
			if i < warmup {
				return map[string]any{"error": err.Error(), "phase": "trace warmup"}
			}
			nerrors++
			lastErr = err.Error()
			break
		}
		if i >= warmup {
			samples = append(samples, prev.Sub(begin).Nanoseconds())
			parts = append(parts, delta)
		}
	}
	elapsed := time.Since(start).Seconds()
	after := processUsage(sess.cmd.Process.Pid)
	return map[string]any{
		"mode": "local-warm", "workload": "snapshot_trace", "warmup": warmup, "iters": iters,
		"attempts": len(samples) + nerrors, "aborted": iters - len(samples) - nerrors,
		"ok": len(samples), "errors": nerrors, "last_error": lastErr, "sequences_per_second": float64(len(samples)) / elapsed,
		"latency": summarizeNs(samples), "idle_rss_kb": idle.RSSKB, "after_rss_kb": after.RSSKB,
		"peak_rss_kb": after.PeakRSSKB, "procs": after.Procs, "raw_ns": samples, "component_ns": parts,
	}
}

func peakAtExit(s *stdioSession) int64 {
	return s.cmd.ProcessState.SysUsage().(*syscall.Rusage).Maxrss / maxRSSUnit
}

func runLocalWarm(cmdArgs []string, workload, fixturesDir string, manifest *fixtureManifest, warmup, iters int) (output map[string]any) {
	sess, err := startStdio(cmdArgs)
	if err != nil {
		return map[string]any{"mode": "local-warm", "error": err.Error()}
	}
	defer func() {
		sess.close()
		if output != nil {
			output["peak_rss_kb"] = peakAtExit(sess)
		}
	}()

	disc, err := sess.call(buildRPC(1, "server/discover", nil), 30*time.Second)
	if err != nil {
		return map[string]any{"mode": "local-warm", "error": "discover: " + err.Error()}
	}
	list, err := sess.call(buildRPC(2, "tools/list", nil), 30*time.Second)
	if err != nil {
		return map[string]any{"mode": "local-warm", "error": "list: " + err.Error()}
	}
	if err := checkHandshake(disc, list, false); err != nil {
		return map[string]any{"error": err.Error()}
	}
	idleStats := processUsage(sess.cmd.Process.Pid)

	if workload == "snapshot_trace" {
		return localImageTrace(sess, fixturesDir, manifest, warmup, iters, idleStats)
	}
	// If testing click, prime image space with screenshot(maxWidth=2000) first
	if workload == "snapshot_click_medium" {
		prime, err := sess.call(payloadForWorkload(3, "snapshot_medium", fixturesDir, "warm"), 30*time.Second)
		if err == nil {
			err = validateWorkloadReply("snapshot_medium", prime, manifest, 3)
		}
		if err != nil {
			return map[string]any{"mode": "local-warm", "error": "prime shot: " + err.Error()}
		}
	}

	var id int64 = 10
	for i := 0; i < warmup; i++ {
		id++
		raw, err := sess.call(payloadForWorkload(id, workload, fixturesDir, "warm"), 30*time.Second)
		if err != nil {
			return map[string]any{"mode": "local-warm", "error": fmt.Sprintf("warmup %d: %v", i, err)}
		}
		if verr := validateWorkloadReply(workload, raw, manifest, id); verr != nil {
			return map[string]any{"mode": "local-warm", "error": fmt.Sprintf("warmup %d validate: %v", i, verr)}
		}
	}

	latsNs := make([]int64, 0, iters)
	okCount, errCount := 0, 0
	var lastErr string
	tBatch0 := time.Now()
	for i := 0; i < iters; i++ {
		id++
		req := payloadForWorkload(id, workload, fixturesDir, "warm")
		t0 := time.Now()
		raw, err := sess.call(req, 30*time.Second)
		dt := time.Since(t0).Nanoseconds()
		if err != nil {
			errCount++
			lastErr = err.Error()
			break
		}
		if verr := validateWorkloadReply(workload, raw, manifest, id); verr != nil {
			errCount++
			lastErr = verr.Error()
			break
		}
		okCount++
		latsNs = append(latsNs, dt)
	}
	batchSec := time.Since(tBatch0).Seconds()
	afterStats := processUsage(sess.cmd.Process.Pid)

	return map[string]any{
		"mode":       "local-warm",
		"workload":   workload,
		"warmup":     warmup,
		"iters":      iters,
		"ok":         okCount,
		"errors":     errCount,
		"last_error": lastErr, "attempts": okCount + errCount, "aborted": iters - okCount - errCount,
		"rps":          float64(okCount) / batchSec,
		"latency":      summarizeNs(latsNs),
		"idle_rss_kb":  idleStats.RSSKB,
		"after_rss_kb": afterStats.RSSKB,
		"peak_rss_kb":  afterStats.PeakRSSKB,
		"procs":        afterStats.Procs,
		"raw_ns":       latsNs,
	}
}

// ── Mode 4: HTTP Ramp-to-Saturation & Matched Offered Rate ──────────────────

// A failed connection has an elapsed time and no tool result. Keep it
// out of success percentiles and include it in attempts and drain time.
type requestTimeout struct {
	ID      int64 `json:"id"`
	Service int64 `json:"service_ns"`
	Lag     int64 `json:"lag_ns"`
}

func isTimeout(err error) bool {
	var networkError net.Error
	return errors.As(err, &networkError) && networkError.Timeout()
}

func phaseSummary(ok, failed int64, kinds map[string]int, stalls []requestTimeout) map[string]any {
	return map[string]any{"ok": ok, "errors": failed, "error_types": kinds, "timeout_samples": stalls}
}

func runHTTPRamp(url string, serverPID int, workload, fixturesDir string, manifest *fixtureManifest, fresh bool, concurrency int, warmup, iters int) map[string]any {
	client := newHTTPClient(fresh, concurrency, 30*time.Second)
	defer client.CloseIdleConnections()

	// Prime trace for click workload
	if workload == "snapshot_click_medium" {
		for w := 0; w < concurrency; w++ {
			tid := fmt.Sprintf("w%d", w)
			code, ct, body, err := httpCall(client, url, payloadForWorkload(1, "snapshot_medium", fixturesDir, tid), "tools/call", "screenshot", fresh)
			if err != nil || code != 200 {
				return map[string]any{"error": fmt.Sprintf("prime failed: code=%d err=%v", code, err)}
			}
			raw, err := extractJSONFromHTTP(ct, body)
			if err != nil || validateWorkloadReply("snapshot_medium", raw, manifest, 1) != nil {
				return map[string]any{"error": "invalid priming response"}
			}
		}
	}

	tName := toolNameForWorkload(workload)
	var stalls []requestTimeout
	runPhase := func(count int, record bool) ([]int64, int64, int64, map[string]int, string, float64, procStats, procStats, float64) {

		var wg sync.WaitGroup
		var okCnt, errCnt int64
		var idSeq int64 = 100
		var mu sync.Mutex
		var allLats []int64
		errTypes := map[string]int{}
		var sampleCT string

		beforeProc := processUsage(serverPID)
		beforeDrvCPU := driverCPUTimeSeconds()
		tStart := time.Now()
		for w := 0; w < concurrency; w++ {
			wg.Add(1)
			go func(workerID int) {
				defer wg.Done()
				tid := fmt.Sprintf("w%d", workerID)
				localLats := make([]int64, 0, 2048)
				localErrs := map[string]int{}
				var localCT string
				for {
					id := atomic.AddInt64(&idSeq, 1)
					if id-100 > int64(count) {
						break
					}
					payload := payloadForWorkload(id, workload, fixturesDir, tid)
					t0 := time.Now()
					code, ct, body, err := httpCall(client, url, payload, "tools/call", tName, fresh)
					dt := time.Since(t0).Nanoseconds()
					if err != nil {
						atomic.AddInt64(&errCnt, 1)
						if isTimeout(err) {
							localErrs["timeout"]++
							mu.Lock()
							stalls = append(stalls, requestTimeout{ID: id, Service: dt})
							mu.Unlock()
						} else {
							localErrs["transport:"+err.Error()]++
						}
						continue
					}
					if localCT == "" {
						localCT = ct
					}
					if code != 200 {
						atomic.AddInt64(&errCnt, 1)
						localErrs[fmt.Sprintf("http_%d", code)]++
						continue
					}
					raw, perr := extractJSONFromHTTP(ct, body)
					if perr != nil {
						atomic.AddInt64(&errCnt, 1)
						localErrs["sse_parse"]++
						continue
					}
					if verr := validateWorkloadReply(workload, raw, manifest, id); verr != nil {
						atomic.AddInt64(&errCnt, 1)
						localErrs["validate:"+verr.Error()]++
						continue
					}
					atomic.AddInt64(&okCnt, 1)
					if record {
						localLats = append(localLats, dt)
					}
				}
				mu.Lock()
				if record {
					allLats = append(allLats, localLats...)
				}
				for k, v := range localErrs {
					errTypes[k] += v
				}
				if sampleCT == "" && localCT != "" {
					sampleCT = localCT
				}
				mu.Unlock()
			}(w)
		}
		wg.Wait()
		wall := time.Since(tStart).Seconds()
		afterProc := processUsage(serverPID)
		drvCPU := driverCPUTimeSeconds() - beforeDrvCPU
		return allLats, okCnt, errCnt, errTypes, sampleCT, wall, beforeProc, afterProc, drvCPU
	}

	var warm map[string]any
	if warmup > 0 {
		_, good, n, why, _, _, _, _, _ := runPhase(warmup, false)
		warm = phaseSummary(good, n, why, stalls)
		if good == 0 || int64(why["timeout"]) != n {
			return map[string]any{"error": "ramp warmup failed", "warmup": warm}
		}
		stalls = nil
	}
	tries.Store(0)
	reused.Store(0)
	lats, okCnt, errCnt, errTypes, ct, wall, p0, p1, drvCPU := runPhase(iters, true)
	srvCPUSec := float64(p1.CPUTicks-p0.CPUTicks) / 100.0 // USER_HZ=100 on x86_64 Linux

	return map[string]any{
		"timeout_samples": stalls, "warmup": warm, "acquisitions": tries.Load(), "reused": reused.Load(),
		"mode":           "http-ramp",
		"workload":       workload,
		"conn_mode":      map[bool]string{true: "fresh", false: "default"}[fresh],
		"concurrency":    concurrency,
		"duration_s":     wall,
		"ok":             okCnt,
		"errors":         errCnt,
		"error_types":    errTypes,
		"content_type":   ct,
		"rps":            float64(okCnt) / wall,
		"latency":        summarizeNs(lats),
		"server_rss_kb":  p1.RSSKB,
		"server_peak_kb": p1.PeakRSSKB,
		"server_cpu_pct": (srvCPUSec / wall) * 100.0,
		"driver_cpu_pct": (drvCPU / wall) * 100.0,
		"raw_ns":         lats, "idle_rss_kb": p0.RSSKB, "tree_size": p1.Procs,
	}
}

func runHTTPRate(url string, serverPID int, workload, fixturesDir string, manifest *fixtureManifest, fresh bool, targetRPS float64, maxInflight int, warmupSec, durSec float64) map[string]any {
	client := newHTTPClient(fresh, maxInflight, 30*time.Second)
	defer client.CloseIdleConnections()

	if workload == "snapshot_click_medium" {
		code, ct, body, err := httpCall(client, url, payloadForWorkload(1, "snapshot_medium", fixturesDir, "rate"), "tools/call", "screenshot", fresh)
		if err != nil || code != 200 {
			return map[string]any{"error": fmt.Sprintf("prime failed: code=%d err=%v", code, err)}
		}
		raw, err := extractJSONFromHTTP(ct, body)
		if err != nil || validateWorkloadReply("snapshot_medium", raw, manifest, 1) != nil {
			return map[string]any{"error": "invalid priming response"}
		}
	}
	tName := toolNameForWorkload(workload)
	var stalls []requestTimeout
	runFixedRate := func(sec float64, record bool) ([]int64, []int64, []int64, int64, int64, map[string]int, string, float64, procStats, procStats, float64) {
		totalReqs := int(math.Round(targetRPS * sec))
		if totalReqs < 1 {
			totalReqs = 1
		}
		interval := time.Duration(float64(time.Second) / targetRPS)
		sem := make(chan struct{}, maxInflight)
		var wg sync.WaitGroup
		var okCnt, errCnt int64
		var mu sync.Mutex
		var schedLats, svcLats, lagLats []int64
		errTypes := map[string]int{}
		var sampleCT string

		beforeProc := processUsage(serverPID)
		beforeDrvCPU := driverCPUTimeSeconds()
		tStart := time.Now()

		for i := 0; i < totalReqs; i++ {
			scheduled := tStart.Add(time.Duration(i) * interval)
			if wait := time.Until(scheduled); wait > 0 {
				time.Sleep(wait)
			}
			sem <- struct{}{}
			wg.Add(1)
			go func(reqIdx int, schedTime time.Time) {
				defer func() {
					<-sem
					wg.Done()
				}()
				id := int64(reqIdx + 1000)
				payload := payloadForWorkload(id, workload, fixturesDir, "rate")
				sendTime := time.Now()
				lag := sendTime.Sub(schedTime).Nanoseconds()
				code, ct, body, err := httpCall(client, url, payload, "tools/call", tName, fresh)
				doneTime := time.Now()
				svcNs := doneTime.Sub(sendTime).Nanoseconds()
				schedNs := doneTime.Sub(schedTime).Nanoseconds()

				if err != nil {
					atomic.AddInt64(&errCnt, 1)
					mu.Lock()
					if isTimeout(err) {
						errTypes["timeout"]++
						stalls = append(stalls, requestTimeout{ID: id, Service: svcNs, Lag: lag})
					} else {
						errTypes["transport:"+err.Error()]++
					}
					mu.Unlock()
					return
				}
				if code != 200 {
					atomic.AddInt64(&errCnt, 1)
					mu.Lock()
					errTypes[fmt.Sprintf("http_%d", code)]++
					mu.Unlock()
					return
				}
				raw, perr := extractJSONFromHTTP(ct, body)
				if perr != nil {
					atomic.AddInt64(&errCnt, 1)
					mu.Lock()
					errTypes["sse_parse"]++
					mu.Unlock()
					return
				}
				if verr := validateWorkloadReply(workload, raw, manifest, id); verr != nil {
					atomic.AddInt64(&errCnt, 1)
					mu.Lock()
					errTypes["validate:"+verr.Error()]++
					mu.Unlock()
					return
				}
				atomic.AddInt64(&okCnt, 1)
				if record {
					mu.Lock()
					if sampleCT == "" {
						sampleCT = ct
					}
					schedLats = append(schedLats, schedNs)
					svcLats = append(svcLats, svcNs)
					lagLats = append(lagLats, lag)
					mu.Unlock()
				}
			}(i, scheduled)
		}
		wg.Wait()
		wall := time.Since(tStart).Seconds()
		afterProc := processUsage(serverPID)
		drvCPU := driverCPUTimeSeconds() - beforeDrvCPU
		return schedLats, svcLats, lagLats, okCnt, errCnt, errTypes, sampleCT, wall, beforeProc, afterProc, drvCPU
	}

	var warm map[string]any
	if warmupSec > 0 {
		_, _, _, good, n, why, _, _, _, _, _ := runFixedRate(warmupSec, false)
		warm = phaseSummary(good, n, why, stalls)
		if good == 0 || int64(why["timeout"]) != n {
			return map[string]any{"error": "rate warmup failed", "warmup": warm}
		}
		stalls = nil
	}
	tries.Store(0)
	reused.Store(0)
	schedLats, svcLats, lagLats, okCnt, errCnt, errTypes, ct, wall, p0, p1, drvCPU := runFixedRate(durSec, true)
	srvCPUSec := float64(p1.CPUTicks-p0.CPUTicks) / 100.0

	return map[string]any{
		"timeout_samples": stalls, "warmup": warm, "acquisitions": tries.Load(), "reused": reused.Load(),
		"mode":              "http-rate",
		"workload":          workload,
		"conn_mode":         map[bool]string{true: "fresh", false: "default"}[fresh],
		"target_rps":        targetRPS,
		"max_inflight":      maxInflight,
		"duration_s":        wall,
		"achieved_rps":      float64(okCnt) / wall,
		"ok":                okCnt,
		"errors":            errCnt,
		"error_types":       errTypes,
		"content_type":      ct,
		"scheduled_latency": summarizeNs(schedLats),
		"service_latency":   summarizeNs(svcLats),
		"scheduler_lag":     summarizeNs(lagLats), "raw_schedule_ns": schedLats, "raw_service_ns": svcLats, "raw_lag_ns": lagLats, "idle_rss_kb": p0.RSSKB, "tree_size": p1.Procs,
		"server_rss_kb":  p1.RSSKB,
		"server_peak_kb": p1.PeakRSSKB,
		"server_cpu_pct": (srvCPUSec / wall) * 100.0,
		"driver_cpu_pct": (drvCPU / wall) * 100.0,
	}
}

func main() {
	mode := flag.String("mode", "verify", "verify|local-cold|local-warm|http-ramp|http-rate")
	workload := flag.String("workload", "greet", "workload name")
	fixturesDir := flag.String("fixtures", "", "fixtures directory")
	httpURL := flag.String("url", "", "HTTP endpoint URL")
	serverPID := flag.Int("server-pid", 0, "server PID for /proc sampling")
	connMode := flag.String("conn-mode", "default", "default|fresh")
	reps := flag.Int("reps", 15, "repetitions for local-cold")
	warmup := flag.Int("warmup", 20, "warmup calls for local-warm and http-ramp")
	iters := flag.Int("iters", 200, "timed calls for local-warm and http-ramp")
	concurrency := flag.Int("concurrency", 16, "HTTP ramp concurrency")
	targetRPS := flag.Float64("target-rps", 200, "matched offered rate RPS")
	maxInflight := flag.Int("max-inflight", 128, "max inflight requests for http-rate")
	warmupSec := flag.Float64("warmup-sec", 1.5, "HTTP warmup seconds")
	durSec := flag.Float64("dur-sec", 5.0, "HTTP measurement seconds")
	httpPort := flag.Int("http-port", 0, "port for verify mode HTTP test")
	oracle := flag.String("oracle", "", "optional validated reference file")
	flag.Parse()
	if *oracle != "" {
		data, err := os.ReadFile(*oracle)
		if err != nil {
			panic(err)
		}
		if err = json.Unmarshal(data, &expected); err != nil || len(expected) == 0 {
			panic("invalid oracle")
		}
	}

	cmdArgs := flag.Args()
	var manifest fixtureManifest
	if *fixturesDir != "" {
		b, err := os.ReadFile(filepath.Join(*fixturesDir, "manifest.json"))
		if err != nil {
			fmt.Fprintf(os.Stderr, "read manifest: %v\n", err)
			os.Exit(2)
		}
		if err := json.Unmarshal(b, &manifest); err != nil {
			fmt.Fprintf(os.Stderr, "parse manifest: %v\n", err)
			os.Exit(2)
		}
	}

	var out any
	switch *mode {
	case "verify":
		allChecks := []checkResult{}
		// 1. stdio verification
		if len(cmdArgs) > 0 {
			sess, err := startStdio(cmdArgs)
			if err != nil {
				allChecks = append(allChecks, checkResult{Name: "stdio:start", Pass: false, Detail: err.Error()})
			} else {
				ch := runVerifyTransport("stdio", func(req []byte, method, toolName string) ([]byte, string, int, error) {
					b, e := sess.call(req, 30*time.Second)
					return b, "application/json", 200, e
				}, *fixturesDir, &manifest)
				allChecks = append(allChecks, ch...)
				sess.close()
			}
		}
		// 2. HTTP verification
		if *httpURL != "" {
			if err := waitHTTPReady(*httpURL, 15*time.Second); err != nil {
				allChecks = append(allChecks, checkResult{Name: "http:ready", Pass: false, Detail: err.Error()})
			} else {
				client := newHTTPClient(false, 4, 30*time.Second)
				ch := runVerifyTransport("http", func(req []byte, method, toolName string) ([]byte, string, int, error) {
					code, ct, body, err := httpCall(client, *httpURL, req, method, toolName, false)
					if err != nil {
						return nil, ct, code, err
					}
					raw, perr := extractJSONFromHTTP(ct, body)
					if perr != nil {
						return body, ct, code, perr
					}
					return raw, ct, code, nil
				}, *fixturesDir, &manifest)
				allChecks = append(allChecks, ch...)
				client.CloseIdleConnections()
			}
		}
		passed, failed := 0, 0
		for _, c := range allChecks {
			if c.Pass {
				passed++
			} else {
				failed++
			}
		}
		_ = *httpPort
		out = map[string]any{
			"mode":   "verify",
			"passed": passed,
			"failed": failed,
			"checks": allChecks, "observations": records,
		}
	case "local-cold":
		out = runLocalCold(cmdArgs, *workload, *fixturesDir, &manifest, *reps)
	case "local-warm":
		out = runLocalWarm(cmdArgs, *workload, *fixturesDir, &manifest, *warmup, *iters)
	case "http-ramp":
		out = runHTTPRamp(*httpURL, *serverPID, *workload, *fixturesDir, &manifest, *connMode == "fresh", *concurrency, *warmup, *iters)
	case "http-rate":
		out = runHTTPRate(*httpURL, *serverPID, *workload, *fixturesDir, &manifest, *connMode == "fresh", *targetRPS, *maxInflight, *warmupSec, *durSec)
	default:
		fmt.Fprintf(os.Stderr, "unknown mode: %s\n", *mode)
		os.Exit(2)
	}

	b, _ := json.MarshalIndent(out, "", "  ")
	fmt.Println(string(b))
}
