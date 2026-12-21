# Record tools

`MCP.RecordSchema` is a supported, optional SDK 5 unit for
[FPC 3.3.1 build 18](https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18)
in Delphi mode. Check `fpc -iW` for `3.3.1+18`. On 3.2.2 and 3.2.4 use
[the builder or typed classes](../guides/schemas.md#choose-a-schema-style).

When switching from build 17, **rebuild the project and all dependencies
in a clean unit directory**. The [compiled unit format](https://github.com/frostney/fpc-toolchain/blob/3.3.1-b18/versions/3.3.1/patches/README.md#custom-attributes)
changed in build 18.

## Register a tool

Add `MCP.RecordSchema` to `uses` and declare `Tools: TMCPTools`. Call
`Tools := MCPTools(Server)` before the server starts. Each registration
takes a tool name, description and handler. It returns the same
`TMCPToolOptions` as [RegisterTool](server.md), so you can chain
`.ReadOnlyHint` or `.Title('Catalog')`.

| Registration | Handler returns | Client receives |
| --- | --- | --- |
| `RegisterText<TArgs>` | `string` | A text block |
| `Register<TArgs, TResult>` | `TResult` | `structuredContent` and a JSON text copy or a custom summary |
| `RegisterResult<TArgs>` | `TMCPToolResult` | Your choice of [result](results.md), including images or errors |
| `RegisterResult<TArgs, TResult>` | `TMCPToolResult` | The same choice with a checked `outputSchema` for successful responses |

`TArgs` must be a record. `TResult` can be a record, dynamic array or
supported scalar. `Register<TArgs, string>` advertises a structured
string. Use `RegisterText` for plain text.

## Declare fields

Enable `{$RTTI EXPLICIT FIELDS([vcPublic])}` before your record
declarations and the **first** specialization of each generic record,
including `TMCPOptional<T>`.
Restore `{$RTTI INHERIT}` afterwards. FPC fixes field metadata at that
first use. A later declaration cannot restore missing metadata.

```pascal
type
  {$RTTI EXPLICIT FIELDS([vcPublic])}
  [MCPStrict]
  TOptions = record
  public
    [MCPName('region')]
    [MCPHeader('Region')]
    regionCode: string;
    [MCPDescription('Bit mask of enabled categories')]
    [MCPUnsignedDefault(High(QWord))]
    mask: QWord;
    includeArchived: TMCPOptional<Boolean>;
  end;
  {$RTTI INHERIT}
```

Public fields keep their spelling. Private fields stay hidden. Supported
values include strings, `Boolean`, integers and subranges, finite floating
point numbers, enums, records and dynamic arrays. Use exact enum names.
Enum values must be consecutive. A gap such as `(red = 0, blue = 2)`
raises `EMCPSchema` at registration because FPC omits the gap from RTTI.
Nesting stops at 16 levels. Generic records work as inputs and results.
For example, a `[MCPStrict]` declaration on `TFilter<T>` applies to both
`TFilter<Integer>` and `TFilter<string>` wherever they appear in an input.

| Declaration | Meaning |
| --- | --- |
| `query: string` | Required. Explicit JSON `null` fails for every field. |
| `[MCPName('region')]` | Use `region` on the wire even if the Pascal field changes name. |
| `[MCPDescription('…')]` | Set the schema description. |
| `[MCPDefault(20)]` | Seed an omitted input. Defaults must match the field type and bounds. |
| `[MCPUnsignedDefault(High(QWord))]` | Seed an unsigned input with an exact JSON integer. Decimal literals and decimal strings both work through `18446744073709551615`. |
| `TMCPOptional<T>` | Read `HasValue` before `Value`. `Some(False)` represents an explicit false. `None` omits an output property. |
| `[MCPHeader('Region')]` | Map the input to `Mcp-Param-Region` under the [HTTP routing rules](../guides/tools.md#routing-headers-x-mcp-header). |
| `[MCPStrict]` on a record | Reject extra keys on that input type and advertise `additionalProperties: false`. |

Reading the attributes through RTTI exposes `MCPNameAttribute.Name`,
`MCPDescriptionAttribute.Text` and `MCPHeaderAttribute.Header`.

A strict filter stays strict inside an array or an optional field.
Its parent and children each follow their own declaration. A typo in
an array can produce `Unexpected argument "filters[0].minScroe"`
before the handler runs. Unmarked records ignore extra keys. Output
validation remains independent of `MCPStrict`.

Headers apply to strings, booleans and integers within the HTTP safe
range, reached through object properties. Never place a header on an
array element. Defaults and headers apply to inputs only. Leave
`TMCPOptional<T>` fields without a default. Missing field metadata,
duplicate JSON names and invalid annotations raise `EMCPSchema` at
registration.

For a caller-owned schema without registration, use
`MCPRecordSchema(TypeInfo(TOptions))`. Pass `False` as the second
argument for an output type. Free the returned `TJSONObject`.

## Callbacks and results

Use a named function, a method or an inline function. The first
parameter is `const AArgs: TArgs`. An optional second parameter,
`const ACtx: TMCPRequestContext`, gives access to progress and
cancellation. For example, the [catalog server](../../source/apps/mcprecords.pas)
registers a typed page and a summary.

```pascal
function Summarize(const AArgs: TSearchArgs; const APage: TPage;
  const ACtx: TMCPRequestContext): string;
begin
  Result := Format('Showing %d of %d for "%s"', [Length(APage.items),
    APage.total, AArgs.query]);
end;

// In the server setup
Tools.Register<TSearchArgs, TPage>('rich_search',
  'Search the catalog', Search, Summarize).ReadOnlyHint;
```

The optional fourth argument to `Register` runs once after the handler
succeeds and its value has been serialized. It receives the arguments,
the value and the same request context. Omitting it gives a compact
JSON text copy.

For a handler that can return a recoverable error, use `RegisterResult`.
Return `MCPErrorResult('Choose a catalog first')` on failure or
`MCPRecordResult<TPage>('Matches', Page)` on success. Omit the text
argument to get a JSON copy. The server checks the structured value
against the declared result type.

The server retains the callback until teardown. A method or a captured
object pointer does not transfer object ownership. Keep that object
alive until the server stops and all calls finish. Do not retain the
request context. Concurrent handlers must synchronize access to shared
mutable state.
