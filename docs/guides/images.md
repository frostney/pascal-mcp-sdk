# Returning Images

Use `MCPImageResult` to return one image. For a caption or multiple
images, [combine content blocks](#text-and-image-together).

## From raw bytes

Pass `TBytes` and the SDK encodes the image as base64.

```pascal
function Screenshot(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Stream: TFileStream;
  Bytes: TBytes;
begin
  Stream := TFileStream.Create('/tmp/capture.png', fmOpenRead);
  try
    SetLength(Bytes, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Bytes[0], Stream.Size);
  finally
    Stream.Free;
  end;
  Result := MCPImageResult(Bytes, 'image/png');
end;
```

Use an empty `ObjectSchema` for a tool that takes no arguments.

```pascal
Server.RegisterTool('screenshot', 'Capture the current dashboard as PNG',
  ObjectSchema, Screenshot).ReadOnlyHint;
```

## From data that is already base64

```pascal
Result := MCPImageResult(StoredBase64Png, 'image/png');
```

The string overload copies the base64 payload directly into `data`.
It neither decodes nor validates the string. For a data URI, remove
the prefix first.

## The media type

Set `AMimeType` to match the bytes, for example `'image/png'`,
`'image/jpeg'` or `'image/webp'`. Clients use the supplied `mimeType`
to decode the [image block](https://modelcontextprotocol.io/specification/2026-07-28/server/tools).

## Size budget

Base64 adds about a third to the size. The SDK's 4 MiB default limit
applies to **incoming** messages. Clients may limit results or spend
model context on them. Resize large images or return a
[resource URI](resources.md) so the client can fetch the bytes on
demand with `resources/read` and `MCPBlobContents`.

## See it on the wire

[Watch the demo's pixel tool return an image](../casts/images.cast)

## Text and image together

Build blocks with `MCP.Content`. Pass them in display order to
`MCPContentResult`, which takes ownership of them.

```pascal
uses MCP.Content, MCP.Server;

Result := MCPContentResult([
  MCPTextContent('Revenue by month, Q1-Q2'),
  MCPImageContent(ChartBytes, 'image/png')]);
```

See [Content blocks](../reference/results.md#content-blocks) for audio,
resource links and embedded resources.
