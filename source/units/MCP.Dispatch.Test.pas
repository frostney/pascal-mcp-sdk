program MCP.Dispatch.Test;

{$I MCP.inc}

uses
  SysUtils,

  fpjson,
  MCP.Content,
  MCP.JSONRPC,
  MCP.Protocol,
  MCP.Schema,
  MCP.Server,
  MCP.Testing,
  TestingPascalLibrary;

const
  META_MODERN =
    '"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28",' +
    '"io.modelcontextprotocol/clientCapabilities":{}}';

type
  TDispatch = class(TTestSuite)
  private
    FServer: TMCPServer;
    FSessionA, FSessionB: TMCPSession;
    FCalls, FHooks: Integer;
    FAnswer: Boolean;
    function Handle(AArguments: TJSONObject;
      const ACtx: TMCPRequestContext): TMCPToolResult;
    function Fail(AArguments: TJSONObject;
      const ACtx: TMCPRequestContext): TMCPToolResult;
    function Hook(const AToolName: string; AArguments: TJSONObject;
      const ACtx: TMCPRequestContext; ALegacy: Boolean): TJSONObject;
  protected
    procedure BeforeEach; override;
    procedure AfterEach; override;
  public
    procedure SetupTests; override;
    procedure TestRetainedToolName;
    procedure TestParsedMessage;
    procedure TestErrorOutcome;
    procedure TestHookDecision;
  end;

  TTypedArgs = class(TMCPArgs)
  private
    FValue: Integer;
  published
    property value: Integer read FValue write FValue;
  end;

  TToolNameProbe = class(TJSONString)
  protected
    function GetAsString: TJSONStringType; override;
  public
    FReads: Integer;
  end;

function TToolNameProbe.GetAsString: TJSONStringType;
begin
  Inc(FReads);
  Result := inherited GetAsString;
end;

function TypedHandler(AArgs: TMCPArgs;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  Result := MCPTextResult(IntToStr(TTypedArgs(AArgs).value));
end;

procedure TDispatch.BeforeEach;
begin
  FServer := TMCPServer.Create('dispatch', '1');
  FCalls := 0;
  FHooks := 0;
  FAnswer := False;
end;

procedure TDispatch.AfterEach;
begin
  FreeAndNil(FSessionB);
  FreeAndNil(FSessionA);
  FServer.Free;
end;

function TDispatch.Handle(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  Inc(FCalls);
  Result := MCPTextResult('handler');
end;

procedure TDispatch.TestRetainedToolName;
var
  Name: TToolNameProbe;
  Definition: TJSONObject;
begin
  Name := TToolNameProbe.Create(TJSONStringType('first'));
  Definition := TJSONObject.Create(['name', Name, 'inputSchema',
    TJSONObject.Create(['type', 'object'])]);
  FServer.RegisterTool(Definition, Handle).Title('New title');
  FServer.RegisterTool('last', 'Typed', TTypedArgs, TypedHandler);
  FSessionA := FServer.CreateSession;
  Expect<Boolean>(Name.FReads > 0).ToBe(True);
  Name.FReads := 0;
  Expect<Boolean>(FServer.HasTool('first')).ToBe(True);
  Expect<Boolean>(FServer.HasTool('last')).ToBe(True);
  Expect<Boolean>(FServer.HasTool('FIRST')).ToBe(False);
  Expect<Integer>(Name.FReads).ToBe(0);
end;

// A parsed transport request follows the same dispatch and ownership
// contract for good input, notifications, invalid calls and parse errors.
procedure TDispatch.TestParsedMessage;
const
  INPUTS: array[0..5] of string = (
    '{"jsonrpc":"2.0","id":"abc","method":"tools/list","params":{' +
      META_MODERN + '}}',
    '{"jsonrpc":"2.0","method":"notifications/unknown"}',
    '{"jsonrpc":"2.0","id":1,"method":"unknown","params":{' +
      META_MODERN + '}}',
    '{"jsonrpc":"2.0","id":3}',
    '{"jsonrpc":"2.0","id":1.5,"method":"tools/list"}',
    '{');
var
  Line, Direct, Parsed: string;
  Msg: TJSONRPCMessage;
  Reply: TJSONRPCReply;
  Body, Err: TJSONData;
  Sent: Boolean;
begin
  FServer.RegisterTool('first', 'Raw', '{"type":"object"}', Handle);
  FSessionA := FServer.CreateSession;
  FSessionB := FServer.CreateSession;
  for Line in INPUTS do
  begin
    Sent := FServer.HandleMessage(FSessionA, Line, Direct);
    Msg := ParseJSONRPCMessage(Line);
    try
      Expect<Boolean>(FServer.HandleParsedMessage(FSessionB, Msg, nil,
        nil, Parsed)).ToBe(Sent);
      Expect<string>(Parsed).ToBe(Direct);
      Expect<Boolean>(FServer.HandleParsedMessage(FSessionB, Msg, nil,
        nil, Reply)).ToBe(Sent);
      Expect<string>(Reply.Line).ToBe(Direct);
      if Sent then
      begin
        Body := MCPParseJSON(Direct);
        try
          Err := TJSONObject(Body).Find('error');
          Expect<Boolean>(Reply.IsError).ToBe(Err <> nil);
          if Err <> nil then
            Expect<Integer>(Reply.ErrorCode).ToBe(TJSONObject(Err).Get('code', 0))
          else
            Expect<Integer>(Reply.ErrorCode).ToBe(0);
        finally
          Body.Free;
        end;
      end
      else
      begin
        Expect<Boolean>(Reply.IsError).ToBe(False);
        Expect<Integer>(Reply.ErrorCode).ToBe(0);
      end;
      if Msg.Raw <> nil then
        Expect<Boolean>(Msg.Raw.JSONType = jtObject).ToBe(True);
    finally
      FreeJSONRPCMessage(Msg);
    end;
  end;
end;

function TDispatch.Fail(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  E: EMCPProtocolError;
begin
  case FCalls of
    0: raise EMCPProtocolError.Create(0, 'Application error');
    1:
      begin
        E := MCPMissingCapabilityError('sampling');
        TJSONObject(E.Data).Clear;
        raise E;
      end;
  end;
  Result := MCPErrorResult('Tool error');
end;

procedure TDispatch.TestErrorOutcome;
const
  CALL = '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{' +
    META_MODERN + ',"name":"fail","arguments":{}}}';
var
  Msg: TJSONRPCMessage;
  Reply: TJSONRPCReply;
begin
  FServer.RegisterTool('fail', 'Fail', '{"type":"object"}', Fail);
  FSessionA := FServer.CreateSession;
  Msg := ParseJSONRPCMessage(CALL);
  try
    Expect<Boolean>(FServer.HandleParsedMessage(FSessionA, Msg, nil, nil,
      Reply)).ToBe(True);
    Expect<Boolean>(Reply.IsError).ToBe(True);
    Expect<Integer>(Reply.ErrorCode).ToBe(0);
    Expect<Boolean>(Pos('"code" : 0', Reply.Line) > 0).ToBe(True);

    // Invalidated capability data changes the code on the wire.
    FCalls := 1;
    Expect<Boolean>(FServer.HandleParsedMessage(FSessionA, Msg, nil, nil,
      Reply)).ToBe(True);
    Expect<Boolean>(Reply.IsError).ToBe(True);
    Expect<Integer>(Reply.ErrorCode).ToBe(JSONRPC_INTERNAL_ERROR);
    Expect<Boolean>(Pos('"code" : -32603', Reply.Line) > 0).ToBe(True);

    FCalls := 2;
    Expect<Boolean>(FServer.HandleParsedMessage(FSessionA, Msg, nil, nil,
      Reply)).ToBe(True);
    Expect<Boolean>(Reply.IsError).ToBe(False);
    Expect<Integer>(Reply.ErrorCode).ToBe(0);
    Expect<Boolean>(Pos('"isError" : true', Reply.Line) > 0).ToBe(True);
  finally
    FreeJSONRPCMessage(Msg);
  end;
end;

function TDispatch.Hook(const AToolName: string; AArguments: TJSONObject;
  const ACtx: TMCPRequestContext; ALegacy: Boolean): TJSONObject;
begin
  Inc(FHooks);
  if FAnswer then
    Result := TJSONObject.Create(['content', TJSONArray.Create([
      MCPTextContent('hook')])])
  else
    Result := nil;
end;

procedure TDispatch.TestHookDecision;
var
  Client: TMCPTestClient;
begin
  FServer.SetToolCallHook(Hook);
  FServer.RegisterTool('first', 'Raw', '{"type":"object"}', Handle);
  Client := TMCPTestClient.Create(FServer);
  try
    Client.CallTool('first').Free;
    Expect<Boolean>(Pos('"text" : "handler"', Client.LastResponseLine) > 0)
      .ToBe(True);
    Expect<Integer>(FCalls).ToBe(1);
    FAnswer := True;
    Client.CallTool('first').Free;
    Expect<Boolean>(Pos('"text" : "hook"', Client.LastResponseLine) > 0)
      .ToBe(True);
    Expect<Integer>(FCalls).ToBe(1);
    Expect<Integer>(FHooks).ToBe(2);
  finally
    Client.Free;
  end;
end;

procedure TDispatch.SetupTests;
begin
  Test('tool lookup uses the registered name', TestRetainedToolName);
  Test('parsed and string dispatch produce the same bytes', TestParsedMessage);
  Test('dispatch distinguishes tool and protocol errors', TestErrorOutcome);
  Test('only a nil hook result runs the handler', TestHookDecision);
end;

begin
  TestRunnerProgram.AddSuite(TDispatch.Create('Dispatch'));
  TestRunnerProgram.Run;
end.
