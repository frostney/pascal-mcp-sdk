# Test Client

From `MCP.Testing` (#97). `TMCPTestClient` drives a `TMCPServer`
in-process through `HandleMessage`, for testing your own server; the
[testing guide](../guides/testing.md) shows a whole suite.

```pascal
constructor Create(AServer: TMCPServer);   // borrowed; outlives the client
procedure SetClientCapabilities(const AJson: string);
property ClientName: string;               // 'mcp-test-client'
property ClientVersion: string;            // '1.0.0'
property ProgressToken: string;            // '' = no progress opt-in
property LogLevel: string;                 // '' = no log opt-in
procedure AnswerInput(const AKey, AResponseJson: string);
procedure ClearInputAnswers;

function Request(const AMethod: string;
  const AParamsJson: string = '{}'): TJSONObject;
function Discover: TJSONObject;
function ListTools: TJSONObject;
function CallTool(const AName: string;
  const AArgumentsJson: string = '{}'): TJSONObject;
function ListResources: TJSONObject;
function ListResourceTemplates: TJSONObject;
function ReadResource(const AUri: string): TJSONObject;
function ListPrompts: TJSONObject;
function GetPrompt(const AName: string;
  const AArgumentsJson: string = '{}'): TJSONObject;
function Complete(const ARefJson, AArgument, AValue: string): TJSONObject;
function AwaitTask(const ATaskId: string;
  ATimeoutMs: Integer = 10000): TJSONObject;

property Notifications: TStringList;       // owned by the client
property LastResponseLine: string;
property Session: TMCPSession;             // owned by the client
```

| Member | Meaning |
| --- | --- |
| `Create` | Opens a session on `AServer` (which freezes its configuration). The server is borrowed and must outlive the client |
| `SetClientCapabilities` | The `clientCapabilities` every request declares, as a JSON object; `{}` by default. Raises `EMCPTesting` for anything else |
| `ClientName`, `ClientVersion` | The `clientInfo` every request carries, as handlers see it in `ACtx.ClientName` and `ACtx.ClientVersion` |
| `ProgressToken`, `LogLevel` | When not `''`, every request opts into progress (with this token) and log messages (at and above this level), so `Notifications` records what `MCPReportProgress` and `MCPLogMessage` send |
| `AnswerInput` | A canned response for the input request `AKey` of an `input_required` round, as the response JSON a client would send; replaces an earlier one for the key |
| `ClearInputAnswers` | Forgets every canned response |
| `Request` | One request with the `_meta` envelope added to `AParamsJson` (an object); a key of yours in `_meta` wins over the envelope's |
| `CallTool`, `GetPrompt` | Answer `input_required` rounds from the canned responses and retry with the echoed `requestState`, while every requested key has an answer, at most ten times; then, or without an answer, they return the latest response. A round that asks for nothing is retried with its `requestState` alone |
| `Discover`, `ListTools`, `ListResources`, `ListPrompts`, `ReadResource`, `Complete` | One request each |
| `AwaitTask` | Polls `tasks/get` for a task (declare the Tasks extension with `SetClientCapabilities` first) until it is completed, failed or cancelled, and returns that response. While the task waits for input, it answers the requests it has canned answers for with `tasks/update`, keys matched exactly, so a key the server suffixed (`confirm#2`) needs an answer of its own. It returns an `input_required` response as it is when a requested key has no answer, and an error response as it is; past `ATimeoutMs` it raises `EMCPTesting` |
| `Notifications` | The notification lines the last call emitted, in order, across every round it answered; cleared when a call starts, before it checks its arguments |
| `LastResponseLine` | The raw response line of the last round for byte-exact assertions. Empty when a call fails before sending, a round has no reply or a stream opens |
| `Session` | The client's session, for a hand-written `HandleMessage` line |

Each request helper above returns the parsed response, a `result` or an
`error`, as a new object you free. JSON you pass in is parsed as the
server parses a client's line (`MCPParseJSON` from `MCP.JSONRPC`),
escapes included. Malformed JSON, or a request the server does not
answer, raises `EMCPTesting`.

## Walking a list

```pascal
type TMCPPageVisitor = procedure(AResponse: TJSONObject; AUserData: Pointer);

procedure WalkPages(const AMethod: string; AVisit: TMCPPageVisitor;
  AUserData: Pointer = nil);
```

`ListResourceTemplates` sends one `resources/templates/list` request.
Like `ListTools`, `ListResources` and `ListPrompts`, it returns one page.
Call `WalkPages` on the client with the corresponding method name to
visit every page. The `TMCPPageVisitor` callback borrows the whole response
for that call. Clone anything you keep. The client collects notifications
across the walk and leaves the final response in `LastResponseLine`.
A request on the same client inside the callback replaces that capture.
Use a second client for those requests if you need the walk's capture.

The first request omits `cursor`. Each subsequent request carries the
previous `nextCursor` unchanged, even an empty string or a token from
an empty page. A missing or null token ends the walk. A repeated or
non-string token, an error response or a missing visitor raises
`EMCPTesting`. The error includes the method and, for protocol errors,
the server's error object. The client frees each response even if the
visitor raises. The exception stops the walk and reaches the caller.

## Opening a stream

```pascal
function OpenStream(const AMethod: string;
  const AParamsJson: string = '{}'; AClock: TMCPClock = nil): TMCPTestStream;

type TMCPTestStream = class
  constructor Create(AStream: TMCPStream);   // consumes the stream
  function Step: Int64;
  procedure Cancel;
  procedure Close;
  property Finished: Boolean;
  property Frames: TStringList;               // borrowed
end;
```

`OpenStream` installs a stream host for that request and restores the
previous host on every exit. It uses the same envelope as `Request`.
A successful opening leaves `LastResponseLine` empty because the
transport discards the placeholder. If no stream opens, it raises
`EMCPTesting` and leaves the response, if any, in `LastResponseLine`.
Free the returned `TMCPTestStream` before freeing its server.

- `Step` writes due JSON lines to `Frames` in order and returns the next
  due time in milliseconds. It never sleeps. The first frame of a
  subscription is its acknowledgment. Ordinary requests on the client
  preserve the stream's frames.
- `Cancel` releases the stream silently. `Close` asks the server to end
  it, including any final frames. Both release the listener immediately.
  The frames stay readable until the handle is freed. Freeing an open
  handle cancels it. If `Step` raises, it releases the listener before
  propagating the exception. You can still inspect the earlier frames.
- Once `Finished` is true, `Cancel` and `Close` do nothing and `Step`
  returns `High(Int64)`. A live stream with nothing scheduled can also
  return that value. Check `Finished` to tell them apart.
- `AClock` drives the stream after opening. It takes a `TMCPClock` from
  `MCP.Streams`, a function returning monotonic milliseconds as `Int64`.
  To control the opening time
  too, set `MCPStreamClock` from `MCP.Streams` before the call in an
  isolated test and restore it in `finally`. That clock is process-wide.
  The task store still uses its own monotonic time.
