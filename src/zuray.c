/* The only file that sees both R and the engine. */
#define R_NO_REMAP
#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>

#include <rayforce.h>
#include <stdlib.h>
#include <string.h>

#include "core/pool.h"

/* Print what the engine wrote. Never with an engine call below us: printing in
 * R can jump. Each piece is in R's memory by then, so a jump leaks nothing, and
 * the rest stays queued for the next call. */
static void print_engine_text(void)
{
    zuray_text *t;
    while ((t = zuray_text_take())) {
        size_t len = t->len;
        int is_stderr = t->is_stderr;
        const void *vmax = vmaxget();
        char *copy = len < R_XLEN_T_MAX ? R_alloc(len + 1, 1) : NULL;
        if (copy) {
            memcpy(copy, t->text, len);
            copy[len] = '\0';
        }
        free(t);
        /* A NUL ends a C string: print what lies on each side of it. */
        for (size_t i = 0; copy && i < len; i += strlen(copy + i) + 1) {
            if (is_stderr) REprintf("%s", copy + i); else Rprintf("%s", copy + i);
        }
        vmaxset(vmax);
    }
}

/* Internal: start the engine, run `src`, stop the engine, and return the
 * result as the engine prints it (its first 1,023 bytes). It shows that the
 * vendored engine was built and linked correctly; Stage 2 replaces it with a
 * runtime that lasts. */
static SEXP zuray_smoke(SEXP src)
{
    char out[1024] = "";
    int failed = 0;

    if (TYPEOF(src) != STRSXP || XLENGTH(src) != 1 || STRING_ELT(src, 0) == NA_STRING)
        Rf_error("`src` must be one string");
    const char *text = Rf_translateCharUTF8(STRING_ELT(src, 0));

    /* No R call from here until the engine has stopped. */
    ray_runtime_t *rt = zuray_fatal_message() ? NULL : ray_runtime_create(0, NULL);
    if (rt) {
        ray_pool_init_total(2);
        ray_t *res = ray_eval_str(text);
        ray_t *fmt = ray_fmt(res, 0);
        failed = res && RAY_IS_ERR(res);
        if (fmt && !RAY_IS_ERR(fmt)) {
            size_t n = ray_str_len(fmt);
            if (n >= sizeof out) n = sizeof out - 1;
            memcpy(out, ray_str_ptr(fmt), n);
            out[n] = '\0';
        }
        if (fmt && RAY_IS_ERR(fmt)) ray_error_free(fmt); else ray_release(fmt);
        if (failed) ray_error_free(res); else ray_release(res);
        ray_runtime_destroy(rt);
    }

    print_engine_text();
    if (zuray_fatal_message()) Rf_error("the engine failed: %s", zuray_fatal_message());
    if (!rt) Rf_error("the engine did not start");
    if (failed) Rf_error("%s", out);
    return Rf_ScalarString(Rf_mkCharCE(out, CE_UTF8));
}

/* Dynamic lookup is off, so R reaches an entry point only if it is here. */
static const R_CallMethodDef call_methods[] = {
    {"zuray_smoke", (DL_FUNC)&zuray_smoke, 1},
    {NULL, NULL, 0}
};

void attribute_visible R_init_zuray(DllInfo *dll)
{
    R_registerRoutines(dll, NULL, call_methods, NULL, NULL);
    R_useDynamicSymbols(dll, FALSE);
    R_forceSymbols(dll, TRUE);
}
