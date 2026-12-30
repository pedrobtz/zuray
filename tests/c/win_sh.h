/* In front of every engine file of the C test build on Windows (see the Makefile):
 * a shell command goes to a POSIX shell, not to cmd.exe, which upstream's tests do
 * not speak. The package itself runs no commands at all (design D15). */
#ifndef ZT_WIN_SH_H
#define ZT_WIN_SH_H
#include <stdio.h>
#include <stdlib.h>

int zt_sh_system(const char *command);
FILE *zt_sh_popen(const char *command, const char *mode);
#define system(command) zt_sh_system(command)
#define _popen(command, mode) zt_sh_popen(command, mode)

#endif
