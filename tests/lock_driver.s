# T-LOCK: a program that calls lock_weights (src/zzlock.s) once for a table of seven tensors.
# argv: a file of 64 pages, "1" or "0": is there a second lookup table (the pass of model.s has
# one, the other pass none), "1" or "0": -P, "1" or "0": can the system give the memory ("2": the
# copies are said to be larger than it, which is no reason not to try; "3": as "1", and the
# program has 300 MiB of memory of its own), "1" or "0": -w.
# Writes to stdout, as 8 bytes each, where the file and the private memory lie, then
# /proc/self/smaps.  Exit status 3: a register that has to be kept was not.
# Linked with zzlock.o and zzwake.o alone.  With LK_CALL it is another program, linked with all objects:
# it calls env_tab_local (zenv.s), where the pass of model.s ends its loading, once as a run does and
# once as INFERASM_TEST=localize does, and writes "t" where that calls tab_local, "w" for lock_weights.  The tensors, f32 rows of 1,024 values, a page each:
#   0  the first lookup table: pages 0 .. 9 of the file; with -P the private pages 0 .. 9
#   1  copied: the private pages 10 .. 13
#   2  in the file from the middle of page 12 on, 3 pages long
#   3  pages 20 .. 29: the second lookup table (with -P the private pages 14 .. 23), or a matrix
#   4  in the file from page 40 on, two matrices of a stack: 8 pages by its entry, 5 by dnl_fb
#   5  copied: the private page 24
#   6  the last page of the file
.include "defs.inc"
.ifdef LK_CALL
.globl lk_begin, lk_tab, lk_lock
.text
lk_begin:
    call env_tab_local
    mov qword ptr [rip+env_tl], 1
    call env_tab_local
    mov eax, SYS_exit
    xor edi, edi
    syscall
lk_tab:
    lea rsi, [rip+lk_t]
    jmp lk_say
lk_lock:
    lea rsi, [rip+lk_w]
lk_say:
    mov eax, SYS_write
    mov edi, 1
    mov edx, 1
    syscall
    ret
lk_t:       .ascii "t"
lk_w:       .ascii "w"
            .balign 4
.else
.globl _start, env_ahead, env_sall, env_sexp, ex_cnt, cur_lt, cur_il, ltab, loc_new, tensors, n_tensors
.globl exp_ahead, now_ms, type_row_bytes, X_FGE, X_FDE, LT_SHIFT, g_tab, tab_mem, dnl_fb, fmt_u64, err_cstr
.equ X_FGE, 8
.equ X_FDE, 10
.equ LT_SHIFT, 9
.macro place n, base, page, more=0, pages=1, copied=0, deep=1
    lea rdi, [rip+tensors+\n*(1<<T_SHIFT)]
    mov qword ptr [rdi+T_DIMS], 1024
    mov qword ptr [rdi+T_DIMS+8], \pages
    mov qword ptr [rdi+T_DIMS+16], \deep
    mov qword ptr [rdi+T_DIMS+24], 1
    lea rax, [\base+\page*4096+\more]
    mov [rdi+T_DATA], rax
    .if \copied
    mov [rip+loc_new+\n*8], rax
    .endif
.endm
.bss
.balign 65536                       # (pages of 64 KB on some AArch64 systems)
copy:       .skip 32*4096
            .balign 65536
tensors:    .skip 8*(1<<T_SHIFT)
loc_new:    .skip 8*8
dnl_fb:     .skip 8*8
g_tab:      .skip 6*8
tab_mem:    .skip 8
ltab:       .skip 8
ex_cnt:     .skip 256*4
env_ahead:  .skip 8
env_sall:   .skip 8
env_sexp:   .skip 8
cur_lt:     .skip 8
cur_il:     .skip 8
n_tensors:  .skip 8
out:        .skip 16
buf:        .skip 65536
.text
smaps:      .asciz "/proc/self/smaps"
_start:
    mov rbx, rsp
    mov eax, SYS_open
    mov rdi, [rbx+16]
    xor esi, esi
    xor edx, edx
    syscall
    mov r8, rax
    mov eax, SYS_mmap
    xor edi, edi
    mov esi, 64*4096
    mov edx, 1
    mov r10d, 2                     # MAP_PRIVATE
    xor r9d, r9d
    syscall
    mov r12, rax
    mov [rip+out], rax
    lea r13, [rip+copy]
    mov [rip+out+8], r13
    place 0, r12, 0, 0, 10
    place 1, r13, 10, 0, 4, 1
    place 2, r12, 12, 2048, 3
    place 3, r12, 20, 0, 10
    place 4, r12, 40, 0, 4, 0, 2
    place 5, r13, 24, 0, 1, 1
    place 6, r12, 63
    mov qword ptr [rip+dnl_fb+4*8], 2560
    mov qword ptr [rip+n_tensors], 7
    lea rax, [rip+tensors]
    mov [rip+g_tab], rax
    mov rdx, [rbx+24]
    cmp byte ptr [rdx], '1'
    jne 1f
    add rax, 3*(1<<T_SHIFT)
    mov [rip+g_tab+40], rax
1:  mov rdx, [rbx+32]
    cmp byte ptr [rdx], '1'
    jne 2f
    mov qword ptr [rip+tab_mem], 1
    cmp qword ptr [rip+g_tab+40], 0
    je 2f                           # (the other pass makes no copies for -P)
    place 0, r13, 0, 0, 10
    place 3, r13, 14, 0, 10
2:  mov rdx, [rbx+40]
    cmp byte ptr [rdx], '1'
    je 3f
    mov rax, 1 << 36
    lea rcx, [rip+tensors+6*(1<<T_SHIFT)]
    cmp byte ptr [rdx], '2'
    jne 20f
    lea rcx, [rip+tensors+5*(1<<T_SHIFT)]
20: cmp byte ptr [rdx], '3'
    je 22f
21: mov [rcx+T_DIMS+24], rax
    jmp 3f
22: mov eax, SYS_mmap
    xor edi, edi
    mov esi, 300 << 20
    mov edx, 3
    mov r10d, 0x8022                # MAP_PRIVATE | MAP_ANONYMOUS | MAP_POPULATE
    mov r8, -1
    xor r9d, r9d
    syscall
3:  mov rdx, [rbx+48]
    movzx eax, byte ptr [rdx]
    sub eax, '0'
    mov [rip+lock_on], rax
    mov r14d, 0x1234
    mov r15d, 0x2345
    mov ebp, 0x3456
    push rbx
    push r12
    push r13
    call lock_weights
    pop rax
    cmp rax, r13
    jne 9f
    pop rax
    cmp rax, r12
    jne 9f
    pop rax
    cmp rax, rbx
    jne 9f
    cmp r14d, 0x1234
    jne 9f
    cmp r15d, 0x2345
    jne 9f
    cmp ebp, 0x3456
    jne 9f
    mov eax, SYS_write
    mov edi, 1
    lea rsi, [rip+out]
    mov edx, 16
    syscall
    mov eax, SYS_open
    lea rdi, [rip+smaps]
    xor esi, esi
    xor edx, edx
    syscall
    mov ebx, eax
4:  mov edi, ebx
    xor eax, eax                    # read
    lea rsi, [rip+buf]
    mov edx, 65536
    syscall
    test rax, rax
    jle 5f
    mov rdx, rax
    mov eax, SYS_write
    mov edi, 1
    lea rsi, [rip+buf]
    syscall
    jmp 4b
5:  mov eax, SYS_exit
    xor edi, edi
    syscall
9:  mov eax, SYS_exit
    mov edi, 3
    syscall

type_row_bytes:                     # f32
    lea rax, [rsi*4]
    ret
exp_ahead:
    ret
now_ms:
    xor eax, eax
    ret
fmt_u64:                            # (that of chat.s; the numbers here are below 10)
    add al, '0'
    mov [rdi], al
    inc rdi
    ret
err_cstr:
    xor edx, edx
1:  cmp byte ptr [rsi+rdx], 0
    je 2f
    inc rdx
    jmp 1b
2:  mov eax, SYS_write
    mov edi, 2
    syscall
    ret
.endif
