/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef ALPM_V_NATIVE_DOWNLOAD_H
#define ALPM_V_NATIVE_DOWNLOAD_H
#include <stdint.h>
#include <signal.h>
#include <sys/stat.h>

typedef struct v_alpm_download_control {
    volatile sig_atomic_t interrupted;
} v_alpm_download_control;

static int v_alpm_download_stat(int fd, int64_t *size, uint32_t *mode, uint64_t *links) {
    struct stat info;
    if(fstat(fd, &info) != 0) { return -1; }
    *size = info.st_size;
    *mode = info.st_mode;
    *links = info.st_nlink;
    return 0;
}
#endif
