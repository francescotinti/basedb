{ Connection and statements on top of SQLite, on a file in a temporary directory: parameters and
  columns with their types, NULL, errors, transactions, timeout, what remains after Close. }
unit basedb.connection.tests;

interface

uses
  blaise.testing, SysUtils, StrUtils, IO.Files, DateUtils, basedb.values, basedb.driver, basedb.target, basedb.connection, basedb.sqlite;

type
  TConnectionTests = class(TTestCase)
  private
    FFolder: string;
    FConnection: TDbConnection;
    function Open(TimeoutMs: Int): TDbConnection;
    procedure Fill;
    function CountRows(Connection: TDbConnection; const Table: string): Int;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure ValuesKeepTheirType;
    procedure NullValues;
    procedure RowsOneAfterTheOther;
    procedure ColumnsByName;
    procedure ParametersByName;
    procedure ExecuteAndLastId;
    procedure SqlErrors;
    procedure UsageErrors;
    procedure Transactions;
    procedure ReadOnlyTransactions;
    procedure OpenTransactionIsUndoneByClose;
    procedure TwoConnectionsOneFile;
    procedure LongStatementIsInterrupted;
    procedure PoolDoesNotKeepSqlite;
    procedure PoolKeepsSqliteWhenAsked;
    procedure StatementsKeptPrepared;
    procedure SqliteKeepsNoMemoryStatistics;
  end;

implementation

function TConnectionTests.Open(TimeoutMs: Int): TDbConnection;
begin
  Result := TDbConnection.Create('test', DbParseTarget('test', FFolder + '/test.sqlite'), TimeoutMs,
    DbDefaultBusyTimeoutMs);
end;

procedure TConnectionTests.SetUp;
begin
  FFolder := ExcludeTrailingPathDelimiter(GetTempDir()) + '/basedb-' + IntToStr(GetProcessID());
  ForceDirectories(FFolder);
  if GetFileKind(FFolder + '/test.sqlite', True) = fkFile then
    DeleteFile(FFolder + '/test.sqlite');
  FConnection := Open(DbDefaultStatementTimeoutMs);
end;

procedure TConnectionTests.TearDown;
begin
  FConnection.Close();
  DeleteTree(FFolder);
end;

procedure TConnectionTests.Fill;
var
  Statement: TDbStatement;
begin
  FConnection.Exec('create table t (id integer primary key, note text, amount integer, ratio real, '
    + 'flag boolean, moment datetime, day date, untyped, big bigint, name text unique)');
  Statement := FConnection.Prepare('insert into t (note, amount, ratio, flag, moment, day, untyped, big, name) '
    + 'values (:note, :amount, :ratio, :flag, :moment, :day, :untyped, :big, :name)');
  Statement.BindText('note', 'Zoë <b> '' ; --');
  Statement.BindInteger('amount', 42);
  Statement.BindFloat('ratio', 2.5);
  Statement.BindBoolean('flag', True);
  Statement.BindText('moment', '2026-12-09 08:30:00');
  Statement.BindText('day', '2026-12-09');
  Statement.BindText('untyped', 'free');
  Statement.BindInteger('big', 5000000000);
  Statement.BindText('name', 'first');
  AssertEquals(1, Statement.Execute());
  Statement := FConnection.Prepare('insert into t (note, name) values (:note, :name)');
  Statement.BindNull('note');
  Statement.BindText('name', 'second');
  AssertEquals(1, Statement.Execute());
end;

function TConnectionTests.CountRows(Connection: TDbConnection; const Table: string): Int;
var
  Statement: TDbStatement;
begin
  Statement := Connection.Prepare('select count(*) as total from ' + Table);
  AssertTrue(Statement.Next());
  Result := Int(Statement.IntegerOf('total'));
  Statement.Close();
end;

procedure TConnectionTests.ValuesKeepTheirType;
var
  Statement: TDbStatement;
  Moment: Float64;
  Day: TDate;
  Clock: TTime;
  Whole: TDateTime;
  Message: string;
begin
  Fill();
  Statement := FConnection.Prepare('select * from t where id = :id');
  Statement.BindInteger('id', 1);
  AssertTrue(Statement.Next());
  AssertEquals(10, Statement.ColumnCount());
  AssertEquals('Zoë <b> '' ; --', Statement.TextOf('note'));
  AssertTrue(Statement.IntegerOf('amount') = 42);
  AssertEquals('INTEGER', UpperCase(Statement.ColumnDeclaredType(Statement.ColumnIndex('amount'))));
  AssertEquals(DriverInteger, Statement.ColumnType(Statement.ColumnIndex('amount')));
  AssertTrue(Statement.FloatOf('ratio') = 2.5);
  AssertEquals(DriverFloat, Statement.ColumnType(Statement.ColumnIndex('ratio')));
  AssertTrue(Statement.IntegerOf('flag') = 1);
  AssertTrue('a big integer stays 64 bit', Statement.IntegerOf('big') = 5000000000);
  AssertEquals('free', Statement.TextOf('untyped'));
  AssertEquals('', Statement.ColumnDeclaredType(Statement.ColumnIndex('untyped')));
  AssertTrue(Statement.AsMoment(Statement.ColumnIndex('moment'), Moment));
  AssertEquals('46365.3541666667', DbFloatText(Moment));
  AssertTrue(Statement.AsMoment(Statement.ColumnIndex('day'), Moment));
  AssertEquals('46365', DbFloatText(Moment));
  AssertTrue('a text is not a moment', not Statement.AsMoment(Statement.ColumnIndex('untyped'), Moment));
  AssertEquals('2026-12-09T08:30:00', Statement.DateTimeOf('moment').ToString());
  AssertEquals('2026-12-09', Statement.DateOf('moment').ToString());
  AssertEquals('08:30:00', Statement.TimeOf('moment').ToString());
  AssertEquals('2026-12-09', Statement.DateOf('day').ToString());
  AssertTrue('a day alone is that day at midnight', Statement.AsDateTime(Statement.ColumnIndex('day'), Whole));
  AssertEquals('2026-12-09T00:00:00', Whole.ToString());
  AssertTrue('a day has no time', not Statement.AsTime(Statement.ColumnIndex('day'), Clock));
  AssertTrue('a text is not a date', not Statement.AsDate(Statement.ColumnIndex('untyped'), Day));
  AssertTrue(not Statement.Next());
  { the records go in as parameters and come back the same }
  Statement := FConnection.Prepare('update t set moment = :moment, day = :day, untyped = :clock where id = :id');
  Statement.BindDateTime('moment', MakeDateTime(MakeDate(1800, 6, 15), MakeTimeNano(23, 59, 58, 250000000)));
  Statement.BindDate('day', MakeDate(9999, 12, 31));
  Statement.BindTime('clock', MakeTime(6, 5, 4));
  Statement.BindInteger('id', 1);
  AssertEquals(1, Statement.Execute());
  Statement := FConnection.Prepare('select moment, day, untyped from t where day >= :day');
  Statement.BindDate('day', MakeDate(9999, 12, 31));
  AssertTrue(Statement.Next());
  AssertEquals('1800-06-15 23:59:58.250000', Statement.TextOf('moment'));
  Whole := Statement.DateTimeOf('moment');
  AssertEquals('1800-06-15T23:59:58', Whole.ToString());
  AssertEquals(250000000, Whole.Time.Nanosecond);
  AssertEquals('9999-12-31', Statement.DateOf('day').ToString());
  AssertEquals('06:05:04', Statement.TimeOf('untyped').ToString());
  AssertTrue(not Statement.Next());
  { an instant goes in as universal time and comes back the same; a far year does not fit one }
  Statement := FConnection.Prepare('update t set moment = :moment where id = :id');
  Statement.BindInstant('moment', MakeInstantUnixMillis(1765305015250));
  Statement.BindInteger('id', 1);
  AssertEquals(1, Statement.Execute());
  Statement := FConnection.Prepare('select moment, day from t where id = 1');
  AssertTrue(Statement.Next());
  AssertEquals('2025-12-09 18:30:15.250000', Statement.TextOf('moment'));
  AssertTrue(Statement.InstantOf('moment').ToUnixMillis() = 1765305015250);
  Message := '';
  try
    Statement.InstantOf('day');
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('the year 9999 does not fit an instant (1678-2261): read it as a date and time', Message);
end;

procedure TConnectionTests.NullValues;
var
  Statement: TDbStatement;
begin
  Fill();
  Statement := FConnection.Prepare('select note, amount, name from t where id = 2');
  AssertTrue(Statement.Next());
  AssertTrue(Statement.IsNullOf('note'));
  AssertTrue(Statement.IsNull(1));
  AssertTrue(not Statement.IsNullOf('name'));
  AssertEquals(DriverNull, Statement.ColumnType(0));
  AssertEquals('', Statement.AsText(0));
  AssertTrue(Statement.AsInteger(1) = 0);
end;

procedure TConnectionTests.RowsOneAfterTheOther;
var
  Statement: TDbStatement;
  Seen: string;
begin
  Fill();
  Statement := FConnection.Prepare('select name from t order by id');
  Seen := '';
  while Statement.Next() do
    Seen := Seen + Statement.AsText(0) + ';';
  AssertEquals('first;second;', Seen);
  AssertTrue('once the rows are over, Next stays false', not Statement.Next());
  { with no rows the columns are known all the same }
  Statement := FConnection.Prepare('select id, name from t where id > 100');
  AssertTrue(not Statement.Next());
  AssertEquals(2, Statement.ColumnCount());
  AssertEquals('name', Statement.ColumnName(1));
end;

procedure TConnectionTests.ColumnsByName;
var
  Statement: TDbStatement;
  Message: string;
begin
  Fill();
  Statement := FConnection.Prepare('select id as Number, name from t order by id');
  AssertTrue(Statement.Next());
  AssertEquals(0, Statement.ColumnIndex('NUMBER'));
  AssertEquals(1, Statement.ColumnIndex('Name'));
  AssertEquals(-1, Statement.ColumnIndex('other'));
  Message := '';
  try
    Statement.TextOf('other');
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('the result has no column "other"', Message);
end;

procedure TConnectionTests.ParametersByName;
var
  Statement: TDbStatement;
  Message: string;
begin
  Fill();
  { the same name twice, case-insensitive }
  Statement := FConnection.Prepare('select count(*) from t where name = :Name or note = :name');
  AssertTrue(Statement.HasParam('NAME'));
  AssertTrue(not Statement.HasParam('other'));
  Statement.BindText('name', 'first');
  AssertTrue(Statement.Next());
  AssertTrue(Statement.AsInteger(0) = 1);
  { a hostile value stays a value }
  Statement := FConnection.Prepare('select count(*) from t where name = :name');
  Statement.BindText('name', 'x'' or ''1''=''1');
  AssertTrue(Statement.Next());
  AssertTrue(Statement.AsInteger(0) = 0);
  Statement := FConnection.Prepare('select count(*) from t where name = :name');
  Message := '';
  try
    Statement.BindText('other', 'x');
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('the statement has no parameter :other', Message);
end;

procedure TConnectionTests.ExecuteAndLastId;
var
  Statement: TDbStatement;
begin
  Fill();
  AssertTrue(FConnection.LastId() = 2);
  Statement := FConnection.Prepare('update t set amount = :amount');
  Statement.BindInteger('amount', 7);
  AssertEquals(2, Statement.Execute());
  AssertTrue('after Execute the statement is closed', not Statement.IsOpen());
  Statement := FConnection.Prepare('delete from t where id = :id');
  Statement.BindInteger('id', 99);
  AssertEquals(0, Statement.Execute());
end;

procedure TConnectionTests.SqlErrors;
var
  Statement: TDbStatement;
  Message: string;
begin
  Fill();
  Message := '';
  try
    FConnection.Prepare('select * from missing_table');
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertTrue(Message, Pos('missing_table', Message) >= 0);
  AssertTrue('preparing a wrong statement does not spoil the connection', not FConnection.Failed);
  { a violated constraint: the error surfaces on execution, and the connection is marked }
  Statement := FConnection.Prepare('insert into t (name) values (:name)');
  Statement.BindText('name', 'first');
  Message := '';
  try
    Statement.Execute();
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertTrue(Message, Pos('UNIQUE', UpperCase(Message)) >= 0);
  AssertTrue(FConnection.Failed);
  AssertTrue(not Statement.IsOpen());
  AssertEquals('the connection still works', 2, CountRows(FConnection, 't'));
  Message := '';
  try
    FConnection.Exec('this is not sql');
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertTrue(Message <> '');
end;

procedure TConnectionTests.UsageErrors;
var
  Statement: TDbStatement;
  Message: string;
  Other: TDbConnection;
begin
  Fill();
  Message := '';
  try
    FConnection.Prepare('   ');
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('empty statement', Message);
  Statement := FConnection.Prepare('select name from t where id = :id');
  Message := '';
  try
    Statement.ColumnCount();
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('columns can be read after the first Next', Message);
  Statement.BindInteger('id', 100);
  AssertTrue(not Statement.Next());
  Message := '';
  try
    Statement.AsText(0);
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('no row to read', Message);
  Statement := FConnection.Prepare('select name from t where id = :id');
  Statement.BindInteger('id', 1);
  AssertTrue(Statement.Next());
  Message := '';
  try
    Statement.BindInteger('id', 2);
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('the statement has already been executed', Message);
  Other := Open(0);
  Other.Close();
  Other.Close();
  Message := '';
  try
    Other.Exec('select 1');
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('connection test is closed', Message);
end;

procedure TConnectionTests.Transactions;
var
  Message: string;
begin
  Fill();
  FConnection.BeginTransaction();
  AssertTrue(FConnection.InTransaction);
  FConnection.Exec('delete from t');
  AssertEquals(0, CountRows(FConnection, 't'));
  FConnection.Rollback();
  AssertTrue(not FConnection.InTransaction);
  AssertEquals(2, CountRows(FConnection, 't'));
  FConnection.BeginTransaction();
  FConnection.Exec('delete from t where id = 2');
  FConnection.Commit();
  AssertEquals(1, CountRows(FConnection, 't'));
  Message := '';
  try
    FConnection.Commit();
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('no transaction is open on test', Message);
  Message := '';
  try
    FConnection.Rollback();
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('no transaction is open on test', Message);
  FConnection.BeginTransaction();
  Message := '';
  try
    FConnection.BeginTransaction();
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('a transaction is already open on test', Message);
  FConnection.Rollback();
end;

procedure TConnectionTests.ReadOnlyTransactions;
var
  Message: string;
begin
  Fill();
  FConnection.BeginReadOnly();
  AssertTrue(FConnection.InTransaction);
  AssertTrue(FConnection.ReadOnly);
  AssertEquals(2, CountRows(FConnection, 't'));
  Message := '';
  try
    FConnection.Exec('delete from t');
  except
    on E: EDbError do
      Message := 'refused';
  end;
  AssertEquals('refused', Message);
  FConnection.Rollback();
  AssertTrue(not FConnection.InTransaction);
  AssertTrue(not FConnection.ReadOnly);
  AssertEquals(2, CountRows(FConnection, 't'));
  { after the end the same connection writes again, whichever way it ended }
  FConnection.Exec('delete from t where id = 2');
  AssertEquals(1, CountRows(FConnection, 't'));
  FConnection.BeginReadOnly();
  AssertEquals(1, CountRows(FConnection, 't'));
  FConnection.Commit();
  AssertTrue(not FConnection.ReadOnly);
  FConnection.Exec('delete from t');
  AssertEquals(0, CountRows(FConnection, 't'));
  { only one transaction at a time, read-only or not }
  FConnection.BeginTransaction();
  Message := '';
  try
    FConnection.BeginReadOnly();
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('a transaction is already open on test', Message);
  AssertTrue(not FConnection.ReadOnly);
  FConnection.Rollback();
end;

procedure TConnectionTests.OpenTransactionIsUndoneByClose;
begin
  Fill();
  FConnection.BeginTransaction();
  FConnection.Exec('delete from t');
  FConnection.Close();
  AssertTrue(FConnection.Closed);
  FConnection := Open(DbDefaultStatementTimeoutMs);
  AssertEquals(2, CountRows(FConnection, 't'));
end;

procedure TConnectionTests.TwoConnectionsOneFile;
var
  Other: TDbConnection;
  Message: string;
begin
  Fill();
  Other := Open(DbDefaultStatementTimeoutMs);
  Other.Exec('delete from t where id = 2');
  AssertEquals('what one connection writes the other one sees', 1, CountRows(FConnection, 't'));
  { foreign keys are on }
  Other.Exec('create table child (id integer primary key, parent integer references t(id))');
  Message := '';
  try
    Other.Exec('insert into child (parent) values (99)');
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertTrue(Message, Pos('FOREIGN KEY', UpperCase(Message)) >= 0);
  Other.Close();
end;

procedure TConnectionTests.LongStatementIsInterrupted;
const
  Endless = 'with recursive counter(n) as (select 1 union all select n + 1 from counter) select count(*) from counter';
var
  Quick: TDbConnection;
  Statement: TDbStatement;
  Message: string;
  Round: Int;
begin
  Quick := Open(100);
  { twice: the time restarts at each statement, the second does not find the first one's expired }
  for Round := 1 to 2 do
  begin
    Statement := Quick.Prepare('select 1');
    AssertTrue(Statement.Next());
    Statement.Close();
    Statement := Quick.Prepare(Endless);
    Message := '';
    try
      Statement.Next();
    except
      on E: EDbError do
        Message := E.Message;
    end;
    AssertTrue('interrupted: ' + Message, Pos('interrupt', Message) >= 0);
  end;
  Quick.Close();
end;

procedure TConnectionTests.PoolDoesNotKeepSqlite;
var
  Pool: TDbPool;
  Other: TDbConnection;
begin
  Pool := TDbPool.Create();
  AssertTrue(Pool.Take('test') = nil);
  Other := Open(DbDefaultStatementTimeoutMs);
  Pool.Give(Other);
  AssertEquals(0, Pool.IdleCount());
  AssertTrue(Other.Closed);
end;

procedure TConnectionTests.PoolKeepsSqliteWhenAsked;
var
  Pool: TDbPool;
  First, Again, Broken, InMemory: TDbConnection;
  Failed: Boolean;
begin
  Fill();
  Pool := TDbPool.Create();
  Pool.KeepSqlite := True;
  First := Open(DbDefaultStatementTimeoutMs);
  { a transaction left open is rolled back when the connection goes back }
  First.BeginTransaction();
  First.Exec('delete from t');
  Pool.Give(First);
  AssertEquals(1, Pool.IdleCount());
  AssertFalse(First.Closed);
  Again := Pool.Take('test');
  { the same connection comes back }
  AssertTrue(Again = First);
  AssertEquals(0, Pool.IdleCount());
  AssertFalse(Again.InTransaction);
  { the rows changed by the one who had it before are not counted again }
  AssertEquals(0, Again.Prepare('create table later (id integer primary key)').Execute());
  AssertEquals(2, Again.Prepare('update t set amount = 9').Execute());
  AssertEquals(CountRows(FConnection, 't'), CountRows(Again, 't'));
  { the rows deleted in the abandoned transaction are still there }
  AssertTrue(CountRows(Again, 't') > 0);
  { a timeout counted from opening starts again when the connection is taken }
  Again.DeadlinePerStatement := False;
  Pool.Give(Again);
  Again := Pool.Take('test');
  AssertTrue(CountRows(Again, 't') > 0);
  Pool.Give(Again);
  { a connection on which a statement failed is not kept }
  Broken := Open(DbDefaultStatementTimeoutMs);
  Failed := False;
  try
    Broken.Exec('select nothing from nowhere');
  except
    on E: EDbError do
      Failed := True;
  end;
  AssertTrue(Failed);
  Broken.MarkFailed();
  Pool.Give(Broken);
  AssertTrue(Broken.Closed);
  { a base in memory dies with its connection: keeping it would hand its data to someone else }
  InMemory := TDbConnection.Create('memory', DbParseTarget('memory', ':memory:'), DbDefaultStatementTimeoutMs,
    DbDefaultBusyTimeoutMs);
  Pool.Give(InMemory);
  AssertTrue(InMemory.Closed);
  AssertEquals(1, Pool.IdleCount());
  Pool.DropIdle('test');
  AssertEquals(0, Pool.IdleCount());
  { SQLite has a limit of its own }
  Pool.MaxIdle := 1;
  Pool.Give(Open(DbDefaultStatementTimeoutMs));
  Pool.Give(Open(DbDefaultStatementTimeoutMs));
  AssertEquals(1, Pool.IdleCount());
  Pool.MaxIdleSqlite := 3;
  Pool.Give(Open(DbDefaultStatementTimeoutMs));
  Pool.Give(Open(DbDefaultStatementTimeoutMs));
  Pool.Give(Open(DbDefaultStatementTimeoutMs));
  AssertEquals(3, Pool.IdleCount());
  Pool.DropIdle('test');
end;

procedure TConnectionTests.StatementsKeptPrepared;
const
  ByName = 'select id, note from t where name = :name';
var
  First, Second: TDbStatement;
  Failed: Boolean;
begin
  Fill();
  { nothing is kept unless asked }
  First := FConnection.Prepare(ByName);
  First.Close();
  AssertEquals(0, FConnection.KeptStatements());
  FConnection.StatementCache := 2;
  First := FConnection.Prepare(ByName);
  First.BindText('name', 'first');
  AssertTrue(First.Next());
  AssertEquals(1, Int(First.IntegerOf('id')));
  { closed in the middle of its rows, it is kept; the same text takes it back }
  First.Close();
  AssertEquals(1, FConnection.KeptStatements());
  First := FConnection.Prepare(ByName);
  AssertEquals(0, FConnection.KeptStatements());
  { the value bound the time before is not there: a parameter not given is null, no row }
  AssertFalse(First.Next());
  First.Close();
  First := FConnection.Prepare(ByName);
  First.BindText('name', 'second');
  AssertTrue(First.Next());
  AssertEquals(2, Int(First.IntegerOf('id')));
  { two open at once with the same text are two statements }
  Second := FConnection.Prepare(ByName);
  Second.BindText('name', 'first');
  AssertTrue(Second.Next());
  AssertEquals(1, Int(Second.IntegerOf('id')));
  AssertEquals(2, Int(First.IntegerOf('id')));
  First.Close();
  Second.Close();
  AssertEquals(2, FConnection.KeptStatements());
  { beyond the limit the least recently used goes }
  FConnection.Prepare('select count(*) as total from t').Close();
  AssertEquals(2, FConnection.KeptStatements());
  { Execute keeps the statement too, and the rows it changes are counted each time }
  AssertEquals(2, FConnection.Prepare('update t set amount = amount + 1').Execute());
  AssertEquals(2, FConnection.Prepare('update t set amount = amount + 1').Execute());
  { the schema changes between two uses: the kept statement sees the new column }
  First := FConnection.Prepare('select * from t');
  AssertTrue(First.Next());
  AssertEquals(10, First.ColumnCount());
  First.Close();
  FConnection.Exec('alter table t add column later text');
  First := FConnection.Prepare('select * from t');
  AssertTrue(First.Next());
  AssertEquals(11, First.ColumnCount());
  First.Close();
  { a statement that failed is not kept, and takes the others with it: the connection is marked }
  First := FConnection.Prepare('insert into t (name) values (:name)');
  First.BindText('name', 'first');
  Failed := False;
  try
    First.Execute();
  except
    on E: EDbError do
      Failed := True;
  end;
  AssertTrue(Failed);
  AssertEquals(0, FConnection.KeptStatements());
  { closing the connection lets them go }
  Second := FConnection.Prepare(ByName);
  Second.Close();
  FConnection.Close();
  AssertEquals(0, FConnection.KeptStatements());
end;

procedure TConnectionTests.SqliteKeepsNoMemoryStatistics;
begin
  { a connection is open and has run statements: with the statistics on this is thousands of bytes }
  Fill();
  AssertEquals(0, Int(SqliteMemoryUsed()));
end;

initialization
  RegisterTest(TConnectionTests);

end.
