# AArch64.  Written by tools/a64/port.py from src/chat.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# OpenAI-style chat completion on top of the engine: renders the chat template of the
# model (fixed in code, see chat_template in the model file), tokenizes, reuses the cached
# prefix of the sequence, samples, and writes the answer as one JSON document or as
# server-sent events.  Tool calls of the model are turned into tool_calls objects.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

# Sizes.  A request body is at most 16 MiB (REQ_MAX in http.s); rendering stops adding to
# the prompt beyond PB_SOFT, and one piece written after that check is at most six times
# the body (js_copy), so PB_SIZE holds it.  Generation stops when the content or the tool
# calls pass OUT_MAX; the other buffers are sized for what that allows after escaping.
.equ BUF_BIG, 16 << 20
.equ BUF_SMALL, 1 << 20
.equ IDS_MAX, 1 << 20
.equ PB_SOFT, 4 << 20
.equ PB_SIZE, 128 << 20
.equ TMP_SIZE, 32 << 20
.equ TC_SIZE, 64 << 20
.equ RB_SIZE, 128 << 20
.equ OUT_MAX, 8 << 20

.section fbss,"aw",@nobits          // per fiber, see fiber.s
.balign 64
.globl cfd, client_gone, rbuf, rb_p, id_tc, id_etc
.balign 8
cfd:
    .space 8                        // socket of the current client
.balign 8
client_gone:
    .space 8
.balign 8
pbuf:
    .space 8                        // rendered prompt: text, and 0xff + u32 for a special token
.balign 8
ids:
    .space 8                        // its token ids
.balign 8
n_ids:
    .space 8
.balign 8
rbuf:
    .space 8                        // response under construction
.balign 8
rb_p:
    .space 8
.balign 8
content:
    .space 8                        // all content text of the answer
.balign 8
ct_p:
    .space 8
.balign 8
ct_sent:
    .space 8                        // start of the content not sent yet (stream)
.balign 8
cap:
    .space 8                        // text of the tool call being generated
.balign 8
cap_p:
    .space 8
.balign 8
tcall:
    .space 8                        // tool_calls objects of the answer
.balign 8
tc_p:
    .space 8
.balign 8
n_tc:
    .space 8
.balign 8
argj:
    .space 8                        // arguments object of one tool call
.balign 8
tmp:
    .space 8                        // scratch text
.balign 8
body:
    .space 8                        // the request document
.balign 8
in_tool:
    .space 8
.balign 8
f_stream:
    .space 8
.balign 8
f_usage:
    .space 8
.balign 8
max_new:
    .space 8
.balign 8
n_new:
    .space 8
.balign 8
n_cached:
    .space 8
n_shared:
    .space 8                        // tokens the prompt has in common with the sequence it continues
.equ PIN_MIN, 1024                  // shortest shared beginning that gets a pinned checkpoint
.equ PIN_BACK, 0                    // reuse the exact common prefix of stable agent prompts
.equ STOP_N, 4                      // stop strings of a request that are used
.equ STOP_L, 256                    // bytes of each
.balign 8
stop_s:
    .space STOP_N*STOP_L            // the stop strings, decoded
.balign 8
stop_len:
    .space STOP_N*8                 // their lengths, 0 = none
.balign 8
stop_hold:
    .space 8                        // bytes of content not sent yet because a stop string may begin in them
.balign 8
stop_hit:
    .space 8                        // a stop string was written: the answer ends before it
.balign 8
tc_force:
    .space 8                        // tool_choice: 0 auto, 1 required, 2 a named function
.balign 8
ex_buf:
    .space 512                      // tool_expect: the expected text
.balign 8
ex_key:
    .space 256                      // and "<parameter=NAME>" of the parameter looked for
.balign 8
n_resumed:
    .space 8                        // length of the kept sequence this request went back to, or 0
.balign 8
.globl pe_logits, pe_pos
pe_logits:
    .space 8                        // logits after the prompt of the last request
.balign 8
pe_pos:
    .space 8                        // length of that prompt; 0 = none
.balign 8
t_start:
    .space 8
.balign 8
t_prompt:
    .space 8
.balign 8
created:
    .space 8
.balign 8
finish:
    .space 8                        // finish_reason text
.balign 8
id_im_start:
    .space 4
.balign 8
id_im_end:
    .space 4
.balign 8
id_eot:
    .space 4
.balign 8
id_think:
    .space 4
.balign 8
id_ethink:
    .space 4
.balign 8
id_tc:
    .space 4
.balign 8
id_etc:
    .space 4
.balign 8
keybuf:
    .space 256
.balign 8
call_ctr:
    .space 8
.balign 8
pb_over:
    .space 8                        // the rendered prompt passed PB_SOFT
.balign 8
last_calls:
    .space 8                        // tool_calls array of the last assistant message, or 0
.balign 8
call_ids:
    .space 256*8                    // the ids of its calls that have one, see tool_place
.balign 8
call_n:
    .space 8                        // their number; -1 = not listed yet, -2 = more than 256
.balign 8
run_msg:
    .space 64*8                     // a run of tool messages
.balign 8
run_pos:
    .space 64*8                     // and which call of last_calls each one answers
.balign 8
ty_mask:
    .space 4                        // JSON types the schema allows for the current parameter
.balign 8
ex_t0:
    .space 8                        // tool_expect, for the call being written: the first tool
ex_tk:
    .space 8                        // of the request, and the tool (ex_tt) named before the
ex_tt:
    .space 8                        // '>' at ex_tk; 0 = not looked up yet
th_eff:
    .space 4                        // reasoning effort of the request: 0 off, 1 low, 2 high, 3 xhigh (D83)
in_think:
    .space 4                        // 1: the answer is inside its reasoning, 2: just behind it
ct_split:
    .space 8                        // where the content of the answer begins; the reasoning lies before it
fl_lit:
    .space 8                        // the key flush_content writes: lit28 or th_key
    .space 12                       // 64 bytes in all: what follows keeps its place in a cache line

.data
.balign 4
def_temp:
    .float 1.0
def_top_p:
    .float 0.95
def_min_p:
    .float 0.0
def_top_k:
    .long 20

.text
.globl chat_render, chat_toolcall
.globl ids, n_ids, f_stream, n_cached, n_shared, t_start, t_prompt, created // zserve.s
.globl sse_begin, sse_end, lit33, log_request // zserve.s
.globl lit23, lit24, lit27, k_stream, k_messages // zserve.s
.globl max_new                      // zpark.s
.globl render_prompt, pb_guard, pb_cstr, pb_special, pb_str, pb_json, pbuf, pb_over, lang_start // zzsys.s
.globl tg_build, tc_force, ty_of_schema, content, id_im_start, id_im_end, id_think, id_ethink // zzsys.s, zzcall.s
.globl id_eot, th_eff               // zzwith.s
.globl rb_esc                       // zzdense.s
.globl chat_answer, prompt_tokens, pb_content, pb_trim, tmp, lit28, fl_lit, th_eff, in_think, id_tc, id_etc, th_key // zzchat.s
.globl k_ctk, th_end, fl_reason, flush_content, ct_p, stop_len, stop_s, ct_sent, stop_hold, ct_split, n_new, utf8_cut // zzchat.s
.globl def_temp, def_top_p, def_min_p, def_top_k, n_resumed, k_tools, k_role, k_content, k_type, k_text, k_tool_calls, k_tool_choice // zzchat.s
.globl k_reasoning_content, n_tc, fr_stop // zzchat.s
.globl tcall, tc_p, cpy_cstr        // zzmtool.s
.globl schema_type, keybuf, in_tool, n_tc, argj, tf_emit, tool_finish, tool_expect, k_function, k_name, k_arguments, m_function // zztool.s
.globl k_parameters, k_properties   // zzcall.s
.globl k_effort, k_nested_effort, k_reasoning, th_tab // zzchat.s
.globl body, cap, cap_p, stop_hit, finish, fr_length, cstr_len, e_reqsave, e_reqsave_n // zreq.s
.globl take_token, chat_init, chat_complete, rb_cstr, rb_mem, rb_u64, rb_reset, fmt_u64, now_ms, mem_find

# Milliseconds of the monotonic clock -> rax.  Clobbers rcx, rdx, rsi, rdi, r11.
now_ms:
    sub sp, sp, #16
    mov edi, #1                     // CLOCK_MONOTONIC
    mov rsi, sp
    SYSCALL SYS_clock_gettime
    ldr rax, [sp]
    mov t0, #1000
    mul rax, rax, t0
    mov rcx, rax
    ldr rax, [sp, #8]
    mov edx, #0
    movz esi, #0x4240
    movk esi, #0xf, lsl #16
    udiv t0, rax, rsi
    msub rdx, t0, rsi, rax
    mov rax, t0
    add rax, rax, rcx
    add sp, sp, #16
    ret

# rax in decimal at rdi -> rdi = end.  Clobbers rax, rcx, rdx, rsi.
fmt_u64:
    sub sp, sp, #32
    add rsi, sp, #24
    mov ecx, #10
1:  mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add t0w, edx, #'0'
    bfi rdx, t0, #0, #8
    sub rsi, rsi, #1
    strb edx, [rsi]
    cbnz rax, 1b
    add rcx, sp, #24
    sub rcx, rcx, rsi
    REP_MOVSB
    add sp, sp, #32
    ret

# First occurrence of a zero-terminated needle in rsi .. rdx -> rax, or 0.
# rdi = needle.  Clobbers rcx, rsi, r8.
mem_find:
1:  cmp rsi, rdx
    b.hs 4f
    mov ecx, #0
2:  ldrb t0w, [rdi, rcx]
    bfi r8, t0, #0, #8
    uxtb t0w, r8d
    cbz t0w, 3f
    add rax, rsi, rcx
    cmp rax, rdx
    b.hs 5f
    uxtb t0w, r8d
    ldrb t1w, [rsi, rcx]
    cmp t0w, t1w
    b.ne 5f
    add rcx, rcx, #1
    b 2b
3:  mov rax, rsi
    ret
5:  add rsi, rsi, #1
    b 1b
4:  mov eax, #0
    ret

# The response is empty again.  Clobbers rax.
rb_reset:
    adrp t0, rbuf
    ldr rax, [t0, :lo12:rbuf]
    adrp t0, rb_p
    str rax, [t0, :lo12:rb_p]
    ret

# Append to the response: a zero-terminated string (rsi) -> rsi = at its zero.  Clobbers rax, rdi.
rb_cstr:
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
1:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 2f
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 1b
2:  adrp t0, rb_p
    str rdi, [t0, :lo12:rb_p]
    ret

# Append rdx bytes at rsi.  Clobbers rcx, rsi, rdi.
rb_mem:
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    mov rcx, rdx
    REP_MOVSB
    adrp t0, rb_p
    str rdi, [t0, :lo12:rb_p]
    ret

# Append rax in decimal.  Clobbers rax, rcx, rdx, rsi, rdi.
rb_u64:
    PUSH x30
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    bl fmt_u64
    adrp t0, rb_p
    str rdi, [t0, :lo12:rb_p]
    POP x30
    ret

# Append rdx bytes at rsi as the inside of a JSON string.
# Clobbers rax, rcx, rdx, rsi, rdi, r8.
rb_esc:
    PUSH x30
    adrp t0, rb_p
    ldr rdi, [t0, :lo12:rb_p]
    bl js_esc
    adrp t0, rb_p
    str rdi, [t0, :lo12:rb_p]
    POP x30
    ret

# Send the response buffer to the client and empty it.
rb_send:
    PUSH x30
.Lrb_send_in:
    adrp t0, rbuf
    ldr rsi, [t0, :lo12:rbuf]
    adrp t0, rb_p
    ldr rdx, [t0, :lo12:rb_p]
    sub rdx, rdx, rsi
    bl sock_send
    POP x30
    b rb_reset

# Allocate the buffers and look up the special tokens.  Call once, after tok_init.
# Clobbers all caller-saved registers.
chat_init:
    PUSH x30
    PUSH rbx
    mov edi, #PB_SIZE
    bl alloc
    adrp t0, pbuf
    str rax, [t0, :lo12:pbuf]
    movz edi, #0xa000
    movk edi, #0x1, lsl #16
    bl alloc
    adrp t0, tg_tab
    str rax, [t0, :lo12:tg_tab]
    mov edi, #(IDS_MAX*4)
    bl alloc
    adrp t0, ids
    str rax, [t0, :lo12:ids]
    mov edi, #RB_SIZE
    bl alloc
    adrp t0, rbuf
    str rax, [t0, :lo12:rbuf]
    mov edi, #BUF_BIG
    bl alloc
    adrp t0, content
    str rax, [t0, :lo12:content]
    mov edi, #BUF_SMALL
    bl alloc
    adrp t0, cap
    str rax, [t0, :lo12:cap]
    mov edi, #TC_SIZE
    bl alloc
    adrp t0, tcall
    str rax, [t0, :lo12:tcall]
    mov edi, #BUF_BIG
    bl alloc
    adrp t0, argj
    str rax, [t0, :lo12:argj]
    mov edi, #TMP_SIZE
    bl alloc
    adrp t0, tmp
    str rax, [t0, :lo12:tmp]
    LA rax, feed_check              // a prompt is not processed for a client that left, or
# when the server is to end (http.s)
    adrp t0, feed_hook
    str rax, [t0, :lo12:feed_hook]
    adrp t0, n_vocab
    ldr rdi, [t0, :lo12:n_vocab]
    lsl rdi, rdi, #2
    bl alloc
    adrp t0, pe_logits
    str rax, [t0, :lo12:pe_logits]
    LA rsi, sp_im_start
    bl cstr_len
    bl dnc_find                     // tok_find; zzchat.s, as the other names with dnc_
    cmn rax, #1
    b.eq 9f
    adrp t0, id_im_start
    str eax, [t0, :lo12:id_im_start]
    LA rsi, sp_im_end
    bl cstr_len
    bl dnc_find                     // tok_find; zzchat.s, as the other names with dnc_
    cmn rax, #1
    b.eq 9f
    adrp t0, id_im_end
    str eax, [t0, :lo12:id_im_end]
    LA rsi, sp_eot
    bl cstr_len
    bl dnc_find                     // tok_find; zzchat.s, as the other names with dnc_
    cmn rax, #1
    b.eq 9f
    adrp t0, id_eot
    str eax, [t0, :lo12:id_eot]
    LA rsi, sp_think
    bl cstr_len
    bl dnc_find                     // tok_find; zzchat.s, as the other names with dnc_
    cmn rax, #1
    b.eq 9f
    adrp t0, id_think
    str eax, [t0, :lo12:id_think]
    LA rsi, sp_ethink
    bl cstr_len
    bl dnc_find                     // tok_find; zzchat.s, as the other names with dnc_
    cmn rax, #1
    b.eq 9f
    adrp t0, id_ethink
    str eax, [t0, :lo12:id_ethink]
    LA rsi, sp_tc
    bl cstr_len
    bl dnc_find                     // tok_find; zzchat.s, as the other names with dnc_
    cmn rax, #1
    b.eq 9f
    adrp t0, id_tc
    str eax, [t0, :lo12:id_tc]
    LA rsi, sp_etc
    bl cstr_len
    bl dnc_find                     // tok_find; zzchat.s, as the other names with dnc_
    cmn rax, #1
    b.eq 9f
    adrp t0, id_etc
    str eax, [t0, :lo12:id_etc]
    POP rbx
    POP x30
    ret
9:  LA rsi, e_special
    POP x30
    b die

# rsi = zero-terminated string -> rdx = length.  Clobbers no other general register.
cstr_len:
    mov edx, #0
1:  ldrb t0w, [rsi, rdx]
    cbz t0w, 2f
    add rdx, rdx, #1
    b 1b
2:  ret

# ---- prompt rendering: r15 = write cursor in pbuf ----

# Past PB_SOFT the prompt is too long whatever follows: note it and write from the start
# again, so that no piece is written beyond the buffer.  Clobbers rcx.
pb_guard:
    mov rcx, r15
    adrp t1, pbuf
    ldr t0, [t1, :lo12:pbuf]
    sub rcx, rcx, t0
    cmp rcx, #4194304
    b.ls 1f
    adrp t0, pbuf
    ldr r15, [t0, :lo12:pbuf]
    mov t0, #1
    adrp t1, pb_over
    str t0, [t1, :lo12:pb_over]
1:  ret

# Append a zero-terminated string (rsi) to the prompt.  Clobbers rax, rcx, rsi.
pb_cstr:
    PUSH x30
.Lpb_cstr_in:
    bl pb_guard
1:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 2f
    strb eax, [r15]
    add rsi, rsi, #1
    add r15, r15, #1
    b 1b
2:  POP x30
    ret

# Append a special token (eax = id) to the prompt.  Clobbers rcx.
pb_special:
    PUSH x30
    bl pb_guard
    mov t0w, #0xff
    strb t0w, [r15]
    str eax, [r15, #1]
    add r15, r15, #5
    POP x30
    ret

# Append the text of the JSON string at rsi.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
pb_str:
    PUSH x30
.Lpb_str_in:
    bl pb_guard
    mov rdi, r15
    bl js_str
    mov r15, rdi
    POP x30
    ret

# Append the JSON value at rsi as JSON.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
pb_json:
    PUSH x30
.Lpb_json_in:
    bl pb_guard
    mov rdi, r15
    bl js_copy
    mov r15, rdi
    POP x30
    ret

# Append the content of a message (rsi = value or 0): a string, or the text parts of an
# array; other parts are left out; null is nothing; anything else is written as JSON.
# Clobbers all caller-saved registers.
pb_content:
    PUSH x30
    cbz rsi, 9f
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq .Lpb_str_in
    uxtb t0w, eax
    cmp t0w, #'['
    b.ne 5f
    PUSH rbx
    bl js_first
2:  mov rbx, rax
    cbz rbx, 4f
    mov rsi, rbx
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq 3f
    LA rdi, k_type                  // a part of another type than "text" is left out
    bl js_get
    cbz rax, 21f
    mov rsi, rax
    LA rdi, k_text
    bl js_is_str
    b.ne 31f
21: mov rsi, rbx
    LA rdi, k_text
    bl js_get
    mov rsi, rax
    cbz rsi, 31f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 31f
3:  bl pb_str
31: mov rsi, rbx
    bl js_next
    b 2b
4:  POP rbx
    POP x30
    ret
5:  uxtb t0w, eax                   // null
    cmp t0w, #'n'
    b.ne .Lpb_json_in
9:  POP x30
    ret

# Append the value of a tool-call argument (rsi = value or 0): the text of a string,
# anything else as JSON, as the template does.  Clobbers all caller-saved registers.
pb_argval:
    cbz rsi, 1f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq pb_str
    b pb_json
1:  ret

# Trim white space at both ends of the prompt text from rdi to r15 (r15 moves).
# Clobbers rax, rcx, rsi, rdi, r15.
pb_trim:
1:  PUSH x30
.Lpb_trim_in:
    cmp r15, rdi
    b.ls 2f
    ldrb eax, [r15, #-1]
    bl 6f
    b.ne 2f
    sub r15, r15, #1
    b .Lpb_trim_in
2:  mov rsi, rdi
3:  cmp rsi, r15
    b.hs 4f
    ldrb eax, [rsi]
    bl 6f
    b.ne 4f
    add rsi, rsi, #1
    b 3b
6:  cmp eax, #' '                   // ZF set for the white space of C: blank, 9 .. 13
    b.eq 7f
    sub eax, eax, #9
    uxtb t0w, eax
    cmp t0w, #4
    b.hi 7f
    uxtb t0w, eax
    uxtb t1w, eax
    cmp t0w, t1w
7:  ret
4:  cmp rsi, rdi
    b.eq 5f
    mov rcx, r15
    sub rcx, rcx, rsi
    REP_MOVSB
    mov r15, rdi
5:  POP x30
    ret

# Render the whole prompt of the request in `body` into pbuf.  Returns r15 = end.
# Clobbers all caller-saved registers.
render_prompt:
    PUSH x30
.Lrender_prompt_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    adrp t0, pbuf
    ldr r15, [t0, :lo12:pbuf]
    adrp t0, lang_start
    str xzr, [t0, :lo12:lang_start]
    adrp t0, pb_over
    str xzr, [t0, :lo12:pb_over]
    adrp t0, last_calls
    str xzr, [t0, :lo12:last_calls]
    mov t0, #-1
    adrp t1, call_n
    str t0, [t1, :lo12:call_n]
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    bl sys_line                     // (D83)
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tools
    bl js_get
    mov rsi, rax
    bl js_first
    mov rbx, rax
    cbz rbx, 3f
    LA rsi, lit1
    bl pb_cstr
1:  ldrb t0w, [rbx]                 // one tool: {"type": "function", "function": {...}}
    cmp t0w, #'{'
    b.ne 21f                        // (anything that is not an object is left out)
    mov rsi, rbx
    LA rdi, k_function
    bl js_get
    mov r12, rax
    cbz r12, 11f
    mov rsi, rbx
    LA rdi, k_type
    bl js_get
    cbz rax, 12f
    mov rsi, rax
    LA rdi, k_function
    bl js_is_str
    b.ne 12f
    mov rsi, rbx                    // complete as sent
    bl pb_json
    b 2f
11: mov r12, rbx                    // a bare function schema
12: LA rsi, lit2
    bl pb_cstr
    mov rsi, r12
    bl pb_json
    LA rsi, lit3
    bl pb_cstr
2:  LA rsi, lit4
    bl pb_cstr
21: mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbnz rbx, 1b
    LA rsi, lit5
    bl pb_cstr
    adrp t0, id_tc
    ldr eax, [t0, :lo12:id_tc]
    bl pb_special
    LA rsi, lit6
    bl pb_cstr
    adrp t0, id_etc
    ldr eax, [t0, :lo12:id_etc]
    bl pb_special
3:  adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    LA rsi, lit7
    bl pb_cstr
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_messages
    bl js_get
    mov rsi, rax
    bl js_first
    mov rbx, rax                    // current message
4:  cbz rbx, 20f
    mov rsi, rbx
    LA rdi, k_role
    bl js_get
    mov r12, rax                    // role value
    cbz r12, 19f
    mov rsi, rbx
    LA rdi, k_content
    bl js_get
    mov r13, rax                    // content value or 0
    mov rsi, r12
    LA rdi, r_tool
    bl js_is_str
    b.ne 41f
    bl tool_run                     // this and the tool messages after it
    b 19f
41: adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    mov rsi, r12
    LA rdi, r_assistant
    bl js_is_str
    b.eq 8f
    mov rsi, r12
    LA rdi, r_user
    bl js_is_str
    b.eq 5f
    LA rsi, lit8
    bl pb_cstr
    b 6f
5:  LA rsi, lit9
    bl pb_cstr
    adrp t0, lang_start
    str r15, [t0, :lo12:lang_start]
6:  mov rsi, r13
    bl pb_content
    b 18f
8:  LA rsi, lit12
    bl pb_cstr
    adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    mov r14, r15
    mov rsi, rbx
    LA rdi, k_reasoning_content
    bl js_get
    cbnz rax, 81f
    mov rsi, rbx
    LA rdi, k_reasoning
    bl js_get
81: mov rsi, rax
    bl pb_content
    mov rdi, r14
    bl pb_trim
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    bl pb_special
    mov r14, r15
    mov rsi, r13
    bl pb_content
    mov rdi, r14
    bl pb_trim
    mov rsi, rbx                    // tool calls of the message
    LA rdi, k_tool_calls
    bl js_get
    adrp t0, last_calls
    str rax, [t0, :lo12:last_calls]
    mov t0, #-1
    adrp t1, call_n
    str t0, [t1, :lo12:call_n]
    mov rsi, rax
    bl js_first
    mov r12, rax
9:  cbz r12, 18f
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    mov r13, rax
    cbnz r13, 10f
    mov r13, r12
10: adrp t0, id_tc
    ldr eax, [t0, :lo12:id_tc]
    bl pb_special
    LA rsi, lit13
    bl pb_cstr
    mov rsi, r13
    LA rdi, k_name
    bl js_get
    mov rsi, rax
    bl pb_content
    LA rsi, lit14
    bl pb_cstr
    mov rsi, r13
    LA rdi, k_arguments
    bl js_get
    mov rsi, rax
    cbz rsi, 17f
    ldrb t0w, [rsi]                 // OpenAI sends the arguments object as a string
    cmp t0w, #'"'
    b.ne 13f
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    bl js_str
    strb wzr, [rdi]
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl js_ws
13: ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 17f
    bl js_obj_first
    mov r14, rax                    // key of the current argument
14: cbz r14, 17f
    LA rsi, lit15
    bl pb_cstr
    mov rsi, r14
    bl pb_str
    LA rsi, lit16
    bl pb_cstr
    mov rsi, r14
    bl js_obj_val
    mov r14, rax
    mov rsi, rax
    bl pb_argval
    LA rsi, lit17
    bl pb_cstr
    mov rsi, r14
    bl js_obj_next
    mov r14, rax
    b 14b
17: LA rsi, lit18
    bl pb_cstr
    adrp t0, id_etc
    ldr eax, [t0, :lo12:id_etc]
    bl pb_special
    mov rsi, r12
    bl js_next
    mov r12, rax
    b 9b
18: adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    LA rsi, lit19
    bl pb_cstr
19: mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 4b
20: adrp t0, id_im_start            // generation prompt
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    LA rsi, lit20
    bl pb_cstr
    adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    bl gen_tail                     // </think> when the effort is off (D83)
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# One tool message (rsi) of the prompt.  Clobbers all caller-saved registers.
tool_msg:
    PUSH x30
    PUSH rbx
    mov rbx, rsi
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    LA rsi, lit10
    bl pb_cstr
    mov rsi, rbx
    LA rdi, k_content
    bl js_get
    mov rsi, rax
    bl pb_content
    LA rsi, lit11
    bl pb_cstr
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    LA rsi, lit19
    bl pb_cstr
    POP rbx
    POP x30
    ret

# The tool message rbx and the tool messages that follow it (at most 64 at a time).  The
# template gives a tool result no label: the model tells results apart by their order.
# So, as the template does, the run is put into the order of the calls of the last
# assistant message when every result is text and names one of those calls by
# tool_call_id; else it stays as sent.  Returns rbx = the last message of the run.
# Clobbers all caller-saved registers.
tool_run:
    PUSH x30
    PUSH r12
    PUSH r13
    PUSH r14
    mov r12d, #0                    // messages in the run
    mov r13d, #0                    // 1 = keep the order as sent
    mov r14, rbx
1:  mov rsi, r14
    LA rdi, k_role
    bl js_get
    cbz rax, 2f
    mov rsi, rax
    LA rdi, r_tool
    bl js_is_str
    b.ne 2f
    LA rcx, run_msg
    str r14, [rcx, r12, lsl #3]
    mov rbx, r14
    mov rsi, r14
    bl tool_place
    LA rcx, run_pos
    str rax, [rcx, r12, lsl #3]
    cmn rax, #1
    b.ne 11f
    mov r13d, #1
11: add r12, r12, #1
    cmp r12, #64
    b.hs 2f
    mov rsi, r14
    bl js_next
    mov r14, rax
    cbnz r14, 1b
2:  mov r14d, #0                    // messages written
    cbz r13, 5f
3:  cmp r14, r12                    // as sent
    b.hs 9f
    LA rcx, run_msg
    ldr rsi, [rcx, r14, lsl #3]
    bl tool_msg
    add r14, r14, #1
    b 3b
5:  cmp r14, r12                    // by call, results of the same call as sent
    b.hs 9f
    mov rax, #0x7fffffffffffffff
    mov rcx, #-1
    mov edx, #0
    LA r8, run_pos
6:  cmp rdx, r12
    b.hs 7f
    ldr r9, [r8, rdx, lsl #3]
    cmp r9, rax
    b.ge 61f
    mov rax, r9
    mov rcx, rdx
61: add rdx, rdx, #1
    b 6b
7:  mov rax, #0x7fffffffffffffff
    str rax, [r8, rcx, lsl #3]
    LA r8, run_msg
    ldr rsi, [r8, rcx, lsl #3]
    bl tool_msg
    add r14, r14, #1
    b 5b
9:  POP r14
    POP r13
    POP r12
    POP x30
    ret

# Which call of last_calls does the tool message rsi answer?  -> rax = its index among
# the calls that have an id, or -1 when the message has content that is not text, no
# tool_call_id, or one that no call has.  The ids are listed once per assistant message
# (call_ids); with more than 256 of them no result is placed.
# Clobbers all caller-saved registers.
tool_place:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rsi
    LA rdi, k_content
    bl js_get
    cbz rax, 3f
    ldrb t0w, [rax]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #'"'
    b.eq 3f
    uxtb t0w, ecx
    cmp t0w, #'n'
    b.eq 3f
    uxtb t0w, ecx
    cmp t0w, #'['
    b.ne 8f
    mov rsi, rax                    // parts: strings and {"type": "text"} only
    bl js_first
1:  mov r12, rax
    cbz r12, 3f
    ldrb t0w, [r12]
    cmp t0w, #'"'
    b.eq 2f
    mov rsi, r12
    LA rdi, k_type
    bl js_get
    cbz rax, 8f
    mov rsi, rax
    LA rdi, k_text
    bl js_is_str
    b.ne 8f
2:  mov rsi, r12
    bl js_next
    b 1b
3:  mov rsi, rbx
    LA rdi, k_tool_call_id
    bl js_get
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 8f
    mov rbx, rax                    // the id to find
    adrp t1, call_n
    ldr t0, [t1, :lo12:call_n]
    cmn t0, #1
    b.ne 5f
    adrp t0, last_calls             // list the ids
    ldr rsi, [t0, :lo12:last_calls]
    bl js_first
    mov r12, rax
    mov r13d, #0
4:  cbz r12, 41f
    mov rsi, r12
    LA rdi, k_id
    bl js_get                       // 0 for a call that is not an object
    cbz rax, 6f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 6f
    cmp r13, #256
    b.hs 42f
    LA rcx, call_ids
    str rax, [rcx, r13, lsl #3]
    add r13, r13, #1
6:  mov rsi, r12
    bl js_next
    mov r12, rax
    b 4b
42: mov r13, #-2
41: adrp t0, call_n
    str r13, [t0, :lo12:call_n]
5:  mov r13d, #0
51: adrp t1, call_n                 // (signed: -2 ends at once)
    ldr t0, [t1, :lo12:call_n]
    cmp r13, t0
    b.ge 8f
    LA rcx, call_ids
    ldr rsi, [rcx, r13, lsl #3]
    mov rdi, rbx
    bl val_same
    b.eq 7f
    add r13, r13, #1
    b 51b
7:  mov rax, r13
    b 9f
8:  mov rax, #-1
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# ZF set when the JSON values rsi and rdi read the same as text: the inside of a string,
# or the characters of another value.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
val_same:
    PUSH x30
    PUSH rdi
    bl 5f
    mov r8, rsi
    mov r9, rdx
    POP rsi
    bl 5f
    cmp rdx, r9
    b.ne 2f
    mov ecx, #0
1:  cmp rcx, rdx
    b.eq 2f                         // ZF set: all the same
    ldrb t0w, [rsi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    ldrb t1w, [r8, rcx]
    cmp t0w, t1w
    b.ne 2f
    add rcx, rcx, #1
    b 1b
2:  POP x30
    ret
5:  PUSH x30
    PUSH rsi                        // rsi = value -> rsi = its text, rdx = the length
    bl js_skip
    POP rsi
    mov rdx, rax
    sub rdx, rdx, rsi
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 6f
    add rsi, rsi, #1
    subs rdx, rdx, #2
    b.pl 6f
    mov edx, #0
6:  POP x30
    ret

# Tokenize pbuf (ending at r15) into ids -> rax = n_ids.  Clobbers all caller-saved registers.
prompt_tokens:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    adrp t0, pbuf
    ldr r12, [t0, :lo12:pbuf]
    adrp t0, ids
    ldr r13, [t0, :lo12:ids]
    movz rbx, #0x8                  // more ids than the context holds are not needed
    movk rbx, #0x4, lsl #16
1:  cmp r12, r15
    b.hs 9f
    mov rsi, r12                    // text up to the next special token
2:  cmp rsi, r15
    b.hs 3f
    ldrb t0w, [rsi]
    cmp t0w, #0xff
    b.eq 3f
    add rsi, rsi, #1
    b 2b
3:  mov rdx, rsi
    subs rdx, rdx, r12
    b.eq 4f
    PUSH rsi
    mov rsi, r12
    mov rdi, r13
    mov rcx, rbx
    bl tok_run                      // tok_encode, with a word on blanks (zzspm.s)
    add r13, r13, rax, lsl #2
    sub rbx, rbx, rax
    POP rsi
4:  mov r12, rsi
    cmp r12, r15
    b.hs 9f
    cbz rbx, 5f
    ldr eax, [r12, #1]
    adrp t1, n_vocab
    ldr t0, [t1, :lo12:n_vocab]
    cmp rax, t0
    b.hs 5f
    str eax, [r13]
    add r13, r13, #4
    sub rbx, rbx, #1
5:  add r12, r12, #5
    b 1b
9:  mov rax, r13
    adrp t1, ids
    ldr t0, [t1, :lo12:ids]
    sub rax, rax, t0
    lsr rax, rax, #2
    adrp t0, n_ids
    str rax, [t0, :lo12:n_ids]
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# ---- answer ----

# Start of a stream chunk, up to the opening of "delta".
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
sse_begin:
    PUSH x30
    LA rsi, lit21
    bl rb_id                        // with the id of the request (zreq.s)
    adrp t0, created
    ldr rax, [t0, :lo12:created]
    bl rb_u64
    LA rsi, lit22
    bl dnc_model                    // rb_cstr, with the name of the model that runs
    POP x30
    ret

# End of a stream chunk and send.  rsi = finish reason (zero-terminated) or 0.
# Clobbers all caller-saved registers.
sse_end:
    PUSH x30
    PUSH rsi
    LA rsi, lit23
    bl rb_cstr
    POP rsi
    cbnz rsi, 1f
    LA rsi, lit24
    bl rb_cstr
    b 2f
1:  PUSH rsi
    LA rsi, lit25
    bl rb_cstr
    POP rsi
    bl rb_cstr
    LA rsi, lit26
    bl rb_cstr
2:  LA rsi, lit27
    bl rb_cstr
    b .Lrb_send_in

# rsi = start, rdx = end of UTF-8 text -> rdx = its end without a character whose last
# bytes are missing.  Clobbers rax, rcx, r8.
utf8_cut:
    mov ecx, #1
1:  mov rax, rdx
    sub rax, rax, rcx
    cmp rax, rsi
    b.lo 3f
    ldrb eax, [rax]
    cmp eax, #0x80
    b.lo 3f                         // ASCII: complete
    cmp eax, #0xc0
    b.hs 2f
    add ecx, ecx, #1                // continuation byte: look further back
    cmp ecx, #4
    b.ls 1b
    b 3f
2:  mov r8d, #2                     // lead byte: bytes its character needs
    cmp eax, #0xe0
    b.lo 21f
    add r8d, r8d, #1
    cmp eax, #0xf0
    b.lo 21f
    add r8d, r8d, #1
21: cmp r8d, ecx
    b.ls 3f
    sub rdx, rdx, rcx
3:  ret

# Send the content that is complete UTF-8 and not sent yet (stream only).
# Clobbers all caller-saved registers.
flush_content:
    PUSH x30
.Lflush_content_in:
    adrp t1, f_stream
    ldr t0, [t1, :lo12:f_stream]
    cbz t0, 9f
    adrp t0, ct_p
    ldr rdx, [t0, :lo12:ct_p]
    adrp t0, ct_sent
    ldr rsi, [t0, :lo12:ct_sent]
    adrp t1, stop_hold              // and what may be the start of a stop string
    ldr t0, [t1, :lo12:stop_hold]
    sub rdx, rdx, t0
    cmp rdx, rsi
    b.ls 9f
    bl utf8_cut                     // hold back an unfinished character at the end
    cmp rdx, rsi
    b.ls 9f
    PUSH rsi
    PUSH rdx
    bl sse_begin
    adrp t0, fl_lit                 // "content" or "reasoning_content"
    ldr rsi, [t0, :lo12:fl_lit]
    bl rb_cstr
    POP rdx
    POP rsi
    adrp t0, ct_sent
    str rdx, [t0, :lo12:ct_sent]
    sub rdx, rdx, rsi
    bl rb_esc
    LA rsi, lit29
    bl lp_delta                     // rb_cstr, and the logprobs of it (zzlogp.s)
    mov esi, #0
    bl sse_end
9:  POP x30
    ret

# JSON types the tool list of the request allows for a parameter -> eax = bits: 2 object,
# 4 array, 8 number or integer, 16 boolean, 32 null, 64 string (bit = 1 << the kind
# js_valid returns).  All of them when the tool, the parameter or its "type" is not
# there or names no type known here.  r12 = tool name, r13 = its length,
# keybuf = parameter name.  Clobbers all caller-saved registers.
schema_type:
    PUSH x30
    PUSH rbx
    PUSH r14
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tools
    bl js_get
    mov rsi, rax
    bl js_first
    mov rbx, rax
1:  cbz rbx, 8f
    mov rsi, rbx
    LA rdi, k_function
    bl js_get
    cbnz rax, 2f
    mov rax, rbx
2:  PUSH rax
    mov rsi, rax
    LA rdi, k_name
    bl js_get
    POP r9
    cbz rax, 7f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 7f
    mov ecx, #0
3:  cmp rcx, r13
    b.hs 4f
    add t1, rax, rcx
    ldrb t0w, [t1, #1]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    ldrb t1w, [r12, rcx]
    cmp t0w, t1w
    b.ne 7f
    add rcx, rcx, #1
    b 3b
4:  add t1, rax, rcx
    ldrb t0w, [t1, #1]
    cmp t0w, #'"'
    b.ne 7f
    mov rsi, r9                     // the tool: parameters.properties.<key>.type
    LA rdi, k_parameters
    bl js_get
    mov rsi, rax
    LA rdi, k_properties
    bl js_get
    mov rsi, rax
    LA rdi, keybuf
    bl js_get
    mov rsi, rax                    // the schema of the parameter, or 0
    bl ty_of_schema
    b 9f
7:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 1b
8:  mov eax, #0x7e
9:  POP r14
    POP rbx
    POP x30
    ret

# JSON types (see schema_type) the schema at rsi (or 0) allows -> eax: its "type" (a name
# or a list of names), else the kinds of the values of "enum", else that of "const",
# else all.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
ty_of_schema:
    PUSH x30
    PUSH rbx
    PUSH r14
    mov r14, rsi
    LA rdi, k_type
    bl js_get
    cbz rax, 61f
    mov rsi, rax
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.eq 5f
    bl type_bit                     // one type name
    b 6f
61: mov rsi, r14                    // no "type": the types of the values of "enum", or of
    LA rdi, k_enum                  // "const"
    bl js_get
    mov rsi, rax
    bl js_first
    adrp t0, ty_mask
    str wzr, [t0, :lo12:ty_mask]
62: mov rbx, rax
    cbz rbx, 63f
    mov rsi, rbx
    bl kind_bit
    adrp t1, ty_mask
    ldr t0w, [t1, :lo12:ty_mask]
    orr t0w, t0w, eax
    adrp t2, ty_mask
    str t0w, [t2, :lo12:ty_mask]
    mov rsi, rbx
    bl js_next
    b 62b
63: adrp t0, ty_mask
    ldr eax, [t0, :lo12:ty_mask]
    cbnz eax, 9f
    mov rsi, r14
    LA rdi, k_const
    bl js_get
    cbz rax, 8f
    mov rsi, rax
    bl kind_bit
    b 9f
5:  bl js_first                     // a list of type names
    mov r14d, #0
51: mov rbx, rax
    cbz rbx, 52f
    mov rsi, rbx
    bl type_bit
    orr r14d, r14d, eax
    mov rsi, rbx
    bl js_next
    b 51b
52: mov eax, r14d
6:  cbnz eax, 9f
8:  mov eax, #0x7e
9:  POP r14
    POP rbx
    POP x30
    ret

# The table of the tools of the request for the grammar of tool calls (tg_feed in gen.s):
# per tool its name, decoded, and its parameters (the keys of "properties") with the JSON
# types ty_of_schema gives and whether "required" names them.  With tool_choice naming a
# function only that tool.  Nothing when response_format asks for JSON (llama.cpp's
# grammar is then that of the JSON), with tool_choice "none", or when the table does not
# fit (then the calls are sampled freely, and tg_nofit of zreq.s says so).  Clobbers all
# caller-saved registers.
tg_build:
    PUSH x30
    adrp t0, tg_on
    str xzr, [t0, :lo12:tg_on]
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbnz t0, 99f
    adrp t1, ban_id
    ldr t0, [t1, :lo12:ban_id]
    cmn t0, #1
    b.ne 99f
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #32                 // parameters object, current key
    adrp t0, tg_nt
    str xzr, [t0, :lo12:tg_nt]
    adrp t0, tg_np
    str xzr, [t0, :lo12:tg_np]
    adrp t0, tg_nn
    str xzr, [t0, :lo12:tg_nn]
    adrp t0, tg_tab
    ldr r15, [t0, :lo12:tg_tab]
    mov ebp, #0                     // the name tool_choice gives, or 0
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cmp t0, #2
    b.ne 1f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tool_choice
    bl js_get
    mov rsi, rax
    LA rdi, k_function
    bl js_get
    mov rsi, rax
    LA rdi, k_name
    bl js_get
    cbz rax, 90f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 90f
    mov rbp, rax
1:  adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tools
    bl js_get
    mov rsi, rax
    bl js_first
    mov rbx, rax                    // rbx = a tool
2:  cbz rbx, 50f
    mov rsi, rbx                    // {"type": "function", "function": {..}} or the function
    LA rdi, k_function
    bl js_get
    cbnz rax, 3f
    mov rax, rbx
3:  mov r12, rax
    mov rsi, r12
    LA rdi, k_name
    bl js_get
    cbz rax, 40f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 40f
    mov r13, rax
    mov rsi, rax
    bl str_end
    sub rax, rax, r13               // the name as written, with its quotes
    cmp rax, #512
    b.hs tg_nofit                   // (zreq.s: a line, then as from 90)
    cbz rbp, 5f
    mov ecx, #0                     // the tool tool_choice names?
4:  ldrb t0w, [r13, rcx]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    ldrb t1w, [rbp, rcx]
    cmp t0w, t1w
    b.ne 40f
    add rcx, rcx, #1
    cmp rcx, rax
    b.lo 4b
5:  adrp t0, tg_nt
    ldr r14, [t0, :lo12:tg_nt]
    cmp r14, #TG_TMAX
    b.hs tg_nofit
    adrp t0, tg_nn
    ldr rdi, [t0, :lo12:tg_nn]
    add rdi, rdi, rax
    cmp rdi, #65536
    b.hi tg_nofit
    lsl r14, r14, #5
    add r14, r14, r15               // r14 = its entry
    adrp t0, tg_nn
    ldr rax, [t0, :lo12:tg_nn]
    str eax, [r14]
    add rdi, r15, rax
    add rdi, rdi, #40960
    mov rsi, r13
    bl js_str
    sub rdi, rdi, r15
    sub rdi, rdi, #40960
    mov rax, rdi
    ldr t0w, [r14]
    sub eax, eax, t0w
    str eax, [r14, #4]
    adrp t0, tg_nn
    str rdi, [t0, :lo12:tg_nn]
    adrp t0, tg_np
    ldr rax, [t0, :lo12:tg_np]
    str eax, [r14, #8]
    str wzr, [r14, #12]
    str xzr, [r14, #16]
    mov rsi, r12                    // its parameters
    LA rdi, k_parameters
    bl js_get
    str rax, [sp]
    mov rsi, rax
    LA rdi, k_properties
    bl js_get
    cbz rax, 30f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 30f
    mov rsi, rax
    bl js_obj_first
10: cbz rax, 30f
    str rax, [sp, #8]               // a key
    adrp t1, tg_np
    ldr t0, [t1, :lo12:tg_np]
    cmp t0, #TG_PMAX
    b.hs tg_nofit
    ldr t0w, [r14, #12]
    cmp t0w, #64
    b.hs tg_nofit
    mov r13, rax
    mov rsi, rax
    bl str_end
    sub rax, rax, r13
    cmp rax, #250
    b.hs tg_nofit
    adrp t0, tg_nn
    ldr rdi, [t0, :lo12:tg_nn]
    add rdi, rdi, rax
    cmp rdi, #65536
    b.hi tg_nofit
    LA rdi, keybuf                  // the key as written, for js_is_str
    add rsi, r13, #1
    sub rcx, rax, #2
    REP_MOVSB
    strb wzr, [rdi]
    adrp t0, tg_np                  // r13 = the parameter's entry
    ldr r13, [t0, :lo12:tg_np]
    lsl r13, r13, #4
    add r13, r15, r13
    add r13, r13, #8192
    adrp t0, tg_nn
    ldr rax, [t0, :lo12:tg_nn]
    str eax, [r13]
    add rdi, r15, rax
    add rdi, rdi, #40960
    ldr rsi, [sp, #8]
    bl js_str
    sub rdi, rdi, r15
    sub rdi, rdi, #40960
    mov rax, rdi
    ldr t0w, [r13]
    sub eax, eax, t0w
    str eax, [r13, #4]
    adrp t0, tg_nn
    str rdi, [t0, :lo12:tg_nn]
    ldr rsi, [sp, #8]               // its types
    bl js_obj_val
    mov rsi, rax
    bl ty_of_schema
    str eax, [r13, #8]
    str wzr, [r13, #12]
    ldr rsi, [sp]                   // required?
    LA rdi, k_required
    bl js_get
    mov rsi, rax
    bl js_first
11: cbz rax, 13f
    str rax, [sp, #16]
    mov rsi, rax
    LA rdi, keybuf
    bl js_is_str
    b.eq 12f
    ldr rsi, [sp, #16]
    bl js_next
    b 11b
12: mov t0w, #1
    str t0w, [r13, #12]
    ldr ecx, [r14, #12]
    mov eax, #1
    lsl rax, rax, rcx
    ldr t0, [r14, #16]
    orr t0, t0, rax
    str t0, [r14, #16]
13: ldr t0w, [r14, #12]
    add t0w, t0w, #1
    str t0w, [r14, #12]
    adrp t1, tg_np
    ldr t0, [t1, :lo12:tg_np]
    add t0, t0, #1
    adrp t2, tg_np
    str t0, [t2, :lo12:tg_np]
    ldr rsi, [sp, #8]               // the next key
    bl js_obj_val
    mov rsi, rax
    bl js_obj_next
    b 10b
30: adrp t1, tg_nt
    ldr t0, [t1, :lo12:tg_nt]
    add t0, t0, #1
    adrp t2, tg_nt
    str t0, [t2, :lo12:tg_nt]
40: mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 2b
50: adrp t1, tg_nt
    ldr t0, [t1, :lo12:tg_nt]
    cbz t0, 90f
    mov t0, #1
    adrp t1, tg_on
    str t0, [t1, :lo12:tg_on]
    mov eax, #0
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cmp t0, #0
    cset t0w, ne
    bfi rax, t0, #0, #8
    adrp t0, tg_min
    str rax, [t0, :lo12:tg_min]
    mov t0, #1                      // further calls, unless the request says otherwise
    adrp t1, tg_par
    str t0, [t1, :lo12:tg_par]
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_parallel
    bl js_get
    cbz rax, 51f
    ldrb t0w, [rax]
    cmp t0w, #'f'
    b.ne 51f
    adrp t0, tg_par
    str xzr, [t0, :lo12:tg_par]
51: adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    adrp t0, jc_end1
    str rax, [t0, :lo12:jc_end1]
    adrp t0, id_eot
    ldr eax, [t0, :lo12:id_eot]
    adrp t0, jc_end2
    str rax, [t0, :lo12:jc_end2]
    adrp t0, id_im_start            // the special tokens are the last ids of the vocabulary
    ldr eax, [t0, :lo12:id_im_start]
    adrp t0, id_im_end
    ldr ecx, [t0, :lo12:id_im_end]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_eot
    ldr ecx, [t0, :lo12:id_eot]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_think
    ldr ecx, [t0, :lo12:id_think]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_ethink
    ldr ecx, [t0, :lo12:id_ethink]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_tc
    ldr ecx, [t0, :lo12:id_tc]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_etc
    ldr ecx, [t0, :lo12:id_etc]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, jc_spec
    str rax, [t0, :lo12:jc_spec]
    bl tg_reset
90: add sp, sp, #32
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
99: POP x30
    ret

# The bit (see schema_type) of the type of the JSON value at rsi -> eax.  Clobbers nothing else.
kind_bit:
    ldrb eax, [rsi]
    cmp eax, #'"'
    b.ne 1f
    mov eax, #64
    ret
1:  cmp eax, #'{'
    b.ne 2f
    mov eax, #2
    ret
2:  cmp eax, #'['
    b.ne 3f
    mov eax, #4
    ret
3:  cmp eax, #'t'
    b.eq 4f
    cmp eax, #'f'
    b.ne 5f
4:  mov eax, #16
    ret
5:  cmp eax, #'n'
    b.ne 6f
    mov eax, #32
    ret
6:  mov eax, #8
    ret

# The bit of the type name in the JSON string at rsi (see schema_type) -> eax, 0 for another value.
# Clobbers rcx, rdx, rdi.
type_bit:
    PUSH x30
    LA rdx, ty_names
1:  ldrb eax, [rdx]                 // entries: bit, zero-terminated name
    cbz eax, 3f
    add rdi, rdx, #1
    PUSH rax
    bl js_is_str
    POP rax
    b.eq 3f
2:  add rdx, rdx, #1                // next entry
    ldrb t0w, [rdx]
    cbnz t0w, 2b
    add rdx, rdx, #1
    b 1b
3:  POP x30
    ret

# The model closed a tool call: parse the captured text
# <function=NAME> <parameter=KEY> VALUE </parameter> ... </function>
# into a tool_calls object, send it (stream) and keep it for the final document.
# Clobbers all caller-saved registers.
tool_finish:
    PUSH x30
.Ltool_finish_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    adrp t0, cap_p
    ldr rdx, [t0, :lo12:cap_p]
    strb wzr, [rdx]
    LA rdi, m_function
    bl dh_find                      // (mem_find, but for the small models: zztool.s)
    cbz rax, 90f
    add r12, rax, #10               // name
    mov rbx, r12
1:  ldrb t0w, [rbx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 90f
    uxtb t0w, eax
    cmp t0w, #'>'
    b.eq 2f
    add rbx, rbx, #1
    b 1b
2:  mov r13, rbx
    sub r13, r13, r12               // name length
    add rbx, rbx, #1                // cursor in the captured text
    adrp t0, argj
    ldr r14, [t0, :lo12:argj]
    mov t0w, #'{'
    strb t0w, [r14]
    add r14, r14, #1
    mov r15d, #0                    // parameters so far
3:  mov rsi, rbx
    adrp t0, cap_p
    ldr rdx, [t0, :lo12:cap_p]
    LA rdi, m_parameter
    bl mem_find
    cbz rax, 20f
    add rsi, rax, #11               // key
    LA rdi, keybuf
    mov ecx, #0
4:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 20f
    uxtb t0w, eax
    cmp t0w, #'>'
    b.eq 5f
    cmp ecx, #250
    b.hs 41f
    strb eax, [rdi, rcx]
    add ecx, ecx, #1
41: add rsi, rsi, #1
    b 4b
5:  strb wzr, [rdi, rcx]
    add rbx, rsi, #1                // value
    ldrb t0w, [rbx]
    cmp t0w, #10
    b.ne 6f
    add rbx, rbx, #1
6:  mov rsi, rbx
    adrp t0, cap_p
    ldr rdx, [t0, :lo12:cap_p]
    LA rdi, m_eparameter
    bl dh_vend                      // (mem_find, but for the small models: zztool.s)
    cbnz rax, 7f
    adrp t0, cap_p
    ldr rax, [t0, :lo12:cap_p]
7:  PUSH rax                        // where the scan continues
    cmp rax, rbx
    b.ls 8f
    ldrb t0w, [rax, #-1]
    cmp t0w, #10
    b.ne 8f
    sub rax, rax, #1
8:  PUSH rax                        // end of the value
    ldrb ecx, [rax]
    PUSH rcx
    strb wzr, [rax]
    cbz r15, 9f
    mov t0w, #','
    strb t0w, [r14]
    add r14, r14, #1
9:  add r15, r15, #1
    mov t0w, #'"'
    strb t0w, [r14]
    add r14, r14, #1
    LA rsi, keybuf
    bl cstr_len
    mov rdi, r14
    bl js_esc
    mov r14, rdi
    mov t0w, #0x3a22                // '":'
    strh t0w, [r14]
    add r14, r14, #2
    bl dh_type                      // the value is sent as JSON when it is a JSON value
    adrp t0, ty_mask                // of a type the schema allows, else as a string
    str eax, [t0, :lo12:ty_mask]
    cmp eax, #64
    b.eq 11f                        // the schema allows strings only
    mov rsi, rbx
    bl js_valid
    cbz eax, 11f                    // not JSON
    adrp t0, ty_mask
    ldr edx, [t0, :lo12:ty_mask]
    tbz edx, #6, 100f               // the schema allows no string: any JSON as it is
    cmp eax, #6
    b.eq 11f                        // quoted text for a parameter that may be a string
    lsr t0w, edx, eax
    tbz t0w, #0, 11f
100:
    mov rsi, rbx
10: ldrb eax, [rsi]
    cbz eax, 12f
    strb eax, [r14]
    add rsi, rsi, #1
    add r14, r14, #1
    b 10b
11: mov t0w, #'"'
    strb t0w, [r14]
    add r14, r14, #1
    mov rsi, rbx
    ldr rdx, [sp, #16]
    sub rdx, rdx, rbx
    mov rdi, r14
    bl js_esc
    mov r14, rdi
    mov t0w, #'"'
    strb t0w, [r14]
    add r14, r14, #1
12: POP rcx
    POP rax
    strb ecx, [rax]
    POP rbx
    add rbx, rbx, #12               // after "</parameter>" (or past the end)
    adrp t1, cap_p
    ldr t0, [t1, :lo12:cap_p]
    cmp rbx, t0
    b.lo 3b
tf_emit:
20: mov t0w, #'}'
    strb t0w, [r14]
    add r14, r14, #1
    adrp t0, tmp                    // the object without its braces, in tmp
    ldr rbx, [t0, :lo12:tmp]
    mov rdi, rbx
    LA rsi, j_tc_id
    bl mt_idhead                    // cpy_cstr, but for Mistral's (zzmtool.s)
    adrp t0, call_ctr
    ldr rax, [t0, :lo12:call_ctr]
    add rax, rax, #1
    adrp t0, call_ctr
    str rax, [t0, :lo12:call_ctr]
    adrp t1, created
    ldr t0, [t1, :lo12:created]
    add rax, rax, t0
    bl mt_idnum                     // fmt_u64
    LA rsi, j_tc_fn
    bl cpy_cstr
    mov rsi, r12
    mov rdx, r13
    bl js_esc
    LA rsi, j_tc_args
    bl cpy_cstr
    adrp t0, argj
    ldr rsi, [t0, :lo12:argj]
    mov rdx, r14
    sub rdx, rdx, rsi
    bl js_esc
    mov t0w, #0x7d22                // '"}'
    strh t0w, [rdi]
    add rdi, rdi, #2
    mov r14, rdi                    // end of the text in tmp
    adrp t1, f_stream
    ldr t0, [t1, :lo12:f_stream]
    cbz t0, 21f
    bl sse_begin
    LA rsi, lit30
    bl rb_cstr
    adrp t0, n_tc
    ldr rax, [t0, :lo12:n_tc]
    bl rb_u64
    LA rsi, lit31
    bl rb_cstr
    mov rsi, rbx
    mov rdx, r14
    sub rdx, rdx, rbx
    bl rb_mem
    LA rsi, lit32
    bl rb_cstr
    mov esi, #0
    bl sse_end
21: adrp t0, tc_p
    ldr rdi, [t0, :lo12:tc_p]
    adrp t1, n_tc
    ldr t0, [t1, :lo12:n_tc]
    cbz t0, 22f
    mov t0w, #','
    strb t0w, [rdi]
    add rdi, rdi, #1
22: mov t0w, #'{'
    strb t0w, [rdi]
    add rdi, rdi, #1
    mov rsi, rbx
    mov rcx, r14
    sub rcx, rcx, rbx
    REP_MOVSB
    mov t0w, #'}'
    strb t0w, [rdi]
    add rdi, rdi, #1
    adrp t0, tc_p
    str rdi, [t0, :lo12:tc_p]
    adrp t1, n_tc
    ldr t0, [t1, :lo12:n_tc]
    add t0, t0, #1
    adrp t2, n_tc
    str t0, [t2, :lo12:n_tc]
    b 99f
90: adrp t0, cap                    // not a call after all: plain content
    ldr rsi, [t0, :lo12:cap]
    adrp t0, cap_p
    ldr rcx, [t0, :lo12:cap_p]
    sub rcx, rcx, rsi
    adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    REP_MOVSB
    bl tf_text                      // ct_p, and a stop string in it counts (zzchat.s, D128)
99: POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Copy a zero-terminated string from rsi to rdi (rdi advances).  Clobbers rax, rsi.
cpy_cstr:
1:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 2f
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 1b
2:  ret

# One generated token (eax): content, tool-call text, or a tag that is left out.
# Clobbers all caller-saved registers.
take_token:
    PUSH x30
    bl tk_pre                       // cmp eax, [rip+id_tc], unless the token is reasoning (D83)
    b.ne 1f
    bl dh_again                     // flush_content, and what stood in an open call (zztool.s)
    mov t0, #1
    adrp t1, in_tool
    str t0, [t1, :lo12:in_tool]
    adrp t0, ex_t0
    str xzr, [t0, :lo12:ex_t0]
    adrp t0, ex_tk
    str xzr, [t0, :lo12:ex_tk]
    adrp t0, cap
    ldr rax, [t0, :lo12:cap]
    adrp t0, cap_p
    str rax, [t0, :lo12:cap_p]
    POP x30
    ret
1:  adrp t1, id_etc
    ldr t0w, [t1, :lo12:id_etc]
    cmp eax, t0w
    b.ne 2f
    adrp t1, in_tool
    ldr t0, [t1, :lo12:in_tool]
    cbz t0, 9f
    adrp t0, in_tool
    str xzr, [t0, :lo12:in_tool]
    b .Ltool_finish_in
2:  adrp t1, id_think
    ldr t0w, [t1, :lo12:id_think]
    cmp eax, t0w
    b.eq 9f
    adrp t1, id_ethink
    ldr t0w, [t1, :lo12:id_ethink]
    cmp eax, t0w
    b.eq 9f
    mov edi, eax
    bl tok_piece
    mov rsi, rax
    mov rcx, rdx
    adrp t1, in_tool
    ldr t0, [t1, :lo12:in_tool]
    cbz t0, 3f
    adrp t0, cap_p
    ldr rdi, [t0, :lo12:cap_p]
    add eax, edi, ecx               // (32 bits are enough for the difference, and make room
    adrp t1, cap                    // for the longer jump)
    ldr t0w, [t1, :lo12:cap]
    sub eax, eax, t0w
    mov t0w, #(BUF_SMALL-16)
    cmp eax, t0w
    b.lo 199f                       // the answer ends here (zreq.s)
    POP x30
    b tc_full
199:
    REP_MOVSB
    adrp t0, cap_p
    str rdi, [t0, :lo12:cap_p]
    POP x30
    ret
3:  adrp t1, n_tc                   // white space between tool calls is not content
    ldr t0, [t1, :lo12:n_tc]
    cbz t0, 5f
    mov eax, #0
4:  cmp rax, rcx
    b.hs 9f
    ldrb t0w, [rsi, rax]
    cmp t0w, #' '
    b.hi 5f
    add rax, rax, #1
    b 4b
5:  adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    mov rax, rdi
    adrp t1, content
    ldr t0, [t1, :lo12:content]
    sub rax, rax, t0
    add rax, rax, rcx
    mov t0, #(BUF_BIG-16)
    cmp rax, t0
    b.hs 9f
    REP_MOVSB
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
    bl stop_find
    b .Lflush_content_in
9:  POP x30
    ret

# A stop string in the content?  Then the content ends before it (only what was not sent
# is looked at: stop_hold keeps that much back).  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
stop_find:
    b stop_first                    // zzchat.s: in the order of the text, not of the list (D128)

# "stop" of the request: a string or an array of strings; the first STOP_N that are not
# empty and shorter than STOP_L bytes are used.  Clobbers all caller-saved registers.
req_stop:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov eax, #0
    adrp t0, stop_hit
    str rax, [t0, :lo12:stop_hit]
    adrp t0, stop_hold
    str rax, [t0, :lo12:stop_hold]
    LA rdi, stop_len
    mov ecx, #STOP_N
    REP_STOSQ
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_stop
    bl js_get
    cbz rax, 9f
    mov r12d, #0
    mov r13d, #0                    // 1: an array
    mov rbx, rax
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.eq 2f
    mov r13d, #1
    mov rsi, rax
    bl js_first
    mov rbx, rax
1:  cbz rbx, 9f
    ldrb t0w, [rbx]
    cmp t0w, #'"'
    b.ne 3f
2:  mov rsi, rbx                    // one string: is it short enough as written?
    bl js_skip
    sub rax, rax, rbx
    cmp rax, #STOP_L
    b.hs 3f
    mov rdi, r12
    lsl rdi, rdi, #8
    LA rax, stop_s
    add rdi, rdi, rax
    PUSH rdi
    mov rsi, rbx
    bl js_str
    POP rax
    subs rdi, rdi, rax
    b.eq 3f
    LA rcx, stop_len
    str rdi, [rcx, r12, lsl #3]
    sub rdi, rdi, #1
    adrp t1, stop_hold
    ldr t0, [t1, :lo12:stop_hold]
    cmp rdi, t0
    b.ls 21f
    adrp t0, stop_hold
    str rdi, [t0, :lo12:stop_hold]
21: add r12, r12, #1
    cmp r12, #STOP_N
    b.hs 9f
3:  cbz r13d, 9f
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 1b
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# "tool_choice" of the request.  "none": the request is treated as one without tools (its
# "tools" key is made unreadable).  "required", or a function by name: the answer is made
# to begin with a tool call (force_tool).  Clobbers all caller-saved registers.
# "response_format" of the request: with the type "json_object" or "json_schema" the
# answer is one JSON object (jc_on in gen.s), or what its schema says (zzzschema.s).  Then the model
# cannot open a tool call either.  Clobbers all caller-saved registers.
req_format:
    PUSH x30
    adrp t0, jc_on
    str xzr, [t0, :lo12:jc_on]
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_format
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 9f
    mov rsi, rax
    LA rdi, k_type
    bl js_get
    cbz rax, 9f
    PUSH rax
    mov rsi, rax
    LA rdi, v_json_object
    bl js_is_str
    POP rsi
    b.eq 1f
    LA rdi, v_json_schema
    bl js_is_str
    b.ne 9f
1:  mov t0, #1
    adrp t1, jc_on
    str t0, [t1, :lo12:jc_on]
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    adrp t0, jc_end1
    str rax, [t0, :lo12:jc_end1]
    adrp t0, id_eot
    ldr eax, [t0, :lo12:id_eot]
    adrp t0, jc_end2
    str rax, [t0, :lo12:jc_end2]
    adrp t0, id_im_start            // the special tokens are the last ids of the vocabulary
    ldr eax, [t0, :lo12:id_im_start]
    adrp t0, id_im_end
    ldr ecx, [t0, :lo12:id_im_end]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_eot
    ldr ecx, [t0, :lo12:id_eot]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_think
    ldr ecx, [t0, :lo12:id_think]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_ethink
    ldr ecx, [t0, :lo12:id_ethink]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_tc
    ldr ecx, [t0, :lo12:id_tc]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, id_etc
    ldr ecx, [t0, :lo12:id_etc]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    adrp t0, jc_spec
    str rax, [t0, :lo12:jc_spec]
    bl jc_reset
9:  POP x30
    ret

req_tool_choice:
    PUSH x30
    adrp t0, tc_force
    str xzr, [t0, :lo12:tc_force]
    mov t0, #-1
    adrp t1, ban_id
    str t0, [t1, :lo12:ban_id]
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tool_choice
    bl js_get
    cbz rax, 9f
    mov rsi, rax
    LA rdi, v_none
    bl js_is_str
    b.ne 2f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tools
    bl js_get
    cbz rax, 8f
1:  sub rax, rax, #1                // back to the key: its first letter becomes another
    ldr t0w, [rax]                  // "tool"
    movz t1w, #0x6f74
    movk t1w, #0x6c6f, lsl #16
    cmp t0w, t1w
    b.ne 1b
    mov t0w, #'x'
    strb t0w, [rax]
8:  adrp t0, id_tc                  // and the model cannot open a call
    ldr eax, [t0, :lo12:id_tc]
    adrp t0, ban_id
    str rax, [t0, :lo12:ban_id]
    POP x30
    ret
2:  LA rdi, v_required
    bl js_is_str
    b.ne 3f
    mov t0, #1
    adrp t1, tc_force
    str t0, [t1, :lo12:tc_force]
    POP x30
    ret
3:  ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 9f
    mov t0, #2
    adrp t1, tc_force
    str t0, [t1, :lo12:tc_force]
9:  POP x30
    ret

# After the prompt is tokenized: with tool_choice "required" the token <tool_call> is put
# behind the prompt, with a named function also "\n<function=NAME>\n", so that the model
# continues a tool call; the text is in the capture buffer as if the model had written it.
# Without a tool list nothing is done.  Clobbers all caller-saved registers.
force_tool:
    PUSH x30
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cbz t0, 9f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tools
    bl js_get
    cbz rax, 9f
    adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    movz t0, #0xffb0
    movk t0, #0x3, lsl #16
    cmp rax, t0
    b.hs 9f
    adrp t0, ids
    ldr rcx, [t0, :lo12:ids]
    adrp t0, id_tc
    ldr edx, [t0, :lo12:id_tc]
    str edx, [rcx, rax, lsl #2]
    add rax, rax, #1
    adrp t0, n_ids
    str rax, [t0, :lo12:n_ids]
    mov t0, #1
    adrp t1, in_tool
    str t0, [t1, :lo12:in_tool]
    adrp t0, ex_t0
    str xzr, [t0, :lo12:ex_t0]
    adrp t0, ex_tk
    str xzr, [t0, :lo12:ex_tk]
    adrp t0, cap
    ldr rax, [t0, :lo12:cap]
    adrp t0, cap_p
    str rax, [t0, :lo12:cap_p]
    mov edi, #1                     // the grammar of the calls starts after <tool_call>
    bl tg_forced
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cmp t0, #2
    b.ne 9f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tool_choice
    bl js_get
    mov rsi, rax
    LA rdi, k_function
    bl js_get
    cbz rax, 9f
    mov rsi, rax
    LA rdi, k_name
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 9f
    PUSH rbx
    mov rbx, rax
    adrp t0, cap                    // "\n<function=" NAME ">\n"
    ldr rdi, [t0, :lo12:cap]
    LA rsi, ex_start
    bl cpy_cstr
    mov rsi, rbx
    bl js_skip
    sub rax, rax, rbx
    cmp rax, #200
    b.hs 8f
    mov rsi, rbx
    bl js_str
    mov t0w, #0x0a3e                // ">\n"
    strh t0w, [rdi]
    add rdi, rdi, #2
    adrp t0, cap_p
    str rdi, [t0, :lo12:cap_p]
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    mov rdx, rdi
    sub rdx, rdx, rsi
    adrp t0, n_ids
    ldr rdi, [t0, :lo12:n_ids]
    lsl rdi, rdi, #2
    adrp t1, ids
    ldr t0, [t1, :lo12:ids]
    add rdi, rdi, t0
    mov ecx, #64
    bl tok_encode
    adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    add t0, t0, rax
    adrp t2, n_ids
    str t0, [t2, :lo12:n_ids]
    mov edi, #2                     // and after the line that names the function
    bl tg_forced
8:  POP rbx
9:  POP x30
    ret

# ---- drafts for the frame of a tool call ----
# While the model writes a tool call, most of what is not a value is fixed by the tool list
# of the request: "\n<function=", the rest of a name once only one tool can be meant, the
# next required parameter, the closing tags.  tool_expect writes that text for the call
# as far as it is written (cap .. cap_p) and hands its tokens to gen_next (ext_ids), which
# offers them as drafts if the model's next token is the first of them.  The model verifies
# every one, so a wrong guess costs a pass and changes nothing.
# Clobbers all caller-saved registers.
tool_expect:
    PUSH x30
    adrp t0, ext_n
    str xzr, [t0, :lo12:ext_n]
    adrp t1, in_tool
    ldr t0, [t1, :lo12:in_tool]
    cbz t0, 99f
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, cap
    ldr rbx, [t0, :lo12:cap]
    adrp t0, cap_p
    ldr r12, [t0, :lo12:cap_p]
    LA r15, ex_buf                  // the expected text
    mov r14d, #0                    // 1: the token </tool_call> follows it
    LA rdi, m_function              // the last "<function=" of the call
    bl ex_last
    cbnz rax, 10f
    mov rcx, r12                    // none yet: the call must begin "\n<function="
    sub rcx, rcx, rbx
    cmp rcx, #11
    b.hi 90f
    LA rsi, ex_start
    mov eax, #0
1:  cmp rax, rcx
    b.hs 2f
    ldrb t0w, [rbx, rax]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    ldrb t1w, [rsi, rax]
    cmp t0w, t1w
    b.ne 90f
    add rax, rax, #1
    b 1b
2:  add rsi, rsi, rcx
    bl ex_cat
    b 80f
10: add r13, rax, #10               // r13 = start of the name
    mov rax, r13
11: cmp rax, r12
    b.hs 20f
    ldrb t0w, [rax]
    cmp t0w, #'>'
    b.eq 30f
    add rax, rax, #1
    b 11b
20: mov rdx, r12                    // the name is not finished: the one tool it can be
    sub rdx, rdx, r13
    mov r8d, #0                     // tools whose name starts with it
    bl ex_tools
    cbz rax, 90f
21: PUSH rax
    PUSH rdx
    mov rsi, rax
    bl ex_name
    POP rdx
    cbz rax, 23f
    mov rcx, r12
    sub rcx, rcx, r13
    cmp rsi, rcx                    // rsi = length of the tool's name
    b.lo 23f
    mov edi, #0
22: cmp rdi, rcx
    b.hs 24f
    ldrb t0w, [rax, rdi]
    bfi r9, t0, #0, #8
    uxtb t0w, r9d
    ldrb t1w, [r13, rdi]
    cmp t0w, t1w
    b.ne 23f
    add rdi, rdi, #1
    b 22b
24: add r8, r8, #1
    ldr r10, [sp]                   // the tool
    add r11, rax, rcx               // the rest of its name
    mov r9, rsi
    sub r9, r9, rcx
23: POP rsi
    bl js_next
    cbnz rax, 21b
    cmp r8, #1
    b.ne 90f
    mov rsi, r11
    mov rcx, r9
    bl ex_catn
    LA rsi, ex_gtnl
    bl ex_cat
    mov r13, r10
    b 50f
30: mov r9, rax                     // r9 = the '>' after the name: the tool of that name,
    adrp t1, ex_tk                  // looked up once for a call (the search went through
    ldr t0, [t1, :lo12:ex_tk]
    cmp rax, t0
    b.ne 300f                       // the request document for every token of the call)
    adrp t0, ex_tt
    ldr r13, [t0, :lo12:ex_tt]
    b 340f
300:
    bl ex_tools
    cbz rax, 90f
31: PUSH rax
    mov rsi, rax
    bl ex_name
    cbz rax, 33f
    mov rcx, r9
    sub rcx, rcx, r13
    cmp rsi, rcx
    b.ne 33f
    mov edi, #0
32: cmp rdi, rcx
    b.hs 34f
    ldrb t0w, [rax, rdi]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    ldrb t1w, [r13, rdi]
    cmp t0w, t1w
    b.ne 33f
    add rdi, rdi, #1
    b 32b
33: POP rsi
    bl js_next
    cbnz rax, 31b
    b 90f
34: POP r13                         // r13 = the tool; where does the text stand?
    adrp t0, ex_tk
    str r9, [t0, :lo12:ex_tk]
    adrp t0, ex_tt
    str r13, [t0, :lo12:ex_tt]
340:
    add rax, r9, #1
    cmp rax, r12
    b.ne 35f
    LA rsi, ex_nl                   // "<function=NAME>"
    bl ex_cat
    b 50f
35: add rax, r9, #2
    cmp rax, r12
    b.ne 36f
    ldrb t0w, [r9, #1]              // "<function=NAME>\n"
    cmp t0w, #10
    b.eq 50f
36: LA rdi, ex_epar
    bl ex_ends
    b.ne 37f
    LA rsi, ex_nl                   // "... </parameter>"
    bl ex_cat
    b 50f
37: LA rdi, ex_eparnl
    bl ex_ends
    b.eq 50f                        // "... </parameter>\n"
    LA rdi, ex_efun
    bl ex_ends
    b.ne 38f
    LA rsi, ex_nl                   // "... </function>"
    bl ex_cat
    mov r14d, #1
    b 80f
38: LA rdi, ex_efunnl
    bl ex_ends
    b.ne 90f
    mov r14d, #1                    // "... </function>\n"
    b 80f
50: LA rdi, k_function              // the next parameter: the first required one of the tool
    mov rsi, r13                    // (r13) that the call does not have yet, else the end
    bl js_get
    cbz rax, 60f
    mov rsi, rax
    LA rdi, k_parameters
    bl js_get
    cbz rax, 60f
    mov rsi, rax
    LA rdi, k_required
    bl js_get
    cbz rax, 60f
    mov rsi, rax
    bl js_first
51: cbz rax, 60f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 60f
    PUSH rax
    add r8, rax, #1                 // the name, to its closing quote
    mov r9d, #0
52: ldrb t0w, [r8, r9]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    cmp t0w, #'"'
    b.eq 53f
    uxtb t0w, edx
    cmp t0w, #'\\'
    b.eq 59f
    uxtb t0w, edx
    cbz t0w, 59f
    add r9, r9, #1
    cmp r9, #200
    b.lo 52b
    b 59f
53: LA rdi, ex_key                  // "<parameter=NAME>" already in the call?
    LA rsi, m_parameter
    mov ecx, #0
54: ldrb eax, [rsi, rcx]
    cbz eax, 55f
    strb eax, [rdi, rcx]
    add rcx, rcx, #1
    b 54b
55: mov eax, #0
56: cmp rax, r9
    b.hs 57f
    ldrb t0w, [r8, rax]
    bfi rdx, t0, #0, #8
    strb edx, [rdi, rcx]
    add rcx, rcx, #1
    add rax, rax, #1
    b 56b
57: mov t0w, #'>'
    strh t0w, [rdi, rcx]
    bl ex_last
    cbz rax, 58f
    POP rsi
    bl js_next
    b 51b
58: POP rax
    LA rsi, ex_key
    bl ex_cat
    LA rsi, ex_nl
    bl ex_cat
    b 80f
59: POP rax
    b 90f
60: LA rsi, ex_efunnl               // no required parameter is left
    bl ex_cat
    mov r14d, #1
80: LA rsi, ex_buf                  // the tokens of the expected text
    mov rdx, r15
    sub rdx, rdx, rsi
    mov eax, #0
    cbz rdx, 81f
    LA rdi, ext_ids
    mov ecx, #48
    bl tok_encode
81: cbz r14d, 82f
    LA rcx, ext_ids
    adrp t0, id_etc
    ldr edx, [t0, :lo12:id_etc]
    str edx, [rcx, rax, lsl #2]
    add rax, rax, #1
82: adrp t0, ext_n
    str rax, [t0, :lo12:ext_n]
90: POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
99: POP x30
    ret

# Append the zero-terminated text rsi (ex_cat) or rcx bytes at rsi (ex_catn) to the
# expected text (r15), as far as its buffer goes.  Clobbers rax, rcx, rsi.
ex_cat:
    mov ecx, #0
1:  ldrb t0w, [rsi, rcx]
    cbz t0w, ex_catn
    add rcx, rcx, #1
    b 1b
ex_catn:
    LA rax, ex_buf+400
1:  cbz rcx, 2f
    cmp r15, rax
    b.hs 2f
    ldrb eax, [rsi]
    strb eax, [r15]
    LA rax, ex_buf+400
    add rsi, rsi, #1
    add r15, r15, #1
    sub rcx, rcx, #1
    b 1b
2:  ret

# The last place of the zero-terminated text rdi in the call (rbx .. r12) -> rax, or 0.
# Clobbers rcx, rdx, rsi.
ex_last:
    mov ecx, #0
1:  ldrb t0w, [rdi, rcx]
    cbz t0w, 2f
    add rcx, rcx, #1
    b 1b
2:  mov rax, r12
    sub rax, rax, rcx
3:  cmp rax, rbx
    b.lo 6f
    mov esi, #0
4:  cmp rsi, rcx
    b.hs 7f
    ldrb t0w, [rax, rsi]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    ldrb t1w, [rdi, rsi]
    cmp t0w, t1w
    b.ne 5f
    add rsi, rsi, #1
    b 4b
5:  sub rax, rax, #1
    b 3b
6:  mov eax, #0
7:  ret

# ZF set when the call (rbx .. r12) ends with the zero-terminated text rdi.
# Clobbers rax, rcx, rdx, rsi.
ex_ends:
    PUSH x30
    bl ex_last
    cbz rax, 1f
    mov ecx, #0
2:  ldrb t0w, [rdi, rcx]
    cbz t0w, 3f
    add rcx, rcx, #1
    b 2b
3:  add rax, rax, rcx
    cmp rax, r12
    POP x30
    ret
1:  orr eax, eax, #1                // clears ZF
    cmp eax, #0
    POP x30
    ret

# The first tool of the request -> rax (an element of "tools"), or 0.  Clobbers rcx, rdx,
# rsi, rdi, r8 is kept.
ex_tools:
    PUSH x30
    adrp t0, ex_t0
    ldr rax, [t0, :lo12:ex_t0]
    cbnz rax, 2f
    PUSH r8
    PUSH r9
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tools
    bl js_get
    cbz rax, 1f
    mov rsi, rax
    bl js_first
1:  POP r9
    POP r8
    adrp t0, ex_t0
    str rax, [t0, :lo12:ex_t0]
2:  POP x30
    ret

# The name of the tool at rsi -> rax = its first character, rsi = its length; rax = 0 when
# there is none that can be compared as it is written.  Clobbers rcx, rdx, rdi; r8, r9 kept.
ex_name:
    PUSH x30
    PUSH r8
    PUSH r9
    LA rdi, k_function
    bl js_get
    cbz rax, 3f
    mov rsi, rax
    LA rdi, k_name
    bl js_get
    cbz rax, 3f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 2f
    add rax, rax, #1
    mov esi, #0
1:  ldrb t0w, [rax, rsi]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    cmp t0w, #'"'
    b.eq 3f
    uxtb t0w, edx
    cmp t0w, #'\\'
    b.eq 2f
    uxtb t0w, edx
    cbz t0w, 2f
    add rsi, rsi, #1
    cmp rsi, #200
    b.lo 1b
2:  mov eax, #0
3:  POP r9
    POP r8
    POP x30
    ret

# For tests: render the prompt of the request document at rdi -> rax = start, rdx = end
# of the rendered prompt (text, and 0xff + u32 for a special token); empty when it is too
# long.  Clobbers all caller-saved registers.
chat_render:
    PUSH x30
    PUSH r15
    adrp t0, body
    str rdi, [t0, :lo12:body]
    bl render_think
    adrp t0, pbuf
    ldr rax, [t0, :lo12:pbuf]
    mov rdx, r15
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbz t0, 1f
    mov rdx, rax
1:  POP r15
    POP x30
    ret

# For tests: the tool_calls element for the text the model wrote between <tool_call> and
# </tool_call>.  rdi = request document (its tools give the types), rsi = text,
# rdx = its length -> rax = start, rdx = end of the element; empty when the text is not a
# call.  Clobbers all caller-saved registers.
chat_toolcall:
    PUSH x30
    adrp t0, body
    str rdi, [t0, :lo12:body]
    adrp t0, cap
    ldr rdi, [t0, :lo12:cap]
    mov rcx, rdx
    mov t0, #(BUF_SMALL-16)
    cmp rcx, t0
    b.lo 1f
    mov ecx, #(BUF_SMALL-16)
1:  REP_MOVSB
    adrp t0, cap_p
    str rdi, [t0, :lo12:cap_p]
    mov eax, #0
    adrp t0, n_tc
    str rax, [t0, :lo12:n_tc]
    adrp t0, f_stream
    str rax, [t0, :lo12:f_stream]
    adrp t0, call_ctr
    str rax, [t0, :lo12:call_ctr]
    adrp t0, created
    str rax, [t0, :lo12:created]
    adrp t0, tcall
    ldr rax, [t0, :lo12:tcall]
    adrp t0, tc_p
    str rax, [t0, :lo12:tc_p]
    adrp t0, content
    ldr rax, [t0, :lo12:content]
    adrp t0, ct_p
    str rax, [t0, :lo12:ct_p]
    bl tool_finish
    adrp t0, tcall
    ldr rax, [t0, :lo12:tcall]
    adrp t0, tc_p
    ldr rdx, [t0, :lo12:tc_p]
    POP x30
    ret

# Read one sampling number of the request.  rdi = key -> CF clear and xmm0 (float) when
# the request has it as a number.
req_num:
    PUSH x30
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    bl js_get
    cbz rax, 1f
    mov rsi, rax
    ldrb eax, [rsi]
    cmp eax, #'-'
    b.eq 2f
    sub eax, eax, #'0'
    uxtb t0w, eax
    cmp t0w, #9
    b.hi 1f
2:  bl js_num
    fcvt s0, d0
    cmp xzr, xzr
    POP x30
    ret
1:  cmn xzr, xzr
    POP x30
    ret

# Answer a chat completion request.  rdi = the request document ('{', zero-terminated).
# Sends everything to the client socket.  Clobbers all caller-saved registers.
chat_complete:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, body
    str rdi, [t0, :lo12:body]
    bl now_ms
    adrp t0, t_start
    str rax, [t0, :lo12:t_start]
    mov edi, #0
    SYS_TIME
    bl rq_start                     // mov [rip+created], rax; a request that gave way keeps the first (zserve.s)
    mov eax, #0
    adrp t0, in_tool
    str rax, [t0, :lo12:in_tool]
    adrp t0, n_tc
    str rax, [t0, :lo12:n_tc]
    adrp t0, n_new
    str rax, [t0, :lo12:n_new]
    adrp t0, client_gone
    str rax, [t0, :lo12:client_gone]
    adrp t0, content
    ldr rax, [t0, :lo12:content]
    adrp t0, ct_p
    str rax, [t0, :lo12:ct_p]
    adrp t0, ct_sent
    str rax, [t0, :lo12:ct_sent]
    adrp t0, tcall
    ldr rax, [t0, :lo12:tcall]
    adrp t0, tc_p
    str rax, [t0, :lo12:tc_p]
    bl rb_reset
# sampling settings: defaults, then the request
    adrp t0, def_temp
    ldr s0, [t0, :lo12:def_temp]
    adrp t0, smp_temp
    str s0, [t0, :lo12:smp_temp]
    adrp t0, def_top_p
    ldr s0, [t0, :lo12:def_top_p]
    adrp t0, smp_top_p
    str s0, [t0, :lo12:smp_top_p]
    adrp t0, def_min_p
    ldr s0, [t0, :lo12:def_min_p]
    adrp t0, smp_min_p
    str s0, [t0, :lo12:smp_min_p]
    adrp t0, def_top_k
    ldr eax, [t0, :lo12:def_top_k]
    adrp t0, smp_top_k
    str eax, [t0, :lo12:smp_top_k]
    LA rdi, k_temperature
    bl req_num
    b.lo 1f
    adrp t0, smp_temp
    str s0, [t0, :lo12:smp_temp]
1:  LA rdi, k_top_p
    bl req_num
    b.lo 2f
    adrp t0, smp_top_p
    str s0, [t0, :lo12:smp_top_p]
2:  LA rdi, k_min_p
    bl req_num
    b.lo 3f
    adrp t0, smp_min_p
    str s0, [t0, :lo12:smp_min_p]
3:  LA rdi, k_top_k
    bl req_num
    b.lo 4f
    F2I fcvtzs, eax, s0, t0w, t1w
    adrp t0, smp_top_k
    str eax, [t0, :lo12:smp_top_k]
4:  adrp t0, body                   // the seed as an integer, all of its digits
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_seed
    bl js_get
    cbz rax, 5f
    mov rsi, rax
    ldrb eax, [rsi]
    cmp eax, #'-'
    b.eq 41f
    sub eax, eax, #'0'
    uxtb t0w, eax
    cmp t0w, #9
    b.hi 5f
41: bl js_num
    F2I fcvtzs, rax, d0, t0, t1
    movz rcx, #0x7c15
    movk rcx, #0x7f4a, lsl #16
    movk rcx, #0x79b9, lsl #32
    movk rcx, #0x9e37, lsl #48
    mul rax, rax, rcx
    orr rax, rax, #1
    adrp t0, rng
    str rax, [t0, :lo12:rng]
5:  mov t0, #MAX_CTX
    adrp t1, max_new
    str t0, [t1, :lo12:max_new]
    LA rdi, k_max_tokens
    bl req_num
    b.hs 6f
    LA rdi, k_max_completion_tokens
    bl req_num
    b.lo 7f
6:  F2I fcvtzs, rax, s0, t0, t1
    cmp rax, #0
    b.le 7f
    adrp t0, max_new
    str rax, [t0, :lo12:max_new]
7:  bl req_stop
    bl req_tool_choice
    bl req_think                    // req_format, then the reasoning effort (D83)
# Only explicit top-level effort none selects the Hermes fast default.
# Missing effort and explicit temperatures keep standard API behaviour.
    adrp t1, gn_code
    ldr t0w, [t1, :lo12:gn_code]
    cmp t0w, #2
    b.ne .Lchat_temp_ready
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbnz t0w, .Lchat_temp_ready
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_effort
    bl js_get
    cbz rax, .Lchat_temp_ready
    mov rsi, rax
    LA rdi, v_none
    bl js_is_str
    b.ne .Lchat_temp_ready
    LA rdi, k_temperature
    bl req_num
    b.hs .Lchat_temp_ready
    adrp t0, smp_temp
    str wzr, [t0, :lo12:smp_temp]
.Lchat_temp_ready:
    bl sa_build
    adrp t0, f_stream
    str xzr, [t0, :lo12:f_stream]
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_stream
    bl js_get
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'t'
    b.ne 8f
    mov t0, #1
    adrp t1, f_stream
    str t0, [t1, :lo12:f_stream]
8:  adrp t0, f_usage
    str xzr, [t0, :lo12:f_usage]
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_stream_options
    bl js_get
    mov rsi, rax
    LA rdi, k_include_usage
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'t'
    b.ne 9f
    mov t0, #1
    adrp t1, f_usage
    str t0, [t1, :lo12:f_usage]
9:
                                    // the prompt
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_messages
    bl sy_msgs                      // js_get; a decision has none (zzsys.s)
    cbz rax, .Lnomsg
    ldrb t0w, [rax]
    cmp t0w, #'['
    b.ne .Lnomsg
    bl sy_render                    // render_prompt, or the prompt of a decision (zzsys.s)
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ltoolong
    bl lang_prime
    bl prompt_tokens
    bl force_tool
    mov t0, #1                      // the sequences change: see -K
    adrp t1, keep_dirty
    str t0, [t1, :lo12:keep_dirty]
    adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    mov t0, #(MAX_CTX-1)
    cmp rax, t0
    b.hs .Ltoolong
    adrp t0, n_resumed
    str xzr, [t0, :lo12:n_resumed]
100:
    adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    adrp t0, ids                    // tokens the sequence already holds
    ldr rsi, [t0, :lo12:ids]
    LA rdi, seq
    adrp t0, seq_n
    ldr rcx, [t0, :lo12:seq_n]
    cmp rcx, rax
    csel rcx, rax, rcx, hi
    mov ebx, #0
10: cmp rbx, rcx
    b.hs 101f
    ldr edx, [rsi, rbx, lsl #2]
    ldr t0w, [rdi, rbx, lsl #2]
    cmp edx, t0w
    b.ne 101f
    add rbx, rbx, #1
    b 10b
101:
    adrp t0, ids                    // a prompt of another conversation: the current sequence
    ldr rsi, [t0, :lo12:ids]
    adrp t0, n_ids                  // is kept, and a kept one that the prompt continues comes
    ldr rdx, [t0, :lo12:n_ids]
    mov rcx, rbx                    // back (park_switch in gen.s),
    bl sv_switch                    // ... or that of another fiber, after a wait (zserve.s)
    cbz rax, 11f
    adrp t0, park_resumed
    ldr rax, [t0, :lo12:park_resumed]
    adrp t0, n_resumed
    str rax, [t0, :lo12:n_resumed]
# park_load restored any available prompt-end logits.
    b 100b
11: adrp t0, n_shared
    str rbx, [t0, :lo12:n_shared]
    bl rq_save                      // for -L, once a request (zserve.s)
    adrp t0, ids                    // the draft head takes up the prompt's tokens (D57)
    ldr rdi, [t0, :lo12:ids]
    adrp t0, n_ids
    ldr rsi, [t0, :lo12:n_ids]
    bl mtp_follow
    mov r12d, #0                    // a prompt that parts from the sequence inside it, after
    adrp t1, seq_n                  // PIN_MIN tokens and before its own end: a new
    ldr t0, [t1, :lo12:seq_n]
    cmp rbx, t0
    b.hs 110f                       // conversation that shares the beginning of an earlier
    adrp t1, n_ids                  // one. Save the exact common prefix for later turns.
    ldr t0, [t1, :lo12:n_ids]
    cmp rbx, t0
    b.hs 110f
    cmp rbx, #PIN_MIN
    b.lo 110f
    mov r12, rbx
110:
    adrp t1, seq_n                  // the cache must be a prefix of the prompt ...
    ldr t0, [t1, :lo12:seq_n]
    cmp rbx, t0
    b.ne 12f
    adrp t1, n_ids                  // ... and when it is all of it, its logits must be there
    ldr t0, [t1, :lo12:n_ids]
    cmp rbx, t0
    b.lo 13f
    adrp t1, cur_logits
    ldr t0, [t1, :lo12:cur_logits]
    cbnz t0, 13f
12: mov rdi, rbx                    // else back to a checkpoint inside the common part,
    adrp t0, n_ids                  // leaving at least one token to process ...
    ldr rax, [t0, :lo12:n_ids]
    cmp rbx, rax
    b.ne 121f
    adrp t1, pe_pos                 // ... unless this is the prompt of the last request
    ldr t0, [t1, :lo12:pe_pos]
    cmp rbx, t0
    b.eq 122f                       // again: the logits of its end were kept
121:
    sub rax, rax, #1
    cmp rdi, rax
    csel rdi, rax, rdi, hi
122:
    bl pf_same                      // gen_rewind; or the answer that came with this very prompt (zzwith.s)
    mov rbx, rax
    adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    cmp rbx, t0
    b.ne 13f
    adrp t0, pe_logits
    ldr rax, [t0, :lo12:pe_logits]
    adrp t0, cur_logits
    str rax, [t0, :lo12:cur_logits]
13: bl rq_cached                    // mov [rip+n_cached], rbx; without a request's own work (zserve.s)
    bl sy_pin                       // mov qword ptr [rip+pe_pos], 0: the kept logits belong to the
    cbnz r12, .Lpin_found
# The template emits tools before the system message. Find the first
# substantial boundary beyond the restored prefix, even on a partial hit.
    adrp t0, n_ids
    ldr rcx, [t0, :lo12:n_ids]
    cmp rcx, #256
    b.ls 131f
    adrp t0, ids
    ldr rsi, [t0, :lo12:ids]
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    mov r12d, #256
.Lpin_scan:
    ldr t0w, [rsi, r12, lsl #2]
    cmp t0w, eax
    b.eq .Lpin_boundary
    add r12, r12, #1
    cmp r12, rcx
    b.lo .Lpin_scan
    b 131f
.Lpin_boundary:
    cmp r12, rbx
    b.ls 131f
    sub rcx, rcx, r12
    cmp rcx, #10                    // skip the final generation marker
    b.lo 131f
.Lpin_found:
    cmp rbx, r12                    // the cache went back to a point after it: that
    b.hi 133f                       // checkpoint is pinned instead
    adrp t0, ids                    // the prompt up to that point, a checkpoint there, pinned
    ldr rsi, [t0, :lo12:ids]
    add rsi, rsi, rbx, lsl #2       // (ck_pin0, zzsys.s), then the rest
    mov rdx, r12
    subs rdx, rdx, rbx
    b.eq 132f
    bl gen_feed
    cmp rax, #1
    b.eq .Lgone
132:
    bl ck_take
    bl ck_pin0
    mov rbx, r12
    b 131f
133:
    bl ck_pin0
131:
    adrp t0, ids
    ldr rsi, [t0, :lo12:ids]
    add rsi, rsi, rbx, lsl #2
    adrp t0, n_ids
    ldr rdx, [t0, :lo12:n_ids]
    subs rdx, rdx, rbx
    b.eq 14f
    bl pf_feed                      // gen_feed; a short answer may come with the last batch (zzwith.s)
    cmp rax, #1
    b.eq .Lgone                     // the client left while the prompt was processed
14: bl pf_ckend                     // ck_end: the end of the prompt, where the next request most likely continues or parts
    adrp t0, cur_logits             // and its logits, for the same prompt asked again
    ldr rsi, [t0, :lo12:cur_logits]
    adrp t0, pe_logits
    ldr rdi, [t0, :lo12:pe_logits]
    cmp rsi, rdi
    b.eq 141f
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
    REP_MOVSD
141:
    adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    adrp t0, pe_pos
    str rax, [t0, :lo12:pe_pos]
chat_answer:
                                    // (from here on for the models of zzchat.s too)
    bl sy_stop                      // now_ms; a decision ends here (zzsys.s)
    adrp t0, t_prompt
    str rax, [t0, :lo12:t_prompt]
    adrp t1, f_stream
    ldr t0, [t1, :lo12:f_stream]
    cbz t0, 15f
    LA rsi, lit33
    bl ka_head                      // rb_cstr, unless the head was sent before (zserve.s)
    bl sse_begin
    LA rsi, lit34
    bl rb_cstr
    mov esi, #0
    bl sse_end
15: LA rax, fr_length
    adrp t0, finish
    str rax, [t0, :lo12:finish]
    bl dnc_begin                    // gen_begin
16: adrp t0, n_new                  // generation
    ldr rax, [t0, :lo12:n_new]
    adrp t1, max_new
    ldr t0, [t1, :lo12:max_new]
    cmp rax, t0
    b.hs 19f
    adrp t0, ct_p                   // the answer buffers have an end too
    ldr rax, [t0, :lo12:ct_p]
    adrp t1, content
    ldr t0, [t1, :lo12:content]
    sub rax, rax, t0
    cmp rax, #8388608
    b.hs 19f
    adrp t0, tc_p
    ldr rax, [t0, :lo12:tc_p]
    adrp t1, tcall
    ldr t0, [t1, :lo12:tcall]
    sub rax, rax, t0
    cmp rax, #8388608
    b.hs 19f
    bl dh_expect
    adrp t0, id_im_end
    ldr edi, [t0, :lo12:id_im_end]
    adrp t0, id_eot
    ldr esi, [t0, :lo12:id_eot]
    bl dnc_next                     // gen_next
    cmn rax, #1
    b.eq 19f                        // context full
    adrp t1, id_im_end
    ldr t0w, [t1, :lo12:id_im_end]
    cmp eax, t0w
    b.eq 18f
    adrp t1, id_eot
    ldr t0w, [t1, :lo12:id_eot]
    cmp eax, t0w
    b.eq 18f
    adrp t1, n_new
    ldr t0, [t1, :lo12:n_new]
    add t0, t0, #1
    adrp t2, n_new
    str t0, [t2, :lo12:n_new]
    bl lp_take                      // take_token (zzlogp.s)
    adrp t1, stop_hit
    ldr t0, [t1, :lo12:stop_hit]
    cbnz t0, 18f
    bl client_check                 // nobody to answer: stop
    cbz rax, 16b
    b 19f
18: LA rax, fr_stop
    adrp t0, finish
    str rax, [t0, :lo12:finish]
19: adrp t1, in_tool                // an unclosed tool call is closed here
    ldr t0, [t1, :lo12:in_tool]
    cbz t0, 20f
    adrp t0, in_tool
    str xzr, [t0, :lo12:in_tool]
    bl tool_finish
20: adrp t1, n_tc
    ldr t0, [t1, :lo12:n_tc]
    cbz t0, 21f
    LA rax, fr_tool_calls
    adrp t0, finish
    str rax, [t0, :lo12:finish]
21: bl gen_done                     // stop_hold 0; no content when the answer ended in its reasoning (D83)
    bl rq_end                       // "length" when a tool call was cut (zreq.s)
    adrp t1, f_stream
    ldr t0, [t1, :lo12:f_stream]
    cbz t0, 30f
    bl flush_content
    bl sse_begin
    adrp t0, finish
    ldr rsi, [t0, :lo12:finish]
    bl sse_end
    adrp t1, f_usage
    ldr t0, [t1, :lo12:f_usage]
    cbz t0, 22f
    LA rsi, lit35
    bl rb_id
    adrp t0, created
    ldr rax, [t0, :lo12:created]
    bl rb_u64
    LA rsi, lit36
    bl dnc_model
    bl rb_usage
    LA rsi, lit37
    bl rb_cstr
22: LA rsi, lit38
    bl rb_cstr
    bl rb_send
    b .Ldone
30: LA rsi, lit39
    bl rb_id
    adrp t0, created
    ldr rax, [t0, :lo12:created]
    bl rb_u64
    LA rsi, lit40
    bl dnc_model
    adrp t0, ct_split               // the content: behind the reasoning
    ldr rsi, [t0, :lo12:ct_split]
    adrp t0, ct_p
    ldr rdx, [t0, :lo12:ct_p]
    bl utf8_cut                     // an answer cut inside a character ends before it
    subs rdx, rdx, rsi
    b.ne 31f
    adrp t1, n_tc
    ldr t0, [t1, :lo12:n_tc]
    cbz t0, 31f
    LA rsi, lit41
    bl rb_cstr
    b 32f
31: PUSH rsi
    PUSH rdx
    LA rsi, lit42
    bl rb_cstr
    POP rdx
    POP rsi
    bl rb_esc
    LA rsi, lit43
    bl rb_cstr
32: adrp t1, n_tc
    ldr t0, [t1, :lo12:n_tc]
    cbz t0, 33f
    LA rsi, lit44
    bl rb_cstr
    adrp t0, tcall
    ldr rsi, [t0, :lo12:tcall]
    adrp t0, tc_p
    ldr rdx, [t0, :lo12:tc_p]
    sub rdx, rdx, rsi
    bl rb_mem
    LA rsi, lit45
    bl rb_cstr
33: bl rb_tail                      // the reasoning, then lit46 (D83)
    adrp t0, finish
    ldr rsi, [t0, :lo12:finish]
    bl rb_cstr
    LA rsi, lit47
    bl rb_cstr
    bl rb_usage
    LA rsi, lit48
    bl rb_cstr
    LA rdi, st_200
    bl http_reply
    b .Ldone
.Lgone:
    adrp t1, yielded                // it gave way (feed_check in http.s) and runs again: no
    ldr t0, [t1, :lo12:yielded]
    cbnz t0, 1f                     // log line yet
    bl now_ms
    adrp t0, t_prompt
    str rax, [t0, :lo12:t_prompt]
.Ldone:
    bl log_request
1:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Lnomsg:
    bl rb_reset
    LA rsi, lit63
    bl rb_cstr
    b 1f
.Ltoolong:
    bl rb_reset
    LA rsi, lit49
    bl rb_cstr
1:  LA rdi, st_400
    bl http_reply
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# "usage":{...} of the current request.
rb_usage:
    PUSH x30
    LA rsi, lit50
    bl rb_cstr
    adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    bl rb_u64
    LA rsi, lit51
    bl rb_cstr
    adrp t0, n_new
    ldr rax, [t0, :lo12:n_new]
    bl rb_u64
    LA rsi, lit52
    bl rb_cstr
    adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    adrp t1, n_new
    ldr t0, [t1, :lo12:n_new]
    add rax, rax, t0
    bl rb_u64
    LA rsi, lit53
    bl rb_cstr
    adrp t0, n_cached
    ldr rax, [t0, :lo12:n_cached]
    bl rb_u64
    LA rsi, lit54
    bl rb_cstr
    POP x30
    ret

# -L: the code that stood here is zr_save of zreq.s.  The filling keeps what follows in its
# place; it held one system call and then six, of SYSC bytes each.
.equ SYSC, 2
req_save:
req_file:

# One line per request on stderr: token counts and times.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r11.
log_request:
    PUSH x30
    bl now_ms
    mov r8, rax
    adrp t1, t_prompt               // generation ms
    ldr t0, [t1, :lo12:t_prompt]
    sub r8, r8, t0
    PUSH r8
    bl rb_reset
    LA rsi, lit55
    bl rb_cstr
    adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
    bl rb_u64
    LA rsi, lit56
    bl rb_cstr
    adrp t0, n_cached
    ldr rax, [t0, :lo12:n_cached]
    bl rb_u64
    LA rsi, lit57s
    bl rb_cstr
    adrp t0, n_shared
    ldr rax, [t0, :lo12:n_shared]
    bl rb_u64
    LA rsi, lit57
    bl rb_cstr
    adrp t0, t_prompt
    ldr rax, [t0, :lo12:t_prompt]
    adrp t1, t_start
    ldr t0, [t1, :lo12:t_start]
    sub rax, rax, t0
    bl rb_u64
    LA rsi, lit58
    bl rb_cstr
    adrp t0, n_new
    ldr rax, [t0, :lo12:n_new]
    bl rb_u64
    LA rsi, lit59
    bl rb_cstr
    ldr rax, [sp]
    bl rb_u64
    LA rsi, lit60
    bl rb_cstr
    POP rcx
    adrp t0, n_new
    ldr rax, [t0, :lo12:n_new]
    mov t0, #10000
    mul rax, rax, t0
    mov edx, #0
    cbz rcx, 1f
    udiv rax, rax, rcx
1:  mov edx, #0                     // tenths of a token per second
    mov ecx, #10
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    PUSH rdx
    bl rb_u64
    LA rsi, lit61
    bl rb_cstr
    POP rax
    bl rb_u64
    LA rsi, lit62
    bl rb_cstr
    LA rsi, lg_drafts
    bl rb_cstr
    adrp t0, sp_accepts
    ldr rax, [t0, :lo12:sp_accepts]
    bl rb_u64
    LA rsi, lg_of
    bl rb_cstr
    adrp t0, sp_drafts
    ldr rax, [t0, :lo12:sp_drafts]
    bl rb_u64
    LA rsi, lg_joint
    bl rb_cstr
    adrp t0, fb_joint
    ldr rax, [t0, :lo12:fb_joint]
    bl rb_u64
    LA rsi, lg_nl
    bl rb_cstr
    adrp t1, n_resumed
    ldr t0, [t1, :lo12:n_resumed]
    cbz t0, 2f
    LA rsi, lg_resumed
    bl rb_cstr
    adrp t0, n_resumed
    ldr rax, [t0, :lo12:n_resumed]
    bl rb_u64
    LA rsi, lg_tokens
    bl rb_cstr
2:  mov eax, #SYS_write
    mov edi, #2
    adrp t0, rbuf
    ldr rsi, [t0, :lo12:rbuf]
    adrp t0, rb_p
    ldr rdx, [t0, :lo12:rb_p]
    sub rdx, rdx, rsi
    SYSCALL SYS_write
    POP x30
    b rb_reset

.section .rodata
sp_im_start:
    .asciz "<|im_start|>"
sp_im_end:
    .asciz "<|im_end|>"
sp_eot:
    .asciz "<|endoftext|>"
sp_think:
    .asciz "<think>"
sp_ethink:
    .asciz "</think>"
sp_tc:
    .asciz "<tool_call>"
sp_etc:
    .asciz "</tool_call>"
    NAMED e_special, "inferasm: the vocabulary lacks a chat control token\n"
k_tools:
    .asciz "tools"
k_function:
    .asciz "function"
k_type:
    .asciz "type"
k_text:
    .asciz "text"
k_messages:
    .asciz "messages"
k_role:
    .asciz "role"
k_content:
    .asciz "content"
k_name:
    .asciz "name"
k_arguments:
    .asciz "arguments"
k_tool_calls:
    .asciz "tool_calls"
k_reasoning_content:
    .asciz "reasoning_content"
k_parameters:
    .asciz "parameters"
k_required:
    .asciz "required"
k_properties:
    .asciz "properties"
k_temperature:
    .asciz "temperature"
k_top_p:
    .asciz "top_p"
k_min_p:
    .asciz "min_p"
k_top_k:
    .asciz "top_k"
k_seed:
    .asciz "seed"
k_max_tokens:
    .asciz "max_tokens"
k_max_completion_tokens:
    .asciz "max_completion_tokens"
k_stream:
    .asciz "stream"
k_stop:
    .asciz "stop"
k_tool_choice:
    .asciz "tool_choice"
k_parallel:
    .asciz "parallel_tool_calls"
k_format:
    .asciz "response_format"
v_json_object:
    .asciz "json_object"
v_json_schema:
    .asciz "json_schema"
v_none:
    .asciz "none"
v_required:
    .asciz "required"
k_stream_options:
    .asciz "stream_options"
k_include_usage:
    .asciz "include_usage"
r_assistant:
    .asciz "assistant"
r_tool:
    .asciz "tool"
r_user:
    .asciz "user"
k_reasoning:
    .asciz "reasoning"
k_enum:
    .asciz "enum"
k_const:
    .asciz "const"
k_tool_call_id:
    .asciz "tool_call_id"
k_id:
    .asciz "id"
ty_names:
    .byte 64
    .asciz "string"
    .byte 2
    .asciz "object"
    .byte 4
    .asciz "array"
    .byte 8
    .asciz "number"
    .byte 8
    .asciz "integer"
    .byte 16
    .asciz "boolean"
    .byte 32
    .asciz "null"
    .byte 0
m_function:
    .asciz "<function="
ex_start:
    .asciz "\n<function="
ex_gtnl:
    .asciz ">\n"
ex_nl:
    .asciz "\n"
ex_epar:
    .asciz "</parameter>"
ex_eparnl:
    .asciz "</parameter>\n"
ex_efun:
    .asciz "</function>"
ex_efunnl:
    .asciz "</function>\n"
m_parameter:
    .asciz "<parameter="
m_eparameter:
    .asciz "</parameter>"
j_tc_id:
    .asciz "\"id\":\"call_"
j_tc_fn:
    .asciz "\",\"type\":\"function\",\"function\":{\"name\":\""
j_tc_args:
    .asciz "\",\"arguments\":\""
lg_drafts:
    .asciz "       drafts accepted so far: "
lg_of:
    .asciz " of "
lg_joint:
    .asciz "; passes for 2+ requests: "
    .byte 0                         // (as long as the text it replaced)
lg_nl:
    .asciz "\n"
fr_stop:
    .asciz "stop"
fr_length:
    .asciz "length"
fr_tool_calls:
    .asciz "tool_calls"
.globl st_200, st_400
st_200:
    .asciz "200 OK"
st_400:
    .asciz "400 Bad Request"

# literals of the responses and of the prompt template
lit0:
    .asciz "system\nReasoning effort is set to off."
lit1:
    .asciz "\n\n# Tools\n\nYou may call one or more functions to assist with the user query.\n\nYou are provided with function signatures within <tools></tools> XML tags:\n<tools>\n"
lit2:
    .asciz "{\"type\": \"function\", \"function\": "
lit3:
    .asciz "}"
lit4:
    .asciz "\n"
lit5:
    .asciz "</tools>\n\nIf you choose to call a function, use exactly this format:\n"
lit6:
    .asciz "\n<function={function-name}>\n<parameter={parameter-name}>\n{parameter-value}\n</parameter>\n</function>\n"
lit7:
    .asciz "\n"
lit8:
    .asciz "system\n"
lit9:
    .asciz "user\n"
lit10:
    .asciz "tool\n"
lit11:
    .asciz "\n"
lit12:
    .asciz "assistant\n"
lit13:
    .asciz "\n<function="
lit14:
    .asciz ">\n"
lit15:
    .asciz "<parameter="
lit16:
    .asciz ">\n"
lit17:
    .asciz "\n</parameter>\n"
lit18:
    .asciz "</function>\n"
lit19:
    .asciz "\n"
lit20:
    .asciz "assistant\n"
lit21:
    .asciz "data: {\"id\":\"chatcmpl-", "\",\"object\":\"chat.completion.chunk\",\"created\":"
    .skip 4                         // (the id is not in the text any more: rb_id, zreq.s)
lit22:
    .asciz ",\"model\":\"qwen4-35b-a3b\",\"choices\":[{\"index\":0,\"delta\":{"
lit23:
    .asciz "},\"finish_reason\":"
lit24:
    .asciz "null"
lit25:
    .asciz "\""
lit26:
    .asciz "\""
lit27:
    .asciz "}]}\n\n"
lit28:
    .asciz "\"content\":\""
lit29:
    .asciz "\""
lit30:
    .asciz "\"tool_calls\":[{\"index\":"
lit31:
    .asciz ","
lit32:
    .asciz "}]"
lit33:
    .asciz "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
lit34:
    .asciz "\"role\":\"assistant\",\"content\":\"\""
lit35:
    .asciz "data: {\"id\":\"chatcmpl-", "\",\"object\":\"chat.completion.chunk\",\"created\":"
    .skip 4
lit36:
    .asciz ",\"model\":\"qwen4-35b-a3b\",\"choices\":[],"
lit37:
    .asciz "}\n\n"
lit38:
    .asciz "data: [DONE]\n\n"
lit39:
    .asciz "{\"id\":\"chatcmpl-", "\",\"object\":\"chat.completion\",\"created\":"
    .skip 4
lit40:
    .asciz ",\"model\":\"qwen4-35b-a3b\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":"
lit41:
    .asciz "null"
lit42:
    .asciz "\""
lit43:
    .asciz "\""
lit44:
    .asciz ",\"tool_calls\":["
lit45:
    .asciz "]"
lit46:
    .asciz "},\"finish_reason\":\""
lit47:
    .asciz "\"}],"
lit48:
    .asciz "}"
lit49:
    .asciz "{\"error\":{\"message\":\"the prompt does not fit the context of this engine\",\"type\":\"invalid_request_error\",\"code\":\"context_length_exceeded\"}}"
lit63:
    .asciz "{\"error\":{\"message\":\"the request has no messages array\",\"type\":\"invalid_request_error\"}}"
lit50:
    .asciz "\"usage\":{\"prompt_tokens\":"
lit51:
    .asciz ",\"completion_tokens\":"
lit52:
    .asciz ",\"total_tokens\":"
lit53:
    .asciz ",\"prompt_tokens_details\":{\"cached_tokens\":"
lit54:
    .asciz "}}"
    NAMED lit55, "inferasm: prompt "
lit56:
    .asciz " tokens ("
lit57s:
    .asciz " cached of "
lit57:
    .asciz " shared) in "
lit58:
    .asciz " ms; generated "
lit59:
    .asciz " tokens in "
lit60:
    .asciz " ms = "
lg_resumed:
    .asciz "       went back to a kept sequence of "
lg_tokens:
    .asciz " tokens\n"
lit61:
    .asciz "."
lit62:
    .asciz " tokens/s\n"
.text
    MSG_IN                          // (zr_save, zreq.s)
e_reqsave:
    .ascii "inferasm: cannot save the request to "
.equ e_reqsave_n, . - e_reqsave
    MSG_OUT

# ---- Reasoning (D83) ---------------------------------------------------------------------
# The model's template names a reasoning effort in the system line and opens the answer
# with <think>; with effort "off" it closes the tag at once, which is what this server did
# for every request.  A request can now ask for an effort.  The answer's reasoning lies in
# the content buffer before the content (content .. ct_split) and goes out as
# "reasoning_content"; flush_content writes whichever key fl_lit names.

# In chat_complete, in place of the call of req_format: that call, then the effort of the
# request into th_eff.  "reasoning_effort": xhigh, high, low, off (the template's names;
# medium counts as high, minimal as low, none as off).  "enable_thinking": false is off,
# true is high unless an effort other than off is named.  Both may also stand in
# "chat_template_kwargs", which is read last and so has the last word.  None of them: off.  A request that forces a tool call or a JSON
# answer gets no reasoning: the first token of its answer is already decided.
# Clobbers all caller-saved registers.
.balign 4
req_think:
    PUSH x30
    bl req_format
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov ebx, #-1                    // no effort named yet
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_reasoning
    bl js_get
    cbz rax, 10f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 10f
    mov r12, rax
    LA r13, k_nested_effort
    LA r14, k_nested_enabled
    bl 5f
10: LA r13, k_effort
    LA r14, k_enable
    adrp t0, body
    ldr r12, [t0, :lo12:body]
    bl 5f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_ctk
    bl js_get
    cbz rax, 1f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 1f
    mov r12, rax
    bl 5f
1:  tbz ebx, #31, 2f
    mov ebx, #0
2:  adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cbnz t0, 3f
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbz t0, 4f
3:  mov ebx, #0
4:  adrp t0, th_eff
    str ebx, [t0, :lo12:th_eff]
    mov eax, #0
    cmp ebx, #0
    cset t0w, ne
    bfi eax, t0w, #0, #8
    adrp t0, in_think
    str eax, [t0, :lo12:in_think]
    LA rax, lit28
    LA rcx, th_key
    csel rax, rcx, rax, ne
    adrp t0, fl_lit
    str rax, [t0, :lo12:fl_lit]
    adrp t0, content
    ldr rax, [t0, :lo12:content]
    adrp t0, ct_split
    str rax, [t0, :lo12:ct_split]
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
5:  PUSH x30
    mov rsi, r12                    // the two settings of the object at r12 into ebx
    mov rdi, r13
    bl js_get
    cbz rax, 6f
    mov rsi, rax
    LA r8, th_tab
51: ldrb edx, [r8]
    cmp edx, #0xff
    b.eq 6f                         // no name known here: as if it were not there
    add rdi, r8, #1
    bl js_is_str
    b.eq 53f
    add r8, r8, #1
52: ldrb t0w, [r8]
    cmp t0w, #0
    add r8, r8, #1
    b.ne 52b
    b 51b
53: mov ebx, edx
6:  mov rsi, r12
    mov rdi, r14
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'f'
    b.ne 7f
    mov ebx, #0
    POP x30
    ret
7:  ldrb t0w, [rax]
    cmp t0w, #'t'
    b.ne 9f
    cmp ebx, #0
    b.gt 9f
    mov ebx, #2
9:  POP x30
    ret

# For chat_render: the effort of the request, then its prompt.
render_think:
    PUSH x30
    bl req_tool_choice
    bl req_think
    b .Lrender_prompt_in

# The system line of the prompt (in render_prompt, in place of lit0 and its pb_cstr).
sys_line:
    PUSH x30
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbnz t0w, 1f
    LA rsi, lit0
    b .Lpb_cstr_in
1:  LA rsi, th_sys
    bl pb_cstr
    adrp t0, th_eff
    ldr eax, [t0, :lo12:th_eff]
    LA rsi, th_low
    cmp eax, #2
    b.lo 2f
    LA rsi, th_high
    b.eq 2f
    LA rsi, th_xhigh
2:  bl pb_cstr
    LA rsi, lit61
    b .Lpb_cstr_in

# The end of the generation prompt: </think> behind <think> only when the effort is off.
gen_tail:
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbnz t0w, 1f
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    b pb_special
1:  ret

# take_token begins here, in place of its first compare, whose flags this routine returns
# when the token is not part of the reasoning.  Inside the reasoning (in_think 1) the token
# is dealt with here and take_token's caller is returned to: text goes to the content
# buffer and out as reasoning, </think> ends it, the tags of a tool call are left out.
# Behind it (in_think 2) white space is left out until the content begins, as the template
# trims both when it renders the answer in a later prompt; so is white space before the
# reasoning.  eax = token.  gen_done, at the end of generation in place of the store it
# begins with: an answer that ended inside its reasoning has no content.  tk_pre clobbers
# rax, rcx, and gen_done all caller-saved registers.
gen_done:
    b fl_done                       // zzchat.s, for the same reason
tk_pre:
    PUSH x30
    adrp t1, in_think
    ldr t0w, [t1, :lo12:in_think]
    cbnz t0w, 1f
0:  adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmp eax, t0w
    POP x30
    ret
1:  adrp t1, id_ethink
    ldr t0w, [t1, :lo12:id_ethink]
    cmp eax, t0w
    b.eq 6f
    adrp t1, in_think
    ldr t0w, [t1, :lo12:in_think]
    cmp t0w, #2
    b.eq 4f
    adrp t1, id_tc                  // a call that begins inside the reasoning ends it: the reader
    ldr t0w, [t1, :lo12:id_tc]
    cmp eax, t0w
    b.eq 7f                         // of tool calls (tg_feed) has taken the tag as a call's start
    add sp, sp, #16
    adrp t1, id_think
    ldr t0w, [t1, :lo12:id_think]
    cmp eax, t0w
    b.eq 9f
    adrp t1, id_etc
    ldr t0w, [t1, :lo12:id_etc]
    cmp eax, t0w
    b.eq 9f
    mov edi, eax
    bl tok_piece
    mov rsi, rax
    mov rcx, rdx
    adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    adrp t1, content
    ldr t0, [t1, :lo12:content]
    cmp rdi, t0
    b.ne 3f
    bl 8f
    b.eq 9f
3:  mov rax, rdi
    adrp t1, content
    ldr t0, [t1, :lo12:content]
    sub rax, rax, t0
    add rax, rax, rcx
    mov t0, #(BUF_BIG-16)
    cmp rax, t0
    b.hs 9f
    REP_MOVSB
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
    POP x30
    b fl_reason
4:  adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmp eax, t0w
    b.eq 5f
    adrp t1, id_etc
    ldr t0w, [t1, :lo12:id_etc]
    cmp eax, t0w
    b.eq 5f
    adrp t1, id_think
    ldr t0w, [t1, :lo12:id_think]
    cmp eax, t0w
    b.eq 5f
    add sp, sp, #16                 // text: the content begins with what is not white space
    mov edi, eax
    bl tok_piece
    mov rsi, rax
    mov rcx, rdx
    bl 8f
    b.eq 9f
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    mov rax, rdi
    adrp t1, content
    ldr t0, [t1, :lo12:content]
    sub rax, rax, t0
    add rax, rax, rcx
    mov t0, #(BUF_BIG-16)
    cmp rax, t0
    b.hs 9f
    REP_MOVSB
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
    bl stop_find
    b .Lflush_content_in
5:  adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    b 0b
6:  add sp, sp, #16
    adrp t1, in_think
    ldr t0w, [t1, :lo12:in_think]
    cmp t0w, #1
    b.ne 9f
    bl th_end
    mov t0w, #2
    adrp t1, in_think
    str t0w, [t1, :lo12:in_think]
9:  POP x30
    ret
7:  PUSH rax
    bl th_end
    POP rax
    b 5b
8:  cmp rcx, #0                     // rsi, rcx go past white space; ZF set when nothing is left
    b.eq 81f
    ldrb t0w, [rsi]
    cmp t0w, #' '
    b.hi 81f
    add rsi, rsi, #1
    sub rcx, rcx, #1
    b 8b
81: ret

# The reasoning ends: what is left of it goes out, the content begins here.
# Clobbers all caller-saved registers.
th_end:
    PUSH x30
    bl fl_reason
    LA rax, lit28
    adrp t0, fl_lit
    str rax, [t0, :lo12:fl_lit]
    adrp t0, ct_p
    ldr rax, [t0, :lo12:ct_p]
    adrp t0, ct_split
    str rax, [t0, :lo12:ct_split]
    adrp t0, ct_sent
    str rax, [t0, :lo12:ct_sent]
    POP x30
    ret

# flush_content for the reasoning: no stop string is waited for (stop_hold holds bytes back
# for one), and white space at its end waits for what follows it, so that a stream gives
# the reasoning as the answer in one document does (rb_tail).
# Clobbers all caller-saved registers.
fl_reason:
    b fl_think                      // zzchat.s: an unfinished character first, as rb_tail (D128)

# In the answer as one document, before the end of the message (in place of lit46 and its
# rb_cstr): the reasoning without the white space at its end, when there is any.
rb_tail:
    PUSH x30
    adrp t0, content
    ldr rsi, [t0, :lo12:content]
    adrp t0, ct_split
    ldr rdx, [t0, :lo12:ct_split]
    bl th_ends
1:  cmp rdx, rsi
    b.ls 2f
    ldrb t0w, [rdx, #-1]
    cmp t0w, #' '
    b.hi 3f
    sub rdx, rdx, #1
    b 1b
3:  PUSH rsi
    PUSH rdx
    LA rsi, th_json
    bl rb_cstr
    POP rdx
    POP rsi
    sub rdx, rdx, rsi
    bl rb_esc
    LA rsi, lit29
    bl rb_cstr
2:  LA rsi, lit46
    POP x30                         // rb_cstr, behind the logprobs (zzlogp.s)
    b lp_tail

th_sys:
    .asciz "system\nReasoning effort is set to " // here, not in .rodata, so that nothing there moves
th_xhigh:
    .asciz "xhigh"
th_high:
    .asciz "high"
th_low:
    .asciz "low"
th_key:
    .asciz "\"reasoning_content\":\""
th_json:
    .asciz ",\"reasoning_content\":\""
k_nested_effort:
    .asciz "effort"
k_nested_enabled:
    .asciz "enabled"
k_effort:
    .asciz "reasoning_effort"
k_enable:
    .asciz "enable_thinking"
k_ctk:
    .asciz "chat_template_kwargs"
th_tab:
    .byte 3                         // effort, name; 0xff ends the table
    .asciz "xhigh"
    .byte 3
    .asciz "max"
    .byte 3
    .asciz "ultra"
    .byte 2
    .asciz "high"
    .byte 2
    .asciz "medium"
    .byte 1
    .asciz "low"
    .byte 1
    .asciz "minimal"
    .byte 0
    .asciz "off"
    .byte 0
    .asciz "none"
    .byte 0xff

# Prime the existing rolling draft rows from the newest user message.
# No tokenizer changes. The target model still verifies every draft.
.pushsection fbss,"aw",@nobits
.balign 8
lang_start:
    .zero 8
.popsection
.pushsection .rodata
.balign 4
rust_ids:
    .long 12633,3297,8979,11612,17747,91550,29152,15313,22513,61574,77874,55223,22306,53061,7547,60516,8991,6674,11648,34426,38147,20750,8338,63908,16687,1190,34880,94718,73977,86133,17290,88367,25152,5561,59665,8286,30292,2614,16177,11272,16686,77064,41020,10768,27995,8003,19087,63979,53437,85904,17533,11175,8114,19373,68725,73950,2138,15000,7689,36079,26429,11762,3549,11174,11806,1555,35590,36839,7449,11093,4993,7501,50132,24173,31529
.equ rust_n, (.-rust_ids)/4
.balign 4
go_ids:
    .long 22021,17464,5323,2561,25192,9339,23690,7267,9051,3120,34025,53109,12072,5481,53635,81528,39157,50889,17560,11837,12901,1370,29679,26968,35669,84267,58385,45851,36037,29992,44023,30053,47567,5606,4306,49780,69283,28613,9729,6771,14830,11895,77711,7501,27930,8846,35286,49558,2124,30103,24863,2639,48598,62644,27354,20345,25290,8994,30436,65411,25583,17420,13428,63979,3186,51275,60003,2078,17961,12624,13784,36839,1681,9381,7407,8573
.equ go_n, (.-go_ids)/4
.balign 4
js_ids:
    .long 75336,15501,76867,67959,8563,6830,7200,20396,29641,23977,23657,16815,7888,6947,34569,33464,7945,42731,87809,48308,23540,17560,17334,73595,23342,26299,48356,55441,51465,33586,19859,26642,3831,5772,8025,46703,61161,34500,7250,2907,18006,7519,2213,7276,2898,7449,11093,45427,25434,55659,14069,31306,13105,76008,7187,7393,6897,9327,13031,24173,14108,55992,4169,11979,16615,2138
.equ js_n, (.-js_ids)/4
.popsection

.text
.balign 4
lang_prime:
    adrp t1, gn_code
    ldr t0w, [t1, :lo12:gn_code]
    cbz t0w, .Llang_ret
    LA t1, lora_count
    ldr t0, [t1]
    cbz t0, .Llang_ret
    adrp t1, smp_temp
    ldr t0w, [t1, :lo12:smp_temp]
    cbnz t0w, .Llang_ret
    adrp t0, lang_start
    ldr rsi, [t0, :lo12:lang_start]
    cbz rsi, .Llang_ret
.Llang_scan:
    add rax, rsi, #4
    cmp rax, r15
    b.hi .Llang_ret
    ldrb t0w, [rsi]
    cmp t0w, #255
    b.eq .Llang_ret
    ldrb t0w, [rsi, #-1]
    cmp t0w, #32
    b.hi .Llang_next
    ldr eax, [rsi]
    orr eax, eax, #0x20202020
    movz t0w, #0x7572
    movk t0w, #0x7473, lsl #16
    cmp eax, t0w
    b.eq .Lrust
    movz t0w, #0x616a
    movk t0w, #0x6176, lsl #16
    cmp eax, t0w
    b.eq .Ljavascript
    movz t0w, #0x6f67
    movk t0w, #0x616c, lsl #16
    cmp eax, t0w
    b.eq .Lgolang
    uxth t0w, eax
    mov t1w, #0x6f67
    cmp t0w, t1w
    b.ne .Llang_next
    ldrb t0w, [rsi]
    cmp t0w, #'G'
    b.ne .Llang_next
    ldrb t0w, [rsi, #2]
    cmp t0w, #32
    b.ne .Llang_next
    ldrb t0w, [rsi, #-1]
    cmp t0w, #32
    b.ls .Lgo
.Llang_next:
    add rsi, rsi, #1
    b .Llang_scan
.Ljavascript:
    add rax, rsi, #10
    cmp rax, r15
    b.hi .Llang_next
    ldr eax, [rsi, #4]
    orr eax, eax, #0x20202020
    movz t0w, #0x6373
    movk t0w, #0x6972, lsl #16
    cmp eax, t0w
    b.ne .Llang_next
    ldrh t0w, [rsi, #8]
    bfi rax, t0, #0, #16
    mov t1w, #0x2020
    orr t0w, eax, t1w
    bfi rax, t0, #0, #16
    uxth t0w, eax
    mov t1w, #0x7470
    cmp t0w, t1w
    b.ne .Llang_next
    LA rdi, js_ids
    mov esi, #js_n
    b mtp_follow
.Lgolang:
    add rax, rsi, #6
    cmp rax, r15
    b.hi .Llang_next
    ldrh t0w, [rsi, #4]
    bfi rax, t0, #0, #16
    mov t1w, #0x2020
    orr t0w, eax, t1w
    bfi rax, t0, #0, #16
    uxth t0w, eax
    mov t1w, #0x676e
    cmp t0w, t1w
    b.ne .Llang_next
.Lgo:
    LA rdi, go_ids
    mov esi, #go_n
    b mtp_follow
.Lrust:
    LA rdi, rust_ids
    mov esi, #rust_n
    b mtp_follow
.Llang_ret:
    ret
