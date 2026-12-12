{ Numbers and moments as text. }
unit basedb.values.tests;

interface

uses
  blaise.testing, SysUtils, basedb.values;

type
  TValuesTests = class(TTestCase)
  published
    procedure FloatsAsText;
    procedure IntegersFromText;
    procedure FloatsFromText;
    procedure IsoMoments;
  end;

implementation

procedure TValuesTests.FloatsAsText;
begin
  AssertEquals('0', DbFloatText(0.0));
  AssertEquals('2.5', DbFloatText(2.5));
  AssertEquals('-166.7', DbFloatText(-166.7));
  AssertEquals('0.3', DbFloatText(0.1 + 0.2));
  AssertEquals('1E20', DbFloatText(1e20));
  AssertEquals('1.5E-7', DbFloatText(0.00000015));
  AssertEquals('12.50', DbFixedText(12.5, 2));
end;

procedure TValuesTests.IntegersFromText;
var
  Number: Int64;
begin
  AssertTrue(DbParseInteger('42', Number));
  AssertTrue(Number = 42);
  AssertTrue(DbParseInteger(' -5000000000', Number));
  AssertTrue(Number = -5000000000);
  AssertTrue(DbParseInteger('$1F', Number));
  AssertTrue(Number = 31);
  AssertTrue(not DbParseInteger('', Number));
  AssertTrue(not DbParseInteger('12abc', Number));
  AssertTrue(not DbParseInteger('1.5', Number));
end;

procedure TValuesTests.FloatsFromText;
var
  Number: Float64;
begin
  AssertTrue(DbParseFloat('166.7', Number));
  AssertTrue(Number = 166.7);
  AssertTrue(DbParseFloat('-1.5e3', Number));
  AssertTrue(Number = -1500.0);
  AssertTrue(DbParseFloat('0.30000000000000004', Number));
  AssertTrue(Number = 0.1 + 0.2);
  AssertTrue(not DbParseFloat('', Number));
  AssertTrue(not DbParseFloat('one', Number));
  AssertTrue(not DbParseFloat('1,5', Number));
end;

procedure TValuesTests.IsoMoments;
var
  Moment: Float64;
begin
  AssertTrue(DbParseIsoMoment('2026-12-09', Moment));
  AssertEquals('46365', DbFloatText(Moment));
  AssertTrue(DbParseIsoMoment('2026-12-09 08:30:00', Moment));
  AssertEquals('46365.3541666667', DbFloatText(Moment));
  AssertTrue(DbParseIsoMoment('1899-12-30', Moment));
  AssertEquals('0', DbFloatText(Moment));
  AssertTrue(DbParseIsoMoment('2024-02-29T12:00', Moment));
  AssertEquals('45351.5', DbFloatText(Moment));
  AssertTrue(DbParseIsoMoment('06:00:00', Moment));
  AssertEquals('0.25', DbFloatText(Moment));
  AssertTrue(not DbParseIsoMoment('yesterday', Moment));
  AssertTrue(not DbParseIsoMoment('2026-13-01', Moment));
  AssertTrue(not DbParseIsoMoment('2026-12-09 25:00', Moment));
end;

initialization
  RegisterTest(TValuesTests);

end.
