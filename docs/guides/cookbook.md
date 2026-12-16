# Cookbook

These recipes use the SDK's [demo server](../../source/apps/mcpdemo.pas).
From the SDK checkout, run `lwpt build` or
`mkdir -p build && fpc @lwpt.cfg -FEbuild source/apps/mcpdemo.pas`.

## One server, both transports

Register everything once, then choose the transport. Run
`./build/mcpdemo` for stdio or `./build/mcpdemo --http 3000` for HTTP.

```pascal
if HTTPPortFromArgs(HTTPPort) then
begin
  Transport := TMCPHTTPServer.Create(Server);
  try
    Transport.Port := HTTPPort;
    MCPLogToStderr('serving on http://127.0.0.1:' +
      IntToStr(HTTPPort) + Transport.EndpointPath);
    Transport.Run;            // blocks until Transport.Stop
  finally
    Transport.Free;
  end;
end
else
begin
  MCPLogToStderr('serving on stdio');
  RunMCPStdioServer(Server);  // serves until the client closes stdin
end;
```

## A tool with progress and log notifications

`echo` reports progress and logs only when the client opts in.
[Protocol logging is deprecated](progress-and-logging.md#log-messages).
Use stderr for new diagnostics.

```pascal
function EchoHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  MessageData: TJSONData;
begin
  MessageData := AArguments.Find('message');
  if MessageData = nil then
    Exit(MCPErrorResult('Missing required argument "message"'));
  if MessageData.JSONType <> jtString then
    Exit(MCPErrorResult('Argument "message" must be a string'));

  MCPReportProgress(ACtx, 0.5, 1.0, 'echoing');
  MCPLogMessage(ACtx, 'info', 'echo invoked');
  Result := MCPTextResult(MessageData.AsString);
  MCPReportProgress(ACtx, 1.0, 1.0);
end;

Server.RegisterTool('echo', 'Echo a message back to the caller',
  ObjectSchema.AddString('message', 'Text to echo back'),
  EchoHandler);
```

The schema already rejects a missing or mistyped `message` before the
handler runs.

## Typed input, typed output, annotations

`add` declares both schemas as classes. The registration also tells
the client that repeated calls are safe.

```pascal
type
  TAddArgs = class(TMCPArgs)
  private
    FA, FB: Double;
  published
    property a: Double read FA write FA;
    property b: Double read FB write FB;
  end;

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

Server.RegisterTool('add', 'Add two numbers and return the sum',
  TAddArgs, TSumResult, AddHandler)
  .Title('Adder').ReadOnlyHint.IdempotentHint;
```

Adding 19 and 23 returns text and `structuredContent` with `sum` set to 42.

## A tool that asks the user something (MRTR)

`greet_user` declares no arguments. It returns `input_required` with
a form. The client collects the answer and retries the same call.

```pascal
function GreetUserHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Content: TJSONObject;
begin
  Content := MCPElicitationContent(ACtx, 'who');
  if Content = nil then                       // round 1: ask
    Exit(MCPInputRequired(TJSONObject.Create(['who',
      MCPElicitFormRequest('Who should be greeted?',
      ObjectSchema.AddString('name', 'Name of the person to greet'))]),
      'greet-round-1'));
  // round 2: the answer arrived on ACtx
  Result := MCPTextResult('Hello, ' + Content.Get('name', 'stranger') + '!');
end;

Server.RegisterTool('greet_user',
  'Greet a person; asks who to greet via elicitation (MRTR)',
  '{"type":"object"}', GreetUserHandler)
  .RequiresClientCapability('elicitation');
```

`RequiresClientCapability` rejects stateless clients without elicitation
before dispatch. Classic clients skip that check and receive no input
requests. For conditional input or specific elicitation modes, see
[Tools](tools.md#asking-the-client-for-more-input-mrtr).

## A prompt with arguments

```pascal
function GreetPromptHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TJSONArray;
begin
  Result := MCPMessages([MCPUserMessage(
    'Compose a short, friendly greeting for ' +
    AArguments.Get('name', 'the user') + '.')]);
end;

Server.RegisterPrompt('greet', 'Compose a friendly greeting',
  PromptArguments.Add('name', 'Who to greet'), GreetPromptHandler);
```

## A static resource and a template

```pascal
Server.RegisterTextResource('mcp://pascal-mcp-sdk/greeting', 'greeting',
  'text/plain', 'Hello from pascal-mcp-sdk, a FreePascal MCP server.',
  'A static greeting resource');

function ShoutReader(const AUri: string; AVars: TJSONObject;
  const ACtx: TMCPRequestContext): TJSONArray;
begin
  Result := MCPTextContents(AUri, 'text/plain',
    UpperCase(AVars.Get('text', '')));
end;

Server.RegisterResourceTemplate('mcp://pascal-mcp-sdk/shout/{text}',
  'shout', 'text/plain', ShoutReader, 'Uppercase echo of {text}');
```

Reading `mcp://pascal-mcp-sdk/shout/hello` puts `hello` in `AVars`
under `text`. The reader returns `HELLO`.

## Driving it all by hand

To use the [stdio check](troubleshooting.md#test-greeting-without-a-client)
with this demo, run `./build/mcpdemo` and change the tool name to `add`
and the arguments to `{"a":19,"b":23}`. Expect `The sum is 42`.

For the [HTTP check](troubleshooting.md#test-greeting-over-http), start
`./build/mcpdemo --http 8080` first. In a second terminal, use the
same changes and set `Mcp-Name: add` to match the body.

See [mcpsmoke.pas](../../source/apps/mcpsmoke.pas) for working calls
and error cases in Pascal.
