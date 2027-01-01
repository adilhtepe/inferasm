# AArch64.  Written by tools/a64/port.py from src/zzdnmoe.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The feed-forward half of a block with experts, for the pass of zzdense.s: a router gives
# every expert a probability, and the few likeliest of a token (dn_ku) are computed for it
# and added up with weights: the probabilities, divided by their sum where the architecture
# says so (DB_XSUM).  With DB_SHARED one more expert is there for every token, times a gate
# of its own.  Equal probabilities: the expert with the lower number first.
#
# The experts of a matrix lie one behind the other as a stack.  The products take the
# items, an expert of a token, expert by expert (dn_mulx, zzdnmul.s), so that the
# weights of one that several tokens chose are read once.
.include "defs.inc"
.set DN_NUMBERS, 1                  // of dense.inc the numbers alone
.include "dense.inc"

.section zvars,"aw",@nobits
.balign 16
dn_ex:
    .skip TMAX*DN_MAXU*4            // per item: its expert,
dn_ew:
    .skip TMAX*DN_MAXU*4            // and its weight, f32
dn_items:
    .skip TMAX*DN_MAXU*4            // the items, those of an expert together
dn_icnt:
    .skip DN_MAXE*4                 // how many an expert has
dn_iat:
    .skip DN_MAXE*4                 // where they go
dn_sg:
    .skip TMAX*4                    // per token: the gate of the shared expert
dn_xd:
    .skip 8                         // where the sums of the experts go
dn_xw:
    .skip 8                         // the width of dn_mix
    .skip 5*4096*(TMAX/128)-(.-dn_ex) // whole pages (zzio.s says why)

.section zcode,"ax",@progbits
.globl dn_moe, dn_items, dn_icnt


# From dn_ffn, whose place it takes: dn_x = the norm of the stream, rbx = the block, which
# is on the stack too.  Keeps rbp, r13.  Clobbers the other registers.
dn_moe:
    ldr rdi, [rbx, #(L_XR*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_g
    ldr rdx, [t0, :lo12:dn_g]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul
    LA rdi, dn_pick
    bl dn_each
    bl dn_group
    ldr rbx, [sp]
    ldr rdi, [rbx, #(L_FG*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_g
    ldr rdx, [t0, :lo12:dn_g]
    mov ecx, #0
    bl dn_mulx
    ldr rdi, [rbx, #(L_FU*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_u
    ldr rdx, [t0, :lo12:dn_u]
    mov ecx, #0
    bl dn_mulx_same
    adrp t0, dn_v+V_XF*8
    ldr rax, [t0, :lo12:dn_v+V_XF*8]
    adrp t0, dn_xw
    str rax, [t0, :lo12:dn_xw]
    adrp t1, dn_t                   // every item has a vector, as a token has elsewhere
    ldr t0, [t1, :lo12:dn_t]
    PUSH t0
    adrp t0, dn_t
    ldr rax, [t0, :lo12:dn_t]
    adrp t1, dn_ku
    ldr t0, [t1, :lo12:dn_ku]
    mul rax, rax, t0
    adrp t0, dn_t
    str rax, [t0, :lo12:dn_t]
    LA rdi, dn_mix
    bl dn_each
    POP t0
    adrp t1, dn_t
    str t0, [t1, :lo12:dn_t]
    ldr rbx, [sp]
    ldr rdi, [rbx, #(L_FD*8)]
    adrp t0, dn_g
    ldr rsi, [t0, :lo12:dn_g]
    adrp t0, dn_u
    ldr rdx, [t0, :lo12:dn_u]
    mov ecx, #1
    bl dn_mulx
    adrp t0, dn_x
    ldr rax, [t0, :lo12:dn_x]
    adrp t1, dn_fl
    ldr t0w, [t1, :lo12:dn_fl]
    tbz t0w, #9, 1f
    adrp t0, dn_o
    ldr rax, [t0, :lo12:dn_o]
1:  adrp t0, dn_xd
    str rax, [t0, :lo12:dn_xd]
    LA rdi, dn_sum
    bl dn_each
    adrp t1, dn_fl
    ldr t0w, [t1, :lo12:dn_fl]
    tbz t0w, #9, 2f
    ldr rbx, [sp]                   // the shared expert
    ldr rdi, [rbx, #(L_SG*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_g
    ldr rdx, [t0, :lo12:dn_g]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul
    ldr rdi, [rbx, #(L_SU*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_u
    ldr rdx, [t0, :lo12:dn_u]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul_same
    adrp t0, dn_v+V_SF*8
    ldr rax, [t0, :lo12:dn_v+V_SF*8]
    adrp t0, dn_xw
    str rax, [t0, :lo12:dn_xw]
    LA rdi, dn_mix
    bl dn_each
    LA rdi, dn_sgate
    bl dn_each
    ldr rbx, [sp]
    ldr rdi, [rbx, #(L_SD*8)]
    adrp t0, dn_g
    ldr rsi, [t0, :lo12:dn_g]
    adrp t0, dn_x
    ldr rdx, [t0, :lo12:dn_x]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul
    LA rdi, dn_sadd
    bl dn_each
2:  LA rdi, dd_ffn
    bl dn_out
    POP rbx
    POP x30
    ret

# What follows up to dn_group runs in dn_each: r12 = the token (dn_mix: the item).

.equ DX_TAKEN, 0xc0000000           // -2.0, for one that is taken (before its use: a constant
# that comes later assembles as a memory operand)
# The experts of a token and their weights, from what the router gave.
dn_pick:
    PUSH x30
    // TOK rsi, dn_g
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_g
    ldr t0, [t1, :lo12:dn_g]
    add rsi, rsi, t0
    mov r9, rsi
    adrp t0, dn_v+V_E*8
    ldr rcx, [t0, :lo12:dn_v+V_E*8]
    bl dn_softmax
    adrp t0, dn_ku
    ldr r10, [t0, :lo12:dn_ku]
    mul r10, r10, r12
    LA rdi, dn_ex
    add rdi, rdi, r10, lsl #2
    LA r11, dn_ew
    add r11, r11, r10, lsl #2
    adrp t0, dn_v+V_E*8
    ldr rcx, [t0, :lo12:dn_v+V_E*8]
    movi v3.4s, #0                  // the sum
    mov r8d, #0
1:  mov edx, #-1                    // the largest that is left; one that is taken is -2
    adrp t0, dx_m1
    ldr s1, [t0, :lo12:dx_m1]
    mov eax, #0
2:  ldr s0, [r9, rax, lsl #2]
    fcmp s0, s1
    b.le 3f                         // (or no number)
    mov v1.16b, v0.16b
    mov edx, eax
3:  add rax, rax, #1
    cmp rax, rcx
    b.lo 2b
    tbz edx, #31, 5f
    mov edx, #0                     // none is a number: the first that is left
4:  ldr t0w, [r9, rdx, lsl #2]
    mov t1w, #DX_TAKEN
    cmp t0w, t1w
    b.ne 5f
    add edx, edx, #1
    b 4b
5:  str edx, [rdi, r8, lsl #2]
    ldr s0, [r9, rdx, lsl #2]
    str s0, [r11, r8, lsl #2]
    fadd s3, s3, s0
    mov t0w, #DX_TAKEN
    str t0w, [r9, rdx, lsl #2]
    add r8, r8, #1
    adrp t1, dn_ku
    ldr t0, [t1, :lo12:dn_ku]
    cmp r8, t0
    b.lo 1b
    adrp t1, dn_fl
    ldr t0w, [t1, :lo12:dn_fl]
    tbz t0w, #8, 9f
    adrp t0, dx_min
    ldr s31, [t0, :lo12:dx_min]
    fcmp s3, s31
    fcsel s3, s3, s31, gt
    mov r8d, #0
6:  ldr s0, [r11, r8, lsl #2]
    fdiv s0, s0, s3
    str s0, [r11, r8, lsl #2]
    add r8, r8, #1
    adrp t1, dn_ku
    ldr t0, [t1, :lo12:dn_ku]
    cmp r8, t0
    b.lo 6b
9:  POP x30
    ret
.balign 4
dx_m1:
    .float -1.0
dx_min:
    .float 6.103515625e-05          // 2^-14, the least sum (as in llama.cpp)
dx_one:
    .float 1.0

# The gate and its partner, dn_xw values.
.balign 4
dn_mix:
    PUSH x30
    // TOK rsi, dn_g
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_g
    ldr t0, [t1, :lo12:dn_g]
    add rsi, rsi, t0
    // TOK rdx, dn_u
    mov rdx, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdx, rdx, t0
    adrp t1, dn_u
    ldr t0, [t1, :lo12:dn_u]
    add rdx, rdx, t0
    adrp t0, dn_xw
    ldr rcx, [t0, :lo12:dn_xw]
    bl swiglu
    // TOK rdi, dn_g  // the same slots hold what the router gave, an expert's
    mov rdi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdi, rdi, t0
    adrp t1, dn_g
    ldr t0, [t1, :lo12:dn_g]
    add rdi, rdi, t0
    adrp t0, dn_xw                  // vector and the shared one's by turns, and rows with
    ldr rax, [t0, :lo12:dn_xw]
    add rcx, rax, #255              // zeros behind them read as far (zzdnmul.s)
    and rcx, rcx, #0xffffffffffffff00
    movi v0.4s, #0
    movi v16.4s, #0
1:  cmp rax, rcx
    b.hs 2f
    add t0, rdi, rax, lsl #2
    stp q0, q16, [t0]
    add rax, rax, #8
    b 1b
2:  POP x30
    ret

# dn_xd = the sum over the experts of the token, in the order of their rank, of weight
# times what the expert gave.
dn_sum:
    mov rdi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdi, rdi, t0
    adrp t1, dn_xd
    ldr t0, [t1, :lo12:dn_xd]
    add rdi, rdi, t0
    adrp t0, dn_ku
    ldr r10, [t0, :lo12:dn_ku]
    mul r10, r10, r12
    LA r11, dn_ew
    add r11, r11, r10, lsl #2
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul r10, r10, t0
    adrp t1, dn_u
    ldr t0, [t1, :lo12:dn_u]
    add r10, r10, t0
    adrp t0, dn_v+V_D*8
    ldr rcx, [t0, :lo12:dn_v+V_D*8]
    mov r8d, #0
1:  add t0, r11, r8, lsl #2
    ld1r {v2.4s}, [t0]
    mov v18.16b, v2.16b
    mov eax, #0
2:  add t0, r10, rax, lsl #2
    ldp q31, q30, [t0]
    fmul v0.4s, v2.4s, v31.4s
    fmul v16.4s, v18.4s, v30.4s
    cbz r8d, 3f
    add t0, rdi, rax, lsl #2
    ldp q31, q30, [t0]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
3:  add t0, rdi, rax, lsl #2
    stp q0, q16, [t0]
    add rax, rax, #8
    cmp rax, rcx
    b.lo 2b
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    add r10, r10, t0
    add r8, r8, #1
    adrp t1, dn_ku
    ldr t0, [t1, :lo12:dn_ku]
    cmp r8, t0
    b.lo 1b
    ret

# The gate of the shared expert: 1 / (1 + exp(-(its weights . x))), one sum of eight places.
dn_sgate:
    PUSH x30
    // TOK rsi, dn_x
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_x
    ldr t0, [t1, :lo12:dn_x]
    add rsi, rsi, t0
    ldr rdx, [rbx, #(L_SR*8)]
    adrp t0, dn_v+V_D*8
    ldr rcx, [t0, :lo12:dn_v+V_D*8]
    movi v0.4s, #0
    movi v16.4s, #0
    mov eax, #0
1:  add t0, rsi, rax, lsl #2
    ldp q1, q17, [t0]
    add t0, rdx, rax, lsl #2
    ldp q31, q30, [t0]
    fmul v1.4s, v1.4s, v31.4s
    fmul v17.4s, v17.4s, v30.4s
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    add rax, rax, #8
    cmp rax, rcx
    b.lo 1b
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v0.4s, v0.4s, v0.4s
    movi v1.4s, #0
    fsub s0, s1, s0
    movi v16.4s, #0
    bl vexp8
    adrp t0, dx_one
    ldr s1, [t0, :lo12:dx_one]
    fadd s0, s0, s1
    fdiv s0, s1, s0
    LA rax, dn_sg
    str s0, [rax, r12, lsl #2]
    POP x30
    ret

# dn_x = the sum of the experts + gate * what the shared one gave, which is in dn_x.
dn_sadd:
    // TOK rdi, dn_x
    mov rdi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdi, rdi, t0
    adrp t1, dn_x
    ldr t0, [t1, :lo12:dn_x]
    add rdi, rdi, t0
    // TOK rsi, dn_o
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_o
    ldr t0, [t1, :lo12:dn_o]
    add rsi, rsi, t0
    LA rax, dn_sg
    add t0, rax, r12, lsl #2
    ld1r {v2.4s}, [t0]
    mov v18.16b, v2.16b
    movi v1.4s, #0
    movi v17.4s, #0
    adrp t0, dn_v+V_D*8
    ldr rcx, [t0, :lo12:dn_v+V_D*8]
    mov eax, #0
1:  add t0, rdi, rax, lsl #2
    ldp q31, q30, [t0]
    fmul v0.4s, v2.4s, v31.4s
    fmul v16.4s, v18.4s, v30.4s
    add t0, rsi, rax, lsl #2
    ldp q31, q30, [t0]
    fadd v0.4s, v0.4s, v31.4s
    fadd v16.4s, v16.4s, v30.4s
    add t0, rdi, rax, lsl #2
    stp q0, q16, [t0]
    add t0, rsi, rax, lsl #2        // (dn_o has zeros behind the heads' values again)
    stp q1, q17, [t0]
    add rax, rax, #8
    cmp rax, rcx
    b.lo 1b
    ret

# The items of the batch by their expert -> dn_items, dn_icnt.  Clobbers rax, rcx, rdx,
# rsi, rdi, r8 .. r11.
dn_group:
    LA rdi, dn_icnt
    mov r8, rdi
    mov ecx, #DN_MAXE
    mov eax, #0
    REP_STOSD
    adrp t0, dn_t
    ldr r9, [t0, :lo12:dn_t]
    adrp t1, dn_ku                  // items
    ldr t0, [t1, :lo12:dn_ku]
    mul r9, r9, t0
    LA r10, dn_ex
    mov eax, #0
1:  ldr ecx, [r10, rax, lsl #2]
    ldr t0w, [r8, rcx, lsl #2]
    add t0w, t0w, #1
    str t0w, [r8, rcx, lsl #2]
    add rax, rax, #1
    cmp rax, r9
    b.lo 1b
    LA rsi, dn_iat
    mov eax, #0
    mov edx, #0
2:  str edx, [rsi, rax, lsl #2]
    ldr t0w, [r8, rax, lsl #2]
    add edx, edx, t0w
    add eax, eax, #1
    cmp eax, #DN_MAXE
    b.lo 2b
    LA r11, dn_items
    mov eax, #0
3:  ldr ecx, [r10, rax, lsl #2]
    ldr edx, [rsi, rcx, lsl #2]
    ldr t0w, [rsi, rcx, lsl #2]
    add t0w, t0w, #1
    str t0w, [rsi, rcx, lsl #2]
    str eax, [r11, rdx, lsl #2]
    add rax, rax, #1
    cmp rax, r9
    b.lo 3b
    ret
