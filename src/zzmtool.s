# The tools of Mistral's templates (D137), forms 7 to 9 of zztool.s (what comes here with 10 or 11 goes on to zzxcall.s).  A call has a mark before it and none behind it:
#   7  Nemo      [TOOL_CALLS][{"name": "NAME", "arguments": {...}, "id": "ID"}, ...]</s>, Mistral Small 2409 (D152) with a blank before the bracket
#   8  Small 3.2 [TOOL_CALLS]NAME[CALL_ID]ID[ARGS]{...} for each, then </s>
#   9  the others    [TOOL_CALLS]NAME[ARGS]{...}        for each, then </s>
# The tools stand as JSON between [AVAILABLE_TOOLS] and [/AVAILABLE_TOOLS], and what a tool gave between
# [TOOL_RESULTS] and [/TOOL_RESULTS].  An id has nine letters or digits.  What else a template does is mt_kind,
# three bits of its row in zztpl.inc: MT_*.  The template of Mistral Small 2409 is a plain one (zzplain.s), which sets mt_kind itself.
#
# Many files have no name for some of these marks (their tokenizer has <SPECIAL_32> for [ARGS]).  Such a mark is
# text, for the model to read and to write, as in llama.cpp.
#
#   mt_known    mi_known        the form, from the row
#   mt_start    dh_start        the marks and the fixed text
#   mt_begin    mi_prompt, pl_prompt    where the tools stand,
#   mt_here, mt_rest, mt_say    and there they are written; what a system text says of them
#   mt_turn     mi_prompt, pl_prompt    a message with calls, or of a tool
#   mt_forced   dh_force        a named function
#   mt_named    jt_begin        a name the grammar can hold a call to
#   mt_state, mt_one    zzcall.s     the grammar: where a call begins, and the states it adds
#   mt_find     dh_find         the text of a call, or of several
#   mt_idhead, mt_idnum     tf_emit (chat.s)     the id of a call
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

.equ MT_A, 0                        # form 9: the tools behind the system text
.equ MT_SAYS, 1                     # as MT_A, without brackets and commas, and the system text says how to call one
.equ MT_TELLS, 2                    # the same in other words
.equ MT_NINE, 3                     # form 8: the tools before the last question; no text beside a call; ids of nine
.equ MT_LAST, 4                     # the same; its template takes a longer id, of which the last nine stand
.equ MT_UNSLOTH, 5                  # form 8: the text stays, a longer id too, and the tools have another place
.equ MT_NEMO, 6                     # form 7: as MT_NINE
.equ MT_ANY, 7                      # form 7: any id
.equ MT_SPACED, 8                   # form 7: as MT_NEMO, a blank behind each mark that opens (in no row: pl_known sets it)
.equ MTB_TOOLS, 15                  # the bits of a row: DTB_TOOLS of zzchat.s,
.equ MTB_KIND, 9                    # the two lower bits of the kind,
.equ MTB_KIND2, 13                  # and the upper one
.equ MT_ID, 9                       # characters of an id
.equ M_TOOLS, 0                     # the marks in mt_marks
.equ M_ETOOLS, 1
.equ M_CALL, 2
.equ M_RES, 3
.equ M_ERES, 4
.equ M_TEXT, 5
.equ M_ID, 6
.equ M_ARGS, 7
.equ M_N, 8

.section zcode,"ax",@progbits
.balign 32
.globl mt_t_args                     # zzzjserve.s
.globl mt_known, mt_start, mt_begin, mt_here, mt_rest, mt_say, mt_turn, mt_forced, mt_named, mt_state, mt_one, mt_find, mt_idhead, mt_idnum

mt_texts:   .asciz "[AVAILABLE_TOOLS]"
            .asciz "[/AVAILABLE_TOOLS]"
            .asciz "[TOOL_CALLS]"
            .asciz "[TOOL_RESULTS]"
            .asciz "[/TOOL_RESULTS]"
            .asciz "[TOOL_CONTENT]"
mt_t_id:    .asciz "[CALL_ID]"
mt_t_args:  .asciz "[ARGS]"
mt_t_call:  .asciz "[TOOL_CALLS]"
mt_says:    .ascii "\n\nIf you choose to call any of the tools made available to you, use only this exact format: "
            .ascii "[TOOL_CALLS]function_name[ARGS]{\"arg1\": \"value1\", \"arg2\": \"value2\"}"
            .asciz "[TOOL_CALLS]function_name2[ARGS]{\"arg1\": \"value1\"}..."
mt_tells:   .ascii "\n\n<TOOL_CALL_FORMAT>\nWhen calling tools, use the following format: "
            .ascii "[TOOL_CALLS]function_name[ARGS]{\"arg1\": \"value1\", \"arg2\": \"value2\"}"
            .ascii "[TOOL_CALLS]function_name2[ARGS]{\"arg1\": \"value1\"}...\nFor example: "
            .ascii "[TOOL_CALLS]bash[ARGS]{\"command\": \"ls -la\"}"
            .ascii "[TOOL_CALLS]str_replace_editor[ARGS]{\"command\": \"view\", \"path\": \"file.py\"}"
            .asciz "\n</TOOL_CALL_FORMAT>"
mt_open:    .asciz "["
mt_close:   .asciz "]"
mt_comma:   .ascii ","
mt_blank:   .asciz " "
mt_quote:   .asciz "\""
mt_colon:   .asciz "\": "
mt_fn:      .asciz "{\"type\": \"function\", \"function\": {"
mt_efn:     .asciz "}}"
mt_k_ret:   .asciz "return"
mt_k_id:    .asciz "id"
mt_k_tcid:  .asciz "tool_call_id"
mt_c_name:  .asciz "{\"name\": "
mt_c_args:  .asciz ", \"arguments\": "
mt_c_id:    .asciz ", \"id\": \""
mt_c_end:   .asciz "\"}"
mt_none:    .asciz "\"\""
mt_r_text:  .asciz "{\"content\": "
mt_r_id:    .asciz ", \"call_id\": \""
mt_f_gap:   .ascii " "
mt_f_name:  .asciz "[{\"name\": \""
mt_f_args:  .asciz "\", \"arguments\":"     # (as dh_behind)
mt_f_id:    .asciz "\"id\":\""
.balign 16

# ecx = the row of a template of Mistral's: the form of its tools.  Keeps rcx; clobbers rax.
mt_known:
    bt ecx, MTB_TOOLS
    jnc 9f
    mov eax, ecx
    shr eax, MTB_KIND
    and eax, 3
    bt ecx, MTB_KIND2
    jnc 1f
    add eax, 4
1:  mov [rip+mt_kind], rax
    mov qword ptr [rip+dh_form], 7
    cmp eax, MT_NEMO
    jae 9f
    mov qword ptr [rip+dh_form], 8
    cmp eax, MT_NINE
    jae 9f
    mov qword ptr [rip+dh_form], 9
9:  ret

# The marks, -1 for one that the vocabulary does not have as a mark, and the fixed text.  Without the one that opens a
# call the server has no tools.  Clobbers all caller-saved registers.
mt_start:
    cmp qword ptr [rip+hy_on], 0    # calls in a channel are read as those of the form 9
    jne hy_start
    push rbx
    push r12
    mov dword ptr [rip+dh_etc], -1
    lea r12, [rip+mt_texts]
    xor ebx, ebx
1:  mov rsi, r12
    call cstr_len
    lea r12, [r12+rdx+1]
    call tok_find
    push rax
    call dh_mark
    pop rax
    je 2f
    mov rax, -1
2:  lea rcx, [rip+mt_marks]
    mov [rcx+rbx*8], rax
    inc ebx
    cmp ebx, M_N
    jb 1b
    mov rax, [rip+mt_marks+M_CALL*8]
    mov [rip+dh_tc], eax
    cmp rax, -1
    jne 3f
    mov qword ptr [rip+dh_form], 0
3:  lea rbx, [rip+dh_t]
    lea rsi, [rip+mt_says]
    cmp qword ptr [rip+mt_kind], MT_SAYS
    je 4f
    lea rsi, [rip+mt_tells]
    cmp qword ptr [rip+mt_kind], MT_TELLS
    jne 5f
4:  call dh_text
5:  pop r12
    pop rbx
    ret

# Append the mark eax: its token, or its text.  Clobbers rax, rcx, rsi.
mt_put:
    lea rcx, [rip+mt_marks]
    mov rcx, [rcx+rax*8]
    cmp rcx, -1
    je 1f
    mov eax, ecx
    jmp pb_special
1:  lea rsi, [rip+mt_texts]
2:  test eax, eax
    jz pb_cstr
3:  inc rsi
    cmp byte ptr [rsi-1], 0
    jne 3b
    dec eax
    jmp 2b

# The same for a mark that opens, with the blank behind it that MT_SPACED has.  Clobbers rax, rcx, rsi.
mt_put_open:
    call mt_put
    cmp qword ptr [rip+mt_kind], MT_SPACED
    jne 1f
    lea rsi, [rip+mt_blank]
    jmp pb_cstr
1:  ret

# ---- the prompt ----

# A request begins, rbx = its first message -> mt_at = the message before which the tools stand, 0: behind all, and
# mt_due = 1 when they are still to be written.  The templates of the forms 7 and 8 write them again before each question that is
# the same as the last, Unsloth's in more places yet (docs/decisions.md, D137); here they stand once, as Mistral's own tokenizer has it: a prompt is no longer than the queue was told
# (sv_fits).  Keeps rbx; clobbers all other caller-saved registers.
mt_begin:
    mov qword ptr [rip+mt_due], 0
    cmp qword ptr [rip+dh_form], 7
    jb 9f
    cmp qword ptr [rip+dh_tools], 0
    je 9f
    push rbx
    push r12
    push r13
    push r14
    cmp qword ptr [rip+mt_kind], MT_NINE
    jae 2f
    call dc_role                    # behind the first system text
    mov rax, rbx
    jnz 1f
    mov rsi, rbx
    call js_next
1:  mov qword ptr [rip+mt_due], 1
    jmp 8f
2:  xor r12d, r12d                  # r12 = the last question
    xor r13d, r13d                  # r13 = the message behind the last answer without calls that is not the first message (mi_bare)
4:  call dc_role
    mov r14d, eax                   # r14 = the role of the last message, or 4: such an answer
    cmp eax, 1
    cmove r12, rbx
    cmp eax, 2
    jne 5f
    cmp rbx, [rip+mi_bare]
    je 5f
    call dc_calls
    jnz 5f
    mov r14d, 4
5:  mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jz 7f
    cmp r14d, 4
    jne 4b
    mov r13, rbx
    jmp 4b
7:  mov rax, r12
    cmp qword ptr [rip+mt_kind], MT_UNSLOTH
    jne 71f
    cmp r14d, 1
    je 71f
    cmp r14d, 3
    jne 72f
    test r13, r13
    cmovnz rax, r13
    test rax, rax
    jz 72f
71: test rax, rax
    jz 81f                          # no question: no tools
    jmp 74f
72: mov rbx, [rip+mi_bare]          # else behind the first message, if it is an answer without calls
    test rbx, rbx
    jz 81f
    call dc_role
    cmp eax, 2
    jne 81f
    call dc_calls
    jnz 81f
    mov rsi, rbx
    call js_next
74: mov qword ptr [rip+mt_due], 1
8:  mov [rip+mt_at], rax
81: mov qword ptr [rip+mi_bare], 0  # (with tools every answer has an end)
    pop r14
    pop r13
    pop r12
    pop rbx
9:  ret

# Before the message rbx: the tools, if this is their place.  mt_rest: behind the last one.  Clobber all caller-saved registers.
mt_here:
    cmp [rip+mt_at], rbx
    jne 1f
# They go behind the prompt at r15, which grows.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
mt_rest:
    cmp qword ptr [rip+mt_due], 0
    jne mt_list
1:  ret

# The end of the first system text: what the template says there of tools.  Clobbers rax, rcx, rsi, rdi.
mt_say:
    cmp qword ptr [rip+mt_due], 0
    je 1f
    mov rax, [rip+mt_kind]
    dec rax
    cmp rax, MT_TELLS-MT_SAYS
    ja 1f
    xor eax, eax
    jmp dh_put
1:  ret

# The tools.  Clobbers all caller-saved registers.
mt_list:
    push r12
    push r13
    mov qword ptr [rip+mt_due], 0
    xor eax, eax                    # M_TOOLS
    call mt_put_open
    lea rsi, [rip+mt_open]
    call mt_brack
    xor r13d, r13d                  # 1: one stands there
    mov r12, [rip+dh_tools]
1:  cmp byte ptr [r12], '{'         # (anything that is not an object is left out)
    jne 4f
    test r13d, r13d
    jz 2f
    lea rsi, [rip+mt_comma]
    call mt_brack
2:  mov r13d, 1
    cmp qword ptr [rip+dh_form], 7
    je 3f
    call dh_tool
    jmp 4f
3:  call mt_func
4:  mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jnz 1b
    lea rsi, [rip+mt_close]
    call mt_brack
    pop r13
    pop r12
    mov eax, M_ETOOLS
    jmp mt_put
mt_brack:                           # a bracket or a comma around the tools, which two kinds do without
    mov rax, [rip+mt_kind]
    dec rax
    cmp rax, MT_TELLS-MT_SAYS
    ja pb_cstr
    ret

# The tool r12 as Nemo's templates write it: the members of its function but "return", a text among them as it is,
# without escapes.  Clobbers all caller-saved registers.
mt_func:
    push rbx
    push r13
    lea rsi, [rip+mt_fn]
    call pb_cstr
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    test rax, rax
    cmovz rax, r12                  # (a bare function)
    xor r13d, r13d
    mov rsi, rax
    xor eax, eax
    cmp byte ptr [rsi], '{'
    jne 1f
    call js_obj_first
1:  mov rbx, rax                    # rbx = a key
    test rax, rax
    jz 5f
    mov rsi, rbx
    lea rdi, [rip+mt_k_ret]
    call js_is_str
    je 4f
    test r13d, r13d
    jz 2f
    lea rsi, [rip+mt_comma]
    call pb_cstr
2:  mov r13d, 1
    lea rsi, [rip+mt_quote]
    call pb_cstr
    mov rsi, rbx
    call pb_str
    lea rsi, [rip+mt_colon]
    call pb_cstr
    mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    cmp byte ptr [rsi], '"'
    je 3f
    call pb_json
    jmp 4f
3:  push rsi
    lea rsi, [rip+mt_quote]
    call pb_cstr
    pop rsi
    call pb_str
    lea rsi, [rip+mt_quote]
    call pb_cstr
4:  mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    call js_obj_next
    jmp 1b
5:  pop r13
    pop rbx
    lea rsi, [rip+mt_efn]
    jmp pb_cstr

# The message rbx, when it has calls or says what a tool gave -> ZF set: it is written, all but the mark that ends an
# answer; eax = its role.  Clobbers all caller-saved registers.
mt_turn:
    cmp qword ptr [rip+dh_form], 7
    jb 9f
    call dc_role
    cmp eax, 3
    je 5f
    cmp eax, 2
    jne 9f
    call dc_calls
    jz 9f
1:  cmp byte ptr [rax], '{'         # (what is no object is no call: the bound of sv_fits counts on it)
    je 2f
    mov rsi, rax
    call js_next
    test rax, rax
    jnz 1b
9:  or eax, 1                       # ZF clear
    ret
2:  push r12
    push r13
    mov r12, rax                    # r12 = a call, r13 = its function
    mov rax, [rip+mt_kind]
    cmp eax, MT_NINE                # beside a call the text is left out, but by some
    jb 21f
    cmp eax, MT_UNSLOTH
    jne 22f
21: call dc_content
22: cmp qword ptr [rip+dh_form], 7
    jne 3f
    mov eax, M_CALL
    call mt_put_open
    lea rsi, [rip+mt_open]
    call pb_cstr
3:  mov r13, r12
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    test rax, rax
    cmovnz r13, rax
    cmp qword ptr [rip+dh_form], 7
    je 35f
    mov eax, M_CALL
    call mt_put
    call mt_name
    call pb_content
    cmp qword ptr [rip+dh_form], 8
    jne 34f
    mov rsi, r12
    lea rdi, [rip+mt_k_id]
    call js_get
    test rax, rax
    jz 34f
    cmp byte ptr [rax], '"'
    jne 34f
    push rax
    mov eax, M_ID
    call mt_put
    pop rsi
    call mt_id
34: mov eax, M_ARGS
    call mt_put
    call mt_argv
    jmp 37f
35: lea rsi, [rip+mt_c_name]        # Nemo's: the name first, whatever the order in which it was sent, as the model writes it
    call pb_cstr
    call mt_name
    lea rax, [rip+mt_none]
    test rsi, rsi
    cmovz rsi, rax
    call pb_json
    lea rsi, [rip+mt_c_args]
    call pb_cstr
    call mt_argv
    lea rsi, [rip+mt_c_id]
    call pb_cstr
    mov rsi, r12
    lea rdi, [rip+mt_k_id]
    call js_get
    mov rsi, rax
    call mt_id
    lea rsi, [rip+mt_c_end]
    call pb_cstr
37: mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jz 4f
    cmp byte ptr [r12], '{'
    jne 37b
    cmp qword ptr [rip+dh_form], 7
    jne 3b
    lea rsi, [rip+mt_comma]
    call pb_cstr
    jmp 3b
4:  cmp qword ptr [rip+dh_form], 7
    jne 41f
    lea rsi, [rip+mt_close]
    call pb_cstr
41: pop r13
    pop r12
    mov eax, 2
    cmp eax, eax
    ret
5:  mov eax, M_RES                  # ---- what a tool gave
    call mt_put_open
    mov rsi, rbx
    lea rdi, [rip+mt_k_tcid]
    call js_get
    push rax
    cmp qword ptr [rip+dh_form], 8
    ja 7f
    je 6f
    lea rsi, [rip+mt_r_text]
    call pb_cstr
    call dc_content
    lea rsi, [rip+mt_r_id]
    call pb_cstr
    mov rsi, [rsp]
    call mt_id
    lea rsi, [rip+mt_c_end]
    call pb_cstr
    jmp 8f
6:  mov rsi, rax
    call mt_id
    mov eax, M_TEXT
    call mt_put
7:  call dc_content
8:  mov eax, M_ERES
    call mt_put
    pop rax
    mov eax, 3
    cmp eax, eax
    ret
mt_name:                            # -> rsi = the name of the function r13, or 0
    mov rsi, r13
    lea rdi, [rip+k_name]
    call js_get
    mov rsi, rax
    ret
mt_argv:                            # append its arguments
    mov rsi, r13
    lea rdi, [rip+k_arguments]
    call js_get
    mov rsi, rax
    jmp dh_args

# Append the id at rsi (a value, or 0; what is no string is none).  Most templates refuse one that has not nine characters.
# A client may go on with a conversation of another server: of a longer id the last nine stand there, as one of the published
# templates has it, and a shorter one as it is; the templates that take a longer one get it.  Clobbers all caller-saved registers.
mt_id:
    test rsi, rsi
    jz 9f
    cmp byte ptr [rsi], '"'
    jne 9f
    push r12
    call pb_guard                   # (so that r15 does not go back to the beginning in pb_str)
    mov r12, r15
    call pb_str
    mov rax, [rip+mt_kind]
    cmp eax, MT_UNSLOTH
    je 8f
    cmp eax, MT_ANY
    je 8f
    mov rsi, r15
    xor ecx, ecx
1:  cmp rsi, r12
    jbe 8f
    dec rsi
    mov al, [rsi]
    and al, 0xc0
    cmp al, 0x80                    # (not the first byte of a character)
    je 1b
    inc ecx
    cmp ecx, MT_ID
    jb 1b
    mov rdi, r12
    mov rcx, r15
    sub rcx, rsi
    rep movsb
    mov r15, rdi
8:  pop r12
9:  ret

# In dh_force, for a named function: rbx = the end of its name in tmp, rdi = cap, and rbx of the caller on the stack.  The
# prompt goes on with the name up to its arguments, or its id, which the model writes; as in dh_force the text is in cap, too.
mt_forced:
    cmp qword ptr [rip+dh_form], 10
    jae xc_forced
    cmp qword ptr [rip+dh_form], 7
    jne 1f
    lea rsi, [rip+mt_f_name]
    cmp qword ptr [rip+mt_kind], MT_SPACED
    jne 2f
    dec rsi                         # (mt_f_gap)
2:  call dh_copy
    mov rsi, [rip+tmp]
    mov rdx, rbx
    sub rdx, rsi
    call js_esc
    lea rsi, [rip+mt_f_args]
    call dh_copy
    mov rsi, [rip+cap]
    call jt_given
    jmp dh_forced
1:  mov byte ptr [rbx], 0
    mov rsi, [rip+tmp]
    call dh_copy
    push rdi                        # the end of the name
    lea rsi, [rip+mt_t_id]
    mov rbx, [rip+mt_marks+M_ID*8]
    cmp qword ptr [rip+dh_form], 8
    je 2f
    lea rsi, [rip+mt_t_args]
    mov rbx, [rip+mt_marks+M_ARGS*8]
2:  call dh_copy
    mov rsi, [rip+cap]
    call jt_given
    pop rcx
    cmp rbx, -1
    je dh_forced                    # the mark is text
    mov [rip+cap_p], rdi
    mov rsi, [rip+cap]
    mov rdx, rcx
    sub rdx, rsi
    mov rdi, [rip+n_ids]
    shl rdi, 2
    add rdi, [rip+ids]
    mov ecx, 1400                   # (DH_ROOM of zztool.s)
    call tok_behind
    add rax, [rip+n_ids]
    mov rcx, [rip+ids]
    mov [rcx+rax*4], ebx
    inc rax
    mov [rip+n_ids], rax
    pop rbx
    ret

# ---- the grammar (zzcall.s) ----

# In the forms 8 and 9 the name of a tool stands as it is, up to a mark: with a bracket in it another tool could not be told from it,
# and a blank at an end is not read.  Is that of the entry rax, which is not empty, without them?  -> ZF set: yes.  Clobbers rax, rcx, rdi.
mt_named:
    cmp qword ptr [rip+dh_form], 10
    jae xc_named
    cmp qword ptr [rip+dh_form], 8
    jb 1f
    mov edi, [rax]
    mov ecx, [rax+4]
    add rdi, [rip+tg_tab]
    add rdi, TG_NOFF
    cmp byte ptr [rdi], ' '
    je 2f
    cmp byte ptr [rdi+rcx-1], ' '
    je 2f
3:  cmp byte ptr [rdi], '['
    je 2f
    cmp qword ptr [rip+hy_on], 0    # (in a header a blank or a mark ends it)
    je 4f
    cmp byte ptr [rdi], ' '
    je 2f
    cmp byte ptr [rdi], '<'
    je 2f
4:  inc rdi
    dec rcx
    jnz 3b
    jmp 1f
2:  or eax, 1
    ret
1:  cmp eax, eax
    ret

# The reader at r8 is behind the mark that opens a call.  Clobbers rax.
mt_state:
    cmp qword ptr [rip+dh_form], 10
    jae xc_state
    mov qword ptr [r8+TS_ST], JT_ARR
    cmp qword ptr [rip+dh_form], 7
    je 1f
    mov qword ptr [r8+TS_ST], JT_NAME
1:  mov qword ptr [r8+TS_WS], 0
    mov qword ptr [r8+TS_LN], 0
    mov qword ptr [r8+TS_NLEN], 0
    ret

# The reader at r8 in the state rcx, one of those from JT_NAME on, takes the byte r11: as jt_one.
# Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
mt_one:
    cmp rcx, JT_ARR
    jae 5f
    cmp rcx, JT_MARK
    je 2f
    ja 4f
    call tg_tool_scan               # ---- JT_NAME: the name of a tool goes on
    test rax, rax
    js 1f
    mov [r8+TS_NBUF], rsi
    inc qword ptr [r8+TS_NLEN]
    clc
    ret
1:  cmp r11b, '['                   # or a mark begins behind it
    jne 9f
    mov r11, -1
    call tg_tool_scan
    test rax, rax
    js 9f
    mov [r8+TS_TOOL], rax
    xor eax, eax                    # TS_NL: 0 any mark, 1 [ARGS] alone, 2 it is [CALL_ID]
    cmp qword ptr [rip+dh_form], 8
    setne al
11: mov [r8+TS_NL], rax
    mov qword ptr [r8+TS_LP], 0
    mov qword ptr [r8+TS_ST], JT_MARK
    clc
    ret
2:  mov rdx, [r8+TS_LP]             # ---- JT_MARK: its letters
    test rdx, rdx
    jnz 3f
    lea rdx, [rip+mt_t_args+1]
    cmp r11b, [rdx]
    je 3f
    cmp qword ptr [r8+TS_NL], 0
    jne 9f
    mov qword ptr [r8+TS_NL], 2
    lea rdx, [rip+mt_t_id+1]
3:  cmp r11b, [rdx]
    jne 9f
    inc rdx
    mov [r8+TS_LP], rdx
    cmp byte ptr [rdx], 0
    jne 8f
    mov qword ptr [r8+TS_NLEN], 0
    mov qword ptr [r8+TS_ST], JT_ID
    cmp qword ptr [r8+TS_NL], 2
    je 8f
    mov qword ptr [r8+TS_ST], JT_IN # the arguments: as behind "arguments": in an object that is never closed
    mov qword ptr [r8+TS_VPOS], 1
    mov qword ptr [r8+TS_NL], 0
    call jt_inner
    clc
    ret
4:  mov eax, 1                      # ---- JT_ID: nine letters or digits, then [ARGS]
    cmp qword ptr [r8+TS_NLEN], MT_ID
    jb 41f
    cmp r11b, '['
    je 11b
    jmp 9f
41: call mt_letter
    jc 9f
    inc qword ptr [r8+TS_NLEN]
    clc
    ret
5:  cmp r11b, ' '                   # ---- between the calls of Nemo's array: white space
    je 6f
    cmp r11b, 10
    je 6f
    cmp r11b, 9
    je 6f
    cmp r11b, 13
    je 6f
    cmp rcx, JT_NEXT
    je 7f
    cmp r11b, '['                   # JT_ARR
    jne 9f
51: mov qword ptr [r8+TS_ST], JT_OPEN
52: mov qword ptr [r8+TS_WS], 0
    clc
    ret
6:  inc qword ptr [r8+TS_WS]
    cmp qword ptr [r8+TS_WS], JC_WS
    ja 9f
    clc
    ret
7:  mov qword ptr [r8+TS_ST], TG_AFTER      # JT_NEXT
    cmp r11b, ']'
    je 52b
    cmp r11b, ','                   # another one, where more than one may come
    jne 9f
    cmp qword ptr [rip+tg_par], 0
    jne 51b
9:  stc
    ret
8:  clc
    ret

# Is r11 a letter or a digit?  -> CF set: no.  Clobbers rax.
.globl mt_letter
mt_letter:
    lea eax, [r11-'0']
    cmp al, 10
    jb 1f
    lea eax, [r11]
    or al, 0x20
    sub al, 'a'
    cmp al, 26
    jb 1f
    stc
    ret
1:  clc
    ret

# ---- the answer ----

# In dh_find, in tool_finish: the text cap .. cap_p behind [TOOL_CALLS].  What calls stand in it are made here, one after the
# other; what is left of it is text -> rax = 0, and cap .. cap_p = that.  A call that is cut or broken is text with its mark.
# Clobbers all caller-saved registers, rbx, r12, r13, r14 and r15.
mt_find:
    cmp qword ptr [rip+dh_form], 10
    jae xc_find
    mov rsi, [rip+cap]
    cmp qword ptr [rip+dh_form], 7
    jne 5f
    call js_ws                      # ---- Nemo's array
    cmp byte ptr [rsi], '['
    jne .Lm_all
    inc rsi
    call js_ws
    mov rbx, rsi                    # rbx = a call
    mov qword ptr [rip+mt_made], 0
1:  call mt_whole
    jc .Lm_from
    push rax
    mov r12, rbx
    mov rsi, rbx
    lea rdi, [rip+mt_k_id]
    call js_get
    xor edx, edx
    test rax, rax
    jz 2f
    cmp byte ptr [rax], '"'
    jne 2f
    mov rsi, rax
    call str_end
    lea rdx, [rax-2]
    sub rdx, rsi
    inc rsi
2:  call mt_keep
    call dh_object
    jc 3f
    call mt_emit
    inc qword ptr [rip+mt_made]
    pop rbx                         # behind it
    cmp qword ptr [rip+dh_one], 0
    jne .Lm_none
    mov rsi, rbx
    call js_ws
    mov rbx, rsi
    cmp byte ptr [rbx], ','
    jne 4f
    inc rsi
    call js_ws
    mov rbx, rsi
    jmp 1b
3:  pop rax
    jmp .Lm_from
4:  cmp byte ptr [rbx], ']'
    jne .Lm_behind                  # (the end of the answer, or text)
    inc rbx
    jmp .Lm_behind

5:  mov rdx, [rip+cap_p]            # ---- NAME[CALL_ID]ID[ARGS]{...}
    lea rdi, [rip+mt_t_args]
    call mem_find
    test rax, rax
    jz .Lm_all
    lea rbx, [rax+6]                # rbx = the arguments
    mov r13, rax                    # r13 = the end of the name
    xor edx, edx
    cmp qword ptr [rip+dh_form], 8
    jne 6f
    mov rsi, [rip+cap]
    mov rdx, r13
    lea rdi, [rip+mt_t_id]
    call mem_find
    xor edx, edx
    test rax, rax
    jz 6f
    lea rsi, [rax+9]
    mov rdx, r13
    sub rdx, rsi
    mov r13, rax
6:  call mt_keep
    mov r12, [rip+cap]              # r12 = the name, without white space around it
61: cmp r12, r13
    jae .Lm_all
    cmp byte ptr [r12], ' '
    ja 62f
    inc r12
    jmp 61b
62: cmp byte ptr [r13-1], ' '
    ja 63f
    dec r13
    jmp 62b
63: sub r13, r12
    mov rsi, rbx
    call js_ws
    mov rbx, rsi
    call mt_whole
    jc .Lm_all
    push rax
    lea rcx, [rax-1]
    mov rsi, rbx
    sub rcx, rsi
    mov rdi, [rip+argj]
    rep movsb
    mov r14, rdi
    call mt_emit
    pop rbx
    cmp qword ptr [rip+dh_one], 0
    jne .Lm_none

.Lm_behind:                         # what stands behind the calls, but white space alone
    mov rax, rbx
1:  cmp rax, [rip+cap_p]
    jae .Lm_none
    cmp byte ptr [rax], ' '
    lea rax, [rax+1]
    jbe 1b
    jmp .Lm_move
.Lm_none:
    mov rax, [rip+cap]
    mov [rip+cap_p], rax
    jmp .Lm_done
.Lm_all:                            # no call at all
    mov rbx, [rip+cap]
    jmp .Lm_text
.Lm_from:                           # none from rbx on: text, with the mark; all of it, when none was before it
    cmp qword ptr [rip+mt_made], 0
    je .Lm_all
.Lm_text:
    cmp qword ptr [rip+hy_on], 0
    jne 1f
    mov rdi, [rip+ct_p]
    lea rsi, [rip+mt_t_call]
    call dh_copy
    mov [rip+ct_p], rdi
    jmp .Lm_move
1:  call hy_broken
.Lm_move:
    mov rsi, rbx
    mov rdi, [rip+cap]
    mov rcx, [rip+cap_p]
    sub rcx, rsi
    rep movsb                       # (to where it is or to a lower address)
    mov [rip+cap_p], rdi
.Lm_done:
    xor eax, eax
    ret

# Is there a whole JSON object at rbx?  -> rax = its end; CF set: no.  Clobbers rcx, rdx, rsi, rdi, r8.
mt_whole:
    cmp byte ptr [rbx], '{'
    jne 9f
    mov rsi, rbx
    call js_skip
    mov rdi, rax
    movzx eax, byte ptr [rdi]
    push rax
    mov byte ptr [rdi], 0
    mov rsi, rbx
    call js_valid
    pop rcx
    mov [rdi], cl
    cmp eax, 1
    jne 9f
    mov rax, rdi
    clc
    ret
9:  stc
    ret

# The id of a call, rdx bytes at rsi, as the model wrote it: it is given to the client when it has nine letters or digits and no
# call of this answer has it -> mt_idn = 1.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r11.
mt_keep:
    mov qword ptr [rip+mt_idn], 0
    cmp rdx, MT_ID
    jne 9f
    lea rdi, [rip+mt_idb]           # "id":"NINE"
    push rsi
    lea rsi, [rip+mt_f_id]
    call dh_copy
    pop rsi
    mov ecx, MT_ID
1:  movzx r11d, byte ptr [rsi]
    call mt_letter
    jc 9f
    mov [rdi], r11b
    inc rsi
    inc rdi
    dec ecx
    jnz 1b
    mov word ptr [rdi], '"'
    mov rsi, [rip+tcall]
    mov rdx, [rip+tc_p]
    lea rdi, [rip+mt_idb]
    call mem_find
    test rax, rax
    jnz 9f
    mov qword ptr [rip+mt_idn], 1
9:  ret

# A call: tf_emit as a routine, which it is not in tool_finish.  r12, r13 = the name and its length, argj .. r14 = the
# arguments without their last brace.  Clobbers all caller-saved registers.
mt_emit:
    push rbx
    push r12
    push r13
    push r14
    push r15
    jmp tf_emit

# In tf_emit, in the place of its call of cpy_cstr for "id":"call_, whose arguments these are: here an id has nine characters.
# -> rdi = where it goes, for mt_idnum.  Clobbers rax, rsi.
mt_idhead:
    cmp qword ptr [rip+hy_on], 0
    jne cpy_cstr
    cmp qword ptr [rip+dh_form], 7
    jb cpy_cstr
    cmp qword ptr [rip+dh_form], 10
    jae cpy_cstr
    call cpy_cstr
    sub rdi, 5                      # (without call_)
    ret

# And in the place of its call of fmt_u64 behind it: the model's own, or the last nine digits of rax, to rdi, which moves on.  Clobbers rax, rcx, rdx, rsi.
mt_idnum:
    cmp qword ptr [rip+hy_on], 0
    jne fmt_u64
    cmp qword ptr [rip+dh_form], 7
    jb fmt_u64
    cmp qword ptr [rip+dh_form], 10
    jae fmt_u64
    cmp qword ptr [rip+mt_idn], 0
    jne 2f
    mov ecx, 10
    lea rsi, [rdi+MT_ID]
1:  xor edx, edx
    div rcx
    add dl, '0'
    dec rsi
    mov [rsi], dl
    cmp rsi, rdi
    ja 1b
    add rdi, MT_ID
    ret
2:  mov qword ptr [rip+mt_idn], 0
    lea rsi, [rip+mt_idb+6]
    mov ecx, MT_ID
    rep movsb
    ret
