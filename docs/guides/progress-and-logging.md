# Progress and Logging

Use `MCPReportProgress` for a client waiting on a request. Send process
diagnostics to stderr. Writing other text to stdout breaks stdio.

## Progress

```pascal
function EchoHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  MCPReportProgress(ACtx, 0.5, 1.0, 'echoing');
  // ... the actual work ...
  Result := MCPTextResult('...');
  MCPReportProgress(ACtx, 1.0, 1.0);
end;
```

`AProgress` measures work done. `ATotal` sets the scale (omit it or
use `-1` for an unknown total). The message is optional.

Call the helper unconditionally. If the client supplies `_meta.progressToken`,
`notifications/progress` echoes that token unchanged. Without a token,
the helper does nothing.

## Log messages

> **Deprecated in `2026-07-28`.** The [logging specification](https://modelcontextprotocol.io/specification/2026-07-28/server/utilities/logging)
> and [SEP-2577](https://github.com/modelcontextprotocol/modelcontextprotocol/pull/2577)
> allow at least twelve months for migration. Use
> [stderr](#process-diagnostics) or OpenTelemetry for new servers.

`MCPLogMessage(ACtx, Level, Data, Logger)` sends `notifications/message`
only when the request includes `io.modelcontextprotocol/logLevel`
in `_meta`. The value sets the minimum level. In increasing severity,
the levels are `debug`, `info`, `notice`, `warning`, `error`,
`critical`, `alert` and `emergency`.

```pascal
MCPLogMessage(ACtx, 'info', 'echo invoked');
```

## Delivery

Notifications arrive in handler order before the response. Stdio
writes one line per message. Streamable HTTP switches to SSE on the
first notification and sends the final response last. If the handler
emits none, expect a single `application/json` response, even with opt-in.

## What the client sees

This handler syncs three files and warns about a data problem.

```pascal
function SyncHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
const
  Files: array[0..2] of string = ('users.csv', 'orders.csv', 'events.csv');
var
  I: Integer;
begin
  MCPLogMessage(ACtx, 'info', 'sync started');
  for I := 0 to High(Files) do
  begin
    if ACtx.IsCancelled then
      Exit(MCPErrorResult('cancelled'));
    // ... the actual transfer of Files[I] ...
    if Files[I] = 'orders.csv' then
      MCPLogMessage(ACtx, 'warning', '3 rows skipped: bad encoding');
    MCPReportProgress(ACtx, I + 1, Length(Files), 'synced ' + Files[I]);
  end;
  Result := MCPTextResult('3 files synced');
end;
```

With `progressToken: "sync-1"` and `io.modelcontextprotocol/logLevel: "info"`
in `_meta`, the client receives five notifications and a response. This
capture from `HandleMessage` omits trailing response fields.

```json
{"jsonrpc":"2.0","method":"notifications/message","params":{"level":"info","data":"sync started"}}
{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":"sync-1","progress":1,"total":3,"message":"synced users.csv"}}
{"jsonrpc":"2.0","method":"notifications/message","params":{"level":"warning","data":"3 rows skipped: bad encoding"}}
{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":"sync-1","progress":2,"total":3,"message":"synced orders.csv"}}
{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":"sync-1","progress":3,"total":3,"message":"synced events.csv"}}
{"jsonrpc":"2.0","id":5,"result":{"content":[{"type":"text","text":"3 files synced"}],"isError":false, ...}}
```

Without the two keys, only the response arrives. Progress uses the
[shortest decimal that round-trips](../reference/results.md#numbers-on-the-wire).

[Watch the demo's echo tool stream notifications](../casts/progress.cast)

## Process diagnostics

```pascal
MCPLogToStderr('my-server: serving on stdio');
```

Clients can capture, forward or ignore stderr. If a client disconnects
on startup, [check stdout for stray text](troubleshooting.md).
