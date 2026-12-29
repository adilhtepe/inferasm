The products of a block of Q8_0: the sum of the signed products, which the signs and absolute values of
src/ give too, but where an activation is -128 (a NaN, an infinity, a block of tiny values): src/ has the
wrong sign there, as its kern_q8 has (docs/arm64.md, Integer kernels).

@@ vmovdqu xmm2, [r14+2] .. vmovd [rsp+rdx*4], xmm2
    ldur q2, [r14, #2]
    ldur q3, [r14, #18]
    ldp q4, q5, [r8]
    movi v6.4s, #0
    sdot v6.4s, v2.16b, v4.16b
    sdot v6.4s, v3.16b, v5.16b
    addv s2, v6.4s
    str s2, [sp, rdx, lsl #2]
