/* A disk that fails, for test_store.c: disk.c stands in front of the C library's
 * functions that change files, and counts their calls below one directory. At the
 * chosen call the disk is full, or the program ends, or the power is cut, or another
 * program comes in between. Not for Windows, where the engine calls others. */
#ifndef ZT_DISK_H
#define ZT_DISK_H

typedef enum {
    DISK_WORKS,
    DISK_FAILS, /* this one call */
    DISK_FULL,  /* this call and all later ones that need room */
    DISK_STOPS, /* the process ends just before the call */
    DISK_LOSES, /* and what was not flushed is lost, or a part of it: see below */
    DISK_WAITS  /* disk_meanwhile() runs just before the call, and nothing fails */
} disk_fault;
extern void (*disk_meanwhile)(void);

/* What is lost at a power cut, for `disk_lose`. A file system may write back in any
 * order what nobody has flushed. */
enum {
    LOSE_BYTES,  /* the bytes of files */
    LOSE_TAILS,  /* those that made a file longer, and not those that changed its head */
    LOSE_ALL,    /* the bytes, and new names, renamed and removed files */
    LOSE_ONE_DIR /* the names in one directory: this and later numbers, one for each */
};

/* Begin to count the calls below `dir`; what the power cut takes away goes to `side`,
 * a directory on the same file system. */
void disk_watch(const char *dir, const char *side, disk_fault fault, int at, int lose);

/* Cut the power now; 0 when there is no directory with the number `lose`. */
int disk_cut(void);

extern int disk_calls;       /* so far; with DISK_LOSES those that a cut comes before */
extern int disk_failures;    /* calls that failed */
extern char *disk_last;      /* room for the name of the chosen one: 1200 bytes */

/* The exit status of a process that DISK_STOPS or DISK_LOSES ended, and of one that
 * had no such directory. */
#define DISK_ENDED 42
#define DISK_NO_DIR 43

/* fileio_shim.c. Whether the engine flushes a whole tree with one call. It does so only
 * on Linux; with 1 it does here too, and with 0 nowhere. */
extern int disk_one_flush;
/* What syncfs() does. */
int disk_sync_all(void);
long disk_syscall(long number, ...);
#endif
