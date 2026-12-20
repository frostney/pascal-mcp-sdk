# Testing Your Server

Use `TMCPTestClient` from `MCP.Testing` to call your server in process.
It adds request metadata, parses replies, captures notifications and
can answer input requests with data you supply.

## Install the test framework

The SDK ships `MCP.Testing`. The example below also uses
`TestingPascalLibrary` from LWPT. Applications that do not use this
framework need no changes.

SDK 4.0.0 and 4.0.1 already supply `testing` at 0.10.1. Skip the next
manifest entry while using either release. When upgrading to a revision
that declares `testing` under `[dev-dependencies]`, update the SDK
requirement and add the entry below **in the same edit**. Run
`lwpt install` once after both changes. Installing the new pin with the
older SDK would request two incompatible versions.

With LWPT 0.12.1, add this entry to your project's `lwpt.toml`. Reuse
the existing section if you already have one.

```toml
[dev-dependencies]
testing = { source = "frostney/lwpt", version = "0.12.1", include = ["packages/testing/**"], exclude = ["**/*.Test.pas"] }
```

Run `lwpt install` and commit the updated manifest, lockfile, compiler
configuration and installed dependencies. With a plain FPC checkout
of the SDK, add `-Fusdk/.lwpt/modules/testing/packages/testing/source`
alongside `-Fusdk/source/units` when compiling tests.

## A first test

Register the tools before creating the client. The SDK runs
[this test](../../source/units/MCP.Testing.Guide.Test.pas)
with `lwpt test`, using `{$I MCP.inc}` for the compiler settings.

```pascal
program MyServer.Test;

{$mode delphi}{$H+}

uses
  SysUtils,

  fpjson,
  MCP.Protocol,
  MCP.Schema,
  MCP.Server,
  MCP.Testing,
  TestingPascalLibrary;

function AddHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  Result := MCPTextResult(IntToStr(AArguments.Get('a', 0) +
    AArguments.Get('b', 0)));
end;

// In your project this lives with your tools.
procedure RegisterMyTools(AServer: TMCPServer);
begin
  AServer.RegisterTool('add', 'Add two integers',
    ObjectSchema.AddInteger('a').AddInteger('b'), AddHandler);
end;

type
  TMyToolsSuite = class(TTestSuite)
  private
    FServer: TMCPServer;
    FClient: TMCPTestClient;
  protected
    procedure BeforeEach; override;
    procedure AfterEach; override;
  public
    procedure SetupTests; override;
    procedure TestAdd;
  end;

procedure TMyToolsSuite.BeforeEach;
begin
  FServer := TMCPServer.Create('my-server', '1.0.0');
  RegisterMyTools(FServer);
  FClient := TMCPTestClient.Create(FServer);
end;

procedure TMyToolsSuite.AfterEach;
begin
  FreeAndNil(FClient);
  FreeAndNil(FServer);
end;

procedure TMyToolsSuite.TestAdd;
var
  Response: TJSONObject;
begin
  Response := FClient.CallTool('add', '{"a":2,"b":3}');
  try
    Expect<string>(Response.FindPath('result.content[0].text').AsString)
      .ToBe('5');
  finally
    Response.Free;
  end;
end;

procedure TMyToolsSuite.SetupTests;
begin
  Test('add sums its arguments', TestAdd);
end;

begin
  TestRunnerProgram.AddSuite(TMyToolsSuite.Create('Guide: my tools'));
  TestRunnerProgram.Run;
end.
```

Free each ordinary response. Check `result` on success and `error` for
protocol errors such as an unknown tool. Malformed JSON in the test
raises `EMCPTesting`.

## The helpers

| Method | Sends |
| --- | --- |
| `Discover` | `server/discover` |
| `ListTools`, `ListResources`, `ListResourceTemplates`, `ListPrompts` | One page of the corresponding list |
| `CallTool(Name, ArgumentsJson)` | `tools/call` |
| `ReadResource(Uri)` | `resources/read` |
| `GetPrompt(Name, ArgumentsJson)` | `prompts/get` |
| `Complete(RefJson, Argument, Value)` | `completion/complete` |
| `Request(Method, ParamsJson)` | Any other method with `_meta` added |

## Visiting every page

Set `Server.PageSize` before creating the client. A list call returns
one page. Pass a visitor and a `TStringList` from `Classes` to `WalkPages`
to collect entries from every page.

```pascal
procedure CollectTools(Page: TJSONObject; Data: Pointer);
var
  Tools: TJSONArray;
  I: Integer;
begin
  Tools := TJSONArray(Page.FindPath('result.tools'));
  for I := 0 to Tools.Count - 1 do
    TStrings(Data).Add(TJSONObject(Tools.Items[I]).Get('name', ''));
end;
```

Call `FClient.WalkPages('tools/list', CollectTools, Names)`. Copy values
you need because the client owns the responses. The walker follows
cursors past empty pages and rejects repeated cursors. It also handles
`resources/list`, `resources/templates/list` and `prompts/list`.

## Stepping through a stream

Use `OpenStream` for `subscriptions/listen` or `events/stream`.
With [Tasks](tasks.md) enabled and the extension declared, open a
subscription with an empty filter. Declare `Stream` as `TMCPTestStream`.

```pascal
Stream := FClient.OpenStream('subscriptions/listen', '{"notifications":{}}');
try
  Stream.Step;
  Expect<Boolean>(Pos('notifications/subscriptions/acknowledged',
    Stream.Frames[0]) > 0).ToBe(True);
  FClient.ListTools.Free;
  Stream.Close;
  Expect<Boolean>(Stream.Finished).ToBe(True);
finally
  Stream.Free;
end;
```

The stream stores raw lines separately from `FClient.Notifications`.
Call `Cancel` to simulate a disconnect. See
[stream ownership and clock rules](../reference/test-client.md#opening-a-stream).

## Client capabilities and identity

Requests declare no capabilities by default. Set the ones you need and
the name the handler sees as `ACtx.ClientName`.

```pascal
FClient.SetClientCapabilities('{"elicitation":{},"sampling":{}}');
FClient.ClientName := 'my-suite';
```

## Notifications

Set `ProgressToken` or `LogLevel` to opt in on every request.
[The demo's echo tool](cookbook.md#a-tool-with-progress-and-log-notifications)
reports progress twice and logs once.

```pascal
FClient.ProgressToken := 't1';
FClient.LogLevel := 'info';
Response := FClient.CallTool('echo', '{"message":"hi"}');
Response.Free;
Expect<Integer>(FClient.Notifications.Count).ToBe(3);
```

`Notifications` holds the last call's messages in order across all
input rounds. `LastResponseLine` gives the final raw response.

## Input-required rounds

Match each canned answer to the request key. `CallTool` and `GetPrompt`
retry with the echoed `requestState`. For example, test
[`greet_user`](cookbook.md#a-tool-that-asks-the-user-something-mrtr).

```pascal
FClient.SetClientCapabilities('{"elicitation":{}}');
FClient.AnswerInput('who', '{"action":"accept","content":{"name":"Ada"}}');
Response := FClient.CallTool('greet_user');
try
  Expect<string>(Response.FindPath('result.content[0].text').AsString)
    .ToBe('Hello, Ada!');
finally
  Response.Free;
end;
```

A missing answer or the ten-round limit returns the latest
`input_required` response for your assertions.

## Tasks

For [background tools](tasks.md), give the returned `taskId` to
`AwaitTask`. It polls and supplies canned answers. Put `cthreads`
first on Unix because the handler runs in a worker thread.

```pascal
FClient.SetClientCapabilities('{"elicitation":{},' +
  '"extensions":{"io.modelcontextprotocol/tasks":{}}}');
FClient.AnswerInput('confirm', '{"action":"accept","content":{"confirm":true}}');
Response := FClient.CallTool('delete_file', '{"filename":"a.txt"}');
try
  TaskId := Response.FindPath('result.taskId').AsString;
finally
  Response.Free;
end;
Response := FClient.AwaitTask(TaskId);
try
  Expect<string>(Response.FindPath('result.status').AsString)
    .ToBe('completed');
  Expect<string>(Response.FindPath('result.result.content[0].text').AsString)
    .ToBe('Deleted a.txt');
finally
  Response.Free;
end;
```

## What it does not cover

The [test client](../reference/test-client.md) exercises handlers,
schemas and results. Check transport framing separately with the
SDK's `mcpsmoke` and transport suites.
