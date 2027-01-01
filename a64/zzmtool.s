# AArch64.  Written by tools/a64/port.py from src/zzmtool.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The tools of Mistral's templates (D137), forms 7 to 9 of zztool.s (what comes here with 10 or 11 goes on to zzxcall.s).  A call has a mark before it and none behind it:
# 7  Nemo      [TOOL_CALLS][{"name": "NAME", "arguments": {...}, "id": "ID"}, ...]</s>, Mistral Small 2409 (D152) with a blank before the bracket
# 8  Small 3.2 [TOOL_CALLS]NAME[CALL_ID]ID[ARGS]{...} for each, then </s>
# 9  the others    [TOOL_CALLS]NAME[ARGS]{...}        for each, then </s>
# The tools stand as JSON between [AVAILABLE_TOOLS] and [/AVAILABLE_TOOLS], and what a tool gave between
# [TOOL_RESULTS] and [/TOOL_RESULTS].  An id has nine letters or digits.  What else a template does is mt_kind,
# three bits of its row in zztpl.inc: MT_*.  The template of Mistral Small 2409 is a plain one (zzplain.s), which sets mt_kind itself.
#
# Many files have no name for some of these marks (their tokenizer has <SPECIAL_32> for [ARGS]).  Such a mark is
# text, for the model to read and to write, as in llama.cpp.
#
# mt_known    mi_known        the form, from the row
# mt_start    dh_start        the marks and the fixed text
# mt_begin    mi_prompt, pl_prompt    where the tools stand,
# mt_here, mt_rest, mt_say    and there they are written; what a system text says of them
# mt_turn     mi_prompt, pl_prompt    a message with calls, or of a tool
# mt_forced   dh_force        a named function
# mt_named    jt_begin        a name the grammar can hold a call to
# mt_state, mt_one    zzcall.s     the grammar: where a call begins, and the states it adds
# mt_find     dh_find         the text of a call, or of several
# mt_idhead, mt_idnum     tf_emit (chat.s)     the id of a call
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

.equ MT_A, 0                        // form 9: the tools behind the system text
.equ MT_SAYS, 1                     // as MT_A, without brackets and commas, and the system text says how to call one
.equ MT_TELLS, 2                    // the same in other words
.equ MT_NINE, 3                     // form 8: the tools before the last question; no text beside a call; ids of nine
.equ MT_LAST, 4                     // the same; its template takes a longer id, of which the last nine stand
.equ MT_UNSLOTH, 5                  // form 8: the text stays, a longer id too, and the tools have another place
.equ MT_NEMO, 6                     // form 7: as MT_NINE
.equ MT_ANY, 7                      // form 7: any id
.equ MT_SPACED, 8                   // form 7: as MT_NEMO, a blank behind each mark that opens (in no row: pl_known sets it)
.equ MTB_TOOLS, 15                  // the bits of a row: DTB_TOOLS of zzchat.s,
.equ MTB_KIND, 9                    // the two lower bits of the kind,
.equ MTB_KIND2, 13                  // and the upper one
.equ MT_ID, 9                       // characters of an id
.equ M_TOOLS, 0                     // the marks in mt_marks
.equ M_ETOOLS, 1
.equ M_CALL, 2
.equ M_RES, 3
.equ M_ERES, 4
.equ M_TEXT, 5
.equ M_ID, 6
.equ M_ARGS, 7
.equ M_N, 8

.section zcode,"ax",@progbits
.globl mt_t_args                    // zzzjserve.s
.globl mt_known, mt_start, mt_begin, mt_here, mt_rest, mt_say, mt_turn, mt_forced, mt_named, mt_state, mt_one, mt_find, mt_idhead, mt_idnum

mt_texts:
    .asciz "[AVAILABLE_TOOLS]"
    .asciz "[/AVAILABLE_TOOLS]"
    .asciz "[TOOL_CALLS]"
    .asciz "[TOOL_RESULTS]"
    .asciz "[/TOOL_RESULTS]"
    .asciz "[TOOL_CONTENT]"
mt_t_id:
    .asciz "[CALL_ID]"
mt_t_args:
    .asciz "[ARGS]"
mt_t_call:
    .asciz "[TOOL_CALLS]"
mt_says:
    .ascii "\n\nIf you choose to call any of the tools made available to you, use only this exact format: "
    .ascii "[TOOL_CALLS]function_name[ARGS]{\"arg1\": \"value1\", \"arg2\": \"value2\"}"
    .asciz "[TOOL_CALLS]function_name2[ARGS]{\"arg1\": \"value1\"}..."
mt_tells:
    .ascii "\n\n<TOOL_CALL_FORMAT>\nWhen calling tools, use the following format: "
    .ascii "[TOOL_CALLS]function_name[ARGS]{\"arg1\": \"value1\", \"arg2\": \"value2\"}"
    .ascii "[TOOL_CALLS]function_name2[ARGS]{\"arg1\": \"value1\"}...\nFor example: "
    .ascii "[TOOL_CALLS]bash[ARGS]{\"command\": \"ls -la\"}"
    .ascii "[TOOL_CALLS]str_replace_editor[ARGS]{\"command\": \"view\", \"path\": \"file.py\"}"
    .asciz "\n</TOOL_CALL_FORMAT>"
mt_open:
    .asciz "["
mt_close:
    .asciz "]"
mt_comma:
    .ascii ","
mt_blank:
    .asciz " "
mt_quote:
    .asciz "\""
mt_colon:
    .asciz "\": "
mt_fn:
    .asciz "{\"type\": \"function\", \"function\": {"
mt_efn:
    .asciz "}}"
mt_k_ret:
    .asciz "return"
mt_k_id:
    .asciz "id"
mt_k_tcid:
    .asciz "tool_call_id"
mt_c_name:
    .asciz "{\"name\": "
mt_c_args:
    .asciz ", \"arguments\": "
mt_c_id:
    .asciz ", \"id\": \""
mt_c_end:
    .asciz "\"}"
mt_none:
    .asciz "\"\""
mt_r_text:
    .asciz "{\"content\": "
mt_r_id:
    .asciz ", \"call_id\": \""
mt_f_gap:
    .ascii " "
mt_f_name:
    .asciz "[{\"name\": \""
mt_f_args:
    .asciz "\", \"arguments\":"     // (as dh_behind)
mt_f_id:
    .asciz "\"id\":\""

# ecx = the row of a template of Mistral's: the form of its tools.  Keeps rcx; clobbers rax.
.balign 4
mt_known:
    tbz ecx, #15, 9f
    mov eax, ecx
    lsr eax, eax, #MTB_KIND
    and eax, eax, #3
    tbz ecx, #13, 1f
    add eax, eax, #4
1:  adrp t0, mt_kind
    str rax, [t0, :lo12:mt_kind]
    mov t0, #7
    adrp t1, dh_form
    str t0, [t1, :lo12:dh_form]
    cmp eax, #MT_NEMO
    b.hs 9f
    mov t0, #8
    adrp t1, dh_form
    str t0, [t1, :lo12:dh_form]
    cmp eax, #MT_NINE
    b.hs 9f
    mov t0, #9
    adrp t1, dh_form
    str t0, [t1, :lo12:dh_form]
9:  ret

# The marks, -1 for one that the vocabulary does not have as a mark, and the fixed text.  Without the one that opens a
# call the server has no tools.  Clobbers all caller-saved registers.
mt_start:
    PUSH x30
    adrp t1, hy_on                  // calls in a channel are read as those of the form 9
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 199f
    POP x30
    b hy_start
199:
    PUSH rbx
    PUSH r12
    mov t0w, #-1
    adrp t1, dh_etc
    str t0w, [t1, :lo12:dh_etc]
    LA r12, mt_texts
    mov ebx, #0
1:  mov rsi, r12
    bl cstr_len
    add r12, r12, rdx
    add r12, r12, #1
    bl tok_find
    PUSH rax
    bl dh_mark
    POP rax
    b.eq 2f
    mov rax, #-1
2:  LA rcx, mt_marks
    str rax, [rcx, rbx, lsl #3]
    add ebx, ebx, #1
    cmp ebx, #M_N
    b.lo 1b
    adrp t0, mt_marks+M_CALL*8
    ldr rax, [t0, :lo12:mt_marks+M_CALL*8]
    adrp t0, dh_tc
    str eax, [t0, :lo12:dh_tc]
    cmn rax, #1
    b.ne 3f
    adrp t0, dh_form
    str xzr, [t0, :lo12:dh_form]
3:  LA rbx, dh_t
    LA rsi, mt_says
    adrp t1, mt_kind
    ldr t0, [t1, :lo12:mt_kind]
    cmp t0, #MT_SAYS
    b.eq 4f
    LA rsi, mt_tells
    adrp t1, mt_kind
    ldr t0, [t1, :lo12:mt_kind]
    cmp t0, #MT_TELLS
    b.ne 5f
4:  bl dh_text
5:  POP r12
    POP rbx
    POP x30
    ret

# Append the mark eax: its token, or its text.  Clobbers rax, rcx, rsi.
mt_put:
    LA rcx, mt_marks
    ldr rcx, [rcx, rax, lsl #3]
    cmn rcx, #1
    b.eq 1f
    mov eax, ecx
    b pb_special
1:  LA rsi, mt_texts
2:  cbz eax, pb_cstr
3:  add rsi, rsi, #1
    ldrb t0w, [rsi, #-1]
    cbnz t0w, 3b
    sub eax, eax, #1
    b 2b

# The same for a mark that opens, with the blank behind it that MT_SPACED has.  Clobbers rax, rcx, rsi.
mt_put_open:
    PUSH x30
    bl mt_put
    adrp t1, mt_kind
    ldr t0, [t1, :lo12:mt_kind]
    cmp t0, #MT_SPACED
    b.ne 1f
    LA rsi, mt_blank
    POP x30
    b pb_cstr
1:  POP x30
    ret

# ---- the prompt ----

# A request begins, rbx = its first message -> mt_at = the message before which the tools stand, 0: behind all, and
# mt_due = 1 when they are still to be written.  The templates of the forms 7 and 8 write them again before each question that is
# the same as the last, Unsloth's in more places yet (docs/decisions.md, D137); here they stand once, as Mistral's own tokenizer has it: a prompt is no longer than the queue was told
# (sv_fits).  Keeps rbx; clobbers all other caller-saved registers.
mt_begin:
    PUSH x30
    adrp t0, mt_due
    str xzr, [t0, :lo12:mt_due]
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.lo 9f
    adrp t1, dh_tools
    ldr t0, [t1, :lo12:dh_tools]
    cbz t0, 9f
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    adrp t1, mt_kind
    ldr t0, [t1, :lo12:mt_kind]
    cmp t0, #MT_NINE
    b.hs 2f
    bl dc_role                      // behind the first system text
    mov rax, rbx
    b.ne 1f
    mov rsi, rbx
    bl js_next
1:  mov t0, #1
    adrp t1, mt_due
    str t0, [t1, :lo12:mt_due]
    b 8f
2:  mov r12d, #0                    // r12 = the last question
    mov r13d, #0                    // r13 = the message behind the last answer without calls that is not the first message (mi_bare)
4:  bl dc_role
    mov r14d, eax                   // r14 = the role of the last message, or 4: such an answer
    cmp eax, #1
    csel r12, rbx, r12, eq
    cmp eax, #2
    b.ne 5f
    adrp t1, mi_bare
    ldr t0, [t1, :lo12:mi_bare]
    cmp rbx, t0
    b.eq 5f
    bl dc_calls
    b.ne 5f
    mov r14d, #4
5:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbz rax, 7f
    cmp r14d, #4
    b.ne 4b
    mov r13, rbx
    b 4b
7:  mov rax, r12
    adrp t1, mt_kind
    ldr t0, [t1, :lo12:mt_kind]
    cmp t0, #MT_UNSLOTH
    b.ne 71f
    cmp r14d, #1
    b.eq 71f
    cmp r14d, #3
    b.ne 72f
    cmp r13, #0
    csel rax, r13, rax, ne
    cbz rax, 72f
71: cbz rax, 81f                    // no question: no tools
    b 74f
72: adrp t0, mi_bare                // else behind the first message, if it is an answer without calls
    ldr rbx, [t0, :lo12:mi_bare]
    cbz rbx, 81f
    bl dc_role
    cmp eax, #2
    b.ne 81f
    bl dc_calls
    b.ne 81f
    mov rsi, rbx
    bl js_next
74: mov t0, #1
    adrp t1, mt_due
    str t0, [t1, :lo12:mt_due]
8:  adrp t0, mt_at
    str rax, [t0, :lo12:mt_at]
81: adrp t0, mi_bare                // (with tools every answer has an end)
    str xzr, [t0, :lo12:mi_bare]
    POP r14
    POP r13
    POP r12
    POP rbx
9:  POP x30
    ret

# Before the message rbx: the tools, if this is their place.  mt_rest: behind the last one.  Clobber all caller-saved registers.
mt_here:
    PUSH x30
    adrp t1, mt_at
    ldr t0, [t1, :lo12:mt_at]
    cmp t0, rbx
    b.ne 1f
# They go behind the prompt at r15, which grows.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
    b .Lmt_rest_in
mt_rest:
    PUSH x30
.Lmt_rest_in:
    adrp t1, mt_due
    ldr t0, [t1, :lo12:mt_due]
    cbnz t0, mt_list
1:  POP x30
    ret

# The end of the first system text: what the template says there of tools.  Clobbers rax, rcx, rsi, rdi.
mt_say:
    adrp t1, mt_due
    ldr t0, [t1, :lo12:mt_due]
    cbz t0, 1f
    adrp t0, mt_kind
    ldr rax, [t0, :lo12:mt_kind]
    sub rax, rax, #1
    cmp rax, #(MT_TELLS-MT_SAYS)
    b.hi 1f
    mov eax, #0
    b dh_put
1:  ret

# The tools.  Clobbers all caller-saved registers.
mt_list:
    PUSH r12
    PUSH r13
    adrp t0, mt_due
    str xzr, [t0, :lo12:mt_due]
    mov eax, #0                     // M_TOOLS
    bl mt_put_open
    LA rsi, mt_open
    bl mt_brack
    mov r13d, #0                    // 1: one stands there
    adrp t0, dh_tools
    ldr r12, [t0, :lo12:dh_tools]
1:  ldrb t0w, [r12]                 // (anything that is not an object is left out)
    cmp t0w, #'{'
    b.ne 4f
    cbz r13d, 2f
    LA rsi, mt_comma
    bl mt_brack
2:  mov r13d, #1
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.eq 3f
    bl dh_tool
    b 4f
3:  bl mt_func
4:  mov rsi, r12
    bl js_next
    mov r12, rax
    cbnz rax, 1b
    LA rsi, mt_close
    bl mt_brack
    POP r13
    POP r12
    mov eax, #M_ETOOLS
    POP x30
    b mt_put
mt_brack:
                                    // a bracket or a comma around the tools, which two kinds do without
    adrp t0, mt_kind
    ldr rax, [t0, :lo12:mt_kind]
    sub rax, rax, #1
    cmp rax, #(MT_TELLS-MT_SAYS)
    b.hi pb_cstr
    ret

# The tool r12 as Nemo's templates write it: the members of its function but "return", a text among them as it is,
# without escapes.  Clobbers all caller-saved registers.
mt_func:
    PUSH x30
    PUSH rbx
    PUSH r13
    LA rsi, mt_fn
    bl pb_cstr
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    cmp rax, #0
    csel rax, r12, rax, eq          // (a bare function)
    mov r13d, #0
    mov rsi, rax
    mov eax, #0
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 1f
    bl js_obj_first
1:  mov rbx, rax                    // rbx = a key
    cbz rax, 5f
    mov rsi, rbx
    LA rdi, mt_k_ret
    bl js_is_str
    b.eq 4f
    cbz r13d, 2f
    LA rsi, mt_comma
    bl pb_cstr
2:  mov r13d, #1
    LA rsi, mt_quote
    bl pb_cstr
    mov rsi, rbx
    bl pb_str
    LA rsi, mt_colon
    bl pb_cstr
    mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq 3f
    bl pb_json
    b 4f
3:  PUSH rsi
    LA rsi, mt_quote
    bl pb_cstr
    POP rsi
    bl pb_str
    LA rsi, mt_quote
    bl pb_cstr
4:  mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    bl js_obj_next
    b 1b
5:  POP r13
    POP rbx
    LA rsi, mt_efn
    POP x30
    b pb_cstr

# The message rbx, when it has calls or says what a tool gave -> ZF set: it is written, all but the mark that ends an
# answer; eax = its role.  Clobbers all caller-saved registers.
mt_turn:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.lo 9f
    bl dc_role
    cmp eax, #3
    b.eq 5f
    cmp eax, #2
    b.ne 9f
    bl dc_calls
    b.eq 9f
1:  ldrb t0w, [rax]                 // (what is no object is no call: the bound of sv_fits counts on it)
    cmp t0w, #'{'
    b.eq 2f
    mov rsi, rax
    bl js_next
    cbnz rax, 1b
9:  orr eax, eax, #1                // ZF clear
    cmp eax, #0
    POP x30
    ret
2:  PUSH r12
    PUSH r13
    mov r12, rax                    // r12 = a call, r13 = its function
    adrp t0, mt_kind
    ldr rax, [t0, :lo12:mt_kind]
    cmp eax, #MT_NINE               // beside a call the text is left out, but by some
    b.lo 21f
    cmp eax, #MT_UNSLOTH
    b.ne 22f
21: bl dc_content
22: adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.ne 3f
    mov eax, #M_CALL
    bl mt_put_open
    LA rsi, mt_open
    bl pb_cstr
3:  mov r13, r12
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    cmp rax, #0
    csel r13, rax, r13, ne
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.eq 35f
    mov eax, #M_CALL
    bl mt_put
    bl mt_name
    bl pb_content
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #8
    b.ne 34f
    mov rsi, r12
    LA rdi, mt_k_id
    bl js_get
    cbz rax, 34f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 34f
    PUSH rax
    mov eax, #M_ID
    bl mt_put
    POP rsi
    bl mt_id
34: mov eax, #M_ARGS
    bl mt_put
    bl mt_argv
    b 37f
35: LA rsi, mt_c_name               // Nemo's: the name first, whatever the order in which it was sent, as the model writes it
    bl pb_cstr
    bl mt_name
    LA rax, mt_none
    cmp rsi, #0
    csel rsi, rax, rsi, eq
    bl pb_json
    LA rsi, mt_c_args
    bl pb_cstr
    bl mt_argv
    LA rsi, mt_c_id
    bl pb_cstr
    mov rsi, r12
    LA rdi, mt_k_id
    bl js_get
    mov rsi, rax
    bl mt_id
    LA rsi, mt_c_end
    bl pb_cstr
37: mov rsi, r12
    bl js_next
    mov r12, rax
    cbz rax, 4f
    ldrb t0w, [r12]
    cmp t0w, #'{'
    b.ne 37b
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.ne 3b
    LA rsi, mt_comma
    bl pb_cstr
    b 3b
4:  adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.ne 41f
    LA rsi, mt_close
    bl pb_cstr
41: POP r13
    POP r12
    mov eax, #2
    cmp eax, eax
    POP x30
    ret
5:  mov eax, #M_RES                 // ---- what a tool gave
    bl mt_put_open
    mov rsi, rbx
    LA rdi, mt_k_tcid
    bl js_get
    PUSH rax
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #8
    b.hi 7f
    b.eq 6f
    LA rsi, mt_r_text
    bl pb_cstr
    bl dc_content
    LA rsi, mt_r_id
    bl pb_cstr
    ldr rsi, [sp]
    bl mt_id
    LA rsi, mt_c_end
    bl pb_cstr
    b 8f
6:  mov rsi, rax
    bl mt_id
    mov eax, #M_TEXT
    bl mt_put
7:  bl dc_content
8:  mov eax, #M_ERES
    bl mt_put
    POP rax
    mov eax, #3
    cmp eax, eax
    POP x30
    ret
mt_name:
                                    // -> rsi = the name of the function r13, or 0
    PUSH x30
    mov rsi, r13
    LA rdi, k_name
    bl js_get
    mov rsi, rax
    POP x30
    ret
mt_argv:
                                    // append its arguments
    PUSH x30
    mov rsi, r13
    LA rdi, k_arguments
    bl js_get
    mov rsi, rax
    POP x30
    b dh_args

# Append the id at rsi (a value, or 0; what is no string is none).  Most templates refuse one that has not nine characters.
# A client may go on with a conversation of another server: of a longer id the last nine stand there, as one of the published
# templates has it, and a shorter one as it is; the templates that take a longer one get it.  Clobbers all caller-saved registers.
mt_id:
    PUSH x30
    cbz rsi, 9f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 9f
    PUSH r12
    bl pb_guard                     // (so that r15 does not go back to the beginning in pb_str)
    mov r12, r15
    bl pb_str
    adrp t0, mt_kind
    ldr rax, [t0, :lo12:mt_kind]
    cmp eax, #MT_UNSLOTH
    b.eq 8f
    cmp eax, #MT_ANY
    b.eq 8f
    mov rsi, r15
    mov ecx, #0
1:  cmp rsi, r12
    b.ls 8f
    sub rsi, rsi, #1
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    and t0w, eax, #0xc0
    bfi rax, t0, #0, #8
    uxtb t0w, eax                   // (not the first byte of a character)
    cmp t0w, #0x80
    b.eq 1b
    add ecx, ecx, #1
    cmp ecx, #MT_ID
    b.lo 1b
    mov rdi, r12
    mov rcx, r15
    sub rcx, rcx, rsi
    REP_MOVSB
    mov r15, rdi
8:  POP r12
9:  POP x30
    ret

# In dh_force, for a named function: rbx = the end of its name in tmp, rdi = cap, and rbx of the caller on the stack.  The
# prompt goes on with the name up to its arguments, or its id, which the model writes; as in dh_force the text is in cap, too.
mt_forced:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.hs xc_forced
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.ne 1f
    LA rsi, mt_f_name
    adrp t1, mt_kind
    ldr t0, [t1, :lo12:mt_kind]
    cmp t0, #MT_SPACED
    b.ne 2f
    sub rsi, rsi, #1                // (mt_f_gap)
2:  bl dh_copy
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    mov rdx, rbx
    sub rdx, rdx, rsi
    bl js_esc
    LA rsi, mt_f_args
    bl dh_copy
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    bl jt_given
    b dh_forced
1:  strb wzr, [rbx]
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl dh_copy
    PUSH rdi                        // the end of the name
    LA rsi, mt_t_id
    adrp t0, mt_marks+M_ID*8
    ldr rbx, [t0, :lo12:mt_marks+M_ID*8]
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #8
    b.eq 2f
    LA rsi, mt_t_args
    adrp t0, mt_marks+M_ARGS*8
    ldr rbx, [t0, :lo12:mt_marks+M_ARGS*8]
2:  bl dh_copy
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    bl jt_given
    POP rcx
    cmn rbx, #1
    b.eq dh_forced                  // the mark is text
    adrp t0, cap_p
    str rdi, [t0, :lo12:cap_p]
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    mov rdx, rcx
    sub rdx, rdx, rsi
    adrp t0, n_ids
    ldr rdi, [t0, :lo12:n_ids]
    lsl rdi, rdi, #2
    adrp t1, ids
    ldr t0, [t1, :lo12:ids]
    add rdi, rdi, t0
    mov ecx, #1400                  // (DH_ROOM of zztool.s)
    bl tok_behind
    adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    add rax, rax, t0
    adrp t0, ids
    ldr rcx, [t0, :lo12:ids]
    str ebx, [rcx, rax, lsl #2]
    add rax, rax, #1
    adrp t0, n_ids
    str rax, [t0, :lo12:n_ids]
    POP rbx
    POP x30
    ret

# ---- the grammar (zzcall.s) ----

# In the forms 8 and 9 the name of a tool stands as it is, up to a mark: with a bracket in it another tool could not be told from it,
# and a blank at an end is not read.  Is that of the entry rax, which is not empty, without them?  -> ZF set: yes.  Clobbers rax, rcx, rdi.
mt_named:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.hs xc_named
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #8
    b.lo 1f
    ldr edi, [rax]
    ldr ecx, [rax, #4]
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rdi, rdi, t0
    add rdi, rdi, #40960
    ldrb t0w, [rdi]
    cmp t0w, #' '
    b.eq 2f
    add t1, rdi, rcx
    ldrb t0w, [t1, #-1]
    cmp t0w, #' '
    b.eq 2f
3:  ldrb t0w, [rdi]
    cmp t0w, #'['
    b.eq 2f
    adrp t1, hy_on                  // (in a header a blank or a mark ends it)
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 4f
    ldrb t0w, [rdi]
    cmp t0w, #' '
    b.eq 2f
    ldrb t0w, [rdi]
    cmp t0w, #'<'
    b.eq 2f
4:  add rdi, rdi, #1
    subs rcx, rcx, #1
    b.ne 3b
    b 1f
2:  orr eax, eax, #1
    cmp eax, #0
    ret
1:  cmp eax, eax
    ret

# The reader at r8 is behind the mark that opens a call.  Clobbers rax.
mt_state:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.hs xc_state
    mov t0, #18
    str t0, [r8]
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.eq 1f
    mov t0, #15
    str t0, [r8]
1:  str xzr, [r8, #TS_WS]
    str xzr, [r8, #TS_LN]
    str xzr, [r8, #TS_NLEN]
    ret

# The reader at r8 in the state rcx, one of those from JT_NAME on, takes the byte r11: as jt_one.
# Clobbers rax, rcx, rdx, rsi, rdi, r10, r11.
mt_one:
    PUSH x30
    cmp rcx, #18
    b.hs 5f
    cmp rcx, #16
    b.eq 2f
    b.hi 4f
    bl tg_tool_scan                 // ---- JT_NAME: the name of a tool goes on
    tbnz rax, #63, 1f
    str rsi, [r8, #TS_NBUF]
    ldr t0, [r8, #TS_NLEN]
    add t0, t0, #1
    str t0, [r8, #TS_NLEN]
    cmp xzr, xzr
    POP x30
    ret
1:  uxtb t0w, r11d                  // or a mark begins behind it
    cmp t0w, #'['
    b.ne 9f
    mov r11, #-1
    bl tg_tool_scan
    tbnz rax, #63, 9f
    str rax, [r8, #TS_TOOL]
    mov eax, #0                     // TS_NL: 0 any mark, 1 [ARGS] alone, 2 it is [CALL_ID]
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #8
    cset t0w, ne
    bfi rax, t0, #0, #8
11: str rax, [r8, #TS_NL]
    str xzr, [r8, #TS_LP]
    mov t0, #16
    str t0, [r8]
    cmp xzr, xzr
    POP x30
    ret
2:  ldr rdx, [r8, #TS_LP]           // ---- JT_MARK: its letters
    cbnz rdx, 3f
    LA rdx, mt_t_args+1
    ldrb t0w, [rdx]
    cmp r11d, t0w
    b.eq 3f
    ldr t0, [r8, #TS_NL]
    cbnz t0, 9f
    mov t0, #2
    str t0, [r8, #TS_NL]
    LA rdx, mt_t_id+1
3:  ldrb t0w, [rdx]
    cmp r11d, t0w
    b.ne 9f
    add rdx, rdx, #1
    str rdx, [r8, #TS_LP]
    ldrb t0w, [rdx]
    cbnz t0w, 8f
    str xzr, [r8, #TS_NLEN]
    mov t0, #17
    str t0, [r8]
    ldr t0, [r8, #TS_NL]
    cmp t0, #2
    b.eq 8f
    mov t0, #12                     // the arguments: as behind "arguments": in an object that is never closed
    str t0, [r8]
    mov t0, #1
    str t0, [r8, #TS_VPOS]
    str xzr, [r8, #TS_NL]
    bl jt_inner
    cmp xzr, xzr
    POP x30
    ret
4:  mov eax, #1                     // ---- JT_ID: nine letters or digits, then [ARGS]
    ldr t0, [r8, #TS_NLEN]
    cmp t0, #MT_ID
    b.lo 41f
    cmp r11d, #'['
    b.eq 11b
    b 9f
41: bl mt_letter
    b.lo 9f
    ldr t0, [r8, #TS_NLEN]
    add t0, t0, #1
    str t0, [r8, #TS_NLEN]
    cmp xzr, xzr
    POP x30
    ret
5:  cmp r11d, #' '                  // ---- between the calls of Nemo's array: white space
    b.eq 6f
    cmp r11d, #10
    b.eq 6f
    cmp r11d, #9
    b.eq 6f
    cmp r11d, #13
    b.eq 6f
    cmp rcx, #19
    b.eq 7f
    cmp r11d, #'['                  // JT_ARR
    b.ne 9f
51: mov t0, #11
    str t0, [r8]
52: str xzr, [r8, #TS_WS]
    cmp xzr, xzr
    POP x30
    ret
6:  ldr t0, [r8, #TS_WS]
    add t0, t0, #1
    str t0, [r8, #TS_WS]
    ldr t0, [r8, #TS_WS]
    cmp t0, #32
    b.hi 9f
    cmp xzr, xzr
    POP x30
    ret
7:  mov t0, #10                     // JT_NEXT
    str t0, [r8]
    cmp r11d, #']'
    b.eq 52b
    cmp r11d, #','                  // another one, where more than one may come
    b.ne 9f
    adrp t1, tg_par
    ldr t0, [t1, :lo12:tg_par]
    cbnz t0, 51b
9:  cmn xzr, xzr
    POP x30
    ret
8:  cmp xzr, xzr
    POP x30
    ret

# Is r11 a letter or a digit?  -> CF set: no.  Clobbers rax.
.globl mt_letter
mt_letter:
    sub eax, r11d, #48
    uxtb t0w, eax
    cmp t0w, #10
    b.lo 1f
    mov eax, r11d
    orr t0w, eax, #0x20
    bfi rax, t0, #0, #8
    sub t0w, eax, #'a'
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #26
    b.lo 1f
    cmn xzr, xzr
    ret
1:  cmp xzr, xzr
    ret

# ---- the answer ----

# In dh_find, in tool_finish: the text cap .. cap_p behind [TOOL_CALLS].  What calls stand in it are made here, one after the
# other; what is left of it is text -> rax = 0, and cap .. cap_p = that.  A call that is cut or broken is text with its mark.
# Clobbers all caller-saved registers, rbx, r12, r13, r14 and r15.
mt_find:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.lo 199f
    POP x30
    b xc_find
199:
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.ne 5f
    bl js_ws                        // ---- Nemo's array
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.ne .Lm_all
    add rsi, rsi, #1
    bl js_ws
    mov rbx, rsi                    // rbx = a call
    adrp t0, mt_made
    str xzr, [t0, :lo12:mt_made]
1:  bl mt_whole
    b.lo .Lm_from
    PUSH rax
    mov r12, rbx
    mov rsi, rbx
    LA rdi, mt_k_id
    bl js_get
    mov edx, #0
    cbz rax, 2f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 2f
    mov rsi, rax
    bl str_end
    sub rdx, rax, #2
    sub rdx, rdx, rsi
    add rsi, rsi, #1
2:  bl mt_keep
    bl dh_object
    b.lo 3f
    bl mt_emit
    adrp t1, mt_made
    ldr t0, [t1, :lo12:mt_made]
    add t0, t0, #1
    adrp t2, mt_made
    str t0, [t2, :lo12:mt_made]
    POP rbx                         // behind it
    adrp t1, dh_one
    ldr t0, [t1, :lo12:dh_one]
    cbnz t0, .Lm_none
    mov rsi, rbx
    bl js_ws
    mov rbx, rsi
    ldrb t0w, [rbx]
    cmp t0w, #','
    b.ne 4f
    add rsi, rsi, #1
    bl js_ws
    mov rbx, rsi
    b 1b
3:  POP rax
    b .Lm_from
4:  ldrb t0w, [rbx]
    cmp t0w, #']'
    b.ne .Lm_behind                 // (the end of the answer, or text)
    add rbx, rbx, #1
    b .Lm_behind

5:  adrp t0, cap_p                  // ---- NAME[CALL_ID]ID[ARGS]{...}
    ldr rdx, [t0, :lo12:cap_p]
    LA rdi, mt_t_args
    bl mem_find
    cbz rax, .Lm_all
    add rbx, rax, #6                // rbx = the arguments
    mov r13, rax                    // r13 = the end of the name
    mov edx, #0
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #8
    b.ne 6f
    adrp t0, cap
    ldr rsi, [t0, :lo12:cap]
    mov rdx, r13
    LA rdi, mt_t_id
    bl mem_find
    mov edx, #0
    cbz rax, 6f
    add rsi, rax, #9
    mov rdx, r13
    sub rdx, rdx, rsi
    mov r13, rax
6:  bl mt_keep
    adrp t0, cap                    // r12 = the name, without white space around it
    ldr r12, [t0, :lo12:cap]
61: cmp r12, r13
    b.hs .Lm_all
    ldrb t0w, [r12]
    cmp t0w, #' '
    b.hi 62f
    add r12, r12, #1
    b 61b
62: ldrb t0w, [r13, #-1]
    cmp t0w, #' '
    b.hi 63f
    sub r13, r13, #1
    b 62b
63: sub r13, r13, r12
    mov rsi, rbx
    bl js_ws
    mov rbx, rsi
    bl mt_whole
    b.lo .Lm_all
    PUSH rax
    sub rcx, rax, #1
    mov rsi, rbx
    sub rcx, rcx, rsi
    adrp t0, argj
    ldr rdi, [t0, :lo12:argj]
    REP_MOVSB
    mov r14, rdi
    bl mt_emit
    POP rbx
    adrp t1, dh_one
    ldr t0, [t1, :lo12:dh_one]
    cbnz t0, .Lm_none

.Lm_behind:
                                    // what stands behind the calls, but white space alone
    mov rax, rbx
1:  adrp t1, cap_p
    ldr t0, [t1, :lo12:cap_p]
    cmp rax, t0
    b.hs .Lm_none
    ldrb t0w, [rax]
    cmp t0w, #' '
    add rax, rax, #1
    b.ls 1b
    b .Lm_move
.Lm_none:
    adrp t0, cap
    ldr rax, [t0, :lo12:cap]
    adrp t0, cap_p
    str rax, [t0, :lo12:cap_p]
    b .Lm_done
.Lm_all:
                                    // no call at all
    adrp t0, cap
    ldr rbx, [t0, :lo12:cap]
    b .Lm_text
.Lm_from:
                                    // none from rbx on: text, with the mark; all of it, when none was before it
    adrp t1, mt_made
    ldr t0, [t1, :lo12:mt_made]
    cbz t0, .Lm_all
.Lm_text:
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbnz t0, 1f
    adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    LA rsi, mt_t_call
    bl dh_copy
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
    b .Lm_move
1:  bl hy_broken
.Lm_move:
    mov rsi, rbx
    adrp t0, cap
    ldr rdi, [t0, :lo12:cap]
    adrp t0, cap_p
    ldr rcx, [t0, :lo12:cap_p]
    sub rcx, rcx, rsi
    REP_MOVSB                       // (to where it is or to a lower address)
    adrp t0, cap_p
    str rdi, [t0, :lo12:cap_p]
.Lm_done:
    mov eax, #0
    POP x30
    ret

# Is there a whole JSON object at rbx?  -> rax = its end; CF set: no.  Clobbers rcx, rdx, rsi, rdi, r8.
mt_whole:
    PUSH x30
    ldrb t0w, [rbx]
    cmp t0w, #'{'
    b.ne 9f
    mov rsi, rbx
    bl js_skip
    mov rdi, rax
    ldrb eax, [rdi]
    PUSH rax
    strb wzr, [rdi]
    mov rsi, rbx
    bl js_valid
    POP rcx
    strb ecx, [rdi]
    cmp eax, #1
    b.ne 9f
    mov rax, rdi
    cmp xzr, xzr
    POP x30
    ret
9:  cmn xzr, xzr
    POP x30
    ret

# The id of a call, rdx bytes at rsi, as the model wrote it: it is given to the client when it has nine letters or digits and no
# call of this answer has it -> mt_idn = 1.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r11.
mt_keep:
    PUSH x30
    adrp t0, mt_idn
    str xzr, [t0, :lo12:mt_idn]
    cmp rdx, #MT_ID
    b.ne 9f
    LA rdi, mt_idb                  // "id":"NINE"
    PUSH rsi
    LA rsi, mt_f_id
    bl dh_copy
    POP rsi
    mov ecx, #MT_ID
1:  ldrb r11d, [rsi]
    bl mt_letter
    b.lo 9f
    strb r11d, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    subs ecx, ecx, #1
    b.ne 1b
    mov t0w, #'"'
    strh t0w, [rdi]
    adrp t0, tcall
    ldr rsi, [t0, :lo12:tcall]
    adrp t0, tc_p
    ldr rdx, [t0, :lo12:tc_p]
    LA rdi, mt_idb
    bl mem_find
    cbnz rax, 9f
    mov t0, #1
    adrp t1, mt_idn
    str t0, [t1, :lo12:mt_idn]
9:  POP x30
    ret

# A call: tf_emit as a routine, which it is not in tool_finish.  r12, r13 = the name and its length, argj .. r14 = the
# arguments without their last brace.  Clobbers all caller-saved registers.
mt_emit:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    b tf_emit

# In tf_emit, in the place of its call of cpy_cstr for "id":"call_, whose arguments these are: here an id has nine characters.
# -> rdi = where it goes, for mt_idnum.  Clobbers rax, rsi.
mt_idhead:
    PUSH x30
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 199f
    POP x30
    b cpy_cstr
199:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.hs 199f
    POP x30
    b cpy_cstr
199:
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.lo 199f
    POP x30
    b cpy_cstr
199:
    bl cpy_cstr
    sub rdi, rdi, #5                // (without call_)
    POP x30
    ret

# And in the place of its call of fmt_u64 behind it: the model's own, or the last nine digits of rax, to rdi, which moves on.  Clobbers rax, rcx, rdx, rsi.
mt_idnum:
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbnz t0, fmt_u64
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #7
    b.lo fmt_u64
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.hs fmt_u64
    adrp t1, mt_idn
    ldr t0, [t1, :lo12:mt_idn]
    cbnz t0, 2f
    mov ecx, #10
    add rsi, rdi, #MT_ID
1:  mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add t0w, edx, #'0'
    bfi rdx, t0, #0, #8
    sub rsi, rsi, #1
    strb edx, [rsi]
    cmp rsi, rdi
    b.hi 1b
    add rdi, rdi, #MT_ID
    ret
2:  adrp t0, mt_idn
    str xzr, [t0, :lo12:mt_idn]
    LA rsi, mt_idb+6
    mov ecx, #MT_ID
    REP_MOVSB
    ret
