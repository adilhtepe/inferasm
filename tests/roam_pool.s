# T-ROAM, second program: the pool of threads (src/thread.s) while its threads are free
# (ro_free = 1), so that a worker sleeps soon.  Linked with thread.o and zzroam.o.
# argv: the number of threads.  Runs JOBS jobs of five kinds in turn: pool_run, pool_pair,
# pool_rows with chunks, with guided chunks and with fixed shares, each behind a pause of 0 to
# 16,383 looks.  Every call counts in a table; after the job every place of it has to be 1.
# Writes the number of jobs and the number of wrong places (8 bytes each), then waits for a signal.
.include "defs.inc"
.equ JOBS, 6000
.equ PLACES, 256
.globl _start, env_na, env_nb, env_nnode, env_cpu_a, env_cpu_b, prof, quota_cpus
.globl env_after, env_eq, env_var, env_pin, alloc, die
.bss
.balign 64
env_na:     .skip 8                 # 0: no cpus are known, so no look changes ro_free
env_nb:     .skip 8
env_nnode:  .skip 8
quota_cpus: .skip 8
env_cpu_a:  .skip 512
env_cpu_b:  .skip 512
prof:       .skip 512               # (counters of the engine)
out:        .skip 16
count:      .skip 2*PLACES*4        # per place, the second half for the second node
.text
_start:
    mov rsi, [rsp+16]
    movzx edi, byte ptr [rsi]
    sub edi, '0'
    call pool_init
    mov qword ptr [rip+ro_free], 1
    xor ebx, ebx                    # jobs
    mov r12d, 12345                 # a row of numbers for the pauses and sizes
1:  imul r12d, r12d, 1103515245
    add r12d, 12345
    mov ecx, r12d
    shr ecx, 18
2:  pause
    dec ecx
    jns 2b
    mov eax, r12d
    shr eax, 8
    and eax, 127
    lea r13d, [rax+1]               # rows of node 0
    xor r14d, r14d                  # of node 1
    mov eax, ebx
    xor edx, edx
    mov ecx, 5
    div ecx
    lea rdi, [rip+row]
    cmp edx, 1
    jb 3f
    je 4f
    cmp qword ptr [rip+pool_n], 1   # (one thread: all rows on node 0)
    je 5f
    lea r14d, [r13+17]
5:  mov rsi, r13
    mov ecx, 3
    cmp edx, 3
    jb 6f
    mov rcx, 0x100000008            # guided
    je 6f
    xor ecx, ecx                    # fixed shares
6:  mov rdx, r14
    call pool_rows
    jmp 7f
3:  lea rdi, [rip+one]
    mov r13, [rip+pool_n]
    call pool_run
    jmp 7f
4:  lea rdi, [rip+one]
    and r13d, 7
    inc r13d
    mov rsi, r13
    call pool_pair
7:  lea rsi, [rip+count]            # 1 where a call belongs, 0 elsewhere
    xor ecx, ecx
8:  xor eax, eax
    cmp ecx, r13d
    setb al
    lea edx, [rcx-PLACES]
    cmp ecx, PLACES
    jb 9f
    cmp edx, r14d
    setb al
9:  cmp [rsi+rcx*4], eax
    je 10f
    inc qword ptr [rip+out+8]
10: mov dword ptr [rsi+rcx*4], 0
    inc ecx
    cmp ecx, 2*PLACES
    jb 8b
    inc ebx
    cmp ebx, JOBS
    jb 1b
    mov [rip+out], rbx
    mov eax, SYS_write
    mov edi, 1
    lea rsi, [rip+out]
    mov edx, 16
    syscall
11: mov eax, 34                     # pause
    syscall
    jmp 11b
one:                                # rdi = an index
    lea rax, [rip+count]
    lock inc dword ptr [rax+rdi*4]
    ret
row:                                # rdi = node, rsi .. rdx - 1 = rows
    shl rdi, 10
    lea rax, [rip+count]
    add rax, rdi
1:  cmp rsi, rdx
    jae 2f
    lock inc dword ptr [rax+rsi*4]
    inc rsi
    jmp 1b
2:  ret
alloc:                              # rdi = bytes -> rax
    mov rsi, rdi
    xor edi, edi
    mov eax, 9                      # mmap
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    syscall
    ret
env_pin:
env_var:
env_after:
env_eq:
    xor eax, eax
    ret
die:
    mov eax, 231
    mov edi, 7
    syscall
