wk_busy is read and written by two threads with no job of the pool between them: what a helper did on
its stack is done before the main thread sees the 0 and gives the stack to the next one.

@@ cmp qword ptr [rcx+rbx*8], 0 .. jne 5f
    add t0, rcx, rbx, lsl #3
    ldar t0, [t0]
    cbnz t0, 5f

@@ mov qword ptr [rax+rbx*8], 0
    add t0, rax, rbx, lsl #3
    stlr xzr, [t0]                  // (the stack is not used behind this)
