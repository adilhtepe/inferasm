# AArch64.  Written by tools/a64/port.py from src/znum.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The numbers among the words of a command: whole numbers only.
#
# The commands read them with parse_u64 (util.s), which stops at the first character that
# is no digit and lets a number wrap: "gen 1x" ran as "gen 1", "dequant t -1" gave nothing.
# Here every such word is looked at once, before a file is opened, by the rule of the
# options (opt_num in main.s); the commands then read it as before.  The port of `serve`
# has a check and a message of its own.
#
# Linked behind the kernels (docs/agent-engineering.md, Code placement).
.include "defs.inc"

.equ NUM_IDS, 255                   // token ids with commas between them, each below 2^32

.text
# An entry: the command, then for each of its numbers the place of the word on the line
# (argv; 1 is the command) and its lowest value or NUM_IDS, then 0.
num_tab:
    .asciz "gen"
    .byte 2, 0, 0
    .asciz "gen2"
    .byte 2, 0, 0
    .asciz "gen2s"
    .byte 2, 0, 0
    .asciz "gen4"
    .byte 2, 0, 0
    .asciz "gen4s"
    .byte 2, 0, 0
    .asciz "fwd"
    .byte 3, NUM_IDS, 0
    .asciz "fwd-route"
    .byte 3, NUM_IDS, 0
    .asciz "dequant"
    .byte 3, 0, 0
    .asciz "bench-mv"
    .byte 3, 1, 0                   // (its loop counts down to 0 from the number of rounds)
    .asciz "test-lookup"
    .byte 3, 0, 0
    .asciz "test-linear-at"
    .byte 3, 0, 4, 1, 0
    .byte 0

.globl cmd_nums

# From _start (main.s), before the commands are told apart: rbp = argv less the options, rbx
# = its words, r13d = the options read, a bit each.  -> the carry flag: a number of the command is not one the command takes
# (the usage text follows).  A word that is missing is not looked at: the commands count
# their words.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
.balign 4
cmd_nums:
    PUSH x30
    adrp t0, dn_opts                // (zzdense.s asks whether there was a -b)
    str r13d, [t0, :lo12:dn_opts]
    PUSH r12
    LA r12, num_tab
1:  ldrb t0w, [r12]
    cbz t0w, 8f                     // a command without numbers
    ldr rsi, [rbp, #8]
    mov rdi, r12
    bl str_eq
    cset t0w, eq
    bfi rdx, t0, #0, #8
2:  add r12, r12, #1                // to its numbers
    ldrb t0w, [r12, #-1]
    cbnz t0w, 2b
    uxtb t0w, edx
    cbnz t0w, 4f
3:  ldrb t0w, [r12]                 // to the next entry
    cmp t0w, #0
    add r12, r12, #1
    b.eq 1b
    add r12, r12, #1
    b 3b
4:  ldrb ecx, [r12]
    cbz ecx, 8f
    cmp rcx, rbx
    b.hs 8f
    ldr rsi, [rbp, rcx, lsl #3]
    ldrb r8d, [r12, #1]
    add r12, r12, #2
    cmp r8d, #NUM_IDS
    b.eq 5f
    bl opt_num
    b.lo 9f
    cmp rax, r8
    b.lo 9f
    b 4b
5:  mov eax, #0                     // a list of ids: digits,
    ldrb ecx, [rsi]
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.hi 7f
6:  add rax, rax, rax, lsl #2
    add rax, rcx, rax, lsl #1
    mov rdx, rax
    lsr rdx, rdx, #32
    cmp rdx, #0
    b.ne 7f
    add rsi, rsi, #1
    ldrb ecx, [rsi]
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.ls 6b
    cmn ecx, #48                    // then the end of the word
    b.eq 4b
    cmn ecx, #4                     // or a comma; whether one may be the last character,
    b.ne 7f                         // the command says
    add rsi, rsi, #1
    ldrb t0w, [rsi]
    cbnz t0w, 5b
    b 4b
7:  cmn xzr, xzr
    b 9f
8:  cmp xzr, xzr
9:  POP r12
    POP x30
    ret
