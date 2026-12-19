{ Numbers and moments as text. }
unit basedb.values.tests;

interface

uses
  blaise.testing, SysUtils, DateUtils, basedb.values;

type
  TValuesTests = class(TTestCase)
  published
    procedure FloatsAsText;
    procedure IntegersFromText;
    procedure FloatsFromText;
    procedure IsoMoments;
    procedure IsoDateTimes;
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

procedure TValuesTests.IsoDateTimes;
var
  Value: TDateTime;
  HasDate, HasTime: Boolean;
begin
  AssertTrue(DbParseIsoDateTime('2026-12-09', Value, HasDate, HasTime));
  AssertTrue(HasDate and not HasTime);
  AssertEquals('2026-12-09T00:00:00', Value.ToString());
  AssertTrue(DbParseIsoDateTime('2026-12-09 08:30:15', Value, HasDate, HasTime));
  AssertTrue(HasDate and HasTime);
  AssertEquals('2026-12-09T08:30:15', Value.ToString());
  AssertTrue(DbParseIsoDateTime('2024-02-29T12:00', Value, HasDate, HasTime));
  AssertEquals('2024-02-29T12:00:00', Value.ToString());
  AssertTrue(DbParseIsoDateTime('06:00:00.25', Value, HasDate, HasTime));
  AssertTrue(HasTime and not HasDate);
  AssertEquals('06:00:00.250000000', Value.Time.ToStringNano());
  AssertTrue('a year far from today is read as it is', DbParseIsoDateTime('9999-12-31 23:59:59', Value, HasDate, HasTime));
  AssertEquals('9999-12-31T23:59:59', Value.ToString());
  AssertTrue(DbParseIsoDateTime('0001-01-01', Value, HasDate, HasTime));
  AssertEquals(1, Value.Date.Year);
  AssertTrue(not DbParseIsoDateTime('yesterday', Value, HasDate, HasTime));
  AssertTrue(not DbParseIsoDateTime('2026-13-01', Value, HasDate, HasTime));
  AssertTrue(not DbParseIsoDateTime('2026-12-09 25:00', Value, HasDate, HasTime));
  AssertEquals('2026-12-09', DbDateText(MakeDate(2026, 12, 9)));
  AssertEquals('08:30:15', DbTimeText(MakeTime(8, 30, 15)));
  AssertEquals('08:30:15.250000', DbTimeText(MakeTimeNano(8, 30, 15, 250000000)));
  AssertEquals('2026-12-09 08:30:15', DbDateTimeText(MakeDateTime(MakeDate(2026, 12, 9), MakeTime(8, 30, 15))));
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
