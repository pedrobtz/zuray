/* What src/zuray_store.c, which opens tables, and src/zuray_store_write.c share. */
#ifndef ZURAY_STORE_FILES_H
#define ZURAY_STORE_FILES_H

#include "zuray_store.h"

#include <stdio.h>
#include <sys/stat.h>
#include <time.h>

#include "table/domain.h"

#define PATH_ROOM 1024  /* the engine's own limit */
#define BLOCK (1 << 20) /* values between two looks for an interrupt */

static inline ray_t *fail(ray_err_t err, const char *what)
{
    return ray_error(ray_err_code_str(err), "%s", what);
}

static inline ray_t *no_memory(void) { return ray_error("oom", NULL); }

/* `a/b`, or an error. */
static inline ray_t *join(char *out, const char *a, const char *b)
{
    int n = snprintf(out, PATH_ROOM, "%s/%s", a, b);
    return n > 0 && n < PATH_ROOM ? NULL : ray_error("range", "the path is too long: %.80s...", a);
}

static inline int is_there(const char *path)
{
    struct stat st;
    return stat(path, &st) == 0;
}

/* What is over in no time when another process is at the same file. */
static inline void wait_a_little(void)
{
    struct timespec wait = {0, 10000000};
    nanosleep(&wait, NULL);
}

/* The files of one table. */
typedef struct {
    const char *dir;       /* its files */
    const char *part;      /* what messages call it, or "" */
    ray_sym_domain_t *dom; /* its symbol file, or NULL */
    int deep;
} zuray_source;

/* That table, with every file checked. */
ray_t *zuray_open_table(const zuray_source *in);

/* The symbol file of a store, or none. */
ray_t *zuray_open_symbols(const char *root, ray_sym_domain_t **dom);

#endif
