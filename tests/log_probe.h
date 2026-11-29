#ifndef V_ALPM_LOG_PROBE_H
#define V_ALPM_LOG_PROBE_H
#include "../native_log.h"

static void v_alpm_log_probe_emit(v_alpm_log_callback callback, void *context,
        uint32_t level, const char *format, ...) {
    va_list args;
    va_start(args, format);
    if(callback) { callback(context, level, format, args); }
    va_end(args);
}
static void v_alpm_log_probe(v_alpm_log_callback callback, void *context,
        uint32_t level, const char *text, int number) {
    v_alpm_log_probe_emit(callback, context, level, "%s:%d\n", text, number);
}
#endif
