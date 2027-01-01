# Linear attention for the pass of zzdense.s: the architecture qwen35 (dense.inc: DN_LIN), whose
# blocks are of two kinds.  Some have the attention of the other architectures, with a gate for
# every value it gives (attn_q has a head of q and its gate, one after the other) and with rope on
# a part of a head.  The rest have linear attention (a gated delta net):
#   u = qkv x;  c = silu(w0 u[t-3] + w1 u[t-2] + w2 u[t-1] + w3 u[t]), channel by channel;
#   q, k = G heads each of c, scaled to the length 1;  v = T heads of it, all S wide;
#   for head h with q and k of head h mod G:  M = M exp(a softplus(alpha x + dt));
#   M += sigmoid(beta x) (v - M k) k';  y = M q / sqrt S;
#   and what is added is  out (norm(y) silu(z x)),  the norm over a head.
# model.s computes the same operator for the big model, with its numbers as constants.
#
# Its memory is the matrix M of every head and the last three u: it has the same size after any
# number of tokens, and it cannot go back.  So each block has two states: the live one, and one
# that dl_keep has put aside (zzchat.s: where the next prompt will probably go on).  A state
# begins with the number of tokens it has read, and a batch that begins elsewhere (dn_past) takes
# the one put aside or begins anew: nobody but dl_sync has to know.  dl_legal says from where a
# prompt can go on.
#
# Only AVX is used and every number is computed by itself in one order, so the bits are the same
# with every batch and number of threads (T-DENSE), as in the rest of the pass.
#
# The hooks are in zzdense.s (dn_params, dn_init, dn_attn, em_run), zzchat.s has those of the
# conversations.  Linked behind zzdense.s, in zcode: nothing measured moves.
.include "defs.inc"
.equ DN_NUMBERS, 1                  # of dense.inc the numbers alone
.include "dense.inc"

# The places of a linear block in dn_lt: those of the other tensors under other names.
.equ X_QKV, L_Q
.equ X_Z, L_K
.equ X_ALPHA, L_V
.equ X_OUT, L_O                     # (dn_attn multiplies with it)
.equ X_BETA, L_QB
.equ X_A, L_KB
.equ X_DT, L_VB                     # never 0 in a linear block, always in one that is not
.equ X_CONV, L_QN                   # f32: w0 of every channel, then w1, w2, w3
.equ X_NORM, L_KN
.equ X_LIVE, L_CK                   # the state,
.equ X_KEPT, L_CV                   # and the one put aside
.equ ST_HEAD, 64                    # a state: its position (u64), at 64 the three u, the oldest
                                    # first, then the matrices, a row for every value of v
.equ DL_BETA, DN_MAXH*4             # in dn_val: exp(..) of every head, from here on beta
.equ DL_FULL, 4                     # without another word every fourth block has attention

.section zvars,"aw",@nobits
.balign 16
dl_vars:
dl_l2w:     .skip DN_MAXHW*4        # 1 / sqrt S, S times
dl_n:       .skip 8                 # the linear blocks: 0 with the other architectures
dl_size:    .skip 8                 # bytes of a state
dl_mat:     .skip 8                 # where its matrices begin
dl_l2e:     .skip 8                 # f32: eps / S
    .skip 4096-(.-dl_vars)          # a whole page, as zzdense.s has it

.section zcode,"ax",@progbits
.balign 32
.globl dl_params, dl_table, dl_room, dl_conv, dl_widest, dl_sort, dl_linear, dl_qkv, dl_gate
.globl dl_keys, dl_n, dl_keep, dl_legal, dl_place

dl_keys:                            # after "<architecture>.", beside dn_keys
    DN_KEY "ssm.conv_kernel", DK_INT, V_CONV, 1
    DN_KEY "ssm.state_size", DK_INT, V_S, 1
    DN_KEY "ssm.group_count", DK_INT, V_G, 1
    DN_KEY "ssm.time_step_rank", DK_INT, V_T, 1
    DN_KEY "ssm.inner_size", DK_INT, V_I, 1
    DN_KEY "rope.dimension_sections", DK_ARR, V_SEC, 1
    DN_KEY "attention.recurrent_layers", DK_ARR, V_REC
    DN_KEY "full_attention_interval", DK_INT, V_FULL
    .skip DN_KSIZE

dl_ftens:                           # after "blk.<block>.", a block with attention
    DN_TEN "attn_norm.weight", L_AN, 1, DM_D
    DN_TEN "attn_q.weight", L_Q, 1, DM_D, DM_Q2
    DN_TEN "attn_k.weight", L_K, 1, DM_D, DM_K
    DN_TEN "attn_v.weight", L_V, 1, DM_D, DM_K
    DN_TEN "attn_output.weight", L_O, 1, DM_Q, DM_D
    DN_TEN "attn_q_norm.weight", L_QN, 1, DM_H
    DN_TEN "attn_k_norm.weight", L_KN, 1, DM_H
.macro DL_FFN
    DN_TEN "post_attention_norm.weight", L_FN, 1, DM_D
    DN_TEN "ffn_gate.weight", L_FG, 1, DM_D, DM_F
    DN_TEN "ffn_up.weight", L_FU, 1, DM_D, DM_F
    DN_TEN "ffn_down.weight", L_FD, 1, DM_F, DM_D
    .skip DN_TSIZE
.endm
    DL_FFN
dl_ltens:                           # and a linear one
    DN_TEN "attn_norm.weight", L_AN, 1, DM_D
    DN_TEN "attn_qkv.weight", X_QKV, 1, DM_D, DM_C
    DN_TEN "attn_gate.weight", X_Z, 1, DM_D, DM_I
    DN_TEN "ssm_alpha.weight", X_ALPHA, 1, DM_D, DM_T
    DN_TEN "ssm_beta.weight", X_BETA, 1, DM_D, DM_T
    DN_TEN "ssm_a", X_A, 1, DM_T
    DN_TEN "ssm_dt.bias", X_DT, 1, DM_T
    DN_TEN "ssm_conv1d.weight", X_CONV, 1, DM_4, DM_C
    DN_TEN "ssm_norm.weight", X_NORM, 1, DM_S
    DN_TEN "ssm_out.weight", X_OUT, 1, DM_I, DM_D
    DL_FFN
    NAMED dl_e_pos, "inferasm: internal error: a batch begins where no state of the linear attention is\n"
    .balign 4
dl_one:     .float 1.0

# \reg = the vector of token r12 in \base.
.macro TOK reg, base
    mov \reg, r12
    imul \reg, [rip+dn_st]
    add \reg, [rip+\base]
.endm

# ---- the model ----

# At the end of dn_params, with DN_LIN: rbx = dn_v.  Checks the numbers of dl_keys and sets the
# extents that follow from them.  Clobbers every register but rbx and rsp.
dl_params:
    lea rsi, [rip+dl_keys]          # what has to be there
1:  cmp byte ptr [rsi], 0
    je 2f
    movzx eax, byte ptr [rsi+1]
    cmp byte ptr [rsi+2], 0
    lea rsi, [rsi+DN_KSIZE]
    je 1b
    cmp qword ptr [rbx+rax*8], 0
    jne 1b
    mov ecx, eax
    jmp .Ldl_blame
.macro DLW at, cond                 # the key of the place \at is to blame when \cond holds
    mov ecx, \at
    j\cond .Ldl_blame
.endm
2:  lea rdi, [rip+dn_dim]
    mov rax, [rbx+V_ROT*8]          # rope: the beginning of a head, or all of it
    test rax, rax
    cmovz rax, [rbx+V_KL*8]
    cmp rax, [rbx+V_KL*8]
    mov ecx, V_ROT
    ja dn_blame
    test eax, 15
    jnz dn_blame
    shr eax, 1
    mov [rdi+DM_R*8], rax
    mov rsi, [rbx+V_SEC*8]          # Pair i has the position of section i mod 3 (time, height,
    cmp dword ptr [rsi], 5          # width) as far as that section reaches: for text they are
    DLW V_SEC, ne                   # one number.  A pair no section reaches would not turn.
    cmp qword ptr [rsi+4], 4
    DLW V_SEC, ne
    xor ecx, ecx
3:  movsxd rdx, dword ptr [rsi+12+rcx*4]
    lea rdx, [rdx+rdx*2]
    add rdx, rcx                    # the first pair of the section it does not reach
    cmp rdx, rax
    jl 31f
    inc ecx
    cmp ecx, 3
    jb 3b
    jmp 4f
31: mov ecx, V_SEC
    jmp .Ldl_blame
4:  cmp qword ptr [rbx+V_CONV*8], 4
    DLW V_CONV, ne
    mov r8, [rbx+V_S*8]             # r8 = S, r9 = G, r10 = T
    cmp r8, DN_MAXHW
    DLW V_S, a
    test r8d, 15
    DLW V_S, nz
    mov r9, [rbx+V_G*8]
    cmp r9, DN_MAXH
    DLW V_G, a
    mov r10, [rbx+V_T*8]
    cmp r10, DN_MAXH
    DLW V_T, a
    mov rax, r10
    xor edx, edx
    div r9
    test rdx, rdx
    DLW V_T, nz
    mov rax, r10
    imul rax, r8
    cmp rax, [rbx+V_I*8]
    DLW V_I, ne
    cmp rax, DN_MAXW
    DLW V_I, a
    mov [rdi+DM_I*8], rax
    lea rax, [r10+r9*2]
    imul rax, r8
    mov [rdi+DM_C*8], rax
    mov [rdi+DM_S*8], r8
    mov [rdi+DM_T*8], r10
    mov qword ptr [rdi+DM_4*8], 4
    mov rcx, [rdi+DM_Q*8]
    add rcx, rcx
    mov [rdi+DM_Q2*8], rcx
    imul rax, rax, 12               # a state
    add rax, ST_HEAD
    mov [rip+dl_mat], rax
    mov rcx, r10
    imul rcx, r8
    imul rcx, r8
    lea rax, [rax+rcx*4]
    mov [rip+dl_size], rax
    vcvtsi2ss xmm0, xmm0, r8
    vmovss xmm1, [rbx+V_EPS*8]
    vdivss xmm1, xmm1, xmm0
    vmovss [rip+dl_l2e], xmm1
    vsqrtss xmm0, xmm0, xmm0
    vmovss xmm1, [rip+dl_one]
    vdivss xmm0, xmm1, xmm0
    lea rax, [rip+dl_l2w]
5:  vmovss [rax+r8*4-4], xmm0
    dec r8
    jnz 5b
    mov rsi, [rbx+V_REC*8]          # which blocks are linear: a list of bools
    test rsi, rsi
    jz 7f
    cmp dword ptr [rsi], 7
    DLW V_REC, ne
    mov rax, [rbx+V_NB*8]
    cmp [rsi+4], rax
    DLW V_REC, ne
6:  cmp byte ptr [rsi+12+rax-1], 1
    sbb qword ptr [rip+dl_n], -1    # (+ 1 for a byte that is not 0)
    dec rax
    jnz 6b
    ret
7:  mov rcx, [rbx+V_FULL*8]         # or all but every n-th
    test rcx, rcx
    jnz 8f
    mov ecx, DL_FULL
    mov [rbx+V_FULL*8], rcx
8:  mov rax, [rbx+V_NB*8]
    xor edx, edx
    div rcx
    sub rax, [rbx+V_NB*8]
    neg rax
    mov [rip+dl_n], rax
    ret
.Ldl_blame:
    lea rsi, [rip+dl_keys]
    jmp dn_blame2

# Is block rdi linear?  -> ZF set = no.  Clobbers rax, rcx, rdx.
dl_is:
    cmp qword ptr [rip+dl_n], 0
    je 9f
    mov rcx, [rip+dn_v+V_REC*8]
    test rcx, rcx
    jz 1f
    cmp byte ptr [rcx+12+rdi], 0
    ret
1:  lea rax, [rdi+1]
    xor edx, edx
    div qword ptr [rip+dn_v+V_FULL*8]
    test rdx, rdx
9:  ret

# In dn_init: the tensors of block r13 -> rbx.  Clobbers rax, rcx, rdx, rdi.
dl_table:
    mov rdi, r13
    call dl_is
    lea rbx, [rip+dl_ftens]
    lea rax, [rip+dl_ltens]
    cmovnz rbx, rax
    ret

# The bytes of what stands at L_CK, and as many at L_CV, for block rdi: the keys (and values) as
# f16, or a state.  -> rdi.  Clobbers rax, rcx, rdx.
dl_room:
    call dl_is
    mov rdi, [rip+dl_size]
    jnz 1f
    mov rdi, [rip+dn_dim+DM_K*8]
    imul rdi, [rip+dn_ctx]
    add rdi, rdi
1:  ret

# In dn_init, behind the tensors of the block with the places r15: the weights of a linear one's
# convolution as four arrays.  Clobbers the caller-saved registers and rbx.
dl_conv:
    cmp qword ptr [rip+dl_n], 0
    je 9f
    cmp qword ptr [r15+X_DT*8], 0
    je 9f
    mov rdi, [rip+dn_dim+DM_C*8]
    shl rdi, 5                      # the weights as they are, and the arrays before them
    call alloc
    mov rbx, rax
    mov rdi, [r15+X_CONV*8]
    mov [r15+X_CONV*8], rbx
    mov rdx, [rip+dn_dim+DM_C*8]
    shl rdx, 4
    add rdx, rbx
    call tensor_f32
    mov rcx, [rip+dn_dim+DM_C*8]
    mov rsi, rcx
    shl rsi, 4
    add rsi, rbx
    lea rdx, [rcx*4]                # rdx = bytes of an array
    lea rdi, [rdx+rdx*2]
1:  mov eax, [rsi]
    mov [rbx], eax
    mov eax, [rsi+4]
    mov [rbx+rdx], eax
    mov eax, [rsi+8]
    mov [rbx+rdx*2], eax
    mov eax, [rsi+12]
    mov [rbx+rdi], eax
    add rsi, 16
    add rbx, 4
    dec rcx
    jnz 1b
9:  ret

# In dn_init: rax = the values the widest vector of a token has so far -> rax with those of this file.
# Also where no block is linear: the attention with a gate has two values for each of q.  Clobbers rcx.
dl_widest:
    mov rcx, [rip+dn_arch]
    test dword ptr [rcx+DN_NAME], DN_LIN
    jz 9f
    .irp at, DM_Q2, DM_C, DM_I
    mov rcx, [rip+dn_dim+\at*8]
    cmp rax, rcx
    cmovb rax, rcx
    .endr
    mov ecx, 2*DN_MAXH              # (dn_val: two numbers of every head)
    cmp rax, rcx
    cmovb rax, rcx
9:  ret

# ---- the states ----

# Before the block rbx reads the batch: its live state is made the one behind dn_past tokens.
# Clobbers rax, rcx, rdx, rsi, rdi.
dl_sync:
    mov rax, [rip+dn_past]
    mov rdi, [rbx+X_LIVE*8]
    mov rsi, [rbx+X_KEPT*8]
    cmp [rsi], rax                  # the tokens behind this place are read anew, maybe others:
    jbe 1f                          # a state that has read them is none any more
    mov qword ptr [rsi], -1
1:  cmp [rdi], rax
    je 9f
    mov rcx, [rip+dl_size]
    shr rcx, 3
    cmp [rsi], rax
    je 2f
    test rax, rax
    jnz 8f
    rep stosq                       # nothing read, position 0
9:  ret
2:  rep movsq
    ret
8:  lea rsi, [rip+dl_e_pos]
    jmp die

# Put the states behind dn_past tokens aside: a later batch may begin there.  (A live state that
# stands elsewhere was not used for this prompt yet: then the one put aside is that already.)
# Clobbers all caller-saved registers.
dl_keep:
    cmp qword ptr [rip+dl_n], 0
    je 9f
    push rbx
    push r12
    lea rbx, [rip+dn_lt]
    mov r12, [rip+dn_v+V_NB*8]
1:  cmp qword ptr [rbx+X_DT*8], 0
    je 2f
    mov rsi, [rbx+X_LIVE*8]
    mov rdi, [rbx+X_KEPT*8]
    mov rcx, [rip+dn_past]
    cmp [rsi], rcx
    jne 2f
    mov rcx, [rip+dl_size]
    shr rcx, 3
    rep movsq
2:  add rbx, 1 << L_SHIFT
    dec r12
    jnz 1b
    pop r12
    pop rbx
9:  ret

# From how many of rax tokens can a prompt go on that shares them with what a conversation has
# read?  rdi = the two addresses of each of its blocks (DS_KV, zzchat.s).  -> rax: with linear
# blocks the position of one of the two states, or 0.  Clobbers rcx, rdx, rdi.
dl_legal:
    cmp qword ptr [rip+dl_n], 0
    je 9f
    lea rdx, [rip+dn_lt]            # the first linear block: the states of the others are as old
1:  cmp qword ptr [rdx+X_DT*8], 0
    jne 2f
    add rdx, 1 << L_SHIFT
    add rdi, 16
    jmp 1b
2:  mov rcx, rax
    mov rdx, [rdi]
    mov rax, [rdx]
    cmp rax, rcx
    jbe 3f
    xor eax, eax
3:  mov rdx, [rdi+8]
    mov rdx, [rdx]
    cmp rdx, rcx
    ja 9f
    cmp rax, rdx
    cmovb rax, rdx
9:  ret

# -> rax = the bytes of all that a conversation keeps for its blocks.  Clobbers rcx, rdx, rdi.
dl_place:
    push rbx
    push r12
    xor ebx, ebx
    xor r12d, r12d
1:  mov rdi, r12
    call dl_room
    lea rbx, [rbx+rdi*2]
    inc r12
    cmp r12, [rip+dn_v+V_NB*8]
    jb 1b
    mov rax, rbx
    pop r12
    pop rbx
    ret

# ---- the pass ----

# In dn_attn: rbx = the block -> eax = 0 for the attention of the other architectures, 1 with a
# gate, 2 linear.  Clobbers rcx.
dl_sort:
    xor eax, eax
    mov rcx, [rip+dn_arch]
    test dword ptr [rcx+DN_NAME], DN_LIN
    jz 9f
    inc eax
    cmp qword ptr [rbx+X_DT*8], 0
    je 9f
    inc eax
9:  ret

# Zeros behind the rcx values at rsi, a multiple of 8, up to one of 256: a product with Q8_0 rows
# may read them, and a block of the other kind has written there.  Clobbers rcx, ymm0.
dl_tail:
    vxorps xmm0, xmm0, xmm0
1:  test cl, cl
    jz 9f
    vmovups [rsi+rcx*4], ymm0
    add rcx, 8
    jmp 1b
9:  ret

# dn_each, a block with attention: the heads of q of token r12 one after the other, their gates
# to dn_u; then as the other architectures.
# Clobbers all caller-saved registers, r13, r14 and r15.
dl_qkv:
    TOK rsi, dn_q
    TOK rdi, dn_u
    mov rdx, rsi                    # q goes to rdx, over what has been read
    mov rcx, [rip+dn_v+V_H*8]
    mov r8, [rip+dn_dim+DM_H*8]
    shl r8, 2                       # r8 = bytes of a head
1:  lea r9, [rsi+r8]
    xor eax, eax
2:  vmovups ymm0, [rsi+rax]
    vmovups ymm1, [r9+rax]
    vmovups [rdx+rax], ymm0
    vmovups [rdi+rax], ymm1
    add rax, 32
    cmp rax, r8
    jb 2b
    lea rsi, [rsi+r8*2]
    add rdx, r8
    add rdi, r8
    dec rcx
    jnz 1b
    jmp dn_qkv

# dn_each, behind the heads: what they have read times sigmoid(gate).
# Of the general registers it clobbers rax, rcx, rdx, rsi.
dl_gate:
    TOK rsi, dn_u
    mov rcx, [rip+dn_dim+DM_Q*8]
    call vec_sigmoid
    TOK rsi, dn_o
    TOK rdx, dn_u
    mov rcx, [rip+dn_dim+DM_Q*8]
    call vec_mul
    TOK rsi, dn_o
    mov rcx, [rip+dn_dim+DM_Q*8]
    jmp dl_tail

# From dn_attn with a linear block rbx, whose input is in dn_x: up to the vectors for its last
# matrix in dn_o.  Goes on at dn_aout, with the stack as dn_attn left it (rbx on top, r13), which
# returns to the caller of dn_attn.  Clobbers all caller-saved registers, rbx, r12.
dl_linear:
    call dl_sync
    mov rdi, [rbx+X_QKV*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_q]
    mov rcx, [rip+dn_st]
    call dn_mul
    mov rdi, [rbx+X_Z*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_u]
    mov rcx, [rip+dn_st]
    call dn_mul_same
    mov rdi, [rbx+X_ALPHA*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_val]
    mov rcx, [rip+dn_st]
    call dn_mul_same
    mov rdi, [rbx+X_BETA*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_val]
    add rdx, DL_BETA
    mov rcx, [rip+dn_st]
    call dn_mul_same
    lea rdi, [rip+dl_heads]
    call dn_each
    lea rdi, [rip+dl_delta]
    call pool_run
    lea rdi, [rip+dl_out]
    call dn_each
    mov rbx, [rip+dn_lcur]
    call dl_window
    jmp dn_aout

# The three last u, and the position: the state has read the batch.  rbx = the block.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
dl_window:
    mov r8, [rbx+X_LIVE*8]
    mov rax, [rip+dn_t]
    add [r8], rax
    lea rdi, [r8+ST_HEAD]
    mov r9, [rip+dn_dim+DM_C*8]
    shl r9, 2                       # r9 = bytes of one
    xor edx, edx
1:  lea rcx, [rdx+rax-3]            # the new one is a token of the batch, or an old one
    mov rsi, rcx
    imul rsi, [rip+dn_st]
    add rsi, [rip+dn_q]
    test rcx, rcx
    jns 2f
    lea rsi, [rdx+rax]
    imul rsi, r9
    lea rsi, [r8+rsi+ST_HEAD]
2:  mov rcx, r9
    rep movsb
    inc edx
    cmp edx, 3
    jb 1b
    ret

# dn_each: q, k and v of token r12 -> dn_k, and exp(a softplus(alpha + dt)) and sigmoid(beta) of
# every head -> dn_val.
dl_heads:
    push rbx
    mov r13, [rip+dn_dim+DM_C*8]
    shl r13, 2                      # r13 = bytes of the channels
    .irp i, 0, 1, 2, 3
    lea rax, [r12+\i-3]             # u of three tokens before, or of the state
    mov rcx, rax
    imul rcx, [rip+dn_st]
    add rcx, [rip+dn_q]
    test rax, rax
    jns 1f
    lea rcx, [rax+3]
    imul rcx, r13
    add rcx, [rbx+X_LIVE*8]
    add rcx, ST_HEAD
1:
    .if \i == 0
    mov rsi, rcx
    .elseif \i == 1
    mov rdi, rcx
    .elseif \i == 2
    mov r8, rcx
    .else
    mov r9, rcx
    .endif
    .endr
    mov r10, [rbx+X_CONV*8]
    lea r11, [r10+r13]
    lea r14, [r10+r13*2]
    lea r15, [r11+r13*2]
    TOK rdx, dn_k
    xor eax, eax
2:  vmovups ymm0, [rsi+rax]
    vmovups ymm1, [rdi+rax]
    vmovups ymm2, [r8+rax]
    vmovups ymm3, [r9+rax]
    vmulps ymm0, ymm0, [r10+rax]
    vmulps ymm1, ymm1, [r11+rax]
    vmulps ymm2, ymm2, [r14+rax]
    vmulps ymm3, ymm3, [r15+rax]
    vaddps ymm0, ymm0, ymm1
    vaddps ymm0, ymm0, ymm2
    vaddps ymm0, ymm0, ymm3
    vmovups [rdx+rax], ymm0
    add rax, 32
    cmp rax, r13
    jb 2b
    mov rsi, rdx
    mov rcx, [rip+dn_dim+DM_C*8]
    call vec_silu
    TOK r13, dn_k                   # q and k: x / sqrt(sum x^2 + eps)
    mov r14, [rip+dn_v+V_G*8]
    add r14, r14
    mov r15, [rip+dn_dim+DM_S*8]
3:  mov rsi, r13
    mov rdx, r13
    mov rcx, r15
    lea r8, [rip+dl_l2w]
    vmovss xmm0, [rip+dl_l2e]
    call rms_norm
    lea r13, [r13+r15*4]
    dec r14
    jnz 3b
    TOK r13, dn_val
    lea rsi, [r13+DL_BETA]
    mov rcx, [rip+dn_dim+DM_T*8]
    call vec_sigmoid
    mov r14, [rbx+X_DT*8]
    mov r15, [rbx+X_A*8]
    xor ebx, ebx
4:  vmovss xmm0, [r13+rbx*4]
    vaddss xmm0, xmm0, [r14+rbx*4]
    call softplusf
    vmulss xmm0, xmm0, [r15+rbx*4]
    call expf
    vmovss [r13+rbx*4], xmm0
    inc rbx
    cmp rbx, [rip+dn_dim+DM_T*8]
    jb 4b
    pop rbx
    ret

# Job of a thread (rdi = its index): its share of the rows of all matrices, two rows at a time,
# each with every token of the batch in turn.  M and y are rows of S values, k and q are read
# once for each step: u = row . k as it was, then the new row and its product with q.
dl_delta:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    mov rsi, rdi
    mov rdi, [rip+dn_dim+DM_I*8]
    shr rdi, 1
    mov rcx, [rip+pool_n]
    call part_range
    lea rbx, [rax*2]                # rbx = head * S + row
    add rdx, rdx
    mov [rsp], rdx
    mov r14, [rip+dn_dim+DM_S*8]
    shl r14, 2                      # r14 = bytes of a row
    mov r13, rbx
    imul r13, r14
    add r13, [rip+dl_mat]
    mov rax, [rip+dn_lcur]
    add r13, [rax+X_LIVE*8]         # r13 = the row
.Ldl_rows:
    cmp rbx, [rsp]
    jae .Ldl_done
    mov rax, rbx
    xor edx, edx
    div qword ptr [rip+dn_dim+DM_S*8]
    mov r11, rax                    # the head,
    xor edx, edx
    div qword ptr [rip+dn_v+V_G*8]
    imul rdx, r14                   # that of q and k
    mov rsi, [rip+dn_k]
    mov r9, [rip+dn_v+V_G*8]
    imul r9, r14
    lea rcx, [rsi+r9]
    lea r9, [rsi+r9*2]
    lea r9, [r9+rbx*4]              # r9 = v,
    add rsi, rdx                    # rsi = q,
    lea rdi, [rcx+rdx]              # rdi = k,
    mov r10, [rip+dn_o]
    lea r10, [r10+rbx*4]            # r10 = y,
    shl r11, 2
    add r11, [rip+dn_val]           # r11 = what is kept of M, DL_BETA behind it beta: of the token
    lea r15, [r13+r14]              # r15 = the second row
    mov r12, [rip+dn_t]
    mov rbp, [rip+dn_st]
1:  vxorps xmm0, xmm0, xmm0
    vxorps xmm1, xmm1, xmm1
    vxorps xmm2, xmm2, xmm2
    vxorps xmm3, xmm3, xmm3
    xor eax, eax
2:  vmovups ymm4, [rdi+rax]
    vmovups ymm5, [rdi+rax+32]
    vmulps ymm6, ymm4, [r13+rax]
    vmulps ymm7, ymm5, [r13+rax+32]
    vmulps ymm8, ymm4, [r15+rax]
    vmulps ymm9, ymm5, [r15+rax+32]
    vaddps ymm0, ymm0, ymm6
    vaddps ymm1, ymm1, ymm7
    vaddps ymm2, ymm2, ymm8
    vaddps ymm3, ymm3, ymm9
    add rax, 64
    cmp rax, r14
    jb 2b
    vaddps ymm0, ymm0, ymm1
    vaddps ymm2, ymm2, ymm3
    vhaddps ymm0, ymm0, ymm2
    vhaddps ymm0, ymm0, ymm0
    vextractf128 xmm1, ymm0, 1
    vaddps xmm0, xmm0, xmm1         # the two sums
    vbroadcastss ymm13, [r11]
    vmulps xmm0, xmm0, xmm13
    vmovsd xmm1, qword ptr [r9]
    vsubps xmm0, xmm1, xmm0
    vbroadcastss xmm1, [r11+DL_BETA]
    vmulps xmm0, xmm0, xmm1
    vshufps xmm15, xmm0, xmm0, 0x55 # what is added of k to the second row,
    vinsertf128 ymm15, ymm15, xmm15, 1
    vshufps xmm14, xmm0, xmm0, 0    # and to the first
    vinsertf128 ymm14, ymm14, xmm14, 1
    vxorps xmm0, xmm0, xmm0
    vxorps xmm1, xmm1, xmm1
    vxorps xmm2, xmm2, xmm2
    vxorps xmm3, xmm3, xmm3
    xor eax, eax
3:  .irp part, 0, 32
    vmovups ymm4, [rdi+rax+\part]
    vmovups ymm5, [rsi+rax+\part]
    vmulps ymm6, ymm13, [r13+rax+\part]
    vmulps ymm7, ymm4, ymm14
    vmulps ymm8, ymm13, [r15+rax+\part]
    vmulps ymm9, ymm4, ymm15
    vaddps ymm6, ymm6, ymm7
    vaddps ymm8, ymm8, ymm9
    vmovups [r13+rax+\part], ymm6
    vmovups [r15+rax+\part], ymm8
    vmulps ymm6, ymm6, ymm5
    vmulps ymm8, ymm8, ymm5
    .if \part == 0
    vaddps ymm0, ymm0, ymm6
    vaddps ymm2, ymm2, ymm8
    .else
    vaddps ymm1, ymm1, ymm6
    vaddps ymm3, ymm3, ymm8
    .endif
    .endr
    add rax, 64
    cmp rax, r14
    jb 3b
    vaddps ymm0, ymm0, ymm1
    vaddps ymm2, ymm2, ymm3
    vhaddps ymm0, ymm0, ymm2
    vhaddps ymm0, ymm0, ymm0
    vextractf128 xmm1, ymm0, 1
    vaddps xmm0, xmm0, xmm1
    vbroadcastss xmm1, [rip+dl_l2w]
    vmulps xmm0, xmm0, xmm1
    vmovlps [r10], xmm0
    add rsi, rbp                    # the next token
    add rdi, rbp
    add r9, rbp
    add r10, rbp
    add r11, rbp
    dec r12
    jnz 1b
    add rbx, 2
    lea r13, [r13+r14*2]
    jmp .Ldl_rows
.Ldl_done:
    vzeroupper
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# dn_each: the heads of token r12 in dn_o, each with its norm, times silu(z).
dl_out:
    TOK r13, dn_o
    mov r14, [rip+dn_dim+DM_T*8]
1:  mov rsi, r13
    mov rdx, r13
    mov rcx, [rip+dn_dim+DM_S*8]
    mov r8, [rbx+X_NORM*8]
    vmovss xmm0, [rip+dn_v+V_EPS*8]
    lea r13, [r13+rcx*4]
    call rms_norm
    dec r14
    jnz 1b
    TOK rsi, dn_u
    mov rcx, [rip+dn_dim+DM_I*8]
    call vec_silu
    TOK rsi, dn_o
    TOK rdx, dn_u
    mov rcx, [rip+dn_dim+DM_I*8]
    call vec_mul
    TOK rsi, dn_o
    mov rcx, [rip+dn_dim+DM_I*8]
    jmp dl_tail
