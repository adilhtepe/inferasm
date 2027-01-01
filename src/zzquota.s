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
.ifndef MACOS

.section zvars,"aw",@nobits
.balign 8
.globl quota_cpus
quota_cpus: .skip 8                 # the cpus' time that the group has, rounded up; 0: no limit, or not below
quota_was:  .skip 8                 # the threads without it
            .skip 4096-(.-quota_cpus)   # whole pages, as the other z files

.section zcode,"ax",@progbits
qt_max:     .asciz "/cpu.max"       # "<time> <period>" in microseconds, or "max <period>"
            .skip 21-(.-qt_max)     # (lk_name takes so many bytes)
qt_1:       .asciz "\nquota:     "
qt_2:       .asciz " of "
qt_3:       .asciz ": what the control group has time for"

.balign 16
.globl env_quota, quota_report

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
.endif
