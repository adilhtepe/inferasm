# Two more forms of calls in XML (D149), 10 and 11 of zztool.s, which plain templates have (zzplain.s):
#   10 MiMo's      <tool_call><function=NAME><parameter=KEY>VALUE</parameter>...</function></tool_call>
#   11 MiniCPM5's  <function name="NAME"><param name="KEY">VALUE</param>...</function>
# with nothing else between the parts.  Qwen3.5's (form 3, gen.s) puts each on a line of its own; here a line feed
# around a value is part of it.  MiniCPM5's calls are opened by the mark "<function" and closed by "</function>", and "<param" and
# "</param>" are marks, too, that are read as their letters; a text with <, & or a line feed stands in <![CDATA[ and ]]>.
#
# What differs is in the texts X_*, one list a form.  The grammar is that of zzcall.s with other states (XC_*, defs.inc):
# the name is one of the tools; the parameters are those of the tool, in any order, each once, and the required ones are there
# before the function ends; a value is any text when the schema allows a string, else JSON of a type it allows.  Between the
# parts white space may stand, as models of other forms write it.
#
#   xc_start    dh_start        the marks and the fixed texts
#   xc_value    dh_value        an argument of an earlier call, MiniCPM5's
#   xc_forced   dh_force        a named function
#   xc_named    jt_begin        a name that the grammar can hold a call to
#   xc_state, xc_one, xc_shut, xc_mark      zzcall.s: where a call begins, the states, where it may end, the marks inside
#   xc_find     dh_find         the text of a call
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

.equ X_CALL, 0                      # an earlier call: before the name,
.equ X_ARGS, 1                      # behind it,
.equ X_ENDC, 2                      # the end;
.equ X_PAR, 3                       # a parameter: before its name,
.equ X_KEYED, 4                     # behind it (as X_ARGS: its first byte ends a name),
.equ X_ENDP, 5                      # and behind the value
.equ X_OPEN, 6                      # what the model writes behind the mark, before the name,
.equ X_ENDF, 7                      # and before the mark that closes
.equ X_TC, 8                        # the marks of a call
.equ X_ETC, 9
.equ X_IN1, 10                      # and those inside one, or nothing
.equ X_IN2, 11
.equ X_N, 12
.equ DH_CALL, 2                     # (as in zztool.s)
.equ DH_PAR, 7

.section zvars,"aw",@nobits
.balign 8
xc_t:       .skip X_N*8             # the texts of the form
xc_in:      .skip 2*8               # the tokens of X_IN1 and X_IN2, -1 = none

.section zcode,"ax",@progbits
.balign 32
.globl xc_start, xc_value, xc_forced, xc_named, xc_state, xc_one, xc_shut, xc_mark, xc_find

xc_mimo:    .asciz "<tool_call><function="
            .asciz ">"
            .asciz "</function></tool_call>"
            .asciz "<parameter="
            .asciz ">"
            .asciz "</parameter>"
            .asciz "<function="
            .asciz "</function>"
            .asciz "<tool_call>"
            .asciz "</tool_call>"
            .asciz ""
            .asciz ""
xc_cpm:     .asciz "<function name=\""
            .asciz "\">"
            .asciz "</function>"
            .asciz "<param name=\""
            .asciz "\">"
            .asciz "</param>"
            .asciz " name=\""
            .asciz ""
            .asciz "<function"
            .asciz "</function>"
            .asciz "<param"
            .asciz "</param>"
xc_cdata:   .asciz "<![CDATA["
.equ XC_CDATA, .-xc_cdata-1
xc_ecdata:  .asciz "]]>"
xc_cend:    .asciz "]]></param>"
.balign 16

# The texts, and the marks: without the two of a call the server has no tools.  Clobbers all caller-saved registers.
xc_start:
    push rbx
    push r12
    lea r12, [rip+xc_mimo]
    lea rax, [rip+xc_cpm]
    cmp qword ptr [rip+dh_form], 10
    cmovne r12, rax
    xor ebx, ebx
1:  lea rcx, [rip+xc_t]
    mov [rcx+rbx*8], r12
    mov rsi, r12
    call cstr_len
    lea r12, [r12+rdx+1]
    inc ebx
    cmp ebx, X_N
    jb 1b
    mov rsi, [rip+xc_t+X_TC*8]
    call xc_token
    mov [rip+dh_tc], rax
    mov rbx, rax
    mov rsi, [rip+xc_t+X_ETC*8]
    call xc_token
    mov [rip+dh_etc], rax
    or rbx, rax
    js 3f                           # (one of them is -1)
    mov rsi, [rip+xc_t+X_IN1*8]
    call xc_token
    mov [rip+xc_in], rax
    mov rsi, [rip+xc_t+X_IN2*8]
    call xc_token
    mov [rip+xc_in+8], rax
    lea r12, [rip+xc_t]
    lea rbx, [rip+dh_t+DH_CALL*16]
    call xc_three
    lea r12, [rip+xc_t+X_PAR*8]
    lea rbx, [rip+dh_t+DH_PAR*16]
    call xc_three
    jmp 4f
3:  mov qword ptr [rip+dh_form], 0
4:  pop r12
    pop rbx
    ret

xc_three:                           # three texts from r12 on to dh_t
    push r13
    mov r13d, 3
1:  mov rsi, [r12]
    call dh_text
    add r12, 8
    dec r13d
    jnz 1b
    pop r13
    ret

# The mark whose text is rsi -> rax, -1: the vocabulary has none, or the text is nothing.  Clobbers all caller-saved registers.
xc_token:
    call cstr_len
    test rdx, rdx
    jz 1f
    call tok_find
    push rax
    call dh_mark
    pop rax
    je 2f
1:  mov rax, -1
2:  ret

# ---- the prompt ----

# In dh_value: the argument rsi of an earlier call as MiniCPM5's template writes it, a text in <![CDATA[ and ]]> if it has <, & or a line
# feed, anything else as Python's str() (zzcoder.s).  Clobbers all caller-saved registers.
xc_value:
    cmp byte ptr [rsi], '"'
    jne dq_repr
    push r12
    push rsi
    call pb_guard
    mov r12, r15
    lea rsi, [rip+xc_cdata]
    call pb_cstr
    pop rsi
    call pb_str
    lea rsi, [r12+XC_CDATA]         # rsi = the text
    cmp r15, rsi
    jb 9f                           # (the prompt is too long, and went back to its begin)
    mov rcx, rsi
1:  cmp rcx, r15
    jae 3f
    mov al, [rcx]
    inc rcx
    cmp al, '<'
    je 2f
    cmp al, '&'
    je 2f
    cmp al, 10
    jne 1b
2:  lea rsi, [rip+xc_ecdata]
    call pb_cstr
    jmp 9f
3:  mov rcx, r15                    # none of them: without the mark
    sub rcx, rsi
    mov rdi, r12
    rep movsb
    mov r15, rdi
9:  pop r12
    ret

# In dh_force, for a named function: rbx = the end of its name in tmp, rdi = cap, and rbx of the caller on the stack.  The
# prompt goes on with the name up to its arguments; as in dh_force the text is in cap, too.  Clobbers all caller-saved registers.
xc_forced:
    mov byte ptr [rbx], 0
    mov rsi, [rip+xc_t+X_OPEN*8]
    call dh_copy
    mov rsi, [rip+tmp]
    call dh_copy
    mov rsi, [rip+xc_t+X_ARGS*8]
    call dh_copy
    mov rsi, [rip+cap]
    call jt_given
    jmp dh_forced

# ---- the grammar (zzcall.s) ----

# A name stands as it is up to the byte that ends it.  Is that of the entry rax (a tool or a parameter) without that byte?
# -> ZF set: yes, and with every other form.  Clobbers rax, rcx, rdi.
xc_named:
    cmp qword ptr [rip+dh_form], 10
    jb 8f
    mov edi, [rax]
    mov ecx, [rax+4]
    add rdi, [rip+tg_tab]
    add rdi, TG_NOFF
    mov rax, [rip+xc_t+X_ARGS*8]
    mov al, [rax]
1:  test rcx, rcx
    jz 8f
    dec rcx
    cmp al, [rdi+rcx]
    jne 1b
    or eax, 1
    ret
8:  cmp eax, eax
    ret

# The reader at r8 is behind the mark that opens a call; TS_WS and TS_NLEN are 0.  Clobbers rax.
xc_state:
    mov rax, [rip+xc_t+X_OPEN*8]
    mov [r8+TS_LP], rax
    mov qword ptr [r8+TS_LN], XC_NAME
    mov qword ptr [r8+TS_ST], XC_LEAD
    cmp byte ptr [rax], ' '         # (MiniCPM5's: the blank is there)
    jne 1f
    mov qword ptr [r8+TS_ST], XC_WORD
1:  ret

# May the mark that closes a call come here, where no text stands before it (MiniCPM5's)?  -> ZF set: yes.  Clobbers rax, rcx, rdx.
xc_shut:
    cmp qword ptr [r8+TS_ST], XC_ARGS
    jne 1f
    mov rax, [rip+xc_t+X_ENDF*8]
    cmp byte ptr [rax], 0
    je jt_there
1:  ret

# Is the token eax a mark inside a call, to be read as its letters?  -> ZF set: yes.
# Clobbers no general register.
xc_mark:
    cmp rax, [rip+xc_in]
    je 1f
    cmp rax, [rip+xc_in+8]
1:  ret

# The reader at r8 in the state rcx, one of those from XC_WORD on, takes the byte r11: as jt_one.
# Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
xc_one:
    cmp rcx, XC_VSTR
    je .Lx_text
    ja .Lx_json
    cmp rcx, XC_ARGS
    ja 1f
    je .Lx_args
    cmp rcx, XC_LEAD
    jb .Lx_word
    ja .Lx_name
    call xc_white                   # ---- XC_LEAD: white space, then a fixed text
    je .Lx_ws
    mov qword ptr [r8+TS_ST], XC_WORD
    jmp .Lx_word
1:  cmp rcx, XC_TAG
    je .Lx_tag

    mov rax, [rip+xc_t+X_KEYED*8]   # ---- XC_KEY: the name of a parameter goes on
    cmp r11b, [rax]
    jne 2f
    mov r11, -1
    call jt_par_scan
    test rax, rax
    js .Lx_bad
    bts [r8+TS_SEEN], rcx           # (rsi = its entry, rcx = its place; one that was given is passed over there)
    mov rax, rsi
    sub rax, [rip+tg_tab]
    sub rax, TG_POFF
    shr rax, 4
    push rsi
    call sa_par
    pop rsi
    mov eax, [rsi+8]
    mov [r8+TS_MASK], rax
    mov edx, XC_JSON
    test eax, 64
    jz .Lx_inner
    mov rax, [rip+xc_t+X_ENDP*8]
    mov [r8+TS_NBUF], rax           # what ends the text
    mov qword ptr [r8+TS_VPOS], 0   # and how much of it stands there
    mov qword ptr [r8+TS_NL], 0     # bytes of <![CDATA[ at the begin of the value, -1: none, or it is over
    mov edx, XC_VSTR
    jmp .Lx_behind
2:  call jt_par_scan
    test rax, rax
    js .Lx_bad
    mov [r8+TS_NBUF], rdx
    inc qword ptr [r8+TS_NLEN]
.Lx_good:
    clc
    ret
.Lx_bad:
    stc
    ret
.Lx_ws:
    inc qword ptr [r8+TS_WS]
    cmp qword ptr [r8+TS_WS], JC_WS
    ja .Lx_bad
    clc
    ret

.Lx_inner:
    push rdx
    call jt_inner
    pop rdx
# Behind the byte that ends a name: what is left of the text behind it, then the state rdx.
.Lx_behind:
    mov [r8+TS_ST], rdx
    mov rax, [rip+xc_t+X_ARGS*8]
    inc rax
    cmp byte ptr [rax], 0
    je .Lx_good
.Lx_then:                           # the text rax, then the state rdx
    mov [r8+TS_LP], rax
    mov [r8+TS_LN], rdx
    mov qword ptr [r8+TS_ST], XC_WORD
    clc
    ret

.Lx_word:                           # ---- XC_WORD: a fixed text
    mov rdx, [r8+TS_LP]
    cmp r11b, [rdx]
    jne .Lx_bad
    inc rdx
    mov [r8+TS_LP], rdx
    cmp byte ptr [rdx], 0
    jne .Lx_good
    mov rcx, [r8+TS_LN]
    mov [r8+TS_ST], rcx
    clc
    ret

.Lx_name:                           # ---- XC_NAME: the name of the tool goes on
    mov rax, [rip+xc_t+X_ARGS*8]
    cmp r11b, [rax]
    jne 1f
    mov r11, -1
    call tg_tool_scan
    test rax, rax
    js .Lx_bad
    mov [r8+TS_TOOL], rax
    mov qword ptr [r8+TS_SEEN], 0
    mov qword ptr [r8+TS_WS], 0
    mov edx, XC_ARGS
    jmp .Lx_behind
1:  call tg_tool_scan
    test rax, rax
    js .Lx_bad
    mov [r8+TS_NBUF], rsi
    inc qword ptr [r8+TS_NLEN]
    clc
    ret

.Lx_args:                           # ---- XC_ARGS: white space, then a parameter or the end
    call xc_white
    je .Lx_ws
    cmp r11b, '<'
    jne .Lx_bad
    mov rax, [rip+xc_t+X_ENDF*8]
    cmp byte ptr [rax], 0
    je 1f                           # (the end is a mark)
    mov qword ptr [r8+TS_ST], XC_TAG
    clc
    ret
1:  call jt_left
    jz .Lx_bad
    mov eax, 1
.Lx_par:                            # rax bytes of a parameter's text are there
    add rax, [rip+xc_t+X_PAR*8]
    mov qword ptr [r8+TS_NLEN], 0
    mov edx, XC_KEY
    jmp .Lx_then
.Lx_tag:                            # ---- XC_TAG: which of the two, behind '<'
    cmp r11b, '/'
    je 1f
    cmp r11b, 'p'
    jne .Lx_bad
    call jt_left
    jz .Lx_bad
    mov eax, 2
    jmp .Lx_par
1:  call jt_there
    jne .Lx_bad
    mov rax, [rip+xc_t+X_ENDF*8]
    add rax, 2
    mov qword ptr [r8+TS_WS], 0
    mov edx, JT_TAIL
    jmp .Lx_then

.Lx_text:                           # ---- XC_VSTR: any text up to what ends it
    mov rax, [r8+TS_NL]
    test rax, rax
    js 2f
    cmp qword ptr [rip+dh_form], 11
    jne 1f
    lea rdx, [rip+xc_cdata]
    cmp r11b, [rdx+rax]
    jne 1f
    inc rax
    mov [r8+TS_NL], rax
    cmp byte ptr [rdx+rax], 0
    jne 21f                         # (whether it is text is not known yet)
    mov qword ptr [r8+TS_NUL], -1   # (null there is a text)
    lea rax, [rip+xc_cend]
    mov [r8+TS_NBUF], rax
    mov qword ptr [r8+TS_VPOS], 0
    mov qword ptr [r8+TS_NL], -1
    clc
    ret
1:  mov qword ptr [r8+TS_NL], -1
    cmp rax, 2                      # it was text (of one byte TS_VPOS knows)
    jb 2f
    lea rdx, [rip+xc_cdata]
    call sa_late
2:  mov rdx, [r8+TS_NBUF]
    call sa_text
    test eax, eax
    jz .Lx_bad
21: mov rcx, [r8+TS_VPOS]
    mov rdx, [r8+TS_NBUF]
    cmp r11b, [rdx+rcx]
    jne 3f
    inc rcx
    mov [r8+TS_VPOS], rcx
    cmp byte ptr [rdx+rcx], 0
    jne .Lx_good
    mov qword ptr [r8+TS_WS], 0
    mov qword ptr [r8+TS_ST], XC_ARGS
    clc
    ret
3:  xor eax, eax                    # neither text begins again inside itself, but "]]" and one more ] are "]]"
    cmp r11b, [rdx]
    jne 4f
    mov eax, 1
    cmp r11b, ']'
    jne 4f
    cmp ecx, 2
    jne 4f
    mov eax, 2
4:  mov [r8+TS_VPOS], rax
    clc
    ret

.Lx_json:                           # ---- XC_JSON: a value, as the only one in an object that is never closed
    cmp qword ptr [r8+TS_JS+16], 1
    ja xc_step                      # (inside an object or an array)
    cmp r11b, ','
    je .Lx_bad
    cmp r11b, '}'
    je .Lx_bad
    cmp r11b, '<'
    jne 1f
    mov r11d, '}'                   # the value ends if the object could
    call xc_step
    jc .Lx_bad
    mov rax, [rip+xc_t+X_ENDP*8]
    inc rax
    mov qword ptr [r8+TS_WS], 0
    mov edx, XC_ARGS
    jmp .Lx_then
1:  cmp qword ptr [r8+TS_JS], JM_VALUE
    jne xc_step
    call xc_white
    je xc_step
    call jt_kind
    test rdx, [r8+TS_MASK]
    jz .Lx_bad
xc_step:                            # the reader of the value takes the byte r11
    add r8, TS_JS
    mov al, r11b
    call sa_step
    lea r8, [r8-TS_JS]
    ret

# Is the byte r11 white space?  -> ZF set: yes.
xc_white:
    cmp r11b, ' '
    je 1f
    cmp r11b, 10
    je 1f
    cmp r11b, 9
    je 1f
    cmp r11b, 13
1:  ret

# ---- the answer ----

# In dh_find, in tool_finish: the text of a call, cap .. cap_p, closed by a 0.  A whole one goes on at tf_emit with r12, r13 =
# the name and its length, and argj .. r14 = the arguments without their last brace.  Anything else is text, with its marks:
# -> rax = 0.  Clobbers all caller-saved registers, and rbx and r12 to r15, which tool_finish has saved.
xc_find:
    mov rsi, [rip+cap]
    call js_ws
    mov rdi, [rip+xc_t+X_OPEN*8]
    cmp byte ptr [rdi], ' '         # (it was passed over)
    jne 1f
    inc rdi
1:  call xc_eat
    jne .Lx_none
    mov r12, rsi                    # r12, r13 = the name
    call xc_until
    jne .Lx_none
    mov r13, rcx
    test rcx, rcx
    jz .Lx_none
    mov rbx, rsi                    # rbx = what is still to be read
    mov r14, [rip+argj]
    mov byte ptr [r14], '{'
    inc r14
    xor r15d, r15d                  # r15 = 1: a parameter is there

2:  mov rsi, rbx
    call js_ws
    mov rbx, rsi
    mov rdi, [rip+xc_t+X_PAR*8]
    call xc_eat
    jne 7f
    test r15d, r15d
    jz 3f
    mov byte ptr [r14], ','
    inc r14
3:  mov r15d, 1
    mov rbx, rsi                    # its name
    call xc_until
    jne .Lx_none
    push rsi                        # the value
    mov rdx, rcx
    mov rsi, rbx
    lea rdi, [rip+keybuf]
    cmp ecx, 250
    jbe 31f
    mov ecx, 250
31: rep movsb
    mov byte ptr [rdi], 0
    mov byte ptr [r14], '"'
    lea rdi, [r14+1]
    mov rsi, rbx
    call js_esc
    mov word ptr [rdi], 0x3a22      # '":'
    lea r14, [rdi+2]
    pop rbx                         # rbx = the value
    call dh_type
    push rax                        # the types the schema allows
    cmp qword ptr [rip+dh_form], 11
    jne 4f
    mov rsi, rbx
    lea rdi, [rip+xc_cdata]         # is it in <![CDATA[ and ]]>?
    call xc_eat
    jne 4f
    mov rdx, [rip+cap_p]
    lea rdi, [rip+xc_cend]
    call mem_find
    test rax, rax
    jz 4f
    add rbx, XC_CDATA
    mov ecx, 1
    push rcx                        # (1: a text)
    push rax
    jmp 5f
4:  test dword ptr [rsp], 64        # an object or an array where no text may stand: what ends it could be in one of its strings
    jnz 42f
    mov rsi, rbx
    call js_ws
    mov al, [rsi]
    cmp al, '{'
    je 41f
    cmp al, '['
    jne 42f
41: call js_skip
    mov rsi, rax
    call js_ws
    push rsi
    mov rdi, [rip+xc_t+X_ENDP*8]
    call xc_eat
    pop rax
    je 43f
42: mov rsi, rbx                    # any other, and what is no JSON, goes to the first
    mov rdx, [rip+cap_p]
    mov rdi, [rip+xc_t+X_ENDP*8]
    call mem_find
    test rax, rax
    jnz 43f
    pop rax
    jmp .Lx_none
43: xor ecx, ecx
    push rcx
    push rax
5:  mov byte ptr [rax], 0           # (the first byte of what ends it)
    mov eax, [rsp+16]               # the value is sent as JSON when it is a JSON value of a type the schema allows, else
    mov ecx, eax                    # as a string (tool_finish has the same)
    and ecx, 64
    jz 51f
    cmp eax, 64
    je 61f
    cmp qword ptr [rsp+8], 0
    jne 61f
51: push rax
    mov rsi, rbx                    # (js_valid stops at a byte 0, and a text may have more behind one)
    call cstr_len
    add rdx, rsi
    xor eax, eax
    cmp rdx, [rsp+8]
    jne 53f
    call js_valid
53: pop rdx
    test eax, eax
    jz 61f
    test edx, 64
    jz 52f
    cmp eax, 6
    je 61f
    bt edx, eax
    jnc 61f
52: mov rsi, rbx
    mov rdi, r14
    mov rcx, [rsp]
    sub rcx, rbx
    rep movsb
    mov r14, rdi
    jmp 62f
61: mov byte ptr [r14], '"'
    lea rdi, [r14+1]
    mov rsi, rbx
    mov rdx, [rsp]
    sub rdx, rbx
    call js_esc
    mov byte ptr [rdi], '"'
    lea r14, [rdi+1]
62: pop rbx                         # the first byte of what ends it is put back
    pop rcx
    pop rax
    mov rdi, [rip+xc_t+X_ENDP*8]
    lea rax, [rip+xc_cend]
    test ecx, ecx
    cmovnz rdi, rax
    mov al, [rdi]
    mov [rbx], al
    mov rsi, rbx
    call xc_eat
    mov rbx, rsi
    jmp 2b

7:  mov rdi, [rip+xc_t+X_ENDF*8]    # behind the last parameter: the end, and nothing else
    cmp byte ptr [rdi], 0
    je 8f
    call xc_eat
    jne .Lx_none
    call js_ws
    cmp rsi, [rip+cap_p]
    jne .Lx_none
    jmp 9f
8:  cmp rsi, [rip+cap_p]
    jne .Lx_none
    mov rax, [rip+dh_etc]           # the end is the mark: without it the call was cut
    cmp [rip+dnc_pend], rax
    jne .Lx_none
9:  add rsp, 8
    jmp tf_emit

.Lx_none:
    mov rdi, [rip+ct_p]
    mov rsi, [rip+xc_t+X_TC*8]
    call dh_copy
    mov [rip+ct_p], rdi
    mov rax, [rip+dh_etc]           # closed by its mark, or by the end of the answer
    cmp [rip+dnc_pend], rax
    jne 1f
    mov rdi, [rip+cap_p]
    mov rsi, [rip+xc_t+X_ETC*8]
    call dh_copy
    mov [rip+cap_p], rdi
1:  xor eax, eax
    ret

# Does the text rsi begin with the text rdi?  -> ZF set: yes, and rsi is behind it; else rsi stays.  Clobbers rax, rcx, rdi.
xc_eat:
    mov rcx, rsi
1:  mov al, [rdi]
    test al, al
    jz 2f
    cmp al, [rcx]
    jne 3f
    inc rdi
    inc rcx
    jmp 1b
2:  mov rsi, rcx
    cmp eax, eax
3:  ret

# A name begins at rsi -> ZF set: it ends, rcx = its length, rsi = behind the text that ends it.  Clobbers rax, rdx, rdi.
xc_until:
    mov rdx, rsi
    mov rdi, [rip+xc_t+X_ARGS*8]
1:  mov al, [rsi]
    test al, al
    jz 2f
    cmp al, [rdi]
    je 3f
    inc rsi
    jmp 1b
2:  or eax, 1
    ret
3:  mov rcx, rsi
    sub rcx, rdx
    push rcx
    call xc_eat
    pop rcx
    ret
