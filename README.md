# basedb

Accesso alle basi di dati per programmi scritti in [Blaise](https://github.com/graemeg/blaise):
SQLite, PostgreSQL, MySQL e MariaDB dietro le stesse classi. Non è una libreria ufficiale di Blaise.

Nasce dai driver di [Pascal Server Pages](https://github.com/) portati fuori dal motore delle pagine.
Licenza MIT. Solo Linux x86-64.

## Che cosa c'è

| Unità | Contenuto |
|---|---|
| `basedb.connection` | `TDbConnection`, `TDbStatement`, `TDbPool`, `EDbError`, `EDbUsage` |
| `basedb.target` | `TDbTarget` e `DbParseTarget`: l'indirizzo di una base |
| `basedb.values` | reali e momenti come testo (`DbFloatText`, `DbParseFloat`, `DbParseIsoMoment`) |
| `basedb.driver` | l'interfaccia che ogni motore realizza |
| `basedb.sqlite`, `basedb.postgres`, `basedb.mysql` | i tre motori |
| `basedb.lock` | un blocco sopra il mutex del sistema |

## Uso

```pascal
uses
  basedb.target, basedb.connection;

var
  Target: TDbTarget;
  Connection: TDbConnection;
  Statement: TDbStatement;
begin
  Target := DbParseTarget('negozio', 'postgres://ada:parola@127.0.0.1:5432/negozio');
  DbLoadDriver(Target.Kind);   { all'avvio, con un thread solo }
  Connection := TDbConnection.Create('negozio', Target, DbDefaultStatementTimeoutMs, DbDefaultBusyTimeoutMs);
  Statement := Connection.Prepare('select id, nome from prodotti where prezzo < :tetto');
  Statement.BindFloat('tetto', 20.0);
  while Statement.Next() do
    WriteLn(Statement.IntegerOf('id'), ' ', Statement.TextOf('nome'));
  Connection.Close();
end.
```

- **Indirizzi**: un file per SQLite; `postgres://utente:parola@host:porta/base`; `mysql://…` o
  `mariadb://…`. Opzioni: `?socket=/percorso`, `?tls=require`, `?tls=verify&ca=/file`. Se l'indirizzo
  non porta la parola d'ordine, `PasswordGiven` è falso e la mette chi chiama.
- **Valori**: solo come parametri `:nome` (`BindText`, `BindInteger`, `BindFloat`, `BindBoolean`,
  `BindNull`), mai dentro il testo dell'SQL.
- **Righe**: `while Statement.Next() do`; colonne per posizione (da 0) o per nome.
- **Transazioni**: `BeginTransaction`, `Commit`, `Rollback`; `Close` annulla quella rimasta aperta.
- **Errori**: `EDbError` viene dalla base, `EDbUsage` dall'uso sbagliato delle classi. Su PostgreSQL
  `PgSqlState(E.Message)` dà lo stato SQL, su MySQL `MysqlErrorCode(E.Message)` il numero.
- **Connessioni tenute da parte**: `TDbPool.Take` e `Give`, per nome; quelle di SQLite non si tengono.
- **Tempo massimo di un'istruzione**: lo fa rispettare il server; su SQLite la libreria.

## Che cosa serve

- Per compilare: Blaise, PasBuild e il pacchetto di sviluppo di SQLite (`sqlite-devel`, `libsqlite3-dev`).
- Per PostgreSQL e MySQL, solo quando si usano: `libpq.so.5` e `libmariadb.so.3`, caricate con `dlopen`.

## Compilare e provare

    PASBUILD=/percorso/pasbuild BLAISE=/percorso/blaise ./build.sh          # test
    PASBUILD=… BLAISE=… ./build.sh install                                   # in ~/.pasbuild/repository

Senza altro i test provano SQLite. Per i server veri (la base viene sporcata con la tabella
`basedb_prova`):

    export BASEDB_TEST_PG=postgres://utente:parola@127.0.0.1:5432/prova
    export BASEDB_TEST_MYSQL=mysql://utente:parola@127.0.0.1:3306/prova      # MariaDB
    export BASEDB_TEST_MYSQL8=mysql://utente:parola@127.0.0.1:3307/prova     # MySQL

## Limiti noti

- I messaggi d'errore della libreria sono in italiano.
- Blob: si leggono come testo, non c'è un `BindBlob`.
- Fra `Lock` e `Unlock` di `TDbLock` non si fa nulla che sospenda la fibra.
