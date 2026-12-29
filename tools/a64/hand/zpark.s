The passage of src/zpark.s that tools/a64/port.py does not translate as it stands: a carry that
is set between a comparison and the jump that reads it.

@x86
    cmp rbx, -1
    stc
    je 8f
@=
    cmp rbx, -1
    jne 71f
    stc
    jmp 8f
71:
