# AArch64.  Written by tools/a64/port.py from src/zzhook.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Two tests and an allocation that the code of model.s and http.s makes through a call in the place of an
# instruction of the same length, so that nothing in those files moves
# (docs/agent-engineering.md, Code placement).  The name of the file puts it behind the
# kernels of zk_vnni.s in the link.
.include "defs.inc"

.text
# From hc_mix (model.s), in the place of its call of transpose_q8r: the activation bytes of
# the product that mv_begin has set up, brought into the order its kernel reads.  The
# kernels of qdot.s for Q8R rows read them transposed; those for AVX2 and AVX-VNNI read
# them as act_q8 leaves them (env_mv_fix in zenv.s gives such a product the type GT_Q8_0);
# those of zk_zen4.s eight blocks in turn, as env_act has them.  Arguments of transpose_q8r
# (blas.s): rdi = the bytes, rcx = their number, a multiple of 256.  Clobbers rcx, rdi and
# the vector registers.
.globl hc_order
hc_order:
    LA t1, mv_type
    ldr t0, [t1]
    cmp t0, #GT_Q8R
    b.eq transpose_q8r
    ret

# From feed_check (http.s), in the place of its load of pq_n: -> rcx = the requests that
# wait for the running one to give way: none while another fiber has no request, because
# the next pass lets that fiber take the oldest (fwd_run in fiber.s).  Clobbers nothing else.
.globl pq_wait
pq_wait:
    PUSH x30
    adrp t0, pq_n
    ldr rcx, [t0, :lo12:pq_n]
    adrp t1, fb_on                  // no other fiber: it has to give way itself
    ldr t0, [t1, :lo12:fb_on]
    cbz t0, 1f
    PUSH rax
    bl fb_free
    POP rax
    b.ne 1f
    mov ecx, #0
1:  POP x30
    ret

# From gen_init2 (gen.s), once for each fiber with its statics in place, instead of its call of
# alloc: the table of the copy drafts, and then alloc.  The table is not in fbss itself, because
# fb_swap (fiber.s) exchanges every byte of fbss whenever the fibers take turns.
# rdi = bytes -> rax = memory.  Clobbers as alloc.
.globl gen_own
gen_own:
    PUSH x30
    PUSH rdi
    mov edi, #((1 << NG_BITS)*4)
    bl alloc
    adrp t0, ng_tab
    str rax, [t0, :lo12:ng_tab]
    POP rdi
    POP x30
    b alloc
