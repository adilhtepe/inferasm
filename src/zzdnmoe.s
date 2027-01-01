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
.set DN_NUMBERS, 1                  # of dense.inc the numbers alone
.include "dense.inc"

.section zvars,"aw",@nobits
.balign 16
dn_ex:      .skip TMAX*DN_MAXU*4    # per item: its expert,
dn_ew:      .skip TMAX*DN_MAXU*4    # and its weight, f32
dn_items:   .skip TMAX*DN_MAXU*4    # the items, those of an expert together
dn_icnt:    .skip DN_MAXE*4         # how many an expert has
dn_iat:     .skip DN_MAXE*4         # where they go
dn_sg:      .skip TMAX*4            # per token: the gate of the shared expert
dn_xd:      .skip 8                 # where the sums of the experts go
dn_xw:      .skip 8                 # the width of dn_mix
    .skip 5*4096*(TMAX/128)-(.-dn_ex)  # whole pages (zzio.s says why)

.section zcode,"ax",@progbits
.balign 32
.globl dn_moe, dn_items, dn_icnt

.macro TOK reg, base
    mov \reg, r12
    imul \reg, [rip+dn_st]
    add \reg, [rip+\base]
.endm

# From dn_ffn, whose place it takes: dn_x = the norm of the stream, rbx = the block, which
# is on the stack too.  Keeps rbp, r13.  Clobbers the other registers.
dn_moe:
    mov rdi, [rbx+L_XR*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_g]
    mov rcx, [rip+dn_st]
    call dn_mul
    lea rdi, [rip+dn_pick]
    call dn_each
    call dn_group
    mov rbx, [rsp]
    mov rdi, [rbx+L_FG*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_g]
    xor ecx, ecx
    call dn_mulx
    mov rdi, [rbx+L_FU*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_u]
    xor ecx, ecx
    call dn_mulx_same
    mov rax, [rip+dn_v+V_XF*8]
    mov [rip+dn_xw], rax
    push qword ptr [rip+dn_t]       # every item has a vector, as a token has elsewhere
    mov rax, [rip+dn_t]
    imul rax, [rip+dn_ku]
    mov [rip+dn_t], rax
    lea rdi, [rip+dn_mix]
    call dn_each
    pop qword ptr [rip+dn_t]
    mov rbx, [rsp]
    mov rdi, [rbx+L_FD*8]
    mov rsi, [rip+dn_g]
    mov rdx, [rip+dn_u]
    mov ecx, 1
    call dn_mulx
    mov rax, [rip+dn_x]
    test dword ptr [rip+dn_fl], DN_SHARED
    jz 1f
    mov rax, [rip+dn_o]
1:  mov [rip+dn_xd], rax
    lea rdi, [rip+dn_sum]
    call dn_each
    test dword ptr [rip+dn_fl], DN_SHARED
    jz 2f
    mov rbx, [rsp]                  # the shared expert
    mov rdi, [rbx+L_SG*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_g]
    mov rcx, [rip+dn_st]
    call dn_mul
    mov rdi, [rbx+L_SU*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_u]
    mov rcx, [rip+dn_st]
    call dn_mul_same
    mov rax, [rip+dn_v+V_SF*8]
    mov [rip+dn_xw], rax
    lea rdi, [rip+dn_mix]
    call dn_each
    lea rdi, [rip+dn_sgate]
    call dn_each
    mov rbx, [rsp]
    mov rdi, [rbx+L_SD*8]
    mov rsi, [rip+dn_g]
    mov rdx, [rip+dn_x]
    mov rcx, [rip+dn_st]
    call dn_mul
    lea rdi, [rip+dn_sadd]
    call dn_each
2:  lea rdi, [rip+dd_ffn]
    call dn_out
    pop rbx
    ret

# What follows up to dn_group runs in dn_each: r12 = the token (dn_mix: the item).

.equ DX_TAKEN, 0xc0000000           # -2.0, for one that is taken (before its use: a constant
                                    # that comes later assembles as a memory operand)
# The experts of a token and their weights, from what the router gave.
dn_pick:
    TOK rsi, dn_g
    mov r9, rsi
    mov rcx, [rip+dn_v+V_E*8]
    call dn_softmax
    mov r10, [rip+dn_ku]
    imul r10, r12
    lea rdi, [rip+dn_ex]
    lea rdi, [rdi+r10*4]
    lea r11, [rip+dn_ew]
    lea r11, [r11+r10*4]
    mov rcx, [rip+dn_v+V_E*8]
    vxorps xmm3, xmm3, xmm3         # the sum
    xor r8d, r8d
1:  mov edx, -1                     # the largest that is left; one that is taken is -2
    vmovss xmm1, [rip+dx_m1]
    xor eax, eax
2:  vmovss xmm0, [r9+rax*4]
    vucomiss xmm0, xmm1
    jbe 3f                          # (or no number)
    vmovaps xmm1, xmm0
    mov edx, eax
3:  inc rax
    cmp rax, rcx
    jb 2b
    test edx, edx
    jns 5f
    xor edx, edx                    # none is a number: the first that is left
4:  cmp dword ptr [r9+rdx*4], DX_TAKEN
    jne 5f
    inc edx
    jmp 4b
5:  mov [rdi+r8*4], edx
    vmovss xmm0, [r9+rdx*4]
    vmovss [r11+r8*4], xmm0
    vaddss xmm3, xmm3, xmm0
    mov dword ptr [r9+rdx*4], DX_TAKEN
    inc r8
    cmp r8, [rip+dn_ku]
    jb 1b
    test dword ptr [rip+dn_fl], DN_XSUM
    jz 9f
    vmaxss xmm3, xmm3, [rip+dx_min]
    xor r8d, r8d
6:  vmovss xmm0, [r11+r8*4]
    vdivss xmm0, xmm0, xmm3
    vmovss [r11+r8*4], xmm0
    inc r8
    cmp r8, [rip+dn_ku]
    jb 6b
9:  ret
.balign 4
dx_m1:      .float -1.0
dx_min:     .float 6.103515625e-05  # 2^-14, the least sum (as in llama.cpp)
dx_one:     .float 1.0

# The gate and its partner, dn_xw values.
dn_mix:
    TOK rsi, dn_g
    TOK rdx, dn_u
    mov rcx, [rip+dn_xw]
    call swiglu
    TOK rdi, dn_g                   # the same slots hold what the router gave, an expert's
    mov rax, [rip+dn_xw]            # vector and the shared one's by turns, and rows with
    lea rcx, [rax+255]              # zeros behind them read as far (zzdnmul.s)
    and rcx, -256
    vxorps ymm0, ymm0, ymm0
1:  cmp rax, rcx
    jae 2f
    vmovups [rdi+rax*4], ymm0
    add rax, 8
    jmp 1b
2:  ret

# dn_xd = the sum over the experts of the token, in the order of their rank, of weight
# times what the expert gave.
dn_sum:
    mov rdi, r12
    imul rdi, [rip+dn_st]
    add rdi, [rip+dn_xd]
    mov r10, [rip+dn_ku]
    imul r10, r12
    lea r11, [rip+dn_ew]
    lea r11, [r11+r10*4]
    imul r10, [rip+dn_st]
    add r10, [rip+dn_u]
    mov rcx, [rip+dn_v+V_D*8]
    xor r8d, r8d
1:  vbroadcastss ymm2, [r11+r8*4]
    xor eax, eax
2:  vmulps ymm0, ymm2, [r10+rax*4]
    test r8d, r8d
    jz 3f
    vaddps ymm0, ymm0, [rdi+rax*4]
3:  vmovups [rdi+rax*4], ymm0
    add rax, 8
    cmp rax, rcx
    jb 2b
    add r10, [rip+dn_st]
    inc r8
    cmp r8, [rip+dn_ku]
    jb 1b
    ret

# The gate of the shared expert: 1 / (1 + exp(-(its weights . x))), one sum of eight places.
dn_sgate:
    TOK rsi, dn_x
    mov rdx, [rbx+L_SR*8]
    mov rcx, [rip+dn_v+V_D*8]
    vxorps ymm0, ymm0, ymm0
    xor eax, eax
1:  vmovups ymm1, [rsi+rax*4]
    vmulps ymm1, ymm1, [rdx+rax*4]
    vaddps ymm0, ymm0, ymm1
    add rax, 8
    cmp rax, rcx
    jb 1b
    vextractf128 xmm1, ymm0, 1
    vaddps xmm0, xmm0, xmm1
    vhaddps xmm0, xmm0, xmm0
    vhaddps xmm0, xmm0, xmm0
    vxorps xmm1, xmm1, xmm1
    vsubss xmm0, xmm1, xmm0
    call vexp8
    vmovss xmm1, [rip+dx_one]
    vaddss xmm0, xmm0, xmm1
    vdivss xmm0, xmm1, xmm0
    lea rax, [rip+dn_sg]
    vmovss [rax+r12*4], xmm0
    ret

# dn_x = the sum of the experts + gate * what the shared one gave, which is in dn_x.
dn_sadd:
    TOK rdi, dn_x
    TOK rsi, dn_o
    lea rax, [rip+dn_sg]
    vbroadcastss ymm2, [rax+r12*4]
    vxorps ymm1, ymm1, ymm1
    mov rcx, [rip+dn_v+V_D*8]
    xor eax, eax
1:  vmulps ymm0, ymm2, [rdi+rax*4]
    vaddps ymm0, ymm0, [rsi+rax*4]
    vmovups [rdi+rax*4], ymm0
    vmovups [rsi+rax*4], ymm1       # (dn_o has zeros behind the heads' values again)
    add rax, 8
    cmp rax, rcx
    jb 1b
    ret

# The items of the batch by their expert -> dn_items, dn_icnt.  Clobbers rax, rcx, rdx,
# rsi, rdi, r8 .. r11.
dn_group:
    lea rdi, [rip+dn_icnt]
    mov r8, rdi
    mov ecx, DN_MAXE
    xor eax, eax
    rep stosd
    mov r9, [rip+dn_t]
    imul r9, [rip+dn_ku]            # items
    lea r10, [rip+dn_ex]
    xor eax, eax
1:  mov ecx, [r10+rax*4]
    inc dword ptr [r8+rcx*4]
    inc rax
    cmp rax, r9
    jb 1b
    lea rsi, [rip+dn_iat]
    xor eax, eax
    xor edx, edx
2:  mov [rsi+rax*4], edx
    add edx, [r8+rax*4]
    inc eax
    cmp eax, DN_MAXE
    jb 2b
    lea r11, [rip+dn_items]
    xor eax, eax
3:  mov ecx, [r10+rax*4]
    mov edx, [rsi+rcx*4]
    inc dword ptr [rsi+rcx*4]
    mov [r11+rdx*4], eax
    inc rax
    cmp rax, r9
    jb 3b
    ret
