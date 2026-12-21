# Code Style

> **Audience: contributors.** This describes the library's internals and toolchain; consumers only need the [guides](../guides/quick-start.md) and [reference](../reference/server.md) sections.

## Executive Summary

FPC 3.2.2, 3.2.4 and [3.3.1](https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18), Delphi mode, one shared flags block (`MCP.inc`), `lwpt
format` as the only formatting authority. Namespaced units
(`MCP.*.pas`) with co-located tests, `A`-prefixed parameters,
`F`-prefixed fields, explicit ownership comments on every fpjson
boundary, and spec citations next to protocol behaviour.

## Compiler surface

Every unit, test, and program under `source/` starts with
`{$I MCP.inc}` — `{$mode delphi}` (which already implies `{$H+}` and
advanced records, so neither is restated), `{$M+}`, and the PRODUCTION
flag block (checks on in dev, off with `-dPRODUCTION`). The `scripts/`
run-script wrappers are the exception: InstantFPC runs them without
project include paths, so they stay self-contained and set their own
mode. There are no per-unit compiler overrides; if a flag is worth
setting, it is worth centralising. That includes RTTI: the
published-property type info `MCP.Schema`'s argument classes rely on
comes from the global `{$M+}`, not from a directive at the
declaration.

## FPC pitfalls

Three traps this codebase has already hit — each carries in-repo
precedent, so follow the existing pattern rather than rediscovering it:

- **`const` record parameters may pass by value.** FPC is free to pass
  small records in registers, so `const` gives no aliasing guarantee: a
  method that mutates `Self` (like `TMCPSchema.Build` nilling its
  fields) would invalidate a copy, not the caller's record. Builder
  records whose consumption must reach the caller are taken `constref`
  — see the `RegisterTool`/`RegisterPrompt` overloads in `MCP.Server`
  and the "consumes schema builder" registration guards in
  `MCP.Server.Test` (v1.1.0 hardening, PR #30).
- **Mentioning a procedure variable calls it.** In Delphi mode a
  proc-var named in an expression is invoked, not read, so comparing a
  stored handler against a sentinel needs the raw pointer: read it
  through the field's address as `PPointer(@Field)^` — see the
  `SIG_DFL` comparison in `EnsureSigPipeIgnored` (`MCP.Server`).
- **Strings are UTF-8 under any locale, process-wide.** `MCP.JSONRPC`
  pins the string and file-system code pages to UTF-8 at
  initialization (#102), as Lazarus's UTF-8 RTL mode does, because
  under a non-UTF-8 locale (`LC_ALL=C`) the RTL would otherwise turn
  every non-ASCII character into `?`. A host program that links
  `MCP.JSONRPC` (through `MCP.Server` or a transport) gets the same
  setting; one using only `MCP.Schema` or `MCP.Content` does not. Bytes headed for the wire never pass
  through string concatenation with literals of another code page:
  build them by byte copies, as `MCP.Crypto`'s padding does, and test
  them under `LC_ALL=C`, which CI does.

## Naming and layout

- Units are namespaced `MCP.<Area>.pas`; tests co-located as
  `MCP.<Area>.Test.pas` (programs, discovered by `lwpt test`).
- Types `T`-prefixed (`TMCPServer`, `TMCPToolResult`), fields
  `F`-prefixed, parameters `A`-prefixed, exceptions `E`-prefixed
  (`EMCPServer`).
- Public API helpers are plain unit-level functions with an `MCP`
  prefix (`MCPTextResult`, `MCPTextContents`) so call sites read
  without qualification.
- Pre-commit runs `lwpt format` for whitespace and casing. The SDK opts
  into `sort-uses = true` to keep checking unit order on LWPT 0.12.1.
  Reordering can change initialization or which declaration a name
  resolves to. Qualify ambiguous names. When order matters, explain it
  in a comment inside the `uses` clause so the formatter preserves it.

## fpjson ownership discipline

fpjson is manual-memory: `TJSONObject.Add(name, data)` **takes
ownership**, `Find` returns a **borrowed** reference, `Clone` allocates.
Every API boundary that passes `TJSONData` states its ownership rule in
a comment at the declaration (see `TJSONRPCMessage`,
`TMCPToolResult`, the `Register*` overloads). New code follows suit:
a reader should never have to guess who frees.

House rules distilled:

- Builders return owned trees; the caller (or the object they are added
  to) frees them.
- Handler inputs (`AArguments`, `Ctx.ClientCapabilities`) are borrowed:
  valid for the call, never freed, never retained.
- `try/finally` around every owned allocation whose scope can raise.

## Protocol code

- Behaviour mandated by the MCP spec carries a citation (spec page +
  verification date) in the unit header or at the rule — see
  `MCP.Protocol` and `MCP.Transport.Stdio`.
- Error-channel policy is fixed: **protocol errors** (malformed
  requests, unknown methods/tools/resources, bad metadata) are JSON-RPC
  errors with the spec's codes; **execution errors** (handler failures,
  bad argument values) are in-band `isError: true` results. New surface
  keeps that line.

## Tests

- Suites use lwpt's `TestingPascalLibrary` (`TTestSuite`, fluent
  `Expect<T>(...).ToBe(...)`).
- Test names state the rule being proven, spec-style
  (`'null id → -32600 (MCP forbids null ids)'`), so a failing run reads
  as a conformance report.
- Wire-level JSON fixtures are written inline as strings — what goes on
  the wire is what the test shows.
- Live-socket suites: a server close with unread inbound bytes sends
  RST, and the peer's kernel may then discard the response it had
  already buffered — so refusal paths must be asserted with a client
  that sends nothing the server won't read (measured as a ~0.5%
  flake before `PostWithUnsentBody` in the HTTP suite; see #45).
