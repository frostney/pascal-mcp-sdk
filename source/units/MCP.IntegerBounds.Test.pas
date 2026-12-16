program MCP.IntegerBounds.Test;

{$I MCP.inc}

uses
  SysUtils,

  fpjson,
  MCP.JSONRPC,
  MCP.Protocol,
  MCP.Schema,
  MCP.Server,
  MCP.Testing,
  TestingPascalLibrary;

type
  TStepCount = 1..200;
  TPositive = 1..High(QWord);
  TReadings = array of Int64;
  TSample = class(TMCPArgs)
  private
    FSteps: TStepCount;
    FSerial: TPositive;
    FOffset: Integer;
    FSize: Cardinal;
    FData: TReadings;
  published
    property steps: TStepCount read FSteps write FSteps default 100;
    property serial: TPositive read FSerial write FSerial;
    property offset: Integer read FOffset write FOffset;
    property size: Cardinal read FSize write FSize;
    property data: TReadings read FData write FData;
  end;

  TIntegerBounds = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestBuilder;
    procedure TestSchema;
    procedure TestExact;
    procedure TestRTTI;
    procedure TestDispatch;
    procedure TestOutput;
  end;

const
  STEPS = '{"type":"integer","minimum":1,"maximum":200,"default":100}';
  INPUT = '{"type":"object","properties":{"steps":' + STEPS + '}}';

function Violation(const AText: string): string;
var
  Schema: TJSONObject;
begin
  Schema := TJSONObject(MCPParseJSON(AText));
  try
    Result := MCPSchemaSubsetViolation(Schema, False);
  finally
    Schema.Free;
  end;
end;

procedure TIntegerBounds.TestBuilder;
var
  Builder, Alias: TMCPSchema;
  Schema: TJSONObject;
  Rejected: Boolean;
  I: Integer;
begin
  Builder := ObjectSchema.AddInteger('steps').WithMinimum(1).WithDefault(100);
  Alias := Builder;
  for I := 0 to 6 do
  begin
    Rejected := False;
    try
      case I of
        0: Alias.WithMinimum(0);
        1: Alias.WithMaximum(99);
        2: ObjectSchema.AddInteger('count').WithMaximum(10).WithMinimum(11);
        3: ObjectSchema.AddNumber('seconds').WithMinimum(0);
        4: ObjectSchema.WithMaximum(1);
        5: ObjectSchema.AddInteger('steps').WithMinimum(1).WithDefault(0);
        6: ObjectSchema.AddInteger('x').WithUnsignedMinimum(High(QWord))
             .WithMaximum(High(Int64));
      end;
    except
      on EMCPSchema do
        Rejected := True;
    end;
    Expect<Boolean>(Rejected).ToBe(True);
  end;
  Schema := Builder.WithMaximum(200).AddInteger('serial')
    .WithUnsignedMinimum(QWord(High(Int64)) + 1).WithUnsignedMaximum(High(QWord)).Build;
  try
    Expect<string>(Schema.FindPath('properties.steps.minimum').AsJSON).ToBe('1');
    Expect<string>(Schema.FindPath('properties.steps.maximum').AsJSON).ToBe('200');
    Expect<string>(Schema.FindPath('properties.serial.minimum').AsJSON)
      .ToBe('9223372036854775808');
    Expect<string>(Schema.FindPath('properties.serial.maximum').AsJSON)
      .ToBe('18446744073709551615');
    Expect<string>(MCPSchemaSubsetViolation(Schema, True)).ToBe('');
  finally
    Schema.Free;
  end;
end;

procedure TIntegerBounds.TestSchema;
begin
  Expect<string>(Violation(INPUT)).ToBe('');
  Expect<string>(Violation('{"type":"integer","minimum":0,"maximum":0}'))
    .ToBe('');
  Expect<Boolean>(Violation('{"type":"integer","minimum":2,"maximum":1}') <> '')
    .ToBe(True);
  Expect<Boolean>(Violation('{"type":"integer","minimum":1.5}') <> '')
    .ToBe(True);
  Expect<Boolean>(Violation('{"type":"integer","maximum":"3"}') <> '')
    .ToBe(True);
  Expect<Boolean>(Violation('{"type":"number","minimum":1}') <> '')
    .ToBe(True);
  Expect<Boolean>(Violation('{"type":"integer","minimum":1,"default":0}') <> '')
    .ToBe(True);
  Expect<Boolean>(Violation('{"type":"integer","minimum":1,"default":"2"}') <> '')
    .ToBe(True);
end;

function Problem(const ASchema, AText: string): string;
var
  Schema: TJSONObject;
  Value: TJSONData;
begin
  Schema := TJSONObject(MCPParseJSON(ASchema));
  try
    Value := MCPParseJSON(AText);
    try
      if MCPValidateAgainstSchema(Schema, Value, 'argument', False, Result) then
        Result := '';
    finally
      Value.Free;
    end;
  finally
    Schema.Free;
  end;
end;

procedure TIntegerBounds.TestExact;
const
  HIGH_RANGE = '{"type":"integer","minimum":9223372036854775808,' +
    '"maximum":18446744073709551614}';
  LOW_RANGE = '{"type":"integer","minimum":-9223372036854775808,' +
    '"maximum":-9223372036854775807}';
  ARRAY_SCHEMA = '{"type":"array","items":' + INPUT + '}';
begin
  Expect<string>(Violation(HIGH_RANGE)).ToBe('');
  Expect<string>(Problem(HIGH_RANGE, '9223372036854775808')).ToBe('');
  Expect<string>(Problem(HIGH_RANGE, '18446744073709551614')).ToBe('');
  Expect<Boolean>(Problem(HIGH_RANGE, '9223372036854775807') <> '').ToBe(True);
  Expect<Boolean>(Problem(HIGH_RANGE, '18446744073709551615') <> '').ToBe(True);
  Expect<Boolean>(Problem(HIGH_RANGE, '-1') <> '').ToBe(True);
  Expect<string>(Problem(LOW_RANGE, '-9223372036854775808')).ToBe('');
  Expect<string>(Problem(LOW_RANGE, '-9223372036854775807')).ToBe('');
  Expect<Boolean>(Problem(LOW_RANGE, '-9223372036854775806') <> '').ToBe(True);
  Expect<Boolean>(Problem(LOW_RANGE, '18446744073709551615') <> '').ToBe(True);
  Expect<string>(Problem(STEPS, '1.0')).ToBe('');
  Expect<string>(Problem(STEPS, '2e2')).ToBe('');
  // Both decimals round to endpoints as Double.
  Expect<Boolean>(Problem(STEPS, '200.00000000000001') <> '').ToBe(True);
  Expect<Boolean>(Problem(STEPS, '0.99999999999999999') <> '').ToBe(True);
  Expect<Boolean>(Violation('{"type":"integer","minimum":' +
    '200.00000000000001}') <> '').ToBe(True);
  Expect<Boolean>(Problem(STEPS, '1.00001') <> '').ToBe(True);
  Expect<string>(Problem(ARRAY_SCHEMA, '[{"steps":1},{"steps":201}]'))
    .ToBe('Argument "[1].steps" must be at most 200');
end;

procedure TIntegerBounds.TestRTTI;
var
  Schema: TJSONObject;
  P: TJSONData;
begin
  Schema := SchemaFrom(TSample).Build;
  try
    Expect<string>(MCPSchemaSubsetViolation(Schema, True)).ToBe('');
    P := Schema.Find('properties');
    Expect<string>(P.FindPath('steps.minimum').AsJSON).ToBe('1');
    Expect<string>(P.FindPath('steps.maximum').AsJSON).ToBe('200');
    Expect<string>(P.FindPath('steps.default').AsJSON).ToBe('100');
    Expect<string>(P.FindPath('serial.minimum').AsJSON).ToBe('1');
    Expect<string>(P.FindPath('serial.maximum').AsJSON).ToBe('18446744073709551615');
    Expect<string>(P.FindPath('offset.minimum').AsJSON).ToBe('-2147483648');
    Expect<string>(P.FindPath('offset.maximum').AsJSON).ToBe('2147483647');
    Expect<string>(P.FindPath('size.minimum').AsJSON).ToBe('0');
    Expect<string>(P.FindPath('size.maximum').AsJSON).ToBe('4294967295');
    Expect<string>(P.FindPath('data.items.minimum').AsJSON).ToBe('-9223372036854775808');
    Expect<string>(P.FindPath('data.items.maximum').AsJSON).ToBe('9223372036854775807');
  finally
    Schema.Free;
  end;
end;

var
  Calls: Integer;

function ShowSteps(AArguments: TJSONObject; const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  Inc(Calls);
  Result := MCPTextResult(IntToStr(AArguments.Get('steps', -1)));
end;

procedure TIntegerBounds.TestDispatch;
var
  Server: TMCPServer;
  Client: TMCPTestClient;

  procedure Check(const ATool, AArgs: string; AError: Boolean; const AText: string);
  var
    Reply: TJSONObject;
  begin
    Reply := Client.CallTool(ATool, AArgs);
    try
      Expect<Boolean>(Reply.FindPath('result.isError').AsBoolean).ToBe(AError);
      Expect<string>(Reply.FindPath('result.content[0].text').AsString).ToBe(AText);
    finally
      Reply.Free;
    end;
  end;

begin
  Calls := 0;
  Server := TMCPServer.Create('bounds', '1');
  try
    Server.RegisterTool('checked', 'steps', INPUT, ShowSteps);
    Server.RegisterTool('own', 'steps', INPUT, ShowSteps).ApplicationValidated;
    Client := TMCPTestClient.Create(Server);
    try
      Check('checked', '{"steps":0}', True, 'Argument "steps" must be at least 1');
      Check('checked', '{"steps":201}', True, 'Argument "steps" must be at most 200');
      Expect<Integer>(Calls).ToBe(0);
      Check('checked', '{"steps":1}', False, '1');
      Check('checked', '{"steps":200}', False, '200');
      Check('checked', '{}', False, '100');
      Check('own', '{"steps":201}', False, '201');
      Check('own', '{}', False, '-1');
      Expect<Integer>(Calls).ToBe(5);
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;
end;

function ReturnSteps(AArguments: TJSONObject; const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  Result := MCPStructuredResult(AArguments.Clone);
end;

procedure TIntegerBounds.TestOutput;
var
  Server: TMCPServer;
  Client: TMCPTestClient;
  Reply, Definition: TJSONObject;
begin
  Server := TMCPServer.Create('bounds', '1');
  try
    Definition := TJSONObject(MCPParseJSON('{"name":"output","inputSchema":' +
      '{"type":"object"},"outputSchema":' + INPUT + '}'));
    Server.RegisterTool(Definition, ReturnSteps);
    Client := TMCPTestClient.Create(Server);
    try
      Reply := Client.CallTool('output', '{"steps":201}');
      try
        Expect<Boolean>(Reply.FindPath('result.isError').AsBoolean).ToBe(True);
        Expect<Boolean>(Reply.FindPath('result.structuredContent') = nil).ToBe(True);
      finally
        Reply.Free;
      end;
      Reply := Client.CallTool('output', '{"steps":200}');
      try
        Expect<Integer>(Reply.FindPath('result.structuredContent.steps').AsInteger)
          .ToBe(200);
      finally
        Reply.Free;
      end;
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TIntegerBounds.SetupTests;
begin
  Test('builder rejects inconsistent bounds without changing its shared state', TestBuilder);
  Test('accept inclusive bounds only on integer schemas', TestSchema);
  Test('compare signed and unsigned bounds exactly, including in arrays', TestExact);
  Test('derive the entire published integer range and array item bounds', TestRTTI);
  Test('enforce input bounds and preserve application validation', TestDispatch);
  Test('enforce bounds on structured results', TestOutput);
end;

begin
  TestRunnerProgram.AddSuite(TIntegerBounds.Create('Integer bounds'));
  TestRunnerProgram.Run;
end.
