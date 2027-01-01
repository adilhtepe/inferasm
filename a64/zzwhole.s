# AArch64.  Written by tools/a64/port.py from src/zzwhole.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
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

.equ AM_N, 32                       // answers kept
.equ AM_TOK, 16                     // tokens of an answer at most: a token and 15 drafts
.equ AM_STAMP, 0                    // u32: am_clock when it was given last
.equ AM_CNT, 4                      // u32: how often, halved every 32 answers (so below
# 65536); with the stamp below it, the quad at 0
# orders the answers
.equ AM_LEN, 8                      // u32: its tokens; 0 = the place is empty
.equ AM_IDS, 16                     // u32 each
.equ AM_SIZE, AM_IDS + AM_TOK*4
.equ AM_HEAD, 64                    // tokens of a prompt that tell what is asked
.equ AM_HEADS, 16                   // beginnings known, each with
.equ AM_KEY, 0                      // u64: its number, 0 = the entry is empty
.equ AM_MASK, 8                     // u32: a bit for each place whose answer was given behind it
.equ AM_LAST, 12                    // u32: am_clock when the last one was
.equ AM_HSIZE, 16
.equ AM_WIDE, 4                     // am_wide: so many tokens more than the expected answer at most

.section zvars,"aw",@nobits
.balign 8
am_zero:
am_cur_n:
    .skip FB_N*8                    // per fiber: tokens of the answer so far, all of them
am_cur:
    .skip FB_N*AM_TOK*4             // per fiber: the first AM_TOK of them
am_clock:
    .skip 8                         // answers kept so far
am_prev:
    .skip 8                         // 1 + the place of the answer kept last, 0 = the answer
# before this one was not kept
am_prev2:
    .skip 8                         // the same for the answer before that one
am_pre:
    .skip FB_N*8                    // per fiber: 1 = am_early ran, and no am_begin since (zzwith.s)
am_place:
    .skip 8                         // am_find: the place of the answer it gives
am_other:
    .skip 8                         // am_find: what the best of the answers it did not take has in
# the two bytes of its order that count what it followed
am_tab:
    .skip AM_N*AM_SIZE
am_succ:
    .skip AM_N*AM_N                 // u8 [a][b]: how often answer b followed answer a; a
# row is halved when one of its counts reaches 255
am_succ2:
    .skip AM_N*AM_N*AM_N            // u8 [a][b][c]: how often c followed a and then b
am_key:
    .skip FB_N*8                    // per fiber: the number of its prompt's beginning, 0 = none
am_heads:
    .skip AM_HEADS*AM_HSIZE
am_said:
    .skip 8                         // what am_last found: 0 = no answer, 1 = one that was not in the table, 2 = one
# that was (zzwith.s)
    .skip 10*4096-(.-am_zero)       // whole pages, as the other z files

.section zcode,"ax",@progbits
.globl am_begin, am_look, am_add
.globl am_drop                      // zzchat.s
.globl am_early, am_begins, am_pre, am_find, am_wide, am_rest, am_other, am_place, am_said, AM_TOK // zzwith.s

# From gen_begin (gen.s), in the place of its store of -1 to pend_x: that store; then the
# answer the fiber wrote before this one is kept, if it had 2 to AM_TOK tokens, and the
# beginning of the prompt is noted for the new one.
# Clobbers nothing but the flags (the store it replaces left them; gen_begin reads none).
am_begin:
    PUSH x30
    mov t0, #-1
    adrp t1, pend_x
    str t0, [t1, :lo12:pend_x]
    PUSH rax
    PUSH rcx
    PUSH rdx
    PUSH rsi
    PUSH rdi
    PUSH r8
    PUSH r9
    PUSH r10
    adrp t0, fb_cur
    ldr rdx, [t0, :lo12:fb_cur]
    LA rax, am_pre
    str xzr, [rax, rdx, lsl #3]
    bl am_last                      // (nothing is left to keep where am_early did it, before the prompt of this
    bl am_begins                    // answer; but the prompt it saw may be that of a request that gave way or
    POP r10                         // whose client left)
    POP r9
    POP r8
    POP rdi
    POP rsi
    POP rdx
    POP rcx
    POP rax
    POP x30
    ret

# What am_begin does to the answer before, done early: when the prompt of the next answer
# is read (pf_feed in zzwith.s), so that the answer before counts when the next one is
# guessed.  The am_begin that follows then finds nothing to keep.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10.
am_early:
    PUSH x30
    adrp t0, fb_cur
    ldr rdx, [t0, :lo12:fb_cur]
    LA rax, am_pre
    mov t0, #1
    str t0, [rax, rdx, lsl #3]
    bl am_last
# The number of the beginning of the prompt (n_ids tokens at ids; the commands of main.s have
# none there), for the answer that this fiber writes next.  Clobbers rax, rcx, rdx, rsi, r9.
    POP x30
am_begins:
    mov eax, #0
    adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    cmp t0, #AM_HEAD
    b.lo 4f                         // too short to tell
    adrp t0, ids
    ldr rsi, [t0, :lo12:ids]
    movz r9, #0x1b3                 // (FNV-1a, a token at a time)
    movk r9, #0x100, lsl #32
    mov ecx, #0
1:  ldr edx, [rsi, rcx, lsl #2]
    eor rax, rax, rdx
    add rax, rax, #1                // (so that tokens 0 count)
    mul rax, rax, r9
    add ecx, ecx, #1
    cmp ecx, #AM_HEAD
    b.lo 1b
    orr rax, rax, #1                // never 0
4:  adrp t0, fb_cur
    ldr rdx, [t0, :lo12:fb_cur]
    LA rcx, am_key
    str rax, [rcx, rdx, lsl #3]
    ret
# The answer the fiber wrote last is kept, if it had 2 to AM_TOK tokens; after a longer one
# nothing is known of the answer before, and a shorter one changes nothing.  The fiber's next answer is empty.
# am_said gets what it was.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10.
am_last:
    PUSH x30
    adrp t0, fb_cur
    ldr rdx, [t0, :lo12:fb_cur]
    LA rax, am_cur_n
    ldr rcx, [rax, rdx, lsl #3]
    str xzr, [rax, rdx, lsl #3]
    adrp t0, am_said                // (none, or one of a single token)
    str rcx, [t0, :lo12:am_said]
    cmp rcx, #2
    b.lo 2f
    mov t0, #1
    adrp t1, am_said
    str t0, [t1, :lo12:am_said]
    cmp rcx, #AM_TOK
    b.hi 1f
    lsl rdx, rdx, #6
    LA rsi, am_cur
    add rsi, rsi, rdx
    b am_keep
1:  adrp t0, am_prev
    str xzr, [t0, :lo12:am_prev]
    adrp t0, am_prev2
    str xzr, [t0, :lo12:am_prev2]
2:  POP x30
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
    adrp t0, am_clock
    ldr r9, [t0, :lo12:am_clock]
    add r9, r9, #1
    adrp t0, am_clock
    str r9, [t0, :lo12:am_clock]
    tst r9d, #31
    b.ne 2f
    LA rdi, am_tab
    mov edx, #AM_N
1:  ldr t0w, [rdi, #AM_CNT]
    lsr t0w, t0w, #1
    str t0w, [rdi, #AM_CNT]
    add rdi, rdi, #AM_SIZE
    subs edx, edx, #1
    b.ne 1b
2:  LA rdi, am_tab
    mov r10d, #0                    // the place looked at
3:  ldr t0w, [rdi, #AM_LEN]         // is it in the table?
    cmp t0w, ecx
    b.ne 5f
    mov eax, #0
4:  ldr r8d, [rsi, rax, lsl #2]
    add t1, rdi, rax, lsl #2
    ldr t0w, [t1, #AM_IDS]
    cmp r8d, t0w
    b.ne 5f
    add eax, eax, #1
    cmp eax, ecx
    b.lo 4b
    ldr t0w, [rdi, #AM_CNT]         // given again
    add t0w, t0w, #1
    str t0w, [rdi, #AM_CNT]
    str r9d, [rdi]
    mov t0, #2
    adrp t1, am_said
    str t0, [t1, :lo12:am_said]
    b 12f
5:  add rdi, rdi, #AM_SIZE
    add r10d, r10d, #1
    cmp r10d, #AM_N
    b.lo 3b
    LA rdi, am_tab                  // new: the place with the least count and stamp (an
    mov edx, #0                     // empty one has 0 for both)
    mov r8, rdi
    mov r10d, #0
7:  ldr rax, [rdi]
    ldr t0, [r8]
    cmp rax, t0
    b.hs 8f
    mov r8, rdi
    mov r10d, edx
8:  add rdi, rdi, #AM_SIZE
    add edx, edx, #1
    cmp edx, #AM_N
    b.lo 7b
    ldr eax, [r8, #AM_LEN]          // 0: the place was empty
    PUSH rax
    str r9d, [r8]
    mov t0w, #1
    str t0w, [r8, #AM_CNT]
    str ecx, [r8, #AM_LEN]
    mov eax, #0
9:  ldr edx, [rsi, rax, lsl #2]
    add t0, r8, rax, lsl #2
    str edx, [t0, #AM_IDS]
    add eax, eax, #1
    cmp eax, ecx
    b.lo 9b
    POP rax
    cbz eax, 12f
    PUSH rcx                        // the place held another answer: it was given behind other
    mov ecx, r10d                   // beginnings,
    mov edx, #1
    lsl edx, edx, ecx
    mvn edx, edx
    LA rdi, am_heads
    mov ecx, #AM_HEADS
10: ldr t0w, [rdi, #AM_MASK]
    and t0w, t0w, edx
    str t0w, [rdi, #AM_MASK]
    add rdi, rdi, #AM_HSIZE
    subs ecx, ecx, #1
    b.ne 10b
    LA rdi, am_succ                 // and what followed it and what it followed says nothing of the new one
    mov ecx, #((AM_N*AM_N + AM_N*AM_N*AM_N)/8)
    mov eax, #0
    REP_STOSQ
    POP rcx
    adrp t0, am_prev
    str xzr, [t0, :lo12:am_prev]
    adrp t0, am_prev2
    str xzr, [t0, :lo12:am_prev2]
12: bl am_note
    adrp t0, am_prev                // r10 = the place of the answer: it followed am_prev,
    ldr rax, [t0, :lo12:am_prev]
    adrp t0, am_prev2               // and am_prev2 before that
    ldr rdx, [t0, :lo12:am_prev2]
    adrp t0, am_prev2
    str rax, [t0, :lo12:am_prev2]
    add rdi, r10, #1
    adrp t0, am_prev
    str rdi, [t0, :lo12:am_prev]
    cbz rax, 16f
    sub rax, rax, #1
    lsl rax, rax, #5                // the row [am_prev] of am_succ
    LA rdi, am_succ
    add rdi, rdi, rax
    bl 17f
    cbz rdx, 16f
    sub rdx, rdx, #1
    lsl rdx, rdx, #10
    LA rdi, am_succ2
    add rdi, rdi, rdx
    add rdi, rdi, rax               // the row [am_prev2][am_prev] of am_succ2
    POP x30
    b 17f
16: POP x30
    ret
17: ldrb t0w, [rdi, r10]            // count place r10 in the row at rdi; a row whose count
    add t0w, t0w, #1
    strb t0w, [rdi, r10]
    ldrb t0w, [rdi, r10]            // reaches 255 is halved.  Clobbers r8.
    cmp t0w, #255
    b.lo 19f
    mov r8d, #0
18: ldrb t0w, [rdi, r8]
    lsr t0w, t0w, #1
    strb t0w, [rdi, r8]
    add r8d, r8d, #1
    cmp r8d, #AM_N
    b.lo 18b
19: ret

# The answer in place r10 was given (r9 = am_clock) behind the beginning that this fiber's prompt has:
# noted there; a new beginning takes an empty entry or the one used longest ago.
# Clobbers rax, rdx, rdi, r8.
am_note:
    adrp t0, fb_cur
    ldr rdx, [t0, :lo12:fb_cur]
    LA rax, am_key
    ldr rax, [rax, rdx, lsl #3]
    cbz rax, 9f
    PUSH rcx
    LA rdi, am_heads
    mov r8, rdi                     // -> the one that gives way
    mov ecx, #AM_HEADS
1:  ldr t0, [rdi]
    cmp t0, rax
    b.eq 3f
    ldr edx, [rdi, #AM_LAST]
    ldr t0w, [r8, #AM_LAST]
    cmp edx, t0w
    b.hs 2f
    mov r8, rdi
2:  add rdi, rdi, #AM_HSIZE
    subs ecx, ecx, #1
    b.ne 1b
    mov rdi, r8
    str rax, [rdi]
    str wzr, [rdi, #AM_MASK]
3:  str r9d, [rdi, #AM_LAST]
    mov ecx, r10d
    mov edx, #1
    lsl edx, edx, ecx
    ldr t0w, [rdi, #AM_MASK]
    orr t0w, t0w, edx
    str t0w, [rdi, #AM_MASK]
    POP rcx
9:  ret

# From gen_next (gen.s), in the place of its load of ext_n, with the round's token in ebx:
# -> rcx = ext_n.  When the caller expects no tokens of its own, and the tokens of the
# answer so far with the round's token behind them begin a kept answer that goes on, the
# token and what follows it there are written to ext_ids and counted in rcx: gen_next
# then takes what follows the token as the drafts of the round.  Which of several: see
# the head of the file.  Clobbers rax, rdx, rsi, rdi, r8, r9, r10, r11.
am_look:
    PUSH x30
    adrp t0, ext_n
    ldr rcx, [t0, :lo12:ext_n]
    cmp rcx, #2
    b.hs 9f
    adrp t0, fb_cur
    ldr rdx, [t0, :lo12:fb_cur]
    LA rax, am_cur_n
    ldr r9, [rax, rdx, lsl #3]      // tokens so far
    cmp r9, #(AM_TOK-1)
    b.hs 9f
    lsl rdx, rdx, #6
    LA r10, am_cur
    add r10, r10, rdx               // -> them,
    str ebx, [r10, r9, lsl #2]      // and the round's token behind them (am_add notes it there
    add r9, r9, #1                  // when it is committed)
    bl am_find
    cbz rsi, 9f
    sub r9, r9, #1
    ldr ecx, [rsi, #AM_LEN]
    sub ecx, ecx, r9d               // the token and what follows it
    mov edx, ecx
    add rsi, rsi, r9, lsl #2
    add rsi, rsi, #AM_IDS
    LA rdi, ext_ids
    REP_MOVSD
    mov ecx, edx
9:  POP x30
    ret

# The kept answer that begins with the r9 tokens at r10 (0 .. AM_TOK - 1 of them) and goes
# on -> rsi, or 0 when there is none; where some of them were given behind the beginning that
# this fiber's prompt has, only those count.  -> r8 = its order (the head of the file: bits 56 to 63
# how often it followed the two answers before, 48 to 55 the answer before, 32 to 47 its
# count, below them its stamp), am_place = its place, and am_other = bits 48 to 63 of the
# highest order among the others that fit.  Clobbers rax, rdx, rdi, r11.
am_find:
    PUSH rcx
    PUSH rbx
    PUSH rbp
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    LA rax, am_key
    ldr rax, [rax, rcx, lsl #3]
    mov ebx, #0                     // the places whose answers were given behind this beginning
    cbz rax, 13f
    LA rdi, am_heads
    mov ecx, #AM_HEADS
11: ldr t0, [rdi]
    cmp t0, rax
    b.eq 12f
    add rdi, rdi, #AM_HSIZE
    subs ecx, ecx, #1
    b.ne 11b
    b 13f
12: ldr ebx, [rdi, #AM_MASK]
13: mov ebp, #0                     // 1: the best answer so far is one of them
    LA rdi, am_tab
    mov esi, #0                     // -> the best answer so far
    mov r8d, #0                     // its order
    mov edx, #0                     // the place looked at
    adrp t0, am_other
    str xzr, [t0, :lo12:am_other]
1:  ldr eax, [rdi, #AM_LEN]
    cmp rax, r9
    b.ls 4f                         // nothing follows the tokens there (or the place is empty)
    mov eax, #0
2:  cmp rax, r9
    b.hs 3f
    ldr r11d, [r10, rax, lsl #2]
    add t1, rdi, rax, lsl #2
    ldr t0w, [t1, #AM_IDS]
    cmp r11d, t0w
    b.ne 4f
    add rax, rax, #1
    b 2b
3:  mov eax, ebx                    // ebx is shifted along with the places
    and eax, eax, #1
    cmp eax, ebp
    b.lo 4f
    b.eq 30f
    mov ebp, eax                    // the first of them: what was found before does not count
    mov esi, #0
    mov r8d, #0
    adrp t0, am_other
    str xzr, [t0, :lo12:am_other]
30: mov eax, #0
    adrp t0, am_prev
    ldr r11, [t0, :lo12:am_prev]
    cbz r11, 31f
    sub r11, r11, #1
    lsl r11, r11, #5
    add r11, r11, rdx
    LA rax, am_succ
    ldrb eax, [rax, r11]            // [am_prev][the place]
    lsl rax, rax, #48
    adrp t0, am_prev2
    ldr rcx, [t0, :lo12:am_prev2]
    cbz rcx, 31f
    sub rcx, rcx, #1
    lsl rcx, rcx, #10
    add rcx, rcx, r11
    LA r11, am_succ2
    ldrb ecx, [r11, rcx]            // [am_prev2][am_prev][the place]
    lsl rcx, rcx, #56
    add rax, rax, rcx
31: ldr t0, [rdi]
    add rax, rax, t0
    cmp rax, r8
    b.lo 32f
    mov t0, rax                     // the best: the one that was it is one of the others
    mov rax, r8
    mov r8, t0
    adrp t0, am_place
    str rdx, [t0, :lo12:am_place]
    cmp rsi, #0
    mov rsi, rdi
    b.eq 4f
32: lsr rax, rax, #48
    adrp t1, am_other
    ldr t0, [t1, :lo12:am_other]
    cmp rax, t0
    b.ls 4f
    adrp t0, am_other
    str rax, [t0, :lo12:am_other]
4:  add rdi, rdi, #AM_SIZE
    lsr ebx, ebx, #1
    add edx, edx, #1
    cmp edx, #AM_N
    b.lo 1b
    POP rbp
    POP rbx
    POP rcx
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
    cbz rsi, 9f
    mov r8, rsi                     // -> the answer to take
    mov edx, #0                     // its count and stamp
    ldr r11d, [rsi, #AM_LEN]
    LA rdi, am_tab
    mov r10d, #AM_N
1:  ldr eax, [rdi, #AM_LEN]
    subs eax, eax, r11d
    b.ls 4f                         // not longer (or the place is empty)
    cmp eax, #AM_WIDE
    b.hi 4f
    sub ecx, r11d, #1               // the tokens before the last one of the expected answer
2:  subs ecx, ecx, #1
    b.mi 3f
    add t0, rsi, rcx, lsl #2
    ldr eax, [t0, #AM_IDS]
    add t1, rdi, rcx, lsl #2
    ldr t0w, [t1, #AM_IDS]
    cmp eax, t0w
    b.eq 2b
    b 4f
3:  add t0, rsi, r11, lsl #2        // and there it goes on otherwise: one that has all of the
    ldr eax, [t0, #(AM_IDS-4)]
    add t1, rdi, r11, lsl #2        // expected answer as its beginning is no JSON object
    ldr t0w, [t1, #(AM_IDS-4)]
    cmp eax, t0w
    b.eq 4f
    ldr rax, [rdi]
    cmp rax, rdx
    b.ls 4f
    mov rdx, rax
    mov r8, rdi
4:  add rdi, rdi, #AM_SIZE
    subs r10d, r10d, #1
    b.ne 1b
    mov rsi, r8
9:  ret

# What the kept answer at rsi has behind its first rcx tokens, written to rdi.
# -> rax = the number of those tokens.  Clobbers rcx, rsi, rdi.
am_rest:
    ldr eax, [rsi, #AM_LEN]
    sub rax, rax, rcx
    add rsi, rsi, rcx, lsl #2
    add rsi, rsi, #AM_IDS
    mov rcx, rax
    REP_MOVSD
    ret

# What the fiber wrote so far is no answer (its client left, fl_done in zzchat.s): nothing of it is kept.
# Clobbers rax, rdx.
am_drop:
    adrp t0, fb_cur
    ldr rdx, [t0, :lo12:fb_cur]
    LA rax, am_cur_n
    str xzr, [rax, rdx, lsl #3]
    ret

# From gen_next (gen.s), in the place of its two calls of corp_add, with its arguments
# (rsi = the tokens that are committed, rcx = their number): they are counted for the
# fiber's answer, the first AM_TOK of an answer are noted, and corp_add follows.
# Clobbers what corp_add clobbers.
am_add:
    adrp t0, fb_cur
    ldr rdx, [t0, :lo12:fb_cur]
    LA rax, am_cur_n
    ldr r8, [rax, rdx, lsl #3]
    add r9, r8, rcx
    str r9, [rax, rdx, lsl #3]
    lsl rdx, rdx, #6
    LA rdi, am_cur
    add rdi, rdi, rdx
    mov eax, #0
1:  cmp r8, #AM_TOK
    b.hs 2f
    cmp rax, rcx
    b.hs 2f
    ldr edx, [rsi, rax, lsl #2]
    str edx, [rdi, r8, lsl #2]
    add r8, r8, #1
    add rax, rax, #1
    b 1b
2:  b corp_add
