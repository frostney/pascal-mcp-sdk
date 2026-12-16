unit MCP.Forms;

// Elicitation has a flat field vocabulary of its own. The object and
// array shapes accepted for ordinary tools do not carry over to forms.
// ElicitRequestFormParams and PrimitiveSchemaDefinition, verified
// 2026-12-16 against modelcontextprotocol/modelcontextprotocol at
// 583690ba12fa3fd1c30a316495151226ac37f090, schema/2026-07-28/schema.json.
// https://modelcontextprotocol.io/specification/2026-07-28/client/elicitation#requested-schema

{$I MCP.inc}

interface

uses
  fpjson;

// Borrowed. A bad form is a provider error, before any input is sent.
procedure MCPCheckFormSchema(ASchema: TJSONData);
procedure MCPCheckFormRequest(AParams: TJSONData);

implementation

uses
  MCP.Errors,
  MCP.JSONMembers,
  MCP.JSONRPC,
  MCP.Numbers,
  MCP.Schema;

function HasType(AValue: TJSONData; AType: TJSONType): Boolean;
begin
  Result := (AValue <> nil) and (AValue.JSONType = AType);
end;

function Optional(AObject: TJSONObject; const AName: string;
  AType: TJSONType): Boolean;
begin
  Result := (MCPMemberIndex(AObject, AName) < 0) or
    HasType(AObject.Find(AName), AType);
end;

function Strings(AValue: TJSONData): Boolean;
var
  I: Integer;
begin
  if not HasType(AValue, jtArray) then
    Exit(False);
  for I := 0 to AValue.Count - 1 do
    if not HasType(AValue.Items[I], jtString) then
      Exit(False);
  Result := True;
end;

function Choices(AValue: TJSONData): Boolean;
var
  I: Integer;
  Choice: TJSONObject;
begin
  if not HasType(AValue, jtArray) then
    Exit(False);
  for I := 0 to AValue.Count - 1 do
  begin
    if not HasType(AValue.Items[I], jtObject) then
      Exit(False);
    Choice := TJSONObject(AValue.Items[I]);
    if not HasType(Choice.Find('const'), jtString) or
      not HasType(Choice.Find('title'), jtString) then
      Exit(False);
  end;
  Result := True;
end;

function OptionalNumber(AField: TJSONObject; const AName: string;
  AInteger: Boolean): Boolean;
var
  Value: TJSONData;
begin
  if MCPMemberIndex(AField, AName) < 0 then
    Exit(True);
  Value := AField.Find(AName);
  Result := HasType(Value, jtNumber) and
    (not AInteger or IsIntegralNumber(Value));
end;

function StringField(AField: TJSONObject): Boolean;
var
  Format: TJSONData;
begin
  Result := False;
  if not Optional(AField, 'default', jtString) then
    Exit;
  if MCPMemberIndex(AField, 'oneOf') >= 0 then
    Exit(Choices(AField.Find('oneOf')));
  if MCPMemberIndex(AField, 'enum') >= 0 then
    Exit(Strings(AField.Find('enum')) and
      ((MCPMemberIndex(AField, 'enumNames') < 0) or
      Strings(AField.Find('enumNames'))));
  if not OptionalNumber(AField, 'minLength', True) or
    not OptionalNumber(AField, 'maxLength', True) then
    Exit;
  if MCPMemberIndex(AField, 'format') < 0 then
    Exit(True);
  Format := AField.Find('format');
  Result := HasType(Format, jtString) and ((Format.AsString = 'email') or
    (Format.AsString = 'uri') or (Format.AsString = 'date') or
    (Format.AsString = 'date-time'));
end;

function MultiSelect(AField: TJSONObject): Boolean;
var
  Items: TJSONObject;
begin
  if not HasType(AField.Find('items'), jtObject) or
    not OptionalNumber(AField, 'minItems', True) or
    not OptionalNumber(AField, 'maxItems', True) or
    ((MCPMemberIndex(AField, 'default') >= 0) and
    not Strings(AField.Find('default'))) then
    Exit(False);
  Items := TJSONObject(AField.Find('items'));
  Result := Choices(Items.Find('anyOf')) or
    ((Items.Get('type', '') = 'string') and Strings(Items.Find('enum')));
end;

function ValidField(AValue: TJSONData): Boolean;
var
  Field: TJSONObject;
  Kind: string;
begin
  if not HasType(AValue, jtObject) then
    Exit(False);
  Field := TJSONObject(AValue);
  if not Optional(Field, 'title', jtString) or
    not Optional(Field, 'description', jtString) then
    Exit(False);
  Kind := Field.Get('type', '');
  if Kind = 'string' then
    Exit(StringField(Field));
  if Kind = 'boolean' then
    Exit(Optional(Field, 'default', jtBoolean));
  if (Kind = 'number') or (Kind = 'integer') then
    Exit(OptionalNumber(Field, 'default', Kind = 'integer') and
      OptionalNumber(Field, 'minimum', False) and
      OptionalNumber(Field, 'maximum', False));
  Result := (Kind = 'array') and MultiSelect(Field);
end;

procedure InvalidForm;
begin
  raise EMCPProtocolError.Create(JSONRPC_INTERNAL_ERROR,
    'An elicitation form needs a flat object with primitive fields or ' +
    'multi-select choices');
end;

procedure MCPCheckFormSchema(ASchema: TJSONData);
var
  Root: TJSONObject;
  Properties: TJSONData;
  I: Integer;
begin
  if not HasType(ASchema, jtObject) or MCPHasNonFiniteNumber(ASchema) then
    InvalidForm;
  Root := TJSONObject(ASchema);
  Properties := Root.Find('properties');
  if (Root.Get('type', '') <> 'object') or not HasType(Properties, jtObject) or
    not Optional(Root, '$schema', jtString) or
    ((MCPMemberIndex(Root, 'required') >= 0) and
    not Strings(Root.Find('required'))) then
    InvalidForm;
  for I := 0 to Properties.Count - 1 do
    if not ValidField(Properties.Items[I]) then
      InvalidForm;
end;

// Called after resolving the mode of a hand-built or amended request.
// Keep the task diagnostics for missing or malformed params (#82).
procedure MCPCheckFormRequest(AParams: TJSONData);
var
  Params: TJSONObject;
begin
  if AParams = nil then
    raise EMCPProtocolError.Create(JSONRPC_INTERNAL_ERROR,
      'elicitation/create without its params');
  if not HasType(AParams, jtObject) then
    raise EMCPProtocolError.Create(JSONRPC_INTERNAL_ERROR,
      'elicitation/create params that are no object');
  Params := TJSONObject(AParams);
  if not HasType(Params.Find('message'), jtString) or
    not HasType(Params.Find('requestedSchema'), jtObject) then
    raise EMCPProtocolError.Create(JSONRPC_INTERNAL_ERROR,
      'elicitation/create without its message, url or requestedSchema');
  MCPCheckFormSchema(Params.Find('requestedSchema'));
end;

end.
