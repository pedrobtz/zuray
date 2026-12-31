/* Writing a store (src/zuray_store.c) on a disk that fails, without R.
 *
 * Every call that changes a file is made to fail in its turn, or the disk is full from
 * there on, or the process ends there, or the power is cut (disk.h). Then the store has
 * the table from before or the new one, whole, or readers are told that a write was cut
 * off; and writing again mends it.
 *
 * And opening one, while another process replaces it before each call in its turn. */
#include <rayforce.h>

#include "cases.h"
#include "disk.h"
#include "store/splay.h"
#include "table/table.h"
#include "zuray_store.h"

#include <dirent.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define PATH 512
static char home[PATH];

/* What the processes of a test tell each other. */
static struct {
    int calls;
    int left_open;               /* files of the write that it did not close */
    char last[1200];             /* the call with the fault */
    char error[200], state[600]; /* the write's, or "", and what the store has then */
    char files[8000];            /* and which files */
    char error_2[200], state_2[600]; /* the same after another write */
    _Atomic int turn;            /* 1: the other process may write; 2: it has */
} *told;

/* Run `fn` in a process of its own, for what a fault leaves in the engine's memory is of
 * no interest, and return its exit status. The engine has no other threads here. */
static int apart(void (*fn)(void *), void *arg)
{
    pid_t pid = fork();
    if (pid == 0) {
        fn(arg);
        _exit(0);
    }
    int status = -1;
    if (pid < 0 || waitpid(pid, &status, 0) != pid || !WIFEXITED(status)) {
        say("  a process did not end by itself: %d\n", status);
        failures++;
        return -1;
    }
    return WEXITSTATUS(status);
}

/* ---- the tables --------------------------------------------------------- */

typedef struct {
    int parted;
    const char *before, *after; /* Rayfall */
    const char *old, *new;      /* what the store holds: the column x, s and t */
    const char *empty;          /* a directory for a partition with nothing in it */
} write_test;

#define TEXTS_1 "[\"x\" \"longer than twelve bytes\" \"y\"]"
#define TEXTS_2 "[\"z\" \"another of more than twelve\"]"

static const write_test splayed_new = {
    0, NULL, "(table [x s t] (list [10 20] ['c 'a] " TEXTS_2 "))",
    "none", "[10 20] [c a] " TEXTS_2,
};
static const write_test splayed_over = {
    0, "(table [x s t] (list [1 2 3] ['a 'b 'a] " TEXTS_1 "))",
    "(table [x s t] (list [10 20] ['c 'a] " TEXTS_2 "))",
    "[1 2 3] [a b a] " TEXTS_1, "[10 20] [c a] " TEXTS_2,
};
static const write_test parted_new = {
    1, NULL, "(table [d x s t] (list [2024.01.03 2024.01.02] [10 20] ['c 'a] " TEXTS_2 "))",
    "none", "2024.01.02 2024.01.03: [20 10] [a c] [\"another of more than twelve\" \"z\"]",
};
static const write_test parted_empty = {
    1, NULL, "(table [d x s t] (list [2024.01.03 2024.01.02] [10 20] ['c 'a] " TEXTS_2 "))",
    "error: 2024.01.02: the list of columns is missing ()",
    "2024.01.02 2024.01.03: [20 10] [a c] [\"another of more than twelve\" \"z\"]", "2024.01.02",
};
static const write_test parted_add = {
    1, "(table [d x s t] (list [2024.01.02 2024.01.01 2024.01.02] [1 2 3] ['a 'b 'a] " TEXTS_1 "))",
    "(table [d x s t] (list [2024.01.03 2024.01.04] [10 20] ['c 'a] " TEXTS_2 "))",
    "2024.01.01 2024.01.02: [2 1 3] [b a a] [\"longer than twelve bytes\" \"x\" \"y\"]",
    "2024.01.01 2024.01.02 2024.01.03 2024.01.04: [2 1 3 10 20] [b a a c a] "
    "[\"longer than twelve bytes\" \"x\" \"y\" \"z\" \"another of more than twelve\"]",
};
static const write_test parted_over = {
    1, "(table [d x s t] (list [2024.01.02 2024.01.01 2024.01.02] [1 2 3] ['a 'b 'a] " TEXTS_1 "))",
    "(table [d x s t] (list [2024.01.02 2024.01.03] [10 20] ['c 'a] " TEXTS_2 "))",
    "2024.01.01 2024.01.02: [2 1 3] [b a a] [\"longer than twelve bytes\" \"x\" \"y\"]",
    "2024.01.01 2024.01.02 2024.01.03: [2 10 20] [b c a] "
    "[\"longer than twelve bytes\" \"z\" \"another of more than twelve\"]",
};

#define DAYS 4
static const char *const all_days[DAYS] = {"2024.01.01", "2024.01.02", "2024.01.03", "2024.01.04"};
#define DAY_1 8766 /* 2024-01-01, in days since 2000-01-01 */

/* ---- reading a store ---------------------------------------------------- */

static size_t contents(const char *path, char *out, size_t room)
{
    int fd = open(path, O_RDONLY);
    ssize_t n = fd < 0 ? 0 : read(fd, out, room - 1);
    if (fd >= 0) close(fd);
    out[n > 0 ? n : 0] = '\0';
    return n > 0 ? (size_t)n : 0;
}

static int is_dir(const char *path)
{
    struct stat st;
    return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

static void put_values(ray_t *t, char *out, size_t room)
{
    static const char *const names[] = {"x", "s", "t"};
    for (int i = 0; i < 3; i++) {
        size_t n = strlen(out);
        for (int64_t c = 0; c < ray_table_ncols(t); c++) {
            if (ray_table_col_name(t, c) != ray_sym_intern(names[i], 1)) continue;
            ray_t *v = zuray_flat_column(t, c);
            snprintf(out + n, room - n, "%s%s", i ? " " : "", shown(v));
            drop(v);
        }
    }
}

/* The store as ray_open() sees it: the table, or NULL. `state` is then "none" or "cut off",
 * and else begins with the dates. */
static ray_t *open_store(const char *root, int parted, char *state, char record[32])
{
    char path[PATH + 64], files[1024];
    state[0] = '\0';
    if (!parted) {
        snprintf(path, sizeof path, "%s/.d", root);
        snprintf(files, sizeof files, "%s/.current", root);
        if (access(path, F_OK) != 0 && access(files, F_OK) != 0) { strcpy(state, "none"); return NULL; }
        ray_t *t = zuray_store_dir(root, files, sizeof files);
        if (t) return t;
        snprintf(path, sizeof path, "%.500s/.zuray", files);
        contents(path, record, 32);
        return zuray_open_splayed(root, files, 1);
    }
    const char *days[DAYS];
    int32_t key[DAYS];
    int64_t n = 0;
    snprintf(path, sizeof path, "%s/.zuray-t", root);
    contents(path, record, 32);
    if (strcmp(record, "pending") == 0) { strcpy(state, "cut off"); return NULL; }
    for (int i = 0; i < DAYS; i++) {
        snprintf(path, sizeof path, "%s/%s/t", root, all_days[i]);
        if (!is_dir(path)) continue;
        key[n] = DAY_1 + i;
        days[n++] = all_days[i];
        strcat(strcat(state, n > 1 ? " " : ""), all_days[i]);
    }
    if (!n) { strcpy(state, "none"); return NULL; }
    strcat(state, ": ");
    ray_t *keys = ray_vec_new(RAY_DATE, n);
    memcpy(ray_data(keys), key, (size_t)n * sizeof *key);
    keys->len = n;
    ray_t *t = zuray_open_parted(&(zuray_parted){.root = root, .table = "t", .n = n, .dirs = days,
        .keys = keys, .key = "d", .deep = 1});
    drop(keys);
    return t;
}

/* The values, and the record, which has to be that of these values. */
static void put_table(ray_t *t, const char *record, char *state)
{
    if (!t) return;
    size_t room = sizeof told->state;
    if (RAY_IS_ERR(t)) snprintf(state, room, "error: %s", ray_err_msg(t) ? ray_err_msg(t) : ray_err_code(t));
    else put_values(t, state, room);
    size_t n = strlen(state);
    snprintf(state + n, room - n, " (%s)", record);
    drop(t);
}

static void look(const char *root, int parted, char *state)
{
    char record[32];
    ray_t *t = open_store(root, parted, state, record);
    put_table(t, record, state);
}

static int by_name(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

/* The names of all files, those of generations without their numbers, and not those of
 * locks and symbols, which stay. */
static void list(const char *dir, const char *shown_dir, char *out, size_t room)
{
    char *names[64];
    int n = 0;
    DIR *d = opendir(dir);
    for (struct dirent *e; d && (e = readdir(d));) {
        const char *s = e->d_name;
        if (strcmp(s, ".") == 0 || strcmp(s, "..") == 0 || strstr(s, "lock") || strncmp(s, ".sym", 4) == 0)
            continue;
        if (n < 64) names[n++] = strdup(s);
    }
    if (d) closedir(d);
    qsort(names, (size_t)n, sizeof *names, by_name);
    for (int i = 0; i < n; i++) {
        char path[2048], show[1024];
        snprintf(path, sizeof path, "%s/%s", dir, names[i]);
        snprintf(show, sizeof show, "%.900s/%.100s", shown_dir, strncmp(names[i], "g-", 2) == 0 ? "g" : names[i]);
        size_t at = strlen(out);
        /* That of the generations stays, empty. */
        if (strcmp(names[i], ".generations") != 0) snprintf(out + at, room - at, "%s\n", show);
        if (is_dir(path)) list(path, show, out, room);
        free(names[i]);
    }
}

/* ---- writing one -------------------------------------------------------- */

typedef struct {
    const char *root, *table, *record;
    int parted;
    const char *side;
    disk_fault fault;
    int at, lose;
    int same;  /* look at the store and write again in the same process */
    int limit; /* no file can be longer than the symbol file and so many bytes */
} job;

/* The system's own limit: what the C library does with a buffer that it cannot write is
 * no part of disk.c. */
static void limit_files(const job *in, int on)
{
    static struct rlimit all;
    struct rlimit now;
    struct stat st;
    char path[PATH + 64];
    if (!on) { setrlimit(RLIMIT_FSIZE, &all); return; }
    snprintf(path, sizeof path, "%s/.sym", in->root);
    signal(SIGXFSZ, SIG_IGN);
    if (stat(path, &st) != 0 || getrlimit(RLIMIT_FSIZE, &all) != 0) _exit(4);
    now = all;
    now.rlim_cur = (rlim_t)(st.st_size + in->limit);
    if (setrlimit(RLIMIT_FSIZE, &now) != 0) _exit(4);
}

static int open_files(void)
{
    int n = 0;
    for (int fd = 0; fd < 256; fd++) n += fcntl(fd, F_GETFD) != -1;
    return n;
}

/* As R does it: the lock, which makes the directory, and then the write. */
static ray_t *write_locked(ray_t *t, const job *in, const zuray_partition_job *parts)
{
    ray_fd_t lock;
    ray_t *no = zuray_lock_store(in->root, &lock);
    if (no) return no;
    no = parts ? zuray_write_parted(parts)
               : zuray_write_splayed(t, in->root, 1, (zuray_bytes){in->record, strlen(in->record)});
    zuray_unlock_store(lock);
    return no;
}

static void write_store(const job *in, disk_fault fault, char *error)
{
    int before = open_files();
    ray_t *t = ray_eval_str(in->table), *no;
    if (in->parted) {
        static int32_t found[ZURAY_DAYS];
        const char *days[DAYS];
        char path[PATH + 64], old[32];
        int64_t n = 0, bad;
        no = zuray_store_days(t, 0, found, &n, &bad);
        if (no || n > DAYS) _exit(4);
        for (int64_t i = 0; i < n; i++) days[i] = all_days[found[i] - DAY_1];
        snprintf(path, sizeof path, "%s/.zuray-t", in->root);
        size_t len = contents(path, old, sizeof old);
        disk_watch(home, in->side, fault, in->at, in->lose);
        no = write_locked(t, in, &(zuray_partition_job){.table = t, .root = in->root, .name = "t", .n = n,
            .dirs = days, .days = found, .replace = 1, .old = {len ? old : NULL, len},
            .pending = {"pending", 7}, .record = {in->record, strlen(in->record)}});
    } else {
        disk_watch(home, in->side, fault, in->at, in->lose);
        no = write_locked(t, in, NULL);
    }
    drop(t);
    told->left_open += open_files() - before;
    error[0] = '\0';
    if (!no) return;
    snprintf(error, sizeof told->error, "%s: %s", ray_err_code(no), ray_err_msg(no) ? ray_err_msg(no) : "");
    drop(no);
}

static void mend(void *arg)
{
    const job *in = arg;
    look(in->root, in->parted, told->state);
    told->files[0] = '\0';
    list(in->root, "", told->files, sizeof told->files);
    write_store(in, DISK_WORKS, told->error_2);
    look(in->root, in->parted, told->state_2);
}

static void do_write(void *arg)
{
    const job *in = arg;
    char state[600], record[32];
    /* It keeps the symbol file open. */
    ray_t *open = in->same ? open_store(in->root, in->parted, state, record) : NULL;
    if (in->limit) limit_files(in, 1);
    write_store(in, in->fault, told->error);
    if (in->limit) limit_files(in, 0);
    told->calls = disk_calls;
    /* The power cut comes after the last call. */
    if (in->fault == DISK_LOSES && !told->error[0] && !disk_cut()) _exit(DISK_NO_DIR);
    disk_watch("", "", DISK_WORKS, 0, 0);
    if (in->same) mend(arg);
    if (open) drop(open);
}

/* ---- one test ----------------------------------------------------------- */

static void copy_dir(const char *from, const char *to)
{
    mkdir(to, 0755);
    DIR *d = opendir(from);
    for (struct dirent *e; d && (e = readdir(d));) {
        char a[1024], b[1024];
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
        snprintf(a, sizeof a, "%s/%s", from, e->d_name);
        snprintf(b, sizeof b, "%s/%s", to, e->d_name);
        if (is_dir(a)) { copy_dir(a, b); continue; }
        static char buf[1 << 16];
        int in = open(a, O_RDONLY), out = open(b, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        ssize_t n = read(in, buf, sizeof buf);
        if (n < 0 || n == sizeof buf || write(out, buf, (size_t)n) != n) exit(3);
        close(in);
        close(out);
    }
    if (d) closedir(d);
}

/* The new table is in its place, but maybe not for good. */
static int is_dir_flush(const char *call)
{
    return strcmp(call, "fsync a directory") == 0 || (strncmp(call, "open ", 5) == 0 && is_dir(call + 5));
}

/* The store as `test` finds it. */
static void make_base(const write_test *test, const char *base, const char *side)
{
    mkdir(home, 0755);
    mkdir(side, 0755);
    if (test->before)
        apart(do_write, &(job){.root = base, .table = test->before, .record = "old", .parted = test->parted, .side = side});
}

static const char *const fault_names[] = {"no fault", "failed", "full from", "ended before", "power cut before"};

static void check_writes(const write_test *test, disk_fault fault, int one_flush)
{
    char base[PATH + 8], side[PATH + 8], old[600], new[600];
    char first[8000] = "", last[8000] = "", over[8000] = ""; /* the names of the files */
    disk_one_flush = one_flush;
    snprintf(base, sizeof base, "%s/base", home);
    snprintf(side, sizeof side, "%s-side", home);
    make_base(test, base, side);
    snprintf(old, sizeof old, "%s%s", test->old, test->before ? " (old)" : "");
    if (test->empty) {
        char dir[PATH + 64];
        snprintf(dir, sizeof dir, "%s/%s/t", base, test->empty);
        ray_mkdir_p(dir);
    }
    snprintf(new, sizeof new, "%s (new)", test->new);
    int bad = failures, ends = 0, cuts = 0;
#define SEEN(cond) \
    do { if (!(cond)) { \
        failures++; \
        say("  line %d: %s\n    %s call %d (%s), lost %d: %s\n    the store: %s\n", __LINE__, #cond, \
            fault_names[fault], at, chosen, lose, told->error, told->state); \
        if (strstr(#cond, "_2")) say("    after another write: %s\n    the store: %s\n", told->error_2, told->state_2); \
        if (strstr(#cond, "files")) say("    its files: %s\n", told->files); \
    } } while (0)
    /* As it is without a fault. */
    job again = {.root = base, .table = test->after, .record = "new", .parted = test->parted, .side = side,
                 .fault = fault, .at = 1 << 30};
    char root[PATH + 32], chosen[1200] = "";
    int calls = 0, at = 0, lose = 0;
    snprintf(root, sizeof root, "%s/clean", home);
    if (is_dir(base)) copy_dir(base, root);
    list(base, "", first, sizeof first);
    job this = again;
    this.root = root;
    apart(do_write, &this);
    calls = told->calls;
    SEEN(told->error[0] == '\0' && calls > 10);
    list(root, "", last, sizeof last);
    apart(mend, &this); /* over itself */
    SEEN(strcmp(told->state, new) == 0 && strcmp(told->state_2, new) == 0);
    list(root, "", over, sizeof over);
    ray_splay_remove_tree(root);

    /* With ZT_STEP=5 one call in five, and the last one: a power cut after it shows what
     * was never flushed. */
    const char *step = getenv("ZT_STEP");
    int end = calls + (fault == DISK_LOSES), by = step ? atoi(step) : 1;
    for (at = 1; at <= end && failures < bad + 8; at = at < end && at + by > end ? end : at + by) {
        for (lose = 0; ; lose++) {
            snprintf(root, sizeof root, "%s/%d-%d", home, at, lose);
            if (is_dir(base)) copy_dir(base, root);
            this.at = at;
            this.lose = lose;
            this.same = fault < DISK_STOPS && at % 2;
            memset(told, 0, sizeof *told);
            int status = apart(do_write, &this);
            snprintf(chosen, sizeof chosen, "%s", told->last);
            if (status == DISK_NO_DIR) { ray_splay_remove_tree(root); break; }
            if (!this.same) apart(mend, &this);
            const char *state = told->state;
            /* An empty directory may go when nothing comes into it. */
            int is_gone = test->empty && strcmp(state, "none") == 0;
            int is_old = strcmp(state, old) == 0 || is_gone, is_new = strcmp(state, new) == 0;
            int is_cut = strcmp(state, "cut off") == 0, is_tidy = 1;
            cuts += is_cut;
            if (fault < DISK_STOPS) {
                SEEN(status == 0);
                SEEN(told->error[0] ? is_old || is_cut || (is_new && is_dir_flush(chosen)) : is_new);
                SEEN(!is_old || strcmp(told->files, first) == 0 ||
                     (is_gone && strncmp(told->files, first, strlen(told->files)) == 0));
                /* The engine goes on when it cannot remove a file, which then stays. */
                is_tidy = told->error[0] != '\0';
            } else {
                ends += status == DISK_ENDED;
                SEEN(status == DISK_ENDED || at > calls);
                SEEN(at > calls ? is_new : is_old || is_new || is_cut);
            }
            /* Writing again mends it, but for a first write that had no time to remove its
             * files: they could be somebody else's. */
            if (status == DISK_ENDED && is_old && !test->before && !test->parted && told->files[0]) {
                SEEN(strstr(told->error_2, "has the file of another column") != NULL);
                ray_splay_remove_tree(root);
                apart(mend, &this);
            }
            SEEN(told->error_2[0] == '\0' && strcmp(told->state_2, new) == 0);
            SEEN(told->left_open == 0);
            /* A code alone, "io: ", says nothing to a reader. */
            SEEN(!told->error[0] || told->error[strlen(told->error) - 1] != ' ');
            told->files[0] = '\0';
            list(root, "", told->files, sizeof told->files);
            SEEN(is_cut ? !strstr(told->files, "tmp") : !is_tidy || strcmp(told->files, is_new ? over : last) == 0);
            ray_splay_remove_tree(root);
            if (fault != DISK_LOSES || failures >= bad + 8) break;
        }
    }
    CHECK(fault < DISK_STOPS || ends >= calls || step);
    /* The case that the record is for has come up. */
    CHECK(!test->parted || cuts > 0 || step);
    ray_splay_remove_tree(home);
    ray_splay_remove_tree(side);
}

static void prepare(void)
{
    /* Without links in it, for the engine has the symbol file's real path. */
    char *tmp = realpath(getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp", NULL);
    snprintf(home, sizeof home, "%s/zuray_disk_%ld", tmp ? tmp : "/tmp", (long)getpid());
    free(tmp);
    told = mmap(NULL, sizeof *told, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0);
    if (told == MAP_FAILED) exit(3);
    disk_last = told->last;
    /* One thread, or a forked process would lack the others. */
    if (!ray_runtime_create(0, NULL) || ray_pool_init_total(1) != RAY_OK) exit(3);
}

static void each_way(disk_fault fault)
{
    prepare();
    static const write_test *const tests[] = {&splayed_new, &splayed_over, &parted_new, &parted_empty, &parted_add, &parted_over};
    for (size_t i = 0; i < sizeof tests / sizeof *tests; i++)
        for (int one_flush = 0; one_flush <= tests[i]->parted; one_flush++)
            check_writes(tests[i], fault, one_flush);
}

static void write_with_a_failure(void) { each_way(DISK_FAILS); }
static void write_to_a_full_disk(void) { each_way(DISK_FULL); }
static void write_that_is_killed(void) { each_way(DISK_STOPS); }
static void write_in_a_power_cut(void) { each_way(DISK_LOSES); }

/* The symbol file cannot grow, or only a little, while the session has it open. */
static void write_to_a_file_that_cannot_grow(void)
{
    prepare();
    static const write_test *const tests[] = {&splayed_over, &parted_add, &parted_over};
    char side[PATH + 8], root[PATH + 8];
    snprintf(side, sizeof side, "%s-side", home);
    snprintf(root, sizeof root, "%s/store", home);
    for (int i = 0; i < 3 * 8; i++) {
        const write_test *test = tests[i % 3];
        mkdir(home, 0755);
        mkdir(side, 0755);
        job this = {.root = root, .table = test->before, .record = "old", .parted = test->parted, .side = side};
        apart(do_write, &this);
        CHECK(told->error[0] == '\0');
        this.table = test->after;
        this.record = "new";
        this.limit = i / 3 + 1;
        this.same = 1;
        CHECK(apart(do_write, &this) == 0);
        CHECK(strncmp(told->error, "io: ", 4) == 0);
        CHECK(strncmp(told->state, test->old, strlen(test->old)) == 0);
        CHECK(told->error_2[0] == '\0');
        CHECK(strncmp(told->state_2, test->new, strlen(test->new)) == 0);
        if (failures) { say("  test %d, limit %d: %s\n  %s\n  %s\n  %s\n", i % 3, this.limit, told->error, told->state, told->error_2, told->state_2); break; }
        ray_splay_remove_tree(home);
        ray_splay_remove_tree(side);
    }
}

/* ---- opening one while something happens -------------------------------- */

static void let_write(void)
{
    told->turn = 1;
    while (told->turn == 1) usleep(100);
}

/* Open the store as ray_open() does in one try, and write it in another process before
 * call `at`, or ask for a stop there when there is no table to write. */
static void do_open(void *arg)
{
    const job *in = arg;
    char record[32], now[32] = "", path[PATH + 64], *state = told->state;
    /* A session that has it open knows its symbols already. */
    ray_t *open = in->same ? open_store(in->root, in->parted, told->state_2, record) : NULL;
    pid_t writer = in->table ? fork() : -1;
    if (writer == 0) {
        while (!told->turn) usleep(100);
        if (told->turn == 1) {
            write_store(in, DISK_WORKS, told->error);
            told->turn = 2;
        }
        _exit(0);
    }
    disk_meanwhile = in->table ? let_write : ray_request_interrupt;
    int before = open_files();
    disk_watch(home, in->side, DISK_WAITS, in->at, 0);
    ray_t *t = open_store(in->root, in->parted, state, record);
    /* The record of a table in parts counts the writes, and R looks at it again. */
    snprintf(path, sizeof path, "%s/.zuray-t", in->root);
    if (in->parted) contents(path, now, sizeof now);
    told->calls = disk_calls;
    disk_watch("", "", DISK_WORKS, 0, 0);
    ray_clear_interrupt();
    if (!told->turn) told->turn = 3;
    if (writer > 0) waitpid(writer, NULL, 0);
    const char *code = t && RAY_IS_ERR(t) ? ray_err_code(t) : "";
    if (in->parted && strcmp(now, record) != 0) code = "changed";
    if (code[0]) {
        snprintf(state, sizeof told->state, "%s", code);
        drop(t);
    } else {
        put_table(t, record, state);
    }
    told->left_open = open_files() - before;
    look(in->root, in->parted, told->state_2);
    if (open) drop(open);
}

static void check_opens(const write_test *test, int replace)
{
    char root[PATH + 8], side[PATH + 8], old[600], new[600];
    snprintf(root, sizeof root, "%s/store", home);
    snprintf(side, sizeof side, "%s-side", home);
    snprintf(old, sizeof old, "%s (old)", test->old);
    snprintf(new, sizeof new, "%s (new)", test->new);
    int olds = 0, news = 0, stopped = 0, calls = 1;
    for (int at = 1; at <= calls + 1 && !failures; at++) {
        for (int same = 0; same < 2; same++) {
            make_base(test, root, side);
            memset(told, 0, sizeof *told);
            CHECK(apart(do_open, &(job){.root = root, .table = replace ? test->after : NULL, .record = "new",
                .parted = test->parted, .side = side, .at = at, .same = same}) == 0);
            if (told->calls > calls) calls = told->calls;
            int is_old = strcmp(told->state, old) == 0, is_new = strcmp(told->state, new) == 0;
            int is_stopped = strcmp(told->state, replace ? "changed" : "cancel") == 0;
            olds += is_old;
            news += is_new;
            stopped += is_stopped;
            CHECK(is_old || is_new || is_stopped);
            CHECK(at <= told->calls || is_old || is_stopped);
            CHECK(told->error[0] == '\0' && told->left_open == 0);
            /* The next try has it. */
            CHECK(strcmp(told->state_2, told->turn == 2 ? new : old) == 0);
            if (failures) say("  call %d of %d, %s, open before: %d; %d files stay open\n    %s\n    %s\n    %s\n", at,
                told->calls, told->last, same, told->left_open, told->error, told->state, told->state_2);
            ray_splay_remove_tree(home);
            ray_splay_remove_tree(side);
        }
    }
    CHECK(calls > 2 && olds > 0 && stopped > 0 && (news > 0) == replace);
    if (getenv("ZT_SAY")) say("  %d calls: %d old, %d new, %d stopped\n", calls, olds, news, stopped);
}

static void open_while_it_is_replaced(void)
{
    prepare();
    check_opens(&splayed_over, 1);
    check_opens(&parted_add, 1);
    check_opens(&parted_over, 1);
}

static void open_until_a_stop(void)
{
    prepare();
    check_opens(&splayed_over, 0);
    check_opens(&parted_over, 0);
}

/* A row with a date that is not among the partitions is an error, not a row less, or one
 * in another partition. The dates come from zuray_store_days(), so R never asks for it. */
static void write_a_date_without_a_partition(void)
{
    prepare();
    char root[PATH + 8], table[200];
    snprintf(root, sizeof root, "%s/store", home);
    mkdir(home, 0755);
    ray_fd_t lock;
    CHECK(!zuray_lock_store(root, &lock));
    static const int others[] = {DAY_1 - 1, DAY_1 + 1, -730485, -730486, ZURAY_DAYS - 730486, ZURAY_DAYS - 730485};
    for (size_t i = 0; i < sizeof others / sizeof *others; i++) {
        snprintf(table, sizeof table, "(table [d x] (list (as 'DATE [%d %d]) [1 2]))", DAY_1, others[i]);
        ray_t *t = ray_eval_str(table);
        CHECK(!RAY_IS_ERR(t));
        ray_t *no = zuray_write_parted(&(zuray_partition_job){.table = t, .root = root, .name = "t", .n = 1,
            .dirs = all_days, .days = (const int32_t[]){DAY_1}, .replace = 1, .pending = {"pending", 7},
            .record = {"new", 3}});
        CHECK(no && strcmp(ray_err_code(no), "range") == 0);
        told->files[0] = '\0';
        list(root, "", told->files, sizeof told->files);
        CHECK(told->files[0] == '\0');
        if (no) ray_error_free(no);
        ray_release(t);
    }
    zuray_unlock_store(lock);
    ray_splay_remove_tree(home);
}

int main(int argc, char **argv)
{
    static const test_case cases[] = {
        CASE(write_with_a_failure), CASE(write_to_a_full_disk),
        CASE(write_that_is_killed), CASE(write_in_a_power_cut),
        CASE(write_to_a_file_that_cannot_grow), CASE(write_a_date_without_a_partition),
        CASE(open_while_it_is_replaced), CASE(open_until_a_stop),
    };
    return run_case(argc, argv, cases, sizeof cases / sizeof *cases);
}
