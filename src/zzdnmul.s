# What makes the pass of zzdense.s fast on the machine it runs on: where its weights lie and
# in which form, its products, and the work of the single tokens on all threads.
#
# Weights.  dnl_weights gives them to model_localize (model.s), which copies every matrix
# into private memory, each half of the rows on the node that multiplies with it, in the
# private forms the kernels of qdot.s read.  Three things come before that:
#   - A lookup table that is the output matrix too gets a second entry: the lookup needs the
#     rows as the file has them.
#   - Q5_0 and Q5_1 rows become Q8_0 rows, without loss: q - 16 is a signed byte and the
#     scale stays.  Of Q5_1, x = d q + m, there remains m + 16 d for every block; the sum
#     of the activation over the block times that is added behind the product (dn_offs).
#   - A stack of matrices, one for each expert, stays in the file where model.s would leave
#     its own there.
#   - Rows of these and of Q8_0 that are no multiple of 256 get blocks of 0 behind them, for
#     the kernels take eight blocks at a time.  The vectors of the pass have 0 there.
# When memory is short, or with INFERASM_MEM=file, the matrices stay in the file, and
# dn_kq8 multiplies with Q8_0 rows as they are there, in the order of kern_q8r, and opens a
# Q5 row just before its product: a result has the same bits wherever the weights lie.  Of
# Q5_1 the m + 16 d are in memory even then, a sixth of the bytes in the file.
#
# Linked behind the kernels, in zcode, so that nothing measured moves.
.include "defs.inc"
.set DN_NUMBERS, 1                  # of dense.inc the numbers alone
.include "dense.inc"

.equ DN_FEW, 8                      # tokens: fewer are done by the main thread alone
.equ FJ_W, 8192                     # bytes of a row that are opened at a time,
.equ FJ_ROWS, 15*FJ_W               # room for them, half of the second-level cache
.equ FJ_COL, 2048                   # bytes of an activation that stay in the first-level cache
.equ FJ_MAX, 48                     # the most rows of a group, a multiple of three

.section zvars,"aw",@nobits
.balign 16
dnl_off:    .skip MAX_TENSORS*8     # per tensor of the type Q5_1: m + 16 d of every block, f32
dnl_area:   .skip MAX_TENSORS*8     # per tensor: its rows as this file wrote them
dnl_fb:     .skip MAX_TENSORS*8     # per tensor whose Q5 rows stay in the file: the bytes of one
dn_ds:      .skip TMAX*8 << 10      # per slot of an activation and block: scale times sum
dnl_any:    .skip 8                 # 1: there are such tensors
dnl_t:      .skip 8                 # dnl_job, dn_fjob: the tensor,
dnl_dst:    .skip 8                 # its new rows,
dnl_ob:     .skip 8                 # and their m + 16 d
dn_ob:      .skip 8                 # those of the product
dn_data:    .skip 8                 # the rows of the product,
dn_fb:      .skip 8                 # dnl_fb of the product,
dn_ft:      .skip 8                 # and the type of those rows
dn_akey:    .skip 8                 # the activations that are quantized: form + 8 * length, -1 = none
dn_ax:      .skip 8                 # the vectors they were made of
dn_sl:      .skip 8                 # the slots a vector of the product takes, 8,192 values each
fj_y:       .skip 8                 # dn_fjob: the results of the first token
fj_ys:      .skip 8                 # and the bytes to those of the next
dn_ef:      .skip 8                 # dn_each: the routine
    .skip (25+2*TMAX)*4096-(.-dnl_off)  # whole pages (zzio.s says why)

.section zcode,"ax",@progbits
.balign 32
.globl dnl_fb                       # zzlock.s
.globl dnl_weights, dn_mul, dn_mul_same, dn_each, dn_mulx, dn_mulx_same

# ---- the weights ----

# Behind the reading of the tensors, once.  Clobbers every register but rsp.
dnl_weights:
    mov rax, [rip+dn_gt+G_EMBD*8]
    cmp rax, [rip+dn_gt+G_OUT*8]
    jne 1f
    mov rsi, rax                    # the second entry
    mov rdi, [rip+n_tensors]
    cmp rdi, MAX_TENSORS
    jae 92f
    shl rdi, T_SHIFT
    lea rcx, [rip+tensors]
    add rdi, rcx
    mov [rip+dn_gt+G_OUT*8], rdi
    mov ecx, 1 << (T_SHIFT-3)
    rep movsq
    inc qword ptr [rip+n_tensors]
    jmp 1f
92: lea rsi, [rip+e_many]           # (gguf.s)
    jmp die
1:  mov [rip+g_tab], rax            # the table of the lookup stays in the file
    mov qword ptr [rip+g_tab+40], 0
    xor r12d, r12d
    xor r13d, r13d                  # bytes of all matrices as Q8_0 rows or in their type,
    xor r14d, r14d                  # and of those that dnl_open writes before the copy
2:  call dnl_entry                  # half of the rows for each half of the threads, where
    mov rax, [rbx+T_DIMS+8]         # no copy says otherwise
    shr rax, 1
    lea rcx, [rip+t_split]
    mov [rcx+r12*8], rax
    cmp rbx, [rip+g_tab]
    je 3f
    mov rsi, [rbx+T_DIMS]
    mov edi, [rbx+T_TYPE]
    call dnl_opens
    jne 21f
    add rsi, 255
    and rsi, -256
    mov edi, GT_Q8_0
    call type_row_bytes
    imul rax, [rbx+T_DIMS+8]
    imul rax, [rbx+T_DIMS+16]
    add r14, rax
    jmp 22f
21: call type_row_bytes
    imul rax, [rbx+T_DIMS+8]
    imul rax, [rbx+T_DIMS+16]
22: add r13, rax
3:  inc r12
    cmp r12, [rip+n_tensors]
    jb 2b

    cmp qword ptr [rip+env_fmem], 0 # memory for 1.5 times the copy and what is there beside
    jne 4f                          # it while it is made, or the matrices stay in the file
    mov rax, r13
    shr rax, 1
    add rax, r13
    add rax, r14
    cmp [rip+env_ram], rax
    jae 4f
    mov qword ptr [rip+env_fmem], 1
4:  mov qword ptr [rip+lossy_bits], 0       # (an option for the other pass)
    call env_policy                 # (zenv.s) every matrix, or none, or those of Q8_0:
    mov r13d, 1                     # where the kernels read the other types as the file
    cmp qword ptr [rip+env_expcopy], 0      # has them and there is one node, a copy of
    jne 41f                         # those has no use
    xor r13d, r13d
    cmp qword ptr [rip+env_fmem], 1
    je .Ldnl_file
    cmp qword ptr [rip+env_isa], 0
    je .Ldnl_file
41: xor r12d, r12d
5:  call dnl_entry
    cmp rbx, [rip+g_tab]
    je 6f
    test r13d, 1
    jnz 50f
    cmp qword ptr [rbx+T_DIMS+16], 1
    jbe 50f
    call dnl_stays                  # a stack that is not copied
    jmp 6f
50: mov rsi, [rbx+T_DIMS]
    mov edi, [rbx+T_TYPE]
    call dnl_opens
    jne 51f
    call dnl_open
51: cmp dword ptr [rbx+T_TYPE], GT_Q8_0
    jne 52f
    or r13d, 2                      # there is something to copy
    jmp 6f
52: test r13d, 1
    jnz 6f
    bts qword ptr [rbx+T_DIMS+16], 62       # as a stack of experts it is left alone
6:  inc r12
    cmp r12, [rip+n_tensors]
    jb 5b
    test r13d, r13d
    jz 61f
    mov qword ptr [rip+env_tl], 1   # without the pass of model.s at the end
    call model_localize
    mov qword ptr [rip+env_tl], 0
61: xor r12d, r12d
7:  call dnl_entry
    btr qword ptr [rbx+T_DIMS+16], 62
    lea rax, [rip+dnl_area]
    mov rdi, [rax+r12*8]
    test rdi, rdi
    jz 8f
    mov rsi, [rbx+T_DIMS]           # it was copied from there
    shr rsi, 5
    imul rsi, rsi, 34
    imul rsi, [rbx+T_DIMS+8]
    imul rsi, [rbx+T_DIMS+16]
    mov eax, SYS_munmap
    syscall
8:  inc r12
    cmp r12, [rip+n_tensors]
    jb 7b
    jmp lock_weights                # (zzlock.s) option -w
.Ldnl_file:                         # the matrices stay there; Q5 rows are read as Q8_0
    xor r12d, r12d
1:  call dnl_entry
    cmp rbx, [rip+g_tab]
    je 2f
    call dnl_stays
2:  inc r12
    cmp r12, [rip+n_tensors]
    jb 1b
    jmp lock_weights

# edi = a type, rsi = the length of its rows -> ZF: dnl_open has to write them anew for the
# copy, Q5 rows and those of Q8_0 that are no multiple of 256.  Clobbers rax.
dnl_opens:
    lea eax, [rdi-GT_Q5_0]
    cmp eax, GT_Q5_1-GT_Q5_0
    ja 1f
    cmp eax, eax
    ret
1:  cmp edi, GT_Q8_0
    jne 2f
    test sil, sil
    setz al
    test al, al
2:  ret

# rbx = the entry of tensor r12.
dnl_entry:
    mov rbx, r12
    shl rbx, T_SHIFT
    lea rax, [rip+tensors]
    add rbx, rax
    ret

# The tensor rbx (index r12) as Q8_0 rows of a multiple of 256 values in private memory.
# Keeps rbx, r12, r13.  Clobbers the other registers.
dnl_open:
    mov rdi, [rbx+T_DIMS]
    add rdi, 255
    shr rdi, 8
    imul rdi, rdi, 34*8
    imul rdi, [rbx+T_DIMS+8]
    imul rdi, [rbx+T_DIMS+16]
    call alloc
    lea rcx, [rip+dnl_area]
    mov [rcx+r12*8], rax
    call dnl_make
    mov rax, [rip+dnl_dst]
    mov [rbx+T_DATA], rax
    ret

# The tensor rbx (index r12) stays in the file: Q5 rows are to be read as such rows, which
# dn_kq8 makes one by one.  Keeps rbx, r12, r13.  Clobbers the other registers.
dnl_stays:
    mov edi, [rbx+T_TYPE]
    lea eax, [rdi-GT_Q5_0]
    cmp eax, GT_Q5_1-GT_Q5_0
    jbe 1f
    ret
1:
    mov rsi, [rbx+T_DIMS]
    call type_row_bytes
    lea rcx, [rip+dnl_fb]
    mov [rcx+r12*8], rax
    xor eax, eax

# The rows of rbx to rax (0: not at all) and, of Q5_1, the m + 16 d; then the entry says
# what the rows are now, all but their address.
dnl_make:
    push r13
    mov [rip+dnl_dst], rax
    mov [rip+dnl_t], rbx
    mov r14, [rbx+T_DIMS]
    add r14, 255
    and r14, -256                   # r14 = the new length
    cmp dword ptr [rbx+T_TYPE], GT_Q5_1
    jne 1f
    mov rdi, r14
    shr rdi, 3
    imul rdi, [rbx+T_DIMS+8]
    imul rdi, [rbx+T_DIMS+16]
    call alloc
    mov [rip+dnl_ob], rax
    lea rcx, [rip+dnl_off]
    mov [rcx+r12*8], rax
    mov qword ptr [rip+dnl_any], 1
1:  lea rdi, [rip+dnl_job]
    call pool_run
    mov [rbx+T_DIMS], r14
    mov dword ptr [rbx+T_TYPE], GT_Q8_0
    pop r13
    ret

# Its job.  rdi = thread index.
dnl_job:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, [rip+dnl_t]
    mov rsi, rdi
    mov rdi, [rbx+T_DIMS+8]
    imul rdi, [rbx+T_DIMS+16]
    mov rcx, [rip+pool_n]
    call part_range
    mov r12, rax                    # row
    mov [rsp], rdx
    mov edi, [rbx+T_TYPE]
    mov rsi, [rbx+T_DIMS]
    call type_row_bytes
    mov r13, rax                    # bytes of a row in the file
    mov r14, [rbx+T_DIMS]
    shr r14, 5                      # its blocks
    lea r15, [r14+7]
    and r15, -8                     # and those of a new row
1:  cmp r12, [rsp]
    jae 9f
    mov rsi, r13
    imul rsi, r12
    add rsi, [rbx+T_DATA]
    cmp dword ptr [rbx+T_TYPE], GT_Q5_1
    jne 4f
    mov r8, r15
    shl r8, 2
    imul r8, r12
    add r8, [rip+dnl_ob]
    xor ecx, ecx
    mov rdx, rsi
3:  movzx eax, word ptr [rdx]       # m + 16 d
    vmovd xmm0, eax
    vcvtph2ps xmm0, xmm0
    vmulss xmm0, xmm0, [rip+dnl_16]
    movzx eax, word ptr [rdx+2]
    vmovd xmm1, eax
    vcvtph2ps xmm1, xmm1
    vaddss xmm0, xmm0, xmm1
    vmovss [r8+rcx*4], xmm0
    add rdx, 24
    inc rcx
    cmp rcx, r14
    jb 3b
4:  mov rdi, [rip+dnl_dst]
    test rdi, rdi
    jz 8f
    imul rax, r15, 34
    imul rax, r12
    add rdi, rax
    mov edx, [rbx+T_TYPE]
    cmp edx, GT_Q8_0
    jne 5f
    mov rcx, r13
    rep movsb
    jmp 8f
5:  mov rcx, r14
    call dnl_row
8:  inc r12
    jmp 1b
9:  add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# rcx blocks at rsi of the type edx, Q5_0 or Q5_1, as Q8_0 blocks to rdi.  Without the
# fifth bit q - 16 is the lower four with the upper half of the byte set.  Clobbers rax,
# rcx, rdx, rsi, rdi, xmm0-xmm3.
dnl_row:
    sub edx, GT_Q5_0
    lea edx, [rdx+rdx+2]            # where the fifth bits lie
1:  mov ax, [rsi]
    mov [rdi], ax
    vmovdqu xmm0, [rsi+rdx+4]
    vpsrlw xmm2, xmm0, 4
    vpand xmm0, xmm0, [rip+q5_low]
    vpand xmm2, xmm2, [rip+q5_low]
    vmovd xmm1, [rsi+rdx]
    vpsrldq xmm3, xmm1, 2
    vpshufb xmm1, xmm1, [rip+q5_pick]
    vpand xmm1, xmm1, [rip+q5_bit]
    vpcmpeqb xmm1, xmm1, [rip+q5_bit]
    vpandn xmm1, xmm1, [rip+q5_high]
    vpor xmm0, xmm0, xmm1
    vmovdqu [rdi+2], xmm0
    vpshufb xmm3, xmm3, [rip+q5_pick]
    vpand xmm3, xmm3, [rip+q5_bit]
    vpcmpeqb xmm3, xmm3, [rip+q5_bit]
    vpandn xmm3, xmm3, [rip+q5_high]
    vpor xmm2, xmm2, xmm3
    vmovdqu [rdi+18], xmm2
    lea rsi, [rsi+rdx+20]
    add rdi, 34
    dec rcx
    jnz 1b
    ret
.balign 4
dnl_16:     .float 16.0

# ---- work on every token ----

# Call the routine rdi for every token of the batch, r12 = its index, rbx = dn_lcur, the
# block: on all threads, or on this one when they are few.  The routine has to leave rbx, rbp
# and r12 as they are.  Clobbers all registers but rbp, r13 .. r15.
dn_each:
    mov [rip+dn_ef], rdi
    cmp qword ptr [rip+dn_t], DN_FEW
    lea rdi, [rip+dn_ejob]
    jae pool_run
    push rbp
    push r13
    push r14
    push r15
    mov rbx, [rip+dn_lcur]
    xor r12d, r12d
1:  call [rip+dn_ef]
    inc r12
    cmp r12, [rip+dn_t]
    jb 1b
    vzeroupper
    pop r15
    pop r14
    pop r13
    pop rbp
    ret
dn_ejob:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rsi, rdi
    mov rdi, [rip+dn_t]
    mov rcx, [rip+pool_n]
    call part_range
    mov r12, rax
    mov [rsp], rdx
    mov rbx, [rip+dn_lcur]
    jmp 2f
1:  call [rip+dn_ef]
    inc r12
2:  cmp r12, [rsp]
    jb 1b
    vzeroupper
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# ---- the products ----

# One product for all tokens.  rdi = the matrix, rsi = the activation of the first token
# (the others dn_st apart), rdx = its result, rcx = bytes from a result to the next.
# dn_mul_same: the activations are those of the product before; when the kernel wants them
# in the form they have, they are not quantized again.
# Clobbers all caller-saved registers.
dn_mul:
    mov qword ptr [rip+dn_akey], -1
# The same without that.  Clobbers all caller-saved registers.
dn_mul_same:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    call dn_begin
    call dn_key
    test edx, edx
    jnz 3f
    cmp qword ptr [rip+dn_t], 1
    jne 20f
3:  call dn_quant
    call dn_kern
    mov rdi, rbx
    xor esi, esi
    mov rdx, [rbx+T_DIMS+8]
    call mv_seg
    xor r12d, r12d
7:  mov rdi, r12
    imul rdi, [rip+dn_sl]
    mov rsi, r14
    call mv_pair
    add r14, r15
    inc r12
    cmp r12, [rip+dn_t]
    jb 7b
    lea rax, [rip+kern_float]       # floats: one sum of eight places (dn_fjob)
    cmp [rip+mv_kern], rax
    jne 8f
    lea rax, [rip+dn_kf1]
    mov [rip+mv_kern], rax
8:  call mv_run
9:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
20: mov [rip+dn_ax], r13            # floats and several tokens
    mov [rip+fj_y], r14
    mov [rip+fj_ys], r15
    mov [rip+dnl_t], rbx
    mov rdx, [rbx+T_DIMS+8]
    mov rax, rbx
    lea rcx, [rip+tensors]
    sub rax, rcx
    shr rax, T_SHIFT
    lea rcx, [rip+t_split]
    mov rsi, [rcx+rax*8]            # rows of node 0, of node 1
    sub rdx, rsi
    mov rax, rsi                    # by threes, in shares that let every thread of the
    cmp rax, rdx                    # larger half have three
    cmovb rax, rdx
    mov rcx, [rip+pool_n]
    inc rcx
    shr rcx, 1
    lea rcx, [rcx+rcx*8]
    push rdx
    xor edx, edx
    div rcx
    pop rdx
    lea rcx, [rax+rax*2+3]
    lea rdi, [rip+dn_fjob]
    call pool_rows
    jmp 9b

# Begin a product with the matrix or the stack rbx.  Clobbers rax, rcx, rdx, rsi, rdi, r12.
dn_begin:
    mov r12, [rbx+T_DIMS]           # mv_begin takes 8,192 values at most, the size of a
    lea rax, [r12+8191]             # slot, and picks the kernel by what is left of 256 and
    shr rax, 13                     # of 32: it sees a short row, and the length is put right
    mov [rip+dn_sl], rax            # behind it.  A longer vector takes the slots behind its
    movzx eax, r12b                 # own too (there are eight for every token)
    test eax, eax
    jnz 1f
    mov eax, 256
1:  mov [rbx+T_DIMS], rax
    mov rdi, rbx
    call mv_begin
    mov [rbx+T_DIMS], r12
    mov [rip+mv_nin], r12
    mov edi, [rbx+T_TYPE]
    mov rsi, r12
    call type_row_bytes
    mov [rip+mv_rb], rax
    mov rax, [rbx+T_DATA]
    mov [rip+dn_data], rax
    ret

# -> edx = the form of the activation: 0 floats, 1 for Q8_0 rows, 2 for Q8R rows, 3 for K
# blocks but 4 for the private ones of Q6_K.  Clobbers rax.
dn_key:
    xor edx, edx
    lea rax, [rip+kern_float]
    cmp [rip+mv_kern], rax
    je 3f
    mov rax, [rip+mv_type]          # (other sums: act_q8kp)
    inc edx
    cmp rax, GT_Q8_0
    je 3f
    inc edx
    cmp rax, GT_Q8R
    je 3f
    inc edx
    cmp rax, GT_Q6KP
    jne 3f
    inc edx
3:  ret

# The activations r13 of the dn_t vectors in the form edx, unless they are there.
# Clobbers the caller-saved registers.
dn_quant:
    mov rax, [rip+mv_nin]           # and the length: Q5 rows are longer in memory than Q8_0
    lea rdx, [rdx+rax*8]            # rows in the file, whose blocks end earlier
    mov [rip+dn_ax], r13
    cmp rdx, [rip+dn_akey]
    je 9f
    mov [rip+dn_akey], rdx
    push rbx
    push r12
    lea rdi, [rip+dn_act]
    call dn_each
    pop r12
    pop rbx
9:  ret

# The kernel of this file where there is one, and what is behind it for Q5_1.
# Clobbers rax, rcx, rdx.
dn_kern:
    mov rdx, rbx
    lea rcx, [rip+tensors]
    sub rdx, rcx
    shr rdx, T_SHIFT
    lea rax, [rip+kern_q8]          # Q8_0 rows in the file, which mv_act has given the
    cmp [rip+mv_kern], rax          # order of the file, or Q5 rows there
    jne 5f
    lea rax, [rip+dn_kq8]
    mov [rip+mv_kern], rax
    lea rcx, [rip+dnl_fb]
    mov rax, [rcx+rdx*8]
    mov [rip+dn_fb], rax
    lea rcx, [rip+dnl_off]
    cmp qword ptr [rcx+rdx*8], 1
    mov eax, GT_Q5_1
    sbb eax, 0                      # (GT_Q5_0, one less, where there is none)
    mov [rip+dn_ft], rax
5:  lea rcx, [rip+dnl_off]          # the part of Q5_1 that a signed byte does not hold
    mov rax, [rcx+rdx*8]
    test rax, rax
    jz 9f
    mov [rip+dn_ob], rax
    lea rax, [rip+dn_offs]
    mov [rip+mv_post], rax
9:  ret

# The product of the stack rdi, a matrix for every expert, with the experts that the tokens
# of the batch have chosen (dn_items, dn_icnt: zzdnmoe.s).  An item is an expert of a
# token, token * dn_ku + rank.  rsi = the activations, one for each item with ecx = 1 or for
# each token with 0; rdx = the results, one for each item.  Vectors lie dn_st bytes apart.
# dn_mulx_same: the activations are those of the product before.
# Clobbers all caller-saved registers.
dn_mulx:
    mov qword ptr [rip+dn_akey], -1
# The same without that.  Clobbers all caller-saved registers.
dn_mulx_same:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15d, ecx
    call dn_begin
    call dn_key
    push qword ptr [rip+dn_t]
    test r15d, r15d
    jz 1f
    mov rax, [rip+dn_t]
    imul rax, [rip+dn_ku]
    mov [rip+dn_t], rax
1:  call dn_quant
    pop qword ptr [rip+dn_t]
    call dn_kern
    lea rbp, [rip+dn_items]         # the items lie expert by expert
    xor r12d, r12d
2:  lea rax, [rip+dn_icnt]
    mov r13d, [rax+r12*4]
    test r13d, r13d
    jz 5f
    mov rdi, rbx
    mov rdx, [rbx+T_DIMS+8]
    mov rsi, rdx
    imul rsi, r12
    call mv_seg
3:  mov ecx, [rbp]                  # the slot of the activation
    add rbp, 4
    mov rsi, rcx
    imul rsi, [rip+dn_st]
    add rsi, r14
    mov eax, ecx
    test r15d, r15d
    jnz 4f
    xor edx, edx
    div dword ptr [rip+dn_ku]
4:  mov edi, eax
    imul rdi, [rip+dn_sl]
    call mv_pair
    dec r13d
    jnz 3b
5:  inc r12
    cmp r12, [rbx+T_DIMS+16]
    jb 2b
    lea rax, [rip+kern_float]       # floats: dn_kf1 for every pair by itself
    cmp [rip+mv_kern], rax
    jne 6f
    lea rax, [rip+dn_kf1]
    mov [rip+mv_kern], rax
    mov qword ptr [rip+mv_kern_m], 0
6:  call mv_run
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# dn_each: the activation of token r12, and for Q5_1 matrices what dn_offs needs of it.
dn_act:
    mov rsi, r12
    imul rsi, [rip+dn_st]
    add rsi, [rip+dn_ax]
    mov rdi, r12
    imul rdi, [rip+dn_sl]
    call mv_act
    cmp qword ptr [rip+dnl_any], 0
    je 9f
    mov eax, [rip+dn_akey]
    and eax, 7
    cmp eax, 2
    ja 9f
    mov rax, r12
    imul rax, [rip+dn_sl]
    shl rax, 10
    lea rsi, [rip+act_d]
    lea rdx, [rip+act_bs]
    lea rdi, [rip+dn_ds]
    add rsi, rax
    add rdx, rax
    add rdi, rax
    mov rcx, [rip+mv_nin]
    shr rcx, 5
    xor eax, eax
1:  vpmovsxwd xmm0, qword ptr [rdx+rax*2]
    vpmovsxwd xmm1, qword ptr [rdx+rax*2+8]
    vcvtdq2ps xmm0, xmm0
    vcvtdq2ps xmm1, xmm1
    vmulps xmm0, xmm0, [rsi+rax*4]
    vmulps xmm1, xmm1, [rsi+rax*4+16]
    vmovups [rdi+rax*4], xmm0
    vmovups [rdi+rax*4+16], xmm1
    add rax, 8
    cmp rax, rcx
    jb 1b
9:  ret

# After the kernel (mv_post): y[r] += the sum over the blocks of m + 16 d times what dn_act
# has written.  rbp = view, rsi = first row, rdx = end row, rcx = the pair.
dn_offs:
    lea rax, [rip+act_d]            # the slot of the activation
    mov r8, [rcx+16]
    sub r8, rax
    lea rax, [rip+dn_ds]
    add r8, rax
    call dn_row0
    mov rdi, rax
    add rdi, rsi
    mov r9, [rip+mv_nin]
    shr r9, 3                       # bytes of a row
    imul rdi, r9
    add rdi, [rip+dn_ob]
    mov r10, [rbp+SEG_Y]
1:  vxorps ymm0, ymm0, ymm0
    xor eax, eax
2:  vmovups ymm1, [r8+rax]
    vmulps ymm1, ymm1, [rdi+rax]
    vaddps ymm0, ymm0, ymm1
    add rax, 32
    cmp rax, r9
    jb 2b
    vextractf128 xmm1, ymm0, 1
    vaddps xmm0, xmm0, xmm1
    vhaddps xmm0, xmm0, xmm0
    vhaddps xmm0, xmm0, xmm0
    vaddss xmm0, xmm0, [r10+rsi*4]
    vmovss [r10+rsi*4], xmm0
    add rdi, r9
    inc rsi
    cmp rsi, rdx
    jb 1b
    vzeroupper
    ret

# rbp = view -> rax = the row of the tensor at which its segment begins.  Clobbers rcx.
dn_row0:
    push rdx
    mov rax, [rbp+SEG_W]
    sub rax, [rip+dn_data]
    xor edx, edx
    div qword ptr [rip+mv_rb]
    pop rdx
    ret

# ---- kernels: the registers are those of the kernels of qdot.s ----

# Q8_0 rows as the file has them, with the operations of kern_q8r in its order: the sums of
# eight blocks, each times its two scales, to eight sums, which are added at the end.
# Blocks that are missing to a multiple of eight count as 0.  Q5 rows (dn_fb) are written
# to the frame first; the entry has their length up to such a multiple, with blocks of 0.
.equ KQ_ROW, 104
.equ KQ_SIZE, KQ_ROW+DN_MAXW/32*34
dn_kq8:
    sub rsp, KQ_SIZE                # 0: sums, 32: activation scales, 64: weight scales
    mov r14, [rip+mv_rb]
    imul r14, r12
    add r14, [rbp+SEG_W]
    mov r15, [rbp+SEG_Y]
    vmovdqa xmm7, [rip+dn_ones]
    cmp qword ptr [rip+dn_fb], 0
    je 1f
    lea rdi, [rsp+KQ_ROW]
    mov rcx, [rip+mv_rb]
    xor eax, eax
    rep stosb
    call dn_row0                    # rbx = the row of the tensor
    lea rbx, [rax+r12]
1:  mov rsi, [rip+dn_fb]
    test rsi, rsi
    jz 11f
    mov rax, rsi
    xor edx, edx
    mov ecx, 22                     # the bytes of a block: 22 or 24
    cmp qword ptr [rip+dn_ft], GT_Q5_1
    jne 10f
    mov ecx, 24
10: div rcx
    mov rcx, rax
    imul rsi, rbx
    inc rbx
    add rsi, [rip+dn_data]
    lea r14, [rsp+KQ_ROW]
    mov rdi, r14
    mov edx, [rip+dn_ft]
    call dnl_row
11: mov r8, [rbp+SEG_Q]
    mov r9, [rbp+SEG_D]
    mov rcx, [rip+mv_nin]
    shr rcx, 5
    vxorps ymm0, ymm0, ymm0
2:  vxorps xmm1, xmm1, xmm1
    vmovups [rsp], ymm1
    vmovups [rsp+32], ymm1
    vmovups [rsp+64], xmm1
    xor edx, edx
3:  mov ax, [r14]
    mov [rsp+64+rdx*2], ax
    mov eax, [r9+rdx*4]
    mov [rsp+32+rdx*4], eax
    vmovdqu xmm2, [r14+2]
    vmovdqu xmm3, [r14+18]
    vmovdqu xmm4, [r8]
    vmovdqu xmm5, [r8+16]
    vpsignb xmm4, xmm4, xmm2
    vpabsb xmm2, xmm2
    vpmaddubsw xmm2, xmm2, xmm4
    vpmaddwd xmm2, xmm2, xmm7
    vpsignb xmm5, xmm5, xmm3
    vpabsb xmm3, xmm3
    vpmaddubsw xmm3, xmm3, xmm5
    vpmaddwd xmm3, xmm3, xmm7
    vpaddd xmm2, xmm2, xmm3
    vphaddd xmm2, xmm2, xmm2
    vphaddd xmm2, xmm2, xmm2
    vmovd [rsp+rdx*4], xmm2
    add r14, 34
    add r8, 32
    inc edx
    dec rcx
    jz 4f
    cmp edx, 8
    jb 3b
4:  add r9, 32
    vcvtph2ps ymm6, [rsp+64]
    vmulps ymm6, ymm6, [rsp+32]
    vcvtdq2ps ymm2, [rsp]
    vmulps ymm2, ymm2, ymm6
    vaddps ymm0, ymm0, ymm2
    test rcx, rcx
    jnz 2b
    vextractf128 xmm1, ymm0, 1
    vaddps xmm0, xmm0, xmm1
    vhaddps xmm0, xmm0, xmm0
    vhaddps xmm0, xmm0, xmm0
    vmovss [r15+r12*4], xmm0
    inc r12
    cmp r12, r13
    jb 1b
    add rsp, KQ_SIZE
    vzeroupper
    ret
.balign 16
dn_ones:    .fill 8, 2, 1

# Rows of any type with the activation of the one token, opened to f32: the sum of eight
# places, of the upper and the lower four, of two pairs.  Four rows at a time, KF_W bytes of
# each; rows that are missing to four are the last one again.
.equ KF_W, 2048
.equ K1_S, 4*KF_W                   # frame: the sums,
.equ K1_P, K1_S+4*32                # the rows in the file, their indices
.equ K1_I, K1_P+32
.equ K1_AT, K1_I+32                 # bytes done of a row,
.equ K1_N, K1_AT+8                  # to do of this part,
.equ K1_SB, K1_N+8                  # of a part in the file
.equ K1_SP, K1_SB+8
.equ K1_SIZE, K1_SP+8
dn_kf1:
    mov rax, rsp
    sub rsp, K1_SIZE
    and rsp, -64
    mov [rsp+K1_SP], rax
    mov rdi, [rip+mv_type]
    mov esi, KF_W/4
    call type_row_bytes
    mov [rsp+K1_SB], rax
1:  xor ecx, ecx                    # four rows
    mov rax, r12
2:  mov [rsp+K1_I+rcx*8], rax
    mov rdx, [rip+mv_rb]
    imul rdx, rax
    add rdx, [rbp+SEG_W]
    mov [rsp+K1_P+rcx*8], rdx
    lea rdx, [rax+1]
    cmp rdx, r13
    cmovb rax, rdx
    inc ecx
    cmp ecx, 4
    jb 2b
    vxorps xmm0, xmm0, xmm0
    .irp i, 0, 1, 2, 3
    vmovaps [rsp+K1_S+32*\i], ymm0
    .endr
    mov qword ptr [rsp+K1_AT], 0
3:  mov rax, [rip+mv_nin]           # the next part of each
    shl rax, 2
    sub rax, [rsp+K1_AT]
    mov ecx, KF_W
    cmp rax, rcx
    cmova rax, rcx
    mov [rsp+K1_N], rax
    xor ebx, ebx
4:  mov rdi, [rip+mv_type]
    mov rsi, [rsp+K1_P+rbx*8]
    mov rax, rsi
    add rax, [rsp+K1_SB]
    mov [rsp+K1_P+rbx*8], rax
    mov rdx, rbx
    imul rdx, rdx, KF_W
    add rdx, rsp
    mov rcx, [rsp+K1_N]
    shr rcx, 2
    call dequant
    inc ebx
    cmp ebx, 4
    jb 4b
    mov rsi, [rbp+SEG_Q]
    add rsi, [rsp+K1_AT]
    mov rcx, [rsp+K1_N]
    .irp i, 0, 1, 2, 3
    vmovaps ymm\i, [rsp+K1_S+32*\i]
    .endr
    xor eax, eax
5:  vmovups ymm4, [rsi+rax]
    vmulps ymm5, ymm4, [rsp+rax]
    vmulps ymm6, ymm4, [rsp+rax+KF_W]
    vmulps ymm7, ymm4, [rsp+rax+2*KF_W]
    vmulps ymm8, ymm4, [rsp+rax+3*KF_W]
    vaddps ymm0, ymm0, ymm5
    vaddps ymm1, ymm1, ymm6
    vaddps ymm2, ymm2, ymm7
    vaddps ymm3, ymm3, ymm8
    add rax, 32
    cmp rax, rcx
    jb 5b
    .irp i, 0, 1, 2, 3
    vmovaps [rsp+K1_S+32*\i], ymm\i
    .endr
    add rcx, [rsp+K1_AT]
    mov [rsp+K1_AT], rcx
    shr rcx, 2
    cmp rcx, [rip+mv_nin]
    jb 3b
    mov r15, [rbp+SEG_Y]
    xor ecx, ecx
6:  mov rax, rcx
    shl rax, 5
    vmovaps ymm0, [rsp+rax+K1_S]
    vextractf128 xmm1, ymm0, 1
    vaddps xmm0, xmm0, xmm1
    vhaddps xmm0, xmm0, xmm0
    vhaddps xmm0, xmm0, xmm0
    mov rax, [rsp+K1_I+rcx*8]
    vmovss [r15+rax*4], xmm0
    inc ecx
    cmp ecx, 4
    jb 6b
    add r12, 4
    cmp r12, r13
    jb 1b
    mov rsp, [rsp+K1_SP]
    vzeroupper
    ret

# The row job for several tokens: rows rsi .. rdx of the half rdi of the matrix dnl_t, with
# the operations of dn_kf1 in its order.  A group of rows is opened to f32, FJ_W bytes of
# each, and multiplied with every activation.  Three rows meet three activations at once:
# nine products of eight values for six loads.  Of the activations FJ_COL bytes stay in the
# first-level cache while the rows of the group pass by in the second.  Rows or activations
# that are missing to three are the last one again.
.equ FJ_T, 9*32                     # bytes of the sums of such a tile
.equ FJ_S, FJ_ROWS                  # frame: the sums, of one part of a row to the next for
.equ FJ_A, FJ_S+FJ_ROWS/FJ_W/3*(TMAX+2)/3*FJ_T      # all tokens; three activations,
.equ FJ_Y, FJ_A+24                  # their results,
.equ FJ_R, FJ_Y+24                  # three values
.equ FJ_END, FJ_R+16                # the end of the rows
.equ FJ_CAP, FJ_END+8               # rows of a full group,
.equ FJ_N, FJ_CAP+8                 # of this one
.equ FJ_RB, FJ_N+8                  # bytes of a row,
.equ FJ_FB, FJ_RB+8                 # of a row in the file,
.equ FJ_FW, FJ_FB+8                 # of a part of it there
.equ FJ_AT, FJ_FW+8                 # where the part begins,
.equ FJ_PW, FJ_AT+8                 # and its length
.equ FJ_TS, FJ_PW+8                 # bytes of the sums of three activations, 0 for a row of
.equ FJ_TOK, FJ_TS+8                # one part; the token,
.equ FJ_SA, FJ_TOK+8                # and where its sums are
.equ FJ_SP, FJ_SA+8                 # the stack pointer of the caller
.equ FJ_SIZE, FJ_SP+8
dn_fjob:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rax, rsp                    # the opened rows begin 32 bytes behind a multiple of 64,
    sub rsp, FJ_SIZE+64             # the activations at one: an eight of a row and the same
    and rsp, -64                    # one of an activation lie in other banks of the cache
    add rsp, 32
    mov [rsp+FJ_SP], rax
    mov rbx, [rip+dnl_t]
    test rdi, rdi
    jz 1f
    mov rax, rbx                    # the rows of the second half follow
    lea rcx, [rip+tensors]
    sub rax, rcx
    shr rax, T_SHIFT
    lea rcx, [rip+t_split]
    mov rax, [rcx+rax*8]
    add rsi, rax
    add rdx, rax
1:  mov r12, rsi                    # r12 = row
    mov [rsp+FJ_END], rdx
    mov edi, [rbx+T_TYPE]
    mov rsi, [rbx+T_DIMS]
    lea rax, [rsi*4]
    mov [rsp+FJ_RB], rax
    call type_row_bytes
    mov [rsp+FJ_FB], rax
    mov edi, [rbx+T_TYPE]
    mov esi, FJ_W/4
    call type_row_bytes
    mov [rsp+FJ_FW], rax
    mov rcx, [rsp+FJ_RB]
    mov eax, FJ_W
    xor ebp, ebp
    cmp rcx, rax
    cmova rcx, rax
    seta bpl
    mov r13, rcx                    # r13 = from one opened row to the next
    mov eax, FJ_ROWS
    xor edx, edx
    div rcx
    cmp rax, FJ_MAX
    jbe 2f
    mov eax, FJ_MAX
2:  xor edx, edx
    mov ecx, 3
    div rcx
    imul rbp, rax
    imul rbp, rbp, FJ_T
    mov [rsp+FJ_TS], rbp
    lea rax, [rax+rax*2]
    mov [rsp+FJ_CAP], rax
.Lfj_group:
    mov rax, [rsp+FJ_END]
    sub rax, r12
    cmp rax, [rsp+FJ_CAP]
    cmova rax, [rsp+FJ_CAP]
    mov [rsp+FJ_N], rax
    mov qword ptr [rsp+FJ_AT], 0
.Lfj_part:                          # the next bytes of every row of the group
    mov rax, [rsp+FJ_RB]
    sub rax, [rsp+FJ_AT]
    cmp rax, r13
    cmova rax, r13
    mov [rsp+FJ_PW], rax
    mov r14, [rsp+FJ_AT]
    shr r14, 13
    imul r14, [rsp+FJ_FW]
    mov rax, [rsp+FJ_FB]
    imul rax, r12
    add r14, rax
    add r14, [rbx+T_DATA]
    mov r15, rsp
    mov rbp, [rsp+FJ_N]
3:  mov edi, [rbx+T_TYPE]
    mov rsi, r14
    mov rdx, r15
    mov rcx, [rsp+FJ_PW]
    shr rcx, 2
    call dequant
    add r14, [rsp+FJ_FB]
    add r15, r13
    dec rbp
    jnz 3b
    mov [rsp+FJ_TOK], rbp
    lea rax, [rsp+FJ_S]
    mov [rsp+FJ_SA], rax
.Lfj_acts:                          # the next three activations
    xor ecx, ecx
    mov rdx, [rsp+FJ_TOK]
4:  mov rax, [rip+dn_st]
    imul rax, rdx
    add rax, [rip+dn_ax]
    add rax, [rsp+FJ_AT]
    mov [rsp+FJ_A+rcx*8], rax
    mov rax, [rip+fj_ys]
    imul rax, rdx
    add rax, [rip+fj_y]
    mov [rsp+FJ_Y+rcx*8], rax
    lea rax, [rdx+1]
    cmp rax, [rip+dn_t]
    cmovb rdx, rax
    inc ecx
    cmp ecx, 3
    jb 4b
    cmp qword ptr [rsp+FJ_AT], 0
    jne 6f
    vxorps xmm0, xmm0, xmm0
    mov rdx, [rsp+FJ_SA]
    mov rcx, [rsp+FJ_N]
5:
    .irp i, 0, 1, 2, 3, 4, 5, 6, 7, 8
    vmovups [rdx+32*\i], ymm0
    .endr
    add rdx, FJ_T
    sub rcx, 3
    ja 5b
6:  mov rsi, [rsp+FJ_A]
    mov rdi, [rsp+FJ_A+8]
    mov r8, [rsp+FJ_A+16]
    xor r15d, r15d
.Lfj_col:
    lea rcx, [r15+FJ_COL]
    cmp rcx, [rsp+FJ_PW]
    cmova rcx, [rsp+FJ_PW]
    mov rdx, [rsp+FJ_SA]
    mov r9, rsp
    mov r14, [rsp+FJ_N]
.Lfj_rows:                          # three rows
    lea r10, [r9+r13]
    lea r11, [r9+r13*2]
    cmp r14, 2
    cmovb r10, r9
    cmovbe r11, r10
    vmovups ymm0, [rdx]
    vmovups ymm1, [rdx+32]
    vmovups ymm2, [rdx+64]
    vmovups ymm3, [rdx+96]
    vmovups ymm4, [rdx+128]
    vmovups ymm5, [rdx+160]
    vmovups ymm6, [rdx+192]
    vmovups ymm7, [rdx+224]
    vmovups ymm8, [rdx+256]
    mov rax, r15
    .balign 16
7:  vmovups ymm9, [rsi+rax]
    vmovups ymm10, [rdi+rax]
    vmovups ymm11, [r8+rax]
    vmovups ymm12, [r9+rax]
    vmulps ymm13, ymm12, ymm9
    vmulps ymm14, ymm12, ymm10
    vmulps ymm15, ymm12, ymm11
    vaddps ymm0, ymm0, ymm13
    vaddps ymm1, ymm1, ymm14
    vmovups ymm12, [r10+rax]
    vaddps ymm2, ymm2, ymm15
    vmulps ymm13, ymm12, ymm9
    vmulps ymm14, ymm12, ymm10
    vmulps ymm15, ymm12, ymm11
    vaddps ymm3, ymm3, ymm13
    vaddps ymm4, ymm4, ymm14
    vmovups ymm12, [r11+rax]
    vaddps ymm5, ymm5, ymm15
    vmulps ymm13, ymm12, ymm9
    vmulps ymm14, ymm12, ymm10
    vmulps ymm15, ymm12, ymm11
    vaddps ymm6, ymm6, ymm13
    vaddps ymm7, ymm7, ymm14
    vaddps ymm8, ymm8, ymm15
    add rax, 32
    cmp rax, rcx
    jb 7b
    vmovups [rdx], ymm0
    vmovups [rdx+32], ymm1
    vmovups [rdx+64], ymm2
    vmovups [rdx+96], ymm3
    vmovups [rdx+128], ymm4
    vmovups [rdx+160], ymm5
    vmovups [rdx+192], ymm6
    vmovups [rdx+224], ymm7
    vmovups [rdx+256], ymm8
    add rdx, FJ_T
    lea r9, [r9+r13*2]
    add r9, r13
    sub r14, 3
    ja .Lfj_rows
    mov r15, rcx
    cmp r15, [rsp+FJ_PW]
    jb .Lfj_col
    mov rax, [rsp+FJ_AT]
    add rax, [rsp+FJ_PW]
    cmp rax, [rsp+FJ_RB]
    jb 11f
    mov r8, [rsp+FJ_SA]             # the last part: the results
    mov r14, r12
8:  xor edx, edx                    # three rows with one activation: the sums of the upper
9:  vmovups ymm0, [r8]              # and the lower four, of two pairs
    vmovups ymm1, [r8+96]
    vmovups ymm2, [r8+192]
    vperm2f128 ymm3, ymm0, ymm1, 0x20
    vperm2f128 ymm0, ymm0, ymm1, 0x31
    vaddps ymm0, ymm0, ymm3
    vextractf128 xmm3, ymm2, 1
    vaddps xmm2, xmm2, xmm3
    vhaddps ymm0, ymm0, ymm2
    vhaddps ymm0, ymm0, ymm0        # rows 0 and 2, row 1
    vextractf128 xmm1, ymm0, 1
    vunpcklps xmm0, xmm0, xmm1
    vmovups [rsp+FJ_R], xmm0
    mov rsi, [rsp+FJ_Y+rdx*8]
    lea rsi, [rsi+r14*4]
    mov rcx, r12
    add rcx, [rsp+FJ_N]
    sub rcx, r14                    # rows there are
    mov eax, [rsp+FJ_R]
    mov [rsi], eax
    cmp rcx, 2
    jb 10f
    mov eax, [rsp+FJ_R+4]
    mov [rsi+4], eax
    je 10f
    mov eax, [rsp+FJ_R+8]
    mov [rsi+8], eax
10: add r8, 32
    inc edx
    cmp edx, 3
    jb 9b
    add r8, FJ_T-96
    add r14, 3
    sub rcx, 3
    ja 8b
11: mov rax, [rsp+FJ_TS]
    add [rsp+FJ_SA], rax
    mov rax, [rsp+FJ_TOK]
    add rax, 3
    mov [rsp+FJ_TOK], rax
    cmp rax, [rip+dn_t]
    jb .Lfj_acts
    mov rax, [rsp+FJ_AT]
    add rax, [rsp+FJ_PW]
    mov [rsp+FJ_AT], rax
    cmp rax, [rsp+FJ_RB]
    jb .Lfj_part
    add r12, [rsp+FJ_N]
    cmp r12, [rsp+FJ_END]
    jb .Lfj_group
    mov rsp, [rsp+FJ_SP]
    vzeroupper
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
