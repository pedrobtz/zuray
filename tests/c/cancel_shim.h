/* For join_shim.c and query_shim.c: the engine file included after this looks
 * for a cancel through zt_interrupted(). */
#include "lang/eval.h"
#include "ops/ops.h"
#include "shim.h"

bool zt_interrupted(void);
#define ray_interrupted() zt_interrupted()
#include "ops/internal.h"

/* A loop looks once in so many rows. Fewer, so that a small table will do. */
#undef RAY_CANCEL_ROWS
#define RAY_CANCEL_ROWS INT64_C(1024)
