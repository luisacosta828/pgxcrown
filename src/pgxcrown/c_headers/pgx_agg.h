#ifndef PGXCROWN_PGX_AGG_H
#define PGXCROWN_PGX_AGG_H

#include "postgres.h"
#if PG_VERSION_NUM >= 160000
#include "varatt.h"
#endif
#include "fmgr.h"
#include "utils/palloc.h"

/*
 * Check whether fcinfo is executing inside an aggregate or window context.
 * Returns 0 when called outside an aggregate/window context,
 * AGG_CONTEXT_AGGREGATE (1), or AGG_CONTEXT_WINDOW (2).
 *
 * Compatible with PostgreSQL 14-18: avoids removed/changed helpers such as
 * MemoryContextContains and manual chunk backpointer arithmetic.
 */
static inline int pgx_agg_check_ctx(FunctionCallInfo fcinfo, MemoryContext *aggctx) {
    if (fcinfo == NULL) {
        if (aggctx != NULL) {
            *aggctx = NULL;
        }
        return 0;
    }
    return AggCheckCallContext(fcinfo, aggctx);
}

/*
 * Allocate `size` zero-initialized bytes directly inside `ctx`
 * (typically the aggregate's long-lived aggcontext).
 */
static inline void *pgx_alloc_zero_in_ctx(MemoryContext ctx, Size size) {
    if (ctx == NULL) {
        return NULL;
    }
    return MemoryContextAllocZero(ctx, size);
}

#endif /* PGXCROWN_PGX_AGG_H */
