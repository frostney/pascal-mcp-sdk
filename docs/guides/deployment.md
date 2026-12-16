# Deploying the HTTP binding

Deploy the [Quick Start](quick-start.md) greeting over Streamable HTTP.
The server accepts stateless `2026-07-28` requests at `POST /mcp`.
Put authentication and TLS in front of it. If your client needs
`initialize`, use [stdio](quick-start.md).

## The server program

Create a plain FPC project pinned to SDK `4.0.1` and save `source/greeting.pas` (`cthreads`
must come first on Unix because `TMCPHTTPServer` runs one thread per connection).

```sh
mkdir -p greeting-http/source greeting-http/build && cd greeting-http
git clone --depth 1 --branch 4.0.1 https://github.com/frostney/pascal-mcp-sdk.git sdk
```

```pascal
program greeting;

{$mode delphi} {$H+}

uses
  {$IFDEF UNIX} cthreads, {$ENDIF}
  SysUtils, fpjson,
  MCP.Protocol, MCP.Schema, MCP.Server, MCP.Transport.HTTP;

function Greet(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  Result := MCPTextResult('Hello, ' + AArguments.Get('name', '') + '!');
end;

var
  Server: TMCPServer;
  Transport: TMCPHTTPServer;
begin
  Server := TMCPServer.Create('greeting', '1.0.0');
  try
    Server.RegisterTool('greet', 'Greet someone by name',
      ObjectSchema.AddString('name', 'Who to greet'), Greet);
    Transport := TMCPHTTPServer.Create(Server);
    try
      if GetEnvironmentVariable('BIND_ALL') = '1' then
        Transport.Address := '0.0.0.0';
      Transport.Port := StrToIntDef(GetEnvironmentVariable('PORT'), 8080);
      WriteLn(StdErr, 'Starting greeting on port ', Transport.Port);
      Flush(StdErr);
      Transport.Run;
    finally
      Transport.Free;
    end;
  finally
    Server.Free;
  end;
end.
```

This example listens on `127.0.0.1:8080` by default. The container sets
`BIND_ALL=1` to listen on all IPv4 interfaces and reads the host's `PORT`.
To test without Docker,
[build with plain FPC](quick-start.md#build-with-plain-fpc), run `./build/greeting`, and
[test over HTTP](troubleshooting.md#test-greeting-over-http).

## The Docker image

Save `Dockerfile` beside `sdk/` and `source/`.

```dockerfile
FROM debian:bookworm-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
    fp-compiler fp-units-fcl libc6-dev \
  && rm -rf /var/lib/apt/lists/*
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

Save `.dockerignore` beside `Dockerfile`.

```text
build
.git
sdk/.git
```

The container runs as `nobody`. For deployment, copy only the build inputs
to a fresh folder. Vercel uploads source separately from the Docker build
and does not use `.dockerignore` to limit that upload.

```sh
mkdir ../greeting-stage
mkdir -p ../greeting-stage/source ../greeting-stage/sdk/source
cp .dockerignore Dockerfile ../greeting-stage/
cp source/greeting.pas ../greeting-stage/source/
cp sdk/lwpt.cfg ../greeting-stage/sdk/
cp -R sdk/source/units ../greeting-stage/sdk/source/
```

### Verify locally on Docker

Stop any native `./build/greeting` on `8080`, then build and run on loopback.

```sh
docker build -t greeting-http .
docker run --rm --init --name greeting-http -p 127.0.0.1:8080:8080 greeting-http
```

In a second terminal, run the three requests below. Look for `greeting`
in the discovery response, `greet` in the tool list and `Hello, Ada!` in
the last result. Keep this shell open to reuse `check_mcp` on your host.

```sh
check_mcp() (
  set -e
  for method in server/discover tools/list tools/call; do
    args=''
    if [ "$method" = tools/call ]; then
      args='"name":"greet","arguments":{"name":"Ada"},'
      set -- "$@" -H 'Mcp-Name: greet'
    fi
    body=$(cat <<EOF
{"jsonrpc":"2.0","id":"$method","method":"$method","params":{
  $args
  "_meta":{
    "io.modelcontextprotocol/protocolVersion":"2026-07-28",
    "io.modelcontextprotocol/clientCapabilities":{}
  }
}}
EOF
)
    "$@" -H 'Content-Type: application/json' \
      -H 'Accept: application/json, text/event-stream' \
      -H 'MCP-Protocol-Version: 2026-07-28' \
      -H "Mcp-Method: $method" --data-binary "$body"
    printf '\n'
  done
)
check_mcp curl -sS --fail-with-body http://127.0.0.1:8080/mcp
```

Stop the local server with `docker stop greeting-http` before reusing port 8080.

### Status codes and readiness checks

Use a TCP probe on the listening port. The SDK has no HTTP health route.
`GET /` returns `404`, and `GET` or `OPTIONS` on `/mcp` returns `405`.
The default body limit is 4 MiB (`413`). Mismatched `Mcp-*` headers
return `400` with `-32020`.

## Choosing a host

[Vercel](#deploying-to-vercel) builds the container and scales it down when idle.
[Railway](#deploying-to-railway) lets a proxy reach the server privately.
[Cloud Run](#cloud-run-compatibility-note) supports managed identity and TCP probes.
On a VPS, run the binary on loopback behind a reverse proxy.

One server-sent event (SSE) stream lasts for one request. Instances can
restart or run concurrently. Store durable state outside the process and
pass handles in tool arguments.

## Deploying to Vercel

Use [Container Runtime](https://vercel.com/docs/functions/runtimes/container)
(Beta) in a **new, disposable project**. A root `Dockerfile` works here.
If Vercel detects another framework, name the file `Dockerfile.vercel`
to select the Container preset.

Replace `your-team-slug` with your team.
From `greeting-http`, link only the staged files. Set the project's `PORT`
to match the non-root process. Vercel otherwise routes to port 80.

```sh
cd ../greeting-stage
TEAM=your-team-slug
NAME="greeting-test-$(openssl rand -hex 4)"
vercel project create "$NAME" --scope "$TEAM"
vercel link --yes --project "$NAME" --scope "$TEAM"
vercel project update "$NAME" --framework container --scope "$TEAM" --json
vercel env add PORT --environment production,preview --value 8080 --yes --scope "$TEAM"
vercel project protection enable "$NAME" --sso --scope "$TEAM"
vercel project protection "$NAME" --scope "$TEAM" --json
```

Check **Settings → Deployment Protection**. [Standard Protection](https://vercel.com/docs/deployment-protection)
must cover the generated URL. It leaves production domains public.

Vercel assigns the first deployment to Production. [Stage it without
assigning a domain](https://vercel.com/docs/deployments/promoting-a-deployment)
and leave it unpromoted. On a project that already has a deployment,
use a protected Preview instead (`vercel deploy --environment preview`).

```sh
vercel deploy --prod --skip-domain --scope "$TEAM"
```

Set `URL` to the generated HTTPS origin without a trailing slash.
Check that anonymous requests get a login redirect, `401` or `403`.

```sh
URL='https://your-deployment.vercel.app'
curl -sS -o /dev/null -w '%{http_code}\n' "$URL/mcp"
```

Once protected, use [vercel curl](https://vercel.com/docs/cli/curl) with
your CLI login and the `check_mcp` function from the local test.

```sh
check_mcp vercel curl /mcp --scope "$TEAM" --deployment "$URL" -- -sS --fail-with-body
```

If the CLI returns `401` just after deployment, check your team and URL,
then retry the check with protection enabled. Other MCP clients need
their own supported authentication method. Allow for cold starts and the
[function duration limit](https://vercel.com/docs/functions/limitations),
including for streamed responses.

For a temporary project, confirm the name and delete it after testing.
Check that the generated URL stops serving the tool.

```sh
vercel project delete "$NAME" --confirm-name "$NAME" --scope "$TEAM"
```

## Deploying to Railway

On [Railway](https://docs.railway.com/builds/dockerfiles), keep Pascal on
[private networking](https://docs.railway.com/networking/private-networking) without a public
domain and expose only an authenticated reverse proxy.

### Minimal authenticated front door

Create `front-door/` beside `greeting-http/` and save this as `front-door/Caddyfile`.
Caddy checks the bearer token, strips it before forwarding and flushes SSE immediately.

```text
{
  admin off
  auto_https off
}

:{$PORT:8080} {
  @healthz {
    method GET HEAD
    path /healthz
  }
  handle @healthz {
    respond "ok" 200
  }

  @authorized expression `{http.request.header.Authorization} == "Bearer " + "{$MCP_AUTH_TOKEN}"`
  handle @authorized {
    reverse_proxy {$UPSTREAM_URL} {
      header_up -Authorization
      flush_interval -1
    }
  }

  header WWW-Authenticate "Bearer"
  respond "Unauthorized" 401
}
```

Save this as `front-door/Dockerfile`. The process exits if either variable is empty.
Use a generated hexadecimal token so it can be interpolated into the Caddyfile.

```dockerfile
FROM caddy:2-alpine
COPY Caddyfile /etc/caddy/Caddyfile
USER nobody
CMD ["sh", "-c", "test -n \"$MCP_AUTH_TOKEN\" && test -n \"$UPSTREAM_URL\" && exec caddy run --config /etc/caddy/Caddyfile --adapter caddyfile"]
```

### Test the front door locally on Docker

From `greeting-http`, run both containers on a bridge with only the proxy on loopback. Expect
`200` on `/healthz` (proxy only), `401` without a valid token, and `check_mcp` output.

```sh
MCP_AUTH_TOKEN="$(openssl rand -hex 32)"
export MCP_AUTH_TOKEN
docker network create greeting-net && docker build -t greeting-front-door ../front-door
docker run -d --rm --init --name greeting-backend --network greeting-net greeting-http
docker run -d --rm --name greeting-proxy --network greeting-net -p 127.0.0.1:8080:8080 \
  -e MCP_AUTH_TOKEN -e UPSTREAM_URL=http://greeting-backend:8080 greeting-front-door
curl --retry 4 --retry-all-errors -fsS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/healthz
curl -sS -o /dev/null -w '%{http_code}\n' -X POST http://127.0.0.1:8080/mcp
check_mcp curl -sS --fail-with-body -H "Authorization: Bearer $MCP_AUTH_TOKEN" http://127.0.0.1:8080/mcp
docker stop greeting-proxy greeting-backend && docker network rm greeting-net
unset MCP_AUTH_TOKEN
```

### Deploy the pair to Railway

Use a fresh project in a workspace that can deploy. In the directory
containing `greeting-stage/` and `front-door/`, run these [Railway CLI](https://docs.railway.com/cli/up)
commands. Check the selected workspace before confirming creation.

```sh
railway init --name greeting-test
railway add --service greeting --variables PORT=8080
railway up ./greeting-stage --path-as-root --service greeting --ci
```

Keep `greeting` private, with no public domain or HTTP health check.
Check that the service has started and its private address is
`greeting.railway.internal`. The server listens on IPv4, so use an
environment with IPv4 private networking.

Create the proxy in the same environment. Generate a new token and keep
it in your secret store if you plan to keep the service.

```sh
railway add --service front-door --variables UPSTREAM_URL=http://greeting.railway.internal:8080
MCP_AUTH_TOKEN="$(openssl rand -hex 32)"
printf '%s' "$MCP_AUTH_TOKEN" | railway variable set MCP_AUTH_TOKEN --stdin --skip-deploys --service front-door
railway up ./front-door --path-as-root --service front-door --ci
```

Railway injects the proxy's `PORT`. Once both services are running,
generate a public HTTPS domain **only for the proxy**.

```sh
railway domain --service front-door
```

Use the generated domain below. Expect `200` on `/healthz` and `401` on
`/mcp` without credentials. The optional [health check](https://docs.railway.com/deployments/healthchecks)
only tests the proxy. Run all three requests to verify the Pascal service.

```sh
URL='https://your-service.up.railway.app'
curl -sS -o /dev/null -w '%{http_code}\n' "$URL/healthz"
curl -sS -o /dev/null -w '%{http_code}\n' -X POST "$URL/mcp"
check_mcp curl -sS --fail-with-body -H "Authorization: Bearer $MCP_AUTH_TOKEN" "$URL/mcp"
```

Use HTTPS from the start. Check the host's request and idle timeouts for
long calls. After a trial, delete the temporary project with both services
and its domain, run `unset MCP_AUTH_TOKEN` and check that the URL stops
serving the tool.

## Cloud Run compatibility note

The image fits [Google Cloud Run](https://docs.cloud.google.com/run/docs/container-contract)
unchanged. Build `linux/amd64` (`docker build --platform linux/amd64` on ARM). Cloud Run
injects `PORT` (default `8080`), terminates TLS, and uses a TCP startup probe needing no `2xx`
route. Protect with Cloud Run IAM (`--no-allow-unauthenticated`) or an authenticating front
door. [Request timeout](https://docs.cloud.google.com/run/docs/configuring/request-timeout)
defaults to 300s (up to 3600s, SSE included) with a 10s `SIGTERM` grace period.

## TLS, auth, and the proxy in front

- Terminate TLS and authenticate callers at the edge or proxy. Forward `MCP-Protocol-Version`,
  `Mcp-Method`, `Mcp-Name`, and `Mcp-Param-*`, and disable SSE buffering
  (`proxy_buffering off;` in nginx, `flush_interval -1` in Caddy).
- Add trusted browser origins to `Transport.AllowedOrigins` before `Run`. Loopback and
  originless requests pass this DNS-rebinding check, so configure auth separately. Handle CORS
  preflight at the proxy (`OPTIONS` returns `405`).
- For graceful shutdown, set a flag in a signal handler and call `Stop` from a regular thread
  so `Run` exits before termination.

## Registering the deployed server

1. Test your deployed HTTPS `/mcp` URL with credentials (or see
   [Test greeting over HTTP](troubleshooting.md#test-greeting-over-http)) and expect `Hello, Ada!`.
2. In [Grok Bot](https://docs.grok.com/grok-bot/computer-and-apps), open **Connect apps → Add
   a custom connector**, choose **Remote HTTPS**, set **Server URL** to your HTTPS `/mcp` URL,
   configure auth, and choose **Add plugin**.
3. [Ask the Bot to call greet](quick-start.md#call-the-tool). Check the tool result. Grok documents
   the connector without specifying a protocol revision. Clients sending `initialize` get
   [HTTP 404 and `-32601`](troubleshooting.md#http-returns-404-on-initialize). Use **Command**
   on the Bot's computer in that case.

For a stateless client example, see the SDK's
[TypeScript HTTP test](../../tools/interop-ts/http-interop.mjs).
