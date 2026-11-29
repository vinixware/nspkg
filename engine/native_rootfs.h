/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef V_ALPM_NATIVE_ROOTFS_H
#define V_ALPM_NATIVE_ROOTFS_H
#include <stdint.h>
#include <fcntl.h>
#include <sys/stat.h>

typedef struct v_alpm_root_info {
    uint32_t mode;
    int64_t size;
    uint64_t device;
    uint64_t inode;
    uint64_t links;
} v_alpm_root_info;

static int v_alpm_root_stat(int directory, const char *name, v_alpm_root_info *result) {
    struct stat info;
    if(fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) != 0) { return -1; }
    result->mode = info.st_mode;
    result->size = info.st_size;
    result->device = info.st_dev;
    result->inode = info.st_ino;
    result->links = info.st_nlink;
    return 0;
}
static int v_alpm_root_duplicate(int fd) { return fcntl(fd, F_DUPFD_CLOEXEC, 0); }
#endif
