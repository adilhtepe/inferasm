The passages of src/model.s that tools/a64/port.py does not translate as they stand.

s1_head comes back at one of two places: at a jump that stands behind its call as bytes, or
five bytes further on.  Here the carry says which.

@x86
    call s1_head
    .byte 0xe9
    .long .Ls1_done - . - 4
    .byte 0x66, 0x90
@=
    call s1_head                    # (first stage) the product, the best row and its probability
    jnc .Ls1_done                   # carry set: no first stage, the whole head
@x86
6:  PROF_OFF P_MATVEC
    ret
5:  mov rdi, [rip+mtp_tens]
    call mv_begin
    add qword ptr [rsp], 5
    ret
@=
6:  PROF_OFF P_MATVEC
    clc
    ret
5:  mov rdi, [rip+mtp_tens]         # the two instructions the call stands for
    call mv_begin
    stc
    ret
@x86
q6kp_f32:
...
n4_quant:
@=
q6kp_f32:                           # (the private form is that of the file here: qdotf.s)
    mov edi, GT_Q6_K
    jmp dequant
n4_quant:
