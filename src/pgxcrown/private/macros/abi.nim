## Layer 4 — Hygienic C-ABI Bridge, Parameter Marshaling & DirectCall Stubs.
##
## **Internal module — never exported by `src/pgxcrown.nim`.**
##
## ## Symbol Hygiene Contract
## - Framework and C-ABI symbols (`basic`, `pg_abi`, `codec`, `arrays`,
##   `heaptuples`, `spi`) are bound via `bindSym` so user extensions never
##   need `pgxcrown/datatypes/basic` or internal runtime helpers in scope.
## - Bare `ident` is reserved strictly for:
##   1. User-defined types, routine names, parameters, and `userResult`.
##   2. Standard operators/generics that resolve at the call site (`$`,
##      `none`, `some`, `default`, `move`, `reset`, `finished`).
##
## Delegates built-in scalar, `Pg*`, `JsonNode`, and array Datum conversions
## to `pgxcrown/datatypes/codec` and `pgxcrown/datatypes/arrays` while
## preserving exact target-width casts, `pgxOutput`/`cstring` `pstrdup`
## semantics, `PgVector` views, and composite `object`/`tuple` handling.

import std/[macros, strutils]
import ./cache
import ./checks
import ../pg_abi
import ../../datatypes/[datum, basic, codec, arrays, heaptuples, strings, bytea, uuid, temporal, numeric, jsonb, vector]
import ../../pragmas
import ../../runtime/spi

proc bindBasicSym*(name: string): NimNode {.compileTime.} =
  ## Resolves internal `basic` / `pg_abi` / datatype symbols hygienically via `bindSym`
  ## so user extensions do not need `pgxcrown/datatypes/basic` exported.
  case name
  of "getDatum": bindSym("getDatum")
  of "getInt64": bindSym("getInt64")
  of "getInt32": bindSym("getInt32")
  of "getInt16": bindSym("getInt16")
  of "getInt8": bindSym("getInt8")
  of "getUInt64": bindSym("getUInt64")
  of "getUInt32": bindSym("getUInt32")
  of "getUInt16": bindSym("getUInt16")
  of "getUInt8": bindSym("getUInt8")
  of "getFloat8": bindSym("getFloat8")
  of "getFloat4": bindSym("getFloat4")
  of "getBool": bindSym("getBool")
  of "getChar": bindSym("getChar")
  of "getCString": bindSym("getCString")
  of "getOid": bindSym("getOid")
  of "isArgNull": bindSym("isArgNull")
  of "enumOidToString": bindSym("enumOidToString")
  of "getPgText": bindSym("getPgText")
  of "getPgBytea": bindSym("getPgBytea")
  of "getPgUuid": bindSym("getPgUuid")
  of "getPgDate": bindSym("getPgDate")
  of "getPgTimestamp": bindSym("getPgTimestamp")
  of "getPgTimestampTz": bindSym("getPgTimestampTz")
  of "getPgInterval": bindSym("getPgInterval")
  of "getPgNumeric": bindSym("getPgNumeric")
  of "getJsonNode": bindSym("getJsonNode")
  of "decodeJsonbView": bindSym("decodeJsonbView")
  of "getArrayInt64": bindSym("getArrayInt64")
  of "getArrayInt32": bindSym("getArrayInt32")
  of "getArrayInt16": bindSym("getArrayInt16")
  of "getArrayOid": bindSym("getArrayOid")
  of "getArrayFloat64": bindSym("getArrayFloat64")
  of "getArrayFloat32": bindSym("getArrayFloat32")
  of "getArrayBool": bindSym("getArrayBool")
  of "getArrayString": bindSym("getArrayString")
  of "getArrayPgUuid": bindSym("getArrayPgUuid")
  of "getArrayPgBytea": bindSym("getArrayPgBytea")
  of "getArrayPgDate": bindSym("getArrayPgDate")
  of "getArrayPgTimestamp": bindSym("getArrayPgTimestamp")
  of "getArrayPgTimestampTz": bindSym("getArrayPgTimestampTz")
  of "getArrayPgInterval": bindSym("getArrayPgInterval")
  of "getArrayPgNumeric": bindSym("getArrayPgNumeric")
  of "getArrayJsonNode": bindSym("getArrayJsonNode")
  of "getArrayHeapTuples": bindSym("getArrayHeapTuples")
  of "getHeapTupleHeader": bindSym("getHeapTupleHeader")
  of "getPgVectorFloat64": bindSym("getPgVectorFloat64")
  of "getPgVectorFloat32": bindSym("getPgVectorFloat32")
  of "getPgVectorInt32": bindSym("getPgVectorInt32")
  of "getPgVectorInt64": bindSym("getPgVectorInt64")
  of "getPgVectorInt16": bindSym("getPgVectorInt16")
  of "getPgVectorBool": bindSym("getPgVectorBool")
  of "DatumGetObjectId": bindSym("DatumGetObjectId")
  of "DatumGetInt64": bindSym("DatumGetInt64")
  of "DatumGetInt32": bindSym("DatumGetInt32")
  of "DatumGetInt16": bindSym("DatumGetInt16")
  of "DatumGetInt8": bindSym("DatumGetInt8")
  of "DatumGetUInt64": bindSym("DatumGetUInt64")
  of "DatumGetUInt32": bindSym("DatumGetUInt32")
  of "DatumGetUInt16": bindSym("DatumGetUInt16")
  of "DatumGetUInt8": bindSym("DatumGetUInt8")
  of "DatumGetChar": bindSym("DatumGetChar")
  of "DatumGetBool": bindSym("DatumGetBool")
  of "DatumGetFloat4": bindSym("DatumGetFloat4")
  of "DatumGetFloat8": bindSym("DatumGetFloat8")
  of "DatumGetCString": bindSym("DatumGetCString")
  of "ObjectIdGetDatum": bindSym("ObjectIdGetDatum")
  of "Int64GetDatum": bindSym("Int64GetDatum")
  of "Int32GetDatum": bindSym("Int32GetDatum")
  of "Int16GetDatum": bindSym("Int16GetDatum")
  of "Int8GetDatum": bindSym("Int8GetDatum")
  of "UInt64GetDatum": bindSym("UInt64GetDatum")
  of "UInt32GetDatum": bindSym("UInt32GetDatum")
  of "UInt16GetDatum": bindSym("UInt16GetDatum")
  of "UInt8GetDatum": bindSym("UInt8GetDatum")
  of "CharGetDatum": bindSym("CharGetDatum")
  of "BoolGetDatum": bindSym("BoolGetDatum")
  of "Float4GetDatum": bindSym("Float4GetDatum")
  of "Float8GetDatum": bindSym("Float8GetDatum")
  of "CStringGetDatum": bindSym("CStringGetDatum")
  of "pstrdup": bindSym("pstrdup")
  of "palloc0": bindSym("palloc0")
  of "safePfree": bindSym("safePfree")
  of "PGType": bindSym("PGType")
  of "DirectFunctionCall1": bindSym("DirectFunctionCall1")
  of "DirectFunctionCall2": bindSym("DirectFunctionCall2")
  of "DirectFunctionCall3": bindSym("DirectFunctionCall3")
  of "DirectFunctionCall4": bindSym("DirectFunctionCall4")
  of "DirectFunctionCall5": bindSym("DirectFunctionCall5")
  of "DirectFunctionCall6": bindSym("DirectFunctionCall6")
  of "DirectFunctionCall7": bindSym("DirectFunctionCall7")
  of "DirectFunctionCall8": bindSym("DirectFunctionCall8")
  of "DirectFunctionCall9": bindSym("DirectFunctionCall9")
  else: ident(name)

# -----------------------------------------------------------------------------
# Encapsulated AST Helper Builders
# -----------------------------------------------------------------------------

proc buildNullGuardExpr*(argIdx: cuint, nullBranch, valueBranch: NimNode): NimNode {.compileTime.} =
  ## Builds `if isArgNull(argIdx): nullBranch else: valueBranch` using a
  ## hygienically bound `isArgNull` symbol.
  newTree(nnkIfExpr,
    newTree(nnkElifBranch,
      newCall(bindSym("isArgNull"), newLit(argIdx)),
      nullBranch
    ),
    newTree(nnkElse, valueBranch)
  )

proc buildCastEffectBlock*(flags: RoutinePragmaFlags, coreStmts: NimNode): NimNode {.compileTime.} =
  ## Wraps `DirectFunctionCall` stub statements in the matching effect-cast
  ## block and DB read/write marker call required by PostgreSQL volatility rules.
  let dbReadSym = bindSym("DbReadEffect")
  let dbWriteSym = bindSym("DbWriteEffect")
  if flags.isImmutable:
    newTree(
      nnkPragmaBlock,
      newTree(nnkPragma, newTree(nnkCast, newEmptyNode(), ident("noSideEffect"))),
      newStmtList(
        newTree(
          nnkPragmaBlock,
          newTree(nnkPragma, newTree(nnkCast, newEmptyNode(), newColonExpr(ident("tags"), newTree(nnkBracket)))),
          coreStmts
        )
      )
    )
  elif flags.isStable:
    newStmtList(
      newCall(bindSym("pgxMarkDbRead")),
      newTree(
        nnkPragmaBlock,
        newTree(nnkPragma, newTree(nnkCast, newEmptyNode(), newColonExpr(ident("tags"), newTree(nnkBracket, dbReadSym)))),
        coreStmts
      )
    )
  else:
    newStmtList(
      newCall(bindSym("pgxMarkDbWrite")),
      newTree(
        nnkPragmaBlock,
        newTree(nnkPragma, newTree(nnkCast, newEmptyNode(), newColonExpr(ident("tags"), newTree(nnkBracket, dbWriteSym)))),
        coreStmts
      )
    )

proc normalizeNumericSeqType*(ptype: string): tuple[isVec: bool, vecTypeStr: string, vecTypeNode: NimNode] {.compileTime.} =
  ## Maps numeric/bool `seq[T]` UDF parameter types to their zero-copy
  ## `PgVector[T]` view equivalent; returns `isVec = false` for other types.
  let elem =
    case ptype
    of "seq[float64]", "seq[float]": "float64"
    of "seq[float32]": "float32"
    of "seq[int32]": "int32"
    of "seq[int64]", "seq[int]": "int64"
    of "seq[int16]": "int16"
    of "seq[bool]": "bool"
    else: ""
  if elem.len == 0:
    return (isVec: false, vecTypeStr: ptype, vecTypeNode: newEmptyNode())
  (
    isVec: true,
    vecTypeStr: "PgVector[" & elem & "]",
    vecTypeNode: newTree(nnkBracketExpr, ident("PgVector"), ident(elem))
  )

# -----------------------------------------------------------------------------
# Parameter Fetching & Memory-Context Cloning
# -----------------------------------------------------------------------------

proc pgxParamGetter(dt: string): string {.compileTime.} =
  case dt
  of "int", "int64", "clonglong": "getInt64"
  of "int32", "cint": "getInt32"
  of "int16", "cshort": "getInt16"
  of "int8": "getInt8"
  of "uint16", "cushort": "getUInt16"
  of "uint8": "getUInt8"
  of "uint", "uint64", "culonglong": "getUInt64"
  of "char": "getChar"
  of "bool": "getBool"
  of "uint32", "cuint": "getUInt32"
  of "Oid": "getOid"
  of "float", "float64", "cdouble": "getFloat8"
  of "float32", "cfloat": "getFloat4"
  of "string", "PgText": "getPgText"
  of "cstring": "getCString"
  of "PgBytea": "getPgBytea"
  of "PgUuid": "getPgUuid"
  of "PgDate": "getPgDate"
  of "PgTimestamp": "getPgTimestamp"
  of "PgTimestampTz": "getPgTimestampTz"
  of "PgInterval": "getPgInterval"
  of "PgNumeric": "getPgNumeric"
  of "JsonNode", "Json", "json", "Jsonb", "jsonb": "getJsonNode"
  of "JsonbView", "PgJsonb": "decodeJsonbView"
  of "seq[int]", "seq[int64]": "getArrayInt64"
  of "seq[int32]": "getArrayInt32"
  of "seq[int16]": "getArrayInt16"
  of "seq[uint32]", "seq[Oid]": "getArrayOid"
  of "seq[float]", "seq[float64]": "getArrayFloat64"
  of "seq[float32]": "getArrayFloat32"
  of "seq[bool]": "getArrayBool"
  of "seq[string]": "getArrayString"
  of "seq[PgUuid]": "getArrayPgUuid"
  of "seq[PgBytea]": "getArrayPgBytea"
  of "seq[PgDate]": "getArrayPgDate"
  of "seq[PgTimestamp]": "getArrayPgTimestamp"
  of "seq[PgTimestampTz]": "getArrayPgTimestampTz"
  of "seq[PgInterval]": "getArrayPgInterval"
  of "seq[PgNumeric]": "getArrayPgNumeric"
  of "seq[JsonNode]", "seq[Jsonb]", "seq[jsonb]": "getArrayJsonNode"
  of "PgVector[float64]", "PgVector[float]": "getPgVectorFloat64"
  of "PgVector[float32]": "getPgVectorFloat32"
  of "PgVector[int32]": "getPgVectorInt32"
  of "PgVector[int64]", "PgVector[int]": "getPgVectorInt64"
  of "PgVector[int16]": "getPgVectorInt16"
  of "PgVector[bool]": "getPgVectorBool"
  else:
    if dt.startsWith("seq["): "getArrayHeapTuples"
    elif isEnumType(dt): "getOid"
    elif isDistinctType(dt): "getDatum"
    else: "getHeapTupleHeader"

proc isDatumFetchedParam*(dt: string): bool {.compileTime.} =
  ## Returns `true` when parameter type `dt` is extracted via `getDatum(idx)`
  ## rather than a scalar `PG_GETARG_*` macro.
  dt in [
    "PgText", "PgBytea", "PgUuid", "PgDate", "PgTimestamp",
    "PgTimestampTz", "PgInterval", "PgNumeric",
    "JsonNode", "Json", "json", "Jsonb", "jsonb", "JsonbView", "PgJsonb"
  ] or dt.startsWith("seq[") or dt.startsWith("PgVector[")

proc isBuiltinParamOrSeq*(dt: string): bool {.compileTime.} =
  ## Returns `true` for built-in scalar, `Pg*`, JSONB, `PgVector`, and built-in
  ## `seq[T]` parameter types handled without composite tuple unpacking.
  dt in [
    "int", "int32", "cint", "int16", "cshort", "int8", "int64", "clonglong", "char", "bool",
    "uint", "uint32", "cuint", "Oid", "uint16", "cushort", "uint8", "uint64", "culonglong",
    "float", "float32", "cfloat", "float64", "cdouble", "string", "cstring",
    "PgText", "PgBytea", "PgUuid", "PgDate", "PgTimestamp",
    "PgTimestampTz", "PgInterval", "PgNumeric",
    "JsonNode", "Json", "json", "Jsonb", "jsonb", "JsonbView", "PgJsonb",
    "seq[int]", "seq[int32]", "seq[int16]", "seq[int64]", "seq[uint32]", "seq[Oid]",
    "seq[float]", "seq[float32]", "seq[float64]", "seq[bool]", "seq[string]",
    "seq[PgUuid]", "seq[PgBytea]", "seq[PgDate]", "seq[PgTimestamp]",
    "seq[PgTimestampTz]", "seq[PgInterval]", "seq[PgNumeric]",
    "seq[JsonNode]", "seq[Jsonb]", "seq[jsonb]"
  ] or dt.startsWith("PgVector[")

proc zeroExprForType*(dt: string, typeNode: NimNode): NimNode {.compileTime.} =
  ## Returns the safe default zero expression when a non-`Option`, non-defaulted
  ## SQL argument arrives as `NULL`, or `newEmptyNode()` for composite records.
  case dt
  of "string": newLit("")
  of "cstring": newLit("")
  of "char": newLit('\0')
  of "PgText": newTree(nnkObjConstr, ident("PgText"))
  of "PgBytea": newCall(ident("initPgBytea"))
  of "PgUuid": newCall(ident("nilUuid"))
  of "PgDate", "PgTimestamp", "PgTimestampTz", "PgInterval": newTree(nnkObjConstr, ident(dt))
  of "PgNumeric": newCall(ident("initPgNumericZero"))
  of "bool": newLit(false)
  of "int": newLit(int(0))
  of "int32", "cint": newLit(int32(0))
  of "int16", "cshort": newLit(int16(0))
  of "int8": newLit(int8(0))
  of "int64", "clonglong": newLit(int64(0))
  of "uint": newLit(uint(0))
  of "uint32", "cuint": newLit(uint32(0))
  of "Oid": newCall(bindSym("Oid"), newLit(0'u32))
  of "uint16", "cushort": newLit(uint16(0))
  of "uint8": newLit(uint8(0))
  of "uint64", "culonglong": newLit(uint64(0))
  of "float": newLit(float(0.0))
  of "float32", "cfloat": newLit(float32(0.0))
  of "float64", "cdouble": newLit(float64(0.0))
  of "JsonNode", "Json", "json", "Jsonb", "jsonb": newCall(ident("newJNull"))
  of "JsonbView", "PgJsonb": newTree(nnkObjConstr, bindSym("JsonbView"))
  else:
    if dt.startsWith("seq["):
      newTree(nnkPrefix, ident("@"), newTree(nnkBracket, newSeq[NimNode]()))
    elif dt.startsWith("PgVector["):
      newTree(nnkObjConstr, typeNode)
    elif isEnumType(dt) or isDistinctType(dt):
      newCall(ident("default"), ident(dt))
    else:
      newEmptyNode()

proc wrapCtxCloneExpr*(expr: NimNode, dtNorm: string, cloneInCtx: bool): NimNode {.compileTime.} =
  ## When `cloneInCtx` is `true` (closure iterator SRFs), clones borrowed
  ## zero-copy views into `multi_call_memory_ctx` so they never dangle past
  ## per-tuple caller contexts.
  if not cloneInCtx:
    return expr
  case dtNorm
  of "PgText":
    newCall(bindSym("clonePgTextInCtx"), expr)
  of "PgBytea":
    newCall(bindSym("toPgBytea"), newCall(bindSym("toBytes"), expr))
  of "PgNumeric":
    newCall(bindSym("clonePgNumericInCtx"), expr)
  of "seq[PgBytea]":
    let rawSeq = genSym(nskLet, "rawByteaSeq")
    let resSeq = genSym(nskVar, "clonedByteaSeq")
    let loopIdx = genSym(nskForVar, "idx")
    let toByteaSym = bindSym("toPgBytea")
    let toBytesSym = bindSym("toBytes")
    let pgByteaTy = bindSym("PgBytea")
    quote do:
      block:
        let `rawSeq` = `expr`
        var `resSeq` = newSeq[`pgByteaTy`](`rawSeq`.len)
        for `loopIdx` in 0 ..< `rawSeq`.len:
          `resSeq`[`loopIdx`] = `toByteaSym`(`toBytesSym`(`rawSeq`[`loopIdx`]))
        `resSeq`
  of "seq[PgNumeric]":
    let rawSeq = genSym(nskLet, "rawNumSeq")
    let resSeq = genSym(nskVar, "clonedNumSeq")
    let loopIdx = genSym(nskForVar, "idx")
    let cloneNumSym = bindSym("clonePgNumericInCtx")
    let pgNumTy = bindSym("PgNumeric")
    quote do:
      block:
        let `rawSeq` = `expr`
        var `resSeq` = newSeq[`pgNumTy`](`rawSeq`.len)
        for `loopIdx` in 0 ..< `rawSeq`.len:
          `resSeq`[`loopIdx`] = `cloneNumSym`(`rawSeq`[`loopIdx`])
        `resSeq`
  else:
    if dtNorm.startsWith("PgVector["):
      newCall(bindSym("clonePgVectorInCtx"), expr)
    else:
      expr

proc buildRawParamFetch*(dt: string, typeNode: NimNode, argIdxNode: NimNode, forOption: bool): NimNode {.compileTime.} =
  ## Builds the AST expression extracting SQL argument `argIdxNode` as Nim type `dt`.
  if isEnumType(dt):
    return newCall(newTree(nnkBracketExpr, bindSym("oidToEnum"), ident(dt)),
                   newCall(bindSym("getOid"), argIdxNode))
  if isDistinctType(dt):
    let baseStr = distinctBaseTypeStr(dt)
    if baseStr == "string":
      let txtFetch = newCall(ident("$"), newCall(bindSym("getPgText"), newCall(bindSym("getDatum"), argIdxNode)))
      return newCall(ident(dt), txtFetch)
    let baseFetch = buildRawParamFetch(baseStr, ident(baseStr), argIdxNode, forOption = true)
    return newCall(ident(dt), baseFetch)
  if dt.startsWith("seq["):
    let elemStr = stripStars(dt[4 .. ^2])
    if isEnumType(elemStr):
      return newCall(newTree(nnkBracketExpr, bindSym("getArrayEnum"), ident(elemStr)),
                     newCall(bindSym("getDatum"), argIdxNode))
    elif isDistinctType(elemStr):
      let baseStr = distinctBaseTypeStr(elemStr)
      let baseSeqFetch = buildRawParamFetch("seq[" & baseStr & "]", newTree(nnkBracketExpr, ident("seq"), ident(baseStr)), argIdxNode, forOption = false)
      let resSeq = ident("distinctSeqTmp")
      let loopIt = ident("distinctSeqItem")
      let elemIdent = ident(elemStr)
      let baseIdent = ident(baseStr)
      return quote do:
        block:
          let rawItems = `baseSeqFetch`
          var `resSeq` = newSeq[`elemIdent`](rawItems.len)
          for k, `loopIt` in rawItems:
            `resSeq`[k] = `elemIdent`(`baseIdent`(`loopIt`))
          `resSeq`
  let f = pgxParamGetter(dt)
  if isDatumFetchedParam(dt):
    newCall(bindBasicSym(f), [newCall(bindSym("getDatum"), [argIdxNode])])
  elif dt != "string":
    if (forOption and dt in ["int", "int32", "cint", "int16", "cshort", "int8", "uint", "uint32", "cuint", "Oid", "uint16", "cushort", "uint8", "int64", "clonglong", "uint64", "culonglong", "float", "float32", "cfloat", "float64", "cdouble", "bool", "char"]) or
       dt in ["int", "uint", "float"]:
      newCall(typeNode, [newCall(bindBasicSym(f), [argIdxNode])])
    else:
      newCall(bindBasicSym(f), [argIdxNode])
  else:
    newCall(ident("$"), [newCall(bindBasicSym(f), [newCall(bindSym("getDatum"), [argIdxNode])])])

proc buildParamDecls*(fn: NimNode, varSection: NimNode, cloneInCtx: bool, addUserResult: bool) {.compileTime.} =
  ## Populates `varSection` with local variable declarations unpacking every
  ## PostgreSQL argument of `fn`, rewriting `string -> PgText` and numeric
  ## `seq[T] -> PgVector[T]`, handling `Option[T]` and defaults, and optionally
  ## adding `userResult {.used.}` for non-void routines.
  var argPos = 0
  for i in 1 ..< fn.params.len:
    let identDef = fn.params[i]
    if identDef.kind != nnkIdentDefs or identDef.len < 3:
      continue
    let origTypeNode = identDef[^2]
    let defaultNode = identDef[^1]
    for nameIdx in 0 ..< identDef.len - 2:
      let pvar = stripStars(identDef[nameIdx].repr)
      var typeNode = origTypeNode
      let isOptionParam = typeNode.kind == nnkBracketExpr and typeNode[0].repr == "Option"
      var innerTypeNode = if isOptionParam: typeNode[1] else: typeNode
      var ptype = stripStars(innerTypeNode.repr)

      let vecInfo = normalizeNumericSeqType(ptype)
      if vecInfo.isVec:
        ptype = vecInfo.vecTypeStr
        innerTypeNode = vecInfo.vecTypeNode
        typeNode = if isOptionParam: newTree(nnkBracketExpr, ident("Option"), innerTypeNode) else: innerTypeNode

      let isStringType = (ptype == "string" or ptype == "PgText")
      if isStringType:
        ptype = "PgText"
        innerTypeNode = ident("PgText")
        typeNode = if isOptionParam: newTree(nnkBracketExpr, ident("Option"), innerTypeNode) else: innerTypeNode

      let ptypeNorm = stripStars(ptype)
      let argIdxVal = cuint(argPos)
      let argIdxNode = newIntLitNode(argPos)
      inc argPos

      let isEnumParam = isEnumType(ptypeNorm)
      let isDistinctParam = isDistinctType(ptypeNorm)
      let elemSeqStr = if ptypeNorm.startsWith("seq["): stripStars(ptypeNorm[4 .. ^2]) else: ""
      let isEnumOrDistinctSeq = elemSeqStr.len > 0 and (isEnumType(elemSeqStr) or isDistinctType(elemSeqStr))
      let isKnownScalar = isBuiltinParamOrSeq(ptypeNorm) or isEnumParam or isDistinctParam or isEnumOrDistinctSeq

      let rawFetch = wrapCtxCloneExpr(
        buildRawParamFetch(ptypeNorm, innerTypeNode, argIdxNode, forOption = isOptionParam),
        ptypeNorm,
        cloneInCtx
      )

      var getValue: NimNode
      if isOptionParam:
        getValue = buildNullGuardExpr(argIdxVal, newCall(ident("none"), innerTypeNode), newCall(ident("some"), rawFetch))
      elif defaultNode.kind != nnkEmpty:
        let defVal =
          if isStringType:
            wrapCtxCloneExpr(newCall(bindSym("toPgText"), defaultNode), "PgText", cloneInCtx)
          else:
            defaultNode
        getValue = buildNullGuardExpr(argIdxVal, defVal, rawFetch)
      else:
        let zeroVal = zeroExprForType(ptypeNorm, typeNode)
        getValue =
          if zeroVal.kind != nnkEmpty: buildNullGuardExpr(argIdxVal, zeroVal, rawFetch)
          else: rawFetch

      if isOptionParam:
        if isKnownScalar:
          varSection.add(newIdentDefs(ident(pvar), typeNode, getValue))
        else:
          let rawOptFetch = buildNullGuardExpr(
            argIdxVal,
            newCall(ident("none"), innerTypeNode),
            newCall(ident("some"), newCall(newTree(nnkBracketExpr, bindSym("tupleHeaderToObject"), innerTypeNode), rawFetch))
          )
          varSection.add(newIdentDefs(ident(pvar), typeNode, rawOptFetch))
      elif isKnownScalar:
        varSection.add(newIdentDefs(ident(pvar), typeNode, getValue))
      elif ptypeNorm.startsWith("seq["):
        let innerElemTypeNode = typeNode[1]
        let callObjSeq = newCall(newTree(nnkBracketExpr, bindSym("seqTupleHeaderToObjects"), innerElemTypeNode), newCall(bindSym("getDatum"), argIdxNode))
        varSection.add(newIdentDefs(ident(pvar), typeNode, callObjSeq))
      else:
        let callObj = newCall(newTree(nnkBracketExpr, bindSym("tupleHeaderToObject"), typeNode), getValue)
        varSection.add(newIdentDefs(ident(pvar), typeNode, callObj))

  if addUserResult and fn.params.len > 0 and fn.params[0].kind != nnkEmpty and
      stripStars(fn.params[0].repr).toLowerAscii != "void":
    varSection.add(newIdentDefs(nnkPragmaExpr.newTree(ident("userResult"), newTree(nnkPragma, ident("used"))), fn.params[0], newEmptyNode()))

# -----------------------------------------------------------------------------
# Datum Marshaling (delegating built-ins & arrays to `codec` / `arrays`)
# -----------------------------------------------------------------------------

proc buildSafeCStringDatumExpr(valExpr: NimNode): NimNode {.compileTime.} =
  ## Encodes a `cstring`-convertible expression into a PostgreSQL `cstring` `Datum`
  ## via `pstrdup`, guarding against `nil` pointers to avoid `strlen(NULL)` crashes.
  let csSym = genSym(nskLet, "pgxCsOut")
  let csGetDatum = bindSym("CStringGetDatum")
  let pstrdupSym = bindSym("pstrdup")
  quote do:
    block:
      let `csSym` = cstring(`valExpr`)
      if `csSym` == nil:
        `csGetDatum`(nil)
      else:
        `csGetDatum`(`pstrdupSym`(`csSym`))

proc buildDatumConvExpr*(typeStr: string, valExpr: NimNode, isPgxOutput: bool = false): NimNode {.compileTime.} =
  ## Builds the AST expression encoding `valExpr` of Nim type `typeStr` into a
  ## PostgreSQL `Datum`. Delegates scalars, `Pg*`, and JSONB to `codec.toDatum`
  ## with explicit target-width casts so literals (e.g. `1.5` in `float32`)
  ## encode with exact PostgreSQL bit width.
  if isPgxOutput:
    return buildSafeCStringDatumExpr(valExpr)
  let clean = stripStars(typeStr)
  if isDistinctType(clean):
    let baseStr = distinctBaseTypeStr(clean)
    return buildDatumConvExpr(baseStr, newCall(ident(baseStr), valExpr), isPgxOutput = false)
  if isEnumType(clean):
    return newCall(bindSym("enumToDatum"), valExpr)
  case clean
  of "cstring":
    buildSafeCStringDatumExpr(valExpr)
  of "PgText":
    newCall(bindSym("toDatum"), valExpr)
  of "string", "Text":
    newCall(bindSym("toDatum"), newCall(ident("string"), valExpr))
  of "PgBytea", "PgUuid", "PgDate", "PgTimestamp", "PgTimestampTz", "PgInterval", "PgNumeric":
    newCall(bindSym("toDatum"), valExpr)
  of "JsonNode", "Json", "json", "Jsonb", "jsonb":
    newCall(bindSym("encodeJsonNode"), valExpr)
  of "JsonbView", "PgJsonb":
    newCall(bindSym("encodeJsonbView"), valExpr)
  of "int32", "cint":
    newCall(bindSym("toDatum"), newCall(ident("int32"), valExpr))
  of "int", "int64", "clonglong":
    newCall(bindSym("toDatum"), newCall(ident("int64"), valExpr))
  of "int16", "cshort":
    newCall(bindSym("toDatum"), newCall(ident("int16"), valExpr))
  of "int8":
    newCall(bindSym("toDatum"), newCall(ident("int8"), valExpr))
  of "uint32", "cuint", "Oid":
    newCall(bindSym("toDatum"), newCall(bindSym("Oid"), valExpr))
  of "uint", "uint64", "culonglong":
    newCall(bindSym("toDatum"), newCall(ident("uint64"), valExpr))
  of "uint16", "cushort":
    newCall(bindSym("toDatum"), newCall(ident("uint16"), valExpr))
  of "uint8":
    newCall(bindSym("toDatum"), newCall(ident("uint8"), valExpr))
  of "float32", "cfloat":
    newCall(bindSym("toDatum"), newCall(ident("float32"), valExpr))
  of "float", "float64", "cdouble":
    newCall(bindSym("toDatum"), newCall(ident("float64"), valExpr))
  of "bool":
    newCall(bindSym("toDatum"), newCall(ident("bool"), valExpr))
  of "char":
    newCall(bindSym("toDatum"), newCall(ident("cchar"), valExpr))
  of "PgVector[float64]", "PgVector[float]":
    newCall(bindSym("returnPgVectorFloat64"), valExpr)
  of "PgVector[float32]":
    newCall(bindSym("returnPgVectorFloat32"), valExpr)
  of "PgVector[int32]":
    newCall(bindSym("returnPgVectorInt32"), valExpr)
  of "PgVector[int64]", "PgVector[int]":
    newCall(bindSym("returnPgVectorInt64"), valExpr)
  of "PgVector[int16]":
    newCall(bindSym("returnPgVectorInt16"), valExpr)
  of "PgVector[bool]":
    newCall(bindSym("returnPgVectorBool"), valExpr)
  else:
    newCall(bindSym("objectToDatum"), valExpr)

proc buildArgDatumExpr*(typeStr: string, valExpr: NimNode): NimNode {.compileTime.} =
  ## Converts an exported UDF stub argument (including `seq[T]` arrays) into a
  ## PostgreSQL `Datum`, delegating built-in arrays to `arrays.toPgArray`.
  let clean = stripStars(typeStr)
  if clean.startsWith("seq[") and clean.endsWith("]"):
    let elemClean = stripStars(clean[4 .. ^2])
    if isEnumType(elemClean):
      return newCall(bindSym("returnArrayEnum"), valExpr)
    if isDistinctType(elemClean):
      let baseStr = distinctBaseTypeStr(elemClean)
      let baseIdent = ident(baseStr)
      let seqValSym = genSym(nskLet, "pgxDistSrc")
      let mappedSym = genSym(nskVar, "pgxDistArr")
      let idxSym = genSym(nskForVar, "pgxDistIdx")
      let mappedExpr = buildArgDatumExpr("seq[" & baseStr & "]", mappedSym)
      return quote do:
        block:
          let `seqValSym` = `valExpr`
          var `mappedSym` = newSeq[`baseIdent`](`seqValSym`.len)
          for `idxSym` in 0 ..< `seqValSym`.len:
            `mappedSym`[`idxSym`] = `baseIdent`(`seqValSym`[`idxSym`])
          `mappedExpr`
    case elemClean
    of "PgText":
      let seqValSym = genSym(nskLet, "pgxTxtSrc")
      let mappedSym = genSym(nskVar, "pgxTxtArr")
      let idxSym = genSym(nskForVar, "pgxTxtIdx")
      let toPgArraySym = bindSym("toPgArray")
      return quote do:
        block:
          let `seqValSym` = `valExpr`
          var `mappedSym` = newSeq[string](`seqValSym`.len)
          for `idxSym` in 0 ..< `seqValSym`.len:
            `mappedSym`[`idxSym`] = $(`seqValSym`[`idxSym`])
          `toPgArraySym`(`mappedSym`)
    of "int32", "cint", "int", "int64", "clonglong",
       "uint32", "cuint", "Oid", "uint", "uint64", "culonglong",
       "float64", "float", "cdouble", "float32", "cfloat",
       "int16", "cshort", "bool", "string", "Text",
       "PgUuid", "PgBytea", "PgDate", "PgTimestamp", "PgTimestampTz",
       "PgInterval", "PgNumeric", "JsonNode", "Json", "json", "Jsonb", "jsonb",
       "JsonbView", "PgJsonb":
      return newCall(bindSym("toPgArray"), valExpr)
    else:
      return newCall(bindSym("packObjectSeq"), valExpr)
  buildDatumConvExpr(clean, valExpr, isPgxOutput = false)

proc buildDatumToNimExpr*(typeStr: string, typeNode: NimNode, datumExpr: NimNode, isOutputFn: bool = false): NimNode {.compileTime.} =
  ## Builds the AST expression decoding a returned PostgreSQL `Datum` into the
  ## callee's Nim return type, delegating built-ins to `codec.fromDatum`.
  let clean = stripStars(typeStr)
  if isOutputFn and clean in ["string", "Text"]:
    let csSym = genSym(nskLet, "pgxOutCs")
    let resSym = genSym(nskVar, "pgxOutStr")
    let datumGetCs = bindSym("DatumGetCString")
    let safePfreeSym = bindSym("safePfree")
    return quote do:
      block:
        let `csSym` = `datumGetCs`(`datumExpr`)
        var `resSym` = ""
        if `csSym` != nil:
          `resSym` = $`csSym`
          `safePfreeSym`(`csSym`)
        `resSym`
  if isDistinctType(clean):
    let baseStr = distinctBaseTypeStr(clean)
    return newCall(typeNode, buildDatumToNimExpr(baseStr, ident(baseStr), datumExpr, isOutputFn = false))
  if isEnumType(clean):
    return newCall(newTree(nnkBracketExpr, bindSym("oidToEnum"), typeNode),
                   newCall(bindSym("DatumGetObjectId"), datumExpr))
  case clean
  of "int", "int32", "cint", "int64", "clonglong", "int16", "cshort", "int8",
     "uint", "uint32", "cuint", "Oid", "uint64", "culonglong", "uint16", "cushort", "uint8",
     "float", "float32", "cfloat", "float64", "cdouble", "bool", "char",
     "PgText", "cstring", "PgBytea", "PgUuid", "PgDate", "PgTimestamp",
     "PgTimestampTz", "PgInterval", "PgNumeric":
    newCall(bindSym("fromDatum"), typeNode, datumExpr)
  of "string", "Text":
    newCall(ident("$"), newCall(bindSym("getPgText"), datumExpr))
  of "JsonNode", "Json", "json", "Jsonb", "jsonb":
    newCall(bindSym("decodeJsonNode"), datumExpr)
  of "JsonbView", "PgJsonb":
    newCall(bindSym("decodeJsonbView"), datumExpr)
  of "PgVector[float64]", "PgVector[float]":
    newCall(bindSym("getPgVectorFloat64"), datumExpr)
  of "PgVector[float32]":
    newCall(bindSym("getPgVectorFloat32"), datumExpr)
  of "PgVector[int32]":
    newCall(bindSym("getPgVectorInt32"), datumExpr)
  of "PgVector[int64]", "PgVector[int]":
    newCall(bindSym("getPgVectorInt64"), datumExpr)
  of "PgVector[int16]":
    newCall(bindSym("getPgVectorInt16"), datumExpr)
  of "PgVector[bool]":
    newCall(bindSym("getPgVectorBool"), datumExpr)
  else:
    newCall(
      newTree(nnkBracketExpr, bindSym("tupleHeaderToObject"), typeNode),
      newCall(bindSym("DatumGetHeapTupleHeader"), datumExpr)
    )

# -----------------------------------------------------------------------------
# Exported Typed DirectFunctionCall Stub Builder
# -----------------------------------------------------------------------------

proc buildDirectCallWrapper*(
  fn: NimNode,
  fnBaseName: string,
  cSym: string,
  flags: RoutinePragmaFlags
): tuple[fwdDecl: NimNode, implDecl: NimNode] {.compileTime.} =
  ## Builds an exported typed Nim stub + forward declaration routing inter-UDF
  ## calls through PostgreSQL `DirectFunctionCall*` / `pgxDirectCall0` / `pgxDirectCallN`.
  var stubParams = newNimNode(nnkFormalParams)
  let retTypeNode = if fn.params.len > 0: fn.params[0].copyNimTree() else: newEmptyNode()
  stubParams.add(retTypeNode)

  let retTypeStr = if retTypeNode.kind != nnkEmpty: stripStars(retTypeNode.repr) else: ""
  let isVoid = retTypeStr.len == 0 or retTypeStr.toLowerAscii == "void"
  let isOptionReturn = retTypeNode.kind == nnkBracketExpr and retTypeNode[0].repr == "Option"
  let optInnerType = if isOptionReturn: retTypeNode[1].copyNimTree() else: newEmptyNode()
  let optInnerStr = if isOptionReturn: stripStars(optInnerType.repr) else: ""

  type ParamMeta = tuple[pIdent: NimNode, isOption: bool, innerTypeStr: string]
  var flatParams: seq[ParamMeta] = @[]
  var hasAnyOptionParam = false

  for i in 1 ..< fn.params.len:
    let identDef = fn.params[i]
    if identDef.kind != nnkIdentDefs or identDef.len < 3:
      stubParams.add(identDef.copyNimTree())
      continue
    let pTypeNode = identDef[^2].copyNimTree()
    let pDefault = identDef[^1].copyNimTree()
    let isOpt = pTypeNode.kind == nnkBracketExpr and pTypeNode[0].repr == "Option"
    if isOpt:
      hasAnyOptionParam = true
    let innerNode = if isOpt: pTypeNode[1] else: pTypeNode
    let innerStr = stripStars(innerNode.repr)

    var newDef = newNimNode(nnkIdentDefs)
    for nameIdx in 0 ..< identDef.len - 2:
      let cleanIdent = ident(stripStars(identDef[nameIdx].repr))
      newDef.add(cleanIdent)
      flatParams.add((pIdent: cleanIdent, isOption: isOpt, innerTypeStr: innerStr))
    newDef.add(pTypeNode)
    newDef.add(pDefault)
    stubParams.add(newDef)

  let stubPragmas =
    if flags.isImmutable or flags.isStable:
      buildEffectPragmas([], flags)
    else:
      var p = buildEffectPragmas([], flags)
      p.add(newColonExpr(ident("tags"), newTree(nnkBracket, bindSym("DbWriteEffect"))))
      p

  let cSymIdent = ident(cSym)
  let retDatumSym = genSym(nskLet, "pgxRetDatum")
  let retIsNullSym = genSym(nskVar, "pgxRetIsNull")
  let retIsNullArg = if isOptionReturn: newCall(ident("addr"), retIsNullSym) else: newNilLit()
  let direct0Sym = bindSym("pgxDirectCall0")
  let directNSym = bindSym("pgxDirectCallN")
  let datumTySym = bindSym("Datum")

  var coreStmts = newStmtList()
  if isOptionReturn:
    coreStmts.add quote do:
      var `retIsNullSym` = false

  let nargs = flatParams.len
  if nargs == 0:
    coreStmts.add quote do:
      let `retDatumSym` = `direct0Sym`(cast[pointer](`cSymIdent`), `retIsNullArg`)
  elif nargs <= 9 and not hasAnyOptionParam and not isOptionReturn:
    var dfcArgs: seq[NimNode] = @[newTree(nnkCast, bindSym("PGType"), cSymIdent)]
    for pm in flatParams:
      dfcArgs.add buildArgDatumExpr(pm.innerTypeStr, pm.pIdent)
    coreStmts.add newLetStmt(retDatumSym, newCall(bindBasicSym("DirectFunctionCall" & $nargs), dfcArgs))
  else:
    let argsArrSym = genSym(nskVar, "pgxArgs")
    let nullsArrSym = genSym(nskVar, "pgxNulls")
    let nLit = newLit(nargs)
    coreStmts.add quote do:
      var `argsArrSym`: array[`nLit`, `datumTySym`]
      var `nullsArrSym`: array[`nLit`, bool]
    for idx, pm in flatParams:
      let idxLit = newLit(idx)
      let paramId = pm.pIdent
      if pm.isOption:
        let convGet = buildArgDatumExpr(pm.innerTypeStr, newDotExpr(paramId, ident("get")))
        coreStmts.add quote do:
          if `paramId`.isNone:
            `nullsArrSym`[`idxLit`] = true
            `argsArrSym`[`idxLit`] = `datumTySym`(0)
          else:
            `nullsArrSym`[`idxLit`] = false
            `argsArrSym`[`idxLit`] = `convGet`
      else:
        let convVal = buildArgDatumExpr(pm.innerTypeStr, paramId)
        coreStmts.add quote do:
          `nullsArrSym`[`idxLit`] = false
          `argsArrSym`[`idxLit`] = `convVal`
    coreStmts.add quote do:
      let `retDatumSym` = `directNSym`(
        cast[pointer](`cSymIdent`),
        cint(`nLit`),
        addr `argsArrSym`[0],
        addr `nullsArrSym`[0],
        `retIsNullArg`
      )

  if isVoid:
    coreStmts.add newTree(nnkDiscardStmt, retDatumSym)
  elif isOptionReturn:
    let unpackedSome = buildDatumToNimExpr(optInnerStr, optInnerType, retDatumSym, flags.isOutputFn)
    coreStmts.add quote do:
      if `retIsNullSym`:
        none(`optInnerType`)
      else:
        some(`unpackedSome`)
  else:
    coreStmts.add buildDatumToNimExpr(retTypeStr, retTypeNode, retDatumSym, flags.isOutputFn)

  let exportName = nnkPostfix.newTree(ident("*"), ident(fnBaseName))
  let fwdDecl = newTree(
    nnkProcDef, exportName, newEmptyNode(), newEmptyNode(),
    stubParams, stubPragmas, newEmptyNode(), newEmptyNode()
  )
  var implDecl = fwdDecl.copyNimTree()
  implDecl[6] = buildCastEffectBlock(flags, coreStmts)
  (fwdDecl: fwdDecl, implDecl: implDecl)
