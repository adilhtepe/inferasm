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

.equ NUM_IDS, 255                   # token ids with commas between them, each below 2^32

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
    .byte 3, 1, 0                   # (its loop counts down to 0 from the number of rounds)
    .asciz "test-lookup"
    .byte 3, 0, 0
    .asciz "test-linear-at"
    .byte 3, 0, 4, 1, 0
    .byte 0

.balign 16
.globl cmd_nums

# From _start (main.s), before the commands are told apart: rbp = argv less the options, rbx
# = its words, r13d = the options read, a bit each.  -> the carry flag: a number of the command is not one the command takes
# (the usage text follows).  A word that is missing is not looked at: the commands count
# their words.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
cmd_nums:
    mov [rip+dn_opts], r13d         # (zzdense.s asks whether there was a -b)
    push r12
    lea r12, [rip+num_tab]
1:  cmp byte ptr [r12], 0
    je 8f                           # a command without numbers
    mov rsi, [rbp+8]
    mov rdi, r12
    call str_eq
    sete dl
2:  inc r12                         # to its numbers
    cmp byte ptr [r12-1], 0
    jne 2b
    test dl, dl
    jnz 4f
3:  cmp byte ptr [r12], 0           # to the next entry
    lea r12, [r12+1]
    je 1b
    inc r12
    jmp 3b
4:  movzx ecx, byte ptr [r12]
    test ecx, ecx
    jz 8f
    cmp rcx, rbx
    jae 8f
    mov rsi, [rbp+rcx*8]
    movzx r8d, byte ptr [r12+1]
    add r12, 2
    cmp r8d, NUM_IDS
    je 5f
    call opt_num
    jc 9f
    cmp rax, r8
    jb 9f
    jmp 4b
5:  xor eax, eax                    # a list of ids: digits,
    movzx ecx, byte ptr [rsi]
    sub ecx, '0'
    cmp ecx, 9
    ja 7f
6:  lea rax, [rax+rax*4]
    lea rax, [rcx+rax*2]
    mov rdx, rax
    shr rdx, 32
    jnz 7f
    inc rsi
    movzx ecx, byte ptr [rsi]
    sub ecx, '0'
    cmp ecx, 9
    jbe 6b
    cmp ecx, -'0'                   # then the end of the word
    je 4b
    cmp ecx, ',' - '0'              # or a comma; whether one may be the last character,
    jne 7f                          # the command says
    inc rsi
    cmp byte ptr [rsi], 0
    jne 5b
    jmp 4b
7:  stc
    jmp 9f
8:  clc
9:  pop r12
    ret
