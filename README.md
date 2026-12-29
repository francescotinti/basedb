# basedb

Database access for programs written in [Blaise](https://github.com/graemeg/blaise):
SQLite, PostgreSQL, MySQL and MariaDB behind the same classes. It is not an official Blaise library.

It grew out of the drivers of [Pascal Server Pages](https://github.com/francescotinti/pascal-server-pages), moved out of the page engine.
MIT licence. Linux x86-64 only.

## What is in it

| Unit | Contents |
|---|---|
| `basedb.connection` | `TDbConnection`, `TDbStatement`, `TDbPool`, `EDbError`, `EDbUsage` |
| `basedb.target` | `TDbTarget` and `DbParseTarget`: the address of a database |
| `basedb.values` | reals and moments as text (`DbFloatText`, `DbParseFloat`, `DbParseIsoMoment`, `DbParseIsoDateTime`) |
| `basedb.driver` | the interface every engine implements |
| `basedb.sqlite`, `basedb.postgres`, `basedb.mysql` | the three engines |
| `basedb.lock` | a lock on top of the system mutex |

## Usage

```pascal
uses
  basedb.target, basedb.connection;

var
  Target: TDbTarget;
  Connection: TDbConnection;
  Statement: TDbStatement;
begin
  Target := DbParseTarget('shop', 'postgres://ada:password@127.0.0.1:5432/shop');
  DbLoadDriver(Target.Kind);   { at startup, with a single thread }
  Connection := TDbConnection.Create('shop', Target, DbDefaultStatementTimeoutMs, DbDefaultBusyTimeoutMs);
  Statement := Connection.Prepare('select id, name from products where price < :ceiling');
  Statement.BindFloat('ceiling', 20.0);
  while Statement.Next() do
    WriteLn(Statement.IntegerOf('id'), ' ', Statement.TextOf('name'));
  Connection.Close();
end.
```

Dates are the records of Blaise's `DateUtils`: `BindDate`, `BindTime` and `BindDateTime` send a `TDate`, a
`TTime` and a `TDateTime` (PostgreSQL receives them with their type, so the SQL needs no cast), and
`AsDate`, `AsTime`, `AsDateTime` (`DateOf`, `TimeOf`, `DateTimeOf` by column name) read them back as
integers, whatever the year. `BindInstant` and `AsInstant` (`InstantOf`) do the same with a `TInstant`, a point
in time: it travels as universal time, and on PostgreSQL it is a `timestamp with time zone`. `AsMoment` still
gives the same value as a real number of days.

- **Addresses**: a file for SQLite; `postgres://user:password@host:port/database`; `mysql://…` or
  `mariadb://…`. Options: `?socket=/path`, `?tls=require`, `?tls=verify&ca=/file`. If the address
  carries no password, `PasswordGiven` is false and the caller supplies it.
- **Values**: only as `:name` parameters (`BindText`, `BindInteger`, `BindFloat`, `BindBoolean`,
  `BindNull`), never inside the SQL text.
- **Rows**: `while Statement.Next() do`; columns by position (from 0) or by name.
- **Transactions**: `BeginTransaction`, `Commit`, `Rollback`; `Close` rolls back one left open.
  `BeginReadOnly` opens one that only reads: until its end the engine refuses every write (a
  `READ ONLY` transaction on PostgreSQL, MySQL and MariaDB; `PRAGMA query_only` on SQLite).
- **Errors**: `EDbError` comes from the database and carries `SqlState` (PostgreSQL) and `NativeCode`
  (MySQL, MariaDB); `EDbUsage` comes from misuse of the classes; `EDbAddress` is an address that cannot
  be read (`Problem`, `Detail`); `EDbLibrary` is a client library that is missing or too old.
- **Statements kept prepared**: `TDbConnection.StatementCache` (0 by default: none) says how many closed
  statements a connection keeps, by their text, to hand them out again instead of preparing them anew;
  SQLite, MySQL and MariaDB, PostgreSQL (there a statement is prepared on the server from its second use).
- **Pooled connections**: `TDbPool.Take` and `Give`, by name; SQLite connections are not kept,
  unless `KeepSqlite` is set (an idle connection keeps the file open; a base in memory is never kept;
  `MaxIdleSqlite` is their own limit).
- **Statement timeout**: enforced by the server; on SQLite by the library.
- **SQLite memory statistics**: switched off when the program starts (`SQLITE_CONFIG_MEMSTATUS`). With
  them on, every allocation SQLite makes takes one mutex, and that is where threads queue. So
  `sqlite3_memory_used` answers 0 and a soft heap limit has no effect. If the program has already started
  SQLite before the first connection, the setting is left as it was.

## Requirements

- To build: Blaise, PasBuild and SQLite's development package (`sqlite-devel`, `libsqlite3-dev`).
- For PostgreSQL and MySQL, only when they are used: `libpq.so.5` and `libmariadb.so.3`, loaded with `dlopen`.

## Building and testing

    PASBUILD=/path/to/pasbuild BLAISE=/path/to/blaise ./build.sh          # test
    PASBUILD=… BLAISE=… ./build.sh install                                   # in ~/.pasbuild/repository

With nothing else set, the tests exercise SQLite. For real servers (the database is dirtied with the
`basedb_test` table):

    export BASEDB_TEST_PG=postgres://user:password@127.0.0.1:5432/test
    export BASEDB_TEST_MYSQL=mysql://user:password@127.0.0.1:3306/test       # MariaDB
    export BASEDB_TEST_MYSQL8=mysql://user:password@127.0.0.1:3307/test      # MySQL

## Known limitations

- Blobs: they are read as text; there is no `BindBlob`.
- Between `Lock` and `Unlock` of a `TDbLock` nothing must be done that suspends the fiber.
