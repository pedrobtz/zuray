/* ops/query.c with a cancel at a chosen look for one. See shim.h. */
#include "cancel_shim.h"
#include "ops/query.c"

_Atomic int zt_looks, zt_cancel_at;

bool zt_interrupted(void)
{
    if (atomic_fetch_add(&zt_looks, 1) + 1 == atomic_load(&zt_cancel_at)) ray_request_interrupt();
    return (ray_interrupted)();
}
