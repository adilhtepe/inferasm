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
# Before all that: a server that does several things tells them apart in the system message, so where
# answers were given behind a prompt with the same first AM_HEAD tokens as this one, only
# those are looked at (not by am_wide: the second answer it makes room for may be any).  Without
# it the answer given most often is guessed whatever was asked, as soon as a long answer in
# between has left nothing known of the answer before (D141).
# A wrong guess ends the round at the token that differs;
# the next round finds the answer that has that token, so it costs one short pass more
# and never changes the text.
#
# gen.s reaches this file through three instructions that replace instructions of the
# same length (docs/agent-engineering.md, Code placement): am_begin in gen_begin, am_look
# in gen_next, and am_add where gen_next called corp_add.  The file is linked last but for zzwith.s, its
# code in the section zcode and its variables in ten pages of zvars of their own, so that
# no code of another file moves and the data moves by whole pages or not at all.
#
# What a fiber is writing is kept for each fiber (am_cur); the kept answers and their
# order are the server's: "the answer before" is the one kept last, whichever fiber wrote
# it, and an answer is kept when its fiber begins the next one.  After an answer of more
# than AM_TOK tokens nothing is known of the answer before.  One of a single token, or of none, is passed
# over, and so is one whose client left before its end (am_drop): it is no answer.
# The beginnings are known by a number made of their tokens; that two give the same number would
# cost a wrong guess.  A prompt shorter than AM_HEAD has none: all answers are looked at.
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
.equ AM_HEAD, 64                    # tokens of a prompt that tell what is asked
.equ AM_HEADS, 16                   # beginnings known, each with
.equ AM_KEY, 0                      # u64: its number, 0 = the entry is empty
.equ AM_MASK, 8                     # u32: a bit for each place whose answer was given behind it
.equ AM_LAST, 12                    # u32: am_clock when the last one was
.equ AM_HSIZE, 16
.equ AM_WIDE, 4                     # am_wide: so many tokens more than the expected answer at most
.if AM_TOK*4 != 64 || AM_N != 32
.error "the shifts by 6 (a fiber's tokens) and by 5 (a row of am_succ) below"
.endif

.section zvars,"aw",@nobits
.balign 8
am_zero:
am_cur_n:   .skip FB_N*8              # per fiber: tokens of the answer so far, all of them
am_cur:     .skip FB_N*AM_TOK*4     # per fiber: the first AM_TOK of them
am_clock:   .skip 8                 # answers kept so far
am_prev:    .skip 8                 # 1 + the place of the answer kept last, 0 = the answer
                                    # before this one was not kept
am_prev2:   .skip 8                 # the same for the answer before that one
am_pre:     .skip FB_N*8            # per fiber: 1 = am_early ran, and no am_begin since (zzwith.s)
am_place:   .skip 8                 # am_find: the place of the answer it gives
am_other:   .skip 8                 # am_find: what the best of the answers it did not take has in
                                    # the two bytes of its order that count what it followed
am_tab:     .skip AM_N*AM_SIZE
am_succ:    .skip AM_N*AM_N         # u8 [a][b]: how often answer b followed answer a; a
                                    # row is halved when one of its counts reaches 255
am_succ2:   .skip AM_N*AM_N*AM_N    # u8 [a][b][c]: how often c followed a and then b
am_key:     .skip FB_N*8            # per fiber: the number of its prompt's beginning, 0 = none
am_heads:   .skip AM_HEADS*AM_HSIZE
am_said:    .skip 8                 # what am_last found: 0 = no answer, 1 = one that was not in the table, 2 = one
                                    # that was (zzwith.s)
            .skip 10*4096-(.-am_zero)   # whole pages, as the other z files

.section zcode,"ax",@progbits
.globl am_begin, am_look, am_add
.globl am_drop                     # zzchat.s
.globl am_early, am_begins, am_pre, am_find, am_wide, am_rest, am_other, am_place, am_said, AM_TOK     # zzwith.s

# From gen_begin (gen.s), in the place of its store of -1 to pend_x: that store; then the
# answer the fiber wrote before this one is kept, if it had 2 to AM_TOK tokens, and the
# beginning of the prompt is noted for the new one.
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
    lea rax, [rip+am_pre]
    mov qword ptr [rax+rdx*8], 0
    call am_last                    # (nothing is left to keep where am_early did it, before the prompt of this
    call am_begins                  # answer; but the prompt it saw may be that of a request that gave way or
    pop r10                         # whose client left)
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

# What am_begin does to the answer before, done early: when the prompt of the next answer
# is read (pf_feed in zzwith.s), so that the answer before counts when the next one is
# guessed.  The am_begin that follows then finds nothing to keep.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10.
am_early:
    mov rdx, [rip+fb_cur]
    lea rax, [rip+am_pre]
    mov qword ptr [rax+rdx*8], 1
    call am_last
# The number of the beginning of the prompt (n_ids tokens at ids; the commands of main.s have
# none there), for the answer that this fiber writes next.  Clobbers rax, rcx, rdx, rsi, r9.
am_begins:
    xor eax, eax
    cmp qword ptr [rip+n_ids], AM_HEAD
    jb 4f                           # too short to tell
    mov rsi, [rip+ids]
    movabs r9, 0x100000001b3        # (FNV-1a, a token at a time)
    xor ecx, ecx
1:  mov edx, [rsi+rcx*4]
    xor rax, rdx
    inc rax                         # (so that tokens 0 count)
    imul rax, r9
    inc ecx
    cmp ecx, AM_HEAD
    jb 1b
    or rax, 1                       # never 0
4:  mov rdx, [rip+fb_cur]
    lea rcx, [rip+am_key]
    mov [rcx+rdx*8], rax
    ret
# The answer the fiber wrote last is kept, if it had 2 to AM_TOK tokens; after a longer one
# nothing is known of the answer before, and a shorter one changes nothing.  The fiber's next answer is empty.
# am_said gets what it was.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10.
am_last:
    mov rdx, [rip+fb_cur]
    lea rax, [rip+am_cur_n]
    mov rcx, [rax+rdx*8]
    mov qword ptr [rax+rdx*8], 0
    mov [rip+am_said], rcx          # (none, or one of a single token)
    cmp rcx, 2
    jb 2f
    mov qword ptr [rip+am_said], 1
    cmp rcx, AM_TOK
    ja 1f
    shl rdx, 6
    lea rsi, [rip+am_cur]
    add rsi, rdx
    jmp am_keep
1:  mov qword ptr [rip+am_prev], 0
    mov qword ptr [rip+am_prev2], 0
2:  ret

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
    mov qword ptr [rip+am_said], 2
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
    push rcx                        # the place held another answer: it was given behind other
    mov ecx, r10d                   # beginnings,
    mov edx, 1
    shl edx, cl
    not edx
    lea rdi, [rip+am_heads]
    mov ecx, AM_HEADS
10: and [rdi+AM_MASK], edx
    add rdi, AM_HSIZE
    dec ecx
    jnz 10b
    lea rdi, [rip+am_succ]          # and what followed it and what it followed says nothing of the new one
    mov ecx, (AM_N*AM_N + AM_N*AM_N*AM_N)/8
    xor eax, eax
    rep stosq
    pop rcx
    mov qword ptr [rip+am_prev], 0
    mov qword ptr [rip+am_prev2], 0
12: call am_note
    mov rax, [rip+am_prev]          # r10 = the place of the answer: it followed am_prev,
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

# The answer in place r10 was given (r9 = am_clock) behind the beginning that this fiber's prompt has:
# noted there; a new beginning takes an empty entry or the one used longest ago.
# Clobbers rax, rdx, rdi, r8.
am_note:
    mov rdx, [rip+fb_cur]
    lea rax, [rip+am_key]
    mov rax, [rax+rdx*8]
    test rax, rax
    jz 9f
    push rcx
    lea rdi, [rip+am_heads]
    mov r8, rdi                     # -> the one that gives way
    mov ecx, AM_HEADS
1:  cmp [rdi+AM_KEY], rax
    je 3f
    mov edx, [rdi+AM_LAST]
    cmp edx, [r8+AM_LAST]
    jae 2f
    mov r8, rdi
2:  add rdi, AM_HSIZE
    dec ecx
    jnz 1b
    mov rdi, r8
    mov [rdi+AM_KEY], rax
    mov dword ptr [rdi+AM_MASK], 0
3:  mov [rdi+AM_LAST], r9d
    mov ecx, r10d
    mov edx, 1
    shl edx, cl
    or [rdi+AM_MASK], edx
    pop rcx
9:  ret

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
    add r10, rdx                    # -> them,
    mov [r10+r9*4], ebx             # and the round's token behind them (am_add notes it there
    inc r9                          # when it is committed)
    call am_find
    test rsi, rsi
    jz 9f
    dec r9
    mov ecx, [rsi+AM_LEN]
    sub ecx, r9d                    # the token and what follows it
    mov edx, ecx
    lea rsi, [rsi+AM_IDS+r9*4]
    lea rdi, [rip+ext_ids]
    rep movsd
    mov ecx, edx
9:  ret

# The kept answer that begins with the r9 tokens at r10 (0 .. AM_TOK - 1 of them) and goes
# on -> rsi, or 0 when there is none; where some of them were given behind the beginning that
# this fiber's prompt has, only those count.  -> r8 = its order (the head of the file: bits 56 to 63
# how often it followed the two answers before, 48 to 55 the answer before, 32 to 47 its
# count, below them its stamp), am_place = its place, and am_other = bits 48 to 63 of the
# highest order among the others that fit.  Clobbers rax, rdx, rdi, r11.
am_find:
    push rcx
    push rbx
    push rbp
    mov rcx, [rip+fb_cur]
    lea rax, [rip+am_key]
    mov rax, [rax+rcx*8]
    xor ebx, ebx                    # the places whose answers were given behind this beginning
    test rax, rax
    jz 13f
    lea rdi, [rip+am_heads]
    mov ecx, AM_HEADS
11: cmp [rdi+AM_KEY], rax
    je 12f
    add rdi, AM_HSIZE
    dec ecx
    jnz 11b
    jmp 13f
12: mov ebx, [rdi+AM_MASK]
13: xor ebp, ebp                    # 1: the best answer so far is one of them
    lea rdi, [rip+am_tab]
    xor esi, esi                    # -> the best answer so far
    xor r8d, r8d                    # its order
    xor edx, edx                    # the place looked at
    mov qword ptr [rip+am_other], 0
1:  mov eax, [rdi+AM_LEN]
    cmp rax, r9
    jbe 4f                          # nothing follows the tokens there (or the place is empty)
    xor eax, eax
2:  cmp rax, r9
    jae 3f
    mov r11d, [r10+rax*4]
    cmp r11d, [rdi+AM_IDS+rax*4]
    jne 4f
    inc rax
    jmp 2b
3:  mov eax, ebx                    # ebx is shifted along with the places
    and eax, 1
    cmp eax, ebp
    jb 4f
    je 30f
    mov ebp, eax                    # the first of them: what was found before does not count
    xor esi, esi
    xor r8d, r8d
    mov qword ptr [rip+am_other], 0
30: xor eax, eax
    mov r11, [rip+am_prev]
    test r11, r11
    jz 31f
    dec r11
    shl r11, 5
    add r11, rdx
    lea rax, [rip+am_succ]
    movzx eax, byte ptr [rax+r11]   # [am_prev][the place]
    shl rax, 48
    mov rcx, [rip+am_prev2]
    test rcx, rcx
    jz 31f
    dec rcx
    shl rcx, 10
    add rcx, r11
    lea r11, [rip+am_succ2]
    movzx ecx, byte ptr [r11+rcx]   # [am_prev2][am_prev][the place]
    shl rcx, 56
    add rax, rcx
31: add rax, [rdi]
    cmp rax, r8
    jb 32f
    xchg rax, r8                    # the best: the one that was it is one of the others
    mov [rip+am_place], rdx
    test rsi, rsi
    mov rsi, rdi
    jz 4f
32: shr rax, 48
    cmp rax, [rip+am_other]
    jbe 4f
    mov [rip+am_other], rax
4:  add rdi, AM_SIZE
    shr ebx, 1
    inc edx
    cmp edx, AM_N
    jb 1b
    pop rbp
    pop rbx
    pop rcx
    ret

# One guess for two answers, where the answer is a JSON object (jc_on; zzwith.s asks).  rsi =
# the answer that is expected (am_find; 0: none).  -> rsi = a kept answer that is the same up
# to the last token of that one and goes on otherwise there, by at most AM_WIDE tokens more,
# the one given most often of several; or rsi as it was.  With the longer one as the drafts
# both are read in one pass: when the model chooses the shorter one, the token where they
# part closes the object (if the shorter one is an object: the caller asks the reader of
# JSON), and nothing but the end can follow it.  With the shorter one as the drafts the
# longer one takes a pass more.  Clobbers rax, rcx, rdx, rdi, r8, r10, r11.
am_wide:
    test rsi, rsi
    jz 9f
    mov r8, rsi                     # -> the answer to take
    xor edx, edx                    # its count and stamp
    mov r11d, [rsi+AM_LEN]
    lea rdi, [rip+am_tab]
    mov r10d, AM_N
1:  mov eax, [rdi+AM_LEN]
    sub eax, r11d
    jbe 4f                          # not longer (or the place is empty)
    cmp eax, AM_WIDE
    ja 4f
    lea ecx, [r11-1]                # the tokens before the last one of the expected answer
2:  dec ecx
    js 3f
    mov eax, [rsi+AM_IDS+rcx*4]
    cmp eax, [rdi+AM_IDS+rcx*4]
    je 2b
    jmp 4f
3:  mov eax, [rsi+AM_IDS+r11*4-4]   # and there it goes on otherwise: one that has all of the
    cmp eax, [rdi+AM_IDS+r11*4-4]   # expected answer as its beginning is no JSON object
    je 4f
    mov rax, [rdi]
    cmp rax, rdx
    jbe 4f
    mov rdx, rax
    mov r8, rdi
4:  add rdi, AM_SIZE
    dec r10d
    jnz 1b
    mov rsi, r8
9:  ret

# What the kept answer at rsi has behind its first rcx tokens, written to rdi.
# -> rax = the number of those tokens.  Clobbers rcx, rsi, rdi.
am_rest:
    mov eax, [rsi+AM_LEN]
    sub rax, rcx
    lea rsi, [rsi+AM_IDS+rcx*4]
    mov rcx, rax
    rep movsd
    ret

# What the fiber wrote so far is no answer (its client left, fl_done in zzchat.s): nothing of it is kept.
# Clobbers rax, rdx.
am_drop:
    mov rdx, [rip+fb_cur]
    lea rax, [rip+am_cur_n]
    mov qword ptr [rax+rdx*8], 0
    ret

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
