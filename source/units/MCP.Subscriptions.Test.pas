{ MCP.Subscriptions.Test — subscriptions/listen (#138): -32601 without a
  source, the request checks (-32602 for a missing filter or a fractional
  id, -32603 without a stream host, -32601 for a classic client), the
  acknowledgment first with only what was agreed, the subscription id on
  every frame (integer and string ids), the completion result that ends
  a stream, nothing after a cancellation, and the registration guards.
  Shapes verified 2026-11-28 against
  https://modelcontextprotocol.io/specification/2026-07-28/basic/patterns/subscriptions. }

program MCP.Subscriptions.Test;

{$I MCP.inc}

uses
  SysUtils,

  fpjson,
  MCP.JSONRPC,
  MCP.Protocol,
  MCP.Server,
  MCP.Streams,
  MCP.Subscriptions,
  MCP.Testing,
  TestingPascalLibrary;

const
  META =
    '"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28",' +
    '"io.modelcontextprotocol/clientCapabilities":{},"progressToken":7,' +
    '"io.modelcontextprotocol/logLevel":"debug"}';
  SUB7 = '"_meta" : { "io.modelcontextprotocol/subscriptionId" : 7 }';

var
  Captured: string;

// The streams' clock in these tests: fixed, so a due time is exact.
function TestClock: Int64;
begin
  Result := 5000;
end;

type
  // Sends "ticks" notifications: as many as the filter's number, one per
  // poll, each with a non-ASCII label.
  TTickFeed = class(TMCPSubscriptionFeed)
  private
    FLeft, FSent: Integer;
  public
    procedure Collect(AOut: TJSONArray); override;
  end;

  TTickSource = class(TMCPSubscriptionSource)
  private
    FKey: string;
  public
    constructor Create(const AKey: string = 'ticks');
    function FilterKey: string; override;
    function Agree(AValue: TJSONData;
      const ACtx: TMCPRequestContext): TJSONData; override;
    function Open(AAgreed: TJSONData;
      const ACtx: TMCPRequestContext): TMCPSubscriptionFeed; override;
  end;

  TListenSuite = class(TTestSuite)
  private
    FServer: TMCPServer;
    FSession: TMCPSession;
    FHost: TMCPStreamHost;
    FStream: TMCPStream;
    function Listen(const AParams: string; const AId: string = '7'): string;
    function Step: Int64;
  protected
    procedure BeforeEach; override;
    procedure AfterEach; override;
  public
    procedure SetupTests; override;
    procedure TestNoSource;
    procedure TestClientStream;
    procedure TestClientOpeningErrors;
    procedure TestClientStepFailure;
    procedure TestRequestChecks;
    procedure TestQuietSetup;
    procedure TestAcknowledgmentFirst;
    procedure TestNotifications;
    procedure TestStringIdAndClose;
    procedure TestCancelled;
    procedure TestNothingAgreed;
    procedure TestGuards;
    procedure TestCoreFieldTypes;
    procedure TestQuietStreamAndListenerCap;
  end;

procedure CaptureSink(const ALine: string; AUserData: Pointer);
begin
  Captured := Captured + ALine + #10;
end;

procedure TTickFeed.Collect(AOut: TJSONArray);
begin
  if FSent >= FLeft then
    Exit;
  Inc(FSent);
  AOut.Add(TJSONObject.Create(['method', 'notifications/ticks', 'params',
    TJSONObject.Create(['n', FSent, 'label', 'Gr' + #$C3#$BC + #$C3#$9F +
    'e'])]));
end;

constructor TTickSource.Create(const AKey: string);
begin
  inherited Create;
  FKey := AKey;
end;

function TTickSource.FilterKey: string;
begin
  Result := FKey;
end;

// A positive count is agreed, zero is left out, anything else refused.
function TTickSource.Agree(AValue: TJSONData;
  const ACtx: TMCPRequestContext): TJSONData;
begin
  MCPLogMessage(ACtx, 'info', 'agreeing');
  if AValue.JSONType <> jtNumber then
    raise EMCPProtocolError.Create(JSONRPC_INVALID_PARAMS,
      'Invalid params: ticks must be a number');
  if AValue.AsInteger = 0 then
    Exit(nil);
  Result := TJSONIntegerNumber.Create(AValue.AsInteger);
end;

function TTickSource.Open(AAgreed: TJSONData;
  const ACtx: TMCPRequestContext): TMCPSubscriptionFeed;
begin
  MCPReportProgress(ACtx, 1, 1, 'opening');
  Result := TTickFeed.Create;
  TTickFeed(Result).FLeft := AAgreed.AsInteger;
end;

procedure TListenSuite.BeforeEach;
begin
  Captured := '';
  MCPStreamClock := @TestClock;
  FServer := TMCPServer.Create('listen', '1.0');
  FSession := nil;
  FHost := TMCPStreamHost.Create;
  FStream := nil;
end;

procedure TListenSuite.AfterEach;
begin
  MCPStreamClock := nil;
  FreeAndNil(FStream);
  FreeAndNil(FSession);
  FreeAndNil(FHost);
  FreeAndNil(FServer);
end;

function TListenSuite.Listen(const AParams, AId: string): string;
begin
  if FSession = nil then
  begin
    FSession := FServer.CreateSession;
    FSession.StreamHost := FHost;
  end;
  FServer.HandleMessage(FSession, '{"jsonrpc":"2.0","id":' + AId +
    ',"method":"subscriptions/listen","params":{' + AParams + META + '}}',
    CaptureSink, nil, Result);
  FreeAndNil(FStream);
  FStream := FHost.TakeParked;
end;

function TListenSuite.Step: Int64;
begin
  Captured := '';
  Result := FStream.Step(CaptureSink, nil);
end;

procedure TListenSuite.TestNoSource;
begin
  Expect<string>(Listen('"notifications":{},')).ToBe('{ "jsonrpc" : "2.0", ' +
    '"id" : 7, "error" : { "code" : -32601, "message" : "Method not found: ' +
    'subscriptions/listen" } }');
  Expect<Boolean>(FStream = nil).ToBe(True);
end;

procedure TListenSuite.TestRequestChecks;
var
  Session: TMCPSession;
  Line: string;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Expect<Boolean>(Pos('"code" : -32602', Listen('')) > 0).ToBe(True);
  Expect<Boolean>(Pos('"code" : -32602', Listen('"notifications":[],')) > 0)
    .ToBe(True);
  Expect<Boolean>(Pos('"code" : -32602', Listen('"notifications":{},',
    '7.5')) > 0).ToBe(True);
  // Past 2^53 an integer id is refused too: it would compare equal to
  // another.
  Expect<Boolean>(Pos('"code" : -32602', Listen('"notifications":{},',
    '9007199254740993')) > 0).ToBe(True);
  // An integral number written with a fraction is an integer id.
  Expect<Boolean>(Pos('"result"', Listen('"notifications":{},', '2.0')) > 0)
    .ToBe(True);
  Expect<Boolean>(FStream <> nil).ToBe(True);
  FreeAndNil(FStream);
  Expect<Boolean>(FStream = nil).ToBe(True);
  // A refusal from a source answers the request; no stream.
  Expect<Boolean>(Pos('"message" : "Invalid params: ticks must be a number"',
    Listen('"notifications":{"ticks":"x"},')) > 0).ToBe(True);
  Expect<Boolean>(FStream = nil).ToBe(True);
  // A session that cannot stream.
  Session := FServer.CreateSession;
  try
    FServer.HandleMessage(Session, '{"jsonrpc":"2.0","id":1,"method":' +
      '"subscriptions/listen","params":{"notifications":{},' + META + '}}',
      Line);
    Expect<string>(Line).ToBe('{ "jsonrpc" : "2.0", "id" : 1, "error" : ' +
      '{ "code" : -32603, "message" : "subscriptions/listen needs a ' +
      'transport that can stream" } }');
  finally
    Session.Free;
  end;
  // A classic client.
  Session := FServer.CreateSession;
  try
    FServer.HandleMessage(Session, '{"jsonrpc":"2.0","id":1,"method":' +
      '"initialize","params":{"protocolVersion":"2025-11-25",' +
      '"capabilities":{},"clientInfo":{"name":"c","version":"1"}}}', Line);
    FServer.HandleMessage(Session, '{"jsonrpc":"2.0","method":' +
      '"notifications/initialized"}', Line);
    FServer.HandleMessage(Session, '{"jsonrpc":"2.0","id":2,"method":' +
      '"subscriptions/listen","params":{"notifications":{}}}', Line);
    Expect<string>(Line).ToBe('{ "jsonrpc" : "2.0", "id" : 2, "error" : ' +
      '{ "code" : -32601, "message" : "Method not found: ' +
      'subscriptions/listen" } }');
  finally
    Session.Free;
  end;
end;

// The acknowledgment is the first frame, and names only what was agreed:
// not the core's list changes or resource subscriptions, nor keys no
// source serves.
procedure TListenSuite.TestQuietSetup;
var
  Response: string;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Response := Listen('"notifications":{"ticks":false},');
  Expect<Boolean>(Pos('-32602', Response) > 0).ToBe(True);
  Expect<string>(Captured).ToBe('');
  Listen('"notifications":{"ticks":1},');
  Expect<string>(Captured).ToBe('');
  Step;
  Expect<Boolean>(Pos('subscriptions/acknowledged', Captured) > 0).ToBe(True);
end;

procedure TListenSuite.TestAcknowledgmentFirst;
var
  Response: string;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Response := Listen('"notifications":{"toolsListChanged":true,' +
    '"resourceSubscriptions":["test://x"],"other":true,"ticks":2},');
  // The core answers a placeholder, which a transport drops for a
  // parked stream (MCPTakeStream).
  Expect<string>(Response).ToBe('{ "jsonrpc" : "2.0", "id" : 7, "result" : ' +
    '{ "resultType" : "complete", "_meta" : { ' +
    '"io.modelcontextprotocol/serverInfo" : { "name" : "listen", ' +
    '"version" : "1.0" } } } }');
  Expect<Boolean>(FStream <> nil).ToBe(True);
  Step;
  Expect<string>(Copy(Captured, 1, Pos(#10, Captured))).ToBe(
    '{ "jsonrpc" : "2.0", "method" : ' +
    '"notifications/subscriptions/acknowledged", "params" : { ' +
    '"notifications" : { "ticks" : 2 }, ' + SUB7 + ' } }'#10);
end;

procedure TListenSuite.TestNotifications;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Listen('"notifications":{"ticks":2},');
  Expect<Int64>(Step).ToBe(5000 + MCP_SUBSCRIPTION_POLL_MS);
  // The first poll after the acknowledgment, byte-exact.
  Expect<string>(Copy(Captured, Pos(#10, Captured) + 1, MaxInt)).ToBe(
    '{ "jsonrpc" : "2.0", "method" : "notifications/ticks", "params" : { ' +
    '"n" : 1, "label" : "Gr' + #$C3#$BC + #$C3#$9F + 'e", ' + SUB7 +
    ' } }'#10);
  Step;
  Expect<Boolean>(Pos('"n" : 2', Captured) > 0).ToBe(True);
  Step;
  Expect<string>(Captured).ToBe('');
end;

procedure TListenSuite.TestStringIdAndClose;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Listen('"notifications":{"ticks":1},', '"s-1"');
  Step;
  Expect<Boolean>(Pos('"_meta" : { "io.modelcontextprotocol/subscriptionId" ' +
    ': "s-1" }', Captured) > 0).ToBe(True);
  // The server ends the stream: the completion result, with the id.
  Captured := '';
  FStream.Close(CaptureSink, nil);
  Expect<string>(Captured).ToBe('{ "jsonrpc" : "2.0", "id" : "s-1", ' +
    '"result" : { "resultType" : "complete", "_meta" : { ' +
    '"io.modelcontextprotocol/subscriptionId" : "s-1", ' +
    '"io.modelcontextprotocol/serverInfo" : { "name" : "listen", ' +
    '"version" : "1.0" } } } }'#10);
  Expect<Boolean>(FStream.Finished).ToBe(True);
  // Closed before its first step: the acknowledgment still comes first.
  Listen('"notifications":{"ticks":1},', '8');
  Captured := '';
  FStream.Close(CaptureSink, nil);
  Expect<Boolean>(Pos('notifications/subscriptions/acknowledged',
    Copy(Captured, 1, Pos(#10, Captured))) > 0).ToBe(True);
  Expect<Boolean>(Pos('"id" : 8, "result"', Copy(Captured,
    Pos(#10, Captured) + 1, MaxInt)) > 0).ToBe(True);
end;

procedure TListenSuite.TestCancelled;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Listen('"notifications":{"ticks":3},');
  Step;
  FStream.Cancel;
  Expect<Int64>(Step).ToBe(High(Int64));
  Expect<string>(Captured).ToBe('');
end;

// Nothing agreed is still a stream: an empty acknowledgment, then
// nothing.
procedure TListenSuite.TestNothingAgreed;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Listen('"notifications":{"ticks":0,"promptsListChanged":true},');
  Step;
  Expect<string>(Captured).ToBe('{ "jsonrpc" : "2.0", "method" : ' +
    '"notifications/subscriptions/acknowledged", "params" : { ' +
    '"notifications" : {}, ' + SUB7 + ' } }'#10);
end;

procedure TListenSuite.TestGuards;
var
  Raised: Boolean;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Raised := False;
  try
    AddSubscriptionSource(FServer, TTickSource.Create);
  except
    on E: EMCPServer do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);
  Raised := False;
  try
    AddSubscriptionSource(FServer, TTickSource.Create('toolsListChanged'));
  except
    on E: EMCPServer do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);
  Raised := False;
  try
    AddSubscriptionSource(FServer, nil);
  except
    on E: EMCPServer do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);
  Listen('"notifications":{},');
  Raised := False;
  try
    AddSubscriptionSource(FServer, TTickSource.Create('late'));
  except
    on E: EMCPServer do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);
end;

// The core fields keep their schema types, though none is agreed to.
procedure TListenSuite.TestCoreFieldTypes;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Expect<Boolean>(Pos('"message" : "Invalid params: notifications.' +
    'toolsListChanged must be a boolean"', Listen('"notifications":' +
    '{"toolsListChanged":"yes"},')) > 0).ToBe(True);
  Expect<Boolean>(Pos('notifications.resourceSubscriptions must be an ' +
    'array of strings', Listen('"notifications":{"resourceSubscriptions":' +
    '[1]},')) > 0).ToBe(True);
  Expect<Boolean>(FStream = nil).ToBe(True);
end;

// A stream with nothing agreed asks no feed again after the
// acknowledgment; past MaxListeners, a request is refused before
// anything is acknowledged.
procedure TListenSuite.TestQuietStreamAndListenerCap;
var
  First: TMCPStream;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  MCPSetMaxListeners(FServer, 1);
  Listen('"notifications":{},');
  Expect<Int64>(Step).ToBe(High(Int64));
  First := FStream;
  FStream := nil;
  try
    Expect<Boolean>(Pos('"message" : "Too many subscriptions are open; ' +
      'try again later"', Listen('"notifications":{},', '9')) > 0)
      .ToBe(True);
  finally
    First.Free;
  end;
  // Its place is free once it ended.
  Listen('"notifications":{},', '10');
  Expect<Boolean>(FStream <> nil).ToBe(True);
end;

procedure TListenSuite.TestClientStream;
const
  Filter = '{"notifications":{"ticks":2}}';
var
  Driver, Other: TMCPTestStream;
  Client: TMCPTestClient;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  MCPSetMaxListeners(FServer, 1);
  MCPStreamClock := nil;
  Client := TMCPTestClient.Create(FServer);
  try
    Driver := Client.OpenStream('subscriptions/listen', Filter, @TestClock);
    try
      Expect<Boolean>(Client.Session.StreamHost = nil).ToBe(True);
      Expect<string>(Client.LastResponseLine).ToBe('');
      Expect<Integer>(Driver.Frames.Count).ToBe(0);
      Expect<Int64>(Driver.Step).ToBe(5000 + MCP_SUBSCRIPTION_POLL_MS);
      Expect<Integer>(Driver.Frames.Count).ToBe(2);
      Expect<string>(Driver.Frames[0]).ToBe(
        '{ "jsonrpc" : "2.0", "method" : ' +
        '"notifications/subscriptions/acknowledged", "params" : { ' +
        '"notifications" : { "ticks" : 2 }, "_meta" : { ' +
        '"io.modelcontextprotocol/subscriptionId" : 1 } } }');
      Expect<Boolean>(Pos('"label" : "Gr' + #$C3#$BC + #$C3#$9F + 'e"',
        Driver.Frames[1]) > 0).ToBe(True);
      Expect<Integer>(Client.Notifications.Count).ToBe(0);
      Driver.Cancel;
      Driver.Close;
      Expect<Boolean>(Driver.Finished).ToBe(True);
      Expect<Int64>(Driver.Step).ToBe(High(Int64));
      Expect<Integer>(Driver.Frames.Count).ToBe(2);
      // The slot is available even while the caller keeps the old frames.
      Other := Client.OpenStream('subscriptions/listen', Filter);
      try
        Other.Close;
        Other.Close;
        Expect<Boolean>(Other.Finished).ToBe(True);
        Expect<Integer>(Other.Frames.Count).ToBe(2);
        Expect<Boolean>(Pos('acknowledged', Other.Frames[0]) > 0).ToBe(True);
        Expect<Boolean>(Pos('"id" : 2, "result"', Other.Frames[1]) > 0)
          .ToBe(True);
      finally
        Other.Free;
      end;
      Client.OpenStream('subscriptions/listen', Filter).Free;
      Client.OpenStream('subscriptions/listen', Filter).Free;
    finally
      Driver.Free;
    end;
  finally
    Client.Free;
  end;
end;

function BrokenClock: Int64;
begin
  raise EAbort.Create('clock stopped');
end;

procedure TListenSuite.TestClientStepFailure;
const
  FILTER = '{"notifications":{"ticks":1}}';
var
  Driver: TMCPTestStream;
  Client: TMCPTestClient;
  Failed: Boolean;
begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  MCPSetMaxListeners(FServer, 1);
  Client := TMCPTestClient.Create(FServer);
  try
    Driver := Client.OpenStream('subscriptions/listen', FILTER, @BrokenClock);
    try
      Failed := False;
      try
        Driver.Step;
      except
        on E: EAbort do
          Failed := E.Message = 'clock stopped';
      end;
      Expect<Boolean>(Failed).ToBe(True);
      Expect<Boolean>(Driver.Finished).ToBe(True);
      Expect<Integer>(Driver.Frames.Count).ToBe(2);
      // The old handle is still readable but cannot hold the only slot.
      Client.OpenStream('subscriptions/listen', FILTER).Free;
      Expect<Int64>(Driver.Step).ToBe(High(Int64));
    finally
      Driver.Free;
    end;
  finally
    Client.Free;
  end;
end;

procedure TListenSuite.TestClientOpeningErrors;
var
  Client: TMCPTestClient;

  procedure Fails(const AMethod, AParams, AExpected: string);
  var
    Problem: string;
  begin
    Problem := '';
    try
      Client.OpenStream(AMethod, AParams).Free;
    except
      on E: EMCPTesting do
        Problem := E.Message;
    end;
    Expect<Boolean>(Pos(AExpected, Problem) > 0).ToBe(True);
    Expect<Boolean>(Client.Session.StreamHost = FHost).ToBe(True);
  end;

begin
  AddSubscriptionSource(FServer, TTickSource.Create);
  Client := TMCPTestClient.Create(FServer);
  try
    Client.Request('subscriptions/listen', '{"notifications":{}}').Free;
    Expect<Boolean>(Pos('-32603', Client.LastResponseLine) > 0).ToBe(True);
    Client.Session.StreamHost := FHost;
    Fails('subscriptions/listen', '{}', '-32602');
    Expect<Boolean>(Pos('-32602', Client.LastResponseLine) > 0).ToBe(True);
    Fails('subscriptions/listen', '[]', 'object');
    Expect<string>(Client.LastResponseLine).ToBe('');
    Fails('tools/list', '{}', 'opened no stream');
    Client.OpenStream('subscriptions/listen', '{"notifications":{}}').Free;
    Expect<Boolean>(Client.Session.StreamHost = FHost).ToBe(True);
    Expect<Boolean>(FHost.TakeParked = nil).ToBe(True);
  finally
    Client.Free;
  end;
end;

procedure TListenSuite.SetupTests;
begin
  Test('no progress or logs before acknowledgment or error', TestQuietSetup);
  Test('without a source the method answers -32601', TestNoSource);
  Test('the filter, the id, the transport and the era are checked',
    TestRequestChecks);
  Test('test stream steps, cancels and releases the listener', TestClientStream);
  Test('stream opt-in is scoped to the opening call', TestClientOpeningErrors);
  Test('a failed step releases the listener', TestClientStepFailure);
  Test('the acknowledgment comes first with only what was agreed',
    TestAcknowledgmentFirst);
  Test('notifications carry the subscription id, byte-exact',
    TestNotifications);
  Test('a string id, and the completion result that ends the stream',
    TestStringIdAndClose);
  Test('nothing is sent after a cancellation', TestCancelled);
  Test('nothing agreed: an empty acknowledgment', TestNothingAgreed);
  Test('sources are guarded', TestGuards);
  Test('the core filter fields keep their types', TestCoreFieldTypes);
  Test('a quiet stream is not polled; MaxListeners caps the streams',
    TestQuietStreamAndListenerCap);
end;

begin
  TestRunnerProgram.AddSuite(TListenSuite.Create('subscriptions/listen'));
  TestRunnerProgram.Run;
end.
