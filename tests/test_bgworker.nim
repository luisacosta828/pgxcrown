import std/strutils
const pgIncludeDirServer = staticExec("pg_config --includedir-server").strip()
const pgIncludeDir = staticExec("pg_config --includedir").strip()
{.passC: "-I" & (if pgIncludeDirServer.len >
    0: pgIncludeDirServer else: "/usr/include/postgresql/14/server") & " -I" & (
    if pgIncludeDir.len > 0: pgIncludeDir else: "/usr/include/postgresql").}
import std/unittest

{.emit: """
#include "postgres.h"
#include "postmaster/bgworker.h"
#include "storage/latch.h"
#include "utils/guc.h"
#include "utils/snapmgr.h"
#include <stdio.h>
#include <stdarg.h>
#include <string.h>

static struct Latch mockLatch;
struct Latch *MyLatch = &mockLatch;
int MyProcPid = 4242;
BackgroundWorker *MyBgworkerEntry = NULL;
volatile sig_atomic_t InterruptPending = 0;
void ProcessInterrupts(void) {}
#undef vsnprintf

#undef snprintf
#undef sprintf
#undef vsprintf
#undef strerror

int pg_sprintf(char *str, const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    int ret = vsprintf(str, fmt, args);
    va_end(args);
    return ret;
}

char *pg_strerror(int errnum) {
    return strerror(errnum);
}

int pg_snprintf(char *str, size_t count, const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    int ret = vsnprintf(str, count, fmt, args);
    va_end(args);
    return ret;
}

int pg_vsnprintf(char *str, size_t count, const char *fmt, va_list args) {
    return vsnprintf(str, count, fmt, args);
}


int mockLatchSet = 0;
int mockResetCount = 0;
int mockWaitCalls = 0;
int mockLastWaitFlags = 0;
int mockSawLatchSetInWait = 0;
void SetLatch(struct Latch *latch) { mockLatchSet = 1; }
void ResetLatch(struct Latch *latch) { mockLatchSet = 0; mockResetCount++; }
void pfree(void *ptr) { if (ptr) free(ptr); }
#if PG_VERSION_NUM >= 180000
void pqsignal(int signo, pqsigfunc func) { (void)signo; (void)func; }
#else
pqsigfunc pqsignal(int signo, pqsigfunc func) { return NULL; }
#endif
int WaitLatch(struct Latch *latch, int wakeEvents, long timeout, uint32 wait_event_info) {
    mockWaitCalls++;
    mockLastWaitFlags = wakeEvents;
    if (mockLatchSet) mockSawLatchSetInWait = 1;
    return mockLatchSet ? WL_LATCH_SET : WL_TIMEOUT;
}
void RegisterBackgroundWorker(BackgroundWorker *worker) {}
bool RegisterDynamicBackgroundWorker(BackgroundWorker *worker, BackgroundWorkerHandle **handle) {
    static int dummy = 1;
    if (handle) *handle = (BackgroundWorkerHandle*) &dummy;
    return true;
}
BgwHandleStatus GetBackgroundWorkerPid(BackgroundWorkerHandle *handle, pid_t *pidp) {
    if (pidp) *pidp = 4242;
    return BGWH_STARTED;
}
BgwHandleStatus WaitForBackgroundWorkerStartup(BackgroundWorkerHandle *handle, pid_t *pid) {
    if (pid) *pid = 4242;
    return BGWH_STARTED;
}
BgwHandleStatus WaitForBackgroundWorkerShutdown(BackgroundWorkerHandle *handle) {
    return BGWH_STOPPED;
}
const char *GetBackgroundWorkerTypeByPid(pid_t pid) {
    if (pid == 4242) return "TestWorker";
    return NULL;
}
void TerminateBackgroundWorker(BackgroundWorkerHandle *handle) {}
char mockConnDb[64] = {0};
char mockConnUser[64] = {0};
uint32 mockConnFlags = 0;
Oid mockConnDbOid = 0;
Oid mockConnUserOid = 0;
void BackgroundWorkerInitializeConnection(const char *dbname, const char *username, uint32 flags) {
    mockConnDb[0] = '\0';
    mockConnUser[0] = '\0';
    if (dbname) strncpy(mockConnDb, dbname, sizeof(mockConnDb) - 1);
    if (username) strncpy(mockConnUser, username, sizeof(mockConnUser) - 1);
    mockConnFlags = flags;
}
void BackgroundWorkerInitializeConnectionByOid(Oid dboid, Oid useroid, uint32 flags) {
    mockConnDbOid = dboid;
    mockConnUserOid = useroid;
    mockConnFlags = flags;
}
void BackgroundWorkerBlockSignals(void) {}
void BackgroundWorkerUnblockSignals(void) {}
int mockTxStartCount = 0;
int mockTxCommitCount = 0;
void StartTransactionCommand(void) { mockTxStartCount++; }
void CommitTransactionCommand(void) { mockTxCommitCount++; }
void AbortCurrentTransaction(void) {}
void SetCurrentStatementStartTimestamp(void) {}
void ProcessConfigFile(GucContext context) {}
void PushActiveSnapshot(Snapshot snapshot) {}
Snapshot GetTransactionSnapshot(void) { return NULL; }

void PopActiveSnapshot(void) {}
bool ActiveSnapshotSet(void) { return false; }
void proc_exit(int code) {}

void pgstat_report_activity(int state, const char *cmd_str) {}
MemoryContext CurrentMemoryContext = NULL;
MemoryContext TopMemoryContext = NULL;
ResourceOwner CurrentResourceOwner = NULL;

typedef struct MockWaitSlot {
    uint32 events;
    pgsocket fd;
    Latch *latch;
    void *user_data;
} MockWaitSlot;

typedef struct MockWaitEventSet {
    int cap;
    int count;
    MockWaitSlot slots[16];
} MockWaitEventSet;

int mockWesCreateCount = 0;
int mockWesFreeCount = 0;

#if PG_VERSION_NUM >= 170000
WaitEventSet *CreateWaitEventSet(ResourceOwner resowner, int nevents) {
    (void)resowner;
#else
WaitEventSet *CreateWaitEventSet(MemoryContext context, int nevents) {
    (void)context;
#endif
    mockWesCreateCount++;
    MockWaitEventSet *s = (MockWaitEventSet *)calloc(1, sizeof(MockWaitEventSet));
    s->cap = nevents;
    return (WaitEventSet *)s;
}

void FreeWaitEventSet(WaitEventSet *set) {
    if (set != NULL) {
        mockWesFreeCount++;
        free(set);
    }
}

int AddWaitEventToSet(WaitEventSet *set, uint32 events, pgsocket fd, Latch *latch, void *user_data) {
    MockWaitEventSet *s = (MockWaitEventSet *)set;
    int idx = s->count++;
    s->slots[idx].events = events;
    s->slots[idx].fd = fd;
    s->slots[idx].latch = latch;
    s->slots[idx].user_data = user_data;
    return idx;
}

void ModifyWaitEvent(WaitEventSet *set, int pos, uint32 events, Latch *latch) {
    MockWaitEventSet *s = (MockWaitEventSet *)set;
    if (pos >= 0 && pos < s->count) {
        s->slots[pos].events = events;
        if (latch != NULL) s->slots[pos].latch = latch;
    }
}

int WaitEventSetWait(WaitEventSet *set, long timeout, WaitEvent *occurred_events, int nevents, uint32 wait_event_info) {
    (void)timeout;
    (void)wait_event_info;
    MockWaitEventSet *s = (MockWaitEventSet *)set;
    int out = 0;
    for (int i = 0; i < s->count && out < nevents; i++) {
        occurred_events[out].pos = i;
        occurred_events[out].events = s->slots[i].events;
        occurred_events[out].fd = s->slots[i].fd;
        occurred_events[out].user_data = s->slots[i].user_data;
        out++;
    }
    return out;
}
void BeginInternalSubTransaction(const char *name) {}
void ReleaseCurrentSubTransaction(void) {}
void RollbackAndReleaseCurrentSubTransaction(void) {}
bool IsSubTransaction(void) { return false; }


int SPI_connect(void) { return 0; }
int SPI_finish(void) { return 0; }
const char* SPI_result_code_string(int code) { return "SPI_MOCK_ERROR" ;}
char mockLastSpiSql[512] = {0};
int SPI_exec(const char *cmd, long count) {
    if (cmd) strncpy(mockLastSpiSql, cmd, sizeof(mockLastSpiSql) - 1);
    return 0;
}
uint64 SPI_processed = 0;
void *SPI_tuptable = NULL;

sigjmp_buf *PG_exception_stack = NULL;
ErrorContextCallback *error_context_stack = NULL;

bool errstart(int elevel, const char *domain) { return false; }
void errfinish(const char *filename, int lineno, const char *funcname) {}
int errcode(int sqlerrcode) { return 0; }
int errmsg(const char *fmt, ...) { return 0; }
int errdetail(const char *fmt, ...) { return 0; }
int errhint(const char *fmt, ...) { return 0; }
ErrorData *CopyErrorData(void) { return NULL; }
void FlushErrorState(void) {}
void pg_re_throw(void) { abort(); }
void FreeErrorData(ErrorData *edata) {}
char *pstrdup(const char *in) { return in ? strdup(in) : NULL; }
""".}

import ../src/pgxcrown/runtime/bgworker
import ../src/pgxcrown/tool/pgxtool
import ../src/pgxcrown/datatypes/strings

suite "Pgxcrown - PostgreSQL Background Worker (BGWorker) Suite":
  setup:
    pgxWorkerExitOverride = proc(code: cint) {.nimcall.} = discard
  teardown:
    pgxWorkerExitOverride = nil

  test "bgWorker DSL initialization and automatic flag inference":
    # Scenario A: DB worker (database provided)
    let dbWorker = bgWorker("MetricsCollector"):
      entrypoint "metrics_worker_main"
      database "postgres"
      restart 15

    check $dbWorker.name == "MetricsCollector"
    check $dbWorker.functionName == "metrics_worker_main"
    check $dbWorker.dbName == "postgres"
    check $dbWorker.workerType == "MetricsCollector"
    check (dbWorker.flags and BGWORKER_SHMEM_ACCESS) != 0
    check (dbWorker.flags and BGWORKER_BACKEND_DATABASE_CONNECTION) != 0
    check dbWorker.restartIntervalSec == 15
    check dbWorker.startTime == bwRecoveryFinished

    # Scenario B: Shared-memory-only worker (no DB connection required)
    let shmemWorker = bgWorker("IPCNotifier"):
      entrypoint "ipc_worker_main"

    check (shmemWorker.flags and BGWORKER_SHMEM_ACCESS) != 0
    check (shmemWorker.flags and BGWORKER_BACKEND_DATABASE_CONNECTION) == 0
    check shmemWorker.restartIntervalSec == BGW_NEVER_RESTART

  test "Custom directives: workerType, restart, mainArg, extra":
    let customWorker = bgWorker("CustomSyncWorker"):
      entrypoint "custom_sync"
      workerType "SyncDaemon"
      restart 30
      mainArg 42
      extra "cluster_id=42"

    check $customWorker.workerType == "SyncDaemon"
    check customWorker.restartIntervalSec == 30
    check $customWorker.extra == "cluster_id=42"
    check customWorker.mainArg.int == 42

  test "Conversion to raw PostgreSQL BackgroundWorker C struct":
    let cfg = bgWorker("TaskRunner"):
      entrypoint "task_worker_entry"
      library "task_ext"
      database "production"
      restart 10

    var raw = cfg.toRawWorker()
    check raw.bgw_flags == (BGWORKER_SHMEM_ACCESS or BGWORKER_BACKEND_DATABASE_CONNECTION)
    check raw.bgw_restart_time == 10
    check raw.bgw_start_time == bwRecoveryFinished

    # Check string representation inside the fixed-size C char arrays
    var nameStr = ""
    for ch in raw.bgw_name:
      if ch == '\0': break
      nameStr.add ch
    check nameStr == "TaskRunner"

    var typeStr = ""
    for ch in raw.bgw_type:
      if ch == '\0': break
      typeStr.add ch
    check typeStr == "TaskRunner"

  test "Handle status enums":
    check bgwStarted.int == 0
    check bgwNotYetStarted.int == 1
    check bgwStopped.int == 2
    check bgwPostmasterDied.int == 3

    var nilHandle = WorkerHandle(raw: nil)
    let (stat, pid) = nilHandle.waitForStartup()
    check stat == bgwStopped
    check pid == -1
    check nilHandle.waitForShutdown() == bgwStopped

  test "Worker activity reporting & idle helpers":
    var executed = false
    workerActivity("Archiving test batch"):
      executed = true
    check executed

  test "Subtransaction and worker savepoint isolation semantics":
    # Successful subtransaction
    var step1Done = false
    subTransaction:
      step1Done = true
    check step1Done

    # Savepoint error isolation: outer execution continues despite failure
    var itemsProcessed = 0
    var errorLogged = ""
    for i in 1 .. 3:
      workerSavepoint:
        if i == 2:
          raise newException(ValueError, "Simulated batch failure on item 2")
        itemsProcessed.inc
      do:
        errorLogged = err.msg

    check itemsProcessed == 2
    check "Simulated batch failure on item 2" in errorLogged

  test "pgxtool generateWorkerSource scaffolding verification":
    let (srcCode, testSql) = generateWorkerSource("telemetry")
    check "proc telemetry_worker*() {.pgxWorker.}" in srcCode
    check "workerInit(\"postgres\")" in srcCode
    check "runWorkerLoop(intervalMs = 5000):" in srcCode
    check "workerActivity(\"Processing worker cycle\"):" in srcCode
    check "workerTransaction:" in srcCode
    check "let cfg = bgWorker(\"telemetry\"):" in srcCode
    check "registerDynamicWorker(cfg)" in srcCode
    check "trackWorkerStarted(\"telemetry\", pid)" in srcCode
    check "proc stop_telemetry_worker*(): bool" in srcCode
    check "proc telemetry_worker_status*(): string" in srcCode
    check "SELECT start_telemetry_worker() > 0 AS worker_started;" in testSql
    check "SELECT telemetry_worker_status();" in testSql
    check "SELECT stop_telemetry_worker();" in testSql

  test "Worker introspection & graceful shutdown verification":
    var mockTxStartCount {.importc.}: cint
    var mockTxCommitCount {.importc.}: cint

    # Default without entry should be empty string
    check getWorkerName() == ""
    check getWorkerType() == ""
    check not hasWorkerDbConnection()

    # Simulated worker entry (shared-memory-only first)
    var mockWorker: BackgroundWorker
    for i, ch in "archiver_daemon":
      mockWorker.bgw_name[i] = ch
    for i, ch in "Archiver":
      mockWorker.bgw_type[i] = ch
    mockWorker.bgw_flags = BGWORKER_SHMEM_ACCESS

    MyBgworkerEntry = addr mockWorker
    check getWorkerName() == "archiver_daemon"
    check getWorkerType() == "Archiver"
    check not hasWorkerDbConnection()

    # Shutdown without DB connection should NOT start a transaction
    mockTxStartCount = 0
    mockTxCommitCount = 0
    workerGotSigterm = 1
    var shmemShutdownRan = false
    runWorkerLoop(100, (discard), (shmemShutdownRan = true))
    check shmemShutdownRan
    check mockTxStartCount == 0
    check mockTxCommitCount == 0

    # Shutdown WITH DB connection should wrap trackWorkerStopped inside workerTransaction
    mockWorker.bgw_flags = BGWORKER_SHMEM_ACCESS or BGWORKER_BACKEND_DATABASE_CONNECTION
    check hasWorkerDbConnection()
    workerGotSigterm = 1
    var dbShutdownRan = false
    runWorkerLoop(100, (discard), (dbShutdownRan = true))
    check dbShutdownRan
    check mockTxStartCount == 1
    check mockTxCommitCount == 1

    workerGotSigterm = 0
    MyBgworkerEntry = nil

  test "PID liveness & recycling defense (getWorkerTypeByPid / isWorkerPidAlive)":
    check getWorkerTypeByPid(4242) == "TestWorker"
    check getWorkerTypeByPid(9999) == ""
    check getWorkerTypeByPid(0) == ""
    check getWorkerTypeByPid(-1) == ""

    check isWorkerPidAlive(4242)
    check isWorkerPidAlive(4242, "TestWorker")
    check not isWorkerPidAlive(4242, "OtherWorkerType")
    check not isWorkerPidAlive(9999)
    check not isWorkerPidAlive(0)

  test "Automatic propagation of dbName, userName, and bypassAllowConn to workerInit":
    var mockConnDb {.importc.}: array[64, char]
    var mockConnUser {.importc.}: array[64, char]
    var mockConnFlags {.importc.}: uint32
    var mockConnDbOid {.importc.}: uint32
    var mockConnUserOid {.importc.}: uint32

    let cfg = bgWorker("AnalyticsDaemon"):
      database "analytics_db"
      user "analytics_role"
      bypassAllowConn
      extra "shard=7"

    var raw = cfg.toRawWorker()
    MyBgworkerEntry = addr raw

    # User extra payload remains intact and null-terminated
    check getWorkerExtra() == "shard=7"
    check getWorkerDbName() == "analytics_db"
    check getWorkerUserName() == "analytics_role"
    check getWorkerBypassAllowConn() == true

    # Zero-arg workerInit() automatically uses propagated connection config
    workerInit()
    check $cast[cstring](addr mockConnDb[0]) == "analytics_db"
    check $cast[cstring](addr mockConnUser[0]) == "analytics_role"
    check mockConnFlags == BGWORKER_BYPASS_ALLOWCONN

    # Explicit workerInitByOid inherits bypassAllowConn if not overridden
    mockConnFlags = 0
    workerInitByOid(16384.Oid, 10.Oid)
    check mockConnDbOid == 16384'u32
    check mockConnUserOid == 10'u32
    check mockConnFlags == BGWORKER_BYPASS_ALLOWCONN

    MyBgworkerEntry = nil

  test "Worker heartbeat tracking (trackWorkerHeartbeat)":
    var mockLastSpiSql {.importc.}: array[512, char]

    # Explicit worker name
    mockLastSpiSql[0] = '\0'
    trackWorkerHeartbeat("metrics_daemon")
    let sqlExplicit = $cast[cstring](addr mockLastSpiSql[0])
    check "UPDATE pgxcrown_workers SET last_seen = clock_timestamp(), status = 'running'" in sqlExplicit
    check "WHERE name = 'metrics_daemon'" in sqlExplicit

    # Implicit worker name from MyBgworkerEntry
    var mockWorker: BackgroundWorker
    for i, ch in "auto_heartbeat_worker":
      mockWorker.bgw_name[i] = ch
    MyBgworkerEntry = addr mockWorker
    mockLastSpiSql[0] = '\0'
    trackWorkerHeartbeat()
    let sqlImplicit = $cast[cstring](addr mockLastSpiSql[0])
    check "WHERE name = 'auto_heartbeat_worker'" in sqlImplicit
    MyBgworkerEntry = nil

  test "bgWorker DSL accepts PgText values from rewritten string UDF parameters":
    let dbTxt = toPgText("analytics_pg")
    let userTxt = toPgText("worker_role")
    let extraTxt = toPgText("shard=pgtext")
    let cfg = bgWorker("PgTextWorker"):
      database dbTxt
      user userTxt
      extra extraTxt
    check $cfg.dbName == "analytics_pg"
    check $cfg.userName == "worker_role"
    check $cfg.extra == "shard=pgtext"
    check (cfg.flags and BGWORKER_BACKEND_DATABASE_CONNECTION) != 0

  test "ensureWorkersCatalog skips DDL when catalog relation exists":
    var mockLastSpiSql {.importc.}: array[512, char]
    var mockSpiProcessed {.importc: "SPI_processed".}: uint64

    mockSpiProcessed = 1'u64
    mockLastSpiSql[0] = '\0'
    ensureWorkersCatalog()
    let fastPathSql = $cast[cstring](addr mockLastSpiSql[0])
    check "to_regclass('pgxcrown_workers')" in fastPathSql
    check "CREATE TABLE" notin fastPathSql

    mockSpiProcessed = 0'u64
    mockLastSpiSql[0] = '\0'
    ensureWorkersCatalog()
    let ddlSql = $cast[cstring](addr mockLastSpiSql[0])
    check "CREATE TABLE IF NOT EXISTS pgxcrown_workers" in ddlSql

  test "Feature 3.4: strict overflow and NUL validation in toRawWorker":
    let tooLongName = repeat('a', BGW_MAXLEN)
    var badNameCfg = bgWorker("ok")
    badNameCfg.name = tooLongName
    expect(ValueError):
      discard badNameCfg.toRawWorker()

    var badFnCfg = bgWorker("ok")
    badFnCfg.functionName = repeat('f', BGW_MAXLEN)
    expect(ValueError):
      discard badFnCfg.toRawWorker()

    var badExtraCfg = bgWorker("ok")
    badExtraCfg.extra = repeat('x', BGW_EXTRALEN)
    expect(ValueError):
      discard badExtraCfg.toRawWorker()

    var nulExtraCfg = bgWorker("ok")
    nulExtraCfg.extra = "abc\0def"
    expect(ValueError):
      discard nulExtraCfg.toRawWorker()

    # Extra fits alone (115 < 128), but combined with DB metadata (\x01PGX:analytics_db\x1F\x1F0) exceeds 127
    let combinedOverflow = bgWorker("ok"):
      database "analytics_db"
      extra repeat('e', 115)
    expect(ValueError):
      discard combinedOverflow.toRawWorker()

    # Exact fit when combined fits under BGW_EXTRALEN
    let exactFit = bgWorker("ok"):
      database "db"
      extra repeat('e', 100)
    let rawOk = exactFit.toRawWorker()
    MyBgworkerEntry = addr rawOk
    check getWorkerExtra().len == 100
    check getWorkerDbName() == "db"
    MyBgworkerEntry = nil

  test "runWorkerLoop eliminates ResetLatch lost-wakeup race and handles negative timeout":
    var mockLatchSet {.importc.}: cint
    var mockResetCount {.importc.}: cint
    var mockWaitCalls {.importc.}: cint
    var mockLastWaitFlags {.importc.}: cint
    var mockSawLatchSetInWait {.importc.}: cint

    mockLatchSet = 0
    mockResetCount = 0
    mockWaitCalls = 0
    mockLastWaitFlags = 0
    mockSawLatchSetInWait = 0
    workerGotSigterm = 0
    MyBgworkerEntry = nil

    var cycles = 0
    runWorkerLoop(-1):
      inc cycles
      if cycles == 1:
        # Simulate external SetLatch arriving while body executes:
        # WaitLatch MUST observe latch still SET (no ResetLatch between body and WaitLatch).
        mockLatchSet = 1
      else:
        workerGotSigterm = 1

    check cycles == 2
    check mockResetCount == 2
    check mockWaitCalls == 1
    check mockSawLatchSetInWait == 1
    check (mockLastWaitFlags and WL_LATCH_SET) != 0
    check (mockLastWaitFlags and WL_TIMEOUT) == 0
    check (mockLastWaitFlags and WL_POSTMASTER_DEATH) != 0
    check (mockLastWaitFlags and WL_EXIT_ON_PM_DEATH) == 0
    workerGotSigterm = 0

  test "WaitEventSet multiplexing, RAII cleanup, and non-blocking socket helper":
    var mockWesCreateCount {.importc.}: cint
    var mockWesFreeCount {.importc.}: cint
    mockWesCreateCount = 0
    mockWesFreeCount = 0

    expect(ValueError):
      discard createWaitEventSet(0)

    var tagLatch = 11
    var tagSock = 22
    withWaitEventSet(wes, 3):
      let pLatch = wes.addLatchEvent(MyLatch, addr tagLatch)
      let pPm = wes.addPostmasterDeathEvent(exitOnDeath = true)
      let pSock = wes.addSocketEvent(7.cint, WL_SOCKET_READABLE or wlSocketClosed(), addr tagSock)
      check pLatch == 0
      check pPm == 1
      check pSock == 2
      wes.modifyWaitEvent(pSock, WL_SOCKET_READABLE or WL_SOCKET_WRITEABLE)

      var occurred: array[4, WaitEvent]
      let n = wes.waitEventSet(100, occurred)
      check n == 3
      check occurred[0].events == uint32(WL_LATCH_SET)
      check occurred[0].user_data == addr tagLatch
      check occurred[1].events == uint32(WL_EXIT_ON_PM_DEATH)
      check occurred[2].fd == 7.cint
      check (occurred[2].events and WL_SOCKET_WRITEABLE) != 0
      check occurred[2].user_data == addr tagSock

    check mockWesCreateCount == 1
    check mockWesFreeCount == 1

    # Exception inside withWaitEventSet still guarantees FreeWaitEventSet
    expect(ValueError):
      withWaitEventSet(wes2, 2):
        discard wes2.addLatchEvent()
        raise newException(ValueError, "boom")
    check mockWesCreateCount == 2
    check mockWesFreeCount == 2

    # setSocketNonBlocking on invalid fd returns false
    check not setSocketNonBlocking((-1).cint)


