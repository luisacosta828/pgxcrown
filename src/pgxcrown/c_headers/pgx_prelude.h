#ifndef PGXCROWN_PGX_PRELUDE_H
#define PGXCROWN_PGX_PRELUDE_H

#include "postgres.h"
#include "fmgr.h"
#include "funcapi.h"

/* PostgreSQL's port.h remaps standard stdio/string functions to pg_* via macros
 * (e.g. `#define snprintf pg_snprintf`). Because `-include` applies to every C
 * translation unit—including Nim's stdlib (`strutils.formatFloat`, which passes
 * `"%#.*f"` to `snprintf`, causing `pg_snprintf` to return -1 -> RangeDefect)—
 * restore the standard C macro names once the PostgreSQL headers are parsed. */
#ifdef sprintf
#undef sprintf
#endif
#ifdef vsprintf
#undef vsprintf
#endif
#ifdef snprintf
#undef snprintf
#endif
#ifdef vsnprintf
#undef vsnprintf
#endif
#ifdef strerror
#undef strerror
#endif

#endif /* PGXCROWN_PGX_PRELUDE_H */
