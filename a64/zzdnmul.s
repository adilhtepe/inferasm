# AArch64.  Written by tools/a64/port.py from src/zzdnmul.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# What makes the pass of zzdense.s fast on the machine it runs on: where its weights lie and
# in which form, its products, and the work of the single tokens on all threads.
#
# Weights.  dnl_weights gives them to model_localize (model.s), which copies every matrix
# into private memory, each half of the rows on the node that multiplies with it, in the
# private forms the kernels of qdot.s read.  Three things come before that:
# - A lookup table that is the output matrix too gets a second entry: the lookup needs the
# rows as the file has them.
# - Q5_0 and Q5_1 rows become Q8_0 rows, without loss: q - 16 is a signed byte and the
# scale stays.  Of Q5_1, x = d q + m, there remains m + 16 d for every block; the sum
# of the activation over the block times that is added behind the product (dn_offs).
# - A stack of matrices, one for each expert, stays in the file where model.s would leave
# its own there.
# - Rows of these and of Q8_0 that are no multiple of 256 get blocks of 0 behind them, for
# the kernels take eight blocks at a time.  The vectors of the pass have 0 there.
# When memory is short, or with INFERASM_MEM=file, the matrices stay in the file, and
# dn_kq8 multiplies with Q8_0 rows as they are there, in the order of kern_q8r, and opens a
# Q5 row just before its product: a result has the same bits wherever the weights lie.  Of
# Q5_1 the m + 16 d are in memory even then, a sixth of the bytes in the file.
#
# Linked behind the kernels, in zcode, so that nothing measured moves.
.include "defs.inc"
.set DN_NUMBERS, 1                  // of dense.inc the numbers alone
.include "dense.inc"

.equ DN_FEW, 8                      // tokens: fewer are done by the main thread alone
.equ FJ_W, 8192                     // bytes of a row that are opened at a time,
.equ FJ_ROWS, 15*FJ_W               // room for them, half of the second-level cache
.equ FJ_COL, 2048                   // bytes of an activation that stay in the first-level cache
.equ FJ_MAX, 48                     // the most rows of a group, a multiple of three

.section zvars,"aw",@nobits
.balign 16
dnl_off:
    .skip MAX_TENSORS*8             // per tensor of the type Q5_1: m + 16 d of every block, f32
dnl_area:
    .skip MAX_TENSORS*8             // per tensor: its rows as this file wrote them
dnl_fb:
    .skip MAX_TENSORS*8             // per tensor whose Q5 rows stay in the file: the bytes of one
dn_ds:
    .skip TMAX*8 << 10              // per slot of an activation and block: scale times sum
dnl_any:
    .skip 8                         // 1: there are such tensors
dnl_t:
    .skip 8                         // dnl_job, dn_fjob: the tensor,
dnl_dst:
    .skip 8                         // its new rows,
dnl_ob:
    .skip 8                         // and their m + 16 d
dn_ob:
    .skip 8                         // those of the product
dn_data:
    .skip 8                         // the rows of the product,
dn_fb:
    .skip 8                         // dnl_fb of the product,
dn_ft:
    .skip 8                         // and the type of those rows
dn_akey:
    .skip 8                         // the activations that are quantized: form + 8 * length, -1 = none
dn_ax:
    .skip 8                         // the vectors they were made of
dn_sl:
    .skip 8                         // the slots a vector of the product takes, 8,192 values each
fj_y:
    .skip 8                         // dn_fjob: the results of the first token
fj_ys:
    .skip 8                         // and the bytes to those of the next
dn_ef:
    .skip 8                         // dn_each: the routine
    .skip (25+2*TMAX)*4096-(.-dnl_off) // whole pages (zzio.s says why)

.section zcode,"ax",@progbits
.globl dnl_fb                       // zzlock.s
.globl dnl_weights, dn_mul, dn_mul_same, dn_each, dn_mulx, dn_mulx_same

# ---- the weights ----

# Behind the reading of the tensors, once.  Clobbers every register but rsp.
dnl_weights:
    PUSH x30
    adrp t0, dn_gt+G_EMBD*8
    ldr rax, [t0, :lo12:dn_gt+G_EMBD*8]
    adrp t1, dn_gt+G_OUT*8
    ldr t0, [t1, :lo12:dn_gt+G_OUT*8]
    cmp rax, t0
    b.ne 1f
    mov rsi, rax                    // the second entry
    LA t0, n_tensors
    ldr rdi, [t0]
    cmp rdi, #4096
    b.hs 92f
    lsl rdi, rdi, #T_SHIFT
    LA rcx, tensors
    add rdi, rdi, rcx
    adrp t0, dn_gt+G_OUT*8
    str rdi, [t0, :lo12:dn_gt+G_OUT*8]
    mov ecx, #(1 << (T_SHIFT-3))
    REP_MOVSQ
    LA t1, n_tensors
    ldr t0, [t1]
    add t0, t0, #1
    LA t2, n_tensors
    str t0, [t2]
    b 1f
92: LA rsi, e_many                  // (gguf.s)
    POP x30
    b die
1:  adrp t0, g_tab                  // the table of the lookup stays in the file
    str rax, [t0, :lo12:g_tab]
    adrp t0, g_tab+40
    str xzr, [t0, :lo12:g_tab+40]
    mov r12d, #0
    mov r13d, #0                    // bytes of all matrices as Q8_0 rows or in their type,
    mov r14d, #0                    // and of those that dnl_open writes before the copy
2:  bl dnl_entry                    // half of the rows for each half of the threads, where
    ldr rax, [rbx, #(T_DIMS+8)]     // no copy says otherwise
    lsr rax, rax, #1
    LA rcx, t_split
    str rax, [rcx, r12, lsl #3]
    adrp t1, g_tab
    ldr t0, [t1, :lo12:g_tab]
    cmp rbx, t0
    b.eq 3f
    ldr rsi, [rbx, #T_DIMS]
    ldr edi, [rbx, #T_TYPE]
    bl dnl_opens
    b.ne 21f
    add rsi, rsi, #255
    and rsi, rsi, #0xffffffffffffff00
    mov edi, #GT_Q8_0
    bl type_row_bytes
    ldr t0, [rbx, #(T_DIMS+8)]
    mul rax, rax, t0
    ldr t0, [rbx, #(T_DIMS+16)]
    mul rax, rax, t0
    add r14, r14, rax
    b 22f
21: bl type_row_bytes
    ldr t0, [rbx, #(T_DIMS+8)]
    mul rax, rax, t0
    ldr t0, [rbx, #(T_DIMS+16)]
    mul rax, rax, t0
22: add r13, r13, rax
3:  add r12, r12, #1
    LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.lo 2b

    adrp t1, env_fmem               // memory for 1.5 times the copy and what is there beside
    ldr t0, [t1, :lo12:env_fmem]
    cbnz t0, 4f                     // it while it is made, or the matrices stay in the file
    mov rax, r13
    lsr rax, rax, #1
    add rax, rax, r13
    add rax, rax, r14
    adrp t1, env_ram
    ldr t0, [t1, :lo12:env_ram]
    cmp t0, rax
    b.hs 4f
    mov t0, #1
    adrp t1, env_fmem
    str t0, [t1, :lo12:env_fmem]
4:  adrp t0, lossy_bits             // (an option for the other pass)
    str xzr, [t0, :lo12:lossy_bits]
    bl env_policy                   // (zenv.s) every matrix, or none, or those of Q8_0:
    mov r13d, #1                    // where the kernels read the other types as the file
    adrp t1, env_expcopy            // has them and there is one node, a copy of
    ldr t0, [t1, :lo12:env_expcopy]
    cbnz t0, 41f                    // those has no use
    mov r13d, #0
    adrp t1, env_fmem
    ldr t0, [t1, :lo12:env_fmem]
    cmp t0, #1
    b.eq .Ldnl_file
    adrp t1, env_isa
    ldr t0, [t1, :lo12:env_isa]
    cbz t0, .Ldnl_file
41: mov r12d, #0
5:  bl dnl_entry
    adrp t1, g_tab
    ldr t0, [t1, :lo12:g_tab]
    cmp rbx, t0
    b.eq 6f
    tbnz r13d, #0, 50f
    ldr t0, [rbx, #(T_DIMS+16)]
    cmp t0, #1
    b.ls 50f
    bl dnl_stays                    // a stack that is not copied
    b 6f
50: ldr rsi, [rbx, #T_DIMS]
    ldr edi, [rbx, #T_TYPE]
    bl dnl_opens
    b.ne 51f
    bl dnl_open
51: ldr t0w, [rbx, #T_TYPE]
    cmp t0w, #GT_Q8_0
    b.ne 52f
    orr r13d, r13d, #2              // there is something to copy
    b 6f
52: tbnz r13d, #0, 6f
    ldr t0, [rbx, #(T_DIMS+16)]     // as a stack of experts it is left alone
    orr t0, t0, #0x4000000000000000
    str t0, [rbx, #(T_DIMS+16)]
6:  add r12, r12, #1
    LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.lo 5b
    cbz r13d, 61f
    mov t0, #1                      // without the pass of model.s at the end
    adrp t1, env_tl
    str t0, [t1, :lo12:env_tl]
    bl model_localize
    adrp t0, env_tl
    str xzr, [t0, :lo12:env_tl]
61: mov r12d, #0
7:  bl dnl_entry
    ldr t0, [rbx, #(T_DIMS+16)]
    and t0, t0, #0xbfffffffffffffff
    str t0, [rbx, #(T_DIMS+16)]
    LA rax, dnl_area
    ldr rdi, [rax, r12, lsl #3]
    cbz rdi, 8f
    ldr rsi, [rbx, #T_DIMS]         // it was copied from there
    lsr rsi, rsi, #5
    mov t0, #34
    mul rsi, rsi, t0
    ldr t0, [rbx, #(T_DIMS+8)]
    mul rsi, rsi, t0
    ldr t0, [rbx, #(T_DIMS+16)]
    mul rsi, rsi, t0
    SYSCALL SYS_munmap
8:  add r12, r12, #1
    LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.lo 7b
    POP x30                         // (zzlock.s) option -w
    b lock_weights
.Ldnl_file:
                                    // the matrices stay there; Q5 rows are read as Q8_0
    mov r12d, #0
1:  bl dnl_entry
    adrp t1, g_tab
    ldr t0, [t1, :lo12:g_tab]
    cmp rbx, t0
    b.eq 2f
    bl dnl_stays
2:  add r12, r12, #1
    LA t1, n_tensors
    ldr t0, [t1]
    cmp r12, t0
    b.lo 1b
    POP x30
    b lock_weights

# edi = a type, rsi = the length of its rows -> ZF: dnl_open has to write them anew for the
# copy, Q5 rows and those of Q8_0 that are no multiple of 256.  Clobbers rax.
dnl_opens:
    sub eax, edi, #6
    cmp eax, #(GT_Q5_1-GT_Q5_0)
    b.hi 1f
    cmp eax, eax
    ret
1:  cmp edi, #GT_Q8_0
    b.ne 2f
    uxtb t0w, esi
    cmp t0w, #0
    cset t0w, eq
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #0
2:  ret

# rbx = the entry of tensor r12.
dnl_entry:
    mov rbx, r12
    lsl rbx, rbx, #T_SHIFT
    LA rax, tensors
    add rbx, rbx, rax
    ret

# The tensor rbx (index r12) as Q8_0 rows of a multiple of 256 values in private memory.
# Keeps rbx, r12, r13.  Clobbers the other registers.
dnl_open:
    PUSH x30
    ldr rdi, [rbx, #T_DIMS]
    add rdi, rdi, #255
    lsr rdi, rdi, #8
    mov t0, #(34*8)
    mul rdi, rdi, t0
    ldr t0, [rbx, #(T_DIMS+8)]
    mul rdi, rdi, t0
    ldr t0, [rbx, #(T_DIMS+16)]
    mul rdi, rdi, t0
    bl alloc
    LA rcx, dnl_area
    str rax, [rcx, r12, lsl #3]
    bl dnl_make
    adrp t0, dnl_dst
    ldr rax, [t0, :lo12:dnl_dst]
    str rax, [rbx, #T_DATA]
    POP x30
    ret

# The tensor rbx (index r12) stays in the file: Q5 rows are to be read as such rows, which
# dn_kq8 makes one by one.  Keeps rbx, r12, r13.  Clobbers the other registers.
dnl_stays:
    PUSH x30
    ldr edi, [rbx, #T_TYPE]
    sub eax, edi, #6
    cmp eax, #(GT_Q5_1-GT_Q5_0)
    b.ls 1f
    POP x30
    ret
1:  ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    LA rcx, dnl_fb
    str rax, [rcx, r12, lsl #3]
    mov eax, #0

# The rows of rbx to rax (0: not at all) and, of Q5_1, the m + 16 d; then the entry says
# what the rows are now, all but their address.
    b .Ldnl_make_in
dnl_make:
    PUSH x30
.Ldnl_make_in:
    PUSH r13
    adrp t0, dnl_dst
    str rax, [t0, :lo12:dnl_dst]
    adrp t0, dnl_t
    str rbx, [t0, :lo12:dnl_t]
    ldr r14, [rbx, #T_DIMS]
    add r14, r14, #255
    and r14, r14, #0xffffffffffffff00 // r14 = the new length
    ldr t0w, [rbx, #T_TYPE]
    cmp t0w, #GT_Q5_1
    b.ne 1f
    mov rdi, r14
    lsr rdi, rdi, #3
    ldr t0, [rbx, #(T_DIMS+8)]
    mul rdi, rdi, t0
    ldr t0, [rbx, #(T_DIMS+16)]
    mul rdi, rdi, t0
    bl alloc
    adrp t0, dnl_ob
    str rax, [t0, :lo12:dnl_ob]
    LA rcx, dnl_off
    str rax, [rcx, r12, lsl #3]
    mov t0, #1
    adrp t1, dnl_any
    str t0, [t1, :lo12:dnl_any]
1:  LA rdi, dnl_job
    bl pool_run
    str r14, [rbx, #T_DIMS]
    mov t0w, #GT_Q8_0
    str t0w, [rbx, #T_TYPE]
    POP r13
    POP x30
    ret

# Its job.  rdi = thread index.
dnl_job:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #16
    adrp t0, dnl_t
    ldr rbx, [t0, :lo12:dnl_t]
    mov rsi, rdi
    ldr rdi, [rbx, #(T_DIMS+8)]
    ldr t0, [rbx, #(T_DIMS+16)]
    mul rdi, rdi, t0
    LA t0, pool_n
    ldr rcx, [t0]
    bl part_range
    mov r12, rax                    // row
    str rdx, [sp]
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    bl type_row_bytes
    mov r13, rax                    // bytes of a row in the file
    ldr r14, [rbx, #T_DIMS]
    lsr r14, r14, #5                // its blocks
    add r15, r14, #7
    and r15, r15, #0xfffffffffffffff8 // and those of a new row
1:  ldr t0, [sp]
    cmp r12, t0
    b.hs 9f
    mov rsi, r13
    mul rsi, rsi, r12
    ldr t0, [rbx, #T_DATA]
    add rsi, rsi, t0
    ldr t0w, [rbx, #T_TYPE]
    cmp t0w, #GT_Q5_1
    b.ne 4f
    mov r8, r15
    lsl r8, r8, #2
    mul r8, r8, r12
    adrp t1, dnl_ob
    ldr t0, [t1, :lo12:dnl_ob]
    add r8, r8, t0
    mov ecx, #0
    mov rdx, rsi
3:  ldrh eax, [rdx]                 // m + 16 d
    fmov s0, eax
    fcvtl v0.4s, v0.4h
    adrp t0, dnl_16
    ldr s31, [t0, :lo12:dnl_16]
    fmul s0, s0, s31
    ldrh eax, [rdx, #2]
    fmov s1, eax
    fcvtl v1.4s, v1.4h
    fadd s0, s0, s1
    str s0, [r8, rcx, lsl #2]
    add rdx, rdx, #24
    add rcx, rcx, #1
    cmp rcx, r14
    b.lo 3b
4:  adrp t0, dnl_dst
    ldr rdi, [t0, :lo12:dnl_dst]
    cbz rdi, 8f
    mov t0, #34
    mul rax, r15, t0
    mul rax, rax, r12
    add rdi, rdi, rax
    ldr edx, [rbx, #T_TYPE]
    cmp edx, #GT_Q8_0
    b.ne 5f
    mov rcx, r13
    REP_MOVSB
    b 8f
5:  mov rcx, r14
    bl dnl_row
8:  add r12, r12, #1
    b 1b
9:  add sp, sp, #16
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# rcx blocks at rsi of the type edx, Q5_0 or Q5_1, as Q8_0 blocks to rdi.  Without the
# fifth bit q - 16 is the lower four with the upper half of the byte set.  Clobbers rax,
# rcx, rdx, rsi, rdi, xmm0-xmm3.
dnl_row:
    sub edx, edx, #GT_Q5_0
    add edx, edx, edx               // where the fifth bits lie
    add edx, edx, #2
1:  ldrh t0w, [rsi]
    bfi rax, t0, #0, #16
    strh eax, [rdi]
    add t0, rsi, rdx
    ldr q0, [t0, #4]
    ushr v2.8h, v0.8h, #4
    LA t0, q5_low
    ldr q31, [t0]
    and v0.16b, v0.16b, v31.16b
    LA t0, q5_low
    ldr q31, [t0]
    and v2.16b, v2.16b, v31.16b
    ldr s1, [rsi, rdx]
    movi v31.4s, #0
    ext v3.16b, v1.16b, v31.16b, #2
    LA t0, q5_pick
    ldr q31, [t0]
    tbl v1.16b, {v1.16b}, v31.16b
    LA t0, q5_bit
    ldr q31, [t0]
    and v1.16b, v1.16b, v31.16b
    LA t0, q5_bit
    ldr q31, [t0]
    cmeq v1.16b, v1.16b, v31.16b
    LA t0, q5_high
    ldr q31, [t0]
    bic v1.16b, v31.16b, v1.16b
    orr v0.16b, v0.16b, v1.16b
    str q0, [rdi, #2]
    LA t0, q5_pick
    ldr q31, [t0]
    tbl v3.16b, {v3.16b}, v31.16b
    LA t0, q5_bit
    ldr q31, [t0]
    and v3.16b, v3.16b, v31.16b
    LA t0, q5_bit
    ldr q31, [t0]
    cmeq v3.16b, v3.16b, v31.16b
    LA t0, q5_high
    ldr q31, [t0]
    bic v3.16b, v31.16b, v3.16b
    orr v2.16b, v2.16b, v3.16b
    str q2, [rdi, #18]
    add rsi, rsi, rdx
    add rsi, rsi, #20
    add rdi, rdi, #34
    subs rcx, rcx, #1
    b.ne 1b
    ret
.balign 4
dnl_16:
    .float 16.0

# ---- work on every token ----

# Call the routine rdi for every token of the batch, r12 = its index, rbx = dn_lcur, the
# block: on all threads, or on this one when they are few.  The routine has to leave rbx, rbp
# and r12 as they are.  Clobbers all registers but rbp, r13 .. r15.
.balign 4
dn_each:
    PUSH x30
    adrp t0, dn_ef
    str rdi, [t0, :lo12:dn_ef]
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    cmp t0, #DN_FEW
    LA rdi, dn_ejob
    b.lo 199f
    POP x30
    b pool_run
199:
    PUSH rbp
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, dn_lcur
    ldr rbx, [t0, :lo12:dn_lcur]
    mov r12d, #0
1:  adrp t1, dn_ef
    ldr t0, [t1, :lo12:dn_ef]
    blr t0
    add r12, r12, #1
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    cmp r12, t0
    b.lo 1b
    POP r15
    POP r14
    POP r13
    POP rbp
    POP x30
    ret
dn_ejob:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #16
    mov rsi, rdi
    adrp t0, dn_t
    ldr rdi, [t0, :lo12:dn_t]
    LA t0, pool_n
    ldr rcx, [t0]
    bl part_range
    mov r12, rax
    str rdx, [sp]
    adrp t0, dn_lcur
    ldr rbx, [t0, :lo12:dn_lcur]
    b 2f
1:  adrp t1, dn_ef
    ldr t0, [t1, :lo12:dn_ef]
    blr t0
    add r12, r12, #1
2:  ldr t0, [sp]
    cmp r12, t0
    b.lo 1b
    add sp, sp, #16
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# ---- the products ----

# One product for all tokens.  rdi = the matrix, rsi = the activation of the first token
# (the others dn_st apart), rdx = its result, rcx = bytes from a result to the next.
# dn_mul_same: the activations are those of the product before; when the kernel wants them
# in the form they have, they are not quantized again.
# Clobbers all caller-saved registers.
dn_mul:
    mov t0, #-1
    adrp t1, dn_akey
    str t0, [t1, :lo12:dn_akey]
# The same without that.  Clobbers all caller-saved registers.
dn_mul_same:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rbx, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    bl dn_begin
    bl dn_key
    cbnz edx, 3f
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    cmp t0, #1
    b.ne 20f
3:  bl dn_quant
    bl dn_kern
    mov rdi, rbx
    mov esi, #0
    ldr rdx, [rbx, #(T_DIMS+8)]
    bl mv_seg
    mov r12d, #0
7:  mov rdi, r12
    adrp t1, dn_sl
    ldr t0, [t1, :lo12:dn_sl]
    mul rdi, rdi, t0
    mov rsi, r14
    bl mv_pair
    add r14, r14, r15
    add r12, r12, #1
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    cmp r12, t0
    b.lo 7b
    LA rax, kern_float              // floats: one sum of eight places (dn_fjob)
    LA t1, mv_kern
    ldr t0, [t1]
    cmp t0, rax
    b.ne 8f
    LA rax, dn_kf1
    LA t0, mv_kern
    str rax, [t0]
8:  bl mv_run
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
20: adrp t0, dn_ax                  // floats and several tokens
    str r13, [t0, :lo12:dn_ax]
    adrp t0, fj_y
    str r14, [t0, :lo12:fj_y]
    adrp t0, fj_ys
    str r15, [t0, :lo12:fj_ys]
    adrp t0, dnl_t
    str rbx, [t0, :lo12:dnl_t]
    ldr rdx, [rbx, #(T_DIMS+8)]
    mov rax, rbx
    LA rcx, tensors
    sub rax, rax, rcx
    lsr rax, rax, #T_SHIFT
    LA rcx, t_split
    ldr rsi, [rcx, rax, lsl #3]     // rows of node 0, of node 1
    sub rdx, rdx, rsi
    mov rax, rsi                    // by threes, in shares that let every thread of the
    cmp rax, rdx                    // larger half have three
    csel rax, rdx, rax, lo
    LA t0, pool_n
    ldr rcx, [t0]
    add rcx, rcx, #1
    lsr rcx, rcx, #1
    add rcx, rcx, rcx, lsl #3
    PUSH rdx
    mov edx, #0
    udiv rax, rax, rcx
    POP rdx
    add rcx, rax, rax, lsl #1
    add rcx, rcx, #3
    LA rdi, dn_fjob
    bl pool_rows
    b 9b

# Begin a product with the matrix or the stack rbx.  Clobbers rax, rcx, rdx, rsi, rdi, r12.
dn_begin:
    PUSH x30
    ldr r12, [rbx, #T_DIMS]         // mv_begin takes 8,192 values at most, the size of a
    add rax, r12, #4096             // slot, and picks the kernel by what is left of 256 and
    add rax, rax, #4095
    lsr rax, rax, #13               // of 32: it sees a short row, and the length is put right
    adrp t0, dn_sl                  // behind it.  A longer vector takes the slots behind its
    str rax, [t0, :lo12:dn_sl]
    uxtb eax, r12d                  // own too (there are eight for every token)
    cbnz eax, 1f
    mov eax, #256
1:  str rax, [rbx, #T_DIMS]
    mov rdi, rbx
    bl mv_begin
    str r12, [rbx, #T_DIMS]
    LA t0, mv_nin
    str r12, [t0]
    ldr edi, [rbx, #T_TYPE]
    mov rsi, r12
    bl type_row_bytes
    LA t0, mv_rb
    str rax, [t0]
    ldr rax, [rbx, #T_DATA]
    adrp t0, dn_data
    str rax, [t0, :lo12:dn_data]
    POP x30
    ret

# -> edx = the form of the activation: 0 floats, 1 for Q8_0 rows, 2 for Q8R rows, 3 for K
# blocks but 4 for the private ones of Q6_K.  Clobbers rax.
dn_key:
    mov edx, #0
    LA rax, kern_float
    LA t1, mv_kern
    ldr t0, [t1]
    cmp t0, rax
    b.eq 3f
    LA t0, mv_type                  // (other sums: act_q8kp)
    ldr rax, [t0]
    add edx, edx, #1
    cmp rax, #GT_Q8_0
    b.eq 3f
    add edx, edx, #1
    cmp rax, #GT_Q8R
    b.eq 3f
    add edx, edx, #1
    cmp rax, #GT_Q6KP
    b.ne 3f
    add edx, edx, #1
3:  ret

# The activations r13 of the dn_t vectors in the form edx, unless they are there.
# Clobbers the caller-saved registers.
dn_quant:
    PUSH x30
    LA t0, mv_nin                   // and the length: Q5 rows are longer in memory than Q8_0
    ldr rax, [t0]
    add rdx, rdx, rax, lsl #3       // rows in the file, whose blocks end earlier
    adrp t0, dn_ax
    str r13, [t0, :lo12:dn_ax]
    adrp t1, dn_akey
    ldr t0, [t1, :lo12:dn_akey]
    cmp rdx, t0
    b.eq 9f
    adrp t0, dn_akey
    str rdx, [t0, :lo12:dn_akey]
    PUSH rbx
    PUSH r12
    LA rdi, dn_act
    bl dn_each
    POP r12
    POP rbx
9:  POP x30
    ret

# The kernel of this file where there is one, and what is behind it for Q5_1.
# Clobbers rax, rcx, rdx.
dn_kern:
    mov rdx, rbx
    LA rcx, tensors
    sub rdx, rdx, rcx
    lsr rdx, rdx, #T_SHIFT
    LA rax, kern_q8                 // Q8_0 rows in the file, which mv_act has given the
    LA t1, mv_kern                  // order of the file, or Q5 rows there
    ldr t0, [t1]
    cmp t0, rax
    b.ne 5f
    LA rax, dn_kq8
    LA t0, mv_kern
    str rax, [t0]
    LA rcx, dnl_fb
    ldr rax, [rcx, rdx, lsl #3]
    adrp t0, dn_fb
    str rax, [t0, :lo12:dn_fb]
    LA rcx, dnl_off
    ldr t0, [rcx, rdx, lsl #3]
    cmp t0, #1
    mov eax, #GT_Q5_1
    sbc eax, eax, wzr               // (GT_Q5_0, one less, where there is none)
    adrp t0, dn_ft
    str rax, [t0, :lo12:dn_ft]
5:  LA rcx, dnl_off                 // the part of Q5_1 that a signed byte does not hold
    ldr rax, [rcx, rdx, lsl #3]
    cbz rax, 9f
    adrp t0, dn_ob
    str rax, [t0, :lo12:dn_ob]
    LA rax, dn_offs
    LA t0, mv_post
    str rax, [t0]
9:  ret

# The product of the stack rdi, a matrix for every expert, with the experts that the tokens
# of the batch have chosen (dn_items, dn_icnt: zzdnmoe.s).  An item is an expert of a
# token, token * dn_ku + rank.  rsi = the activations, one for each item with ecx = 1 or for
# each token with 0; rdx = the results, one for each item.  Vectors lie dn_st bytes apart.
# dn_mulx_same: the activations are those of the product before.
# Clobbers all caller-saved registers.
dn_mulx:
    mov t0, #-1
    adrp t1, dn_akey
    str t0, [t1, :lo12:dn_akey]
# The same without that.  Clobbers all caller-saved registers.
dn_mulx_same:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rbx, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15d, ecx
    bl dn_begin
    bl dn_key
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    PUSH t0
    cbz r15d, 1f
    adrp t0, dn_t
    ldr rax, [t0, :lo12:dn_t]
    adrp t1, dn_ku
    ldr t0, [t1, :lo12:dn_ku]
    mul rax, rax, t0
    adrp t0, dn_t
    str rax, [t0, :lo12:dn_t]
1:  bl dn_quant
    POP t0
    adrp t1, dn_t
    str t0, [t1, :lo12:dn_t]
    bl dn_kern
    LA rbp, dn_items                // the items lie expert by expert
    mov r12d, #0
2:  LA rax, dn_icnt
    ldr r13d, [rax, r12, lsl #2]
    cbz r13d, 5f
    mov rdi, rbx
    ldr rdx, [rbx, #(T_DIMS+8)]
    mov rsi, rdx
    mul rsi, rsi, r12
    bl mv_seg
3:  ldr ecx, [rbp]                  // the slot of the activation
    add rbp, rbp, #4
    mov rsi, rcx
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    add rsi, rsi, r14
    mov eax, ecx
    cbnz r15d, 4f
    mov edx, #0
    adrp t1, dn_ku
    ldr t0w, [t1, :lo12:dn_ku]
    udiv t2w, eax, t0w
    msub edx, t2w, t0w, eax
    mov eax, t2w
4:  mov edi, eax
    adrp t1, dn_sl
    ldr t0, [t1, :lo12:dn_sl]
    mul rdi, rdi, t0
    bl mv_pair
    subs r13d, r13d, #1
    b.ne 3b
5:  add r12, r12, #1
    ldr t0, [rbx, #(T_DIMS+16)]
    cmp r12, t0
    b.lo 2b
    LA rax, kern_float              // floats: dn_kf1 for every pair by itself
    LA t1, mv_kern
    ldr t0, [t1]
    cmp t0, rax
    b.ne 6f
    LA rax, dn_kf1
    LA t0, mv_kern
    str rax, [t0]
    LA t0, mv_kern_m
    str xzr, [t0]
6:  bl mv_run
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# dn_each: the activation of token r12, and for Q5_1 matrices what dn_offs needs of it.
dn_act:
    PUSH x30
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_ax
    ldr t0, [t1, :lo12:dn_ax]
    add rsi, rsi, t0
    mov rdi, r12
    adrp t1, dn_sl
    ldr t0, [t1, :lo12:dn_sl]
    mul rdi, rdi, t0
    bl mv_act
    adrp t1, dnl_any
    ldr t0, [t1, :lo12:dnl_any]
    cbz t0, 9f
    adrp t0, dn_akey
    ldr eax, [t0, :lo12:dn_akey]
    and eax, eax, #7
    cmp eax, #2
    b.hi 9f
    mov rax, r12
    adrp t1, dn_sl
    ldr t0, [t1, :lo12:dn_sl]
    mul rax, rax, t0
    lsl rax, rax, #10
    LA rsi, act_d
    LA rdx, act_bs
    LA rdi, dn_ds
    add rsi, rsi, rax
    add rdx, rdx, rax
    add rdi, rdi, rax
    LA t0, mv_nin
    ldr rcx, [t0]
    lsr rcx, rcx, #5
    mov eax, #0
1:  add t0, rdx, rax, lsl #1
    ldr d31, [t0]
    sxtl v0.4s, v31.4h
    add t0, rdx, rax, lsl #1
    ldr d31, [t0, #8]
    sxtl v1.4s, v31.4h
    scvtf v0.4s, v0.4s
    scvtf v1.4s, v1.4s
    add t0, rsi, rax, lsl #2
    ldr q31, [t0]
    fmul v0.4s, v0.4s, v31.4s
    add t0, rsi, rax, lsl #2
    ldr q31, [t0, #16]
    fmul v1.4s, v1.4s, v31.4s
    add t0, rdi, rax, lsl #2
    str q0, [t0]
    add t0, rdi, rax, lsl #2
    str q1, [t0, #16]
    add rax, rax, #8
    cmp rax, rcx
    b.lo 1b
9:  POP x30
    ret

# After the kernel (mv_post): y[r] += the sum over the blocks of m + 16 d times what dn_act
# has written.  rbp = view, rsi = first row, rdx = end row, rcx = the pair.
dn_offs:
    PUSH x30
    LA rax, act_d                   // the slot of the activation
    ldr r8, [rcx, #16]
    sub r8, r8, rax
    LA rax, dn_ds
    add r8, r8, rax
    bl dn_row0
    mov rdi, rax
    add rdi, rdi, rsi
    LA t0, mv_nin
    ldr r9, [t0]
    lsr r9, r9, #3                  // bytes of a row
    mul rdi, rdi, r9
    adrp t1, dn_ob
    ldr t0, [t1, :lo12:dn_ob]
    add rdi, rdi, t0
    ldr r10, [rbp, #SEG_Y]
1:  movi v0.4s, #0
    movi v16.4s, #0
    mov eax, #0
2:  add t0, r8, rax
    ldp q1, q17, [t0]
    add t0, rdi, rax
    ldp q31, q30, [t0]
    fmul v1.4s, v1.4s, v31.4s
    fmul v17.4s, v17.4s, v30.4s
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    add rax, rax, #32
    cmp rax, r9
    b.lo 2b
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    ldr s31, [r10, rsi, lsl #2]
    fadd s0, s0, s31
    str s0, [r10, rsi, lsl #2]
    add rdi, rdi, r9
    add rsi, rsi, #1
    cmp rsi, rdx
    b.lo 1b
    POP x30
    ret

# rbp = view -> rax = the row of the tensor at which its segment begins.  Clobbers rcx.
dn_row0:
    PUSH rdx
    ldr rax, [rbp]
    adrp t1, dn_data
    ldr t0, [t1, :lo12:dn_data]
    sub rax, rax, t0
    mov edx, #0
    LA t1, mv_rb
    ldr t0, [t1]
    udiv rax, rax, t0
    POP rdx
    ret

# ---- kernels: the registers are those of the kernels of qdot.s ----

# Q8_0 rows as the file has them, with the operations of kern_q8r in its order: the sums of
# eight blocks, each times its two scales, to eight sums, which are added at the end.
# Blocks that are missing to a multiple of eight count as 0.  Q5 rows (dn_fb) are written
# to the frame first; the entry has their length up to such a multiple, with blocks of 0.
.equ KQ_ROW, 104
.equ KQ_SIZE, KQ_ROW+DN_MAXW/32*34
dn_kq8:
    PUSH x30
    sub sp, sp, #32768              // 0: sums, 32: activation scales, 64: weight scales
    sub sp, sp, #2160
    LA t0, mv_rb
    ldr r14, [t0]
    mul r14, r14, r12
    ldr t0, [rbp]
    add r14, r14, t0
    ldr r15, [rbp, #SEG_Y]
    adrp t0, dn_ones
    ldr q7, [t0, :lo12:dn_ones]
    adrp t1, dn_fb
    ldr t0, [t1, :lo12:dn_fb]
    cbz t0, 1f
    add rdi, sp, #KQ_ROW
    LA t0, mv_rb
    ldr rcx, [t0]
    mov eax, #0
    REP_STOSB
    bl dn_row0                      // rbx = the row of the tensor
    add rbx, rax, r12
1:  adrp t0, dn_fb
    ldr rsi, [t0, :lo12:dn_fb]
    cbz rsi, 11f
    mov rax, rsi
    mov edx, #0
    mov ecx, #22                    // the bytes of a block: 22 or 24
    adrp t1, dn_ft
    ldr t0, [t1, :lo12:dn_ft]
    cmp t0, #GT_Q5_1
    b.ne 10f
    mov ecx, #24
10: udiv rax, rax, rcx
    mov rcx, rax
    mul rsi, rsi, rbx
    add rbx, rbx, #1
    adrp t1, dn_data
    ldr t0, [t1, :lo12:dn_data]
    add rsi, rsi, t0
    add r14, sp, #KQ_ROW
    mov rdi, r14
    adrp t0, dn_ft
    ldr edx, [t0, :lo12:dn_ft]
    bl dnl_row
11: ldr r8, [rbp, #SEG_Q]
    ldr r9, [rbp, #SEG_D]
    LA t0, mv_nin
    ldr rcx, [t0]
    lsr rcx, rcx, #5
    movi v0.4s, #0
    movi v16.4s, #0
2:  movi v1.4s, #0
    movi v17.4s, #0
    stp q1, q17, [sp]
    stp q1, q17, [sp, #32]
    str q1, [sp, #64]
    mov edx, #0
3:  ldrh eax, [r14]
    add t0, sp, rdx, lsl #1
    strh eax, [t0, #64]
    ldr eax, [r9, rdx, lsl #2]
    add t0, sp, rdx, lsl #2
    str eax, [t0, #32]
    ldur q2, [r14, #2]
    ldur q3, [r14, #18]
    ldp q4, q5, [r8]
    movi v6.4s, #0
    sdot v6.4s, v2.16b, v4.16b
    sdot v6.4s, v3.16b, v5.16b
    addv s2, v6.4s
    str s2, [sp, rdx, lsl #2]
    add r14, r14, #34
    add r8, r8, #32
    add edx, edx, #1
    subs rcx, rcx, #1
    b.eq 4f
    cmp edx, #8
    b.lo 3b
4:  add r9, r9, #32
    ldr q31, [sp, #64]
    fcvtl2 v22.4s, v31.8h
    fcvtl v6.4s, v31.4h
    ldp q31, q30, [sp, #32]
    fmul v6.4s, v6.4s, v31.4s
    fmul v22.4s, v22.4s, v30.4s
    ldp q31, q30, [sp]
    scvtf v2.4s, v31.4s
    scvtf v18.4s, v30.4s
    fmul v2.4s, v2.4s, v6.4s
    fmul v18.4s, v18.4s, v22.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    cbnz rcx, 2b
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    str s0, [r15, r12, lsl #2]
    add r12, r12, #1
    cmp r12, r13
    b.lo 1b
    add sp, sp, #32768
    add sp, sp, #2160
    POP x30
    ret
.balign 16
dn_ones:
    .fill 8, 2, 1

# Rows of any type with the activation of the one token, opened to f32: the sum of eight
# places, of the upper and the lower four, of two pairs.  Four rows at a time, KF_W bytes of
# each; rows that are missing to four are the last one again.
.equ KF_W, 2048
.equ K1_S, 4*KF_W                   // frame: the sums,
.equ K1_P, K1_S+4*32                // the rows in the file, their indices
.equ K1_I, K1_P+32
.equ K1_AT, K1_I+32                 // bytes done of a row,
.equ K1_N, K1_AT+8                  // to do of this part,
.equ K1_SB, K1_N+8                  // of a part in the file
.equ K1_SP, K1_SB+8
.equ K1_SIZE, K1_SP+8
.balign 4
dn_kf1:
    PUSH x30
    mov rax, sp
    sub sp, sp, #8192
    sub sp, sp, #224
    mov t0, sp
    and sp, t0, #-64
    str rax, [sp, #K1_SP]
    LA t0, mv_type
    ldr rdi, [t0]
    mov esi, #(KF_W/4)
    bl type_row_bytes
    str rax, [sp, #K1_SB]
1:  mov ecx, #0                     // four rows
    mov rax, r12
2:  add t0, sp, rcx, lsl #3
    str rax, [t0, #K1_I]
    LA t0, mv_rb
    ldr rdx, [t0]
    mul rdx, rdx, rax
    ldr t0, [rbp]
    add rdx, rdx, t0
    add t0, sp, rcx, lsl #3
    str rdx, [t0, #K1_P]
    add rdx, rax, #1
    cmp rdx, r13
    csel rax, rdx, rax, lo
    add ecx, ecx, #1
    cmp ecx, #4
    b.lo 2b
    movi v0.4s, #0
    movi v16.4s, #0
    add t0, sp, #8192
    stp q0, q16, [t0]
    add t0, sp, #8192
    add t0, t0, #32
    stp q0, q16, [t0]
    add t0, sp, #8192
    add t0, t0, #64
    stp q0, q16, [t0]
    add t0, sp, #8192
    add t0, t0, #96
    stp q0, q16, [t0]
    str xzr, [sp, #K1_AT]
3:  LA t0, mv_nin                   // the next part of each
    ldr rax, [t0]
    lsl rax, rax, #2
    ldr t0, [sp, #K1_AT]
    sub rax, rax, t0
    mov ecx, #KF_W
    cmp rax, rcx
    csel rax, rcx, rax, hi
    str rax, [sp, #K1_N]
    mov ebx, #0
4:  LA t0, mv_type
    ldr rdi, [t0]
    add t0, sp, rbx, lsl #3
    ldr rsi, [t0, #K1_P]
    mov rax, rsi
    ldr t0, [sp, #K1_SB]
    add rax, rax, t0
    add t0, sp, rbx, lsl #3
    str rax, [t0, #K1_P]
    mov rdx, rbx
    lsl rdx, rdx, #11
    add rdx, sp, rdx
    ldr rcx, [sp, #K1_N]
    lsr rcx, rcx, #2
    bl dequant
    add ebx, ebx, #1
    cmp ebx, #4
    b.lo 4b
    ldr rsi, [rbp, #SEG_Q]
    ldr t0, [sp, #K1_AT]
    add rsi, rsi, t0
    ldr rcx, [sp, #K1_N]
    add t0, sp, #8192
    ldp q0, q16, [t0]
    add t0, sp, #8192
    add t0, t0, #32
    ldp q1, q17, [t0]
    add t0, sp, #8192
    add t0, t0, #64
    ldp q2, q18, [t0]
    add t0, sp, #8192
    add t0, t0, #96
    ldp q3, q19, [t0]
    mov eax, #0
5:  add t0, rsi, rax
    ldp q4, q20, [t0]
    add t0, sp, rax
    ldp q31, q30, [t0]
    fmul v5.4s, v4.4s, v31.4s
    fmul v21.4s, v20.4s, v30.4s
    add t0, sp, rax
    add t1, t0, #KF_W
    ldp q31, q30, [t1]
    fmul v6.4s, v4.4s, v31.4s
    fmul v22.4s, v20.4s, v30.4s
    add t0, sp, rax
    add t1, t0, #4096
    ldp q31, q30, [t1]
    fmul v7.4s, v4.4s, v31.4s
    fmul v23.4s, v20.4s, v30.4s
    add t0, sp, rax
    add t1, t0, #4096
    add t1, t1, #2048
    ldp q31, q30, [t1]
    fmul v8.4s, v4.4s, v31.4s
    fmul v24.4s, v20.4s, v30.4s
    fadd v0.4s, v0.4s, v5.4s
    fadd v16.4s, v16.4s, v21.4s
    fadd v1.4s, v1.4s, v6.4s
    fadd v17.4s, v17.4s, v22.4s
    fadd v2.4s, v2.4s, v7.4s
    fadd v18.4s, v18.4s, v23.4s
    fadd v3.4s, v3.4s, v8.4s
    fadd v19.4s, v19.4s, v24.4s
    add rax, rax, #32
    cmp rax, rcx
    b.lo 5b
    add t0, sp, #8192
    stp q0, q16, [t0]
    add t0, sp, #8192
    add t0, t0, #32
    stp q1, q17, [t0]
    add t0, sp, #8192
    add t0, t0, #64
    stp q2, q18, [t0]
    add t0, sp, #8192
    add t0, t0, #96
    stp q3, q19, [t0]
    ldr t0, [sp, #K1_AT]
    add rcx, rcx, t0
    str rcx, [sp, #K1_AT]
    lsr rcx, rcx, #2
    LA t1, mv_nin
    ldr t0, [t1]
    cmp rcx, t0
    b.lo 3b
    ldr r15, [rbp, #SEG_Y]
    mov ecx, #0
6:  mov rax, rcx
    lsl rax, rax, #5
    add t0, sp, rax
    add t1, t0, #8192
    ldp q0, q16, [t1]
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    add t0, sp, rcx, lsl #3
    ldr rax, [t0, #K1_I]
    str s0, [r15, rax, lsl #2]
    add ecx, ecx, #1
    cmp ecx, #4
    b.lo 6b
    add r12, r12, #4
    cmp r12, r13
    b.lo 1b
    ldr t0, [sp, #K1_SP]
    mov sp, t0
    POP x30
    ret

# The row job for several tokens: rows rsi .. rdx of the half rdi of the matrix dnl_t, with
# the operations of dn_kf1 in its order.  A group of rows is opened to f32, FJ_W bytes of
# each, and multiplied with every activation.  Three rows meet three activations at once:
# nine products of eight values for six loads.  Of the activations FJ_COL bytes stay in the
# first-level cache while the rows of the group pass by in the second.  Rows or activations
# that are missing to three are the last one again.
.equ FJ_T, 9*32                     // bytes of the sums of such a tile
.equ FJ_S, FJ_ROWS                  // frame: the sums, of one part of a row to the next for
.equ FJ_A, FJ_S+FJ_ROWS/FJ_W/3*(TMAX+2)/3*FJ_T // all tokens; three activations,
.equ FJ_Y, FJ_A+24                  // their results,
.equ FJ_R, FJ_Y+24                  // three values
.equ FJ_END, FJ_R+16                // the end of the rows
.equ FJ_CAP, FJ_END+8               // rows of a full group,
.equ FJ_N, FJ_CAP+8                 // of this one
.equ FJ_RB, FJ_N+8                  // bytes of a row,
.equ FJ_FB, FJ_RB+8                 // of a row in the file,
.equ FJ_FW, FJ_FB+8                 // of a part of it there
.equ FJ_AT, FJ_FW+8                 // where the part begins,
.equ FJ_PW, FJ_AT+8                 // and its length
.equ FJ_TS, FJ_PW+8                 // bytes of the sums of three activations, 0 for a row of
.equ FJ_TOK, FJ_TS+8                // one part; the token,
.equ FJ_SA, FJ_TOK+8                // and where its sums are
.equ FJ_SP, FJ_SA+8                 // the stack pointer of the caller
.equ FJ_SIZE, FJ_SP+8
dn_fjob:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rax, sp                     // the opened rows begin 32 bytes behind a multiple of 64,
    sub sp, sp, #184320             // the activations at one: an eight of a row and the same
    sub sp, sp, #992
    mov t0, sp                      // one of an activation lie in other banks of the cache
    and sp, t0, #-64
    add sp, sp, #32
    add t0, sp, #184320
    str rax, [t0, #920]
    adrp t0, dnl_t
    ldr rbx, [t0, :lo12:dnl_t]
    cbz rdi, 1f
    mov rax, rbx                    // the rows of the second half follow
    LA rcx, tensors
    sub rax, rax, rcx
    lsr rax, rax, #T_SHIFT
    LA rcx, t_split
    ldr rax, [rcx, rax, lsl #3]
    add rsi, rsi, rax
    add rdx, rdx, rax
1:  mov r12, rsi                    // r12 = row
    add t0, sp, #184320
    str rdx, [t0, #832]
    ldr edi, [rbx, #T_TYPE]
    ldr rsi, [rbx, #T_DIMS]
    lsl rax, rsi, #2
    add t0, sp, #184320
    str rax, [t0, #856]
    bl type_row_bytes
    add t0, sp, #184320
    str rax, [t0, #864]
    ldr edi, [rbx, #T_TYPE]
    mov esi, #(FJ_W/4)
    bl type_row_bytes
    add t0, sp, #184320
    str rax, [t0, #872]
    add t0, sp, #184320
    ldr rcx, [t0, #856]
    mov eax, #FJ_W
    mov ebp, #0
    cmp rcx, rax
    csel rcx, rax, rcx, hi
    cset t0w, hi
    bfi rbp, t0, #0, #8
    mov r13, rcx                    // r13 = from one opened row to the next
    mov eax, #FJ_ROWS
    mov edx, #0
    udiv rax, rax, rcx
    cmp rax, #FJ_MAX
    b.ls 2f
    mov eax, #FJ_MAX
2:  mov edx, #0
    mov ecx, #3
    udiv rax, rax, rcx
    mul rbp, rbp, rax
    mov t0, #FJ_T
    mul rbp, rbp, t0
    add t0, sp, #184320
    str rbp, [t0, #896]
    add rax, rax, rax, lsl #1
    add t0, sp, #184320
    str rax, [t0, #840]
.Lfj_group:
    add t0, sp, #184320
    ldr rax, [t0, #832]
    sub rax, rax, r12
    add t1, sp, #184320
    ldr t0, [t1, #840]
    cmp rax, t0
    add t1, sp, #184320
    ldr t0, [t1, #840]
    csel rax, t0, rax, hi
    add t0, sp, #184320
    str rax, [t0, #848]
    add t0, sp, #184320
    str xzr, [t0, #880]
.Lfj_part:
                                    // the next bytes of every row of the group
    add t0, sp, #184320
    ldr rax, [t0, #856]
    add t1, sp, #184320
    ldr t0, [t1, #880]
    sub rax, rax, t0
    cmp rax, r13
    csel rax, r13, rax, hi
    add t0, sp, #184320
    str rax, [t0, #888]
    add t0, sp, #184320
    ldr r14, [t0, #880]
    lsr r14, r14, #13
    add t1, sp, #184320
    ldr t0, [t1, #872]
    mul r14, r14, t0
    add t0, sp, #184320
    ldr rax, [t0, #864]
    mul rax, rax, r12
    add r14, r14, rax
    ldr t0, [rbx, #T_DATA]
    add r14, r14, t0
    mov r15, sp
    add t0, sp, #184320
    ldr rbp, [t0, #848]
3:  ldr edi, [rbx, #T_TYPE]
    mov rsi, r14
    mov rdx, r15
    add t0, sp, #184320
    ldr rcx, [t0, #888]
    lsr rcx, rcx, #2
    bl dequant
    add t1, sp, #184320
    ldr t0, [t1, #864]
    add r14, r14, t0
    add r15, r15, r13
    subs rbp, rbp, #1
    b.ne 3b
    add t0, sp, #184320
    str rbp, [t0, #904]
    add rax, sp, #122880
    add t0, sp, #184320
    str rax, [t0, #912]
.Lfj_acts:
                                    // the next three activations
    mov ecx, #0
    add t0, sp, #184320
    ldr rdx, [t0, #904]
4:  adrp t0, dn_st
    ldr rax, [t0, :lo12:dn_st]
    mul rax, rax, rdx
    adrp t1, dn_ax
    ldr t0, [t1, :lo12:dn_ax]
    add rax, rax, t0
    add t1, sp, #184320
    ldr t0, [t1, #880]
    add rax, rax, t0
    add t0, sp, rcx, lsl #3
    add t1, t0, #184320
    str rax, [t1, #768]
    adrp t0, fj_ys
    ldr rax, [t0, :lo12:fj_ys]
    mul rax, rax, rdx
    adrp t1, fj_y
    ldr t0, [t1, :lo12:fj_y]
    add rax, rax, t0
    add t0, sp, rcx, lsl #3
    add t1, t0, #184320
    str rax, [t1, #792]
    add rax, rdx, #1
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    cmp rax, t0
    csel rdx, rax, rdx, lo
    add ecx, ecx, #1
    cmp ecx, #3
    b.lo 4b
    add t1, sp, #184320
    ldr t0, [t1, #880]
    cbnz t0, 6f
    movi v0.4s, #0
    movi v16.4s, #0
    add t0, sp, #184320
    ldr rdx, [t0, #912]
    add t0, sp, #184320
    ldr rcx, [t0, #848]
5:  stp q0, q16, [rdx]
    stp q0, q16, [rdx, #(32*1)]
    stp q0, q16, [rdx, #(32*2)]
    stp q0, q16, [rdx, #(32*3)]
    stp q0, q16, [rdx, #(32*4)]
    stp q0, q16, [rdx, #(32*5)]
    stp q0, q16, [rdx, #(32*6)]
    stp q0, q16, [rdx, #(32*7)]
    stp q0, q16, [rdx, #(32*8)]
    add rdx, rdx, #FJ_T
    subs rcx, rcx, #3
    b.hi 5b
6:  add t0, sp, #184320
    ldr rsi, [t0, #768]
    add t0, sp, #184320
    ldr rdi, [t0, #776]
    add t0, sp, #184320
    ldr r8, [t0, #784]
    mov r15d, #0
.Lfj_col:
    add rcx, r15, #FJ_COL
    add t1, sp, #184320
    ldr t0, [t1, #888]
    cmp rcx, t0
    add t1, sp, #184320
    ldr t0, [t1, #888]
    csel rcx, t0, rcx, hi
    add t0, sp, #184320
    ldr rdx, [t0, #912]
    mov r9, sp
    add t0, sp, #184320
    ldr r14, [t0, #848]
.Lfj_rows:
                                    // three rows
    add r10, r9, r13
    add r11, r9, r13, lsl #1
    cmp r14, #2
    csel r10, r9, r10, lo
    csel r11, r10, r11, ls
    ldp q0, q16, [rdx]
    ldp q1, q17, [rdx, #32]
    ldp q2, q18, [rdx, #64]
    ldp q3, q19, [rdx, #96]
    ldp q4, q20, [rdx, #128]
    ldp q5, q21, [rdx, #160]
    ldp q6, q22, [rdx, #192]
    ldp q7, q23, [rdx, #224]
    ldp q8, q24, [rdx, #256]
    mov rax, r15
7:  add t0, rsi, rax
    ldp q9, q25, [t0]
    add t0, rdi, rax
    ldp q10, q26, [t0]
    add t0, r8, rax
    ldp q11, q27, [t0]
    add t0, r9, rax
    ldp q12, q28, [t0]
    fmul v13.4s, v12.4s, v9.4s
    fmul v29.4s, v28.4s, v25.4s
    fmul v14.4s, v12.4s, v10.4s
    fmul v30.4s, v28.4s, v26.4s
    fmul v15.4s, v12.4s, v11.4s
    fmul v31.4s, v28.4s, v27.4s
    fadd v0.4s, v0.4s, v13.4s
    fadd v16.4s, v16.4s, v29.4s
    fadd v1.4s, v1.4s, v14.4s
    fadd v17.4s, v17.4s, v30.4s
    add t0, r10, rax
    ldp q12, q28, [t0]
    fadd v2.4s, v2.4s, v15.4s
    fadd v18.4s, v18.4s, v31.4s
    fmul v13.4s, v12.4s, v9.4s
    fmul v29.4s, v28.4s, v25.4s
    fmul v14.4s, v12.4s, v10.4s
    fmul v30.4s, v28.4s, v26.4s
    fmul v15.4s, v12.4s, v11.4s
    fmul v31.4s, v28.4s, v27.4s
    fadd v3.4s, v3.4s, v13.4s
    fadd v19.4s, v19.4s, v29.4s
    fadd v4.4s, v4.4s, v14.4s
    fadd v20.4s, v20.4s, v30.4s
    add t0, r11, rax
    ldp q12, q28, [t0]
    fadd v5.4s, v5.4s, v15.4s
    fadd v21.4s, v21.4s, v31.4s
    fmul v13.4s, v12.4s, v9.4s
    fmul v29.4s, v28.4s, v25.4s
    fmul v14.4s, v12.4s, v10.4s
    fmul v30.4s, v28.4s, v26.4s
    fmul v15.4s, v12.4s, v11.4s
    fmul v31.4s, v28.4s, v27.4s
    fadd v6.4s, v6.4s, v13.4s
    fadd v22.4s, v22.4s, v29.4s
    fadd v7.4s, v7.4s, v14.4s
    fadd v23.4s, v23.4s, v30.4s
    fadd v8.4s, v8.4s, v15.4s
    fadd v24.4s, v24.4s, v31.4s
    add rax, rax, #32
    cmp rax, rcx
    b.lo 7b
    stp q0, q16, [rdx]
    stp q1, q17, [rdx, #32]
    stp q2, q18, [rdx, #64]
    stp q3, q19, [rdx, #96]
    stp q4, q20, [rdx, #128]
    stp q5, q21, [rdx, #160]
    stp q6, q22, [rdx, #192]
    stp q7, q23, [rdx, #224]
    stp q8, q24, [rdx, #256]
    add rdx, rdx, #FJ_T
    add r9, r9, r13, lsl #1
    add r9, r9, r13
    subs r14, r14, #3
    b.hi .Lfj_rows
    mov r15, rcx
    add t1, sp, #184320
    ldr t0, [t1, #888]
    cmp r15, t0
    b.lo .Lfj_col
    add t0, sp, #184320
    ldr rax, [t0, #880]
    add t1, sp, #184320
    ldr t0, [t1, #888]
    add rax, rax, t0
    add t1, sp, #184320
    ldr t0, [t1, #856]
    cmp rax, t0
    b.lo 11f
    add t0, sp, #184320             // the last part: the results
    ldr r8, [t0, #912]
    mov r14, r12
8:  mov edx, #0                     // three rows with one activation: the sums of the upper
9:  ldp q0, q16, [r8]               // and the lower four, of two pairs
    ldp q1, q17, [r8, #96]
    ldp q2, q18, [r8, #192]
    mov v3.16b, v0.16b
    mov v19.16b, v1.16b
    mov v0.16b, v16.16b
    mov v16.16b, v17.16b
    fadd v0.4s, v0.4s, v3.4s
    fadd v16.4s, v16.4s, v19.4s
    mov v3.16b, v18.16b
    fadd v2.4s, v2.4s, v3.4s
    movi v18.4s, #0
    faddp v0.4s, v0.4s, v2.4s
    faddp v16.4s, v16.4s, v18.4s
    faddp v0.4s, v0.4s, v0.4s       // rows 0 and 2, row 1
    faddp v16.4s, v16.4s, v16.4s
    mov v1.16b, v16.16b
    zip1 v0.4s, v0.4s, v1.4s
    add t0, sp, #184320
    str q0, [t0, #816]
    add t0, sp, rdx, lsl #3
    add t1, t0, #184320
    ldr rsi, [t1, #792]
    add rsi, rsi, r14, lsl #2
    mov rcx, r12
    add t1, sp, #184320
    ldr t0, [t1, #848]
    add rcx, rcx, t0
    sub rcx, rcx, r14               // rows there are
    add t0, sp, #184320
    ldr eax, [t0, #816]
    str eax, [rsi]
    cmp rcx, #2
    b.lo 10f
    add t0, sp, #184320
    ldr eax, [t0, #820]
    str eax, [rsi, #4]
    b.eq 10f
    add t0, sp, #184320
    ldr eax, [t0, #824]
    str eax, [rsi, #8]
10: add r8, r8, #32
    add edx, edx, #1
    cmp edx, #3
    b.lo 9b
    add r8, r8, #(FJ_T-96)
    add r14, r14, #3
    subs rcx, rcx, #3
    b.hi 8b
11: add t0, sp, #184320
    ldr rax, [t0, #896]
    add t1, sp, #184320
    ldr t0, [t1, #912]
    add t0, t0, rax
    add t2, sp, #184320
    str t0, [t2, #912]
    add t0, sp, #184320
    ldr rax, [t0, #904]
    add rax, rax, #3
    add t0, sp, #184320
    str rax, [t0, #904]
    adrp t1, dn_t
    ldr t0, [t1, :lo12:dn_t]
    cmp rax, t0
    b.lo .Lfj_acts
    add t0, sp, #184320
    ldr rax, [t0, #880]
    add t1, sp, #184320
    ldr t0, [t1, #888]
    add rax, rax, t0
    add t0, sp, #184320
    str rax, [t0, #880]
    add t1, sp, #184320
    ldr t0, [t1, #856]
    cmp rax, t0
    b.lo .Lfj_part
    add t1, sp, #184320
    ldr t0, [t1, #848]
    add r12, r12, t0
    add t1, sp, #184320
    ldr t0, [t1, #832]
    cmp r12, t0
    b.lo .Lfj_group
    add t1, sp, #184320
    ldr t0, [t1, #920]
    mov sp, t0
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
