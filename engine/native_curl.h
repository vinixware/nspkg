/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef ALPM_V_NATIVE_CURL_H
#define ALPM_V_NATIVE_CURL_H
#include <curl/curl.h>
#include <stdint.h>
/* typed access to curl's variadic ABI and message union; policy lives in V. */
static int v_alpm_curl_long(CURL *curl, int option, int64_t value) {
    return curl_easy_setopt(curl, (CURLoption) option, (long) value);
}
static int v_alpm_curl_offset(CURL *curl, int option, int64_t value) {
    return curl_easy_setopt(curl, (CURLoption) option, (curl_off_t) value);
}
static int v_alpm_curl_pointer(CURL *curl, int option, void *value) {
    return curl_easy_setopt(curl, (CURLoption) option, value);
}
static int v_alpm_curl_write(CURL *curl,
        size_t (*callback)(void *, size_t, size_t, void *)) {
    return curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, callback);
}
static int v_alpm_curl_header(CURL *curl,
        size_t (*callback)(void *, size_t, size_t, void *)) {
    return curl_easy_setopt(curl, CURLOPT_HEADERFUNCTION, callback);
}
static int v_alpm_curl_progress(CURL *curl,
        int (*callback)(void *, int64_t, int64_t, int64_t, int64_t)) {
    return curl_easy_setopt(curl, CURLOPT_XFERINFOFUNCTION,
            (curl_xferinfo_callback) callback);
}
static int v_alpm_curl_info_long(CURL *curl, int info, int64_t *value) {
    long result = 0;
    CURLcode status = curl_easy_getinfo(curl, (CURLINFO) info, &result);
    *value = result;
    return status;
}
static int v_alpm_curl_info_offset(CURL *curl, int info, int64_t *value) {
    curl_off_t result = 0;
    CURLcode status = curl_easy_getinfo(curl, (CURLINFO) info, &result);
    *value = result;
    return status;
}
static int v_alpm_curl_info_string(CURL *curl, int info, char **value) {
    return curl_easy_getinfo(curl, (CURLINFO) info, value);
}
static int v_alpm_curl_message_result(CURLMsg *message) {
    return message->data.result;
}
static int v_alpm_curl_payload(CURL *curl, void **value) {
    return curl_easy_getinfo(curl, CURLINFO_PRIVATE, value);
}
#endif
