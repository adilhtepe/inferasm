# Element types that src/dequant.s did not have when its code got its place: Q5_0 and Q5_1.
#
# A quantizer gives a matrix whose rows are no multiple of 256 one of them in the place of
# Q4_K or Q5_K: the usual small files have them (Qwen2.5 0.5B is 896 wide).  Their products
# go through the float kernel (kern_float, qdot.s), which needs nothing but this.
#
# dequant reaches the file with a jump of the length of the one it had.  Linked behind the
# kernels, in the section zcode, so that nothing measured moves.
.include "defs.inc"

.section zcode,"ax",@progbits
.balign 16
q5_pick:    .byte 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1    # the byte with the bit of a value
q5_bit:     .byte 1, 2, 4, 8, 16, 32, 64, 128, 1, 2, 4, 8, 16, 32, 64, 128   # and the bit in it
q5_low:     .fill 16, 1, 15
q5_high:    .fill 16, 1, 0xf0

.globl dq_more, q5_pick, q5_bit, q5_low, q5_high      # (the latter: zzdnmul.s)

# The end of dequant, with its registers, for a type it has no code for; r8 = the message
# for one that is not here either.  Of the general registers it clobbers rax, rcx, rdx, rsi.
dq_more:
    cmp edi, GT_Q5_0
    je dq_q5_0
    cmp edi, GT_Q5_1
    je dq_q5_1
    mov rsi, r8
    jmp die

# The 16 fifth bits of a half of a block, as bytes of 0 or 255 -> xmm1.  \at = where the
# two bytes that hold them lie.  Clobbers eax.
.macro Q5_BITS at
    movzx eax, word ptr [rsi+\at]
    vmovd xmm1, eax
    vpshufb xmm1, xmm1, [rip+q5_pick]
    vpand xmm1, xmm1, [rip+q5_bit]
    vpcmpeqb xmm1, xmm1, [rip+q5_bit]
.endm
# The low halves of 16 bytes at \at, or with \hi = 1 the upper ones -> xmm0.
.macro Q5_NIBBLES at, hi
    vmovdqu xmm0, [rsi+\at]
    .if \hi
    vpsrlw xmm0, xmm0, 4
    .endif
    vpand xmm0, xmm0, [rip+q5_low]
.endm
# 16 signed bytes xmm0 as floats, times xmm6, and with \min = 1 plus xmm7, to rdx.
# Clobbers xmm0, xmm2.
.macro Q5_OUT min
    .rept 4
    vpmovsxbd xmm2, xmm0
    vpsrldq xmm0, xmm0, 4
    vcvtdq2ps xmm2, xmm2
    vmulps xmm2, xmm2, xmm6
    .if \min
    vaddps xmm2, xmm2, xmm7
    .endif
    vmovups [rdx], xmm2
    add rdx, 16
    .endr
.endm

# block of 32: f16 d, u32 the fifth bits, u8 the lower four, value i and i + 16 in byte i
#   x = d * (q - 16),  q = 5 bits: with the fifth bit q - 16 is the lower four, without it
#   the lower four - 16, which is the lower four with the upper half of the byte set
dq_q5_0:
    shr rcx, 5
    jz 2f
1:  movzx eax, word ptr [rsi]
    vmovd xmm6, eax
    vcvtph2ps xmm6, xmm6
    vshufps xmm6, xmm6, xmm6, 0
    Q5_NIBBLES 6, 0
    Q5_BITS 2
    vpandn xmm1, xmm1, [rip+q5_high]
    vpor xmm0, xmm0, xmm1
    Q5_OUT 0
    Q5_NIBBLES 6, 1
    Q5_BITS 4
    vpandn xmm1, xmm1, [rip+q5_high]
    vpor xmm0, xmm0, xmm1
    Q5_OUT 0
    add rsi, 22
    dec rcx
    jnz 1b
2:  ret

# block of 32: f16 d, f16 m, then as above      x = d * q + m
dq_q5_1:
    shr rcx, 5
    jz 2f
1:  movzx eax, word ptr [rsi]
    vmovd xmm6, eax
    vcvtph2ps xmm6, xmm6
    vshufps xmm6, xmm6, xmm6, 0
    movzx eax, word ptr [rsi+2]
    vmovd xmm7, eax
    vcvtph2ps xmm7, xmm7
    vshufps xmm7, xmm7, xmm7, 0
    Q5_NIBBLES 8, 0
    Q5_BITS 4
    vpand xmm1, xmm1, [rip+q5_bit16]
    vpor xmm0, xmm0, xmm1
    Q5_OUT 1
    Q5_NIBBLES 8, 1
    Q5_BITS 6
    vpand xmm1, xmm1, [rip+q5_bit16]
    vpor xmm0, xmm0, xmm1
    Q5_OUT 1
    add rsi, 24
    dec rcx
    jnz 1b
2:  ret
.balign 16
q5_bit16:   .fill 16, 1, 16
