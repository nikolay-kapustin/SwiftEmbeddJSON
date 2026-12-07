/* Mini runtime for json-probe on targets without an OS: armv6m and rv32 under QEMU (semihosting)
 * and wasm32-unknown-none-wasm (output via the env.putchar import).
 * There is no allocator: posix_memalign always returns ENOMEM, and if Swift code
 * touches the heap, the symbol ends up in the ELF and the allocator check sees it. */
#include <stddef.h>
#include <stdint.h>

void *memset(void *d, int c, size_t n) { unsigned char *p = d; while (n--) *p++ = (unsigned char)c; return d; }
void *memcpy(void *d, const void *s, size_t n) { unsigned char *p = d; const unsigned char *q = s; while (n--) *p++ = *q++; return d; }
void *memmove(void *d, const void *s, size_t n) {
    unsigned char *p = d; const unsigned char *q = s;
    if (p < q) while (n--) *p++ = *q++; else { p += n; q += n; while (n--) *--p = *--q; }
    return d;
}
int memcmp(const void *a, const void *b, size_t n) {
    const unsigned char *p = a, *q = b;
    for (; n; n--, p++, q++) if (*p != *q) return *p - *q;
    return 0;
}
int posix_memalign(void **p, size_t a, size_t n) { (void)p; (void)a; (void)n; return 12; }
void free(void *p) { (void)p; }


#if defined(__wasm__)
__attribute__((import_module("env"), import_name("putchar"))) int host_putchar(int c);
int putchar(int c) { return host_putchar(c); }
/* On wasm, Swift emits the entry point under the C ABI name __main_argc_argv. */
extern int __main_argc_argv(int argc, char **argv);
__attribute__((export_name("run"))) int run(void) { return __main_argc_argv(0, 0); }
#else
extern int main(int argc, char **argv);
#  if defined(__arm__)
static inline long semihost(long op, void *arg) {
    register long r0 __asm__("r0") = op; register void *r1 __asm__("r1") = arg;
    __asm__ volatile("bkpt 0xab" : "+r"(r0) : "r"(r1) : "memory");
    return r0;
}
/* Cortex-M0/M0+ has no LDREX/STREX: single-core atomics for the Embedded Swift runtime. */
void __atomic_store_4(volatile uint32_t *p, uint32_t v, int m) { (void)m; *p = v; }
uint32_t __atomic_load_4(volatile uint32_t *p, int m) { (void)m; return *p; }
uint32_t __atomic_fetch_add_4(volatile uint32_t *p, uint32_t v, int m) { (void)m; uint32_t o = *p; *p = o + v; return o; }
uint32_t __atomic_fetch_sub_4(volatile uint32_t *p, uint32_t v, int m) { (void)m; uint32_t o = *p; *p = o - v; return o; }
_Bool __atomic_compare_exchange_4(volatile uint32_t *p, uint32_t *e, uint32_t d, _Bool w, int s, int f) {
    (void)w; (void)s; (void)f; if (*p == *e) { *p = d; return 1; } *e = *p; return 0;
}
void __aeabi_memclr(void *d, size_t n) { memset(d, 0, n); }
void __aeabi_memclr4(void *d, size_t n) { memset(d, 0, n); }
void __aeabi_memclr8(void *d, size_t n) { memset(d, 0, n); }
/* AEABI: argument order is (dest, n, c), unlike memset. */
void __aeabi_memset(void *d, size_t n, int c) { memset(d, c, n); }
void __aeabi_memset4(void *d, size_t n, int c) { memset(d, c, n); }
void __aeabi_memset8(void *d, size_t n, int c) { memset(d, c, n); }
void __aeabi_memcpy(void *d, const void *s, size_t n) { memcpy(d, s, n); }
void __aeabi_memcpy4(void *d, const void *s, size_t n) { memcpy(d, s, n); }
void __aeabi_memcpy8(void *d, const void *s, size_t n) { memcpy(d, s, n); }
void __aeabi_memmove(void *d, const void *s, size_t n) { memmove(d, s, n); }
#  else
static inline long semihost(long op, void *arg) {
    register long a0 __asm__("a0") = op; register void *a1 __asm__("a1") = arg;
    __asm__ volatile(".option push\n.option norvc\nslli x0,x0,0x1f\nebreak\nsrai x0,x0,7\n.option pop"
                     : "+r"(a0) : "r"(a1) : "memory");
    return a0;
}
#  endif
int putchar(int c) { char ch = (char)c; semihost(0x03 /* SYS_WRITEC */, &ch); return c; }
static void sh_exit(int code) {
    /* SYS_EXIT; on 32-bit targets the reason code is passed directly. */
    semihost(0x18, (void *)(long)(code ? 0x20024 /* RunTimeErrorUnknown */ : 0x20026 /* ApplicationExit */));
    for (;;) {}
}
void start_c(void) { sh_exit(main(0, 0)); }

extern char __stack_top[];
#  if defined(__arm__)
__attribute__((section(".vectors"), used)) void *vectors[2] = { __stack_top, (void *)start_c };
#  else
__attribute__((naked, section(".text.start"))) void _start(void) {
    __asm__("la sp, __stack_top\n call start_c\n1: j 1b");
}
#  endif
#endif

/* Lower bound of the stack for the recursion depth measurement (json-probe, RecursionChecks.swift).
 * MCU: end of .bss from the linker script. wasm-none: linked with --stack-first, stack is [0, 64 KiB). */
#if defined(__wasm__)
unsigned long probe_stack_limit(void) { return 0; }
#else
extern char __stack_limit[];
unsigned long probe_stack_limit(void) { return (unsigned long)__stack_limit; }
#endif
