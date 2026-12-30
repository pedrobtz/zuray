/* See disk.h. The functions here have the C library's names, so the engine's calls
 * come to them, and those that they call are found with dlsym(). */
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#if defined(__linux__)
#include <sys/syscall.h>
#endif

#include "disk.h"

/* zuray_host.h has its own for the engine. */
#undef fwrite
#undef fflush

#define REAL(type, name, args) \
    static type(*real) args; \
    if (!real) *(void **)&real = dlsym(RTLD_NEXT, name)

int disk_calls, disk_failures, disk_one_flush = -1;
char *disk_last;
void (*disk_meanwhile)(void);

static struct { char dir[1024], side[1024]; disk_fault fault; int at, lose, saved; } disk;

void disk_watch(const char *dir, const char *side, disk_fault fault, int at, int lose)
{
    snprintf(disk.dir, sizeof disk.dir, "%s", dir);
    snprintf(disk.side, sizeof disk.side, "%s", side);
    disk.fault = fault;
    disk.at = at;
    disk.lose = lose;
    disk_calls = disk_failures = 0;
    if (fault != DISK_WORKS) disk_last[0] = '\0'; /* else the last one is still asked for */
}

static int watched(const char *path)
{
    size_t n = strlen(disk.dir);
    return n && strncmp(path, disk.dir, n) == 0 && (path[n] == '/' || path[n] == '\0');
}

static void need(int ok, const char *what)
{
    if (ok) return;
    perror(what);
    _exit(3);
}

/* ---- the C library's ---------------------------------------------------- */

static FILE *real_fopen(const char *path, const char *mode)
{
    REAL(FILE *, "fopen", (const char *, const char *));
    return real(path, mode);
}
static int real_open(const char *path, int flags, int mode)
{
    REAL(int, "open", (const char *, int, ...));
    return real(path, flags, mode);
}
static int real_rename(const char *a, const char *b)
{
    REAL(int, "rename", (const char *, const char *));
    return real(a, b);
}
static int real_link(const char *a, const char *b)
{
    REAL(int, "link", (const char *, const char *));
    return real(a, b);
}
static int real_mkdir(const char *path, mode_t mode)
{
    REAL(int, "mkdir", (const char *, mode_t));
    return real(path, mode);
}
static int real_unlink(const char *path)
{
    REAL(int, "unlink", (const char *));
    return real(path);
}
static int real_rmdir(const char *path)
{
    REAL(int, "rmdir", (const char *));
    return real(path);
}

/* ---- what is not flushed yet -------------------------------------------- */

typedef enum { MADE, MADE_DIR, MOVED, GONE, GONE_DIR } change;

/* A name that was made, moved or removed. */
typedef struct {
    change what;
    char path[1024], from[1024], saved[1100];
    dev_t dev; /* the directory that the name is in */
    ino_t dir;
    int flushed;
} name;
static name *names;
static int n_names;

/* A file that was opened to be changed, with the bytes it had when it was flushed. */
typedef struct { dev_t dev; ino_t ino; char *data; size_t size; } bytes;
static bytes *files;
static int n_files;

static void parent(const char *path, char *out)
{
    snprintf(out, 1024, "%s", path);
    char *slash = strrchr(out, '/');
    if (slash) *slash = '\0';
}

/* Another name for the file, under which a power cut finds it. */
static void save(const char *path, char *out)
{
    snprintf(out, 1100, "%s/%ld-%d", disk.side, (long)getpid(), disk.saved++);
    need(real_link(path, out) == 0, "link");
}

/* Before the change is made. */
static name *note(change what, const char *path, const char *from)
{
    names = realloc(names, (size_t)(n_names + 1) * sizeof *names);
    need(names != NULL, "realloc");
    name *n = names + n_names++;
    memset(n, 0, sizeof *n);
    n->what = what;
    snprintf(n->path, sizeof n->path, "%s", path);
    snprintf(n->from, sizeof n->from, "%s", from);
    char dir[1024];
    struct stat st;
    parent(path, dir);
    if (stat(dir, &st) == 0) { n->dev = st.st_dev; n->dir = st.st_ino; }
    /* Only a power cut asks for it, and a link takes long on macOS. */
    if (disk.fault == DISK_LOSES && (what == MOVED || what == GONE) && lstat(path, &st) == 0 &&
        !S_ISDIR(st.st_mode))
        save(path, n->saved);
    return n;
}

static void undo_note(void) { n_names--; }

static bytes *file_of(const struct stat *st)
{
    for (int i = 0; i < n_files; i++)
        if (files[i].ino == st->st_ino && files[i].dev == st->st_dev) return files + i;
    files = realloc(files, (size_t)(n_files + 1) * sizeof *files);
    need(files != NULL, "realloc");
    files[n_files] = (bytes){.dev = st->st_dev, .ino = st->st_ino};
    return files + n_files++;
}

static char *read_all(int fd, size_t *size)
{
    struct stat st;
    need(fstat(fd, &st) == 0, "fstat");
    *size = (size_t)st.st_size;
    char *data = malloc(*size + 1);
    need(data && pread(fd, data, *size, 0) == (ssize_t)*size, "pread");
    return data;
}

/* The file has the bytes that it has now, whatever happens. */
static void keep_bytes(int fd)
{
    struct stat st;
    need(fstat(fd, &st) == 0, "fstat");
    bytes *f = file_of(&st);
    free(f->data);
    f->data = read_all(fd, &f->size);
}

static void to_be_changed(const char *path, int emptied)
{
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode)) return;
    int n = n_files;
    bytes *f = file_of(&st);
    if (n == n_files && !emptied) return; /* known */
    free(f->data);
    f->data = NULL;
    f->size = 0;
    if (emptied) return;
    int fd = real_open(path, O_RDONLY, 0);
    need(fd >= 0, path);
    f->data = read_all(fd, &f->size);
    close(fd);
}

/* ---- the power cut ------------------------------------------------------ */

static void lose_bytes(const char *dir)
{
    DIR *d = opendir(dir);
    need(d != NULL, dir);
    for (struct dirent *e; (e = readdir(d));) {
        char path[2048];
        struct stat st;
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
        snprintf(path, sizeof path, "%s/%s", dir, e->d_name);
        need(lstat(path, &st) == 0, path);
        if (S_ISDIR(st.st_mode)) { lose_bytes(path); continue; }
        for (int i = 0; i < n_files; i++) {
            const bytes *f = files + i;
            if (f->ino != st.st_ino || f->dev != st.st_dev) continue;
            int fd = real_open(path, O_RDWR, 0);
            need(fd >= 0, path);
            size_t size, head = disk.lose == LOSE_TAILS ? 4096 : 0;
            char *now = read_all(fd, &size);
            if (head > f->size) head = f->size;
            if (head > size) head = size;
            need(ftruncate(fd, (off_t)f->size) == 0, "ftruncate");
            if (f->size) memcpy(f->data, now, head);
            need(pwrite(fd, f->data, f->size, 0) == (ssize_t)f->size, "pwrite");
            free(now);
            close(fd);
        }
    }
    closedir(d);
}

static void lose_name(const name *n)
{
    char aside[1100];
    struct stat st;
    snprintf(aside, sizeof aside, "%s/%ld-%d", disk.side, (long)getpid(), disk.saved++);
    int there = lstat(n->path, &st) == 0;
    switch (n->what) {
    case MADE:
    case MADE_DIR: if (there) need(real_rename(n->path, aside) == 0, n->path); break;
    case MOVED:
        if (there && real_rename(n->path, n->from) != 0) need(real_rename(n->path, aside) == 0, n->path);
        if (n->saved[0]) need(real_link(n->saved, n->path) == 0, n->path);
        break;
    case GONE: if (n->saved[0] && !there) real_link(n->saved, n->path); break;
    case GONE_DIR: real_mkdir(n->path, 0755); break;
    }
}

int disk_cut(void)
{
    int one = disk.lose - LOSE_ONE_DIR;
    const name *in = NULL;
    for (int i = 0, seen = 0; one >= 0 && i < n_names && !in; i++) {
        if (names[i].flushed) continue;
        int first = 1;
        for (int k = 0; k < i; k++)
            if (!names[k].flushed && names[k].dir == names[i].dir && names[k].dev == names[i].dev) first = 0;
        if (first && seen++ == one) in = names + i;
    }
    if (one >= 0 && !in) return 0;
    if (one < 0) lose_bytes(disk.dir);
    for (int i = n_names - 1; i >= 0 && disk.lose >= LOSE_ALL; i--)
        if (!names[i].flushed && (!in || (names[i].dir == in->dir && names[i].dev == in->dev)))
            lose_name(names + i);
    return 1;
}

/* ---- the calls ---------------------------------------------------------- */

/* The power is cut only before calls that flush, make, move or remove a name. What the
 * others have done is lost before the next one of these too. */
static int is_cut_point(const char *what)
{
    static const char *const others[] = {"open", "fopen", "fwrite", "fclose", "flock"};
    for (size_t i = 0; i < sizeof others / sizeof *others; i++) if (strcmp(what, others[i]) == 0) return 0;
    return 1;
}

/* Whether this call fails, with errno. `room`: it needs some on the disk. */
static int fails(const char *what, const char *path, int room, int err)
{
    if (disk.fault == DISK_LOSES && !is_cut_point(what)) return 0;
    disk_calls++;
    if (disk.fault == DISK_WORKS || disk_calls < disk.at) return 0;
    if (disk_calls == disk.at) snprintf(disk_last, 1200, "%s %.1000s", what, path);
    if (disk.fault == DISK_WAITS) {
        if (disk_calls == disk.at) disk_meanwhile();
        return 0;
    }
    if (disk.fault == DISK_FULL ? !room : disk_calls > disk.at) return 0;
    if (disk.fault == DISK_STOPS) _exit(DISK_ENDED);
    if (disk.fault == DISK_LOSES) _exit(disk_cut() ? DISK_ENDED : DISK_NO_DIR);
    disk_failures++;
    errno = room ? ENOSPC : err;
    return 1;
}

/* The files that are open for writing, and how many bytes earlier calls have written. */
static struct { FILE *f; char path[1024]; off_t size; } streams[16];

static int stream_of(FILE *f)
{
    for (int i = 0; f && i < 16; i++) if (streams[i].f == f) return i;
    return -1;
}

FILE *fopen(const char *path, const char *mode)
{
    int only_read = mode[0] == 'r' && !strchr(mode, '+');
    if (only_read && disk.fault == DISK_WAITS && watched(path)) fails("fopen", path, 0, 0);
    if (!watched(path) || only_read) return real_fopen(path, mode);
    struct stat st;
    int is_new = lstat(path, &st) != 0;
    if (fails("fopen", path, is_new, EACCES)) return NULL;
    if (is_new && mode[0] != 'r') note(MADE, path, "");
    else if (!is_new && !strchr(mode, 'x')) to_be_changed(path, mode[0] == 'w');
    FILE *f = real_fopen(path, mode);
    if (!f) {
        if (is_new && mode[0] != 'r') undo_note();
        return NULL;
    }
    if (is_new) to_be_changed(path, 1);
    int i = 0;
    while (i < 16 && streams[i].f) i++;
    need(i < 16, "streams");
    streams[i].f = f;
    streams[i].size = is_new || mode[0] == 'w' ? 0 : st.st_size;
    snprintf(streams[i].path, sizeof streams[i].path, "%s", path);
    return f;
}

/* A full disk takes what is put in a buffer, and bytes over others. */
size_t fwrite(const void *p, size_t size, size_t n, FILE *f)
{
    REAL(size_t, "fwrite", (const void *, size_t, size_t, FILE *));
    int i = stream_of(f);
    if (i >= 0 && size && n && fails("fwrite", streams[i].path, 0, ENOSPC)) return 0;
    return real(p, size, n, f);
}

/* fflush() or fclose(), after which only half of what the file has grown by is there when
 * it fails. */
static int write_out(int i, const char *what, FILE *f, int (*real)(FILE *))
{
    struct stat st;
    if (i < 0) return real(f);
    int full = disk.fault == DISK_FULL;
    int bad = !full && fails(what, streams[i].path, 1, 0);
    int done = real(f);
    need(stat(streams[i].path, &st) == 0, streams[i].path);
    off_t more = st.st_size - streams[i].size;
    if (full) bad = fails(what, streams[i].path, more > 0, 0);
    if (bad && more > 0) need(truncate(streams[i].path, streams[i].size += more / 2) == 0, "truncate");
    else streams[i].size = st.st_size;
    if (!bad) return done;
    errno = ENOSPC;
    return EOF;
}

int fflush(FILE *f)
{
    REAL(int, "fflush", (FILE *));
    return write_out(stream_of(f), "fflush", f, real);
}

int fclose(FILE *f)
{
    REAL(int, "fclose", (FILE *));
    int i = stream_of(f), done = write_out(i, "fclose", f, real);
    if (i >= 0) streams[i].f = NULL;
    return done;
}

int open(const char *path, int flags, ...)
{
    int mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = va_arg(ap, int);
        va_end(ap);
    }
    if (!watched(path)) return real_open(path, flags, mode);
    struct stat st;
    int is_new = lstat(path, &st) != 0;
    if (fails("open", path, is_new && (flags & O_CREAT), EACCES)) return -1;
    if (is_new && (flags & O_CREAT)) note(MADE, path, "");
    else if ((flags & O_ACCMODE) != O_RDONLY) to_be_changed(path, 0);
    int fd = real_open(path, flags, mode);
    if (fd < 0 && is_new && (flags & O_CREAT)) undo_note();
    return fd;
}

int fsync(int fd)
{
    struct stat st;
    need(fstat(fd, &st) == 0, "fstat");
    if (!disk.dir[0]) return 0;
    if (fails("fsync", S_ISDIR(st.st_mode) ? "a directory" : "a file", 0, EIO)) return -1;
    if (!S_ISDIR(st.st_mode)) { keep_bytes(fd); return 0; }
    for (int i = 0; i < n_names; i++)
        if (names[i].dir == st.st_ino && names[i].dev == st.st_dev) names[i].flushed = 1;
    return 0;
}

static void keep_all_bytes(const char *dir)
{
    DIR *d = opendir(dir);
    need(d != NULL, dir);
    for (struct dirent *e; (e = readdir(d));) {
        char path[2048];
        struct stat st;
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
        snprintf(path, sizeof path, "%s/%s", dir, e->d_name);
        need(lstat(path, &st) == 0, path);
        if (S_ISDIR(st.st_mode)) { keep_all_bytes(path); continue; }
        int fd = real_open(path, O_RDONLY, 0);
        need(fd >= 0, path);
        keep_bytes(fd);
        close(fd);
    }
    closedir(d);
}

int disk_sync_all(void)
{
    if (fails("syncfs", "", 0, EIO)) return -1;
    keep_all_bytes(disk.dir);
    for (int i = 0; i < n_names; i++) names[i].flushed = 1;
    return 0;
}

static int move(const char *a, const char *b, int only_new)
{
    struct stat st;
    if (!watched(b)) return real_rename(a, b);
    if (fails("rename", b, 0, EACCES)) return -1;
    if (only_new && lstat(b, &st) == 0) { errno = EEXIST; return -1; }
    note(MOVED, b, a);
    int no = real_rename(a, b);
    if (no) undo_note();
    return no;
}

int rename(const char *a, const char *b) { return move(a, b, 0); }
#if defined(__APPLE__)
int renamex_np(const char *a, const char *b, unsigned flags)
{
    return move(a, b, (flags & RENAME_EXCL) != 0);
}
#endif

/* renameat2() and memfd_create(), as fileio.c calls them. */
long disk_syscall(long number, ...)
{
#if defined(__linux__)
    va_list ap;
    va_start(ap, number);
    if (number == SYS_renameat2) {
        (void)va_arg(ap, int);
        const char *a = va_arg(ap, const char *);
        (void)va_arg(ap, int);
        const char *b = va_arg(ap, const char *);
        va_end(ap);
        return move(a, b, 1);
    }
    const char *name = va_arg(ap, const char *);
    unsigned flags = va_arg(ap, unsigned);
    va_end(ap);
    return syscall(number, name, flags);
#else
    (void)number;
    return -1;
#endif
}

int mkdir(const char *path, mode_t mode)
{
    struct stat st;
    if (!watched(path)) return real_mkdir(path, mode);
    if (lstat(path, &st) == 0) { errno = EEXIST; return -1; }
    if (fails("mkdir", path, 1, 0)) return -1;
    note(MADE_DIR, path, "");
    int no = real_mkdir(path, mode);
    if (no) undo_note();
    return no;
}

int link(const char *a, const char *b)
{
    if (!watched(b)) return real_link(a, b);
    if (fails("link", b, 1, 0)) return -1;
    note(MADE, b, "");
    int no = real_link(a, b);
    if (no) undo_note();
    return no;
}

static int take_away(const char *what, const char *path, int is_dir)
{
    struct stat st;
    if (!watched(path)) return is_dir ? real_rmdir(path) : real_unlink(path);
    if (lstat(path, &st) != 0) return -1; /* with ENOENT */
    if (fails(what, path, 0, EACCES)) return -1;
    note(is_dir ? GONE_DIR : GONE, path, "");
    int no = is_dir ? real_rmdir(path) : real_unlink(path);
    if (no) undo_note();
    return no;
}

int unlink(const char *path) { return take_away("unlink", path, 0); }
int rmdir(const char *path) { return take_away("rmdir", path, 1); }
int remove(const char *path)
{
    struct stat st;
    return take_away("remove", path, lstat(path, &st) == 0 && S_ISDIR(st.st_mode));
}

int flock(int fd, int how)
{
    REAL(int, "flock", (int, int));
    if (disk.dir[0] && !(how & LOCK_UN) && fails("flock", "", 0, ENOLCK)) return -1;
    return real(fd, how);
}
