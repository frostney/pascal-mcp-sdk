package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

// Protocol revision 2026-07-28, reviewed against the transport and cancellation
// chapters at modelcontextprotocol.io on 2026-12-21. Read an event only when its
// complete SSE frame arrives. Headers, comments and empty priming frames do not count.
const version = "2026-07-28"

type obj = map[string]any

var seq atomic.Int64

type probe struct {
	url    string
	client *http.Client
	start  time.Time
	exits  <-chan exitMarker
}

func (p *probe) request(method, tool string, args obj) (*http.Request, int64) {
	id := seq.Add(1)
	meta := obj{"io.modelcontextprotocol/protocolVersion": version, "io.modelcontextprotocol/clientCapabilities": obj{}}
	params := obj{"_meta": meta}
	if tool != "" {
		params["name"] = tool
		params["arguments"] = args
	}
	if tool == "progress" {
		meta["progressToken"] = token(id)
	}
	body, err := json.Marshal(obj{"jsonrpc": "2.0", "id": id, "method": method, "params": params})
	if err != nil {
		panic(err)
	}
	req, err := http.NewRequest("POST", p.url, bytes.NewReader(body))
	if err != nil {
		panic(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	req.Header.Set("Mcp-Method", method)
	req.Header.Set("MCP-Protocol-Version", version)
	if tool != "" {
		req.Header.Set("Mcp-Name", tool)
	}
	req.Close = true
	return req, id
}

func token(id int64) string { return "t-" + strconv.FormatInt(id, 10) }

type envelope struct {
	RPC    string          `json:"jsonrpc"`
	ID     *int64          `json:"id"`
	Method string          `json:"method"`
	Error  json.RawMessage `json:"error"`
	Params struct {
		Token    string  `json:"progressToken"`
		Progress float64 `json:"progress"`
		Total    float64 `json:"total"`
		Message  string  `json:"message"`
	} `json:"params"`
	Result *struct {
		Tools []struct {
			Name  string `json:"name"`
			Input struct {
				Type       string   `json:"type"`
				Required   []string `json:"required"`
				Properties map[string]struct {
					Type string `json:"type"`
				} `json:"properties"`
			} `json:"inputSchema"`
		} `json:"tools"`
		Supported []string                      `json:"supportedVersions"`
		IsError   bool                          `json:"isError"`
		Content   []struct{ Type, Text string } `json:"content"`
	} `json:"result"`
}

// Support CRLF, LF and standalone CR per the event-stream grammar, including
// a CRLF split between TCP packets, without waiting for a byte after a lone CR.
func splitLine(data []byte, atEOF bool) (advance int, line []byte, err error) {
	for i, b := range data {
		if b == '\n' || b == '\r' {
			return i + 1, data[:i+1], nil
		}
	}
	if atEOF && len(data) > 0 {
		return len(data), data, nil
	}
	return 0, nil, nil
}

func events(body io.Reader, visit func([]byte, time.Time) error) error {
	scan := bufio.NewScanner(body)
	scan.Buffer(make([]byte, 4096), 1<<20)
	scan.Split(splitLine)
	var buf bytes.Buffer
	var cr, seen bool
	for scan.Scan() {
		raw := scan.Bytes()
		if cr && len(raw) == 1 && raw[0] == '\n' {
			cr = false
			continue
		}
		cr = raw[len(raw)-1] == '\r'
		if !cr && raw[len(raw)-1] != '\n' {
			return errors.New("incomplete SSE line")
		}
		line := raw[:len(raw)-1]
		if !seen {
			line = bytes.TrimPrefix(line, []byte{239, 187, 191})
			seen = true
		}
		if len(line) == 0 {
			b := bytes.TrimSpace(buf.Bytes())
			if len(b) != 0 {
				if err := visit(b, time.Now()); err != nil {
					return err
				}
			}
			buf.Reset()
			continue
		}
		key, field, _ := bytes.Cut(line, []byte(":"))
		if string(key) != "data" {
			continue
		}
		field = bytes.TrimPrefix(field, []byte(" "))
		if buf.Len()+len(field) > 1<<20 {
			return errors.New("frame too large")
		}
		buf.Write(field)
		buf.WriteByte('\n')
	}
	if err := scan.Err(); err != nil {
		return err
	}
	if buf.Len() != 0 {
		return errors.New("missing SSE frame delimiter")
	}
	return nil
}

type sample struct {
	ID       int64   `json:"id"`
	Start    int64   `json:"start_ns"`
	Schedule int64   `json:"scheduled_ns,omitempty"`
	Events   []int64 `json:"event_ns,omitempty"`
	End      int64   `json:"end_ns"`
	Closed   int64   `json:"closed_ns,omitempty"`
	Outcome  string  `json:"exit,omitempty"`
}

type call struct {
	method, tool        string
	count, pause, trial int
	started             chan<- struct{}
}

func (c call) args() obj {
	if c.tool == "progress" {
		return obj{"count": c.count, "pause": c.pause, "trial": c.trial}
	}
	if c.tool == "greet" {
		return obj{"name": "Ada"}
	}
	return nil
}

func checkResult(c call, r envelope) error {
	if r.Result == nil || r.Result.IsError || r.Method != "" {
		return fmt.Errorf("missing or unsuccessful %s result", c.tool)
	}
	switch c.method {
	case "server/discover":
		for _, v := range r.Result.Supported {
			if v == version {
				return nil
			}
		}
		return errors.New("version missing")
	case "tools/list":
		specs := map[string]map[string]string{"progress": {"count": "integer", "pause": "integer", "trial": "integer"}, "greet": {"name": "string"}}
		if len(r.Result.Tools) != len(specs) {
			return errors.New("unexpected tool count")
		}
		for _, tool := range r.Result.Tools {
			spec, ok := specs[tool.Name]
			if !ok || tool.Input.Type != "object" || len(tool.Input.Required) != len(spec) || len(tool.Input.Properties) != len(spec) {
				return fmt.Errorf("unexpected schema: %s", tool.Name)
			}
			for _, key := range tool.Input.Required {
				if kind, ok := spec[key]; !ok || tool.Input.Properties[key].Type != kind {
					return fmt.Errorf("bad field %s.%s", tool.Name, key)
				}
				delete(spec, key)
			}
			delete(specs, tool.Name)
		}
		return nil
	case "tools/call":
		want := "done"
		if c.tool == "greet" {
			want = "Hello, Ada!"
		}
		a := r.Result.Content
		if len(a) != 1 || a[0].Type != "text" || a[0].Text != want {
			return fmt.Errorf("unexpected %s reply %v", c.tool, a)
		}
		return nil
	}
	return errors.New("unexpected method")
}

var closeEarly = errors.New("close after progress")

func (p *probe) do(c call) (sample, error) {
	if c.method == "" {
		c.method = "tools/call"
	}
	req, id := p.request(c.method, c.tool, c.args())
	s := sample{ID: id, Events: make([]int64, 0, c.count)}
	start := time.Now()
	s.Start = start.Sub(p.start).Nanoseconds()
	resp, err := p.client.Do(req)
	if err != nil {
		return s, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 480))
		return s, fmt.Errorf("HTTP %d: %s", resp.StatusCode, b)
	}
	ct, _, err := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if err != nil {
		return s, err
	}
	var final bool
	visit := func(raw []byte, arrival time.Time) error {
		elapsed := arrival.Sub(start).Nanoseconds()
		if final {
			return errors.New("data after final reply")
		}
		var m envelope
		if err := json.Unmarshal(raw, &m); err != nil {
			return fmt.Errorf("invalid event: %w", err)
		}
		if m.RPC != "2.0" || m.Error != nil {
			return fmt.Errorf("RPC failure: %.350s", raw)
		}
		if m.Method == "notifications/progress" {
			if c.tool != "progress" || m.ID != nil || m.Result != nil || len(s.Events) >= c.count || m.Params.Token != token(id) || m.Params.Progress != float64(len(s.Events)+1) || m.Params.Total != float64(c.count) || m.Params.Message != "tick" {
				return fmt.Errorf("unexpected progress for %d at %d: %.350s", id, len(s.Events)+1, raw)
			}
			s.Events = append(s.Events, elapsed)
			if len(s.Events) == 1 && c.started != nil {
				c.started <- struct{}{}
			}
			if c.trial > 0 && len(s.Events) == 3 {
				return closeEarly
			}
			return nil
		}
		if m.ID == nil || *m.ID != id || len(s.Events) != c.count || c.trial != 0 {
			return fmt.Errorf("wrong ID or progress count: %d/%d for %d: %.320s", len(s.Events), c.count, id, raw)
		}
		if err := checkResult(c, m); err != nil {
			return fmt.Errorf("%v: %.280s", err, raw)
		}
		final = true
		s.End = elapsed
		return nil
	}
	switch ct {
	case "text/event-stream":
		err = events(resp.Body, visit)
	case "application/json":
		b, e := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
		if e != nil {
			return s, e
		}
		if c.tool == "progress" {
			return s, fmt.Errorf("progress returned JSON: %.300s", b)
		}
		err = visit(b, time.Now())
	default:
		return s, fmt.Errorf("content type %s", ct)
	}
	if err == closeEarly {
		closeAt := time.Now()
		s.Closed = closeAt.Sub(start).Nanoseconds()
		if e := resp.Body.Close(); e != nil {
			return s, e
		}
		select {
		case marker, ok := <-p.exits:
			if !ok || marker.id != c.trial || !strings.HasPrefix(marker.line, "exit ") || marker.at.Before(closeAt) {
				return s, fmt.Errorf("premature or invalid exit marker %q", marker.line)
			}
			s.End = marker.at.Sub(start).Nanoseconds()
			s.Outcome = marker.outcome
			return s, nil
		case <-time.After(5 * time.Second):
			return s, errors.New("no exit acknowledgement within 5 seconds")
		}
	}
	if err != nil {
		return s, err
	}
	if !final {
		return s, errors.New("missing final result")
	}
	return s, nil
}
