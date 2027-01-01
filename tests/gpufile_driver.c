// What tests/gpufile_check.py runs: gpu/files.h without the rest of q4g.  The bytes of a file
// are read from a piece of memory of exactly its size, so that the address sanitizer sees a
// read of one byte behind it.
#define _GNU_SOURCE
#include <fcntl.h>
#include <setjmp.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>
static jmp_buf back; static int armed;
static void die(const char *fmt, ...) {
    if (armed) longjmp(back, 1);
    va_list ap; va_start(ap, fmt); fputs("q4g: ", stderr); vfprintf(stderr, fmt, ap); fputc('\n', stderr); exit(1); }
#include "files.h"

static volatile uint64_t sum;
static int try(const uint8_t *m, size_t n) {             // 1: taken, and every byte of every tensor was read
    ntt = 0; armed = 1;
    if (setjmp(back)) { armed = 0; return 0; }
    gguf_read(m, n, "x"); armed = 0;
    for (int i = 0; i < ntt; i++) for (uint64_t k = 0; k < tt[i].size; k++) sum += tt[i].data[k];
    return 1; }

int main(int c, char **v) {
    const char *how = c > 2 ? v[1] : "";
    if (!strcmp(how, "full")) { FILE *f = fopen(v[2], "wb"); static char z[1 << 16]; if (!f) return 3;
        for (int i = 0; i < atoi(v[3]); i++) fputc(z[i & 65535], f);
        shut(f, v[2]); puts("complete"); return 0; }
    if (!strcmp(how, "once")) {                          // a disk that is full for one write, and has room again at the end
        FILE *f = fopen(v[2], "wb"); static char z[1 << 16]; struct rlimit old, none; if (!f || getrlimit(RLIMIT_FSIZE, &old)) return 3;
        none = old; none.rlim_cur = 100; signal(SIGXFSZ, SIG_IGN); setrlimit(RLIMIT_FSIZE, &none);
        fwrite(z, 1, sizeof z, f); fflush(f); setrlimit(RLIMIT_FSIZE, &old); fwrite(z, 1, 10, f);
        shut(f, v[2]); puts("complete"); return 0; }
    if (!strcmp(how, "find")) { gguf(v[2]); for (int i = 3; i < c; i++) { tens *x = find("%s", v[i]); printf("%s %llu\n", x->name, (unsigned long long) x->size); } return 0; }
    FILE *f = fopen(v[2], "rb"); if (!f) return 3;
    fseek(f, 0, SEEK_END); size_t n = ftell(f); rewind(f); uint8_t *m = malloc(n); if (fread(m, 1, n, f) != n) return 3; fclose(f);
    if (!strcmp(how, "table")) { gguf_read(m, n, v[2]);
        for (int i = 0; i < ntt; i++) printf("%s %u %u %llu %llu %llu %llu %llu %lld\n", tt[i].name, tt[i].type, tt[i].nd, (unsigned long long) tt[i].d[0], (unsigned long long) tt[i].d[1],
            (unsigned long long) tt[i].d[2], (unsigned long long) tt[i].d[3], (unsigned long long) tt[i].size, (long long) (tt[i].data - m));
        return 0; }
    if (!strcmp(how, "cuts")) { size_t taken = 0;
        for (size_t k = 0; k <= n; k++) { uint8_t *s = malloc(k ? k : 1); memcpy(s, m, k); if (try(s, k)) { taken++; if (k < n) printf("taken with %zu of %zu bytes\n", k, n); } free(s); }
        printf("%zu cuts, %zu taken\n", n + 1, taken); return 0; }
    if (!strcmp(how, "fields")) { size_t head = strtoul(v[3], 0, 10), taken = 0, all = 0;
        const uint64_t w[] = { 0, 1, 2, 5, 8, 9, 13, 79, 80, 1024, 1025, n - 1, n, n + 1, 1ull << 31, 0xffffffff, 1ull << 32, 1ull << 61, 1ull << 62, 1ull << 63, -8ull, -1ull };
        for (size_t at = 0; at < head; at++) for (int wide = 4; wide <= 8; wide += 4) for (size_t k = 0; k < sizeof w / sizeof *w; k++) {
            uint8_t old[8]; if (at + wide > n) continue;
            memcpy(old, m + at, wide); memcpy(m + at, &w[k], wide); all++; taken += try(m, n); memcpy(m + at, old, wide); }
        printf("%zu changes, %zu taken\n", all, taken); return 0; }
    return 2; }
