program MCP.Forms.Test;

{$I MCP.inc}

uses
  Math,
  SysUtils,

  fpjson,
  jsonparser,
  MCP.JSONRPC,
  MCP.Protocol,
  MCP.Schema,
  MCP.Server,
  TestingPascalLibrary;

type
  // The input gate checks the member of a capability each request
  // needs (#108): an elicitation mode, and sampling.tools for a
  // tool-enabled sampling request. Verified 2026-11-27 against
  // https://modelcontextprotocol.io/specification/2026-07-28/client/elicitation#capabilities
  // ("Servers MUST NOT send elicitation requests with modes that are not
  // supported by the client"; an empty object means form only) and
  // https://modelcontextprotocol.io/specification/2026-07-28/client/sampling#tools-in-sampling
  // ("Servers MUST NOT send tool-enabled sampling requests to Clients
  // that have not declared support for tool use via the sampling.tools
  // capability").
  TInputMembers = class(TTestSuite)
  private
    FServer: TMCPServer;
    FSession: TMCPSession;
  protected
    procedure AfterEach; override;
    procedure BeforeEach; override;
    function Ask(const AKind, ACapabilities: string): string;
    procedure ExpectSent(const AKind, ACapabilities, AMethod, APath,
      AValue: string);
    procedure ExpectRefused(const AKind, ACapabilities, AName,
      AData: string);
  public
    procedure SetupTests; override;
    procedure TestFormFields;
    procedure TestFormSchemaShapes;
    procedure TestNullMember;
    procedure TestNonFiniteMetadata;
    procedure TestFirstProblem;
    procedure TestElicitationModes;
    procedure TestElicitationUndeclared;
    procedure TestToolEnabledSampling;
    procedure TestUnknownModes;
    procedure TestUtf8MemberRefusal;
  end;

{ ───────── input request members (#108) ───────── }

const
  // "fråga", raw UTF-8 bytes.
  ASK_UTF8 = 'fr' + #$C3#$A5 + 'ga';
  ELICIT = 'elicitation/create';
  SAMPLE = 'sampling/createMessage';

// One input request per call, picked by the "kind" argument.
function InputRequest(const AKind: string): TJSONObject;
begin
  if AKind = 'url' then
    Exit(MCPElicitURLRequest('Sign in', 'https://example.com/sign-in'));
  if AKind = 'bare' then
    // A form request may omit its mode; the schema is a valid form one
    // (the TypeScript client requires properties).
    Exit(TJSONObject(GetJSON('{"method":"elicitation/create",' +
      '"params":{"message":"Name?","requestedSchema":{"type":"object",' +
      '"properties":{}}}}')));
  if AKind = 'tools' then
    Exit(MCPSamplingRequest(TJSONObject(GetJSON('{"messages":[],' +
      '"maxTokens":10,"tools":[{"name":"t","inputSchema":{"type":"object"}}]}'))));
  if AKind = 'choice' then
    Exit(MCPSamplingRequest(TJSONObject(GetJSON('{"messages":[],' +
      '"maxTokens":10,"toolChoice":{"mode":"none"}}'))));
  if AKind = 'plain' then
    Exit(MCPSamplingTextRequest('Hi', 10));
  if AKind = 'niltools' then
    begin
      // A caller-built request whose tools member is stored as nil, which
      // goes out as null and still asks for tools.
      Result := TJSONObject(GetJSON('{"messages":[],"maxTokens":10}'));
      Result.Add('tools', TJSONData(nil));
      Exit(MCPSamplingRequest(Result));
    end;
  if AKind = 'multi' then
    Exit(MCPElicitFormRequest('Choose', ObjectSchema.AddMultiSelect(
      'tags', ['blue', ASK_UTF8])));
  if AKind = 'nested' then
    Exit(MCPElicitFormRequest('Where?', ObjectSchema.AddObject(
      'address', ObjectSchema.AddString('city'))));
  if AKind = 'unrestricted' then
    Exit(MCPElicitFormRequest('Choose', TJSONObject(MCPParseJSON(
      '{"type":"object","properties":{"tags":{"type":"array",' +
      '"items":{"type":"string"}}}}'))));
  if AKind = 'built' then
    Exit(TJSONObject(MCPParseJSON('{"method":"elicitation/create",' +
      '"params":{"message":"Where?","requestedSchema":{"type":"object",' +
      '"properties":{"address":{"type":"object"}}}}}')));
  if AKind = 'titled' then
    Exit(MCPElicitFormRequest('Choose', TJSONObject(MCPParseJSON(
      '{"type":"object","properties":{"tags":{"type":"array",' +
      '"items":{"anyOf":[{"const":"blue","title":"Blue"}]}},' +
      '"size":{"type":"string","oneOf":[{"const":"s","title":"Small"}]}}}'))));
  if AKind = 'weirdmode' then
    Exit(TJSONObject(GetJSON('{"method":"elicitation/create",' +
      '"params":{"mode":"weird","message":"Name?"}}')));
  if AKind = 'nullmode' then
    Exit(TJSONObject(GetJSON('{"method":"elicitation/create",' +
      '"params":{"mode":null,"message":"Name?",' +
      '"requestedSchema":{"type":"object","properties":{}}}}')));
  Result := MCPElicitFormRequest('Name?', ObjectSchema.AddString('name'));
end;

function AskHandler(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
begin
  if AArguments.Get('kind', '') = 'mixed' then
    Exit(MCPInputRequired(TJSONObject.Create(['first', MCPRootsRequest,
      'second', InputRequest('built')])));
  Result := MCPInputRequired(TJSONObject.Create(['q',
    InputRequest(AArguments.Get('kind', ''))]));
end;

procedure TInputMembers.BeforeEach;
begin
  FServer := TMCPServer.Create('forms', '1');
  FServer.RegisterTool('ask', 'Asks one kind of input',
    '{"type":"object","properties":{"kind":{"type":"string"}}}', AskHandler);
  FServer.RegisterTool(ASK_UTF8, 'Asks, under a non-ASCII name',
    '{"type":"object","properties":{"kind":{"type":"string"}}}', AskHandler);
  FSession := FServer.CreateSession;
end;

procedure TInputMembers.AfterEach;
begin
  FreeAndNil(FSession);
  FreeAndNil(FServer);
end;

function TInputMembers.Ask(const AKind, ACapabilities: string): string;
begin
  FServer.HandleMessage(FSession, '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{' +
    '"name":"ask","arguments":{"kind":"' + AKind + '"},"_meta":{' +
    '"io.modelcontextprotocol/protocolVersion":"2026-07-28",' +
    '"io.modelcontextprotocol/clientCapabilities":' + ACapabilities + '}}}',
    Result);
end;

// Sent as the handler built it: the interim result carries the entry,
// with AMethod and AValue at APath under its params.
procedure TInputMembers.ExpectSent(const AKind, ACapabilities, AMethod, APath,
  AValue: string);
var
  Response: TJSONObject;
begin
  Response := TJSONObject(GetJSON(Ask(AKind, ACapabilities)));
  try
    Expect<string>(TJSONData(Response.FindPath('result.resultType')).AsString)
      .ToBe('input_required');
    Expect<string>(TJSONData(Response.FindPath('result.inputRequests.q.method'))
      .AsString).ToBe(AMethod);
    Expect<string>(TJSONData(Response.FindPath(
      'result.inputRequests.q.params.' + APath)).AsString).ToBe(AValue);
  finally
    Response.Free;
  end;
end;

// The exact -32021 error member: AName in the message, AData as the
// requiredCapabilities object.
procedure TInputMembers.ExpectRefused(const AKind, ACapabilities, AName,
  AData: string);
begin
  Expect<string>(Ask(AKind, ACapabilities)).ToBe(
    '{ "jsonrpc" : "2.0", "id" : 1, "error" : { "code" : -32021, ' +
    '"message" : "Tool \"ask\" requires the client capability \"' + AName +
    '\"", "data" : { "requiredCapabilities" : ' + AData + ' } } }');
end;

// Requested schema, verified 2026-12-16 against
// https://modelcontextprotocol.io/specification/2026-07-28/client/elicitation#requested-schema
// Form fields come from PrimitiveSchemaDefinition, not the generic
// object schema accepted for ordinary tool parameters.
procedure TInputMembers.TestFormFields;
const
  CAPS = '{"elicitation":{}}';
  INVALID: array[0..2] of string = ('nested', 'unrestricted', 'built');
var
  Kind, Line: string;
begin
  for Kind in INVALID do
  begin
    Line := Ask(Kind, CAPS);
    Expect<Boolean>(Pos('"code" : -32603', Line) > 0).ToBe(True);
    Expect<Integer>(Pos('"inputRequests"', Line)).ToBe(0);
  end;
  Line := Ask('multi', CAPS);
  Expect<Boolean>(Pos('"enum" : ["blue", "' + ASK_UTF8 + '"]', Line) > 0)
    .ToBe(True);
  ExpectSent('multi', CAPS, ELICIT,
    'requestedSchema.properties.tags.items.type', 'string');
  ExpectSent('titled', CAPS, ELICIT,
    'requestedSchema.properties.tags.items.anyOf[0].const', 'blue');
end;

procedure ExpectInvalid(ASchema: TJSONObject);
var
  Code: Integer;
begin
  Code := 0;
  try
    MCPElicitFormRequest('Question', ASchema).Free;
  except
    on E: EMCPProtocolError do
      Code := E.Code;
  end;
  Expect<Integer>(Code).ToBe(-32603);
end;

procedure TInputMembers.TestFormSchemaShapes;
const
  INVALID: array[0..11] of string = (
    '{}',
    '{"type":"object","properties":{"v":{"type":"integer","default":1.5}}}',
    '{"type":"object","properties":{"v":{"type":"array","items":' +
      '{"type":"string","enum":["x"]},"default":[false]}}}',
    '{"type":"object","properties":[]}',
    '{"type":"object","properties":{"v":null}}',
    '{"type":"object","properties":{"v":{"type":"string","format":"other"}}}',
    '{"type":"object","properties":{"v":{"type":"string","enum":[3]}}}',
    '{"type":"object","properties":{"v":{"type":"array","items":' +
      '{"anyOf":[{"const":"x"}]}}}}',
    '{"type":"object","properties":{"v":{"type":"boolean","default":1}}}',
    '{"type":"object","properties":{"v":{"type":"number","minimum":"1"}}}',
    '{"type":"object","properties":{"v":{"type":"string","maxLength":1.5}}}',
    '{"type":"object","properties":{},"required":[false]}');
var
  Schema: string;
begin
  for Schema in INVALID do
    ExpectInvalid(TJSONObject(MCPParseJSON(Schema)));
  MCPElicitFormRequest('Question', TJSONObject(MCPParseJSON(
    '{"type":"object","properties":{' +
    '"n":{"type":"integer","minimum":1,"maximum":200,"default":1},' +
    '"note":{"type":"string","minLength":1,"format":"email"},' +
    '"enable":{"type":"boolean","default":false},' +
    '"choice":{"type":"string","enum":["v"],"enumNames":["Value"]},' +
    '"values":{"type":"array","minItems":0,"items":{"type":"string",' +
    '"enum":["v"]},"default":["v"]}},"required":["n"]}'))).Free;
end;

procedure TInputMembers.TestNullMember;
var
  Schema, Field: TJSONObject;
begin
  Schema := TJSONObject.Create(['type', 'object', 'properties',
    TJSONObject.Create]);
  Schema.Add('required', TJSONData(nil));
  ExpectInvalid(Schema);
  Field := TJSONObject.Create(['type', 'string']);
  Field.Add('default', TJSONData(nil));
  ExpectInvalid(TJSONObject.Create(['type', 'object',
    'properties', TJSONObject.Create(['name', Field])]));
end;

procedure TInputMembers.TestNonFiniteMetadata;
var
  Examples: TJSONArray;
begin
  Examples := TJSONArray.Create;
  Examples.Add(TJSONFloatNumber.Create(Infinity));
  ExpectInvalid(TJSONObject.Create(['type', 'object', 'properties',
    TJSONObject.Create, 'examples', Examples]));
end;

procedure TInputMembers.TestFirstProblem;
begin
  ExpectRefused('mixed', '{}', 'roots', '{ "roots" : {} }');
  Expect<Boolean>(Pos('"code" : -32603', Ask('mixed',
    '{"roots":{},"elicitation":{}}')) > 0).ToBe(True);
end;

procedure TInputMembers.TestElicitationModes;
const
  FORM_ONLY = '{"elicitation":{"form":{}}}';
  URL_ONLY = '{"elicitation":{"url":{}}}';
  EMPTY = '{"elicitation":{}}';
  BOTH = '{"elicitation":{"form":{},"url":{}}}';
  NEEDS_URL = '{ "elicitation" : { "url" : {} } }';
  NEEDS_FORM = '{ "elicitation" : { "form" : {} } }';
begin
  ExpectSent('form', FORM_ONLY, ELICIT, 'mode', 'form');
  ExpectSent('bare', FORM_ONLY, ELICIT, 'message', 'Name?');
  ExpectRefused('url', FORM_ONLY, 'elicitation.url', NEEDS_URL);
  ExpectSent('url', URL_ONLY, ELICIT, 'url', 'https://example.com/sign-in');
  ExpectRefused('form', URL_ONLY, 'elicitation.form', NEEDS_FORM);
  ExpectRefused('bare', URL_ONLY, 'elicitation.form', NEEDS_FORM);
  // The empty object declares form only.
  ExpectSent('form', EMPTY, ELICIT, 'mode', 'form');
  ExpectSent('bare', EMPTY, ELICIT, 'message', 'Name?');
  ExpectRefused('url', EMPTY, 'elicitation.url', NEEDS_URL);
  ExpectSent('form', BOTH, ELICIT, 'mode', 'form');
  ExpectSent('url', BOTH, ELICIT, 'mode', 'url');
end;

// The member refusal keeps a non-ASCII subject name byte-exact.
procedure TInputMembers.TestUtf8MemberRefusal;
var
  Line: string;
begin
  FServer.HandleMessage(FSession, '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{' +
    '"name":"' + ASK_UTF8 + '","arguments":{"kind":"url"},"_meta":{' +
    '"io.modelcontextprotocol/protocolVersion":"2026-07-28",' +
    '"io.modelcontextprotocol/clientCapabilities":' +
    '{"elicitation":{"form":{}}}}}}', Line);
  Expect<string>(Line).ToBe('{ "jsonrpc" : "2.0", "id" : 1, "error" : ' +
    '{ "code" : -32021, "message" : "Tool \"' + ASK_UTF8 + '\" requires ' +
    'the client capability \"elicitation.url\"", "data" : ' +
    '{ "requiredCapabilities" : { "elicitation" : { "url" : {} } } } } }');
end;

// Without elicitation at all, a form request needs just the capability
// (its empty object would do), a URL request its url member.
procedure TInputMembers.TestElicitationUndeclared;
begin
  ExpectRefused('form', '{}', 'elicitation', '{ "elicitation" : {} }');
  ExpectRefused('bare', '{}', 'elicitation', '{ "elicitation" : {} }');
  ExpectRefused('url', '{}', 'elicitation.url',
    '{ "elicitation" : { "url" : {} } }');
end;

procedure TInputMembers.TestToolEnabledSampling;
const
  NEEDS_TOOLS = '{ "sampling" : { "tools" : {} } }';
begin
  ExpectRefused('tools', '{"sampling":{}}', 'sampling.tools', NEEDS_TOOLS);
  ExpectRefused('choice', '{"sampling":{"context":{}}}', 'sampling.tools',
    NEEDS_TOOLS);
  ExpectRefused('tools', '{}', 'sampling.tools', NEEDS_TOOLS);
  ExpectSent('tools', '{"sampling":{"tools":{}}}', SAMPLE, 'tools[0].name', 't');
  ExpectSent('choice', '{"sampling":{"tools":{}}}', SAMPLE, 'toolChoice.mode',
    'none');
  ExpectSent('plain', '{"sampling":{}}', SAMPLE, 'maxTokens', '10');
  ExpectRefused('niltools', '{"sampling":{}}', 'sampling.tools', NEEDS_TOOLS);
end;

// A mode other than form or url is the handler's mistake, not a
// capability the client could declare: -32603, nothing sent.
procedure TInputMembers.TestUnknownModes;
const
  BOTH = '{"elicitation":{"form":{},"url":{}}}';
var
  Line: string;
begin
  Line := Ask('weirdmode', BOTH);
  Expect<Boolean>(Pos('"code" : -32603', Line) > 0).ToBe(True);
  Expect<Boolean>(Pos('unsupported input request kind ' +
    '\"elicitation/create with an unknown mode\"', Line) > 0).ToBe(True);
  Line := Ask('nullmode', BOTH);
  Expect<Boolean>(Pos('"code" : -32603', Line) > 0).ToBe(True);
  Expect<Boolean>(Pos('input_required', Line) = 0).ToBe(True);
end;

procedure TInputMembers.SetupTests;
begin
  Test('the form builder rejects malformed fields', TestFormSchemaShapes);
  Test('present nil members are null', TestNullMember);
  Test('metadata must be writable JSON', TestNonFiniteMetadata);
  Test('the first input problem wins', TestFirstProblem);
  Test('form fields are flat with enum choices for arrays', TestFormFields);
  Test('elicitation modes against form-only, URL-only, empty and both',
    TestElicitationModes);
  Test('no elicitation: form needs the capability, URL its member',
    TestElicitationUndeclared);
  Test('tool-enabled sampling needs sampling.tools',
    TestToolEnabledSampling);
  Test('an elicitation mode other than form or url → -32603',
    TestUnknownModes);
  Test('a member refusal keeps a non-ASCII tool name byte-exact',
    TestUtf8MemberRefusal);
end;

begin
  TestRunnerProgram.AddSuite(
    TInputMembers.Create('Server: input request members'));
  TestRunnerProgram.Run;
end.
