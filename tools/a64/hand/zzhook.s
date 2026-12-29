There is one order of the activation bytes for rearranged Q8_0 rows here: that of
transpose_q8r (a64/blas.s), which the kernels of a64/qdot.s read.

@x86
    je transpose_q8r
    cmp qword ptr [rip+env_isa], 3
    je 1f
    ret
1:  shr rcx, 8
    jmp zk_tr8
@=
    je transpose_q8r
    ret
