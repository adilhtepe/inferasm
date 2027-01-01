# AArch64.  Written by tools/a64/port.py from src/zzsys.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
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

.equ SY_MAXOPT, 62                  // as many options as there are answer symbols
.equ SY_ROOM, 16 << 20              // BUF_BIG of chat.s: the size of the buffer `content`
.equ SY_SHORT, 4096                 // KEEP_SHORT of zpark.s: a kept sequence below this gives way first
.equ SY_CKPIN, 62                   // CK_PIN of gen.s: the bit of a checkpoint's age that says it is pinned
.equ SY_DOC, 0                      // the request document
.equ SY_CLI, 8                      // 1: the command decide, not the server
.equ SY_STATE, 16                   // its "state"
.equ SY_QS, 24                      // its "questions"
.equ SY_KEY, 32                     // the question in work: its name ('"'), 0 = none yet
.equ SY_Q, 40                       // its object
.equ SY_KIND, 48                    // 0 choice, 1 score, 2 noul
.equ SY_N, 56                       // its options
.equ SY_INS, 64                     // its "instructions", or 0
.equ SY_HASTHR, 72                  // 1: it has a threshold
.equ SY_THR, 80                     // the threshold (double)
.equ SY_TGT, 88                     // the option the threshold is for, -1 = none
.equ SY_ANS, 96                     // 1: its prompt was read (sy_stop)
.equ SY_CACHED, 104                 // tokens of its prompt that were not read again (sy_pin)
.equ SY_OUT, 112                    // where the next answer is written, in the buffer `content`
.equ SY_NQ, 120                     // questions answered
.equ SY_TIN, 128                    // tokens of their prompts
.equ SY_TC, 136                     // of them not read again
.equ SY_T0, 144                     // now_ms when the request began
.equ SY_MAX, 152                    // the largest logit of the options (double)
.equ SY_BEST, 160                   // the most likely option
.equ SY_CHO, 168                    // the chosen one
.equ SY_MARGIN, 176                 // what the threshold is compared with (double)
.equ SY_TMP, 184                    // 8 bytes for a token id or a number
.equ SY_F, 192                      // where the text of its prompt begins: the tokens before it are its fixed part
.equ SY_OPT, 200                    // the options
.equ SO_VAL, 0                      // its name: a JSON string, or 0 = its number
.equ SO_DESC, 8                     // its description: a JSON value, or 0
.equ SO_DTXT, 16                    // or a text of this file, or 0
.equ SO_TOK, 24                     // the token of its answer symbol
.equ SO_LOGIT, 32                   // its logit (double)
.equ SO_P, 40                       // its probability among the options
.equ SO_LP, 48                      // and the logarithm of that
.equ SO_SIZE, 56
.equ SY_SIZE, SY_OPT + SY_MAXOPT*SO_SIZE // 8 more than a multiple of 16: with the six
# registers sy_complete saves, chat_complete finds
# the stack as it finds it when sv_chat jumps to it

.section zcode,"ax",@progbits
sy_path:
    .asciz "POST /v1/systemone"
sy_path2:
    .asciz "POST /v1/embeddings"
sy_word:
    .asciz "decide"
sy_word2:
    .asciz "embed"
sy_word4:
    .asciz "template"
sy_arr:
    .asciz "["
sy_syms:
    .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
sy_kstate:
    .asciz "state"
sy_kqs:
    .asciz "questions"
sy_kreason:
    .asciz "reasoning"
sy_kabst:
    .asciz "abstain"
sy_kcover:
    .asciz "coverage"
sy_kstream:
    .asciz "stream"
sy_ktype:
    .asciz "type"
sy_kins:
    .asciz "instructions"
sy_kcrit:
    .asciz "criteria"
sy_kthr:
    .asciz "threshold"
sy_ktgt:
    .asciz "target"
sy_vchoice:
    .asciz "choice"
sy_vscore:
    .asciz "score"
sy_vnoul:
    .asciz "noul"
sy_voff:
    .asciz "off"
sy_von:
    .asciz "on"
sy_vauto:
    .asciz "auto"
sy_vempty:
    .asciz ""
sy_yes1:
    .asciz "yes"
sy_yes2:
    .asciz "true"
sy_yes3:
    .asciz "1"
sy_no1:
    .asciz "no"
sy_no2:
    .asciz "false"
sy_no3:
    .asciz "0"
sy_jno:
    .asciz "\"no\""
sy_jyes:
    .asciz "\"yes\""
# The prompt.
sy_t0:
    .asciz "system\n"
sy_t1:
    .ascii "You decide a question about a text. The user gives the text. "
    .ascii "Answer with the symbol of the option that fits, one character, and with "
    .asciz "nothing else.\n\nQuestion: "
sy_t2:
    .asciz "\nOptions:\n"
sy_t3:
    .asciz " = "
sy_t4:
    .asciz ": "
sy_t5:
    .asciz "\n"
sy_t6:
    .asciz "user\n"
sy_t7:
    .asciz "assistant\n"
sy_t8:
    .asciz "\n\n"
sy_dno:
    .asciz "The answer is no."
sy_dyes:
    .asciz "The answer is yes."
# The answer.
sy_r1:
    .asciz "{\"model\":\"qwen4-35b-a3b\",\"answers\":{"
sy_r2:
    .asciz "},\"usage\":{\"input_tokens\":"
sy_r3:
    .asciz ",\"output_tokens\":"
sy_r4:
    .asciz ",\"cached_tokens\":"
sy_r5:
    .asciz "},\"timing_ms\":"
sy_r6:
    .asciz "}"
sy_a1:
    .asciz ":{\"type\":\"choice\",\"choice\":"
sy_a2:
    .asciz ":{\"type\":\"score\",\"score\":"
sy_a3:
    .asciz ":{\"type\":\"noul\",\"noul\":"
sy_a4:
    .asciz ",\"probabilities\":{"
sy_a5:
    .asciz ",\"confidence\":"
sy_a6:
    .asciz ",\"logits\":{"
sy_a7:
    .asciz ",\"logprobs\":{"
sy_a8:
    .asciz ",\"chosen\":"
sy_a9:
    .asciz ",\"target\":"
sy_a10:
    .asciz ",\"threshold\":"
sy_a11:
    .asciz ",\"margin\":"
sy_a12:
    .asciz ",\"legend\":{"
sy_a13:
    .asciz "null"
# What is refused.
sy_e0:
    .asciz "{\"detail\":\""
sy_e1:
    .asciz "question \\\""
sy_e2:
    .asciz "\\\": "
sy_e3:
    .asciz "\"}"
sy_e4:
    .asciz "inferasm: decide: "
st_422:
    .asciz "422 Unprocessable Content"
st_500:
    .asciz "500 Internal Server Error"
st_501:
    .asciz "501 Not Implemented"
sy_j501:
    .asciz "{\"error\":{\"message\":\"the model this server has loaded gives no embeddings; a server that is started with an embedding model does\",\"type\":\"invalid_request_error\"}}"
sy_m_need:
    .asciz "the request needs \\\"state\\\" and a non-empty object \\\"questions\\\""
sy_m_reas:
    .asciz "reasoning \\\"on\\\" and \\\"auto\\\" are not built: the answer is read off without generating text"
sy_m_reasv:
    .asciz "reasoning must be \\\"off\\\", \\\"on\\\" or \\\"auto\\\""
sy_m_abst:
    .asciz "abstain is not built"
sy_m_abstv:
    .asciz "abstain must be true or false"
sy_m_cover:
    .asciz "coverage is not built: the probabilities are not calibrated"
sy_m_strm:
    .asciz "a decision is not streamed"
sy_m_qobj:
    .asciz "it must be an object"
sy_m_type:
    .asciz "its type must be \\\"choice\\\", \\\"score\\\" or \\\"noul\\\""
sy_m_cho:
    .asciz "the criteria of a choice must be a non-empty object"
sy_m_sco:
    .asciz "the criteria of a score must list at least two levels"
sy_m_many:
    .asciz "it has more than 62 options"
sy_m_thr:
    .asciz "threshold must be a number from -1000000 to 1000000"
sy_m_tgt:
    .asciz "target must be one of the options of criteria, written as it is there"
sy_m_thrc:
    .asciz "a choice takes threshold and target together, and needs two options for them"
sy_m_thrs:
    .asciz "a score takes no threshold and no target"
sy_m_thrn:
    .asciz "a noul takes no target: its threshold is for the logit of yes less that of no"
sy_m_room:
    .asciz "the answers do not fit in 16 MiB"
sy_m_sym:
    .asciz "the tokenizer of the model has no token of its own for every answer symbol"
sy_m_nan:
    .asciz "the logit of an option is not a number"
sy_m_file:
    .asciz "inferasm: decide: the file is not one JSON object\n"
sy_m_embed:
    .asciz "inferasm: embed: the model of these files gives no embeddings: the command is for a model trained for them (docs/usage.md, Embeddings)\n"
sy_m_long:
    .asciz "inferasm: decide: the prompt of a question is too long\n"
sy_m_why:
    .asciz "inferasm: decide: "
sy_u1:
    .asciz "       inferasm decide <request file> <model.gguf> [<second split file>]\n"
sy_u2:
    .ascii "       inferasm embed <text> <embedding model.gguf>\n"
    .asciz "       inferasm template <chat template> <file of requests>\n"
sy_c1:
    .asciz "inferasm: decide: question "
sy_c2:
    .asciz ": the symbols are the tokens "
sy_c3:
    .asciz " behind the "
sy_c4:
    .asciz " tokens "
.balign 8
sy_1e6:
    .double 1000000.0
sy_one:
    .double 1.0
sy_most:
    .double 9.0e18

.globl sy_ask, sy_about, sy_begun, sy_complete, sy_m_file // zzchat.s
.globl sy_route, sy_valid, sy_enter, sy_msgs, sy_render, sy_pin, ck_pin0, sy_stop, sy_cmd, sy_usage, sy_lost, sy_lost2
# What the command alone uses: a program without main.s and the model (tests/serve_stub.s)
# links this file too, and has no command.
.weak load_files, read_text, s_toolcall, tok_init, model_init, model_localize, s_usage_tm, err_cstr

# ---- where the other files come in ----

# In handle (http.s), in the place of the load of the last path it compares: rsi = the
# request.  -> rdi = the path of this file when the request has it, so that the compare
# that follows finds a chat request; else the path that stood there.  Clobbers rax, rcx.
.balign 4
sy_route:
    PUSH x30
    LA rdi, sy_path
    bl route_is
    b.eq 1f
    LA rdi, h_post_chat2
1:  POP x30
    ret

# In sv_known2 (zserve.s), in the place of its call of js_valid: rbp = the entry of a
# request in the queue, rsi = its document.  A decision is no stream, whatever its
# document says: -> eax = 0, and nothing is sent to it while it waits.  Else js_valid.
# Clobbers rcx, rdx, rsi, rdi, r8, r9.
sy_valid:
    PUSH x30
    PUSH rsi
    ldr rsi, [rbp]
    LA rdi, sy_path
    bl route_is
    POP rsi
    b.eq 199f                       // js_valid, and more for another model (zzchat.s)
    POP x30
    b dnc_valid
199:
    mov eax, #0
    POP x30
    ret

# In sv_chat (zserve.s), where it jumped to chat_complete: rdi = the document.
# Clobbers all caller-saved registers.
sy_enter:
    PUSH x30
    PUSH rdi
    adrp t0, req
    ldr rsi, [t0, :lo12:req]
    LA rdi, sy_path
    bl route_is
    POP rdi
    b.eq 199f
    POP x30
    b chat_complete
199:
    mov esi, #0
    b .Lsy_complete_in

# In handle (http.s), where it answers a request for a route it has not, in the place of
# the load of that answer and of its status: a request for embeddings is told that this
# server's model gives none (a server of an embedding model has the route: zzdense.s).
# sy_lost: -> rsi = the answer.  sy_lost2: -> rdi = the status.  Clobber rax, rcx.
sy_lost:
    PUSH x30
    adrp t0, req
    ldr rsi, [t0, :lo12:req]
    LA rdi, sy_path2
    bl route_is
    LA rsi, j_404
    b.ne 1f
    LA rsi, sy_j501
1:  POP x30
    ret
# -> rdi = the status.  Clobbers rax, rcx, rsi.
sy_lost2:
    PUSH x30
    adrp t0, req
    ldr rsi, [t0, :lo12:req]
    LA rdi, sy_path2
    bl route_is
    LA rdi, st_404
    b.ne 1f
    LA rdi, st_501
1:  POP x30
    ret

# ZF clear when the request that runs is a decision.  Clobbers rax, rcx.
.globl sy_is                        // zzwith.s, zzchat.s
.globl so_num, sy_ln                // zzlogp.s
.globl sy_exp                       // tests/serve_stub.s
sy_is:
    PUSH x30
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]
    tst t0, #(1 << RQB_SYS)
    POP x30
    ret

# In chat_complete, in the place of its call of js_get for "messages": a decision has
# none and needs none.  -> rax = an array, or what js_get finds (sb_msgs: behind the schema of the answer).
# Clobbers rcx, rdx, rsi, r8, r9, r10, r11.
sy_msgs:
    PUSH x30
    adrp t0, sb_on                  // an answer's own schema (zzzschema.s)
    str xzr, [t0, :lo12:sb_on]
    PUSH rsi
    PUSH rdi
    bl sy_is
    POP rdi
    POP rsi
    b.ne 199f
    POP x30
    b sb_msgs
199:
    LA rax, sy_arr
    POP x30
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
    PUSH x30
    adrp t0, pe_pos
    str xzr, [t0, :lo12:pe_pos]
    bl sy_is
    b.eq 9f
    str rbx, [rbp, #SY_CACHED]
    adrp t0, n_shared               // (the line on stderr: of the question, not of the first)
    str rbx, [t0, :lo12:n_shared]
    mov r12d, #0
    str r12, [rbp, #SY_F]
    adrp t0, ids
    ldr rsi, [t0, :lo12:ids]
    adrp t0, n_ids
    ldr rcx, [t0, :lo12:n_ids]
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    mov edx, #1
1:  cmp rdx, rcx
    b.hs 9f
    ldr t0w, [rsi, rdx, lsl #2]
    cmp t0w, eax
    b.eq 2f
    add rdx, rdx, #1
    b 1b
2:  str rdx, [rbp, #SY_F]
    cmp rbx, rdx
    b.hi 9f
    mov r12, rdx
9:  POP x30
    ret

# From chat_complete, in the place of ck_pin (gen.s): a slot that gen_reset or gen_rewind has
# emptied keeps the pin bit of the checkpoint it held, and ck_pin reads it as a pin one token
# before the start: near enough to serve, so that it pins nothing below PIN_NEAR tokens.  The
# bits of the empty slots go first here.  Clobbers rax, rcx, rdx, rsi, rdi.
ck_pin0:
    LA rsi, ck_pos
    LA rdx, ck_age
    mov ecx, #0
5:  ldr t0, [rsi, rcx, lsl #3]
    cmn t0, #1
    b.ne 6f
    ldr t0, [rdx, rcx, lsl #3]
    and t0, t0, #0xbfffffffffffffff
    str t0, [rdx, rcx, lsl #3]
6:  add ecx, ecx, #1
    cmp ecx, #16
    b.lo 5b
    b ck_pin

# In dnc_prompt (zzchat.s), what sy_pin does for the big model: rbx = the tokens the prompt goes
# on from.  For a decision they are noted, and where its text begins: at the second of the
# three marks that begin a turn (edx = 2), at the only one, where the system text has none
# (edx = 1), or at pl_at (edx = 0).  -> rcx = that place, or -1.  Clobbers rax, rdx, rsi.
sy_begun:
    PUSH x30
    bl sy_is
    mov rcx, #-1
    b.eq 2f
    str rbx, [rbp, #SY_CACHED]
    adrp t0, n_shared               // (as in sy_pin)
    str rbx, [t0, :lo12:n_shared]
    cbnz edx, 3f
    adrp t0, pl_at
    ldr rcx, [t0, :lo12:pl_at]
    b 1f
3:  adrp t0, ids
    ldr rsi, [t0, :lo12:ids]
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    adrp t1, pl_fused               // the token before every text is no turn, whichever it is, unless the first turn
    ldr t0, [t1, :lo12:pl_fused]
    cbnz t0, 0f                     // begins with the same one
    adrp t1, dnc_bos
    ldr t0, [t1, :lo12:dnc_bos]
    cmn t0, #1
    b.eq 0f
    mov ecx, #0
0:  add rcx, rcx, #1
    ldr t0w, [rsi, rcx, lsl #2]
    cmp t0w, eax
    b.ne 0b
    subs edx, edx, #1
    b.ne 0b
1:  str rcx, [rbp, #SY_F]
2:  POP x30
    ret

# After the answer to a question: the sequence goes back to where the text began, and
# that beginning is kept among the kept sequences, so that the next request with this
# question finds it whichever fiber takes it and whatever was asked in between
# (park_switch, gen.s), and reads the text alone.  No conversation gives way for it:
# - it is kept only when a place is free or holds a sequence below SY_SHORT tokens, the
# kind that gives way first anyway (park_keep takes such a place);
# - and only when the memory of all places has room for it as they are (park_room would
# else take the room from the oldest long one);
# - a beginning of SY_SHORT tokens or more is not kept here at all: it stays the sequence
# of the fiber, and is to the server what a conversation of that length is.
# Where it is not kept, a beginning below PARK_MIN tokens stays the sequence of this fiber
# as long as that lasts; a longer one would be kept when the next prompt comes, in the
# place of a conversation, and is dropped.  Not kept a second time when another fiber
# has asked the same question meanwhile.  The command has no next request.
# A model of zzchat.s has places of its own kind: dnc_keep.
# Clobbers all caller-saved registers.
sy_keep:
    PUSH x30
    ldr rcx, [rbp, #SY_F]
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, 199f
    POP x30
    b dnc_keep
199:
    ldr t0, [rbp, #SY_CLI]
    cbnz t0, 9f
    ldr rdi, [rbp, #SY_F]
    cbz rdi, 9f
    bl gen_rewind
    cbz rax, 9f
    cmp rax, #4096
    b.hs 9f
    mov ecx, #0
    mov r8d, #0                     // 1: there is such a place
    mov r11d, #0                    // tokens whose caches the places hold memory for
1:  LA rsi, park_hw
    ldr t0, [rsi, rcx, lsl #3]
    add r11, r11, t0
    LA rsi, park_n
    ldr rdx, [rsi, rcx, lsl #3]
    cmp rdx, #4096
    b.hs 3f
    mov r8d, #1
    cmp rdx, rax
    b.ne 3f
    LA rsi, park_mem
    ldr rsi, [rsi, rcx, lsl #3]     // its tokens
    LA rdi, seq
    mov r9d, #0
2:  cmp r9, rax
    b.hs 8f                         // this very sequence is kept
    ldr r10d, [rsi, r9, lsl #2]
    ldr t0w, [rdi, r9, lsl #2]
    cmp r10d, t0w
    b.ne 3f
    add r9, r9, #1
    b 2b
3:  add ecx, ecx, #1
    adrp t1, n_park
    ldr t0, [t1, :lo12:n_park]
    cmp rcx, t0
    b.lo 1b
    cbz r8d, 4f
    LA rsi, park_hw
    ldr t0, [rsi, #(N_PARK*8)]      // (the spare place)
    add r11, r11, t0
    add r11, r11, rax
    PUSH rax
    PUSH r13
    bl park_limit                   // r13 = what they may hold
    cmp r11, r13
    POP r13
    POP rax
    b.hi 4f
    bl run_seen
    bl park_keep
8:  POP x30
    b gen_reset
4:  cmp rax, #256
    b.hs 8b
9:  POP x30
    ret

# In chat_complete, in the place of its call of now_ms behind the prompt: a decision is
# at its end here.  Its line on stderr, and chat_complete is left the way it ends itself.
# The driver finds the logits in pe_logits.  For another request -> rax as now_ms.
# Clobbers rcx, rdx, rsi, rdi, r11.
sy_stop:
    PUSH x30
    bl sy_is
    b.ne 199f
    POP x30
    b now_ms
199:
    bl now_ms
    adrp t0, t_prompt
    str rax, [t0, :lo12:t_prompt]
    mov t0, #1
    str t0, [rbp, #SY_ANS]
    adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    ldr t0, [rbp, #SY_TIN]
    add t0, t0, rax
    str t0, [rbp, #SY_TIN]
    ldr rax, [rbp, #SY_CACHED]
    ldr t0, [rbp, #SY_TC]
    add t0, t0, rax
    str t0, [rbp, #SY_TC]
    ldr t0, [rbp, #SY_CLI]
    cbnz t0, 1f
    bl log_request
    b 2f
1:  bl sy_show
2:  add sp, sp, #16
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The command decide, for every question, on stderr: the tokens of the answer symbols and
# the tokens of the prompt, which `fwd` computes the same logits for.
sy_show:
    PUSH x30
    PUSH rbx
    bl rb_reset
    LA rsi, sy_c1
    bl rb_cstr
    ldr rsi, [rbp, #SY_KEY]
    bl str_end
    mov rdx, rax
    sub rdx, rdx, rsi
    bl rb_mem
    LA rsi, sy_c2
    bl rb_cstr
    mov ebx, #0
1:  ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.hs 3f
    cbz rbx, 2f
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    mov t0w, #','
    strb t0w, [rdi]
    adrp t1, rb_p
    ldr t0, [t1, :lo12:rb_p]
    add t0, t0, #1
    adrp t2, rb_p
    str t0, [t2, :lo12:rb_p]
2:  mov t0, #SO_SIZE
    mul rax, rbx, t0
    add t0, rbp, rax
    ldr rax, [t0, #(SY_OPT+SO_TOK)]
    bl sp_answer
    bl rb_u64
    add rbx, rbx, #1
    b 1b
3:  LA rsi, sy_c3
    bl rb_cstr
    adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    bl rb_u64
    LA rsi, sy_c4
    bl rb_cstr
    mov ebx, #0
4:  adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    cmp rbx, t0
    b.hs 6f
    cbz rbx, 5f
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    mov t0w, #','
    strb t0w, [rdi]
    adrp t1, rb_p
    ldr t0, [t1, :lo12:rb_p]
    add t0, t0, #1
    adrp t2, rb_p
    str t0, [t2, :lo12:rb_p]
5:  adrp t0, ids
    ldr rax, [t0, :lo12:ids]
    ldr eax, [rax, rbx, lsl #2]
    bl rb_u64
    add rbx, rbx, #1
    b 4b
6:  LA rsi, sy_t5
    bl rb_cstr
    bl sy_err2
    POP rbx
    POP x30
    ret

# The response buffer to stderr; it is empty afterwards.
sy_err2:
    mov eax, #SYS_write
    mov edi, #2
    adrp t0, rbuf
    ldr rsi, [t0, :lo12:rbuf]
    adrp t0, rb_p
    ldr rdx, [t0, :lo12:rb_p]
    sub rdx, rdx, rsi
    SYSCALL SYS_write
    b rb_reset

# ---- the prompt ----

# A value of the request (rsi, or 0) as text behind the prompt: the text of a string,
# nothing for null and for a value that is not there, anything else as JSON.  No byte 0xff
# comes of it, which in the rendered prompt announces a control token: js_str and js_copy
# leave it out (T-STUB).
sy_text:
    cbz rsi, 1f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq pb_str
    ldrb t0w, [rsi]
    cmp t0w, #'n'
    b.ne pb_json
1:  ret

# In chat_complete, in the place of its call of render_prompt: the prompt of the question
# in work, for a decision.  -> r15 = its end, as render_prompt.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
sy_render:
    PUSH x30
    adrp t1, dnc_on                 // a model of another architecture: its whole way to the
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, 199f                    // answer is in zzchat.s
    POP x30
    b dnc_prompt
199:
    bl sy_is
    b.ne 199f
    POP x30
    b render_prompt
199:
    PUSH rbx
    PUSH r12
    mov eax, #0
    adrp t0, lang_start             // (lang_prime, force_tool: nothing to do)
    str rax, [t0, :lo12:lang_start]
    adrp t0, pb_over
    str rax, [t0, :lo12:pb_over]
    adrp t0, tc_force
    str rax, [t0, :lo12:tc_force]
    adrp t0, pbuf
    ldr r15, [t0, :lo12:pbuf]
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    LA rsi, sy_t0
    bl pb_cstr
    bl sy_ask
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    LA rsi, sy_t5
    bl pb_cstr
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    LA rsi, sy_t6
    bl pb_cstr
    bl sy_about
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    LA rsi, sy_t5
    bl pb_cstr
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    LA rsi, sy_t7
    bl pb_cstr
    adrp t0, id_think               // no reasoning, as the template ends a prompt
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    bl pb_special
    LA rsi, sy_t8
    bl pb_cstr
    POP r12
    POP rbx
    POP x30
    ret

# The text of the system turn: what is asked, and the options.  Behind the prompt at r15,
# which grows.  Clobbers all caller-saved registers.
sy_ask:
    PUSH x30
    PUSH rbx
    PUSH r12
    LA rsi, sy_t1
    bl pb_cstr
    ldr rsi, [rbp, #SY_INS]
    bl sy_text
    LA rsi, sy_t2
    bl pb_cstr
    mov ebx, #0
1:  ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.hs 6f
    bl pb_guard
    LA rax, sy_syms
    ldrb t0w, [rax, rbx]
    bfi rax, t0, #0, #8
    strb eax, [r15]
    add r15, r15, #1
    LA rsi, sy_t3
    bl pb_cstr
    mov t0, #SO_SIZE
    mul r12, rbx, t0
    add r12, rbp, r12
    add r12, r12, #SY_OPT
    ldr rsi, [r12]
    cbz rsi, 2f
    bl pb_str
    b 3f
2:  mov rax, rbx
    mov rdi, r15
    bl fmt_u64
    mov r15, rdi
3:  ldr rsi, [r12, #SO_DESC]        // ": " and the description, where there is one
    cbz rsi, 4f
    ldrb t0w, [rsi]
    cmp t0w, #'n'
    b.eq 5f
    ldrh t0w, [rsi]                 // an empty string
    mov t1w, #0x2222
    cmp t0w, t1w
    b.eq 5f
    LA rsi, sy_t4
    bl pb_cstr
    ldr rsi, [r12, #SO_DESC]
    bl sy_text
    b 5f
4:  ldr t0, [r12, #SO_DTXT]
    cbz t0, 5f
    LA rsi, sy_t4
    bl pb_cstr
    ldr rsi, [r12, #SO_DTXT]
    bl pb_cstr
5:  LA rsi, sy_t5
    bl pb_cstr
    add rbx, rbx, #1
    b 1b
6:  POP r12
    POP rbx
    POP x30
    ret

# The text of the user turn: a string as it is, anything else as JSON, behind the prompt at r15,
# which grows.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
sy_about:
    ldr rsi, [rbp, #SY_STATE]
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq pb_str
    b pb_json

# ---- a question ----

# ZF set when the JSON strings rsi and rdi are written alike.  Clobbers rax, rsi, rdi.
sy_same:
    add rsi, rsi, #1
    add rdi, rdi, #1
1:  ldrb eax, [rsi]
    ldrb t0w, [rdi]
    cmp eax, t0w
    b.ne 9f
    add rsi, rsi, #1
    add rdi, rdi, #1
    cmp eax, #'"'
    b.eq 9f
    cmp eax, #'\\'
    b.ne 1b
    ldrb eax, [rsi]
    ldrb t0w, [rdi]
    cmp eax, t0w
    b.ne 9f
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 1b
9:  ret

# ZF set when the JSON string rsi is the word rdi (small letters and digits), in any
# letter case; -> rdi = in that word, where they part, or at its end (sy_word3 goes on from there).  Clobbers rax, rcx, rsi.
sy_word_is:
    add rsi, rsi, #1
1:  ldrb t0w, [rdi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 2f
    ldrb t0w, [rsi]
    bfi rcx, t0, #0, #8
    orr t0w, ecx, #0x20
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    uxtb t1w, eax
    cmp t0w, t1w
    b.ne 9f
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 1b
2:  ldrb t0w, [rsi]
    cmp t0w, #'"'
9:  ret

# ZF set when the JSON string rsi is one of the three words from rdi on (each
# zero-terminated, one behind the other).  Clobbers rax, rcx, rdx, rdi, r8.
sy_word3:
    PUSH x30
    mov r8, rsi
    mov edx, #3
1:  mov rsi, r8
    bl sy_word_is
    b.eq 9f
2:  ldrb t0w, [rdi]                 // to the next word
    cmp t0w, #0
    add rdi, rdi, #1
    b.ne 2b
    subs edx, edx, #1
    b.ne 1b
    cmp sp, #0                      // ZF clear
9:  mov rsi, r8
    POP x30
    ret

# Read the question whose name is at rsi: its kind, its options with the tokens of their
# answer symbols, its threshold.  -> rax = 0, or the text of what is wrong with it.
# Clobbers all caller-saved registers.
sy_opts:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    str rsi, [rbp, #SY_KEY]
    bl js_obj_val
    str rax, [rbp, #SY_Q]
    LA r14, sy_m_qobj
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne .Lso_bad
    mov rsi, rax
    LA rdi, sy_ktype
    bl js_get
    LA r14, sy_m_type
    cbz rax, .Lso_bad
    mov rbx, rax
    mov r13d, #0                    // the kind
    mov rsi, rbx
    LA rdi, sy_vchoice
    bl js_is_str
    b.eq 1f
    add r13d, r13d, #1
    mov rsi, rbx
    LA rdi, sy_vscore
    bl js_is_str
    b.eq 1f
    add r13d, r13d, #1
    mov rsi, rbx
    LA rdi, sy_vnoul
    bl js_is_str
    b.ne .Lso_bad
1:  str r13, [rbp, #SY_KIND]
    ldr rsi, [rbp, #SY_Q]
    LA rdi, sy_kins
    bl js_get
    str rax, [rbp, #SY_INS]
    ldr rsi, [rbp, #SY_Q]
    LA rdi, sy_kcrit
    bl js_get
    mov r12, rax                    // the criteria, or 0
    mov r13d, #0                    // options so far
    ldr t0, [rbp, #SY_KIND]
    cmp t0, #1
    b.eq .Lso_score
    b.hi .Lso_noul
    LA r14, sy_m_cho                // a choice: the members of an object
    cbz r12, .Lso_bad
    ldrb t0w, [r12]
    cmp t0w, #'{'
    b.ne .Lso_bad
.Lso_members:
    mov rsi, r12
    bl js_obj_first
    cbz rax, .Lso_counted
2:  cmp r13, #SY_MAXOPT
    b.hs .Lso_many
    mov t0, #SO_SIZE
    mul rcx, r13, t0
    add rbx, rbp, rcx
    add rbx, rbx, #SY_OPT
    str rax, [rbx]
    str xzr, [rbx, #SO_DTXT]
    mov rsi, rax
    bl js_obj_val
    str rax, [rbx, #SO_DESC]
    add r13, r13, #1
    mov rsi, rax
    bl js_obj_next
    cbnz rax, 2b
    b .Lso_counted
.Lso_score:
                                    // a score: the elements of an array, numbered from 0,
    LA r14, sy_m_sco                // or the members of an object
    cbz r12, .Lso_bad
    ldrb t0w, [r12]
    cmp t0w, #'{'
    b.eq .Lso_members
    ldrb t0w, [r12]
    cmp t0w, #'['
    b.ne .Lso_bad
    mov rsi, r12
    bl js_first
3:  cbz rax, .Lso_counted
    cmp r13, #SY_MAXOPT
    b.hs .Lso_many
    mov t0, #SO_SIZE
    mul rcx, r13, t0
    add rbx, rbp, rcx
    add rbx, rbx, #SY_OPT
    str xzr, [rbx]
    str xzr, [rbx, #SO_DTXT]
    str rax, [rbx, #SO_DESC]
    add r13, r13, #1
    mov rsi, rax
    bl js_next
    b 3b
.Lso_noul:
                                    // a noul: no, then yes; an object of criteria may
    add rbx, rbp, #SY_OPT           // describe them
    LA rax, sy_jno
    str rax, [rbx]
    LA rax, sy_jyes
    str rax, [rbx, #(SO_SIZE+SO_VAL)]
    LA rax, sy_dno
    str rax, [rbx, #SO_DTXT]
    LA rax, sy_dyes
    str rax, [rbx, #(SO_SIZE+SO_DTXT)]
    mov eax, #0
    str rax, [rbx, #SO_DESC]
    str rax, [rbx, #(SO_SIZE+SO_DESC)]
    mov r13d, #2
    cbz r12, .Lso_counted
    ldrb t0w, [r12]
    cmp t0w, #'{'
    b.ne .Lso_counted
    mov rsi, r12
    bl js_obj_first
4:  cbz rax, .Lso_counted
    mov r12, rax                    // a key
    mov rsi, rax
    bl js_obj_val
    mov r14, rax                    // its value
    mov rsi, r12
    LA rdi, sy_no1
    bl sy_word3
    b.ne 5f
    ldr t0, [rbx, #SO_DESC]         // the first of its kind counts
    cbnz t0, 6f
    str r14, [rbx, #SO_DESC]
    str xzr, [rbx, #SO_DTXT]
    b 6f
5:  mov rsi, r12
    LA rdi, sy_yes1
    bl sy_word3
    b.ne 6f
    ldr t0, [rbx, #(SO_SIZE+SO_DESC)]
    cbnz t0, 6f
    str r14, [rbx, #(SO_SIZE+SO_DESC)]
    str xzr, [rbx, #(SO_SIZE+SO_DTXT)]
6:  mov rsi, r14
    bl js_obj_next
    b 4b
.Lso_many:
    LA r14, sy_m_many
    b .Lso_bad
.Lso_counted:
    str r13, [rbp, #SY_N]
    ldr t0, [rbp, #SY_KIND]
    cmp t0, #1
    b.hi 7f
    b.lo 61f
    LA r14, sy_m_sco
    cmp r13, #2
    b.lo .Lso_bad
    b 7f
61: LA r14, sy_m_cho
    cbz r13, .Lso_bad
7:  mov ebx, #0                     // the token of every answer symbol: one each, all different
    LA r14, sy_m_sym
8:  ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.hs 10f
    LA rsi, sy_syms
    add rsi, rsi, rbx
    mov edx, #1
    add rdi, rbp, #SY_TMP
    mov ecx, #2
    bl tok_on
    cmp rax, #1
    b.ne .Lso_bad
    ldr eax, [rbp, #SY_TMP]
    mov ecx, #0
9:  cmp rcx, rbx
    b.hs 91f
    mov t0, #SO_SIZE
    mul rdx, rcx, t0
    add t1, rbp, rdx
    ldr t0, [t1, #(SY_OPT+SO_TOK)]
    cmp t0, rax
    b.eq .Lso_bad
    add rcx, rcx, #1
    b 9b
91: mov t0, #SO_SIZE
    mul rdx, rbx, t0
    add t0, rbp, rdx
    str rax, [t0, #(SY_OPT+SO_TOK)]
    add rbx, rbx, #1
    b 8b
10: str xzr, [rbp, #SY_HASTHR]      // the threshold
    ldr rsi, [rbp, #SY_Q]
    LA rdi, sy_kthr
    bl js_get
    cbz rax, 12f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 12f
    LA r14, sy_m_thr
    ldrb t0w, [rax]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #'-'
    b.eq 11f
    sub t0w, ecx, #'0'
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #9
    b.hi .Lso_bad
11: mov rsi, rax
    bl js_num
    str d0, [rbp, #SY_THR]
    adrp t0, sy_abs
    ldr q31, [t0, :lo12:sy_abs]
    and v1.16b, v0.16b, v31.16b
    LA t0, sy_1e6
    ldr d31, [t0]
    fcmp d1, d31
    b.gt .Lso_bad
    b.vs .Lso_bad
    mov t0, #1
    str t0, [rbp, #SY_HASTHR]
12: mov t0, #-1                     // the option it is for
    str t0, [rbp, #SY_TGT]
    ldr rsi, [rbp, #SY_Q]
    LA rdi, sy_ktgt
    bl js_get
    cbz rax, 15f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 15f
    LA r14, sy_m_tgt
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne .Lso_bad
    mov r12, rax
    mov ebx, #0
13: ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.hs .Lso_bad
    mov t0, #SO_SIZE
    mul rdx, rbx, t0
    add t0, rbp, rdx
    ldr rdi, [t0, #(SY_OPT+SO_VAL)]
    cbz rdi, 14f
    mov rsi, r12
    bl sy_same
    b.eq 141f
14: add rbx, rbx, #1
    b 13b
141:
    str rbx, [rbp, #SY_TGT]
15: ldr rax, [rbp, #SY_KIND]        // which kind takes what
    cmp rax, #1
    b.eq 17f
    b.hi 16f
    LA r14, sy_m_thrc               // a choice: both or none, and something to compare with
    ldr rcx, [rbp, #SY_TGT]
    adds rcx, rcx, #1
    cset ecx, ne
    ldr t0, [rbp, #SY_HASTHR]
    cmp rcx, t0
    b.ne .Lso_bad
    cbz rcx, 18f
    ldr t0, [rbp, #SY_N]
    cmp t0, #2
    b.lo .Lso_bad
    b 18f
16: LA r14, sy_m_thrn               // a noul: its threshold is for yes
    ldr t0, [rbp, #SY_TGT]
    cmn t0, #1
    b.ne .Lso_bad
    b 18f
17: LA r14, sy_m_thrs               // a score: neither
    ldr t0, [rbp, #SY_TGT]
    cmn t0, #1
    b.ne .Lso_bad
    ldr t0, [rbp, #SY_HASTHR]
    cbnz t0, .Lso_bad
18: mov r14d, #0
.Lso_bad:
    mov rax, r14
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

.balign 16
sy_abs:
    .quad 0x7fffffffffffffff, 0x7fffffffffffffff

# ---- numbers ----

# xmm0 -> e to the power of it.  Of the general registers it clobbers rax.
.balign 4
sy_exp:
    // n = x / log 2 to the nearest, r = x - n log 2, the series of exp r with 18 terms,
    // 2^n in two factors (n may be far below)
.pushsection .rodata
.balign 8
sy_iln2: .double 1.4426950408889634074
sy_ln2h: .quad 0x3fe62e42fee00000   // log 2 in two parts, the first with zeros at its end
sy_ln2l: .quad 0x3dea39ef35793c76
sy_far:  .double 2200.0
.popsection
    LA t0, sy_iln2
    ldp d24, d25, [t0]
    ldp d26, d27, [t0, #16]
    fmul d28, d0, d24
    frintn d28, d28
    fneg d29, d27
    fminnm d28, d28, d27
    fmaxnm d28, d28, d29
    fmul d29, d28, d25
    fsub d30, d0, d29
    fmul d29, d28, d26
    fsub d30, d30, d29              // r
    fmov d31, #1.0
    fmov d29, #1.0
    mov t1, #17
1:  scvtf d27, t1
    fmul d29, d29, d30
    fdiv d29, d29, d27
    fadd d29, d31, d29              // 1 + r / k (..)
    subs t1, t1, #1
    b.ne 1b
    fcvtzs t1, d28
    asr t2, t1, #1
    sub t1, t1, t2
    mov t3, #0x3ff
    add t1, t1, t3
    add t2, t2, t3
    cmp t2, #1                      // (n is at least -2200: two factors reach to -2044)
    b.lt 2f
    lsl t1, t1, #52
    lsl t2, t2, #52
    fmov d24, t1
    fmov d25, t2
    fmul d0, d29, d24
    fmul d0, d0, d25
    ret
2:  movi d0, #0
    ret

# xmm0 (above 0) -> its natural logarithm.  Clobbers no general register.
sy_ln:
    // x = 2^n m, m between sqrt(1/2) and sqrt 2; s = (m - 1) / (m + 1); log m = 2 (s + s^3/3 + ..)
.pushsection .rodata
.balign 8
sy_l54:  .double 18014398509481984.0
sy_rt2:  .double 1.4142135623730951
.popsection
    LA t0, sy_l54
    ldp d25, d26, [t0]
    mov t3, #0
    fmov t1, d0
    lsr t2, t1, #52
    cbnz t2, 1f
    fmul d0, d0, d25                // subnormal
    mov t3, #-54
    fmov t1, d0
    lsr t2, t1, #52
1:  sub t2, t2, #0x3ff
    add t3, t3, t2                  // n
    and t1, t1, #0x000fffffffffffff
    orr t1, t1, #0x3ff0000000000000
    fmov d24, t1
    fcmp d24, d26
    b.le 2f
    fmov d27, #0.5
    fmul d24, d24, d27
    add t3, t3, #1
2:  fmov d31, #1.0
    fsub d27, d24, d31
    fadd d28, d24, d31
    fdiv d27, d27, d28              // s
    fmul d28, d27, d27
    movi d29, #0
    mov t1, #27
3:  scvtf d30, t1
    fdiv d30, d31, d30
    fmul d29, d29, d28
    fadd d29, d29, d30
    subs t1, t1, #2
    b.gt 3b
    fmul d29, d29, d27
    fadd d29, d29, d29
    LA t0, sy_ln2h
    ldp d25, d26, [t0]
    scvtf d30, t3
    fmul d26, d30, d26
    fadd d29, d29, d26
    fmul d25, d30, d25
    fadd d0, d25, d29
    ret

# ---- the answer: r14 = where it is written ----

# The zero-terminated text rsi.  Clobbers rax, rsi.
so_cstr:
1:  ldrb eax, [rsi]
    cbz eax, 2f
    strb eax, [r14]
    add rsi, rsi, #1
    add r14, r14, #1
    b 1b
2:  ret

# The JSON string rsi as it is written.  Clobbers rax, rcx, rsi, rdi.
so_jstr:
    PUSH x30
.Lso_jstr_in:
    bl str_end
    mov rcx, rax
    sub rcx, rcx, rsi
    mov rdi, r14
    REP_MOVSB
    mov r14, rdi
    POP x30
    ret

# The name of the option rbx as a JSON string.  Clobbers rax, rcx, rdx, rsi, rdi.
so_name:
    PUSH x30
    mov t0, #SO_SIZE
    mul rax, rbx, t0
    add t0, rbp, rax
    ldr rsi, [t0, #(SY_OPT+SO_VAL)]
    cbnz rsi, .Lso_jstr_in
    mov t0w, #'"'
    strb t0w, [r14]
    add rdi, r14, #1
    mov rax, rbx
    bl fmt_u64
    mov t0w, #'"'
    strb t0w, [rdi]
    add r14, rdi, #1
    POP x30
    ret

# xmm0 in decimal with six places.  Clobbers rax, rcx, rdx, rsi, rdi, xmm0, xmm1.
so_num:
    PUSH x30
    fmov rsi, d0                    // its sign
    adrp t0, sy_abs
    ldr q31, [t0, :lo12:sy_abs]
    and v0.16b, v0.16b, v31.16b
    LA t0, sy_1e6
    ldr d31, [t0]
    fmul d0, d0, d31
    LA t0, sy_most                  // (no logit is near it: the number stays one)
    ldr d31, [t0]
    fcmp d0, d31
    fcsel d0, d0, d31, mi
    F2I fcvtns, rax, d0, t0, t1     // to the nearest
    cbz rax, 1f
    tbz rsi, #63, 1f
    mov t0w, #'-'
    strb t0w, [r14]
    add r14, r14, #1
1:  mov edx, #0
    movz ecx, #0x4240
    movk ecx, #0xf, lsl #16
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    PUSH rdx
    mov rdi, r14
    bl fmt_u64
    mov t0w, #'.'
    strb t0w, [rdi]
    POP rax
    mov ecx, #10
    add rsi, rdi, #6
2:  mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add t0w, edx, #'0'
    bfi rdx, t0, #0, #8
    strb edx, [rsi]
    sub rsi, rsi, #1
    cmp rsi, rdi
    b.hi 2b
    add r14, rdi, #7
    POP x30
    ret

# rsi = the head of a table, rdx = which number of an option: {"name":number,...}.
# Clobbers all caller-saved registers.
so_table:
    PUSH x30
.Lso_table_in:
    PUSH rbx
    PUSH r12
    mov r12, rdx
    bl so_cstr
    mov ebx, #0
1:  ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.hs 3f
    cbz rbx, 2f
    mov t0w, #','
    strb t0w, [r14]
    add r14, r14, #1
2:  bl so_name
    mov t0w, #':'
    strb t0w, [r14]
    add r14, r14, #1
    mov t0, #SO_SIZE
    mul rax, rbx, t0
    add rax, rax, r12
    add t0, rbp, rax
    ldr d0, [t0, #SY_OPT]
    bl so_num
    add rbx, rbx, #1
    b 1b
3:  mov t0w, #'}'
    strb t0w, [r14]
    add r14, r14, #1
    POP r12
    POP rbx
    POP x30
    ret

# The answer to the question in work, from the logits in pe_logits, behind the answers
# so far.  -> rax = 0, or the text of what is wrong.  Clobbers all caller-saved registers.
sy_answer:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    adrp t0, pe_logits
    ldr r13, [t0, :lo12:pe_logits]
    mov ebx, #0                     // the logits, the largest and where it is first
    add r12, rbp, #SY_OPT
1:  ldr eax, [r12, #SO_TOK]
    bl sp_answer                    // (zzspm.s: with a blank before it, after some prompts)
    ldr s31, [r13, rax, lsl #2]
    fcvt d0, s31
    str d0, [r12, #SO_LOGIT]
    fmov rax, d0
    lsr rax, rax, #52
    and eax, eax, #0x7ff
    cmp eax, #0x7ff
    b.eq .Lsa_nan
    cbz rbx, 2f
    ldr d31, [rbp, #SY_MAX]
    fcmp d0, d31
    b.le 3f
2:  str d0, [rbp, #SY_MAX]
    str rbx, [rbp, #SY_BEST]
3:  add r12, r12, #SO_SIZE
    add rbx, rbx, #1
    ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.lo 1b
    mov ebx, #0                     // e to the power of each less the largest, and their sum
    add r12, rbp, #SY_OPT
    movi v2.4s, #0
4:  ldr d0, [r12, #SO_LOGIT]
    ldr d31, [rbp, #SY_MAX]
    fsub d0, d0, d31
    str d0, [r12, #SO_LP]
    str d2, [rbp, #SY_TMP]
    bl sy_exp
    ldr d2, [rbp, #SY_TMP]
    str d0, [r12, #SO_P]
    fadd d2, d2, d0
    add r12, r12, #SO_SIZE
    add rbx, rbx, #1
    ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.lo 4b
    str d2, [rbp, #SY_TMP]
    mov v0.16b, v2.16b
    bl sy_ln
    ldr d2, [rbp, #SY_TMP]          // the sum, and xmm0 = its logarithm
    mov ebx, #0
    add r12, rbp, #SY_OPT
5:  ldr d1, [r12, #SO_P]
    fdiv d1, d1, d2
    str d1, [r12, #SO_P]
    ldr d1, [r12, #SO_LP]
    fsub d1, d1, d0
    str d1, [r12, #SO_LP]
    add r12, r12, #SO_SIZE
    add rbx, rbx, #1
    ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.lo 5b
# the chosen option: the most likely one, or what the threshold says
    ldr rax, [rbp, #SY_BEST]
    str rax, [rbp, #SY_CHO]
    ldr t0, [rbp, #SY_KIND]
    cmp t0, #1
    b.eq .Lsa_write
    b.hi 8f
    ldr t0, [rbp, #SY_HASTHR]       // a choice with a threshold: the logit of the target
    cbz t0, .Lsa_write              // less the largest of the others
    mov ebx, #0
    mov r12, #-1                    // the most likely of the others
6:  ldr t0, [rbp, #SY_TGT]
    cmp rbx, t0
    b.eq 7f
    mov t0, #SO_SIZE
    mul rax, rbx, t0
    add t0, rbp, rax
    ldr d0, [t0, #(SY_OPT+SO_LOGIT)]
    cmn r12, #1
    b.eq 61f
    fcmp d0, d1
    b.le 7f
61: mov v1.16b, v0.16b
    mov r12, rbx
7:  add rbx, rbx, #1
    ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.lo 6b
    ldr t0, [rbp, #SY_TGT]
    mov t1, #SO_SIZE
    mul rax, t0, t1
    add t0, rbp, rax
    ldr d0, [t0, #(SY_OPT+SO_LOGIT)]
    fsub d0, d0, d1
    str d0, [rbp, #SY_MARGIN]
    ldr rax, [rbp, #SY_TGT]
    ldr d31, [rbp, #SY_THR]
    fcmp d0, d31
    b.ge 71f
    mov rax, r12
71: str rax, [rbp, #SY_CHO]
    b .Lsa_write
8:  ldr d0, [rbp, #(SY_OPT+SO_SIZE+SO_LOGIT)] // a noul: yes less no
    ldr d31, [rbp, #(SY_OPT+SO_LOGIT)]
    fsub d0, d0, d31
    str d0, [rbp, #SY_MARGIN]
    ldr t0, [rbp, #SY_HASTHR]
    cbz t0, .Lsa_write
    mov eax, #0
    ldr d31, [rbp, #SY_THR]
    fcmp d0, d31
    cset t0w, ge
    bfi rax, t0, #0, #8
    str rax, [rbp, #SY_CHO]
.Lsa_write:
    ldr r14, [rbp, #SY_OUT]
    ldr t0, [rbp, #SY_NQ]
    cbz t0, 9f
    mov t0w, #','
    strb t0w, [r14]
    add r14, r14, #1
9:  ldr rsi, [rbp, #SY_KEY]
    bl so_jstr
    ldr rax, [rbp, #SY_KIND]
    cmp rax, #1
    b.eq .Lsa_score
    b.hi .Lsa_noul
    LA rsi, sy_a1                   // a choice
    bl so_cstr
    ldr rbx, [rbp, #SY_BEST]
    bl so_name
    bl .Lsa_tables
    LA rsi, sy_a8
    bl so_cstr
    ldr rbx, [rbp, #SY_CHO]
    bl so_name
    ldr t0, [rbp, #SY_HASTHR]
    cbz t0, .Lsa_end
    LA rsi, sy_a9
    bl so_cstr
    ldr rbx, [rbp, #SY_TGT]
    bl so_name
    b .Lsa_thr
.Lsa_score:
    LA rsi, sy_a2                   // a score: the mean place of the level, from 0
    bl so_cstr
    movi v0.4s, #0
    mov ebx, #0
10: scvtf d1, rbx
    mov t0, #SO_SIZE
    mul rax, rbx, t0
    add t0, rbp, rax
    ldr d31, [t0, #(SY_OPT+SO_P)]
    fmul d1, d1, d31
    fadd d0, d0, d1
    add rbx, rbx, #1
    ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.lo 10b
    bl so_num
    LA rsi, sy_a12                  // and what the levels are
    bl so_cstr
    mov ebx, #0
11: cbz rbx, 12f
    mov t0w, #','
    strb t0w, [r14]
    add r14, r14, #1
12: bl so_name
    mov t0w, #':'
    strb t0w, [r14]
    add r14, r14, #1
    mov t0, #SO_SIZE
    mul rax, rbx, t0
    add t0, rbp, rax
    ldr rsi, [t0, #(SY_OPT+SO_DESC)]
    cbz rsi, 13f
    mov rdi, r14
    bl js_copy
    mov r14, rdi
    b 14f
13: LA rsi, sy_a13
    bl so_cstr
14: add rbx, rbx, #1
    ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.lo 11b
    mov t0w, #'}'
    strb t0w, [r14]
    add r14, r14, #1
    bl .Lsa_tables
    b .Lsa_end
.Lsa_noul:
    LA rsi, sy_a3                   // a noul: the probability of yes
    bl so_cstr
    ldr d0, [rbp, #(SY_OPT+SO_SIZE+SO_P)]
    bl so_num
    LA rsi, sy_a6
    mov edx, #SO_LOGIT
    bl so_table
    LA rsi, sy_a7
    mov edx, #SO_LP
    bl so_table
    LA rsi, sy_a8
    bl so_cstr
    ldr rbx, [rbp, #SY_CHO]
    bl so_name
    LA rsi, sy_a11
    bl so_cstr
    ldr d0, [rbp, #SY_MARGIN]
    bl so_num
    ldr t0, [rbp, #SY_HASTHR]
    cbz t0, .Lsa_end
    LA rsi, sy_a10
    bl so_cstr
    ldr d0, [rbp, #SY_THR]
    bl so_num
    b .Lsa_end
.Lsa_thr:
    LA rsi, sy_a10
    bl so_cstr
    ldr d0, [rbp, #SY_THR]
    bl so_num
    LA rsi, sy_a11
    bl so_cstr
    ldr d0, [rbp, #SY_MARGIN]
    bl so_num
.Lsa_end:
    mov t0w, #'}'
    strb t0w, [r14]
    add r14, r14, #1
    str r14, [rbp, #SY_OUT]
    ldr t0, [rbp, #SY_NQ]
    add t0, t0, #1
    str t0, [rbp, #SY_NQ]
    mov eax, #0
.Lsa_out:
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Lsa_nan:
    LA rax, sy_m_nan
    b .Lsa_out
# The three tables, and the confidence: 1 when one option has all, 0 when all have the same.
.Lsa_tables:
    PUSH x30
    LA rsi, sy_a4
    mov edx, #SO_P
    bl so_table
    LA rsi, sy_a5
    bl so_cstr
    LA t0, sy_one
    ldr d0, [t0]
    ldr rax, [rbp, #SY_N]
    cmp rax, #2
    b.lo 15f
    scvtf d1, rax
    ldr t0, [rbp, #SY_BEST]
    mov t1, #SO_SIZE
    mul rcx, t0, t1
    add t0, rbp, rcx
    ldr d31, [t0, #(SY_OPT+SO_P)]
    fmul d0, d1, d31
    LA t0, sy_one
    ldr d31, [t0]
    fsub d0, d0, d31
    LA t0, sy_one
    ldr d31, [t0]
    fsub d1, d1, d31
    fdiv d0, d0, d1
    movi v1.4s, #0
    fcmp d0, d1
    fcsel d0, d0, d1, gt
    LA t0, sy_one
    ldr d31, [t0]
    fcmp d0, d31
    fcsel d0, d0, d31, mi
15: bl so_num
    LA rsi, sy_a6
    mov edx, #SO_LOGIT
    bl so_table
    LA rsi, sy_a7
    mov edx, #SO_LP
    b .Lso_table_in

# Bytes the answer to the question in work needs at the most -> rax.  Clobbers rcx, rdx,
# rsi.
sy_need:
    PUSH x30
    PUSH rbx
    PUSH r12
    ldr rsi, [rbp, #SY_KEY]
    bl str_end
    sub rax, rax, rsi
    add r12, rax, #512
    mov ebx, #0
1:  ldr t0, [rbp, #SY_N]
    cmp rbx, t0
    b.hs 4f
    mov t0, #SO_SIZE
    mul rdx, rbx, t0
    add rdx, rbp, rdx
    add rdx, rdx, #SY_OPT
    add r12, r12, #256              // its numbers and what stands between them, and its name: in
    ldr rsi, [rdx]                  // four tables, and as the choice, the chosen one and the target
    cbz rsi, 2f
    bl str_end
    sub rax, rax, rsi
    lsl rax, rax, #3
    add r12, r12, rax
2:  ldr t0, [rbp, #SY_KIND]         // the legend of a score: js_copy, six times at the most
    cmp t0, #1
    b.ne 3f
    ldr rsi, [rdx, #SO_DESC]
    cbz rsi, 3f
    mov rcx, rsi
    PUSH rcx
    bl js_skip
    POP rcx
    sub rax, rax, rcx
    add rax, rax, rax, lsl #1
    add r12, r12, rax, lsl #1
3:  add rbx, rbx, #1
    b 1b
4:  mov rax, r12
    POP r12
    POP rbx
    POP x30
    ret

# ---- the driver ----

# Answer a decision request.  rdi = the document ('{', zero-terminated, valid JSON),
# esi = 1 for the command decide (the answer goes to stdout, what is refused ends the
# program), 0 for the server.  Clobbers all caller-saved registers, as chat_complete.
sy_complete:
    PUSH x30
.Lsy_complete_in:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #3680
    mov rbp, sp
    str rdi, [rbp]
    str rsi, [rbp, #SY_CLI]
    mov eax, #0
    str rax, [rbp, #SY_KEY]
    str rax, [rbp, #SY_NQ]
    str rax, [rbp, #SY_TIN]
    str rax, [rbp, #SY_TC]
    bl now_ms
    str rax, [rbp, #SY_T0]
    bl rq_ent
    ldr t0, [rax, #RQ_FLAG]
    orr t0, t0, #(1 << RQB_SYS)
    str t0, [rax, #RQ_FLAG]
    adrp t0, content
    ldr rax, [t0, :lo12:content]
    str rax, [rbp, #SY_OUT]
    ldr rsi, [rbp]                  // "state" and "questions"
    LA rdi, sy_kstate
    bl js_get
    str rax, [rbp, #SY_STATE]
    cmp rax, #0
    LA rsi, sy_m_need
    b.eq .Lsy_fail
    ldr rsi, [rbp]
    LA rdi, sy_kqs
    bl js_get
    str rax, [rbp, #SY_QS]
    cmp rax, #0
    LA rsi, sy_m_need
    b.eq .Lsy_fail
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne .Lsy_fail
    mov rsi, rax
    bl js_obj_first
    cmp rax, #0
    LA rsi, sy_m_need
    b.eq .Lsy_fail
    ldr rsi, [rbp]                  // what is not built is refused, not passed over
    LA rdi, sy_kreason
    bl js_get
    cbz rax, 2f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 2f
    mov rbx, rax
    mov rsi, rbx
    LA rdi, sy_voff
    bl js_is_str
    b.eq 2f
    mov rsi, rbx
    LA rdi, sy_vempty
    bl js_is_str
    b.eq 2f
    mov rsi, rbx
    LA rdi, sy_von
    bl js_is_str
    LA rsi, sy_m_reas
    b.eq .Lsy_fail
    mov rsi, rbx
    LA rdi, sy_vauto
    bl js_is_str
    LA rsi, sy_m_reas
    b.eq .Lsy_fail
    LA rsi, sy_m_reasv
    b .Lsy_fail
2:  ldr rsi, [rbp]
    LA rdi, sy_kabst
    bl js_get
    cbz rax, 3f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 3f
    ldrb t0w, [rax]
    cmp t0w, #'f'
    b.eq 3f
    ldrb t0w, [rax]
    cmp t0w, #'t'
    LA rsi, sy_m_abst
    b.eq .Lsy_fail
    LA rsi, sy_m_abstv
    b .Lsy_fail
3:  ldr rsi, [rbp]
    LA rdi, sy_kcover
    bl js_get
    cbz rax, 4f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    LA rsi, sy_m_cover
    b.ne .Lsy_fail
4:  ldr rsi, [rbp]
    LA rdi, sy_kstream
    bl js_get
    cbz rax, 5f
    ldrb t0w, [rax]
    cmp t0w, #'t'
    LA rsi, sy_m_strm
    b.eq .Lsy_fail
5:  ldr rsi, [rbp, #SY_QS]          // every question, before the first is computed
    bl js_obj_first
    mov r13d, #0                    // bytes their answers need at the most
6:  mov rsi, rax
    bl sy_opts
    cmp rax, #0
    mov rsi, rax
    b.ne .Lsy_fail
    bl sy_need
    add r13, r13, rax
    ldr rsi, [rbp, #SY_Q]
    bl js_obj_next
    cbnz rax, 6b
    str xzr, [rbp, #SY_KEY]
    mov t0, #SY_ROOM
    cmp r13, t0
    LA rsi, sy_m_room
    b.hi .Lsy_fail
    ldr rsi, [rbp, #SY_QS]          // and now one after the other
    bl js_obj_first
7:  mov rsi, rax
    bl sy_opts
    bl rq_ent                       // what was read again is counted for every question
    ldr t0, [rax, #RQ_FLAG]
    and t0, t0, #0xfffffffffffffffb
    str t0, [rax, #RQ_FLAG]
    str xzr, [rbp, #SY_ANS]
    ldr rdi, [rbp]
    bl chat_complete
    ldr t0, [rbp, #SY_ANS]
    cbz t0, .Lsy_left
    bl sy_answer
    cmp rax, #0
    mov rsi, rax
    b.ne .Lsy_fail
    bl sy_keep
    ldr rsi, [rbp, #SY_Q]
    bl js_obj_next
    cbnz rax, 7b
    bl rb_reset                     // the response
    LA rsi, sy_r1
    bl dnc_named                    // rb_cstr, with the name of the model
    adrp t0, content
    ldr rsi, [t0, :lo12:content]
    ldr rdx, [rbp, #SY_OUT]
    sub rdx, rdx, rsi
    bl rb_mem
    LA rsi, sy_r2
    bl rb_cstr
    ldr rax, [rbp, #SY_TIN]
    bl rb_u64
    LA rsi, sy_r3
    bl rb_cstr
    ldr rax, [rbp, #SY_NQ]
    bl rb_u64
    LA rsi, sy_r4
    bl rb_cstr
    ldr rax, [rbp, #SY_TC]
    bl rb_u64
    LA rsi, sy_r5
    bl rb_cstr
    bl now_ms
    ldr t0, [rbp, #SY_T0]
    sub rax, rax, t0
    bl rb_u64
    LA rsi, sy_r6
    bl rb_cstr
    ldr t0, [rbp, #SY_CLI]
    cbnz t0, 8f
    LA rdi, st_200
    bl http_reply
    b .Lsy_out
8:  adrp t0, rbuf
    ldr rsi, [t0, :lo12:rbuf]
    adrp t0, rb_p
    ldr rdx, [t0, :lo12:rb_p]
    sub rdx, rdx, rsi
    bl out_bytes
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    bl rb_reset
    b .Lsy_out
# chat_complete has answered the request itself (a prompt that is too long), or the
# client left, or the request gave way and comes again: nothing is left to do here.
.Lsy_left:
    ldr t0, [rbp, #SY_CLI]
    cbz t0, .Lsy_out
    adrp t0, dnc_why
    ldr rbx, [t0, :lo12:dnc_why]
    LA rsi, sy_m_long
    cbnz rbx, 199f
    POP x30
    b die
199:
    bl rb_reset
    LA rsi, sy_m_why
    bl rb_cstr
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
1:  ldrb t0w, [rbx]                 // (it is written for JSON: each backslash there stands in front of what is meant)
    bfi rax, t0, #0, #8
    add rbx, rbx, #1
    uxtb t0w, eax
    cmp t0w, #'\\'
    b.ne 2f
    ldrb t0w, [rbx]
    bfi rax, t0, #0, #8
    add rbx, rbx, #1
2:  strb eax, [rdi]
    add rdi, rdi, #1
    uxtb t0w, eax
    cbnz t0w, 1b
    mov t0w, #10                    // a line feed, and the end
    strh t0w, [rdi, #-1]
    adrp t0, rbuf
    ldr rsi, [t0, :lo12:rbuf]
    POP x30
    b die
# rsi = what is wrong, with the name of the question in work when there is one.
.Lsy_fail:
    mov rbx, rsi
    bl rb_reset
    ldr t0, [rbp, #SY_CLI]
    cbz t0, 1f
    LA rsi, sy_e4
    bl rb_cstr
1:  LA rsi, sy_e0
    bl rb_cstr
    ldr rsi, [rbp, #SY_KEY]
    cbz rsi, 2f
    LA rsi, sy_e1
    bl rb_cstr
    ldr rsi, [rbp, #SY_KEY]
    bl str_end
    sub rdx, rax, #2
    sub rdx, rdx, rsi               // the name between its quotation marks, as it is written
    add rsi, rsi, #1
    bl rb_mem
    LA rsi, sy_e2
    bl rb_cstr
2:  mov rsi, rbx
    bl rb_cstr
    LA rsi, sy_e3
    bl rb_cstr
    ldr t0, [rbp, #SY_CLI]
    cbnz t0, 4f
    LA rdi, st_422
    LA rax, sy_m_sym
    cmp rbx, rax
    b.eq 3f
    LA rax, sy_m_nan
    cmp rbx, rax
    b.ne 31f
3:  LA rdi, st_500
31: bl http_reply
    b .Lsy_out
4:  LA rsi, sy_t5
    bl rb_cstr
    bl out_flush
    bl sy_err2
    mov edi, #1
    SYSCALL SYS_exit
.Lsy_out:
    add sp, sp, #3680
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# ---- the command ----

# In the usage of main.s, in the place of the load of its last piece: the line of this
# file's command, and -> rsi = that piece.  Clobbers rax, rcx, rdx, rdi, r11.
sy_usage:
    PUSH x30
    LA rsi, sy_u1
    bl err_cstr
    LA rsi, sy_u2
    bl err_cstr
    LA rsi, s_usage_tm
    POP x30
    ret

# In the commands of main.s, in the place of the load of the last word it compares: rsi =
# the command, rbp = the arguments, rbx = their number.  inferasm decide <request file>
# <files...>: the answer of POST /v1/systemone to the document of the file, on stdout.
# Any other command: -> rsi = the command, rdi = the word that stood there.  Clobbers rax.
sy_cmd:
    PUSH x30
    LA rdi, sy_word
    bl str_eq
    b.ne 3f
    cmp rbx, #4
    b.hs 2f
3:  ldr rsi, [rbp, #8]              // inferasm template <file> <requests>: what a chat template writes
    LA rdi, sy_word4                // (jj_command, zzzjwalk.s)
    bl str_eq
    b.ne 4f
    cmp rbx, #4
    b.ne 199f
    POP x30
    b jj_command
199:
4:  ldr rsi, [rbp, #8]              // inferasm embed <text> <files...>: the command of the models
    LA rdi, sy_word2                // for embeddings, which runs behind model_init (dn_check,
    bl str_eq                       // zzdense.s) and does not come back from there
    b.ne 1f
    cmp rbx, #4
    b.lo 1f
    add sp, sp, #16
    mov r12d, #3
    bl load_files
    bl tok_init
    bl model_init
    LA rsi, sy_m_embed
    POP x30
    b die
1:  ldr rsi, [rbp, #8]
    LA rdi, s_toolcall
    POP x30
    ret
2:  add sp, sp, #16
    mov r12d, #3
    bl load_files
    bl tok_init
    bl model_init
    bl model_localize
    bl chat_init
    bl gen_init
    mov eax, #0
    adrp t0, feed_hook              // no client that could leave,
    str rax, [t0, :lo12:feed_hook]
    adrp t0, req_dir                // and no request to save
    str rax, [t0, :lo12:req_dir]
    ldr rdi, [rbp, #16]
    bl read_text
    mov r12, rax
    mov rsi, rax
    bl js_valid
    cmp eax, #1
    LA rsi, sy_m_file
    b.eq 199f
    POP x30
    b die
199:
    mov rsi, r12
    bl js_ws
    mov rdi, rsi
    mov esi, #1
    bl sy_complete
    POP x30
    b exit_ok
