# The row job of a product and its kernels.  AArch64; follows src/qdot.s: the variables of a
# product, mv_rows, the float kernels, the routines that quantize an activation, the kernel
# for Q8_0 rows as the file has them and those for the rows that model_localize (model.s)
# writes: GT_Q8R, and GT_N6, GT_N5, GT_N4.  The kernels for K blocks are in qdotf.s, those
# of the private types GT_Q4KP, GT_Q5KP, GT_Q6KP too (that file says why they are the same).
#
# The integer kernels form their sums of products with sdot (the dot product of the
# Armv8.2 extension), four bytes of weights and activation to a 32-bit sum.  Those are the
# sums vpmaddubsw and vpmaddwd leave in the four places of a vector in src/, and the float
# operations on them are the ones of src/ in its order, so a product has the bits it has
# there.  One exception: where act_q8 writes -128 (the same bytes in both builds: for a
# NaN, for an infinity, and for every value of a block whose largest magnitude is below
# 127 / FLT_MAX, about 3.7e-37, so that 127 / max overflows), kern_q8 of src/ forms
# |w| * -128 for a negative weight, a product of the wrong sign, and sdot forms w * -128.
.include "defs.inc"

.equ SLOT_Q, 8192                   // bytes of int8 per slot
.equ SLOT_D, 1024                   // bytes of scales per slot
.equ SLOT_BS, 1024                  // bytes of sums per slot
.equ Q8M_G, 4                       // activations a Q8R row is multiplied with while it is read
.equ PF_D, 1536                     // prefetch distance in the Q8_0 kernels, bytes

.bss
.balign 64
.globl mv_post, mv_segs, mv_nseg, mv_pairs, mv_npair, mv_total, mv_rb, mv_nin, mv_kern, mv_kern_m, mv_type
.lcomm mv_segs, MAX_SEG*32
.lcomm mv_pairs, MAX_PAIR*32
.lcomm mv_nseg, 8
.lcomm mv_npair, 8
.lcomm mv_total, 16                 // rows of node 0, of node 1, over all segments
.lcomm mv_rb, 8                     // bytes per row
.lcomm mv_nin, 8                    // elements per row
.lcomm mv_kern, 8                   // kernel: rbp = view, r12 = first row, r13 = end row
.lcomm mv_kern_m, 8                 // 0, or the kernel for all activations of a segment at once
.lcomm mv_post, 8                   // 0, or a routine run on every finished part of a result
.lcomm mv_type, 8                   // ggml type of the rows (float kernel)
.balign 64
.globl act_q, act_d, act_bs
.lcomm act_q, N_SLOT*SLOT_Q
.lcomm act_d, N_SLOT*SLOT_D
.lcomm act_bs, N_SLOT*SLOT_BS

.text
.globl mv_rows, kern_float, kern_float_m, act_q8, act_q8k, act_q8kp, k_perm, kern_q8
.globl kern_q8r, kern_q8r_w, kern_n6, kern_n5, kern_n4, rms_q8_4

# \a = \a > \b ? \a : \b in every place, as vmaxps does (the second where one is a NaN).
# Clobbers v20.
.macro VMAX a, b
    fcmgt v20.4s, \a\().4s, \b\().4s
    bif \a\().16b, \b\().16b, v20.16b
.endm

# The largest of the eight magnitudes in v4 (places 0 .. 3) and v5 (4 .. 7), in the order
# of src/, to s4; then d = that / 127 to [rdx] and v6 = 127 / that in every place, or 0
# where it is 0 or a NaN.  Clobbers v5, v7, v20.
.macro ACT_SCALE
    VMAX v4, v5
    ext v5.16b, v4.16b, v4.16b, #8
    VMAX v4, v5
    mov s5, v4.s[1]
    fcmp s4, s5
    fcsel s4, s4, s5, gt
    mov t0w, #0x42fe0000            // 127.0
    fmov s7, t0w
    fdiv s5, s4, s7
    str s5, [rdx]
    fdiv s6, s7, s4
    movi d7, #0
    fcmp s4, #0.0
    fcsel s6, s7, s6, eq
    fcsel s6, s7, s6, vs
    dup v6.4s, v6.s[0]
.endm

# Four floats in \r times the scale in v6, rounded to the nearest integer, as vcvtps2dq
# leaves them: 0x80000000 for a NaN and for what does not fit.  v21 = 2^31, v22 =
# 0x80000000 in every place.  Clobbers v20.
.macro ACT_CVT r
    fmul \r\().4s, \r\().4s, v6.4s
    facgt v20.4s, v21.4s, \r\().4s
    fcvtns \r\().4s, \r\().4s
    bif \r\().16b, v22.16b, v20.16b
.endm

# Sixteen floats in v0 .. v3 to sixteen int8 in v0 (vpackssdw, vpacksswb: saturating).
.macro ACT_PACK
    ACT_CVT v0
    ACT_CVT v1
    ACT_CVT v2
    ACT_CVT v3
    sqxtn v0.4h, v0.4s
    sqxtn2 v0.8h, v1.4s
    sqxtn v2.4h, v2.4s
    sqxtn2 v2.8h, v3.4s
    sqxtn v0.8b, v0.8h
    sqxtn2 v0.16b, v2.8h
.endm

# Quantize a vector to int8 with one scale per block of 32 (the Q8_0 scheme):
# d = max|x| / 127, q = round(x / d), and the sum of q per block.  rsi = x, rcx = n
# (multiple of 32), rdi = int8 destination, rdx = scale destination, r8 = sum destination
# (int16 per block).  Clobbers rax, rcx, rdx, rsi, rdi, r8, t0, v0-v7, v16-v22.
act_q8:
    lsr rcx, rcx, #5
    movi v21.4s, #0x4f, lsl #24
    movi v22.4s, #0x80, lsl #24
1:  ldp q0, q1, [rsi]
    ldp q2, q3, [rsi, #32]
    ldp q16, q17, [rsi, #64]
    ldp q18, q19, [rsi, #96]
    fabs v4.4s, v0.4s
    fabs v5.4s, v1.4s
    fabs v7.4s, v2.4s
    VMAX v4, v7
    fabs v7.4s, v3.4s
    VMAX v5, v7
    fabs v7.4s, v16.4s
    VMAX v4, v7
    fabs v7.4s, v17.4s
    VMAX v5, v7
    fabs v7.4s, v18.4s
    VMAX v4, v7
    fabs v7.4s, v19.4s
    VMAX v5, v7
    ACT_SCALE
    ACT_PACK
    str q0, [rdi]
    saddlv h4, v0.16b
    mov v0.16b, v16.16b
    mov v1.16b, v17.16b
    mov v2.16b, v18.16b
    mov v3.16b, v19.16b
    ACT_PACK
    str q0, [rdi, #16]
    saddlv h5, v0.16b
    add v4.4h, v4.4h, v5.4h
    str h4, [r8], #2
    add rsi, rsi, #128
    add rdi, rdi, #32
    add rdx, rdx, #4
    subs rcx, rcx, #1
    b.ne 1b
    ret

# Quantize a vector to int8 with one scale per block of 256: d = max|x| / 127,
# q = round(x / d), and the sum of q over every 16 elements.  rsi = x, rcx = n (multiple
# of 256), rdi = int8 destination, rdx = scale destination, r8 = sum destination.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, t0, v0-v7, v20-v22.
# act_q8kp: the same for the private K blocks, which hold their weights in the same order.
act_q8kp:
act_q8k:
    lsr rcx, rcx, #8
    movi v21.4s, #0x4f, lsl #24
    movi v22.4s, #0x80, lsl #24
1:  movi v4.4s, #0
    movi v5.4s, #0
    mov rax, #0
2:  add t0, rsi, rax
    ldp q0, q1, [t0]
    fabs v0.4s, v0.4s
    fabs v1.4s, v1.4s
    VMAX v4, v0
    VMAX v5, v1
    add rax, rax, #32
    cmp rax, #1024
    b.lo 2b
    ACT_SCALE
    mov rax, #16
4:  ldp q0, q1, [rsi]
    ldp q2, q3, [rsi, #32]
    ACT_PACK
    str q0, [rdi], #16
    saddlv h4, v0.16b
    str h4, [r8], #2
    add rsi, rsi, #64
    subs rax, rax, #1
    b.ne 4b
    add rdx, rdx, #4
    subs rcx, rcx, #1
    b.ne 1b
    ret

# Row job of every product: runs the kernel on the part of each segment that falls into
# rows first .. end of a node, once per activation of the segment.  Node 0 owns the first
# part of the rows of every segment (mv_split), node 1 the rest.
# rdi = node, rsi = first row, rdx = end row.
# The frame: 0 first, 8 end, 16 rows of this node before the current segment, 24 segments
# left, 32 node, 40 rows of this node in the segment, 48 first row for the kernel, 56 r13
# while the post-op runs, 64 pairs left, 72 the pair, 80 .. 127 the view, 128 the segment,
# 136 the pairs of one call of a kernel for several activations.
mv_rows:
    sub sp, sp, #224
    stp x30, rbx, [sp, #160]
    stp rbp, r12, [sp, #176]
    stp r13, r14, [sp, #192]
    str r15, [sp, #208]
    str rsi, [sp]
    str rdx, [sp, #8]
    str xzr, [sp, #16]
    LA t0, mv_nseg
    ldr rax, [t0]
    str rax, [sp, #24]
    str rdi, [sp, #32]
    LA rax, mv_segs
    str rax, [sp, #128]
1:  ldr rax, [sp, #128]
    ldr rcx, [rax, #8]
    LA rdx, mv_segs
    sub r9, rax, rdx
    lsr r9, r9, #2
    LA rdx, mv_split
    ldr rdx, [rdx, r9]              // rows of node 0 in the segment
    mov r8, #0                      // first row of this node in the segment
    mov r9, rdx                     // rows of this node in the segment
    ldr t0, [sp, #32]
    cbz t0, 2f
    mov r8, rdx
    sub r9, rcx, rdx
2:  str r9, [sp, #40]
    ldr rdx, [sp, #16]
    ldr r12, [sp]
    cmp r12, rdx
    csel r12, rdx, r12, lo
    sub r12, r12, rdx
    add r9, r9, rdx
    ldr r13, [sp, #8]
    cmp r13, r9
    csel r13, r9, r13, hi
    sub r13, r13, rdx
    cmp r12, r13
    b.ge 4f
    add r12, r12, r8
    add r13, r13, r8
    str r12, [sp, #48]
    ldr rcx, [rax]
    str rcx, [sp, #80]              // view: first row of the tensor part
    ldr rcx, [rax, #16]
    str rcx, [sp, #64]              // pairs left
    ldr rcx, [rax, #24]
    str rcx, [sp, #72]              // current pair
    LA t0, mv_kern_m                // several activations and a kernel that takes them
    ldr rax, [t0]                   // together: one call, then the post-op per activation
    cbz rax, 3f
63: ldr r11, [sp, #64]
    cmp r11, #2
    b.lo 3f
    LA t0, mv_type                  // Q8R rows: that many activations have room in the
    ldr t0, [t0]                    // registers; the others hold KM_PAIRS accumulators in
    cmp t0, #GT_Q8R                 // their frame.  More go in groups
    mov t0, #KM_PAIRS
    mov t1, #Q8M_G
    csel t0, t1, t0, eq
    cmp r11, t0
    csel r11, t0, r11, hi
    str r11, [sp, #136]
    add rbp, sp, #80
    ldr r12, [sp, #48]
    ldr r10, [sp, #72]
    blr rax
    LA t0, mv_post
    ldr t0, [t0]
    cbnz t0, 6f
    ldr rax, [sp, #136]
    ldr t0, [sp, #64]
    sub t0, t0, rax
    str t0, [sp, #64]
    ldr t0, [sp, #72]
    add t0, t0, rax, lsl #5
    str t0, [sp, #72]
    b 62f
6:  ldr rcx, [sp, #72]
    ldp t0, t1, [rcx]
    stp t0, t1, [sp, #96]
    ldp t0, t1, [rcx, #16]
    stp t0, t1, [sp, #112]
    add rbp, sp, #80
    ldr rsi, [sp, #48]
    mov rdx, r13
    str r13, [sp, #56]
    LA t0, mv_post
    ldr t0, [t0]
    blr t0                          // (rcx = the pair, for the LoRA post-op)
    ldr r13, [sp, #56]
    ldr t0, [sp, #72]
    add t0, t0, #32
    str t0, [sp, #72]
    ldr t0, [sp, #64]
    sub t0, t0, #1
    str t0, [sp, #64]
    ldr t0, [sp, #136]
    subs t0, t0, #1
    str t0, [sp, #136]
    b.ne 6b
62: ldr t0, [sp, #64]
    cbz t0, 4f
    LA t0, mv_kern_m
    ldr rax, [t0]
    b 63b
3:  ldr rcx, [sp, #72]
    ldp t0, t1, [rcx]
    stp t0, t1, [sp, #96]
    ldp t0, t1, [rcx, #16]
    stp t0, t1, [sp, #112]
    add rbp, sp, #80
    ldr r12, [sp, #48]
    LA t0, mv_kern
    ldr t0, [t0]
    blr t0
    LA t0, mv_post
    ldr rax, [t0]
    cbz rax, 5f
    add rbp, sp, #80
    ldr rsi, [sp, #48]
    mov rdx, r13
    str r13, [sp, #56]
    ldr rcx, [sp, #72]              // pair identity for the LoRA post-op
    blr rax
    ldr r13, [sp, #56]
5:  ldr t0, [sp, #72]
    add t0, t0, #32
    str t0, [sp, #72]
    ldr t0, [sp, #64]
    subs t0, t0, #1
    str t0, [sp, #64]
    b.ne 3b
4:  ldr rax, [sp, #40]
    ldr t0, [sp, #16]
    add t0, t0, rax
    str t0, [sp, #16]
    ldr t0, [sp, #128]
    add t0, t0, #32
    str t0, [sp, #128]
    ldr t0, [sp, #24]
    subs t0, t0, #1
    str t0, [sp, #24]
    b.ne 1b
    ldr r15, [sp, #208]
    ldp r13, r14, [sp, #192]
    ldp rbp, r12, [sp, #176]
    ldp x30, rbx, [sp, #160]
    add sp, sp, #224
    ret

# Kernels: rbp = view (SEG_* fields), r12 = first row, r13 = end row (r12 < r13).  They may clobber
# every register except rbp, r13 and sp.

# Any tensor type: dequantize the row on the stack, f32 dot product.
kern_float:
    sub sp, sp, #8, lsl #12         // 8192 floats
    str x30, [sp, #-16]!
    LA t0, mv_rb
    ldr r14, [t0]
    mul r14, r14, r12
    ldr t0, [rbp, #SEG_W]
    add r14, r14, t0
    ldr r15, [rbp, #SEG_Y]
1:  LA t0, mv_type
    ldr edi, [t0]
    mov rsi, r14
    add rdx, sp, #16
    LA t0, mv_nin
    ldr rcx, [t0]
    bl dequant
    add rsi, sp, #16
    ldr rdx, [rbp, #SEG_Q]
    LA t0, mv_nin
    ldr rcx, [t0]
    bl dot_f32
    str s0, [r15, r12, lsl #2]
    LA t0, mv_rb
    ldr t0, [t0]
    add r14, r14, t0
    add r12, r12, #1
    cmp r12, r13
    b.lo 1b
    ldr x30, [sp], #16
    add sp, sp, #8, lsl #12
    ret

# The float kernel for several activations: r10 = pairs (32 bytes each: y, x, -, -), r11 =
# their number.  Dequantizes as many rows as fit in 128 KiB once, then multiplies them with
# every activation: for each the dot_f32 of kern_float, so its bits.  (src/ takes two rows
# a step there, dot2_f32, with the operations of dot_f32 for each; this takes one.)
# The frame: 0 x30, 8 pairs, 16 their number, 24 rows a group, 32 rows of this group,
# 40 bytes a row; 64 .. the rows.
.equ KF_BYTES, 1 << 17
kern_float_m:
    sub sp, sp, #KF_BYTES >> 12, lsl #12
    sub sp, sp, #64
    stp x30, r10, [sp]
    str r11, [sp, #16]
    LA t0, mv_nin
    ldr rcx, [t0]
    lsl rcx, rcx, #2
    str rcx, [sp, #40]
    mov rax, #KF_BYTES
    udiv rax, rax, rcx
    str rax, [sp, #24]
    LA t0, mv_rb
    ldr r14, [t0]
    mul r14, r14, r12
    ldr t0, [rbp, #SEG_W]
    add r14, r14, t0
1:  sub rbx, r13, r12
    ldr t0, [sp, #24]
    cmp rbx, t0
    csel rbx, t0, rbx, hi
    str rbx, [sp, #32]
    mov r15, #0
2:  LA t0, mv_type
    ldr edi, [t0]
    mov rsi, r14
    ldr t0, [sp, #40]
    mul rdx, r15, t0
    add rdx, sp, rdx
    add rdx, rdx, #64
    LA t0, mv_nin
    ldr rcx, [t0]
    bl dequant
    LA t0, mv_rb
    ldr t0, [t0]
    add r14, r14, t0
    add r15, r15, #1
    cmp r15, rbx
    b.lo 2b
    ldr r15, [sp, #8]
    ldr rbx, [sp, #16]
3:  mov r8, #0                      // row of the group
    add r9, sp, #64
4:  mov rsi, r9
    ldr rdx, [r15, #8]
    LA t0, mv_nin
    ldr rcx, [t0]
    bl dot_f32                      // (leaves r8, r9)
    ldr rax, [r15]
    add rcx, r12, r8
    str s0, [rax, rcx, lsl #2]
    ldr t0, [sp, #40]
    add r9, r9, t0
    add r8, r8, #1
    ldr t0, [sp, #32]
    cmp r8, t0
    b.lo 4b
    add r15, r15, #32
    subs rbx, rbx, #1
    b.ne 3b
    ldr t0, [sp, #32]
    add r12, r12, t0
    cmp r12, r13
    b.lo 1b
    ldr x30, [sp]
    add sp, sp, #64
    add sp, sp, #KF_BYTES >> 12, lsl #12
    ret

# Q8_0 rows (34 bytes per 32: the f16 scale, 32 int8) against the activation of act_q8.
kern_q8:
    LA t0, mv_rb
    ldr r14, [t0]
    mul r14, r14, r12
    ldr t0, [rbp, #SEG_W]
    add r14, r14, t0
    ldr r15, [rbp, #SEG_Y]
    LA t0, mv_nin
    ldr rbx, [t0]
    lsr rbx, rbx, #5
1:  ldr r8, [rbp, #SEG_Q]
    ldr r9, [rbp, #SEG_D]
    mov rcx, rbx
    movi v0.4s, #0
2:  ldr h1, [r14]
    fcvt s1, h1
    ldr s2, [r9], #4
    fmul s1, s1, s2                 // weight scale * activation scale
    ldur q2, [r14, #2]
    ldur q3, [r14, #18]
    ldp q4, q5, [r8], #32
    movi v6.4s, #0
    sdot v6.4s, v2.16b, v4.16b
    sdot v6.4s, v3.16b, v5.16b
    scvtf v6.4s, v6.4s
    fmul v6.4s, v6.4s, v1.s[0]
    fadd v0.4s, v0.4s, v6.4s
    add r14, r14, #34
    subs rcx, rcx, #1
    b.ne 2b
    faddp v0.4s, v0.4s, v0.4s
    faddp s0, v0.2s
    str s0, [r15, r12, lsl #2]
    add r12, r12, #1
    cmp r12, r13
    b.lo 1b
    ret

# Rearranged Q8_0 rows (GT_Q8R): all f16 block scales of the row, then all int8 values,
# those of every four blocks interleaved: four values of each block in turn, which are what
# sdot adds to one place, so that a vector of sums holds one of each block.  The activation
# comes in the same order (act_q8r).  Eight blocks a step, whose sums are multiplied with
# the products of their scales and added to eight running sums, as in src/.
#
# The routines below go through the rows: n activations, whose values and scales are at
# the two registers named for each (their addresses are at r10 + 32 k + 8, the results
# at r10 + 32 k).  Activation k has its running sums in v(2k), v(2k+1) and the sums of a
# step in v(8+2k), v(9+2k).
.macro V_ZERO v
    movi v\v\().4s, #0
.endm
.macro Q8R_ADDR k, q, d
    ldp \q, \d, [r10, #32*\k+8]
.endm
.macro Q8R_DOT i, q                 // 32 weights in v16, v17 with an activation: to \i
    ldp q18, q19, [\q], #32
    sdot v\i\().4s, v16.16b, v18.16b
    sdot v\i\().4s, v17.16b, v19.16b
.endm
.macro Q8R_ADD i0, i1, f0, f1, d    // the float part of an activation
    ldp q18, q19, [\d], #32
    fmul v18.4s, v20.4s, v18.4s     // weight scale * activation scale
    fmul v19.4s, v21.4s, v19.4s
    scvtf v\i0\().4s, v\i0\().4s
    scvtf v\i1\().4s, v\i1\().4s
    fmul v\i0\().4s, v\i0\().4s, v18.4s
    fmul v\i1\().4s, v\i1\().4s, v19.4s
    fadd v\f0\().4s, v\f0\().4s, v\i0\().4s
    fadd v\f1\().4s, v\f1\().4s, v\i1\().4s
.endm
.macro Q8R_END k, f0, f1            // the sum of the row to its result
    fadd v\f0\().4s, v\f0\().4s, v\f1\().4s
    faddp v\f0\().4s, v\f0\().4s, v\f0\().4s
    faddp s\f0, v\f0\().2s
    ldr t0, [r10, #32*\k]
    str s\f0, [t0, r12, lsl #2]
.endm
.macro Q8R_ROWS n
1:  Q8R_ADDR 0, t0, t1
    .if \n > 1
    Q8R_ADDR 1, t2, t3
    .endif
    .if \n > 2
    Q8R_ADDR 2, t4, t5
    .endif
    .if \n > 3
    Q8R_ADDR 3, rsi, rdx
    .endif
    .irp v, 0, 1, 2, 3, 4, 5, 6, 7
    .if \v < 2*\n
    V_ZERO \v
    .endif
    .endr
    mov r8, r14                     // the scales of the row, its values
    add r9, r14, rbx, lsl #1
    lsr rcx, rbx, #3
2:  ldr q20, [r8], #16
    prfm pldl1keep, [r9, #PF_D]
    prfm pldl1keep, [r9, #PF_D+64]
    prfm pldl1keep, [r9, #PF_D+128]
    prfm pldl1keep, [r9, #PF_D+192]
    fcvtl2 v21.4s, v20.8h
    fcvtl v20.4s, v20.4h
    .irp v, 8, 9, 10, 11, 12, 13, 14, 15
    .if \v < 8+2*\n
    V_ZERO \v
    .endif
    .endr
    .rept 4                         // blocks 0 .. 3
    ldp q16, q17, [r9], #32
    Q8R_DOT 8, t0
    .if \n > 1
    Q8R_DOT 10, t2
    .endif
    .if \n > 2
    Q8R_DOT 12, t4
    .endif
    .if \n > 3
    Q8R_DOT 14, rsi
    .endif
    .endr
    .rept 4                         // 4 .. 7
    ldp q16, q17, [r9], #32
    Q8R_DOT 9, t0
    .if \n > 1
    Q8R_DOT 11, t2
    .endif
    .if \n > 2
    Q8R_DOT 13, t4
    .endif
    .if \n > 3
    Q8R_DOT 15, rsi
    .endif
    .endr
    Q8R_ADD 8, 9, 0, 1, t1
    .if \n > 1
    Q8R_ADD 10, 11, 2, 3, t3
    .endif
    .if \n > 2
    Q8R_ADD 12, 13, 4, 5, t5
    .endif
    .if \n > 3
    Q8R_ADD 14, 15, 6, 7, rdx
    .endif
    subs rcx, rcx, #1
    b.ne 2b
    Q8R_END 0, 0, 1
    .if \n > 1
    Q8R_END 1, 2, 3
    .endif
    .if \n > 2
    Q8R_END 2, 4, 5
    .endif
    .if \n > 3
    Q8R_END 3, 6, 7
    .endif
    add r14, r14, r15
    add r12, r12, #1
    cmp r12, r13
    b.lo 1b
    ret
.endm
# r14 = the first row, r15 = bytes a row, rbx = blocks a row.
.macro Q8R_ENTER
    LA t0, mv_rb
    ldr r15, [t0]
    mul r14, r15, r12
    ldr t0, [rbp, #SEG_W]
    add r14, r14, t0
    LA t0, mv_nin
    ldr rbx, [t0]
    lsr rbx, rbx, #5
.endm
kern_q8r:                           // one activation: the pair is the view from its result on
    add r10, rbp, #SEG_Y
    Q8R_ENTER
    Q8R_ROWS 1
kern_q8r_w:                         // r10 = pairs, r11 = their number, 2 .. Q8M_G
    Q8R_ENTER
    cmp r11, #3
    b.lo 22f
    b.eq 33f
    Q8R_ROWS 4
22: Q8R_ROWS 2
33: Q8R_ROWS 3

# Lossy rows (GT_N6, GT_N5, GT_N4): all f16 block scales of the row, then per block of 32
# values 16 bytes of low nibbles (value j and value j + 16), then the high bits: 8 bytes with
# two bits for values j, j + 8, j + 16, j + 24 in byte j (N6), or 4 bytes with one bit a
# value (N5).  Values are stored plus 32, 16 or 8; the kernel subtracts that many times the
# activation sum of the block.  \high: the high bits of the block to v2 (values 0 .. 15)
# and v3 (16 .. 31).
.macro N_HIGH6
    ldr d4, [r9], #8
    ushr v5.8b, v4.8b, #2
    mov v4.d[1], v5.d[0]
    shl v5.16b, v4.16b, #4
    and v5.16b, v5.16b, v28.16b
    and v4.16b, v4.16b, v28.16b
    orr v2.16b, v2.16b, v5.16b
    orr v3.16b, v3.16b, v4.16b
.endm
.macro N_HIGH5
    ldr s4, [r9], #4
    tbl v5.16b, {v4.16b}, v29.16b
    tbl v4.16b, {v4.16b}, v30.16b
    cmtst v5.16b, v5.16b, v31.16b
    cmtst v4.16b, v4.16b, v31.16b
    and v5.16b, v5.16b, v28.16b
    and v4.16b, v4.16b, v28.16b
    orr v2.16b, v2.16b, v5.16b
    orr v3.16b, v3.16b, v4.16b
.endm
.macro N_HIGH4
.endm
.macro N_BLOCK dst, high            // the sums of a block to v\dst
    ldr q1, [r9], #16
    and v2.16b, v1.16b, v27.16b
    ushr v3.16b, v1.16b, #4
    \high
    ldp q6, q7, [t1], #32
    movi v\dst\().4s, #0
    sdot v\dst\().4s, v2.16b, v6.16b
    sdot v\dst\().4s, v3.16b, v7.16b
.endm
.macro N_ROWS high, shift
    Q8R_ENTER
    ldr r11, [rbp, #SEG_Y]
    movi v27.16b, #15
1:  ldp t1, t2, [rbp, #SEG_Q]       // the values of the activation, its scales
    ldr t3, [rbp, #SEG_BS]
    mov r8, r14
    add r9, r14, rbx, lsl #1
    lsr rcx, rbx, #3
    movi v0.4s, #0
    movi v26.4s, #0
2:  ldr q20, [r8], #16
    ldp q22, q23, [t2], #32
    fcvtl2 v21.4s, v20.8h
    fcvtl v20.4s, v20.4h
    fmul v20.4s, v20.4s, v22.4s     // weight scale * activation scale
    fmul v21.4s, v21.4s, v23.4s
    .irp v, 16, 17, 18, 19
    N_BLOCK \v, \high
    .endr
    addp v16.4s, v16.4s, v17.4s
    addp v18.4s, v18.4s, v19.4s
    addp v24.4s, v16.4s, v18.4s
    .irp v, 16, 17, 18, 19
    N_BLOCK \v, \high
    .endr
    addp v16.4s, v16.4s, v17.4s
    addp v18.4s, v18.4s, v19.4s
    addp v25.4s, v16.4s, v18.4s
    ldr q22, [t3], #16              // the activation sums of the blocks
    sshll v23.4s, v22.4h, #\shift
    sshll2 v22.4s, v22.8h, #\shift
    sub v24.4s, v24.4s, v23.4s
    sub v25.4s, v25.4s, v22.4s
    scvtf v24.4s, v24.4s
    scvtf v25.4s, v25.4s
    fmul v24.4s, v24.4s, v20.4s
    fmul v25.4s, v25.4s, v21.4s
    fadd v0.4s, v0.4s, v24.4s
    fadd v26.4s, v26.4s, v25.4s
    subs rcx, rcx, #1
    b.ne 2b
    fadd v0.4s, v0.4s, v26.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp s0, v0.2s
    str s0, [r11, r12, lsl #2]
    add r14, r14, r15
    add r12, r12, #1
    cmp r12, r13
    b.lo 1b
    ret
.endm

.section .rodata
.balign 16
n5_lo:      .byte 0,0,0,0,0,0,0,0,1,1,1,1,1,1,1,1   // tbl: the byte that holds the bit of value j
n5_hi:      .byte 2,2,2,2,2,2,2,2,3,3,3,3,3,3,3,3
n5_bit:     .byte 1,2,4,8,16,32,64,128,1,2,4,8,16,32,64,128
.text
kern_n6:
    movi v28.16b, #0x30
    N_ROWS N_HIGH6, 5
kern_n5:
    LA t0, n5_lo
    ldp q29, q30, [t0]
    ldr q31, [t0, #32]
    movi v28.16b, #0x10
    N_ROWS N_HIGH5, 4
kern_n4:
    N_ROWS N_HIGH4, 3

# Blocks of a K tensor to their private form (model_localize), which here is the form of
# the file (qdotf.s): a copy.  rsi = source, rdi = destination, rcx = blocks (not 0), eax =
# GT_Q4KP, GT_Q5KP or GT_Q6KP.  Clobbers rcx, rsi, rdi, t0, t1, v0, v1.
k_perm:
    mov t0, #144
    mov t1, #176
    cmp eax, #GT_Q5KP
    csel t0, t1, t0, eq
    mov t1, #210
    csel t0, t1, t0, hi
    mul rcx, rcx, t0
1:  subs rcx, rcx, #32
    b.lo 2f
    ldp q0, q1, [rsi], #32
    stp q0, q1, [rdi], #32
    b 1b
2:  adds rcx, rcx, #32
    b.eq 4f
3:  ldrb t0w, [rsi], #1
    strb t0w, [rdi], #1
    subs rcx, rcx, #1
    b.ne 3b
4:  ret

# rms_norm4, and its result quantized as act_q8 does: rdi, rdx (out) as rms_norm4; rsi = x,
# rcx = n (multiple of 32), r8 = g, s0 = eps; r12 = int8 out, r13 = scales, r14 = block sums
# (four vectors one after the other).  In src/ one loop does both.
# Clobbers all caller-saved registers.
rms_q8_4:
    PUSH x30
    PUSH rcx
    PUSH rdx
    bl rms_norm4
    POP rsi
    POP rcx
    lsl rcx, rcx, #2
    mov rdi, r12
    mov rdx, r13
    mov r8, r14
    bl act_q8
    POP x30
    ret
