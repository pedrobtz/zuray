/* The only file that sees both R and the engine: the runtime, the calls into
 * it, the handles R holds, and the copies between R's vectors and the engine's.
 * The conversion itself is in zuray_convert.c, without R.
 *
 * Every call into the engine goes through call_engine(), which refuses what
 * must not run, listens for Ctrl-C meanwhile, prints what the engine wrote
 * once it has returned, and says how the call failed. No R function is called
 * with an engine frame on the stack, except in on_progress(), where a jump
 * cannot get out.
 *
 * A failure goes back to R as a value, which engine_value() in
 * R/conditions.R raises as a classed condition. */
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h> /* before R's Boolean.h, which undoes its TRUE and FALSE */
#else
#include <signal.h>
#endif

#define R_NO_REMAP
#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Riconv.h>
#include <R_ext/Visibility.h>

#include <rayforce.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "core/crc32.h"
#include "core/pool.h"
#include "core/qstats.h"
#include "lang/env.h"
#include "lang/eval.h"
#include "lang/format.h"
#include "lang/parse.h"
#include "mem/heap.h"
#include "store/fileio.h"
#include "table/sym.h"
#include "table/table.h"
#include "zuray_convert.h"
#include "zuray_store.h"

/* ---- state -------------------------------------------------------------- */

/* What a handle's external pointer points to. */
typedef struct handle {
    ray_t *obj;          /* owned */
    unsigned long life;  /* the runtime it came from */
    struct handle *next; /* in engine.waiting */
} handle;

static struct {
    ray_runtime_t *rt;   /* NULL before the first use and after .onUnload() */
    unsigned long life;  /* counts the runtimes started */
    long pid;            /* the process that loaded the package */
    int threads;         /* the caller's included; 0: as many as there are CPUs */
    int busy;            /* a call into the engine is running */
    handle *waiting;     /* dropped while it was, and released after it */
    size_t handles;      /* external pointers R has yet to finalise */
} engine;

/* ---- failures ----------------------------------------------------------- */

/* list(kind, code, message). `kind` makes the class; `code` is the engine's
 * own, or "". */
static SEXP failure(const char *kind, const char *code, const char *message)
{
    static const char *names[] = {"kind", "code", "message", ""};
    SEXP x = PROTECT(Rf_mkNamed(VECSXP, names));
    SET_VECTOR_ELT(x, 0, Rf_mkString(kind));
    SET_VECTOR_ELT(x, 1, Rf_mkString(code));
    SET_VECTOR_ELT(x, 2, Rf_ScalarString(Rf_mkCharCE(message, CE_UTF8)));
    Rf_setAttrib(x, R_ClassSymbol, Rf_mkString("zuray_failure"));
    UNPROTECT(1);
    return x;
}

static SEXP fatal_failure(void) { return failure("fatal", "", zuray_fatal_message()); }

/* Why the engine is lost to this process, or NULL. The process comes first: in
 * a forked child not even the engine's memory may be read. */
static SEXP loss(void)
{
    if ((long)getpid() != engine.pid)
        return failure("fork", "", "the engine does not run in a forked process");
    return zuray_fatal_message() ? fatal_failure() : NULL;
}

/* Why nothing may call the engine now, or NULL. */
static SEXP refusal(void)
{
    SEXP no = loss();
    if (!no && engine.busy) no = failure("busy", "", "the engine is running another query");
    return no;
}

/* ---- text --------------------------------------------------------------- */

/* Print what the engine wrote. Never with an engine call below us: printing in
 * R can jump. Each piece is in R's memory by then, so a jump leaks nothing, and
 * the rest stays queued for the next call. A piece that R has no memory for is
 * freed by the next call. */
static void print_engine_text(void)
{
    static zuray_text *held;
    free(held);
    held = NULL;
    zuray_text *t;
    while ((t = zuray_text_take())) {
        held = t;
        size_t len = t->len;
        int is_stderr = t->is_stderr;
        const void *vmax = vmaxget();
        char *copy = len < R_XLEN_T_MAX ? R_alloc(len + 1, 1) : NULL;
        if (copy) {
            memcpy(copy, t->text, len);
            copy[len] = '\0';
        }
        held = NULL;
        free(t);
        /* A NUL ends a C string: print what lies on each side of it. */
        for (size_t i = 0; copy && i < len; i += strlen(copy + i) + 1) {
            if (is_stderr) REprintf("%s", copy + i); else Rprintf("%s", copy + i);
        }
        vmaxset(vmax);
    }
}

/* ---- threads and the runtime -------------------------------------------- */

/* As many as there are CPUs, but no more than the engine has counters for. */
static int thread_count(void)
{
    if (ray_pool_live()) return (int)ray_pool_size();
    if (engine.threads) return engine.threads;
    uint32_t n = ray_pool_default_total();
    return n < RAY_QS_MAX_WORKERS ? (int)n : (int)RAY_QS_MAX_WORKERS;
}

static void stop_engine(void)
{
    ray_pool_destroy();
    ray_runtime_destroy(engine.rt);
    engine.rt = NULL;
}

/* Start the engine unless it runs. Returns NULL, or why it did not start. */
static SEXP start_engine(void)
{
    if (engine.rt) return NULL;
    int n = thread_count();
    engine.life++;
    engine.rt = ray_runtime_create(0, NULL);
    ray_err_t err = engine.rt ? ray_pool_init_total((uint32_t)n) : RAY_ERR_OOM;
    if (engine.rt && (err != RAY_OK || zuray_fatal_message())) stop_engine();
    print_engine_text();
    if (zuray_fatal_message()) return fatal_failure();
    if (err != RAY_OK) return failure("engine", ray_err_code_str(err), "the engine did not start");
    return NULL;
}

/* ---- Ctrl-C ------------------------------------------------------------- */

static atomic_int stop_requested;
static atomic_int stop_held; /* the engine is not to hear of it yet */

/* Safe in a signal handler and on any thread. */
static void request_stop(void)
{
    atomic_store(&stop_requested, 1);
    if (!atomic_load(&stop_held)) ray_request_interrupt();
}

static int test_stop_held; /* for a test: Ctrl-C at the start of the next hold */

/* For what must not end halfway. The call still counts as interrupted. */
static void hold_stop(int on)
{
    atomic_store(&stop_held, on);
    if (on && test_stop_held) {
        test_stop_held = 0;
        request_stop();
    }
}

#if defined(_WIN32)
/* Windows calls this on a thread of its own. TRUE: R's handler does not see
 * the event too, and so does not interrupt whatever runs next. */
static BOOL WINAPI on_ctrl(DWORD event)
{
    if (event != CTRL_C_EVENT && event != CTRL_BREAK_EVENT) return FALSE;
    request_stop();
    return TRUE;
}
static void take_ctrl_c(void) { SetConsoleCtrlHandler(on_ctrl, TRUE); }
static void return_ctrl_c(void) { SetConsoleCtrlHandler(on_ctrl, FALSE); }
#else
/* A process started in the background ignores SIGINT, and R leaves it so. Then
 * a Ctrl-C is meant for another process, and a query does not hear it either. */
static struct sigaction r_sigint;
static void on_sigint(int sig) { (void)sig; request_stop(); }
static void take_ctrl_c(void)
{
    struct sigaction ours;
    memset(&ours, 0, sizeof ours);
    ours.sa_handler = on_sigint;
    sigemptyset(&ours.sa_mask);
    ours.sa_flags = SA_RESTART; /* the engine's own reads and waits go on */
    sigaction(SIGINT, NULL, &r_sigint);
    if (r_sigint.sa_handler != SIG_IGN) sigaction(SIGINT, &ours, NULL);
}
static void return_ctrl_c(void) { sigaction(SIGINT, &r_sigint, NULL); }
#endif

static void check_interrupt(void *data) { (void)data; R_CheckUserInterrupt(); }

static void run_hook(void *hook)
{
    SEXP call = PROTECT(Rf_lang1(hook));
    Rf_eval(call, R_BaseEnv);
    UNPROTECT(1);
}

/* The engine calls this on the main thread, at most every 50 ms, while a query
 * runs. It hears the interrupts that are not signals, such as the stop button
 * of a graphical console. R runs event handlers and finalisers here, which is
 * why calls and finalisers look at engine.busy. */
static void on_progress(const ray_progress_t *progress, void *hook)
{
    (void)progress;
    if (hook) R_ToplevelExec(run_hook, hook);
    if (!atomic_load(&stop_requested) && !R_ToplevelExec(check_interrupt, NULL)) request_stop();
}

/* ---- handles ------------------------------------------------------------ */

/* Release what a handle held. In another process, after a fatal error, or when
 * its engine has stopped, that must be left alone. */
static void free_handle(handle *h)
{
    if (h->obj && (long)getpid() == engine.pid && !zuray_fatal_message() && engine.rt &&
        h->life == engine.life)
        ray_release(h->obj);
    R_Free(h);
}

/* Take it from the external pointer, and free it now or when the running query
 * has ended. Does nothing the second time. */
static void drop_handle(SEXP x)
{
    handle *h = R_ExternalPtrAddr(x);
    if (!h) return;
    R_ClearExternalPtr(x);
    if (engine.busy) {
        h->next = engine.waiting;
        engine.waiting = h;
    } else
        free_handle(h);
}

static void finalize_handle(SEXP x)
{
    drop_handle(x);
    engine.handles--;
}

/* An empty handle. It exists before the call that fills it, so that a jump
 * after the call loses nothing. */
static SEXP new_handle(void)
{
    SEXP x = PROTECT(R_MakeExternalPtr(NULL, R_NilValue, R_NilValue));
    R_RegisterCFinalizerEx(x, finalize_handle, FALSE);
    Rf_setAttrib(x, R_ClassSymbol, Rf_mkString("zuray_handle"));
    R_SetExternalPtrAddr(x, R_Calloc(1, handle));
    engine.handles++;
    UNPROTECT(1);
    return x;
}

static ray_t *held(SEXP x) { return ((handle *)R_ExternalPtrAddr(x))->obj; }

/* Why the handle cannot be used, or NULL. */
static SEXP handle_refusal(SEXP x)
{
    handle *h = TYPEOF(x) == EXTPTRSXP ? R_ExternalPtrAddr(x) : NULL;
    if (!h) return failure("handle", "", "the handle was released, or is from another session");
    if (!engine.rt || h->life != engine.life)
        return failure("handle", "", "the engine that made the handle has stopped");
    return NULL;
}

/* ---- calls into the engine ---------------------------------------------- */

/* Run `fn(data)` with the engine and put its answer in the handle `x`, or
 * expect none when `x` is NULL. `fn` calls no R function and returns an owned
 * value, an owned error or NULL. Returns NULL, or the failure, and then `x`
 * holds nothing, unless the engine was not called at all. */
typedef ray_t *(*engine_fn)(void *data);
static SEXP call_engine(engine_fn fn, void *data, SEXP x, SEXP during, SEXP after)
{
    SEXP no = refusal();
    if (!no) no = start_engine();
    if (no) return no;

    engine.busy = 1;
    atomic_store(&stop_requested, 0);
    ray_clear_interrupt(); /* one that came too late for an earlier call */
    ray_progress_set_callback(on_progress, during == R_NilValue ? NULL : during, 1, 50);
    take_ctrl_c();

    ray_t *res = fn(data);
    ray_progress_end(); /* a copy's; ray_eval() has ended its own */

    if (after != R_NilValue) R_ToplevelExec(run_hook, after);
    return_ctrl_c();
    ray_progress_set_callback(NULL, NULL, 1, 50);
    ray_clear_interrupt();
    engine.busy = 0;
    int stopped = atomic_load(&stop_requested);

    /* The engine's error, out of its memory: at most 7 and 255 bytes. */
    char code[16] = "", message[512] = "";
    int failed = res && RAY_IS_ERR(res);
    if (failed) {
        const char *s = ray_err_code(res);
        if (s) strncat(code, s, sizeof code - 1);
        if ((s = ray_err_msg(res))) strncat(message, s, sizeof message - 1);
        ray_error_free(res);
        res = NULL;
    }
    if (x) {
        handle *h = R_ExternalPtrAddr(x);
        h->obj = res;
        h->life = engine.life;
    }
    while (engine.waiting) {
        handle *w = engine.waiting;
        engine.waiting = w->next;
        free_handle(w);
    }

    /* R's functions from here on. */
    int lost = zuray_text_lost();
    print_engine_text();
    int fatal = zuray_fatal_message() != NULL;
    if (x && (fatal || stopped || failed || lost)) drop_handle(x);
    if (fatal) return fatal_failure();
    /* Whatever came back: a cancelled query can return a wrong table. */
    if (stopped) return failure("interrupt", "", "the query was interrupted");
    if (failed) return failure("engine", code, message);
    if (lost) return failure("engine", "oom", "there was no memory for text that the engine printed");
    return NULL;
}

/* call_engine() without the tests' hooks. */
static SEXP run_engine(engine_fn fn, void *data, SEXP x)
{
    return call_engine(fn, data, x, R_NilValue, R_NilValue);
}

/* Why `x` cannot be used in a call now, or NULL. */
static SEXP use_refusal(SEXP x)
{
    SEXP no = refusal();
    return no ? no : handle_refusal(x);
}

/* ---- columns, R to engine ----------------------------------------------- */

/* list(reason, row) for a value the other side cannot hold: R/convert.R raises
 * it with the column's name. `row` counts from 0. */
static SEXP misfit(const char *reason, int64_t row)
{
    static const char *names[] = {"reason", "row", ""};
    SEXP x = PROTECT(Rf_mkNamed(VECSXP, names));
    SET_VECTOR_ELT(x, 0, Rf_mkString(reason));
    SET_VECTOR_ELT(x, 1, Rf_ScalarReal((double)row + 1));
    Rf_setAttrib(x, R_ClassSymbol, Rf_mkString("zuray_misfit"));
    UNPROTECT(1);
    return x;
}

static const char *const reasons[] = {
    [ZURAY_NA] = "na", [ZURAY_INFINITE] = "infinite", [ZURAY_FRACTION] = "fraction",
    [ZURAY_RANGE] = "range", [ZURAY_EMPTY] = "empty", [ZURAY_ENCODING] = "encoding",
    [ZURAY_CALENDAR] = "calendar", [ZURAY_INVALID] = "invalid"};

/* The kinds as R/convert.R names them, in the order of zuray_kind. */
static zuray_kind kind_of(SEXP kind)
{
    static const char *const names[] = {"logical", "integer", "double", "integer64", "date",
        "datetime", "duration", "time", "symbol", "string", "zt_date", "zt_instant", "zt_time",
        "zt_duration"};
    const char *s = CHAR(STRING_ELT(kind, 0));
    for (int i = 0; i < (int)(sizeof names / sizeof *names); i++)
        if (strcmp(s, names[i]) == 0) return (zuray_kind)i;
    Rf_error("no kind '%s'", s); /* a mistake in this package */
}

/* The values in a column. Only a duration of zutempo's is a list. */
static R_xlen_t rows_of(SEXP x)
{
    return TYPEOF(x) == VECSXP ? XLENGTH(VECTOR_ELT(x, 0)) : XLENGTH(x);
}

/* The `_RO` pointers may allocate, for an ALTREP vector, and raise R errors. What
 * they allocate belongs to the vector, so it lasts as long as `x` does. */
static zuray_source source_of(SEXP x, zuray_kind kind, SEXP scale, SEXP lossy)
{
    zuray_source src = {.kind = kind, .is_int = TYPEOF(x) != REALSXP,
                        .lossy = Rf_asLogical(lossy) == TRUE, .scale = Rf_asReal(scale)};
    switch (TYPEOF(x)) {
    case REALSXP: src.data = REAL_RO(x); break;
    case LGLSXP: src.data = LOGICAL_RO(x); break;
    case CPLXSXP: src.data = COMPLEX_RO(x); break;
    case VECSXP: /* R/convert.R has checked it: this is for a mistake there */
        for (int f = 0; f < ZURAY_FIELDS; f++) {
            SEXP field = VECTOR_ELT(x, f);
            if (XLENGTH(field) != rows_of(x)) Rf_error("the fields of a duration differ in length");
            src.fields[f] = REAL_RO(field);
        }
        break;
    default: src.data = INTEGER_RO(x);
    }
    return src;
}

/* A string of the session's own encoding in UTF-8, or NULL. Not with
 * Rf_translateCharUTF8(), which writes a byte that is no character as <e9>. */
static const char *native_to_utf8(const char *s)
{
    size_t left = strlen(s), room = 4 * left;
    char *out = R_alloc(room + 1, 1), *end = out;
    void *cd = Riconv_open("UTF-8", "");
    if (cd == (void *)-1) return NULL;
    size_t failed = Riconv(cd, &s, &left, &end, &room);
    Riconv_close(cd);
    *end = '\0';
    return failed == (size_t)-1 || left ? NULL : out;
}

/* One string as the engine takes it; 0 when it has no form in UTF-8. */
static int text_in(SEXP s, zuray_text_in *out)
{
    memset(out, 0, sizeof *out);
    if (s == NA_STRING) return 1;
    out->s = CHAR(s);
    out->lasting = 1;
    cetype_t encoding = Rf_getCharCE(s);
    if (encoding == CE_BYTES) return 0;
    if (encoding != CE_UTF8) {
        const char *utf8 = Rf_translateCharUTF8(s);
        if (utf8 != out->s) {
            out->lasting = 0; /* in memory that the next chunk uses again */
            out->s = encoding == CE_NATIVE ? native_to_utf8(out->s) : utf8;
            if (!out->s) return 0;
        }
    }
    out->len = out->lasting ? (uint32_t)LENGTH(s) : (uint32_t)strlen(out->s);
    return 1;
}

/* Rows of text that go to the engine, or come from it, in one call. */
#define TEXT_CHUNK 65536

/* The first string the engine cannot hold, as a misfit, or NULL. */
static SEXP check_text(SEXP x, int lossy)
{
    const SEXP *s = STRING_PTR_RO(x);
    R_xlen_t n = XLENGTH(x);
    /* Strings that passed, by address: most columns repeat them. */
    const void **passed = (const void **)R_alloc(ZURAY_CACHE, sizeof *passed);
    memset(passed, 0, ZURAY_CACHE * sizeof *passed);
    for (R_xlen_t i = 0; i < n; i++) {
        if (i % TEXT_CHUNK == 0) R_CheckUserInterrupt();
        size_t at = zuray_cache_slot(s[i]);
        if (s[i] == NA_STRING || passed[at] == s[i]) continue;
        const void *vmax = vmaxget();
        zuray_text_in text;
        zuray_reason why = !text_in(s[i], &text) || !zuray_is_utf8(text.s, text.len) ? ZURAY_ENCODING
                           : text.len == 0 && !lossy ? ZURAY_EMPTY : ZURAY_OK;
        vmaxset(vmax);
        if (why) return misfit(reasons[why], i);
        passed[at] = s[i];
    }
    return NULL;
}

/* NULL, or the first value of the column that the engine cannot hold. Nothing
 * reaches the engine: a refused table must leave nothing there, and a symbol
 * stays for good. */
static SEXP zuray_column_check(SEXP x, SEXP kind, SEXP scale, SEXP lossy)
{
    zuray_kind k = kind_of(kind);
    if (TYPEOF(x) == STRSXP) {
        SEXP bad = check_text(x, Rf_asLogical(lossy) == TRUE);
        return bad ? bad : R_NilValue;
    }
    zuray_source src = source_of(x, k, scale, lossy);
    R_xlen_t n = rows_of(x);
    for (R_xlen_t done = 0; done < n;) {
        R_xlen_t m = n - done < 1000000 ? n - done : 1000000;
        zuray_reason why;
        int64_t bad = zuray_check(&src, done, m, &why);
        if (bad >= 0) return misfit(reasons[why], bad);
        done += m;
        R_CheckUserInterrupt();
    }
    return R_NilValue;
}

typedef struct {
    ray_t *v;                  /* what the calls before this one made, or NULL */
    zuray_kind kind;
    int64_t total;             /* rows of the column */
    int64_t n;                 /* rows of this call */
    const zuray_source *src;   /* one of these two */
    const zuray_text_in *text;
    zuray_cache *cache;
} copy_in;

static ray_t *copy_rows_in(void *data)
{
    copy_in *job = data;
    ray_t *v = job->v ? job->v : zuray_new_vector(job->kind, job->total);
    if (RAY_IS_ERR(v)) return v;
    ray_t *bad = job->src ? zuray_fill_vector(v, job->src, job->n)
                          : zuray_fill_text(&v, job->text, job->n, job->cache);
    if (!bad) return v;
    ray_release(v);
    return bad;
}

/* A handle to an engine vector with the values of a checked column. */
static SEXP zuray_column_in(SEXP x, SEXP kind, SEXP scale, SEXP lossy)
{
    SEXP v = PROTECT(new_handle());
    copy_in job = {.kind = kind_of(kind), .total = rows_of(x)};
    if (TYPEOF(x) != STRSXP) {
        zuray_source src = source_of(x, job.kind, scale, lossy);
        job.src = &src;
        job.n = job.total;
        SEXP no = run_engine(copy_rows_in, &job, v);
        UNPROTECT(1);
        return no ? no : v;
    }
    /* Reading R's strings can allocate and jump, so it takes turns with the
     * engine, and the handle owns the vector meanwhile. */
    const SEXP *s = STRING_PTR_RO(x);
    size_t room = (size_t)(job.total < TEXT_CHUNK ? job.total : TEXT_CHUNK);
    zuray_text_in *text = (zuray_text_in *)R_alloc(room + 1, sizeof *text);
    job.text = text;
    job.cache = (zuray_cache *)R_alloc(1, sizeof *job.cache);
    memset(job.cache, 0, sizeof *job.cache);
    int64_t done = 0;
    do {
        const void *vmax = vmaxget();
        job.n = job.total - done < TEXT_CHUNK ? job.total - done : TEXT_CHUNK;
        for (int64_t i = 0; i < job.n; i++)
            if (!text_in(s[done + i], text + i)) Rf_error("a string changed while it was copied");
        SEXP no = run_engine(copy_rows_in, &job, v);
        vmaxset(vmax);
        if (no) {
            PROTECT(no);
            drop_handle(v); /* the rows copied before */
            UNPROTECT(2);
            return no;
        }
        job.v = held(v);
        done += job.n;
        R_CheckUserInterrupt();
    } while (done < job.total);
    UNPROTECT(1);
    return v;
}

/* ---- tables ------------------------------------------------------------- */

/* An empty handle for a table. `template` is what as.data.frame() puts back that
 * the engine does not hold. */
static SEXP new_table_handle(SEXP template)
{
    SEXP x = PROTECT(new_handle());
    R_SetExternalPtrProtected(x, template);
    SEXP class = PROTECT(Rf_allocVector(STRSXP, 2));
    SET_STRING_ELT(class, 0, Rf_mkChar("zuray_table"));
    SET_STRING_ELT(class, 1, Rf_mkChar("zuray_handle"));
    Rf_setAttrib(x, R_ClassSymbol, class);
    UNPROTECT(2);
    return x;
}

typedef struct { int n; const char **names; ray_t **cols; } table_in;

static ray_t *make_table(void *data)
{
    table_in *in = data;
    ray_t *t = ray_table_new(in->n);
    for (int i = 0; t && !RAY_IS_ERR(t) && i < in->n; i++) {
        int64_t id = ray_sym_intern(in->names[i], strlen(in->names[i]));
        if (id < 0) {
            ray_release(t);
            t = NULL;
        } else
            t = ray_table_add_col(t, id, in->cols[i]); /* takes t, retains the column */
    }
    return t ? t : ray_error("oom", NULL);
}

/* A handle to a table of the columns whose handles are given. */
static SEXP zuray_table_new(SEXP columns, SEXP names, SEXP template)
{
    SEXP no = refusal();
    if (no) return no;
    table_in in = {.n = LENGTH(columns)};
    in.names = (const char **)R_alloc((size_t)in.n + 1, sizeof *in.names);
    in.cols = (ray_t **)R_alloc((size_t)in.n + 1, sizeof *in.cols);
    for (int i = 0; i < in.n; i++) {
        SEXP column = VECTOR_ELT(columns, i);
        if ((no = handle_refusal(column))) return no;
        in.cols[i] = held(column);
        in.names[i] = Rf_translateCharUTF8(STRING_ELT(names, i));
    }
    SEXP x = PROTECT(new_table_handle(template));
    no = run_engine(make_table, &in, x);
    UNPROTECT(1);
    return no ? no : x;
}

/* The engine's name for what a handle holds: that of a vector's elements for a
 * vector and for a single value. "NULL" for the null object. */
static SEXP zuray_value_type(SEXP x)
{
    SEXP no = use_refusal(x);
    if (no) return no;
    ray_t *v = held(x);
    if (!v || RAY_IS_NULL(v)) return Rf_mkString("NULL");
    zuray_view w;
    return Rf_mkString(ray_type_name(zuray_view_of(v, &w) ? w.type : v->type));
}

/* A string of the engine's in R, or NULL when R has none for it: a NUL byte
 * has no place there. One that is not UTF-8 is marked as bytes. */
static SEXP text_out(const zuray_text_out *t)
{
    if (!t->s) return NA_STRING;
    if (t->len > INT_MAX || memchr(t->s, 0, t->len)) return NULL;
    return Rf_mkCharLenCE(t->s, (int)t->len, zuray_is_utf8(t->s, t->len) ? CE_UTF8 : CE_BYTES);
}

typedef struct {
    ray_t *table;
    int64_t n;
    int64_t rows;
    zuray_text_out *names; /* NULL: count the columns only */
    const char **types;
} table_info;

static ray_t *read_table_info(void *data)
{
    table_info *info = data;
    if (info->table->type != RAY_TABLE)
        return ray_error("type", "expected a table, got %s", ray_type_name(info->table->type));
    info->n = ray_table_ncols(info->table);
    info->rows = ray_table_nrows(info->table);
    for (int64_t i = 0; info->names && i < info->n; i++) {
        ray_t *s = ray_sym_str(ray_table_col_name(info->table, i));
        info->names[i].s = s ? ray_str_ptr(s) : "";
        info->names[i].len = s ? ray_str_len(s) : 0;
        /* A constant: ray_type_name() has a buffer for a column in parts only. */
        info->types[i] = ray_type_name(zuray_column_type(info->table, i));
    }
    return NULL;
}

/* list(names, types, rows, template) of the table a handle holds. */
static SEXP zuray_table_info(SEXP x)
{
    static const char *fields[] = {"names", "types", "rows", "template", ""};
    SEXP no = use_refusal(x);
    if (no) return no;
    table_info info = {.table = held(x)};
    if ((no = run_engine(read_table_info, &info, NULL))) return no;
    info.names = (zuray_text_out *)R_alloc((size_t)info.n + 1, sizeof *info.names);
    info.types = (const char **)R_alloc((size_t)info.n + 1, sizeof *info.types);
    if ((no = run_engine(read_table_info, &info, NULL))) return no;

    SEXP out = PROTECT(Rf_mkNamed(VECSXP, fields));
    SEXP names = SET_VECTOR_ELT(out, 0, Rf_allocVector(STRSXP, info.n));
    SEXP types = SET_VECTOR_ELT(out, 1, Rf_allocVector(STRSXP, info.n));
    for (int64_t i = 0; i < info.n; i++) {
        SEXP name = text_out(info.names + i);
        if (!name) {
            UNPROTECT(1);
            return misfit("name", i);
        }
        SET_STRING_ELT(names, i, name);
        SET_STRING_ELT(types, i, Rf_mkChar(info.types[i]));
    }
    SET_VECTOR_ELT(out, 2, Rf_ScalarReal((double)info.rows));
    SET_VECTOR_ELT(out, 3, R_ExternalPtrProtected(x));
    UNPROTECT(1);
    return out;
}

/* ---- columns, engine to R ----------------------------------------------- */

typedef struct { ray_t *v; int column; } pick;

/* The value itself for column 0, else that column of a table. Encoded columns
 * are decoded here, and those in partitions put together. */
static ray_t *pick_vector(void *data)
{
    pick *p = data;
    if (p->column) return zuray_flat_column(p->v, p->column - 1);
    ray_retain(p->v);
    return p->v;
}

typedef struct { const zuray_view *w; void *out; } copy_out;

static ray_t *copy_rows_out(void *data)
{
    copy_out *job = data;
    return zuray_read(job->w, job->out, NA_INTEGER, NA_REAL);
}

typedef struct { const zuray_view *w; zuray_exact out; int64_t bad; } copy_exact;

static ray_t *copy_exact_rows(void *data)
{
    copy_exact *job = data;
    return zuray_read_exact(job->w, &job->out, NA_INTEGER, NA_REAL, &job->bad);
}

typedef struct {
    const zuray_view *w;
    int64_t from, n;
    zuray_text_out *out;
    char *guid;
} text_rows;

static ray_t *read_text_rows(void *data)
{
    text_rows *job = data;
    zuray_read_text(job->w, job->from, job->n, job->out, job->guid);
    return NULL;
}

/* The text of a view, into `out`. NULL, a failure or a misfit. */
static SEXP read_text(const zuray_view *w, SEXP out)
{
    size_t room = (size_t)(w->n < TEXT_CHUNK ? w->n : TEXT_CHUNK) + 1;
    text_rows job = {.w = w, .out = (zuray_text_out *)R_alloc(room, sizeof *job.out)};
    if (w->type == RAY_GUID) job.guid = R_alloc(room, ZURAY_GUID_TEXT);
    /* A symbol's text stays where it is, and `out` keeps the R string. */
    struct { const char *s; SEXP r; } *met = (void *)R_alloc(ZURAY_CACHE, sizeof *met);
    memset(met, 0, ZURAY_CACHE * sizeof *met);

    for (int64_t done = 0; done < w->n; done += job.n) {
        job.from = done;
        job.n = w->n - done < TEXT_CHUNK ? w->n - done : TEXT_CHUNK;
        SEXP no = run_engine(read_text_rows, &job, NULL);
        if (no) return no;
        for (int64_t i = 0; i < job.n; i++) {
            const zuray_text_out *t = job.out + i;
            size_t at = zuray_cache_slot(t->s);
            int known = w->type == RAY_SYM && t->s && met[at].s == t->s;
            SEXP s = known ? met[at].r : text_out(t);
            if (!s) return misfit("nul", done + i);
            SET_STRING_ELT(out, done + i, s);
            if (w->type == RAY_SYM) { met[at].s = t->s; met[at].r = s; }
        }
        R_CheckUserInterrupt();
    }
    return NULL;
}

/* zuint's class for signed 64-bit integers, which are bit64's too: the same bits
 * in a double. Set here and always: without a class R shows a wrong number, and
 * the result must not depend on what is installed. */
static void set_int64_class(SEXP x)
{
    SEXP class = PROTECT(Rf_allocVector(STRSXP, 2));
    SET_STRING_ELT(class, 0, Rf_mkChar("zu_int64"));
    SET_STRING_ELT(class, 1, Rf_mkChar("integer64"));
    Rf_setAttrib(x, R_ClassSymbol, class);
    UNPROTECT(1);
}

/* The dates or times of a view as zutempo stores them (its design, section 4.1),
 * without the class. Or a failure, or a misfit. */
static SEXP read_exact(const zuray_view *w)
{
    static const char *fields[] = {"years", "months", "weeks", "days", "hours", "minutes",
        "seconds", "milliseconds", "microseconds", "nanoseconds", ""};
    R_xlen_t n = (R_xlen_t)w->n;
    copy_exact job = {.w = w};
    SEXP out;
    switch (w->type) {
    case RAY_DATE:
        out = PROTECT(Rf_allocVector(INTSXP, n));
        job.out.days = INTEGER(out);
        break;
    case RAY_TIME:
        out = PROTECT(Rf_allocVector(REALSXP, n));
        job.out.ns = REAL(out);
        break;
    case RAY_TIMESTAMP:
        out = PROTECT(Rf_allocVector(CPLXSXP, n));
        job.out.instant = (double (*)[2])COMPLEX(out);
        break;
    case RAY_TIMESPAN:
        out = PROTECT(Rf_mkNamed(VECSXP, fields));
        for (int f = 0; f < ZURAY_FIELDS; f++)
            job.out.fields[f] = REAL(SET_VECTOR_ELT(out, f, Rf_allocVector(REALSXP, n)));
        break;
    default: Rf_error("zutempo has nothing for this type"); /* a mistake in this package */
    }
    SEXP no = run_engine(copy_exact_rows, &job, NULL);
    if (!no && job.bad >= 0) no = misfit("range", job.bad);
    UNPROTECT(1);
    return no ? no : out;
}

/* The R vector of a value, or of a column of a table; with `exact`, dates and
 * times are zutempo's. They have no class yet: that is for R/convert.R, which
 * knows the type from zuray_value_type() or zuray_table_info(). */
static SEXP zuray_vector_out(SEXP x, SEXP column, SEXP exact)
{
    static const SEXPTYPE storage[] = {[ZURAY_AS_LOGICAL] = LGLSXP, [ZURAY_AS_INT] = INTSXP,
        [ZURAY_AS_DOUBLE] = REALSXP, [ZURAY_AS_INT64] = REALSXP, [ZURAY_AS_TEXT] = STRSXP};
    SEXP no = use_refusal(x);
    if (no) return no;
    /* The vector is ours while we read it: R code may run between the calls,
     * and release or change what it came from. */
    SEXP v = PROTECT(new_handle());
    pick job = {held(x), INTEGER(column)[0]};
    no = run_engine(pick_vector, &job, v);
    zuray_view w;
    if (!no && !zuray_view_of(held(v), &w)) no = misfit("type", 0);
    if (no) {
        UNPROTECT(1);
        return no;
    }
    if (Rf_asLogical(exact) == TRUE) {
        SEXP res = PROTECT(read_exact(&w));
        drop_handle(v);
        UNPROTECT(2);
        return res;
    }
    zuray_r_storage as = zuray_storage(w.type);
    SEXP out = PROTECT(Rf_allocVector(storage[as], (R_xlen_t)w.n));
    if (as == ZURAY_AS_INT64) set_int64_class(out);
    if (as == ZURAY_AS_TEXT)
        no = read_text(&w, out);
    else {
        copy_out rows = {&w, as == ZURAY_AS_LOGICAL ? (void *)LOGICAL(out)
                             : as == ZURAY_AS_INT ? (void *)INTEGER(out) : (void *)REAL(out)};
        no = run_engine(copy_rows_out, &rows, NULL);
    }
    SEXP res = PROTECT(no ? no : out);
    drop_handle(v);
    UNPROTECT(3);
    return res;
}

/* ---- tables on disk ----------------------------------------------------- */

/* A path or a file name, as the system takes it. */
static const char *path_of(SEXP x) { return Rf_translateChar(STRING_ELT(x, 0)); }

static const char *const *strings_of(SEXP x, const char *(*text)(SEXP))
{
    const char **out = (const char **)R_alloc((size_t)XLENGTH(x) + 1, sizeof *out);
    for (R_xlen_t i = 0; i < XLENGTH(x); i++) out[i] = text(STRING_ELT(x, i));
    return out;
}

static zuray_bytes bytes_of(SEXP x)
{
    return x == R_NilValue ? (zuray_bytes){0} : (zuray_bytes){RAW(x), (size_t)XLENGTH(x)};
}

typedef struct { const char *dir; char files[1024]; } store_dir;

static ray_t *find_files(void *data)
{
    store_dir *job = data;
    return zuray_store_dir(job->dir, job->files, sizeof job->files);
}

/* Where the files of the splayed table in `dir` are. */
static SEXP zuray_splayed_dir(SEXP dir)
{
    store_dir job = {.dir = path_of(dir)};
    SEXP no = run_engine(find_files, &job, NULL);
    return no ? no : Rf_mkString(job.files);
}

typedef struct { const char *dir, *files; int deep; } splayed_open;

static ray_t *open_splayed(void *data)
{
    splayed_open *job = data;
    return zuray_open_splayed(job->dir, job->files, job->deep);
}

static SEXP zuray_splayed_open(SEXP dir, SEXP files, SEXP deep)
{
    splayed_open job = {path_of(dir), path_of(files), LOGICAL(deep)[0]};
    SEXP x = PROTECT(new_table_handle(R_NilValue));
    SEXP no = run_engine(open_splayed, &job, x);
    UNPROTECT(1);
    return no ? no : x;
}

static ray_t *open_parted(void *data) { return zuray_open_parted(data); }

/* `keys` is a handle to the dates of the directories `dirs`, and `place` the number
 * of columns before theirs. */
static SEXP zuray_parted_open(SEXP root, SEXP table, SEXP dirs, SEXP keys, SEXP key, SEXP place,
                              SEXP deep)
{
    SEXP no = use_refusal(keys);
    if (no) return no;
    zuray_parted job = {.root = path_of(root), .table = path_of(table), .n = XLENGTH(dirs),
        .dirs = strings_of(dirs, Rf_translateChar), .keys = held(keys),
        .key = Rf_translateCharUTF8(STRING_ELT(key, 0)), .place = INTEGER(place)[0],
        .deep = LOGICAL(deep)[0]};
    SEXP x = PROTECT(new_table_handle(R_NilValue));
    no = run_engine(open_parted, &job, x);
    UNPROTECT(1);
    return no ? no : x;
}

/* What as.data.frame() puts back on an opened table. */
static SEXP zuray_table_template(SEXP x, SEXP template)
{
    R_SetExternalPtrProtected(x, template);
    return x;
}

/* Of the table that a handle holds, one of its columns or all of them renamed, and
 * with none in parts. */
typedef struct { ray_t *table; const char *const *names; } named_table;

static ray_t *name_table(void *data)
{
    named_table *job = data;
    ray_t *flat = zuray_flat_table(job->table);
    if (RAY_IS_ERR(flat)) return flat;
    ray_t *t = zuray_renamed(flat, job->names);
    ray_release(flat);
    return t;
}

static SEXP zuray_table_named(SEXP x, SEXP names)
{
    SEXP no = use_refusal(x);
    if (no) return no;
    named_table job = {held(x), strings_of(names, Rf_translateCharUTF8)};
    SEXP out = PROTECT(new_handle());
    no = run_engine(name_table, &job, out);
    UNPROTECT(1);
    return no ? no : out;
}

/* The lock of a store. R gives it back with zuray_store_unlock(), or the collector does. */
typedef struct { ray_fd_t fd; long pid; } store_lock;

static void let_go(SEXP x)
{
    store_lock *lock = R_ExternalPtrAddr(x);
    if (!lock) return;
    /* A fork has the same open file, so to unlock it there would unlock it here. */
    if (lock->pid == (long)getpid()) zuray_unlock_store(lock->fd); else ray_file_close(lock->fd);
    R_ClearExternalPtr(x);
    R_Free(lock);
}

typedef struct { const char *root; ray_fd_t *fd; } lock_job;

static ray_t *lock_store(void *data)
{
    lock_job *job = data;
    return zuray_lock_store(job->root, job->fd);
}

static SEXP zuray_store_lock(SEXP root)
{
    const char *path = path_of(root);
    SEXP x = PROTECT(R_MakeExternalPtr(NULL, R_NilValue, R_NilValue));
    R_RegisterCFinalizerEx(x, let_go, FALSE);
    store_lock *lock = R_Calloc(1, store_lock);
    *lock = (store_lock){RAY_FD_INVALID, (long)getpid()};
    R_SetExternalPtrAddr(x, lock);
    SEXP no = run_engine(lock_store, &(lock_job){path, &lock->fd}, NULL);
    if (no) let_go(x); /* it can have it although Ctrl-C came */
    UNPROTECT(1);
    return no ? no : x;
}

static SEXP zuray_store_unlock(SEXP x)
{
    let_go(x);
    return R_NilValue;
}

typedef struct { ray_t *table; const char *dir; int replace; zuray_bytes record; } splayed_write;

static ray_t *write_splayed(void *data)
{
    splayed_write *job = data;
    return zuray_write_splayed(job->table, job->dir, job->replace, job->record);
}

static SEXP zuray_splayed_write(SEXP x, SEXP dir, SEXP replace, SEXP record)
{
    SEXP no = use_refusal(x);
    if (no) return no;
    splayed_write job = {held(x), path_of(dir), LOGICAL(replace)[0], bytes_of(record)};
    no = run_engine(write_splayed, &job, NULL);
    return no ? no : R_NilValue;
}

#define DAYS_1970 10957 /* from R's day zero to the engine's */

typedef struct { ray_t *table; int column; int32_t *days; int64_t n, bad; } day_list;

static ray_t *list_days(void *data)
{
    day_list *job = data;
    return zuray_store_days(job->table, job->column, job->days, &job->n, &job->bad);
}

/* The different dates in a column of a table from zuray_table_named(), in order and
 * as R's days, or a misfit. */
static SEXP zuray_table_days(SEXP x, SEXP column)
{
    SEXP no = use_refusal(x);
    if (no) return no;
    day_list job = {.table = held(x), .column = INTEGER(column)[0] - 1};
    job.days = (int32_t *)R_alloc(ZURAY_DAYS, sizeof *job.days);
    if ((no = run_engine(list_days, &job, NULL))) return no;
    if (job.bad >= 0) return misfit("day", job.bad);
    SEXP out = Rf_allocVector(INTSXP, (R_xlen_t)job.n);
    for (int64_t i = 0; i < job.n; i++) INTEGER(out)[i] = job.days[i] + DAYS_1970;
    return out;
}

static ray_t *write_parted(void *data) { return zuray_write_parted(data); }

/* `records` is list(old, pending, new), each raw or NULL. */
static SEXP zuray_parted_write(SEXP x, SEXP column, SEXP root, SEXP name, SEXP dirs, SEXP days,
                                SEXP replace, SEXP records)
{
    SEXP no = use_refusal(x);
    if (no) return no;
    int32_t *engine_days = (int32_t *)R_alloc((size_t)XLENGTH(days) + 1, sizeof *engine_days);
    for (R_xlen_t i = 0; i < XLENGTH(days); i++) engine_days[i] = INTEGER(days)[i] - DAYS_1970;
    zuray_partition_job job = {.table = held(x), .column = INTEGER(column)[0] - 1,
        .root = path_of(root), .name = path_of(name), .n = XLENGTH(dirs),
        .dirs = strings_of(dirs, Rf_translateChar), .days = engine_days,
        .replace = LOGICAL(replace)[0], .old = bytes_of(VECTOR_ELT(records, 0)),
        .pending = bytes_of(VECTOR_ELT(records, 1)), .record = bytes_of(VECTOR_ELT(records, 2)),
        .hold = hold_stop};
    no = run_engine(write_parted, &job, NULL);
    return no ? no : R_NilValue;
}

static SEXP zuray_parted_busy(SEXP root)
{
    return Rf_ScalarLogical(zuray_store_busy(path_of(root)));
}

/* A checksum of bytes, as text. */
static SEXP zuray_checksum(SEXP x)
{
    char text[9];
    snprintf(text, sizeof text, "%08x", (unsigned)ray_crc32(0, RAW(x), (size_t)XLENGTH(x)));
    return Rf_mkString(text);
}

/* ---- evaluation --------------------------------------------------------- */

typedef struct { const char *name; const char *problem; } name_check;

/* Words that the compiler and the evaluator know without a variable. */
static int is_word(const char *name)
{
    return strcmp(name, "null") == 0 || strcmp(name, "self") == 0;
}

static ray_t *check_name(void *data)
{
    name_check *job = data;
    ray_t *p = ray_parse(job->name);
    int64_t id = p && !RAY_IS_ERR(p) && p->type == -RAY_SYM && !(p->attrs & ATTR_QUOTED) ? p->i64 : -1;
    ray_t *s = id > 0 ? ray_sym_str(id) : NULL;
    int same = s && ray_str_len(s) == strlen(job->name) &&
               memcmp(ray_str_ptr(s), job->name, ray_str_len(s)) == 0;
    if (!same || ray_sym_is_dotted(id) || ray_sym_is_reserved(id)) job->problem = "syntax";
    else if (is_word(job->name) || ray_env_global_builtin(id)) job->problem = "taken";
    if (p && RAY_IS_ERR(p)) ray_error_free(p); else ray_release(p);
    return NULL;
}

/* Why Rayfall text cannot refer to a value by this name, or NULL: "syntax" when
 * it reads as something else, "taken" when it is a function or word of the
 * engine's. */
static SEXP zuray_name_problem(SEXP name)
{
    name_check job = {.name = Rf_translateCharUTF8(STRING_ELT(name, 0))};
    SEXP no = run_engine(check_name, &job, NULL);
    if (no) return no;
    return job.problem ? Rf_mkString(job.problem) : R_NilValue;
}

typedef struct {
    const char *text;
    const char *call;    /* the text as the body of a function, called */
    int n;               /* values the call names */
    const char **names;
    ray_t **values;      /* NULL for the null object */
    const int *single;   /* a vector of one that stands for its element */
} eval_in;

static ray_t *bind_value(const eval_in *in, int i)
{
    int64_t id = ray_sym_intern(in->names[i], strlen(in->names[i]));
    if (id < 0) return ray_error("oom", NULL);
    ray_t *v = in->values[i] ? in->values[i] : RAY_NULL_OBJ;
    int made = 0;
    if (in->single[i]) v = zuray_first(v, &made);
    if (RAY_IS_ERR(v)) return v;
    ray_err_t err = ray_env_let_local_rows(id, v, 0); /* retains */
    if (made) ray_release(v);
    return err == RAY_OK ? NULL : ray_error(ray_err_code_str(err), NULL);
}

/* With values, `call` is ((fn [x y] text) zuray-1 zuray-2), and the values are
 * bound to those last names in a scope that ends with this call. So the user's
 * names mean the values in the text alone: they change no variable, and a
 * function that the text calls still sees its own. */
static ray_t *eval_text(void *data)
{
    const eval_in *in = data;
    if (!in->n) return ray_eval_str(in->text);
    /* By itself first: an unbalanced text must not close the function. */
    ray_t *parsed = ray_parse(in->text);
    if (!parsed || RAY_IS_ERR(parsed)) return parsed;
    ray_release(parsed);

    int32_t depth = ray_env_scope_depth();
    ray_err_t err = ray_env_push_scope();
    if (err != RAY_OK) return ray_error(ray_err_code_str(err), NULL);
    ray_t *res = NULL;
    for (int i = 0; !res && i < in->n; i++) res = bind_value(in, i);
    if (!res) res = ray_eval_str(in->call);
    while (ray_env_scope_depth() > depth) ray_env_pop_scope();
    return res;
}

/* A handle to what the text gives. `call`, `names`, `values` (a list of handles
 * and NULLs) and `single` are eval_in's. `during` and `after` are NULL but in
 * the tests: R functions called from on_progress(), and when the query has ended
 * but Ctrl-C is still ours. */
static SEXP zuray_eval(SEXP text, SEXP call, SEXP names, SEXP values, SEXP single, SEXP during,
                       SEXP after)
{
    SEXP no = refusal();
    if (no) return no;
    eval_in in = {.text = Rf_translateCharUTF8(STRING_ELT(text, 0)),
                  .call = Rf_translateCharUTF8(STRING_ELT(call, 0)),
                  .n = LENGTH(values), .single = LOGICAL_RO(single)};
    in.names = (const char **)R_alloc((size_t)in.n + 1, sizeof *in.names);
    in.values = (ray_t **)R_alloc((size_t)in.n + 1, sizeof *in.values);
    for (int i = 0; i < in.n; i++) {
        SEXP value = VECTOR_ELT(values, i);
        in.names[i] = Rf_translateCharUTF8(STRING_ELT(names, i));
        in.values[i] = NULL;
        if (value == R_NilValue) continue;
        if ((no = handle_refusal(value))) return no;
        in.values[i] = held(value);
    }
    SEXP x = PROTECT(new_handle());
    no = call_engine(eval_text, &in, x, during, after);
    UNPROTECT(1);
    return no ? no : x;
}

static ray_t *format_value(void *v) { return ray_fmt(v, 1); }

static SEXP zuray_handle_format(SEXP x)
{
    SEXP no = use_refusal(x);
    if (no) return no;
    SEXP text = PROTECT(new_handle());
    SEXP out = run_engine(format_value, held(x), text);
    if (!out) {
        const char *p = ray_str_ptr(held(text));
        size_t n = ray_str_len(held(text));
        char *copy = R_alloc(n + 1, 1);
        for (size_t i = 0; i < n; i++) copy[i] = p[i] ? p[i] : ' '; /* R has no NUL */
        copy[n] = '\0';
        drop_handle(text);
        out = Rf_ScalarString(Rf_mkCharCE(copy, CE_UTF8));
    }
    UNPROTECT(1);
    return out;
}

/* TRUE when this call released it. Allowed during a query, as a finaliser is. */
static SEXP zuray_handle_release(SEXP x)
{
    SEXP no = loss();
    if (no) return no;
    if (handle_refusal(x)) return Rf_ScalarLogical(FALSE);
    drop_handle(x);
    return Rf_ScalarLogical(TRUE);
}

/* ---- the runtime, from R ------------------------------------------------ */

/* Only reads, so a query may be running. */
static SEXP zuray_info(void)
{
    static const char *names[] = {"rayforce", "commit", "running", "threads",
        "heap_bytes", "used_bytes", "symbols", "symbol_bytes", ""};
    SEXP no = loss();
    if (no) return no;
    ray_mem_stats_t mem = {0};
    if (engine.rt) ray_mem_stats(&mem);
    SEXP x = PROTECT(Rf_mkNamed(VECSXP, names));
    SET_VECTOR_ELT(x, 0, Rf_mkString(ray_version_string()));
    SET_VECTOR_ELT(x, 1, Rf_mkString(ray_git_commit()));
    SET_VECTOR_ELT(x, 2, Rf_ScalarLogical(engine.rt != NULL));
    SET_VECTOR_ELT(x, 3, Rf_ScalarInteger(thread_count()));
    SET_VECTOR_ELT(x, 4, Rf_ScalarReal((double)mem.sys_current));
    SET_VECTOR_ELT(x, 5, Rf_ScalarReal((double)(mem.bytes_allocated + mem.direct_bytes)));
    SET_VECTOR_ELT(x, 6, Rf_ScalarReal(engine.rt ? (double)ray_sym_count() : 0));
    SET_VECTOR_ELT(x, 7, Rf_ScalarReal(engine.rt ? (double)ray_sym_bytes() : 0));
    UNPROTECT(1);
    return x;
}

/* Returns the count until now. A runtime that has not started takes the new
 * one when it does. */
static SEXP zuray_set_threads(SEXP n)
{
    SEXP no = refusal();
    if (no) return no;
    int want = INTEGER(n)[0], had = thread_count();
    if (engine.rt) {
        ray_pool_destroy();
        ray_err_t err = ray_pool_init_total((uint32_t)want);
        if (err != RAY_OK) {
            /* The caller's thread alone, which needs none started. */
            engine.threads = 1;
            ray_pool_init_total(1);
            return failure("engine", ray_err_code_str(err),
                           "the threads could not be started; one is left");
        }
    }
    engine.threads = want;
    return Rf_ScalarInteger(had);
}

/* For .onUnload(). TRUE when the library may be unloaded: R calls the
 * finaliser of each handle it still has, so the code must stay for those. A
 * forked child leaves the engine alone, as does a call from within a query. */
static SEXP zuray_stop(void)
{
    if (refusal()) return Rf_ScalarLogical(FALSE);
    if (engine.rt) stop_engine();
    return Rf_ScalarLogical(engine.handles == 0);
}

/* ---- for the tests ------------------------------------------------------ */

/* What the SIGINT handler does, on every platform. */
static SEXP zuray_test_stop(void)
{
    request_stop();
    return R_NilValue;
}

/* The same, as soon as a write may not be stopped any more. */
static SEXP zuray_test_stop_held(void)
{
    test_stop_held = 1;
    return R_NilValue;
}

/* A fatal error of the engine's. */
static SEXP zuray_test_fatal(void)
{
    zuray_fatal("raised by a test");
    return R_NilValue;
}

/* The engine's memory in use. In a forked child too, where nothing may change it. */
static SEXP zuray_test_used(void)
{
    ray_mem_stats_t mem = {0};
    if (engine.rt) ray_mem_stats(&mem);
    return Rf_ScalarReal((double)(mem.bytes_allocated + mem.direct_bytes));
}

/* Whether this process hears Ctrl-C, which it inherits from its parent. The
 * shell of a CI job on Windows ignores it, so a child that a test sends one must
 * ask to hear it. processx sees to that elsewhere. */
static SEXP zuray_test_hear_ctrl_c(SEXP hear)
{
    int ignore = !Rf_asLogical(hear);
#if defined(_WIN32)
    SetConsoleCtrlHandler(NULL, ignore);
#else
    if (ignore) signal(SIGINT, SIG_IGN);
#endif
    return R_NilValue;
}

/* ---- registration ------------------------------------------------------- */

/* Dynamic lookup is off, so R reaches an entry point only if it is here. */
static const R_CallMethodDef call_methods[] = {
    {"zuray_checksum", (DL_FUNC)&zuray_checksum, 1},
    {"zuray_column_check", (DL_FUNC)&zuray_column_check, 4},
    {"zuray_column_in", (DL_FUNC)&zuray_column_in, 4},
    {"zuray_eval", (DL_FUNC)&zuray_eval, 7},
    {"zuray_handle_format", (DL_FUNC)&zuray_handle_format, 1},
    {"zuray_handle_release", (DL_FUNC)&zuray_handle_release, 1},
    {"zuray_info", (DL_FUNC)&zuray_info, 0},
    {"zuray_name_problem", (DL_FUNC)&zuray_name_problem, 1},
    {"zuray_parted_busy", (DL_FUNC)&zuray_parted_busy, 1},
    {"zuray_parted_open", (DL_FUNC)&zuray_parted_open, 7},
    {"zuray_parted_write", (DL_FUNC)&zuray_parted_write, 8},
    {"zuray_set_threads", (DL_FUNC)&zuray_set_threads, 1},
    {"zuray_splayed_dir", (DL_FUNC)&zuray_splayed_dir, 1},
    {"zuray_splayed_open", (DL_FUNC)&zuray_splayed_open, 3},
    {"zuray_store_lock", (DL_FUNC)&zuray_store_lock, 1},
    {"zuray_store_unlock", (DL_FUNC)&zuray_store_unlock, 1},
    {"zuray_splayed_write", (DL_FUNC)&zuray_splayed_write, 4},
    {"zuray_stop", (DL_FUNC)&zuray_stop, 0},
    {"zuray_table_days", (DL_FUNC)&zuray_table_days, 2},
    {"zuray_table_info", (DL_FUNC)&zuray_table_info, 1},
    {"zuray_table_named", (DL_FUNC)&zuray_table_named, 2},
    {"zuray_table_new", (DL_FUNC)&zuray_table_new, 3},
    {"zuray_table_template", (DL_FUNC)&zuray_table_template, 2},
    {"zuray_value_type", (DL_FUNC)&zuray_value_type, 1},
    {"zuray_vector_out", (DL_FUNC)&zuray_vector_out, 3},
    {"zuray_test_stop", (DL_FUNC)&zuray_test_stop, 0},
    {"zuray_test_stop_held", (DL_FUNC)&zuray_test_stop_held, 0},
    {"zuray_test_fatal", (DL_FUNC)&zuray_test_fatal, 0},
    {"zuray_test_used", (DL_FUNC)&zuray_test_used, 0},
    {"zuray_test_hear_ctrl_c", (DL_FUNC)&zuray_test_hear_ctrl_c, 1},
    {NULL, NULL, 0}
};

void attribute_visible R_init_zuray(DllInfo *dll)
{
    engine.pid = (long)getpid();
    R_registerRoutines(dll, NULL, call_methods, NULL, NULL);
    R_useDynamicSymbols(dll, FALSE);
    R_forceSymbols(dll, TRUE);
}
