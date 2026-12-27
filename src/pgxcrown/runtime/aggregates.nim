## Runtime support for **Pgxcrown** Custom Aggregates v1.
##
## Supports both:
## - Defunctionalized `object` state aggregates (`STYPE = internal`), managed in
##   PostgreSQL's aggregate `MemoryContext` (`aggcontext`) with deterministic
##   ARC cleanup via `MemoryContextRegisterResetCallback`.
## - `distinct Scalar` aggregates using a direct SQL scalar/varlena `STYPE`.
##
## User-defined hooks (`init`, `onEmpty`, `serialize`, `deserialize`) are
## resolved via Nim `mixin` rules with safe defaults where applicable.

import std/[macros, sets, strutils, typetraits]
import ../private/pg_abi
import ../datatypes/bytea
import ../reports/reports

type
  AggFinalfuncModify* = enum
    ## PostgreSQL `FINALFUNC_MODIFY` attribute for custom aggregates.
    afmReadOnly
    afmShareable
    afmReadWrite

  AggStateWrapper*[S] = object
    ## Heap wrapper stored inside `aggcontext` for `STYPE = internal` aggregates.
    ## Embeds the `MemoryContextCallback` node in the same allocation so no
    ## separate callback allocation or `pfree` is ever needed.
    state*: S
    cb*: MemoryContextCallback
    cleanedUp*: bool
    inStep*: bool

proc requireAggContext*(fcinfo: pointer): pointer =
  ## Verifies that `fcinfo` is executing inside an aggregate or window context
  ## and returns the long-lived `aggcontext`.
  ## Raises `PgError` with SQLSTATE `"0A000"` (`ERRCODE_FEATURE_NOT_SUPPORTED`)
  ## if invoked outside an aggregate/window call context.
  var aggctx: pointer = nil
  if pgx_agg_check_ctx(fcinfo, addr aggctx) == 0 or aggctx == nil:
    raisePgError("0A000", "aggregate function called in non-aggregate context")
  result = aggctx

proc aggCleanupCb*[S](arg: pointer) {.cdecl, gcsafe.} =
  ## `MemoryContext` reset callback registered for each `AggStateWrapper[S]`.
  ##
  ## Safe and idempotent:
  ## - Guards against nil pointers, repeated invocations (`cleanedUp`), and
  ##   re-entrant execution inside an active step (`inStep`).
  ## - Calls `reset(st.state)` to trigger Nim ARC `=destroy` hooks on owned
  ##   fields without calling `pfree(st)` (PostgreSQL is already resetting or
  ##   deleting `aggcontext`).
  if arg == nil:
    return
  let st = cast[ptr AggStateWrapper[S]](arg)
  if st != nil and not st.cleanedUp and not st.inStep:
    st.cleanedUp = true
    reset(st.state)

proc allocAggState*[S](aggctx: pointer): ptr AggStateWrapper[S] =
  ## Allocates a zero-initialized `AggStateWrapper[S]` in `aggctx` and registers
  ## `aggCleanupCb[S]` via `MemoryContextRegisterResetCallback`.
  if aggctx == nil:
    raisePgError(ERRCODE_INTERNAL_ERROR, "allocAggState called with nil aggregate MemoryContext")
  let raw = pgx_alloc_zero_in_ctx(aggctx, csize_t(sizeof(AggStateWrapper[S])))
  if raw == nil:
    raisePgError(ERRCODE_OUT_OF_MEMORY, "failed to allocate aggregate state in aggregate MemoryContext")
  let st = cast[ptr AggStateWrapper[S]](raw)
  st.cleanedUp = false
  st.inStep = false
  st.cb.cbFunc = aggCleanupCb[S]
  st.cb.arg = raw
  st.cb.next = nil
  MemoryContextRegisterResetCallback(aggctx, addr st.cb)
  result = st

proc aggSwitchCtx*(ctx: pointer): pointer {.inline.} =
  ## Switches `CurrentMemoryContext` to `ctx` and returns the previous context.
  MemoryContextSwitchTo(ctx)

proc pgAggInit*[S](_: typedesc[S]): S =
  ## Initializes aggregate state using user-defined `init(_: typedesc[S]): S`
  ## if available in scope, otherwise falls back to `default(S)`.
  mixin init
  when compiles(init(S)):
    result = init(S)
  else:
    result = default(S)

proc pgAggOnEmpty*[S](_: typedesc[S]): auto =
  ## Computes the result for an empty aggregate group using user-defined
  ## `onEmpty(_: typedesc[S])`.
  mixin onEmpty
  when compiles(onEmpty(S)):
    onEmpty(S)
  else:
    {.error: "Aggregate state type `" & $S & "` requires an `onEmpty(_: typedesc[" & $S & "])` proc".}

proc pgAggSerialize*[S](s: S): PgBytea =
  ## Serializes aggregate state to `PgBytea` using user-defined
  ## `serialize(s: S): PgBytea` if available, else raw POD bytes when
  ## `supportsCopyMem(S)` holds.
  mixin serialize
  when compiles(serialize(s)):
    result = serialize(s)
  elif supportsCopyMem(S):
    when sizeof(S) > 0:
      var buf = newSeq[byte](sizeof(S))
      copyMem(addr buf[0], unsafeAddr s, sizeof(S))
      result = toPgBytea(buf)
    else:
      result = initPgBytea()
  else:
    {.error: "Aggregate state type `" & $S & "` requires a custom `serialize(s: " & $S & "): PgBytea` proc (state is not POD/copyMem-safe)".}

proc pgAggDeserialize*[S](buf: PgBytea, s: var S) =
  ## Deserializes aggregate state from `PgBytea` using user-defined
  ## `deserialize(buf: PgBytea, s: var S)` if available, else raw POD bytes
  ## when `supportsCopyMem(S)` holds (with exact `sizeof(S)` validation).
  mixin deserialize
  when compiles(deserialize(buf, s)):
    deserialize(buf, s)
  elif supportsCopyMem(S):
    if buf.len != sizeof(S):
      raisePgError(ERRCODE_DATA_EXCEPTION,
        "Invalid serialized aggregate state length for " & $S &
        ": expected " & $sizeof(S) & " bytes, got " & $buf.len)
    when sizeof(S) > 0:
      copyMem(addr s, unsafeAddr pgxByteaReadBuf(buf)[0], sizeof(S))
  else:
    {.error: "Aggregate state type `" & $S & "` requires a custom `deserialize(buf: PgBytea, s: var " & $S & ")` proc (state is not POD/copyMem-safe)".}

proc isBorrowedViewSym(sym: NimNode): bool {.compileTime.} =
  if sym.kind != nnkSym:
    return false
  let name = sym.strVal
  if name notin ["PgText", "PgBytea", "PgVector", "JsonbView", "PgJsonb"]:
    return false
  let decl = sym.getImpl
  let fname = (if decl.kind != nnkEmpty: decl.lineInfoObj.filename
               else: sym.lineInfoObj.filename).replace('\\', '/')
  if (name == "PgText" and fname.endsWith("datatypes/strings.nim")) or
     (name == "PgBytea" and fname.endsWith("datatypes/bytea.nim")) or
     (name == "PgVector" and fname.endsWith("datatypes/vector.nim")) or
     (name in ["JsonbView", "PgJsonb"] and fname.endsWith("datatypes/jsonb.nim")):
    return true
  return false

proc unwrapTypeDesc(n: NimNode): NimNode {.compileTime.} =
  if n.kind == nnkBracketExpr and n.len == 2 and n[0].kind == nnkSym and n[0].strVal == "typeDesc":
    return n[1]
  if n.kind == nnkBracketExpr and n.len == 2 and n[0].kind == nnkIdent and n[0].strVal == "typedesc":
    return n[1]
  return n

proc inspectNoBorrowedViews(node: NimNode, rootName: string, path: string,
                            visited: var HashSet[string]) {.compileTime.} =
  if node.kind == nnkEmpty or node.kind == nnkNilLit:
    return

  case node.kind
  of nnkSym:
    if isBorrowedViewSym(node):
      error("Aggregate state type `" & rootName & "` cannot contain borrowed PostgreSQL view `" &
            node.strVal & "` at `" & path & "`; store owned ARC types instead", node)
    let key = node.signatureHash
    if key in visited:
      return
    visited.incl(key)
    let impl = node.getTypeImpl
    if impl.kind != nnkEmpty and impl != node:
      inspectNoBorrowedViews(impl, rootName, path, visited)

  of nnkBracketExpr:
    if node.len >= 1:
      let head = node[0]
      if head.kind == nnkSym and isBorrowedViewSym(head):
        error("Aggregate state type `" & rootName & "` cannot contain borrowed PostgreSQL view `" &
              node.repr & "` at `" & path & "`; store owned ARC types instead", node)
      if head.kind == nnkSym and head.strVal == "typeDesc" and node.len == 2:
        inspectNoBorrowedViews(node[1], rootName, path, visited)
        return
      let headName = head.repr
      if headName in ["seq", "Option", "array", "openArray", "set", "Table", "OrderedTable",
                      "HashSet", "OrderedSet", "ref", "ptr"]:
        for i in 1 ..< node.len:
          inspectNoBorrowedViews(node[i], rootName, path & "[" & node[i].repr & "]", visited)
        return
      let impl = node.getTypeImpl
      if impl.kind != nnkEmpty and impl != node:
        let key = node.signatureHash
        if key notin visited:
          visited.incl(key)
          inspectNoBorrowedViews(impl, rootName, path, visited)
      else:
        for i in 1 ..< node.len:
          inspectNoBorrowedViews(node[i], rootName, path & "[" & node[i].repr & "]", visited)

  of nnkObjectTy:
    # node[1]: nnkOfInherit (optional), node[2]: nnkRecList
    if node.len >= 2 and node[1].kind == nnkOfInherit:
      for i in 0 ..< node[1].len:
        inspectNoBorrowedViews(node[1][i], rootName, path & ".base", visited)
    if node.len >= 3 and node[2].kind != nnkEmpty:
      inspectNoBorrowedViews(node[2], rootName, path, visited)

  of nnkRecList:
    for child in node:
      inspectNoBorrowedViews(child, rootName, path, visited)

  of nnkRecCase:
    if node.len >= 1:
      inspectNoBorrowedViews(node[0], rootName, path, visited)
    for i in 1 ..< node.len:
      let branch = node[i]
      if branch.kind == nnkOfBranch and branch.len >= 2:
        inspectNoBorrowedViews(branch[^1], rootName, path, visited)
      elif branch.kind == nnkElse and branch.len >= 1:
        inspectNoBorrowedViews(branch[0], rootName, path, visited)

  of nnkIdentDefs:
    if node.len >= 3:
      let fieldType = node[^2]
      for i in 0 ..< node.len - 2:
        let fieldName = if node[i].kind == nnkPostfix: node[i][1].repr else: node[i].repr
        let nextPath = if path.len > 0: path & "." & fieldName else: fieldName
        inspectNoBorrowedViews(fieldType, rootName, nextPath, visited)

  of nnkTupleTy:
    for child in node:
      inspectNoBorrowedViews(child, rootName, path, visited)

  of nnkTupleConstr:
    for i in 0 ..< node.len:
      inspectNoBorrowedViews(node[i], rootName, path & "[" & $i & "]", visited)

  of nnkRefTy, nnkPtrTy, nnkVarTy, nnkDistinctTy:
    if node.len >= 1:
      inspectNoBorrowedViews(node[0], rootName, path, visited)

  of nnkTypeDef:
    if node.len >= 3:
      inspectNoBorrowedViews(node[2], rootName, path, visited)

  else:
    discard

macro checkNoBorrowedViewsImpl(T: typedesc): untyped =
  let target = unwrapTypeDesc(T.getTypeInst)
  let rootName = target.repr
  var visited = initHashSet[string]()
  inspectNoBorrowedViews(target, rootName, rootName, visited)
  result = newEmptyNode()

proc checkNoBorrowedViews*[S](_: typedesc[S]) {.inline.} =
  ## Compile-time recursive check rejecting borrowed PostgreSQL zero-copy views
  ## (`PgText`, `PgBytea`, `PgVector`, `JsonbView` / `PgJsonb`) anywhere inside
  ## aggregate state type `S` (including nested `object`, `tuple`, `seq`,
  ## `Option`, `array`, `ref`/`ptr`, and `distinct` fields).
  checkNoBorrowedViewsImpl(S)
