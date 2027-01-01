# AArch64.  Written by tools/a64/port.py from src/zpark.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The kept conversations: which one gives way, how many there are, and what else about them
# came after the code of gen.s had its place.
#
# park_alloc   memory for the places that the option -c allows
# park_keep    the place for the current sequence, by the rule below
# park_leave   the same when a kept sequence is about to come back
# park_room    the bound on the memory of all places together
# park_begin   what a chat request does before its prompt is matched: park_switch, and room for
# its own caches where several long requests run at once
# park_ahead   the second half of it, also before a copy of another fiber's sequence
# run_seen     before a sequence is kept: what the caches of the fibers hold by now
# park_write   keep_write, with room for the copy it makes
# park_quit    the end of a request of a fiber but the first: gen_park, and memory given back
# park_head    of a file with more sequences than places the oldest are passed over
# park_seq     a sequence of the file whose tables no sequence has is left out
# keep_stop    at the end of the server: the file is written only when it is not current
# lossy_id     -q in the id that the file of kept sequences carries
# set_copy     the large part of state_save and state_restore, on all threads
#
# The copying itself (park_fill, park_load) and the file (keep_write, keep_read) are in
# gen.s, which reaches this file through instructions that take the place of others of the
# same length (docs/agent-engineering.md, Code placement).  The variables are in zvars, as
# those of the other z*.s files.
#
# Which sequence gives way.  Many requests are short (a title, a summary, a check) and come
# once, between the turns of conversations of 60,000 tokens.  With "the oldest gives way"
# they push out the long ones, whose reading costs minutes, while a short one is read again
# in less than a minute.  So the oldest one below KEEP_SHORT tokens goes first, and the
# oldest of all only when there is none.  tools/keep_sim.py plays saved requests through such
# rules: of 2,247 prompts of six days this one, its "short", reads 10.3 million tokens where
# the engine before it read 12.1 (D93).
#
# Of the short ones the last to go is one of KEEP_OWN tokens or more with a beginning of its own: no
# other kept sequence, and not the one that is about to be kept, has the same first KEEP_SAME tokens.
# Requests of one kind begin alike (the system message), and any one of them that is kept
# serves the next one of its kind.  By age alone twenty of one kind push out the only one of
# another, and that kind is read from its start each time (D141).  A long one never gives way
# for it.  And it is passed over KEEP_OVER times at the most, then its age counts again: what was
# asked once and never again would else hold its place for good, and of four places three
# would be left to all others.
#
# What a new long prompt had read when it first gave way (feed_check in http.s) is most often
# a short one too, and there is no mark that keeps it: it is newer than the short ones kept before it, so it goes
# when the others are long.  A mark would push out a long one then, 4,096 tokens to 262,144
# that may be asked for again, to save less than 4,096.
#
# How much memory they hold.  A place is address space for MAX_CTX tokens, and what a long
# sequence once filled stays in use when a short one takes its place.  One conversation
# of 250,000 tokens moves from place to place between other requests until each of them
# holds 6 GB of caches.  So there is a bound for all places together, the one the engine
# had when a sequence ended at KEEP_FULL tokens: a place and the spare one hold the caches
# of that many each.  Sequences that are no longer than that never reach it (D100).
#
# The caches of the fibers are bounded by MAX_CTX alone.  What all together hold beyond
# 2 * KEEP_FULL tokens is taken from the places: one conversation of any length beside a short one
# costs them little or nothing, two near the limit cost 262,144 tokens, and so do four of 131,072.
# So the caches of all, running and kept, stay within what they could use with two sequences, none longer than
# KEEP_FULL, as long as the running ones have no more than KEEP_FULL * (places + 1) tokens
# together: two always with -c 3 or more.  The bound does not go below MAX_CTX, because a
# sequence that is not kept when it gives way is read again from its start (D104, D165).
.include "defs.inc"

.equ KEEP_SHORT, 4096               // tokens: a kept sequence below this gives way first
.equ KEEP_OWN, 1024                 // tokens: a short one from here on goes last when it alone begins
.equ KEEP_SAME, 256                 // with its first so many (behind them the first checkpoint lies)
.equ KEEP_OVER, 4                   // so many times, then by its age
.equ KEEP_FULL, 131072              // tokens a place, and the spare one, stand for in the bound of park_room
.equ RUN_NEW, 32768                 // tokens of an answer that room is made for when its request
# begins; a longer one takes the memory without asking
.equ KEEP_N, 4                      // the places without -c

.section zvars,"aw",@nobits
.balign 8
.globl n_park, park_n, park_age, park_mem, parked_pos
n_park:
    .skip 8                         // -c: the places in use, 1 .. N_PARK; 0 = not given, until
# gen_init makes it KEEP_N
# Of every place, 0 .. n_park-1, and of place N_PARK, which holds a sequence only inside
# park_write (the copy of the current one) and between park_leave and park_load.  At all
# other times its length is 0, and park_room counts on that: keep_write leaves it set, so it
# is to be called through park_write.
park_n:
    .skip N_PARK*8+8                // length of the sequence, 0 = none (always 0 from n_park to N_PARK-1)
park_age:
    .skip N_PARK*8+8                // ck_clock when it was kept
park_mem:
    .skip N_PARK*8+8                // its memory, see PK_IDS in gen.s
park_over:
    .skip N_PARK*8                  // how often a younger one gave way in its place (park_own)
parked_pos:
    .skip N_PARK*8+8                // the prompt end its logits belong to, 0 = none
park_hw:
    .skip N_PARK*8+8                // tokens whose caches the memory of the place may hold pages for
run_hw:
    .skip FB_N*8                    // of each fiber: tokens its caches have, or will have when the
# request that runs has its answer (RUN_NEW)
.globl park_most, run_hw, park_hw
park_most:
    .skip 8                         // not 0: in the place of (n_park + 1) * KEEP_FULL (tests)

.text
    NAMED s_current, "inferasm: no chat request since the start or the last writing: the file of kept conversations is not written\n"
    MSG_IN
s_tables:
    .ascii "inferasm: a conversation in the file of kept conversations has ids or checkpoints that none can have: it is left out\n"
.equ s_tables_n, . - s_tables
    MSG_OUT
    MSG_IN
s_noroom:
    .ascii "inferasm: a conversation is not kept: with the one that comes back it is longer than -c allows memory for\n"
.equ s_noroom_n, . - s_noroom
    MSG_OUT

.globl park_begin, park_ahead, park_back, park_need, run_seen
.globl park_alloc, park_keep, park_leave, park_head, park_seq, park_count, keep_stop, lossy_id, set_copy

# From gen_init, in the place of its call of alloc: the memory of place rbx (0 .. N_PARK),
# rdi bytes -> rax, or 0 for a place that -c leaves out.  It is address space until a
# sequence is kept there.  The first call settles n_park.  Clobbers as alloc.
.balign 4
park_alloc:
    adrp t1, n_park
    ldr t0, [t1, :lo12:n_park]
    cbnz t0, 1f
    mov t0, #KEEP_N
    adrp t1, n_park
    str t0, [t1, :lo12:n_park]
1:  adrp t1, n_park
    ldr t0, [t1, :lo12:n_park]
    cmp rbx, t0
    b.lo alloc
    cmp rbx, #N_PARK
    b.eq alloc
    mov eax, #0
    ret

# -> rax = tokens the caches of all fibers have or will have.  Clobbers rcx.
run_sum:
    PUSH rdx
    LA rdx, run_hw
    mov eax, #0
    mov ecx, #0
1:  ldr t0, [rdx, rcx, lsl #3]
    add rax, rax, t0
    add ecx, ecx, #1
    cmp ecx, #FB_N
    b.lo 1b
    POP rdx
    ret

# From park_switch, before the kept sequence in place rbx comes back (rbx = -1: none does,
# a new one begins).  Keeps the current sequence.  When every place is taken, the one
# coming back moves to place N_PARK first (-> rbx says so), which leaves its own
# to the current one: the two change places, and no third one gives way.  Clobbers all
# caller-saved registers.
park_leave:
    PUSH x30
    mov r10, rbx
    cmn rbx, #1
    b.eq park_but
    LA rdx, park_n
    mov ecx, #0
1:  ldr t0, [rdx, rcx, lsl #3]
    cbz t0, park_but                // a place is free
    add ecx, ecx, #1
    adrp t1, n_park
    ldr t0, [t1, :lo12:n_park]
    cmp rcx, t0
    b.lo 1b
    ldr rax, [rdx, rbx, lsl #3]
    str rax, [rdx, #(N_PARK*8)]
    str xzr, [rdx, rbx, lsl #3]
    LA rdx, park_mem                // the two places exchange their memory
    ldr rax, [rdx, rbx, lsl #3]
    ldr rcx, [rdx, #(N_PARK*8)]
    str rax, [rdx, #(N_PARK*8)]
    str rcx, [rdx, rbx, lsl #3]
    LA rdx, park_hw                 // and what of it is in use
    ldr rax, [rdx, rbx, lsl #3]
    ldr rcx, [rdx, #(N_PARK*8)]
    str rax, [rdx, #(N_PARK*8)]
    str rcx, [rdx, rbx, lsl #3]
    LA rdx, parked_pos              // (its age is of no use any more)
    ldr rax, [rdx, rbx, lsl #3]
    str rax, [rdx, #(N_PARK*8)]
    cbz rax, 2f
    adrp t0, n_vocab                // the logits of its prompt end lie by place
    ldr rcx, [t0, :lo12:n_vocab]
    lsl rax, rcx, #2
    mov rsi, rax
    mul rsi, rsi, rbx
    mov rdi, rax
    lsl rdi, rdi, #4                // * N_PARK
    adrp t1, parked_logits
    ldr t0, [t1, :lo12:parked_logits]
    add rsi, rsi, t0
    adrp t1, parked_logits
    ldr t0, [t1, :lo12:parked_logits]
    add rdi, rdi, t0
    REP_MOVSD
2:  mov ebx, #N_PARK
# fall through
# Keep the current sequence: in a free place, else in that of the oldest kept one below
# KEEP_SHORT tokens (of those with a beginning of their own, park_own, only when there is no
# other), else in that of the oldest.  Clobbers all caller-saved registers.
    b .Lpark_keep_in
park_keep:
    PUSH x30
.Lpark_keep_in:
    mov r10, #-1
park_but:
                                    // r10 = a place that must not give way, -1 = none
    LA rsi, park_n
    LA r8, park_age
    mov rdx, #-1                    // the smallest rank so far, and its place
    mov edi, #0
    mov ecx, #0
1:  ldr rax, [rsi, rcx, lsl #3]
    cbz rax, 4f
    cmp rax, #4096
    ldr rax, [r8, rcx, lsl #3]      // its rank: the age, behind all short ones when it is long,
    b.lo 21f
    orr rax, rax, #0x8000000000000000
    b 2f
21: bl park_own                     // behind the other short ones when it alone begins as it does
    b.hs 2f
    orr rax, rax, #0x4000000000000000
2:  cmp rax, rdx
    b.hs 3f
    mov rdx, rax
    mov rdi, rcx
3:  add ecx, ecx, #1
    adrp t1, n_park
    ldr t0, [t1, :lo12:n_park]
    cmp rcx, t0
    b.lo 1b
    and rdx, rdx, #0xbfffffffffffffff
    LA r11, park_over               // the short ones that are older were passed over
    mov ecx, #0
31: ldr t0, [rsi, rcx, lsl #3]
    cmp t0, #4096
    b.hs 32f
    ldr t0, [r8, rcx, lsl #3]
    cmp t0, rdx
    ldr t0, [r11, rcx, lsl #3]
    cinc t0, t0, lo
    str t0, [r11, rcx, lsl #3]
32: add ecx, ecx, #1
    adrp t1, n_park
    ldr t0, [t1, :lo12:n_park]
    cmp rcx, t0
    b.lo 31b
    mov rcx, rdi
4:  mov rdi, rcx
    LA r11, park_over
    str xzr, [r11, rdi, lsl #3]
    str xzr, [rsi, rdi, lsl #3]
    adrp t0, seq_n
    ldr rsi, [t0, :lo12:seq_n]
    PUSH rdi
    bl park_room
    POP rdi
    b.lo 199f
    POP x30
    b park_fill
199:
# the two are longer than the bound: the one
    mov edi, #2                     // that comes back stays, this one is read again if it is
    LA rsi, s_noroom                // asked for
    mov edx, #s_noroom_n
    SYSCALL SYS_write
    POP x30
    ret

# Has the sequence in place rcx (rsi = park_n) KEEP_OWN tokens or more, was it passed over fewer than
# KEEP_OVER times, and has no other place and not the current sequence the same first
# KEEP_SAME tokens?  -> CF = 1: so it is.
# Clobbers r9, r11.
park_own:
    PUSH x30
    ldr t0, [rsi, rcx, lsl #3]
    cmp t0, #KEEP_OWN
    b.lo 11f
    LA r9, park_over
    ldr t0, [r9, rcx, lsl #3]
    cmp t0, #KEEP_OVER
    b.lo 1f
11: cmp xzr, xzr
    POP x30
    ret
1:  PUSH rax
    PUSH rdi
    LA rax, park_mem
    ldr r9, [rax, rcx, lsl #3]      // (the ids come first: PK_IDS = 0)
    LA rdi, seq
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    cmp t0, #KEEP_SAME
    b.lo 2f
    bl park_same
    b.eq 8f
2:  mov r11d, #0                    // the places
3:  cmp r11, rcx
    b.eq 4f
    ldr t0, [rsi, r11, lsl #3]
    cmp t0, #KEEP_SAME
    b.lo 4f                         // (a free one too)
    ldr rdi, [rax, r11, lsl #3]
    bl park_same
    b.eq 8f
4:  add r11d, r11d, #1
    adrp t1, n_park
    ldr t0, [t1, :lo12:n_park]
    cmp r11, t0
    b.lo 3b
    cmn xzr, xzr
    b 9f
8:  cmp xzr, xzr
9:  POP rdi
    POP rax
    POP x30
    ret
# -> ZF = 1: the ids at rdi and r9 are the same, KEEP_SAME of them.  Clobbers nothing else.
park_same:
    PUSH rax
    PUSH rcx
    mov ecx, #0
1:  ldr eax, [r9, rcx, lsl #2]
    ldr t0w, [rdi, rcx, lsl #2]
    cmp eax, t0w
    b.ne 2f
    add ecx, ecx, #1
    cmp ecx, #KEEP_SAME
    b.lo 1b                         // (ZF = 1 at the end)
2:  POP rcx
    POP rax
    ret

# Room for rsi tokens in the empty place rdi: all places together, the spare one too, use
# the memory of (n_park + 1) * KEEP_FULL tokens at the most.  First what earlier, longer
# sequences left behind goes back to the system, then kept ones give way: the oldest of
# KEEP_SHORT tokens or more, for the short ones hold next to nothing.  r10 = a place that
# stays.  -> CF = 1: no room.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r11.
park_room:
    PUSH x30
    LA r8, park_hw
    ldr t0, [r8, rdi, lsl #3]
    cmp t0, rsi
    b.hs 9f                         // its memory is in use so far (CF = 0)
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12, rdi
    LA r9, park_n
    ldr t0, [r8, rdi, lsl #3]
    PUSH t0
    str rsi, [r8, rdi, lsl #3]
    bl park_limit
    mov rax, rsi                    // with the one that stays (in place r10, or in the spare one:
    ldr t0, [r9, #(N_PARK*8)]       // park_leave) it is too much: then nobody gives way for it
    add rax, rax, t0
    cmn r10, #1
    b.eq 11f
    ldr t0, [r9, r10, lsl #3]
    add rax, rax, t0
11: cmp r13, rax
    b.lo 8f                         // (CF = 1)
    bl park_shrink
8:  POP rax
    b.hs 81f
    str rax, [r8, r12, lsl #3]      // not filled: what was in use there is as before
81: POP r13
    POP r12
    POP rbx
9:  POP x30
    ret

# -> r13 = tokens that all places together may hold caches for.  Clobbers rax, rcx.
park_limit:
    PUSH x30
    adrp t0, park_most
    ldr r13, [t0, :lo12:park_most]
    cbnz r13, 1f
    adrp t0, n_park
    ldr r13, [t0, :lo12:n_park]
    add r13, r13, #1
    lsl r13, r13, #17
1:  bl run_sum                      // less what the fibers have beyond the caches of 2 * KEEP_FULL
    mov t0, #(2*KEEP_FULL)          // tokens, taken together (as many as when there were two)
    subs rax, rax, t0
    b.ls 2f
    mov ecx, #MAX_CTX               // but room for one sequence
    cmp rcx, r13
    csel rcx, r13, rcx, hi
    sub r13, r13, rax
    cmp r13, rcx
    csel r13, rcx, r13, lt
2:  POP x30
    ret

# Memory goes back until all places together use that of r13 tokens at the most (park_room says
# in which order).  r12 = the place that is to be filled, -1 = none; r10 = a place that stays,
# -1 = none; r8 = park_hw, r9 = park_n.  -> CF = 1: nothing is left that could give way.
# Clobbers rax, rbx, rcx, rdx, rsi, rdi, r11.
park_shrink:
12: PUSH x30
.Lpark_shrink_in:
    mov eax, #0
    mov ecx, #0
2:  ldr t0, [r8, rcx, lsl #3]
    add rax, rax, t0
    add ecx, ecx, #1
    cmp ecx, #(N_PARK+1)
    b.lo 2b
    cmp r13, rax
    b.hs 8f                         // (CF = 0)
    mov ebx, #0                     // a place with more in use than its sequence has
3:  cmp rbx, r12
    b.eq 4f
    ldr rdx, [r9, rbx, lsl #3]
    ldr t0, [r8, rbx, lsl #3]
    cmp t0, rdx
    b.hi 7f
4:  add ebx, ebx, #1
    cmp ebx, #(N_PARK+1)
    b.lo 3b
    mov rdx, #-1                    // none: a sequence gives way
    mov rbx, rdx
    mov ecx, #0
5:  ldr rax, [r9, rcx, lsl #3]
    cbz rax, 6f
    cmp rcx, r10
    b.eq 6f
    cmp rax, #4096
    LA rax, park_age
    ldr rax, [rax, rcx, lsl #3]
    b.hs 51f
    orr rax, rax, #0x8000000000000000
51: cmp rax, rdx
    b.hs 6f
    mov rdx, rax
    mov rbx, rcx
6:  add ecx, ecx, #1
    adrp t1, n_park
    ldr t0, [t1, :lo12:n_park]
    cmp rcx, t0
    b.lo 5b
    mov edx, #0
    cmn rbx, #1
    b.ne 71f
    cmn xzr, xzr
    b 8f
71: str rdx, [r9, rbx, lsl #3]
7:  ldr rax, [r8, rbx, lsl #3]      // place rbx goes back to the caches of rdx tokens
    str rdx, [r8, rbx, lsl #3]
    bl park_end
    mov rsi, rax
    mov rax, rdx
    bl park_end
    mov rdi, rax
    sub rsi, rsi, rax
    mov edx, #4                     // MADV_DONTNEED
    SYS_MADVISE
    b .Lpark_shrink_in
8:  POP x30
    ret

# The fiber that runs will have caches for rsi tokens: the places give up what the bound asks for
# now, before they are filled.  Caches that another fiber has for no sequence any more go
# back first.  r10 = a place that stays, -1 = none.  Clobbers all caller-saved
# registers.
park_need:
    PUSH x30
.Lpark_need_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    mov ecx, #MAX_CTX
    cmp rsi, rcx
    csel rsi, rcx, rsi, hi
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    LA rax, run_hw
    ldr t0, [rax, rcx, lsl #3]
    cmp t0, rsi
    b.hs 1f
    str rsi, [rax, rcx, lsl #3]
1:  PUSH r10
    bl run_idle
    POP r10
    bl park_limit
    LA r8, park_hw
    LA r9, park_n
    mov r12, #-1
    bl park_shrink
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Before the current sequence is kept: an answer may have been longer than RUN_NEW, and what
# park_room gives out is the less the more the caches of this fiber hold.  Then run_idle.
# Clobbers all caller-saved registers.
run_seen:
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    LA rdx, run_hw
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    ldr t0, [rdx, rcx, lsl #3]
    cmp t0, rax
    b.hs run_idle
    str rax, [rdx, rcx, lsl #3]
# fall through
# When the fibers together have too much: caches that others have for nothing go back, those of
# one fiber after the other as long as it is too much.  (park_quit left them those of KEEP_FULL
# tokens at the most.)  Clobbers all caller-saved registers.
run_idle:
    PUSH x30
    adrp t1, fb_on
    ldr t0, [t1, :lo12:fb_on]
    cbz t0, 9f
    PUSH rbx
    mov ebx, #0
1:  bl run_sum
    cmp rax, #262144
    b.ls 3f
    adrp t1, fb_cur
    ldr t0, [t1, :lo12:fb_cur]
    cmp rbx, t0
    b.eq 2f
    LA rax, run_hw
    ldr t0, [rax, rbx, lsl #3]
    cbz t0, 2f
    LA rdx, fb_state
    ldr t0, [rdx, rbx, lsl #3]      // it has a request
    cbnz t0, 2f
    LA rdx, fb_at
    ldr rcx, [rdx, rbx, lsl #3]
    LA rdx, seq_n                   // it has a sequence (its fbss lies in a slot, fiber.s)
    LA rdi, __start_fbss
    sub rdx, rdx, rdi
    LA rdi, fb_twin_b
    ldr t0, [rdi, rcx, lsl #3]
    add rdx, rdx, t0
    ldr t0, [rdx]
    cbnz t0, 2f
    str xzr, [rax, rbx, lsl #3]
    LA rdx, fb_mc
    ldr rax, [rdx, rcx, lsl #3]
    adrp t0, mc_at
    str rax, [t0, :lo12:mc_at]
    bl model_swap                   // its caches in the place of the own ones, and back
    mov eax, #0
    bl run_tail
    bl model_swap
2:  add ebx, ebx, #1
    adrp t1, fb_most
    ldr t0, [t1, :lo12:fb_most]
    cmp rbx, t0
    b.lo 1b
3:  POP rbx
9:  POP x30
    ret

# From park_switch (gen.s), in the place of its call of park_load: room in the caches of this
# fiber for the kept sequence in place rdi, which is not to give way for itself; then
# park_load.  Clobbers all caller-saved registers.
park_back:
    PUSH x30
    PUSH rdi
    LA rax, park_n
    ldr rsi, [rax, rdi, lsl #3]
    mov r10, rdi
    bl park_need
    POP rdi
    POP x30
    b park_load

# From sv_switch (zserve.s), in the place of park_switch, with its arguments and its result:
# park_switch, and then room for the prompt and RUN_NEW tokens of its answer.  Where the
# caches of the first fiber are still in use from an earlier, longer sequence, what lies behind
# KEEP_FULL goes back (for the other fibers park_quit has done that).
# -> rax as park_switch.  Clobbers all caller-saved registers.
park_begin:
    PUSH x30
    PUSH rsi
    PUSH rdx
    PUSH rcx
    bl run_seen
    POP rcx
    POP rdx
    POP rsi
    PUSH rdx
    bl park_switch
    POP rdx
    PUSH rax
    adrp t0, seq_n                  // (what the prompt does not share with it is still there)
    ldr rcx, [t0, :lo12:seq_n]
    bl park_ahead
    POP rax
    POP x30
    ret
# Also from sv_switch, before it copies another fiber's sequence: room in the caches of this
# fiber for a prompt of rdx tokens and its answer; rcx = the tokens in them that are still
# in use.  Clobbers all caller-saved registers.
park_ahead:
    PUSH x30
    mov eax, #RUN_NEW
    adrp t1, max_new
    ldr t0, [t1, :lo12:max_new]
    cmp rax, t0
    adrp t1, max_new
    ldr t0, [t1, :lo12:max_new]
    csel rax, t0, rax, hi
    add rdx, rdx, rax
    cmp rdx, rcx
    csel rdx, rcx, rdx, lo
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    LA rax, run_hw
    cmp rdx, #131072
    b.hi 1f
    ldr t0, [rax, rcx, lsl #3]
    cmp t0, #131072
    b.ls 1f
    mov t0, #KEEP_FULL
    str t0, [rax, rcx, lsl #3]
    PUSH rdx
    mov eax, #KEEP_FULL
    bl run_tail
    POP rdx
1:  mov rsi, rdx
    mov r10, #-1
    b .Lpark_need_in
# rax = tokens -> rax = the first page behind their caches in place rbx.  Clobbers rcx.
park_end:
    add rcx, rax, #3
    lsr rcx, rcx, #2
    lsl rcx, rcx, #9
    lsl rax, rax, #11
    add rax, rax, rcx
    mov t0, #11
    mul rax, rax, t0
    LA rcx, park_mem
    ldr t0, [rcx, rbx, lsl #3]
    add rax, rax, t0
    adrp t1, pk_ctx
    ldr t0, [t1, :lo12:pk_ctx]
    add rax, rax, t0
    add rax, rax, #4095
    and rax, rax, #0xfffffffffffff000
    ret

# From http.s when the server was idle for the time of -K, in the place of its call of
# keep_write, and from keep_stop: keep_write, with room for the copy it makes in the spare
# place, which is of no use afterwards.  Clobbers all caller-saved registers.
.globl park_write, park_room, park_quit
.globl park_limit, park_hw          // zzsys.s
park_write:
    PUSH x30
.Lpark_write_in:
    adrp t1, keep_path
    ldr t0, [t1, :lo12:keep_path]
    cbz t0, 9b
    bl run_seen
    adrp t0, seq_n
    ldr rsi, [t0, :lo12:seq_n]
    cmp rsi, #256
    b.lo 1f
    mov edi, #N_PARK
    adrp t0, park_n+N_PARK*8
    str xzr, [t0, :lo12:park_n+N_PARK*8]
    mov r10, #-1
    bl park_room
1:  bl keep_write
    adrp t0, park_n+N_PARK*8
    str xzr, [t0, :lo12:park_n+N_PARK*8]
    POP x30
    ret

# From http.s when a request of a fiber but the first has ended, in the place of its call of
# gen_park: gen_park, after which the fiber has no sequence, and then the memory of its
# caches from position KEEP_FULL on goes back to the system, or all of it when the fibers
# together have more than the caches of 2 * KEEP_FULL tokens, whose room the places would have to give.  (The memory was used
# only when the sequence was longer; otherwise the 33 calls find nothing.)  The first fiber keeps its
# caches: its sequence stays.  Clobbers all caller-saved registers.
park_quit:
    PUSH x30
    bl run_seen
    bl gen_park
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    LA rdx, run_hw
    mov eax, #KEEP_FULL
    ldr t0, [rdx, rcx, lsl #3]
    cmp t0, rax
    b.ls 1f
    str rax, [rdx, rcx, lsl #3]
1:  PUSH rax
    PUSH rcx
    bl run_sum
    mov rsi, rax
    POP rcx
    POP rax
    cmp rsi, #262144
    b.ls .Lrun_tail_in
    mov eax, #0
    str rax, [rdx, rcx, lsl #3]
# fall through
# The caches of the fiber that runs go back to the system from position rax (a multiple of
# 8) on.  Clobbers all caller-saved registers.
    b .Lrun_tail_in
run_tail:
    PUSH x30
.Lrun_tail_in:
    PUSH rbx
    PUSH r12
    mov r12, rax
    mov ebx, #(3*8)                 // the full-attention blocks 3, 7, .. 39, then the MTP block 40
1:  LA rax, st_a
    ldr rdi, [rax, rbx]
    mov eax, #1024                  // bytes a position
    bl 4f
    LA rax, st_b
    ldr rdi, [rax, rbx]
    mov eax, #1024
    bl 4f
    LA rax, st_p
    ldr rdi, [rax, rbx]
    mov eax, #(512/4)
    bl 4f
    cmp ebx, #(40*8)
    b.eq 3f
    add ebx, ebx, #(4*8)
    cmp ebx, #(40*8)
    b.lo 1b
    mov ebx, #(40*8)
    b 1b
3:  POP r12
    POP rbx
    POP x30
    ret
4:
                                    // a cache
    cbz rdi, 5f
    mov esi, #MAX_CTX
    sub rsi, rsi, r12
    mul rsi, rsi, rax
    mul rax, rax, r12
    add rdi, rdi, rax
    mov edx, #4                     // MADV_DONTNEED
    SYS_MADVISE
5:  ret

# From keep_read (gen.s), in the place of its call of keep_head, when the 64 bytes in front
# of rdi are the header of the file: keep_head, and then, when the header is right and the
# file has more sequences than there are places, reads the oldest ones past, into the
# memory of place N_PARK, and lowers the number in the header, so that keep_read finds as
# many as there are places, the newest ones.  A file that ends inside them, or states a
# length that no sequence has, gets a header that keep_read refuses, as it refuses more
# than N_PARK + 1 sequences.  Clobbers all caller-saved registers.
park_head:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rbx, rdi
    bl keep_head
    sub rsi, rbx, #64
    mov rdi, rbx
    mov ecx, #7
    REPE_CMPSQ
    b.ne 9f
    ldr r15, [rbx, #-8]             // the number of sequences
    cmp r15, #(N_PARK+1)
    b.hi 9f
    adrp t1, n_park
    ldr t0, [t1, :lo12:n_park]
    subs r15, r15, t0
    b.ls 9f
    LA rax, park_mem
    ldr r13, [rax, #(N_PARK*8)]
1:  add rsi, rbx, #56               // (the last field of keep_head: not looked at any more)
    mov edx, #8
    mov r10d, #0
    bl keep_io
    cbnz rax, 8f
    ldr r12, [rbx, #56]
    sub rax, r12, #1
    cmp rax, #262144
    b.hs 8f
    mov edi, #N_PARK
    mov rsi, r12
    mov r10, #-1
    bl park_room
    mov r10d, #0
    bl keep_seq
    cbnz rax, 8f
    ldr t0, [rbx, #-8]
    sub t0, t0, #1
    str t0, [rbx, #-8]
    subs r15, r15, #1
    b.ne 1b
    b 9f
8:  ldr t0, [rbx, #-64]
    mvn t0, t0
    str t0, [rbx, #-64]
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# From keep_read (gen.s), in the place of its call of keep_seq: keep_seq, and then a look at
# what was read into the place (r13 = its memory, r12 = the length): every id is one of the
# vocabulary; a checkpoint in use lies at 1 .. length, no two at the same position, their
# ages are numbers a clock of checkpoints reaches, and a later position has a later age, as
# ck_take and gen_rewind leave them.  Where that does not hold the place stays empty -> r12 = 0,
# no checkpoint (so that keep_read takes no age from them), and a line on stderr; the
# sequences after it are read as always.  The states and the caches are not looked at: they
# are gigabytes of floats, and the two ids at the end of a state only go into a hash whose
# remainder is a row (ple_gather in model.s).  The form of the file is the same as before.
# -> rax = 0 or -1, as keep_seq.  Clobbers all caller-saved registers and r14.
.equ CLOCK_BITS, 48
park_seq:
    PUSH x30
    mov rdi, rcx                    // (the place, from keep_read)
    mov rsi, r12
    mov r10, #-1
    bl park_room
    mov r10d, #0
    bl keep_seq
    cbnz rax, 9f
    adrp t0, n_vocab
    ldr rdx, [t0, :lo12:n_vocab]
    mov ecx, #0
1:  ldr eax, [r13, rcx, lsl #2]     // (the ids come first: PK_IDS = 0)
    cmp rax, rdx
    b.hs 7f
    add rcx, rcx, #1
    cmp rcx, r12
    b.lo 1b
    mov esi, #1048576               // rsi = the positions, rdi = the ages behind them
    add rsi, rsi, r13
    mov edi, #16
    add rdi, rsi, rdi, lsl #3
    mov r11, #6917529027641081856   // an age without its two marks
    mvn r11, r11
    mov ecx, #0
2:  ldr rax, [rsi, rcx, lsl #3]
    cmn rax, #1
    b.eq 5f
    sub rdx, rax, #1
    cmp rdx, r12
    b.hs 7f
    ldr r9, [rdi, rcx, lsl #3]
    and r9, r9, r11
    mov rdx, r9
    lsr rdx, rdx, #CLOCK_BITS
    cmp rdx, #0
    b.ne 7f
    mov edx, #0                     // against those before it in the table
3:  cmp rdx, rcx
    b.hs 5f
    ldr r10, [rsi, rdx, lsl #3]
    cmn r10, #1
    b.eq 4f
    ldr r8, [rdi, rdx, lsl #3]
    and r8, r8, r11
    subs r10, r10, rax
    b.eq 7f
    subs r8, r8, r9
    b.eq 7f
    eor r10, r10, r8                // the two differences have the same sign
    cmp r10, #0
    b.mi 7f
4:  add rdx, rdx, #1
    b 3b
5:  add rcx, rcx, #1
    cmp rcx, #16
    b.lo 2b
6:  mov eax, #0
9:  POP x30
    ret
7:  mov edi, #1048576
    add rdi, rdi, r13
    mov rax, #-1
    mov ecx, #16
    REP_STOSQ
    mov r12d, #0
    mov edi, #2
    LA rsi, s_tables
    mov edx, #s_tables_n
    SYSCALL SYS_write
    b 6b

# From keep_read, in the place of its call of out_u64: the number of sequences that are kept
# now, without those that park_seq left out.  Clobbers as out_u64.
park_count:
    LA rdx, park_n
    mov eax, #0
    mov ecx, #0
1:  ldr t0, [rdx, rcx, lsl #3]      // CF: none in this place
    cmp t0, #1
    cset t0, hs
    cmp xzr, t0
    cinc rax, rax, lo
    add ecx, ecx, #1
    cmp ecx, #N_PARK
    b.lo 1b
    b out_u64

# From http.s when the server ends: keep_write, but not when no chat request ran since the
# start or, by -K, since the file was written (keep_dirty = 0): the server then has nothing
# that the file lacks, and a stop need not wait for some gigabytes.  A file that keep_read
# refused (another model, another -q) stays too, and where there is none none is made.
# Clobbers all caller-saved registers.
keep_stop:
    PUSH x30
    adrp t1, keep_dirty
    ldr t0, [t1, :lo12:keep_dirty]
    cbnz t0, .Lpark_write_in
    adrp t1, keep_path
    ldr t0, [t1, :lo12:keep_path]
    cbz t0, 1f
    LA rsi, s_current
    bl out_cstr
    POP x30
    b out_flush
1:  POP x30
    ret

# From hp_check (zhparam.s), behind the loading of every file: the states that a model with
# coarser weights (-q) computed are not those of the model in its file, so the id that the
# file of kept sequences carries depends on -q.  Without -q it stays as it was.
# Clobbers rax, rcx.
lossy_id:
    adrp t0, lossy_bits
    ldr rax, [t0, :lo12:lossy_bits]
    cbz rax, 1f
    LA t1, gguf_id
    ldr t0, [t1]
    movz t2, #0x4243
    movk t2, #0xf, lsl #16
    mul rcx, t0, t2
    eor rcx, rcx, rax
    LA t0, gguf_id
    str rcx, [t0]
1:  ret

# From state_save and state_restore (model.s), in the place of a rep movsq: SET_SIZE bytes
# from rsi to rdi by par_copy.  -> rsi, rdi behind them.  Clobbers all other caller-saved
# registers; what calls the two (ck_take, park_fill, park_load, gen_rewind, the command
# gen2, and through ck_take gen_feed, ck_end and chat.s) keeps its values in rbx, r12 - r15
# and on the stack.
set_copy:
    PUSH x30
    PUSH rsi
    PUSH rdi
    movz ecx, #0x8000
    movk ecx, #0x3f1, lsl #16
    bl par_copy
    POP rdi
    POP rsi
    movz t0, #0x8000
    movk t0, #0x3f1, lsl #16
    add rdi, rdi, t0
    movz t0, #0x8000
    movk t0, #0x3f1, lsl #16
    add rsi, rsi, t0
    POP x30
    ret
