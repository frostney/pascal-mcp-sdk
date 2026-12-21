package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"strings"
	"testing"
)

func TestEnvelopeAndMessage(t *testing.T) {
	msg := `{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"Hello, Ada!"}]}}`
	if err := validateWorkloadReply("greet", []byte(msg), nil, 3); err != nil {
		t.Fatal(err)
	}
	for _, altered := range []string{
		strings.Replace(msg, "Ada", "Bob", 1),
		strings.Replace(msg, "2.0", "1.0", 1),
		strings.Replace(msg, "3,", "2,", 1),
		strings.Replace(msg, "3,", "3,\"error\":{},", 1),
		strings.Replace(msg, "\"content\"", "\"isError\":true,\"content\"", 1),
	} {
		if validateWorkloadReply("greet", []byte(altered), nil, 3) == nil {
			t.Fatalf("accepted %s", altered)
		}
	}
}

func TestManifestAndClick(t *testing.T) {
	var m fixtureManifest
	data := `{"snapshot":{"medium_2000x1299":{"sha256":"` + sha256Hex([]byte("abc")) + `"}}}`
	if err := json.Unmarshal([]byte(data), &m); err != nil {
		t.Fatal(err)
	}
	msg := `{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"clicked at image (1678, 937) -> native (3020, 1686)"},{"type":"image","mimeType":"image/png","data":"YWJj"},{"type":"text","text":"screenshot"}]}}`
	if err := validateWorkloadReply("snapshot_click_medium", []byte(msg), &m, 3); err != nil {
		t.Fatal(err)
	}
	for _, part := range []string{"image/png", "3020", "YWJj"} {
		altered := strings.Replace(msg, part, "IjKl", 1)
		if validateWorkloadReply("snapshot_click_medium", []byte(altered), &m, 3) == nil {
			t.Fatalf("accepted corrupted %s", part)
		}
	}
}

func TestOracleAnswers(t *testing.T) {
	old := expected
	defer func() { expected = old }()
	msg := `{"content":[{"type":"text","text":"result"}],"structuredContent":{"abc":2}}`
	var tr toolResult
	if err := json.Unmarshal([]byte(msg), &tr); err != nil {
		t.Fatal(err)
	}
	expected = map[string]toolResult{"example": tr}
	if err := compareOracle("example", &tr); err != nil {
		t.Fatal(err)
	}
	if compareOracle("absent", &tr) == nil {
		t.Fatal("unknown workload")
	}
	for _, part := range []string{"result", "abc"} {
		var other toolResult
		if err := json.Unmarshal([]byte(strings.Replace(msg, part, "changed", 1)), &other); err != nil {
			t.Fatal(err)
		}
		if compareOracle("example", &other) == nil {
			t.Fatalf("accepted changed %s", part)
		}
	}
}

func TestTimeoutClassification(t *testing.T) {
	for _, e := range []error{context.DeadlineExceeded, &url.Error{Op: "Post", URL: "http://127.0.0.1", Err: context.DeadlineExceeded}} {
		if !isTimeout(e) {
			t.Fatalf("missed transport timeout: %v", e)
		}
	}
	for _, e := range []error{errors.New("not a transport timeout"), context.Canceled, nil} {
		if isTimeout(e) {
			t.Fatalf("accepted unrelated error: %v", e)
		}
	}
}

func TestStandardFraming(t *testing.T) {
	for _, ct := range []string{"application/json", "Application/JSON; charset=utf-8"} {
		raw, err := extractJSONFromHTTP(ct, []byte(" {}\n"))
		if err != nil || string(raw) != "{}" {
			t.Fatalf("%q: %v", ct, err)
		}
	}
	for _, ct := range []string{"text/event-stream", "application/jsonp", "text/plain", ""} {
		if _, err := extractJSONFromHTTP(ct, []byte("data: {}\n\n")); err == nil {
			t.Fatalf("accepted %q", ct)
		}
	}
}

func TestMalformedRecording(t *testing.T) {
	r := toolResult{}
	if validRecording("outside_frame", &r) {
		t.Fatal("accepted empty result")
	}
	r.Content = []contentBlock{{Type: "text", Text: "recording"}}
	r.StructuredContent = map[string]any{"clicks": 1.0, "usable_clicks": 0.0, "can_zoom_on_click": true}
	if !validRecording("outside_frame", &r) {
		t.Fatal("rejected valid recording")
	}
	for _, bad := range []any{nil, 1.5, "one", false, []any{}, map[string]any{}} {
		r.StructuredContent["clicks"] = bad
		if validRecording("outside_frame", &r) {
			t.Fatalf("accepted clicks %v", bad)
		}
	}
	r.StructuredContent = map[string]any{"has_sidecar": false, "raw": false, "can_draw_cursor": false, "can_zoom_on_click": false, "reason": 1.0}
	if validRecording("missing_sidecar", &r) {
		t.Fatal("accepted numeric reason")
	}
}
