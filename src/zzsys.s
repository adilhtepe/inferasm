# Decisions from the probabilities of the options (D108): a text, a question and its
# options in, a probability for every option out, and no text is generated.  The request
# and the answer are those of POST /v1/systemone (docs/usage.md, Decisions); the command
# decide answers the same document from a file.
#
# A question is one prompt.  Its fixed part stands first (the system turn: what is asked,
# and the options, each behind an answer symbol: A, B, C ...), the text behind it (the
# user turn), and the prompt ends where the model would write its answer.  The logits of
# the symbols there, and nothing else of the vocabulary, are the answer.
#
# Nothing of the server is written a second time: a question goes through chat_complete
# (chat.s), so it is matched against the current sequence and the kept ones, waits for the
# other fibers, gives way, is logged and saved like a chat request.  Four calls of
# chat_complete are calls of this file instead, and each asks first whether the request
# is a decision (RQB_SYS in its entry of rq_tab): the array "messages" need not be there
# (sy_msgs), the prompt is this file's (sy_render), a checkpoint is pinned where the text
# begins, so that the next request with the same question reads the text alone (sy_pin),
# and behind the prompt chat_complete is left (sy_stop).  One is for every request: ck_pin0,
# in the place of ck_pin.  While a decision runs, rbp
# points to what the driver (sy_complete) knows of it: chat_complete does not use rbp,
# and each fiber has its own.
#
# Linked behind the code of every other file but zzwhole.s, in the section zcode
# (docs/agent-engineering.md, Code placement): nothing moves.  http.s, zserve.s, chat.s
# and main.s reach it through instructions that replace instructions of the same length.
#
# In this file r14 = the end of the answer that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

.equ SY_MAXOPT, 62                  # as many options as there are answer symbols
.equ SY_ROOM, 16 << 20              # BUF_BIG of chat.s: the size of the buffer `content`
.equ SY_SHORT, 4096                 # KEEP_SHORT of zpark.s: a kept sequence below this gives way first
.equ SY_CKPIN, 62                   # CK_PIN of gen.s: the bit of a checkpoint's age that says it is pinned
.equ SY_DOC, 0                      # the request document
.equ SY_CLI, 8                      # 1: the command decide, not the server
.equ SY_STATE, 16                   # its "state"
.equ SY_QS, 24                      # its "questions"
.equ SY_KEY, 32                     # the question in work: its name ('"'), 0 = none yet
.equ SY_Q, 40                       # its object
.equ SY_KIND, 48                    # 0 choice, 1 score, 2 noul
.equ SY_N, 56                       # its options
.equ SY_INS, 64                     # its "instructions", or 0
.equ SY_HASTHR, 72                  # 1: it has a threshold
.equ SY_THR, 80                     # the threshold (double)
.equ SY_TGT, 88                     # the option the threshold is for, -1 = none
.equ SY_ANS, 96                     # 1: its prompt was read (sy_stop)
.equ SY_CACHED, 104                 # tokens of its prompt that were not read again (sy_pin)
.equ SY_OUT, 112                    # where the next answer is written, in the buffer `content`
.equ SY_NQ, 120                     # questions answered
.equ SY_TIN, 128                    # tokens of their prompts
.equ SY_TC, 136                     # of them not read again
.equ SY_T0, 144                     # now_ms when the request began
.equ SY_MAX, 152                    # the largest logit of the options (double)
.equ SY_BEST, 160                   # the most likely option
.equ SY_CHO, 168                    # the chosen one
.equ SY_MARGIN, 176                 # what the threshold is compared with (double)
.equ SY_TMP, 184                    # 8 bytes for a token id or a number
.equ SY_F, 192                      # where the text of its prompt begins: the tokens before it are its fixed part
.equ SY_OPT, 200                    # the options
.equ SO_VAL, 0                      # its name: a JSON string, or 0 = its number
.equ SO_DESC, 8                     # its description: a JSON value, or 0
.equ SO_DTXT, 16                    # or a text of this file, or 0
.equ SO_TOK, 24                     # the token of its answer symbol
.equ SO_LOGIT, 32                   # its logit (double)
.equ SO_P, 40                       # its probability among the options
.equ SO_LP, 48                      # and the logarithm of that
.equ SO_SIZE, 56
.equ SY_SIZE, SY_OPT + SY_MAXOPT*SO_SIZE    # 8 more than a multiple of 16: with the six
                                    # registers sy_complete saves, chat_complete finds
                                    # the stack as it finds it when sv_chat jumps to it
.if SY_SIZE % 16 != 8
.error "SY_SIZE must be 8 more than a multiple of 16"
.endif

.section zcode,"ax",@progbits
sy_path:    .asciz "POST /v1/systemone"
sy_path2:   .asciz "POST /v1/embeddings"
sy_word:    .asciz "decide"
sy_word2:   .asciz "embed"
sy_word4:   .asciz "template"
sy_arr:     .asciz "["
sy_syms:    .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
sy_kstate:  .asciz "state"
sy_kqs:     .asciz "questions"
sy_kreason: .asciz "reasoning"
sy_kabst:   .asciz "abstain"
sy_kcover:  .asciz "coverage"
sy_kstream: .asciz "stream"
sy_ktype:   .asciz "type"
sy_kins:    .asciz "instructions"
sy_kcrit:   .asciz "criteria"
sy_kthr:    .asciz "threshold"
sy_ktgt:    .asciz "target"
sy_vchoice: .asciz "choice"
sy_vscore:  .asciz "score"
sy_vnoul:   .asciz "noul"
sy_voff:    .asciz "off"
sy_von:     .asciz "on"
sy_vauto:   .asciz "auto"
sy_vempty:  .asciz ""
sy_yes1:    .asciz "yes"
sy_yes2:    .asciz "true"
sy_yes3:    .asciz "1"
sy_no1:     .asciz "no"
sy_no2:     .asciz "false"
sy_no3:     .asciz "0"
sy_jno:     .asciz "\"no\""
sy_jyes:    .asciz "\"yes\""
# The prompt.
sy_t0:      .asciz "system\n"
sy_t1:      .ascii "You decide a question about a text. The user gives the text. "
            .ascii "Answer with the symbol of the option that fits, one character, and with "
            .asciz "nothing else.\n\nQuestion: "
sy_t2:      .asciz "\nOptions:\n"
sy_t3:      .asciz " = "
sy_t4:      .asciz ": "
sy_t5:      .asciz "\n"
sy_t6:      .asciz "user\n"
sy_t7:      .asciz "assistant\n"
sy_t8:      .asciz "\n\n"
sy_dno:     .asciz "The answer is no."
sy_dyes:    .asciz "The answer is yes."
# The answer.
sy_r1:      .asciz "{\"model\":\"qwen4-35b-a3b\",\"answers\":{"
sy_r2:      .asciz "},\"usage\":{\"input_tokens\":"
sy_r3:      .asciz ",\"output_tokens\":"
sy_r4:      .asciz ",\"cached_tokens\":"
sy_r5:      .asciz "},\"timing_ms\":"
sy_r6:      .asciz "}"
sy_a1:      .asciz ":{\"type\":\"choice\",\"choice\":"
sy_a2:      .asciz ":{\"type\":\"score\",\"score\":"
sy_a3:      .asciz ":{\"type\":\"noul\",\"noul\":"
sy_a4:      .asciz ",\"probabilities\":{"
sy_a5:      .asciz ",\"confidence\":"
sy_a6:      .asciz ",\"logits\":{"
sy_a7:      .asciz ",\"logprobs\":{"
sy_a8:      .asciz ",\"chosen\":"
sy_a9:      .asciz ",\"target\":"
sy_a10:     .asciz ",\"threshold\":"
sy_a11:     .asciz ",\"margin\":"
sy_a12:     .asciz ",\"legend\":{"
sy_a13:     .asciz "null"
# What is refused.
sy_e0:      .asciz "{\"detail\":\""
sy_e1:      .asciz "question \\\""
sy_e2:      .asciz "\\\": "
sy_e3:      .asciz "\"}"
sy_e4:      .asciz "inferasm: decide: "
st_422:     .asciz "422 Unprocessable Content"
st_500:     .asciz "500 Internal Server Error"
st_501:     .asciz "501 Not Implemented"
sy_j501:    .asciz "{\"error\":{\"message\":\"the model this server has loaded gives no embeddings; a server that is started with an embedding model does\",\"type\":\"invalid_request_error\"}}"
sy_m_need:  .asciz "the request needs \\\"state\\\" and a non-empty object \\\"questions\\\""
sy_m_reas:  .asciz "reasoning \\\"on\\\" and \\\"auto\\\" are not built: the answer is read off without generating text"
sy_m_reasv: .asciz "reasoning must be \\\"off\\\", \\\"on\\\" or \\\"auto\\\""
sy_m_abst:  .asciz "abstain is not built"
sy_m_abstv: .asciz "abstain must be true or false"
sy_m_cover: .asciz "coverage is not built: the probabilities are not calibrated"
sy_m_strm:  .asciz "a decision is not streamed"
sy_m_qobj:  .asciz "it must be an object"
sy_m_type:  .asciz "its type must be \\\"choice\\\", \\\"score\\\" or \\\"noul\\\""
sy_m_cho:   .asciz "the criteria of a choice must be a non-empty object"
sy_m_sco:   .asciz "the criteria of a score must list at least two levels"
sy_m_many:  .asciz "it has more than 62 options"
sy_m_thr:   .asciz "threshold must be a number from -1000000 to 1000000"
sy_m_tgt:   .asciz "target must be one of the options of criteria, written as it is there"
sy_m_thrc:  .asciz "a choice takes threshold and target together, and needs two options for them"
sy_m_thrs:  .asciz "a score takes no threshold and no target"
sy_m_thrn:  .asciz "a noul takes no target: its threshold is for the logit of yes less that of no"
sy_m_room:  .asciz "the answers do not fit in 16 MiB"
sy_m_sym:   .asciz "the tokenizer of the model has no token of its own for every answer symbol"
sy_m_nan:   .asciz "the logit of an option is not a number"
sy_m_file:  .asciz "inferasm: decide: the file is not one JSON object\n"
sy_m_embed: .asciz "inferasm: embed: the model of these files gives no embeddings: the command is for a model trained for them (docs/usage.md, Embeddings)\n"
sy_m_long:  .asciz "inferasm: decide: the prompt of a question is too long\n"
sy_m_why:   .asciz "inferasm: decide: "
sy_u1:      .asciz "       inferasm decide <request file> <model.gguf> [<second split file>]\n"
sy_u2:      .ascii "       inferasm embed <text> <embedding model.gguf>\n"
            .asciz "       inferasm template <chat template> <file of requests>\n"
sy_c1:      .asciz "inferasm: decide: question "
sy_c2:      .asciz ": the symbols are the tokens "
sy_c3:      .asciz " behind the "
sy_c4:      .asciz " tokens "
.balign 8
sy_1e6:     .double 1000000.0
sy_one:     .double 1.0
sy_most:    .double 9.0e18

.balign 16
.globl sy_ask, sy_about, sy_begun, sy_complete, sy_m_file    # zzchat.s
.globl sy_route, sy_valid, sy_enter, sy_msgs, sy_render, sy_pin, ck_pin0, sy_stop, sy_cmd, sy_usage, sy_lost, sy_lost2
# What the command alone uses: a program without main.s and the model (tests/serve_stub.s)
# links this file too, and has no command.
.weak load_files, read_text, s_toolcall, tok_init, model_init, model_localize, s_usage_tm, err_cstr

# ---- where the other files come in ----

# In handle (http.s), in the place of the load of the last path it compares: rsi = the
# request.  -> rdi = the path of this file when the request has it, so that the compare
# that follows finds a chat request; else the path that stood there.  Clobbers rax, rcx.
sy_route:
    lea rdi, [rip+sy_path]
    call route_is
    je 1f
    lea rdi, [rip+h_post_chat2]
1:  ret

# In sv_known2 (zserve.s), in the place of its call of js_valid: rbp = the entry of a
# request in the queue, rsi = its document.  A decision is no stream, whatever its
# document says: -> eax = 0, and nothing is sent to it while it waits.  Else js_valid.
# Clobbers rcx, rdx, rsi, rdi, r8, r9.
sy_valid:
    push rsi
    mov rsi, [rbp+RQ_KEY]
    lea rdi, [rip+sy_path]
    call route_is
    pop rsi
    jne dnc_valid                   # js_valid, and more for another model (zzchat.s)
    xor eax, eax
    ret

# In sv_chat (zserve.s), where it jumped to chat_complete: rdi = the document.
# Clobbers all caller-saved registers.
sy_enter:
    push rdi
    mov rsi, [rip+req]
    lea rdi, [rip+sy_path]
    call route_is
    pop rdi
    jne chat_complete
    xor esi, esi
    jmp sy_complete

# In handle (http.s), where it answers a request for a route it has not, in the place of
# the load of that answer and of its status: a request for embeddings is told that this
# server's model gives none (a server of an embedding model has the route: zzdense.s).
# sy_lost: -> rsi = the answer.  sy_lost2: -> rdi = the status.  Clobber rax, rcx.
sy_lost:
    mov rsi, [rip+req]
    lea rdi, [rip+sy_path2]
    call route_is
    lea rsi, [rip+j_404]
    jne 1f
    lea rsi, [rip+sy_j501]
1:  ret
# -> rdi = the status.  Clobbers rax, rcx, rsi.
sy_lost2:
    mov rsi, [rip+req]
    lea rdi, [rip+sy_path2]
    call route_is
    lea rdi, [rip+st_404]
    jne 1f
    lea rdi, [rip+st_501]
1:  ret

# ZF clear when the request that runs is a decision.  Clobbers rax, rcx.
.globl sy_is                        # zzwith.s, zzchat.s
.globl so_num, sy_ln                # zzlogp.s
.globl sy_exp                       # tests/serve_stub.s
sy_is:
    call rq_ent
    test qword ptr [rax+RQ_FLAG], 1 << RQB_SYS
    ret

# In chat_complete, in the place of its call of js_get for "messages": a decision has
# none and needs none.  -> rax = an array, or what js_get finds (sb_msgs: behind the schema of the answer).
# Clobbers rcx, rdx, rsi, r8, r9, r10, r11.
sy_msgs:
    mov qword ptr [rip+sb_on], 0    # an answer's own schema (zzzschema.s)
    push rsi
    push rdi
    call sy_is
    pop rdi
    pop rsi
    jz sb_msgs
    lea rax, [rip+sy_arr]
    ret

# In chat_complete, in the place of the store of 0 in pe_pos, behind the match of the
# prompt against the sequence: rbx = the tokens the prompt goes on from, r12 = where
# chat_complete would pin a checkpoint, or 0.  For a decision the place is the second
# <|im_start|>, where the text begins: what stands before it is the same for every
# request with this question, and sy_keep goes back there.  A prompt that goes on from
# there has the checkpoint taken again in its place, which keeps its pin.  One that goes
# on from behind it (another fiber read the same text, or the request gave way and comes
# again) -> r12 = 0, and chat_complete looks for a place itself: the last <|im_start|>,
# if ten tokens or more follow it.  Behind this one follow "assistant", a line feed, the
# two tokens of the reasoning and two line feeds: six tokens with the tokenizer of the
# model (T-DECIDE counts them), so nothing is pinned.
# Clobbers rax, rcx, rdx, rsi.
sy_pin:
    mov qword ptr [rip+pe_pos], 0
    call sy_is
    jz 9f
    mov [rbp+SY_CACHED], rbx
    mov [rip+n_shared], rbx         # (the line on stderr: of the question, not of the first)
    xor r12d, r12d
    mov [rbp+SY_F], r12
    mov rsi, [rip+ids]
    mov rcx, [rip+n_ids]
    mov eax, [rip+id_im_start]
    mov edx, 1
1:  cmp rdx, rcx
    jae 9f
    cmp [rsi+rdx*4], eax
    je 2f
    inc rdx
    jmp 1b
2:  mov [rbp+SY_F], rdx
    cmp rbx, rdx
    ja 9f
    mov r12, rdx
9:  ret

# From chat_complete, in the place of ck_pin (gen.s): a slot that gen_reset or gen_rewind has
# emptied keeps the pin bit of the checkpoint it held, and ck_pin reads it as a pin one token
# before the start: near enough to serve, so that it pins nothing below PIN_NEAR tokens.  The
# bits of the empty slots go first here.  Clobbers rax, rcx, rdx, rsi, rdi.
ck_pin0:
    lea rsi, [rip+ck_pos]
    lea rdx, [rip+ck_age]
    xor ecx, ecx
5:  cmp qword ptr [rsi+rcx*8], -1
    jne 6f
    btr qword ptr [rdx+rcx*8], SY_CKPIN
6:  inc ecx
    cmp ecx, offset N_CK
    jb 5b
    jmp ck_pin

# In dnc_prompt (zzchat.s), what sy_pin does for the big model: rbx = the tokens the prompt goes
# on from.  For a decision they are noted, and where its text begins: at the second of the
# three marks that begin a turn (edx = 2), at the only one, where the system text has none
# (edx = 1), or at pl_at (edx = 0).  -> rcx = that place, or -1.  Clobbers rax, rdx, rsi.
sy_begun:
    call sy_is
    mov rcx, -1
    jz 2f
    mov [rbp+SY_CACHED], rbx
    mov [rip+n_shared], rbx         # (as in sy_pin)
    test edx, edx
    jnz 3f
    mov rcx, [rip+pl_at]
    jmp 1f
3:  mov rsi, [rip+ids]
    mov eax, [rip+id_im_start]
    cmp qword ptr [rip+pl_fused], 0 # the token before every text is no turn, whichever it is, unless the first turn
    jne 0f                          # begins with the same one
    cmp qword ptr [rip+dnc_bos], -1
    je 0f
    xor ecx, ecx
0:  inc rcx
    cmp [rsi+rcx*4], eax
    jne 0b
    dec edx
    jnz 0b
1:  mov [rbp+SY_F], rcx
2:  ret

# After the answer to a question: the sequence goes back to where the text began, and
# that beginning is kept among the kept sequences, so that the next request with this
# question finds it whichever fiber takes it and whatever was asked in between
# (park_switch, gen.s), and reads the text alone.  No conversation gives way for it:
# - it is kept only when a place is free or holds a sequence below SY_SHORT tokens, the
#   kind that gives way first anyway (park_keep takes such a place);
# - and only when the memory of all places has room for it as they are (park_room would
#   else take the room from the oldest long one);
# - a beginning of SY_SHORT tokens or more is not kept here at all: it stays the sequence
#   of the fiber, and is to the server what a conversation of that length is.
# Where it is not kept, a beginning below PARK_MIN tokens stays the sequence of this fiber
# as long as that lasts; a longer one would be kept when the next prompt comes, in the
# place of a conversation, and is dropped.  Not kept a second time when another fiber
# has asked the same question meanwhile.  The command has no next request.
# A model of zzchat.s has places of its own kind: dnc_keep.
# Clobbers all caller-saved registers.
sy_keep:
    mov rcx, [rbp+SY_F]
    cmp qword ptr [rip+dnc_on], 0
    jne dnc_keep
    cmp qword ptr [rbp+SY_CLI], 0
    jne 9f
    mov rdi, [rbp+SY_F]
    test rdi, rdi
    jz 9f
    call gen_rewind
    test rax, rax
    jz 9f
    cmp rax, SY_SHORT
    jae 9f
    xor ecx, ecx
    xor r8d, r8d                    # 1: there is such a place
    xor r11d, r11d                  # tokens whose caches the places hold memory for
1:  lea rsi, [rip+park_hw]
    add r11, [rsi+rcx*8]
    lea rsi, [rip+park_n]
    mov rdx, [rsi+rcx*8]
    cmp rdx, SY_SHORT
    jae 3f
    mov r8d, 1
    cmp rdx, rax
    jne 3f
    lea rsi, [rip+park_mem]
    mov rsi, [rsi+rcx*8]            # its tokens
    lea rdi, [rip+seq]
    xor r9d, r9d
2:  cmp r9, rax
    jae 8f                          # this very sequence is kept
    mov r10d, [rsi+r9*4]
    cmp r10d, [rdi+r9*4]
    jne 3f
    inc r9
    jmp 2b
3:  inc ecx
    cmp rcx, [rip+n_park]
    jb 1b
    test r8d, r8d
    jz 4f
    lea rsi, [rip+park_hw]
    add r11, [rsi+N_PARK*8]         # (the spare place)
    add r11, rax
    push rax
    push r13
    call park_limit                 # r13 = what they may hold
    cmp r11, r13
    pop r13
    pop rax
    ja 4f
    call run_seen
    call park_keep
8:  jmp gen_reset
4:  cmp rax, offset PARK_MIN
    jae 8b
9:  ret

# In chat_complete, in the place of its call of now_ms behind the prompt: a decision is
# at its end here.  Its line on stderr, and chat_complete is left the way it ends itself.
# The driver finds the logits in pe_logits.  For another request -> rax as now_ms.
# Clobbers rcx, rdx, rsi, rdi, r11.
sy_stop:
    call sy_is
    jz now_ms
    call now_ms
    mov [rip+t_prompt], rax
    mov qword ptr [rbp+SY_ANS], 1
    mov rax, [rip+n_ids]
    add [rbp+SY_TIN], rax
    mov rax, [rbp+SY_CACHED]
    add [rbp+SY_TC], rax
    cmp qword ptr [rbp+SY_CLI], 0
    jne 1f
    call log_request
    jmp 2f
1:  call sy_show
2:  add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The command decide, for every question, on stderr: the tokens of the answer symbols and
# the tokens of the prompt, which `fwd` computes the same logits for.
sy_show:
    push rbx
    call rb_reset
    lea rsi, [rip+sy_c1]
    call rb_cstr
    mov rsi, [rbp+SY_KEY]
    call str_end
    mov rdx, rax
    sub rdx, rsi
    call rb_mem
    lea rsi, [rip+sy_c2]
    call rb_cstr
    xor ebx, ebx
1:  cmp rbx, [rbp+SY_N]
    jae 3f
    test rbx, rbx
    jz 2f
    mov rdi, [rip+rb_p]
    mov byte ptr [rdi], ','
    inc qword ptr [rip+rb_p]
2:  imul rax, rbx, SO_SIZE
    mov rax, [rbp+rax+SY_OPT+SO_TOK]
    call sp_answer
    call rb_u64
    inc rbx
    jmp 1b
3:  lea rsi, [rip+sy_c3]
    call rb_cstr
    mov rax, [rip+n_ids]
    call rb_u64
    lea rsi, [rip+sy_c4]
    call rb_cstr
    xor ebx, ebx
4:  cmp rbx, [rip+n_ids]
    jae 6f
    test rbx, rbx
    jz 5f
    mov rdi, [rip+rb_p]
    mov byte ptr [rdi], ','
    inc qword ptr [rip+rb_p]
5:  mov rax, [rip+ids]
    mov eax, [rax+rbx*4]
    call rb_u64
    inc rbx
    jmp 4b
6:  lea rsi, [rip+sy_t5]
    call rb_cstr
    call sy_err2
    pop rbx
    ret

# The response buffer to stderr; it is empty afterwards.
sy_err2:
    mov eax, SYS_write
    mov edi, 2
    mov rsi, [rip+rbuf]
    mov rdx, [rip+rb_p]
    sub rdx, rsi
    syscall
    jmp rb_reset

# ---- the prompt ----

# A value of the request (rsi, or 0) as text behind the prompt: the text of a string,
# nothing for null and for a value that is not there, anything else as JSON.  No byte 0xff
# comes of it, which in the rendered prompt announces a control token: js_str and js_copy
# leave it out (T-STUB).
sy_text:
    test rsi, rsi
    jz 1f
    cmp byte ptr [rsi], '"'
    je pb_str
    cmp byte ptr [rsi], 'n'
    jne pb_json
1:  ret

# In chat_complete, in the place of its call of render_prompt: the prompt of the question
# in work, for a decision.  -> r15 = its end, as render_prompt.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
sy_render:
    cmp qword ptr [rip+dnc_on], 0   # a model of another architecture: its whole way to the
    jne dnc_prompt                  # answer is in zzchat.s
    call sy_is
    jz render_prompt
    push rbx
    push r12
    xor eax, eax
    mov [rip+lang_start], rax       # (lang_prime, force_tool: nothing to do)
    mov [rip+pb_over], rax
    mov [rip+tc_force], rax
    mov r15, [rip+pbuf]
    mov eax, [rip+id_im_start]
    call pb_special
    lea rsi, [rip+sy_t0]
    call pb_cstr
    call sy_ask
    mov eax, [rip+id_im_end]
    call pb_special
    lea rsi, [rip+sy_t5]
    call pb_cstr
    mov eax, [rip+id_im_start]
    call pb_special
    lea rsi, [rip+sy_t6]
    call pb_cstr
    call sy_about
    mov eax, [rip+id_im_end]
    call pb_special
    lea rsi, [rip+sy_t5]
    call pb_cstr
    mov eax, [rip+id_im_start]
    call pb_special
    lea rsi, [rip+sy_t7]
    call pb_cstr
    mov eax, [rip+id_think]         # no reasoning, as the template ends a prompt
    call pb_special
    mov eax, [rip+id_ethink]
    call pb_special
    lea rsi, [rip+sy_t8]
    call pb_cstr
    pop r12
    pop rbx
    ret

# The text of the system turn: what is asked, and the options.  Behind the prompt at r15,
# which grows.  Clobbers all caller-saved registers.
sy_ask:
    push rbx
    push r12
    lea rsi, [rip+sy_t1]
    call pb_cstr
    mov rsi, [rbp+SY_INS]
    call sy_text
    lea rsi, [rip+sy_t2]
    call pb_cstr
    xor ebx, ebx
1:  cmp rbx, [rbp+SY_N]
    jae 6f
    call pb_guard
    lea rax, [rip+sy_syms]
    mov al, [rax+rbx]
    mov [r15], al
    inc r15
    lea rsi, [rip+sy_t3]
    call pb_cstr
    imul r12, rbx, SO_SIZE
    lea r12, [rbp+r12+SY_OPT]
    mov rsi, [r12+SO_VAL]
    test rsi, rsi
    jz 2f
    call pb_str
    jmp 3f
2:  mov rax, rbx
    mov rdi, r15
    call fmt_u64
    mov r15, rdi
3:  mov rsi, [r12+SO_DESC]          # ": " and the description, where there is one
    test rsi, rsi
    jz 4f
    cmp byte ptr [rsi], 'n'
    je 5f
    cmp word ptr [rsi], 0x2222      # an empty string
    je 5f
    lea rsi, [rip+sy_t4]
    call pb_cstr
    mov rsi, [r12+SO_DESC]
    call sy_text
    jmp 5f
4:  cmp qword ptr [r12+SO_DTXT], 0
    je 5f
    lea rsi, [rip+sy_t4]
    call pb_cstr
    mov rsi, [r12+SO_DTXT]
    call pb_cstr
5:  lea rsi, [rip+sy_t5]
    call pb_cstr
    inc rbx
    jmp 1b
6:  pop r12
    pop rbx
    ret

# The text of the user turn: a string as it is, anything else as JSON, behind the prompt at r15,
# which grows.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
sy_about:
    mov rsi, [rbp+SY_STATE]
    cmp byte ptr [rsi], '"'
    je pb_str
    jmp pb_json

# ---- a question ----

# ZF set when the JSON strings rsi and rdi are written alike.  Clobbers rax, rsi, rdi.
sy_same:
    inc rsi
    inc rdi
1:  mov al, [rsi]
    cmp al, [rdi]
    jne 9f
    inc rsi
    inc rdi
    cmp al, '"'
    je 9f
    cmp al, '\\'
    jne 1b
    mov al, [rsi]
    cmp al, [rdi]
    jne 9f
    inc rsi
    inc rdi
    jmp 1b
9:  ret

# ZF set when the JSON string rsi is the word rdi (small letters and digits), in any
# letter case; -> rdi = in that word, where they part, or at its end (sy_word3 goes on from there).  Clobbers rax, rcx, rsi.
sy_word_is:
    inc rsi
1:  mov al, [rdi]
    test al, al
    jz 2f
    mov cl, [rsi]
    or cl, 0x20
    cmp cl, al
    jne 9f
    inc rsi
    inc rdi
    jmp 1b
2:  cmp byte ptr [rsi], '"'
9:  ret

# ZF set when the JSON string rsi is one of the three words from rdi on (each
# zero-terminated, one behind the other).  Clobbers rax, rcx, rdx, rdi, r8.
sy_word3:
    mov r8, rsi
    mov edx, 3
1:  mov rsi, r8
    call sy_word_is
    je 9f
2:  cmp byte ptr [rdi], 0           # to the next word
    lea rdi, [rdi+1]
    jne 2b
    dec edx
    jnz 1b
    test rsp, rsp                   # ZF clear
9:  mov rsi, r8
    ret

# Read the question whose name is at rsi: its kind, its options with the tokens of their
# answer symbols, its threshold.  -> rax = 0, or the text of what is wrong with it.
# Clobbers all caller-saved registers.
sy_opts:
    push rbx
    push r12
    push r13
    push r14
    mov [rbp+SY_KEY], rsi
    call js_obj_val
    mov [rbp+SY_Q], rax
    lea r14, [rip+sy_m_qobj]
    cmp byte ptr [rax], '{'
    jne .Lso_bad
    mov rsi, rax
    lea rdi, [rip+sy_ktype]
    call js_get
    lea r14, [rip+sy_m_type]
    test rax, rax
    jz .Lso_bad
    mov rbx, rax
    xor r13d, r13d                  # the kind
    mov rsi, rbx
    lea rdi, [rip+sy_vchoice]
    call js_is_str
    je 1f
    inc r13d
    mov rsi, rbx
    lea rdi, [rip+sy_vscore]
    call js_is_str
    je 1f
    inc r13d
    mov rsi, rbx
    lea rdi, [rip+sy_vnoul]
    call js_is_str
    jne .Lso_bad
1:  mov [rbp+SY_KIND], r13
    mov rsi, [rbp+SY_Q]
    lea rdi, [rip+sy_kins]
    call js_get
    mov [rbp+SY_INS], rax
    mov rsi, [rbp+SY_Q]
    lea rdi, [rip+sy_kcrit]
    call js_get
    mov r12, rax                    # the criteria, or 0
    xor r13d, r13d                  # options so far
    cmp qword ptr [rbp+SY_KIND], 1
    je .Lso_score
    ja .Lso_noul
    lea r14, [rip+sy_m_cho]         # a choice: the members of an object
    test r12, r12
    jz .Lso_bad
    cmp byte ptr [r12], '{'
    jne .Lso_bad
.Lso_members:
    mov rsi, r12
    call js_obj_first
    test rax, rax
    jz .Lso_counted
2:  cmp r13, SY_MAXOPT
    jae .Lso_many
    imul rcx, r13, SO_SIZE
    lea rbx, [rbp+rcx+SY_OPT]
    mov [rbx+SO_VAL], rax
    mov qword ptr [rbx+SO_DTXT], 0
    mov rsi, rax
    call js_obj_val
    mov [rbx+SO_DESC], rax
    inc r13
    mov rsi, rax
    call js_obj_next
    test rax, rax
    jnz 2b
    jmp .Lso_counted
.Lso_score:                         # a score: the elements of an array, numbered from 0,
    lea r14, [rip+sy_m_sco]         # or the members of an object
    test r12, r12
    jz .Lso_bad
    cmp byte ptr [r12], '{'
    je .Lso_members
    cmp byte ptr [r12], '['
    jne .Lso_bad
    mov rsi, r12
    call js_first
3:  test rax, rax
    jz .Lso_counted
    cmp r13, SY_MAXOPT
    jae .Lso_many
    imul rcx, r13, SO_SIZE
    lea rbx, [rbp+rcx+SY_OPT]
    mov qword ptr [rbx+SO_VAL], 0
    mov qword ptr [rbx+SO_DTXT], 0
    mov [rbx+SO_DESC], rax
    inc r13
    mov rsi, rax
    call js_next
    jmp 3b
.Lso_noul:                          # a noul: no, then yes; an object of criteria may
    lea rbx, [rbp+SY_OPT]           # describe them
    lea rax, [rip+sy_jno]
    mov [rbx+SO_VAL], rax
    lea rax, [rip+sy_jyes]
    mov [rbx+SO_SIZE+SO_VAL], rax
    lea rax, [rip+sy_dno]
    mov [rbx+SO_DTXT], rax
    lea rax, [rip+sy_dyes]
    mov [rbx+SO_SIZE+SO_DTXT], rax
    xor eax, eax
    mov [rbx+SO_DESC], rax
    mov [rbx+SO_SIZE+SO_DESC], rax
    mov r13d, 2
    test r12, r12
    jz .Lso_counted
    cmp byte ptr [r12], '{'
    jne .Lso_counted
    mov rsi, r12
    call js_obj_first
4:  test rax, rax
    jz .Lso_counted
    mov r12, rax                    # a key
    mov rsi, rax
    call js_obj_val
    mov r14, rax                    # its value
    mov rsi, r12
    lea rdi, [rip+sy_no1]
    call sy_word3
    jne 5f
    cmp qword ptr [rbx+SO_DESC], 0  # the first of its kind counts
    jne 6f
    mov [rbx+SO_DESC], r14
    mov qword ptr [rbx+SO_DTXT], 0
    jmp 6f
5:  mov rsi, r12
    lea rdi, [rip+sy_yes1]
    call sy_word3
    jne 6f
    cmp qword ptr [rbx+SO_SIZE+SO_DESC], 0
    jne 6f
    mov [rbx+SO_SIZE+SO_DESC], r14
    mov qword ptr [rbx+SO_SIZE+SO_DTXT], 0
6:  mov rsi, r14
    call js_obj_next
    jmp 4b
.Lso_many:
    lea r14, [rip+sy_m_many]
    jmp .Lso_bad
.Lso_counted:
    mov [rbp+SY_N], r13
    cmp qword ptr [rbp+SY_KIND], 1
    ja 7f
    jb 61f
    lea r14, [rip+sy_m_sco]
    cmp r13, 2
    jb .Lso_bad
    jmp 7f
61: lea r14, [rip+sy_m_cho]
    test r13, r13
    jz .Lso_bad
7:  xor ebx, ebx                    # the token of every answer symbol: one each, all different
    lea r14, [rip+sy_m_sym]
8:  cmp rbx, [rbp+SY_N]
    jae 10f
    lea rsi, [rip+sy_syms]
    add rsi, rbx
    mov edx, 1
    lea rdi, [rbp+SY_TMP]
    mov ecx, 2
    call tok_on
    cmp rax, 1
    jne .Lso_bad
    mov eax, [rbp+SY_TMP]
    xor ecx, ecx
9:  cmp rcx, rbx
    jae 91f
    imul rdx, rcx, SO_SIZE
    cmp [rbp+rdx+SY_OPT+SO_TOK], rax
    je .Lso_bad
    inc rcx
    jmp 9b
91: imul rdx, rbx, SO_SIZE
    mov [rbp+rdx+SY_OPT+SO_TOK], rax
    inc rbx
    jmp 8b
10: mov qword ptr [rbp+SY_HASTHR], 0     # the threshold
    mov rsi, [rbp+SY_Q]
    lea rdi, [rip+sy_kthr]
    call js_get
    test rax, rax
    jz 12f
    cmp byte ptr [rax], 'n'
    je 12f
    lea r14, [rip+sy_m_thr]
    mov cl, [rax]
    cmp cl, '-'
    je 11f
    sub cl, '0'
    cmp cl, 9
    ja .Lso_bad
11: mov rsi, rax
    call js_num
    vmovsd [rbp+SY_THR], xmm0
    vandpd xmm1, xmm0, [rip+sy_abs]
    vucomisd xmm1, [rip+sy_1e6]
    ja .Lso_bad
    jp .Lso_bad
    mov qword ptr [rbp+SY_HASTHR], 1
12: mov qword ptr [rbp+SY_TGT], -1       # the option it is for
    mov rsi, [rbp+SY_Q]
    lea rdi, [rip+sy_ktgt]
    call js_get
    test rax, rax
    jz 15f
    cmp byte ptr [rax], 'n'
    je 15f
    lea r14, [rip+sy_m_tgt]
    cmp byte ptr [rax], '"'
    jne .Lso_bad
    mov r12, rax
    xor ebx, ebx
13: cmp rbx, [rbp+SY_N]
    jae .Lso_bad
    imul rdx, rbx, SO_SIZE
    mov rdi, [rbp+rdx+SY_OPT+SO_VAL]
    test rdi, rdi
    jz 14f
    mov rsi, r12
    call sy_same
    je 141f
14: inc rbx
    jmp 13b
141:mov [rbp+SY_TGT], rbx
15: mov rax, [rbp+SY_KIND]          # which kind takes what
    cmp rax, 1
    je 17f
    ja 16f
    lea r14, [rip+sy_m_thrc]        # a choice: both or none, and something to compare with
    mov rcx, [rbp+SY_TGT]
    inc rcx
    setnz cl
    movzx ecx, cl
    cmp rcx, [rbp+SY_HASTHR]
    jne .Lso_bad
    test rcx, rcx
    jz 18f
    cmp qword ptr [rbp+SY_N], 2
    jb .Lso_bad
    jmp 18f
16: lea r14, [rip+sy_m_thrn]        # a noul: its threshold is for yes
    cmp qword ptr [rbp+SY_TGT], -1
    jne .Lso_bad
    jmp 18f
17: lea r14, [rip+sy_m_thrs]        # a score: neither
    cmp qword ptr [rbp+SY_TGT], -1
    jne .Lso_bad
    cmp qword ptr [rbp+SY_HASTHR], 0
    jne .Lso_bad
18: xor r14d, r14d
.Lso_bad:
    mov rax, r14
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

.balign 16
sy_abs:     .quad 0x7fffffffffffffff, 0x7fffffffffffffff

# ---- numbers ----

# xmm0 -> e to the power of it.  Of the general registers it clobbers rax.
sy_exp:
    sub rsp, 8
    vmovsd [rsp], xmm0
    fld qword ptr [rsp]
    fldl2e
    fmulp st(1), st
    fld st(0)
    frndint
    fxch st(1)
    fsub st, st(1)
    f2xm1
    fld1
    faddp st(1), st
    fscale
    fstp st(1)
    fstp qword ptr [rsp]
    vmovsd xmm0, [rsp]
    add rsp, 8
    ret

# xmm0 (above 0) -> its natural logarithm.  Clobbers no general register.
sy_ln:
    sub rsp, 8
    vmovsd [rsp], xmm0
    fldln2
    fld qword ptr [rsp]
    fyl2x
    fstp qword ptr [rsp]
    vmovsd xmm0, [rsp]
    add rsp, 8
    ret

# ---- the answer: r14 = where it is written ----

# The zero-terminated text rsi.  Clobbers rax, rsi.
so_cstr:
1:  mov al, [rsi]
    test al, al
    jz 2f
    mov [r14], al
    inc rsi
    inc r14
    jmp 1b
2:  ret

# The JSON string rsi as it is written.  Clobbers rax, rcx, rsi, rdi.
so_jstr:
    call str_end
    mov rcx, rax
    sub rcx, rsi
    mov rdi, r14
    rep movsb
    mov r14, rdi
    ret

# The name of the option rbx as a JSON string.  Clobbers rax, rcx, rdx, rsi, rdi.
so_name:
    imul rax, rbx, SO_SIZE
    mov rsi, [rbp+rax+SY_OPT+SO_VAL]
    test rsi, rsi
    jnz so_jstr
    mov byte ptr [r14], '"'
    lea rdi, [r14+1]
    mov rax, rbx
    call fmt_u64
    mov byte ptr [rdi], '"'
    lea r14, [rdi+1]
    ret

# xmm0 in decimal with six places.  Clobbers rax, rcx, rdx, rsi, rdi, xmm0, xmm1.
so_num:
    vmovq rsi, xmm0                 # its sign
    vandpd xmm0, xmm0, [rip+sy_abs]
    vmulsd xmm0, xmm0, [rip+sy_1e6]
    vminsd xmm0, xmm0, [rip+sy_most]    # (no logit is near it: the number stays one)
    vcvtsd2si rax, xmm0             # to the nearest
    test rax, rax
    jz 1f
    test rsi, rsi
    jns 1f
    mov byte ptr [r14], '-'
    inc r14
1:  xor edx, edx
    mov ecx, 1000000
    div rcx
    push rdx
    mov rdi, r14
    call fmt_u64
    mov byte ptr [rdi], '.'
    pop rax
    mov ecx, 10
    lea rsi, [rdi+6]
2:  xor edx, edx
    div rcx
    add dl, '0'
    mov [rsi], dl
    dec rsi
    cmp rsi, rdi
    ja 2b
    lea r14, [rdi+7]
    ret

# rsi = the head of a table, rdx = which number of an option: {"name":number,...}.
# Clobbers all caller-saved registers.
so_table:
    push rbx
    push r12
    mov r12, rdx
    call so_cstr
    xor ebx, ebx
1:  cmp rbx, [rbp+SY_N]
    jae 3f
    test rbx, rbx
    jz 2f
    mov byte ptr [r14], ','
    inc r14
2:  call so_name
    mov byte ptr [r14], ':'
    inc r14
    imul rax, rbx, SO_SIZE
    add rax, r12
    vmovsd xmm0, [rbp+rax+SY_OPT]
    call so_num
    inc rbx
    jmp 1b
3:  mov byte ptr [r14], '}'
    inc r14
    pop r12
    pop rbx
    ret

# The answer to the question in work, from the logits in pe_logits, behind the answers
# so far.  -> rax = 0, or the text of what is wrong.  Clobbers all caller-saved registers.
sy_answer:
    push rbx
    push r12
    push r13
    push r14
    mov r13, [rip+pe_logits]
    xor ebx, ebx                    # the logits, the largest and where it is first
    lea r12, [rbp+SY_OPT]
1:  mov eax, [r12+SO_TOK]
    call sp_answer                  # (zzspm.s: with a blank before it, after some prompts)
    vcvtss2sd xmm0, xmm0, dword ptr [r13+rax*4]
    vmovsd [r12+SO_LOGIT], xmm0
    vmovq rax, xmm0
    shr rax, 52
    and eax, 0x7ff
    cmp eax, 0x7ff
    je .Lsa_nan
    test rbx, rbx
    jz 2f
    vucomisd xmm0, [rbp+SY_MAX]
    jbe 3f
2:  vmovsd [rbp+SY_MAX], xmm0
    mov [rbp+SY_BEST], rbx
3:  add r12, SO_SIZE
    inc rbx
    cmp rbx, [rbp+SY_N]
    jb 1b
    xor ebx, ebx                    # e to the power of each less the largest, and their sum
    lea r12, [rbp+SY_OPT]
    vxorpd xmm2, xmm2, xmm2
4:  vmovsd xmm0, [r12+SO_LOGIT]
    vsubsd xmm0, xmm0, [rbp+SY_MAX]
    vmovsd [r12+SO_LP], xmm0
    vmovsd [rbp+SY_TMP], xmm2
    call sy_exp
    vmovsd xmm2, [rbp+SY_TMP]
    vmovsd [r12+SO_P], xmm0
    vaddsd xmm2, xmm2, xmm0
    add r12, SO_SIZE
    inc rbx
    cmp rbx, [rbp+SY_N]
    jb 4b
    vmovsd [rbp+SY_TMP], xmm2
    vmovapd xmm0, xmm2
    call sy_ln
    vmovsd xmm2, [rbp+SY_TMP]       # the sum, and xmm0 = its logarithm
    xor ebx, ebx
    lea r12, [rbp+SY_OPT]
5:  vmovsd xmm1, [r12+SO_P]
    vdivsd xmm1, xmm1, xmm2
    vmovsd [r12+SO_P], xmm1
    vmovsd xmm1, [r12+SO_LP]
    vsubsd xmm1, xmm1, xmm0
    vmovsd [r12+SO_LP], xmm1
    add r12, SO_SIZE
    inc rbx
    cmp rbx, [rbp+SY_N]
    jb 5b
    # the chosen option: the most likely one, or what the threshold says
    mov rax, [rbp+SY_BEST]
    mov [rbp+SY_CHO], rax
    cmp qword ptr [rbp+SY_KIND], 1
    je .Lsa_write
    ja 8f
    cmp qword ptr [rbp+SY_HASTHR], 0     # a choice with a threshold: the logit of the target
    je .Lsa_write                   # less the largest of the others
    xor ebx, ebx
    mov r12, -1                     # the most likely of the others
6:  cmp rbx, [rbp+SY_TGT]
    je 7f
    imul rax, rbx, SO_SIZE
    vmovsd xmm0, [rbp+rax+SY_OPT+SO_LOGIT]
    cmp r12, -1
    je 61f
    vucomisd xmm0, xmm1
    jbe 7f
61: vmovapd xmm1, xmm0
    mov r12, rbx
7:  inc rbx
    cmp rbx, [rbp+SY_N]
    jb 6b
    imul rax, qword ptr [rbp+SY_TGT], SO_SIZE
    vmovsd xmm0, [rbp+rax+SY_OPT+SO_LOGIT]
    vsubsd xmm0, xmm0, xmm1
    vmovsd [rbp+SY_MARGIN], xmm0
    mov rax, [rbp+SY_TGT]
    vucomisd xmm0, [rbp+SY_THR]
    jae 71f
    mov rax, r12
71: mov [rbp+SY_CHO], rax
    jmp .Lsa_write
8:  vmovsd xmm0, [rbp+SY_OPT+SO_SIZE+SO_LOGIT]   # a noul: yes less no
    vsubsd xmm0, xmm0, [rbp+SY_OPT+SO_LOGIT]
    vmovsd [rbp+SY_MARGIN], xmm0
    cmp qword ptr [rbp+SY_HASTHR], 0
    je .Lsa_write
    xor eax, eax
    vucomisd xmm0, [rbp+SY_THR]
    setae al
    mov [rbp+SY_CHO], rax
.Lsa_write:
    mov r14, [rbp+SY_OUT]
    cmp qword ptr [rbp+SY_NQ], 0
    je 9f
    mov byte ptr [r14], ','
    inc r14
9:  mov rsi, [rbp+SY_KEY]
    call so_jstr
    mov rax, [rbp+SY_KIND]
    cmp rax, 1
    je .Lsa_score
    ja .Lsa_noul
    lea rsi, [rip+sy_a1]            # a choice
    call so_cstr
    mov rbx, [rbp+SY_BEST]
    call so_name
    call .Lsa_tables
    lea rsi, [rip+sy_a8]
    call so_cstr
    mov rbx, [rbp+SY_CHO]
    call so_name
    cmp qword ptr [rbp+SY_HASTHR], 0
    je .Lsa_end
    lea rsi, [rip+sy_a9]
    call so_cstr
    mov rbx, [rbp+SY_TGT]
    call so_name
    jmp .Lsa_thr
.Lsa_score:
    lea rsi, [rip+sy_a2]            # a score: the mean place of the level, from 0
    call so_cstr
    vxorpd xmm0, xmm0, xmm0
    xor ebx, ebx
10: vcvtsi2sd xmm1, xmm1, rbx
    imul rax, rbx, SO_SIZE
    vmulsd xmm1, xmm1, [rbp+rax+SY_OPT+SO_P]
    vaddsd xmm0, xmm0, xmm1
    inc rbx
    cmp rbx, [rbp+SY_N]
    jb 10b
    call so_num
    lea rsi, [rip+sy_a12]           # and what the levels are
    call so_cstr
    xor ebx, ebx
11: test rbx, rbx
    jz 12f
    mov byte ptr [r14], ','
    inc r14
12: call so_name
    mov byte ptr [r14], ':'
    inc r14
    imul rax, rbx, SO_SIZE
    mov rsi, [rbp+rax+SY_OPT+SO_DESC]
    test rsi, rsi
    jz 13f
    mov rdi, r14
    call js_copy
    mov r14, rdi
    jmp 14f
13: lea rsi, [rip+sy_a13]
    call so_cstr
14: inc rbx
    cmp rbx, [rbp+SY_N]
    jb 11b
    mov byte ptr [r14], '}'
    inc r14
    call .Lsa_tables
    jmp .Lsa_end
.Lsa_noul:
    lea rsi, [rip+sy_a3]            # a noul: the probability of yes
    call so_cstr
    vmovsd xmm0, [rbp+SY_OPT+SO_SIZE+SO_P]
    call so_num
    lea rsi, [rip+sy_a6]
    mov edx, SO_LOGIT
    call so_table
    lea rsi, [rip+sy_a7]
    mov edx, SO_LP
    call so_table
    lea rsi, [rip+sy_a8]
    call so_cstr
    mov rbx, [rbp+SY_CHO]
    call so_name
    lea rsi, [rip+sy_a11]
    call so_cstr
    vmovsd xmm0, [rbp+SY_MARGIN]
    call so_num
    cmp qword ptr [rbp+SY_HASTHR], 0
    je .Lsa_end
    lea rsi, [rip+sy_a10]
    call so_cstr
    vmovsd xmm0, [rbp+SY_THR]
    call so_num
    jmp .Lsa_end
.Lsa_thr:
    lea rsi, [rip+sy_a10]
    call so_cstr
    vmovsd xmm0, [rbp+SY_THR]
    call so_num
    lea rsi, [rip+sy_a11]
    call so_cstr
    vmovsd xmm0, [rbp+SY_MARGIN]
    call so_num
.Lsa_end:
    mov byte ptr [r14], '}'
    inc r14
    mov [rbp+SY_OUT], r14
    inc qword ptr [rbp+SY_NQ]
    xor eax, eax
.Lsa_out:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lsa_nan:
    lea rax, [rip+sy_m_nan]
    jmp .Lsa_out
# The three tables, and the confidence: 1 when one option has all, 0 when all have the same.
.Lsa_tables:
    lea rsi, [rip+sy_a4]
    mov edx, SO_P
    call so_table
    lea rsi, [rip+sy_a5]
    call so_cstr
    vmovsd xmm0, [rip+sy_one]
    mov rax, [rbp+SY_N]
    cmp rax, 2
    jb 15f
    vcvtsi2sd xmm1, xmm1, rax
    imul rcx, qword ptr [rbp+SY_BEST], SO_SIZE
    vmulsd xmm0, xmm1, [rbp+rcx+SY_OPT+SO_P]
    vsubsd xmm0, xmm0, [rip+sy_one]
    vsubsd xmm1, xmm1, [rip+sy_one]
    vdivsd xmm0, xmm0, xmm1
    vxorpd xmm1, xmm1, xmm1
    vmaxsd xmm0, xmm0, xmm1
    vminsd xmm0, xmm0, [rip+sy_one]
15: call so_num
    lea rsi, [rip+sy_a6]
    mov edx, SO_LOGIT
    call so_table
    lea rsi, [rip+sy_a7]
    mov edx, SO_LP
    jmp so_table

# Bytes the answer to the question in work needs at the most -> rax.  Clobbers rcx, rdx,
# rsi.
sy_need:
    push rbx
    push r12
    mov rsi, [rbp+SY_KEY]
    call str_end
    sub rax, rsi
    lea r12, [rax+512]
    xor ebx, ebx
1:  cmp rbx, [rbp+SY_N]
    jae 4f
    imul rdx, rbx, SO_SIZE
    lea rdx, [rbp+rdx+SY_OPT]
    add r12, 256                    # its numbers and what stands between them, and its name: in
    mov rsi, [rdx+SO_VAL]           # four tables, and as the choice, the chosen one and the target
    test rsi, rsi
    jz 2f
    call str_end
    sub rax, rsi
    shl rax, 3
    add r12, rax
2:  cmp qword ptr [rbp+SY_KIND], 1  # the legend of a score: js_copy, six times at the most
    jne 3f
    mov rsi, [rdx+SO_DESC]
    test rsi, rsi
    jz 3f
    mov rcx, rsi
    push rcx
    call js_skip
    pop rcx
    sub rax, rcx
    lea rax, [rax+rax*2]
    lea r12, [r12+rax*2]
3:  inc rbx
    jmp 1b
4:  mov rax, r12
    pop r12
    pop rbx
    ret

# ---- the driver ----

# Answer a decision request.  rdi = the document ('{', zero-terminated, valid JSON),
# esi = 1 for the command decide (the answer goes to stdout, what is refused ends the
# program), 0 for the server.  Clobbers all caller-saved registers, as chat_complete.
sy_complete:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, SY_SIZE
    mov rbp, rsp
    mov [rbp+SY_DOC], rdi
    mov [rbp+SY_CLI], rsi
    xor eax, eax
    mov [rbp+SY_KEY], rax
    mov [rbp+SY_NQ], rax
    mov [rbp+SY_TIN], rax
    mov [rbp+SY_TC], rax
    call now_ms
    mov [rbp+SY_T0], rax
    call rq_ent
    bts qword ptr [rax+RQ_FLAG], RQB_SYS
    mov rax, [rip+content]
    mov [rbp+SY_OUT], rax
    mov rsi, [rbp+SY_DOC]           # "state" and "questions"
    lea rdi, [rip+sy_kstate]
    call js_get
    mov [rbp+SY_STATE], rax
    test rax, rax
    lea rsi, [rip+sy_m_need]
    jz .Lsy_fail
    mov rsi, [rbp+SY_DOC]
    lea rdi, [rip+sy_kqs]
    call js_get
    mov [rbp+SY_QS], rax
    test rax, rax
    lea rsi, [rip+sy_m_need]
    jz .Lsy_fail
    cmp byte ptr [rax], '{'
    jne .Lsy_fail
    mov rsi, rax
    call js_obj_first
    test rax, rax
    lea rsi, [rip+sy_m_need]
    jz .Lsy_fail
    mov rsi, [rbp+SY_DOC]           # what is not built is refused, not passed over
    lea rdi, [rip+sy_kreason]
    call js_get
    test rax, rax
    jz 2f
    cmp byte ptr [rax], 'n'
    je 2f
    mov rbx, rax
    mov rsi, rbx
    lea rdi, [rip+sy_voff]
    call js_is_str
    je 2f
    mov rsi, rbx
    lea rdi, [rip+sy_vempty]
    call js_is_str
    je 2f
    mov rsi, rbx
    lea rdi, [rip+sy_von]
    call js_is_str
    lea rsi, [rip+sy_m_reas]
    je .Lsy_fail
    mov rsi, rbx
    lea rdi, [rip+sy_vauto]
    call js_is_str
    lea rsi, [rip+sy_m_reas]
    je .Lsy_fail
    lea rsi, [rip+sy_m_reasv]
    jmp .Lsy_fail
2:  mov rsi, [rbp+SY_DOC]
    lea rdi, [rip+sy_kabst]
    call js_get
    test rax, rax
    jz 3f
    cmp byte ptr [rax], 'n'
    je 3f
    cmp byte ptr [rax], 'f'
    je 3f
    cmp byte ptr [rax], 't'
    lea rsi, [rip+sy_m_abst]
    je .Lsy_fail
    lea rsi, [rip+sy_m_abstv]
    jmp .Lsy_fail
3:  mov rsi, [rbp+SY_DOC]
    lea rdi, [rip+sy_kcover]
    call js_get
    test rax, rax
    jz 4f
    cmp byte ptr [rax], 'n'
    lea rsi, [rip+sy_m_cover]
    jne .Lsy_fail
4:  mov rsi, [rbp+SY_DOC]
    lea rdi, [rip+sy_kstream]
    call js_get
    test rax, rax
    jz 5f
    cmp byte ptr [rax], 't'
    lea rsi, [rip+sy_m_strm]
    je .Lsy_fail
5:  mov rsi, [rbp+SY_QS]            # every question, before the first is computed
    call js_obj_first
    xor r13d, r13d                  # bytes their answers need at the most
6:  mov rsi, rax
    call sy_opts
    test rax, rax
    mov rsi, rax
    jnz .Lsy_fail
    call sy_need
    add r13, rax
    mov rsi, [rbp+SY_Q]
    call js_obj_next
    test rax, rax
    jnz 6b
    mov qword ptr [rbp+SY_KEY], 0
    cmp r13, SY_ROOM
    lea rsi, [rip+sy_m_room]
    ja .Lsy_fail
    mov rsi, [rbp+SY_QS]            # and now one after the other
    call js_obj_first
7:  mov rsi, rax
    call sy_opts
    call rq_ent                     # what was read again is counted for every question
    btr qword ptr [rax+RQ_FLAG], RQB_COUNTED
    mov qword ptr [rbp+SY_ANS], 0
    mov rdi, [rbp+SY_DOC]
    call chat_complete
    cmp qword ptr [rbp+SY_ANS], 0
    je .Lsy_left
    call sy_answer
    test rax, rax
    mov rsi, rax
    jnz .Lsy_fail
    call sy_keep
    mov rsi, [rbp+SY_Q]
    call js_obj_next
    test rax, rax
    jnz 7b
    call rb_reset                   # the response
    lea rsi, [rip+sy_r1]
    call dnc_named                  # rb_cstr, with the name of the model
    mov rsi, [rip+content]
    mov rdx, [rbp+SY_OUT]
    sub rdx, rsi
    call rb_mem
    lea rsi, [rip+sy_r2]
    call rb_cstr
    mov rax, [rbp+SY_TIN]
    call rb_u64
    lea rsi, [rip+sy_r3]
    call rb_cstr
    mov rax, [rbp+SY_NQ]
    call rb_u64
    lea rsi, [rip+sy_r4]
    call rb_cstr
    mov rax, [rbp+SY_TC]
    call rb_u64
    lea rsi, [rip+sy_r5]
    call rb_cstr
    call now_ms
    sub rax, [rbp+SY_T0]
    call rb_u64
    lea rsi, [rip+sy_r6]
    call rb_cstr
    cmp qword ptr [rbp+SY_CLI], 0
    jne 8f
    lea rdi, [rip+st_200]
    call http_reply
    jmp .Lsy_out
8:  mov rsi, [rip+rbuf]
    mov rdx, [rip+rb_p]
    sub rdx, rsi
    call out_bytes
    mov al, 10
    call out_char
    call rb_reset
    jmp .Lsy_out
# chat_complete has answered the request itself (a prompt that is too long), or the
# client left, or the request gave way and comes again: nothing is left to do here.
.Lsy_left:
    cmp qword ptr [rbp+SY_CLI], 0
    je .Lsy_out
    mov rbx, [rip+dnc_why]
    lea rsi, [rip+sy_m_long]
    test rbx, rbx
    jz die
    call rb_reset
    lea rsi, [rip+sy_m_why]
    call rb_cstr
    mov rdi, [rip+rb_p]
1:  mov al, [rbx]                   # (it is written for JSON: each backslash there stands in front of what is meant)
    inc rbx
    cmp al, '\\'
    jne 2f
    mov al, [rbx]
    inc rbx
2:  mov [rdi], al
    inc rdi
    test al, al
    jnz 1b
    mov word ptr [rdi-1], 10        # a line feed, and the end
    mov rsi, [rip+rbuf]
    jmp die
# rsi = what is wrong, with the name of the question in work when there is one.
.Lsy_fail:
    mov rbx, rsi
    call rb_reset
    cmp qword ptr [rbp+SY_CLI], 0
    je 1f
    lea rsi, [rip+sy_e4]
    call rb_cstr
1:  lea rsi, [rip+sy_e0]
    call rb_cstr
    mov rsi, [rbp+SY_KEY]
    test rsi, rsi
    jz 2f
    lea rsi, [rip+sy_e1]
    call rb_cstr
    mov rsi, [rbp+SY_KEY]
    call str_end
    lea rdx, [rax-2]
    sub rdx, rsi                    # the name between its quotation marks, as it is written
    inc rsi
    call rb_mem
    lea rsi, [rip+sy_e2]
    call rb_cstr
2:  mov rsi, rbx
    call rb_cstr
    lea rsi, [rip+sy_e3]
    call rb_cstr
    cmp qword ptr [rbp+SY_CLI], 0
    jne 4f
    lea rdi, [rip+st_422]
    lea rax, [rip+sy_m_sym]
    cmp rbx, rax
    je 3f
    lea rax, [rip+sy_m_nan]
    cmp rbx, rax
    jne 31f
3:  lea rdi, [rip+st_500]
31: call http_reply
    jmp .Lsy_out
4:  lea rsi, [rip+sy_t5]
    call rb_cstr
    call out_flush
    call sy_err2
    mov eax, SYS_exit
    mov edi, 1
    syscall
.Lsy_out:
    add rsp, SY_SIZE
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# ---- the command ----

# In the usage of main.s, in the place of the load of its last piece: the line of this
# file's command, and -> rsi = that piece.  Clobbers rax, rcx, rdx, rdi, r11.
sy_usage:
    lea rsi, [rip+sy_u1]
    call err_cstr
    lea rsi, [rip+sy_u2]
    call err_cstr
    lea rsi, [rip+s_usage_tm]
    ret

# In the commands of main.s, in the place of the load of the last word it compares: rsi =
# the command, rbp = the arguments, rbx = their number.  inferasm decide <request file>
# <files...>: the answer of POST /v1/systemone to the document of the file, on stdout.
# Any other command: -> rsi = the command, rdi = the word that stood there.  Clobbers rax.
sy_cmd:
    lea rdi, [rip+sy_word]
    call str_eq
    jne 3f
    cmp rbx, 4
    jae 2f
3:  mov rsi, [rbp+8]                # inferasm template <file> <requests>: what a chat template writes
    lea rdi, [rip+sy_word4]         # (jj_command, zzzjwalk.s)
    call str_eq
    jne 4f
    cmp rbx, 4
    je jj_command
4:  mov rsi, [rbp+8]                # inferasm embed <text> <files...>: the command of the models
    lea rdi, [rip+sy_word2]         # for embeddings, which runs behind model_init (dn_check,
    call str_eq                     # zzdense.s) and does not come back from there
    jne 1f
    cmp rbx, 4
    jb 1f
    add rsp, 8
    mov r12d, 3
    call load_files
    call tok_init
    call model_init
    lea rsi, [rip+sy_m_embed]
    jmp die
1:  mov rsi, [rbp+8]
    lea rdi, [rip+s_toolcall]
    ret
2:  add rsp, 8
    mov r12d, 3
    call load_files
    call tok_init
    call model_init
    call model_localize
    call chat_init
    call gen_init
    xor eax, eax
    mov [rip+feed_hook], rax        # no client that could leave,
    mov [rip+req_dir], rax          # and no request to save
    mov rdi, [rbp+16]
    call read_text
    mov r12, rax
    mov rsi, rax
    call js_valid
    cmp eax, 1
    lea rsi, [rip+sy_m_file]
    jne die
    mov rsi, r12
    call js_ws
    mov rdi, rsi
    mov esi, 1
    call sy_complete
    jmp exit_ok
