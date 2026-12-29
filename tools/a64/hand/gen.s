The passages of src/gen.s that tools/a64/port.py does not translate as they stand.

keep_io has the number of its system call in a register; here a number is a constant.

ct_now is read beside ct_prior, times in cycles of the 2.7 GHz counter of the server the engine
was tuned on.  The counter of an ARM processor counts at 25 MHz to 1 GHz: its value is scaled to
that unit, or the first times measured would pull the estimates a hundred times below the others.

@x86
11: push rdx
    mov rax, r10
    mov rdi, [rip+keep_fd]
    cmp rdx, rcx
    cmova rdx, rcx
    syscall
    pop rdx
@=
11: push rdx
    mov rdi, [rip+keep_fd]
    cmp rdx, rcx
    cmova rdx, rcx
    test r10, r10
    jnz 12f
    xor eax, eax                    # read
    syscall
    jmp 13f
12: mov eax, 1                      # write
    syscall
13: pop rdx

@@ routine ct_now
    isb                             // the instructions before it are done, as after lfence
    mrs t0, cntvct_el0
    mrs t1, cntfrq_el0
    movz t2, #0xbb00, lsl #16        // 2,700,000,000 << 16
    movk t2, #0xa0ee, lsl #32
    udiv t1, t2, t1                 // cycles of 2.7 GHz a tick, 16 bits after the point
    mul t2, t0, t1
    umulh t0, t0, t1
    extr rax, t0, t2, #16
    ret
