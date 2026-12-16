# Quick Start

Build a Pascal server, register it with an MCP client and get
`Hello, Ada!` from your first `greet` call.

## Choose where to build

Use a shell on the computer that will run the server. For Claude Code or
Codex, that's usually your own machine. For **Grok Bot**, open the
[Bot's cloud computer](https://docs.grok.com/grok-bot/computer-and-apps)
and build there. A path on your laptop won't work there.

Install [Free Pascal](https://www.freepascal.org/download.html) with its FCL
packages (`apt install fpc` on Debian or `brew install fpc` on macOS).
Use FPC 3.2.2 or 3.2.4 for SDK 4.0.0. The development branch also tests
[FPC 3.3.1, build 17](https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b17).
Check your compiler with `fpc -iW`.

## Get the library

These commands use a POSIX shell. Start in a new directory.

```sh
mkdir greeting
cd greeting
```

Choose [lwpt](https://github.com/frostney/lwpt/releases)
(`brew install frostney/tap/lwpt` on macOS) or plain FPC with Git.
Use the same option in the build step.

| lwpt | Plain FPC |
| --- | --- |
| `lwpt init --yes && lwpt add frostney/pascal-mcp-sdk@^4.0` | `mkdir -p source build && git clone --depth 1 https://github.com/frostney/pascal-mcp-sdk.git sdk` |

## Write your own server

Save this as `source/greeting.pas`, replacing the file if lwpt created it.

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
Keep stdout free for the protocol. Use `MCPLogToStderr` for diagnostics.

## Build

| lwpt | Plain FPC |
| --- | --- |
| `lwpt build` | `(cd sdk && fpc @lwpt.cfg -FU../build -FE../build ../source/greeting.pas)` |

Both paths produce `build/greeting`. The client starts it for you.
If you launch it yourself, it waits for input.

## Register the server with an MCP client

Run the command for your client from the `greeting` directory.

| Claude Code | Codex | Grok Bot |
| --- | --- | --- |
| `claude mcp add greeting -- "$PWD/build/greeting"` | `codex mcp add greeting -- "$PWD/build/greeting"` | `printf '%s\n' "$PWD/build/greeting"` |

- **[Claude Code](https://code.claude.com/docs/en/mcp)** registers the
  server for this project. Check for `Connected` with `claude mcp get greeting`.
- **[Codex](https://developers.openai.com/codex/mcp/)** saves the server
  in your user configuration. Check the path with `codex mcp get greeting`
  and open `/mcp` in a new session to see the tools.
- **[Grok Bot](https://docs.grok.com/grok-bot/computer-and-apps)** needs the
  absolute path printed on its computer. In the desktop app, open **Connect
  apps → Add a custom connector**. Name it `greeting`, choose **Command**,
  paste the path into **Command**, leave **Arguments** empty and choose
  **Add plugin**. This shares the connector across your Bots. For a hosted
  server, see [Remote HTTPS and its compatibility check](deployment.md#registering-the-deployed-server).

## Call the tool

In a new chat with the server enabled, ask the client to use the tool.

> Call the greeting server's greet tool with name Ada. Show me the tool result.

Approve the call if prompted. Look for `Hello, Ada!` in the `greet`
tool result. A greeting written by the model alone doesn't test the server.

If the tool is missing, [test the binary directly](troubleshooting.md#test-greeting-without-a-client).
Next, try [typed arguments](schemas.md#typed-argument-classes) or
[test your server in Pascal](testing.md). Check [client support](https://docs.grok.com/grok-bot/mcp)
before [adding resources](resources.md) or [prompts](prompts.md).
Grok Bot supports tools but doesn't expose prompts or general resource browsing.
