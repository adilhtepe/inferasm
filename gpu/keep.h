// The file of kept conversations that the engine reads with `serve -k` (keep_head and keep_seq in src/gen.s), with one
// conversation in it and no checkpoint of it.  In a file of its own so that tests/keep_check.py can compile it without
// OpenCL and have the engine read what it writes.  The includes and die are those of the file that includes this one.

enum { KEEP_CTX = 98304, KEEP_CK = 16,                  // two numbers that stay in the file whatever the limits of a build are; the checkpoints (N_CK)
       CW_SIZE = 3 * 8192 * 4, LSTATE = CW_SIZE + 32 * 128 * 128 * 4, O_RING = 30 * LSTATE, SET_SIZE = O_RING + 9 * 8192 * 4,
       KEEP_STATE = SET_SIZE + 11 * 32 * 128 * 4 + 8192 * 4 + 16 };
static size_t keep_caches(int n) { return (size_t) 11 * (((size_t) n << 11) + ((((size_t) n + 3) >> 2) << 9)); }

// A new file beside the old one, which takes its name at the end.  It holds a conversation, so nobody but its owner can
// read it, also who has the old one open; and the old one stays as it was when the writing fails.  Its name is its own
// (mkstemp makes it, with the mode 0600): the engine may be writing <file>.tmp just now.  What is no regular file
// (/dev/null) is written as it is.  keep_end has to follow keep_begin.
static char keep_tmp[4096];                             // the new file as long as it has not its name, or ""
static void keep_undo(void) { if (*keep_tmp) unlink(keep_tmp); *keep_tmp = 0; }
static FILE *keep_begin(const char *path, const int32_t *ids, int n, uint64_t state_size, uint64_t id) {
    static int once; if (!once++) atexit(keep_undo);    // (die ends the program with exit)
    struct stat st; int fd;
    if (!stat(path, &st) && !S_ISREG(st.st_mode)) fd = open(path, O_WRONLY);
    else if (snprintf(keep_tmp, sizeof keep_tmp, "%s.XXXXXX", path) >= (int) sizeof keep_tmp) { *keep_tmp = 0; die("the name %s is too long", path); }
    else if ((fd = mkstemp(keep_tmp)) < 0) *keep_tmp = 0;
    FILE *f = fd < 0 ? 0 : fdopen(fd, "wb"); if (!f) die("cannot write %s", path);
    uint64_t head[9] = { 0, 1, KEEP_CTX, KEEP_CK, state_size, 11ull * (2ull * KEEP_CTX * 1024 + KEEP_CTX / 4 * 512), id, 1, n }; memcpy(head, "q4kept01", 8);
    fwrite(head, 8, 9, f); fwrite(ids, 4, n, f); if (n & 1) fwrite("\0\0\0", 4, 1, f);
    int64_t ck[2 * KEEP_CK]; for (int i = 0; i < KEEP_CK; i++) { ck[i] = -1; ck[KEEP_CK + i] = 0; } fwrite(ck, 8, 2 * KEEP_CK, f);
    return f;
}
// The state and the caches, packed as ctx_save does.  The n-gram tokens, with which the engine ends its files, are left
// out: it takes a file without them.
static void keep_end(FILE *f, const char *path, const void *state, uint64_t state_size, const void *caches, int n) {
    fwrite(state, 1, state_size, f); fwrite(caches, 1, keep_caches(n), f);
    shut(f, path);
    if (*keep_tmp && rename(keep_tmp, path)) die("cannot give the new file the name %s", path);
    *keep_tmp = 0;
}
