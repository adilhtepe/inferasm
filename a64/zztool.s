# AArch64.  Written by tools/a64/port.py from src/zztool.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Tools with the small models of zzchat.s (D129): the form of Qwen2.5 and Qwen3, which Hermes
# has too, and Granite 4's, whose calls are the same.  A call is a JSON object between two
# marks that are tokens,
# <tool_call> LF {"name": "NAME", "arguments": {...}} LF </tool_call>
# the tools stand in the system turn as JSON between two fixed texts, and what they gave is
# a user's turn with <tool_response> LF text LF </tool_response> for each.
#
# dh_start    dc_start        the fixed texts, once: a mark in them that the vocabulary has
# as a token is one, any other is letters
# dh_begin    dnc_prompt      what a request says about tools
# dh_system, dh_calls, dh_results     the three places in the prompt
# dh_force    dnc_prompt      tool_choice "required" or a function: the prompt opens the call
# dh_again    take_token      (chat.s) a call that is opened inside another
# dh_find     tool_finish     (chat.s) the text of a call, read as JSON
# dh_expect   chat_complete   (chat.s) no drafts here
#
# The answer is taken apart by chat.s as with the big model: id_tc and id_etc are the two
# marks while a request has tools, and -1 for every other, where the marks are text.
# There is no grammar: what is no JSON object with a name is given as text, marks and all.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"

.equ DH_HEAD, 0                     // the texts in dh_t: before the tools and behind them,
.equ DH_TAIL, 1
.equ DH_CALL, 2                     // a call: before the name, before the arguments, the end,
.equ DH_ARGS, 3
.equ DH_ENDC, 4
.equ DH_RES, 5                      // and around what a tool gave
.equ DH_ENDR, 6
.equ DH_NAME, 200                   // bytes of a name as sent that can be forced (as in force_tool)
.equ DH_ROOM, 1400                  // tokens of the beginning of a forced call at most

.section zcode,"ax",@progbits
.globl dh_start, dh_begin, dh_system, dh_calls, dh_results, dh_force, dh_again, dh_find, dh_expect
# A program without the model (tests/serve_stub.s) links this file too.
.weak dn_ctx

dh_c1:
    .ascii "# Tools\n\nYou may call one or more functions to assist with the user query.\n\n"
    .asciz "You are provided with function signatures within <tools></tools> XML tags:\n<tools>"
dh_c2:
    .ascii "\n</tools>\n\nFor each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n"
    .asciz "<tool_call>\n{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>"
dh_c3:
    .ascii "\n</tools>\n\nFor each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n"
    .asciz "<tool_call>\n{{\"name\": <function-name>, \"arguments\": <args-json-object>}}\n</tool_call>"
dh_g1:
    .ascii "You are a helpful assistant with access to the following tools. You may call one or more tools to assist with the user query.\n\n"
    .asciz "You are provided with function signatures within <tools></tools> XML tags:\n<tools>"
dh_g2:
    .ascii "\n</tools>\n\nFor each tool call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n"
    .ascii "<tool_call>\n{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>."
    .asciz " If a tool does not exist in the provided list of tools, notify the user that you do not have the ability to fulfill the request."
dh_both:
    .asciz "<tool_call>\n{\"name\": \"" // DH_CALL and on
    .asciz "\", \"arguments\": "
    .asciz "}\n</tool_call>"
    .asciz "\n<tool_response>\n"
    .asciz "\n</tool_response>"
    .byte 0
dh_bare1:
    .asciz "{\"type\": \"function\", \"function\": "
dh_bare2:
    .asciz "}"
dh_nl:
    .asciz "\n"
dh_nl2:
    .asciz "\n\n"
dh_none:
    .asciz "{}"
dh_open:
    .asciz "\n{\"name\": \""
dh_behind:
    .asciz "\", \"arguments\":"     // (the blank behind it belongs to the token that follows)
dh_k_par:
    .asciz "parallel_tool_calls"
dh_k_xools:
    .asciz "xools"
dh_t_tc:
    .asciz "<tool_call>"
dh_t_etc:
    .asciz "</tool_call>"
dh_user:
    .asciz "user"
dh_sys:
    .asciz "system"

# Behind dc_kinds, with a template that has the form: the texts.  Without the two marks as
# tokens the server has no tools.  Clobbers all caller-saved registers.
.balign 4
dh_start:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cbz t0, 9f
    adrp t0, dh_tc
    ldr eax, [t0, :lo12:dh_tc]
    bl dh_mark
    b.ne 8f
    adrp t0, dh_etc
    ldr eax, [t0, :lo12:dh_etc]
    bl dh_mark
    b.ne 8f
    PUSH rbx
    PUSH r12
    LA rbx, dh_t
    LA rsi, dh_c1
    LA r12, dh_c2
    adrp t1, dh_twice
    ldr t0, [t1, :lo12:dh_twice]
    cbz t0, 1f
    LA r12, dh_c3
1:  adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #2
    b.ne 2f
    LA rsi, dh_g1
    LA r12, dh_g2
2:  bl dh_text
    mov rsi, r12
    bl dh_text
    LA r12, dh_both
3:  mov rsi, r12
    bl dh_text
    mov rsi, r12
    bl cstr_len
    add r12, r12, rdx
    add r12, r12, #1
    ldrb t0w, [r12]
    cbnz t0w, 3b
    POP r12
    POP rbx
    POP x30
    ret
8:  adrp t0, dh_form
    str xzr, [t0, :lo12:dh_form]
9:  POP x30
    ret

# The text at rsi goes to the entry rbx of dh_t, which moves on.
dh_text:
    PUSH x30
    bl cstr_len
    bl dc_markup
    str rax, [rbx]
    str rdx, [rbx, #8]
    add rbx, rbx, #16
    POP x30
    ret

# Is the token eax a mark by its kind in the file?  -> ZF.  Clobbers rax, rcx.
dh_mark:
    cmn eax, #1
    b.eq 1f
    adrp t0, dnc_types
    ldr rcx, [t0, :lo12:dnc_types]
    cbz rcx, 1f
    ldr eax, [rcx, rax, lsl #2]
    sub eax, eax, #3                // 3 control, 4 defined by the user
    ands eax, eax, #0xfffffffe
    ret
1:  orr eax, eax, #1                // no
    cmp eax, #0
    ret

# A request begins, its settings are read (not one of a decision): the tools it offers ->
# dh_tools, and the marks of a call, which are none without tools or when the answer must be
# JSON.  Clobbers all caller-saved registers.
dh_begin:
    PUSH x30
    mov eax, #0
    adrp t0, dh_tools
    str rax, [t0, :lo12:dh_tools]
    adrp t0, dh_one
    str rax, [t0, :lo12:dh_one]
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, rax
    b.eq 9f
    adrp t0, tg_on                  // (tg_build has made the grammar of the big model's calls)
    str rax, [t0, :lo12:tg_on]
    mov t0w, #-1
    adrp t1, id_tc
    str t0w, [t1, :lo12:id_tc]
    mov t0w, #-1
    adrp t1, id_etc
    str t0w, [t1, :lo12:id_etc]
    adrp t1, ban_id                 // tool_choice "none": the model cannot open a call either
    ldr t0, [t1, :lo12:ban_id]
    cmn t0, #1
    b.eq 1f                         // (req_tool_choice took the id of the request before)
    mov t0, #-1
    adrp t1, ban_id
    str t0, [t1, :lo12:ban_id]
    adrp t0, body                   // (it also made "xools" of the key, if there was one:
    ldr rsi, [t0, :lo12:body]
    LA rdi, dh_k_xools              // without tools the marks are text)
    bl js_get
    mov rsi, rax
    bl js_first
    cbz rax, 1f
    adrp t0, dh_tc
    ldr eax, [t0, :lo12:dh_tc]
    adrp t0, ban_id
    str rax, [t0, :lo12:ban_id]
1:  adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tools
    bl js_get
    mov rsi, rax
    bl js_first
    cbz rax, 9f
    adrp t0, dh_tools
    str rax, [t0, :lo12:dh_tools]
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbnz t0, 9f
    adrp t0, dh_tc
    ldr eax, [t0, :lo12:dh_tc]
    adrp t0, id_tc
    str eax, [t0, :lo12:id_tc]
    adrp t0, dh_etc
    ldr eax, [t0, :lo12:dh_etc]
    adrp t0, id_etc
    str eax, [t0, :lo12:id_etc]
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, dh_k_par
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'f'
    b.ne 9f
    mov t0, #1                      // the answer ends behind its first call (dnc_next)
    adrp t1, dh_one
    str t0, [t1, :lo12:dh_one]
9:  POP x30
    ret

# Append the text eax of dh_t.  Clobbers rax, rcx, rsi, rdi.
dh_put:
    PUSH x30
    bl pb_guard
    LA rsi, dh_t
    lsl eax, eax, #4
    add rsi, rsi, rax
    ldr rcx, [rsi, #8]
    ldr rsi, [rsi]
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
    POP x30
    ret

# A turn begins (rsi = the role), and ends, in the form of the template.  Clobber rax, rcx, rsi.
dh_turn:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #2
    b.ne 199f
    POP x30
    b dc_head
199:
    PUSH rsi
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    POP rsi
    POP x30
    b pb_cstr
dh_end:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #2
    b.ne 199f
    POP x30
    b dc_gend
199:
    POP x30
    b dc_close

# The system turn of a request with tools, rbx = its first message: the system text, or that
# of the template, and the tools -> rbx = the message behind it, or 0.  Clobbers all
# caller-saved registers.
dh_system:
    PUSH x30
    PUSH r12
    bl dc_role
    mov r12d, eax
    LA rsi, dh_sys
    bl dh_turn
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #2
    b.eq 1f
    LA rsi, dh_nl
    bl pb_cstr
1:  cbnz r12d, 2f
    bl dc_content
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 3f
2:  adrp t0, dnc_sys
    ldr rsi, [t0, :lo12:dnc_sys]
    cbz rsi, 4f
    bl pb_guard
    adrp t0, dnc_sysn
    ldr rcx, [t0, :lo12:dnc_sysn]
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
3:  LA rsi, dh_nl2
    bl pb_cstr
4:  mov eax, #DH_HEAD
    bl dh_put
    adrp t0, dh_tools
    ldr r12, [t0, :lo12:dh_tools]
5:  ldrb t0w, [r12]                 // (anything that is not an object is left out)
    cmp t0w, #'{'
    b.ne 8f
    LA rsi, dh_nl
    bl pb_cstr
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    cbz rax, 6f
    PUSH rax
    mov rsi, r12
    LA rdi, k_type
    bl js_get
    cmp rax, #0
    POP rcx
    b.eq 7f
    PUSH rcx
    mov rsi, rax
    LA rdi, k_function
    bl js_is_str
    POP rcx
    b.ne 7f
    mov rsi, r12                    // complete as sent
    bl pb_json
    b 8f
6:  mov rcx, r12                    // a bare function
7:  PUSH rcx
    LA rsi, dh_bare1
    bl pb_cstr
    POP rsi
    bl pb_json
    LA rsi, dh_bare2
    bl pb_cstr
8:  mov rsi, r12
    bl js_next
    mov r12, rax
    cbnz rax, 5b
    mov eax, #DH_TAIL
    bl dh_put
    POP r12
    b dh_end

# The calls of the answer rbx, behind its text; dh_some = 1: a line feed stands before the
# first too.  Clobbers all caller-saved registers.
dh_calls:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cbz t0, 9f
    bl dc_calls
    b.eq 9f
    PUSH r12
    PUSH r13
    mov r12, rax
1:  adrp t1, dh_some
    ldr t0, [t1, :lo12:dh_some]
    cbz t0, 2f
    LA rsi, dh_nl
    bl pb_cstr
2:  mov t0, #1
    adrp t1, dh_some
    str t0, [t1, :lo12:dh_some]
    mov eax, #DH_CALL
    bl dh_put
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
    mov eax, #DH_ARGS
    bl dh_put
    mov rsi, r13
    LA rdi, k_arguments
    bl js_get
    mov rsi, rax
    bl dh_args
    mov eax, #DH_ENDC
    bl dh_put
    mov rsi, r12
    bl js_next
    mov r12, rax
    cbnz rax, 1b
    POP r13
    POP r12
9:  POP x30
    ret

# Append the arguments of a call (rsi = value or 0) as JSON.  Clients send them as a string
# that holds an object, and so did llama.cpp's server give them: it is written as an object.
# A string that holds none is written as it is, and nothing is {}.  Clobbers all caller-saved
# registers.
dh_args:
    PUSH x30
    cbz rsi, 5f
    ldrb t0w, [rsi]                 // null
    cmp t0w, #'n'
    b.eq 5f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq 199f
    POP x30
    b pb_json
199:
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    bl js_str
    strb wzr, [rdi]
    PUSH rdi
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl js_valid
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    PUSH rax
    bl js_ws
    POP rax
    POP rcx                         // the end of the text
    cmp eax, #1
    b.ne 4f
    bl cstr_len                     // (js_valid stops at a byte 0, behind which there may be more)
    add rax, rsi, rdx
    cmp rax, rcx
    b.ne 199f
    POP x30
    b pb_json
199:
4:  cmp rsi, rcx
    b.hs 5f
    PUSH rcx
    bl pb_guard
    POP rcx
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    sub rcx, rcx, rsi
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
    POP x30
    ret
5:  LA rsi, dh_none
    POP x30
    b pb_cstr

# What tools gave: the message rbx and all behind it that have the role "tool", in the order
# they came, in one turn of the user -> rbx = the message behind them, or 0.  Clobbers all caller-saved
# registers.
dh_results:
    PUSH x30
    LA rsi, dh_user
    bl dh_turn
1:  mov eax, #DH_RES
    bl dh_put
    bl dc_content
    mov eax, #DH_ENDR
    bl dh_put
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbz rax, dh_end
    bl dc_role
    cmp eax, #3
    b.eq 1b
    b dh_end

# Behind prompt_tokens, rax = n_ids: a call that must be made is opened, with a named function up to
# its arguments, and that text is in cap as if the model had written it -> rax = n_ids.
# Clobbers all caller-saved registers.
dh_force:
    PUSH x30
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cbz t0, 9f
    adrp t0, id_tc
    ldr edx, [t0, :lo12:id_tc]
    cmn edx, #1
    b.eq 9f
    adrp t1, dn_ctx                 // (too long already)
    ldr t0, [t1, :lo12:dn_ctx]
    cmp rax, t0
    b.hs 9f
    adrp t0, ids
    ldr rcx, [t0, :lo12:ids]
    str edx, [rcx, rax, lsl #2]
    add rax, rax, #1
    adrp t0, n_ids
    str rax, [t0, :lo12:n_ids]
    mov t0, #1
    adrp t1, in_tool
    str t0, [t1, :lo12:in_tool]
    adrp t0, cap
    ldr rax, [t0, :lo12:cap]
    adrp t0, cap_p
    str rax, [t0, :lo12:cap_p]
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cmp t0, #2
    b.ne 8f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tool_choice
    bl js_get
    mov rsi, rax
    cbz rax, 8f
    LA rdi, k_function
    bl js_get
    mov rsi, rax
    cbz rax, 8f
    LA rdi, k_name
    bl js_get
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 8f
    PUSH rbx
    mov rbx, rax
    mov rsi, rax
    bl js_skip
    sub rax, rax, rbx
    cmp rax, #DH_NAME
    b.hs 7f
    mov rsi, rbx
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    bl js_str
    mov rbx, rdi
    adrp t0, cap
    ldr rdi, [t0, :lo12:cap]
    LA rsi, dh_open
    bl dh_copy
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    mov rdx, rbx
    sub rdx, rdx, rsi
    bl js_esc
    LA rsi, dh_behind
    bl dh_copy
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
    mov ecx, #DH_ROOM
    bl tok_encode
    adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    add t0, t0, rax
    adrp t2, n_ids
    str t0, [t2, :lo12:n_ids]
7:  POP rbx
8:  adrp t0, n_ids
    ldr rax, [t0, :lo12:n_ids]
9:  POP x30
    ret

# The text at rsi without its 0 to rdi, which moves on.  Clobbers al, rsi.
dh_copy:
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 1f
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    b dh_copy
1:  ret

# In chat_complete, in the place of its call of tool_expect: the frame of a call as drafts is
# for the big model alone.
dh_expect:
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, tool_expect
    ret

# In take_token (chat.s), at the token that opens a call, in the place of its call of
# flush_content.  No grammar keeps a small model from opening a call inside another: what stood
# in that one is a call or text, as at the end of an answer.  When it was the only call allowed, or
# text with a stop string, the new one is not opened.  Clobbers all caller-saved registers.
dh_again:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cbnz t0, 199f
    POP x30
    b flush_content
199:
    adrp t1, in_tool
    ldr t0, [t1, :lo12:in_tool]
    cbnz t0, 199f
    POP x30
    b flush_content
199:
    adrp t0, in_tool
    str xzr, [t0, :lo12:in_tool]
    bl tool_finish
    adrp t1, stop_hit
    ldr t0, [t1, :lo12:stop_hit]
    cbnz t0, 8f
    adrp t1, dh_one
    ldr t0, [t1, :lo12:dh_one]
    cbnz t0, 199f
    POP x30
    b flush_content
199:
    adrp t1, n_tc
    ldr t0, [t1, :lo12:n_tc]
    cbnz t0, 199f
    POP x30
    b flush_content
199:
8:  add sp, sp, #16                 // (back to the caller of take_token)
    POP x30
    ret

# In tool_finish (chat.s), in the place of its call of mem_find, whose arguments these are, with
# five registers and the return address on the stack: the text of a call, cap .. cap_p, closed
# by a 0.  A JSON object with a name goes on at tf_emit: r12, r13 = the name and its length, argj .. r14 =
# the arguments without their last brace.  They stay as the model wrote them; none are {}.
# Anything else is no call -> rax = 0, and the text gets its marks back.
# A second brace before the object, and one more behind it, are passed over: the text of some
# templates shows a call so (DTB_TWICE), and Qwen2.5 1.5B writes what it was shown.
dh_find:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cbnz t0, 199f
    POP x30
    b mem_find
199:
    mov ebx, #0                     // the place of a brace that was taken away
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    bl cstr_len                     // (js_valid stops at a byte 0, behind which there may be more)
    add rdx, rdx, rsi
    adrp t1, cap_p
    ldr t0, [t1, :lo12:cap_p]
    cmp rdx, t0
    b.ne 9f
    bl js_ws
    mov r13d, #0                    // 1: {{
    ldrh t0w, [rsi]
    mov t1w, #0x7b7b
    cmp t0w, t1w
    b.ne 11f
    add r13d, r13d, #1
    add rsi, rsi, #1
11: mov r12, rsi
    bl js_valid
    cmp eax, #1
    b.eq 13f
    cbz r13d, 9f
    adrp t0, cap_p
    ldr rdx, [t0, :lo12:cap_p]
12: sub rdx, rdx, #1                // (there is a brace before r12)
    ldrb t0w, [rdx]
    cmp t0w, #' '
    b.ls 12b
    ldrb t0w, [rdx]
    cmp t0w, #'}'
    b.ne 9f
    strb wzr, [rdx]
    mov rbx, rdx
    mov rsi, r12
    bl js_valid
    cmp eax, #1
    b.ne 9f
13: mov rsi, r12
    LA rdi, k_name
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 9f
    ldrb t0w, [rax, #1]
    cmp t0w, #'"'
    b.eq 9f
    mov r13, rax                    // r13 = the name
    mov rsi, r12
    LA rdi, k_arguments
    bl js_get
    adrp t0, argj
    ldr rdi, [t0, :lo12:argj]
    cbz rax, 2f
    mov rsi, rax
    ldrb t0w, [rax]
    cmp t0w, #'n'
    b.eq 2f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 1f
    bl js_str                       // a string that holds the object
    strb wzr, [rdi]
    adrp t0, argj
    ldr rsi, [t0, :lo12:argj]
    bl cstr_len
    add rdx, rdx, rsi
    cmp rdx, rdi
    b.ne 9f
    bl js_valid
    adrp t0, argj
    ldr rsi, [t0, :lo12:argj]
    mov rdi, rsi
    cmp eax, #1
    b.ne 9f
    bl js_ws
1:  ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 9f
    mov r15, rsi
    bl js_skip
    sub rcx, rax, #1
    sub rcx, rcx, r15
    mov rsi, r15
    REP_MOVSB                       // (to a lower address or another buffer)
    b 3f
2:  mov t0w, #'{'
    strb t0w, [rdi]
    add rdi, rdi, #1
3:  mov r14, rdi
    mov rsi, r13                    // the name last: it is written over the text
    adrp t0, cap
    ldr rdi, [t0, :lo12:cap]
    mov r12, rdi
    bl js_str
    mov r13, rdi
    sub r13, r13, r12
    add sp, sp, #16
    b tf_emit
9:  cbz rbx, 91f
    mov t0w, #'}'
    strb t0w, [rbx]
91: adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    LA rsi, dh_t_tc
    bl dh_copy
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
    adrp t0, dh_etc                 // closed by its mark, or by the end of the answer
    ldr eax, [t0, :lo12:dh_etc]
    adrp t1, dnc_pend
    ldr t0, [t1, :lo12:dnc_pend]
    cmp t0, rax
    b.ne 8f
    adrp t0, cap_p
    ldr rdi, [t0, :lo12:cap_p]
    LA rsi, dh_t_etc
    bl dh_copy
    adrp t0, cap_p
    str rdi, [t0, :lo12:cap_p]
8:  mov eax, #0
    POP x30
    ret
