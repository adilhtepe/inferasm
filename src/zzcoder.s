# The tools of Qwen3-Coder's templates (D132): its form of zztool.s has the calls of Qwen3.5's and the
# results of Granite 4.2's, but its list is no JSON,
#   <function> LF <name>NAME</name> LF <description>..</description> LF <parameters> LF
#   <parameter> LF <name>KEY</name> LF <type>..</type> LF <description>..</description> LF </parameter> LF
#   ... </parameters> LF </function>
# and what is no text stands there as Python's str() writes it: True, None, ['string', 'null'].
# The published templates differ in what else of a schema they show (dh_way):
#   0  Unsloth's: "enum" and "required" as [`a`, `b`], and every other key of a parameter
#   1  the same with - and a blank in such a key as _, and without its $
#   2  Qwen's own: every other key, of the parameters and of the function, too
#   3  the same with lists as JSON, and "# Tools" before the list
#
#   dq_list     dh_list         the tools between the two texts
#   dq_value    dh_value        an argument of an earlier call
#   dq_trim     dh_calls        the text before the calls of an earlier answer
#   dq_first    dnc_prompt      the first message behind the system text (dh_first)
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"

.section zcode,"ax",@progbits
.balign 32
.globl dq_repr, dq_list, dq_value, dq_first, dq_trim, dq_sys, dq_help
.equ DH_HEAD, 0                     # (as in zztool.s)
.equ DH_TAIL, 1

dq_t1:      .asciz "\n<function>\n<name>"
dq_t2:      .asciz "</name>"
dq_t3:      .asciz "\n<parameters>"
dq_t4:      .asciz "\n<parameter>\n<name>"
dq_t5:      .asciz "\n</parameter>"
dq_t6:      .asciz "\n</parameters>"
dq_t7:      .asciz "\n</function>"
dq_sys:     .asciz "You are Qwen, a helpful AI assistant that can interact with a computer to solve tasks."
dq_help:    .asciz "You are a helpful AI assistant that can interact with a computer to solve tasks."
dq_lt:      .asciz "\n<"
dq_lte:     .asciz "</"
dq_gt:      .asciz ">"
dq_open:    .asciz "["
dq_close:   .asciz "]"
dq_brace:   .asciz "{"
dq_ebrace:  .asciz "}"
dq_comma:   .asciz ", "
dq_colon:   .asciz ": "
dq_tick:    .asciz "`"
dq_true:    .asciz "True"
dq_false:   .asciz "False"
dq_null:    .asciz "None"
dq_type:    .asciz "type"
dq_desc:    .asciz "description"
dq_enum:    .asciz "enum"
dq_req:     .asciz "required"
dq_ret:     .asciz "return"
dq_empty:   .asciz "\n<description></description>"
dq_no1:     .asciz "type"           # the keys that are not shown again: of a parameter (0, 1),
            .asciz "description"
            .asciz "enum"
            .asciz "required"
            .byte 0
dq_no2:     .asciz "name"           # of a parameter (2, 3),
            .asciz "type"
            .asciz "description"
            .byte 0
dq_no3:     .asciz "type"           # of the parameters,
            .asciz "properties"
            .byte 0
dq_no4:     .asciz "type"           # and of the function
            .asciz "name"
            .asciz "description"
            .asciz "parameters"
            .byte 0
.balign 16

.macro DQ_TEXT name
    lea rsi, [rip+\name]
    call pb_cstr
.endm

# The message rbx is the first of a request: dh_first = the one whose turn no template of the form opens
# when a tool gave it, the first behind a system text.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
dq_first:
    cmp qword ptr [rip+dh_form], 5
    jne 9f
    call dc_role
    mov rax, rbx
    jnz 1f
    mov rsi, rbx
    call js_next
1:  mov [rip+dh_first], rax
9:  ret

# The text of an earlier answer that has calls, from r12 on, without the white space around it, and
# whether anything is left of it (dh_some).  Clobbers all caller-saved registers.
dq_trim:
    cmp qword ptr [rip+dh_form], 5
    jne 9f
    mov rdi, r12
    call dc_trim
    xor eax, eax
    cmp r15, r12
    setne al
    mov [rip+dh_some], rax
9:  ret

# The tools between the two texts.  Clobbers all caller-saved registers.
dq_list:
    push rbx
    push r12
    push r13
    push r14
    mov eax, DH_HEAD
    call dh_put
    mov r12, [rip+dh_tools]
1:  cmp byte ptr [r12], '{'         # (anything that is not an object is left out)
    jne 8f
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    mov r13, rax                    # r13 = the function
    test rax, rax
    cmovz r13, r12
    DQ_TEXT dq_t1
    mov rsi, r13
    lea rdi, [rip+k_name]
    call js_get
    call dq_str
    DQ_TEXT dq_t2
    mov rsi, r13
    call dq_about
    DQ_TEXT dq_t3
    mov rsi, r13
    lea rdi, [rip+k_parameters]
    call js_get
    xor r14d, r14d                  # r14 = its parameters, if they are an object
    test rax, rax
    jz 5f
    cmp byte ptr [rax], '{'
    jne 5f
    mov r14, rax
    mov rsi, rax
    lea rdi, [rip+k_properties]
    call js_get
    test rax, rax
    jz 4f
    cmp byte ptr [rax], '{'
    jne 4f
    mov rsi, rax
    call js_obj_first
2:  mov rbx, rax                    # rbx = the name of one
    test rax, rax
    jz 4f
    DQ_TEXT dq_t4
    mov rsi, rbx
    call pb_str
    DQ_TEXT dq_t2
    mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    call dq_param
    DQ_TEXT dq_t5
    mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    call js_obj_next
    jmp 2b
4:  mov rsi, r14
    cmp qword ptr [rip+dh_way], 2
    jae 41f
    lea rdi, [rip+dq_req]
    call dq_names
    jmp 5f
41: lea rdi, [rip+dq_no3]
    call dq_rest
5:  DQ_TEXT dq_t6
    mov rsi, r13
    cmp qword ptr [rip+dh_way], 2
    jae 6f
    lea rdi, [rip+dq_ret]
    call js_get
    test rax, rax
    jz 7f
    mov rdi, rax
    lea rsi, [rip+dq_ret]
    call dq_pair
    jmp 7f
6:  cmp byte ptr [r13], '{'         # (a function that is a text or a list has no keys)
    jne 7f
    lea rdi, [rip+dq_no4]
    call dq_rest
7:  DQ_TEXT dq_t7
8:  mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jnz 1b
    mov eax, DH_TAIL
    pop r14
    pop r13
    pop r12
    pop rbx
    jmp dh_put

# What the schema rsi of a parameter says.  Clobbers all caller-saved registers.
dq_param:
    cmp byte ptr [rsi], '{'
    jne 9f
    push rbx
    mov rbx, rsi
    lea rdi, [rip+dq_type]
    call js_get
    test rax, rax
    jz 1f
    mov rdi, rax
    lea rsi, [rip+dq_type]
    call dq_plain
1:  mov rsi, rbx
    lea rdi, [rip+dq_desc]
    call js_get
    test rax, rax
    jz 2f
    mov rsi, rbx
    call dq_about
2:  mov rsi, rbx
    lea rdi, [rip+dq_no2]
    cmp qword ptr [rip+dh_way], 2
    jae 3f
    lea rdi, [rip+dq_enum]
    call dq_names
    mov rsi, rbx
    lea rdi, [rip+dq_no1]
    call dq_rest
    mov rsi, rbx
    lea rdi, [rip+dq_req]
    pop rbx
    jmp dq_names
3:  pop rbx
    jmp dq_rest
9:  ret

# "description" of the object rsi without the white space around it; without one Unsloth's have an empty one
# (only a function comes here without).  Clobbers all caller-saved registers.
dq_about:
    lea rdi, [rip+dq_desc]
    call js_get
    test rax, rax
    jz 1f
    push r12
    push rax
    lea rsi, [rip+dq_desc]
    call dq_begin
    mov r12, r15
    pop rax
    call dq_str
    mov rdi, r12
    call dc_trim
    pop r12
    lea rsi, [rip+dq_desc]
    jmp dq_end
1:  cmp qword ptr [rip+dh_way], 2
    jae 9f
    lea rsi, [rip+dq_empty]
    jmp pb_cstr
9:  ret

# LF <NAME> and </NAME>, rsi = the name.  Clobber rax, rcx, rsi.
dq_begin:
    push rsi
    DQ_TEXT dq_lt
    pop rsi
    call pb_cstr
    lea rsi, [rip+dq_gt]
    jmp pb_cstr
dq_end:
    push rsi
    DQ_TEXT dq_lte
    pop rsi
    call pb_cstr
    lea rsi, [rip+dq_gt]
    jmp pb_cstr

# LF <NAME>VALUE</NAME>, rsi = the name, rdi = the value: dq_pair as dq_some writes it, dq_plain as str().
# Clobbers all caller-saved registers.
dq_pair:
    push rsi
    push rdi
    call dq_begin
    pop rsi
    call dq_some
    pop rsi
    jmp dq_end
dq_plain:
    push rsi
    push rdi
    call dq_begin
    pop rax
    call dq_str
    pop rsi
    jmp dq_end

# The list rdi (a key) of the object rsi, if it has elements: LF <KEY>[`a`, 1]</KEY>.  Clobbers all
# caller-saved registers.
dq_names:
    push rbx
    push r12
    mov r12, rdi
    call js_get
    mov rsi, rax
    call js_first
    test rax, rax
    jz 9f
    mov rbx, rax
    mov rsi, r12
    call dq_begin
    DQ_TEXT dq_open
1:  cmp byte ptr [rbx], '"'
    jne 2f
    DQ_TEXT dq_tick
    mov rsi, rbx
    call pb_str
    DQ_TEXT dq_tick
    jmp 3f
2:  mov rsi, rbx
    call dq_repr
3:  mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jz 4f
    DQ_TEXT dq_comma
    jmp 1b
4:  DQ_TEXT dq_close
    mov rsi, r12
    call dq_end
9:  pop r12
    pop rbx
    ret

# The members of the object rsi but those whose keys stand at rdi (texts, an empty one behind the last), each
# as LF <KEY>VALUE</KEY>.  Clobbers all caller-saved registers.
dq_rest:
    push rbx
    push r12
    mov r12, rdi
    call js_obj_first
1:  mov rbx, rax
    test rax, rax
    jz 9f
    mov rdi, r12
2:  cmp byte ptr [rdi], 0
    je 4f
    mov rsi, rbx
    call js_is_str
    je 5f
3:  inc rdi                         # the next text
    cmp byte ptr [rdi-1], 0
    jne 3b
    jmp 2b
4:  DQ_TEXT dq_lt
    mov rsi, rbx
    call dq_key
    DQ_TEXT dq_gt
    mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    call dq_some
    DQ_TEXT dq_lte
    mov rsi, rbx
    call dq_key
    DQ_TEXT dq_gt
5:  mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    call js_obj_next
    jmp 1b
9:  pop r12
    pop rbx
    ret

# The key rsi in a mark.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
dq_key:
    call pb_guard
    push r15
    call pb_str
    pop rsi
    cmp qword ptr [rip+dh_way], 1
    jne 9f
    mov rdi, rsi
1:  cmp rsi, r15
    jae 3f
    mov al, [rsi]
    inc rsi
    cmp al, '$'
    je 1b
    cmp al, '-'
    je 2f
    cmp al, ' '
    jne 21f
2:  mov al, '_'
21: mov [rdi], al
    inc rdi
    jmp 1b
3:  mov r15, rdi
9:  ret

# An argument of an earlier call, rsi: with Unsloth's an object is Python's, too.  Clobbers all caller-saved
# registers.
dq_value:
    mov rax, rsi
    cmp qword ptr [rip+dh_way], 2
    jb dq_str

# A value of the list: an object is JSON, with 3 an array, too, and the rest as str() writes it.
dq_some:
    mov rax, rsi
    cmp byte ptr [rsi], '{'
    je pb_json
    cmp byte ptr [rsi], '['
    jne dq_str
    cmp qword ptr [rip+dh_way], 3
    je pb_json

# The value rax (0: nothing) as Python's str() writes it: a text as it is.  Clobbers all caller-saved registers.
dq_str:
    mov rsi, rax
    test rax, rax
    jz 9f
    cmp byte ptr [rax], '"'
    je pb_str

# The value rsi as repr() writes it.  (Numbers stay as sent.)  The body has at most 64 levels (js_valid).
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r15.
dq_repr:
    mov al, [rsi]
    cmp al, '"'
    je dq_quoted
    cmp al, '['
    je 3f
    cmp al, '{'
    je 5f
    lea rcx, [rip+dq_true]
    cmp al, 't'
    je 1f
    lea rcx, [rip+dq_false]
    cmp al, 'f'
    je 1f
    lea rcx, [rip+dq_null]
    cmp al, 'n'
    jne pb_json
1:  mov rsi, rcx
    jmp pb_cstr
9:  ret
3:  push rbx                        # a list
    mov rbx, rsi
    DQ_TEXT dq_open
    mov rsi, rbx
    call js_first
    mov rbx, rax
    test rax, rax
    jz 42f
4:  mov rsi, rbx
    call dq_repr
    mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jz 42f
    DQ_TEXT dq_comma
    jmp 4b
42: pop rbx
    lea rsi, [rip+dq_close]
    jmp pb_cstr
5:  push rbx                        # a dict
    mov rbx, rsi
    DQ_TEXT dq_brace
    mov rsi, rbx
    call js_obj_first
    mov rbx, rax
    test rax, rax
    jz 62f
6:  mov rsi, rbx
    call dq_quoted
    DQ_TEXT dq_colon
    mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    push rax
    call dq_repr
    pop rsi
    call js_obj_next
    mov rbx, rax
    test rax, rax
    jz 62f
    DQ_TEXT dq_comma
    jmp 6b
62: pop rbx
    lea rsi, [rip+dq_ebrace]
    jmp pb_cstr

# The string rsi between the quotation marks repr() takes, with its escapes: a character that Python does not
# print is \xa0 or \u200b.  (Of those behind U+00FF only the ones a text may have are known here: blanks,
# marks of direction, separators, the private ones up to U+F8FF.)  Clobbers all caller-saved registers.
dq_quoted:
    push rbx
    push r12
    push r13
    call pb_guard
    mov rdi, r15
    call js_str
    mov rcx, rdi                    # its text is moved up: written it is at most four times as long
    sub rcx, r15
    lea rdx, [rcx+rcx*2+2]
    lea r12, [r15+rdx]              # r12 = the text there, r13 = its end
    lea r13, [r12+rcx]
    mov bl, 0x27                    # ' unless it has one, and no "
    xor eax, eax
    lea rsi, [r15+rcx]
    lea rdi, [r13]
1:  cmp rsi, r15
    jbe 2f
    dec rsi
    dec rdi
    mov dl, [rsi]
    mov [rdi], dl
    cmp dl, 0x27
    jne 11f
    or eax, 1
11: cmp dl, '"'
    jne 1b
    or eax, 2
    jmp 1b
2:  cmp eax, 1
    jne 21f
    mov bl, '"'
21: mov rdi, r15
    mov [rdi], bl
    inc rdi
3:  cmp r12, r13
    jae 9f
    movzx eax, byte ptr [r12]
    inc r12
    cmp al, bl
    je 4f
    cmp al, 0x5c
    je 4f
    cmp al, 0x20
    jb 5f
    cmp al, 0x7f
    je 6f
    ja 7f
31: mov [rdi], al
    inc rdi
    jmp 3b
4:  mov byte ptr [rdi], 0x5c
    mov [rdi+1], al
    add rdi, 2
    jmp 3b
5:  mov cl, 'n'
    cmp al, 10
    je 51f
    mov cl, 'r'
    cmp al, 13
    je 51f
    mov cl, 't'
    cmp al, 9
    jne 6f
51: mov al, cl
    jmp 4b
6:  mov byte ptr [rdi], 0x5c        # \x and two digits of eax
    mov byte ptr [rdi+1], 'x'
    add rdi, 2
    mov ecx, 2
61: call dq_hex
    jmp 3b
7:  mov edx, eax                    # a character of several bytes: its number, if it has two or three of them
    cmp al, 0xc2
    jb 31b
    lea rcx, [r12+1]
    cmp rcx, r13
    ja 31b
    movzx ecx, byte ptr [r12]
    and ecx, 0x3f
    cmp al, 0xe0
    jae 71f
    and edx, 0x1f
    shl edx, 6
    or edx, ecx
    cmp edx, 0xa0                   # U+0080 to U+00A0, U+00AD
    jbe 70f
    cmp edx, 0xad
    jne 31b
70: inc r12
    mov eax, edx
    jmp 6b
71: cmp al, 0xf0
    jae 31b
    lea rsi, [r12+2]
    cmp rsi, r13
    ja 31b
    and edx, 0x0f
    shl edx, 6
    or edx, ecx
    shl edx, 6
    movzx ecx, byte ptr [r12+1]
    and ecx, 0x3f
    or edx, ecx
    lea ecx, [rdx-0x2000]           # U+2000 to U+200F,
    cmp ecx, 0x0f
    jbe 72f
    lea ecx, [rdx-0x2028]           # U+2028 to U+202F,
    cmp ecx, 0x07
    jbe 72f
    lea ecx, [rdx-0x205f]           # U+205F to U+206F,
    cmp ecx, 0x10
    jbe 72f
    lea ecx, [rdx-0xe000]           # U+E000 to U+F8FF,
    cmp ecx, 0x18ff
    jbe 72f
    cmp edx, 0x3000                 # and the blanks that stand alone
    je 72f
    cmp edx, 0x1680
    je 72f
    cmp edx, 0xfeff
    jne 31b
72: add r12, 2
    mov byte ptr [rdi], 0x5c
    mov byte ptr [rdi+1], 'u'
    add rdi, 2
    mov eax, edx
    mov ecx, 4
    jmp 61b
9:  mov [rdi], bl
    lea r15, [rdi+1]
    pop r13
    pop r12
    pop rbx
    ret

# The lowest ecx digits of eax to rdi, which moves on, in base 16.  Clobbers rax, rcx, rdx.
dq_hex:
    push rcx
    dec ecx
    shl ecx, 2
    mov edx, eax
    shr edx, cl
    and edx, 15
    add edx, '0'
    cmp edx, '9'
    jbe 1f
    add edx, 'a'-'9'-1
1:  mov [rdi], dl
    inc rdi
    pop rcx
    dec ecx
    jnz dq_hex
    ret
