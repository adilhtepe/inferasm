// The files q4g reads and writes: the tensor table of a GGUF file, and what has to be asked
// before a written file counts.  A part of gpu/q4g.c with a file of its own, so that
// tests/gpufile_check.py can try it without a GPU and without OpenCL.  Who includes it has
// die(), which does not come back.
//
// Nothing a file says is believed: every length is held against the bytes that are left
// before it is used, and a tensor has to lie in the file.
typedef struct { char name[80]; uint32_t type, nd; uint64_t d[4], size; const uint8_t *data; } tens;
static tens tt[1024]; static int ntt;
enum { F32 = 0, F16 = 1, Q8_0 = 8, Q4_K = 12, Q5_K = 13, Q6_K = 14, IQ4_NL = 20, BF16 = 30 };

typedef struct { const uint8_t *p, *e; const char *path; } left;         // what is left of the file is [p, e)
static const uint8_t *take(left *c, uint64_t n) {
    if (n > (uint64_t) (c->e - c->p)) die("%s ends inside its header", c->path);
    const uint8_t *p = c->p; c->p += n; return p; }
static uint64_t r64(left *c) { uint64_t v; memcpy(&v, take(c, 8), 8); return v; }
static uint32_t r32(left *c) { uint32_t v; memcpy(&v, take(c, 4), 4); return v; }
static void skip(left *c, uint32_t t, int depth) {
    static const int sz[13] = { 1, 1, 2, 2, 4, 4, 4, 1, 0, 0, 8, 8, 8 };
    if (t == 8) take(c, r64(c));
    else if (t == 9) {
        uint32_t et = r32(c); uint64_t n = r64(c);
        if (depth == 4) die("%s: arrays in arrays in arrays", c->path);
        if (et == 8 || et == 9) for (uint64_t i = 0; i < n; i++) skip(c, et, depth + 1);      // (each takes 8 bytes or more: the file ends first)
        else if (et > 12) die("%s: unknown metadata type %u", c->path, et);
        else if (n > (uint64_t) (c->e - c->p) / sz[et]) die("%s ends inside its header", c->path);
        else take(c, n * sz[et]);
    } else if (t < 13) take(c, sz[t]);
    else die("%s: unknown metadata type %u", c->path, t);
}
// The tensors of the file that stands at m, size bytes, are added to tt.
static void gguf_read(const uint8_t *m, uint64_t size, const char *path) {
    left c = { m, m + size, path };
    if (size < 4 || r32(&c) != 0x46554747) die("%s is not a GGUF file", path);
    r32(&c); uint64_t nt = r64(&c), nkv = r64(&c), align = 32; int first = ntt;
    for (uint64_t i = 0; i < nkv; i++) {
        uint64_t kl = r64(&c); const uint8_t *k = take(&c, kl); uint32_t t = r32(&c);
        if (kl == 17 && !memcmp(k, "general.alignment", 17) && t == 4) { left z = c; align = r32(&z); }
        skip(&c, t, 0);
    }
    if (!align || align & (align - 1)) die("%s: an alignment of %llu", path, (unsigned long long) align);
    for (uint64_t i = 0; i < nt; i++) {
        if (ntt == 1024) die("%s: more than 1024 tensors", path);
        tens *x = &tt[ntt]; uint64_t nl = r64(&c);
        if (nl >= sizeof x->name) die("%s: the name of a tensor has %llu bytes", path, (unsigned long long) nl);
        memcpy(x->name, take(&c, nl), nl); x->name[nl] = 0; x->nd = r32(&c);
        if (x->nd < 1 || x->nd > 4) die("%s: %s has %u dimensions", path, x->name, x->nd);
        uint64_t n = 1; x->d[0] = x->d[1] = x->d[2] = x->d[3] = 1;
        for (uint32_t j = 0; j < x->nd; j++) { x->d[j] = r64(&c); if (__builtin_mul_overflow(n, x->d[j], &n)) die("%s: the size of %s", path, x->name); }
        x->type = r32(&c); x->data = (const uint8_t *) (uintptr_t) r64(&c);                    // (the offset, until the base is known)
        uint64_t bb = x->type == F32 ? 4 : x->type == F16 || x->type == BF16 ? 2 : x->type == Q8_0 ? 34 : x->type == Q4_K ? 144 : x->type == Q5_K ? 176
                    : x->type == Q6_K ? 210 : x->type == IQ4_NL ? 18 : 0, vb = x->type == F32 || x->type == F16 || x->type == BF16 ? 1 : x->type == Q8_0 || x->type == IQ4_NL ? 32 : 256;
        x->size = 0;                                                     // of a format this program does not know: find() refuses it
        if (bb && (x->d[0] % vb || __builtin_mul_overflow(n / vb, bb, &x->size))) die("%s: the size of %s", path, x->name);
        ntt++;
    }
    uint64_t base = ((uint64_t) (c.p - m) + align - 1) / align * align;
    for (int i = first; i < ntt; i++) {
        uint64_t off = (uintptr_t) tt[i].data;
        if (base > size || off > size - base || tt[i].size > size - base - off) die("%s ends before the end of %s: is it complete?", path, tt[i].name);
        tt[i].data = m + base + off;
    }
}
static void gguf(const char *path) {
    int fd = open(path, O_RDONLY); struct stat st;
    if (fd < 0 || fstat(fd, &st)) die("cannot open %s", path);
    if (!S_ISREG(st.st_mode) || st.st_size < 4) die("%s is not a GGUF file", path);
    // Q4G_FMAP (development): mapped private and writable, the form the driver may take as a buffer without a copy
    const uint8_t *m = getenv("Q4G_FMAP") ? mmap(0, st.st_size, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0) : mmap(0, st.st_size, PROT_READ, MAP_SHARED, fd, 0);
    if (m == MAP_FAILED) die("cannot map %s", path);
    close(fd); gguf_read(m, st.st_size, path);
}

// What the tensors of this model measure (from the file the program was written for).  The
// copies, the kernels and the rows of the embedding tables count on it.
static const struct { const char *name; uint64_t d[3]; } shape[] = {
    { "token_embd.weight", { 2048, 248320, 1 } }, { "per_layer_token_embd.weight", { 128, 160003584, 1 } }, { "output.weight", { 2048, 248320, 1 } },
    { "output_hc_norm.weight", { 8192, 1, 1 } }, { "output_hc_down.weight", { 8192, 256, 1 } }, { "output_hc_up.weight", { 256, 8192, 1 } },
    { "blk.hc_attn_norm.weight", { 8192, 1, 1 } }, { "blk.hc_attn_down_inject.weight", { 8192, 260, 1 } }, { "blk.hc_attn_up.weight", { 256, 8192, 1 } },
    { "blk.hc_ffn_norm.weight", { 8192, 1, 1 } }, { "blk.hc_ffn_down_inject.weight", { 8192, 260, 1 } }, { "blk.hc_ffn_up.weight", { 256, 8192, 1 } },
    { "blk.ffn_gate_inp.weight", { 2048, 256, 1 } }, { "blk.ffn_gate_inp_shexp.weight", { 2048, 1, 1 } },
    { "blk.ffn_gate_exps.weight", { 2048, 512, 256 } }, { "blk.ffn_up_exps.weight", { 2048, 512, 256 } }, { "blk.ffn_down_exps.weight", { 512, 2048, 256 } },
    { "blk.ffn_gate_shexp.weight", { 2048, 512, 1 } }, { "blk.ffn_up_shexp.weight", { 2048, 512, 1 } }, { "blk.ffn_down_shexp.weight", { 512, 2048, 1 } },
    { "blk.attn_qkv_gate.weight", { 2048, 12288, 1 } }, { "blk.ssm_beta_alpha.weight", { 2048, 64, 1 } }, { "blk.ssm_conv1d.weight", { 4, 8192, 1 } },
    { "blk.ssm_dt.bias", { 32, 1, 1 } }, { "blk.ssm_a", { 32, 1, 1 } }, { "blk.ssm_norm.weight", { 128, 1, 1 } }, { "blk.ssm_out.weight", { 4096, 2048, 1 } },
    { "blk.attn_q.weight", { 2048, 8192, 1 } }, { "blk.attn_k.weight", { 2048, 512, 1 } }, { "blk.attn_v.weight", { 2048, 512, 1 } },
    { "blk.attn_output.weight", { 4096, 2048, 1 } }, { "blk.attn_q_norm.weight", { 256, 1, 1 } }, { "blk.attn_k_norm.weight", { 256, 1, 1 } },
    { "blk.indexer.k_proj.weight", { 2048, 128, 1 } }, { "blk.indexer.q_proj.weight", { 2048, 512, 1 } },
    { "blk.indexer.k_norm.weight", { 128, 1, 1 } }, { "blk.indexer.q_norm.weight", { 128, 1, 1 } },
    { "blk.ple_key.weight", { 2048, 8192, 1 } }, { "blk.ple_value.weight", { 2048, 2048, 1 } }, { "blk.ple_norm_key.weight", { 8192, 1, 1 } },
    { "blk.ple_norm_query.weight", { 8192, 1, 1 } }, { "blk.ple_norm_conv.weight", { 8192, 1, 1 } }, { "blk.ple_conv1d.weight", { 4, 8192, 1 } },
};
static tens *find(const char *fmt, ...) {
    char name[96], kind[96]; va_list ap; va_start(ap, fmt); vsnprintf(name, sizeof name, fmt, ap); va_end(ap);
    tens *x = 0; for (int i = 0; i < ntt && !x; i++) if (!strcmp(tt[i].name, name)) x = &tt[i];
    if (!x) die("the model has no tensor %s", name);
    const char *rest = name; if (!strncmp(name, "blk.", 4)) rest = name + 4 + strspn(name + 4, "0123456789") + 1;
    snprintf(kind, sizeof kind, "%s%s", rest == name ? "" : "blk.", rest);
    for (size_t i = 0; i < sizeof shape / sizeof *shape; i++) if (!strcmp(shape[i].name, kind)) {
        const uint64_t *d = shape[i].d;
        if (x->d[0] != d[0] || x->d[1] != d[1] || x->d[2] != d[2] || x->d[3] != 1)
            die("%s is %llu x %llu x %llu x %llu, not %llu x %llu x %llu: another model?", name, (unsigned long long) x->d[0], (unsigned long long) x->d[1],
                (unsigned long long) x->d[2], (unsigned long long) x->d[3], (unsigned long long) d[0], (unsigned long long) d[1], (unsigned long long) d[2]);
        if (!x->size) die("%s: a format this program does not know (%u)", name, x->type);
        return x; }
    die("%s has no entry in the table of shapes (gpu/files.h)", name); return 0;
}

// The end of a file that was written: a write that failed before is not always said by fclose.
static void shut(FILE *f, const char *path) { int bad = ferror(f); if (fclose(f) || bad) die("writing %s failed: the file is not complete", path); }
