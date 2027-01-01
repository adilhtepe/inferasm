# AArch64.  Written by tools/a64/port.py from src/zzwith.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# inferasm - a short answer with the last batch of its prompt.
#
# A kept short answer (zzwhole.s) that is guessed right is one round of its own: one pass
# for nine positions.  Most of such a pass is not the positions: before the first of them
# it has read every matrix that all positions share.  The last batch of the prompt reads
# them anyway.  So the guess is put behind the prompt's last tokens, in the same batch:
# the output layer is computed for the prompt's last position and for every draft
# (pf_shift, pf_bt in fwd_batch), and the model's own choice at each of them is compared
# with the draft behind it, as in a round of gen_next.
#
# A batch of more than 16 tokens keeps one state, its last (fwd_commit takes all of it).
# For this batch the model keeps a second one: the state behind the prompt's last token
# (pf_cut tells where that is; zzpart.s lays the batch out for it and fwd_part takes it).  So:
# - when every draft was right, the batch is committed, and the tokens wait for gen_begin
# (pf_begin), which hands them out first;
# - when one was wrong, the prompt's tokens are committed (fwd_part; of a batch of up to
# 16 tokens also the drafts that were right), and a batch of the answer alone follows:
# the tokens that are known now and not in the state (the drafts that were right and
# the model's own token where one was wrong) and, if a kept answer begins like that,
# the rest of it as drafts.  After two batches with drafts the third has none.
# - when the answer has ended, no batch follows: the model chose the end, or its own token
# closed the object of a JSON answer (response_format: nothing but the end may come then,
# jc_tok in gen.s, so a pass would only be asked what is certain).  Then the sequence ends
# before the tokens of the answer that no batch committed.  They are handed out all the
# same; a prompt that goes on from this answer reads them with what follows it, and there
# are no current logits (cur_logits 0), as after gen_rewind.
# So for a JSON answer the drafts are, of two kept answers that part at the last token of
# the shorter one, the longer one (am_wide): that batch brings either of them.  And the last
# token of a kept answer is guessed but is no draft of the batch (pf_x): the model chooses
# it behind the draft before it, and nothing is asked behind it.  Should its choice not end
# the answer, gen_next goes on with that token as with one it chose itself.
#
# The batches of a prompt are those of gen_feed, which ends one at every multiple of
# CK_STEP, where another cut does not save a pass: from where the sequence stands, batches
# of TMAX tokens and what is left (pf_fit).  Then pf_feed runs them itself, and takes the
# checkpoint of a multiple of CK_STEP behind the batch that passes it, but for the last
# batch, which has one before it as ever.
# The time the request reports for its prompt ends where the last batch has done its
# share for the prompt: what the answer's tokens took of it, by their number, and the
# batches of the answer alone, count as time of the answer (pf_ms, taken from t_prompt in
# pf_begin), so the tokens a second the server writes are not better than they are.
#
# In every case the text is the model's own: a token is handed out only when the model
# chose it at its position, and each position is chosen once (the reader of a JSON answer
# takes its tokens in their order).
#
# The same prompt again: after a batch that was right there is no state of the prompt's
# end to go back to, only the checkpoint before the batch.  So the logits of the prompt's end and
# behind every token of the answer are kept (pk_mem), with the prompt and the answer.  When
# the very same prompt comes while the sequence still ends with that answer, or with as much
# of it as the batches committed (none of it often, pk_held), the model's
# choices are made again from the kept logits, and when they are the answer, it is handed
# out without a pass (pf_same).
#
# Only where the choice is certain to be the one gen_next would make later: temperature
# 0, no tools under a grammar, no reasoning, no decision, the other fibers without a
# request, a last batch of the prompt that has room for the drafts (TMAX tokens in all),
# a kept answer to expect (am_find), and answers that were kept ones, given before, two
# times in three lately (pf_ema).  A wrong guess costs less than the round it replaces
# when a kept answer begins with what the model chose: the second batch has its rest as
# drafts.  When none does, the second batch is a pass that a round would not have cost;
# that is what a server whose short answers are new every time would pay, so there the
# prompt is read as before (gen_feed) and the answer is a round of its own.
#
# chat.s, gen.s and model.s reach this file through instructions that replace
# instructions of the same length (docs/agent-engineering.md, Code placement).  Linked
# last, its code in the section zcode, its variables in six pages of zvars.
.include "defs.inc"

.equ AM_TOK_MAX, 16                 // AM_TOK of zzwhole.s (pf_feed compares)
.equ PK_MAX, 4096                   // a longer prompt is not kept for pf_same
.equ CK_STEP_M, 255                 // CK_STEP - 1 of gen.s (pf_feed compares)

.section zvars,"aw",@nobits
.balign 8
pf_zero:
pf_more:
    .skip 8                         // logits also for so many tokens before the last one (fwd_batch)
pf_left:
    .skip 8                         // what pf_shift took of it for the batch at hand
pf_owner:
    .skip 8                         // 1 + the fiber that asked for them
pf_nohead:
    .skip 8                         // 1 + the fiber for which the last chunk of gen_feed is not the end
# of the prompt, 0 = none
pf_done:
    .skip 8                         // 1: the checkpoint of the prompt's end was taken before its last batch
pf_pn:
    .skip 8                         // where the prompt ends in the sequence (pk_keep)
pf_valid:
    .skip 8                         // 1 + the fiber whose tokens wait for gen_begin
pf_m:
    .skip 8                         // the drafts of the first batch (pf_take)
pf_x:
    .skip 8                         // 1: the guess has one token more behind the drafts (pf_take)
pf_nocut:
    .skip 8                         // 1: the batches of this prompt are gen_feed's (pf_fit)
pf_ema:
    .skip 8                         // how often the answer was a kept one lately, of 256 (a quarter
# of the way to 0 or 256 with every answer)
pf_n:
    .skip 8                         // the tokens that wait,
pf_pend:
    .skip 8                         // the token behind them (mostly the end) when it is chosen already, else -1,
pf_logits:
    .skip 8                         // and the logits behind the last of them, 0 when that token is chosen
pf_noend:
    .skip 8                         // 1: the end was not chosen in logits, the object was complete
pf_ms:
    .skip 8                         // what the answer cost while the prompt was read: its share of the
# last batch by its tokens, and every batch of the answer alone
pf_t0:
    .skip 8                         // when the batch at hand began (now_ms)
pf_tok:
    .skip AM_TOK_MAX*4              // the answer as far as it is known
pf_d:
    .skip AM_TOK_MAX*4              // the drafts of the batch
pk_mem:
    .skip 8                         // AM_TOK_MAX + 2 vectors of logits: behind the prompt and behind
# each token of the answer that came with it; the last to work in
pk_owner:
    .skip 8                         // 1 + the fiber of that prompt, 0 = nothing is kept
pk_n:
    .skip 8                         // the tokens of the prompt,
pk_len:
    .skip 8                         // of the answer,
pk_held:
    .skip 8                         // of those the ones the sequence holds,
pk_noend:
    .skip 8                         // pf_noend: there is no vector behind the last one,
pk_tok:
    .skip AM_TOK_MAX*4              // the answer,
pk_ids:
    .skip PK_MAX*4                  // the prompt
    .skip 6*4096-(.-pf_zero)        // whole pages, as the other z files

.section zcode,"ax",@progbits
.globl pf_feed, pf_ckend, pf_begin, pf_head, pf_shift, pf_bt, pf_same, pf_cut

# From gen_feed (gen.s), in the place of its mov eax, 1 (r13 = tokens left, rbx = tokens of
# the chunk): -> eax = 1, the last chunk gets the logits of its last token; or 2 for the
# last chunk when pf_feed of the fiber that runs has the end of the prompt still to come
# (another fiber may read a prompt of its own meanwhile).  Clobbers the flags.
pf_head:
    adrp t0, fb_cur
    ldr rax, [t0, :lo12:fb_cur]
    add rax, rax, #1
    adrp t1, pf_nohead
    ldr t0, [t1, :lo12:pf_nohead]
    cmp rax, t0
    mov eax, #1
    b.ne 1f
    cmp r13, rbx
    b.ne 1f
    mov eax, #2
1:  ret

# From fwd_batch (model.s), in the place of its imul rax, rax, WS_SIZE, with rax = the
# tokens of the batch less one: -> rax = the bytes from the first workspace to that of the
# first token whose logits are wanted: the last one, or pf_more tokens before it when the
# fiber that runs asked for them.  Clobbers the flags.
pf_shift:
    adrp t0, pf_left
    str xzr, [t0, :lo12:pf_left]
    PUSH rcx
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    add rcx, rcx, #1
    adrp t1, pf_owner
    ldr t0, [t1, :lo12:pf_owner]
    cmp rcx, t0
    b.ne 1f
    adrp t0, pf_more
    ldr rcx, [t0, :lo12:pf_more]
    cmp rcx, rax
    csel rcx, rax, rcx, hi
    adrp t0, pf_left
    str rcx, [t0, :lo12:pf_left]
    sub rax, rax, rcx
1:  POP rcx
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rax, rax, t0
    ret

# From fwd_batch, in the place of mov qword ptr [rip+bt], 1: the tokens the output layer
# is computed for.  Clobbers rax.
pf_bt:
    adrp t0, pf_left
    ldr rax, [t0, :lo12:pf_left]
    add rax, rax, #1
    adrp t0, bt
    str rax, [t0, :lo12:bt]
    ret

# For the model, when it lays out a batch of rax tokens (zzpart.s, and the stub of T-STUB):
# -> rax = how many of them stand before the drafts, when the fiber that runs asked for
# logits behind them: the state behind that many is what fwd_part will be asked for.
# 0: nobody asked.  Clobbers the flags.
pf_cut:
    PUSH rcx
    adrp t0, fb_cur
    ldr rcx, [t0, :lo12:fb_cur]
    add rcx, rcx, #1
    adrp t1, pf_owner
    ldr t0, [t1, :lo12:pf_owner]
    cmp rcx, t0
    b.ne 1f
    adrp t0, pf_more
    ldr rcx, [t0, :lo12:pf_more]
    cbz rcx, 1f
    cmp rcx, rax
    b.hs 1f
    sub rax, rax, rcx
    POP rcx
    ret
1:  mov eax, #0
    POP rcx
    ret

# From chat_complete (chat.s), in the place of its call of ck_end behind the prompt: the
# checkpoint of the prompt's end, unless pf_feed took it before the last batch (there is
# no state of the prompt's end then: the batch went on into the answer).
# Clobbers all caller-saved registers.
pf_ckend:
    adrp t1, pf_done
    ldr t0, [t1, :lo12:pf_done]
    cbz t0, ck_end
    adrp t0, pf_done
    str xzr, [t0, :lo12:pf_done]
    ret

# From gen_begin (gen.s), in the place of its store of 0 to oq_i: that store; then the
# tokens of the answer that were verified with the prompt are what gen_next hands out
# first, the logits behind them are the current ones, and the tokens go where gen_next
# sends what it commits (the kept answers and the corpus, the draft head); and what the
# answer took of the prompt's batches (pf_ms) comes off t_prompt of chat.s.
# Clobbers nothing but the flags and the vector registers.
pf_begin:
    PUSH x30
    adrp t0, oq_i
    str xzr, [t0, :lo12:oq_i]
    adrp t1, pf_valid
    ldr t0, [t1, :lo12:pf_valid]
    cbz t0, 9f
    PUSH rax
    adrp t0, fb_cur
    ldr rax, [t0, :lo12:fb_cur]
    add rax, rax, #1
    adrp t1, pf_valid
    ldr t0, [t1, :lo12:pf_valid]
    cmp rax, t0
    b.ne 8f
    PUSH rcx
    PUSH rdx
    PUSH rsi
    PUSH rdi
    PUSH r8
    PUSH r9
    PUSH r10
    PUSH r11
    adrp t0, pf_valid
    str xzr, [t0, :lo12:pf_valid]
    adrp t0, pf_ms                  // the prompt's time ends where the answer's began
    ldr rax, [t0, :lo12:pf_ms]
    adrp t1, t_prompt
    ldr t0, [t1, :lo12:t_prompt]
    sub t0, t0, rax
    adrp t2, t_prompt
    str t0, [t2, :lo12:t_prompt]
    adrp t0, pf_pend
    ldr rax, [t0, :lo12:pf_pend]
    adrp t0, pend_x
    str rax, [t0, :lo12:pend_x]
    adrp t0, pf_logits
    ldr rax, [t0, :lo12:pf_logits]
    adrp t0, cur_logits
    str rax, [t0, :lo12:cur_logits]
    adrp t0, pf_n
    ldr rcx, [t0, :lo12:pf_n]
    adrp t0, oq_n
    str rcx, [t0, :lo12:oq_n]
    cbz rcx, 2f
    LA rsi, pf_tok
    LA rdi, oq
    REP_MOVSD
    LA rsi, pf_tok
    adrp t0, pf_n
    ldr rcx, [t0, :lo12:pf_n]
    bl am_add
    adrp t1, sp_mode
    ldr t0w, [t1, :lo12:sp_mode]
    cbz t0w, 2f
    LA rdi, pf_tok
    adrp t0, pf_n
    ldr rsi, [t0, :lo12:pf_n]
    bl mtp_follow
2:  POP r11
    POP r10
    POP r9
    POP r8
    POP rdi
    POP rsi
    POP rdx
    POP rcx
8:  POP rax
9:  POP x30
    ret

# From chat_complete, in the place of its call of gen_feed for the rest of the prompt:
# rsi = ids, rdx = count (1 or more), -> rax as gen_feed (0; 1: the client left, the
# sequence holds the batches done so far; -1: the context cannot hold them).  The prompt
# is read as gen_feed reads it; where the head of the file allows it, the last batch
# brings the answer along, see there.  Afterwards cur_logits are the logits of the
# prompt's end (in pe_logits already).  Clobbers all caller-saved registers.
.equ PF_OFTEN, 170                  // of 256: the answer was a kept one two times in three lately
.equ PF_A, 0                        // drafts that were right so far (in the frame)
.equ PF_PEND, 8                     // the token behind them that the model chose (mostly the end), or -1
.equ PF_C, 16                       // tokens of the answer that the sequence holds
.equ PF_T, 24                       // tokens of the batch at hand
.equ PF_OWN, 32                     // 1: the last known token is the model's own, not one of the batch
.equ PF_X, 40                       // that token; before the last batch, 1: the batch before it passed
# a multiple of CK_STEP and no checkpoint is taken yet
.equ PF_FRAME, 48
pf_feed:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #48
    mov r12, rsi                    // the tokens to read
    mov r13, rdx                    // and their number
    adrp t0, pf_done
    str xzr, [t0, :lo12:pf_done]
    adrp t0, pf_valid
    str xzr, [t0, :lo12:pf_valid]
    adrp t1, spec_on
    ldr t0, [t1, :lo12:spec_on]
    cbz t0, .Lplain
    movi v0.4s, #0
    adrp t0, smp_temp
    ldr s31, [t0, :lo12:smp_temp]
    fcmp s0, s31
    b.lt .Lplain                    // the choice is drawn: only gen_next may draw
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbnz t0, .Lplain
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbnz t0w, .Lplain
    adrp t1, lp_on                  // what is chosen here may be nobody's token (zzlogp.s)
    ldr t0, [t1, :lo12:lp_on]
    cbnz t0, .Lplain
    adrp t1, max_new
    ldr t0, [t1, :lo12:max_new]
    cmp t0, #AM_TOK_MAX
    b.ls .Lplain
    bl pf_alone
    b.ne .Lplain
    bl sy_is
    b.ne .Lplain
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    add rax, rax, r13
    add rax, rax, #(AM_TOK_MAX+1)
    cmp rax, #262144
    b.hi .Lplain
    mov eax, #16
    cmp eax, #AM_TOK_MAX
    b.ne .Lplain
    mov eax, #256
    cmp eax, #(CK_STEP_M+1)
    b.ne .Lplain
    adrp t0, fb_cur                 // a request that ended before its answer began (it gave way, its
    ldr rdx, [t0, :lo12:fb_cur]
    LA rcx, am_pre                  // client left) had the answer before it counted already, and
    ldr t0, [rcx, rdx, lsl #3]      // made none that could count
    cbz t0, 10f
    bl am_begins
    b 12f
10: bl am_early                     // the answer before this one counts, if there was one: was it
    adrp t1, am_said                // one of the kept answers, given before?
    ldr t0, [t1, :lo12:am_said]
    cbz t0, 12f
    adrp t0, pf_ema
    ldr rcx, [t0, :lo12:pf_ema]
    mov rdx, rcx
    lsr rdx, rdx, #2
    sub rcx, rcx, rdx
    adrp t1, am_said
    ldr t0, [t1, :lo12:am_said]
    cmp t0, #2
    b.ne 11f
    add rcx, rcx, #64
11: adrp t0, pf_ema
    str rcx, [t0, :lo12:pf_ema]
12: LA r10, pf_tok
    mov r9d, #0
    bl pf_find                      // the kept answer that is expected
    cbz rsi, .Lplain
    adrp t1, pf_ema
    ldr t0, [t1, :lo12:pf_ema]
    cmp t0, #PF_OFTEN
    b.lo .Lplain
    mov ebp, #0
    bl pf_take
    adrp t0, pf_m
    str rax, [t0, :lo12:pf_m]
    adrp t0, pf_nocut
    str xzr, [t0, :lo12:pf_nocut]
.Lcuts:
    adrp t0, seq_n                  // the batches as gen_feed cuts them: rcx = the tokens of
    ldr rax, [t0, :lo12:seq_n]
    mov rcx, r13                    // the last one, r11 = the number of those before it
    mov r11d, #0
    mov r8d, #256
    sub r9, r8, #1
1:  mov rdx, rax
    and rdx, rdx, r9
    neg rdx, rdx
    add rdx, rdx, r8
    cmp rdx, #TMAX
    b.ls 2f
    mov edx, #TMAX
2:  cmp rcx, rdx
    b.ls 3f
    add rax, rax, rdx
    sub rcx, rcx, rdx
    add r11, r11, #1
    b 1b
3:  bl pf_fit                       // a cut with room for the drafts
    b.hs 35f
    PUSH rcx                        // none: for the expected answer itself, if pf_find gave
    PUSH r11                        // a longer one?
    LA r10, pf_tok
    mov r9d, #0
    bl am_find
    bl pf_take
    adrp t0, pf_m
    str rax, [t0, :lo12:pf_m]
    POP r11
    POP rcx
    bl pf_fit
    b.lo .Lplain
35: mov r14, rcx                    // r14 = the tokens of the last batch
    str xzr, [sp, #PF_X]
    mov rbx, r13
    subs rbx, rbx, r14
    b.eq 4f
    cbnz r8, .Lcut
    adrp t0, fb_cur
    ldr rax, [t0, :lo12:fb_cur]
    add rax, rax, #1
    adrp t0, pf_nohead
    str rax, [t0, :lo12:pf_nohead]
    mov rsi, r12
    mov rdx, rbx
    bl gen_feed                     // all but the last batch
    adrp t0, pf_nohead
    str xzr, [t0, :lo12:pf_nohead]
    adrp t0, cur_logits
    str xzr, [t0, :lo12:cur_logits]
    cbnz rax, .Lout
    add r12, r12, rbx, lsl #2
    b 4f
.Lcut:
                                    // the same in batches of TMAX tokens each, wherever they end
    mov r15, rbx                    // tokens left of them
.Lcut_next:
    adrp t0, feed_hook
    ldr rax, [t0, :lo12:feed_hook]
    cbz rax, 36f
    blr rax
    cmp rax, #0
    mov eax, #1
    b.ne .Lout
36: bl pf_alone                     // another request came: gen_feed reads the rest, in
    b.eq 37f                        // batches of the size that is then right
    add r13, r14, r15
    mov t0, #1
    adrp t1, pf_nocut
    str t0, [t1, :lo12:pf_nocut]
    b .Lcuts
37: adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    LA rdi, seq
    add rdi, rdi, rax, lsl #2
    PUSH rdi
    mov rsi, r12
    mov ecx, #TMAX
    REP_MOVSD
    POP rdi
    mov esi, #TMAX
    mov t0, #2
    adrp t1, head_last
    str t0, [t1, :lo12:head_last]
    bl fwd_run
    adrp t0, head_last
    str xzr, [t0, :lo12:head_last]
    bl mtp_fill
    mov edi, #TMAX
    bl fwd_commit
    mov edi, #TMAX
    bl mtp_commit
    adrp t0, cur_logits
    str xzr, [t0, :lo12:cur_logits]
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    add rdx, rax, #TMAX
    adrp t0, seq_n
    str rdx, [t0, :lo12:seq_n]
    eor rax, rax, rdx
    ands rax, rax, #0xffffffffffffff00 // was a multiple of CK_STEP passed?
    cset eax, ne
    add r12, r12, #(TMAX*4)
    subs r15, r15, #TMAX
    b.eq 38f
    cbz eax, .Lcut_next
    bl ck_take
    b .Lcut_next
38: str rax, [sp, #PF_X]            // the checkpoint before the last batch is taken below
4:  adrp t0, feed_hook              // before the last batch, as before every batch
    ldr rax, [t0, :lo12:feed_hook]
    cbz rax, 5f
    blr rax
    cmp rax, #0
    mov eax, #1
    b.ne .Lout
5:  bl pf_alone                     // (the hook may have let a request in)
    b.eq 51f
                                    // then the last batch is gen_feed's; the checkpoint it
    cbz rbx, 52f                    // would have taken before it, had it read all of the prompt
    ldr t0, [sp, #PF_X]
    cbnz t0, 54f
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    tst t0, #CK_STEP_M
    b.ne 52f
54: bl ck_take
52: mov r13, r14
    b .Lplain
51: LA rsi, ck_pos                  // the state before the batch: a checkpoint here, which
    adrp t0, seq_n                  // also stands for the end of the prompt
    ldr rax, [t0, :lo12:seq_n]
    mov ecx, #0
6:  ldr t0, [rsi, rcx, lsl #3]
    cmp t0, rax
    b.eq 7f
    add ecx, ecx, #1
    cmp ecx, #16
    b.lo 6b
    bl ck_end
7:  adrp t0, seq_n                  // where the batch begins
    ldr r15, [t0, :lo12:seq_n]
    add rax, r15, r14
    adrp t0, pf_pn                  // and where the prompt ends
    str rax, [t0, :lo12:pf_pn]
    mov ebp, #0                     // tokens of the answer that are known
    mov ebx, #0                     // batches run
    adrp t0, pf_m                   // drafts
    ldr r13, [t0, :lo12:pf_m]
    mov t0, #-1
    str t0, [sp, #PF_PEND]
    str xzr, [sp, #PF_C]
    adrp t0, pf_ms
    str xzr, [t0, :lo12:pf_ms]
    adrp t0, pf_noend
    str xzr, [t0, :lo12:pf_noend]
.Lagain:
    str xzr, [sp, #PF_OWN]
    bl now_ms
    adrp t0, pf_t0
    str rax, [t0, :lo12:pf_t0]
    LA rdi, seq                     // the batch in place: the prompt's tokens (r14: the first
    add rdi, rdi, r15, lsl #2       // time), the known ones the sequence does not hold, the drafts
    mov rsi, r12
    mov rcx, r14
    REP_MOVSD
    ldr rax, [sp, #PF_C]
    LA rsi, pf_tok
    add rsi, rsi, rax, lsl #2
    mov rcx, rbp
    sub rcx, rcx, rax
    REP_MOVSD
    LA rsi, pf_d
    mov rcx, r13
    REP_MOVSD
    adrp t0, pf_x
    ldr rax, [t0, :lo12:pf_x]
    add rax, rax, r13
    adrp t1, sp_drafts
    ldr t0, [t1, :lo12:sp_drafts]
    add t0, t0, rax
    adrp t2, sp_drafts
    str t0, [t2, :lo12:sp_drafts]
    mov rsi, rbp
    ldr t0, [sp, #PF_C]
    sub rsi, rsi, t0
    add rsi, rsi, r14
    add rsi, rsi, r13
    str rsi, [sp, #PF_T]
    adrp t0, pf_more                // logits from the last token before the drafts on, and
    str r13, [t0, :lo12:pf_more]
    adrp t0, fb_cur                 // the state behind it (pf_cut)
    ldr rax, [t0, :lo12:fb_cur]
    add rax, rax, #1
    adrp t0, pf_owner
    str rax, [t0, :lo12:pf_owner]
    mov t0, #1
    adrp t1, head_last
    str t0, [t1, :lo12:head_last]
    LA rdi, seq
    add rdi, rdi, r15, lsl #2
    bl fwd_run
    adrp t0, head_last
    str xzr, [t0, :lo12:head_last]
    adrp t0, pf_owner
    str xzr, [t0, :lo12:pf_owner]
    adrp t0, pf_more
    str xzr, [t0, :lo12:pf_more]
    cbnz rbx, 8f
    sub rax, r14, #1                // the first time: the logits of the prompt's end, kept
    adrp t1, ws_size                // for the same prompt asked again before a choice
    ldr t0, [t1, :lo12:ws_size]
    mul rax, rax, t0
    adrp t1, ws_base                // changes them
    ldr t0, [t1, :lo12:ws_base]
    add rax, rax, t0
    adrp t1, o_logits
    ldr t0, [t1, :lo12:o_logits]
    add rax, rax, t0
    mov rsi, rax
    adrp t0, pe_logits
    ldr rdi, [t0, :lo12:pe_logits]
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    REP_MOVSD
8:  str xzr, [sp]
9:  ldr rax, [sp]                   // the model's choice behind the last known token, and
    cmp rax, r13                    // behind every draft that was right; behind the last one
    b.lo 91f                        // only in a JSON answer, whose end can be known from it
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbz t0, .Lwhole
    add rcx, rbp, r13
    cmp rcx, #AM_TOK_MAX
    b.hs .Lwhole
91: ldr t0, [sp, #PF_T]
    add rax, rax, t0
    sub rax, rax, r13
    sub rax, rax, #1
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rax, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rax, rax, t0
    adrp t1, o_logits
    ldr t0, [t1, :lo12:o_logits]
    add rax, rax, t0
    adrp t0, cur_logits
    str rax, [t0, :lo12:cur_logits]
    mov rsi, rax                    // kept as they are, before the choice is made in them
    ldr rdi, [sp]
    add rdi, rdi, rbp
    bl pk_put
    bl sample
    mov eax, eax
    adrp t1, id_im_end
    ldr t0w, [t1, :lo12:id_im_end]
    cmp eax, t0w
    b.eq .Lend
    adrp t1, id_eot
    ldr t0w, [t1, :lo12:id_eot]
    cmp eax, t0w
    b.eq .Lend
    ldr rcx, [sp]
    LA rsi, pf_d
    cmp rcx, r13
    b.eq .Lbehind
    ldr t0w, [rsi, rcx, lsl #2]
    cmp eax, t0w
    b.ne .Lother
    ldr t0, [sp]
    add t0, t0, #1
    str t0, [sp]
    adrp t1, sp_accepts
    ldr t0, [t1, :lo12:sp_accepts]
    add t0, t0, #1
    adrp t2, sp_accepts
    str t0, [t2, :lo12:sp_accepts]
    b 9b
.Lbehind:
                                    // the token behind all drafts, which were right
    adrp t1, pf_x
    ldr t0, [t1, :lo12:pf_x]
    cbz t0, 92f
    ldr t0w, [rsi, rcx, lsl #2]     // it was guessed too
    cmp eax, t0w
    b.ne 92f
    adrp t1, sp_accepts
    ldr t0, [t1, :lo12:sp_accepts]
    add t0, t0, #1
    adrp t2, sp_accepts
    str t0, [t2, :lo12:sp_accepts]
92: str rax, [sp, #PF_PEND]         // gen_next goes on with it,
    str rax, [sp, #PF_X]
    adrp t0, id_im_end              // or it closed the object: it is the last of the answer
    ldr edi, [t0, :lo12:id_im_end]
    bl jc_tok
    cbz eax, .Lwhole
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    str rax, [sp, #PF_PEND]
    mov t0, #1
    adrp t1, pf_noend
    str t0, [t1, :lo12:pf_noend]
    mov t0, #1
    str t0, [sp, #PF_OWN]
    b .Lwhole
.Lother:
                                    // another token than the draft: it is known now, with
    bl pf_known                     // the drafts before it
    LA rsi, pf_tok
    str eax, [rsi, rbp, lsl #2]
    add rbp, rbp, #1
    mov t0, #1
    str t0, [sp, #PF_OWN]
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbz t0, .Lback
    adrp t0, id_im_end              // a JSON answer: may the end come behind it?  Then nothing
    ldr edi, [t0, :lo12:id_im_end]
    bl jc_tok                       // else may, and the answer is all there
    cbz eax, .Lback
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    str rax, [sp, #PF_PEND]
    mov t0, #1
    adrp t1, pf_noend
    str t0, [t1, :lo12:pf_noend]
    b .Lback
.Lend:
                                    // the answer ends here
    str rax, [sp, #PF_PEND]
    ldr t0, [sp]                    // behind all drafts: they stay
    cmp t0, r13
    b.eq .Lwhole
    bl pf_known
.Lback:
    mov rdi, r14                    // what the batch leaves: the state behind the prompt's
    ldr t0, [sp, #PF_T]             // tokens (zzpart.s keeps it in a batch of more than 16
    cmp t0, #16
    b.hi 1f                         // tokens); a smaller one has the state behind every token:
    mov rax, rbp                    // also behind the known tokens that were in it, which are
    ldr t0, [sp, #PF_C]             // all but the model's own token where a draft was wrong
    sub rax, rax, t0
    ldr t0, [sp, #PF_OWN]
    sub rax, rax, t0
    add rdi, rdi, rax
    ldr t0, [sp, #PF_C]
    add t0, t0, rax
    str t0, [sp, #PF_C]
1:  PUSH rdi
    bl fwd_part
    POP rdi
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    add t0, t0, rdi
    adrp t2, seq_n
    str t0, [t2, :lo12:seq_n]
    PUSH rdi
    bl now_ms                       // of the batch's time, the commit with it, the share of the
    adrp t1, pf_t0                  // tokens that were not the prompt's
    ldr t0, [t1, :lo12:pf_t0]
    sub rax, rax, t0
    ldr rcx, [sp, #40]
    mov r8, rcx
    sub r8, r8, r14
    mul rax, rax, r8
    mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    adrp t1, pf_ms
    ldr t0, [t1, :lo12:pf_ms]
    add t0, t0, rax
    adrp t2, pf_ms
    str t0, [t2, :lo12:pf_ms]
    POP rdi
    adrp t0, pf_logits
    str xzr, [t0, :lo12:pf_logits]
    ldr t0, [sp, #PF_PEND]          // the answer has ended: nothing is left to ask the model
    cmn t0, #1
    b.ne .Lheld
    add r15, r15, rdi
    mov r14d, #0                    // the prompt is read
    add rbx, rbx, #1
    mov r13d, #0
    adrp t0, pf_x
    str xzr, [t0, :lo12:pf_x]
    cmp rbx, #2
    b.hs 3f
    cmp rbp, #AM_TOK_MAX
    b.hs 3f
    LA r10, pf_tok                  // a kept answer that begins with what is known: the rest
    mov r9, rbp                     // of it as drafts
    bl pf_find
    cbz rsi, 3f
    bl pf_take
    mov r13, rax
3:  b .Lagain                       // the next batch: what is known and not held (the model's own
# token at least), and the drafts
.Lwhole:
                                    // every draft was right (or there was none): the batch
    bl mtp_fill                     // is committed as gen_feed commits one
    ldr rdi, [sp, #PF_T]
    mov rbx, rdi
    bl fwd_commit
    mov rdi, rbx
    bl mtp_commit
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    add t0, t0, rbx
    adrp t2, seq_n
    str t0, [t2, :lo12:seq_n]
    mov rax, r13
    str rax, [sp]
    bl pf_known
    ldr t0, [sp, #PF_OWN]           // and the token that closed the object behind them, which
    cbz t0, 93f                     // the sequence does not hold
    ldr eax, [sp, #PF_X]
    LA rcx, pf_tok
    str eax, [rcx, rbp, lsl #2]
    add rbp, rbp, #1
93: bl now_ms                       // of the batch's time, the share of the answer's tokens
    adrp t1, pf_t0
    ldr t0, [t1, :lo12:pf_t0]
    sub rax, rax, t0
    mov r8, rbx
    sub r8, r8, r14
    mul rax, rax, r8
    mov edx, #0
    udiv t0, rax, rbx
    msub rdx, t0, rbx, rax
    mov rax, t0
    adrp t1, pf_ms
    ldr t0, [t1, :lo12:pf_ms]
    add t0, t0, rax
    adrp t2, pf_ms
    str t0, [t2, :lo12:pf_ms]
    adrp t0, pf_logits
    str xzr, [t0, :lo12:pf_logits]
    ldr t0, [sp, #PF_PEND]
    cmn t0, #1
    b.ne .Lheld
    sub rax, rbx, #1                // for gen_begin: the logits behind the last token,
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rax, rax, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rax, rax, t0
    adrp t1, o_logits
    ldr t0, [t1, :lo12:o_logits]
    add rax, rax, t0
    adrp t0, pf_logits
    str rax, [t0, :lo12:pf_logits]
.Lheld:
    adrp t0, pf_n                   // the tokens (pf_tok),
    str rbp, [t0, :lo12:pf_n]
    ldr rax, [sp, #PF_PEND]
    adrp t0, pf_pend                // an end that is chosen already, or the next token
    str rax, [t0, :lo12:pf_pend]
    bl pk_keep
    adrp t0, fb_cur
    ldr rax, [t0, :lo12:fb_cur]
    add rax, rax, #1
    adrp t0, pf_valid
    str rax, [t0, :lo12:pf_valid]
    mov t0, #1
    adrp t1, pf_done
    str t0, [t1, :lo12:pf_done]
    adrp t0, pe_logits              // for chat_complete: the prompt's end
    ldr rax, [t0, :lo12:pe_logits]
    adrp t0, cur_logits
    str rax, [t0, :lo12:cur_logits]
    mov eax, #0
.Lout:
    add sp, sp, #48
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
.Lplain:
    mov rsi, r12
    mov rdx, r13
    add sp, sp, #48
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    b gen_feed

# The logits at rsi as the vector rdi of pk_mem (0 .. AM_TOK_MAX + 1), which is allocated
# the first time.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11.
pk_put:
    PUSH x30
    PUSH rsi
    PUSH rdi
    adrp t0, pk_mem
    ldr rax, [t0, :lo12:pk_mem]
    cbnz rax, 1f
    adrp t0, n_vocab
    ldr rdi, [t0, :lo12:n_vocab]
    lsl rdi, rdi, #2
    mov t0, #(AM_TOK_MAX+2)
    mul rdi, rdi, t0
    bl alloc
    adrp t0, pk_mem
    str rax, [t0, :lo12:pk_mem]
1:  POP rdi
    POP rsi
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    mul rdi, rdi, rcx
    add rdi, rax, rdi, lsl #2
    REP_MOVSD
    POP x30
    ret

# After the batches that brought the answer (rbp tokens in pf_tok, pf_pn tokens of prompt
# in seq, [rsp+8+PF_PEND]): what pf_same needs to give it again.  The logits behind its
# last token are in the workspace when nothing was chosen in them yet (else they are kept already).
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11.
pk_keep:
    PUSH x30
    adrp t0, pk_owner
    str xzr, [t0, :lo12:pk_owner]
    cbz rbp, 9f
    adrp t0, pf_pn
    ldr rax, [t0, :lo12:pf_pn]
    cmp rax, #4096
    b.hi 9f
    ldr t0, [sp, #24]
    cmn t0, #1
    b.ne 1f
    adrp t0, pf_logits
    ldr rsi, [t0, :lo12:pf_logits]
    mov rdi, rbp
    bl pk_put
1:  adrp t0, pf_pn
    ldr rcx, [t0, :lo12:pf_pn]
    adrp t0, pk_n
    str rcx, [t0, :lo12:pk_n]
    LA rsi, seq
    LA rdi, pk_ids
    REP_MOVSD
    adrp t0, pk_len
    str rbp, [t0, :lo12:pk_len]
    adrp t0, seq_n
    ldr rax, [t0, :lo12:seq_n]
    adrp t1, pf_pn
    ldr t0, [t1, :lo12:pf_pn]
    sub rax, rax, t0
    adrp t0, pk_held
    str rax, [t0, :lo12:pk_held]
    adrp t0, pf_noend
    ldr rax, [t0, :lo12:pf_noend]
    adrp t0, pk_noend
    str rax, [t0, :lo12:pk_noend]
    LA rsi, pf_tok
    LA rdi, pk_tok
    mov rcx, rbp
    REP_MOVSD
    adrp t0, fb_cur
    ldr rax, [t0, :lo12:fb_cur]
    add rax, rax, #1
    adrp t0, pk_owner
    str rax, [t0, :lo12:pk_owner]
9:  POP x30
    ret

# From chat_complete, in the place of its call of gen_rewind for a prompt that parts from
# the sequence or is all of it: rdi = the position to go back to -> rax = the new length
# of the sequence as far as the prompt goes.  When the prompt is all of the sequence but
# for what it holds of the answer that came with it the last time (head of the file), and the model's
# choices in the kept logits are that answer again, nothing goes back: the answer waits
# for gen_begin, as after pf_feed, and rax = the length of the prompt.  Else gen_rewind.
# Clobbers all caller-saved registers.
pf_same:
    PUSH x30
    adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    cmp rdi, t0
    b.eq 199f
    POP x30
    b gen_rewind
199:
    adrp t0, fb_cur
    ldr rax, [t0, :lo12:fb_cur]
    add rax, rax, #1
    adrp t1, pk_owner
    ldr t0, [t1, :lo12:pk_owner]
    cmp rax, t0
    b.eq 199f
    POP x30
    b gen_rewind
199:
    adrp t1, pk_n
    ldr t0, [t1, :lo12:pk_n]
    cmp rdi, t0
    b.eq 199f
    POP x30
    b gen_rewind
199:
    adrp t0, pk_held
    ldr rax, [t0, :lo12:pk_held]
    add rax, rax, rdi
    adrp t1, seq_n
    ldr t0, [t1, :lo12:seq_n]
    cmp rax, t0
    b.eq 199f
    POP x30
    b gen_rewind
199:
    adrp t1, spec_on
    ldr t0, [t1, :lo12:spec_on]
    cbnz t0, 199f
    POP x30
    b gen_rewind
199:
    movi v0.4s, #0
    adrp t0, smp_temp
    ldr s31, [t0, :lo12:smp_temp]
    fcmp s0, s31
    b.ge 199f
    POP x30
    b gen_rewind
199:
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 199f
    POP x30
    b gen_rewind
199:
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbz t0w, 199f
    POP x30
    b gen_rewind
199:
    adrp t1, lp_on
    ldr t0, [t1, :lo12:lp_on]
    cbz t0, 199f
    POP x30
    b gen_rewind
199:
    adrp t1, max_new
    ldr t0, [t1, :lo12:max_new]
    cmp t0, #AM_TOK_MAX
    b.hi 199f
    POP x30
    b gen_rewind
199:
    PUSH rdi
    bl sy_is
    POP rdi
    b.eq 199f
    POP x30
    b gen_rewind
199:
    adrp t0, ids                    // the very same prompt,
    ldr rsi, [t0, :lo12:ids]
    LA rdx, pk_ids
    mov ecx, #0
1:  ldr eax, [rsi, rcx, lsl #2]
    ldr t0w, [rdx, rcx, lsl #2]
    cmp eax, t0w
    b.eq 199f
    POP x30
    b gen_rewind
199:
    add rcx, rcx, #1
    cmp rcx, rdi
    b.lo 1b
    LA rsi, seq                     // and behind it in the sequence the answer
    add rsi, rsi, rdi, lsl #2
    LA rdx, pk_tok
    mov ecx, #0
2:  adrp t1, pk_held
    ldr t0, [t1, :lo12:pk_held]
    cmp rcx, t0
    b.hs 21f
    ldr eax, [rsi, rcx, lsl #2]
    ldr t0w, [rdx, rcx, lsl #2]
    cmp eax, t0w
    b.eq 199f
    POP x30
    b gen_rewind
199:
    add rcx, rcx, #1
    b 2b
21: PUSH rbx
    PUSH r12
    PUSH rdi
    mov ebx, #0                     // the model's choices once more, each in a copy of its logits
3:  mov rdi, rbx
    bl pk_work
    adrp t0, cur_logits
    str rax, [t0, :lo12:cur_logits]
    bl sample
    LA rdx, pk_tok
    ldr t0w, [rdx, rbx, lsl #2]
    cmp eax, t0w
    b.ne 8f
    add rbx, rbx, #1
    adrp t1, pk_len
    ldr t0, [t1, :lo12:pk_len]
    cmp rbx, t0
    b.lo 3b
    adrp t0, id_im_end              // the end, when the object is complete and it was not chosen
    ldr r12d, [t0, :lo12:id_im_end]
    adrp t1, pk_noend
    ldr t0, [t1, :lo12:pk_noend]
    cbz t0, 31f
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbz t0, 8f
    mov edi, r12d
    bl jc_tok
    cbz eax, 8f
    mov eax, #0
    b 33f
31: mov rdi, rbx                    // the logits behind the answer, for gen_next
    bl pk_work
    mov r12, #-1
    adrp t0, pk_held
    ldr rcx, [t0, :lo12:pk_held]
    adrp t1, pk_len
    ldr t0, [t1, :lo12:pk_len]
    cmp rcx, t0
    b.eq 33f
    adrp t0, cur_logits             // but gen_next has no place to go on from when the sequence
    str rax, [t0, :lo12:cur_logits]
    bl sample                       // does not hold the answer: the end must be chosen here
    mov r12d, eax
    adrp t1, id_im_end
    ldr t0w, [t1, :lo12:id_im_end]
    cmp eax, t0w
    b.eq 32f
    adrp t1, id_eot
    ldr t0w, [t1, :lo12:id_eot]
    cmp eax, t0w
    b.ne 8f
32: mov eax, #0
33: adrp t0, pf_logits
    str rax, [t0, :lo12:pf_logits]
    adrp t0, pf_pend
    str r12, [t0, :lo12:pf_pend]
    adrp t0, cur_logits
    str xzr, [t0, :lo12:cur_logits]
    LA rsi, pk_tok
    LA rdi, pf_tok
    mov rcx, rbx
    REP_MOVSD
    adrp t0, pf_n
    str rbx, [t0, :lo12:pf_n]
    adrp t0, pf_ms
    str xzr, [t0, :lo12:pf_ms]
    adrp t1, sp_drafts
    ldr t0, [t1, :lo12:sp_drafts]
    add t0, t0, rbx
    adrp t2, sp_drafts
    str t0, [t2, :lo12:sp_drafts]
    adrp t1, sp_accepts
    ldr t0, [t1, :lo12:sp_accepts]
    add t0, t0, rbx
    adrp t2, sp_accepts
    str t0, [t2, :lo12:sp_accepts]
    adrp t0, fb_cur
    ldr rax, [t0, :lo12:fb_cur]
    add rax, rax, #1
    adrp t0, pf_valid
    str rax, [t0, :lo12:pf_valid]
    mov t0, #1
    adrp t1, pf_done
    str t0, [t1, :lo12:pf_done]
    POP rax                         // the prompt is there, all of it
    POP r12
    POP rbx
    POP x30
    ret
8:  bl jc_reset                     // another choice now (other settings): as if none was made
    adrp t0, cur_logits
    str xzr, [t0, :lo12:cur_logits]
    POP rdi
    POP r12
    POP rbx
    POP x30
    b gen_rewind

# The vector rdi of pk_mem, copied to its last one, where a choice may change it.
# -> rax = the copy.  Clobbers rcx, rsi, rdi.
pk_work:
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    adrp t0, pk_mem
    ldr rsi, [t0, :lo12:pk_mem]
    mul rdi, rdi, rcx
    add rsi, rsi, rdi, lsl #2
    mov rdi, rcx
    mov t0, #(AM_TOK_MAX+1)
    mul rdi, rdi, t0
    adrp t0, pk_mem
    ldr rax, [t0, :lo12:pk_mem]
    add rdi, rax, rdi, lsl #2
    mov rax, rdi
    REP_MOVSD
    ret

# The first [rsp+8+PF_A] drafts of the batch (pf_d) are tokens of the answer: behind the
# rbp that are known.  -> rbp counts them.  Clobbers rcx, rdx, rsi, rdi.
pf_known:
    ldr rcx, [sp]
    LA rsi, pf_d
    LA rdi, pf_tok
    add rdi, rdi, rbp, lsl #2
    add rbp, rbp, rcx
    REP_MOVSD
    ret

# The kept answer the drafts are taken from, for the r9 tokens at r10 that are known: the one
# that is expected, or for a JSON answer a longer one that brings it as well.
# -> rsi, or 0.  Clobbers rax, rcx, rdx, rdi, r8, r10, r11.
pf_find:
    PUSH x30
    bl am_find
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbz t0, 199f
    POP x30
    b am_wide
199:
    POP x30
    ret

# The drafts of a batch: what the kept answer at rsi has behind the rbp tokens that are
# known (rbp = 0: all of it), into pf_d.  -> rax = their number, for a JSON answer without
# the last one, which is guessed only (pf_x).  Clobbers rcx, rsi, rdi.
pf_take:
    PUSH x30
    mov rcx, rbp
    LA rdi, pf_d
    bl am_rest
    adrp t0, pf_x
    str xzr, [t0, :lo12:pf_x]
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbz t0, 1f
    sub rax, rax, #1
    mov t0, #1
    adrp t1, pf_x
    str t0, [t1, :lo12:pf_x]
1:  POP x30
    ret

# Is there room for pf_m drafts behind the last batch of a prompt of r13 tokens?  rcx, r11 =
# the tokens of that batch and the number of those before it, as gen_feed cuts them.
# -> CF clear: yes, rcx = the tokens of the last batch and r8 = 1 when the batches before it
# have TMAX tokens each, which is chosen when it saves a pass, else 0.  CF set: no, rcx and
# r11 as they were.  Clobbers rax, rdx, rsi, rdi, r8.
pf_fit:
    sub rsi, r13, #1
    lsr rsi, rsi, #TMAX_L           // batches of TMAX tokens before the last one
    mov rdi, rsi
    lsl rdi, rdi, #TMAX_L
    neg rdi, rdi
    add rdi, rdi, r13               // and its tokens
    adrp t0, pf_m
    ldr rax, [t0, :lo12:pf_m]
    add rdx, rax, rdi
    mov r8d, #0
    add rax, rax, rcx
    cmp rax, #TMAX
    b.hi 1f
    adrp t1, pf_nocut
    ldr t0, [t1, :lo12:pf_nocut]
    cbnz t0, 9f
    cmp rsi, r11                    // gen_feed's cut has the room: is the other a pass less?
    b.hs 9f
    cmp rdx, #TMAX
    b.hi 9f
    b 2f
1:  adrp t1, pf_nocut
    ldr t0, [t1, :lo12:pf_nocut]
    cbnz t0, 8f
    cmp rdx, #TMAX
    b.hi 8f
2:  mov rcx, rdi
    mov r8d, #1
9:  cmp xzr, xzr
    ret
8:  cmn xzr, xzr
    ret

# Is the fiber that runs alone: no request with another one, none in the queue?
# -> ZF set: yes.  Clobbers nothing else.
pf_alone:
    PUSH x30
    adrp t1, fb_on
    ldr t0, [t1, :lo12:fb_on]
    cmp t0, #0
    b.eq 9f
    bl fb_busy
    b.ne 9f
    adrp t1, pq_n
    ldr t0, [t1, :lo12:pq_n]
    cmp t0, #0
9:  POP x30
    ret
