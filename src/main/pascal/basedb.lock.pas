{ A lock for data shared between several threads, on top of the system mutex.

  The library's TFiberMutex is not used: its wait trusts a single wake-up, and a wake-up
  arriving late from another wait (Blaise 0.17.0-SNAPSHOT produces them: see the README)
  makes two fibers believe they hold the lock at the same time. Here the waiter blocks its
  thread, for the short time of an operation on a dictionary.

  Rule: between Lock and Unlock nothing is done that suspends the fiber (network, FiberSleep).
  A suspended fiber resumes on another thread, and the mutex must be released by the thread
  that took it. }
unit basedb.lock;

interface

type
  TDbLock = class
  private
    { the space of a pthread_mutex_t: 40 bytes on Linux x86_64, here 64 }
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