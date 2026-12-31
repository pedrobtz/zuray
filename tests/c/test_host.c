/* Tests of the host side (src/zuray_host.c, src/zuray_net.c) and of the places
 * tools/patches changes, without R, and of a symbol file that another process adds to.
 *
 * One process per case (cases.h), because the fatal flag cannot be cleared. */
#include <rayforce.h>

#include "core/platform.h"
#include "core/pool.h"
#include "lang/syscmd.h"
#include "mem/heap.h"
#include "ops/hash.h"
#include "store/fileio.h"
#include "store/splay.h"
#include "table/domain.h"
#include "table/sym.h"

#include "cases.h"
#include "shim.h"
#include "zuray_store_files.h"

#include <inttypes.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <utime.h>
#if defined(_WIN32)
#include <windows.h>
#endif

/* Everything queued for one stream, or for both (-1), joined; the queue is
 * empty afterwards. The caller frees it. */
static char *taken(int stream, size_t *len)
{
    char *all = calloc(1, 1);
    *len = 0;
    for (zuray_text *t; (t = zuray_text_take()); free(t)) {
        if (stream >= 0 && t->is_stderr != stream) continue;
        all = realloc(all, *len + t->len + 1);
        if (!all) exit(3);
        memcpy(all + *len, t->text, t->len);
        *len += t->len;
        all[*len] = '\0';
    }
    return all;
}

static int took(int stream, const char *want, size_t want_len)
{
    size_t len;
    char *got = taken(stream, &len);
    int same = len == want_len && memcmp(got, want, len) == 0;
    if (!same) say("  took %d bytes: %.200s\n", (int)len, got);
    free(got);
    return same;
}

static const char *tmp_path(const char *name)
{
    static char buf[1024];
    const char *dir = getenv("TMPDIR");
    if (!dir) dir = getenv("TEMP");
    snprintf(buf, sizeof buf, "%s/zuray_%ld_%s", dir ? dir : "/tmp", (long)getpid(), name);
    return buf;
}

/* ---- text --------------------------------------------------------------- */

/* Order is kept across the four functions and the two streams, and a NUL
 * byte passes. */
static void text_order(void)
{
    CHECK(fprintf(stdout, "%d-%s;", 7, "a") == 4);
    CHECK(fputs("b;", stdout) >= 0);
    CHECK(fputc('c', stderr) == 'c');
    CHECK(fputc(0xe9, stderr) == 0xe9);
    CHECK(fwrite("d\0e", 1, 3, stdout) == 3);
    CHECK(fwrite("xyxy", 2, 2, stdout) == 2);
    CHECK(fwrite("", 1, 0, stdout) == 0);
    CHECK(fflush(stdout) == 0 && ferror(stderr) == 0 && fileno(stdout) == -1);

    static const struct { int err; const char *s; size_t n; } want[] = {
        {0, "7-a;b;", 6}, {1, "c\xe9", 2}, {0, "d\0exyxy", 7}};
    for (int i = 0; i < 3; i++) {
        zuray_text *t = zuray_text_take();
        CHECK(t && t->is_stderr == want[i].err && t->len == want[i].n &&
              memcmp(t->text, want[i].s, want[i].n) == 0);
        free(t);
    }
    CHECK(zuray_text_take() == NULL);
}

/* No length is cut: around the 512-byte buffer in zuray_fprintf() and the
 * 1,024 bytes of a new piece, in one call and spread over many. */
static void text_lengths(void)
{
    static const int sizes[] = {1, 511, 512, 513, 1023, 1024, 1025, 100000};
    for (size_t k = 0; k < sizeof sizes / sizeof *sizes; k++) {
        int n = sizes[k];
        char *s = malloc((size_t)n + 1);
        if (!s) exit(3);
        for (int i = 0; i < n; i++) s[i] = (char)('a' + i % 26);
        s[n] = '\0';
        CHECK(fprintf(stdout, "%s", s) == n && took(0, s, (size_t)n));
        CHECK(fputs(s, stderr) >= 0 && took(1, s, (size_t)n));
        for (int i = 0; i < n; i++) fputc(s[i], stdout);
        CHECK(took(0, s, (size_t)n));
        free(s);
    }
}

/* Text that there is no memory for is not lost in silence. */
static void text_without_memory(void)
{
    CHECK(!zuray_text_lost());
    CHECK(fwrite("abc", 1, SIZE_MAX, stdout) == 0);
    CHECK(fwrite("abc", 2, SIZE_MAX / 2 + 1, stdout) == 0); /* 2 of these are 0 bytes */
    CHECK(zuray_text_lost());
    CHECK(!zuray_text_lost());
    CHECK(fputs("d", stdout) >= 0 && !zuray_text_lost());
    CHECK(took(-1, "d", 1));
}

/* A real file still gets its text, and the queue does not. */
static void text_real_file(void)
{
    char buf[64] = "";
    const char *path = tmp_path("file");
    FILE *f = fopen(path, "wb+");
    CHECK(f != NULL);
    if (!f) return;
    CHECK(fprintf(f, "%d,", 12) == 3 && fputs("ab,", f) >= 0 && fputc('c', f) == 'c');
    CHECK(fwrite(",de", 1, 3, f) == 3 && fflush(f) == 0 && !ferror(f) && fileno(f) > 2);
    rewind(f);
    CHECK(fread(buf, 1, sizeof buf - 1, f) == 10 && strcmp(buf, "12,ab,c,de") == 0);
    fclose(f);
    remove(path);
    CHECK(zuray_text_take() == NULL);
}

#define WORKER_TASKS 200
static pthread_t main_thread;
static atomic_int on_worker, on_main;

static void write_from_task(void *ctx, uint32_t worker, int64_t lo, int64_t hi)
{
    (void)ctx; (void)worker; (void)hi;
    atomic_int *here = pthread_equal(pthread_self(), main_thread) ? &on_main : &on_worker;
    atomic_int *there = here == &on_main ? &on_worker : &on_main;
    atomic_fetch_add(here, 1);
    /* Wait for the other thread's first task, at most ten seconds, so that
     * both do write. */
    for (int i = 0; i < 10000 && atomic_load(there) == 0; i++) {
        struct timespec ms = {0, 1000000};
        nanosleep(&ms, NULL);
    }
    fprintf(stdout, "task %d of the worker test\n", (int)lo);
}

/* Text from a worker arrives once, whole, where the main thread takes it. */
static void text_worker(void)
{
    ray_runtime_t *rt = start();
    int seen[WORKER_TASKS] = {0};
    size_t len;
    main_thread = pthread_self();
    ray_pool_dispatch_n(ray_pool_get(), write_from_task, NULL, WORKER_TASKS);
    CHECK(atomic_load(&on_worker) > 0 && atomic_load(&on_main) > 0);
    char *all = taken(-1, &len);
    int lines = 0;
    for (char *l = strtok(all, "\n"); l; l = strtok(NULL, "\n"), lines++) {
        int id = -1, end = 0;
        CHECK(sscanf(l, "task %d of the worker test%n", &id, &end) == 1 && l[end] == '\0');
        if (id >= 0 && id < WORKER_TASKS) seen[id]++;
    }
    CHECK(lines == WORKER_TASKS);
    for (int i = 0; i < WORKER_TASKS; i++) CHECK(seen[i] == 1);
    free(all);
    ray_runtime_destroy(rt);
}

/* A Rayfall program's own output. */
static void text_println(void)
{
    ray_runtime_t *rt = start();
    drop(ray_eval_str("(println \"one %\" 2)"));
    CHECK(took(0, "one 2\n", 6));
    ray_runtime_destroy(rt);
}

/* ---- threads ------------------------------------------------------------ */

#if !defined(_WIN32)
static atomic_int blocked, open_to_all, faults_blocked;

static void read_mask(void *ctx, uint32_t worker, int64_t lo, int64_t hi)
{
    (void)ctx; (void)worker; (void)lo; (void)hi;
    atomic_int *there = pthread_equal(pthread_self(), main_thread) ? &blocked : &open_to_all;
    sigset_t mask;
    pthread_sigmask(SIG_BLOCK, NULL, &mask);
    const int signals[] = {SIGINT, SIGTERM, SIGHUP, SIGUSR1, SIGUSR2, SIGCHLD, SIGALRM, SIGPROF};
    int n = 0;
    for (size_t i = 0; i < sizeof signals / sizeof *signals; i++) n += sigismember(&mask, signals[i]);
    if (sigismember(&mask, SIGSEGV) || sigismember(&mask, SIGBUS) || sigismember(&mask, SIGFPE))
        atomic_store(&faults_blocked, 1);
    atomic_fetch_add(n == 8 ? &blocked : &open_to_all, 1);
    /* As in write_from_task(), so that both threads come here. */
    for (int i = 0; i < 10000 && atomic_load(there) == 0; i++) {
        struct timespec ms = {0, 1000000};
        nanosleep(&ms, NULL);
    }
}

/* A handler of the host's, R's say, never runs on one of the engine's threads. */
static void threads_take_no_signals(void)
{
    ray_runtime_t *rt = start();
    main_thread = pthread_self();
    ray_pool_dispatch_n(ray_pool_get(), read_mask, NULL, 2);
    /* The worker has them all blocked, and the main thread none. */
    CHECK(atomic_load(&blocked) == 1 && atomic_load(&open_to_all) == 1);
    CHECK(!atomic_load(&faults_blocked));
    ray_runtime_destroy(rt);
}
#else
static void threads_take_no_signals(void) {} /* there are none to take */
#endif

/* ---- files --------------------------------------------------------------- */

static int put(const char *path, const char *text)
{
    FILE *f = fopen(path, "wb");
    return f && fputs(text, f) >= 0 && fclose(f) == 0;
}

static void *close_later(void *f)
{
    struct timespec wait = {0, 200000000};
    nanosleep(&wait, NULL);
    fclose(f);
    return NULL;
}

/* A file can be mapped while it is open for writing, and grow while it is mapped. */
static void map_while_writing(void)
{
    const char *path = tmp_path("grows");
    FILE *f = fopen(path, "wb");
    CHECK(f && fputs("old", f) >= 0 && fflush(f) == 0);
    if (!f) return;
    size_t size = 0;
    char *map = ray_vm_map_file(path, &size);
    CHECK(map && size == 3 && memcmp(map, "old", 3) == 0);
    CHECK(fputs("new", f) >= 0 && fclose(f) == 0);
    CHECK(map && memcmp(map, "old", 3) == 0);
    if (map) ray_vm_unmap_file(map, size);
    map = ray_vm_map_file(path, &size);
    CHECK(map && size == 6 && memcmp(map, "oldnew", 6) == 0);
    if (map) ray_vm_unmap_file(map, size);
    remove(path);
}

/* A directory with those above it. On Windows also by a path whose first part is no
 * directory that can be created, as the drive or the server of others is. */
static void directories_above(void)
{
    char top[1100], path[1200];
    snprintf(top, sizeof top, "%s", tmp_path("dirs"));
#ifdef _WIN32
    snprintf(path, sizeof path, "\\\\?\\%s", top);
    for (char *c = path; *c; c++) if (*c == '/') *c = '\\';
    CHECK(ray_mkdir_p(path) == RAY_OK && rmdir(top) == 0);
#endif
    snprintf(path, sizeof path, "%s/a/b", top);
    CHECK(ray_mkdir_p(path) == RAY_OK && ray_mkdir_p(path) == RAY_OK);
    CHECK(rmdir(path) == 0);
    FILE *f = fopen(path, "wb");
    CHECK(f && fclose(f) == 0);
    snprintf(path, sizeof path, "%s/a/b/c", top);
    CHECK(ray_mkdir_p(path) != RAY_OK);
    snprintf(path, sizeof path, "%s/a/b", top);
    CHECK(remove(path) == 0);
    snprintf(path, sizeof path, "%s/a", top);
    CHECK(rmdir(path) == 0 && rmdir(top) == 0);
}

/* A symbol file of three texts, whose header says how many of them count. One that is
 * there is written in place: Windows lets no one cut a file that is mapped. */
static int put_symbols(const char *path, const char *name, int64_t count)
{
    const char *texts[] = {"", name, "late"};
    FILE *f = fopen(path, "r+b");
    if (!f) f = fopen(path, "wb");
    int ok = f && fwrite("STRL", 1, 4, f) == 4 && fwrite(&count, 8, 1, f) == 1;
    for (int i = 0; ok && i < 3; i++) {
        uint32_t len = (uint32_t)strlen(texts[i]);
        ok = fwrite(&len, 4, 1, f) == 1 && fwrite(texts[i], 1, len, f) == len;
    }
    return f && fclose(f) == 0 && ok;
}

static int aged(const char *path, int seconds)
{
    struct utimbuf at = {1700000000 + seconds, 1700000000 + seconds};
    return utime(path, &at) == 0;
}

/* Another process adds texts to a symbol file, and then writes their number. For each
 * the system gives the file its new time first, then its bytes and its size. A table
 * that is opened just then sees a new time, and nothing else. */
static void symbols_being_added(void)
{
    ray_runtime_t *rt = start();
    char path[1024];
    snprintf(path, sizeof path, "%s", tmp_path("sym"));
    for (int64_t count = 2; count <= 3; count++) { /* with a text that does not count yet, and none */
        CHECK(put_symbols(path, "one", count) && aged(path, 1));
        ray_sym_domain_t *held = ray_sym_domain_open(path);
        CHECK(held && ray_sym_domain_count(held) == count);
        CHECK(aged(path, 2));
        ray_sym_domain_t *again = ray_sym_domain_open(path);
        CHECK(again && again == held && ray_sym_domain_count(held) == count);
        CHECK(put_symbols(path, "one", 3) && aged(path, 3));
        ray_sym_domain_t *added = ray_sym_domain_open(path);
        CHECK(added && added == held && ray_sym_domain_count(held) == 3);

        /* A text that was changed in place is still an error. */
        CHECK(put_symbols(path, "two", 3) && aged(path, 4));
#if !defined(_WIN32) /* there it is not noticed (tests/c/rfl-known.txt) */
        CHECK(ray_sym_domain_open(path) == NULL);
#endif
        if (added) ray_sym_domain_release(added);
        if (again) ray_sym_domain_release(again);
        if (held) ray_sym_domain_release(held);
    }
    remove(path);
    ray_runtime_destroy(rt);
}

/* A reader that has a file open for a moment does not stop the one that replaces it. */
static void rename_over_a_reader(void)
{
    char path[1024], next[1024], buf[8] = "";
    snprintf(path, sizeof path, "%s", tmp_path("there"));
    snprintf(next, sizeof next, "%s", tmp_path("next"));
    CHECK(put(path, "old") && put(next, "new"));
    FILE *f = fopen(path, "rb");
    CHECK(f != NULL);
    if (!f) return;
#if defined(_WIN32)
    CHECK(!MoveFileExA(next, path, MOVEFILE_REPLACE_EXISTING)); /* the reason for the patch */
#endif
    pthread_t reader;
    CHECK(pthread_create(&reader, NULL, close_later, f) == 0);
    CHECK(ray_file_rename(next, path) == RAY_OK);
    pthread_join(reader, NULL);
    f = fopen(path, "rb");
    CHECK(f && fread(buf, 1, sizeof buf - 1, f) == 3 && strcmp(buf, "new") == 0);
    if (f) fclose(f);
    CHECK(ray_file_rename(next, path) == RAY_ERR_IO); /* it is gone */
    remove(path);
}

/* ---- fatal errors ------------------------------------------------------- */

static int fatal_is(const char *want)
{
    const char *got = zuray_fatal_message();
    if (got && strcmp(got, want) == 0) return 1;
    say("  fatal message: %s\n", got ? got : "none");
    return 0;
}

/* It returns, keeps the first message, and stops the running query. */
static void fatal_hook(void)
{
    ray_runtime_t *rt = start();
    CHECK(zuray_fatal_message() == NULL && !ray_interrupted());
    zuray_fatal("first");
    zuray_fatal("second");
    CHECK(fatal_is("first") && ray_interrupted());
    ray_clear_interrupt();
    CHECK(fatal_is("first"));
    ray_runtime_destroy(rt);
    CHECK(fatal_is("first"));
}

/* Each check on registering a builtin, failing once and then for good. The
 * engine comes back from the start, says so, and can still be stopped. */
static void fatal_register(const char *call)
{
    static const int nth[] = {1, 2, 5, 13, 14}; /* the 13th is variadic, the 14th unary */
    for (int all = 0; all < 2; all++)
        for (size_t k = 0; k < sizeof nth / sizeof *nth; k++) {
            if (strcmp(call, "ilike") == 0 && nth[k] > 1) continue; /* called once */
            size_t len;
            zt_fail_name = call;
            zt_fail_at = nth[k];
            zt_fail_times = all ? 1000000 : 1;
            zt_fails = 0;
            ray_runtime_t *rt = ray_runtime_create(0, NULL);
            zt_fail_name = NULL;
            CHECK(zt_fails > 0);
            CHECK(fatal_is("cannot register a builtin"));
            char *text = taken(1, &len);
            CHECK(strstr(text, "cannot register builtin") != NULL);
            free(text);
            if (rt) ray_runtime_destroy(rt);
        }
}
static void fatal_register_sym_vec(void) { fatal_register("sym_vec"); }
static void fatal_register_list(void) { fatal_register("list"); }
static void fatal_register_dict(void) { fatal_register("dict"); }
static void fatal_register_bind(void) { fatal_register("bind"); }
static void fatal_register_bind_flat(void) { fatal_register("bind_flat"); }
static void fatal_register_ilike(void) { fatal_register("ilike"); }
static void fatal_register_fn(void) { fatal_register("fn"); }

/* No memory for anything: the heap may not map one pool. The start comes back
 * and says so, and the engine can still be stopped. */
static void fatal_start_no_memory(void)
{
    size_t len;
    ray_heap_init();
    ray_tl_heap->pool_count = RAY_MAX_POOLS;
    ray_runtime_t *rt = ray_runtime_create(0, NULL);
    CHECK(ray_alloc(64) == NULL);
    CHECK(fatal_is("cannot register a builtin"));
    char *text = taken(1, &len);
    CHECK(strstr(text, "cannot register builtin +: out of memory") != NULL);
    free(text);
    ray_tl_heap->pool_count = 0;
    if (rt) ray_runtime_destroy(rt);
}

/* A heap merged into one whose pool table is full. */
static void fatal_heap_merge(void)
{
    ray_runtime_t *rt = start();
    ray_heap_t *a = ray_tl_heap;
    ray_heap_set_tl(NULL);
    ray_heap_init();
    ray_heap_t *b = ray_tl_heap;
    drop(ray_alloc(64));
    CHECK(b != a && b->pool_count > 0);
    ray_heap_set_tl(a);

    uint32_t real = a->pool_count;
    for (uint32_t i = real; i < RAY_MAX_POOLS; i++) a->pools[i] = a->pools[0];
    a->pool_count = RAY_MAX_POOLS;
    ray_heap_push_pending(b);
    ray_heap_drain_pending();
    CHECK(fatal_is("a heap merge overflowed the pool table"));
    CHECK(ray_interrupted());
    CHECK(a->pool_count == RAY_MAX_POOLS);
    a->pool_count = real;
    /* The engine is not stopped here: the pool that found no place is lost,
     * and blocks of it are now on this heap's lists. */
    (void)rt;
}

/* A symbol cell whose position its domain does not have. */
static void fatal_sym_audit(void)
{
    size_t len;
    ray_runtime_t *rt = start();
    ray_t *v = ray_eval_str("['a 'b 'c]");
    CHECK(v && !RAY_IS_ERR(v) && v->type == RAY_SYM);
    ray_sym_audit_cell(v, 0, INT64_C(1) << 40, NULL);
    CHECK(fatal_is("a symbol audit violation"));
    char *text = taken(1, &len);
    CHECK(strstr(text, "RAY_SYM_AUDIT violation") != NULL);
    free(text);
    drop(v);
    ray_runtime_destroy(rt);
}

/* ---- arrays that cannot be retired -------------------------------------- */

/* A symbol file as upstream's store writes it: magic, count, then a length and
 * the bytes of each word. */
static int write_symfile(const char *path, int words)
{
    ray_sym_domain_t *d;
    char w[16];
    remove(path);
    d = ray_sym_domain_open_or_create(path);
    if (!d) return 0;
    for (int i = 1; i < words; i++) {
        snprintf(w, sizeof w, "w%d", i);
        if (ray_sym_domain_intern(d, w, strlen(w)) != i) return 0;
    }
    if (ray_sym_domain_flush(d, false) != RAY_OK) return 0;
    ray_sym_domain_release(d);
    return 1;
}

/* Replace `to`'s bytes with `from`'s, in place: to the engine, another process
 * has appended to the file. */
static int grow_file(const char *from, const char *to)
{
    char buf[4096];
    size_t n = 0;
    FILE *f = fopen(from, "rb");
    if (f) { n = fread(buf, 1, sizeof buf, f); fclose(f); }
    if (n == 0 || n == sizeof buf || !(f = fopen(to, "rb+"))) return 0;
    size_t put = fwrite(buf, 1, n, f);
    return fclose(f) == 0 && put == n;
}

/* The domain answers right for every word, by position, by text and through
 * the table of runtime ids. */
static int domain_holds(ray_sym_domain_t *d, int words)
{
    const int64_t *lut = ray_sym_domain_runtime_lut(d);
    char w[16] = "";
    if (!lut || ray_sym_domain_count(d) != words) return 0;
    for (int i = 0; i < words; i++) {
        if (i) snprintf(w, sizeof w, "w%d", i);
        ray_t *s = ray_sym_domain_str(d, i);
        if (!s || ray_str_len(s) != strlen(w) || memcmp(ray_str_ptr(s), w, strlen(w)) != 0 ||
            ray_sym_domain_find(d, w, strlen(w)) != i ||
            lut[i] != ray_sym_intern(w, strlen(w)))
            return 0;
    }
    return 1;
}

/* A reader that took the old table before the change still reads it. */
static int64_t sum(const int64_t *lut, int n)
{
    int64_t s = 0;
    for (int i = 0; i < n; i++) s += lut[i];
    return s;
}

static ray_sym_domain_t *open_words(const char *path, int words)
{
    CHECK(write_symfile(path, words));
    ray_sym_domain_t *d = ray_sym_domain_open(path);
    if (!d) { say("  cannot open %s\n", path); exit(1); }
    CHECK(domain_holds(d, words));
    return d;
}

static void retire_append(void)
{
    ray_runtime_t *rt = start();
    ray_sym_intern("shift", 5); /* runtime ids differ from positions */
    char path[1024];
    snprintf(path, sizeof path, "%s", tmp_path("append"));
    ray_sym_domain_t *d = open_words(path, 5);
    const int64_t *old = ray_sym_domain_runtime_lut(d);
    int64_t before = sum(old, 5);

    zt_retire_failures = 0;
    zt_retire_fail = 1;
    CHECK(ray_sym_domain_intern(d, "w5", 2) == 5);
    zt_retire_fail = 0;
    CHECK(zt_retire_failures == 1);
    CHECK(domain_holds(d, 6) && sum(old, 5) == before);
    CHECK(zuray_fatal_message() == NULL);

    ray_sym_domain_release(d);
    remove(path);
    ray_runtime_destroy(rt);
}

/* A batch retires several arrays: the directory of words and the reverse index
 * as they grow, and last the table of runtime ids. Fail from each in turn. The
 * batch either refuses, and the words it did not add are not there, or
 * succeeds in full. The last one is the site that used to abort. */
static void retire_batch(void)
{
    enum { N = 3000 };
    static char text[N][16];
    static const char *strs[N];
    static size_t lens[N];
    static uint32_t hashes[N];
    static int64_t pos[N];
    ray_runtime_t *rt = start();
    ray_sym_intern("shift", 5);
    char path[1024];
    snprintf(path, sizeof path, "%s", tmp_path("batch"));
    for (int i = 0; i < N; i++) {
        lens[i] = (size_t)snprintf(text[i], sizeof text[i], "w%d", i + 5);
        strs[i] = text[i];
        hashes[i] = (uint32_t)ray_hash_bytes(strs[i], lens[i]);
    }

    int failed_and_done = 0, k = 1;
    for (zt_retire_failures = 1; zt_retire_failures > 0 && k < 100; k++) {
        ray_sym_domain_t *d = open_words(path, 5);
        const int64_t *old = ray_sym_domain_runtime_lut(d);
        int64_t before = sum(old, 5);
        zt_retire_failures = 0;
        zt_retire_fail = k;
        int done = ray_sym_domain_intern_batch(d, N, strs, lens, hashes, pos);
        zt_retire_fail = 0;
        if (done) {
            CHECK(pos[0] == 5 && pos[N - 1] == N + 4 && domain_holds(d, N + 5));
            failed_and_done += zt_retire_failures > 0;
        } else {
            CHECK(zt_retire_failures > 0);
            CHECK(domain_holds(d, (int)ray_sym_domain_count(d)));
        }
        CHECK(sum(old, 5) == before);
        ray_sym_domain_release(d);
    }
    say("  %d retirements in a batch\n", k - 2);
    CHECK(failed_and_done == 1);
    CHECK(zuray_fatal_message() == NULL);
    remove(path);
    ray_runtime_destroy(rt);
}

/* Another process appended while a batch reads the reverse index and the
 * table: neither can be freed, and here neither can be listed. */
static void retire_extend(void)
{
    ray_runtime_t *rt = start();
    ray_sym_intern("shift", 5);
    char path[1024], longer[1024];
    snprintf(path, sizeof path, "%s", tmp_path("extend"));
    snprintf(longer, sizeof longer, "%s", tmp_path("longer"));
    ray_sym_domain_t *d = open_words(path, 5);
    const int64_t *old = ray_sym_domain_runtime_lut(d);
    int64_t before = sum(old, 5);
    CHECK(write_symfile(longer, 8) && grow_file(longer, path));

    zt_domain_inflight(d, 1);
    zt_retire_failures = 0;
    zt_retire_fail = 1;
    ray_sym_domain_t *again = ray_sym_domain_open(path);
    zt_retire_fail = 0;
    zt_domain_inflight(d, -1);
    CHECK(again == d);
    CHECK(zt_retire_failures >= 2);
    CHECK(sum(old, 5) == before);
    CHECK(domain_holds(d, 8));
    CHECK(zuray_fatal_message() == NULL);

    ray_sym_domain_release(again);
    ray_sym_domain_release(d);
    remove(path);
    remove(longer);
    ray_runtime_destroy(rt);
}

/* ---- text in groups ------------------------------------------------------ */

/* An aggregate that gives a text for each group, beside an output that makes
 * the engine take the groups one by one: a value for each row, or an aggregate
 * in the argument of another. The texts are on both sides of the 12 bytes that
 * a cell holds itself, and one group has none. */
static void text_aggregates(void)
{
    static const struct { const char *fn, *by_two, *by_text; } want[] = {
        {"min", "[\"b\" \"longer than twelve bytes\" \"B\" \"\"]",
         "[\"B\" \"longer than twelve bytes\"]"},
        {"max", "[\"b\" \"longer than twelve bytes\" \"longer than twelve bytez\" \"\"]",
         "[\"longer than twelve bytez\" \"longer than twelve bytes\"]"},
        {"mode", "[\"b\" \"longer than twelve bytes\" \"B\" \"\"]",
         "[\"b\" \"longer than twelve bytes\"]"},
        {"first", "[\"b\" \"longer than twelve bytes\" \"B\" \"\"]",
         "[\"b\" \"longer than twelve bytes\"]"},
        {"last", "[\"b\" \"longer than twelve bytes\" \"longer than twelve bytez\" \"\"]",
         "[\"longer than twelve bytez\" \"longer than twelve bytes\"]"}};
    static const char *const beside[] = {
        "", "o: (med (- i (min i)))", "o: (reverse i)", "o: i", "o: (sum (- i (max i)))"};
    static const char *const keys[] = {"{g: g h: h}", "hs", "{hs: hs}"};
    ray_runtime_t *rt = start();
    drop(ray_eval_str(
        "(set t (table [g h hs s i] (list [1 1 2 2 3] ['p 'q 'p 'p 'q] [\"p\" \"q\" \"p\" \"p\" \"q\"]"
        " [\"b\" \"longer than twelve bytes\" \"B\" \"longer than twelve bytez\" \"\"] [1 2 3 5 6])))"));
    for (size_t w = 0; w < sizeof want / sizeof *want; w++)
        for (size_t b = 0; b < sizeof beside / sizeof *beside; b++)
            for (size_t k = 0; k < sizeof keys / sizeof *keys; k++) {
                char src[300];
                snprintf(src, sizeof src, "(at (select {from: t by: %s a: (%s s) %s}) 'a)", keys[k],
                         want[w].fn, beside[b]);
                CHECK(gives(src, k == 0 ? want[w].by_two : want[w].by_text));
            }

    /* Each text is the result's own: it is right after the table has gone, and
     * after others have used the memory. */
    ray_t *a = ray_eval_str("(at (select {from: t by: {g: g h: h} a: (max s) o: (reverse i)}) 'a)");
    drop(ray_eval_str("(set t 0)"));
    drop(ray_eval_str("(set u (as 'STR (+ 1000000000000 (til 1000))))"));
    CHECK(strcmp(shown(a), want[1].by_two) == 0);
    drop(a);

    /* Many groups, against the same aggregate alone. */
    drop(ray_eval_str("(set v (table [g h s i] (list (% (til 60000) 5000) (% (til 60000) 3)"
                      " (as 'STR (* 1000003 (% (* 7919 (til 60000)) 60000))) (til 60000))))"));
    CHECK(gives("(sum (!= (at (select {from: v by: {g: g h: h} a: (min s) o: (reverse i)}) 'a)"
                " (at (select {from: v by: {g: g h: h} a: (min s)}) 'a)))", "0"));
    ray_runtime_destroy(rt);
}

/* ---- groups -------------------------------------------------------------- */

/* A first and a last each go by their own rows (patch 0020). `w`, a TIMESPAN, sends the
 * query to the arrays of groups. */
static void group_ends(void)
{
    ray_runtime_t *rt = start();
    drop(ray_eval_str("(set t (table [g v u w] (list ['x 'x 'x 'y] [0Nl 5 6 7] [1.5 2.5 0Nf 0Nf]"
                      " (as 'TIMESPAN [2 1 3 4]))))"));
    CHECK(gives("(at (select {from: t by: {g: g} a: (first v) b: (first w)}) 'a)", "[5 7]"));
    CHECK(gives("(at (select {from: t by: {g: g} b: (first w) a: (first v)}) 'a)", "[5 7]"));
    CHECK(gives("(at (select {from: t by: {g: g} a: (last u) b: (last w)}) 'a)", "[2.5 0Nf]"));
    CHECK(gives("(at (select {from: t by: {g: g} a: (first u) b: (first w) c: (first v)}) 'c)", "[5 7]"));

    /* On several threads, which take the rows in no order: more than once. Below `lo` and
     * above `hi` all is null, in one column each. */
    drop(ray_eval_str("(set n 1000000) (set i (til n)) (set lo 300000) (set hi 700000)"
                      "(set t (table [g h v u w] (list (% i 7) (% i 2) (if (< i hi) i 0Nl) (if (>= i lo) i 0Nl)"
                      " (as 'TIMESPAN i))))"));
    static const char *const by[] = {"{g: g}", "{h: h g: g}"}, *const keys[] = {"['g]", "['h 'g]"};
    for (int k = 0; k < 10; k++) {
        char src[500];
        snprintf(src, sizeof src,
                 "(set r (xasc (select {from: t by: %s a: (last v) b: (last w) c: (first u) d: (first w)}) %s))"
                 "(set s (xasc (select {from: t by: %s a: (max v) b: (max w) c: (min u) d: (min w)}) %s))",
                 by[k % 2], keys[k % 2], by[k % 2], keys[k % 2]);
        drop(ray_eval_str(src));
        CHECK(gives("(+ (sum (!= (at r 'a) (at s 'a))) (sum (!= (at r 'c) (at s 'c))))", "0"));
        CHECK(gives("(+ (sum (!= (at r 'b) (at s 'b))) (sum (!= (at r 'd) (at s 'd))))", "0"));
    }
    ray_runtime_destroy(rt);
}

/* The groups of a TIMESPAN, where an output is no plain aggregate (patch 0021). */
static void group_by_timespan(void)
{
    ray_runtime_t *rt = start();
    drop(ray_eval_str("(set t (table [g d s] (list [1 1 2 3 3] (as 'TIMESPAN [5 5 -1 0Nl 0Nl]) ['b 'c 'a 'c 'c])))"
                      "(set l ['c 'b 'a])"));
    CHECK(gives("(at (select {from: t by: {d: d} a: (max (find l s))}) 'a)", "[1 2 0]"));
    CHECK(gives("(at (select {from: t by: {g: g} a: (max (find l s))}) 'a)", "[1 2 0]"));
    CHECK(gives("(at (select {from: t by: {d: d g: g} a: (max (find l s))}) 'a)", "[1 2 0]"));
    CHECK(gives("(at (select {from: t by: {d: d} a: (min (find l s)) b: (reverse s)}) 'a)", "[0 2 0]"));
    ray_runtime_destroy(rt);
}

/* ---- a cancelled join ---------------------------------------------------- */

static int64_t bytes_used(void)
{
    ray_mem_stats_t ms;
    ray_mem_stats(&ms);
    return (int64_t)(ms.bytes_allocated + ms.direct_bytes);
}

/* Cancel the join `src` at each look in turn. Each time the answer is an error,
 * no table, and nothing stays allocated. Then the join is right: its column `v`
 * is that of `same`. `looks` is the least number of them that will do. */
static void cancel_join(const char *src, const char *same, int looks)
{
    char text[400];
    snprintf(text, sizeof text, "(sum (!= (at %s 'v) (at %s 'v)))", src, same);
    CHECK(gives(text, "0"));
    atomic_store(&zt_looks, 0);
    drop(ray_eval_str(src));
    int n = atomic_load(&zt_looks);
    if (n < looks) say("  %s looked %d times\n", src, n);
    CHECK(n >= looks);
    int64_t before = bytes_used();
    int tables = 0, other = 0, kept = 0;
    for (int at = 1; at <= n; at++) {
        atomic_store(&zt_looks, 0);
        atomic_store(&zt_cancel_at, at);
        ray_t *v = ray_eval_str(src);
        atomic_store(&zt_cancel_at, 0);
        tables += v && !RAY_IS_ERR(v);
        other += v && RAY_IS_ERR(v) && strcmp(ray_err_code(v), "cancel") != 0;
        drop(v);
        ray_clear_interrupt();
        kept += bytes_used() != before;
    }
    if (tables || other || kept) say("  %s: %d tables, %d other errors, %d leaks, of %d\n", src, tables, other, kept, n);
    CHECK(tables == 0 && other == 0 && kept == 0);
    CHECK(gives(text, "0"));
}

/* 5,000 rows a side in no order, and each order that the engine takes a way of
 * its own for. No two times of `y` are equal, so all have one answer. */
static ray_runtime_t *start_with_joins(void)
{
    ray_runtime_t *rt = start();
    drop(ray_eval_str(
        "(set n 5000) (set i (til n))"
        "(set x (table [k s t] (list (% (* i 7) 11) (as 'SYM (% i 3)) (% (* i 3571) 9973))))"
        "(set y (table [k s t v] (list (% (* i 5) 13) (as 'SYM (% i 3)) (% (* i 7919) 9973) i)))"
        "(set by_t (xasc y ['t])) (set by_k (xasc y ['k 't])) (set by_kst (xasc y ['k 's 't]))"
        "(set d (table [k t] (list (% (* i 7) 11) (as 'DATE (% (* i 3571) 9973)))))"
        "(set e (table [k t v] (list (% (* i 5) 13) (as 'DATE (% (* i 7919) 9973)) i)))"));
    return rt;
}

static void cancel_asof(void)
{
    ray_runtime_t *rt = start_with_joins();
    /* sorted by the join itself: both sides, in thirteen passes */
    cancel_join("(asof-join [k t] x y)", "(asof-join [k t] x by_t)", 60);
    cancel_join("(asof-join [k s t] x y)", "(asof-join [k s t] x by_t)", 60);
    cancel_join("(asof-join [t] x (select {from: y t: t v: v}))",
                "(asof-join [t] x (select {from: by_t t: t v: v}))", 60);
    cancel_join("(asof-join [k t] d e)", "(asof-join [k t] d (xasc e ['t]))", 60);
    /* `y` by time, with one group of rows and with many. A symbol can be null, so
     * there are ten looks more while the join asks each one */
    cancel_join("(asof-join [t] x (select {from: by_t t: t v: v}))",
                "(asof-join [t] x (select {from: y t: t v: v}))", 20);
    cancel_join("(asof-join [k t] x by_t)", "(asof-join [k t] x y)", 12);
    cancel_join("(asof-join [s k t] x by_t)", "(asof-join [s k t] x y)", 31);
    cancel_join("(asof-join [s t] x by_t)", "(asof-join [s t] x y)", 44);
    /* `y` by time within each key */
    cancel_join("(asof-join [k t] x by_k)", "(asof-join [k t] x y)", 12);
    cancel_join("(asof-join [s k t] x by_kst)", "(asof-join [s k t] x y)", 12);
    /* the same with an index on the first key, which a sort by it leaves too,
     * with a note that each part is in order of time */
    drop(ray_eval_str("(set p (table [k s t v] (list (.attr.set 'parted (at by_k 'k)) (at by_k 's)"
                      " (at by_k 't) (at by_k 'v))))"
                      "(set few (select {from: x where: (< k 2)}))"));
    cancel_join("(asof-join [k t] x p)", "(asof-join [k t] x y)", 5);
    cancel_join("(asof-join [k s t] x p)", "(asof-join [k s t] x y)", 5);
    cancel_join("(asof-join [k s t] x by_k)", "(asof-join [k s t] x y)", 5);
    cancel_join("(asof-join [k s t] few p)", "(asof-join [k s t] few y)", 5);
    /* symbols are looked for in each part in turn: 211 in 211 */
    drop(ray_eval_str("(set a (table [k s t] (list (as 'SYM (% (* i 7) 211)) (at x 's) (at x 't))))"
                      "(set b (table [k s t v] (list (as 'SYM (% (* i 5) 211)) (at y 's) (at y 't) i)))"
                      "(set b_k (xasc b ['k 't]))"));
    cancel_join("(asof-join [k t] a b_k)", "(asof-join [k t] a b)", 45);
    cancel_join("(asof-join [k s t] a b_k)", "(asof-join [k s t] a b)", 45);
    ray_runtime_destroy(rt);
}

static void cancel_window(void)
{
    ray_runtime_t *rt = start_with_joins();
    drop(ray_eval_str("(set w (list (- (at x 't) 500) (at x 't)))"
                      "(set few (take x 400)) (set wide (list (- (at few 't) 9999) (at few 't)))"
                      "(set yf (table [k s t v] (list (at y 'k) (at y 's) (at y 't) (as 'F64 i))))"));
    cancel_join("(window-join1 [k t] w x y {v: (sum v)})", "(window-join1 [k t] w x by_t {v: (sum v)})", 40);
    cancel_join("(window-join [k s t] w x y {v: (max v)})", "(window-join [k s t] w x by_t {v: (max v)})", 40);
    cancel_join("(window-join1 [k t] wide few yf {v: (avg v) c: (count v)})",
                "(window-join1 [k t] wide few (xasc yf ['t]) {v: (avg v) c: (count v)})", 40);
    ray_runtime_destroy(rt);
}

/* ---- what a join reads and writes ---------------------------------------- */

/* `join`, with a type in place of each %s, finds the rows that `same` does, and leaves
 * nothing allocated. */
static void same_rows(const char *join, const char *left, const char *right, const char *same)
{
    char one[500], text[1100];
    snprintf(one, sizeof one, join, left, right);
    snprintf(text, sizeof text, "(sum (!= (at %s 'v) (at %s 'v)))", one, same);
    CHECK(gives(text, "0"));
    int64_t before = bytes_used();
    CHECK(gives(text, "0"));
    CHECK(bytes_used() == before);
}

/* #28. A join reads each time at its own width: a column of one or two bytes a row that
 * is taken for 64 bits is read past its end. The columns from disk are mapped, so
 * that this is past the end of the file too. */
static void join_times(void)
{
    static const char *const types[] = {"U8", "I16", "I32", "I64", "DATE", "TIME", "TIMESPAN", "TIMESTAMP"};
    static const char *const floats[] = {"F32", "F64"};
    ray_runtime_t *rt = start();
    drop(ray_eval_str("(set n 5000) (set i (til n))"
                      "(set x (table [k t] (list (% (* i 7) 11) (% (* i 3571) 251))))"
                      "(set y (table [k t v] (list (% (* i 5) 13) (% (* i 7919) 241) i)))"
                      "(set days (xasc (table [k t d] (list (at x 'k) (at x 't) (as 'I64 (>= (at x 't) 100)))) ['d]))"
                      "(set low (table [k t] (list (at x 'k) (- (at x 't) 125))))"
                      "(set lowy (table [k t v] (list (at y 'k) (- (at y 't) 120) i)))"));
    const char *asof = "(asof-join [k t] (select {k: k t: (as '%s t) from: x})"
                       " (select {k: k t: (as '%s t) v: v from: y}))";
    const char *window = "(window-join1 [k t] (list (as '%s (at x 't)) (as '%s (+ (at x 't) 3))) x y {v: (sum v)})";
    const char *ends = "(window-join1 [k t] (list (at x 't) (+ (at x 't) 3)) x"
                       " (select {k: k t: (as '%s t) v: v from: y}) {v: (sum v)})";
    for (size_t l = 0; l < sizeof types / sizeof *types; l++) {
        same_rows(asof, types[l], types[l], "(asof-join [k t] x y)");
        same_rows(asof, types[l], "I64", "(asof-join [k t] x y)");
        same_rows(asof, "I64", types[l], "(asof-join [k t] x y)");
        same_rows(window, types[l], types[l], "(window-join1 [k t] (list (at x 't) (+ (at x 't) 3)) x y {v: (sum v)})");
        same_rows(ends, types[l], "", "(window-join1 [k t] (list (at x 't) (+ (at x 't) 3)) x y {v: (sum v)})");
    }
    /* half of them below 0, where the bits of a double go the other way */
    for (int l = 0; l < 2; l++)
        for (int r = 0; r < 2; r++)
            same_rows("(asof-join [k t] (select {k: k t: (as '%s t) from: low})"
                      " (select {k: k t: (as '%s t) v: v from: lowy}))",
                      floats[l], floats[r], "(asof-join [k t] low lowy)");
    same_rows("(window-join1 [k t] (list (as '%s (at low 't)) (as '%s (+ (at low 't) 3))) low"
              " (select {k: k t: (as 'F64 t) v: v from: lowy}) {v: (sum v)})", "F32", "F64",
              "(window-join1 [k t] (list (at low 't) (+ (at low 't) 3)) low lowy {v: (sum v)})");

    /* from disk, in one part and in two days, which are joined one by one */
    char dir[1100], text[3000];
    snprintf(dir, sizeof dir, "%s", tmp_path("times"));
    for (size_t l = 0; l < 3 + 2; l++) {
        const char *type = l < 3 ? types[l] : floats[l - 3];
        snprintf(text, sizeof text,
                 "(do (.db.splayed.set \"%s/2026.01.05/y/\" (select {k: k t: (as '%s t) v: v from: y where: (< t 100)}) \"%s/.sym\")"
                 " (.db.splayed.set \"%s/2026.01.06/y/\" (select {k: k t: (as '%s t) v: v from: y where: (>= t 100)}) \"%s/.sym\")"
                 " (.db.splayed.set \"%s/2026.01.05/x/\" (select {k: k t: (as '%s t) from: x where: (< t 100)}) \"%s/.sym\")"
                 " (.db.splayed.set \"%s/2026.01.06/x/\" (select {k: k t: (as '%s t) from: x where: (>= t 100)}) \"%s/.sym\")"
                 " (set py (.db.parted.get \"%s/\" 'y)) (set px (.db.parted.get \"%s/\" 'x))"
                 " (set sy (.db.splayed.get \"%s/2026.01.06/y/\" \"%s/.sym\")) 1)",
                 dir, type, dir, dir, type, dir, dir, type, dir, dir, type, dir, dir, dir, dir, dir);
        CHECK(gives(text, "1"));
        same_rows("(asof-join [k t] (select {k: k t: t from: px}) (select {k: k t: t v: v from: py}))", "", "",
                  "(asof-join [k t] days y)");
        same_rows("(asof-join [k t] (select {k: k t: (as '%s t) from: x}) sy)", type, "",
                  "(asof-join [k t] x (select {from: y where: (>= t 100)}))");
        snprintf(text, sizeof text, "(window-join1 [k t] (list (as '%s (at x 't)) (as '%s (+ (at x 't) 3))) x %%s {v: (sum v)})", type, type);
        if (l < 3) same_rows(text, "py", "", "(window-join1 [k t] (list (at x 't) (+ (at x 't) 3)) x y {v: (sum v)})");
        drop(ray_eval_str("(do (set py 0) (set px 0) (set sy 0) 1)"));
        ray_splay_remove_tree(dir);
    }
    ray_runtime_destroy(rt);
}

/* A join that is refused frees what it holds. */
static void refused_join(const char *src, const char *code)
{
    CHECK(refuses(ray_eval_str(src), code));
    int64_t before = bytes_used();
    CHECK(refuses(ray_eval_str(src), code));
    CHECK(bytes_used() == before);
}

static void joins_refused(void)
{
    ray_runtime_t *rt = start_with_joins();
    drop(ray_eval_str("(set w (list (- (at x 't) 5) (at x 't)))"
                      "(set z (table [k t v] (list (at y 'k) (as 'TIMESTAMP (at y 't)) i)))"));
    refused_join("(asof-join [k t] d z)", "type");
    refused_join("(asof-join [k t] x (select {k: k t: (as 'F64 t) from: y}))", "type");
    refused_join("(asof-join [k s] x y)", "type");
    refused_join("(window-join d z [k] 't)", "type");
    refused_join("(window-join1 [k t] (list (at d 't) (at d 't)) d z {v: (sum v)})", "type");
    refused_join("(window-join1 [k s] (list (at x 's) (at x 's)) x y {v: (sum v)})", "type");
    refused_join("(window-join1 [k t] w x y {c: (count v) v: (sum (* v 2))})", "nyi");
    refused_join("(window-join1 [k t] w x y {c: (count v) v: 5})", "nyi");
    refused_join("(window-join1 [k t] w x y {c: (count v) v: (med v)})", "domain");
    refused_join("(window-join1 [k t] w x y (sum v))", "");
    refused_join("(window-join1 [k t] w x y 5)", "type");
    refused_join("(window-join1 [k t] w x y [1 2])", "type");
    ray_runtime_destroy(rt);
}

/* #28. Every value of a window join's result is written, and none by a sum that a signed
 * integer has no room for: the sanitizers see to that. */
static void window_values(void)
{
    static const char *const funs[] = {"min", "max", "first", "last"};
    static const char *const types[] = {"BOOL", "U8", "I16", "I32", "I64", "DATE", "TIME", "TIMESPAN", "TIMESTAMP", "F32", "F64"};
    char src[600];
    ray_runtime_t *rt = start();
    drop(ray_eval_str("(set n 5000) (set i (til n)) (set x (table [k t] (list i i)))"
                      "(set w (list i i)) (set none (list (+ i n) (+ i n)))"));
    for (size_t t = 0; t < sizeof types / sizeof *types; t++) {
        snprintf(src, sizeof src, "(set y (table [k t v] (list i i (as '%s (%% i 2)))))", types[t]);
        drop(ray_eval_str(src));
        for (size_t f = 0; f < sizeof funs / sizeof *funs; f++) {
            snprintf(src, sizeof src, "(sum (!= (as 'I64 (at (window-join1 [k t] w x y {m: (%s v)}) 'm)) (%% i 2)))", funs[f]);
            CHECK(gives(src, "0"));
            if (t > 1) continue;
            /* what the result's memory held before is not 0 */
            drop(ray_eval_str("(count (take (as 'U8 [170]) n))"));
            snprintf(src, sizeof src, "(sum (!= (as 'I64 (at (window-join1 [k t] none x y {m: (%s v)}) 'm)) 0))", funs[f]);
            CHECK(gives(src, "0"));
        }
    }

    /* Five of the greatest integer, and five of the least that is no null */
    drop(ray_eval_str("(set big 9223372036854775807)"
                      "(set y (table [k t v] (list (% i 2) i (* big (- 1 (* 2 (% i 2)))))))"
                      "(set x (table [k t] (list [0 1] [8 9]))) (set w (list [0 0] [9 9]))"));
    CHECK(gives("(at (window-join1 [k t] w x y {m: (sum v)}) 'm)", "[9223372036854775803 -9223372036854775803]"));
    CHECK(gives("(at (window-join1 [k t] w x y {m: (prod v)}) 'm)", "[9223372036854775807 -9223372036854775807]"));
    CHECK(gives("(== (at (window-join1 [k t] w x y {m: (avg v)}) 'm) (as 'F64 [9223372036854775807 -9223372036854775807]))",
                "[true true]"));
    CHECK(gives("(at (window-join1 [k t] w x y {m: (var v)}) 'm)", "[0.0 0.0]"));
    /* the two together: their distance is more than an integer holds */
    drop(ray_eval_str("(set y (table [k t v] (list (* 0 i) i (at y 'v))))"
                      "(set x (table [k t] (list [0] [9]))) (set w (list [0] [9]))"));
    CHECK(gives("(at (window-join1 [k t] w x y {m: (avg v)}) 'm)", "[0.0]"));
    CHECK(gives("(== (at (window-join1 [k t] w x y {m: (dev v)}) 'm) (as 'F64 big))", "[true]"));
    ray_runtime_destroy(rt);
}

/* ---- leaving, and what is left out -------------------------------------- */

static void exit_refused(void)
{
    ray_runtime_t *rt = start();
    /* `quit` is refused outside the REPL anyway, so pretend to be it. */
    ray_syscmd_ctx_t ctx = {.repl = (struct ray_repl *)(void *)&ctx};
    CHECK(refuses(ray_eval_str("(exit 3)"), "restric"));
    CHECK(refuses(ray_eval_str("(exit)"), ""));
    CHECK(refuses(ray_syscmd_dispatch("quit", 4, &ctx, false), "restric"));
    CHECK(refuses(ray_syscmd_dispatch("q", 1, &ctx, false), "restric"));
    CHECK(gives("(+ 1 2)", "3"));
    ray_runtime_destroy(rt);
}

/* Every stub in src/zuray_net.c a query can reach answers, and most with an
 * error. */
static void networking_refused(void)
{
    ray_runtime_t *rt = start();
    CHECK(refuses(ray_eval_str("(.ipc.open \"localhost:5000\")"), "io"));
    CHECK(refuses(ray_eval_str("(.ipc.open \"[::1]:5000\")"), "io"));
    CHECK(refuses(ray_eval_str("(.ipc.open \"localhost\")"), "domain"));
    CHECK(refuses(ray_eval_str("(.ipc.open \"[::1]\")"), "domain"));
    CHECK(refuses(ray_eval_str("(.ipc.open \"localhost:5000\" {timeout: 10})"), "nyi"));
    CHECK(refuses(ray_eval_str("(.ipc.send 1 \"x\")"), "nyi"));
    CHECK(refuses(ray_eval_str("(.ipc.post 1 \"x\")"), "io"));
    CHECK(refuses(ray_eval_str("(.sys.listen 0)"), ""));
    CHECK(refuses(ray_eval_str("(.repl.connect \"localhost:5000\")"), "nyi"));
    CHECK(refuses(ray_eval_str("(.repl.complete \"su\")"), "nyi"));
    drop(ray_eval_str("(.ipc.close 1)"));
    CHECK(gives("(+ 1 2)", "3"));
    ray_runtime_destroy(rt);
}

/* The version macros reach the engine. */
static void version(void)
{
    char want[64];
    snprintf(want, sizeof want, "%d.%d.%d", ray_version_major(), ray_version_minor(),
             ray_version_patch());
    CHECK(strcmp(ray_version_string(), want) == 0);
    CHECK(strcmp(want, RAYFORCE_VERSION) == 0);
    CHECK(strcmp(ray_git_commit(), RAYFORCE_GIT_COMMIT) == 0);
}

/* ---- a symbol file ------------------------------------------------------ */

static int more_symbols;         /* how often another process adds to the file */
static uint64_t symbols_claimed; /* how many it says are there in the end, over those that are */

/* Ten times as many as there are, so that the file never has room for them before. The
 * engine does it so: the texts, and then their number. */
static void add_symbols(const char *path)
{
    if (!more_symbols) return;
    more_symbols--;
    uint64_t count = 0;
    FILE *f = fopen(path, "r+b");
    CHECK(f && fseek(f, 4, SEEK_SET) == 0 && fread(&count, 8, 1, f) == 1 && fseek(f, 0, SEEK_END) == 0);
    for (uint64_t i = 0, n = 10 * count; i < n; i++, count++) {
        char text[24];
        uint32_t len = (uint32_t)snprintf(text, sizeof text, "%" PRIu64, count);
        CHECK(fwrite(&len, 4, 1, f) == 1 && fwrite(text, 1, len, f) == len);
    }
    if (!more_symbols) count += symbols_claimed;
    CHECK(fseek(f, 4, SEEK_SET) == 0 && fwrite(&count, 8, 1, f) == 1 && fclose(f) == 0);
}

/* A reader that has the size from before, and the number from after, looks again. */
static void symbols_added(void)
{
    static const int counts[] = {1, 11, 121};
    ray_runtime_t *rt = start();
    char root[1024], path[1100];
    zt_sized = add_symbols;
    for (int cut = 0; cut < 2; cut++)
        for (int times = 0; times < 3; times++) {
            snprintf(root, sizeof root, "%s_%d_%d", tmp_path("symbols"), cut, times);
            snprintf(path, sizeof path, "%s/.sym", root);
            CHECK(ray_mkdir(root) == RAY_OK);
            FILE *f = fopen(path, "wb");
            CHECK(f && fwrite("STRL\1\0\0\0\0\0\0\0\1\0\0\0a", 1, 17, f) == 17 && fclose(f) == 0);
            more_symbols = times;
            symbols_claimed = cut ? 1000000 : 0;
            ray_sym_domain_t *dom = NULL;
            ray_t *no = zuray_open_symbols(root, &dom);
            if (cut && times) {
                /* It says so, though the file has grown while it looked. */
                CHECK(no && strstr(ray_err_msg(no), "is cut short") && !dom);
            } else {
                if (no) say("  added %d times: %s\n", times, ray_err_msg(no));
                CHECK(!no && dom && more_symbols == 0 && ray_sym_domain_count(dom) == counts[times]);
            }
            if (no) ray_error_free(no);
            if (dom) ray_sym_domain_release(dom);
            ray_splay_remove_tree(root);
        }
    ray_runtime_destroy(rt);
}

/* ---- main --------------------------------------------------------------- */

static const test_case cases[] = {
    CASE(text_order), CASE(text_lengths), CASE(text_without_memory), CASE(text_real_file), CASE(text_worker),
    CASE(text_println), CASE(threads_take_no_signals), CASE(map_while_writing), CASE(directories_above), CASE(symbols_being_added), CASE(rename_over_a_reader), CASE(fatal_hook), CASE(fatal_register_sym_vec),
    CASE(fatal_register_list), CASE(fatal_register_dict), CASE(fatal_register_bind),
    CASE(fatal_register_bind_flat), CASE(fatal_register_ilike), CASE(fatal_register_fn),
    CASE(fatal_start_no_memory), CASE(fatal_heap_merge),
    CASE(fatal_sym_audit), CASE(retire_append), CASE(retire_batch), CASE(retire_extend),
    CASE(text_aggregates), CASE(group_ends), CASE(group_by_timespan), CASE(cancel_asof), CASE(cancel_window),
    CASE(join_times), CASE(joins_refused), CASE(window_values),
    CASE(symbols_added), CASE(exit_refused), CASE(networking_refused), CASE(version)};

int main(int argc, char **argv)
{
    return run_case(argc, argv, cases, sizeof cases / sizeof *cases);
}
