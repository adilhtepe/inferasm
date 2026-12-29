The passage of src/http.s that tools/a64/port.py does not translate as it stands: the number
of the system call is set before a call that stands between.

@x86
    xor eax, eax
    mov rdi, [rip+cfd]
    call rq_new
    .byte 0x66, 0x90
    add rsi, rbx
    syscall
@=
    mov rdi, [rip+cfd]
    call rq_new                     # rsi = [rip+req]; nothing is known of the request (zserve.s)
    add rsi, rbx
    xor eax, eax                    # read
    syscall
