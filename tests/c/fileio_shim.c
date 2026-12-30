/* store/fileio.c, of which the test says whether one call flushes a whole tree, and
 * whose system calls go to disk.c. See disk.h. */
#include "core/platform.h"
#include "store/fileio.h"
#include "disk.h"

#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#define ray_file_sync_tree_begin real_sync_tree_begin
#define ray_file_sync_tree_end real_sync_tree_end
#define syscall disk_syscall
#include "store/fileio.c"
#undef ray_file_sync_tree_begin
#undef ray_file_sync_tree_end

int ray_file_sync_tree_begin(const char *root)
{
    return disk_one_flush == 1 ? open(root, O_RDONLY) : RAY_SYNC_TREE_NONE;
}

bool ray_file_sync_tree_end(int handle)
{
    if (handle < 0) return false;
    close(handle);
    return disk_sync_all() == 0;
}
