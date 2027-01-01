# AArch64.  Written by tools/a64/port.py from src/zzquota.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# No more threads than the control group has time for (D187), and no more memory than it may have
# (D188).
#
# The time.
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
#
# The memory.  In a container (docker run --memory=16g) or a service (MemoryMax=16G) the system still
# tells the memory of the machine.  Going by that, the program copied every matrix into private
# memory, and past memory.max, without swap, the system ends a program without a word; no call fails
# before.  So
# env_ram is at most the least memory.max or memory.high of the group and of those around it.  The
# matrices that are read from the mapped file count there too, but those the system can take back.
#
# Only version 2 of the control groups is read, as in zzlock.s.
.include "defs.inc"

.section zvars,"aw",@nobits
.balign 8
.globl quota_cpus
quota_cpus:
    .skip 8                         // the cpus' time that the group has, rounded up; 0: no limit, or not below
quota_was:
    .skip 8                         // the threads without it
limit_was:
    .skip 8                         // the memory of the machine, where the group may have less; else 0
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
qt_4:
    .asciz "\nlimit:     "
qt_5:
    .asciz " MiB: what the control group may have"

.globl env_quota, quota_report, env_limit, limit_report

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

# From env_start (zenv.s), when env_ram is known: no more than every group allows.
# Clobbers the caller-saved registers.
env_limit:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    adrp t0, env_ram
    ldr rbx, [t0, :lo12:env_ram]
    bl lk_find
    b.lo 2f
1:  LA rsi, lk_max
    bl 4f
    LA rsi, lk_high
    bl 4f
    bl lk_up
    b.hs 1b
2:  adrp t1, env_ram
    ldr t0, [t1, :lo12:env_ram]
    cmp rbx, t0
    b.eq 3f
    LA t0, env_ram
    swpal rbx, rbx, [t0]
    adrp t0, limit_was
    str rbx, [t0, :lo12:limit_was]
3:  POP r13
    POP r12
    POP rbx
    POP x30
    ret
4:  PUSH x30
    bl lk_number                    // ("max", or no such file: 0, and that less 1 is no limit)
    sub rax, rax, #1
    cmp rax, rbx
    b.hs 5f
    add rbx, rax, #1
5:  POP x30
    ret

# From env_report (zenv.s), behind the memory: a line of its own, if the group may have less.
# Clobbers the caller-saved registers.
limit_report:
    PUSH x30
    adrp t1, limit_was
    ldr t0, [t1, :lo12:limit_was]
    cbnz t0, 1f
    POP x30
    ret
1:  LA rsi, qt_4
    bl out_cstr
    adrp t0, env_ram
    ldr rax, [t0, :lo12:env_ram]
    lsr rax, rax, #20
    bl out_u64
    LA rsi, qt_2
    bl out_cstr
    adrp t0, limit_was
    ldr rax, [t0, :lo12:limit_was]
    lsr rax, rax, #20
    bl out_u64
    LA rsi, qt_5
    POP x30
    b out_cstr
