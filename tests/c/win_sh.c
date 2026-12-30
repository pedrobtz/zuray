/* system() and _popen() with a POSIX shell on Windows. The command goes into a file
 * that the shell reads, so that nothing in it has to be quoted for cmd.exe. ZT_SH is
 * the shell, which tools/ci/upstream-suite.sh sets to that of Rtools. */
#include <process.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

FILE *zt_sh_popen(const char *command, const char *mode);
int zt_sh_system(const char *command);

static const char *shell(void)
{
    const char *sh = getenv("ZT_SH");
    return sh && *sh ? sh : "sh.exe";
}

/* A file with the command, in the directory for this test. A second one can be read
 * while the first still runs, so each has its own. */
static int script(const char *command, char *path, size_t room)
{
    static int n;
    const char *tmp = getenv("TMPDIR");
    snprintf(path, room, "%s/sh_%ld_%d.sh", tmp && *tmp ? tmp : ".", (long)getpid(), n++);
    FILE *f = fopen(path, "wb");
    if (!f) return 0;
    /* The shell's own tools, before others of the same name. */
    int ok = fprintf(f, "PATH=/usr/bin:$PATH\n%s\n", command) > 0;
    return fclose(f) == 0 && ok;
}

int zt_sh_system(const char *command)
{
    char path[1100], quoted[1110];
    if (!script(command, path, sizeof path)) return -1;
    snprintf(quoted, sizeof quoted, "\"%s\"", path); /* for _spawnlp() does not */
    return (int)_spawnlp(_P_WAIT, shell(), "sh", quoted, (char *)NULL);
}

FILE *zt_sh_popen(const char *command, const char *mode)
{
    char path[1100], line[2300];
    if (!script(command, path, sizeof path)) return NULL;
    /* cmd.exe takes off the outer quotes. */
    snprintf(line, sizeof line, "\"\"%s\" \"%s\"\"", shell(), path);
    return _popen(line, mode);
}
