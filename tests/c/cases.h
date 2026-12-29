/* What the C test programs share: reporting, a few helpers, and a main() that
 * runs one case.
 *
 *   <program> --list    the names of the cases
 *   <program> <case>    run one; exit 0 when it passes */
#ifndef ZT_CASES_H
#define ZT_CASES_H
#include <rayforce.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "core/pool.h"

/* ---- reporting ---------------------------------------------------------- */

/* stdout and fprintf() are the engine's here, so report with write(). */
static inline void say(const char *fmt, ...) ZURAY_PRINTF(1, 2);
static inline void say(const char *fmt, ...)
{
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    if (n > (int)sizeof buf - 1) n = (int)sizeof buf - 1;
    if (n > 0 && write(1, buf, (unsigned)n) != n) exit(3);
}

static int failures;
#define CHECK(cond) \
    do { if (!(cond)) { failures++; say("  line %d: %s\n", __LINE__, #cond); } } while (0)

/* ---- helpers ------------------------------------------------------------ */

static inline ray_runtime_t *start(void)
{
    ray_runtime_t *rt = ray_runtime_create(0, NULL);
    if (!rt) { say("  the engine did not start\n"); exit(1); }
    ray_pool_init_total(2);
    return rt;
}

static inline void drop(ray_t *v)
{
    if (v && RAY_IS_ERR(v)) ray_error_free(v); else ray_release(v);
}

/* The printed form of a value, in a static buffer. */
static inline const char *shown(ray_t *v)
{
    static char buf[256];
    ray_t *f = v ? ray_fmt(v, 0) : NULL;
    size_t n = f && !RAY_IS_ERR(f) ? ray_str_len(f) : 0;
    if (n >= sizeof buf) n = sizeof buf - 1;
    if (n) memcpy(buf, ray_str_ptr(f), n);
    buf[n] = '\0';
    drop(f);
    return buf;
}

/* Evaluate `src` and compare what it prints. */
static inline int gives(const char *src, const char *want)
{
    ray_t *v = ray_eval_str(src);
    int same = strcmp(shown(v), want) == 0;
    if (!same) say("  %s gives %s, not %s\n", src, shown(v), want);
    drop(v);
    return same;
}

/* Whether `v` is an error with this code, or any with "". */
static inline int refuses(ray_t *v, const char *code)
{
    char want[64];
    snprintf(want, sizeof want, "error: %s", code);
    int ok = v && RAY_IS_ERR(v) && strncmp(shown(v), want, strlen(want)) == 0;
    if (!ok) say("  got %s, not %s\n", shown(v), want);
    drop(v);
    return ok;
}

/* ---- main --------------------------------------------------------------- */

typedef struct { const char *name; void (*run)(void); } test_case;
#define CASE(f) {#f, f}

static inline int run_case(int argc, char **argv, const test_case *cases, size_t n)
{
    for (size_t i = 0; argc == 2 && i < n; i++) {
        if (strcmp(argv[1], "--list") == 0) { say("%s\n", cases[i].name); continue; }
        if (strcmp(argv[1], cases[i].name) != 0) continue;
        cases[i].run();
        say("%s %s\n", failures ? "FAIL" : "ok  ", cases[i].name);
        return failures ? 1 : 0;
    }
    return argc == 2 && strcmp(argv[1], "--list") == 0 ? 0 : 2;
}
#endif
