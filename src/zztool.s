# Tools with the small models of zzchat.s (D129): the form of Qwen2.5 and Qwen3, which Hermes
# has too, and Granite 4's, whose calls are the same.  A call is a JSON object between two
# marks that are tokens,
#   <tool_call> LF {"name": "NAME", "arguments": {...}} LF </tool_call>
# and since D130 Qwen3.5's and Granite 4.2's, whose calls are those of the big model,
#   <tool_call> LF <function=NAME> LF <parameter=KEY> LF VALUE LF </parameter> LF ... </function> LF </tool_call>
# the tools stand in the system turn as JSON between two fixed texts, and what they gave is
# a user's turn with <tool_response> LF text LF </tool_response> for each.  Qwen3-Coder (D132) has the
# calls of Qwen3.5 and writes its tools out key by key (zzcoder.s).
#
#   dh_start    dc_start        the fixed texts, once: a mark in them that the vocabulary has
#                               as a token is one, any other is letters
#   dh_begin    dnc_prompt      what a request says about tools
#   dh_system, dh_list, dh_calls, dh_past, dh_results     the places in the prompt
#   dh_force    dnc_prompt      tool_choice "required" or a function: the prompt opens the call
#   dh_again    take_token      (chat.s) a call that is opened inside another
#   dh_find     tool_finish     (chat.s) the text of a call, read as JSON
#   dh_expect   chat_complete   (chat.s) no drafts here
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

.equ DH_HEAD, 0                     # the texts in dh_t: before the tools and behind them,
.equ DH_TAIL, 1
.equ DH_CALL, 2                     # a call: before the name, before the arguments, the end,
.equ DH_ARGS, 3
.equ DH_ENDC, 4
.equ DH_RES, 5                      # and around what a tool gave
.equ DH_ENDR, 6
.equ DH_PAR, 7                      # a parameter of a call that is no JSON: before its name, behind it, and behind the value
.equ DH_KEYED, 8
.equ DH_ENDP, 9
.equ DH_NAME, 200                   # bytes of a name as sent that can be forced (as in force_tool)
.equ DH_ROOM, 1400                  # tokens of the beginning of a forced call at most

.section zcode,"ax",@progbits
.balign 32
.globl dh_tool, dh_text, dh_copy, dh_forced, dh_object      # zzmtool.s, zzplain.s
.globl dh_put, dh_args, dh_mark, dh_tok, dh_vend, dh_type, dh_start, dh_begin, dh_system, dh_list, dh_calls, dh_past, dh_results, dh_force, dh_again, dh_find, dh_expect
# A program without the model (tests/serve_stub.s) links this file too.
.weak dn_ctx

dh_c1:      .ascii "# Tools\n\nYou may call one or more functions to assist with the user query.\n\n"
            .asciz "You are provided with function signatures within <tools></tools> XML tags:\n<tools>"
dh_c2:      .ascii "\n</tools>\n\nFor each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n"
            .asciz "<tool_call>\n{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>"
dh_c3:      .ascii "\n</tools>\n\nFor each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n"
            .asciz "<tool_call>\n{{\"name\": <function-name>, \"arguments\": <args-json-object>}}\n</tool_call>"
dh_g1:      .ascii "You are a helpful assistant with access to the following tools. You may call one or more tools to assist with the user query.\n\n"
            .asciz "You are provided with function signatures within <tools></tools> XML tags:\n<tools>"
dh_g2:      .ascii "\n</tools>\n\nFor each tool call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n"
            .ascii "<tool_call>\n{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>."
            .asciz " If a tool does not exist in the provided list of tools, notify the user that you do not have the ability to fulfill the request."
dh_both:    .asciz "<tool_call>\n{\"name\": \""   # DH_CALL and on
            .asciz "\", \"arguments\": "
            .asciz "}\n</tool_call>"
            .asciz "\n<tool_response>\n"
            .asciz "\n</tool_response>"
            .byte 0
dh_x1:      .ascii "# Tools\n\n"
dh_xq:      .asciz "You have access to the following functions:\n\n<tools>"
dh_x2:      .ascii "\n</tools>\n\nIf you choose to call a function ONLY reply in the following format with NO suffix:\n\n"
            .ascii "<tool_call>\n<function=example_function_name>\n<parameter=example_parameter_1>\nvalue_1\n</parameter>\n"
            .ascii "<parameter=example_parameter_2>\nThis is the value for the second parameter\nthat can span\nmultiple lines\n</parameter>\n"
            .ascii "</function>\n</tool_call>\n\n<IMPORTANT>\nReminder:\n"
            .ascii "- Function calls MUST follow the specified format: an inner <function=...></function> block must be nested within <tool_call></tool_call> XML tags\n"
            .ascii "- Required parameters MUST be specified\n"
            .ascii "- You may provide optional reasoning for your function call in natural language BEFORE the function call, but NOT after\n"
            .ascii "- If there is no function call available, answer the question like normal with your current knowledge and do not tell the user about function calls\n"
            .asciz "</IMPORTANT>"
dh_x35:     .asciz "<tool_call>\n<function="
            .asciz ">\n"
            .asciz "</function>\n</tool_call>"
            .asciz "\n<tool_response>\n"
            .asciz "\n</tool_response>"
            .asciz "<parameter="
            .asciz ">\n"
            .asciz "\n</parameter>\n"
            .byte 0
dh_x42:     .asciz "<tool_call>\n<function="
            .asciz ">\n"
            .asciz "</function>\n</tool_call>"
            .asciz "<tool_response>\n"
            .asciz "\n</tool_response>\n"
            .asciz "<parameter="
            .asciz ">\n"
            .asciz "\n</parameter>\n"
            .byte 0
dh_behindx: .asciz ">\n"
dh_true:    .asciz "True"
dh_false:   .asciz "False"
dh_null:    .asciz "None"
dh_xopen:   .asciz "\n<function="
dh_t_vend:  .ascii "\n</parameter>\n"
.equ DH_T_VEND, . - dh_t_vend
    .byte 0
dh_xend:    .ascii "</function>"
.equ DH_XEND, .-dh_xend
dh_k_strict: .asciz "strict"
dh_k_defer: .asciz "defer_loading"
dh_colon:   .asciz ": "
dh_comma:   .asciz ", "
dh_brace:   .asciz "{"
dh_bare1:   .asciz "{\"type\": \"function\", \"function\": "
dh_bare2:   .asciz "}"
dh_nl:      .asciz "\n"
dh_nl2:     .asciz "\n\n"
dh_none:    .asciz "{}"
dh_open:    .asciz "\n{\"name\": \""
dh_behind:  .asciz "\", \"arguments\":"     # (the blank behind it belongs to the token that follows)
dh_behind3: .asciz "\", \"parameters\":"
dh_k_par:   .asciz "parallel_tool_calls"
dh_k_xools: .asciz "xools"
dh_t_tc:    .asciz "<tool_call>"
dh_t_etc:   .asciz "</tool_call>"
dh_user:    .asciz "user"
dh_sys:     .asciz "system"

# Behind dc_kinds, with a template that has the form: the texts.  Without the two marks as
# tokens the server has no tools.  Clobbers all caller-saved registers.
dh_start:
    cmp qword ptr [rip+dh_form], 0
    je 9f
    cmp qword ptr [rip+dh_form], 6
    je l3_start
    cmp qword ptr [rip+dh_form], 10
    jae xc_start
    cmp qword ptr [rip+dh_form], 6
    ja mt_start
    mov eax, [rip+dh_tc]
    call dh_mark
    jne 8f
    mov eax, [rip+dh_etc]
    call dh_mark
    jne 8f
    push rbx
    push r12
    lea rbx, [rip+dh_t]
    lea rsi, [rip+dh_c1]
    lea r12, [rip+dh_c2]
    cmp qword ptr [rip+dh_twice], 0
    je 1f
    lea r12, [rip+dh_c3]
1:  cmp qword ptr [rip+dh_form], 2
    jb 2f
    lea rsi, [rip+dh_g1]
    lea r12, [rip+dh_g2]
    je 2f
    lea rsi, [rip+dh_x1]
    lea r12, [rip+dh_x2]
    cmp qword ptr [rip+dh_form], 5
    jne 2f
    cmp qword ptr [rip+dh_way], 3
    je 2f
    lea rsi, [rip+dh_xq]
2:  call dh_text
    mov rsi, r12
    call dh_text
    lea r12, [rip+dh_both]
    cmp qword ptr [rip+dh_form], 3
    jb 3f
    lea r12, [rip+dh_x35]
    je 3f
    lea r12, [rip+dh_x42]
3:  mov rsi, r12
    call dh_text
    mov rsi, r12
    call cstr_len
    lea r12, [r12+rdx+1]
    cmp byte ptr [r12], 0
    jne 3b
    pop r12
    pop rbx
    ret
8:  mov qword ptr [rip+dh_form], 0
9:  ret

# The text at rsi goes to the entry of dh_t at rbx, which moves on.
# Clobbers all caller-saved registers.
dh_text:
    call cstr_len
    call dc_markup
    mov [rbx], rax
    mov [rbx+8], rdx
    add rbx, 16
    ret

# Is the token eax a mark by its kind in the file?  -> ZF.  Clobbers rax, rcx.
dh_mark:
    cmp eax, -1
    je 1f
    mov rcx, [rip+dnc_types]
    test rcx, rcx
    jz 1f
    mov eax, [rcx+rax*4]
    sub eax, 3                      # 3 control, 4 defined by the user
    and eax, -2
    ret
1:  or eax, 1                       # no
    ret

# A request begins, its settings are read (not one of a decision): the tools it offers ->
# dh_tools, and the marks of a call, which are none without tools or when the answer must be
# JSON.  Clobbers all caller-saved registers.
dh_begin:
    xor eax, eax
    mov [rip+dh_tools], rax
    mov [rip+dh_one], rax
    mov [rip+l3_on], rax
    mov [rip+l3_held], rax
    cmp [rip+dh_form], rax
    je 9f
    cmp qword ptr [rip+dh_form], 6
    jae 101f
    cmp qword ptr [rip+dh_form], 3
    jae 102f
101:call jt_begin                   # (tg_build has made the grammar, for the big model's calls)
    jmp 0f
102:call sa_params                  # (their calls are read by tg_feed)
0:  mov dword ptr [rip+id_tc], -1
    mov dword ptr [rip+id_etc], -1
    cmp qword ptr [rip+ban_id], -1  # tool_choice "none": the model cannot open a call either
    je 1f                           # (req_tool_choice took the id of the request before)
    mov qword ptr [rip+ban_id], -1
    cmp qword ptr [rip+hy_on], 0    # (what stands for it with channels, <|call|>, ends an answer)
    jne 1f
    mov rsi, [rip+body]             # (it also made "xools" of the key, if there was one:
    lea rdi, [rip+dh_k_xools]       # without tools the marks are text)
    call js_get
    mov rsi, rax
    call js_first
    test rax, rax
    jz 1f
    movsxd rax, dword ptr [rip+dh_tc]       # (-1: Llama 3's calls need no mark)
    mov [rip+ban_id], rax
1:  mov rsi, [rip+body]
    lea rdi, [rip+k_tools]
    call js_get
    mov rsi, rax
    call js_first
    test rax, rax
    jz 9f
    mov [rip+dh_tools], rax
    cmp qword ptr [rip+jc_on], 0
    jne 9f
    mov eax, [rip+dh_tc]
    mov [rip+id_tc], eax
    mov eax, [rip+dh_etc]
    mov [rip+id_etc], eax
    cmp qword ptr [rip+dh_form], 6  # Llama 3's: one call is the whole answer
    jne 2f
    mov qword ptr [rip+l3_on], 1
    mov qword ptr [rip+dh_one], 1
    ret
2:  cmp qword ptr [rip+hy_single], 0        # a template that writes the first call of an answer alone
    jne 3f
    mov rsi, [rip+body]
    lea rdi, [rip+dh_k_par]
    call js_get
    test rax, rax
    jz 9f
    cmp byte ptr [rax], 'f'
    jne 9f
3:  mov qword ptr [rip+dh_one], 1   # the answer ends behind its first call (dnc_next)
9:  ret

# Append the text eax of dh_t.  Clobbers rax, rcx, rsi, rdi.
dh_put:
    call pb_guard
    lea rsi, [rip+dh_t]
    shl eax, 4
    add rsi, rax
    mov rcx, [rsi+8]
    mov rsi, [rsi]
    mov rdi, r15
    rep movsb
    mov r15, rdi
    ret

# A turn begins (rsi = the role), and ends, in the form of the template.  Clobber rax, rcx, rsi.
dh_turn:
    cmp qword ptr [rip+dh_form], 2
    je dc_head
    push rsi
    mov eax, [rip+id_im_start]
    call pb_special
    pop rsi
    jmp pb_cstr
dh_end:
    cmp qword ptr [rip+dh_form], 2
    je dc_gend
    jmp dc_close

# The system turn of a request with tools, rbx = its first message: the system text, or that
# of the template, and the tools -> rbx = the message behind it, or 0.  (Qwen3.5's: dc_sys35.)
# Clobbers all caller-saved registers.
dh_system:
    push r12
    call dc_role
    mov r12d, eax
    lea rsi, [rip+dh_sys]
    call dh_turn
    cmp qword ptr [rip+dh_form], 2
    je 1f
    lea rsi, [rip+dh_nl]
    call pb_cstr
1:  test r12d, r12d
    jnz 2f
    mov r12, r15
    call dc_content
    mov rsi, rbx
    call js_next
    mov rbx, rax
    cmp qword ptr [rip+dh_form], 4
    jne 3f
    cmp r15, r12                    # (Granite 4.2's: an empty text is none)
    je 4f
    jmp 3f
2:  cmp qword ptr [rip+dh_form], 5
    jne 22f
    lea rsi, [rip+dq_sys]           # Qwen3-Coder's, which stands there with tools only
    cmp qword ptr [rip+dh_help], 0
    je 21f
    lea rsi, [rip+dq_help]
21: call pb_cstr
    jmp 3f
22: mov rsi, [rip+dnc_sys]
    test rsi, rsi
    jz 4f
    call pb_guard
    mov rcx, [rip+dnc_sysn]
    mov rdi, r15
    rep movsb
    mov r15, rdi
3:  lea rsi, [rip+dh_nl2]
    call pb_cstr
4:  call dh_list
    pop r12
    jmp dh_end

# The tools between the two texts.  Clobbers all caller-saved registers.
dh_list:
    cmp qword ptr [rip+dh_form], 5
    je dq_list
    push r12
    mov eax, DH_HEAD
    call dh_put
    mov r12, [rip+dh_tools]
5:  cmp byte ptr [r12], '{'         # (anything that is not an object is left out)
    jne 8f
    call dh_later
    je 8f
    lea rsi, [rip+dh_nl]
    call pb_cstr
    cmp qword ptr [rip+dh_form], 4
    je 9f
    call dh_tool
8:  mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jnz 5b
    mov eax, DH_TAIL
    pop r12
    jmp dh_put
9:  mov rsi, r12                    # Granite 4.2: the function alone
    lea rdi, [rip+k_function]
    call js_get
    test rax, rax
    cmovz rax, r12
    mov rsi, rax
    call dh_bared
    jmp 8b

# Append the tool r12 as JSON: as it was sent, or a bare function with what stands around one.  Clobbers all caller-saved registers.
dh_tool:
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    test rax, rax
    jz 6f
    push rax
    mov rsi, r12
    lea rdi, [rip+k_type]
    call js_get
    test rax, rax
    pop rcx
    jz 7f
    push rcx
    mov rsi, rax
    lea rdi, [rip+k_function]
    call js_is_str
    pop rcx
    jne 7f
    mov rsi, r12                    # complete as sent
    jmp pb_json
6:  mov rcx, r12                    # a bare function
7:  push rcx
    lea rsi, [rip+dh_bare1]
    call pb_cstr
    pop rsi
    call pb_json
    lea rsi, [rip+dh_bare2]
    jmp pb_cstr

# Is the object r12 a tool that Granite 4.2's template leaves out of the list, to be loaded later?
# -> ZF set = yes.  Clobbers all caller-saved registers.
dh_later:
    cmp qword ptr [rip+dh_form], 4
    jne 9f
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    test rax, rax
    cmovz rax, r12
    mov rsi, rax
    lea rdi, [rip+dh_k_defer]
    call js_get
    test rax, rax
    jz 8f
    cmp byte ptr [rax], 't'
    ret
8:  or eax, 1
9:  ret

# Append the object rsi (a function) without its members "strict" and "defer_loading".  Clobbers all
# caller-saved registers.
dh_bared:
    cmp byte ptr [rsi], '{'
    jne pb_json
    push rbx
    push r12
    push rsi
    lea rsi, [rip+dh_brace]
    call pb_cstr
    pop rsi
    mov r12, r15                    # r12 = the first member goes here
    call js_obj_first
1:  mov rbx, rax                    # rbx = a key
    test rax, rax
    jz 5f
    mov rsi, rbx
    lea rdi, [rip+dh_k_strict]
    call js_is_str
    je 4f
    mov rsi, rbx
    lea rdi, [rip+dh_k_defer]
    call js_is_str
    je 4f
    cmp r15, r12
    je 2f
    lea rsi, [rip+dh_comma]
    call pb_cstr
2:  mov rsi, rbx
    call pb_json
    lea rsi, [rip+dh_colon]
    call pb_cstr
    mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    call pb_json
4:  mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    call js_obj_next
    jmp 1b
5:  pop r12
    pop rbx
    lea rsi, [rip+dh_bare2]
    jmp pb_cstr

# The calls of the answer rbx, behind its text; dh_some = 1: a line feed stands before the
# first too, and with Qwen3.5's and Qwen3-Coder's form two (with MiMo's none stands before any); r12 = the text with the latter.  Clobbers all caller-saved registers.
dh_calls:
    cmp qword ptr [rip+dh_form], 0
    je 9f
    call dc_calls
    jz 9f
    push r12
    push r13
    push rax
    call dq_trim                    # (r12 is the text yet)
    pop r12
    cmp qword ptr [rip+dh_form], 3
    je 0f
    cmp qword ptr [rip+dh_form], 5
    jne 1f
0:  cmp qword ptr [rip+dh_some], 0
    je 1f
    lea rsi, [rip+dh_nl]
    call pb_cstr
1:  cmp qword ptr [rip+dh_form], 10
    je 2f
    cmp qword ptr [rip+dh_some], 0
    je 2f
    lea rsi, [rip+dh_nl]
    call pb_cstr
2:  mov qword ptr [rip+dh_some], 1
    mov eax, DH_CALL
    call dh_put
    mov r13, r12
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    test rax, rax
    cmovnz r13, rax
    mov rsi, r13
    lea rdi, [rip+k_name]
    call js_get
    mov rsi, rax
    call pb_content
    mov eax, DH_ARGS
    call dh_put
    mov rsi, r13
    lea rdi, [rip+k_arguments]
    call js_get
    mov rsi, rax
    call dh_args
    mov eax, DH_ENDC
    call dh_put
    mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jnz 1b
    pop r13
    pop r12
9:  ret

# Append the arguments of a call (rsi = value or 0) as JSON.  Clients send them as a string
# that holds an object, and so did llama.cpp's server give them: it is written as an object.
# A string that holds none is written as it is, and nothing is {}.  Clobbers all caller-saved
# registers.
dh_args:
    cmp qword ptr [rip+dh_form], 10
    jae dh_params
    cmp qword ptr [rip+dh_form], 6
    jae 1f
    cmp qword ptr [rip+dh_form], 3
    jae dh_params
1:  test rsi, rsi
    jz 5f
    cmp byte ptr [rsi], 'n'         # null
    je 5f
    cmp byte ptr [rsi], '"'
    jne pb_json
    mov rdi, [rip+tmp]
    call js_str
    mov byte ptr [rdi], 0
    push rdi
    mov rsi, [rip+tmp]
    call js_valid
    mov rsi, [rip+tmp]
    push rax
    call js_ws
    pop rax
    pop rcx                         # the end of the text
    cmp eax, 1
    jne 4f
    call cstr_len                   # (js_valid stops at a byte 0, behind which there may be more)
    lea rax, [rsi+rdx]
    cmp rax, rcx
    je pb_json
4:  cmp rsi, rcx
    jae 5f
    push rcx
    call pb_guard
    pop rcx
    mov rsi, [rip+tmp]
    sub rcx, rsi
    mov rdi, r15
    rep movsb
    mov r15, rdi
    ret
5:  lea rsi, [rip+dh_none]
    jmp pb_cstr

# The same as a parameter for each member; what is no object has none.
dh_params:
    test rsi, rsi
    jz 9f
    cmp byte ptr [rsi], '"'
    jne 1f
    mov rdi, [rip+tmp]
    call js_str
    mov byte ptr [rdi], 0
    mov rsi, [rip+tmp]
    call cstr_len
    add rdx, rsi
    cmp rdx, rdi                    # (js_valid stops at a byte 0, behind which there may be more)
    jne 9f
    call js_valid
    cmp eax, 1
    jne 9f
    mov rsi, [rip+tmp]
    call js_ws
1:  cmp byte ptr [rsi], '{'
    jne 9f
    push rbx
    push r12
    call js_obj_first
2:  mov rbx, rax                    # rbx = a key, r12 = its value
    test rax, rax
    jz 8f
    mov eax, DH_PAR
    call dh_put
    mov rsi, rbx
    call pb_str
    mov eax, DH_KEYED
    call dh_put
    mov rsi, rbx
    call js_obj_val
    mov r12, rax
    mov rsi, rax
    call dh_value
    mov eax, DH_ENDP
    call dh_put
    mov rsi, r12
    call js_obj_next
    jmp 2b
8:  pop r12
    pop rbx
9:  ret

# Append the value rsi of a parameter: a text as it is, an object or an array as JSON, the rest as Python
# writes it, or with DTB_JSON as JSON, too.  (Numbers stay as sent.)  Clobbers all
# caller-saved registers.
dh_value:
    cmp qword ptr [rip+dh_form], 5
    je dq_value
    cmp qword ptr [rip+dh_form], 11
    je xc_value
    mov al, [rsi]
    cmp al, '"'
    je pb_str
    cmp qword ptr [rip+dh_json], 0
    jne pb_json
    lea rcx, [rip+dh_true]
    cmp al, 't'
    je 1f
    lea rcx, [rip+dh_false]
    cmp al, 'f'
    je 1f
    lea rcx, [rip+dh_null]
    cmp al, 'n'
    jne pb_json
1:  mov rsi, rcx
    jmp pb_cstr

# Granite 4.2's: the text of the earlier answer rbx, which has calls, and the calls, r14 = the last
# question or 0.  Behind that question the text is dc_past's; before it <think></think> and the text
# without its reasoning and the white space around it, with no line feed between them.  Clobbers all
# caller-saved registers, r12 and r13.
dh_past:
    cmp rbx, r14
    jb 1f
    call dc_past
    jmp 8f
1:  mov eax, [rip+id_think]
    call pb_special
    mov eax, [rip+id_ethink]
    call pb_special
    mov r12, r15
    call dc_content
    cmp qword ptr [rip+pb_over], 0
    jne 9f
    mov byte ptr [r15], 0
    xor r13d, r13d                  # r13 = behind the last </think>
    mov rsi, r12
2:  mov rdx, r15
    lea rdi, [rip+dc_t_ethink]
    call mem_find
    test rax, rax
    jz 3f
    lea r13, [rax+8]
    mov rsi, r13
    jmp 2b
3:  test r13, r13
    jnz 5f
    mov r13, r12
    mov rsi, rbx                    # none: a <think> alone ends the text, unless the reasoning came
    lea rdi, [rip+k_reasoning_content]      # beside it, which has both marks
    call js_get
    test rax, rax
    jz 4f
    cmp byte ptr [rax], '"'
    jne 4f
    push r15
    mov rsi, rax
    lea rdi, [r15+1]
    call js_str
    mov r15, rdi
    mov rdi, [rsp]
    inc rdi
    push rdi
    call dc_trim
    pop rdi
    cmp r15, rdi
    pop r15
    jne 5f
4:  mov rsi, r12
    mov rdx, r15
    lea rdi, [rip+dc_t_think]
    call mem_find
    test rax, rax
    cmovnz r15, rax
5:  mov rsi, r13
    mov rcx, r15
    sub rcx, rsi
    mov rdi, r12
    rep movsb
    mov r15, rdi
    mov rdi, r12
    call dc_trim
8:  lea rsi, [rip+dh_nl]
    call pb_cstr
    mov qword ptr [rip+dh_some], 0
    call dh_calls
    lea rsi, [rip+dh_nl]
    jmp pb_cstr
9:  ret

# What tools gave: the message rbx and all behind it that have the role "tool", in the order
# they came, in one turn of the user -> rbx = the message behind them, or 0.  Clobbers all caller-saved
# registers.
dh_results:
    push r12
    cmp rbx, [rip+dh_first]         # (some templates open no turn for the first message, Qwen3-Coder's for the first behind the system text)
    je 1f
    lea rsi, [rip+dh_user]
    call dh_turn
    cmp qword ptr [rip+dh_form], 4
    jb 1f
    lea rsi, [rip+dh_nl]
    call pb_cstr
1:  mov eax, DH_RES
    call dh_put
    mov r12, r15
    call dc_content
    call dc_trim35
    mov eax, DH_ENDR
    call dh_put
    mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jz 2f
    call dc_role
    cmp eax, 3
    je 1b
2:  pop r12
    jmp dh_end

# Behind prompt_tokens, rax = n_ids: a call that must be made is opened, with a named function up to
# its arguments, and that text is in cap as if the model had written it, and the reader of the grammar
# is behind it -> rax = n_ids.  Clobbers all caller-saved registers.
dh_force:
    cmp qword ptr [rip+tc_force], 0
    je 9f
    cmp qword ptr [rip+hy_on], 0
    jne hy_forced
    cmp qword ptr [rip+l3_on], 0
    jne 91f
    mov edx, [rip+id_tc]
    cmp edx, -1
    je 9f
    cmp rax, [rip+dn_ctx]           # (too long already)
    jae 9f
    mov rcx, [rip+ids]
    mov [rcx+rax*4], edx
    inc rax
    mov [rip+n_ids], rax
92: mov qword ptr [rip+in_tool], 1
    mov rax, [rip+cap]
    mov [rip+cap_p], rax
    mov edi, 1
    call tg_forced
    cmp qword ptr [rip+l3_on], 0
    jne 101f
    cmp qword ptr [rip+dh_form], 6
    ja 101f
    cmp qword ptr [rip+dh_form], 3
    jae 0f
101:call jt_open
0:
    cmp qword ptr [rip+tc_force], 2
    jne 8f
    mov rsi, [rip+body]
    lea rdi, [rip+k_tool_choice]
    call js_get
    mov rsi, rax
    test rax, rax
    jz 8f
    lea rdi, [rip+k_function]
    call js_get
    mov rsi, rax
    test rax, rax
    jz 8f
    lea rdi, [rip+k_name]
    call js_get
    test rax, rax
    jz 8f
    cmp byte ptr [rax], '"'
    jne 8f
    push rbx
    mov rbx, rax
    mov rsi, rax
    call js_skip
    sub rax, rbx
    cmp rax, DH_NAME
    jae 7f
    mov rsi, rbx
    mov rdi, [rip+tmp]
    call js_str
    mov rbx, rdi
    mov rdi, [rip+cap]
    cmp qword ptr [rip+l3_on], 0
    jne 1f
    cmp qword ptr [rip+dh_form], 6
    ja mt_forced
    cmp qword ptr [rip+dh_form], 3
    jb 1f
    lea rsi, [rip+dh_xopen]
    call dh_copy
    mov byte ptr [rbx], 0
    mov rsi, [rip+tmp]
    call dh_copy
    lea rsi, [rip+dh_behindx]
    call dh_copy
    push rdi
    mov edi, 2
    call tg_forced
    pop rdi
    jmp 2f
1:  lea rsi, [rip+dh_open]
    cmp qword ptr [rip+l3_on], 0
    je 11f
    inc rsi                         # (no mark stands before it, and no line feed)
11: cmp qword ptr [rip+dh_form], 1
    jne 12f
    cmp qword ptr [rip+mt_kind], 1  # (jv_forms: a template that is run and writes none)
    jne 12f
    inc rsi
12: call dh_copy
    mov rsi, [rip+tmp]
    mov rdx, rbx
    sub rdx, rsi
    call js_esc
    lea rsi, [rip+dh_behind]
    lea rax, [rip+dh_behind3]
    cmp qword ptr [rip+l3_on], 0
    cmovne rsi, rax
    call dh_copy
    mov rsi, [rip+cap]
    call jt_given
dh_forced:                          # the text cap .. rdi goes behind the prompt (zzmtool.s comes here, too)
2:  mov [rip+cap_p], rdi
    mov rsi, [rip+cap]
    mov rdx, rdi
    sub rdx, rsi
    mov rdi, [rip+n_ids]
    shl rdi, 2
    add rdi, [rip+ids]
    mov ecx, DH_ROOM
    call tok_behind
    add [rip+n_ids], rax
7:  pop rbx
8:  mov rax, [rip+n_ids]
9:  ret
91: cmp rax, [rip+dn_ctx]           # Llama 3's: the call has no mark
    jae 9b
    mov qword ptr [rip+l3_held], 1
    jmp 92b

# The text at rsi without its 0 to rdi, which moves on.  Clobbers al, rsi.
dh_copy:
    mov al, [rsi]
    test al, al
    jz 1f
    mov [rdi], al
    inc rsi
    inc rdi
    jmp dh_copy
1:  ret

# In chat_complete, in the place of its call of tool_expect: the frame of a call as drafts is
# for the big model alone.  Clobbers all caller-saved registers.
dh_expect:
    cmp qword ptr [rip+dnc_on], 0
    je tool_expect
    ret

# In take_token (chat.s), at the token that opens a call, in the place of its call of
# flush_content.  Where no grammar holds the calls a model may open one inside another: what stood
# in that one is a call or text, as at the end of an answer.  When it was the only call allowed, or
# text with a stop string, the new one is not opened.  Clobbers all caller-saved registers.
dh_again:
    cmp qword ptr [rip+dh_form], 0
    je flush_content
    cmp qword ptr [rip+in_tool], 0
    je flush_content
    mov qword ptr [rip+in_tool], 0
    call tool_finish
    mov qword ptr [rip+l3_held], 0  # (the new one has its mark)
    cmp qword ptr [rip+stop_hit], 0
    jne 8f
    cmp qword ptr [rip+dh_one], 0
    je flush_content
    cmp qword ptr [rip+n_tc], 0
    je flush_content
8:  add rsp, 8                      # (back to the caller of take_token)
    ret

# In dnc_tgt (zzchat.s), in the place of tg_tok: may the token edi come next in a call?  The reader
# takes "<parameter=" also when no parameter is left that it could name, and no token goes on from
# there: here that is no.  -> eax = 1 or 0.  Clobbers all caller-saved registers.
dh_tok:
    call tg_tok
    test eax, eax
    jz 9f
    cmp qword ptr [rip+tg_st+TS_ST], TG_CONTENT
    je 9f                           # (tg_tmp may be that of another token)
    lea r8, [rip+tg_tmp]            # the reader behind the token
    mov rcx, [r8+TS_ST]
    cmp rcx, TG_VTAIL
    jne 2f
    cmp qword ptr [r8+TS_NL], 0     # (a value ends with a line feed: the last of the white space must be one)
    jne 9f
    cmp qword ptr [r8+TS_WS], JC_WS
    jae 8f
    ret
2:
    cmp rcx, TG_LIT
    cmove rcx, [r8+TS_LN]
    cmp rcx, TG_PNAME
    jne 9f
    cmp qword ptr [r8+TS_NLEN], 0   # (a name that has begun is one that may come)
    jne 9f
    mov rdx, [r8+TS_TOOL]
    shl rdx, 5
    add rdx, [rip+tg_tab]
    mov rcx, [rdx+16]
    cmp rcx, [r8+TS_SEEN]
    jne 9f                          # required ones are missing
    mov ecx, [rdx+12]
    mov edx, [rdx+8]
    shl rdx, 4
    add rdx, [rip+tg_tab]
1:  sub ecx, 1
    jb 8f
    cmp dword ptr [rdx+TG_POFF+12], 0
    lea rdx, [rdx+16]
    jne 1b
    ret                             # an optional one
8:  xor eax, eax
9:  ret

# In tool_finish, in the place of its call of mem_find for the end of a value, whose arguments these are:
# under the grammar a value ends where the reader ended it, and "</parameter>" alone is text.  The text of a call that was
# cut may end before the last line feed of that: this is taken for the end, too.  -> rax.  Clobbers rcx, rsi, rdi, r8.
dh_vend:
    cmp qword ptr [rip+tg_on], 0
    je mem_find
    push rsi
    lea rdi, [rip+dh_t_vend]
    call mem_find
    pop rsi
    test rax, rax
    jnz 8f
    lea rax, [rdx-(DH_T_VEND-1)]
    cmp rax, rsi
    jb 7f
    mov rsi, rax
    mov ecx, DH_T_VEND-1
    lea rdi, [rip+dh_t_vend]
    repe cmpsb
    je 8f
7:  xor eax, eax
    ret
8:  inc rax                         # (the line feed is not part of it)
    ret

# In tool_finish, in the place of its call of schema_type: the types of the parameter keybuf of the function
# r12, r13 = its name and length, for the value rbx.  The table of the grammar has the names as they are, the request may
# have them with escapes.  -> eax.  Clobbers all caller-saved registers.
dh_type:
    cmp qword ptr [rip+dh_form], 3
    jne 5f
    cmp qword ptr [rip+mt_kind], 1  # (jv_forms: a template that is run and writes a text in quotation marks)
    jne 5f
    mov rsi, rbx                    # so may the model: a value that is a text of JSON is that text
    call js_valid
    cmp eax, 6
    jne 5f
    xor eax, eax                    # (no type: tool_finish takes the JSON as it is)
    ret
5:  cmp qword ptr [rip+tg_on], 0
    je schema_type
    lea rsi, [rip+keybuf]
    call cstr_len
    mov r8, rdx                     # r8 = the length of the parameter's name
    mov r9, [rip+tg_tab]
    mov r10, r9                     # r10 = a tool
    mov r11, [rip+tg_nt]
1:  sub r11, 1
    jb schema_type
    mov ecx, [r10+4]
    cmp rcx, r13
    jne 2f
    mov edi, [r10]
    lea rdi, [r9+rdi+TG_NOFF]
    mov rsi, r12
    repe cmpsb
    je 3f
2:  add r10, 32
    jmp 1b
3:  mov r11d, [r10+12]
    mov r10d, [r10+8]
    shl r10, 4
    lea r10, [r9+r10+TG_POFF]       # r10 = a parameter of it
4:  sub r11, 1
    jb schema_type
    mov ecx, [r10+4]
    cmp rcx, r8
    jne 5f
    mov edi, [r10]
    lea rdi, [r9+rdi+TG_NOFF]
    lea rsi, [rip+keybuf]
    repe cmpsb
    je 6f
5:  add r10, 16
    jmp 4b
6:  mov eax, [r10+8]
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
    cmp qword ptr [rip+dh_form], 0
    je mem_find
    cmp qword ptr [rip+dh_form], 6
    ja mt_find
    xor ebx, ebx                    # the place of a brace that was taken away
    cmp qword ptr [rip+dh_form], 6
    je 10f
    cmp qword ptr [rip+dh_form], 3
    jb 10f
    call mem_find                   # (rdx, the end, stays)
    test rax, rax
    jz 9f
    lea rcx, [rax+10]
    cmp byte ptr [rcx], '>'
    je 9f
4:  cmp byte ptr [rcx], 0
    je 9f
    cmp byte ptr [rcx], '>'
    lea rcx, [rcx+1]
    jne 4b
    cmp qword ptr [rip+tg_on], 0    # under the grammar its reader knows whether the function has ended
    je 5f                           # (the text of a value may end as a function does)
    mov rsi, [rip+tg_st+TS_ST]
    cmp rsi, TG_CONTENT
    je 5f
    cmp rsi, TG_ETC
    je 6f
    cmp rsi, TG_AFTER
    je 6f
    cmp rsi, TG_LIT
    jne 9f
    cmp qword ptr [rip+tg_st+TS_LN], TG_ETC
    jne 9f
    mov rsi, [rip+tg_st+TS_LP]
    cmp byte ptr [rsi], 10          # (all but its line feed is there)
    jne 9f
6:  ret
5:  lea rsi, [rdx-DH_XEND]
    cmp rsi, rcx
    jb 9f
    dec rdx
    cmp byte ptr [rdx], ' '
    jbe 5b
    lea rdi, [rip+dh_xend]
    mov ecx, DH_XEND
    repe cmpsb
    jne 9f
    ret
10:
    mov rsi, [rip+cap]
    call cstr_len                   # (js_valid stops at a byte 0, behind which there may be more)
    add rdx, rsi
    cmp rdx, [rip+cap_p]
    jne 9f
    call js_ws
    xor r13d, r13d                  # 1: {{
    cmp word ptr [rsi], 0x7b7b
    jne 11f
    inc r13d
    inc rsi
11: mov r12, rsi
    call js_valid
    cmp eax, 1
    je 13f
    test r13d, r13d
    jz 9f
    mov rdx, [rip+cap_p]
12: dec rdx                         # (there is a brace before r12)
    cmp byte ptr [rdx], ' '
    jbe 12b
    cmp byte ptr [rdx], '}'
    jne 9f
    mov byte ptr [rdx], 0
    mov rbx, rdx
    mov rsi, r12
    call js_valid
    cmp eax, 1
    jne 9f
13: call dh_object
    jc 9f
    add rsp, 8
    jmp tf_emit
9:  test rbx, rbx
    jz 91f
    mov byte ptr [rbx], '}'
91: lea rsi, [rip+dh_t_tc]
    cmp qword ptr [rip+dh_form], 6
    jne 92f
    cmp qword ptr [rip+l3_held], 0  # (it began with a brace, or with the mark of Llama 3.1)
    jne 8f
    lea rsi, [rip+l3_t_tag]
92: mov rdi, [rip+ct_p]
    call dh_copy
    mov [rip+ct_p], rdi
    mov eax, [rip+dh_etc]           # closed by its mark, or by the end of the answer
    cmp [rip+dnc_pend], rax
    jne 8f
    mov rdi, [rip+cap_p]
    lea rsi, [rip+dh_t_etc]
    call dh_copy
    mov [rip+cap_p], rdi
8:  xor eax, eax
    ret

# Is the JSON object r12, a part of cap .. cap_p, a call?  -> CF set: no, and nothing is changed there; else what tf_emit takes (r12, r13, r14),
# the name written over the beginning of cap: it stands behind it, and is no shorter as it was written.  Clobbers r15 and all
# caller-saved registers.
dh_object:
    mov rsi, r12
    lea rdi, [rip+k_name]
    call js_get
    test rax, rax
    jz 9f
    cmp byte ptr [rax], '"'
    jne 9f
    cmp byte ptr [rax+1], '"'
    je 9f
    mov r13, rax                    # r13 = the name
    mov rsi, r12
    lea rdi, [rip+k_arguments]
    cmp qword ptr [rip+dh_form], 6
    jne 14f
    lea rdi, [rip+k_parameters]     # (Llama 3's; without them an object with a name is no call)
14: call js_get
    mov rdi, [rip+argj]
    test rax, rax
    jz 21f
    mov rsi, rax
    cmp byte ptr [rax], 'n'
    je 2f
    cmp byte ptr [rax], '"'
    jne 1f
    call js_str                     # a string that holds the object
    mov byte ptr [rdi], 0
    mov rsi, [rip+argj]
    call cstr_len
    add rdx, rsi
    cmp rdx, rdi
    jne 9f
    call js_valid
    mov rsi, [rip+argj]
    mov rdi, rsi
    cmp eax, 1
    jne 9f
    call js_ws
1:  cmp byte ptr [rsi], '{'
    jne 9f
    mov r15, rsi
    call js_skip
    lea rcx, [rax-1]
    sub rcx, r15
    mov rsi, r15
    rep movsb                       # (to a lower address or another buffer)
    jmp 3f
21: cmp qword ptr [rip+dh_form], 6
    je 9f
2:  mov byte ptr [rdi], '{'
    inc rdi
3:  mov r14, rdi
    mov rsi, r13                    # the name last: it is written over the text
    mov rdi, [rip+cap]
    mov r12, rdi
    call js_str
    mov r13, rdi
    sub r13, r12
    clc
    ret
9:  stc
    ret
