{ The :name parameters of a statement: thousands of them, and names that look alike. On SQLite always,
  on the servers of BASEDB_TEST_PG, BASEDB_TEST_MYSQL and BASEDB_TEST_MYSQL8 when they are set (the
  database is dirtied with the table basedb_params). }
unit basedb.params.tests;

interface

uses
  blaise.testing, SysUtils, StrUtils, Generics.Collections, basedb.target, basedb.postgres, basedb.mysql,
  basedb.connection;

type
  TParamsTests = class(TTestCase)
  private
    { SQLite in memory, and a connection to each server there is an address for. }
    function Engines: TList<TDbConnection>;
    procedure ManyOn(Connection: TDbConnection);
    procedure LookAlikesOn(Connection: TDbConnection);
  published
    procedure ManyParameters;
    procedure NamesThatLookAlike;
    procedure ManyNamesTranslated;
  end;

implementation

const
  { two parameters each: 2000 in the insert }
  RowCount = 1000;
  ListSize = 2000;

function TParamsTests.Engines: TList<TDbConnection>;

  procedure AddServer(const Variable: string);
  var
    Target: TDbTarget;
  begin
    if DbEnvironment(Variable) = '' then
      Exit;
    Target := DbParseTarget(Variable, DbEnvironment(Variable));
    DbLoadDriver(Target.Kind);
    Result.Add(TDbConnection.Create(Variable, Target, DbDefaultStatementTimeoutMs, DbDefaultBusyTimeoutMs));
  end;

begin
  Result := TList<TDbConnection>.Create();
  Result.Add(TDbConnection.Create('sqlite', DbParseTarget('sqlite', ':memory:'), DbDefaultStatementTimeoutMs,
    DbDefaultBusyTimeoutMs));
  AddServer('BASEDB_TEST_PG');
  AddServer('BASEDB_TEST_MYSQL');
  AddServer('BASEDB_TEST_MYSQL8');
end;

{ Every value ends up under its own name, whatever the order they are given in. }
procedure TParamsTests.ManyOn(Connection: TDbConnection);
var
  Builder: TStringBuilder;
  Statement: TDbStatement;
  Index, Round, Shift, Rows: Int;
  Wrong, ListSql: string;
begin
  Connection.Exec('drop table if exists basedb_params');
  Connection.Exec('create table basedb_params (id integer primary key, name varchar(40))');
  Builder := TStringBuilder.Create();
  Builder.Append('insert into basedb_params (id, name) values ');
  for Index := 1 to RowCount do
  begin
    if Index > 1 then
      Builder.Append(', ');
    Builder.Append('(:id' + IntToStr(Index) + ', :name' + IntToStr(Index) + ')');
  end;
  Statement := Connection.Prepare(Builder.ToString());
  for Index := RowCount downto 1 do
    Statement.BindText('name' + IntToStr(Index), 'row ' + IntToStr(Index));
  for Index := 1 to RowCount do
    Statement.BindInteger('ID' + IntToStr(Index), Index);
  AssertTrue(Connection.Name, Statement.HasParam('Id1000'));
  AssertTrue(Connection.Name, not Statement.HasParam('id1001'));
  AssertEquals(Connection.Name, RowCount, Statement.Execute());
  Statement := Connection.Prepare('select id, name from basedb_params order by id');
  Rows := 0;
  Wrong := '';
  while Statement.Next() do
  begin
    Rows := Rows + 1;
    if (Statement.AsInteger(0) <> Rows) or (Statement.AsText(1) <> 'row ' + IntToStr(Rows)) then
      Wrong := Wrong + Statement.AsText(0) + '=' + Statement.AsText(1) + ' ';
  end;
  AssertEquals(Connection.Name, RowCount, Rows);
  AssertEquals(Connection.Name, '', Wrong);
  { a list, and the same statement kept and taken back with other values: the first time it finds the
    rows from 501 on, then those from 401 on, then from 301 on; the other numbers are not there }
  Builder := TStringBuilder.Create();
  Builder.Append('select count(*) as total, sum(id) as added from basedb_params where id in (');
  for Index := 0 to ListSize - 1 do
  begin
    if Index > 0 then
      Builder.Append(', ');
    Builder.Append(':h' + IntToStr(Index));
  end;
  Builder.Append(')');
  ListSql := Builder.ToString();
  Connection.StatementCache := 2;
  for Round := 1 to 3 do
  begin
    Shift := 601 - Round * 100;
    Statement := Connection.Prepare(ListSql);
    for Index := 0 to ListSize - 1 do
      Statement.BindInteger('h' + IntToStr(Index), Shift + Index);
    AssertTrue(Connection.Name, Statement.Next());
    Rows := RowCount - Shift + 1;
    AssertEquals(Connection.Name, Rows, Int(Statement.IntegerOf('total')));
    AssertEquals(Connection.Name, Rows * (Shift + RowCount) div 2, Int(Statement.IntegerOf('added')));
    Statement.Close();
  end;
  AssertEquals(Connection.Name, 1, Connection.KeptStatements());
  Connection.Exec('drop table basedb_params');
end;

procedure TParamsTests.ManyParameters;
var
  Opened: TList<TDbConnection>;
  Index: Int;
begin
  Opened := Engines();
  for Index := 0 to Opened.Count - 1 do
  begin
    ManyOn(Opened[Index]);
    Opened[Index].Close();
  end;
end;

{ The same name twice, a name that starts like another, any case when binding. }
procedure TParamsTests.LookAlikesOn(Connection: TDbConnection);
var
  Statement: TDbStatement;
  Message: string;
begin
  Connection.Exec('drop table if exists basedb_params');
  Connection.Exec('create table basedb_params (id integer, id2 integer, id22 integer, again integer, i integer)');
  Statement := Connection.Prepare('insert into basedb_params (id, id2, id22, again, i) values (:id, :id2, :id22, :id, :i)');
  AssertTrue(Connection.Name, Statement.HasParam('Id22'));
  AssertTrue(Connection.Name, not Statement.HasParam('id222'));
  AssertTrue(Connection.Name, not Statement.HasParam(''));
  Statement.BindInteger('ID22', 22);
  Statement.BindInteger('i', 5);
  Statement.BindInteger('Id2', 2);
  Statement.BindInteger('id', 1);
  Message := '';
  try
    Statement.BindInteger('Id3', 3);
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals(Connection.Name, 'the statement has no parameter :Id3', Message);
  AssertEquals(Connection.Name, 1, Statement.Execute());
  Statement := Connection.Prepare('select id, id2, id22, again, i from basedb_params where id = :ID and id2 = :ID2 and again = :ID');
  Statement.BindInteger('id', 1);
  Statement.BindInteger('id2', 2);
  AssertTrue(Connection.Name, Statement.Next());
  AssertEquals(Connection.Name, '1 2 22 1 5', Statement.AsText(0) + ' ' + Statement.AsText(1) + ' ' + Statement.AsText(2) + ' '
    + Statement.AsText(3) + ' ' + Statement.AsText(4));
  Statement.Close();
  Connection.Exec('drop table basedb_params');
end;

procedure TParamsTests.NamesThatLookAlike;
var
  Opened: TList<TDbConnection>;
  Index: Int;
begin
  Opened := Engines();
  for Index := 0 to Opened.Count - 1 do
  begin
    LookAlikesOn(Opened[Index]);
    Opened[Index].Close();
  end;
end;

{ The two translations, past the size at which a search through the names would be felt. }
procedure TParamsTests.ManyNamesTranslated;
var
  Source, Numbered, Marked: TStringBuilder;
  Names: TList<String>;
  Order: TList<Int>;
  Index, Wrong: Int;
begin
  Source := TStringBuilder.Create();
  Numbered := TStringBuilder.Create();
  Marked := TStringBuilder.Create();
  for Index := 1 to ListSize do
  begin
    { each name twice, the second time in capitals }
    Source.Append(':p' + IntToStr(Index) + ' :P' + IntToStr(Index) + ',');
    Numbered.Append('$' + IntToStr(Index) + ' $' + IntToStr(Index) + ',');
    Marked.Append('? ?,');
  end;
  Names := TList<String>.Create();
  AssertEquals(Numbered.ToString(), PgNumbered(Source.ToString(), Names));
  AssertEquals(ListSize, Names.Count);
  AssertEquals('p2000', Names[ListSize - 1]);
  { names already in the list keep their number }
  AssertEquals('$2000 $2001 $1', PgNumbered(':P2000 :new :p1', Names));
  Names := TList<String>.Create();
  Order := TList<Int>.Create();
  AssertEquals(Marked.ToString(), MysqlMarked(Source.ToString(), Names, Order));
  AssertEquals(ListSize, Names.Count);
  AssertEquals(ListSize * 2, Order.Count);
  Wrong := 0;
  for Index := 0 to Order.Count - 1 do
    if Order[Index] <> Index div 2 then
      Wrong := Wrong + 1;
  AssertEquals(0, Wrong);
end;

initialization
  RegisterTest(TParamsTests);

end.
