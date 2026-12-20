# Tools

A tool lets a model call a Pascal function. Give it a name, a description
that explains when to call it, an input schema and a handler.

## The registration model

```pascal
Server.RegisterTool('greet', 'Greet someone by name',
  ObjectSchema.AddString('name', 'Who to greet'),
  Greet);
```

Mix [schema styles](schemas.md) on one server. Use a fluent builder,
a `TMCPArgs` descendant, a JSON string or a `TJSONObject` definition
with `name`, `description` and `inputSchema`. Each accepts a function
or an `of object` method. On FPC `3.3.1+17`,
[record tools](../reference/record-tools.md) also accept inline functions.
Register before creating the first session. Late registrations raise
`EMCPServer`.

## Handlers

The [schema builder example](quick-start.md#schema-builder) passes a `TJSONObject`.

```pascal
function Greet(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  Result := MCPTextResult('Hello, ' + AArguments.Get('name', '') + '!');
end;
```

A [typed handler](schemas.md#typed-argument-classes) receives a populated instance.

```pascal
function Add(AArgs: TMCPArgs;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  with AArgs as TAddArgs do
    Result := MCPTextResult(FloatToStr(a + b));
end;
```

`ACtx` provides the protocol version, client identity and capabilities,
[progress and logging](progress-and-logging.md) settings, input responses
and [cancellation](#cancellation). Ordinary stdio calls run one at a time.
Keep handlers short or use [Tasks](tasks.md) for background work.

Choose a [result helper](../reference/results.md) for the content you return.

| Helper | Client receives |
| --- | --- |
| `MCPTextResult(Text)` | Text |
| `MCPStructuredResult(Text, Data)` | Text plus `structuredContent` matching your output schema |
| `MCPStructuredResult(Data)` | Any JSON value with its serialized JSON as text |
| `MCPImageResult(Bytes, 'image/png')` | One [image block](images.md) from bytes or base64 |
| `MCPErrorResult(Text)` | A tool error with `isError: true` |

## Validation before your handler runs

The SDK checks raw arguments against the [enforced subset](schemas.md#the-enforced-subset)
and typed arguments as it binds them. Both paths check integer ranges,
including nested properties and array items. Omitted optional arguments
receive declared defaults. Extra keys are ignored by default.
Mark an input record with [`MCPStrict`](../reference/record-tools.md#declare-fields)
to reject them on that type. Invalid values return `isError` before dispatch.

Unsupported raw input keywords fail startup unless you mark the tool
`.ApplicationValidated`. You then own input validation and defaults.

Report domain errors the model can correct with `MCPErrorResult`.
An uncaught handler exception also becomes a tool error, subject to
[redaction](configuration.md#redacterrordetails). Raise
[`EMCPProtocolError`](../reference/server.md#answering-with-a-json-rpc-error)
to refuse the request with a JSON-RPC error. Its message and data
are never redacted.

## Routing headers (x-mcp-header)

Mark a raw input property with
[`x-mcp-header`](https://modelcontextprotocol.io/specification/2026-07-28/server/tools#x-mcp-header)
to let a gateway route on it. Keep secrets and personal data out
of headers. Every intermediary can read them.

```pascal
Server.RegisterTool('execute_sql', 'Run SQL in a region',
  '{"type":"object","properties":{' +
  '"region":{"type":"string","x-mcp-header":"Region"},' +
  '"query":{"type":"string"}},"required":["region","query"]}',
  SqlHandler);
```

For this call, the HTTP client sends `Mcp-Param-Region: us-west1`.
The SDK still validates the body.

- Use a unique, nonempty header token. Names compare without ASCII
  case distinctions. Only `string`, `integer` and `boolean` properties
  reachable through `properties` from the root qualify. Invalid
  annotations raise `EMCPServer`.
- Send exactly one matching header per marked non-null argument.
  Omit it for absent or null values. Violations return HTTP 400 and
  `-32020`. Unmarked `Mcp-Param-*` headers are ignored.
- Match the declared type. An empty header matches an empty string.
  Within the JavaScript safe integer range, `42.0` matches `42`.
  Other types, arrays and objects cannot match.
- Base64-encode values with leading or trailing whitespace or control
  bytes. The HTTP parser strips those bytes before validation, so the
  SDK cannot detect their original presence. Decoded values still
  have to match.

When upgrading clients, keep required base64 padding in `Mcp-Name`,
including for tools, prompts and resources without annotations.
The TypeScript client sends `é` as `=?base64?w6k=?=`. Missing padding
returns HTTP 400.

## Annotations

Chain options on the `TMCPToolOptions` returned by `RegisterTool`.

```pascal
Server.RegisterTool('add', 'Add two numbers and return the sum',
  TAddArgs, TSumResult, AddHandler)
  .Title('Adder').ReadOnlyHint.IdempotentHint;
```

`Title` supplies a display name. `ReadOnlyHint`, `DestructiveHint`,
`IdempotentHint` and `OpenWorldHint` describe behavior to the client.

## A complete tool, end to end

This tool counts words and UTF-8 bytes. Its classes define both schemas.

```pascal
type
  TCountArgs = class(TMCPArgs)
  private
    FText: string;
  published
    property text: string read FText write FText;
  end;

  TCountResult = class(TMCPArgs)
  private
    FWords: Integer;
    FBytes: Integer;
  published
    property words: Integer read FWords write FWords;
    property bytes: Integer read FBytes write FBytes;
  end;

function CountHandler(AArgs: TMCPArgs;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Words, Bytes: Integer;
  Counts: TCountResult;
begin
  // Compute first: if the domain logic raises, nothing is allocated yet.
  with AArgs as TCountArgs do
  begin
    Words := CountWords(text); // your domain logic
    // Strings arrive as UTF-8: Length counts bytes, not characters.
    Bytes := Length(text);
  end;
  Counts := TCountResult.Create;
  Counts.words := Words;
  Counts.bytes := Bytes;
  Result := MCPStructuredResult(
    Format('%d words, %d bytes', [Words, Bytes]),
    Counts); // serializes the published properties, then frees Counts
end;

Server.RegisterTool('count_text', 'Count words and UTF-8 bytes in text',
  TCountArgs, TCountResult, CountHandler)
  .Title('Text Counter').ReadOnlyHint.IdempotentHint;
```

The tool's entry in `tools/list` includes the schemas and annotations.

```json
{
  "name": "count_text",
  "description": "Count words and UTF-8 bytes in text",
  "inputSchema": {
    "type": "object",
    "properties": { "text": { "type": "string" } },
    "required": ["text"]
  },
  "outputSchema": {
    "type": "object",
    "properties": {
      "words": {
        "type": "integer",
        "minimum": -2147483648,
        "maximum": 2147483647
      },
      "bytes": {
        "type": "integer",
        "minimum": -2147483648,
        "maximum": 2147483647
      }
    },
    "required": ["words", "bytes"]
  },
  "title": "Text Counter",
  "annotations": { "readOnlyHint": true, "idempotentHint": true }
}
```

The client calls `count_text` with a stateless request.

```json
{
  "jsonrpc": "2.0",
  "id": 2,
  "method": "tools/call",
  "params": {
    "name": "count_text",
    "arguments": { "text": "Grüße from Pascal MCP" },
    "_meta": {
      "io.modelcontextprotocol/protocolVersion": "2026-07-28",
      "io.modelcontextprotocol/clientCapabilities": {}
    }
  }
}
```

The reply reports 23 bytes for 21 characters. Each of `ü` and `ß` takes
two bytes in UTF-8.

```json
{
  "jsonrpc": "2.0",
  "id": 2,
  "result": {
    "content": [{ "type": "text", "text": "4 words, 23 bytes" }],
    "isError": false,
    "structuredContent": { "words": 4, "bytes": 23 },
    "resultType": "complete",
    "_meta": {
      "io.modelcontextprotocol/serverInfo": {
        "name": "example-server", "version": "1.0.0"
      }
    }
  }
}
```

Passing `"text": 42` returns a tool error before the handler runs.

```json
{
  "content": [{ "type": "text", "text": "Argument \"text\" must be a string" }],
  "isError": true
}
```

## Asking the client for more input (MRTR)

Return `MCPInputRequired` to ask for a value, confirmation or model
completion. The client collects answers and retries the call. Read
the responses from `ACtx`.

If every call needs the same capability, declare it on the tool.

```pascal
Server.RegisterTool('greet_user', 'Greet a person', '{"type":"object"}',
  GreetUserHandler).RequiresClientCapability('elicitation');
```

The SDK checks the top-level capability on every stateless call,
including retries, before dispatch. For conditional input, check
`ACtx.HasCapability` in the handler before sending notifications.

A URL-only client passes a top-level `elicitation` check. A form request
then fails with `-32021` naming `elicitation.form`. To select a mode
before reporting progress, call `ACtx.HasSubCapability('elicitation', 'form')`.
An empty `elicitation` object [counts as form support](https://modelcontextprotocol.io/specification/2026-07-28/client/elicitation#capabilities).

```pascal
function GreetUserHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Content: TJSONObject;
begin
  Content := MCPElicitationContent(ACtx, 'who');
  if Content = nil then
    Exit(MCPInputRequired(TJSONObject.Create(['who',
      MCPElicitFormRequest('Who should be greeted?',
      ObjectSchema.AddString('name', 'Name of the person to greet'))]),
      'greet-round-1'));
  Result := MCPTextResult('Hello, ' + Content.Get('name', 'stranger') + '!');
end;
```

The server [seals requestState](configuration.md#requeststate-sealing)
for the round trip. A valid token can be replayed until expiry.
Guard one-time side effects in the handler. See
[Client requests](../reference/client-requests.md) for builders and accessors.

## Cancellation

Poll `ACtx.IsCancelled` in long operations. Once cancelled, the SDK
stops sending notifications and omits the response.

- On stdio, the SDK looks for `notifications/cancelled` with the
  request ID in queued input, reading up to about one line's budget.
  A custom `Text` input sees cancellation only after the handler returns.
- On HTTP, closing or resetting the connection cancels the request.
  The SDK checks at most once per 50 ms. An open SSE stream ends
  without a final event.

The demo's `countdown` tool checks between ticks.

```pascal
for Tick := 1 to Seconds * 10 do
begin
  if ACtx.IsCancelled then
    Exit(MCPTextResult('cancelled'));
  Sleep(100);
end;
```
