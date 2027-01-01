{ PostgreSQL: the binding to libpq.

  The library (libpq.so.5) is loaded when needed, with dlopen: the program does not require it
  to start, and those who only use SQLite need not have it installed. The development package
  is not needed.

  Values always travel as parameters (PQexecParams), never inside the statement text:
  the :name parameters become $1, $2…, and each value is sent with the type the Free Pascal
  version gives it (text, 64-bit integer, real, integer for a boolean, unknown for a null).
  The result arrives all at once, as text; the type of each column comes from its OID. }
unit basedb.postgres;

interface

uses
  SysUtils, StrUtils, Generics.Collections, Net.Sockets, basedb.values, basedb.driver;

const
  { What precedes the five-character SQL state at the end of an error message: «… (SQL state 23505)». }
  PgStateMarker = ' (SQL state ';

type
  EPostgres = class(Exception);

  TPgConnection = class(TDbDriverConnection)
  private
    FHandle: Pointer;
    FChanges: Int;
    { the message of a failed connection may quote the address: the password must not
      end up in an error page }
    FSecret: string;
    { how many statements this connection has prepared on the server: each has its own name }
    FServerStatements: Int;
    function Clean(const Message: string): string;
  public
    { Host may be the directory of a Unix socket. SslMode: '', 'require' or 'verify-full'
      (with CaFile). Raises an exception if the connection fails. }
    constructor Create(const Host: string; Port: Int; const User, Password, Database, SslMode, CaFile: string);
    procedure Close; override;
    procedure Exec(const Sql: string); override;
    function Prepare(const Sql: string): TDbDriverStatement; override;
    function Changes: Int; override;
    function LastRowId: Int64; override;
  end;

  TPgStatement = class(TDbDriverStatement)
  private
    FConnection: TPgConnection;
    { the statement with $1, $2… in place of the :name parameters }
    FSql: string;
    FNames: TList<String>;
    { the number of each name, from 1: a statement can have thousands, and each is looked up }
    FIndexes: TDictionary<string, Int>;
    FValues: TList<String>;
    FNulls: TList<Boolean>;
    FTypes: TList<Int>;
    FReply: Pointer;
    FRow, FRows: Int;
    FExecuted: Boolean;
    { brought back to its start once (Reset): from the next use on it is prepared on the server,
      with a name, and only bound and executed. A statement used once never is. }
    FKept: Boolean;
    FServerName: string;
    { the types the parameters had when the server prepared it: other types, prepared anew }
    FServerTypes: TList<Int>;
    FRetried: Boolean;
    procedure Run;
    procedure ForgetOnServer;
    function SameTypes: Boolean;
    function Oid(Column: Int): Int;
  public
    constructor Create(Connection: TPgConnection; const Sql: string);
    procedure Finalize; override;
    function Reset: Boolean; override;
    function ParamIndex(const Name: string): Int; override;
    procedure BindText(Index: Int; const Value: string); override;
    procedure BindInteger(Index: Int; Value: Int64); override;
    procedure BindFloat(Index: Int; Value: Float64); override;
    procedure BindBoolean(Index: Int; Value: Boolean); override;
    procedure BindNull(Index: Int); override;
    procedure BindMoment(Index: Int; Kind: Int; const IsoText: string); override;
    function Step: Boolean; override;
    function ColumnCount: Int; override;
    function ColumnName(Column: Int): string; override;
    function ColumnDeclaredType(Column: Int): string; override;
    function ColumnType(Column: Int): Int; override;
    function ColumnText(Column: Int): string; override;
    function ColumnInteger(Column: Int): Int64; override;
    function ColumnFloat(Column: Int): Float64; override;
    function ColumnMomentShift(Column: Int): Float64; override;
  end;

{ Loads libpq; raises an exception saying what is missing if it is not there. Must be called
  at startup, while the program still has a single thread. }
procedure PgLoad;
{ The statement with $1, $2… in place of the :name parameters (the same name gets the same
  number; «::» is a type cast and is left alone), and Names gets the names in lower case in
  the order of the numbers. }
function PgNumbered(const Sql: string; Names: TList<String>): string;
{ The SQL state (five characters) inside an error message of this engine; '' if there is none. }
function PgSqlState(const Message: string): string;

implementation

type
  TPgConnect = function(Keywords, Values: Pointer; ExpandName: Int32): Pointer; cdecl;
  TPgHandleToInt = function(Handle: Pointer): Int32; cdecl;
  TPgHandleToText = function(Handle: Pointer): Pointer; cdecl;
  TPgHandleProcedure = procedure(Handle: Pointer); cdecl;
  TPgExec = function(Handle, Command: Pointer): Pointer; cdecl;
  TPgExecParams = function(Handle, Command: Pointer; Count: Int32; Types, Values, Lengths, Formats: Pointer;
    ResultFormat: Int32): Pointer; cdecl;
  TPgPrepare = function(Handle, Name, Command: Pointer; Count: Int32; Types: Pointer): Pointer; cdecl;
  TPgExecPrepared = function(Handle, Name: Pointer; Count: Int32; Values, Lengths, Formats: Pointer;
    ResultFormat: Int32): Pointer; cdecl;
  TPgErrorField = function(Reply: Pointer; Field: Int32): Pointer; cdecl;
  TPgColumnText = function(Reply: Pointer; Column: Int32): Pointer; cdecl;
  TPgColumnInt = function(Reply: Pointer; Column: Int32): Int32; cdecl;
  TPgCellText = function(Reply: Pointer; Row, Column: Int32): Pointer; cdecl;
  TPgCellInt = function(Reply: Pointer; Row, Column: Int32): Int32; cdecl;

function c_dlopen(Name: Pointer; Flags: Int32): Pointer; external name 'dlopen';
function c_dlsym(Handle, Name: Pointer): Pointer; external name 'dlsym';
function c_malloc(Size: UInt64): Pointer; external name 'malloc';
procedure c_free(Memory: Pointer); external name 'free';
function c_memset(Target: Pointer; Value: Int32; Count: UInt64): Pointer; external name 'memset';
function c_memcpy(Target, Source: Pointer; Count: UInt64): Pointer; external name 'memcpy';
function c_strlen(Text: Pointer): Int64; external name 'strlen';

const
  LibraryName = 'libpq.so.5';
  LoadNow = 2;
  ConnectionOk = 0;
  ReplyCommandOk = 1;
  ReplyRowsOk = 2;
  { PG_DIAG_SQLSTATE }
  FieldSqlState = 67;
  ConnectTimeoutSeconds = '5';
  { the OIDs of the PostgreSQL types that matter }
  OidBool = 16;
  OidInt8 = 20;
  OidInt2 = 21;
  OidInt4 = 23;
  OidText = 25;
  OidOid = 26;
  OidFloat4 = 700;
  OidFloat8 = 701;
  OidMoney = 790;
  OidDate = 1082;
  OidTime = 1083;
  OidTimestamp = 1114;
  OidTimestampZone = 1184;
  OidTimeZone = 1266;
  OidNumeric = 1700;
  StateMarker = PgStateMarker;
  { feature_not_supported: what the server answers when a prepared statement would now give
    other columns («cached plan must not change result type») }
  StateOtherColumns = '0A000';

var
  GLoaded: Boolean;
  PQconnectdbParams: TPgConnect;
  PQstatus: TPgHandleToInt;
  PQerrorMessage: TPgHandleToText;
  PQfinish: TPgHandleProcedure;
  PQexec: TPgExec;
  PQexecParams: TPgExecParams;
  PQprepare: TPgPrepare;
  PQexecPrepared: TPgExecPrepared;
  PQresultStatus: TPgHandleToInt;
  PQresultErrorMessage: TPgHandleToText;
  PQresultErrorField: TPgErrorField;
  PQclear: TPgHandleProcedure;
  PQntuples: TPgHandleToInt;
  PQnfields: TPgHandleToInt;
  PQcmdTuples: TPgHandleToText;
  PQfname: TPgColumnText;
  PQftype: TPgColumnInt;
  PQgetvalue: TPgCellText;
  PQgetlength: TPgCellInt;
  PQgetisnull: TPgCellInt;

function Symbol(Handle: Pointer; const Name: string): Pointer;
begin
  Result := c_dlsym(Handle, Pointer(Name));
  if Result = nil then
    raise EDbLibrary.CreateFor('PostgreSQL', LibraryName, 'libpq, libpq5', Name);
end;

procedure PgLoad;
var
  Handle: Pointer;
  Name: string;
begin
  if GLoaded then
    Exit;
  Name := LibraryName;
  Handle := c_dlopen(Pointer(Name), LoadNow);
  if Handle = nil then
    raise EDbLibrary.CreateFor('PostgreSQL', LibraryName, 'libpq, libpq5', '');
  PQconnectdbParams := TPgConnect(Symbol(Handle, 'PQconnectdbParams'));
  PQstatus := TPgHandleToInt(Symbol(Handle, 'PQstatus'));
  PQerrorMessage := TPgHandleToText(Symbol(Handle, 'PQerrorMessage'));
  PQfinish := TPgHandleProcedure(Symbol(Handle, 'PQfinish'));
  PQexec := TPgExec(Symbol(Handle, 'PQexec'));
  PQexecParams := TPgExecParams(Symbol(Handle, 'PQexecParams'));
  PQprepare := TPgPrepare(Symbol(Handle, 'PQprepare'));
  PQexecPrepared := TPgExecPrepared(Symbol(Handle, 'PQexecPrepared'));
  PQresultStatus := TPgHandleToInt(Symbol(Handle, 'PQresultStatus'));
  PQresultErrorMessage := TPgHandleToText(Symbol(Handle, 'PQresultErrorMessage'));
  PQresultErrorField := TPgErrorField(Symbol(Handle, 'PQresultErrorField'));
  PQclear := TPgHandleProcedure(Symbol(Handle, 'PQclear'));
  PQntuples := TPgHandleToInt(Symbol(Handle, 'PQntuples'));
  PQnfields := TPgHandleToInt(Symbol(Handle, 'PQnfields'));
  PQcmdTuples := TPgHandleToText(Symbol(Handle, 'PQcmdTuples'));
  PQfname := TPgColumnText(Symbol(Handle, 'PQfname'));
  PQftype := TPgColumnInt(Symbol(Handle, 'PQftype'));
  PQgetvalue := TPgCellText(Symbol(Handle, 'PQgetvalue'));
  PQgetlength := TPgCellInt(Symbol(Handle, 'PQgetlength'));
  PQgetisnull := TPgCellInt(Symbol(Handle, 'PQgetisnull'));
  GLoaded := True;
end;

{ A C text (zero-terminated) into a string of ours; '' if the pointer is null. }
function FromC(Text: Pointer): string;
begin
  if Text = nil then
    Exit('');
  Result := BytesToString(Text, Int(c_strlen(Text)));
end;

{ A zero-terminated copy of the text, to be released with free: a pointer that stays
  valid as long as the library needs it, even for an empty text. }
function ToC(const Text: string): Pointer;
begin
  Result := c_malloc(UInt64(Length(Text) + 1));
  c_memset(Result, 0, UInt64(Length(Text) + 1));
  if Length(Text) > 0 then
    c_memcpy(Result, Pointer(Text), UInt64(Length(Text)));
end;

procedure PutPointer(Table: Pointer; Index: Int; Value: Pointer);
begin
  c_memcpy(Pointer(UInt64(Table) + UInt64(Index * 8)), @Value, 8);
end;

{ The value goes through a local variable: with @Result the compiler (Blaise 0.17.0-SNAPSHOT)
  stops with «address taken of promoted register» while compiling the caller. }
function GetPointer(Table: Pointer; Index: Int): Pointer;
var
  Slot: Pointer;
begin
  Slot := nil;
  c_memcpy(@Slot, Pointer(UInt64(Table) + UInt64(Index * 8)), 8);
  Result := Slot;
end;

function IsNameByte(Code: Int): Boolean;
begin
  Result := ((Code >= 65) and (Code <= 90)) or ((Code >= 97) and (Code <= 122)) or ((Code >= 48) and (Code <= 57))
    or (Code = 95);
end;

{ PgNumbered, for who keeps the numbers too: Indexes has, and gets, the number of each name of Names. }
function NumberedSql(const Sql: string; Names: TList<String>; Indexes: TDictionary<string, Int>): string;
var
  Builder: TStringBuilder;
  Position, Start, Number: Int;
  Name: string;
begin
  Builder := TStringBuilder.Create();
  Position := 0;
  Start := 0;
  while Position < Length(Sql) do
  begin
    if (Sql[Position] = 58) and (Position + 1 < Length(Sql)) and IsNameByte(Sql[Position + 1])
      and ((Position = 0) or (Sql[Position - 1] <> 58)) then
    begin
      Builder.Append(Copy(Sql, Start, Position - Start));
      Start := Position + 1;
      Position := Start;
      while (Position < Length(Sql)) and IsNameByte(Sql[Position]) do
        Position := Position + 1;
      Name := LowerCase(Copy(Sql, Start, Position - Start));
      if not Indexes.TryGetValue(Name, Number) then
      begin
        Names.Add(Name);
        Number := Names.Count;
        Indexes.Add(Name, Number);
      end;
      Builder.Append('$' + IntToStr(Number));
      Start := Position;
    end
    else
      Position := Position + 1;
  end;
  Builder.Append(Copy(Sql, Start, Length(Sql) - Start));
  Result := Builder.ToString();
end;

function PgNumbered(const Sql: string; Names: TList<String>): string;
var
  Indexes: TDictionary<string, Int>;
  Index: Int;
begin
  Indexes := TDictionary<string, Int>.Create();
  for Index := 0 to Names.Count - 1 do
    Indexes.Add(Names[Index], Index + 1);
  Result := NumberedSql(Sql, Names, Indexes);
end;

function PgSqlState(const Message: string): string;
var
  Position: Int;
begin
  Result := '';
  Position := Pos(StateMarker, Message);
  if (Position >= 0) and (Position + Length(StateMarker) + 5 <= Length(Message)) then
    Result := Copy(Message, Position + Length(StateMarker), 5);
end;

{ The message of a failed result, on one line, with the SQL state at the end. }
function ReplyProblem(Reply: Pointer; Connection: Pointer): string;
var
  State: string;
begin
  if Reply = nil then
    Exit(Trim(FromC(PQerrorMessage(Connection))));
  Result := Trim(FromC(PQresultErrorMessage(Reply)));
  if Result = '' then
    Result := Trim(FromC(PQerrorMessage(Connection)));
  State := FromC(PQresultErrorField(Reply, FieldSqlState));
  if State <> '' then
    Result := Result + StateMarker + State + ')';
end;

function ParseInteger(const Text: string): Int64;
var
  Index: Int;
  Negative: Boolean;
begin
  Result := 0;
  Negative := (Length(Text) > 0) and (Text[0] = 45);
  for Index := 0 to Length(Text) - 1 do
    if (Text[Index] >= 48) and (Text[Index] <= 57) then
      Result := Result * 10 + (Text[Index] - 48)
    else if (Index > 0) or not Negative then
      Break;
  if Negative then
    Result := -Result;
end;

{ ---------- TPgConnection ---------- }

constructor TPgConnection.Create(const Host: string; Port: Int; const User, Password, Database, SslMode, CaFile: string);
var
  Keys, Texts: TList<String>;
  Keywords, Values: Pointer;
  Index: Int;
  Problem: string;
begin
  inherited Create();
  FHandle := nil;
  FChanges := 0;
  FSecret := Password;
  PgLoad();
  Keys := TList<String>.Create();
  Texts := TList<String>.Create();
  Keys.Add('host'); Texts.Add(Host);
  if Port > 0 then
  begin
    Keys.Add('port'); Texts.Add(IntToStr(Port));
  end;
  Keys.Add('dbname'); Texts.Add(Database);
  Keys.Add('user'); Texts.Add(User);
  if Password <> '' then
  begin
    Keys.Add('password'); Texts.Add(Password);
  end;
  Keys.Add('client_encoding'); Texts.Add('UTF8');
  Keys.Add('connect_timeout'); Texts.Add(ConnectTimeoutSeconds);
  if SslMode <> '' then
  begin
    Keys.Add('sslmode'); Texts.Add(SslMode);
  end;
  if CaFile <> '' then
  begin
    Keys.Add('sslrootcert'); Texts.Add(CaFile);
  end;
  Keywords := c_malloc(UInt64((Keys.Count + 1) * 8));
  Values := c_malloc(UInt64((Keys.Count + 1) * 8));
  for Index := 0 to Keys.Count - 1 do
  begin
    PutPointer(Keywords, Index, ToC(Keys[Index]));
    PutPointer(Values, Index, ToC(Texts[Index]));
  end;
  PutPointer(Keywords, Keys.Count, nil);
  PutPointer(Values, Keys.Count, nil);
  FHandle := PQconnectdbParams(Keywords, Values, 0);
  for Index := 0 to Keys.Count - 1 do
  begin
    c_free(GetPointer(Keywords, Index));
    c_free(GetPointer(Values, Index));
  end;
  c_free(Keywords);
  c_free(Values);
  if FHandle = nil then
    raise EPostgres.Create('out of memory while opening the connection');
  if PQstatus(FHandle) <> ConnectionOk then
  begin
    Problem := Clean(Trim(FromC(PQerrorMessage(FHandle))));
    PQfinish(FHandle);
    FHandle := nil;
    raise EPostgres.Create(Problem);
  end;
end;

function TPgConnection.Clean(const Message: string): string;
begin
  Result := Message;
  if FSecret <> '' then
    Result := ReplaceAll(Result, FSecret, '***');
end;

procedure TPgConnection.Close;
begin
  if FHandle <> nil then
    PQfinish(FHandle);
  FHandle := nil;
end;

procedure TPgConnection.Exec(const Sql: string);
var
  Reply, Command: Pointer;
  Status: Int32;
  Problem: string;
begin
  if FHandle = nil then
    raise EPostgres.Create('connection closed');
  Command := ToC(Sql);
  Reply := PQexec(FHandle, Command);
  c_free(Command);
  Status := -1;
  if Reply <> nil then
    Status := PQresultStatus(Reply);
  if (Status <> ReplyCommandOk) and (Status <> ReplyRowsOk) then
  begin
    Problem := ReplyProblem(Reply, FHandle);
    if Reply <> nil then
      PQclear(Reply);
    raise EPostgres.Create(Problem);
  end;
  PQclear(Reply);
end;

function TPgConnection.Prepare(const Sql: string): TDbDriverStatement;
begin
  Result := TPgStatement.Create(Self, Sql);
end;

function TPgConnection.Changes: Int;
begin
  Result := FChanges;
end;

function TPgConnection.LastRowId: Int64;
var
  Statement: TPgStatement;
begin
  Statement := TPgStatement.Create(Self, 'select lastval()');
  try
    if not Statement.Step() then
      raise EPostgres.Create('no generated identifier');
    Result := Statement.ColumnInteger(0);
  finally
    Statement.Finalize();
  end;
end;

{ ---------- TPgStatement ---------- }

constructor TPgStatement.Create(Connection: TPgConnection; const Sql: string);
var
  Index: Int;
begin
  inherited Create();
  FConnection := Connection;
  FNames := TList<String>.Create();
  FValues := TList<String>.Create();
  FNulls := TList<Boolean>.Create();
  FTypes := TList<Int>.Create();
  FIndexes := TDictionary<string, Int>.Create();
  FSql := NumberedSql(Sql, FNames, FIndexes);
  for Index := 0 to FNames.Count - 1 do
  begin
    FValues.Add('');
    FNulls.Add(True);
    FTypes.Add(0);
  end;
  FReply := nil;
  FRow := -1;
  FRows := 0;
  FExecuted := False;
  FKept := False;
  FServerName := '';
  FServerTypes := TList<Int>.Create();
  FRetried := False;
end;

procedure TPgStatement.Finalize;
begin
  if FReply <> nil then
    PQclear(FReply);
  FReply := nil;
  ForgetOnServer();
end;

{ Releases the statement prepared on the server, if there is one and the connection is open. The
  name is ours (a number): no value enters the text. An answer that is an error is ignored: the
  server lets go of everything when the connection closes. }
procedure TPgStatement.ForgetOnServer;
var
  Command, Reply: Pointer;
begin
  if FServerName = '' then
    Exit;
  if FConnection.FHandle <> nil then
  begin
    Command := ToC('DEALLOCATE ' + FServerName);
    Reply := PQexec(FConnection.FHandle, Command);
    c_free(Command);
    if Reply <> nil then
      PQclear(Reply);
  end;
  FServerName := '';
  FServerTypes.Clear();
end;

function TPgStatement.SameTypes: Boolean;
var
  Index: Int;
begin
  Result := FServerTypes.Count = FTypes.Count;
  if Result then
    for Index := 0 to FTypes.Count - 1 do
      if FServerTypes[Index] <> FTypes[Index] then
        Exit(False);
end;

{ Back to its start: the rows are let go and no value stays bound. }
function TPgStatement.Reset: Boolean;
var
  Index: Int;
begin
  Result := False;
  if FConnection.FHandle = nil then
    Exit;
  if FReply <> nil then
    PQclear(FReply);
  FReply := nil;
  FRow := -1;
  FRows := 0;
  FExecuted := False;
  FRetried := False;
  for Index := 0 to FNames.Count - 1 do
  begin
    FValues.SetItem(Index, '');
    FNulls.SetItem(Index, True);
    FTypes.SetItem(Index, 0);
  end;
  FKept := True;
  Result := True;
end;

function TPgStatement.ParamIndex(const Name: string): Int;
begin
  { most callers write the name in lower case already: no copy for them }
  if FIndexes.TryGetValue(Name, Result) then
    Exit;
  if not FIndexes.TryGetValue(LowerCase(Name), Result) then
    Result := 0;
end;

procedure TPgStatement.BindText(Index: Int; const Value: string);
var
  Position: Int;
begin
  for Position := 0 to Length(Value) - 1 do
    if Value[Position] = 0 then
      raise EPostgres.Create('a text for PostgreSQL cannot contain a zero byte');
  FValues.SetItem(Index - 1, Value);
  FNulls.SetItem(Index - 1, False);
  FTypes.SetItem(Index - 1, OidText);
end;

procedure TPgStatement.BindInteger(Index: Int; Value: Int64);
begin
  FValues.SetItem(Index - 1, IntToStr(Value));
  FNulls.SetItem(Index - 1, False);
  FTypes.SetItem(Index - 1, OidInt8);
end;

procedure TPgStatement.BindFloat(Index: Int; Value: Float64);
begin
  { seventeen digits: the number that arrives is the one that was sent }
  FValues.SetItem(Index - 1, Format('%.17g', [Value]));
  FNulls.SetItem(Index - 1, False);
  FTypes.SetItem(Index - 1, OidFloat8);
end;

procedure TPgStatement.BindBoolean(Index: Int; Value: Boolean);
begin
  { like the Free Pascal version: an integer, 0 or 1 }
  if Value then
    FValues.SetItem(Index - 1, '1')
  else
    FValues.SetItem(Index - 1, '0');
  FNulls.SetItem(Index - 1, False);
  FTypes.SetItem(Index - 1, OidInt4);
end;

{ Declared with its type, so that it fits a date column and compares with one without a cast in the SQL. }
procedure TPgStatement.BindMoment(Index: Int; Kind: Int; const IsoText: string);
begin
  if Kind = DriverMomentInstant then
  begin
    { universal time, said so: the server must not read it in the zone of the session }
    BindText(Index, IsoText + '+00');
    FTypes.SetItem(Index - 1, OidTimestampZone);
    Exit;
  end;
  BindText(Index, IsoText);
  case Kind of
    DriverMomentDate: FTypes.SetItem(Index - 1, OidDate);
    DriverMomentTime: FTypes.SetItem(Index - 1, OidTime);
  else
    FTypes.SetItem(Index - 1, OidTimestamp);
  end;
end;

procedure TPgStatement.BindNull(Index: Int);
begin
  { unknown type: it adapts to the column (a null declared as text does not fit into a date) }
  FValues.SetItem(Index - 1, '');
  FNulls.SetItem(Index - 1, True);
  FTypes.SetItem(Index - 1, 0);
end;

procedure TPgStatement.Run;
var
  Command, Types, Values, ServerName, Prepared: Pointer;
  Index, Count: Int;
  Kind, Status: Int32;
  Problem, Touched: string;
begin
  FExecuted := True;
  if FConnection.FHandle = nil then
    raise EPostgres.Create('connection closed');
  Count := FNames.Count;
  Types := c_malloc(UInt64(Count * 4 + 4));
  Values := c_malloc(UInt64(Count * 8 + 8));
  for Index := 0 to Count - 1 do
  begin
    Kind := Int32(FTypes[Index]);
    c_memcpy(Pointer(UInt64(Types) + UInt64(Index * 4)), @Kind, 4);
    if FNulls[Index] then
      PutPointer(Values, Index, nil)
    else
      PutPointer(Values, Index, ToC(FValues[Index]));
  end;
  Problem := '';
  if (FServerName <> '') and not SameTypes() then
    ForgetOnServer();
  if FKept and (FServerName = '') then
  begin
    FConnection.FServerStatements := FConnection.FServerStatements + 1;
    FServerName := 'basedb_' + IntToStr(FConnection.FServerStatements);
    ServerName := ToC(FServerName);
    Command := ToC(FSql);
    Prepared := PQprepare(FConnection.FHandle, ServerName, Command, Int32(Count), Types);
    c_free(Command);
    c_free(ServerName);
    Status := -1;
    if Prepared <> nil then
      Status := PQresultStatus(Prepared);
    if Status <> ReplyCommandOk then
    begin
      Problem := ReplyProblem(Prepared, FConnection.FHandle);
      FServerName := '';
    end
    else
    begin
      FServerTypes.Clear();
      for Index := 0 to Count - 1 do
        FServerTypes.Add(FTypes[Index]);
    end;
    if Prepared <> nil then
      PQclear(Prepared);
  end;
  if Problem <> '' then
    FReply := nil
  else if FServerName <> '' then
  begin
    ServerName := ToC(FServerName);
    FReply := PQexecPrepared(FConnection.FHandle, ServerName, Int32(Count), Values, nil, nil, 0);
    c_free(ServerName);
  end
  else
  begin
    Command := ToC(FSql);
    FReply := PQexecParams(FConnection.FHandle, Command, Int32(Count), Types, Values, nil, nil, 0);
    c_free(Command);
  end;
  for Index := 0 to Count - 1 do
    if GetPointer(Values, Index) <> nil then
      c_free(GetPointer(Values, Index));
  c_free(Values);
  c_free(Types);
  Status := -1;
  if FReply <> nil then
    Status := PQresultStatus(FReply);
  if (Status <> ReplyCommandOk) and (Status <> ReplyRowsOk) then
  begin
    if Problem = '' then
      Problem := ReplyProblem(FReply, FConnection.FHandle);
    { prepared before the table changed: once, prepared anew (inside a transaction the error has
      already cancelled it, and the second attempt says so) }
    if (FServerName <> '') and not FRetried and (FReply <> nil)
      and (FromC(PQresultErrorField(FReply, FieldSqlState)) = StateOtherColumns) then
    begin
      FRetried := True;
      Finalize();
      Run();
      Exit;
    end;
    Finalize();
    raise EPostgres.Create(Problem);
  end;
  FRows := PQntuples(FReply);
  Touched := FromC(PQcmdTuples(FReply));
  if Touched <> '' then
    FConnection.FChanges := Int(ParseInteger(Touched))
  else
    FConnection.FChanges := 0;
end;

function TPgStatement.Step: Boolean;
begin
  if not FExecuted then
    Run();
  if FRow < FRows then
    FRow := FRow + 1;
  Result := FRow < FRows;
end;

function TPgStatement.ColumnCount: Int;
begin
  Result := 0;
  if FReply <> nil then
    Result := PQnfields(FReply);
end;

function TPgStatement.ColumnName(Column: Int): string;
begin
  Result := FromC(PQfname(FReply, Int32(Column)));
end;

function TPgStatement.Oid(Column: Int): Int;
begin
  Result := PQftype(FReply, Int32(Column));
end;

{ The name by which basedb.connection classifies the column the way SQLdb does with PostgreSQL:
  exact numbers (numeric, money) are read as reals. }
function TPgStatement.ColumnDeclaredType(Column: Int): string;
begin
  case Oid(Column) of
    OidInt4, OidInt2, OidOid: Result := 'INTEGER';
    OidInt8: Result := 'BIGINT';
    OidFloat4, OidFloat8, OidNumeric, OidMoney: Result := 'FLOAT';
    OidBool: Result := 'BOOLEAN';
    OidTimestamp, OidTimestampZone: Result := 'TIMESTAMP';
    OidDate: Result := 'DATE';
    OidTime, OidTimeZone: Result := 'TIME';
  else
    Result := 'VARCHAR';
  end;
end;

function TPgStatement.ColumnType(Column: Int): Int;
begin
  if (FRow < 0) or (FRow >= FRows) or (PQgetisnull(FReply, Int32(FRow), Int32(Column)) <> 0) then
    Exit(DriverNull);
  case Oid(Column) of
    OidInt4, OidInt2, OidOid, OidInt8, OidBool: Result := DriverInteger;
    OidFloat4, OidFloat8, OidNumeric, OidMoney: Result := DriverFloat;
  else
    Result := DriverText;
  end;
end;

function TPgStatement.ColumnText(Column: Int): string;
var
  Kind: Int;
begin
  Result := '';
  if (FRow < 0) or (FRow >= FRows) then
    Exit;
  Result := BytesToString(PQgetvalue(FReply, Int32(FRow), Int32(Column)), PQgetlength(FReply, Int32(FRow), Int32(Column)));
  { of a date, the part basedb.connection can read is kept; fractions and zone are in ColumnMomentShift }
  Kind := Oid(Column);
  if ((Kind = OidTimestamp) or (Kind = OidTimestampZone)) and (Length(Result) > 19) then
    Result := Copy(Result, 0, 19)
  else if ((Kind = OidTime) or (Kind = OidTimeZone)) and (Length(Result) > 8) then
    Result := Copy(Result, 0, 8);
end;

function TPgStatement.ColumnInteger(Column: Int): Int64;
var
  Text: string;
begin
  Text := ColumnText(Column);
  if Oid(Column) = OidBool then
  begin
    if Text = 't' then
      Exit(1);
    Exit(0);
  end;
  Result := ParseInteger(Text);
end;

function TPgStatement.ColumnFloat(Column: Int): Float64;
var
  Text: string;
begin
  Text := ColumnText(Column);
  Result := 0.0;
  if (Text = 'NaN') or (Text = 'Infinity') or (Text = '-Infinity') or (Text = '') then
    Exit;
  if not DbParseFloat(Text, Result) then
    Result := 0.0;
end;

{ «2026-12-09 18:30:15.25+01»: after the seconds, the fraction and (for a type with a time
  zone) the offset from universal time. SQLdb reads the universal value: here it is recovered
  by subtracting the offset. }
function TPgStatement.ColumnMomentShift(Column: Int): Float64;
var
  Text: string;
  Kind, Position, Digits, Hours, Minutes, Sign: Int;
  Fraction, Scale: Float64;
begin
  Result := 0.0;
  Kind := Oid(Column);
  if (Kind <> OidTimestamp) and (Kind <> OidTimestampZone) and (Kind <> OidTime) and (Kind <> OidTimeZone) then
    Exit;
  if (FRow < 0) or (FRow >= FRows) then
    Exit;
  Text := BytesToString(PQgetvalue(FReply, Int32(FRow), Int32(Column)), PQgetlength(FReply, Int32(FRow), Int32(Column)));
  if (Kind = OidTimestamp) or (Kind = OidTimestampZone) then
    Position := 19
  else
    Position := 8;
  if (Position < Length(Text)) and (Text[Position] = 46) then
  begin
    Position := Position + 1;
    Fraction := 0.0;
    Scale := 1.0;
    Digits := 0;
    while (Position < Length(Text)) and (Text[Position] >= 48) and (Text[Position] <= 57) do
    begin
      { SQLdb keeps milliseconds }
      if Digits < 3 then
      begin
        Scale := Scale / 10.0;
        Fraction := Fraction + (Text[Position] - 48) * Scale;
      end;
      Digits := Digits + 1;
      Position := Position + 1;
    end;
    Result := Fraction / 86400.0;
  end;
  if (Kind = OidTimestampZone) and (Position < Length(Text)) and ((Text[Position] = 43) or (Text[Position] = 45)) then
  begin
    Sign := 1;
    if Text[Position] = 45 then
      Sign := -1;
    Hours := 0;
    Minutes := 0;
    if Position + 2 < Length(Text) + 0 then
      Hours := (Text[Position + 1] - 48) * 10 + (Text[Position + 2] - 48);
    if (Position + 5 < Length(Text) + 0) and (Text[Position + 3] = 58) then
      Minutes := (Text[Position + 4] - 48) * 10 + (Text[Position + 5] - 48);
    Result := Result - Sign * (Hours * 60 + Minutes) / 1440.0;
  end;
end;

end.