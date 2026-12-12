{ Connessioni, istruzioni e connessioni tenute da parte, uguali per i tre motori.

  TDbConnection apre una base da un TDbTarget e la configura (tempo massimo di un'istruzione,
  attesa se SQLite è occupato, chiavi esterne accese), tiene lo stato della transazione e prepara
  le istruzioni. TDbStatement è un'istruzione con parametri :nome e, per una select, le sue righe.
  TDbPool tiene da parte le connessioni ai server fra un uso e l'altro.

  Due eccezioni: EDbError viene dalla base (SQL sbagliato, vincolo violato, base irraggiungibile);
  EDbUsage dall'uso sbagliato di queste classi (un parametro che non c'è, una colonna letta senza
  una riga). I valori vanno sempre come parametri, mai dentro il testo dell'SQL.

  PostgreSQL e MySQL caricano la loro libreria client con dlopen: DbLoadDriver va chiamata
  all'avvio, quando il programma ha ancora un thread solo. }
unit basedb.connection;

interface

uses
  SysUtils, StrUtils, Generics.Collections, DateUtils, basedb.lock, basedb.values, basedb.driver, basedb.target,
  basedb.sqlite, basedb.postgres, basedb.mysql;

const
  { quanto aspetta chi trova il file di SQLite occupato da un'altra connessione }
  DbDefaultBusyTimeoutMs = 2000;
  DbDefaultStatementTimeoutMs = 5000;
  { una connessione tenuta da parte: oltre DbDefaultIdleMaxMs si chiude, e dopo
    DbDefaultIdleProbeMs si prova con un «select 1» prima di ridarla }
  DbDefaultIdleMaxMs = 30000;
  DbDefaultIdleProbeMs = 3000;

type
  EDbError = class(Exception);
  EDbUsage = class(Exception);

  TDbPool = class;
  TDbStatement = class;

  TDbConnection = class
  private
    FName: string;
    FKind: TDbKind;
    FLink: TDbDriverConnection;
    { la stessa connessione, quando è di SQLite: per il tempo massimo delle istruzioni }
    FSqlite: TSqliteConnection;
    FStatementTimeoutMs: Int;
    FInTransaction, FFailed, FUnproven, FClosed: Boolean;
    FIdleSinceMs: Int64;
    [Unretained] FPool: TDbPool;
    procedure MarkFailed;
    procedure StatementStarts;
    procedure NeedOpen;
  public
    { SQLite conta il tempo massimo da quando glielo si dice: vero (predefinito) = da ogni
      istruzione, come fanno i server; falso = dall'apertura, e chi usa la connessione lo
      fa ripartire con RestartDeadline }
    DeadlinePerStatement: Boolean;
    { ConnectionName serve ai messaggi e a TDbPool, che tiene le connessioni per nome.
      StatementTimeoutMs 0 = nessun tetto. Una connessione che non riesce è una EDbError
      che non riporta la parola d'ordine. }
    constructor Create(const ConnectionName: string; Target: TDbTarget; StatementTimeoutMs, BusyTimeoutMs: Int);
    { Una o più istruzioni senza parametri e senza righe da leggere. }
    procedure Exec(const Sql: string);
    { Un errore di SQL può arrivare qui o alla prima esecuzione, secondo il motore. }
    function Prepare(const Sql: string): TDbStatement;
    { L'identificativo generato dall'ultimo insert su questa connessione. }
    function LastId: Int64;
    procedure BeginTransaction;
    procedure Commit;
    procedure Rollback;
    procedure RestartDeadline;
    { Annulla una transazione rimasta aperta e chiude. Chiamarla due volte non fa danni. }
    procedure Close;
    property Name: string read FName;
    property Kind: TDbKind read FKind;
    { Il motore sotto, per ciò che queste classi non offrono. }
    property Link: TDbDriverConnection read FLink;
    property InTransaction: Boolean read FInTransaction;
    { Un'istruzione è fallita su questa connessione: TDbPool non la tiene. }
    property Failed: Boolean read FFailed;
    property Closed: Boolean read FClosed;
  end;

  TDbStatement = class
  private
    FConnection: TDbConnection;
    FStatement: TDbDriverStatement;
    FStarted, FHasRow, FAtEnd: Boolean;
    procedure NeedOpen;
    procedure NeedStarted;
    procedure NeedRow;
    function IndexOf(const ParamName: string): Int;
    procedure Step;
  public
    constructor Create(Connection: TDbConnection; const Sql: string);
    function HasParam(const ParamName: string): Boolean;
    procedure BindText(const ParamName, Value: string);
    procedure BindInteger(const ParamName: string; Value: Int64);
    procedure BindFloat(const ParamName: string; Value: Float64);
    procedure BindBoolean(const ParamName: string; Value: Boolean);
    procedure BindNull(const ParamName: string);
    { Esegue un'istruzione che non restituisce righe e la chiude; dà le righe toccate. }
    function Execute: Int;
    { Passa alla riga successiva; la prima chiamata esegue l'istruzione. Falso quando le
      righe sono finite: «while Statement.Next() do». }
    function Next: Boolean;
    { Le colonne si contano da 0 e si conoscono dopo la prima Next, anche senza righe. }
    function ColumnCount: Int;
    function ColumnName(Column: Int): string;
    { Il tipo dichiarato nella tabella o dato dal server; '' per un'espressione su SQLite. }
    function ColumnDeclaredType(Column: Int): string;
    { La colonna con questo nome, senza badare a maiuscole e minuscole; -1 se non c'è. }
    function ColumnIndex(const ColumnName: string): Int;
    { Il tipo del valore nella riga corrente: DriverInteger … DriverNull (basedb.driver). }
    function ColumnType(Column: Int): Int;
    function IsNull(Column: Int): Boolean;
    function AsText(Column: Int): string;
    function AsInteger(Column: Int): Int64;
    function AsFloat(Column: Int): Float64;
    { Una data, un'ora o tutte e due come giorni dal 30 dicembre 1899; falso se il valore
      non è scritto come un momento. }
    function AsMoment(Column: Int; out Moment: Float64): Boolean;
    { Le stesse letture per nome di colonna; un nome che non c'è è una EDbUsage. }
    function IsNullOf(const ColumnName: string): Boolean;
    function TextOf(const ColumnName: string): string;
    function IntegerOf(const ColumnName: string): Int64;
    function FloatOf(const ColumnName: string): Float64;
    procedure Close;
    function IsOpen: Boolean;
  end;

  { Le connessioni ai server tenute aperte fra un uso e l'altro: aprirne una costa millisecondi
    e, su PostgreSQL, un processo nuovo sul server. Si tengono per nome (TDbConnection.Name).
    Quelle di SQLite non si tengono: Give le chiude. Si può usare da più thread. }
  TDbPool = class
  private
    FIdle: TList<TDbConnection>;
    FLock: TDbLock;
  public
    { Quante connessioni inattive tenere per ciascun nome (0 = nessun riuso). }
    MaxIdle: Int;
    IdleMaxMs, IdleProbeMs: Int;
    constructor Create;
    { Una connessione pronta con questo nome, o nil se non ce n'è: allora se ne apre una. }
    function Take(const ConnectionName: string): TDbConnection;
    { Riprende la connessione, annullando una transazione rimasta aperta, o la chiude se non
      è sana. Dopo, chi l'ha data non la usa più. }
    procedure Give(Connection: TDbConnection);
    { Chiude quelle inattive con questo nome. Lo fa da sé una connessione ripresa che fallisce
      al primo uso: quasi sempre il server è stato riavviato e le altre sono morte come lei. }
    procedure DropIdle(const ConnectionName: string);
    function IdleCount: Int;
  end;

{ Carica la libreria client del motore (niente da fare per SQLite); un'eccezione che dice che
  cosa manca se non c'è. }
procedure DbLoadDriver(Kind: TDbKind);
{ I nomi dei parametri :nome di un'istruzione, in minuscolo, nell'ordine in cui compaiono. }
function DbParamNames(const Sql: string): TList<String>;

implementation

function NowMs(): Int64;
begin
  Result := InstantNow().ToUnixMillis();
end;

procedure DbLoadDriver(Kind: TDbKind);
begin
  if Kind = dkPostgres then
    PgLoad()
  else if Kind = dkMysql then
    MysqlLoad();
end;

function IsNameByte(Code: Int): Boolean;
begin
  Result := ((Code >= 65) and (Code <= 90)) or ((Code >= 97) and (Code <= 122))
    or ((Code >= 48) and (Code <= 57)) or (Code = 95);
end;

function DbParamNames(const Sql: string): TList<String>;
var
  Position, Start: Int;
begin
  Result := TList<String>.Create();
  Position := 0;
  while Position < Length(Sql) do
  begin
    if (Sql[Position] = 58) and (Position + 1 < Length(Sql)) and IsNameByte(Sql[Position + 1])
      and ((Position = 0) or (Sql[Position - 1] <> 58)) then
    begin
      Start := Position + 1;
      Position := Start;
      while (Position < Length(Sql)) and IsNameByte(Sql[Position]) do
        Position := Position + 1;
      Result.Add(LowerCase(Copy(Sql, Start, Position - Start)));
    end
    else
      Position := Position + 1;
  end;
end;

{ ---------- TDbConnection ---------- }

constructor TDbConnection.Create(const ConnectionName: string; Target: TDbTarget; StatementTimeoutMs, BusyTimeoutMs: Int);
var
  SslMode, Host, Seconds, Millis: string;
  TlsMode: Int;
  Limited: Boolean;
begin
  inherited Create();
  FName := LowerCase(ConnectionName);
  FKind := Target.Kind;
  FLink := nil;
  FSqlite := nil;
  FPool := nil;
  FStatementTimeoutMs := StatementTimeoutMs;
  FInTransaction := False;
  FFailed := False;
  FUnproven := False;
  FClosed := False;
  FIdleSinceMs := 0;
  DeadlinePerStatement := True;
  try
    if Target.Kind = dkPostgres then
    begin
      SslMode := '';
      if Target.Tls = dtRequire then
        SslMode := 'require'
      else if Target.Tls = dtVerify then
        SslMode := 'verify-full';
      Host := Target.Host;
      { socket Unix: per PostgreSQL l'host è la cartella del socket }
      if Target.Socket <> '' then
        Host := Target.Socket;
      FLink := TPgConnection.Create(Host, Target.Port, Target.User, Target.Password, Target.Database, SslMode,
        Target.CaFile);
    end
    else if Target.Kind = dkMysql then
    begin
      Host := Target.Host;
      { socket Unix: il file del socket, e l'host dev'essere localhost perché la libreria lo usi }
      if Target.Socket <> '' then
        Host := 'localhost';
      TlsMode := 0;
      if Target.Tls = dtRequire then
        TlsMode := 1
      else if Target.Tls = dtVerify then
        TlsMode := 2;
      FLink := TMyConnection.Create(Host, Target.Port, Target.User, Target.Password, Target.Database,
        Target.Socket, TlsMode, Target.CaFile);
    end
    else
    begin
      FSqlite := TSqliteConnection.Create(Target.Database);
      FLink := FSqlite;
    end;
  except
    on E: Exception do
      raise EDbError.Create(E.Message);
  end;
  if FKind = dkMysql then
  begin
    if StatementTimeoutMs > 0 then
    begin
      { il tetto di durata di un'istruzione. MariaDB: secondi, ogni istruzione. MySQL:
        millisecondi, solo le select. Si prova il primo, poi il secondo. }
      Seconds := 'SET SESSION max_statement_time = ' + IntToStr(StatementTimeoutMs div 1000) + '.'
        + IntToStr((StatementTimeoutMs mod 1000) div 100);
      Millis := 'SET SESSION max_execution_time = ' + IntToStr(StatementTimeoutMs);
      Limited := False;
      try
        FLink.Exec(Seconds);
        Limited := True;
      except
        on E: Exception do
          Limited := False;
      end;
      if not Limited then
        try
          FLink.Exec(Millis);
        except
          on E: Exception do
            Limited := False;
        end;
    end;
    Exit;
  end;
  try
    if FKind = dkPostgres then
    begin
      { gli avvisi («la tabella non esiste, salto») finirebbero su stderr; il tetto di durata
        di un'istruzione lo fa rispettare il server }
      FLink.Exec('SET client_min_messages = warning');
      if StatementTimeoutMs > 0 then
        FLink.Exec('SET statement_timeout = ' + IntToStr(StatementTimeoutMs));
    end
    else
    begin
      { chi trova la base occupata aspetta un po' invece di fallire subito; le chiavi esterne
        in SQLite sono spente se non lo si chiede }
      FSqlite.SetBusyTimeout(BusyTimeoutMs);
      FSqlite.Exec('PRAGMA foreign_keys = ON');
      if StatementTimeoutMs > 0 then
        FSqlite.SetDeadline(StatementTimeoutMs);
    end;
  except
    on E: Exception do
    begin
      FLink.Close();
      FClosed := True;
      raise EDbError.Create(E.Message);
    end;
  end;
end;

procedure TDbConnection.NeedOpen;
begin
  if FClosed then
    raise EDbUsage.Create('la connessione ' + FName + ' è chiusa');
end;

{ Un'istruzione è fallita: la connessione non si tiene da parte. Se era stata appena ripresa
  da quelle tenute, le altre con lo stesso nome sono sospette. }
procedure TDbConnection.MarkFailed;
begin
  FFailed := True;
  if FUnproven and (FPool <> nil) then
    FPool.DropIdle(FName);
  FUnproven := False;
end;

procedure TDbConnection.RestartDeadline;
begin
  if (FSqlite <> nil) and (FStatementTimeoutMs > 0) then
    FSqlite.SetDeadline(FStatementTimeoutMs);
end;

procedure TDbConnection.StatementStarts;
begin
  if DeadlinePerStatement then
    RestartDeadline();
end;

procedure TDbConnection.Exec(const Sql: string);
begin
  NeedOpen();
  StatementStarts();
  try
    FLink.Exec(Sql);
    FUnproven := False;
  except
    on E: Exception do
    begin
      MarkFailed();
      raise EDbError.Create(E.Message);
    end;
  end;
end;

function TDbConnection.Prepare(const Sql: string): TDbStatement;
begin
  NeedOpen();
  Result := TDbStatement.Create(Self, Sql);
end;

function TDbConnection.LastId: Int64;
begin
  NeedOpen();
  try
    Result := FLink.LastRowId();
  except
    on E: Exception do
      raise EDbError.Create(E.Message);
  end;
end;

procedure TDbConnection.BeginTransaction;
begin
  NeedOpen();
  if FInTransaction then
    raise EDbUsage.Create('transazione già aperta su ' + FName);
  Exec('BEGIN');
  FInTransaction := True;
end;

procedure TDbConnection.Commit;
begin
  NeedOpen();
  if not FInTransaction then
    raise EDbUsage.Create('nessuna transazione aperta su ' + FName);
  FInTransaction := False;
  Exec('COMMIT');
end;

procedure TDbConnection.Rollback;
begin
  NeedOpen();
  if not FInTransaction then
    raise EDbUsage.Create('nessuna transazione aperta su ' + FName);
  FInTransaction := False;
  Exec('ROLLBACK');
end;

procedure TDbConnection.Close;
begin
  if FClosed then
    Exit;
  FClosed := True;
  if FInTransaction then
  begin
    FInTransaction := False;
    try
      FLink.Exec('ROLLBACK');
    except
      on E: Exception do
        FFailed := True;
    end;
  end;
  try
    FLink.Close();
  except
    on E: Exception do
      FFailed := True;
  end;
end;

{ ---------- TDbStatement ---------- }

constructor TDbStatement.Create(Connection: TDbConnection; const Sql: string);
begin
  inherited Create();
  FConnection := Connection;
  FStatement := nil;
  FStarted := False;
  FHasRow := False;
  FAtEnd := False;
  if Trim(Sql) = '' then
    raise EDbUsage.Create('istruzione vuota');
  try
    FStatement := Connection.FLink.Prepare(Sql);
  except
    on E: Exception do
      raise EDbError.Create(E.Message);
  end;
end;

function TDbStatement.IsOpen: Boolean;
begin
  Result := FStatement <> nil;
end;

procedure TDbStatement.Close;
begin
  if FStatement <> nil then
  begin
    FStatement.Finalize();
    FStatement := nil;
  end;
  FHasRow := False;
  FAtEnd := True;
end;

procedure TDbStatement.NeedOpen;
begin
  if FStatement = nil then
    raise EDbUsage.Create('l''istruzione è chiusa');
end;

procedure TDbStatement.NeedStarted;
begin
  NeedOpen();
  if not FStarted then
    raise EDbUsage.Create('le colonne si leggono dopo la prima Next');
end;

procedure TDbStatement.NeedRow;
begin
  NeedStarted();
  if not FHasRow then
    raise EDbUsage.Create('nessuna riga da leggere');
end;

function TDbStatement.HasParam(const ParamName: string): Boolean;
begin
  NeedOpen();
  Result := FStatement.ParamIndex(ParamName) > 0;
end;

function TDbStatement.IndexOf(const ParamName: string): Int;
begin
  NeedOpen();
  if FStarted then
    raise EDbUsage.Create('l''istruzione è già stata eseguita');
  Result := FStatement.ParamIndex(ParamName);
  if Result <= 0 then
    raise EDbUsage.Create('l''istruzione non ha un parametro :' + ParamName);
end;

procedure TDbStatement.BindText(const ParamName, Value: string);
begin
  FStatement.BindText(IndexOf(ParamName), Value);
end;

procedure TDbStatement.BindInteger(const ParamName: string; Value: Int64);
begin
  FStatement.BindInteger(IndexOf(ParamName), Value);
end;

procedure TDbStatement.BindFloat(const ParamName: string; Value: Float64);
begin
  FStatement.BindFloat(IndexOf(ParamName), Value);
end;

procedure TDbStatement.BindBoolean(const ParamName: string; Value: Boolean);
begin
  FStatement.BindBoolean(IndexOf(ParamName), Value);
end;

procedure TDbStatement.BindNull(const ParamName: string);
begin
  FStatement.BindNull(IndexOf(ParamName));
end;

procedure TDbStatement.Step;
begin
  if not FStarted then
    FConnection.StatementStarts();
  try
    FHasRow := FStatement.Step();
  except
    on E: Exception do
    begin
      FConnection.MarkFailed();
      Close();
      raise EDbError.Create(E.Message);
    end;
  end;
  FStarted := True;
  FConnection.FUnproven := False;
  FAtEnd := not FHasRow;
end;

function TDbStatement.Execute: Int;
begin
  NeedOpen();
  if FStarted then
    raise EDbUsage.Create('l''istruzione è già stata eseguita');
  Step();
  Result := FConnection.FLink.Changes();
  Close();
end;

function TDbStatement.Next: Boolean;
begin
  if FAtEnd then
    Exit(False);
  NeedOpen();
  Step();
  Result := FHasRow;
end;

function TDbStatement.ColumnCount: Int;
begin
  NeedStarted();
  Result := FStatement.ColumnCount();
end;

function TDbStatement.ColumnName(Column: Int): string;
begin
  NeedStarted();
  Result := FStatement.ColumnName(Column);
end;

function TDbStatement.ColumnDeclaredType(Column: Int): string;
begin
  NeedStarted();
  Result := FStatement.ColumnDeclaredType(Column);
end;

function TDbStatement.ColumnIndex(const ColumnName: string): Int;
var
  Column: Int;
  Wanted: string;
begin
  NeedStarted();
  Wanted := LowerCase(ColumnName);
  for Column := 0 to FStatement.ColumnCount() - 1 do
    if LowerCase(FStatement.ColumnName(Column)) = Wanted then
      Exit(Column);
  Result := -1;
end;

function TDbStatement.ColumnType(Column: Int): Int;
begin
  NeedRow();
  Result := FStatement.ColumnType(Column);
end;

function TDbStatement.IsNull(Column: Int): Boolean;
begin
  NeedRow();
  Result := FStatement.ColumnType(Column) = DriverNull;
end;

function TDbStatement.AsText(Column: Int): string;
begin
  NeedRow();
  Result := FStatement.ColumnText(Column);
end;

function TDbStatement.AsInteger(Column: Int): Int64;
begin
  NeedRow();
  Result := FStatement.ColumnInteger(Column);
end;

function TDbStatement.AsFloat(Column: Int): Float64;
begin
  NeedRow();
  Result := FStatement.ColumnFloat(Column);
end;

function TDbStatement.AsMoment(Column: Int; out Moment: Float64): Boolean;
begin
  NeedRow();
  Result := DbParseIsoMoment(FStatement.ColumnText(Column), Moment);
  if Result then
    Moment := Moment + FStatement.ColumnMomentShift(Column);
end;

function NamedColumn(Statement: TDbStatement; const ColumnName: string): Int;
begin
  Result := Statement.ColumnIndex(ColumnName);
  if Result < 0 then
    raise EDbUsage.Create('il risultato non ha una colonna «' + ColumnName + '»');
end;

function TDbStatement.IsNullOf(const ColumnName: string): Boolean;
begin
  Result := IsNull(NamedColumn(Self, ColumnName));
end;

function TDbStatement.TextOf(const ColumnName: string): string;
begin
  Result := AsText(NamedColumn(Self, ColumnName));
end;

function TDbStatement.IntegerOf(const ColumnName: string): Int64;
begin
  Result := AsInteger(NamedColumn(Self, ColumnName));
end;

function TDbStatement.FloatOf(const ColumnName: string): Float64;
begin
  Result := AsFloat(NamedColumn(Self, ColumnName));
end;

{ ---------- TDbPool ---------- }

constructor TDbPool.Create;
begin
  inherited Create();
  FIdle := TList<TDbConnection>.Create();
  FLock := TDbLock.Create();
  MaxIdle := 8;
  IdleMaxMs := DbDefaultIdleMaxMs;
  IdleProbeMs := DbDefaultIdleProbeMs;
end;

function TDbPool.Take(const ConnectionName: string): TDbConnection;
var
  Index: Int;
  Candidate: TDbConnection;
  Old: TList<TDbConnection>;
  Tick: Int64;
  Wanted: string;
  Alive, Searching: Boolean;
begin
  Result := nil;
  Wanted := LowerCase(ConnectionName);
  Old := TList<TDbConnection>.Create();
  Searching := True;
  while Searching do
  begin
    Candidate := nil;
    Tick := NowMs();
    FLock.Lock();
    try
      { le scadute escono, di qualunque nome siano; poi la più recente di quello chiesto }
      for Index := FIdle.Count - 1 downto 0 do
        if Tick - FIdle[Index].FIdleSinceMs > IdleMaxMs then
        begin
          Old.Add(FIdle[Index]);
          FIdle.Delete(Index);
        end;
      for Index := FIdle.Count - 1 downto 0 do
        if (Candidate = nil) and (FIdle[Index].FName = Wanted) then
        begin
          Candidate := FIdle[Index];
          FIdle.Delete(Index);
        end;
    finally
      FLock.Unlock();
    end;
    if Candidate = nil then
      Searching := False
    else
    begin
      Alive := True;
      if Tick - Candidate.FIdleSinceMs > IdleProbeMs then
        try
          Candidate.FLink.Exec('select 1');
        except
          on E: Exception do
            Alive := False;
        end;
      if Alive then
      begin
        Candidate.FUnproven := True;
        Candidate.FPool := Self;
        Result := Candidate;
        Searching := False;
      end
      else
        Old.Add(Candidate);
    end;
  end;
  for Index := 0 to Old.Count - 1 do
    Old[Index].Close();
end;

procedure TDbPool.DropIdle(const ConnectionName: string);
var
  Index: Int;
  Old: TList<TDbConnection>;
  Wanted: string;
begin
  Wanted := LowerCase(ConnectionName);
  Old := TList<TDbConnection>.Create();
  FLock.Lock();
  try
    for Index := FIdle.Count - 1 downto 0 do
      if FIdle[Index].FName = Wanted then
      begin
        Old.Add(FIdle[Index]);
        FIdle.Delete(Index);
      end;
  finally
    FLock.Unlock();
  end;
  for Index := 0 to Old.Count - 1 do
    Old[Index].Close();
end;

procedure TDbPool.Give(Connection: TDbConnection);
var
  Index, Same: Int;
  Keep: Boolean;
begin
  if Connection.FClosed then
    Exit;
  Keep := (Connection.FKind <> dkSqlite) and (not Connection.FFailed) and (MaxIdle > 0);
  if Keep and Connection.FInTransaction then
  begin
    { una transazione aperta e non confermata si annulla }
    Connection.FInTransaction := False;
    try
      Connection.FLink.Exec('ROLLBACK');
    except
      on E: Exception do
        Keep := False;
    end;
  end;
  if Keep then
  begin
    Connection.FUnproven := False;
    Connection.FPool := nil;
    Connection.FIdleSinceMs := NowMs();
    FLock.Lock();
    try
      Same := 0;
      for Index := 0 to FIdle.Count - 1 do
        if FIdle[Index].FName = Connection.FName then
          Same := Same + 1;
      Keep := Same < MaxIdle;
      if Keep then
        FIdle.Add(Connection);
    finally
      FLock.Unlock();
    end;
  end;
  if not Keep then
    Connection.Close();
end;

function TDbPool.IdleCount: Int;
begin
  FLock.Lock();
  try
    Result := FIdle.Count;
  finally
    FLock.Unlock();
  end;
end;

end.
