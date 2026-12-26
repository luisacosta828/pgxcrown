import std/strutils
const pgIncludeDirServer = staticExec("pg_config --includedir-server").strip()
const pgIncludeDir = staticExec("pg_config --includedir").strip()
{.passC: "-I" & (if pgIncludeDirServer.len > 0: pgIncludeDirServer else: "/usr/include/postgresql/14/server") & " -I" & (if pgIncludeDir.len > 0: pgIncludeDir else: "/usr/include/postgresql").}
import unittest
import std/[sets, strutils, options]
import ../src/pgxcrown

{.emit: """
#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#undef sprintf
#undef vsprintf
#undef snprintf
#undef vsnprintf
#undef strerror
int pg_sprintf(char *str, const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    int ret = vsprintf(str, fmt, args);
    va_end(args);
    return ret;
}
int pg_snprintf(char *str, size_t count, const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    int ret = vsnprintf(str, count, fmt, args);
    va_end(args);
    return ret;
}
int pg_vsnprintf(char *str, size_t count, const char *fmt, va_list args) {
    return vsnprintf(str, count, fmt, args);
}
char *pg_strerror(int errnum) {
    return strerror(errnum);
}
""".}

suite "Pgxcrown - Zero-Cost Fast-Path PgText String Suite":

  test "PgText basic semantics, indexing, and iteration":
    var raw = "PostgreSQL + Nim = Zero-Copy"
    let pt = toPgText(raw)

    check pt.len == raw.len
    check pt.low == 0
    check pt.high == raw.len - 1
    check pt[0] == 'P'
    check pt[4] == 'g'
    check pt[13] == 'N'

    var collected = ""
    for ch in pt:
      collected.add(ch)
    check collected == raw

    var count = 0
    for i, ch in pt:
      check ch == raw[i]
      count += 1
    check count == raw.len

  test "PgText zero-copy slicing":
    var raw = "database-kernel-optimization"
    let pt = toPgText(raw)

    let s1 = pt[0 .. 7]
    check s1.len == 8
    check s1 == "database"

    let s2 = pt[9 .. 14]
    check s2.len == 6
    check s2 == "kernel"

    let s3 = pt[16 .. 27]
    check s3.len == 12
    check s3 == "optimization"

    # Out of bounds or invalid slices return empty PgText safely
    let sEmpty = pt[20 .. 5]
    check sEmpty.len == 0

  test "PgText comparisons and predicates":
    let a = toPgText("apple")
    let b = toPgText("apple")
    let c = toPgText("banana")

    check a == b
    check a != c
    check a == "apple"
    check "apple" == a
    check a != "banana"
    check a < c
    check a <= b

    let text = toPgText("PostgreSQL-17-UDF")
    check text.startsWith("Postgre")
    check text.startsWith(toPgText("Postgre"))
    check not text.startsWith("MySQL")

    check text.endsWith("UDF")
    check text.endsWith(toPgText("UDF"))
    check not text.endsWith("Postgre")

    check text.contains('1')
    check text.contains("SQL")
    check text.contains(toPgText("17"))
    check not text.contains("Redis")

    check text.find('-') == 10
    check text.find("17") == 11
    check text.find("NotFound") == -1

  test "PgText zero-copy whitespace stripping":
    let padded = toPgText("  \t\n hello world  \r\n ")
    let stripped = padded.strip()
    check stripped.len == 11
    check stripped == "hello world"

    let alreadyClean = toPgText("clean")
    check alreadyClean.strip() == "clean"

    let allSpaces = toPgText("   \t  ")
    check allSpaces.strip().len == 0

  test "PgText case conversions and concatenation":
    let mixed = toPgText("PgxCrown Fast Text")
    check mixed.toLowerAscii() == "pgxcrown fast text"
    check mixed.toUpperAscii() == "PGXCROWN FAST TEXT"

    let part1 = toPgText("Hello ")
    let part2 = toPgText("World")
    check (part1 & part2) == "Hello World"
    check (part1 & "Nim") == "Hello Nim"
    check ("Prefix: " & part2) == "Prefix: World"
    check (part2 & '!') == "World!"

  test "PgText interoperability with standard procs via implicit converter":
    proc takesNimString(s: string): string =
      "Received: " & s

    let pt = toPgText("test string")
    let res = takesNimString(pt)
    check res == "Received: test string"

    # Test with strutils join
    let words = @["One", "Two", "Three"]
    let sep = toPgText("::")
    let joined = words.join(sep)
    check joined == "One::Two::Three"

  test "PgText hashing and HashSet/Table usage":
    var textSet = initHashSet[PgText]()
    textSet.incl(toPgText("key1"))
    textSet.incl(toPgText("key2"))
    textSet.incl(toPgText("key1")) # duplicate

    check textSet.len == 2
    check toPgText("key1") in textSet
    check toPgText("key2") in textSet
    check toPgText("key3") notin textSet

  test "PgText empty and null safety":
    let empty = initPgText()
    check empty.len == 0
    check $empty == ""
    check empty == ""
    check empty.strip().len == 0
    check empty.find('a') == -1
    check not empty.startsWith("a")
    check not empty.endsWith("a")

  test "Full std/strutils standard library interoperability":
    let numPt = toPgText("4294967")
    check parseInt(numPt) == 4294967

    let floatPt = toPgText("3.14159265")
    check abs(parseFloat(floatPt) - 3.14159265) < 1e-6

    let csvPt = toPgText("postgres,nim,pgxcrown")
    check csvPt.split(',') == @["postgres", "nim", "pgxcrown"]

    let wsPt = toPgText("zero   copy\tstring\nview")
    check wsPt.splitWhitespace() == @["zero", "copy", "string", "view"]

    let repPt = toPgText("quick brown fox")
    check repPt.replace("brown", "red") == "quick red fox"

    let countPt = toPgText("mississippi")
    check countPt.count('s') == 4
    check countPt.count('p') == 2

    let rep = toPgText("abc")
    check rep.repeat(3) == "abcabcabc"
    check rep.align(6) == "   abc"
    check rep.alignLeft(6) == "abc   "

  test "returnPgText supports distinct strings and custom base types":
    type Nickname = distinct string
    let nick = Nickname("postgres_pro")
    let pt = toPgText("hello")
    let str = "world"
    let cs = cstring("nim")

    # Verify compiles and executes
    check compiles(returnPgText(nick))
    check compiles(returnPgText(pt))
    check compiles(returnPgText(str))
    check compiles(returnPgText(cs))

  test "toString handles empty, nil dataPtr, zero/negative lengths, and embedded NUL bytes":
    let empty = initPgText()
    check empty.isEmpty
    check toString(empty) == ""
    let emptyImplicit: string = empty
    check emptyImplicit == ""

    let nilPos = toPgText(nil, 5)
    check nilPos.isEmpty
    check toString(nilPos) == ""
    let nilPosImplicit: string = nilPos
    check nilPosImplicit == ""

    let nilNeg = toPgText(nil, -5)
    check nilNeg.isEmpty
    check toString(nilNeg) == ""
    let nilNegImplicit: string = nilNeg
    check nilNegImplicit == ""

    var buf = ['a', 'b', 'c']
    let zeroLen = toPgText(addr buf[0], 0)
    check zeroLen.isEmpty
    check toString(zeroLen) == ""
    let zeroLenImplicit: string = zeroLen
    check zeroLenImplicit == ""

    let negLen = toPgText(addr buf[0], -5)
    check negLen.isEmpty
    check toString(negLen) == ""
    let negLenImplicit: string = negLen
    check negLenImplicit == ""

    # Internal pointer fields are private (query_builder.raw(string) shadows `.raw` via toString converter)
    check not compiles(empty.dataPtr)
    check not compiles(empty.viewLen)
    check not compiles(PgText(raw: nil))

    var nulBuf = ['a', 'b', '\0', 'c', 'd', '\0', 'e', 'f']
    let nulTxt = toPgText(addr nulBuf[0], nulBuf.len)
    let s: string = nulTxt
    check s.len == 8
    check s == "ab\0cd\0ef"

  test "optPgTextToOptString handles some with NULs and none":
    var nulBuf = ['x', '\0', 'y', '\0', 'z']
    let nulTxt = toPgText(addr nulBuf[0], nulBuf.len)
    let optSome = some(nulTxt)
    let sSome: Option[string] = optSome
    check sSome.isSome
    check sSome.get.len == 5
    check sSome.get == "x\0y\0z"
    check optPgTextToOptString(optSome) == some("x\0y\0z")

    let optNone = none(PgText)
    let sNone: Option[string] = optNone
    check sNone.isNone
    check optPgTextToOptString(optNone).isNone

  test "toString and optPgTextToOptString are callable inside noSideEffect tags: [] procs":
    proc pureConvert(t: PgText, o: Option[PgText]): (string, string, Option[string], Option[string]) {.noSideEffect, tags: [].} =
      let implicitStr: string = t
      let explicitStr = toString(t)
      let implicitOpt: Option[string] = o
      let explicitOpt = optPgTextToOptString(o)
      (implicitStr, explicitStr, implicitOpt, explicitOpt)

    var nulBuf = ['p', 'g', '\0', 'x']
    let nulTxt = toPgText(addr nulBuf[0], nulBuf.len)
    let (s1, s2, o1, o2) = pureConvert(nulTxt, some(nulTxt))
    check s1 == "pg\0x"
    check s2 == "pg\0x"
    check o1 == some("pg\0x")
    check o2 == some("pg\0x")

    let (e1, e2, n1, n2) = pureConvert(initPgText(), none(PgText))
    check e1 == ""
    check e2 == ""
    check n1.isNone
    check n2.isNone

