# The part of T-WHOLE in assembly (tests/whole_check.py links it with build/zzwhole.o into
# a program of its own): stand-ins for what src/zzwhole.s takes from gen.s and fiber.s, and
# a loop that runs a script of calls.  Not a part of the engine.
#
# The script comes on standard input, in words of 32 bits:
#   1, fiber, n, n tokens             am_begin, the prompt being those tokens (ids, n_ids)
#   2, fiber, n, n tokens             am_add with rsi = the tokens and rcx = n
#   3, fiber, token, n, n tokens      am_look with ebx = the token, ext_n = n and those n
#                                     tokens at the start of ext_ids
#   4, fiber, n, n tokens             am_early, the same
#   5, fiber                          am_drop
#   0                                 the end
# For every am_look the program writes rcx and the 64 words of ext_ids, which it fills with
# 0xaaaa0000 + i before the call.  It ends with status 0, or with 10 + k at the first call
# that did not keep its contract: 1 a register am_begin changed, 2 pend_x is not -1,
# 3 corp_add did not get the arguments of am_add or was not called once, 4 a register
# am_add may not change, 5 a register am_look may not change, 6 am_look wrote ext_n,
# 11 a register am_early or am_drop may not change,
# 7 an unknown word in the script, 8 the script or the output is too long, 9 am_look gave
# more than 32 bits in rcx, 10 standard output did not take all of it.
.intel_syntax noprefix
.equ IN_MAX, 32 << 20
.equ OUT_MAX, 64 << 20

.globl _start, pend_x, fb_cur, ext_ids, ext_n, corp_add, ids, n_ids

.data
.balign 8
sv: .quad 0x1101010101010101, 0x2202020202020202, 0x3303030303030303, 0x4404040404040404
    .quad 0x5505050505050505, 0x6606060606060606, 0x7707070707070707, 0x8808080808080808
    .quad 0x9909090909090909, 0xaa0a0a0a0a0a0a0a, 0xbb0b0b0b0b0b0b0b, 0xcc0c0c0c0c0c0c0c
    .quad 0xdd0d0d0d0d0d0d0d, 0xee0e0e0e0e0e0e0e, 0xff0f0f0f0f0f0f0f

.bss
.balign 8
pend_x:  .skip 8
fb_cur:  .skip 8
ext_n:   .skip 8
ext_ids: .skip 64*4
ca_rsi:  .skip 8                    # what corp_add got
ca_rcx:  .skip 8
ca_n:    .skip 8                    # and how often it was called
my_in:   .skip 8                    # the driver's own pointers across a call
my_out:  .skip 8
my_arg:  .skip 8
n_ids:   .skip 8                    # the prompt as chat.s has it
ids:     .skip 8
in_buf:  .skip IN_MAX
out_buf: .skip OUT_MAX

.text
# The stand-in for corp_add (gen.s): notes its arguments and changes every register that
# corp_add may change.
corp_add:
    mov [rip+ca_rsi], rsi
    mov [rip+ca_rcx], rcx
    inc qword ptr [rip+ca_n]
    mov rax, 0x0123456789abcdef
    mov rcx, rax
    mov rdx, rax
    mov rsi, rax
    mov rdi, rax
    mov r8, rax
    mov r9, rax
    ret

.macro LOAD reg, k
    mov \reg, [rip+sv+8*\k]
.endm
.macro SAME reg, k, code
    cmp \reg, [rip+sv+8*\k]
    mov edi, 10+\code
    jne quit
.endm

_start:
    lea r15, [rip+in_buf]           # the script
    xor r13d, r13d
1:  xor eax, eax                    # read
    xor edi, edi
    lea rsi, [r15+r13]
    mov edx, IN_MAX
    sub rdx, r13
    jz 2f
    syscall
    test rax, rax
    jle 3f
    add r13, rax
    jmp 1b
2:  mov edi, 18
    jmp quit
3:  lea r14, [rip+out_buf]
next:
    lea rax, [rip+out_buf+OUT_MAX-65*4]
    cmp r14, rax
    mov edi, 18
    ja quit
    mov eax, [r15]
    add r15, 4
    test eax, eax
    jz done
    cmp eax, 1
    je op_begin
    cmp eax, 2
    je op_add
    cmp eax, 3
    je op_look
    cmp eax, 4
    je op_early
    cmp eax, 5
    je op_drop
    mov edi, 17
    jmp quit

# The prompt: n and its tokens at r15; ids stays where the script has them.  -> r15 behind them.
take_prompt:
    mov ecx, [r15]
    add r15, 4
    mov [rip+n_ids], rcx
    mov [rip+ids], r15
    lea r15, [r15+rcx*4]
    ret

op_begin:
    mov eax, [r15]
    add r15, 4
    mov [rip+fb_cur], rax
    mov qword ptr [rip+pend_x], 5
    call take_prompt
    mov [rip+my_in], r15
    mov [rip+my_out], r14
    LOAD rax, 0
    LOAD rbx, 1
    LOAD rcx, 2
    LOAD rdx, 3
    LOAD rsi, 4
    LOAD rdi, 5
    LOAD rbp, 6
    LOAD r8, 7
    LOAD r9, 8
    LOAD r10, 9
    LOAD r11, 10
    LOAD r12, 11
    LOAD r13, 12
    LOAD r14, 13
    LOAD r15, 14
    call am_begin
    SAME rdi, 5, 1                  # (SAME uses edi for the status)
    SAME rax, 0, 1
    SAME rbx, 1, 1
    SAME rcx, 2, 1
    SAME rdx, 3, 1
    SAME rsi, 4, 1
    SAME rbp, 6, 1
    SAME r8, 7, 1
    SAME r9, 8, 1
    SAME r10, 9, 1
    SAME r11, 10, 1
    SAME r12, 11, 1
    SAME r13, 12, 1
    SAME r14, 13, 1
    SAME r15, 14, 1
    cmp qword ptr [rip+pend_x], -1
    mov edi, 12
    jne quit
    mov r15, [rip+my_in]
    mov r14, [rip+my_out]
    jmp next

op_early:
    mov eax, [r15]
    add r15, 4
    mov [rip+fb_cur], rax
    call take_prompt
    mov [rip+my_in], r15
    mov [rip+my_out], r14
    LOAD rbx, 1
    LOAD rbp, 6
    LOAD r11, 10
    LOAD r12, 11
    LOAD r13, 12
    LOAD r14, 13
    LOAD r15, 14
    call am_early
    SAME rbx, 1, 11
    SAME rbp, 6, 11
    SAME r11, 10, 11
    SAME r12, 11, 11
    SAME r13, 12, 11
    SAME r14, 13, 11
    SAME r15, 14, 11
    mov r15, [rip+my_in]
    mov r14, [rip+my_out]
    jmp next

op_drop:
    mov eax, [r15]
    add r15, 4
    mov [rip+fb_cur], rax
    mov [rip+my_in], r15
    mov [rip+my_out], r14
    LOAD rbx, 1
    LOAD rcx, 2
    LOAD rsi, 4
    LOAD rdi, 5
    LOAD rbp, 6
    LOAD r8, 7
    LOAD r9, 8
    LOAD r10, 9
    LOAD r11, 10
    LOAD r12, 11
    LOAD r13, 12
    LOAD r14, 13
    LOAD r15, 14
    call am_drop
    SAME rdi, 5, 11                 # (SAME uses edi for the status)
    SAME rbx, 1, 11
    SAME rcx, 2, 11
    SAME rsi, 4, 11
    SAME rbp, 6, 11
    SAME r8, 7, 11
    SAME r9, 8, 11
    SAME r10, 9, 11
    SAME r11, 10, 11
    SAME r12, 11, 11
    SAME r13, 12, 11
    SAME r14, 13, 11
    SAME r15, 14, 11
    mov r15, [rip+my_in]
    mov r14, [rip+my_out]
    jmp next

op_add:
    mov eax, [r15]
    mov [rip+fb_cur], rax
    mov ecx, [r15+4]                # n
    lea rsi, [r15+8]                # the tokens
    lea rax, [rsi+rcx*4]
    mov [rip+my_in], rax
    mov [rip+my_out], r14
    mov [rip+my_arg], rsi
    mov rax, [rip+ca_n]
    push rax
    push rcx
    LOAD rbx, 1
    LOAD rbp, 6
    LOAD r10, 9
    LOAD r11, 10
    LOAD r12, 11
    LOAD r13, 12
    LOAD r14, 13
    LOAD r15, 14
    call am_add
    SAME rbx, 1, 4
    SAME rbp, 6, 4
    SAME r10, 9, 4
    SAME r11, 10, 4
    SAME r12, 11, 4
    SAME r13, 12, 4
    SAME r14, 13, 4
    SAME r15, 14, 4
    pop rcx
    pop rax
    mov edi, 13
    inc rax
    cmp rax, [rip+ca_n]
    jne quit
    cmp rcx, [rip+ca_rcx]
    jne quit
    mov rax, [rip+my_arg]
    cmp rax, [rip+ca_rsi]
    jne quit
    mov r15, [rip+my_in]
    mov r14, [rip+my_out]
    jmp next

op_look:
    mov eax, [r15]
    mov [rip+fb_cur], rax
    mov ebx, [r15+4]                # the round's token
    mov ecx, [r15+8]                # ext_n, and its tokens
    mov [rip+ext_n], rcx
    lea rdi, [rip+ext_ids]
    xor eax, eax
1:  lea edx, [rax+0xaaaa0000]
    mov [rdi+rax*4], edx
    inc eax
    cmp eax, 64
    jb 1b
    lea rsi, [r15+12]
    lea rax, [rsi+rcx*4]
    mov [rip+my_in], rax
    mov [rip+my_out], r14
    mov [rip+my_arg], rcx
    rep movsd
    push rbx
    LOAD rbp, 6
    LOAD r12, 11
    LOAD r13, 12
    LOAD r14, 13
    LOAD r15, 14
    call am_look
    SAME rbp, 6, 5
    SAME r12, 11, 5
    SAME r13, 12, 5
    SAME r14, 13, 5
    SAME r15, 14, 5
    pop rax
    mov edi, 15
    cmp rax, rbx
    jne quit
    mov rax, [rip+my_arg]
    mov edi, 16
    cmp rax, [rip+ext_n]
    jne quit
    mov rax, rcx
    shr rax, 32
    mov edi, 19
    jnz quit
    mov r15, [rip+my_in]
    mov r14, [rip+my_out]
    mov [r14], ecx                  # what gen_next takes as ext_n
    add r14, 4
    lea rsi, [rip+ext_ids]
    mov rdi, r14
    mov ecx, 64
    rep movsd
    mov r14, rdi
    jmp next

done:
    lea rsi, [rip+out_buf]
    mov rbx, r14
    sub rbx, rsi                    # bytes to write
1:  test rbx, rbx
    jz 2f
    mov eax, 1
    mov edi, 1
    mov rdx, rbx
    syscall
    test rax, rax
    jle 2f
    add rsi, rax
    sub rbx, rax
    jmp 1b
2:  xor edi, edi
    test rbx, rbx
    jz quit
    mov edi, 20                     # standard output did not take all of it
quit:
    mov eax, 60
    syscall
