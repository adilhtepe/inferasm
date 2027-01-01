# The kept conversations: which one gives way, how many there are, and what else about them
# came after the code of gen.s had its place.
#
#   park_alloc   memory for the places that the option -c allows
#   park_keep    the place for the current sequence, by the rule below
#   park_leave   the same when a kept sequence is about to come back
#   park_room    the bound on the memory of all places together
#   park_begin   what a chat request does before its prompt is matched: park_switch, and room for
#                its own caches where several long requests run at once
#   park_ahead   the second half of it, also before a copy of another fiber's sequence
#   run_seen     before a sequence is kept: what the caches of the fibers hold by now
#   park_write   keep_write, with room for the copy it makes
#   park_quit    the end of a request of a fiber but the first: gen_park, and memory given back
#   park_head    of a file with more sequences than places the oldest are passed over
#   park_seq     a sequence of the file whose tables no sequence has is left out
#   keep_stop    at the end of the server: the file is written only when it is not current
#   lossy_id     -q in the id that the file of kept sequences carries
#   set_copy     the large part of state_save and state_restore, on all threads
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

.equ KEEP_SHORT, 4096               # tokens: a kept sequence below this gives way first
.equ KEEP_OWN, 1024                 # tokens: a short one from here on goes last when it alone begins
.equ KEEP_SAME, 256                 # with its first so many (behind them the first checkpoint lies)
.equ KEEP_OVER, 4                   # so many times, then by its age
.equ KEEP_FULL, 131072              # tokens a place, and the spare one, stand for in the bound of park_room
.if MAX_CTX > 2*KEEP_FULL || MAX_CTX % KEEP_FULL
.error "with -c 1 the bound of park_room must hold one sequence; park_quit gives back a multiple of KEEP_FULL"
.endif
.equ RUN_NEW, 32768                 # tokens of an answer that room is made for when its request
                                    # begins; a longer one takes the memory without asking
.equ KEEP_N, 4                      # the places without -c

.section zvars,"aw",@nobits
.balign 8
.globl n_park, park_n, park_age, park_mem, parked_pos
n_park:     .skip 8                 # -c: the places in use, 1 .. N_PARK; 0 = not given, until
                                    # gen_init makes it KEEP_N
# Of every place, 0 .. n_park-1, and of place N_PARK, which holds a sequence only inside
# park_write (the copy of the current one) and between park_leave and park_load.  At all
# other times its length is 0, and park_room counts on that: keep_write leaves it set, so it
# is to be called through park_write.
park_n:     .skip N_PARK*8+8        # length of the sequence, 0 = none (always 0 from n_park to N_PARK-1)
park_age:   .skip N_PARK*8+8        # ck_clock when it was kept
park_mem:   .skip N_PARK*8+8        # its memory, see PK_IDS in gen.s
park_over:  .skip N_PARK*8          # how often a younger one gave way in its place (park_own)
parked_pos: .skip N_PARK*8+8        # the prompt end its logits belong to, 0 = none
park_hw:    .skip N_PARK*8+8        # tokens whose caches the memory of the place may hold pages for
run_hw:     .skip FB_N*8            # of each fiber: tokens its caches have, or will have when the
                                    # request that runs has its answer (RUN_NEW)
.globl park_most, run_hw, park_hw
park_most:  .skip 8                 # not 0: in the place of (n_park + 1) * KEEP_FULL (tests)

.text
    NAMED s_current, "inferasm: no chat request since the start or the last writing: the file of kept conversations is not written\n"
    MSG_IN
s_tables:   .ascii "inferasm: a conversation in the file of kept conversations has ids or checkpoints that none can have: it is left out\n"
.equ s_tables_n, . - s_tables
    MSG_OUT
    MSG_IN
s_noroom:   .ascii "inferasm: a conversation is not kept: with the one that comes back it is longer than -c allows memory for\n"
.equ s_noroom_n, . - s_noroom
    MSG_OUT

.balign 16
.globl park_begin, park_ahead, park_back, park_need, run_seen
.globl park_alloc, park_keep, park_leave, park_head, park_seq, park_count, keep_stop, lossy_id, set_copy

# From gen_init, in the place of its call of alloc: the memory of place rbx (0 .. N_PARK),
# rdi bytes -> rax, or 0 for a place that -c leaves out.  It is address space until a
# sequence is kept there.  The first call settles n_park.  Clobbers as alloc.
park_alloc:
    cmp qword ptr [rip+n_park], 0
    jne 1f
    mov qword ptr [rip+n_park], KEEP_N
1:  cmp rbx, [rip+n_park]
    jb alloc
    cmp rbx, N_PARK
    je alloc
    xor eax, eax
    ret

# -> rax = tokens the caches of all fibers have or will have.  Clobbers rcx.
run_sum:
    push rdx
    lea rdx, [rip+run_hw]
    xor eax, eax
    xor ecx, ecx
1:  add rax, [rdx+rcx*8]
    inc ecx
    cmp ecx, FB_N
    jb 1b
    pop rdx
    ret

# From park_switch, before the kept sequence in place rbx comes back (rbx = -1: none does,
# a new one begins).  Keeps the current sequence.  When every place is taken, the one
# coming back moves to place N_PARK first (-> rbx says so), which leaves its own
# to the current one: the two change places, and no third one gives way.  Clobbers all
# caller-saved registers.
park_leave:
    mov r10, rbx
    cmp rbx, -1
    je park_but
    lea rdx, [rip+park_n]
    xor ecx, ecx
1:  cmp qword ptr [rdx+rcx*8], 0
    je park_but                     # a place is free
    inc ecx
    cmp rcx, [rip+n_park]
    jb 1b
    mov rax, [rdx+rbx*8]
    mov [rdx+N_PARK*8], rax
    mov qword ptr [rdx+rbx*8], 0
    lea rdx, [rip+park_mem]         # the two places exchange their memory
    mov rax, [rdx+rbx*8]
    mov rcx, [rdx+N_PARK*8]
    mov [rdx+N_PARK*8], rax
    mov [rdx+rbx*8], rcx
    lea rdx, [rip+park_hw]          # and what of it is in use
    mov rax, [rdx+rbx*8]
    mov rcx, [rdx+N_PARK*8]
    mov [rdx+N_PARK*8], rax
    mov [rdx+rbx*8], rcx
    lea rdx, [rip+parked_pos]       # (its age is of no use any more)
    mov rax, [rdx+rbx*8]
    mov [rdx+N_PARK*8], rax
    test rax, rax
    jz 2f
    mov rcx, [rip+n_vocab]          # the logits of its prompt end lie by place
    lea rax, [rcx*4]
    mov rsi, rax
    imul rsi, rbx
    mov rdi, rax
    shl rdi, 4                      # * N_PARK
.if N_PARK != 16
.error "park_leave multiplies with N_PARK by a shift"
.endif
    add rsi, [rip+parked_logits]
    add rdi, [rip+parked_logits]
    rep movsd
2:  mov ebx, N_PARK
    # fall through
# Keep the current sequence: in a free place, else in that of the oldest kept one below
# KEEP_SHORT tokens (of those with a beginning of their own, park_own, only when there is no
# other), else in that of the oldest.  Clobbers all caller-saved registers.
park_keep:
    mov r10, -1
park_but:                           # r10 = a place that must not give way, -1 = none
    lea rsi, [rip+park_n]
    lea r8, [rip+park_age]
    mov rdx, -1                     # the smallest rank so far, and its place
    xor edi, edi
    xor ecx, ecx
1:  mov rax, [rsi+rcx*8]
    test rax, rax
    jz 4f
    cmp rax, KEEP_SHORT
    mov rax, [r8+rcx*8]             # its rank: the age, behind all short ones when it is long,
    jb 21f
    bts rax, 63
    jmp 2f
21: call park_own                   # behind the other short ones when it alone begins as it does
    jnc 2f
    bts rax, 62
2:  cmp rax, rdx
    jae 3f
    mov rdx, rax
    mov rdi, rcx
3:  inc ecx
    cmp rcx, [rip+n_park]
    jb 1b
    btr rdx, 62
    lea r11, [rip+park_over]        # the short ones that are older were passed over
    xor ecx, ecx
31: cmp qword ptr [rsi+rcx*8], KEEP_SHORT
    jae 32f
    cmp [r8+rcx*8], rdx
    adc qword ptr [r11+rcx*8], 0
32: inc ecx
    cmp rcx, [rip+n_park]
    jb 31b
    mov rcx, rdi
4:  mov rdi, rcx
    lea r11, [rip+park_over]
    mov qword ptr [r11+rdi*8], 0
    mov qword ptr [rsi+rdi*8], 0
    mov rsi, [rip+seq_n]
    push rdi
    call park_room
    pop rdi
    jnc park_fill
    mov eax, SYS_write              # -c 1 or 2, or 3 or 4 beside two long requests (D104), and
                                    # the two are longer than the bound: the one
    mov edi, 2                      # that comes back stays, this one is read again if it is
    lea rsi, [rip+s_noroom]         # asked for
    mov edx, s_noroom_n
    syscall
    ret

# Has the sequence in place rcx (rsi = park_n) KEEP_OWN tokens or more, was it passed over fewer than
# KEEP_OVER times, and has no other place and not the current sequence the same first
# KEEP_SAME tokens?  -> CF = 1: so it is.
# Clobbers r9, r11.
park_own:
    cmp qword ptr [rsi+rcx*8], KEEP_OWN
    jb 11f
    lea r9, [rip+park_over]
    cmp qword ptr [r9+rcx*8], KEEP_OVER
    jb 1f
11: clc
    ret
1:  push rax
    push rdi
    lea rax, [rip+park_mem]
    mov r9, [rax+rcx*8]             # (the ids come first: PK_IDS = 0)
    lea rdi, [rip+seq]
    cmp qword ptr [rip+seq_n], KEEP_SAME
    jb 2f
    call park_same
    je 8f
2:  xor r11d, r11d                  # the places
3:  cmp r11, rcx
    je 4f
    cmp qword ptr [rsi+r11*8], KEEP_SAME
    jb 4f                           # (a free one too)
    mov rdi, [rax+r11*8]
    call park_same
    je 8f
4:  inc r11d
    cmp r11, [rip+n_park]
    jb 3b
    stc
    jmp 9f
8:  clc
9:  pop rdi
    pop rax
    ret
# -> ZF = 1: the ids at rdi and r9 are the same, KEEP_SAME of them.  Clobbers nothing else.
park_same:
    push rax
    push rcx
    xor ecx, ecx
1:  mov eax, [r9+rcx*4]
    cmp eax, [rdi+rcx*4]
    jne 2f
    inc ecx
    cmp ecx, KEEP_SAME
    jb 1b                           # (ZF = 1 at the end)
2:  pop rcx
    pop rax
    ret

# Room for rsi tokens in the empty place rdi: all places together, the spare one too, use
# the memory of (n_park + 1) * KEEP_FULL tokens at the most.  First what earlier, longer
# sequences left behind goes back to the system, then kept ones give way: the oldest of
# KEEP_SHORT tokens or more, for the short ones hold next to nothing.  r10 = a place that
# stays.  -> CF = 1: no room.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r11.
park_room:
    lea r8, [rip+park_hw]
    cmp [r8+rdi*8], rsi
    jae 9f                          # its memory is in use so far (CF = 0)
    push rbx
    push r12
    push r13
    mov r12, rdi
    lea r9, [rip+park_n]
    push qword ptr [r8+rdi*8]
    mov [r8+rdi*8], rsi
    call park_limit
    mov rax, rsi                    # with the one that stays (in place r10, or in the spare one:
    add rax, [r9+N_PARK*8]          # park_leave) it is too much: then nobody gives way for it
    cmp r10, -1
    je 11f
    add rax, [r9+r10*8]
11: cmp r13, rax
    jb 8f                           # (CF = 1)
    call park_shrink
8:  pop rax
    jnc 81f
    mov [r8+r12*8], rax             # not filled: what was in use there is as before
81: pop r13
    pop r12
    pop rbx
9:  ret

# -> r13 = tokens that all places together may hold caches for.  Clobbers rax, rcx.
park_limit:
    mov r13, [rip+park_most]
    test r13, r13
    jnz 1f
    mov r13, [rip+n_park]
    inc r13
    imul r13, r13, KEEP_FULL
1:  call run_sum                    # less what the fibers have beyond the caches of 2 * KEEP_FULL
    sub rax, 2*KEEP_FULL            # tokens, taken together (as many as when there were two)
    jbe 2f
    mov ecx, MAX_CTX                # but room for one sequence
    cmp rcx, r13
    cmova rcx, r13
    sub r13, rax
    cmp r13, rcx
    cmovl r13, rcx
2:  ret

# Memory goes back until all places together use that of r13 tokens at the most (park_room says
# in which order).  r12 = the place that is to be filled, -1 = none; r10 = a place that stays,
# -1 = none; r8 = park_hw, r9 = park_n.  -> CF = 1: nothing is left that could give way.
# Clobbers rax, rbx, rcx, rdx, rsi, rdi, r11.
park_shrink:
12: xor eax, eax
    xor ecx, ecx
2:  add rax, [r8+rcx*8]
    inc ecx
    cmp ecx, N_PARK+1
    jb 2b
    cmp r13, rax
    jae 8f                          # (CF = 0)
    xor ebx, ebx                    # a place with more in use than its sequence has
3:  cmp rbx, r12
    je 4f
    mov rdx, [r9+rbx*8]
    cmp [r8+rbx*8], rdx
    ja 7f
4:  inc ebx
    cmp ebx, N_PARK+1
    jb 3b
    mov rdx, -1                     # none: a sequence gives way
    mov rbx, rdx
    xor ecx, ecx
5:  mov rax, [r9+rcx*8]
    test rax, rax
    jz 6f
    cmp rcx, r10
    je 6f
    cmp rax, KEEP_SHORT
    lea rax, [rip+park_age]
    mov rax, [rax+rcx*8]
    jae 51f
    bts rax, 63
51: cmp rax, rdx
    jae 6f
    mov rdx, rax
    mov rbx, rcx
6:  inc ecx
    cmp rcx, [rip+n_park]
    jb 5b
    xor edx, edx
    cmp rbx, -1
    stc
    je 8f
    mov [r9+rbx*8], rdx
7:  mov rax, [r8+rbx*8]             # place rbx goes back to the caches of rdx tokens
    mov [r8+rbx*8], rdx
    call park_end
    mov rsi, rax
    mov rax, rdx
    call park_end
    mov rdi, rax
    sub rsi, rax
    mov edx, 4                      # MADV_DONTNEED
    mov eax, 28                     # madvise
    syscall
    jmp 12b
8:  ret

# The fiber that runs will have caches for rsi tokens: the places give up what the bound asks for
# now, before they are filled.  Caches that another fiber has for no sequence any more go
# back first.  r10 = a place that stays, -1 = none.  Clobbers all caller-saved
# registers.
park_need:
    push rbx
    push r12
    push r13
    mov ecx, MAX_CTX
    cmp rsi, rcx
    cmova rsi, rcx
    mov rcx, [rip+fb_cur]
    lea rax, [rip+run_hw]
    cmp [rax+rcx*8], rsi
    jae 1f
    mov [rax+rcx*8], rsi
1:  push r10
    call run_idle
    pop r10
    call park_limit
    lea r8, [rip+park_hw]
    lea r9, [rip+park_n]
    mov r12, -1
    call park_shrink
    pop r13
    pop r12
    pop rbx
    ret

# Before the current sequence is kept: an answer may have been longer than RUN_NEW, and what
# park_room gives out is the less the more the caches of this fiber hold.  Then run_idle.
# Clobbers all caller-saved registers.
run_seen:
    mov rcx, [rip+fb_cur]
    lea rdx, [rip+run_hw]
    mov rax, [rip+seq_n]
    cmp [rdx+rcx*8], rax
    jae run_idle
    mov [rdx+rcx*8], rax
    # fall through
# When the fibers together have too much: caches that others have for nothing go back, those of
# one fiber after the other as long as it is too much.  (park_quit left them those of KEEP_FULL
# tokens at the most.)  Clobbers all caller-saved registers.
run_idle:
    cmp qword ptr [rip+fb_on], 0
    je 9f
    push rbx
    xor ebx, ebx
1:  call run_sum
    cmp rax, 2*KEEP_FULL
    jbe 3f
    cmp rbx, [rip+fb_cur]
    je 2f
    lea rax, [rip+run_hw]
    cmp qword ptr [rax+rbx*8], 0
    je 2f
    lea rdx, [rip+fb_state]
    cmp qword ptr [rdx+rbx*8], 0    # it has a request
    jne 2f
    lea rdx, [rip+fb_at]
    mov rcx, [rdx+rbx*8]
    lea rdx, [rip+seq_n]            # it has a sequence (its fbss lies in a slot, fiber.s)
    lea rdi, [rip+__start_fbss]
    sub rdx, rdi
    lea rdi, [rip+fb_twin_b]
    add rdx, [rdi+rcx*8]
    cmp qword ptr [rdx], 0
    jne 2f
    mov qword ptr [rax+rbx*8], 0
    lea rdx, [rip+fb_mc]
    mov rax, [rdx+rcx*8]
    mov [rip+mc_at], rax
    call model_swap                 # its caches in the place of the own ones, and back
    xor eax, eax
    call run_tail
    call model_swap
2:  inc ebx
    cmp rbx, [rip+fb_most]
    jb 1b
3:  pop rbx
9:  ret

# From park_switch (gen.s), in the place of its call of park_load: room in the caches of this
# fiber for the kept sequence in place rdi, which is not to give way for itself; then
# park_load.  Clobbers all caller-saved registers.
park_back:
    push rdi
    lea rax, [rip+park_n]
    mov rsi, [rax+rdi*8]
    mov r10, rdi
    call park_need
    pop rdi
    jmp park_load

# From sv_switch (zserve.s), in the place of park_switch, with its arguments and its result:
# park_switch, and then room for the prompt and RUN_NEW tokens of its answer.  Where the
# caches of the first fiber are still in use from an earlier, longer sequence, what lies behind
# KEEP_FULL goes back (for the other fibers park_quit has done that).
# -> rax as park_switch.  Clobbers all caller-saved registers.
park_begin:
    push rsi
    push rdx
    push rcx
    call run_seen
    pop rcx
    pop rdx
    pop rsi
    push rdx
    call park_switch
    pop rdx
    push rax
    mov rcx, [rip+seq_n]            # (what the prompt does not share with it is still there)
    call park_ahead
    pop rax
    ret
# Also from sv_switch, before it copies another fiber's sequence: room in the caches of this
# fiber for a prompt of rdx tokens and its answer; rcx = the tokens in them that are still
# in use.  Clobbers all caller-saved registers.
park_ahead:
    mov eax, RUN_NEW
    cmp rax, [rip+max_new]
    cmova rax, [rip+max_new]
    add rdx, rax
    cmp rdx, rcx
    cmovb rdx, rcx
    mov rcx, [rip+fb_cur]
    lea rax, [rip+run_hw]
    cmp rdx, KEEP_FULL
    ja 1f
    cmp qword ptr [rax+rcx*8], KEEP_FULL
    jbe 1f
    mov qword ptr [rax+rcx*8], KEEP_FULL
    push rdx
    mov eax, KEEP_FULL
    call run_tail
    pop rdx
1:  mov rsi, rdx
    mov r10, -1
    jmp park_need
# rax = tokens -> rax = the first page behind their caches in place rbx.  Clobbers rcx.
park_end:
    lea rcx, [rax+3]
    shr rcx, 2
    shl rcx, 9
    shl rax, 11
    add rax, rcx
    imul rax, rax, 11
    lea rcx, [rip+park_mem]
    add rax, [rcx+rbx*8]
    add rax, [rip+pk_ctx]
    add rax, 4095
    and rax, -4096
    ret

# From http.s when the server was idle for the time of -K, in the place of its call of
# keep_write, and from keep_stop: keep_write, with room for the copy it makes in the spare
# place, which is of no use afterwards.  Clobbers all caller-saved registers.
.globl park_write, park_room, park_quit
.globl park_limit, park_hw          # zzsys.s
park_write:
    cmp qword ptr [rip+keep_path], 0
    je 9b
    call run_seen
    mov rsi, [rip+seq_n]
    cmp rsi, offset PARK_MIN
    jb 1f
    mov edi, N_PARK
    mov qword ptr [rip+park_n+N_PARK*8], 0
    mov r10, -1
    call park_room
1:  call keep_write
    mov qword ptr [rip+park_n+N_PARK*8], 0
    ret

# From http.s when a request of a fiber but the first has ended, in the place of its call of
# gen_park: gen_park, after which the fiber has no sequence, and then the memory of its
# caches from position KEEP_FULL on goes back to the system, or all of it when the fibers
# together have more than the caches of 2 * KEEP_FULL tokens, whose room the places would have to give.  (The memory was used
# only when the sequence was longer; otherwise the 33 calls find nothing.)  The first fiber keeps its
# caches: its sequence stays.  Clobbers all caller-saved registers.
park_quit:
    call run_seen
    call gen_park
    mov rcx, [rip+fb_cur]
    lea rdx, [rip+run_hw]
    mov eax, KEEP_FULL
    cmp [rdx+rcx*8], rax
    jbe 1f
    mov [rdx+rcx*8], rax
1:  push rax
    push rcx
    call run_sum
    mov rsi, rax
    pop rcx
    pop rax
    cmp rsi, 2*KEEP_FULL
    jbe run_tail
    xor eax, eax
    mov [rdx+rcx*8], rax
    # fall through
# The caches of the fiber that runs go back to the system from position rax (a multiple of
# 8) on.  Clobbers all caller-saved registers.
run_tail:
    push rbx
    push r12
    mov r12, rax
    mov ebx, 3*8                    # the full-attention blocks 3, 7, .. 39, then the MTP block 40
1:  lea rax, [rip+st_a]
    mov rdi, [rax+rbx]
    mov eax, 1024                   # bytes a position
    call 4f
    lea rax, [rip+st_b]
    mov rdi, [rax+rbx]
    mov eax, 1024
    call 4f
    lea rax, [rip+st_p]
    mov rdi, [rax+rbx]
    mov eax, 512/4
    call 4f
    cmp ebx, 40*8
    je 3f
    add ebx, 4*8
    cmp ebx, 40*8
    jb 1b
    mov ebx, 40*8
    jmp 1b
3:  pop r12
    pop rbx
    ret
4:  test rdi, rdi                   # a cache
    jz 5f
    mov esi, MAX_CTX
    sub rsi, r12
    imul rsi, rax
    imul rax, r12
    add rdi, rax
    mov edx, 4                      # MADV_DONTNEED
    mov eax, 28                     # madvise
    syscall
5:  ret

# From keep_read (gen.s), in the place of its call of keep_head, when the 64 bytes in front
# of rdi are the header of the file: keep_head, and then, when the header is right and the
# file has more sequences than there are places, reads the oldest ones past, into the
# memory of place N_PARK, and lowers the number in the header, so that keep_read finds as
# many as there are places, the newest ones.  A file that ends inside them, or states a
# length that no sequence has, gets a header that keep_read refuses, as it refuses more
# than N_PARK + 1 sequences.  Clobbers all caller-saved registers.
park_head:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    call keep_head
    lea rsi, [rbx-64]
    mov rdi, rbx
    mov ecx, 7
    repe cmpsq
    jne 9f
    mov r15, [rbx-8]                # the number of sequences
    cmp r15, N_PARK+1
    ja 9f
    sub r15, [rip+n_park]
    jbe 9f
    lea rax, [rip+park_mem]
    mov r13, [rax+N_PARK*8]
1:  lea rsi, [rbx+56]               # (the last field of keep_head: not looked at any more)
    mov edx, 8
    xor r10d, r10d
    call keep_io
    test rax, rax
    jnz 8f
    mov r12, [rbx+56]
    lea rax, [r12-1]
    cmp rax, MAX_CTX
    jae 8f
    mov edi, N_PARK
    mov rsi, r12
    mov r10, -1
    call park_room
    xor r10d, r10d
    call keep_seq
    test rax, rax
    jnz 8f
    dec qword ptr [rbx-8]
    dec r15
    jnz 1b
    jmp 9f
8:  not qword ptr [rbx-64]
9:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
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
    mov rdi, rcx                    # (the place, from keep_read)
    mov rsi, r12
    mov r10, -1
    call park_room
    xor r10d, r10d
    call keep_seq
    test rax, rax
    jnz 9f
    mov rdx, [rip+n_vocab]
    xor ecx, ecx
1:  mov eax, [r13+rcx*4]            # (the ids come first: PK_IDS = 0)
    cmp rax, rdx
    jae 7f
    inc rcx
    cmp rcx, r12
    jb 1b
    mov esi, offset PK_CKPOS        # rsi = the positions, rdi = the ages behind them
    add rsi, r13
    mov edi, offset N_CK
    lea rdi, [rsi+rdi*8]
    movabs r11, offset CK_MARKS     # an age without its two marks
    not r11
    xor ecx, ecx
2:  mov rax, [rsi+rcx*8]
    cmp rax, -1
    je 5f
    lea rdx, [rax-1]
    cmp rdx, r12
    jae 7f
    mov r9, [rdi+rcx*8]
    and r9, r11
    mov rdx, r9
    shr rdx, CLOCK_BITS
    jnz 7f
    xor edx, edx                    # against those before it in the table
3:  cmp rdx, rcx
    jae 5f
    mov r10, [rsi+rdx*8]
    cmp r10, -1
    je 4f
    mov r8, [rdi+rdx*8]
    and r8, r11
    sub r10, rax
    jz 7f
    sub r8, r9
    jz 7f
    xor r10, r8                     # the two differences have the same sign
    js 7f
4:  inc rdx
    jmp 3b
5:  inc rcx
    cmp rcx, offset N_CK
    jb 2b
6:  xor eax, eax
9:  ret
7:  mov edi, offset PK_CKPOS
    add rdi, r13
    mov rax, -1
    mov ecx, offset N_CK
    rep stosq
    xor r12d, r12d
    mov eax, SYS_write
    mov edi, 2
    lea rsi, [rip+s_tables]
    mov edx, s_tables_n
    syscall
    jmp 6b

# From keep_read, in the place of its call of out_u64: the number of sequences that are kept
# now, without those that park_seq left out.  Clobbers as out_u64.
park_count:
    lea rdx, [rip+park_n]
    xor eax, eax
    xor ecx, ecx
1:  cmp qword ptr [rdx+rcx*8], 1    # CF: none in this place
    cmc
    adc rax, 0
    inc ecx
    cmp ecx, N_PARK
    jb 1b
    jmp out_u64

# From http.s when the server ends: keep_write, but not when no chat request ran since the
# start or, by -K, since the file was written (keep_dirty = 0): the server then has nothing
# that the file lacks, and a stop need not wait for some gigabytes.  A file that keep_read
# refused (another model, another -q) stays too, and where there is none none is made.
# Clobbers all caller-saved registers.
keep_stop:
    cmp qword ptr [rip+keep_dirty], 0
    jne park_write
    cmp qword ptr [rip+keep_path], 0
    je 1f
    lea rsi, [rip+s_current]
    call out_cstr
    jmp out_flush
1:  ret

# From hp_check (zhparam.s), behind the loading of every file: the states that a model with
# coarser weights (-q) computed are not those of the model in its file, so the id that the
# file of kept sequences carries depends on -q.  Without -q it stays as it was.
# Clobbers rax, rcx.
lossy_id:
    mov rax, [rip+lossy_bits]
    test rax, rax
    jz 1f
    imul rcx, [rip+gguf_id], 1000003
    xor rcx, rax
    mov [rip+gguf_id], rcx
1:  ret

# From state_save and state_restore (model.s), in the place of a rep movsq: SET_SIZE bytes
# from rsi to rdi by par_copy.  -> rsi, rdi behind them.  Clobbers all other caller-saved
# registers; what calls the two (ck_take, park_fill, park_load, gen_rewind, the command
# gen2, and through ck_take gen_feed, ck_end and chat.s) keeps its values in rbx, r12 - r15
# and on the stack.
set_copy:
    push rsi
    push rdi
    mov ecx, offset SET_SIZE
    call par_copy
    pop rdi
    pop rsi
    add rdi, offset SET_SIZE
    add rsi, offset SET_SIZE
    ret
