# AArch64.  Written by tools/a64/port.py from src/zzxcall.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Two more forms of calls in XML (D149), 10 and 11 of zztool.s, which plain templates have (zzplain.s):
# 10 MiMo's      <tool_call><function=NAME><parameter=KEY>VALUE</parameter>...</function></tool_call>
# 11 MiniCPM5's  <function name="NAME"><param name="KEY">VALUE</param>...</function>
# with nothing else between the parts.  Qwen3.5's (form 3, gen.s) puts each on a line of its own; here a line feed
# around a value is part of it.  MiniCPM5's calls are opened by the mark "<function" and closed by "</function>", and "<param" and
# "</param>" are marks, too, that are read as their letters; a text with <, & or a line feed stands in <![CDATA[ and ]]>.
#
# What differs is in the texts X_*, one list a form.  The grammar is that of zzcall.s with other states (XC_*, defs.inc):
# the name is one of the tools; the parameters are those of the tool, in any order, each once, and the required ones are there
# before the function ends; a value is any text when the schema allows a string, else JSON of a type it allows.  Between the
# parts white space may stand, as models of other forms write it.
#
# xc_start    dh_start        the marks and the fixed texts
# xc_value    dh_value        an argument of an earlier call, MiniCPM5's
# xc_forced   dh_force        a named function
# xc_named    jt_begin        a name that the grammar can hold a call to
# xc_state, xc_one, xc_shut, xc_mark      zzcall.s: where a call begins, the states, where it may end, the marks inside
# xc_find     dh_find         the text of a call
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

.equ X_CALL, 0                      // an earlier call: before the name,
.equ X_ARGS, 1                      // behind it,
.equ X_ENDC, 2                      // the end;
.equ X_PAR, 3                       // a parameter: before its name,
.equ X_KEYED, 4                     // behind it (as X_ARGS: its first byte ends a name),
.equ X_ENDP, 5                      // and behind the value
.equ X_OPEN, 6                      // what the model writes behind the mark, before the name,
.equ X_ENDF, 7                      // and before the mark that closes
.equ X_TC, 8                        // the marks of a call
.equ X_ETC, 9
.equ X_IN1, 10                      // and those inside one, or nothing
.equ X_IN2, 11
.equ X_N, 12
.equ DH_CALL, 2                     // (as in zztool.s)
.equ DH_PAR, 7

.section zvars,"aw",@nobits
.balign 8
xc_t:
    .skip X_N*8                     // the texts of the form
xc_in:
    .skip 2*8                       // the tokens of X_IN1 and X_IN2, -1 = none

.section zcode,"ax",@progbits
.globl xc_start, xc_value, xc_forced, xc_named, xc_state, xc_one, xc_shut, xc_mark, xc_find

xc_mimo:
    .asciz "<tool_call><function="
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
xc_cpm:
    .asciz "<function name=\""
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
xc_cdata:
    .asciz "<![CDATA["
.equ XC_CDATA, .-xc_cdata-1
xc_ecdata:
    .asciz "]]>"
xc_cend:
    .asciz "]]></param>"

# The texts, and the marks: without the two of a call the server has no tools.  Clobbers all caller-saved registers.
.balign 4
xc_start:
    PUSH x30
    PUSH rbx
    PUSH r12
    LA r12, xc_mimo
    LA rax, xc_cpm
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    csel r12, rax, r12, ne
    mov ebx, #0
1:  LA rcx, xc_t
    str r12, [rcx, rbx, lsl #3]
    mov rsi, r12
    bl cstr_len
    add r12, r12, rdx
    add r12, r12, #1
    add ebx, ebx, #1
    cmp ebx, #X_N
    b.lo 1b
    adrp t0, xc_t+X_TC*8
    ldr rsi, [t0, :lo12:xc_t+X_TC*8]
    bl xc_token
    adrp t0, dh_tc
    str rax, [t0, :lo12:dh_tc]
    mov rbx, rax
    adrp t0, xc_t+X_ETC*8
    ldr rsi, [t0, :lo12:xc_t+X_ETC*8]
    bl xc_token
    adrp t0, dh_etc
    str rax, [t0, :lo12:dh_etc]
    orr rbx, rbx, rax
    cmp rbx, #0
    b.mi 3f                         // (one of them is -1)
    adrp t0, xc_t+X_IN1*8
    ldr rsi, [t0, :lo12:xc_t+X_IN1*8]
    bl xc_token
    adrp t0, xc_in
    str rax, [t0, :lo12:xc_in]
    adrp t0, xc_t+X_IN2*8
    ldr rsi, [t0, :lo12:xc_t+X_IN2*8]
    bl xc_token
    adrp t0, xc_in+8
    str rax, [t0, :lo12:xc_in+8]
    LA r12, xc_t
    LA rbx, dh_t+DH_CALL*16
    bl xc_three
    LA r12, xc_t+X_PAR*8
    LA rbx, dh_t+DH_PAR*16
    bl xc_three
    b 4f
3:  adrp t0, dh_form
    str xzr, [t0, :lo12:dh_form]
4:  POP r12
    POP rbx
    POP x30
    ret

xc_three:
                                    // three texts from r12 on to dh_t
    PUSH x30
    PUSH r13
    mov r13d, #3
1:  ldr rsi, [r12]
    bl dh_text
    add r12, r12, #8
    subs r13d, r13d, #1
    b.ne 1b
    POP r13
    POP x30
    ret

# The mark whose text is rsi -> rax, -1: the vocabulary has none, or the text is nothing.  Clobbers all caller-saved registers.
xc_token:
    PUSH x30
    bl cstr_len
    cbz rdx, 1f
    bl tok_find
    PUSH rax
    bl dh_mark
    POP rax
    b.eq 2f
1:  mov rax, #-1
2:  POP x30
    ret

# ---- the prompt ----

# In dh_value: the argument rsi of an earlier call as MiniCPM5's template writes it, a text in <![CDATA[ and ]]> if it has <, & or a line
# feed, anything else as Python's str() (zzcoder.s).  Clobbers all caller-saved registers.
xc_value:
    PUSH x30
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq 199f
    POP x30
    b dq_repr
199:
    PUSH r12
    PUSH rsi
    bl pb_guard
    mov r12, r15
    LA rsi, xc_cdata
    bl pb_cstr
    POP rsi
    bl pb_str
    add rsi, r12, #XC_CDATA         // rsi = the text
    cmp r15, rsi
    b.lo 9f                         // (the prompt is too long, and went back to its begin)
    mov rcx, rsi
1:  cmp rcx, r15
    b.hs 3f
    ldrb t0w, [rcx]
    bfi rax, t0, #0, #8
    add rcx, rcx, #1
    uxtb t0w, eax
    cmp t0w, #'<'
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #'&'
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #10
    b.ne 1b
2:  LA rsi, xc_ecdata
    bl pb_cstr
    b 9f
3:  mov rcx, r15                    // none of them: without the mark
    sub rcx, rcx, rsi
    mov rdi, r12
    REP_MOVSB
    mov r15, rdi
9:  POP r12
    POP x30
    ret

# In dh_force, for a named function: rbx = the end of its name in tmp, rdi = cap, and rbx of the caller on the stack.  The
# prompt goes on with the name up to its arguments; as in dh_force the text is in cap, too.  Clobbers all caller-saved registers.
xc_forced:
    strb wzr, [rbx]
    adrp t0, xc_t+X_OPEN*8
    ldr rsi, [t0, :lo12:xc_t+X_OPEN*8]
    bl dh_copy
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl dh_copy
    adrp t0, xc_t+X_ARGS*8
    ldr rsi, [t0, :lo12:xc_t+X_ARGS*8]
    bl dh_copy
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    bl jt_given
    b dh_forced

# ---- the grammar (zzcall.s) ----

# A name stands as it is up to the byte that ends it.  Is that of the entry rax (a tool or a parameter) without that byte?
# -> ZF set: yes, and with every other form.  Clobbers rax, rcx, rdi.
xc_named:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.lo 8f
    ldr edi, [rax]
    ldr ecx, [rax, #4]
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rdi, rdi, t0
    add rdi, rdi, #40960
    adrp t0, xc_t+X_ARGS*8
    ldr rax, [t0, :lo12:xc_t+X_ARGS*8]
    ldrb t0w, [rax]
    bfi eax, t0w, #0, #8
1:  cbz rcx, 8f
    sub rcx, rcx, #1
    uxtb t0w, eax
    ldrb t1w, [rdi, rcx]
    cmp t0w, t1w
    b.ne 1b
    orr eax, eax, #1
    cmp eax, #0
    ret
8:  cmp eax, eax
    ret

# The reader at r8 is behind the mark that opens a call; TS_WS and TS_NLEN are 0.  Clobbers rax.
xc_state:
    adrp t0, xc_t+X_OPEN*8
    ldr rax, [t0, :lo12:xc_t+X_OPEN*8]
    str rax, [r8, #TS_LP]
    mov t0, #22
    str t0, [r8, #TS_LN]
    mov t0, #21
    str t0, [r8]
    ldrb t0w, [rax]                 // (MiniCPM5's: the blank is there)
    cmp t0w, #' '
    b.ne 1f
    mov t0, #20
    str t0, [r8]
1:  ret

# May the mark that closes a call come here, where no text stands before it (MiniCPM5's)?  -> ZF set: yes.  Clobbers rax, rcx, rdx.
xc_shut:
    ldr t0, [r8]
    cmp t0, #23
    b.ne 1f
    adrp t0, xc_t+X_ENDF*8
    ldr rax, [t0, :lo12:xc_t+X_ENDF*8]
    ldrb t0w, [rax]
    cmp t0w, #0
    b.eq jt_there
1:  ret

# Is the token eax a mark inside a call, to be read as its letters?  -> ZF set: yes.
# Clobbers no general register.
xc_mark:
    adrp t1, xc_in
    ldr t0, [t1, :lo12:xc_in]
    cmp rax, t0
    b.eq 1f
    adrp t1, xc_in+8
    ldr t0, [t1, :lo12:xc_in+8]
    cmp rax, t0
1:  ret

# The reader at r8 in the state rcx, one of those from XC_WORD on, takes the byte r11: as jt_one.
# Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
xc_one:
    PUSH x30
    cmp rcx, #26
    b.eq .Lx_text
    b.hi .Lx_json
    cmp rcx, #23
    b.hi 1f
    b.eq .Lx_args
    cmp rcx, #21
    b.lo .Lx_word
    b.hi .Lx_name
    bl xc_white                     // ---- XC_LEAD: white space, then a fixed text
    b.eq .Lx_ws
    mov t0, #20
    str t0, [r8]
    b .Lx_word
1:  cmp rcx, #24
    b.eq .Lx_tag

    adrp t0, xc_t+X_KEYED*8         // ---- XC_KEY: the name of a parameter goes on
    ldr rax, [t0, :lo12:xc_t+X_KEYED*8]
    ldrb t0w, [rax]
    cmp r11d, t0w
    b.ne 2f
    mov r11, #-1
    bl jt_par_scan
    tbnz rax, #63, .Lx_bad
    add t2, r8, #TS_SEEN            // (rsi = its entry, rcx = its place; one that was given is passed over there)
    lsr t0, rcx, #6
    add t1, t2, t0, lsl #3
    ldr t3, [t1]
    mov t4, #1
    lsl t4, t4, rcx
    orr t3, t3, t4
    str t3, [t1]
    mov rax, rsi
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    sub rax, rax, t0
    sub rax, rax, #8192
    lsr rax, rax, #4
    PUSH rsi
    bl sa_par
    POP rsi
    ldr eax, [rsi, #8]
    str rax, [r8, #TS_MASK]
    mov edx, #27
    tbz eax, #6, .Lx_inner
    adrp t0, xc_t+X_ENDP*8
    ldr rax, [t0, :lo12:xc_t+X_ENDP*8]
    str rax, [r8, #TS_NBUF]         // what ends the text
    str xzr, [r8, #TS_VPOS]         // and how much of it stands there
    str xzr, [r8, #TS_NL]           // bytes of <![CDATA[ at the begin of the value, -1: none, or it is over
    mov edx, #26
    b .Lx_behind
2:  bl jt_par_scan
    tbnz rax, #63, .Lx_bad
    str rdx, [r8, #TS_NBUF]
    ldr t0, [r8, #TS_NLEN]
    add t0, t0, #1
    str t0, [r8, #TS_NLEN]
.Lx_good:
    cmp xzr, xzr
    POP x30
    ret
.Lx_bad:
    cmn xzr, xzr
    POP x30
    ret
.Lx_ws:
    ldr t0, [r8, #TS_WS]
    add t0, t0, #1
    str t0, [r8, #TS_WS]
    ldr t0, [r8, #TS_WS]
    cmp t0, #32
    b.hi .Lx_bad
    cmp xzr, xzr
    POP x30
    ret

.Lx_inner:
    PUSH rdx
    bl jt_inner
    POP rdx
# Behind the byte that ends a name: what is left of the text behind it, then the state rdx.
.Lx_behind:
    str rdx, [r8]
    adrp t0, xc_t+X_ARGS*8
    ldr rax, [t0, :lo12:xc_t+X_ARGS*8]
    add rax, rax, #1
    ldrb t0w, [rax]
    cbz t0w, .Lx_good
.Lx_then:
                                    // the text rax, then the state rdx
    str rax, [r8, #TS_LP]
    str rdx, [r8, #TS_LN]
    mov t0, #20
    str t0, [r8]
    cmp xzr, xzr
    POP x30
    ret

.Lx_word:
                                    // ---- XC_WORD: a fixed text
    ldr rdx, [r8, #TS_LP]
    ldrb t0w, [rdx]
    cmp r11d, t0w
    b.ne .Lx_bad
    add rdx, rdx, #1
    str rdx, [r8, #TS_LP]
    ldrb t0w, [rdx]
    cbnz t0w, .Lx_good
    ldr rcx, [r8, #TS_LN]
    str rcx, [r8]
    cmp xzr, xzr
    POP x30
    ret

.Lx_name:
                                    // ---- XC_NAME: the name of the tool goes on
    adrp t0, xc_t+X_ARGS*8
    ldr rax, [t0, :lo12:xc_t+X_ARGS*8]
    ldrb t0w, [rax]
    cmp r11d, t0w
    b.ne 1f
    mov r11, #-1
    bl tg_tool_scan
    tbnz rax, #63, .Lx_bad
    str rax, [r8, #TS_TOOL]
    str xzr, [r8, #TS_SEEN]
    str xzr, [r8, #TS_WS]
    mov edx, #23
    b .Lx_behind
1:  bl tg_tool_scan
    tbnz rax, #63, .Lx_bad
    str rsi, [r8, #TS_NBUF]
    ldr t0, [r8, #TS_NLEN]
    add t0, t0, #1
    str t0, [r8, #TS_NLEN]
    cmp xzr, xzr
    POP x30
    ret

.Lx_args:
                                    // ---- XC_ARGS: white space, then a parameter or the end
    bl xc_white
    b.eq .Lx_ws
    cmp r11d, #'<'
    b.ne .Lx_bad
    adrp t0, xc_t+X_ENDF*8
    ldr rax, [t0, :lo12:xc_t+X_ENDF*8]
    ldrb t0w, [rax]
    cbz t0w, 1f                     // (the end is a mark)
    mov t0, #24
    str t0, [r8]
    cmp xzr, xzr
    POP x30
    ret
1:  bl jt_left
    b.eq .Lx_bad
    mov eax, #1
.Lx_par:
                                    // rax bytes of a parameter's text are there
    adrp t1, xc_t+X_PAR*8
    ldr t0, [t1, :lo12:xc_t+X_PAR*8]
    add rax, rax, t0
    str xzr, [r8, #TS_NLEN]
    mov edx, #25
    b .Lx_then
.Lx_tag:
                                    // ---- XC_TAG: which of the two, behind '<'
    cmp r11d, #'/'
    b.eq 1f
    cmp r11d, #'p'
    b.ne .Lx_bad
    bl jt_left
    b.eq .Lx_bad
    mov eax, #2
    b .Lx_par
1:  bl jt_there
    b.ne .Lx_bad
    adrp t0, xc_t+X_ENDF*8
    ldr rax, [t0, :lo12:xc_t+X_ENDF*8]
    add rax, rax, #2
    str xzr, [r8, #TS_WS]
    mov edx, #13
    b .Lx_then

.Lx_text:
                                    // ---- XC_VSTR: any text up to what ends it
    ldr rax, [r8, #TS_NL]
    tbnz rax, #63, 2f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #11
    b.ne 1f
    LA rdx, xc_cdata
    ldrb t0w, [rdx, rax]
    cmp r11d, t0w
    b.ne 1f
    add rax, rax, #1
    str rax, [r8, #TS_NL]
    ldrb t0w, [rdx, rax]
    cbnz t0w, 21f                   // (whether it is text is not known yet)
    mov t0, #-1                     // (null there is a text)
    str t0, [r8, #TS_NUL]
    LA rax, xc_cend
    str rax, [r8, #TS_NBUF]
    str xzr, [r8, #TS_VPOS]
    mov t0, #-1
    str t0, [r8, #TS_NL]
    cmp xzr, xzr
    POP x30
    ret
1:  mov t0, #-1
    str t0, [r8, #TS_NL]
    cmp rax, #2                     // it was text (of one byte TS_VPOS knows)
    b.lo 2f
    LA rdx, xc_cdata
    bl sa_late
2:  ldr rdx, [r8, #TS_NBUF]
    bl sa_text
    cbz eax, .Lx_bad
21: ldr rcx, [r8, #TS_VPOS]
    ldr rdx, [r8, #TS_NBUF]
    uxtb t0w, r11d
    ldrb t1w, [rdx, rcx]
    cmp t0w, t1w
    b.ne 3f
    add rcx, rcx, #1
    str rcx, [r8, #TS_VPOS]
    ldrb t0w, [rdx, rcx]
    cbnz t0w, .Lx_good
    str xzr, [r8, #TS_WS]
    mov t0, #23
    str t0, [r8]
    cmp xzr, xzr
    POP x30
    ret
3:  mov eax, #0                     // neither text begins again inside itself, but "]]" and one more ] are "]]"
    uxtb t0w, r11d
    ldrb t1w, [rdx]
    cmp t0w, t1w
    b.ne 4f
    mov eax, #1
    uxtb t0w, r11d
    cmp t0w, #']'
    b.ne 4f
    cmp ecx, #2
    b.ne 4f
    mov eax, #2
4:  str rax, [r8, #TS_VPOS]
    cmp xzr, xzr
    POP x30
    ret

.Lx_json:
                                    // ---- XC_JSON: a value, as the only one in an object that is never closed
    ldr t0, [r8, #(TS_JS+16)]
    cmp t0, #1
    b.hi .Lxc_step_in               // (inside an object or an array)
    cmp r11d, #','
    b.eq .Lx_bad
    cmp r11d, #'}'
    b.eq .Lx_bad
    cmp r11d, #'<'
    b.ne 1f
    mov r11d, #'}'                  // the value ends if the object could
    bl xc_step
    b.lo .Lx_bad
    adrp t0, xc_t+X_ENDP*8
    ldr rax, [t0, :lo12:xc_t+X_ENDP*8]
    add rax, rax, #1
    str xzr, [r8, #TS_WS]
    mov edx, #23
    b .Lx_then
1:  ldr t0, [r8, #TS_JS]
    cmp t0, #1
    b.ne .Lxc_step_in
    bl xc_white
    b.eq .Lxc_step_in
    bl jt_kind
    ldr t0, [r8, #TS_MASK]
    tst rdx, t0
    b.eq .Lx_bad
    b .Lxc_step_in
xc_step:
                                    // the reader of the value takes the byte r11
    PUSH x30
.Lxc_step_in:
    add r8, r8, #TS_JS
    bfi rax, r11, #0, #8
    bl sa_step
    sub r8, r8, #88
    POP x30
    ret

# Is the byte r11 white space?  -> ZF set: yes.
xc_white:
    cmp r11d, #' '
    b.eq 1f
    cmp r11d, #10
    b.eq 1f
    cmp r11d, #9
    b.eq 1f
    cmp r11d, #13
1:  ret

# ---- the answer ----

# In dh_find, in tool_finish: the text of a call, cap .. cap_p, closed by a 0.  A whole one goes on at tf_emit with r12, r13 =
# the name and its length, and argj .. r14 = the arguments without their last brace.  Anything else is text, with its marks:
# -> rax = 0.  Clobbers all caller-saved registers, and rbx and r12 to r15, which tool_finish has saved.
xc_find:
    PUSH x30
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    bl js_ws
    adrp t0, xc_t+X_OPEN*8
    ldr rdi, [t0, :lo12:xc_t+X_OPEN*8]
    ldrb t0w, [rdi]                 // (it was passed over)
    cmp t0w, #' '
    b.ne 1f
    add rdi, rdi, #1
1:  bl xc_eat
    b.ne .Lx_none
    mov r12, rsi                    // r12, r13 = the name
    bl xc_until
    b.ne .Lx_none
    mov r13, rcx
    cbz rcx, .Lx_none
    mov rbx, rsi                    // rbx = what is still to be read
    adrp t0, argj
    ldr r14, [t0, :lo12:argj]
    mov t0w, #'{'
    strb t0w, [r14]
    add r14, r14, #1
    mov r15d, #0                    // r15 = 1: a parameter is there

2:  mov rsi, rbx
    bl js_ws
    mov rbx, rsi
    adrp t0, xc_t+X_PAR*8
    ldr rdi, [t0, :lo12:xc_t+X_PAR*8]
    bl xc_eat
    b.ne 7f
    cbz r15d, 3f
    mov t0w, #','
    strb t0w, [r14]
    add r14, r14, #1
3:  mov r15d, #1
    mov rbx, rsi                    // its name
    bl xc_until
    b.ne .Lx_none
    PUSH rsi                        // the value
    mov rdx, rcx
    mov rsi, rbx
    LA rdi, keybuf
    cmp ecx, #250
    b.ls 31f
    mov ecx, #250
31: REP_MOVSB
    strb wzr, [rdi]
    mov t0w, #'"'
    strb t0w, [r14]
    add rdi, r14, #1
    mov rsi, rbx
    bl js_esc
    mov t0w, #0x3a22                // '":'
    strh t0w, [rdi]
    add r14, rdi, #2
    POP rbx                         // rbx = the value
    bl dh_type
    PUSH rax                        // the types the schema allows
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #11
    b.ne 4f
    mov rsi, rbx
    LA rdi, xc_cdata                // is it in <![CDATA[ and ]]>?
    bl xc_eat
    b.ne 4f
    adrp t0, cap_p
    ldr rdx, [t0, :lo12:cap_p]
    LA rdi, xc_cend
    bl mem_find
    cbz rax, 4f
    add rbx, rbx, #XC_CDATA
    mov ecx, #1
    PUSH rcx                        // (1: a text)
    PUSH rax
    b 5f
4:  ldr t0w, [sp]                   // an object or an array where no text may stand: what ends it could be in one of its strings
    tbnz t0w, #6, 42f
    mov rsi, rbx
    bl js_ws
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'{'
    b.eq 41f
    uxtb t0w, eax
    cmp t0w, #'['
    b.ne 42f
41: bl js_skip
    mov rsi, rax
    bl js_ws
    PUSH rsi
    adrp t0, xc_t+X_ENDP*8
    ldr rdi, [t0, :lo12:xc_t+X_ENDP*8]
    bl xc_eat
    POP rax
    b.eq 43f
42: mov rsi, rbx                    // any other, and what is no JSON, goes to the first
    adrp t0, cap_p
    ldr rdx, [t0, :lo12:cap_p]
    adrp t0, xc_t+X_ENDP*8
    ldr rdi, [t0, :lo12:xc_t+X_ENDP*8]
    bl mem_find
    cbnz rax, 43f
    POP rax
    b .Lx_none
43: mov ecx, #0
    PUSH rcx
    PUSH rax
5:  strb wzr, [rax]                 // (the first byte of what ends it)
    ldr eax, [sp, #32]              // the value is sent as JSON when it is a JSON value of a type the schema allows, else
    mov ecx, eax                    // as a string (tool_finish has the same)
    ands ecx, ecx, #64
    b.eq 51f
    cmp eax, #64
    b.eq 61f
    ldr t0, [sp, #16]
    cbnz t0, 61f
51: PUSH rax
    mov rsi, rbx                    // (js_valid stops at a byte 0, and a text may have more behind one)
    bl cstr_len
    add rdx, rdx, rsi
    mov eax, #0
    ldr t0, [sp, #16]
    cmp rdx, t0
    b.ne 53f
    bl js_valid
53: POP rdx
    cbz eax, 61f
    tbz edx, #6, 52f
    cmp eax, #6
    b.eq 61f
    lsr t0w, edx, eax
    tbz t0w, #0, 61f
52: mov rsi, rbx
    mov rdi, r14
    ldr rcx, [sp]
    sub rcx, rcx, rbx
    REP_MOVSB
    mov r14, rdi
    b 62f
61: mov t0w, #'"'
    strb t0w, [r14]
    add rdi, r14, #1
    mov rsi, rbx
    ldr rdx, [sp]
    sub rdx, rdx, rbx
    bl js_esc
    mov t0w, #'"'
    strb t0w, [rdi]
    add r14, rdi, #1
62: POP rbx                         // the first byte of what ends it is put back
    POP rcx
    POP rax
    adrp t0, xc_t+X_ENDP*8
    ldr rdi, [t0, :lo12:xc_t+X_ENDP*8]
    LA rax, xc_cend
    cmp ecx, #0
    csel rdi, rax, rdi, ne
    ldrb t0w, [rdi]
    bfi rax, t0, #0, #8
    strb eax, [rbx]
    mov rsi, rbx
    bl xc_eat
    mov rbx, rsi
    b 2b

7:  adrp t0, xc_t+X_ENDF*8          // behind the last parameter: the end, and nothing else
    ldr rdi, [t0, :lo12:xc_t+X_ENDF*8]
    ldrb t0w, [rdi]
    cbz t0w, 8f
    bl xc_eat
    b.ne .Lx_none
    bl js_ws
    adrp t1, cap_p
    ldr t0, [t1, :lo12:cap_p]
    cmp rsi, t0
    b.ne .Lx_none
    b 9f
8:  adrp t1, cap_p
    ldr t0, [t1, :lo12:cap_p]
    cmp rsi, t0
    b.ne .Lx_none
    adrp t0, dh_etc                 // the end is the mark: without it the call was cut
    ldr rax, [t0, :lo12:dh_etc]
    adrp t1, dnc_pend
    ldr t0, [t1, :lo12:dnc_pend]
    cmp t0, rax
    b.ne .Lx_none
9:  add sp, sp, #16
    b tf_emit

.Lx_none:
    adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    adrp t0, xc_t+X_TC*8
    ldr rsi, [t0, :lo12:xc_t+X_TC*8]
    bl dh_copy
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
    adrp t0, dh_etc                 // closed by its mark, or by the end of the answer
    ldr rax, [t0, :lo12:dh_etc]
    adrp t1, dnc_pend
    ldr t0, [t1, :lo12:dnc_pend]
    cmp t0, rax
    b.ne 1f
    adrp t0, cap_p
    ldr rdi, [t0, :lo12:cap_p]
    adrp t0, xc_t+X_ETC*8
    ldr rsi, [t0, :lo12:xc_t+X_ETC*8]
    bl dh_copy
    adrp t0, cap_p
    str rdi, [t0, :lo12:cap_p]
1:  mov eax, #0
    POP x30
    ret

# Does the text rsi begin with the text rdi?  -> ZF set: yes, and rsi is behind it; else rsi stays.  Clobbers rax, rcx, rdi.
xc_eat:
    mov rcx, rsi
1:  ldrb t0w, [rdi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 2f
    uxtb t0w, eax
    ldrb t1w, [rcx]
    cmp t0w, t1w
    b.ne 3f
    add rdi, rdi, #1
    add rcx, rcx, #1
    b 1b
2:  mov rsi, rcx
    cmp eax, eax
3:  ret

# A name begins at rsi -> ZF set: it ends, rcx = its length, rsi = behind the text that ends it.  Clobbers rax, rdx, rdi.
xc_until:
    PUSH x30
    mov rdx, rsi
    adrp t0, xc_t+X_ARGS*8
    ldr rdi, [t0, :lo12:xc_t+X_ARGS*8]
1:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 2f
    uxtb t0w, eax
    ldrb t1w, [rdi]
    cmp t0w, t1w
    b.eq 3f
    add rsi, rsi, #1
    b 1b
2:  orr eax, eax, #1
    cmp eax, #0
    POP x30
    ret
3:  mov rcx, rsi
    sub rcx, rcx, rdx
    PUSH rcx
    bl xc_eat
    POP rcx
    POP x30
    ret
