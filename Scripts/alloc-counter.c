/* Heap allocation counter for the "no heap" check on Linux.
 *
 *   clang -shared -fPIC -O2 Scripts/alloc-counter.c -o .build/alloc-counter.so
 *   LD_PRELOAD=.build/alloc-counter.so json-probe
 *
 * Intercepts all glibc allocation functions and forwards them to __libc_*; json-probe finds
 * alloc_counter_value via dlsym and compares the counter before and after running the core paths. */
#include <errno.h>
#include <stddef.h>

extern void *__libc_malloc(size_t);
extern void *__libc_calloc(size_t, size_t);
extern void *__libc_realloc(void *, size_t);
extern void *__libc_memalign(size_t, size_t);

static volatile long counter;

long alloc_counter_value(void) { return counter; }

void *malloc(size_t n) { counter++; return __libc_malloc(n); }
void *calloc(size_t a, size_t b) { counter++; return __libc_calloc(a, b); }
void *realloc(void *p, size_t n) { counter++; return __libc_realloc(p, n); }
void *memalign(size_t al, size_t n) { counter++; return __libc_memalign(al, n); }
void *aligned_alloc(size_t al, size_t n) { counter++; return __libc_memalign(al, n); }
int posix_memalign(void **out, size_t al, size_t n) {
    counter++;
    void *p = __libc_memalign(al, n);
    if (!p) return ENOMEM;
    *out = p;
    return 0;
}
