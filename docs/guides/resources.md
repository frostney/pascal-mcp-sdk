# Resources

Clients discover resources through `resources/list` and fetch data by
URI with `resources/read`. Register fixed text, a reader or a URI template.

## Static text resources

```pascal
Server.RegisterTextResource('mcp://my-server/motd', 'motd',
  'text/plain', 'Be excellent to each other.',
  'Message of the day');
```

Supply the URI, name, MIME type, text and an optional display description.
Choose a unique URI, for example under `mcp://my-server/`.

## Dynamic resources

A reader computes content at request time. Both `RegisterResource` and
`RegisterResourceTemplate` accept a function or an `of object` method.

```pascal
function ConfigReader(const AUri: string;
  const ACtx: TMCPRequestContext): TJSONArray;
begin
  Result := MCPTextContents(AUri, 'application/json', LoadConfigJson);
end;

Server.RegisterResource('mcp://my-server/config', 'config',
  'application/json', ConfigReader, 'Live server configuration');
```

Return a `TJSONArray`. `MCPTextContents(Uri, MimeType, Text)` and
`MCPBlobContents(Uri, MimeType, Base64)` each create one entry in an
array. Combine entries for a multipart read.

A reader defaults to `ttlMs: 0` so clients revalidate each time.
Override it when you know how long the data stays fresh.

```pascal
Server.RegisterResource('mem://rates', 'rates', 'application/json',
  RatesReader).CacheTtlMs(60000);   // fresh for a minute
```

Static text uses the [server TTL](configuration.md#cachettlms-and-cachescope).
Calling `.CacheTtlMs` on it raises `EMCPServer`.

## Resource templates

Clients find URI families with `resources/templates/list`. The reader
receives the URI and captured variables.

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

Reads try exact resources, then extension prefixes, then templates.
An extension owns its prefix, such as `skill://` for [Skills](skills.md).
Registering a resource or template under it fails startup.

The SDK supports RFC 6570 level 1 (`{var}`) expressions.

- Separate nonempty variables with literal text. Matching uses the
  entire following literal and can backtrack.
- Use distinct, case-sensitive names. To require two equal captures,
  register `repo://{project}/items/{item}` and compare them in the reader.
- FPC 3.2.2 limits variable names to 255 bytes. Longer names work on
  3.2.4 and 3.3.1. The limit never applies to captured values.
- The reader gets the original percent escapes. Decode them if needed.

### Suggesting variable values

Call `RegisterTemplateCompletion` with a list or a
[handler](../reference/server.md#argument-completion) that sees the
variables already filled in.

```pascal
// After the RegisterResourceTemplate call above:
Server.RegisterTemplateCompletion('mcp://my-server/shout/{text}', 'text',
  ['hello', 'help', 'world']);
```

## Errors

Return `nil` from a template reader for a missing item. The client gets
the same error as for an unknown URI, with the URI as data. Stateless
clients receive `-32602` and classic clients receive `-32002`.

Reader exceptions become internal errors subject to
[redaction](configuration.md#redacterrordetails). Raise
[`EMCPProtocolError`](../reference/server.md#answering-with-a-json-rpc-error)
for other refusals, such as denied access.
