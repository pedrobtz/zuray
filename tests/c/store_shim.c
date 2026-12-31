/* zuray_store.c, with another process that adds to a file between the look at its size
 * and the look at what is in it. See shim.h. */
#include "core/platform.h"
#include "shim.h"

#include <sys/stat.h>

void (*zt_sized)(const char *path);
static void *zt_map_file(const char *path, size_t *size);

#define ray_vm_map_file zt_map_file
#include "zuray_store.c"
#undef ray_vm_map_file

/* On Linux a mapped file shows what is written to it later, on macOS it does not. So the
 * file is mapped with what was added, and has the size from before. */
static void *zt_map_file(const char *path, size_t *size)
{
    struct stat before;
    int there = zt_sized && stat(path, &before) == 0;
    if (there) zt_sized(path);
    void *map = ray_vm_map_file(path, size);
    if (map && there) *size = (size_t)before.st_size;
    return map;
}
