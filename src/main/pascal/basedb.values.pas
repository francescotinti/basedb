{ The values that pass between the program and a database: real numbers written and read as text,
  and moments written the way the ISO standard writes them.

  Reals are written like Free Pascal's FloatToStr (at most 15 significant digits), with the digits
  computed exactly: Blaise 0.17.0-SNAPSHOT has no FloatToStr that releases the text it returns. }
unit basedb.values;

interface

uses
  SysUtils, StrUtils, Generics.Collections, DateUtils;

type
  { The decimal digits of a positive number: it equals 0.c1c2c3… × 10^DotPos. }
  TDbDecimal = class
  public
    Digits: TList<Int>;
    DotPos: Int;
    constructor Create;
  end;

{ Like Free Pascal's FloatToStr: at most 15 significant digits, no trailing zeros. }
function DbFloatText(Number: Float64): string;
{ Integer part, point, Decimals digits. }
function DbFixedText(Number: Float64; Decimals: Int): string;
{ An integer written in digits (or $ and hexadecimal digits), with sign and leading spaces;
  false if the text is anything else. }
function DbParseInteger(const Text: string; out Number: Int64): Boolean;
{ A real with a decimal point and, if present, the exponent; false if the text is anything else. }
function DbParseFloat(const Text: string; out Number: Float64): Boolean;
{ A text 'YYYY-MM-DD', 'YYYY-MM-DD hh:mm[:ss]' or 'hh:mm[:ss]' as days since 30 December 1899,
  with the time in the fractional part; false if it is not written that way. }
function DbParseIsoMoment(const Text: string; out Moment: Float64): Boolean;
{ The same texts as the records of Blaise's DateUtils, with no real numbers in between. HasDate and
  HasTime say which parts were written: the missing one is left at zero. A fraction of a second
  after the seconds is read up to the nanosecond. False if the text is not written that way. }
function DbParseIsoDateTime(const Text: string; out Value: TDateTime; out HasDate, HasTime: Boolean): Boolean;
{ How a date, a time and both are sent to a database: 'YYYY-MM-DD', 'hh:mm:ss' (with the
  microseconds after a point when there are any), 'YYYY-MM-DD hh:mm:ss'. }
function DbDateText(const Value: TDate): string;
function DbTimeText(const Value: TTime): string;
function DbDateTimeText(const Value: TDateTime): string;

implementation

const
  { days between 30 December 1899 and 1 January 1970 }
  UnixEpochDay = 25569;

const
  LimbBase = 1000000000;
  { how many digits Free Pascal asks for a Double and for an Extended }
  DoubleDigits = 17;
  ExtendedDigits = 21;
  { the digits shown by the general format and by the exponential format of FloatToDecimal }
  GeneralDigits = 15;
  DecimalDigits = 17;
  TwoTo53 = 9007199254740992.0;
  TwoTo62 = 4611686018427387904.0;

constructor TDbDecimal.Create;
begin
  inherited Create();
  Digits := TList<Int>.Create();
  DotPos := 0;
end;

function WholeToFloat(Number: Int64): Float64;
begin
  Result := Number;
end;

function IsNotANumber(Number: Float64): Boolean;
begin
  Result := Number <> Number;
end;

function IsInfinite(Number: Float64): Boolean;
begin
  Result := (Number > 1.7976931348623157e308) or (Number < -1.7976931348623157e308);
end;

{ ------------------------------------------------------------------ exact digits }

{ Number = Mantissa × 2^Exponent, with an integer Mantissa. Multiplying and dividing by two is exact. }
procedure Decompose(Number: Float64; out Mantissa: Int64; out Exponent: Int);
var
  Scaled: Float64;
begin
  Scaled := Number;
  Exponent := 0;
  while Scaled >= TwoTo62 do
  begin
    Scaled := Scaled / 2.0;
    Inc(Exponent);
  end;
  { below 2^53 it may have a fractional part: it is removed by doubling }
  while (Scaled < TwoTo53) and (WholeToFloat(Trunc(Scaled)) <> Scaled) do
  begin
    Scaled := Scaled * 2.0;
    Dec(Exponent);
  end;
  Mantissa := Trunc(Scaled);
end;

procedure MultiplyLimbs(Limbs: TList<Int64>; Factor: Int64);
var
  Index: Int;
  Carry, Product: Int64;
begin
  Carry := 0;
  for Index := 0 to Limbs.Count - 1 do
  begin
    Product := Limbs[Index] * Factor + Carry;
    Limbs[Index] := Product mod LimbBase;
    Carry := Product div LimbBase;
  end;
  while Carry > 0 do
  begin
    Limbs.Add(Carry mod LimbBase);
    Carry := Carry div LimbBase;
  end;
end;

{ The first Wanted significant digits of Number (> 0), exact. It stops earlier if the number
  ends; Sticky tells whether anything non-zero remains after the last digit given. }
function ExactDigits(Number: Float64; Wanted: Int; out Sticky: Boolean): TDbDecimal;
var
  Limbs: TList<Int64>;
  Mantissa, Power, Limb, Divisor: Int64;
  Exponent, Left, Step, Index, Total, Place, Digit: Int;
begin
  Result := TDbDecimal.Create();
  Sticky := False;
  Decompose(Number, Mantissa, Exponent);
  Limbs := TList<Int64>.Create();
  while Mantissa > 0 do
  begin
    Limbs.Add(Mantissa mod LimbBase);
    Mantissa := Mantissa div LimbBase;
  end;
  if Exponent >= 0 then
  begin
    Left := Exponent;
    while Left > 0 do
    begin
      Step := Left;
      if Step > 30 then
        Step := 30;
      Power := 1;
      for Index := 1 to Step do
        Power := Power * 2;
      MultiplyLimbs(Limbs, Power);
      Left := Left - Step;
    end;
  end
  else
  begin
    { m / 2^k = m × 5^k / 10^k: the integer m × 5^k has the same digits }
    Left := -Exponent;
    while Left > 0 do
    begin
      Step := Left;
      if Step > 13 then
        Step := 13;
      Power := 1;
      for Index := 1 to Step do
        Power := Power * 5;
      MultiplyLimbs(Limbs, Power);
      Left := Left - Step;
    end;
  end;
  Total := 0;
  for Index := Limbs.Count - 1 downto 0 do
  begin
    Limb := Limbs[Index];
    if (Result.Digits.Count >= Wanted) and (Index < Limbs.Count - 1) then
    begin
      { the digits needed are already there: of the rest it is enough to know whether it is zero }
      if Limb <> 0 then
        Sticky := True;
      Total := Total + 9;
      Continue;
    end;
    Divisor := LimbBase div 10;
    Place := 9;
    if Index = Limbs.Count - 1 then
      { the highest chunk has no leading zeros }
      while (Divisor > 1) and (Limb < Divisor) do
      begin
        Divisor := Divisor div 10;
        Dec(Place);
      end;
    Total := Total + Place;
    while Divisor > 0 do
    begin
      Digit := Int((Limb div Divisor) mod 10);
      if Result.Digits.Count < Wanted then
        Result.Digits.Add(Digit)
      else if Digit <> 0 then
        Sticky := True;
      Divisor := Divisor div 10;
    end;
  end;
  if Exponent >= 0 then
    Result.DotPos := Total
  else
    Result.DotPos := Total + Exponent;
  if not Sticky then
    while (Result.Digits.Count > 1) and (Result.Digits[Result.Digits.Count - 1] = 0) do
      Result.Digits.Delete(Result.Digits.Count - 1);
end;

procedure Truncate(Digits: TList<Int>; Count: Int);
begin
  while Digits.Count > Count do
    Digits.Delete(Digits.Count - 1);
end;

{ round_digits of flt_core.inc: cuts to Keep digits. With HalfEven an exact half goes to the even
  digit; without it, half rounds up, and a 4 followed only by 9s up to the next-to-last digit
  (which must be at least 8) counts as a 5: it is Free Pascal's correction for numbers such as
  1.00499999999999989. }
procedure RoundDigits(Value: TDbDecimal; Keep: Int; HalfEven: Boolean);
var
  Count, Index, RoundDigit: Int;
  OnlyNines, ExactHalf: Boolean;
begin
  Count := Value.Digits.Count;
  RoundDigit := Value.Digits[Keep];
  if not HalfEven and (RoundDigit = 4) and (Keep < Count - 3) and (Value.Digits[Count - 2] >= 8) then
  begin
    OnlyNines := True;
    for Index := Keep + 1 to Count - 3 do
      if Value.Digits[Index] <> 9 then
        OnlyNines := False;
    if OnlyNines then
      RoundDigit := 9;
  end;
  if RoundDigit < 5 then
  begin
    Truncate(Value.Digits, Keep);
    Exit;
  end;
  if (RoundDigit = 5) and HalfEven and ((Keep = 0) or (Value.Digits[Keep - 1] mod 2 = 0)) then
  begin
    ExactHalf := True;
    for Index := Keep + 1 to Count - 1 do
      if Value.Digits[Index] <> 0 then
        ExactHalf := False;
    if ExactHalf then
    begin
      Truncate(Value.Digits, Keep);
      Exit;
    end;
  end;
  Index := Keep;
  while Index > 0 do
  begin
    Dec(Index);
    Value.Digits[Index] := Value.Digits[Index] + 1;
    if Value.Digits[Index] < 10 then
    begin
      { the carry stops here: the digits after it, now zero, are not kept }
      Truncate(Value.Digits, Index + 1);
      Exit;
    end;
  end;
  { the carry went out of the first digit }
  Value.Digits.Clear();
  Value.Digits.Add(1);
  Value.DotPos := Value.DotPos + 1;
end;

{ The digits Free Pascal has in hand before formatting: Needed is 17 for a Double, 21 for an
  Extended. Number > 0. }
function SourceDigits(Number: Float64; Needed: Int): TDbDecimal;
var
  Sticky: Boolean;
begin
  Result := ExactDigits(Number, Needed + 1, Sticky);
  if Sticky and (Result.Digits.Count >= Needed + 1) then
    Result.Digits.Add(1);
  if Result.Digits.Count > Needed then
    RoundDigits(Result, Needed, True);
end;

{ The exponential form: Shown digits (with trailing zeros if needed), and the exponent is DotPos - 1. }
function ScientificDigits(Number: Float64; Needed, Shown: Int): TDbDecimal;
begin
  if Number = 0.0 then
  begin
    Result := TDbDecimal.Create();
    Result.DotPos := 1;
  end
  else
  begin
    if Number < 0.0 then
      Number := -Number;
    Result := SourceDigits(Number, Needed);
    if Result.Digits.Count > Shown then
      RoundDigits(Result, Shown, False);
  end;
  while Result.Digits.Count < Shown do
    Result.Digits.Add(0);
end;

procedure AppendDigits(Builder: TStringBuilder; Digits: TList<Int>; First, Count: Int);
var
  Index: Int;
begin
  for Index := First to First + Count - 1 do
    Builder.AppendByte(48 + Digits[Index]);
end;

procedure AppendZeros(Builder: TStringBuilder; Count: Int);
var
  Index: Int;
begin
  for Index := 1 to Count do
    Builder.AppendByte(48);
end;

function SpecialText(Number: Float64; out Text: string): Boolean;
begin
  Result := True;
  if IsNotANumber(Number) then
    Text := 'Nan'
  else if IsInfinite(Number) then
  begin
    if Number > 0.0 then
      Text := '+Inf'
    else
      Text := '-Inf';
  end
  else
    Result := False;
end;

{ ------------------------------------------------------------------ Str(x:0:d) }

function DbFixedText(Number: Float64; Decimals: Int): string;
var
  Value: TDbDecimal;
  Builder: TStringBuilder;
  Cut, LeadingZeros, Written, Have: Int;
begin
  if SpecialText(Number, Result) then
    Exit;
  if Decimals < 0 then
    Decimals := 0;
  if Number = 0.0 then
  begin
    Value := TDbDecimal.Create();
    Value.DotPos := 1;
  end
  else if Number < 0.0 then
    Value := SourceDigits(-Number, DoubleDigits)
  else
    Value := SourceDigits(Number, DoubleDigits);
  Cut := Value.DotPos + Decimals;
  if Cut < 0 then
    Value.Digits.Clear()
  else if Cut < Value.Digits.Count then
    RoundDigits(Value, Cut, False);
  Have := Value.Digits.Count;
  Builder := TStringBuilder.Create();
  if Number < 0.0 then
    Builder.AppendByte(45);
  if (Value.DotPos <= 0) or (Have = 0) then
    Builder.AppendByte(48)
  else if Value.DotPos > Have then
  begin
    AppendDigits(Builder, Value.Digits, 0, Have);
    AppendZeros(Builder, Value.DotPos - Have);
  end
  else
    AppendDigits(Builder, Value.Digits, 0, Value.DotPos);
  if Decimals > 0 then
  begin
    Builder.AppendByte(46);
    Written := 0;
    if Have > 0 then
    begin
      LeadingZeros := 0;
      if Value.DotPos < 0 then
        LeadingZeros := -Value.DotPos;
      if LeadingZeros > Decimals then
        LeadingZeros := Decimals;
      AppendZeros(Builder, LeadingZeros);
      Written := LeadingZeros;
      if Value.DotPos <= 0 then
      begin
        AppendDigits(Builder, Value.Digits, 0, Have);
        Written := Written + Have;
      end
      else if Value.DotPos < Have then
      begin
        AppendDigits(Builder, Value.Digits, Value.DotPos, Have - Value.DotPos);
        Written := Written + Have - Value.DotPos;
      end;
    end;
    AppendZeros(Builder, Decimals - Written);
  end;
  Result := Builder.ToString();
end;

{ ------------------------------------------------------------------ FloatToStr }

{ FloatToStrF(x, ffGeneral, 15, 0): plain form if the exponent is between -5 and 14, otherwise
  mantissa and exponent («1E20», «1.5E-7»). }
function GeneralText(Number: Float64; Needed: Int): string;
var
  Value: TDbDecimal;
  Builder: TStringBuilder;
  Exponent, Last, IntegerDigits: Int;
begin
  if SpecialText(Number, Result) then
    Exit;
  if Number = 0.0 then
    Exit('0');
  Value := ScientificDigits(Number, Needed, GeneralDigits);
  Exponent := Value.DotPos - 1;
  { trailing zeros are not written }
  Last := Value.Digits.Count - 1;
  while (Last > 0) and (Value.Digits[Last] = 0) do
    Dec(Last);
  Builder := TStringBuilder.Create();
  if Number < 0.0 then
    Builder.AppendByte(45);
  if (Exponent < GeneralDigits) and (Exponent > -6) then
  begin
    if Exponent >= 0 then
    begin
      IntegerDigits := Exponent + 1;
      AppendDigits(Builder, Value.Digits, 0, IntegerDigits);
      if Last >= IntegerDigits then
      begin
        Builder.AppendByte(46);
        AppendDigits(Builder, Value.Digits, IntegerDigits, Last - IntegerDigits + 1);
      end;
    end
    else
    begin
      Builder.Append('0.');
      AppendZeros(Builder, -Exponent - 1);
      AppendDigits(Builder, Value.Digits, 0, Last + 1);
    end;
  end
  else
  begin
    AppendDigits(Builder, Value.Digits, 0, 1);
    if Last >= 1 then
    begin
      Builder.AppendByte(46);
      AppendDigits(Builder, Value.Digits, 1, Last);
    end;
    Builder.AppendByte(69);
    if Exponent < 0 then
    begin
      Builder.AppendByte(45);
      Exponent := -Exponent;
    end;
    Builder.Append(IntToStr(Exponent));
  end;
  Result := Builder.ToString();
end;

function DbFloatText(Number: Float64): string;
begin
  Result := GeneralText(Number, DoubleDigits);
end;

{ ------------------------------------------------------------------ from text to number }

function IsDigitCode(Code: Int): Boolean;
begin
  Result := (Code >= 48) and (Code <= 57);
end;

function HexDigitValue(Code: Int): Int;
begin
  if IsDigitCode(Code) then
    Result := Code - 48
  else if (Code >= 65) and (Code <= 70) then
    Result := Code - 55
  else if (Code >= 97) and (Code <= 102) then
    Result := Code - 87
  else
    Result := -1;
end;

function ByteAt(const Text: string; Position: Int): Int;
begin
  if (Position < 0) or (Position >= Length(Text)) then
    Result := 0
  else
    Result := Text[Position];
end;

function DbParseInteger(const Text: string; out Number: Int64): Boolean;
var
  Position, Digits, Digit: Int;
  Negative: Boolean;
begin
  Result := False;
  Number := 0;
  Position := 0;
  while ByteAt(Text, Position) = 32 do
    Inc(Position);
  Negative := ByteAt(Text, Position) = 45;
  if Negative or (ByteAt(Text, Position) = 43) then
    Inc(Position);
  Digits := 0;
  if ByteAt(Text, Position) = 36 then
  begin
    Inc(Position);
    while HexDigitValue(ByteAt(Text, Position)) >= 0 do
    begin
      Digit := HexDigitValue(ByteAt(Text, Position));
      Number := Number * 16 + Digit;
      Inc(Position);
      Inc(Digits);
    end;
    if Digits > 15 then
      Exit;
  end
  else
  begin
    while IsDigitCode(ByteAt(Text, Position)) do
    begin
      Number := Number * 10 + (ByteAt(Text, Position) - 48);
      Inc(Position);
      Inc(Digits);
      if Digits > 18 then
        Exit;
    end;
  end;
  if (Digits = 0) or (Position <> Length(Text)) then
    Exit;
  if Negative then
    Number := -Number;
  Result := True;
end;

function DbParseFloat(const Text: string; out Number: Float64): Boolean;
var
  Position, Digits, Kept, Exponent, Written, Count: Int;
  Negative, NegativeExponent, AfterDot: Boolean;
  Whole: Int64;
  Mantissa, Scale: Float64;
begin
  Result := False;
  Number := 0.0;
  Position := 0;
  while ByteAt(Text, Position) = 32 do
    Inc(Position);
  Negative := ByteAt(Text, Position) = 45;
  if Negative or (ByteAt(Text, Position) = 43) then
    Inc(Position);
  { the first 18 digits fit exactly in an integer; the others only shift the exponent }
  Whole := 0;
  Digits := 0;
  Kept := 0;
  Exponent := 0;
  AfterDot := False;
  while IsDigitCode(ByteAt(Text, Position)) or ((ByteAt(Text, Position) = 46) and not AfterDot) do
  begin
    if ByteAt(Text, Position) = 46 then
      AfterDot := True
    else
    begin
      Inc(Digits);
      if Kept < 18 then
      begin
        Whole := Whole * 10 + (ByteAt(Text, Position) - 48);
        if Whole > 0 then
          Inc(Kept);
        if AfterDot then
          Dec(Exponent);
      end
      else if not AfterDot then
        Inc(Exponent);
    end;
    Inc(Position);
  end;
  if Digits = 0 then
    Exit;
  if (ByteAt(Text, Position) = 69) or (ByteAt(Text, Position) = 101) then
  begin
    Inc(Position);
    NegativeExponent := ByteAt(Text, Position) = 45;
    if NegativeExponent or (ByteAt(Text, Position) = 43) then
      Inc(Position);
    Written := 0;
    Count := 0;
    while IsDigitCode(ByteAt(Text, Position)) do
    begin
      if Written < 10000 then
        Written := Written * 10 + (ByteAt(Text, Position) - 48);
      Inc(Position);
      Inc(Count);
    end;
    if Count = 0 then
      Exit;
    if NegativeExponent then
      Exponent := Exponent - Written
    else
      Exponent := Exponent + Written;
  end;
  if Position <> Length(Text) then
    Exit;
  if (Exponent > 400) or (Exponent < -400) then
    Exit;
  { trailing zeros after the decimal point are removed as integers: 9007199254740993.0 is that
    integer number, without an extra division that would round twice }
  while (Exponent < 0) and (Whole <> 0) and (Whole mod 10 = 0) do
  begin
    Whole := Whole div 10;
    Inc(Exponent);
  end;
  Mantissa := Whole;
  { 10^22 is the last power of ten that is exact in a real. With at most 15 digits and an
    exponent up to 22 there is a single rounding, so the number is the right one; what is left
    of the exponent goes into the mantissa as long as it stays an exact integer
    (1e25 = 1000 × 10^22). Beyond that (more than 15 digits, very large or very small
    exponents) it is scaled in pieces and the last digit of the number read may differ from
    Free Pascal's. }
  while (Exponent > 22) and (Mantissa < 900000000000000.0) do
  begin
    Mantissa := Mantissa * 10.0;
    Dec(Exponent);
  end;
  while Exponent > 22 do
  begin
    Mantissa := Mantissa * 1e22;
    Exponent := Exponent - 22;
  end;
  while Exponent < -22 do
  begin
    Mantissa := Mantissa / 1e22;
    Exponent := Exponent + 22;
  end;
  Scale := 1.0;
  for Count := 1 to Abs(Exponent) do
    Scale := Scale * 10.0;
  if Exponent < 0 then
    Number := Mantissa / Scale
  else
    Number := Mantissa * Scale;
  if Negative then
    Number := -Number;
  Result := True;
end;

{ ------------------------------------------------------------------ moments }

function DigitsAt(const Text: string; Start, Count: Int; out Number: Int): Boolean;
var
  Position: Int;
begin
  Number := 0;
  if Start + Count > Length(Text) then
    Exit(False);
  for Position := Start to Start + Count - 1 do
  begin
    if (Text[Position] < 48) or (Text[Position] > 57) then
      Exit(False);
    Number := Number * 10 + (Text[Position] - 48);
  end;
  Result := True;
end;

{ The days from 1 January 1970 to a date of the Gregorian calendar. }
function DaysFromCivil(Year, Month, Day: Int): Int64;
var
  Shifted, Era, YearOfEra, DayOfYear, DayOfEra: Int64;
begin
  Shifted := Year;
  if Month <= 2 then
    Shifted := Shifted - 1;
  if Shifted >= 0 then
    Era := Shifted div 400
  else
    Era := (Shifted - 399) div 400;
  YearOfEra := Shifted - Era * 400;
  if Month > 2 then
    DayOfYear := (153 * (Month - 3) + 2) div 5 + Day - 1
  else
    DayOfYear := (153 * (Month + 9) + 2) div 5 + Day - 1;
  DayOfEra := YearOfEra * 365 + YearOfEra div 4 - YearOfEra div 100 + DayOfYear;
  Result := Era * 146097 + DayOfEra - 719468;
end;

function ParseClock(const Text: string; Start: Int; out Fraction: Float64): Boolean;
var
  Hour, Minute, Second: Int;
begin
  Fraction := 0.0;
  Second := 0;
  if not DigitsAt(Text, Start, 2, Hour) or (Start + 2 >= Length(Text)) or (Text[Start + 2] <> 58)
    or not DigitsAt(Text, Start + 3, 2, Minute) then
    Exit(False);
  if (Start + 5 < Length(Text)) and (Text[Start + 5] = 58) then
    if not DigitsAt(Text, Start + 6, 2, Second) then
      Exit(False);
  if (Hour > 23) or (Minute > 59) or (Second > 59) then
    Exit(False);
  Fraction := WholeToFloat(Hour * 3600 + Minute * 60 + Second) / 86400.0;
  Result := True;
end;

function DbParseIsoMoment(const Text: string; out Moment: Float64): Boolean;
var
  Year, Month, Day: Int;
  Fraction: Float64;
begin
  Moment := 0.0;
  if (Length(Text) >= 10) and (Text[4] = 45) and (Text[7] = 45) then
  begin
    if not DigitsAt(Text, 0, 4, Year) or not DigitsAt(Text, 5, 2, Month) or not DigitsAt(Text, 8, 2, Day) then
      Exit(False);
    if (Month < 1) or (Month > 12) or (Day < 1) or (Day > 31) then
      Exit(False);
    Moment := WholeToFloat(DaysFromCivil(Year, Month, Day) + UnixEpochDay);
    { after the date, a space or a T and then the time }
    if Length(Text) > 11 then
    begin
      if not ParseClock(Text, 11, Fraction) then
        Exit(False);
      Moment := Moment + Fraction;
    end;
    Exit(True);
  end;
  Result := ParseClock(Text, 0, Moment);
end;

function ParseClockParts(const Text: string; Start: Int; out Value: TTime): Boolean;
var
  Hour, Minute, Second, Nanos, Position, Digits: Int;
begin
  Value := MakeTime(0, 0, 0);
  Second := 0;
  Nanos := 0;
  if not DigitsAt(Text, Start, 2, Hour) or (Start + 2 >= Length(Text)) or (Text[Start + 2] <> 58)
    or not DigitsAt(Text, Start + 3, 2, Minute) then
    Exit(False);
  if (Start + 5 < Length(Text)) and (Text[Start + 5] = 58) then
  begin
    if not DigitsAt(Text, Start + 6, 2, Second) then
      Exit(False);
    Position := Start + 8;
    if (Position < Length(Text)) and (Text[Position] = 46) then
    begin
      Position := Position + 1;
      Digits := 0;
      while (Position < Length(Text)) and (Text[Position] >= 48) and (Text[Position] <= 57) do
      begin
        if Digits < 9 then
        begin
          Nanos := Nanos * 10 + (Text[Position] - 48);
          Digits := Digits + 1;
        end;
        Position := Position + 1;
      end;
      while Digits < 9 do
      begin
        Nanos := Nanos * 10;
        Digits := Digits + 1;
      end;
    end;
  end;
  if (Hour > 23) or (Minute > 59) or (Second > 59) then
    Exit(False);
  Value := MakeTimeNano(Hour, Minute, Second, Nanos);
  Result := True;
end;

function DbParseIsoDateTime(const Text: string; out Value: TDateTime; out HasDate, HasTime: Boolean): Boolean;
var
  Year, Month, Day: Int;
  Clock: TTime;
begin
  Value := MakeDateTime(MakeDate(0, 0, 0), MakeTime(0, 0, 0));
  HasDate := False;
  HasTime := False;
  if (Length(Text) >= 10) and (Text[4] = 45) and (Text[7] = 45) then
  begin
    if not DigitsAt(Text, 0, 4, Year) or not DigitsAt(Text, 5, 2, Month) or not DigitsAt(Text, 8, 2, Day) then
      Exit(False);
    if (Month < 1) or (Month > 12) or (Day < 1) or (Day > 31) then
      Exit(False);
    Value.Date := MakeDate(Year, Month, Day);
    HasDate := True;
    { after the date, a space or a T and then the time }
    if Length(Text) > 11 then
    begin
      if not ParseClockParts(Text, 11, Clock) then
        Exit(False);
      Value.Time := Clock;
      HasTime := True;
    end;
    Exit(True);
  end;
  Result := ParseClockParts(Text, 0, Clock);
  if Result then
  begin
    Value.Time := Clock;
    HasTime := True;
  end;
end;

function DbDateText(const Value: TDate): string;
begin
  Result := Value.ToString();
end;

function DbTimeText(const Value: TTime): string;
var
  Micros: string;
begin
  Result := Value.ToString();
  if Value.Nanosecond <> 0 then
  begin
    Micros := IntToStr(Value.Nanosecond div 1000);
    while Length(Micros) < 6 do
      Micros := '0' + Micros;
    Result := Result + '.' + Micros;
  end;
end;

function DbDateTimeText(const Value: TDateTime): string;
begin
  Result := DbDateText(Value.Date) + ' ' + DbTimeText(Value.Time);
end;

end.
