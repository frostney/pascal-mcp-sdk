# Client Requests (MRTR)

The Multi Round-Trip Request surface: how a `tools/call` or
`prompts/get` handler asks the client for more input mid-call —
elicitation, sampling, roots — without the server keeping any
round-trip state between calls (your `requestState` travels via the
client; the transport's ordinary protocol session is unaffected).
The concept walkthrough is in
[Tools](../guides/tools.md#asking-the-client-for-more-input-mrtr);
this page is the API.

## Answering input_required

```pascal
function MCPInputRequired(AInputRequests: TJSONObject;
  const ARequestState: string = ''): TMCPToolResult;
function MCPPromptInputRequired(AInputRequests: TJSONObject;
  const ARequestState: string = ''): TMCPPromptResult;
```

`AInputRequests` maps your keys to request entries (built below);
the client fulfils them and retries the original call with the
responses. `ARequestState` is your round-trip state. The server seals
it before it leaves (HMAC-SHA-256 over the state, an expiry, the method,
the tool or prompt name, a digest of the arguments and the server's
name) and verifies the client's echo before your handler runs again:
a token that was altered, has expired, or comes back on another tool,
prompt or argument set is answered `-32602`, and the handler never
sees it. On re-entry `ACtx.RequestState` is your own string again.
The client can still read the state, so keep secrets out of it; key
and lifetime settings are in
[Configuration](../guides/configuration.md#requeststate-sealing).

## Request entry builders

One builder per request kind:

```pascal
// Elicitation: a form the client renders...
function MCPElicitFormRequest(const AMessage: string;
  ARequestedSchema: TJSONObject): TJSONObject;
function MCPElicitFormRequest(const AMessage: string;
  constref ASchema: TMCPSchema): TJSONObject;

// ...or a URL the client sends the user to
function MCPElicitURLRequest(const AMessage, AUrl: string): TJSONObject;

// Sampling: ask the client's model for a completion
function MCPSamplingRequest(ASamplingParams: TJSONObject): TJSONObject;
function MCPSamplingTextRequest(const APrompt: string;
  AMaxTokens: Integer): TJSONObject;

// Roots: ask for the client's filesystem roots
function MCPRootsRequest: TJSONObject;
```

A form takes `ObjectSchema` or a raw `TJSONObject` with `type: "object"`
and a `properties` object. Keep the fields flat. A field can be a
string, number, integer, boolean, single choice or multiple choice.

```pascal
Request := MCPElicitFormRequest('Choose your preferences',
  ObjectSchema.AddString('city')
    .AddEnum('size', ['small', 'large'])
    .AddMultiSelect('tags', ['food', 'books']));
```

Replace nested fields such as `address.city` with a top-level `city`.
Replace unrestricted arrays with `AddMultiSelect` for enumerated
strings. It emits `items.type = "string"` and `items.enum`. Raw forms
also support titled choices through `oneOf` for a string or `items.anyOf`
for an array, with a string `const` and `title` per choice.

Both overloads consume the schema and raise `EMCPProtocolError` with
`-32603` on an invalid form. The same check protects hand-built tool
and prompt rounds and fails an invalid task before it waits for input.
Ordinary tool schemas still accept nested objects and arrays.

`MCP.Forms.MCPCheckFormSchema(Schema)` borrows the schema for the same
check. `MCPCheckFormRequest(Params)` also requires a message and the
schema in `requestedSchema`. Use it after identifying a form request.
These procedures raise `EMCPProtocolError` with `-32603` on failure.
The SDK requires an integral default on integer fields. It checks
optional members for the chosen field shape. Extra members, such as
a length limit on an enum, do not change that shape. All numbers
must be finite, including numbers in examples.

`MCP.Protocol.MissingInputCapability` accepts an optional fifth argument
of type `TMCPFormCheck = procedure(AParams: TJSONData)`. The callback
borrows the form parameters. It receives `nil` if they are missing.

- An ordinary input round passes `MCPCheckFormRequest` to check each
  form before checking that entry's capability.
- A task first checks every request kind and mode, then checks the
  parameters in order before waiting for input. Polls check client
  capabilities without traversing the schemas again.

`MCPSamplingTextRequest` is the one-prompt convenience over
`MCPSamplingRequest`'s full params object.

Each kind is gated on the per-request client capabilities: requesting
a kind the client did not declare answers `-32021` instead of
reaching the client. The gate also reads the member of the capability
a request needs, as the specification forbids sending the request
otherwise:

- An elicitation request needs its mode: `elicitation.form` for
  `MCPElicitFormRequest` or a request without `mode`, and
  `elicitation.url` for `MCPElicitURLRequest`. An empty
  `"elicitation": {}` declares form mode only.
- A sampling request carrying `tools` or `toolChoice` needs
  `sampling.tools`.

The refusal names what is missing, as in
`{"requiredCapabilities": {"elicitation": {"url": {}}}}`. A form
request to a client without elicitation names just `elicitation`,
since its empty object would do. An elicitation `mode` other than
`form` or `url` is the handler's mistake and answers `-32603`, as an
unknown request kind does. Entries are checked in order, and the first
problem decides the answer. To pick a mode before asking, a handler
checks `ACtx.HasSubCapability('elicitation', 'url')`.

## Reading the responses on re-entry

On the retry, the responses are exposed on the request context:

```pascal
function MCPInputResponse(const ACtx: TMCPRequestContext;
  const AKey: string): TJSONObject;
function MCPElicitationContent(const ACtx: TMCPRequestContext;
  const AKey: string): TJSONObject;
```

`MCPInputResponse` returns the raw response entry for your key (`nil`
when this is not a retry or the key is absent) — the pattern for
distinguishing round 1 from round 2. `MCPElicitationContent` goes one
step further for elicitation entries, returning the accepted form
content directly. The raw payload is also available as
`ACtx.InputResponses` / `ACtx.RequestState`.

## Era and capability notes

MRTR is modern-era (`2026-07-28`) only. A classic-handshake client
calling a tool that answers `input_required` gets an in-band error
result (`isError: true`) naming the limitation; one calling such a
prompt gets a `-32603` JSON-RPC error. Sampling and roots are deprecated in the final spec
(SEP-2577) but deliberately carried; prefer elicitation where either
would do. Spec grounding and interop evidence:
[Architecture](../internals/architecture.md#registration-and-handler-model).
