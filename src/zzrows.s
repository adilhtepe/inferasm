# How the rows of a product are handed out where the threads have all of one memory (D148).
#
# pool_rows (thread.s) gives rows out in fixed shares or in chunks of one size, or in guided
# chunks, which grow smaller towards the end of the product.  mv_run (blas.s) takes fixed shares
# below mv_static and guided chunks for a prompt batch only; both were chosen on a machine with
# two memory nodes (D22, D60).  On the Ryzen 9 7950X, one node and two groups of eight cores with a
# cache of their own, two other choices together were the fastest of nine: every chunked
# product guided, and fixed shares only below ROWS_STATIC.
#
# It runs with the kernels of zk_zen4.s and one memory node, the kind of machine it was measured on.
# Everywhere else the rows go out as before: also where the system does not say which cpus there
# are, as in the macOS builds, and in the port, which has no such kernels.
# No result depends on who computes a row.
#
# mv_run calls this file in the place of its call of pool_rows, of the same length: no code
# of blas.s moves.
.include "defs.inc"

.equ ROWS_STATIC, 1 << 20           # bytes: from here on a product goes out in chunks

.text
.globl rows_out

# From mv_run, with the arguments of pool_rows: rdi = fn, rsi = rows of node 0, rdx = rows of
# node 1, rcx = chunk, 0 = fixed shares, bit 32 = guided.  mv_run has read mv_static by now: the first
# product of a run still goes by the old one.  Clobbers as pool_rows.
rows_out:
    cmp qword ptr [rip+env_isa], 3
    jne 2f
    cmp qword ptr [rip+env_na], 0   # (cpus not known: neither are the nodes)
    je 2f
    cmp qword ptr [rip+env_nnode], 1
    jne 2f
    cmp qword ptr [rip+mv_static], ROWS_STATIC
    je 1f
    mov qword ptr [rip+mv_static], ROWS_STATIC
1:  test rcx, rcx
    jz 2f
    bts rcx, 32
2:  jmp pool_rows
