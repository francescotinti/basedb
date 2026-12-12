{ Connessione e istruzioni sopra SQLite, su un file in una cartella temporanea: parametri e colonne
  coi loro tipi, NULL, errori, transazioni, tempo massimo, ciò che resta dopo Close. }
unit basedb.connection.tests;

interface

uses
  blaise.testing, SysUtils, StrUtils, IO.Files, basedb.values, basedb.driver, basedb.target, basedb.connection;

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
    procedure OpenTransactionIsUndoneByClose;
    procedure TwoConnectionsOneFile;
    procedure LongStatementIsInterrupted;
    procedure PoolDoesNotKeepSqlite;
  end;

implementation

function TConnectionTests.Open(TimeoutMs: Int): TDbConnection;
begin
  Result := TDbConnection.Create('prova', DbParseTarget('prova', FFolder + '/prova.sqlite'), TimeoutMs,
    DbDefaultBusyTimeoutMs);
end;

procedure TConnectionTests.SetUp;
begin
  FFolder := ExcludeTrailingPathDelimiter(GetTempDir()) + '/basedb-' + IntToStr(GetProcessID());
  ForceDirectories(FFolder);
  if GetFileKind(FFolder + '/prova.sqlite', True) = fkFile then
    DeleteFile(FFolder + '/prova.sqlite');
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
  FConnection.Exec('create table t (id integer primary key, testo text, intero integer, reale real, '
    + 'booleano boolean, quando datetime, giorno date, senza, grande bigint, nome text unique)');
  Statement := FConnection.Prepare('insert into t (testo, intero, reale, booleano, quando, giorno, senza, grande, nome) '
    + 'values (:testo, :intero, :reale, :booleano, :quando, :giorno, :senza, :grande, :nome)');
  Statement.BindText('testo', 'Zoë <b> '' ; --');
  Statement.BindInteger('intero', 42);
  Statement.BindFloat('reale', 2.5);
  Statement.BindBoolean('booleano', True);
  Statement.BindText('quando', '2026-12-09 08:30:00');
  Statement.BindText('giorno', '2026-12-09');
  Statement.BindText('senza', 'libero');
  Statement.BindInteger('grande', 5000000000);
  Statement.BindText('nome', 'primo');
  AssertEquals(1, Statement.Execute());
  Statement := FConnection.Prepare('insert into t (testo, nome) values (:testo, :nome)');
  Statement.BindNull('testo');
  Statement.BindText('nome', 'secondo');
  AssertEquals(1, Statement.Execute());
end;

function TConnectionTests.CountRows(Connection: TDbConnection; const Table: string): Int;
var
  Statement: TDbStatement;
begin
  Statement := Connection.Prepare('select count(*) as quante from ' + Table);
  AssertTrue(Statement.Next());
  Result := Int(Statement.IntegerOf('quante'));
  Statement.Close();
end;

procedure TConnectionTests.ValuesKeepTheirType;
var
  Statement: TDbStatement;
  Moment: Float64;
begin
  Fill();
  Statement := FConnection.Prepare('select * from t where id = :id');
  Statement.BindInteger('id', 1);
  AssertTrue(Statement.Next());
  AssertEquals(10, Statement.ColumnCount());
  AssertEquals('Zoë <b> '' ; --', Statement.TextOf('testo'));
  AssertTrue(Statement.IntegerOf('intero') = 42);
  AssertEquals('INTEGER', UpperCase(Statement.ColumnDeclaredType(Statement.ColumnIndex('intero'))));
  AssertEquals(DriverInteger, Statement.ColumnType(Statement.ColumnIndex('intero')));
  AssertTrue(Statement.FloatOf('reale') = 2.5);
  AssertEquals(DriverFloat, Statement.ColumnType(Statement.ColumnIndex('reale')));
  AssertTrue(Statement.IntegerOf('booleano') = 1);
  AssertTrue('un intero grande resta a 64 bit', Statement.IntegerOf('grande') = 5000000000);
  AssertEquals('libero', Statement.TextOf('senza'));
  AssertEquals('', Statement.ColumnDeclaredType(Statement.ColumnIndex('senza')));
  AssertTrue(Statement.AsMoment(Statement.ColumnIndex('quando'), Moment));
  AssertEquals('46365.3541666667', DbFloatText(Moment));
  AssertTrue(Statement.AsMoment(Statement.ColumnIndex('giorno'), Moment));
  AssertEquals('46365', DbFloatText(Moment));
  AssertTrue('un testo non è un momento', not Statement.AsMoment(Statement.ColumnIndex('senza'), Moment));
  AssertTrue(not Statement.Next());
end;

procedure TConnectionTests.NullValues;
var
  Statement: TDbStatement;
begin
  Fill();
  Statement := FConnection.Prepare('select testo, intero, nome from t where id = 2');
  AssertTrue(Statement.Next());
  AssertTrue(Statement.IsNullOf('testo'));
  AssertTrue(Statement.IsNull(1));
  AssertTrue(not Statement.IsNullOf('nome'));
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
  Statement := FConnection.Prepare('select nome from t order by id');
  Seen := '';
  while Statement.Next() do
    Seen := Seen + Statement.AsText(0) + ';';
  AssertEquals('primo;secondo;', Seen);
  AssertTrue('finite le righe, Next resta falso', not Statement.Next());
  { senza righe le colonne si conoscono lo stesso }
  Statement := FConnection.Prepare('select id, nome from t where id > 100');
  AssertTrue(not Statement.Next());
  AssertEquals(2, Statement.ColumnCount());
  AssertEquals('nome', Statement.ColumnName(1));
end;

procedure TConnectionTests.ColumnsByName;
var
  Statement: TDbStatement;
  Message: string;
begin
  Fill();
  Statement := FConnection.Prepare('select id as Numero, nome from t order by id');
  AssertTrue(Statement.Next());
  AssertEquals(0, Statement.ColumnIndex('NUMERO'));
  AssertEquals(1, Statement.ColumnIndex('Nome'));
  AssertEquals(-1, Statement.ColumnIndex('altro'));
  Message := '';
  try
    Statement.TextOf('altro');
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('il risultato non ha una colonna «altro»', Message);
end;

procedure TConnectionTests.ParametersByName;
var
  Statement: TDbStatement;
  Message: string;
begin
  Fill();
  { lo stesso nome due volte, maiuscole e minuscole indifferenti }
  Statement := FConnection.Prepare('select count(*) from t where nome = :Nome or testo = :nome');
  AssertTrue(Statement.HasParam('NOME'));
  AssertTrue(not Statement.HasParam('altro'));
  Statement.BindText('nome', 'primo');
  AssertTrue(Statement.Next());
  AssertTrue(Statement.AsInteger(0) = 1);
  { un valore ostile resta un valore }
  Statement := FConnection.Prepare('select count(*) from t where nome = :nome');
  Statement.BindText('nome', 'x'' or ''1''=''1');
  AssertTrue(Statement.Next());
  AssertTrue(Statement.AsInteger(0) = 0);
  Statement := FConnection.Prepare('select count(*) from t where nome = :nome');
  Message := '';
  try
    Statement.BindText('altro', 'x');
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('l''istruzione non ha un parametro :altro', Message);
end;

procedure TConnectionTests.ExecuteAndLastId;
var
  Statement: TDbStatement;
begin
  Fill();
  AssertTrue(FConnection.LastId() = 2);
  Statement := FConnection.Prepare('update t set intero = :intero');
  Statement.BindInteger('intero', 7);
  AssertEquals(2, Statement.Execute());
  AssertTrue('dopo Execute l''istruzione è chiusa', not Statement.IsOpen());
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
    FConnection.Prepare('select * from non_esiste');
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertTrue(Message, Pos('non_esiste', Message) >= 0);
  AssertTrue('preparare un''istruzione sbagliata non guasta la connessione', not FConnection.Failed);
  { un vincolo violato: l'errore arriva eseguendo, e la connessione è segnata }
  Statement := FConnection.Prepare('insert into t (nome) values (:nome)');
  Statement.BindText('nome', 'primo');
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
  AssertEquals('la connessione funziona ancora', 2, CountRows(FConnection, 't'));
  Message := '';
  try
    FConnection.Exec('questo non è sql');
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
  AssertEquals('istruzione vuota', Message);
  Statement := FConnection.Prepare('select nome from t where id = :id');
  Message := '';
  try
    Statement.ColumnCount();
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('le colonne si leggono dopo la prima Next', Message);
  Statement.BindInteger('id', 100);
  AssertTrue(not Statement.Next());
  Message := '';
  try
    Statement.AsText(0);
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('nessuna riga da leggere', Message);
  Statement := FConnection.Prepare('select nome from t where id = :id');
  Statement.BindInteger('id', 1);
  AssertTrue(Statement.Next());
  Message := '';
  try
    Statement.BindInteger('id', 2);
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('l''istruzione è già stata eseguita', Message);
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
  AssertEquals('la connessione prova è chiusa', Message);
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
  AssertEquals('nessuna transazione aperta su prova', Message);
  Message := '';
  try
    FConnection.Rollback();
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('nessuna transazione aperta su prova', Message);
  FConnection.BeginTransaction();
  Message := '';
  try
    FConnection.BeginTransaction();
  except
    on E: EDbUsage do
      Message := E.Message;
  end;
  AssertEquals('transazione già aperta su prova', Message);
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
  AssertEquals('ciò che scrive una connessione lo vede l''altra', 1, CountRows(FConnection, 't'));
  { le chiavi esterne sono accese }
  Other.Exec('create table figlio (id integer primary key, padre integer references t(id))');
  Message := '';
  try
    Other.Exec('insert into figlio (padre) values (99)');
  except
    on E: EDbError do
      Message := E.Message;
  end;
  AssertTrue(Message, Pos('FOREIGN KEY', UpperCase(Message)) >= 0);
  Other.Close();
end;

procedure TConnectionTests.LongStatementIsInterrupted;
const
  Endless = 'with recursive conta(n) as (select 1 union all select n + 1 from conta) select count(*) from conta';
var
  Quick: TDbConnection;
  Statement: TDbStatement;
  Message: string;
  Round: Int;
begin
  Quick := Open(100);
  { due volte: il tempo riparte a ogni istruzione, la seconda non trova quello della prima scaduto }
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
    AssertTrue('interrotta: ' + Message, Pos('interrupt', Message) >= 0);
  end;
  Quick.Close();
end;

procedure TConnectionTests.PoolDoesNotKeepSqlite;
var
  Pool: TDbPool;
  Other: TDbConnection;
begin
  Pool := TDbPool.Create();
  AssertTrue(Pool.Take('prova') = nil);
  Other := Open(DbDefaultStatementTimeoutMs);
  Pool.Give(Other);
  AssertEquals(0, Pool.IdleCount());
  AssertTrue(Other.Closed);
end;

initialization
  RegisterTest(TConnectionTests);

end.
