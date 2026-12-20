unit MCP.RecordSchema;

// Optional annotated-record schema derivation, argument binding,
// structured-output serialization, and typed tool registration for
// Free Pascal 3.3.1+ in Delphi mode.
//
// Builds JSON Schema 2020-12 input and output schemas from public
// record fields declared under {$RTTI EXPLICIT FIELDS([vcPublic])},
// keeping private fields hidden and compiling RTTI descriptors once at
// registration. Supports scalar, array, and record tool results
// (SEP-2106), per-record strict input validation ([MCPStrict]), and
// HTTP routing header annotations ([MCPHeader] -> x-mcp-header).
//
// Protocol references (verified 2026-12-20 against 2026-07-28):
//   https://modelcontextprotocol.io/specification/2026-07-28/server/tools
//   https://modelcontextprotocol.io/specification/2026-07-28/server/tools#structured-content
//   https://modelcontextprotocol.io/specification/2026-07-28/server/tools#x-mcp-header
//   https://modelcontextprotocol.io/specification/2026-07-28/basic/index#json-schema-usage

{$I MCP.inc}

{$IF FPC_FULLVERSION < 30301}
  {$FATAL MCP.RecordSchema requires Free Pascal 3.3.1 or newer (extended record RTTI and anonymous functions); use MCP.Schema on FPC 3.2.x.}
{$ENDIF}

interface

uses
  SysUtils,
  TypInfo,

  fpjson,
  MCP.Protocol,
  MCP.Schema,
  MCP.Server;

type
  // Per-field JSON Schema "description".
  MCPDescriptionAttribute = class(TCustomAttribute)
  private
    FText: string;
  public
    constructor Create(const AText: string);
    property Text: string read FText;
  end;

  // JSON property name override when the wire key differs from the
  // Pascal field identifier (for example hyphenated keys or keywords).
  MCPNameAttribute = class(TCustomAttribute)
  private
    FName: string;
  public
    constructor Create(const AName: string);
    property Name: string read FName;
  end;

  // Per-record-type attribute for input records: emits
  // "additionalProperties": false on that record's input schema node
  // and rejects unknown keys under that object with full paths.
  // Ignored on output schemas so server output validation stays active.
  MCPStrictAttribute = class(TCustomAttribute)
  public
    constructor Create;
  end;

  // Emits "x-mcp-header" on an input property (string/enum, integer,
  // or boolean reachable through "properties" from the root) for
  // Streamable HTTP Mcp-Param-* header routing.
  MCPHeaderAttribute = class(TCustomAttribute)
  private
    FHeader: string;
  public
    constructor Create(const AHeader: string);
    property Header: string read FHeader;
  end;

  // Marks a primitive or enum input field optional with a JSON Schema
  // default, validated at registration against field type, bounds, and
  // enum members. For unsigned defaults above High(Int64), use
  // MCPUnsignedDefaultAttribute.
  MCPDefaultAttribute = class(TCustomAttribute)
  private
    FKind: Byte;
    FIntVal: Int64;
    FFloatVal: Double;
    FStrVal: string;
    FBoolVal: Boolean;
  public
    constructor Create(AValue: Int64); overload;
    constructor Create(AValue: Double); overload;
    constructor Create(const AValue: string); overload;
    constructor Create(AValue: Boolean); overload;
  end;

  // Unsigned 64-bit integer default covering the full QWord range
  // (0..18446744073709551615). Pass values above High(Int64) as a
  // decimal string (for example [MCPUnsignedDefault('18446744073709551615')])
  // because FPC 3.3.1+17 cannot encode QWord attribute literals above
  // High(Int64) directly (internal error 200706094).
  MCPUnsignedDefaultAttribute = class(TCustomAttribute)
  private
    FValue: QWord;
    FText: string;
    FFromString: Boolean;
  public
    constructor Create(AValue: QWord); overload;
    constructor Create(const AValue: string); overload;
  end;

  // Internal field marker on TMCPOptional<T>.HasValue. Placed on the
  // field rather than the generic record type because FPC 3.3.1+17
  // drops type-level attributes on generic record specializations.
  MCPOptionalFieldMarkerAttribute = class(TCustomAttribute)
  public
    constructor Create;
  end;

  {$RTTI EXPLICIT FIELDS([vcPublic])}
  // Value-type optional wrapper distinguishing omitted fields
  // (HasValue = False) from supplied zero/false/empty values or nested
  // records (HasValue = True). Explicit JSON null is rejected. First
  // specialize each concrete TMCPOptional<T> inside a scope with
  // {$RTTI EXPLICIT FIELDS([vcPublic])}.
  TMCPOptional<T> = record
  public
    [MCPOptionalFieldMarker]
    HasValue: Boolean;
    Value: T;
    class function None: TMCPOptional<T>; static;
    class function Some(const AValue: T): TMCPOptional<T>; static;
  end;
  {$RTTI INHERIT}

  TMCPTypedHandler<TArgs, TResult> = reference to function(
    const AArgs: TArgs): TResult;
  TMCPTypedCtxHandler<TArgs, TResult> = reference to function(
    const AArgs: TArgs; const ACtx: TMCPRequestContext): TResult;
  TMCPTypedSummary<TArgs, TResult> = reference to function(
    const AArgs: TArgs; const AValue: TResult;
    const ACtx: TMCPRequestContext): string;

  TMCPTypedTextHandler<TArgs> = reference to function(
    const AArgs: TArgs): string;
  TMCPTypedTextCtxHandler<TArgs> = reference to function(
    const AArgs: TArgs; const ACtx: TMCPRequestContext): string;

  TMCPTypedResultHandler<TArgs> = reference to function(
    const AArgs: TArgs): TMCPToolResult;
  TMCPTypedResultCtxHandler<TArgs> = reference to function(
    const AArgs: TArgs; const ACtx: TMCPRequestContext): TMCPToolResult;

  // Value-type registration facade returned by MCPTools(Server). Every
  // registration returns the server's TMCPToolOptions for fluent
  // decoration (Title, ReadOnlyHint, Meta, RequiresClientCapability...).
  TMCPTools = record
  private
    type
      // Opaque immutable compiled schema descriptor. Reflection contexts
      // are released during compilation; per-call binding and serialization
      // read only this object.
      TMCPRecordDesc = class
      private
        FRoot: TObject; // owned TMCPValueDesc
        FForInput: Boolean;
        FHasAnyStrict: Boolean;
      public
        destructor Destroy; override;
      end;

      TBoundBase = class
      private
        FInputDesc: TMCPRecordDesc;
        FOutputDesc: TMCPRecordDesc;
      protected
        function Bind(AArguments: TJSONObject; AInstance: Pointer;
          out AError: string): Boolean;
        function Serialize(AInstance: Pointer): TJSONData;
      public
        destructor Destroy; override;
        function Handle(AArguments: TJSONObject;
          const ACtx: TMCPRequestContext): TMCPToolResult; virtual; abstract;
      end;

      TBoundTyped<TArgs, TResult> = class(TBoundBase)
      private
        FHandler: TMCPTypedHandler<TArgs, TResult>;
        FCtxHandler: TMCPTypedCtxHandler<TArgs, TResult>;
        FSummarize: TMCPTypedSummary<TArgs, TResult>;
      public
        function Handle(AArguments: TJSONObject;
          const ACtx: TMCPRequestContext): TMCPToolResult; override;
      end;

      TBoundText<TArgs> = class(TBoundBase)
      private
        FHandler: TMCPTypedTextHandler<TArgs>;
        FCtxHandler: TMCPTypedTextCtxHandler<TArgs>;
      public
        function Handle(AArguments: TJSONObject;
          const ACtx: TMCPRequestContext): TMCPToolResult; override;
      end;

      TBoundResult<TArgs> = class(TBoundBase)
      private
        FHandler: TMCPTypedResultHandler<TArgs>;
        FCtxHandler: TMCPTypedResultCtxHandler<TArgs>;
      public
        function Handle(AArguments: TJSONObject;
          const ACtx: TMCPRequestContext): TMCPToolResult; override;
      end;
  private
    FServer: TMCPServer;
    class function ValueJSON(ATypeInfo: PTypeInfo; AValue: Pointer): TJSONData; static;
    function RegisterBound(const AName, ADescription: string;
      AInputType, AOutputType: PTypeInfo;
      AAdapter: TBoundBase): TMCPToolOptions;
  public
    function RegisterText<TArgs>(const AName, ADescription: string;
      AHandler: TMCPTypedTextHandler<TArgs>): TMCPToolOptions; overload;
    function RegisterText<TArgs>(const AName, ADescription: string;
      AHandler: TMCPTypedTextCtxHandler<TArgs>): TMCPToolOptions; overload;

    function Register<TArgs, TResult>(const AName, ADescription: string;
      AHandler: TMCPTypedHandler<TArgs, TResult>;
      ASummarize: TMCPTypedSummary<TArgs, TResult> = nil): TMCPToolOptions; overload;
    function Register<TArgs, TResult>(const AName, ADescription: string;
      AHandler: TMCPTypedCtxHandler<TArgs, TResult>;
      ASummarize: TMCPTypedSummary<TArgs, TResult> = nil): TMCPToolOptions; overload;

    function RegisterResult<TArgs>(const AName, ADescription: string;
      AHandler: TMCPTypedResultHandler<TArgs>): TMCPToolOptions; overload;
    function RegisterResult<TArgs>(const AName, ADescription: string;
      AHandler: TMCPTypedResultCtxHandler<TArgs>): TMCPToolOptions; overload;

    function RegisterResult<TArgs, TResult>(const AName, ADescription: string;
      AHandler: TMCPTypedResultHandler<TArgs>): TMCPToolOptions; overload;
    function RegisterResult<TArgs, TResult>(const AName, ADescription: string;
      AHandler: TMCPTypedResultCtxHandler<TArgs>): TMCPToolOptions; overload;
  end;

// Entry point for typed record tool registration on AServer.
function MCPTools(AServer: TMCPServer): TMCPTools;

// Build a structured TMCPToolResult from any supported output type T
// (record, scalar, or dynamic array). The two-argument form uses AText
// as the text content block; the one-argument form uses compact JSON.
function MCPRecordResult<T>(const AText: string;
  const AValue: T): TMCPToolResult; overload;
function MCPRecordResult<T>(const AValue: T): TMCPToolResult; overload;

// Convenience helper: compile and build schema in one call. Caller owns
// the returned TJSONObject.
function MCPRecordSchema(ATypeInfo: PTypeInfo;
  AForInput: Boolean = True): TJSONObject;

implementation

uses
  Math,

  MCP.JSONMembers,
  MCP.Numbers,
  Rtti;

const
  MAX_NESTING = 16;

  DEF_KIND_INT = 0;
  DEF_KIND_UINT = 1;
  DEF_KIND_FLOAT = 2;
  DEF_KIND_STR = 3;
  DEF_KIND_BOOL = 4;

type
  TMCPRecordDesc = TMCPTools.TMCPRecordDesc;

  TMCPValueKind = (
    vkAnsiString,
    vkShortString,
    vkUnicodeString,
    vkWideString,
    vkSignedInt,
    vkUnsignedInt,
    vkInt64,
    vkQWord,
    vkSingle,
    vkDouble,
    vkExtended,
    vkBoolean,
    vkEnum,
    vkDynArray,
    vkRecord
  );

  TMCPRecordInfo = class;

  TMCPValueDesc = class
  public
    Kind: TMCPValueKind;
    TypeInfoPtr: PTypeInfo;
    OrdType: TOrdType;
    MinSigned: Int64;
    MaxSigned: Int64;
    MinUnsigned: QWord;
    MaxUnsigned: QWord;
    ShortStringMaxLen: Integer;
    EnumMin: Integer;
    EnumMax: Integer;
    EnumNames: TStringArray;
    ArrayElemSize: SizeInt;
    ArrayElemDesc: TMCPValueDesc; // owned when Kind = vkDynArray
    RecordInfo: TMCPRecordInfo;   // owned when Kind = vkRecord
    IsOptionalWrapper: Boolean;
    HasValueOffset: SizeInt;
    ValueOffset: SizeInt;
    InnerDesc: TMCPValueDesc;     // owned when IsOptionalWrapper
    destructor Destroy; override;
  end;

  TMCPFieldDesc = record
    PascalName: string;
    JsonName: string;
    Description: string;
    HeaderName: string;
    Offset: SizeInt;
    Required: Boolean;
    HasDefault: Boolean;
    DefaultKind: Byte;
    DefaultInt: Int64;
    DefaultUInt: QWord;
    DefaultFloat: Double;
    DefaultStr: string;
    DefaultBool: Boolean;
    DefaultEnumOrd: Integer;
    ValueDesc: TMCPValueDesc; // owned by owning TMCPRecordInfo
  end;

  TMCPRecordInfo = class
  public
    TypeName: string;
    TypeInfoPtr: PTypeInfo;
    RecSize: SizeInt;
    IsStrict: Boolean;
    Fields: array of TMCPFieldDesc;
    destructor Destroy; override;
  end;

  TMCPFieldAttrScan = record
    Description: string;
    JsonName: string;
    HeaderName: string;
    DefaultAttr: MCPDefaultAttribute;
    UnsignedDefaultAttr: MCPUnsignedDefaultAttribute;
  end;

{ ───────── Attributes & TMCPOptional<T> ───────── }

constructor MCPDescriptionAttribute.Create(const AText: string);
begin
  inherited Create;
  FText := AText;
end;

constructor MCPNameAttribute.Create(const AName: string);
begin
  inherited Create;
  FName := AName;
end;

constructor MCPStrictAttribute.Create;
begin
  inherited Create;
end;

constructor MCPHeaderAttribute.Create(const AHeader: string);
begin
  inherited Create;
  FHeader := AHeader;
end;

constructor MCPDefaultAttribute.Create(AValue: Int64);
begin
  inherited Create;
  FKind := DEF_KIND_INT;
  FIntVal := AValue;
end;

constructor MCPDefaultAttribute.Create(AValue: Double);
begin
  inherited Create;
  FKind := DEF_KIND_FLOAT;
  FFloatVal := AValue;
end;

constructor MCPDefaultAttribute.Create(const AValue: string);
begin
  inherited Create;
  FKind := DEF_KIND_STR;
  FStrVal := AValue;
end;

constructor MCPDefaultAttribute.Create(AValue: Boolean);
begin
  inherited Create;
  FKind := DEF_KIND_BOOL;
  FBoolVal := AValue;
end;

constructor MCPUnsignedDefaultAttribute.Create(AValue: QWord);
begin
  inherited Create;
  FValue := AValue;
  FFromString := False;
end;

constructor MCPUnsignedDefaultAttribute.Create(const AValue: string);
begin
  inherited Create;
  FText := AValue;
  FFromString := True;
end;

constructor MCPOptionalFieldMarkerAttribute.Create;
begin
  inherited Create;
end;

class function TMCPOptional<T>.None: TMCPOptional<T>;
begin
  Result := Default(TMCPOptional<T>);
end;

class function TMCPOptional<T>.Some(const AValue: T): TMCPOptional<T>;
begin
  Result.HasValue := True;
  Result.Value := AValue;
end;

{ ───────── Descriptors ───────── }

destructor TMCPValueDesc.Destroy;
begin
  ArrayElemDesc.Free;
  RecordInfo.Free;
  InnerDesc.Free;
  inherited Destroy;
end;

destructor TMCPRecordInfo.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(Fields) do
    Fields[I].ValueDesc.Free;
  inherited Destroy;
end;

destructor TMCPTools.TMCPRecordDesc.Destroy;
begin
  FRoot.Free;
  inherited Destroy;
end;

{ ───────── Low-level helpers ───────── }

function JoinPath(const APath, AName: string): string;
begin
  if APath = '' then
    Result := AName
  else
    Result := APath + '.' + AName;
end;

function Mismatch(const APath, AExpected: string; out AError: string): Boolean;
begin
  AError := Format('Argument "%s" must be %s', [APath, AExpected]);
  Result := False;
end;

function ExpectedTypePhrase(AKind: TMCPValueKind): string;
begin
  case AKind of
    vkAnsiString, vkShortString, vkUnicodeString, vkWideString, vkEnum:
      Result := 'a string';
    vkSignedInt, vkUnsignedInt, vkInt64, vkQWord:
      Result := 'an integer';
    vkSingle, vkDouble, vkExtended:
      Result := 'a number';
    vkBoolean:
      Result := 'a boolean';
    vkDynArray:
      Result := 'an array';
    vkRecord:
      Result := 'an object';
  end;
end;

function ParseStrictQWord(const AText: string; out AValue: QWord): Boolean;
var
  I: Integer;
begin
  AValue := 0;
  if AText = '' then
    Exit(False);
  for I := 1 to Length(AText) do
    if not (AText[I] in ['0'..'9']) then
      Exit(False);
  Result := TryStrToQWord(AText, AValue);
end;

function UnsignedJsonNumber(AValue: QWord): TJSONData;
begin
  if AValue <= QWord(High(Int64)) then
    Result := TJSONInt64Number.Create(Int64(AValue))
  else
    Result := TJSONQWordNumber.Create(AValue);
end;

function ReadShortStringMaxLen(AType: PTypeInfo;
  const AContextName: string): Integer;
begin
  if AType = TypeInfo(ShortString) then
    Exit(255);
  if GetTypeData(TypeInfo(ShortString))^.MaxLength <> 255 then
    raise EMCPSchema.CreateFmt('Cannot read ShortString byte limit for "%s" ' +
      'on this compiler target; use string or ShortString', [AContextName]);
  Result := GetTypeData(AType)^.MaxLength;
end;

procedure WriteSignedInt(ATarget: Pointer; AOrdType: TOrdType; AValue: Int64);
begin
  case AOrdType of
    otSByte: PShortInt(ATarget)^ := ShortInt(AValue);
    otSWord: PSmallInt(ATarget)^ := SmallInt(AValue);
    otSLong: PLongInt(ATarget)^ := LongInt(AValue);
  else
    PInt64(ATarget)^ := AValue;
  end;
end;

procedure WriteUnsignedInt(ATarget: Pointer; AOrdType: TOrdType; AValue: QWord);
begin
  case AOrdType of
    otUByte: PByte(ATarget)^ := Byte(AValue);
    otUWord: PWord(ATarget)^ := Word(AValue);
    otULong: PLongWord(ATarget)^ := LongWord(AValue);
  else
    PQWord(ATarget)^ := AValue;
  end;
end;

procedure WriteEnumOrd(ATarget: Pointer; AOrdType: TOrdType; AValue: Integer);
begin
  case AOrdType of
    otSByte: PShortInt(ATarget)^ := ShortInt(AValue);
    otUByte: PByte(ATarget)^ := Byte(AValue);
    otSWord: PSmallInt(ATarget)^ := SmallInt(AValue);
    otUWord: PWord(ATarget)^ := Word(AValue);
    otSLong: PLongInt(ATarget)^ := LongInt(AValue);
    otULong: PLongWord(ATarget)^ := LongWord(AValue);
  else
    PLongInt(ATarget)^ := LongInt(AValue);
  end;
end;

function ReadSignedInt(ATarget: Pointer; AOrdType: TOrdType): Int64;
begin
  case AOrdType of
    otSByte: Result := PShortInt(ATarget)^;
    otSWord: Result := PSmallInt(ATarget)^;
    otSLong: Result := PLongInt(ATarget)^;
  else
    Result := PInt64(ATarget)^;
  end;
end;

function ReadUnsignedInt(ATarget: Pointer; AOrdType: TOrdType): QWord;
begin
  case AOrdType of
    otUByte: Result := PByte(ATarget)^;
    otUWord: Result := PWord(ATarget)^;
    otULong: Result := PLongWord(ATarget)^;
  else
    Result := PQWord(ATarget)^;
  end;
end;

function ReadEnumOrd(ATarget: Pointer; AOrdType: TOrdType): Integer;
begin
  case AOrdType of
    otSByte: Result := PShortInt(ATarget)^;
    otUByte: Result := PByte(ATarget)^;
    otSWord: Result := PSmallInt(ATarget)^;
    otUWord: Result := PWord(ATarget)^;
    otSLong: Result := PLongInt(ATarget)^;
    otULong: Result := Integer(PLongWord(ATarget)^);
  else
    Result := 0;
  end;
end;

procedure WriteShortString(ATarget: Pointer; AMaxLen: Integer;
  const AText: string);
var
  Len: Integer;
begin
  Len := Length(AText);
  if Len > AMaxLen then
    Len := AMaxLen;
  PByte(ATarget)^ := Byte(Len);
  if Len > 0 then
    Move(AText[1], (PByte(ATarget) + 1)^, Len);
end;

function ReadShortString(ATarget: Pointer): string;
var
  Len: Byte;
begin
  Result := '';
  Len := PByte(ATarget)^;
  SetLength(Result, Len);
  if Len > 0 then
    Move((PByte(ATarget) + 1)^, Result[1], Len);
end;

{ ───────── RTTI Compilation ───────── }

function HasOptionalMarker(AField: TRttiField): Boolean;
var
  Attr: TCustomAttribute;
begin
  for Attr in AField.GetAttributes do
    if Attr is MCPOptionalFieldMarkerAttribute then
      Exit(True);
  Result := False;
end;

function HasStrictAttribute(AType: TRttiType): Boolean;
var
  Attr: TCustomAttribute;
begin
  Result := False;
  for Attr in AType.GetAttributes do
    if Attr is MCPStrictAttribute then
    begin
      if Result then
        raise EMCPSchema.CreateFmt('Duplicate [MCPStrict] on %s', [AType.Name]);
      Result := True;
    end
    else if (Attr is MCPNameAttribute) or (Attr is MCPDescriptionAttribute) or
      (Attr is MCPDefaultAttribute) or (Attr is MCPUnsignedDefaultAttribute) or
      (Attr is MCPHeaderAttribute) then
      raise EMCPSchema.CreateFmt('Use %s on a field of %s',
        [Attr.ClassName, AType.Name]);
end;

function TryDetectOptionalWrapper(ART: TRttiType;
  out AHasField, AValField: TRttiField): Boolean;
var
  RFields: TArray<TRttiField>;
  I: Integer;
begin
  AHasField := nil;
  AValField := nil;
  if ART = nil then
    Exit(False);
  RFields := ART.GetFields;
  if Length(RFields) <> 2 then
    Exit(False);
  for I := 0 to High(RFields) do
  begin
    if (RFields[I].Visibility <> mvPublic) or (RFields[I].FieldType = nil) then
      Continue;
    if (RFields[I].Name = 'HasValue') and
      (RFields[I].FieldType.TypeKind = tkBool) and
      HasOptionalMarker(RFields[I]) then
      AHasField := RFields[I]
    else if RFields[I].Name = 'Value' then
      AValField := RFields[I];
  end;
  Result := (AHasField <> nil) and (AValField <> nil);
end;

procedure PopulateIntegerDesc(ADesc: TMCPValueDesc; ATypeInfo: PTypeInfo);
var
  TD: PTypeData;
begin
  TD := GetTypeData(ATypeInfo);
  ADesc.OrdType := TD^.OrdType;
  if ATypeInfo^.Kind = tkInt64 then
  begin
    ADesc.Kind := vkInt64;
    ADesc.MinSigned := TD^.MinInt64Value;
    ADesc.MaxSigned := TD^.MaxInt64Value;
  end
  else if ATypeInfo^.Kind = tkQWord then
  begin
    ADesc.Kind := vkQWord;
    ADesc.MinUnsigned := TD^.MinQWordValue;
    ADesc.MaxUnsigned := TD^.MaxQWordValue;
  end
  else if TD^.OrdType in [otUByte, otUWord, otULong] then
  begin
    ADesc.Kind := vkUnsignedInt;
    ADesc.MinUnsigned := LongWord(TD^.MinValue);
    ADesc.MaxUnsigned := LongWord(TD^.MaxValue);
  end
  else
  begin
    ADesc.Kind := vkSignedInt;
    ADesc.MinSigned := TD^.MinValue;
    ADesc.MaxSigned := TD^.MaxValue;
  end;
end;

procedure PopulateFloatDesc(ADesc: TMCPValueDesc; ATypeInfo: PTypeInfo;
  const AContextName: string);
begin
  case GetTypeData(ATypeInfo)^.FloatType of
    ftSingle: ADesc.Kind := vkSingle;
    ftDouble: ADesc.Kind := vkDouble;
    ftExtended: ADesc.Kind := vkExtended;
  else
    raise EMCPSchema.CreateFmt('Field "%s" uses unsupported float ' +
      'representation "%s"', [AContextName, ATypeInfo^.Name]);
  end;
end;

procedure PopulateEnumDesc(ADesc: TMCPValueDesc; ATypeInfo: PTypeInfo);
var
  TD: PTypeData;
  E, Count: Integer;
begin
  TD := GetTypeData(ATypeInfo);
  ADesc.Kind := vkEnum;
  ADesc.OrdType := TD^.OrdType;
  ADesc.EnumMin := TD^.MinValue;
  ADesc.EnumMax := TD^.MaxValue;
  // FPC stores one name per declared member without filling gaps.
  // GetEnumName indexes by ordinal, so verify the span before reading it.
  Count := GetEnumNameCount(ATypeInfo);
  if (Count <= 0) or (Int64(ADesc.EnumMax) - ADesc.EnumMin + 1 <> Count) then
    raise EMCPSchema.CreateFmt('Enum "%s" must have contiguous ordinals',
      [ATypeInfo^.Name]);
  // Enum RTTI describes the width as unsigned even for negative members.
  if ADesc.EnumMin < 0 then
    case ADesc.OrdType of
      otUByte: ADesc.OrdType := otSByte;
      otUWord: ADesc.OrdType := otSWord;
      otULong: ADesc.OrdType := otSLong;
    else
      ; // Already signed.
    end;
  SetLength(ADesc.EnumNames, Count);
  for E := 0 to Count - 1 do
    ADesc.EnumNames[E] := GetEnumName(ATypeInfo, ADesc.EnumMin + E);
end;

function CompileRecordInfo(ACtx: TRttiContext; ATypeInfo: PTypeInfo;
  ADepth: Integer; AForInput, AAllowHeaders: Boolean;
  var AHasAnyStrict: Boolean): TMCPRecordInfo; forward;

function CompileValueDesc(ACtx: TRttiContext; ATypeInfo: PTypeInfo;
  const AContextName: string; ADepth: Integer;
  AForInput, AAllowHeaders, AAllowOptionalWrapper: Boolean;
  var AHasAnyStrict: Boolean): TMCPValueDesc;
var
  TD: PTypeData;
  ElType: PTypeInfo;
  HasField, ValField: TRttiField;
begin
  if ATypeInfo = nil then
    raise EMCPSchema.CreateFmt('Field "%s" has no RTTI type information',
      [AContextName]);
  Result := TMCPValueDesc.Create;
  try
    Result.TypeInfoPtr := ATypeInfo;
    case ATypeInfo^.Kind of
      tkAString, tkLString:
        Result.Kind := vkAnsiString;
      tkSString:
        begin
          Result.Kind := vkShortString;
          Result.ShortStringMaxLen := ReadShortStringMaxLen(ATypeInfo, AContextName);
        end;
      tkUString:
        Result.Kind := vkUnicodeString;
      tkWString:
        Result.Kind := vkWideString;
      tkInteger, tkInt64, tkQWord:
        PopulateIntegerDesc(Result, ATypeInfo);
      tkFloat:
        PopulateFloatDesc(Result, ATypeInfo, AContextName);
      tkBool:
        begin
          if ATypeInfo <> TypeInfo(Boolean) then
            raise EMCPSchema.CreateFmt('Field "%s" uses unsupported boolean ' +
              'type "%s" (use Boolean)', [AContextName, ATypeInfo^.Name]);
          Result.Kind := vkBoolean;
          Result.OrdType := otUByte;
        end;
      tkEnumeration:
        PopulateEnumDesc(Result, ATypeInfo);
      tkDynArray:
        begin
          TD := GetTypeData(ATypeInfo);
          ElType := TD^.ElType2;
          if ElType = nil then
            raise EMCPSchema.CreateFmt('Array field "%s" has no element RTTI',
              [AContextName]);
          if ADepth >= MAX_NESTING then
            raise EMCPSchema.CreateFmt('Record types nest deeper than %d ' +
              'levels at "%s"', [MAX_NESTING, AContextName]);
          Result.Kind := vkDynArray;
          Result.ArrayElemSize := TD^.ElSize;
          // Array elements are never reachable through "properties" alone,
          // so x-mcp-header annotations are forbidden inside them.
          Result.ArrayElemDesc := CompileValueDesc(ACtx, ElType,
            AContextName + '[]', ADepth + 1, AForInput, False, False,
            AHasAnyStrict);
        end;
      tkRecord:
        begin
          if TryDetectOptionalWrapper(ACtx.GetType(ATypeInfo),
            HasField, ValField) then
          begin
            if not AAllowOptionalWrapper then
              raise EMCPSchema.CreateFmt('TMCPOptional<T> is only allowed on ' +
                'record fields (not nested or inside arrays) at "%s"',
                [AContextName]);
            Result.Kind := vkRecord;
            Result.IsOptionalWrapper := True;
            Result.HasValueOffset := HasField.Offset;
            Result.ValueOffset := ValField.Offset;
            Result.InnerDesc := CompileValueDesc(ACtx, ValField.FieldType.Handle,
              AContextName, ADepth, AForInput, AAllowHeaders, False,
              AHasAnyStrict);
          end
          else
          begin
            if ADepth >= MAX_NESTING then
              raise EMCPSchema.CreateFmt('Record types nest deeper than %d ' +
                'levels at "%s"', [MAX_NESTING, AContextName]);
            Result.Kind := vkRecord;
            Result.RecordInfo := CompileRecordInfo(ACtx, ATypeInfo,
              ADepth + 1, AForInput, AAllowHeaders, AHasAnyStrict);
          end;
        end;
    else
      raise EMCPSchema.CreateFmt('Field "%s" has unsupported type "%s" (%s)',
        [AContextName, ATypeInfo^.Name,
         GetEnumName(TypeInfo(TTypeKind), Ord(ATypeInfo^.Kind))]);
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure StoreSignedDefault(var AField: TMCPFieldDesc;
  const ARecordName: string; AAttr: MCPDefaultAttribute);
begin
  if AAttr.FKind <> DEF_KIND_INT then
    raise EMCPSchema.CreateFmt('Field "%s" of %s requires an integer ' +
      '[MCPDefault]', [AField.JsonName, ARecordName]);
  if (AAttr.FIntVal < AField.ValueDesc.MinSigned) or
    (AAttr.FIntVal > AField.ValueDesc.MaxSigned) then
    raise EMCPSchema.CreateFmt('Default %d for "%s" of %s is outside ' +
      'declared bounds [%d..%d]', [AAttr.FIntVal, AField.JsonName,
      ARecordName, AField.ValueDesc.MinSigned, AField.ValueDesc.MaxSigned]);
  AField.DefaultKind := DEF_KIND_INT;
  AField.DefaultInt := AAttr.FIntVal;
end;

procedure StoreUnsignedValueDefault(var AField: TMCPFieldDesc;
  const ARecordName: string; AValue: QWord);
begin
  if (AValue < AField.ValueDesc.MinUnsigned) or
    (AValue > AField.ValueDesc.MaxUnsigned) then
    raise EMCPSchema.CreateFmt('Default %u for "%s" of %s is outside ' +
      'declared bounds [%u..%u]', [AValue, AField.JsonName, ARecordName,
      AField.ValueDesc.MinUnsigned, AField.ValueDesc.MaxUnsigned]);
  AField.DefaultKind := DEF_KIND_UINT;
  AField.DefaultUInt := AValue;
end;

procedure StoreFloatDefault(var AField: TMCPFieldDesc;
  const ARecordName: string; AAttr: MCPDefaultAttribute);
begin
  if AAttr.FKind = DEF_KIND_INT then
    AField.DefaultFloat := AAttr.FIntVal
  else if AAttr.FKind = DEF_KIND_FLOAT then
  begin
    if IsNan(AAttr.FFloatVal) or IsInfinite(AAttr.FFloatVal) then
      raise EMCPSchema.CreateFmt('Default for "%s" of %s must be finite',
        [AField.JsonName, ARecordName]);
    AField.DefaultFloat := AAttr.FFloatVal;
  end
  else
    raise EMCPSchema.CreateFmt('Field "%s" of %s requires a numeric ' +
      '[MCPDefault]', [AField.JsonName, ARecordName]);
  if (AField.ValueDesc.Kind = vkSingle) and
    (Abs(AField.DefaultFloat) > MaxSingle) then
    raise EMCPSchema.CreateFmt('Default for "%s" of %s exceeds finite ' +
      'Single range', [AField.JsonName, ARecordName]);
  AField.DefaultKind := DEF_KIND_FLOAT;
end;

procedure StoreEnumDefault(var AField: TMCPFieldDesc;
  const ARecordName: string; AAttr: MCPDefaultAttribute);
var
  E: Integer;
begin
  if AAttr.FKind <> DEF_KIND_STR then
    raise EMCPSchema.CreateFmt('Enum field "%s" of %s requires a string ' +
      '[MCPDefault] naming one of its values', [AField.JsonName, ARecordName]);
  for E := 0 to High(AField.ValueDesc.EnumNames) do
    if AField.ValueDesc.EnumNames[E] = AAttr.FStrVal then
    begin
      AField.DefaultKind := DEF_KIND_STR;
      AField.DefaultStr := AAttr.FStrVal;
      AField.DefaultEnumOrd := AField.ValueDesc.EnumMin + E;
      Exit;
    end;
  raise EMCPSchema.CreateFmt('Default "%s" for enum field "%s" of %s ' +
    'is not one of the declared enum values',
    [AAttr.FStrVal, AField.JsonName, ARecordName]);
end;

procedure ValidateDefaultAttr(var AField: TMCPFieldDesc;
  const ARecordName: string; AAttr: MCPDefaultAttribute);
begin
  case AField.ValueDesc.Kind of
    vkAnsiString, vkShortString, vkUnicodeString, vkWideString:
      begin
        if AAttr.FKind <> DEF_KIND_STR then
          raise EMCPSchema.CreateFmt('Field "%s" of %s requires a string ' +
            '[MCPDefault]', [AField.JsonName, ARecordName]);
        if (AField.ValueDesc.Kind = vkShortString) and
          (Length(AAttr.FStrVal) > AField.ValueDesc.ShortStringMaxLen) then
          raise EMCPSchema.CreateFmt('Default for "%s" of %s exceeds ' +
            'ShortString capacity (%d bytes)',
            [AField.JsonName, ARecordName, AField.ValueDesc.ShortStringMaxLen]);
        AField.DefaultKind := DEF_KIND_STR;
        AField.DefaultStr := AAttr.FStrVal;
      end;
    vkSignedInt, vkInt64:
      StoreSignedDefault(AField, ARecordName, AAttr);
    vkUnsignedInt, vkQWord:
      begin
        if AAttr.FKind <> DEF_KIND_INT then
          raise EMCPSchema.CreateFmt('Field "%s" of %s requires an integer ' +
            '[MCPDefault]', [AField.JsonName, ARecordName]);
        if AAttr.FIntVal < 0 then
          raise EMCPSchema.CreateFmt('Default %d for "%s" of %s is outside ' +
            'declared bounds [%u..%u]', [AAttr.FIntVal, AField.JsonName,
            ARecordName, AField.ValueDesc.MinUnsigned,
            AField.ValueDesc.MaxUnsigned]);
        StoreUnsignedValueDefault(AField, ARecordName, QWord(AAttr.FIntVal));
      end;
    vkSingle, vkDouble, vkExtended:
      StoreFloatDefault(AField, ARecordName, AAttr);
    vkBoolean:
      begin
        if AAttr.FKind <> DEF_KIND_BOOL then
          raise EMCPSchema.CreateFmt('Field "%s" of %s requires a boolean ' +
            '[MCPDefault]', [AField.JsonName, ARecordName]);
        AField.DefaultKind := DEF_KIND_BOOL;
        AField.DefaultBool := AAttr.FBoolVal;
      end;
    vkEnum:
      StoreEnumDefault(AField, ARecordName, AAttr);
    vkDynArray, vkRecord:
      raise EMCPSchema.CreateFmt('Field "%s" of %s cannot have [MCPDefault] ' +
        '(defaults apply to primitive and enum fields only)',
        [AField.JsonName, ARecordName]);
  end;
  AField.HasDefault := True;
  AField.Required := False;
end;

procedure ValidateUnsignedDefaultAttr(var AField: TMCPFieldDesc;
  const ARecordName: string; AAttr: MCPUnsignedDefaultAttribute);
var
  Parsed: QWord;
begin
  if not (AField.ValueDesc.Kind in [vkUnsignedInt, vkQWord]) then
    raise EMCPSchema.CreateFmt('[MCPUnsignedDefault] on "%s" of %s applies ' +
      'only to unsigned integer fields', [AField.JsonName, ARecordName]);
  if AAttr.FFromString then
  begin
    if not ParseStrictQWord(AAttr.FText, Parsed) then
      raise EMCPSchema.CreateFmt('Invalid [MCPUnsignedDefault] "%s" on "%s" ' +
        'of %s (expected an unsigned 64-bit decimal integer)',
        [AAttr.FText, AField.JsonName, ARecordName]);
  end
  else
    Parsed := AAttr.FValue;
  StoreUnsignedValueDefault(AField, ARecordName, Parsed);
  AField.HasDefault := True;
  AField.Required := False;
end;

procedure ApplyFieldAttr(AAttr: TCustomAttribute; const AFieldName,
  ARecordName: string; var AHasDesc, AHasName, AHasHeader: Boolean;
  var AScan: TMCPFieldAttrScan);
begin
  if AAttr is MCPDescriptionAttribute then
  begin
    if AHasDesc then
      raise EMCPSchema.CreateFmt('Field "%s" of %s has duplicate ' +
        '[MCPDescription]', [AFieldName, ARecordName]);
    AHasDesc := True;
    AScan.Description := MCPDescriptionAttribute(AAttr).Text;
  end
  else if AAttr is MCPNameAttribute then
  begin
    if AHasName then
      raise EMCPSchema.CreateFmt('Field "%s" of %s has duplicate [MCPName]',
        [AFieldName, ARecordName]);
    if MCPNameAttribute(AAttr).Name = '' then
      raise EMCPSchema.CreateFmt('Field "%s" of %s has an empty [MCPName]',
        [AFieldName, ARecordName]);
    AHasName := True;
    AScan.JsonName := MCPNameAttribute(AAttr).Name;
  end
  else if AAttr is MCPHeaderAttribute then
  begin
    if AHasHeader then
      raise EMCPSchema.CreateFmt('Field "%s" of %s has duplicate [MCPHeader]',
        [AFieldName, ARecordName]);
    if MCPHeaderAttribute(AAttr).Header = '' then
      raise EMCPSchema.CreateFmt('Field "%s" of %s has an empty [MCPHeader]',
        [AFieldName, ARecordName]);
    AHasHeader := True;
    AScan.HeaderName := MCPHeaderAttribute(AAttr).Header;
  end
  else if AAttr is MCPStrictAttribute then
    raise EMCPSchema.CreateFmt('[MCPStrict] applies to a record type ' +
      'declaration, not field "%s" of %s', [AFieldName, ARecordName]);
end;

procedure ApplyDefaultAttrScan(AAttr: TCustomAttribute; const AFieldName,
  ARecordName: string; var AScan: TMCPFieldAttrScan);
begin
  if not (AAttr is MCPDefaultAttribute) and
    not (AAttr is MCPUnsignedDefaultAttribute) then
    Exit;
  if (AScan.DefaultAttr <> nil) or (AScan.UnsignedDefaultAttr <> nil) then
    raise EMCPSchema.CreateFmt('Field "%s" of %s has duplicate default ' +
      'attribute', [AFieldName, ARecordName]);
  if AAttr is MCPDefaultAttribute then
    AScan.DefaultAttr := MCPDefaultAttribute(AAttr)
  else
    AScan.UnsignedDefaultAttr := MCPUnsignedDefaultAttribute(AAttr);
end;

procedure ScanFieldAttributes(AField: TRttiField; const ARecordName: string;
  out AScan: TMCPFieldAttrScan);
var
  Attr: TCustomAttribute;
  HasDesc, HasName, HasHeader: Boolean;
begin
  AScan := Default(TMCPFieldAttrScan);
  AScan.JsonName := AField.Name;
  HasDesc := False;
  HasName := False;
  HasHeader := False;
  for Attr in AField.GetAttributes do
  begin
    ApplyFieldAttr(Attr, AField.Name, ARecordName,
      HasDesc, HasName, HasHeader, AScan);
    ApplyDefaultAttrScan(Attr, AField.Name, ARecordName, AScan);
  end;
end;

procedure ApplyFieldDefaultScan(var AField: TMCPFieldDesc;
  const ARecordName: string; const AScan: TMCPFieldAttrScan;
  AForInput: Boolean);
var
  HasAnyDefault: Boolean;
begin
  HasAnyDefault := (AScan.DefaultAttr <> nil) or
    (AScan.UnsignedDefaultAttr <> nil);
  if not HasAnyDefault then
    Exit;
  if not AForInput then
    raise EMCPSchema.CreateFmt('Field "%s" of %s cannot declare a default ' +
      'in an output schema', [AField.JsonName, ARecordName]);
  if AField.ValueDesc.IsOptionalWrapper then
    raise EMCPSchema.CreateFmt('Field "%s" of %s cannot combine ' +
      'TMCPOptional<T> with a default attribute', [AField.JsonName, ARecordName]);
  if AScan.DefaultAttr <> nil then
    ValidateDefaultAttr(AField, ARecordName, AScan.DefaultAttr)
  else
    ValidateUnsignedDefaultAttr(AField, ARecordName, AScan.UnsignedDefaultAttr);
end;

function CompileRecordInfo(ACtx: TRttiContext; ATypeInfo: PTypeInfo;
  ADepth: Integer; AForInput, AAllowHeaders: Boolean;
  var AHasAnyStrict: Boolean): TMCPRecordInfo;
var
  TD: PTypeData;
  RT: TRttiType;
  RFields: TArray<TRttiField>;
  PublicFields: array of TRttiField;
  I, J, Count: Integer;
  F: TRttiField;
  Scan: TMCPFieldAttrScan;
  FieldDesc: TMCPFieldDesc;
  TypeName: string;
begin
  if (ATypeInfo = nil) or (ATypeInfo^.Kind <> tkRecord) then
    raise EMCPSchema.Create('Record schema requires a Pascal record type');
  TypeName := string(ATypeInfo^.Name);
  TD := GetTypeData(ATypeInfo);
  RT := ACtx.GetType(ATypeInfo);
  if RT = nil then
    raise EMCPSchema.CreateFmt('Record "%s" has no RTTI descriptor', [TypeName]);

  RFields := RT.GetFields;
  PublicFields := nil;
  Count := 0;
  SetLength(PublicFields, Length(RFields));
  for I := 0 to High(RFields) do
    if RFields[I].Visibility = mvPublic then
    begin
      PublicFields[Count] := RFields[I];
      Inc(Count);
    end;
  SetLength(PublicFields, Count);

  if (TD^.TotalFieldCount > 0) and (Count = 0) then
    raise EMCPSchema.CreateFmt('Record "%s" has %d field(s) but no publicly ' +
      'exposed RTTI fields; declare it under {$RTTI EXPLICIT FIELDS([vcPublic])} ' +
      'with public fields', [TypeName, TD^.TotalFieldCount]);

  // FPC 3.3.1+17 drops type-level attributes on generic record
  // specializations (mangled names contain '$'). Reject non-wrapper
  // generic records in input schemas so [MCPStrict] is never silently
  // lost; TMCPOptional<T> is already unwrapped before this routine.
  if AForInput and (Pos('$', TypeName) > 0) then
    raise EMCPSchema.CreateFmt('Generic record "%s" cannot be used as an ' +
      'input record because FPC 3.3.1 drops type-level attributes such as ' +
      '[MCPStrict] on generic specializations; declare an ordinary record',
      [TypeName]);

  Result := TMCPRecordInfo.Create;
  try
    Result.TypeName := TypeName;
    Result.TypeInfoPtr := ATypeInfo;
    Result.RecSize := TD^.RecSize;
    Result.IsStrict := HasStrictAttribute(RT) and AForInput;
    if Result.IsStrict then
      AHasAnyStrict := True;
    SetLength(Result.Fields, Count);

    for I := 0 to Count - 1 do
    begin
      F := PublicFields[I];
      if F.Name = '' then
        raise EMCPSchema.CreateFmt('Record "%s" contains an unnamed field; ' +
          'positional binding is forbidden', [TypeName]);
      if F.FieldType = nil then
        raise EMCPSchema.CreateFmt('Field "%s" of %s has no RTTI field type',
          [F.Name, TypeName]);
      ScanFieldAttributes(F, TypeName, Scan);
      if (Scan.HeaderName <> '') and not AAllowHeaders then
        raise EMCPSchema.CreateFmt('[MCPHeader] on "%s" of %s is only ' +
          'allowed on input properties reachable through "properties" from ' +
          'the root', [Scan.JsonName, TypeName]);

      for J := 0 to I - 1 do
      begin
        if (F.Offset = Result.Fields[J].Offset) and
          (F.FieldType.TypeSize > 0) and (PublicFields[J].FieldType.TypeSize > 0) then
          raise EMCPSchema.CreateFmt('Overlapping fields "%s" and "%s" of %s',
            [PublicFields[J].Name, F.Name, TypeName]);
        if Result.Fields[J].JsonName = Scan.JsonName then
          raise EMCPSchema.CreateFmt('Ambiguous JSON field name "%s" in %s ' +
            '(fields "%s" and "%s")', [Scan.JsonName, TypeName,
            Result.Fields[J].PascalName, F.Name]);
      end;

      FieldDesc := Default(TMCPFieldDesc);
      FieldDesc.PascalName := F.Name;
      FieldDesc.JsonName := Scan.JsonName;
      FieldDesc.Description := Scan.Description;
      FieldDesc.HeaderName := Scan.HeaderName;
      FieldDesc.Offset := F.Offset;
      FieldDesc.Required := True;
      FieldDesc.ValueDesc := CompileValueDesc(ACtx, F.FieldType.Handle,
        TypeName + '.' + Scan.JsonName, ADepth, AForInput, AAllowHeaders,
        True, AHasAnyStrict);
      // Transfer ValueDesc immediately so Result.Destroy frees it on raise.
      Result.Fields[I] := FieldDesc;
      if Result.Fields[I].ValueDesc.IsOptionalWrapper then
        Result.Fields[I].Required := False;
      ApplyFieldDefaultScan(Result.Fields[I], TypeName, Scan, AForInput);
    end;
  except
    Result.Free;
    raise;
  end;
end;

function BuildValueSchemaNode(AVal: TMCPValueDesc;
  AIncludeStrict: Boolean): TJSONObject; forward;

procedure ValidateInputHeaderRules(ARoot: TMCPValueDesc);
var
  Schema: TJSONObject;
  Params: TMCPHeaderParameters;
  Violation: string;
begin
  Schema := BuildValueSchemaNode(ARoot, False);
  try
    Violation := MCPHeaderParameters(Schema, Params);
    if Violation <> '' then
      raise EMCPSchema.Create(Violation);
  finally
    Schema.Free;
  end;
end;

function MCPCompileRecordDesc(ATypeInfo: PTypeInfo;
  AForInput: Boolean): TMCPRecordDesc;
var
  Ctx: TRttiContext;
  Root: TMCPValueDesc;
  HasStrict: Boolean;
begin
  if AForInput and ((ATypeInfo = nil) or (ATypeInfo^.Kind <> tkRecord)) then
    raise EMCPSchema.Create('Input schema requires a Pascal record type');
  HasStrict := False;
  Ctx := TRttiContext.Create;
  try
    Root := CompileValueDesc(Ctx, ATypeInfo, 'root', 0, AForInput,
      AForInput, False, HasStrict);
  finally
    Ctx.Free;
  end;
  Result := TMCPRecordDesc.Create;
  Result.FRoot := Root;
  Result.FForInput := AForInput;
  Result.FHasAnyStrict := HasStrict;
  try
    if AForInput then
      ValidateInputHeaderRules(Root);
  except
    Result.Free;
    raise;
  end;
end;

{ ───────── JSON Schema 2020-12 Generation ───────── }

procedure AddDefaultNode(AProp: TJSONObject; const AField: TMCPFieldDesc);
begin
  case AField.DefaultKind of
    DEF_KIND_INT:
      AProp.Add('default', AField.DefaultInt);
    DEF_KIND_UINT:
      AProp.Add('default', UnsignedJsonNumber(AField.DefaultUInt));
    DEF_KIND_FLOAT:
      AProp.Add('default', MCPWireNumber(AField.DefaultFloat));
    DEF_KIND_STR:
      AProp.Add('default', AField.DefaultStr);
    DEF_KIND_BOOL:
      AProp.Add('default', AField.DefaultBool);
  end;
end;

function BuildRecordSchemaNode(AInfo: TMCPRecordInfo;
  AIncludeStrict: Boolean): TJSONObject;
var
  Props, PropObj: TJSONObject;
  Req: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('type', 'object');
    Props := TJSONObject.Create;
    Result.Add('properties', Props);
    Req := TJSONArray.Create;
    try
      for I := 0 to High(AInfo.Fields) do
      begin
        PropObj := BuildValueSchemaNode(AInfo.Fields[I].ValueDesc, AIncludeStrict);
        try
          if AInfo.Fields[I].Description <> '' then
            PropObj.Add('description', AInfo.Fields[I].Description);
          if AInfo.Fields[I].HeaderName <> '' then
            PropObj.Add('x-mcp-header', AInfo.Fields[I].HeaderName);
          if AInfo.Fields[I].HasDefault then
            AddDefaultNode(PropObj, AInfo.Fields[I]);
          Props.Add(AInfo.Fields[I].JsonName, PropObj);
          PropObj := nil;
        except
          PropObj.Free;
          raise;
        end;
        if AInfo.Fields[I].Required then
          Req.Add(AInfo.Fields[I].JsonName);
      end;
      if Req.Count > 0 then
      begin
        Result.Add('required', Req);
        Req := nil;
      end;
    finally
      Req.Free;
    end;
    if AIncludeStrict and AInfo.IsStrict then
      Result.Add('additionalProperties', False);
  except
    Result.Free;
    raise;
  end;
end;

function BuildValueSchemaNode(AVal: TMCPValueDesc;
  AIncludeStrict: Boolean): TJSONObject;
var
  EnumArr: TJSONArray;
  I: Integer;
begin
  if AVal.IsOptionalWrapper then
    Exit(BuildValueSchemaNode(AVal.InnerDesc, AIncludeStrict));
  if AVal.Kind = vkRecord then
    Exit(BuildRecordSchemaNode(AVal.RecordInfo, AIncludeStrict));
  Result := TJSONObject.Create;
  try
    case AVal.Kind of
      vkAnsiString, vkShortString, vkUnicodeString, vkWideString:
        Result.Add('type', 'string');
      vkSignedInt, vkInt64:
        begin
          Result.Add('type', 'integer');
          Result.Add('minimum', AVal.MinSigned);
          Result.Add('maximum', AVal.MaxSigned);
        end;
      vkUnsignedInt, vkQWord:
        begin
          Result.Add('type', 'integer');
          Result.Add('minimum', UnsignedJsonNumber(AVal.MinUnsigned));
          Result.Add('maximum', UnsignedJsonNumber(AVal.MaxUnsigned));
        end;
      vkSingle, vkDouble, vkExtended:
        Result.Add('type', 'number');
      vkBoolean:
        Result.Add('type', 'boolean');
      vkEnum:
        begin
          Result.Add('type', 'string');
          EnumArr := TJSONArray.Create;
          Result.Add('enum', EnumArr);
          for I := 0 to High(AVal.EnumNames) do
            EnumArr.Add(AVal.EnumNames[I]);
        end;
      vkDynArray:
        begin
          Result.Add('type', 'array');
          Result.Add('items', BuildValueSchemaNode(AVal.ArrayElemDesc,
            AIncludeStrict));
        end;
      vkRecord:
        ; // Handled above.
    end;
  except
    Result.Free;
    raise;
  end;
end;

function MCPBuildRecordSchema(ADesc: TMCPRecordDesc): TJSONObject;
begin
  if (ADesc = nil) or (ADesc.FRoot = nil) then
    raise EMCPSchema.Create('Record descriptor is nil');
  Result := BuildValueSchemaNode(TMCPValueDesc(ADesc.FRoot), ADesc.FForInput);
end;

function MCPRecordSchema(ATypeInfo: PTypeInfo;
  AForInput: Boolean): TJSONObject;
var
  Desc: TMCPRecordDesc;
begin
  Desc := MCPCompileRecordDesc(ATypeInfo, AForInput);
  try
    Result := MCPBuildRecordSchema(Desc);
  finally
    Desc.Free;
  end;
end;

{ ───────── Argument Binding ───────── }

procedure ApplyFieldDefault(const AField: TMCPFieldDesc; ATarget: Pointer);
begin
  case AField.ValueDesc.Kind of
    vkAnsiString:
      PAnsiString(ATarget)^ := AField.DefaultStr;
    vkShortString:
      WriteShortString(ATarget, AField.ValueDesc.ShortStringMaxLen,
        AField.DefaultStr);
    vkUnicodeString:
      PUnicodeString(ATarget)^ := UTF8Decode(AField.DefaultStr);
    vkWideString:
      PWideString(ATarget)^ := UTF8Decode(AField.DefaultStr);
    vkSignedInt:
      WriteSignedInt(ATarget, AField.ValueDesc.OrdType, AField.DefaultInt);
    vkInt64:
      PInt64(ATarget)^ := AField.DefaultInt;
    vkUnsignedInt:
      WriteUnsignedInt(ATarget, AField.ValueDesc.OrdType, AField.DefaultUInt);
    vkQWord:
      PQWord(ATarget)^ := AField.DefaultUInt;
    vkSingle:
      PSingle(ATarget)^ := Single(AField.DefaultFloat);
    vkDouble:
      PDouble(ATarget)^ := AField.DefaultFloat;
    vkExtended:
      PExtended(ATarget)^ := AField.DefaultFloat;
    vkBoolean:
      PBoolean(ATarget)^ := AField.DefaultBool;
    vkEnum:
      WriteEnumOrd(ATarget, AField.ValueDesc.OrdType, AField.DefaultEnumOrd);
    vkDynArray, vkRecord:
      ; // Defaults are rejected for composite fields at compilation.
  end;
end;

function BindStringValue(AVal: TMCPValueDesc; AJson: TJSONData;
  ATarget: Pointer; const APath: string; out AError: string): Boolean;
var
  Text: string;
begin
  if AJson.JSONType <> jtString then
    Exit(Mismatch(APath, 'a string', AError));
  Text := AJson.AsString;
  case AVal.Kind of
    vkAnsiString:
      PAnsiString(ATarget)^ := Text;
    vkShortString:
      begin
        if Length(Text) > AVal.ShortStringMaxLen then
        begin
          if AVal.ShortStringMaxLen = 1 then
            Exit(Mismatch(APath, 'a string of at most 1 UTF-8 byte', AError));
          Exit(Mismatch(APath, Format('a string of at most %d UTF-8 bytes',
            [AVal.ShortStringMaxLen]), AError));
        end;
        WriteShortString(ATarget, AVal.ShortStringMaxLen, Text);
      end;
    vkUnicodeString:
      PUnicodeString(ATarget)^ := UTF8Decode(Text);
    vkWideString:
      PWideString(ATarget)^ := UTF8Decode(Text);
  else
    Exit(Mismatch(APath, 'a string', AError));
  end;
  Result := True;
end;

function BindSignedValue(AVal: TMCPValueDesc; AJson: TJSONData;
  ATarget: Pointer; const APath: string; out AError: string): Boolean;
var
  SignedVal: Int64;
  UnsignedVal: QWord;
begin
  if not ReadSignedInteger(AJson, SignedVal) then
  begin
    if TryUnsignedInteger(AJson, UnsignedVal) then
    begin
      AError := Format('Argument "%s" must be at most %d',
        [APath, AVal.MaxSigned]);
      Exit(False);
    end;
    Exit(Mismatch(APath, 'an integer', AError));
  end;
  if SignedVal < AVal.MinSigned then
  begin
    AError := Format('Argument "%s" must be at least %d',
      [APath, AVal.MinSigned]);
    Exit(False);
  end;
  if SignedVal > AVal.MaxSigned then
  begin
    AError := Format('Argument "%s" must be at most %d',
      [APath, AVal.MaxSigned]);
    Exit(False);
  end;
  if AVal.Kind = vkInt64 then
    PInt64(ATarget)^ := SignedVal
  else
    WriteSignedInt(ATarget, AVal.OrdType, SignedVal);
  Result := True;
end;

function BindUnsignedValue(AVal: TMCPValueDesc; AJson: TJSONData;
  ATarget: Pointer; const APath: string; out AError: string): Boolean;
var
  SignedVal: Int64;
  UnsignedVal: QWord;
begin
  if not TryUnsignedInteger(AJson, UnsignedVal) then
  begin
    if ReadSignedInteger(AJson, SignedVal) and (SignedVal < 0) then
    begin
      AError := Format('Argument "%s" must be at least %u',
        [APath, AVal.MinUnsigned]);
      Exit(False);
    end;
    Exit(Mismatch(APath, 'an integer', AError));
  end;
  if UnsignedVal < AVal.MinUnsigned then
  begin
    AError := Format('Argument "%s" must be at least %u',
      [APath, AVal.MinUnsigned]);
    Exit(False);
  end;
  if UnsignedVal > AVal.MaxUnsigned then
  begin
    AError := Format('Argument "%s" must be at most %u',
      [APath, AVal.MaxUnsigned]);
    Exit(False);
  end;
  if AVal.Kind = vkQWord then
    PQWord(ATarget)^ := UnsignedVal
  else
    WriteUnsignedInt(ATarget, AVal.OrdType, UnsignedVal);
  Result := True;
end;

function BindFloatValue(AVal: TMCPValueDesc; AJson: TJSONData;
  ATarget: Pointer; const APath: string; out AError: string): Boolean;
var
  FloatVal: Double;
begin
  if (AJson.JSONType <> jtNumber) or not IsFiniteNumber(AJson) then
    Exit(Mismatch(APath, 'a number', AError));
  FloatVal := AJson.AsFloat;
  case AVal.Kind of
    vkSingle:
      begin
        if (Abs(FloatVal) > MaxSingle) or
          IsNan(Single(FloatVal)) or IsInfinite(Single(FloatVal)) then
          Exit(Mismatch(APath, 'a finite Single number', AError));
        PSingle(ATarget)^ := Single(FloatVal);
      end;
    vkDouble:
      PDouble(ATarget)^ := FloatVal;
    vkExtended:
      PExtended(ATarget)^ := FloatVal;
  else
    Exit(Mismatch(APath, 'a number', AError));
  end;
  Result := True;
end;

function BindEnumValue(AVal: TMCPValueDesc; AJson: TJSONData;
  ATarget: Pointer; const APath: string; out AError: string): Boolean;
var
  Text: string;
  E: Integer;
begin
  if AJson.JSONType <> jtString then
    Exit(Mismatch(APath, 'a string', AError));
  Text := AJson.AsString;
  for E := 0 to High(AVal.EnumNames) do
    if AVal.EnumNames[E] = Text then
    begin
      WriteEnumOrd(ATarget, AVal.OrdType, AVal.EnumMin + E);
      Exit(True);
    end;
  Result := Mismatch(APath, 'a string from the declared enum values', AError);
end;

function BindRecordAt(AInfo: TMCPRecordInfo; AArguments: TJSONObject;
  AInstance: Pointer; const APrefix: string; out AError: string): Boolean; forward;

function BindValueAt(AVal: TMCPValueDesc; AJson: TJSONData;
  ATarget: Pointer; const APath: string; out AError: string): Boolean;
var
  I: Integer;
  Len: SizeInt;
  ArrPtr: PPointer;
  ElemPtr: PByte;
begin
  if AVal.IsOptionalWrapper then
  begin
    Result := BindValueAt(AVal.InnerDesc, AJson,
      PByte(ATarget) + AVal.ValueOffset, APath, AError);
    if Result then
      PBoolean(PByte(ATarget) + AVal.HasValueOffset)^ := True;
    Exit;
  end;
  if AJson = nil then
    Exit(Mismatch(APath, ExpectedTypePhrase(AVal.Kind), AError));

  case AVal.Kind of
    vkAnsiString, vkShortString, vkUnicodeString, vkWideString:
      Result := BindStringValue(AVal, AJson, ATarget, APath, AError);
    vkSignedInt, vkInt64:
      Result := BindSignedValue(AVal, AJson, ATarget, APath, AError);
    vkUnsignedInt, vkQWord:
      Result := BindUnsignedValue(AVal, AJson, ATarget, APath, AError);
    vkSingle, vkDouble, vkExtended:
      Result := BindFloatValue(AVal, AJson, ATarget, APath, AError);
    vkBoolean:
      begin
        if AJson.JSONType <> jtBoolean then
          Exit(Mismatch(APath, 'a boolean', AError));
        PBoolean(ATarget)^ := AJson.AsBoolean;
        Result := True;
      end;
    vkEnum:
      Result := BindEnumValue(AVal, AJson, ATarget, APath, AError);
    vkDynArray:
      begin
        if AJson.JSONType <> jtArray then
          Exit(Mismatch(APath, 'an array', AError));
        ArrPtr := PPointer(ATarget);
        Len := AJson.Count;
        DynArraySetLength(ArrPtr^, AVal.TypeInfoPtr, 1, @Len);
        for I := 0 to AJson.Count - 1 do
        begin
          ElemPtr := PByte(ArrPtr^) + SizeInt(I) * AVal.ArrayElemSize;
          if not BindValueAt(AVal.ArrayElemDesc, AJson.Items[I], ElemPtr,
            Format('%s[%d]', [APath, I]), AError) then
            Exit(False);
        end;
        Result := True;
      end;
    vkRecord:
      begin
        if AJson.JSONType <> jtObject then
          Exit(Mismatch(APath, 'an object', AError));
        Result := BindRecordAt(AVal.RecordInfo, TJSONObject(AJson), ATarget,
          APath, AError);
      end;
  end;
end;

function HasDeclaredMember(AInfo: TMCPRecordInfo; const AKey: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AInfo.Fields) do
    if AInfo.Fields[I].JsonName = AKey then
      Exit(True);
  Result := False;
end;

function CheckStrictMembers(AInfo: TMCPRecordInfo; AArguments: TJSONObject;
  const APrefix: string; out AError: string): Boolean;
var
  I: Integer;
  KeyName: string;
begin
  if not AInfo.IsStrict then
    Exit(True);
  for I := 0 to AArguments.Count - 1 do
  begin
    KeyName := AArguments.Names[I];
    if not HasDeclaredMember(AInfo, KeyName) then
    begin
      AError := Format('Unexpected argument "%s"',
        [JoinPath(APrefix, KeyName)]);
      Exit(False);
    end;
  end;
  Result := True;
end;

function BindRecordAt(AInfo: TMCPRecordInfo; AArguments: TJSONObject;
  AInstance: Pointer; const APrefix: string; out AError: string): Boolean;
var
  I, Idx: Integer;
  FieldPath: string;
  FieldPtr: PByte;
begin
  Result := False;
  AError := '';
  if AArguments = nil then
  begin
    AError := 'Arguments must be a JSON object';
    Exit;
  end;
  if not CheckStrictMembers(AInfo, AArguments, APrefix, AError) then
    Exit;

  for I := 0 to High(AInfo.Fields) do
  begin
    FieldPath := JoinPath(APrefix, AInfo.Fields[I].JsonName);
    FieldPtr := PByte(AInstance) + AInfo.Fields[I].Offset;
    Idx := MCPMemberIndex(AArguments, AInfo.Fields[I].JsonName);
    if Idx < 0 then
    begin
      if AInfo.Fields[I].ValueDesc.IsOptionalWrapper then
        Continue
      else if AInfo.Fields[I].HasDefault then
        ApplyFieldDefault(AInfo.Fields[I], FieldPtr)
      else if AInfo.Fields[I].Required then
      begin
        AError := Format('Missing required argument "%s"', [FieldPath]);
        Exit(False);
      end;
      Continue;
    end;
    if not BindValueAt(AInfo.Fields[I].ValueDesc, AArguments.Items[Idx],
      FieldPtr, FieldPath, AError) then
      Exit(False);
  end;
  Result := True;
end;

// The owner is a local, initialized TArgs in Handle. On any exit the
// compiler finalizes it, including partially populated arrays and records.
function TMCPTools.TBoundBase.Bind(AArguments: TJSONObject;
  AInstance: Pointer; out AError: string): Boolean;
var
  Root: TMCPValueDesc;
begin
  if (FInputDesc = nil) or (FInputDesc.FRoot = nil) then
  begin
    AError := 'Record descriptor is nil';
    Exit(False);
  end;
  Root := TMCPValueDesc(FInputDesc.FRoot);
  if (Root.Kind <> vkRecord) or (Root.RecordInfo = nil) then
  begin
    AError := 'Record binding requires a record descriptor';
    Exit(False);
  end;
  if (AInstance = nil) and (Root.RecordInfo.RecSize > 0) then
  begin
    AError := 'Target record pointer is nil';
    Exit(False);
  end;
  Result := BindRecordAt(Root.RecordInfo, AArguments, AInstance, '', AError);
  if Result and MCPHasNonFiniteNumber(AArguments) then
  begin
    AError := 'Argument contains a NaN or infinite number';
    Result := False;
  end;
end;

{ ───────── Serialization ───────── }

function SerializeValueNode(AVal: TMCPValueDesc;
  ASource: Pointer): TJSONData; forward;

function SerializeRecordObj(AInfo: TMCPRecordInfo;
  AInstance: Pointer): TJSONObject;
var
  I: Integer;
  FieldPtr: PByte;
  ValData: TJSONData;
begin
  Result := TJSONObject.Create;
  ValData := nil;
  try
    for I := 0 to High(AInfo.Fields) do
    begin
      FieldPtr := PByte(AInstance) + AInfo.Fields[I].Offset;
      if AInfo.Fields[I].ValueDesc.IsOptionalWrapper then
      begin
        if not PBoolean(FieldPtr + AInfo.Fields[I].ValueDesc.HasValueOffset)^ then
          Continue;
        ValData := SerializeValueNode(AInfo.Fields[I].ValueDesc.InnerDesc,
          FieldPtr + AInfo.Fields[I].ValueDesc.ValueOffset);
      end
      else
        ValData := SerializeValueNode(AInfo.Fields[I].ValueDesc, FieldPtr);
      Result.Add(AInfo.Fields[I].JsonName, ValData);
      ValData := nil;
    end;
  except
    ValData.Free;
    Result.Free;
    raise;
  end;
end;

function SerializeExtended(AValue: Extended): TJSONData;
begin
  if IsNan(AValue) or IsInfinite(AValue) or (Abs(AValue) > MaxDouble) then
    raise EMCPSchema.Create('Extended value is outside finite JSON Double range');
  Result := MCPWireNumber(Double(AValue));
end;

function SerializeArrayNode(AVal: TMCPValueDesc; ASource: Pointer): TJSONArray;
var
  Raw: Pointer;
  Count: SizeInt;
  I: Integer;
begin
  Raw := PPointer(ASource)^;
  Count := DynArraySize(Raw);
  Result := TJSONArray.Create;
  try
    for I := 0 to Count - 1 do
      Result.Add(SerializeValueNode(AVal.ArrayElemDesc,
        PByte(Raw) + SizeInt(I) * AVal.ArrayElemSize));
  except
    Result.Free;
    raise;
  end;
end;

function SerializeEnumNode(AVal: TMCPValueDesc; ASource: Pointer): TJSONData;
var
  OrdVal: Integer;
begin
  OrdVal := ReadEnumOrd(ASource, AVal.OrdType);
  if (OrdVal < AVal.EnumMin) or (OrdVal > AVal.EnumMax) then
    raise EMCPSchema.CreateFmt('Enum value %d is outside declared range [%d..%d]',
      [OrdVal, AVal.EnumMin, AVal.EnumMax]);
  Result := TJSONString.Create(AVal.EnumNames[OrdVal - AVal.EnumMin]);
end;

function SignedOutput(AVal: TMCPValueDesc; AValue: Int64): TJSONData;
begin
  if (AValue < AVal.MinSigned) or (AValue > AVal.MaxSigned) then
    raise EMCPSchema.Create('Integer result is outside the declared range');
  Result := TJSONInt64Number.Create(AValue);
end;

function UnsignedOutput(AVal: TMCPValueDesc; AValue: QWord): TJSONData;
begin
  if (AValue < AVal.MinUnsigned) or (AValue > AVal.MaxUnsigned) then
    raise EMCPSchema.Create('Unsigned result is outside the declared range');
  Result := UnsignedJsonNumber(AValue);
end;

function SerializeValueNode(AVal: TMCPValueDesc;
  ASource: Pointer): TJSONData;
begin
  case AVal.Kind of
    vkAnsiString:
      Result := TJSONString.Create(PAnsiString(ASource)^);
    vkShortString:
      Result := TJSONString.Create(ReadShortString(ASource));
    vkUnicodeString:
      Result := TJSONString.Create(UTF8Encode(PUnicodeString(ASource)^));
    vkWideString:
      Result := TJSONString.Create(UTF8Encode(PWideString(ASource)^));
    vkSignedInt:
      Result := SignedOutput(AVal, ReadSignedInt(ASource, AVal.OrdType));
    vkInt64:
      Result := SignedOutput(AVal, PInt64(ASource)^);
    vkUnsignedInt:
      Result := UnsignedOutput(AVal, ReadUnsignedInt(ASource, AVal.OrdType));
    vkQWord:
      Result := UnsignedOutput(AVal, PQWord(ASource)^);
    vkSingle:
      Result := MCPWireNumber(PSingle(ASource)^);
    vkDouble:
      Result := MCPWireNumber(PDouble(ASource)^);
    vkExtended:
      Result := SerializeExtended(PExtended(ASource)^);
    vkBoolean:
      Result := TJSONBoolean.Create(PBoolean(ASource)^);
    vkEnum:
      Result := SerializeEnumNode(AVal, ASource);
    vkDynArray:
      Result := SerializeArrayNode(AVal, ASource);
    vkRecord:
      Result := SerializeRecordObj(AVal.RecordInfo, ASource);
  end;
end;

function MCPSerializeValue(ADesc: TMCPRecordDesc;
  AInstance: Pointer): TJSONData;
var
  Root: TMCPValueDesc;
begin
  if (ADesc = nil) or (ADesc.FRoot = nil) then
    raise EMCPSchema.Create('Value descriptor is nil');
  Root := TMCPValueDesc(ADesc.FRoot);
  if (AInstance = nil) and
    ((Root.Kind <> vkRecord) or (Root.RecordInfo.RecSize > 0)) then
    raise EMCPSchema.Create('Source value pointer is nil');
  Result := SerializeValueNode(Root, AInstance);
end;

function TMCPTools.TBoundBase.Serialize(AInstance: Pointer): TJSONData;
begin
  Result := MCPSerializeValue(FOutputDesc, AInstance);
end;

class function TMCPTools.ValueJSON(ATypeInfo: PTypeInfo;
  AValue: Pointer): TJSONData;
var
  Desc: TMCPRecordDesc;
begin
  Desc := MCPCompileRecordDesc(ATypeInfo, False);
  try
    Result := MCPSerializeValue(Desc, AValue);
  finally
    Desc.Free;
  end;
end;

function MCPRecordResult<T>(const AText: string;
  const AValue: T): TMCPToolResult;
var
  Structured: TJSONData;
begin
  Structured := TMCPTools.ValueJSON(TypeInfo(T), @AValue);
  try
    Result := MCPStructuredResult(AText, Structured);
  except
    Structured.Free;
    raise;
  end;
end;

function MCPRecordResult<T>(const AValue: T): TMCPToolResult;
begin
  Result := MCPStructuredResult(TMCPTools.ValueJSON(TypeInfo(T), @AValue));
end;

{ ───────── Bound Tool Adapters & TMCPTools ───────── }

destructor TMCPTools.TBoundBase.Destroy;
begin
  FInputDesc.Free;
  FOutputDesc.Free;
  inherited Destroy;
end;

function TMCPTools.TBoundTyped<TArgs, TResult>.Handle(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Args: TArgs;
  Value: TResult;
  BindError: string;
  Structured: TJSONData;
begin
  Args := Default(TArgs);
  if not Bind(AArguments, @Args, BindError) then
    Exit(MCPErrorResult(BindError));
  if Assigned(FCtxHandler) then
    Value := FCtxHandler(Args, ACtx)
  else
    Value := FHandler(Args);
  Structured := Serialize(@Value);
  if Assigned(FSummarize) then
  try
    Result := MCPStructuredResult(FSummarize(Args, Value, ACtx), Structured);
  except
    Structured.Free;
    raise;
  end
  else
    Result := MCPStructuredResult(Structured);
end;

function TMCPTools.TBoundText<TArgs>.Handle(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Args: TArgs;
  BindError: string;
begin
  Args := Default(TArgs);
  if not Bind(AArguments, @Args, BindError) then
    Exit(MCPErrorResult(BindError));
  if Assigned(FCtxHandler) then
    Result := MCPTextResult(FCtxHandler(Args, ACtx))
  else
    Result := MCPTextResult(FHandler(Args));
end;

function TMCPTools.TBoundResult<TArgs>.Handle(AArguments: TJSONObject;
  const ACtx: TMCPRequestContext): TMCPToolResult;
var
  Args: TArgs;
  BindError: string;
begin
  Args := Default(TArgs);
  if not Bind(AArguments, @Args, BindError) then
    Exit(MCPErrorResult(BindError));
  if Assigned(FCtxHandler) then
    Result := FCtxHandler(Args, ACtx)
  else
    Result := FHandler(Args);
end;

function MCPTools(AServer: TMCPServer): TMCPTools;
begin
  if AServer = nil then
    raise EMCPServer.Create('MCPTools requires a non-nil TMCPServer');
  Result.FServer := AServer;
end;

function BuildToolDefinition(const AName, ADescription: string;
  AInputDesc, AOutputDesc: TMCPRecordDesc): TJSONObject;
var
  SubsetCheck, InSchema, OutSchema: TJSONObject;
  Violation: string;
begin
  SubsetCheck := nil;
  InSchema := nil;
  OutSchema := nil;
  Result := nil;
  try
    // Validate the non-strict subset view with the shared SDK checker so
    // strict registrations pass the exact same schema subset checks
    // before attaching additionalProperties:false to the advertised tree.
    SubsetCheck := BuildValueSchemaNode(TMCPValueDesc(AInputDesc.FRoot), False);
    Violation := MCPSchemaSubsetViolation(SubsetCheck, True);
    FreeAndNil(SubsetCheck);
    if Violation <> '' then
      raise EMCPSchema.CreateFmt('Derived inputSchema for tool "%s" %s',
        [AName, Violation]);

    InSchema := MCPBuildRecordSchema(AInputDesc);
    if AOutputDesc <> nil then
    begin
      OutSchema := MCPBuildRecordSchema(AOutputDesc);
      Violation := MCPSchemaSubsetViolation(OutSchema, False);
      if Violation <> '' then
        raise EMCPSchema.CreateFmt('Derived outputSchema for tool "%s" %s',
          [AName, Violation]);
    end;

    Result := TJSONObject.Create;
    Result.Add('name', AName);
    Result.Add('description', ADescription);
    Result.Add('inputSchema', InSchema);
    InSchema := nil;
    if OutSchema <> nil then
    begin
      Result.Add('outputSchema', OutSchema);
      OutSchema := nil;
    end;
  except
    SubsetCheck.Free;
    InSchema.Free;
    OutSchema.Free;
    Result.Free;
    raise;
  end;
end;

function TMCPTools.RegisterBound(const AName, ADescription: string;
  AInputType, AOutputType: PTypeInfo;
  AAdapter: TBoundBase): TMCPToolOptions;
var
  Def, DefToRegister: TJSONObject;
  AdapterToAdopt: TBoundBase;
  HasStrict: Boolean;
begin
  Def := nil;
  try
    if FServer = nil then
      raise EMCPServer.Create('TMCPTools requires a non-nil TMCPServer');
    AAdapter.FInputDesc := MCPCompileRecordDesc(AInputType, True);
    if AOutputType <> nil then
      AAdapter.FOutputDesc := MCPCompileRecordDesc(AOutputType, False);
    HasStrict := AAdapter.FInputDesc.FHasAnyStrict;
    Def := BuildToolDefinition(AName, ADescription,
      AAdapter.FInputDesc, AAdapter.FOutputDesc);
    // Transfer Def unconditionally before RegisterTool (which owns and
    // frees it even on failure).
    DefToRegister := Def;
    Def := nil;
    Result := FServer.RegisterTool(DefToRegister, AAdapter.Handle);
    // Adopt immediately after RegisterTool succeeds so the server owns
    // AAdapter whenever FTools holds AAdapter.Handle.
    AdapterToAdopt := AAdapter;
    AAdapter := nil;
    FServer.Adopt(AdapterToAdopt);
    // Strict input schemas emit additionalProperties:false, which the
    // shared raw subset validator rejects. Mark only strict registrations
    // .ApplicationValidated; the adapter enforces full input validation.
    if HasStrict then
      Result := Result.ApplicationValidated;
  except
    Def.Free;
    AAdapter.Free;
    raise;
  end;
end;

function TMCPTools.RegisterText<TArgs>(const AName, ADescription: string;
  AHandler: TMCPTypedTextHandler<TArgs>): TMCPToolOptions;
var
  Adapter: TBoundText<TArgs>;
begin
  if not Assigned(AHandler) then
    raise EMCPServer.CreateFmt('Tool "%s" requires a non-nil handler', [AName]);
  Adapter := TBoundText<TArgs>.Create;
  Adapter.FHandler := AHandler;
  Result := RegisterBound(AName, ADescription, TypeInfo(TArgs), nil, Adapter);
end;

function TMCPTools.RegisterText<TArgs>(const AName, ADescription: string;
  AHandler: TMCPTypedTextCtxHandler<TArgs>): TMCPToolOptions;
var
  Adapter: TBoundText<TArgs>;
begin
  if not Assigned(AHandler) then
    raise EMCPServer.CreateFmt('Tool "%s" requires a non-nil handler', [AName]);
  Adapter := TBoundText<TArgs>.Create;
  Adapter.FCtxHandler := AHandler;
  Result := RegisterBound(AName, ADescription, TypeInfo(TArgs), nil, Adapter);
end;

function TMCPTools.Register<TArgs, TResult>(const AName, ADescription: string;
  AHandler: TMCPTypedHandler<TArgs, TResult>;
  ASummarize: TMCPTypedSummary<TArgs, TResult>): TMCPToolOptions;
var
  Adapter: TBoundTyped<TArgs, TResult>;
begin
  if not Assigned(AHandler) then
    raise EMCPServer.CreateFmt('Tool "%s" requires a non-nil handler', [AName]);
  Adapter := TBoundTyped<TArgs, TResult>.Create;
  Adapter.FHandler := AHandler;
  Adapter.FSummarize := ASummarize;
  Result := RegisterBound(AName, ADescription,
    TypeInfo(TArgs), TypeInfo(TResult), Adapter);
end;

function TMCPTools.Register<TArgs, TResult>(const AName, ADescription: string;
  AHandler: TMCPTypedCtxHandler<TArgs, TResult>;
  ASummarize: TMCPTypedSummary<TArgs, TResult>): TMCPToolOptions;
var
  Adapter: TBoundTyped<TArgs, TResult>;
begin
  if not Assigned(AHandler) then
    raise EMCPServer.CreateFmt('Tool "%s" requires a non-nil handler', [AName]);
  Adapter := TBoundTyped<TArgs, TResult>.Create;
  Adapter.FCtxHandler := AHandler;
  Adapter.FSummarize := ASummarize;
  Result := RegisterBound(AName, ADescription,
    TypeInfo(TArgs), TypeInfo(TResult), Adapter);
end;

function TMCPTools.RegisterResult<TArgs>(const AName, ADescription: string;
  AHandler: TMCPTypedResultHandler<TArgs>): TMCPToolOptions;
var
  Adapter: TBoundResult<TArgs>;
begin
  if not Assigned(AHandler) then
    raise EMCPServer.CreateFmt('Tool "%s" requires a non-nil handler', [AName]);
  Adapter := TBoundResult<TArgs>.Create;
  Adapter.FHandler := AHandler;
  Result := RegisterBound(AName, ADescription, TypeInfo(TArgs), nil, Adapter);
end;

function TMCPTools.RegisterResult<TArgs>(const AName, ADescription: string;
  AHandler: TMCPTypedResultCtxHandler<TArgs>): TMCPToolOptions;
var
  Adapter: TBoundResult<TArgs>;
begin
  if not Assigned(AHandler) then
    raise EMCPServer.CreateFmt('Tool "%s" requires a non-nil handler', [AName]);
  Adapter := TBoundResult<TArgs>.Create;
  Adapter.FCtxHandler := AHandler;
  Result := RegisterBound(AName, ADescription, TypeInfo(TArgs), nil, Adapter);
end;

function TMCPTools.RegisterResult<TArgs, TResult>(
  const AName, ADescription: string;
  AHandler: TMCPTypedResultHandler<TArgs>): TMCPToolOptions;
var
  Adapter: TBoundResult<TArgs>;
begin
  if not Assigned(AHandler) then
    raise EMCPServer.CreateFmt('Tool "%s" requires a non-nil handler', [AName]);
  Adapter := TBoundResult<TArgs>.Create;
  Adapter.FHandler := AHandler;
  Result := RegisterBound(AName, ADescription,
    TypeInfo(TArgs), TypeInfo(TResult), Adapter);
end;

function TMCPTools.RegisterResult<TArgs, TResult>(
  const AName, ADescription: string;
  AHandler: TMCPTypedResultCtxHandler<TArgs>): TMCPToolOptions;
var
  Adapter: TBoundResult<TArgs>;
begin
  if not Assigned(AHandler) then
    raise EMCPServer.CreateFmt('Tool "%s" requires a non-nil handler', [AName]);
  Adapter := TBoundResult<TArgs>.Create;
  Adapter.FCtxHandler := AHandler;
  Result := RegisterBound(AName, ADescription,
    TypeInfo(TArgs), TypeInfo(TResult), Adapter);
end;

end.
