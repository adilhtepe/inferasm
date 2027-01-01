# AArch64.  Written by tools/a64/port.py from src/zzzseq.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# inferasm - more than two sequences in the model, and a pass for several of them (D165).
#
# What a sequence has in the model lies in one block (mcx in model.s).  The routines work on
# the one in mcx; the others wait in slots: slot 0 is mcx1 of model.s, the slots behind it
# are made here when they are asked for.  model_swap exchanges mcx with the block mc_at
# names.  A pass knows of every token which block it belongs to (tk_cx), so it can carry the
# tokens of as many sequences as a batch has room for; fwd_join lays such a batch out.
#
# The commands gen2, gen2s, gen4 and gen4s (tests, T-TWO) are here too.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"

.section zvars,"aw",@nobits
.balign 8
.globl mc_at, fj_n, fj_mc, fj_ids, fj_cnt
sq_zero:
mc_at:
    .skip 8                         // the block model_swap exchanges with mcx
fj_n:
    .skip 8                         // fwd_join: the sequences besides the one in mcx,
fj_mc:
    .skip FB_N*8                    // of each its block,
fj_ids:
    .skip FB_N*8                    // the ids of its tokens
fj_cnt:
    .skip FB_N*8                    // and their number
fj_first:
    .skip 8                         // tokens of the sequence in mcx
sq_k:
    .skip 8                         // gen2, gen4: the sequences,
sq_solo:
    .skip 8                         // 1: a pass for each,
sq_new:
    .skip 8                         // the tokens to generate,
sq_mc:
    .skip FB_N*8                    // of each sequence its block (the first: 0, it is in mcx),
sq_text:
    .skip FB_N*8                    // the ids of its prompt,
sq_len:
    .skip FB_N*8                    // their number,
sq_at:
    .skip FB_N*8                    // how many are processed,
sq_out:
    .skip FB_N*8                    // the generated ids,
sq_next:
    .skip FB_N*8                    // the next token
sq_ids:
    .skip FB_N*8                    // and what the pass at hand has of it: ids
sq_cnt:
    .skip FB_N*8                    // and their number
sq_buf:
    .skip 8
    .skip 4096-(.-sq_zero)          // a whole page, as the other z files

.section zcode,"ax",@progbits
.globl seq_slot, fwd_join, cmd_seqs

.balign 8
sq_part:
    .quad 9, 5, 16, 16              // tokens of a prompt a pass takes, of each sequence
sq_state:
    .asciz "state "
sq_batch:
    .asciz "inferasm: a pass for several sequences takes 1 to 16 tokens of each\n"

# The block of slot rdi -> rax.  Slot 0 is there from model_init on; another one is made: its
# caches (memory is used as far as they grow), its state sets, an empty sequence.  Call once
# for each slot.  Clobbers all caller-saved registers.
.balign 4
seq_slot:
    PUSH x30
    LA rax, mcx1
    cbz rdi, 9f
    PUSH rbx
    PUSH r12
    adrp t1, mc_at
    ldr t0, [t1, :lo12:mc_at]
    PUSH t0
    mov edi, #1536
    bl alloc
    mov rbx, rax
    adrp t0, mc_at
    str rax, [t0, :lo12:mc_at]
    bl model_swap                   // the new one is filled where the routines find it
    mov r12d, #0
1:  LA rcx, mcx1                    // the blocks that have caches: those of the other sequences do
    LA rdx, st_a
    LA rax, mcx
    sub rdx, rdx, rax
    add rcx, rcx, rdx
    ldr t0, [rcx, r12, lsl #3]
    cbz t0, 2f
    mov edi, #(MAX_CTX*1024)
    bl alloc
    LA rcx, st_a
    str rax, [rcx, r12, lsl #3]
    mov edi, #(MAX_CTX*1024)
    bl alloc
    LA rcx, st_b
    str rax, [rcx, r12, lsl #3]
    mov edi, #(32*128*4)
    bl alloc
    LA rcx, st_r
    str rax, [rcx, r12, lsl #3]
    mov edi, #((MAX_CTX/4)*512)
    bl alloc
    LA rcx, st_p
    str rax, [rcx, r12, lsl #3]
2:  add r12, r12, #1
    cmp r12, #41
    b.lo 1b
    mov r12d, #0
3:  movz edi, #0x8000
    movk edi, #0x3f1, lsl #16
    bl alloc
    LA rcx, sets
    str rax, [rcx, r12, lsl #3]
    add r12, r12, #1
    cmp r12, #17
    b.lo 3b
    mov edi, #8192
    mov t0, #((TMAX+1)*4)
    mul rdi, rdi, t0
    bl alloc
    adrp t0, mtp_h
    str rax, [t0, :lo12:mtp_h]
    mov edi, #8192
    lsl rdi, rdi, #2
    bl alloc
    adrp t0, mtp_hs
    str rax, [t0, :lo12:mtp_hs]
    mov t0, #-1
    adrp t1, prev1
    str t0, [t1, :lo12:prev1]
    mov t0, #-1
    adrp t1, prev2
    str t0, [t1, :lo12:prev2]
    adrp t0, ws0
    ldr rax, [t0, :lo12:ws0]
    adrp t0, ws_base
    str rax, [t0, :lo12:ws_base]
    bl model_swap
    mov rax, rbx
    POP t0
    adrp t1, mc_at
    str t0, [t1, :lo12:mc_at]
    POP r12
    POP rbx
9:  POP x30
    ret

# A pass for several sequences: rsi tokens (ids at rdi) of the one in mcx, and of fj_n (1 ..
# FB_N - 1) others, which lie in the blocks fj_mc, the fj_cnt tokens at fj_ids; of each 1 ..
# N_SETS - 1 tokens, N_SETS - 1 being 16.  Every token is computed as fwd_batch computes it
# for its sequence alone.  Afterwards each sequence has its part: the logits of its tokens
# from its ws_base on, its states in its sets; commit each with fwd_commit while it is the
# sequence in mcx (model_swap).  Keeps mc_at.  Clobbers all caller-saved registers.
fwd_join:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    adrp t0, fj_first
    str rsi, [t0, :lo12:fj_first]
    adrp t0, bt_big
    str xzr, [t0, :lo12:bt_big]
    LA rbp, bt_ids                  // where the ids go
    mov ebx, #0                     // tokens so far
    LA r9, mcx
    mov rdx, rdi
    mov rcx, rsi
    bl .Lfj_lay
    mov r12d, #0
1:  LA rax, fj_mc
    ldr r9, [rax, r12, lsl #3]
    LA rax, fj_ids
    ldr rdx, [rax, r12, lsl #3]
    LA rax, fj_cnt
    ldr rcx, [rax, r12, lsl #3]
    bl .Lfj_lay
    add r12, r12, #1
    adrp t1, fj_n
    ldr t0, [t1, :lo12:fj_n]
    cmp r12, t0
    b.lo 1b
    LA rax, bt_ids
    adrp t0, bt_tok
    str rax, [t0, :lo12:bt_tok]
    adrp t0, bt
    str rbx, [t0, :lo12:bt]
    adrp t0, ws0
    ldr rax, [t0, :lo12:ws0]
    adrp t0, ws_base
    str rax, [t0, :lo12:ws_base]
    mov t0, #1
    adrp t1, fb_two
    str t0, [t1, :lo12:fb_two]
    bl .Lfj_go
    adrp t0, fj_first               // each sequence gets its part of the batch
    ldr rbx, [t0, :lo12:fj_first]
    adrp t0, bt
    str rbx, [t0, :lo12:bt]
    adrp t1, mc_at
    ldr t0, [t1, :lo12:mc_at]
    PUSH t0
    mov r12d, #0
2:  LA rax, fj_mc
    ldr rax, [rax, r12, lsl #3]
    adrp t0, mc_at
    str rax, [t0, :lo12:mc_at]
    bl model_swap
    LA rax, fj_cnt
    ldr rax, [rax, r12, lsl #3]
    adrp t0, bt
    str rax, [t0, :lo12:bt]
    LA rcx, bt_ids
    add rcx, rcx, rbx, lsl #2
    adrp t0, bt_tok
    str rcx, [t0, :lo12:bt_tok]
    mov rcx, rbx
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rcx, rcx, t0
    adrp t1, ws0
    ldr t0, [t1, :lo12:ws0]
    add rcx, rcx, t0
    adrp t0, ws_base
    str rcx, [t0, :lo12:ws_base]
    add rbx, rbx, rax
    bl model_swap
    add r12, r12, #1
    adrp t1, fj_n
    ldr t0, [t1, :lo12:fj_n]
    cmp r12, t0
    b.lo 2b
    POP t0
    adrp t1, mc_at
    str t0, [t1, :lo12:mc_at]
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
.Lfj_go:
                                    // fwd_batch, from behind its layout on
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    b fwd_go
# The rcx tokens at rdx of the sequence r9 go behind the rbx of the batch.
.Lfj_lay:
    sub rax, rcx, #1
    cmp rax, #15
    b.hi .Lfj_bad
    mov eax, #0
1:  ldr r8d, [rdx, rax, lsl #2]
    str r8d, [rbp, rax, lsl #2]
    add rax, rax, #1
    cmp rax, rcx
    b.lo 1b
    add rbp, rbp, rcx, lsl #2
    mov r8, rbx
    add rbx, rbx, rcx
    mov rdx, rcx
    b lay_seg
.Lfj_bad:
    LA rsi, sq_batch
    b die

# inferasm gen2 <n> <text A> <text B> <files...>, gen4 with four texts: that many sequences in
# the model at once.  The prompts are processed together, sq_part tokens of each a pass, then n
# greedy tokens of each are generated, one of each a pass (fwd_join).  gen2s and gen4s do the
# same with a pass for each sequence.  They print the ids and a checksum of each sequence's
# state: those of gen2 and gen2s must be the same, and the ids those of `-s 0 gen` for each text (T-TWO).
# From main.s: rbp = argv less the options, rbx = its words, and the name of the command one of
# the four.  Comes back when a word is missing or the number is too large, else ends the program.
# Of the general registers it clobbers rax, rcx, rsi.
cmd_seqs:
    PUSH x30
    ldr rax, [rbp, #8]
    ldrb ecx, [rax, #3]
    sub ecx, ecx, #'0'
    adrp t0, sq_k
    str rcx, [t0, :lo12:sq_k]
    ldrb t0w, [rax, #4]
    cmp t0w, #0
    cset ecx, ne
    adrp t0, sq_solo
    str rcx, [t0, :lo12:sq_solo]
    adrp t0, sq_k
    ldr rax, [t0, :lo12:sq_k]
    add rax, rax, #4
    cmp rbx, rax
    b.lo 9f
    ldr rsi, [rbp, #16]
    bl parse_u64
    cmp rax, #131072
    b.hi 9f
    adrp t0, sq_new
    str rax, [t0, :lo12:sq_new]
    adrp t0, sq_k
    ldr r12, [t0, :lo12:sq_k]
    add r12, r12, #3                // the first word that is a file
    bl load_files
    bl tok_init
    bl model_init
    LA rax, mcx1                    // (the pass of model_localize works on mcx alone)
    adrp t0, mc_at
    str rax, [t0, :lo12:mc_at]
    bl model_localize
    mov ebx, #0
1:  cbz rbx, 2f
    sub rdi, rbx, #1
    bl seq_slot
    LA rcx, sq_mc
    str rax, [rcx, rbx, lsl #3]
2:  mov edi, #(1 << 20)
    bl alloc
    LA rcx, sq_out
    str rax, [rcx, rbx, lsl #3]
    mov edi, #(1 << 20)
    bl alloc
    LA rcx, sq_text
    str rax, [rcx, rbx, lsl #3]
    mov rdi, rax
    add t0, rbp, rbx, lsl #3
    ldr rsi, [t0, #24]
    mov edx, #0
3:  ldrb t0w, [rsi, rdx]
    cbz t0w, 4f
    add rdx, rdx, #1
    b 3b
4:  mov ecx, #(1 << 18)
    bl tok_encode
    LA rcx, sq_len
    str rax, [rcx, rbx, lsl #3]
    add rbx, rbx, #1
    adrp t1, sq_k
    ldr t0, [t1, :lo12:sq_k]
    cmp rbx, t0
    b.lo 1b
    adrp t0, state_size
    ldr rdi, [t0, :lo12:state_size]
    bl alloc
    adrp t0, sq_buf
    str rax, [t0, :lo12:sq_buf]
5:  mov r13d, #0                    // the prompts: r13 = tokens in this pass
    mov ebx, #0
6:  LA rax, sq_len
    ldr rcx, [rax, rbx, lsl #3]
    LA rax, sq_at
    ldr rdx, [rax, rbx, lsl #3]
    sub rcx, rcx, rdx
    LA rsi, sq_part
    ldr t0, [rsi, rbx, lsl #3]
    cmp rcx, t0
    ldr t0, [rsi, rbx, lsl #3]
    csel rcx, t0, rcx, hi
    ldr t0, [rax, rbx, lsl #3]
    add t0, t0, rcx
    str t0, [rax, rbx, lsl #3]
    LA rax, sq_text
    ldr rax, [rax, rbx, lsl #3]
    add rax, rax, rdx, lsl #2
    LA rdx, sq_ids
    str rax, [rdx, rbx, lsl #3]
    LA rdx, sq_cnt
    str rcx, [rdx, rbx, lsl #3]
    add r13, r13, rcx
    add rbx, rbx, #1
    adrp t1, sq_k
    ldr t0, [t1, :lo12:sq_k]
    cmp rbx, t0
    b.lo 6b
    cbz r13, 7f
    bl .Lsq_round
    b 5b
7:  mov r14d, #0                    // generation
8:  adrp t1, sq_new
    ldr t0, [t1, :lo12:sq_new]
    cmp r14, t0
    b.hs .Lsq_print
    mov ebx, #0
81: LA rax, sq_next
    add rdx, rax, rbx, lsl #3
    ldr ecx, [rdx]
    LA rax, sq_out
    ldr rax, [rax, rbx, lsl #3]
    str ecx, [rax, r14, lsl #2]
    LA rax, sq_ids
    str rdx, [rax, rbx, lsl #3]
    LA rax, sq_cnt
    mov t0, #1
    str t0, [rax, rbx, lsl #3]
    add rbx, rbx, #1
    adrp t1, sq_k
    ldr t0, [t1, :lo12:sq_k]
    cmp rbx, t0
    b.lo 81b
    bl .Lsq_round
    add r14, r14, #1
    b 8b
9:  POP x30
    ret

.Lsq_print:
    mov ebx, #0
1:  bl .Lsq_name                    // the ids of each on a line,
    LA rax, sq_out
    ldr r13, [rax, rbx, lsl #3]
    mov r12d, #0
2:  adrp t1, sq_new
    ldr t0, [t1, :lo12:sq_new]
    cmp r12, t0
    b.hs 3f
    ldr eax, [r13, r12, lsl #2]
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    add r12, r12, #1
    b 2b
3:  mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    add rbx, rbx, #1
    adrp t1, sq_k
    ldr t0, [t1, :lo12:sq_k]
    cmp rbx, t0
    b.lo 1b
    mov ebx, #0
4:  bl .Lsq_name                    // then the checksums of their states
    LA rsi, sq_state
    bl out_cstr
    bl .Lsq_swap
    adrp t0, sq_buf
    ldr rdi, [t0, :lo12:sq_buf]
    bl state_save
    adrp t0, sq_buf
    ldr rsi, [t0, :lo12:sq_buf]
    adrp t0, state_size
    ldr rcx, [t0, :lo12:state_size]
    lsr rcx, rcx, #3
    mov eax, #0
5:  ror rax, rax, #59
    ldr t0, [rsi]
    eor rax, rax, t0
    add rsi, rsi, #8
    subs rcx, rcx, #1
    b.ne 5b
    PUSH rax
    bl state_hash
    POP rdx
    ror rdx, rdx, #57
    eor rax, rax, rdx
    bl out_u64
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    bl .Lsq_swap
    add rbx, rbx, #1
    adrp t1, sq_k
    ldr t0, [t1, :lo12:sq_k]
    cmp rbx, t0
    b.lo 4b
    bl out_flush
    POP x30
    b exit_ok
.Lsq_name:
                                    // "A: " for sequence 0
    PUSH x30
    add eax, ebx, #'A'
    bl out_char
    mov t0w, #':'
    bfi rax, t0, #0, #8
    bl out_char
    mov t0w, #' '
    bfi rax, t0, #0, #8
    POP x30
    b out_char
# Sequence rbx becomes the one in mcx, or goes back.  Clobbers what model_swap clobbers.
.Lsq_swap:
    LA rax, sq_mc
    ldr rax, [rax, rbx, lsl #3]
    cbz rax, 1f
    adrp t0, mc_at
    str rax, [t0, :lo12:mc_at]
    b model_swap
1:  ret

# A round: the sq_cnt tokens at sq_ids of each sequence (some may have none) through the
# model, together or (gen2s, gen4s, or when only one has any) one after the other; the most
# likely next token of each to sq_next.  Keeps rbx, rbp, r12 to r15.
.Lsq_round:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    adrp t1, sq_solo
    ldr t0, [t1, :lo12:sq_solo]
    cbnz t0, .Lsq_each
    adrp t1, sq_cnt
    ldr t0, [t1, :lo12:sq_cnt]
    cbz t0, .Lsq_each               // (the first one leads a pass)
    mov ecx, #0                     // the others that have tokens
    mov ebx, #1
1:  LA rax, sq_cnt
    ldr rdx, [rax, rbx, lsl #3]
    cbz rdx, 2f
    LA rax, fj_cnt
    str rdx, [rax, rcx, lsl #3]
    LA rax, sq_mc
    ldr rdx, [rax, rbx, lsl #3]
    LA rax, fj_mc
    str rdx, [rax, rcx, lsl #3]
    LA rax, sq_ids
    ldr rdx, [rax, rbx, lsl #3]
    LA rax, fj_ids
    str rdx, [rax, rcx, lsl #3]
    add ecx, ecx, #1
2:  add ebx, ebx, #1
    adrp t1, sq_k
    ldr t0, [t1, :lo12:sq_k]
    cmp rbx, t0
    b.lo 1b
    cbz ecx, .Lsq_each
    adrp t0, fj_n
    str rcx, [t0, :lo12:fj_n]
    adrp t0, sq_ids
    ldr rdi, [t0, :lo12:sq_ids]
    adrp t0, sq_cnt
    ldr rsi, [t0, :lo12:sq_cnt]
    bl fwd_join
    mov r13d, #1                    // the pass was run
    b 3f
.Lsq_each:
    mov r13d, #0
3:  mov ebx, #0
4:  LA rax, sq_cnt
    ldr r12, [rax, rbx, lsl #3]
    cbz r12, 6f
    bl .Lsq_swap
    cbnz r13, 5f
    LA rax, sq_ids
    ldr rdi, [rax, rbx, lsl #3]
    mov rsi, r12
    bl fwd_batch
5:  bl .Lsq_argmax
    PUSH rax                        // the commit reads the ids of the pass: the new token afterwards
    mov rdi, r12
    bl fwd_commit
    POP rax
    LA rcx, sq_next
    str rax, [rcx, rbx, lsl #3]
    bl .Lsq_swap
6:  add rbx, rbx, #1
    adrp t1, sq_k
    ldr t0, [t1, :lo12:sq_k]
    cmp rbx, t0
    b.lo 4b
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Lsq_argmax:
                                    // r12 = tokens of the sequence in the last pass -> rax
    sub rsi, r12, #1
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rsi, rsi, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rsi, rsi, t0
    adrp t1, o_logits
    ldr t0, [t1, :lo12:o_logits]
    add rsi, rsi, t0
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    ldr s0, [rsi]
    mov edx, #0
    mov eax, #1
1:  ldr s1, [rsi, rax, lsl #2]
    fcmp s1, s0
    b.le 2f
    mov v0.16b, v1.16b
    mov edx, eax
2:  add rax, rax, #1
    cmp rax, rcx
    b.lo 1b
    mov eax, edx
    ret
