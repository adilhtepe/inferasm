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
mc_at:      .skip 8                 # the block model_swap exchanges with mcx
fj_n:       .skip 8                 # fwd_join: the sequences besides the one in mcx,
fj_mc:      .skip FB_N*8            # of each its block,
fj_ids:     .skip FB_N*8            # the ids of its tokens
fj_cnt:     .skip FB_N*8            # and their number
fj_first:   .skip 8                 # tokens of the sequence in mcx
sq_k:       .skip 8                 # gen2, gen4: the sequences,
sq_solo:    .skip 8                 # 1: a pass for each,
sq_new:     .skip 8                 # the tokens to generate,
sq_mc:      .skip FB_N*8            # of each sequence its block (the first: 0, it is in mcx),
sq_text:    .skip FB_N*8            # the ids of its prompt,
sq_len:     .skip FB_N*8            # their number,
sq_at:      .skip FB_N*8            # how many are processed,
sq_out:     .skip FB_N*8            # the generated ids,
sq_next:    .skip FB_N*8            # the next token
sq_ids:     .skip FB_N*8            # and what the pass at hand has of it: ids
sq_cnt:     .skip FB_N*8            # and their number
sq_buf:     .skip 8
            .skip 4096-(.-sq_zero)  # a whole page, as the other z files

.section zcode,"ax",@progbits
.globl seq_slot, fwd_join, cmd_seqs

.balign 8
sq_part:    .quad 9, 5, 16, 16      # tokens of a prompt a pass takes, of each sequence
.if FB_N != 4
.error "sq_part above and the commands gen2 and gen4 are for four sequences"
.endif
sq_state:   .asciz "state "
sq_batch:   .asciz "inferasm: a pass for several sequences takes 1 to 16 tokens of each\n"

# The block of slot rdi -> rax.  Slot 0 is there from model_init on; another one is made: its
# caches (memory is used as far as they grow), its state sets, an empty sequence.  Call once
# for each slot.  Clobbers all caller-saved registers.
seq_slot:
    lea rax, [rip+mcx1]
    test rdi, rdi
    jz 9f
    push rbx
    push r12
    push qword ptr [rip+mc_at]
    mov edi, offset MC_SIZE
    call alloc
    mov rbx, rax
    mov [rip+mc_at], rax
    call model_swap                 # the new one is filled where the routines find it
    xor r12d, r12d
1:  lea rcx, [rip+mcx1]             # the blocks that have caches: those of the other sequences do
    lea rdx, [rip+st_a]
    lea rax, [rip+mcx]
    sub rdx, rax
    add rcx, rdx
    cmp qword ptr [rcx+r12*8], 0
    je 2f
    mov edi, MAX_CTX*1024
    call alloc
    lea rcx, [rip+st_a]
    mov [rcx+r12*8], rax
    mov edi, MAX_CTX*1024
    call alloc
    lea rcx, [rip+st_b]
    mov [rcx+r12*8], rax
    mov edi, 32*128*4
    call alloc
    lea rcx, [rip+st_r]
    mov [rcx+r12*8], rax
    mov edi, (MAX_CTX/4)*512
    call alloc
    lea rcx, [rip+st_p]
    mov [rcx+r12*8], rax
2:  inc r12
    cmp r12, offset N_BLK
    jb 1b
    xor r12d, r12d
3:  mov edi, offset SET_SIZE
    call alloc
    lea rcx, [rip+sets]
    mov [rcx+r12*8], rax
    inc r12
    cmp r12, offset N_SETS
    jb 3b
    mov edi, offset HCD
    imul rdi, rdi, (TMAX+1)*4
    call alloc
    mov [rip+mtp_h], rax
    mov edi, offset HCD
    shl rdi, 2
    call alloc
    mov [rip+mtp_hs], rax
    mov qword ptr [rip+prev1], -1
    mov qword ptr [rip+prev2], -1
    mov rax, [rip+ws0]
    mov [rip+ws_base], rax
    call model_swap
    mov rax, rbx
    pop qword ptr [rip+mc_at]
    pop r12
    pop rbx
9:  ret

# A pass for several sequences: rsi tokens (ids at rdi) of the one in mcx, and of fj_n (1 ..
# FB_N - 1) others, which lie in the blocks fj_mc, the fj_cnt tokens at fj_ids; of each 1 ..
# N_SETS - 1 tokens, N_SETS - 1 being 16.  Every token is computed as fwd_batch computes it
# for its sequence alone.  Afterwards each sequence has its part: the logits of its tokens
# from its ws_base on, its states in its sets; commit each with fwd_commit while it is the
# sequence in mcx (model_swap).  Keeps mc_at.  Clobbers all caller-saved registers.
fwd_join:
    push rbx
    push rbp
    push r12
    mov [rip+fj_first], rsi
    mov qword ptr [rip+bt_big], 0
    lea rbp, [rip+bt_ids]           # where the ids go
    xor ebx, ebx                    # tokens so far
    lea r9, [rip+mcx]
    mov rdx, rdi
    mov rcx, rsi
    call .Lfj_lay
    xor r12d, r12d
1:  lea rax, [rip+fj_mc]
    mov r9, [rax+r12*8]
    lea rax, [rip+fj_ids]
    mov rdx, [rax+r12*8]
    lea rax, [rip+fj_cnt]
    mov rcx, [rax+r12*8]
    call .Lfj_lay
    inc r12
    cmp r12, [rip+fj_n]
    jb 1b
    lea rax, [rip+bt_ids]
    mov [rip+bt_tok], rax
    mov [rip+bt], rbx
    mov rax, [rip+ws0]
    mov [rip+ws_base], rax
    mov qword ptr [rip+fb_two], 1
    call .Lfj_go
    mov rbx, [rip+fj_first]         # each sequence gets its part of the batch
    mov [rip+bt], rbx
    push qword ptr [rip+mc_at]
    xor r12d, r12d
2:  lea rax, [rip+fj_mc]
    mov rax, [rax+r12*8]
    mov [rip+mc_at], rax
    call model_swap
    lea rax, [rip+fj_cnt]
    mov rax, [rax+r12*8]
    mov [rip+bt], rax
    lea rcx, [rip+bt_ids]
    lea rcx, [rcx+rbx*4]
    mov [rip+bt_tok], rcx
    mov rcx, rbx
    imul rcx, [rip+ws_size]
    add rcx, [rip+ws0]
    mov [rip+ws_base], rcx
    add rbx, rax
    call model_swap
    inc r12
    cmp r12, [rip+fj_n]
    jb 2b
    pop qword ptr [rip+mc_at]
    pop r12
    pop rbp
    pop rbx
    ret
.Lfj_go:                            # fwd_batch, from behind its layout on
    push rbx
    push rbp
    push r12
    push r13
    jmp fwd_go
# The rcx tokens at rdx of the sequence r9 go behind the rbx of the batch.
.Lfj_lay:
    lea rax, [rcx-1]
    cmp rax, 15
    ja .Lfj_bad
    xor eax, eax
1:  mov r8d, [rdx+rax*4]
    mov [rbp+rax*4], r8d
    inc rax
    cmp rax, rcx
    jb 1b
    lea rbp, [rbp+rcx*4]
    mov r8, rbx
    add rbx, rcx
    mov rdx, rcx
    jmp lay_seg
.Lfj_bad:
    lea rsi, [rip+sq_batch]
    jmp die

# inferasm gen2 <n> <text A> <text B> <files...>, gen4 with four texts: that many sequences in
# the model at once.  The prompts are processed together, sq_part tokens of each a pass, then n
# greedy tokens of each are generated, one of each a pass (fwd_join).  gen2s and gen4s do the
# same with a pass for each sequence.  They print the ids and a checksum of each sequence's
# state: those of gen2 and gen2s must be the same, and the ids those of `-s 0 gen` for each text (T-TWO).
# From main.s: rbp = argv less the options, rbx = its words, and the name of the command one of
# the four.  Comes back when a word is missing or the number is too large, else ends the program.
# Of the general registers it clobbers rax, rcx, rsi.
cmd_seqs:
    mov rax, [rbp+8]
    movzx ecx, byte ptr [rax+3]
    sub ecx, '0'
    mov [rip+sq_k], rcx
    cmp byte ptr [rax+4], 0
    setne cl
    movzx ecx, cl
    mov [rip+sq_solo], rcx
    mov rax, [rip+sq_k]
    add rax, 4
    cmp rbx, rax
    jb 9f
    mov rsi, [rbp+16]
    call parse_u64
    cmp rax, 1 << 17
    ja 9f
    mov [rip+sq_new], rax
    mov r12, [rip+sq_k]
    add r12, 3                      # the first word that is a file
    call load_files
    call tok_init
    call model_init
    lea rax, [rip+mcx1]             # (the pass of model_localize works on mcx alone)
    mov [rip+mc_at], rax
    call model_localize
    xor ebx, ebx
1:  test rbx, rbx
    jz 2f
    lea rdi, [rbx-1]
    call seq_slot
    lea rcx, [rip+sq_mc]
    mov [rcx+rbx*8], rax
2:  mov edi, 1 << 20
    call alloc
    lea rcx, [rip+sq_out]
    mov [rcx+rbx*8], rax
    mov edi, 1 << 20
    call alloc
    lea rcx, [rip+sq_text]
    mov [rcx+rbx*8], rax
    mov rdi, rax
    mov rsi, [rbp+24+rbx*8]
    xor edx, edx
3:  cmp byte ptr [rsi+rdx], 0
    je 4f
    inc rdx
    jmp 3b
4:  mov ecx, 1 << 18
    call tok_encode
    lea rcx, [rip+sq_len]
    mov [rcx+rbx*8], rax
    inc rbx
    cmp rbx, [rip+sq_k]
    jb 1b
    mov rdi, [rip+state_size]
    call alloc
    mov [rip+sq_buf], rax
5:  xor r13d, r13d                  # the prompts: r13 = tokens in this pass
    xor ebx, ebx
6:  lea rax, [rip+sq_len]
    mov rcx, [rax+rbx*8]
    lea rax, [rip+sq_at]
    mov rdx, [rax+rbx*8]
    sub rcx, rdx
    lea rsi, [rip+sq_part]
    cmp rcx, [rsi+rbx*8]
    cmova rcx, [rsi+rbx*8]
    add [rax+rbx*8], rcx
    lea rax, [rip+sq_text]
    mov rax, [rax+rbx*8]
    lea rax, [rax+rdx*4]
    lea rdx, [rip+sq_ids]
    mov [rdx+rbx*8], rax
    lea rdx, [rip+sq_cnt]
    mov [rdx+rbx*8], rcx
    add r13, rcx
    inc rbx
    cmp rbx, [rip+sq_k]
    jb 6b
    test r13, r13
    jz 7f
    call .Lsq_round
    jmp 5b
7:  xor r14d, r14d                  # generation
8:  cmp r14, [rip+sq_new]
    jae .Lsq_print
    xor ebx, ebx
81: lea rax, [rip+sq_next]
    lea rdx, [rax+rbx*8]
    mov ecx, [rdx]
    lea rax, [rip+sq_out]
    mov rax, [rax+rbx*8]
    mov [rax+r14*4], ecx
    lea rax, [rip+sq_ids]
    mov [rax+rbx*8], rdx
    lea rax, [rip+sq_cnt]
    mov qword ptr [rax+rbx*8], 1
    inc rbx
    cmp rbx, [rip+sq_k]
    jb 81b
    call .Lsq_round
    inc r14
    jmp 8b
9:  ret

.Lsq_print:
    xor ebx, ebx
1:  call .Lsq_name                  # the ids of each on a line,
    lea rax, [rip+sq_out]
    mov r13, [rax+rbx*8]
    xor r12d, r12d
2:  cmp r12, [rip+sq_new]
    jae 3f
    mov eax, [r13+r12*4]
    call out_u64
    mov al, ' '
    call out_char
    inc r12
    jmp 2b
3:  mov al, 10
    call out_char
    inc rbx
    cmp rbx, [rip+sq_k]
    jb 1b
    xor ebx, ebx
4:  call .Lsq_name                  # then the checksums of their states
    lea rsi, [rip+sq_state]
    call out_cstr
    call .Lsq_swap
    mov rdi, [rip+sq_buf]
    call state_save
    mov rsi, [rip+sq_buf]
    mov rcx, [rip+state_size]
    shr rcx, 3
    xor eax, eax
5:  rol rax, 5
    xor rax, [rsi]
    add rsi, 8
    dec rcx
    jnz 5b
    push rax
    call state_hash
    pop rdx
    rol rdx, 7
    xor rax, rdx
    call out_u64
    mov al, 10
    call out_char
    call .Lsq_swap
    inc rbx
    cmp rbx, [rip+sq_k]
    jb 4b
    call out_flush
    jmp exit_ok
.Lsq_name:                          # "A: " for sequence 0
    lea eax, [rbx+'A']
    call out_char
    mov al, ':'
    call out_char
    mov al, ' '
    jmp out_char
# Sequence rbx becomes the one in mcx, or goes back.  Clobbers what model_swap clobbers.
.Lsq_swap:
    lea rax, [rip+sq_mc]
    mov rax, [rax+rbx*8]
    test rax, rax
    jz 1f
    mov [rip+mc_at], rax
    jmp model_swap
1:  ret

# A round: the sq_cnt tokens at sq_ids of each sequence (some may have none) through the
# model, together or (gen2s, gen4s, or when only one has any) one after the other; the most
# likely next token of each to sq_next.  Keeps rbx, rbp, r12 to r15.
.Lsq_round:
    push rbx
    push r12
    push r13
    cmp qword ptr [rip+sq_solo], 0
    jne .Lsq_each
    cmp qword ptr [rip+sq_cnt], 0
    je .Lsq_each                    # (the first one leads a pass)
    xor ecx, ecx                    # the others that have tokens
    mov ebx, 1
1:  lea rax, [rip+sq_cnt]
    mov rdx, [rax+rbx*8]
    test rdx, rdx
    jz 2f
    lea rax, [rip+fj_cnt]
    mov [rax+rcx*8], rdx
    lea rax, [rip+sq_mc]
    mov rdx, [rax+rbx*8]
    lea rax, [rip+fj_mc]
    mov [rax+rcx*8], rdx
    lea rax, [rip+sq_ids]
    mov rdx, [rax+rbx*8]
    lea rax, [rip+fj_ids]
    mov [rax+rcx*8], rdx
    inc ecx
2:  inc ebx
    cmp rbx, [rip+sq_k]
    jb 1b
    test ecx, ecx
    jz .Lsq_each
    mov [rip+fj_n], rcx
    mov rdi, [rip+sq_ids]
    mov rsi, [rip+sq_cnt]
    call fwd_join
    mov r13d, 1                     # the pass was run
    jmp 3f
.Lsq_each:
    xor r13d, r13d
3:  xor ebx, ebx
4:  lea rax, [rip+sq_cnt]
    mov r12, [rax+rbx*8]
    test r12, r12
    jz 6f
    call .Lsq_swap
    test r13, r13
    jnz 5f
    lea rax, [rip+sq_ids]
    mov rdi, [rax+rbx*8]
    mov rsi, r12
    call fwd_batch
5:  call .Lsq_argmax
    push rax                        # the commit reads the ids of the pass: the new token afterwards
    mov rdi, r12
    call fwd_commit
    pop rax
    lea rcx, [rip+sq_next]
    mov [rcx+rbx*8], rax
    call .Lsq_swap
6:  inc rbx
    cmp rbx, [rip+sq_k]
    jb 4b
    pop r13
    pop r12
    pop rbx
    ret
.Lsq_argmax:                        # r12 = tokens of the sequence in the last pass -> rax
    lea rsi, [r12-1]
    imul rsi, [rip+ws_size]
    add rsi, [rip+ws_base]
    add rsi, [rip+o_logits]
    mov rcx, [rip+n_vocab]
    vmovss xmm0, [rsi]
    xor edx, edx
    mov eax, 1
1:  vmovss xmm1, [rsi+rax*4]
    vucomiss xmm1, xmm0
    jbe 2f
    vmovaps xmm0, xmm1
    mov edx, eax
2:  inc rax
    cmp rax, rcx
    jb 1b
    mov eax, edx
    ret
