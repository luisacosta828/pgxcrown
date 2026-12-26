## Public Macro Facade for Exporting Native PostgreSQL Routines and Types.
##
## Exposes **only** the three entry-point macros consumed by extensions and
## `pgxcrown/pgx`:
## - `pgx`: registers PostgreSQL enum/distinct types or wraps a routine/iterator.
## - `pgxWithSym`: wraps a routine under an explicit C symbol name.
## - `pgxOverloadSym`: wraps an overloaded routine under an explicit C symbol name.
##
## ## Internal Layered Architecture (under `src/pgxcrown/private/`)
## - `macro_cache`: compile-time `CacheTable` registry & monotonic index counter.
## - `macro_checks`: security pragma guards, volatility parsing, return analysis.
## - `macro_ast`: AST rewriting (`result`, `echo`, stack guards) & return walkers.
## - `macro_abi`: `bindSym` C-ABI bridge, parameter fetching, `codec`-delegated
##   Datum marshaling, and `DirectFunctionCall` stubs.
## - `macro_returns`: scalar, `Option[T]`, `seq[T]` SRF, iterator SRF, and
##   panic-shield wrappers.
##
## ## Symbol Hygiene Note
## Every framework and C-ABI symbol is bound via `bindSym` inside the private
## layers. The sole intentionally unbound pragma is `pgv1`, which is declared
## in the extension's root module by `PG_MODULE_MAGIC()`.

import std/[macros, strutils]
import ./datatypes/datum
import ./reports/reports
import ./private/[macro_cache, macro_checks, macro_ast, macro_abi, macro_returns]

proc analyzeFnBody(fn: NimNode): NimNode {.compileTime.} =
  ## Unpacks PostgreSQL arguments into local variables and rewrites `fn.body`
  ## using the Layer 3 AST analyzer.
  result = newTree(nnkStmtList)
  var varSection = newNimNode(nnkVarSection)
  buildParamDecls(fn, varSection, cloneInCtx = false, addUserResult = true)
  result.add varSection
  for item in fn.body:
    result.add analyzeNode(item)

proc generatePgxWrapper(
  fn: NimNode,
  customCSym: string = "",
  isOverloadedHint: bool = false
): NimNode {.compileTime.} =
  ## Generates the PostgreSQL V1 entrypoint (`pgx_*`), panic-shielded inner
  ## implementation (`pgxImpl_*`), and (for scalar non-send/receive routines)
  ## the exported typed `DirectFunctionCall` Nim stub.
  checkSecurityPragmas(fn)
  let fnBaseName = stripStars(fn.name.repr)
  let cSym = if customCSym.len > 0: customCSym else: "pgx_" & fnBaseName
  let retTypeStrCheck =
    if fn.params.len > 0 and fn.params[0].kind != nnkEmpty: fn.params[0].repr
    else: ""
  let isSrf = (fn.kind == nnkIteratorDef) or retTypeStrCheck.startsWith("seq[")
  let flags = parseRoutinePragmas(fn)
  registerRoutine(fn, fnBaseName, cSym, isSrf, isOverloadedHint)

  let datumTy = bindSym("Datum")
  let runGuardedSym = bindSym("pgxRunV1Guarded")
  let pgxProc = newProc(ident(cSym), proc_type = nnkProcDef)
  pgxProc.params[0] = datumTy

  # `pgv1` MUST stay an unbound `ident` because it is defined in the user
  # extension module by `PG_MODULE_MAGIC()`.
  var trustedPragma = buildEffectPragmas(
    [ident("pgv1"), ident("trusted"), newColonExpr(ident("stackTrace"), ident("off"))],
    flags
  )
  # Remove the extra `tags` added by `buildEffectPragmas` on the outer V1 shim
  # to match the historical trusted V1 wrapper signature.
  if flags.isImmutable or flags.isStable:
    var pruned = newNimNode(nnkPragma)
    for p in trustedPragma:
      if not (p.kind == nnkExprColonExpr and p[0].repr == "tags"):
        pruned.add p
    trustedPragma = pruned
  pgxProc.pragma = trustedPragma

  let rbody =
    if fn.kind == nnkIteratorDef:
      var iterStmts = newStmtList()
      for item in fn.body:
        iterStmts.add analyzeNode(item, rewriteResult = false)
      wrapIteratorReturn(iterStmts, fn, flags)
    else:
      var analyzed = analyzeFnBody(fn)
      let retTypeStr = if fn.params[0].kind != nnkEmpty: fn.params[0].repr else: ""
      let isOptionReturn = fn.params[0].kind == nnkBracketExpr and fn.params[0][0].repr == "Option"
      let isSeqReturn = retTypeStr.startsWith("seq[")
      let hasRetType = fn.params[0].kind != nnkEmpty and stripStars(retTypeStr).toLowerAscii != "void"
      finalizeImplicitReturn(analyzed, hasRetType)
      if isSeqReturn:
        wrapSeqReturn(analyzed, retTypeStr)
      elif isOptionReturn:
        wrapOptionReturn(analyzed, fn.params[0][1].repr)
      else:
        wrapScalarReturn(analyzed, retTypeStr, flags.isOutputFn)

  let shieldedBody = buildShieldedBody(newTree(nnkBlockStmt, newEmptyNode(), rbody))
  let innerProcIdent = ident("pgxImpl_" & fnBaseName & "_" & $currentFnIdx())
  var innerPragma = buildEffectPragmas(
    [ident("nimcall"), newColonExpr(ident("codegenDecl"), newLit("static $# $#(PG_FUNCTION_ARGS)"))],
    flags
  )
  var innerProc = copyNimTree(pgxProc)
  innerProc[0] = innerProcIdent
  innerProc.pragma = innerPragma
  innerProc.body = shieldedBody

  pgxProc.body = quote do:
    return `runGuardedSym`(Datum, `innerProcIdent`)

  if not isSrf and not flags.isReceiveFn and not flags.isSendFn:
    let (stubFwd, stubImpl) = buildDirectCallWrapper(fn, fnBaseName, cSym, flags)
    when defined(pgxDebug):
      echo stubFwd.repr
      echo innerProc.repr
      echo pgxProc.repr
      echo stubImpl.repr
    result = newStmtList(stubFwd, innerProc, pgxProc, stubImpl)
  else:
    when defined(pgxDebug):
      echo innerProc.repr
      echo pgxProc.repr
    result = newStmtList(innerProc, pgxProc)
  advanceFnIdx()

macro pgxWithSym*(customSym: static[string], fn: untyped): untyped =
  ## Wraps a PostgreSQL routine or iterator using explicit C symbol `customSym`.
  ## Type definitions are returned unchanged.
  if fn.kind != nnkTypeDef:
    generatePgxWrapper(fn, customSym, isOverloadedHint = false)
  else:
    fn

macro pgxOverloadSym*(customSym: static[string], fn: untyped): untyped =
  ## Wraps an overloaded PostgreSQL routine using explicit C symbol `customSym`,
  ## recording it in the overload cache table. Type definitions pass through.
  if fn.kind != nnkTypeDef:
    generatePgxWrapper(fn, customSym, isOverloadedHint = true)
  else:
    fn

macro pgx*(fn: untyped): untyped =
  ## Registers a PostgreSQL `enum` or `distinct` type definition, passes through
  ## `object`/`tuple` type definitions, or wraps a routine/iterator as a V1 UDF.
  if fn.kind != nnkTypeDef:
    generatePgxWrapper(fn)
  else:
    case fn[2].kind
    of nnkEnumTy:
      registerEnum(fn)
      fn
    of nnkDistinctTy:
      registerDistinct(fn)
      fn
    of nnkTupleConstr, nnkObjectTy:
      fn
    else:
      newEmptyNode()
