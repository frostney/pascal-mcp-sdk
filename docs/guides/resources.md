# Resources

## Executive Summary

A resource is data your server exposes for the client to *read* — a
file, a config, a report — addressed by URI, listed via
`resources/list`, fetched via `resources/read`. Register static text
with one call, dynamic content with a reader callback, and whole URI
families with RFC 6570 templates. Readers return contents built with
`MCPTextContents` / `MCPBlobContents`.

## Static text resources

The one-liner for content that never changes while the process runs:

```pascal
Server.RegisterTextResource('mcp://my-server/motd', 'motd',
  'text/plain', 'Be excellent to each other.',
  'Message of the day');
```

URI, name, MIME type, the text itself, and an optional description
clients show in listings. URIs are yours to design; the `mcp://<server>/`
convention keeps them collision-free.

## Dynamic resources

Content produced at read time uses a reader callback:

```pascal
function ConfigReader(const AUri: string;
  const ACtx: TMCPRequestContext): TJSONArray;
begin
  Result := MCPTextContents(AUri, 'application/json', LoadConfigJson);
end;

Server.RegisterResource('mcp://my-server/config', 'config',
  'application/json', ConfigReader, 'Live server configuration');
```

The reader returns a `TJSONArray` of contents entries:

- `MCPTextContents(Uri, MimeType, Text)` — text contents.
- `MCPBlobContents(Uri, MimeType, Base64)` — binary contents,
  base64-encoded.

Both return a single-entry array; concatenate entries for multi-part
reads. A reader exception becomes a JSON-RPC error on
`resources/read`. Because the library cannot know how fresh a
callback's data stays, reads served by a dynamic reader advertise
`ttlMs: 0` (revalidate) in their caching hints unless the registration
says otherwise — static text advertises the server-wide TTL (see
[Configuration](configuration.md#cachettlms-and-cachescope)):

```pascal
Server.RegisterResource('mem://rates', 'rates', 'application/json',
  RatesReader).CacheTtlMs(60000);   // fresh for a minute
```

`.CacheTtlMs` applies to resources with a reader only; on static text it
raises `EMCPServer`.

Method-pointer overloads (`of object`) exist for both `RegisterResource`
and `RegisterResourceTemplate`, mirroring tools and prompts.

## Resource templates

A template registers a whole URI family; variables matched from the
requested URI are passed to the reader:

```pascal
function ShoutReader(const AUri: string; AVars: TJSONObject;
  const ACtx: TMCPRequestContext): TJSONArray;
begin
  Result := MCPTextContents(AUri, 'text/plain',
    UpperCase(AVars.Get('text', '')));
end;

Server.RegisterResourceTemplate('mcp://my-server/shout/{text}',
  'shout', 'text/plain', ShoutReader, 'Uppercase echo of {text}');
```

Templates are listed via `resources/templates/list`; a
`resources/read` whose URI matches no exact resource is matched
against the templates. Between the two come the URI prefixes an
extension serves without listing them, such as `skill://` for
[Skills](skills.md): the extension alone answers URIs under its
prefix, and a resource or a template registered under it fails
startup.

Matching is intentionally limited to RFC 6570 **level 1** (`{var}`
expressions):

- Variables must be non-empty and separated by literal text. Matching
  uses the complete following literal and may backtrack.
- Give each variable a distinct, case-sensitive name. Registration now
  rejects repeated names because the reader gets one value per key.
  Replace `repo://{project}/items/{project}` with
  `repo://{project}/items/{item}` and compare the two in the reader
  if they must be equal.
- On FPC 3.2.2, use at most 255 bytes per variable name so each name
  fits a JSON object key. FPC 3.2.4 preserves longer names. This limit
  applies to the names only. Captured values can be longer.
- **Exact resources win** over template matches.
- The reader receives the original URI text, including percent escapes.
  Decode in the reader if your
  variables can carry encoded characters.

### Suggesting variable values

`RegisterTemplateCompletion` suggests values for a template variable
while the user types it, from a list or a handler that also sees the
variables already filled in:

```pascal
// After the RegisterResourceTemplate call above:
Server.RegisterTemplateCompletion('mcp://my-server/shout/{text}', 'text',
  ['hello', 'help', 'world']);
```

See [Argument completion](../reference/server.md#argument-completion).

## Errors

Reading an unregistered URI answers the spec's era-appropriate error:
`-32602` for stateless-era clients, `-32002` in the classic-handshake
dialect. A template reader whose variables name nothing that exists
returns `nil`, and gets the same era-appropriate answer with the URI as
data. Reader exceptions become JSON-RPC internal errors, with messages
subject to [error redaction](configuration.md#redacterrordetails). A
reader that must refuse for another reason, such as access, raises
`EMCPProtocolError` with an application code (see
[Answering with a JSON-RPC error](../reference/server.md#answering-with-a-json-rpc-error)).

> Resource behaviour (`resources/list`, `resources/read`,
> `resources/templates/list`, error codes, caching hints) implements
> spec revision 2026-07-28 — see
> [Spec grounding](../internals/architecture.md#spec-grounding).
