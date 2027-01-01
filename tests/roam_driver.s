# T-ROAM: a program that calls src/zzroam.s as thread.s and zenv.s do, with 5 threads (3 in
# the first group) that do nothing.  Linked with zzroam.o alone.
# argv: the number of memory nodes (and 10 more where the control group has a quota), "1" = no thread has begun, "2" = the id of the last one is wrong,
# "0" = neither; an entry of the environment; four cpus of the first group, four of the second
# ("-" = no cpus are known); five files that take the place of the schedstat of the threads.
# Writes the ids of the threads (5 x 4 bytes), then the value of ro_want (8).  Then, for every
# 8 bytes from stdin, a time in ns: sets the clock of the looks forward by it (back when it is negative), calls roam_wake once more than
# there are jobs until the next look, and writes 8 bytes each: ro_ready, ro_free, ro_moves,
# ro_hold, the calls of wake so far, 1 if the registers were kept, and what roam_spin gives.
.include "defs.inc"
.equ N, 5
.equ SYS_clone, 56
.equ SYS_pause, 34
.globl _start, env_na, env_nb, env_nnode, env_cpu_a, env_cpu_b, pool_n, pool_half, quota_cpus
.globl env_after, env_eq, env_var, env_pin, wake, die
.bss
.balign 16
env_na:     .skip 8
env_nb:     .skip 8
env_nnode:  .skip 8
quota_cpus: .skip 8
env_cpu_a:  .skip 512
env_cpu_b:  .skip 512
pool_n:     .skip 8
pool_half:  .skip 8
wakes:      .skip 8
swapped:    .skip 8
dt:         .skip 8
begun:      .skip 8
args:       .skip 8
out:        .skip 7*8
stacks:     .skip N*4096
.text
# rsi = a decimal number -> eax
number:
    xor eax, eax
1:  movzx ecx, byte ptr [rsi]
    sub ecx, '0'
    cmp ecx, 9
    ja 2f
    imul eax, eax, 10
    add eax, ecx
    inc rsi
    jmp 1b
2:  ret
put:                                # rsi, rdx: to stdout
    mov eax, SYS_write
    mov edi, 1
    syscall
    ret
_start:
    lea r15, [rsp+16]               # argv[1]
    mov [rip+args], r15
    mov qword ptr [rip+pool_n], N
    mov qword ptr [rip+pool_half], 3
    mov rsi, [r15]
    call number
    cmp eax, 10
    jb 3f
    sub eax, 10
    mov qword ptr [rip+quota_cpus], 4
3:  mov [rip+env_nnode], rax
    mov rax, [r15+24]
    cmp byte ptr [rax], '-'
    je 2f
    mov qword ptr [rip+env_na], 4
    mov qword ptr [rip+env_nb], 4
    xor ebx, ebx
1:  mov rsi, [r15+rbx*8+24]
    call number
    lea rdx, [rip+env_cpu_a]
    mov [rdx+rbx*2], ax
    mov rsi, [r15+rbx*8+56]
    call number
    lea rdx, [rip+env_cpu_b]
    mov [rdx+rbx*2], ax
    inc ebx
    cmp ebx, 4
    jb 1b
2:  mov rsi, [r15+16]
    call roam_env
    xor edi, edi
    call roam_pin
    mov ebx, 1
3:  mov eax, SYS_clone
    mov edi, 0x50f00
    mov rsi, rbx
    inc rsi
    shl rsi, 12
    lea rdx, [rip+stacks]
    add rsi, rdx
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    syscall
    test eax, eax
    jnz 4f
    mov edi, ebx
    call roam_pin
    lock inc dword ptr [rip+begun]
5:  mov eax, SYS_pause
    syscall
    jmp 5b
4:  inc ebx
    cmp ebx, N
    jb 3b
6:  pause
    cmp dword ptr [rip+begun], N-1
    jne 6b
    lea rcx, [rip+ro_old]           # no thread has waited this long: the first look has to put
    mov edx, 5                      # what it reads in its place
1:  mov qword ptr [rcx+rdx*8-8], -1
    dec edx
    jnz 1b
    lea rsi, [rip+ro_tid]
    mov edx, 4*N
    call put
    lea rsi, [rip+ro_want]
    mov edx, 8
    call put
    mov rax, [r15+8]
    lea rcx, [rip+ro_tid]
    cmp byte ptr [rax], '1'
    jne 7f
    mov dword ptr [rcx+4*(N-1)], 0
7:  cmp byte ptr [rax], '2'
    jne 8f
    mov dword ptr [rcx+4*(N-1)], 2147483000
8:  xor eax, eax                    # SYS_read
    xor edi, edi
    lea rsi, [rip+dt]
    mov edx, 8
    syscall
    cmp rax, 8
    jne 99f
    mov rax, [rip+dt]
    sub [rip+ro_t], rax
    mov rbx, 0x1111
    mov rbp, 0x2222
    mov r12, [rip+ro_jobs]
    inc r12
    mov r13, 0x3333
    mov r14, 0x4444
    mov r15, 0x5555
9:  call roam_wake
    dec r12
    jns 9b
    xor eax, eax
    cmp rbx, 0x1111
    jne 10f
    cmp rbp, 0x2222
    jne 10f
    cmp r12, -1
    jne 10f
    cmp r13, 0x3333
    jne 10f
    cmp r14, 0x4444
    jne 10f
    cmp r15, 0x5555
    jne 10f
    inc eax
    cmp qword ptr [rip+swapped], 0  # the first look that is at work: it begins from what each
    jne 10f                         # thread has waited so far
    cmp qword ptr [rip+ro_ready], 1
    jne 10f
    lea rsi, [rip+ro_cur]
    lea rcx, [rip+ro_old]
    mov edx, 5
2:  mov rdi, [rsi+rdx*8-8]
    cmp rdi, [rcx+rdx*8-8]
    je 3f
    xor eax, eax
3:  dec edx
    jnz 2b
10: lea rsi, [rip+out]
    mov [rsi+40], rax
    mov rax, [rip+ro_ready]
    mov [rsi], rax
    mov rax, [rip+ro_free]
    mov [rsi+8], rax
    mov rax, [rip+ro_moves]
    mov [rsi+16], rax
    mov rax, [rip+ro_hold]
    mov [rsi+24], rax
    mov rax, [rip+wakes]
    mov [rsi+32], rax
    mov rax, -1
    mov rcx, -1
    call roam_spin
    inc rax                         # (rax is kept)
    jnz 12f
    mov [rsi+48], rcx
12: mov edx, 56
    call put
    cmp qword ptr [rip+ro_ready], 1 # at work: from now on the files of the check
    jne 8b
    cmp qword ptr [rip+swapped], 0
    jne 8b
    inc qword ptr [rip+swapped]
    xor eax, eax                    # which begin at 0
    mov [rip+ro_awake], rax
    mov [rip+ro_since], rax
    lea rcx, [rip+ro_old]
    mov edx, 5
1:  mov [rcx+rdx*8-8], rax
    dec edx
    jnz 1b
    xor ebx, ebx
11: mov eax, SYS_open
    mov rcx, [rip+args]
    mov rdi, [rcx+rbx*8+88]
    xor esi, esi
    xor edx, edx
    syscall
    lea rcx, [rip+ro_fd]
    mov [rcx+rbx*4], eax
    inc ebx
    cmp ebx, N
    jb 11b
    jmp 8b
99: mov eax, 231
    xor edi, edi
    syscall

# Stand-ins for the engine
wake:
    inc qword ptr [rip+wakes]
    xor eax, eax                    # what a caller-saved register held is gone
    mov rcx, -1
    mov rdx, -1
    mov rsi, -1
    mov rdi, -1
    mov r8, -1
    mov r9, -1
    mov r10, -1
    mov r11, -1
    ret
env_pin:                            # the thread stays where it is; the check looks at what ro_set does
    ret
env_var:
    xor eax, eax
    ret
env_after:
    xor ecx, ecx
1:  mov dl, [rdi+rcx]
    test dl, dl
    jz 2f
    cmp dl, [rsi+rcx]
    jne 3f
    inc rcx
    jmp 1b
2:  lea rax, [rsi+rcx]
    ret
3:  xor eax, eax
    ret
env_eq:
    xor eax, eax
1:  mov dl, [rsi+rax]
    cmp dl, [rdi+rax]
    jne 2f
    inc rax
    test dl, dl
    jnz 1b
2:  ret
die:
    mov eax, 231
    mov edi, 7
    syscall
