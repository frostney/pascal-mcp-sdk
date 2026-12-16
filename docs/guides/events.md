# Events

Use [Events](https://github.com/modelcontextprotocol/ext-events/blob/c77b84395eff0ae32f53b0516c2214fe276ed050/specification/beta/events/events.mdx)
(beta, `io.modelcontextprotocol/events`) to notify a client when
something happens. Write one check for both delivery modes.

- For **poll**, the client sends its cursor to `events/poll`. You return
  events and a new cursor. The client keeps the position.
- For **push**, `events/stream` runs the check until cancellation or
  termination. Only the open stream keeps state.

## Register an event type

```pascal
uses fpjson, MCP.Events, MCP.Protocol, MCP.Schema, MCP.Server;

function NewMail(const AQuery: TMCPEventQuery;
  const ACtx: TMCPRequestContext): TMCPEventPoll;
var
  Folder: TMailFolder;
  Page: TMailPage;
  Mail: TMailItem;
begin
  Folder := Mailbox.Folder(AQuery.Arguments.Get('folder', 'INBOX'));
  // "Start from now": no events, just the current position.
  if AQuery.FromNow then
    Exit(MCPEventPoll(Folder.Position));
  // One page from the cursor, no further back than maxAgeMs, at most
  // maxEvents long.
  Page := Folder.ReadFrom(AQuery.Cursor, AQuery.MaxAgeMs, AQuery.MaxEvents);
  Result := MCPEventPoll(Page.NextPosition, TJSONArray.Create);
  Result.HasMore := Page.HasMore;      // more mail after this page
  Result.Truncated := Page.Skipped;    // the cursor was too old
  if Page.Skipped then                 // where reading resumed, before
    Result.GapCursor := Page.Start;    // this page's mail
  for Mail in Page.Items do
    Result.Events.Add(MCPEventOccurrence(Mail.Id, Mail.ReceivedAt,
      TJSONObject.Create(['from', Mail.From, 'subject', Mail.Subject])));
end;

RegisterEvent(Server, 'email.received', 'Fires when an email arrives',
  // folder is optional: without it, the inbox is watched.
  ObjectSchema.AddString('folder', 'Folder to watch', False),
  ObjectSchema.AddString('from').AddString('subject'),
  NewMail);
```

With a plain function, `RegisterEvent` accepts schema builders. For a bound method
(`TMCPEventCheckMethod`), pass two `TJSONObject` schemas by calling
`.Build` on each builder. The server takes ownership of both objects.

Your check receives a `TMCPEventQuery`.

| Field | What to do |
| --- | --- |
| `Arguments` | Read the subscription arguments. The SDK already checked them against the [enforced schema subset](schemas.md#the-enforced-subset). |
| `Cursor` | Resume from the client's opaque position. If absent or null, `FromNow` is true. Return a fresh cursor and no events. |
| `MaxAgeMs`, `MaxEvents` | Respect the requested limits. `-1` means absent. A supplied `MaxEvents` is at least 1. |

Return `MCPEventPoll(Cursor, Events)`. Build each occurrence with
`MCPEventOccurrence(Id, Timestamp, Data)`. Use RFC 3339 timestamps
with a time zone. For an empty ID the SDK derives a stable one from
the name, timestamp and data.

| Poll field | Meaning |
| --- | --- |
| `Events` | Up to `MaxEvents` occurrences matching the payload schema. All numbers must be finite, even in arrays, `_meta` and extra fields. |
| `Cursor` | Position immediately after the returned events. Advancing to the upstream head could skip the next page. |
| `HasMore` | Another page is ready. Poll again immediately. |
| `Truncated` | Events were skipped due to retention, `MaxAgeMs` or a replay limit. |
| `GapCursor` | With truncation and events, the position just before the first resumed event. Only push uses it. |
| `NoReplay` | The source keeps no history. Clients receive a null cursor. |
| `NextPollMs` | Delay before the next check. Zero uses the registered interval, default 30 seconds. |

Invalid occurrences fail the poll with `-32603`. To refuse a subscription,
raise `EMCPProtocolError` with an extension code such as `-32024` (Forbidden).

## What the server serves

The first `RegisterEvent` advertises the extension with `{}`, even if
you supply other settings. Types freeze at startup. The SDK omits
`notifications/events/list_changed` and does not deliver webhooks.

- `events/list` pages descriptions, both delivery modes and the input
  and payload schemas according to `PageSize`.
- `events/poll` and `events/stream` each take one subscription. Unknown
  names return `-32023` with `data.kind` set to `event`. Bad parameters
  or arguments return `-32602`.
- Only `2026-07-28` clients can use these methods. Classic discovery
  omits the extension and the methods return `-32601`.

Over HTTP, include exactly one `Mcp-Name` for the event (encode names
outside plain ASCII as base64) and mirror marked arguments in
[`Mcp-Param-*` headers](tools.md#routing-headers-x-mcp-header).

## Push delivery

Use a string or integer request ID. Fractional IDs return `-32602`.
The ID becomes `_meta["io.modelcontextprotocol/subscriptionId"]`.
The first check runs before opening the stream. A failure returns
immediately. Progress and log calls during this check have no notifier.

The stream requests one occurrence per check (`MaxEvents = 1`) so each
event gets its own cursor. Notifications use the `notifications/events/`
prefix.

| Notification | When it arrives |
| --- | --- |
| `active` | First, with the current or new cursor, `truncated` and `heartbeatMs`. Repeats with `truncated: true` after a gap. |
| `event` | Once per occurrence with its cursor. |
| `heartbeat` | After a quiet interval with the last checked position. Default 30 seconds. Suggestions are clamped to 1 second–5 minutes. |
| `error` | An unexpected exception, including `EMCPServer`, produces `-32603`. The stream retries at the next interval. |
| `terminated` | `EMCPProtocolError` (with object data if present), or invalid occurrences (`-32603`). A final `complete` result carries the subscription ID. |

After a gap, supply `GapCursor` so a reconnect can replay the first
resumed event. Otherwise `active` uses the cursor after it and that
event counts as part of the gap. A source without replay keeps a
position only for the stream's lifetime.

### Timing and cancellation

- `MaxAgeMs` applies to the entire initial backlog. Later pages include
  elapsed time in the age limit. Once caught up, checks receive `-1`.
- `HasMore` resumes immediately. Other delays, including retries,
  start when the check returns. Heartbeats continue during backlog scans.
  A step yields after 50 checks or 8 ms, whichever comes first. A
  single check or write may take longer. Overdue pages resume next step.
- Check `IsCancelled` during long waits. The first check can detect
  transport shutdown. Later checks can also detect a client disconnect.
- **HTTP** opens SSE immediately. Closing the connection cancels the
  stream (checked every 50 ms). Each stream occupies a connection thread
  outside the concurrent request cap. `Stop` sends a final frame.
- **Stdio** steps streams between input lines. Long requests delay them.
  `notifications/cancelled` stops a stream without a final frame. EOF
  ends all streams, including waiting checks, and queued requests still run.

A custom `Text` driver, Windows console or in-process `Request` without
a stream host returns `-32026` with `data.feature` set to `deliveryMode`.
Test push delivery with [`OpenStream`](../reference/test-client.md#opening-a-stream).
See the [server API](../reference/server.md#extensions) for records,
constants and error codes.
