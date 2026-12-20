unit MCP.JSONRPC;

// JSON-RPC 2.0 message layer, restricted to the profile MCP mandates
// (spec revision 2026-07-28, "Base Protocol"): every accepted message
// is a single JSON object. The batch-requiring 2025-03-26 legacy
// revision is deliberately not advertised by this library. Request ids
// are strings or integers and MUST NOT be null, and params, when present,
// is an object. Wire framing (one message per line) belongs to the
// transport (MCP.Transport.Stdio); this unit only turns one line into a
// decoded message and result/error payloads back into single-line
// JSON. Batch requirement verified 2026-07-20:
// modelcontextprotocol.io/specification/2025-03-26/basic
//
// MCP transports carry UTF-8 JSON. This bottom serialization unit links
// the platform RTL widestring manager and pins the conversion code page
// to UTF-8 on every platform, so fpjson conversions preserve UTF-8 bytes
// for every consumer, including sans-I/O embeddings, under any locale
// (#102). All inputs share the same strict parser, including the
// workaround for adjacent escapes and U+0000 in FPC 3.2.2 (#26).
// UTF-8 transport requirement verified 2026-07-20:
// https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio
//
// Ownership: TJSONRPCMessage.Raw owns the whole parse tree; Id and
// Params are borrowed views into it. Free with FreeJSONRPCMessage.
// The Build* functions clone the id (so the message can be freed
// independently) and take ownership of the payload they are given.

{$I MCP.inc}

interface

uses
  {$IFDEF UNIX}
  cwstring,
  {$ENDIF}
  {$IFDEF WINDOWS}
  fpwidestring,
  {$ENDIF}
  SysUtils,

  fpjson,
  jsonparser,
  jsonscanner;

const
  JSONRPC_VERSION = '2.0';

  // JSON-RPC 2.0 standard error codes.
  JSONRPC_PARSE_ERROR      = -32700;
  JSONRPC_INVALID_REQUEST  = -32600;
  JSONRPC_METHOD_NOT_FOUND = -32601;
  JSONRPC_INVALID_PARAMS   = -32602;
  JSONRPC_INTERNAL_ERROR   = -32603;

  // MCP-reserved sub-range (-32020..-32099), defined by the spec.
  MCP_ERROR_HEADER_MISMATCH             = -32020;
  MCP_ERROR_MISSING_CLIENT_CAPABILITY   = -32021;
  MCP_ERROR_UNSUPPORTED_PROTOCOL_VERSION = -32022;

type
  TJSONRPCKind = (jrkInvalid, jrkRequest, jrkNotification);

  // A complete response and its JSON-RPC outcome for transports. An
  // application-defined error may have code zero. A tool's isError
  // content is a successful JSON-RPC result.
  TJSONRPCReply = record
    Line: string;
    IsError: Boolean;
    ErrorCode: Integer;
    // As with the line builders, the id is borrowed and the payload
    // (AResult or AData) is consumed.
    class function Success(AId: TJSONData;
      AResult: TJSONObject): TJSONRPCReply; static;
    class function Failure(AId: TJSONData; ACode: Integer;
      const AMessage: string; AData: TJSONData = nil): TJSONRPCReply; static;
  end;

  TJSONRPCMessage = record
    Kind: TJSONRPCKind;
    Method: string;
    Id: TJSONData;       // borrowed from Raw; nil for notifications and
                         // for invalid messages whose id was unreadable
    Params: TJSONObject; // borrowed from Raw; nil when absent
    Raw: TJSONData;      // owns the tree; nil when the line did not parse
    ErrorCode: Integer;  // set when Kind = jrkInvalid
    ErrorMessage: string;
    // True when the parsed object carries a method member and no id
    // member — identifiably a notification even when otherwise invalid.
    // JSON-RPC 2.0 §4.1 forbids replying to notifications, and MCP
    // treats malformed notifications as fire-and-forget no-ops, so
    // callers drop these instead of answering -32600. Verified
    // 2026-08-08 (Error Handling: "Invalid cancellation notifications
    // SHOULD be ignored ... Malformed notifications"):
    // https://modelcontextprotocol.io/specification/2026-07-28/basic/patterns/cancellation
    NotificationShaped: Boolean;
  end;

// Decode one line into a message. Never raises: malformed input comes
// back as Kind = jrkInvalid with the JSON-RPC error to reply with (a
// readable id is preserved so the reply can carry it).
function ParseJSONRPCMessage(const ALine: string): TJSONRPCMessage;

procedure FreeJSONRPCMessage(var AMessage: TJSONRPCMessage);

// Build a response line. AId is cloned (nil becomes JSON null, which
// JSON-RPC prescribes when the request id was unreadable); AResult /
// AData ownership transfers to the response.
function BuildResultResponse(AId: TJSONData; AResult: TJSONObject): string;
// Server-to-client notification line (no id). AParams owned; nil for
// parameter-less notifications.
function BuildNotification(const AMethod: string;
  AParams: TJSONObject): string;
function BuildErrorResponse(AId: TJSONData; ACode: Integer;
  const AMessage: string; AData: TJSONData = nil): string;

// Parses JSON text exactly as HandleMessage does: refuses text that is
// not UTF-8 and preserves escaped text in keys and values. Raises EJSONParser
// on malformed text; the result is the caller's. For code that builds
// requests for the core, such as MCP.Testing (#97 review).
function MCPParseJSON(const AText: string): TJSONData;

// Single-line serialization matching fpjson's AsJSON, which escapes embedded
// newlines (what keeps the stdio framing invariant) and, by default,
// puts spaces around ":" and after ",". AData stays the caller's. The
// name predates that wording; it is kept as public API.
function SerializeCompact(AData: TJSONData): string;

// One diagnostic line on stderr, for every library logger: written and
// flushed under one lock, so threads cannot splice lines. The line goes
// out as UTF-8 unless stderr is a Windows console, which keeps the code
// page the RTL chose for it; the file's code page is restored exactly
// afterwards, so a host's own writes are not affected (#102). I/O
// errors propagate.
procedure MCPWriteStderrLine(const AText: string);

// AValue is borrowed. MCP ids are strings or integers. An integral
// decimal counts within +-2^53 only when conversion preserves its value.
// Verified 2026-12-16:
// https://modelcontextprotocol.io/specification/2026-07-28/basic#requests
function IsRequestId(AValue: TJSONData): Boolean;

// Match by decoded value, with no conversion between strings and numbers.
// Invalid ids never match. Both arguments are borrowed.
function SameRequestId(ALeft, ARight: TJSONData): Boolean;

// The 1-based offset of the first byte of AText that is not
// well-formed UTF-8, 0 when all of it is (MCP.Skills serves such bytes
// as text, anything else as a blob).
function InvalidUTF8Offset(const AText: RawByteString): Integer;

implementation

uses
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}

  MCP.Numbers;

// A valid ASCII escape can still decode to invalid UTF-8. In particular,
// fpjson in 3.3.1+17 emits ED B0 80 for a lone \uDC00. Check strings
// before a key, id or argument can reach the server or its reply.
// https://modelcontextprotocol.io/specification/2026-07-28/basic/transports#messages
// (UTF-8 requirement verified 2026-12-16).
type
  TEscapeParser = class(TNumberParser)
  protected
    procedure KeyValue(const AKey: TJSONStringType); override;
    procedure StringValue(const AValue: TJSONStringType); override;
  end;

procedure CheckDecodedUTF8(const AText: TJSONStringType);
begin
  if InvalidUTF8Offset(AText) <> 0 then
    raise EJSONParser.Create('Unicode escape produced invalid UTF-8');
end;

procedure TEscapeParser.KeyValue(const AKey: TJSONStringType);
begin
  CheckDecodedUTF8(AKey);
  inherited KeyValue(AKey);
end;

procedure TEscapeParser.StringValue(const AValue: TJSONStringType);
begin
  CheckDecodedUTF8(AValue);
  inherited StringValue(AValue);
end;

{$IF FPC_FULLVERSION < 30204}
// The 3.2.2 scanner pairs any two adjacent Unicode escapes, even a
// digit followed by a high surrogate. It also uses zero for "nothing
// pending". Leave only surrogate runs for it, so it still decides how
// to handle malformed pairs. 3.2.4 handles both cases itself (#26).
type
  TControlParser = class(TEscapeParser)
  protected
    procedure KeyValue(const AKey: TJSONStringType); override;
    procedure StringValue(const AValue: TJSONStringType); override;
  end;

// U+0001 cannot occur literally in strict JSON. Encode *every* escaped
// control (including U+0001 itself) as that marker followed by one
// printable byte. Restore the original byte before fpjson inserts a
// member or checks for duplicate keys. No user string is reserved.
function RestoreControls(const AValue: TJSONStringType): TJSONStringType;
var
  I, J: Integer;
begin
  Result := AValue;
  I := Pos(#1, AValue);
  if I = 0 then
    Exit;
  J := I;
  while I <= Length(AValue) do
  begin
    if AValue[I] = #1 then
    begin
      Inc(I);
      if (I > Length(AValue)) or not (AValue[I] in ['0'..'O']) then
        raise EJSONParser.Create('Invalid control character');
      Result[J] := Chr(Ord(AValue[I]) - Ord('0'));
    end
    else
      Result[J] := AValue[I];
    Inc(I);
    Inc(J);
  end;
  SetLength(Result, J - 1);
end;

procedure TControlParser.KeyValue(const AKey: TJSONStringType);
var
  Key: TJSONStringType;
begin
  Key := RestoreControls(AKey);
  // FPC 3.2.2 stores object names in ShortStrings. Truncating the
  // decoded bytes can collapse distinct members or cut a UTF-8 sequence.
  if Length(Key) > 255 then
    raise EJSONParser.Create('JSON member name exceeds 255 bytes on FPC 3.2.2');
  inherited KeyValue(Key);
end;

procedure TControlParser.StringValue(const AValue: TJSONStringType);
begin
  inherited StringValue(RestoreControls(AValue));
end;

function HexDigitValue(AChar: Char): Integer;
begin
  case AChar of
    '0'..'9': Result := Ord(AChar) - Ord('0');
    'a'..'f': Result := Ord(AChar) - Ord('a') + 10;
    'A'..'F': Result := Ord(AChar) - Ord('A') + 10;
    else
      Result := -1;
  end;
end;

function TryReadCodeUnit(const ALine: string; AStart: Integer;
  out ACodeUnit: Cardinal): Boolean;
var
  Index, Value: Integer;
begin
  Result := False;
  if AStart + 3 > Length(ALine) then
    Exit;
  ACodeUnit := 0;
  for Index := AStart to AStart + 3 do
  begin
    Value := HexDigitValue(ALine[Index]);
    if Value < 0 then
      Exit;
    ACodeUnit := (ACodeUnit shl 4) or Cardinal(Value);
  end;
  Result := True;
end;

procedure AppendUTF8CodePoint(var AOutput: string; var AOutputIndex: Integer;
  ACodePoint: Cardinal);
begin
  if ACodePoint <= $7FF then
  begin
    Inc(AOutputIndex);
    AOutput[AOutputIndex] := Chr($C0 or (ACodePoint shr 6));
    Inc(AOutputIndex);
    AOutput[AOutputIndex] := Chr($80 or (ACodePoint and $3F));
  end
  else
  begin
    Inc(AOutputIndex);
    AOutput[AOutputIndex] := Chr($E0 or (ACodePoint shr 12));
    Inc(AOutputIndex);
    AOutput[AOutputIndex] := Chr($80 or ((ACodePoint shr 6) and $3F));
    Inc(AOutputIndex);
    AOutput[AOutputIndex] := Chr($80 or (ACodePoint and $3F));
  end;
end;

// Offsets in fpjson errors refer to the normalized line. Every six-byte
// escape becomes at most seven bytes, including its control marker.
function NormalizeEscapes(const ALine: string): string;
var
  CodeUnit: Cardinal;
  InString: Boolean;
  I, J: Integer;
begin
  SetLength(Result, Length(ALine) + Length(ALine) div 6);
  I := 1;
  J := 0;
  InString := False;
  while I <= Length(ALine) do
  begin
    if ALine[I] = '"' then
      InString := not InString
    else if InString and (ALine[I] = '\') and (I < Length(ALine)) then
    begin
      if (ALine[I + 1] = 'u') and not TryReadCodeUnit(ALine, I + 2, CodeUnit) then
        raise EJSONParser.Create('Invalid Unicode escape');
      if (ALine[I + 1] = 'u') and
        ((CodeUnit < $D800) or (CodeUnit > $DFFF)) then
      begin
        case CodeUnit of
          0..31:
            begin
              Move('\u0001'[1], Result[J + 1], 6);
              Inc(J, 7);
              Result[J] := Chr(Ord('0') + CodeUnit);
            end;
          32..127:
            begin
              if Chr(CodeUnit) in ['"', '\'] then
              begin
                Inc(J);
                Result[J] := '\';
              end;
              Inc(J);
              Result[J] := Chr(CodeUnit);
            end;
          else
            AppendUTF8CodePoint(Result, J, CodeUnit);
        end;
        Inc(I, 6);
        Continue;
      end;
      // Copy the escape introducer and its next character together.
      // Neither an escaped quote nor a literal \\u starts a token.
      Inc(J);
      Result[J] := ALine[I];
      Inc(I);
    end;
    Inc(J);
    Result[J] := ALine[I];
    Inc(I);
  end;
  SetLength(Result, J);
end;
{$ENDIF}

// The 1-based offset of the first byte that is not well-formed UTF-8
// (RFC 3629: no overlong forms, no surrogates, nothing past U+10FFFF),
// 0 when the whole text is.
function InvalidUTF8Offset(const AText: RawByteString): Integer;
var
  I, Need, K: Integer;
  B, Lo, Hi: Byte;
begin
  I := 1;
  while I <= Length(AText) do
  begin
    B := Byte(AText[I]);
    Lo := $80;
    Hi := $BF;
    case B of
      $00..$7F: Need := 0;
      $C2..$DF: Need := 1;
      $E0: begin Need := 2; Lo := $A0; end;
      $E1..$EC, $EE, $EF: Need := 2;
      $ED: begin Need := 2; Hi := $9F; end;
      $F0: begin Need := 3; Lo := $90; end;
      $F1..$F3: Need := 3;
      $F4: begin Need := 3; Hi := $8F; end;
    else
      Exit(I);
    end;
    if I + Need > Length(AText) then
      Exit(I);
    for K := 1 to Need do
    begin
      B := Byte(AText[I + K]);
      if (B < Lo) or (B > Hi) then
        Exit(I);
      Lo := $80;
      Hi := $BF;
    end;
    Inc(I, Need + 1);
  end;
  Result := 0;
end;

function MCPParseJSON(const AText: string): TJSONData;
var
  Parser: TNumberParser;
  Offset: Integer;
begin
  // JSON-RPC messages MUST be UTF-8 on every transport (verified
  // 2026-11-27 against
  // https://modelcontextprotocol.io/specification/2026-07-28/basic/transports#messages):
  // a line that is not is a parse error, never text to echo (#102).
  Offset := InvalidUTF8Offset(AText);
  if Offset > 0 then
    raise EJSONParser.CreateFmt('invalid UTF-8 at byte %d', [Offset]);
  if Pos(#0, AText) <> 0 then
    raise EJSONParser.Create('Unescaped zero byte in JSON');
  {$IF FPC_FULLVERSION < 30204}
  if Pos('\u', AText) > 0 then
    Parser := TControlParser.Create(NormalizeEscapes(AText), [joUTF8, joStrict])
  else
    Parser := TControlParser.Create(AText, [joUTF8, joStrict]);
  {$ELSE}
  if Pos('\u', AText) > 0 then
    Parser := TEscapeParser.Create(AText, [joUTF8, joStrict])
  else
    Parser := TNumberParser.Create(AText, [joUTF8, joStrict]);
  {$ENDIF}
  try
    Result := Parser.ParseNumbers;
  finally
    Parser.Free;
  end;
end;

function Invalid(var AMessage: TJSONRPCMessage; ACode: Integer;
  const AText: string): TJSONRPCMessage;
begin
  AMessage.Kind := jrkInvalid;
  AMessage.ErrorCode := ACode;
  AMessage.ErrorMessage := AText;
  Result := AMessage;
end;

function ParseJSONRPCMessage(const ALine: string): TJSONRPCMessage;
var
  Obj: TJSONObject;
  Version, IdData, MethodData, ParamsData: TJSONData;
begin
  Result := Default(TJSONRPCMessage);

  try
    Result.Raw := MCPParseJSON(ALine);
  except
    on E: Exception do
      Exit(Invalid(Result, JSONRPC_PARSE_ERROR, 'Parse error: ' + E.Message));
  end;

  if (Result.Raw = nil) or (Result.Raw.JSONType <> jtObject) then
    Exit(Invalid(Result, JSONRPC_INVALID_REQUEST,
      'Invalid request: expected a JSON object (MCP does not support batching)'));
  Obj := TJSONObject(Result.Raw);

  // Shape is classified before validation: once a message is
  // identifiably a notification (method present, id absent) it stays
  // one for reply-suppression purposes no matter which check fails.
  Result.NotificationShaped := (Obj.Find('method') <> nil) and
    (Obj.Find('id') = nil);

  // A readable id is captured before any validation so error replies
  // can echo it (JSON-RPC 2.0 §5).
  IdData := Obj.Find('id');
  if (IdData <> nil) and (IdData.JSONType in [jtString, jtNumber]) then
    Result.Id := IdData;

  Version := Obj.Find('jsonrpc');
  if (Version = nil) or (Version.JSONType <> jtString) or
     (Version.AsString <> JSONRPC_VERSION) then
    Exit(Invalid(Result, JSONRPC_INVALID_REQUEST,
      'Invalid request: jsonrpc must be "2.0"'));

  MethodData := Obj.Find('method');
  if (MethodData = nil) or (MethodData.JSONType <> jtString) then
    Exit(Invalid(Result, JSONRPC_INVALID_REQUEST,
      'Invalid request: method must be a string'));
  Result.Method := MethodData.AsString;

  if (IdData <> nil) and not IsRequestId(IdData) then
    Exit(Invalid(Result, JSONRPC_INVALID_REQUEST,
      'Invalid request: id must be a string or integer'));

  ParamsData := Obj.Find('params');
  if ParamsData <> nil then
  begin
    if ParamsData.JSONType <> jtObject then
      Exit(Invalid(Result, JSONRPC_INVALID_REQUEST,
        'Invalid request: params must be an object'));
    Result.Params := TJSONObject(ParamsData);
  end;

  if IdData = nil then
    Result.Kind := jrkNotification
  else
    Result.Kind := jrkRequest;
end;

procedure FreeJSONRPCMessage(var AMessage: TJSONRPCMessage);
begin
  FreeAndNil(AMessage.Raw);
  AMessage.Id := nil;
  AMessage.Params := nil;
  AMessage.Kind := jrkInvalid;
  AMessage.NotificationShaped := False;
end;

function CloneId(AId: TJSONData): TJSONData;
begin
  // A syntactically valid exponent can overflow Double. The id cannot
  // be represented in that case. fpjson would emit a bare +Inf or -Inf.
  if (AId = nil) or ((AId.JSONType = jtNumber) and not IsFiniteNumber(AId)) then
    Result := TJSONNull.Create
  else
    Result := AId.Clone;
end;

function BuildResultResponse(AId: TJSONData; AResult: TJSONObject): string;
var
  Response: TJSONObject;
begin
  Response := TJSONObject.Create;
  try
    Response.Add('jsonrpc', JSONRPC_VERSION);
    Response.Add('id', CloneId(AId));
    Response.Add('result', AResult);
    Result := SerializeCompact(Response);
  finally
    Response.Free;
  end;
end;

function BuildNotification(const AMethod: string;
  AParams: TJSONObject): string;
var
  Notification: TJSONObject;
begin
  Notification := TJSONObject.Create;
  try
    Notification.Add('jsonrpc', JSONRPC_VERSION);
    Notification.Add('method', AMethod);
    if AParams <> nil then
      Notification.Add('params', AParams);
    Result := SerializeCompact(Notification);
  finally
    Notification.Free;
  end;
end;

function BuildErrorResponse(AId: TJSONData; ACode: Integer;
  const AMessage: string; AData: TJSONData): string;
var
  Response, ErrorObj: TJSONObject;
begin
  Response := TJSONObject.Create;
  try
    Response.Add('jsonrpc', JSONRPC_VERSION);
    Response.Add('id', CloneId(AId));
    ErrorObj := TJSONObject.Create;
    ErrorObj.Add('code', ACode);
    ErrorObj.Add('message', AMessage);
    if AData <> nil then
      ErrorObj.Add('data', AData);
    Response.Add('error', ErrorObj);
    Result := SerializeCompact(Response);
  finally
    Response.Free;
  end;
end;

class function TJSONRPCReply.Success(AId: TJSONData;
  AResult: TJSONObject): TJSONRPCReply;
begin
  Result.IsError := False;
  Result.ErrorCode := 0;
  Result.Line := BuildResultResponse(AId, AResult);
end;

class function TJSONRPCReply.Failure(AId: TJSONData; ACode: Integer;
  const AMessage: string; AData: TJSONData): TJSONRPCReply;
begin
  Result.IsError := True;
  Result.ErrorCode := ACode;
  Result.Line := BuildErrorResponse(AId, ACode, AMessage, AData);
end;

// AsJSON builds a string at every level. A large image would be copied
// into a content block, then an array, a result and finally the envelope.
// Write standard containers to one buffer. Leave escaping, numeric
// formatting, custom JSON classes and non-default layouts to fpjson.
type
  TWireWriter = record
    Buffer: TJSONStringType;
    Used: SizeInt;
    procedure Append(const ABytes: TJSONStringType);
    procedure WriteValue(AValue: TJSONData);
  end;

procedure TWireWriter.Append(const ABytes: TJSONStringType);
var
  N, Required, Capacity: SizeInt;
begin
  N := Length(ABytes);
  if N = 0 then
    Exit;
  if N > High(SizeInt) - Used then
    raise ERangeError.Create('JSON output exceeds the string size limit');
  Required := Used + N;
  Capacity := Length(Buffer);
  if Required > Capacity then
  begin
    // Leave space for the closing fields after a large string. Grow
    // geometrically when many small values arrive instead.
    if Capacity <= High(SizeInt) div 2 then
      Capacity := Capacity * 2;
    if Required > Capacity then
    begin
      Capacity := Required;
      if Capacity <= High(SizeInt) - 512 then
        Inc(Capacity, 512);
    end;
    SetLength(Buffer, Capacity);
  end;
  Move(ABytes[1], Buffer[Used + 1], N);
  Used := Required;
end;

// Most strings, including every Base64 payload, need no escaping. A
// slash only needs escaping when fpjson's StrictEscaping is enabled.
function WireString(const AText: TJSONStringType): TJSONStringType;
var
  I: SizeInt;
begin
  for I := 1 to Length(AText) do
    if AText[I] in [#0..#31, '"', '\'] then
      Exit(StringToJSONString(AText));
  Result := AText;
end;

procedure TWireWriter.WriteValue(AValue: TJSONData);
var
  I: Integer;
  IsObject: Boolean;
begin
  if AValue = nil then
  begin
    Append('null');
    Exit;
  end;
  IsObject := AValue.ClassType = TJSONObject;
  if not IsObject and (AValue.ClassType <> TJSONArray) then
  begin
    if AValue.ClassType = TJSONString then
    begin
      Append('"');
      Append(WireString(AValue.AsString));
      Append('"');
    end
    else
      Append(AValue.AsJSON);
    Exit;
  end;
  if IsObject then
  begin
    if AValue.Count = 0 then
    begin
      Append('{}');
      Exit;
    end;
    Append('{ ');
  end
  else
    Append('[');
  for I := 0 to AValue.Count - 1 do
  begin
    if I > 0 then
      Append(', ');
    if IsObject then
    begin
      Append('"');
      Append(StringToJSONString(TJSONObject(AValue).Names[I]));
      Append('" : ');
    end;
    WriteValue(AValue.Items[I]);
  end;
  if IsObject then
    Append(' }')
  else
    Append(']');
end;

function SerializeCompact(AData: TJSONData): string;
var
  Writer: TWireWriter;
begin
  if TJSONData.CompressedJSON or TJSONObject.UnquotedMemberNames or
    TJSONString.StrictEscaping then
    Exit(AData.AsJSON);
  Writer.Used := 0;
  Writer.WriteValue(AData);
  SetLength(Writer.Buffer, Writer.Used);
  Result := Writer.Buffer;
end;

var
  StderrWriteLock: TRTLCriticalSection;

// True when the handle ErrOutput really writes to is a Windows console
// (GetConsoleMode succeeds only for one); never on other platforms.
function StderrIsConsole: Boolean;
{$IFDEF WINDOWS}
var
  Mode: DWORD;
{$ENDIF}
begin
  {$IFDEF WINDOWS}
  Result := GetConsoleMode(TextRec(ErrOutput).Handle, Mode);
  {$ELSE}
  Result := False;
  {$ENDIF}
end;

procedure MCPWriteStderrLine(const AText: string);
var
  Saved: TSystemCodePage;
begin
  System.EnterCriticalSection(StderrWriteLock);
  try
    // The raw field, not GetTextCodePage: SetTextCodePage would turn a
    // saved 0 into DefaultSystemCodePage.
    Saved := TextRec(ErrOutput).CodePage;
    try
      if not StderrIsConsole then
        SetTextCodePage(ErrOutput, CP_UTF8);
      Write(ErrOutput, AText, #10);
      Flush(ErrOutput);
    finally
      TextRec(ErrOutput).CodePage := Saved;
    end;
  finally
    System.LeaveCriticalSection(StderrWriteLock);
  end;
end;

function IsRequestId(AValue: TJSONData): Boolean;
begin
  Result := (AValue <> nil) and ((AValue.JSONType = jtString) or
    ((AValue.JSONType = jtNumber) and IsIntegralNumber(AValue)));
end;

function SameRequestId(ALeft, ARight: TJSONData): Boolean;
begin
  if not IsRequestId(ALeft) or not IsRequestId(ARight) or
    (ALeft.JSONType <> ARight.JSONType) then
    Exit(False);
  if ALeft.JSONType = jtString then
    Result := ALeft.AsString = ARight.AsString
  else
    Result := SameNumber(ALeft, ARight);
end;

// Every platform: strings are UTF-8 in a program built with this
// library, whatever the locale. On Unix cwstring would otherwise take
// the code page from the locale, and under a non-UTF-8 one (LC_ALL=C)
// each non-ASCII character would become '?' (#102). The file-system
// code pages follow, so a UTF-8 path (from the environment, say) still
// reaches the OS as the same bytes. This is what Lazarus's UTF-8 RTL
// mode (LazUTF8) sets too.
initialization
  SetMultiByteConversionCodePage(CP_UTF8);
  DefaultFileSystemCodePage := CP_UTF8;
  DefaultRTLFileSystemCodePage := CP_UTF8;
  InitCriticalSection(StderrWriteLock);

finalization
  DoneCriticalSection(StderrWriteLock);

end.
