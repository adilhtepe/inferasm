# The kernels for AVX-512 (F, BW, DQ, VL) with VNNI; src/zenv.s chooses.  Written for Zen 4
# (docs/machines/ryzen7950x.md), which has vpdpbusd in the EVEX form only.
#
# Q8_0 rows: the values of every eight blocks are stored in turn, four of each block
# (zk_tr8, for the weights and for the activation), so vpdpbusd adds a block up in one
# dword and no sum is moved across a register.  K blocks lie as in the file: a block of 256 is unpacked once into four zmm registers, its scales
# into four more, and every activation of the segment is multiplied from there; nothing of
# a block goes through the stack.  The integer sums of the four lanes, the float
# operations and their order are those of the kernels of kfile.inc: the same results bit
# for bit (T-ISA, T-KFILE).  One activation is a segment of one, by the same code.
.equ KF_512, 1
.include "kfile.inc"

.balign 64
z_nib:      .fill 4, 8, 0               # shifts: low nibbles | high nibbles
            .fill 4, 8, 4
z_hl1:      .fill 4, 8, 4               # Q6_K, weights 0..63: bits 0-1 | 2-3 of the high bytes
            .fill 4, 8, 2               # to bits 4-5 (shift left)
z_hr2:      .fill 4, 8, 0               # weights 64..127: bits 4-5 | 6-7 (shift right)
            .fill 4, 8, 2
z_bit:      .fill 32, 1, 1              # Q5_K: the high bit of sub-blocks 2k | 2k+1
            .fill 32, 1, 2
            .fill 32, 1, 4
            .fill 32, 1, 8
            .fill 32, 1, 16
            .fill 32, 1, 32
            .fill 32, 1, 64
            .fill 32, 1, 128
z_s32:      .irp j, 0, 1, 2, 3, 4, 5, 6, 7      # vpermw: scale j for 32 weights (16 words)
            .fill 16, 2, \j
            .endr
z_s16:      .irp j, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
            .fill 8, 2, \j                      # scale j for 16 weights (8 words)
            .endr
z_lane:     .irp j, 0, 1, 2, 3              # vpermps: value j of four to lane j
            .fill 4, 4, \j
            .endr
z_min:      .irp k, 0, 1                    # vpermw: min j for the two sums of 16 of sub-block j,
            .irp j, 0, 1, 2, 3, 4, 5, 6, 7  # for two activations
            .fill 2, 2, \j
            .endr
            .endr
z_0f:       .long 0x0f0f0f0f
z_10:       .long 0x10101010
z_30:       .long 0x30303030

# Registers of a block, for all its activations:
#   zmm16 .. zmm19  the 256 weights as bytes      zmm20 .. zmm23  a scale (word) per pair
#   xmm2  the 8 mins (Q4_K, Q5_K); xmm2, xmm3 the 16 scales (Q6_K)
#   zmm12 the mins (Q4_K, Q5_K) or the scales (Q6_K) for the sums of two activations
#   xmm13 dmin, xmm14 d, each four times; zmm15, zmm24 .. zmm31 constants
#
# Four activations at a time (KZ_DOT4 and what follows it): each has four float sums, the
# four lanes of the kernels of kfile.inc, so four of them fill a register, an activation a lane.  The
# operations on a lane are those of one activation (KZ45_PAIR), in its order.  What is left
# of a segment, one to three activations, goes one by one.

# One activation: the kernel of one is the kernel of several on the pair in the view.
.macro KZ_ONE name
\name:
    lea r10, [rbp+SEG_Y]                # y, q, d, bs lie as in a pair
    mov r11d, 1
    jmp \name\()_m
.endm
.if (SEG_Q-SEG_Y-8) | (SEG_D-SEG_Y-16) | (SEG_BS-SEG_Y-24)
.error "a view does not hold y, q, d, bs as a pair does"
.endif
    KZ_ONE kf_q4k
    KZ_ONE kf_q5k
    KZ_ONE kf_q6k

# zmm6 = 16 dwords, sums of scale * weight * activation of the block at [rsi] -> xmm6, the
# four lanes added.  Clobbers zmm7 .. zmm11.
.macro KZ_DOT
    vpmaddubsw zmm8, zmm16, [rsi]
    vpmaddubsw zmm9, zmm17, [rsi+64]
    vpmaddubsw zmm10, zmm18, [rsi+128]
    vpmaddubsw zmm11, zmm19, [rsi+192]
    vpmaddwd zmm6, zmm8, zmm20
    vpmaddwd zmm7, zmm9, zmm21
    vpdpwssd zmm6, zmm10, zmm22
    vpdpwssd zmm7, zmm11, zmm23
    vpaddd zmm6, zmm6, zmm7
    vextracti64x4 ymm7, zmm6, 1
    vpaddd ymm6, ymm6, ymm7
    vextracti128 xmm7, ymm6, 1
    vpaddd xmm6, xmm6, xmm7
.endm

# Four activations, r9 = their pairs, rsi = 256 * block, rdx = 32 * block.
# KZ_DOT4: zmm4 = their sums as KZ_DOT forms them, activation j in lane j.
# Clobbers rdi, zmm5 .. zmm11.
.macro KZ_DOT4_ONE a, dst
    mov rdi, [r9+32*\a+8]
    vpmaddubsw zmm8, zmm16, [rdi+rsi]
    vpmaddubsw zmm9, zmm17, [rdi+rsi+64]
    vpmaddubsw zmm10, zmm18, [rdi+rsi+128]
    vpmaddubsw zmm11, zmm19, [rdi+rsi+192]
    vpmaddwd \dst, zmm8, zmm20
    vpdpwssd \dst, zmm9, zmm21
    vpdpwssd \dst, zmm10, zmm22
    vpdpwssd \dst, zmm11, zmm23
.endm
.macro KZ_DOT4
    KZ_DOT4_ONE 0, zmm4
    KZ_DOT4_ONE 1, zmm5
    KZ_DOT4_ONE 2, zmm6
    KZ_DOT4_ONE 3, zmm7
    vshufi32x4 zmm8, zmm4, zmm5, 0x88
    vshufi32x4 zmm9, zmm4, zmm5, 0xdd
    vshufi32x4 zmm10, zmm6, zmm7, 0x88
    vshufi32x4 zmm11, zmm6, zmm7, 0xdd
    vpaddd zmm8, zmm8, zmm9
    vpaddd zmm10, zmm10, zmm11
    vshufi32x4 zmm4, zmm8, zmm10, 0x88
    vshufi32x4 zmm5, zmm8, zmm10, 0xdd
    vpaddd zmm4, zmm4, zmm5
.endm
# zmm10, zmm11 = the products of zmm12 with the sums of 16 of the four activations, pairs
# added: the first four dwords of activation j in lane j of zmm10, the others of zmm11.
# Clobbers rdi, zmm8, zmm9.
.macro KZ_BSUM4
    mov rdi, [r9+24]
    vmovdqu ymm8, [rdi+rdx]
    mov rdi, [r9+32+24]
    vinserti64x4 zmm8, zmm8, [rdi+rdx], 1
    mov rdi, [r9+64+24]
    vmovdqu ymm9, [rdi+rdx]
    mov rdi, [r9+96+24]
    vinserti64x4 zmm9, zmm9, [rdi+rdx], 1
    vpmaddwd zmm8, zmm8, zmm12
    vpmaddwd zmm9, zmm9, zmm12
    vshufi32x4 zmm10, zmm8, zmm9, 0x88
    vshufi32x4 zmm11, zmm8, zmm9, 0xdd
.endm
# xmm5 = the scales of the four activations for this block.  Clobbers rdi.
.macro KZ_D4
    mov rdi, [r9+16]
    vmovss xmm5, [rdi+rbx*4]
    mov rdi, [r9+32+16]
    vinsertps xmm5, xmm5, dword ptr [rdi+rbx*4], 0x10
    mov rdi, [r9+64+16]
    vinsertps xmm5, xmm5, dword ptr [rdi+rbx*4], 0x20
    mov rdi, [r9+96+16]
    vinsertps xmm5, xmm5, dword ptr [rdi+rbx*4], 0x30
.endm
.macro KZ45_FOUR
    KZ_DOT4
    KZ_BSUM4
    vshufps zmm8, zmm10, zmm11, 0x88        # a pair of sub-blocks a dword, as vpmaddwd on the
    vshufps zmm9, zmm10, zmm11, 0xdd        # sums of 32 gives them
    vpaddd zmm8, zmm8, zmm9
    vcvtdq2ps zmm8, zmm8
    KZ_D4
    vmulps xmm6, xmm13, xmm5
    vmulps xmm5, xmm14, xmm5
    vpermps zmm6, zmm15, zmm6
    vpermps zmm5, zmm15, zmm5
    vmulps zmm8, zmm8, zmm6
    vmovups zmm7, [r15]
    vsubps zmm7, zmm7, zmm8
    vcvtdq2ps zmm4, zmm4
    vmulps zmm4, zmm4, zmm5
    vaddps zmm7, zmm7, zmm4
    vmovups [r15], zmm7
    add r9, 128
    add r15, 64
.endm

# The kernels' own entry and rows: KM_ENTER with the accumulators on a cache line, and the
# rows of KM_ROW_BEGIN and KM_ROW_END for four activations at a time.
.equ KZ_RSP, KM_FRAME               # rsp of the entry
.macro KZ_ENTER
    mov rax, rsp
    sub rsp, KM_FRAME+8
    and rsp, -64
    mov [rsp+KZ_RSP], rax
    mov [rsp+KM_PAIRS], r10
    mov [rsp+KM_NP], r11
    mov r14, [rip+mv_rb]
    imul r14, r12
    add r14, [rbp+SEG_W]
    mov rax, [rip+mv_nin]
    shr rax, 8
    mov [rsp+KM_NBLK], rax
.endm
.macro KZ_ROW_BEGIN
    vpxor xmm0, xmm0, xmm0
    mov rcx, [rsp+KM_NP]
    lea r15, [rsp+KM_ACC]
0:  vmovdqa64 [r15], zmm0           # (KM_ACC has room for 32 activations)
    add r15, 64
    sub rcx, 4
    ja 0b
    xor ebx, ebx
.endm
.macro KZ_ROW_END
    mov r9, [rsp+KM_PAIRS]
    mov rcx, [rsp+KM_NP]
    lea r15, [rsp+KM_ACC]
    sub rcx, 4
    jb 8f
0:  vmovaps zmm0, [r15]             # (0 + 1) + (2 + 3), as vhaddps twice
    vshufps zmm1, zmm0, zmm0, 0x88
    vshufps zmm0, zmm0, zmm0, 0xdd
    vaddps zmm0, zmm1, zmm0
    vmovshdup zmm1, zmm0
    vaddps zmm0, zmm0, zmm1
    vextracti128 xmm1, ymm0, 1
    vextracti32x4 xmm4, zmm0, 2
    vextracti32x4 xmm5, zmm0, 3
    mov rax, [r9]
    vmovss [rax+r12*4], xmm0
    mov rax, [r9+32]
    vmovss [rax+r12*4], xmm1
    mov rax, [r9+64]
    vmovss [rax+r12*4], xmm4
    mov rax, [r9+96]
    vmovss [rax+r12*4], xmm5
    add r9, 128
    add r15, 64
    sub rcx, 4
    jae 0b
8:  add rcx, 4
    jz 9f
0:  vmovups xmm0, [r15]
    vhaddps xmm0, xmm0, xmm0
    vhaddps xmm0, xmm0, xmm0
    mov rax, [r9]
    vmovss [rax+r12*4], xmm0
    add r9, 32
    add r15, 16
    dec rcx
    jnz 0b
9:  inc r12
.endm
# All activations of the segment for the block: four at a time, then one by one.
.macro KZ_ALL four, one
    KM_PAIRS_BEGIN
    sub rcx, 4
    jb 5f
    mov rsi, rbx
    shl rsi, 8
    mov rdx, rbx
    shl rdx, 5
3:  \four
    sub rcx, 4
    jae 3b
5:  add rcx, 4
    jz 7f
6:  \one
    dec rcx
    jnz 6b
7:
.endm

# Head of a Q4_K / Q5_K block: scales, mins, d, dmin.
.macro KZ45_HEAD
    K45_UNPACK
    vpermw zmm20, zmm27, zmm1
    vpermw zmm21, zmm28, zmm1
    vpermw zmm22, zmm29, zmm1
    vpermw zmm23, zmm30, zmm1
    movzx eax, word ptr [r14]
    vmovd xmm14, eax
    vcvtph2ps xmm14, xmm14
    vbroadcastss xmm14, xmm14
    movzx eax, word ptr [r14+2]
    vmovd xmm13, eax
    vcvtph2ps xmm13, xmm13
    vbroadcastss xmm13, xmm13
.endm

# One activation, in the order of the kernels of kfile.inc: the min term, then the sums.
.macro KZ45_PAIR
    KM_PAIR_PTRS
    vmovups xmm0, [r15]
    vmovdqu xmm3, [rdx]
    vphaddw xmm3, xmm3, [rdx+16]
    vpmaddwd xmm3, xmm3, xmm2
    vcvtdq2ps xmm3, xmm3
    vmulss xmm5, xmm13, [rdi+rbx*4]
    vshufps xmm5, xmm5, xmm5, 0
    vmulps xmm3, xmm3, xmm5
    vsubps xmm0, xmm0, xmm3
    KZ_DOT
    vmulss xmm4, xmm14, [rdi+rbx*4]
    vshufps xmm4, xmm4, xmm4, 0
    vcvtdq2ps xmm6, xmm6
    vmulps xmm6, xmm6, xmm4
    vaddps xmm0, xmm0, xmm6
    vmovups [r15], xmm0
    add r9, 32
    add r15, 16
.endm

.macro KZ_CONST tab
    vmovdqu64 zmm24, [rip+z_nib]
    vpbroadcastd zmm25, [rip+z_0f]
    vmovdqu64 zmm27, [rip+\tab]
    vmovdqu64 zmm28, [rip+\tab+64]
    vmovdqu64 zmm29, [rip+\tab+128]
    vmovdqu64 zmm30, [rip+\tab+192]
    vmovdqu64 zmm15, [rip+z_lane]
.endm

# 32 packed bytes at off -> 64 weights: the low nibbles, then the high ones.
.macro KZ_NIB dst, off
    vbroadcasti64x4 \dst, [r14+\off]
    vpsrlvq \dst, \dst, zmm24
    vpandd \dst, \dst, zmm25
.endm

.macro KZ_PREFETCH
    prefetcht0 [r14+PF_K]
    prefetcht0 [r14+PF_K+64]
    prefetcht0 [r14+PF_K+128]
.endm

.macro KZ_BLOCK_END bytes
    add r14, \bytes
    inc rbx
    cmp rbx, [rsp+KM_NBLK]
    jb 2b
    KZ_ROW_END
    cmp r12, r13
    jb 1b
    mov rsp, [rsp+KZ_RSP]
    ret
.endm

# A segment with many activations goes through its rows for eight of them at a time: the
# activations lie 8 KiB apart (SLOT_Q), so the same block of all of them falls into the
# same sets of the first cache, which has eight ways.  The rows are in the cache from the
# second pass on.  Up to eleven go in one pass: one to three alone would cost more.
.macro KZ_MANY name
\name\()_m:
    cmp r11, 12
    jb \name\()_n
    push r12                            # 16: first row, 8: pairs, 0: activations left
    push r10
    push r11
1:  mov r11, [rsp]
    mov eax, 8
    cmp r11, 12
    cmovae r11, rax
    sub [rsp], r11
    mov r10, [rsp+8]
    mov rax, r11
    shl rax, 5
    add [rsp+8], rax
    mov r12, [rsp+16]
    call \name\()_n
    cmp qword ptr [rsp], 0
    jne 1b
    add rsp, 24
    ret
.endm
    KZ_MANY kf_q4k
    KZ_MANY kf_q5k
    KZ_MANY kf_q6k

kf_q4k_n:
    KZ_ENTER
    KZ_CONST z_s32
    vmovdqu64 zmm31, [rip+z_min]
1:  KZ_ROW_BEGIN
2:  KZ_PREFETCH
    KZ45_HEAD
    KZ_NIB zmm16, 16
    KZ_NIB zmm17, 48
    KZ_NIB zmm18, 80
    KZ_NIB zmm19, 112
    vpermw zmm12, zmm31, zmm2
    KZ_ALL KZ45_FOUR, KZ45_PAIR
    KZ_BLOCK_END 144

kf_q5k_n:
    KZ_ENTER
    KZ_CONST z_s32
    vmovdqu64 zmm31, [rip+z_min]
    vpbroadcastd zmm26, [rip+z_10]
1:  KZ_ROW_BEGIN
2:  KZ_PREFETCH
    KZ45_HEAD
    vbroadcasti64x4 zmm12, [r14+16]     # the high bits, for both halves
    KZ_NIB zmm16, 48
    KZ_NIB zmm17, 80
    KZ_NIB zmm18, 112
    KZ_NIB zmm19, 144
    vptestmb k1, zmm12, [rip+z_bit]
    vptestmb k2, zmm12, [rip+z_bit+64]
    vptestmb k3, zmm12, [rip+z_bit+128]
    vptestmb k4, zmm12, [rip+z_bit+192]
    vpaddb zmm16{k1}, zmm16, zmm26
    vpaddb zmm17{k2}, zmm17, zmm26
    vpaddb zmm18{k3}, zmm18, zmm26
    vpaddb zmm19{k4}, zmm19, zmm26
    vpermw zmm12, zmm31, zmm2
    KZ_ALL KZ45_FOUR, KZ45_PAIR
    KZ_BLOCK_END 176

# 128 weights of a Q6_K block: 64 bytes of nibbles at 64 h, 32 bytes of high bits.
.macro KZ6_HALF lo, hi, h
    vmovdqu64 \hi, [r14+64*\h]
    vbroadcasti64x4 zmm8, [r14+128+32*\h]
    vpsllvq zmm9, zmm8, [rip+z_hl1]
    vpsrlvq zmm10, zmm8, [rip+z_hr2]
    vpandd \lo, \hi, zmm25
    vpsrlq \hi, \hi, 4
    vpandd \hi, \hi, zmm25
    vpternlogd \lo, zmm9, zmm26, 0xf8   # lo | (bits & 0x30)
    vpternlogd \hi, zmm10, zmm26, 0xf8
.endm

# One activation, and four, of a Q6_K block.  The offset term: -32 * sum(scale_j * bsum_j).
.macro KZ6_PAIR
    KM_PAIR_PTRS
    KZ_DOT
    vpmaddwd xmm4, xmm2, [rdx]
    vpmaddwd xmm5, xmm3, [rdx+16]
    vpaddd xmm4, xmm4, xmm5
    vpslld xmm4, xmm4, 5
    vpsubd xmm6, xmm6, xmm4
    vmulss xmm5, xmm14, [rdi+rbx*4]
    vshufps xmm5, xmm5, xmm5, 0
    vcvtdq2ps xmm6, xmm6
    vmulps xmm6, xmm6, xmm5
    vaddps xmm6, xmm6, [r15]
    vmovups [r15], xmm6
    add r9, 32
    add r15, 16
.endm
.macro KZ6_FOUR
    KZ_DOT4
    KZ_BSUM4
    vpaddd zmm8, zmm10, zmm11
    vpslld zmm8, zmm8, 5
    vpsubd zmm4, zmm4, zmm8
    KZ_D4
    vmulps xmm5, xmm14, xmm5
    vpermps zmm5, zmm15, zmm5
    vcvtdq2ps zmm4, zmm4
    vmulps zmm4, zmm4, zmm5
    vaddps zmm4, zmm4, [r15]
    vmovups [r15], zmm4
    add r9, 128
    add r15, 64
.endm

kf_q6k_n:
    KZ_ENTER
    KZ_CONST z_s16
    vpbroadcastd zmm26, [rip+z_30]
1:  KZ_ROW_BEGIN
2:  KZ_PREFETCH
    prefetcht0 [r14+PF_K+192]
    vpmovsxbw ymm1, xmmword ptr [r14+192]   # the 16 scales
    vpermw zmm20, zmm27, zmm1
    vpermw zmm21, zmm28, zmm1
    vpermw zmm22, zmm29, zmm1
    vpermw zmm23, zmm30, zmm1
    vmovdqa xmm2, xmm1
    vextracti128 xmm3, ymm1, 1
    movzx eax, word ptr [r14+208]
    vmovd xmm14, eax
    vcvtph2ps xmm14, xmm14
    vbroadcastss xmm14, xmm14
    KZ6_HALF zmm16, zmm17, 0
    KZ6_HALF zmm18, zmm19, 1
    vinserti64x4 zmm12, zmm1, ymm1, 1
    KZ_ALL KZ6_FOUR, KZ6_PAIR
    KZ_BLOCK_END 210

# ---- Q8_0 rows ----

# The values of every eight Q8_0 blocks (256 bytes), four of each block in turn: dword g of
# block b goes from place 8 b + g to place 8 g + b.  Its own inverse.
# rdi = the values, rcx = groups of 256 bytes (1 or more).  Clobbers rcx, rdi, zmm16 .. zmm31.
.globl zk_tr8
zk_tr8:
1:  vmovdqu32 ymm16, [rdi]
    vmovdqu32 ymm17, [rdi+32]
    vmovdqu32 ymm18, [rdi+64]
    vmovdqu32 ymm19, [rdi+96]
    vinserti32x8 zmm16, zmm16, [rdi+128], 1     # blocks 0 | 4, 1 | 5, 2 | 6, 3 | 7
    vinserti32x8 zmm17, zmm17, [rdi+160], 1
    vinserti32x8 zmm18, zmm18, [rdi+192], 1
    vinserti32x8 zmm19, zmm19, [rdi+224], 1
    vpunpckldq zmm20, zmm16, zmm17
    vpunpckhdq zmm21, zmm16, zmm17
    vpunpckldq zmm22, zmm18, zmm19
    vpunpckhdq zmm23, zmm18, zmm19
    vpunpcklqdq zmm24, zmm20, zmm22     # lanes: g 0 | 4 of blocks 0-3, of blocks 4-7
    vpunpckhqdq zmm25, zmm20, zmm22     # g 1 | 5
    vpunpcklqdq zmm26, zmm21, zmm23     # g 2 | 6
    vpunpckhqdq zmm27, zmm21, zmm23     # g 3 | 7
    vshufi32x4 zmm28, zmm24, zmm25, 0x88        # g 0, g 1
    vshufi32x4 zmm29, zmm26, zmm27, 0x88        # g 2, g 3
    vshufi32x4 zmm30, zmm24, zmm25, 0xdd        # g 4, g 5
    vshufi32x4 zmm31, zmm26, zmm27, 0xdd        # g 6, g 7
    vmovdqu32 [rdi], zmm28
    vmovdqu32 [rdi+64], zmm29
    vmovdqu32 [rdi+128], zmm30
    vmovdqu32 [rdi+192], zmm31
    add rdi, 256
    dec rcx
    jnz 1b
    ret

.equ KQ_Y, 0                        # y, d, bs of up to four activations
.equ KQ_D, 32
.equ KQ_BS, 64
.equ KQ_FIRST, 96                   # first row, pairs and activations left
.equ KQ_PAIRS, 104
.equ KQ_NP, 112
.equ KQ_FRAME, 120

# Pair a of the pass: its q to a register, the rest to the frame.  r15 = the pairs.
.macro KQ_OPEN a, q
    mov rax, [r15+32*\a]
    mov [rsp+KQ_Y+8*\a], rax
    mov \q, [r15+32*\a+8]
    mov rax, [r15+32*\a+16]
    mov [rsp+KQ_D+8*\a], rax
    mov rax, [r15+32*\a+24]
    mov [rsp+KQ_BS+8*\a], rax
.endm

# Eight blocks (weights in zmm16 .. zmm19, their scales in ymm5) against activation a:
# ymm\a += (sum(u a) - 128 sum(a)) * (weight scale * activation scale), as kf_q8r.
.macro KQ_STEP a, q
    vpxor xmm8, xmm8, xmm8
    vpdpbusd zmm8, zmm16, [\q+rdx]
    vpdpbusd zmm8, zmm17, [\q+rdx+64]
    vpdpbusd zmm8, zmm18, [\q+rdx+128]
    vpdpbusd zmm8, zmm19, [\q+rdx+192]
    vextracti64x4 ymm9, zmm8, 1
    vpaddd ymm8, ymm8, ymm9
    mov rax, [rsp+KQ_BS+8*\a]
    vpmovsxwd ymm9, xmmword ptr [rax+rdi]
    vpslld ymm9, ymm9, 7
    vpsubd ymm8, ymm8, ymm9
    vcvtdq2ps ymm8, ymm8
    mov rax, [rsp+KQ_D+8*\a]
    vmulps ymm9, ymm5, [rax+rdi*2]
    vmulps ymm8, ymm8, ymm9
    vaddps ymm\a, ymm\a, ymm8
.endm

.macro KQ_CLOSE a
    vextractf128 xmm8, ymm\a, 1
    vaddps xmm8, xmm\a, xmm8
    vhaddps xmm8, xmm8, xmm8
    vhaddps xmm8, xmm8, xmm8
    mov rax, [rsp+KQ_Y+8*\a]
    vmovss [rax+r12*4], xmm8
.endm

# The rows r12 .. r13 against n activations (4 or 1).
.macro KQ_ROWS n
    KQ_OPEN 0, r8
    .if \n > 1
    KQ_OPEN 1, r9
    KQ_OPEN 2, r10
    KQ_OPEN 3, rsi
    KQ_ROWS2
    cmp r12, r13
    jae 9f
    .endif
1:  vxorps xmm0, xmm0, xmm0
    .if \n > 1
    vxorps xmm1, xmm1, xmm1
    vxorps xmm2, xmm2, xmm2
    vxorps xmm3, xmm3, xmm3
    .endif
    mov rcx, [rip+mv_nin]
    shr rcx, 4
    lea r11, [r14+rcx]              # the values, behind two bytes of scale a block
    shl rcx, 4                      # bytes of the values
    xor edx, edx
    xor edi, edi
2:  vcvtph2ps ymm5, xmmword ptr [r14+rdi]
    prefetcht0 [r11+rdx+PF_D]       # the hardware stream stops at every 4 KiB page
    prefetcht0 [r11+rdx+PF_D+64]
    prefetcht0 [r11+rdx+PF_D+128]
    prefetcht0 [r11+rdx+PF_D+192]
    vmovdqu64 zmm16, [r11+rdx]
    vmovdqu64 zmm17, [r11+rdx+64]
    vmovdqu64 zmm18, [r11+rdx+128]
    vmovdqu64 zmm19, [r11+rdx+192]
    KQ_STEP 0, r8
    .if \n > 1
    KQ_STEP 1, r9
    KQ_STEP 2, r10
    KQ_STEP 3, rsi
    .endif
    add rdi, 16
    add rdx, 256
    cmp rdx, rcx
    jb 2b
    KQ_CLOSE 0
    .if \n > 1
    KQ_CLOSE 1
    KQ_CLOSE 2
    KQ_CLOSE 3
    .endif
    add r14, [rip+mv_rb]
    inc r12
    cmp r12, r13
    jb 1b
9:
.endm

# Eight blocks of two rows (zmm16 .. zmm19, zmm20 .. zmm23; their scales in the halves of
# zmm5) against activation a, which is loaded once for both: zmm\a += what KQ_STEP adds, the
# first row in the lower half.
.macro KQ_STEP2 a, q
    vmovdqu64 zmm24, [\q+rdx]
    vmovdqu64 zmm25, [\q+rdx+64]
    vmovdqu64 zmm26, [\q+rdx+128]
    vmovdqu64 zmm27, [\q+rdx+192]
    vpxor xmm8, xmm8, xmm8
    vpxor xmm9, xmm9, xmm9
    vpdpbusd zmm8, zmm16, zmm24
    vpdpbusd zmm9, zmm20, zmm24
    vpdpbusd zmm8, zmm17, zmm25
    vpdpbusd zmm9, zmm21, zmm25
    vpdpbusd zmm8, zmm18, zmm26
    vpdpbusd zmm9, zmm22, zmm26
    vpdpbusd zmm8, zmm19, zmm27
    vpdpbusd zmm9, zmm23, zmm27
    vshufi64x2 zmm10, zmm8, zmm9, 0x44
    vshufi64x2 zmm11, zmm8, zmm9, 0xee
    vpaddd zmm8, zmm10, zmm11
    mov rax, [rsp+KQ_BS+8*\a]
    vpmovsxwd ymm9, xmmword ptr [rax+rdi]
    vpslld ymm9, ymm9, 7
    vshufi64x2 zmm9, zmm9, zmm9, 0x44
    vpsubd zmm8, zmm8, zmm9
    vcvtdq2ps zmm8, zmm8
    mov rax, [rsp+KQ_D+8*\a]
    vbroadcastf64x4 zmm9, [rax+rdi*2]
    vmulps zmm9, zmm5, zmm9
    vmulps zmm8, zmm8, zmm9
    vaddps zmm\a, zmm\a, zmm8
.endm
.macro KQ_CLOSE2 a
    vextractf64x4 ymm9, zmm\a, 1
    vextractf128 xmm8, ymm\a, 1
    vextractf128 xmm10, ymm9, 1
    vaddps xmm8, xmm\a, xmm8
    vaddps xmm9, xmm9, xmm10
    vhaddps xmm8, xmm8, xmm9            # row 0: 0 + 1, 2 + 3 | row 1
    vhaddps xmm8, xmm8, xmm8
    mov rax, [rsp+KQ_Y+8*\a]
    vmovlps qword ptr [rax+r12*4], xmm8
.endm
# Pairs of rows from r12 on, against four activations (q in r8, r9, r10, rsi).
# Leaves r12 and r14 at the first row that has no other.  Clobbers rbx, r15.
.macro KQ_ROWS2
    mov rbx, [rip+mv_rb]
    lea rax, [r12+2]
    cmp rax, r13
    ja 8f
7:  vpxor xmm0, xmm0, xmm0
    vpxor xmm1, xmm1, xmm1
    vpxor xmm2, xmm2, xmm2
    vpxor xmm3, xmm3, xmm3
    mov rcx, [rip+mv_nin]
    shr rcx, 4
    lea r11, [r14+rcx]
    lea r15, [r11+rbx*2]            # the next two rows
    shl rcx, 4
    xor edx, edx
    xor edi, edi
6:  vcvtph2ps ymm5, xmmword ptr [r14+rdi]
    lea rax, [r14+rbx]
    vcvtph2ps ymm8, xmmword ptr [rax+rdi]
    vinsertf64x4 zmm5, zmm5, ymm8, 1
    lea rax, [r15+rbx]
    prefetcht0 [r15+rdx]
    prefetcht0 [r15+rdx+64]
    prefetcht0 [r15+rdx+128]
    prefetcht0 [r15+rdx+192]
    prefetcht0 [rax+rdx]
    prefetcht0 [rax+rdx+64]
    prefetcht0 [rax+rdx+128]
    prefetcht0 [rax+rdx+192]
    lea rax, [r11+rbx]
    vmovdqu64 zmm16, [r11+rdx]
    vmovdqu64 zmm17, [r11+rdx+64]
    vmovdqu64 zmm18, [r11+rdx+128]
    vmovdqu64 zmm19, [r11+rdx+192]
    vmovdqu64 zmm20, [rax+rdx]
    vmovdqu64 zmm21, [rax+rdx+64]
    vmovdqu64 zmm22, [rax+rdx+128]
    vmovdqu64 zmm23, [rax+rdx+192]
    KQ_STEP2 0, r8
    KQ_STEP2 1, r9
    KQ_STEP2 2, r10
    KQ_STEP2 3, rsi
    add rdi, 16
    add rdx, 256
    cmp rdx, rcx
    jb 6b
    KQ_CLOSE2 0
    KQ_CLOSE2 1
    KQ_CLOSE2 2
    KQ_CLOSE2 3
    lea r14, [r14+rbx*2]
    add r12, 2
    lea rax, [r12+2]
    cmp rax, r13
    jbe 7b
8:
.endm

# Q8_0 rows for any number of activations: four a pass over the rows of the call (the
# passes after the first find them in the cache), then one a pass.
    KZ_ONE kf_q8r
kf_q8r_m:
    sub rsp, KQ_FRAME
    mov [rsp+KQ_FIRST], r12
    mov [rsp+KQ_PAIRS], r10
    mov [rsp+KQ_NP], r11
3:  mov r12, [rsp+KQ_FIRST]
    mov r14, [rip+mv_rb]
    imul r14, r12
    add r14, [rbp+SEG_W]
    mov r15, [rsp+KQ_PAIRS]
    cmp qword ptr [rsp+KQ_NP], 4
    jb 4f
    KQ_ROWS 4
    add qword ptr [rsp+KQ_PAIRS], 128
    sub qword ptr [rsp+KQ_NP], 4
    jnz 3b
    add rsp, KQ_FRAME
    ret
4:  KQ_ROWS 1
    add qword ptr [rsp+KQ_PAIRS], 32
    dec qword ptr [rsp+KQ_NP]
    jnz 3b
    add rsp, KQ_FRAME
    ret

# The table of this family: Q8_0 rows for one activation and for several, then the K
# kernels for one activation (Q4_K, Q5_K, Q6_K) and for several.
.balign 8
.globl kf_tab_avx512
kf_tab_avx512:
    .quad kf_q8r, kf_q8r_m
    .quad kf_q4k, kf_q5k, kf_q6k
    .quad kf_q4k_m, kf_q5k_m, kf_q6k_m
