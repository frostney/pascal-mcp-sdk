{ MCP.RequestState.Test — the sealing envelope on its own: canonical
  JSON, the token shape, and each verification failure with the reason
  it reports (MCP.Server.Test covers the same paths through dispatch). }

program MCP.RequestState.Test;

{$I MCP.inc}

uses
  SysUtils,

  fpjson,
  jsonparser,
  MCP.JSONRPC,
  MCP.RequestState,
  TestingPascalLibrary;

const
  KEY_A = 'key-a-0123456789-0123456789-0123456789';
  KEY_B = 'key-b-0123456789-0123456789-0123456789';

type
  TCanonical = class(TTestSuite)
  public
    procedure SetupTests; override;
    procedure TestSortsMembersRecursively;
    procedure TestScalarsAndArrays;
    procedure TestUTF8IndependentOfCodePage;
    procedure TestEqualNumbersSpellAlike;
  end;

  TSealing = class(TTestSuite)
  private
    FSealer: TMCPRequestStateSealer;
    FArguments: TJSONObject;
    function Reason(const AMethod, ATarget: string; AArguments: TJSONObject;
      const AToken: string): string;
  protected
    procedure BeforeEach; override;
    procedure AfterEach; override;
  public
    procedure SetupTests; override;
    procedure TestTokenShape;
    procedure TestRoundTrip;
    procedure TestDecimalArguments;
    procedure TestReasons;
    procedure TestOtherKeyRejected;
    procedure TestExpired;
    procedure TestNoKeysRefused;
  end;

function ParseObject(const AJson: string): TJSONObject;
begin
  Result := TJSONObject(MCPParseJSON(AJson));
end;

// The bytes of AText as hex, so a comparison involves no code page.
function Hex(const AText: RawByteString): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(AText) do
    Result := Result + IntToHex(Ord(AText[I]), 2);
end;

function Canonical(const AJson: string): string;
var
  Data: TJSONData;
begin
  Data := MCPParseJSON(AJson);
  try
    Result := CanonicalJSON(Data);
  finally
    Data.Free;
  end;
end;

procedure TCanonical.TestSortsMembersRecursively;
begin
  Expect<string>(Canonical('{"b":1,"a":{"z":true,"y":null}}'))
    .ToBe('{"a":{"y":null,"z":true},"b":1}');
  // Byte order: uppercase sorts before lowercase.
  Expect<string>(Canonical('{"b":1,"B":2,"a":3}'))
    .ToBe('{"B":2,"a":3,"b":1}');
end;

procedure TCanonical.TestScalarsAndArrays;
begin
  Expect<string>(Canonical('[3,"x",[{"b":0,"a":0}],false]'))
    .ToBe('[3,"x",[{"a":0,"b":0}],false]');
  Expect<string>(Canonical('{"q":"a\"b"}')).ToBe('{"q":"a\"b"}');
end;

// Replicas on different locales must digest equal arguments equally
// (#89 review): the canonical form is UTF-8 bytes on any code page.
procedure TCanonical.TestUTF8IndependentOfCodePage;
var
  Data: TJSONData;
  Saved: TSystemCodePage;
  Utf8Host, AsciiHost: UTF8String;
begin
  // \u escapes keep the source ASCII; the parser stores UTF-8.
  Data := GetJSON('{"\u00c4":1,"city":"Z\u00fcrich"}');
  Saved := DefaultSystemCodePage;
  try
    DefaultSystemCodePage := CP_UTF8;
    Utf8Host := CanonicalJSON(Data);
    DefaultSystemCodePage := 20127; // US-ASCII, as under LC_ALL=C
    AsciiHost := CanonicalJSON(Data);
  finally
    DefaultSystemCodePage := Saved;
    Data.Free;
  end;
  Expect<string>(Hex(AsciiHost)).ToBe(Hex(Utf8Host));
  // "city" (0x63) sorts before "\u00c4" (0xC3 0x84) by bytes.
  Expect<string>(Hex(Utf8Host)).ToBe(Hex('{"city":"Z' + #$C3#$BC +
    'rich","' + #$C3#$84 + '":1}'));
end;

// A client may respell an equal number between rounds (#89 review).
procedure TCanonical.TestEqualNumbersSpellAlike;
begin
  Expect<string>(Canonical('[1.0,2e0,-0.0,1e16,1.5,1e21]'))
    .ToBe('[1,2,0,10000000000000000,1.5,1e+21]');
  Expect<string>(Canonical('[18446744073709549568.0,18446744073709551615]'))
    .ToBe('[18446744073709549568,18446744073709551615]');
  Expect<Boolean>(Canonical('{"n":2}') = Canonical('{"n":2.5}')).ToBe(False);
  Expect<Boolean>(Canonical('1.00000000000000001') = Canonical('1')).ToBe(False);
  Expect<string>(Canonical('1.0000000000000000100'))
    .ToBe(Canonical('100000000000000001e-17'));
  Expect<Boolean>(Canonical('1e-500') = Canonical('0')).ToBe(False);
  Expect<string>(Canonical('1e-500')).ToBe(Canonical('10e-501'));
end;

procedure TCanonical.SetupTests;
begin
  Test('object members sorted by name at every depth',
    TestSortsMembersRecursively);
  Test('arrays keep their order; scalars and escapes as JSON',
    TestScalarsAndArrays);
  Test('UTF-8 bytes on any system code page', TestUTF8IndependentOfCodePage);
  Test('equal numbers spell alike; different ones do not',
    TestEqualNumbersSpellAlike);
end;

procedure TSealing.BeforeEach;
begin
  FSealer := TMCPRequestStateSealer.Create('srv', [KEY_A], 60000);
  FArguments := ParseObject('{"n":1}');
end;

procedure TSealing.AfterEach;
begin
  FArguments.Free;
  FSealer.Free;
end;

function TSealing.Reason(const AMethod, ATarget: string;
  AArguments: TJSONObject; const AToken: string): string;
var
  State: string;
begin
  if FSealer.Unseal(AMethod, ATarget, AArguments, AToken, State, Result) then
    Result := 'accepted:' + State;
end;

procedure TSealing.TestTokenShape;
var
  Token: string;
begin
  Token := FSealer.Seal('tools/call', 't', FArguments, 'secret-ish');
  Expect<Boolean>(Pos('v1.', Token) = 1).ToBe(True);
  // Three dot-separated parts: version, envelope, tag.
  Expect<Integer>(Length(Token) - Length(StringReplace(Token, '.', '',
    [rfReplaceAll]))).ToBe(2);
end;

procedure TSealing.TestRoundTrip;
begin
  Expect<string>(Reason('tools/call', 't', FArguments,
    FSealer.Seal('tools/call', 't', FArguments, 'st-' + #$C3#$A9)))
    .ToBe('accepted:st-' + #$C3#$A9);
  Expect<string>(Reason('tools/call', 't', FArguments,
    FSealer.Seal('tools/call', 't', FArguments, 'a' + #0 + 'b')))
    .ToBe('accepted:a' + #0 + 'b');
end;

procedure TSealing.TestDecimalArguments;
var
  First, Equivalent: TJSONObject;
  Token: string;
begin
  First := ParseObject('{"n":1.00000000000000001}');
  try
    Token := FSealer.Seal('tools/call', 't', First, 'round');
    Equivalent := ParseObject('{"n":100000000000000001e-17}');
    try
      Expect<string>(Reason('tools/call', 't', Equivalent, Token))
        .ToBe('accepted:round');
    finally
      Equivalent.Free;
    end;
    Expect<string>(Reason('tools/call', 't', FArguments, Token))
      .ToBe('bound to other arguments');
  finally
    First.Free;
  end;
end;

procedure TSealing.TestReasons;
var
  Token: string;
  Other: TJSONObject;
begin
  Token := FSealer.Seal('tools/call', 't', FArguments, 's');
  Expect<string>(Reason('tools/call', 't', FArguments, 'plain'))
    .ToBe('malformed token');
  Expect<string>(Reason('tools/call', 't', FArguments, Token + 'x'))
    .ToBe('authentication tag does not verify');
  Expect<string>(Reason('prompts/get', 't', FArguments, Token))
    .ToBe('bound to another method');
  Expect<string>(Reason('tools/call', 'u', FArguments, Token))
    .ToBe('bound to another target');
  Other := ParseObject('{"n":2}');
  try
    Expect<string>(Reason('tools/call', 't', Other, Token))
      .ToBe('bound to other arguments');
  finally
    Other.Free;
  end;
  // nil and {} are the same request: no arguments.
  Token := FSealer.Seal('tools/call', 't', nil, 's');
  Other := ParseObject('{}');
  try
    Expect<string>(Reason('tools/call', 't', Other, Token)).ToBe('accepted:s');
  finally
    Other.Free;
  end;
end;

procedure TSealing.TestOtherKeyRejected;
var
  Other: TMCPRequestStateSealer;
  Token, State, Why: string;
begin
  Token := FSealer.Seal('tools/call', 't', FArguments, 's');
  Other := TMCPRequestStateSealer.Create('srv', [KEY_B], 60000);
  try
    Expect<Boolean>(Other.Unseal('tools/call', 't', FArguments, Token,
      State, Why)).ToBe(False);
    Expect<string>(Why).ToBe('authentication tag does not verify');
  finally
    Other.Free;
  end;
end;

procedure TSealing.TestExpired;
var
  Short: TMCPRequestStateSealer;
  Token, State, Why: string;
begin
  Short := TMCPRequestStateSealer.Create('srv', [KEY_A], 1);
  try
    Token := Short.Seal('tools/call', 't', FArguments, 's');
    Sleep(20);
    Expect<Boolean>(Short.Unseal('tools/call', 't', FArguments, Token,
      State, Why)).ToBe(False);
    Expect<string>(Why).ToBe('expired');
    Expect<string>(State).ToBe('');
  finally
    Short.Free;
  end;
end;

procedure TSealing.TestNoKeysRefused;
var
  Raised: Boolean;
begin
  Raised := False;
  try
    TMCPRequestStateSealer.Create('srv', [], 60000).Free;
  except
    on E: Exception do
      Raised := True;
  end;
  Expect<Boolean>(Raised).ToBe(True);
end;

procedure TSealing.SetupTests;
begin
  Test('token is v1.<envelope>.<tag>', TestTokenShape);
  Test('round trip returns the state byte-exact', TestRoundTrip);
  Test('equivalent decimals round-trip without matching a rounded integer',
    TestDecimalArguments);
  Test('each binding failure reports its reason', TestReasons);
  Test('a token from another key does not verify', TestOtherKeyRejected);
  Test('an expired token reports expired and no state', TestExpired);
  Test('a sealer without keys cannot be built', TestNoKeysRefused);
end;

begin
  TestRunnerProgram.AddSuite(TCanonical.Create('RequestState: canonical JSON'));
  TestRunnerProgram.AddSuite(TSealing.Create('RequestState: sealing'));
  TestRunnerProgram.Run;
end.
