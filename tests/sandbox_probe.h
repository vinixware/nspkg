/* SPDX-License-Identifier: GPL-2.0-or-later */
#include <alpm.h>
#include <sys/personality.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
static volatile sig_atomic_t v_alpm_probe_signal_seen;
static void v_alpm_probe_signal_handler(int number) { v_alpm_probe_signal_seen = number; }
static int v_alpm_probe_install_signal(void) {
    struct sigaction action = {.sa_handler = v_alpm_probe_signal_handler};
    sigemptyset(&action.sa_mask);
    v_alpm_probe_signal_seen = 0;
    return sigaction(SIGINT, &action, NULL);
}
static int v_alpm_probe_signal_number(void) { return v_alpm_probe_signal_seen; }
static int v_alpm_probe_owner(const char *path) {
    struct stat info;
    return stat(path, &info) == 0 && info.st_uid == 0 && info.st_gid == 0;
}
static int v_alpm_probe_reference(void *handle, const char *user, const char *path, int filter) {
    /* user namespaces lack initial-namespace CAP_SYS_ADMIN; Landlock needs NNP. */
    if(prctl(PR_SET_NO_NEW_PRIVS, 1L, 0L, 0L, 0L) != 0) { return -1; }
    return alpm_sandbox_setup_child(handle, user, path, filter != 0);
}
static int v_alpm_probe_personality(void) { return personality(0xffffffffUL); }
static int v_alpm_probe_nnp(void) { return prctl(PR_GET_NO_NEW_PRIVS, 0L, 0L, 0L, 0L); }
static int v_alpm_probe_groups(void) { return getgroups(0, NULL); }
static int v_alpm_probe_exec(void) {
    pid_t child = fork();
    if(child < 0) { return -1; }
    if(child == 0) {
        char *args[] = {"true", NULL};
        execv("/usr/bin/true", args);
        _exit(errno == EACCES ? 42 : 43);
    }
    int status;
    while(waitpid(child, &status, 0) < 0) { if(errno != EINTR) { return -1; } }
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}
