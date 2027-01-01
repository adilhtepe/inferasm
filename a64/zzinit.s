# AArch64.  Written by tools/a64/port.py from src/zzinit.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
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

.section zcode,"ax",@progbits
.globl init_signals

# From env_start (zenv.s), before all else: a signal that comes earlier is lost, not kept.  Clobbers the caller-saved registers.
init_signals:
    PUSH x30
    mov eax, #39                    // getpid
    SYSCALL SYS_getpid
    cmp eax, #1
    b.ne 1f
    mov edi, #15
    bl 2f
    mov edi, #2
    bl 2f
    mov edi, #1
    bl 2f
1:  POP x30
    ret
2:  sub sp, sp, #32                 // rdi = the signal
    mov esi, #0
    mov rdx, sp
    mov r10d, #8
    SYSCALL SYS_rt_sigaction
    ldr t0, [sp]                    // (1, ignored: who started it wants that; the rest is 0)
    cbnz t0, 3f
    LA rax, init_end
    str rax, [sp]
    mov t0, #0x04000000             // SA_RESTORER, without which x86-64 has no handler (it does not return)
    str t0, [sp, #8]
    mov rsi, sp
    mov edx, #0
    mov r10d, #8
    SYSCALL SYS_rt_sigaction
3:  add sp, sp, #32
    ret

# The handler: edi = the signal.
init_end:
    add edi, edi, #128
    SYSCALL SYS_exit
