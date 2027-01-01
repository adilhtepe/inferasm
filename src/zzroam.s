# Threads that leave a crowded cpu (D144).
#
# Every thread is bound to one cpu (env_pin, zenv.s): on a machine of its own that is the
# fastest placement measured.  Beside other work it is the slowest.  A thread that shares its
# cpu waits there while the cpu beside it is idle, and the main thread, whose part of a pass
# nobody can take over, waits with the whole engine behind it.  Several engines on one machine
# make it certain: thread 0 of each is bound to the same cpu.  Seen on the server on
# 2026-12-29: 6.3 threads wanted cpu 0 and about one each of the others; the main thread of
# the service ran 7% of the time and waited 92%.
#
# So the engine looks how long its threads waited for a cpu.  Linux counts that for every thread
# (/proc/self/task/<id>/schedstat: the time it ran, then the time it waited, in nanoseconds).
# Every time here is the main thread's, the sum of its two numbers: it stands still while that
# thread sleeps, so what a server sleeps between two requests is no time without waiting.
# A look comes every LOOK_NS at the most and counts when LOOK_MIN of that time has passed:
#   bound    until one thread waited more than 1/4 of the time in two looks that count, one
#            behind the other.  One is enough: every product waits for its last rows, and one
#            worker that shares its cpu with a busy program makes a pass a third to a half
#            longer.  Less is not enough: a bound main thread waits 4 to 6% on the server with
#            little beside it, and being free costs more than that (D171).  Two looks, because
#            a single thread is over the limit for one look now and then on any machine.
#            Then every thread may run on all cpus of its half of the threads (its memory
#            node, where its weights lie), and the system finds it a place.
#   free     until the main thread was not seen over the limit, in a single look, for ro_hold.
#            Then each is bound to its cpu again.
#            If that goes wrong within twice that time, the next try waits twice as long
#            (HOLD_MIN to HOLD_MAX); a try lasts until the next look that counts.
# While they are free, a worker without a job also sleeps sooner, SPIN_FREE looks at the job
# word instead of SPIN: a thread that only looks takes a cpu another one waits for, often
# one of this engine.  Every time it wakes counts a little as waiting, on an idle machine too,
# so only the main thread, which does not sleep in a pass, says when the crowd is gone.
# Where a thread runs changes no result.  A machine without these files stays bound.
#
# It runs where the cpus are on two memory nodes, the kind of machine it was made for, and where the
# control group has the time of fewer cpus than there would be threads (zzquota.s): others have the
# rest.  Time the group is held back counts as waiting here, so threads that are held back more than
# a quarter of the time come free with nobody beside them.  Measured on one node, free threads take
# 3 and 6% more time alone, and 35 and 54% less beside one and two engines of the same kind (D187).
# INFERASM_CPUS=follow asks for it on any other, INFERASM_CPUS=fixed keeps every thread bound.
# Not in the macOS builds, which do not bind threads.
#
# thread.s reaches this file through calls and a jump that take the place of others of the
# same length, zenv.s through a call; no code before this file moves.
.include "defs.inc"

.equ SYS_pread, 17
.equ SYS_close, 3
.equ SYS_gettid, 186
.equ SYS_setaffinity, 203
.equ SYS_clock_gettime, 228
.equ MAXCPU, 256                    # as in zenv.s
.equ MAXTHR, 48                     # MAX_THREADS of thread.s
.equ LOOK_JOBS, 64                  # jobs between two looks at the clock
.equ LOOK_NS, 100000000             # time between two looks at the threads, by the clock
.equ LOOK_MIN, 50000000             # time of the main thread a look has to be about
.equ SPIN, 200000                   # pauses of a worker before it sleeps: bound to its cpu,
.equ SPIN_FREE, 2000                # and free
.equ HOLD_MIN, 2000000000
.equ HOLD_MAX, 64000000000

.section zvars,"aw",@nobits
.balign 8
.globl ro_free, ro_moves, ro_want, ro_ready, ro_jobs, ro_t, ro_since, ro_hold, ro_tid, ro_fd   # T-ROAM
.globl ro_awake, ro_cur, ro_old     # T-ROAM
ro_zero:
ro_want:    .skip 8                 # INFERASM_CPUS: 1 follow, 2 fixed, 0 not given
ro_ready:   .skip 8                 # 0 before the first look, 1 at work, 2 does not run
ro_free:    .skip 8                 # 1: the threads may leave their cpus
ro_moves:   .skip 8                 # how often they were set free
ro_jobs:    .skip 8                 # jobs until the next look at the clock
ro_t:       .skip 8                 # when the threads were last looked at (ns, the clock)
ro_since:   .skip 8                 # free: when they last waited; bound: since when
ro_hold:    .skip 8
ro_awake:   .skip 8                 # the main thread's time at the last look that counted
ro_tid:     .skip MAXTHR*4          # the id of every thread, 0 = it has not begun
ro_fd:      .skip MAXTHR*4          # its schedstat
ro_cur:     .skip MAXTHR*8          # what it has waited (ns), as last read,
ro_old:     .skip MAXTHR*8          # and at the last look that counted
ro_over:    .skip MAXTHR            # 1: it was over the limit in that look
            .skip 4096-(.-ro_zero)  # whole pages, as the other z files

.section zcode,"ax",@progbits
ro_name:    .asciz "INFERASM_CPUS="
ro_fixed:   .asciz "fixed"
ro_follow:  .asciz "follow"
ro_e:       .asciz "inferasm: INFERASM_CPUS must be follow or fixed\n"
ro_dir:     .ascii "/proc/self/task/"
.equ ro_dir_n, . - ro_dir
ro_file:    .asciz "/schedstat"
.equ ro_file_n, . - ro_file

.balign 16
.globl roam_wake, roam_pin, roam_env, roam_spin

# From the loop of env_start over the environment, in the place of its last call of env_var:
# rsi = an entry of the environment, and what env_var takes.  Reads INFERASM_CPUS; every
# other entry goes on to env_var.  -> rax: as env_var.  Clobbers rax, rcx, rdx.
roam_env:
    push rdi
    lea rdi, [rip+ro_name]
    call env_after
    test rax, rax
    jz 3f
    push rsi
    mov rsi, rax
    mov ecx, 1
    lea rdi, [rip+ro_follow]
    call env_eq
    je 1f
    mov ecx, 2
    lea rdi, [rip+ro_fixed]
    call env_eq
    je 1f
    lea rsi, [rip+ro_e]
    jmp die
1:  mov [rip+ro_want], rcx
    pop rsi
    pop rdi
    xor eax, eax
    ret
3:  pop rdi
    jmp env_var

# From pin_self (thread.s), in the place of its jump to env_pin: notes the id of the calling
# thread, index rdi, and binds it.  Clobbers rax, rcx, rdx, rsi, rdi, r11.
roam_pin:
.ifndef MACOS
    push rdi
    call env_pin
    mov eax, SYS_gettid             # noted when it is bound: ro_set comes after that
    syscall
    pop rdi
    lea rcx, [rip+ro_tid]
    mov [rcx+rdi*4], eax
    ret
.else
    jmp env_pin
.endif

# From the worker (thread.s), when it begins to wait for a job -> ecx = how often it looks at
# the job word before it sleeps.  Clobbers nothing else.
roam_spin:
    mov ecx, SPIN
    cmp qword ptr [rip+ro_free], 0
    je 1f
    mov ecx, SPIN_FREE
1:  ret

# From pool_rows and pool_run (thread.s), in the place of their calls of wake, on the main
# thread: the job is set up.  Wakes the workers, and now and then looks at the threads while
# they work.  Clobbers all caller-saved registers but the vector registers.
roam_wake:
.ifdef MACOS
    jmp wake
.else
    call wake
    dec qword ptr [rip+ro_jobs]
    js 1f
    ret
1:  mov qword ptr [rip+ro_jobs], LOOK_JOBS-1
    cmp qword ptr [rip+ro_ready], 1
    je 2f
    ja 9f
    jmp ro_begin
2:  push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    call ro_now
    mov rcx, rax
    sub rcx, [rip+ro_t]
    cmp rcx, LOOK_NS
    jl 8f
    mov [rip+ro_t], rax
    call ro_read                    # -> rcx: the main thread's time
    mov rbx, rcx
    mov r12, rcx
    sub r12, [rip+ro_awake]         # r12 = its time since the last look that counted
    cmp r12, LOOK_MIN               # (signed: a file could not be read, rcx = 0)
    jl 8f
    mov [rip+ro_awake], rbx
    xor ebp, ebp                    # ebp = 1: a thread was over the limit now and in the last
    xor r13d, r13d                  # look, r13 = 1: the main thread is now
    xor ecx, ecx
    lea r8, [rip+ro_cur]
    lea r9, [rip+ro_old]
    lea r10, [rip+ro_over]
3:  mov rdx, [r8+rcx*8]
    mov rax, rdx
    sub rax, [r9+rcx*8]             # what it waited since the last look that counted
    mov [r9+rcx*8], rdx
    shl rax, 2                      # the limit: 1/4
    xor edx, edx
    cmp rax, r12
    seta dl
    movzx eax, byte ptr [r10+rcx]
    mov [r10+rcx], dl
    and eax, edx
    or ebp, eax
    test ecx, ecx
    cmovz r13d, edx
    inc ecx
    cmp rcx, [rip+pool_n]
    jb 3b
    cmp qword ptr [rip+ro_free], 0
    cmovne ebp, r13d                # (free: only the main thread counts, and one look)
    mov rcx, rbx
    sub rcx, [rip+ro_since]
    cmp qword ptr [rip+ro_free], 0
    jne 6f
    test ebp, ebp                   # bound
    jz 8f
    mov rax, [rip+ro_hold]          # how long did it go well?
    lea rdx, [rax+rax]
    cmp rcx, rdx
    mov rax, HOLD_MIN
    cmovb rax, rdx
    mov rdx, HOLD_MAX
    cmp rax, rdx
    cmova rax, rdx
    mov [rip+ro_hold], rax
    mov [rip+ro_since], rbx
    inc qword ptr [rip+ro_moves]
    mov edi, 1
    call ro_set
    jmp 8f
6:  test ebp, ebp                   # free
    jz 7f
    mov [rip+ro_since], rbx
    jmp 8f
7:  cmp rcx, [rip+ro_hold]
    jb 8f
    mov [rip+ro_since], rbx
    xor edi, edi
    call ro_set
8:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
9:  ret

# -> rax = the time in nanoseconds.  Clobbers rcx, rsi, rdi, r11.
ro_now:
    sub rsp, 24
    mov eax, SYS_clock_gettime
    mov edi, 1                      # CLOCK_MONOTONIC
    mov rsi, rsp
    syscall
    imul rax, [rsp], 1000000000
    add rax, [rsp+8]
    add rsp, 24
    ret

# The first look: does this run here, and the schedstat of every thread.  Sets ro_ready: 0 =
# a thread has not begun yet, the next look asks again.  Clobbers all caller-saved registers.
ro_begin:
    push rbx
    push rbp
    mov rax, [rip+ro_want]
    cmp rax, 2
    je 8f
    cmp qword ptr [rip+env_na], 0   # threads are not bound at all
    je 8f
    cmp rax, 1
    je 1f
    cmp qword ptr [rip+quota_cpus], 0   # a container or service with a part of the machine's time
    jne 1f
    cmp qword ptr [rip+env_nnode], 2
    jne 8f
1:  xor ebx, ebx
2:  lea rax, [rip+ro_tid]
    cmp dword ptr [rax+rbx*4], 0
    je 9f
    inc ebx
    cmp rbx, [rip+pool_n]
    jb 2b
    xor ebx, ebx
3:  sub rsp, 64
    mov rdi, rsp
    lea rsi, [rip+ro_dir]
    mov ecx, ro_dir_n
    rep movsb
    lea rax, [rip+ro_tid]
    mov eax, [rax+rbx*4]
    mov r8d, 10
    xor ecx, ecx
4:  xor edx, edx                    # the id in decimal, its last digit first
    div r8d
    add edx, '0'
    push rdx
    inc ecx
    test eax, eax
    jnz 4b
5:  pop rax
    stosb
    dec ecx
    jnz 5b
    lea rsi, [rip+ro_file]
    mov ecx, ro_file_n
    rep movsb
    mov eax, SYS_open
    mov rdi, rsp
    mov esi, 0x80000                # O_CLOEXEC
    xor edx, edx
    syscall
    add rsp, 64
    test rax, rax
    js 7f
    lea rcx, [rip+ro_fd]
    mov [rcx+rbx*4], eax
    inc ebx
    cmp rbx, [rip+pool_n]
    jb 3b
    call ro_read
    test rcx, rcx                   # not to be read, or this system does not count
    jz 7f
    mov [rip+ro_awake], rcx
    xor edx, edx
    lea rsi, [rip+ro_cur]
    lea rdi, [rip+ro_old]
5:  mov rax, [rsi+rdx*8]
    mov [rdi+rdx*8], rax
    inc edx
    cmp rdx, [rip+pool_n]
    jb 5b
    mov [rip+ro_since], rcx
    call ro_now
    mov [rip+ro_t], rax
    mov rax, HOLD_MIN / 2           # (the first time counts as one that went wrong)
    mov [rip+ro_hold], rax
    mov qword ptr [rip+ro_ready], 1
    jmp 9f
7:  test ebx, ebx                   # not to be had: those that were opened are closed
    jz 8f
    dec ebx
    lea rcx, [rip+ro_fd]
    mov edi, [rcx+rbx*4]
    mov eax, SYS_close
    syscall
    jmp 7b
8:  mov qword ptr [rip+ro_ready], 2
9:  pop rbp
    pop rbx
    ret

# What every thread has waited for a cpu since it began -> ro_cur; rcx = the time the main
# thread ran or waited (ns), 0 when a file could not be read.  Clobbers the other
# caller-saved registers.
ro_read:
    push rbx
    push r13
    sub rsp, 64
    xor ebx, ebx
1:  mov eax, SYS_pread
    lea rcx, [rip+ro_fd]
    mov edi, [rcx+rbx*4]
    mov rsi, rsp
    mov edx, 63
    xor r10d, r10d
    syscall
    test rax, rax
    jle 8f
    mov byte ptr [rsp+rax], 0
    mov rsi, rsp
    xor edx, edx                    # rdi = the first number, rdx = the second
    mov r8d, 2
2:  mov rdi, rdx
    xor edx, edx
3:  movzx ecx, byte ptr [rsi]
    inc rsi
    sub ecx, '0'
    cmp ecx, 9
    ja 4f
    imul rdx, rdx, 10
    add rdx, rcx
    jmp 3b
4:  dec r8d
    jnz 2b
    test ebx, ebx
    jnz 6f
    lea r13, [rdi+rdx]
6:  lea rax, [rip+ro_cur]
    mov [rax+rbx*8], rdx
    inc ebx
    cmp rbx, [rip+pool_n]
    jb 1b
7:  mov rcx, r13
    add rsp, 64
    pop r13
    pop rbx
    ret
8:  xor r13d, r13d
    jmp 7b

# edi = 1: every thread may run on all cpus of its group (its memory node), 0: each on its own cpu,
# the one env_pin gave it.  Clobbers all caller-saved registers.
ro_set:
    push rbx
    push rbp
    mov ebp, edi
    mov [rip+ro_free], rbp
    xor ebx, ebx
1:  lea rsi, [rip+env_cpu_a]        # as in env_pin: the cpus of the group, rcx of them,
    mov rcx, [rip+env_na]
    mov rax, rbx                    # and the place of the thread among them
    cmp qword ptr [rip+env_nb], 0
    je 2f
    cmp rbx, [rip+pool_half]
    jb 2f
    sub rax, [rip+pool_half]
    lea rsi, [rip+env_cpu_b]
    mov rcx, [rip+env_nb]
2:  sub rsp, MAXCPU/8
    xor edx, edx
    mov [rsp], rdx
    mov [rsp+8], rdx
    mov [rsp+16], rdx
    mov [rsp+24], rdx
    div rcx
    test ebp, ebp
    jnz 3f
    movzx eax, word ptr [rsi+rdx*2]
    bts [rsp], rax
    jmp 4f
3:  movzx eax, word ptr [rsi+rcx*2-2]
    bts [rsp], rax
    dec rcx
    jnz 3b
4:  mov eax, SYS_setaffinity        # (a refusal leaves the thread where it is)
    lea rcx, [rip+ro_tid]
    mov edi, [rcx+rbx*4]
    mov esi, MAXCPU/8
    mov rdx, rsp
    syscall
    add rsp, MAXCPU/8
    lea rax, [rip+ro_over]          # what it was elsewhere does not count here
    mov byte ptr [rax+rbx], 0
    inc ebx
    cmp rbx, [rip+pool_n]
    jb 1b
    pop rbp
    pop rbx
    ret
.endif
