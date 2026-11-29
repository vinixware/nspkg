/* SPDX-License-Identifier: GPL-2.0-or-later */
#include <signal.h>
#include <sys/resource.h>

static int v_alpm_limit_database_write(void) {
    struct rlimit limit;
    struct sigaction action = {.sa_handler = SIG_IGN};
    if(getrlimit(RLIMIT_FSIZE, &limit) != 0) { return -1; }
    if(limit.rlim_cur > 128) { limit.rlim_cur = 128; }
    sigemptyset(&action.sa_mask);
    if(sigaction(SIGXFSZ, &action, NULL) != 0) { return -1; }
    return setrlimit(RLIMIT_FSIZE, &limit);
}
