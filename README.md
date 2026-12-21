# pascal-mcp-sdk

Build [Model Context Protocol](https://modelcontextprotocol.io) servers in
Free Pascal. Expose tools, resources and prompts over stdio or Streamable
HTTP on Linux, macOS and Windows. The SDK uses only packages shipped with FPC.

**[Build your first server](docs/guides/quick-start.md)** with lwpt or
plain FPC. Call `greet` from Claude Code, Codex, Grok Bot, Antigravity or T3 Code.

## Install

SDK 6.0.0 supports FPC 3.2.2, 3.2.4 and
[3.3.1 build 18 from fpc-toolchain](https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18).

Upgrading from [SDK 5.x](docs/guides/shipping.md#upgrading-from-5x)
or [SDK 4.x](docs/guides/shipping.md#upgrading-from-4x)?

To add the SDK to a [lwpt](https://github.com/frostney/lwpt) project, run

```sh
lwpt add frostney/pascal-mcp-sdk@^6.0
```

## Register a tool

Given a `TMCPServer` and a handler named `Greet`, register the tool and
start serving requests. The SDK checks the required `name` argument
before calling your handler.

```pascal
Server.RegisterTool('greet', 'Greet someone by name',
  ObjectSchema.AddString('name', 'Who to greet'), Greet);
RunMCPStdioServer(Server);
```

The [Quick Start](docs/guides/quick-start.md) includes the complete program.
With SDK 6 and FPC `3.3.1+18`, you can also define the schema and
handler input with one [annotated record](docs/reference/record-tools.md).
For a larger example, see [mcpdemo](source/apps/mcpdemo.pas) and the
[cookbook](docs/guides/cookbook.md).

## Documentation

- [Guides and API reference](https://frostney.github.io/pascal-mcp-sdk/docs/)
- [Compare MCP server performance on macOS and Linux](https://frostney.github.io/pascal-mcp-sdk/benchmarks/)
- [Run the benchmarks locally](tools/benchmarks/README.md) with one Pascal compiler or all six builds
- [Protocol coverage](docs/reference/protocol-coverage.md) — both transports
  support `2026-07-28`. Stdio also accepts the classic `initialize` handshake.
- [Deploy over HTTPS](docs/guides/deployment.md) — deploy a Docker image
  on Vercel or Railway with authentication.
- [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [MIT license](LICENSE)
