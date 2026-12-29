/* lang/eval.c with calls that can fail while the builtins are registered. See
 * shim.h. The headers come first, so that only eval.c's own calls change. */
#include "lang/env.h"
#include "lang/eval.h"
#include "table/dict.h"
#include "table/sym.h"
#include "vec/vec.h"
#include "shim.h"

#include <string.h>

const char *zt_fail_name;
int zt_fail_at, zt_fail_times, zt_fails;

static int zt_failing(const char *name)
{
    if (!zt_fail_name || strcmp(name, zt_fail_name) != 0) return 0;
    if (zt_fail_at > 1) { zt_fail_at--; return 0; }
    if (zt_fails >= zt_fail_times) return 0;
    zt_fails++;
    return 1;
}

static ray_t *zt_sym_vec_new(uint8_t width, int64_t cap)
{
    return zt_failing("sym_vec") ? ray_error("oom", NULL) : ray_sym_vec_new(width, cap);
}
static ray_t *zt_list_new(int64_t cap)
{
    return zt_failing("list") ? ray_error("oom", NULL) : ray_list_new(cap);
}
static ray_t *zt_dict_new(ray_t *keys, ray_t *vals)
{
    if (!zt_failing("dict")) return ray_dict_new(keys, vals);
    ray_release(keys);
    ray_release(vals);
    return ray_error("oom", NULL);
}
static ray_err_t zt_bind(int64_t sym, ray_t *v)
{
    return zt_failing("bind") ? RAY_ERR_OOM : ray_env_bind(sym, v);
}
static ray_err_t zt_bind_flat(int64_t sym, ray_t *v)
{
    return zt_failing("bind_flat") ? RAY_ERR_OOM : ray_env_bind_flat(sym, v);
}
static ray_t *zt_fn_unary(const char *name, uint8_t attrs, ray_unary_fn fn)
{
    return zt_failing("fn") ? ray_error("oom", NULL) : ray_fn_unary(name, attrs, fn);
}
static ray_t *zt_fn_binary(const char *name, uint8_t attrs, ray_binary_fn fn)
{
    /* the one builtin that upstream's registration checks itself */
    if (strcmp(name, "ilike") == 0 && zt_failing("ilike")) return ray_error("oom", NULL);
    return zt_failing("fn") ? ray_error("oom", NULL) : ray_fn_binary(name, attrs, fn);
}
static ray_t *zt_fn_vary(const char *name, uint8_t attrs, ray_vary_fn fn)
{
    return zt_failing("fn") ? ray_error("oom", NULL) : ray_fn_vary(name, attrs, fn);
}

#define ray_sym_vec_new zt_sym_vec_new
#define ray_list_new zt_list_new
#define ray_dict_new zt_dict_new
#define ray_env_bind zt_bind
#define ray_env_bind_flat zt_bind_flat
#define ray_fn_unary zt_fn_unary
#define ray_fn_binary zt_fn_binary
#define ray_fn_vary zt_fn_vary
#include "lang/eval.c"
