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
#   (pf_begin), which hands them out first;
# - when one was wrong, the prompt's tokens are committed (fwd_part; of a batch of up to
#   16 tokens also the drafts that were right), and a batch of the answer alone follows:
#   the tokens that are known now and not in the state (the drafts that were right and
#   the model's own token where one was wrong) and, if a kept answer begins like that,
#   the rest of it as drafts.  After two batches with drafts the third has none.
# - when the answer has ended, no batch follows: the model chose the end, or its own token
#   closed the object of a JSON answer (response_format: nothing but the end may come then,
#   jc_tok in gen.s, so a pass would only be asked what is certain).  Then the sequence ends
#   before the tokens of the answer that no batch committed.  They are handed out all the
#   same; a prompt that goes on from this answer reads them with what follows it, and there
#   are no current logits (cur_logits 0), as after gen_rewind.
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

.equ AM_TOK_MAX, 16                 # AM_TOK of zzwhole.s (pf_feed compares)
.equ PK_MAX, 4096                   # a longer prompt is not kept for pf_same
.equ CK_STEP_M, 255                 # CK_STEP - 1 of gen.s (pf_feed compares)

.section zvars,"aw",@nobits
.balign 8
pf_zero:
pf_more:    .skip 8                 # logits also for so many tokens before the last one (fwd_batch)
pf_left:    .skip 8                 # what pf_shift took of it for the batch at hand
pf_owner:   .skip 8                 # 1 + the fiber that asked for them
pf_nohead:  .skip 8                 # 1 + the fiber for which the last chunk of gen_feed is not the end
                                    # of the prompt, 0 = none
pf_done:    .skip 8                 # 1: the checkpoint of the prompt's end was taken before its last batch
pf_pn:      .skip 8                 # where the prompt ends in the sequence (pk_keep)
pf_valid:   .skip 8                 # 1 + the fiber whose tokens wait for gen_begin
pf_m:       .skip 8                 # the drafts of the first batch (pf_take)
pf_x:       .skip 8                 # 1: the guess has one token more behind the drafts (pf_take)
pf_nocut:   .skip 8                 # 1: the batches of this prompt are gen_feed's (pf_fit)
pf_ema:     .skip 8                 # how often the answer was a kept one lately, of 256 (a quarter
                                    # of the way to 0 or 256 with every answer)
pf_n:       .skip 8                 # the tokens that wait,
pf_pend:    .skip 8                 # the token behind them (mostly the end) when it is chosen already, else -1,
pf_logits:  .skip 8                 # and the logits behind the last of them, 0 when that token is chosen
pf_noend:   .skip 8                 # 1: the end was not chosen in logits, the object was complete
pf_ms:      .skip 8                 # what the answer cost while the prompt was read: its share of the
                                    # last batch by its tokens, and every batch of the answer alone
pf_t0:      .skip 8                 # when the batch at hand began (now_ms)
pf_tok:     .skip AM_TOK_MAX*4      # the answer as far as it is known
pf_d:       .skip AM_TOK_MAX*4      # the drafts of the batch
pk_mem:     .skip 8                 # AM_TOK_MAX + 2 vectors of logits: behind the prompt and behind
                                    # each token of the answer that came with it; the last to work in
pk_owner:   .skip 8                 # 1 + the fiber of that prompt, 0 = nothing is kept
pk_n:       .skip 8                 # the tokens of the prompt,
pk_len:     .skip 8                 # of the answer,
pk_held:    .skip 8                 # of those the ones the sequence holds,
pk_noend:   .skip 8                 # pf_noend: there is no vector behind the last one,
pk_tok:     .skip AM_TOK_MAX*4      # the answer,
pk_ids:     .skip PK_MAX*4          # the prompt
            .skip 6*4096-(.-pf_zero)    # whole pages, as the other z files

.section zcode,"ax",@progbits
.globl pf_feed, pf_ckend, pf_begin, pf_head, pf_shift, pf_bt, pf_same, pf_cut

# From gen_feed (gen.s), in the place of its mov eax, 1 (r13 = tokens left, rbx = tokens of
# the chunk): -> eax = 1, the last chunk gets the logits of its last token; or 2 for the
# last chunk when pf_feed of the fiber that runs has the end of the prompt still to come
# (another fiber may read a prompt of its own meanwhile).  Clobbers the flags.
pf_head:
    mov rax, [rip+fb_cur]
    inc rax
    cmp rax, [rip+pf_nohead]
    mov eax, 1
    jne 1f
    cmp r13, rbx
    jne 1f
    mov eax, 2
1:  ret

# From fwd_batch (model.s), in the place of its imul rax, rax, WS_SIZE, with rax = the
# tokens of the batch less one: -> rax = the bytes from the first workspace to that of the
# first token whose logits are wanted: the last one, or pf_more tokens before it when the
# fiber that runs asked for them.  Clobbers the flags.
pf_shift:
    mov qword ptr [rip+pf_left], 0
    push rcx
    mov rcx, [rip+fb_cur]
    inc rcx
    cmp rcx, [rip+pf_owner]
    jne 1f
    mov rcx, [rip+pf_more]
    cmp rcx, rax
    cmova rcx, rax
    mov [rip+pf_left], rcx
    sub rax, rcx
1:  pop rcx
    imul rax, [rip+ws_size]
    ret

# From fwd_batch, in the place of mov qword ptr [rip+bt], 1: the tokens the output layer
# is computed for.  Clobbers rax.
pf_bt:
    mov rax, [rip+pf_left]
    inc rax
    mov [rip+bt], rax
    ret

# For the model, when it lays out a batch of rax tokens (zzpart.s, and the stub of T-STUB):
# -> rax = how many of them stand before the drafts, when the fiber that runs asked for
# logits behind them: the state behind that many is what fwd_part will be asked for.
# 0: nobody asked.  Clobbers the flags.
pf_cut:
    push rcx
    mov rcx, [rip+fb_cur]
    inc rcx
    cmp rcx, [rip+pf_owner]
    jne 1f
    mov rcx, [rip+pf_more]
    test rcx, rcx
    jz 1f
    cmp rcx, rax
    jae 1f
    sub rax, rcx
    pop rcx
    ret
1:  xor eax, eax
    pop rcx
    ret

# From chat_complete (chat.s), in the place of its call of ck_end behind the prompt: the
# checkpoint of the prompt's end, unless pf_feed took it before the last batch (there is
# no state of the prompt's end then: the batch went on into the answer).
# Clobbers all caller-saved registers.
pf_ckend:
    cmp qword ptr [rip+pf_done], 0
    je ck_end
    mov qword ptr [rip+pf_done], 0
    ret

# From gen_begin (gen.s), in the place of its store of 0 to oq_i: that store; then the
# tokens of the answer that were verified with the prompt are what gen_next hands out
# first, the logits behind them are the current ones, and the tokens go where gen_next
# sends what it commits (the kept answers and the corpus, the draft head); and what the
# answer took of the prompt's batches (pf_ms) comes off t_prompt of chat.s.
# Clobbers nothing but the flags and the vector registers.
pf_begin:
    mov qword ptr [rip+oq_i], 0
    cmp qword ptr [rip+pf_valid], 0
    je 9f
    push rax
    mov rax, [rip+fb_cur]
    inc rax
    cmp rax, [rip+pf_valid]
    jne 8f
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    mov qword ptr [rip+pf_valid], 0
    mov rax, [rip+pf_ms]            # the prompt's time ends where the answer's began
    sub [rip+t_prompt], rax
    mov rax, [rip+pf_pend]
    mov [rip+pend_x], rax
    mov rax, [rip+pf_logits]
    mov [rip+cur_logits], rax
    mov rcx, [rip+pf_n]
    mov [rip+oq_n], rcx
    test rcx, rcx
    jz 2f
    lea rsi, [rip+pf_tok]
    lea rdi, [rip+oq]
    rep movsd
    lea rsi, [rip+pf_tok]
    mov rcx, [rip+pf_n]
    call am_add
    cmp dword ptr [rip+sp_mode], 0
    je 2f
    lea rdi, [rip+pf_tok]
    mov rsi, [rip+pf_n]
    call mtp_follow
2:  pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
8:  pop rax
9:  ret

# From chat_complete, in the place of its call of gen_feed for the rest of the prompt:
# rsi = ids, rdx = count (1 or more), -> rax as gen_feed (0; 1: the client left, the
# sequence holds the batches done so far; -1: the context cannot hold them).  The prompt
# is read as gen_feed reads it; where the head of the file allows it, the last batch
# brings the answer along, see there.  Afterwards cur_logits are the logits of the
# prompt's end (in pe_logits already).  Clobbers all caller-saved registers.
.equ PF_OFTEN, 170                  # of 256: the answer was a kept one two times in three lately
.equ PF_A, 0                        # drafts that were right so far (in the frame)
.equ PF_PEND, 8                     # the token behind them that the model chose (mostly the end), or -1
.equ PF_C, 16                       # tokens of the answer that the sequence holds
.equ PF_T, 24                       # tokens of the batch at hand
.equ PF_OWN, 32                     # 1: the last known token is the model's own, not one of the batch
.equ PF_X, 40                       # that token; before the last batch, 1: the batch before it passed
                                    # a multiple of CK_STEP and no checkpoint is taken yet
.equ PF_FRAME, 48
.if TMAX != 128
.error "the shifts by 7 in pf_feed"
.endif
pf_feed:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, PF_FRAME
    mov r12, rsi                    # the tokens to read
    mov r13, rdx                    # and their number
    mov qword ptr [rip+pf_done], 0
    mov qword ptr [rip+pf_valid], 0
    cmp qword ptr [rip+spec_on], 0
    je .Lplain
    vxorps xmm0, xmm0, xmm0
    vucomiss xmm0, [rip+smp_temp]
    jb .Lplain                      # the choice is drawn: only gen_next may draw
    cmp qword ptr [rip+tg_on], 0
    jne .Lplain
    cmp dword ptr [rip+th_eff], 0
    jne .Lplain
    cmp qword ptr [rip+lp_on], 0    # what is chosen here may be nobody's token (zzlogp.s)
    jne .Lplain
    cmp qword ptr [rip+max_new], AM_TOK_MAX
    jbe .Lplain
    call pf_alone
    jnz .Lplain
    call sy_is
    jnz .Lplain
    mov rax, [rip+seq_n]
    lea rax, [rax+r13+AM_TOK_MAX+1]
    cmp rax, MAX_CTX
    ja .Lplain
    mov eax, offset AM_TOK
    cmp eax, AM_TOK_MAX
    jne .Lplain
    mov eax, offset CK_STEP
    cmp eax, CK_STEP_M+1
    jne .Lplain
    mov rdx, [rip+fb_cur]           # a request that ended before its answer began (it gave way, its
    lea rcx, [rip+am_pre]           # client left) had the answer before it counted already, and
    cmp qword ptr [rcx+rdx*8], 0    # made none that could count
    je 10f
    call am_begins
    jmp 12f
10: call am_early                   # the answer before this one counts, if there was one: was it
    cmp qword ptr [rip+am_said], 0  # one of the kept answers, given before?
    je 12f
    mov rcx, [rip+pf_ema]
    mov rdx, rcx
    shr rdx, 2
    sub rcx, rdx
    cmp qword ptr [rip+am_said], 2
    jne 11f
    add rcx, 64
11: mov [rip+pf_ema], rcx
12: lea r10, [rip+pf_tok]
    xor r9d, r9d
    call pf_find                    # the kept answer that is expected
    test rsi, rsi
    jz .Lplain
    cmp qword ptr [rip+pf_ema], PF_OFTEN
    jb .Lplain
    xor ebp, ebp
    call pf_take
    mov [rip+pf_m], rax
    mov qword ptr [rip+pf_nocut], 0
.Lcuts:
    mov rax, [rip+seq_n]            # the batches as gen_feed cuts them: rcx = the tokens of
    mov rcx, r13                    # the last one, r11 = the number of those before it
    xor r11d, r11d
    mov r8d, offset CK_STEP
    lea r9, [r8-1]
1:  mov rdx, rax
    and rdx, r9
    neg rdx
    add rdx, r8
    cmp rdx, TMAX
    jbe 2f
    mov edx, TMAX
2:  cmp rcx, rdx
    jbe 3f
    add rax, rdx
    sub rcx, rdx
    inc r11
    jmp 1b
3:  call pf_fit                     # a cut with room for the drafts
    jnc 35f
    push rcx                        # none: for the expected answer itself, if pf_find gave
    push r11                        # a longer one?
    lea r10, [rip+pf_tok]
    xor r9d, r9d
    call am_find
    call pf_take
    mov [rip+pf_m], rax
    pop r11
    pop rcx
    call pf_fit
    jc .Lplain
35: mov r14, rcx                    # r14 = the tokens of the last batch
    mov qword ptr [rsp+PF_X], 0
    mov rbx, r13
    sub rbx, r14
    jz 4f
    test r8, r8
    jnz .Lcut
    mov rax, [rip+fb_cur]
    inc rax
    mov [rip+pf_nohead], rax
    mov rsi, r12
    mov rdx, rbx
    call gen_feed                   # all but the last batch
    mov qword ptr [rip+pf_nohead], 0
    mov qword ptr [rip+cur_logits], 0
    test rax, rax
    jnz .Lout
    lea r12, [r12+rbx*4]
    jmp 4f
.Lcut:                              # the same in batches of TMAX tokens each, wherever they end
    mov r15, rbx                    # tokens left of them
.Lcut_next:
    mov rax, [rip+feed_hook]
    test rax, rax
    jz 36f
    call rax
    test rax, rax
    mov eax, 1
    jnz .Lout
36: call pf_alone                   # another request came: gen_feed reads the rest, in
    jz 37f                          # batches of the size that is then right
    lea r13, [r14+r15]
    mov qword ptr [rip+pf_nocut], 1
    jmp .Lcuts
37: mov rax, [rip+seq_n]
    lea rdi, [rip+seq]
    lea rdi, [rdi+rax*4]
    push rdi
    mov rsi, r12
    mov ecx, TMAX
    rep movsd
    pop rdi
    mov esi, TMAX
    mov qword ptr [rip+head_last], 2
    call fwd_run
    mov qword ptr [rip+head_last], 0
    call mtp_fill
    mov edi, TMAX
    call fwd_commit
    mov edi, TMAX
    call mtp_commit
    mov qword ptr [rip+cur_logits], 0
    mov rax, [rip+seq_n]
    lea rdx, [rax+TMAX]
    mov [rip+seq_n], rdx
    xor rax, rdx
    and rax, ~CK_STEP_M             # was a multiple of CK_STEP passed?
    setnz al
    movzx eax, al
    add r12, TMAX*4
    sub r15, TMAX
    jz 38f
    test eax, eax
    jz .Lcut_next
    call ck_take
    jmp .Lcut_next
38: mov [rsp+PF_X], rax             # the checkpoint before the last batch is taken below
4:  mov rax, [rip+feed_hook]        # before the last batch, as before every batch
    test rax, rax
    jz 5f
    call rax
    test rax, rax
    mov eax, 1
    jnz .Lout
5:  call pf_alone                   # (the hook may have let a request in)
    jz 51f
    test rbx, rbx                   # then the last batch is gen_feed's; the checkpoint it
    jz 52f                          # would have taken before it, had it read all of the prompt
    cmp qword ptr [rsp+PF_X], 0
    jne 54f
    test qword ptr [rip+seq_n], CK_STEP_M
    jnz 52f
54: call ck_take
52: mov r13, r14
    jmp .Lplain
51: lea rsi, [rip+ck_pos]           # the state before the batch: a checkpoint here, which
    mov rax, [rip+seq_n]            # also stands for the end of the prompt
    xor ecx, ecx
6:  cmp [rsi+rcx*8], rax
    je 7f
    inc ecx
    cmp ecx, offset N_CK
    jb 6b
    call ck_end
7:  mov r15, [rip+seq_n]            # where the batch begins
    lea rax, [r15+r14]
    mov [rip+pf_pn], rax            # and where the prompt ends
    xor ebp, ebp                    # tokens of the answer that are known
    xor ebx, ebx                    # batches run
    mov r13, [rip+pf_m]             # drafts
    mov qword ptr [rsp+PF_PEND], -1
    mov qword ptr [rsp+PF_C], 0
    mov qword ptr [rip+pf_ms], 0
    mov qword ptr [rip+pf_noend], 0
.Lagain:
    mov qword ptr [rsp+PF_OWN], 0
    call now_ms
    mov [rip+pf_t0], rax
    lea rdi, [rip+seq]              # the batch in place: the prompt's tokens (r14: the first
    lea rdi, [rdi+r15*4]            # time), the known ones the sequence does not hold, the drafts
    mov rsi, r12
    mov rcx, r14
    rep movsd
    mov rax, [rsp+PF_C]
    lea rsi, [rip+pf_tok]
    lea rsi, [rsi+rax*4]
    mov rcx, rbp
    sub rcx, rax
    rep movsd
    lea rsi, [rip+pf_d]
    mov rcx, r13
    rep movsd
    mov rax, [rip+pf_x]
    add rax, r13
    add [rip+sp_drafts], rax
    mov rsi, rbp
    sub rsi, [rsp+PF_C]
    add rsi, r14
    add rsi, r13
    mov [rsp+PF_T], rsi
    mov [rip+pf_more], r13          # logits from the last token before the drafts on, and
    mov rax, [rip+fb_cur]           # the state behind it (pf_cut)
    inc rax
    mov [rip+pf_owner], rax
    mov qword ptr [rip+head_last], 1
    lea rdi, [rip+seq]
    lea rdi, [rdi+r15*4]
    call fwd_run
    mov qword ptr [rip+head_last], 0
    mov qword ptr [rip+pf_owner], 0
    mov qword ptr [rip+pf_more], 0
    test rbx, rbx
    jnz 8f
    lea rax, [r14-1]                # the first time: the logits of the prompt's end, kept
    imul rax, [rip+ws_size]         # for the same prompt asked again before a choice
    add rax, [rip+ws_base]          # changes them
    add rax, [rip+o_logits]
    mov rsi, rax
    mov rdi, [rip+pe_logits]
    mov rcx, [rip+n_vocab]
    rep movsd
8:  mov qword ptr [rsp+PF_A], 0
9:  mov rax, [rsp+PF_A]             # the model's choice behind the last known token, and
    cmp rax, r13                    # behind every draft that was right; behind the last one
    jb 91f                          # only in a JSON answer, whose end can be known from it
    cmp qword ptr [rip+jc_on], 0
    je .Lwhole
    lea rcx, [rbp+r13]
    cmp rcx, AM_TOK_MAX
    jae .Lwhole
91: add rax, [rsp+PF_T]
    sub rax, r13
    dec rax
    imul rax, [rip+ws_size]
    add rax, [rip+ws_base]
    add rax, [rip+o_logits]
    mov [rip+cur_logits], rax
    mov rsi, rax                    # kept as they are, before the choice is made in them
    mov rdi, [rsp+PF_A]
    add rdi, rbp
    call pk_put
    call sample
    mov eax, eax
    cmp eax, [rip+id_im_end]
    je .Lend
    cmp eax, [rip+id_eot]
    je .Lend
    mov rcx, [rsp+PF_A]
    lea rsi, [rip+pf_d]
    cmp rcx, r13
    je .Lbehind
    cmp eax, [rsi+rcx*4]
    jne .Lother
    inc qword ptr [rsp+PF_A]
    inc qword ptr [rip+sp_accepts]
    jmp 9b
.Lbehind:                           # the token behind all drafts, which were right
    cmp qword ptr [rip+pf_x], 0
    je 92f
    cmp eax, [rsi+rcx*4]            # it was guessed too
    jne 92f
    inc qword ptr [rip+sp_accepts]
92: mov [rsp+PF_PEND], rax          # gen_next goes on with it,
    mov [rsp+PF_X], rax
    mov edi, [rip+id_im_end]        # or it closed the object: it is the last of the answer
    call jc_tok
    test eax, eax
    jz .Lwhole
    mov eax, [rip+id_im_end]
    mov [rsp+PF_PEND], rax
    mov qword ptr [rip+pf_noend], 1
    mov qword ptr [rsp+PF_OWN], 1
    jmp .Lwhole
.Lother:                            # another token than the draft: it is known now, with
    call pf_known                   # the drafts before it
    lea rsi, [rip+pf_tok]
    mov [rsi+rbp*4], eax
    inc rbp
    mov qword ptr [rsp+PF_OWN], 1
    cmp qword ptr [rip+jc_on], 0
    je .Lback
    mov edi, [rip+id_im_end]        # a JSON answer: may the end come behind it?  Then nothing
    call jc_tok                     # else may, and the answer is all there
    test eax, eax
    jz .Lback
    mov eax, [rip+id_im_end]
    mov [rsp+PF_PEND], rax
    mov qword ptr [rip+pf_noend], 1
    jmp .Lback
.Lend:                              # the answer ends here
    mov [rsp+PF_PEND], rax
    cmp [rsp+PF_A], r13             # behind all drafts: they stay
    je .Lwhole
    call pf_known
.Lback:
    mov rdi, r14                    # what the batch leaves: the state behind the prompt's
    cmp qword ptr [rsp+PF_T], 16    # tokens (zzpart.s keeps it in a batch of more than 16
    ja 1f                           # tokens); a smaller one has the state behind every token:
    mov rax, rbp                    # also behind the known tokens that were in it, which are
    sub rax, [rsp+PF_C]             # all but the model's own token where a draft was wrong
    sub rax, [rsp+PF_OWN]
    add rdi, rax
    add [rsp+PF_C], rax
1:  push rdi
    call fwd_part
    pop rdi
    add [rip+seq_n], rdi
    push rdi
    call now_ms                     # of the batch's time, the commit with it, the share of the
    sub rax, [rip+pf_t0]            # tokens that were not the prompt's
    mov rcx, [rsp+8+PF_T]
    mov r8, rcx
    sub r8, r14
    mul r8
    div rcx
    add [rip+pf_ms], rax
    pop rdi
.ifdef PT_CHECK
    call pt_check
.endif
    mov qword ptr [rip+pf_logits], 0
    cmp qword ptr [rsp+PF_PEND], -1 # the answer has ended: nothing is left to ask the model
    jne .Lheld
    add r15, rdi
    xor r14d, r14d                  # the prompt is read
    inc rbx
    xor r13d, r13d
    mov qword ptr [rip+pf_x], 0
    cmp rbx, 2
    jae 3f
    cmp rbp, AM_TOK_MAX
    jae 3f
    lea r10, [rip+pf_tok]           # a kept answer that begins with what is known: the rest
    mov r9, rbp                     # of it as drafts
    call pf_find
    test rsi, rsi
    jz 3f
    call pf_take
    mov r13, rax
3:  jmp .Lagain                     # the next batch: what is known and not held (the model's own
                                    # token at least), and the drafts
.Lwhole:                            # every draft was right (or there was none): the batch
    call mtp_fill                   # is committed as gen_feed commits one
    mov rdi, [rsp+PF_T]
    mov rbx, rdi
    call fwd_commit
    mov rdi, rbx
    call mtp_commit
    add [rip+seq_n], rbx
    mov rax, r13
    mov [rsp+PF_A], rax
    call pf_known
    cmp qword ptr [rsp+PF_OWN], 0   # and the token that closed the object behind them, which
    je 93f                          # the sequence does not hold
    mov eax, [rsp+PF_X]
    lea rcx, [rip+pf_tok]
    mov [rcx+rbp*4], eax
    inc rbp
93:
    call now_ms                     # of the batch's time, the share of the answer's tokens
    sub rax, [rip+pf_t0]
    mov r8, rbx
    sub r8, r14
    mul r8
    div rbx
    add [rip+pf_ms], rax
    mov qword ptr [rip+pf_logits], 0
    cmp qword ptr [rsp+PF_PEND], -1
    jne .Lheld
    lea rax, [rbx-1]                # for gen_begin: the logits behind the last token,
    imul rax, [rip+ws_size]
    add rax, [rip+ws_base]
    add rax, [rip+o_logits]
    mov [rip+pf_logits], rax
.Lheld:
    mov [rip+pf_n], rbp             # the tokens (pf_tok),
    mov rax, [rsp+PF_PEND]
    mov [rip+pf_pend], rax          # an end that is chosen already, or the next token
    call pk_keep
    mov rax, [rip+fb_cur]
    inc rax
    mov [rip+pf_valid], rax
    mov qword ptr [rip+pf_done], 1
    mov rax, [rip+pe_logits]        # for chat_complete: the prompt's end
    mov [rip+cur_logits], rax
    xor eax, eax
.Lout:
    add rsp, PF_FRAME
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
.Lplain:
    mov rsi, r12
    mov rdx, r13
    add rsp, PF_FRAME
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    jmp gen_feed

# The logits at rsi as the vector rdi of pk_mem (0 .. AM_TOK_MAX + 1), which is allocated
# the first time.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11.
pk_put:
    push rsi
    push rdi
    mov rax, [rip+pk_mem]
    test rax, rax
    jnz 1f
    mov rdi, [rip+n_vocab]
    shl rdi, 2
    imul rdi, rdi, AM_TOK_MAX+2
    call alloc
    mov [rip+pk_mem], rax
1:  pop rdi
    pop rsi
    mov rcx, [rip+n_vocab]
    imul rdi, rcx
    lea rdi, [rax+rdi*4]
    rep movsd
    ret

# After the batches that brought the answer (rbp tokens in pf_tok, pf_pn tokens of prompt
# in seq, [rsp+8+PF_PEND]): what pf_same needs to give it again.  The logits behind its
# last token are in the workspace when nothing was chosen in them yet (else they are kept already).
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11.
pk_keep:
    mov qword ptr [rip+pk_owner], 0
    test rbp, rbp
    jz 9f
    mov rax, [rip+pf_pn]
    cmp rax, PK_MAX
    ja 9f
    cmp qword ptr [rsp+8+PF_PEND], -1
    jne 1f
    mov rsi, [rip+pf_logits]
    mov rdi, rbp
    call pk_put
1:  mov rcx, [rip+pf_pn]
    mov [rip+pk_n], rcx
    lea rsi, [rip+seq]
    lea rdi, [rip+pk_ids]
    rep movsd
    mov [rip+pk_len], rbp
    mov rax, [rip+seq_n]
    sub rax, [rip+pf_pn]
    mov [rip+pk_held], rax
    mov rax, [rip+pf_noend]
    mov [rip+pk_noend], rax
    lea rsi, [rip+pf_tok]
    lea rdi, [rip+pk_tok]
    mov rcx, rbp
    rep movsd
    mov rax, [rip+fb_cur]
    inc rax
    mov [rip+pk_owner], rax
9:  ret

# From chat_complete, in the place of its call of gen_rewind for a prompt that parts from
# the sequence or is all of it: rdi = the position to go back to -> rax = the new length
# of the sequence as far as the prompt goes.  When the prompt is all of the sequence but
# for what it holds of the answer that came with it the last time (head of the file), and the model's
# choices in the kept logits are that answer again, nothing goes back: the answer waits
# for gen_begin, as after pf_feed, and rax = the length of the prompt.  Else gen_rewind.
# Clobbers all caller-saved registers.
pf_same:
    cmp rdi, [rip+n_ids]
    jne gen_rewind
    mov rax, [rip+fb_cur]
    inc rax
    cmp rax, [rip+pk_owner]
    jne gen_rewind
    cmp rdi, [rip+pk_n]
    jne gen_rewind
    mov rax, [rip+pk_held]
    add rax, rdi
    cmp rax, [rip+seq_n]
    jne gen_rewind
    cmp qword ptr [rip+spec_on], 0
    je gen_rewind
    vxorps xmm0, xmm0, xmm0
    vucomiss xmm0, [rip+smp_temp]
    jb gen_rewind
    cmp qword ptr [rip+tg_on], 0
    jne gen_rewind
    cmp dword ptr [rip+th_eff], 0
    jne gen_rewind
    cmp qword ptr [rip+lp_on], 0
    jne gen_rewind
    cmp qword ptr [rip+max_new], AM_TOK_MAX
    jbe gen_rewind
    push rdi
    call sy_is
    pop rdi
    jnz gen_rewind
    mov rsi, [rip+ids]              # the very same prompt,
    lea rdx, [rip+pk_ids]
    xor ecx, ecx
1:  mov eax, [rsi+rcx*4]
    cmp eax, [rdx+rcx*4]
    jne gen_rewind
    inc rcx
    cmp rcx, rdi
    jb 1b
    lea rsi, [rip+seq]              # and behind it in the sequence the answer
    lea rsi, [rsi+rdi*4]
    lea rdx, [rip+pk_tok]
    xor ecx, ecx
2:  cmp rcx, [rip+pk_held]
    jae 21f
    mov eax, [rsi+rcx*4]
    cmp eax, [rdx+rcx*4]
    jne gen_rewind
    inc rcx
    jmp 2b
21:
    push rbx
    push r12
    push rdi
    xor ebx, ebx                    # the model's choices once more, each in a copy of its logits
3:  mov rdi, rbx
    call pk_work
    mov [rip+cur_logits], rax
    call sample
    lea rdx, [rip+pk_tok]
    cmp eax, [rdx+rbx*4]
    jne 8f
    inc rbx
    cmp rbx, [rip+pk_len]
    jb 3b
    mov r12d, [rip+id_im_end]       # the end, when the object is complete and it was not chosen
    cmp qword ptr [rip+pk_noend], 0
    je 31f
    cmp qword ptr [rip+jc_on], 0
    je 8f
    mov edi, r12d
    call jc_tok
    test eax, eax
    jz 8f
    xor eax, eax
    jmp 33f
31: mov rdi, rbx                    # the logits behind the answer, for gen_next
    call pk_work
    mov r12, -1
    mov rcx, [rip+pk_held]
    cmp rcx, [rip+pk_len]
    je 33f
    mov [rip+cur_logits], rax       # but gen_next has no place to go on from when the sequence
    call sample                     # does not hold the answer: the end must be chosen here
    mov r12d, eax
    cmp eax, [rip+id_im_end]
    je 32f
    cmp eax, [rip+id_eot]
    jne 8f
32: xor eax, eax
33: mov [rip+pf_logits], rax
    mov [rip+pf_pend], r12
    mov qword ptr [rip+cur_logits], 0
    lea rsi, [rip+pk_tok]
    lea rdi, [rip+pf_tok]
    mov rcx, rbx
    rep movsd
    mov [rip+pf_n], rbx
    mov qword ptr [rip+pf_ms], 0
    add [rip+sp_drafts], rbx
    add [rip+sp_accepts], rbx
    mov rax, [rip+fb_cur]
    inc rax
    mov [rip+pf_valid], rax
    mov qword ptr [rip+pf_done], 1
    pop rax                         # the prompt is there, all of it
    pop r12
    pop rbx
    ret
8:  call jc_reset                   # another choice now (other settings): as if none was made
    mov qword ptr [rip+cur_logits], 0
    pop rdi
    pop r12
    pop rbx
    jmp gen_rewind

# The vector rdi of pk_mem, copied to its last one, where a choice may change it.
# -> rax = the copy.  Clobbers rcx, rsi, rdi.
pk_work:
    mov rcx, [rip+n_vocab]
    mov rsi, [rip+pk_mem]
    imul rdi, rcx
    lea rsi, [rsi+rdi*4]
    mov rdi, rcx
    imul rdi, rdi, AM_TOK_MAX+1
    mov rax, [rip+pk_mem]
    lea rdi, [rax+rdi*4]
    mov rax, rdi
    rep movsd
    ret

# The first [rsp+8+PF_A] drafts of the batch (pf_d) are tokens of the answer: behind the
# rbp that are known.  -> rbp counts them.  Clobbers rcx, rdx, rsi, rdi.
pf_known:
    mov rcx, [rsp+8+PF_A]
    lea rsi, [rip+pf_d]
    lea rdi, [rip+pf_tok]
    lea rdi, [rdi+rbp*4]
    add rbp, rcx
    rep movsd
    ret

# The kept answer the drafts are taken from, for the r9 tokens at r10 that are known: the one
# that is expected, or for a JSON answer a longer one that brings it as well.
# -> rsi, or 0.  Clobbers rax, rcx, rdx, rdi, r8, r10, r11.
pf_find:
    call am_find
    cmp qword ptr [rip+jc_on], 0
    jne am_wide
    ret

# The drafts of a batch: what the kept answer at rsi has behind the rbp tokens that are
# known (rbp = 0: all of it), into pf_d.  -> rax = their number, for a JSON answer without
# the last one, which is guessed only (pf_x).  Clobbers rcx, rsi, rdi.
pf_take:
    mov rcx, rbp
    lea rdi, [rip+pf_d]
    call am_rest
    mov qword ptr [rip+pf_x], 0
    cmp qword ptr [rip+jc_on], 0
    je 1f
    dec rax
    mov qword ptr [rip+pf_x], 1
1:  ret

# Is there room for pf_m drafts behind the last batch of a prompt of r13 tokens?  rcx, r11 =
# the tokens of that batch and the number of those before it, as gen_feed cuts them.
# -> CF clear: yes, rcx = the tokens of the last batch and r8 = 1 when the batches before it
# have TMAX tokens each, which is chosen when it saves a pass, else 0.  CF set: no, rcx and
# r11 as they were.  Clobbers rax, rdx, rsi, rdi, r8.
pf_fit:
    lea rsi, [r13-1]
    shr rsi, 7                      # batches of TMAX tokens before the last one
    mov rdi, rsi
    shl rdi, 7
    neg rdi
    add rdi, r13                    # and its tokens
    mov rax, [rip+pf_m]
    lea rdx, [rax+rdi]
    xor r8d, r8d
    add rax, rcx
    cmp rax, TMAX
    ja 1f
    cmp qword ptr [rip+pf_nocut], 0
    jne 9f
    cmp rsi, r11                    # gen_feed's cut has the room: is the other a pass less?
    jae 9f
    cmp rdx, TMAX
    ja 9f
    jmp 2f
1:  cmp qword ptr [rip+pf_nocut], 0
    jne 8f
    cmp rdx, TMAX
    ja 8f
2:  mov rcx, rdi
    mov r8d, 1
9:  clc
    ret
8:  stc
    ret

# Is the fiber that runs alone: no request with another one, none in the queue?
# -> ZF set: yes.  Clobbers nothing else.
pf_alone:
    cmp qword ptr [rip+fb_on], 0
    je 9f
    call fb_busy
    jne 9f
    cmp qword ptr [rip+pq_n], 0
9:  ret

.ifdef PT_CHECK
# Only in the program of T-PART (make build/part/inferasm, --defsym PT_CHECK=1): after
# fwd_part took the first rdi tokens of the first batch (the one with tokens of the prompt,
# r14; they lie in the sequence from r15 on), is the state the one that reading these
# tokens leaves, and the position the one behind them?  The state goes
# back to the checkpoint before the batch, gen_feed reads the tokens in batches of their
# own, and the two states are compared byte for byte: the state sets, the hidden state
# the draft head pairs with, the two last tokens, and of the raw indexer keys those of
# the last 16 positions (a draft writes the key of its position over that of the
# position 32 before, in both kinds of batch, model.s, qsa_pool); and the checksum of
# the pooled keys.  A difference ends the program.  Then a line on stderr:
#   inferasm: part <tokens taken> of <tokens of the batch> at <position>
# Keeps every register but rax; the logits of the batch are gone afterwards.
.section zvars
pt_a:       .skip 8                 # the state fwd_part left,
pt_b:       .skip 8                 # the one gen_feed leaves
pt_h:       .skip 8                 # state_hash of the first
pt_line:    .skip 96
.section zcode
pt_diff:    .asciz "inferasm: T-PART: the state fwd_part left is not the one the same tokens leave in batches of their own\n"
pt_ck:      .asciz "inferasm: T-PART: no checkpoint before the batch\n"
pt_s1:      .asciz "inferasm: part "
pt_s2:      .asciz " of "
pt_s3:      .asciz " at "
pt_check:
    test r14, r14
    jnz 1f
    ret
1:  push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    push rbx
    push r12
    mov rbx, rdi                    # the tokens
    cmp qword ptr [rip+pt_a], 0
    jne 2f
    mov rdi, [rip+state_size]
    call alloc
    mov [rip+pt_a], rax
    mov rdi, [rip+state_size]
    call alloc
    mov [rip+pt_b], rax
2:  lea rax, [r15+rbx]               # the position fwd_part left
    cmp rax, [rip+n_past]
    jne .Lpt_diff
    mov rdi, [rip+pt_a]
    call state_save
    call state_hash
    mov [rip+pt_h], rax
    mov rdi, r15
    call gen_rewind
    cmp rax, r15
    jne .Lpt_ck
    mov r12, [rip+cur_logits]
    lea rsi, [rip+seq]
    lea rsi, [rsi+r15*4]
    mov rdx, rbx
    call gen_feed
    mov [rip+cur_logits], r12
    test rax, rax
    jnz .Lpt_diff
    lea rax, [r15+rbx]
    cmp rax, [rip+seq_n]
    jne .Lpt_diff
    cmp rax, [rip+n_past]
    jne .Lpt_diff
    call state_hash
    cmp rax, [rip+pt_h]
    jne .Lpt_diff
    mov rdi, [rip+pt_b]
    call state_save
    mov rsi, [rip+pt_a]             # the state sets
    mov rdi, [rip+pt_b]
    mov ecx, offset SET_SIZE
    repe cmpsb
    jne .Lpt_diff
    xor r8d, r8d                    # the keys of the eleven blocks: 32 of 512 bytes each
3:  xor r9d, r9d
4:  mov rax, [rip+n_past]           # a slot is compared when its position is one of the
    sub rax, r9                     # last 16
    dec rax
    js 5f
    and eax, 31
    shl eax, 9
    push rsi
    push rdi
    add rsi, rax
    add rdi, rax
    mov ecx, 512
    repe cmpsb
    pop rdi
    pop rsi
    jne .Lpt_diff
5:  inc r9d
    cmp r9d, 16
    jb 4b
    add rsi, 32*512
    add rdi, 32*512
    inc r8d
    cmp r8d, 11
    jb 3b
    mov rcx, [rip+state_size]       # the hidden state and the two last tokens: the rest
    sub rcx, offset SET_SIZE
    sub rcx, 11*32*512
    repe cmpsb
    jne .Lpt_diff
    lea rdi, [rip+pt_line]
    lea rsi, [rip+pt_s1]
    call 8f
    mov rax, rbx
    call fmt_u64
    lea rsi, [rip+pt_s2]
    call 8f
    mov rax, [rsp+10*8+8+PF_T]      # (ten pushes and the return address above the frame)
    call fmt_u64
    lea rsi, [rip+pt_s3]
    call 8f
    mov rax, r15
    call fmt_u64
    mov byte ptr [rdi], 10
    lea rsi, [rip+pt_line]
    lea rdx, [rdi+1]
    sub rdx, rsi
    mov eax, SYS_write
    mov edi, 2
    syscall
    pop r12
    pop rbx
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret
8:  mov al, [rsi]                   # a string to the line
    test al, al
    jz 9f
    mov [rdi], al
    inc rsi
    inc rdi
    jmp 8b
9:  ret
.Lpt_diff:
    lea rsi, [rip+pt_diff]
    jmp die
.Lpt_ck:
    lea rsi, [rip+pt_ck]
    jmp die
.endif
