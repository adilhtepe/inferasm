# The second forward pass: dense decoders of the llama kind (dense.inc names them), with
# the numbers of the model read from the file and not constants of the source.
#
# hp_check (zhparam.s), the first thing model_init does, comes here.  A file whose
# general.architecture is none of dn_archs goes on to the pass of model.s; one of dn_archs
# never returns there: its command runs in this file.  So far that is `fwd`, with the
# output and the form of the dump file it has in main.s, and the options -t, -b and -l; those
# about the weights and about drafts change nothing here.
#
# The products, the norms, the exponential, the angles and the threads are those of the
# other files; what is here is the order of the pass, the rotation, the attention and the
# reading of the numbers.  The weights stay in the mapped file.  a64/dense.s is the same
# routine by routine and writes the same bits (T-DENSE), but where a block of an activation
# for a Q8_0 matrix has nothing above about 4e-37, or an infinity: see a64/qdot.s.
#
# Code and constants lie in zcode, the section behind .text that zhparam.s began, so
# nothing that was measured moves (zzhook.s, which sorts behind this file, has a routine of
# every pass); the variables lie in zvars.
.include "defs.inc"

.section zvars,"aw",@nobits
.balign 16
dn_v:       .skip V_N*8             # the numbers of the metadata
dn_dim:     .skip DM_N*8            # the extents that follow from them
dn_gt:      .skip G_N*8             # the tensors of the model
dn_lt:      .skip DN_MAXB << L_SHIFT    # and of the blocks
dn_used:    .skip MAX_TENSORS       # 1: the tensor has a place
dn_arch:    .skip 8                 # the entry of dn_archs
dn_alen:    .skip 8                 # the length of its name
dn_nused:   .skip 8
dn_nbuf:    .skip 64                # a name of a tensor
dn_inv:     .skip 8                 # f64: what a position turns every pair by
dn_kq:      .skip 8                 # f32: 1 / sqrt(width of a head)
dn_ctx:     .skip 8                 # cells of the caches
dn_past:    .skip 8                 # tokens in them
dn_t:       .skip 8                 # tokens of the batch
dn_ids:     .skip 8
dn_il:      .skip 8                 # the block, for the dump
dn_fd:      .skip 8                 # the dump file, or -1
dn_st:      .skip 8                 # bytes from a token to the next in what follows:
dn_h:       .skip 8                 # the stream
dn_x:       .skip 8                 # its norm, then what a half adds to it
dn_q:       .skip 8
dn_k:       .skip 8
dn_val:     .skip 8
dn_o:       .skip 8                 # what the heads have read
dn_g:       .skip 8                 # the gate,
dn_u:       .skip 8                 # and what it is multiplied with
dn_cs:      .skip 8                 # cos and sin of a position
dn_lg:      .skip 8                 # the logits, a vocabulary a token
dn_sc:      .skip 8                 # scores, a context a thread,
dn_scst:    .skip 8                 # so many bytes apart
dn_lcur:    .skip 8                 # the block whose attention the threads compute
    .skip 10*4096-(.-dn_v)          # whole pages, so that the variables of the program end
                                    # where they did within one (zzio.s says why)

.section zcode,"ax",@progbits
.balign 32
.include "dense.inc"
.balign 32
.globl dn_check, dn_batch, dn_open

# \reg = the vector of token r12 in \base.
.macro TOK reg, base
    mov \reg, r12
    imul \reg, [rip+dn_st]
    add \reg, [rip+\base]
.endm

# From hp_check (zhparam.s): rbp = the arguments ([rbp+8] the command).  Returns when the
# architecture is none of dn_archs; else runs the command and ends the program.
# Keeps rbx, rbp, r12 .. r15.
dn_check:
    lea rsi, [rip+dm_arch]
    call find_kv
    test rax, rax
    jz 9f
    cmp dword ptr [rax+K_TYPE], 8
    jne 9f
    mov rsi, [rax+K_VAL]
    mov rdx, [rsi]                  # rsi, rdx = the name in the file
    add rsi, 8
    lea rdi, [rip+dn_archs]
1:  cmp byte ptr [rdi], 0
    je 9f
    xor ecx, ecx
2:  cmp byte ptr [rdi+rcx], 0
    je 3f
    cmp rcx, rdx
    je 4f
    mov al, [rsi+rcx]
    cmp al, [rdi+rcx]
    jne 4f
    inc rcx
    jmp 2b
3:  cmp rcx, rdx
    je 5f
4:  add rdi, DN_ASIZE
    jmp 1b
5:  mov [rip+dn_arch], rdi
    mov [rip+dn_alen], rdx
    lea rsi, [rip+dm_fwd]
    mov rdi, [rbp+8]
    call str_eq
    je dn_fwd
    mov rsi, [rip+dn_arch]
    mov rdx, [rip+dn_alen]
    lea rdi, [rip+de_cmd]
    jmp dn_stop
9:  ret

# End the program: "inferasm: ", rdx bytes at rsi, the message rdi.
dn_stop:
    push rdi
    push rsi
    push rdx
    lea rsi, [rip+dm_pre]
    mov edx, 10
    call 1f
    pop rdx
    pop rsi
    call 1f
    pop rsi
    jmp die
1:  mov eax, SYS_write
    mov edi, 2
    syscall
    ret
# The same for a name of dense.inc at rsi that ends with a 0.
dn_stopz:
    xor edx, edx
1:  cmp byte ptr [rsi+rdx], 0
    je dn_stop
    inc rdx
    jmp 1b

# Read the metadata into dn_v and check them.  Clobbers every register but rsp.
dn_params:
    lea rbx, [rip+kvs]
    mov r12, [rip+n_kvs]
1:  test r12, r12
    jz 20f
    mov rsi, [rbx+K_KEY]            # "<architecture>."
    mov rdx, [rbx+K_KLEN]
    mov rcx, [rip+dn_alen]
    cmp rdx, rcx
    jbe 30f
    cmp byte ptr [rsi+rcx], '.'
    jne 30f
    mov rdi, [rip+dn_arch]
2:  dec rcx
    js 3f
    mov al, [rsi+rcx]
    cmp al, [rdi+rcx]
    jne 30f
    jmp 2b
3:  mov rcx, [rip+dn_alen]
    lea rsi, [rsi+rcx+1]            # rsi, rdx = the rest of the key
    sub rdx, rcx
    dec rdx
    lea rdi, [rip+dn_keys]
4:  cmp byte ptr [rdi], 0
    je 18f
    cmp rdx, DN_KSIZE-5             # (longer than any name of the table)
    ja 18f
    cmp byte ptr [rdi+4+rdx], 0
    jne 6f
    xor ecx, ecx
5:  cmp rcx, rdx
    je 7f
    mov al, [rsi+rcx]
    test al, al
    jz 6f
    cmp al, [rdi+4+rcx]
    jne 6f
    inc rcx
    jmp 5b
6:  add rdi, DN_KSIZE
    jmp 4b
30: cmp rdx, DM_ARCHLEN             # another key.  The architecture, of every file: this one
    jne 34f
    lea rdi, [rip+dm_arch]
    xor ecx, ecx
35: mov al, [rsi+rcx]
    cmp al, [rdi+rcx]
    jne 34f
    inc rcx
    cmp rcx, rdx
    jb 35b
    cmp dword ptr [rbx+K_TYPE], 8
    jne 17f
    mov rsi, [rbx+K_VAL]
    mov rcx, [rsi]
    cmp rcx, [rip+dn_alen]
    jne 17f
    mov rdi, [rip+dn_arch]
36: mov al, [rsi+8+rcx-1]
    cmp al, [rdi+rcx-1]
    jne 17f
    dec rcx
    jnz 36b
    jmp 19f
34: lea rdi, [rip+dn_fams]          # of a family that may be there?
31: cmp byte ptr [rdi], 0
    je 18f
    xor ecx, ecx
32: mov al, [rdi+rcx]
    test al, al
    jz 19f
    cmp rcx, rdx
    jae 33f
    cmp al, [rsi+rcx]
    jne 33f
    inc rcx
    jmp 32b
33: add rdi, DN_FSIZE
    jmp 31b
7:  mov ecx, [rbx+K_TYPE]
    mov rsi, [rbx+K_VAL]
    movzx r8d, byte ptr [rdi+1]     # the place in dn_v
    movzx eax, byte ptr [rdi]
    cmp eax, DK_F32
    je 10f
    cmp eax, DK_NONE
    je 11f
    cmp eax, DK_ANY
    je 19f
    cmp ecx, 4                      # u32, i32, u64, i64: from 0 to 2^31 - 1
    je 8f
    cmp ecx, 5
    je 8f
    cmp ecx, 10
    je 9f
    cmp ecx, 11
    jne 17f
9:  mov rdx, [rsi]
    jmp 91f
8:  mov edx, [rsi]
91: cmp rdx, 0x7fffffff
    ja 17f
    cmp eax, DK_ZERO
    jne 12f
    test rdx, rdx
    jnz 17f
    jmp 19f
10: cmp ecx, 6                      # a finite number above 0
    jne 17f
    mov edx, [rsi]
    lea eax, [rdx-1]
    cmp eax, 0x7f800000-1
    jae 17f
12: test rdx, rdx                   # (0 is "not in the file")
    jz 17f
    lea rax, [rip+dn_v]
    cmp qword ptr [rax+r8*8], 0     # a key that is there twice
    jne 17f
    mov [rax+r8*8], rdx
    jmp 19f
11: cmp ecx, 8
    jne 17f
    cmp qword ptr [rsi], 4
    jne 17f
    mov eax, [rsi+8]
    cmp eax, [rip+dm_none]
    je 19f
17: lea rdi, [rip+de_val]
    jmp 16f
18: lea rdi, [rip+de_key]
16: mov rsi, [rbx+K_KEY]
    mov rdx, [rbx+K_KLEN]
    jmp dn_stop
19: add rbx, 1 << K_SHIFT
    dec r12
    jmp 1b

20: lea rbx, [rip+dn_v]
    lea rsi, [rip+dn_keys]          # what has to be there
21: cmp byte ptr [rsi], 0
    je 22f
    movzx eax, byte ptr [rsi+1]
    cmp byte ptr [rsi+2], 0
    lea rsi, [rsi+DN_KSIZE]
    je 21b
    cmp qword ptr [rbx+rax*8], 0
    jne 21b
    sub rsi, DN_KSIZE-4
    lea rdi, [rip+de_val]
    jmp dn_stopz
.macro WANT at, cond                # the key of the place \at is to blame when \cond holds
    mov ecx, \at
    j\cond dn_blame
.endm
22: cmp qword ptr [rbx+V_NB*8], DN_MAXB
    WANT V_NB, a
    mov rax, [rbx+V_D*8]
    cmp rax, DN_MAXW
    WANT V_D, a
    test eax, 7
    WANT V_D, nz
    mov rax, [rbx+V_FF*8]
    cmp rax, DN_MAXW
    WANT V_FF, a
    test eax, 7
    WANT V_FF, nz
    mov r8, [rbx+V_H*8]
    cmp r8, DN_MAXH
    WANT V_H, a
    mov r9, [rbx+V_KV*8]            # not there: as many as heads
    test r9, r9
    cmovz r9, r8
    mov [rbx+V_KV*8], r9
    mov rax, r8
    xor edx, edx
    div r9
    test rdx, rdx
    WANT V_KV, nz
    mov r10, [rbx+V_KL*8]           # not there: the stream shared among the heads
    test r10, r10
    jnz 23f
    mov rax, [rbx+V_D*8]
    xor edx, edx
    div r8
    test rdx, rdx
    WANT V_H, nz
    mov r10, rax
23: mov [rbx+V_KL*8], r10
    cmp r10, DN_MAXHW
    WANT V_KL, a
    test r10, r10
    WANT V_KL, z
    test r10d, 15
    WANT V_KL, nz
    mov rax, [rbx+V_VL*8]           # not there: the stream shared among the heads, too
    test rax, rax
    jnz 24f
    mov rax, [rbx+V_D*8]
    xor edx, edx
    div r8
24: cmp rax, r10
    WANT V_VL, ne
    mov rax, [rbx+V_ROT*8]
    test rax, rax
    jz 25f
    cmp rax, r10
    WANT V_ROT, ne
25: mov rax, r8
    imul rax, r10
    cmp rax, DN_MAXW
    WANT V_H, a
    cmp qword ptr [rbx+V_BASE*8], 0
    jne 26f
    mov ecx, [rip+dc_base]
    mov [rbx+V_BASE*8], rcx
26: cmp dword ptr [rbx+V_BASE*8], DN_MINBASE
    WANT V_BASE, b
    lea rdi, [rip+dn_dim]
    mov qword ptr [rdi+DM_1*8], 1
    mov [rdi+DM_Q*8], rax
    imul r9, r10
    mov [rdi+DM_K*8], r9
    mov [rdi+DM_H*8], r10
    shr r10, 1
    mov [rdi+DM_R*8], r10
    mov rax, [rbx+V_D*8]
    mov [rdi+DM_D*8], rax
    mov rax, [rbx+V_FF*8]
    mov [rdi+DM_F*8], rax
    ret
# ecx = a place of dn_v: stop, naming its key.
dn_blame:
    lea rsi, [rip+dn_keys]
1:  cmp byte ptr [rsi], DK_F32
    ja 2f                           # (the kinds without a place)
    cmp [rsi+1], cl
    je 3f
2:  add rsi, DN_KSIZE
    jmp 1b
3:  add rsi, 4
    lea rdi, [rip+de_val]
    jmp dn_stopz

# Find the tensors of a table and check their extents.  rbx = the table, r15 = the places
# they go to, r14 = the end of what stands before their names in dn_nbuf.
# Clobbers every register but rbx, rsp and r12 .. r15.
dn_find:
    push rbx
    push r12
1:  cmp byte ptr [rbx+4], 0
    je 9f
    lea rsi, [rbx+4]                # the name
    mov rdi, r14
2:  mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    test al, al
    jnz 2b
    mov rax, [rip+dn_arch]
    mov eax, [rax+DN_NAME]
    mov ecx, DN_QKNORM
    cmp byte ptr [rbx+1], DT_QKN
    je 21f
    mov ecx, DN_FREQS
    cmp byte ptr [rbx+1], DT_FRQ
    jne 3f
21: test eax, ecx
    jz 8f
3:  lea rsi, [rip+dn_nbuf]
    call find_tensor
    test rax, rax
    jnz 4f
    cmp byte ptr [rbx+1], DT_FRQ
    jbe 8f
    lea rsi, [rip+dn_nbuf]
    lea rdi, [rip+de_miss]
    jmp dn_stopz
4:  mov r12, rax
    lea rcx, [rip+tensors]          # it has a place
    sub rax, rcx
    shr rax, T_SHIFT
    lea rcx, [rip+dn_used]
    mov byte ptr [rcx+rax], 1
    inc qword ptr [rip+dn_nused]
    lea rcx, [rip+dn_dim]
    movzx eax, byte ptr [rbx+2]
    mov rax, [rcx+rax*8]
    cmp rax, [r12+T_DIMS]
    jne 7f
    movzx eax, byte ptr [rbx+3]
    mov rax, [rcx+rax*8]
    cmp rax, [r12+T_DIMS+8]
    jne 7f
    cmp qword ptr [r12+T_DIMS+16], 1
    jne 7f
    cmp qword ptr [r12+T_DIMS+24], 1
    jne 7f
    cmp byte ptr [rbx+3], DM_1
    jne 5f
    mov rdi, [r12+T_DIMS]           # one extent: its values as f32
    shl rdi, 2
    call alloc
    mov rdi, r12
    mov r12, rax
    mov rdx, rax
    call tensor_f32
5:  movzx eax, byte ptr [rbx]
    mov [r15+rax*8], r12
8:  add rbx, DN_TSIZE
    jmp 1b
7:  lea rsi, [rip+dn_nbuf]
    lea rdi, [rip+de_dims]
    jmp dn_stopz
9:  pop r12
    pop rbx
    ret

# Read the model and make room for dn_ctx tokens, TMAX a batch.  Clobbers every register
# but rsp.
dn_init:
    call dn_params
    lea rsi, [rip+dm_split]         # a split model: are all its tensors here?
    call find_kv
    test rax, rax
    jz 101f
    cmp dword ptr [rax+K_TYPE], 2   # (a u16, as gguf-split writes it)
    jne 102f
    mov rax, [rax+K_VAL]
    cmp word ptr [rax], 1
    jbe 101f
    lea rsi, [rip+dm_total]
    call find_kv
    test rax, rax
    jz 102f
    mov ecx, [rax+K_TYPE]           # (an i32; a u32 will do)
    sub ecx, 4
    cmp ecx, 1
    ja 102f
    mov rax, [rax+K_VAL]
    mov eax, [rax]
    cmp rax, [rip+n_tensors]
    je 101f
102:
    lea rsi, [rip+dm_split]
    lea rdi, [rip+de_split]
    jmp dn_stopz
101:
    lea rsi, [rip+dn_gtens+4]       # the vocabulary is as large as the lookup table
    call find_tensor
    test rax, rax
    jz 1f
    mov rax, [rax+T_DIMS+8]
    cmp rax, DN_MAXV
    mov ecx, V_VOC
    ja dn_blame
    mov [rip+dn_dim+DM_V*8], rax
    mov rcx, [rip+dn_v+V_VOC*8]
    test rcx, rcx
    jz 1f
    cmp rax, rcx
    mov ecx, V_VOC
    jne dn_blame
1:  lea rbx, [rip+dn_gtens]
    lea r15, [rip+dn_gt]
    lea r14, [rip+dn_nbuf]
    call dn_find
    cmp qword ptr [rip+dn_gt+G_OUT*8], 0
    jne 2f
    mov rax, [rip+dn_gt+G_EMBD*8]
    mov [rip+dn_gt+G_OUT*8], rax
2:  xor r13d, r13d                  # the blocks
3:  mov eax, [rip+dm_blk]
    lea r14, [rip+dn_nbuf]
    mov [r14], eax
    add r14, 4
    mov eax, r13d                   # below 256: up to three digits
    mov ecx, 100
    xor r8d, r8d
4:  xor edx, edx
    div ecx
    or r8d, eax
    jnz 5f
    cmp ecx, 1
    jne 6f
5:  add al, '0'
    mov [r14], al
    inc r14
6:  mov r9d, edx
    mov eax, ecx
    xor edx, edx
    mov ecx, 10
    div ecx
    mov ecx, eax
    mov eax, r9d
    test ecx, ecx
    jnz 4b
    mov byte ptr [r14], '.'
    inc r14
    mov r15, r13
    shl r15, L_SHIFT
    lea rax, [rip+dn_lt]
    add r15, rax
    lea rbx, [rip+dn_ltens]
    call dn_find
    mov rdi, [rip+dn_dim+DM_K*8]    # its caches, f32
    imul rdi, [rip+dn_ctx]
    shl rdi, 2
    mov rbx, rdi
    call alloc
    mov [r15+L_CK*8], rax
    mov rdi, rbx
    call alloc
    mov [r15+L_CV*8], rax
    inc r13
    cmp r13, [rip+dn_v+V_NB*8]
    jb 3b
    mov rax, [rip+dn_nused]         # every tensor of the file has a place
    cmp rax, [rip+n_tensors]
    je 8f
    lea rcx, [rip+dn_used]
    lea rbx, [rip+tensors]
7:  cmp byte ptr [rcx], 0
    lea rcx, [rcx+1]
    lea rbx, [rbx+(1<<T_SHIFT)]
    jne 7b
    mov rsi, [rbx-(1<<T_SHIFT)+T_NAME]
    mov rdx, [rbx-(1<<T_SHIFT)+T_NLEN]
    lea rdi, [rip+de_extra]
    jmp dn_stop

8:  xor ecx, ecx                    # half of the rows of a matrix for each half of the
    lea rsi, [rip+tensors]          # threads, where the products are given out in shares
    lea rdi, [rip+t_split]
81: mov rax, [rsi+T_DIMS+8]
    shr rax, 1
    mov [rdi+rcx*8], rax
    add rsi, 1 << T_SHIFT
    inc rcx
    cmp rcx, [rip+n_tensors]
    jb 81b
    mov rax, [rip+dn_v+V_D*8]       # the vectors of a batch
    mov rcx, [rip+dn_v+V_FF*8]
    cmp rax, rcx
    cmovb rax, rcx
    mov rcx, [rip+dn_dim+DM_Q*8]
    cmp rax, rcx
    cmovb rax, rcx
    lea rax, [rax*4+64+63]
    and rax, -64
    mov [rip+dn_st], rax
    imul r12, rax, TMAX
    lea rbx, [rip+dn_h]
9:  mov rdi, r12
    call alloc
    mov [rbx], rax
    add rbx, 8
    lea rax, [rip+dn_lg]
    cmp rbx, rax
    jb 9b
    mov rdi, [rip+dn_dim+DM_V*8]
    imul rdi, rdi, TMAX*4
    call alloc
    mov [rip+dn_lg], rax
    mov rax, [rip+dn_ctx]
    lea rax, [rax*4+64+63]
    and rax, -64
    mov [rip+dn_scst], rax
    mov rdi, [rip+pool_n]
    imul rdi, rax
    call alloc
    mov [rip+dn_sc], rax

    mov rdi, [rip+dn_dim+DM_R*8]    # what a position turns pair i by: base^(-i / pairs)
    shl rdi, 3
    call alloc
    mov [rip+dn_inv], rax
    vcvtss2sd xmm0, xmm0, dword ptr [rip+dn_v+V_BASE*8]
    call dn_log
    vmovapd xmm6, xmm0
    vcvtsi2sd xmm7, xmm7, qword ptr [rip+dn_dim+DM_R*8]
    xor r12d, r12d
10: vcvtsi2sd xmm0, xmm0, r12
    vmulsd xmm0, xmm0, xmm6
    vdivsd xmm0, xmm0, xmm7
    call dn_nexp
    mov rcx, [rip+dn_gt+G_FREQ*8]
    test rcx, rcx
    jz 11f
    mov edx, [rcx+r12*4]
    sub edx, DN_MINFREQ
    cmp edx, 0x7f800000-DN_MINFREQ
    jae 12f
    vcvtss2sd xmm1, xmm1, dword ptr [rcx+r12*4]
    vdivsd xmm0, xmm0, xmm1
11: mov rcx, [rip+dn_inv]
    vmovsd [rcx+r12*8], xmm0
    inc r12
    cmp r12, [rip+dn_dim+DM_R*8]
    jb 10b
    jmp 13f
12: lea rsi, [rip+dn_gtens+G_FREQ*DN_TSIZE+4]
    lea rdi, [rip+de_freq]
    jmp dn_stopz
13: vcvtsi2ss xmm0, xmm0, qword ptr [rip+dn_dim+DM_H*8]
    vsqrtss xmm0, xmm0, xmm0
    vmovss xmm1, [rip+dc_one]
    vdivss xmm0, xmm1, xmm0
    vmovss [rip+dn_kq], xmm0
    lea rcx, [rip+kf_tab_avx]       # the kernels for K rows as the file has them, of the
    mov rdx, [rip+env_isa]          # level in use (zenv.s)
    lea rax, [rip+kf_tab_avx2]
    cmp rdx, 1
    cmove rcx, rax
    lea rax, [rip+kf_tab_vnni]
    cmp rdx, 2
    cmove rcx, rax
    lea rax, [rip+kf_tab_avx512]
    cmp rdx, 3
    cmove rcx, rax
    mov [rip+env_kf], rcx
    ret

.balign 4
dc_one:     .float 1.0

# xmm0 = log(xmm0), f64, for a finite normal number above 0: x = m 2^e with m in
# [1/sqrt 2, sqrt 2), log m = 2 atanh((m-1)/(m+1)) as a series of 13 terms.
# Clobbers rax, rcx, rdx, xmm1-xmm5.
dn_log:
    vmovq rax, xmm0
    mov rcx, rax
    shr rcx, 52
    sub rcx, 1023
    mov rdx, 0x000fffffffffffff
    and rax, rdx
    mov rdx, 0x3ff0000000000000
    or rax, rdx
    vmovq xmm0, rax
    mov eax, 1
    vcvtsi2sd xmm5, xmm5, rax       # 1
    vucomisd xmm0, [rip+dc_sqrt2]
    jb 1f
    vaddsd xmm1, xmm5, xmm5
    vdivsd xmm0, xmm0, xmm1
    inc rcx
1:  vsubsd xmm1, xmm0, xmm5
    vaddsd xmm2, xmm0, xmm5
    vdivsd xmm1, xmm1, xmm2         # s
    vmulsd xmm2, xmm1, xmm1
    vxorpd xmm0, xmm0, xmm0
    mov eax, 25
2:  vcvtsi2sd xmm3, xmm3, rax
    vdivsd xmm3, xmm5, xmm3
    vmulsd xmm0, xmm0, xmm2
    vaddsd xmm0, xmm0, xmm3
    sub eax, 2
    jns 2b
    vmulsd xmm0, xmm0, xmm1
    vaddsd xmm0, xmm0, xmm0
    vcvtsi2sd xmm3, xmm3, rcx
    vmulsd xmm3, xmm3, [rip+dc_ln2]
    vaddsd xmm0, xmm0, xmm3
    ret

# xmm0 = exp(-xmm0), f64, for |x| < 700: -x = n log 2 + r, the series of exp r with 18
# terms, the exponent n.  Clobbers rax, rcx, xmm1-xmm5.
dn_nexp:
    vxorpd xmm1, xmm1, xmm1
    vsubsd xmm0, xmm1, xmm0
    vmulsd xmm1, xmm0, [rip+dc_iln2]
    vcvtsd2si rcx, xmm1             # nearest
    vcvtsi2sd xmm1, xmm1, rcx
    vmulsd xmm1, xmm1, [rip+dc_ln2]
    vsubsd xmm0, xmm0, xmm1         # r
    mov eax, 1
    vcvtsi2sd xmm5, xmm5, rax
    vmovapd xmm1, xmm5
    mov eax, 18
1:  vcvtsi2sd xmm2, xmm2, rax
    vdivsd xmm2, xmm0, xmm2
    vmulsd xmm1, xmm1, xmm2
    vaddsd xmm1, xmm1, xmm5
    dec eax
    jnz 1b
    add rcx, 1023
    shl rcx, 52
    vmovq xmm2, rcx
    vmulsd xmm0, xmm1, xmm2
    ret

# `inferasm fwd <dump file, or -> <ids> <files...>`, from dn_check: the most likely next
# token after every token, batch_n tokens at a time.  Does not return.
dn_fwd:
    cmp qword ptr [rip+lora_count], 0
    je 1f
    lea rsi, [rip+de_lora]
    jmp die
1:  mov rdi, [rbp+24]               # room for the ids: fewer than characters
    xor eax, eax
2:  inc rax
    cmp byte ptr [rdi+rax-1], 0
    jne 2b
    lea rdi, [rax*4]
    call alloc
    mov [rip+dn_ids], rax
    mov rbx, rax
    mov r13, [rbp+24]
    xor r12d, r12d
3:  mov rsi, r13                    # a number; from 2^31 - 1 on it stays there, an id that
    xor eax, eax                    # is in no vocabulary
    mov edx, 0x7fffffff
31: movzx ecx, byte ptr [rsi]
    sub ecx, '0'
    cmp ecx, 9
    ja 32f
    lea rax, [rax+rax*4]
    lea rax, [rcx+rax*2]
    cmp rax, rdx
    cmova rax, rdx
    inc rsi
    jmp 31b
32: cmp rsi, r13
    je .Ldn_ids
    mov r13, rsi
    mov [rbx+r12*4], eax
    inc r12
    cmp byte ptr [r13], 0
    je 4f
    cmp byte ptr [r13], ','
    jne .Ldn_ids
    inc r13
    cmp byte ptr [r13], 0           # one comma may follow the last
    jne 3b
4:  mov [rip+dn_ctx], r12
    mov r14, rbp
    push r12
    call dn_init
    pop r12
    mov rax, [rip+dn_v+V_CTX*8]
    test rax, rax
    jz 5f
    cmp r12, rax
    ja .Ldn_ctx
5:  mov qword ptr [rip+dn_fd], -1
    mov rdi, [rbp+16]
    cmp word ptr [rdi], '-'         # "-" and the terminator: no dump file
    je 6f
    call dn_open
6:  mov r15, [rip+dn_ids]
7:  mov rdi, r15                    # a batch
    mov rsi, [rip+batch_n]
    cmp rsi, r12
    cmova rsi, r12
    mov r14, rsi
    call dn_batch
    xor r13d, r13d                  # a token of it
8:  mov rbx, [rip+dn_dim+DM_V*8]
    mov rsi, rbx
    imul rsi, r13
    shl rsi, 2
    add rsi, [rip+dn_lg]
    vmovss xmm0, [rsi]
    xor edx, edx
    mov eax, 1
9:  cmp rax, rbx
    jae 11f
    vmovss xmm1, [rsi+rax*4]
    vucomiss xmm1, xmm0
    jbe 10f
    vmovaps xmm0, xmm1
    mov rdx, rax
10: inc rax
    jmp 9b
11: push rdx
    lea rsi, [rip+dm_pos]
    call out_cstr
    mov rax, [rip+dn_past]
    sub rax, r14
    add rax, r13
    call out_u64
    lea rsi, [rip+dm_amax]
    call out_cstr
    pop rax
    call out_u64
    mov al, 10
    call out_char
    inc r13
    cmp r13, r14
    jb 8b
    call out_flush
    lea r15, [r15+r14*4]
    sub r12, r14
    jnz 7b
    jmp exit_ok
.Ldn_ids:
    lea rsi, [rip+de_ids]
    jmp die
.Ldn_ctx:
    lea rsi, [rip+de_ctx]
    jmp die

# Compute the next tokens.  rdi = ids (u32), rsi = how many, 1 .. TMAX, for which dn_ctx
# has room behind dn_past.  Leaves the logits of token i at dn_lg + i * vocabulary * 4
# and adds the tokens to dn_past.  Clobbers all caller-saved registers.
dn_batch:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov [rip+dn_t], rsi
    mov rbp, rdi
    mov qword ptr [rip+mv_jobno], 0 # (blas.s: the products of a pass are numbered)
    mov dword ptr [rip+dn_il], -1
    xor r12d, r12d
1:  mov r13d, [rbp+r12*4]
    cmp r13, [rip+dn_dim+DM_V*8]
    jae .Ldn_tok
    mov rbx, [rip+dn_gt+G_EMBD*8]
    mov edi, [rbx+T_TYPE]
    mov rsi, [rbx+T_DIMS]
    call type_row_bytes
    imul rax, r13
    add rax, [rbx+T_DATA]
    mov rsi, rax
    mov edi, [rbx+T_TYPE]
    TOK rdx, dn_h
    mov rcx, [rbx+T_DIMS]
    call dequant
    call dn_angle
    inc r12
    cmp r12, [rip+dn_t]
    jb 1b
    lea rdi, [rip+dd_embd]
    mov rsi, [rip+dn_h]
    call dn_dump
    xor r13d, r13d
    lea rbx, [rip+dn_lt]            # rbx = the tensors of the block
2:  mov [rip+dn_il], r13d
    call dn_attn
    call dn_ffn
    lea rdi, [rip+dd_last]
    mov rsi, [rip+dn_h]
    call dn_dump
    add rbx, 1 << L_SHIFT
    inc r13
    cmp r13, [rip+dn_v+V_NB*8]
    jb 2b
    mov dword ptr [rip+dn_il], -1
    mov r8, [rip+dn_gt+G_ONORM*8]
    call dn_norms
    mov rdi, [rip+dn_gt+G_OUT*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_lg]
    mov rcx, [rip+dn_dim+DM_V*8]
    shl rcx, 2
    call dn_mul
    xor r12d, r12d
3:  mov rdx, [rip+dn_dim+DM_V*8]
    mov rsi, rdx
    imul rsi, r12
    shl rsi, 2
    add rsi, [rip+dn_lg]
    lea rdi, [rip+dd_logits]
    call dn_record
    inc r12
    cmp r12, [rip+dn_t]
    jb 3b
    mov rax, [rip+dn_t]
    add [rip+dn_past], rax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
.Ldn_tok:
    lea rsi, [rip+de_tok]
    jmp die

# cos and sin of the angles of token r12 (its pairs of cos, then those of sin).  The angle
# is formed and brought into one turn in f64: as f32 it would be 0.004 off at 100,000.
# Clobbers rax, rcx, rdx, rsi, rdi, xmm0-xmm7.
dn_angle:
    push rbx
    push r14
    push r15
    TOK r15, dn_cs
    mov rax, [rip+dn_past]
    add rax, r12
    vcvtsi2sd xmm7, xmm7, rax
    mov r14, [rip+dn_inv]
    xor ebx, ebx
1:  vmulsd xmm0, xmm7, [r14+rbx*8]
    vmulsd xmm1, xmm0, [rip+dc_i2pi]
    vroundsd xmm1, xmm1, xmm1, 1    # down
    vmulsd xmm1, xmm1, [rip+dc_2pi]
    vsubsd xmm0, xmm0, xmm1
    vcvtsd2ss xmm0, xmm0, xmm0
    call sincos
    mov rcx, [rip+dn_dim+DM_R*8]
    lea rcx, [r15+rcx*4]
    vmovss [r15+rbx*4], xmm1
    vmovss [rcx+rbx*4], xmm0
    inc rbx
    cmp rbx, [rip+dn_dim+DM_R*8]
    jb 1b
    pop r15
    pop r14
    pop rbx
    ret

# The RMS norm of the stream of every token into dn_x, with the weights r8.
# Clobbers rax, rcx, rdx, rsi, r12, ymm0-ymm3.
dn_norms:
    xor r12d, r12d
1:  TOK rsi, dn_h
    TOK rdx, dn_x
    mov rcx, [rip+dn_v+V_D*8]
    vmovss xmm0, [rip+dn_v+V_EPS*8]
    call rms_norm
    inc r12
    cmp r12, [rip+dn_t]
    jb 1b
    ret

# x[i] += y[i].  rsi = x, rdx = y, rcx = n, a multiple of 8.  Clobbers rcx, rdx, rsi, ymm0.
dn_add:
1:  vmovups ymm0, [rsi]
    vaddps ymm0, ymm0, [rdx]
    vmovups [rsi], ymm0
    add rsi, 32
    add rdx, 32
    sub rcx, 8
    ja 1b
    ret

# dn_x of every token to its stream.  Clobbers rcx, rdx, rsi, r12, ymm0.
dn_adds:
    xor r12d, r12d
1:  TOK rsi, dn_h
    TOK rdx, dn_x
    mov rcx, [rip+dn_v+V_D*8]
    call dn_add
    inc r12
    cmp r12, [rip+dn_t]
    jb 1b
    ret

# One product for all tokens.  rdi = the matrix, rsi = the activation of the first token
# (the others dn_st apart), rdx = its result, rcx = bytes from a result to the next.
# Clobbers all caller-saved registers.
dn_mul:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    call mv_begin
    xor r12d, r12d
1:  mov rdi, r12
    mov rsi, r13
    call mv_act
    add r13, [rip+dn_st]
    inc r12
    cmp r12, [rip+dn_t]
    jb 1b
    mov rdi, rbx
    xor esi, esi
    mov rdx, [rbx+T_DIMS+8]
    call mv_seg
    xor r12d, r12d
2:  mov rdi, r12
    mov rsi, r14
    call mv_pair
    add r14, r15
    inc r12
    cmp r12, [rip+dn_t]
    jb 2b
    call mv_run
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The attention half of the block rbx: dn_h += attention(norm(dn_h)).
# Keeps rbx, rbp, r13.  Clobbers the other registers.
dn_attn:
    push rbp
    push r13
    mov r8, [rbx+L_AN*8]
    call dn_norms
    mov rdi, [rbx+L_Q*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_q]
    mov rcx, [rip+dn_st]
    call dn_mul
    mov rdi, [rbx+L_K*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_k]
    mov rcx, [rip+dn_st]
    call dn_mul
    mov rdi, [rbx+L_V*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_val]
    mov rcx, [rip+dn_st]
    call dn_mul
    xor r12d, r12d
1:  TOK rsi, dn_q                   # a token: q,
    mov rdx, [rbx+L_QB*8]
    mov r15, [rbx+L_QN*8]
    mov r14, [rip+dn_v+V_H*8]
    mov rcx, [rip+dn_dim+DM_Q*8]
    call dn_heads
    TOK rsi, dn_k                   # k,
    mov rdx, [rbx+L_KB*8]
    mov r15, [rbx+L_KN*8]
    mov r14, [rip+dn_v+V_KV*8]
    mov rcx, [rip+dn_dim+DM_K*8]
    call dn_heads
    mov rdx, [rbx+L_VB*8]           # v
    test rdx, rdx
    jz 2f
    TOK rsi, dn_val
    mov rcx, [rip+dn_dim+DM_K*8]
    call dn_add
2:  mov r8, [rip+dn_past]           # its heads of k and v into the caches: a head has all
    add r8, r12                     # its cells one after the other
    imul r8, [rip+dn_dim+DM_H*8]
    shl r8, 2                       # r8 = the cell in the caches of a head
    mov r9, [rip+dn_ctx]
    imul r9, [rip+dn_dim+DM_H*8]
    shl r9, 2                       # r9 = the size of those
    TOK r10, dn_k
    TOK r11, dn_val
    mov r14, [rip+dn_v+V_KV*8]
3:  mov rsi, r10
    mov rdi, [rbx+L_CK*8]
    add rdi, r8
    mov rcx, [rip+dn_dim+DM_H*8]
    call vec_copy
    mov r10, rsi
    mov rsi, r11
    mov rdi, [rbx+L_CV*8]
    add rdi, r8
    mov rcx, [rip+dn_dim+DM_H*8]
    call vec_copy
    mov r11, rsi
    add r8, r9
    dec r14
    jnz 3b
    inc r12
    cmp r12, [rip+dn_t]
    jb 1b
    mov [rip+dn_lcur], rbx
    lea rdi, [rip+dn_ajob]
    call pool_run
    mov rdi, [rbx+L_O*8]
    mov rsi, [rip+dn_o]
    mov rdx, [rip+dn_x]
    mov rcx, [rip+dn_st]
    call dn_mul
    lea rdi, [rip+dd_attn]
    mov rsi, [rip+dn_x]
    call dn_dump
    call dn_adds
    pop r13
    pop rbp
    ret

# The heads of q or k of token r12: the bias, the norm, the rotation.  rsi = the values,
# rcx = how many, rdx = the bias or 0, r15 = the weights of the norm or 0, r14 = heads.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r13, r14, ymm0-ymm5.
dn_heads:
    mov r13, rsi
    test rdx, rdx
    jz 1f
    call dn_add
1:  test r15, r15
    jz 2f
    mov rsi, r13
    mov rdx, r13
    mov rcx, [rip+dn_dim+DM_H*8]
    mov r8, r15
    vmovss xmm0, [rip+dn_v+V_EPS*8]
    call rms_norm
2:  TOK r8, dn_cs                   # r8 = cos, r9 = sin
    mov rcx, [rip+dn_dim+DM_R*8]
    lea r9, [r8+rcx*4]
    mov rsi, r13
    mov rax, [rip+dn_arch]
    test dword ptr [rax+DN_NAME], DN_HALVES
    jz 4f
    lea rdx, [rsi+rcx*4]
3:  vmovups ymm0, [rsi]             # x[i] with x[i + d/2], eight pairs
    vmovups ymm1, [rdx]
    vmulps ymm2, ymm0, [r8]
    vmulps ymm3, ymm1, [r9]
    vsubps ymm2, ymm2, ymm3
    vmulps ymm0, ymm0, [r9]
    vmulps ymm1, ymm1, [r8]
    vaddps ymm0, ymm0, ymm1
    vmovups [rsi], ymm2
    vmovups [rdx], ymm0
    add rsi, 32
    add rdx, 32
    add r8, 32
    add r9, 32
    sub rcx, 8
    ja 3b
    jmp 5f
4:  vmovss xmm0, [rsi]              # x[2i] with x[2i + 1]
    vmovss xmm1, [rsi+4]
    vmulss xmm2, xmm0, [r8]
    vmulss xmm3, xmm1, [r9]
    vsubss xmm2, xmm2, xmm3
    vmulss xmm0, xmm0, [r9]
    vmulss xmm1, xmm1, [r8]
    vaddss xmm0, xmm0, xmm1
    vmovss [rsi], xmm2
    vmovss [rsi+4], xmm0
    add rsi, 8
    add r8, 4
    add r9, 4
    dec rcx
    jnz 4b
5:  mov rcx, [rip+dn_dim+DM_H*8]
    lea r13, [r13+rcx*4]
    dec r14
    jnz 1b
    ret

# Job of a thread (rdi = its index): its share of the heads of all tokens.  A head reads
# the cells up to its own token: the softmax of q . k / sqrt(d) weighs v.
dn_ajob:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    mov r15, rdi
    imul r15, [rip+dn_scst]
    add r15, [rip+dn_sc]            # r15 = the scores
    mov rsi, rdi
    mov rdi, [rip+dn_t]
    imul rdi, [rip+dn_v+V_H*8]
    mov rcx, [rip+pool_n]
    call part_range
    mov rbx, rax                    # rbx = a head of a token
    mov [rsp], rdx
1:  cmp rbx, [rsp]
    jae 9f
    mov rax, rbx
    xor edx, edx
    div qword ptr [rip+dn_v+V_H*8]
    mov r12, rax                    # r12 = the token
    mov r13, rdx                    # r13 = the head
    mov rax, [rip+dn_v+V_H*8]       # its head of k and v
    xor edx, edx
    div qword ptr [rip+dn_v+V_KV*8]
    mov rcx, rax
    mov rax, r13
    xor edx, edx
    div rcx
    imul rax, [rip+dn_ctx]
    mov rcx, [rip+dn_dim+DM_H*8]
    shl rcx, 2
    imul rax, rcx
    mov r14, rax                    # r14 = where its cells begin
    imul r13, rcx
    TOK rax, dn_q
    add rax, r13
    mov [rsp+8], rax                # q
    TOK rax, dn_o
    add rax, r13
    mov [rsp+16], rax               # the result
    mov rax, [rip+dn_past]
    lea rax, [rax+r12+1]
    mov [rsp+24], rax               # cells
    mov rax, [rip+dn_lcur]
    mov rbp, [rax+L_CK*8]
    add rbp, r14
    xor r13d, r13d
2:  mov rsi, [rsp+8]
    mov rdx, rbp
    mov rcx, [rip+dn_dim+DM_H*8]
    lea rbp, [rbp+rcx*4]
    call dot_f32
    vmulss xmm0, xmm0, [rip+dn_kq]
    vmovss [r15+r13*4], xmm0
    inc r13
    cmp r13, [rsp+24]
    jb 2b
    mov rsi, r15
    mov rcx, r13
    call dn_softmax
    mov rax, [rip+dn_lcur]
    mov rdx, [rax+L_CV*8]
    add rdx, r14
    mov rdi, [rsp+16]
    mov rcx, [rip+dn_dim+DM_H*8]
    vxorps ymm0, ymm0, ymm0
    xor eax, eax
3:  vmovups [rdi+rax*4], ymm0
    add rax, 8
    cmp rax, rcx
    jb 3b
    xor r13d, r13d
4:  vbroadcastss ymm2, [r15+r13*4]
    xor eax, eax
5:  vmulps ymm0, ymm2, [rdx+rax*4]
    vaddps ymm0, ymm0, [rdi+rax*4]
    vmovups [rdi+rax*4], ymm0
    add rax, 8
    cmp rax, rcx
    jb 5b
    lea rdx, [rdx+rcx*4]
    inc r13
    cmp r13, [rsp+24]
    jb 4b
    inc rbx
    jmp 1b
9:  vzeroupper
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# x = softmax(x), as softmax of model.s: exp(x - max) / sum, the sum in f64 and in the
# order of the index.  rsi = x, rcx = n > 0; the room is a multiple of 8.
# Clobbers rax, r8, ymm0-ymm5.
dn_softmax:
    vmovss xmm4, [rsi]
    mov r8d, 1
1:  cmp r8, rcx
    jae 2f
    vmaxss xmm4, xmm4, [rsi+r8*4]
    inc r8
    jmp 1b
2:  vshufps xmm4, xmm4, xmm4, 0
    vinsertf128 ymm4, ymm4, xmm4, 1
    xor r8d, r8d
3:  vmovups ymm0, [rsi+r8*4]
    vsubps ymm0, ymm0, ymm4
    call vexp8
    vmovups [rsi+r8*4], ymm0
    add r8, 8
    cmp r8, rcx
    jb 3b
    vxorpd xmm5, xmm5, xmm5
    xor r8d, r8d
5:  vcvtss2sd xmm0, xmm0, dword ptr [rsi+r8*4]
    vaddsd xmm5, xmm5, xmm0
    inc r8
    cmp r8, rcx
    jb 5b
    vcvtsd2ss xmm5, xmm5, xmm5
    vmovss xmm0, [rip+dc_one]
    vdivss xmm0, xmm0, xmm5
    vshufps xmm0, xmm0, xmm0, 0
    vinsertf128 ymm0, ymm0, xmm0, 1
    xor r8d, r8d
4:  vmulps ymm1, ymm0, [rsi+r8*4]
    vmovups [rsi+r8*4], ymm1
    add r8, 8
    cmp r8, rcx
    jb 4b
    ret

# The feed-forward half of the block rbx: dn_h += down(silu(gate x) * up x), x = norm(dn_h).
# Keeps rbx, rbp, r13.  Clobbers the other registers.
dn_ffn:
    mov r8, [rbx+L_FN*8]
    call dn_norms
    mov rdi, [rbx+L_FG*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_g]
    mov rcx, [rip+dn_st]
    call dn_mul
    mov rdi, [rbx+L_FU*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_u]
    mov rcx, [rip+dn_st]
    call dn_mul
    xor r12d, r12d
1:  TOK rsi, dn_g
    TOK rdx, dn_u
    mov rcx, [rip+dn_v+V_FF*8]
    call swiglu
    inc r12
    cmp r12, [rip+dn_t]
    jb 1b
    mov rdi, [rbx+L_FD*8]
    mov rsi, [rip+dn_g]
    mov rdx, [rip+dn_x]
    mov rcx, [rip+dn_st]
    call dn_mul
    lea rdi, [rip+dd_ffn]
    mov rsi, [rip+dn_x]
    call dn_dump
    jmp dn_adds

# Open the dump file.  rdi = path.  Clobbers rax, rcx, rdx, rsi, rdi, r11.
dn_open:
    mov eax, SYS_open
    mov esi, 0x241                  # O_WRONLY | O_CREAT | O_TRUNC
    mov edx, 0644
    syscall
    test rax, rax
    js 1f
    mov [rip+dn_fd], rax
    ret
1:  lea rsi, [rip+de_dump]
    jmp die

# A vector of the width of the stream of every token to the dump file, when one is open.
# rdi = name, rsi = the vector of the first token.  Nothing with -l, the logits only.
# Clobbers the caller-saved registers and r12.
dn_dump:
    cmp qword ptr [rip+dn_fd], 0
    jl 9f
    cmp qword ptr [rip+dump_logits_only], 0
    jne 9f
    push r14
    push r15
    mov r14, rdi
    mov r15, rsi
    xor r12d, r12d
1:  mov rdi, r14
    mov rsi, r15
    mov rdx, [rip+dn_v+V_D*8]
    call dn_record
    add r15, [rip+dn_st]
    inc r12
    cmp r12, [rip+dn_t]
    jb 1b
    pop r15
    pop r14
9:  ret
# One record of token r12, in the form of dump_vec (model.s): name[24], block, 0, position,
# count, then the values.  rdi = name, rsi = values, rdx = count.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r11.
dn_record:
    cmp qword ptr [rip+dn_fd], 0
    jl 9f
    mov r8, rsi
    mov r9, rdx
    sub rsp, 40
    vxorps xmm0, xmm0, xmm0
    vmovups [rsp], xmm0
    vmovups [rsp+16], xmm0
    xor ecx, ecx
1:  mov al, [rdi+rcx]
    test al, al
    jz 2f
    mov [rsp+rcx], al
    inc ecx
    jmp 1b
2:  mov eax, [rip+dn_il]
    mov [rsp+24], eax
    mov rax, [rip+dn_past]
    add rax, r12
    mov [rsp+32], eax
    mov [rsp+36], r9d
    mov rsi, rsp
    mov edx, 40
    call 3f
    mov rsi, r8
    lea rdx, [r9*4]
    call 3f
    add rsp, 40
9:  ret
3:  mov eax, SYS_write              # all rdx bytes at rsi
    mov rdi, [rip+dn_fd]
    syscall
    test rax, rax
    jle 4f
    add rsi, rax
    sub rdx, rax
    jnz 3b
    ret
4:  lea rsi, [rip+de_dump]
    jmp die
