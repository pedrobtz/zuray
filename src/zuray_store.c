#include "zuray_store_files.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#include "core/platform.h"
#include "lang/internal.h"
#include "ops/internal.h"
#include "store/col.h"
#include "store/part.h"
#include "store/splay.h"
#include "table/domain.h"
#include "table/sym.h"
#include "table/table.h"
#include "vec/str.h"

#define HEAD 32 /* bytes before a column's values */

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

static ray_t *check_symbols(const file *f)
{
    uint32_t mark;
    uint64_t count;
    if (f->size < 12) return damaged(f, "is cut short");
    memcpy(&mark, f->map, 4);
    memcpy(&count, f->map + 4, 8);
    if (mark == MARK_SMALL_SYMBOLS)
        return ray_error("nyi", "%s is compressed, which zuray does not read", f->label);
    if (mark != MARK_SYMBOLS) return damaged(f, "is damaged");
    return count > (f->size - 12) / 4 ? damaged(f, "is cut short") : NULL;
}

static ray_t *read_symbols(const char *path, const char *label, ray_sym_domain_t **dom)
{
    file f;
    size_t before = 0;
    for (;;) {
        ray_t *err = open_file(path, label, &f);
        if (!err) err = check_symbols(&f);
        close_file(&f);
        if (!err) break;
        /* Another process may have added texts, and then their number, after the size was
         * read. So look again for as long as the size changes. */
        if (f.size == before) return err;
        before = f.size;
        ray_error_free(err);
    }
    *dom = ray_sym_domain_open(path);
    return *dom ? NULL : damaged(&f, "is damaged");
}

/* ---- checking a table --------------------------------------------------- */

/* A column's own symbol file, which upstream can write, in place of the table's. */
static ray_t *own_symbols(const zuray_source *in, const char *name, size_t len, const char *label,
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
static ray_t *check_column(const zuray_source *in, const char *name, size_t len, int64_t *rows)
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
ray_t *zuray_open_table(const zuray_source *in)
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

ray_t *zuray_open_symbols(const char *root, ray_sym_domain_t **dom)
{
    char path[PATH_ROOM];
    *dom = NULL;
    ray_t *err = join(path, root, ".sym");
    return err || !is_there(path) ? err : read_symbols(path, "the symbol file", dom);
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
    zuray_source in = {.dir = files, .part = "", .deep = deep};
    ray_t *t = zuray_open_symbols(dir, &in.dom);
    if (!t) t = zuray_open_table(&in);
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
    ray_t *t = zuray_open_symbols(in->root, &dom);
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
        ray_t *part = zuray_open_table(&(zuray_source){.dir = files, .part = label, .dom = dom, .deep = in->deep});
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
