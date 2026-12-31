/* Fuzzing the opening of a store, from libFuzzer:
 *
 *   make -C src -f ../tests/c/Makefile FLAVOUR=fuzz fuzz CC=<a clang with libFuzzer>
 *   tests/c/build/fuzz/fuzz_store tests/c/seeds
 *
 * With -DZT_REPLAY it is a program that goes through the seeds and some more inputs,
 * for the systems and builds without libFuzzer. `make check` runs that.
 *
 * An input is no store. It is a list of changes to one of three valid stores: a
 * splayed and a partitioned table with a column of every type, and a splayed table
 * that has replaced another. This program writes them when it starts. So nearly every
 * input is a store that is damaged in a few places, and gets past the first check.
 *
 * What is wrong is more than a crash:
 *   - a store without a change is refused;
 *   - an accepted table has a column that is not as long as the others, a symbol that
 *     is not in the symbol file, or a logical that is not 0 or 1;
 *   - a column whose own file was not changed has other values than were written;
 *   - a query over the table loses or gains rows.
 * Every value is read, for AddressSanitizer to see where it points. */
#include "zuray_host.h" /* first, as the Makefile has it */

#include <rayforce.h>
#undef abort

#include <dirent.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "core/pool.h"
#include "lang/env.h"
#include "store/splay.h"
#include "table/domain.h"
#include "table/sym.h"
#include "table/table.h"
#include "zuray_convert.h"
#include "zuray_store.h"

int LLVMFuzzerInitialize(int *argc, char ***argv);
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

/* stderr is the engine's here. */
static void report(const char *fmt, ...) ZURAY_PRINTF(1, 2);
static void report(const char *fmt, ...)
{
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    if (n > (int)sizeof buf - 1) n = (int)sizeof buf - 1;
    if (n > 0 && write(2, buf, (size_t)n) != n) _exit(3);
}

#define NEED(cond) \
    do { if (!(cond)) { report("line %d: %s\n", __LINE__, #cond); abort(); } } while (0)

#define PARTS 3
#define COLUMNS 16
#define FILES 80
#define PATH 600

typedef struct {
    char path[PATH];
    char column[16]; /* whose values it has, or "" */
    int part;
    uint8_t *data;   /* as it was written; NULL: a file that is not there */
    size_t size;
    uint8_t *now;    /* as this input has it; NULL: deleted */
    size_t now_size;
    int changed;     /* for the reader: more bytes at the end are no change */
    int touched;     /* and for the disk */
} file;

typedef struct {
    char dir[PATH];
    int parted;
    int n;
    file files[FILES];
    int64_t rows, columns;
    uint64_t digest[COLUMNS]; /* of a column's values */
    char names[COLUMNS][16];
} store;

#define STORES 3
static store stores[STORES];
static char home[PATH];
static const char *const days[PARTS] = {"2024.01.01", "2024.01.02", "2024.01.04"};

static void drop(ray_t *v)
{
    if (v && RAY_IS_ERR(v)) ray_error_free(v); else if (v) ray_release(v);
}

static ray_t *run(const char *text)
{
    ray_t *v = ray_eval_str(text);
    if (v && RAY_IS_ERR(v)) {
        const char *why = ray_err_msg(v);
        report("%.60s...: %s %s\n", text, ray_err_code(v), why ? why : "");
        abort();
    }
    return v;
}

/* ---- the values of a column --------------------------------------------- */

static uint64_t mix(uint64_t h, const void *data, size_t n)
{
    const uint8_t *p = data;
    for (size_t i = 0; i < n; i++) h = (h ^ p[i]) * UINT64_C(1099511628211);
    return h;
}

static uint64_t digest(ray_t *v)
{
    zuray_view w;
    NEED(zuray_view_of(v, &w));
    uint64_t h = mix(UINT64_C(14695981039346656037), &w.type, sizeof w.type);
    size_t n = (size_t)w.n;
    if (zuray_storage(w.type) == ZURAY_AS_TEXT) {
        zuray_text_out *out = calloc(n + 1, sizeof *out);
        char *guid = calloc(n + 1, ZURAY_GUID_TEXT);
        zuray_read_text(&w, 0, w.n, out, guid);
        for (size_t i = 0; i < n; i++)
            h = out[i].s ? mix(mix(h, &out[i].len, sizeof out[i].len), out[i].s, out[i].len)
                         : mix(h, "null", 4);
        free(out);
        free(guid);
    } else {
        double *out = calloc(n + 1, sizeof *out);
        ray_t *err = zuray_read(&w, out, -1, -1);
        NEED(!err);
        int wide = zuray_storage(w.type) == ZURAY_AS_DOUBLE || zuray_storage(w.type) == ZURAY_AS_INT64;
        h = mix(h, out, n * (wide ? 8 : 4));
        free(out);
    }
    return h;
}

/* ---- the valid stores --------------------------------------------------- */

static void list_files(store *s, const char *dir, int part)
{
    DIR *d = opendir(dir);
    NEED(d);
    for (struct dirent *e; (e = readdir(d));) {
        const char *name = e->d_name;
        if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0 || strstr(name, "lock") ||
            strstr(name, ".lk"))
            continue;
        char path[PATH + 300];
        snprintf(path, sizeof path, "%s/%s", dir, name);
        struct stat st;
        NEED(stat(path, &st) == 0);
        if (S_ISDIR(st.st_mode)) {
            int p = part;
            for (int i = 0; i < PARTS; i++) if (strcmp(name, days[i]) == 0) p = i;
            list_files(s, path, p);
            continue;
        }
        NEED(s->n < FILES && strlen(path) < PATH && strlen(name) < sizeof s->files[0].column);
        file *f = s->files + s->n++;
        strcpy(f->path, path);
        f->part = part;
        if (name[0] != '.') strcpy(f->column, name);
        f->size = (size_t)st.st_size;
        f->data = malloc(f->size + 1);
        FILE *in = fopen(path, "rb");
        NEED(in && fread(f->data, 1, f->size, in) == f->size);
        fclose(in);
    }
    closedir(d);
}

/* A file that is not there, which an input can put there. */
static void add_absent(store *s, const char *name, const char *column)
{
    NEED(s->n < FILES);
    file *f = s->files + s->n++;
    snprintf(f->path, sizeof f->path, "%s/%s", s->dir, name);
    strcpy(f->column, column);
    f->part = -1;
}

static int by_path(const void *a, const void *b)
{
    return strcmp(((const file *)a)->path, ((const file *)b)->path);
}

static ray_t *open_store(const store *s)
{
    char files[1024];
    if (s->parted) {
        ray_t *keys = run("[2024.01.01 2024.01.02 2024.01.04]");
        ray_t *t = zuray_open_parted(&(zuray_parted){.root = s->dir, .table = "t", .n = PARTS,
            .dirs = days, .keys = keys, .key = "date", .place = 1, .deep = 1});
        ray_release(keys);
        return t;
    }
    ray_t *err = zuray_store_dir(s->dir, files, sizeof files);
    return err ? err : zuray_open_splayed(s->dir, files, 1);
}

static void describe(store *s)
{
    list_files(s, s->dir, -1);
    if (s == stores) {
        add_absent(s, ".s.sym", "s");
        add_absent(s, "s.link", "s");
        add_absent(s, ".current", "");
    }
    qsort(s->files, (size_t)s->n, sizeof *s->files, by_path);
    ray_t *t = open_store(s);
    if (t && RAY_IS_ERR(t)) report("%s\n", ray_err_msg(t));
    NEED(t && !RAY_IS_ERR(t));
    s->rows = ray_table_nrows(t);
    s->columns = ray_table_ncols(t);
    NEED(s->columns <= COLUMNS && s->rows > 0);
    for (int64_t c = 0; c < s->columns; c++) {
        ray_t *v = zuray_flat_column(t, c), *name = ray_sym_str(ray_table_col_name(t, c));
        s->digest[c] = digest(v);
        snprintf(s->names[c], sizeof s->names[c], "%.*s", (int)ray_str_len(name), ray_str_ptr(name));
        ray_release(v);
    }
    ray_release(t);
}

/* Remove what a run has left, for libFuzzer ends with _exit(). */
static void clean_up(void) { ray_splay_remove_tree(home); }

int LLVMFuzzerInitialize(int *argc, char ***argv)
{
    (void)argc;
    (void)argv;
    const char *tmp = access("/dev/shm", W_OK) == 0 ? "/dev/shm" : getenv("TMPDIR");
    if (!tmp) tmp = getenv("TEMP");
    snprintf(home, sizeof home, "%s/zuray_fuzz_%ld", tmp ? tmp : "/tmp", (long)getpid());
    NEED(ray_mkdir_p(home) == RAY_OK);
    NEED(ray_runtime_create(0, NULL));
    NEED(ray_pool_init_total(1) == RAY_OK);
    /* `i` carries an index, which its file then ends with. */
    ray_t *t = run(
        "(table [s date t b u h i j e f tm ts sp g]"
        " (list ['a 'b 'c 'a 'longer-than-twelve-bytes 'b 'a 'd]"
        "  [2024.01.01 2024.01.02 2024.01.04 2024.01.01 2024.01.02 2024.01.04 2024.01.01 2024.01.02]"
        "  [\"x\" \"\" \"longer than twelve bytes\" \"another of more than twelve\" \"y\""
        "   \"longer than twelve bytes\" \"z\" \"exactly 12 b\"]"
        "  [true false true true false false true false]"
        "  (as 'U8 [1 2 3 4 5 6 7 255])"
        "  (as 'I16 [1 -2 3 0N 5 6 7 32767])"
        "  (.idx.hash (as 'I32 [5 3 5 0N 1 2 3 2147483647]))"
        "  [1 2 3 0N 5 6 7 9223372036854775807]"
        "  (as 'F32 [1.5 2.5 0Nf 4.5 5.5 6.5 7.5 8.5])"
        "  [1.5 2.5 0Nf 4.5 5.5 6.5 7.5 8.5]"
        "  (as 'TIME [1 2 3 0N 5 6 7 8])"
        "  (as 'TIMESTAMP [1 2 3 0N 5 6 7 8])"
        "  (as 'TIMESPAN [1 2 3 0N 5 6 7 8])"
        "  (guid 8)))");
    NEED(t && t->type == RAY_TABLE);
    snprintf(stores[0].dir, PATH, "%s/splayed", home);
    snprintf(stores[1].dir, PATH, "%s/parted", home);
    stores[1].parted = 1;
    snprintf(stores[2].dir, PATH, "%s/again", home);
    for (int i = 0; i < 3; i++) {
        ray_t *no = zuray_write_splayed(t, stores[i ? 2 : 0].dir, i == 2, (zuray_bytes){0});
        NEED(!no);
    }
    static int32_t found[ZURAY_DAYS];
    int64_t n, bad;
    ray_t *err = zuray_store_days(t, 1, found, &n, &bad);
    NEED(!err && n == PARTS && bad == -1);
    ray_fd_t lock;
    NEED(!zuray_lock_store(stores[1].dir, &lock));
    err = zuray_write_parted(&(zuray_partition_job){.table = t, .column = 1, .root = stores[1].dir,
        .name = "t", .n = n, .dirs = days, .days = found, .pending = {"p", 1}, .record = {"r", 1}});
    NEED(!err);
    zuray_unlock_store(lock);
    ray_release(t);
    for (int i = 0; i < STORES; i++) {
        describe(stores + i);
        NEED(stores[i].rows == 8 && stores[i].columns == 14);
    }
    atexit(clean_up);
    return 0;
}

/* ---- the changes -------------------------------------------------------- */

typedef struct { const uint8_t *at, *end; } input;

static uint64_t take(input *in, int bytes)
{
    uint64_t v = 0;
    for (int i = 0; i < bytes; i++) v |= (uint64_t)(in->at < in->end ? *in->at++ : 0) << (8 * i);
    return v;
}

static void resize(file *f, size_t size)
{
    f->now = realloc(f->now, size + 1);
    NEED(f->now);
    if (size > f->now_size) memset(f->now + f->now_size, 0, size - f->now_size);
    f->now_size = size;
}

/* The next change of the input to one file. */
static void change(store *s, input *in)
{
    file *f = s->files + take(in, 1) % (unsigned)s->n;
    int what = (int)take(in, 1) % 8;
    if (!f->now && what != 6) return;
    size_t at = (size_t)take(in, 2) % (f->now_size + 1);
    switch (what) {
    case 0: /* some bytes */
        for (int n = (int)take(in, 1) % 32 + 1; n > 0 && at < f->now_size; n--)
            f->now[at++] = (uint8_t)take(in, 1);
        break;
    case 1: resize(f, at); break;
    case 2:
        free(f->now);
        f->now = NULL;
        f->now_size = 0;
        break;
    case 3: resize(f, f->now_size + at % 100 + 1); break;
    case 4: /* one bit */
        if (at < f->now_size) f->now[at] ^= (uint8_t)(1 << take(in, 1) % 8);
        break;
    case 5: { /* the number of values, by a little */
        uint64_t len;
        if (f->now_size < 32) break;
        memcpy(&len, f->now + 24, 8);
        len += (uint64_t)(int64_t)(int8_t)take(in, 1);
        memcpy(f->now + 24, &len, 8);
        break;
    }
    case 6: { /* another file */
        const file *g = s->files + take(in, 1) % (unsigned)s->n;
        if (!g->data) break;
        resize(f, g->size);
        memcpy(f->now, g->data, g->size);
        break;
    }
    default: /* eight bytes with a number near a power of two */
        if (f->now_size >= 8) {
            uint64_t v = (UINT64_C(1) << take(in, 1) % 64) + (uint64_t)(int64_t)(int8_t)take(in, 1);
            memcpy(f->now + at % (f->now_size - 7), &v, 8);
        }
    }
}

static void put(const file *f, const uint8_t *data, size_t size)
{
    /* A new file, for the engine knows an old one by its number. */
    unlink(f->path);
    if (!data) return;
    FILE *out = fopen(f->path, "wb");
    NEED(out && fwrite(data, 1, size, out) == size);
    NEED(fclose(out) == 0);
}

/* ---- what must hold ----------------------------------------------------- */

/* Whether the values of a column can be other ones than were written. */
static int is_changed(const store *s, const char *column)
{
    for (int i = 0; i < s->n; i++)
        if (s->files[i].changed && (!s->files[i].column[0] || strcmp(s->files[i].column, column) == 0))
            return 1;
    return 0;
}

/* A query that gives one number, which is an error or `want`. */
static void counts(const char *text, int64_t want)
{
    ray_t *v = ray_eval_str(text);
    if (v && !RAY_IS_ERR(v) && v->type == -RAY_I64) {
        if (v->i64 != want) report("%s: %lld for %lld\n", text, (long long)v->i64, (long long)want);
        NEED(v->i64 == want);
    }
    drop(v);
}

/* What the engine takes on trust: that a symbol's number is one of the symbol file's,
 * and a logical 0 or 1. */
static void check_values(ray_t *v)
{
    const uint8_t *at = ray_data(v);
    int64_t symbols = v->type == RAY_SYM ? ray_sym_domain_count(ray_sym_vec_domain(v)) : 0;
    for (int64_t i = 0; i < v->len; i++) {
        if (v->type == RAY_BOOL) NEED(at[i] < 2);
        if (v->type == RAY_SYM) {
            int64_t place = ray_read_sym(at, i, v->type, v->attrs);
            NEED(place >= 0 && place < symbols);
        }
    }
}

static void check_table(const store *s, ray_t *t)
{
    int64_t rows = ray_table_nrows(t);
    for (int64_t c = 0; c < ray_table_ncols(t); c++) {
        ray_t *v = zuray_flat_column(t, c);
        NEED(v && !RAY_IS_ERR(v) && v->len == rows);
        check_values(v);
        uint64_t h = digest(v);
        /* Without a change to the list of columns, they are where they were. */
        if (c < s->columns && !is_changed(s, s->names[c])) NEED(rows == s->rows && h == s->digest[c]);
        ray_release(v);
    }
    NEED(ray_env_set(ray_sym_intern("zt", 2), t) == RAY_OK);
    counts("(sum (at (select {n: (count s) from: zt by: s}) 'n))", rows);
    counts("(sum (at (select {n: (count s) from: zt by: t}) 'n))", rows);
    counts("(count (xasc zt ['s 't]))", rows);
    counts("(+ (count (select {from: zt where: (== s 'a)})) (count (select {from: zt where: (!= s 'a)})))", rows);
    counts("(count (left-join [t] zt (select {n: (count s) from: zt by: t})))", rows);
    drop(run("(set zt 0)"));
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    input in = {data, data + size};
    store *s = stores + take(&in, 1) % STORES;
    for (int i = 0; i < s->n; i++) {
        file *f = s->files + i;
        f->now = NULL;
        f->now_size = 0;
        if (!f->data) continue;
        resize(f, f->size);
        memcpy(f->now, f->data, f->size);
    }
    for (int i = 0; i < 12 && in.at < in.end; i++) change(s, &in);
    int any = 0;
    for (int i = 0; i < s->n; i++) {
        file *f = s->files + i;
        int prefix = f->data ? f->now && f->now_size >= f->size && memcmp(f->now, f->data, f->size) == 0
                             : !f->now;
        f->changed = !prefix;
        f->touched = !prefix || f->now_size != f->size;
        any |= f->touched;
        if (f->touched) put(f, f->now, f->now_size);
    }

    ray_t *t = open_store(s);
    NEED(t);
    if (RAY_IS_ERR(t)) {
        if (!any) report("%s\n", ray_err_msg(t));
        NEED(any);
        ray_error_free(t);
    } else {
        check_table(s, t);
        ray_release(t);
    }
    NEED(!zuray_fatal_message());
    for (zuray_text *text; (text = zuray_text_take());) free(text);
    for (int i = 0; i < s->n; i++) {
        file *f = s->files + i;
        if (f->touched) put(f, f->data, f->size);
        free(f->now);
    }
    return 0;
}

#ifdef ZT_REPLAY
#define MORE 1000

int main(int argc, char **argv)
{
    static uint8_t data[4096];
    LLVMFuzzerInitialize(&argc, &argv);
    for (int i = 1; i < argc; i++) {
        FILE *f = fopen(argv[i], "rb");
        if (!f) { report("no file %s\n", argv[i]); return 2; }
        size_t n = fread(data, 1, sizeof data, f);
        fclose(f);
        LLVMFuzzerTestOneInput(data, n);
    }
    uint64_t x = 1;
    for (int i = 0; i < MORE; i++) {
        size_t n = 0;
        do {
            x = x * UINT64_C(6364136223846793005) + UINT64_C(1442695040888963407);
            data[n++] = (uint8_t)(x >> 56);
        } while (n < 8 + (size_t)i % 32);
        LLVMFuzzerTestOneInput(data, n);
    }
    report("==> %d seeds and %d more damaged stores: no fault\n", argc - 1, MORE);
    return argc > 1 ? 0 : 2;
}
#endif
