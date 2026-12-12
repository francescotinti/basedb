{ Le stesse cose contro server veri, con BASEDB_TEST_PG, BASEDB_TEST_MYSQL (MariaDB) e
  BASEDB_TEST_MYSQL8 (MySQL): indirizzi come postgres://utente:parola@host:porta/base. La base
  viene sporcata con la tabella basedb_prova. Senza le variabili questi test non provano nulla. }
unit basedb.servers.tests;

interface

uses
  blaise.testing, SysUtils, StrUtils, basedb.values, basedb.target, basedb.postgres, basedb.mysql, basedb.connection;

type
  TServersTests = class(TTestCase)
  private
    procedure Common(const Variable, CreateTable: string);
    procedure Unreachable(const Address: string);
  published
    procedure Postgres;
    procedure PostgresDroppedConnection;
    procedure MariaDb;
    procedure Mysql;
  end;

implementation

const
  { apice, barra rovesciata prima dell'apice, virgolette, commento, più istruzioni: tutto deve
    restare un valore }
  Hostile = 'Zoë 日本 😀 x'', 1); drop table basedb_prova; -- \'' " \';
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
  Statement := Connection.Prepare('select count(*) as quante from basedb_prova');
  Statement.Next();
  Result := Int(Statement.IntegerOf('quante'));
  Statement.Close();
end;

procedure TServersTests.Common(const Variable, CreateTable: string);
var
  Address, Message: string;
  Connection, Second: TDbConnection;
  Statement, Writing: TDbStatement;
  Pool: TDbPool;
  Moment: Float64;
  Rows: Int;
begin
  Address := DbEnvironment(Variable);
  if Address = '' then
    Exit;
  Connection := OpenServer(Address);
  Connection.Exec('drop table if exists basedb_prova');
  Connection.Exec(CreateTable);
  Statement := Connection.Prepare('insert into basedb_prova (nome, quanti, prezzo, reale, quando) '
    + 'values (:nome, :quanti, :prezzo, :reale, cast(:quando as datetime))');
  if Connection.Kind = dkPostgres then
    Statement := Connection.Prepare('insert into basedb_prova (nome, quanti, prezzo, reale, quando) '
      + 'values (:nome, :quanti, :prezzo, :reale, cast(:quando as timestamp))');
  Statement.BindText('nome', Hostile);
  Statement.BindInteger('quanti', 5000000000);
  Statement.BindFloat('prezzo', 166.7);
  Statement.BindFloat('reale', 0.1 + 0.2);
  Statement.BindText('quando', '2026-12-09 18:30:15');
  AssertEquals(Variable, 1, Statement.Execute());
  AssertTrue(Variable, Connection.LastId() = 1);
  Statement := Connection.Prepare('insert into basedb_prova (nome, quanti) values (:nome, :quanti)');
  Statement.BindText('nome', Greedy);
  Statement.BindNull('quanti');
  AssertEquals(Variable, 1, Statement.Execute());
  { i valori ostili sono rimasti valori: due righe, la tabella c'è, e si ritrovano identici }
  AssertEquals(Variable, 2, CountRows(Connection));
  Statement := Connection.Prepare('select * from basedb_prova where nome = :nome');
  Statement.BindText('nome', Hostile);
  AssertTrue(Variable, Statement.Next());
  AssertEquals(Variable, 6, Statement.ColumnCount());
  AssertEquals(Variable, Hostile, Statement.TextOf('nome'));
  AssertTrue(Variable + ': un intero oltre i 32 bit', Statement.IntegerOf('quanti') = 5000000000);
  AssertEquals(Variable, '166.7', DbFloatText(Statement.FloatOf('prezzo')));
  AssertTrue(Variable, Statement.FloatOf('reale') = 0.1 + 0.2);
  AssertTrue(Variable, Statement.AsMoment(Statement.ColumnIndex('quando'), Moment));
  AssertEquals(Variable, '46365.7710069444', DbFloatText(Moment));
  AssertTrue(Variable, not Statement.Next());
  Statement := Connection.Prepare('select id, quanti from basedb_prova where nome = :nome');
  Statement.BindText('nome', Greedy);
  AssertTrue(Variable, Statement.Next());
  AssertTrue(Variable, Statement.IntegerOf('id') = 2);
  AssertTrue(Variable, Statement.IsNullOf('quanti'));
  AssertTrue(Variable + ': il valore non ha allargato la ricerca', not Statement.Next());
  { un valore che prova a chiudere il testo non trova nulla, invece di trovare tutto }
  Statement := Connection.Prepare('select count(*) as quante from basedb_prova where nome = :nome');
  Statement.BindText('nome', 'x'' or ''1''=''1');
  AssertTrue(Variable, Statement.Next());
  AssertTrue(Variable, Statement.IntegerOf('quante') = 0);
  { una scrittura mentre si scorrono le righe di una select sulla stessa connessione }
  Statement := Connection.Prepare('select id from basedb_prova order by id');
  Rows := 0;
  while Statement.Next() do
  begin
    Writing := Connection.Prepare('update basedb_prova set quanti = :quanti where id = :id');
    Writing.BindInteger('quanti', 5);
    Writing.BindInteger('id', Statement.IntegerOf('id'));
    AssertEquals(Variable, 1, Writing.Execute());
    Rows := Rows + 1;
  end;
  AssertEquals(Variable, 2, Rows);
  { transazioni }
  Connection.BeginTransaction();
  Connection.Exec('delete from basedb_prova');
  Connection.Rollback();
  AssertEquals(Variable, 2, CountRows(Connection));
  { una connessione sana si tiene da parte e si riprende, la stessa }
  Pool := TDbPool.Create();
  AssertTrue(Variable, Pool.Take('server') = nil);
  Pool.Give(Connection);
  AssertEquals(Variable, 1, Pool.IdleCount());
  Second := Pool.Take('SERVER');
  AssertTrue(Variable, Second = Connection);
  AssertEquals(Variable, 0, Pool.IdleCount());
  { una transazione lasciata aperta si annulla quando la connessione torna da parte }
  Second.BeginTransaction();
  Second.Exec('delete from basedb_prova');
  Pool.Give(Second);
  AssertEquals(Variable, 1, Pool.IdleCount());
  Connection := Pool.Take('server');
  AssertTrue(Variable, not Connection.InTransaction);
  AssertEquals(Variable, 2, CountRows(Connection));
  { una chiave doppia: l'errore si riconosce, e la connessione su cui è fallita non si tiene }
  Message := '';
  try
    Statement := Connection.Prepare('insert into basedb_prova (nome) values (:nome)');
    Statement.BindText('nome', Hostile);
    Statement.Execute();
  except
    on E: EDbError do
      Message := E.Message;
  end;
  if Connection.Kind = dkPostgres then
    AssertEquals(Variable + ': ' + Message, '23505', PgSqlState(Message))
  else
    AssertEquals(Variable + ': ' + Message, 1062, MysqlErrorCode(Message));
  AssertTrue(Variable, Connection.Failed);
  Pool.Give(Connection);
  AssertEquals(Variable, 0, Pool.IdleCount());
  AssertTrue(Variable, Connection.Closed);
  { MaxIdle = 0: nessun riuso }
  Connection := OpenServer(Address);
  Connection.Exec('drop table basedb_prova');
  Pool.MaxIdle := 0;
  Pool.Give(Connection);
  AssertEquals(Variable, 0, Pool.IdleCount());
  AssertTrue(Variable, Connection.Closed);
end;

{ Un indirizzo che non risponde: l'errore non riporta la parola d'ordine. }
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
  AssertTrue(Message, Pos('parola-molto-segreta', Message) < 0);
end;

procedure TServersTests.Postgres;
begin
  if DbEnvironment('BASEDB_TEST_PG') = '' then
    Exit;
  Common('BASEDB_TEST_PG', 'create table basedb_prova (id serial primary key, nome text not null unique, '
    + 'quanti bigint, prezzo numeric(10,2), reale double precision, quando timestamp)');
  Unreachable('postgres://ada:parola-molto-segreta@127.0.0.1:1/base');
end;

{ Il server chiude la connessione mentre è tenuta da parte: fallisce il primo uso di quella
  ripresa, e le altre con lo stesso nome si buttano. }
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
    Statement := First.Prepare('select pg_terminate_backend(pg_backend_pid()) as chiusa');
    Statement.Next();
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertTrue('la connessione è caduta', Message <> '');
  AssertTrue(First.Failed);
  AssertEquals('le altre tenute da parte sono state buttate', 0, Pool.IdleCount());
  Pool.Give(First);
  AssertEquals(0, Pool.IdleCount());
  { una connessione nuova, usata con successo, non butta le altre se poi fallisce }
  First := OpenServer(Address);
  Second := OpenServer(Address);
  Pool.Give(Second);
  First.Exec('select 1');
  Message := '';
  try
    First.Exec('select * from tabella_che_non_esiste');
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
  Common('BASEDB_TEST_MYSQL', 'create table basedb_prova (id integer auto_increment primary key, '
    + 'nome varchar(190) not null unique, quanti bigint, prezzo decimal(10,2), reale double, quando datetime) '
    + 'default charset=utf8mb4');
  Unreachable('mysql://ada:parola-molto-segreta@127.0.0.1:1/base');
end;

procedure TServersTests.Mysql;
begin
  Common('BASEDB_TEST_MYSQL8', 'create table basedb_prova (id integer auto_increment primary key, '
    + 'nome varchar(190) not null unique, quanti bigint, prezzo decimal(10,2), reale double, quando datetime) '
    + 'default charset=utf8mb4');
end;

initialization
  RegisterTest(TServersTests);

end.
