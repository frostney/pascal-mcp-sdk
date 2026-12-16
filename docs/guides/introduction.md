# MCP for Pascal developers

The [Model Context Protocol](https://modelcontextprotocol.io) (MCP)
lets an application like Claude Code or Codex call a Pascal function.
You write the **server**. The application, called the **host**, runs
an MCP **client** that finds and calls your functions.

## What can a server offer?

| Capability | When to use it | Example |
| --- | --- | --- |
| [Tool](tools.md) | The model needs to perform an action or calculation | Look up an order |
| [Resource](resources.md) | The client needs data it can read by URI | Read a report |
| [Prompt](prompts.md) | The user wants a reusable task with arguments | Summarize a report for a given audience |

## What happens during a tool call?

1. You register a tool with a name, a description, an input schema
   and a Pascal handler. The description helps the model choose it.
2. The host starts your executable. Its client asks for `tools/list`.
   The SDK returns the tool descriptions and schemas.
3. You ask for a greeting. The model proposes `greet` with `name` set
   to `Ada`. If permitted, the client sends `tools/call`.
4. The SDK checks the arguments and calls your handler. The client
   passes the result, `Hello, Ada!`, back to the model.
5. When the host closes stdin, the server exits.

The SDK handles JSON-RPC and protocol versions. With **stdio**, messages
travel over stdin and stdout. With [Streamable HTTP](deployment.md),
you run a service that accepts POST requests.

[Build the greeting server](quick-start.md) or
[see a captured conversation](first-conversation.md).
