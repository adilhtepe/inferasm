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
#   before the drafts writes set 2 and the first draft reads it.  That is where the conv
#   windows go (post_qkvz).  For the job of the delta rule (delta_job_b) the tokens
#   before the drafts end a sequence of their own (tk_e), so a group of tokens ends
#   there and its rows are written to the set the last of them writes; the drafts begin
#   the next group, which reads them from the set the first of them reads.  Nothing else
#   reads tk_e.  The pass computes every token as before: only where two rows of numbers
#   pass through memory has changed.
# - fwd_part takes that state: the PLE history of set 2 is the columns of the nine
#   positions before the drafts (those of the batch are in its workspaces, those before
#   it were copied from the committed history when the batch was laid out: the pass may
#   write over that one), the sets 0 and 2 change places, and the position, the two last
#   tokens and the draft head's hidden state are those behind the prompt's last token.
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

.equ PT_SET, 2                      # the set of the second state

.section zvars,"aw",@nobits
.balign 8
pt_zero:
pt_k:       .skip 8                 # the last batch keeps the state behind so many of its tokens, 0 = none
pt_bt:      .skip 8                 # the tokens of that batch
            .skip 4096-(.-pt_zero)  # a whole page, as the other z files

.section zcode,"ax",@progbits
.globl pf_lay, fwd_part

pt_err:     .asciz "inferasm: a part of a batch was asked for that the batch did not keep\n"

# From fwd_batch (model.s), in the place of its call of lay_solo: the layout of the batch,
# and for a batch of more than 16 tokens whose fiber asked (pf_cut of zzwith.s) the
# second state, see the head of the file.  Clobbers what lay_solo clobbers: rax, rcx,
# rdx, r8, r9, r10, r11.
pf_lay:
    call lay_solo
    mov qword ptr [rip+pt_k], 0
    mov rax, [rip+bt]
    mov ecx, offset N_SETS
    dec rcx
    cmp rax, rcx
    jbe 9f
    call pf_cut
    test rax, rax
    jz 9f
    mov [rip+pt_k], rax
    mov rcx, [rip+bt]
    mov [rip+pt_bt], rcx
    lea rcx, [rip+tk_e]             # the tokens before the drafts: a sequence that ends there
    xor edx, edx
1:  mov [rcx+rdx*8], rax
    inc rdx
    cmp rdx, rax
    jb 1b
    lea rcx, [rip+sets]
    mov rdx, [rcx+PT_SET*8]
    lea rcx, [rip+tk_wr]
    mov [rcx+rax*8-8], rdx          # the last of them writes the set
    lea rcx, [rip+tk_rd]
    mov [rcx+rax*8], rdx            # and the first draft reads it
    cmp rax, 9
    jae 9f
    push rsi                        # fewer than nine: the columns of the positions before the
    push rdi                        # batch, the last 9 - rax of the committed history, are
    mov ecx, offset HCD             # the first columns of the set's history
    lea rdi, [rdx+O_RING]
    lea rsi, [rip+sets]
    mov rsi, [rsi]
    lea rsi, [rsi+O_RING]
    mov rdx, rax
    imul rdx, rcx
    lea rsi, [rsi+rdx*4]
    neg rax
    add rax, 9
    imul rcx, rax
    rep movsd
    pop rdi
    pop rsi
9:  ret

# Accept the first rdi tokens of the last batch as gen_feed accepts a batch (mtp_fill, the
# commit, mtp_commit): 1 .. its count when it had at most 16 tokens; of a larger one the
# tokens before the drafts, whose state it kept (pf_lay), and no other number.
# Clobbers all caller-saved registers.
fwd_part:
    push rbx
    mov rbx, rdi
    mov eax, offset N_SETS
    dec rax
    cmp [rip+bt], rax
    ja 1f
    call mtp_fill
    mov rdi, rbx
    call fwd_commit
    mov rdi, rbx
    call mtp_commit
    pop rbx
    ret
1:  cmp rbx, [rip+pt_k]
    jne .Lpt_no
    mov rax, [rip+bt]
    cmp rax, [rip+pt_bt]
    jne .Lpt_no
    lea rcx, [rip+sets]             # the history of the set: column j is the position
    mov rdi, [rcx+PT_SET*8]         # 9 - j before the drafts, the token rbx - 9 + j of the
    lea rdi, [rdi+O_RING]           # batch (below 0: before the batch, copied by pf_lay)
    lea rax, [rbx-9]
    mov edx, 9
2:  test rax, rax
    js 3f
    mov rsi, rax
    imul rsi, [rip+ws_size]
    add rsi, [rip+ws_base]
    lea rsi, [rsi+O_nv]
    mov ecx, offset HCD
    push rdi
    rep movsd
    pop rdi
3:  mov ecx, offset HCD
    lea rdi, [rdi+rcx*4]
    inc rax
    dec edx
    jnz 2b
    call mtp_fill                   # (before the position moves: it writes the caches of the
    lea rcx, [rip+sets]             # draft block at the positions of the batch)
    mov rax, [rcx]
    mov rdx, [rcx+PT_SET*8]
    mov [rcx], rdx
    mov [rcx+PT_SET*8], rax
    mov rax, [rip+bt_tok]           # the two last tokens, as fwd_commit sets them
    mov edx, [rax+rbx*4-4]
    mov rcx, [rip+prev1]
    cmp rbx, 2
    jb 4f
    mov ecx, [rax+rbx*4-8]
4:  mov [rip+prev2], rcx
    mov [rip+prev1], rdx
    add [rip+n_past], rbx
    mov qword ptr [rip+pt_k], 0
    mov rdi, rbx
    call mtp_commit
    pop rbx
    ret
.Lpt_no:
    lea rsi, [rip+pt_err]
    jmp die
