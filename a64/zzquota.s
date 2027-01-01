# AArch64.  Written by tools/a64/port.py from src/zzquota.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# No more threads than the control group has time for (D187).
#
# A container (docker run --cpus=4) or a service (CPUQuota=400%) may be given the time of some
# cpus and see all of them.  The system then deals the time out in periods, 100 ms as a rule: 24
# threads use up that of four cpus in a sixth of the period and stand still for the rest of it, and
# since the time is dealt out to each cpu in slices, some stand still earlier, with rows of a
# matrix all others wait for, looking at a word and using up what is left.  Measured on two Xeon
# E5-2697 v2 with four cpus' time: 24 threads take about three times as long as four.
#
# So the default of -t is at most that time in cpus, rounded up: the least that the group of the
# program and the groups around it allow.  Who gives -t has it as given.
# A program with a quota is seldom alone on the machine, and the next container has its threads on
# the same first cpus: zzroam.s then lets the threads leave their cpus on a machine of any kind.
#
# Only version 2 of the control groups is read (cpu.max), as zzlock.s does for the memory.
.include "defs.inc"

.section zvars,"aw",@nobits
.balign 8
.globl quota_cpus
quota_cpus:
    .skip 8                         // the cpus' time that the group has, rounded up; 0: no limit, or not below
quota_was:
    .skip 8                         // the threads without it
    .skip 4096-(.-quota_cpus)       // whole pages, as the other z files

.section zcode,"ax",@progbits
qt_max:
    .asciz "/cpu.max"               // "<time> <period>" in microseconds, or "max <period>"
    .skip 21-(.-qt_max)             // (lk_name takes so many bytes)
qt_1:
    .asciz "\nquota:     "
qt_2:
    .asciz " of "
qt_3:
    .asciz ": what the control group has time for"

.globl env_quota, quota_report

# From env_topo (zenv.s), its last step: r14 = threads -> r14 = no more than there is time for.
# Clobbers the caller-saved registers, r12 and r13.
.balign 4
env_quota:
    PUSH x30
    PUSH rbx
    mov rbx, r14
    bl lk_find
    b.lo 4f
1:  LA rsi, qt_max
    bl lk_name
    bl wk_read
    LA rdi, wk_buf
    bl wk_num                       // ("max", or no such file, as in the root: 0)
    cbz rax, 3f
    mov rsi, rax
    add rdi, rdi, #1
    bl wk_num
    cbz rax, 3f
    mov rcx, rax
    add rax, rsi, rcx
    sub rax, rax, #1
    mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    cmp rax, rbx
    csel rbx, rax, rbx, lo
3:  bl lk_up
    b.hs 1b
4:  cmp rbx, r14
    b.eq 5f
    adrp t0, quota_was
    str r14, [t0, :lo12:quota_was]
    adrp t0, quota_cpus
    str rbx, [t0, :lo12:quota_cpus]
    mov r14, rbx
5:  POP rbx
    POP x30
    ret

# From env_report (zenv.s), behind the number of threads: a line of its own, if there is a quota.
# Clobbers the caller-saved registers.
quota_report:
    PUSH x30
    adrp t1, quota_cpus
    ldr t0, [t1, :lo12:quota_cpus]
    cbnz t0, 1f
    POP x30
    ret
1:  LA rsi, qt_1
    bl out_cstr
    adrp t0, quota_cpus
    ldr rax, [t0, :lo12:quota_cpus]
    bl out_u64
    LA rsi, qt_2
    bl out_cstr
    adrp t0, quota_was
    ldr rax, [t0, :lo12:quota_was]
    bl out_u64
    LA rsi, qt_3
    POP x30
    b out_cstr
