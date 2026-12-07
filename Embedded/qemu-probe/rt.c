#include <stddef.h>
#include <stdint.h>
void *memset(void *d, int c, size_t n){unsigned char*p=d;while(n--)*p++=(unsigned char)c;return d;}
void *memcpy(void *d, const void *s, size_t n){unsigned char*p=d;const unsigned char*q=s;while(n--)*p++=*q++;return d;}
void *memmove(void *d, const void *s, size_t n){unsigned char*p=d;const unsigned char*q=s;if(p<q)while(n--)*p++=*q++;else{p+=n;q+=n;while(n--)*--p=*--q;}return d;}
int posix_memalign(void **p, size_t a, size_t n){(void)p;(void)a;(void)n;return 12;}
void free(void *p){(void)p;}
extern void swift_main(void);
#if defined(__arm__)
static inline long semi(long op, void *arg){register long r0 __asm__("r0")=op;register void*r1 __asm__("r1")=arg;__asm__ volatile("bkpt 0xab":"+r"(r0):"r"(r1):"memory");return r0;}
#else
static inline long semi(long op, void *arg){register long a0 __asm__("a0")=op;register void*a1 __asm__("a1")=arg;
 __asm__ volatile(".option push\n.option norvc\nslli x0,x0,0x1f\nebreak\nsrai x0,x0,7\n.option pop":"+r"(a0):"r"(a1):"memory");return a0;}
#endif
void sh_putc(uint8_t c){char ch=(char)c;semi(0x03,&ch);}
void sh_exit(int code){ semi(0x18,(void*)(long)(code?0x20024:0x20026)); for(;;){} }
extern char __stack_top[];
#if defined(__arm__)
void reset(void){swift_main();}
__attribute__((section(".vectors"),used)) void *vectors[2]={__stack_top,(void*)reset};
#else
__attribute__((naked,section(".text.start"))) void _start(void){__asm__("la sp, __stack_top\n call swift_main\n1: j 1b");}
#endif
#if defined(__arm__)
/* Cortex-M0: no LDREX/STREX; single-core stubs (no interrupts in this test) */
void __atomic_store_4(volatile uint32_t *p, uint32_t v, int m){(void)m;*p=v;}
uint32_t __atomic_load_4(volatile uint32_t *p, int m){(void)m;return *p;}
uint32_t __atomic_fetch_add_4(volatile uint32_t *p, uint32_t v, int m){(void)m;uint32_t o=*p;*p=o+v;return o;}
uint32_t __atomic_fetch_sub_4(volatile uint32_t *p, uint32_t v, int m){(void)m;uint32_t o=*p;*p=o-v;return o;}
_Bool __atomic_compare_exchange_4(volatile uint32_t *p, uint32_t *e, uint32_t d, _Bool w, int s, int f){(void)w;(void)s;(void)f;if(*p==*e){*p=d;return 1;}*e=*p;return 0;}
void __aeabi_memclr(void *d, size_t n){memset(d,0,n);}
void __aeabi_memclr4(void *d, size_t n){memset(d,0,n);}
void __aeabi_memcpy(void *d, const void *s, size_t n){memcpy(d,s,n);}
void __aeabi_memcpy4(void *d, const void *s, size_t n){memcpy(d,s,n);}
#endif
