/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef V_ALPM_NATIVE_STORAGE_H
#define V_ALPM_NATIVE_STORAGE_H
#include <stdint.h>
#include <sys/stat.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>

typedef struct v_alpm_storage_info {
    uint32_t mode;
    uint32_t uid;
    uint32_t gid;
    uint64_t links;
} v_alpm_storage_info;

static int v_alpm_storage_stat(int directory, const char *name, v_alpm_storage_info *result) {
    struct stat info;
    if(fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) != 0) { return -1; }
    result->mode = info.st_mode;
    result->uid = info.st_uid;
    result->gid = info.st_gid;
    result->links = info.st_nlink;
    return 0;
}
static int v_alpm_storage_next(DIR *directory, char **name) {
    struct dirent *entry;
    errno = 0;
    entry = readdir(directory);
    if(!entry) { return errno ? -1 : 0; }
    *name = entry->d_name;
    return 1;
}
#endif
