# Prompts

A user chooses a reusable prompt in the client, fills in its arguments
and gets messages for the model. Register a function or an `of object`
method before serving.

## Registering a prompt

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

`PromptArguments.Add` takes a name, an optional description and a
required flag (default `True`). Clients can turn them into input fields.

```pascal
PromptArguments
  .Add('name', 'Who to greet')
  .Add('tone', 'Formal or casual', False)
```

For a prompt without inputs use `RegisterPrompt(Name, Description, Handler)`.
The handler receives string arguments in a `TJSONObject`. Return a
`TJSONArray` with `MCPMessages([...])`. Use `MCPUserMessage`,
`MCPAssistantMessage` or `MCPPromptMessage(Role, Text)` to set the role.

## A fuller prompt, end to end

This prompt requires a diff and defaults the optional `style` in the
handler. Separate messages keep the instruction apart from the material.

```pascal
function CommitMessagePrompt(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TJSONArray;
var
  Style: string;
begin
  Style := AArguments.Get('style', 'a conventional commit');
  Result := MCPMessages([
    MCPUserMessage('Write ' + Style + ' subject line for this diff, ' +
      'imperative mood, under 72 characters:'),
    MCPUserMessage(AArguments.Get('diff', ''))]);
end;

Server.RegisterPrompt('commit-message', 'Draft a commit subject for a diff',
  PromptArguments
    .Add('diff', 'The diff to describe')
    .Add('style', 'Commit style to use', False),
  CommitMessagePrompt);
```

When the user omits `style`, `prompts/get` returns these messages.

```json
{
  "jsonrpc": "2.0",
  "id": 4,
  "result": {
    "description": "Draft a commit subject for a diff",
    "messages": [
      {
        "role": "user",
        "content": {
          "type": "text",
          "text": "Write a conventional commit subject line for this diff, imperative mood, under 72 characters:"
        }
      },
      {
        "role": "user",
        "content": { "type": "text", "text": "- retries: 3\n+ retries: 5" }
      }
    ],
    "resultType": "complete",
    "_meta": {
      "io.modelcontextprotocol/serverInfo": {
        "name": "example-server", "version": "1.0.0"
      }
    }
  }
}
```

## Suggesting argument values

After registering the prompt, add a list or a handler for
`completion/complete`.

```pascal
Server.RegisterPrompt('greet', 'Compose a friendly greeting',
  PromptArguments.Add('name', 'Who to greet'), GreetPromptHandler);
Server.RegisterPromptCompletion('greet', 'name',
  ['Ada', 'Alan', 'Grace', 'Niklaus']);
```

Lists match prefixes using Unicode simple case folding for Latin,
Greek and Cyrillic letters. A [completion handler](../reference/server.md#argument-completion)
also sees the arguments already filled in.

## Error behaviour

`prompts/get` reports JSON-RPC errors. A missing required argument
returns `-32602` before the handler runs. An unknown name uses the
negotiated revision's error code. Other exceptions become internal
errors subject to [redaction](configuration.md#redacterrordetails).
Raise [`EMCPProtocolError`](../reference/server.md#answering-with-a-json-rpc-error)
to choose a code yourself.

## Prompts that need more input (MRTR)

Return `TMCPPromptResult` and request the missing input with
`MCPPromptInputRequired`.

```pascal
function PickTargetPrompt(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPPromptResult;
var
  Content: TJSONObject;
begin
  Content := MCPElicitationContent(ACtx, 'target');
  if Content = nil then
    Exit(MCPPromptInputRequired(TJSONObject.Create(['target',
      MCPElicitFormRequest('Which environment?',
      ObjectSchema.AddString('env', 'Environment name'))])));
  Result := MCPPromptMessagesResult(MCPMessages([MCPUserMessage(
    'Describe the ' + Content.Get('env', '?') + ' environment.')]));
end;
```

The client retries `prompts/get` with the answers. Read them from
`ACtx` using the same [client request helpers](../reference/client-requests.md)
as a tool.
