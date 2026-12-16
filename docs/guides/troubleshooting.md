# Troubleshooting

## The client shows the server as disconnected or failing

1. Check the **absolute path** on the machine running the client. For Grok
   Bot's **Command** connector, that's the Bot's computer.
2. Read the server's stderr for startup errors. `claude mcp get greeting`
   checks the connection. `codex mcp get greeting` shows the saved command.
3. Reserve stdout for JSON-RPC. Route diagnostics, banners and third-party
   logs to stderr. Use `MCPLogToStderr` in your Pascal code.

## Test greeting without a client

From the [Quick Start](quick-start.md) project root, run this in a POSIX
shell. Each request must occupy one line.

```sh
./build/greeting <<'EOF'
{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"greet","arguments":{"name":"Ada"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
EOF
```

The first response names `greeting` in `result.serverInfo`. The second
has `Hello, Ada!` in `result.content[0].text`. Closing stdin stops the
server. If both work, check the client's registration and permissions.

## Test greeting over HTTP

With the [HTTP server](deployment.md#the-server-program) running, send
the same tool call. For a hosted server, replace the URL and supply
your proxy's authentication headers.

```sh
curl -sS --fail-with-body http://127.0.0.1:8080/mcp \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'MCP-Protocol-Version: 2026-07-28' \
  -H 'Mcp-Method: tools/call' \
  -H 'Mcp-Name: greet' \
  --data '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"greet","arguments":{"name":"Ada"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}'
```

Expect `Hello, Ada!` in `result.content[0].text`. On `400` with
`-32020`, check that the version, method and name headers match
the request body.

## `-32602: ... _meta ...` on every request

Copy `params._meta` from the example above into **each** stateless
request. The SDK requires the protocol version and client capabilities.
Over HTTP, send the matching `Mcp-*` headers too.

## `-32022: unsupported protocol version`

Use a revision listed in the error's `supported` data. Over stdio the
default server also accepts classic `initialize` requests for `2024-11-05`,
`2025-06-18` and `2025-11-25`. If a classic client asks for another
revision, the server offers `2025-11-25`. The client can accept or disconnect.

## HTTP returns 404 on initialize

If the JSON-RPC error is `-32601` and names `2026-07-28`, the request
reached the SDK. [Streamable HTTP](deployment.md#registering-the-deployed-server)
requires a stateless client. Use stdio for clients that only support
`initialize`. In Grok Bot choose **Command** and build on the Bot's computer.

## `EMCPServer` at startup

- **Unsupported schema keyword** — use the [enforced subset](schemas.md#the-enforced-subset)
  or mark the registration `.ApplicationValidated` and validate the input yourself.
- **Frozen configuration** — register and configure everything before
  creating the first session.
- **Invalid registration** — check the named entry for empty or duplicate
  names and malformed schema JSON.

## HTTP: request rejected with 403

If a browser or proxy sends `Origin`, add that exact origin to
`AllowedOrigins`. Loopback origins and requests without `Origin` pass this
check. Configure authentication separately.

## HTTP: `Run` never returns / server won't exit

`Run` blocks until another thread calls `Stop`. For graceful shutdown,
set a flag in the signal handler and let a regular thread call `Stop`.
For stdio, close stdin.

## Unix + HTTP: runtime error about threads

Put `cthreads` first in the program's `uses` clause.

```pascal
uses
  {$IFDEF UNIX} cthreads, {$ENDIF}
  SysUtils, MCP.Server, MCP.Transport.HTTP;
```

## Oversized requests

The default input limit is 4 MiB. Stdio reports a JSON-RPC error and
discards the rest of the line. HTTP returns `413`. If larger payloads
are intentional, set `AMaxLineLength` on `RunMCPStdioServer` or
`MaxBodyBytes` on `TMCPHTTPServer`.

## Still stuck?

[Open an issue](https://github.com/frostney/pascal-mcp-sdk/issues)
with your SDK and FPC versions, transport and a small reproduction.
