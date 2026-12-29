{ The same things against real servers, with BASEDB_TEST_PG, BASEDB_TEST_MYSQL (MariaDB) and
  BASEDB_TEST_MYSQL8 (MySQL): addresses like postgres://user:password@host:port/database. The
  database is dirtied with the table basedb_test. Without the variables these tests check
  nothing. }
unit basedb.servers.tests;

interface

uses
  blaise.testing, SysUtils, StrUtils, DateUtils, basedb.values, basedb.target, basedb.postgres, basedb.mysql, basedb.connection;

type
  TServersTests = class(TTestCase)
  private
    procedure Common(const Variable, CreateTable: string);
    procedure Unreachable(const Address: string);
  published
    procedure Postgres;
    procedure PostgresDroppedConnection;
    procedure PostgresStatementsKept;
    procedure MariaDb;
    procedure Mysql;
    procedure MysqlStatementsKept;
  end;

implementation

const
  { quote, backslash before the quote, double quotes, comment, several statements: everything
    must stay a value }
  Hostile = 'Zoë 日本 😀 x'', 1); drop table basedb_test; -- \'' " \';
  Greedy = 'a' + #92 + #39 + ' or 1=1 -- ' + #92;

function OpenServer(const Address: string): TDbConnection;
var
  Target: TDbTarget;
begin
  Target := DbParseTarget('server', Address);
  DbLoadDriver(Target.Kind);
  Result := TDbConnection.Create('server', Target, DbDefaultStatementTimeoutMs, DbDefaultBusyTimeoutMs);
end;

function CountRows(Connection: TDbConnection): Int;
var
  Statement: TDbStatement;
begin
  Statement := Connection.Prepare('select count(*) as total from basedb_test');
  Statement.Next();
  Result := Int(Statement.IntegerOf('total'));
  Statement.Close();
end;

procedure TServersTests.Common(const Variable, CreateTable: string);
var
  Address, Message, State: string;
  Code: Int;
  Connection, Second: TDbConnection;
  Statement, Writing: TDbStatement;
  Pool: TDbPool;
  Moment: Float64;
  Whole: TDateTime;
  Rows: Int;
begin
  Address := DbEnvironment(Variable);
  if Address = '' then
    Exit;
  Connection := OpenServer(Address);
  Connection.Exec('drop table if exists basedb_test');
  Connection.Exec(CreateTable);
  Statement := Connection.Prepare('insert into basedb_test (name, quantity, price, ratio, moment) '
    + 'values (:name, :quantity, :price, :ratio, cast(:moment as datetime))');
  if Connection.Kind = dkPostgres then
    Statement := Connection.Prepare('insert into basedb_test (name, quantity, price, ratio, moment) '
      + 'values (:name, :quantity, :price, :ratio, cast(:moment as timestamp))');
  Statement.BindText('name', Hostile);
  Statement.BindInteger('quantity', 5000000000);
  Statement.BindFloat('price', 166.7);
  Statement.BindFloat('ratio', 0.1 + 0.2);
  Statement.BindText('moment', '2026-12-09 18:30:15');
  AssertEquals(Variable, 1, Statement.Execute());
  AssertTrue(Variable, Connection.LastId() = 1);
  Statement := Connection.Prepare('insert into basedb_test (name, quantity) values (:name, :quantity)');
  Statement.BindText('name', Greedy);
  Statement.BindNull('quantity');
  AssertEquals(Variable, 1, Statement.Execute());
  { the hostile values stayed values: two rows, the table is there, and they come back identical }
  AssertEquals(Variable, 2, CountRows(Connection));
  Statement := Connection.Prepare('select * from basedb_test where name = :name');
  Statement.BindText('name', Hostile);
  AssertTrue(Variable, Statement.Next());
  AssertEquals(Variable, 6, Statement.ColumnCount());
  AssertEquals(Variable, Hostile, Statement.TextOf('name'));
  AssertTrue(Variable + ': an integer beyond 32 bits', Statement.IntegerOf('quantity') = 5000000000);
  AssertEquals(Variable, '166.7', DbFloatText(Statement.FloatOf('price')));
  AssertTrue(Variable, Statement.FloatOf('ratio') = 0.1 + 0.2);
  AssertTrue(Variable, Statement.AsMoment(Statement.ColumnIndex('moment'), Moment));
  AssertEquals(Variable, '46365.7710069444', DbFloatText(Moment));
  AssertEquals(Variable, '2026-12-09T18:30:15', Statement.DateTimeOf('moment').ToString());
  AssertTrue(Variable, not Statement.Next());
  Statement := Connection.Prepare('select id, quantity from basedb_test where name = :name');
  Statement.BindText('name', Greedy);
  AssertTrue(Variable, Statement.Next());
  AssertTrue(Variable, Statement.IntegerOf('id') = 2);
  AssertTrue(Variable, Statement.IsNullOf('quantity'));
  AssertTrue(Variable + ': the value did not widen the search', not Statement.Next());
  { the dates of DateUtils go in as parameters, with no cast in the SQL, and come back the same }
  Connection.Exec('drop table if exists basedb_dates');
  if Connection.Kind = dkPostgres then
    Connection.Exec('create table basedb_dates (id integer primary key, day date, clock time, moment timestamp)')
  else
    Connection.Exec('create table basedb_dates (id integer primary key, day date, clock time, moment datetime(3))');
  Statement := Connection.Prepare('insert into basedb_dates (id, day, clock, moment) values (:id, :day, :clock, :moment)');
  Statement.BindInteger('id', 1);
  Statement.BindDate('day', MakeDate(2024, 2, 29));
  Statement.BindTime('clock', MakeTime(8, 30, 15));
  Statement.BindDateTime('moment', MakeDateTime(MakeDate(2026, 12, 9), MakeTimeNano(18, 30, 15, 250000000)));
  AssertEquals(Variable, 1, Statement.Execute());
  Statement := Connection.Prepare('select day, clock, moment from basedb_dates where day >= :day and moment < :moment');
  Statement.BindDate('day', MakeDate(2024, 2, 29));
  Statement.BindDateTime('moment', MakeDateTime(MakeDate(2026, 12, 10), MakeTime(0, 0, 0)));
  AssertTrue(Variable, Statement.Next());
  AssertEquals(Variable, '2024-02-29', Statement.DateOf('day').ToString());
  AssertEquals(Variable, '08:30:15', Statement.TimeOf('clock').ToString());
  Whole := Statement.DateTimeOf('moment');
  AssertEquals(Variable, '2026-12-09T18:30:15', Whole.ToString());
  AssertEquals(Variable, 250000000, Whole.Time.Nanosecond);
  AssertTrue(Variable, not Statement.Next());
  Connection.Exec('drop table basedb_dates');
  { an instant: a point in time, whatever the zone of the session }
  if Connection.Kind = dkPostgres then
    Connection.Exec('create table basedb_dates (id integer primary key, seen timestamp with time zone)')
  else
    Connection.Exec('create table basedb_dates (id integer primary key, seen datetime(3))');
  Statement := Connection.Prepare('insert into basedb_dates (id, seen) values (:id, :seen)');
  Statement.BindInteger('id', 1);
  Statement.BindInstant('seen', MakeInstantUnixMillis(1765305015250));
  AssertEquals(Variable, 1, Statement.Execute());
  Statement := Connection.Prepare('select seen from basedb_dates where seen = :seen');
  Statement.BindInstant('seen', MakeInstantUnixMillis(1765305015250));
  AssertTrue(Variable, Statement.Next());
  AssertTrue(Variable, Statement.InstantOf('seen').ToUnixMillis() = 1765305015250);
  if Connection.Kind = dkPostgres then
  begin
    Statement := Connection.Prepare('select cast(:written as timestamp with time zone) as seen');
    Statement.BindText('written', '2025-12-09 20:30:15.25+02');
    AssertTrue(Variable, Statement.Next());
    AssertTrue(Variable, Statement.InstantOf('seen').ToUnixMillis() = 1765305015250);
  end;
  Connection.Exec('drop table basedb_dates');
  { a value that tries to close the text finds nothing, instead of finding everything }
  Statement := Connection.Prepare('select count(*) as total from basedb_test where name = :name');
  Statement.BindText('name', 'x'' or ''1''=''1');
  AssertTrue(Variable, Statement.Next());
  AssertTrue(Variable, Statement.IntegerOf('total') = 0);
  { a write while scrolling the rows of a select on the same connection }
  Statement := Connection.Prepare('select id from basedb_test order by id');
  Rows := 0;
  while Statement.Next() do
  begin
    Writing := Connection.Prepare('update basedb_test set quantity = :quantity where id = :id');
    Writing.BindInteger('quantity', 5);
    Writing.BindInteger('id', Statement.IntegerOf('id'));
    AssertEquals(Variable, 1, Writing.Execute());
    Rows := Rows + 1;
  end;
  AssertEquals(Variable, 2, Rows);
  { transactions }
  Connection.BeginTransaction();
  Connection.Exec('delete from basedb_test');
  Connection.Rollback();
  AssertEquals(Variable, 2, CountRows(Connection));
  { a transaction that only reads: the engine refuses the write (on a connection of its own:
    a refused statement marks the connection as failed) }
  Second := OpenServer(Address);
  Second.BeginReadOnly();
  AssertTrue(Variable, Second.ReadOnly);
  AssertEquals(Variable, 2, CountRows(Second));
  Message := '';
  try
    Second.Exec('delete from basedb_test');
  except
    on E: EDbError do
      Message := 'refused';
  end;
  AssertEquals(Variable, 'refused', Message);
  Second.Rollback();
  AssertTrue(Variable, not Second.ReadOnly);
  AssertEquals(Variable, 2, CountRows(Second));
  { the next transaction on the same connection writes }
  Second.BeginTransaction();
  Second.Exec('update basedb_test set quantity = quantity');
  Second.Rollback();
  Second.BeginReadOnly();
  Second.Commit();
  Second.Close();
  { a healthy connection is pooled and taken back, the same one }
  Pool := TDbPool.Create();
  AssertTrue(Variable, Pool.Take('server') = nil);
  Pool.Give(Connection);
  AssertEquals(Variable, 1, Pool.IdleCount());
  Second := Pool.Take('SERVER');
  AssertTrue(Variable, Second = Connection);
  AssertEquals(Variable, 0, Pool.IdleCount());
  { a transaction left open is rolled back when the connection returns to the pool }
  Second.BeginTransaction();
  Second.Exec('delete from basedb_test');
  Pool.Give(Second);
  AssertEquals(Variable, 1, Pool.IdleCount());
  Connection := Pool.Take('server');
  AssertTrue(Variable, not Connection.InTransaction);
  AssertEquals(Variable, 2, CountRows(Connection));
  { a duplicate key: the error is recognised, and the connection it failed on is not kept }
  Message := '';
  State := '';
  Code := 0;
  try
    Statement := Connection.Prepare('insert into basedb_test (name) values (:name)');
    Statement.BindText('name', Hostile);
    Statement.Execute();
  except
    on E: EDbError do
    begin
      Message := E.Message;
      State := E.SqlState;
      Code := E.NativeCode;
    end;
  end;
  if Connection.Kind = dkPostgres then
  begin
    AssertEquals(Variable + ': ' + Message, '23505', PgSqlState(Message));
    AssertEquals(Variable, '23505', State);
  end
  else
  begin
    AssertEquals(Variable + ': ' + Message, 1062, MysqlErrorCode(Message));
    AssertEquals(Variable, 1062, Code);
  end;
  AssertTrue(Variable, Connection.Failed);
  Pool.Give(Connection);
  AssertEquals(Variable, 0, Pool.IdleCount());
  AssertTrue(Variable, Connection.Closed);
  { MaxIdle = 0: no reuse }
  Connection := OpenServer(Address);
  Connection.Exec('drop table basedb_test');
  Pool.MaxIdle := 0;
  Pool.Give(Connection);
  AssertEquals(Variable, 0, Pool.IdleCount());
  AssertTrue(Variable, Connection.Closed);
end;

{ An address that does not answer: the error does not reveal the password. }
procedure TServersTests.Unreachable(const Address: string);
var
  Message: string;
begin
  Message := '';
  try
    OpenServer(Address);
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertTrue(Address, Message <> '');
  AssertTrue(Message, Pos('very-secret-password', Message) < 0);
end;

procedure TServersTests.Postgres;
begin
  if DbEnvironment('BASEDB_TEST_PG') = '' then
    Exit;
  Common('BASEDB_TEST_PG', 'create table basedb_test (id serial primary key, name text not null unique, '
    + 'quantity bigint, price numeric(10,2), ratio double precision, moment timestamp)');
  Unreachable('postgres://ada:very-secret-password@127.0.0.1:1/base');
end;

{ The server closes the connection while it is pooled: the first use of the reused one
  fails, and the others with the same name are discarded. }
procedure TServersTests.PostgresDroppedConnection;
var
  Address, Message: string;
  First, Second, Third: TDbConnection;
  Statement: TDbStatement;
  Pool: TDbPool;
begin
  Address := DbEnvironment('BASEDB_TEST_PG');
  if Address = '' then
    Exit;
  Pool := TDbPool.Create();
  First := OpenServer(Address);
  Second := OpenServer(Address);
  Third := OpenServer(Address);
  Pool.Give(First);
  Pool.Give(Second);
  Pool.Give(Third);
  AssertEquals(3, Pool.IdleCount());
  First := Pool.Take('server');
  AssertEquals(2, Pool.IdleCount());
  Message := '';
  try
    Statement := First.Prepare('select pg_terminate_backend(pg_backend_pid()) as closed');
    Statement.Next();
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertTrue('the connection was dropped', Message <> '');
  AssertTrue(First.Failed);
  AssertEquals('the other pooled ones were discarded', 0, Pool.IdleCount());
  Pool.Give(First);
  AssertEquals(0, Pool.IdleCount());
  { a new connection, used successfully, does not discard the others if it then fails }
  First := OpenServer(Address);
  Second := OpenServer(Address);
  Pool.Give(Second);
  First.Exec('select 1');
  Message := '';
  try
    First.Exec('select * from table_that_does_not_exist');
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertEquals('42P01', PgSqlState(Message));
  AssertEquals(1, Pool.IdleCount());
  First.Close();
  Pool.DropIdle('server');
  AssertEquals(0, Pool.IdleCount());
end;

procedure TServersTests.MariaDb;
begin
  if DbEnvironment('BASEDB_TEST_MYSQL') = '' then
    Exit;
  Common('BASEDB_TEST_MYSQL', 'create table basedb_test (id integer auto_increment primary key, '
    + 'name varchar(190) not null unique, quantity bigint, price decimal(10,2), ratio double, moment datetime) '
    + 'default charset=utf8mb4');
  Unreachable('mysql://ada:very-secret-password@127.0.0.1:1/base');
end;

procedure TServersTests.Mysql;
begin
  Common('BASEDB_TEST_MYSQL8', 'create table basedb_test (id integer auto_increment primary key, '
    + 'name varchar(190) not null unique, quantity bigint, price decimal(10,2), ratio double, moment datetime) '
    + 'default charset=utf8mb4');
end;

function PreparedOnServer(Connection: TDbConnection): Int;
var
  Counting: TDbStatement;
begin
  Connection.StatementCache := 0;
  Counting := Connection.Prepare('select count(*) as many from pg_prepared_statements');
  Counting.Next();
  Result := Int(Counting.IntegerOf('many'));
  Counting.Close();
  Connection.StatementCache := 4;
end;

{ PostgreSQL: a kept statement is prepared on the server from its second use; the first goes
  whole, so that a statement used once costs nothing more. }
procedure TServersTests.PostgresStatementsKept;
const
  ByName = 'select id, name from basedb_kept where name = :name';
  ById = 'select name from basedb_kept where id = :id';
var
  Round: Int;
  Connection: TDbConnection;
  First, Second: TDbStatement;
  Refused: Boolean;
begin
  if DbEnvironment('BASEDB_TEST_PG') = '' then
    Exit;
  Connection := OpenServer(DbEnvironment('BASEDB_TEST_PG'));
  Connection.Exec('drop table if exists basedb_kept');
  Connection.Exec('create table basedb_kept (id serial primary key, name text not null)');
  Connection.StatementCache := 4;
  First := Connection.Prepare('insert into basedb_kept (name) values (:name)');
  First.BindText('name', 'row 1');
  AssertEquals(1, First.Execute());
  AssertEquals(1, Connection.KeptStatements());
  AssertEquals(0, PreparedOnServer(Connection));
  for Round := 2 to 3 do
  begin
    First := Connection.Prepare('insert into basedb_kept (name) values (:name)');
    First.BindText('name', 'row ' + IntToStr(Round));
    AssertEquals(1, First.Execute());
  end;
  AssertEquals(1, PreparedOnServer(Connection));
  { the value bound before is not there (null: no row) }
  for Round := 1 to 3 do
  begin
    First := Connection.Prepare(ByName);
    if Round <> 2 then
      First.BindText('name', 'row 2');
    AssertEquals(Round <> 2, First.Next());
    First.Close();
  end;
  AssertEquals(2, PreparedOnServer(Connection));
  { two at once with the same text }
  First := Connection.Prepare(ByName);
  First.BindText('name', 'row 3');
  Second := Connection.Prepare(ByName);
  Second.BindText('name', 'row 1');
  AssertTrue(First.Next());
  AssertTrue(Second.Next());
  AssertEquals(3, Int(First.IntegerOf('id')));
  AssertEquals(1, Int(Second.IntegerOf('id')));
  First.Close();
  Second.Close();
  { other types than the ones the server prepared it with: a number, then nothing }
  for Round := 1 to 2 do
  begin
    First := Connection.Prepare(ById);
    First.BindInteger('id', 2);
    AssertTrue(First.Next());
    AssertEquals('row 2', First.TextOf('name'));
    First.Close();
  end;
  First := Connection.Prepare(ById);
  First.BindNull('id');
  AssertFalse(First.Next());
  First.Close();
  { the table changes between two uses }
  for Round := 1 to 2 do
  begin
    First := Connection.Prepare('select * from basedb_kept order by id');
    AssertTrue(First.Next());
    AssertEquals(2, First.ColumnCount());
    First.Close();
  end;
  Connection.Exec('alter table basedb_kept add column later text');
  First := Connection.Prepare('select * from basedb_kept order by id');
  AssertTrue(First.Next());
  AssertEquals(3, First.ColumnCount());
  AssertEquals('row 1', First.TextOf('name'));
  First.Close();
  { the ones pushed out of the cache are released on the server too }
  for Round := 1 to 6 do
  begin
    First := Connection.Prepare('select ' + IntToStr(Round) + ' as one');
    First.Next();
    First.Close();
    First := Connection.Prepare('select ' + IntToStr(Round) + ' as one');
    First.Next();
    First.Close();
  end;
  AssertEquals(4, Connection.KeptStatements());
  AssertEquals(4, PreparedOnServer(Connection));
  { a statement that fails (a text against a number) : the connection is no longer one to keep,
    so nothing stays, but the next statement works }
  First := Connection.Prepare(ById);
  First.BindText('id', '3');
  Refused := False;
  try
    First.Next();
  except
    on Failure: Exception do
      Refused := True;
  end;
  AssertTrue(Refused);
  First.Close();
  First := Connection.Prepare(ById);
  First.BindInteger('id', 1);
  AssertTrue(First.Next());
  First.Close();
  AssertEquals(0, Connection.KeptStatements());
  Connection.Exec('drop table basedb_kept');
  Connection.Close();
  AssertEquals(0, Connection.KeptStatements());
end;

{ Statements kept prepared on the server: reuse, values that do not stay, two at once, rows changed,
  and a table that changes between two uses. }
procedure TServersTests.MysqlStatementsKept;
const
  Variables: array[0..1] of string = ('BASEDB_TEST_MYSQL', 'BASEDB_TEST_MYSQL8');
  ByName = 'select id, name from basedb_kept where name = :name';
var
  Server, Round: Int;
  Connection: TDbConnection;
  First, Second: TDbStatement;
begin
  for Server := 0 to 1 do
    if DbEnvironment(Variables[Server]) <> '' then
    begin
      Connection := OpenServer(DbEnvironment(Variables[Server]));
      Connection.Exec('drop table if exists basedb_kept');
      Connection.Exec('create table basedb_kept (id integer auto_increment primary key, name varchar(190) not null)');
      Connection.StatementCache := 4;
      for Round := 1 to 3 do
      begin
        First := Connection.Prepare('insert into basedb_kept (name) values (:name)');
        First.BindText('name', 'row ' + IntToStr(Round));
        AssertEquals(1, First.Execute());
      end;
      AssertEquals(1, Connection.KeptStatements());
      First := Connection.Prepare(ByName);
      First.BindText('name', 'row 2');
      AssertTrue(First.Next());
      AssertEquals(2, Int(First.IntegerOf('id')));
      First.Close();
      AssertEquals(2, Connection.KeptStatements());
      { taken back: the value bound before is not there (null: no row) }
      First := Connection.Prepare(ByName);
      AssertEquals(1, Connection.KeptStatements());
      AssertFalse(First.Next());
      First.Close();
      { two at once with the same text }
      First := Connection.Prepare(ByName);
      First.BindText('name', 'row 3');
      Second := Connection.Prepare(ByName);
      Second.BindText('name', 'row 1');
      AssertTrue(First.Next());
      AssertTrue(Second.Next());
      AssertEquals(3, Int(First.IntegerOf('id')));
      AssertEquals(1, Int(Second.IntegerOf('id')));
      First.Close();
      Second.Close();
      { a statement never executed has nothing on the server: it is not kept }
      Connection.Prepare('select 1 as one').Close();
      AssertEquals(3, Connection.KeptStatements());
      { the table changes between two uses }
      First := Connection.Prepare('select * from basedb_kept order by id');
      AssertTrue(First.Next());
      AssertEquals(2, First.ColumnCount());
      First.Close();
      Connection.Exec('alter table basedb_kept add column later varchar(20)');
      First := Connection.Prepare('select * from basedb_kept order by id');
      AssertTrue(First.Next());
      AssertEquals(3, First.ColumnCount());
      AssertEquals('row 1', First.TextOf('name'));
      First.Close();
      First := Connection.Prepare(ByName);
      First.BindText('name', 'row 2');
      AssertTrue(First.Next());
      First.Close();
      Connection.Exec('drop table basedb_kept');
      Connection.Close();
      AssertEquals(0, Connection.KeptStatements());
    end;
end;

initialization
  RegisterTest(TServersTests);

end.
