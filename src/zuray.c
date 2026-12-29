/* The only file that sees both R and the engine: the runtime, the calls into
 * it, and the handles R holds.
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
#include <R_ext/Visibility.h>

#include <rayforce.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "core/pool.h"
#include "mem/heap.h"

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

/* ---- threads and the runtime -------------------------------------------- */

static int thread_count(void)
{
    if (ray_pool_live()) return (int)ray_pool_size();
    return engine.threads ? engine.threads : (int)ray_pool_default_total();
}

/* Start `n` threads, the caller's included. The new ones take no signals: a
 * handler of R's, for SIGUSR1 say, would run R on one of them. */
static ray_err_t start_threads(int n)
{
#if defined(_WIN32)
    return ray_pool_init_total((uint32_t)n);
#else
    sigset_t block, old;
    sigfillset(&block);
    /* These come from the thread's own fault, and cannot be put off. */
    sigdelset(&block, SIGSEGV);
    sigdelset(&block, SIGBUS);
    sigdelset(&block, SIGFPE);
    sigdelset(&block, SIGILL);
    pthread_sigmask(SIG_BLOCK, &block, &old);
    ray_err_t err = ray_pool_init_total((uint32_t)n);
    pthread_sigmask(SIG_SETMASK, &old, NULL);
    return err;
#endif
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
    ray_err_t err = engine.rt ? start_threads(n) : RAY_ERR_OOM;
    if (engine.rt && (err != RAY_OK || zuray_fatal_message())) stop_engine();
    print_engine_text();
    if (zuray_fatal_message()) return fatal_failure();
    if (err != RAY_OK) return failure("engine", ray_err_code_str(err), "the engine did not start");
    return NULL;
}

/* ---- Ctrl-C ------------------------------------------------------------- */

static atomic_int stop_requested;

/* Safe in a signal handler and on any thread. */
static void request_stop(void)
{
    atomic_store(&stop_requested, 1);
    ray_request_interrupt();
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

/* Run `fn(data)` with the engine and put its answer in the handle `x`. `fn`
 * calls no R function and returns an owned value, an owned error or NULL.
 * Returns NULL, or the failure, and then `x` holds nothing. */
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
    handle *h = R_ExternalPtrAddr(x);
    h->obj = res;
    h->life = engine.life;
    while (engine.waiting) {
        handle *w = engine.waiting;
        engine.waiting = w->next;
        free_handle(w);
    }

    /* R's functions from here on. */
    print_engine_text();
    int fatal = zuray_fatal_message() != NULL;
    if (fatal || stopped || failed) drop_handle(x);
    if (fatal) return fatal_failure();
    /* Whatever came back: a cancelled query can return a wrong table. */
    if (stopped) return failure("interrupt", "", "the query was interrupted");
    if (failed) return failure("engine", code, message);
    return NULL;
}

/* The R value of a scalar, or NULL when R has none for it. A 64-bit integer is
 * bit64's class: the same bits in a double. */
static SEXP scalar(ray_t *v)
{
    int na = RAY_ATOM_IS_NULL(v);
    switch (v->type) {
    case -RAY_BOOL: return Rf_ScalarLogical(na ? NA_LOGICAL : v->b8 != 0);
    case -RAY_I32: return Rf_ScalarInteger(na ? NA_INTEGER : v->i32);
    case -RAY_F64: return Rf_ScalarReal(na ? NA_REAL : v->f64);
    case -RAY_I64: {
        SEXP x = PROTECT(Rf_allocVector(REALSXP, 1));
        memcpy(REAL(x), &v->i64, sizeof v->i64);
        Rf_setAttrib(x, R_ClassSymbol, Rf_mkString("integer64"));
        UNPROTECT(1);
        return x;
    }
    case -RAY_SYM:
    case -RAY_STR: {
        if (na) return Rf_ScalarString(NA_STRING);
        ray_t *s = v->type == -RAY_SYM ? ray_sym_str(v->i64) : v;
        const char *p = s ? ray_str_ptr(s) : NULL;
        size_t n = s ? ray_str_len(s) : 0;
        if (!p || n > INT_MAX || memchr(p, 0, n)) return NULL; /* a NUL has no place in R */
        return Rf_ScalarString(Rf_mkCharLenCE(p, (int)n, CE_UTF8));
    }
    default: return NULL;
    }
}

static ray_t *eval_text(void *text) { return ray_eval_str(text); }

/* `during` and `after` are NULL but in the tests: R functions called from
 * on_progress(), and when the query has ended but Ctrl-C is still ours. */
static SEXP zuray_eval(SEXP src, SEXP during, SEXP after)
{
    const char *text = Rf_translateCharUTF8(STRING_ELT(src, 0));
    SEXP x = PROTECT(new_handle());
    SEXP out = call_engine(eval_text, (void *)text, x, during, after);
    if (!out) {
        ray_t *v = held(x);
        out = !v || RAY_IS_NULL(v) ? R_NilValue : scalar(v);
        if (!out) out = x;
        else drop_handle(x);
    }
    UNPROTECT(1);
    return out;
}

static ray_t *format_value(void *v) { return ray_fmt(v, 1); }

static SEXP zuray_handle_format(SEXP x)
{
    SEXP no = refusal();
    if (!no) no = handle_refusal(x);
    if (no) return no;
    SEXP text = PROTECT(new_handle());
    SEXP out = call_engine(format_value, held(x), text, R_NilValue, R_NilValue);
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
        ray_err_t err = start_threads(want);
        if (err != RAY_OK) {
            /* The caller's thread alone, which needs none started. */
            engine.threads = 1;
            start_threads(1);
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

/* A fatal error of the engine's. */
static SEXP zuray_test_fatal(void)
{
    zuray_fatal("raised by a test");
    return R_NilValue;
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
    {"zuray_eval", (DL_FUNC)&zuray_eval, 3},
    {"zuray_handle_format", (DL_FUNC)&zuray_handle_format, 1},
    {"zuray_handle_release", (DL_FUNC)&zuray_handle_release, 1},
    {"zuray_info", (DL_FUNC)&zuray_info, 0},
    {"zuray_set_threads", (DL_FUNC)&zuray_set_threads, 1},
    {"zuray_stop", (DL_FUNC)&zuray_stop, 0},
    {"zuray_test_stop", (DL_FUNC)&zuray_test_stop, 0},
    {"zuray_test_fatal", (DL_FUNC)&zuray_test_fatal, 0},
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
