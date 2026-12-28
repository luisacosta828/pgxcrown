## Layer 5 — Return Wrappers, Multi-Call SRF Generators & Panic Shield.
##
## **Internal module — never exported by `src/pgxcrown.nim`.**
##
## Wraps analyzed routine bodies for every supported PostgreSQL return shape:
## - `wrapScalarReturn`: scalar, `cstring`, `Pg*`, JSONB, composite, and `void` returns.
## - `wrapOptionReturn`: maps `none(T)` to SQL `NULL` and `some(v)` to `Datum`.
## - `wrapSeqReturn`: materializes `seq[T]` into a multi-call SRF with
##   `MemoryContextCallback` cleanup.
## - `wrapIteratorReturn`: wraps closure iterators into streaming multi-call SRFs
##   with a non-capturing `nimcall` factory, context-cloned arguments, and
##   exception-safe cleanup.
## - `buildShieldedBody`: wraps any V1 body in the `checkStackDepth()` +
##   `CatchableError`/`Defect` -> `pgxEreportFull(ERROR, ...)` panic shield.

import std/[macros, strutils]
import ./cache
import ./checks
import ./ast
import ./abi
import ../../datatypes/[datum, basic]
import ../../reports/reports

type
  SrfBoundSyms = object
    fccPtrTy: NimNode
    srfIsFirst: NimNode
    srfFirstInit: NimNode
    srfPerCall: NimNode
    srfRetNext: NimNode
    srfRetNextNull: NimNode
    srfRetDone: NimNode
    memCtxSwitch: NimNode
    memCtxCbTy: NimNode
    memCtxRegCb: NimNode
    palloc0Sym: NimNode

proc bindSrfSyms(): SrfBoundSyms {.compileTime.} =
  ## Binds all internal PostgreSQL SRF and `MemoryContext` symbols once per wrapper
  ## via `bindSym` so generated SRF code requires zero `lowlevel` imports.
  SrfBoundSyms(
    fccPtrTy: bindSym("FuncCallContextPtr"),
    srfIsFirst: bindSym("SRF_IS_FIRSTCALL"),
    srfFirstInit: bindSym("SRF_FIRSTCALL_INIT"),
    srfPerCall: bindSym("SRF_PERCALL_SETUP"),
    srfRetNext: bindSym("SRF_RETURN_NEXT"),
    srfRetNextNull: bindSym("SRF_RETURN_NEXT_NULL"),
    srfRetDone: bindSym("SRF_RETURN_DONE"),
    memCtxSwitch: bindSym("MemoryContextSwitchTo"),
    memCtxCbTy: bindSym("MemoryContextCallback"),
    memCtxRegCb: bindSym("MemoryContextRegisterResetCallback"),
    palloc0Sym: bindSym("palloc0")
  )

proc isAlreadyEncodedDatumCall(retExpr: NimNode): bool {.compileTime.} =
  ## Returns `true` when a user `return` expression already produces a raw `Datum`.
  if retExpr.kind != nnkCall or retExpr.len == 0:
    return false
  let head = retExpr[0].repr
  head.endsWith("GetDatum") or
    head.startsWith("returnPg") or
    head in ["toDatum", "encodeJsonNode", "JsonNodeToDatum", "objectToDatum", "enumToDatum"]

proc wrapScalarReturn*(code: NimNode, retTypeStr: string, isOutputFn: bool = false): NimNode {.compileTime.} =
  ## Rewrites `return` statements in scalar or `void` routines so every exit
  ## yields a properly encoded PostgreSQL `Datum`.
  let datumTy = bindSym("Datum")
  if retTypeStr == "" or retTypeStr == "void":
    let transformed = walkProcBody(code, proc(n: NimNode): NimNode =
      newTree(nnkReturnStmt, newCall(datumTy, newLit(0)))
    )
    result = transformed
    if not hasReturn(transformed):
      result.add newTree(nnkReturnStmt, newCall(datumTy, newLit(0)))
    return result

  let transformed = walkProcBody(code, proc(n: NimNode): NimNode =
    let retExpr = if n[0].kind == nnkEmpty: ident("userResult") else: n[0]
    if isAlreadyEncodedDatumCall(retExpr):
      return n
    newTree(nnkReturnStmt, buildDatumConvExpr(retTypeStr, retExpr, isPgxOutput = isOutputFn))
  )
  result = transformed
  if not hasReturn(transformed):
    result.add newTree(nnkReturnStmt, buildDatumConvExpr(retTypeStr, ident("userResult"), isPgxOutput = isOutputFn))

proc wrapOptionReturn*(code: NimNode, innerTypeStr: string): NimNode {.compileTime.} =
  ## Rewrites `return` statements in `Option[T]` routines so `none(T)` sets
  ## `fcinfo->isnull = true` and `some(v)` returns the encoded `Datum`.
  let datumTy = bindSym("Datum")
  let transformed = walkProcBody(code, proc(n: NimNode): NimNode =
    let optVal = ident("optValTemp")
    let retExpr = if n[0].kind == nnkEmpty: ident("userResult") else: n[0]
    let convCall = buildDatumConvExpr(innerTypeStr, newDotExpr(optVal, ident("get")))
    quote do:
      block:
        let `optVal` = `retExpr`
        if `optVal`.isNone:
          {.emit: "fcinfo->isnull = true;".}
          return `datumTy`(0)
        else:
          return `convCall`
  )
  result = transformed
  if not hasReturn(transformed):
    let optValTempIdent = ident("optValTemp")
    let convCall = buildDatumConvExpr(innerTypeStr, newDotExpr(optValTempIdent, ident("get")))
    result.add quote do:
      block:
        let `optValTempIdent` = userResult
        if `optValTempIdent`.isNone:
          {.emit: "fcinfo->isnull = true;".}
          return `datumTy`(0)
        else:
          return `convCall`

proc wrapSeqReturn*(code: NimNode, retTypeStr: string): NimNode {.compileTime.} =
  ## Wraps a `seq[T]`-returning routine in a PostgreSQL multi-call SRF state
  ## machine with `MemoryContextCallback` cleanup on completion or abort.
  ##
  ## Preserves early `return` semantics via a named `block` + `break` and skips
  ## nested routine definitions (`proc`/`func`/`iterator`/`template`/`macro`)
  ## via `walkProcBody`.
  let elemTypeStr = stripStars(retTypeStr[4 .. ^2])
  let elemTypeNode = parseExpr(elemTypeStr)
  let typeNode = newTree(nnkBracketExpr, ident("seq"), elemTypeNode)
  let seqBodyLabel = genSym(nskLabel, "pgxSeqBody")

  var varDecls = newStmtList()
  var bodyStmts = newStmtList()
  if code.kind == nnkStmtList and code.len > 0 and code[0].kind == nnkVarSection:
    varDecls.add(code[0])
    for i in 1 ..< code.len:
      bodyStmts.add(code[i])
  else:
    varDecls.add(newTree(nnkVarSection, newIdentDefs(
      nnkPragmaExpr.newTree(ident("userResult"), newTree(nnkPragma, ident("used"))),
      typeNode,
      newEmptyNode()
    )))
    bodyStmts.add(code)

  let transformedBody = walkProcBody(bodyStmts, proc(n: NimNode): NimNode =
    if n[0].kind == nnkEmpty:
      newTree(nnkBreakStmt, seqBodyLabel)
    else:
      newStmtList(
        newTree(nnkAsgn, ident("userResult"), rewriteResultIdent(n[0], ident("userResult"))),
        newTree(nnkBreakStmt, seqBodyLabel)
      )
  )
  let srfStateIdent = ident("SrfState")
  let srfCleanupCbIdent = ident("srfCleanupCb")
  let funcctxIdent = ident("funcctx")
  let oldcontextIdent = ident("oldcontext")
  let stateObjIdent = ident("stateObj")
  let resetCbIdent = ident("resetCb")
  let callCntrIdent = ident("callCntr")
  let maxCallsIdent = ident("maxCalls")
  let itemValIdent = ident("itemVal")
  let itemDatumIdent = ident("itemDatum")
  let datumConvCall = buildDatumConvExpr(elemTypeStr, itemValIdent)
  let s = bindSrfSyms()
  let fccPtrTy = s.fccPtrTy
  let srfIsFirst = s.srfIsFirst
  let srfFirstInit = s.srfFirstInit
  let srfPerCall = s.srfPerCall
  let srfRetNext = s.srfRetNext
  let srfRetDone = s.srfRetDone
  let memCtxSwitch = s.memCtxSwitch
  let memCtxCbTy = s.memCtxCbTy
  let memCtxRegCb = s.memCtxRegCb
  let palloc0Sym = s.palloc0Sym

  quote do:
    type `srfStateIdent` = object
      items: `typeNode`
      cleanedUp: bool

    proc `srfCleanupCbIdent`(arg: pointer) {.cdecl.} =
      let st = cast[ptr `srfStateIdent`](arg)
      if st != nil and not st.cleanedUp:
        st.cleanedUp = true
        reset(st.items)

    var `funcctxIdent` {.importc: "funcctx", nodecl.}: `fccPtrTy`
    if `srfIsFirst`():
      var `oldcontextIdent` {.importc: "oldcontext", nodecl.}: pointer
      `funcctxIdent` = `srfFirstInit`()
      `oldcontextIdent` = `memCtxSwitch`(`funcctxIdent`.multi_call_memory_ctx)
      try:
        `varDecls`
        block `seqBodyLabel`:
          `transformedBody`
        let `stateObjIdent` = cast[ptr `srfStateIdent`](`palloc0Sym`(csize_t(sizeof(`srfStateIdent`))))
        `stateObjIdent`.items = move(userResult)
        `stateObjIdent`.cleanedUp = false
        let `resetCbIdent` = cast[ptr `memCtxCbTy`](`palloc0Sym`(csize_t(sizeof(`memCtxCbTy`))))
        `resetCbIdent`.cbFunc = `srfCleanupCbIdent`
        `resetCbIdent`.arg = `stateObjIdent`
        `memCtxRegCb`(`funcctxIdent`.multi_call_memory_ctx, `resetCbIdent`)
        `funcctxIdent`.user_fctx = `stateObjIdent`
        `funcctxIdent`.max_calls = cast[uint64](`stateObjIdent`.items.len)
      finally:
        discard `memCtxSwitch`(`oldcontextIdent`)

    `funcctxIdent` = `srfPerCall`()
    let `callCntrIdent` = `funcctxIdent`.call_cntr
    let `maxCallsIdent` = `funcctxIdent`.max_calls
    let `stateObjIdent` = cast[ptr `srfStateIdent`](`funcctxIdent`.user_fctx)
    if `callCntrIdent` < `maxCallsIdent` and `stateObjIdent` != nil:
      var `itemValIdent` = `stateObjIdent`.items[`callCntrIdent`]
      let `itemDatumIdent` = `datumConvCall`
      reset(`itemValIdent`)
      `srfRetNext`(`funcctxIdent`, `itemDatumIdent`)
    else:
      if `stateObjIdent` != nil and not `stateObjIdent`.cleanedUp:
        `stateObjIdent`.cleanedUp = true
        reset(`stateObjIdent`.items)
      `srfRetDone`(`funcctxIdent`)

proc wrapIteratorReturn*(iterBody: NimNode, fn: NimNode, flags: RoutinePragmaFlags): NimNode {.compileTime.} =
  ## Wraps a closure `iterator` SRF using a non-capturing `nimcall` factory so
  ## closure environments allocate inside `multi_call_memory_ctx`, with
  ## context-cloned arguments, `checkStackDepth()`, and exception-safe cleanup.
  if fn.params.len == 0 or fn.params[0].kind == nnkEmpty:
    error("Exported PG iterator SRF must specify a yield return type", fn)

  let idx = currentFnIdx()
  let yieldRetType = fn.params[0]
  let isOptYield = yieldRetType.kind == nnkBracketExpr and yieldRetType[0].repr == "Option"
  let elemTypeStr = stripStars((if isOptYield: yieldRetType[1] else: yieldRetType).repr)
  let iterPragmas = buildEffectPragmas([ident("closure")], flags)
  let iterTyNode = newTree(
    nnkIteratorTy,
    newTree(nnkFormalParams, yieldRetType.copyNimTree()),
    iterPragmas
  )
  let iterTypeIdent = ident("SrfIterFn_" & $idx)
  let srfStateIdent = ident("SrfIterState_" & $idx)
  let srfCleanupCbIdent = ident("srfIterCleanupCb_" & $idx)
  let srfMakeIterIdent = ident("srfMakeIter_" & $idx)
  let funcctxIdent = ident("funcctx")
  let oldcontextIdent = ident("oldcontext")
  let stateObjIdent = ident("stateObj")
  let resetCbIdent = ident("resetCb")
  let userIterIdent = ident("userIter")
  let stepValIdent = ident("stepVal")
  let isDoneIdent = ident("isDone")
  let stepOldCtxIdent = ident("stepOldCtx")
  let stepErrIdent = ident("stepErr")
  let stepDefIdent = ident("stepDef")
  let itemDatumIdent = ident("itemDatum")

  var firstCallParams = newNimNode(nnkVarSection)
  buildParamDecls(fn, firstCallParams, cloneInCtx = true, addUserResult = false, flags = flags)

  let iterBodyWithGuard = newStmtList(newCall(bindSym("checkStackDepth")), iterBody)
  let anonIterExpr = newTree(
    nnkIteratorDef,
    newEmptyNode(), newEmptyNode(), newEmptyNode(),
    newTree(nnkFormalParams, yieldRetType.copyNimTree()),
    iterPragmas.copyNimTree(),
    newEmptyNode(),
    iterBodyWithGuard
  )

  var makeIterFormalParams = newNimNode(nnkFormalParams)
  makeIterFormalParams.add(iterTypeIdent)
  var makeIterArgs: seq[NimNode] = @[]
  for vd in firstCallParams:
    if vd.kind == nnkIdentDefs and vd.len >= 3:
      let pIdent = vd[0].copyNimTree()
      let pTy = vd[1].copyNimTree()
      makeIterFormalParams.add(newIdentDefs(pIdent, pTy, newEmptyNode()))
      makeIterArgs.add(newCall(ident("move"), pIdent.copyNimTree()))

  let makeIterDef = newTree(
    nnkProcDef, srfMakeIterIdent, newEmptyNode(), newEmptyNode(),
    makeIterFormalParams, buildEffectPragmas([ident("nimcall")], flags),
    newEmptyNode(), newStmtList(newTree(nnkReturnStmt, anonIterExpr))
  )
  let makeIterCall = newCall(srfMakeIterIdent, makeIterArgs)
  let s = bindSrfSyms()
  let fccPtrTy = s.fccPtrTy
  let srfIsFirst = s.srfIsFirst
  let srfFirstInit = s.srfFirstInit
  let srfPerCall = s.srfPerCall
  let srfRetNext = s.srfRetNext
  let srfRetNextNull = s.srfRetNextNull
  let srfRetDone = s.srfRetDone
  let memCtxSwitch = s.memCtxSwitch
  let memCtxCbTy = s.memCtxCbTy
  let memCtxRegCb = s.memCtxRegCb
  let palloc0Sym = s.palloc0Sym

  var firstCallSetup = newStmtList()
  if firstCallParams.len > 0:
    firstCallSetup.add(firstCallParams)
  firstCallSetup.add quote do:
    var `userIterIdent`: `iterTypeIdent` = `makeIterCall`
    let `stateObjIdent` = cast[ptr `srfStateIdent`](`palloc0Sym`(csize_t(sizeof(`srfStateIdent`))))
    `stateObjIdent`.iter = move(`userIterIdent`)
    `stateObjIdent`.cleanedUp = false
    `stateObjIdent`.inStep = false
    let `resetCbIdent` = cast[ptr `memCtxCbTy`](`palloc0Sym`(csize_t(sizeof(`memCtxCbTy`))))
    `resetCbIdent`.cbFunc = `srfCleanupCbIdent`
    `resetCbIdent`.arg = `stateObjIdent`
    `memCtxRegCb`(`funcctxIdent`.multi_call_memory_ctx, `resetCbIdent`)
    `funcctxIdent`.user_fctx = `stateObjIdent`

  let datumEmitBranch =
    if isOptYield:
      let optDatum = buildDatumConvExpr(elemTypeStr, newDotExpr(stepValIdent, ident("get")))
      quote do:
        if `stepValIdent`.isNone:
          reset(`stepValIdent`)
          `srfRetNextNull`(`funcctxIdent`)
        else:
          let `itemDatumIdent` = `optDatum`
          reset(`stepValIdent`)
          `srfRetNext`(`funcctxIdent`, `itemDatumIdent`)
    else:
      let scalarDatum = buildDatumConvExpr(elemTypeStr, stepValIdent)
      quote do:
        let `itemDatumIdent` = `scalarDatum`
        reset(`stepValIdent`)
        `srfRetNext`(`funcctxIdent`, `itemDatumIdent`)

  quote do:
    type
      `iterTypeIdent` = `iterTyNode`
      `srfStateIdent` = object
        iter: `iterTypeIdent`
        cleanedUp: bool
        inStep: bool

    proc `srfCleanupCbIdent`(arg: pointer) {.cdecl.} =
      let st = cast[ptr `srfStateIdent`](arg)
      if st != nil and not st.cleanedUp:
        st.cleanedUp = true
        if not st.inStep:
          reset(st.iter)

    `makeIterDef`

    var `funcctxIdent` {.importc: "funcctx", nodecl.}: `fccPtrTy`
    if `srfIsFirst`():
      var `oldcontextIdent` {.importc: "oldcontext", nodecl.}: pointer
      `funcctxIdent` = `srfFirstInit`()
      `oldcontextIdent` = `memCtxSwitch`(`funcctxIdent`.multi_call_memory_ctx)
      try:
        `firstCallSetup`
      finally:
        discard `memCtxSwitch`(`oldcontextIdent`)

    `funcctxIdent` = `srfPerCall`()
    let `stateObjIdent` = cast[ptr `srfStateIdent`](`funcctxIdent`.user_fctx)
    if `stateObjIdent` == nil or `stateObjIdent`.cleanedUp or `stateObjIdent`.iter == nil:
      `srfRetDone`(`funcctxIdent`)

    var `stepValIdent`: `yieldRetType`
    var `isDoneIdent` = false
    let `stepOldCtxIdent` = `memCtxSwitch`(`funcctxIdent`.multi_call_memory_ctx)
    `stateObjIdent`.inStep = true
    try:
      `stepValIdent` = `stateObjIdent`.iter()
      `isDoneIdent` = finished(`stateObjIdent`.iter)
    except CatchableError as `stepErrIdent`:
      `stateObjIdent`.inStep = false
      discard `memCtxSwitch`(`stepOldCtxIdent`)
      if not `stateObjIdent`.cleanedUp:
        `stateObjIdent`.cleanedUp = true
        reset(`stateObjIdent`.iter)
      reset(`stepValIdent`)
      raise `stepErrIdent`
    except Defect as `stepDefIdent`:
      `stateObjIdent`.inStep = false
      discard `memCtxSwitch`(`stepOldCtxIdent`)
      if not `stateObjIdent`.cleanedUp:
        `stateObjIdent`.cleanedUp = true
        reset(`stateObjIdent`.iter)
      reset(`stepValIdent`)
      raise `stepDefIdent`
    `stateObjIdent`.inStep = false
    discard `memCtxSwitch`(`stepOldCtxIdent`)

    if `isDoneIdent`:
      if not `stateObjIdent`.cleanedUp:
        `stateObjIdent`.cleanedUp = true
        reset(`stateObjIdent`.iter)
      reset(`stepValIdent`)
      `srfRetDone`(`funcctxIdent`)
    else:
      `datumEmitBranch`

proc buildShieldedBody*(scopedBody: NimNode): NimNode {.compileTime.} =
  ## Wraps `scopedBody` in the Pgxcrown V1 panic shield: checks stack depth,
  ## captures any Nim `Defect` or `CatchableError` safely (allowing ARC/ORC
  ## destructors to finish unwinding), and raises PostgreSQL `ERROR` afterwards.
  let pendingErrIdent = ident("pgxPendingErr")
  let errCodeIdent = ident("pgxErrCode")
  let errMsgIdent = ident("pgxErrMsg")
  let errDetailIdent = ident("pgxErrDetail")
  let errHintIdent = ident("pgxErrHint")
  let eIdent = ident("e")
  let checkStackSym = bindSym("checkStackDepth")
  let prepDefSym = bindSym("prepareNimDefect")
  let prepErrSym = bindSym("prepareNimError")
  let ereportSym = bindSym("pgxEreportFull")
  let errorLevelSym = bindSym("ERROR")
  quote do:
    var `pendingErrIdent` = false
    var `errCodeIdent`: cint = 0
    var `errMsgIdent`: cstring = nil
    var `errDetailIdent`: cstring = nil
    var `errHintIdent`: cstring = nil
    try:
      `checkStackSym`()
      `scopedBody`
    except Defect as `eIdent`:
      `prepDefSym`(`eIdent`, `errCodeIdent`, `errMsgIdent`, `errDetailIdent`, `errHintIdent`)
      `pendingErrIdent` = true
    except CatchableError as `eIdent`:
      `prepErrSym`(`eIdent`, `errCodeIdent`, `errMsgIdent`, `errDetailIdent`, `errHintIdent`)
      `pendingErrIdent` = true
    if `pendingErrIdent`:
      `ereportSym`(`errorLevelSym`, `errCodeIdent`, `errMsgIdent`, `errDetailIdent`, `errHintIdent`)
