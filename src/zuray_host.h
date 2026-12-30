/* What the engine sees of its host, the R package. src/Makevars puts this file
 * in front of every C file with `-include`, so upstream's sources need no edit
 * for it. It contains no R, and tests/c builds it without R.
 *
 * - The engine's stdout and stderr go to a queue (zuray_text_take()).
 * - A fatal error sets a flag and stops the query (zuray_fatal_message()).
 * - The engine's threads take no signals (zuray_pthread_create()).
 * - The version upstream's build would pass with -D.
 */
#ifndef ZURAY_HOST_H
#define ZURAY_HOST_H

/* Feature macros come before the first system header, so before everything
 * else here. Some engine files define _GNU_SOURCE themselves, too late once
 * this file has included <stdio.h>. */
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#if defined(_WIN32)
#if !defined(_WIN32_WINNT)
#define _WIN32_WINNT 0x0A00 /* Windows 10 */
#endif
#if !defined(_FILE_OFFSET_BITS)
#define _FILE_OFFSET_BITS 64 /* files over 2 GB */
#endif
#endif

#if !defined(_WIN32)
#include <pthread.h>
#endif
#include <stdarg.h>
#include <stddef.h>
#include <stdio.h>

/* Checked against src/vendor/PROVENANCE by tools/verify-vendor. The date is
 * the release's, so that two builds of the package are the same. */
#define RAY_VERSION_MAJOR 3
#define RAY_VERSION_MINOR 6
#define RAY_VERSION_PATCH 0
#define RAYFORCE_VERSION "3.6.0"
#define RAYFORCE_GIT_COMMIT "518d7d1"
#define RAYFORCE_BUILD_DATE "2026-12-14"

/* `exit` and `quit` are errors (tools/patches/0005-no-exit.patch). */
#define RAY_NO_EXIT 1

/* No index of a store is read or written
 * (tools/patches/0012-no-stored-index.patch). */
#define RAY_NO_STORED_INDEX 1

/* `.sys.exec` and `.sys.cmd` run no shell command
 * (tools/patches/0007-no-shell.patch). tests/c/Makefile defines ZURAY_SHELL,
 * because upstream's own tests need one. */
#if !defined(ZURAY_SHELL)
#define RAY_NO_SHELL 1
#endif

/* ---- fatal errors ------------------------------------------------------- */

/* Replaces abort() (tools/patches/0003-fatal-hook.patch). Records `what`, a
 * string constant, unless an earlier error is recorded, and asks the running
 * query to stop. It returns, so it may be called from any thread and with a
 * lock held. */
void zuray_fatal(const char *what);
#define RAY_FATAL(what) zuray_fatal(what)

/* The first fatal error of this process, or NULL. It is never cleared: the
 * engine's answers are not to be trusted after one. Check it after every call
 * into the engine, starting it included. */
const char *zuray_fatal_message(void);

/* ---- threads ------------------------------------------------------------ */

/* pthread_create() for the engine: the pool's threads, and one that writes files
 * back on Linux. The new thread takes no signals: a handler of R's, for SIGUSR1
 * say, would run R on it. */
#if !defined(_WIN32)
int zuray_pthread_create(pthread_t *thread, const pthread_attr_t *attr, void *(*fn)(void *),
                         void *arg);
#define pthread_create zuray_pthread_create
#endif

/* ---- text --------------------------------------------------------------- */

/* A piece of what the engine wrote, all of it to one stream. */
typedef struct zuray_text {
    struct zuray_text *next; /* the queue's own */
    int is_stderr;
    size_t len;
    size_t cap;
    char text[]; /* `len` bytes, not terminated; may hold NULs */
} zuray_text;

/* The oldest piece not taken yet, or NULL. The caller frees it with free().
 *
 * Every thread's text is queued, the main thread's too, and printed after the
 * engine has returned. Printing in R can jump (an interrupt, a broken sink())
 * and must not do so through the engine's frames, nor on a worker. */
zuray_text *zuray_text_take(void);

/* Whether there was no memory for some text since this was last asked. */
int zuray_text_lost(void);

/* The format check for MinGW: its GCC assumes the old Microsoft formats, while
 * the UCRT that R uses has the C99 ones. */
#if defined(__MINGW32__) && !defined(__clang__)
#define ZURAY_PRINTF(f, a) __attribute__((format(gnu_printf, f, a)))
#elif defined(__GNUC__)
#define ZURAY_PRINTF(f, a) __attribute__((format(printf, f, a)))
#else
#define ZURAY_PRINTF(f, a)
#endif

/* Stand-ins for the stdio functions the engine calls: as the originals for a
 * real file, to the queue for the two streams below. tools/verify-vendor
 * fails when the engine calls one that is not here. */
int zuray_fprintf(FILE *f, const char *fmt, ...) ZURAY_PRINTF(2, 3);
int zuray_fputs(const char *s, FILE *f);
int zuray_fputc(int c, FILE *f);
size_t zuray_fwrite(const void *p, size_t size, size_t n, FILE *f);
int zuray_fflush(FILE *f);
int zuray_fileno(FILE *f);
int zuray_ferror(FILE *f);

/* Addresses only; never read or written. */
extern char zuray_stdout_tag, zuray_stderr_tag;

#undef stdout
#undef stderr
#undef fileno
#undef ferror
#undef fputc
#define stdout ((FILE *)(void *)&zuray_stdout_tag)
#define stderr ((FILE *)(void *)&zuray_stderr_tag)
#define fprintf zuray_fprintf
#define fputs zuray_fputs
#define fputc zuray_fputc
#define fwrite zuray_fwrite
#define fflush zuray_fflush
#define fileno zuray_fileno
#define ferror zuray_ferror

#endif
