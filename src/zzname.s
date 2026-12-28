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
nm_env:     .asciz "INFERASM_"
nm_gain:    .ascii "inferasm.gain.cal"
nm_gain0:   .ascii "q4asm.gain.cal"
nm_hp:      .asciz "inferasm: the model file has "

.balign 16
.globl env_var, nm_gainkey, nm_hphead

# From the loop of env_start (zenv.s) over the environment, in the place of its calls of
# env_after: rdi = "Q4ASM_<NAME>=", rsi = an entry of the environment, r15 = the stack as
# the program got it, rbx = the number of its arguments.  -> rax = the value, behind the
# "=", when the entry is INFERASM_<NAME>=..., or when it is Q4ASM_<NAME>=... and no entry
# of the environment is INFERASM_<NAME>=...: the name of now counts where both are set,
# wherever they stand.  Else rax = 0.  Clobbers rcx and rdx; keeps every other register,
# rsi and rdi among them.
env_var:
    push rsi
    push rdi
    lea rdi, [rip+nm_env]
    call env_after                  # rax = behind "INFERASM_", or 0
    test rax, rax
    jz 1f
    mov rsi, rax
    mov rdi, [rsp]
    add rdi, 6                      # "<NAME>=", behind "Q4ASM_"
    call env_after
    jmp 9f
1:  mov rsi, [rsp+8]
    mov rdi, [rsp]
    call env_after                  # the name of before
    test rax, rax
    jz 9f
    push rax
    push r8
    lea r8, [r15+rbx*8+16]          # the environment, as env_start finds it
2:  mov rsi, [r8]
    test rsi, rsi
    jz 3f                           # no entry has the name of now: this one counts
    add r8, 8
    lea rdi, [rip+nm_env]
    call env_after
    test rax, rax
    jz 2b
    mov rsi, rax
    mov rdi, [rsp+16]
    add rdi, 6
    call env_after
    test rax, rax
    jz 2b
    pop r8                          # one has: the entry with the old name is passed over
    pop rax
    xor eax, eax
    jmp 9f
3:  pop r8
    pop rax
9:  pop rdi
    pop rsi
    ret

# From mtp_merge (main.s), in the place of its comparison with the one name: rax = an
# entry of the metadata table.  -> the zero flag: its key is inferasm.gain.cal or
# q4asm.gain.cal.  Clobbers rcx, rdi; keeps rax and rsi.
nm_gainkey:
    push rsi
    mov rdi, [rax+K_KEY]
    mov rcx, [rax+K_KLEN]
    lea rsi, [rip+nm_gain]
    cmp rcx, 17
    je 1f
    lea rsi, [rip+nm_gain0]
    cmp rcx, 14
    jne 2f
1:  repe cmpsb
2:  pop rsi
    ret

# From hp_check (zhparam.s), in the place of its SAY hp_head: appends the head of a
# message at rdi.  -> rdi = at the 0 it wrote, rsi = behind the 0 of the text.  Clobbers
# al (hp_say, whose place it has, clobbers all of rax; no caller reads it).
nm_hphead:
    lea rsi, [rip+nm_hp]
    jmp hp_cat
