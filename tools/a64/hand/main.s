The port has one command that src/ has not, test-pool (a64/pooltest.s): its thread pool is not
that of src/, and this is its check.  The usage text is that of src/ and does not name it.

@x86
s_texp: .asciz "test-exp"
@=
s_texp:     .asciz "test-exp"
s_tpool:    .asciz "test-pool"
@x86
    je .Lcmd_texp
    cmp rbx, 3
@=
    je .Lcmd_texp
    mov rsi, [rbp+8]
    lea rdi, [rip+s_tpool]
    call str_eq
    je pool_test
    cmp rbx, 3
