{ MySQL and MariaDB: the binding to libmariadb (MariaDB Connector/C), which talks
  to both.

  The library (libmariadb.so.3) is loaded when needed, with dlopen, like libpq in basedb.postgres.

  Values travel ONLY as parameters of a prepared statement (mysql_stmt_*): the statement text
  goes to the server with «?» in place of the :name parameters, and the values are sent
  separately, in binary. There is no place in this file where a value is written into the SQL
  text, and none must be added: it is the project's rule against injection.

  MYSQL_BIND and MYSQL_FIELD are C structures: here they are built and read in memory, at the
  offsets they have on 64-bit Linux (checked against mariadb_stmt.h and mysql.h of MariaDB
  Connector/C 3.4, together with the option and type numbers). Rows arrive all at once
  (mysql_stmt_store_result), so several statements can stay open on the same connection;
  every column is read as text, except reals, read as 64-bit numbers. }
unit basedb.mysql;

interface

uses
  SysUtils, StrUtils, Generics.Collections, Net.Sockets, basedb.values, basedb.driver;

const
  { What precedes the MySQL error number at the end of an error message: «… (MySQL error 1062)». }
  MysqlCodeMarker = ' (MySQL error ';

type
  EMysql = class(Exception);

  TMyConnection = class(TDbDriverConnection)
  private
    FHandle: Pointer;
    FChanges: Int;
    FSecret: string;
    function Clean(const Message: string): string;
    function Problem: string;
  public
    { Socket: the file of a Unix socket, or ''. TlsMode: 0 whatever the library does, 1 required,
      2 required with certificate and name verified (with CaFile). }
    constructor Create(const Host: string; Port: Int; const User, Password, Database, Socket: string; TlsMode: Int;
      const CaFile: string);
    procedure Close; override;
    procedure Exec(const Sql: string); override;
    function Prepare(const Sql: string): TDbDriverStatement; override;
    function Changes: Int; override;
    function LastRowId: Int64; override;
  end;

  TMyStatement = class(TDbDriverStatement)
  private
    FConnection: TMyConnection;
    { the statement with «?» in place of the :name parameters }
    FSql: string;
    FNames: TList<String>;
    { the number of each name, from 1: a statement can have thousands, and each is looked up }
    FIndexes: TDictionary<string, Int>;
    { for each «?», in order, the number of its name }
    FOrder: TList<Int>;
    FKinds: TList<Int>;
    FTexts: TList<String>;
    FIntegers: TList<Int64>;
    FFloats: TList<Float64>;
    FHandle: Pointer;
    FMeta: Pointer;
    FColumns: Int;
    FBinds, FNulls, FLengths: Pointer;
    FBuffers: TList<Pointer>;
    FColumnNames: TList<String>;
    FColumnTypes: TList<String>;
    FColumnReal: TList<Boolean>;
    FExecuted, FHasRow: Boolean;
    { the handle was prepared by an earlier use of this statement (Reset) }
    FKeptHandle: Boolean;
    { how many columns its result had then }
    FKeptColumns: Int;
    procedure FreeResult;
    procedure Run;
    procedure DescribeResult;
    function Problem: string;
  public
    constructor Create(Connection: TMyConnection; const Sql: string);
    procedure Finalize; override;
    function Reset: Boolean; override;
    function ParamIndex(const Name: string): Int; override;
    procedure BindText(Index: Int; const Value: string); override;
    procedure BindInteger(Index: Int; Value: Int64); override;
    procedure BindFloat(Index: Int; Value: Float64); override;
    procedure BindBoolean(Index: Int; Value: Boolean); override;
    procedure BindNull(Index: Int); override;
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

{ Loads libmariadb; raises an exception saying what is missing if it is not there. Must be
  called at startup, while the program still has a single thread. }
procedure MysqlLoad;
{ The statement with «?» in place of the :name parameters; Names gets the distinct names (in
  lower case), Order gets, for each «?», the position of its name in Names. }
function MysqlMarked(const Sql: string; Names: TList<String>; Order: TList<Int>): string;
{ The MySQL error number inside this engine's message; 0 if there is none. }
function MysqlErrorCode(const Message: string): Int;

implementation

type
  TMyInit = function(Handle: Pointer): Pointer; cdecl;
  TMyOptions = function(Handle: Pointer; Option: Int32; Value: Pointer): Int32; cdecl;
  TMyConnect = function(Handle, Host, User, Password, Database: Pointer; Port: UInt32; Socket: Pointer; Flags: UInt64): Pointer; cdecl;
  TMyHandleProcedure = procedure(Handle: Pointer); cdecl;
  TMyHandleToText = function(Handle: Pointer): Pointer; cdecl;
  TMyHandleToInt = function(Handle: Pointer): UInt32; cdecl;
  TMyHandleToInt32 = function(Handle: Pointer): Int32; cdecl;
  TMyHandleToPointer = function(Handle: Pointer): Pointer; cdecl;
  TMyHandleToInt64 = function(Handle: Pointer): Int64; cdecl;
  TMyHandleToByte = function(Handle: Pointer): Int32; cdecl;
  TMyQuery = function(Handle, Text: Pointer; Size: UInt64): Int32; cdecl;
  TMyBind = function(Handle, Binds: Pointer): Int32; cdecl;
  TMyAttribute = function(Handle: Pointer; Attribute: Int32; Value: Pointer): Int32; cdecl;
  TMyField = function(Meta: Pointer; Index: UInt32): Pointer; cdecl;
  TMySsl = function(Handle, Key, Certificate, Authority, AuthorityPath, Cipher: Pointer): Int32; cdecl;

function c_dlopen(Name: Pointer; Flags: Int32): Pointer; external name 'dlopen';
function c_dlsym(Handle, Name: Pointer): Pointer; external name 'dlsym';
function c_malloc(Size: UInt64): Pointer; external name 'malloc';
procedure c_free(Memory: Pointer); external name 'free';
function c_memset(Target: Pointer; Value: Int32; Count: UInt64): Pointer; external name 'memset';
function c_memcpy(Target, Source: Pointer; Count: UInt64): Pointer; external name 'memcpy';
function c_strlen(Text: Pointer): Int64; external name 'strlen';

const
  LibraryName = 'libmariadb.so.3';
  LoadNow = 2;
  { MYSQL_BIND: 112 bytes }
  BindSize = 112;
  BindLength = 0;
  BindIsNull = 8;
  BindBuffer = 16;
  BindBufferLength = 64;
  BindBufferType = 96;
  { MYSQL_FIELD }
  FieldName = 0;
  FieldLength = 56;
  FieldMaxLength = 64;
  FieldFlags = 100;
  FieldDecimals = 104;
  FieldCharset = 108;
  FieldType = 112;
  { enum enum_field_types }
  TypeDecimal = 0;
  TypeTiny = 1;
  TypeShort = 2;
  TypeLong = 3;
  TypeFloat = 4;
  TypeDouble = 5;
  TypeNull = 6;
  TypeTimestamp = 7;
  TypeLongLong = 8;
  TypeInt24 = 9;
  TypeDate = 10;
  TypeTime = 11;
  TypeDateTime = 12;
  TypeYear = 13;
  TypeNewDecimal = 246;
  TypeString = 254;
  UnsignedFlag = 32;
  { enum mysql_option }
  OptionConnectTimeout = 0;
  OptionCharsetName = 7;
  OptionReadTimeout = 11;
  OptionWriteTimeout = 12;
  OptionVerifyServerCert = 21;
  OptionSslEnforce = 38;
  AttributeUpdateMaxLength = 0;
  FetchNoData = 100;
  ConnectTimeoutSeconds = 5;
  { a value converted to text by the library (number, date) always fits in here }
  MinimumBuffer = 64;
  CodeMarker = MysqlCodeMarker;
  KindNull = 0;
  { ER_NEED_REPREPARE }
  NeedsReprepare = 1615;
  { CR_NEW_STMT_METADATA }
  NewResultColumns = 2057;
  KindText = 1;
  KindInteger = 2;
  KindFloat = 3;

var
  GLoaded: Boolean;
  mysql_init: TMyInit;
  mysql_options: TMyOptions;
  mysql_real_connect: TMyConnect;
  mysql_close: TMyHandleProcedure;
  mysql_error: TMyHandleToText;
  mysql_errno: TMyHandleToInt;
  mysql_real_query: TMyQuery;
  mysql_store_result: TMyHandleToPointer;
  mysql_free_result: TMyHandleProcedure;
  mysql_ssl_set: TMySsl;
  mysql_stmt_init: TMyHandleToPointer;
  mysql_stmt_prepare: TMyQuery;
  mysql_stmt_bind_param: TMyBind;
  mysql_stmt_execute: TMyHandleToInt32;
  mysql_stmt_attr_set: TMyAttribute;
  mysql_stmt_store_result: TMyHandleToInt32;
  mysql_stmt_result_metadata: TMyHandleToPointer;
  mysql_stmt_field_count: TMyHandleToInt;
  mysql_fetch_field_direct: TMyField;
  mysql_stmt_bind_result: TMyBind;
  mysql_stmt_fetch: TMyHandleToInt32;
  mysql_stmt_affected_rows: TMyHandleToInt64;
  mysql_stmt_error: TMyHandleToText;
  mysql_stmt_errno: TMyHandleToInt;
  mysql_stmt_free_result: TMyHandleToByte;
  mysql_stmt_close: TMyHandleToByte;

function Symbol(Handle: Pointer; const Name: string): Pointer;
begin
  Result := c_dlsym(Handle, Pointer(Name));
  if Result = nil then
    raise EDbLibrary.CreateFor('MariaDB', LibraryName, 'mariadb-connector-c, libmariadb3', Name);
end;

procedure MysqlLoad;
var
  Handle: Pointer;
  Name: string;
begin
  if GLoaded then
    Exit;
  Name := LibraryName;
  Handle := c_dlopen(Pointer(Name), LoadNow);
  if Handle = nil then
    raise EDbLibrary.CreateFor('MariaDB', LibraryName, 'mariadb-connector-c, libmariadb3', '');
  mysql_init := TMyInit(Symbol(Handle, 'mysql_init'));
  mysql_options := TMyOptions(Symbol(Handle, 'mysql_options'));
  mysql_real_connect := TMyConnect(Symbol(Handle, 'mysql_real_connect'));
  mysql_close := TMyHandleProcedure(Symbol(Handle, 'mysql_close'));
  mysql_error := TMyHandleToText(Symbol(Handle, 'mysql_error'));
  mysql_errno := TMyHandleToInt(Symbol(Handle, 'mysql_errno'));
  mysql_real_query := TMyQuery(Symbol(Handle, 'mysql_real_query'));
  mysql_store_result := TMyHandleToPointer(Symbol(Handle, 'mysql_store_result'));
  mysql_free_result := TMyHandleProcedure(Symbol(Handle, 'mysql_free_result'));
  mysql_ssl_set := TMySsl(Symbol(Handle, 'mysql_ssl_set'));
  mysql_stmt_init := TMyHandleToPointer(Symbol(Handle, 'mysql_stmt_init'));
  mysql_stmt_prepare := TMyQuery(Symbol(Handle, 'mysql_stmt_prepare'));
  mysql_stmt_bind_param := TMyBind(Symbol(Handle, 'mysql_stmt_bind_param'));
  mysql_stmt_execute := TMyHandleToInt32(Symbol(Handle, 'mysql_stmt_execute'));
  mysql_stmt_attr_set := TMyAttribute(Symbol(Handle, 'mysql_stmt_attr_set'));
  mysql_stmt_store_result := TMyHandleToInt32(Symbol(Handle, 'mysql_stmt_store_result'));
  mysql_stmt_result_metadata := TMyHandleToPointer(Symbol(Handle, 'mysql_stmt_result_metadata'));
  mysql_stmt_field_count := TMyHandleToInt(Symbol(Handle, 'mysql_stmt_field_count'));
  mysql_fetch_field_direct := TMyField(Symbol(Handle, 'mysql_fetch_field_direct'));
  mysql_stmt_bind_result := TMyBind(Symbol(Handle, 'mysql_stmt_bind_result'));
  mysql_stmt_fetch := TMyHandleToInt32(Symbol(Handle, 'mysql_stmt_fetch'));
  mysql_stmt_affected_rows := TMyHandleToInt64(Symbol(Handle, 'mysql_stmt_affected_rows'));
  mysql_stmt_error := TMyHandleToText(Symbol(Handle, 'mysql_stmt_error'));
  mysql_stmt_errno := TMyHandleToInt(Symbol(Handle, 'mysql_stmt_errno'));
  mysql_stmt_free_result := TMyHandleToByte(Symbol(Handle, 'mysql_stmt_free_result'));
  mysql_stmt_close := TMyHandleToByte(Symbol(Handle, 'mysql_stmt_close'));
  GLoaded := True;
end;

function FromC(Text: Pointer): string;
begin
  if Text = nil then
    Exit('');
  Result := BytesToString(Text, Int(c_strlen(Text)));
end;

{ A zero-terminated copy of the text, to be released with free. }
function ToC(const Text: string): Pointer;
begin
  Result := c_malloc(UInt64(Length(Text) + 1));
  c_memset(Result, 0, UInt64(Length(Text) + 1));
  if Length(Text) > 0 then
    c_memcpy(Result, Pointer(Text), UInt64(Length(Text)));
end;

function At(Base: Pointer; Offset: Int): Pointer;
begin
  Result := Pointer(UInt64(Base) + UInt64(Offset));
end;

{ Values written and read in memory. They all go through a local variable: with the address of
  a parameter or of Result, in a small function, the compiler (Blaise 0.17.0-SNAPSHOT) stops
  while compiling the caller («address taken of promoted register»: README). }
procedure PutPointer(Target: Pointer; Value: Pointer);
var
  Slot: Pointer;
begin
  Slot := Value;
  c_memcpy(Target, @Slot, 8);
end;

procedure PutInt64(Target: Pointer; Value: Int64);
var
  Slot: Int64;
begin
  Slot := Value;
  c_memcpy(Target, @Slot, 8);
end;

procedure PutInt32(Target: Pointer; Value: Int32);
var
  Slot: Int32;
begin
  Slot := Value;
  c_memcpy(Target, @Slot, 4);
end;

procedure PutFloat(Target: Pointer; Value: Float64);
var
  Slot: Float64;
begin
  Slot := Value;
  c_memcpy(Target, @Slot, 8);
end;

function GetPointer(Source: Pointer): Pointer;
var
  Slot: Pointer;
begin
  Slot := nil;
  c_memcpy(@Slot, Source, 8);
  Result := Slot;
end;

function GetInt64(Source: Pointer): Int64;
var
  Slot: Int64;
begin
  Slot := 0;
  c_memcpy(@Slot, Source, 8);
  Result := Slot;
end;

function GetInt32(Source: Pointer): Int;
var
  Slot: Int32;
begin
  Slot := 0;
  c_memcpy(@Slot, Source, 4);
  Result := Slot;
end;

function GetByte(Source: Pointer): Int;
var
  Slot: Int32;
begin
  Slot := 0;
  c_memcpy(@Slot, Source, 1);
  Result := Slot;
end;

function GetFloat(Source: Pointer): Float64;
var
  Slot: Float64;
begin
  Slot := 0.0;
  c_memcpy(@Slot, Source, 8);
  Result := Slot;
end;

function IsNameByte(Code: Int): Boolean;
begin
  Result := ((Code >= 65) and (Code <= 90)) or ((Code >= 97) and (Code <= 122)) or ((Code >= 48) and (Code <= 57))
    or (Code = 95);
end;

{ MysqlMarked, for who keeps the numbers too: Indexes has, and gets, the number (from 1) of each name of Names. }
function MarkedSql(const Sql: string; Names: TList<String>; Order: TList<Int>; Indexes: TDictionary<string, Int>): string;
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
      Order.Add(Number - 1);
      Builder.Append('?');
      Start := Position;
    end
    else
      Position := Position + 1;
  end;
  Builder.Append(Copy(Sql, Start, Length(Sql) - Start));
  Result := Builder.ToString();
end;

function MysqlMarked(const Sql: string; Names: TList<String>; Order: TList<Int>): string;
var
  Indexes: TDictionary<string, Int>;
  Index: Int;
begin
  Indexes := TDictionary<string, Int>.Create();
  for Index := 0 to Names.Count - 1 do
    Indexes.Add(Names[Index], Index + 1);
  Result := MarkedSql(Sql, Names, Order, Indexes);
end;

function MysqlErrorCode(const Message: string): Int;
var
  Position: Int;
begin
  Result := 0;
  Position := Pos(CodeMarker, Message);
  if Position < 0 then
    Exit;
  Position := Position + Length(CodeMarker);
  while (Position < Length(Message)) and (Message[Position] >= 48) and (Message[Position] <= 57) do
  begin
    Result := Result * 10 + (Message[Position] - 48);
    Position := Position + 1;
  end;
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

{ ---------- TMyConnection ---------- }

constructor TMyConnection.Create(const Host: string; Port: Int; const User, Password, Database, Socket: string;
  TlsMode: Int; const CaFile: string);
var
  HostText, UserText, PasswordText, DatabaseText, SocketText, CharsetText, CaText: Pointer;
  Seconds: Pointer;
  Enabled: Pointer;
  Linked: Pointer;
  Failure: string;
begin
  inherited Create();
  FHandle := nil;
  FChanges := 0;
  FSecret := Password;
  MysqlLoad();
  FHandle := mysql_init(nil);
  if FHandle = nil then
    raise EMysql.Create('out of memory while opening the connection');
  CharsetText := ToC('utf8mb4');
  mysql_options(FHandle, OptionCharsetName, CharsetText);
  c_free(CharsetText);
  Seconds := c_malloc(8);
  PutInt64(Seconds, ConnectTimeoutSeconds);
  mysql_options(FHandle, OptionConnectTimeout, Seconds);
  c_free(Seconds);
  Enabled := c_malloc(8);
  PutInt64(Enabled, 1);
  CaText := nil;
  if TlsMode >= 1 then
    mysql_options(FHandle, OptionSslEnforce, Enabled);
  if TlsMode >= 2 then
  begin
    CaText := ToC(CaFile);
    mysql_ssl_set(FHandle, nil, nil, CaText, nil, nil);
    mysql_options(FHandle, OptionVerifyServerCert, Enabled);
  end
  else
  begin
    { without ca= there is nothing to verify the responder against }
    PutInt64(Enabled, 0);
    mysql_options(FHandle, OptionVerifyServerCert, Enabled);
  end;
  c_free(Enabled);
  HostText := ToC(Host);
  UserText := ToC(User);
  PasswordText := ToC(Password);
  DatabaseText := ToC(Database);
  SocketText := nil;
  if Socket <> '' then
    SocketText := ToC(Socket);
  Linked := mysql_real_connect(FHandle, HostText, UserText, PasswordText, DatabaseText, UInt32(Port), SocketText, 0);
  c_free(HostText);
  c_free(UserText);
  c_free(PasswordText);
  c_free(DatabaseText);
  if SocketText <> nil then
    c_free(SocketText);
  if CaText <> nil then
    c_free(CaText);
  if Linked = nil then
  begin
    Failure := Clean(Problem());
    mysql_close(FHandle);
    FHandle := nil;
    raise EMysql.Create(Failure);
  end;
end;

function TMyConnection.Clean(const Message: string): string;
begin
  Result := Message;
  if FSecret <> '' then
    Result := ReplaceAll(Result, FSecret, '***');
end;

function TMyConnection.Problem: string;
begin
  Result := Trim(FromC(mysql_error(FHandle))) + CodeMarker + IntToStr(mysql_errno(FHandle)) + ')';
end;

procedure TMyConnection.Close;
begin
  if FHandle <> nil then
    mysql_close(FHandle);
  FHandle := nil;
end;

{ Only fixed statements written by the engine (BEGIN, COMMIT, SET…): never a value supplied from outside. }
procedure TMyConnection.Exec(const Sql: string);
var
  Command, Rows: Pointer;
  Code: Int32;
begin
  if FHandle = nil then
    raise EMysql.Create('connection closed');
  Command := ToC(Sql);
  Code := mysql_real_query(FHandle, Command, UInt64(Length(Sql)));
  c_free(Command);
  if Code <> 0 then
    raise EMysql.Create(Problem());
  Rows := mysql_store_result(FHandle);
  if Rows <> nil then
    mysql_free_result(Rows);
end;

function TMyConnection.Prepare(const Sql: string): TDbDriverStatement;
begin
  Result := TMyStatement.Create(Self, Sql);
end;

function TMyConnection.Changes: Int;
begin
  Result := FChanges;
end;

function TMyConnection.LastRowId: Int64;
var
  Statement: TMyStatement;
begin
  Statement := TMyStatement.Create(Self, 'select last_insert_id()');
  try
    if not Statement.Step() then
      raise EMysql.Create('no generated identifier');
    Result := Statement.ColumnInteger(0);
  finally
    Statement.Finalize();
  end;
end;

{ ---------- TMyStatement ---------- }

constructor TMyStatement.Create(Connection: TMyConnection; const Sql: string);
var
  Index: Int;
begin
  inherited Create();
  FConnection := Connection;
  FNames := TList<String>.Create();
  FOrder := TList<Int>.Create();
  FKinds := TList<Int>.Create();
  FTexts := TList<String>.Create();
  FIntegers := TList<Int64>.Create();
  FFloats := TList<Float64>.Create();
  FBuffers := TList<Pointer>.Create();
  FColumnNames := TList<String>.Create();
  FColumnTypes := TList<String>.Create();
  FColumnReal := TList<Boolean>.Create();
  FIndexes := TDictionary<string, Int>.Create();
  FSql := MarkedSql(Sql, FNames, FOrder, FIndexes);
  for Index := 0 to FNames.Count - 1 do
  begin
    FKinds.Add(KindNull);
    FTexts.Add('');
    FIntegers.Add(0);
    FFloats.Add(0.0);
  end;
  FHandle := nil;
  FMeta := nil;
  FColumns := 0;
  FBinds := nil;
  FNulls := nil;
  FLengths := nil;
  FExecuted := False;
  FHasRow := False;
  FKeptHandle := False;
  FKeptColumns := 0;
end;

function TMyStatement.Problem: string;
begin
  Result := Trim(FromC(mysql_stmt_error(FHandle))) + CodeMarker + IntToStr(mysql_stmt_errno(FHandle)) + ')';
end;

procedure TMyStatement.Finalize;
begin
  if FMeta <> nil then
    mysql_free_result(FMeta);
  FMeta := nil;
  if FHandle <> nil then
  begin
    mysql_stmt_free_result(FHandle);
    mysql_stmt_close(FHandle);
  end;
  FHandle := nil;
  FreeResult();
end;

{ The statement stays prepared on the server; the rows, their slots and the values bound go. It was
  never executed (no handle), or the connection is gone: there is nothing to keep. The server counts
  the prepared statements of all its connections together (max_prepared_stmt_count, 16382 by
  default): whoever keeps them must keep few. }
function TMyStatement.Reset: Boolean;
var
  Index: Int;
begin
  if (FHandle = nil) or (FConnection.FHandle = nil) then
    Exit(False);
  if FMeta <> nil then
    mysql_free_result(FMeta);
  FMeta := nil;
  mysql_stmt_free_result(FHandle);
  FreeResult();
  FColumnNames.Clear();
  FColumnTypes.Clear();
  FColumnReal.Clear();
  FKeptColumns := FColumns;
  FColumns := 0;
  for Index := 0 to FKinds.Count - 1 do
  begin
    FKinds.SetItem(Index, KindNull);
    FTexts.SetItem(Index, '');
  end;
  FExecuted := False;
  FKeptHandle := True;
  Result := True;
end;

procedure TMyStatement.FreeResult;
var
  Index: Int;
begin
  for Index := 0 to FBuffers.Count - 1 do
    c_free(FBuffers[Index]);
  FBuffers.Clear();
  if FBinds <> nil then
    c_free(FBinds);
  FBinds := nil;
  if FNulls <> nil then
    c_free(FNulls);
  FNulls := nil;
  if FLengths <> nil then
    c_free(FLengths);
  FLengths := nil;
  FHasRow := False;
end;

function TMyStatement.ParamIndex(const Name: string): Int;
begin
  { most callers write the name in lower case already: no copy for them }
  if FIndexes.TryGetValue(Name, Result) then
    Exit;
  if not FIndexes.TryGetValue(LowerCase(Name), Result) then
    Result := 0;
end;

procedure TMyStatement.BindText(Index: Int; const Value: string);
begin
  FKinds.SetItem(Index - 1, KindText);
  FTexts.SetItem(Index - 1, Value);
end;

procedure TMyStatement.BindInteger(Index: Int; Value: Int64);
begin
  FKinds.SetItem(Index - 1, KindInteger);
  FIntegers.SetItem(Index - 1, Value);
end;

procedure TMyStatement.BindFloat(Index: Int; Value: Float64);
begin
  FKinds.SetItem(Index - 1, KindFloat);
  FFloats.SetItem(Index - 1, Value);
end;

procedure TMyStatement.BindBoolean(Index: Int; Value: Boolean);
begin
  if Value then
    BindInteger(Index, 1)
  else
    BindInteger(Index, 0);
end;

procedure TMyStatement.BindNull(Index: Int);
begin
  FKinds.SetItem(Index - 1, KindNull);
end;

procedure TMyStatement.Run;
var
  Command, Params, Bind, Value: Pointer;
  ParamBuffers: TList<Pointer>;
  Position, Name, Index: Int;
  Whole: Int64;
  Real: Float64;
  Failed: Boolean;
  Failure, Text: string;
begin
  FExecuted := True;
  if FConnection.FHandle = nil then
    raise EMysql.Create('connection closed');
  if FHandle = nil then
  begin
    FKeptHandle := False;
    FHandle := mysql_stmt_init(FConnection.FHandle);
    if FHandle = nil then
      raise EMysql.Create(FConnection.Problem());
    Command := ToC(FSql);
    Failed := mysql_stmt_prepare(FHandle, Command, UInt64(Length(FSql))) <> 0;
    c_free(Command);
    if Failed then
    begin
      Failure := Problem();
      Finalize();
      raise EMysql.Create(Failure);
    end;
  end;
  { the values: one MYSQL_BIND for each «?», with its type; text is sent with its length,
    so it can contain any byte }
  Params := nil;
  ParamBuffers := TList<Pointer>.Create();
  if FOrder.Count > 0 then
  begin
    Params := c_malloc(UInt64(FOrder.Count * BindSize));
    c_memset(Params, 0, UInt64(FOrder.Count * BindSize));
    for Position := 0 to FOrder.Count - 1 do
    begin
      Name := FOrder[Position];
      Bind := At(Params, Position * BindSize);
      if FKinds[Name] = KindNull then
        PutInt32(At(Bind, BindBufferType), TypeNull)
      else if FKinds[Name] = KindText then
      begin
        Text := FTexts[Name];
        Value := ToC(Text);
        ParamBuffers.Add(Value);
        PutInt32(At(Bind, BindBufferType), TypeString);
        PutPointer(At(Bind, BindBuffer), Value);
        PutInt64(At(Bind, BindBufferLength), Length(Text));
        { the length: a separate 64-bit number, which the structure points to }
        Value := c_malloc(8);
        ParamBuffers.Add(Value);
        PutInt64(Value, Length(Text));
        PutPointer(At(Bind, BindLength), Value);
      end
      else if FKinds[Name] = KindInteger then
      begin
        Whole := FIntegers[Name];
        Value := c_malloc(8);
        ParamBuffers.Add(Value);
        PutInt64(Value, Whole);
        PutInt32(At(Bind, BindBufferType), TypeLongLong);
        PutPointer(At(Bind, BindBuffer), Value);
      end
      else
      begin
        Real := FFloats[Name];
        Value := c_malloc(8);
        ParamBuffers.Add(Value);
        PutFloat(Value, Real);
        PutInt32(At(Bind, BindBufferType), TypeDouble);
        PutPointer(At(Bind, BindBuffer), Value);
      end;
    end;
  end;
  Failed := False;
  if Params <> nil then
    Failed := mysql_stmt_bind_param(FHandle, Params) <> 0;
  if not Failed then
    Failed := mysql_stmt_execute(FHandle) <> 0;
  for Index := 0 to ParamBuffers.Count - 1 do
    c_free(ParamBuffers[Index]);
  if Params <> nil then
    c_free(Params);
  { a statement kept from an earlier use, and the tables changed since: the server wants it
    prepared again (error 1615, nothing was executed), or the library finds a result with other
    columns than the ones it knew (error 2057: only a statement that reads rows). Once, from the start. }
  if Failed and FKeptHandle and ((mysql_stmt_errno(FHandle) = NeedsReprepare)
    or (mysql_stmt_errno(FHandle) = NewResultColumns)) then
  begin
    mysql_stmt_close(FHandle);
    FHandle := nil;
    Run();
    Exit;
  end;
  if Failed then
  begin
    Failure := Problem();
    Finalize();
    raise EMysql.Create(Failure);
  end;
  FColumns := Int(mysql_stmt_field_count(FHandle));
  { kept from an earlier use, and the result has now other columns (the table changed): the library
    refuses the old slots (error 2057). It reads rows, so it can be run again: prepared anew. }
  if FKeptHandle and (FColumns <> FKeptColumns) then
  begin
    mysql_stmt_free_result(FHandle);
    mysql_stmt_close(FHandle);
    FHandle := nil;
    Run();
    Exit;
  end;
  if FColumns = 0 then
  begin
    FConnection.FChanges := Int(mysql_stmt_affected_rows(FHandle));
    Exit;
  end;
  FConnection.FChanges := 0;
  DescribeResult();
end;

{ After a select is executed: all the rows in memory, then a slot for each column of the
  current row. The library tells how long the longest value of each column is. }
procedure TMyStatement.DescribeResult;
var
  Flag, Field, Bind, Buffer: Pointer;
  Column, Kind, Flags, Decimals, Size: Int;
  Longest, Display: Int64;
  Failure, Declared: string;
  Real: Boolean;
begin
  Flag := c_malloc(8);
  PutInt64(Flag, 1);
  mysql_stmt_attr_set(FHandle, AttributeUpdateMaxLength, Flag);
  c_free(Flag);
  if mysql_stmt_store_result(FHandle) <> 0 then
  begin
    Failure := Problem();
    Finalize();
    raise EMysql.Create(Failure);
  end;
  FMeta := mysql_stmt_result_metadata(FHandle);
  if FMeta = nil then
  begin
    Failure := Problem();
    Finalize();
    raise EMysql.Create(Failure);
  end;
  FBinds := c_malloc(UInt64(FColumns * BindSize));
  c_memset(FBinds, 0, UInt64(FColumns * BindSize));
  FNulls := c_malloc(UInt64(FColumns));
  c_memset(FNulls, 0, UInt64(FColumns));
  FLengths := c_malloc(UInt64(FColumns * 8));
  c_memset(FLengths, 0, UInt64(FColumns * 8));
  for Column := 0 to FColumns - 1 do
  begin
    Field := mysql_fetch_field_direct(FMeta, UInt32(Column));
    FColumnNames.Add(FromC(GetPointer(At(Field, FieldName))));
    Kind := GetInt32(At(Field, FieldType));
    Flags := GetInt32(At(Field, FieldFlags));
    Decimals := GetInt32(At(Field, FieldDecimals));
    Display := GetInt64(At(Field, FieldLength));
    Longest := GetInt64(At(Field, FieldMaxLength));
    { the name by which basedb.connection classifies the column the way SQLdb does with MySQL
      (mysqlconn.inc, MySQLDataType): decimals are read as reals, or as integers when they have
      no digits after the decimal point }
    Real := False;
    Declared := 'VARCHAR';
    if Kind = TypeLongLong then
      Declared := 'BIGINT'
    else if (Kind = TypeTiny) or (Kind = TypeShort) or (Kind = TypeYear) then
      Declared := 'INTEGER'
    else if (Kind = TypeLong) or (Kind = TypeInt24) then
    begin
      if (Flags and UnsignedFlag) <> 0 then
        Declared := 'BIGINT'
      else
        Declared := 'INTEGER';
    end
    else if (Kind = TypeDecimal) or (Kind = TypeNewDecimal) then
    begin
      if (Decimals = 0) and (Display < 20) then
        Declared := 'BIGINT'
      else
        Declared := 'FLOAT';
    end
    else if (Kind = TypeFloat) or (Kind = TypeDouble) then
    begin
      Declared := 'FLOAT';
      Real := True;
    end
    else if (Kind = TypeTimestamp) or (Kind = TypeDateTime) then
      Declared := 'TIMESTAMP'
    else if Kind = TypeDate then
      Declared := 'DATE'
    else if Kind = TypeTime then
      Declared := 'TIME';
    FColumnTypes.Add(Declared);
    FColumnReal.Add(Real);
    Bind := At(FBinds, Column * BindSize);
    if Real then
    begin
      Buffer := c_malloc(8);
      c_memset(Buffer, 0, 8);
      PutInt32(At(Bind, BindBufferType), TypeDouble);
      PutInt64(At(Bind, BindBufferLength), 8);
    end
    else
    begin
      Size := MinimumBuffer;
      if Longest > Size then
        Size := Int(Longest);
      Buffer := c_malloc(UInt64(Size + 1));
      c_memset(Buffer, 0, UInt64(Size + 1));
      PutInt32(At(Bind, BindBufferType), TypeString);
      PutInt64(At(Bind, BindBufferLength), Size);
    end;
    FBuffers.Add(Buffer);
    PutPointer(At(Bind, BindBuffer), Buffer);
    PutPointer(At(Bind, BindIsNull), At(FNulls, Column));
    PutPointer(At(Bind, BindLength), At(FLengths, Column * 8));
  end;
  if mysql_stmt_bind_result(FHandle, FBinds) <> 0 then
  begin
    Failure := Problem();
    Finalize();
    raise EMysql.Create(Failure);
  end;
end;

function TMyStatement.Step: Boolean;
var
  Code: Int32;
  Failure: string;
begin
  if not FExecuted then
    Run();
  FHasRow := False;
  if (FHandle = nil) or (FColumns = 0) then
    Exit(False);
  Code := mysql_stmt_fetch(FHandle);
  if Code = FetchNoData then
    Exit(False);
  if Code <> 0 then
  begin
    if Code = 1 then
      Failure := Problem()
    else
      Failure := 'a value does not fit the prepared buffer (code ' + IntToStr(Code) + ')';
    Finalize();
    raise EMysql.Create(Failure);
  end;
  FHasRow := True;
  Result := True;
end;

function TMyStatement.ColumnCount: Int;
begin
  Result := FColumns;
end;

function TMyStatement.ColumnName(Column: Int): string;
begin
  Result := FColumnNames[Column];
end;

function TMyStatement.ColumnDeclaredType(Column: Int): string;
begin
  Result := FColumnTypes[Column];
end;

function TMyStatement.ColumnType(Column: Int): Int;
var
  Declared: string;
begin
  if (not FHasRow) or (GetByte(At(FNulls, Column)) <> 0) then
    Exit(DriverNull);
  Declared := FColumnTypes[Column];
  if (Declared = 'INTEGER') or (Declared = 'BIGINT') then
    Result := DriverInteger
  else if Declared = 'FLOAT' then
    Result := DriverFloat
  else
    Result := DriverText;
end;

function TMyStatement.ColumnText(Column: Int): string;
var
  Declared: string;
begin
  Result := '';
  if not FHasRow then
    Exit;
  if FColumnReal[Column] then
    Exit(DbFloatText(GetFloat(FBuffers[Column])));
  Result := BytesToString(FBuffers[Column], Int(GetInt64(At(FLengths, Column * 8))));
  { of a date, the part basedb.connection can read is kept; fractions are in ColumnMomentShift }
  Declared := FColumnTypes[Column];
  if (Declared = 'TIMESTAMP') and (Length(Result) > 19) then
    Result := Copy(Result, 0, 19)
  else if (Declared = 'TIME') and (Length(Result) > 8) and (Result[0] <> 45) then
    Result := Copy(Result, 0, 8);
end;

function TMyStatement.ColumnInteger(Column: Int): Int64;
begin
  if FColumnReal[Column] then
    Exit(Round(GetFloat(FBuffers[Column])));
  Result := ParseInteger(ColumnText(Column));
end;

function TMyStatement.ColumnFloat(Column: Int): Float64;
var
  Text: string;
begin
  Result := 0.0;
  if not FHasRow then
    Exit;
  if FColumnReal[Column] then
    Exit(GetFloat(FBuffers[Column]));
  Text := ColumnText(Column);
  if (Text = '') or not DbParseFloat(Text, Result) then
    Result := 0.0;
end;

{ «2026-12-09 18:30:15.250000»: the fraction after the seconds, in milliseconds as SQLdb keeps it. }
function TMyStatement.ColumnMomentShift(Column: Int): Float64;
var
  Text, Declared: string;
  Position, Digits: Int;
  Fraction, Scale: Float64;
begin
  Result := 0.0;
  Declared := FColumnTypes[Column];
  if (not FHasRow) or ((Declared <> 'TIMESTAMP') and (Declared <> 'TIME')) then
    Exit;
  Text := BytesToString(FBuffers[Column], Int(GetInt64(At(FLengths, Column * 8))));
  if Declared = 'TIMESTAMP' then
    Position := 19
  else
    Position := 8;
  if (Position >= Length(Text)) or (Text[Position] <> 46) then
    Exit;
  Position := Position + 1;
  Fraction := 0.0;
  Scale := 1.0;
  Digits := 0;
  while (Position < Length(Text)) and (Text[Position] >= 48) and (Text[Position] <= 57) do
  begin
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

end.
