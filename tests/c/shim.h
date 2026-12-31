/* What the shims give test_host.c: a way to make the engine fail at the places
 * tools/patches changes. */
#ifndef ZT_SHIM_H
#define ZT_SHIM_H
#include <rayforce.h>

/* domain_shim.c. From the `zt_retire_fail`-th on (0: never), an entry for the
 * list of retired arrays cannot be allocated; zt_retire_failures counts the
 * times that happened. */
extern int zt_retire_fail, zt_retire_failures;
/* Pretend a batch intern is reading `dom` (1) or has stopped (-1). */
struct ray_sym_domain_s;
void zt_domain_inflight(struct ray_sym_domain_s *dom, int by);

/* eval_shim.c. The call of this name fails from its `zt_fail_at`-th on, once
 * per runtime start: "sym_vec", "list", "dict", "bind", "bind_flat", "ilike",
 * and "fn" for any builtin's function object.
 * zt_fails counts the failures. */
extern const char *zt_fail_name;
extern int zt_fail_at, zt_fail_times, zt_fails;

/* join_shim.c and query_shim.c. zt_looks counts how often those two engine
 * files have looked for a cancel, and at the `zt_cancel_at`-th there is one
 * (0: never). They look once in 1,024 rows, not in 65,536. */
extern _Atomic int zt_looks, zt_cancel_at;

/* store_shim.c. Called when src/zuray_store.c knows the size of a file, and has not read
 * it yet (NULL: not). */
extern void (*zt_sized)(const char *path);
#endif
