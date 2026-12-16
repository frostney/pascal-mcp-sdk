# Configuration

Configure `TMCPServer` after construction, before the first session.

```pascal
Server := TMCPServer.Create('my-server', '1.0.0');
Server.Instructions := 'Greets people. Use "greet" with a name.';
Server.CacheTtlMs := 60000;
Server.RedactErrorDetails := True;
```

Set the identity clients see in `serverInfo` on `server/discover` and
`initialize`. Use `Description` for people choosing a server. Icons must
use `https:` or `data:` URIs. See the [server reference](../reference/server.md).

```pascal
Server.Title := 'Greeter';                       // display name
Server.Description := 'Greets people by name.';  // for the people using it
Server.WebsiteUrl := 'https://example.com/greeter';
Server.AddIcon('https://example.com/greeter.png', 'image/png', '48x48');
```

## Instructions

Tell the model which tools to use and when. Clients can include this
text from `server/discover` or `initialize` in the model's context.

## CacheTtlMs and CacheScope

These hints apply to stateless discovery, list and read results
([SEP-2549](../internals/architecture.md#spec-grounding)).

| Property | Default | Allowed values |
| --- | --- | --- |
| `CacheTtlMs` | `300000` (5 minutes) | Nonnegative milliseconds |
| `CacheScope` | `'private'` | `'private'` or `'public'` |

A [dynamic resource reader](resources.md) defaults to `ttlMs: 0` so the
client revalidates each read. Set `.CacheTtlMs` on its registration if
you know how long the data stays fresh.

## RedactErrorDetails

By default (`False`), uncaught handler and dispatch exceptions send
their message to the client. Set `True` to return a generic error with
a reference such as `e-000001`. Look up that reference on stderr for
the exception class, message and location.

Keep secrets out of `MCPErrorResult` and `EMCPProtocolError`. Their
deliberate messages and data reach the client unchanged. On Unix the
first stderr write ignores SIGPIPE if the host left its default
disposition in place. The SDK preserves custom signal handlers.

## DualEra

By default (`True`), stdio accepts both [styles of request](first-conversation.md).

- A classic `initialize` negotiates `2024-11-05`, `2025-06-18` or `2025-11-25`.
- A stateless request carries `2026-07-28` in `_meta`.

Set `DualEra := False` to reject `initialize` with a diagnostic listing
the supported versions. Streamable HTTP always uses this mode.

## PageSize

`0` returns the whole list. To return up to 50 entries at a time, set

```pascal
Server.PageSize := 50;
```

This applies to `tools/list`, `resources/list`, `resources/templates/list`
and `prompts/list`. [Skills](skills.md) also pages `skills/list` and
`resources/directory/read`.

Each stateless page carries cache hints. While more entries remain,
pass `nextCursor` back as `cursor`. This opaque value stays valid for
the server's lifetime. A malformed cursor, a cursor from another list,
an invalid page boundary or any cursor with pagination disabled
returns `-32602`. See [pagination](https://modelcontextprotocol.io/specification/2026-07-28/server/utilities/pagination).

## requestState sealing

When a handler [asks for input](../reference/client-requests.md), the
client sends its `requestState` back in the next round. The SDK signs
that state with HMAC-SHA-256 and checks it before calling the handler
again. It binds the token to the server name, method, tool or prompt
name, a SHA-256 digest of the arguments and an expiry. A failed check
returns `-32602` ("Invalid or expired requestState"). Only stderr gives
the reason. See the [multi-round request rules](https://modelcontextprotocol.io/specification/2026-07-28/basic/patterns/mrtr).

`RequestStateTtlMs` defaults to `600000` (10 minutes). With no configured
keys, each instance creates a random 32-byte key at its first session.
Continuations then fail after a restart or on another instance. To
share them, use the same server `Name` and keys on every instance.
Here `LoadKey` is your own secret loader.

```pascal
Server.SetRequestStateKeys([LoadKey('MCP_STATE_KEY')]);  // >= 32 bytes
Server.RequestStateTtlMs := 120000;                      // two minutes
```

Use at least 32 cryptographically random bytes per key. The first key
signs and all keys verify. Finish each rotation step on every instance
before starting the next.

1. Set `[Old, New]` to accept both keys.
2. Set `[New, Old]` to sign new tokens with `New`.
3. Switch to `[New]` after the last old signer has stopped and its
   longest possible token lifetime has passed. Allow for clock skew.

Keep three limits in mind.

- Clients can read the state. Keep secrets out. For per-user actions,
  include the user identity and check it against the authenticated caller.
- The same retry can succeed repeatedly until expiry. Make side effects
  idempotent or record consumed IDs in your own store.
- When upgrading from unsealed state, drain active rounds or upgrade
  every instance together. Older handlers can receive tokens as plain
  state. New servers reject old state with `-32602`. Restart that request.

## Freeze semantics

Creating the first session freezes registrations, identity, settings
and keys. Both transports create sessions internally. Later writes raise
`EMCPServer: Server configuration is frozen after session creation`.
