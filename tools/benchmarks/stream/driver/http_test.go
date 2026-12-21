package main

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/iotest"
	"testing/synctest"
	"time"
)

func TestReadFrames(t *testing.T) {
	for _, sep := range []string{"\n", "\r", "\r\n"} {
		// Empty opening frame, comment, SSE id, multi-line data, no response buffer.
		body := strings.Join([]string{"\ufeff: hello", "", "id: 22", "data:", "", "event: message", "data: {", "data:\"v\":1}", "", "data: second", "", ""}, sep)
		var seen []string
		err := events(iotest.OneByteReader(strings.NewReader(body)), func(b []byte, _ time.Time) error { seen = append(seen, string(b)); return nil })
		if err != nil || strings.Join(seen, "|") != "{\n\"v\":1}|second" {
			t.Fatalf("%q %q %v", sep, seen, err)
		}
	}
}

func TestTruncated(t *testing.T) {
	for _, bad := range []string{"data: value", "data: {}\n", "data: " + strings.Repeat("x", 1<<20) + "\n\n"} {
		if events(strings.NewReader(bad), func([]byte, time.Time) error { t.Fatal("published partial frame"); return nil }) == nil {
			t.Fatal("accepted malformed frame")
		}
	}
}

func TestStopOnThird(t *testing.T) {
	n := 0
	err := events(strings.NewReader(strings.Repeat("data: hi\n\n", 11)), func([]byte, time.Time) error {
		n++
		if n == 3 {
			return closeEarly
		}
		return nil
	})
	if !errors.Is(err, closeEarly) || n != 3 {
		t.Fatal(n, err)
	}
}

func TestVerifyProgress(t *testing.T) {
	for _, mutation := range []string{"ok", "drop", "order", "token", "total", "after", "final", "error", "duplicate", "no-final", "status", "buffer"} {
		t.Run(mutation, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if !r.Close || r.Header.Get("Mcp-Method") != "tools/call" || r.Header.Get("Mcp-Name") != "progress" {
					t.Error("invalid headers")
				}
				if mutation == "status" {
					http.Error(w, "busy", 503)
					return
				}
				w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
				id := seq.Load()
				tok := token(id)
				if mutation == "token" {
					tok = "other"
				}
				total := 3
				if mutation == "total" {
					total++
				}
				emit := func(i int) {
					fmt.Fprintf(w, "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{\"progressToken\":%q,\"progress\":%d,\"total\":%d,\"message\":\"tick\"}}\r\n\r\n", tok, i, total)
				}
				if mutation == "buffer" {
					w.Header().Set("Content-Type", "application/json")
				}
				for i := 1; i <= 3; i++ {
					if mutation == "drop" && i == 3 {
						continue
					}
					if mutation == "order" && i == 1 {
						emit(2)
						continue
					}
					if mutation == "duplicate" && i == 2 {
						emit(1)
					}
					emit(i)
				}
				if mutation == "final" {
					id++
				}
				if mutation != "no-final" {
					fmt.Fprintf(w, "data: {\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":{\"isError\":%t,\"content\":[{\"type\":\"text\",\"text\":\"done\"}]}}\n\n", id, mutation == "error")
				}
				if mutation == "after" {
					// The duplicate is otherwise a valid final response.
					fmt.Fprintf(w, "data: {\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"done\"}]}}\n\n", id)
				}
			}))
			defer server.Close()
			p := probe{url: server.URL, client: server.Client(), start: time.Now()}
			s, err := p.do(call{tool: "progress", count: 3})
			if mutation == "after" && (err == nil || err.Error() != "data after final reply") {
				t.Fatalf("duplicate response: %v", err)
			}
			if (mutation == "ok") != (err == nil) {
				t.Fatalf("%+v, %v", s, err)
			}
		})
	}
}

// A local response lets synctest exercise the real five-second timeout
// without a socket or a wall-clock sleep.
type progressTransport struct{}

func (progressTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	var body strings.Builder
	for i := 1; i <= 3; i++ {
		fmt.Fprintf(&body, "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{\"progressToken\":%q,\"progress\":%d,\"total\":11,\"message\":\"tick\"}}\n\n", token(seq.Load()), i)
	}
	return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"text/event-stream"}}, Body: io.NopCloser(strings.NewReader(body.String()))}, nil
}

func TestDisconnectAcknowledgement(t *testing.T) {
	for _, tc := range []struct {
		name  string
		id    int
		delay time.Duration
		want  string
	}{
		{"after close", 7, time.Millisecond, ""},
		{"wrong trial", 8, time.Millisecond, "invalid exit marker"},
		{"before close", 7, -time.Millisecond, "premature"},
		{"missing", 0, 0, "no exit acknowledgement"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				exits := make(chan exitMarker, 1)
				p := probe{url: "http://localhost/mcp", client: &http.Client{Transport: progressTransport{}}, start: time.Now(), exits: exits}
				if tc.id != 0 {
					at := p.start.Add(tc.delay)
					exits <- exitMarker{id: tc.id, line: fmt.Sprintf("exit %d cancelled", tc.id), outcome: "cancelled", at: at}
				}
				s, err := p.do(call{tool: "progress", count: 11, trial: 7})
				if tc.want != "" {
					if err == nil || !strings.Contains(err.Error(), tc.want) {
						t.Fatalf("%+v: %v", s, err)
					}
				} else if err != nil || s.Outcome != "cancelled" || len(s.Events) != 3 || s.End-s.Closed != int64(tc.delay) {
					t.Fatalf("%+v: %v", s, err)
				}
			})
		})
	}
}
