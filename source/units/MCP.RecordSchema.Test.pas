program MCP.RecordSchema.Test;

// Check the same typed input on 3.2.x through the class-based API.
// Only FPC 3.3.1 and later import the optional record unit.

{$I MCP.inc}

uses
  {$IFDEF UNIX}
  {$IF FPC_FULLVERSION >= 30301}
  cthreads,
  {$ENDIF}
  cwstring,
  {$ENDIF}
  {$IF FPC_FULLVERSION >= 30301}
  Math,
  SysUtils,

  fpjson,
  MCP.Content,
  MCP.Errors,
  MCP.JSONRPC,
  MCP.Protocol,
  MCP.RecordSchema,
  MCP.Schema,
  MCP.Server,
  MCP.Tasks,
  MCP.Testing,
  {$ELSE}
  fpjson,
  MCP.Schema,
  {$ENDIF}
  TestingPascalLibrary;

{$IF FPC_FULLVERSION >= 30301}

type
  TTestAction = reference to procedure;

  TLimit = 1..200;
  TSignedSub = -50..50;
  TShort5 = string[5];
  TMySet = set of Byte;
  TColor = (colRed, colGreen, colBlue);
  TSubColor = colGreen..colBlue;
  TSparse = (firstChoice = 0, thirdChoice = 2);
  {$PUSH}
  {$PACKENUM 1}
  TTemperature = (cold = -1, normal, hot);
  TOffset = (distant = -266, near);
  {$POP}
  TStringListArr = array of string;

  // Deliberately outside {$RTTI EXPLICIT FIELDS([vcPublic])}.
  TNoRttiArgs = record
  public
    query: string;
  end;

  // Declaration scope is shared. First use sets field RTTI per specialization.
  [MCPStrict]
  TScoped<T> = record
  public
    value: T;
  end;
  TOutsideByte = TScoped<Byte>;
  TOutsideOptWord = TMCPOptional<Word>;

  // Public and private RTTI enabled; private fields must still stay hidden.
  {$RTTI EXPLICIT FIELDS([vcPublic, vcPrivate])}
  TPrivateHiddenArgs = record
  private
    FSecret: string;
  public
    visible: string;
  end;
  {$RTTI INHERIT}

  {$RTTI EXPLICIT FIELDS([vcPublic])}
  TReusedByte = TScoped<Byte>;
  TScopedArgs = record
  public
    count: TScoped<Integer>;
    name: TScoped<string>;
  end;

  TWithOutsideOptArgs = record
  public
    val: TOutsideOptWord;
  end;

  TPackedEnums = record
  public
    temperature: TTemperature;
    distance: TOffset;
  end;

  TSparseArgs = record
  public
    choice: TSparse;
  end;

  TEmptyArgs = record
  end;

  TOnlyPrivateArgs = record
  private
    FHidden: Integer;
  end;

  TGreetArgs = record
  private
    FInternal: Integer;
  public
    [MCPDescription('Person to greet')]
    name: string;
  end;

  TSearchArgs = record
  public
    [MCPDescription('Search terms')]
    query: string;
    [MCPDescription('Maximum results')]
    [MCPDefault(20)]
    limit: TLimit;
  end;

  THitItem = record
  public
    title: string;
    score: Integer;
  end;
  THitItems = array of THitItem;

  TPageResult = record
  public
    items: THitItems;
    total: Integer;
    note: TMCPOptional<string>;
  end;

  // Generic output record.
  TGenericPage<T> = record
  public
    items: array of T;
    total: Integer;
  end;
  THitGenericPage = TGenericPage<THitItem>;

  // An ordinary record with these two names must never act as a wrapper.
  TLookalike<T> = record
  public
    HasValue: Boolean;
    Value: T;
  end;

  TEnvelope = record
  public
    contents: TLookalike<Integer>;
    [MCPUnsignedDefault(18446744073709551615)]
    mask: QWord;
  end;

  // Strict record without defaults for output-reuse validation test.
  [MCPStrict]
  TStrictOutOnly = record
  public
    includeArchived: Boolean;
    minScore: TSignedSub;
  end;

  // Per-record strictness fixtures.
  [MCPStrict]
  TFilter<T> = record
  public
    [MCPDescription('Category filter')]
    color: TMCPOptional<TColor>;
    [MCPDefault(False)]
    includeArchived: Boolean;
    [MCPName('min-score')]
    [MCPDefault(0)]
    minScore: T;
  end;
  TStrictFilter = TFilter<TSignedSub>;

  TLooseMeta = record
  public
    source: TMCPOptional<string>;
  end;

  [MCPStrict]
  TQuery<T> = record
  public
    [MCPDescription('Required query')]
    query: T;
    [MCPUnsignedDefault(High(QWord))]
    mask: QWord;
    [MCPDefault(10)]
    limit: TLimit;
    loose: TMCPOptional<TLooseMeta>;
  end;

  TStrictRootArgs = TQuery<string>;

  TMixedStrictArgs = record
  public
    query: string;
    filter: TStrictFilter;
    optFilter: TMCPOptional<TStrictFilter>;
    filters: array of TStrictFilter;
  end;

  // Header routing fixtures.
  THeaderFilter = record
  public
    [MCPHeader('Filter-Color')]
    color: TMCPOptional<TColor>;
    [MCPHeader('Filter-Flag')]
    [MCPDefault(False)]
    enabled: Boolean;
  end;

  [MCPStrict]
  THeaderArgs = record
  public
    [MCPHeader('Tenant')]
    [MCPDescription('Tenant identifier')]
    tenant: string;
    [MCPHeader('Max-Items')]
    [MCPDefault(5)]
    maxItems: TLimit;
    filter: TMCPOptional<THeaderFilter>;
  end;

  // Optional zero / false / empty distinction.
  TOptionalProbeArgs = record
  public
    flag: TMCPOptional<Boolean>;
    count: TMCPOptional<Integer>;
    labelText: TMCPOptional<string>;
    color: TMCPOptional<TColor>;
    tags: TMCPOptional<TStringListArr>;
    filter: TMCPOptional<TStrictFilter>;
  end;

  // Scalar matrix + 64-bit unsigned defaults + aliases + UTF-8.
  TScalarMatrixArgs = record
  public
    short5: TShort5;
    uni: UnicodeString;
    wide: WideString;
    bigU: QWord;
    [MCPUnsignedDefault(42)]
    smallUDef: Word;
    [MCPUnsignedDefault(9223372036854775808)]
    aboveInt64Def: QWord;
    [MCPUnsignedDefault('18446744073709551615')]
    maxQWordDef: QWord;
    bigI: Int64;
    subCol: TSubColor;
    [MCPDefault(1.5)]
    weight: Single;
    [MCPDefault(-2.25)]
    ratio: Double;
    [MCPName('dry-run')]
    [MCPDefault(False)]
    dryRun: Boolean;
  end;

  TScalarMatrixResult = record
  public
    short5: TShort5;
    uni: UnicodeString;
    wide: WideString;
    bigU: QWord;
    smallUDef: Word;
    aboveInt64Def: QWord;
    maxQWordDef: QWord;
    bigI: Int64;
    subCol: TSubColor;
    weight: Single;
    ratio: Double;
    [MCPName('dry-run')]
    dryRun: Boolean;
  end;

  TManagedArgs = record
  public
    title: string;
    tags: TStringListArr;
    [MCPDefault(5)]
    limit: TLimit;
  end;

  TFloatResult = record
  public
    value: Double;
  end;

  // Negative registration guard fixtures.
  [MCPName('wrong')]
  TNameOnRecord = record public value: string; end;
  [MCPStrict] [MCPStrict]
  TDuplicateStrict = record public value: string; end;
  TOverlapping = record
    case Byte of
      0: (a: Byte);
      1: (b: Word);
  end;
  TBadSetArgs = record public flags: TMySet; end;
  TBadPtrArgs = record public raw: Pointer; end;
  TBadObjArgs = record public obj: TObject; end;
  TBadStaticArrArgs = record public fixed: array[0..1] of Integer; end;
  TBadByteBoolArgs = record public flag: ByteBool; end;
  TBadCurrencyArgs = record public price: Currency; end;
  TDupNameArgs = record public [MCPName('a')] x: string; [MCPName('a')] y: string; end;
  TEmptyNameArgs = record public [MCPName('')] x: string; end;
  TDupDescArgs = record public [MCPDescription('a')] [MCPDescription('b')] x: string; end;
  TStrictOnFieldArgs = record public [MCPStrict] f: TStrictFilter; end;
  TBadDefTypeArgs = record public [MCPDefault('x')] n: Integer; end;
  TBadDefLowArgs = record public [MCPDefault(0)] n: TLimit; end;
  TBadDefHighArgs = record public [MCPDefault(201)] n: TLimit; end;
  TBadDefNegUArgs = record public [MCPDefault(-1)] n: Byte; end;
  TBadDefEnumArgs = record public [MCPDefault('COLRED')] c: TColor; end;
  TBadDefArrArgs = record public [MCPDefault('x')] a: TStringListArr; end;
  TBadDefSingleArgs = record public [MCPDefault(1e300)] s: Single; end;
  TDupDefArgs = record public [MCPDefault(1)] [MCPUnsignedDefault(2)] n: Word; end;
  TWrapAndDefArgs = record public [MCPDefault(1)] n: TMCPOptional<Integer>; end;
  TBadUDefTypeArgs = record public [MCPUnsignedDefault(1)] n: Integer; end;
  TBadUDefStrArgs = record public [MCPUnsignedDefault('18446744073709551616')] n: QWord; end;
  TBadUDefSignArgs = record public [MCPUnsignedDefault('-1')] n: QWord; end;
  TBadUDefRangeArgs = record public [MCPUnsignedDefault(300)] n: Byte; end;
  TBadHeaderTokenArgs = record public [MCPHeader('Bad Header')] x: string; end;
  TBadHeaderEmptyArgs = record public [MCPHeader('')] x: string; end;
  TBadHeaderFloatArgs = record public [MCPHeader('Rate')] x: Double; end;
  TBadHeaderDupFieldArgs = record public [MCPHeader('A')] [MCPHeader('B')] x: string; end;
  TBadHeaderCaseDupArgs = record public [MCPHeader('Tenant')] a: string; [MCPHeader('tenant')] b: string; end;
  THeaderInArrElem = record public [MCPHeader('Item')] id: string; end;
  TBadHeaderInArrArgs = record public items: array of THeaderInArrElem; end;

  TNest1 = record public v: Integer; end;
  TNest2 = record public n: TNest1; end;
  TNest3 = record public n: TNest2; end;
  TNest4 = record public n: TNest3; end;
  TNest5 = record public n: TNest4; end;
  TNest6 = record public n: TNest5; end;
  TNest7 = record public n: TNest6; end;
  TNest8 = record public n: TNest7; end;
  TNest9 = record public n: TNest8; end;
  TNest10 = record public n: TNest9; end;
  TNest11 = record public n: TNest10; end;
  TNest12 = record public n: TNest11; end;
  TNest13 = record public n: TNest12; end;
  TNest14 = record public n: TNest13; end;
  TNest15 = record public n: TNest14; end;
  TNest16 = record public n: TNest15; end;
  TNest17 = record public n: TNest16; end;
  TNest18 = record public n: TNest17; end;
  {$RTTI INHERIT}

  // Object-method handler carrier for method-callback verification.
  TMethodHost = class
  public
    Prefix: string;
    SummaryCalls: Integer;
    function Greet(const AArgs: TGreetArgs): string;
    function GreetCtx(const AArgs: TGreetArgs;
      const ACtx: TMCPRequestContext): string;
    function BuildPage(const AArgs: TSearchArgs): TPageResult;
    function BuildPageCtx(const AArgs: TSearchArgs;
      const ACtx: TMCPRequestContext): TPageResult;
    function SummarizePage(const AArgs: TSearchArgs;
      const AValue: TPageResult; const ACtx: TMCPRequestContext): string;
    function CustomResult(const AArgs: TGreetArgs): TMCPToolResult;
    function CustomResultCtx(const AArgs: TSearchArgs;
      const ACtx: TMCPRequestContext): TMCPToolResult;
  end;

  TCaptureState = record
    Entered: PRTLEvent;
    Running: LongInt;
    Releases: LongInt;
    AfterCancel: string;
  end;
  PCaptureState = ^TCaptureState;

  ICapturedValue = interface
    function Read(const AArgs: TManagedArgs): string;
  end;

  TCapturedValue = class(TInterfacedObject, ICapturedValue)
  private
    FState: PCaptureState;
  public
    constructor Create(AState: PCaptureState);
    destructor Destroy; override;
    function Read(const AArgs: TManagedArgs): string;
  end;

  TRecordSchemaSuite = class(TTestSuite)
  private
    procedure TestCallableFormsAndToolOptions;
    procedure TestSummarizeLifecycleAndErrors;
    procedure TestEnumOrdinals;
    procedure TestScalarArrayAndGenericOutputs;
    procedure TestRegisterResultAndOutputValidation;
    procedure TestOptionalOmissionZeroAndNull;
    procedure TestScalarMatrixUnsignedDefaultsAndUtf8;
    procedure TestGenericFirstSpecialization;
    procedure TestPerRecordStrictnessAndRawUnchanged;
    procedure TestHeaderAnnotationsAndRouting;
    procedure TestDirectBindingWithoutSeeding;
    procedure TestRegistrationGuardsAndNegatives;
    procedure TestCallbackOwnership;
    procedure TestTaskDrainsBeforeCallbackRelease;
    procedure TestFailedRegistrationLifetimeAndExceptions;
  public
    procedure SetupTests; override;
  end;

{ ───────── Standalone handler functions ───────── }

function StandaloneGreet(const AArgs: TGreetArgs): string;
begin
  Result := 'fn:' + AArgs.name;
end;

function StandaloneGreetCtx(const AArgs: TGreetArgs;
  const ACtx: TMCPRequestContext): string;
begin
  Result := 'fnctx:' + AArgs.name + '@' + ACtx.ClientName;
end;

function StandalonePage(const AArgs: TSearchArgs): TPageResult;
begin
  Result := Default(TPageResult);
  SetLength(Result.items, 1);
  Result.items[0].title := AArgs.query;
  Result.items[0].score := AArgs.limit;
  Result.total := 1;
end;

function StandalonePageCtx(const AArgs: TSearchArgs;
  const ACtx: TMCPRequestContext): TPageResult;
begin
  Result := StandalonePage(AArgs);
  Result.note := TMCPOptional<string>.Some(ACtx.ClientName);
end;

function StandaloneSummarize(const AArgs: TSearchArgs;
  const AValue: TPageResult; const ACtx: TMCPRequestContext): string;
begin
  Result := Format('%s:%d:%s', [AArgs.query, AValue.total, ACtx.ClientName]);
end;

function StandaloneResultNoSchema(const AArgs: TGreetArgs): TMCPToolResult;
begin
  Result := MCPImageResult(TBytes.Create($89, $50, $4E, $47), 'image/png');
end;

function StandaloneResultTyped(const AArgs: TSearchArgs;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Page: TPageResult;
begin
  Page := StandalonePageCtx(AArgs, ACtx);
  Result := MCPRecordResult<TPageResult>('typed:' + AArgs.query, Page);
end;

{ ───────── TMethodHost ───────── }

function TMethodHost.Greet(const AArgs: TGreetArgs): string;
begin
  Result := Prefix + AArgs.name;
end;

function TMethodHost.GreetCtx(const AArgs: TGreetArgs;
  const ACtx: TMCPRequestContext): string;
begin
  Result := Prefix + AArgs.name + '@' + ACtx.ClientName;
end;

function TMethodHost.BuildPage(const AArgs: TSearchArgs): TPageResult;
begin
  Result := StandalonePage(AArgs);
  Result.items[0].title := Prefix + AArgs.query;
end;

function TMethodHost.BuildPageCtx(const AArgs: TSearchArgs;
  const ACtx: TMCPRequestContext): TPageResult;
begin
  Result := BuildPage(AArgs);
  Result.note := TMCPOptional<string>.Some(ACtx.ClientName);
end;

function TMethodHost.SummarizePage(const AArgs: TSearchArgs;
  const AValue: TPageResult; const ACtx: TMCPRequestContext): string;
begin
  Inc(SummaryCalls);
  Result := Format('%s%s=%d(%s)',
    [Prefix, AArgs.query, AValue.total, ACtx.ClientName]);
end;

function TMethodHost.CustomResult(const AArgs: TGreetArgs): TMCPToolResult;
begin
  Result := MCPTextResult(Prefix + 'res:' + AArgs.name);
end;

function TMethodHost.CustomResultCtx(const AArgs: TSearchArgs;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  Result := MCPRecordResult<TPageResult>(BuildPageCtx(AArgs, ACtx));
end;

{ ───────── Assertion helpers ───────── }

procedure ExpectRaises(AExceptionClass: ExceptClass; AProc: TTestAction;
  const ASubstr: string = '');
var
  Raised: Boolean;
  Msg: string;
begin
  Raised := False;
  Msg := '';
  try
    AProc();
  except
    on E: Exception do
    begin
      if E.InheritsFrom(AExceptionClass) then
      begin
        Raised := True;
        Msg := E.Message;
      end
      else
        raise;
    end;
  end;
  Expect<Boolean>(Raised).ToBe(True);
  if ASubstr <> '' then
    if Pos(LowerCase(ASubstr), LowerCase(Msg)) = 0 then
      raise ETestAssertionError.CreateFmt(
        'Expected error containing "%s" but got "%s"', [ASubstr, Msg]);
end;

procedure ExpectToolError(AClient: TMCPTestClient;
  const ATool, AArgsJson, AExpectedText: string);
var
  Resp: TJSONObject;
begin
  Resp := AClient.CallTool(ATool, AArgsJson);
  try
    Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(True);
    Expect<string>(Resp.FindPath('result.content[0].text').AsString)
      .ToBe(AExpectedText);
  finally
    Resp.Free;
  end;
end;

procedure ExpectToolText(AClient: TMCPTestClient;
  const ATool, AArgsJson, AExpectedText: string);
var
  Resp: TJSONObject;
begin
  Resp := AClient.CallTool(ATool, AArgsJson);
  try
    Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(False);
    Expect<string>(Resp.FindPath('result.content[0].text').AsString)
      .ToBe(AExpectedText);
  finally
    Resp.Free;
  end;
end;

function FindToolDef(AListResp: TJSONObject; const AName: string): TJSONObject;
var
  ToolsArr: TJSONArray;
  I: Integer;
begin
  Result := nil;
  ToolsArr := TJSONArray(AListResp.FindPath('result.tools'));
  if ToolsArr = nil then
    Exit;
  for I := 0 to ToolsArr.Count - 1 do
    if ToolsArr.Objects[I].Get('name', '') = AName then
      Exit(ToolsArr.Objects[I]);
end;

function ParseObj(const AJson: string): TJSONObject;
var
  Data: TJSONData;
begin
  Data := MCPParseJSON(AJson);
  if (Data = nil) or (Data.JSONType <> jtObject) then
  begin
    Data.Free;
    raise Exception.Create('Expected JSON object');
  end;
  Result := TJSONObject(Data);
end;

{ ───────── Suite tests ───────── }

procedure TRecordSchemaSuite.TestCallableFormsAndToolOptions;
var
  Server: TMCPServer;
  Tools: TMCPTools;
  Host: TMethodHost;
  Client: TMCPTestClient;
  Resp, Def: TJSONObject;
begin
  Host := TMethodHost.Create;
  Host.Prefix := 'm:';
  Server := TMCPServer.Create('callables', '1.0.0');
  try
    Tools := MCPTools(Server);
    // Standalone functions
    Tools.RegisterText<TGreetArgs>('t_fn', 'Fn text', StandaloneGreet)
      .Title('Greet Fn').ReadOnlyHint.IdempotentHint;
    Tools.RegisterText<TGreetArgs>('t_fn_ctx', 'Fn ctx', StandaloneGreetCtx);
    Tools.Register<TSearchArgs, TPageResult>('r_fn', 'Fn rec', StandalonePage);
    Tools.Register<TSearchArgs, TPageResult>('r_fn_sum', 'Fn sum',
      StandalonePageCtx, StandaloneSummarize);
    // Object methods
    Tools.RegisterText<TGreetArgs>('t_obj', 'Obj text', Host.Greet);
    Tools.RegisterText<TGreetArgs>('t_obj_ctx', 'Obj ctx', Host.GreetCtx);
    Tools.Register<TSearchArgs, TPageResult>('r_obj_sum', 'Obj sum',
      Host.BuildPageCtx, Host.SummarizePage);
    // Anonymous callbacks
    Tools.RegisterText<TGreetArgs>('t_anon', 'Anon text',
      function(const AArgs: TGreetArgs): string
      begin
        Result := 'a:' + AArgs.name;
      end);
    Tools.RegisterText<TGreetArgs>('t_anon_ctx', 'Anon ctx',
      function(const AArgs: TGreetArgs; const ACtx: TMCPRequestContext): string
      begin
        Result := 'ac:' + AArgs.name + '@' + ACtx.ClientName;
      end);
    Tools.Register<TSearchArgs, TPageResult>('r_anon', 'Anon rec',
      function(const AArgs: TSearchArgs;
        const ACtx: TMCPRequestContext): TPageResult
      begin
        Result := StandalonePageCtx(AArgs, ACtx);
      end,
      function(const AArgs: TSearchArgs; const AValue: TPageResult;
        const ACtx: TMCPRequestContext): string
      begin
        Result := 'anon:' + AArgs.query + '/' + IntToStr(AValue.total);
      end);
    // Private fields hidden even when compiler emits private field RTTI
    Tools.RegisterText<TPrivateHiddenArgs>('priv', 'Private check',
      function(const AArgs: TPrivateHiddenArgs): string
      begin
        Result := AArgs.visible;
      end);

    Client := TMCPTestClient.Create(Server);
    try
      Client.ClientName := 'probe-client';

      Resp := Client.ListTools;
      try
        Def := FindToolDef(Resp, 't_fn');
        Expect<string>(Def.Get('title', '')).ToBe('Greet Fn');
        Expect<Boolean>(Def.FindPath('annotations.readOnlyHint').AsBoolean)
          .ToBe(True);
        Expect<Boolean>(Def.FindPath('annotations.idempotentHint').AsBoolean)
          .ToBe(True);
        Expect<Boolean>(Def.FindPath('inputSchema.properties.FInternal') = nil)
          .ToBe(True);
        Def := FindToolDef(Resp, 'priv');
        Expect<Boolean>(Def.FindPath('inputSchema.properties.visible') <> nil)
          .ToBe(True);
        Expect<Boolean>(Def.FindPath('inputSchema.properties.FSecret') = nil)
          .ToBe(True);
      finally
        Resp.Free;
      end;

      ExpectToolText(Client, 't_fn', '{"name":"Ada"}', 'fn:Ada');
      ExpectToolText(Client, 't_fn_ctx', '{"name":"Ada"}',
        'fnctx:Ada@probe-client');
      ExpectToolText(Client, 't_obj', '{"name":"Ada"}', 'm:Ada');
      ExpectToolText(Client, 't_obj_ctx', '{"name":"Ada"}',
        'm:Ada@probe-client');
      ExpectToolText(Client, 't_anon', '{"name":"Ada"}', 'a:Ada');
      ExpectToolText(Client, 't_anon_ctx', '{"name":"Ada"}',
        'ac:Ada@probe-client');

      // Default compact JSON text when Summarize is omitted
      Resp := Client.CallTool('r_fn', '{"query":"pascal"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(False);
        Expect<string>(Resp.FindPath('result.content[0].text').AsString)
          .ToBe('{ "items" : [{ "title" : "pascal", "score" : 20 }], "total" : 1 }');
        Expect<Boolean>(Resp.FindPath('result.structuredContent.note') = nil)
          .ToBe(True);
      finally
        Resp.Free;
      end;

      ExpectToolText(Client, 'r_fn_sum', '{"query":"pascal"}',
        'pascal:1:probe-client');
      ExpectToolText(Client, 'r_obj_sum', '{"query":"pascal"}',
        'm:pascal=1(probe-client)');
      Expect<Integer>(Host.SummaryCalls).ToBe(1);
      ExpectToolText(Client, 'r_anon', '{"query":"pascal"}', 'anon:pascal/1');
    finally
      Client.Free;
    end;
  finally
    Server.Free;
    Host.Free;
  end;
end;

procedure TRecordSchemaSuite.TestSummarizeLifecycleAndErrors;
var
  Server: TMCPServer;
  Tools: TMCPTools;
  Client: TMCPTestClient;
  SumCalls: Integer;
  Resp: TJSONObject;
begin
  SumCalls := 0;
  Server := TMCPServer.Create('summary-life', '1.0.0');
  try
    Tools := MCPTools(Server);
    Tools.Register<TSearchArgs, TFloatResult>('nan_sum', 'NaN output',
      function(const AArgs: TSearchArgs): TFloatResult
      begin
        if AArgs.query = 'boom' then
          raise Exception.Create('handler boom');
        if AArgs.query = 'nan' then
          Result.value := NaN
        else
          Result.value := 2.5;
      end,
      function(const AArgs: TSearchArgs; const AValue: TFloatResult;
        const ACtx: TMCPRequestContext): string
      begin
        Inc(SumCalls);
        if AArgs.query = 'sumboom' then
          raise Exception.Create('summary boom');
        Result := Format('%s=%.1f', [AArgs.query, AValue.value]);
      end);

    Tools.Register<TSearchArgs, TLimit>('invalid_result', 'Bad subrange',
      function(const AArgs: TSearchArgs): TLimit
      begin
        // Simulate an unchecked result from application code.
        Result := 1;
        FillChar(Result, SizeOf(Result), 0);
      end,
      function(const AArgs: TSearchArgs; const AValue: TLimit;
        const ACtx: TMCPRequestContext): string
      begin
        Inc(SumCalls);
        Result := 'invalid';
      end);
    Client := TMCPTestClient.Create(Server);
    try
      Resp := Client.CallTool('invalid_result', '{"query":"x"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(True);
      finally
        Resp.Free;
      end;
      Expect<Integer>(SumCalls).ToBe(0);
      // Bind failure -> Summarize not called
      ExpectToolError(Client, 'nan_sum', '{}',
        'Missing required argument "query"');
      Expect<Integer>(SumCalls).ToBe(0);

      // Handler exception -> Summarize not called
      Resp := Client.CallTool('nan_sum', '{"query":"boom"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(True);
        Expect<Boolean>(Pos('handler boom',
          Resp.FindPath('result.content[0].text').AsString) > 0).ToBe(True);
      finally
        Resp.Free;
      end;
      Expect<Integer>(SumCalls).ToBe(0);

      // Serialization failure (NaN) -> Summarize not called
      Resp := Client.CallTool('nan_sum', '{"query":"nan"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(True);
      finally
        Resp.Free;
      end;
      Expect<Integer>(SumCalls).ToBe(0);

      // Summarize exception -> structured content freed, isError returned
      Resp := Client.CallTool('nan_sum', '{"query":"sumboom"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(True);
        Expect<Boolean>(Pos('summary boom',
          Resp.FindPath('result.content[0].text').AsString) > 0).ToBe(True);
      finally
        Resp.Free;
      end;
      Expect<Integer>(SumCalls).ToBe(1);

      // Success -> Summarize called once
      ExpectToolText(Client, 'nan_sum', '{"query":"ok"}', 'ok=2.5');
      Expect<Integer>(SumCalls).ToBe(2);
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TRecordSchemaSuite.TestEnumOrdinals;
var
  Server: TMCPServer;
  Tools: TMCPTools;
  Client: TMCPTestClient;
  Resp: TJSONObject;
begin
  Server := TMCPServer.Create('enums', '1.0.0');
  try
    Tools := MCPTools(Server);
    Tools.Register<TPackedEnums, TPackedEnums>('echo', 'Echo signed enums',
      function(const AArgs: TPackedEnums): TPackedEnums
      begin
        Result := AArgs;
      end);
    Client := TMCPTestClient.Create(Server);
    try
      Resp := Client.CallTool('echo', '{"temperature":"cold","distance":"distant"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(False);
        Expect<string>(Resp.FindPath('result.structuredContent.temperature')
          .AsString).ToBe('cold');
        Expect<string>(Resp.FindPath('result.structuredContent.distance')
          .AsString).ToBe('distant');
      finally
        Resp.Free;
      end;
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TRecordSchemaSuite.TestScalarArrayAndGenericOutputs;
var
  Server: TMCPServer;
  Tools: TMCPTools;
  Client: TMCPTestClient;
  Resp, Def: TJSONObject;
begin
  Server := TMCPServer.Create('outputs', '1.0.0');
  try
    Tools := MCPTools(Server);
    Tools.Register<TEmptyArgs, Integer>('out_int', 'Scalar int',
      function(const AArgs: TEmptyArgs): Integer
      begin
        Result := 42;
      end);
    Tools.Register<TEmptyArgs, Boolean>('out_bool', 'Scalar bool',
      function(const AArgs: TEmptyArgs): Boolean
      begin
        Result := True;
      end);
    Tools.Register<TEmptyArgs, TColor>('out_enum', 'Scalar enum',
      function(const AArgs: TEmptyArgs): TColor
      begin
        Result := colBlue;
      end);
    Tools.Register<TEmptyArgs, TStringListArr>('out_arr', 'String array',
      function(const AArgs: TEmptyArgs): TStringListArr
      begin
        Result := TStringListArr.Create('alpha', 'beta');
      end);
    Tools.Register<TEmptyArgs, THitItems>('out_rec_arr', 'Record array',
      function(const AArgs: TEmptyArgs): THitItems
      begin
        Result := nil;
        SetLength(Result, 1);
        Result[0].title := 'first';
        Result[0].score := 9;
      end);
    Tools.Register<TEmptyArgs, THitGenericPage>('out_gen', 'Generic output',
      function(const AArgs: TEmptyArgs): THitGenericPage
      begin
        Result := Default(THitGenericPage);
        SetLength(Result.items, 1);
        Result.items[0].title := 'gen';
        Result.items[0].score := 7;
        Result.total := 1;
      end);

    Client := TMCPTestClient.Create(Server);
    try
      Resp := Client.ListTools;
      try
        Def := FindToolDef(Resp, 'out_int');
        Expect<string>(Def.FindPath('outputSchema.type').AsString)
          .ToBe('integer');
        Def := FindToolDef(Resp, 'out_enum');
        Expect<string>(Def.FindPath('outputSchema.type').AsString)
          .ToBe('string');
        Expect<Integer>(TJSONArray(Def.FindPath('outputSchema.enum')).Count)
          .ToBe(3);
        Def := FindToolDef(Resp, 'out_rec_arr');
        Expect<string>(Def.FindPath('outputSchema.type').AsString)
          .ToBe('array');
        Expect<string>(Def.FindPath('outputSchema.items.type').AsString)
          .ToBe('object');
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('out_int', '{}');
      try
        Expect<Integer>(Resp.FindPath('result.structuredContent').AsInteger)
          .ToBe(42);
        Expect<string>(Resp.FindPath('result.content[0].text').AsString)
          .ToBe('42');
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('out_bool', '{}');
      try
        Expect<Boolean>(Resp.FindPath('result.structuredContent').AsBoolean)
          .ToBe(True);
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('out_enum', '{}');
      try
        Expect<string>(Resp.FindPath('result.structuredContent').AsString)
          .ToBe('colBlue');
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('out_arr', '{}');
      try
        Expect<string>(Resp.FindPath('result.content[0].text').AsString)
          .ToBe('["alpha", "beta"]');
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('out_rec_arr', '{}');
      try
        Expect<string>(Resp.FindPath('result.structuredContent[0].title').AsString)
          .ToBe('first');
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('out_gen', '{}');
      try
        Expect<string>(Resp.FindPath('result.structuredContent.items[0].title')
          .AsString).ToBe('gen');
      finally
        Resp.Free;
      end;
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TRecordSchemaSuite.TestRegisterResultAndOutputValidation;
var
  Server: TMCPServer;
  Tools: TMCPTools;
  Host: TMethodHost;
  Client: TMCPTestClient;
  Resp, Def: TJSONObject;
begin
  Host := TMethodHost.Create;
  Host.Prefix := 'h:';
  Server := TMCPServer.Create('res-tools', '1.0.0');
  try
    Tools := MCPTools(Server);
    // RegisterResult without outputSchema (standalone, method, anon)
    Tools.RegisterResult<TGreetArgs>('img_only', 'Image result',
      StandaloneResultNoSchema);
    Tools.RegisterResult<TGreetArgs>('res_obj', 'Obj result', Host.CustomResult);
    Tools.RegisterResult<TGreetArgs>('res_anon_ctx', 'Anon result ctx',
      function(const AArgs: TGreetArgs;
        const ACtx: TMCPRequestContext): TMCPToolResult
      begin
        Result := MCPTextResult(AArgs.name + ':' + ACtx.ClientName);
      end);
    // RegisterResult WITH typed outputSchema (record, scalar, strict record reuse)
    Tools.RegisterResult<TSearchArgs, TPageResult>('typed_fn', 'Typed fn',
      StandaloneResultTyped);
    Tools.RegisterResult<TSearchArgs, TPageResult>('typed_obj', 'Typed obj',
      Host.CustomResultCtx);
    Tools.RegisterResult<TGreetArgs, Integer>('typed_scalar', 'Typed scalar',
      function(const AArgs: TGreetArgs): TMCPToolResult
      begin
        if AArgs.name = 'bad' then
          Exit(MCPRecordResult<string>('wrong type', 'not-int'));
        Result := MCPRecordResult<Integer>('count is 7', 7);
      end);
    // Strict record reused as output must NOT emit additionalProperties:false
    // and must keep server OutputValidate active.
    Tools.RegisterResult<TGreetArgs, TStrictOutOnly>('strict_as_out',
      'Strict record output',
      function(const AArgs: TGreetArgs): TMCPToolResult
      var
        F: TStrictOutOnly;
      begin
        if AArgs.name = 'bad' then
          Exit(MCPStructuredResult('bad',
            TJSONObject.Create(['includeArchived', 'not-a-bool'])));
        F := Default(TStrictOutOnly);
        F.includeArchived := True;
        F.minScore := 5;
        Result := MCPRecordResult<TStrictOutOnly>('ok', F);
      end);

    Client := TMCPTestClient.Create(Server);
    try
      Client.ClientName := 'res-client';
      Resp := Client.ListTools;
      try
        Def := FindToolDef(Resp, 'img_only');
        Expect<Boolean>(Def.Find('outputSchema') = nil).ToBe(True);
        Def := FindToolDef(Resp, 'typed_fn');
        Expect<string>(Def.FindPath('outputSchema.type').AsString)
          .ToBe('object');
        Def := FindToolDef(Resp, 'strict_as_out');
        Expect<Boolean>(Def.FindPath('outputSchema.additionalProperties') = nil)
          .ToBe(True);
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('img_only', '{"name":"x"}');
      try
        Expect<string>(Resp.FindPath('result.content[0].type').AsString)
          .ToBe('image');
      finally
        Resp.Free;
      end;

      ExpectToolText(Client, 'res_obj', '{"name":"x"}', 'h:res:x');
      ExpectToolText(Client, 'res_anon_ctx', '{"name":"x"}', 'x:res-client');

      Resp := Client.CallTool('typed_fn', '{"query":"q"}');
      try
        Expect<string>(Resp.FindPath('result.content[0].text').AsString)
          .ToBe('typed:q');
        Expect<string>(Resp.FindPath('result.structuredContent.note').AsString)
          .ToBe('res-client');
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('typed_obj', '{"query":"q"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(False);
        Expect<string>(Resp.FindPath('result.structuredContent.items[0].title')
          .AsString).ToBe('h:q');
      finally
        Resp.Free;
      end;

      // Server output validation catches mismatched structuredContent
      Resp := Client.CallTool('typed_scalar', '{"name":"ok"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(False);
        Expect<Integer>(Resp.FindPath('result.structuredContent').AsInteger)
          .ToBe(7);
        Expect<string>(Resp.FindPath('result.content[0].text').AsString)
          .ToBe('count is 7');
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('typed_scalar', '{"name":"bad"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(True);
        Expect<Boolean>(Pos('outputSchema',
          Resp.FindPath('result.content[0].text').AsString) > 0).ToBe(True);
      finally
        Resp.Free;
      end;

      Resp := Client.CallTool('strict_as_out', '{"name":"bad"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(True);
        Expect<Boolean>(Pos('outputSchema',
          Resp.FindPath('result.content[0].text').AsString) > 0).ToBe(True);
      finally
        Resp.Free;
      end;
    finally
      Client.Free;
    end;
  finally
    Server.Free;
    Host.Free;
  end;
end;

procedure TRecordSchemaSuite.TestOptionalOmissionZeroAndNull;
var
  Server: TMCPServer;
  Tools: TMCPTools;
  Client: TMCPTestClient;
  OptNone, OptSome: TMCPOptional<Integer>;
begin
  OptNone := TMCPOptional<Integer>.None;
  OptSome := TMCPOptional<Integer>.Some(0);
  Expect<Boolean>(OptNone.HasValue).ToBe(False);
  Expect<Boolean>(OptSome.HasValue).ToBe(True);
  Expect<Integer>(OptSome.Value).ToBe(0);

  Server := TMCPServer.Create('opt', '1.0.0');
  try
    Tools := MCPTools(Server);
    Tools.RegisterText<TOptionalProbeArgs>('probe', 'Optional probe',
      function(const AArgs: TOptionalProbeArgs): string
      begin
        Result := Format('f=%d:%d;c=%d:%d;l=%d:%s;e=%d:%d;t=%d:%d;r=%d:%d',
          [Ord(AArgs.flag.HasValue), Ord(AArgs.flag.Value),
           Ord(AArgs.count.HasValue), AArgs.count.Value,
           Ord(AArgs.labelText.HasValue), AArgs.labelText.Value,
           Ord(AArgs.color.HasValue), Ord(AArgs.color.Value),
           Ord(AArgs.tags.HasValue), Length(AArgs.tags.Value),
           Ord(AArgs.filter.HasValue), Ord(AArgs.filter.Value.color.HasValue)]);
      end);

    Client := TMCPTestClient.Create(Server);
    try
      // Everything omitted
      ExpectToolText(Client, 'probe', '{}',
        'f=0:0;c=0:0;l=0:;e=0:0;t=0:0;r=0:0');

      // Explicit false, zero, empty string, enum ord 0, empty array, empty record
      ExpectToolText(Client, 'probe',
        '{"flag":false,"count":0,"labelText":"","color":"colRed",' +
        '"tags":[],"filter":{"color":"colRed"}}',
        'f=1:0;c=1:0;l=1:;e=1:0;t=1:0;r=1:1');

      // Explicit nulls must be rejected on every optional wrapper
      ExpectToolError(Client, 'probe', '{"flag":null}',
        'Argument "flag" must be a boolean');
      ExpectToolError(Client, 'probe', '{"count":null}',
        'Argument "count" must be an integer');
      ExpectToolError(Client, 'probe', '{"filter":null}',
        'Argument "filter" must be an object');
      ExpectToolError(Client, 'probe', '{"filter":{"color":null}}',
        'Argument "filter.color" must be a string');
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TRecordSchemaSuite.TestScalarMatrixUnsignedDefaultsAndUtf8;
var
  Server: TMCPServer;
  Tools: TMCPTools;
  Client: TMCPTestClient;
  Resp: TJSONObject;
  Utf8Payload: string;
begin
  // Multi-byte CJK + astral-plane emoji (4-byte UTF-8) for wire-exact test.
  Utf8Payload := '日本語🚀';
  Server := TMCPServer.Create('scalars', '1.0.0');
  try
    Tools := MCPTools(Server);
    Tools.Register<TScalarMatrixArgs, TScalarMatrixResult>('matrix',
      'Scalar matrix',
      function(const AArgs: TScalarMatrixArgs): TScalarMatrixResult
      begin
        Result.short5 := AArgs.short5;
        Result.uni := AArgs.uni;
        Result.wide := AArgs.wide;
        Result.bigU := AArgs.bigU;
        Result.smallUDef := AArgs.smallUDef;
        Result.aboveInt64Def := AArgs.aboveInt64Def;
        Result.maxQWordDef := AArgs.maxQWordDef;
        Result.bigI := AArgs.bigI;
        Result.subCol := AArgs.subCol;
        Result.weight := AArgs.weight;
        Result.ratio := AArgs.ratio;
        Result.dryRun := AArgs.dryRun;
      end);

    Client := TMCPTestClient.Create(Server);
    try
      Resp := Client.ListTools;
      try
        Expect<string>(FindToolDef(Resp, 'matrix')
          .FindPath('inputSchema.properties.maxQWordDef.default').AsJSON)
          .ToBe('18446744073709551615');
      finally
        Resp.Free;
      end;

      // Omit all defaulted fields (including full 64-bit MCPUnsignedDefault)
      Resp := Client.CallTool('matrix',
        '{"short5":"ab123","uni":"' + Utf8Payload + '","wide":"' + Utf8Payload +
        '","bigU":18446744073709551615,"bigI":-9223372036854775808,' +
        '"subCol":"colGreen"}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(False);
        Expect<Integer>(Resp.FindPath('result.structuredContent.smallUDef')
          .AsInteger).ToBe(42);
        Expect<string>(Resp.FindPath('result.structuredContent.aboveInt64Def')
          .AsJSON).ToBe('9223372036854775808');
        Expect<string>(Resp.FindPath('result.structuredContent.maxQWordDef')
          .AsJSON).ToBe('18446744073709551615');
        Expect<string>(Resp.FindPath('result.structuredContent.bigU').AsJSON)
          .ToBe('18446744073709551615');
        Expect<string>(Resp.FindPath('result.structuredContent.bigI').AsJSON)
          .ToBe('-9223372036854775808');
        Expect<Boolean>(Resp.FindPath('result.structuredContent.dry-run')
          .AsBoolean).ToBe(False);
        // Byte-exact check on the raw encoded wire line (not decoded value)
        Expect<Boolean>(Pos('"uni" : "' + Utf8Payload + '"',
          Client.LastResponseLine) > 0).ToBe(True);
        Expect<Boolean>(Pos('"wide" : "' + Utf8Payload + '"',
          Client.LastResponseLine) > 0).ToBe(True);
      finally
        Resp.Free;
      end;

      // ShortString byte capacity rejected
      ExpectToolError(Client, 'matrix',
        '{"short5":"123456","uni":"a","wide":"a","bigU":1,"bigI":1,' +
        '"subCol":"colGreen"}',
        'Argument "short5" must be a string of at most 5 UTF-8 bytes');

      // Enum subrange rejects base member outside subrange
      ExpectToolError(Client, 'matrix',
        '{"short5":"ok","uni":"a","wide":"a","bigU":1,"bigI":1,' +
        '"subCol":"colRed"}',
        'Argument "subCol" must be a string from the declared enum values');

      // Single overflow rejected
      ExpectToolError(Client, 'matrix',
        '{"short5":"ok","uni":"a","wide":"a","bigU":1,"bigI":1,' +
        '"subCol":"colGreen","weight":1e300}',
        'Argument "weight" must be a finite Single number');
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TRecordSchemaSuite.TestGenericFirstSpecialization;
var
  Schema: TJSONObject;
begin
  Schema := MCPRecordSchema(TypeInfo(TScopedArgs));
  try
    Expect<string>(Schema.FindPath('properties.count.properties.value.type')
      .AsString).ToBe('integer');
    Expect<Boolean>(Schema.FindPath('properties.count.additionalProperties')
      .AsBoolean).ToBe(False);
    Expect<string>(Schema.FindPath('properties.name.properties.value.type')
      .AsString).ToBe('string');
    Expect<Boolean>(Schema.FindPath('properties.name.additionalProperties')
      .AsBoolean).ToBe(False);
  finally
    Schema.Free;
  end;

  // Reusing the earlier specialization inside the directive cannot repair it.
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TReusedByte)).Free; end, 'rtti');
end;

procedure TRecordSchemaSuite.TestPerRecordStrictnessAndRawUnchanged;
var
  Server, RawServer: TMCPServer;
  Tools: TMCPTools;
  Client: TMCPTestClient;
  Resp, Def: TJSONObject;
  HandlerCalls: Integer;
begin
  HandlerCalls := 0;
  Server := TMCPServer.Create('strict', '1.0.0');
  try
    Tools := MCPTools(Server);
    Tools.RegisterText<TEnvelope>('envelope', 'Ordinary payload',
      function(const AArgs: TEnvelope): string
      begin
        Result := Format('%d:%d:%u', [Ord(AArgs.contents.HasValue),
          AArgs.contents.Value, AArgs.mask]);
      end);
    Tools.RegisterText<TStrictRootArgs>('strict_root', 'Strict root',
      function(const AArgs: TStrictRootArgs): string
      begin
        Inc(HandlerCalls);
        Result := Format('%s:%u:%d:%d',
          [AArgs.query, AArgs.mask, AArgs.limit, Ord(AArgs.loose.HasValue)]);
      end);
    Tools.RegisterText<TMixedStrictArgs>('mixed_strict', 'Nested strict',
      function(const AArgs: TMixedStrictArgs): string
      begin
        Inc(HandlerCalls);
        Result := Format('%s:%d:%d:%d',
          [AArgs.query, AArgs.filter.minScore, Ord(AArgs.optFilter.HasValue),
           Length(AArgs.filters)]);
      end);

    Client := TMCPTestClient.Create(Server);
    try
      // Verify advertised additionalProperties:false placement
      Resp := Client.ListTools;
      try
        Def := FindToolDef(Resp, 'envelope');
        Expect<string>(Def.FindPath('inputSchema.properties.mask.default')
          .AsJSON).ToBe('18446744073709551615');
        Def := FindToolDef(Resp, 'strict_root');
        Expect<string>(Def.FindPath('inputSchema.properties.mask.default')
          .AsJSON).ToBe('18446744073709551615');
        Expect<Boolean>(Def.FindPath('inputSchema.additionalProperties')
          .AsBoolean).ToBe(False);
        Expect<Boolean>(Def.FindPath('inputSchema.properties.loose.additionalProperties') = nil)
          .ToBe(True);

        Def := FindToolDef(Resp, 'mixed_strict');
        Expect<Boolean>(Def.FindPath('inputSchema.additionalProperties') = nil)
          .ToBe(True);
        Expect<Boolean>(Def.FindPath('inputSchema.properties.filter.additionalProperties')
          .AsBoolean).ToBe(False);
        Expect<Boolean>(Def.FindPath('inputSchema.properties.optFilter.additionalProperties')
          .AsBoolean).ToBe(False);
        Expect<Boolean>(Def.FindPath('inputSchema.properties.filters.items.additionalProperties')
          .AsBoolean).ToBe(False);
      finally
        Resp.Free;
      end;

      ExpectToolText(Client, 'envelope',
        '{"contents":{"HasValue":false,"Value":42,"extra":0}}',
        '0:42:18446744073709551615');
      ExpectToolError(Client, 'envelope', '{}',
        'Missing required argument "contents"');

      // Strict root: defaults + non-strict child ignores unknown keys
      ExpectToolText(Client, 'strict_root',
        '{"query":"hi","loose":{"source":"web","ignoredKey":123}}',
        'hi:18446744073709551615:10:1');
      ExpectToolText(Client, 'strict_root',
        '{"query":"hi","mask":0}', 'hi:0:10:0');
      Expect<Integer>(HandlerCalls).ToBe(2);

      // Strict root: rejects unknown root key, bad bounds, wrong types, null
      HandlerCalls := 0;
      ExpectToolError(Client, 'strict_root', '{"query":"hi","typo":1}',
        'Unexpected argument "typo"');
      ExpectToolError(Client, 'strict_root', '{"query":"hi","limit":0}',
        'Argument "limit" must be at least 1');
      ExpectToolError(Client, 'strict_root', '{"query":"hi","limit":null}',
        'Argument "limit" must be an integer');
      ExpectToolError(Client, 'strict_root', '{"query":"hi","mask":-1}',
        'Argument "mask" must be at least 0');
      Expect<Integer>(HandlerCalls).ToBe(0);

      // Non-strict root ignores root extra keys; strict nested/optional/array reject
      ExpectToolText(Client, 'mixed_strict',
        '{"query":"q","rootExtra":true,"filter":{},"filters":[{"min-score":5}]}',
        'q:0:0:1');
      ExpectToolText(Client, 'mixed_strict',
        '{"query":"p","filter":{"min-score":5},"optFilter":{},"filters":[]}',
        'p:5:1:0');
      Expect<Integer>(HandlerCalls).ToBe(2);

      HandlerCalls := 0;
      ExpectToolError(Client, 'mixed_strict',
        '{"query":"q","filter":{"bad":1},"filters":[]}',
        'Unexpected argument "filter.bad"');
      ExpectToolError(Client, 'mixed_strict',
        '{"query":"q","filter":{},"optFilter":{"oops":1},"filters":[]}',
        'Unexpected argument "optFilter.oops"');
      ExpectToolError(Client, 'mixed_strict',
        '{"query":"q","filter":{},"filters":[{},{"extra":2}]}',
        'Unexpected argument "filters[1].extra"');
      Expect<Integer>(HandlerCalls).ToBe(0);
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;

  // Existing raw schema behavior MUST remain unchanged: raw additionalProperties:false
  // without .ApplicationValidated still fails server startup.
  RawServer := TMCPServer.Create('raw-check', '1.0.0');
  try
    RawServer.RegisterTool('raw_strict', 'Raw',
      '{"type":"object","properties":{"a":{"type":"string"}},"additionalProperties":false}',
      function(AArgs: TJSONObject; const ACtx: TMCPRequestContext): TMCPToolResult
      begin
        Result := MCPTextResult('ok');
      end);
    ExpectRaises(EMCPServer,
      procedure
      var
        S: TMCPSession;
      begin
        S := RawServer.CreateSession;
        S.Free;
      end, 'additionalProperties');
  finally
    RawServer.Free;
  end;
end;

procedure TRecordSchemaSuite.TestHeaderAnnotationsAndRouting;
var
  Server: TMCPServer;
  Tools: TMCPTools;
  Client: TMCPTestClient;
  Resp, Def: TJSONObject;
  Params: TMCPHeaderParameters;
begin
  Server := TMCPServer.Create('headers', '1.0.0');
  try
    Tools := MCPTools(Server);
    Tools.RegisterText<THeaderArgs>('routed', 'Routed tool',
      function(const AArgs: THeaderArgs): string
      begin
        Result := AArgs.tenant + ':' + IntToStr(AArgs.maxItems);
      end);

    Client := TMCPTestClient.Create(Server);
    try
      Resp := Client.ListTools;
      try
        Def := FindToolDef(Resp, 'routed');
        Expect<string>(Def.FindPath('inputSchema.properties.tenant.x-mcp-header')
          .AsString).ToBe('Tenant');
        Expect<string>(Def.FindPath('inputSchema.properties.maxItems.x-mcp-header')
          .AsString).ToBe('Max-Items');
        Expect<string>(Def.FindPath('inputSchema.properties.filter.properties.color.x-mcp-header')
          .AsString).ToBe('Filter-Color');
        Expect<Boolean>(Def.FindPath('inputSchema.additionalProperties').AsBoolean)
          .ToBe(False);
      finally
        Resp.Free;
      end;

      Params := Server.ToolHeaderParameters('routed');
      Expect<Integer>(Length(Params)).ToBe(4);
      Expect<string>(Params[0].Header).ToBe('Tenant');
      Expect<string>(Params[0].ParamType).ToBe('string');
      Expect<Integer>(Length(Params[0].Path)).ToBe(1);
      Expect<string>(Params[0].Path[0]).ToBe('tenant');

      Expect<string>(Params[1].Header).ToBe('Max-Items');
      Expect<string>(Params[1].ParamType).ToBe('integer');

      Expect<string>(Params[2].Header).ToBe('Filter-Color');
      Expect<string>(Params[2].ParamType).ToBe('string');
      Expect<Integer>(Length(Params[2].Path)).ToBe(2);
      Expect<string>(Params[2].Path[0]).ToBe('filter');
      Expect<string>(Params[2].Path[1]).ToBe('color');

      Expect<string>(Params[3].Header).ToBe('Filter-Flag');
      Expect<string>(Params[3].ParamType).ToBe('boolean');

      ExpectToolText(Client, 'routed', '{"tenant":"acme"}', 'acme:5');
      ExpectToolError(Client, 'routed', '{"tenant":"acme","extra":1}',
        'Unexpected argument "extra"');
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TRecordSchemaSuite.TestDirectBindingWithoutSeeding;
var
  Server: TMCPServer;
  Tools: TMCPTools;
  Calls: Integer;
  Obj: TJSONObject;

  procedure CheckRun(const AName: string; AArgs: TJSONObject;
    const AExpected: string; AIsError: Boolean);
  var
    Run: TMCPToolRun;
  begin
    try
      Run := Server.RunTool(AName, AArgs, Default(TMCPRequestContext));
      try
        Expect<Boolean>(Run.Result.Get('isError', False)).ToBe(AIsError);
        Expect<string>(Run.Result.Arrays['content'].Objects[0].Strings['text'])
          .ToBe(AExpected);
        Expect<Boolean>(AArgs.Find('limit') = nil).ToBe(True);
      finally
        Run.Result.Free;
      end;
    finally
      AArgs.Free;
    end;
  end;

begin
  Calls := 0;
  Server := TMCPServer.Create('bind', '1');
  try
    Tools := MCPTools(Server);
    // Let the record binder handle defaults and invalid inputs directly.
    Tools.RegisterText<TManagedArgs>('bind', 'Bind arguments',
      function(const AArgs: TManagedArgs): string
      begin
        Inc(Calls);
        Result := AArgs.title + ':' + IntToStr(Length(AArgs.tags)) +
          ':' + IntToStr(AArgs.limit);
      end).ApplicationValidated;
    Tools.RegisterText<TStrictRootArgs>('strict', 'Strict parent',
      function(const AArgs: TStrictRootArgs): string
      begin
        Inc(Calls);
        Result := AArgs.query;
      end);
    CheckRun('bind', ParseObj('{"title":"hello","tags":["a","b"]}'),
      'hello:2:5', False);
    CheckRun('bind', ParseObj('{"title":"kept","tags":["ok",123]}'),
      'Argument "tags[1]" must be a string', True);
    CheckRun('bind', ParseObj('{"title":"again","tags":[]}'),
      'again:0:5', False);
    // Programmatic NaN hidden under an unknown key in a loose child.
    Obj := ParseObj('{"query":"ok","loose":{}}');
    Obj.Objects['loose'].Add('extraNan', TJSONFloatNumber.Create(NaN));
    CheckRun('strict', Obj, 'Argument contains a NaN or infinite number', True);
    Expect<Integer>(Calls).ToBe(2);
  finally
    Server.Free;
  end;
end;

procedure TRecordSchemaSuite.TestRegistrationGuardsAndNegatives;
begin
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TNameOnRecord)).Free; end, 'field');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TDuplicateStrict)).Free; end, 'duplicate');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TOverlapping)).Free; end, 'overlap');
  // Missing RTTI / outside generic wrapper / private-only
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TNoRttiArgs)).Free; end, 'rtti');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TWithOutsideOptArgs)).Free; end, 'rtti');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TOnlyPrivateArgs)).Free; end, 'publicly');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(Integer), True).Free; end, 'record');

  // Unsupported field types
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadSetArgs)).Free; end, 'unsupported');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadPtrArgs)).Free; end, 'unsupported');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadObjArgs)).Free; end, 'unsupported');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadStaticArrArgs)).Free; end, 'unsupported');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadByteBoolArgs)).Free; end, 'boolean');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TSparseArgs)).Free; end, 'contiguous');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TSparseArgs), False).Free; end, 'contiguous');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadCurrencyArgs)).Free; end, 'float');

  // Attribute misuse
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TDupNameArgs)).Free; end, 'ambiguous');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TEmptyNameArgs)).Free; end, 'empty');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TDupDescArgs)).Free; end, 'duplicate');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TStrictOnFieldArgs)).Free; end, 'record type');

  // Default validation
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadDefTypeArgs)).Free; end, 'integer');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadDefLowArgs)).Free; end, 'bounds');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadDefHighArgs)).Free; end, 'bounds');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadDefNegUArgs)).Free; end, 'bounds');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadDefEnumArgs)).Free; end, 'enum');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadDefArrArgs)).Free; end, 'primitive');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadDefSingleArgs)).Free; end, 'single');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TDupDefArgs)).Free; end, 'duplicate');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TWrapAndDefArgs)).Free; end, 'combine');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TSearchArgs), False).Free; end, 'output');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadUDefTypeArgs)).Free; end, 'unsigned');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadUDefStrArgs)).Free; end, 'invalid');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadUDefSignArgs)).Free; end, 'invalid');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadUDefRangeArgs)).Free; end, 'bounds');

  // Header validation
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadHeaderTokenArgs)).Free; end, 'token');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadHeaderEmptyArgs)).Free; end, 'empty');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadHeaderFloatArgs)).Free; end, 'string, integer or boolean');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadHeaderDupFieldArgs)).Free; end, 'duplicate');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadHeaderCaseDupArgs)).Free; end, 'case-insensitively');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TBadHeaderInArrArgs)).Free; end, 'properties');
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(THeaderArgs), False).Free; end, 'properties');

  // Nesting limit (> 16)
  ExpectRaises(EMCPSchema, procedure begin MCPRecordSchema(TypeInfo(TNest18)).Free; end, 'nest');
end;

constructor TCapturedValue.Create(AState: PCaptureState);
begin
  inherited Create;
  FState := AState;
end;

destructor TCapturedValue.Destroy;
begin
  InterlockedIncrement(FState^.Releases);
  inherited Destroy;
end;

function TCapturedValue.Read(const AArgs: TManagedArgs): string;
begin
  Result := AArgs.title + '/' + AArgs.tags[0] + '/' + IntToStr(AArgs.limit);
end;

// The local interface has no owner outside the captured environment once
// registration returns. A rejected registration must release it immediately.
procedure RegisterCaptured(AServer: TMCPServer; AState: PCaptureState);
var
  Tools: TMCPTools;
  Capture: ICapturedValue;
begin
  Capture := TCapturedValue.Create(AState);
  Tools := MCPTools(AServer);
  Tools.Register<TManagedArgs, TStringListArr>('capture', 'Reads captured data',
    function(const AArgs: TManagedArgs;
      const ACtx: TMCPRequestContext): TStringListArr
    var
      Started: QWord;
    begin
      if AState^.Entered <> nil then
      begin
        Started := GetTickCount64;
        InterlockedExchange(AState^.Running, 1);
        RTLEventSetEvent(AState^.Entered);
        while not ACtx.IsCancelled do
        begin
          if GetTickCount64 - Started > 10000 then
            raise Exception.Create('Timed out waiting for cancellation');
          Sleep(1);
        end;
        AState^.AfterCancel := Capture.Read(AArgs);
      end;
      Result := TStringListArr.Create(Capture.Read(AArgs));
    end);
end;

procedure TRecordSchemaSuite.TestCallbackOwnership;
var
  Server: TMCPServer;
  Client: TMCPTestClient;
  Live, Rejected: TCaptureState;
  Response: TJSONObject;
begin
  Live := Default(TCaptureState);
  Rejected := Default(TCaptureState);
  Server := TMCPServer.Create('capture', '1');
  try
    RegisterCaptured(Server, @Live);
    ExpectRaises(EMCPServer,
      procedure
      begin
        RegisterCaptured(Server, @Rejected);
      end, 'already');
    Expect<Integer>(Rejected.Releases).ToBe(1);
    Expect<Integer>(Live.Releases).ToBe(0);
    Client := TMCPTestClient.Create(Server);
    try
      Response := Client.CallTool('capture', '{"title":"a","tags":["b"]}');
      try
        Expect<string>(Response.FindPath('result.structuredContent[0]').AsString)
          .ToBe('a/b/5');
      finally
        Response.Free;
      end;
    finally
      Client.Free;
    end;
    Expect<Integer>(Live.Releases).ToBe(0);
  finally
    Server.Free;
  end;
  Expect<Integer>(Live.Releases).ToBe(1);
  Expect<Integer>(Rejected.Releases).ToBe(1);
end;

procedure TRecordSchemaSuite.TestTaskDrainsBeforeCallbackRelease;
var
  Server: TMCPServer;
  Client: TMCPTestClient;
  State: TCaptureState;
  Response: TJSONObject;
begin
  State := Default(TCaptureState);
  State.Entered := RTLEventCreate;
  try
    Server := TMCPServer.Create('drain', '1');
    try
      RegisterCaptured(Server, @State);
      EnableTasks(Server).SetToolSupport('capture', tsRequired);
      Client := TMCPTestClient.Create(Server);
      try
        Client.SetClientCapabilities('{"extensions":{"io.modelcontextprotocol/tasks":{}}}');
        Response := Client.CallTool('capture', '{"title":"in","tags":["flight"]}');
        try
          Expect<Boolean>(Response.FindPath('result.taskId') <> nil).ToBe(True);
        finally
          Response.Free;
        end;
        RTLEventWaitFor(State.Entered, 5000);
        Expect<Integer>(InterlockedCompareExchange(State.Running, 0, 0)).ToBe(1);
        Expect<Integer>(InterlockedCompareExchange(State.Releases, 0, 0)).ToBe(0);
      finally
        Client.Free;
      end;
    finally
      // The worker reads its arguments and captured interface after the
      // server requests cancellation and before the adapter is freed.
      Server.Free;
    end;
    Expect<string>(State.AfterCancel).ToBe('in/flight/5');
    Expect<Integer>(State.Releases).ToBe(1);
  finally
    RTLEventDestroy(State.Entered);
  end;
end;

procedure TRecordSchemaSuite.TestFailedRegistrationLifetimeAndExceptions;
var
  Server: TMCPServer;
  Tools, UninitTools: TMCPTools;
  Client: TMCPTestClient;
  Resp: TJSONObject;
begin
  // Nil server and uninitialized TMCPTools
  ExpectRaises(EMCPServer, procedure begin MCPTools(nil); end, 'non-nil');
  UninitTools := Default(TMCPTools);
  ExpectRaises(EMCPServer,
    procedure
    begin
      UninitTools.RegisterText<TGreetArgs>('x', 'd', StandaloneGreet);
    end, 'non-nil');

  Server := TMCPServer.Create('life', '1.0.0');
  try
    Tools := MCPTools(Server);
    // Nil handlers rejected cleanly without leaking
    ExpectRaises(EMCPServer,
      procedure
      var
        NilText: TMCPTypedTextHandler<TGreetArgs>;
      begin
        NilText := nil;
        Tools.RegisterText<TGreetArgs>('nil_t', 'd', NilText);
      end, 'non-nil');
    ExpectRaises(EMCPServer,
      procedure
      var
        NilTyped: TMCPTypedHandler<TSearchArgs, TPageResult>;
      begin
        NilTyped := nil;
        Tools.Register<TSearchArgs, TPageResult>('nil_r', 'd', NilTyped);
      end, 'non-nil');
    // Invalid schema and empty/duplicate tool names rejected cleanly
    ExpectRaises(EMCPSchema,
      procedure
      begin
        Tools.RegisterText<TNoRttiArgs>('bad_rtti', 'd',
          function(const AArgs: TNoRttiArgs): string begin Result := ''; end);
      end, 'rtti');
    ExpectRaises(EMCPServer,
      procedure
      begin
        Tools.RegisterText<TGreetArgs>('', 'd', StandaloneGreet);
      end, 'name');

    Tools.RegisterText<TManagedArgs>('thrower', 'Throws on demand',
      function(const AArgs: TManagedArgs): string
      begin
        if AArgs.title = 'proto' then
          raise MCPMissingCapabilityError('sampling');
        if AArgs.title = 'err' then
          raise Exception.Create('boom-' + IntToStr(Length(AArgs.tags)));
        Result := Format('%s:%d:%d',
          [AArgs.title, Length(AArgs.tags), AArgs.limit]);
      end);

    ExpectRaises(EMCPServer,
      procedure
      begin
        Tools.RegisterText<TGreetArgs>('thrower', 'dup', StandaloneGreet);
      end, 'already');

    Client := TMCPTestClient.Create(Server);
    try
      // Late registration after freeze fails cleanly without leak
      ExpectRaises(EMCPServer,
        procedure
        begin
          Tools.RegisterText<TGreetArgs>('late', 'd', StandaloneGreet);
        end, '');

      // Managed args unwound cleanly on exception & fresh per call
      Resp := Client.CallTool('thrower', '{"title":"err","tags":["x","y"]}');
      try
        Expect<Boolean>(Resp.FindPath('result.isError').AsBoolean).ToBe(True);
        Expect<Boolean>(Pos('boom-2',
          Resp.FindPath('result.content[0].text').AsString) > 0).ToBe(True);
      finally
        Resp.Free;
      end;

      // EMCPProtocolError propagates as JSON-RPC error
      Resp := Client.CallTool('thrower', '{"title":"proto","tags":[]}');
      try
        Expect<Integer>(Resp.FindPath('error.code').AsInteger).ToBe(-32021);
      finally
        Resp.Free;
      end;

      // Subsequent call gets fresh Default(TManagedArgs) with default limit
      ExpectToolText(Client, 'thrower', '{"title":"ok","tags":[]}', 'ok:0:5');
    finally
      Client.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TRecordSchemaSuite.SetupTests;
begin
  Test('callable forms (function, method, anonymous), context, options, and private hiding',
    TestCallableFormsAndToolOptions);
  Test('summary callback invoked once on success and skipped on errors',
    TestSummarizeLifecycleAndErrors);
  Test('one-byte and two-byte enums preserve negative ordinals', TestEnumOrdinals);
  Test('scalar, array, record, and generic output schemas and serialization',
    TestScalarArrayAndGenericOutputs);
  Test('RegisterResult (untyped and typed) and server output validation',
    TestRegisterResultAndOutputValidation);
  Test('TMCPOptional distinguishes omission vs zero/false/empty and rejects null',
    TestOptionalOmissionZeroAndNull);
  Test('scalar types, full 64-bit unsigned defaults, MCPName aliases, and non-ASCII UTF-8',
    TestScalarMatrixUnsignedDefaultsAndUtf8);
  Test('generic inputs retain strictness and need RTTI at first specialization',
    TestGenericFirstSpecialization);
  Test('generic MCPStrict at the root and in nested, optional, and array fields; raw schema unchanged',
    TestPerRecordStrictnessAndRawUnchanged);
  Test('MCPHeader annotations emit x-mcp-header and populate ToolHeaderParameters',
    TestHeaderAnnotationsAndRouting);
  Test('binding without seeding, partial failures and non-finite numbers',
    TestDirectBindingWithoutSeeding);
  Test('registration guards reject missing RTTI, bad types, defaults, and headers',
    TestRegistrationGuardsAndNegatives);
  Test('callbacks retain their captures until rejection or server destruction',
    TestCallbackOwnership);
  Test('shutdown lets a cancelled task use its capture and managed arguments',
    TestTaskDrainsBeforeCallbackRelease);
  Test('failed registrations, teardown, fresh managed records, and exception unwinding',
    TestFailedRegistrationLifetimeAndExceptions);
end;

{$ELSE}

type
  TLimit = 1..200;
  TSearchInput = class(TMCPArgs)
  private
    FQuery: string;
    FLimit: TLimit;
  published
    property query: string read FQuery write FQuery;
    property limit: TLimit read FLimit write FLimit default 20;
  end;

  TRecordSchemaCompatSuite = class(TTestSuite)
  private
    procedure TestClassFallback;
  public
    procedure SetupTests; override;
  end;

procedure TRecordSchemaCompatSuite.TestClassFallback;
var
  Schema: TJSONObject;
begin
  Schema := SchemaFrom(TSearchInput).Build;
  try
    Expect<string>(Schema.FindPath('properties.query.type').AsString).ToBe('string');
    Expect<Integer>(Schema.FindPath('properties.limit.default').AsInteger).ToBe(20);
    Expect<Integer>(Schema.FindPath('properties.limit.minimum').AsInteger).ToBe(1);
    Expect<Integer>(Schema.FindPath('properties.limit.maximum').AsInteger).ToBe(200);
  finally
    Schema.Free;
  end;
end;

procedure TRecordSchemaCompatSuite.SetupTests;
begin
  Test('search with a typed class on FPC 3.2.x', TestClassFallback);
end;

{$ENDIF}

begin
  {$IF FPC_FULLVERSION >= 30301}
  TestRunnerProgram.AddSuite(TRecordSchemaSuite.Create('MCP.RecordSchema'));
  {$ELSE}
  TestRunnerProgram.AddSuite(
    TRecordSchemaCompatSuite.Create('MCP.RecordSchema'));
  {$ENDIF}
  TestRunnerProgram.Run;
end.
