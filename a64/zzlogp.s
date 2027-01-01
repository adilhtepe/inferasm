# AArch64.  Written by tools/a64/port.py from src/zzlogp.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# logprobs of a chat completion: with each token of the content its log-probability, and the most
# probable tokens in its place (top_logprobs, up to 20).
#
# Every token of an answer comes out of sample once, in the order of the answer, those that verify drafts too.  So a record
# is made there (lp_sample): of the logits as the model gave them, before the grammar, the temperature and what else the
# sampler does; among the tokens there are (n_vocab: zzchat.s).
#
# Which tokens became content is not known there, nor in one place: a text is held back as long as it may be a mark or a call,
# and is content later or never.  So the bytes of the tokens that were handed out stand one behind the other in lp_text, and
# what is new in the content is looked for in them (lp_match): it ends where they end, less what is held.  A token is noted
# with the place in the content of its first byte there; one that has none is left out (reasoning, calls, marks, the end).
# The records are written with the content: in a stream with the delta that has this byte (lp_delta), else behind the message
# (lp_tail).  Both stand before a text that begins with "}", which closes "logprobs" here.
#
# What the engine reads with a prompt because it expects an answer (zzwith.s) chooses tokens that nobody may get: it is off then.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"

.equ LP_TOP, 20                     // top_logprobs, at most
.equ LP_N, 16384                    // an answer with logprobs has at most so many tokens
.equ LP_MORE, 64                    // and so many more are chosen that are none of it
.equ LP_AT, 0                       // a record: where its text begins in the content, or -1,
.equ LP_ID, 8                       // the token,
.equ LP_P, 12                       // its log-probability,
.equ LP_POS, 16                     // where its text is in lp_text,
.equ LP_LIST, 24                    // and the most probable: token, log-probability
.equ LP_SIZE, LP_LIST + LP_TOP*8
.equ LP_TEXT, 32 << 20              // bytes of lp_text
.equ HY_FIRST, 0                    // (as in zzzjserve.s)
.equ SP_THINK, 1                    // (as in zzchat.s)
.equ LP_ROOM, 96 << 20              // the response buffer has 128 MB: behind that no more records are written

.section fbss,"aw",@nobits          // per request that runs, see fiber.s
.balign 8
.globl lp_on, lp_bad, lp_rest
lp_on:
    .skip 8                         // 1: the request wants them; 2: and lp_text is full, no more are noted
lp_top:
    .skip 8                         // top_logprobs
lp_bad:
    .skip 8                         // 1: what the request says of them is an error
lp_buf:
    .skip 8                         // the records,
lp_n:
    .skip 8                         // how many were made,
lp_i:
    .skip 8                         // handed out,
lp_r:
    .skip 8                         // known to be content or not,
lp_w:
    .skip 8                         // and written
lp_text:
    .skip 8                         // the bytes of the tokens that were handed out,
lp_t:
    .skip 8                         // how many,
lp_low:
    .skip 8                         // and how many of them are behind what was found last
lp_c:
    .skip 8                         // so much of the content was looked for
lp_tc:
    .skip 8                         // the calls there were then
lp_rest:
    .skip 8                         // bytes at the end of the text that dnc_split has not looked at yet
lp_open:
    .skip 8                         // where in the text the last mark begins that opens a call,
lp_behind:
    .skip 8                         // and what is behind it
lp_y:
    .skip 8                         // room for the probabilities of the whole vocabulary
lp_max:
    .skip 8                         // the largest logit,
lp_ln:
    .skip 8                         // and the logarithm of its probability

.section zcode,"ax",@progbits
.globl lp_begin, lp_sample, lp_take, lp_delta, lp_tail, lp_mark

lp_k:
    .asciz "logprobs"
lp_ktop:
    .asciz "top_logprobs"
lp_e1:
    .asciz "logprobs must be true or false"
lp_e2:
    .asciz "top_logprobs must be a whole number from 0 to 20"
lp_e3:
    .asciz "top_logprobs needs logprobs: true"
lp_j1:
    .asciz "},\"logprobs\":{\"content\":["
lp_j2:
    .asciz "{\"token\":\""
lp_j3:
    .asciz "\",\"logprob\":"
lp_j4:
    .asciz ",\"bytes\":["
lp_j5:
    .asciz "],\"top_logprobs\":["
.balign 8
lp_least:
    .double -9999.0                 // what stands for a probability of 0

# From sb_msgs (zzzschema.s): what the request says of them.  -> rax = 0, or the text of an error.  Clobbers all caller-saved
# registers.
.balign 4
lp_begin:
    PUSH x30
    PUSH rbx
    mov eax, #0
    adrp t0, lp_on
    str rax, [t0, :lo12:lp_on]
    adrp t0, lp_top
    str rax, [t0, :lo12:lp_top]
    adrp t0, lp_n
    str rax, [t0, :lo12:lp_n]
    adrp t0, lp_i
    str rax, [t0, :lo12:lp_i]
    adrp t0, lp_r
    str rax, [t0, :lo12:lp_r]
    adrp t0, lp_w
    str rax, [t0, :lo12:lp_w]
    adrp t0, lp_t
    str rax, [t0, :lo12:lp_t]
    adrp t0, lp_low
    str rax, [t0, :lo12:lp_low]
    adrp t0, lp_c
    str rax, [t0, :lo12:lp_c]
    adrp t0, lp_tc
    str rax, [t0, :lo12:lp_tc]
    adrp t0, lp_rest
    str rax, [t0, :lo12:lp_rest]
    adrp t0, lp_open
    str rax, [t0, :lo12:lp_open]
    adrp t0, lp_behind
    str rax, [t0, :lo12:lp_behind]
    adrp t0, lp_bad
    str rax, [t0, :lo12:lp_bad]
    bl sy_is                        // a decision has its own
    b.ne 8f
    mov ebx, #0
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, lp_k
    bl js_get
    cbz rax, 2f
    ldrb eax, [rax]
    cmp eax, #'f'
    b.eq 2f
    cmp eax, #'n'
    b.eq 2f
    cmp eax, #'t'
    LA rax, lp_e1
    b.ne 81f
    mov ebx, #1
2:  adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, lp_ktop
    bl js_get
    cbz rax, 5f
    mov rsi, rax
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'n'
    b.eq 5f
    sub eax, eax, #'0'
    uxtb t0w, eax
    cmp t0w, #9
    b.hi 7f
    bl js_num
    F2I fcvtzs, rax, d0, t0, t1
    cmp rax, #LP_TOP
    b.hi 7f
    scvtf d1, rax
    fcmp d0, d1
    b.vs 199f
    b.ne 7f
199:
    adrp t0, lp_top
    str rax, [t0, :lo12:lp_top]
    cbz rax, 5f
    cmp ebx, #0
    LA rax, lp_e3
    b.eq 81f
5:  cbz ebx, 8f
    adrp t1, lp_buf
    ldr t0, [t1, :lo12:lp_buf]
    cbnz t0, 6f
    movz edi, #0x2e00
    movk edi, #0x2e, lsl #16
    bl alloc
    adrp t0, lp_buf
    str rax, [t0, :lo12:lp_buf]
    mov edi, #LP_TEXT
    bl alloc
    adrp t0, lp_text
    str rax, [t0, :lo12:lp_text]
    adrp t0, n_vocab
    ldr rdi, [t0, :lo12:n_vocab]
    lsl rdi, rdi, #2
    add rdi, rdi, #32
    bl alloc
    adrp t0, lp_y
    str rax, [t0, :lo12:lp_y]
6:  adrp t1, max_new
    ldr t0, [t1, :lo12:max_new]
    cmp t0, #16384
    b.ls 61f
    mov t0, #LP_N
    adrp t1, max_new
    str t0, [t1, :lo12:max_new]
61: mov t0, #1
    adrp t1, lp_on
    str t0, [t1, :lo12:lp_on]
8:  mov eax, #0
9:  POP rbx
    POP x30
    ret
7:  LA rax, lp_e2
81: mov t0, #1
    adrp t1, lp_bad
    str t0, [t1, :lo12:lp_bad]
    b 9b

# In the place of sample where it gives a token of the answer.  sample writes over the logit of the forbidden token (ban_id).  It is
# put back: the logits behind a prompt are kept for the next request with this prompt, which may allow it -> rax.
# Clobbers all caller-saved registers.
lp_sample:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    adrp t0, cur_logits
    ldr r12, [t0, :lo12:cur_logits]
    mov ebx, #0                     // the record, or 0
    adrp t1, lp_on
    ldr t0, [t1, :lo12:lp_on]
    cbz t0, 1f
    bl lp_match                     // (what became content since the last token)
    adrp t1, lp_n
    ldr t0, [t1, :lo12:lp_n]
    mov t2, #(LP_N + LP_MORE)
    cmp t0, t2
    b.hs 1f
    adrp t1, lp_n
    ldr t0, [t1, :lo12:lp_n]
    mov t2, #LP_SIZE
    mul rbx, t0, t2
    adrp t1, lp_buf
    ldr t0, [t1, :lo12:lp_buf]
    add rbx, rbx, t0
    bl lp_see
1:  adrp t0, ban_id
    ldr rax, [t0, :lo12:ban_id]
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rax, t0
    b.hs 2f
    ldr r13d, [r12, rax, lsl #2]
2:  bl sample
    adrp t0, ban_id
    ldr rcx, [t0, :lo12:ban_id]
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rcx, t0
    b.hs 3f
    str r13d, [r12, rcx, lsl #2]
3:  cbz rbx, 9f
    mov r13, rax
    mov eax, eax
    str eax, [rbx, #LP_ID]
    ldr s0, [r12, rax, lsl #2]
    bl lp_of
    str s0, [rbx, #LP_P]
    mov t0, #-1
    str t0, [rbx]
    adrp t1, lp_n
    ldr t0, [t1, :lo12:lp_n]
    add t0, t0, #1
    adrp t2, lp_n
    str t0, [t2, :lo12:lp_n]
    adrp t1, dnc_on                 // (gen_next hands out later what it drew ahead: lp_take)
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, 4f
    bl lp_hand
4:  mov rax, r13
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The token of the record rbx was handed out: its bytes go to lp_text.  Clobbers rax, rcx, rdx, rsi, rdi.
lp_hand:
    PUSH x30
    ldr edi, [rbx, #LP_ID]
    bl tok_piece
    mov rsi, rax
    mov rcx, rdx
    adrp t0, lp_t
    ldr rax, [t0, :lo12:lp_t]
    str rax, [rbx, #LP_POS]
    add rdx, rdx, rax
    mov t0, #LP_TEXT
    cmp rdx, t0
    b.hi 1f
    adrp t0, lp_t
    str rdx, [t0, :lo12:lp_t]
    ldr edi, [rbx, #LP_ID]
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmp edi, t0w
    b.ne 2f
    adrp t0, lp_open
    str rax, [t0, :lo12:lp_open]
    adrp t0, lp_behind
    str rdx, [t0, :lo12:lp_behind]
2:  adrp t1, lp_i
    ldr t0, [t1, :lo12:lp_i]
    add t0, t0, #1
    adrp t2, lp_i
    str t0, [t2, :lo12:lp_i]
    adrp t0, lp_text
    ldr rdi, [t0, :lo12:lp_text]
    add rdi, rdi, rax
    REP_MOVSB
    POP x30
    ret
1:  mov t0, #2
    adrp t1, lp_on
    str t0, [t1, :lo12:lp_on]
    POP x30
    ret

# The most probable tokens of the logits r12 for the record rbx.  Clobbers all caller-saved registers.
lp_see:
    PUSH x30
    mov rsi, r12
    adrp t0, lp_y
    ldr rdx, [t0, :lo12:lp_y]
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    bl softmax
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    adrp t0, lp_top                 // the list has one at least: the largest is needed
    ldr r10, [t0, :lo12:lp_top]
    cbnz r10, 1f
    mov r10d, #1
1:  mov r9d, #0                     // how many it has
    mov r8d, #0
    movi v1.4s, #0                  // the last of a full list
2:  ldr s0, [r12, r8, lsl #2]
    cmp r9, r10
    b.lo 3f
    fcmp s0, s1
    b.le 6f
    sub rax, r10, #1
    b 4f
3:  mov rax, r9
    add r9, r9, #1
4:
                                    // those below it go down; of equal ones the first token stays first
    cbz rax, 5f
    add t0, rbx, rax, lsl #3
    ldr s2, [t0, #(LP_LIST-4)]
    fcmp s0, s2
    b.le 5f
    add t0, rbx, rax, lsl #3
    ldr rdx, [t0, #(LP_LIST-8)]
    add t0, rbx, rax, lsl #3
    str rdx, [t0, #LP_LIST]
    sub rax, rax, #1
    b 4b
5:  add t0, rbx, rax, lsl #3
    str r8d, [t0, #LP_LIST]
    add t0, rbx, rax, lsl #3
    str s0, [t0, #(LP_LIST+4)]
    add t0, rbx, r9, lsl #3
    ldr s1, [t0, #(LP_LIST-4)]
6:  add r8, r8, #1
    cmp r8, rcx
    b.lo 2b
    ldr s0, [rbx, #(LP_LIST+4)]
    fcvt d0, s0
    adrp t0, lp_max
    str d0, [t0, :lo12:lp_max]
    ldr eax, [rbx, #LP_LIST]
    adrp t0, lp_y
    ldr rdx, [t0, :lo12:lp_y]
    ldr s0, [rdx, rax, lsl #2]
    fcvt d0, s0
    bl sy_ln
    adrp t0, lp_ln
    str d0, [t0, :lo12:lp_ln]
    mov r8d, #0
7:  add t0, rbx, r8, lsl #3
    ldr s0, [t0, #(LP_LIST+4)]
    bl lp_of
    add t0, rbx, r8, lsl #3
    str s0, [t0, #(LP_LIST+4)]
    add r8, r8, #1
    cmp r8, r9
    b.lo 7b
    POP x30
    ret

# The logit xmm0 -> its log-probability: by its distance from the largest, so one too small for a float is right, too.
# Clobbers xmm1.
lp_of:
    fcvt d0, s0
    adrp t0, lp_max
    ldr d31, [t0, :lo12:lp_max]
    fsub d0, d0, d31
    adrp t0, lp_ln
    ldr d31, [t0, :lo12:lp_ln]
    fadd d0, d0, d31
    LA t0, lp_least
    ldr d31, [t0]
    fcmp d0, d31
    fcsel d0, d0, d31, gt
    fcvt s0, d0
    ret

# In chat_complete, in the place of its call of take_token (eax = the token).
# Clobbers all caller-saved registers.
lp_take:
    PUSH x30
    adrp t1, lp_on
    ldr t0, [t1, :lo12:lp_on]
    cmp t0, #1
    b.eq 199f
    POP x30
    b take_token
199:
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, 199f                    // (lp_sample has done it)
    POP x30
    b take_token
199:
    PUSH rbx
    PUSH rax
    bl lp_match
    adrp t0, lp_i                   // gen_next gives them in the order they were drawn in
    ldr rbx, [t0, :lo12:lp_i]
    adrp t1, lp_n
    ldr t0, [t1, :lo12:lp_n]
    cmp rbx, t0
    b.hs 1f
    mov t0, #LP_SIZE
    mul rbx, rbx, t0
    adrp t1, lp_buf
    ldr t0, [t1, :lo12:lp_buf]
    add rbx, rbx, t0
    bl lp_hand
1:  POP rax
    POP rbx
    POP x30
    b take_token

# What is new in the content is looked for in the text of the tokens, that of the reasoning apart.  Clobbers all caller-saved
# registers.
lp_match:
    PUSH x30
    adrp t1, lp_on
    ldr t0, [t1, :lo12:lp_on]
    cmp t0, #1
    b.ne 9f
    PUSH r14
    PUSH r15
    adrp t0, ct_split
    ldr r14, [t0, :lo12:ct_split]
    adrp t1, content                // r14 = where the content begins behind the reasoning,
    ldr t0, [t1, :lo12:content]
    sub r14, r14, t0
    adrp t0, ct_p
    ldr r15, [t0, :lo12:ct_p]
    adrp t1, content                // r15 = where it ends
    ldr t0, [t1, :lo12:content]
    sub r15, r15, t0
    adrp t1, lp_c
    ldr t0, [t1, :lo12:lp_c]
    cmp r15, t0
    b.hs 1f
    adrp t0, lp_c                   // (a stop string was taken away)
    str r15, [t0, :lo12:lp_c]
1:  adrp t0, n_tc                   // the mark that came last opens a call and ended the one before it: that one was made, and
    ldr rax, [t0, :lo12:n_tc]
    adrp t1, lp_tc                  // what is new is not in it
    ldr t0, [t1, :lo12:lp_tc]
    cmp rax, t0
    b.eq 11f
    adrp t0, lp_t
    ldr rax, [t0, :lo12:lp_t]
    adrp t1, lp_behind
    ldr t0, [t1, :lo12:lp_behind]
    cmp rax, t0
    b.ne 11f
    adrp t0, lp_open
    ldr rax, [t0, :lo12:lp_open]
    adrp t1, lp_low
    ldr t0, [t1, :lo12:lp_low]
    cmp rax, t0
    b.ls 11f
    adrp t0, lp_low
    str rax, [t0, :lo12:lp_low]
11: adrp t0, lp_c
    ldr rdi, [t0, :lo12:lp_c]
    mov rsi, r14
    cmp rsi, r15
    csel rsi, r15, rsi, hi
    subs rsi, rsi, rdi
    b.ls 2f
    adrp t1, lp_c
    ldr t0, [t1, :lo12:lp_c]
    add t0, t0, rsi
    adrp t2, lp_c
    str t0, [t2, :lo12:lp_c]
    mov edx, #1
    bl lp_part
2:  adrp t0, lp_c
    ldr rdi, [t0, :lo12:lp_c]
    mov rsi, r15
    subs rsi, rsi, rdi
    b.ls 3f
    adrp t0, lp_c
    str r15, [t0, :lo12:lp_c]
    adrp t0, stop_hit
    ldr rdx, [t0, :lo12:stop_hit]
    bl lp_part
3:  adrp t0, n_tc
    ldr rax, [t0, :lo12:n_tc]
    adrp t0, lp_tc
    str rax, [t0, :lo12:lp_tc]
    bl lp_held                      // what is not held is content by now, or comes no more: a call that was made, white space
    adrp t1, lp_low
    ldr t0, [t1, :lo12:lp_low]
    cmp rax, t0
    b.ls 4f
    adrp t0, lp_low
    str rax, [t0, :lo12:lp_low]
4:  POP r15
    POP r14
9:  POP x30
    ret

# -> rax = where the text of the tokens ends, less what is held back and may be content later.
lp_held:
    adrp t0, lp_t
    ldr rax, [t0, :lo12:lp_t]
    cbz rax, 4f
    adrp t1, lp_behind
    ldr t0, [t1, :lo12:lp_behind]
    cmp rax, t0
    b.eq 5f                         // (a call has just been opened)
    adrp t1, in_tool
    ldr t0, [t1, :lo12:in_tool]
    cbz t0, 1f
    adrp t1, cap_p                  // a call
    ldr t0, [t1, :lo12:cap_p]
    sub rax, rax, t0
    adrp t1, cap
    ldr t0, [t1, :lo12:cap]
    add rax, rax, t0
    adrp t1, lp_behind
    ldr t0, [t1, :lo12:lp_behind]
    cmp rax, t0
    b.ne 3f
5:  adrp t0, lp_open                // with its mark
    ldr rax, [t0, :lo12:lp_open]
    ret
1:  adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 2f
    adrp t1, hy_st
    ldr t0, [t1, :lo12:hy_st]
    cbnz t0, 3f
    adrp t1, hy_n                   // the begin of an answer in channels
    ldr t0, [t1, :lo12:hy_n]
    sub rax, rax, t0
    b 3f
2:  adrp t1, dnc_nheld              // a mark in letters
    ldr t0, [t1, :lo12:dnc_nheld]
    sub rax, rax, t0
    adrp t1, lp_rest
    ldr t0, [t1, :lo12:lp_rest]
    sub rax, rax, t0
3:  tbz rax, #63, 4f
    mov eax, #0
4:  ret

# From dnc_split, where a mark in letters ends (rax = dnc_part) and rcx bytes of the token are behind it: what was in front of the mark is
# looked for now, and nothing later in the mark or before it.  Clobbers all caller-saved registers but rax.
lp_mark:
    PUSH x30
    adrp t1, lp_on
    ldr t0, [t1, :lo12:lp_on]
    cmp t0, #1
    b.ne 9f
    PUSH rax
    adrp t0, lp_rest
    str rcx, [t0, :lo12:lp_rest]
    cmp eax, #SP_THINK
    b.lo 1f
    PUSH rcx
    bl lp_match
    POP rcx
    b 3f
1:  adrp t0, ct_split               // the first: white space in front of it was no text
    ldr rax, [t0, :lo12:ct_split]
    adrp t1, content
    ldr t0, [t1, :lo12:content]
    sub rax, rax, t0
    adrp t0, lp_c
    str rax, [t0, :lo12:lp_c]
    mov edx, #0
2:  adrp t1, lp_i
    ldr t0, [t1, :lo12:lp_i]
    cmp rdx, t0
    b.hs 3f
    mov t0, #LP_SIZE
    mul rax, rdx, t0
    adrp t1, lp_buf
    ldr t0, [t1, :lo12:lp_buf]
    add rax, rax, t0
    mov t0, #-1
    str t0, [rax]
    add rdx, rdx, #1
    b 2b
3:  adrp t0, lp_t
    ldr rax, [t0, :lo12:lp_t]
    sub rax, rax, rcx
    adrp t0, lp_low
    str rax, [t0, :lo12:lp_low]
    POP rax
9:  POP x30
    ret

# The rsi bytes of the content from rdi on (offsets) are new; rdx = 1: more may have stood behind them.  Their tokens are noted.
# r14 as in lp_match.  Clobbers all caller-saved registers.
lp_part:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r15
    mov r12, rdi                    // r12 = where they are,
    mov r13, rsi                    // r13 = how many
    mov r15, rdx
    bl lp_held
    mov rbp, rax                    // rbp = the end of the text
    cbnz r15, 2f
1:  mov rbx, rbp                    // they end there,
    sub rbx, rbx, r13
    bl lp_same
    b.ne .Lp_found
    cbnz r15, 3f
2:  adrp t0, lp_low                 // or follow what was found last, perhaps with white space between them that was left out,
    ldr rbx, [t0, :lo12:lp_low]
21: bl lp_same
    b.ne .Lp_found
    adrp t1, lp_t
    ldr t0, [t1, :lo12:lp_t]
    cmp rbx, t0
    b.hs 22f
    adrp t0, lp_text
    ldr rax, [t0, :lo12:lp_text]
    ldrb t0w, [rax, rbx]
    cmp t0w, #' '
    add rbx, rbx, #1
    b.ls 21b
22: cbnz r15, 1b
3:  adrp t0, lp_r                   // or begin with a token, or behind the white space it begins with,
    ldr r8, [t0, :lo12:lp_r]
31: adrp t1, lp_i
    ldr t0, [t1, :lo12:lp_i]
    cmp r8, t0
    b.hs 4f
    mov t0, #LP_SIZE
    mul r9, r8, t0
    adrp t1, lp_buf
    ldr t0, [t1, :lo12:lp_buf]
    add r9, r9, t0
    ldr edi, [r9, #LP_ID]
    bl tok_piece
    ldr rbx, [r9, #LP_POS]
    add r10, rbx, rdx               // r10 = its end
32: cmp rbx, r10
    b.hs 33f
    bl lp_same
    b.ne .Lp_found
    adrp t0, lp_text
    ldr rax, [t0, :lo12:lp_text]
    ldrb t0w, [rax, rbx]
    cmp t0w, #' '
    add rbx, rbx, #1
    b.ls 32b
33: add r8, r8, #1
    b 31b
# or not all of them stand there in one piece: marks between them were left out, or
# a part was written here.  Then token by token from the end on.
4:  adrp t0, lp_i
    ldr r8, [t0, :lo12:lp_i]
    mov r11d, #0                    // 0: none found yet, 1: the one behind was, 2: one between was not
41: cbz r13, 48f
    adrp t1, lp_r
    ldr t0, [t1, :lo12:lp_r]
    cmp r8, t0
    b.ls 48f
    sub r8, r8, #1
    mov t0, #LP_SIZE
    mul r9, r8, t0
    adrp t1, lp_buf
    ldr t0, [t1, :lo12:lp_buf]
    add r9, r9, t0
    ldr edi, [r9, #LP_ID]
    bl tok_piece
    mov r10, rbp
    ldr t0, [r9, #LP_POS]
    subs r10, r10, t0
    b.ls 41b                        // (held)
    cmp rdx, r10
    csel rdx, r10, rdx, hi
    adrp t0, content
    ldr rsi, [t0, :lo12:content]
    add rsi, rsi, r12
    add rsi, rsi, r13
    add rdi, rax, rdx
    mov ecx, #0                     // rcx = how many bytes of its end are those of the content
42: cmp rcx, rdx
    b.hs 43f
    cmp rcx, r13
    b.hs 43f
    sub rsi, rsi, #1
    sub rdi, rdi, #1
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    ldrb t1w, [rdi]
    cmp t0w, t1w
    add rcx, rcx, #1
    b.eq 42b
    sub rcx, rcx, #1
    add rdi, rdi, #1
43: mov r10, rdx                    // all of them, but for white space it begins with?
    sub r10, r10, rcx
44: cbz r10, 45f
    sub rdi, rdi, #1
    sub r10, r10, #1
    ldrb t0w, [rdi]
    cmp t0w, #' '
    b.ls 44b
    cmp rcx, #2                     // no: a part, when it is long enough to be no accident
    b.lo 46f
    cmp r11d, #1
    b.eq 47f
    b.hi 46f
    cmp rcx, r13
    b.eq 47f
    cmp rcx, #4
    b.hs 47f
    b 46f
45: cbz rcx, 41b                    // (white space that was left out)
    cmp r11d, #2
    b.ne 47f
    cmp rcx, #2
    b.hs 47f
46: cmp r11d, #1
    b.ne 41b
    mov r11d, #2
    b 41b
47: mov r11d, #1
    sub r13, r13, rcx
    add rax, r12, r13
    ldr rcx, [r9]
    cmn rcx, #1
    b.eq 471f
    cmp rcx, r14
    b.hs 41b
471:
    str rax, [r9]
    b 41b
48: cbz r11d, .Lp_none
    adrp t0, lp_low
    str rbp, [t0, :lo12:lp_low]
    adrp t0, lp_r
    ldr r8, [t0, :lo12:lp_r]
49: adrp t1, lp_i
    ldr t0, [t1, :lo12:lp_i]
    cmp r8, t0
    b.hs 8f
    mov t0, #LP_SIZE
    mul r9, r8, t0
    adrp t1, lp_buf
    ldr t0, [t1, :lo12:lp_buf]
    add r9, r9, t0
    ldr t0, [r9, #LP_POS]
    cmp t0, rbp
    b.hs 8f
    add r8, r8, #1
    b 49b

.Lp_found:
                                    // rbx = where they are in the text
    add rbp, rbx, r13
    adrp t0, lp_low
    str rbp, [t0, :lo12:lp_low]
    adrp t0, lp_r
    ldr r8, [t0, :lo12:lp_r]
    cbz r8, 5f
    sub r8, r8, #1                  // (the last token may have begun in the reasoning)
5:  adrp t1, lp_i
    ldr t0, [t1, :lo12:lp_i]
    cmp r8, t0
    b.hs 8f
    mov t0, #LP_SIZE
    mul r9, r8, t0
    adrp t1, lp_buf
    ldr t0, [t1, :lo12:lp_buf]
    add r9, r9, t0
    ldr rcx, [r9, #LP_POS]
    cmp rcx, rbp
    b.hs 8f
    ldr edi, [r9, #LP_ID]
    bl tok_piece
    add rdx, rdx, rcx
    cmp rdx, rbx
    b.ls 7f                         // it is none of them
    cmp rcx, rbx
    csel rcx, rbx, rcx, lo
    sub rcx, rcx, rbx
    add rcx, rcx, r12
    ldr rax, [r9]
    cmn rax, #1
    b.eq 6f
    cmp rax, r14
    b.hs 7f
6:  str rcx, [r9]
7:  add r8, r8, #1
    b 5b
8:  adrp t0, lp_r
    str r8, [t0, :lo12:lp_r]
.Lp_none:
    POP r15
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# Are the r13 bytes of the content at r12 those of the text at rbx?  -> the flag Z when not.  Not before lp_low, nor beyond the end.
# Clobbers rax, rcx, rsi, rdi.
lp_same:
    mov eax, #0
    tbnz rbx, #63, 9f
    adrp t1, lp_low
    ldr t0, [t1, :lo12:lp_low]
    cmp rbx, t0
    b.lo 9f
    add rcx, rbx, r13
    adrp t1, lp_t
    ldr t0, [t1, :lo12:lp_t]
    cmp rcx, t0
    b.hi 9f
    adrp t0, content
    ldr rsi, [t0, :lo12:content]
    add rsi, rsi, r12
    adrp t0, lp_text
    ldr rdi, [t0, :lo12:lp_text]
    add rdi, rdi, rbx
    mov rcx, r13
1:  ldrb eax, [rsi]
    ldrb t0w, [rdi]
    cmp eax, t0w
    b.ne 8f
    add rsi, rsi, #1
    add rdi, rdi, #1
    subs rcx, rcx, #1
    b.ne 1b
    mov eax, #1
    b 9f
8:  mov eax, #0
9:  cmp eax, #0
    ret

# In flush_content, in the place of rb_cstr for what ends the text (rsi).
# Clobbers all caller-saved registers.
lp_delta:
    PUSH x30
    bl rb_cstr
    adrp t1, lp_on
    ldr t0, [t1, :lo12:lp_on]
    cbz t0, 9f
    LA rax, lit28                   // (the reasoning has none)
    adrp t1, fl_lit
    ldr t0, [t1, :lo12:fl_lit]
    cmp rax, t0
    b.ne 9f
    bl lp_match
    adrp t0, ct_sent
    ldr rdx, [t0, :lo12:ct_sent]
    b .Llp_list_in
9:  POP x30
    ret

# At the end of rb_tail (chat.s), in the place of rb_cstr for what follows the message (rsi).
# Clobbers all caller-saved registers.
lp_tail:
    PUSH x30
    adrp t1, lp_on
    ldr t0, [t1, :lo12:lp_on]
    cbnz t0, 199f
    POP x30
    b rb_cstr
199:
    PUSH rsi
    bl lp_match
    adrp t0, ct_split
    ldr rsi, [t0, :lo12:ct_split]
    adrp t0, ct_p
    ldr rdx, [t0, :lo12:ct_p]
    bl utf8_cut
    bl lp_list
    POP rsi
    POP x30
    b rb_cstr

# The records of the content up to rdx that were not written yet.  Clobbers all caller-saved registers.
lp_list:
    PUSH x30
.Llp_list_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rdx
    adrp t1, content                // r12 = the end,
    ldr t0, [t1, :lo12:content]
    sub r12, r12, t0
    adrp t0, ct_split
    ldr r13, [t0, :lo12:ct_split]
    adrp t1, content                // r13 = where the content begins behind the reasoning
    ldr t0, [t1, :lo12:content]
    sub r13, r13, t0
    LA rsi, lp_j1
    bl rb_cstr
    mov r15d, #0                    // 1: one is written
1:  adrp t0, lp_w
    ldr rax, [t0, :lo12:lp_w]
    adrp t1, lp_r
    ldr t0, [t1, :lo12:lp_r]
    cmp rax, t0
    b.hs 9f
    mov t0, #LP_SIZE
    mul rbx, rax, t0
    adrp t1, lp_buf
    ldr t0, [t1, :lo12:lp_buf]
    add rbx, rbx, t0
    ldr rcx, [rbx]
    cmn rcx, #1
    b.eq 2f
    cmp rcx, r12
    b.hs 9f
    cmp rcx, r13
    b.lo 2f
    adrp t0, rb_p
    ldr rax, [t0, :lo12:rb_p]
    adrp t1, rbuf
    ldr t0, [t1, :lo12:rbuf]
    sub rax, rax, t0
    mov t0, #LP_ROOM
    cmp rax, t0
    b.hi 2f
    cbz r15d, 11f
    bl lp_comma
11: mov r15d, #1
    ldr edi, [rbx, #LP_ID]
    ldr s0, [rbx, #LP_P]
    bl lp_one
    LA rsi, lp_j5
    bl rb_cstr
    mov r14d, #0
12: adrp t1, lp_top
    ldr t0, [t1, :lo12:lp_top]
    cmp r14, t0
    b.hs 14f
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp r14, t0
    b.hs 14f
    cbz r14, 13f
    bl lp_comma
13: add t0, rbx, r14, lsl #3
    ldr edi, [t0, #LP_LIST]
    add t0, rbx, r14, lsl #3
    ldr s0, [t0, #(LP_LIST+4)]
    bl lp_one
    mov eax, #('}' << 8 | ']')
    bl lp_two
    add r14, r14, #1
    b 12b
14: mov eax, #('}' << 8 | ']')
    bl lp_two
2:  adrp t1, lp_w
    ldr t0, [t1, :lo12:lp_w]
    add t0, t0, #1
    adrp t2, lp_w
    str t0, [t2, :lo12:lp_w]
    b 1b
9:  mov t0w, #']'
    bfi rax, t0, #0, #8
    bl lp_byte
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# "]}" as al, ah;  ",";  the byte al.  Clobber rax, rdi.
lp_two:
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    strh eax, [rdi]
    adrp t1, rb_p
    ldr t0, [t1, :lo12:rb_p]
    add t0, t0, #2
    adrp t2, rb_p
    str t0, [t2, :lo12:rb_p]
    ret
lp_comma:
    mov t0w, #','
    bfi rax, t0, #0, #8
lp_byte:
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    strb eax, [rdi]
    adrp t1, rb_p
    ldr t0, [t1, :lo12:rb_p]
    add t0, t0, #1
    adrp t2, rb_p
    str t0, [t2, :lo12:rb_p]
    ret

# {"token":...,"logprob":...,"bytes":[... for the token edi with xmm0: what closes them is the caller's.  Clobbers all
# caller-saved registers.
lp_one:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r14
    sub sp, sp, #16
    str s0, [sp]
    bl tok_piece
    mov rbx, rax
    mov r12, rdx
    LA rsi, lp_j2
    bl rb_cstr
    mov rsi, rbx
    mov rdx, r12
    bl rb_esc
    LA rsi, lp_j3
    bl rb_cstr
    ldr s0, [sp]
    fcvt d0, s0
    adrp t0, rb_p
    ldr r14, [t0, :lo12:rb_p]
    bl so_num
    adrp t0, rb_p
    str r14, [t0, :lo12:rb_p]
    LA rsi, lp_j4
    bl rb_cstr
    add r12, r12, rbx
    mov r14, rbx
1:  cmp r14, r12
    b.hs 3f
    cmp r14, rbx
    b.eq 2f
    bl lp_comma
2:  ldrb eax, [r14]
    bl rb_u64
    add r14, r14, #1
    b 1b
3:  add sp, sp, #16
    POP r14
    POP r12
    POP rbx
    POP x30
    ret
