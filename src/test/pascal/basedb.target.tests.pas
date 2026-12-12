{ Database addresses, and the :name parameters the way each engine wants them. }
unit basedb.target.tests;

interface

uses
  blaise.testing, SysUtils, StrUtils, Generics.Collections, basedb.target, basedb.postgres, basedb.mysql,
  basedb.connection;

type
  TTargetTests = class(TTestCase)
  published
    procedure Addresses;
    procedure WrongAddresses;
    procedure ParamNames;
    procedure PostgresNumbering;
    procedure MysqlMarking;
  end;

implementation

procedure TTargetTests.Addresses;
var
  Target: TDbTarget;
begin
  Target := DbParseTarget('negozio', '/var/lib/dati/negozio.sqlite');
  AssertTrue(Target.Kind = dkSqlite);
  AssertEquals('/var/lib/dati/negozio.sqlite', Target.Database);
  AssertTrue(not DbIsUrl('/var/lib/dati/negozio.sqlite'));
  AssertTrue(DbIsUrl('MariaDB://ada@host/base'));
  Target := DbParseTarget('negozio', 'postgres://ada:se%40gr:eto@db.example.org:5433/negozio%20uno');
  AssertTrue(Target.Kind = dkPostgres);
  AssertEquals('ada', Target.User);
  AssertEquals('se@gr:eto', Target.Password);
  AssertTrue(Target.PasswordGiven);
  AssertEquals('db.example.org', Target.Host);
  AssertEquals(5433, Target.Port);
  AssertEquals('negozio uno', Target.Database);
  AssertTrue(Target.Tls = dtDefault);
  { the last @ separates the credentials }
  Target := DbParseTarget('negozio', 'PostgreSQL://ada:p@ss@host/base?socket=/run/postgresql');
  AssertEquals('p@ss', Target.Password);
  AssertEquals('host', Target.Host);
  AssertEquals(0, Target.Port);
  AssertEquals('/run/postgresql', Target.Socket);
  Target := DbParseTarget('negozio', 'postgres://ada:x@host/base?tls=verify&ca=/etc/ssl/ca.pem');
  AssertTrue(Target.Tls = dtVerify);
  AssertEquals('/etc/ssl/ca.pem', Target.CaFile);
  Target := DbParseTarget('negozio', 'postgres://ada:x@host/base?tls=require');
  AssertTrue(Target.Tls = dtRequire);
  Target := DbParseTarget('negozio', 'mariadb://ada:x@host/base');
  AssertTrue(Target.Kind = dkMysql);
  { no password in the address: the caller supplies it; an empty password written out is a password }
  Target := DbParseTarget('negozio', 'postgres://ada@host/base');
  AssertEquals('', Target.Password);
  AssertTrue(not Target.PasswordGiven);
  Target := DbParseTarget('negozio', 'postgres://ada:@host/base');
  AssertEquals('', Target.Password);
  AssertTrue(Target.PasswordGiven);
  AssertEquals('', DbEnvironment('BASEDB_VARIABILE_CHE_NON_ESISTE'));
  AssertTrue(DbEnvironment('PATH') <> '');
end;

procedure TTargetTests.WrongAddresses;
const
  Wrong: array[0..8] of string = ('postgres://host/base', 'postgres://utente@host', 'postgres://utente@host/',
    'postgres://utente@host:porta/base', 'postgres://utente@host:70000/base', 'postgres://utente@host/base?boh=1',
    'postgres://utente@host/base?tls=verify', 'postgres://utente@host/base?tls=require&ca=/file', 'postgres://@host/base');
  Reason: array[0..8] of string = ('missing user@host', 'missing database name', 'missing database name',
    'invalid port', 'invalid port', 'unknown option "boh=1"', 'tls=verify also needs ca=/file',
    'ca= is only used with tls=verify', 'expected kind://user:password@host:port/database');
var
  Message: string;
  Index: Int;
begin
  for Index := 0 to 8 do
  begin
    Message := '';
    try
      DbParseTarget('negozio', Wrong[Index]);
    except
      on E: Exception do
        Message := E.Message;
    end;
    AssertTrue(Wrong[Index] + ': ' + Message, Pos(Reason[Index], Message) >= 0);
    AssertTrue(Message, StartsStr('database address negozio: ', Message));
  end;
  { the password does not end up in the message }
  Message := '';
  try
    DbParseTarget('negozio', 'postgres://ada:parola-molto-segreta@host:porta/base');
  except
    on E: Exception do
      Message := E.Message;
  end;
  AssertTrue(Message, Pos('invalid port', Message) >= 0);
  AssertTrue(Message, Pos('parola-molto-segreta', Message) < 0);
  { the kind of problem and the offending option travel with the exception }
  try
    DbParseTarget('negozio', 'postgres://utente@host/base?boh=1');
    Fail('an unknown option must be refused');
  except
    on E: EDbAddress do
    begin
      AssertTrue(E.Problem = apUnknownOption);
      AssertEquals('boh=1', E.Detail);
    end;
  end;
end;

procedure TTargetTests.ParamNames;
var
  Found: TList<String>;
begin
  Found := DbParamNames('select a from t where b = :Uno and c in (:due_2, :uno) and d = "x:y" :: 3');
  AssertEquals(4, Found.Count);
  AssertEquals('uno', Found[0]);
  AssertEquals('due_2', Found[1]);
  AssertEquals('uno', Found[2]);
  AssertEquals('y', Found[3]);
  AssertEquals(0, DbParamNames('select 1').Count);
end;

{ The :name parameters become $1, $2…: the same name gets the same number, «::» stays a type cast. }
procedure TTargetTests.PostgresNumbering;
var
  Names: TList<String>;
begin
  Names := TList<String>.Create();
  AssertEquals('select * from t where a = $1 and b = $2 or c = $1',
    PgNumbered('select * from t where a = :Primo and b = :secondo or c = :primo', Names));
  AssertEquals(2, Names.Count);
  AssertEquals('primo', Names[0]);
  AssertEquals('secondo', Names[1]);
  Names := TList<String>.Create();
  AssertEquals('select id::text, $1 from t', PgNumbered('select id::text, :x from t', Names));
  AssertEquals(1, Names.Count);
  Names := TList<String>.Create();
  AssertEquals('select 1', PgNumbered('select 1', Names));
  AssertEquals(0, Names.Count);
  AssertEquals('$1', PgNumbered(':solo', Names));
  AssertEquals('23505', PgSqlState('ERROR: duplicate key value violates unique constraint "t_nome_key" (SQL state 23505)'));
  AssertEquals('', PgSqlState('database is locked'));
end;

{ The :name parameters become «?»: one per occurrence, with the position of the name it belongs to. }
procedure TTargetTests.MysqlMarking;
var
  Names: TList<String>;
  Order: TList<Int>;
begin
  Names := TList<String>.Create();
  Order := TList<Int>.Create();
  AssertEquals('select * from t where a = ? and b = ? or c = ?',
    MysqlMarked('select * from t where a = :Primo and b = :secondo or c = :primo', Names, Order));
  AssertEquals(2, Names.Count);
  AssertEquals('primo', Names[0]);
  AssertEquals('secondo', Names[1]);
  AssertEquals(3, Order.Count);
  AssertEquals(0, Order[0]);
  AssertEquals(1, Order[1]);
  AssertEquals(0, Order[2]);
  Names := TList<String>.Create();
  Order := TList<Int>.Create();
  AssertEquals('select 1', MysqlMarked('select 1', Names, Order));
  AssertEquals(0, Order.Count);
  AssertEquals(1062, MysqlErrorCode('Duplicate entry ''a'' for key ''nome'' (MySQL error 1062)'));
  AssertEquals(0, MysqlErrorCode('database is locked'));
end;

initialization
  RegisterTest(TTargetTests);

end.
