# T-PAGE: calls loc_alloc (src/zzpage.s) with what tests/page_check.py wants.  Reads cases of four
# words of 8 bytes from its input (env_isa, env_na, env_nnode, bytes) until it ends; writes two
# for each: the address it gave, and how many of rbx, rbp, r12 .. r15 and rsp are not what they were.
# Then it writes /proc/self/smaps, in which the kernel says what each area was advised.
.include "defs.inc"
.globl _start, env_isa, env_na, env_nnode, alloc
.bss
.balign 8
in:         .skip 32
out:        .skip 16
sp0:        .skip 8
env_na:     .skip 8
env_isa:    .skip 8
env_nnode:  .skip 8
buf:        .skip 65536
.section .rodata
maps:       .asciz "/proc/self/smaps"
.text
alloc:                              # as in util.s, each area a page away from the one before it
    lea rsi, [rdi+4096]
    mov eax, 9
    xor edi, edi
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    syscall
    push rax
    mov rdi, rax                    # a page that no one may read parts the areas
    mov esi, 4096
    xor edx, edx
    mov eax, 10
    syscall
    pop rax
    add rax, 4096
    mov ecx, 0x77777777             # what alloc may change, it changes
    mov edx, ecx
    mov esi, ecx
    mov edi, ecx
    mov r8d, ecx
    ret
_start:
1:  xor eax, eax                    # read
    xor edi, edi
    lea rsi, [rip+in]
    mov edx, 32
    syscall
    cmp rax, 32
    jne 2f
    mov rax, [rip+in]
    mov [rip+env_isa], rax
    mov rax, [rip+in+8]
    mov [rip+env_na], rax
    mov rax, [rip+in+16]
    mov [rip+env_nnode], rax
    mov rdi, [rip+in+24]
    mov ebx, 101
    mov ebp, 102
    mov r12d, 103
    mov r13d, 104
    mov r14d, 105
    mov r15d, 106
    mov [rip+sp0], rsp
    call loc_alloc
    mov [rip+out], rax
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
    mov [rip+out+8], rcx
    lea rsi, [rip+out]
    mov edx, 16
    call put
    jmp 1b
2:  mov eax, 2                      # open
    lea rdi, [rip+maps]
    xor esi, esi
    syscall
    mov ebx, eax
3:  xor eax, eax
    mov edi, ebx
    lea rsi, [rip+buf]
    mov edx, 65536
    syscall
    test rax, rax
    jle 4f
    mov rdx, rax
    lea rsi, [rip+buf]
    call put
    jmp 3b
4:  mov eax, 60
    xor edi, edi
    syscall
put:                                # rdx bytes at rsi
    mov eax, 1
    mov edi, 1
    syscall
    sub rdx, rax
    jbe 5f
    add rsi, rax
    jmp put
5:  ret
