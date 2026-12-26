## Layer 3 — Compile-Time AST Rewriting & Return-Path Helpers.
##
## **Internal module — never exported by `src/pgxcrown.nim`.**
##
## Transforms user UDF and iterator bodies before C-ABI wrapping:
## - `analyzeNode`: rewrites `result -> userResult`, `echo -> report(notice, ...)`,
##   enforces `checkSrfDirectCall` on calls/commands, and injects `checkStackDepth()`
##   into nested non-`importc` `proc`/`func` definitions.
## - `walkProcBody`: reusable recursive transformer applying a callback to every
##   `nnkReturnStmt` in the current routine without descending into nested routines.
## - `rewriteResultIdent`: substitutes `nnkIdent("result")` with a target symbol.
## - `finalizeImplicitReturn`: turns trailing expressions into explicit `return`
##   statements or appends `return userResult` when the body ends with a statement.

import std/macros
import ./macro_checks
import ../reports/reports

const
  NestedRoutineKinds = {nnkProcDef, nnkFuncDef, nnkIteratorDef, nnkTemplateDef, nnkMacroDef}
  PassThroughContainerKinds = {
    nnkPrefix, nnkDotExpr, nnkEmpty, nnkCommentStmt, nnkTypeSection, nnkTypeDef,
    nnkObjectTy, nnkRecList, nnkEnumTy, nnkEnumFieldDef, nnkRefTy, nnkPtrTy,
    nnkDistinctTy, nnkTupleTy, nnkBracket, nnkCurly, nnkPar, nnkSym, nnkLambda,
    nnkDo, nnkAccQuoted, nnkFormalParams, nnkTableConstr, nnkTupleConstr,
    nnkObjConstr, nnkConv, nnkHiddenStdConv, nnkHiddenSubConv, nnkStmtListExpr,
    nnkElifBranch, nnkElse, nnkElifExpr, nnkElseExpr, nnkOfBranch, nnkPragma,
    nnkExprColonExpr, nnkPragmaExpr, nnkExprEqExpr, nnkWhenStmt, nnkBreakStmt,
    nnkContinueStmt, nnkRaiseStmt, nnkFinally, nnkDefer, nnkYieldStmt,
    nnkTemplateDef, nnkIteratorDef
  }
  RawChildWalkKinds = {
    nnkTryStmt, nnkExceptBranch, nnkConstSection, nnkLetSection,
    nnkConstDef, nnkIdentDefs, nnkCast, nnkVarTuple
  }

proc analyzeNode*(code: NimNode, rewriteResult: bool = true): NimNode {.compileTime.}

proc checkProcDef(code: NimNode): NimNode {.compileTime.} =
  ## Injects a `checkStackDepth()` guard at the entry of nested non-`importc`
  ## helper routines and analyzes their body with `rewriteResult = false`.
  if code.len >= 7 and code[^1].kind != nnkEmpty:
    var isImp = false
    if code.pragma.kind != nnkEmpty:
      for p in code.pragma:
        let pName = (if p.kind == nnkExprColonExpr: p[0].repr else: p.repr)
        if pName == "importc" or pName == "IMPORTC":
          isImp = true
          break
    if not isImp:
      var res = copyNimTree(code)
      res[^1] = newStmtList(
        newCall(bindSym("checkStackDepth")),
        analyzeNode(code[^1], rewriteResult = false)
      )
      return res
  code

proc checkCallSection(code: NimNode, rewriteResult: bool): NimNode {.compileTime.} =
  ## Validates a call expression against SRF-only `DirectFunctionCall` misuse
  ## and recursively analyzes its callee (if non-ident) and arguments.
  checkSrfDirectCall(code[0], code)
  let analyzedCallee =
    if code[0].kind == nnkIdent: code[0]
    else: analyzeNode(code[0], rewriteResult)
  var args: seq[NimNode] = @[]
  for child in code[1 .. ^1]:
    args.add analyzeNode(child, rewriteResult)
  newCall(analyzedCallee, args)

proc analyzeNode*(code: NimNode, rewriteResult: bool = true): NimNode {.compileTime.} =
  ## Recursively rewrites a UDF or iterator AST body while enforcing Pgxcrown's
  ## allowed instruction whitelist and stack-depth/SRF safety checks.
  ##
  ## Rules preserved identically:
  ## - `echo x` is lowered to `report(notice, x)`.
  ## - `result` is rewritten to `userResult` when `rewriteResult` is `true`.
  ## - Nested non-`importc` procs/funcs receive `checkStackDepth()`.
  ## - Calls to SRF-only routines fail fast at compile time.
  result = newNimNode(code.kind)
  case code.kind
  of nnkVarSection:
    for identdef in code:
      result.add newIdentDefs(identdef[0], identdef[1], analyzeNode(identdef[2], rewriteResult))
  of nnkAsgn:
    result = code
    result[0] = analyzeNode(code[0], rewriteResult)
    result[1] = analyzeNode(code[1], rewriteResult)
  of nnkCall:
    if code[0].repr == "echo":
      result = newCall(bindSym("report"), [bindSym("notice"), analyzeNode(code[1], rewriteResult)])
    else:
      result = checkCallSection(code, rewriteResult)
  of nnkCommand:
    if code[0].repr == "echo":
      result = newCall(bindSym("report"), [bindSym("notice"), analyzeNode(code[1], rewriteResult)])
    else:
      checkSrfDirectCall(code[0], code)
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
  of nnkBracketExpr, nnkStmtList, nnkWhileStmt:
    for child in code:
      result.add analyzeNode(child, rewriteResult)
  of nnkForStmt:
    result.add code[0]
    for stmt in code[1 .. ^1]:
      result.add analyzeNode(stmt, rewriteResult)
  of nnkInfix:
    result = code
    result[1] = analyzeNode(code[1], rewriteResult)
    result[2] = analyzeNode(code[2], rewriteResult)
  of nnkIfExpr, nnkIfStmt:
    for branch in code:
      var newBranch = newNimNode(branch.kind)
      if branch.kind == nnkElifBranch:
        newBranch.add analyzeNode(branch[0], rewriteResult)
        newBranch.add analyzeNode(branch[1], rewriteResult)
      elif branch.kind == nnkElse:
        newBranch.add analyzeNode(branch[0], rewriteResult)
      else:
        for child in branch:
          newBranch.add analyzeNode(child, rewriteResult)
      result.add newBranch
  of nnkCaseStmt:
    result.add analyzeNode(code[0], rewriteResult)
    for branch in code[1 .. ^1]:
      var newBranch = newNimNode(branch.kind)
      for child in branch:
        newBranch.add analyzeNode(child, rewriteResult)
      result.add newBranch
  of nnkReturnStmt, nnkDiscardStmt:
    if rewriteResult:
      code[0] = analyzeNode(code[0], rewriteResult)
      result = code
    else:
      for child in code:
        result.add analyzeNode(child, rewriteResult)
  of nnkProcDef, nnkFuncDef:
    result = checkProcDef(code)
  of PassThroughContainerKinds:
    if code.len == 0:
      result = code
    else:
      for child in code:
        result.add analyzeNode(child, rewriteResult)
  of RawChildWalkKinds:
    for child in code:
      result.add analyzeNode(child, rewriteResult)
  else:
    raise newException(Exception, "Unsupported instruction: " & $code.treerepr)

proc walkProcBody*(node: NimNode, onReturn: proc(n: NimNode): NimNode): NimNode {.compileTime.} =
  ## Applies `onReturn` to every `nnkReturnStmt` in `node` while leaving nested
  ## routine definitions (`proc`/`func`/`iterator`/`template`/`macro`) untouched.
  if node.kind == nnkReturnStmt:
    return onReturn(node)
  if node.kind in NestedRoutineKinds:
    return node
  if node.len == 0:
    return node
  result = newNimNode(node.kind)
  for child in node:
    result.add walkProcBody(child, onReturn)

proc rewriteResultIdent*(n: NimNode, target: NimNode): NimNode {.compileTime.} =
  ## Replaces every bare `nnkIdent("result")` inside `n` with a copy of `target`.
  if n.kind == nnkIdent and n.repr == "result":
    return target.copyNimTree()
  if n.len == 0:
    return n
  result = newNimNode(n.kind)
  for child in n:
    result.add rewriteResultIdent(child, target)

proc finalizeImplicitReturn*(body: var NimNode, hasRetType: bool) {.compileTime.} =
  ## Ensures a non-void routine body without an explicit terminal return either
  ## appends `return userResult` (when ending in a statement) or wraps its
  ## trailing expression in `return`.
  if not hasReturn(body) and hasRetType and body.len > 0:
    if isStatement(body[^1]):
      body.add newTree(nnkReturnStmt, ident("userResult"))
    else:
      body[^1] = newTree(nnkReturnStmt, body[^1])
