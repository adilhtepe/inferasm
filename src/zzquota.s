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
.ifndef MACOS

.section zvars,"aw",@nobits
.balign 8
.globl quota_cpus
quota_cpus: .skip 8                 # the cpus' time that the group has, rounded up; 0: no limit, or not below
quota_was:  .skip 8                 # the threads without it
limit_was:  .skip 8                 # the memory of the machine, where the group may have less; else 0
            .skip 4096-(.-quota_cpus)   # whole pages, as the other z files

.section zcode,"ax",@progbits
qt_max:     .asciz "/cpu.max"       # "<time> <period>" in microseconds, or "max <period>"
            .skip 21-(.-qt_max)     # (lk_name takes so many bytes)
qt_1:       .asciz "\nquota:     "
qt_2:       .asciz " of "
qt_3:       .asciz ": what the control group has time for"
qt_4:       .asciz "\nlimit:     "
qt_5:       .asciz " MiB: what the control group may have"

.balign 16
.globl env_quota, quota_report, env_limit, limit_report

# From env_topo (zenv.s), its last step: r14 = threads -> r14 = no more than there is time for.
# Clobbers the caller-saved registers, r12 and r13.
env_quota:
    push rbx
    mov rbx, r14
    call lk_find
    jc 4f
1:  lea rsi, [rip+qt_max]
    call lk_name
    call wk_read
    lea rdi, [rip+wk_buf]
    call wk_num                     # ("max", or no such file, as in the root: 0)
    test rax, rax
    jz 3f
    mov rsi, rax
    inc rdi
    call wk_num
    test rax, rax
    jz 3f
    mov rcx, rax
    lea rax, [rsi+rcx-1]
    xor edx, edx
    div rcx
    cmp rax, rbx
    cmovb rbx, rax
3:  call lk_up
    jnc 1b
4:  cmp rbx, r14
    je 5f
    mov [rip+quota_was], r14
    mov [rip+quota_cpus], rbx
    mov r14, rbx
5:  pop rbx
    ret

# From env_report (zenv.s), behind the number of threads: a line of its own, if there is a quota.
# Clobbers the caller-saved registers.
quota_report:
    cmp qword ptr [rip+quota_cpus], 0
    jne 1f
    ret
1:  lea rsi, [rip+qt_1]
    call out_cstr
    mov rax, [rip+quota_cpus]
    call out_u64
    lea rsi, [rip+qt_2]
    call out_cstr
    mov rax, [rip+quota_was]
    call out_u64
    lea rsi, [rip+qt_3]
    jmp out_cstr

# From env_start (zenv.s), when env_ram is known: no more than every group allows.
# Clobbers the caller-saved registers.
env_limit:
    push rbx
    push r12
    push r13
    mov rbx, [rip+env_ram]
    call lk_find
    jc 2f
1:  lea rsi, [rip+lk_max]
    call 4f
    lea rsi, [rip+lk_high]
    call 4f
    call lk_up
    jnc 1b
2:  cmp rbx, [rip+env_ram]
    je 3f
    xchg rbx, [rip+env_ram]
    mov [rip+limit_was], rbx
3:  pop r13
    pop r12
    pop rbx
    ret
4:  call lk_number                  # ("max", or no such file: 0, and that less 1 is no limit)
    dec rax
    cmp rax, rbx
    jae 5f
    lea rbx, [rax+1]
5:  ret

# From env_report (zenv.s), behind the memory: a line of its own, if the group may have less.
# Clobbers the caller-saved registers.
limit_report:
    cmp qword ptr [rip+limit_was], 0
    jne 1f
    ret
1:  lea rsi, [rip+qt_4]
    call out_cstr
    mov rax, [rip+env_ram]
    shr rax, 20
    call out_u64
    lea rsi, [rip+qt_2]
    call out_cstr
    mov rax, [rip+limit_was]
    shr rax, 20
    call out_u64
    lea rsi, [rip+qt_5]
    jmp out_cstr
.endif
