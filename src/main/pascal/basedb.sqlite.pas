{ The binding to libsqlite3: the few functions needed, and two classes that turn error
  codes into exceptions carrying SQLite's message.

  The compiler adds the library to the program by itself (external 'sqlite3'); it looks for it
  under the unversioned name (libsqlite3.so), which comes with SQLite's development package.

  A text is passed to SQLite as a pointer to its bytes plus the length, and SQLite makes its
  own copy (SQLITE_TRANSIENT); a text coming back is copied at once into a string of ours. }
unit basedb.sqlite;

interface

uses
  SysUtils, StrUtils, DateUtils, Generics.Collections, Net.Sockets, basedb.driver;

const
  { the types SQLite stores a value as }
  SqliteInteger = 1;
  SqliteFloat = 2;
  SqliteText = 3;
  SqliteBlob = 4;
  SqliteNull = 5;

type
  ESqlite = class(Exception);

  TSqliteConnection = class(TDbDriverConnection)
  private
    FHandle: Pointer;
    { when the running statement expires, in milliseconds since the epoch; 0 = never }
    FDeadlineMs: Int64;
    FWatching: Boolean;
    { sqlite3_total_changes when ForgetChanges was called; -1 = never }
    FChangesForgotten: Int32;
  public
    { Opens the file, creating it if missing. }
    constructor Create(const FileName: string);
    destructor Destroy; override;
    procedure Close; override;
    { One or more statements with no parameters and no rows to read. }
    procedure Exec(const Sql: string); override;
    function Prepare(const Sql: string): TDbDriverStatement; override;
    { The message of the last error on this connection. }
    function ErrorText: string;
    function Changes: Int; override;
    { What the statements run so far changed is forgotten: for a connection handed to a new user. }
    procedure ForgetChanges;
    function LastRowId: Int64; override;
    procedure SetBusyTimeout(Milliseconds: Int);
    { From now on statements have this much time: beyond it, SQLite interrupts them. }
    procedure SetDeadline(Milliseconds: Int64);
    property Handle: Pointer read FHandle;
  end;

  TSqliteStatement = class(TDbDriverStatement)
  private
    FConnection: TSqliteConnection;
    FHandle: Pointer;
    { the position of each :name parameter, by its name in lower case; nil until one is looked up }
    FIndexes: TDictionary<string, Int>;
    procedure Check(Code: Int32);
    procedure ReadParamNames;
  public
    { Prepares the first statement of the text; an SQL error is an ESqlite. }
    constructor Create(Connection: TSqliteConnection; const Sql: string);
    destructor Destroy; override;
    procedure Finalize; override;
    function Reset: Boolean; override;
    { The position of the :Name parameter, case-insensitive; 0 if there is none. }
    function ParamIndex(const Name: string): Int; override;
    procedure BindText(Index: Int; const Value: string); override;
    procedure BindInteger(Index: Int; Value: Int64); override;
    procedure BindFloat(Index: Int; Value: Float64); override;
    procedure BindBoolean(Index: Int; Value: Boolean); override;
    procedure BindNull(Index: Int); override;
    { One step: true if there is a row to read, false if the statement is finished. }
    function Step: Boolean; override;
    function ColumnCount: Int; override;
    function ColumnName(Column: Int): string; override;
    { The type declared in the table, '' for an expression. }
    function ColumnDeclaredType(Column: Int): string; override;
    { The type of the value in the current row: SqliteInteger … SqliteNull. }
    function ColumnType(Column: Int): Int; override;
    function ColumnText(Column: Int): string; override;
    function ColumnInteger(Column: Int): Int64; override;
    function ColumnFloat(Column: Int): Float64; override;
  end;

{ The bytes SQLite says it holds. Always 0: the library switches SQLite's memory statistics off
  (README, "SQLite"), unless the program started SQLite before the first connection. }
function SqliteMemoryUsed: Int64;

implementation

type
  TProgressCallback = function(User: Pointer): Int32; cdecl;

const
  SqliteOk = 0;
  SqliteRow = 100;
  SqliteDone = 101;
  SqliteOpenReadWrite = 2;
  SqliteOpenCreate = 4;
  { how many steps of SQLite's virtual machine pass between looks at the clock }
  ProgressSteps = 1000;

function sqlite3_open_v2(FileName: Pointer; out Handle: Pointer; Flags: Int32; Vfs: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_open_v2';
function sqlite3_close_v2(Handle: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_close_v2';
function sqlite3_exec(Handle: Pointer; Sql: Pointer; Callback: Pointer; User: Pointer; ErrorMessage: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_exec';
function sqlite3_errmsg(Handle: Pointer): Pointer; cdecl; external 'sqlite3' name 'sqlite3_errmsg';
function sqlite3_changes(Handle: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_changes';
function sqlite3_total_changes(Handle: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_total_changes';
function sqlite3_last_insert_rowid(Handle: Pointer): Int64; cdecl; external 'sqlite3' name 'sqlite3_last_insert_rowid';
function sqlite3_busy_timeout(Handle: Pointer; Milliseconds: Int32): Int32; cdecl; external 'sqlite3' name 'sqlite3_busy_timeout';
procedure sqlite3_progress_handler(Handle: Pointer; Steps: Int32; Callback: TProgressCallback; User: Pointer); cdecl; external 'sqlite3' name 'sqlite3_progress_handler';
function sqlite3_prepare_v2(Handle: Pointer; Sql: Pointer; Bytes: Int32; out Statement: Pointer; Tail: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_prepare_v2';
function sqlite3_finalize(Statement: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_finalize';
function sqlite3_reset(Statement: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_reset';
function sqlite3_clear_bindings(Statement: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_clear_bindings';
function sqlite3_step(Statement: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_step';
function sqlite3_bind_parameter_count(Statement: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_bind_parameter_count';
function sqlite3_bind_parameter_name(Statement: Pointer; Index: Int32): Pointer; cdecl; external 'sqlite3' name 'sqlite3_bind_parameter_name';
function sqlite3_bind_text(Statement: Pointer; Index: Int32; Text: Pointer; Bytes: Int32; Release: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_bind_text';
function sqlite3_bind_int64(Statement: Pointer; Index: Int32; Value: Int64): Int32; cdecl; external 'sqlite3' name 'sqlite3_bind_int64';
function sqlite3_bind_double(Statement: Pointer; Index: Int32; Value: Float64): Int32; cdecl; external 'sqlite3' name 'sqlite3_bind_double';
function sqlite3_bind_null(Statement: Pointer; Index: Int32): Int32; cdecl; external 'sqlite3' name 'sqlite3_bind_null';
function sqlite3_column_count(Statement: Pointer): Int32; cdecl; external 'sqlite3' name 'sqlite3_column_count';
function sqlite3_column_name(Statement: Pointer; Column: Int32): Pointer; cdecl; external 'sqlite3' name 'sqlite3_column_name';
function sqlite3_column_decltype(Statement: Pointer; Column: Int32): Pointer; cdecl; external 'sqlite3' name 'sqlite3_column_decltype';
function sqlite3_column_type(Statement: Pointer; Column: Int32): Int32; cdecl; external 'sqlite3' name 'sqlite3_column_type';
function sqlite3_column_text(Statement: Pointer; Column: Int32): Pointer; cdecl; external 'sqlite3' name 'sqlite3_column_text';
function sqlite3_column_bytes(Statement: Pointer; Column: Int32): Int32; cdecl; external 'sqlite3' name 'sqlite3_column_bytes';
function sqlite3_column_int64(Statement: Pointer; Column: Int32): Int64; cdecl; external 'sqlite3' name 'sqlite3_column_int64';
function sqlite3_column_double(Statement: Pointer; Column: Int32): Float64; cdecl; external 'sqlite3' name 'sqlite3_column_double';
function sqlite3_config(Option: Int32): Int32; cdecl; varargs; external 'sqlite3' name 'sqlite3_config';
function sqlite3_memory_used: Int64; cdecl; external 'sqlite3' name 'sqlite3_memory_used';
function strlen(Text: Pointer): Int64; cdecl; external name 'strlen';

const
  SqliteConfigMemStatus = 9;

var
  StatisticsDecided: Boolean;

{ SQLite counts every byte it allocates under one mutex, so that sqlite3_memory_used can answer.
  Nothing here reads that count, and with several threads the mutex is where they queue: it is
  switched off. It can only be done before SQLite starts, that is before the first connection; if
  the program has already started SQLite by other means the call is refused and nothing changes. }
procedure SwitchStatisticsOff;
begin
  if StatisticsDecided then
    Exit;
  StatisticsDecided := True;
  sqlite3_config(SqliteConfigMemStatus, 0);
end;

function SqliteMemoryUsed: Int64;
begin
  Result := sqlite3_memory_used();
end;

{ A C text (zero-terminated) into a string of ours; '' if the pointer is null. }
function FromC(Text: Pointer): string;
begin
  if Text = nil then
    Exit('');
  Result := BytesToString(Text, Int(strlen(Text)));
end;

{ Called by SQLite every ProgressSteps steps: a non-zero value interrupts the statement. }
function DeadlinePassed(User: Pointer): Int32; cdecl;
var
  Connection: TSqliteConnection;
begin
  Connection := TSqliteConnection(User);
  if (Connection.FDeadlineMs > 0) and (InstantNow().ToUnixMillis() > Connection.FDeadlineMs) then
    Result := 1
  else
    Result := 0;
end;

{ ---------- TSqliteConnection ---------- }

constructor TSqliteConnection.Create(const FileName: string);
var
  Code: Int32;
  Problem: string;
begin
  inherited Create();
  FHandle := nil;
  FDeadlineMs := 0;
  FWatching := False;
  FChangesForgotten := -1;
  if FileName = '' then
    raise ESqlite.Create('empty file name');
  SwitchStatisticsOff();
  Code := sqlite3_open_v2(Pointer(FileName), FHandle, SqliteOpenReadWrite or SqliteOpenCreate, nil);
  if Code <> SqliteOk then
  begin
    { even when it fails SQLite may return a connection, to read the message from and to close }
    Problem := 'cannot be opened';
    if FHandle <> nil then
    begin
      Problem := FromC(sqlite3_errmsg(FHandle));
      sqlite3_close_v2(FHandle);
      FHandle := nil;
    end;
    raise ESqlite.Create(Problem);
  end;
end;

destructor TSqliteConnection.Destroy;
begin
  Close();
  inherited Destroy();
end;

procedure TSqliteConnection.Close;
begin
  if FHandle = nil then
    Exit;
  sqlite3_close_v2(FHandle);
  FHandle := nil;
end;

function TSqliteConnection.ErrorText: string;
begin
  if FHandle = nil then
    Exit('connection closed');
  Result := FromC(sqlite3_errmsg(FHandle));
end;

procedure TSqliteConnection.Exec(const Sql: string);
begin
  if FHandle = nil then
    raise ESqlite.Create('connection closed');
  if Sql = '' then
    Exit;
  if sqlite3_exec(FHandle, Pointer(Sql), nil, nil, nil) <> SqliteOk then
    raise ESqlite.Create(ErrorText());
end;

function TSqliteConnection.Prepare(const Sql: string): TDbDriverStatement;
begin
  Result := TSqliteStatement.Create(Self, Sql);
end;

{ sqlite3_changes keeps the count of the last insert, update or delete until the next one. After
  ForgetChanges it is 0 until a statement changes rows, as on a connection just opened. }
function TSqliteConnection.Changes: Int;
begin
  if (FChangesForgotten >= 0) and (sqlite3_total_changes(FHandle) = FChangesForgotten) then
    Exit(0);
  FChangesForgotten := -1;
  Result := sqlite3_changes(FHandle);
end;

procedure TSqliteConnection.ForgetChanges;
begin
  if FHandle <> nil then
    FChangesForgotten := sqlite3_total_changes(FHandle);
end;

function TSqliteConnection.LastRowId: Int64;
begin
  Result := sqlite3_last_insert_rowid(FHandle);
end;

procedure TSqliteConnection.SetBusyTimeout(Milliseconds: Int);
begin
  sqlite3_busy_timeout(FHandle, Int32(Milliseconds));
end;

procedure TSqliteConnection.SetDeadline(Milliseconds: Int64);
begin
  FDeadlineMs := InstantNow().ToUnixMillis() + Milliseconds;
  if not FWatching then
  begin
    { the connection outlives its statements: the bare pointer stays valid }
    sqlite3_progress_handler(FHandle, ProgressSteps, @DeadlinePassed, Pointer(Self));
    FWatching := True;
  end;
end;

{ ---------- TSqliteStatement ---------- }

constructor TSqliteStatement.Create(Connection: TSqliteConnection; const Sql: string);
begin
  inherited Create();
  FConnection := Connection;
  FHandle := nil;
  FIndexes := nil;
  if Connection.Handle = nil then
    raise ESqlite.Create('connection closed');
  if Sql = '' then
    raise ESqlite.Create('empty statement');
  Check(sqlite3_prepare_v2(Connection.Handle, Pointer(Sql), Int32(Length(Sql)), FHandle, nil));
  if FHandle = nil then
    raise ESqlite.Create('empty statement');
end;

destructor TSqliteStatement.Destroy;
begin
  Finalize();
  inherited Destroy();
end;

procedure TSqliteStatement.Finalize;
begin
  if FHandle = nil then
    Exit;
  { if the connection is already closed, SQLite kept the statement alive (close_v2): it is freed here }
  sqlite3_finalize(FHandle);
  FHandle := nil;
  FIndexes := nil;
end;

{ sqlite3_reset gives again the error of the last step, if it failed: such a statement is not kept. }
function TSqliteStatement.Reset: Boolean;
begin
  if (FHandle = nil) or (FConnection.Handle = nil) then
    Exit(False);
  if sqlite3_reset(FHandle) <> SqliteOk then
    Exit(False);
  Result := sqlite3_clear_bindings(FHandle) = SqliteOk;
end;

procedure TSqliteStatement.Check(Code: Int32);
begin
  if Code <> SqliteOk then
    raise ESqlite.Create(FConnection.ErrorText());
end;

{ SQLite finds the name of a position by walking its list of names from the first: asking for the names
  at every look-up would cost the cube of their number. They are asked for once, each one time. }
procedure TSqliteStatement.ReadParamNames;
var
  Index: Int;
  Name: string;
begin
  FIndexes := TDictionary<string, Int>.Create();
  for Index := 1 to sqlite3_bind_parameter_count(FHandle) do
  begin
    { '' for a parameter without a name; @name and $name are not ours }
    Name := FromC(sqlite3_bind_parameter_name(FHandle, Int32(Index)));
    if (Name = '') or (Name[0] <> 58) then
      Continue;
    Name := LowerCase(Copy(Name, 1, Length(Name) - 1));
    { :Name and :name are two parameters for SQLite: the first one answers }
    if not FIndexes.ContainsKey(Name) then
      FIndexes.Add(Name, Index);
  end;
end;

function TSqliteStatement.ParamIndex(const Name: string): Int;
begin
  if FIndexes = nil then
    ReadParamNames();
  { most callers write the name in lower case already: no copy for them }
  if FIndexes.TryGetValue(Name, Result) then
    Exit;
  if not FIndexes.TryGetValue(LowerCase(Name), Result) then
    Result := 0;
end;

procedure TSqliteStatement.BindText(Index: Int; const Value: string);
var
  Empty: string;
begin
  if Value = '' then
  begin
    { an empty text has no bytes to point to: any pointer is given, with length zero }
    Empty := ' ';
    Check(sqlite3_bind_text(FHandle, Int32(Index), Pointer(Empty), 0, Pointer(-1)));
  end
  else
    Check(sqlite3_bind_text(FHandle, Int32(Index), Pointer(Value), Int32(Length(Value)), Pointer(-1)));
end;

procedure TSqliteStatement.BindInteger(Index: Int; Value: Int64);
begin
  Check(sqlite3_bind_int64(FHandle, Int32(Index), Value));
end;

procedure TSqliteStatement.BindFloat(Index: Int; Value: Float64);
begin
  Check(sqlite3_bind_double(FHandle, Int32(Index), Value));
end;

procedure TSqliteStatement.BindBoolean(Index: Int; Value: Boolean);
begin
  if Value then
    BindInteger(Index, 1)
  else
    BindInteger(Index, 0);
end;

procedure TSqliteStatement.BindNull(Index: Int);
begin
  Check(sqlite3_bind_null(FHandle, Int32(Index)));
end;

function TSqliteStatement.Step: Boolean;
var
  Code: Int32;
begin
  Code := sqlite3_step(FHandle);
  if Code = SqliteRow then
    Exit(True);
  if Code <> SqliteDone then
    raise ESqlite.Create(FConnection.ErrorText());
  Result := False;
end;

function TSqliteStatement.ColumnCount: Int;
begin
  Result := sqlite3_column_count(FHandle);
end;

function TSqliteStatement.ColumnName(Column: Int): string;
begin
  Result := FromC(sqlite3_column_name(FHandle, Int32(Column)));
end;

function TSqliteStatement.ColumnDeclaredType(Column: Int): string;
begin
  Result := FromC(sqlite3_column_decltype(FHandle, Int32(Column)));
end;

function TSqliteStatement.ColumnType(Column: Int): Int;
begin
  Result := sqlite3_column_type(FHandle, Int32(Column));
end;

function TSqliteStatement.ColumnText(Column: Int): string;
var
  Text: Pointer;
  Bytes: Int32;
begin
  Text := sqlite3_column_text(FHandle, Int32(Column));
  Bytes := sqlite3_column_bytes(FHandle, Int32(Column));
  if (Text = nil) or (Bytes <= 0) then
    Exit('');
  Result := BytesToString(Text, Int(Bytes));
end;

function TSqliteStatement.ColumnInteger(Column: Int): Int64;
begin
  Result := sqlite3_column_int64(FHandle, Int32(Column));
end;

function TSqliteStatement.ColumnFloat(Column: Int): Float64;
begin
  Result := sqlite3_column_double(FHandle, Int32(Column));
end;

initialization
  { at program start there is one thread only: the first connection may be opened by many at once }
  SwitchStatisticsOff();

end.