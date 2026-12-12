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
  Target := DbParseTarget('shop', '/var/lib/data/shop.sqlite');
  AssertTrue(Target.Kind = dkSqlite);
  AssertEquals('/var/lib/data/shop.sqlite', Target.Database);
  AssertTrue(not DbIsUrl('/var/lib/data/shop.sqlite'));
  AssertTrue(DbIsUrl('MariaDB://ada@host/base'));
  Target := DbParseTarget('shop', 'postgres://ada:se%40cr:et@db.example.org:5433/shop%20one');
  AssertTrue(Target.Kind = dkPostgres);
  AssertEquals('ada', Target.User);
  AssertEquals('se@cr:et', Target.Password);
  AssertTrue(Target.PasswordGiven);
  AssertEquals('db.example.org', Target.Host);
  AssertEquals(5433, Target.Port);
  AssertEquals('shop one', Target.Database);
  AssertTrue(Target.Tls = dtDefault);
  { the last @ separates the credentials }
  Target := DbParseTarget('shop', 'PostgreSQL://ada:p@ss@host/base?socket=/run/postgresql');
  AssertEquals('p@ss', Target.Password);
  AssertEquals('host', Target.Host);
  AssertEquals(0, Target.Port);
  AssertEquals('/run/postgresql', Target.Socket);
  Target := DbParseTarget('shop', 'postgres://ada:x@host/base?tls=verify&ca=/etc/ssl/ca.pem');
  AssertTrue(Target.Tls = dtVerify);
  AssertEquals('/etc/ssl/ca.pem', Target.CaFile);
  Target := DbParseTarget('shop', 'postgres://ada:x@host/base?tls=require');
  AssertTrue(Target.Tls = dtRequire);
  Target := DbParseTarget('shop', 'mariadb://ada:x@host/base');
  AssertTrue(Target.Kind = dkMysql);
  { no password in the address: the caller supplies it; an empty password written out is a password }
  Target := DbParseTarget('shop', 'postgres://ada@host/base');
  AssertEquals('', Target.Password);
  AssertTrue(not Target.PasswordGiven);
  Target := DbParseTarget('shop', 'postgres://ada:@host/base');
  AssertEquals('', Target.Password);
  AssertTrue(Target.PasswordGiven);
  AssertEquals('', DbEnvironment('BASEDB_VARIABLE_THAT_DOES_NOT_EXIST'));
  AssertTrue(DbEnvironment('PATH') <> '');
end;

procedure TTargetTests.WrongAddresses;
const
  Wrong: array[0..8] of string = ('postgres://host/base', 'postgres://user@host', 'postgres://user@host/',
    'postgres://user@host:port/base', 'postgres://user@host:70000/base', 'postgres://user@host/base?what=1',
    'postgres://user@host/base?tls=verify', 'postgres://user@host/base?tls=require&ca=/file', 'postgres://@host/base');
  Reason: array[0..8] of string = ('missing user@host', 'missing database name', 'missing database name',
    'invalid port', 'invalid port', 'unknown option "what=1"', 'tls=verify also needs ca=/file',
    'ca= is only used with tls=verify', 'expected kind://user:password@host:port/database');
var
  Message: string;
  Index: Int;
begin
  for Index := 0 to 8 do
  begin
    Message := '';
    try
      DbParseTarget('shop', Wrong[Index]);
    except
      on E: Exception do
        Message := E.Message;
    end;
    AssertTrue(Wrong[Index] + ': ' + Message, Pos(Reason[Index], Message) >= 0);
    AssertTrue(Message, StartsStr('database address shop: ', Message));
  end;
  { the password does not end up in the message }
  Message := '';
  try
    DbParseTarget('shop', 'postgres://ada:very-secret-password@host:port/base');
  except
    on E: Exception do
      Message := E.Message;
  end;
  AssertTrue(Message, Pos('invalid port', Message) >= 0);
  AssertTrue(Message, Pos('very-secret-password', Message) < 0);
  { the kind of problem and the offending option travel with the exception }
  try
    DbParseTarget('shop', 'postgres://user@host/base?what=1');
    Fail('an unknown option must be refused');
  except
    on E: EDbAddress do
    begin
      AssertTrue(E.Problem = apUnknownOption);
      AssertEquals('what=1', E.Detail);
    end;
  end;
end;

procedure TTargetTests.ParamNames;
var
  Found: TList<String>;
begin
  Found := DbParamNames('select a from t where b = :One and c in (:two_2, :one) and d = "x:y" :: 3');
  AssertEquals(4, Found.Count);
  AssertEquals('one', Found[0]);
  AssertEquals('two_2', Found[1]);
  AssertEquals('one', Found[2]);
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
    PgNumbered('select * from t where a = :First and b = :second or c = :first', Names));
  AssertEquals(2, Names.Count);
  AssertEquals('first', Names[0]);
  AssertEquals('second', Names[1]);
  Names := TList<String>.Create();
  AssertEquals('select id::text, $1 from t', PgNumbered('select id::text, :x from t', Names));
  AssertEquals(1, Names.Count);
  Names := TList<String>.Create();
  AssertEquals('select 1', PgNumbered('select 1', Names));
  AssertEquals(0, Names.Count);
  AssertEquals('$1', PgNumbered(':only', Names));
  AssertEquals('23505', PgSqlState('ERROR: duplicate key value violates unique constraint "t_name_key" (SQL state 23505)'));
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
    MysqlMarked('select * from t where a = :First and b = :second or c = :first', Names, Order));
  AssertEquals(2, Names.Count);
  AssertEquals('first', Names[0]);
  AssertEquals('second', Names[1]);
  AssertEquals(3, Order.Count);
  AssertEquals(0, Order[0]);
  AssertEquals(1, Order[1]);
  AssertEquals(0, Order[2]);
  Names := TList<String>.Create();
  Order := TList<Int>.Create();
  AssertEquals('select 1', MysqlMarked('select 1', Names, Order));
  AssertEquals(0, Order.Count);
  AssertEquals(1062, MysqlErrorCode('Duplicate entry ''a'' for key ''name'' (MySQL error 1062)'));
  AssertEquals(0, MysqlErrorCode('database is locked'));
end;

initialization
  RegisterTest(TTargetTests);

end.
