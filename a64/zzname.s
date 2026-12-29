# AArch64.  Written by tools/a64/port.py from src/zzname.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The two names of the program.  It is inferasm since D107 and was q4asm before, and what
# a user or a file gives it by name is taken under both: the three variables of the
# environment (env_var: INFERASM_ISA, INFERASM_MEM, INFERASM_TEST; Q4ASM_ISA, Q4ASM_MEM,
# Q4ASM_TEST), and the key of a draft block's file that brings the table of -s gain
# (nm_gainkey: inferasm.gain.cal; q4asm.gain.cal).  A third routine, nm_hphead, writes the
# head of the messages of zhparam.s, which names the program and could not grow where it lay.
#
# Linked behind the files that were measured (the z files behind it in the alphabet follow), all of it in the section zcode, behind the code of every
# other file (docs/agent-engineering.md, Code placement): nothing moves.  zenv.s, main.s and
# zhparam.s reach it through instructions that replace instructions of the same length.
.include "defs.inc"

.section zcode,"ax",@progbits
nm_env:
    .asciz "INFERASM_"
nm_gain:
    .ascii "inferasm.gain.cal"
nm_gain0:
    .ascii "q4asm.gain.cal"
nm_hp:
    .asciz "inferasm: the model file has "

.globl env_var, nm_gainkey, nm_hphead

# From the loop of env_start (zenv.s) over the environment, in the place of its calls of
# env_after: rdi = "Q4ASM_<NAME>=", rsi = an entry of the environment, r15 = the stack as
# the program got it, rbx = the number of its arguments.  -> rax = the value, behind the
# "=", when the entry is INFERASM_<NAME>=..., or when it is Q4ASM_<NAME>=... and no entry
# of the environment is INFERASM_<NAME>=...: the name of now counts where both are set,
# wherever they stand.  Else rax = 0.  Clobbers rcx and rdx; keeps every other register,
# rsi and rdi among them.
.balign 4
env_var:
    PUSH x30
    PUSH rsi
    PUSH rdi
    LA rdi, nm_env
    bl env_after                    // rax = behind "INFERASM_", or 0
    cbz rax, 1f
    mov rsi, rax
    ldr rdi, [sp]
    add rdi, rdi, #6                // "<NAME>=", behind "Q4ASM_"
    bl env_after
    b 9f
1:  ldr rsi, [sp, #16]
    ldr rdi, [sp]
    bl env_after                    // the name of before
    cbz rax, 9f
    PUSH rax
    PUSH r8
    add r8, r15, rbx, lsl #3        // the environment, as env_start finds it
    add r8, r8, #16
2:  ldr rsi, [r8]
    cbz rsi, 3f                     // no entry has the name of now: this one counts
    add r8, r8, #8
    LA rdi, nm_env
    bl env_after
    cbz rax, 2b
    mov rsi, rax
    ldr rdi, [sp, #32]
    add rdi, rdi, #6
    bl env_after
    cbz rax, 2b
    POP r8                          // one has: the entry with the old name is passed over
    POP rax
    mov eax, #0
    b 9f
3:  POP r8
    POP rax
9:  POP rdi
    POP rsi
    POP x30
    ret

# From mtp_merge (main.s), in the place of its comparison with the one name: rax = an
# entry of the metadata table.  -> the zero flag: its key is inferasm.gain.cal or
# q4asm.gain.cal.  Clobbers rcx, rdi; keeps rax and rsi.
nm_gainkey:
    PUSH rsi
    ldr rdi, [rax]
    ldr rcx, [rax, #K_KLEN]
    LA rsi, nm_gain
    cmp rcx, #17
    b.eq 1f
    LA rsi, nm_gain0
    cmp rcx, #14
    b.ne 2f
1:  REPE_CMPSB
2:  POP rsi
    ret

# From hp_check (zhparam.s), in the place of its SAY hp_head: appends the head of a
# message at rdi.  -> rdi = at the 0 it wrote, rsi = behind the 0 of the text.  Clobbers
# al (hp_say, whose place it has, clobbers all of rax; no caller reads it).
nm_hphead:
    LA rsi, nm_hp
    b hp_cat
