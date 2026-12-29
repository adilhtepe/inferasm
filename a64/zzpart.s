# AArch64.  Written by tools/a64/port.py from src/zzpart.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# inferasm - the state behind the prompt, kept in a batch that goes on into the answer.
#
# A batch of more than 16 tokens keeps one state, its last: its tokens read and write
# the state sets 0 and 1 in turn, the rows of the delta rule go through a set only
# between two groups of 9 tokens, and the PLE history is written once, for the last
# token.  So such a batch can only be committed whole (fwd_commit), and zzwith.s, which
# puts the drafts of a short answer behind the last tokens of a prompt, had to go back
# to a checkpoint and run the batch again when a draft was wrong.
#
# Here the batch keeps a second state, the one behind the prompt's last token, in set 2:
# - the layout (pf_lay, in the place of fwd_batch's call of lay_solo): the last token
# before the drafts writes set 2 and the first draft reads it.  That is where the conv
# windows go (post_qkvz).  For the job of the delta rule (delta_job_b) the tokens
# before the drafts end a sequence of their own (tk_e), so a group of tokens ends
# there and its rows are written to the set the last of them writes; the drafts begin
# the next group, which reads them from the set the first of them reads.  Nothing else
# reads tk_e.  The pass computes every token as before: only where two rows of numbers
# pass through memory has changed.
# - fwd_part takes that state: the PLE history of set 2 is the columns of the nine
# positions before the drafts (those of the batch are in its workspaces, those before
# it were copied from the committed history when the batch was laid out: the pass may
# write over that one), the sets 0 and 2 change places, and the position, the two last
# tokens and the draft head's hidden state are those behind the prompt's last token.
# A batch of up to 16 tokens keeps the state behind every token; of it fwd_part takes
# any number of tokens, as a round of gen_next does.
#
# The indexer's raw keys and pools need nothing: a draft writes the slot of its position,
# as in every round (qsa_pool: the position 32 before it is at least 16 behind the last
# committed one, and its pool is done), and the caches are indexed by position.
#
# Not in the stub model of T-STUB, which has a fwd_part of its own.  Linked after the
# files that were measured; model.s reaches pf_lay through a call that replaces a call.
.include "defs.inc"

.equ PT_SET, 2                      // the set of the second state

.section zvars,"aw",@nobits
.balign 8
pt_zero:
pt_k:
    .skip 8                         // the last batch keeps the state behind so many of its tokens, 0 = none
pt_bt:
    .skip 8                         // the tokens of that batch
    .skip 4096-(.-pt_zero)          // a whole page, as the other z files

.section zcode,"ax",@progbits
.globl pf_lay, fwd_part

pt_err:
    .asciz "inferasm: a part of a batch was asked for that the batch did not keep\n"

# From fwd_batch (model.s), in the place of its call of lay_solo: the layout of the batch,
# and for a batch of more than 16 tokens whose fiber asked (pf_cut of zzwith.s) the
# second state, see the head of the file.  Clobbers what lay_solo clobbers: rax, rcx,
# rdx, r8, r9, r10, r11.
.balign 4
pf_lay:
    PUSH x30
    bl lay_solo
    adrp t0, pt_k
    str xzr, [t0, :lo12:pt_k]
    adrp t0, bt
    ldr rax, [t0, :lo12:bt]
    mov ecx, #17
    sub rcx, rcx, #1
    cmp rax, rcx
    b.ls 9f
    bl pf_cut
    cbz rax, 9f
    adrp t0, pt_k
    str rax, [t0, :lo12:pt_k]
    adrp t0, bt
    ldr rcx, [t0, :lo12:bt]
    adrp t0, pt_bt
    str rcx, [t0, :lo12:pt_bt]
    LA rcx, tk_e                    // the tokens before the drafts: a sequence that ends there
    mov edx, #0
1:  str rax, [rcx, rdx, lsl #3]
    add rdx, rdx, #1
    cmp rdx, rax
    b.lo 1b
    LA rcx, sets
    ldr rdx, [rcx, #(PT_SET*8)]
    LA rcx, tk_wr
    add t0, rcx, rax, lsl #3        // the last of them writes the set
    str rdx, [t0, #-8]
    LA rcx, tk_rd
    str rdx, [rcx, rax, lsl #3]     // and the first draft reads it
    cmp rax, #9
    b.hs 9f
    PUSH rsi                        // fewer than nine: the columns of the positions before the
    PUSH rdi                        // batch, the last 9 - rax of the committed history, are
    mov ecx, #8192                  // the first columns of the set's history
    LA t0, O_RING
    add rdi, t0, rdx
    LA rsi, sets
    ldr rsi, [rsi]
    LA t0, O_RING
    add rsi, t0, rsi
    mov rdx, rax
    mul rdx, rdx, rcx
    add rsi, rsi, rdx, lsl #2
    neg rax, rax
    add rax, rax, #9
    mul rcx, rcx, rax
    REP_MOVSD
    POP rdi
    POP rsi
9:  POP x30
    ret

# Accept the first rdi tokens of the last batch as gen_feed accepts a batch (mtp_fill, the
# commit, mtp_commit): 1 .. its count when it had at most 16 tokens; of a larger one the
# tokens before the drafts, whose state it kept (pf_lay), and no other number.
# Clobbers all caller-saved registers.
fwd_part:
    PUSH x30
    PUSH rbx
    mov rbx, rdi
    mov eax, #17
    sub rax, rax, #1
    adrp t1, bt
    ldr t0, [t1, :lo12:bt]
    cmp t0, rax
    b.hi 1f
    bl mtp_fill
    mov rdi, rbx
    bl fwd_commit
    mov rdi, rbx
    bl mtp_commit
    POP rbx
    POP x30
    ret
1:  adrp t1, pt_k
    ldr t0, [t1, :lo12:pt_k]
    cmp rbx, t0
    b.ne .Lpt_no
    adrp t0, bt
    ldr rax, [t0, :lo12:bt]
    adrp t1, pt_bt
    ldr t0, [t1, :lo12:pt_bt]
    cmp rax, t0
    b.ne .Lpt_no
    LA rcx, sets                    // the history of the set: column j is the position
    ldr rdi, [rcx, #(PT_SET*8)]     // 9 - j before the drafts, the token rbx - 9 + j of the
    LA t0, O_RING                   // batch (below 0: before the batch, copied by pf_lay)
    add rdi, t0, rdi
    sub rax, rbx, #9
    mov edx, #9
2:  tbnz rax, #63, 3f
    mov rsi, rax
    adrp t1, ws_size
    ldr t0, [t1, :lo12:ws_size]
    mul rsi, rsi, t0
    adrp t1, ws_base
    ldr t0, [t1, :lo12:ws_base]
    add rsi, rsi, t0
    LA t0, O_nv
    add rsi, t0, rsi
    mov ecx, #8192
    PUSH rdi
    REP_MOVSD
    POP rdi
3:  mov ecx, #8192
    add rdi, rdi, rcx, lsl #2
    add rax, rax, #1
    subs edx, edx, #1
    b.ne 2b
    bl mtp_fill                     // (before the position moves: it writes the caches of the
    LA rcx, sets                    // draft block at the positions of the batch)
    ldr rax, [rcx]
    ldr rdx, [rcx, #(PT_SET*8)]
    str rdx, [rcx]
    str rax, [rcx, #(PT_SET*8)]
    adrp t0, bt_tok                 // the two last tokens, as fwd_commit sets them
    ldr rax, [t0, :lo12:bt_tok]
    add t0, rax, rbx, lsl #2
    ldr edx, [t0, #-4]
    adrp t0, prev1
    ldr rcx, [t0, :lo12:prev1]
    cmp rbx, #2
    b.lo 4f
    add t0, rax, rbx, lsl #2
    ldr ecx, [t0, #-8]
4:  adrp t0, prev2
    str rcx, [t0, :lo12:prev2]
    adrp t0, prev1
    str rdx, [t0, :lo12:prev1]
    adrp t1, n_past
    ldr t0, [t1, :lo12:n_past]
    add t0, t0, rbx
    adrp t2, n_past
    str t0, [t2, :lo12:n_past]
    adrp t0, pt_k
    str xzr, [t0, :lo12:pt_k]
    mov rdi, rbx
    bl mtp_commit
    POP rbx
    POP x30
    ret
.Lpt_no:
    LA rsi, pt_err
    POP x30
    b die
