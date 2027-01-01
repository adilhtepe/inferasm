# Large pages for the copy of the weights, by machine (D193).
#
# model_localize (model.s) copies the matrices that are not read from the file into memory of the
# program's own.  A processor finds an address through its table of pages, 4 KiB each, and every
# pass reads most of the copy: on the Ryzen 9 7950X the kernel is asked for pages of 2 MiB there
# (madvise), and writes the same text about 2% faster.  It gives them as far as it has free blocks
# of that size, and is asked for nothing else: a refusal changes nothing.
#
# It is asked with the kernels of zk_zen4.s and one memory node, the kind of machine it was measured
# on, as in zzrows.s.  With two nodes such pages were slower (D36): the kernel took them from
# the wrong one.  And only for this copy, which is used whole: the large areas of which a few pages
# are touched, for the states of sequences, made prompts 4% slower with such pages, each filled with
# zeros at its first touch, and smaller areas changed nothing.
#
# model_localize calls this file in the place of its call of alloc, of the same length: no code
# of model.s moves.
.include "defs.inc"

.equ PG_MIN, 4 << 20                # bytes: below this there is nothing to gain

.text
.globl loc_alloc

# As alloc: rdi = bytes -> rax.  Clobbers what alloc does (rcx, rdx, rsi, rdi, r8 .. r11).
loc_alloc:
    push rdi
    call alloc
    pop rsi
    cmp qword ptr [rip+env_isa], 3
    jne 1f
    cmp qword ptr [rip+env_na], 0   # (cpus not known: neither are the nodes)
    je 1f
    cmp qword ptr [rip+env_nnode], 1
    jne 1f
    cmp rsi, PG_MIN
    jb 1f
    push rax
    mov rdi, rax
    mov edx, 14                     # MADV_HUGEPAGE
    mov eax, 28                     # madvise
    syscall
    pop rax
1:  ret
