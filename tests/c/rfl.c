/* rfl <file.rfl>: run one of upstream's Rayfall test files by the rules of its
 * own driver (run_rfl_file() in upstream's test/main.c), and print one line:
 *
 *   PASS <file> | SKIP <file> <why> | FAIL <file>:<line> <what>
 *
 * It uses the engine's public API only, so the same source links against the
 * package's objects and, with -DRFL_UPSTREAM, against upstream's own library.
 * There it also gives the runtime an event loop, as upstream's driver does.
 *
 * It sees the values and errors of queries, not what R would make of them. */
#include <rayforce.h>

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef _WIN32
#include <direct.h>
#define make_dir(p) _mkdir(p)
#else
#include <netinet/in.h>
#include <sys/socket.h>
#define make_dir(p) mkdir(p, 0700)
#endif

extern bool ray_expr_disable; /* the engine's fused evaluator, off */

#ifdef RFL_UPSTREAM
static void engine_text(void) {}
#else
/* The package's engine queues its output: pass it on, as a program would. */
typedef struct zuray_text {
    struct zuray_text *next;
    int is_stderr;
    size_t len, cap;
    char text[];
} zuray_text;
zuray_text *zuray_text_take(void);
const char *zuray_fatal_message(void);
static void engine_text(void)
{
    for (zuray_text *t; (t = zuray_text_take()); free(t))
        fwrite(t->text, 1, t->len, stderr);
}
#endif

/* ---- the "/tmp" of the test files --------------------------------------- */

static char root[1024]; /* this process's own directory */

/* Whether a "/tmp" path starts at s[i], and is not part of a longer name. */
static bool tmp_at(const char *s, size_t i)
{
    static const char *word = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-/~";
    if (strncmp(s + i, "/tmp", 4) != 0) return false;
    if (i > 0 && strchr(word, s[i - 1])) return false;
    return strchr("/\"\\' );\n\t", s[i + 4]) != NULL; /* or the final NUL */
}

/* `s` with every such path moved under `root`, and `s` freed. */
static char *move_tmp(char *s)
{
    size_t n = strlen(s), r = strlen(root), hits = 0, o = 0;
    for (size_t i = 0; i < n; i++) hits += tmp_at(s, i);
    char *out = malloc(n + hits * r + 1);
    if (!out) exit(2);
    for (size_t i = 0; i < n;) {
        if (tmp_at(s, i)) { memcpy(out + o, root, r); o += r; i += 4; }
        else out[o++] = s[i++];
    }
    out[o] = '\0';
    free(s);
    return out;
}

/* ---- values ------------------------------------------------------------- */

static void drop(ray_t *v)
{
    if (v && RAY_IS_ERR(v)) ray_error_free(v); else ray_release(v);
}

/* The printed form, NUL-terminated; the caller frees it. */
static char *shown(ray_t *v, size_t *len)
{
    ray_t *f = v ? ray_fmt(v, 0) : NULL;
    size_t n = f && !RAY_IS_ERR(f) ? ray_str_len(f) : 0;
    char *s = malloc(n + 1);
    if (!s) exit(2);
    if (n) memcpy(s, ray_str_ptr(f), n);
    s[n] = '\0';
    drop(f);
    if (len) *len = n;
    return s;
}

/* `marker` outside string literals. As upstream has it, a backslash hides the
 * next character anywhere. */
static char *find_marker(char *s, const char *marker)
{
    bool in_string = false;
    for (; *s; s++) {
        if (*s == '\\') { if (!*++s) break; continue; }
        if (*s == '"') { in_string = !in_string; continue; }
        if (!in_string && strncmp(s, marker, strlen(marker)) == 0) return s;
    }
    return NULL;
}

static bool failed(const char *path, int line, const char *why, ray_t *got, const char *src)
{
    char *s = shown(got, NULL);
    const char *msg = got && RAY_IS_ERR(got) ? ray_err_msg(got) : NULL;
    printf("FAIL %s:%d %s, got \"%.160s\"%s%.160s -- %.160s\n", path, line, why, s,
           msg ? " " : "", msg ? msg : "", src);
    free(s);
    return false;
}

/* Run one line. Counts assertions in *n. */
static bool run_line(const char *path, int line, char *src, int *n)
{
    char *eq = find_marker(src, " -- "), *er = find_marker(src, " !- ");
    bool ok = true;
    if (eq) {
        size_t na, nb;
        ++*n;
        *eq = '\0';
        ray_t *a = ray_eval_str(src);
        if (a && RAY_IS_ERR(a)) { ok = failed(path, line, "error", a, src); drop(a); return ok; }
        ray_t *b = ray_eval_str(eq + 4);
        char *sa = shown(a, &na), *sb = shown(b, &nb);
        char why[256];
        snprintf(why, sizeof why, "want \"%.160s\"", sb);
        if (b && RAY_IS_ERR(b)) ok = failed(path, line, "error on the right", b, eq + 4);
        else if (!a != !b || na != nb || memcmp(sa, sb, na) != 0) ok = failed(path, line, why, a, src);
        free(sa); free(sb);
        drop(a); drop(b);
    } else if (er) {
        ++*n;
        *er = '\0';
        ray_t *v = ray_eval_str(src);
        char *s = shown(v, NULL), why[256];
        snprintf(why, sizeof why, "want an error with \"%.160s\"", er + 4);
        if (!v || !RAY_IS_ERR(v) || !strstr(s, er + 4)) ok = failed(path, line, why, v, src);
        free(s);
        drop(v);
    } else {
        ray_t *v = ray_eval_str(src);
        if (v && RAY_IS_ERR(v)) ok = failed(path, line, "error", v, src);
        drop(v);
    }
    engine_text();
#ifndef RFL_UPSTREAM
    if (ok && zuray_fatal_message()) {
        printf("FAIL %s:%d fatal: %s\n", path, line, zuray_fatal_message());
        ok = false;
    }
#endif
    return ok;
}

static bool run_text(const char *path, char *src)
{
    int line = 0, n = 0;
    for (char *l = src, *next; l; l = next) {
        line++;
        next = strchr(l, '\n');
        if (next) *next++ = '\0';
        size_t len = strlen(l);
        while (len && strchr(" \t\r", l[len - 1])) l[--len] = '\0';
        l += strspn(l, " \t");
        if (!*l || strncmp(l, ";;", 2) == 0) continue;
        if (!run_line(path, line, l, &n)) return false;
    }
    if (n) return true;
    printf("FAIL %s:0 no assertions\n", path);
    return false;
}

static char *read_file(const char *path)
{
    FILE *f = fopen(path, "rb");
    long n;
    if (!f || fseek(f, 0, SEEK_END) != 0 || (n = ftell(f)) < 0) return NULL;
    rewind(f);
    char *s = malloc((size_t)n + 1);
    if (!s || fread(s, 1, (size_t)n, f) != (size_t)n) return NULL;
    s[n] = '\0';
    fclose(f);
    return s;
}

static bool has_ipv6(void)
{
#ifdef _WIN32
    return false;
#else
    struct sockaddr_in6 a = {.sin6_family = AF_INET6, .sin6_addr = IN6ADDR_LOOPBACK_INIT};
    int s = socket(AF_INET6, SOCK_STREAM, 0);
    bool ok = s >= 0 && bind(s, (struct sockaddr *)&a, sizeof a) == 0;
    if (s >= 0) close(s);
    return ok;
#endif
}

/* Why this file cannot run here, or NULL. */
static const char *unmet(const char *src)
{
#ifdef _WIN32
    /* The shell is there (win_sh.c), but the program that some of the files start is
     * upstream's own, which does not compile here. */
    if (strstr(src, ";; @requires: posix") && (strstr(src, "./rayforce") || strstr(src, "serve.sh")))
        return "requires upstream's program";
#endif
#ifndef __linux__
    if (strstr(src, ";; @requires: linux")) return "requires Linux";
#endif
    if (strstr(src, ";; @requires: ipv6") && !has_ipv6()) return "requires IPv6";
    return NULL;
}

int main(int argc, char **argv)
{
    char *src = argc == 2 ? read_file(argv[1]) : NULL;
    if (!src) { fprintf(stderr, "usage: rfl <file.rfl>\n"); return 2; }
    const char *path = argv[1], *why = unmet(src), *tmp = getenv("TMPDIR");
    if (why) { printf("SKIP %s %s\n", path, why); return 0; }
    snprintf(root, sizeof root, "%s/rayforce_t.%ld", tmp && *tmp ? tmp : "/tmp", (long)getpid());
    /* It goes into Rayfall strings, where a backslash starts an escape. */
    for (char *c = root; *c; c++) if (*c == '\\') *c = '/';
    if (make_dir(root) != 0) { perror(root); return 2; }

    bool ok = true;
    int passes = strstr(src, ";; @also-unfused") ? 2 : 1;
    ray_runtime_t *rt = ray_runtime_create(0, NULL);
    if (!rt) { fprintf(stderr, "the engine did not start\n"); return 2; }
#ifdef RFL_UPSTREAM
    ray_poll_t *poll = ray_poll_create();
    if (poll) ray_runtime_set_poll(poll);
#endif
    for (int i = 0; ok && i < passes; i++) {
        char *text = read_file(path);
        if (!text) return 2;
        ray_expr_disable = i == 1;
        text = move_tmp(text);
        ok = run_text(path, text);
        free(text);
    }
    if (ok) printf("PASS %s\n", path);
    fflush(stdout);
#ifdef RFL_UPSTREAM
    if (poll) { ray_runtime_set_poll(NULL); ray_poll_destroy(poll); }
#endif
    ray_runtime_destroy(rt);
    engine_text();
    free(src);
    return ok ? 0 : 1;
}
