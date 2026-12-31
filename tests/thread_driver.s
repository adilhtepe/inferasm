# The part of T-THREAD in assembly (tests/thread_check.py links it with build/thread.o into a program of its own): it gives
# the thread pool jobs of every kind in an order made at random and looks at what was done.  Not a part of the engine.
#
#   Standard input: threads, seed, jobs, how often a worker looks before it sleeps (64 bits each).
#   Standard output: what was wrong first, as a line, and status 1; or, for each of 64 threads, how many calls of the row jobs
#   it made, then for each how many of pool_pair (64 bits each), and status 0.
#
# A job is one of
#   - pool_rows with 0 to ROWS - 1 rows on each node and chunks of 0 (fixed shares; with two threads or more), 1, 7, 64 or with bit 32 set; now
#     and then with side_fn and mw_ptr, mw2_ptr, and one part that takes a millisecond: every row once, none behind the last,
#     the node right, side_fn once;
#   - pool_run: every index once;
#   - pool_pair with 0 to 7 calls of a routine that leaves no register as it was: every index once.
# After each the registers that a call keeps are looked at.  Between some, warm_list gets a target for the idle threads, and
# between others the main thread sleeps, so that the workers do.
.intel_syntax noprefix
.include "defs.inc"
.equ ROWS, 1500
.equ BUF, 1 << 21
.globl _start, alloc, die, prof, roam_pin, roam_spin, roam_wake

.section .rodata
s_row:  .asciz "a row was not computed exactly once\n"
s_past: .asciz "a row behind the last was computed\n"
s_run:  .asciz "a thread did not run a job exactly once\n"
s_pair: .asciz "pool_pair did not make every call exactly once\n"
s_side: .asciz "side_fn was not called exactly once\n"
s_regs: .asciz "a register was not kept\n"
s_who:  .asciz "a thread that is not of the pool\n"
s_in:   .asciz "no input\n"
.balign 8
chunks: .quad 0, 0, 1, 7, 64, (1 << 32) | 5, (1 << 32) | 64, 0

.bss
.balign 64
prof:   .skip 1024                  # (thread.o counts cycles there)
input:
threads: .skip 8
state:  .skip 8                     # of the numbers at random
jobs:   .skip 8
looks:  .skip 8
rows0:  .skip 8                     # the job at hand: rows of node 0, and of node 1
rows1:  .skip 8
calls:  .skip 8                     # indices of pool_pair
late:   .skip 8                     # 1: the first part of the job takes a millisecond
sided:  .skip 8                     # calls of side_fn
tids:   .skip 64*8                  # per thread its id
made:   .skip 64*8                  # and the calls of row jobs it made
paired: .skip 64*8                  # and of pool_pair (right behind: both go out together)
count:  .skip 2*(ROWS+64)           # a byte a row
.balign 8
seen:   .skip 64*8
.balign 64
buffer: .skip BUF

.text
# A number at random -> rax.  Clobbers rcx.
random:
    mov rax, [rip+state]
    mov rcx, rax
    shl rcx, 13
    xor rax, rcx
    mov rcx, rax
    shr rcx, 7
    xor rax, rcx
    mov rcx, rax
    shl rcx, 17
    xor rax, rcx
    mov [rip+state], rax
    shr rax, 11
    ret
# A number below rdi -> rax.  Clobbers rcx, rdx.
below:
    call random
    xor edx, edx
    div rdi
    mov rax, rdx
    ret
# rdi nanoseconds of sleep.  Clobbers rax, rcx, rsi, rdi, r11.
sleep:
    push rdi
    push 0
    mov rdi, rsp
    xor esi, esi
    mov eax, 35                     # nanosleep
    syscall
    add rsp, 16
    ret

# What thread.o asks of others.  alloc: rdi bytes -> rax.
alloc:
    mov rsi, rdi
    xor edi, edi
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    mov eax, 9
    syscall
    ret
die:                                # rsi = the line
    mov rdx, rsi
1:  inc rdx
    cmp byte ptr [rdx], 0
    jne 1b
    sub rdx, rsi
    mov edi, 1
    mov eax, 1
    syscall
    mov edi, 1
    mov eax, 231
    syscall
roam_pin:                           # rdi = the index of the calling thread
    mov eax, 186                    # gettid
    syscall
    lea rcx, [rip+tids]
    mov [rcx+rdi*8], rax
    ret
roam_spin:
    mov ecx, [rip+looks]
    ret
roam_wake:
    jmp wake

# The calling thread's index -> rax.  Clobbers rcx, r11.
who:
    mov eax, 186
    syscall
    lea r11, [rip+tids]
    xor ecx, ecx
1:  cmp [r11+rcx*8], rax
    je 2f
    inc ecx
    cmp ecx, 64
    jb 1b
    lea rsi, [rip+s_who]
    jmp die
2:  mov rax, rcx
    ret

row_fn:                             # rdi = node, rsi = first row, rdx = end row
    push rdi
    push rsi
    push rdx
    call who
    lea rcx, [rip+made]
    lock inc qword ptr [rcx+rax*8]
    xor eax, eax
    xchg [rip+late], rax
    test rax, rax
    jz 1f
    mov edi, 1000000
    call sleep
1:  pop rdx
    pop rsi
    pop rdi
    lea r8, [rip+count]
    test edi, edi
    jz 2f
    add r8, ROWS+64
2:  cmp rsi, rdx
    jae 4f
    lock inc byte ptr [r8+rsi]
    mov ecx, 100                    # (long enough for others to take part)
3:  dec ecx
    jnz 3b
    inc rsi
    jmp 2b
4:  jmp spoil
run_fn:                             # rdi = index
    lea rax, [rip+seen]
    lock inc qword ptr [rax+rdi*8]
    jmp spoil
pair_fn:
    lea rax, [rip+seen]
    lock inc qword ptr [rax+rdi*8]
    call who
    lea rcx, [rip+paired]
    lock inc qword ptr [rcx+rax*8]
    mov ecx, 200                    # (long enough for a helper to come)
1:  dec ecx
    jnz 1b
    mov rbx, -1
    mov rbp, -2
    mov r12, -3
    mov r13, -4
    mov r14, -5
    mov r15, -6
    jmp spoil
side:
    lock inc qword ptr [rip+sided]
spoil:                              # what a call may change is changed
    mov rax, -7
    mov rcx, -8
    mov rdx, -9
    mov rsi, -10
    mov rdi, -11
    mov r8, -12
    mov r9, -13
    mov r10, -14
    mov r11, -15
    ret

_start:
    lea rsi, [rip+input]
    mov edx, 32
    xor edi, edi
    xor eax, eax
    syscall
    cmp rax, 32
    lea rsi, [rip+s_in]
    jne die
    mov rdi, [rip+threads]
    call pool_init
.Ljob:
    cmp qword ptr [rip+jobs], 0
    je .Lend
    dec qword ptr [rip+jobs]
    mov edi, 64                     # now and then the workers go to sleep
    call below
    test rax, rax
    jnz 1f
    mov edi, 3000000
    call sleep
1:  mov edi, 4                      # a target for those without work
    call below
    test rax, rax
    jnz 3f
    call warm
3:  mov rbx, 0x1111
    mov rbp, 0x2222
    mov r12, 0x3333
    mov r13, 0x4444
    mov r14, 0x5555
    mov r15, 0x6666
    mov edi, 8
    call below
    cmp eax, 2
    jb .Lpair
    je .Lrun
    mov edi, ROWS
    call below
    mov [rip+rows0], rax
    mov edi, ROWS
    call below
    mov [rip+rows1], rax
    mov edi, 8
    call below
    cmp eax, 1                      # (one in eight each: no row on a node, few rows)
    ja 5f
    lea rcx, [rip+rows0]
    mov qword ptr [rcx+rax*8], 0
5:  cmp eax, 2
    jne 6f
    and qword ptr [rip+rows0], 7
    and qword ptr [rip+rows1], 7
6:  mov edi, 16
    call below
    test rax, rax
    setz al
    movzx eax, al
    mov [rip+late], rax
    mov edi, 4
    call below
    mov qword ptr [rip+sided], 1
    test rax, rax
    jnz 7f
    mov qword ptr [rip+sided], 0
    lea rax, [rip+side]
    mov [rip+side_fn], rax
    lea rax, [rip+buffer]
    mov [rip+mw_ptr], rax
    mov qword ptr [rip+mw_len], 4000
    mov [rip+mw2_ptr], rax
    mov qword ptr [rip+mw2_len], 128
7:  mov edi, 8
    call below
    lea rcx, [rip+chunks]
    mov rcx, [rcx+rax*8]
    cmp qword ptr [rip+threads], 2  # (fixed shares need a thread on either node)
    adc rcx, 0
    lea rdi, [rip+row_fn]
    mov rsi, [rip+rows0]
    mov rdx, [rip+rows1]
    call pool_rows
    call kept
    cmp qword ptr [rip+sided], 1
    lea rsi, [rip+s_side]
    jne die
    lea rdi, [rip+count]
    mov rdx, [rip+rows0]
    call counted
    lea rdi, [rip+count+ROWS+64]
    mov rdx, [rip+rows1]
    call counted
    jmp .Ljob
.Lrun:
    lea rdi, [rip+run_fn]
    call pool_run
    call kept
    mov rdx, [rip+threads]
    lea rsi, [rip+s_run]
    call each
    jmp .Ljob
.Lpair:
    mov edi, 8
    call below
    mov [rip+calls], rax
    mov rsi, rax
    lea rdi, [rip+pair_fn]
    call pool_pair
    call kept
    mov rdx, [rip+calls]
    lea rsi, [rip+s_pair]
    call each
    jmp .Ljob
.Lend:
    lea rsi, [rip+made]
    mov edx, 2*64*8
    mov edi, 1
    mov eax, 1
    syscall
    xor edi, edi
    mov eax, 231
    syscall

# The registers a call keeps.
kept:
    lea rsi, [rip+s_regs]
    cmp rbx, 0x1111
    jne die
    cmp rbp, 0x2222
    jne die
    cmp r12, 0x3333
    jne die
    cmp r13, 0x4444
    jne die
    cmp r14, 0x5555
    jne die
    cmp r15, 0x6666
    jne die
    ret
# The rdx rows at rdi: once each, and nothing behind them; then 0 again.
counted:
    xor ecx, ecx
1:  cmp rcx, rdx
    lea rsi, [rip+s_past]
    mov al, 0
    jae 2f
    lea rsi, [rip+s_row]
    mov al, 1
2:  cmp [rdi+rcx], al
    jne die
    mov byte ptr [rdi+rcx], 0
    inc rcx
    cmp rcx, ROWS+64
    jb 1b
    ret
# seen: 1 for each of the first rdx, 0 behind them (else the line rsi); then 0 again.
each:
    lea rdi, [rip+seen]
    xor ecx, ecx
1:  xor eax, eax
    cmp rcx, rdx
    adc eax, 0
    cmp [rdi+rcx*8], rax
    jne die
    mov qword ptr [rdi+rcx*8], 0
    inc ecx
    cmp ecx, 64
    jb 1b
    ret
# A target for the idle threads: one tensor, up to 16 regions taken whole, or up to 16 in fixed shares.
warm:
    push rbx
    push r12
    mov edi, 16
    call below
    mov rbx, rax
    lea r12, [rip+warm_list]
1:  mov rax, rbx                    # entries 0 .. rbx: starts and bytes at random in the buffer
    shl rax, 5
    lea rsi, [r12+rax]
    mov edi, BUF/2
    call below
    lea rcx, [rip+buffer]
    add rax, rcx
    mov [rsi], rax
    mov [rsi+8], rax
    mov edi, BUF/2
    call below
    mov [rsi+16], rax
    mov edi, 2000
    call below
    mov [rsi+24], rax
    dec rbx
    jns 1b
    mov edi, 3
    call below
    mov ebx, eax
    mov edi, 17
    call below
    cmp ebx, 1
    jb 2f                           # 0: one tensor
    je 3f
    or eax, 256
    jmp 3f
2:  xor eax, eax
3:  mov [rip+warm_cnt], rax
    inc qword ptr [rip+warm_seq]
    pop r12
    pop rbx
    ret
