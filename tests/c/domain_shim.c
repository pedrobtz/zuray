/* table/domain.c with an allocator that can refuse the entry of the list of
 * retired arrays, which dom_retire() alone allocates. See shim.h. */
#include "mem/sys.h"
#include "shim.h"

#include <string.h>

int zt_retire_fail, zt_retire_failures;
static void *zt_sys_alloc(size_t size, const char *caller);

#define ray_sys_alloc(size) zt_sys_alloc(size, __func__)
#include "table/domain.c"
#undef ray_sys_alloc

static void *zt_sys_alloc(size_t size, const char *caller)
{
    if (zt_retire_fail && strcmp(caller, "dom_retire") == 0 && --zt_retire_fail == 0) {
        zt_retire_fail = 1; /* and every later one */
        zt_retire_failures++;
        return NULL;
    }
    return ray_sys_alloc(size);
}

void zt_domain_inflight(struct ray_sym_domain_s *dom, int by)
{
    ((ray_sym_domain_t *)dom)->batch_inflight += by;
}
