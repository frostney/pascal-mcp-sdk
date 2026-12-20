{ MCP.JSONRPC.Test — the JSON-RPC 2.0 profile MCP mandates: request /
  notification classification, the id rules (string or integer, never
  null), rejection of batches and non-object params, id preservation
  into error replies for malformed-but-parseable input, and the
  response builders (result / error shape, id cloning, null id for
  unreadable requests, single-line output with escaped newlines, and
  byte-exact UTF-8 without importing a transport). }

program MCP.JSONRPC.Test;

{$I MCP.inc}

uses
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  Classes,
  SysUtils,

  fpjson,
  MCP.JSONRPC,
  TestingPascalLibrary;

const
  UTF8_WORLD = #$E4#$B8#$96 + #$E7#$95#$8C;
  UTF8_PAYLOAD = 'h' + #$C3#$A9 + 'llo ' + UTF8_WORLD;
  UTF8_GRINNING_FACE = #$F0#$9F#$98#$80;

type
  TParseValid = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestRequestWithNumberId;
    procedure TestRequestWithStringId;
    procedure TestNotification;
    procedure TestParamsCaptured;
    procedure TestParamsAbsent;
  end;

  TParseInvalid = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestGarbage;
    procedure TestNonObject;
    procedure TestBatchRejected;
    procedure TestWrongVersion;
    procedure TestMissingMethod;
    procedure TestNullId;
    procedure TestFractionalId;
    procedure TestRoundedDecimals;
    procedure TestReplaceRoundedDecimal;
    procedure TestArrayParams;
    procedure TestIdPreservedOnInvalid;
    procedure TestInvalidNotificationShapeFlagged;
    procedure TestInvalidRequestShapeNotFlagged;
    procedure TestNullIdIsRequestShaped;
    procedure TestInvalidUTF8IsParseError;
    procedure TestUTF8FileNameRoundTrip;
  end;

  TUnicodeEscapeInput = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestAdjacentBMP;
    procedure TestAfterEscapedBackslash;
    procedure TestSurrogatePair;
    procedure TestHighHighLowMatchesFPJSON;
    procedure TestBMPBeforeSurrogatePair;
    procedure TestLoneSurrogate;
    procedure TestLowSurrogate;
    procedure TestASCII;
    procedure TestEscapedScalars;
    procedure TestEscapedMemberName;
    procedure TestDecodedKeyLength;
    procedure TestRawZero;
    procedure TestMixedRawAndEscaped;
    procedure TestMalformed;
  end;

  TCustomString = class(TJSONString)
  protected
    function GetAsJSON: TJSONStringType; override;
  end;

  TResponseBuilders = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestResultShape;
    procedure TestErrorShape;
    procedure TestErrorWithData;
    procedure TestNullIdWhenUnreadable;
    procedure TestOverflowingId;
    procedure TestSingleLineWithEscapedNewline;
    procedure TestUtf8Serialization;
    procedure TestNestedWireParity;
    procedure TestAlternateLayout;
  end;

{ ───────── helpers ───────── }

function ParseObj(const AJson: string): TJSONObject;
begin
  Result := TJSONObject(GetJSON(AJson));
end;

procedure ExpectParsedValue(const AWireValue, AExpected: string);
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","id":1,"method":"x","params":{"value":"' +
    AWireValue + '"}}');
  try
    Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkRequest));
    Expect<string>(Msg.Params.Get('value', '')).ToBe(AExpected);
  finally
    FreeJSONRPCMessage(Msg);
  end;
end;

{ ───────── valid input ───────── }

procedure TParseValid.TestRequestWithNumberId;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","id":7,"method":"tools/list"}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkRequest));
  Expect<string>(Msg.Method).ToBe('tools/list');
  Expect<Integer>(Msg.Id.AsInteger).ToBe(7);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseValid.TestRequestWithStringId;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","id":"discover-1","method":"server/discover"}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkRequest));
  Expect<string>(Msg.Id.AsString).ToBe('discover-1');
  FreeJSONRPCMessage(Msg);
end;

procedure TParseValid.TestNotification;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","method":"notifications/cancelled"}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkNotification));
  Expect<Boolean>(Msg.Id = nil).ToBe(True);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseValid.TestParamsCaptured;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","id":1,"method":"tools/call",' +
    '"params":{"name":"echo"}}');
  Expect<Boolean>(Msg.Params <> nil).ToBe(True);
  Expect<string>(Msg.Params.Get('name', '')).ToBe('echo');
  FreeJSONRPCMessage(Msg);
end;

procedure TParseValid.TestParamsAbsent;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1,"method":"x"}');
  Expect<Boolean>(Msg.Params = nil).ToBe(True);
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkRequest));
  FreeJSONRPCMessage(Msg);
end;

procedure TParseValid.SetupTests;
begin
  Test('request with number id', TestRequestWithNumberId);
  Test('request with string id', TestRequestWithStringId);
  Test('notification (no id)', TestNotification);
  Test('params object captured', TestParamsCaptured);
  Test('absent params stay nil', TestParamsAbsent);
end;

{ ───────── invalid input ───────── }

procedure TParseInvalid.TestGarbage;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage('this is not json');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_PARSE_ERROR);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestNonObject;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage('"just a string"');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_INVALID_REQUEST);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestBatchRejected;
var
  Msg: TJSONRPCMessage;
begin
  // The advertised revisions use single-message receive; arrays are invalid.
  Msg := ParseJSONRPCMessage(
    '[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_INVALID_REQUEST);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestWrongVersion;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage('{"jsonrpc":"1.0","id":1,"method":"x"}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_INVALID_REQUEST);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestMissingMethod;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestNullId;
var
  Msg: TJSONRPCMessage;
begin
  // MCP tightens JSON-RPC: the id MUST NOT be null.
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","id":null,"method":"tools/list"}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_INVALID_REQUEST);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestFractionalId;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":2.5,"method":"tools/call"}');
  try
    Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
    Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_INVALID_REQUEST);
  finally
    FreeJSONRPCMessage(Msg);
  end;
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":2e0,"method":"tools/call"}');
  try
    Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkRequest));
  finally
    FreeJSONRPCMessage(Msg);
  end;
end;

procedure TParseInvalid.TestRoundedDecimals;
var
  Data, CopyOfData: TJSONData;

  procedure CheckId(const ALiteral: string; AValid: Boolean);
  var
    Msg: TJSONRPCMessage;
  begin
    Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":' + ALiteral +
      ',"method":"tools/list"}');
    try
      Expect<Boolean>(Msg.Kind = jrkRequest).ToBe(AValid);
      if not AValid then
      begin
        Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_INVALID_REQUEST);
        Expect<string>(Msg.Id.AsJSON).ToBe(ALiteral);
      end;
    finally
      FreeJSONRPCMessage(Msg);
    end;
  end;

begin
  CheckId('1.00000000000000001', False);
  CheckId('9007199254740993.0', False);
  CheckId('-9007199254740993.0', False);
  CheckId('1e-500', False);
  CheckId('0e-500', True);
  CheckId('-0.000', True);
  CheckId('-0.00100E+3', True);
  CheckId('10.00e-1', True);
  CheckId('9.007199254740992e15', True);
  Data := MCPParseJSON('[1.0,{"v":1.00000000000000001},1.1,[1e-500]]');
  try
    CopyOfData := Data.Clone;
    try
      Expect<Boolean>(IsRequestId(CopyOfData.Items[0])).ToBe(True);
      Expect<Boolean>(IsRequestId(CopyOfData.Items[1].Items[0])).ToBe(False);
      Expect<string>(CopyOfData.Items[1].Items[0].AsJSON)
        .ToBe('1.00000000000000001');
      Expect<Boolean>(IsRequestId(CopyOfData.Items[2])).ToBe(False);
      Expect<string>(CopyOfData.Items[3].Items[0].AsJSON).ToBe('1e-500');
    finally
      CopyOfData.Free;
    end;
  finally
    Data.Free;
  end;
end;

procedure TParseInvalid.TestReplaceRoundedDecimal;
const
  NEAR_ONE = '1.00000000000000001';
var
  I: Integer;
  Data, CopyOfData: TJSONData;
begin
  // Setting a number replaces the original decimal, even when it
  // rounds to exactly the same Double or returns to it after an edit.
  for I := 0 to 9 do
  begin
    if I = 9 then
      Data := MCPParseJSON('1e-500')
    else
      Data := MCPParseJSON(NEAR_ONE);
    try
      case I of
        0: Data.AsFloat := 1;
        1: Data.AsInteger := 1;
        2: Data.AsInt64 := 1;
        3: Data.AsQWord := 1;
        4: Data.AsBoolean := True;
        5: Data.AsString := '1';
        6: Data.Value := 1;
        7: Data.AsUnicodeString := '1';
        8:
          begin
            Data.AsFloat := 2.5;
            Data.AsFloat := 1;
          end;
        9: Data.Clear;
      end;
      Expect<Boolean>(IsRequestId(Data)).ToBe(True);
      CopyOfData := Data.Clone;
      try
        Expect<Boolean>(IsRequestId(CopyOfData)).ToBe(True);
        Expect<Boolean>(CopyOfData.AsJSON <> NEAR_ONE).ToBe(True);
        Expect<Boolean>(CopyOfData.AsJSON <> '1e-500').ToBe(True);
      finally
        CopyOfData.Free;
      end;
    finally
      Data.Free;
    end;
  end;
end;

procedure TParseInvalid.TestArrayParams;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","id":1,"method":"x","params":[1,2]}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestIdPreservedOnInvalid;
var
  Msg: TJSONRPCMessage;
begin
  // A readable id survives validation failure so the error reply can
  // carry it (JSON-RPC 2.0 §5).
  Msg := ParseJSONRPCMessage('{"jsonrpc":"1.0","id":42,"method":"x"}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  Expect<Boolean>(Msg.Id <> nil).ToBe(True);
  Expect<Integer>(Msg.Id.AsInteger).ToBe(42);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestInvalidNotificationShapeFlagged;
var
  Msg: TJSONRPCMessage;
begin
  // Malformed but identifiably a notification (method, no id): callers
  // must be able to drop it instead of replying (MCP fire-and-forget).
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","method":"notifications/cancelled","params":[1]}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  Expect<Boolean>(Msg.NotificationShaped).ToBe(True);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestInvalidRequestShapeNotFlagged;
var
  Msg: TJSONRPCMessage;
begin
  // The same malformation with an id stays answerable with -32600.
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","id":9,"method":"tools/call","params":[1]}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  Expect<Boolean>(Msg.NotificationShaped).ToBe(False);
  FreeJSONRPCMessage(Msg);
end;

procedure TParseInvalid.TestNullIdIsRequestShaped;
var
  Msg: TJSONRPCMessage;
begin
  // An id member — even the forbidden null — makes the message
  // request-shaped: only the complete absence of id marks a
  // notification (JSON-RPC 2.0 §4.1).
  Msg := ParseJSONRPCMessage(
    '{"jsonrpc":"2.0","id":null,"method":"notifications/cancelled"}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
  Expect<Boolean>(Msg.NotificationShaped).ToBe(False);
  FreeJSONRPCMessage(Msg);
end;

// JSON-RPC messages MUST be UTF-8 on every transport, verified
// 2026-11-27 against
// https://modelcontextprotocol.io/specification/2026-07-28/basic/transports#messages:
// ill-formed input is a parse error, not text to echo.
procedure TParseInvalid.TestInvalidUTF8IsParseError;
const
  BAD: array[0..5] of string = (
    #$C3#$41,               // lead byte, then no continuation
    #$C0#$AF,               // overlong '/'
    #$ED#$A0#$80,           // UTF-16 surrogate D800
    #$F4#$90#$80#$80,       // past U+10FFFF
    #$80,                   // lone continuation byte
    #$FF);
var
  I: Integer;
  Msg: TJSONRPCMessage;
begin
  for I := Low(BAD) to High(BAD) do
  begin
    Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1,"method":"x",' +
      '"params":{"v":"a' + BAD[I] + 'b"}}');
    Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_PARSE_ERROR);
    FreeJSONRPCMessage(Msg);
  end;
  // Truncated at the very end of the input: the length check, not a
  // bad continuation byte, refuses it, at the lead byte's offset.
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1,"method":"x"}' + #$E4#$B8);
  Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_PARSE_ERROR);
  Expect<Boolean>(Pos('invalid UTF-8 at byte 38', Msg.ErrorMessage) > 0)
    .ToBe(True);
  FreeJSONRPCMessage(Msg);
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1,"method":"x",' +
    '"params":{"v":"' + UTF8_PAYLOAD + UTF8_GRINNING_FACE + #$F4#$8F#$BF#$BF +
    '"}}');
  Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkRequest));
  FreeJSONRPCMessage(Msg);
end;

// A UTF-8 file name reaches the OS as the same bytes (#102 review): the
// library pins the file-system code pages with the string one. CI runs
// this suite under LC_ALL=C too, where the locale's code page is ASCII.
procedure TParseInvalid.TestUTF8FileNameRoundTrip;
var
  Dir, Path: string;
  Handle: THandle;
  Found: TSearchRec;
begin
  Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) +
    'mcp-utf8-' + IntToStr(GetProcessID) + PathDelim;
  ForceDirectories(Dir);
  Path := Dir + 'Z' + #$C3#$BC + 'rich.conf';
  Handle := FileCreate(Path);
  Expect<Boolean>(Handle <> THandle(-1)).ToBe(True);
  FileClose(Handle);
  try
    Expect<Boolean>(FileExists(Path)).ToBe(True);
    {$IFDEF UNIX}
    // At the OS boundary the name is the UTF-8 bytes themselves, as
    // another process creating it would have written them.
    Expect<Integer>(FpAccess(PAnsiChar(RawByteString(Dir + 'Z' + #$C3#$BC +
      'rich.conf')), F_OK)).ToBe(0);
    {$ENDIF}
    Expect<Integer>(FindFirst(Dir + '*.conf', faAnyFile, Found)).ToBe(0);
    try
      Expect<string>(Found.Name).ToBe('Z' + #$C3#$BC + 'rich.conf');
    finally
      FindClose(Found);
    end;
  finally
    DeleteFile(Path);
    RemoveDir(Dir);
  end;
end;

procedure TParseInvalid.SetupTests;
begin
  Test('unparseable input → -32700', TestGarbage);
  Test('non-object → -32600', TestNonObject);
  Test('batch array → -32600 (advertised revisions are single-message)',
    TestBatchRejected);
  Test('jsonrpc ≠ "2.0" → -32600', TestWrongVersion);
  Test('missing method → -32600', TestMissingMethod);
  Test('null id → -32600 (MCP forbids null ids)', TestNullId);
  Test('fractional id → -32600; integral exponent accepted', TestFractionalId);
  Test('decimals that round to an integer stay distinct', TestRoundedDecimals);
  Test('assigning a number forgets its original token', TestReplaceRoundedDecimal);
  Test('array params → -32600', TestArrayParams);
  Test('readable id preserved on invalid message', TestIdPreservedOnInvalid);
  Test('invalid notification shape flagged for dropping',
    TestInvalidNotificationShapeFlagged);
  Test('invalid request shape stays answerable',
    TestInvalidRequestShapeNotFlagged);
  Test('null id counts as request-shaped', TestNullIdIsRequestShaped);
  Test('ill-formed UTF-8 → -32700; well-formed four-byte accepted',
    TestInvalidUTF8IsParseError);
  Test('a UTF-8 file name keeps its bytes on any locale',
    TestUTF8FileNameRoundTrip);
end;

{ ───────── Unicode escape input ───────── }

procedure TUnicodeEscapeInput.TestAdjacentBMP;
begin
  ExpectParsedValue('a\u4e16\u754cb', 'a' + UTF8_WORLD + 'b');
end;

procedure TUnicodeEscapeInput.TestAfterEscapedBackslash;
begin
  ExpectParsedValue('C:\\u4e16', 'C:\u4e16');
end;

procedure TUnicodeEscapeInput.TestSurrogatePair;
begin
  ExpectParsedValue('\ud83d\ude00', UTF8_GRINNING_FACE);
end;

// https://modelcontextprotocol.io/specification/2026-07-28/basic/transports#messages
// Follow fpjson when it returns valid UTF-8. Some versions drop an
// unpaired surrogate, some reject it and others emit invalid UTF-8.
procedure ExpectSurrogateHandling(const AEscaped: string);
var
  Baseline: TJSONObject;
  Msg: TJSONRPCMessage;
  Value: TJSONData;
begin
  try
    Baseline := ParseObj('{"value":"' + AEscaped + '"}');
  except
    on EParserError do
      Baseline := nil;
  end;
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1,"method":"x",' +
    '"params":{"value":"' + AEscaped + '"}}');
  try
    if (Baseline <> nil) and
      (InvalidUTF8Offset(Baseline.Get('value', '')) = 0) then
    begin
      // A string member, so a parser that dropped it or nulled it
      // would not pass for fpjson's empty string.
      Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkRequest));
      Value := Msg.Params.Find('value', jtString);
      Expect<Boolean>(Value <> nil).ToBe(True);
      if Value <> nil then
        Expect<string>(Value.AsString).ToBe(Baseline.Get('value', ''));
    end
    else
    begin
      Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
      Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_PARSE_ERROR);
    end;
  finally
    FreeJSONRPCMessage(Msg);
    Baseline.Free;
  end;
end;

procedure TUnicodeEscapeInput.TestHighHighLowMatchesFPJSON;
begin
  ExpectSurrogateHandling('\ud83d\ud83d\ude00');
end;

procedure TUnicodeEscapeInput.TestBMPBeforeSurrogatePair;
begin
  ExpectParsedValue('\u4e16\ud83d\ude00', #$E4#$B8#$96 +
    UTF8_GRINNING_FACE);
end;

procedure TUnicodeEscapeInput.TestLoneSurrogate;
begin
  ExpectSurrogateHandling('x\ud83dy');
end;

procedure TUnicodeEscapeInput.TestLowSurrogate;
var
  Msg: TJSONRPCMessage;
begin
  ExpectSurrogateHandling('x\udc00y');
  ExpectParsedValue('x\\udc00y', 'x\udc00y');
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1,"method":"x",' +
    '"params":{"x\uDC00y":1}}');
  try
    if Msg.Kind = jrkRequest then
      Expect<string>(Msg.Params.Names[0]).ToBe('xy')
    else
      Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_PARSE_ERROR);
  finally
    FreeJSONRPCMessage(Msg);
  end;
end;

procedure TUnicodeEscapeInput.TestASCII;
begin
  ExpectParsedValue('a\u0022b', 'a"b');
end;

procedure TUnicodeEscapeInput.TestEscapedScalars;
var
  Code: Integer;
begin
  ExpectParsedValue('a\u0031\ud83d\ude00b', 'a1' + UTF8_GRINNING_FACE + 'b');
  ExpectParsedValue('a\u0000\u0000b', 'a' + #0#0 + 'b');
  ExpectParsedValue('a\\u0000b', 'a\u0000b');
  ExpectParsedValue('\u005cu0000\u0022', '\u0000"');
  ExpectParsedValue('\b\t\n\f\r\u0000', #8#9#10#12#13#0);
  for Code := 0 to 127 do
    ExpectParsedValue('\u' + IntToHex(Code, 4) + '\ud83d\ude00',
      Chr(Code) + UTF8_GRINNING_FACE);
end;

procedure TUnicodeEscapeInput.TestEscapedMemberName;
var
  Data: TJSONData;
begin
  Data := MCPParseJSON('{"a\u0000b":"\u0001\u0000","a\\u0000b":"literal"}');
  try
    Expect<string>(TJSONObject(Data).Names[0]).ToBe('a' + #0 + 'b');
    Expect<string>(TJSONObject(Data).Get('a' + #0 + 'b', '')).ToBe(#1#0);
    Expect<string>(TJSONObject(Data).Get('a\u0000b', '')).ToBe('literal');
    Expect<Boolean>(Pos('"a\u0000b" : "\u0001\u0000"', Data.AsJSON) > 0)
      .ToBe(True);
  finally
    Data.Free;
  end;
end;

procedure TUnicodeEscapeInput.TestDecodedKeyLength;
const
  {$IF FPC_FULLVERSION < 30204}
  LongKeysSupported = False;
  {$ELSE}
  LongKeysSupported = True;
  {$ENDIF}

  procedure CheckKey(const AKey, ADecoded: string; ASupported: Boolean);
  var
    Msg: TJSONRPCMessage;
  begin
    Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1,"method":"x",' +
      '"params":{"' + AKey + '":7}}');
    try
      if ASupported then
      begin
        Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkRequest));
        Expect<string>(Msg.Params.Names[0]).ToBe(ADecoded);
      end
      else
        Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_PARSE_ERROR);
    finally
      FreeJSONRPCMessage(Msg);
    end;
  end;

var
  Prefix: string;
begin
  Prefix := StringOfChar('x', 253);
  CheckKey(Prefix + '\u00e9', Prefix + #$C3#$A9, True);
  CheckKey(Prefix + 'x\u00e9', Prefix + 'x' + #$C3#$A9, LongKeysSupported);
  CheckKey(Prefix + 'xxx', Prefix + 'xxx', LongKeysSupported);
end;

procedure TUnicodeEscapeInput.TestRawZero;
var
  Msg: TJSONRPCMessage;
begin
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1,"method":"x"}' +
    #0 + 'extra');
  try
    Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_PARSE_ERROR);
  finally
    FreeJSONRPCMessage(Msg);
  end;
end;

procedure TUnicodeEscapeInput.TestMixedRawAndEscaped;
begin
  ExpectParsedValue(#$E4#$B8#$96 + '\u754c', UTF8_WORLD);
end;

procedure TUnicodeEscapeInput.TestMalformed;

  procedure CheckMalformed(const AValue: string);
  var
    Msg: TJSONRPCMessage;
  begin
    Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1,"method":"x",' +
      '"params":{"value":"' + AValue + '"}}');
    try
      Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
      Expect<Integer>(Msg.ErrorCode).ToBe(JSONRPC_PARSE_ERROR);
    finally
      FreeJSONRPCMessage(Msg);
    end;
  end;

begin
  CheckMalformed('\u4g16');
  CheckMalformed('\u12\u00334');
  CheckMalformed('\u12');
end;

procedure TUnicodeEscapeInput.SetupTests;
begin
  Test('adjacent non-ASCII BMP escapes decode to exact UTF-8',
    TestAdjacentBMP);
  Test('escape after escaped backslash stays literal',
    TestAfterEscapedBackslash);
  Test('surrogate pair round-trips as four-byte UTF-8 via fpjson',
    TestSurrogatePair);
  Test('high-high-low run follows the fpjson it is built with',
    TestHighHighLowMatchesFPJSON);
  Test('non-surrogate BMP before surrogate pair stays correct',
    TestBMPBeforeSurrogatePair);
  Test('lone surrogate keeps fpjson behavior', TestLoneSurrogate);
  Test('a low surrogate cannot produce invalid UTF-8 in a key or value',
    TestLowSurrogate);
  Test('escaped quote is data', TestASCII);
  Test('all ASCII escapes before a surrogate pair', TestEscapedScalars);
  Test('escaped zero in member names and values', TestEscapedMemberName);
  Test('member limits apply to decoded UTF-8 bytes', TestDecodedKeyLength);
  Test('a raw zero cannot hide trailing bytes', TestRawZero);
  Test('mixed raw and escaped non-ASCII input', TestMixedRawAndEscaped);
  Test('malformed Unicode escape stays a parse error', TestMalformed);
end;

{ ───────── response builders ───────── }

procedure TResponseBuilders.TestResultShape;
var
  Id: TJSONData;
  Payload, Response: TJSONObject;
begin
  Id := TJSONIntegerNumber.Create(3);
  Payload := TJSONObject.Create;
  Payload.Add('ok', True);
  Response := ParseObj(BuildResultResponse(Id, Payload));
  Expect<string>(Response.Get('jsonrpc', '')).ToBe('2.0');
  Expect<Integer>(Response.Get('id', 0)).ToBe(3);
  Expect<Boolean>(TJSONObject(Response.Find('result')).Get('ok', False))
    .ToBe(True);
  Response.Free;
  Id.Free;
end;

procedure TResponseBuilders.TestErrorShape;
var
  Id: TJSONData;
  Response, ErrorObj: TJSONObject;
begin
  Id := TJSONString.Create('r-1');
  Response := ParseObj(BuildErrorResponse(Id, JSONRPC_METHOD_NOT_FOUND,
    'Method not found'));
  Expect<string>(Response.Get('id', '')).ToBe('r-1');
  ErrorObj := TJSONObject(Response.Find('error'));
  Expect<Integer>(ErrorObj.Get('code', 0)).ToBe(JSONRPC_METHOD_NOT_FOUND);
  Expect<string>(ErrorObj.Get('message', '')).ToBe('Method not found');
  Response.Free;
  Id.Free;
end;

procedure TResponseBuilders.TestErrorWithData;
var
  Data, Response: TJSONObject;
begin
  Data := TJSONObject.Create;
  Data.Add('requested', '1900-01-01');
  Response := ParseObj(BuildErrorResponse(nil,
    MCP_ERROR_UNSUPPORTED_PROTOCOL_VERSION, 'Unsupported', Data));
  Expect<string>(
    TJSONObject(Response.FindPath('error.data')).Get('requested', ''))
    .ToBe('1900-01-01');
  Response.Free;
end;

procedure TResponseBuilders.TestNullIdWhenUnreadable;
var
  Response: TJSONObject;
begin
  Response := ParseObj(BuildErrorResponse(nil, JSONRPC_PARSE_ERROR, 'Parse'));
  Expect<Integer>(Ord(Response.Find('id').JSONType)).ToBe(Ord(jtNull));
  Response.Free;
end;

procedure TResponseBuilders.TestOverflowingId;
var
  Msg: TJSONRPCMessage;
  Reply: TJSONObject;
begin
  // Some fpjson versions parse this JSON number as positive infinity.
  // It must never turn into a bare +Inf token in the error response.
  Msg := ParseJSONRPCMessage('{"jsonrpc":"2.0","id":1e500,"method":"tools/list"}');
  try
    Expect<Integer>(Ord(Msg.Kind)).ToBe(Ord(jrkInvalid));
    Reply := ParseObj(BuildErrorResponse(Msg.Id, Msg.ErrorCode, Msg.ErrorMessage));
    try
      Expect<Integer>(Ord(Reply.Find('id').JSONType)).ToBe(Ord(jtNull));
    finally
      Reply.Free;
    end;
  finally
    FreeJSONRPCMessage(Msg);
  end;
end;

procedure TResponseBuilders.TestSingleLineWithEscapedNewline;
var
  Payload: TJSONObject;
  Line: string;
begin
  // The stdio framing invariant: embedded newlines must leave the
  // serializer escaped, never literal.
  Payload := TJSONObject.Create;
  Payload.Add('text', 'line one'#10'line two');
  Line := BuildResultResponse(nil, Payload);
  Expect<Integer>(Pos(#10, Line)).ToBe(0);
  Expect<Boolean>(Pos('\n', Line) > 0).ToBe(True);
end;

procedure TResponseBuilders.TestUtf8Serialization;
var
  Payload: TJSONObject;
  Line: string;
begin
  Payload := ParseObj('{"text":"' + UTF8_PAYLOAD + '"}');
  Line := BuildResultResponse(nil, Payload);
  Expect<string>(Line).ToBe('{ "jsonrpc" : "2.0", "id" : null, ' +
    '"result" : { "text" : "' + UTF8_PAYLOAD + '" } }');
end;

function TCustomString.GetAsJSON: TJSONStringType;
begin
  Result := '"custom representation"';
end;

procedure TResponseBuilders.TestNestedWireParity;
var
  Obj: TJSONObject;
  Arr: TJSONArray;
  I: Integer;
  Text: string;
begin
  Obj := TJSONObject.Create;
  try
    Arr := TJSONArray.Create;
    Obj.Add(UTF8_WORLD + '"\'#9, Arr);
    Arr.Add(TJSONObject.Create);
    Arr.Add(TJSONArray.Create);
    Arr.Add(TJSONData(nil));
    Arr.Add(TCustomString.Create(TJSONStringType('stored text')));
    Arr.Add(True);
    Arr.Add(High(QWord));
    Arr.Add(-1.25);
    Text := '';
    for I := 0 to 31 do
      Text := Text + AnsiChar(I);
    Arr.Add(Text + '"/\' + UTF8_GRINNING_FACE);
    Arr.Add(StringOfChar('A', 128 * 1024) + '/w==');
    for I := 1 to 1024 do
      Arr.Add(UTF8_PAYLOAD);
    Expect<string>(SerializeCompact(Obj)).ToBe(Obj.AsJSON);
    Expect<string>(SerializeCompact(Arr)).ToBe(Arr.AsJSON);
  finally
    Obj.Free;
  end;
end;

procedure TResponseBuilders.TestAlternateLayout;
var
  Obj: TJSONObject;
  Compressed, Unquoted, Strict: Boolean;
begin
  Compressed := TJSONData.CompressedJSON;
  Unquoted := TJSONObject.UnquotedMemberNames;
  Strict := TJSONString.StrictEscaping;
  Obj := TJSONObject.Create;
  try
    Obj.Add('path/key', 'foo/bar');
    TJSONString.StrictEscaping := True;
    Expect<string>(SerializeCompact(Obj)).ToBe(Obj.AsJSON);
    TJSONString.StrictEscaping := False;
    TJSONData.CompressedJSON := True;
    Expect<string>(SerializeCompact(Obj)).ToBe(Obj.AsJSON);
    TJSONData.CompressedJSON := False;
    TJSONObject.UnquotedMemberNames := True;
    Expect<string>(SerializeCompact(Obj)).ToBe(Obj.AsJSON);
  finally
    TJSONData.CompressedJSON := Compressed;
    TJSONObject.UnquotedMemberNames := Unquoted;
    TJSONString.StrictEscaping := Strict;
    Obj.Free;
  end;
end;

procedure TResponseBuilders.SetupTests;
begin
  Test('result response shape', TestResultShape);
  Test('error response shape', TestErrorShape);
  Test('error data payload carried', TestErrorWithData);
  Test('nil id serializes as JSON null', TestNullIdWhenUnreadable);
  Test('overflowing id stays valid JSON', TestOverflowingId);
  Test('single line, newlines escaped', TestSingleLineWithEscapedNewline);
  Test('non-ASCII serializes as byte-exact UTF-8', TestUtf8Serialization);
  Test('large nested replies match fpjson byte for byte', TestNestedWireParity);
  Test('fpjson formatting switches are preserved', TestAlternateLayout);
end;

begin
  TestRunnerProgram.AddSuite(TParseValid.Create('JSONRPC: valid input'));
  TestRunnerProgram.AddSuite(TParseInvalid.Create('JSONRPC: invalid input'));
  TestRunnerProgram.AddSuite(
    TUnicodeEscapeInput.Create('JSONRPC: Unicode escape input'));
  TestRunnerProgram.AddSuite(
    TResponseBuilders.Create('JSONRPC: response builders'));
  TestRunnerProgram.Run;
end.
