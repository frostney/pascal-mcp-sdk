# Interactive UIs (MCP Apps)

Link a tool to a `ui://` HTML resource. A host that supports
[MCP Apps](https://github.com/modelcontextprotocol/ext-apps/blob/main/specification/2026-01-26/apps.mdx)
can display the page beside the result in a sandboxed frame. Other
hosts still receive the tool's ordinary content.

## Register a UI and link a tool

```pascal
uses MCP.Apps, MCP.Schema, MCP.Server;

RegisterAppResource(Server, 'ui://weather/dashboard', 'Weather dashboard',
  DashboardHtml,
  MCPAppUiMeta(['https://api.weather.example'],   // connect (fetch, WebSocket)
               ['https://cdn.example.com'],       // scripts, styles, images
               [], [],                            // frames, base URIs
               [], '', 1));                       // permissions, domain, border

Server.RegisterTool('get_weather', 'Current weather for a city',
  ObjectSchema.AddString('city'), WeatherHandler)
  .AppResource('ui://weather/dashboard', []);
```

`RegisterAppResource` requires a `ui://` URI and uses media type
`text/html;profile=mcp-app`. Static HTML carries `_meta.ui` on the
declaration and the read result. With a dynamic reader the registration
covers only the declaration. Pass the read metadata to `MCPAppContents`.

Use `MCPAppUiMeta` to set the page's policy and display options.

- Empty domain lists keep the restrictive default. The page can use
  its own scripts and styles and make no external connections.
- The host can refuse `apCamera`, `apMicrophone`, `apGeolocation` and
  `apClipboardWrite`. The host also determines the dedicated origin format.
- Set the border preference to `1` to show a border or `0` to hide it.

`.AppResource(Uri, Visibility)` accepts `'model'`, `'app'` or both
(`[]` defaults to both). Visibility guides the host. Even an app-only
tool remains callable and listed by the server. Enforce access in
your own code.

Registration or linking declares `io.modelcontextprotocol/ui` unless
you already supplied settings. Relinking replaces the previous link.
The SDK writes both `ui.resourceUri` and the older flat `ui/resourceUri`
key. If you override either with `.Meta`, both must still identify
the same registered app resource. An unknown URI, conflicting links
or the wrong media type fails startup.

## Keep the text result

Return a meaningful `MCPTextResult` or `MCPStructuredResult` for every
client. The page and the model can both receive it. To adapt the wording,
check whether the client declared the app media type in `mimeTypes`.

```pascal
if MCPClientRendersApps(ACtx) then
  ...   // the UI shows the details; the text still says what happened
```

`ACtx.HasExtension(Id)` checks only the declaration.
`ACtx.ExtensionSettings(Id)` returns the settings.

## The page

The page communicates with the host via `postMessage`. It sends
`ui/initialize`, waits for a reply and sends `ui/notifications/initialized`.
The host can then send the tool input and `ui/notifications/tool-result`.
See the demo's `echo` card at `ui://pascal-mcp-sdk/echo-card`.

## Other extensions

Call `TMCPServer.DeclareExtension(Id, Settings)` with a prefixed ID
such as `com.example/feature` to advertise it in `capabilities.extensions`.
Clients that omit the extension get core behavior.
