# The first process of a container ends when it is told to (D189).
#
# Linux gives the first process of a PID namespace no signal it has no handler for, except from
# outside SIGKILL and SIGSTOP.  In a container that is this program: `docker stop` sends SIGTERM and waits 10
# seconds before it kills, and Ctrl-C does nothing.  The server of a language model has a handler
# for both (http.s), from the moment it listens; the loading before it, the server of an embedding
# model and every other command had none.
#
# So where the process is number 1, SIGTERM, SIGINT and SIGHUP get a handler that ends it, with the
# status a shell gives for the signal.  Any other process keeps what it was started with: to end by
# the signal itself says more.  Not in the macOS builds.
.include "defs.inc"
.ifndef MACOS

.section zcode,"ax",@progbits
.globl init_signals

# From env_start (zenv.s), before all else: a signal that comes earlier is lost, not kept.  Clobbers the caller-saved registers.
init_signals:
    mov eax, 39                     # getpid
    syscall
    cmp eax, 1
    jne 1f
    mov edi, 15
    call 2f
    mov edi, 2
    call 2f
    mov edi, 1
    call 2f
1:  ret
2:  sub rsp, 32                     # rdi = the signal
    mov eax, 13                     # rt_sigaction: what it has now
    xor esi, esi
    mov rdx, rsp
    mov r10d, 8
    syscall
    cmp qword ptr [rsp], 0          # (1, ignored: who started it wants that; the rest is 0)
    jne 3f
    lea rax, [rip+init_end]
    mov [rsp], rax
    mov qword ptr [rsp+8], 0x04000000   # SA_RESTORER, without which x86-64 has no handler (it does not return)
    mov eax, 13
    mov rsi, rsp
    xor edx, edx
    mov r10d, 8
    syscall
3:  add rsp, 32
    ret

# The handler: edi = the signal.
init_end:
    add edi, 128
    mov eax, 231                    # exit_group
    syscall
.endif
