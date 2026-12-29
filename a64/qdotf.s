# Integer kernels for K-quant rows in the form they have in the model file (GT_Q4_K,
# GT_Q5_K, GT_Q6_K), with the activation of act_q8k (sums per 16, values in their order).
# AArch64; they do what the kernels of src/kfile.inc do, written anew: a block of 256 weights
# is unpacked once into sixteen registers, in the order of its elements, and then every
# activation of the segment is multiplied with it.  For each activation these are the
# integer sums of src/ (sdot gives the sum of four products that vpmaddubsw and vpmaddwd
# leave in a place there) and its float operations in its order, so a product has the
# bits of src/, and a batch gives every activation the bits a single product gives it:
# the kernel for one activation is the kernel for several, called with one (T-KFILE).
#
# The private form of the K blocks (GT_Q4KP, GT_Q5KP, GT_Q6KP: what model_localize writes
# when it copies the weights) is another matter in src/ than here.  There the weights of
# every two sub-blocks are interleaved, because vpmaddubsw adds two products, and one
# multiplication by the scales then serves both.  sdot adds four products, those of four
# weights that lie next to each other in the file: a multiplication by the scale per
# sub-block is all that is left, and interleaved weights would have to be parted
# again.  So a block is copied as it is (k_perm, qdot.s), its activation is that of act_q8k
# (act_q8kp), and the kernels for either type are the same: kern_q4k is kern_q4k_f.  The
# head's kernel of src/ (kern_head_quad) is kern_q6k_m for four activations at a time; here
# every activation has the block in registers.
#
# The speed, measured on a Neoverse-N1 (docs/arm64.md, "The kernels of the K rows").  Two
# things held an earlier form of this file back.
# - The activations of a batch lie apart, and a row reads a little of each in turn: more
#   than the first cache holds, and no order the prefetcher sees.  Now the blocks of a step
#   are copied to the frame once, side by side, and a group of rows is multiplied with them.
# - A multiplication of 32-bit lanes (mla) keeps one of the two vector units busy for two
#   cycles, one that widens 16 bits (smlal) for one.  So the sums of products are narrowed
#   before the scale: sdot leaves at most 8 * 15 * 128 (Q4_K), 8 * 31 * 128 (Q5_K) or
#   4 * 63 * 128 (Q6_K) = 32,256 in a lane, which 16 bits hold with the sign.
# Neither changes an integer sum or the order of the float operations.
#
# Conventions as in qdot.s: rbp = view, r12 = first row, r13 = end row; the kernels for
# several activations also take r10 = pairs (32 bytes each: y, q, d, bs) and r11 = their
# number (at most KM_PAIRS, 32).  The result of a row goes to y of every pair.  They may clobber
# every register except rbp, r13 and sp.
.include "defs.inc"

.equ PF_K, 768                      // prefetch distance, bytes

# The frame of a kernel: 0 the first row of the group (its blocks from the step on), 8 its
# number, 16 the rows of the group, KF_AT .. the running sums, 16 bytes per row and
# activation, then KF_ACT .. the activations of a step, KF_REC bytes per block and
# activation: 0 the sums (32 bytes, in the order \sums leaves), 32 the scale, 48 the 256
# values.  A step takes as many blocks as KF_HOLD records allow, a group as many rows as
# KF_SUMS sums allow; both are at least one for KM_PAIRS activations.
.equ KF_HOLD, 64                    // 19 KiB: they stay in the first cache
.equ KF_SUMS, 2048
.equ KF_REC, 304
.equ KF_AT, 32
.equ KF_ACT, KF_AT + KF_SUMS*16
.equ KF_FRAME, (KF_ACT + KF_HOLD*KF_REC + 4095) & ~4095

# What env_kf (zenv.s) says where the experts stay in the file: the words of the tables of
# src/kfile.inc.  0 and 8: Q8_0 rows as the file has them (none: those of qdot.s, on rows
# that model_localize wrote); then per type the kernel for one activation, and for several.
.section .rodata
.balign 8
.globl kf_tab_neon
kf_tab_neon:
    .quad 0, 0
    .quad kern_q4k_f, kern_q5k_f, kern_q6k_f
    .quad kern_q4k_fm, kern_q5k_fm, kern_q6k_fm

.text
.globl kern_q4k, kern_q5k, kern_q6k, kern_q4k_m, kern_q5k_m, kern_q6k_m, kern_head_quad
.globl kern_q4k_f, kern_q5k_f, kern_q6k_f, kern_q4k_fm, kern_q5k_fm, kern_q6k_fm

# The loops of a kernel.  \unpack: the block at r14 to v16 .. v31 and its scales to
# v8 .. v14 (it may use rax, rdx, rsi, rdi, t0, t1, v0 .. v7, v15).  \core: one activation
# against it: t2 = its record, v0 = its four running sums (it may use v1 .. v7, v15 and what
# \unpack leaves free).  \sums: the sums per 16 of a block, v0 and v1, to what \core reads
# there (it may use v2).  rbx = blocks of a row, x8 = blocks of a step, t7 = bytes of a row.
.macro KFM_BODY unpack, core, sums, bytes
    sub sp, sp, #KF_FRAME >> 12, lsl #12
    LA t0, mv_rb
    ldr t7, [t0]
    mul r14, t7, r12
    ldr t0, [rbp, #SEG_W]
    add r14, r14, t0
    LA t0, mv_nin
    ldr rbx, [t0]
    lsr rbx, rbx, #8
    mov t0, #KF_HOLD
    udiv x8, t0, r11
    cmp x8, rbx
    csel x8, rbx, x8, hi            // blocks a step
1:  sub t6, r13, r12                // a group of rows: t6 of them
    mov t0, #KF_SUMS
    udiv t0, t0, r11
    cmp t6, t0
    csel t6, t0, t6, hi
    stp r14, r12, [sp]
    str t6, [sp, #16]
    mul t1, t6, r11
    add t0, sp, #KF_AT
2:  stp xzr, xzr, [t0], #16
    subs t1, t1, #1
    b.ne 2b
    mov rcx, #0                     // the block behind the step
20: mov r12, rcx                    // a step: the blocks r12 .. rcx of every activation
    add rcx, rcx, x8                // to the frame, side by side
    cmp rcx, rbx
    csel rcx, rbx, rcx, hi
    mov t5, #KF_ACT
    add t5, sp, t5
    mov r15, r12
22: mov t0, r10
    mov t4, r11
23: ldp t1, t2, [t0, #8]
    ldr t3, [t0, #24]
    add t1, t1, r15, lsl #8
    add t3, t3, r15, lsl #5
    ldp q0, q1, [t3]
    \sums
    ldr s2, [t2, r15, lsl #2]
    stp q0, q1, [t5]
    str q2, [t5, #32]
    ldp q0, q1, [t1]
    ldp q2, q3, [t1, #32]
    stp q0, q1, [t5, #48]
    stp q2, q3, [t5, #80]
    ldp q0, q1, [t1, #64]
    ldp q2, q3, [t1, #96]
    stp q0, q1, [t5, #112]
    stp q2, q3, [t5, #144]
    ldp q0, q1, [t1, #128]
    ldp q2, q3, [t1, #160]
    stp q0, q1, [t5, #176]
    stp q2, q3, [t5, #208]
    ldp q0, q1, [t1, #192]
    ldp q2, q3, [t1, #224]
    stp q0, q1, [t5, #240]
    stp q2, q3, [t5, #272]
    add t5, t5, #KF_REC
    add t0, t0, #32
    subs t4, t4, #1
    b.ne 23b
    add r15, r15, #1
    cmp r15, rcx
    b.lo 22b
    ldr r8, [sp]                    // the row
    add r9, sp, #KF_AT              // the sums of the row
    ldr t6, [sp, #16]
    mov t0, #\bytes
    mul t0, t0, x8                  // prefetch: the blocks of this row in the next step, or,
    cmp x8, rbx                     // with whole rows, those a little further on
    mov t1, #PF_K
    csel t3, t1, t0, eq
21: mov r14, r8
    mov r15, r12
    mov t2, #KF_ACT
    add t2, sp, t2
3:  add t0, r14, t3
    prfm pldl1keep, [t0]
    prfm pldl1keep, [t0, #64]
    prfm pldl1keep, [t0, #128]
    .if \bytes > 192
    prfm pldl1keep, [t0, #192]
    .endif
    \unpack
    mov t4, r11
    mov t5, r9
4:  ldr q0, [t5]
    \core
    add t2, t2, #KF_REC
    str q0, [t5], #16
    subs t4, t4, #1
    b.ne 4b
    add r14, r14, #\bytes
    add r15, r15, #1
    cmp r15, rcx
    b.lo 3b
    add r8, r8, t7
    add r9, r9, r11, lsl #4
    subs t6, t6, #1
    b.ne 21b
    ldr r14, [sp]
    mov t0, #\bytes
    sub t1, rcx, r12
    madd r14, t1, t0, r14
    str r14, [sp]
    cmp rcx, rbx
    b.lo 20b
    ldr r12, [sp, #8]
    ldr t6, [sp, #16]
    sub t0, t6, #1
    madd r14, t0, t7, r14           // (r14 stands behind the first row)
    add t5, sp, #KF_AT
50: mov t0, r10
    mov t4, r11
5:  ldr q0, [t5], #16
    faddp v0.4s, v0.4s, v0.4s       // (s0 + s1) + (s2 + s3)
    faddp s0, v0.2s
    ldr t1, [t0], #32
    str s0, [t1, r12, lsl #2]
    subs t4, t4, #1
    b.ne 5b
    add r12, r12, #1
    subs t6, t6, #1
    b.ne 50b
    cmp r12, r13
    b.lo 1b
    add sp, sp, #KF_FRAME >> 12, lsl #12
    ret
.endm

# The sums as the cores take them.  src/ adds the products of neighbours (vpmaddwd), 0 with
# 1, 2 with 3 and so on; here those at even places are multiplied first and those at odd
# places added to them, so the sums, and the factors they meet, lie apart by place.
.macro SUMS_PAIRED                  // Q4_K, Q5_K: per 32, places 0 2 4 6 1 3 5 7
    addp v0.8h, v0.8h, v1.8h
    EVEN_ODD 0
.endm
.macro EVEN_ODD v                   // clobbers v1, v2
    uzp1 v1.8h, v\v\().8h, v\v\().8h
    uzp2 v2.8h, v\v\().8h, v\v\().8h
    mov v1.d[1], v2.d[0]
    mov v\v\().16b, v1.16b
.endm
.macro SUMS_SINGLE                  // Q6_K: v0 = the even places of 0 .. 15, v1 = the odd
    uzp1 v2.8h, v0.8h, v1.8h
    uzp2 v1.8h, v0.8h, v1.8h
    mov v0.16b, v2.16b
.endm

# Two sums of products, each in 32-bit lanes, times their scales: v5 += v\a * \sa + v\b * \sb.
.macro K_SCALE a, b, sreg, sa, sb
    uzp1 v\a\().8h, v\a\().8h, v\b\().8h
    smlal v5.4s, v\a\().4h, v\sreg\().h[\sa]
    smlal2 v5.4s, v\a\().8h, v\sreg\().h[\sb]
.endm

# Q4_K and Q5_K: the two f16 scales of the block at [r14] to v11 (d, dmin), the 12 packed
# bytes at [r14+4] to v8 = the 8 scales and v10 = the 8 mins (16 bits each; the mins in the
# order of SUMS_PAIRED).  Clobbers rax, rdx, rsi, rdi, t0, t1, v1, v2.
.macro K45_SCALES
    ldr s11, [r14]
    fcvtl v11.4s, v11.4h        // d, dmin
    ldr eax, [r14, #4]
    ldr edx, [r14, #8]
    ldr esi, [r14, #12]
    lsr edi, esi, #4
    and edi, edi, #0x0f0f0f0f
    lsr t0w, edx, #6
    and t0w, t0w, #0x03030303
    orr edi, edi, t0w, lsl #4       // mins 4..7
    and t1w, edx, #0x3f3f3f3f       // mins 0..3
    and esi, esi, #0x0f0f0f0f
    lsr t0w, eax, #6
    and t0w, t0w, #0x03030303
    orr esi, esi, t0w, lsl #4       // scales 4..7
    and eax, eax, #0x3f3f3f3f       // scales 0..3
    orr rax, rax, rsi, lsl #32
    orr t1, t1, rdi, lsl #32
    fmov d1, rax
    uxtl v8.8h, v1.8b
    fmov d10, t1
    uxtl v10.8h, v10.8b
    EVEN_ODD 10
.endm

# Q4_K weights (144 bytes per 256: d, dmin, 12 scale bytes, 128 nibble bytes): the low
# nibbles of 32 bytes are 32 elements, their high nibbles the next 32.
.macro Q4K_QUAD k, a, b, c, d
    ldp q1, q2, [r14, #16+32*\k]
    and v\a\().16b, v1.16b, v7.16b
    and v\b\().16b, v2.16b, v7.16b
    ushr v\c\().16b, v1.16b, #4
    ushr v\d\().16b, v2.16b, #4
.endm
.macro Q4K_UNPACK
    K45_SCALES
    movi v7.16b, #15
    Q4K_QUAD 0, 16, 17, 18, 19
    Q4K_QUAD 1, 20, 21, 22, 23
    Q4K_QUAD 2, 24, 25, 26, 27
    Q4K_QUAD 3, 28, 29, 30, 31
.endm

# Q5_K weights (176 bytes per 256: d, dmin, 12 scale bytes, 32 high-bit bytes, 128 nibble
# bytes): as Q4_K, and bit 2k of high-bit byte l is the fifth bit of element 64k + l, bit
# 2k + 1 that of element 64k + 32 + l.
.macro Q5K_HALF dst, bits, mask
    cmtst v15.16b, v\bits\().16b, v\mask\().16b
    and v15.16b, v15.16b, v4.16b
    orr v\dst\().16b, v\dst\().16b, v15.16b
.endm
.macro Q5K_QUAD k, a, b, c, d
    ldp q1, q2, [r14, #48+32*\k]
    movi v3.16b, #1 << (2*\k)
    movi v0.16b, #1 << (2*\k+1)
    and v\a\().16b, v1.16b, v7.16b
    and v\b\().16b, v2.16b, v7.16b
    ushr v\c\().16b, v1.16b, #4
    ushr v\d\().16b, v2.16b, #4
    Q5K_HALF \a, 5, 3
    Q5K_HALF \b, 6, 3
    Q5K_HALF \c, 5, 0
    Q5K_HALF \d, 6, 0
.endm
.macro Q5K_UNPACK
    K45_SCALES
    movi v7.16b, #15
    movi v4.16b, #16
    ldp q5, q6, [r14, #16]          // the high bits of elements 0..15 and 16..31 of every 32
    Q5K_QUAD 0, 16, 17, 18, 19
    Q5K_QUAD 1, 20, 21, 22, 23
    Q5K_QUAD 2, 24, 25, 26, 27
    Q5K_QUAD 3, 28, 29, 30, 31
.endm

# One activation against a Q4_K or Q5_K block: the min term, v0 -= dmin * dx *
# sum(min_j * bsum_j), then v0 += d * dx * sum(scale_j * sum(q * x)).
# K45_DOTS: sub-blocks 2\k and 2\k + 1, sum(q * x) of each to v\a and v\b.  The products
# of a pair are scaled when those of the next are on their way.
.macro K45_DOTS k, a, b, w0, w1, w2, w3
    ldp q1, q2, [t2, #48+64*\k]
    movi v\a\().4s, #0
    movi v\b\().4s, #0
    sdot v\a\().4s, v\w0\().16b, v1.16b
    sdot v\a\().4s, v\w1\().16b, v2.16b
    ldp q1, q2, [t2, #48+64*\k+32]
    sdot v\b\().4s, v\w2\().16b, v1.16b
    sdot v\b\().4s, v\w3\().16b, v2.16b
.endm
.macro K45_CORE
    ldr q1, [t2]
    ldr s6, [t2, #32]
    smull v2.4s, v1.4h, v10.4h
    smlal2 v2.4s, v1.8h, v10.8h
    fmul v6.2s, v11.2s, v6.s[0]     // d * dx, dmin * dx
    scvtf v2.4s, v2.4s
    fmul v2.4s, v2.4s, v6.s[1]
    fsub v0.4s, v0.4s, v2.4s
    movi v5.4s, #0
    K45_DOTS 0, 3, 7, 16, 17, 18, 19
    K45_DOTS 1, 9, 12, 20, 21, 22, 23
    K_SCALE 3, 7, 8, 0, 1
    K45_DOTS 2, 3, 7, 24, 25, 26, 27
    K_SCALE 9, 12, 8, 2, 3
    K45_DOTS 3, 9, 12, 28, 29, 30, 31
    K_SCALE 3, 7, 8, 4, 5
    K_SCALE 9, 12, 8, 6, 7
    scvtf v5.4s, v5.4s
    fmul v5.4s, v5.4s, v6.s[0]
    fadd v0.4s, v0.4s, v5.4s
.endm

# Q6_K weights (210 bytes per 256: 128 low-nibble bytes, 64 high-bit bytes, 16 int8
# scales, d).  Values are stored with an offset of 32.  Of every 128: the low nibbles of
# bytes 0..31 with bits 0-1 of the high-bit bytes are elements 0..31, the low nibbles of
# bytes 32..63 with bits 2-3 elements 32..63, the high nibbles of bytes 0..31 with bits
# 4-5 elements 64..95, the high nibbles of bytes 32..63 with bits 6-7 elements 96..127.
# v12, v13 = the 16 scales (16 bits each), v8, v9 = 32 times those at even and at odd
# places (SUMS_SINGLE), s14 = d.
.macro Q6K_PIECE dst, lsrc, lsh, hsrc, hsh
    .if \lsh == 0
    and v\dst\().16b, v\lsrc\().16b, v7.16b
    .else
    ushr v\dst\().16b, v\lsrc\().16b, #4
    .endif
    .if \hsh == 0
    and v15.16b, v\hsrc\().16b, v6.16b
    .else
    ushr v15.16b, v\hsrc\().16b, #\hsh
    and v15.16b, v15.16b, v6.16b
    .endif
    shl v15.16b, v15.16b, #4
    orr v\dst\().16b, v\dst\().16b, v15.16b
.endm
.macro Q6K_HALF h, p0, p1, p2, p3, p4, p5, p6, p7
    ldp q1, q2, [r14, #64*\h]
    ldp q3, q4, [r14, #64*\h+32]
    ldp q5, q0, [r14, #128+32*\h]
    Q6K_PIECE \p0, 1, 0, 5, 0
    Q6K_PIECE \p1, 2, 0, 0, 0
    Q6K_PIECE \p2, 3, 0, 5, 2
    Q6K_PIECE \p3, 4, 0, 0, 2
    Q6K_PIECE \p4, 1, 4, 5, 4
    Q6K_PIECE \p5, 2, 4, 0, 4
    Q6K_PIECE \p6, 3, 4, 5, 6
    Q6K_PIECE \p7, 4, 4, 0, 6
.endm
.macro Q6K_UNPACK
    ldr q1, [r14, #192]
    sxtl v12.8h, v1.8b
    sxtl2 v13.8h, v1.16b
    uzp1 v8.8h, v12.8h, v13.8h
    uzp2 v9.8h, v12.8h, v13.8h
    shl v8.8h, v8.8h, #5
    shl v9.8h, v9.8h, #5
    ldr h14, [r14, #208]
    fcvt s14, h14
    movi v7.16b, #15
    movi v6.16b, #3
    Q6K_HALF 0, 16, 17, 18, 19, 20, 21, 22, 23
    Q6K_HALF 1, 24, 25, 26, 27, 28, 29, 30, 31
.endm

# One activation against a Q6_K block: v0 += d * dx * (sum(scale_j * sum(q * x)) -
# 32 * sum(scale_j * bsum_j)).
# K6_DOTS: pieces 2\k and 2\k + 1 of 16, sum(q * x) of each to v\a and v\b.
.macro K6_DOTS k, a, b, w0, w1
    ldp q1, q2, [t2, #48+32*\k]
    movi v\a\().4s, #0
    movi v\b\().4s, #0
    sdot v\a\().4s, v\w0\().16b, v1.16b
    sdot v\b\().4s, v\w1\().16b, v2.16b
.endm
.macro K6_CORE
    ldp q1, q2, [t2]
    smull v5.4s, v1.4h, v8.4h
    smlal v5.4s, v2.4h, v9.4h
    smlal2 v5.4s, v1.8h, v8.8h
    smlal2 v5.4s, v2.8h, v9.8h
    neg v5.4s, v5.4s                // the offset term
    K6_DOTS 0, 3, 7, 16, 17
    K6_DOTS 1, 10, 11, 18, 19
    K_SCALE 3, 7, 12, 0, 1
    K6_DOTS 2, 3, 7, 20, 21
    K_SCALE 10, 11, 12, 2, 3
    K6_DOTS 3, 10, 11, 22, 23
    K_SCALE 3, 7, 12, 4, 5
    K6_DOTS 4, 3, 7, 24, 25
    K_SCALE 10, 11, 12, 6, 7
    K6_DOTS 5, 10, 11, 26, 27
    K_SCALE 3, 7, 13, 0, 1
    K6_DOTS 6, 3, 7, 28, 29
    K_SCALE 10, 11, 13, 2, 3
    K6_DOTS 7, 10, 11, 30, 31
    K_SCALE 3, 7, 13, 4, 5
    K_SCALE 10, 11, 13, 6, 7
    ldr s6, [t2, #32]
    fmul s4, s14, s6
    scvtf v5.4s, v5.4s
    fmul v5.4s, v5.4s, v4.s[0]
    fadd v0.4s, v0.4s, v5.4s
.endm

# One activation: the pair is the view from its result on.
kern_q4k:
kern_q4k_f:
    add r10, rbp, #SEG_Y
    mov r11, #1
kern_q4k_m:
kern_q4k_fm:
    KFM_BODY Q4K_UNPACK, K45_CORE, SUMS_PAIRED, 144

kern_q5k:
kern_q5k_f:
    add r10, rbp, #SEG_Y
    mov r11, #1
kern_q5k_m:
kern_q5k_fm:
    KFM_BODY Q5K_UNPACK, K45_CORE, SUMS_PAIRED, 176

kern_q6k:
kern_q6k_f:
    add r10, rbp, #SEG_Y
    mov r11, #1
kern_head_quad:
kern_q6k_m:
kern_q6k_fm:
    KFM_BODY Q6K_UNPACK, K6_CORE, SUMS_SINGLE, 210
