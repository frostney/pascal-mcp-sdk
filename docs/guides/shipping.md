# Shipping Your Server

Ship one native executable per platform. For stdio, register its absolute
path in the client. For HTTP, run the executable as a service.

## Building for release

In the [Quick Start](quick-start.md) project, use the command for your
installation. With lwpt, run the release build.

```sh
lwpt build --mode release
```

With plain FPC, rebuild the units so a previous development build
cannot supply stale compiler settings.

```sh
mkdir -p build
(cd sdk && fpc @lwpt.cfg -B -O4 -dPRODUCTION -Xs -CX -XX \
  -FU../build -FE../build ../source/greeting.pas)
```

`-dPRODUCTION` switches `MCP.inc` to release settings, disabling range,
overflow and assertion checks and enabling auto-inlining. `-O4` optimizes
the code. `-Xs -CX -XX` strip and smart-link the executable.

## Runtime contract

- The client launches the stdio process and closes stdin to stop it.
  Let it exit on EOF. A restart loop interferes with the client.
- Reserve stdout for MCP. Send diagnostics to `MCPLogToStderr`.
- A client can restart the process between requests. Store durable data
  outside the process and pass handles in tool arguments and results.
- Supply credentials through the environment, using your client's
  secret storage where available.

## Client registration

[Register greeting](quick-start.md#register-the-server-with-an-mcp-client)
using the installed path. Clients that read `mcpServers` JSON can use
an entry like this.

```json
{
  "mcpServers": {
    "greeting": {
      "command": "/opt/greeting/bin/greeting"
    }
  }
}
```

Each launch creates a separate process. The client's `PATH` may differ
from your shell's.

## Deploying the HTTP binding

`TMCPHTTPServer` defaults to `127.0.0.1`, `POST /mcp` and a 4 MiB
body limit (`MaxBodyBytes`). It accepts stateless `2026-07-28` requests.
You own the process and must provide TLS and authentication beyond
loopback. See [HTTP deployment](deployment.md) for the program, container,
proxy settings and compatibility check.

To limit concurrent work, configure the transport before `Run`.
For example, allow 64 requests and 16 long-lived streams at once.

```pascal
Transport.MaxConcurrentRequests := 64;
Transport.MaxOpenStreams := 16;
```

Both limits default to zero (off). A full group returns HTTP 503.
A tool reporting progress uses one request slot. See the
[HTTP reference](../reference/server.md#streamable-http-transport)
for the stream methods and when slots are released.

## Library versioning

`lwpt add frostney/pascal-mcp-sdk@^6.0` selects compatible 6.x
releases. Adding a protocol revision can be a minor release. Dropping
a supported revision requires a [major release](../internals/releasing.md).

### Upgrading from 5.x

On FPC 3.3.1 build 17, [switch to build 18](#switching-from-fpc-331-build-17)
before upgrading. Record tools require it. You can stay on FPC 3.2.2
or 3.2.4 for the builder and class APIs.

With **lwpt**, set the SDK requirement to `frostney/pascal-mcp-sdk@^6.0`
in `lwpt.toml`. Run `lwpt install`, then `lwpt build --clean` and `lwpt test`.
Commit the updated manifest, lockfile, compiler configuration and any
tracked modules.

With **plain FPC**, fetch the new tag explicitly. The Quick Start clones
only one tag into `sdk`. From the project directory, run

```sh
git -C sdk fetch --depth 1 origin tag 6.0.0
git -C sdk checkout --detach 6.0.0
```

Then [recompile with `-B`](#building-for-release).

### Switching from FPC 3.3.1 build 17

Install [build 18](https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18)
and check that `fpc -iW` prints `3.3.1+18`. This is the supported 3.3.1
build for SDK 6. Rebuild the project and all dependencies in a clean
directory. Build 18 changed the
[compiled unit format](https://github.com/frostney/fpc-toolchain/blob/3.3.1-b18/versions/3.3.1/patches/README.md#custom-attributes).

[Record tools](../reference/record-tools.md) now require build 18.
Build 17 drops attributes from generic records, so the SDK stops at
registration to prevent a strict tool from accepting unknown keys.
Existing decimal strings in `[MCPUnsignedDefault]` still work.

### Upgrading from 4.x

SDK 6 keeps the 4.x tool APIs, protocol versions and `MCP.Testing`.
Since SDK 5, projects that use LWPT's `testing` package must declare it
themselves.

If your tests import `TestingPascalLibrary` and `lwpt.toml` omits
`testing`, add the [test dependency](testing.md#install-the-test-framework)
in the **same edit** as the SDK requirement. Make both changes before
running `lwpt install`.

Use the [5.x upgrade steps](#upgrading-from-5x) for the compiler,
SDK version and clean rebuild.

LWPT 0.12.1 can leave old files in `.lwpt/modules/testing` after an
upgrade. Check `lwpt.lock` and `lwpt.cfg` to see whether the package
is still in use.

If you use the built-in HTTP server, keep request data in local
variables or the session. A worker thread can now serve successive
connections. Both [capacity limits](../reference/server.md#streamable-http-transport)
default to off.

### Upgrading from 3.x

Follow the [4.x upgrade steps](#upgrading-from-4x). Also check the inputs
your clients send and the schemas your server registers. These rules
took effect in 4.x.

- Use a string or an integer for each [request ID](../reference/server.md#introspection-and-the-sans-io-seam).
  For [typed arguments](schemas.md#typed-argument-classes), match enum
  names exactly and keep bounded strings within their UTF-8 byte limit.
- Check integer defaults, inputs and structured results against the
  [inclusive bounds](schemas.md#the-enforced-subset). A result outside
  the supported schema becomes a tool error.
- Give each [URI template variable](resources.md#resource-templates)
  a distinct name. If two captures must match, compare them in the reader.
- Keep [elicitation forms](../reference/client-requests.md#request-entry-builders)
  flat. Use `AddMultiSelect` for a list of choices.

On FPC 3.2.2, keep JSON object keys within 255 decoded UTF-8 bytes
and URI template variable names within 255 bytes. FPC 3.2.4 and the
[pinned 3.3.1 build](https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18)
preserve longer names.
