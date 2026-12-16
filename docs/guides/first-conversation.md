# Your First Conversation

Here's how two clients called the [demo server](../../source/apps/mcpdemo.pas)
to add 19 and 23. To build your own server, start with
[the greeting example](quick-start.md).

## The user's view

Codex 0.145.0 called the demo's `add` tool on 2026-08-10.

![Codex calls add with 19 and 23 and reports 42.](../images/codex-add-session.svg)

[Watch the demo build, list its tools and call add from a shell](../casts/quick-start.cast)

## Claude Code on the wire

On 2026-11-27, Claude Code 2.1.332 made five requests over stdio. Each
carried its own `2026-07-28` metadata. These excerpts show the client's
`_meta` once and mark omissions with `…`.

**1. Identify the server.** The client sends its capabilities.

```json
{"jsonrpc":"2.0","id":"server-discover-probe-1","method":"server/discover","params":{
  "_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28",
    "io.modelcontextprotocol/clientInfo":{"name":"claude-code","title":"Claude Code","version":"2.1.332","…":"…"},
    "io.modelcontextprotocol/clientCapabilities":{"roots":{"listChanged":true},"elicitation":{"form":{},"url":{}}}}}}
```

The SDK returns the supported revision, capabilities and the instructions
you supplied for the model.

```json
{"jsonrpc":"2.0","id":"server-discover-probe-1","result":{
  "supportedVersions":["2026-07-28"],
  "capabilities":{"tools":{},"resources":{},"prompts":{},"completions":{},"extensions":{"…":"…"}},
  "serverInfo":{"name":"pascal-mcp-sdk-demo","version":"0.1.0","…":"…"},
  "instructions":"Demo server for the pascal-mcp-sdk library. Use \"echo\" to mirror a message, \"add\" to add two numbers, \"pixel\" for a sample image; read mcp://pascal-mcp-sdk/greeting for a hello.",
  "ttlMs":300000,"cacheScope":"private","resultType":"complete","_meta":{"…":"…"}}}
```

**2. Discover the tools.** Claude Code sent `prompts/list`, `resources/list`
and `tools/list`. The tool description tells the model when to use `add`.
The schema tells it which arguments to send.

```json
{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{"…":"…"}}}
```

```json
{"jsonrpc":"2.0","id":2,"result":{"tools":[
  {"name":"echo","description":"Echo a message back to the caller","inputSchema":{"…":"…"},"…":"…"},
  {"name":"add","description":"Add two numbers and return the sum",
   "inputSchema":{"type":"object",
     "properties":{"a":{"type":"number"},"b":{"type":"number"}},
     "required":["a","b"]},
   "outputSchema":{"type":"object","properties":{"sum":{"type":"number"}},"required":["sum"]},
   "…":"…"},
  "…"],"resultType":"complete","…":"…"}}
```

**3. Call the tool.** The SDK validates both numbers before invoking the handler.

```json
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{
  "name":"add","arguments":{"a":19,"b":23},"_meta":{"…":"…","progressToken":3}}}
```

**4. Read the result.** The handler returns text and a structured sum.

```json
{"jsonrpc":"2.0","id":3,"result":{
  "content":[{"type":"text","text":"The sum is 42"}],
  "isError":false,
  "structuredContent":{"sum":42},
  "resultType":"complete",
  "_meta":{"io.modelcontextprotocol/serverInfo":{"name":"pascal-mcp-sdk-demo","version":"0.1.0"}}}}
```

Claude Code answered "42". When the host closed stdin, the server exited.

## What a classic-handshake client sends

On the same day, Codex 0.171.0 opened with `initialize`.

```json
{"jsonrpc":"2.0","id":0,"method":"initialize","params":{
  "protocolVersion":"2025-06-18",
  "capabilities":{"experimental":{"codex/auth-change":{}},"elicitation":{"form":{},"url":{}}},
  "clientInfo":{"name":"codex-mcp-client","title":"Codex","version":"0.171.0"}}}
```

The server negotiated `2025-06-18`. Codex confirmed with
`notifications/initialized`, then sent `tools/list` and `tools/call`
without per-request version metadata. Classic replies omit `resultType`
and the `serverInfo` metadata.

The same stdio server handles [both exchanges](configuration.md#dualera)
by default. [Streamable HTTP](deployment.md) accepts only `2026-07-28`.
To try the demo yourself, see the [cookbook](cookbook.md#driving-it-all-by-hand).
