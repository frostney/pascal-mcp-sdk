unit MCP.Numbers;

// Exact JSON numbers shared by the wire profile and the schema subset.
// Callers pass borrowed jtNumber nodes. No integer is narrowed through
// a signed type or rounded through a double to compare two integers.

{$I MCP.inc}

interface

uses
  fpjson;

// Integer nodes use the whole Int64 and QWord range. An integral float
// counts within +-2^53, where successive integers are distinguishable.
function IsIntegralNumber(AValue: TJSONData): Boolean;
function IsFiniteNumber(AValue: TJSONData): Boolean;
function SameNumber(A, B: TJSONData): Boolean;

implementation

uses
  Math;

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
  Result := (Abs(F) <= MAX_EXACT_FLOAT_INTEGER) and IsIntegralDouble(F);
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
