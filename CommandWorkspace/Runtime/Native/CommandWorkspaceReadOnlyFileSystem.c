#include "CommandWorkspaceReadOnlyFileSystem.h"

#include <string.h>
#include <sys/stat.h>

#include "fs/real.h"
#include "kernel/errno.h"

static int is_command_path(const char *path) {
    if (path[0] == '/')
        path++;
    return strncmp(path, "bin/", 4) == 0 && path[4] != '\0';
}

static void apply_managed_mode(const char *path, struct statbuf *stat) {
    if (S_ISREG(stat->mode) && is_command_path(path))
        stat->mode |= 0111;
}

static int readonly_mount(struct mount *mount) {
    return realfs.mount(mount);
}

static struct fd *readonly_open(
    struct mount *mount,
    const char *path,
    int flags,
    int mode
) {
    const int mutationFlags = O_WRONLY_ | O_RDWR_ | O_CREAT_ | O_TRUNC_ | O_APPEND_;
    if (flags & mutationFlags)
        return ERR_PTR(_EROFS);
    return realfs_open(mount, path, flags, mode);
}

static int readonly_stat(
    struct mount *mount,
    const char *path,
    struct statbuf *stat
) {
    int err = realfs_stat(mount, path, stat);
    if (err >= 0)
        apply_managed_mode(path, stat);
    return err;
}

static int readonly_fstat(struct fd *fd, struct statbuf *stat) {
    int err = realfs_fstat(fd, stat);
    if (err < 0)
        return err;

    char path[MAX_PATH];
    err = realfs_getpath(fd, path);
    if (err < 0)
        return err;
    apply_managed_mode(path, stat);
    return 0;
}

const struct fs_ops commandworkspace_readonlyfs = {
    .name = "commandworkspace-readonly",
    .magic = 0x6377726f,
    .mount = readonly_mount,
    .statfs = realfs_statfs,
    .open = readonly_open,
    .readlink = realfs_readlink,
    .close = realfs_close,
    .stat = readonly_stat,
    .fstat = readonly_fstat,
    .getpath = realfs_getpath,
};
