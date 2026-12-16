unit MCP.Numbers;

// Exact JSON numbers shared by the wire profile and the schema subset.
// Callers pass borrowed jtNumber nodes. No integer is narrowed through
// a signed type or rounded through a double to compare two integers.

{$I MCP.inc}

interface

uses
  fpjson,
  jsonparser;

type
  // fpjson calls FloatValue after converting the decimal token to Double.
  // Retain only tokens which that conversion rounds to a different integer.
  // The parser is local to a single request. No global factory is changed.
  TNumberParser = class(TJSONParser)
  private
    FRounded: array of record
      Position: Integer;
      Token: TJSONStringType;
    end;
    FCount, FPosition: Integer;
  protected
    procedure FloatValue(const AValue: Double); override;
  public
    // Owns the parse until success. The caller owns the returned tree.
    function ParseNumbers: TJSONData;
  end;

// Integer nodes use the whole Int64 and QWord range. An integral float
// counts within +-2^53, where successive integers are distinguishable.
function IsIntegralNumber(AValue: TJSONData): Boolean;
function IsFiniteNumber(AValue: TJSONData): Boolean;
function SameNumber(A, B: TJSONData): Boolean;
// The canonical decimal for a token that rounded to another integer,
// or '' to use the ordinary integer or float representation.
function PreservedDecimal(AValue: TJSONData): string;
// Both operands must satisfy IsIntegralNumber.
function IntegerLess(A, B: TJSONData): Boolean;
function TrySignedInteger(AValue: TJSONData; out AResult: Int64): Boolean;
function TryUnsignedInteger(AValue: TJSONData; out AResult: QWord): Boolean;

implementation

uses
  Math,
  SysUtils;

type
  // This is still a number for ordinary floating-point properties. Its
  // rounded value must not become an integer id, enum or bound. Cloning
  // and re-encoding a request retain the original JSON number.
  TRoundedFloat = class(TJSONFloatNumber)
  private
    FToken: TJSONStringType;
  protected
    function GetAsJSON: TJSONStringType; override;
    procedure SetAsInt64(const AValue: Int64); override;
    procedure SetAsQWord(const AValue: QWord); override;
    procedure SetAsInteger(const AValue: Integer); override;
    procedure SetAsFloat(const AValue: TJSONFloat); override;
    procedure SetAsBoolean(const AValue: Boolean); override;
    procedure SetAsString(const AValue: TJSONStringType); override;
    procedure SetValue(const AValue: TJSONVariant); override;
  public
    constructor Create(AValue: Double; const AToken: TJSONStringType);
    procedure Clear; override;
    function Clone: TJSONData; override;
  end;

const
  // 2^53: past it a double no longer holds every integer, so a float
  // there cannot be told apart from its neighbours.
  MAX_EXACT_FLOAT_INTEGER = 9007199254740992.0;

// True for a finite double with no fractional part. Every double of
// magnitude 2^52 or more is integral, and Frac is not called on those:
// on AArch64 (FPC 3.2.2) it truncates through a 64-bit integer and
// raises an arithmetic overflow past 2^63.
function IsIntegralDouble(F: Double): Boolean;
begin
  if IsNan(F) or IsInfinite(F) then
    Exit(False);
  Result := (Abs(F) >= 4503599627370496.0) or (Frac(F) = 0);
end;

constructor TRoundedFloat.Create(AValue: Double; const AToken: TJSONStringType);
begin
  inherited Create(AValue);
  FToken := AToken;
end;

// fpjson writes its private field separately in each setter. Even a
// write of the same Double replaces the original decimal spelling.
procedure TRoundedFloat.SetAsInt64(const AValue: Int64);
begin
  FToken := '';
  inherited SetAsInt64(AValue);
end;

procedure TRoundedFloat.SetAsQWord(const AValue: QWord);
begin
  FToken := '';
  inherited SetAsQWord(AValue);
end;

procedure TRoundedFloat.SetAsInteger(const AValue: Integer);
begin
  FToken := '';
  inherited SetAsInteger(AValue);
end;

procedure TRoundedFloat.SetAsFloat(const AValue: TJSONFloat);
begin
  FToken := '';
  inherited SetAsFloat(AValue);
end;

procedure TRoundedFloat.SetAsBoolean(const AValue: Boolean);
begin
  FToken := '';
  inherited SetAsBoolean(AValue);
end;

procedure TRoundedFloat.SetAsString(const AValue: TJSONStringType);
begin
  FToken := '';
  inherited SetAsString(AValue);
end;

procedure TRoundedFloat.SetValue(const AValue: TJSONVariant);
begin
  FToken := '';
  inherited SetValue(AValue);
end;

procedure TRoundedFloat.Clear;
begin
  FToken := '';
  inherited Clear;
end;

function TRoundedFloat.GetAsJSON: TJSONStringType;
begin
  if FToken <> '' then
    Result := FToken
  else
    Result := inherited GetAsJSON;
end;

function TRoundedFloat.Clone: TJSONData;
begin
  if FToken <> '' then
    Result := TRoundedFloat.Create(AsFloat, FToken)
  else
    Result := TJSONFloatNumber.Create(AsFloat);
end;

function RoundedToInteger(AValue: TJSONData): Boolean;
begin
  Result := (AValue is TRoundedFloat) and
    (TRoundedFloat(AValue).FToken <> '');
end;

// Compare decimal spellings without another floating-point conversion.
// Strip leading and trailing zeros and account for the decimal point in
// the exponent. This never expands an exponent into a string of zeros.
function DecimalKey(const AToken: string): string;
var
  I, First, Last, Point, Exponent: Integer;
  Sign, Digits: string;
begin
  I := 1;
  Sign := '';
  if AToken[I] = '-' then
  begin
    Sign := '-';
    Inc(I);
  end;
  First := I;
  while (I <= Length(AToken)) and not (AToken[I] in ['e', 'E']) do
    Inc(I);
  Digits := Copy(AToken, First, I - First);
  Point := Pos('.', Digits);
  if Point = 0 then
    Point := Length(Digits) + 1
  else
    Delete(Digits, Point, 1);
  First := 1;
  Last := Length(Digits);
  while (First <= Last) and (Digits[First] = '0') do
    Inc(First);
  if First > Last then
    Exit('0');
  while Digits[Last] = '0' do
    Dec(Last);
  Exponent := 0;
  if (I <= Length(AToken)) and
    not TryStrToInt(Copy(AToken, I + 1, MaxInt), Exponent) then
    Exit(AToken);
  Result := Sign + Copy(Digits, First, Last - First + 1) + 'e' +
    IntToStr(Int64(Exponent) + Point - 1 - Last);
end;

function PreservedDecimal(AValue: TJSONData): string;
begin
  if RoundedToInteger(AValue) then
    Result := DecimalKey(TRoundedFloat(AValue).FToken)
  else
    Result := '';
end;

procedure TNumberParser.FloatValue(const AValue: Double);
var
  Token: TJSONStringType;
begin
  if (Abs(AValue) <= MAX_EXACT_FLOAT_INTEGER) and IsIntegralDouble(AValue) then
  begin
    Token := CurrentTokenString;
    if DecimalKey(Token) <> DecimalKey(IntToStr(Trunc(AValue))) then
    begin
      if FCount = Length(FRounded) then
        SetLength(FRounded, FCount * 2 + 4);
      FRounded[FCount].Position := FPosition;
      FRounded[FCount].Token := Token;
      Inc(FCount);
    end;
  end;
  Inc(FPosition);
  inherited FloatValue(AValue);
end;

// TJSONParser constructs nodes privately. Only a lossy conversion needs
// this second pass, in the order in which fpjson added the children.
function TNumberParser.ParseNumbers: TJSONData;
var
  Next: Integer;

  function Replacement(AValue: TJSONData): TJSONData;
  var
    Index: Integer;
    NewChild: TJSONData;
  begin
    Result := nil;
    if (AValue.JSONType = jtNumber) and
      (TJSONNumber(AValue).NumberType = ntFloat) then
    begin
      if FRounded[Next].Position = FPosition then
      begin
        Result := TRoundedFloat.Create(AValue.AsFloat, FRounded[Next].Token);
        Inc(Next);
      end;
      Inc(FPosition);
    end
    else if AValue.JSONType in [jtObject, jtArray] then
      for Index := 0 to AValue.Count - 1 do
      begin
        NewChild := Replacement(AValue.Items[Index]);
        if NewChild <> nil then
          AValue.Items[Index] := NewChild;
        if Next = FCount then
          Break;
      end;
  end;

var
  NewRoot: TJSONData;
begin
  FCount := 0;
  FPosition := 0;
  Result := Parse;
  if FCount = 0 then
    Exit;
  try
    FPosition := 0;
    Next := 0;
    NewRoot := Replacement(Result);
    if NewRoot <> nil then
    begin
      Result.Free;
      Result := NewRoot;
    end;
  except
    Result.Free;
    raise;
  end;
end;

// JSON Schema's integer is a number with a zero fractional part
// (json-schema-validation 2020-12 §6.1.1, verified 2026-11-27), so 2.0
// and 2e0 count. Floats are accepted within +-2^53, where that is exact.
function IsIntegralNumber(AValue: TJSONData): Boolean;
var
  F: Double;
begin
  if TJSONNumber(AValue).NumberType in [ntInteger, ntInt64, ntQWord] then
    Exit(True);
  F := AValue.AsFloat;
  Result := (Abs(F) <= MAX_EXACT_FLOAT_INTEGER) and IsIntegralDouble(F) and
    not RoundedToInteger(AValue);
end;

// A JSON integer as Int64. A float with no fractional part (2.0, 2e0)
// counts as JSON Schema's integer does, within +-2^53 (IsIntegralNumber),
// so binding agrees with the subset validator (#95 review).
function TrySignedInteger(AValue: TJSONData; out AResult: Int64): Boolean;
var
  UnsignedValue: QWord;
begin
  Result := (AValue.JSONType = jtNumber) and IsIntegralNumber(AValue);
  if not Result then
    Exit;
  if TJSONNumber(AValue).NumberType = ntFloat then
  begin
    AResult := Trunc(AValue.AsFloat); // within 2^53: exact, no overflow
    Exit;
  end;
  if TJSONNumber(AValue).NumberType = ntQWord then
  begin
    UnsignedValue := AValue.AsQWord;
    if UnsignedValue > QWord(High(Int64)) then
      Exit(False);
    AResult := Int64(UnsignedValue);
  end
  else
    AResult := AValue.AsInt64;
end;

function TryUnsignedInteger(AValue: TJSONData; out AResult: QWord): Boolean;
var
  SignedValue: Int64;
begin
  Result := (AValue.JSONType = jtNumber) and IsIntegralNumber(AValue);
  if not Result then
    Exit;
  if TJSONNumber(AValue).NumberType = ntFloat then
  begin
    SignedValue := Trunc(AValue.AsFloat); // within 2^53
    if SignedValue < 0 then
      Exit(False);
    AResult := QWord(SignedValue);
    Exit;
  end;
  if TJSONNumber(AValue).NumberType = ntQWord then
    AResult := AValue.AsQWord
  else
  begin
    SignedValue := AValue.AsInt64;
    if SignedValue < 0 then
      Exit(False);
    AResult := QWord(SignedValue);
  end;
end;

// An integral node that cannot be read as Int64 is necessarily a
// QWord above High(Int64), larger than any signed operand. No decimal
// conversion or intermediate double is needed.
function IntegerLess(A, B: TJSONData): Boolean;
var
  Left, Right: Int64;
begin
  if not TrySignedInteger(A, Left) then
    Exit(not TrySignedInteger(B, Right) and (A.AsQWord < B.AsQWord));
  Result := not TrySignedInteger(B, Right) or (Left < Right);
end;

// True when the integer of magnitude AMagnitude (sign apart) is exact
// as a double: at most 53 significant bits. Bit tests only, so no
// float-to-integer conversion can trap (AArch64 raises on those).
function IsExactAsDouble(AMagnitude: QWord): Boolean;
var
  Bits: Integer;
  Probe: QWord;
begin
  Bits := 0;
  Probe := AMagnitude;
  while Probe <> 0 do
  begin
    Inc(Bits);
    Probe := Probe shr 1;
  end;
  if Bits <= 53 then
    Exit(True);
  Result := AMagnitude and ((QWord(1) shl (Bits - 53)) - 1) = 0;
end;

// Exact equality of two JSON numbers: integers compare as integers
// (no rounding through a double), floats as floats, and a float equals
// an integer when it is integral and the same value: the integer is
// exact as a double and converts to exactly that float.
function SameNumber(A, B: TJSONData): Boolean;
var
  IntA, IntB, Negative: Boolean;
  Integral, Other: TJSONData;
  Magnitude: QWord;
  Signed: Int64;
  F, Exact: Double;
begin
  IntA := TJSONNumber(A).NumberType in [ntInteger, ntInt64, ntQWord];
  IntB := TJSONNumber(B).NumberType in [ntInteger, ntInt64, ntQWord];
  if RoundedToInteger(A) or RoundedToInteger(B) then
    Exit(RoundedToInteger(A) and RoundedToInteger(B) and
      (PreservedDecimal(A) = PreservedDecimal(B)));
  if not IntA and not IntB then
    Exit(A.AsFloat = B.AsFloat);
  if IntA and IntB then
  begin
    // A QWord above High(Int64) equals only the same QWord.
    if (TJSONNumber(A).NumberType = ntQWord) or
      (TJSONNumber(B).NumberType = ntQWord) then
      Exit(A.AsJSON = B.AsJSON);
    Exit(A.AsInt64 = B.AsInt64);
  end;
  if IntA then
  begin
    Integral := A;
    Other := B;
  end
  else
  begin
    Integral := B;
    Other := A;
  end;
  F := Other.AsFloat;
  if not IsIntegralDouble(F) then
    Exit(False);
  // A QWord node holds small values too (CreateJSON(QWord(2))).
  if TJSONNumber(Integral).NumberType = ntQWord then
  begin
    Negative := False;
    Magnitude := Integral.AsQWord;
  end
  else
  begin
    Signed := Integral.AsInt64;
    Negative := Signed < 0;
    if Negative then
      Magnitude := QWord(-(Signed + 1)) + 1
    else
      Magnitude := QWord(Signed);
  end;
  if (Negative <> (F < 0)) or not IsExactAsDouble(Magnitude) then
    Exit((Magnitude = 0) and (F = 0));
  // An assignment converts (a Double(...) cast would reinterpret bits).
  Exact := Magnitude;
  Result := Exact = Abs(F);
end;

// A float node can hold NaN or an infinity, which has no JSON form.
function IsFiniteNumber(AValue: TJSONData): Boolean;
begin
  Result := (TJSONNumber(AValue).NumberType <> ntFloat) or
    (not IsNan(AValue.AsFloat) and not IsInfinite(AValue.AsFloat));
end;

end.
