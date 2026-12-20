# Architecture

> **Audience: contributors.** This describes the library's internals
> and toolchain; consumers only need the
> [guides](../guides/quick-start.md) and
> [reference](../reference/server.md) sections.

## Executive Summary

The SDK layers its units from the wire format up to the transports. Four form the
request chain — `MCP.JSONRPC` (the JSON-RPC 2.0 profile MCP mandates),
`MCP.Protocol` (the stateless per-request `_meta` model of spec
revision 2026-07-28), `MCP.Server` (the sans-I/O dispatch core), and a
transport shell (`MCP.Transport.Stdio` or `MCP.Transport.HTTP`) — and
`MCP.Schema` and `MCP.Content` sit beside the chain as the schema and
content-block helpers `MCP.Server` consumes, `MCP.Completion` and
`MCP.UriTemplate` read completion requests and match resource templates
for it, `MCP.Metadata` and `MCP.Pagination` build definition metadata
and list cursors for it, and `MCP.RequestState` with `MCP.Crypto` seal the MRTR
`requestState` for it; `MCP.Extensions` holds the hooks extensions
serve through, `MCP.Apps` and `MCP.Skills` build the MCP Apps and
Skills extensions on top of the core (`MCP.Skills` reading frontmatter
with `MCP.Frontmatter`), `MCP.Events` builds the Events extension's poll
and push delivery, `MCP.Tasks` builds the Tasks extension on the
tool-call hook, running each task's handler on a thread of its own,
`MCP.Subscriptions` serves `subscriptions/listen` on the listen hook
for the notifications extensions offer,
`MCP.Streams` holds the long-lived requests a transport
drives for push, `MCP.Errors` holds the exceptions every layer raises, and `MCP.Testing` sits above it as the in-process test
client for server authors. The core performs no I/O, with one scoped exception: when no
`requestState` keys are set, the first `CreateSession` reads 32 bytes
from the operating system's random source for the instance's sealing
key (#89), and fails to start if that source is unavailable; setting
keys with `SetRequestStateKeys` avoids the read. Above the core,
`MCP.Skills`' `RegisterSkillDirectory` reads a skills tree once, at
registration; requests never touch the disk. `CreateSession` binds connection
state and `HandleMessage` maps one inbound line to at most one
response line, so both transports wrap the same tested core without
touching it. The runtime dependency set is packages that ship inside
FPC — the RTL, fcl-json (fpjson), fcl-base (`base64`), and fcl-web
confined to the HTTP transport unit — nothing else
([ADR-0003](https://github.com/frostney/pascal-mcp-sdk/blob/main/docs/adr/0003-zero-third-party-runtime-dependencies.md)).

## Layering

```mermaid
flowchart TB
    STDIO["MCP.Transport.Stdio<br/>lines in/out, LF framing"]
    HTTP["MCP.Transport.HTTP<br/>POST + SSE, header mirroring"]
    SCHEMA["MCP.Schema<br/>fluent builder +<br/>RTTI argument classes"]
    CONTENT["MCP.Content<br/>content blocks for<br/>results and messages"]
    SEAL["MCP.RequestState + MCP.Crypto<br/>requestState sealing,<br/>in-tree SHA-256 / HMAC"]
    HELPERS["MCP.Forms + MCP.Completion + MCP.UriTemplate<br/>+ MCP.Metadata + MCP.Pagination<br/>completion requests, resource<br/>templates, icons/_meta, cursors"]
    SERVER["MCP.Server<br/>frozen registries + sessions<br/>HandleMessage(session, line) → line"]
    PROTOCOL["MCP.Protocol<br/>_meta validation, version<br/>negotiation, result stamping"]
    JSONRPC["MCP.JSONRPC<br/>JSON-RPC 2.0 parse/build<br/>MCP profile + error codes"]
    RTL["RTL + fpjson + fcl-base<br/>(fcl-web for HTTP only)<br/>FPC-shipped runtime dependencies"]
    STDIO --> SERVER
    HTTP --> SERVER
    SCHEMA -. "consumed by,<br/>off the request chain" .-> SERVER
    CONTENT -. "consumed by,<br/>off the request chain" .-> SERVER
    SEAL -. "consumed by,<br/>off the request chain" .-> SERVER
    HELPERS -. "consumed by,<br/>off the request chain" .-> SERVER
    SERVER --> PROTOCOL
    PROTOCOL --> JSONRPC
    JSONRPC --> RTL
```

The strict bottom-up request chain is `MCP.JSONRPC` → `MCP.Protocol` →
`MCP.Server` → transport. `MCP.Schema`, `MCP.Content`,
`MCP.Forms`, `MCP.Completion`, `MCP.UriTemplate`, `MCP.Metadata` and `MCP.Pagination`
sit to the side of that chain: helpers `MCP.Server` consumes to build
and enforce tool schemas, build content blocks, read completion
requests, match resource templates, build definition metadata and make
and check list cursors, not layers a request passes through.

Rules live in the layer that owns them and nowhere else:

| Unit | Owns | Knows nothing about |
| --- | --- | --- |
| `MCP.JSONMembers` | Exact object key lookup, including present nulls, without changing the host's locale | Wire encoding, schemas |
| `MCP.Numbers` | Exact numeric equality, integral and finite checks, and decimal identity for request ids, schemas, canonical arguments and derived event ids | Request dispatch |
| `MCP.JSONRPC` | Message classification (request / notification / invalid), MCP's tightened id rules (string or integer, never null), batch rejection, params-must-be-object, id preservation into error replies, single-line serialization, and request-id matching (strings by value, numbers by value) | MCP methods |
| `MCP.Protocol` | The reserved `_meta` keys, the two required per-request fields (`protocolVersion`, `clientCapabilities`), `-32602` for their absence, `-32022` (+ `supported` list) for version mismatch, the `-32021` data payload and its shape check, response-side stamping (`resultType: "complete"`, `serverInfo`), the well-formed `notifications/cancelled` and its `requestId`, capability gating (the capability an input request needs, the ones a request lacks, the automatic `-32021`), and extension identifiers | Tools and resources |
| `MCP.Server` | Method dispatch (`server/discover`, `tools/*`, `resources/*`, `prompts/*`, `completion/complete`), capabilities computed from the registrations, frozen registries and request-visible configuration, per-connection legacy state, cooperative cancellation, in-band vs. protocol error policy (handler exceptions → `isError: true` results; a handler's `EMCPProtocolError` and dispatch faults → JSON-RPC errors), the legacy-`initialize` rejection that names supported versions | Bytes and streams |
| `MCP.Schema` | The fluent builder (`ObjectSchema.AddString(...)`) and the RTTI-derived `TMCPArgs` argument classes, both emitting the JSON Schema 2020-12 subset the server enforces | Dispatch, bytes, streams |
| `MCP.Content` | The five content block shapes tool results and prompt messages carry (text, image, audio, resource link, embedded resource) and the base64 encoding of raw-bytes payloads | Dispatch, registries, bytes and streams |
| `MCP.RequestState` | Sealing and verifying the MRTR `requestState` envelope (expiry, method, target, argument digest, audience) | Dispatch, transports |
| `MCP.Completion` | The `completion/complete` request parameters, the target check, the static-list matcher and the capped `CompleteResult` | Registries, dispatch |
| `MCP.Forms` | The flat field shapes shared by elicitation builders, input rounds and tasks | Tool schema policy, dispatch |
| `MCP.UriTemplate` | RFC 6570 level-1 template validation and URI matching | Registries, readers |
| `MCP.Metadata` | The icon, `_meta` and resource-annotation objects the registration options add to definitions, and their checks | Registries, dispatch |
| `MCP.Pagination` | The opaque list cursor and the check of one a client sends back | Registries, dispatch |
| `MCP.Crypto` | SHA-256, HMAC-SHA-256, constant-time comparison, the OS random source and base64url, in-tree because FPC 3.2.2 ships no SHA-256 | Everything MCP |
| `MCP.Testing` | The in-process test client (`TMCPTestClient`) drives `HandleMessage`, walks lists, captures notifications, answers input requests and steps streams on demand | Transport I/O |
| `MCP.Extensions` | The hooks an extension serves through: request methods after the core's, resolvers for unlisted resources under a URI prefix, a hook that may answer a `tools/call` in its handler's place, the `subscriptions/listen` handler, objects the server frees | Dispatch, bytes and streams |
| `MCP.Apps` | The MCP Apps extension on top of the core: `ui://` resources with `_meta.ui`, tool links, the extension declaration | Dispatch, bytes and streams |
| `MCP.Skills` | The Skills extension on the hooks: the skill catalog with digests and sizes, the `SKILL.md` writer, skills loaded from a directory, `skills/list`, `skills/get` and `resources/directory/read` | Transport streams |
| `MCP.Events` | The Events extension on the hooks: event types, `events/list`, poll and push delivery, occurrence checks and derived ids, the routing of `events/poll` and `events/stream` | Bytes and sockets |
| `MCP.Tasks` | The Tasks extension on the hooks: which calls become tasks, the in-memory task store and its limits, one worker thread per task, input rounds through `tasks/update`, cancellation, `tasks/get`, `tasks/update` and `tasks/cancel` and their routing | Bytes and sockets |
| `MCP.Subscriptions` | `subscriptions/listen`: the filter, the acknowledgment, the sources extensions add under their own filter keys, and the stream that sends their notifications | Dispatch, bytes and sockets |
| `MCP.Streams` | A long-lived request a transport drives after its handler returns, and the host a handler parks it with | Dispatch, sockets |
| `MCP.Errors` | `EMCPServer`, `EMCPProtocolError` with the codes a handler may answer, and the response for one | Dispatch, registries |
| `MCP.Frontmatter` | The YAML subset a `SKILL.md` frontmatter is read with, on which YAML 1.1 and 1.2 parsers agree, and the refusal of everything outside it with its line | Skills, dispatch, bytes and streams |
| `MCP.Transport.Stdio` | LF-terminated writes on every platform, CR tolerance on reads, blank-line skipping, stderr-only logging, EOF as the graceful-shutdown signal | Protocol decisions — it contains not a single one |

## The sans-I/O core

`TMCPServer.CreateSession` creates state bound to that server, and
`TMCPServer.HandleMessage(ASession, const ALine; out AResponse): Boolean`
is the line-oriented protocol surface. Unit tests drive both directly
(no pipes, no processes); `RunMCPStdioLoop` creates one session for
its connection and passes it on every call; `MCP.Transport.HTTP` does
the same per HTTP request. HTTP parses the body once to validate the
headers. It lends the same message to `HandleParsedMessage` and frees it
after delivery. Dispatch returns a `TJSONRPCReply` with the serialized
line and the final error code. HTTP chooses the status from that code.
The line entry point calls the same dispatcher and returns only the line.

Passing nil or a session from another server is API misuse and raises
`EMCPServer`; malformed wire input is still converted to JSON-RPC
errors.

### Request-scoped notifications

Both `HandleMessage` and `HandleParsedMessage` accept a **per-call
notification sink** and its user data. The server retains neither.
A session keeps two transport hooks, the cancellation poll and
its borrowed user data (#93), installed for the connection and
consulted only while one of its requests runs, and the stream host
(#126), handed to each 2026-07-28 handler.

```mermaid
sequenceDiagram
    participant Client
    participant Transport as Transport<br/>(stdio or HTTP)
    participant Core as TMCPServer
    participant Handler
    Client->>Transport: one JSON-RPC message
    alt stdio
        Transport->>Core: HandleMessage(session, line, sink)
    else HTTP
        Transport->>Transport: parse once and check headers
        Transport->>Core: HandleParsedMessage(session, message, sink)
    end
    Core->>Handler: dispatch (era-blind TMCPRequestContext)
    Handler--)Transport: MCPReportProgress / MCPLogMessage → sink
    Note over Transport: stdio writes notification lines…<br/>…HTTP emits SSE events on the POST response
    Handler->>Core: result (exception → isError result, EMCPProtocolError → JSON-RPC error)
    Core->>Transport: at most one response line
    Transport->>Client: notifications first, then the response
```

Handlers emit request-scoped notifications (`MCPReportProgress`,
`MCPLogMessage`) that the active transport writes before the response
— exactly the stream the spec describes for both stdio and Streamable
HTTP (where the same sink becomes SSE events on the POST response).
Emission is strictly opt-in per request (`_meta.progressToken` for
progress; `_meta["io.modelcontextprotocol/logLevel"]` for log
messages, severity-filtered per RFC 5424), and both helpers are
no-ops without a sink, so the core stays testable without I/O.

### Statelessness, sessions, and cancellation

Modern 2026-07-28 requests remain **stateless**: every request
validates its own `_meta`, and the session contributes no negotiated
identity to that path. The session exists for two things only —
isolating legacy lifecycle/identity, and exposing the one currently
active cooperative-cancellation token, together with the transport's
cancellation poll and stream host.

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Running: request dispatched to handler
    Running --> Running: handler polls IsCancelled → false
    Running --> Idle: handler completes<br/>response written
    Running --> Cancelled: notifications/cancelled<br/>matches the active request id
    Running --> Cancelled: transport poll reports cancellation<br/>(closed HTTP connection)
    Cancelled --> Idle: handler observes IsCancelled<br/>server suppresses notifications + response
```

`notifications/cancelled` validates its payload, matches string ids by
decoded value and numeric ids by value, and flips that token; handlers
poll `TMCPRequestContext.IsCancelled`, after which the server
suppresses notifications and the final response.

A cancellation can arrive while the handler runs (#93). Each transport
installs a cancellation poll on its session
(`TMCPSession.SetCancellationPoll`), which the request consults
whenever the handler asks `IsCancelled` and before each in-request
notification, on the handler's own thread. On a plain file input the
stdio loop reads stdin into its own buffer; its poll checks the lines
already queued, then reads at most one chunk that is waiting, without
blocking. A `notifications/cancelled` the core accepts for the running
request (`MCPCancellationTarget`, classified once per line, matched
with `TMCPSession.IsActiveRequestId`) is taken out of the queue and the
poll reports it, which cancels the request; it is not dispatched, so no
reason is logged from inside the handler's `IsCancelled`. Other
lines, cancellations for queued requests included, stay queued in
order, and once about one line's budget is queued the poll stops
reading, so a cancellation behind that backlog waits its turn. The
HTTP binding's poll reports a closed or reset connection, checked at
most every 50 ms. No thread is involved, so a stdio-only program needs
no thread driver unless it enables Tasks, whose handlers run on threads
of their own (`MCP.Tasks`); cancellation stays cooperative, as handlers
already code it. The poll lives on the session rather than arriving with each
call, as [ADR-0001](../adr/0001-sans-io-core.md#amendment-2026-11-27-93)
records.

A push stream (`events/stream`, #126) outlives its request. The
handler parks a `TMCPStream` (`MCP.Streams`) with the session's stream
host, and the transport steps it until it ends or the client cancels:
Streamable HTTP in the request's own thread, checking for a closed
connection at least every 50 ms, and the stdio loop between lines on
its one thread, waiting for input no longer than the next stream is
due. A `notifications/cancelled` for an open stream removes it there,
and the end of input ends every stream. The frames are the stream's
own, so the transports still decide no protocol rule, as
[ADR-0001](../adr/0001-sans-io-core.md#amendment-2026-11-27-126)
records.

## Registration and handler model

```mermaid
flowchart LR
    subgraph startup["Startup — mutable"]
        direction TB
        REG["RegisterTool / RegisterResource<br/>RegisterPrompt<br/>(function pointers or<br/>'of object' methods)"]
        CFG["Request-visible configuration:<br/>Instructions, cache policy,<br/>error redaction, DualEra"]
        SCH["Schemas: fluent builder,<br/>TMCPArgs (RTTI), or raw JSON<br/>(parsed at registration)"]
    end
    FREEZE{{"First CreateSession<br/>freezes registries<br/>and configuration"}}
    SERVE["Serving — immutable:<br/>schema subset enforced<br/>on every tool call"]
    startup --> FREEZE
    FREEZE --> SERVE
```

Registries and request-visible configuration (`Instructions`, cache
policy, error redaction, and dual-era mode) are populated at startup
and freeze when the first session is created. Each tool keeps its
validated name beside its definition. Lookups compare those names in
registration order without reading JSON fields. That is why no
`listChanged`/`subscribe` capability is advertised, and why
`subscriptions/listen` (`MCP.Subscriptions`) agrees to none of the
core's list changes or resource subscriptions: it carries extensions'
notifications, such as the Tasks extension's.

Handlers are synchronous and come in two shapes per registry — plain
function pointers and `of object` method pointers — so both programs
and class-based hosts (lantaarn) register naturally. A tool that runs
as a task (`MCP.Tasks`) keeps its synchronous handler, which runs on
the task's own thread instead of the request's.

Tool schemas come from `MCP.Schema` in two forms:

- **The fluent builder** — `ObjectSchema.AddString(...)...`, a JSON
  Schema 2020-12 subset covering scalars, enums, defaults, arrays and
  nested objects, with input and output schema overloads.
- **Argument classes** — `TMCPArgs` descendants whose published
  properties expand into the schema via RTTI (`SchemaFrom`), with the
  server binding, validating, and populating a typed instance per call
  (missing/mistyped arguments become in-band `isError` results before
  the handler runs). Classes rather than records because FPC 3.2.2
  RTTI has no record field names.

Richer schemas use the JSON-string or definition-object overloads,
parsed for well-formedness at registration (`EMCPServer` on error).

### MRTR — Multi Round-Trip Requests

**MRTR** (SEP-2322; #4) is the 2026-07-28 replacement for
server-initiated requests:

- A `tools/call` or `prompts/get` handler that needs more input
  returns `MCPInputRequired(...)` / `MCPPromptInputRequired(...)` — an
  `input_required` result carrying an `inputRequests` map (entry
  builders for elicitation form/url, `sampling/createMessage`,
  `roots/list`) and the handler's opaque `requestState`, which leaves
  the server sealed: a `v1` token whose HMAC-SHA-256 covers the state,
  an expiry, the method, the tool or prompt name, a digest of the
  canonical arguments and the server's name (`MCP.RequestState`, #89).
  The retry is verified before the handler runs again; a token that
  fails is answered `-32602`.
- The client retries the original request with `inputResponses` plus
  the echoed state, and the library re-enters the *same handler* with
  both exposed on `TMCPRequestContext` — each round is one ordinary
  `HandleMessage` call, so the server stays stateless across rounds.
- Kinds are gated on the per-request client capabilities (`-32021`
  when undeclared), down to the member a request needs: its
  elicitation mode, or `sampling.tools` for tool-enabled sampling. The
  whole mechanism is modern-era only.
- Sampling and roots are deprecated in the final spec (SEP-2577) but
  carried deliberately — each kind is one builder plus one accessor,
  so a later sunset is cheap.

The modern stdio and HTTP batteries exercise the official client's
auto-fulfilment driver. The `mcpsmoke` battery covers the same flow.

### Per-call schema enforcement

Before dispatch, `MCP.Schema` checks raw arguments against the
[enforced schema subset](../guides/schemas.md#the-enforced-subset)
(#23). The recursive check includes integer bounds and covers the
schemas produced by the builders. Violations return in-band
`isError` results in the same shape as typed argument errors.
Since #91 the same subset also checks **structured output** against a
tool's `outputSchema` before the result is sent (any root type), and a
mismatch becomes an `isError` result.

- Absent optional arguments are seeded with their schema `default`.
- Extra arguments are ignored by default. The optional
  [record adapter](../reference/record-tools.md) advertises
  `additionalProperties: false` for each input type marked `[MCPStrict]`.
  When any input node is strict, the adapter validates the entire input
  through `.ApplicationValidated` before calling the user handler. It
  checks extra keys only on marked types. Output checks still run in
  `MCP.Server`.
- A raw schema using keywords outside the subset fails at freeze
  unless the registration is marked `.ApplicationValidated` — the
  documented escape hatch that hands argument validation back to the
  handler.
- Deeper, semantic validation remains the handler's job, reported as
  in-band `isError` results that a model can read and correct against.

## Spec grounding

Verified 2026-07-20 against the RC pages; re-verified 2026-08-08
against the published final text
([modelcontextprotocol.io](https://modelcontextprotocol.io)):

- The **current ratified** revision is `2026-07-28` — final shipped
  July 28, 2026
  ([versioning](https://modelcontextprotocol.io/specification/versioning)).
  It removes the `initialize` handshake, protocol-level sessions, the
  `Mcp-Session-Id` header, and the GET SSE stream; server→client
  requests are replaced by Multi Round-Trip Requests.
- This library implements `2026-07-28` from the pinned final pages:
  [transports overview](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports),
  [stdio binding](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio),
  [`_meta` + error codes](https://modelcontextprotocol.io/specification/2026-07-28/basic/index),
  [versioning](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning),
  [server/discover](https://modelcontextprotocol.io/specification/2026-07-28/server/discover),
  [cancellation](https://modelcontextprotocol.io/specification/2026-07-28/basic/patterns/cancellation),
  [Streamable HTTP](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http)
  (cancellation pages verified 2026-11-27),
  [tools](https://modelcontextprotocol.io/specification/2026-07-28/server/tools),
  [resources](https://modelcontextprotocol.io/specification/2026-07-28/server/resources).
- The 2026-08-08 re-verification diffed the
  [final changelog](https://modelcontextprotocol.io/specification/2026-07-28/changelog)
  against the RC surface this library implements and re-ran the
  interop batteries on the **stable** SDKs
  (`@modelcontextprotocol/client` 2.0.0, `@modelcontextprotocol/sdk`
  1.30.0): **no drift** on the implemented surface — the RC facts the
  library absorbed (top-level `serverInfo`, required
  `ttlMs`/`cacheScope`, `-32020..-32022` error codes,
  resource-not-found `-32602`, per-request `logLevel` gating) all
  appear unchanged in the final text.
- **The prose pages are not the whole truth — the schema anchor is.**
  Interop against the official TypeScript client (via
  `tools/interop-ts/`) surfaced two requirements the prose pages
  underplay: `DiscoverResult` requires a top-level `serverInfo`
  field (the `_meta` stamp alone reads as a legacy server to the
  probe), and `ttlMs` + `cacheScope` (SEP-2549 CacheableResult) are
  **required** on discover/list/read results. Both are implemented and
  pinned by unit tests, `mcpsmoke`, and the interop battery. Protocol
  claims should be checked against the
  [schema](https://github.com/modelcontextprotocol/modelcontextprotocol/blob/main/schema/2026-07-28/schema.ts)
  and a real client implementation, not prose alone.

### Dual-era support

pascal-mcp-sdk is a **dual-era server** (spec's compatibility matrix,
on by default): era selection follows how the client opens.

- A request carrying the modern per-request `_meta` protocol-version
  key is served statelessly per 2026-07-28.
- An `initialize` request selects legacy semantics for `2024-11-05`,
  `2025-06-18`, and `2025-11-25`, scoped to the connection's
  `TMCPSession` — the deliberate cross-request state the compatibility
  model prescribes, isolated even when sessions share one server core.
- `2025-03-26` is excluded because its Base Protocol requires
  receivers to accept JSON-RPC batches, which this library does not
  implement
  ([Base Protocol](https://modelcontextprotocol.io/specification/2025-03-26/basic),
  verified 2026-07-20).
- Both eras run concurrently on the same instance; handlers are
  era-blind (`TMCPRequestContext` is filled from `_meta` or from the
  stored handshake).
- The legacy dialect is era-faithful at the edges: no
  `resultType`/`serverInfo` stamps, no SEP-2549 cache fields,
  resource-not-found `-32002`, and `ping` answered.
- `DualEra := False` restores strict modern-only behavior (initialize
  rejected with a diagnostic naming supported versions, as the spec
  recommends).

Proven end-to-end by `tools/interop-ts`: the stable v2 client
negotiates modern (auto-probe included), the v1 SDK client (Claude
Code's library) completes the classic handshake, and Claude Code
itself connects via `claude mcp add`.

## The HTTP binding

`MCP.Transport.HTTP` is the second transport shell (Streamable HTTP,
2026-07-28 profile): every JSON-RPC message is its own POST to a
single `/mcp` endpoint.

```mermaid
sequenceDiagram
    participant C as Client
    participant T as TMCPHTTPServer<br/>(one TMCPSession<br/>per connection)
    participant Core as Frozen server core
    C->>T: POST /mcp (JSON-RPC body,<br/>mirrored headers)
    T->>T: Origin allowlist · body cap ·<br/>headers vs body _meta<br/>(-32020 on mismatch)
    alt notification
        T-->>C: 202, no body
    else plain request
        T->>Core: HandleParsedMessage(session, message)
        Core->>T: response line
        T-->>C: application/json, status<br/>mapped from the outcome
    else request opted into notifications
        T->>Core: HandleParsedMessage(session, message, SSE sink)
        alt a notification is emitted
            Core--)C: 200 text/event-stream, opened by the first<br/>event (progress / log)
            Core->>T: final response (result or error)
            T-->>C: SSE: final response, stream closed
        else none is emitted
            Core->>T: response line
            T-->>C: application/json, status<br/>mapped from the outcome
        end
    end
```

The binding's rules, all transport-owned:

- Requests that opt into request-scoped notifications
  (`_meta.progressToken` /
  `_meta["io.modelcontextprotocol/logLevel"]`) on handler-backed
  methods become SSE streams once the first notification is emitted —
  events first, final response last, stream closed after. The stream
  has already sent `200`, so a final response that is an error (for
  example a `-32021` the core decides after the handler ran) arrives
  as the last event, not as its mapped status. An opted-in request
  that emits none, every error decided before the handler runs among
  them, is answered as a single `application/json` object with the
  mapped status, so clients handle both response types.
  Notifications answer `202`.
- The mirrored metadata headers (`MCP-Protocol-Version`, `Mcp-Method`,
  `Mcp-Name` with the base64 sentinel, and `Mcp-Param-*` for the
  parameters a tool marks with `x-mcp-header`) are validated against
  the body before dispatch (`-32020` on mismatch). Which parameters a
  tool marks is a schema fact (`MCPHeaderParameters` in `MCP.Schema`,
  exposed as `TMCPServer.ToolHeaderParameters`); comparing header text
  is the binding's job. An extension's routed method, such as
  `events/poll`, gives its name parameter and header lookup through
  `TMCPServer.MethodRoute`, checked the same way.
- JSON-RPC outcomes map onto HTTP statuses: `-32601` → 404;
  parse/invalid/`-32020..-32022` → 400; `-32602` → 400 when the
  request lacks a required `_meta` field (`MissingRequiredMeta` in
  `MCP.Protocol` decides that, so the rule stays in the layer that owns
  `_meta`); everything else 200, other `-32602`s included.
- The Origin allowlist plus the `127.0.0.1` default binding implement
  the spec's DNS-rebinding defenses.
- The server primitive is FPC's own `fphttpserver` (fcl-web ships
  inside FPC 3.2.2, the same reading of the dependency rule that
  admits fpjson), confined to the transport unit.
- The binding is modern-only (`DualEra := False`): legacy clients keep
  using stdio.
- Each connection handles one request against the frozen core with a
  fresh `TMCPSession`. The listener asks the OS for a backlog of 128
  and reuses up to 32 worker threads. Additional connections use
  fcl-web's usual thread per connection. Store request state in the
  session or handler, since a `threadvar` can survive the request.
- With the default FPC 3.2.x heap, a worker keeps small allocation
  classes warm until shutdown. On 64-bit targets this can retain
  17 pages of 32 KiB per worker. Other memory managers are unaffected.
- [Request and stream limits](../reference/server.md#streamable-http-transport)
  apply at dispatch. They leave capacity independent of the worker cache.

Header validation keys on the body's `_meta` envelope claim rather
than demanding the mirrored headers on literally every POST. A body
without the envelope is malformed anyway, and the core's `-32602`
(answered `400`, #79) names the missing field, where a `-32020` header
error would point at the headers instead; the tolerance never lets a
request without `_meta` succeed (spec verified 2026-11-26:
[`_meta`](https://modelcontextprotocol.io/specification/2026-07-28/basic/index#_meta)).
In automatic mode, `@modelcontextprotocol/client` 2.5.0 sends the
full `_meta` envelope and matching `MCP-Protocol-Version` and
`Mcp-Method` headers on its first `server/discover` probe (verified
2026-12-16 against `mcpdemo --http`). The Streamable HTTP battery
(`tools/interop-ts/http-interop.mjs`) pins the protocol version and
checks the same server, including streamed progress notifications.
