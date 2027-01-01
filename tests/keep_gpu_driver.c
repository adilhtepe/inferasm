// What tests/keep_check.py runs: gpu/keep.h without the rest of q4g.  <file> <state size, 0 for that of q4g> <id of the
// weights> <number for the state> <number for the caches> <ids...> writes one conversation as q4g -k does, with the
// stand-ins of tests/keep_driver.s for its state and caches: one number each.
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
static void die(const char *fmt, ...) { va_list ap; va_start(ap, fmt); vfprintf(stderr, fmt, ap); exit(1); }
#include "files.h"
#include "keep.h"

int main(int c, char **v) {
    if (c < 7) return 2;
    int n = c - 6; int32_t *ids = malloc(4 * n); for (int i = 0; i < n; i++) ids[i] = atoi(v[6 + i]);
    uint64_t size = strtoull(v[2], 0, 10), state = strtoull(v[4], 0, 10), caches = strtoull(v[5], 0, 10); if (!size) size = KEEP_STATE;
    FILE *f = keep_begin(v[1], ids, n, size, strtoull(v[3], 0, 10));
    uint64_t *s = malloc(size); for (uint64_t i = 0; i < size / 8; i++) s[i] = state;
    size_t m = keep_caches(n); uint8_t *p = calloc(1, m); memcpy(p, &caches, 8); memcpy(p + m - 8, &caches, 8);
    keep_end(f, v[1], s, size, p, n); return 0; }
