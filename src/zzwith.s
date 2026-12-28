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
# A batch of more than 16 tokens can only be committed whole (fwd_commit).  So:
# - when every draft was right, the batch is committed, and the tokens wait for gen_begin
#   (pf_begin), which hands them out first;
# - when one was wrong, the state goes back to the checkpoint taken before the batch
#   (ck_end; gen_rewind), and the batch is run once more: the prompt's tokens, the tokens
#   that are known now (the drafts that were right and the model's own token where one
#   was wrong) and, if a kept answer begins like that, the rest of it as drafts.  After
#   two such batches the third has no drafts.
# The time the request reports for its prompt ends where the last batch has done its
# share for the prompt: what the answer's tokens took of it, by their number, and the
# batches that were run again, count as time of the answer (pf_ms, taken from t_prompt in
# pf_begin), so the tokens a second the server writes are not better than they are.
#
# In every case the text is the model's own: a token is handed out only when the model
# chose it at its position, and each position is chosen once (the reader of a JSON answer
# takes its tokens in their order).
#
# The same prompt again: after such a batch there is no state of the prompt's end to go
# back to, only the checkpoint before the batch.  So the logits of the prompt's end and
# behind every token of the answer are kept (pk_mem), with the prompt and the answer.  When
# the very same prompt comes while the sequence still ends with that answer, the model's
# choices are made again from the kept logits, and when they are the answer, it is handed
# out without a pass (pf_same).
#
# Only where the choice is certain to be the one gen_next would make later and a wrong
# guess is rare: temperature 0, no tools under a grammar, no reasoning, no decision, the
# other fiber without a request, a last batch of the prompt that has room for the drafts
# (TMAX tokens in all), a kept answer that followed the answers before it at least twice and more than
# twice as often as any other (pf_sure), and guesses that were right four times in five
# lately (pf_ema).  Else the prompt is read as before
# (gen_feed) and the answer is a round of its own.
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
pf_valid:   .skip 8                 # 1 + the fiber whose tokens wait for gen_begin
pf_m:       .skip 8                 # the drafts of the first batch (pf_take)
pf_guess:   .skip 8                 # 1 + the place of the answer that was expected last, 0 = none
pf_ema:     .skip 8                 # how often it was the answer lately, of 256 (a quarter of the
                                    # way to 0 or 256 with every answer)
pf_n:       .skip 8                 # the tokens that wait,
pf_pend:    .skip 8                 # the end token behind them when it is chosen already, else -1,
pf_logits:  .skip 8                 # and the logits behind the last of them
pf_ms:      .skip 8                 # what the answer cost while the prompt was read: its share of the
                                    # last batch by its tokens, and every batch that was run again
pf_t0:      .skip 8                 # when the batch at hand began (now_ms)
pf_tok:     .skip AM_TOK_MAX*4      # the answer as far as it is known
pf_d:       .skip AM_TOK_MAX*4      # the drafts of the batch
pk_mem:     .skip 8                 # AM_TOK_MAX + 2 vectors of logits: behind the prompt and behind
                                    # each token of the answer that came with it; the last to work in
pk_owner:   .skip 8                 # 1 + the fiber of that prompt, 0 = nothing is kept
pk_n:       .skip 8                 # the tokens of the prompt,
pk_len:     .skip 8                 # of the answer,
pk_tok:     .skip AM_TOK_MAX*4      # the answer,
pk_ids:     .skip PK_MAX*4          # the prompt
            .skip 6*4096-(.-pf_zero)    # whole pages, as the other z files

.section zcode,"ax",@progbits
.globl pf_feed, pf_ckend, pf_begin, pf_head, pf_shift, pf_bt, pf_same

pf_gone:    .asciz "inferasm: the checkpoint before the last batch of a prompt is gone\n"

# From gen_feed (gen.s), in the place of its mov eax, 1 (r13 = tokens left, rbx = tokens of
# the chunk): -> eax = 1, the last chunk gets the logits of its last token; or 2 for the
# last chunk when pf_feed of the fiber that runs has the end of the prompt still to come
# (the other fiber may read a prompt of its own meanwhile).  Clobbers the flags.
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

# Is the kept answer am_find gave (r8 = its order, am_other) sure enough for a batch that
# is run again when it is wrong?  By what it followed: the two answers before when one of
# those that fit followed them at all, else the answer before.  At least twice, and more
# than twice as often as the best of the others.  -> CF set: no.  Clobbers rax, rcx, rdx.
pf_sure:
    mov rax, r8
    shr rax, 56                     # how often it followed the two answers before,
    mov rdx, [rip+am_other]
    mov rcx, rdx
    shr rcx, 8                      # and the best of the others
    mov rdx, rax
    or rdx, rcx
    jnz 1f
    mov rax, r8                     # nobody followed those two: the answer before alone
    shr rax, 48
    movzx eax, al
    movzx ecx, byte ptr [rip+am_other]
1:  cmp rax, 2
    jb 9f
    add rcx, rcx
    cmp rcx, rax                    # CF: twice the other is below it
    cmc
9:  ret

# From chat_complete, in the place of its call of gen_feed for the rest of the prompt:
# rsi = ids, rdx = count (1 or more), result as gen_feed (0; 1: the client left, the
# sequence holds the batches done so far; -1: the context cannot hold them).  The prompt
# is read as gen_feed reads it; where the head of the file allows it, the last batch
# brings the answer along, see there.  Afterwards cur_logits are the logits of the
# prompt's end (in pe_logits already).  Clobbers all caller-saved registers.
.equ PF_OFTEN, 205                  # of 256: the answer was the expected one four times in five lately
                                    # (a batch that is run again costs several times what one saves)
.equ PF_A, 0                        # drafts that were right so far (in the frame)
.equ PF_PEND, 8                     # the end token the model chose, or -1
pf_feed:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 16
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
    call am_early                   # the answer before this one counts,
    mov rax, [rip+pf_guess]         # and whether it was the one expected then
    test rax, rax
    jz 10f
    mov rcx, [rip+pf_ema]
    mov rdx, rcx
    shr rdx, 2
    sub rcx, rdx
    cmp rax, [rip+am_prev]
    jne 11f
    add rcx, 64
11: mov [rip+pf_ema], rcx
10: mov qword ptr [rip+pf_guess], 0
    lea r10, [rip+pf_tok]
    xor r9d, r9d
    call am_find                    # the kept answer that is expected
    test rsi, rsi
    jz .Lplain
    mov rax, [rip+am_place]
    inc rax
    mov [rip+pf_guess], rax
    call pf_sure
    jc .Lplain
    cmp qword ptr [rip+pf_ema], PF_OFTEN
    jb .Lplain
    xor ebp, ebp
    call pf_take
    mov [rip+pf_m], rax
    mov rax, [rip+seq_n]            # the batches as gen_feed cuts them: r14 = the tokens of
    mov rcx, r13                    # the last one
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
    jmp 1b
3:  mov rax, [rip+pf_m]             # the batch holds them and the drafts
    add rax, rcx
    cmp rax, TMAX
    ja .Lplain
    mov r14, rcx
    mov rbx, r13
    sub rbx, r14
    jz 4f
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
    test qword ptr [rip+seq_n], CK_STEP_M
    jnz 52f
    call ck_take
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
    xor ebp, ebp                    # tokens of the answer that are known
    xor ebx, ebx                    # batches run
    mov r13, [rip+pf_m]             # drafts
    mov qword ptr [rsp+PF_PEND], -1
    mov qword ptr [rip+pf_ms], 0
.Lagain:
    call now_ms
    mov [rip+pf_t0], rax
    lea rdi, [rip+seq]              # the batch in place: the prompt's tokens, the known
    lea rdi, [rdi+r15*4]            # ones, the drafts
    mov rsi, r12
    mov rcx, r14
    rep movsd
    lea rsi, [rip+pf_tok]
    mov rcx, rbp
    rep movsd
    lea rsi, [rip+pf_d]
    mov rcx, r13
    rep movsd
    add [rip+sp_drafts], r13
    mov [rip+pf_more], r13          # logits from the last token before the drafts on
    mov rax, [rip+fb_cur]
    inc rax
    mov [rip+pf_owner], rax
    mov qword ptr [rip+head_last], 1
    lea rdi, [rip+seq]
    lea rdi, [rdi+r15*4]
    lea rsi, [r14+rbp]
    add rsi, r13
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
    cmp rax, r13                    # behind every draft that was right
    jae .Lwhole
    lea rax, [rax+r14-1]
    add rax, rbp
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
    cmp eax, [rsi+rcx*4]
    jne .Lother
    inc qword ptr [rsp+PF_A]
    inc qword ptr [rip+sp_accepts]
    jmp 9b
.Lother:                            # another token than the draft: it is known now, with
    call pf_known                   # the drafts before it
    lea rsi, [rip+pf_tok]
    mov [rsi+rbp*4], eax
    inc rbp
    jmp .Lback
.Lend:                              # the answer ends here: the batch without drafts
    mov [rsp+PF_PEND], rax
    call pf_known
    mov ebx, 2
.Lback:
    call now_ms                     # the batch was for the answer alone
    sub rax, [rip+pf_t0]
    add [rip+pf_ms], rax
    mov rdi, r15                    # the state before the batch
    call gen_rewind
    cmp rax, r15
    jne .Lgone
    inc rbx
    xor r13d, r13d
    cmp rbx, 2
    jae .Lagain
    cmp rbp, AM_TOK_MAX
    jae .Lagain
    lea r10, [rip+pf_tok]           # a kept answer that begins with what is known
    mov r9, rbp
    call am_find
    test rsi, rsi
    jz .Lagain
    call pf_take
    mov r13, rax
    lea rax, [r14+rbp]              # (what is known fits: it was in the batch before)
    add rax, r13
    cmp rax, TMAX
    jbe .Lagain
    xor r13d, r13d                  # no room for these drafts
    jmp .Lagain
.Lwhole:                            # every draft was right (or there was none): the batch
    call mtp_fill                   # is committed as gen_feed commits one
    lea rdi, [r14+rbp]
    add rdi, r13
    mov rbx, rdi
    call fwd_commit
    mov rdi, rbx
    call mtp_commit
    add [rip+seq_n], rbx
    mov rax, r13
    mov [rsp+PF_A], rax
    call pf_known
    call now_ms                     # of the batch's time, the share of the answer's tokens
    sub rax, [rip+pf_t0]
    mul rbp
    lea rcx, [r14+rbp]
    div rcx
    add [rip+pf_ms], rax
    lea rax, [r14+rbp-1]            # for gen_begin: the logits behind the last token,
    imul rax, [rip+ws_size]
    add rax, [rip+ws_base]
    add rax, [rip+o_logits]
    mov [rip+pf_logits], rax
    mov [rip+pf_n], rbp             # the tokens (pf_tok),
    mov rax, [rsp+PF_PEND]
    mov [rip+pf_pend], rax          # an end that is chosen already
    call pk_keep
    mov rax, [rip+fb_cur]
    inc rax
    mov [rip+pf_valid], rax
    mov qword ptr [rip+pf_done], 1
    mov rax, [rip+pe_logits]        # for chat_complete: the prompt's end
    mov [rip+cur_logits], rax
    xor eax, eax
.Lout:
    add rsp, 16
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
    add rsp, 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    jmp gen_feed
.Lgone:
    lea rsi, [rip+pf_gone]
    jmp die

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

# After a batch that brought the answer (rbp tokens in pf_tok, r15 + r14 tokens of prompt
# in seq, [rsp+8+PF_PEND]): what pf_same needs to give it again.  The logits behind its
# last token are in the workspace when no end was chosen in them yet.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11.
pk_keep:
    mov qword ptr [rip+pk_owner], 0
    test rbp, rbp
    jz 9f
    lea rax, [r15+r14]
    cmp rax, PK_MAX
    ja 9f
    cmp qword ptr [rsp+8+PF_PEND], -1
    jne 1f
    mov rsi, [rip+pf_logits]
    mov rdi, rbp
    call pk_put
1:  lea rcx, [r15+r14]
    mov [rip+pk_n], rcx
    lea rsi, [rip+seq]
    lea rdi, [rip+pk_ids]
    rep movsd
    mov [rip+pk_len], rbp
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
# for the answer that came with it the last time (head of the file), and the model's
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
    mov rax, [rip+pk_len]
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
2:  mov eax, [rsi+rcx*4]
    cmp eax, [rdx+rcx*4]
    jne gen_rewind
    inc rcx
    cmp rcx, [rip+pk_len]
    jb 2b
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
    mov rdi, rbx                    # the logits behind the answer, for gen_next
    call pk_work
    mov [rip+pf_logits], rax
    mov qword ptr [rip+cur_logits], 0
    lea rsi, [rip+pk_tok]
    lea rdi, [rip+pf_tok]
    mov rcx, rbx
    rep movsd
    mov [rip+pf_n], rbx
    mov qword ptr [rip+pf_ms], 0
    add [rip+sp_drafts], rbx
    add [rip+sp_accepts], rbx
    mov qword ptr [rip+pf_pend], -1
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

# The drafts of a batch: what the kept answer at rsi has behind the rbp tokens that are
# known (rbp = 0: all of it), into pf_d.  -> rax = their number.  Clobbers rcx, rsi, rdi.
pf_take:
    mov rcx, rbp
    lea rdi, [rip+pf_d]
    jmp am_rest

# Is the fiber that runs alone: no request with the other one, none in the queue?
# -> ZF set: yes.  Clobbers rax, rcx.
pf_alone:
    cmp qword ptr [rip+fb_on], 0
    je 9f
    mov rax, [rip+fb_cur]
    xor rax, 1
    lea rcx, [rip+fb_state]
    cmp qword ptr [rcx+rax*8], 0
    jne 9f
    cmp qword ptr [rip+pq_n], 0
9:  ret
