# The tools of Llama 3.1's and 3.2's templates (D133), form 6 of zztool.s.  A call has no marks: it is the
# whole answer,
#   {"name": "NAME", "parameters": {...}}
# The tools stand as JSON with an indent of 4 before the first message, in a turn of the user, the system turn
# begins with "Environment: ipython", and what a tool gave is a JSON text in a turn of "ipython".
# A model may also write "type": "function" before the name, as the list has it, or <|python_tag|>
# before the object (Llama 3.1), which is taken for the mark that opens a call.
#
#   l3_env, l3_tools, l3_turn   dnc_prompt (.Ldc_llama)     the places in the prompt
#   l3_list, l3_turn, l3_content    pl_prompt (zzplain.s)      the same in a plain template with these calls (D151)
#   l3_first    dc_refuse       with tools there must be a message for them to stand before
#   l3_start    dh_start        <|python_tag|>
#   l3_step     dnc_next        before a token: what stood behind a brace is no call after all
#   l3_open     dnc_next        the token that begins an answer: does it begin a call?
#   l3_fits     sv_known        (zserve.s) the promise that a request in the queue fits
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
.balign 32
.equ DT_PLAIN, 7                    # (as in zzchat.s)
.equ PL_ANSWER, 5                   # (as in zzplain.s)
.equ PL_ANSWER_END, 6
.globl l3_list, l3_content, l3_env, l3_tools, l3_turn, l3_first, l3_start, l3_step, l3_open, l3_fits, l3_t_tag

l3_t_env:   .asciz "Environment: ipython\n"
l3_t_about: .ascii "Given the following functions, please respond with a JSON for a function call "
            .ascii "with its proper arguments that best answers the given prompt.\n\n"
            .ascii "Respond in the format {\"name\": function name, \"parameters\": dictionary of argument name and its value}."
            .asciz "Do not use variables.\n\n"
l3_t_user:  .asciz "user"
l3_t_asst:  .asciz "assistant"
l3_t_ipy:   .asciz "ipython"
l3_nl2:     .asciz "\n\n"
l3_t_call:  .asciz "{\"name\": \""
l3_t_args:  .asciz "\", \"parameters\": "
l3_t_end:   .asciz "}"
l3_t_bare:  .asciz "{\n    \"type\": \"function\",\n    \"function\": "
l3_t_bend:  .asciz "\n}"
l3_t_none:  .asciz "\"\""
l3_t_tag:   .asciz "<|python_tag|>"
l3_k_type:  .asciz "\"type\""
l3_k_func:  .asciz "\"function\""
l3_k_name:  .asciz "\"name\""

# Its two variables, l3_on and l3_held, are in zzchat.s, whose own fill a page: no other moves for them.

# Behind the header of the system turn.  Clobbers rax, rcx, rsi.
l3_env:
    cmp qword ptr [rip+dh_tools], 0
    je 9f
    lea rsi, [rip+l3_t_env]
    jmp pb_cstr
9:  ret

# Behind the system turn, rbx = the message that follows: with tools it is the user's, whoever sent
# it, and they stand before its text -> rbx = the message behind it, or 0.  Clobbers all caller-saved
# registers.
l3_tools:
    cmp qword ptr [rip+dh_tools], 0
    je 9f
    test rbx, rbx                   # (dc_refuse was there first)
    jz 9f
    push r12
    lea rsi, [rip+l3_t_user]
    call dc_head
    lea rsi, [rip+l3_nl2]
    call pb_cstr
    lea rsi, [rip+l3_t_about]
    call pb_cstr
    call l3_list
    mov r12, r15
    call dc_content
    mov rdi, r12
    call dc_trim
    mov eax, [rip+id_im_end]
    call pb_special
    mov rsi, rbx
    call js_next
    mov rbx, rax
    pop r12
9:  ret

# The tools of the request, an empty line behind each.  Clobbers all caller-saved registers.
l3_list:
    push r12
    mov r12, [rip+dh_tools]
1:  cmp byte ptr [r12], '{'         # (anything that is not an object is left out)
    jne 5f
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    test rax, rax
    jz 2f
    push rax
    mov rsi, r12
    lea rdi, [rip+k_type]
    call js_get
    test rax, rax
    pop rcx
    jz 3f
    push rcx
    mov rsi, rax
    lea rdi, [rip+k_function]
    call js_is_str
    pop rcx
    jne 3f
    mov rsi, r12                    # complete as sent
    xor edx, edx
    call l3_json
    jmp 4f
2:  mov rcx, r12                    # a bare function
3:  push rcx
    lea rsi, [rip+l3_t_bare]
    call pb_cstr
    pop rsi
    mov edx, 1
    call l3_json
    lea rsi, [rip+l3_t_bend]
    call pb_cstr
4:  lea rsi, [rip+l3_nl2]
    call pb_cstr
5:  mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jnz 1b
    pop r12
    ret

# The message rbx, when it has calls or says what a tool gave -> ZF set: it is written.  The template takes one call
# in a message; more of them get a turn each.  Clobbers all caller-saved registers.
l3_turn:
    cmp qword ptr [rip+dh_form], 6
    jne 9f
    call dc_role
    cmp eax, 3
    je 5f
    call dc_calls
    jz 8f
    push r12
    push r13
    mov r12, rax                    # r12 = a call, r13 = its function
    xor r13d, r13d
    jmp 3f
1:  call l3_opens
    lea rsi, [rip+l3_t_call]
    call pb_cstr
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
    lea rsi, [rip+l3_t_args]
    call pb_cstr
    mov rsi, r13
    lea rdi, [rip+k_arguments]
    call js_get
    mov rsi, rax
    call dh_args
    lea rsi, [rip+l3_t_end]
    call pb_cstr
    call l3_ends
2:  mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jz 4f
3:  cmp byte ptr [r12], '{'         # (what is no object is no call: l3_fits counts on it)
    jne 2b
    jmp 1b
4:  test r13, r13
    pop r13
    pop r12
    jz 8f                           # none was one: a message as any other
    xor eax, eax
    ret
5:  lea rsi, [rip+l3_t_ipy]
    call dc_head
    lea rsi, [rip+l3_nl2]
    call pb_cstr
    call l3_content
    mov eax, [rip+id_im_end]
    call pb_special
    xor eax, eax
    ret
8:  or eax, 1
9:  ret

# Around the turn of a call: the texts of a plain template, or those of Llama 3.  Clobbers all caller-saved registers.
l3_opens:
    mov eax, PL_ANSWER
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN
    je pl_put
    lea rsi, [rip+l3_t_asst]
    call dc_head
    lea rsi, [rip+l3_nl2]
    jmp pb_cstr
l3_ends:
    mov eax, PL_ANSWER_END
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN
    je pl_put
    mov eax, [rip+id_im_end]
    jmp pb_special

# Append the content of the message rbx as JSON: a text, the texts of an array as one, nothing as an empty text,
# anything else as it is.  Clobbers all caller-saved registers.
l3_content:
    mov rsi, rbx
    lea rdi, [rip+k_content]
    call js_get
    mov rsi, rax
    test rax, rax
    jz 8f
    cmp byte ptr [rax], 'n'
    je 8f
    cmp byte ptr [rax], '['
    jne pb_json
    push rbx
    push r12
    call js_first
    mov rbx, rax
    lea rsi, [rip+l3_t_none]
    call pb_cstr
1:  test rbx, rbx                   # each part is written with its quotes, from the last byte of what
    jz 7f                           # stands there on, which comes back over the first of them
    mov rsi, rbx
    cmp byte ptr [rsi], '"'
    je 3f
    lea rdi, [rip+k_type]           # (which parts are texts: as in pb_content)
    call js_get
    test rax, rax
    jz 2f
    mov rsi, rax
    lea rdi, [rip+k_text]
    call js_is_str
    jne 4f
2:  mov rsi, rbx
    lea rdi, [rip+k_text]
    call js_get
    mov rsi, rax
    test rsi, rsi
    jz 4f
    cmp byte ptr [rsi], '"'
    jne 4f
3:  sub r15, 2
    call pb_guard
    cmp qword ptr [rip+pb_over], 0
    jne 7f
    mov r12, r15
    movzx eax, byte ptr [r12]
    push rax
    call pb_json
    pop rax
    mov [r12], al
4:  mov rsi, rbx
    call js_next
    mov rbx, rax
    jmp 1b
7:  pop r12
    pop rbx
    ret
8:  lea rsi, [rip+l3_t_none]
    jmp pb_cstr

# Append the JSON value rsi as Python's json.dumps(.., indent=4) writes it at the depth edx: each member and each
# element on a line of its own; {} and [] when there are none.  Clobbers all caller-saved registers.
l3_json:
    push rbx
    push r12
    push r13
    mov r13d, edx
    call js_ws
    mov rbx, rsi
    call js_skip
    mov r12, rax                    # rbx .. r12 = what is left of it
1:  cmp rbx, r12
    jae 9f
    call pb_guard
    cmp qword ptr [rip+pb_over], 0
    jne 9f
    mov al, [rbx]
    cmp al, '"'
    je 6f
    inc rbx
    cmp al, ' '
    jbe 1b
    cmp al, '{'
    je 2f
    cmp al, '['
    je 2f
    cmp al, '}'
    je 4f
    cmp al, ']'
    je 4f
    mov [r15], al
    inc r15
    cmp al, ','
    je 5f
    cmp al, ':'
    jne 1b
    mov byte ptr [r15], ' '
    inc r15
    jmp 1b
2:  mov [r15], al
    inc r15
    mov rsi, rbx
    call js_ws
    mov rbx, rsi
    mov al, [rbx]
    cmp al, '}'
    je 3f
    cmp al, ']'
    je 3f
    inc r13d
    jmp 5f
3:  mov [r15], al                   # it has none
    inc r15
    inc rbx
    jmp 1b
4:  dec r13d
    push rax
    call l3_line
    pop rax
    mov [r15], al
    inc r15
    jmp 1b
5:  call l3_line
    jmp 1b
6:  mov rsi, rbx
    call js_skip
    mov rsi, rbx
    mov rbx, rax
    call pb_json
    jmp 1b
9:  pop r13
    pop r12
    pop rbx
    ret

# A new line at the depth r13d (js_valid takes 64 at most).  Clobbers rax, rcx, rdi.
l3_line:
    mov rdi, r15
    mov byte ptr [rdi], 10
    inc rdi
    mov ecx, r13d
    shl ecx, 2
    mov al, ' '
    rep stosb
    mov r15, rdi
    ret

# Has the request with the document rsi a message behind its first system text?  -> rax, 0: no.  Clobbers
# rcx, rdx, rsi, rdi, r8, r9.
l3_first:
    push rbx
    lea rdi, [rip+k_messages]
    call js_get
    mov rsi, rax
    call js_first
    mov rbx, rax
    test rax, rax
    jz 9f
    call dc_role
    mov rax, rbx
    jnz 9f
    mov rsi, rbx
    call js_next
9:  pop rbx
    ret

# The token that Llama 3.1 may write before a call -> dh_tc, -1 when the vocabulary has none that is a mark by its kind.
# Clobbers all caller-saved registers.
l3_start:
    mov dword ptr [rip+dh_etc], -1
    lea rsi, [rip+l3_t_tag]
    call cstr_len
    call tok_find
    mov [rip+dh_tc], eax
    call dh_mark
    je 9f
    mov dword ptr [rip+dh_tc], -1
9:  ret

# Before the model reads the token it wrote last and says the next: what is kept back for a call is text when it can
# be none any more.  A stop string in it counts (stop_hit).  Clobbers all caller-saved registers.
l3_step:
    cmp qword ptr [rip+l3_held], 0
    je 9f
    cmp qword ptr [rip+in_tool], 0
    je 9f
    cmp qword ptr [rip+tg_on], 0
    je 1f
    cmp qword ptr [rip+tg_st+TS_ST], TG_CONTENT
    je 2f
1:  call l3_may
    jnc 9f
2:  mov rsi, [rip+cap]
    mov rcx, [rip+cap_p]
    sub rcx, rsi
    mov rdi, [rip+ct_p]
    rep movsb
    mov qword ptr [rip+in_tool], 0
    mov qword ptr [rip+l3_held], 0
    mov qword ptr [rip+l3_on], 2
    call tf_text                    # ct_p, and stop strings
    jmp flush_content
9:  ret

# May the text cap .. cap_p be the beginning of a call?
#   { "type": "function", "name": "      with white space anywhere between, and the first member may be missing
# -> CF set: no.  Clobbers rax, rcx, rdx, rsi, rdi.
l3_may:
    mov rsi, [rip+cap]
    mov rdx, [rip+cap_p]
    mov ecx, '{'
    call l3_byte
    jc 7f
    call l3_white
    lea rcx, [rsi+1]                # (both keys begin with a quotation mark)
    cmp rcx, rdx
    jae 1f
    cmp byte ptr [rcx], 't'
    jne 1f
    lea rdi, [rip+l3_k_type]
    call l3_text
    jc 7f
    mov ecx, ':'
    call l3_byte
    jc 7f
    call l3_white
    lea rdi, [rip+l3_k_func]
    call l3_text
    jc 7f
    mov ecx, ','
    call l3_byte
    jc 7f
    call l3_white
1:  lea rdi, [rip+l3_k_name]
    call l3_text
    jc 7f
    mov ecx, ':'
    call l3_byte
    jc 7f
    mov ecx, '"'
    call l3_byte
    jc 7f
    ret
7:  shr eax, 1
    ret

# Its parts read rsi .. rdx: white space; that and the byte cl; the text rdi.  The last two -> CF set: it goes no
# further, eax = 1 for another byte, 0 at the end of the text.
l3_white:
    cmp rsi, rdx
    jae 9f
    cmp byte ptr [rsi], ' '
    ja 9f
    inc rsi
    jmp l3_white
9:  ret
l3_byte:
    call l3_white
    xor eax, eax
    cmp rsi, rdx
    jae 8f
    cmp cl, [rsi]
    jne 7f
    inc rsi
    clc
    ret
7:  inc eax
8:  stc
    ret
l3_text:
    mov cl, [rdi]
    test cl, cl
    jz 6f
    xor eax, eax
    cmp rsi, rdx
    jae 8f
    cmp cl, [rsi]
    jne 7f
    inc rdi
    inc rsi
    jmp l3_text
6:  clc
    ret
7:  inc eax
8:  stc
    ret

# Token eax was chosen and ends nothing: when it is the first of an answer that is no white space, and begins with
# a brace, it begins what may be a call.  Keeps rax; clobbers all other caller-saved registers.
l3_open:
    cmp qword ptr [rip+l3_on], 1
    jne 9f
    cmp qword ptr [rip+in_tool], 0
    jne 9f
    push rax
    mov edi, eax
    cmp eax, [rip+id_tc]
    je 8f                           # (take_token opens it)
    mov rsi, [rip+content]
1:  cmp rsi, [rip+ct_p]
    jae 2f
    cmp byte ptr [rsi], ' '
    ja 7f
    inc rsi
    jmp 1b
2:  call tok_piece
3:  sub rdx, 1
    jb 8f                           # white space alone: not yet
    cmp byte ptr [rax], ' '
    ja 4f
    inc rax
    jmp 3b
4:  cmp byte ptr [rax], '{'
    jne 7f
    mov rax, [rip+cap]
    mov [rip+cap_p], rax
    mov qword ptr [rip+in_tool], 1
    mov qword ptr [rip+l3_held], 1
    jmp 8f
7:  mov qword ptr [rip+l3_on], 2
8:  pop rax
9:  ret

# In sv_known (zserve.s), in the place of sv_fits, whose bound is made for templates that write a tool as it was
# sent.  Here a bracket or a comma, for which 33 bytes are counted, brings a line of up to 4 * 63 + 1, and a
# bracket another one where it is closed: 16 times as much is enough for the tools, which are counted once more
# by themselves.  rsi = the document, which nobody has looked at yet and which can be written to -> eax = 1 it
# fits, 0 not known.  Clobbers all caller-saved registers.
l3_fits:
    cmp qword ptr [rip+dh_form], 6
    jne sv_fits
    push rsi
    call sv_fits
    pop rsi
    test eax, eax
    jz 9f
    push rbx
    push r12
    mov rbx, [rip+sv_most]
    sub rbx, rdx                    # rbx = what is left behind the document
    push rsi
    call js_valid
    pop rsi
    cmp eax, 1
    jne 8f                          # (it is refused, whatever its length)
    call js_ws
    lea rdi, [rip+k_tools]
    call js_get
    mov r12, rax                    # r12 = the tools
    mov rsi, rax
    call js_first
    test rax, rax
    jz 8f
    mov rsi, r12
    call js_skip
    push rax
    movzx ecx, byte ptr [rax]       # sv_fits reads to a 0: here to the end of the tools
    push rcx
    mov byte ptr [rax], 0
    mov rax, rbx                    # 15 times more of what they count over the 1,024 it begins with
    xor edx, edx
    mov ecx, 15
    div rcx
    add rax, 1024
    push qword ptr [rip+sv_most]
    mov [rip+sv_most], rax
    mov rsi, r12
    call sv_fits
    pop qword ptr [rip+sv_most]
    pop rcx
    pop rdx
    mov [rdx], cl
    jmp 7f
8:  mov eax, 1
7:  pop r12
    pop rbx
9:  ret
