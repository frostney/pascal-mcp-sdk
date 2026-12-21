# Documentation

[Build your first server](guides/quick-start.md) and call `greet` from
one of five MCP clients. New to MCP? The
[introduction](guides/introduction.md) explains how a client uses your Pascal code.

## Guides

| I want to… | Start here |
| --- | --- |
| See a client call a tool | [Your first conversation](guides/first-conversation.md) · [Cookbook](guides/cookbook.md) |
| Define inputs and results | [Tools](guides/tools.md) · [Schemas](guides/schemas.md) · [Images](guides/images.md) |
| Share data or reusable instructions | [Resources](guides/resources.md) · [Prompts](guides/prompts.md) · [Skills](guides/skills.md) |
| Add interactive or background work | [MCP Apps](guides/mcp-apps.md) · [Events](guides/events.md) · [Tasks](guides/tasks.md) |
| Diagnose a request | [Progress and logging](guides/progress-and-logging.md) · [Testing](guides/testing.md) · [Troubleshooting](guides/troubleshooting.md) |
| Run the server outside my editor | [Configuration](guides/configuration.md) · [Shipping](guides/shipping.md) · [HTTP deployment](guides/deployment.md) |
| Compare startup, tool calls, HTTP, streaming and memory | [MCP server benchmarks on macOS and Linux](https://frostney.github.io/pascal-mcp-sdk/benchmarks/) |

## Reference

- [Server API](reference/server.md) — registrations, options and lifecycle.
- [Record tools](reference/record-tools.md) — derive tool schemas from annotated records.
- [Results and content](reference/results.md) — helpers for building responses.
- [Client requests](reference/client-requests.md) — ask for input, sampling or roots.
- [Test client](reference/test-client.md) — exercise handlers in process.
- [Protocol coverage](reference/protocol-coverage.md) — supported revisions and limits.

## Contributing

Start with [Contributing](internals/contributing.md). See also
[architecture](internals/architecture.md), [code style](internals/code-style.md),
[tooling](internals/tooling.md) and [releasing](internals/releasing.md).
