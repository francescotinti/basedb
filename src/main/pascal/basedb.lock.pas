{ Un blocco per i dati condivisi fra più thread, sopra il mutex del sistema.

  Non si usa TFiberMutex della libreria: la sua attesa si fida di un solo risveglio, e un
  risveglio arrivato in ritardo da un'altra attesa (Blaise 0.17.0-SNAPSHOT ne produce: vedi il README)
  fa credere a due fibre di avere il blocco insieme. Qui chi aspetta ferma il suo thread, per il
  tempo breve di un'operazione su un dizionario.

  Regola: fra Lock e Unlock non si fa nulla che sospenda la fibra (rete, FiberSleep). Una fibra
  sospesa riparte su un altro thread, e il mutex va rilasciato dal thread che l'ha preso. }
unit basedb.lock;

interface

type
  TDbLock = class
  private
    { lo spazio di un pthread_mutex_t: 40 byte su Linux x86_64, qui 64 }
    FMutex: array[0..7] of Int64;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Lock;
    procedure Unlock;
  end;

implementation

function pthread_mutex_init(Mutex, Attributes: Pointer): Int32; external name 'pthread_mutex_init';
function pthread_mutex_destroy(Mutex: Pointer): Int32; external name 'pthread_mutex_destroy';
function pthread_mutex_lock(Mutex: Pointer): Int32; external name 'pthread_mutex_lock';
function pthread_mutex_unlock(Mutex: Pointer): Int32; external name 'pthread_mutex_unlock';

constructor TDbLock.Create;
begin
  inherited Create();
  pthread_mutex_init(@FMutex[0], nil);
end;

destructor TDbLock.Destroy;
begin
  pthread_mutex_destroy(@FMutex[0]);
  inherited Destroy();
end;

procedure TDbLock.Lock;
begin
  pthread_mutex_lock(@FMutex[0]);
end;

procedure TDbLock.Unlock;
begin
  pthread_mutex_unlock(@FMutex[0]);
end;

end.