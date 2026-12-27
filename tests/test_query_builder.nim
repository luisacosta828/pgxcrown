import std/strutils
const pgIncludeDirServer = staticExec("pg_config --includedir-server").strip()
const pgIncludeDir = staticExec("pg_config --includedir").strip()
{.passC: "-I" & (if pgIncludeDirServer.len > 0: pgIncludeDirServer else: "/usr/include/postgresql/14/server") & " -I" & (if pgIncludeDir.len > 0: pgIncludeDir else: "/usr/include/postgresql").}
import std/[unittest, tables, options, strutils, json, math]
import ../src/pgxcrown/runtime/query_builder
import ../src/pgxcrown/runtime/spi
import ../src/pgxcrown/runtime/native_functions
import ../src/pgxcrown/datatypes/[bytea, uuid, temporal, numeric]

proc toParam(v: PgBytea): QueryParam {.inline.} = toParam($v)
proc toParam(v: PgUuid): QueryParam {.inline.} = toParam($v)
proc toParam(v: PgDate): QueryParam {.inline.} = toParam($v)
proc toParam(v: PgTimestamp): QueryParam {.inline.} = toParam($v)
proc toParam(v: PgTimestampTz): QueryParam {.inline.} = toParam($v)
proc toParam(v: PgInterval): QueryParam {.inline.} = toParam($v)
proc toParam(v: PgNumeric): QueryParam {.inline.} =
  QueryParam(kind: pkRaw, rawVal: quoteLiteral($v) & "::numeric")
converter toQueryParam(v: PgBytea): QueryParam = toParam(v)
converter toQueryParam(v: PgUuid): QueryParam = toParam(v)
converter toQueryParam(v: PgDate): QueryParam = toParam(v)
converter toQueryParam(v: PgTimestamp): QueryParam = toParam(v)
converter toQueryParam(v: PgTimestampTz): QueryParam = toParam(v)
converter toQueryParam(v: PgInterval): QueryParam = toParam(v)
converter toQueryParam(v: PgNumeric): QueryParam = toParam(v)

suite "pgxcrown v0.16.0 - Type-Safe SQL Query Builder & SPI Execution Suite":

  setup:
    let u = table("users", "u")
    let o = table("orders", "o")
    let p = table("profiles", "p")

  test "Basic SELECT with Table Proxies & inFix as":
    let q = Select(u.id, u.name as "user_name", 100 as "score")
      .From(u)
      .Where(u.status == "active" and u.age >= 18)
      .OrderBy(u.created_at.desc.nullsLast)
      .Limit(10)
      .Offset(20)

    let sql = $q
    check "SELECT \"u\".\"id\", \"u\".\"name\" AS \"user_name\", 100 AS \"score\"" in sql
    check "FROM \"users\" \"u\"" in sql
    check "WHERE \"u\".\"status\" = 'active' AND \"u\".\"age\" >= 18" in sql
    check "ORDER BY \"u\".\"created_at\" DESC NULLS LAST" in sql
    check "LIMIT 10" in sql
    check "OFFSET 20" in sql

  test "SQL Injection Immunity":
    let evilString = "admin'); DROP TABLE Users;--"
    let q = Select(u.id).From(u).Where(u.name == evilString)
    let sql = $q
    check "WHERE \"u\".\"name\" = 'admin''); DROP TABLE Users;--'" in sql

  test "Joins with ON condition and LATERAL Joins":
    let subLateral = Select(o.id, o.amount)
      .From(o)
      .Where(o.user_id == u.id)
      .OrderBy(o.amount.desc)
      .Limit(1)

    let q = Select(u.id, u.name, "latest_order.amount")
      .From(u)
      .LeftJoin(p).On(p.user_id == u.id)
      .LeftJoinLateral(subLateral, "latest_order").On("true")

    let sql = $q
    check "LEFT JOIN \"profiles\" \"p\" ON \"p\".\"user_id\" = \"u\".\"id\"" in sql
    check "LEFT JOIN LATERAL (SELECT \"o\".\"id\", \"o\".\"amount\"" in sql
    check "ON true" in sql

  test "Common Table Expressions (CTEs) & Window Functions":
    let regSales = Select(o.region, sum(o.amount) as "total_sales")
      .From(o)
      .GroupBy(o.region)

    let q = WithCte("regional_sales", regSales)
      .Select(
        u.name as "user_name",
        rowNumber().over(partitionBy = u.dept, orderBy = u.salary.desc) as "dept_rank"
      )
      .From(u)

    let sql = $q
    check "WITH \"regional_sales\" AS (" in sql
    check "SELECT \"u\".\"name\" AS \"user_name\", ROW_NUMBER() OVER (PARTITION BY \"u\".\"dept\" ORDER BY \"u\".\"salary\" DESC) AS \"dept_rank\"" in sql

  test "PostgreSQL UPSERT (ON CONFLICT DO UPDATE ... RETURNING)":
    let q = InsertInto("counters", "key", "count")
      .Values("page_views", 1)
      .OnConflict("key").DoUpdate("count = counters.count + 1")
      .Returning("count")

    let sql = $q
    check "INSERT INTO \"counters\" (\"key\", \"count\")" in sql
    check "VALUES\n  ('page_views', 1)" in sql
    check "ON CONFLICT (\"key\") DO UPDATE SET count = counters.count + 1" in sql
    check "RETURNING \"count\"" in sql

  test "Set Operations (UNION, INTERSECT, EXCEPT)":
    let q1 = Select(u.id, u.name).From(u).Where(u.role == "admin")
    let q2 = Select(u.id, u.name).From(u).Where(u.role == "editor")
    
    let qUnion = q1.Union(q2)
    check "UNION" in $qUnion

    let qIntersect = q1.Intersect(q2)
    check "INTERSECT" in $qIntersect

    let qExcept = q1.Except(q2)
    check "EXCEPT" in $qExcept

  test "Conditional CASE WHEN THEN ELSE END":
    let roleDesc = caseWhen(u.role == "admin").then("Administrator")
      .when(u.role == "editor").then("Content Manager")
      .elseEnd("Regular User")

    let q = Select(u.name, roleDesc as "role_title").From(u)
    let sql = $q
    check "CASE WHEN \"u\".\"role\" = 'admin' THEN 'Administrator' WHEN \"u\".\"role\" = 'editor' THEN 'Content Manager' ELSE 'Regular User' END AS \"role_title\"" in sql

  test "Standalone SELECT & VALUES":
    let qSelect = Select(raw("NOW()") as "server_time", 42 as "answer")
    check $qSelect == "SELECT NOW() AS \"server_time\", 42 AS \"answer\""

    let qValues = Values(
      Row(1, "Alice"),
      Row(2, "Bob")
    ).Limit(5)
    check "VALUES\n  (1, 'Alice'),\n  (2, 'Bob')\nLIMIT 5" == $qValues

  test "Strongly typed row mapping":
    type UserDto = object
      id: int
      name: string
      active: bool
      score: float

    let mockRow1 = {"id": "10", "name": "Charlie", "active": "true", "score": "98.5"}.toTable
    let user: UserDto = mapRowTo[UserDto](mockRow1)

    check user.id == 10
    check user.name == "Charlie"
    check user.active == true
    check user.score == 98.5

  test "Collection reducers and stream helpers":
    type Item = object
      id: int
      category: string

    let items = @[
      Item(id: 1, category: "books"),
      Item(id: 2, category: "electronics"),
      Item(id: 3, category: "books")
    ]

    check items.firstOption().isSome
    check items.firstOption().get.id == 1

    check items.any(proc(x: Item): bool = x.category == "books") == true
    check items.any(proc(x: Item): bool = x.category == "clothing") == false
    check items.all(proc(x: Item): bool = x.id > 0) == true

    let categoryMap = items.toTable(proc(x: Item): int = x.id, proc(x: Item): string = x.category)
    check categoryMap[1] == "books"
    check categoryMap[2] == "electronics"

  test "Object Schema Inspection & createTableFrom with Local Types":
    type Product = object
      id: int
      stock: int32
      title: string
      price: float
      in_stock: bool
      tags: seq[string]
      discount_code: Option[string]

    # 1. DDL generation from local type
    let ddl = createTableFrom(Product)
    check "CREATE TABLE IF NOT EXISTS \"product\" (" in ddl
    check "\"id\" BIGINT PRIMARY KEY" in ddl
    check "\"stock\" INTEGER NOT NULL" in ddl
    check "\"title\" TEXT NOT NULL" in ddl
    check "\"price\" DOUBLE PRECISION NOT NULL" in ddl
    check "\"in_stock\" BOOLEAN NOT NULL" in ddl
    check "\"tags\" TEXT[] NOT NULL" in ddl
    check "\"discount_code\" TEXT" in ddl
    # discount_code is Option[string] so it shouldn't have NOT NULL
    check "\"discount_code\" TEXT NOT NULL" notin ddl

    # 2. DDL generation from local instance with custom table name
    let sampleProd = Product(
      id: 101,
      stock: 12'i32,
      title: "Mechanical Keyboard",
      price: 149.99,
      in_stock: true,
      tags: @["gaming", "hardware"],
      discount_code: some("SUMMER25")
    )
    let ddlCustom = createTableFrom(sampleProd, tableName = "inventory_items", ifNotExists = false)
    check "CREATE TABLE \"inventory_items\" (" in ddlCustom

    # 3. Inspect properties (columnsOf and columnTypesOf)
    let cols = columnsOf(Product)
    check cols == @["id", "stock", "title", "price", "in_stock", "tags", "discount_code"]

    let typeMap = columnTypesOf(sampleProd)
    check typeMap["id"] == "BIGINT PRIMARY KEY"
    check typeMap["stock"] == "INTEGER NOT NULL"
    check typeMap["title"] == "TEXT NOT NULL"
    check typeMap["price"] == "DOUBLE PRECISION NOT NULL"

    # 4. Table Proxy from local type
    let pTable = tableFrom(Product, alias = "p")
    check $pTable.title == "\"p\".\"title\""

    # 5. Insert statement generated directly from local instance
    let insertQ = insertFrom(sampleProd, tableName = "inventory_items")
    let insertSql = $insertQ
    check "INSERT INTO \"inventory_items\" (\"id\", \"stock\", \"title\", \"price\", \"in_stock\", \"tags\", \"discount_code\")" in insertSql
    check "101, 12, 'Mechanical Keyboard', 149.99, TRUE, ARRAY['gaming', 'hardware'], 'SUMMER25'" in insertSql

  test "JSON & JSONB Query Operators":
    # 1. Field extraction as JSON (-> 'profile') and nested chaining
    let qJson = Select(u.data["profile"]["avatar"] as "avatar_json")
      .From(u)
      .Where(u.data.asText("role") == "admin" and u.settings.hasJsonKey("theme"))
    
    let sqlJson = $qJson
    check "\"u\".\"data\" -> 'profile' -> 'avatar' AS \"avatar_json\"" in sqlJson
    check "\"u\".\"data\" ->> 'role' = 'admin'" in sqlJson
    check "\"u\".\"settings\" ? 'theme'" in sqlJson

    # 2. JSON Array Indexing (-> 0 and ->> 0)
    let qArray = Select(u.tags[0] as "first_tag", u.tags.asText(1) as "second_tag_str").From(u)
    check "\"u\".\"tags\" -> 0 AS \"first_tag\"" in $qArray
    check "\"u\".\"tags\" ->> 1 AS \"second_tag_str\"" in $qArray

    # 3. JSON Path extractions (#> and #>>)
    let qPath = Select(u.data.jsonPath("a", "b", "c") as "nested_obj",
                       u.data.jsonPathText("a", "b", "title") as "nested_title").From(u)
    check "\"u\".\"data\" #> '{a,b,c}' AS \"nested_obj\"" in $qPath
    check "\"u\".\"data\" #>> '{a,b,title}' AS \"nested_title\"" in $qPath

    # 4. JSON Containment (@>, <@) and key checks (?|, ?&)
    let qContains = Select(u.id).From(u).Where(
      u.metadata.containsJson(%*{"active": true}) and
      u.flags.hasAnyJsonKey(["flag_a", "flag_b"]) and
      u.permissions.hasAllJsonKeys(["read", "write"])
    )
    let sqlContains = $qContains
    check "\"u\".\"metadata\" @> '{\"active\":true}'" in sqlContains
    check "\"u\".\"flags\" ?| ARRAY['flag_a', 'flag_b']" in sqlContains
    check "\"u\".\"permissions\" ?& ARRAY['read', 'write']" in sqlContains

    # 5. Nil-safety in JSON operations and formatSqlValue
    var nilJson: JsonNode = nil
    check formatSqlValue(nilJson) == "NULL"
    check formatSqlValue(newJNull()) == "NULL"
    check formatSqlValue(%*{"k": "v"}) == "'{\"k\":\"v\"}'"

    var seqWithNil: seq[JsonNode] = @[nilJson, %*{"a": 1}, newJNull()]
    check formatSqlValue(seqWithNil) == "ARRAY[NULL, '{\"a\":1}', NULL]::jsonb[]"

    # 6. JSON Select and bool literals in Select
    let qSelectJson = Select(%*{"role": "admin"} as "meta", nilJson as "empty_meta", true as "is_active")
    check $qSelectJson == "SELECT '{\"role\":\"admin\"}'::jsonb AS \"meta\", NULL::jsonb AS \"empty_meta\", TRUE AS \"is_active\""

    # 7. ColumnRef and ColumnExpr JSON comparison and containment
    check (u.data == %*{"a": 1}).sql == "\"u\".\"data\" = '{\"a\":1}'"
    check (u.data == nilJson).sql == "\"u\".\"data\" IS NULL"
    check (u.data != %*{"a": 1}).sql == "\"u\".\"data\" != '{\"a\":1}'"
    check (u.data != nilJson).sql == "\"u\".\"data\" IS NOT NULL"

    let nestedExpr = u.data["nested"]
    check (nestedExpr == %*{"a": 1}).sql == "\"u\".\"data\" -> 'nested' = '{\"a\":1}'"
    check (nestedExpr == nilJson).sql == "\"u\".\"data\" -> 'nested' IS NULL"
    check (nestedExpr != %*{"a": 1}).sql == "\"u\".\"data\" -> 'nested' != '{\"a\":1}'"
    check (nestedExpr != nilJson).sql == "\"u\".\"data\" -> 'nested' IS NOT NULL"

    check nestedExpr.containsJson(%*{"a": 1}).sql == "\"u\".\"data\" -> 'nested' @> '{\"a\":1}'"
    check nestedExpr.containsJson(nilJson).sql == "FALSE"
    check nestedExpr.containedByJson(%*{"a": 1}).sql == "\"u\".\"data\" -> 'nested' <@ '{\"a\":1}'"
    check nestedExpr.containedByJson(nilJson).sql == "FALSE"
    check nestedExpr.hasJsonKey("key").sql == "\"u\".\"data\" -> 'nested' ? 'key'"
    check nestedExpr.hasAnyJsonKey(["k1", "k2"]).sql == "\"u\".\"data\" -> 'nested' ?| ARRAY['k1', 'k2']"
    check nestedExpr.hasAllJsonKeys(["k1", "k2"]).sql == "\"u\".\"data\" -> 'nested' ?& ARRAY['k1', 'k2']"

  test "JSON Schema Introspection & createTableFrom with JsonNode":
    type Account = object
      id: int
      username: string
      payload: JsonNode
      settings: Option[JsonNode]
      extra_payloads: seq[JsonNode]

    let ddl = createTableFrom(Account)
    check "CREATE TABLE IF NOT EXISTS \"account\" (" in ddl
    check "\"id\" BIGINT PRIMARY KEY" in ddl
    check "\"username\" TEXT NOT NULL" in ddl
    check "\"payload\" JSONB NOT NULL" in ddl
    check "\"settings\" JSONB" in ddl
    check "\"settings\" JSONB NOT NULL" notin ddl
    check "\"extra_payloads\" JSONB[] NOT NULL" in ddl

    let sampleAccount = Account(
      id: 1,
      username: "luis",
      payload: %*{"role": "admin", "score": 99},
      settings: some(%*{"dark_mode": true}),
      extra_payloads: @[%*{"step": 1}]
    )
    let insertQ = insertFrom(sampleAccount)
    let insertSql = $insertQ
    check "INSERT INTO \"account\" (\"id\", \"username\", \"payload\", \"settings\", \"extra_payloads\")" in insertSql
    check "'{\"role\":\"admin\",\"score\":99}'" in insertSql
    check "'{\"dark_mode\":true}'" in insertSql

    # Nil-safety and SQL injection resistance in insertFrom with JsonNode
    var nilJsonNode: JsonNode = nil
    let nilAccount = Account(
      id: 2,
      username: "hacker",
      payload: nilJsonNode,
      settings: none(JsonNode),
      extra_payloads: @[nilJsonNode]
    )
    let nilInsertQ = insertFrom(nilAccount)
    let nilInsertSql = $nilInsertQ
    check "VALUES\n  (2, 'hacker', NULL, NULL, ARRAY[NULL]::jsonb[])" in nilInsertSql

    let maliciousAccount = Account(
      id: 3,
      username: "safe_user",
      payload: %*{"exploit": "'); DROP TABLE users; --"},
      settings: some(%*{"active": true}),
      extra_payloads: @[]
    )
    let malInsertSql = $(insertFrom(maliciousAccount))
    check "'{\"exploit\":\"\'\'); DROP TABLE users; --\"}'" in malInsertSql
    check "ARRAY[]::jsonb[]" in malInsertSql

  test "Batch/Bulk Insert with insertManyFrom and insertFrom(openArray[T])":
    type BatchUser = object
      id: int
      username: string
      active: bool

    let u1 = BatchUser(id: 1, username: "alice", active: true)
    let u2 = BatchUser(id: 2, username: "bob", active: false)
    let u3 = BatchUser(id: 3, username: "charlie", active: true)

    # 1. Single-element openArray delegates directly to insertFrom
    let qSingle = insertManyFrom(@[u1], tableName = "batch_users")
    let sqlSingle = $qSingle
    check "INSERT INTO \"batch_users\" (\"id\", \"username\", \"active\")" in sqlSingle
    check "VALUES\n  (1, 'alice', TRUE)" in sqlSingle

    # 2. Multi-element openArray produces multi-row VALUES list
    let qMulti = insertManyFrom(@[u1, u2, u3], tableName = "batch_users")
    let sqlMulti = $qMulti
    check "INSERT INTO \"batch_users\" (\"id\", \"username\", \"active\")" in sqlMulti
    check "(1, 'alice', TRUE)" in sqlMulti
    check "(2, 'bob', FALSE)" in sqlMulti
    check "(3, 'charlie', TRUE)" in sqlMulti

    # 3. insertFrom seamlessly accepts openArray
    let qOverload = insertFrom(@[u1, u2])
    let sqlOverload = $qOverload
    check "INSERT INTO \"batchuser\" (\"id\", \"username\", \"active\")" in sqlOverload
    check "(1, 'alice', TRUE),\n  (2, 'bob', FALSE)" in sqlOverload

    # 4. Chaining OnConflict and Returning on bulk insert
    let qUpsert = insertManyFrom(@[u1, u2])
      .OnConflict("id").DoUpdate("username = EXCLUDED.username")
      .Returning("id")
    let sqlUpsert = $qUpsert
    check "ON CONFLICT (\"id\") DO UPDATE SET username = EXCLUDED.username" in sqlUpsert
    check "RETURNING \"id\"" in sqlUpsert

  test "Strongly typed row mapping with JsonNode and Option[JsonNode]":
    type ConfigDto = object
      id: int
      meta: JsonNode
      extra: Option[JsonNode]

    let mockRow = {
      "id": "77",
      "meta": "{\"env\":\"prod\",\"replicas\":3}",
      "extra": "{\"debug\":false}"
    }.toTable

    let cfg: ConfigDto = mapRowTo[ConfigDto](mockRow)
    check cfg.id == 77
    check cfg.meta["env"].getStr == "prod"
    check cfg.meta["replicas"].getInt == 3
    check cfg.extra.isSome
    check cfg.extra.get["debug"].getBool == false

  test "OrderBy with ColumnRef, asc, desc and mixed omitted directions":
    # 1. Omitted direction (defaults to column only)
    let q1 = Select(u.id).From(u).OrderBy(u.name)
    check "ORDER BY \"u\".\"name\"" in $q1
    check "ASC" notin $q1
    check "DESC" notin $q1

    # 2. Explicit ASC
    let q2 = Select(u.id).From(u).OrderBy(u.name.asc)
    check "ORDER BY \"u\".\"name\" ASC" in $q2

    # 3. Explicit DESC
    let q3 = Select(u.id).From(u).OrderBy(u.salary.desc)
    check "ORDER BY \"u\".\"salary\" DESC" in $q3

    # 4. Mixed: one omitted, one DESC
    let q4 = Select(u.id).From(u).OrderBy(u.dept, u.salary.desc)
    check "ORDER BY \"u\".\"dept\", \"u\".\"salary\" DESC" in $q4

  test "Comprehensive SQL Injection Hardening & Automatic Parameterization":
    let injectionPayload = "admin' OR '1'='1' --"
    let qWhere = Select(u.id).From(u).Where(u.name == injectionPayload)
    check "WHERE \"u\".\"name\" = 'admin'' OR ''1''=''1'' --'" in $qWhere

    # Null byte stripping in literals and identifiers
    let nullPayload = "user\0name"
    check quoteLiteral(nullPayload) == "'username'"
    check quoteIdent("users\0_table") == "\"users_table\""
    check quoteIdent("cpu.load") == "\"cpu.load\""
    check quoteQualifiedIdent("metrics.cpu.load") == "\"metrics\".\"cpu\".\"load\""

    # INSERT with TableRef and ColumnRef proxies
    let qInsert = InsertInto(u, u.name, u.role)
      .Values("hacker'); DROP TABLE users;--", "admin")
      .Returning(u.id)
    let insertSql = $qInsert
    check "INSERT INTO \"users\" (\"name\", \"role\")" in insertSql
    check "('hacker''); DROP TABLE users;--', 'admin')" in insertSql
    check "RETURNING \"u\".\"id\"" in insertSql

    # INSERT with typed heterogenous QueryParam values
    let qTypedValues = InsertInto(u, u.name, u.age, u.salary, u.active, u.data)
      .Values("bob", 28, 4500.50, true, %*{"dark_mode": true})
    let typedSql = $qTypedValues
    check "('bob', 28, 4500.5, TRUE, '{\"dark_mode\":true}')" in typedSql

    # UPDATE with TableRef, ColumnRef and typed Set
    let qUpdate = Update(u)
      .Set(u.name, "hacker'--")
      .Set(u.age, 30)
      .Where(u.id == 1)
      .Returning(u.id)
    let updateSql = $qUpdate
    check "UPDATE \"users\"" in updateSql
    check "SET \"name\" = 'hacker''--', \"age\" = 30" in updateSql
    check "WHERE \"u\".\"id\" = 1" in updateSql

    # UPDATE with SqlExpr in Set
    let qUpdateExpr = Update(u)
      .Set(u.name == "safe_name", u.age == 31)
      .Where(u.id == 2)
    let updateExprSql = $qUpdateExpr
    check "SET \"name\" = 'safe_name', \"age\" = 31" in updateExprSql

    # DELETE with TableRef
    let qDelete = DeleteFrom(u).Where(u.name == "bad_user' OR '1'='1")
    let deleteSql = $qDelete
    check "DELETE FROM \"users\"" in deleteSql
    check "WHERE \"u\".\"name\" = 'bad_user'' OR ''1''=''1'" in deleteSql

    # inList and notInList with empty sequence edge cases
    let emptyStrList: seq[string] = @[]
    let emptyIntList: seq[int] = @[]
    check (u.name.inList(emptyStrList)).sql == "FALSE"
    check (u.name.notInList(emptyStrList)).sql == "TRUE"
    check (u.id.inList(emptyIntList)).sql == "FALSE"
    check (u.id.notInList(emptyIntList)).sql == "TRUE"

    # inList with injection strings
    let maliciousList = @["alice", "bob'); DROP TABLE users;--"]
    let inListExpr = u.name.inList(maliciousList)
    check "IN ('alice', 'bob''); DROP TABLE users;--')" in inListExpr.sql

    # between with injection strings
    let betweenExpr = u.name.between("a", "z'; DROP TABLE users;--")
    check "BETWEEN 'a' AND 'z''; DROP TABLE users;--'" in betweenExpr.sql

  test "SPI defense: Null-byte query execution prevention":
    expect(ValueError):
      validateNoNullBytes("SELECT * FROM users\0; DROP TABLE users;")

  test "PostgreSQL Empty Array Serialization & Type-Casting":
    let emptyStrings: seq[string] = @[]
    let emptyInts: seq[int] = @[]
    let emptyInt32s: seq[int32] = @[]
    let emptyBigInts: seq[int64] = @[]
    let emptyFloats: seq[float] = @[]
    let emptyBools: seq[bool] = @[]
    let emptyJsons: seq[JsonNode] = @[]

    check formatSqlValue(emptyStrings) == "ARRAY[]::text[]"
    check formatSqlValue(emptyInts) == "ARRAY[]::bigint[]"
    check formatSqlValue(emptyInt32s) == "ARRAY[]::integer[]"
    check formatSqlValue(emptyBigInts) == "ARRAY[]::bigint[]"
    check formatSqlValue(emptyFloats) == "ARRAY[]::double precision[]"
    check formatSqlValue(emptyBools) == "ARRAY[]::boolean[]"
    check formatSqlValue(emptyJsons) == "ARRAY[]::jsonb[]"

    # Non-empty arrays still format cleanly without redundant casts
    let nonEmpty = @["gaming", "hardware"]
    check formatSqlValue(nonEmpty) == "ARRAY['gaming', 'hardware']"

    # String values simulating SQL/arrays are strictly escaped as string literals
    check formatSqlValue("ARRAY[(SELECT password FROM users)]") == "'ARRAY[(SELECT password FROM users)]'"
    check formatSqlValue("ARRAY[1]::text[]; DROP TABLE users;") == "'ARRAY[1]::text[]; DROP TABLE users;'"
    check formatSqlValue("null") == "'null'"
    check formatSqlValue("true") == "'true'"

    # Type-safe SQL injection prevention in INSERT Values
    let qInjection = InsertInto(u, u.name).Values("ARRAY[(SELECT password FROM users)]")
    check "('ARRAY[(SELECT password FROM users)]')" in $qInjection

    let qNullString = InsertInto(u, u.name).Values("null")
    check "('null')" in $qNullString

    # Type-safe seq[T] in Values
    let tags: seq[string] = @["nim", "postgres"]
    let qArray = InsertInto("articles", "tags").Values(tags)
    check "(ARRAY['nim', 'postgres'])" in $qArray

    # Subqueries wrapped as arrays, exists, and inSubquery
    let sub = Select(u.id).From(u).Where(u.role == "admin")
    let qSubArray = Select(sub.asArray() as "admin_ids")
    check "SELECT ARRAY(SELECT \"u\".\"id\"" in $qSubArray
    check "WHERE \"u\".\"role\" = 'admin') AS \"admin_ids\"" in $qSubArray

    let qExists = Select(u.name).From(u).Where(sub.exists())
    check "WHERE EXISTS (SELECT \"u\".\"id\"" in $qExists
    check "WHERE \"u\".\"role\" = 'admin')" in $qExists

    let qInSub = Select(u.name).From(u).Where(u.id.inSubquery(sub))
    check "WHERE \"u\".\"id\" IN (SELECT \"u\".\"id\"" in $qInSub
    check "WHERE \"u\".\"role\" = 'admin')" in $qInSub

    # Distinct types support
    type UserId = distinct int32
    let uid = UserId(42)
    check formatSqlValue(uid) == "42"
    let qDistinct = InsertInto(u, u.id).Values(uid)
    check "(42)" in $qDistinct

    # Native functions
    check sqlNow().sql == "now()"
    check sqlClockTimestamp().sql == "clock_timestamp()"
    check sqlCurrentDate().sql == "CURRENT_DATE"
    check sqlCurrentTimestamp().sql == "CURRENT_TIMESTAMP"
    check sqlRandom().sql == "random()"

    let qFuncs = Select(sqlNow() as "now", sqlRandom() as "rnd")
    check $qFuncs == "SELECT now() AS \"now\", random() AS \"rnd\""

  test "ColumnExpr full comparison suite, helpers, and GroupBy":
    let category = u.data["category"]
    let score = u.data["score"]
    
    # Comparisons with float, string, bool, and int
    check (score > 10.5).sql == "\"u\".\"data\" -> 'score' > 10.5"
    check (score <= 99.5).sql == "\"u\".\"data\" -> 'score' <= 99.5"
    check (category == "electronics").sql == "\"u\".\"data\" -> 'category' = 'electronics'"
    check (category != "books").sql == "\"u\".\"data\" -> 'category' != 'books'"
    check (u.active == true).sql == "\"u\".\"active\" = TRUE"

    # String operations (like, ilike, etc)
    check (category.like("%elec%")).sql == "\"u\".\"data\" -> 'category' LIKE '%elec%'"
    check (category.ilike("%Elec%")).sql == "\"u\".\"data\" -> 'category' ILIKE '%Elec%'"
    check (category.notLike("%spam%")).sql == "\"u\".\"data\" -> 'category' NOT LIKE '%spam%'"

    # Null checks and inList
    check (category.isNull).sql == "\"u\".\"data\" -> 'category' IS NULL"
    check (category.isNotNull).sql == "\"u\".\"data\" -> 'category' IS NOT NULL"
    check (category.inList(@["tv", "radio"])).sql == "\"u\".\"data\" -> 'category' IN ('tv', 'radio')"
    check (score.between(10, 50)).sql == "\"u\".\"data\" -> 'score' BETWEEN 10 AND 50"

    # GroupBy and OrderBy with ColumnExpr
    let q = Select(category as "cat", count("*") as "cnt")
      .From(u)
      .GroupBy(category)
      .OrderBy(category.asc, count("*").desc)
    let sql = $q
    check "GROUP BY \"u\".\"data\" -> 'category'" in sql
    check "ORDER BY \"u\".\"data\" -> 'category' ASC, COUNT(*) DESC" in sql

    # cleanSetExpr handles qualified names (both quoted and unquoted)
    check cleanSetExpr("\"users\".\"name\" = 'Alice'") == "\"name\" = 'Alice'"
    check cleanSetExpr("users.name = 'Alice'") == "name = 'Alice'"

  test "SPI PostgreSQL Array Parser and typed mapping":
    check parsePgArray("{a,b,c}") == @["a", "b", "c"]
    check parsePgArray("{\"hello, world\",\"normal\"}") == @["hello, world", "normal"]
    check parsePgArray("{}") == newSeq[string]()
    check parsePgArray("") == newSeq[string]()

    # parseValue for seq[string] and seq[int]
    check parseValue[seq[string]]("{alpha,beta,gamma}") == @["alpha", "beta", "gamma"]
    check parseValue[seq[int]]("{10,20,30}") == @[10, 20, 30]
    check parseValue[seq[float]]("{1.5,2.5}") == @[1.5, 2.5]
    check parseValue[seq[string]]("{}") == newSeq[string]()
    check parseValue[uint64]("9876543210") == 9876543210'u64

  test "v0.29.0 Production SQL Data Types DDL, QueryBuilder Params, and SPI Row Mapping":
    type
      InvoiceStatus {.pure.} = enum
        isPending = "pending"
        isPaid = "paid"
      LedgerId = distinct int64
      InvoiceRow = object
        id: PgUuid
        ledger: LedgerId
        payload: PgBytea
        issued_on: PgDate
        settled_at: Option[PgTimestampTz]
        grace: PgInterval
        amount: PgNumeric
        status: InvoiceStatus

    let ddl = createTableFrom(InvoiceRow)
    check "\"id\" UUID PRIMARY KEY" in ddl
    check "\"ledger\" BIGINT NOT NULL" in ddl
    check "\"payload\" BYTEA NOT NULL" in ddl
    check "\"issued_on\" DATE NOT NULL" in ddl
    check "\"settled_at\" TIMESTAMPTZ" in ddl
    check "\"settled_at\" TIMESTAMPTZ NOT NULL" notin ddl
    check "\"grace\" INTERVAL NOT NULL" in ddl
    check "\"amount\" NUMERIC NOT NULL" in ddl
    check "\"status\" TEXT NOT NULL" in ddl

    let uid = parsePgUuid("550e8400-e29b-41d4-a716-446655440000")
    let rawBin = toPgBytea(@[0x00'u8, 0xff'u8, 0x10'u8])
    let dt = initPgDate(2024, 2, 29)
    let ts = initPgTimestampTz(2024, 2, 29, 12, 30, 0, 500_000)
    let iv = initPgInterval(months = 1, days = 2, hours = 3)
    let amt = pgNumeric("1234567890123456789012345678.95")

    let inv = table("invoicerow", "i")
    let qSel = Select(inv.id, inv.amount)
      .From(inv)
      .Where(inv.status == InvoiceStatus.isPaid and inv.id == uid)
    check "\"i\".\"status\" = 'paid'" in $qSel
    check "\"i\".\"id\" = '550e8400-e29b-41d4-a716-446655440000'" in $qSel

    let qIns = InsertInto("invoices", "id", "ledger", "payload", "issued_on", "grace", "amount", "status")
      .Values(uid, LedgerId(77'i64), rawBin, dt, iv, amt, InvoiceStatus.isPending)
    check "'550e8400-e29b-41d4-a716-446655440000'" in $qIns
    check "'\\x00ff10'" in $qIns
    check "'1234567890123456789012345678.95'::numeric" in $qIns
    check "'pending'" in $qIns

    let mockDbRow = {
      "id": "550e8400-e29b-41d4-a716-446655440000",
      "ledger": "77",
      "payload": "\\x00ff10",
      "issued_on": "2024-02-29",
      "settled_at": "2024-02-29 12:30:00.5+00",
      "grace": "1 mon 2 days 03:00:00",
      "amount": "1234567890123456789012345678.95",
      "status": "paid"
    }.toTable
    let mapped = mapRowTo[InvoiceRow](mockDbRow)
    check mapped.id == uid
    check int64(mapped.ledger) == 77'i64
    check mapped.payload == rawBin
    check mapped.issued_on == dt
    check mapped.settled_at == some(ts)
    check mapped.grace == iv
    check mapped.amount == amt
    check mapped.status == InvoiceStatus.isPaid

    check parseValue[seq[PgUuid]]("{550e8400-e29b-41d4-a716-446655440000,00000000-0000-0000-0000-000000000000}") ==
      @[uid, nilUuid()]

  test "uint8, byte, and uint16 QueryParam conversions":
    let u8Val: uint8 = 7'u8
    let bVal: byte = 250'u8
    let u16Val: uint16 = 65000'u16

    let pU8: QueryParam = u8Val
    let pByte: QueryParam = bVal
    let pU16: QueryParam = u16Val
    check $toParam(u8Val) == "7"
    check $toParam(bVal) == "250"
    check $toParam(u16Val) == "65000"
    check $pU8 == "7"
    check $pByte == "250"
    check $pU16 == "65000"

    let qWhere = Select(u.id).From(u).Where(u.flags == u8Val and u.mask == bVal and u.port == u16Val)
    check "\"u\".\"flags\" = 7 AND \"u\".\"mask\" = 250 AND \"u\".\"port\" = 65000" in $qWhere

    let qInsert = InsertInto(u, u.flags, u.mask, u.port).Values(u8Val, bVal, u16Val)
    check "(7, 250, 65000)" in $qInsert

    let qVals = Values(Row(u8Val, bVal, u16Val))
    check $qVals == "VALUES\n  (7, 250, 65000)"

    let qUpd = Update(u).Set(u.flags, u8Val).Set(u.port, u16Val).Where(u.id == 1)
    check "SET \"flags\" = 7, \"port\" = 65000" in $qUpd

  test "Special floats NaN, Inf, -Inf formatting across QueryBuilder":
    check formatPgFloat(NaN) == "'NaN'::float8"
    check formatPgFloat(Inf) == "'Infinity'::float8"
    check formatPgFloat(-Inf) == "'-Infinity'::float8"
    check formatPgFloat(1.5) == "1.5"

    check formatSqlValue(NaN) == "'NaN'::float8"
    check formatSqlValue(Inf) == "'Infinity'::float8"
    check formatSqlValue(-Inf) == "'-Infinity'::float8"
    check formatSqlValue(float32(Inf)) == "'Infinity'::float8"

    check $toParam(NaN) == "'NaN'::float8"
    check $toParam(Inf) == "'Infinity'::float8"
    check $toParam(-Inf) == "'-Infinity'::float8"

    let qWhere = Select(u.id).From(u).Where(
      (u.score == NaN) and (u.score != Inf) and (u.score > -Inf) and
      (u.score >= -Inf) and (u.score < Inf) and (u.score <= Inf) and
      u.score.between(-Inf, Inf)
    )
    let wSql = $qWhere
    check "\"u\".\"score\" = 'NaN'::float8" in wSql
    check "\"u\".\"score\" != 'Infinity'::float8" in wSql
    check "\"u\".\"score\" > '-Infinity'::float8" in wSql
    check "\"u\".\"score\" >= '-Infinity'::float8" in wSql
    check "\"u\".\"score\" < 'Infinity'::float8" in wSql
    check "\"u\".\"score\" <= 'Infinity'::float8" in wSql
    check "\"u\".\"score\" BETWEEN '-Infinity'::float8 AND 'Infinity'::float8" in wSql

    let exprScore = u.data["score"]
    check (exprScore == NaN).sql == "\"u\".\"data\" -> 'score' = 'NaN'::float8"
    check (exprScore != Inf).sql == "\"u\".\"data\" -> 'score' != 'Infinity'::float8"
    check (exprScore > -Inf).sql == "\"u\".\"data\" -> 'score' > '-Infinity'::float8"
    check (exprScore >= -Inf).sql == "\"u\".\"data\" -> 'score' >= '-Infinity'::float8"
    check (exprScore < Inf).sql == "\"u\".\"data\" -> 'score' < 'Infinity'::float8"
    check (exprScore <= Inf).sql == "\"u\".\"data\" -> 'score' <= 'Infinity'::float8"
    check exprScore.between(-Inf, Inf).sql == "\"u\".\"data\" -> 'score' BETWEEN '-Infinity'::float8 AND 'Infinity'::float8"

    let qSelFloat = Select(NaN as "nan_col", Inf as "inf_col", (-Inf) as "neginf_col")
    check $qSelFloat == "SELECT 'NaN'::float8 AS \"nan_col\", 'Infinity'::float8 AS \"inf_col\", '-Infinity'::float8 AS \"neginf_col\""

    let floatArr = @[1.5, NaN, Inf, -Inf]
    check formatSqlValue(floatArr) == "ARRAY[1.5, 'NaN'::float8, 'Infinity'::float8, '-Infinity'::float8]"
    let qInsertArr = InsertInto("metrics", "vals").Values(floatArr)
    check "(ARRAY[1.5, 'NaN'::float8, 'Infinity'::float8, '-Infinity'::float8])" in $qInsertArr

  test "SqlIdent blocked from QueryParam/formatSqlValue while Select/GroupBy/OrderBy work":
    check not compiles(toQueryParam(sqlIdent("col")))
    check not compiles(toParam(sqlIdent("col")))
    check not compiles((var p: QueryParam = sqlIdent("col"); p))
    check not compiles(formatSqlValue(sqlIdent("col")))
    check not compiles(formatSqlValue(@[sqlIdent("col")]))
    check not compiles(formatSqlValue(newSeq[SqlIdent]()))
    check not compiles(formatSqlValue(some(sqlIdent("col"))))
    check not compiles(toParam(@[sqlIdent("col")]))

    let qOrder = Select(sqlIdent("col")).From(u).OrderBy(sqlIdent("col"))
    check $qOrder == "SELECT \"col\"\nFROM \"users\" \"u\"\nORDER BY \"col\""

    let qOrderDir = Select(u.id).From(u).OrderBy(sqlIdent("col").desc)
    check "ORDER BY \"col\" DESC" in $qOrderDir

    let t = table("items", "t")
    let qGroup = Select(t.id).From(t).GroupBy(sqlIdent("category"))
    check "GROUP BY \"category\"" in $qGroup

    let qGroupWhere = Select(u.id).From(u).Where(u.active == true).GroupBy(sqlIdent("category"), sqlIdent("subcat")).OrderBy(sqlIdent("category"))
    check "GROUP BY \"category\", \"subcat\"" in $qGroupWhere
    check "ORDER BY \"category\"" in $qGroupWhere

  test "Option none(T) NULL comparison emits IS NULL / IS NOT NULL":
    let qNull = Select(u.id).From(u).Where((u.name == none(string)) and (u.bio != none(string)))
    check "WHERE \"u\".\"name\" IS NULL AND \"u\".\"bio\" IS NOT NULL" in $qNull

    let exprName = u.data["name"]
    check (exprName == none(string)).sql == "\"u\".\"data\" -> 'name' IS NULL"
    check (exprName != none(string)).sql == "\"u\".\"data\" -> 'name' IS NOT NULL"

    let qSome = Select(u.id).From(u).Where((u.name == some("alice")) and (u.bio != some("bot")))
    check "WHERE \"u\".\"name\" = 'alice' AND \"u\".\"bio\" != 'bot'" in $qSome

    let qUpdNull = Update(u).Set(u.name, none(string)).Where(u.id == 1)
    check "SET \"name\" = NULL" in $qUpdNull
    let qInsNull = InsertInto(u, u.name).Values(none(string))
    check "VALUES\n  (NULL)" in $qInsNull

  test "Empty seq[distinct] and seq[enum] emit typed PostgreSQL ARRAY casts":
    type
      DistinctI64 = distinct int64
      DistinctI32 = distinct int32
      DistinctStr = distinct string
      DistinctF64 = distinct float64
      DistinctBool = distinct bool
      NestedI64 = distinct DistinctI64
      DistinctRole = enum
        drAdmin = "admin"
        drGuest = "guest"
      DistinctEntity = object
        id: int64
        ids: seq[DistinctI64]

    check formatSqlValue(newSeq[DistinctI64]()) == "ARRAY[]::bigint[]"
    check formatSqlValue(newSeq[NestedI64]()) == "ARRAY[]::bigint[]"
    check formatSqlValue(newSeq[DistinctI32]()) == "ARRAY[]::integer[]"
    check formatSqlValue(newSeq[DistinctStr]()) == "ARRAY[]::text[]"
    check formatSqlValue(newSeq[DistinctF64]()) == "ARRAY[]::double precision[]"
    check formatSqlValue(newSeq[DistinctBool]()) == "ARRAY[]::boolean[]"
    check formatSqlValue(newSeq[DistinctRole]()) == "ARRAY[]::text[]"

    check $toParam(newSeq[DistinctI64]()) == "ARRAY[]::bigint[]"
    check $toParam(newSeq[DistinctRole]()) == "ARRAY[]::text[]"

    check formatSqlValue(@[DistinctI64(10'i64), DistinctI64(20'i64)]) == "ARRAY[10, 20]"
    check formatSqlValue(@[DistinctRole.drAdmin]) == "ARRAY['admin']"

    let ddlDistinct = createTableFrom(DistinctEntity)
    check "\"ids\" BIGINT[] NOT NULL" in ddlDistinct

    check not compiles((block:
      type BadIdentObj = object
        id: int64
        bad: SqlIdent
      discard createTableFrom(BadIdentObj)
    ))
    check not compiles((block:
      type BadIdentSeqObj = object
        id: int64
        badSeq: seq[SqlIdent]
      discard createTableFrom(BadIdentSeqObj)
    ))

    # RawSql arrays, DistinctUuid casts, and Option downstream toParam resolution via mixin
    check formatSqlValue(@[raw("1 + 1")]) == "ARRAY[1 + 1]"
    check formatSqlValue(newSeq[RawSql]()) == "ARRAY[]::text[]"
    type DistinctUuid = distinct PgUuid
    let sampleUid = parsePgUuid("550e8400-e29b-41d4-a716-446655440000")
    check formatSqlValue(@[DistinctUuid(sampleUid)]) == "ARRAY['550e8400-e29b-41d4-a716-446655440000']::uuid[]"
    check formatSqlValue(newSeq[DistinctUuid]()) == "ARRAY[]::uuid[]"
    check $toParam(some(sampleUid)) == "'550e8400-e29b-41d4-a716-446655440000'"
