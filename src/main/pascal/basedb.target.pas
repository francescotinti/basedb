{ Dove sta una base di dati, letto da un indirizzo: il file di SQLite, oppure
  postgres://utente:parola@host:porta/base e mysql://… (o mariadb://…) con le opzioni
  ?socket=/percorso, ?tls=require, ?tls=verify&ca=/file. }
unit basedb.target;

interface

uses
  SysUtils, StrUtils, Net.Sockets;

type
  TDbKind = (dkSqlite, dkPostgres, dkMysql);

  { Cifratura della connessione: quella che la libreria client fa da sé; obbligatoria senza
    controllo di chi risponde; obbligatoria controllando certificato e nome del server. }
  TDbTls = (dtDefault, dtRequire, dtVerify);

  { Per SQLite conta solo Database (il file). }
  TDbTarget = class
  public
    Kind: TDbKind;
    Host, User, Password, Database: string;
    { falso se l'indirizzo non porta la parola d'ordine (utente@host): chi chiama la mette
      da dove la tiene, per esempio con DbEnvironment }
    PasswordGiven: Boolean;
    Port: Int;
    { socket Unix al posto della rete (PostgreSQL: la cartella; MySQL: il file) }
    Socket: string;
    Tls: TDbTls;
    CaFile: string;
  end;

{ Vero per postgres://…, postgresql://…, mysql://… e mariadb://…: indirizzi di un server, non file. }
function DbIsUrl(const Target: string): Boolean;
{ Legge un indirizzo; ciò che non è un indirizzo di server è il file di SQLite. Name serve solo
  ai messaggi. Un indirizzo sbagliato è un'eccezione che non riporta la parola d'ordine. }
function DbParseTarget(const Name, Target: string): TDbTarget;
{ Una variabile d'ambiente, '' se manca. Non GetEnvironmentVariable: in Blaise 0.17.0-SNAPSHOT non
  rilascia il testo che restituisce. }
function DbEnvironment(const Name: string): string;

implementation

function c_getenv(Name: Pointer): Pointer; external name 'getenv';
function c_strlen(Text: Pointer): Int64; external name 'strlen';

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
  { l'ultima @ separa le credenziali: una parola d'ordine può contenerne, se scritta come %40 no }
  Position := LastPosOf(64, Rest);
  if Position < 0 then
    raise Exception.Create('indirizzo della base ' + Name + ': manca utente@host');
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
    raise Exception.Create('indirizzo della base ' + Name + ': manca il nome della base dopo host/');
  HostPort := Copy(Rest, 0, Position);
  Rest := TextFrom(Rest, Position + 1);
  { opzioni dopo il nome della base: ?socket=…&tls=…&ca=… }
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
        raise Exception.Create('indirizzo della base ' + Name + ': opzione non riconosciuta "' + Option
          + '" (ammesse socket=/percorso, tls=require, tls=verify, ca=/file)');
    end;
    if (Pos(#10, Result.Socket + Result.CaFile) >= 0) or (Pos(#13, Result.Socket + Result.CaFile) >= 0) then
      raise Exception.Create('indirizzo della base ' + Name + ': percorso non valido');
    if (Result.Tls = dtVerify) and (Result.CaFile = '') then
      raise Exception.Create('indirizzo della base ' + Name + ': tls=verify vuole anche ca=/file con il certificato dell''autorità');
    if (Result.CaFile <> '') and (Result.Tls <> dtVerify) then
      raise Exception.Create('indirizzo della base ' + Name + ': ca= serve solo con tls=verify');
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
      raise Exception.Create('indirizzo della base ' + Name + ': porta non valida');
    Result.Port := Number;
  end
  else
    Result.Host := HostPort;
  if (Result.User = '') or (Result.Host = '') or (Result.Database = '') then
    raise Exception.Create('indirizzo della base ' + Name + ': atteso tipo://utente:parola@host:porta/base');
end;
end.
