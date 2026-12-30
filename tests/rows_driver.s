# T-ROWS: calls rows_out (src/zzrows.s) with what tests/rows_check.py wants and writes what
# reaches pool_rows, for which this file has a stand-in.  Reads cases of eight words of 8 bytes from
# its input (env_isa, env_na, env_nnode, mv_static, rdi, rsi, rdx, rcx) until it ends; writes seven
# for each: rdi, rsi, rdx, rcx as pool_rows has them, mv_static after it, how often it was called,
# and how many of rbx, rbp, r12 .. r15 and rsp are not what they were.
.include "defs.inc"
.globl _start, env_isa, env_na, env_nnode, mv_static, pool_rows
.bss
.balign 8
in:         .skip 64
out:        .skip 56
sp0:        .skip 8
env_na:     .skip 8
env_isa:    .skip 8
env_nnode:  .skip 8
mv_static:  .skip 8
.text
_start:
1:  xor eax, eax                    # read
    xor edi, edi
    lea rsi, [rip+in]
    mov edx, 64
    syscall
    cmp rax, 64
    jne 2f
    mov rax, [rip+in]
    mov [rip+env_isa], rax
    mov rax, [rip+in+8]
    mov [rip+env_na], rax
    mov rax, [rip+in+16]
    mov [rip+env_nnode], rax
    mov rax, [rip+in+24]
    mov [rip+mv_static], rax
    mov qword ptr [rip+out+40], 0
    mov rdi, [rip+in+32]
    mov rsi, [rip+in+40]
    mov rdx, [rip+in+48]
    mov rcx, [rip+in+56]
    mov ebx, 101
    mov ebp, 102
    mov r12d, 103
    mov r13d, 104
    mov r14d, 105
    mov r15d, 106
    mov [rip+sp0], rsp
    call rows_out
    xor ecx, ecx
    .macro KEPT reg, value
    xor eax, eax
    cmp \reg, \value
    setne al
    add ecx, eax
    .endm
    KEPT rbx, 101
    KEPT rbp, 102
    KEPT r12, 103
    KEPT r13, 104
    KEPT r14, 105
    KEPT r15, 106
    KEPT rsp, [rip+sp0]
    mov rsp, [rip+sp0]
    mov [rip+out+48], rcx
    mov rax, [rip+mv_static]
    mov [rip+out+32], rax
    mov eax, SYS_write
    mov edi, 1
    lea rsi, [rip+out]
    mov edx, 56
    syscall
    jmp 1b
2:  mov eax, 231                    # exit_group: 0 at the end of the input
    xor edi, edi
    syscall
pool_rows:
    mov [rip+out], rdi
    mov [rip+out+8], rsi
    mov [rip+out+16], rdx
    mov [rip+out+24], rcx
    inc qword ptr [rip+out+40]
    ret
