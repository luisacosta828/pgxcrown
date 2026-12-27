## Custom Aggregates v1 Wrapper Generator (`pgxBindAggregate` implementation).
##
## **Internal module — never exported by `src/pgxcrown.nim`.**
##
## Generates PostgreSQL V1 support entrypoints (`sfunc`, `finalfunc`,
## `combinefunc`, `serialfunc`, `deserialfunc`) for both:
## - Defunctionalized closure `object` states (`STYPE = internal`), wrapped in
##   `AggStateWrapper[S]` allocated inside `aggcontext` with a reset callback.
## - `distinct Scalar` states (direct SQL `STYPE` matching the distinct base).
##
## ## ARC & Memory-Context Safety Rules
## - Every `INTERNAL` support proc calls `requireAggContext(fcinfo)` before
##   touching `arg0`.
## - In `INTERNAL` `sfunc`:
##   1. Non-`Option` user args (`1..N`) are checked for SQL `NULL`; if any is
##      `NULL`, `arg0` is returned unchanged preserving `fcinfo->isnull`.
##   2. Zero-copy view args (`PgText`, `PgBytea`, `PgVector`, `JsonbView`,
##      `PgNumeric`) and raw `PgText` slices for `string` / `Option[string]`
##      are detoasted in caller context BEFORE switching to `aggctx`.
##   3. `CurrentMemoryContext` is switched to `aggctx` inside
##      `try / finally: discard aggSwitchCtx(prevCtx)`.
##   4. Owned ARC args (`string`, `seq[T]`, `JsonNode`, composites, `Option[T]`)
##      are materialized INSIDE `aggctx` so ARC `=sink` never steals a
##      per-tuple pointer into `aggctx`.
##   5. `st.inStep` guards both `pgAggInit(S)` and `step(st.state, args...)`.
## - In `INTERNAL` `finalfunc`: `prevCtx` is always restored BEFORE encoding
##   the returned `Datum` (and `reset(st.state)` is NEVER called).
## - Return encoding handles `Option[R]` and `seq[T]` (via `toPgArray`, never
##   as an SRF).

import std/[macros, options, json, strutils, typetraits]
import ./checks
import ./returns
import ../pg_abi
import ../../datatypes/[datum, basic, codec, arrays, heaptuples, strings, bytea, uuid, temporal, numeric, jsonb, vector]
import ../../reports/reports

type
  AggArgKind = enum
    aakScalarOrOther
    aakString
    aakPgText
    aakPgBytea
    aakJsonbView
    aakPgNumeric
    aakPgVector
    aakOwnedArc

  AggArgInfo = object
    rawType: string
    innerType: string
    isOption: bool
    kind: AggArgKind

proc stripOptionPrefix(typeStr: string): tuple[isOpt: bool, inner: string] {.compileTime.} =
  let t = typeStr.strip()
  for prefix in ["Option[", "options.Option[", "std/options.Option["]:
    if t.startsWith(prefix) and t.endsWith("]"):
      return (true, t[prefix.len .. ^2].strip())
  (false, t)

proc classifyAggArg(typeStr: string): AggArgInfo {.compileTime.} =
  let (isOpt, inner) = stripOptionPrefix(typeStr)
  let clean = inner.strip(chars = {'*'}).strip()
  let kind =
    case clean
    of "string": aakString
    of "PgText": aakPgText
    of "PgBytea": aakPgBytea
    of "JsonbView", "PgJsonb": aakJsonbView
    of "PgNumeric": aakPgNumeric
    of "JsonNode", "Json", "json", "Jsonb", "jsonb": aakOwnedArc
    of "int", "int8", "int16", "int32", "int64",
       "cint", "cshort", "clonglong",
       "uint", "uint8", "uint16", "uint32", "uint64",
       "cuint", "cushort", "culonglong", "Oid",
       "float", "float32", "float64", "cfloat", "cdouble",
       "bool", "char", "cchar", "cstring",
       "PgUuid", "PgDate", "PgTimestamp", "PgTimestampTz", "PgInterval":
      aakScalarOrOther
    else:
      if clean.startsWith("PgVector["):
        aakPgVector
      else:
        # `seq[T]`, composites, custom distinct/enum, or user types:
        # unpack inside `aggctx` so any ARC allocations live in `aggctx`.
        aakOwnedArc
  AggArgInfo(rawType: typeStr.strip(), innerType: clean, isOption: isOpt, kind: kind)

proc unwrapStateTypeNode(node: NimNode): NimNode {.compileTime.} =
  if node.kind == nnkBracketExpr and node.len == 2 and node[0].kind in {nnkIdent, nnkSym} and
      node[0].repr == "typedesc":
    return node[1]
  node

proc buildReturnNullStmt(): NimNode {.compileTime.} =
  let datumTy = bindSym("Datum")
  quote do:
    {.emit: "fcinfo->isnull = true;".}
    return `datumTy`(0)

proc buildPreserveArg0ReturnStmt(): NimNode {.compileTime.} =
  let isArgNullSym = bindSym("isArgNull")
  let getDatumSym = bindSym("getDatum")
  let datumTy = bindSym("Datum")
  quote do:
    if `isArgNullSym`(0'u32):
      {.emit: "fcinfo->isnull = true;".}
      return `datumTy`(0)
    return `getDatumSym`(0'u32)

proc buildFcinfoDecl(fcinfoSym: NimNode): NimNode {.compileTime.} =
  ## Captures the C `PG_FUNCTION_ARGS` parameter `fcinfo` into a fresh `genSym`
  ## pointer without declaring a local C variable named `fcinfo` (which would
  ## shadow the parameter in Nim 2.4.0 ARC C codegen).
  quote do:
    var `fcinfoSym`: pointer = nil
    {.emit: [`fcinfoSym`, " = (void *)fcinfo;"].}

proc sanitizeAggNimIdent(cSym: string): string {.compileTime.} =
  var outStr = ""
  for ch in cSym:
    if ch in {'a'..'z', 'A'..'Z', '0'..'9'}:
      outStr.add(ch)
    elif ch == '_' and outStr.len > 0 and outStr[^1] != '_':
      outStr.add('_')
  outStr = outStr.strip(chars = {'_'})
  if outStr.len == 0:
    outStr = "agg"
  outStr

proc buildAggV1Pair(cSym: string, scopedBody: NimNode): NimNode {.compileTime.} =
  ## Builds the `(pgxImpl_<sanitized>, <sanitized>)` V1 wrapper pair matching
  ## `pgxmacros.nim`'s `pgxRunV1Guarded` + `buildShieldedBody` pattern while
  ## exporting the exact C symbol `cSym` (which may start with `__`).
  let flags = RoutinePragmaFlags()
  let datumTy = bindSym("Datum")
  let runGuardedSym = bindSym("pgxRunV1Guarded")
  let nimName = sanitizeAggNimIdent(cSym)

  let pgxProc = newProc(ident("pgxWrap_" & nimName), proc_type = nnkProcDef)
  pgxProc.params[0] = datumTy
  pgxProc.pragma = buildEffectPragmas(
    [
      newColonExpr(ident("codegenDecl"), newLit("PGDLLEXPORT $# $#(PG_FUNCTION_ARGS)")),
      newColonExpr(ident("exportc"), newLit(cSym)),
      ident("dynlib"),
      ident("trusted"),
      newColonExpr(ident("stackTrace"), ident("off"))
    ],
    flags
  )

  let innerIdent = ident("pgxImpl_" & nimName)
  let innerProc = newProc(innerIdent, proc_type = nnkProcDef)
  innerProc.params[0] = datumTy
  innerProc.pragma = buildEffectPragmas(
    [ident("nimcall"), newColonExpr(ident("codegenDecl"), newLit("static $# $#(PG_FUNCTION_ARGS)"))],
    flags
  )
  innerProc.body = buildShieldedBody(newTree(nnkBlockStmt, newEmptyNode(), scopedBody))

  pgxProc.body = quote do:
    return `runGuardedSym`(Datum, `innerIdent`)

  result = newStmtList(innerProc, pgxProc)

proc buildEncodeAggHelperDef(encHelperSym: NimNode): NimNode {.compileTime.} =
  ## Emits a hygienic generic encoder proc handling `Option[R]`, `cstring`
  ## (nil-safe `pstrdup`), `seq[T]` (via `toPgArray`, never SRF), `PgVector[T]`,
  ## `JsonNode`/`JsonbView`, `enum`, `distinct`, composite `object`/`tuple`,
  ## and all `codec.toDatum` types (including plugin `pgxToDatum` overrides).
  let datumTy = bindSym("Datum")
  let optTy = bindSym("Option")
  let isNoneSym = bindSym("isNone")
  let getSym = bindSym("get")
  let toDatumSym = bindSym("toDatum")
  let toPgArraySym = bindSym("toPgArray")
  let csGetDatumSym = bindSym("CStringGetDatum")
  let pstrdupSym = bindSym("pstrdup")
  let encJsonNodeSym = bindSym("encodeJsonNode")
  let encJsonbViewSym = bindSym("encodeJsonbView")
  let enumToDatumSym = bindSym("enumToDatum")
  let objToDatumSym = bindSym("objectToDatum")
  let distBaseSym = bindSym("distinctBase")
  let jsonNodeTy = bindSym("JsonNode")
  let jsonbViewTy = bindSym("JsonbView")
  let pgVecF64Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("float64"))
  let pgVecF32Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("float32"))
  let pgVecI32Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("int32"))
  let pgVecI64Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("int64"))
  let pgVecI16Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("int16"))
  let pgVecBoolTy = newTree(nnkBracketExpr, bindSym("PgVector"), ident("bool"))
  let retVecF64Sym = bindSym("returnPgVectorFloat64", brOpen)
  let retVecF32Sym = bindSym("returnPgVectorFloat32", brOpen)
  let retVecI32Sym = bindSym("returnPgVectorInt32", brOpen)
  let retVecI64Sym = bindSym("returnPgVectorInt64", brOpen)
  let retVecI16Sym = bindSym("returnPgVectorInt16", brOpen)
  let retVecBoolSym = bindSym("returnPgVectorBool", brOpen)
  let pgTextTy = bindSym("PgText")
  let pgByteaTy = bindSym("PgBytea")
  let pgUuidTy = bindSym("PgUuid")
  let pgDateTy = bindSym("PgDate")
  let pgTsTy = bindSym("PgTimestamp")
  let pgTsTzTy = bindSym("PgTimestampTz")
  let pgIntervalTy = bindSym("PgInterval")
  let pgNumericTy = bindSym("PgNumeric")

  quote do:
    proc `encHelperSym`[R](val: R, isNull: var bool): `datumTy` =
      mixin pgxToDatum
      when R is `optTy`:
        if `isNoneSym`(val):
          isNull = true
          return `datumTy`(0)
        else:
          return `encHelperSym`(`getSym`(val), isNull)
      elif compiles(pgxToDatum(val)):
        return `toDatumSym`(val)
      elif R is cstring:
        if val == nil:
          return `csGetDatumSym`(nil)
        else:
          return `csGetDatumSym`(`pstrdupSym`(val))
      elif R is string or R is `pgTextTy` or R is `pgByteaTy` or R is `pgUuidTy` or
           R is `pgDateTy` or R is `pgTsTy` or R is `pgTsTzTy` or R is `pgIntervalTy` or
           R is `pgNumericTy`:
        return `toDatumSym`(val)
      elif R is `jsonNodeTy`:
        return `encJsonNodeSym`(val)
      elif R is `jsonbViewTy`:
        return `encJsonbViewSym`(val)
      elif R is `pgVecF64Ty`:
        return `retVecF64Sym`(val)
      elif R is `pgVecF32Ty`:
        return `retVecF32Sym`(val)
      elif R is `pgVecI32Ty`:
        return `retVecI32Sym`(val)
      elif R is `pgVecI64Ty`:
        return `retVecI64Sym`(val)
      elif R is `pgVecI16Ty`:
        return `retVecI16Sym`(val)
      elif R is `pgVecBoolTy`:
        return `retVecBoolSym`(val)
      elif R is seq:
        return `toPgArraySym`(val)
      elif R is enum:
        return `enumToDatumSym`(val)
      elif R is distinct:
        return `encHelperSym`(`distBaseSym`(R)(val), isNull)
      elif R is object or R is tuple:
        return `objToDatumSym`(val)
      else:
        return `toDatumSym`(val)

proc buildUnpackArgHelperDef(unpackHelperSym: NimNode): NimNode {.compileTime.} =
  ## Emits a hygienic generic argument decoder supporting `Option[T]`, `seq[T]`
  ## (scalar & composite), `PgVector[T]`, `Pg*`, `JsonNode`/`JsonbView`,
  ## `enum`, `distinct`, composites, and plugin `pgxFromDatum` overrides.
  let datumTy = bindSym("Datum")
  let optTy = bindSym("Option")
  let noneSym = bindSym("none")
  let someSym = bindSym("some")
  let datumGetOidSym = bindSym("DatumGetObjectId")
  let datumGetHeapTupSym = bindSym("DatumGetHeapTupleHeader")
  let fromDatumSym = bindSym("fromDatum")
  let fromPgArraySym = bindSym("fromPgArray")
  let tupToObjSym = bindSym("tupleHeaderToObject")
  let seqTupToObjSym = bindSym("seqTupleHeaderToObjects")
  let oidToEnumSym = bindSym("oidToEnum")
  let distBaseSym = bindSym("distinctBase")
  let getPgTextSym = bindSym("getPgText")
  let getPgByteaSym = bindSym("getPgBytea")
  let getPgUuidSym = bindSym("getPgUuid")
  let getPgDateSym = bindSym("getPgDate")
  let getPgTsSym = bindSym("getPgTimestamp")
  let getPgTsTzSym = bindSym("getPgTimestampTz")
  let getPgIntervalSym = bindSym("getPgInterval")
  let getPgNumericSym = bindSym("getPgNumeric")
  let decJsonNodeSym = bindSym("decodeJsonNode")
  let decJsonbViewSym = bindSym("decodeJsonbView")
  let getVecF64Sym = bindSym("getPgVectorFloat64")
  let getVecF32Sym = bindSym("getPgVectorFloat32")
  let getVecI32Sym = bindSym("getPgVectorInt32")
  let getVecI64Sym = bindSym("getPgVectorInt64")
  let getVecI16Sym = bindSym("getPgVectorInt16")
  let getVecBoolSym = bindSym("getPgVectorBool")
  let jsonNodeTy = bindSym("JsonNode")
  let jsonbViewTy = bindSym("JsonbView")
  let pgVecF64Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("float64"))
  let pgVecF32Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("float32"))
  let pgVecI32Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("int32"))
  let pgVecI64Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("int64"))
  let pgVecI16Ty = newTree(nnkBracketExpr, bindSym("PgVector"), ident("int16"))
  let pgVecBoolTy = newTree(nnkBracketExpr, bindSym("PgVector"), ident("bool"))
  let pgTextTy = bindSym("PgText")
  let pgByteaTy = bindSym("PgBytea")
  let pgUuidTy = bindSym("PgUuid")
  let pgDateTy = bindSym("PgDate")
  let pgTsTy = bindSym("PgTimestamp")
  let pgTsTzTy = bindSym("PgTimestampTz")
  let pgIntervalTy = bindSym("PgInterval")
  let pgNumericTy = bindSym("PgNumeric")

  quote do:
    proc `unpackHelperSym`[T](argDatum: `datumTy`, argIsNull: bool): T =
      mixin pgxFromDatum
      when T is `optTy`:
        type Inner = typeof(default(T).get)
        if argIsNull:
          return `noneSym`(Inner)
        else:
          return `someSym`(`unpackHelperSym`[Inner](argDatum, false))
      elif compiles(pgxFromDatum(T, argDatum)) or
           compiles(pgxFromDatum(argDatum, T)):
        return `fromDatumSym`(T, argDatum)
      elif T is seq:
        type Elem = typeof(default(T)[0])
        when Elem is object or Elem is tuple:
          return `seqTupToObjSym`[Elem](argDatum)
        else:
          return `fromPgArraySym`[Elem](argDatum)
      elif T is `pgVecF64Ty`:
        return `getVecF64Sym`(argDatum)
      elif T is `pgVecF32Ty`:
        return `getVecF32Sym`(argDatum)
      elif T is `pgVecI32Ty`:
        return `getVecI32Sym`(argDatum)
      elif T is `pgVecI64Ty`:
        return `getVecI64Sym`(argDatum)
      elif T is `pgVecI16Ty`:
        return `getVecI16Sym`(argDatum)
      elif T is `pgVecBoolTy`:
        return `getVecBoolSym`(argDatum)
      elif T is `pgTextTy`:
        return `getPgTextSym`(argDatum)
      elif T is `pgByteaTy`:
        return `getPgByteaSym`(argDatum)
      elif T is `pgUuidTy`:
        return `getPgUuidSym`(argDatum)
      elif T is `pgDateTy`:
        return `getPgDateSym`(argDatum)
      elif T is `pgTsTy`:
        return `getPgTsSym`(argDatum)
      elif T is `pgTsTzTy`:
        return `getPgTsTzSym`(argDatum)
      elif T is `pgIntervalTy`:
        return `getPgIntervalSym`(argDatum)
      elif T is `pgNumericTy`:
        return `getPgNumericSym`(argDatum)
      elif T is `jsonNodeTy`:
        return `decJsonNodeSym`(argDatum)
      elif T is `jsonbViewTy`:
        return `decJsonbViewSym`(argDatum)
      elif T is enum:
        return `oidToEnumSym`[T](`datumGetOidSym`(argDatum))
      elif T is distinct:
        return T(`unpackHelperSym`[`distBaseSym`(T)](argDatum, argIsNull))
      elif T is object or T is tuple:
        return `tupToObjSym`[T](`datumGetHeapTupSym`(argDatum))
      else:
        return `fromDatumSym`(T, argDatum)

proc buildEncodeReturnBlock(encHelperSym: NimNode, valExpr: NimNode): NimNode {.compileTime.} =
  let isNullSym = genSym(nskVar, "pgxAggIsNull")
  let datumSym = genSym(nskLet, "pgxAggRetDatum")
  let retNull = buildReturnNullStmt()
  quote do:
    var `isNullSym` = false
    let `datumSym` = `encHelperSym`(`valExpr`, `isNullSym`)
    if `isNullSym`:
      `retNull`
    return `datumSym`

proc buildViewDetoastExpr(info: AggArgInfo, argIdxNode: NimNode): NimNode {.compileTime.} =
  let getDatumSym = bindSym("getDatum")
  let datumCall = newCall(getDatumSym, argIdxNode)
  case info.kind
  of aakPgText:
    newCall(bindSym("getPgText"), datumCall)
  of aakPgBytea:
    newCall(bindSym("getPgBytea"), datumCall)
  of aakJsonbView:
    newCall(bindSym("decodeJsonbView"), datumCall)
  of aakPgNumeric:
    newCall(bindSym("getPgNumeric"), datumCall)
  of aakPgVector:
    let elem = info.innerType[9 .. ^2].strip()
    let getter =
      case elem
      of "float64", "float": bindSym("getPgVectorFloat64")
      of "float32": bindSym("getPgVectorFloat32")
      of "int32": bindSym("getPgVectorInt32")
      of "int64", "int": bindSym("getPgVectorInt64")
      of "int16": bindSym("getPgVectorInt16")
      of "bool": bindSym("getPgVectorBool")
      else:
        error("Unsupported PgVector element type in aggregate argument: " & info.rawType)
    newCall(getter, datumCall)
  else:
    error("Internal error: buildViewDetoastExpr called for non-view arg " & info.rawType)

proc buildSfuncArgStmts(
  argTypeNames: seq[string],
  unpackHelperSym: NimNode,
  nullCheckStmts: NimNode,
  callerStmts: NimNode,
  ctxStmts: NimNode,
  callArgs: var seq[NimNode]
) {.compileTime.} =
  let isArgNullSym = bindSym("isArgNull")
  let getDatumSym = bindSym("getDatum")
  let getPgTextSym = bindSym("getPgText")
  let initPgTextSym = bindSym("initPgText")
  let toOwnedSym = bindSym("toOwned")
  let noneSym = bindSym("none")
  let someSym = bindSym("some")

  var nonOptChecks: seq[NimNode] = @[]
  for i, rawType in argTypeNames:
    let info = classifyAggArg(rawType)
    let argIdxVal = cuint(i + 1) # arg0 is aggregate state
    let argIdxNode = newLit(argIdxVal)
    let argSym = genSym(nskLet, "pgxAggArg" & $(i + 1))
    callArgs.add(argSym)

    if not info.isOption:
      nonOptChecks.add(newCall(isArgNullSym, argIdxNode))

    let fullTypeNode = parseExpr(info.rawType)
    let innerTypeNode = parseExpr(info.innerType)

    case info.kind
    of aakPgText, aakPgBytea, aakJsonbView, aakPgNumeric, aakPgVector:
      # Zero-copy view: detoast strictly in caller context before aggSwitchCtx.
      let detoastExpr = buildViewDetoastExpr(info, argIdxNode)
      if info.isOption:
        callerStmts.add quote do:
          let `argSym`: `fullTypeNode` =
            if `isArgNullSym`(`argIdxNode`):
              `noneSym`(`innerTypeNode`)
            else:
              `someSym`(`detoastExpr`)
      else:
        callerStmts.add quote do:
          let `argSym`: `fullTypeNode` = `detoastExpr`

    of aakString:
      # Detoast raw PgText in caller ctx (avoids leaking toasted copies in aggctx),
      # then allocate owned Nim string inside aggctx (safe for ARC `=sink`).
      let rawTextSym = genSym(nskLet, "pgxAggRawTxt" & $(i + 1))
      if info.isOption:
        let isNullSym = genSym(nskLet, "pgxAggArgNull" & $(i + 1))
        callerStmts.add quote do:
          let `isNullSym` = `isArgNullSym`(`argIdxNode`)
          let `rawTextSym` =
            if `isNullSym`: `initPgTextSym`()
            else: `getPgTextSym`(`getDatumSym`(`argIdxNode`))
        ctxStmts.add quote do:
          let `argSym`: `fullTypeNode` =
            if `isNullSym`: `noneSym`(string)
            else: `someSym`(`toOwnedSym`(`rawTextSym`))
      else:
        callerStmts.add quote do:
          let `rawTextSym` = `getPgTextSym`(`getDatumSym`(`argIdxNode`))
        ctxStmts.add quote do:
          let `argSym`: string = `toOwnedSym`(`rawTextSym`)

    of aakScalarOrOther:
      let unpackCall = newCall(
        newTree(nnkBracketExpr, unpackHelperSym, fullTypeNode),
        newCall(getDatumSym, argIdxNode),
        newCall(isArgNullSym, argIdxNode)
      )
      callerStmts.add quote do:
        let `argSym`: `fullTypeNode` = `unpackCall`

    of aakOwnedArc:
      # Owned ARC types (`seq[T]`, `JsonNode`, composites, `Option[T]`, custom types):
      # unpack strictly inside `aggctx` so ARC `=sink` never steals per-tuple memory.
      let unpackCall = newCall(
        newTree(nnkBracketExpr, unpackHelperSym, fullTypeNode),
        newCall(getDatumSym, argIdxNode),
        newCall(isArgNullSym, argIdxNode)
      )
      ctxStmts.add quote do:
        let `argSym`: `fullTypeNode` = `unpackCall`

  if nonOptChecks.len > 0:
    var cond = nonOptChecks[0]
    for k in 1 ..< nonOptChecks.len:
      cond = infix(cond, "or", nonOptChecks[k])
    let preserveRet = buildPreserveArg0ReturnStmt()
    nullCheckStmts.add quote do:
      if `cond`:
        `preserveRet`

proc buildPtrToDatumExpr(ptrExpr: NimNode): NimNode {.compileTime.} =
  newCall(bindSym("pgxPointerGetDatum"), newTree(nnkCast, ident("pointer"), ptrExpr))

proc buildDatumToStatePtrExpr(stateSym: NimNode, datumExpr: NimNode): NimNode {.compileTime.} =
  let wrapperTy = newTree(nnkBracketExpr, ident("AggStateWrapper"), stateSym)
  newTree(nnkCast, newTree(nnkPtrTy, wrapperTy), newCall(bindSym("pgxDatumGetPointer"), datumExpr))

proc buildInternalAggWrappers(
  stateSym: NimNode,
  sfuncSym: string,
  finalSym: string,
  combineSym: string,
  serialSym: string,
  deserialSym: string,
  hasOnEmpty: bool,
  finalfuncModify: string,
  argTypeNames: seq[string],
  encHelperSym: NimNode,
  unpackHelperSym: NimNode
): NimNode {.compileTime.} =
  result = newStmtList()

  let reqAggCtxId = ident("requireAggContext")
  let allocAggStateId = ident("allocAggState")
  let aggSwitchCtxId = ident("aggSwitchCtx")
  let pgAggInitId = ident("pgAggInit")
  let pgAggOnEmptyId = ident("pgAggOnEmpty")
  let pgAggSerialId = ident("pgAggSerialize")
  let pgAggDeserialId = ident("pgAggDeserialize")
  let checkViewsId = ident("checkNoBorrowedViews")
  let wrapperTy = newTree(nnkBracketExpr, ident("AggStateWrapper"), stateSym)
  let stepId = ident("step")
  let finalizeId = ident("finalize")
  let combineId = ident("combine")

  let isArgNullSym = bindSym("isArgNull")
  let getDatumSym = bindSym("getDatum")
  let getPgByteaSym = bindSym("getPgBytea")
  let toDatumSym = bindSym("toDatum")
  let datumTy = bindSym("Datum")

  result.add quote do:
    static:
      `checkViewsId`(`stateSym`)

  # 1. sfunc (STYPE = internal)
  if sfuncSym.len > 0:
    let fcinfoSym = genSym(nskVar, "pgxFcinfo")
    let aggCtxSym = genSym(nskLet, "pgxAggCtx")
    let prevCtxSym = genSym(nskLet, "pgxPrevCtx")
    let isFirstSym = genSym(nskLet, "pgxIsFirst")
    let stSym = genSym(nskLet, "pgxAggSt")
    let retDatumSym = genSym(nskVar, "pgxAggRet")

    let nullChecks = newStmtList()
    let callerDecls = newStmtList()
    let ctxDecls = newStmtList()
    var callArgs: seq[NimNode] = @[]
    buildSfuncArgStmts(argTypeNames, unpackHelperSym, nullChecks, callerDecls, ctxDecls, callArgs)

    var stepArgs = @[newDotExpr(stSym, ident("state"))]
    stepArgs.add(callArgs)
    let stepCall = newCall(stepId, stepArgs)
    let statePtrExpr = buildDatumToStatePtrExpr(stateSym, newCall(getDatumSym, newLit(0'u32)))
    let retPtrDatum = buildPtrToDatumExpr(stSym)

    let body = newStmtList()
    body.add buildFcinfoDecl(fcinfoSym)
    body.add quote do:
      let `aggCtxSym` = `reqAggCtxId`(`fcinfoSym`)
    body.add nullChecks
    body.add callerDecls
    body.add quote do:
      var `retDatumSym`: `datumTy` = `datumTy`(0)
      let `prevCtxSym` = `aggSwitchCtxId`(`aggCtxSym`)
      try:
        `ctxDecls`
        let `isFirstSym` = `isArgNullSym`(0'u32)
        let `stSym`: ptr `wrapperTy` =
          if `isFirstSym`:
            `allocAggStateId`[`stateSym`](`aggCtxSym`)
          else:
            `statePtrExpr`
        `stSym`.inStep = true
        try:
          if `isFirstSym`:
            `stSym`.state = `pgAggInitId`(`stateSym`)
          `stepCall`
        finally:
          `stSym`.inStep = false
        `retDatumSym` = `retPtrDatum`
      finally:
        discard `aggSwitchCtxId`(`prevCtxSym`)
      return `retDatumSym`

    result.add buildAggV1Pair(sfuncSym, body)

  # 2. finalfunc (STYPE = internal)
  if finalSym.len > 0:
    let fcinfoSym = genSym(nskVar, "pgxFcinfo")
    let aggCtxSym = genSym(nskLet, "pgxAggCtx")
    let stSym = genSym(nskLet, "pgxAggSt")
    let prevCtxSym = genSym(nskLet, "pgxPrevCtx")
    let statePtrExpr = buildDatumToStatePtrExpr(stateSym, newCall(getDatumSym, newLit(0'u32)))
    let isReadWrite = finalfuncModify.toLowerAscii().strip() == "read_write"

    let body = newStmtList()
    body.add buildFcinfoDecl(fcinfoSym)
    body.add quote do:
      let `aggCtxSym` = `reqAggCtxId`(`fcinfoSym`)

    if hasOnEmpty:
      let emptyResSym = genSym(nskLet, "pgxAggEmptyRes")
      let encEmptyBlock = buildEncodeReturnBlock(encHelperSym, emptyResSym)
      body.add quote do:
        if `isArgNullSym`(0'u32):
          let `emptyResSym` = `pgAggOnEmptyId`(`stateSym`)
          `encEmptyBlock`
    else:
      let retNull = buildReturnNullStmt()
      body.add quote do:
        if `isArgNullSym`(0'u32):
          `retNull`

    let finResSym = genSym(nskLet, "pgxAggFinRes")
    let finCall = newCall(finalizeId, newDotExpr(stSym, ident("state")))
    let encFinBlock = buildEncodeReturnBlock(encHelperSym, finResSym)

    if isReadWrite:
      # Switch to aggctx only for `finalize`, restore `prevCtx` BEFORE encoding return Datum.
      body.add quote do:
        let `stSym`: ptr `wrapperTy` = `statePtrExpr`
        let `prevCtxSym` = `aggSwitchCtxId`(`aggCtxSym`)
        `stSym`.inStep = true
        let `finResSym` =
          try:
            `finCall`
          finally:
            `stSym`.inStep = false
            discard `aggSwitchCtxId`(`prevCtxSym`)
        `encFinBlock`
    else:
      # Read-only / shareable: call `finalize` in caller context; never reset state.
      body.add quote do:
        discard `aggCtxSym`
        let `stSym`: ptr `wrapperTy` = `statePtrExpr`
        let `finResSym` = `finCall`
        `encFinBlock`

    result.add buildAggV1Pair(finalSym, body)

  # 3. combinefunc (STYPE = internal)
  if combineSym.len > 0:
    let fcinfoSym = genSym(nskVar, "pgxFcinfo")
    let aggCtxSym = genSym(nskLet, "pgxAggCtx")
    let prevCtxSym = genSym(nskLet, "pgxPrevCtx")
    let aNullSym = genSym(nskLet, "pgxANull")
    let bNullSym = genSym(nskLet, "pgxBNull")
    let dstSym = genSym(nskLet, "pgxDstSt")
    let srcSym = genSym(nskLet, "pgxSrcSt")
    let retDatumSym = genSym(nskVar, "pgxCombRet")

    let retNull = buildReturnNullStmt()
    let dstPtrExpr = buildDatumToStatePtrExpr(stateSym, newCall(getDatumSym, newLit(0'u32)))
    let srcPtrExpr = buildDatumToStatePtrExpr(stateSym, newCall(getDatumSym, newLit(1'u32)))
    let retDstDatum = buildPtrToDatumExpr(dstSym)
    let combineCall = newCall(combineId, newDotExpr(dstSym, ident("state")), newDotExpr(srcSym, ident("state")))

    let body = newStmtList()
    body.add buildFcinfoDecl(fcinfoSym)
    body.add quote do:
      let `aggCtxSym` = `reqAggCtxId`(`fcinfoSym`)
      let `aNullSym` = `isArgNullSym`(0'u32)
      let `bNullSym` = `isArgNullSym`(1'u32)
      if `aNullSym` and `bNullSym`:
        `retNull`
      if `bNullSym`:
        return `getDatumSym`(0'u32)
      let `srcSym`: ptr `wrapperTy` = `srcPtrExpr`
      if `aNullSym`:
        var `retDatumSym`: `datumTy` = `datumTy`(0)
        let `prevCtxSym` = `aggSwitchCtxId`(`aggCtxSym`)
        try:
          let `dstSym`: ptr `wrapperTy` = `allocAggStateId`[`stateSym`](`aggCtxSym`)
          `dstSym`.inStep = true
          try:
            `dstSym`.state = `pgAggInitId`(`stateSym`)
            `combineCall`
          finally:
            `dstSym`.inStep = false
          `retDatumSym` = `retDstDatum`
        finally:
          discard `aggSwitchCtxId`(`prevCtxSym`)
        return `retDatumSym`
      else:
        let `dstSym`: ptr `wrapperTy` = `dstPtrExpr`
        let `prevCtxSym` = `aggSwitchCtxId`(`aggCtxSym`)
        `dstSym`.inStep = true
        try:
          `combineCall`
        finally:
          `dstSym`.inStep = false
          discard `aggSwitchCtxId`(`prevCtxSym`)
        return `getDatumSym`(0'u32)

    result.add buildAggV1Pair(combineSym, body)

  # 4. serialfunc (internal -> bytea)
  if serialSym.len > 0:
    let fcinfoSym = genSym(nskVar, "pgxFcinfo")
    let aggCtxSym = genSym(nskLet, "pgxAggCtx")
    let stSym = genSym(nskLet, "pgxAggSt")
    let bufSym = genSym(nskLet, "pgxSerBuf")
    let retNull = buildReturnNullStmt()
    let statePtrExpr = buildDatumToStatePtrExpr(stateSym, newCall(getDatumSym, newLit(0'u32)))

    let body = newStmtList()
    body.add buildFcinfoDecl(fcinfoSym)
    body.add quote do:
      let `aggCtxSym` = `reqAggCtxId`(`fcinfoSym`)
      discard `aggCtxSym`
      if `isArgNullSym`(0'u32):
        `retNull`
      let `stSym`: ptr `wrapperTy` = `statePtrExpr`
      let `bufSym` = `pgAggSerialId`(`stSym`.state)
      return `toDatumSym`(`bufSym`)

    result.add buildAggV1Pair(serialSym, body)

  # 5. deserialfunc (bytea, internal -> internal)
  if deserialSym.len > 0:
    let fcinfoSym = genSym(nskVar, "pgxFcinfo")
    let aggCtxSym = genSym(nskLet, "pgxAggCtx")
    let prevCtxSym = genSym(nskLet, "pgxPrevCtx")
    let bufSym = genSym(nskLet, "pgxDeserBuf")
    let stSym = genSym(nskLet, "pgxAggSt")
    let retDatumSym = genSym(nskVar, "pgxDeserRet")
    let retNull = buildReturnNullStmt()
    let retPtrDatum = buildPtrToDatumExpr(stSym)

    let body = newStmtList()
    body.add buildFcinfoDecl(fcinfoSym)
    body.add quote do:
      let `aggCtxSym` = `reqAggCtxId`(`fcinfoSym`)
      if `isArgNullSym`(0'u32):
        `retNull`
      let `bufSym` = `getPgByteaSym`(`getDatumSym`(0'u32))
      var `retDatumSym`: `datumTy` = `datumTy`(0)
      let `prevCtxSym` = `aggSwitchCtxId`(`aggCtxSym`)
      try:
        let `stSym`: ptr `wrapperTy` = `allocAggStateId`[`stateSym`](`aggCtxSym`)
        `stSym`.inStep = true
        try:
          `stSym`.state = `pgAggInitId`(`stateSym`)
          `pgAggDeserialId`(`bufSym`, `stSym`.state)
        finally:
          `stSym`.inStep = false
        `retDatumSym` = `retPtrDatum`
      finally:
        discard `aggSwitchCtxId`(`prevCtxSym`)
      return `retDatumSym`

    result.add buildAggV1Pair(deserialSym, body)

proc buildDistinctScalarAggWrappers(
  stateSym: NimNode,
  sfuncSym: string,
  finalSym: string,
  combineSym: string,
  hasOnEmpty: bool,
  argTypeNames: seq[string],
  encHelperSym: NimNode,
  unpackHelperSym: NimNode
): NimNode {.compileTime.} =
  result = newStmtList()

  let reqAggCtxId = ident("requireAggContext")
  let aggSwitchCtxId = ident("aggSwitchCtx")
  let pgAggInitId = ident("pgAggInit")
  let pgAggOnEmptyId = ident("pgAggOnEmpty")
  let stepId = ident("step")
  let finalizeId = ident("finalize")
  let combineId = ident("combine")

  let isArgNullSym = bindSym("isArgNull")
  let getDatumSym = bindSym("getDatum")
  let distBaseSym = bindSym("distinctBase")
  let datumTy = bindSym("Datum")

  # 1. sfunc (direct scalar STYPE)
  if sfuncSym.len > 0:
    let fcinfoSym = genSym(nskVar, "pgxFcinfo")
    let aggCtxSym = genSym(nskLet, "pgxAggCtx")
    let prevCtxSym = genSym(nskLet, "pgxPrevCtx")
    let stSym = genSym(nskVar, "pgxAggSt")
    let retDatumSym = genSym(nskVar, "pgxAggRet")

    let nullChecks = newStmtList()
    let callerDecls = newStmtList()
    let ctxDecls = newStmtList()
    var callArgs: seq[NimNode] = @[]
    buildSfuncArgStmts(argTypeNames, unpackHelperSym, nullChecks, callerDecls, ctxDecls, callArgs)

    var stepArgs = @[stSym]
    stepArgs.add(callArgs)
    let stepCall = newCall(stepId, stepArgs)
    let unpackState0 = newCall(
      newTree(nnkBracketExpr, unpackHelperSym, stateSym),
      newCall(getDatumSym, newLit(0'u32)),
      newCall(isArgNullSym, newLit(0'u32))
    )
    let encNullFlagSym = genSym(nskVar, "pgxEncIsNull")

    let body = newStmtList()
    body.add buildFcinfoDecl(fcinfoSym)
    body.add quote do:
      let `aggCtxSym` = `reqAggCtxId`(`fcinfoSym`)
    body.add nullChecks
    body.add callerDecls
    body.add quote do:
      var `retDatumSym`: `datumTy` = `datumTy`(0)
      var `encNullFlagSym` = false
      let `prevCtxSym` = `aggSwitchCtxId`(`aggCtxSym`)
      try:
        `ctxDecls`
        var `stSym`: `stateSym` =
          if `isArgNullSym`(0'u32):
            `pgAggInitId`(`stateSym`)
          else:
            `unpackState0`
        `stepCall`
        `retDatumSym` = `encHelperSym`(`distBaseSym`(`stateSym`)(`stSym`), `encNullFlagSym`)
      finally:
        discard `aggSwitchCtxId`(`prevCtxSym`)
      if `encNullFlagSym`:
        {.emit: "fcinfo->isnull = true;".}
        return `datumTy`(0)
      return `retDatumSym`

    result.add buildAggV1Pair(sfuncSym, body)

  # 2. finalfunc (only emitted when finalSym.len > 0)
  if finalSym.len > 0:
    let stSym = genSym(nskLet, "pgxAggSt")
    let finResSym = genSym(nskLet, "pgxAggFinRes")
    let unpackState0 = newCall(
      newTree(nnkBracketExpr, unpackHelperSym, stateSym),
      newCall(getDatumSym, newLit(0'u32)),
      newCall(isArgNullSym, newLit(0'u32))
    )
    let encFinBlock = buildEncodeReturnBlock(encHelperSym, finResSym)

    let body = newStmtList()
    if hasOnEmpty:
      let emptyResSym = genSym(nskLet, "pgxAggEmptyRes")
      let encEmptyBlock = buildEncodeReturnBlock(encHelperSym, emptyResSym)
      body.add quote do:
        if `isArgNullSym`(0'u32):
          let `emptyResSym` = `pgAggOnEmptyId`(`stateSym`)
          `encEmptyBlock`
    else:
      let retNull = buildReturnNullStmt()
      body.add quote do:
        if `isArgNullSym`(0'u32):
          `retNull`

    body.add quote do:
      let `stSym`: `stateSym` = `unpackState0`
      let `finResSym` = `finalizeId`(`stSym`)
      `encFinBlock`

    result.add buildAggV1Pair(finalSym, body)

  # 3. combinefunc (only emitted when combineSym.len > 0)
  if combineSym.len > 0:
    let fcinfoSym = genSym(nskVar, "pgxFcinfo")
    let aggCtxSym = genSym(nskLet, "pgxAggCtx")
    let prevCtxSym = genSym(nskLet, "pgxPrevCtx")
    let aNullSym = genSym(nskLet, "pgxANull")
    let bNullSym = genSym(nskLet, "pgxBNull")
    let dstSym = genSym(nskVar, "pgxDstSt")
    let srcSym = genSym(nskLet, "pgxSrcSt")
    let retDatumSym = genSym(nskVar, "pgxCombRet")
    let encNullFlagSym = genSym(nskVar, "pgxCombIsNull")

    let retNull = buildReturnNullStmt()
    let unpackState0 = newCall(
      newTree(nnkBracketExpr, unpackHelperSym, stateSym),
      newCall(getDatumSym, newLit(0'u32)),
      newCall(isArgNullSym, newLit(0'u32))
    )
    let unpackState1 = newCall(
      newTree(nnkBracketExpr, unpackHelperSym, stateSym),
      newCall(getDatumSym, newLit(1'u32)),
      newCall(isArgNullSym, newLit(1'u32))
    )

    let body = newStmtList()
    body.add buildFcinfoDecl(fcinfoSym)
    body.add quote do:
      let `aggCtxSym` = `reqAggCtxId`(`fcinfoSym`)
      let `aNullSym` = `isArgNullSym`(0'u32)
      let `bNullSym` = `isArgNullSym`(1'u32)
      if `aNullSym` and `bNullSym`:
        `retNull`
      if `bNullSym`:
        return `getDatumSym`(0'u32)
      var `retDatumSym`: `datumTy` = `datumTy`(0)
      var `encNullFlagSym` = false
      let `prevCtxSym` = `aggSwitchCtxId`(`aggCtxSym`)
      try:
        if `aNullSym`:
          let `srcSym`: `stateSym` = `unpackState1`
          `retDatumSym` = `encHelperSym`(`distBaseSym`(`stateSym`)(`srcSym`), `encNullFlagSym`)
        else:
          var `dstSym`: `stateSym` = `unpackState0`
          let `srcSym`: `stateSym` = `unpackState1`
          `combineId`(`dstSym`, `srcSym`)
          `retDatumSym` = `encHelperSym`(`distBaseSym`(`stateSym`)(`dstSym`), `encNullFlagSym`)
      finally:
        discard `aggSwitchCtxId`(`prevCtxSym`)
      if `encNullFlagSym`:
        {.emit: "fcinfo->isnull = true;".}
        return `datumTy`(0)
      return `retDatumSym`

    result.add buildAggV1Pair(combineSym, body)

proc generateAggregateBinding*(
  stateType: NimNode,
  sfuncSym: string,
  finalSym: string,
  combineSym: string,
  serialSym: string,
  deserialSym: string,
  isDistinctScalar: bool,
  hasOnEmpty: bool,
  finalfuncModify: string,
  argTypeNames: seq[string]
): NimNode {.compileTime.} =
  ## Entrypoint called by `pgxmacros.pgxBindAggregate`.
  let stateSym = unwrapStateTypeNode(stateType)
  let encHelperSym = genSym(nskProc, "pgxAggEnc")
  let unpackHelperSym = genSym(nskProc, "pgxAggUnpack")

  result = newStmtList()
  result.add buildEncodeAggHelperDef(encHelperSym)
  result.add buildUnpackArgHelperDef(unpackHelperSym)

  if isDistinctScalar:
    result.add buildDistinctScalarAggWrappers(
      stateSym, sfuncSym, finalSym, combineSym,
      hasOnEmpty, argTypeNames, encHelperSym, unpackHelperSym
    )
  else:
    result.add buildInternalAggWrappers(
      stateSym, sfuncSym, finalSym, combineSym, serialSym, deserialSym,
      hasOnEmpty, finalfuncModify, argTypeNames, encHelperSym, unpackHelperSym
    )
