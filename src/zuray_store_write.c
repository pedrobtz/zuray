#include "zuray_store_files.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "lang/internal.h"
#include "ops/internal.h"
#include "store/col.h"
#include "store/fileio.h"
#include "store/splay.h"
#include "table/domain.h"
#include "table/sym.h"
#include "table/table.h"

ray_t *zuray_renamed(ray_t *table, const char *const *names)
{
    int64_t n = ray_table_ncols(table);
    ray_t *t = ray_table_new(n);
    for (int64_t c = 0; t && !RAY_IS_ERR(t) && c < n; c++) {
        int64_t id = ray_sym_intern(names[c], strlen(names[c]));
        ray_t *v = id < 0 ? NULL : ray_table_col_idx(table, c);
        if (!v || RAY_IS_ERR(v)) {
            ray_release(t);
            return v ? v : no_memory();
        }
        t = ray_table_add_col(t, id, v);
    }
    return t ? t : no_memory();
}

/* An empty file for each column. That fails when the system takes two names for one,
 * which a list of names cannot tell: the second column would replace the first. */
static ray_t *claim_names(ray_t *table, const char *dir)
{
    for (int64_t c = 0; c < ray_table_ncols(table); c++) {
        ray_t *s = ray_sym_str(ray_table_col_name(table, c));
        char path[PATH_ROOM];
        if (!s) return no_memory();
        int n = snprintf(path, sizeof path, "%s/%.*s", dir, (int)ray_str_len(s), ray_str_ptr(s));
        if (n < 0 || n >= PATH_ROOM) return ray_error("range", "the path is too long: %.80s...", dir);
        FILE *f = fopen(path, "wbx");
        if (f) fclose(f);
        else return ray_error("io", errno == EEXIST ? "column `%.*s` has the file of another column"
                                                    : "there cannot be a file for column `%.*s`",
                              (int)(ray_str_len(s) < 80 ? ray_str_len(s) : 80), ray_str_ptr(s));
    }
    return NULL;
}

/* Put the names of the files in `dir` on the disk. The engine's function takes a file's
 * path, and does so for the directory that the file is in. */
static ray_err_t flush_dir(const char *dir)
{
    char path[PATH_ROOM];
    ray_t *no = join(path, dir, ".");
    if (!no) return ray_file_sync_dir(path);
    ray_error_free(no);
    return RAY_ERR_RANGE;
}

/* The same for a directory that was created, maybe with some above it. Not all of those
 * can be opened, and then they were there before. */
static void flush_new_dir(const char *dir)
{
    char path[PATH_ROOM];
    snprintf(path, sizeof path, "%s", dir);
    for (char *end; (end = strrchr(path, '/')) && end > path; *end = '\0') ray_file_sync_dir(path);
}

/* A file with these bytes, whole or not at all, and on the disk. */
static ray_t *put_file(const char *dir, const char *name, zuray_bytes bytes)
{
    char path[PATH_ROOM], next[PATH_ROOM + 8];
    ray_t *no = join(path, dir, name);
    if (no) return no;
    snprintf(next, sizeof next, "%s.tmp", path);
    FILE *f = fopen(next, "wb");
    int ok = f && fwrite(bytes.data, 1, bytes.len, f) == bytes.len;
    if (f && fclose(f) != 0) ok = 0;
    ray_fd_t fd = ok ? ray_file_open(next, RAY_OPEN_READ | RAY_OPEN_WRITE) : RAY_FD_INVALID;
    ok = fd != RAY_FD_INVALID && ray_file_sync(fd) == RAY_OK;
    if (fd != RAY_FD_INVALID) ray_file_close(fd);
    if (ok) ok = ray_file_rename(next, path) == RAY_OK && flush_dir(dir) == RAY_OK;
    if (ok) return NULL;
    remove(next);
    return ray_error("io", "`%s` cannot be written", name);
}

/* Whether the file has these bytes, or is not there when there are none. */
static int file_is(const char *path, zuray_bytes bytes)
{
    FILE *f = fopen(path, "rb");
    if (!f) return !bytes.data;
    int same = bytes.data != NULL;
    char buf[4096];
    size_t at = 0, n;
    while ((n = fread(buf, 1, sizeof buf, f)) > 0 && same) {
        same = n <= bytes.len - at && memcmp((const char *)bytes.data + at, buf, n) == 0;
        at += n;
    }
    fclose(f);
    return same && at == bytes.len;
}

static ray_t *write_failed(ray_err_t err)
{
    if (err == RAY_ERR_CANCEL || err == RAY_ERR_OOM) return ray_error(ray_err_code_str(err), NULL);
    const char *why = err == RAY_ERR_LIMIT ? ray_col_limit_msg() : NULL;
    if (why) return ray_error("limit", "%s", why);
    return fail(err, "the files cannot be written");
}

static void remove_list(const char *dir)
{
    char path[PATH_ROOM];
    ray_t *no = join(path, dir, ".d");
    if (no) ray_error_free(no); else remove(path);
}

/* The table that was written to `in->dir`, opened: one that cannot be may not take the
 * place of one that can. */
static ray_t *check_written(const zuray_source *in)
{
    ray_t *t = zuray_open_table(in);
    if (RAY_IS_ERR(t)) return t;
    ray_release(t);
    return NULL;
}

ray_t *zuray_write_splayed(ray_t *table, const char *dir, int replace, zuray_bytes record)
{
    char symbols[PATH_ROOM];
    ray_t *no = join(symbols, dir, ".sym");
    if (no) return no;
    ray_splay_write_t w;
    ray_err_t err = ray_splay_write_begin_mode(dir, RAY_COMPRESS_OFF, &w);
    if (err != RAY_OK) return fail(err, "the directory cannot be written, or another process writes to it");
    w.no_auto_index = true;
    if (w.staged && !replace) no = ray_error("exists", "there is a table");
    /* First, so that a table is never there without it: the engine writes the list
     * of the columns last. */
    if (!no) no = claim_names(table, w.dir);
    if (!no && record.data) no = put_file(w.dir, ZURAY_RECORD, record);
    if (no) {
        ray_splay_write_finish(&w, RAY_ERR_CANCEL, false);
        return no;
    }
    err = ray_splay_write_table_ctx(table, &w, symbols, true);
    if (err == RAY_OK) {
        zuray_source in = {.dir = w.dir, .part = "", .deep = 1};
        no = zuray_open_symbols(dir, &in.dom);
        if (!no) no = check_written(&in);
        if (in.dom) ray_sym_domain_release(in.dom);
        /* The engine takes a list of columns for a table, and would leave it. */
        if (no && !w.staged) remove_list(w.dir);
    }
    err = ray_splay_write_finish(&w, no ? RAY_ERR_CORRUPT : err, true);
    return no ? no : err == RAY_OK ? NULL : write_failed(err);
}

/* ---- writing partitions ------------------------------------------------- */

#define DAY_ZERO (-730485) /* 0000-01-01, in days since 2000-01-01 */

ray_t *zuray_store_days(ray_t *table, int64_t column, int32_t *days, int64_t *n, int64_t *bad)
{
    ray_t *v = ray_table_col_idx(table, column);
    if (!v || RAY_IS_ERR(v)) return v ? v : no_memory();
    if (v->type != RAY_DATE) return ray_error("type", "the partitions' column has no dates");
    uint8_t *seen = ray_calloc_raw(ZURAY_DAYS);
    if (!seen) return no_memory();
    const int32_t *at = ray_data(v);
    *bad = -1;
    for (int64_t i = 0; i < v->len && *bad < 0; i++) {
        int64_t day = (int64_t)at[i] - DAY_ZERO;
        if (day < 0 || day >= ZURAY_DAYS) *bad = i; else seen[day] = 1;
    }
    *n = 0;
    for (int32_t d = 0; d < ZURAY_DAYS; d++)
        if (seen[d]) days[(*n)++] = d + DAY_ZERO;
    ray_free_raw(seen);
    return NULL;
}

/* The rows of each day, one day after the other: `ends[p]` is where day p's end. */
static ray_t *rows_by_day(const zuray_partition_job *in, int64_t *rows, int64_t *ends)
{
    ray_t *v = ray_table_col_idx(in->table, in->column);
    if (!v || RAY_IS_ERR(v)) return v ? v : no_memory();
    const int32_t *at = ray_data(v);
    int32_t *part = ray_alloc_raw(ZURAY_DAYS * sizeof *part);
    if (!part) return no_memory();
    for (int32_t d = 0; d < ZURAY_DAYS; d++) part[d] = -1;
    for (int64_t p = 0; p < in->n; p++) part[in->days[p] - DAY_ZERO] = (int32_t)p;
    for (int64_t i = 0; i < v->len; i++) {
        int64_t day = (int64_t)at[i] - DAY_ZERO;
        if (day < 0 || day >= ZURAY_DAYS || part[day] < 0) {
            ray_free_raw(part);
            return ray_error("range", "a row has a date without a partition");
        }
        ends[part[day]]++;
    }
    for (int64_t p = 0, sum = 0; p < in->n; p++) { /* now where each begins */
        int64_t count = ends[p];
        ends[p] = sum;
        sum += count;
    }
    for (int64_t i = 0; i < v->len; i++) rows[ends[part[at[i] - DAY_ZERO]]++] = i;
    ray_free_raw(part);
    return NULL;
}

/* The table without the column of dates. */
static ray_t *without_key(const zuray_partition_job *in)
{
    int64_t n = ray_table_ncols(in->table);
    ray_t *t = ray_table_new(n);
    for (int64_t c = 0; t && !RAY_IS_ERR(t) && c < n; c++) {
        if (c == in->column) continue;
        ray_t *v = ray_table_col_idx(in->table, c);
        if (!v || RAY_IS_ERR(v)) {
            ray_release(t);
            return v ? v : no_memory();
        }
        t = ray_table_add_col(t, ray_table_col_name(in->table, c), v);
    }
    return t ? t : no_memory();
}

/* Add the texts of a column of symbols to those of the store. */
static ray_t *add_symbols(ray_t *v, ray_sym_domain_t *to)
{
    ray_sym_domain_t *from = ray_sym_vec_domain(v);
    if (from == to) return NULL;
    int64_t count = ray_sym_domain_count(from);
    uint8_t *seen = ray_calloc_raw((size_t)count + 1);
    ray_t *err = seen ? NULL : no_memory();
    for (int64_t i = 0; !err && i < v->len; i++) {
        int64_t at = ray_read_sym(ray_data(v), i, RAY_SYM, v->attrs);
        if (i % BLOCK == 0 && ray_interrupted()) err = ray_error("cancel", NULL);
        else if (at < 0 || at >= count) err = ray_error("range", "a symbol is not in its table");
        else if (!seen[at]) {
            ray_t *s = ray_sym_domain_str(from, at);
            seen[at] = 1;
            if (!s || ray_sym_domain_intern_stored(to, ray_str_ptr(s), ray_str_len(s)) < 0) err = no_memory();
        }
    }
    ray_free_raw(seen);
    return err;
}

/* Put all symbols in the store's symbol file, and that on the disk, before any other
 * file is written. The engine would do it with the partitions, of which it flushes none.
 * But this file is that of the table that is there too: when a power cut left it with the
 * new number of texts and not all of them, that table was lost. */
static ray_t *write_symbols(ray_t *values, const char *root)
{
    char path[PATH_ROOM];
    ray_t *no = join(path, root, ".sym");
    ray_sym_domain_t *dom = NULL;
    for (int64_t c = 0; !no && c < ray_table_ncols(values); c++) {
        ray_t *v = ray_table_col_idx(values, c);
        if (!v || RAY_IS_ERR(v)) no = v ? v : no_memory();
        else if (v->type != RAY_SYM) continue;
        else if (!dom && !(dom = ray_sym_domain_open_or_create(path)))
            no = ray_error("io", "the symbol file cannot be read");
        else no = add_symbols(v, dom); /* the engine makes the first one "" in each file */
    }
    if (!no && dom) {
        ray_err_t err = ray_sym_domain_flush_append(dom, true);
        if (err != RAY_OK) no = write_failed(err);
    }
    if (dom) ray_sym_domain_release(dom);
    return no;
}

/* Write `n` rows to a directory of their own in `staging`, partition `p`, and see that it
 * opens. */
static ray_t *stage_part(const zuray_partition_job *in, int64_t p, ray_t *values, const char *staging,
                         const int64_t *rows, int64_t n, ray_sym_domain_t *dom, bool durable)
{
    char symbols[PATH_ROOM], dir[PATH_ROOM], label[32];
    ray_t *no = join(symbols, in->root, ".sym");
    if (!no) no = join(dir, staging, in->dirs[p]);
    if (no) return no;
    ray_t *index = ray_vec_new(RAY_I64, n);
    if (!index || RAY_IS_ERR(index)) return index ? index : no_memory();
    memcpy(ray_data(index), rows, (size_t)n * sizeof *rows);
    index->len = n;
    ray_t *part = ray_at_fn(values, index);
    ray_release(index);
    if (!part || RAY_IS_ERR(part)) return part ? part : no_memory();
    ray_splay_write_t w;
    ray_err_t err = ray_splay_write_begin_mode(dir, RAY_COMPRESS_OFF, &w);
    if (err == RAY_OK) {
        w.no_auto_index = true;
        no = claim_names(part, w.dir);
        err = no ? RAY_ERR_IO : ray_splay_write_table_ctx(part, &w, symbols, durable);
        err = ray_splay_write_finish(&w, err, durable);
    }
    ray_release(part);
    if (no) return no;
    if (err != RAY_OK) return write_failed(err);
    snprintf(label, sizeof label, "%s: ", in->dirs[p]);
    return check_written(&(zuray_source){.dir = dir, .part = label, .dom = dom, .deep = 1});
}

/* Write the rows of every partition. */
static ray_t *stage(const zuray_partition_job *in, ray_t *values, const char *staging, int64_t *rows,
                    const int64_t *ends, bool durable)
{
    ray_sym_domain_t *dom;
    ray_t *no = zuray_open_symbols(in->root, &dom);
    for (int64_t p = 0, from = 0; !no && p < in->n; from = ends[p++])
        no = ray_interrupted() ? ray_error("cancel", NULL)
                               : stage_part(in, p, values, staging, rows + from, ends[p] - from, dom, durable);
    if (dom) ray_sym_domain_release(dom);
    return no;
}

/* Move one file of a partition. */
static ray_err_t move_file(const char *from, const char *to, const char *name)
{
    char a[PATH_ROOM], b[PATH_ROOM];
    ray_t *no = join(a, from, name);
    if (!no) no = join(b, to, name);
    if (!no) return ray_file_rename(a, b);
    ray_error_free(no);
    return RAY_ERR_RANGE;
}

/* Move a written partition into the store, in place of the one there. `moved` is
 * whether it is there now, which an error does not rule out: the last flush can fail. */
static ray_err_t move_in(ray_t *values, const char *staged, const char *day, const char *dir, int *moved)
{
    *moved = 0;
    if (!is_there(dir)) {
        ray_err_t err = ray_mkdir(day);
        if (err == RAY_OK) err = ray_file_rename_new(staged, dir);
        if (err != RAY_OK) {
            rmdir(day); /* if it is empty */
            return err;
        }
        *moved = 1;
        err = flush_dir(day);
        return err == RAY_OK ? ray_file_sync_dir(day) : err;
    }
    ray_splay_write_t w;
    ray_err_t err = ray_splay_write_begin_mode(dir, RAY_COMPRESS_OFF, &w);
    if (err != RAY_OK) return err;
    for (int64_t c = 0; err == RAY_OK && c < ray_table_ncols(values); c++) {
        ray_t *s = ray_sym_str(ray_table_col_name(values, c));
        char name[256];
        size_t len = s ? ray_str_len(s) : sizeof name;
        if (len >= sizeof name) { err = RAY_ERR_RANGE; break; }
        memcpy(name, ray_str_ptr(s), len);
        name[len] = '\0';
        err = move_file(staged, w.dir, name);
    }
    if (err == RAY_OK) err = move_file(staged, w.dir, ".d");
    if (err == RAY_OK && !w.staged) err = flush_dir(dir); /* there was no table in it */
    err = ray_splay_write_finish(&w, err, true);
    char now[PATH_ROOM];
    *moved = ray_splay_has_schema(dir) && ray_splay_resolve_dir(dir, now, sizeof now) == RAY_OK &&
             strcmp(now, w.dir) == 0;
    return err;
}

/* Move all partitions in. The record says so meanwhile: a reader that finds it, or
 * a session after a crash, does not take some of the new partitions for all. */
static ray_t *publish(const zuray_partition_job *in, ray_t *values, const char *staging,
                      const char *record)
{
    ray_t *no = put_file(in->root, record, in->pending);
    int64_t p = 0;
    int moved = 0, any = 0;
    ray_err_t err = RAY_OK;
    for (; !no && err == RAY_OK && p < in->n; p++) {
        char staged[PATH_ROOM], day[PATH_ROOM], dir[PATH_ROOM];
        no = join(staged, staging, in->dirs[p]);
        if (!no) no = join(day, in->root, in->dirs[p]);
        if (!no) no = join(dir, day, in->name);
        if (!no) err = move_in(values, staged, day, dir, &moved);
        any |= moved;
    }
    if (!no && err == RAY_OK) return put_file(in->root, record, in->record);
    if (!any) { /* what was there is still whole */
        char path[PATH_ROOM];
        ray_t *undo = in->old.data ? put_file(in->root, record, in->old) : join(path, in->root, record);
        if (!undo && !in->old.data) remove(path);
        if (undo) ray_error_free(undo);
    }
    return no ? no : ray_error(ray_err_code_str(err), "the partition %s cannot be moved in", in->dirs[p - 1]);
}

#define LOCK ".zuray.lock"

ray_t *zuray_lock_store(const char *root, ray_fd_t *fd)
{
    char path[PATH_ROOM];
    *fd = RAY_FD_INVALID;
    ray_t *no = join(path, root, LOCK);
    if (no) return no;
    int is_new = !is_there(root);
    ray_err_t err = ray_mkdir_p(root);
    if (err != RAY_OK) return fail(err, "the directory cannot be created");
    if (is_new) flush_new_dir(root);
    ray_fd_t file = ray_file_open(path, RAY_OPEN_READ | RAY_OPEN_WRITE | RAY_OPEN_CREATE);
    if (file == RAY_FD_INVALID) return ray_error("io", "the directory cannot be written");
    /* zuray_store_busy() has it for an instant, in a process that opens the table. */
    err = ray_file_trylock_ex(file);
    for (int tries = 0; err != RAY_OK && tries < 100; tries++) {
        wait_a_little();
        err = ray_file_trylock_ex(file);
    }
    if (err != RAY_OK) {
        ray_file_close(file);
        return ray_error("locked", "another process is writing to the store");
    }
    *fd = file;
    return NULL;
}

void zuray_unlock_store(ray_fd_t fd)
{
    ray_file_unlock(fd);
    ray_file_close(fd);
}

int zuray_store_busy(const char *root)
{
    char path[PATH_ROOM];
    ray_t *no = join(path, root, LOCK);
    if (no) { ray_error_free(no); return 0; }
    ray_fd_t fd = ray_file_open(path, RAY_OPEN_READ);
    if (fd == RAY_FD_INVALID) return 0;
    int busy = ray_file_trylock_ex(fd) != RAY_OK;
    if (!busy) ray_file_unlock(fd);
    ray_file_close(fd);
    return busy;
}

ray_t *zuray_write_parted(const zuray_partition_job *in)
{
    char staging[PATH_ROOM], record[PATH_ROOM], path[PATH_ROOM], dir[PATH_ROOM];
    ray_t *no = join(staging, in->root, ".zuray.tmp");
    if (no) return no;
    if (snprintf(record, sizeof record, ZURAY_RECORD "-%s", in->name) >= PATH_ROOM)
        return ray_error("range", "the table's name is too long");
    no = join(path, in->root, record);
    if (no) return no;

    int64_t *rows = NULL, *ends = NULL;
    ray_t *values = NULL;
    if (!file_is(path, in->old)) no = ray_error("changed", "another process has written to the store");
    for (int64_t p = 0; !no && !in->replace && p < in->n; p++) {
        char day[PATH_ROOM];
        no = join(day, in->root, in->dirs[p]);
        if (!no) no = join(dir, day, in->name);
        if (!no && ray_splay_has_schema(dir)) no = ray_error("exists", "%s", in->dirs[p]);
    }
    if (!no) {
        ray_splay_remove_tree(staging); /* of a process that was killed */
        if (ray_mkdir(staging) != RAY_OK) no = ray_error("io", "the directory cannot be written");
    }
    if (!no) {
        rows = ray_alloc_raw((size_t)(ray_table_nrows(in->table) + 1) * sizeof *rows);
        ends = ray_calloc_raw((size_t)(in->n + 1) * sizeof *ends);
        no = rows && ends ? rows_by_day(in, rows, ends) : no_memory();
    }
    if (!no) {
        values = without_key(in);
        if (RAY_IS_ERR(values)) { no = values; values = NULL; }
    }
    if (!no) no = write_symbols(values, in->root);
    if (!no) {
        /* One flush for all files where the system has one, or each its own. */
        int tree = ray_file_sync_tree_begin(staging);
        no = stage(in, values, staging, rows, ends, tree == RAY_SYNC_TREE_NONE);
        if (no) ray_file_sync_tree_abort(tree);
        else if (tree != RAY_SYNC_TREE_NONE && !ray_file_sync_tree_end(tree))
            no = ray_error("io", "the files cannot be written");
    }
    if (!no) {
        if (in->hold) in->hold(1);
        no = ray_interrupted() ? ray_error("cancel", NULL) : publish(in, values, staging, record);
        if (in->hold) in->hold(0);
    }
    if (values) ray_release(values);
    ray_free_raw(rows);
    ray_free_raw(ends);
    ray_splay_remove_tree(staging);
    return no;
}
