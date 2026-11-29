/* test-only allocator for list.v; never injected into the V runtime */
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static long list_alloc_budget = -1;
static void *list_alloc_pointers[4096];
static int list_alloc_count = 0;

static void list_alloc_fail_after(long n) { list_alloc_budget = n; }
static int list_alloc_live(void) { return list_alloc_count; }

static void *list_alloc_malloc(size_t size) {
    if(list_alloc_budget == 0) { return NULL; }
    if(list_alloc_budget > 0) { list_alloc_budget--; }
    void *ptr = malloc(size);
    if(ptr) {
        if(list_alloc_count == 4096) { abort(); }
        list_alloc_pointers[list_alloc_count++] = ptr;
    }
    return ptr;
}

static void list_alloc_free(void *ptr) {
    if(!ptr) { return; }
    for(int i = 0; i < list_alloc_count; i++) {
        if(list_alloc_pointers[i] == ptr) {
            list_alloc_pointers[i] = list_alloc_pointers[--list_alloc_count];
            free(ptr);
            return;
        }
    }
    fputs("list freed an unowned or already freed allocation\n", stderr);
    abort();
}

static void *list_alloc_calloc(size_t n, size_t size) {
    void *ptr = list_alloc_malloc(n * size);
    if(ptr) { memset(ptr, 0, n * size); }
    return ptr;
}

static char *list_alloc_strdup(const char *data) {
    size_t size = strlen(data) + 1;
    char *ptr = list_alloc_malloc(size);
    if(ptr) { memcpy(ptr, data, size); }
    return ptr;
}
