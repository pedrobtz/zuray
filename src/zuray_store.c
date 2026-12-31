#include "zuray_store.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "core/platform.h"
#include "lang/internal.h"
#include "ops/internal.h"
#include "store/col.h"
#include "store/fileio.h"
#include "store/part.h"
#include "store/splay.h"
#include "table/domain.h"
#include "table/sym.h"
#include "table/table.h"
#include "vec/str.h"

#define PATH_ROOM 1024 /* the engine's own limit */
#define HEAD 32        /* bytes before a column's values */
#define BLOCK (1 << 20) /* values between two looks for an interrupt */

static ray_t *fail(ray_err_t err, const char *what)
{
    return ray_error(ray_err_code_str(err), "%s", what);
}

static ray_t *no_memory(void) { return ray_error("oom", NULL); }

/* `a/b`, or an error. */
static ray_t *join(char *out, const char *a, const char *b)
{
    int n = snprintf(out, PATH_ROOM, "%s/%s", a, b);
    return n > 0 && n < PATH_ROOM ? NULL : ray_error("range", "the path is too long: %.80s...", a);
}

static int is_there(const char *path)
{
    struct stat st;
    return stat(path, &st) == 0;
}

/* ---- checking files ----------------------------------------------------- */

/* A mapped file, and what messages call it. */
typedef struct {
    const char *label;
    const uint8_t *map;
    size_t size;
} file;

/* The first bytes of a column file, as the engine's blocks have them. */
typedef struct {
    uint32_t mark;       /* another form of file, or an index at the end */
    uint8_t unused[12];
    uint8_t mmod;
    uint8_t order;       /* the generation of the format */
    int8_t type;
    uint8_t attrs;
    uint32_t rc;
    int64_t len;
} head;
_Static_assert(sizeof(head) == HEAD, "a column file's header");

#define MARK(a, b, c, d) \
    ((uint32_t)(a) | (uint32_t)(b) << 8 | (uint32_t)(c) << 16 | (uint32_t)(d) << 24)
#define MARK_ENCODED MARK('X', 'E', 'N', 'C')

/* A file of values in values, which the engine reads with another reader. */
static int is_nested(uint32_t mark)
{
    return mark == MARK('S', 'T', 'R', 'L') || mark == MARK('S', 'T', 'R', 'V') ||
           mark == MARK('L', 'S', 'T', 'G') || mark == MARK('T', 'T', 'B', 'L');
}

static ray_t *damaged(const file *f, const char *what)
{
    return ray_error("corrupt", "%s %s", f->label, what);
}

static int is_stored_type(int8_t type)
{
    switch (type) {
    case RAY_BOOL: case RAY_U8: case RAY_I16: case RAY_I32: case RAY_I64: case RAY_F32:
    case RAY_F64: case RAY_DATE: case RAY_TIME: case RAY_TIMESTAMP: case RAY_TIMESPAN:
    case RAY_GUID: case RAY_SYM: case RAY_STR: return 1;
    default: return 0;
    }
}

/* The header, and that the file has all its values. */
static ray_t *check_head(const file *f, head *h)
{
    if (f->size < HEAD) return damaged(f, "is cut short");
    memcpy(h, f->map, HEAD);
    if (is_nested(h->mark)) return ray_error("nyi", "%s holds lists, which zuray does not read", f->label);
    if (h->mark == MARK_ENCODED || h->order == 2)
        return ray_error("nyi", "%s is compressed, which zuray does not read", f->label);
    if (h->order != 0)
        return ray_error("version", "%s has version %d of the format, which this zuray does not know",
                         f->label, h->order);
    if (!is_stored_type(h->type))
        return ray_error("corrupt", "%s has a type that is not known, %d", f->label, h->type);
    size_t width = ray_sym_elem_size(h->type, h->attrs);
    if (h->len < 0 || (uint64_t)h->len > (f->size - HEAD) / width)
        return damaged(f, "is cut short");
    return NULL;
}

/* The bytes that the text of a STR column is in. */
static ray_t *text_pool(const file *f, const head *h, const char **pool, size_t *len)
{
    size_t at = HEAD + (size_t)h->len * sizeof(ray_str_t);
    if (f->size - at < HEAD) return damaged(f, "is cut short");
    head p;
    memcpy(&p, f->map + at, HEAD);
    if (p.len < 0 || (uint64_t)p.len > f->size - at - HEAD) return damaged(f, "is cut short");
    *pool = (const char *)f->map + at + HEAD;
    *len = (size_t)p.len;
    return NULL;
}

/* Every text lies in the pool. */
static ray_t *check_text(const file *f, const head *h)
{
    const char *pool;
    size_t len;
    ray_t *err = text_pool(f, h, &pool, &len);
    const ray_str_t *cells = (const ray_str_t *)(f->map + HEAD);
    for (int64_t i = 0; !err && i < h->len; i++) {
        const ray_str_t *s = cells + i;
        if (!ray_str_is_inline(s) && (s->pool_off > len || s->len > len - s->pool_off))
            err = damaged(f, "has text outside the file");
        else if (i % BLOCK == 0 && ray_interrupted())
            err = ray_error("cancel", NULL);
    }
    return err;
}

/* The largest of `n` numbers of `width` bytes. */
static uint64_t largest(const uint8_t *at, size_t width, int64_t n)
{
    uint64_t top = 0;
#define TOP(type) do { \
        const type *v = (const type *)at; \
        type t = 0; \
        for (int64_t i = 0; i < n; i++) t = v[i] > t ? v[i] : t; \
        top = t; \
    } while (0)
    switch (width) {
    case 1: TOP(uint8_t); break;
    case 2: TOP(uint16_t); break;
    case 4: TOP(uint32_t); break;
    default: TOP(uint64_t); break;
    }
#undef TOP
    return top;
}

/* No value of `n` in the file is `end` or more. */
static ray_t *check_below(const file *f, const head *h, uint64_t end, const char *what)
{
    size_t width = ray_sym_elem_size(h->type, h->attrs);
    for (int64_t done = 0; done < h->len; done += BLOCK) {
        int64_t n = h->len - done < BLOCK ? h->len - done : BLOCK;
        if (largest(f->map + HEAD + (size_t)done * width, width, n) >= end) return damaged(f, what);
        if (ray_interrupted()) return ray_error("cancel", NULL);
    }
    return NULL;
}

/* Whether one of `n` values is the engine's null. Other types have none of their own. */
static int has_null(int8_t type, const uint8_t *at, int64_t n)
{
    int found = 0;
#define FIND(type, null) do { \
        const type *v = (const type *)at; \
        for (int64_t i = 0; i < n; i++) found |= null; \
    } while (0)
    switch (type) {
    case RAY_I16: FIND(int16_t, v[i] == NULL_I16); break;
    case RAY_I32: case RAY_DATE: case RAY_TIME: FIND(int32_t, v[i] == NULL_I32); break;
    case RAY_I64: case RAY_TIMESTAMP: case RAY_TIMESPAN: FIND(int64_t, v[i] == NULL_I64); break;
    case RAY_F32: FIND(float, v[i] != v[i]); break;
    case RAY_F64: FIND(double, v[i] != v[i]); break;
    default: break;
    }
#undef FIND
    return found;
}

/* A column has a mark that it has nulls, and the engine takes its word for it: without the
 * mark a null is a number. */
static ray_t *check_mark(const file *f, const head *h)
{
    if (h->attrs & RAY_ATTR_HAS_NULLS) return NULL;
    size_t width = ray_sym_elem_size(h->type, h->attrs);
    for (int64_t done = 0; done < h->len; done += BLOCK) {
        int64_t n = h->len - done < BLOCK ? h->len - done : BLOCK;
        if (has_null(h->type, f->map + HEAD + (size_t)done * width, n))
            return damaged(f, "has a missing value, and says that it has none");
        if (ray_interrupted()) return ray_error("cancel", NULL);
    }
    return NULL;
}

/* Map a file; the caller unmaps it. */
static ray_t *open_file(const char *path, const char *label, file *f)
{
    *f = (file){.label = label};
    struct stat st;
    if (stat(path, &st) != 0)
        return errno == ENOENT ? ray_error("io", "%s is missing", label)
                               : ray_error("io", "%s cannot be read", label);
    if (!S_ISREG(st.st_mode)) return ray_error("io", "%s is not a file", label);
    if (st.st_size == 0) return ray_error("corrupt", "%s is empty", label);
    f->map = ray_vm_map_file(path, &f->size);
    return f->map ? NULL : ray_error("io", "%s cannot be read", label);
}

static void close_file(file *f)
{
    if (f->map) ray_vm_unmap_file((void *)f->map, f->size);
    f->map = NULL;
}

/* A symbol file: MARK_SYMBOLS, the number of texts in 8 bytes, and for each text its
 * length in 4 bytes and itself. The engine checks each of them, but takes memory for
 * as many as the file claims first. */
#define MARK_SYMBOLS MARK('S', 'T', 'R', 'L')
#define MARK_SMALL_SYMBOLS MARK('S', 'T', 'R', 'Z')

static ray_t *read_symbols(const char *path, const char *label, ray_sym_domain_t **dom)
{
    file f;
    ray_t *err = open_file(path, label, &f);
    uint32_t mark = 0;
    uint64_t count = 0;
    if (!err && f.size < 12) err = damaged(&f, "is cut short");
    if (!err) {
        memcpy(&mark, f.map, 4);
        memcpy(&count, f.map + 4, 8);
        if (mark == MARK_SMALL_SYMBOLS)
            err = ray_error("nyi", "%s is compressed, which zuray does not read", label);
        else if (mark != MARK_SYMBOLS)
            err = damaged(&f, "is damaged");
        else if (count > (f.size - 12) / 4)
            err = damaged(&f, "is cut short");
    }
    close_file(&f);
    if (err) return err;
    *dom = ray_sym_domain_open(path);
    return *dom ? NULL : damaged(&f, "is damaged");
}

/* ---- checking a table --------------------------------------------------- */

typedef struct {
    const char *dir;       /* its files */
    const char *part;      /* what messages call it, or "" */
    ray_sym_domain_t *dom; /* its symbol file, or NULL */
    int deep;
} source;

/* A column's own symbol file, which upstream can write, in place of the table's. */
static ray_t *own_symbols(const source *in, const char *name, size_t len, const char *label,
                          ray_sym_domain_t **own)
{
    char path[PATH_ROOM + 80];
    *own = NULL;
    if (!ray_splay_col_sym_path(path, sizeof path, in->dir, name, len)) return NULL;
    if (!is_there(path)) return NULL;
    if (in->part[0]) return ray_error("nyi", "%s has a symbol file of its own", label);
    char whose[360];
    snprintf(whose, sizeof whose, "the symbol file of %s", label);
    return read_symbols(path, whose, own);
}

/* Check the file of the column `name`. All columns have `rows`, or -1. */
static ray_t *check_column(const source *in, const char *name, size_t len, int64_t *rows)
{
    char path[PATH_ROOM], link[PATH_ROOM], text[256], label[320];
    if (len >= sizeof text) return ray_error("corrupt", "a column has a name of %zu bytes", len);
    memcpy(text, name, len);
    text[len] = '\0';
    snprintf(label, sizeof label, "%scolumn `%.120s`", in->part, text);
    ray_t *err = join(path, in->dir, text);
    if (err) return err;
    if (snprintf(link, sizeof link, "%s.link", path) < PATH_ROOM && is_there(link))
        return ray_error("nyi", "%s links to another table, which zuray does not read", label);

    file f;
    head h = {0};
    ray_sym_domain_t *own = NULL;
    err = open_file(path, label, &f);
    if (!err) err = check_head(&f, &h);
    if (!err && *rows >= 0 && h.len != *rows)
        err = ray_error("corrupt", "%s has %lld values for %lld rows", label, (long long)h.len,
                        (long long)*rows);
    if (!err) *rows = h.len;
    if (!err && h.type == RAY_SYM) {
        err = own_symbols(in, text, len, label, &own);
        ray_sym_domain_t *dom = own ? own : in->dom;
        if (!err && !dom) err = ray_error("io", "the symbol file of %s is missing", label);
        if (!err && in->deep)
            err = check_below(&f, &h, (uint64_t)ray_sym_domain_count(dom),
                              "has symbols that the symbol file does not have");
    }
    if (!err && h.type == RAY_BOOL && in->deep)
        err = check_below(&f, &h, 2, "has a logical value that is neither true nor false");
    if (!err && in->deep) err = check_mark(&f, &h);
    /* Without the mark that each text's hash is there, the engine reads all of it. */
    if (!err && h.type == RAY_STR) {
        const char *pool;
        size_t room;
        int all = in->deep || h.rc != MARK('H', 'A', 'S', 'H');
        err = all ? check_text(&f, &h) : text_pool(&f, &h, &pool, &room);
    }
    if (own) ray_sym_domain_release(own);
    close_file(&f);
    return err;
}

static int is_plain_name(const char *s, size_t n)
{
    return n > 0 && s[0] != '.' && !memchr(s, '/', n) && !memchr(s, '\\', n) && !memchr(s, 0, n);
}

/* Check all files of a table, and then have the engine map them. */
static ray_t *open_table(const source *in)
{
    char path[PATH_ROOM], label[64];
    snprintf(label, sizeof label, "%sthe list of columns", in->part);
    ray_t *err = join(path, in->dir, ".d");
    if (err) return err;
    file f;
    head h = {0};
    err = open_file(path, label, &f);
    if (!err) err = check_head(&f, &h);
    if (!err && h.type != RAY_STR) err = damaged(&f, "is damaged");
    if (!err) err = check_text(&f, &h);
    const char *pool = NULL;
    size_t len;
    if (!err) err = text_pool(&f, &h, &pool, &len);
    int64_t rows = -1;
    for (int64_t i = 0; !err && i < h.len; i++) {
        const ray_str_t *s = (const ray_str_t *)(f.map + HEAD) + i;
        const char *name = ray_str_t_ptr(s, pool);
        if (!is_plain_name(name, s->len)) err = damaged(&f, "is damaged");
        if (!err) err = check_column(in, name, s->len, &rows);
    }
    int64_t columns = h.len;
    close_file(&f);
    if (err) return err;

    ray_t *t = ray_read_splayed_dom(in->dir, in->dom);
    if (!t) return no_memory();
    if (RAY_IS_ERR(t)) return t;
    /* It has read the files once more, and they can be others by now. */
    if (ray_table_ncols(t) != columns || (columns && ray_table_nrows(t) != rows)) {
        ray_release(t);
        return ray_error("changed", "the files changed while they were opened");
    }
    return t;
}

/* The symbol file of a store, or none. */
static ray_t *open_symbols(const char *root, ray_sym_domain_t **dom)
{
    char path[PATH_ROOM];
    *dom = NULL;
    ray_t *err = join(path, root, ".sym");
    return err || !is_there(path) ? err : read_symbols(path, "the symbol file", dom);
}

/* What is over in no time when another process is at the same file. */
static void wait_a_little(void)
{
    struct timespec wait = {0, 10000000};
    nanosleep(&wait, NULL);
}

ray_t *zuray_store_dir(const char *dir, char *out, size_t room)
{
    ray_err_t err = ray_splay_resolve_dir(dir, out, room);
#if defined(_WIN32)
    /* It cannot be opened there just while another one takes its place. */
    for (int tries = 0; err == RAY_ERR_IO && tries < 100; tries++) {
        wait_a_little();
        err = ray_splay_resolve_dir(dir, out, room);
    }
#endif
    return err == RAY_OK ? NULL : fail(err, "`.current` does not name a table");
}

ray_t *zuray_open_splayed(const char *dir, const char *files, int deep)
{
    source in = {.dir = files, .part = "", .deep = deep};
    ray_t *t = open_symbols(dir, &in.dom);
    if (!t) t = open_table(&in);
    if (in.dom) ray_sym_domain_release(in.dom);
    char now[PATH_ROOM];
    ray_t *err = zuray_store_dir(dir, now, sizeof now);
    int changed = !err && strcmp(now, files) != 0;
    if (err) ray_error_free(err);
    if (changed) {
        if (RAY_IS_ERR(t)) ray_error_free(t); else ray_release(t);
        t = ray_error("changed", "the table was replaced while it was opened");
    }
    return t;
}

/* ---- a table in parts --------------------------------------------------- */

/* A block of `n` references, all NULL. */
static ray_t *new_parts(int8_t type, int64_t n)
{
    ray_t *v = ray_alloc((size_t)n * sizeof(ray_t *));
    if (!v || RAY_IS_ERR(v)) return v ? v : no_memory();
    v->type = type;
    v->len = n;
    v->attrs = 0;
    memset(v->aux, 0, sizeof v->aux);
    memset(ray_data(v), 0, (size_t)n * sizeof(ray_t *));
    return v;
}

/* The column of the keys: each once, with its number of rows. */
static ray_t *key_column(ray_t *keys, ray_t *const *parts, int64_t n)
{
    ray_t *rows = ray_vec_new(RAY_I64, n);
    if (!rows || RAY_IS_ERR(rows)) return rows ? rows : no_memory();
    for (int64_t p = 0; p < n; p++) ((int64_t *)ray_data(rows))[p] = ray_table_nrows(parts[p]);
    rows->len = n;
    ray_t *v = new_parts(RAY_MAPCOMMON, 2);
    if (!RAY_IS_ERR(v)) {
        v->attrs = RAY_MC_DATE;
        ray_t **at = ray_data(v);
        at[0] = keys;
        ray_retain(keys);
        at[1] = rows;
        ray_retain(rows);
    }
    ray_release(rows);
    return v;
}

/* Column `c` of every part. One that a part does not have is null there: upstream
 * leaves the last columns out of partitions from before they were added. */
static ray_t *parted_column(ray_t *const *parts, int64_t n, int64_t c, int8_t type,
                            ray_sym_domain_t *dom)
{
    ray_t *v = new_parts((int8_t)(RAY_PARTED_BASE + type), n);
    if (RAY_IS_ERR(v)) return v;
    ray_t **at = ray_data(v);
    for (int64_t p = 0; p < n; p++) {
        ray_t *part = c < ray_table_ncols(parts[p]) ? ray_table_col_idx(parts[p], c) : NULL;
        if (part && !RAY_IS_ERR(part)) ray_retain(part);
        else if (!part) part = ray_null_fill(type, ray_table_nrows(parts[p]), dom);
        if (!part || RAY_IS_ERR(part)) {
            ray_release(v);
            return part ? part : no_memory();
        }
        at[p] = part;
        if (type == RAY_SYM && ray_sym_vec_domain(part) != ray_sym_vec_domain(at[0])) {
            ray_release(v);
            return ray_error("changed", "the symbol file was replaced while the table was opened");
        }
    }
    return v;
}

/* All parts have the columns of the widest one, in its order. */
static ray_t *check_parts(const zuray_parted *in, ray_t *const *parts, ray_t *widest)
{
    for (int64_t p = 0; p < in->n; p++)
        for (int64_t c = 0; c < ray_table_ncols(parts[p]); c++)
            if (ray_table_col_name(parts[p], c) != ray_table_col_name(widest, c) ||
                zuray_column_type(parts[p], c) != zuray_column_type(widest, c))
                return ray_error("corrupt", "%s: column %lld is not that of the other partitions",
                                 in->dirs[p], (long long)c + 1);
    return NULL;
}

/* The table over the open parts. */
static ray_t *joined_parts(const zuray_parted *in, ray_t *const *parts, ray_sym_domain_t *dom)
{
    ray_t *widest = parts[0];
    for (int64_t p = 1; p < in->n; p++)
        if (ray_table_ncols(parts[p]) > ray_table_ncols(widest)) widest = parts[p];
    ray_t *err = check_parts(in, parts, widest);
    if (err) return err;
    int64_t columns = ray_table_ncols(widest);
    int64_t key = ray_sym_intern(in->key, strlen(in->key));
    int64_t place = in->place < columns ? in->place : columns;
    ray_t *t = key < 0 ? NULL : ray_table_new(columns + 1);
    for (int64_t c = 0; t && !RAY_IS_ERR(t) && c <= columns; c++) {
        int64_t from = c - (c > place), name = c == place ? key : ray_table_col_name(widest, from);
        ray_t *v;
        if (c != place && name == key)
            v = ray_error("corrupt", "a column has the name of the partitions' key, `%.80s`", in->key);
        else if (c == place)
            v = key_column(in->keys, parts, in->n);
        else
            v = parted_column(parts, in->n, from, zuray_column_type(widest, from), dom);
        if (RAY_IS_ERR(v)) {
            ray_release(t);
            return v;
        }
        t = ray_table_add_col(t, name, v); /* takes t, retains v */
        ray_release(v);
    }
    return t ? t : no_memory();
}

ray_t *zuray_open_parted(const zuray_parted *in)
{
    if (in->n < 1) return ray_error("io", "the table has no partitions");
    ray_sym_domain_t *dom;
    ray_t *t = open_symbols(in->root, &dom);
    if (t) return t;
    ray_t **parts = ray_calloc_raw((size_t)in->n * sizeof *parts);
    if (!parts) t = no_memory();
    for (int64_t p = 0; !t && p < in->n; p++) {
        char at[PATH_ROOM], dir[PATH_ROOM], files[PATH_ROOM], label[32];
        snprintf(label, sizeof label, "%s: ", in->dirs[p]);
        if (ray_interrupted()) t = ray_error("cancel", NULL);
        if (!t) t = join(at, in->root, in->dirs[p]);
        if (!t) t = join(dir, at, in->table);
        if (!t) t = zuray_store_dir(dir, files, sizeof files);
        if (t) break;
        ray_t *part = open_table(&(source){.dir = files, .part = label, .dom = dom, .deep = in->deep});
        if (RAY_IS_ERR(part)) t = part; else parts[p] = part;
    }
    if (!t) t = joined_parts(in, parts, dom);
    for (int64_t p = 0; parts && p < in->n; p++)
        if (parts[p]) ray_release(parts[p]);
    ray_free_raw(parts);
    if (dom) ray_sym_domain_release(dom);
    return t;
}

int8_t zuray_column_type(ray_t *table, int64_t column)
{
    ray_col_meta_t m;
    if (!ray_table_col_meta_idx(table, column, &m)) return RAY_LIST;
    if (RAY_IS_PARTED(m.type)) return (int8_t)RAY_PARTED_BASETYPE(m.type);
    if (m.type != RAY_MAPCOMMON) return m.type;
    ray_t *keys = ray_table_col_idx(table, column);
    return ((ray_t **)ray_data(keys))[0]->type;
}

ray_t *zuray_flat_table(ray_t *table)
{
    for (int64_t c = 0; c < ray_table_ncols(table); c++) {
        ray_col_meta_t m;
        if (ray_table_col_meta_idx(table, c, &m) && (RAY_IS_PARTED(m.type) || m.type == RAY_MAPCOMMON)) {
            ray_t *t = exec_flatten_parted_table(table);
            return t ? t : no_memory();
        }
    }
    ray_retain(table);
    return table;
}

ray_t *zuray_flat_column(ray_t *table, int64_t column)
{
    ray_t *v = ray_table_col_idx(table, column);
    if (!v) return ray_error("range", "the table has no column %lld", (long long)column + 1);
    if (RAY_IS_ERR(v)) return v;
    if (!RAY_IS_PARTED(v->type) && v->type != RAY_MAPCOMMON) {
        ray_retain(v);
        return v;
    }
    ray_t *one = ray_table_new(1);
    if (one && !RAY_IS_ERR(one)) one = ray_table_add_col(one, ray_table_col_name(table, column), v);
    if (!one || RAY_IS_ERR(one)) return one ? one : no_memory();
    ray_t *flat = zuray_flat_table(one);
    ray_release(one);
    if (RAY_IS_ERR(flat)) return flat;
    v = ray_table_col_idx(flat, 0);
    if (v && !RAY_IS_ERR(v)) ray_retain(v);
    ray_release(flat);
    return v ? v : no_memory();
}

/* ---- writing ------------------------------------------------------------ */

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
static ray_t *check_written(const source *in)
{
    ray_t *t = open_table(in);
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
        source in = {.dir = w.dir, .part = "", .deep = 1};
        no = open_symbols(dir, &in.dom);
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
    return check_written(&(source){.dir = dir, .part = label, .dom = dom, .deep = 1});
}

/* Write the rows of every partition. */
static ray_t *stage(const zuray_partition_job *in, ray_t *values, const char *staging, int64_t *rows,
                    const int64_t *ends, bool durable)
{
    ray_sym_domain_t *dom;
    ray_t *no = open_symbols(in->root, &dom);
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
