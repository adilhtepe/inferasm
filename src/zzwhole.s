# inferasm - a short answer as the drafts of its first round.
#
# A server that decides or classifies writes the same few answers again and again: a JSON
# object of eight or nine tokens after every prompt.  The copy drafts of gen.s need four
# tokens to find a place, and the corpus they search holds generated tokens only, so the
# first three tokens of such an answer are never part of a copy: the answer takes two or
# three passes, and every pass reads the matrices that all positions share once more.
#
# So the answers of at most AM_TOK tokens are kept here, whole, each with a count of how
# often it was given and of which answer followed it.  At the start of a round, when the
# answer so far and the round's token begin a kept answer, the rest of that answer is
# handed to gen_next as the tokens the caller expects (ext_ids, as the frame of a tool
# call is): they are the drafts of the round, the model verifies every one, and an answer
# that is given again takes one pass.  Of several kept answers that fit, the one that
# followed the two answers before most often is taken (a server asked every thing twice,
# or about things that alternate, is then guessed right), among those the one that
# followed the answer before most often, then the one given most often, then the last.
# A wrong guess ends the round at the token that differs;
# the next round finds the answer that has that token, so it costs one short pass more
# and never changes the text.
#
# gen.s reaches this file through three instructions that replace instructions of the
# same length (docs/agent-engineering.md, Code placement): am_begin in gen_begin, am_look
# in gen_next, and am_add where gen_next called corp_add.  The file is linked last, its
# code in the section zcode and its variables in ten pages of zvars of their own, so that
# no code of another file moves and the data moves by whole pages or not at all.
#
# What a fiber is writing is kept for each fiber (am_cur); the kept answers and their
# order are the server's: "the answer before" is the one kept last, whichever fiber wrote
# it, and an answer is kept when its fiber begins the next one.  After an answer that is
# not kept (one token, or more than AM_TOK) nothing is known of the answer before.
.include "defs.inc"

.equ AM_N, 32                       # answers kept
.equ AM_TOK, 16                     # tokens of an answer at most: a token and 15 drafts
.equ AM_STAMP, 0                    # u32: am_clock when it was given last
.equ AM_CNT, 4                      # u32: how often, halved every 32 answers (so below
                                    # 65536); with the stamp below it, the quad at 0
                                    # orders the answers
.equ AM_LEN, 8                      # u32: its tokens; 0 = the place is empty
.equ AM_IDS, 16                     # u32 each
.equ AM_SIZE, AM_IDS + AM_TOK*4
.if AM_TOK*4 != 64 || AM_N != 32
.error "the shifts by 6 (a fiber's tokens) and by 5 (a row of am_succ) below"
.endif

.section zvars,"aw",@nobits
.balign 8
am_zero:
am_cur_n:   .skip 16                # per fiber: tokens of the answer so far, all of them
am_cur:     .skip 2*AM_TOK*4        # per fiber: the first AM_TOK of them
am_clock:   .skip 8                 # answers kept so far
am_prev:    .skip 8                 # 1 + the place of the answer kept last, 0 = the answer
                                    # before this one was not kept
am_prev2:   .skip 8                 # the same for the answer before that one
am_tab:     .skip AM_N*AM_SIZE
am_succ:    .skip AM_N*AM_N         # u8 [a][b]: how often answer b followed answer a; a
                                    # row is halved when one of its counts reaches 255
am_succ2:   .skip AM_N*AM_N*AM_N    # u8 [a][b][c]: how often c followed a and then b
            .skip 10*4096-(.-am_zero)   # whole pages, as the other z files

.section zcode,"ax",@progbits
.globl am_begin, am_look, am_add

# From gen_begin (gen.s), in the place of its store of -1 to pend_x: that store; then the
# answer the fiber wrote before this one is kept, if it had 2 to AM_TOK tokens.
# Clobbers nothing but the flags (the store it replaces left them; gen_begin reads none).
am_begin:
    mov qword ptr [rip+pend_x], -1
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    mov rdx, [rip+fb_cur]
    lea rax, [rip+am_cur_n]
    mov rcx, [rax+rdx*8]
    mov qword ptr [rax+rdx*8], 0
    cmp rcx, 2
    jb 1f
    cmp rcx, AM_TOK
    ja 1f
    shl rdx, 6
    lea rsi, [rip+am_cur]
    add rsi, rdx
    call am_keep
    jmp 2f
1:  mov qword ptr [rip+am_prev], 0
    mov qword ptr [rip+am_prev2], 0
2:  pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

# Keep the answer of rcx tokens at rsi (2 .. AM_TOK): one that is in the table counts once
# more; a new one takes the place that is empty or, of the others, the one given least
# often and, among those, longest ago.  Every 32 answers the counts are halved, so that
# what the server answered an hour ago does not outweigh what it answers now.  Then the
# answer is counted as the one that followed the answer kept before it, and the two before
# it.  A new answer that takes the place of another empties both tables of what followed
# what: with more than AM_N different answers there is little to learn from their order.
# Clobbers rax, rdx, rdi, r8, r9, r10.
am_keep:
    mov r9, [rip+am_clock]
    inc r9
    mov [rip+am_clock], r9
    test r9d, 31
    jnz 2f
    lea rdi, [rip+am_tab]
    mov edx, AM_N
1:  shr dword ptr [rdi+AM_CNT], 1
    add rdi, AM_SIZE
    dec edx
    jnz 1b
2:  lea rdi, [rip+am_tab]
    xor r10d, r10d                  # the place looked at
3:  cmp [rdi+AM_LEN], ecx           # is it in the table?
    jne 5f
    xor eax, eax
4:  mov r8d, [rsi+rax*4]
    cmp r8d, [rdi+AM_IDS+rax*4]
    jne 5f
    inc eax
    cmp eax, ecx
    jb 4b
    inc dword ptr [rdi+AM_CNT]      # given again
    mov [rdi+AM_STAMP], r9d
    jmp 12f
5:  add rdi, AM_SIZE
    inc r10d
    cmp r10d, AM_N
    jb 3b
    lea rdi, [rip+am_tab]           # new: the place with the least count and stamp (an
    xor edx, edx                    # empty one has 0 for both)
    mov r8, rdi
    xor r10d, r10d
7:  mov rax, [rdi]
    cmp rax, [r8]
    jae 8f
    mov r8, rdi
    mov r10d, edx
8:  add rdi, AM_SIZE
    inc edx
    cmp edx, AM_N
    jb 7b
    mov eax, [r8+AM_LEN]            # 0: the place was empty
    push rax
    mov [r8+AM_STAMP], r9d
    mov dword ptr [r8+AM_CNT], 1
    mov [r8+AM_LEN], ecx
    xor eax, eax
9:  mov edx, [rsi+rax*4]
    mov [r8+AM_IDS+rax*4], edx
    inc eax
    cmp eax, ecx
    jb 9b
    pop rax
    test eax, eax
    jz 12f
    lea rdi, [rip+am_succ]          # the place held another answer: what followed it and
    push rcx                        # what it followed says nothing of the new one
    mov ecx, (AM_N*AM_N + AM_N*AM_N*AM_N)/8
    xor eax, eax
    rep stosq
    pop rcx
    mov qword ptr [rip+am_prev], 0
    mov qword ptr [rip+am_prev2], 0
12: mov rax, [rip+am_prev]          # r10 = the place of the answer: it followed am_prev,
    mov rdx, [rip+am_prev2]         # and am_prev2 before that
    mov [rip+am_prev2], rax
    lea rdi, [r10+1]
    mov [rip+am_prev], rdi
    test rax, rax
    jz 16f
    dec rax
    shl rax, 5                      # the row [am_prev] of am_succ
    lea rdi, [rip+am_succ]
    add rdi, rax
    call 17f
    test rdx, rdx
    jz 16f
    dec rdx
    shl rdx, 10
    lea rdi, [rip+am_succ2]
    add rdi, rdx
    add rdi, rax                    # the row [am_prev2][am_prev] of am_succ2
    jmp 17f
16: ret
17: inc byte ptr [rdi+r10]          # count place r10 in the row at rdi; a row whose count
    cmp byte ptr [rdi+r10], 255     # reaches 255 is halved.  Clobbers r8.
    jb 19f
    xor r8d, r8d
18: shr byte ptr [rdi+r8], 1
    inc r8d
    cmp r8d, AM_N
    jb 18b
19: ret

# From gen_next (gen.s), in the place of its load of ext_n, with the round's token in ebx:
# -> rcx = ext_n.  When the caller expects no tokens of its own, and the tokens of the
# answer so far with the round's token behind them begin a kept answer that goes on, the
# token and what follows it there are written to ext_ids and counted in rcx: gen_next
# then takes what follows the token as the drafts of the round.  Which of several: see
# the head of the file.  Clobbers rax, rdx, rsi, rdi, r8, r9, r10, r11.
am_look:
    mov rcx, [rip+ext_n]
    cmp rcx, 2
    jae 9f
    mov rdx, [rip+fb_cur]
    lea rax, [rip+am_cur_n]
    mov r9, [rax+rdx*8]             # tokens so far
    cmp r9, AM_TOK-1
    jae 9f
    shl rdx, 6
    lea r10, [rip+am_cur]
    add r10, rdx                    # -> them
    lea rdi, [rip+am_tab]
    xor esi, esi                    # -> the best answer so far
    xor r8d, r8d                    # its order
    xor edx, edx                    # the place looked at
1:  mov eax, [rdi+AM_LEN]
    lea r11, [r9+1]
    cmp rax, r11
    jbe 4f                          # nothing follows the token there (or the place is empty)
    cmp [rdi+AM_IDS+r9*4], ebx
    jne 4f
    xor eax, eax
2:  cmp rax, r9
    jae 3f
    mov r11d, [r10+rax*4]
    cmp r11d, [rdi+AM_IDS+rax*4]
    jne 4f
    inc rax
    jmp 2b
3:  xor eax, eax                    # order: how often it followed the two answers before,
    mov r11, [rip+am_prev]          # then the answer before, then its count, its stamp
    test r11, r11
    jz 31f
    dec r11
    shl r11, 5
    add r11, rdx
    lea rax, [rip+am_succ]
    movzx eax, byte ptr [rax+r11]   # [am_prev][the place]
    shl rax, 48
    push rcx
    mov rcx, [rip+am_prev2]
    test rcx, rcx
    jz 30f
    dec rcx
    shl rcx, 10
    add rcx, r11
    lea r11, [rip+am_succ2]
    movzx ecx, byte ptr [r11+rcx]   # [am_prev2][am_prev][the place]
    shl rcx, 56
    add rax, rcx
30: pop rcx
31: add rax, [rdi]
    cmp rax, r8
    jb 4f
    mov r8, rax
    mov rsi, rdi
4:  add rdi, AM_SIZE
    inc edx
    cmp edx, AM_N
    jb 1b
    test rsi, rsi
    jz 9f
    mov ecx, [rsi+AM_LEN]
    sub ecx, r9d                    # the token and what follows it
    mov edx, ecx
    lea rsi, [rsi+AM_IDS+r9*4]
    lea rdi, [rip+ext_ids]
    rep movsd
    mov ecx, edx
9:  ret

# From gen_next (gen.s), in the place of its two calls of corp_add, with its arguments
# (rsi = the tokens that are committed, rcx = their number): they are counted for the
# fiber's answer, the first AM_TOK of an answer are noted, and corp_add follows.
# Clobbers what corp_add clobbers.
am_add:
    mov rdx, [rip+fb_cur]
    lea rax, [rip+am_cur_n]
    mov r8, [rax+rdx*8]
    lea r9, [r8+rcx]
    mov [rax+rdx*8], r9
    shl rdx, 6
    lea rdi, [rip+am_cur]
    add rdi, rdx
    xor eax, eax
1:  cmp r8, AM_TOK
    jae 2f
    cmp rax, rcx
    jae 2f
    mov edx, [rsi+rax*4]
    mov [rdi+r8*4], edx
    inc r8
    inc rax
    jmp 1b
2:  jmp corp_add
