The routines of src/zzsys.s that compute on the x87 stack, in 80 bits: here in f64.  What they
give goes to numbers of six places.

@@ routine sy_exp
    // n = x / log 2 to the nearest, r = x - n log 2, the series of exp r with 18 terms,
    // 2^n in two factors (n may be far below)
.pushsection .rodata
.balign 8
sy_iln2: .double 1.4426950408889634074
sy_ln2h: .quad 0x3fe62e42fee00000   // log 2 in two parts, the first with zeros at its end
sy_ln2l: .quad 0x3dea39ef35793c76
sy_far:  .double 2200.0
.popsection
    LA t0, sy_iln2
    ldp d24, d25, [t0]
    ldp d26, d27, [t0, #16]
    fmul d28, d0, d24
    frintn d28, d28
    fneg d29, d27
    fminnm d28, d28, d27
    fmaxnm d28, d28, d29
    fmul d29, d28, d25
    fsub d30, d0, d29
    fmul d29, d28, d26
    fsub d30, d30, d29              // r
    fmov d31, #1.0
    fmov d29, #1.0
    mov t1, #17
1:  scvtf d27, t1
    fmul d29, d29, d30
    fdiv d29, d29, d27
    fadd d29, d31, d29              // 1 + r / k (..)
    subs t1, t1, #1
    b.ne 1b
    fcvtzs t1, d28
    asr t2, t1, #1
    sub t1, t1, t2
    mov t3, #0x3ff
    add t1, t1, t3
    add t2, t2, t3
    cmp t2, #1                      // (n is at least -2200: two factors reach to -2044)
    b.lt 2f
    lsl t1, t1, #52
    lsl t2, t2, #52
    fmov d24, t1
    fmov d25, t2
    fmul d0, d29, d24
    fmul d0, d0, d25
    ret
2:  movi d0, #0
    ret

@@ routine sy_ln
    // x = 2^n m, m between sqrt(1/2) and sqrt 2; s = (m - 1) / (m + 1); log m = 2 (s + s^3/3 + ..)
.pushsection .rodata
.balign 8
sy_l54:  .double 18014398509481984.0
sy_rt2:  .double 1.4142135623730951
.popsection
    LA t0, sy_l54
    ldp d25, d26, [t0]
    mov t3, #0
    fmov t1, d0
    lsr t2, t1, #52
    cbnz t2, 1f
    fmul d0, d0, d25                // subnormal
    mov t3, #-54
    fmov t1, d0
    lsr t2, t1, #52
1:  sub t2, t2, #0x3ff
    add t3, t3, t2                  // n
    and t1, t1, #0x000fffffffffffff
    orr t1, t1, #0x3ff0000000000000
    fmov d24, t1
    fcmp d24, d26
    b.le 2f
    fmov d27, #0.5
    fmul d24, d24, d27
    add t3, t3, #1
2:  fmov d31, #1.0
    fsub d27, d24, d31
    fadd d28, d24, d31
    fdiv d27, d27, d28              // s
    fmul d28, d27, d27
    movi d29, #0
    mov t1, #27
3:  scvtf d30, t1
    fdiv d30, d31, d30
    fmul d29, d29, d28
    fadd d29, d29, d30
    subs t1, t1, #2
    b.gt 3b
    fmul d29, d29, d27
    fadd d29, d29, d29
    LA t0, sy_ln2h
    ldp d25, d26, [t0]
    scvtf d30, t3
    fmul d26, d30, d26
    fadd d29, d29, d26
    fmul d25, d30, d25
    fadd d0, d25, d29
    ret
