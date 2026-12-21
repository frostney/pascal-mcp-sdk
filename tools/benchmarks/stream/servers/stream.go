package main

import (
	"context"
	"fmt"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"log"
	"net/http"
	"os"
	"time"
)

type Greet struct {
	Name string `json:"name"`
}
type Args struct {
	Count int `json:"count"`
	Pause int `json:"pause"`
	Trial int `json:"trial"`
}

func answer(text string) *mcp.CallToolResult {
	return &mcp.CallToolResult{Content: []mcp.Content{&mcp.TextContent{Text: text}}}
}

func main() {
	s := mcp.NewServer(&mcp.Implementation{Name: "stream", Version: "1"}, nil)
	mcp.AddTool[Greet, any](s, &mcp.Tool{Name: "greet", Description: "Greet a person"}, func(_ context.Context, _ *mcp.CallToolRequest, in Greet) (*mcp.CallToolResult, any, error) {
		return answer("Hello, " + in.Name + "!"), nil, nil
	})
	mcp.AddTool[Args, any](s, &mcp.Tool{Name: "progress", Description: "Send progress updates"}, func(ctx context.Context, req *mcp.CallToolRequest, in Args) (*mcp.CallToolResult, any, error) {
		outcome := "interrupted"
		if in.Trial > 0 {
			defer func() { fmt.Println("exit", in.Trial, outcome) }()
		}
		token := req.Params.GetProgressToken()
		for i := 1; i <= in.Count; i++ {
			if ctx.Err() != nil {
				outcome = "cancelled"
				return nil, nil, ctx.Err()
			}
			err := req.Session.NotifyProgress(ctx, &mcp.ProgressNotificationParams{ProgressToken: token, Progress: float64(i), Total: float64(in.Count), Message: "tick"})
			if err != nil {
				return nil, nil, err
			}
			if in.Pause > 0 {
				select {
				case <-ctx.Done():
					outcome = "cancelled"
					return nil, nil, ctx.Err()
				case <-time.After(time.Duration(in.Pause) * time.Millisecond):
				}
			}
		}
		outcome = "completed"
		return answer("done"), nil, nil
	})
	h := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return s }, &mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: false})
	log.Fatal(http.ListenAndServe("127.0.0.1:"+os.Args[1], h))
}
