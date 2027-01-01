# AArch64.  Written by tools/a64/port.py from src/zzcoder.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The tools of Qwen3-Coder's templates (D132): its form of zztool.s has the calls of Qwen3.5's and the
# results of Granite 4.2's, but its list is no JSON,
# <function> LF <name>NAME</name> LF <description>..</description> LF <parameters> LF
# <parameter> LF <name>KEY</name> LF <type>..</type> LF <description>..</description> LF </parameter> LF
# ... </parameters> LF </function>
# and what is no text stands there as Python's str() writes it: True, None, ['string', 'null'].
# The published templates differ in what else of a schema they show (dh_way):
# 0  Unsloth's: "enum" and "required" as [`a`, `b`], and every other key of a parameter
# 1  the same with - and a blank in such a key as _, and without its $
# 2  Qwen's own: every other key, of the parameters and of the function, too
# 3  the same with lists as JSON, and "# Tools" before the list
#
# dq_list     dh_list         the tools between the two texts
# dq_value    dh_value        an argument of an earlier call
# dq_trim     dh_calls        the text before the calls of an earlier answer
# dq_first    dnc_prompt      the first message behind the system text (dh_first)
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

.section zcode,"ax",@progbits
.globl dq_repr, dq_list, dq_value, dq_first, dq_trim, dq_sys, dq_help
.equ DH_HEAD, 0                     // (as in zztool.s)
.equ DH_TAIL, 1

dq_t1:
    .asciz "\n<function>\n<name>"
dq_t2:
    .asciz "</name>"
dq_t3:
    .asciz "\n<parameters>"
dq_t4:
    .asciz "\n<parameter>\n<name>"
dq_t5:
    .asciz "\n</parameter>"
dq_t6:
    .asciz "\n</parameters>"
dq_t7:
    .asciz "\n</function>"
dq_sys:
    .asciz "You are Qwen, a helpful AI assistant that can interact with a computer to solve tasks."
dq_help:
    .asciz "You are a helpful AI assistant that can interact with a computer to solve tasks."
dq_lt:
    .asciz "\n<"
dq_lte:
    .asciz "</"
dq_gt:
    .asciz ">"
dq_open:
    .asciz "["
dq_close:
    .asciz "]"
dq_brace:
    .asciz "{"
dq_ebrace:
    .asciz "}"
dq_comma:
    .asciz ", "
dq_colon:
    .asciz ": "
dq_tick:
    .asciz "`"
dq_true:
    .asciz "True"
dq_false:
    .asciz "False"
dq_null:
    .asciz "None"
dq_type:
    .asciz "type"
dq_desc:
    .asciz "description"
dq_enum:
    .asciz "enum"
dq_req:
    .asciz "required"
dq_ret:
    .asciz "return"
dq_empty:
    .asciz "\n<description></description>"
dq_no1:
    .asciz "type"                   // the keys that are not shown again: of a parameter (0, 1),
    .asciz "description"
    .asciz "enum"
    .asciz "required"
    .byte 0
dq_no2:
    .asciz "name"                   // of a parameter (2, 3),
    .asciz "type"
    .asciz "description"
    .byte 0
dq_no3:
    .asciz "type"                   // of the parameters,
    .asciz "properties"
    .byte 0
dq_no4:
    .asciz "type"                   // and of the function
    .asciz "name"
    .asciz "description"
    .asciz "parameters"
    .byte 0


# The message rbx is the first of a request: dh_first = the one whose turn no template of the form opens
# when a tool gave it, the first behind a system text.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
.balign 4
dq_first:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #5
    b.ne 9f
    bl dc_role
    mov rax, rbx
    b.ne 1f
    mov rsi, rbx
    bl js_next
1:  adrp t0, dh_first
    str rax, [t0, :lo12:dh_first]
9:  POP x30
    ret

# The text of an earlier answer that has calls, from r12 on, without the white space around it, and
# whether anything is left of it (dh_some).  Clobbers all caller-saved registers.
dq_trim:
    PUSH x30
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #5
    b.ne 9f
    mov rdi, r12
    bl dc_trim
    mov eax, #0
    cmp r15, r12
    cset t0w, ne
    bfi rax, t0, #0, #8
    adrp t0, dh_some
    str rax, [t0, :lo12:dh_some]
9:  POP x30
    ret

# The tools between the two texts.  Clobbers all caller-saved registers.
dq_list:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov eax, #DH_HEAD
    bl dh_put
    adrp t0, dh_tools
    ldr r12, [t0, :lo12:dh_tools]
1:  ldrb t0w, [r12]                 // (anything that is not an object is left out)
    cmp t0w, #'{'
    b.ne 8f
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    mov r13, rax                    // r13 = the function
    cmp rax, #0
    csel r13, r12, r13, eq
    // DQ_TEXT dq_t1
    LA rsi, dq_t1
    bl pb_cstr
    mov rsi, r13
    LA rdi, k_name
    bl js_get
    bl dq_str
    // DQ_TEXT dq_t2
    LA rsi, dq_t2
    bl pb_cstr
    mov rsi, r13
    bl dq_about
    // DQ_TEXT dq_t3
    LA rsi, dq_t3
    bl pb_cstr
    mov rsi, r13
    LA rdi, k_parameters
    bl js_get
    mov r14d, #0                    // r14 = its parameters, if they are an object
    cbz rax, 5f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 5f
    mov r14, rax
    mov rsi, rax
    LA rdi, k_properties
    bl js_get
    cbz rax, 4f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 4f
    mov rsi, rax
    bl js_obj_first
2:  mov rbx, rax                    // rbx = the name of one
    cbz rax, 4f
    // DQ_TEXT dq_t4
    LA rsi, dq_t4
    bl pb_cstr
    mov rsi, rbx
    bl pb_str
    // DQ_TEXT dq_t2
    LA rsi, dq_t2
    bl pb_cstr
    mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    bl dq_param
    // DQ_TEXT dq_t5
    LA rsi, dq_t5
    bl pb_cstr
    mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    bl js_obj_next
    b 2b
4:  mov rsi, r14
    adrp t1, dh_way
    ldr t0, [t1, :lo12:dh_way]
    cmp t0, #2
    b.hs 41f
    LA rdi, dq_req
    bl dq_names
    b 5f
41: LA rdi, dq_no3
    bl dq_rest
5:
    // DQ_TEXT dq_t6
    LA rsi, dq_t6
    bl pb_cstr
    mov rsi, r13
    adrp t1, dh_way
    ldr t0, [t1, :lo12:dh_way]
    cmp t0, #2
    b.hs 6f
    LA rdi, dq_ret
    bl js_get
    cbz rax, 7f
    mov rdi, rax
    LA rsi, dq_ret
    bl dq_pair
    b 7f
6:  ldrb t0w, [r13]                 // (a function that is a text or a list has no keys)
    cmp t0w, #'{'
    b.ne 7f
    LA rdi, dq_no4
    bl dq_rest
7:
    // DQ_TEXT dq_t7
    LA rsi, dq_t7
    bl pb_cstr
8:  mov rsi, r12
    bl js_next
    mov r12, rax
    cbnz rax, 1b
    mov eax, #DH_TAIL
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    b dh_put

# What the schema rsi of a parameter says.  Clobbers all caller-saved registers.
dq_param:
    PUSH x30
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 9f
    PUSH rbx
    mov rbx, rsi
    LA rdi, dq_type
    bl js_get
    cbz rax, 1f
    mov rdi, rax
    LA rsi, dq_type
    bl dq_plain
1:  mov rsi, rbx
    LA rdi, dq_desc
    bl js_get
    cbz rax, 2f
    mov rsi, rbx
    bl dq_about
2:  mov rsi, rbx
    LA rdi, dq_no2
    adrp t1, dh_way
    ldr t0, [t1, :lo12:dh_way]
    cmp t0, #2
    b.hs 3f
    LA rdi, dq_enum
    bl dq_names
    mov rsi, rbx
    LA rdi, dq_no1
    bl dq_rest
    mov rsi, rbx
    LA rdi, dq_req
    POP rbx
    b .Ldq_names_in
3:  POP rbx
    b .Ldq_rest_in
9:  POP x30
    ret

# "description" of the object rsi without the white space around it; without one Unsloth's have an empty one
# (only a function comes here without).  Clobbers all caller-saved registers.
dq_about:
    PUSH x30
    LA rdi, dq_desc
    bl js_get
    cbz rax, 1f
    PUSH r12
    PUSH rax
    LA rsi, dq_desc
    bl dq_begin
    mov r12, r15
    POP rax
    bl dq_str
    mov rdi, r12
    bl dc_trim
    POP r12
    LA rsi, dq_desc
    b .Ldq_end_in
1:  adrp t1, dh_way
    ldr t0, [t1, :lo12:dh_way]
    cmp t0, #2
    b.hs 9f
    LA rsi, dq_empty
    POP x30
    b pb_cstr
9:  POP x30
    ret

# LF <NAME> and </NAME>, rsi = the name.  Clobber rax, rcx, rsi.
dq_begin:
    PUSH x30
    PUSH rsi
    // DQ_TEXT dq_lt
    LA rsi, dq_lt
    bl pb_cstr
    POP rsi
    bl pb_cstr
    LA rsi, dq_gt
    POP x30
    b pb_cstr
dq_end:
    PUSH x30
.Ldq_end_in:
    PUSH rsi
    // DQ_TEXT dq_lte
    LA rsi, dq_lte
    bl pb_cstr
    POP rsi
    bl pb_cstr
    LA rsi, dq_gt
    POP x30
    b pb_cstr

# LF <NAME>VALUE</NAME>, rsi = the name, rdi = the value: dq_pair as dq_some writes it, dq_plain as str().
# Clobbers all caller-saved registers.
dq_pair:
    PUSH x30
    PUSH rsi
    PUSH rdi
    bl dq_begin
    POP rsi
    bl dq_some
    POP rsi
    b .Ldq_end_in
dq_plain:
    PUSH x30
    PUSH rsi
    PUSH rdi
    bl dq_begin
    POP rax
    bl dq_str
    POP rsi
    b .Ldq_end_in

# The list rdi (a key) of the object rsi, if it has elements: LF <KEY>[`a`, 1]</KEY>.  Clobbers all
# caller-saved registers.
dq_names:
    PUSH x30
.Ldq_names_in:
    PUSH rbx
    PUSH r12
    mov r12, rdi
    bl js_get
    mov rsi, rax
    bl js_first
    cbz rax, 9f
    mov rbx, rax
    mov rsi, r12
    bl dq_begin
    // DQ_TEXT dq_open
    LA rsi, dq_open
    bl pb_cstr
1:  ldrb t0w, [rbx]
    cmp t0w, #'"'
    b.ne 2f
    // DQ_TEXT dq_tick
    LA rsi, dq_tick
    bl pb_cstr
    mov rsi, rbx
    bl pb_str
    // DQ_TEXT dq_tick
    LA rsi, dq_tick
    bl pb_cstr
    b 3f
2:  mov rsi, rbx
    bl dq_repr
3:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbz rax, 4f
    // DQ_TEXT dq_comma
    LA rsi, dq_comma
    bl pb_cstr
    b 1b
4:
    // DQ_TEXT dq_close
    LA rsi, dq_close
    bl pb_cstr
    mov rsi, r12
    bl dq_end
9:  POP r12
    POP rbx
    POP x30
    ret

# The members of the object rsi but those whose keys stand at rdi (texts, an empty one behind the last), each
# as LF <KEY>VALUE</KEY>.  Clobbers all caller-saved registers.
dq_rest:
    PUSH x30
.Ldq_rest_in:
    PUSH rbx
    PUSH r12
    mov r12, rdi
    bl js_obj_first
1:  mov rbx, rax
    cbz rax, 9f
    mov rdi, r12
2:  ldrb t0w, [rdi]
    cbz t0w, 4f
    mov rsi, rbx
    bl js_is_str
    b.eq 5f
3:  add rdi, rdi, #1                // the next text
    ldrb t0w, [rdi, #-1]
    cbnz t0w, 3b
    b 2b
4:
    // DQ_TEXT dq_lt
    LA rsi, dq_lt
    bl pb_cstr
    mov rsi, rbx
    bl dq_key
    // DQ_TEXT dq_gt
    LA rsi, dq_gt
    bl pb_cstr
    mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    bl dq_some
    // DQ_TEXT dq_lte
    LA rsi, dq_lte
    bl pb_cstr
    mov rsi, rbx
    bl dq_key
    // DQ_TEXT dq_gt
    LA rsi, dq_gt
    bl pb_cstr
5:  mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    bl js_obj_next
    b 1b
9:  POP r12
    POP rbx
    POP x30
    ret

# The key rsi in a mark.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
dq_key:
    PUSH x30
    bl pb_guard
    PUSH r15
    bl pb_str
    POP rsi
    adrp t1, dh_way
    ldr t0, [t1, :lo12:dh_way]
    cmp t0, #1
    b.ne 9f
    mov rdi, rsi
1:  cmp rsi, r15
    b.hs 3f
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    add rsi, rsi, #1
    uxtb t0w, eax
    cmp t0w, #'$'
    b.eq 1b
    uxtb t0w, eax
    cmp t0w, #'-'
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #' '
    b.ne 21f
2:  mov t0w, #'_'
    bfi rax, t0, #0, #8
21: strb eax, [rdi]
    add rdi, rdi, #1
    b 1b
3:  mov r15, rdi
9:  POP x30
    ret

# An argument of an earlier call, rsi: with Unsloth's an object is Python's, too.  Clobbers all caller-saved
# registers.
dq_value:
    mov rax, rsi
    adrp t1, dh_way
    ldr t0, [t1, :lo12:dh_way]
    cmp t0, #2
    b.lo dq_str

# A value of the list: an object is JSON, with 3 an array, too, and the rest as str() writes it.
dq_some:
    mov rax, rsi
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.eq pb_json
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.ne dq_str
    adrp t1, dh_way
    ldr t0, [t1, :lo12:dh_way]
    cmp t0, #3
    b.eq pb_json

# The value rax (0: nothing) as Python's str() writes it: a text as it is.  Clobbers all caller-saved registers.
dq_str:
    mov rsi, rax
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.eq pb_str

# The value rsi as repr() writes it.  (Numbers stay as sent.)  The body has at most 64 levels (js_valid).
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r15.
dq_repr:
    PUSH x30
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq .Ldq_quoted_in
    uxtb t0w, eax
    cmp t0w, #'['
    b.eq 3f
    uxtb t0w, eax
    cmp t0w, #'{'
    b.eq 5f
    LA rcx, dq_true
    uxtb t0w, eax
    cmp t0w, #'t'
    b.eq 1f
    LA rcx, dq_false
    uxtb t0w, eax
    cmp t0w, #'f'
    b.eq 1f
    LA rcx, dq_null
    uxtb t0w, eax
    cmp t0w, #'n'
    b.eq 199f
    POP x30
    b pb_json
199:
1:  mov rsi, rcx
    POP x30
    b pb_cstr
9:  ret
3:  PUSH rbx                        // a list
    mov rbx, rsi
    // DQ_TEXT dq_open
    LA rsi, dq_open
    bl pb_cstr
    mov rsi, rbx
    bl js_first
    mov rbx, rax
    cbz rax, 42f
4:  mov rsi, rbx
    bl dq_repr
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbz rax, 42f
    // DQ_TEXT dq_comma
    LA rsi, dq_comma
    bl pb_cstr
    b 4b
42: POP rbx
    LA rsi, dq_close
    POP x30
    b pb_cstr
5:  PUSH rbx                        // a dict
    mov rbx, rsi
    // DQ_TEXT dq_brace
    LA rsi, dq_brace
    bl pb_cstr
    mov rsi, rbx
    bl js_obj_first
    mov rbx, rax
    cbz rax, 62f
6:  mov rsi, rbx
    bl dq_quoted
    // DQ_TEXT dq_colon
    LA rsi, dq_colon
    bl pb_cstr
    mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    PUSH rax
    bl dq_repr
    POP rsi
    bl js_obj_next
    mov rbx, rax
    cbz rax, 62f
    // DQ_TEXT dq_comma
    LA rsi, dq_comma
    bl pb_cstr
    b 6b
62: POP rbx
    LA rsi, dq_ebrace
    POP x30
    b pb_cstr

# The string rsi between the quotation marks repr() takes, with its escapes: a character that Python does not
# print is \xa0 or \u200b.  (Of those behind U+00FF only the ones a text may have are known here: blanks,
# marks of direction, separators, the private ones up to U+F8FF.)  Clobbers all caller-saved registers.
dq_quoted:
    PUSH x30
.Ldq_quoted_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    bl pb_guard
    mov rdi, r15
    bl js_str
    mov rcx, rdi                    // its text is moved up: written it is at most four times as long
    sub rcx, rcx, r15
    add rdx, rcx, rcx, lsl #1
    add rdx, rdx, #2
    add r12, r15, rdx               // r12 = the text there, r13 = its end
    add r13, r12, rcx
    mov ebx, #0x27                  // ' unless it has one, and no "
    mov eax, #0
    add rsi, r15, rcx
    mov rdi, r13
1:  cmp rsi, r15
    b.ls 2f
    sub rsi, rsi, #1
    sub rdi, rdi, #1
    ldrb t0w, [rsi]
    bfi rdx, t0, #0, #8
    strb edx, [rdi]
    uxtb t0w, edx
    cmp t0w, #0x27
    b.ne 11f
    orr eax, eax, #1
11: uxtb t0w, edx
    cmp t0w, #'"'
    b.ne 1b
    orr eax, eax, #2
    b 1b
2:  cmp eax, #1
    b.ne 21f
    mov ebx, #'"'
21: mov rdi, r15
    strb ebx, [rdi]
    add rdi, rdi, #1
3:  cmp r12, r13
    b.hs 9f
    ldrb eax, [r12]
    add r12, r12, #1
    cmp eax, ebx
    b.eq 4f
    cmp eax, #0x5c
    b.eq 4f
    cmp eax, #0x20
    b.lo 5f
    cmp eax, #0x7f
    b.eq 6f
    b.hi 7f
31: strb eax, [rdi]
    add rdi, rdi, #1
    b 3b
4:  mov t0w, #0x5c
    strb t0w, [rdi]
    strb eax, [rdi, #1]
    add rdi, rdi, #2
    b 3b
5:  mov t0w, #'n'
    bfi rcx, t0, #0, #8
    cmp eax, #10
    b.eq 51f
    mov t0w, #'r'
    bfi rcx, t0, #0, #8
    cmp eax, #13
    b.eq 51f
    mov t0w, #'t'
    bfi rcx, t0, #0, #8
    cmp eax, #9
    b.ne 6f
51: bfi rax, rcx, #0, #8
    b 4b
6:  mov t0w, #0x5c                  // \x and two digits of eax
    strb t0w, [rdi]
    mov t0w, #'x'
    strb t0w, [rdi, #1]
    add rdi, rdi, #2
    mov ecx, #2
61: bl dq_hex
    b 3b
7:  mov edx, eax                    // a character of several bytes: its number, if it has two or three of them
    cmp eax, #0xc2
    b.lo 31b
    add rcx, r12, #1
    cmp rcx, r13
    b.hi 31b
    ldrb ecx, [r12]
    and ecx, ecx, #0x3f
    cmp eax, #0xe0
    b.hs 71f
    and edx, edx, #0x1f
    lsl edx, edx, #6
    orr edx, edx, ecx
    cmp edx, #0xa0                  // U+0080 to U+00A0, U+00AD
    b.ls 70f
    cmp edx, #0xad
    b.ne 31b
70: add r12, r12, #1
    mov eax, edx
    b 6b
71: cmp eax, #0xf0
    b.hs 31b
    add rsi, r12, #2
    cmp rsi, r13
    b.hi 31b
    and edx, edx, #0x0f
    lsl edx, edx, #6
    orr edx, edx, ecx
    lsl edx, edx, #6
    ldrb ecx, [r12, #1]
    and ecx, ecx, #0x3f
    orr edx, edx, ecx
    sub ecx, edx, #8192             // U+2000 to U+200F,
    cmp ecx, #0x0f
    b.ls 72f
    sub ecx, edx, #8192             // U+2028 to U+202F,
    sub ecx, ecx, #40
    cmp ecx, #0x07
    b.ls 72f
    sub ecx, edx, #8192             // U+205F to U+206F,
    sub ecx, ecx, #95
    cmp ecx, #0x10
    b.ls 72f
    sub ecx, edx, #57344            // U+E000 to U+F8FF,
    mov t0w, #0x18ff
    cmp ecx, t0w
    b.ls 72f
    cmp edx, #12288                 // and the blanks that stand alone
    b.eq 72f
    mov t0w, #0x1680
    cmp edx, t0w
    b.eq 72f
    mov t0w, #0xfeff
    cmp edx, t0w
    b.ne 31b
72: add r12, r12, #2
    mov t0w, #0x5c
    strb t0w, [rdi]
    mov t0w, #'u'
    strb t0w, [rdi, #1]
    add rdi, rdi, #2
    mov eax, edx
    mov ecx, #4
    b 61b
9:  strb ebx, [rdi]
    add r15, rdi, #1
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The lowest ecx digits of eax to rdi, which moves on, in base 16.  Clobbers rax, rcx, rdx.
dq_hex:
    PUSH rcx
    sub ecx, ecx, #1
    lsl ecx, ecx, #2
    mov edx, eax
    lsr edx, edx, ecx
    and edx, edx, #15
    add edx, edx, #'0'
    cmp edx, #'9'
    b.ls 1f
    add edx, edx, #('a'-'9'-1)
1:  strb edx, [rdi]
    add rdi, rdi, #1
    POP rcx
    subs ecx, ecx, #1
    b.ne dq_hex
    ret
