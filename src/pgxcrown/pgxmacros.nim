import std/[macros, strutils, macrocache]

const 
  pgxFunctions = CacheTable"pgxfn"
  pgxOverloadedNames = CacheTable"pgxoverloaded"
  pgxScalarNames = CacheTable"pgxscalar"
  pgxSrfNames = CacheTable"pgxsrf"
  pgxVarDecl   = CacheTable"pgxvar"
  pgxEnums     = CacheTable"pgxenum"
  pgxDistinct  = CacheTable"pgxDistinct"
  pgxTupleConstr     = CacheTable"pgxTupleConstr"
  pgxObjectTy        = CacheTable"pgxObjectTy"
  currentPGXCustomType = CacheTable"pgxcustomtype"
  anonTuplConstr = CacheTable"anonTuplConstr"  

var 
  cacheIteration {.compileTime.} = 0
  fnIdx {.compileTime.} = 0

proc stripStars(s: string): string {.compileTime.} =
  s.strip(chars = {'*'}).strip()

proc cachePutIfAbsent(tbl: CacheTable, key: string, val: NimNode) {.compileTime.} =
  if key notin tbl:
    tbl[key] = val

proc bindBasicSym(name: string): NimNode {.compileTime.} =
  ## Resolves internal `basic` / `pg_abi` symbols hygienically via `bindSym`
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

proc checkPgxTypeDef(dt: string): string =
  var idx: string = $cacheIteration & "type"
  if dt in pgxEnums:
    currentPGXCustomType[idx] = ident("enum")
    result = "getOid"
  elif dt in pgxDistinct:
    currentPGXCustomType[idx] = ident("distinct")
    result = "getDatum"
  elif dt.startsWith("seq["):
    result = "getArrayHeapTuples"
  else:
    currentPGXCustomType[idx] = ident("object")
    result = "getHeapTupleHeader"

proc checkNimTypeDef(dt: string): string =
  result = dt

template NimTypes(dt: string): string =
  case dt
  of "int", "int64": "clonglong"
  of "int32": "cint"
  of "int16": "cshort"
  of "int8": "int8"
  of "uint", "uint64": "culonglong"
  of "uint32": "cuint"
  of "float", "float64": "cdouble"
  of "float32": "cfloat"
  of "uint16": "cushort"
  of "uint8": "uint8"
  of "char": "cchar"
  of "bool": "bool"
  of "string": "string"
  of "cstring": "cstring"
  of "PgText": "PgText"
  of "PgBytea": "PgBytea"
  of "PgUuid": "PgUuid"
  of "PgDate": "PgDate"
  of "PgTimestamp": "PgTimestamp"
  of "PgTimestampTz": "PgTimestampTz"
  of "PgInterval": "PgInterval"
  of "PgNumeric": "PgNumeric"
  of "JsonNode", "Json", "json", "Jsonb", "jsonb": "JsonNode"
  else: 
    checkNimTypeDef(dt)

template PgxToNim(dt: string): string =
  case dt
  of "int", "int64": "getInt64"
  of "int32": "getInt32"
  of "int16": "getInt16"
  of "int8": "getInt8"
  of "uint16": "getUInt16"
  of "uint8": "getUInt8"
  of "uint", "uint64": "getUInt64"
  of "char": "getChar"
  of "bool": "getBool"
  of "uint32": "getUInt32"
  of "float", "float64": "getFloat8"
  of "float32": "getFloat4"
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
  of "seq[int]", "seq[int64]": "getArrayInt64"
  of "seq[int32]": "getArrayInt32"
  of "seq[float]", "seq[float32]", "seq[float64]": "getArrayFloat64"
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
    if dt.startsWith("seq["):
      "getArrayHeapTuples"
    else:
      checkPgxTypeDef(dt)

proc isDatumFetchedParam(dt: string): bool {.compileTime.} =
  dt in [
    "PgText", "PgBytea", "PgUuid", "PgDate", "PgTimestamp",
    "PgTimestampTz", "PgInterval", "PgNumeric",
    "JsonNode", "Json", "json", "Jsonb", "jsonb"
  ] or dt.startsWith("seq[") or dt.startsWith("PgVector[")

proc isBuiltinParamOrSeq(dt: string): bool {.compileTime.} =
  dt in [
    "int", "int32", "int16", "int8", "int64", "char", "bool",
    "uint", "uint32", "uint16", "uint8", "uint64",
    "float", "float32", "float64", "string", "cstring",
    "PgText", "PgBytea", "PgUuid", "PgDate", "PgTimestamp",
    "PgTimestampTz", "PgInterval", "PgNumeric",
    "JsonNode", "Json", "json", "Jsonb", "jsonb",
    "seq[int]", "seq[int32]", "seq[int64]", "seq[float]", "seq[float32]",
    "seq[float64]", "seq[bool]", "seq[string]",
    "seq[PgUuid]", "seq[PgBytea]", "seq[PgDate]", "seq[PgTimestamp]",
    "seq[PgTimestampTz]", "seq[PgInterval]", "seq[PgNumeric]",
    "seq[JsonNode]", "seq[Jsonb]", "seq[jsonb]"
  ] or dt.startsWith("PgVector[")

proc zeroExprForType(dt: string, typeNode: NimNode): NimNode {.compileTime.} =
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
  of "int16": newLit(int16(0))
  of "int8": newLit(int8(0))
  of "int64": newLit(int64(0))
  of "uint": newLit(uint(0))
  of "uint32": newLit(uint32(0))
  of "uint16": newLit(uint16(0))
  of "uint8": newLit(uint8(0))
  of "uint64": newLit(uint64(0))
  of "float": newLit(float(0.0))
  of "float32": newLit(float32(0.0))
  of "float64": newLit(float64(0.0))
  of "JsonNode", "Json", "json", "Jsonb", "jsonb": newCall(ident("newJNull"))
  else:
    if dt.startsWith("seq["):
      newTree(nnkPrefix, ident("@"), newTree(nnkBracket, newSeq[NimNode]()))
    elif dt.startsWith("PgVector["):
      newTree(nnkObjConstr, typeNode)
    elif dt in pgxEnums:
      newCall(ident("default"), ident(dt))
    elif dt in pgxDistinct:
      newCall(ident("default"), ident(dt))
    else:
      newEmptyNode()

proc buildRawParamFetch(dt: string, typeNode: NimNode, argIdxNode: NimNode, forOption: bool): NimNode {.compileTime.} =
  if dt in pgxEnums:
    return newCall(newTree(nnkBracketExpr, ident("oidToEnum"), ident(dt)),
                   newCall(bindSym("getOid"), argIdxNode))
  if dt in pgxDistinct:
    let baseStr = stripStars(pgxDistinct[dt].repr)
    if baseStr == "string":
      let txtFetch = newCall(ident("$"), newCall(ident("getPgText"), newCall(bindSym("getDatum"), argIdxNode)))
      return newCall(ident(dt), txtFetch)
    let baseFetch = buildRawParamFetch(baseStr, ident(baseStr), argIdxNode, forOption = true)
    return newCall(ident(dt), baseFetch)
  if dt.startsWith("seq["):
    let elemStr = stripStars(dt[4 .. ^2])
    if elemStr in pgxEnums:
      return newCall(newTree(nnkBracketExpr, ident("getArrayEnum"), ident(elemStr)),
                     newCall(bindSym("getDatum"), argIdxNode))
    elif elemStr in pgxDistinct:
      let baseStr = stripStars(pgxDistinct[elemStr].repr)
      let baseSeqType = "seq[" & baseStr & "]"
      let baseSeqFetch = buildRawParamFetch(baseSeqType, newTree(nnkBracketExpr, ident("seq"), ident(baseStr)), argIdxNode, forOption = false)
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
  let f = PgxToNim(dt)
  if isDatumFetchedParam(dt):
    newCall(bindBasicSym(f), [newCall(bindSym("getDatum"), [argIdxNode])])
  elif dt != "string":
    if (forOption and dt in ["int", "int32", "int16", "int8", "uint", "uint32", "uint16", "uint8", "int64", "uint64", "float", "float32", "float64", "bool", "char"]) or
       dt in ["int", "uint", "float"]:
      newCall(typeNode, [newCall(bindBasicSym(f), [argIdxNode])])
    else:
      newCall(bindBasicSym(f), [argIdxNode])
  else:
    newCall(ident("$"), [newCall(bindBasicSym(f), [newCall(bindSym("getDatum"), [argIdxNode])])])


proc ReplyWithPgxTypes(dt: string): string =
  case dt
  of "cint", "int32": "Int32"
  of "int", "int64": "Int64"
  of "cfloat", "float32": "Float4"
  of "cdouble", "float", "float64": "Float8"
  else: "unknown"

proc ReplyLiteralsWithPgxTypes(dt: NimNode): string =
  case dt.kind:
  of nnkIntLit, nnkInt32Lit: "Int32"
  of nnkInt16Lit: "Int16"
  of nnkUInt32Lit: "UInt32"
  of nnkUInt16Lit: "UInt16"
  of nnkFloatLit, nnkFloat32Lit: "Float4"
  of nnkFloat64Lit: "Float8"
  else: ""

proc isLegacyReturnCall(node: NimNode): bool {.compileTime.} =
  ## Recognizes legacy PostgreSQL return templates (`returnNull`, `returnInt32`, ...,
  ## `SRF_RETURN_*`) so `hasReturn` and `isStatement` treat them as terminal returns.
  if node.kind notin {nnkCall, nnkCommand} or node.len == 0:
    return false
  let callee =
    if node[0].kind == nnkDotExpr and node[0].len >= 2: node[0][1]
    else: node[0]
  if callee.kind notin {nnkIdent, nnkSym}:
    return false
  let norm = callee.strVal.replace("_", "").toLowerAscii()
  norm in [
    "returnnull",
    "returnint32", "returnint16", "returnuint32", "returnuint16",
    "returnbool", "returnfloat4", "returnfloat8",
    "returnvarchar", "returncstring",
    "srfreturnnext", "srfreturnnextnull", "srfreturndone"
  ]

proc hasReturn(node: NimNode): bool =
  case node.kind
  of nnkReturnStmt, nnkRaiseStmt:
    return true
  of nnkCall, nnkCommand:
    return isLegacyReturnCall(node)
  of nnkStmtList, nnkStmtListExpr, nnkBlockStmt:
    if node.len > 0:
      return hasReturn(node[^1])
    return false
  of nnkTryStmt:
    if node.len == 0 or not hasReturn(node[0]):
      return false
    for i in 1 ..< node.len:
      let branch = node[i]
      if branch.kind == nnkExceptBranch:
        if branch.len == 0 or not hasReturn(branch[^1]):
          return false
    return true
  of nnkIfStmt, nnkIfExpr:
    var hasElse = false
    for branch in node:
      if branch.kind in {nnkElse, nnkElseExpr}:
        hasElse = true
      if branch.len == 0 or not hasReturn(branch[^1]):
        return false
    return hasElse
  of nnkCaseStmt:
    if node.len <= 1:
      return false
    for i in 1 ..< node.len:
      let branch = node[i]
      if branch.len == 0 or not hasReturn(branch[^1]):
        return false
    return true
  else:
    return false



template map_enums_params(pvar, ptype) =
  var ncall = newCall(bindSym("enumOidToString"), [ident(pvar & "_oid")])

  var 
    genericPart = nnkBracketExpr.newTree(ident("parseEnum"),ident(ptype))
    parseEnumCall = nnkCall.newTree(genericPart, ncall, ident("PgxUnknownValue"))

  varSection.add newIdentDefs(ident(pvar), ident(ptype))
  asgnSection.add(ident(pvar), parseEnumCall)
  pvar = pvar & "_oid"


template map_tuplec_params(pvar, ptype, param) =
  var tupvar = ident("tupDesc" & $cacheIteration & "fn" & $fnIdx)

  varSection.add newIdentDefs(tupvar, ident("TupleDesc"), newEmptyNode())
  varSection.add param

  anonTuplConstr[tupvar.repr] = newCall(ident("DecrTupleDescRefCount"), [tupvar])
 
  var treestmt = newNimNode(nnkStmtList)

  var callTupDescLookup = newCall(ident("getTupleDesc"), [ident(pvar & "th")])
  var asgn1 = newNimNode(nnkAsgn).add(tupvar, callTupDescLookup)

  treestmt.add(asgn1)

  var i = 0
  var formalParam: NimNode
  let paramTypeStr = param[1].repr
  let objKey = if paramTypeStr in pgxObjectTy: paramTypeStr
               elif (paramTypeStr & "*") in pgxObjectTy: (paramTypeStr & "*")
               else: ""
  let tupKey = if paramTypeStr in pgxTupleConstr: paramTypeStr
               elif (paramTypeStr & "*") in pgxTupleConstr: (paramTypeStr & "*")
               else: ""

  if tupKey.len > 0:
    formalParam = pgxTupleConstr[tupKey][2]
  elif objKey.len > 0:
    formalParam = pgxObjectTy[objKey][2]
  
  if formalParam.kind == nnkTupleConstr:
    for dtype in formalParam:
      let 
        pgIdx = newLit((i + 1).int16)
        nimIdx = newLit(i)
      
        call = nnkAsgn.newTree(
          nnkBracketExpr.newTree(ident(pvar), nimIdx),
          nnkCall.newTree(
            nnkBracketExpr.newTree(ident("get_tuple_attr"), dtype),
            ident(pvar & "th"),
            tupvar,
          pgIdx))
  
      treestmt.add(call)
      i += 1

    pvar = pvar & "th"
    asgnMultiple.add treestmt

  elif formalParam.kind == nnkObjectTy:
    for dtype in formalParam[2]:
      let pgIdx = newLit((i+1).int16)
      let call = nnkAsgn.newTree(
        nnkDotExpr.newTree(
          ident(pvar),
          dtype[0]
        ),
        nnkCall.newTree(
        nnkBracketExpr.newTree(ident("get_tuple_attr"), dtype[1]),
        ident(pvar & "th"),
        tupvar, pgIdx
      ))
      treestmt.add(call)
      i += 1

    pvar = pvar & "th"
    asgnMultiple.add treestmt

template map_seq_tuplec_params(pvar, elemTypeStr, param, argIdxNode) =
  var thSeqVar = ident(pvar & "ThSeq")
  var tupvar = ident("tupDesc" & $cacheIteration & "fn" & $fnIdx)
  
  varSection.add newIdentDefs(thSeqVar, newTree(nnkBracketExpr, ident("seq"), ident("HeapTupleHeader")), newCall(ident("getArrayHeapTuples"), newCall(bindSym("getDatum"), argIdxNode)))
  varSection.add newIdentDefs(ident(pvar), param[^2], newCall(newTree(nnkBracketExpr, ident("newSeq"), ident(elemTypeStr)), newDotExpr(thSeqVar, ident("len"))))

  var treestmt = newNimNode(nnkStmtList)
  var loopIdx = ident("seqIdx" & $cacheIteration)

  var formalParam: NimNode
  let objKey = if elemTypeStr in pgxObjectTy: elemTypeStr
               elif (elemTypeStr & "*") in pgxObjectTy: (elemTypeStr & "*")
               else: ""
  let tupKey = if elemTypeStr in pgxTupleConstr: elemTypeStr
               elif (elemTypeStr & "*") in pgxTupleConstr: (elemTypeStr & "*")
               else: ""

  if tupKey.len > 0:
    formalParam = pgxTupleConstr[tupKey][2]
  elif objKey.len > 0:
    formalParam = pgxObjectTy[objKey][2]

  var loopBody = newNimNode(nnkStmtList)
  let itemTh = ident("itemTh")
  loopBody.add newTree(nnkLetSection, newIdentDefs(itemTh, ident("HeapTupleHeader"), newTree(nnkBracketExpr, thSeqVar, loopIdx)))

  var ifStmt = newNimNode(nnkIfExpr)
  var ifBody = newNimNode(nnkStmtList)

  let tupDescCall = newCall(ident("getTupleDesc"), itemTh)
  ifBody.add newTree(nnkLetSection, newIdentDefs(tupvar, ident("TupleDesc"), tupDescCall))

  var fieldIdx = 0
  if formalParam != nil and formalParam.kind == nnkTupleConstr:
    for dtype in formalParam:
      let pgIdx = newLit((fieldIdx + 1).int16)
      let nimIdx = newLit(fieldIdx)
      let rawDatum = newCall(newTree(nnkBracketExpr, ident("get_tuple_attr"), ident("Datum")), itemTh, tupvar, pgIdx)
      let ftypeStr = dtype.repr
      let typedVal = case ftypeStr
        of "int32", "cint": newCall(bindSym("DatumGetInt32"), rawDatum)
        of "int", "int64": newCall(bindSym("DatumGetInt64"), rawDatum)
        of "float", "float64": newCall(bindSym("DatumGetFloat8"), rawDatum)
        of "bool": newCall(bindSym("DatumGetBool"), rawDatum)
        of "string": newCall(ident("$"), newCall(ident("getTupleStringAttr"), itemTh, tupvar, pgIdx))
        else: rawDatum
      ifBody.add newTree(nnkAsgn, newTree(nnkBracketExpr, newTree(nnkBracketExpr, ident(pvar), loopIdx), nimIdx), typedVal)
      fieldIdx += 1
  elif formalParam != nil and formalParam.kind == nnkObjectTy:
    let recordFields = formalParam[2]
    for identDefs in recordFields:
      for fieldNameNode in identDefs[0 .. ^3]:
        let fieldNameIdent = if fieldNameNode.kind == nnkPostfix: fieldNameNode[1] else: fieldNameNode
        let fieldType = identDefs[^2]
        let ftypeStr = fieldType.repr
        let pgIdx = newLit((fieldIdx + 1).int16)
        let rawDatum = newCall(newTree(nnkBracketExpr, ident("get_tuple_attr"), ident("Datum")), itemTh, tupvar, pgIdx)
        let typedVal = case ftypeStr
          of "int32", "cint": newCall(bindSym("DatumGetInt32"), rawDatum)
          of "int", "int64": newCall(bindSym("DatumGetInt64"), rawDatum)
          of "float", "float64": newCall(bindSym("DatumGetFloat8"), rawDatum)
          of "bool": newCall(bindSym("DatumGetBool"), rawDatum)
          of "string": newCall(ident("$"), newCall(ident("getTupleStringAttr"), itemTh, tupvar, pgIdx))
          else: rawDatum
        ifBody.add newTree(nnkAsgn, newDotExpr(newTree(nnkBracketExpr, ident(pvar), loopIdx), fieldNameIdent), typedVal)
        fieldIdx += 1

  ifBody.add newCall(ident("DecrTupleDescRefCount"), tupvar)

  ifStmt.add newTree(nnkElifBranch, newTree(nnkInfix, ident("!="), itemTh, newNilLit()), ifBody)
  loopBody.add ifStmt

  let forLoop = newTree(nnkForStmt, loopIdx, newTree(nnkInfix, ident("..<"), newLit(0), newDotExpr(thSeqVar, ident("len"))), loopBody)
  treestmt.add forLoop
  asgnMultiple.add treestmt

template get_param_type(parameter): string =
  var validType = parameter[1].kind == nnkIdent
  if validType:
    parameter[1].repr
  else:
    parameter[1].kind.repr

template enum_visited(idx): bool = idx in currentPGXCustomType and currentPGXCustomType[idx].repr == "enum"
template tuplec_visited(idx): bool = idx in currentPGXCustomType and currentPGXCustomType[idx].repr == "tupleConstr"
template object_visited(idx): bool = idx in currentPGXCustomType and currentPGXCustomType[idx].repr == "object"

proc wrapCtxCloneExpr(expr: NimNode, dtNorm: string, cloneInCtx: bool): NimNode {.compileTime.} =
  if not cloneInCtx:
    return expr
  case dtNorm
  of "PgText":
    newCall(ident("clonePgTextInCtx"), expr)
  of "PgBytea":
    newCall(ident("toPgBytea"), newCall(ident("toBytes"), expr))
  of "PgNumeric":
    newCall(ident("clonePgNumericInCtx"), expr)
  of "seq[PgBytea]":
    let rawSeq = genSym(nskLet, "rawByteaSeq")
    let resSeq = genSym(nskVar, "clonedByteaSeq")
    let loopIdx = genSym(nskForVar, "idx")
    quote do:
      block:
        let `rawSeq` = `expr`
        var `resSeq` = newSeq[PgBytea](`rawSeq`.len)
        for `loopIdx` in 0 ..< `rawSeq`.len:
          `resSeq`[`loopIdx`] = toPgBytea(toBytes(`rawSeq`[`loopIdx`]))
        `resSeq`
  of "seq[PgNumeric]":
    let rawSeq = genSym(nskLet, "rawNumSeq")
    let resSeq = genSym(nskVar, "clonedNumSeq")
    let loopIdx = genSym(nskForVar, "idx")
    quote do:
      block:
        let `rawSeq` = `expr`
        var `resSeq` = newSeq[PgNumeric](`rawSeq`.len)
        for `loopIdx` in 0 ..< `rawSeq`.len:
          `resSeq`[`loopIdx`] = clonePgNumericInCtx(`rawSeq`[`loopIdx`])
        `resSeq`
  else:
    if dtNorm.startsWith("PgVector["):
      newCall(ident("clonePgVectorInCtx"), expr)
    else:
      expr

proc buildParamDecls(fn: NimNode, varSection: NimNode, cloneInCtx: bool, addUserResult: bool) {.compileTime.} =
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
      var isOptionParam = false
      var innerTypeStr = ""
      var innerTypeNode: NimNode

      if typeNode.kind == nnkBracketExpr and typeNode[0].repr == "Option":
        isOptionParam = true
        innerTypeStr = typeNode[1].repr
        innerTypeNode = typeNode[1]
      else:
        innerTypeStr = typeNode.repr
        innerTypeNode = typeNode

      var ptype = stripStars(innerTypeStr)

      let isNumericSeq = case ptype:
        of "seq[float64]", "seq[float32]", "seq[float]", "seq[int32]", "seq[int]", "seq[int64]", "seq[int16]", "seq[bool]": true
        else: false

      if isNumericSeq:
        case ptype:
        of "seq[float64]", "seq[float]":
          ptype = "PgVector[float64]"
          innerTypeNode = newTree(nnkBracketExpr, ident("PgVector"), ident("float64"))
        of "seq[float32]":
          ptype = "PgVector[float32]"
          innerTypeNode = newTree(nnkBracketExpr, ident("PgVector"), ident("float32"))
        of "seq[int32]":
          ptype = "PgVector[int32]"
          innerTypeNode = newTree(nnkBracketExpr, ident("PgVector"), ident("int32"))
        of "seq[int64]", "seq[int]":
          ptype = "PgVector[int64]"
          innerTypeNode = newTree(nnkBracketExpr, ident("PgVector"), ident("int64"))
        of "seq[int16]":
          ptype = "PgVector[int16]"
          innerTypeNode = newTree(nnkBracketExpr, ident("PgVector"), ident("int16"))
        of "seq[bool]":
          ptype = "PgVector[bool]"
          innerTypeNode = newTree(nnkBracketExpr, ident("PgVector"), ident("bool"))
        else: discard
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

      let isEnumParam = ptypeNorm in pgxEnums
      let isDistinctParam = ptypeNorm in pgxDistinct
      let elemSeqStr = if ptypeNorm.startsWith("seq["): stripStars(ptypeNorm[4 .. ^2]) else: ""
      let isEnumOrDistinctSeq = elemSeqStr.len > 0 and (elemSeqStr in pgxEnums or elemSeqStr in pgxDistinct)
      let isKnownScalar = isBuiltinParamOrSeq(ptypeNorm) or isEnumParam or isDistinctParam or isEnumOrDistinctSeq

      let rawFetch = wrapCtxCloneExpr(
        buildRawParamFetch(ptypeNorm, innerTypeNode, argIdxNode, forOption = isOptionParam),
        ptypeNorm,
        cloneInCtx
      )

      var getValue: NimNode
      if isOptionParam:
        getValue = newTree(nnkIfExpr,
          newTree(nnkElifBranch,
            newCall(bindSym("isArgNull"), newLit(argIdxVal)),
            newCall(ident("none"), innerTypeNode)
          ),
          newTree(nnkElse,
            newCall(ident("some"), rawFetch)
          )
        )
      elif defaultNode.kind != nnkEmpty:
        let defVal =
          if isStringType:
            wrapCtxCloneExpr(newCall(ident("toPgText"), defaultNode), "PgText", cloneInCtx)
          else:
            defaultNode
        getValue = newTree(nnkIfExpr,
          newTree(nnkElifBranch,
            newCall(bindSym("isArgNull"), newLit(argIdxVal)),
            defVal
          ),
          newTree(nnkElse,
            rawFetch
          )
        )
      else:
        let zeroVal = zeroExprForType(ptypeNorm, typeNode)
        if zeroVal.kind != nnkEmpty:
          getValue = newTree(nnkIfExpr,
            newTree(nnkElifBranch,
              newCall(bindSym("isArgNull"), newLit(argIdxVal)),
              zeroVal
            ),
            newTree(nnkElse,
              rawFetch
            )
          )
        else:
          getValue = rawFetch

      if isOptionParam:
        if isKnownScalar:
          varSection.add(newIdentDefs(ident(pvar), typeNode, getValue))
        else:
          let rawOptFetch = newTree(nnkIfExpr,
            newTree(nnkElifBranch,
              newCall(bindSym("isArgNull"), newLit(argIdxVal)),
              newCall(ident("none"), innerTypeNode)
            ),
            newTree(nnkElse,
              newCall(ident("some"), newCall(newTree(nnkBracketExpr, ident("tupleHeaderToObject"), innerTypeNode), rawFetch))
            )
          )
          varSection.add(newIdentDefs(ident(pvar), typeNode, rawOptFetch))
      elif isKnownScalar:
        varSection.add(newIdentDefs(ident(pvar), typeNode, getValue))
      elif ptypeNorm.startsWith("seq["):
        let innerElemTypeNode = typeNode[1]
        let callObjSeq = newCall(newTree(nnkBracketExpr, ident("seqTupleHeaderToObjects"), innerElemTypeNode), newCall(bindSym("getDatum"), argIdxNode))
        varSection.add(newIdentDefs(ident(pvar), typeNode, callObjSeq))
      else:
        let callObj = newCall(newTree(nnkBracketExpr, ident("tupleHeaderToObject"), typeNode), getValue)
        varSection.add(newIdentDefs(ident(pvar), typeNode, callObj))
      cacheIteration += 1

  if addUserResult and fn.params.len > 0 and fn.params[0].kind != nnkEmpty and
      stripStars(fn.params[0].repr).toLowerAscii != "void":
    varSection.add(newIdentDefs(nnkPragmaExpr.newTree(ident("userResult"), newTree(nnkPragma, ident("used"))), fn.params[0], newEmptyNode()))

template move_nim_params_as_locals =
  buildParamDecls(fn, varSection, cloneInCtx = false, addUserResult = true)

template copy_fn_body =
  let body_lines = fn.body.len - 2
  for lines in 0..body_lines:
    rbody.add fn.body[lines]


template call_return_macro(fn_call: string, code: NimNode): NimNode =
  newCall(return_macro, [code])

proc analyzeNode*(code: NimNode, rewriteResult: bool = true): NimNode

proc check_infix_section(code: NimNode, rewriteResult: bool): NimNode =
  result = code
  result[1] = analyzeNode(code[1], rewriteResult)
  result[2] = analyzeNode(code[2], rewriteResult)

proc check_call_section_impl(code: NimNode, rewriteResult: bool): NimNode

proc check_return_section_impl(code: NimNode, rewriteResult: bool): NimNode =
  result = newTree(nnkStmtList)
  for key, value in anonTuplConstr:
    if "fn" & $fnIdx in key:
      let tuple_destructor = anonTuplConstr[key]
      result.add tuple_destructor
  code[0] = analyzeNode(code[0], rewriteResult)
  result.add code

proc check_proc_def(code: NimNode): NimNode =
  if code.len >= 7 and code[^1].kind != nnkEmpty:
    var isImp = false
    if code.pragma.kind != nnkEmpty:
      for p in code.pragma:
        let pName = (if p.kind == nnkExprColonExpr: p[0].repr else: p.repr).toLowerAscii
        if pName == "importc":
          isImp = true
          break
    if not isImp:
      var res = copyNimTree(code)
      res[^1] = newStmtList(
        newCall(ident("checkStackDepth")),
        analyzeNode(code[^1], rewriteResult = false)
      )
      return res
  result = code

proc analyzeNode*(code: NimNode, rewriteResult: bool = true): NimNode =
  result = newNimNode(code.kind)
  case code.kind:
  of nnkVarSection:
    result = newNimNode(code.kind)
    for identdef in code:
      result.add newIdentDefs(identdef[0], identdef[1], analyzeNode(identdef[2], rewriteResult))
  of nnkAsgn:
    result = code
    result[0] = analyzeNode(code[0], rewriteResult)
    result[1] = analyzeNode(code[1], rewriteResult)
  of nnkCall:
    if code[0].repr == "echo":
      result = newCall(ident("report"), [ident("notice"), analyzeNode(code[1], rewriteResult)])
    else:
      result = check_call_section_impl(code, rewriteResult)
  of nnkCommand:
    if code[0].repr == "echo":
      result = newCall(ident("report"), [ident("notice"), analyzeNode(code[1], rewriteResult)])
    elif code[0].kind == nnkIdent and stripStars(code[0].repr) in pgxSrfNames and stripStars(code[0].repr) notin pgxScalarNames:
      let fn_name = stripStars(code[0].repr)
      error("❌ Cannot call SETOF/SRF routine '" & fn_name & "' via DirectFunctionCall (PostgreSQL DirectFunctionCall does not provide a ReturnSetInfo/SRF context). Move shared pure-Nim logic into 'private/', an unexported helper proc, or a {.noSql.} helper.", code)
    else:
      result.add code[0]
      for i in 1 ..< code.len:
        result.add analyzeNode(code[i], rewriteResult)
  of nnkBlockStmt:
    result.add code[0]
    result.add analyzeNode(code[1], rewriteResult)
  of nnkLiterals:
    result = code
  of nnkIdent:
    if rewriteResult and code.repr == "result":
      result = ident("userResult")
    else:
      result = code
  of nnkBracketExpr:
    result = newNimNode(nnkBracketExpr)
    for child in code:
      result.add analyzeNode(child, rewriteResult)
  of nnkForStmt:
    result = newNimNode(code.kind)
    result.add code[0]
    for stmt in code[1 .. ^1]:
      result.add analyzeNode(stmt, rewriteResult)
  of nnkInfix:
    result = check_infix_section(code, rewriteResult)
  of nnkStmtList:
    for instruction in code:
      result.add analyzeNode(instruction, rewriteResult)
  of nnkIfExpr, nnkIfStmt:
    var branchSection = newNimNode(code.kind)
    for stmt in code:
      var new_node = newNimNode(stmt.kind)
      if stmt.kind == nnkElifBranch:
        new_node.add analyzeNode(stmt[0], rewriteResult)
        new_node.add analyzeNode(stmt[1], rewriteResult)
      elif stmt.kind == nnkElse:
        new_node.add analyzeNode(stmt[0], rewriteResult)
      else:
        for child in stmt:
          new_node.add analyzeNode(child, rewriteResult)
      branchSection.add new_node
    result = branchSection
  of nnkCaseStmt:
    var caseSection = newNimNode(code.kind)
    caseSection.add analyzeNode(code[0], rewriteResult)
    for stmt in code[1 .. ^1]:
      var new_node = newNimNode(stmt.kind)
      for child in stmt:
        new_node.add analyzeNode(child, rewriteResult)
      caseSection.add new_node
    result = caseSection
  of nnkReturnStmt:
    if rewriteResult:
      result = check_return_section_impl(code, rewriteResult)
    else:
      result = newNimNode(code.kind)
      for child in code:
        result.add analyzeNode(child, rewriteResult)
  of nnkDiscardStmt:
    if rewriteResult:
      result = check_return_section_impl(code, rewriteResult)
    else:
      result = newNimNode(code.kind)
      for child in code:
        result.add analyzeNode(child, rewriteResult)
  of nnkWhileStmt:
    result = newNimNode(code.kind)
    for stmt in code:
      result.add analyzeNode(stmt, rewriteResult)
  of nnkProcDef, nnkFuncDef:
    result = check_proc_def(code)
  of nnkPrefix, nnkDotExpr, nnkEmpty, nnkCommentStmt, nnkTypeSection, nnkTypeDef, nnkObjectTy, nnkRecList, nnkEnumTy, nnkEnumFieldDef, nnkRefTy, nnkPtrTy, nnkDistinctTy, nnkTupleTy, nnkBracket, nnkCurly, nnkPar, nnkSym, nnkLambda, nnkDo, nnkAccQuoted, nnkFormalParams, nnkTableConstr, nnkTupleConstr, nnkObjConstr, nnkConv, nnkHiddenStdConv, nnkHiddenSubConv, nnkStmtListExpr, nnkElifBranch, nnkElse, nnkElifExpr, nnkElseExpr, nnkOfBranch, nnkPragma, nnkExprColonExpr, nnkPragmaExpr, nnkExprEqExpr, nnkWhenStmt, nnkBreakStmt, nnkContinueStmt, nnkRaiseStmt, nnkFinally, nnkDefer, nnkYieldStmt, nnkTemplateDef, nnkIteratorDef:
    if code.len == 0:
      result = code
    else:
      result = newNimNode(code.kind)
      for child in code:
        result.add analyzeNode(child, rewriteResult)
  of nnkTryStmt, nnkExceptBranch, nnkConstSection, nnkLetSection, nnkConstDef, nnkIdentDefs, nnkCast, nnkVarTuple:
    for child in code:
      result.add analyzeNode(child, rewriteResult)
  else:
    raise newException(Exception, "Unsupported instruction: " & $code.treerepr)

proc check_call_section_impl(code: NimNode, rewriteResult: bool): NimNode =
  let fn_name = stripStars(code[0].repr)
  if code[0].kind == nnkIdent and fn_name in pgxSrfNames and fn_name notin pgxScalarNames:
    error("❌ Cannot call SETOF/SRF routine '" & fn_name & "' via DirectFunctionCall (PostgreSQL DirectFunctionCall does not provide a ReturnSetInfo/SRF context). Move shared pure-Nim logic into 'private/', an unexported helper proc, or a {.noSql.} helper.", code)

  let analyzedCallee =
    if code[0].kind == nnkIdent: code[0]
    else: analyzeNode(code[0], rewriteResult)

  var pgx_args: seq[NimNode] = @[]
  for props in code[1 .. ^1]:
    pgx_args.add analyzeNode(props, rewriteResult)

  newCall(analyzedCallee, pgx_args)

proc analyze_fn_body(fn: NimNode): NimNode =
  result = newTree(nnkStmtList)
  var varSection = newNimNode(nnkVarSection)
  var asgnSection = newNimNode(nnkAsgn)
  var asgnMultiple = newNimNode(nnkStmtList)

  var fnparams_len {.used.} = fn.params.len - 1
  move_nim_params_as_locals

  result.add varSection
  if asgnSection.len > 0:
    result.add asgnSection
  if asgnMultiple.len > 0:
    result.add asgnMultiple

  for item in fn.body: 
    result.add analyzeNode(item)

template clean_tuple_desc = 
  if not hasReturn(rbody):
    for key, value in anonTuplConstr:
      if "fn" & $fnIdx in key:
        rbody.add anonTuplConstr[key]
  

proc resolveDatumConverter(typeStr: string): string =
  ## Maps a normalized Nim return/element type name to its PostgreSQL Datum converter proc.
  let clean = stripStars(typeStr)
  case clean:
  of "int32", "cint": "Int32GetDatum"
  of "int", "int64", "clonglong": "Int64GetDatum"
  of "int16", "cshort": "Int16GetDatum"
  of "int8": "Int8GetDatum"
  of "uint32", "cuint": "UInt32GetDatum"
  of "uint", "uint64", "culonglong": "UInt64GetDatum"
  of "uint16", "cushort": "UInt16GetDatum"
  of "uint8": "UInt8GetDatum"
  of "float32", "cfloat": "Float4GetDatum"
  of "float", "float64", "cdouble": "Float8GetDatum"
  of "bool": "BoolGetDatum"
  of "char": "CharGetDatum"
  of "string", "cstring", "Text", "PgText": "returnPgText"
  of "PgBytea": "returnPgBytea"
  of "PgUuid": "returnPgUuid"
  of "PgDate": "returnPgDate"
  of "PgTimestamp": "returnPgTimestamp"
  of "PgTimestampTz": "returnPgTimestampTz"
  of "PgInterval": "returnPgInterval"
  of "PgNumeric": "returnPgNumeric"
  of "JsonNode", "Json", "json", "Jsonb", "jsonb": "encodeJsonNode"
  of "PgVector[float64]", "PgVector[float]": "returnPgVectorFloat64"
  of "PgVector[float32]": "returnPgVectorFloat32"
  of "PgVector[int32]": "returnPgVectorInt32"
  of "PgVector[int64]", "PgVector[int]": "returnPgVectorInt64"
  of "PgVector[int16]": "returnPgVectorInt16"
  of "PgVector[bool]": "returnPgVectorBool"
  else:
    if clean in pgxEnums:
      "enumToDatum"
    else:
      "objectToDatum"

proc buildDatumConvExpr(typeStr: string, valExpr: NimNode, isPgxOutput: bool = false): NimNode {.compileTime.} =
  ## Builds the AST expression converting `valExpr` of Nim type `typeStr` to a PostgreSQL `Datum`.
  if isPgxOutput:
    return newCall(bindSym("CStringGetDatum"), newCall(bindSym("pstrdup"), newCall(ident("cstring"), valExpr)))
  let clean = stripStars(typeStr)
  if clean in pgxDistinct:
    let baseStr = stripStars(pgxDistinct[clean].repr)
    return buildDatumConvExpr(baseStr, newCall(ident(baseStr), valExpr), isPgxOutput = false)
  if clean in pgxEnums:
    return newCall(ident("enumToDatum"), valExpr)
  case clean
  of "cstring":
    newCall(bindSym("CStringGetDatum"), newCall(bindSym("pstrdup"), newCall(ident("cstring"), valExpr)))
  of "PgText":
    newCall(ident("returnPgText"), valExpr)
  of "string", "Text":
    newCall(ident("returnPgText"), newCall(ident("string"), valExpr))
  of "PgBytea":
    newCall(ident("returnPgBytea"), valExpr)
  of "PgUuid":
    newCall(ident("returnPgUuid"), valExpr)
  of "PgDate":
    newCall(ident("returnPgDate"), valExpr)
  of "PgTimestamp":
    newCall(ident("returnPgTimestamp"), valExpr)
  of "PgTimestampTz":
    newCall(ident("returnPgTimestampTz"), valExpr)
  of "PgInterval":
    newCall(ident("returnPgInterval"), valExpr)
  of "PgNumeric":
    newCall(ident("returnPgNumeric"), valExpr)
  of "JsonNode", "Json", "json", "Jsonb", "jsonb":
    newCall(ident("encodeJsonNode"), valExpr)
  of "int32", "cint":
    newCall(bindSym("Int32GetDatum"), newCall(ident("int32"), valExpr))
  of "int", "int64", "clonglong":
    newCall(bindSym("Int64GetDatum"), newCall(ident("int64"), valExpr))
  of "int16", "cshort":
    newCall(bindSym("Int16GetDatum"), newCall(ident("int16"), valExpr))
  of "int8":
    newCall(bindSym("Int8GetDatum"), newCall(ident("int8"), valExpr))
  of "float32", "cfloat":
    newCall(bindSym("Float4GetDatum"), newCall(ident("float32"), valExpr))
  of "float", "float64", "cdouble":
    newCall(bindSym("Float8GetDatum"), newCall(ident("float64"), valExpr))
  of "bool":
    newCall(bindSym("BoolGetDatum"), newCall(ident("bool"), valExpr))
  of "char":
    newCall(bindSym("CharGetDatum"), newCall(ident("cchar"), valExpr))
  of "uint32", "cuint":
    newCall(bindSym("UInt32GetDatum"), newCall(ident("uint32"), valExpr))
  of "uint16", "cushort":
    newCall(bindSym("UInt16GetDatum"), newCall(ident("uint16"), valExpr))
  of "uint8":
    newCall(bindSym("UInt8GetDatum"), newCall(ident("uint8"), valExpr))
  of "uint", "uint64", "culonglong":
    newCall(bindSym("UInt64GetDatum"), newCall(ident("uint64"), valExpr))
  else:
    newCall(bindBasicSym(resolveDatumConverter(clean)), valExpr)

proc buildArgDatumExpr(typeStr: string, valExpr: NimNode): NimNode {.compileTime.} =
  ## Converts an exported UDF stub argument of type `typeStr` (including `seq[T]` arrays) into a `Datum`.
  let clean = stripStars(typeStr)
  if clean.startsWith("seq[") and clean.endsWith("]"):
    let elemClean = stripStars(clean[4 .. ^2])
    if elemClean in pgxEnums:
      return newCall(ident("returnArrayEnum"), valExpr)
    if elemClean in pgxDistinct:
      let baseStr = stripStars(pgxDistinct[elemClean].repr)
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
    of "int32", "cint":
      return newCall(ident("returnArrayInt32"), valExpr)
    of "int":
      return newCall(ident("htupPackSeq"), valExpr)
    of "int64", "clonglong":
      return newCall(ident("returnArrayInt64"), valExpr)
    of "float64", "float", "cdouble":
      return newCall(ident("returnArrayFloat64"), valExpr)
    of "float32", "cfloat":
      return newCall(ident("returnArrayFloat32"), valExpr)
    of "int16", "cshort":
      return newCall(ident("returnArrayInt16"), valExpr)
    of "bool":
      return newCall(ident("returnArrayBool"), valExpr)
    of "string", "Text":
      return newCall(ident("returnArrayString"), valExpr)
    of "PgText":
      let seqValSym = genSym(nskLet, "pgxTxtSrc")
      let mappedSym = genSym(nskVar, "pgxTxtArr")
      let idxSym = genSym(nskForVar, "pgxTxtIdx")
      return quote do:
        block:
          let `seqValSym` = `valExpr`
          var `mappedSym` = newSeq[string](`seqValSym`.len)
          for `idxSym` in 0 ..< `seqValSym`.len:
            `mappedSym`[`idxSym`] = $(`seqValSym`[`idxSym`])
          returnArrayString(`mappedSym`)
    of "PgUuid":
      return newCall(ident("returnArrayPgUuid"), valExpr)
    of "PgBytea":
      return newCall(ident("returnArrayPgBytea"), valExpr)
    of "PgDate":
      return newCall(ident("returnArrayPgDate"), valExpr)
    of "PgTimestamp":
      return newCall(ident("returnArrayPgTimestamp"), valExpr)
    of "PgTimestampTz":
      return newCall(ident("returnArrayPgTimestampTz"), valExpr)
    of "PgInterval":
      return newCall(ident("returnArrayPgInterval"), valExpr)
    of "PgNumeric":
      return newCall(ident("returnArrayPgNumeric"), valExpr)
    of "JsonNode", "Json", "json", "Jsonb", "jsonb":
      return newCall(ident("returnArrayJsonNode"), valExpr)
    else:
      return newCall(ident("packObjectSeq"), valExpr)
  buildDatumConvExpr(clean, valExpr, isPgxOutput = false)

proc buildDatumToNimExpr(typeStr: string, typeNode: NimNode, datumExpr: NimNode, isOutputFn: bool = false): NimNode {.compileTime.} =
  ## Unpacks a returned PostgreSQL `Datum` back into the callee's Nim return type `typeStr`.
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
  if clean in pgxDistinct:
    let baseStr = stripStars(pgxDistinct[clean].repr)
    return newCall(typeNode, buildDatumToNimExpr(baseStr, ident(baseStr), datumExpr, isOutputFn = false))
  if clean in pgxEnums:
    return newCall(newTree(nnkBracketExpr, ident("oidToEnum"), typeNode),
                   newCall(bindSym("DatumGetObjectId"), datumExpr))

  case clean
  of "int":
    newCall(ident("int"), newCall(bindSym("DatumGetInt64"), datumExpr))
  of "int32":
    newCall(bindSym("DatumGetInt32"), datumExpr)
  of "cint":
    newCall(ident("cint"), newCall(bindSym("DatumGetInt32"), datumExpr))
  of "int64":
    newCall(bindSym("DatumGetInt64"), datumExpr)
  of "clonglong":
    newCall(ident("clonglong"), newCall(bindSym("DatumGetInt64"), datumExpr))
  of "int16":
    newCall(bindSym("DatumGetInt16"), datumExpr)
  of "cshort":
    newCall(ident("cshort"), newCall(bindSym("DatumGetInt16"), datumExpr))
  of "int8":
    newTree(nnkCast, ident("int8"), newCall(bindSym("DatumGetChar"), datumExpr))
  of "uint":
    newCall(ident("uint"), newCall(bindSym("DatumGetUInt64"), datumExpr))
  of "uint32":
    newCall(bindSym("DatumGetUInt32"), datumExpr)
  of "cuint":
    newCall(ident("cuint"), newCall(bindSym("DatumGetUInt32"), datumExpr))
  of "uint64":
    newCall(bindSym("DatumGetUInt64"), datumExpr)
  of "culonglong":
    newCall(ident("culonglong"), newCall(bindSym("DatumGetUInt64"), datumExpr))
  of "uint16":
    newCall(bindSym("DatumGetUInt16"), datumExpr)
  of "cushort":
    newCall(ident("cushort"), newCall(bindSym("DatumGetUInt16"), datumExpr))
  of "uint8":
    newCall(bindSym("DatumGetUInt8"), datumExpr)
  of "float":
    newCall(ident("float"), newCall(bindSym("DatumGetFloat8"), datumExpr))
  of "float32":
    newCall(ident("float32"), newCall(bindSym("DatumGetFloat4"), datumExpr))
  of "cfloat":
    newCall(ident("cfloat"), newCall(bindSym("DatumGetFloat4"), datumExpr))
  of "float64":
    newCall(bindSym("DatumGetFloat8"), datumExpr)
  of "cdouble":
    newCall(ident("cdouble"), newCall(bindSym("DatumGetFloat8"), datumExpr))
  of "bool":
    newCall(bindSym("DatumGetBool"), datumExpr)
  of "char":
    newCall(ident("char"), newCall(bindSym("DatumGetChar"), datumExpr))
  of "string", "Text":
    newCall(ident("$"), newCall(ident("getPgText"), datumExpr))
  of "PgText":
    newCall(ident("getPgText"), datumExpr)
  of "cstring":
    newCall(bindSym("DatumGetCString"), datumExpr)
  of "PgBytea":
    newCall(ident("getPgBytea"), datumExpr)
  of "PgUuid":
    newCall(ident("getPgUuid"), datumExpr)
  of "PgDate":
    newCall(ident("getPgDate"), datumExpr)
  of "PgTimestamp":
    newCall(ident("getPgTimestamp"), datumExpr)
  of "PgTimestampTz":
    newCall(ident("getPgTimestampTz"), datumExpr)
  of "PgInterval":
    newCall(ident("getPgInterval"), datumExpr)
  of "PgNumeric":
    newCall(ident("getPgNumeric"), datumExpr)
  of "JsonNode", "Json", "json", "Jsonb", "jsonb":
    newCall(ident("getJsonNode"), datumExpr)
  of "PgVector[float64]", "PgVector[float]":
    newCall(ident("getPgVectorFloat64"), datumExpr)
  of "PgVector[float32]":
    newCall(ident("getPgVectorFloat32"), datumExpr)
  of "PgVector[int32]":
    newCall(ident("getPgVectorInt32"), datumExpr)
  of "PgVector[int64]", "PgVector[int]":
    newCall(ident("getPgVectorInt64"), datumExpr)
  of "PgVector[int16]":
    newCall(ident("getPgVectorInt16"), datumExpr)
  of "PgVector[bool]":
    newCall(ident("getPgVectorBool"), datumExpr)
  else:
    newCall(
      newTree(nnkBracketExpr, ident("tupleHeaderToObject"), typeNode),
      newCall(ident("DatumGetHeapTupleHeader"), datumExpr)
    )

proc buildDirectCallWrapper(
  fn: NimNode,
  fnBaseName: string,
  cSym: string,
  forbidsExpr: NimNode,
  isImmutable: bool,
  isStable: bool,
  isOutputFn: bool
): tuple[fwdDecl: NimNode, implDecl: NimNode] {.compileTime.} =
  ## Builds an exported typed Nim stub + forward declaration routing calls through PostgreSQL `DirectFunctionCall*`.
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

  let dbReadId = ident("DbReadEffect")
  let dbWriteId = ident("DbWriteEffect")
  var stubPragmas = newNimNode(nnkPragma)
  stubPragmas.add(forbidsExpr.copyNimTree())
  if isImmutable:
    stubPragmas.add(ident("noSideEffect"))
    stubPragmas.add(newColonExpr(ident("tags"), newTree(nnkBracket)))
  elif isStable:
    stubPragmas.add(newColonExpr(ident("tags"), newTree(nnkBracket, dbReadId)))
  else:
    stubPragmas.add(newColonExpr(ident("tags"), newTree(nnkBracket, dbWriteId)))

  let cSymIdent = ident(cSym)
  let retDatumSym = genSym(nskLet, "pgxRetDatum")
  let retIsNullSym = genSym(nskVar, "pgxRetIsNull")
  let retIsNullArg = if isOptionReturn: newCall(ident("addr"), retIsNullSym) else: newNilLit()

  var coreStmts = newStmtList()
  if isOptionReturn:
    coreStmts.add quote do:
      var `retIsNullSym` = false

  let nargs = flatParams.len
  if nargs == 0:
    coreStmts.add quote do:
      let `retDatumSym` = pgxDirectCall0(cast[pointer](`cSymIdent`), `retIsNullArg`)
  elif nargs <= 9 and not hasAnyOptionParam and not isOptionReturn:
    var dfcArgs: seq[NimNode] = @[newTree(nnkCast, bindSym("PGType"), cSymIdent)]
    for pm in flatParams:
      dfcArgs.add buildArgDatumExpr(pm.innerTypeStr, pm.pIdent)
    let dfcCall = newCall(bindBasicSym("DirectFunctionCall" & $nargs), dfcArgs)
    coreStmts.add newLetStmt(retDatumSym, dfcCall)
  else:
    let argsArrSym = genSym(nskVar, "pgxArgs")
    let nullsArrSym = genSym(nskVar, "pgxNulls")
    let nLit = newLit(nargs)
    coreStmts.add quote do:
      var `argsArrSym`: array[`nLit`, Datum]
      var `nullsArrSym`: array[`nLit`, bool]
    for idx, pm in flatParams:
      let idxLit = newLit(idx)
      let paramId = pm.pIdent
      if pm.isOption:
        let convGet = buildArgDatumExpr(pm.innerTypeStr, newDotExpr(paramId, ident("get")))
        coreStmts.add quote do:
          if `paramId`.isNone:
            `nullsArrSym`[`idxLit`] = true
            `argsArrSym`[`idxLit`] = Datum(0)
          else:
            `nullsArrSym`[`idxLit`] = false
            `argsArrSym`[`idxLit`] = `convGet`
      else:
        let convVal = buildArgDatumExpr(pm.innerTypeStr, paramId)
        coreStmts.add quote do:
          `nullsArrSym`[`idxLit`] = false
          `argsArrSym`[`idxLit`] = `convVal`
    coreStmts.add quote do:
      let `retDatumSym` = pgxDirectCallN(
        cast[pointer](`cSymIdent`),
        cint(`nLit`),
        addr `argsArrSym`[0],
        addr `nullsArrSym`[0],
        `retIsNullArg`
      )

  if isVoid:
    coreStmts.add newTree(nnkDiscardStmt, retDatumSym)
  elif isOptionReturn:
    let unpackedSome = buildDatumToNimExpr(optInnerStr, optInnerType, retDatumSym, isOutputFn)
    coreStmts.add quote do:
      if `retIsNullSym`:
        none(`optInnerType`)
      else:
        some(`unpackedSome`)
  else:
    coreStmts.add buildDatumToNimExpr(retTypeStr, retTypeNode, retDatumSym, isOutputFn)

  let stubBody =
    if isImmutable:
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
    elif isStable:
      newStmtList(
        newCall(ident("pgxMarkDbRead")),
        newTree(
          nnkPragmaBlock,
          newTree(nnkPragma, newTree(nnkCast, newEmptyNode(), newColonExpr(ident("tags"), newTree(nnkBracket, dbReadId)))),
          coreStmts
        )
      )
    else:
      newStmtList(
        newCall(ident("pgxMarkDbWrite")),
        newTree(
          nnkPragmaBlock,
          newTree(nnkPragma, newTree(nnkCast, newEmptyNode(), newColonExpr(ident("tags"), newTree(nnkBracket, dbWriteId)))),
          coreStmts
        )
      )

  let exportName = nnkPostfix.newTree(ident("*"), ident(fnBaseName))
  let fwdDecl = newTree(
    nnkProcDef,
    exportName,
    newEmptyNode(),
    newEmptyNode(),
    stubParams,
    stubPragmas,
    newEmptyNode(),
    newEmptyNode()
  )
  var implDecl = fwdDecl.copyNimTree()
  implDecl[6] = stubBody
  result = (fwdDecl: fwdDecl, implDecl: implDecl)

proc wrapOptionReturn(code: NimNode, innerTypeStr: string): NimNode =
  proc transformReturn(n: NimNode): NimNode =
    if n.kind == nnkReturnStmt:
      let optVal = ident("optValTemp")
      let retExpr = if n[0].kind == nnkEmpty: ident("userResult") else: n[0]
      let convCall = buildDatumConvExpr(innerTypeStr, newDotExpr(optVal, ident("get")))
      return quote do:
        block:
          let `optVal` = `retExpr`
          if `optVal`.isNone:
            {.emit: "fcinfo->isnull = true;".}
            return Datum(0)
          else:
            return `convCall`
    elif n.kind in {nnkProcDef, nnkFuncDef, nnkIteratorDef, nnkTemplateDef, nnkMacroDef}:
      return n
    elif n.len == 0:
      return n
    else:
      result = newNimNode(n.kind)
      for child in n:
        result.add transformReturn(child)

  let transformed = transformReturn(code)
  if not hasReturn(transformed):
    result = transformed
    let optValTempIdent = ident("optValTemp")
    let convCall = buildDatumConvExpr(innerTypeStr, newDotExpr(optValTempIdent, ident("get")))
    result.add quote do:
      block:
        let `optValTempIdent` = userResult
        if `optValTempIdent`.isNone:
          {.emit: "fcinfo->isnull = true;".}
          return Datum(0)
        else:
          return `convCall`
  else:
    result = transformed

proc wrapSeqReturn(code: NimNode, retTypeStr: string): NimNode =
  let elemTypeStr = stripStars(retTypeStr[4 .. ^2])

  proc replaceResult(n: NimNode): NimNode =
    if n.kind == nnkIdent and n.repr == "result":
      return ident("userResult")
    elif n.len == 0:
      return n
    else:
      result = newNimNode(n.kind)
      for child in n:
        result.add replaceResult(child)

  proc transformReturn(n: NimNode): NimNode =
    if n.kind == nnkReturnStmt:
      let retExpr = if n[0].kind == nnkEmpty: ident("userResult") else: n[0]
      return newTree(nnkAsgn, ident("userResult"), replaceResult(retExpr))
    elif n.len == 0:
      return replaceResult(n)
    else:
      result = newNimNode(n.kind)
      for child in n:
        result.add transformReturn(child)

  let transformedCode = transformReturn(code)

  let elemTypeNode = parseExpr(elemTypeStr)
  let typeNode = newTree(nnkBracketExpr, ident("seq"), elemTypeNode)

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

  let fccPtrTy = bindSym("FuncCallContextPtr")
  let srfIsFirst = bindSym("SRF_IS_FIRSTCALL")
  let srfFirstInit = bindSym("SRF_FIRSTCALL_INIT")
  let srfPerCall = bindSym("SRF_PERCALL_SETUP")
  let srfRetNext = bindSym("SRF_RETURN_NEXT")
  let srfRetDone = bindSym("SRF_RETURN_DONE")
  let memCtxSwitch = bindSym("MemoryContextSwitchTo")
  let memCtxCbTy = bindSym("MemoryContextCallback")
  let memCtxRegCb = bindSym("MemoryContextRegisterResetCallback")
  let palloc0Sym = bindSym("palloc0")

  result = quote do:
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
        `transformedCode`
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

proc wrapIteratorReturn(iterBody: NimNode, fn: NimNode, forbidsExpr: NimNode, isImmutable: bool, isStable: bool): NimNode =
  if fn.params.len == 0 or fn.params[0].kind == nnkEmpty:
    error("Exported PG iterator SRF must specify a yield return type", fn)

  let yieldRetType = fn.params[0]
  let isOptYield = yieldRetType.kind == nnkBracketExpr and yieldRetType[0].repr == "Option"
  let elemTypeStr = stripStars((if isOptYield: yieldRetType[1] else: yieldRetType).repr)

  var iterPragmas = newNimNode(nnkPragma)
  iterPragmas.add(ident("closure"))
  iterPragmas.add(forbidsExpr.copyNimTree())
  if isImmutable:
    iterPragmas.add(ident("noSideEffect"))
    iterPragmas.add(newColonExpr(ident("tags"), newTree(nnkBracket)))
  elif isStable:
    iterPragmas.add(newColonExpr(ident("tags"), newTree(nnkBracket, ident("DbReadEffect"))))

  let iterTyNode = newTree(
    nnkIteratorTy,
    newTree(nnkFormalParams, yieldRetType.copyNimTree()),
    iterPragmas
  )
  let iterTypeIdent = ident("SrfIterFn_" & $fnIdx)
  let srfStateIdent = ident("SrfIterState_" & $fnIdx)
  let srfCleanupCbIdent = ident("srfIterCleanupCb_" & $fnIdx)
  let srfMakeIterIdent = ident("srfMakeIter_" & $fnIdx)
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
  buildParamDecls(fn, firstCallParams, cloneInCtx = true, addUserResult = false)

  let iterBodyWithGuard = newStmtList(
    newCall(ident("checkStackDepth")),
    iterBody
  )
  let anonIterExpr = newTree(
    nnkIteratorDef,
    newEmptyNode(), newEmptyNode(), newEmptyNode(),
    newTree(nnkFormalParams, yieldRetType.copyNimTree()),
    iterPragmas.copyNimTree(),
    newEmptyNode(),
    iterBodyWithGuard
  )

  # Build a non-capturing factory proc so any closure-env allocation happens inside
  # `funcctx.multi_call_memory_ctx` rather than on entry to `pgxImpl_*`.
  var makeIterFormalParams = newNimNode(nnkFormalParams)
  makeIterFormalParams.add(iterTypeIdent)
  var makeIterArgs: seq[NimNode] = @[]
  for vd in firstCallParams:
    if vd.kind == nnkIdentDefs and vd.len >= 3:
      let pIdent = vd[0].copyNimTree()
      let pTy = vd[1].copyNimTree()
      makeIterFormalParams.add(newIdentDefs(pIdent, pTy, newEmptyNode()))
      makeIterArgs.add(newCall(ident("move"), pIdent.copyNimTree()))

  var makeIterPragmas = newNimNode(nnkPragma)
  makeIterPragmas.add(ident("nimcall"))
  makeIterPragmas.add(forbidsExpr.copyNimTree())
  if isImmutable:
    makeIterPragmas.add(ident("noSideEffect"))
    makeIterPragmas.add(newColonExpr(ident("tags"), newTree(nnkBracket)))
  elif isStable:
    makeIterPragmas.add(newColonExpr(ident("tags"), newTree(nnkBracket, ident("DbReadEffect"))))

  let makeIterDef = newTree(
    nnkProcDef,
    srfMakeIterIdent,
    newEmptyNode(), newEmptyNode(),
    makeIterFormalParams,
    makeIterPragmas,
    newEmptyNode(),
    newStmtList(newTree(nnkReturnStmt, anonIterExpr))
  )
  let makeIterCall = newCall(srfMakeIterIdent, makeIterArgs)

  let fccPtrTy = bindSym("FuncCallContextPtr")
  let srfIsFirst = bindSym("SRF_IS_FIRSTCALL")
  let srfFirstInit = bindSym("SRF_FIRSTCALL_INIT")
  let srfPerCall = bindSym("SRF_PERCALL_SETUP")
  let srfRetNext = bindSym("SRF_RETURN_NEXT")
  let srfRetNextNull = bindSym("SRF_RETURN_NEXT_NULL")
  let srfRetDone = bindSym("SRF_RETURN_DONE")
  let memCtxSwitch = bindSym("MemoryContextSwitchTo")
  let memCtxCbTy = bindSym("MemoryContextCallback")
  let memCtxRegCb = bindSym("MemoryContextRegisterResetCallback")
  let palloc0Sym = bindSym("palloc0")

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

  result = quote do:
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

proc wrapScalarReturn(code: NimNode, retTypeStr: string, isOutputFn: bool = false): NimNode =
  let isVoid = retTypeStr == "" or retTypeStr == "void"
  if isVoid:
    proc transformVoidReturn(n: NimNode): NimNode =
      if n.kind == nnkReturnStmt:
        return newTree(nnkReturnStmt, newCall(ident("Datum"), newLit(0)))
      elif n.kind in {nnkProcDef, nnkFuncDef, nnkIteratorDef, nnkTemplateDef, nnkMacroDef}:
        return n
      elif n.len == 0:
        return n
      else:
        result = newNimNode(n.kind)
        for child in n:
          result.add transformVoidReturn(child)

    let transformed = transformVoidReturn(code)
    result = transformed
    if not hasReturn(transformed):
      result.add newTree(nnkReturnStmt, newCall(ident("Datum"), newLit(0)))
    return result

  proc transformReturn(n: NimNode): NimNode =
    if n.kind == nnkReturnStmt:
      let retExpr = if n[0].kind == nnkEmpty: ident("userResult") else: n[0]
      if retExpr.kind == nnkCall and (retExpr[0].repr.endsWith("GetDatum") or
          retExpr[0].repr.startsWith("returnPg") or
          retExpr[0].repr in ["encodeJsonNode", "JsonNodeToDatum", "objectToDatum", "enumToDatum"]):
        return n
      return newTree(nnkReturnStmt, buildDatumConvExpr(retTypeStr, retExpr, isPgxOutput = isOutputFn))
    elif n.kind in {nnkProcDef, nnkFuncDef, nnkIteratorDef, nnkTemplateDef, nnkMacroDef}:
      return n
    elif n.len == 0:
      return n
    else:
      result = newNimNode(n.kind)
      for child in n:
        result.add transformReturn(child)

  let transformed = transformReturn(code)
  if not hasReturn(transformed):
    result = transformed
    result.add newTree(nnkReturnStmt, buildDatumConvExpr(retTypeStr, ident("userResult"), isPgxOutput = isOutputFn))
  else:
    result = transformed

proc isStatement(n: NimNode): bool =
  case n.kind:
  of nnkAsgn, nnkVarSection, nnkLetSection, nnkConstSection, nnkTypeSection,
     nnkDiscardStmt, nnkBreakStmt, nnkContinueStmt, nnkIfStmt, nnkWhenStmt,
     nnkWhileStmt, nnkForStmt, nnkBlockStmt, nnkStmtList, nnkTryStmt, nnkRaiseStmt, nnkDefer:
    true
  of nnkCaseStmt:
    for i in 1 ..< n.len:
      let branch = n[i]
      if branch.len > 0:
        let body = branch[^1]
        let lastNode =
          if body.kind == nnkStmtList and body.len > 0: body[^1]
          else: body
        if hasReturn(body) or isStatement(lastNode):
          return true
    false
  of nnkCall, nnkCommand, nnkInfix:
    if isLegacyReturnCall(n):
      true
    elif n.kind in {nnkCall, nnkInfix} and n.len > 0 and n[0].kind == nnkIdent and n[0].repr.toLowerAscii in [
      "[]=", "add", "del", "delete", "insert", "inc", "dec",
      "withlock", "withspinlock", "withmemorycontext", "withtopmemorycontext",
      "withsubcontext", "withwaiteventset", "report", "spi_init",
      "subtransaction", "savepoint"
    ]:
      true
    else:
      false
  else:
    false

proc checkSecurityPragmas(node: NimNode) =
  case node.kind:
  of nnkPragmaBlock:
    if node.len > 0:
      let pragmaNode = node[0]
      for p in pragmaNode:
        let pRepr = p.repr
        if pRepr.startsWith("cast(") or pRepr.startsWith("cast:"):
          error("❌ [SECURITY VIOLATION] Usage of effect-evasion pragma '{" & pRepr & "}' is strictly prohibited in Pgxcrown UDFs. Database extensions cannot bypass effect sandboxing.", node)
  of nnkPragma:
    for p in node:
      let pRepr = p.repr
      if pRepr.startsWith("cast(") or pRepr.startsWith("cast:"):
        error("❌ [SECURITY VIOLATION] Usage of effect-evasion pragma '{" & pRepr & "}' is strictly prohibited in Pgxcrown UDFs. Database extensions cannot bypass effect sandboxing.", node)
  else:
    discard

  for child in node:
    checkSecurityPragmas(child)

proc explainWrapper(fn: NimNode, customCSym: string = "", isOverloadedHint: bool = false): NimNode =
  checkSecurityPragmas(fn)
  let fnBaseName = stripStars(fn.name.repr)
  let cSym = if customCSym.len > 0: customCSym else: "pgx_" & fnBaseName
  let isOverloadedSym = isOverloadedHint or (fn.kind != nnkIteratorDef and fnBaseName in pgxFunctions)

  let retTypeStrCheck = if fn.params.len > 0 and fn.params[0].kind != nnkEmpty: fn.params[0].repr else: ""
  let isSrf = (fn.kind == nnkIteratorDef) or retTypeStrCheck.startsWith("seq[")
  if isSrf:
    pgxSrfNames.cachePutIfAbsent(fnBaseName, ident(fnBaseName))
  else:
    pgxScalarNames.cachePutIfAbsent(fnBaseName, ident(fnBaseName))
    if isOverloadedSym:
      pgxOverloadedNames.cachePutIfAbsent(fnBaseName, ident(fnBaseName))
      pgxFunctions.cachePutIfAbsent(cSym, fn.params)
    else:
      pgxFunctions.cachePutIfAbsent(fnBaseName, fn.params)

  let pgx_proc = newProc(ident(cSym), proc_type = nnkProcDef)
  pgx_proc.params[0] = ident("Datum")

  var isImmutable = false
  var isStable = false
  var isOutputFn = false
  var isReceiveFn = false
  var isSendFn = false
  if fn.pragma.kind != nnkEmpty:
    for p in fn.pragma:
      let pName = (if p.kind == nnkExprColonExpr: p[0].repr else: p.repr).toLowerAscii
      if pName in ["immutable"]:
        isImmutable = true
      elif pName in ["stable"]:
        isStable = true
      elif pName in ["pgxoutput", "pgx_output"]:
        isOutputFn = true
      elif pName in ["pgxreceive", "pgx_receive"]:
        isReceiveFn = true
      elif pName in ["pgxsend", "pgx_send"]:
        isSendFn = true

  var forbidsExpr = newNimNode(nnkExprColonExpr)
  forbidsExpr.add(ident("forbids"))
  var forbidsList = newNimNode(nnkBracket)
  forbidsList.add(ident("IOEffect"))
  forbidsList.add(ident("TimeEffect"))
  forbidsExpr.add(forbidsList)

  var innerPragma = newNimNode(nnkPragma)
  innerPragma.add(ident("nimcall"))
  innerPragma.add(forbidsExpr)
  if isImmutable:
    innerPragma.add(ident("noSideEffect"))
    innerPragma.add(newColonExpr(ident("tags"), newTree(nnkBracket)))
  elif isStable:
    innerPragma.add(newColonExpr(ident("tags"), newTree(nnkBracket, ident("DbReadEffect"))))

  var trustedPragma = newNimNode(nnkPragma)
  trustedPragma.add(ident("pgv1"))
  trustedPragma.add(ident("trusted"))
  trustedPragma.add(newColonExpr(ident("stackTrace"), ident("off")))
  trustedPragma.add(forbidsExpr)
  if isImmutable:
    trustedPragma.add(ident("noSideEffect"))

  pgx_proc.pragma = trustedPragma

  var rbody = newTree(nnkStmtList)
  if fn.kind == nnkIteratorDef:
    var iterStmts = newStmtList()
    for item in fn.body:
      iterStmts.add analyzeNode(item, rewriteResult = false)
    rbody = wrapIteratorReturn(iterStmts, fn, forbidsExpr, isImmutable, isStable)
  else:
    rbody = analyze_fn_body(fn)

    let retTypeStr = if fn.params[0].kind != nnkEmpty: fn.params[0].repr else: ""
    let isOptionReturn = fn.params[0].kind == nnkBracketExpr and fn.params[0][0].repr == "Option"
    let isSeqReturn = retTypeStr.startsWith("seq[")

    proc finalizeImplicitReturn(body: var NimNode, hasRetType: bool) =
      if not hasReturn(body) and hasRetType and body.len > 0:
        if isStatement(body[^1]):
          body.add newTree(nnkReturnStmt, ident("userResult"))
        else:
          body[^1] = newTree(nnkReturnStmt, body[^1])

    let hasRetType = fn.params[0].kind != nnkEmpty and stripStars(retTypeStr).toLowerAscii != "void"
    if isSeqReturn:
      finalizeImplicitReturn(rbody, hasRetType)
      rbody = wrapSeqReturn(rbody, retTypeStr)
    elif isOptionReturn:
      let innerTypeStr = fn.params[0][1].repr
      finalizeImplicitReturn(rbody, hasRetType)
      rbody = wrapOptionReturn(rbody, innerTypeStr)
    else:
      finalizeImplicitReturn(rbody, hasRetType)
      rbody = wrapScalarReturn(rbody, retTypeStr, isOutputFn)

  let pendingErrIdent = ident("pgxPendingErr")
  let errCodeIdent = ident("pgxErrCode")
  let errMsgIdent = ident("pgxErrMsg")
  let errDetailIdent = ident("pgxErrDetail")
  let errHintIdent = ident("pgxErrHint")
  let eIdent = ident("e")

  let scopedBody = newTree(nnkBlockStmt, newEmptyNode(), rbody)
  let shieldedBody = quote do:
    var `pendingErrIdent` = false
    var `errCodeIdent`: cint = 0
    var `errMsgIdent`: cstring = nil
    var `errDetailIdent`: cstring = nil
    var `errHintIdent`: cstring = nil
    try:
      checkStackDepth()
      `scopedBody`
    except Defect as `eIdent`:
      prepareNimDefect(`eIdent`, `errCodeIdent`, `errMsgIdent`, `errDetailIdent`, `errHintIdent`)
      `pendingErrIdent` = true
    except CatchableError as `eIdent`:
      prepareNimError(`eIdent`, `errCodeIdent`, `errMsgIdent`, `errDetailIdent`, `errHintIdent`)
      `pendingErrIdent` = true
    if `pendingErrIdent`:
      pgxEreportFull(ERROR, `errCodeIdent`, `errMsgIdent`, `errDetailIdent`, `errHintIdent`)

  var innerProc = copyNimTree(pgx_proc)
  let innerProcIdent = ident("pgxImpl_" & fnBaseName & "_" & $fnIdx)
  innerProc[0] = innerProcIdent
  innerPragma.add(newColonExpr(ident("codegenDecl"), newLit("static $# $#(PG_FUNCTION_ARGS)")))
  innerProc.pragma = innerPragma
  innerProc.body = shieldedBody

  pgx_proc.body = quote do:
    return pgxRunV1Guarded(Datum, `innerProcIdent`)

  if not isSrf and not isReceiveFn and not isSendFn:
    let (stubFwd, stubImpl) = buildDirectCallWrapper(
      fn, fnBaseName, cSym, forbidsExpr, isImmutable, isStable, isOutputFn
    )
    when defined(pgxDebug):
      echo stubFwd.repr
      echo innerProc.repr
      echo pgx_proc.repr
      echo stubImpl.repr
    result = newStmtList(stubFwd, innerProc, pgx_proc, stubImpl)
  else:
    when defined(pgxDebug):
      echo innerProc.repr
      echo pgx_proc.repr
    result = newStmtList(innerProc, pgx_proc)
  fnIdx += 1

proc cleanMacroTypeName(node: NimNode): string =
  if node.kind == nnkPragmaExpr and node.len >= 1:
    return cleanMacroTypeName(node[0])
  stripStars(node.repr)

proc registerPGXEnum(obj: NimNode) =
  let rawName = obj[0][0].repr
  pgxEnums.cachePutIfAbsent(rawName, obj)
  pgxEnums.cachePutIfAbsent(cleanMacroTypeName(obj[0]), obj)

proc registerPGXDistinct(obj: NimNode) =
  let cleanName = cleanMacroTypeName(obj[0])
  pgxDistinct.cachePutIfAbsent(cleanName, obj[2][0])

proc registerPGXTupleConstr(obj: NimNode) =
  let rawName = obj[0][0].repr
  pgxTupleConstr.cachePutIfAbsent(rawName, obj)
  pgxTupleConstr.cachePutIfAbsent(cleanMacroTypeName(obj[0]), obj)

proc registerPGXObjectTy(obj: NimNode) =
  let rawName = obj[0][0].repr
  pgxObjectTy.cachePutIfAbsent(rawName, obj)
  pgxObjectTy.cachePutIfAbsent(cleanMacroTypeName(obj[0]), obj)

macro pgxWithSym*(customSym: static[string], fn: untyped): untyped =
  if fn.kind != nnkTypeDef:
    return explainWrapper(fn, customSym, isOverloadedHint = false)
  else:
    result = fn

macro pgxOverloadSym*(customSym: static[string], fn: untyped): untyped =
  if fn.kind != nnkTypeDef:
    return explainWrapper(fn, customSym, isOverloadedHint = true)
  else:
    result = fn

macro pgx*(fn: untyped): untyped = 
  if fn.kind != nnkTypeDef:
    return explainWrapper(fn) 
  else:
    case fn[2].kind:
    of nnkEnumTy:
      registerPGXEnum(fn)
      return fn
    of nnkDistinctTy:
      registerPGXDistinct(fn)
      return fn
    of nnkTupleConstr:
      registerPGXTupleConstr(fn)
      return fn
    of nnkObjectTy:
      registerPGXObjectTy(fn)
      return fn 
    else:
      discard
  
