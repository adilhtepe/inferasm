# AArch64.  Written by tools/a64/port.py from src/zzllama.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The tools of Llama 3.1's and 3.2's templates (D133), form 6 of zztool.s.  A call has no marks: it is the
# whole answer,
# {"name": "NAME", "parameters": {...}}
# The tools stand as JSON with an indent of 4 before the first message, in a turn of the user, the system turn
# begins with "Environment: ipython", and what a tool gave is a JSON text in a turn of "ipython".
# A model may also write "type": "function" before the name, as the list has it, or <|python_tag|>
# before the object (Llama 3.1), which is taken for the mark that opens a call.
#
# l3_env, l3_tools, l3_turn   dnc_prompt (.Ldc_llama)     the places in the prompt
# l3_list, l3_turn, l3_content    pl_prompt (zzplain.s)      the same in a plain template with these calls (D151)
# l3_first    dc_refuse       with tools there must be a message for them to stand before
# l3_start    dh_start        <|python_tag|>
# l3_step     dnc_next        before a token: what stood behind a brace is no call after all
# l3_open     dnc_next        the token that begins an answer: does it begin a call?
# l3_fits     sv_known        (zserve.s) the promise that a request in the queue fits
#
# What begins with a brace is kept back as the text of a call (in_tool, chat.s) as long as it can be one:
# a call that its grammar (zzcall.s) or the text shows to be none is given as text at once, so a stream
# of other JSON is held up until its first key is another.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

.section zcode,"ax",@progbits
.equ DT_PLAIN, 7                    // (as in zzchat.s)
.equ PL_ANSWER, 5                   // (as in zzplain.s)
.equ PL_ANSWER_END, 6
.globl l3_list, l3_content, l3_env, l3_tools, l3_turn, l3_first, l3_start, l3_step, l3_open, l3_fits, l3_t_tag

l3_t_env:
    .asciz "Environment: ipython\n"
l3_t_about:
    .ascii "Given the following functions, please respond with a JSON for a function call "
    .ascii "with its proper arguments that best answers the given prompt.\n\n"
    .ascii "Respond in the format {\"name\": function name, \"parameters\": dictionary of argument name and its value}."
    .asciz "Do not use variables.\n\n"
l3_t_user:
    .asciz "user"
l3_t_asst:
    .asciz "assistant"
l3_t_ipy:
    .asciz "ipython"
l3_nl2:
    .asciz "\n\n"
l3_t_call:
    .asciz "{\"name\": \""
l3_t_args:
    .asciz "\", \"parameters\": "
l3_t_end:
    .asciz "}"
l3_t_bare:
    .asciz "{\n    \"type\": \"function\",\n    \"function\": "
l3_t_bend:
    .asciz "\n}"
l3_t_none:
    .asciz "\"\""
l3_t_tag:
    .asciz "<|python_tag|>"
l3_k_type:
    .asciz "\"type\""
l3_k_func:
    .asciz "\"function\""
l3_k_name:
    .asciz "\"name\""

# Its two variables, l3_on and l3_held, are in zzchat.s, whose own fill a page: no other moves for them.

# Behind the header of the system turn.  Clobbers rax, rcx, rsi.
.balign 4
l3_env:
    adrp t1, dh_tools
    ldr t0, [t1, :lo12:dh_tools]
    cbz t0, 9f
    LA rsi, l3_t_env
    b pb_cstr
9:  ret

# Behind the system turn, rbx = the message that follows: with tools it is the user's, whoever sent
# it, and they stand before its text -> rbx = the message behind it, or 0.  Clobbers all caller-saved
# registers.
l3_tools:
    PUSH x30
    adrp t1, dh_tools
    ldr t0, [t1, :lo12:dh_tools]
    cbz t0, 9f
                                    // (dc_refuse was there first)
    cbz rbx, 9f
    PUSH r12
    LA rsi, l3_t_user
    bl dc_head
    LA rsi, l3_nl2
    bl pb_cstr
    LA rsi, l3_t_about
    bl pb_cstr
    bl l3_list
    mov r12, r15
    bl dc_content
    mov rdi, r12
    bl dc_trim
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    POP r12
9:  POP x30
    ret

# The tools of the request, an empty line behind each.  Clobbers all caller-saved registers.
l3_list:
    PUSH x30
    PUSH r12
    adrp t0, dh_tools
    ldr r12, [t0, :lo12:dh_tools]
1:  ldrb t0w, [r12]                 // (anything that is not an object is left out)
    cmp t0w, #'{'
    b.ne 5f
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    cbz rax, 2f
    PUSH rax
    mov rsi, r12
    LA rdi, k_type
    bl js_get
    cmp rax, #0
    POP rcx
    b.eq 3f
    PUSH rcx
    mov rsi, rax
    LA rdi, k_function
    bl js_is_str
    POP rcx
    b.ne 3f
    mov rsi, r12                    // complete as sent
    mov edx, #0
    bl l3_json
    b 4f
2:  mov rcx, r12                    // a bare function
3:  PUSH rcx
    LA rsi, l3_t_bare
    bl pb_cstr
    POP rsi
    mov edx, #1
    bl l3_json
    LA rsi, l3_t_bend
    bl pb_cstr
4:  LA rsi, l3_nl2
    bl pb_cstr
5:  mov rsi, r12
    bl js_next
    mov r12, rax
    cbnz rax, 1b
    POP r12
    POP x30
    ret

# The message rbx, when it has calls or says what a tool gave -> ZF set: it is written.  The template takes one call
# in a message; more of them get a turn each.  Clobbers all caller-saved registers.
l3_turn:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ne 9f
    bl dc_role
    cmp eax, #3
    b.eq 5f
    bl dc_calls
    b.eq 8f
    PUSH r12
    PUSH r13
    mov r12, rax                    // r12 = a call, r13 = its function
    mov r13d, #0
    b 3f
1:  bl l3_opens
    LA rsi, l3_t_call
    bl pb_cstr
    mov r13, r12
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    cmp rax, #0
    csel r13, rax, r13, ne
    mov rsi, r13
    LA rdi, k_name
    bl js_get
    mov rsi, rax
    bl pb_content
    LA rsi, l3_t_args
    bl pb_cstr
    mov rsi, r13
    LA rdi, k_arguments
    bl js_get
    mov rsi, rax
    bl dh_args
    LA rsi, l3_t_end
    bl pb_cstr
    bl l3_ends
2:  mov rsi, r12
    bl js_next
    mov r12, rax
    cbz rax, 4f
3:  ldrb t0w, [r12]                 // (what is no object is no call: l3_fits counts on it)
    cmp t0w, #'{'
    b.ne 2b
    b 1b
4:  cmp r13, #0
    POP r13
    POP r12
    b.eq 8f                         // none was one: a message as any other
    mov eax, #0
    cmp xzr, xzr
    POP x30
    ret
5:  LA rsi, l3_t_ipy
    bl dc_head
    LA rsi, l3_nl2
    bl pb_cstr
    bl l3_content
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    mov eax, #0
    cmp xzr, xzr
    POP x30
    ret
8:  orr eax, eax, #1
    cmp eax, #0
9:  POP x30
    ret

# Around the turn of a call: the texts of a plain template, or those of Llama 3.  Clobbers all caller-saved registers.
l3_opens:
    PUSH x30
    mov eax, #PL_ANSWER
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.ne 199f
    POP x30
    b pl_put
199:
    LA rsi, l3_t_asst
    bl dc_head
    LA rsi, l3_nl2
    POP x30
    b pb_cstr
l3_ends:
    mov eax, #PL_ANSWER_END
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.eq pl_put
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    b pb_special

# Append the content of the message rbx as JSON: a text, the texts of an array as one, nothing as an empty text,
# anything else as it is.  Clobbers all caller-saved registers.
l3_content:
    PUSH x30
    mov rsi, rbx
    LA rdi, k_content
    bl js_get
    mov rsi, rax
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 8f
    ldrb t0w, [rax]
    cmp t0w, #'['
    b.eq 199f
    POP x30
    b pb_json
199:
    PUSH rbx
    PUSH r12
    bl js_first
    mov rbx, rax
    LA rsi, l3_t_none
    bl pb_cstr
1:
                                    // each part is written with its quotes, from the last byte of what
    cbz rbx, 7f                     // stands there on, which comes back over the first of them
    mov rsi, rbx
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq 3f
    LA rdi, k_type                  // (which parts are texts: as in pb_content)
    bl js_get
    cbz rax, 2f
    mov rsi, rax
    LA rdi, k_text
    bl js_is_str
    b.ne 4f
2:  mov rsi, rbx
    LA rdi, k_text
    bl js_get
    mov rsi, rax
    cbz rsi, 4f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 4f
3:  sub r15, r15, #2
    bl pb_guard
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 7f
    mov r12, r15
    ldrb eax, [r12]
    PUSH rax
    bl pb_json
    POP rax
    strb eax, [r12]
4:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 1b
7:  POP r12
    POP rbx
    POP x30
    ret
8:  LA rsi, l3_t_none
    POP x30
    b pb_cstr

# Append the JSON value rsi as Python's json.dumps(.., indent=4) writes it at the depth edx: each member and each
# element on a line of its own; {} and [] when there are none.  Clobbers all caller-saved registers.
l3_json:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r13d, edx
    bl js_ws
    mov rbx, rsi
    bl js_skip
    mov r12, rax                    // rbx .. r12 = what is left of it
1:  cmp rbx, r12
    b.hs 9f
    bl pb_guard
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 9f
    ldrb t0w, [rbx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq 6f
    add rbx, rbx, #1
    uxtb t0w, eax
    cmp t0w, #' '
    b.ls 1b
    uxtb t0w, eax
    cmp t0w, #'{'
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #'['
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #'}'
    b.eq 4f
    uxtb t0w, eax
    cmp t0w, #']'
    b.eq 4f
    strb eax, [r15]
    add r15, r15, #1
    uxtb t0w, eax
    cmp t0w, #','
    b.eq 5f
    uxtb t0w, eax
    cmp t0w, #':'
    b.ne 1b
    mov t0w, #' '
    strb t0w, [r15]
    add r15, r15, #1
    b 1b
2:  strb eax, [r15]
    add r15, r15, #1
    mov rsi, rbx
    bl js_ws
    mov rbx, rsi
    ldrb t0w, [rbx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'}'
    b.eq 3f
    uxtb t0w, eax
    cmp t0w, #']'
    b.eq 3f
    add r13d, r13d, #1
    b 5f
3:  strb eax, [r15]                 // it has none
    add r15, r15, #1
    add rbx, rbx, #1
    b 1b
4:  sub r13d, r13d, #1
    PUSH rax
    bl l3_line
    POP rax
    strb eax, [r15]
    add r15, r15, #1
    b 1b
5:  bl l3_line
    b 1b
6:  mov rsi, rbx
    bl js_skip
    mov rsi, rbx
    mov rbx, rax
    bl pb_json
    b 1b
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# A new line at the depth r13d (js_valid takes 64 at most).  Clobbers rax, rcx, rdi.
l3_line:
    mov rdi, r15
    mov t0w, #10
    strb t0w, [rdi]
    add rdi, rdi, #1
    mov ecx, r13d
    lsl ecx, ecx, #2
    mov t0w, #' '
    bfi rax, t0, #0, #8
    REP_STOSB
    mov r15, rdi
    ret

# Has the request with the document rsi a message behind its first system text?  -> rax, 0: no.  Clobbers
# rcx, rdx, rsi, rdi, r8, r9.
l3_first:
    PUSH x30
    PUSH rbx
    LA rdi, k_messages
    bl js_get
    mov rsi, rax
    bl js_first
    mov rbx, rax
    cbz rax, 9f
    bl dc_role
    mov rax, rbx
    b.ne 9f
    mov rsi, rbx
    bl js_next
9:  POP rbx
    POP x30
    ret

# The token that Llama 3.1 may write before a call -> dh_tc, -1 when the vocabulary has none that is a mark by its kind.
# Clobbers all caller-saved registers.
l3_start:
    PUSH x30
    mov t0w, #-1
    adrp t1, dh_etc
    str t0w, [t1, :lo12:dh_etc]
    LA rsi, l3_t_tag
    bl cstr_len
    bl tok_find
    adrp t0, dh_tc
    str eax, [t0, :lo12:dh_tc]
    bl dh_mark
    b.eq 9f
    mov t0w, #-1
    adrp t1, dh_tc
    str t0w, [t1, :lo12:dh_tc]
9:  POP x30
    ret

# Before the model reads the token it wrote last and says the next: what is kept back for a call is text when it can
# be none any more.  A stop string in it counts (stop_hit).  Clobbers all caller-saved registers.
l3_step:
    PUSH x30
    adrp t1, l3_held
    ldr t0, [t1, :lo12:l3_held]
    cbz t0, 9f
    adrp t1, in_tool
    ldr t0, [t1, :lo12:in_tool]
    cbz t0, 9f
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 1f
    adrp t1, tg_st+TS_ST
    ldr t0, [t1, :lo12:tg_st+TS_ST]
    cbz t0, 2f
1:  bl l3_may
    b.hs 9f
2:  adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    adrp t0, cap_p
    ldr rcx, [t0, :lo12:cap_p]
    sub rcx, rcx, rsi
    adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    REP_MOVSB
    adrp t0, in_tool
    str xzr, [t0, :lo12:in_tool]
    adrp t0, l3_held
    str xzr, [t0, :lo12:l3_held]
    mov t0, #2
    adrp t1, l3_on
    str t0, [t1, :lo12:l3_on]
    bl tf_text                      // ct_p, and stop strings
    POP x30
    b flush_content
9:  POP x30
    ret

# May the text cap .. cap_p be the beginning of a call?
# { "type": "function", "name": "      with white space anywhere between, and the first member may be missing
# -> CF set: no.  Clobbers rax, rcx, rdx, rsi, rdi.
l3_may:
    PUSH x30
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    adrp t0, cap_p
    ldr rdx, [t0, :lo12:cap_p]
    mov ecx, #'{'
    bl l3_byte
    b.lo 7f
    bl l3_white
    add rcx, rsi, #1                // (both keys begin with a quotation mark)
    cmp rcx, rdx
    b.hs 1f
    ldrb t0w, [rcx]
    cmp t0w, #'t'
    b.ne 1f
    LA rdi, l3_k_type
    bl l3_text
    b.lo 7f
    mov ecx, #':'
    bl l3_byte
    b.lo 7f
    bl l3_white
    LA rdi, l3_k_func
    bl l3_text
    b.lo 7f
    mov ecx, #','
    bl l3_byte
    b.lo 7f
    bl l3_white
1:  LA rdi, l3_k_name
    bl l3_text
    b.lo 7f
    mov ecx, #':'
    bl l3_byte
    b.lo 7f
    mov ecx, #'"'
    bl l3_byte
    b.lo 7f
    POP x30
    ret
7:  ubfx t0w, eax, #0, #1
    lsr eax, eax, #1
    cmp wzr, t0w
    POP x30
    ret

# Its parts read rsi .. rdx: white space; that and the byte cl; the text rdi.  The last two -> CF set: it goes no
# further, eax = 1 for another byte, 0 at the end of the text.
l3_white:
    cmp rsi, rdx
    b.hs 9f
    ldrb t0w, [rsi]
    cmp t0w, #' '
    b.hi 9f
    add rsi, rsi, #1
    b l3_white
9:  ret
l3_byte:
    PUSH x30
    bl l3_white
    mov eax, #0
    cmp rsi, rdx
    b.hs 8f
    ldrb t0w, [rsi]
    cmp ecx, t0w
    b.ne 7f
    add rsi, rsi, #1
    cmp xzr, xzr
    POP x30
    ret
7:  add eax, eax, #1
8:  cmn xzr, xzr
    POP x30
    ret
l3_text:
    ldrb t0w, [rdi]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cbz t0w, 6f
    mov eax, #0
    cmp rsi, rdx
    b.hs 8f
    uxtb t0w, ecx
    ldrb t1w, [rsi]
    cmp t0w, t1w
    b.ne 7f
    add rdi, rdi, #1
    add rsi, rsi, #1
    b l3_text
6:  cmp xzr, xzr
    ret
7:  add eax, eax, #1
8:  cmn xzr, xzr
    ret

# Token eax was chosen and ends nothing: when it is the first of an answer that is no white space, and begins with
# a brace, it begins what may be a call.  Keeps rax; clobbers all other caller-saved registers.
l3_open:
    PUSH x30
    adrp t1, l3_on
    ldr t0, [t1, :lo12:l3_on]
    cmp t0, #1
    b.ne 9f
    adrp t1, in_tool
    ldr t0, [t1, :lo12:in_tool]
    cbnz t0, 9f
    PUSH rax
    mov edi, eax
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmp eax, t0w
    b.eq 8f                         // (take_token opens it)
    adrp t0, content
    ldr rsi, [t0, :lo12:content]
1:  adrp t1, ct_p
    ldr t0, [t1, :lo12:ct_p]
    cmp rsi, t0
    b.hs 2f
    ldrb t0w, [rsi]
    cmp t0w, #' '
    b.hi 7f
    add rsi, rsi, #1
    b 1b
2:  bl tok_piece
3:  subs rdx, rdx, #1
    b.lo 8f                         // white space alone: not yet
    ldrb t0w, [rax]
    cmp t0w, #' '
    b.hi 4f
    add rax, rax, #1
    b 3b
4:  ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 7f
    adrp t0, cap
    ldr rax, [t0, :lo12:cap]
    adrp t0, cap_p
    str rax, [t0, :lo12:cap_p]
    mov t0, #1
    adrp t1, in_tool
    str t0, [t1, :lo12:in_tool]
    mov t0, #1
    adrp t1, l3_held
    str t0, [t1, :lo12:l3_held]
    b 8f
7:  mov t0, #2
    adrp t1, l3_on
    str t0, [t1, :lo12:l3_on]
8:  POP rax
9:  POP x30
    ret

# In sv_known (zserve.s), in the place of sv_fits, whose bound is made for templates that write a tool as it was
# sent.  Here a bracket or a comma, for which 33 bytes are counted, brings a line of up to 4 * 63 + 1, and a
# bracket another one where it is closed: 16 times as much is enough for the tools, which are counted once more
# by themselves.  rsi = the document, which nobody has looked at yet and which can be written to -> eax = 1 it
# fits, 0 not known.  Clobbers all caller-saved registers.
l3_fits:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.eq 199f
    POP x30
    b sv_fits
199:
    PUSH rsi
    bl sv_fits
    POP rsi
    cbz eax, 9f
    PUSH rbx
    PUSH r12
    adrp t0, sv_most
    ldr rbx, [t0, :lo12:sv_most]
    sub rbx, rbx, rdx               // rbx = what is left behind the document
    PUSH rsi
    bl js_valid
    POP rsi
    cmp eax, #1
    b.ne 8f                         // (it is refused, whatever its length)
    bl js_ws
    LA rdi, k_tools
    bl js_get
    mov r12, rax                    // r12 = the tools
    mov rsi, rax
    bl js_first
    cbz rax, 8f
    mov rsi, r12
    bl js_skip
    PUSH rax
    ldrb ecx, [rax]                 // sv_fits reads to a 0: here to the end of the tools
    PUSH rcx
    strb wzr, [rax]
    mov rax, rbx                    // 15 times more of what they count over the 1,024 it begins with
    mov edx, #0
    mov ecx, #15
    udiv rax, rax, rcx
    add rax, rax, #1024
    adrp t1, sv_most
    ldr t0, [t1, :lo12:sv_most]
    PUSH t0
    adrp t0, sv_most
    str rax, [t0, :lo12:sv_most]
    mov rsi, r12
    bl sv_fits
    POP t0
    adrp t1, sv_most
    str t0, [t1, :lo12:sv_most]
    POP rcx
    POP rdx
    strb ecx, [rdx]
    b 7f
8:  mov eax, #1
7:  POP r12
    POP rbx
9:  POP x30
    ret
