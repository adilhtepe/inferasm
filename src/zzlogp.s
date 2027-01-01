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

.equ LP_TOP, 20                     # top_logprobs, at most
.equ LP_N, 16384                    # an answer with logprobs has at most so many tokens
.equ LP_MORE, 64                    # and so many more are chosen that are none of it
.equ LP_AT, 0                       # a record: where its text begins in the content, or -1,
.equ LP_ID, 8                       # the token,
.equ LP_P, 12                       # its log-probability,
.equ LP_POS, 16                     # where its text is in lp_text,
.equ LP_LIST, 24                    # and the most probable: token, log-probability
.equ LP_SIZE, LP_LIST + LP_TOP*8
.equ LP_TEXT, 32 << 20              # bytes of lp_text
.equ HY_FIRST, 0                    # (as in zzzjserve.s)
.equ SP_THINK, 1                    # (as in zzchat.s)
.equ LP_ROOM, 96 << 20              # the response buffer has 128 MB: behind that no more records are written

.section fbss,"aw",@nobits          # per request that runs, see fiber.s
.balign 8
.globl lp_on, lp_bad, lp_rest
lp_on:      .skip 8                 # 1: the request wants them; 2: and lp_text is full, no more are noted
lp_top:     .skip 8                 # top_logprobs
lp_bad:     .skip 8                 # 1: what the request says of them is an error
lp_buf:     .skip 8                 # the records,
lp_n:       .skip 8                 # how many were made,
lp_i:       .skip 8                 # handed out,
lp_r:       .skip 8                 # known to be content or not,
lp_w:       .skip 8                 # and written
lp_text:    .skip 8                 # the bytes of the tokens that were handed out,
lp_t:       .skip 8                 # how many,
lp_low:     .skip 8                 # and how many of them are behind what was found last
lp_c:       .skip 8                 # so much of the content was looked for
lp_tc:      .skip 8                 # the calls there were then
lp_rest:    .skip 8                 # bytes at the end of the text that dnc_split has not looked at yet
lp_open:    .skip 8                 # where in the text the last mark begins that opens a call,
lp_behind:  .skip 8                 # and what is behind it
lp_y:       .skip 8                 # room for the probabilities of the whole vocabulary
lp_max:     .skip 8                 # the largest logit,
lp_ln:      .skip 8                 # and the logarithm of its probability

.section zcode,"ax",@progbits
.balign 32
.globl lp_begin, lp_sample, lp_take, lp_delta, lp_tail, lp_mark

lp_k:       .asciz "logprobs"
lp_ktop:    .asciz "top_logprobs"
lp_e1:      .asciz "logprobs must be true or false"
lp_e2:      .asciz "top_logprobs must be a whole number from 0 to 20"
lp_e3:      .asciz "top_logprobs needs logprobs: true"
lp_j1:      .asciz "},\"logprobs\":{\"content\":["
lp_j2:      .asciz "{\"token\":\""
lp_j3:      .asciz "\",\"logprob\":"
lp_j4:      .asciz ",\"bytes\":["
lp_j5:      .asciz "],\"top_logprobs\":["
.balign 8
lp_least:   .double -9999.0         # what stands for a probability of 0

# From sb_msgs (zzzschema.s): what the request says of them.  -> rax = 0, or the text of an error.  Clobbers all caller-saved
# registers.
lp_begin:
    push rbx
    xor eax, eax
    mov [rip+lp_on], rax
    mov [rip+lp_top], rax
    mov [rip+lp_n], rax
    mov [rip+lp_i], rax
    mov [rip+lp_r], rax
    mov [rip+lp_w], rax
    mov [rip+lp_t], rax
    mov [rip+lp_low], rax
    mov [rip+lp_c], rax
    mov [rip+lp_tc], rax
    mov [rip+lp_rest], rax
    mov [rip+lp_open], rax
    mov [rip+lp_behind], rax
    mov [rip+lp_bad], rax
    call sy_is                      # a decision has its own
    jnz 8f
    xor ebx, ebx
    mov rsi, [rip+body]
    lea rdi, [rip+lp_k]
    call js_get
    test rax, rax
    jz 2f
    mov al, [rax]
    cmp al, 'f'
    je 2f
    cmp al, 'n'
    je 2f
    cmp al, 't'
    lea rax, [rip+lp_e1]
    jne 81f
    mov ebx, 1
2:  mov rsi, [rip+body]
    lea rdi, [rip+lp_ktop]
    call js_get
    test rax, rax
    jz 5f
    mov rsi, rax
    mov al, [rsi]
    cmp al, 'n'
    je 5f
    sub al, '0'
    cmp al, 9
    ja 7f
    call js_num
    vcvttsd2si rax, xmm0
    cmp rax, LP_TOP
    ja 7f
    vcvtsi2sd xmm1, xmm1, rax
    vucomisd xmm0, xmm1
    jne 7f
    mov [rip+lp_top], rax
    test rax, rax
    jz 5f
    test ebx, ebx
    lea rax, [rip+lp_e3]
    jz 81f
5:  test ebx, ebx
    jz 8f
    cmp qword ptr [rip+lp_buf], 0
    jne 6f
    mov edi, (LP_N + LP_MORE)*LP_SIZE
    call alloc
    mov [rip+lp_buf], rax
    mov edi, LP_TEXT
    call alloc
    mov [rip+lp_text], rax
    mov rdi, [rip+n_vocab]
    lea rdi, [rdi*4+32]
    call alloc
    mov [rip+lp_y], rax
6:  cmp qword ptr [rip+max_new], LP_N
    jbe 61f
    mov qword ptr [rip+max_new], LP_N
61: mov qword ptr [rip+lp_on], 1
8:  xor eax, eax
9:  pop rbx
    ret
7:  lea rax, [rip+lp_e2]
81: mov qword ptr [rip+lp_bad], 1
    jmp 9b

# In the place of sample where it gives a token of the answer.  sample writes over the logit of the forbidden token (ban_id).  It is
# put back: the logits behind a prompt are kept for the next request with this prompt, which may allow it -> rax.
# Clobbers all caller-saved registers.
lp_sample:
    push rbx
    push r12
    push r13
    mov r12, [rip+cur_logits]
    xor ebx, ebx                    # the record, or 0
    cmp qword ptr [rip+lp_on], 0
    je 1f
    call lp_match                   # (what became content since the last token)
    cmp qword ptr [rip+lp_n], LP_N + LP_MORE
    jae 1f
    imul rbx, [rip+lp_n], LP_SIZE
    add rbx, [rip+lp_buf]
    call lp_see
1:  mov rax, [rip+ban_id]
    cmp rax, [rip+n_vocab]
    jae 2f
    mov r13d, [r12+rax*4]
2:  call sample
    mov rcx, [rip+ban_id]
    cmp rcx, [rip+n_vocab]
    jae 3f
    mov [r12+rcx*4], r13d
3:  test rbx, rbx
    jz 9f
    mov r13, rax
    mov eax, eax
    mov [rbx+LP_ID], eax
    vmovss xmm0, [r12+rax*4]
    call lp_of
    vmovss [rbx+LP_P], xmm0
    mov qword ptr [rbx+LP_AT], -1
    inc qword ptr [rip+lp_n]
    cmp qword ptr [rip+dnc_on], 0   # (gen_next hands out later what it drew ahead: lp_take)
    je 4f
    call lp_hand
4:  mov rax, r13
9:  pop r13
    pop r12
    pop rbx
    ret

# The token of the record rbx was handed out: its bytes go to lp_text.  Clobbers rax, rcx, rdx, rsi, rdi.
lp_hand:
    mov edi, [rbx+LP_ID]
    call tok_piece
    mov rsi, rax
    mov rcx, rdx
    mov rax, [rip+lp_t]
    mov [rbx+LP_POS], rax
    add rdx, rax
    cmp rdx, LP_TEXT
    ja 1f
    mov [rip+lp_t], rdx
    mov edi, [rbx+LP_ID]
    cmp edi, [rip+id_tc]
    jne 2f
    mov [rip+lp_open], rax
    mov [rip+lp_behind], rdx
2:
    inc qword ptr [rip+lp_i]
    mov rdi, [rip+lp_text]
    add rdi, rax
    rep movsb
    ret
1:  mov qword ptr [rip+lp_on], 2
    ret

# The most probable tokens of the logits r12 for the record rbx.  Clobbers all caller-saved registers.
lp_see:
    mov rsi, r12
    mov rdx, [rip+lp_y]
    mov rcx, [rip+n_vocab]
    call softmax
    mov rcx, [rip+n_vocab]
    mov r10, [rip+lp_top]           # the list has one at least: the largest is needed
    test r10, r10
    jnz 1f
    mov r10d, 1
1:  xor r9d, r9d                    # how many it has
    xor r8d, r8d
    vxorps xmm1, xmm1, xmm1         # the last of a full list
2:  vmovss xmm0, [r12+r8*4]
    cmp r9, r10
    jb 3f
    vucomiss xmm0, xmm1
    jbe 6f
    lea rax, [r10-1]
    jmp 4f
3:  mov rax, r9
    inc r9
4:  test rax, rax                   # those below it go down; of equal ones the first token stays first
    jz 5f
    vmovss xmm2, [rbx+rax*8+LP_LIST-4]
    vucomiss xmm0, xmm2
    jbe 5f
    mov rdx, [rbx+rax*8+LP_LIST-8]
    mov [rbx+rax*8+LP_LIST], rdx
    dec rax
    jmp 4b
5:  mov [rbx+rax*8+LP_LIST], r8d
    vmovss [rbx+rax*8+LP_LIST+4], xmm0
    vmovss xmm1, [rbx+r9*8+LP_LIST-4]
6:  inc r8
    cmp r8, rcx
    jb 2b
    vmovss xmm0, [rbx+LP_LIST+4]
    vcvtss2sd xmm0, xmm0, xmm0
    vmovsd [rip+lp_max], xmm0
    mov eax, [rbx+LP_LIST]
    mov rdx, [rip+lp_y]
    vmovss xmm0, [rdx+rax*4]
    vcvtss2sd xmm0, xmm0, xmm0
    call sy_ln
    vmovsd [rip+lp_ln], xmm0
    xor r8d, r8d
7:  vmovss xmm0, [rbx+r8*8+LP_LIST+4]
    call lp_of
    vmovss [rbx+r8*8+LP_LIST+4], xmm0
    inc r8
    cmp r8, r9
    jb 7b
    ret

# The logit xmm0 -> its log-probability: by its distance from the largest, so one too small for a float is right, too.
# Clobbers xmm1.
lp_of:
    vcvtss2sd xmm0, xmm0, xmm0
    vsubsd xmm0, xmm0, [rip+lp_max]
    vaddsd xmm0, xmm0, [rip+lp_ln]
    vmaxsd xmm0, xmm0, [rip+lp_least]
    vcvtsd2ss xmm0, xmm0, xmm0
    ret

# In chat_complete, in the place of its call of take_token (eax = the token).
# Clobbers all caller-saved registers.
lp_take:
    cmp qword ptr [rip+lp_on], 1
    jne take_token
    cmp qword ptr [rip+dnc_on], 0
    jne take_token                  # (lp_sample has done it)
    push rbx
    push rax
    call lp_match
    mov rbx, [rip+lp_i]             # gen_next gives them in the order they were drawn in
    cmp rbx, [rip+lp_n]
    jae 1f
    imul rbx, rbx, LP_SIZE
    add rbx, [rip+lp_buf]
    call lp_hand
1:  pop rax
    pop rbx
    jmp take_token

# What is new in the content is looked for in the text of the tokens, that of the reasoning apart.  Clobbers all caller-saved
# registers.
lp_match:
    cmp qword ptr [rip+lp_on], 1
    jne 9f
    push r14
    push r15
    mov r14, [rip+ct_split]
    sub r14, [rip+content]          # r14 = where the content begins behind the reasoning,
    mov r15, [rip+ct_p]
    sub r15, [rip+content]          # r15 = where it ends
    cmp r15, [rip+lp_c]
    jae 1f
    mov [rip+lp_c], r15             # (a stop string was taken away)
1:  mov rax, [rip+n_tc]             # the mark that came last opens a call and ended the one before it: that one was made, and
    cmp rax, [rip+lp_tc]            # what is new is not in it
    je 11f
    mov rax, [rip+lp_t]
    cmp rax, [rip+lp_behind]
    jne 11f
    mov rax, [rip+lp_open]
    cmp rax, [rip+lp_low]
    jbe 11f
    mov [rip+lp_low], rax
11: mov rdi, [rip+lp_c]
    mov rsi, r14
    cmp rsi, r15
    cmova rsi, r15
    sub rsi, rdi
    jbe 2f
    add [rip+lp_c], rsi
    mov edx, 1
    call lp_part
2:  mov rdi, [rip+lp_c]
    mov rsi, r15
    sub rsi, rdi
    jbe 3f
    mov [rip+lp_c], r15
    mov rdx, [rip+stop_hit]
    call lp_part
3:  mov rax, [rip+n_tc]
    mov [rip+lp_tc], rax
    call lp_held                    # what is not held is content by now, or comes no more: a call that was made, white space
    cmp rax, [rip+lp_low]
    jbe 4f
    mov [rip+lp_low], rax
4:  pop r15
    pop r14
9:  ret

# -> rax = where the text of the tokens ends, less what is held back and may be content later.
lp_held:
    mov rax, [rip+lp_t]
    test rax, rax
    jz 4f
    cmp rax, [rip+lp_behind]
    je 5f                           # (a call has just been opened)
    cmp qword ptr [rip+in_tool], 0
    je 1f
    sub rax, [rip+cap_p]            # a call
    add rax, [rip+cap]
    cmp rax, [rip+lp_behind]
    jne 3f
5:  mov rax, [rip+lp_open]          # with its mark
    ret
1:  cmp qword ptr [rip+hy_on], 0
    je 2f
    cmp qword ptr [rip+hy_st], HY_FIRST
    jne 3f
    sub rax, [rip+hy_n]             # the begin of an answer in channels
    jmp 3f
2:  sub rax, [rip+dnc_nheld]        # a mark in letters
    sub rax, [rip+lp_rest]
3:  test rax, rax
    jns 4f
    xor eax, eax
4:  ret

# From dnc_split, where a mark in letters ends (rax = dnc_part) and rcx bytes of the token are behind it: what was in front of the mark is
# looked for now, and nothing later in the mark or before it.  Clobbers all caller-saved registers but rax.
lp_mark:
    cmp qword ptr [rip+lp_on], 1
    jne 9f
    push rax
    mov [rip+lp_rest], rcx
    cmp eax, SP_THINK
    jb 1f
    push rcx
    call lp_match
    pop rcx
    jmp 3f
1:  mov rax, [rip+ct_split]         # the first: white space in front of it was no text
    sub rax, [rip+content]
    mov [rip+lp_c], rax
    xor edx, edx
2:  cmp rdx, [rip+lp_i]
    jae 3f
    imul rax, rdx, LP_SIZE
    add rax, [rip+lp_buf]
    mov qword ptr [rax+LP_AT], -1
    inc rdx
    jmp 2b
3:  mov rax, [rip+lp_t]
    sub rax, rcx
    mov [rip+lp_low], rax
    pop rax
9:  ret

# The rsi bytes of the content from rdi on (offsets) are new; rdx = 1: more may have stood behind them.  Their tokens are noted.
# r14 as in lp_match.  Clobbers all caller-saved registers.
lp_part:
    push rbx
    push rbp
    push r12
    push r13
    push r15
    mov r12, rdi                    # r12 = where they are,
    mov r13, rsi                    # r13 = how many
    mov r15, rdx
    call lp_held
    mov rbp, rax                    # rbp = the end of the text
    test r15, r15
    jnz 2f
1:  mov rbx, rbp                    # they end there,
    sub rbx, r13
    call lp_same
    jnz .Lp_found
    test r15, r15
    jnz 3f
2:  mov rbx, [rip+lp_low]           # or follow what was found last, perhaps with white space between them that was left out,
21: call lp_same
    jnz .Lp_found
    cmp rbx, [rip+lp_t]
    jae 22f
    mov rax, [rip+lp_text]
    cmp byte ptr [rax+rbx], ' '
    lea rbx, [rbx+1]
    jbe 21b
22:
    test r15, r15
    jnz 1b
3:  mov r8, [rip+lp_r]              # or begin with a token, or behind the white space it begins with,
31: cmp r8, [rip+lp_i]
    jae 4f
    imul r9, r8, LP_SIZE
    add r9, [rip+lp_buf]
    mov edi, [r9+LP_ID]
    call tok_piece
    mov rbx, [r9+LP_POS]
    lea r10, [rbx+rdx]              # r10 = its end
32: cmp rbx, r10
    jae 33f
    call lp_same
    jnz .Lp_found
    mov rax, [rip+lp_text]
    cmp byte ptr [rax+rbx], ' '
    lea rbx, [rbx+1]
    jbe 32b
33: inc r8
    jmp 31b
                                    # or not all of them stand there in one piece: marks between them were left out, or
                                    # a part was written here.  Then token by token from the end on.
4:  mov r8, [rip+lp_i]
    xor r11d, r11d                  # 0: none found yet, 1: the one behind was, 2: one between was not
41: test r13, r13
    jz 48f
    cmp r8, [rip+lp_r]
    jbe 48f
    dec r8
    imul r9, r8, LP_SIZE
    add r9, [rip+lp_buf]
    mov edi, [r9+LP_ID]
    call tok_piece
    mov r10, rbp
    sub r10, [r9+LP_POS]
    jbe 41b                         # (held)
    cmp rdx, r10
    cmova rdx, r10
    mov rsi, [rip+content]
    add rsi, r12
    add rsi, r13
    lea rdi, [rax+rdx]
    xor ecx, ecx                    # rcx = how many bytes of its end are those of the content
42: cmp rcx, rdx
    jae 43f
    cmp rcx, r13
    jae 43f
    dec rsi
    dec rdi
    mov al, [rsi]
    cmp al, [rdi]
    lea rcx, [rcx+1]
    je 42b
    dec rcx
    inc rdi
43: mov r10, rdx                    # all of them, but for white space it begins with?
    sub r10, rcx
44: test r10, r10
    jz 45f
    dec rdi
    dec r10
    cmp byte ptr [rdi], ' '
    jbe 44b
    cmp rcx, 2                      # no: a part, when it is long enough to be no accident
    jb 46f
    cmp r11d, 1
    je 47f
    ja 46f
    cmp rcx, r13
    je 47f
    cmp rcx, 4
    jae 47f
    jmp 46f
45: test rcx, rcx
    jz 41b                          # (white space that was left out)
    cmp r11d, 2
    jne 47f
    cmp rcx, 2
    jae 47f
46: cmp r11d, 1
    jne 41b
    mov r11d, 2
    jmp 41b
47: mov r11d, 1
    sub r13, rcx
    lea rax, [r12+r13]
    mov rcx, [r9+LP_AT]
    cmp rcx, -1
    je 471f
    cmp rcx, r14
    jae 41b
471:mov [r9+LP_AT], rax
    jmp 41b
48: test r11d, r11d
    jz .Lp_none
    mov [rip+lp_low], rbp
    mov r8, [rip+lp_r]
49: cmp r8, [rip+lp_i]
    jae 8f
    imul r9, r8, LP_SIZE
    add r9, [rip+lp_buf]
    cmp [r9+LP_POS], rbp
    jae 8f
    inc r8
    jmp 49b

.Lp_found:                          # rbx = where they are in the text
    lea rbp, [rbx+r13]
    mov [rip+lp_low], rbp
    mov r8, [rip+lp_r]
    test r8, r8
    jz 5f
    dec r8                          # (the last token may have begun in the reasoning)
5:  cmp r8, [rip+lp_i]
    jae 8f
    imul r9, r8, LP_SIZE
    add r9, [rip+lp_buf]
    mov rcx, [r9+LP_POS]
    cmp rcx, rbp
    jae 8f
    mov edi, [r9+LP_ID]
    call tok_piece
    add rdx, rcx
    cmp rdx, rbx
    jbe 7f                          # it is none of them
    cmp rcx, rbx
    cmovb rcx, rbx
    sub rcx, rbx
    add rcx, r12
    mov rax, [r9+LP_AT]
    cmp rax, -1
    je 6f
    cmp rax, r14
    jae 7f
6:  mov [r9+LP_AT], rcx
7:  inc r8
    jmp 5b
8:  mov [rip+lp_r], r8
.Lp_none:
    pop r15
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# Are the r13 bytes of the content at r12 those of the text at rbx?  -> the flag Z when not.  Not before lp_low, nor beyond the end.
# Clobbers rax, rcx, rsi, rdi.
lp_same:
    xor eax, eax
    test rbx, rbx
    js 9f
    cmp rbx, [rip+lp_low]
    jb 9f
    lea rcx, [rbx+r13]
    cmp rcx, [rip+lp_t]
    ja 9f
    mov rsi, [rip+content]
    add rsi, r12
    mov rdi, [rip+lp_text]
    add rdi, rbx
    mov rcx, r13
1:  mov al, [rsi]
    cmp al, [rdi]
    jne 8f
    inc rsi
    inc rdi
    dec rcx
    jnz 1b
    mov eax, 1
    jmp 9f
8:  xor eax, eax
9:  test eax, eax
    ret

# In flush_content, in the place of rb_cstr for what ends the text (rsi).
# Clobbers all caller-saved registers.
lp_delta:
    call rb_cstr
    cmp qword ptr [rip+lp_on], 0
    je 9f
    lea rax, [rip+lit28]            # (the reasoning has none)
    cmp rax, [rip+fl_lit]
    jne 9f
    call lp_match
    mov rdx, [rip+ct_sent]
    jmp lp_list
9:  ret

# At the end of rb_tail (chat.s), in the place of rb_cstr for what follows the message (rsi).
# Clobbers all caller-saved registers.
lp_tail:
    cmp qword ptr [rip+lp_on], 0
    je rb_cstr
    push rsi
    call lp_match
    mov rsi, [rip+ct_split]
    mov rdx, [rip+ct_p]
    call utf8_cut
    call lp_list
    pop rsi
    jmp rb_cstr

# The records of the content up to rdx that were not written yet.  Clobbers all caller-saved registers.
lp_list:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx
    sub r12, [rip+content]          # r12 = the end,
    mov r13, [rip+ct_split]
    sub r13, [rip+content]          # r13 = where the content begins behind the reasoning
    lea rsi, [rip+lp_j1]
    call rb_cstr
    xor r15d, r15d                  # 1: one is written
1:  mov rax, [rip+lp_w]
    cmp rax, [rip+lp_r]
    jae 9f
    imul rbx, rax, LP_SIZE
    add rbx, [rip+lp_buf]
    mov rcx, [rbx+LP_AT]
    cmp rcx, -1
    je 2f
    cmp rcx, r12
    jae 9f
    cmp rcx, r13
    jb 2f
    mov rax, [rip+rb_p]
    sub rax, [rip+rbuf]
    cmp rax, LP_ROOM
    ja 2f
    test r15d, r15d
    jz 11f
    call lp_comma
11: mov r15d, 1
    mov edi, [rbx+LP_ID]
    vmovss xmm0, [rbx+LP_P]
    call lp_one
    lea rsi, [rip+lp_j5]
    call rb_cstr
    xor r14d, r14d
12: cmp r14, [rip+lp_top]
    jae 14f
    cmp r14, [rip+n_vocab]
    jae 14f
    test r14, r14
    jz 13f
    call lp_comma
13: mov edi, [rbx+r14*8+LP_LIST]
    vmovss xmm0, [rbx+r14*8+LP_LIST+4]
    call lp_one
    mov eax, '}' << 8 | ']'
    call lp_two
    inc r14
    jmp 12b
14: mov eax, '}' << 8 | ']'
    call lp_two
2:  inc qword ptr [rip+lp_w]
    jmp 1b
9:  mov al, ']'
    call lp_byte
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# "]}" as al, ah;  ",";  the byte al.  Clobber rax, rdi.
lp_two:
    mov rdi, [rip+rb_p]
    mov [rdi], ax
    add qword ptr [rip+rb_p], 2
    ret
lp_comma:
    mov al, ','
lp_byte:
    mov rdi, [rip+rb_p]
    mov [rdi], al
    inc qword ptr [rip+rb_p]
    ret

# {"token":...,"logprob":...,"bytes":[... for the token edi with xmm0: what closes them is the caller's.  Clobbers all
# caller-saved registers.
lp_one:
    push rbx
    push r12
    push r14
    sub rsp, 8
    vmovss [rsp], xmm0
    call tok_piece
    mov rbx, rax
    mov r12, rdx
    lea rsi, [rip+lp_j2]
    call rb_cstr
    mov rsi, rbx
    mov rdx, r12
    call rb_esc
    lea rsi, [rip+lp_j3]
    call rb_cstr
    vmovss xmm0, [rsp]
    vcvtss2sd xmm0, xmm0, xmm0
    mov r14, [rip+rb_p]
    call so_num
    mov [rip+rb_p], r14
    lea rsi, [rip+lp_j4]
    call rb_cstr
    add r12, rbx
    mov r14, rbx
1:  cmp r14, r12
    jae 3f
    cmp r14, rbx
    je 2f
    call lp_comma
2:  movzx eax, byte ptr [r14]
    call rb_u64
    inc r14
    jmp 1b
3:  add rsp, 8
    pop r14
    pop r12
    pop rbx
    ret
