program MCP.JSONMembers.Test;

{$I MCP.inc}

uses
  {$IFDEF UNIX}
  cwstring,
  {$ENDIF}
  SysUtils,

  fpjson,
  MCP.JSONMembers,
  MCP.Schema,
  TestingPascalLibrary;

type
  TMembers = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestExactMember;
    {$IFDEF LINUX}
    procedure TestSchemaLocale;
    {$ENDIF}
  end;

procedure TMembers.TestExactMember;
var
  Key: string;
  Obj: TJSONObject;
begin
  Key := StringOfChar('k', 255);
  Obj := TJSONObject.Create([Key, True]);
  try
    Obj.Add('nil', TJSONData(nil));
    Expect<Integer>(MCPMemberIndex(Obj, Key)).ToBe(0);
    Expect<Integer>(MCPMemberIndex(Obj, Key + 'x')).ToBe(-1);
    Expect<Integer>(MCPMemberIndex(Obj, 'nil')).ToBe(1);
    Expect<Integer>(MCPMemberIndex(Obj, 'NIL')).ToBe(-1);
  finally
    Obj.Free;
  end;
end;

{$IFDEF LINUX}
// The main schema suite loads MCP.JSONRPC for its wire tests. Keep this
// program separate so the C-locale CI pass also exercises a schema-only
// program, which must leave the host's code pages alone (#102).
procedure TMembers.TestSchemaLocale;
var
  Schema: TJSONObject;
begin
  Schema := ObjectSchema.AddString('name').Build;
  Schema.Free;
  Expect<Boolean>(DefaultSystemCodePage <> CP_UTF8).ToBe(True);
  Expect<Boolean>(DefaultFileSystemCodePage <> CP_UTF8).ToBe(True);
  Expect<Boolean>(DefaultRTLFileSystemCodePage <> CP_UTF8).ToBe(True);
end;
{$ENDIF}

procedure TMembers.SetupTests;
begin
  Test('find exact member names even with nil values', TestExactMember);
  {$IFDEF LINUX}
  if GetEnvironmentVariable('LC_ALL') = 'C' then
    Test('a standalone schema keeps the C locale', TestSchemaLocale);
  {$ENDIF}
end;

begin
  TestRunnerProgram.AddSuite(TMembers.Create('JSON object members'));
  TestRunnerProgram.Run;
end.
