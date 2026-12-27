## Layer 2 — Compile-Time Security Guards, Pragma Parsing & Return Analysis.
##
## **Internal module — never exported by `src/pgxcrown.nim`.**
##
## Encapsulates all static validation rules enforced on **Pgxcrown** UDFs and
## iterators without performing AST mutation or C-ABI code generation:
## - `checkSecurityPragmas`: rejects `{.cast(...).}` effect-evasion pragmas.
## - `checkSrfDirectCall`: blocks `DirectFunctionCall` invocations of SRF-only routines.
## - `parseRoutinePragmas`, `buildForbidsPragma`, `buildEffectPragmas`: extracts
##   volatility/type-hook flags and constructs consistent effect pragmas.
## - `isLegacyReturnCall`, `hasReturn`, `isStatement`: classifies terminal
##   returns and statements for implicit-return finalization.

import std/[macros, strutils]
import ./cache

type
  RoutinePragmaFlags* = object
    ## Parsed PostgreSQL volatility and custom-type hook flags from a routine's pragmas.
    isImmutable*: bool
    isStable*: bool
    isOutputFn*: bool
    isReceiveFn*: bool
    isSendFn*: bool

proc parseRoutinePragmas*(fn: NimNode): RoutinePragmaFlags {.compileTime.} =
  ## Extracts recognized PostgreSQL volatility (`immutable`, `stable`) and
  ## base-type hook (`pgxOutput`, `pgxReceive`, `pgxSend`) flags from `fn.pragma`.
  if fn.pragma.kind != nnkEmpty:
    for p in fn.pragma:
      let pName = (if p.kind == nnkExprColonExpr: p[0].repr else: p.repr).toLowerAscii
      case pName
      of "immutable": result.isImmutable = true
      of "stable": result.isStable = true
      of "pgxoutput", "pgx_output": result.isOutputFn = true
      of "pgxreceive", "pgx_receive": result.isReceiveFn = true
      of "pgxsend", "pgx_send": result.isSendFn = true
      else: discard

proc buildForbidsPragma*(): NimNode {.compileTime.} =
  ## Constructs the standard `forbids: [IOEffect, TimeEffect]` pragma AST node
  ## applied to every exported PostgreSQL routine, stub, and iterator.
  newColonExpr(
    ident("forbids"),
    newTree(nnkBracket, ident("IOEffect"), ident("TimeEffect"))
  )

proc buildEffectPragmas*(basePragmas: openArray[NimNode], flags: RoutinePragmaFlags): NimNode {.compileTime.} =
  ## Builds a pragma list starting with `basePragmas`, appending
  ## `forbids: [IOEffect, TimeEffect]` and the matching purity/effect tag:
  ## - `immutable`: `noSideEffect`, `tags: []`
  ## - `stable`: `tags: [DbReadEffect]`
  ## - otherwise (volatile): no extra tag restriction
  result = newNimNode(nnkPragma)
  for p in basePragmas:
    result.add(p.copyNimTree())
  result.add(buildForbidsPragma())
  if flags.isImmutable:
    result.add(ident("noSideEffect"))
    result.add(newColonExpr(ident("tags"), newTree(nnkBracket)))
  elif flags.isStable:
    result.add(newColonExpr(ident("tags"), newTree(nnkBracket, ident("DbReadEffect"))))

proc checkSecurityPragmas*(node: NimNode) {.compileTime.} =
  ## Recursively rejects effect-evasion pragmas (`{.cast(...).}` / `{.cast: ...}`)
  ## anywhere inside a PostgreSQL UDF definition.
  case node.kind
  of nnkPragmaBlock:
    if node.len > 0:
      for p in node[0]:
        let pRepr = p.repr
        if pRepr.startsWith("cast(") or pRepr.startsWith("cast:"):
          error("❌ [SECURITY VIOLATION] Usage of effect-evasion pragma '{" & pRepr &
                "}' is strictly prohibited in Pgxcrown UDFs. Database extensions cannot bypass effect sandboxing.", node)
  of nnkPragma:
    for p in node:
      let pRepr = p.repr
      if pRepr.startsWith("cast(") or pRepr.startsWith("cast:"):
        error("❌ [SECURITY VIOLATION] Usage of effect-evasion pragma '{" & pRepr &
              "}' is strictly prohibited in Pgxcrown UDFs. Database extensions cannot bypass effect sandboxing.", node)
  else:
    discard

  for child in node:
    checkSecurityPragmas(child)

proc checkSrfDirectCall*(callee: NimNode, errNode: NimNode) {.compileTime.} =
  ## Rejects direct calls to registered `SETOF`/SRF-only routines inside UDFs,
  ## because calling an SRF directly provides no PostgreSQL `ReturnSetInfo` context.
  if callee.kind == nnkIdent:
    let fnName = stripStars(callee.repr)
    if isSrfOnlyName(fnName):
      error("❌ Cannot call SETOF/SRF routine '" & fnName &
            "' directly inside a UDF (SETOF routines require a PostgreSQL ReturnSetInfo/SRF context). " &
            "Move shared pure-Nim logic into 'private/', an unexported helper proc, or a {.noSql.} helper.", errNode)

proc isLegacyReturnCall*(node: NimNode): bool {.compileTime.} =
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

const LowlevelFcinfoCallees = [
  "getdatum", "isargnull", "getarg",
  "getint64", "getint32", "getint16", "getint8",
  "getuint64", "getuint32", "getuint16", "getuint8",
  "getfloat8", "getfloat4", "getbool", "getchar", "getoid", "getcstring",
  "getpgtext", "getjsonnode", "getheaptupleheader", "getjsonbview"
]

proc usesLowlevelFcinfo*(node: NimNode): bool {.compileTime.} =
  ## Returns `true` when `node` references PostgreSQL `fcinfo`, `PG_GETARG_*`,
  ## `PG_RETURN_*`, `return*`/`SRF_RETURN_*` templates, or `get*` argument
  ## extractors that require the inline V1 `fcinfo` frame.
  case node.kind
  of nnkIdent:
    let s = node.strVal
    if s == "fcinfo" or s.startsWith("PG_GETARG_") or s.startsWith("PG_RETURN_"):
      return true
  of nnkCall, nnkCommand:
    if isLegacyReturnCall(node):
      return true
    if node.len > 0 and node[0].kind == nnkIdent:
      let raw = node[0].strVal
      let low = raw.toLowerAscii()
      if low in LowlevelFcinfoCallees or raw.startsWith("PG_GETARG_") or raw.startsWith("PG_RETURN_"):
        return true
  of nnkPragma:
    for p in node:
      if p.kind == nnkExprColonExpr and p[0].kind == nnkIdent and p[0].strVal.toLowerAscii() == "emit":
        let emitRepr = p[1].repr
        if "fcinfo" in emitRepr or "PG_GETARG_" in emitRepr or "PG_RETURN_" in emitRepr:
          return true
    return false
  of nnkDotExpr:
    if node.len > 0:
      return usesLowlevelFcinfo(node[0])
    return false
  else:
    discard
  for child in node:
    if usesLowlevelFcinfo(child):
      return true
  false

proc hasReturn*(node: NimNode): bool {.compileTime.} =
  ## Returns `true` when every control-flow path ending at `node` terminates in
  ## an explicit `return`, `raise`, or legacy return template call.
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

proc isStatement*(n: NimNode): bool {.compileTime.} =
  ## Classifies whether `n` behaves as a statement (rather than a trailing value
  ## expression) for implicit-return finalization.
  case n.kind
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
