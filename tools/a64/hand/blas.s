src/blas.s tells the threads without work what the next product will read (warm_*, D30): lists
for the shares and the prefetcher of one server.  The pool of a64/thread.s has no such threads,
so what writes the lists goes.

@x86
.equ WARM_JOBS, 4096
.equ WARM_E, 160
@=
@x86
.lcomm warm_new, 8
.lcomm warm_tab, WARM_JOBS*WARM_E
@=
@x86
warm_begin:
...
warm_publish:
    mov rax, [rip+warm_new]
    test rax, rax
    jz 1f
    mov [rip+warm_cnt], rax
    inc qword ptr [rip+warm_seq]
1: ret
@=
warm_begin:                         # (nothing here: see the head of thread.s)
warm_add:
warm_publish:
    ret
@x86
    mov rax, [rip+mv_jobno]
...
5:
    mov rbx, [rip+mv_type]
@=
    inc qword ptr [rip+mv_jobno]
    mov rbx, [rip+mv_type]

@@ routine transpose_q8r
    lsr rcx, rcx, #7                // 128 values: the halves of the four blocks are the rows of
1:  ldr q0, [rdi]                   // two 4 x 4 matrices of four values each, which st4 transposes
    ldr q1, [rdi, #32]
    ldr q2, [rdi, #64]
    ldr q3, [rdi, #96]
    ldr q4, [rdi, #16]
    ldr q5, [rdi, #48]
    ldr q6, [rdi, #80]
    ldr q7, [rdi, #112]
    st4 {v0.4s, v1.4s, v2.4s, v3.4s}, [rdi], #64
    st4 {v4.4s, v5.4s, v6.4s, v7.4s}, [rdi], #64
    subs rcx, rcx, #1
    b.ne 1b
    ret
