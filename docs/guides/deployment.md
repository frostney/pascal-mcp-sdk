# Deploying the HTTP binding

Use Streamable HTTP when the server runs on a host you manage. It accepts
stateless `2026-07-28` requests at `POST /mcp`. If a client starts with
`initialize`, use [stdio](quick-start.md) instead.

## The server program

Start with the [Quick Start](quick-start.md) project. Keep `Greet` and
the tool registration. Replace the `uses` clause in `source/greeting.pas`.
On Unix, `cthreads` must come first.

```pascal
uses
  {$IFDEF UNIX} cthreads, {$ENDIF}
  SysUtils, fpjson,
  MCP.Protocol, MCP.Schema, MCP.Server, MCP.Transport.HTTP;
```

Add `Transport: TMCPHTTPServer;` below `Server: TMCPServer;` in the
`var` block. Replace `RunMCPStdioServer(Server);` with the following.

```pascal
Transport := TMCPHTTPServer.Create(Server);
try
  if GetEnvironmentVariable('BIND_ALL') = '1' then
    Transport.Address := '0.0.0.0';
  Transport.Port := StrToIntDef(GetEnvironmentVariable('PORT'), 8080);
  Transport.Run;
finally
  Transport.Free;
end;
```

[Rebuild](quick-start.md#build) and run `./build/greeting`. Leave it
running on `127.0.0.1:8080`. In another terminal,
[call greet over HTTP](troubleshooting.md#test-greeting-over-http).

## The Docker image

For the plain FPC project, save this `Dockerfile` beside `sdk/` and
`source/`. The container listens on all interfaces so Docker can forward
traffic to it. Publish only on loopback until you have a proxy.

```dockerfile
FROM debian:bookworm-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
    fp-compiler fp-units-fcl libc6-dev
WORKDIR /src
COPY sdk/lwpt.cfg sdk/
COPY sdk/source/units sdk/source/units
COPY source/greeting.pas source/
RUN mkdir build && cd sdk && fpc @lwpt.cfg -O4 -dPRODUCTION -Xs -CX -XX \
    -FU../build -FE../build ../source/greeting.pas

FROM debian:bookworm-slim
COPY --from=build /src/build/greeting /usr/local/bin/greeting
ENV BIND_ALL=1 PORT=8080
EXPOSE 8080
USER nobody
CMD ["greeting"]
```

Stop the local process before running the container on the same port.

```sh
docker build -t greeting .
docker run --rm -p 127.0.0.1:8080:8080 greeting
```

## Choosing a host

- On a VPS, run the binary on loopback behind a reverse proxy. For long
  calls on container hosts such as Fly.io or Railway, check the host's
  request and idle timeouts, including for server-sent events (SSE).
- On [Vercel](https://vercel.com/docs/functions/runtimes/container),
  use `Dockerfile.vercel` and set `PORT=8080` in the project settings.
  Allow for cold starts and the function duration limit, even for SSE.

One SSE stream lasts for one request. Instances may restart or run
concurrently. Keep state that must survive in a shared store and pass
an explicit handle in tool arguments.

## TLS, auth, and the proxy in front

- The SDK serves plain HTTP without authentication. Terminate TLS and
  authenticate requests at the edge. Forward `Mcp-*` headers and disable
  response buffering for SSE (`proxy_buffering off;` in nginx).
- Add each trusted browser origin to `Transport.AllowedOrigins` before
  `Run`. The SDK accepts loopback origins and requests without `Origin`.
  This check cannot authenticate a caller. Handle CORS preflight at the
  proxy because the binding returns `405` for `OPTIONS`.
- For graceful shutdown, have a signal handler set a flag. Call `Stop`
  from a regular thread so `Run` returns. Allow time for active requests
  to finish before the host terminates the process.

## Registering the deployed server

1. [Test the endpoint](troubleshooting.md#test-greeting-over-http) with
   the deployed HTTPS URL and the credentials required by your proxy.
   Expect `Hello, Ada!`. This checks your server and proxy.
2. In [Grok Bot](https://docs.grok.com/grok-bot/computer-and-apps),
   open **Connect apps → Add a custom connector**. Give it a name,
   choose **Remote HTTPS**, set **Server URL** to your full endpoint
   (for example `https://example.com/mcp`), configure authentication
   and choose **Add plugin**.
3. [Ask the Bot to call greet](quick-start.md#call-the-tool). Check
   the tool activity and result. Grok documents the connector types
   without promising a protocol revision. A client that sends
   `initialize` will get [HTTP 404 and `-32601`](troubleshooting.md#http-returns-404-on-initialize).
   Use **Command** on the Bot's computer in that case.

For a working stateless client, see the SDK's
[TypeScript HTTP test](../../tools/interop-ts/http-interop.mjs).
