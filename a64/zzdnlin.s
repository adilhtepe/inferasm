# AArch64.  Written by tools/a64/port.py from src/zzdnlin.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Linear attention for the pass of zzdense.s: the architecture qwen35 (dense.inc: DN_LIN), whose
# blocks are of two kinds.  Some have the attention of the other architectures, with a gate for
# every value it gives (attn_q has a head of q and its gate, one after the other) and with rope on
# a part of a head.  The rest have linear attention (a gated delta net):
# u = qkv x;  c = silu(w0 u[t-3] + w1 u[t-2] + w2 u[t-1] + w3 u[t]), channel by channel;
# q, k = G heads each of c, scaled to the length 1;  v = T heads of it, all S wide;
# for head h with q and k of head h mod G:  M = M exp(a softplus(alpha x + dt));
# M += sigmoid(beta x) (v - M k) k';  y = M q / sqrt S;
# and what is added is  out (norm(y) silu(z x)),  the norm over a head.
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
.equ DN_NUMBERS, 1                  // of dense.inc the numbers alone
.include "dense.inc"

# The places of a linear block in dn_lt: those of the other tensors under other names.
.equ X_QKV, L_Q
.equ X_Z, L_K
.equ X_ALPHA, L_V
.equ X_OUT, L_O                     // (dn_attn multiplies with it)
.equ X_BETA, L_QB
.equ X_A, L_KB
.equ X_DT, L_VB                     // never 0 in a linear block, always in one that is not
.equ X_CONV, L_QN                   // f32: w0 of every channel, then w1, w2, w3
.equ X_NORM, L_KN
.equ X_LIVE, L_CK                   // the state,
.equ X_KEPT, L_CV                   // and the one put aside
.equ ST_HEAD, 64                    // a state: its position (u64), at 64 the three u, the oldest
# first, then the matrices, a row for every value of v
.equ DL_BETA, DN_MAXH*4             // in dn_val: exp(..) of every head, from here on beta
.equ DL_FULL, 4                     // without another word every fourth block has attention

.section zvars,"aw",@nobits
.balign 16
dl_vars:
dl_l2w:
    .skip DN_MAXHW*4                // 1 / sqrt S, S times
dl_n:
    .skip 8                         // the linear blocks: 0 with the other architectures
dl_size:
    .skip 8                         // bytes of a state
dl_mat:
    .skip 8                         // where its matrices begin
dl_l2e:
    .skip 8                         // f32: eps / S
    .skip 4096-(.-dl_vars)          // a whole page, as zzdense.s has it

.section zcode,"ax",@progbits
.globl dl_params, dl_table, dl_room, dl_conv, dl_widest, dl_sort, dl_linear, dl_qkv, dl_gate
.globl dl_keys, dl_n, dl_keep, dl_legal, dl_place

dl_keys:
                                    // after "<architecture>.", beside dn_keys
    DN_KEY "ssm.conv_kernel", DK_INT, V_CONV, 1
    DN_KEY "ssm.state_size", DK_INT, V_S, 1
    DN_KEY "ssm.group_count", DK_INT, V_G, 1
    DN_KEY "ssm.time_step_rank", DK_INT, V_T, 1
    DN_KEY "ssm.inner_size", DK_INT, V_I, 1
    DN_KEY "rope.dimension_sections", DK_ARR, V_SEC, 1
    DN_KEY "attention.recurrent_layers", DK_ARR, V_REC
    DN_KEY "full_attention_interval", DK_INT, V_FULL
    .skip DN_KSIZE

dl_ftens:
                                    // after "blk.<block>.", a block with attention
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
dl_ltens:
                                    // and a linear one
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
dl_one:
    .float 1.0

# \reg = the vector of token r12 in \base.

# ---- the model ----

# At the end of dn_params, with DN_LIN: rbx = dn_v.  Checks the numbers of dl_keys and sets the
# extents that follow from them.  Clobbers every register but rbx and rsp.
.balign 4
dl_params:
    LA rsi, dl_keys                 // what has to be there
1:  ldrb t0w, [rsi]
    cbz t0w, 2f
    ldrb eax, [rsi, #1]
    ldrb t0w, [rsi, #2]
    cmp t0w, #0
    add rsi, rsi, #DN_KSIZE
    b.eq 1b
    ldr t0, [rbx, rax, lsl #3]
    cbnz t0, 1b
    mov ecx, eax
    b .Ldl_blame
2:  LA rdi, dn_dim
    ldr rax, [rbx, #(V_ROT*8)]      // rope: the beginning of a head, or all of it
    cmp rax, #0
    ldr t0, [rbx, #(V_KL*8)]
    csel rax, t0, rax, eq
    ldr t0, [rbx, #(V_KL*8)]
    cmp rax, t0
    mov ecx, #V_ROT
    b.hi dn_blame
    tst eax, #15
    b.ne dn_blame
    lsr eax, eax, #1
    str rax, [rdi, #(DM_R*8)]
    ldr rsi, [rbx, #(V_SEC*8)]      // Pair i has the position of section i mod 3 (time, height,
    ldr t0w, [rsi]                  // width) as far as that section reaches: for text they are
    cmp t0w, #5
    // DLW V_SEC, ne  // one number.  A pair no section reaches would not turn.
    mov ecx, #V_SEC
    b.ne .Ldl_blame
    ldr t0, [rsi, #4]
    cmp t0, #4
    // DLW V_SEC, ne
    mov ecx, #V_SEC
    b.ne .Ldl_blame
    mov ecx, #0
3:  add t0, rsi, rcx, lsl #2
    ldrsw rdx, [t0, #12]
    add rdx, rdx, rdx, lsl #1
    add rdx, rdx, rcx               // the first pair of the section it does not reach
    cmp rdx, rax
    b.lt 31f
    add ecx, ecx, #1
    cmp ecx, #3
    b.lo 3b
    b 4f
31: mov ecx, #V_SEC
    b .Ldl_blame
4:  ldr t0, [rbx, #(V_CONV*8)]
    cmp t0, #4
    // DLW V_CONV, ne
    mov ecx, #V_CONV
    b.ne .Ldl_blame
    ldr r8, [rbx, #(V_S*8)]         // r8 = S, r9 = G, r10 = T
    cmp r8, #DN_MAXHW
    // DLW V_S, a
    mov ecx, #V_S
    b.hi .Ldl_blame
    tst r8d, #15
    // DLW V_S, nz
    mov ecx, #V_S
    b.ne .Ldl_blame
    ldr r9, [rbx, #(V_G*8)]
    cmp r9, #DN_MAXH
    // DLW V_G, a
    mov ecx, #V_G
    b.hi .Ldl_blame
    ldr r10, [rbx, #(V_T*8)]
    cmp r10, #DN_MAXH
    // DLW V_T, a
    mov ecx, #V_T
    b.hi .Ldl_blame
    mov rax, r10
    mov edx, #0
    udiv t0, rax, r9
    msub rdx, t0, r9, rax
    cmp rdx, #0
    // DLW V_T, nz
    mov ecx, #V_T
    b.ne .Ldl_blame
    mov rax, r10
    mul rax, rax, r8
    ldr t0, [rbx, #(V_I*8)]
    cmp rax, t0
    // DLW V_I, ne
    mov ecx, #V_I
    b.ne .Ldl_blame
    cmp rax, #32768
    // DLW V_I, a
    mov ecx, #V_I
    b.hi .Ldl_blame
    str rax, [rdi, #(DM_I*8)]
    add rax, r10, r9, lsl #1
    mul rax, rax, r8
    str rax, [rdi, #(DM_C*8)]
    str r8, [rdi, #(DM_S*8)]
    str r10, [rdi, #(DM_T*8)]
    mov t0, #4
    str t0, [rdi, #(DM_4*8)]
    ldr rcx, [rdi, #(DM_Q*8)]
    add rcx, rcx, rcx
    str rcx, [rdi, #(DM_Q2*8)]
    mov t0, #12                     // a state
    mul rax, rax, t0
    add rax, rax, #ST_HEAD
    adrp t0, dl_mat
    str rax, [t0, :lo12:dl_mat]
    mov rcx, r10
    mul rcx, rcx, r8
    mul rcx, rcx, r8
    add rax, rax, rcx, lsl #2
    adrp t0, dl_size
    str rax, [t0, :lo12:dl_size]
    scvtf s0, r8
    ldr s1, [rbx, #(V_EPS*8)]
    fdiv s1, s1, s0
    adrp t0, dl_l2e
    str s1, [t0, :lo12:dl_l2e]
    fsqrt s0, s0
    adrp t0, dl_one
    ldr s1, [t0, :lo12:dl_one]
    fdiv s0, s1, s0
    LA rax, dl_l2w
5:  add t0, rax, r8, lsl #2
    str s0, [t0, #-4]
    subs r8, r8, #1
    b.ne 5b
    ldr rsi, [rbx, #(V_REC*8)]      // which blocks are linear: a list of bools
    cbz rsi, 7f
    ldr t0w, [rsi]
    cmp t0w, #7
    // DLW V_REC, ne
    mov ecx, #V_REC
    b.ne .Ldl_blame
    ldr rax, [rbx]
    ldr t0, [rsi, #4]
    cmp t0, rax
    // DLW V_REC, ne
    mov ecx, #V_REC
    b.ne .Ldl_blame
6:  add t1, rsi, rax
    ldrb t0w, [t1, #(12-1)]
    cmp t0w, #1
    adrp t1, dl_n                   // (+ 1 for a byte that is not 0)
    ldr t0, [t1, :lo12:dl_n]
    cinc t0, t0, hs
    adrp t2, dl_n
    str t0, [t2, :lo12:dl_n]
    subs rax, rax, #1
    b.ne 6b
    ret
7:  ldr rcx, [rbx, #(V_FULL*8)]     // or all but every n-th
    cbnz rcx, 8f
    mov ecx, #DL_FULL
    str rcx, [rbx, #(V_FULL*8)]
8:  ldr rax, [rbx]
    mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    ldr t0, [rbx]
    sub rax, rax, t0
    neg rax, rax
    adrp t0, dl_n
    str rax, [t0, :lo12:dl_n]
    ret
.Ldl_blame:
    LA rsi, dl_keys
    b dn_blame2

# Is block rdi linear?  -> ZF set = no.  Clobbers rax, rcx, rdx.
dl_is:
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    cmp t0, #0
    b.eq 9f
    adrp t0, dn_v+V_REC*8
    ldr rcx, [t0, :lo12:dn_v+V_REC*8]
    cbz rcx, 1f
    add t1, rcx, rdi
    ldrb t0w, [t1, #12]
    cmp t0w, #0
    ret
1:  add rax, rdi, #1
    mov edx, #0
    adrp t1, dn_v+V_FULL*8
    ldr t0, [t1, :lo12:dn_v+V_FULL*8]
    udiv t2, rax, t0
    msub rdx, t2, t0, rax
    mov rax, t2
    cmp rdx, #0
9:  ret

# In dn_init: the tensors of block r13 -> rbx.  Clobbers rax, rcx, rdx, rdi.
dl_table:
    PUSH x30
    mov rdi, r13
    bl dl_is
    LA rbx, dl_ftens
    LA rax, dl_ltens
    csel rbx, rax, rbx, ne
    POP x30
    ret

# The bytes of what stands at L_CK, and as many at L_CV, for block rdi: the keys (and values) as
# f16, or a state.  -> rdi.  Clobbers rax, rcx, rdx.
dl_room:
    PUSH x30
    bl dl_is
    adrp t0, dl_size
    ldr rdi, [t0, :lo12:dl_size]
    b.ne 1f
    adrp t0, dn_dim+DM_K*8
    ldr rdi, [t0, :lo12:dn_dim+DM_K*8]
    adrp t1, dn_ctx
    ldr t0, [t1, :lo12:dn_ctx]
    mul rdi, rdi, t0
    add rdi, rdi, rdi
1:  POP x30
    ret

# In dn_init, behind the tensors of the block with the places r15: the weights of a linear one's
# convolution as four arrays.  Clobbers the caller-saved registers and rbx.
dl_conv:
    PUSH x30
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    cbz t0, 9f
    ldr t0, [r15, #(X_DT*8)]
    cbz t0, 9f
    adrp t0, dn_dim+DM_C*8
    ldr rdi, [t0, :lo12:dn_dim+DM_C*8]
    lsl rdi, rdi, #5                // the weights as they are, and the arrays before them
    bl alloc
    mov rbx, rax
    ldr rdi, [r15, #(X_CONV*8)]
    str rbx, [r15, #(X_CONV*8)]
    adrp t0, dn_dim+DM_C*8
    ldr rdx, [t0, :lo12:dn_dim+DM_C*8]
    lsl rdx, rdx, #4
    add rdx, rdx, rbx
    bl tensor_f32
    adrp t0, dn_dim+DM_C*8
    ldr rcx, [t0, :lo12:dn_dim+DM_C*8]
    mov rsi, rcx
    lsl rsi, rsi, #4
    add rsi, rsi, rbx
    lsl rdx, rcx, #2                // rdx = bytes of an array
    add rdi, rdx, rdx, lsl #1
1:  ldr eax, [rsi]
    str eax, [rbx]
    ldr eax, [rsi, #4]
    str eax, [rbx, rdx]
    ldr eax, [rsi, #8]
    add t0, rbx, rdx, lsl #1
    str eax, [t0]
    ldr eax, [rsi, #12]
    str eax, [rbx, rdi]
    add rsi, rsi, #16
    add rbx, rbx, #4
    subs rcx, rcx, #1
    b.ne 1b
9:  POP x30
    ret

# In dn_init: rax = the values the widest vector of a token has so far -> rax with those of this file.
# Also where no block is linear: the attention with a gate has two values for each of q.  Clobbers rcx.
dl_widest:
    adrp t0, dn_arch
    ldr rcx, [t0, :lo12:dn_arch]
    ldr t0w, [rcx, #DN_NAME]
    tbz t0w, #11, 9f
    adrp t0, dn_dim+DM_Q2*8
    ldr rcx, [t0, :lo12:dn_dim+DM_Q2*8]
    cmp rax, rcx
    csel rax, rcx, rax, lo
    adrp t0, dn_dim+DM_C*8
    ldr rcx, [t0, :lo12:dn_dim+DM_C*8]
    cmp rax, rcx
    csel rax, rcx, rax, lo
    adrp t0, dn_dim+DM_I*8
    ldr rcx, [t0, :lo12:dn_dim+DM_I*8]
    cmp rax, rcx
    csel rax, rcx, rax, lo
    mov ecx, #(2*DN_MAXH)           // (dn_val: two numbers of every head)
    cmp rax, rcx
    csel rax, rcx, rax, lo
9:  ret

# ---- the states ----

# Before the block rbx reads the batch: its live state is made the one behind dn_past tokens.
# Clobbers rax, rcx, rdx, rsi, rdi.
dl_sync:
    adrp t0, dn_past
    ldr rax, [t0, :lo12:dn_past]
    ldr rdi, [rbx, #(X_LIVE*8)]
    ldr rsi, [rbx, #(X_KEPT*8)]
    ldr t0, [rsi]                   // the tokens behind this place are read anew, maybe others:
    cmp t0, rax
    b.ls 1f                         // a state that has read them is none any more
    mov t0, #-1
    str t0, [rsi]
1:  ldr t0, [rdi]
    cmp t0, rax
    b.eq 9f
    adrp t0, dl_size
    ldr rcx, [t0, :lo12:dl_size]
    lsr rcx, rcx, #3
    ldr t0, [rsi]
    cmp t0, rax
    b.eq 2f
    cbnz rax, 8f
    REP_STOSQ                       // nothing read, position 0
9:  ret
2:  REP_MOVSQ
    ret
8:  LA rsi, dl_e_pos
    b die

# Put the states behind dn_past tokens aside: a later batch may begin there.  (A live state that
# stands elsewhere was not used for this prompt yet: then the one put aside is that already.)
# Clobbers all caller-saved registers.
dl_keep:
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    cbz t0, 9f
    PUSH rbx
    PUSH r12
    LA rbx, dn_lt
    adrp t0, dn_v+V_NB*8
    ldr r12, [t0, :lo12:dn_v+V_NB*8]
1:  ldr t0, [rbx, #(X_DT*8)]
    cbz t0, 2f
    ldr rsi, [rbx, #(X_LIVE*8)]
    ldr rdi, [rbx, #(X_KEPT*8)]
    adrp t0, dn_past
    ldr rcx, [t0, :lo12:dn_past]
    ldr t0, [rsi]
    cmp t0, rcx
    b.ne 2f
    adrp t0, dl_size
    ldr rcx, [t0, :lo12:dl_size]
    lsr rcx, rcx, #3
    REP_MOVSQ
2:  add rbx, rbx, #(1 << L_SHIFT)
    subs r12, r12, #1
    b.ne 1b
    POP r12
    POP rbx
9:  ret

# From how many of rax tokens can a prompt go on that shares them with what a conversation has
# read?  rdi = the two addresses of each of its blocks (DS_KV, zzchat.s).  -> rax: with linear
# blocks the position of one of the two states, or 0.  Clobbers rcx, rdx, rdi.
dl_legal:
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    cbz t0, 9f
    LA rdx, dn_lt                   // the first linear block: the states of the others are as old
1:  ldr t0, [rdx, #(X_DT*8)]
    cbnz t0, 2f
    add rdx, rdx, #(1 << L_SHIFT)
    add rdi, rdi, #16
    b 1b
2:  mov rcx, rax
    ldr rdx, [rdi]
    ldr rax, [rdx]
    cmp rax, rcx
    b.ls 3f
    mov eax, #0
3:  ldr rdx, [rdi, #8]
    ldr rdx, [rdx]
    cmp rdx, rcx
    b.hi 9f
    cmp rax, rdx
    csel rax, rdx, rax, lo
9:  ret

# -> rax = the bytes of all that a conversation keeps for its blocks.  Clobbers rcx, rdx, rdi.
dl_place:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov ebx, #0
    mov r12d, #0
1:  mov rdi, r12
    bl dl_room
    add rbx, rbx, rdi, lsl #1
    add r12, r12, #1
    adrp t1, dn_v+V_NB*8
    ldr t0, [t1, :lo12:dn_v+V_NB*8]
    cmp r12, t0
    b.lo 1b
    mov rax, rbx
    POP r12
    POP rbx
    POP x30
    ret

# ---- the pass ----

# In dn_attn: rbx = the block -> eax = 0 for the attention of the other architectures, 1 with a
# gate, 2 linear.  Clobbers rcx.
dl_sort:
    mov eax, #0
    adrp t0, dn_arch
    ldr rcx, [t0, :lo12:dn_arch]
    ldr t0w, [rcx, #DN_NAME]
    tbz t0w, #11, 9f
    add eax, eax, #1
    ldr t0, [rbx, #(X_DT*8)]
    cbz t0, 9f
    add eax, eax, #1
9:  ret

# Zeros behind the rcx values at rsi, a multiple of 8, up to one of 256: a product with Q8_0 rows
# may read them, and a block of the other kind has written there.  Clobbers rcx, ymm0.
dl_tail:
    movi v0.4s, #0
    movi v16.4s, #0
1:  uxtb t0w, ecx
    cbz t0w, 9f
    add t0, rsi, rcx, lsl #2
    stp q0, q16, [t0]
    add rcx, rcx, #8
    b 1b
9:  POP x30
    ret

# dn_each, a block with attention: the heads of q of token r12 one after the other, their gates
# to dn_u; then as the other architectures.
# Clobbers all caller-saved registers, r13, r14 and r15.
dl_qkv:
    // TOK rsi, dn_q
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_q
    ldr t0, [t1, :lo12:dn_q]
    add rsi, rsi, t0
    // TOK rdi, dn_u
    mov rdi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdi, rdi, t0
    adrp t1, dn_u
    ldr t0, [t1, :lo12:dn_u]
    add rdi, rdi, t0
    mov rdx, rsi                    // q goes to rdx, over what has been read
    adrp t0, dn_v+V_H*8
    ldr rcx, [t0, :lo12:dn_v+V_H*8]
    adrp t0, dn_dim+DM_H*8
    ldr r8, [t0, :lo12:dn_dim+DM_H*8]
    lsl r8, r8, #2                  // r8 = bytes of a head
1:  add r9, rsi, r8
    mov eax, #0
2:  add t0, rsi, rax
    ldp q0, q16, [t0]
    add t0, r9, rax
    ldp q1, q17, [t0]
    add t0, rdx, rax
    stp q0, q16, [t0]
    add t0, rdi, rax
    stp q1, q17, [t0]
    add rax, rax, #32
    cmp rax, r8
    b.lo 2b
    add rsi, rsi, r8, lsl #1
    add rdx, rdx, r8
    add rdi, rdi, r8
    subs rcx, rcx, #1
    b.ne 1b
    b dn_qkv

# dn_each, behind the heads: what they have read times sigmoid(gate).
# Of the general registers it clobbers rax, rcx, rdx, rsi.
dl_gate:
    PUSH x30
    // TOK rsi, dn_u
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_u
    ldr t0, [t1, :lo12:dn_u]
    add rsi, rsi, t0
    adrp t0, dn_dim+DM_Q*8
    ldr rcx, [t0, :lo12:dn_dim+DM_Q*8]
    bl vec_sigmoid
    // TOK rsi, dn_o
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_o
    ldr t0, [t1, :lo12:dn_o]
    add rsi, rsi, t0
    // TOK rdx, dn_u
    mov rdx, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdx, rdx, t0
    adrp t1, dn_u
    ldr t0, [t1, :lo12:dn_u]
    add rdx, rdx, t0
    adrp t0, dn_dim+DM_Q*8
    ldr rcx, [t0, :lo12:dn_dim+DM_Q*8]
    bl vec_mul
    // TOK rsi, dn_o
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_o
    ldr t0, [t1, :lo12:dn_o]
    add rsi, rsi, t0
    adrp t0, dn_dim+DM_Q*8
    ldr rcx, [t0, :lo12:dn_dim+DM_Q*8]
    b dl_tail

# From dn_attn with a linear block rbx, whose input is in dn_x: up to the vectors for its last
# matrix in dn_o.  Goes on at dn_aout, with the stack as dn_attn left it (rbx on top, r13), which
# returns to the caller of dn_attn.  Clobbers all caller-saved registers, rbx, r12.
dl_linear:
    bl dl_sync
    ldr rdi, [rbx, #(X_QKV*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_q
    ldr rdx, [t0, :lo12:dn_q]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul
    ldr rdi, [rbx, #(X_Z*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_u
    ldr rdx, [t0, :lo12:dn_u]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul_same
    ldr rdi, [rbx, #(X_ALPHA*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_val
    ldr rdx, [t0, :lo12:dn_val]
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul_same
    ldr rdi, [rbx, #(X_BETA*8)]
    adrp t0, dn_x
    ldr rsi, [t0, :lo12:dn_x]
    adrp t0, dn_val
    ldr rdx, [t0, :lo12:dn_val]
    add rdx, rdx, #DL_BETA
    adrp t0, dn_st
    ldr rcx, [t0, :lo12:dn_st]
    bl dn_mul_same
    LA rdi, dl_heads
    bl dn_each
    LA rdi, dl_delta
    bl pool_run
    LA rdi, dl_out
    bl dn_each
    adrp t0, dn_lcur
    ldr rbx, [t0, :lo12:dn_lcur]
    bl dl_window
    b dn_aout

# The three last u, and the position: the state has read the batch.  rbx = the block.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
dl_window:
    ldr r8, [rbx, #(X_LIVE*8)]
    adrp t0, dn_t
    ldr rax, [t0, :lo12:dn_t]
    ldr t0, [r8]
    add t0, t0, rax
    str t0, [r8]
    add rdi, r8, #ST_HEAD
    adrp t0, dn_dim+DM_C*8
    ldr r9, [t0, :lo12:dn_dim+DM_C*8]
    lsl r9, r9, #2                  // r9 = bytes of one
    mov edx, #0
1:  add rcx, rdx, rax               // the new one is a token of the batch, or an old one
    sub rcx, rcx, #3
    mov rsi, rcx
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_q
    ldr t0, [t1, :lo12:dn_q]
    add rsi, rsi, t0
    tbz rcx, #63, 2f
    add rsi, rdx, rax
    mul rsi, rsi, r9
    add rsi, r8, rsi
    add rsi, rsi, #ST_HEAD
2:  mov rcx, r9
    REP_MOVSB
    add edx, edx, #1
    cmp edx, #3
    b.lo 1b
    ret

# dn_each: q, k and v of token r12 -> dn_k, and exp(a softplus(alpha + dt)) and sigmoid(beta) of
# every head -> dn_val.
dl_heads:
    PUSH x30
    PUSH rbx
    adrp t0, dn_dim+DM_C*8
    ldr r13, [t0, :lo12:dn_dim+DM_C*8]
    lsl r13, r13, #2                // r13 = bytes of the channels
    sub rax, r12, #3                // u of three tokens before, or of the state
    mov rcx, rax
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rcx, rcx, t0
    adrp t1, dn_q
    ldr t0, [t1, :lo12:dn_q]
    add rcx, rcx, t0
    tbz rax, #63, 1f
    add rcx, rax, #3
    mul rcx, rcx, r13
    ldr t0, [rbx, #(X_LIVE*8)]
    add rcx, rcx, t0
    add rcx, rcx, #ST_HEAD
1:  mov rsi, rcx
    sub rax, r12, #2                // u of three tokens before, or of the state
    mov rcx, rax
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rcx, rcx, t0
    adrp t1, dn_q
    ldr t0, [t1, :lo12:dn_q]
    add rcx, rcx, t0
    tbz rax, #63, 1f
    add rcx, rax, #3
    mul rcx, rcx, r13
    ldr t0, [rbx, #(X_LIVE*8)]
    add rcx, rcx, t0
    add rcx, rcx, #ST_HEAD
1:  mov rdi, rcx
    sub rax, r12, #1                // u of three tokens before, or of the state
    mov rcx, rax
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rcx, rcx, t0
    adrp t1, dn_q
    ldr t0, [t1, :lo12:dn_q]
    add rcx, rcx, t0
    tbz rax, #63, 1f
    add rcx, rax, #3
    mul rcx, rcx, r13
    ldr t0, [rbx, #(X_LIVE*8)]
    add rcx, rcx, t0
    add rcx, rcx, #ST_HEAD
1:  mov r8, rcx
    mov rax, r12                    // u of three tokens before, or of the state
    mov rcx, rax
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rcx, rcx, t0
    adrp t1, dn_q
    ldr t0, [t1, :lo12:dn_q]
    add rcx, rcx, t0
    tbz rax, #63, 1f
    add rcx, rax, #3
    mul rcx, rcx, r13
    ldr t0, [rbx, #(X_LIVE*8)]
    add rcx, rcx, t0
    add rcx, rcx, #ST_HEAD
1:  mov r9, rcx
    ldr r10, [rbx, #(X_CONV*8)]
    add r11, r10, r13
    add r14, r10, r13, lsl #1
    add r15, r11, r13, lsl #1
    // TOK rdx, dn_k
    mov rdx, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdx, rdx, t0
    adrp t1, dn_k
    ldr t0, [t1, :lo12:dn_k]
    add rdx, rdx, t0
    mov eax, #0
2:  add t0, rsi, rax
    ldp q0, q16, [t0]
    add t0, rdi, rax
    ldp q1, q17, [t0]
    add t0, r8, rax
    ldp q2, q18, [t0]
    add t0, r9, rax
    ldp q3, q19, [t0]
    add t0, r10, rax
    ldp q31, q30, [t0]
    fmul v0.4s, v0.4s, v31.4s
    fmul v16.4s, v16.4s, v30.4s
    add t0, r11, rax
    ldp q31, q30, [t0]
    fmul v1.4s, v1.4s, v31.4s
    fmul v17.4s, v17.4s, v30.4s
    add t0, r14, rax
    ldp q31, q30, [t0]
    fmul v2.4s, v2.4s, v31.4s
    fmul v18.4s, v18.4s, v30.4s
    add t0, r15, rax
    ldp q31, q30, [t0]
    fmul v3.4s, v3.4s, v31.4s
    fmul v19.4s, v19.4s, v30.4s
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    fadd v0.4s, v0.4s, v2.4s
    fadd v16.4s, v16.4s, v18.4s
    fadd v0.4s, v0.4s, v3.4s
    fadd v16.4s, v16.4s, v19.4s
    add t0, rdx, rax
    stp q0, q16, [t0]
    add rax, rax, #32
    cmp rax, r13
    b.lo 2b
    mov rsi, rdx
    adrp t0, dn_dim+DM_C*8
    ldr rcx, [t0, :lo12:dn_dim+DM_C*8]
    bl vec_silu
    // TOK r13, dn_k  // q and k: x / sqrt(sum x^2 + eps)
    mov r13, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul r13, r13, t0
    adrp t1, dn_k
    ldr t0, [t1, :lo12:dn_k]
    add r13, r13, t0
    adrp t0, dn_v+V_G*8
    ldr r14, [t0, :lo12:dn_v+V_G*8]
    add r14, r14, r14
    adrp t0, dn_dim+DM_S*8
    ldr r15, [t0, :lo12:dn_dim+DM_S*8]
3:  mov rsi, r13
    mov rdx, r13
    mov rcx, r15
    LA r8, dl_l2w
    adrp t0, dl_l2e
    ldr s0, [t0, :lo12:dl_l2e]
    bl rms_norm
    add r13, r13, r15, lsl #2
    subs r14, r14, #1
    b.ne 3b
    // TOK r13, dn_val
    mov r13, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul r13, r13, t0
    adrp t1, dn_val
    ldr t0, [t1, :lo12:dn_val]
    add r13, r13, t0
    add rsi, r13, #DL_BETA
    adrp t0, dn_dim+DM_T*8
    ldr rcx, [t0, :lo12:dn_dim+DM_T*8]
    bl vec_sigmoid
    ldr r14, [rbx, #(X_DT*8)]
    ldr r15, [rbx, #(X_A*8)]
    mov ebx, #0
4:  ldr s0, [r13, rbx, lsl #2]
    ldr s31, [r14, rbx, lsl #2]
    fadd s0, s0, s31
    bl softplusf
    ldr s31, [r15, rbx, lsl #2]
    fmul s0, s0, s31
    bl expf
    str s0, [r13, rbx, lsl #2]
    add rbx, rbx, #1
    adrp t1, dn_dim+DM_T*8
    ldr t0, [t1, :lo12:dn_dim+DM_T*8]
    cmp rbx, t0
    b.lo 4b
    POP rbx
    POP x30
    ret

# Job of a thread (rdi = its index): its share of the rows of all matrices, two rows at a time,
# each with every token of the batch in turn.  M and y are rows of S values, k and q are read
# once for each step: u = row . k as it was, then the new row and its product with q.
dl_delta:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #32
    mov rsi, rdi
    adrp t0, dn_dim+DM_I*8
    ldr rdi, [t0, :lo12:dn_dim+DM_I*8]
    lsr rdi, rdi, #1
    LA t0, pool_n
    ldr rcx, [t0]
    bl part_range
    lsl rbx, rax, #1                // rbx = head * S + row
    add rdx, rdx, rdx
    str rdx, [sp]
    adrp t0, dn_dim+DM_S*8
    ldr r14, [t0, :lo12:dn_dim+DM_S*8]
    lsl r14, r14, #2                // r14 = bytes of a row
    mov r13, rbx
    mul r13, r13, r14
    adrp t1, dl_mat
    ldr t0, [t1, :lo12:dl_mat]
    add r13, r13, t0
    adrp t0, dn_lcur
    ldr rax, [t0, :lo12:dn_lcur]
    ldr t0, [rax, #(X_LIVE*8)]      // r13 = the row
    add r13, r13, t0
.Ldl_rows:
    ldr t0, [sp]
    cmp rbx, t0
    b.hs .Ldl_done
    mov rax, rbx
    mov edx, #0
    adrp t1, dn_dim+DM_S*8
    ldr t0, [t1, :lo12:dn_dim+DM_S*8]
    udiv rax, rax, t0
    mov r11, rax                    // the head,
    mov edx, #0
    adrp t1, dn_v+V_G*8
    ldr t0, [t1, :lo12:dn_v+V_G*8]
    udiv t2, rax, t0
    msub rdx, t2, t0, rax
    mul rdx, rdx, r14               // that of q and k
    adrp t0, dn_k
    ldr rsi, [t0, :lo12:dn_k]
    adrp t0, dn_v+V_G*8
    ldr r9, [t0, :lo12:dn_v+V_G*8]
    mul r9, r9, r14
    add rcx, rsi, r9
    add r9, rsi, r9, lsl #1
    add r9, r9, rbx, lsl #2         // r9 = v,
    add rsi, rsi, rdx               // rsi = q,
    add rdi, rcx, rdx               // rdi = k,
    adrp t0, dn_o
    ldr r10, [t0, :lo12:dn_o]
    add r10, r10, rbx, lsl #2       // r10 = y,
    lsl r11, r11, #2
    adrp t1, dn_val                 // r11 = what is kept of M, DL_BETA behind it beta: of the token
    ldr t0, [t1, :lo12:dn_val]
    add r11, r11, t0
    add r15, r13, r14               // r15 = the second row
    adrp t0, dn_t
    ldr r12, [t0, :lo12:dn_t]
    adrp t0, dn_st
    ldr rbp, [t0, :lo12:dn_st]
1:  movi v0.4s, #0
    movi v16.4s, #0
    movi v1.4s, #0
    movi v17.4s, #0
    movi v2.4s, #0
    movi v18.4s, #0
    movi v3.4s, #0
    movi v19.4s, #0
    mov eax, #0
2:  add t0, rdi, rax
    ldp q4, q20, [t0]
    add t0, rdi, rax
    ldp q5, q21, [t0, #32]
    add t0, r13, rax
    ldp q31, q30, [t0]
    fmul v6.4s, v4.4s, v31.4s
    fmul v22.4s, v20.4s, v30.4s
    add t0, r13, rax
    ldp q31, q30, [t0, #32]
    fmul v7.4s, v5.4s, v31.4s
    fmul v23.4s, v21.4s, v30.4s
    add t0, r15, rax
    ldp q31, q30, [t0]
    fmul v8.4s, v4.4s, v31.4s
    fmul v24.4s, v20.4s, v30.4s
    add t0, r15, rax
    ldp q31, q30, [t0, #32]
    fmul v9.4s, v5.4s, v31.4s
    fmul v25.4s, v21.4s, v30.4s
    fadd v0.4s, v0.4s, v6.4s
    fadd v16.4s, v16.4s, v22.4s
    fadd v1.4s, v1.4s, v7.4s
    fadd v17.4s, v17.4s, v23.4s
    fadd v2.4s, v2.4s, v8.4s
    fadd v18.4s, v18.4s, v24.4s
    fadd v3.4s, v3.4s, v9.4s
    fadd v19.4s, v19.4s, v25.4s
    add rax, rax, #64
    cmp rax, r14
    b.lo 2b
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    faddp v0.4s, v0.4s, v2.4s
    faddp v16.4s, v16.4s, v18.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v16.4s, v16.4s, v16.4s
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s        // the two sums
    ld1r {v13.4s}, [r11]
    mov v29.16b, v13.16b
    fmul v0.4s, v0.4s, v13.4s
    ldr d1, [r9]
    fsub v0.4s, v1.4s, v0.4s
    add t0, r11, #DL_BETA
    ld1r {v1.4s}, [t0]
    fmul v0.4s, v0.4s, v1.4s
    dup v15.4s, v0.s[1]             // what is added of k to the second row,
    mov v31.16b, v15.16b
    dup v14.4s, v0.s[0]             // and to the first
    mov v30.16b, v14.16b
    movi v0.4s, #0
    movi v16.4s, #0
    movi v1.4s, #0
    movi v17.4s, #0
    movi v2.4s, #0
    movi v18.4s, #0
    movi v3.4s, #0
    movi v19.4s, #0
    mov eax, #0
3:  add t0, rdi, rax
    ldp q4, q20, [t0]
    add t0, rsi, rax
    ldp q5, q21, [t0]
    add t0, r13, rax
    ldp q28, q27, [t0]
    fmul v6.4s, v13.4s, v28.4s
    fmul v22.4s, v29.4s, v27.4s
    fmul v7.4s, v4.4s, v14.4s
    fmul v23.4s, v20.4s, v30.4s
    add t0, r15, rax
    ldp q28, q27, [t0]
    fmul v8.4s, v13.4s, v28.4s
    fmul v24.4s, v29.4s, v27.4s
    fmul v9.4s, v4.4s, v15.4s
    fmul v25.4s, v20.4s, v31.4s
    fadd v6.4s, v6.4s, v7.4s
    fadd v22.4s, v22.4s, v23.4s
    fadd v8.4s, v8.4s, v9.4s
    fadd v24.4s, v24.4s, v25.4s
    add t0, r13, rax
    stp q6, q22, [t0]
    add t0, r15, rax
    stp q8, q24, [t0]
    fmul v6.4s, v6.4s, v5.4s
    fmul v22.4s, v22.4s, v21.4s
    fmul v8.4s, v8.4s, v5.4s
    fmul v24.4s, v24.4s, v21.4s
    fadd v0.4s, v0.4s, v6.4s
    fadd v16.4s, v16.4s, v22.4s
    fadd v2.4s, v2.4s, v8.4s
    fadd v18.4s, v18.4s, v24.4s
    add t0, rdi, rax
    ldp q4, q20, [t0, #32]
    add t0, rsi, rax
    ldp q5, q21, [t0, #32]
    add t0, r13, rax
    ldp q28, q27, [t0, #32]
    fmul v6.4s, v13.4s, v28.4s
    fmul v22.4s, v29.4s, v27.4s
    fmul v7.4s, v4.4s, v14.4s
    fmul v23.4s, v20.4s, v30.4s
    add t0, r15, rax
    ldp q28, q27, [t0, #32]
    fmul v8.4s, v13.4s, v28.4s
    fmul v24.4s, v29.4s, v27.4s
    fmul v9.4s, v4.4s, v15.4s
    fmul v25.4s, v20.4s, v31.4s
    fadd v6.4s, v6.4s, v7.4s
    fadd v22.4s, v22.4s, v23.4s
    fadd v8.4s, v8.4s, v9.4s
    fadd v24.4s, v24.4s, v25.4s
    add t0, r13, rax
    stp q6, q22, [t0, #32]
    add t0, r15, rax
    stp q8, q24, [t0, #32]
    fmul v6.4s, v6.4s, v5.4s
    fmul v22.4s, v22.4s, v21.4s
    fmul v8.4s, v8.4s, v5.4s
    fmul v24.4s, v24.4s, v21.4s
    fadd v1.4s, v1.4s, v6.4s
    fadd v17.4s, v17.4s, v22.4s
    fadd v3.4s, v3.4s, v8.4s
    fadd v19.4s, v19.4s, v24.4s
    add rax, rax, #64
    cmp rax, r14
    b.lo 3b
    fadd v0.4s, v0.4s, v1.4s
    fadd v16.4s, v16.4s, v17.4s
    fadd v2.4s, v2.4s, v3.4s
    fadd v18.4s, v18.4s, v19.4s
    faddp v0.4s, v0.4s, v2.4s
    faddp v16.4s, v16.4s, v18.4s
    faddp v0.4s, v0.4s, v0.4s
    faddp v16.4s, v16.4s, v16.4s
    mov v1.16b, v16.16b
    fadd v0.4s, v0.4s, v1.4s
    LA t0, dl_l2w
    ld1r {v1.4s}, [t0]
    fmul v0.4s, v0.4s, v1.4s
    str d0, [r10]
    add rsi, rsi, rbp               // the next token
    add rdi, rdi, rbp
    add r9, r9, rbp
    add r10, r10, rbp
    add r11, r11, rbp
    subs r12, r12, #1
    b.ne 1b
    add rbx, rbx, #2
    add r13, r13, r14, lsl #1
    b .Ldl_rows
.Ldl_done:
    add sp, sp, #32
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# dn_each: the heads of token r12 in dn_o, each with its norm, times silu(z).
dl_out:
    PUSH x30
    // TOK r13, dn_o
    mov r13, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul r13, r13, t0
    adrp t1, dn_o
    ldr t0, [t1, :lo12:dn_o]
    add r13, r13, t0
    adrp t0, dn_dim+DM_T*8
    ldr r14, [t0, :lo12:dn_dim+DM_T*8]
1:  mov rsi, r13
    mov rdx, r13
    adrp t0, dn_dim+DM_S*8
    ldr rcx, [t0, :lo12:dn_dim+DM_S*8]
    ldr r8, [rbx, #(X_NORM*8)]
    adrp t0, dn_v+V_EPS*8
    ldr s0, [t0, :lo12:dn_v+V_EPS*8]
    add r13, r13, rcx, lsl #2
    bl rms_norm
    subs r14, r14, #1
    b.ne 1b
    // TOK rsi, dn_u
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_u
    ldr t0, [t1, :lo12:dn_u]
    add rsi, rsi, t0
    adrp t0, dn_dim+DM_I*8
    ldr rcx, [t0, :lo12:dn_dim+DM_I*8]
    bl vec_silu
    // TOK rsi, dn_o
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_o
    ldr t0, [t1, :lo12:dn_o]
    add rsi, rsi, t0
    // TOK rdx, dn_u
    mov rdx, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rdx, rdx, t0
    adrp t1, dn_u
    ldr t0, [t1, :lo12:dn_u]
    add rdx, rdx, t0
    adrp t0, dn_dim+DM_I*8
    ldr rcx, [t0, :lo12:dn_dim+DM_I*8]
    bl vec_mul
    // TOK rsi, dn_o
    mov rsi, r12
    adrp t1, dn_st
    ldr t0, [t1, :lo12:dn_st]
    mul rsi, rsi, t0
    adrp t1, dn_o
    ldr t0, [t1, :lo12:dn_o]
    add rsi, rsi, t0
    adrp t0, dn_dim+DM_I*8
    ldr rcx, [t0, :lo12:dn_dim+DM_I*8]
    b dl_tail
