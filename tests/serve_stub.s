# The part of T-STUB in assembly (tests/serve_stub_check.py builds it into a program of its
# own): a model and a tokenizer that are none, under the real chat.o, http.o, gen.o,
# fiber.o, zserve.o, zreq.o and the small files they need.  Not a part of the engine.
#
#   serve_stub <port> <delay> <ka> <speed> <directory> <file> <seconds> <script> <most> <room> <at once> <door>
#       delay   microseconds every pass takes (of more than 128 tokens: twice as many)
#       ka      ka_ms of zserve.s: a stream hears of its request every so many ms, 0 = as built
#       speed   the server sees a clock that runs so many times as fast (its time slices, ka, its log)
#       directory, file, seconds   as the options -L, -k and -K; - = without -L, without -k
#       script  a file of tokens (a u32 each): every answer is these, then <|im_end|>; - = none
#       most    sv_most of zserve.s: tokens up to which a prompt surely fits, 0 = as built
#       room    park_most of zpark.s: tokens the kept sequences have memory for, 0 = as built
#       at once the option -R: requests that are computed at a time, 0 = not given
#       door    the same as speed for zzdoor.s alone: its 30 s are those of a client, which has no fast clock
#
# Tokenizer: a byte is the token of its number; the seven control tokens are 256 to 262.
# Model: the state of a sequence is a hash h of its ids, h' = (rol(h, 7) ^ id) * MUL, and
# the cache holds h' at the token's position.  The logits after a token have one maximum: a
# letter made of h and of a digest of the whole cache up to there, so that an answer shows
# every id before it, and that state and cache belong together.  A pass checks its state
# (its length, and that all of it was copied); where it finds a fault, or where logits are
# read that were not asked for (head_last), the answer has a '!'.  A pass of more than 16
# tokens spoils the state until it is committed or the state is restored, as model.s does;
# it can be committed whole, or as far as pf_cut of zzwith.s said when the pass began (fwd_part).
# With a script, the state is instead the number of tokens since the last </think>, which ends
# every prompt here, and the maximum is the script's token of that number (its fourth token with
# the lowest bit turned when the sequence has the byte 1, and only its first five to ten tokens when it has
# a byte 2 to 7; with the byte 8 its first seven, a '}' and the end: answers that depend on the text).  The tokens 128 to
# 143, which no text of a check has, are then 4096 times 'y' each, and 144 to 159 64 times:
# an answer of a megabyte in some hundred tokens (each looks through the whole text of the
# call so far, tool_expect).
# Every pass writes a line to stdout:
#   P <fiber> <n_past> <tokens> <the lengths and then the ages of the kept sequences>
#   J ... the same for the fiber that runs a pass for several, and then for each of the others
#   j ...
.include "defs.inc"

.equ VOC, 512
.equ ST_N, 4096                     # bytes of a state; its last word is its first
.equ O_LOG, 64
.equ WS, O_LOG + VOC*4 + 64
.equ H0, 0x1234567

.data
.globl n_vocab, state_size, ws_size, o_logits, ctx_size, mtp_rows, mtp_ids
n_vocab:    .quad VOC
state_size: .quad ST_N
ws_size:    .quad WS
o_logits:   .quad O_LOG
ctx_size:   .quad 11*(2*MAX_CTX*1024 + (MAX_CTX/4)*512)  # as in model.s: gen.s writes so many bytes a
                                    # position to the file of -k (used are MAX_CTX*8 of them)
mtp_rows:   .quad VOC               # where a draft is drawn and not the most likely one: from the
mtp_ids:    .quad rows              # logits of the last pass, a row of the head being its token
.globl n_past, ws_base
.balign 64
mx:                                 # what a sequence has in the model; model_swap: with the block mc_at
s_state:    .quad 0                 # its state: h, tokens, ..., h
s_cache:    .quad 0                 # h after every token
s_pend:     .quad 0                 # h after every token of the last batch
n_past:     .quad 0
ws_base:    .quad 0
s_last:     .quad 0                 # the tokens of its last batch
s_cut:      .quad 0                 # and of how many of them the batch kept the state (pf_cut), 0 = of none
.equ MX_N, (. - mx)/8
mx1:        .fill MX_N, 8, 0
.globl mc_at, fj_n, fj_mc, fj_ids, fj_cnt   # as in zzzseq.s
mc_at:      .quad mx1
fj_n:       .quad 0
fj_mc:      .fill FB_N-1, 8, 0
fj_ids:     .fill FB_N-1, 8, 0
fj_cnt:     .fill FB_N-1, 8, 0

.bss
.globl head_last, lora_count, gguf_id, mv_type, env_isa, req_dir, tensors, n_tensors, lossy_bits, SET_SIZE
.equ SET_SIZE, 0                     # zpark.s: set_copy and lossy_id, which nothing calls here
.lcomm lossy_bits, 8
.lcomm head_last, 8
.globl bt
.lcomm bt, 8                        # what pf_bt of zzwith.s writes (model.s: the tokens of the batch)
.lcomm first_head, 8
.lcomm lora_count, 8
.lcomm gguf_id, 8
.lcomm mv_type, 8
.lcomm env_isa, 8
.lcomm req_dir, 8
.lcomm tensors, 8
.lcomm n_tensors, 8
.lcomm ws0, WS*TMAX
.if FB_N*16 - TMAX > 0
.error "the passes of all fibers must fit the workspaces"
.endif
.lcomm delay, 8
.lcomm who, 8                       # the fiber whose sequence a pass is for
.lcomm speed, 8
.lcomm door, 8
.lcomm t0, 8
.lcomm line, 512
.lcomm bytes, 256
.lcomm rows, VOC*4
.lcomm script, 8                    # the tokens of the script, 0 = none
.lcomm script_n, 8
.lcomm big, 4096
.lcomm st_a, 41*8                   # (park_quit: no caches of the model's form here)
.lcomm st_b, 41*8
.lcomm st_p, 41*8

.section .rodata
.balign 4
s_slope:    .float -0.46875
s_top:      .float 1.0
specials:   .asciz "<|im_start|>"
            .asciz "<|im_end|>"
            .asciz "<|endoftext|>"
            .asciz "<think>"
            .asciz "</think>"
            .asciz "<tool_call>"
            .asciz "</tool_call>"
            .byte 0

.text
.globl _start
_start:
    lea rbp, [rsp+8]
    mov rsi, [rbp+16]
    call parse_u64
    mov [rip+delay], rax
    mov rsi, [rbp+24]
    call parse_u64
    .weak ka_ms                     # (a build before zserve.s has none)
    mov rcx, offset ka_ms
    test rcx, rcx
    jz 1f
    mov [rcx], rax
1:  mov rsi, [rbp+32]
    call parse_u64
    mov [rip+speed], rax
    mov qword ptr [rip+out_serves], 1   # as main.s for the command serve
    mov rax, [rbp+40]               # the directory of -L
    cmp byte ptr [rax], '-'
    je 11f
    mov [rip+req_dir], rax
11: mov rax, [rbp+48]               # the file of -k, the seconds of -K
    cmp byte ptr [rax], '-'
    je 12f
    mov [rip+keep_path], rax
12: mov rsi, [rbp+56]
    call parse_u64
    mov [rip+keep_secs], rax
    mov rdi, [rbp+64]               # the script
    cmp byte ptr [rdi], '-'
    je 13f
    call map_file
    mov [rip+script], rax
    shr rdx, 2
    mov [rip+script_n], rdx
    lea rdi, [rip+big]
    mov ecx, 4096
    mov al, 'y'
    rep stosb
13: mov rsi, [rbp+72]
    call parse_u64
    .weak sv_most                   # (as ka_ms)
    mov rcx, offset sv_most
    test rcx, rcx
    jz 2f
    mov [rcx], rax
2:  mov rsi, [rbp+80]
    call parse_u64
    .weak park_most                 # (as ka_ms)
    mov rcx, offset park_most
    test rcx, rcx
    jz 21f
    mov [rcx], rax
21: mov rsi, [rbp+88]
    call parse_u64
    mov [rip+fb_most], rax
    mov rsi, [rbp+96]
    call parse_u64
    mov [rip+door], rax
    call real_ms
    mov [rip+t0], rax
    xor ecx, ecx
    lea rdi, [rip+bytes]
3:  mov [rdi+rcx], cl
    inc ecx
    cmp ecx, 256
    jb 3b
    xor ecx, ecx
    lea rdi, [rip+rows]
31: mov [rdi+rcx*4], ecx
    inc ecx
    cmp ecx, offset VOC
    jb 31b
    call mx_new
    call chat_init
    call gen_init
    call keep_read
    mov rsi, [rbp+8]
    call parse_u64
    mov rdi, rax
    call serve

mx_new:
    mov edi, ST_N
    call alloc
    mov [rip+s_state], rax
    mov edi, MAX_CTX*8
    call alloc
    mov [rip+s_cache], rax
    mov edi, TMAX*8
    call alloc
    mov [rip+s_pend], rax
    jmp model_reset

# The block of slot rdi for the sequence of a further fiber, as in zzzseq.s -> rax.
.globl seq_slot
seq_slot:
    mov edi, MX_N*8
    call alloc
    mov [rip+mc_at], rax
    push rax
    call model_swap
    call mx_new
    call model_swap
    pop rax
    ret

# The clock of the server, in the place of now_ms of chat.s: speed times as fast since the start.
.globl now_ms
now_ms:
    call real_ms
    mov rcx, [rip+t0]
    sub rax, rcx
    imul rax, [rip+speed]
    add rax, rcx
    ret

# That of zzdoor.s (build of serve_stub_check.py gives its now_ms this name).
.globl door_ms
door_ms:
    call real_ms
    mov rcx, [rip+t0]
    sub rax, rcx
    imul rax, [rip+door]
    add rax, rcx
    ret

real_ms:                            # clobbers rcx, rdx, rsi, rdi, r11, as now_ms may
    sub rsp, 16
    mov eax, 228                    # clock_gettime
    mov edi, 1                      # CLOCK_MONOTONIC
    mov rsi, rsp
    syscall
    imul rdi, [rsp], 1000
    mov rax, [rsp+8]
    xor edx, edx
    mov esi, 1000000
    div rsi
    add rax, rdi
    add rsp, 16
    ret

# ---- the tokenizer ----
.globl tok_find, tok_piece, tok_encode, tok_run, tok_on, tok_behind, sp_answer, sp_marked
tok_find:                           # only the control tokens are asked for
    mov ecx, 256
    lea rdi, [rip+specials]
1:  xor r8d, r8d
2:  mov al, [rdi+r8]
    test al, al
    jz 3f
    cmp r8, rdx
    jae 4f
    cmp al, [rsi+r8]
    jne 4f
    inc r8
    jmp 2b
3:  cmp r8, rdx
    jne 4f
    mov eax, ecx
    ret
4:  cmp byte ptr [rdi], 0           # to the next name
    lea rdi, [rdi+1]
    jne 4b
    inc ecx
    cmp byte ptr [rdi], 0
    jne 1b
    mov rax, -1
    ret
tok_piece:
    cmp rdi, 256
    jae 1f
    cmp qword ptr [rip+script], 0
    je 2f
    lea rax, [rdi-128]
    cmp rax, 32
    jae 2f
    cmp rax, 16                     # (rcx is kept, as by tok_piece of tok.s)
    mov edx, 4096
    lea rax, [rip+big]
    jb 3f
    mov edx, 64
3:  ret
2:
    lea rax, [rip+bytes]
    add rax, rdi
    mov edx, 1
    ret
1:  lea rax, [rip+specials]
    mov edx, 7                      # (no text a check reads has one)
    ret
tok_run:                            # (those of zzspm.s: no text gets a blank before it here)
tok_on:
tok_behind:
tok_encode:
    xor eax, eax
1:  cmp rax, rdx
    jae 2f
    cmp rax, rcx
    jae 2f
    movzx r8d, byte ptr [rsi+rax]
    mov [rdi+rax*4], r8d
    inc rax
    jmp 1b
2:  ret
sp_answer:
sp_marked:
    ret

# ---- the state and the caches ----
.globl model_reset, model_swap, state_save, state_restore, ctx_save, ctx_load, par_copy, st_a, st_b, st_p
model_reset:
    mov qword ptr [rip+n_past], 0
    mov eax, H0
    xor ecx, ecx
# rax = h, rcx = tokens: the state.  Clobbers rdi.
put_state:
    mov rdi, [rip+s_state]
    mov [rdi], rax
    mov [rdi+8], rcx
    mov [rdi+ST_N-8], rax
    ret
model_swap:
    lea rsi, [rip+mx]
    mov rdi, [rip+mc_at]
    mov ecx, offset MX_N
1:  mov rax, [rsi]
    xchg rax, [rdi]
    mov [rsi], rax
    add rsi, 8
    add rdi, 8
    dec ecx
    jnz 1b
    ret
state_save:
    mov rsi, [rip+s_state]
    mov ecx, ST_N/8
    rep movsq
    ret
state_restore:
    mov rdi, [rip+s_state]
    mov ecx, ST_N/8
    rep movsq
    ret
ctx_save:
    mov rsi, [rip+s_cache]
    mov rcx, rdx
    rep movsq
    ret
ctx_load:
    mov rdi, [rip+s_cache]
    mov rcx, rdx
    rep movsq
    ret
par_copy:
    rep movsb
    ret

# As softmax of model.s, one value after the other: rsi = x, rdx = y, rcx = n.
.balign 8
sm_least: .double -200.0
.globl softmax
softmax:
    vmovss xmm4, [rsi]
    xor r8d, r8d
1:  vmovss xmm0, [rsi+r8*4]
    vmaxss xmm4, xmm4, xmm0
    inc r8
    cmp r8, rcx
    jb 1b
    vxorpd xmm5, xmm5, xmm5
    xor r8d, r8d
2:  vmovss xmm0, [rsi+r8*4]
    vsubss xmm0, xmm0, xmm4
    vcvtss2sd xmm0, xmm0, xmm0
    vmaxsd xmm0, xmm0, [rip+sm_least]   # (-inf, too)
    call sy_exp
    vaddsd xmm5, xmm5, xmm0
    vcvtsd2ss xmm0, xmm0, xmm0
    vmovss [rdx+r8*4], xmm0
    inc r8
    cmp r8, rcx
    jb 2b
    xor r8d, r8d
3:  vmovss xmm0, [rdx+r8*4]
    vcvtss2sd xmm0, xmm0, xmm0
    vdivsd xmm0, xmm0, xmm5
    vcvtsd2ss xmm0, xmm0, xmm0
    vmovss [rdx+r8*4], xmm0
    inc r8
    cmp r8, rcx
    jb 3b
    ret

# ---- the passes ----
.globl fwd_batch, fwd_join, fwd_commit
fwd_batch:
    lea rax, [rip+ws0]
    mov [rip+ws_base], rax
    mov rax, [rip+fb_cur]
    mov [rip+who], rax
    mov dl, 'P'
    push rsi
    call pass
    pop rsi
    cmp rsi, 128                    # a batch of more (make BATCH=256) takes twice as long
    jbe nap
    call nap
    jmp nap
fwd_join:                           # as in zzzseq.s: the running sequence, then the fj_n others
    lea rax, [rsi-1]                # each 1 to 16 tokens, or model.s ends the program
    cmp rax, 15
    ja 9f
    mov rax, [rip+fj_n]
    dec rax
    cmp rax, FB_N-2
    ja 9f
    push rbx
    push r12
    push rsi
    mov r12, rsi                    # tokens laid out so far
    lea rax, [rip+ws0]
    mov [rip+ws_base], rax
    mov rax, [rip+fb_cur]
    mov [rip+who], rax
    mov dl, 'J'
    call pass
    xor ebx, ebx
1:  lea rax, [rip+fj_cnt]
    mov rsi, [rax+rbx*8]
    lea rax, [rsi-1]
    cmp rax, 15
    ja 9f
    lea rax, [rip+fj_mc]
    mov rax, [rax+rbx*8]
    mov [rip+mc_at], rax
    mov rcx, -1                     # the fiber whose slot has this block
11: inc rcx
    lea rdx, [rip+fb_at]
    mov rdx, [rdx+rcx*8]
    lea rsi, [rip+fb_mc]
    cmp rcx, [rip+fb_cur]
    je 11b
    cmp rax, [rsi+rdx*8]
    jne 11b
    mov [rip+who], rcx
    call model_swap
    imul rax, r12, WS
    lea rcx, [rip+ws0]
    add rax, rcx
    mov [rip+ws_base], rax
    lea rax, [rip+fj_ids]
    mov rdi, [rax+rbx*8]
    lea rax, [rip+fj_cnt]
    mov rsi, [rax+rbx*8]
    add r12, rsi
    mov dl, 'j'
    call pass
    call model_swap
    inc ebx
    cmp rbx, [rip+fj_n]
    jb 1b
    pop rsi
    pop r12
    pop rbx
    jmp nap
9:  ud2
nap:
    sub rsp, 24
    mov rax, [rip+delay]
    xor edx, edx
    mov ecx, 1000000
    div rcx
    mov [rsp], rax
    imul rdx, rdx, 1000
    mov [rsp+8], rdx
    mov eax, 35                     # nanosleep
    mov rdi, rsp
    xor esi, esi
    syscall
    add rsp, 24
    ret

# The tokens of one sequence: rdi = ids, rsi = number, dl = the letter of the line.
pass:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    call trace
    lea rax, [r13-1]                # the first token whose logits are asked for when not all
    call pf_shift                   # are (head_last 1): as fwd_batch of model.s asks zzwith.s
    xor edx, edx
    div qword ptr [rip+ws_size]
    mov [rip+first_head], rax
    call pf_bt
    mov [rip+s_last], r13           # as zzpart.s asks zzwith.s when it lays out a batch
    mov rax, r13
    call pf_cut
    mov [rip+s_cut], rax
    mov rsi, [rip+s_state]
    mov r14, [rsi]                  # h
    xor ebp, ebp                    # 1: a fault
    mov rax, [rip+n_past]
    cmp [rsi+8], rax
    jne 1f
    cmp [rsi+ST_N-8], r14
    je 2f
1:  mov ebp, 1
2:  xor r15d, r15d                  # the digest of the cache so far
    mov rsi, [rip+s_cache]
    mov rcx, [rip+n_past]
    xor eax, eax
3:  cmp rax, rcx
    jae 4f
    rol r15, 5
    xor r15, [rsi+rax*8]
    inc rax
    jmp 3b
4:  xor ebx, ebx
5:  mov eax, [r12+rbx*4]
    cmp qword ptr [rip+script], 0
    je 52f
    inc r14                         # the tokens since </think>
    cmp eax, 1                      # the byte 1 in a text: bit 62, which stays
    jne 50f
    bts r14, 62
50: cmp eax, 8                      # the byte 8: bit 63
    jne 57f
    bts r14, 63
57: cmp eax, 14                     # the byte 14: they hold 1, as if a byte -2 had come
    jne 59f
    mov eax, -2
    jmp 60f
59: cmp eax, 2                      # a byte 2 to 7: the bits 56 to 61 hold 3 more than it, and stay
    jb 55f
    cmp eax, 7
    ja 55f
60: mov ecx, 63
    shl rcx, 56
    not rcx
    and r14, rcx
    lea ecx, [rax+3]
    shl rcx, 56
    or r14, rcx
    cmp eax, -2                     # (still the byte that came)
    jne 55f
    mov eax, 14
55: cmp eax, 260
    jne 53f
    shr r14, 56
    shl r14, 56
    jmp 53f
52: rol r14, 7
    xor r14, rax
    mov rax, 0x9e3779b97f4a7c15
    imul r14, rax
53: mov rcx, [rip+n_past]
    add rcx, rbx
    mov rdi, [rip+s_cache]
    mov [rdi+rcx*8], r14
    mov rdi, [rip+s_pend]
    mov [rdi+rbx*8], r14
    rol r15, 5
    xor r15, r14
    mov r8d, '!'                    # the logits
    test ebp, ebp
    jnz 6f
    mov rax, [rip+head_last]
    test rax, rax
    jz 51f
    cmp rax, 1
    jne 6f
    cmp rbx, [rip+first_head]
    jb 6f
51: mov rcx, [rip+script]
    test rcx, rcx
    jz 54f
    mov r8d, 257                    # <|im_end|>
    mov rax, r14
    shl rax, 8
    shr rax, 8
    cmp rax, [rip+script_n]
    jae 6f
    mov rdx, r14                    # after a text with a byte 2 to 7 the answer ends behind so many
    shr rdx, 56                     # tokens: 5 to 10
    and edx, 63
    jz 56f
    cmp rax, rdx
    jae 6f
    cmp edx, 1                      # after one with the byte 14 it is the token y alone
    jne 56f
    mov r8d, 'y'
    jmp 6f
56: bt r14, 63                      # after a text with the byte 8 the eighth token closes the
    jnc 58f                         # object, and the answer ends
    cmp rax, 7
    ja 6f
    mov r8d, '}'
    je 6f
58: mov r8d, [rcx+rax*4]
    cmp rax, 3                      # after a text with the byte 1 the fourth token is another
    jne 6f
    bt r14, 62
    jnc 6f
    xor r8d, 1
    jmp 6f
54: mov rax, r14
    xor rax, r15
    shr rax, 40
    xor edx, edx
    mov ecx, 26
    div rcx
    lea r8d, [rdx+'a']
6:  imul rdi, rbx, WS
    add rdi, [rip+ws_base]
    add rdi, O_LOG
    mov rdx, rdi
    xor eax, eax
    mov ecx, VOC
    rep stosd
    btr r8d, 16                     # a script's token with this bit: every logit less than its own 1
    jnc 62f                         # by 15/32 for each place between them
    xor eax, eax
61: mov ecx, eax
    sub ecx, r8d
    mov edi, ecx
    neg edi
    cmovs edi, ecx
    vcvtsi2ss xmm0, xmm0, edi
    vmulss xmm0, xmm0, [rip+s_slope]
    vaddss xmm0, xmm0, [rip+s_top]
    vmovss [rdx+rax*4], xmm0
    inc eax
    cmp eax, VOC
    jb 61b
62: mov dword ptr [rdx+r8*4], 0x3f800000
    inc rbx
    cmp rbx, r13
    jb 5b
    cmp r13, 16                     # a batch of more than 16 tokens leaves no state of before it,
    jbe 7f                          # as in model.s: the state's last word is another until
    mov rsi, [rip+s_state]          # fwd_commit, state_restore or model_reset writes the state
    not qword ptr [rsi+ST_N-8]
7:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# The draft step rsi for what follows the token rdi -> eax, xmm0 = 0.99.  The first draft is
# the token the model will give, or, for about every second one, another; the further ones
# are always 'e'.  So rounds of every kind occur: the answers must not show it.
.globl mtp_draft
mtp_draft:
    mov eax, 0x3f7d70a4
    vmovd xmm0, eax
    mov eax, 'e'
    test rsi, rsi
    jnz 3f
    mov rsi, [rip+s_cache]
    mov rcx, [rip+n_past]
    xor r9d, r9d                    # the digest, as in pass
    xor eax, eax
1:  cmp rax, rcx
    jae 2f
    rol r9, 5
    xor r9, [rsi+rax*8]
    inc rax
    jmp 1b
2:  mov rsi, [rip+s_state]
    mov r8, [rsi]
    rol r8, 7
    xor r8, rdi
    mov rax, 0x9e3779b97f4a7c15
    imul r8, rax
    rol r9, 5
    xor r9, r8
    mov rax, r8
    xor rax, r9
    shr rax, 40
    xor edx, edx
    mov ecx, 26
    div rcx
    lea eax, [rdx+'a']
    or eax, 1                       # every second letter becomes the next one
3:  ret

# Of a batch of more than 16 tokens model.s has the state behind all of them (fwd_commit)
# and the one behind the tokens pf_cut named (fwd_part, zzpart.s), and ends the program
# when another is asked for; here the state stays spoiled then, and the next pass says so.
.globl fwd_part
fwd_part:
    cmp qword ptr [rip+s_last], 16
    jbe 1f
    cmp rdi, [rip+s_cut]
    je 1f
    jmp 2f
fwd_commit:
    cmp qword ptr [rip+s_last], 16
    jbe 1f
    cmp rdi, [rip+s_last]
    je 1f
2:  add [rip+n_past], rdi
    ret
1:  mov rsi, [rip+s_pend]
    mov rax, [rsi+rdi*8-8]
    add [rip+n_past], rdi
    mov rcx, [rip+n_past]
    jmp put_state

trace:
    lea rdi, [rip+line]
    mov [rdi], dl
    inc rdi
    mov rax, [rip+who]
    call 3f
    mov rax, [rip+n_past]
    call 3f
    mov rax, r13
    call 3f
    xor ebx, ebx
1:  lea rax, [rip+park_n]
    mov rax, [rax+rbx*8]
    call 3f
    inc rbx
    cmp rbx, [rip+n_park]
    jb 1b
    xor ebx, ebx
2:  lea rax, [rip+park_age]
    mov rax, [rax+rbx*8]
    call 3f
    inc rbx
    cmp rbx, [rip+n_park]
    jb 2b
    mov byte ptr [rdi], 10
    lea rsi, [rip+line]
    lea rdx, [rdi+1]
    sub rdx, rsi
    mov eax, SYS_write
    mov edi, 1
    syscall
    ret
3:  mov byte ptr [rdi], ' '
    inc rdi
    jmp fmt_u64

# ---- what is never reached, or has nothing to do ----
.globl mtp_follow, mtp_fill, mtp_commit, mtp_draft_end, transpose_q8r, zk_tr8, env_eq
transpose_q8r:
zk_tr8:                             # (zzhook.s: hc_order, which only model.s calls)
env_eq:                             # (zver.s: ver_word, which only env_start calls)
    ud2
mtp_follow:
mtp_fill:
mtp_commit:
mtp_draft_end:
    ret
