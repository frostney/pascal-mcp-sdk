# Tasks

Use [Tasks](https://github.com/modelcontextprotocol/ext-tasks/blob/cc9aaac/specification/2026-07-28/tasks.md)
(`io.modelcontextprotocol/tasks`) for long tool calls. The client gets
a task ID immediately while the ordinary tool handler runs on a worker
thread. Clients poll `tasks/get`, answer questions with `tasks/update`
and stop work with `tasks/cancel`.

**Enable Tasks only for a single caller.** Anyone with a task ID can
read, answer or cancel that task. Use a separate server per user.
See [who can reach a task](#who-can-reach-a-task).

## Turn tasks on

```pascal
program builds;

uses
  {$IFDEF UNIX}
  cthreads, // first: task handlers run on threads
  {$ENDIF}
  fpjson, MCP.Protocol, MCP.Server, MCP.Tasks, MCP.Transport.Stdio;

function RunBuild(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Build: TBuild;
begin
  Build := StartBuild(AArguments.Get('target', 'all'));
  try
    while not Build.Done do
    begin
      // tasks/cancel, the task's ttlMs ending, or the server stopping.
      if ACtx.IsCancelled then
      begin
        Build.Abort;
        Exit(MCPErrorResult('Build cancelled'));
      end;
      Sleep(200);
    end;
    Result := MCPTextResult(Build.Summary);
  finally
    Build.Free;
  end;
end;

var
  Server: TMCPServer;
  Tasks: TMCPTasks;
begin
  Server := TMCPServer.Create('builds', '1.0.0');
  Server.RegisterTool('build', 'Builds a target',
    '{"type":"object","properties":{"target":{"type":"string"}}}', RunBuild);
  Tasks := EnableTasks(Server);
  Tasks.SetToolSupport('build', tsOptional);
  RunMCPStdioServer(Server);
  Server.Free;
end.
```

Call `EnableTasks` and configure the returned object before serving.
The server owns it. Repeated calls return the same object.
`server/discover` advertises the extension with `{}`. On Unix put
`cthreads` first or `EnableTasks` raises `EMCPServer`.

## Which calls become tasks

After registering the tool, call `SetToolSupport(Name, Support)`.
The server decides per call. Clients opt in by declaring the extension
in `_meta["io.modelcontextprotocol/clientCapabilities"].extensions`.

| Support | Extension declared | Extension absent on `2026-07-28` |
| --- | --- | --- |
| `tsNone` (default) | Ordinary call | Ordinary call |
| `tsOptional` | Task | Ordinary call |
| `tsRequired` | Task | `-32021` with the extension in `data.requiredCapabilities.extensions` |

Classic clients see no extension. Optional tools run normally, required
tools return a tool error and `tasks/*` methods return `-32601`.

Use `SetSelector` to decide from the name, arguments and request context.
This selector collects input in an ordinary first round, then runs the
retry as a task with the supplied answers and `requestState`.

```pascal
function Mode(const AToolName: string; AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPTaskSupport;
begin
  if (AToolName = 'deploy') and (ACtx.InputResponses <> nil) then
    Result := tsRequired
  else
    Result := tsNone;
end;

Tasks.SetSelector(Mode);
```

`MaxActive` defaults to 32 running or waiting tasks. Cancelled and
expired tasks count until the handler returns. `MaxKept` defaults to
1000 retained tasks. At either limit optional calls run normally
and required calls return `-32603`.

## What the client sees

`tools/call` returns a `CreateTaskResult` with `resultType: "task"`,
`taskId`, `status`, `createdAt`, `lastUpdatedAt`, `ttlMs` and
`pollIntervalMs` at the top level. The task is readable immediately.
Cancellation during creation starts it cancelled and withholds its ID.

`tasks/get` returns `resultType: "complete"` even while work continues.
Read `status` to decide what to do.

| Status | Details |
| --- | --- |
| `working` | Poll again after `pollIntervalMs`. |
| `input_required` | Answer the remaining `inputRequests`. |
| `completed` | `result` contains the ordinary `CallToolResult`. Check `isError` even here. |
| `failed` | `error` holds the raised `EMCPProtocolError` or `-32603` for an internal fault. `statusMessage` carries its message. Faults respect `RedactErrorDetails`. |
| `cancelled` | `statusMessage` is `The client cancelled the task`. |

Ordinary handler exceptions become tool errors, so the task completes.
A result the wire cannot carry fails the task. Successful updates and
cancellations return empty results.

- Non-string, unknown and expired IDs return `-32602`.
- All three task methods require the extension on each request (`-32021`).
- On HTTP, mirror the task ID in `Mcp-Name` for routing to the owning
  instance. A missing or mismatched header returns `-32020`.

## Input during a task

Return `MCPInputRequired(Requests, State)`. The task waits for answers
and checks every 25 ms. Send `tasks/update` for one or several keys.
Unknown and previously answered keys are ignored. A non-object answer
rejects the update with `-32602` and applies none of its answers.

Once all answers arrive, the task returns to `working`. The handler
runs again with `ACtx.InputResponses` and `ACtx.RequestState`. State
stays on the server unsealed. An empty round retries immediately.
Reusing `confirm` in another round exposes `confirm#2` to the client.
The handler still reads `confirm`.

Each `tasks/get` must declare the capabilities needed by open questions,
such as `elicitation`. Otherwise it returns `-32021` and the task keeps
waiting. Invalid requests fail the task with `-32603`. Elicitation needs
a message and a [flat form](../reference/client-requests.md#request-entry-builders)
or URL. Sampling needs messages and `maxTokens`.

## Cancellation and lifetime

- `tasks/cancel` sets `cancelled` immediately. Check `ACtx.IsCancelled`
  during long operations. The SDK drops late results and leaves finished
  tasks unchanged.
- `TtlMs` starts at creation (default one hour). Expiry sets
  `IsCancelled` even without a poll. The next request drops the task.
  `PollIntervalMs` suggests how often to poll (default one second).
- Cancellation before admission consumes no slot and runs no handler.
  The worker checks cancellation before each round. On exit it frees
  arguments, metadata and input rounds. The next store request frees
  the finished thread. Results and errors remain readable until expiry.
- Freeing the server cancels tasks and waits for workers before freeing
  adopted objects. A handler that ignores cancellation can delay shutdown.
  On stdio, EOF drains queued requests before `RunMCPStdioServer` returns.

## Status notifications

Open `subscriptions/listen` with the task IDs to follow.

```json
{"jsonrpc": "2.0", "id": 9, "method": "subscriptions/listen", "params": {
  "notifications": {"taskIds": ["Zm9vYmFyYmF6cXV4cXV1"]},
  "_meta": {
    "io.modelcontextprotocol/protocolVersion": "2026-07-28",
    "io.modelcontextprotocol/clientCapabilities": {
      "elicitation": {},
      "extensions": {"io.modelcontextprotocol/tasks": {}}}}}}
```

`notifications/subscriptions/acknowledged` lists only known IDs.
`notifications/tasks` then sends each task's full state initially and
after each change, including partial answers. Every frame identifies
the request in `_meta["io.modelcontextprotocol/subscriptionId"]`.

The stream checks every 100 ms and preserves change order. It queues
64 states or one per followed task, whichever is larger. If a reader
falls behind, newer states replace older ones for the same task.
Expiry discards queued states, even mid-batch.

Declare the extension when sending `taskIds` or get `-32021`. Also
declare capabilities such as `elicitation` to receive states that need
them. See [subscription limits](../reference/server.md#subscriptions).

## Threads

Make handlers safe to run concurrently, even over stdio. Workers keep
the original `_meta` and client capabilities. `ACtx.RequestId` and
the stream host are nil. `MCPReportProgress` and `MCPLogMessage` do
nothing in tasks.

## Testing

[`TMCPTestClient.AwaitTask(TaskId)`](testing.md#tasks) polls until the
task ends and uses answers from `AnswerInput`. A suffixed key such as
`confirm#2` needs its own answer.

## Not served

The older `2025-11-25` methods `tasks/list` and `tasks/result` return
`-32601`. The SDK ignores the old `task` parameter on `tools/call`.
Tasks live in memory and end with the process.

## Who can reach a task

A task ID contains 128 random bits encoded as base64url. It is the
only access check. The SDK has no caller identity to bind it to.
[Proxy authentication](deployment.md#tls-auth-and-the-proxy-in-front)
alone cannot establish task ownership on a shared server. Use one
stdio process or one HTTP server per user.

See the [Tasks API](../reference/server.md#tasks) for settings and selectors.
