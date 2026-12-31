# The part of T-ACT in assembly (tests/act_check.py links it with build/qdot.o into a program of its own): it calls the routines
# of src/qdot.s that turn activations into bytes.  Not a part of the engine.
#
# Standard input: which routine (32 bits: 0 = act_q8, 1 = act_q8k, 2 = act_q8kp for Q4_K and Q5_K, 3 = act_q8kp for Q6_K), then
# N floats.  Standard output: the N bytes, the scales and the sums (16 bits each) as the routine leaves them, each in a field
# of ROOM bytes that was full of 0x5a.
.intel_syntax noprefix
.include "defs.inc"
.equ ROOM, 1 << 20
.globl _start
.ifndef N
.error "N"
.endif

.bss
.balign 64
d_which: .skip 8
in_buf:  .skip N*4 + 64
d_q:     .skip ROOM
d_d:     .skip ROOM
d_s:     .skip ROOM

.text
_start:
    lea rsi, [rip+d_which]
    mov edx, 4
    call take
    lea rsi, [rip+in_buf]
    mov edx, N*4
    call take
    lea rdi, [rip+d_q]
    mov ecx, 3*ROOM
    mov eax, 0x5a
    rep stosb
    lea rsi, [rip+in_buf]
    mov ecx, N
    lea rdi, [rip+d_q]
    lea rdx, [rip+d_d]
    lea r8, [rip+d_s]
    mov rax, [rip+d_which]
    test rax, rax
    jz 1f
    cmp rax, 1
    je 2f
    mov r9d, GT_Q4KP
    cmp rax, 2
    je 3f
    mov r9d, GT_Q6KP
3:  mov [rip+mv_type], r9
    call act_q8kp
    jmp 4f
1:  call act_q8
    jmp 4f
2:  call act_q8k
4:  lea rsi, [rip+d_q]
    mov ebx, 3*ROOM
5:  mov edi, 1
    mov rdx, rbx
    mov eax, 1
    push rsi
    syscall
    pop rsi
    test rax, rax
    jle fails
    add rsi, rax
    sub rbx, rax
    jnz 5b
    xor edi, edi
    mov eax, 60
    syscall

# rdx bytes of standard input -> rsi.
take:
    xor edi, edi
    xor eax, eax
    push rsi
    push rdx
    syscall
    pop rdx
    pop rsi
    test rax, rax
    jle fails
    add rsi, rax
    sub rdx, rax
    jnz take
    ret
fails:
    mov edi, 1
    mov eax, 60
    syscall
