# AArch64.  Written by tools/a64/port.py from src/zzfew.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Fewer experts a token than the model was trained with (D155): -e and -E.  LOSSY, and off
# unless asked for: the text is another than that of the model as it is.
#
# A pass reads the weights that all its positions share once, but the experts of every
# position for itself, so with several drafts a pass the experts are the larger part of what
# the memory has to give.  With -e K1 only the K1 heaviest of the eight experts of a token are
# read and computed.  Their weights are
#
# w_i = p_i / (p_1 + ... + p_K2)        p_1 >= p_2 >= ... the router's probabilities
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

.equ N_TRUNK, 40                    // blocks before the draft block
.equ N_TOP, 8                       // experts of a token as the model has them
.equ E_LEN, 512                     // width of an expert

.section zvars,"aw",@nobits
.balign 8
few_zero:
few_e:
    .skip 8                         // -e, 0 = not given
few_ref:
    .skip 8                         // -E, 0 = not given
few_k1:
    .skip 8                         // experts of a token that are computed (few_start)
few_k2:
    .skip 8                         // experts whose probabilities their weights are divided by
few_on:
    .skip 8                         // not 0: K1 or K2 is not 8
few_txt:
    .skip 24                        // a number as text
    .skip 4096-(.-few_zero)         // whole pages, as the other z files

.globl few_e, few_ref               // opt_tab (main.s)
.globl few_start, few_none, few_next, few_nextc, few_len, few_mass

.text
.balign 4
few_clamp:
    .float 6.103515625e-5           // f_clamp of model.s
few_m1:
    .asciz "inferasm: -e: "
few_m2:
    .asciz " of the 8 experts a token, their weights over the heaviest "
few_m3:
    .asciz ": the text is not the one of the model as it is\n"
few_e_ref:
    .asciz "inferasm: -E must not be below the number of experts a token (-e, else 8)\n"
few_e_rte:
    .asciz "inferasm: fwd-route takes neither -e nor -E\n"
few_e_arch:
    .asciz "inferasm: -e and -E are for the architecture qwen4exp only\n"

# From hp_check (zhparam.s), once, before the model is set up: K1 and K2 from the options.
# States computed with other experts are not those of the model in its file, so the id that
# the file of kept sequences carries depends on the two (as on -q: lossy_id, zpark.s; the
# numbers mixed in are above those of -q).  Says on stderr that the option is on.
# Clobbers the caller-saved registers.
.balign 4
few_start:
    PUSH x30
    adrp t0, few_e
    ldr rax, [t0, :lo12:few_e]
    cbnz rax, 1f
    mov eax, #N_TOP
1:  adrp t0, few_ref
    ldr rdx, [t0, :lo12:few_ref]
    cbnz rdx, 2f
    mov edx, #N_TOP
    cmp rax, #N_TOP
    b.eq 2f
    mov edx, #(2*N_TOP)
2:  cmp rdx, rax
    b.lo 8f
    adrp t0, few_k1
    str rax, [t0, :lo12:few_k1]
    adrp t0, few_k2
    str rdx, [t0, :lo12:few_k2]
    cmp rax, #N_TOP
    b.ne 3f
    cmp rdx, #N_TOP
    b.eq 7f
3:  adrp t1, route                  // the experts of a file have no order and no further ones
    ldr t0, [t1, :lo12:route]
    cbnz t0, 9f
    mov t0, #1
    adrp t1, few_on
    str t0, [t1, :lo12:few_on]
    lsl rdx, rdx, #8
    orr rdx, rdx, rax
    LA t1, gguf_id
    ldr t0, [t1]
    movz t2, #0x4243
    movk t2, #0xf, lsl #16
    mul rcx, t0, t2
    eor rcx, rcx, rdx
    LA t0, gguf_id
    str rcx, [t0]
    LA rsi, few_m1
    bl err_cstr
    adrp t0, few_k1
    ldr rax, [t0, :lo12:few_k1]
    bl few_num
    LA rsi, few_m2
    bl err_cstr
    adrp t0, few_k2
    ldr rax, [t0, :lo12:few_k2]
    bl few_num
    LA rsi, few_m3
    POP x30
    b err_cstr
7:  POP x30
    ret
8:  LA rsi, few_e_ref
    POP x30
    b die
9:  LA rsi, few_e_rte
    POP x30
    b die

# rax (below 100) in decimal to stderr.  Clobbers the caller-saved registers.
few_num:
    LA rsi, few_txt+2
    strb wzr, [rsi]
    mov ecx, #10
1:  mov edx, #0
    udiv t0w, eax, ecx
    msub edx, t0w, ecx, eax
    mov eax, t0w
    add edx, edx, #'0'
    sub rsi, rsi, #1
    strb edx, [rsi]
    cbnz eax, 1b
    b err_cstr

# From dn_check (zzdense.s), for a model of another architecture: its pass does not have the
# two options, and a run that left them out in silence would be taken for one with them.
# Clobbers the flags, and rsi where it does not return.
few_none:
    adrp t1, few_e
    ldr t0, [t1, :lo12:few_e]
    cbnz t0, 1f
    adrp t1, few_ref
    ldr t0, [t1, :lo12:few_ref]
    cbnz t0, 1f
    ret
1:  LA rsi, few_e_arch
    b die

# From the loops of ffn over the experts of a token, in the place of "inc r13; cmp r13, 8" and
# "inc ecx; cmp ecx, 8": -> r13 one more, and the flags of the comparison with the number of
# experts the block computes, for the jb behind the call.  Clobbers nothing else.
few_next:
    add r13, r13, #1
    adrp t1, cur_il
    ldr t0, [t1, :lo12:cur_il]
    cmp t0, #N_TRUNK
    b.hs 1f
    adrp t1, few_k1
    ldr t0, [t1, :lo12:few_k1]
    cmp r13, t0
    ret
1:  cmp r13, #N_TOP
    ret
# The same -> rcx one more.  Clobbers nothing else.
few_nextc:
    add ecx, ecx, #1
    adrp t1, cur_il
    ldr t0, [t1, :lo12:cur_il]
    cmp t0, #N_TRUNK
    b.hs 1f
    adrp t1, few_k1
    ldr t0, [t1, :lo12:few_k1]
    cmp rcx, t0
    ret
1:  cmp rcx, #N_TOP
    ret

# From ffn_mul, in the place of its "mov ecx, 8*512": -> rcx = the values of all experts the
# block computes for a token.  Clobbers the flags.
few_len:
    mov ecx, #(N_TOP*E_LEN)
    adrp t1, cur_il
    ldr t0, [t1, :lo12:cur_il]
    cmp t0, #N_TRUNK
    b.hs 1f
    adrp t1, few_k1
    ldr t0, [t1, :lo12:few_k1]
    lsl rcx, t0, #9
1:  ret

# From ffn, in the place of the vmaxss that bounds the sum of the eight probabilities from
# below: xmm0 = that sum, rbp = the token's workspace: top_w = the eight probabilities in
# falling order, lg = all 256 with those eight marked by -1.  -> xmm0 = what the weights are
# divided by.  The probabilities of the experts that are left out become 0.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, xmm1, xmm2.
few_mass:
    adrp t1, few_on
    ldr t0, [t1, :lo12:few_on]
    cbz t0, 9f
    adrp t1, cur_il
    ldr t0, [t1, :lo12:cur_il]
    cmp t0, #N_TRUNK
    b.hs 9f
    adrp t0, few_k2
    ldr rdx, [t0, :lo12:few_k2]
    movi v0.4s, #0
    mov eax, #0
    LA t0, O_top_w
    add rcx, t0, rbp
1:  ldr s31, [rcx, rax, lsl #2]
    fadd s0, s0, s31
    add rax, rax, #1
    cmp rax, rdx
    b.hs 5f
    cmp rax, #N_TOP
    b.lo 1b
    LA t0, O_lg                     // the further ones, as ffn finds the first eight
    add rsi, t0, rbp
2:  ldr s1, [rsi]
    mov edi, #0
    mov r8d, #1
3:  ldr s2, [rsi, r8, lsl #2]
    fcmp s2, s1
    b.le 4f
    mov v1.16b, v2.16b
    mov edi, r8d
4:  add r8d, r8d, #1
    cmp r8d, #256
    b.lo 3b
    mov t0w, #0xbf800000            // -1: taken
    str t0w, [rsi, rdi, lsl #2]
    fadd s0, s0, s1
    add rax, rax, #1
    cmp rax, rdx
    b.lo 2b
5:  adrp t0, few_k1
    ldr rax, [t0, :lo12:few_k1]
    b 7f
6:  str wzr, [rcx, rax, lsl #2]
    add rax, rax, #1
7:  cmp rax, #N_TOP
    b.lo 6b
9:  LA t0, few_clamp
    ldr s31, [t0]
    fcmp s0, s31
    fcsel s0, s0, s31, gt
    ret
