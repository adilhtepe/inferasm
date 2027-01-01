# Fewer experts a token than the model was trained with (D155): -e and -E.  LOSSY, and off
# unless asked for: the text is another than that of the model as it is.
#
# A pass reads the weights that all its positions share once, but the experts of every
# position for itself, so with several drafts a pass the experts are the larger part of what
# the memory has to give.  With -e K1 only the K1 heaviest of the eight experts of a token are
# read and computed.  Their weights are
#
#     w_i = p_i / (p_1 + ... + p_K2)        p_1 >= p_2 >= ... the router's probabilities
#
# with K2 from -E.  K2 = K1 would be the usual form; it makes the experts that are left louder
# than the model ever saw them, which costs most of the quality (arXiv 2609.04575).  Without -E
# K2 is 16 when K1 is below 8: what that paper found best by the answers of a model of this
# shape with K1 = 4 and 6 (it has no figures for fewer).
#
# The trunk blocks only: the draft block (block 40) keeps its eight, since it decides only what
# is proposed.  ffn (model.s) comes here through calls in the place of instructions of the
# same length, so nothing there moves (docs/agent-engineering.md, Code placement).
# With K1 = K2 = 8 every value is computed as it was before.
.include "defs.inc"

.equ N_TRUNK, 40                    # blocks before the draft block
.equ N_TOP, 8                       # experts of a token as the model has them
.equ E_LEN, 512                     # width of an expert

.section zvars,"aw",@nobits
.balign 8
few_zero:
few_e:      .skip 8                 # -e, 0 = not given
few_ref:    .skip 8                 # -E, 0 = not given
few_k1:     .skip 8                 # experts of a token that are computed (few_start)
few_k2:     .skip 8                 # experts whose probabilities their weights are divided by
few_on:     .skip 8                 # not 0: K1 or K2 is not 8
few_txt:    .skip 24                # a number as text
            .skip 4096-(.-few_zero)     # whole pages, as the other z files

.globl few_e, few_ref               # opt_tab (main.s)
.globl few_start, few_none, few_next, few_nextc, few_len, few_mass

.text
.balign 4
few_clamp:  .float 6.103515625e-5   # f_clamp of model.s
few_m1:     .asciz "inferasm: -e: "
few_m2:     .asciz " of the 8 experts a token, their weights over the heaviest "
few_m3:     .asciz ": the text is not the one of the model as it is\n"
few_e_ref:  .asciz "inferasm: -E must not be below the number of experts a token (-e, else 8)\n"
few_e_rte:  .asciz "inferasm: fwd-route takes neither -e nor -E\n"
few_e_arch: .asciz "inferasm: -e and -E are for the architecture qwen4exp only\n"

# From hp_check (zhparam.s), once, before the model is set up: K1 and K2 from the options.
# States computed with other experts are not those of the model in its file, so the id that
# the file of kept sequences carries depends on the two (as on -q: lossy_id, zpark.s; the
# numbers mixed in are above those of -q).  Says on stderr that the option is on.
# Clobbers the caller-saved registers.
few_start:
    mov rax, [rip+few_e]
    test rax, rax
    jnz 1f
    mov eax, N_TOP
1:  mov rdx, [rip+few_ref]
    test rdx, rdx
    jnz 2f
    mov edx, N_TOP
    cmp rax, N_TOP
    je 2f
    mov edx, 2*N_TOP
2:  cmp rdx, rax
    jb 8f
    mov [rip+few_k1], rax
    mov [rip+few_k2], rdx
    cmp rax, N_TOP
    jne 3f
    cmp rdx, N_TOP
    je 7f
3:  cmp qword ptr [rip+route], 0    # the experts of a file have no order and no further ones
    jne 9f
    mov qword ptr [rip+few_on], 1
    shl rdx, 8
    or rdx, rax
    imul rcx, [rip+gguf_id], 1000003
    xor rcx, rdx
    mov [rip+gguf_id], rcx
    lea rsi, [rip+few_m1]
    call err_cstr
    mov rax, [rip+few_k1]
    call few_num
    lea rsi, [rip+few_m2]
    call err_cstr
    mov rax, [rip+few_k2]
    call few_num
    lea rsi, [rip+few_m3]
    jmp err_cstr
7:  ret
8:  lea rsi, [rip+few_e_ref]
    jmp die
9:  lea rsi, [rip+few_e_rte]
    jmp die

# rax (below 100) in decimal to stderr.  Clobbers the caller-saved registers.
few_num:
    lea rsi, [rip+few_txt+2]
    mov byte ptr [rsi], 0
    mov ecx, 10
1:  xor edx, edx
    div ecx
    add edx, '0'
    dec rsi
    mov [rsi], dl
    test eax, eax
    jnz 1b
    jmp err_cstr

# From dn_check (zzdense.s), for a model of another architecture: its pass does not have the
# two options, and a run that left them out in silence would be taken for one with them.
# Clobbers the flags, and rsi where it does not return.
few_none:
    cmp qword ptr [rip+few_e], 0
    jne 1f
    cmp qword ptr [rip+few_ref], 0
    jne 1f
    ret
1:  lea rsi, [rip+few_e_arch]
    jmp die

# From the loops of ffn over the experts of a token, in the place of "inc r13; cmp r13, 8" and
# "inc ecx; cmp ecx, 8": -> r13 one more, and the flags of the comparison with the number of
# experts the block computes, for the jb behind the call.  Clobbers nothing else.
few_next:
    inc r13
    cmp qword ptr [rip+cur_il], N_TRUNK
    jae 1f
    cmp r13, [rip+few_k1]
    ret
1:  cmp r13, N_TOP
    ret
# The same -> rcx one more.  Clobbers nothing else.
few_nextc:
    inc ecx
    cmp qword ptr [rip+cur_il], N_TRUNK
    jae 1f
    cmp rcx, [rip+few_k1]
    ret
1:  cmp rcx, N_TOP
    ret

# From ffn_mul, in the place of its "mov ecx, 8*512": -> rcx = the values of all experts the
# block computes for a token.  Clobbers the flags.
few_len:
    mov ecx, N_TOP*E_LEN
    cmp qword ptr [rip+cur_il], N_TRUNK
    jae 1f
    imul rcx, [rip+few_k1], E_LEN
1:  ret

# From ffn, in the place of the vmaxss that bounds the sum of the eight probabilities from
# below: xmm0 = that sum, rbp = the token's workspace: top_w = the eight probabilities in
# falling order, lg = all 256 with those eight marked by -1.  -> xmm0 = what the weights are
# divided by.  The probabilities of the experts that are left out become 0.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, xmm1, xmm2.
few_mass:
    cmp qword ptr [rip+few_on], 0
    je 9f
    cmp qword ptr [rip+cur_il], N_TRUNK
    jae 9f
    mov rdx, [rip+few_k2]
    vxorps xmm0, xmm0, xmm0
    xor eax, eax
    lea rcx, [rbp+O_top_w]
1:  vaddss xmm0, xmm0, [rcx+rax*4]
    inc rax
    cmp rax, rdx
    jae 5f
    cmp rax, N_TOP
    jb 1b
    lea rsi, [rbp+O_lg]             # the further ones, as ffn finds the first eight
2:  vmovss xmm1, [rsi]
    xor edi, edi
    mov r8d, 1
3:  vmovss xmm2, [rsi+r8*4]
    vucomiss xmm2, xmm1
    jbe 4f
    vmovaps xmm1, xmm2
    mov edi, r8d
4:  inc r8d
    cmp r8d, 256
    jb 3b
    mov dword ptr [rsi+rdi*4], 0xbf800000   # -1: taken
    vaddss xmm0, xmm0, xmm1
    inc rax
    cmp rax, rdx
    jb 2b
5:  mov rax, [rip+few_k1]
    jmp 7f
6:  mov dword ptr [rcx+rax*4], 0
    inc rax
7:  cmp rax, N_TOP
    jb 6b
9:  vmaxss xmm0, xmm0, [rip+few_clamp]
    ret
