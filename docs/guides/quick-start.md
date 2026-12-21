# Quick Start

Build a Pascal server, register it with an MCP client and get
`Hello, Ada!` from your first `greet` call.

## Choose where to build

Build on the computer where your client will start the server. For
**Grok Bot**, open the
[Bot's cloud computer](https://docs.grok.com/grok-bot/computer-and-apps)
and build there. A path on your laptop won't work there.

Install [Free Pascal](https://www.freepascal.org/download.html) with its FCL
packages (`apt install fpc` on Debian or `brew install fpc` on macOS).
With SDK 5.0.0, use FPC 3.2.2, 3.2.4 or
[3.3.1 build 18 from fpc-toolchain](https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18).
Run `fpc -iW` to check. Build 18 prints `3.3.1+18`. Switching from build 17?
[Rebuild all units in a clean directory](shipping.md#switching-from-fpc-331-build-17).

## Get the library

These commands use a POSIX shell. Start in a new directory.

```sh
mkdir greeting
cd greeting
```

Choose [lwpt](https://github.com/frostney/lwpt/releases)
(`brew install frostney/tap/lwpt` on macOS) or plain FPC with Git.
Use the same option in the build step.

### Install with lwpt

```sh
lwpt init --yes
lwpt add frostney/pascal-mcp-sdk@^5.0
```

### Install with plain FPC

```sh
mkdir -p source build
git clone --depth 1 --branch 5.0.0 https://github.com/frostney/pascal-mcp-sdk.git sdk
```

## Write your own server

Save one version as `source/greeting.pas`, replacing the file if lwpt
created it. Keep stdout free for the protocol. Use `MCPLogToStderr`
for diagnostics.

### Schema builder

This version works on all supported compilers.

```pascal
program greeting;

{$mode delphi} {$H+}

uses
  fpjson,
  MCP.Protocol, MCP.Schema, MCP.Server, MCP.Transport.Stdio;

function Greet(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  Result := MCPTextResult('Hello, ' + AArguments.Get('name', '') + '!');
end;

var
  Server: TMCPServer;
begin
  Server := TMCPServer.Create('greeting', '1.0.0');
  try
    Server.RegisterTool('greet', 'Greet someone by name',
      ObjectSchema.AddString('name', 'Who to greet'), Greet);
    RunMCPStdioServer(Server);
  finally
    Server.Free;
  end;
end.
```

`AddString` makes `name` required. The SDK checks it before calling `Greet`.

### Annotated records

Use FPC `3.3.1+18`. The field name and its Pascal type define the input
schema. Enable field RTTI before declaring the record and before the
first use of each [generic record](../reference/record-tools.md#declare-fields).

```pascal
program greeting;

{$mode delphi} {$H+}

uses
  MCP.RecordSchema, MCP.Server, MCP.Transport.Stdio;

type
  {$RTTI EXPLICIT FIELDS([vcPublic])}
  TGreetArgs = record
  public
    [MCPDescription('Who to greet')]
    name: string;
  end;
  {$RTTI INHERIT}

function Greet(const AArgs: TGreetArgs): string;
begin
  Result := 'Hello, ' + AArgs.name + '!';
end;

var
  Server: TMCPServer;
  Tools: TMCPTools;
begin
  Server := TMCPServer.Create('greeting', '1.0.0');
  try
    Tools := MCPTools(Server);
    Tools.RegisterText<TGreetArgs>('greet', 'Greet someone by name', Greet);
    RunMCPStdioServer(Server);
  finally
    Server.Free;
  end;
end.
```

The SDK requires `name` before it calls `Greet`. For defaults, nested
inputs and typed results, see [Schemas](schemas.md#search-with-records).

## Build

Both paths produce `build/greeting`. The client starts it for you.
If you launch it yourself, it waits for input.

### Build with lwpt

```sh
lwpt build
```

### Build with plain FPC

```sh
(cd sdk && fpc @lwpt.cfg -FU../build -FE../build ../source/greeting.pas)
```

## Register the server with an MCP client

Run the step for your client from the `greeting` directory.

### Claude Code

```sh
claude mcp add greeting -- "$PWD/build/greeting"
```

[Claude Code](https://code.claude.com/docs/en/mcp) registers the server
for this project. Check for `Connected` with `claude mcp get greeting`.

### Codex

```sh
codex mcp add greeting -- "$PWD/build/greeting"
```

[Codex](https://developers.openai.com/codex/mcp/) saves the server in
your user configuration. Check the path with `codex mcp get greeting`
and open `/mcp` in a new session to see the tools.

### Grok Bot

On the Bot's cloud computer, print the server path.

```sh
printf '%s\n' "$PWD/build/greeting"
```

In the [Grok Bot desktop app](https://docs.grok.com/grok-bot/computer-and-apps),
open **Connect apps →
Add a custom connector**. Name it `greeting`, choose **Command**, paste
the path into **Command**, leave **Arguments** empty and choose **Add
plugin**. This shares the connector across your Bots.

For a hosted server instead of the Bot's cloud computer, see
[Remote HTTPS and its compatibility check](deployment.md#registering-the-deployed-server).

### Antigravity

Open the `greeting` folder in [Antigravity](https://antigravity.google/docs/mcp/).
Trust the workspace to enable local servers. In a shell there, run

```sh
mkdir -p .agents
printf '%s\n' "$PWD/build/greeting"
```

Save the following in `.agents/mcp_config.json`, replacing the example path
with the one you printed. If the file exists, add just the `greeting` entry
to `mcpServers`.

```json
{
  "mcpServers": {
    "greeting": {
      "command": "/path/to/greeting/build/greeting"
    }
  }
}
```

Start `agy` in this folder and use `/mcp` to inspect tools. The command
`agy mcp add` registers servers globally.

- In the app, open **Customizations → Installed → MCP Servers**.
- In the IDE's agent panel, open **… → MCP Servers → Manage MCP Servers**.

### T3 Code

Open `greeting` as a [T3 Code](https://t3.codes/docs/tools) project.
In the project terminal, print the server path.

```sh
printf '%s\n' "$PWD/build/greeting"
```

Ask the agent to register the server, substituting the path you printed.

> Add an MCP server named greeting for this project only. Run
> /path/to/greeting/build/greeting over stdio with no arguments.

Select the project in **Settings → Tools** to check or remove the server.
Adding it at the environment level shares it across projects. Start a
new thread in the project to load the tool.

## Call the tool

Ask your client to call the tool in a new chat.

> Call the greeting server's greet tool with name Ada. Show me the tool result.

Approve the call if prompted. Look for `Hello, Ada!` in the `greet`
tool result. A greeting written by the model alone doesn't test the server.

If the tool is missing, [test the binary directly](troubleshooting.md#test-greeting-without-a-client).
Next, try [typed arguments](schemas.md#typed-argument-classes) or
[test your server in Pascal](testing.md). Check [client support](https://docs.grok.com/grok-bot/mcp)
before [adding resources](resources.md) or [prompts](prompts.md).
Grok Bot supports tools but doesn't expose prompts or general resource browsing.
