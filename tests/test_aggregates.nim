import std/strutils

const pgIncludeDirServer = staticExec("pg_config --includedir-server").strip()
const pgIncludeDir = staticExec("pg_config --includedir").strip()
{.passC: "-I" & (if pgIncludeDirServer.len > 0: pgIncludeDirServer else: "/usr/include/postgresql/14/server") &
  " -I" & (if pgIncludeDir.len > 0: pgIncludeDir else: "/usr/include/postgresql") &
  " -include postgres.h".}

import std/[options, unittest]
import ../src/pgxcrown
import ../src/pgxcrown/private/pg_abi

{.emit: """
#include "postgres.h"
#include "fmgr.h"
#include "utils/palloc.h"
#include <stdlib.h>
#include <string.h>

MemoryContext CurrentMemoryContext = NULL;
MemoryContext TopMemoryContext = NULL;

typedef struct MockAggContext {
    int kind;
    int registerCount;
    int allocCount;
    size_t lastAllocSize;
    MemoryContextCallback *cbs;
    void *allocs[16];
} MockAggContext;

static MockAggContext mockDefaultCtx;
static MockAggContext mockCallerCtx;
static int mockAggCheckResult = 0;

int AggCheckCallContext(FunctionCallInfo fcinfo, MemoryContext *aggcontext) {
    (void)fcinfo;
    if (mockAggCheckResult == 0) {
        return 0;
    }
    if (aggcontext != NULL) {
        *aggcontext = (MemoryContext)&mockDefaultCtx;
    }
    return mockAggCheckResult;
}

void *MemoryContextAllocZero(MemoryContext context, Size size) {
    MockAggContext *mc = (MockAggContext *)context;
    void *p = calloc(1, size);
    if (mc != NULL && mc->allocCount < 16) {
        mc->allocs[mc->allocCount] = p;
        mc->allocCount++;
        mc->lastAllocSize = size;
    }
    return p;
}

void MemoryContextRegisterResetCallback(MemoryContext context, MemoryContextCallback *cb) {
    MockAggContext *mc = (MockAggContext *)context;
    if (mc == NULL || cb == NULL) return;
    cb->next = mc->cbs;
    mc->cbs = cb;
    mc->registerCount++;
}

static void mock_reset_ctx_state(int kind) {
    memset(&mockDefaultCtx, 0, sizeof(mockDefaultCtx));
    memset(&mockCallerCtx, 0, sizeof(mockCallerCtx));
    mockDefaultCtx.kind = kind;
    mockAggCheckResult = kind;
    CurrentMemoryContext = (MemoryContext)&mockCallerCtx;
}

static void mock_fire_reset_callbacks(void) {
    MemoryContextCallback *cb = mockDefaultCtx.cbs;
    mockDefaultCtx.cbs = NULL;
    while (cb != NULL) {
        MemoryContextCallback *next = cb->next;
        cb->next = NULL;
        if (cb->func != NULL) {
            cb->func(cb->arg);
        }
        cb = next;
    }
}

static void mock_free_ctx_allocs(void) {
    for (int i = 0; i < mockDefaultCtx.allocCount; i++) {
        free(mockDefaultCtx.allocs[i]);
        mockDefaultCtx.allocs[i] = NULL;
    }
    mockDefaultCtx.allocCount = 0;
}

static int mock_get_register_count(void) {
    return mockDefaultCtx.registerCount;
}

static int mock_get_alloc_count(void) {
    return mockDefaultCtx.allocCount;
}

static void *mock_get_agg_ctx(void) {
    return (void *)&mockDefaultCtx;
}

static void *mock_get_caller_ctx(void) {
    return (void *)&mockCallerCtx;
}

static void *mock_get_current_ctx(void) {
    return (void *)CurrentMemoryContext;
}
""".}

proc mockResetCtxState(kind: cint) {.importc: "mock_reset_ctx_state", nodecl.}
proc mockFireResetCallbacks() {.importc: "mock_fire_reset_callbacks", nodecl.}
proc mockFreeCtxAllocs() {.importc: "mock_free_ctx_allocs", nodecl.}
proc mockGetRegisterCount(): cint {.importc: "mock_get_register_count", nodecl.}
proc mockGetAllocCount(): cint {.importc: "mock_get_alloc_count", nodecl.}
proc mockGetAggCtx(): pointer {.importc: "mock_get_agg_ctx", nodecl.}
proc mockGetCallerCtx(): pointer {.importc: "mock_get_caller_ctx", nodecl.}
proc mockGetCurrentCtx(): pointer {.importc: "mock_get_current_ctx", nodecl.}

# -----------------------------------------------------------------------------
# Types exercising pgxAggregate pragma syntax variants
# -----------------------------------------------------------------------------
type
  AggSyntaxPlain* {.pgxAggregate.} = object
    total*: int64

  AggSyntaxShort* {.pgxAggregate: "custom_short".} = object
    count*: int64

  AggSyntaxNamed* {.pgxAggregate(name = "custom_named", parallelSafe = true, initcond = "0").} = distinct int64

  AggSyntaxFull* {.pgxAggregate(
    name = "custom_full",
    parallelSafe = false,
    parallelRestricted = true,
    initcond = "",
    sspace = 1024'i32,
    finalfuncModify = "read_write"
  ).} = object
    items*: seq[string]

# -----------------------------------------------------------------------------
# Types for mixin hook tests
# -----------------------------------------------------------------------------
type
  DefaultInitState = object
    sum: int64
    count: int64

  CustomInitState = object
    seed: int64
    active: bool

  EmptyFallbackState = object
    value: int64

  NoEmptyState = object
    value: int64

  PodState = object
    a: int64
    b: float64
    c: int32

  ArcState = object
    label: string
    values: seq[int32]

proc init(_: typedesc[CustomInitState]): CustomInitState =
  CustomInitState(seed: 42'i64, active: true)

proc onEmpty(_: typedesc[EmptyFallbackState]): int64 =
  -99'i64

proc serialize(s: ArcState): PgBytea =
  var bytes: seq[byte] = @[]
  let labelLen = uint32(s.label.len)
  bytes.setLen(4 + s.label.len + 4 + s.values.len * 4)
  copyMem(addr bytes[0], unsafeAddr labelLen, 4)
  if s.label.len > 0:
    copyMem(addr bytes[4], unsafeAddr s.label[0], s.label.len)
  let countOff = 4 + s.label.len
  let count = uint32(s.values.len)
  copyMem(addr bytes[countOff], unsafeAddr count, 4)
  if s.values.len > 0:
    copyMem(addr bytes[countOff + 4], unsafeAddr s.values[0], s.values.len * 4)
  toPgBytea(bytes)

proc deserialize(buf: PgBytea, s: var ArcState) =
  let raw = buf.toBytes()
  doAssert raw.len >= 8
  var labelLen: uint32 = 0
  copyMem(addr labelLen, unsafeAddr raw[0], 4)
  let ll = int(labelLen)
  s.label = newString(ll)
  if ll > 0:
    copyMem(addr s.label[0], unsafeAddr raw[4], ll)
  let countOff = 4 + ll
  var count: uint32 = 0
  copyMem(addr count, unsafeAddr raw[countOff], 4)
  let cnt = int(count)
  s.values = newSeq[int32](cnt)
  if cnt > 0:
    copyMem(addr s.values[0], unsafeAddr raw[countOff + 4], cnt * 4)

# -----------------------------------------------------------------------------
# Type with custom =destroy for cleanup callback idempotency & inStep guard
# -----------------------------------------------------------------------------
var gDestroyCount = 0

type
  TrackedState = object
    id: int
    payload: string

proc `=destroy`(s: TrackedState) =
  if s.id != 0:
    inc gDestroyCount
  `=destroy`(s.payload)

# -----------------------------------------------------------------------------
# Types for checkNoBorrowedViews compile-time rejection tests
# -----------------------------------------------------------------------------
type
  GoodOwnedState = object
    text: string
    nums: seq[int64]
    optText: Option[string]
    pair: tuple[k: string, v: int32]

  GoodNestedVariant = object
    case flag: bool
    of true:
      name: string
    of false:
      count: int64

  GoodRecursive = object
    value: int32
    children: seq[GoodRecursive]

  BadDirectText = object
    t: PgText

  BadDirectBytea = object
    b: PgBytea

  BadDirectVector = object
    v: PgVector[float64]

  BadDirectJsonb = object
    j: JsonbView

  BadDirectPgJsonb = object
    j: PgJsonb

  BadInSeq = object
    items: seq[PgText]

  BadInOption = object
    maybe: Option[PgBytea]

  BadInTuple = object
    tup: tuple[a: int32, b: PgVector[int32]]

  BadNestedInner = object
    view: JsonbView

  BadNestedOuter = object
    inner: BadNestedInner

  BadInVariant = object
    case kind: bool
    of true:
      ok: int64
    of false:
      bad: PgText

  BadInOptionSeqTuple = object
    deep: Option[seq[tuple[id: int32, data: PgBytea]]]

  BadRecursiveWithView = object
    children: seq[BadRecursiveWithView]
    view: PgText

suite "Pgxcrown - Custom Aggregates v1 Runtime":

  test "INTERNALOID and AGG_CONTEXT constants match PostgreSQL ABI":
    check INTERNALOID == 2281.Oid
    check AGG_CONTEXT_AGGREGATE == 1
    check AGG_CONTEXT_WINDOW == 2
    check ord(afmReadOnly) == 0
    check ord(afmShareable) == 1
    check ord(afmReadWrite) == 2

  test "pgxAggregate pragma variants compile on object and distinct types":
    var a = AggSyntaxPlain(total: 10)
    var b = AggSyntaxShort(count: 3)
    var c = AggSyntaxNamed(99)
    var d = AggSyntaxFull(items: @["alpha"])
    check a.total == 10
    check b.count == 3
    check int64(c) == 99
    check d.items == @["alpha"]

  test "pgAggInit uses mixin init with default(S) fallback":
    let d = pgAggInit(DefaultInitState)
    check d.sum == 0
    check d.count == 0
    let c = pgAggInit(CustomInitState)
    check c.seed == 42
    check c.active

  test "pgAggOnEmpty resolves mixin onEmpty and fails to compile when missing":
    check pgAggOnEmpty(EmptyFallbackState) == -99'i64
    check not compiles(pgAggOnEmpty(NoEmptyState))

  test "pgAggSerialize / pgAggDeserialize auto POD roundtrip and length check":
    let orig = PodState(a: 0x0102030405060708'i64, b: 3.141592653589793, c: -42'i32)
    let buf = pgAggSerialize(orig)
    check buf.len == sizeof(PodState)

    var restored: PodState
    pgAggDeserialize(buf, restored)
    check restored.a == orig.a
    check restored.b == orig.b
    check restored.c == orig.c

    var wrongBuf = toPgBytea(@[1'u8, 2'u8, 3'u8])
    expect PgError:
      var bad: PodState
      pgAggDeserialize(wrongBuf, bad)
    try:
      var bad: PodState
      pgAggDeserialize(wrongBuf, bad)
    except PgError as e:
      check unpackSqlState(e.sqlerrcode) == "22000"

  test "pgAggSerialize / pgAggDeserialize custom ARC hooks":
    let orig = ArcState(label: "pgx\x00agg", values: @[10'i32, -20'i32, 300'i32])
    let buf = pgAggSerialize(orig)
    var restored: ArcState
    pgAggDeserialize(buf, restored)
    check restored.label == orig.label
    check restored.values == orig.values

  test "pgAggSerialize / pgAggDeserialize reject non-POD without custom hooks":
    check not compiles(pgAggSerialize(TrackedState()))
    var ts = TrackedState()
    var emptyBuf = initPgBytea()
    check not compiles(pgAggDeserialize(emptyBuf, ts))

  test "requireAggContext raises PgError 0A000 outside aggregate context":
    mockResetCtxState(0)
    var dummy = 0
    var caught = false
    try:
      discard requireAggContext(addr dummy)
    except PgError as e:
      caught = true
      check unpackSqlState(e.sqlerrcode) == "0A000"
    check caught

    mockResetCtxState(AGG_CONTEXT_AGGREGATE)
    check requireAggContext(addr dummy) == mockGetAggCtx()

    mockResetCtxState(AGG_CONTEXT_WINDOW)
    check requireAggContext(addr dummy) == mockGetAggCtx()

  test "aggSwitchCtx switches and restores CurrentMemoryContext":
    mockResetCtxState(AGG_CONTEXT_AGGREGATE)
    let aggctx = mockGetAggCtx()
    let callerctx = mockGetCallerCtx()
    check mockGetCurrentCtx() == callerctx
    let prev = aggSwitchCtx(aggctx)
    check prev == callerctx
    check mockGetCurrentCtx() == aggctx
    discard aggSwitchCtx(prev)
    check mockGetCurrentCtx() == callerctx

  test "AggStateWrapper cleanup callback is idempotent and respects inStep guard":
    mockResetCtxState(AGG_CONTEXT_AGGREGATE)
    gDestroyCount = 0
    let aggctx = mockGetAggCtx()
    let st = allocAggState[TrackedState](aggctx)
    check st != nil
    check mockGetAllocCount() == 1
    check mockGetRegisterCount() == 1
    check not st.cleanedUp
    check not st.inStep
    check st.cb.cbFunc != nil
    check st.cb.arg == cast[pointer](st)

    st.state = TrackedState(id: 7, payload: "hello aggregate")

    # While inStep is true, cleanup callback must be a no-op
    st.inStep = true
    st.cb.cbFunc(st.cb.arg)
    check not st.cleanedUp
    check gDestroyCount == 0
    check st.state.id == 7

    # Once inStep is false, cleanup runs exactly once
    st.inStep = false
    mockFireResetCallbacks()
    check st.cleanedUp
    check gDestroyCount == 1
    check st.state.id == 0
    check st.state.payload == ""

    # Calling cleanup callback again is idempotent (no double destroy / free)
    st.cb.cbFunc(st.cb.arg)
    aggCleanupCb[TrackedState](nil)
    check gDestroyCount == 1

    mockFreeCtxAllocs()

  test "pgxPointerGetDatum / pgxDatumGetPointer roundtrip pointer":
    var x = 12345
    let d = pgxPointerGetDatum(addr x)
    check pgxDatumGetPointer(d) == addr x

  test "checkNoBorrowedViews accepts owned types and rejects borrowed views recursively":
    check compiles(checkNoBorrowedViews(GoodOwnedState))
    check compiles(checkNoBorrowedViews(GoodNestedVariant))
    check compiles(checkNoBorrowedViews(GoodRecursive))
    check compiles(checkNoBorrowedViews(PodState))
    check compiles(checkNoBorrowedViews(ArcState))

    check not compiles(checkNoBorrowedViews(BadDirectText))
    check not compiles(checkNoBorrowedViews(BadDirectBytea))
    check not compiles(checkNoBorrowedViews(BadDirectVector))
    check not compiles(checkNoBorrowedViews(BadDirectJsonb))
    check not compiles(checkNoBorrowedViews(BadDirectPgJsonb))
    check not compiles(checkNoBorrowedViews(BadInSeq))
    check not compiles(checkNoBorrowedViews(BadInOption))
    check not compiles(checkNoBorrowedViews(BadInTuple))
    check not compiles(checkNoBorrowedViews(BadNestedOuter))
    check not compiles(checkNoBorrowedViews(BadInVariant))
    check not compiles(checkNoBorrowedViews(BadInOptionSeqTuple))
    check not compiles(checkNoBorrowedViews(BadRecursiveWithView))
