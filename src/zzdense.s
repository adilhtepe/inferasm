# The second forward pass: dense decoders of the llama kind (dense.inc names them), with
# the numbers of the model read from the file and not constants of the source.
#
# hp_check (zhparam.s), the first thing model_init does, comes here.  A file whose
# general.architecture is none of dn_archs goes on to the pass of model.s; one of dn_archs
# never returns there: its command runs in this file.  Those are `fwd`, with the output and
# the form of the dump file it has in main.s, `gen`, `embed` and `serve` (of embeddings), and
# the options -t, -b and -l; those about the weights and about drafts change nothing here.
#
# The norms, the exponential, the angles and the threads are those of the other files, the
# products and the place of the weights are in zzdnmul.s; what is here is the order of the
# pass, the rotation, the attention and the reading of the numbers.  The caches hold half
# floats.  The AArch64 port is made from this file (tools/a64/port.py)
# and writes the same bits (T-DENSE), but where a block of an activation
# for a Q8_0 matrix has nothing above about 4e-37, or an infinity: see a64/qdot.s.
#
# Code and constants lie in zcode, the section behind .text that zhparam.s began, so
# nothing that was measured moves (zzhook.s, which sorts behind this file, has a routine of
# every pass); the variables lie in zvars.
.include "defs.inc"

.equ DN_GRPS, 4
.equ DN_GRP, 1 << DN_GRPS          # tokens whose heads are computed together (dn_ajob)

.section zvars,"aw",@nobits
.balign 16
dn_v:       .skip V_N*8             # the numbers of the metadata
dn_dim:     .skip DM_N*8            # the extents that follow from them
dn_gt:      .skip G_N*8             # the tensors of the model
dn_lt:      .skip DN_MAXB << L_SHIFT    # and of the blocks
dn_used:    .skip MAX_TENSORS       # 1: the tensor has a place
dn_arch:    .skip 8                 # the entry of dn_archs
dn_alen:    .skip 8                 # the length of its name
dn_fl:      .skip 8                 # its flags, and DB_EXPERTS
dn_isc:     .skip 8                 # f32: 1 / the scale of the logits
dn_ku:      .skip 8                 # experts of a token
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
dn_sc:      .skip 8                 # scores, DN_GRP contexts a thread,
dn_scst:    .skip 8                 # so many bytes apart
dn_lcur:    .skip 8                 # the block in work
dn_nw:      .skip 8                 # the weights of the norm in work
em_eos:     .skip 8                 # embeddings: the token that ends every text, -1 = none
em_ids:     .skip 8                 # the tokens of a text
em_on:      .skip 8                 # 1: the pass computes no logits (an embedding; gen, whose dn_last does)
em_most:    .skip 8                 # the server: tokens a text may have
em_req:     .skip 8                 # its request,
em_text:    .skip 8                 # a text of it,
em_lfd:     .skip 8                 # and the socket it listens on
em_dim:     .skip 8                 # values of a vector: the width of the model, or fewer
em_had:     .skip 8                 # the tokens whose keys and values the caches hold (0: nobody
em_nhad:    .skip 8                 # asks, the command), and how many
em_kept:    .skip 8                 # tokens of the request that were not read again
dn_opts:    .skip 8                 # the options of the line, a bit each (main.s), from cmd_nums
gn_nend:    .skip 8                 # gen: how many tokens end a text,
gn_end:     .skip DN_NEND*4         # and which (u32)
    .skip 18*4096-(.-dn_v)          # whole pages, so that the variables of the program end
                                    # where they did within one (zzio.s says why)

.section zcode,"ax",@progbits
.balign 32
.equ DN_HYBRID, 1                   # with zzdnlin.s
.include "dense.inc"
.balign 32
.globl dn_fd                         # zzchat.s
.globl dn_blame, dn_blame2, dn_aout, dn_qkv, dn_q, dn_k, dn_val, dn_o, dn_u, dn_x      # zzdnlin.s
.globl dn_params                    # zzchat.s
.globl dn_check, dn_batch, dn_open, dn_opts
.globl dn_gt, dn_st, dn_t, dn_lcur                 # zzdnmul.s
.globl dn_x, dn_g, dn_u, dn_o, dn_fl, dn_ku, dn_softmax, dn_out, dd_ffn     # zzdnmoe.s
.globl dn_v, dn_lt, dn_dim, dn_ctx, dn_past, dn_lg, dn_arch, dn_last, dn_init, dn_whole     # zzchat.s
.globl dn_first, dn_tokid, dn_adds_bos, dn_ends, gn_end, gn_nend, em_on, em_name, em_j1, em_j2, em_je1, em_je2, dm_kbos, dm_keos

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
5:  call few_none                   # (zzfew.s) -e and -E are for the other pass
    mov [rip+dn_arch], rdi
    mov [rip+dn_alen], rdx
    mov eax, [rdi+DN_NAME]
    mov [rip+dn_fl], rax
    lea rsi, [rip+dm_fwd]
    mov rdi, [rbp+8]
    call str_eq
    je dn_fwd
    lea rsi, [rip+dm_gen]
    mov rdi, [rbp+8]
    call str_eq
    je dn_gen
    lea rsi, [rip+em_word]
    mov rdi, [rbp+8]
    call str_eq
    je dn_embed
    lea rsi, [rip+em_word2]
    mov rdi, [rbp+8]
    call str_eq
    je em_serve
    lea rsi, [rip+dn_word3]
    mov rdi, [rbp+8]
    call str_eq
    je dn_decide
    mov rsi, [rip+dn_arch]
    mov rdx, [rip+dn_alen]
    lea rdi, [rip+em_cmd]
    jmp dn_stop
9:  ret

dn_decide:
    cmp qword ptr [rip+lora_count], 0
    je dnc_decide                   # (zzchat.s)
    lea rsi, [rip+de_lora]
    jmp die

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
    xor r9d, r9d
4:  cmp byte ptr [rdi], 0
    je 40f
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
40: xor r9d, 1                      # then the keys of zzdnlin.s
    jz 18f
    mov rdi, [rip+dn_arch]
    test dword ptr [rdi+DN_NAME], DN_LIN
    jz 18f
    lea rdi, [rip+dl_keys]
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
7:  movzx eax, byte ptr [rdi+3]     # not with these flags: on to the next of the name
    test eax, eax
    jz 71f
    bt [rip+dn_fl], rax
    jnc 6b
71: mov ecx, [rbx+K_TYPE]
    mov rsi, [rbx+K_VAL]
    movzx r8d, byte ptr [rdi+1]     # the place in dn_v
    movzx eax, byte ptr [rdi]
    cmp eax, DK_F32
    je 10f
    cmp eax, DK_NONE
    je 11f
    cmp eax, DK_ANY
    je 19f
    cmp eax, DK_ARR
    je 13f
    cmp eax, DK_YARN
    je 14f
    cmp eax, DK_F32Z
    je 15f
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
    cmp eax, DK_OPT
    je 92f
    cmp eax, DK_ZERO
    jne 12f
    test rdx, rdx
    jnz 17f
    jmp 19f
13: mov rdx, rsi                    # an array
    cmp ecx, 9
    je 12f
    jmp 17f
92: test rdx, rdx
    jz 19f
    jmp 12f
15: cmp ecx, 6                      # the same, or 0
    jne 17f
    test dword ptr [rsi], 0x7fffffff
    jz 19f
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
14: cmp ecx, 8                      # "yarn", or as below
    jne 17f
    cmp qword ptr [rsi], 4
    jne 17f
    mov edx, 1
    mov eax, [rsi+8]
    cmp eax, [rip+dm_yarn]
    je 12b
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
    movzx ecx, byte ptr [rsi+3]
    cmp byte ptr [rsi+2], 0
    lea rsi, [rsi+DN_KSIZE]
    je 21b
    test ecx, ecx
    jz 211f
    bt [rip+dn_fl], rcx
    jnc 21b
211:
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
    mov rax, [rip+dn_arch]
    mov r11d, [rax+DN_NAME]
    and r11d, DN_LIN                # r11d = DN_LIN or 0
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
    test r11d, r11d                 # (dl_params looks at it)
    jnz 25f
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
    cmp qword ptr [rbx+V_YARN*8], 0
    jne 28f
    mov ecx, V_YF                   # without YaRN none of its keys: another scaling, or
27: cmp qword ptr [rbx+rcx*8], 0    # numbers that say nothing
    jne dn_blame
    inc ecx
    cmp ecx, V_TS
    jbe 27b
    jmp 281f
28: cmp dword ptr [rbx+V_YF*8], DN_MINBASE
    WANT V_YF, b
    cmp qword ptr [rbx+V_YO*8], 0
    WANT V_YO, e
    cmp dword ptr [rbx+V_BASE*8], DN_MINBASE    # (all pairs turn alike: none is slower)
    WANT V_BASE, e
    cmp qword ptr [rbx+V_YB*8], 0
    jne 282f
    mov qword ptr [rbx+V_YB*8], DN_YB
282:
    cmp qword ptr [rbx+V_YS*8], 0
    jne 281f
    mov qword ptr [rbx+V_YS*8], DN_YS
281:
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
    test r11d, r11d
    jnz dl_params
    mov rcx, [rbx+V_E*8]            # experts
    test rcx, rcx
    jz 29f
    mov [rdi+DM_E*8], rcx
    cmp rcx, DN_MAXE
    WANT V_E, a
    mov r8, [rbx+V_EU*8]
    lea rcx, [r8-1]
    cmp rcx, DN_MAXU
    WANT V_EU, ae
    cmp r8, [rbx+V_E*8]
    WANT V_EU, a
    mov [rip+dn_ku], r8
    mov rcx, [rbx+V_XF*8]           # their width: that of the feed-forward part without a
    test rcx, rcx                   # key, as for the shared one
    cmovz rcx, rax
    mov [rbx+V_XF*8], rcx
    mov [rdi+DM_X*8], rcx
    mov rdx, rcx
    cmp rdx, DN_MAXW
    WANT V_XF, a
    test edx, 7
    WANT V_XF, nz
    add rdx, 8191                   # slots for the activations of all of them (zzdnmul.s)
    shr rdx, 13
    imul rdx, r8
    cmp rdx, DN_MAXU
    WANT V_EU, a
    mov rdx, [rbx+V_SF*8]
    test rdx, rdx
    cmovz rdx, rax
    mov [rbx+V_SF*8], rdx
    mov [rdi+DM_XS*8], rdx
    cmp rdx, DN_MAXW
    WANT V_SF, a
    test edx, 7
    WANT V_SF, nz
    bts qword ptr [rip+dn_fl], DB_EXPERTS
29: ret
# ecx = a place of dn_v: stop, naming its key.  Does not return.
dn_blame:
    lea rsi, [rip+dn_keys]
dn_blame2:                          # the same, rsi = the table with the key; neither returns
1:  cmp byte ptr [rsi], DK_OPT
    jbe 4f
    cmp byte ptr [rsi], DK_ARR      # (the kinds between have no place)
    jb 2f
4:  cmp [rsi+1], cl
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
1:  cmp byte ptr [rbx+DN_THEAD], 0
    je 9f
    lea rsi, [rbx+DN_THEAD]         # the name
    mov rdi, r14
2:  mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    test al, al
    jnz 2b
    movzx ecx, byte ptr [rbx+5]     # the flag a model with it has,
    test ecx, ecx
    jz 21f
    bt [rip+dn_fl], rcx
    jnc 8f
21: movzx ecx, byte ptr [rbx+6]     # and the one it has not
    test ecx, ecx
    jz 3f
    bt [rip+dn_fl], rcx
    jc 8f
3:  lea rsi, [rip+dn_nbuf]
    call find_tensor
    test rax, rax
    jnz 4f
    cmp byte ptr [rbx+1], 0
    je 8f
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
    movzx eax, byte ptr [rbx+4]
    mov rax, [rcx+rax*8]
    cmp rax, [r12+T_DIMS+16]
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
    cmp qword ptr [rip+dn_v+V_NB*8], 0     # (a server has read the numbers already)
    jne 1f
    call dn_params
1:  lea rsi, [rip+dm_split]           # a split model: are all its tensors here?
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
    lea rsi, [rip+dn_gtens+DN_THEAD]       # the vocabulary is as large as the lookup table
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
    mov rax, [rip+dn_arch]
    test dword ptr [rax+DN_NAME], DN_LIN
    jz 31f
    call dl_table                   # (zzdnlin.s: two kinds of blocks)
31: call dn_find
    call dl_conv
    mov rdi, r13                    # its caches, f16, or the states of a linear block
    call dl_room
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

8:  call dnl_weights                # where they lie and in which form (zzdnmul.s)
    mov rax, [rip+dn_v+V_D*8]       # the vectors of a batch
    mov rcx, [rip+dn_v+V_FF*8]
    cmp rax, rcx
    cmovb rax, rcx
    .irp m, DM_Q, DM_X, DM_XS
    mov rcx, [rip+dn_dim+\m*8]
    cmp rax, rcx
    cmovb rax, rcx
    .endr
    call dl_widest
    add rax, 255                    # (zeros behind a vector, for the rows with such: zzdnmul.s)
    and rax, -256
    lea rax, [rax*4+64]
    mov [rip+dn_st], rax
    imul r12, rax, TMAX
    lea rbx, [rip+dn_h]
9:  mov rdi, r12
    lea rax, [rip+dn_g]             # of the gate and its partner one for every expert that
    cmp rbx, rax                    # a token uses
    je 91f
    lea rax, [rip+dn_u]
    cmp rbx, rax
    jne 92f
91: mov rax, [rip+dn_ku]
    test rax, rax
    jz 92f
    imul rdi, rax
92: call alloc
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
    shl rdi, DN_GRPS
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
12: lea rsi, [rip+dn_gtens+G_FREQ*DN_TSIZE+DN_THEAD]
    lea rdi, [rip+de_freq]
    jmp dn_stopz
13: vcvtsi2ss xmm0, xmm0, qword ptr [rip+dn_dim+DM_H*8]
    vsqrtss xmm0, xmm0, xmm0
    vmovss xmm1, [rip+dc_one]
    vdivss xmm0, xmm1, xmm0
    cmp dword ptr [rip+dn_v+V_KQ*8], 0
    je 14f
    vmovss xmm0, [rip+dn_v+V_KQ*8]
14: vmovss [rip+dn_kq], xmm0
    cmp qword ptr [rip+dn_v+V_YARN*8], 0
    je 141f
    call dn_yarn
    vmovss xmm1, [rip+dc_one]
141:
    cmp dword ptr [rip+dn_v+V_SL*8], 0
    je 15f
    vdivss xmm1, xmm1, [rip+dn_v+V_SL*8]
    vmovss [rip+dn_isc], xmm1
15: ret

# YaRN, for the pairs of dn_inv.  A pair that turns more than V_YB times in the V_YO tokens the
# model was first made for stays as it is, one that turns less than V_YS times goes V_YF times
# slower, and those between by as much as their number is between the two.  cos and sin would then
# be multiplied with 1 + log(V_YF) / 10, divided by 1 + V_YM log(V_YF) / 10; here the scores are,
# with the square, since q and k are both turned.  Clobbers rax, rcx, rdx, r8, r9, xmm0-xmm7.
dn_yarn:
    vcvtss2sd xmm0, xmm0, dword ptr [rip+dn_v+V_BASE*8]
    call dn_log
    vmovq r8, xmm0
    vcvtss2sd xmm0, xmm0, dword ptr [rip+dn_v+V_YB*8]
    call .Ldn_turns
    vroundsd xmm0, xmm0, xmm0, 1    # down
    vxorpd xmm1, xmm1, xmm1
    vmaxsd xmm0, xmm0, xmm1
    vmovq r9, xmm0
    vcvtss2sd xmm0, xmm0, dword ptr [rip+dn_v+V_YS*8]
    call .Ldn_turns
    vroundsd xmm0, xmm0, xmm0, 2    # up
    vmovq xmm7, r9                  # xmm7 = the first pair that changes
    mov rcx, [rip+dn_dim+DM_R*8]
    lea rax, [rcx+rcx-1]            # (the width of a head less 1, as others have it)
    vcvtsi2sd xmm1, xmm1, rax
    vminsd xmm0, xmm0, xmm1         # the first of those that change by all
    vsubsd xmm0, xmm0, xmm7
    vmaxsd xmm6, xmm0, [rip+dc_thou]
    vcvtss2sd xmm4, xmm4, dword ptr [rip+dn_v+V_YF*8]
    vcvtss2sd xmm5, xmm5, dword ptr [rip+dc_one]
    vdivsd xmm4, xmm5, xmm4
    vsubsd xmm4, xmm5, xmm4         # what a turn loses at most
    mov rdx, [rip+dn_inv]
    xor eax, eax
1:  vcvtsi2sd xmm0, xmm0, rax
    vsubsd xmm0, xmm0, xmm7
    vdivsd xmm0, xmm0, xmm6
    vxorpd xmm1, xmm1, xmm1
    vmaxsd xmm0, xmm0, xmm1
    vminsd xmm0, xmm0, xmm5
    vmulsd xmm0, xmm0, xmm4
    vsubsd xmm0, xmm5, xmm0
    vmulsd xmm0, xmm0, [rdx+rax*8]
    vmovsd [rdx+rax*8], xmm0
    inc rax
    cmp rax, rcx
    jb 1b
    vcvtss2sd xmm0, xmm0, dword ptr [rip+dn_v+V_YF*8]
    call dn_log
    vmulsd xmm0, xmm0, [rip+dc_tenth]
    vcvtss2sd xmm1, xmm1, dword ptr [rip+dn_v+V_YM*8]
    vmulsd xmm1, xmm1, xmm0
    vcvtss2sd xmm5, xmm5, dword ptr [rip+dc_one]
    vaddsd xmm0, xmm0, xmm5
    vaddsd xmm1, xmm1, xmm5
    vdivsd xmm0, xmm0, xmm1
    vmulsd xmm0, xmm0, xmm0
    vcvtss2sd xmm1, xmm1, dword ptr [rip+dn_kq]
    vmulsd xmm0, xmm0, xmm1
    vcvtsd2ss xmm0, xmm0, xmm0
    vmovss [rip+dn_kq], xmm0
    ret
# xmm0 = the number of the pair, with a fraction, that turns xmm0 times in V_YO tokens; r8 = the
# logarithm of the base.  Clobbers rax, rcx, rdx, xmm1-xmm5.
.Ldn_turns:
    vmulsd xmm0, xmm0, [rip+dc_2pi]
    vcvtsi2sd xmm1, xmm1, qword ptr [rip+dn_v+V_YO*8]
    vdivsd xmm0, xmm1, xmm0
    call dn_log
    vcvtsi2sd xmm1, xmm1, qword ptr [rip+dn_dim+DM_R*8]
    vmulsd xmm0, xmm0, xmm1
    vmovq xmm1, r8
    vdivsd xmm0, xmm0, xmm1
    ret

.balign 8
dc_tenth:   .double 0.1
dc_thou:    .double 0.001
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
    call dn_best
    push rdx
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

# ---- embeddings ----
# A model that was trained for it gives one vector for a text: the values behind the last
# block and the output norm at the last token, scaled to the length 1.  The file says so
# with <architecture>.pooling_type = 3, and with tokenizer.ggml.add_eos_token which token
# ends every text (the vector is read there).  Other poolings are not built.
em_word:    .asciz "embed"
em_kadd:    .asciz "tokenizer.ggml.add_eos_token"
em_word2:   .asciz "serve"
dn_word3:   .asciz "decide"
em_cmd:     .asciz ": of the commands that run a model the architecture has fwd, gen, embed, decide and serve\n"
em_post:    .asciz "POST /v1/embeddings"
em_kname:   .asciz "general.name"
em_dflt:    .asciz "embedding"
em_kinput:  .asciz "input"
em_kfmt:    .asciz "encoding_format"
em_kdim:    .asciz "dimensions"
em_vfloat:  .asciz "float"
em_j1:      .asciz "{\"object\":\"list\",\"data\":[{\"id\":\""
em_j2:      .asciz "\",\"object\":\"model\",\"created\":0,\"owned_by\":\"inferasm\"}]}"
em_j3:      .asciz "{\"object\":\"list\",\"data\":["
em_j4:      .asciz "{\"object\":\"embedding\",\"index\":"
em_j5:      .asciz ",\"embedding\":["
em_j6:      .asciz "]}"
em_j7:      .asciz "],\"model\":\""
em_j8:      .asciz "\",\"usage\":{\"prompt_tokens\":"
em_j9:      .asciz ",\"total_tokens\":"
em_j10:     .asciz "}}"
em_je1:     .asciz "{\"error\":{\"message\":\""
em_je2:     .asciz "\",\"type\":\"invalid_request_error\"}}"
em_m_in:    .asciz "input must be a text, a list of texts, a list of token ids or a list of such lists, and not empty"
em_m_id:    .asciz "a token id must be a whole number below the size of the vocabulary"
em_m_fmt:   .asciz "encoding_format must be float or base64"
em_m_dim:   .asciz "dimensions must be a whole number from 1 to the width of the model"
em_m_ctx:   .asciz "a text has more tokens than this server reads for one"
em_m_none:  .asciz "a text has no token"
em_m_many:  .asciz "the vectors of so many texts do not fit one answer"
em_m_nan:   .asciz "the model gives no vector for a text: its values are no numbers, or all 0"
em_vb64:    .asciz "base64"
em_j5b:     .asciz ",\"embedding\":\""
em_j6b:     .asciz "\"}"
em_b64:     .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
em_l1:      .asciz "inferasm: embeddings: "
em_l2:      .asciz " texts, "
em_l3:      .asciz " tokens ("
em_l3b:     .asciz " not read again) in "
em_l4:      .asciz " ms\n"
em_e_pool:  .asciz "inferasm: embed: the model file does not say that the vector of a text is that of its last token (pooling_type 3): no embedding model the engine knows\n"
em_e_eos:   .asciz "inferasm: embed: the model file adds an end token to every text and names none of its vocabulary\n"
em_e_none:  .asciz "inferasm: embed: the text has no token\n"
em_e_ctx:   .asciz "inferasm: embed: the text has more tokens than the context_length of the model\n"
em_e_nan:   .asciz "inferasm: embed: the model gives no vector for the text: its values are no numbers, or all 0\n"
em_e_bos:   .asciz "inferasm: embed: the model file puts a token before every text (tokenizer.ggml.add_bos_token), which is not built\n"
em_e_voc:   .asciz "inferasm: embed: the tokenizer of the model file has more tokens than the model has rows for\n"
.balign 8
em_1e9:     .double 1000000000.0
em_abs:     .quad 0x7fffffffffffffff
em_one:     .double 1.0
em_huge:    .double 1.0e300

# `inferasm embed <text> <files...>`, from dn_check: the vector of the text, as a JSON
# array on one line.  Does not return.
dn_embed:
    cmp qword ptr [rip+lora_count], 0
    je 1f
    lea rsi, [rip+de_lora]
    jmp die
1:  call em_end
    mov rsi, [rbp+16]
    xor edx, edx
2:  cmp byte ptr [rsi+rdx], 0
    je 3f
    inc rdx
    jmp 2b
3:  push rdx
    lea rdi, [rdx*4+8]              # a token has a byte at the least; one more for the end
    call alloc
    mov [rip+em_ids], rax
    pop rdx
    mov rdi, rax
    mov rsi, [rbp+16]
    lea rcx, [rdx+1]
    call tok_encode
    mov rdi, [rip+em_ids]
    mov rcx, [rip+em_eos]
    cmp rcx, -1
    je 4f
    mov [rdi+rax*4], ecx
    inc rax
4:  test rax, rax
    lea rsi, [rip+em_e_none]
    jz die
    mov r12, rax
    mov [rip+dn_ctx], rax
    call dn_whole
    push r12
    call dn_init
    pop r12
    call em_model
    mov rax, [rip+dn_v+V_CTX*8]
    test rax, rax
    jz 6f
    cmp r12, rax
    lea rsi, [rip+em_e_ctx]
    ja die
6:  mov rdi, [rip+em_ids]
    mov rsi, r12
    call em_run
    test rax, rax
    lea rsi, [rip+em_e_nan]
    jz die
    mov rbx, rax                    # the vector
    xor r12d, r12d
    mov al, '['
    call out_char
7:  test r12, r12
    jz 8f
    mov al, ','
    call out_char
8:  vcvtss2sd xmm0, xmm0, dword ptr [rbx+r12*4]
    sub rsp, 32
    mov rdi, rsp
    call em_num
    mov rsi, rsp
    mov rdx, rdi
    sub rdx, rsi
    call out_bytes
    add rsp, 32
    inc r12
    cmp r12, [rip+dn_v+V_D*8]
    jb 7b
    mov al, ']'
    call out_char
    mov al, 10
    call out_char
    jmp exit_ok

# The token that ends every text -> em_eos, -1 when the file adds none.  Before dn_init:
# the keys of the tokenizer are not among its numbers.  Stops the program when the file
# says to add one and names none.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
em_end:
    mov qword ptr [rip+em_eos], -1
    call dn_adds_bos
    test eax, eax
    lea rsi, [rip+em_e_bos]
    jnz die
    lea rsi, [rip+em_kadd]
    call find_kv
    test rax, rax
    jz 9f
    cmp dword ptr [rax+K_TYPE], 7   # a bool
    jne 9f
    mov rax, [rax+K_VAL]
    cmp byte ptr [rax], 0
    je 9f
    lea rsi, [rip+dm_keos]
    call find_kv
    test rax, rax
    jz 8f
    mov ecx, [rax+K_TYPE]           # a u32 or an i32
    sub ecx, 4
    cmp ecx, 1
    ja 8f
    mov rax, [rax+K_VAL]
    mov eax, [rax]
    mov [rip+em_eos], rax
9:  ret
8:  lea rsi, [rip+em_e_eos]
    jmp die

# Behind dn_init: is it a model for embeddings, and is its end token one of the
# vocabulary?  Stops the program if not.
em_model:
    cmp qword ptr [rip+dn_v+V_POOL*8], 3
    lea rsi, [rip+em_e_pool]
    jne die
    mov rax, [rip+em_eos]
    cmp rax, -1
    je 1f
    cmp rax, [rip+dn_dim+DM_V*8]
    lea rsi, [rip+em_e_eos]
    jae die
1:  mov rax, [rip+tok_n]            # a token without a row would end a server at the request
    cmp rax, [rip+dn_dim+DM_V*8]    # that has it
    lea rsi, [rip+em_e_voc]
    ja die
    mov rax, [rip+dn_v+V_D*8]
    mov [rip+em_dim], rax
    ret

# The vector of a text.  rdi = its tokens, rsi = how many (1 or more, at most dn_ctx)
# -> rax = the vector, em_dim floats, of the length 1; it stays until the next pass.
# rax = 0 when the model gives none: values that are no numbers, or all 0.  The tokens go
# through the model batch_n at a time; the vector is the first em_dim values of the output
# norm of the last one, scaled in double precision.
# With em_had the tokens are remembered, and those the text has in common with the
# beginning of the one before are not read again: their keys and values are in the caches,
# and a value has the same bits whatever batch it was computed in (T-DENSE, T-EMBED).  The
# last token is always read: its output norm is the vector.
# Clobbers all caller-saved registers.
em_run:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r15, rdi
    mov r13, rsi
    mov qword ptr [rip+dn_past], 0
    mov qword ptr [rip+dn_fd], -1   # no dump file
    mov qword ptr [rip+em_on], 1
    mov rdi, [rip+em_had]
    test rdi, rdi
    jz 1f
    lea rdx, [r13-1]
    mov rcx, [rip+em_nhad]
    cmp rcx, rdx
    cmova rcx, rdx                  # so many at the most
    xor eax, eax
11: cmp rax, rcx
    jae 12f
    mov edx, [rdi+rax*4]
    cmp edx, [r15+rax*4]
    jne 12f
    inc rax
    jmp 11b
12: cmp qword ptr [rip+dl_n], 0      # (a linear block has nothing of them but its state)
    je 13f
    xor eax, eax
13: mov [rip+dn_past], rax
    add [rip+em_kept], rax
    mov [rip+em_nhad], r13
    mov rsi, r15
    mov rcx, r13
    rep movsd
    lea r15, [r15+rax*4]
    sub r13, rax
1:  mov rdi, r15
    mov rsi, [rip+batch_n]
    cmp rsi, r13
    cmova rsi, r13
    mov r14, rsi
    call dn_batch
    lea r15, [r15+r14*4]
    sub r13, r14
    jnz 1b
    lea r12, [r14-1]                # the last token of the last batch
    TOK rsi, dn_x
    mov rcx, [rip+em_dim]
    vxorpd xmm1, xmm1, xmm1
    xor eax, eax
2:  vcvtss2sd xmm0, xmm0, dword ptr [rsi+rax*4]
    vmulsd xmm0, xmm0, xmm0
    vaddsd xmm1, xmm1, xmm0
    inc rax
    cmp rax, rcx
    jb 2b
    vsqrtsd xmm1, xmm1, xmm1
    vmovsd xmm2, [rip+em_one]
    vxorpd xmm3, xmm3, xmm3
    vucomisd xmm1, xmm3             # all zeros, or a value that is no number
    jbe 5f
    vucomisd xmm1, [rip+em_huge]    # or an infinite one
    jae 5f
    vdivsd xmm2, xmm2, xmm1
    xor eax, eax
3:  vcvtss2sd xmm0, xmm0, dword ptr [rsi+rax*4]
    vmulsd xmm0, xmm0, xmm2
    vcvtsd2ss xmm0, xmm0, xmm0
    vmovss [rsi+rax*4], xmm0
    inc rax
    cmp rax, rcx
    jb 3b
    mov rax, rsi
4:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
5:  xor eax, eax
    jmp 4b

# xmm0, between -1 and 1, in decimal with nine places at rdi -> rdi = its end.  A value
# that is no number is written as 0.  Clobbers rax, rcx, rdx, rsi, xmm0, xmm1.
em_num:
    vmovq rsi, xmm0
    vandpd xmm0, xmm0, [rip+em_abs]
    vmulsd xmm0, xmm0, [rip+em_1e9]
    vmovsd xmm1, [rip+em_1e9]
    vminsd xmm0, xmm1, xmm0         # (a value that is no number stays one, and becomes 0 below)
    vcvtsd2si rax, xmm0
    test rax, rax
    jns 1f
    xor eax, eax
1:  jz 2f
    test rsi, rsi
    jns 2f
    mov byte ptr [rdi], '-'
    inc rdi
2:  xor edx, edx
    mov ecx, 1000000000
    div rcx
    add al, '0'
    mov [rdi], al
    mov byte ptr [rdi+1], '.'
    mov rax, rdx
    mov ecx, 10
    lea rsi, [rdi+10]
3:  xor edx, edx
    div rcx
    add dl, '0'
    mov [rsi], dl
    dec rsi
    lea rdx, [rdi+1]
    cmp rsi, rdx
    ja 3b
    add rdi, 11
    ret

# `inferasm serve <port> <files...>`, from dn_check (main.s has checked the port and read
# the vocabulary).  A model whose file says how the vectors of the tokens become one of the
# text (pooling_type) is one for embeddings; the others are served by zzchat.s.  The former: GET /health, GET /v1/models and
# POST /v1/embeddings on 127.0.0.1, one request at a time, a connection for each.  A text
# may have EM_CTX tokens, or as many as the model's context_length if that is less.
# Does not return: a signal ends it.
.equ EM_CTX, 8192
.equ EM_REQ, 16 << 20               # a request, as http.s has it
.equ EM_NAME, 1 << 16              # a longer general.name counts as none
.equ EM_TAIL, 4096+6*EM_NAME        # the end of an answer: a byte of the name is six at the most
.equ EM_RSP, 64 << 20               # an answer; a vector of 1,024 values has 13,400 bytes of it
em_serve:
    cmp qword ptr [rip+lora_count], 0
    je 1f
    lea rsi, [rip+de_lora]
    jmp die
1:  push rbp
    call dn_params
    pop rbp
    mov qword ptr [rip+dn_fd], -1   # no layers are written (dn_dump)
    cmp qword ptr [rip+dn_v+V_POOL*8], 0
    je dnc_serve
    mov rsi, [rbp+16]               # the port (dn_init keeps no register)
    call parse_u64
    mov [rip+em_lfd], rax
    call em_end
    mov qword ptr [rip+dn_ctx], EM_CTX
    call dn_whole
    call dn_init
    call em_model
    mov rax, [rip+dn_v+V_CTX*8]
    mov ecx, EM_CTX
    test rax, rax
    cmovz rax, rcx
    cmp rax, rcx
    cmova rax, rcx
    mov [rip+em_most], rax
    mov edi, EM_REQ
    call alloc
    mov [rip+em_req], rax
    mov edi, EM_REQ
    call alloc
    mov [rip+em_text], rax
    mov edi, EM_RSP
    call alloc
    mov [rip+rbuf], rax             # the answer is written and sent as chat.s and http.s do it
    call rb_reset
    mov edi, (EM_CTX+8)*4
    call alloc
    mov [rip+em_ids], rax
    mov edi, (EM_CTX+8)*4
    call alloc
    mov [rip+em_had], rax
    sub rsp, 32                     # a client that leaves must not end the server
    mov qword ptr [rsp], 1          # SIG_IGN
    mov qword ptr [rsp+8], 0
    mov qword ptr [rsp+16], 0
    mov qword ptr [rsp+24], 0
    mov eax, 13                     # rt_sigaction, SIGPIPE
    mov edi, 13
    mov rsi, rsp
    xor edx, edx
    mov r10d, 8
    syscall
    add rsp, 32
    mov r12, [rip+em_lfd]
    mov eax, 41                     # socket(AF_INET, SOCK_STREAM, 0)
    mov edi, 2
    mov esi, 1
    xor edx, edx
    syscall
    test rax, rax
    js .Lem_sock
    mov [rip+em_lfd], rax
    sub rsp, 16
    mov dword ptr [rsp], 1
    mov eax, 54                     # setsockopt(SOL_SOCKET, SO_REUSEADDR)
    mov rdi, [rip+em_lfd]
    mov esi, 1
    mov edx, 2
    mov r10, rsp
    mov r8d, 4
    syscall
    mov word ptr [rsp], 2           # sockaddr_in: family, port, 127.0.0.1
    mov eax, r12d
    xchg al, ah
    mov [rsp+2], ax
    mov dword ptr [rsp+4], 0x0100007f
    mov qword ptr [rsp+8], 0
    mov eax, 49                     # bind
    mov rdi, [rip+em_lfd]
    mov rsi, rsp
    mov edx, 16
    syscall
    add rsp, 16
    test rax, rax
    js .Lem_sock
    mov eax, 50                     # listen
    mov rdi, [rip+em_lfd]
    mov esi, 16
    syscall
    test rax, rax
    js .Lem_sock
    mov rdi, [rip+em_lfd]
    call door_open                  # places for connections (zzdoor.s)
    lea rsi, [rip+s_listen]
    call out_cstr
    mov rax, r12
    call out_u64
    mov al, 10
    call out_char
    call ver_serve                  # the build on a line of its own, then out_flush (zver.s)
3:  call door_next                  # a connection whose request is there as a whole (zzdoor.s)
    test rax, rax
    jns 31f
    cmp rax, -4                     # a signal: again; anything else can last: a pause first
    je 3b
    mov eax, 7                      # poll with nothing to look at, 100 ms
    xor edi, edi
    xor esi, esi
    mov edx, 100
    syscall
    jmp 3b
31: mov [rip+cfd], rax
    mov qword ptr [rip+client_gone], 0
    mov rdi, rax
    mov esi, 30
    call sock_timeouts
    call em_handle
    mov eax, 3                      # close
    mov rdi, [rip+cfd]
    syscall
    jmp 3b
.Lem_sock:
    lea rsi, [rip+e_sock]
    jmp die

# Read one request from the connection cfd and answer it.  Clobbers every register but
# rsp.
em_handle:
    xor ebx, ebx                    # bytes read
    xor r12d, r12d                  # the body, once the header has ended
    mov r13, -1                     # its length
    call rb_reset
1:  mov edx, EM_REQ-1
    sub rdx, rbx
    jz .Lem_large
    mov rdi, [rip+cfd]
    mov rsi, [rip+em_req]
    add rsi, rbx
    call door_read
    test rax, rax
    jle 9f                          # the client left, or sent nothing in time
    add rbx, rax
    mov rax, [rip+em_req]
    mov byte ptr [rax+rbx], 0
    test r12, r12
    jnz 4f
    mov rsi, rax
    lea rdx, [rax+rbx]
    lea rdi, [rip+h_end]
    call mem_find
    test rax, rax
    jz 1b
    lea r12, [rax+4]
    mov rsi, [rip+em_req]           # Content-Length at the start of a header line
    mov rdx, r12
    lea rdi, [rip+h_clen]
    call find_nocase
    test rax, rax
    jz 3f
    lea rsi, [rax+16]
2:  cmp byte ptr [rsi], ' '
    je 20f
    cmp byte ptr [rsi], 9
    jne 21f
20: inc rsi
    jmp 2b
21: movzx eax, byte ptr [rsi]
    sub eax, '0'
    cmp eax, 9
    ja 3f                           # not a number: as if the header were not there
    xor r13d, r13d
22: movzx eax, byte ptr [rsi]
    sub eax, '0'
    cmp eax, 9
    ja 4f
    imul r13, r13, 10
    add r13, rax
    inc rsi
    cmp r13, EM_REQ
    jbe 22b
    jmp .Lem_large
3:  mov rax, [rip+em_req]           # no length: fine for a GET, not for a POST
    xor r13d, r13d
    cmp dword ptr [rax], 0x54534f50
    jne 4f
    lea rsi, [rip+j_411]
    lea rdi, [rip+st_411]
    jmp .Lem_say
4:  mov rax, r12
    sub rax, [rip+em_req]
    add rax, r13
    cmp rax, EM_REQ-1
    ja .Lem_large
    cmp rbx, rax
    jb 1b
    mov byte ptr [r12+r13], 0       # the body ends where Content-Length says
    mov rsi, [rip+em_req]
    lea rdi, [rip+h_get_health]
    call route_is
    lea rsi, [rip+j_health]
    lea rdi, [rip+st_200]
    je .Lem_say
    mov rsi, [rip+em_req]
    lea rdi, [rip+h_get_models1]
    call route_is
    je 5f
    mov rsi, [rip+em_req]
    lea rdi, [rip+em_post]
    call route_is
    je em_answer
    lea rsi, [rip+j_404]
    lea rdi, [rip+st_404]
    jmp .Lem_say
5:  lea rsi, [rip+em_j1]            # the one model, by the name its file gives it
    call rb_cstr
    call em_name
    lea rsi, [rip+em_j2]
    lea rdi, [rip+st_200]
    jmp .Lem_say
.Lem_large:
    lea rsi, [rip+j_413]
    lea rdi, [rip+st_413]
.Lem_say:                           # rsi = the rest of the answer, rdi = its status
    push rdi
    call rb_cstr
    pop rdi
    call http_reply
9:  ret

# general.name of the file behind the answer, as the inside of a JSON string; when the file
# has none (or one beyond EM_NAME bytes) "embedding", in a chat server the architecture.  Clobbers all caller-saved registers.
em_name:
    lea rsi, [rip+em_kname]
    call find_kv
    test rax, rax
    jz 1f
    cmp dword ptr [rax+K_TYPE], 8
    jne 1f
    mov rsi, [rax+K_VAL]
    mov rdx, [rsi]
    cmp rdx, EM_NAME
    ja 1f
    add rsi, 8
    jmp rb_esc
1:  lea rsi, [rip+em_dflt]
    cmp qword ptr [rip+dnc_on], 0
    cmovne rsi, [rip+dn_arch]
    jmp rb_cstr

# POST /v1/embeddings: r12 = the document, zero-terminated.  The vectors of its texts in
# the answer of the OpenAI API; what is not built is refused with status 400 and a
# message that says what.  A list of numbers is one text, given as its tokens: they are
# taken as they are, without the end token.  Clobbers every register but rsp.
em_answer:
    mov qword ptr [rip+em_kept], 0
    push 0                          # 1: encoding_format is base64
    call now_ms
    push rax                        # when the request began
    mov rsi, r12
    call js_valid
    cmp eax, 1
    je 1f
    add rsp, 16
    lea rsi, [rip+j_400]
    lea rdi, [rip+st_400]
    jmp .Lem_say
1:  mov rsi, r12
    call js_ws
    mov r12, rsi
    lea rdi, [rip+em_kfmt]          # encoding_format: float, or not there
    call js_get
    test rax, rax
    jz 2f
    cmp byte ptr [rax], 'n'
    je 2f
    mov rbx, rax
    mov rsi, rax
    lea rdi, [rip+em_vfloat]
    call js_is_str
    je 2f
    mov rsi, rbx
    lea rdi, [rip+em_vb64]
    call js_is_str
    lea rbx, [rip+em_m_fmt]
    jne .Lem_no
    mov qword ptr [rsp+8], 1        # the vectors as base64 of their floats
2:  mov rax, [rip+dn_v+V_D*8]       # dimensions: a beginning of the vector, scaled again (a
    mov [rip+em_dim], rax           # model has to be trained for that: its card says so)
    mov rsi, r12
    lea rdi, [rip+em_kdim]
    call js_get
    test rax, rax
    jz 3f
    cmp byte ptr [rax], 'n'
    je 3f
    lea rbx, [rip+em_m_dim]
    mov cl, [rax]
    sub cl, '0'
    cmp cl, 9
    ja .Lem_no
    mov rsi, rax
    call em_whole
    dec rax
    cmp rax, [rip+dn_v+V_D*8]
    jae .Lem_no
    inc rax
    mov [rip+em_dim], rax
3:  mov rsi, r12                    # input: a string or an array of numbers, or an array of these
    lea rdi, [rip+em_kinput]
    call js_get
    lea rbx, [rip+em_m_in]
    test rax, rax
    jz .Lem_no
    mov r13, rax                    # the text in work
    xor r14d, r14d                  # 1: of an array
    cmp byte ptr [rax], '"'
    je 4f
    cmp byte ptr [rax], '['
    jne .Lem_no
    mov rsi, rax
    call js_first
    test rax, rax
    jz .Lem_no
    cmp byte ptr [rax], '"'
    je 31f
    cmp byte ptr [rax], '['
    jne 4f                          # numbers: r13 is their array (.Lem_ids looks at each)
31: mov r13, rax
    mov r14d, 1
4:  xor r15d, r15d                  # texts done
    xor r12d, r12d                  # their tokens
    lea rsi, [rip+em_j3]
    call rb_cstr
5:  sub rsp, 16                     # has the client left?  Then the rest is not computed.
    mov eax, 45                     # recvfrom: a byte, left where it is, without waiting
    mov rdi, [rip+cfd]
    mov rsi, rsp
    mov edx, 1
    mov r10d, 0x42                  # MSG_PEEK | MSG_DONTWAIT
    xor r8d, r8d
    xor r9d, r9d
    syscall
    add rsp, 16
    test rax, rax                   # as client_check of http.s: bytes, or none yet (-11), mean it
    jg 51f                          # is there
    cmp rax, -11
    je 51f
    add rsp, 16
    jmp rb_reset
51: lea rbx, [rip+em_m_in]
    cmp byte ptr [r13], '['
    je .Lem_ids
    cmp byte ptr [r13], '"'
    jne .Lem_no
    mov rsi, r13
    mov rdi, [rip+em_text]
    call js_str                     # rdi = the end of the text
    mov rsi, [rip+em_text]
    mov rdx, rdi
    sub rdx, rsi
    mov rdi, [rip+em_ids]
    mov rcx, [rip+em_most]
    inc rcx                         # (one more than may be: a text that is too long shows)
    call tok_encode
    mov rdi, [rip+em_ids]
    mov rcx, [rip+em_eos]
    cmp rcx, -1
    je 6f
    mov [rdi+rax*4], ecx
    inc rax
    jmp 6f
.Lem_ids:                           # the tokens of the array r13
    mov rsi, r13
    call js_first
    test rax, rax
    jz .Lem_no
    xor ebp, ebp                    # how many
52: mov cl, [rax]
    sub cl, '0'
    cmp cl, 9
    ja .Lem_no
    push rax
    mov rsi, rax
    call em_whole
    pop rsi
    lea rbx, [rip+em_m_id]
    cmp rax, [rip+dn_dim+DM_V*8]
    jae .Lem_no
    lea rbx, [rip+em_m_ctx]
    cmp rbp, [rip+em_most]
    jae .Lem_no
    mov rdi, [rip+em_ids]
    mov [rdi+rbp*4], eax
    inc rbp
    lea rbx, [rip+em_m_in]
    call js_next
    test rax, rax
    jnz 52b
    mov rax, rbp
6:  lea rbx, [rip+em_m_none]
    test rax, rax
    jz .Lem_no
    lea rbx, [rip+em_m_ctx]
    cmp rax, [rip+em_most]
    ja .Lem_no
    add r12, rax
    mov rsi, rax
    call em_run
    lea rbx, [rip+em_m_nan]
    test rax, rax
    jz .Lem_no
    push rax
    lea rbx, [rip+em_m_many]        # room for this vector and the end of the answer?
    mov rax, [rip+em_dim]
    imul rax, rax, 14
    add rax, EM_TAIL
    add rax, [rip+rb_p]
    sub rax, [rip+rbuf]
    cmp rax, EM_RSP
    pop rax
    ja .Lem_no
    push rax
    test r15, r15
    jz 7f
    mov rdi, [rip+rb_p]
    mov byte ptr [rdi], ','
    inc qword ptr [rip+rb_p]
7:  lea rsi, [rip+em_j4]
    call rb_cstr
    mov rax, r15
    call rb_u64
    pop rbx                         # the vector
    cmp qword ptr [rsp+8], 0
    jne 82f
    lea rsi, [rip+em_j5]
    call rb_cstr
    xor ebp, ebp
8:  mov rdi, [rip+rb_p]
    test rbp, rbp
    jz 81f
    mov byte ptr [rdi], ','
    inc rdi
81: vcvtss2sd xmm0, xmm0, dword ptr [rbx+rbp*4]
    call em_num
    mov [rip+rb_p], rdi
    inc rbp
    cmp rbp, [rip+em_dim]
    jb 8b
    lea rsi, [rip+em_j6]
    call rb_cstr
    jmp 86f
82: lea rsi, [rip+em_j5b]           # base64 of the floats as they lie in memory: three bytes
    call rb_cstr                    # are four characters, and "=" fills the last four
    mov rdi, [rip+rb_p]
    mov rcx, [rip+em_dim]
    shl rcx, 2                      # bytes left
    lea r8, [rip+em_b64]
83: cmp rcx, 3
    jb 84f
    movzx eax, byte ptr [rbx]
    shl eax, 8
    mov al, [rbx+1]
    shl eax, 8
    mov al, [rbx+2]
    mov edx, eax
    shr edx, 18
    mov dl, [r8+rdx]
    mov [rdi], dl
    mov edx, eax
    shr edx, 12
    and edx, 63
    mov dl, [r8+rdx]
    mov [rdi+1], dl
    mov edx, eax
    shr edx, 6
    and edx, 63
    mov dl, [r8+rdx]
    mov [rdi+2], dl
    and eax, 63
    mov al, [r8+rax]
    mov [rdi+3], al
    add rbx, 3
    add rdi, 4
    sub rcx, 3
    jmp 83b
84: test rcx, rcx
    jz 85f
    movzx eax, byte ptr [rbx]       # one byte or two are left
    shl eax, 16
    cmp rcx, 2
    jb 841f
    movzx edx, byte ptr [rbx+1]
    shl edx, 8
    or eax, edx
841:mov edx, eax
    shr edx, 18
    mov dl, [r8+rdx]
    mov [rdi], dl
    mov edx, eax
    shr edx, 12
    and edx, 63
    mov dl, [r8+rdx]
    mov [rdi+1], dl
    mov byte ptr [rdi+2], '='
    cmp rcx, 2
    jb 842f
    shr eax, 6
    and eax, 63
    mov al, [r8+rax]
    mov [rdi+2], al
842:mov byte ptr [rdi+3], '='
    add rdi, 4
85: mov [rip+rb_p], rdi
    lea rsi, [rip+em_j6b]
    call rb_cstr
86: inc r15
    test r14, r14
    jz 10f
    mov rsi, r13
    call js_next
    mov r13, rax
    test rax, rax
    jnz 5b
10: lea rsi, [rip+em_j7]
    call rb_cstr
    call em_name
    lea rsi, [rip+em_j8]
    call rb_cstr
    mov rax, r12
    call rb_u64
    lea rsi, [rip+em_j9]
    call rb_cstr
    mov rax, r12
    call rb_u64
    lea rsi, [rip+em_j10]
    call rb_cstr
    lea rdi, [rip+st_200]
    call http_reply
    call rb_reset                   # the line on stderr
    lea rsi, [rip+em_l1]
    call rb_cstr
    mov rax, r15
    call rb_u64
    lea rsi, [rip+em_l2]
    call rb_cstr
    mov rax, r12
    call rb_u64
    lea rsi, [rip+em_l3]
    call rb_cstr
    mov rax, [rip+em_kept]
    call rb_u64
    lea rsi, [rip+em_l3b]
    call rb_cstr
    call now_ms
    pop rcx
    add rsp, 8
    sub rax, rcx
    call rb_u64
    lea rsi, [rip+em_l4]
    call rb_cstr
    mov eax, SYS_write
    mov edi, 2
    mov rsi, [rip+rbuf]
    mov rdx, [rip+rb_p]
    sub rdx, rsi
    syscall
    jmp rb_reset
.Lem_no:                            # rbx = what is wrong
    add rsp, 16
    call rb_reset
    lea rsi, [rip+em_je1]
    call rb_cstr
    mov rsi, rbx
    call rb_cstr
    lea rsi, [rip+em_je2]
    lea rdi, [rip+st_400]
    jmp .Lem_say

# The number at rsi, which begins with a digit -> rax, or -1 when it is no whole number
# below 2^53.  Clobbers rcx, rdx, rsi, r8, xmm0, xmm1, xmm2, xmm3.
em_whole:
    call js_num
    vcvttsd2si rax, xmm0            # (2^63 for one that does not fit, which is no number below)
    vcvtsi2sd xmm1, xmm1, rax
    vucomisd xmm0, xmm1
    jne 1f
    jp 1f
    mov rcx, rax
    shr rcx, 53
    jz 2f
1:  mov rax, -1
2:  ret

# rsi = the logits of a token -> rdx = the most likely next one, of equal ones the first.
# Clobbers rax, rcx, xmm0, xmm1.
dn_best:
    mov rcx, [rip+dn_dim+DM_V*8]
    vmovss xmm0, [rsi]
    xor edx, edx
    mov eax, 1
1:  cmp rax, rcx
    jae 3f
    vmovss xmm1, [rsi+rax*4]
    vucomiss xmm1, xmm0
    jbe 2f
    vmovaps xmm0, xmm1
    mov rdx, rax
2:  inc rax
    jmp 1b
3:  ret

# A text is read as many tokens at a time as there may be, unless the line has -b: then
# batch_n stays, 1 too.  Clobbers no general register.
dn_whole:
    test dword ptr [rip+dn_opts], 1 << O_B
    jnz 1f
    mov qword ptr [rip+batch_n], TMAX
1:  ret

# `inferasm gen <n> <text> <files...>`, from dn_check: at most n tokens after a text, the
# most likely one every time, and behind them the text they stand for.  The text gets no
# chat template, and the names of special tokens in it are text.  Does not return.
dn_gen:
    cmp qword ptr [rip+lora_count], 0
    lea rsi, [rip+de_lora]
    jne die
    call dn_first
    mov rbx, rax                    # the token before the text, -1 = none
    mov rsi, [rbp+16]
    call parse_u64
    mov r13, rax                    # r13 = tokens to generate
    cmp rax, DN_MAXC
    ja .Ldn_ctx
    mov rsi, [rbp+24]
    xor edx, edx
1:  cmp byte ptr [rsi+rdx], 0
    je 2f
    inc rdx
    jmp 1b
2:  push rsi
    push rdx
    lea rdi, [rdx+r13+2]            # a token has a byte at the least
    shl rdi, 2
    call alloc
    pop rdx
    pop rsi
    mov r14, rax                    # r14 = the ids
    mov rdi, rax
    cmp rbx, -1
    je 3f
    mov [rdi], ebx
    add rdi, 4
3:  lea rcx, [rdx+1]
    call tok_encode
    mov r12, rax
    cmp rbx, -1
    je 4f
    inc r12
4:  test r12, r12                   # r12 = the tokens of the text
    lea rsi, [rip+de_none]
    jz die
    lea rax, [r12+r13]
    cmp rax, DN_MAXC
    ja .Ldn_ctx
    mov [rip+dn_ctx], rax
    call dn_whole
    push r12
    push r13
    push r14
    call dn_init
    call dn_ends
    pop r14
    pop r13
    pop r12
    mov rax, [rip+dn_v+V_CTX*8]
    test rax, rax
    jz 6f
    cmp [rip+dn_ctx], rax
    ja .Ldn_ctx
6:  mov qword ptr [rip+dn_fd], -1
    mov qword ptr [rip+em_on], 1    # dn_batch computes no logits: dn_last does, for one token
    mov rbx, r14
7:  mov rdi, rbx                    # the text, a batch at a time
    mov rsi, [rip+batch_n]
    cmp rsi, r12
    cmova rsi, r12
    sub r12, rsi
    lea rbx, [rbx+rsi*4]
    call dn_batch
    test r12, r12
    jnz 7b
    mov r14, rbx                    # r14 = the first new token, rbx = behind the last
8:  test r13, r13
    jz 10f
    call dn_last
    mov rsi, [rip+dn_lg]
    call dn_best
    mov [rbx], edx
    mov r12, rdx
    mov rax, rdx
    call out_u64
    mov al, ' '
    call out_char
    call out_flush
    lea rsi, [rip+gn_end]           # an end of the text?  It is printed, not said
    mov rcx, [rip+gn_nend]
9:  test rcx, rcx
    jz 91f
    dec rcx
    cmp [rsi+rcx*4], r12d
    jne 9b
    jmp 10f
91: add rbx, 4
    dec r13
    jz 10f
    lea rdi, [rbx-4]
    mov esi, 1
    call dn_batch
    jmp 8b
10: mov al, 10
    call out_char
11: cmp r14, rbx
    jae 12f
    mov edi, [r14]
    add r14, 4
    cmp rdi, [rip+tok_n]            # (the matrix may have more rows than there are tokens)
    jae 11b
    call tok_piece
    mov rsi, rax
    call out_bytes
    jmp 11b
12: mov al, 10
    call out_char
    jmp exit_ok

# The logits of the last token of the batch before, which computed none, to dn_lg.
# Clobbers all caller-saved registers.
dn_last:
    mov rsi, [rip+dn_t]
    dec rsi
    imul rsi, [rip+dn_st]
    add rsi, [rip+dn_x]
    mov qword ptr [rip+dn_t], 1
    mov rdi, [rip+dn_gt+G_OUT*8]
    mov rdx, [rip+dn_lg]
    call dn_mul

# The logits of all tokens of the batch at dn_lg by the scale of the file, where it has one.
# Clobbers rax, rcx, rdx, rsi, ymm0, ymm1.
dn_lscale:
    cmp dword ptr [rip+dn_isc], 0
    je 9f
    vbroadcastss ymm1, [rip+dn_isc]
    mov rcx, [rip+dn_dim+DM_V*8]
    imul rcx, [rip+dn_t]
    mov rsi, [rip+dn_lg]
    mov rdx, rcx
    and rdx, -8
    xor eax, eax
1:  cmp rax, rdx
    jae 2f
    vmulps ymm0, ymm1, [rsi+rax*4]
    vmovups [rsi+rax*4], ymm0
    add rax, 8
    jmp 1b
2:  cmp rax, rcx
    jae 9f
    vmulss xmm0, xmm1, [rsi+rax*4]
    vmovss [rsi+rax*4], xmm0
    inc rax
    jmp 2b
9:  ret

# Does the file put a token before every text?  Its key says so; without one a "llama-bpe",
# a "falcon3", a "tekken" and an SPM file does and no other (as llama.cpp has it).  -> eax = 1 or 0.
# Clobbers rcx, rdx, rsi, rdi, r8, r9.
dn_adds_bos:
    lea rsi, [rip+dm_kabos]
    call find_kv
    test rax, rax
    jz 1f
    cmp dword ptr [rax+K_TYPE], 7   # a bool
    jne 1f
    mov rax, [rax+K_VAL]
    cmp byte ptr [rax], 0
    setne al
    movzx eax, al
    ret
1:  xor eax, eax
    cmp qword ptr [rip+tk_kind], TK_LLAMA
    je 2f
    cmp qword ptr [rip+tk_kind], TK_FALCON
    je 2f
    cmp qword ptr [rip+tk_kind], TK_SPM
    je 2f
    cmp qword ptr [rip+tk_kind], TK_TEKKEN
2:  sete al
    ret

# rsi = a key of the metadata -> rax = the id it holds, a u32 or an i32, or -1 without one
# or for one the tokenizer does not have.  With the tokenizer SPM the token before a text is 1 and the one
# behind it 2 where the file names none (as in llama.cpp; `embed` asks for the key itself, em_end).  Clobbers rcx, rdx, rsi, rdi, r8, r9.
dn_tokid:
    push rsi
    call find_kv
    pop rsi
    test rax, rax
    jz 3f
    mov ecx, [rax+K_TYPE]
    sub ecx, 4
    cmp ecx, 1
    ja 1f
    mov rax, [rax+K_VAL]
    mov eax, [rax]
    cmp rax, [rip+tok_n]
    jb 2f
1:  mov rax, -1
2:  ret
3:  cmp qword ptr [rip+tk_kind], TK_SPM
    jne 1b
    mov ecx, [rsi+15]               # (behind "tokenizer.ggml.")
    mov eax, 1
    cmp ecx, 0x5f736f62             # "bos_"
    je 4f
    inc eax
    cmp ecx, 0x5f736f65             # "eos_"
    jne 1b
4:  ret                             # (a vocabulary of the kind has the tokens of the bytes, so these two are there)

# The token before every text -> rax, -1 = none.  Stops the program when the file says
# there is one and names none.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
dn_first:
    call dn_adds_bos
    test eax, eax
    mov rax, -1
    jz 1f
    lea rsi, [rip+dm_kbos]
    call dn_tokid
    cmp rax, -1
    lea rsi, [rip+de_bos]
    je die
1:  ret

# The tokens that end a text -> gn_end, their number -> gn_nend: those the file names and
# those with a text of dm_ends.  Clobbers all caller-saved registers.
dn_ends:
    push rbx
    lea rbx, [rip+dm_keos]
1:  mov rsi, rbx                    # dm_keos and dm_kend, one after the other
    call dn_tokid
    call .Ldn_end
    call .Ldn_skip
    jnz 1b
    lea rbx, [rip+dm_ends]
2:  mov rsi, rbx
    xor edx, edx
3:  inc rdx
    cmp byte ptr [rsi+rdx], 0
    jne 3b
    call tok_find
    call .Ldn_end
    call .Ldn_skip
    jnz 2b
    pop rbx
    ret
.Ldn_end:                           # rax = one of them, or -1
    cmp rax, -1
    je 1f
    mov rcx, [rip+gn_nend]
    lea rdx, [rip+gn_end]
    mov [rdx+rcx*4], eax
    inc qword ptr [rip+gn_nend]
1:  ret
.Ldn_skip:                          # rbx to the text behind the one at rbx: ZF = none
    inc rbx
    cmp byte ptr [rbx-1], 0
    jne .Ldn_skip
    cmp byte ptr [rbx], 0
    ret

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
    TOK rsi, dn_h
    vmovss xmm1, [rip+dn_v+V_SE*8]
    call dn_scale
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
    cmp qword ptr [rip+em_on], 0    # an embedding is read off the norm: no logits
    jne 4f
    mov rdi, [rip+dn_gt+G_OUT*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_lg]
    mov rcx, [rip+dn_dim+DM_V*8]
    shl rcx, 2
    call dn_mul
    call dn_lscale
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
4:  mov rax, [rip+dn_t]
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
# Clobbers all caller-saved registers, rbx and r12.
dn_norms:
    mov [rip+dn_nw], r8
    lea rdi, [rip+1f]
    jmp dn_each
1:  TOK rsi, dn_h
    TOK rdx, dn_x
    mov rcx, [rip+dn_v+V_D*8]
    mov r8, [rip+dn_nw]
    vmovss xmm0, [rip+dn_v+V_EPS*8]
    jmp rms_norm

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

# The stream-wide vector rsi times xmm1, which is 0 for "no scale".  Clobbers rax, rcx,
# ymm0, ymm1.
dn_scale:
    mov rcx, [rip+dn_v+V_D*8]
dn_scale2:                          # the same for rcx values, a multiple of 8
    vmovd eax, xmm1
    test eax, eax
    jz 2f
    vshufps xmm1, xmm1, xmm1, 0
    vinsertf128 ymm1, ymm1, xmm1, 1
    xor eax, eax
1:  vmulps ymm0, ymm1, [rsi+rax*4]
    vmovups [rsi+rax*4], ymm0
    add rax, 8
    cmp rax, rcx
    jb 1b
2:  ret

# What a half adds, dn_x of every token: by the scale of the file, to the dump under the
# name rdi, and to the stream.  Clobbers all caller-saved registers, rbx and r12.
dn_out:
    push rdi
    cmp dword ptr [rip+dn_v+V_SR*8], 0
    je 1f
    lea rdi, [rip+2f]
    call dn_each
1:  pop rdi
    mov rsi, [rip+dn_x]
    call dn_dump
    jmp dn_adds
2:  TOK rsi, dn_x
    vmovss xmm1, [rip+dn_v+V_SR*8]
    jmp dn_scale

# dn_x of every token to its stream.  Clobbers all caller-saved registers, rbx and r12.
dn_adds:
    lea rdi, [rip+1f]
    jmp dn_each
1:  TOK rsi, dn_h
    TOK rdx, dn_x
    mov rcx, [rip+dn_v+V_D*8]
    jmp dn_add

# The attention half of the block rbx: dn_h += attention(norm(dn_h)).
# Keeps rbx, rbp, r13.  Clobbers the other registers.
dn_attn:
    push r13
    push rbx
    mov [rip+dn_lcur], rbx
    mov r8, [rbx+L_AN*8]
    call dn_norms
    mov rbx, [rsp]
    call dl_sort                    # (zzdnlin.s)
    cmp eax, 1
    ja dl_linear                    # goes on at dn_aout
    mov r13d, eax                   # r13 = 1: with a gate
    mov rdi, [rbx+L_Q*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_q]
    mov rcx, [rip+dn_st]
    call dn_mul
    mov rdi, [rbx+L_K*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_k]
    mov rcx, [rip+dn_st]
    call dn_mul_same
    mov rdi, [rbx+L_V*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_val]
    mov rcx, [rip+dn_st]
    call dn_mul_same
    lea rdi, [rip+dn_qkv]
    lea rax, [rip+dl_qkv]
    test r13d, r13d
    cmovnz rdi, rax
    call dn_each
    lea rdi, [rip+dn_ajob]
    call pool_run
    test r13d, r13d
    jz dn_aout
    lea rdi, [rip+dl_gate]
    call dn_each
# What the heads have read, in dn_o, to the stream.  Entered by a jump (dl_linear too) with rbx, the
# block, and r13 of dn_attn's caller on the stack; returns to that caller.
dn_aout:
    mov rbx, [rsp]
    mov rdi, [rbx+L_O*8]
    mov rsi, [rip+dn_o]
    mov rdx, [rip+dn_x]
    mov rcx, [rip+dn_st]
    call dn_mul
    lea rdi, [rip+dd_attn]
    call dn_out
    pop rbx
    pop r13
    ret

# dn_each: the heads of token r12, of the block rbx, and those of k and v into the caches,
# where a head has all its cells one after the other, as half floats.
# Of the general registers it clobbers rax, rcx, rdx, rsi, r8, r9, r10, r11, r13, r14, r15.
dn_qkv:
    TOK rsi, dn_q
    mov rdx, [rbx+L_QB*8]
    mov r15, [rbx+L_QN*8]
    mov r14, [rip+dn_v+V_H*8]
    mov rcx, [rip+dn_dim+DM_Q*8]
    call dn_heads
    cmp dword ptr [rip+dn_v+V_TS*8], 0
    je 3f
    mov rax, [rip+dn_past]          # q grows with the position: by V_TS log(1 + how many times
    add rax, r12                    # V_YO tokens stand before it)
    xor edx, edx
    div qword ptr [rip+dn_v+V_YO*8]
    test rax, rax
    jz 3f
    inc rax
    vcvtsi2sd xmm0, xmm0, rax
    call dn_log
    vcvtss2sd xmm1, xmm1, dword ptr [rip+dn_v+V_TS*8]
    vmulsd xmm1, xmm1, xmm0
    vcvtss2sd xmm0, xmm0, dword ptr [rip+dc_one]
    vaddsd xmm1, xmm1, xmm0
    vcvtsd2ss xmm1, xmm1, xmm1
    TOK rsi, dn_q
    mov rcx, [rip+dn_dim+DM_Q*8]
    call dn_scale2
3:  TOK rsi, dn_k
    mov rdx, [rbx+L_KB*8]
    mov r15, [rbx+L_KN*8]
    mov r14, [rip+dn_v+V_KV*8]
    mov rcx, [rip+dn_dim+DM_K*8]
    call dn_heads
    mov rdx, [rbx+L_VB*8]
    test rdx, rdx
    jz 2f
    TOK rsi, dn_val
    mov rcx, [rip+dn_dim+DM_K*8]
    call dn_add
2:  mov rcx, [rip+dn_dim+DM_H*8]
    mov r8, [rip+dn_past]
    add r8, r12
    imul r8, rcx
    add r8, r8                      # r8 = the cell in the caches of a head
    mov r9, [rip+dn_ctx]
    imul r9, rcx
    add r9, r9                      # r9 = the size of those
    TOK rsi, dn_k
    TOK rdx, dn_val
    mov r10, [rbx+L_CK*8]
    add r10, r8
    mov r11, [rbx+L_CV*8]
    add r11, r8
    mov r14, [rip+dn_v+V_KV*8]
3:  xor eax, eax
4:  vmovups ymm0, [rsi+rax*4]
    vmovups ymm1, [rdx+rax*4]
    vcvtps2ph xmm0, ymm0, 0
    vcvtps2ph xmm1, ymm1, 0
    vmovups [r10+rax*2], xmm0
    vmovups [r11+rax*2], xmm1
    add rax, 8
    cmp rax, rcx
    jb 4b
    lea rsi, [rsi+rcx*4]
    lea rdx, [rdx+rcx*4]
    add r10, r9
    add r11, r9
    dec r14
    jnz 3b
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
2:  test byte ptr [rip+dn_fl], DN_NOROPE
    jz 21f
    mov eax, [rip+dn_il]            # (r13 = the head)
    and eax, 3
    cmp eax, 3
    je 5f
21: TOK r8, dn_cs                   # r8 = cos, r9 = sin
    mov rcx, [rip+dn_dim+DM_R*8]
    lea r9, [r8+rcx*4]
    mov rsi, r13
    test byte ptr [rip+dn_fl], DN_HALVES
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
4:  vmovups ymm0, [rsi]             # a = x[2i] with b = x[2i + 1], four pairs:
    vmovups xmm1, [r8]
    vmovups xmm2, [r9]
    vunpckhps xmm3, xmm1, xmm1
    vunpcklps xmm1, xmm1, xmm1
    vinsertf128 ymm1, ymm1, xmm3, 1 # each cos twice
    vunpckhps xmm3, xmm2, xmm2
    vunpcklps xmm2, xmm2, xmm2
    vinsertf128 ymm2, ymm2, xmm3, 1 # each sin twice
    vmulps ymm1, ymm1, ymm0         # a cos, b cos
    vpermilps ymm0, ymm0, 0xb1
    vmulps ymm2, ymm2, ymm0         # b sin, a sin
    vaddsubps ymm1, ymm1, ymm2      # a cos - b sin, b cos + a sin
    vmovups [rsi], ymm1
    add rsi, 32
    add r8, 16
    add r9, 16
    sub rcx, 4
    ja 4b
5:  mov rcx, [rip+dn_dim+DM_H*8]
    lea r13, [r13+rcx*4]
    dec r14
    jnz 1b
    ret

# Job of a thread (rdi = its index): its share of the heads of all tokens, head by head.
# A head reads the cells up to its own token: the softmax of q . k / sqrt(d) weighs v.
# Up to DN_GRP tokens that read the same head of k and v go together: a block of its cells
# is opened to f32 once and read by all of them while it is in the first-level cache.
.equ AJ_F, 16384                    # bytes of an opened block
.equ AJ_Q, AJ_F                     # frame: q of every member of the group,
.equ AJ_O, AJ_Q+8*DN_GRP            # its result,
.equ AJ_N, AJ_O+8*DN_GRP            # and its cells
.equ AJ_END, AJ_N+8*DN_GRP          # the end of the share
.equ AJ_M, AJ_END+8                 # members
.equ AJ_MAX, AJ_M+8                 # the most cells of one
.equ AJ_BLK, AJ_MAX+8               # cells of a block, a multiple of 4
.equ AJ_CELL, AJ_BLK+8              # where the cells of the head begin, from the start of a cache
.equ AJ_SP, AJ_CELL+8              # the stack pointer of the caller
.equ AJ_SIZE, AJ_SP+8
dn_ajob:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rax, rsp
    sub rsp, AJ_SIZE
    and rsp, -64
    mov [rsp+AJ_SP], rax
    mov r15, rdi
    shl r15, DN_GRPS
    imul r15, [rip+dn_scst]
    add r15, [rip+dn_sc]            # r15 = the scores
    mov rsi, rdi
    mov rdi, [rip+dn_t]
    imul rdi, [rip+dn_v+V_H*8]
    mov rcx, [rip+pool_n]
    call part_range
    mov rbx, rax                    # rbx = head * tokens + token
    mov [rsp+AJ_END], rdx
    mov eax, AJ_F/4
    xor edx, edx
    div qword ptr [rip+dn_dim+DM_H*8]
    and rax, -4
    mov [rsp+AJ_BLK], rax
.Laj_group:
    cmp rbx, [rsp+AJ_END]
    jae .Laj_done
    xor ebp, ebp                    # rbp = members
    mov [rsp+AJ_MAX], rbp
    mov r14, -1                     # r14 = the head of k and v
1:  mov rax, rbx
    xor edx, edx
    div qword ptr [rip+dn_t]
    mov r12, rdx                    # r12 = the token
    mov r13, rax                    # r13 = the head
    mov rax, [rip+dn_v+V_H*8]
    xor edx, edx
    div qword ptr [rip+dn_v+V_KV*8]
    mov rcx, rax
    mov rax, r13
    xor edx, edx
    div rcx
    test rbp, rbp
    cmovz r14, rax
    cmp rax, r14
    jne 2f
    imul r13, [rip+dn_dim+DM_H*8]
    shl r13, 2
    TOK rax, dn_q
    add rax, r13
    mov [rsp+AJ_Q+rbp*8], rax
    TOK rax, dn_o
    add rax, r13
    mov [rsp+AJ_O+rbp*8], rax
    mov rax, [rip+dn_past]
    lea rax, [rax+r12+1]
    mov [rsp+AJ_N+rbp*8], rax
    cmp rax, [rsp+AJ_MAX]
    jbe 11f
    mov [rsp+AJ_MAX], rax
11: inc rbp
    inc rbx
    cmp rbp, DN_GRP
    jae 2f
    cmp rbx, [rsp+AJ_END]
    jb 1b
2:  mov [rsp+AJ_M], rbp
    imul r14, [rip+dn_ctx]
    imul r14, [rip+dn_dim+DM_H*8]
    add r14, r14
    mov [rsp+AJ_CELL], r14

    xor r12d, r12d                  # the scores: r12 = the first cell of a block
3:  mov rsi, [rip+dn_lcur]
    mov rsi, [rsi+L_CK*8]
    call dn_cells
    mov r13, r14
    xor ebp, ebp
4:  mov rcx, [rsp+AJ_N+rbp*8]
    sub rcx, r12
    jbe 5f
    cmp rcx, r13
    cmova rcx, r13                  # cells of the block for this member
    mov rsi, [rsp+AJ_Q+rbp*8]
    mov rdx, rsp
    mov rdi, rbp
    imul rdi, [rip+dn_scst]
    add rdi, r15
    lea rdi, [rdi+r12*4]
    call dn_dots
5:  inc rbp
    cmp rbp, [rsp+AJ_M]
    jb 4b
    add r12, r13
    cmp r12, [rsp+AJ_MAX]
    jb 3b

    xor ebp, ebp
6:  mov rsi, rbp
    imul rsi, [rip+dn_scst]
    add rsi, r15
    mov rcx, [rsp+AJ_N+rbp*8]
    call dn_softmax
    mov rdi, [rsp+AJ_O+rbp*8]
    mov rcx, [rip+dn_dim+DM_H*8]
    vxorps ymm0, ymm0, ymm0
    xor eax, eax
61: vmovups [rdi+rax*4], ymm0
    add rax, 8
    cmp rax, rcx
    jb 61b
    inc rbp
    cmp rbp, [rsp+AJ_M]
    jb 6b

    xor r12d, r12d                  # the values
7:  mov rsi, [rip+dn_lcur]
    mov rsi, [rsi+L_CV*8]
    call dn_cells
    mov r13, r14
    xor ebp, ebp
8:  mov rcx, [rsp+AJ_N+rbp*8]
    sub rcx, r12
    jbe 81f
    cmp rcx, r13
    cmova rcx, r13
    mov rsi, rbp
    imul rsi, [rip+dn_scst]
    add rsi, r15
    lea rsi, [rsi+r12*4]
    mov rdx, rsp
    mov rdi, [rsp+AJ_O+rbp*8]
    call dn_weigh
81: inc rbp
    cmp rbp, [rsp+AJ_M]
    jb 8b
    add r12, r13
    cmp r12, [rsp+AJ_MAX]
    jb 7b
    jmp .Laj_group
.Laj_done:
    vzeroupper
    mov rsp, [rsp+AJ_SP]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# For dn_ajob: the cells from r12 on of the cache rsi as f32 at the start of its frame
# -> r14 = how many, a block or what there is.  Clobbers rax, rcx, rdx, rsi, ymm0, ymm1.
dn_cells:
    mov r14, [rsp+8+AJ_MAX]
    sub r14, r12
    cmp r14, [rsp+8+AJ_BLK]
    cmova r14, [rsp+8+AJ_BLK]
    mov rcx, [rip+dn_dim+DM_H*8]
    mov rax, r12
    imul rax, rcx
    lea rsi, [rsi+rax*2]
    add rsi, [rsp+8+AJ_CELL]
    imul rcx, r14
    lea rdx, [rsp+8]
    xor eax, eax
1:  vcvtph2ps ymm0, xmmword ptr [rsi+rax*2]
    vcvtph2ps ymm1, xmmword ptr [rsi+rax*2+16]
    vmovups [rdx+rax*4], ymm0
    vmovups [rdx+rax*4+32], ymm1
    add rax, 16
    cmp rax, rcx
    jb 1b
    ret

# The scores of q with cells: rdi[i] = dot_f32(q, cell i) / sqrt(d), four at a time, each
# with the operations of dot_f32 in its order.  rsi = q, rdx = the cells, rcx = how many;
# up to three more places are written.  Clobbers rax, rcx, rdx, rdi, r8 .. r11, ymm0-ymm13.
dn_dots:
    mov r9, [rip+dn_dim+DM_H*8]
    shl r9, 2
    vbroadcastss xmm13, [rip+dn_kq]
1:  lea r8, [rdx+r9]
    lea r10, [rdx+r9*2]
    lea r11, [r8+r9*2]
    vxorps ymm0, ymm0, ymm0
    vxorps ymm1, ymm1, ymm1
    vxorps ymm2, ymm2, ymm2
    vxorps ymm3, ymm3, ymm3
    vxorps ymm4, ymm4, ymm4
    vxorps ymm5, ymm5, ymm5
    vxorps ymm6, ymm6, ymm6
    vxorps ymm7, ymm7, ymm7
    xor eax, eax
2:  vmovups ymm8, [rsi+rax]
    vmovups ymm9, [rsi+rax+32]
    vmulps ymm10, ymm8, [rdx+rax]
    vmulps ymm11, ymm9, [rdx+rax+32]
    vaddps ymm0, ymm0, ymm10
    vaddps ymm1, ymm1, ymm11
    vmulps ymm10, ymm8, [r8+rax]
    vmulps ymm11, ymm9, [r8+rax+32]
    vaddps ymm2, ymm2, ymm10
    vaddps ymm3, ymm3, ymm11
    vmulps ymm10, ymm8, [r10+rax]
    vmulps ymm11, ymm9, [r10+rax+32]
    vaddps ymm4, ymm4, ymm10
    vaddps ymm5, ymm5, ymm11
    vmulps ymm10, ymm8, [r11+rax]
    vmulps ymm11, ymm9, [r11+rax+32]
    vaddps ymm6, ymm6, ymm10
    vaddps ymm7, ymm7, ymm11
    add rax, 64
    cmp rax, r9
    jb 2b
    vaddps ymm0, ymm0, ymm1
    vaddps ymm2, ymm2, ymm3
    vaddps ymm4, ymm4, ymm5
    vaddps ymm6, ymm6, ymm7
    vperm2f128 ymm1, ymm0, ymm2, 0x20
    vperm2f128 ymm0, ymm0, ymm2, 0x31
    vaddps ymm0, ymm0, ymm1         # four sums of cell 0, four of cell 1
    vperm2f128 ymm3, ymm4, ymm6, 0x20
    vperm2f128 ymm4, ymm4, ymm6, 0x31
    vaddps ymm4, ymm4, ymm3         # of 2 and 3
    vhaddps ymm0, ymm0, ymm4
    vhaddps ymm0, ymm0, ymm0        # 0, 2, .., .., 1, 3
    vextractf128 xmm1, ymm0, 1
    vunpcklps xmm0, xmm0, xmm1
    vmulps xmm0, xmm0, xmm13
    vmovups [rdi], xmm0
    add rdi, 16
    lea rdx, [rdx+r9*4]
    sub rcx, 4
    ja 1b
    ret

# rdi[j] += the sum over the cells of weight rsi[i] times value j of cell i, in the order of the
# cells.  rdx = the cells, rcx = how many.  Clobbers rax, r8 .. r11, ymm0-ymm10.
dn_weigh:
    mov r9, [rip+dn_dim+DM_H*8]
    shl r9, 2
    xor r10d, r10d                  # bytes done of the result
1:  lea r8, [r10+256]
    cmp r8, r9
    ja 3f
    .irp i, 0, 1, 2, 3, 4, 5, 6, 7
    vmovups ymm\i, [rdi+r10+32*\i]
    .endr
    lea r11, [rdx+r10]
    xor eax, eax
2:  vbroadcastss ymm8, [rsi+rax*4]
    .irp i, 0, 2, 4, 6
    vmulps ymm9, ymm8, [r11+32*\i]
    vmulps ymm10, ymm8, [r11+32*\i+32]
    vaddps ymm\i, ymm\i, ymm9
    .if \i == 0
    vaddps ymm1, ymm1, ymm10
    .elseif \i == 2
    vaddps ymm3, ymm3, ymm10
    .elseif \i == 4
    vaddps ymm5, ymm5, ymm10
    .else
    vaddps ymm7, ymm7, ymm10
    .endif
    .endr
    add r11, r9
    inc rax
    cmp rax, rcx
    jb 2b
    .irp i, 0, 1, 2, 3, 4, 5, 6, 7
    vmovups [rdi+r10+32*\i], ymm\i
    .endr
    mov r10, r8
    jmp 1b
3:  cmp r10, r9                     # the rest, 16 at a time
    jae 9f
    vmovups ymm0, [rdi+r10]
    vmovups ymm1, [rdi+r10+32]
    lea r11, [rdx+r10]
    xor eax, eax
4:  vbroadcastss ymm8, [rsi+rax*4]
    vmulps ymm9, ymm8, [r11]
    vmulps ymm10, ymm8, [r11+32]
    vaddps ymm0, ymm0, ymm9
    vaddps ymm1, ymm1, ymm10
    add r11, r9
    inc rax
    cmp rax, rcx
    jb 4b
    vmovups [rdi+r10], ymm0
    vmovups [rdi+r10+32], ymm1
    add r10, 64
    jmp 3b
9:  ret

# x = softmax(x): exp(x - max) / sum, the sum in f64, of every eighth value for itself, and the
# eight sums at the end.  rsi = x, rcx = n > 0; the room is a multiple of 8, and what is
# behind n in it is written.  Clobbers rax, rcx, rdx, r8, ymm0-ymm6.
dn_softmax:
    mov eax, [rsi]                  # behind the end a value that does not change the max
    mov rdx, rcx
1:  test dl, 7
    jz 2f
    mov [rsi+rdx*4], eax
    inc rdx
    jmp 1b
2:  vmovups ymm4, [rsi]             # (rdx = n, up to a multiple of 8)
    mov eax, 8
21: cmp rax, rdx
    jae 22f
    vmaxps ymm4, ymm4, [rsi+rax*4]
    add rax, 8
    jmp 21b
22: vextractf128 xmm0, ymm4, 1
    vmaxps xmm4, xmm4, xmm0
    vpermilps xmm0, xmm4, 0x4e
    vmaxps xmm4, xmm4, xmm0
    vpermilps xmm0, xmm4, 0xb1
    vmaxps xmm4, xmm4, xmm0
    vinsertf128 ymm4, ymm4, xmm4, 1
    xor r8d, r8d
3:  vmovups ymm0, [rsi+r8*4]
    vsubps ymm0, ymm0, ymm4
    call vexp8
    vmovups [rsi+r8*4], ymm0
    add r8, 8
    cmp r8, rdx
    jb 3b
4:  cmp rcx, rdx                    # nothing behind the end
    jae 41f
    mov dword ptr [rsi+rcx*4], 0
    inc rcx
    jmp 4b
41: vxorpd ymm5, ymm5, ymm5
    vxorpd ymm6, ymm6, ymm6
    xor r8d, r8d
5:  vcvtps2pd ymm0, xmmword ptr [rsi+r8*4]
    vcvtps2pd ymm1, xmmword ptr [rsi+r8*4+16]
    vaddpd ymm5, ymm5, ymm0
    vaddpd ymm6, ymm6, ymm1
    add r8, 8
    cmp r8, rdx
    jb 5b
    vaddpd ymm5, ymm5, ymm6
    vextractf128 xmm0, ymm5, 1
    vaddpd xmm5, xmm5, xmm0
    vhaddpd xmm5, xmm5, xmm5
    vcvtsd2ss xmm5, xmm5, xmm5
    vmovss xmm0, [rip+dc_one]
    vdivss xmm0, xmm0, xmm5
    vshufps xmm0, xmm0, xmm0, 0
    vinsertf128 ymm0, ymm0, xmm0, 1
    xor r8d, r8d
6:  vmulps ymm1, ymm0, [rsi+r8*4]
    vmovups [rsi+r8*4], ymm1
    add r8, 8
    cmp r8, rdx
    jb 6b
    ret

# The feed-forward half of the block rbx: dn_h += down(silu(gate x) * up x), x = norm(dn_h).
# Keeps rbx, rbp, r13.  Clobbers the other registers.
dn_ffn:
    push rbx
    mov r8, [rbx+L_FN*8]
    call dn_norms
    mov rbx, [rsp]
    bt qword ptr [rip+dn_fl], DB_EXPERTS
    jc dn_moe
    mov rdi, [rbx+L_FG*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_g]
    mov rcx, [rip+dn_st]
    call dn_mul
    mov rdi, [rbx+L_FU*8]
    mov rsi, [rip+dn_x]
    mov rdx, [rip+dn_u]
    mov rcx, [rip+dn_st]
    call dn_mul_same
    lea rdi, [rip+1f]
    call dn_each
    mov rbx, [rsp]
    mov rdi, [rbx+L_FD*8]
    mov rsi, [rip+dn_g]
    mov rdx, [rip+dn_x]
    mov rcx, [rip+dn_st]
    call dn_mul
    lea rdi, [rip+dd_ffn]
    call dn_out
    pop rbx
    ret
1:  TOK rsi, dn_g
    TOK rdx, dn_u
    mov rcx, [rip+dn_v+V_FF*8]
    jmp swiglu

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
# Of the general registers it clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r11.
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
