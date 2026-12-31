/* Tables on disk, without R: tests/c and the fuzz harness build it as it is.
 *
 * The files are the engine's own, and so are the functions that write and map
 * them. What is added here is a check of every file before the engine trusts it,
 * a partitioned table that does not need the table in every partition, and a write
 * of many partitions that shows all of them or none.
 *
 * Errors have the engine's codes, and three more: "exists", "locked" and
 * "changed". Their messages name a file within the store, not its path. */
#ifndef ZURAY_STORE_H
#define ZURAY_STORE_H

#include <rayforce.h>
#include <stddef.h>
#include <stdint.h>

#include "store/fileio.h"

/* What R keeps beside the columns, in the file ".zuray" of a table. */
#define ZURAY_RECORD ".zuray"

/* ---- reading ------------------------------------------------------------ */

/* The table in the directory `dir`, or in its current generation. `files` is that
 * directory as zuray_store_dir() gave it: when it is not the current one any more,
 * the error is "changed". With `deep` the values that point somewhere are read and
 * checked too: places in the symbol file, and those of text. */
ray_t *zuray_open_splayed(const char *dir, const char *files, int deep);

/* The directory with the files of the table in `dir`, into `out`. */
ray_t *zuray_store_dir(const char *dir, char *out, size_t room);

typedef struct {
    const char *root;
    const char *table;       /* its directory in each partition */
    int64_t n;               /* partitions that have the table */
    const char *const *dirs; /* their directories, in order */
    ray_t *keys;             /* and their keys */
    const char *key;         /* the name of the key's column */
    int64_t place;           /* the columns before it */
    int deep;
} zuray_parted;

/* The table over all partitions. Its columns are still in the files. */
ray_t *zuray_open_parted(const zuray_parted *in);

/* A copy in memory of a table whose columns are in parts, or the table itself. */
ray_t *zuray_flat_table(ray_t *table);

/* A column as one vector: owned. */
ray_t *zuray_flat_column(ray_t *table, int64_t column);

/* The type of a column's values, also when it is in parts. */
int8_t zuray_column_type(ray_t *table, int64_t column);

/* ---- writing ------------------------------------------------------------ */

typedef struct { const void *data; size_t len; } zuray_bytes; /* no data: no file */

/* `table` with other names: owned. */
ray_t *zuray_renamed(ray_t *table, const char *const *names);

/* The right to write to the store in `root`, which only one process has at a time. It is
 * created if it is not there. What is there decides what may be written, so a caller
 * takes this first, then looks, and then writes. An error is "locked" when another
 * process has had it for a second. */
ray_t *zuray_lock_store(const char *root, ray_fd_t *fd);
void zuray_unlock_store(ray_fd_t fd);

/* Write `table`, which has no column in parts, to `dir`, which the caller has locked. A
 * table that is there is an error "exists" without `replace`, and with it stays until the
 * new one is whole. NULL, or an error, and then the directory has what it had. */
ray_t *zuray_write_splayed(ray_t *table, const char *dir, int replace, zuray_bytes record);

/* The different dates in a column, in order, and -1; or a row without one.
 * `days` has room for ZURAY_DAYS; dates outside the years 0 to 9999 count as none.
 * `n` is their number. */
#define ZURAY_DAYS 3652425
ray_t *zuray_store_days(ray_t *table, int64_t column, int32_t *days, int64_t *n, int64_t *bad);

typedef struct {
    ray_t *table;
    int64_t column;          /* the dates, which are not stored */
    const char *root;
    const char *name;        /* the table's directory in each partition */
    int64_t n;               /* partitions */
    const char *const *dirs; /* their directories */
    const int32_t *days;     /* and dates, from zuray_store_days() */
    int replace;
    zuray_bytes old;         /* the record as the caller read it */
    zuray_bytes pending;     /* the record while the partitions are moved in */
    zuray_bytes record;      /* and afterwards */
    void (*hold)(int on);    /* while on, an interrupt has to wait */
} zuray_partition_job;

/* Write the rows of each date to a partition of a store that the caller has locked. All of
 * it is written beside the store first, and then moved in. */
ray_t *zuray_write_parted(const zuray_partition_job *in);

/* Whether a process is writing to the partitions of a store now. A writer that begins
 * just then can find it locked by this, and has to try again. */
int zuray_store_busy(const char *root);

#endif
