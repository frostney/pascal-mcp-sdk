program StreamServer;

{$I MCP.inc}

uses
  cthreads, SysUtils, fpjson, MCP.Protocol, MCP.Server, MCP.Schema, MCP.Content,
  MCP.Transport.HTTP;

function Greet(Args: TJSONObject; const Ctx: TMCPRequestContext): TMCPToolResult;
begin
  Result := MCPTextResult('Hello, ' + Args.Get('name', '') + '!');
end;

function Progress(Args: TJSONObject; const Ctx: TMCPRequestContext): TMCPToolResult;
var
  I, Count, Pause, Trial: Integer;
  Outcome: string;
begin
  Count := Args.Get('count', 0);
  Pause := Args.Get('pause', 0);
  Trial := Args.Get('trial', 0);
  Outcome := 'interrupted';
  try
    for I := 1 to Count do
    begin
      if Ctx.IsCancelled then
      begin
        Outcome := 'cancelled';
        Exit(MCPTextResult('stopped'));
      end;
      MCPReportProgress(Ctx, I, Count, 'tick');
      if Pause > 0 then
        Sleep(Pause);
    end;
    Outcome := 'completed';
    Result := MCPTextResult('done');
  finally
    if Trial > 0 then
    begin
      WriteLn('exit ', Trial, ' ', Outcome);
      Flush(Output);
    end;
  end;
end;

var
  Core: TMCPServer;
  Http: TMCPHTTPServer;
begin
  Core := TMCPServer.Create('stream', '1');
  try
    Core.RegisterTool('greet', 'Greet a person', ObjectSchema.AddString('name'), Greet);
    Core.RegisterTool('progress', 'Send progress updates',
      ObjectSchema.AddInteger('count').AddInteger('pause').AddInteger('trial'), Progress);
    Http := TMCPHTTPServer.Create(Core);
    try
      Http.Address := '127.0.0.1';
      Http.Port := StrToInt(ParamStr(1));
      Http.EndpointPath := '/mcp';
      Http.Run;
    finally
      Http.Free;
    end;
  finally
    Core.Free;
  end;
end.
