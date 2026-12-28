import std/strutils

const pgIncludeDirServer = staticExec("pg_config --includedir-server").strip()
const pgIncludeDir = staticExec("pg_config --includedir").strip()
{.passC: "-I" & (if pgIncludeDirServer.len > 0: pgIncludeDirServer else: "/usr/include/postgresql/14/server") &
  " -I" & (if pgIncludeDir.len > 0: pgIncludeDir else: "/usr/include/postgresql") &
  " -include postgres.h".}

import std/[options, unittest]
import ../src/pgxcrown
from ../src/pgxcrown/runtime/pgfunc import pgxOpenFunc0, pgxOpenFunc1, pgxOpenFunc2, pgxOpenFunc3, pgxOpenFunc

{.emit: """
#include "postgres.h"
#if PG_VERSION_NUM >= 160000
#include "varatt.h"
#endif
#include "catalog/pg_proc.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "utils/acl.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/elog.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/palloc.h"
#include "utils/syscache.h"
#include "pgx_func.h"

#include <setjmp.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#undef sprintf
#undef vsprintf
#undef snprintf
#undef vsnprintf
#undef strerror
#undef fprintf
#undef vfprintf
int pg_fprintf(FILE *stream, const char *fmt, ...) {
  va_list args; va_start(args, fmt);
  int r = vfprintf(stream, fmt, args);
  va_end(args); return r;
}
int pg_sprintf(char *str, const char *fmt, ...) {
  va_list args; va_start(args, fmt);
  int r = vsprintf(str, fmt, args);
  va_end(args); return r;
}
int pg_snprintf(char *str, size_t count, const char *fmt, ...) {
  va_list args; va_start(args, fmt);
  int r = vsnprintf(str, count, fmt, args);
  va_end(args); return r;
}
int pg_vsnprintf(char *str, size_t count, const char *fmt, va_list args) {
  return vsnprintf(str, count, fmt, args);
}
char *pg_strerror(int errnum) { return strerror(errnum); }

/* ---- Mock PostgreSQL globals ---- */
volatile sig_atomic_t InterruptPending = 0;
sigjmp_buf *PG_exception_stack = NULL;
ErrorContextCallback *error_context_stack = NULL;

typedef struct MockMemCtx {
  char name[64];
  struct MockMemCtx *parent;
  struct MockMemCtx *firstchild;
  struct MockMemCtx *nextchild;
  MemoryContextCallback *cbs;
  int reset_count;
  int delete_count;
  bool deleted;
} MockMemCtx;

static MockMemCtx mockRootCtx = { "TopMemoryContext", NULL, NULL, NULL, NULL, 0, 0, false };
MemoryContext CurrentMemoryContext = (MemoryContext)&mockRootCtx;
MemoryContext TopMemoryContext = (MemoryContext)&mockRootCtx;

static int mock_total_ctx_created = 0;
static int mock_total_ctx_deleted = 0;
static int mock_total_ctx_reset = 0;
static int mock_palloc_cnt = 0;
static int mock_pfree_cnt = 0;
static int mock_datum_copy_cnt = 0;
static int mock_err_sqlerrcode = 0;
static char mock_err_msg[512];
static ErrorData mock_edata;
static int mock_err_pending = 0;
static int mock_raise_in_next_call = 0;
static char mock_raise_msg[256];
static MockMemCtx *mock_last_fn_ctx = NULL;
static MockMemCtx *mock_last_call_ctx = NULL;
static int mock_syscache_refcount = 0;
static bool mock_acl_allow = true;

void mock_pgfunc_reset_stats(void) {
  mock_total_ctx_created = 0;
  mock_total_ctx_deleted = 0;
  mock_total_ctx_reset = 0;
  mock_palloc_cnt = 0;
  mock_pfree_cnt = 0;
  mock_datum_copy_cnt = 0;
  mock_syscache_refcount = 0;
  mock_acl_allow = true;
  mock_raise_in_next_call = 0;
  mock_raise_msg[0] = '\0';
  mock_err_pending = 0;
  mock_last_fn_ctx = NULL;
  mock_last_call_ctx = NULL;
  mockRootCtx.firstchild = NULL;
  CurrentMemoryContext = (MemoryContext)&mockRootCtx;
}

int mock_get_ctx_created(void) { return mock_total_ctx_created; }
int mock_get_ctx_deleted(void) { return mock_total_ctx_deleted; }
int mock_get_ctx_reset(void) { return mock_total_ctx_reset; }
int mock_get_palloc_cnt(void) { return mock_palloc_cnt; }
int mock_get_pfree_cnt(void) { return mock_pfree_cnt; }
int mock_get_datum_copy_cnt(void) { return mock_datum_copy_cnt; }
int mock_get_syscache_refcount(void) { return mock_syscache_refcount; }
void mock_set_acl_allow(bool allow) { mock_acl_allow = allow; }
void mock_set_raise_next_call(int code, char *msg) {
  mock_raise_in_next_call = code;
  if (msg != NULL) {
    strncpy(mock_raise_msg, msg, sizeof(mock_raise_msg) - 1);
    mock_raise_msg[sizeof(mock_raise_msg) - 1] = '\0';
  }
}

void mock_simulate_pg_delete_last_fn_ctx(void) {
  if (mock_last_fn_ctx != NULL && !mock_last_fn_ctx->deleted) {
    MemoryContextDelete((MemoryContext)mock_last_fn_ctx);
  }
}

/* ---- Mock MemoryContext & palloc ---- */
void *palloc(Size size) {
  mock_palloc_cnt++;
  return malloc(size ? size : 1);
}
void *palloc0(Size size) {
  mock_palloc_cnt++;
  return calloc(1, size ? size : 1);
}
void pfree(void *ptr) {
  if (ptr != NULL) {
    mock_pfree_cnt++;
    free(ptr);
  }
}

MemoryContext AllocSetContextCreateInternal(MemoryContext parent, const char *name,
                                            Size minContextSize, Size initBlockSize, Size maxBlockSize) {
  (void)minContextSize; (void)initBlockSize; (void)maxBlockSize;
  MockMemCtx *c = (MockMemCtx *)calloc(1, sizeof(MockMemCtx));
  MockMemCtx *p = (MockMemCtx *)parent;
  strncpy(c->name, name ? name : "ctx", sizeof(c->name) - 1);
  c->parent = p;
  if (p != NULL) {
    c->nextchild = p->firstchild;
    p->firstchild = c;
  }
  mock_total_ctx_created++;
  if (name != NULL && strcmp(name, "pgxcrown PgFunc") == 0) {
    mock_last_fn_ctx = c;
  } else if (name != NULL && strcmp(name, "pgxcrown PgFunc call") == 0) {
    mock_last_call_ctx = c;
  }
  return (MemoryContext)c;
}

void MemoryContextRegisterResetCallback(MemoryContext context, MemoryContextCallback *cb) {
  MockMemCtx *c = (MockMemCtx *)context;
  if (c == NULL || cb == NULL) return;
  cb->next = c->cbs;
  c->cbs = cb;
}

void MemoryContextReset(MemoryContext context) {
  MockMemCtx *c = (MockMemCtx *)context;
  if (c == NULL) return;
  c->reset_count++;
  mock_total_ctx_reset++;
}

void MemoryContextDelete(MemoryContext context) {
  MockMemCtx *c = (MockMemCtx *)context;
  if (c == NULL || c->deleted) return;
  if (c->parent != NULL) {
    MockMemCtx **pp = &c->parent->firstchild;
    while (*pp != NULL) {
      if (*pp == c) {
        *pp = c->nextchild;
        c->nextchild = NULL;
        break;
      }
      pp = &(*pp)->nextchild;
    }
  }
  c->deleted = true;
  c->delete_count++;
  mock_total_ctx_deleted++;
  while (c->firstchild != NULL) {
    MockMemCtx *child = c->firstchild;
    c->firstchild = child->nextchild;
    MemoryContextDelete((MemoryContext)child);
  }
  while (c->cbs != NULL) {
    MemoryContextCallback *cb = c->cbs;
    c->cbs = cb->next;
    if (cb->func != NULL) {
      cb->func(cb->arg);
    }
  }
  free(c);
}

/* ---- Mock ereport / ErrorData ---- */
bool errstart(int elevel, const char *domain) {
  (void)domain;
  mock_err_sqlerrcode = 0;
  mock_err_msg[0] = '\0';
  return elevel >= ERROR;
}
bool errstart_cold(int elevel, const char *domain) {
  return errstart(elevel, domain);
}
int errcode(int sqlerrcode) {
  mock_err_sqlerrcode = sqlerrcode;
  return 0;
}
int errmsg(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(mock_err_msg, sizeof(mock_err_msg), fmt, ap);
  va_end(ap);
  return 0;
}
void errfinish(const char *filename, int lineno, const char *funcname) {
  (void)filename; (void)lineno; (void)funcname;
  mock_err_pending = 1;
  if (PG_exception_stack != NULL) {
    siglongjmp(*PG_exception_stack, 1);
  }
  fprintf(stderr, "Unhandled mock PostgreSQL error (%d): %s\n", mock_err_sqlerrcode, mock_err_msg);
  abort();
}
ErrorData *CopyErrorData(void) {
  memset(&mock_edata, 0, sizeof(mock_edata));
  mock_edata.sqlerrcode = mock_err_sqlerrcode ? mock_err_sqlerrcode : ERRCODE_INTERNAL_ERROR;
  mock_edata.message = strdup(mock_err_msg);
  return &mock_edata;
}
void FlushErrorState(void) {
  mock_err_pending = 0;
}
void FreeErrorData(ErrorData *edata) {
  if (edata != NULL && edata->message != NULL) {
    free(edata->message);
    edata->message = NULL;
  }
}
void ReThrowError(ErrorData *edata) { (void)edata; abort(); }
void pg_re_throw(void) { abort(); }
void ProcessInterrupts(void) {}
void check_stack_depth(void) {}

ResourceOwner CurrentResourceOwner = NULL;
bool IsTransactionState(void) { return true; }
bool IsInParallelMode(void) { return false; }
void BeginInternalSubTransaction(const char *name) { (void)name; }
void ReleaseCurrentSubTransaction(void) {}
void RollbackAndReleaseCurrentSubTransaction(void) {}

/* ---- Mock text / varlena / datumCopy ---- */
text *cstring_to_text(const char *s) {
  size_t len = s ? strlen(s) : 0;
  text *t = (text *)palloc(VARHDRSZ + len);
  SET_VARSIZE(t, VARHDRSZ + len);
  if (len > 0) memcpy(VARDATA(t), s, len);
  return t;
}
text *cstring_to_text_with_len(const char *s, int len) {
  size_t n = len > 0 ? (size_t)len : 0;
  text *t = (text *)palloc(VARHDRSZ + n);
  SET_VARSIZE(t, VARHDRSZ + n);
  if (n > 0 && s != NULL) memcpy(VARDATA(t), s, n);
  return t;
}
char *text_to_cstring(const text *t) {
  if (t == NULL) abort();
  int len = VARSIZE_ANY_EXHDR(t);
  char *res = (char *)palloc((Size)len + 1);
  if (len > 0) memcpy(res, VARDATA_ANY(t), (size_t)len);
  res[len] = '\0';
  return res;
}
struct varlena *pg_detoast_datum_packed(struct varlena *datum) { return datum; }
struct varlena *pg_detoast_datum(struct varlena *datum) { return datum; }

Datum datumCopy(Datum value, bool typByVal, int typLen) {
  mock_datum_copy_cnt++;
  if (typByVal || value == (Datum)0) return value;
  if (typLen == -1) {
    struct varlena *v = (struct varlena *)DatumGetPointer(value);
    size_t sz = (size_t)VARSIZE_ANY(v);
    void *copy = palloc(sz);
    memcpy(copy, v, sz);
    return PointerGetDatum(copy);
  }
  void *copy = palloc((Size)typLen);
  memcpy(copy, DatumGetPointer(value), (size_t)typLen);
  return PointerGetDatum(copy);
}

/* ---- Mock arrays (for seq[int32] / PgVector[int32]) ---- */
ArrayType *construct_array(Datum *elems, int nelems, Oid elmtype, int elmlen, bool elmbyval, char elmalign) {
  (void)elmlen; (void)elmbyval; (void)elmalign;
  size_t sz = sizeof(ArrayType) + (size_t)(nelems > 0 ? nelems : 0) * sizeof(Datum);
  ArrayType *arr = (ArrayType *)palloc0(sz);
  arr->ndim = (nelems > 0) ? 1 : 0;
  arr->dataoffset = (int32)sizeof(ArrayType);
  arr->elemtype = elmtype;
  /* store nelems in vl_len_? No, keep a simple sidecar via malloc'd payload in ARR_DATA_PTR offset */
  if (nelems > 0 && elems != NULL) {
    Datum *dst = (Datum *)((char *)arr + sizeof(ArrayType));
    memcpy(dst, elems, (size_t)nelems * sizeof(Datum));
  }
  SET_VARSIZE(arr, sz);
  return arr;
}
void deconstruct_array(ArrayType *array, Oid elmtype, int elmlen, bool elmbyval, char elmalign,
                       Datum **elemsp, bool **nullsp, int *nelemsp) {
  (void)elmtype; (void)elmlen; (void)elmbyval; (void)elmalign;
  size_t total = (size_t)VARSIZE(array);
  int n = (total > sizeof(ArrayType)) ? (int)((total - sizeof(ArrayType)) / sizeof(Datum)) : 0;
  *nelemsp = n;
  *elemsp = (Datum *)palloc((size_t)(n > 0 ? n : 1) * sizeof(Datum));
  *nullsp = (bool *)palloc0((size_t)(n > 0 ? n : 1) * sizeof(bool));
  if (n > 0) {
    memcpy(*elemsp, (char *)array + sizeof(ArrayType), (size_t)n * sizeof(Datum));
  }
}

/* ---- Mock Catalog of Functions ---- */
typedef struct MockProcEntry {
  Oid oid;
  const char *nsp;
  const char *name;
  char prokind;
  bool proretset;
  char provolatile;
  bool proisstrict;
  int nargs;
  Oid argtypes[3];
  Oid rettype;
  PGFunction fn;
} MockProcEntry;

static Datum mock_fn0_answer(PG_FUNCTION_ARGS) {
  (void)fcinfo;
  if (mock_raise_in_next_call != 0) {
    int c = mock_raise_in_next_call;
    mock_raise_in_next_call = 0;
    ereport(ERROR, (errcode(c), errmsg("%s", mock_raise_msg)));
  }
  return Int64GetDatum(42);
}

static Datum mock_fn0_null(PG_FUNCTION_ARGS) {
  fcinfo->isnull = true;
  return (Datum)0;
}

static Datum mock_fn1_double(PG_FUNCTION_ARGS) {
  if (mock_raise_in_next_call != 0) {
    int c = mock_raise_in_next_call;
    mock_raise_in_next_call = 0;
    ereport(ERROR, (errcode(c), errmsg("%s", mock_raise_msg)));
  }
  int64 x = DatumGetInt64(fcinfo->args[0].value);
  return Int64GetDatum(x * 2);
}

static Datum mock_fn1_maybe_null(PG_FUNCTION_ARGS) {
  int64 x = DatumGetInt64(fcinfo->args[0].value);
  if (x < 0) {
    fcinfo->isnull = true;
    return (Datum)0;
  }
  return Int64GetDatum(x + 10);
}

static Datum mock_fn1_echo_text(PG_FUNCTION_ARGS) {
  text *in = DatumGetTextPP(fcinfo->args[0].value);
  char *s = text_to_cstring(in);
  char buf[256];
  snprintf(buf, sizeof(buf), "hi:%s", s);
  pfree(s);
  return PointerGetDatum(cstring_to_text(buf));
}

static Datum mock_fn1_regclass(PG_FUNCTION_ARGS) {
  Oid r = DatumGetObjectId(fcinfo->args[0].value);
  return ObjectIdGetDatum(r + 100);
}

static Datum mock_fn1_factory(PG_FUNCTION_ARGS) {
  int64 sel = DatumGetInt64(fcinfo->args[0].value);
  /* returns OID 1002 (double) if sel == 1 else 1003 (maybe_null) */
  return ObjectIdGetDatum(sel == 1 ? 1002 : 1003);
}

static Datum mock_fn2_add(PG_FUNCTION_ARGS) {
  int64 a = DatumGetInt64(fcinfo->args[0].value);
  int64 b = DatumGetInt64(fcinfo->args[1].value);
  return Int64GetDatum(a + b);
}

static Datum mock_fn3_sum3(PG_FUNCTION_ARGS) {
  int64 a = DatumGetInt64(fcinfo->args[0].value);
  int64 b = DatumGetInt64(fcinfo->args[1].value);
  int64 c = DatumGetInt64(fcinfo->args[2].value);
  return Int64GetDatum(a + b + c);
}

static Datum mock_fn1_seq_sum(PG_FUNCTION_ARGS) {
  ArrayType *arr = DatumGetArrayTypeP(fcinfo->args[0].value);
  Datum *elems = NULL;
  bool *nulls = NULL;
  int n = 0;
  deconstruct_array(arr, INT4OID, 4, true, 'i', &elems, &nulls, &n);
  int64 sum = 0;
  for (int i = 0; i < n; i++) {
    if (!nulls[i]) sum += DatumGetInt32(elems[i]);
  }
  pfree(elems);
  pfree(nulls);
  return Int64GetDatum(sum);
}

static Datum mock_fn1_seq_echo(PG_FUNCTION_ARGS) {
  ArrayType *arr = DatumGetArrayTypeP(fcinfo->args[0].value);
  Datum *elems = NULL;
  bool *nulls = NULL;
  int n = 0;
  deconstruct_array(arr, INT4OID, 4, true, 'i', &elems, &nulls, &n);
  ArrayType *out = construct_array(elems, n, INT4OID, 4, true, 'i');
  pfree(elems);
  pfree(nulls);
  return PointerGetDatum(out);
}

static const MockProcEntry mock_procs[] = {
  { 1001, "public", "answer",     'f', false, 'i', true,  0, {0,0,0},           INT8OID, mock_fn0_answer },
  { 1002, "public", "dbl",        'f', false, 'i', true,  1, {INT8OID,0,0},     INT8OID, mock_fn1_double },
  { 1003, "public", "maybe_ten",  'f', false, 's', false, 1, {INT8OID,0,0},     INT8OID, mock_fn1_maybe_null },
  { 1004, "public", "vol_dbl",    'f', false, 'v', true,  1, {INT8OID,0,0},     INT8OID, mock_fn1_double },
  { 1005, "public", "add2",       'f', false, 'i', true,  2, {INT8OID,INT8OID,0}, INT8OID, mock_fn2_add },
  { 1006, "public", "sum3",       'f', false, 's', true,  3, {INT8OID,INT8OID,INT8OID}, INT8OID, mock_fn3_sum3 },
  { 1007, "public", "echo_txt",   'f', false, 'i', true,  1, {TEXTOID,0,0},     TEXTOID, mock_fn1_echo_text },
  { 1008, "public", "rc_shift",   'f', false, 's', true,  1, {REGCLASSOID,0,0}, REGCLASSOID, mock_fn1_regclass },
  { 1009, "public", "pick_fn",    'f', false, 's', true,  1, {INT8OID,0,0},     REGPROCEDUREOID, mock_fn1_factory },
  { 1010, "public", "ret_null",   'f', false, 'i', false, 0, {0,0,0},           INT8OID, mock_fn0_null },
  { 1011, "public", "some_proc",  'p', false, 'v', false, 0, {0,0,0},           VOIDOID, mock_fn0_null },
  { 1012, "public", "some_srf",   'f', true,  's', false, 0, {0,0,0},           INT8OID, mock_fn0_answer },
  { 1013, "public", "wrong_ret",  'f', false, 'i', true,  1, {INT8OID,0,0},     TEXTOID, mock_fn1_echo_text },
  { 1014, "public", "seq_sum",    'f', false, 'i', true,  1, {INT4ARRAYOID,0,0}, INT8OID, mock_fn1_seq_sum },
  { 1015, "public", "seq_echo",   'f', false, 'i', true,  1, {INT4ARRAYOID,0,0}, INT4ARRAYOID, mock_fn1_seq_echo },
  { 1016, "public", "oid_id",     'f', false, 'i', true,  1, {OIDOID,0,0},      OIDOID, mock_fn1_regclass },
};

static const MockProcEntry *find_mock_proc(Oid oid) {
  size_t n = sizeof(mock_procs) / sizeof(mock_procs[0]);
  for (size_t i = 0; i < n; i++) {
    if (mock_procs[i].oid == oid) return &mock_procs[i];
  }
  return NULL;
}

typedef struct MockHeapTuple {
  HeapTupleData tup;
  unsigned char form_buf[sizeof(FormData_pg_proc) + 4 * sizeof(Oid)];
} MockHeapTuple;

HeapTuple SearchSysCache1(int cacheId, Datum key1) {
  (void)cacheId;
  Oid oid = DatumGetObjectId(key1);
  const MockProcEntry *e = find_mock_proc(oid);
  if (e == NULL) return NULL;
  MockHeapTuple *mt = (MockHeapTuple *)calloc(1, sizeof(MockHeapTuple));
  mt->tup.t_data = (HeapTupleHeader)mt->form_buf;
  mt->tup.t_data->t_hoff = 0;
  Form_pg_proc pf = (Form_pg_proc)GETSTRUCT(&mt->tup);
  pf->oid = e->oid;
  strncpy(NameStr(pf->proname), e->name, NAMEDATALEN - 1);
  pf->pronamespace = 2200;
  pf->prokind = e->prokind;
  pf->proretset = e->proretset;
  pf->provolatile = e->provolatile;
  pf->proisstrict = e->proisstrict;
  pf->pronargs = (int16)e->nargs;
  pf->prorettype = e->rettype;
  for (int i = 0; i < e->nargs; i++) {
    pf->proargtypes.values[i] = e->argtypes[i];
  }
  mock_syscache_refcount++;
  return &mt->tup;
}

void ReleaseSysCache(HeapTuple tuple) {
  if (tuple != NULL) {
    mock_syscache_refcount--;
    free(tuple);
  }
}

char *get_namespace_name(Oid nspid) {
  (void)nspid;
  char *s = (char *)palloc(7);
  strcpy(s, "public");
  return s;
}

char *quote_qualified_identifier(const char *qualifier, const char *ident) {
  size_t len = (qualifier ? strlen(qualifier) + 1 : 0) + strlen(ident) + 1;
  char *s = (char *)palloc(len);
  if (qualifier) snprintf(s, len, "%s.%s", qualifier, ident);
  else strcpy(s, ident);
  return s;
}

char *format_type_be(Oid type_oid) {
  const char *name = "unknown";
  if (type_oid == INT8OID) name = "bigint";
  else if (type_oid == INT4OID) name = "integer";
  else if (type_oid == TEXTOID) name = "text";
  else if (type_oid == REGCLASSOID) name = "regclass";
  else if (type_oid == REGPROCEDUREOID) name = "regprocedure";
  else if (type_oid == INT4ARRAYOID) name = "integer[]";
  else if (type_oid == OIDOID) name = "oid";
  char *s = (char *)palloc(strlen(name) + 1);
  strcpy(s, name);
  return s;
}

Oid GetUserId(void) { return (Oid)10; }

#if PG_VERSION_NUM >= 160000
AclResult object_aclcheck(Oid classid, Oid objectid, Oid roleid, AclMode mode) {
  (void)classid; (void)objectid; (void)roleid; (void)mode;
  return mock_acl_allow ? ACLCHECK_OK : ACLCHECK_NO_PRIV;
}
#else
AclResult pg_proc_aclcheck(Oid proc_oid, Oid roleid, AclMode mode) {
  (void)proc_oid; (void)roleid; (void)mode;
  return mock_acl_allow ? ACLCHECK_OK : ACLCHECK_NO_PRIV;
}
#endif

void get_typlenbyvalalign(Oid typid, int16 *typlen, bool *typbyval, char *typalign) {
  if (typid == TEXTOID || typid == INT4ARRAYOID) {
    *typlen = -1; *typbyval = false; *typalign = 'i';
  } else if (typid == INT8OID) {
    *typlen = 8; *typbyval = true; *typalign = 'd';
  } else {
    *typlen = 4; *typbyval = true; *typalign = 'i';
  }
}

void heap_freetuple(HeapTuple htup) {
  if (htup != NULL) pfree(htup);
}

void fmgr_info_cxt(Oid functionId, FmgrInfo *finfo, MemoryContext mcxt) {
  (void)mcxt;
  const MockProcEntry *e = find_mock_proc(functionId);
  memset(finfo, 0, sizeof(FmgrInfo));
  finfo->fn_oid = functionId;
  if (e != NULL) {
    finfo->fn_addr = e->fn;
    finfo->fn_nargs = (short)e->nargs;
    finfo->fn_strict = e->proisstrict;
  }
}
""" .}

proc mock_pgfunc_reset_stats() {.importc.}
proc mock_get_ctx_created(): cint {.importc.}
proc mock_get_ctx_deleted(): cint {.importc.}
proc mock_get_ctx_reset(): cint {.importc.}
proc mock_get_palloc_cnt(): cint {.importc.}
proc mock_get_pfree_cnt(): cint {.importc.}
proc mock_get_datum_copy_cnt(): cint {.importc.}
proc mock_get_syscache_refcount(): cint {.importc.}
proc mock_set_acl_allow(allow: bool) {.importc.}
proc mock_set_raise_next_call(code: cint, msg: cstring) {.importc.}
proc mock_simulate_pg_delete_last_fn_ctx() {.importc.}

type
  DistinctOid = distinct uint32

suite "PgFunc & PgRegClass runtime":
  setup:
    mock_pgfunc_reset_stats()

  test "OID constants and public PgCodec contracts":
    check REGPROCOID == 24.Oid
    check REGPROCEDUREOID == 2202.Oid
    check REGCLASSOID == 2205.Oid
    check REGPROCEDUREARRAYOID == 2208.Oid
    check REGCLASSARRAYOID == 2210.Oid

    static:
      doAssert PgRegClass is PgCodec
      doAssert PgRegClass is PgArrayElem
      doAssert PgFunc0[int64] is PgCodec
      doAssert PgFunc1[int64, int64] is PgCodec
      doAssert PgFunc1[int64, int64] is PgArrayElem
      doAssert PgFunc2[int64, int64, int64] is PgCodec
      doAssert PgFunc3[int64, int64, int64, int64] is PgCodec

    check pgSqlType[PgRegClass]() == "regclass"
    check pgOid[PgRegClass]() == REGCLASSOID
    check pgArrayOid[PgRegClass]() == REGCLASSARRAYOID
    check pgElemMeta[PgRegClass]() == initPgElemMeta(REGCLASSOID, 4'i32, true, 'i'.cchar)

    check pgSqlType[PgFunc1[int64, int64]]() == "regprocedure"
    check pgOid[PgFunc1[int64, int64]]() == REGPROCEDUREOID
    check pgArrayOid[PgFunc1[int64, int64]]() == REGPROCEDUREARRAYOID
    check pgOid[seq[PgFunc1[int64, int64]]]() == REGPROCEDUREARRAYOID
    check pgElemMeta[PgFunc1[int64, int64]]() == initPgElemMeta(REGPROCEDUREOID, 4'i32, true, 'i'.cchar)

    let rc = PgRegClass(16384.Oid)
    check rc.isValid
    check rc.oid == 16384.Oid
    check $rc == "16384"
    check rc == PgRegClass(16384.Oid)
    check not PgRegClass(0.Oid).isValid
    check fromDatum[PgRegClass](toDatum(rc)) == rc

  test "compile-time rejections: Option input args, () operator, double-Option callOpt":
    let f1 = pgxOpenFunc1[int64, int64](1002.Oid)
    check not compiles(f1(5'i64))
    check not compiles(f1.call(some(5'i64)))
    check not compiles(f1.callOpt(some(5'i64)))
    check not compiles(pgxOpenFunc1[Option[int64], int64](1002.Oid))
    check not compiles(pgxOpenFunc2[int64, Option[int64], int64](1005.Oid))
    check not compiles(pgxOpenFunc3[int64, int64, Option[int64], int64](1006.Oid))

    let fOpt = pgxOpenFunc1[int64, Option[int64]](1003.Oid)
    check not compiles(fOpt.callOpt(1'i64))

    let f0 = pgxOpenFunc0[int64](1001.Oid)
    check not compiles(f0())

  test "PgFunc0..3 call, callOpt, introspection, Option return, NULL handling":
    block:
      let f0 = pgxOpenFunc0[int64](1001.Oid, pvImmutable)
      check f0.isValid
      check f0.oid == 1001.Oid
      check f0.name == "public.answer"
      check f0.volatility == pvImmutable
      check f0.isStrict
      check ($f0) == "public.answer(1001)"
      check f0.call() == 42'i64
      check f0.callOpt() == some(42'i64)
      check mock_get_ctx_reset() == 2

      let f1 = pgxOpenFunc1[int64, int64](1002.Oid, pvStable)
      check f1.volatility == pvImmutable
      check f1.call(21'i64) == 42'i64
      check f1.callOpt(7'i64) == some(14'i64)
      check f1 == pgxOpenFunc(PgFunc1[int64, int64], 1002.Oid)

      let f2 = pgxOpenFunc2[int64, int64, int64](1005.Oid)
      check f2.call(19'i64, 23'i64) == 42'i64
      check f2.callOpt(1'i64, 2'i64) == some(3'i64)

      let f3 = pgxOpenFunc3[int64, int64, int64, int64](1006.Oid, pvStable)
      check f3.volatility == pvStable
      check f3.call(10'i64, 15'i64, 17'i64) == 42'i64

      let fNull = pgxOpenFunc0[int64](1010.Oid)
      check fNull.callOpt().isNone
      expect(ValueError):
        discard fNull.call()

      let fMaybe = pgxOpenFunc1[int64, Option[int64]](1003.Oid)
      check fMaybe.call(5'i64) == some(15'i64)
      check fMaybe.call(-1'i64).isNone

    check mock_get_syscache_refcount() == 0
    check mock_get_ctx_created() == mock_get_ctx_deleted()

  test "string arg freeing and datumCopy return across call_cxt reset":
    block:
      let f = pgxOpenFunc1[string, string](1007.Oid)
      let pallocBefore = mock_get_palloc_cnt()
      let pfreeBefore = mock_get_pfree_cnt()
      let res = f.call("pg")
      check res == "hi:pg"
      check mock_get_datum_copy_cnt() >= 1
      check mock_get_ctx_reset() == 1
      # Arg text + datumCopy return + text_to_cstring temp: all freed (except mock's internal copy)
      check mock_get_pfree_cnt() - pfreeBefore >= 2
      check mock_get_palloc_cnt() - pallocBefore >= 2
    check mock_get_ctx_created() == mock_get_ctx_deleted()

  test "PgRegClass, distinct, seq[int32], nested PgFunc returning PgFunc":
    let fRc = pgxOpenFunc1[PgRegClass, PgRegClass](1008.Oid)
    check fRc.call(PgRegClass(50.Oid)) == PgRegClass(150.Oid)

    let fDist = pgxOpenFunc1[DistinctOid, DistinctOid](1016.Oid)
    check uint32(fDist.call(DistinctOid(7'u32))) == 107'u32

    let fSeqSum = pgxOpenFunc1[seq[int32], int64](1014.Oid)
    check fSeqSum.call(@[10'i32, 20'i32, 12'i32]) == 42'i64

    let fSeqEcho = pgxOpenFunc1[seq[int32], seq[int32]](1015.Oid)
    check fSeqEcho.call(@[3'i32, 4'i32, 5'i32]) == @[3'i32, 4'i32, 5'i32]

    let factory = pgxOpenFunc1[int64, PgFunc1[int64, int64]](1009.Oid)
    let picked = factory.call(1'i64)
    check picked.isValid
    check picked.oid == 1002.Oid
    check picked.call(11'i64) == 22'i64

    # PgCodec roundtrip on PgFunc
    let d = toDatum(picked)
    let reopened = fromDatum[PgFunc1[int64, int64]](d)
    check reopened.isValid
    check reopened.oid == 1002.Oid
    check reopened.call(8'i64) == 16'i64

  test "catalog validation SQLSTATE errors":
    template expectSqlState(code: string, body: untyped) =
      var caught = false
      try:
        body
      except PgError as e:
        caught = true
        check unpackSqlState(e.sqlerrcode) == code
      check caught

    expectSqlState("42883"):
      discard pgxOpenFunc0[int64](0.Oid)
    expectSqlState("42883"):
      discard pgxOpenFunc0[int64](9999.Oid)
    expectSqlState("42809"):
      discard pgxOpenFunc0[int64](1011.Oid)
    expectSqlState("0A000"):
      discard pgxOpenFunc0[int64](1012.Oid)
    expectSqlState("42804"):
      discard pgxOpenFunc1[int64, int64](1001.Oid) # nargs mismatch
    expectSqlState("42804"):
      discard pgxOpenFunc1[int32, int64](1002.Oid) # arg type mismatch
    expectSqlState("42804"):
      discard pgxOpenFunc1[int64, int64](1013.Oid) # return type mismatch

    mock_set_acl_allow(false)
    expectSqlState("42501"):
      discard pgxOpenFunc0[int64](1001.Oid)
    mock_set_acl_allow(true)

    expectSqlState("0A000"):
      discard pgxOpenFunc1[int64, int64](1003.Oid, pvImmutable) # stable > immutable
    expectSqlState("0A000"):
      discard pgxOpenFunc1[int64, int64](1004.Oid, pvStable)    # volatile > stable

    check mock_get_syscache_refcount() == 0
    check mock_get_ctx_created() == mock_get_ctx_deleted()

  test "runtime SQLSTATE error propagation and call_cxt reset":
    let f = pgxOpenFunc1[int64, int64](1002.Oid)
    mock_set_raise_next_call(ERRCODE_DIVISION_BY_ZERO, "boom div zero")
    var caught = false
    try:
      discard f.call(5'i64)
    except PgError as e:
      caught = true
      check unpackSqlState(e.sqlerrcode) == "22012"
      check e.msg.contains("boom div zero")
    check caught
    check mock_get_ctx_reset() == 1
    check f.call(6'i64) == 12'i64

  test "ARC =destroy ref-counting and PG MemoryContextCallback safety":
    block:
      let a = pgxOpenFunc1[int64, int64](1002.Oid)
      block:
        let b = a
        check b.isValid
        check mock_get_ctx_deleted() == 0
      # `b` dropped, `a` still alive
      check a.isValid
      check mock_get_ctx_deleted() == 0
      check a.call(9'i64) == 18'i64
    # `a` dropped -> fn_cxt and child call_cxt deleted once (2 total)
    check mock_get_ctx_deleted() == 2

    # Simulate PG deleting fn_cxt out from under an active handle
    block:
      let c = pgxOpenFunc1[int64, int64](1002.Oid)
      check c.isValid
      mock_simulate_pg_delete_last_fn_ctx()
      check not c.isValid
      var caughtCall = false
      try:
        discard c.call(1'i64)
      except PgError as e:
        caughtCall = true
        check unpackSqlState(e.sqlerrcode) == "55000"
      check caughtCall

      var caughtEnc = false
      try:
        discard toDatum(c)
      except PgError as e:
        caughtEnc = true
        check unpackSqlState(e.sqlerrcode) == "55000"
      check caughtEnc
    # No double-delete on =destroy after PG context deletion
    check mock_get_ctx_deleted() == 4

  test "default-initialized invalid handle guards":
    var invalid: PgFunc1[int64, int64]
    check not invalid.isValid
    check invalid.oid == 0.Oid
    check invalid.name == ""
    check invalid.volatility == pvVolatile
    check not invalid.isStrict
    check ($invalid) == "<invalid PgFunc>"
    for mode in [0, 1, 2]:
      var caught = false
      try:
        if mode == 0: discard invalid.call(1'i64)
        elif mode == 1: discard invalid.callOpt(1'i64)
        else: discard toDatum(invalid)
      except PgError as e:
        caught = true
        check unpackSqlState(e.sqlerrcode) == "55000"
      check caught

  test "SPI datumToNim decodes PgRegClass and PgFunc1":
    let rc = datumToNim[PgRegClass](toDatum(4321.Oid), REGCLASSOID, false)
    check rc == PgRegClass(4321.Oid)
    let fn = datumToNim[PgFunc1[int64, int64]](toDatum(1002.Oid), REGPROCEDUREOID, false)
    check fn.isValid
    check fn.call(13'i64) == 26'i64
    let optNone = datumToNim[Option[PgFunc1[int64, int64]]](NullDatum, REGPROCEDUREOID, true)
    check optNone.isNone
