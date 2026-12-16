# Schemas

Use `ObjectSchema` to describe JSON arguments, `TMCPArgs` for a typed
Pascal handler or [raw JSON](#raw-schemas) for a schema you already have.

## The fluent builder

Each `Add*` call adds a property and returns the builder.

```pascal
Server.RegisterTool('search', 'Search the product catalog',
  ObjectSchema
    .AddString('query', 'Search terms')
    .AddInteger('limit', 'Maximum results', False)
    .WithMinimum(1).WithMaximum(200),
  SearchHandler);
```

| Method | Property |
| --- | --- |
| `AddString`, `AddNumber`, `AddInteger`, `AddBoolean` | Scalar with an optional description |
| `AddEnum('mode', ['fast', 'thorough'])` | One of the listed strings |
| `AddMultiSelect('tags', ['food', 'books'])` | Array of choices. Also works in [elicitation forms](../reference/client-requests.md#request-entry-builders). |
| `AddArray('tags', 'string')` | Array of `string`, `number`, `integer` or `boolean` |
| `AddArray('points', ObjectSchema.AddNumber('x').AddNumber('y'))` | Array of objects |
| `AddObject('opts', ObjectSchema.AddBoolean('dry'))` | Nested object |

Properties are **required by default**. Pass `False` for `ARequired`
after the description, in position three for scalars or four for the
other methods. `.WithDefault(...)` makes a scalar optional and fills in
an omitted argument. Invalid types, values outside an enum, duplicate
defaults and defaults on arrays or objects raise `EMCPSchema`.

```pascal
ObjectSchema
  .AddString('query', 'Search terms')
  .AddEnum('sort', ['relevance', 'date']).WithDefault('relevance')
  .AddArray('tags', 'string', 'Only results with these tags', False)
  .AddObject('page', ObjectSchema.AddInteger('size').WithDefault(20), '', False)
```

Apply `.WithMinimum(1).WithMaximum(200)` immediately after an integer
property. Both endpoints count. Either bound can stand alone. Above
`High(Int64)`, use `WithUnsignedMinimum` or `WithUnsignedMaximum` with
a `QWord`. An incompatible default, duplicate bound or reversed range
raises `EMCPSchema` and leaves the builder unchanged.

To describe `structuredContent`, supply an output schema too.

```pascal
Server.RegisterTool('add', 'Add two numbers',
  ObjectSchema.AddNumber('a').AddNumber('b'),      // input
  ObjectSchema.AddNumber('sum', 'The result'),     // output
  AddHandler);
```

## Typed argument classes

Derive a class from `TMCPArgs`. The SDK reads its published properties
through RTTI and passes a populated instance to your handler. FPC 3.2.2
exposes the field names needed here on published class properties.
Missing required or mistyped arguments produce `isError` before dispatch.
Unknown keys are ignored.

```pascal
type
  TAddArgs = class(TMCPArgs)
  private
    FA, FB: Double;
  published
    property a: Double read FA write FA;
    property b: Double read FB write FB;
  end;

function Add(AArgs: TMCPArgs;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  with AArgs as TAddArgs do
    Result := MCPTextResult(FloatToStr(a + b));
end;

// the class IS the schema: {a: number, b: number}, both required
Server.RegisterTool('add', 'Add two numbers', TAddArgs, Add);
```

| Published type | JSON Schema type |
| --- | --- |
| String types | `string` |
| Floating point | `number` |
| Integer types and subranges | `integer` with the declared range |
| `Boolean` | `boolean` |
| Enumeration | `string` with exact, case-sensitive enum names |
| Dynamic array of `string`, `Integer`, `Int64`, `Double` or `Boolean` | `array` of the corresponding type |
| Another `TMCPArgs` descendant | Nested `object` |

Use `default 3` to make an ordinal property optional with a seeded
default, or `stored False` for an optional property without one.
All other properties are required.

```pascal
type
  TPaging = class(TMCPArgs)
  private
    FSize: Integer;
  published
    property size: Integer read FSize write FSize default 20;
  end;

  TSearchArgs = class(TMCPArgs)
  private
    FQuery: string;
    FTags: TStringArray;
    FPage: TPaging;
  published
    property query: string read FQuery write FQuery;
    property tags: TStringArray read FTags write FTags stored False;
    property page: TPaging read FPage write FPage stored False;
  end;
```

### Arrays and nested objects

- Read and write the same field directly (`read FTags write FTags`).
  Accessor methods and different fields are unsupported.
- The parent owns nested objects. Binding frees a replaced object unless
  another property still holds it. An omitted optional property keeps
  its constructor value (normally `nil`). Explicit `null` fails validation.
- `SchemaFrom`, binding and `MCPSerialize` stop at 16 levels. Binding
  errors include the path, for example `page.size`.

### Migrating typed arguments

Use the exact names in `tools/list`. Unsigned integers and subrange
elements must fit both bounds. Use `string` for unbounded text.
`ShortString` holds 255 UTF-8 bytes. On FPC 3.2.2, 3.2.4 and 3.3.1,
`string[N]` accepts at most `N` bytes. `string[1]` accepts `x` and
rejects `é` because it needs two bytes.

### Typed output

Pass an output class as the second class. Build an instance in the
handler and let `MCPStructuredResult` serialize it.

```pascal
type
  TSumResult = class(TMCPArgs)
  private
    FSum: Double;
  published
    property sum: Double read FSum write FSum;
  end;

function AddHandler(AArgs: TMCPArgs;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Res: TSumResult;
begin
  Res := TSumResult.Create;
  Res.sum := (AArgs as TAddArgs).a + (AArgs as TAddArgs).b;
  Result := MCPStructuredResult('The sum is ' + FloatToStr(Res.sum), Res);
end;

Server.RegisterTool('add', 'Add two numbers', TAddArgs, TSumResult,
  AddHandler);
```

## Raw schemas

Pass a JSON string or a `TJSONObject` definition. `RegisterTool` rejects
malformed JSON with `EMCPServer`.

```pascal
Server.RegisterTool('greet_user',
  'Greet a person; asks who to greet via elicitation (MRTR)',
  '{"type":"object"}', GreetUserHandler)
  .RequiresClientCapability('elicitation');
```

At configuration freeze, the SDK checks raw input schemas against the
subset below. An unsupported keyword or dialect fails startup with the
offending path. For richer schemas such as `$ref`, `oneOf` or `pattern`,
take responsibility for input validation explicitly.

```pascal
Server.RegisterTool('complex', 'Tool with a rich schema',
  RichSchemaJson, ComplexHandler).ApplicationValidated;
```

`.ApplicationValidated` publishes the schema unchanged and skips SDK
argument checks and default insertion. Validate in the handler and report
violations with `MCPErrorResult`. Remove the flag to use built-in checks
once your schema fits. [`MCPSchemaSubsetViolation` and `MCPValidateAgainstSchema`](../reference/server.md#schema-checks)
let you reuse the checks for individual parts.

## The enforced subset

Each node has one `type`. The SDK follows
[JSON Schema 2020-12](https://modelcontextprotocol.io/specification/2026-07-28/basic#json-schema-usage).
Input roots must be objects. Output roots can use any supported type.

| Node type | Keywords |
| --- | --- |
| `object` | `properties` (each a node), `required` |
| `array` | `items` (a node) |
| `integer` | `minimum`, `maximum` (inclusive integer bounds) |
| `string`, `number`, `integer`, `boolean`, `null` | `enum` and primitive `default` |
| Any | `description` and `title`. Root `$schema` must name 2020-12. |

Input properties can also carry [`x-mcp-header`](tools.md#routing-headers-x-mcp-header).
It routes HTTP requests without constraining the value.

This optional property defaults to 100. Values 1 through 200 pass.
Values 0 and 201 return a tool error before the handler runs.

```json
{
  "type": "object",
  "properties": {
    "steps": { "type": "integer", "minimum": 1, "maximum": 200, "default": 100 }
  }
}
```

### Numbers and defaults

- Raw objects and arrays may nest. Bounds also apply to integer array
  items. Use integer endpoints with `minimum` no greater than `maximum`.
  Defaults must satisfy the property type, bounds and enum.
- `SchemaFrom` publishes Pascal ranges for integer properties and
  supported array elements. Use decimal integer tokens and a client
  that preserves large signed and unsigned values exactly.
- `integer` accepts integral floats such as `2.0` up to 2^53 in magnitude.
  Larger doubles cannot distinguish neighboring integers. Numeric enums
  compare integers exactly. An integral float matches the integer it
  represents at any magnitude. Other floats compare at double precision.
  Unrelated types never match.
- The SDK rejects NaN and infinities anywhere in a checked value,
  including unconstrained fields.

### Structured results

The SDK checks [structured output](https://modelcontextprotocol.io/specification/2026-07-28/server/tools#output-schema)
against supported schemas. Missing or invalid content produces `isError`
with the first mismatch. A handler's own error may omit structured
content. If it includes invalid content, the SDK drops it and preserves
the error text.

When upgrading, check raw output schemas with integer bounds. The SDK
now enforces them if the remaining keywords fit the subset. Return
matching structured data or remove an unused output schema. Richer
schemas are published unchanged and the handler must enforce them.

Classic clients accept only object output schemas. Other tools remain
callable and listed without their output schema. The SDK sends non-object
results as JSON text to these clients.
