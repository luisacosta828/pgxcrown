import std/[options, macros, strutils, os]
import ../datatypes/basic
export Oid, Datum

const
  PgxBgwCHeadersDir = currentSourcePath.parentDir.parentDir / "c_headers"

{.passC: "-include postgres.h".}
{.passC: "-I" & quoteShell(PgxBgwCHeadersDir).}

const

  BGW_MAXLEN* = 96
  BGW_EXTRALEN* = 128

  BGWORKER_SHMEM_ACCESS* = 0x0001'i32
  BGWORKER_BACKEND_DATABASE_CONNECTION * = 0x0002'i32
  BGWORKER_CLASS_PARALLEL* = 0x0010'i32
  BGWORKER_BYPASS_ALLOWCONN* = 1'u32

  BGW_DEFAULT_RESTART_INTERVAL* = 60'i32
  BGW_NEVER_RESTART* = -1'i32

type
  BgWorkerStartTime* {.size: sizeof(cint).} = enum
    bwPostmasterStart = 0
    bwConsistentState = 1
    bwRecoveryFinished = 2

  BgwHandleStatus* {.size: sizeof(cint).} = enum
    bgwStarted = 0
    bgwNotYetStarted = 1
    bgwStopped = 2
    bgwPostmasterDied = 3

const pgTargetVersion {.intdefine.}: int = 0
const PGMaxLength = when pgTargetVersion >= 17: 1024 else: BGW_MAXLEN

{.push header: "postmaster/bgworker.h".}


type
  BackgroundWorkerHandle* {.importc: "BackgroundWorkerHandle".} = object
  BackgroundWorkerHandlePtr* = ptr BackgroundWorkerHandle

  BackgroundWorker* {.importc: "BackgroundWorker", bycopy.} = object
    bgw_name*: array[BGW_MAXLEN, char]
    bgw_type*: array[BGW_MAXLEN, char]
    bgw_flags*: cint
    bgw_start_time*: BgWorkerStartTime
    bgw_restart_time*: cint
    bgw_library_name*: array[PGMaxLength, char]
    bgw_function_name*: array[BGW_MAXLEN, char]
    bgw_main_arg*: Datum
    bgw_extra*: array[BGW_EXTRALEN, char]
    bgw_notify_pid*: cint

proc RegisterBackgroundWorker*(worker: ptr BackgroundWorker) {.importc.}
proc RegisterDynamicBackgroundWorker*(worker: ptr BackgroundWorker,
    handle: ptr BackgroundWorkerHandlePtr): bool {.importc.}
proc GetBackgroundWorkerPid*(handle: BackgroundWorkerHandlePtr,
    pid: var cint): BgwHandleStatus {.importc.}
proc WaitForBackgroundWorkerStartup*(handle: BackgroundWorkerHandlePtr,
    pid: var cint): BgwHandleStatus {.importc.}
proc WaitForBackgroundWorkerShutdown*(handle: BackgroundWorkerHandlePtr): BgwHandleStatus {.importc.}
proc GetBackgroundWorkerTypeByPid*(pid: cint): cstring {.importc.}
proc TerminateBackgroundWorker*(handle: BackgroundWorkerHandlePtr) {.importc.}
{.emit: """
#include "postmaster/bgworker.h"
static inline size_t pgx_bgw_library_name_cap(void) {
  return sizeof(((BackgroundWorker *)0)->bgw_library_name);
}
""".}
proc cBgwLibraryNameCap(): csize_t {.importc: "pgx_bgw_library_name_cap", nodecl.}

var MyBgworkerEntry* {.importc: "MyBgworkerEntry".}: ptr BackgroundWorker

{.pop.}

var MyProcPid* {.importc, header: "miscadmin.h".}: cint


proc getWorkerExtra*(): string =
  if MyBgworkerEntry != nil and MyBgworkerEntry.bgw_extra[0] != '\0':
    return $cast[cstring](addr MyBgworkerEntry.bgw_extra[0])
  return ""

proc getWorkerName*(): string =
  if MyBgworkerEntry != nil and MyBgworkerEntry.bgw_name[0] != '\0':
    return $cast[cstring](addr MyBgworkerEntry.bgw_name[0])
  return ""

proc getWorkerType*(): string =
  if MyBgworkerEntry != nil and MyBgworkerEntry.bgw_type[0] != '\0':
    return $cast[cstring](addr MyBgworkerEntry.bgw_type[0])
  return ""

proc getWorkerTypeByPid*(pid: int): string =
  ## Returns the background worker type (bgw_type) for an active worker PID,
  ## or "" if the PID does not belong to an active background worker.
  if pid <= 0:
    return ""
  let raw = GetBackgroundWorkerTypeByPid(cint(pid))
  if raw != nil and raw[0] != '\0':
    return $raw
  return ""

proc isWorkerPidAlive*(pid: int, expectedType: string = ""): bool =
  ## Verifies via PostgreSQL shared memory (GetBackgroundWorkerTypeByPid) that
  ## the given PID belongs to an active background worker (and matches expectedType if given),
  ## preventing false positives or collateral termination if OS PIDs are recycled.
  let activeType = getWorkerTypeByPid(pid)
  if activeType.len == 0:
    return false
  if expectedType.len > 0 and activeType != expectedType:
    return false
  return true

const pgxConnMetaPrefix = "\x01PGX:"

proc unpackWorkerConnMeta(): (string, string, bool) =
  if MyBgworkerEntry == nil:
    return ("", "", false)
  var zeroIdx = 0
  while zeroIdx < BGW_EXTRALEN and MyBgworkerEntry.bgw_extra[zeroIdx] != '\0':
    inc zeroIdx
  let metaStart = zeroIdx + 1
  if metaStart + pgxConnMetaPrefix.len >= BGW_EXTRALEN:
    return ("", "", false)
  for i in 0 ..< pgxConnMetaPrefix.len:
    if MyBgworkerEntry.bgw_extra[metaStart + i] != pgxConnMetaPrefix[i]:
      return ("", "", false)
  let payloadStart = metaStart + pgxConnMetaPrefix.len
  let rawPayload = $cast[cstring](addr MyBgworkerEntry.bgw_extra[payloadStart])
  let parts = rawPayload.split('\x1F')
  if parts.len >= 3:
    return (parts[0], parts[1], parts[2] == "1")
  return ("", "", false)

proc getWorkerDbName*(): string =
  ## Returns the database name configured in the bgWorker DSL, or "" if none
  unpackWorkerConnMeta()[0]

proc getWorkerUserName*(): string =
  ## Returns the database user name configured in the bgWorker DSL, or "" if none
  unpackWorkerConnMeta()[1]

proc getWorkerBypassAllowConn*(): bool =
  ## Returns the bypassAllowConn flag configured in the bgWorker DSL
  unpackWorkerConnMeta()[2]

proc hasWorkerDbConnection*(): bool =
  ## Returns true if the current background worker was registered with database connection access
  MyBgworkerEntry != nil and (MyBgworkerEntry.bgw_flags and
      BGWORKER_BACKEND_DATABASE_CONNECTION) != 0


type
  WorkerHandle* = object
    raw*: BackgroundWorkerHandlePtr

  WorkerConfig* = object
    name*: string
    workerType*: string
    libraryName*: string
    functionName*: string
    dbName*: string
    userName*: string
    flags*: int32
    startTime*: BgWorkerStartTime
    restartIntervalSec*: int32
    mainArg*: Datum
    extra*: string
    notifyPid*: int32
    bypassAllowConn*: bool

template toBgwString(val: untyped): string =
  ## Converts string-like values (string, cstring, PgText, etc.) to an owned Nim string
  ## so WorkerConfig retains valid storage under ARC without dangling temporary cstrings.
  when typeof(val) is string:
    val
  else:
    $val

macro bgWorker*(workerName: untyped, body: untyped = nil): untyped =
  let b = genSym(nskVar, "workerConfig")
  let nameSym = genSym(nskLet, "nameVal")
  var initStmts = newStmtList()
  initStmts.add quote do:
    let `nameSym` = `workerName`
    var `b`: WorkerConfig
    `b`.name = toBgwString(`nameSym`)
    `b`.workerType = toBgwString(`nameSym`)
    `b`.libraryName = toBgwString(`nameSym`)
    `b`.functionName = $`nameSym` & "_worker"
    `b`.flags = BGWORKER_SHMEM_ACCESS
    `b`.startTime = bwRecoveryFinished
    `b`.restartIntervalSec = BGW_NEVER_RESTART

  if body != nil and body.kind != nnkNilLit:
    if body.kind != nnkStmtList:
      initStmts.add quote do:
        `b`.functionName = toBgwString(`body`)
    else:
      for stmt in body:
        if stmt.kind in {nnkCall, nnkCommand} and stmt.len >= 2:
          let directive = stmt[0].repr.strip
          let val = stmt[1]
          case directive
          of "entrypoint", "function", "functionName":
            initStmts.add quote do: `b`.functionName = toBgwString(`val`)
          of "database", "db", "dbName":
            initStmts.add quote do:
              `b`.dbName = toBgwString(`val`)
              `b`.flags = `b`.flags or BGWORKER_BACKEND_DATABASE_CONNECTION
          of "user", "userName":
            initStmts.add quote do: `b`.userName = toBgwString(`val`)
          of "library", "lib", "libraryName":
            initStmts.add quote do: `b`.libraryName = toBgwString(`val`)
          of "workerType", "type":
            initStmts.add quote do: `b`.workerType = toBgwString(`val`)
          of "restart", "restartInterval", "restartIntervalSec":
            initStmts.add quote do: `b`.restartIntervalSec = int32(`val`)
          of "mainArg", "arg":
            initStmts.add quote do: `b`.mainArg = cast[Datum](`val`)
          of "extra":
            initStmts.add quote do: `b`.extra = toBgwString(`val`)
          of "notifyPid":
            initStmts.add quote do: `b`.notifyPid = int32(`val`)
          of "flags":
            initStmts.add quote do: `b`.flags = int32(`val`)
          of "startTime":
            initStmts.add quote do: `b`.startTime = `val`
          of "bypassAllowConn":
            initStmts.add quote do: `b`.bypassAllowConn = bool(`val`)
          else:
            initStmts.add stmt
        elif stmt.kind == nnkIdent:
          let directive = stmt.repr.strip
          case directive
          of "bypassAllowConn":
            initStmts.add quote do: `b`.bypassAllowConn = true
          else:
            initStmts.add stmt
        else:
          initStmts.add stmt

  initStmts.add quote do:
    `b`

  result = newTree(nnkStmtListExpr, initStmts)


proc copyToFixedChecked[N: static int](dest: var array[N, char],
    src: string, fieldName: string, runtimeCap: int = N) =
  let effCap = min(N, runtimeCap)
  if src.len >= effCap:
    raise newException(ValueError,
      "BackgroundWorker " & fieldName & " exceeds PostgreSQL buffer limit: " &
      $src.len & " bytes provided, max " & $(effCap - 1) & " bytes")
  if '\0' in src:
    raise newException(ValueError,
      "BackgroundWorker " & fieldName & " cannot contain embedded NUL bytes")
  if src.len > 0:
    copyMem(addr dest[0], unsafeAddr src[0], src.len)

proc toRawWorker*(cfg: WorkerConfig): BackgroundWorker =
  copyToFixedChecked(result.bgw_name, cfg.name, "bgw_name")
  copyToFixedChecked(result.bgw_type, cfg.workerType, "bgw_type")
  result.bgw_flags = cint(cfg.flags)
  result.bgw_start_time = cfg.startTime
  result.bgw_restart_time = cint(cfg.restartIntervalSec)
  copyToFixedChecked(result.bgw_library_name, cfg.libraryName, "bgw_library_name",
      int(cBgwLibraryNameCap()))
  copyToFixedChecked(result.bgw_function_name, cfg.functionName, "bgw_function_name")
  result.bgw_main_arg = cfg.mainArg
  copyToFixedChecked(result.bgw_extra, cfg.extra, "bgw_extra")
  if cfg.dbName.len > 0 or cfg.userName.len > 0 or cfg.bypassAllowConn:
    let metaStart = cfg.extra.len + 1
    let meta = pgxConnMetaPrefix & cfg.dbName & "\x1F" & cfg.userName & "\x1F" & (
        if cfg.bypassAllowConn: "1" else: "0")
    if metaStart + meta.len >= BGW_EXTRALEN:
      raise newException(ValueError,
        "BackgroundWorker bgw_extra + connection metadata exceeds BGW_EXTRALEN (" &
        $BGW_EXTRALEN & " bytes): extra=" & $cfg.extra.len &
        " bytes, metadata=" & $meta.len & " bytes, max combined payload=" &
        $(BGW_EXTRALEN - 2) & " bytes")
    copyMem(addr result.bgw_extra[metaStart], unsafeAddr meta[0], meta.len)
  result.bgw_notify_pid = cint(cfg.notifyPid)

proc registerWorker*(cfg: WorkerConfig) =
  var raw = cfg.toRawWorker()
  RegisterBackgroundWorker(addr raw)

proc registerDynamicWorker*(cfg: WorkerConfig): Option[WorkerHandle] =
  var raw = cfg.toRawWorker()
  if raw.bgw_notify_pid == 0:
    raw.bgw_notify_pid = MyProcPid

  var handlePtr: BackgroundWorkerHandlePtr = nil

  let ok = RegisterDynamicBackgroundWorker(addr raw, addr handlePtr)
  if ok and handlePtr != nil:
    return some(WorkerHandle(raw: handlePtr))
  return none(WorkerHandle)

proc waitForStartup*(handle: WorkerHandle): (BgwHandleStatus, int) =
  if handle.raw == nil:
    return (bgwStopped, -1)
  var pid: cint = 0
  let status = WaitForBackgroundWorkerStartup(handle.raw, pid)
  return (status, pid.int)

proc waitForShutdown*(handle: WorkerHandle): BgwHandleStatus =
  if handle.raw == nil:
    return bgwStopped
  return WaitForBackgroundWorkerShutdown(handle.raw)

proc getPid*(handle: WorkerHandle): (BgwHandleStatus, int) =
  if handle.raw == nil:
    return (bgwStopped, -1)
  var pid: cint = 0
  let status = GetBackgroundWorkerPid(handle.raw, pid)
  return (status, pid.int)

proc terminate*(handle: WorkerHandle) =
  if handle.raw != nil:
    TerminateBackgroundWorker(handle.raw)

import std/volatile
import ../reports/reports
import ./query_builder
import ./spi
export spi.subTransaction, spi.savepoint

type
  BackendState* {.size: sizeof(cint).} = enum
    stateUndefined = 0
    stateIdle = 1
    stateRunning = 2
    stateIdleInTransaction = 3
    stateFastpath = 4
    stateIdleInTransactionAborted = 5
    stateDisabled = 6

proc pgstat_report_activity*(state: BackendState, cmd_str: cstring) {.importc,
    header: "utils/backend_status.h".}

proc setWorkerActivity*(activity: string, state: BackendState = stateRunning) =
  ## Updates the current worker activity in pg_stat_activity (query and state columns)
  if activity.len == 0:
    pgstat_report_activity(state, nil)
  else:
    pgstat_report_activity(state, cstring(activity))

proc setWorkerIdle*(msg: string = "idle (waiting)") =
  ## Marks the worker as idle in pg_stat_activity
  pgstat_report_activity(stateIdle, cstring(msg))

template workerActivity*(activity: string, body: untyped) =
  ## Scoped block: sets worker activity in pg_stat_activity while executing body,
  ## and restores idle status upon completion.
  setWorkerActivity(activity, stateRunning)
  try:
    body
  finally:
    setWorkerIdle()

template workerSavepoint*(body: untyped, onError: untyped) =
  ## Alias for savepoint in worker transaction loops
  savepoint(body, onError)

# =============================================================================
# Worker Registry & Catalog Tracking (pgxcrown_workers)
# =============================================================================

proc workersCatalogExists(): bool =
  var exists = false
  spi_init:
    pgTry:
      let rc = exec(const_string("SELECT 1 WHERE to_regclass('pgxcrown_workers') IS NOT NULL;"), 0)
      if rc >= 0 and SPI_processed > 0:
        exists = true
  result = exists

proc ensureWorkersCatalog*() =
  ## Ensures the tracking table pgxcrown_workers exists without emitting duplicate
  ## NOTICEs or racing across concurrent backend/worker transactions.
  if workersCatalogExists():
    return
  spi_init:
    pgTry:
      discard exec(const_string("SELECT pg_advisory_xact_lock(746972675769::bigint);"), 0)
  if workersCatalogExists():
    return
  spi_init:
    pgTry:
      let ddl = "CREATE TABLE IF NOT EXISTS pgxcrown_workers (" &
                "name TEXT PRIMARY KEY, " &
                "pid INT NOT NULL, " &
                "started_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(), " &
                "status TEXT NOT NULL, " &
                "last_seen TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp());"
      discard exec(const_string(ddl), 0)

proc trackWorkerStarted*(name: string, pid: int) =
  ## Registers or updates the worker in pgxcrown_workers
  ensureWorkersCatalog()
  spi_init:
    pgTry:
      let q = "INSERT INTO pgxcrown_workers (name, pid, started_at, status, last_seen) " &
              "VALUES (" & quoteLiteral(name) & ", " & $pid &
                  ", clock_timestamp(), 'running', clock_timestamp()) " &
              "ON CONFLICT (name) DO UPDATE SET " &
              "pid = EXCLUDED.pid, started_at = EXCLUDED.started_at, " &
              "status = 'running', last_seen = clock_timestamp();"
      discard exec(const_string(q), 0)

proc trackWorkerStopped*(name: string) =
  ## Marks the worker as stopped in pgxcrown_workers
  ensureWorkersCatalog()
  spi_init:
    pgTry:
      let q = "UPDATE pgxcrown_workers SET status = 'stopped', last_seen = clock_timestamp() " &
              "WHERE name = " & quoteLiteral(name) & ";"
      discard exec(const_string(q), 0)

proc trackWorkerHeartbeat*(name: string = "") =
  ## Updates the last_seen heartbeat timestamp (and ensures status = 'running') in pgxcrown_workers.
  ## If name is omitted, automatically uses getWorkerName().
  let wName = if name.len > 0: name else: getWorkerName()
  if wName.len == 0:
    return
  ensureWorkersCatalog()
  spi_init:
    pgTry:
      let q = "UPDATE pgxcrown_workers SET last_seen = clock_timestamp(), status = 'running' " &
              "WHERE name = " & quoteLiteral(wName) & ";"
      discard exec(const_string(q), 0)

proc stopWorkerByName*(name: string): bool =
  ## Terminates a worker by name via pg_terminate_backend and marks it stopped.
  ## Verifies PID liveness and background worker identity to prevent terminating recycled client PIDs.
  ensureWorkersCatalog()
  var targetPid = 0
  let findQ = "SELECT pid FROM pgxcrown_workers WHERE name = " & quoteLiteral(
      name) & " AND status = 'running';"
  let rows = fetchRawRows(findQ)
  if rows.len > 0 and "pid" in rows[0]:
    try:
      targetPid = parseInt(rows[0]["pid"])
    except ValueError:
      targetPid = 0

  if targetPid > 0:
    if isWorkerPidAlive(targetPid):
      let termQ = "SELECT pg_terminate_backend(" & $targetPid & ") WHERE NOT EXISTS (" &
                  "SELECT 1 FROM pg_stat_activity WHERE pid = " & $targetPid & " AND backend_type = 'client backend');"
      discard fetchRawRows(termQ)
      trackWorkerStopped(name)
      return true
    else:
      trackWorkerStopped(name)
      return false
  return false

proc getWorkerStatusByName*(name: string): string =
  ## Returns the live status of the worker ('running', 'stopped', or 'not_registered')
  ensureWorkersCatalog()
  var recordedStatus = ""
  var targetPid = 0
  let q = "SELECT pid, status FROM pgxcrown_workers WHERE name = " &
      quoteLiteral(name) & ";"
  let rows = fetchRawRows(q)
  if rows.len > 0:
    recordedStatus = rows[0].getOrDefault("status", "")
    try:
      targetPid = parseInt(rows[0].getOrDefault("pid", "0"))
    except ValueError:
      targetPid = 0

  if recordedStatus == "":
    return "not_registered"
  if recordedStatus == "stopped":
    return "stopped"

  # If recorded as running, verify PID belongs to a live background worker and not a recycled client backend
  var isAlive = false
  if targetPid > 0 and isWorkerPidAlive(targetPid):
    let checkQ = "SELECT 1 FROM pg_stat_activity WHERE pid = " & $targetPid & " AND backend_type != 'client backend';"
    let checkRows = fetchRawRows(checkQ)
    if checkRows.len > 0:
      isAlive = true

  if isAlive:
    return "running"
  else:
    trackWorkerStopped(name)
    return "stopped"

const
  WL_LATCH_SET* = 1'i32 shl 0         # 0x01
  WL_TIMEOUT* = 1'i32 shl 3           # 0x08 (storage/latch.h:128)
  WL_POSTMASTER_DEATH* = 1'i32 shl 4  # 0x10 (storage/latch.h:129)
  WL_EXIT_ON_PM_DEATH* = 1'i32 shl 5  # 0x20 (storage/latch.h:130)
  PG_WAIT_EXTENSION* = 0x07000000'u32 # utils/wait_event.h:23
  PGC_SIGHUP* = 2'i32                 # utils/guc.h:72

  SIGTERM* = 15'i32
  SIGHUP* = 1'i32

type
  SigAtomic* {.importc: "sig_atomic_t", header: "signal.h".} = cint

var MyLatch* {.importc, header: "miscadmin.h".}: pointer
var posixErrno {.importc: "errno", header: "errno.h".}: cint
proc CHECK_FOR_INTERRUPTS*() {.importc: "CHECK_FOR_INTERRUPTS",
    header: "miscadmin.h".}




proc BackgroundWorkerUnblockSignals*() {.importc,
    header: "postmaster/bgworker.h".}
proc BackgroundWorkerInitializeConnection*(dbname, username: cstring,
    flags: cuint) {.importc, header: "postmaster/bgworker.h".}
proc BackgroundWorkerInitializeConnectionByOid*(dboid, useroid: Oid,
    flags: cuint) {.importc, header: "postmaster/bgworker.h".}

proc SetCurrentStatementStartTimestamp*() {.importc, header: "access/xact.h".}
proc StartTransactionCommand*() {.importc, header: "access/xact.h".}
proc CommitTransactionCommand*() {.importc, header: "access/xact.h".}
proc AbortCurrentTransaction*() {.importc, header: "access/xact.h".}

type
  PgSnapshot* {.importc: "Snapshot", header: "utils/snapmgr.h".} = pointer

proc GetTransactionSnapshot*(): PgSnapshot {.importc,
    header: "utils/snapmgr.h".}
proc PushActiveSnapshot*(snapshot: PgSnapshot) {.importc,
    header: "utils/snapmgr.h".}
proc PopActiveSnapshot*() {.importc, header: "utils/snapmgr.h".}
proc ActiveSnapshotSet*(): bool {.importc, header: "utils/snapmgr.h".}


proc WaitLatch*(latch: pointer, wakeEvents: cint, timeout_ms: clong,
    wait_event_info: uint32): cint {.importc, header: "storage/latch.h".}
proc ResetLatch*(latch: pointer) {.importc, header: "storage/latch.h".}
proc SetLatch*(latch: pointer) {.importc, header: "storage/latch.h".}

proc proc_exit*(code: cint) {.importc: "proc_exit".}
proc ProcessConfigFile*(context: cint) {.importc, header: "utils/guc.h".}
proc pqsignal*(signo: cint, handler: proc(
    signo: cint) {.cdecl.}) {.importc, header: "libpq/pqsignal.h".}

var workerGotSigterm* {.exportc: "pgx_worker_got_sigterm",
    volatile.}: SigAtomic = 0
var workerGotSighup* {.exportc: "pgx_worker_got_sighup",
    volatile.}: SigAtomic = 0

proc isWorkerSigtermSet*(): bool =
  volatileLoad(addr workerGotSigterm) != 0

proc setWorkerSigterm*(val: SigAtomic = 1) =
  volatileStore(addr workerGotSigterm, val)

proc consumeWorkerSighup*(): bool =
  if volatileLoad(addr workerGotSighup) != 0:
    volatileStore(addr workerGotSighup, 0)
    return true
  return false

proc onSigterm(signo: cint) {.cdecl.} =
  let saved = posixErrno
  volatileStore(addr workerGotSigterm, 1)
  if MyLatch != nil:
    SetLatch(MyLatch)
  posixErrno = saved

proc onSighup(signo: cint) {.cdecl.} =
  let saved = posixErrno
  volatileStore(addr workerGotSighup, 1)
  if MyLatch != nil:
    SetLatch(MyLatch)
  posixErrno = saved

proc setupSignals*() =
  volatileStore(addr workerGotSigterm, 0)
  volatileStore(addr workerGotSighup, 0)
  pqsignal(SIGTERM, onSigterm)
  pqsignal(SIGHUP, onSighup)

proc workerInit*(dbName: cstring = nil, userName: cstring = nil,
    bypassAllowConn: bool = false) =
  setupSignals()
  BackgroundWorkerUnblockSignals()
  let effectiveDb = if dbName != nil and dbName[0] !=
      '\0': $dbName else: getWorkerDbName()
  let effectiveUser = if userName != nil and userName[0] !=
      '\0': $userName else: getWorkerUserName()
  let effectiveBypass = bypassAllowConn or getWorkerBypassAllowConn()
  if effectiveDb.len > 0 or (effectiveUser.len > 0 and hasWorkerDbConnection()):
    let flags: cuint = if effectiveBypass: cuint(
        BGWORKER_BYPASS_ALLOWCONN) else: 0'u32
    let dbArg: cstring = if effectiveDb.len > 0: cstring(effectiveDb) else: nil
    let userArg: cstring = if effectiveUser.len > 0: cstring(
        effectiveUser) else: nil
    BackgroundWorkerInitializeConnection(dbArg, userArg, flags)

proc workerInitByOid*(dbOid: Oid, userOid: Oid = Oid(0),
    bypassAllowConn: bool = false) =
  setupSignals()
  BackgroundWorkerUnblockSignals()
  let effectiveBypass = bypassAllowConn or getWorkerBypassAllowConn()
  let flags: cuint = if effectiveBypass: cuint(
      BGWORKER_BYPASS_ALLOWCONN) else: 0'u32
  BackgroundWorkerInitializeConnectionByOid(dbOid, userOid, flags)

var pgxWorkerExitOverride*: proc(code: cint) {.nimcall.} = nil

proc workerExit*(code: int = 0) =
  if pgxWorkerExitOverride != nil:
    pgxWorkerExitOverride(cint(code))
    return
  proc_exit(cint(code))

template workerTransaction*(body: untyped) =
  SetCurrentStatementStartTimestamp()
  StartTransactionCommand()
  PushActiveSnapshot(GetTransactionSnapshot())
  try:
    body
    PopActiveSnapshot()
    CommitTransactionCommand()
  except CatchableError as e:
    if ActiveSnapshotSet():
      PopActiveSnapshot()
    AbortCurrentTransaction()
    raise e
  except Defect as e:
    if ActiveSnapshotSet():
      PopActiveSnapshot()
    AbortCurrentTransaction()
    raise e


template runWorkerLoop*(intervalMs: int, body: untyped,
    shutdownHandler: untyped) =
  let hasTimeout = intervalMs >= 0
  let waitFlags =
    if hasTimeout:
      WL_LATCH_SET or WL_TIMEOUT or WL_POSTMASTER_DEATH
    else:
      WL_LATCH_SET or WL_POSTMASTER_DEATH
  let waitTimeoutMs = if hasTimeout: clong(intervalMs) else: clong(0)
  let idleLabel =
    if hasTimeout: "waiting for next cycle (" & $intervalMs & "ms)"
    else: "waiting for wakeup latch"

  while true:
    # Clear latch BEFORE inspecting flags/queues or executing body so any
    # signal or SetLatch arriving while work runs is never lost before WaitLatch.
    if MyLatch != nil:
      ResetLatch(MyLatch)
    CHECK_FOR_INTERRUPTS()
    if isWorkerSigtermSet():
      break
    if consumeWorkerSighup():
      ProcessConfigFile(PGC_SIGHUP)
    try:
      body
    except CatchableError as err:
      pgWarning("BgWorker error: " & err.msg)
    except Defect as defect:
      pgWarning("BgWorker defect: " & defect.msg)
    CHECK_FOR_INTERRUPTS()
    if isWorkerSigtermSet():
      break
    if hasWorkerDbConnection():
      setWorkerIdle(idleLabel)
    let rc = WaitLatch(MyLatch, waitFlags, waitTimeoutMs, PG_WAIT_EXTENSION)
    if (rc and WL_POSTMASTER_DEATH) != 0:
      workerExit(1)

  # Graceful shutdown: auto-update catalog (only when connected to a database) and execute shutdown handler
  let wName = getWorkerName()
  if wName.len > 0 and hasWorkerDbConnection():
    try:
      workerTransaction:
        trackWorkerStopped(wName)
    except CatchableError:
      discard
    except Defect:
      discard

  try:
    shutdownHandler
  except CatchableError as err:
    pgWarning("BgWorker shutdown error: " & err.msg)
  except Defect as defect:
    pgWarning("BgWorker shutdown defect: " & defect.msg)
  if hasWorkerDbConnection():
    setWorkerIdle("stopped")
  workerExit(0)

template runWorkerLoop*(intervalMs: int, body: untyped) =
  runWorkerLoop(intervalMs, body):
    discard

# =============================================================================
# WaitEventSet Multiplexing (Latches + Non-Blocking Sockets across PG 14 - 17)
# =============================================================================

const
  WL_SOCKET_READABLE* = 1'u32 shl 1   # 0x02
  WL_SOCKET_WRITEABLE* = 1'u32 shl 2  # 0x04
  WL_SOCKET_CONNECTED* = when defined(windows): 1'u32 shl 6 else: 1'u32 shl 2
  PGX_INVALID_SOCKET* = -1.cint

type
  WaitEventSet* {.importc: "WaitEventSet", header: "storage/latch.h", incompleteStruct.} = object
  WaitEventSetPtr* = ptr WaitEventSet

  WaitEvent* {.importc: "WaitEvent", header: "storage/latch.h", bycopy.} = object
    pos*: cint
    events*: uint32
    fd*: cint
    user_data*: pointer

proc cCreateWaitEventSet(nevents: cint): WaitEventSetPtr {.importc: "pgx_create_wait_event_set", header: "pgx_ipc.h".}
proc cFreeWaitEventSet(set: WaitEventSetPtr) {.importc: "FreeWaitEventSet", header: "storage/latch.h".}
proc cAddWaitEventToSet(set: WaitEventSetPtr, events: uint32, fd: cint,
    latch: pointer, userData: pointer): cint {.importc: "AddWaitEventToSet", header: "storage/latch.h".}
proc cModifyWaitEvent(set: WaitEventSetPtr, pos: cint, events: uint32,
    latch: pointer) {.importc: "ModifyWaitEvent", header: "storage/latch.h".}
proc cWaitEventSetWait(set: WaitEventSetPtr, timeout: clong,
    occurredEvents: ptr WaitEvent, nevents: cint,
    waitEventInfo: uint32): cint {.importc: "WaitEventSetWait", header: "storage/latch.h".}
proc cWlSocketClosed(): uint32 {.importc: "pgx_wl_socket_closed", header: "pgx_ipc.h".}
proc cWlSocketConnected(): uint32 {.importc: "pgx_wl_socket_connected", header: "pgx_ipc.h".}
proc cSetSocketNonBlock(fd: cint): bool {.importc: "pgx_set_socket_nonblock", header: "pgx_ipc.h".}

proc wlSocketClosed*(): uint32 {.inline.} =
  ## Returns `WL_SOCKET_CLOSED` on PG 15+, or `0` on PG 14 where the flag does not exist.
  cWlSocketClosed()

proc wlSocketConnected*(): uint32 {.inline.} =
  ## Returns PostgreSQL's native `WL_SOCKET_CONNECTED` bitmask (`WL_SOCKET_WRITEABLE` on POSIX).
  cWlSocketConnected()

proc setSocketNonBlocking*(fd: cint): bool {.inline.} =
  ## Configures a file descriptor / socket as non-blocking (`O_NONBLOCK`).
  cSetSocketNonBlock(fd)

proc createWaitEventSet*(nevents: int): WaitEventSetPtr =
  ## Allocates a `WaitEventSet` with capacity for `nevents` events.
  ## Transparently passes `TopMemoryContext` on PG 14-16 and `NULL` ResourceOwner on PG 17+.
  if nevents <= 0:
    raise newException(ValueError, "createWaitEventSet: nevents must be > 0")
  cCreateWaitEventSet(cint(nevents))

proc freeWaitEventSet*(set: WaitEventSetPtr) {.inline.} =
  ## Releases a `WaitEventSet` created via `createWaitEventSet`.
  if set != nil:
    cFreeWaitEventSet(set)

template withWaitEventSet*(setVar: untyped, nevents: int, body: untyped) =
  ## RAII guard for `WaitEventSet`: allocates `setVar`, executes `body`,
  ## and guarantees `freeWaitEventSet(setVar)` in `finally`.
  let setVar = createWaitEventSet(nevents)
  try:
    body
  finally:
    freeWaitEventSet(setVar)

proc addLatchEvent*(set: WaitEventSetPtr, latch: pointer = MyLatch,
    userData: pointer = nil): int =
  ## Registers a `WL_LATCH_SET` event in `set` and returns its event position.
  int(cAddWaitEventToSet(set, uint32(WL_LATCH_SET), PGX_INVALID_SOCKET, latch, userData))

proc addPostmasterDeathEvent*(set: WaitEventSetPtr, exitOnDeath: bool = true,
    userData: pointer = nil): int =
  ## Registers postmaster death monitoring in `set`.
  ## Note: PostgreSQL's `AddWaitEventToSet` requires `WL_EXIT_ON_PM_DEATH` and
  ## `WL_POSTMASTER_DEATH` to be passed individually (not OR'd together).
  let mask =
    if exitOnDeath: uint32(WL_EXIT_ON_PM_DEATH)
    else: uint32(WL_POSTMASTER_DEATH)
  int(cAddWaitEventToSet(set, mask, PGX_INVALID_SOCKET, nil, userData))

proc addSocketEvent*(set: WaitEventSetPtr, fd: cint, events: uint32,
    userData: pointer = nil): int =
  ## Registers a non-blocking socket `fd` with `events` (e.g. `WL_SOCKET_READABLE`) in `set`.
  int(cAddWaitEventToSet(set, events, fd, nil, userData))

proc modifyWaitEvent*(set: WaitEventSetPtr, pos: int, events: uint32,
    latch: pointer = nil) {.inline.} =
  ## Updates the watched event mask (or latch) for an existing event slot `pos`.
  cModifyWaitEvent(set, cint(pos), events, latch)

proc waitEventSet*(set: WaitEventSetPtr, timeoutMs: int,
    occurred: var openArray[WaitEvent],
    waitEventInfo: uint32 = PG_WAIT_EXTENSION): int =
  ## Blocks until one or more registered events occur or `timeoutMs` expires
  ## (`timeoutMs < 0` waits indefinitely). Returns the number of events populated in `occurred`.
  if occurred.len == 0:
    return 0
  int(cWaitEventSetWait(set, clong(timeoutMs), addr occurred[0],
      cint(occurred.len), waitEventInfo))
