## Public Macro Facade for Exporting Native PostgreSQL Routines and Types.
##
## Exposes the entry-point macros consumed by extensions and `pgxcrown/pgx`:
## - `pgx`: registers PostgreSQL enum/distinct types or wraps a routine/iterator.
## - `pgxWithSym`: wraps a routine under an explicit C symbol name.
## - `pgxOverloadSym`: wraps an overloaded routine under an explicit C symbol name.
## - `pgxBindAggregate`: binds Custom Aggregate v1 support entrypoints.
##
## ## Internal Layered Architecture (under `src/pgxcrown/private/macros/`)
## - `cache`: compile-time `CacheTable` registry & monotonic index counter.
## - `checks`: security pragma guards, volatility parsing, return analysis.
## - `ast`: AST rewriting (`result`, `echo`, stack guards) & return walkers.
## - `abi`: `bindSym` C-ABI bridge, parameter fetching, `codec`-delegated
##   Datum marshaling, and native `buildPureNimProc` preservation.
## - `returns`: scalar, `Option[T]`, `seq[T]` SRF, iterator SRF, and
##   panic-shield wrappers.
##
## ## Symbol Hygiene Note
## Every framework and C-ABI symbol is bound via `bindSym` inside the private
## layers. The sole intentionally unbound pragma is `pgv1`, which is declared
## in the extension's root module by `PG_MODULE_MAGIC()`.

import std/[macros, strutils]
import ./datatypes/datum
import ./reports/reports
import ./private/macros/[cache, checks, ast, abi, returns, agg_codegen]

proc analyzeFnBody(fn: NimNode, flags: RoutinePragmaFlags = default(RoutinePragmaFlags)): NimNode {.compileTime.} =
  ## Unpacks PostgreSQL arguments into local variables and rewrites `fn.body`
  ## using the Layer 3 AST analyzer.
  result = newTree(nnkStmtList)
  var varSection = newNimNode(nnkVarSection)
  buildParamDecls(fn, varSection, cloneInCtx = false, addUserResult = true, flags = flags)
  result.add varSection
  for item in fn.body:
    result.add analyzeNode(item)

proc generatePgxWrapper(
  fn: NimNode,
  customCSym: string = "",
  isOverloadedHint: bool = false
): NimNode {.compileTime.} =
  ## Generates the PostgreSQL V1 entrypoint (`pgx_*`) and panic-shielded inner
  ## adapter (`pgxImpl_*`). For modern scalar/`Option[T]`/`void`/`pgxInput`/`pgxOutput`
  ## UDFs, keeps the user's native Nim proc intact (`buildPureNimProc`) so inter-UDF
  ## calls run directly without `DirectFunctionCall` double-boxing and preserve
  ## `try/except`, `finally`, and ARC destructors across UDF boundaries.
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

  let useLegacyInline = isSrf or flags.isReceiveFn or flags.isSendFn or usesLowlevelFcinfo(fn.body)
  let innerProcIdent = ident("pgxImpl_" & fnBaseName & "_" & $currentFnIdx())
  var innerPragma = buildEffectPragmas(
    [ident("nimcall"), newColonExpr(ident("codegenDecl"), newLit("static $# $#(PG_FUNCTION_ARGS)"))],
    flags
  )
  var innerProc = copyNimTree(pgxProc)
  innerProc[0] = innerProcIdent
  innerProc.pragma = innerPragma

  pgxProc.body = quote do:
    return `runGuardedSym`(Datum, `innerProcIdent`)

  if not useLegacyInline:
    let pureProc = buildPureNimProc(fn, flags, analyzeNode)
    let retTypeNode = if fn.params.len > 0: fn.params[0] else: newEmptyNode()
    let retTypeStr = if retTypeNode.kind != nnkEmpty: stripStars(retTypeNode.repr) else: ""
    let isVoid = retTypeStr.len == 0 or retTypeStr.toLowerAscii() == "void"
    let isOptionReturn = retTypeNode.kind == nnkBracketExpr and retTypeNode[0].repr == "Option"

    var adapterBody = newStmtList()
    var varSection = newNimNode(nnkVarSection)
    let argSyms = buildAdapterParamDecls(fn, varSection, flags)
    if varSection.len > 0:
      adapterBody.add(varSection)
    let directCall = newCall(ident(fnBaseName), argSyms)
    if isVoid:
      adapterBody.add(directCall)
      adapterBody.add(newTree(nnkReturnStmt, newCall(datumTy, newLit(0))))
    elif isOptionReturn:
      let optInnerStr = stripStars(retTypeNode[1].repr)
      let optValSym = genSym(nskLet, "pgxOptRet")
      let convSome = buildDatumConvExpr(optInnerStr, newDotExpr(optValSym, ident("get")))
      adapterBody.add quote do:
        let `optValSym` = `directCall`
        if `optValSym`.isNone:
          {.emit: "fcinfo->isnull = true;".}
          return `datumTy`(0)
        else:
          return `convSome`
    else:
      let retValSym = genSym(nskLet, "pgxRetVal")
      let convRet = buildDatumConvExpr(retTypeStr, retValSym, isPgxOutput = flags.isOutputFn)
      adapterBody.add quote do:
        let `retValSym` = `directCall`
        return `convRet`

    innerProc.body = buildShieldedBody(newTree(nnkBlockStmt, newEmptyNode(), adapterBody))
    when defined(pgxDebug):
      echo pureProc.repr
      echo innerProc.repr
      echo pgxProc.repr
    result = newStmtList(pureProc, innerProc, pgxProc)
  else:
    let rbody =
      if fn.kind == nnkIteratorDef:
        var iterStmts = newStmtList()
        for item in fn.body:
          iterStmts.add analyzeNode(item, rewriteResult = false)
        wrapIteratorReturn(iterStmts, fn, flags)
      else:
        var analyzed = analyzeFnBody(fn, flags)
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

    innerProc.body = buildShieldedBody(newTree(nnkBlockStmt, newEmptyNode(), rbody))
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

macro pgxBindAggregate*(
  stateType: typedesc,
  sfuncSym: static[string],
  finalSym: static[string],
  combineSym: static[string],
  serialSym: static[string],
  deserialSym: static[string],
  isDistinctScalar: static[bool],
  hasOnEmpty: static[bool],
  finalfuncModify: static[string],
  argTypeNames: static[seq[string]]
): untyped =
  ## Generates PostgreSQL V1 aggregate support wrappers for `stateType`
  ## (both defunctionalized closure `object` states with `STYPE = internal`
  ## and `distinct Scalar` states with direct SQL `STYPE`).
  result = generateAggregateBinding(
    stateType, sfuncSym, finalSym, combineSym, serialSym, deserialSym,
    isDistinctScalar, hasOnEmpty, finalfuncModify, argTypeNames
  )
  when defined(pgxDebug):
    echo result.repr
