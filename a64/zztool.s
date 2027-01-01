# AArch64.  Written by tools/a64/port.py from src/zztool.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Tools with the small models of zzchat.s (D129): the form of Qwen2.5 and Qwen3, which Hermes
# has too, and Granite 4's, whose calls are the same.  A call is a JSON object between two
# marks that are tokens,
# <tool_call> LF {"name": "NAME", "arguments": {...}} LF </tool_call>
# and since D130 Qwen3.5's and Granite 4.2's, whose calls are those of the big model,
# <tool_call> LF <function=NAME> LF <parameter=KEY> LF VALUE LF </parameter> LF ... </function> LF </tool_call>
# the tools stand in the system turn as JSON between two fixed texts, and what they gave is
# a user's turn with <tool_response> LF text LF </tool_response> for each.  Qwen3-Coder (D132) has the
# calls of Qwen3.5 and writes its tools out key by key (zzcoder.s).
#
# dh_start    dc_start        the fixed texts, once: a mark in them that the vocabulary has
# as a token is one, any other is letters
# dh_begin    dnc_prompt      what a request says about tools
# dh_system, dh_list, dh_calls, dh_past, dh_results     the places in the prompt
# dh_force    dnc_prompt      tool_choice "required" or a function: the prompt opens the call
# dh_again    take_token      (chat.s) a call that is opened inside another
# dh_find     tool_finish     (chat.s) the text of a call, read as JSON
# dh_expect   chat_complete   (chat.s) no drafts here
# Since D133 Llama 3.1's and 3.2's, whose call has no marks: zzllama.s; since D137 Mistral's: zzmtool.s; since D149 MiMo's and
# MiniCPM5's: zzxcall.s.
#
# The answer is taken apart by chat.s as with the big model: id_tc and id_etc are the two
# marks while a request has tools, and -1 for every other, where the marks are text.
# Since D131 a call in JSON is held to the grammar of zzcall.s; what is no object with a name (the
# list did not fit, or max_tokens has cut the call) is given as text, marks and all.  A call of the
# other three forms is held to the grammar of gen.s and read by tool_finish, as the big model's.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

.equ DH_HEAD, 0                     // the texts in dh_t: before the tools and behind them,
.equ DH_TAIL, 1
.equ DH_CALL, 2                     // a call: before the name, before the arguments, the end,
.equ DH_ARGS, 3
.equ DH_ENDC, 4
.equ DH_RES, 5                      // and around what a tool gave
.equ DH_ENDR, 6
.equ DH_PAR, 7                      // a parameter of a call that is no JSON: before its name, behind it, and behind the value
.equ DH_KEYED, 8
.equ DH_ENDP, 9
.equ DH_NAME, 200                   // bytes of a name as sent that can be forced (as in force_tool)
.equ DH_ROOM, 1400                  // tokens of the beginning of a forced call at most

.section zcode,"ax",@progbits
.globl dh_tool, dh_text, dh_copy, dh_forced, dh_object // zzmtool.s, zzplain.s
.globl dh_put, dh_args, dh_mark, dh_tok, dh_vend, dh_type, dh_start, dh_begin, dh_system, dh_list, dh_calls, dh_past, dh_results, dh_force, dh_again, dh_find, dh_expect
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
dh_x1:
    .ascii "# Tools\n\n"
dh_xq:
    .asciz "You have access to the following functions:\n\n<tools>"
dh_x2:
    .ascii "\n</tools>\n\nIf you choose to call a function ONLY reply in the following format with NO suffix:\n\n"
    .ascii "<tool_call>\n<function=example_function_name>\n<parameter=example_parameter_1>\nvalue_1\n</parameter>\n"
    .ascii "<parameter=example_parameter_2>\nThis is the value for the second parameter\nthat can span\nmultiple lines\n</parameter>\n"
    .ascii "</function>\n</tool_call>\n\n<IMPORTANT>\nReminder:\n"
    .ascii "- Function calls MUST follow the specified format: an inner <function=...></function> block must be nested within <tool_call></tool_call> XML tags\n"
    .ascii "- Required parameters MUST be specified\n"
    .ascii "- You may provide optional reasoning for your function call in natural language BEFORE the function call, but NOT after\n"
    .ascii "- If there is no function call available, answer the question like normal with your current knowledge and do not tell the user about function calls\n"
    .asciz "</IMPORTANT>"
dh_x35:
    .asciz "<tool_call>\n<function="
    .asciz ">\n"
    .asciz "</function>\n</tool_call>"
    .asciz "\n<tool_response>\n"
    .asciz "\n</tool_response>"
    .asciz "<parameter="
    .asciz ">\n"
    .asciz "\n</parameter>\n"
    .byte 0
dh_x42:
    .asciz "<tool_call>\n<function="
    .asciz ">\n"
    .asciz "</function>\n</tool_call>"
    .asciz "<tool_response>\n"
    .asciz "\n</tool_response>\n"
    .asciz "<parameter="
    .asciz ">\n"
    .asciz "\n</parameter>\n"
    .byte 0
dh_behindx:
    .asciz ">\n"
dh_true:
    .asciz "True"
dh_false:
    .asciz "False"
dh_null:
    .asciz "None"
dh_xopen:
    .asciz "\n<function="
dh_t_vend:
    .ascii "\n</parameter>\n"
.equ DH_T_VEND, . - dh_t_vend
    .byte 0
dh_xend:
    .ascii "</function>"
.equ DH_XEND, .-dh_xend
dh_k_strict:
    .asciz "strict"
dh_k_defer:
    .asciz "defer_loading"
dh_colon:
    .asciz ": "
dh_comma:
    .asciz ", "
dh_brace:
    .asciz "{"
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
dh_behind3:
    .asciz "\", \"parameters\":"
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
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ne 199f
    POP x30
    b l3_start
199:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.lo 199f
    POP x30
    b xc_start
199:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ls 199f
    POP x30
    b mt_start
199:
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
    b.lo 2f
    LA rsi, dh_g1
    LA r12, dh_g2
    b.eq 2f
    LA rsi, dh_x1
    LA r12, dh_x2
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #5
    b.ne 2f
    adrp t1, dh_way
    ldr t0, [t1, :lo12:dh_way]
    cmp t0, #3
    b.eq 2f
    LA rsi, dh_xq
2:  bl dh_text
    mov rsi, r12
    bl dh_text
    LA r12, dh_both
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.lo 3f
    LA r12, dh_x35
    b.eq 3f
    LA r12, dh_x42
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

# The text at rsi goes to the entry of dh_t at rbx, which moves on.
# Clobbers all caller-saved registers.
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
    adrp t0, l3_on
    str rax, [t0, :lo12:l3_on]
    adrp t0, l3_held
    str rax, [t0, :lo12:l3_held]
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, rax
    b.eq 9f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.hs 101f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.hs 102f
101:
    bl jt_begin                     // (tg_build has made the grammar, for the big model's calls)
    b 0f
102:
    bl sa_params                    // (their calls are read by tg_feed)
0:  mov t0w, #-1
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
    adrp t1, hy_on                  // (what stands for it with channels, <|call|>, ends an answer)
    ldr t0, [t1, :lo12:hy_on]
    cbnz t0, 1f
    adrp t0, body                   // (it also made "xools" of the key, if there was one:
    ldr rsi, [t0, :lo12:body]
    LA rdi, dh_k_xools              // without tools the marks are text)
    bl js_get
    mov rsi, rax
    bl js_first
    cbz rax, 1f
    adrp t0, dh_tc                  // (-1: Llama 3's calls need no mark)
    ldrsw rax, [t0, :lo12:dh_tc]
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
    adrp t1, dh_form                // Llama 3's: one call is the whole answer
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ne 2f
    mov t0, #1
    adrp t1, l3_on
    str t0, [t1, :lo12:l3_on]
    mov t0, #1
    adrp t1, dh_one
    str t0, [t1, :lo12:dh_one]
    POP x30
    ret
2:  adrp t1, hy_single              // a template that writes the first call of an answer alone
    ldr t0, [t1, :lo12:hy_single]
    cbnz t0, 3f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, dh_k_par
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'f'
    b.ne 9f
3:  mov t0, #1                      // the answer ends behind its first call (dnc_next)
    adrp t1, dh_one
    str t0, [t1, :lo12:dh_one]
9:  POP x30
    ret

# Append the text eax of dh_t.  Clobbers rax, rcx, rsi, rdi.
dh_put:
    PUSH x30
.Ldh_put_in:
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
# of the template, and the tools -> rbx = the message behind it, or 0.  (Qwen3.5's: dc_sys35.)
# Clobbers all caller-saved registers.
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
    mov r12, r15
    bl dc_content
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #4
    b.ne 3f
    cmp r15, r12                    // (Granite 4.2's: an empty text is none)
    b.eq 4f
    b 3f
2:  adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #5
    b.ne 22f
    LA rsi, dq_sys                  // Qwen3-Coder's, which stands there with tools only
    adrp t1, dh_help
    ldr t0, [t1, :lo12:dh_help]
    cbz t0, 21f
    LA rsi, dq_help
21: bl pb_cstr
    b 3f
22: adrp t0, dnc_sys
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
4:  bl dh_list
    POP r12
    b dh_end

# The tools between the two texts.  Clobbers all caller-saved registers.
dh_list:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #5
    b.ne 199f
    POP x30
    b dq_list
199:
    PUSH r12
    mov eax, #DH_HEAD
    bl dh_put
    adrp t0, dh_tools
    ldr r12, [t0, :lo12:dh_tools]
5:  ldrb t0w, [r12]                 // (anything that is not an object is left out)
    cmp t0w, #'{'
    b.ne 8f
    bl dh_later
    b.eq 8f
    LA rsi, dh_nl
    bl pb_cstr
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #4
    b.eq 9f
    bl dh_tool
8:  mov rsi, r12
    bl js_next
    mov r12, rax
    cbnz rax, 5b
    mov eax, #DH_TAIL
    POP r12
    b .Ldh_put_in
9:  mov rsi, r12                    // Granite 4.2: the function alone
    LA rdi, k_function
    bl js_get
    cmp rax, #0
    csel rax, r12, rax, eq
    mov rsi, rax
    bl dh_bared
    b 8b

# Append the tool r12 as JSON: as it was sent, or a bare function with what stands around one.  Clobbers all caller-saved registers.
dh_tool:
    PUSH x30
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
    POP x30
    b pb_json
6:  mov rcx, r12                    // a bare function
7:  PUSH rcx
    LA rsi, dh_bare1
    bl pb_cstr
    POP rsi
    bl pb_json
    LA rsi, dh_bare2
    POP x30
    b pb_cstr

# Is the object r12 a tool that Granite 4.2's template leaves out of the list, to be loaded later?
# -> ZF set = yes.  Clobbers all caller-saved registers.
dh_later:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #4
    b.ne 9f
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    cmp rax, #0
    csel rax, r12, rax, eq
    mov rsi, rax
    LA rdi, dh_k_defer
    bl js_get
    cbz rax, 8f
    ldrb t0w, [rax]
    cmp t0w, #'t'
    POP x30
    ret
8:  orr eax, eax, #1
    cmp eax, #0
9:  POP x30
    ret

# Append the object rsi (a function) without its members "strict" and "defer_loading".  Clobbers all
# caller-saved registers.
dh_bared:
    PUSH x30
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.eq 199f
    POP x30
    b pb_json
199:
    PUSH rbx
    PUSH r12
    PUSH rsi
    LA rsi, dh_brace
    bl pb_cstr
    POP rsi
    mov r12, r15                    // r12 = the first member goes here
    bl js_obj_first
1:  mov rbx, rax                    // rbx = a key
    cbz rax, 5f
    mov rsi, rbx
    LA rdi, dh_k_strict
    bl js_is_str
    b.eq 4f
    mov rsi, rbx
    LA rdi, dh_k_defer
    bl js_is_str
    b.eq 4f
    cmp r15, r12
    b.eq 2f
    LA rsi, dh_comma
    bl pb_cstr
2:  mov rsi, rbx
    bl pb_json
    LA rsi, dh_colon
    bl pb_cstr
    mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    bl pb_json
4:  mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    bl js_obj_next
    b 1b
5:  POP r12
    POP rbx
    LA rsi, dh_bare2
    POP x30
    b pb_cstr

# The calls of the answer rbx, behind its text; dh_some = 1: a line feed stands before the
# first too, and with Qwen3.5's and Qwen3-Coder's form two (with MiMo's none stands before any); r12 = the text with the latter.  Clobbers all caller-saved registers.
dh_calls:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cbz t0, 9f
    bl dc_calls
    b.eq 9f
    PUSH r12
    PUSH r13
    PUSH rax
    bl dq_trim                      // (r12 is the text yet)
    POP r12
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.eq 0f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #5
    b.ne 1f
0:  adrp t1, dh_some
    ldr t0, [t1, :lo12:dh_some]
    cbz t0, 1f
    LA rsi, dh_nl
    bl pb_cstr
1:  adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.eq 2f
    adrp t1, dh_some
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
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.hs dh_params
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.hs 1f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.hs dh_params
1:  cbz rsi, 5f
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

# The same as a parameter for each member; what is no object has none.
dh_params:
    cbz rsi, 9f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 1f
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    bl js_str
    strb wzr, [rdi]
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl cstr_len
    add rdx, rdx, rsi
    cmp rdx, rdi                    // (js_valid stops at a byte 0, behind which there may be more)
    b.ne 9f
    bl js_valid
    cmp eax, #1
    b.ne 9f
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl js_ws
1:  ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 9f
    PUSH rbx
    PUSH r12
    bl js_obj_first
2:  mov rbx, rax                    // rbx = a key, r12 = its value
    cbz rax, 8f
    mov eax, #DH_PAR
    bl dh_put
    mov rsi, rbx
    bl pb_str
    mov eax, #DH_KEYED
    bl dh_put
    mov rsi, rbx
    bl js_obj_val
    mov r12, rax
    mov rsi, rax
    bl dh_value
    mov eax, #DH_ENDP
    bl dh_put
    mov rsi, r12
    bl js_obj_next
    b 2b
8:  POP r12
    POP rbx
9:  POP x30
    ret

# Append the value rsi of a parameter: a text as it is, an object or an array as JSON, the rest as Python
# writes it, or with DTB_JSON as JSON, too.  (Numbers stay as sent.)  Clobbers all
# caller-saved registers.
dh_value:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #5
    b.eq dq_value
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #11
    b.eq xc_value
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq pb_str
    adrp t1, dh_json
    ldr t0, [t1, :lo12:dh_json]
    cbnz t0, pb_json
    LA rcx, dh_true
    uxtb t0w, eax
    cmp t0w, #'t'
    b.eq 1f
    LA rcx, dh_false
    uxtb t0w, eax
    cmp t0w, #'f'
    b.eq 1f
    LA rcx, dh_null
    uxtb t0w, eax
    cmp t0w, #'n'
    b.ne pb_json
1:  mov rsi, rcx
    b pb_cstr

# Granite 4.2's: the text of the earlier answer rbx, which has calls, and the calls, r14 = the last
# question or 0.  Behind that question the text is dc_past's; before it <think></think> and the text
# without its reasoning and the white space around it, with no line feed between them.  Clobbers all
# caller-saved registers, r12 and r13.
dh_past:
    PUSH x30
    cmp rbx, r14
    b.lo 1f
    bl dc_past
    b 8f
1:  adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    bl pb_special
    mov r12, r15
    bl dc_content
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 9f
    strb wzr, [r15]
    mov r13d, #0                    // r13 = behind the last </think>
    mov rsi, r12
2:  mov rdx, r15
    LA rdi, dc_t_ethink
    bl mem_find
    cbz rax, 3f
    add r13, rax, #8
    mov rsi, r13
    b 2b
3:  cbnz r13, 5f
    mov r13, r12
    mov rsi, rbx                    // none: a <think> alone ends the text, unless the reasoning came
    LA rdi, k_reasoning_content     // beside it, which has both marks
    bl js_get
    cbz rax, 4f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 4f
    PUSH r15
    mov rsi, rax
    add rdi, r15, #1
    bl js_str
    mov r15, rdi
    ldr rdi, [sp]
    add rdi, rdi, #1
    PUSH rdi
    bl dc_trim
    POP rdi
    cmp r15, rdi
    POP r15
    b.ne 5f
4:  mov rsi, r12
    mov rdx, r15
    LA rdi, dc_t_think
    bl mem_find
    cmp rax, #0
    csel r15, rax, r15, ne
5:  mov rsi, r13
    mov rcx, r15
    sub rcx, rcx, rsi
    mov rdi, r12
    REP_MOVSB
    mov r15, rdi
    mov rdi, r12
    bl dc_trim
8:  LA rsi, dh_nl
    bl pb_cstr
    adrp t0, dh_some
    str xzr, [t0, :lo12:dh_some]
    bl dh_calls
    LA rsi, dh_nl
    POP x30
    b pb_cstr
9:  POP x30
    ret

# What tools gave: the message rbx and all behind it that have the role "tool", in the order
# they came, in one turn of the user -> rbx = the message behind them, or 0.  Clobbers all caller-saved
# registers.
dh_results:
    PUSH x30
    PUSH r12
    adrp t1, dh_first               // (some templates open no turn for the first message, Qwen3-Coder's for the first behind the system text)
    ldr t0, [t1, :lo12:dh_first]
    cmp rbx, t0
    b.eq 1f
    LA rsi, dh_user
    bl dh_turn
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #4
    b.lo 1f
    LA rsi, dh_nl
    bl pb_cstr
1:  mov eax, #DH_RES
    bl dh_put
    mov r12, r15
    bl dc_content
    bl dc_trim35
    mov eax, #DH_ENDR
    bl dh_put
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbz rax, 2f
    bl dc_role
    cmp eax, #3
    b.eq 1b
2:  POP r12
    b dh_end

# Behind prompt_tokens, rax = n_ids: a call that must be made is opened, with a named function up to
# its arguments, and that text is in cap as if the model had written it, and the reader of the grammar
# is behind it -> rax = n_ids.  Clobbers all caller-saved registers.
dh_force:
    PUSH x30
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cbz t0, 9f
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 199f
    POP x30
    b hy_forced
199:
    adrp t1, l3_on
    ldr t0, [t1, :lo12:l3_on]
    cbnz t0, 91f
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
92: mov t0, #1
    adrp t1, in_tool
    str t0, [t1, :lo12:in_tool]
    adrp t0, cap
    ldr rax, [t0, :lo12:cap]
    adrp t0, cap_p
    str rax, [t0, :lo12:cap_p]
    mov edi, #1
    bl tg_forced
    adrp t1, l3_on
    ldr t0, [t1, :lo12:l3_on]
    cbnz t0, 101f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.hi 101f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.hs 0f
101:
    bl jt_open
0:  adrp t1, tc_force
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
    adrp t1, l3_on
    ldr t0, [t1, :lo12:l3_on]
    cbnz t0, 1f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.hi mt_forced
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.lo 1f
    LA rsi, dh_xopen
    bl dh_copy
    strb wzr, [rbx]
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl dh_copy
    LA rsi, dh_behindx
    bl dh_copy
    PUSH rdi
    mov edi, #2
    bl tg_forced
    POP rdi
    b 2f
1:  LA rsi, dh_open
    adrp t1, l3_on
    ldr t0, [t1, :lo12:l3_on]
    cbz t0, 11f
    add rsi, rsi, #1                // (no mark stands before it, and no line feed)
11: adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #1
    b.ne 12f
    adrp t1, mt_kind                // (jv_forms: a template that is run and writes none)
    ldr t0, [t1, :lo12:mt_kind]
    cmp t0, #1
    b.ne 12f
    add rsi, rsi, #1
12: bl dh_copy
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    mov rdx, rbx
    sub rdx, rdx, rsi
    bl js_esc
    LA rsi, dh_behind
    LA rax, dh_behind3
    adrp t1, l3_on
    ldr t0, [t1, :lo12:l3_on]
    cmp t0, #0
    csel rsi, rax, rsi, ne
    bl dh_copy
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    bl jt_given
dh_forced:
                                    // the text cap .. rdi goes behind the prompt (zzmtool.s comes here, too)
2:  adrp t0, cap_p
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
    bl tok_behind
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
91: adrp t1, dn_ctx                 // Llama 3's: the call has no mark
    ldr t0, [t1, :lo12:dn_ctx]
    cmp rax, t0
    b.hs 9b
    mov t0, #1
    adrp t1, l3_held
    str t0, [t1, :lo12:l3_held]
    b 92b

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
# for the big model alone.  Clobbers all caller-saved registers.
dh_expect:
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, tool_expect
    ret

# In take_token (chat.s), at the token that opens a call, in the place of its call of
# flush_content.  Where no grammar holds the calls a model may open one inside another: what stood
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
    adrp t0, l3_held                // (the new one has its mark)
    str xzr, [t0, :lo12:l3_held]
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

# In dnc_tgt (zzchat.s), in the place of tg_tok: may the token edi come next in a call?  The reader
# takes "<parameter=" also when no parameter is left that it could name, and no token goes on from
# there: here that is no.  -> eax = 1 or 0.  Clobbers all caller-saved registers.
dh_tok:
    PUSH x30
    bl tg_tok
    cbz eax, 9f
    adrp t1, tg_st+TS_ST
    ldr t0, [t1, :lo12:tg_st+TS_ST]
    cbz t0, 9f                      // (tg_tmp may be that of another token)
    LA r8, tg_tmp                   // the reader behind the token
    ldr rcx, [r8]
    cmp rcx, #8
    b.ne 2f
    ldr t0, [r8, #TS_NL]            // (a value ends with a line feed: the last of the white space must be one)
    cbnz t0, 9f
    ldr t0, [r8, #TS_WS]
    cmp t0, #32
    b.hs 8f
    POP x30
    ret
2:  cmp rcx, #1
    ldr t0, [r8, #TS_LN]
    csel rcx, t0, rcx, eq
    cmp rcx, #5
    b.ne 9f
    ldr t0, [r8, #TS_NLEN]          // (a name that has begun is one that may come)
    cbnz t0, 9f
    ldr rdx, [r8, #TS_TOOL]
    lsl rdx, rdx, #5
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rdx, rdx, t0
    ldr rcx, [rdx, #16]
    ldr t0, [r8, #TS_SEEN]
    cmp rcx, t0
    b.ne 9f                         // required ones are missing
    ldr ecx, [rdx, #12]
    ldr edx, [rdx, #8]
    lsl rdx, rdx, #4
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rdx, rdx, t0
1:  subs ecx, ecx, #1
    b.lo 8f
    ldr t0w, [rdx, #(TG_POFF+12)]
    cmp t0w, #0
    add rdx, rdx, #16
    b.ne 1b
    POP x30                         // an optional one
    ret
8:  mov eax, #0
9:  POP x30
    ret

# In tool_finish, in the place of its call of mem_find for the end of a value, whose arguments these are:
# under the grammar a value ends where the reader ended it, and "</parameter>" alone is text.  The text of a call that was
# cut may end before the last line feed of that: this is taken for the end, too.  -> rax.  Clobbers rcx, rsi, rdi, r8.
dh_vend:
    PUSH x30
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbnz t0, 199f
    POP x30
    b mem_find
199:
    PUSH rsi
    LA rdi, dh_t_vend
    bl mem_find
    POP rsi
    cbnz rax, 8f
    sub rax, rdx, #13
    cmp rax, rsi
    b.lo 7f
    mov rsi, rax
    mov ecx, #(DH_T_VEND-1)
    LA rdi, dh_t_vend
    REPE_CMPSB
    b.eq 8f
7:  mov eax, #0
    POP x30
    ret
8:  add rax, rax, #1                // (the line feed is not part of it)
    POP x30
    ret

# In tool_finish, in the place of its call of schema_type: the types of the parameter keybuf of the function
# r12, r13 = its name and length, for the value rbx.  The table of the grammar has the names as they are, the request may
# have them with escapes.  -> eax.  Clobbers all caller-saved registers.
dh_type:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.ne 5f
    adrp t1, mt_kind                // (jv_forms: a template that is run and writes a text in quotation marks)
    ldr t0, [t1, :lo12:mt_kind]
    cmp t0, #1
    b.ne 5f
    mov rsi, rbx                    // so may the model: a value that is a text of JSON is that text
    bl js_valid
    cmp eax, #6
    b.ne 5f
    mov eax, #0                     // (no type: tool_finish takes the JSON as it is)
    POP x30
    ret
5:  adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbnz t0, 199f
    POP x30
    b schema_type
199:
    LA rsi, keybuf
    bl cstr_len
    mov r8, rdx                     // r8 = the length of the parameter's name
    adrp t0, tg_tab
    ldr r9, [t0, :lo12:tg_tab]
    mov r10, r9                     // r10 = a tool
    adrp t0, tg_nt
    ldr r11, [t0, :lo12:tg_nt]
1:  subs r11, r11, #1
    b.hs 199f
    POP x30
    b schema_type
199:
    ldr ecx, [r10, #4]
    cmp rcx, r13
    b.ne 2f
    ldr edi, [r10]
    add rdi, r9, rdi
    add rdi, rdi, #40960
    mov rsi, r12
    REPE_CMPSB
    b.eq 3f
2:  add r10, r10, #32
    b 1b
3:  ldr r11d, [r10, #12]
    ldr r10d, [r10, #8]
    lsl r10, r10, #4
    add r10, r9, r10                // r10 = a parameter of it
    add r10, r10, #8192
4:  subs r11, r11, #1
    b.hs 199f
    POP x30
    b schema_type
199:
    ldr ecx, [r10, #4]
    cmp rcx, r8
    b.ne 5f
    ldr edi, [r10]
    add rdi, r9, rdi
    add rdi, rdi, #40960
    LA rsi, keybuf
    REPE_CMPSB
    b.eq 6f
5:  add r10, r10, #16
    b 4b
6:  ldr eax, [r10, #8]
    POP x30
    ret

# In tool_finish (chat.s), in the place of its call of mem_find, whose arguments these are, with
# five registers and the return address on the stack: the text of a call, cap .. cap_p, closed
# by a 0.  A JSON object with a name goes on at tf_emit: r12, r13 = the name and its length, argj .. r14 =
# the arguments without their last brace.  They stay as the model wrote them; none are {}.
# Anything else is no call -> rax = 0, and the text gets its marks back.
# A second brace before the object, and one more behind it, are passed over: the text of some
# templates shows a call so (DTB_TWICE), and Qwen2.5 1.5B writes what it was shown.
# A call of the forms of dh_params is one when it names a function and ends with </function>: it goes on in
# tool_finish, as mem_find has it -> rax = its beginning.
# Clobbers all caller-saved registers, rbx, r12, r13, r14 and r15.
dh_find:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cbnz t0, 199f
    POP x30
    b mem_find
199:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ls 199f
    POP x30
    b mt_find
199:
    mov ebx, #0                     // the place of a brace that was taken away
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.eq 10f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.lo 10f
    bl mem_find                     // (rdx, the end, stays)
    cbz rax, 9f
    add rcx, rax, #10
    ldrb t0w, [rcx]
    cmp t0w, #'>'
    b.eq 9f
4:  ldrb t0w, [rcx]
    cbz t0w, 9f
    ldrb t0w, [rcx]
    cmp t0w, #'>'
    add rcx, rcx, #1
    b.ne 4b
    adrp t1, tg_on                  // under the grammar its reader knows whether the function has ended
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, 5f                      // (the text of a value may end as a function does)
    adrp t0, tg_st+TS_ST
    ldr rsi, [t0, :lo12:tg_st+TS_ST]
    cbz rsi, 5f
    cmp rsi, #9
    b.eq 6f
    cmp rsi, #10
    b.eq 6f
    cmp rsi, #1
    b.ne 9f
    adrp t1, tg_st+TS_LN
    ldr t0, [t1, :lo12:tg_st+TS_LN]
    cmp t0, #9
    b.ne 9f
    adrp t0, tg_st+TS_LP
    ldr rsi, [t0, :lo12:tg_st+TS_LP]
    ldrb t0w, [rsi]                 // (all but its line feed is there)
    cmp t0w, #10
    b.ne 9f
6:  POP x30
    ret
5:  sub rsi, rdx, #11
    cmp rsi, rcx
    b.lo 9f
    sub rdx, rdx, #1
    ldrb t0w, [rdx]
    cmp t0w, #' '
    b.ls 5b
    LA rdi, dh_xend
    mov ecx, #DH_XEND
    REPE_CMPSB
    b.ne 9f
    POP x30
    ret
10: adrp t0, cap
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
13: bl dh_object
    b.lo 9f
    add sp, sp, #16
    b tf_emit
9:  cbz rbx, 91f
    mov t0w, #'}'
    strb t0w, [rbx]
91: LA rsi, dh_t_tc
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ne 92f
    adrp t1, l3_held                // (it began with a brace, or with the mark of Llama 3.1)
    ldr t0, [t1, :lo12:l3_held]
    cbnz t0, 8f
    LA rsi, l3_t_tag
92: adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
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

# Is the JSON object r12, a part of cap .. cap_p, a call?  -> CF set: no, and nothing is changed there; else what tf_emit takes (r12, r13, r14),
# the name written over the beginning of cap: it stands behind it, and is no shorter as it was written.  Clobbers r15 and all
# caller-saved registers.
dh_object:
    PUSH x30
    mov rsi, r12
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
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ne 14f
    LA rdi, k_parameters            // (Llama 3's; without them an object with a name is no call)
14: bl js_get
    adrp t0, argj
    ldr rdi, [t0, :lo12:argj]
    cbz rax, 21f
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
21: adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.eq 9f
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
    cmp xzr, xzr
    POP x30
    ret
9:  cmn xzr, xzr
    POP x30
    ret
