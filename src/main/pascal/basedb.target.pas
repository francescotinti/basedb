{ Where a database lives, read from an address: the SQLite file, or
  postgres://user:password@host:port/database and mysql://… (or mariadb://…) with the options
  ?socket=/path, ?tls=require, ?tls=verify&ca=/file. }
unit basedb.target;

interface

uses
  SysUtils, StrUtils, Net.Sockets;

type
  TDbKind = (dkSqlite, dkPostgres, dkMysql);

  { What is wrong with an address. }
  TDbAddressProblem = (apMissingUser, apMissingDatabase, apUnknownOption, apInvalidPath, apVerifyNeedsCa,
    apCaNeedsVerify, apInvalidPort, apIncomplete);

  { An address DbParseTarget cannot read. The message never carries the password. Detail is the
    offending option for apUnknownOption, otherwise ''. }
  EDbAddress = class(Exception)
  public
    Problem: TDbAddressProblem;
    Detail: string;
    constructor CreateFor(const Name: string; AProblem: TDbAddressProblem; const ADetail: string);
  end;

  { Connection encryption: whatever the client library does by itself; required without
    verifying who responds; required with the server's certificate and name verified. }
  TDbTls = (dtDefault, dtRequire, dtVerify);

  { For SQLite only Database (the file) matters. }
  TDbTarget = class
  public
    Kind: TDbKind;
    Host, User, Password, Database: string;
    { false if the address carries no password (user@host): the caller supplies it
      from wherever it is kept, for example with DbEnvironment }
    PasswordGiven: Boolean;
    Port: Int;
    { Unix socket instead of the network (PostgreSQL: the directory; MySQL: the file) }
    Socket: string;
    Tls: TDbTls;
    CaFile: string;
  end;

{ True for postgres://…, postgresql://…, mysql://… and mariadb://…: server addresses, not files. }
function DbIsUrl(const Target: string): Boolean;
{ Parses an address; whatever is not a server address is the SQLite file. Name is only used
  in messages. A wrong address is an exception that does not reveal the password. }
function DbParseTarget(const Name, Target: string): TDbTarget;
{ An environment variable, '' if missing. Not GetEnvironmentVariable: in Blaise 0.17.0-SNAPSHOT
  it does not release the text it returns. }
function DbEnvironment(const Name: string): string;

implementation

function c_getenv(Name: Pointer): Pointer; external name 'getenv';
function c_strlen(Text: Pointer): Int64; external name 'strlen';

constructor EDbAddress.CreateFor(const Name: string; AProblem: TDbAddressProblem; const ADetail: string);
var
  Reason: string;
begin
  case AProblem of
    apMissingUser: Reason := 'missing user@host';
    apMissingDatabase: Reason := 'missing database name after host/';
    apUnknownOption: Reason := 'unknown option "' + ADetail + '" (allowed: socket=/path, tls=require, tls=verify, ca=/file)';
    apInvalidPath: Reason := 'invalid path';
    apVerifyNeedsCa: Reason := 'tls=verify also needs ca=/file with the authority certificate';
    apCaNeedsVerify: Reason := 'ca= is only used with tls=verify';
    apInvalidPort: Reason := 'invalid port';
  else
    Reason := 'expected kind://user:password@host:port/database';
  end;
  inherited Create('database address ' + Name + ': ' + Reason);
  Problem := AProblem;
  Detail := ADetail;
end;

function DbEnvironment(const Name: string): string;
var
  Value: Pointer;
begin
  Value := c_getenv(Pointer(Name));
  if Value = nil then
    Exit('');
  Result := BytesToString(Value, Int(c_strlen(Value)));
end;

function DbIsUrl(const Target: string): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(Target);
  Result := StartsStr('postgres://', Lower) or StartsStr('postgresql://', Lower) or StartsStr('mysql://', Lower)
    or StartsStr('mariadb://', Lower);
end;

function HexDigit(Code: Int): Int;
begin
  if (Code >= 48) and (Code <= 57) then
    Exit(Code - 48);
  if (Code >= 65) and (Code <= 70) then
    Exit(Code - 55);
  if (Code >= 97) and (Code <= 102) then
    Exit(Code - 87);
  Result := -1;
end;

function PercentDecode(const Text: string): string;
var
  Builder: TStringBuilder;
  Position: Int;
begin
  Builder := TStringBuilder.Create();
  Position := 0;
  while Position < Length(Text) do
  begin
    if (Text[Position] = 37) and (Position + 2 < Length(Text)) and (HexDigit(Text[Position + 1]) >= 0)
      and (HexDigit(Text[Position + 2]) >= 0) then
    begin
      Builder.AppendByte(HexDigit(Text[Position + 1]) * 16 + HexDigit(Text[Position + 2]));
      Position := Position + 3;
    end
    else
    begin
      Builder.AppendByte(Text[Position]);
      Position := Position + 1;
    end;
  end;
  Result := Builder.ToString();
end;

function LastPosOf(Code: Int; const Text: string): Int;
var
  Position: Int;
begin
  Result := -1;
  for Position := 0 to Length(Text) - 1 do
    if Text[Position] = Code then
      Result := Position;
end;

function TextFrom(const Text: string; Start: Int): string;
begin
  Result := Copy(Text, Start, Length(Text) - Start);
end;

function DbParseTarget(const Name, Target: string): TDbTarget;
var
  Scheme, Rest, Auth, HostPort, Options, Option, Key, Value, PortText: string;
  Position, Index, Number: Int;
begin
  Result := TDbTarget.Create();
  Result.Kind := dkSqlite;
  Result.Host := '';
  Result.User := '';
  Result.Password := '';
  Result.PasswordGiven := False;
  Result.Port := 0;
  Result.Socket := '';
  Result.Tls := dtDefault;
  Result.CaFile := '';
  Result.Database := Target;
  if not DbIsUrl(Target) then
    Exit;
  Position := Pos('://', Target);
  Scheme := LowerCase(Copy(Target, 0, Position));
  Rest := TextFrom(Target, Position + 3);
  if (Scheme = 'postgres') or (Scheme = 'postgresql') then
    Result.Kind := dkPostgres
  else
    Result.Kind := dkMysql;
  { the last @ separates the credentials: a password may contain one, but not if written as %40 }
  Position := LastPosOf(64, Rest);
  if Position < 0 then
    raise EDbAddress.CreateFor(Name, apMissingUser, '');
  Auth := Copy(Rest, 0, Position);
  Rest := TextFrom(Rest, Position + 1);
  Position := Pos(':', Auth);
  if Position >= 0 then
  begin
    Result.User := PercentDecode(Copy(Auth, 0, Position));
    Result.Password := PercentDecode(TextFrom(Auth, Position + 1));
    Result.PasswordGiven := True;
  end
  else
    Result.User := PercentDecode(Auth);
  Position := Pos('/', Rest);
  if (Position < 0) or (Position = Length(Rest) - 1) then
    raise EDbAddress.CreateFor(Name, apMissingDatabase, '');
  HostPort := Copy(Rest, 0, Position);
  Rest := TextFrom(Rest, Position + 1);
  { options after the database name: ?socket=…&tls=…&ca=… }
  Position := Pos('?', Rest);
  if Position >= 0 then
  begin
    Options := TextFrom(Rest, Position + 1) + '&';
    Rest := Copy(Rest, 0, Position);
    while Options <> '' do
    begin
      Position := Pos('&', Options);
      Option := Copy(Options, 0, Position);
      Options := TextFrom(Options, Position + 1);
      if Option = '' then
        Continue;
      Position := Pos('=', Option);
      if Position < 0 then
      begin
        Key := '';
        Value := PercentDecode(Option);
      end
      else
      begin
        Key := LowerCase(Copy(Option, 0, Position));
        Value := PercentDecode(TextFrom(Option, Position + 1));
      end;
      if (Key = 'socket') and (Value <> '') and (Value[0] = 47) then
        Result.Socket := Value
      else if (Key = 'tls') and (LowerCase(Value) = 'require') then
        Result.Tls := dtRequire
      else if (Key = 'tls') and (LowerCase(Value) = 'verify') then
        Result.Tls := dtVerify
      else if (Key = 'ca') and (Value <> '') and (Value[0] = 47) then
        Result.CaFile := Value
      else
        raise EDbAddress.CreateFor(Name, apUnknownOption, Option);
    end;
    if (Pos(#10, Result.Socket + Result.CaFile) >= 0) or (Pos(#13, Result.Socket + Result.CaFile) >= 0) then
      raise EDbAddress.CreateFor(Name, apInvalidPath, '');
    if (Result.Tls = dtVerify) and (Result.CaFile = '') then
      raise EDbAddress.CreateFor(Name, apVerifyNeedsCa, '');
    if (Result.CaFile <> '') and (Result.Tls <> dtVerify) then
      raise EDbAddress.CreateFor(Name, apCaNeedsVerify, '');
  end;
  Result.Database := PercentDecode(Rest);
  Position := Pos(':', HostPort);
  if Position >= 0 then
  begin
    Result.Host := Copy(HostPort, 0, Position);
    PortText := TextFrom(HostPort, Position + 1);
    Number := 0;
    if (PortText = '') or (Length(PortText) > 5) then
      Number := -1
    else
      for Index := 0 to Length(PortText) - 1 do
        if (Number >= 0) and (PortText[Index] >= 48) and (PortText[Index] <= 57) then
          Number := Number * 10 + (PortText[Index] - 48)
        else
          Number := -1;
    if (Number < 1) or (Number > 65535) then
      raise EDbAddress.CreateFor(Name, apInvalidPort, '');
    Result.Port := Number;
  end
  else
    Result.Host := HostPort;
  if (Result.User = '') or (Result.Host = '') or (Result.Database = '') then
    raise EDbAddress.CreateFor(Name, apIncomplete, '');
end;
end.
