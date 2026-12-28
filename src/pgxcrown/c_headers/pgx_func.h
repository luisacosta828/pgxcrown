#ifndef PGXCROWN_PGX_FUNC_H
#define PGXCROWN_PGX_FUNC_H

#include "postgres.h"
#if PG_VERSION_NUM >= 160000
#include "varatt.h"
#endif
#include "access/xact.h"
#include "catalog/pg_collation_d.h"
#include "catalog/pg_proc.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/elog.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/palloc.h"
#include "utils/resowner.h"
#include "utils/syscache.h"

#include <stdlib.h>
#include <string.h>

#define PGX_FUNC_MAX_ARGS 3

typedef struct PgxFuncHandle {
    Oid fn_oid;
    char *qualified_name; /* allocated on libc heap via malloc/free */
    char volatility;      /* 'i', 's', or 'v' */
    bool is_strict;
    int nargs;
    int16 ret_len;
    bool ret_byval;
    FmgrInfo flinfo;
    MemoryContext fn_cxt;
    MemoryContext call_cxt;
    MemoryContextCallback reset_cb;
} PgxFuncHandle;

static inline int pgx_func_vol_rank(char v) {
    switch (v) {
        case 'i': return 0;
        case 's': return 1;
        case 'v': return 2;
        default:  return -1;
    }
}

static inline void pgx_func_write_err(int *out_errcode, char *errbuf, size_t errbuf_len,
                                      int code, const char *msg) {
    if (out_errcode != NULL) {
        *out_errcode = code;
    }
    if (errbuf != NULL && errbuf_len > 0) {
        const char *text = (msg != NULL) ? msg : "PgFunc execution error";
        size_t n = strlen(text);
        if (n >= errbuf_len) {
            n = errbuf_len - 1;
        }
        memcpy(errbuf, text, n);
        errbuf[n] = '\0';
    }
}

static inline void pgx_func_capture_err_and_flush(MemoryContext restore_cxt,
                                                  int *out_errcode,
                                                  char *errbuf,
                                                  size_t errbuf_len) {
    ErrorData *edata;
    if (restore_cxt != (MemoryContext)0) {
        MemoryContextSwitchTo(restore_cxt);
    }
    edata = CopyErrorData();
    FlushErrorState();
    if (edata != NULL) {
        pgx_func_write_err(out_errcode, errbuf, errbuf_len,
                           edata->sqlerrcode,
                           edata->message != NULL ? edata->message : "PostgreSQL function error");
        FreeErrorData(edata);
    } else {
        pgx_func_write_err(out_errcode, errbuf, errbuf_len,
                           ERRCODE_INTERNAL_ERROR, "PostgreSQL function error");
    }
}

static inline char *pgx_func_libc_strdup(const char *s) {
    size_t n;
    char *copy;
    if (s == NULL) {
        return NULL;
    }
    n = strlen(s);
    copy = (char *)malloc(n + 1);
    if (copy == NULL) {
        return NULL;
    }
    memcpy(copy, s, n + 1);
    return copy;
}

static inline void pgx_func_context_reset_cb(void *arg) {
    PgxFuncHandle *h = (PgxFuncHandle *)arg;
    if (h != NULL) {
        h->fn_cxt = (MemoryContext)0;
        h->call_cxt = (MemoryContext)0;
    }
}

static inline void pgx_func_close(PgxFuncHandle *h) {
    MemoryContext ctx;
    if (h == NULL) {
        return;
    }
    ctx = h->fn_cxt;
    h->fn_cxt = (MemoryContext)0;
    h->call_cxt = (MemoryContext)0;
    if (ctx != (MemoryContext)0) {
        MemoryContextDelete(ctx);
    }
    if (h->qualified_name != NULL) {
        free(h->qualified_name);
        h->qualified_name = NULL;
    }
    free(h);
}

static inline Oid pgx_func_oid(const PgxFuncHandle *h) {
    if (h == NULL) {
        return InvalidOid;
    }
    return h->fn_oid;
}

static inline const char *pgx_func_name(const PgxFuncHandle *h) {
    if (h == NULL || h->qualified_name == NULL) {
        return "";
    }
    return h->qualified_name;
}

static inline char pgx_func_volatility(const PgxFuncHandle *h) {
    if (h == NULL) {
        return 'v';
    }
    return h->volatility;
}

static inline bool pgx_func_is_strict(const PgxFuncHandle *h) {
    if (h == NULL) {
        return false;
    }
    return h->is_strict;
}

static inline bool pgx_func_is_valid(const PgxFuncHandle *h) {
    return h != NULL &&
           h->fn_cxt != (MemoryContext)0 &&
           h->call_cxt != (MemoryContext)0;
}

static inline PgxFuncHandle *pgx_func_open_safe(Oid fn_oid,
                                                int expected_nargs,
                                                const Oid *expected_arg_types,
                                                Oid expected_ret_type,
                                                char max_volatility,
                                                int *out_errcode,
                                                char *errbuf,
                                                size_t errbuf_len) {
    MemoryContext caller_cxt = CurrentMemoryContext;
    PgxFuncHandle *volatile h = NULL;
    HeapTuple volatile tup = NULL;
    volatile bool failed = false;

    pgx_func_write_err(out_errcode, errbuf, errbuf_len, 0, "");

    if (expected_nargs < 0 || expected_nargs > PGX_FUNC_MAX_ARGS ||
        (expected_nargs > 0 && expected_arg_types == NULL)) {
        pgx_func_write_err(out_errcode, errbuf, errbuf_len,
                           ERRCODE_INVALID_PARAMETER_VALUE,
                           "PgFunc expected argument metadata is invalid");
        return NULL;
    }

    if (pgx_func_vol_rank(max_volatility) < 0) {
        pgx_func_write_err(out_errcode, errbuf, errbuf_len,
                           ERRCODE_FEATURE_NOT_SUPPORTED,
                           "PgFunc max volatility constraint is invalid");
        return NULL;
    }

    if (!OidIsValid(fn_oid)) {
        pgx_func_write_err(out_errcode, errbuf, errbuf_len,
                           ERRCODE_UNDEFINED_FUNCTION,
                           "function with OID 0 does not exist");
        return NULL;
    }

    h = (PgxFuncHandle *)calloc(1, sizeof(PgxFuncHandle));
    if (h == NULL) {
        pgx_func_write_err(out_errcode, errbuf, errbuf_len,
                           ERRCODE_OUT_OF_MEMORY,
                           "out of memory allocating PgFunc handle");
        return NULL;
    }
    h->fn_oid = fn_oid;
    h->nargs = expected_nargs;

    PG_TRY();
    {
        Form_pg_proc procform;
        char *nspname;
        const char *fname;
        char *qname_alloc = NULL;
        const char *qname;
        AclResult aclres;
        int fn_rank;
        int max_rank;
        int16 ret_len = 0;
        bool ret_byval = false;
        char ret_align = 'i';
        int i;

        tup = SearchSysCache1(PROCOID, ObjectIdGetDatum(fn_oid));
        if (!HeapTupleIsValid(tup)) {
            tup = NULL;
            ereport(ERROR,
                    (errcode(ERRCODE_UNDEFINED_FUNCTION),
                     errmsg("function with OID %u does not exist", (unsigned int)fn_oid)));
        }

        procform = (Form_pg_proc)GETSTRUCT(tup);
        nspname = get_namespace_name(procform->pronamespace);
        fname = NameStr(procform->proname);
        if (nspname != NULL) {
            qname_alloc = (char *)quote_qualified_identifier(nspname, fname);
            qname = qname_alloc;
        } else {
            qname = fname;
        }
        h->qualified_name = pgx_func_libc_strdup(qname);
        if (qname_alloc != NULL) {
            pfree(qname_alloc);
        }
        if (nspname != NULL) {
            pfree(nspname);
        }
        if (h->qualified_name == NULL) {
            ReleaseSysCache(tup);
            tup = NULL;
            ereport(ERROR,
                    (errcode(ERRCODE_OUT_OF_MEMORY),
                     errmsg("out of memory copying function name")));
        }

        if (procform->prokind != PROKIND_FUNCTION) {
            ereport(ERROR,
                    (errcode(ERRCODE_WRONG_OBJECT_TYPE),
                     errmsg("%s is not a regular function", h->qualified_name)));
        }

        if (procform->proretset) {
            ereport(ERROR,
                    (errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
                     errmsg("set-returning function %s is not supported by PgFunc",
                            h->qualified_name)));
        }

        if (procform->pronargs != expected_nargs) {
            ereport(ERROR,
                    (errcode(ERRCODE_DATATYPE_MISMATCH),
                     errmsg("function %s expects %d arguments, got %d",
                            h->qualified_name,
                            (int)procform->pronargs,
                            expected_nargs)));
        }

        for (i = 0; i < expected_nargs; i++) {
            Oid actual_arg = procform->proargtypes.values[i];
            Oid expected_arg = expected_arg_types[i];
            if (actual_arg != expected_arg) {
                char *actual_name = format_type_be(actual_arg);
                char *expected_name = format_type_be(expected_arg);
                ereport(ERROR,
                        (errcode(ERRCODE_DATATYPE_MISMATCH),
                         errmsg("function %s argument %d has type %s, expected %s",
                                h->qualified_name,
                                i + 1,
                                actual_name != NULL ? actual_name : "?",
                                expected_name != NULL ? expected_name : "?")));
            }
        }

        if (procform->prorettype != expected_ret_type) {
            char *actual_ret = format_type_be(procform->prorettype);
            char *expected_ret = format_type_be(expected_ret_type);
            ereport(ERROR,
                    (errcode(ERRCODE_DATATYPE_MISMATCH),
                     errmsg("function %s returns %s, expected %s",
                            h->qualified_name,
                            actual_ret != NULL ? actual_ret : "?",
                            expected_ret != NULL ? expected_ret : "?")));
        }

#if PG_VERSION_NUM >= 160000
        aclres = object_aclcheck(ProcedureRelationId, fn_oid, GetUserId(), ACL_EXECUTE);
#else
        aclres = pg_proc_aclcheck(fn_oid, GetUserId(), ACL_EXECUTE);
#endif
        if (aclres != ACLCHECK_OK) {
            ereport(ERROR,
                    (errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
                     errmsg("permission denied for function %s", h->qualified_name)));
        }

        h->volatility = procform->provolatile;
        h->is_strict = procform->proisstrict;

        fn_rank = pgx_func_vol_rank(h->volatility);
        max_rank = pgx_func_vol_rank(max_volatility);
        if (fn_rank < 0 || fn_rank > max_rank) {
            ereport(ERROR,
                    (errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
                     errmsg("function %s volatility '%c' exceeds caller volatility '%c'",
                            h->qualified_name, h->volatility, max_volatility)));
        }

        get_typlenbyvalalign(procform->prorettype, &ret_len, &ret_byval, &ret_align);
        h->ret_len = ret_len;
        h->ret_byval = ret_byval;

        ReleaseSysCache(tup);
        tup = NULL;

        h->fn_cxt = AllocSetContextCreate(caller_cxt,
                                          "pgxcrown PgFunc",
                                          ALLOCSET_DEFAULT_SIZES);
        h->reset_cb.func = pgx_func_context_reset_cb;
        h->reset_cb.arg = (void *)h;
        h->reset_cb.next = NULL;
        MemoryContextRegisterResetCallback(h->fn_cxt, &h->reset_cb);

        fmgr_info_cxt(fn_oid, &h->flinfo, h->fn_cxt);

        h->call_cxt = AllocSetContextCreate(h->fn_cxt,
                                            "pgxcrown PgFunc call",
                                            ALLOCSET_DEFAULT_SIZES);
    }
    PG_CATCH();
    {
        failed = true;
        if (tup != NULL) {
            ReleaseSysCache(tup);
            tup = NULL;
        }
        pgx_func_capture_err_and_flush(caller_cxt, out_errcode, errbuf, errbuf_len);
    }
    PG_END_TRY();

    if (failed) {
        pgx_func_close(h);
        return NULL;
    }

    return h;
}

static inline Datum pgx_func_call_safe(PgxFuncHandle *h,
                                       int nargs,
                                       const Datum *args,
                                       bool *out_isnull,
                                       int *out_errcode,
                                       char *errbuf,
                                       size_t errbuf_len) {
    MemoryContext caller_cxt = CurrentMemoryContext;
    ResourceOwner old_owner = CurrentResourceOwner;
    volatile bool did_subxact = false;
    volatile Datum res = (Datum)0;
    volatile bool isnull = true;
    volatile bool failed = false;

    if (out_isnull != NULL) {
        *out_isnull = true;
    }
    pgx_func_write_err(out_errcode, errbuf, errbuf_len, 0, "");

    if (h == NULL || h->fn_cxt == (MemoryContext)0 || h->call_cxt == (MemoryContext)0) {
        pgx_func_write_err(out_errcode, errbuf, errbuf_len,
                           ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE,
                           "PgFunc handle is invalid or closed");
        return (Datum)0;
    }

    if (nargs != h->nargs || nargs < 0 || nargs > PGX_FUNC_MAX_ARGS ||
        (nargs > 0 && args == NULL)) {
        pgx_func_write_err(out_errcode, errbuf, errbuf_len,
                           ERRCODE_INVALID_PARAMETER_VALUE,
                           "PgFunc argument count mismatch");
        return (Datum)0;
    }

    /*
     * Catching ERROR from an arbitrary SQL/PLpgSQL callee requires an internal
     * subtransaction so leaked SPI frames, locks, and snapshots are rolled back
     * cleanly when the Nim caller handles the exception instead of rethrowing.
     * Subtransactions are forbidden in parallel mode; rethrow there instead.
     */
    if (IsTransactionState() && !IsInParallelMode()) {
        BeginInternalSubTransaction(NULL);
        did_subxact = true;
    }

    PG_TRY();
    {
        int i;
        LOCAL_FCINFO(fcinfo, PGX_FUNC_MAX_ARGS);

        CHECK_FOR_INTERRUPTS();
        check_stack_depth();

        MemoryContextSwitchTo(h->call_cxt);

        InitFunctionCallInfoData(*fcinfo, &h->flinfo, (short)nargs,
                                 DEFAULT_COLLATION_OID, NULL, NULL);
        for (i = 0; i < nargs; i++) {
            fcinfo->args[i].value = args[i];
            fcinfo->args[i].isnull = false;
        }

        res = FunctionCallInvoke(fcinfo);
        isnull = fcinfo->isnull;

        MemoryContextSwitchTo(caller_cxt);
        if (!isnull && !h->ret_byval && res != (Datum)0) {
            res = datumCopy(res, false, (int)h->ret_len);
        }

        if (did_subxact) {
            ReleaseCurrentSubTransaction();
            MemoryContextSwitchTo(caller_cxt);
            CurrentResourceOwner = old_owner;
            did_subxact = false;
        }
    }
    PG_CATCH();
    {
        if (!did_subxact && IsInParallelMode()) {
            if (h->call_cxt != (MemoryContext)0) {
                MemoryContextReset(h->call_cxt);
            }
            MemoryContextSwitchTo(caller_cxt);
            PG_RE_THROW();
        }
        failed = true;
        pgx_func_capture_err_and_flush(caller_cxt, out_errcode, errbuf, errbuf_len);
        if (did_subxact) {
            RollbackAndReleaseCurrentSubTransaction();
            MemoryContextSwitchTo(caller_cxt);
            CurrentResourceOwner = old_owner;
            did_subxact = false;
        }
    }
    PG_END_TRY();

    if (h->call_cxt != (MemoryContext)0) {
        MemoryContextReset(h->call_cxt);
    }

    if (failed) {
        if (out_isnull != NULL) {
            *out_isnull = true;
        }
        return (Datum)0;
    }

    if (out_isnull != NULL) {
        *out_isnull = isnull;
    }
    return isnull ? (Datum)0 : res;
}

#endif /* PGXCROWN_PGX_FUNC_H */
