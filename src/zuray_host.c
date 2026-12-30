/* The host side of zuray_host.h: the text queue, the stdio stand-ins, the
 * fatal flag and the engine's threads. No R here. */
#include "zuray_host.h"

/* This file needs the real ones. */
#undef fprintf
#undef fputs
#undef fputc
#undef fwrite
#undef fflush
#undef fileno
#undef ferror
#undef pthread_create

#include <pthread.h>
#if !defined(_WIN32)
#include <signal.h>
#endif
#include <rayforce.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

/* ---- fatal errors ------------------------------------------------------- */

static _Atomic(const char *) fatal_what;

void zuray_fatal(const char *what)
{
    const char *none = NULL;
    atomic_compare_exchange_strong(&fatal_what, &none, what);
    ray_request_interrupt();
}

const char *zuray_fatal_message(void) { return atomic_load(&fatal_what); }

/* ---- threads ------------------------------------------------------------ */

#if !defined(_WIN32)
int zuray_pthread_create(pthread_t *thread, const pthread_attr_t *attr, void *(*fn)(void *),
                         void *arg)
{
    sigset_t block, old;
    sigfillset(&block);
    /* These come from the thread's own fault, and cannot be put off. */
    sigdelset(&block, SIGSEGV);
    sigdelset(&block, SIGBUS);
    sigdelset(&block, SIGFPE);
    sigdelset(&block, SIGILL);
    pthread_sigmask(SIG_BLOCK, &block, &old); /* a new thread has its maker's mask */
    int err = pthread_create(thread, attr, fn, arg);
    pthread_sigmask(SIG_SETMASK, &old, NULL);
    return err;
}
#endif

/* ---- the queue ---------------------------------------------------------- */

#define TEXT_CAP 1024 /* a new piece's room, so that short writes share one */

static pthread_mutex_t text_lock = PTHREAD_MUTEX_INITIALIZER;
static zuray_text *text_head, *text_tail;
static atomic_int text_lost;

/* Append `len` bytes in one step: text from two threads never mixes within a
 * call. False when out of memory. */
static int text_put(int is_stderr, const char *s, size_t len)
{
    if (len == 0) return 1;
    pthread_mutex_lock(&text_lock);
    zuray_text *t = text_tail;
    if (!t || t->is_stderr != is_stderr || t->cap - t->len < len) {
        size_t cap = len < TEXT_CAP ? TEXT_CAP : len;
        t = cap > SIZE_MAX - sizeof *t ? NULL : malloc(sizeof *t + cap);
        if (t) {
            t->next = NULL;
            t->is_stderr = is_stderr;
            t->len = 0;
            t->cap = cap;
            if (text_tail) text_tail->next = t; else text_head = t;
            text_tail = t;
        }
    }
    if (t) {
        memcpy(t->text + t->len, s, len);
        t->len += len;
    }
    pthread_mutex_unlock(&text_lock);
    if (!t) atomic_store(&text_lost, 1);
    return t != NULL;
}

int zuray_text_lost(void) { return atomic_exchange(&text_lost, 0); }

zuray_text *zuray_text_take(void)
{
    pthread_mutex_lock(&text_lock);
    zuray_text *t = text_head;
    if (t) {
        text_head = t->next;
        if (!text_head) text_tail = NULL;
        t->next = NULL;
    }
    pthread_mutex_unlock(&text_lock);
    return t;
}

/* ---- stdio -------------------------------------------------------------- */

char zuray_stdout_tag, zuray_stderr_tag;

/* 0 and 1 for the engine's stdout and stderr, -1 for a real file. */
static int which(FILE *f)
{
    return f == stdout ? 0 : f == stderr ? 1 : -1;
}

int zuray_fprintf(FILE *f, const char *fmt, ...)
{
    char small[512], *big = NULL;
    va_list ap;
    int w = which(f), n;

    va_start(ap, fmt);
    n = w < 0 ? vfprintf(f, fmt, ap) : vsnprintf(small, sizeof small, fmt, ap);
    va_end(ap);
    if (w < 0 || n < 0) return n;

    if ((size_t)n >= sizeof small) {
        big = malloc((size_t)n + 1);
        if (!big) {
            atomic_store(&text_lost, 1);
            return -1;
        }
        va_start(ap, fmt);
        vsnprintf(big, (size_t)n + 1, fmt, ap);
        va_end(ap);
    }
    if (!text_put(w, big ? big : small, (size_t)n)) n = -1;
    free(big);
    return n;
}

int zuray_fputs(const char *s, FILE *f)
{
    int w = which(f);
    if (w < 0) return fputs(s, f);
    return text_put(w, s, strlen(s)) ? 0 : EOF;
}

int zuray_fputc(int c, FILE *f)
{
    int w = which(f);
    char ch = (char)c;
    if (w < 0) return fputc(c, f);
    return text_put(w, &ch, 1) ? (unsigned char)c : EOF;
}

size_t zuray_fwrite(const void *p, size_t size, size_t n, FILE *f)
{
    int w = which(f);
    if (w < 0) return fwrite(p, size, n, f);
    if (size && n > SIZE_MAX / size) return 0;
    return text_put(w, p, size * n) ? n : 0;
}

int zuray_fflush(FILE *f) { return which(f) < 0 ? fflush(f) : 0; }

/* Not a terminal, and nothing to write to: what a closed stream answers. */
int zuray_fileno(FILE *f) { return which(f) < 0 ? fileno(f) : -1; }

int zuray_ferror(FILE *f) { return which(f) < 0 ? ferror(f) : 0; }
