# T-WAKE: a program that calls wake_ffn (src/zzwake.s) for blocks 0 and 20 of a model of 40 blocks
# with 3 stacks of 256 experts each, a page an expert, on a mapped file of 40 * 3 * 256 pages.
# argv: file, "1" or "0": is the private copy (16 tensors of a page) in memory, "1" or "0": is
# the first block, "1" or "0": can the system give the memory of the stacks.
# Writes to stdout, as 8 bytes each: wk_last of the two helpers, the calls of exp_ahead, the
# pages of the file in memory before, and those that were there at that look or any since: a system with
# little room takes the first ones back while the last ones come, or before the last look.
# Linked with zzwake.o alone.
.include "defs.inc"
.equ PAGES, 40*3*256
.globl _start, env_ahead, env_sall, env_sexp, ex_cnt, cur_lt, cur_il, ltab, loc_new, tensors, n_tensors
.globl exp_ahead, now_ms, type_row_bytes, X_FGE, X_FDE, LT_SHIFT
.equ X_FGE, 8
.equ X_FDE, 10
.equ LT_SHIFT, 9
.bss
.balign 4096
copy:       .skip 16*4096
tensors:    .skip 136*64
ltab:       .skip 41*512
loc_new:    .skip 136*8
ex_cnt:     .skip 256*4
env_ahead:  .skip 8
env_sall:   .skip 8
env_sexp:   .skip 8
cur_lt:     .skip 8
cur_il:     .skip 8
n_tensors:  .skip 8
calls:      .skip 8
out:        .skip 5*8
vec:        .skip PAGES
seen:       .skip PAGES             # 1: in memory at one of the looks
.text
_start:
    mov rbx, [rsp+16]               # the file
    mov r13, [rsp+24]
    mov r14, [rsp+32]
    mov r15, [rsp+40]
    mov eax, SYS_open
    mov rdi, rbx
    xor esi, esi
    syscall
    mov r8, rax
    mov eax, SYS_mmap
    xor edi, edi
    mov esi, PAGES*4096
    mov edx, 1
    mov r10d, 2                     # MAP_PRIVATE
    xor r9d, r9d
    syscall
    mov r12, rax                    # the stacks
    xor ecx, ecx
1:  mov eax, ecx                    # tensor ecx: 256 rows of 1,024 f32 in the third dimension
    shl eax, T_SHIFT
    lea rdi, [rip+tensors]
    add rdi, rax
    mov qword ptr [rdi+T_DIMS], 1024
    mov qword ptr [rdi+T_DIMS+8], 1
    mov qword ptr [rdi+T_DIMS+16], 256
    mov qword ptr [rdi+T_DIMS+24], 1
    mov eax, ecx
    shl rax, 20
    add rax, r12
    mov [rdi+T_DATA], rax
    mov eax, ecx                    # block and stack
    xor edx, edx
    mov esi, 3
    div esi
    shl eax, 6
    lea eax, [rax+rdx+X_FGE]
    lea rsi, [rip+ltab]
    mov [rsi+rax*8], rdi
    inc ecx
    cmp ecx, 120
    jb 1b
2:  mov eax, ecx                    # the private copy
    shl eax, T_SHIFT
    lea rdi, [rip+tensors]
    add rdi, rax
    mov qword ptr [rdi+T_DIMS], 1024
    mov qword ptr [rdi+T_DIMS+8], 1
    mov qword ptr [rdi+T_DIMS+16], 1
    mov qword ptr [rdi+T_DIMS+24], 1
    lea eax, [rcx-120]
    shl eax, 12
    lea rdx, [rip+copy]
    add rax, rdx
    mov [rdi+T_DATA], rax
    lea rdx, [rip+loc_new]
    mov [rdx+rcx*8], rax
    cmp byte ptr [r13], '1'
    jne 3f
    mov byte ptr [rax], 1
3:  inc ecx
    cmp ecx, 136
    jb 2b
    mov [rip+n_tensors], rcx
    mov qword ptr [rip+env_ahead], 2
    mov eax, 16*4096
    mov rcx, PAGES*4096
    cmp byte ptr [r15], '1'
    je 4f
    mov rcx, 1 << 50
4:  mov [rip+env_sexp], rcx
    add rcx, rax
    mov [rip+env_sall], rcx
    lea rdi, [rip+ex_cnt]           # nine experts
    xor ecx, ecx
5:  mov dword ptr [rdi+rcx*4], 1
    add ecx, 31
    cmp ecx, 256
    jb 5b
    cmp byte ptr [r14], '1'
    jne 7f
    xor ecx, ecx
6:  mov al, [r12+rcx]
    add ecx, 4096
    cmp ecx, 3*256*4096
    jb 6b
7:  call there
    mov [rip+out+24], rax
    xor edi, edi
    call block
    mov edi, 200
    call pause_ms
    mov edi, 20                     # (the system's own read-ahead reaches into block 1)
    call block
    mov ebp, 100                    # until all has been there, at most 10 s; 1 s where not all is
    cmp byte ptr [r15], '1'         # to come
    je 8f
    mov ebp, 10
8:  mov edi, 100
    call pause_ms
    call there                      # (how many so far, not how many now)
    mov [rip+out+32], rax
    cmp rax, PAGES
    jae 9f
    dec ebp
    jnz 8b
9:
    mov rax, [rip+wk_last]
    mov [rip+out], rax
    mov rax, [rip+wk_last+8]
    mov [rip+out+8], rax
    mov rax, [rip+calls]
    mov [rip+out+16], rax
    mov eax, SYS_write
    mov edi, 1
    lea rsi, [rip+out]
    mov edx, 40
    syscall
    mov eax, SYS_exit
    xor edi, edi
    syscall

block:                              # wake_ffn in block rdi; it has to keep these registers
    mov [rip+cur_il], rdi
    shl rdi, LT_SHIFT
    lea rax, [rip+ltab]
    add rdi, rax
    mov [rip+cur_lt], rdi
    push r12
    push r13
    push r14
    push r15
    mov ebx, 0x1234
    call wake_ffn
    cmp ebx, 0x1234
    jne 9f
    pop rax
    cmp rax, r15
    jne 9f
    pop rax
    cmp rax, r14
    jne 9f
    pop rax
    cmp rax, r13
    jne 9f
    pop rax
    cmp rax, r12
    jne 9f
    ret
9:  mov eax, SYS_exit
    mov edi, 3
    syscall

there:                              # -> rax = pages of the file in memory now or at a look before
    mov eax, 27
    mov rdi, r12
    mov esi, PAGES*4096
    lea rdx, [rip+vec]
    syscall
    xor eax, eax
    xor ecx, ecx
    lea rdx, [rip+vec]
    lea rdi, [rip+seen]
1:  movzx esi, byte ptr [rdx+rcx]
    and esi, 1
    or byte ptr [rdi+rcx], sil
    movzx esi, byte ptr [rdi+rcx]
    add eax, esi
    inc ecx
    cmp ecx, PAGES
    jb 1b
    ret

pause_ms:
    mov edx, edi
    mov eax, 7                      # poll
    xor edi, edi
    xor esi, esi
    syscall
    ret

exp_ahead:                          # (that of zenv.s asks for the experts of the pass)
    inc qword ptr [rip+calls]
    ret
now_ms:
    sub rsp, 24
    mov eax, 228                    # clock_gettime, CLOCK_MONOTONIC
    mov edi, 1
    mov rsi, rsp
    syscall
    imul rax, [rsp], 1000
    add rax, 100000
    add rsp, 24
    ret
type_row_bytes:
    lea rax, [rsi*4]
    ret
