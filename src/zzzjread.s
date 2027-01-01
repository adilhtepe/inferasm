# The reader of chat templates (D154): the template a file has -> the nodes that zzzjwalk.s walks.
#
# The language is that of jinja2 as transformers and llama.cpp set it: trim_blocks and lstrip_blocks on, the
# statements break and continue, and `generation`, which marks the answers for training and has no effect.  What the published
# templates do not use is refused here, with the line, and not in the middle of a request: include, import, extends, block,
# call, raw, with, the operators / and **, and every filter, test and method that is not in the tables below.
#
#   jr_read     the text of a template -> its statements
#   jr_id       a name -> its one record, by which the walker compares names
#   jr_find     the same, but 0 for a name the template does not have
#
# A routine jr_* that reads a part of the language finds its first token in jt_*, returns the node in rax with the token behind
# the part in jt_*, and keeps rbx, rbp and r12 to r15.  An error leaves all of them at once (jr_fail).
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"
.include "zzzjinja.inc"

.equ T_EOF, 0
.equ T_DATA, 1                      # text outside of tags: jt_p, jt_n
.equ T_VB, 2                        # {{ }} {% %}
.equ T_VE, 3
.equ T_BB, 4
.equ T_BE, 5
.equ T_NAME, 6                      # jt_p, jt_n
.equ T_INT, 7                       # jt_v
.equ T_NUM, 8                       # jt_p, jt_n
.equ T_STR, 9                       # jt_v, jt_n
.equ T_OP, 10                       # jt_n: its one or two letters

.equ JR_DEEP, 200                   # brackets and blocks inside one another

.equ OP_EQ, 0x3d3d
.equ OP_NE, 0x3d21
.equ OP_LE, 0x3d3c
.equ OP_GE, 0x3d3e
.equ OP_FDIV, 0x2f2f
.equ OP_POW, 0x2a2a

.section zvars,"aw",@nobits
.balign 64
jr_st:                              # what the reader is at; saved and brought back to look one token ahead
jr_p:       .skip 8                 # the next byte
jr_mode:    .skip 8                 # 0 text, 1 in {{ }}, 2 in {% %}; 3 and 4: such a tag begins with the next token
jr_bal:     .skip 8                 # open brackets
jr_nl:      .skip 8                 # 1: the text begins behind a line feed
jr_h:       .skip 8                 # where the next string is decoded to
jt_k:       .skip 8                 # the token
jt_p:       .skip 8
jt_n:       .skip 8
jt_v:       .skip 8
.equ JR_ST, 9
.equ JR_KEEP, 32*N_SIZE              # nodes that stay for the names jj_begin asks for when jr_read has returned
.equ JR_IDS, 4096                   # (a power of two)
jr_b:       .skip 8                 # the template,
jr_e:       .skip 8                 # its end
jr_free:    .skip 8                 # the next node
jr_nend:    .skip 8
jr_sp:      .skip 8
jr_deep:    .skip 8
jr_loops:   .skip 8                 # open for-blocks
jr_em:      .skip 8                 # the error: its text,
jr_el:      .skip 8                 # and the line
jr_ids:     .skip JR_IDS*8          # the names, by their letters

.section zcode,"ax",@progbits
.balign 32
.globl jr_line, jr_read, jr_id, jr_find, jr_em, jr_el

.macro WD name, text=
jw_\name:   .asciz "\text"
.endm
    WD if, "if"
    WD else, "else"
    WD elif, "elif"
    WD endif, "endif"
    WD for, "for"
    WD in, "in"
    WD recursive, "recursive"
    WD endfor, "endfor"
    WD set, "set"
    WD endset, "endset"
    WD macro, "macro"
    WD endmacro, "endmacro"
    WD filter, "filter"
    WD endfilter, "endfilter"
    WD break, "break"
    WD continue, "continue"
    WD gen, "generation"
    WD endgen, "endgeneration"
    WD or, "or"
    WD and, "and"
    WD not, "not"
    WD is, "is"
    WD true, "true"
    WD True, "True"
    WD false, "false"
    WD False, "False"
    WD none, "none"
    WD None, "None"

.macro NM name                      # is the token this name? -> the flag Z
    lea rsi, [rip+jw_\name]
    call jr_nm
.endm
.macro OP code                      # is it this operator? -> the flag Z
    mov edi, \code
    call jr_op
.endm
.macro WANT code                    # it has to be this operator; the token behind it
    mov edi, \code
    call jr_want
.endm
.macro NODE kind
    mov edi, \kind
    call jr_node
.endm
.macro BAD what
    lea rsi, [rip+je_\what]
    jmp jr_fail
.endm

.macro ER name, text
je_\name:   .asciz "\text"
.endm
    ER comment, "a comment that is not closed"
    ER tag, "a tag that is not closed"
    ER char, "a character that is not part of the language"
    ER string, "a string that is not closed"
    ER utf8, "bytes that are not UTF-8"
    ER esc, "a backslash in front of a character that has no such form"
    ER deep, "too many brackets or blocks inside one another"
    ER big, "more parts than the reader has room for"
    ER expr, "an expression is missing"
    ER op, "another sign was expected here"
    ER end, "a tag has to end here"
    ER name, "a name was expected here"
    ER twice, "a parameter that is there twice"
    ER stmt, "a statement that this program does not know"
    ER block, "a block that is not closed, or closed by another word"
    ER filt, "a filter that this program does not know"
    ER test, "a test that this program does not know"
    ER meth, "a method that this program does not know"
    ER args, "arguments that this filter, test or method does not take"
    ER star, "arguments with a star"
    ER pow, "the operator ** or /"
    ER rec, "a recursive loop"
    ER loop, "break or continue outside of a loop"

# The filters, methods and tests: the name, its number, the fewest and the most arguments, the names arguments may have.
.macro RO name, id, lo=0, hi=0, kw=
    .asciz "\name"
    .byte \id, \lo, \hi
    .asciz "\kw"
.endm
jr_filts:
    RO "tojson", F_TOJSON, 0, 2, "ensure_ascii,indent,separators,sort_keys,"
    RO "length", F_LENGTH
    RO "count", F_LENGTH
    RO "trim", F_TRIM, 0, 1
    RO "string", F_STRING
    RO "safe", F_STRING
    RO "join", F_JOIN, 0, 2, "d,attribute,"
    RO "default", F_DEFAULT, 0, 2, "default_value,boolean,"
    RO "d", F_DEFAULT, 0, 2, "default_value,boolean,"
    RO "list", F_LIST
    RO "items", F_ITEMS
    RO "replace", F_REPLACE, 2, 3
    RO "selectattr", F_SELATTR, 1, 3
    RO "rejectattr", F_REJATTR, 1, 3
    RO "select", F_SELECT, 0, 2
    RO "reject", F_REJECT, 0, 2
    RO "map", F_MAP, 0, 4, "attribute,default,"
    RO "lower", F_LOWER
    RO "upper", F_UPPER
    RO "last", F_LAST
    RO "first", F_FIRST
    RO "int", F_INT, 0, 1, "default,"
    RO "sort", F_SORT, 0, 0, "reverse,attribute,"
    RO "unique", F_UNIQUE
    RO "min", F_MIN
    RO "max", F_MAX
    RO "capitalize", F_CAPITAL
    RO "reverse", F_REVERSE
    RO "title", F_TITLE
    RO "abs", F_ABS
    .byte 0
jr_meths:
    RO "strip", M_STRIP, 0, 1
    RO "lstrip", M_LSTRIP, 0, 1
    RO "rstrip", M_RSTRIP, 0, 1
    RO "startswith", M_STARTS, 1, 1
    RO "endswith", M_ENDS, 1, 1
    RO "split", M_SPLIT, 0, 2
    RO "replace", M_REPLACE, 2, 3
    RO "items", M_ITEMS
    RO "keys", M_KEYS
    RO "values", M_VALUES
    RO "get", M_GET, 1, 2
    RO "capitalize", M_CAPITAL
    RO "upper", M_UPPER
    RO "lower", M_LOWER
    RO "index", M_INDEX, 1, 1
    RO "count", M_COUNT, 1, 1
    RO "title", M_TITLE
    RO "splitlines", M_LINES
    RO "join", M_JOIN, 1, 1
    .irp n, append, extend, insert, remove, clear, pop, popitem, setdefault, update, sort, reverse
    RO "\n", M_NONE, 0, 9           # what changes a value: refused when it is called, as jinja2's sandbox does
    .endr
    .byte 0
jr_tests:
    RO "defined", X_DEF
    RO "undefined", X_UNDEF
    RO "none", X_NONE
    RO "string", X_STRING
    RO "mapping", X_MAPPING
    RO "iterable", X_ITER
    RO "sequence", X_SEQ
    RO "number", X_NUMBER
    RO "integer", X_INTEGER
    RO "float", X_FLOAT
    RO "boolean", X_BOOL
    RO "true", X_TRUE
    RO "false", X_FALSE
    RO "callable", X_CALLABLE
    RO "equalto", X_EQ, 1, 1
    RO "eq", X_EQ, 1, 1
    RO "==", X_EQ, 1, 1
    RO "sameas", X_SAME, 1, 1
    RO "ne", X_NE, 1, 1
    RO "!=", X_NE, 1, 1
    RO "in", X_IN, 1, 1
    RO "odd", X_ODD
    RO "even", X_EVEN
    RO "lt", X_LT, 1, 1
    RO "lessthan", X_LT, 1, 1
    RO "<", X_LT, 1, 1
    RO "gt", X_GT, 1, 1
    RO "greaterthan", X_GT, 1, 1
    RO ">", X_GT, 1, 1
    RO "le", X_LE, 1, 1
    RO "<=", X_LE, 1, 1
    RO "ge", X_GE, 1, 1
    RO ">=", X_GE, 1, 1
    .byte 0
.globl jr_filts, jr_tests, jr_row
.balign 16

# rdi = the text of a template, rsi = its length -> rax = its statements (0 when it has none) and the flag C clear; or C set, with
# jr_em and jr_el what is wrong and in which line.  Keeps rbx, rbp, r12 to r15; clobbers the rest.  The memory of the nodes stays.
jr_read:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    imul rdi, r13, N_SIZE+5         # the text, the strings and numbers decoded, and at most a node for each byte of the text
    add rdi, 0x10000
    mov rbx, rdi
    call alloc
    lea rbx, [rbx+rax-JR_KEEP]
    mov [rip+jr_nend], rbx
    mov [rip+jr_b], rax
    mov rdi, rax
    mov rsi, r12                    # every line end becomes a line feed
    lea rcx, [r12+r13]
1:  cmp rsi, rcx
    jae 4f
    mov al, [rsi]
    inc rsi
    cmp al, 13
    jne 3f
    mov al, 10
    cmp rsi, rcx
    jae 3f
    cmp byte ptr [rsi], 10
    jne 3f
    inc rsi
3:  mov [rdi], al
    inc rdi
    jmp 1b
4:  cmp rdi, [rip+jr_b]             # and the last one goes
    je 5f
    cmp byte ptr [rdi-1], 10
    jne 5f
    dec rdi
    mov byte ptr [rdi], 0
5:  mov [rip+jr_e], rdi
    lea rax, [rdi+32]
    mov [rip+jr_h], rax
    lea rax, [rax+r13*4+127]
    and rax, -64
    mov [rip+jr_free], rax
    lea rdi, [rip+jr_ids]
    xor eax, eax
    mov ecx, JR_IDS
    rep stosq
    mov rax, [rip+jr_b]
    mov [rip+jr_p], rax
    mov [rip+jt_p], rax
    xor eax, eax
    mov [rip+jr_mode], rax
    mov [rip+jr_bal], rax
    mov [rip+jr_deep], rax
    mov [rip+jr_loops], rax
    mov [rip+jr_em], rax
    mov qword ptr [rip+jr_nl], 1
    mov [rip+jr_sp], rsp
    mov rsi, [rip+jr_b]             # it has to be UTF-8: the walker looks at whole characters
51: cmp rsi, [rip+jr_e]
    jae 53f
    call jj_point
    cmp eax, 0x80
    jb 52f
    cmp edx, 1
    jne 52f
    mov [rip+jt_p], rsi
    BAD utf8
52: add rsi, rdx
    jmp 51b
53: call jr_next
    call jr_body
    cmp dword ptr [rip+jt_k], T_EOF
    je 6f
    BAD block
6:  add qword ptr [rip+jr_nend], JR_KEEP
    clc
jr_leave:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# rsi = what is wrong at the token at hand: leaves jr_read.
jr_fail:
    mov rsp, [rip+jr_sp]
    mov [rip+jr_em], rsi
    mov rdi, [rip+jt_p]
    sub rdi, [rip+jr_b]
    call jr_line
    mov [rip+jr_el], rax
    xor eax, eax
    stc
    jmp jr_leave

# The line of the byte rdi of the template -> rax, the first is 1.  Clobbers rsi, rdi.
jr_line:
    mov rsi, [rip+jr_b]
    add rdi, rsi
    mov eax, 1
1:  cmp rsi, rdi
    jae 3f
    cmp byte ptr [rsi], 10
    jne 2f
    inc rax
2:  inc rsi
    jmp 1b
3:  ret

# The byte al is white space? -> the flag Z.  Keeps every register.
jr_ws:
    cmp al, ' '
    je 1f
    cmp al, 9
    jb 1f
    cmp al, 13
    ja 1f
    cmp al, al
1:  ret

# Is the character at rdi, or that before r10, which is behind rsi, white space as Python has it? -> the flag Z, and rdi behind
# it, r10 at it.  Clobbers rax.
jr_wson:
    push rsi
    push rcx
    push rdx
    mov rsi, rdi
    call jj_point
    call jj_space
    jne 1f
    lea rdi, [rdi+rdx]
1:  pop rdx
    pop rcx
    pop rsi
    ret
jr_wsback:
    push rsi
    push rcx
    push rdx
    push r10
1:  dec r10
    cmp r10, rsi
    je 2f
    mov al, [r10]
    and al, 0xc0
    cmp al, 0x80
    je 1b
2:  mov rsi, r10
    call jj_point
    call jj_space
    pop rcx
    je 3f
    mov r10, rcx
3:  pop rdx
    pop rcx
    pop rsi
    ret

# The next token into jt_*.
jr_next:
    push rbx
    mov rsi, [rip+jr_p]
    mov r9, [rip+jr_e]
    mov rbx, [rip+jr_mode]
    cmp rbx, 3
    jb 1f
    sub rbx, 2                      # the text before this tag was a token of its own
    mov [rip+jr_mode], rbx
    jmp .Ln_tag
1:  test rbx, rbx
    jnz .Ln_code

.Ln_data:
    mov [rip+jt_p], rsi
    mov eax, T_EOF
    cmp rsi, r9
    jae .Ln_have
    mov rdi, rsi
1:  cmp rdi, r9
    jae 9f
    cmp byte ptr [rdi], '{'
    jne 2f
    mov al, [rdi+1]
    cmp al, '%'
    je 3f
    cmp al, '{'
    je 3f
    cmp al, '#'
    je 3f
2:  inc rdi
    jmp 1b
9:  mov rcx, r9                     # text up to the end
    mov [rip+jr_p], r9
    jmp .Ln_text
3:  mov bl, al                      # a tag at rdi; rcx = where the text before it ends, r8 = what is in it
    mov rcx, rdi
    lea r8, [rdi+2]
    mov al, [r8]
    cmp al, '+'
    jne 4f
    inc r8
    jmp .Ln_cut
4:  cmp al, '-'
    jne 6f
    inc r8
    mov r10, rcx                    # "-": without the white space before it
5:  cmp r10, rsi
    jbe 55f
    call jr_wsback
    je 5b
55: mov rcx, r10
    jmp .Ln_cut
6:  cmp bl, '{'
    je .Ln_cut
    mov r10, rcx                    # lstrip_blocks: without the blanks before it on its line
7:  cmp r10, rsi
    jbe 8f
    cmp byte ptr [r10-1], 10
    je 85f
    call jr_wsback
    je 7b
    jmp .Ln_cut
8:  cmp qword ptr [rip+jr_nl], 0
    je .Ln_cut
85: mov rcx, r10
.Ln_cut:
    cmp bl, '#'
    je .Ln_comment
    xor eax, eax
    cmp bl, '%'
    sete al
    inc rax                         # 1 {{, 2 {%
    mov rbx, rax
    mov [rip+jr_p], r8
    cmp rcx, rsi
    ja 1f
    mov [rip+jr_mode], rbx
    mov rsi, r8
    jmp .Ln_tag
1:  lea rax, [rbx+2]
    mov [rip+jr_mode], rax
.Ln_text:                           # the text jt_p .. rcx
    sub rcx, [rip+jt_p]
    mov [rip+jt_n], rcx
    mov qword ptr [rip+jt_k], T_DATA
    pop rbx
    ret
.Ln_tag:
    mov [rip+jt_p], rsi
    lea eax, [rbx+rbx]              # T_VB, T_BB
    jmp .Ln_have

.Ln_comment:
    mov r10, r8
1:  lea rax, [r10+1]
    cmp rax, r9
    jb 2f
    mov [rip+jt_p], rdi
    BAD comment
2:  cmp word ptr [r10], 0x7d23      # #}
    je 3f
    inc r10
    jmp 1b
3:  lea rdi, [r10+2]
    cmp r10, r8
    jbe 4f
    cmp byte ptr [r10-1], '+'
    je 6f
    cmp byte ptr [r10-1], '-'
    je 5f
4:  cmp byte ptr [rdi], 10          # trim_blocks
    jne 6f
    inc rdi
    jmp 6f
5:  cmp rdi, r9
    jae 6f
    call jr_wson
    je 5b
6:  xor eax, eax
    cmp byte ptr [rdi-1], 10
    sete al
    mov [rip+jr_nl], rax
    mov [rip+jr_p], rdi
    cmp rcx, rsi
    ja .Ln_text
    mov rsi, rdi
    jmp .Ln_data

.Ln_code:                           # rbx = 1 or 2
    cmp qword ptr [rip+jr_bal], 0
    jne 5f
    mov ecx, [rsi]                  # the end of the tag? (the text has zeros behind it)
    mov edx, ecx
    and edx, 0xffff
    and ecx, 0xffffff
    cmp rbx, 1
    jne 1f
    lea rdi, [rsi+2]
    cmp edx, 0x7d7d                 # }}
    je .Ln_end
    inc rdi
    cmp ecx, 0x7d7d2d               # -}}
    je 3f
    jmp 5f
1:  lea rdi, [rsi+2]
    cmp edx, 0x7d25                 # %}
    jne 2f
    cmp byte ptr [rdi], 10
    jne .Ln_end
    inc rdi
    jmp .Ln_end
2:  inc rdi
    cmp ecx, 0x7d252b               # +%}
    je .Ln_end
    cmp ecx, 0x7d252d               # -%}
    jne 5f
3:  cmp rdi, r9
    jae .Ln_end
    call jr_wson
    je 3b
    jmp .Ln_end
5:  mov [rip+jt_p], rsi
    cmp rsi, r9
    jb 6f
    BAD tag
6:  mov al, [rsi]
    call jr_ws
    jne 7f
    inc rsi
    jmp .Ln_code
7:  cmp al, '"'
    je .Ln_str
    cmp al, 0x27
    je .Ln_str
    cmp al, '_'
    je .Ln_name
    lea ecx, [rax-'0']
    cmp cl, 9
    jbe .Ln_num
    mov ecx, eax
    or ecx, 0x20
    sub ecx, 'a'
    cmp cl, 25
    jbe .Ln_name
    jmp .Ln_op

.Ln_end:
    mov [rip+jt_p], rsi
    xor eax, eax
    mov [rip+jr_mode], rax
    cmp byte ptr [rdi-1], 10
    sete al
    mov [rip+jr_nl], rax
    mov rsi, rdi
    lea eax, [rbx+rbx+1]            # T_VE, T_BE
.Ln_have:                           # eax = the token, rsi = behind it
    mov [rip+jt_k], rax
    mov [rip+jr_p], rsi
    pop rbx
    ret

.Ln_name:
    inc rsi
    mov al, [rsi]
    cmp al, '_'
    je .Ln_name
    lea ecx, [rax-'0']
    cmp cl, 9
    jbe .Ln_name
    mov ecx, eax
    or ecx, 0x20
    sub ecx, 'a'
    cmp cl, 25
    jbe .Ln_name
    mov rax, rsi
    sub rax, [rip+jt_p]
    mov [rip+jt_n], rax
    mov eax, T_NAME
    jmp .Ln_have

.Ln_num:
    xor edx, edx
    xor r8d, r8d                    # its digits
1:  movzx eax, byte ptr [rsi]
    cmp al, '_'
    je 2f
    sub eax, '0'
    cmp eax, 9
    ja 3f
    lea rdx, [rdx+rdx*4]
    lea rdx, [rax+rdx*2]
    inc r8
2:  inc rsi
    jmp 1b
3:  mov rdi, [rip+jt_p]
    xor ecx, ecx                    # 1: not a whole number
    cmp byte ptr [rsi], '.'
    jne 5f
    cmp byte ptr [rdi-1], '.'       # (a.0.1: members, no fraction; before the text stands a zero or the text of a tag)
    je 7f
    movzx eax, byte ptr [rsi+1]
    sub eax, '0'
    cmp eax, 9
    ja 7f
    mov ecx, 1
4:  inc rsi
    movzx eax, byte ptr [rsi]
    sub eax, '0'
    cmp eax, 9
    jbe 4b
5:  mov al, [rsi]
    or al, 0x20
    cmp al, 'e'
    jne 7f
    lea r10, [rsi+1]
    mov al, [r10]
    cmp al, '-'
    je 55f
    cmp al, '+'
    jne 6f
55: inc r10
6:  movzx eax, byte ptr [r10]
    sub eax, '0'
    cmp eax, 9
    ja 7f
    mov rsi, r10
    mov ecx, 1
65: inc rsi
    movzx eax, byte ptr [rsi]
    sub eax, '0'
    cmp eax, 9
    jbe 65b
7:  mov [rip+jt_v], rdx
    mov rax, rsi
    sub rax, rdi
    mov [rip+jt_n], rax
    mov eax, T_NUM
    test ecx, ecx
    jnz .Ln_have
    cmp r8, 18
    ja .Ln_have
    mov eax, T_INT
    jmp .Ln_have

.Ln_op:
    movzx eax, al
    movzx ecx, byte ptr [rsi+1]
    shl ecx, 8
    or ecx, eax
    lea rdi, [rip+jr_two]
1:  movzx edx, word ptr [rdi]
    test edx, edx
    jz 2f
    add rdi, 2
    cmp edx, ecx
    jne 1b
    mov [rip+jt_n], rcx
    add rsi, 2
    mov eax, T_OP
    jmp .Ln_have
2:  lea rdi, [rip+jr_one]
3:  mov dl, [rdi]
    inc rdi
    test dl, dl
    jnz 4f
    BAD char
4:  cmp dl, al
    jne 3b
    mov [rip+jt_n], rax
    inc rsi
    cmp al, '('                     # the brackets, so that a }} inside them does not end the tag
    je 5f
    cmp al, '['
    je 5f
    cmp al, '{'
    je 5f
    cmp al, ')'
    je 6f
    cmp al, ']'
    je 6f
    cmp al, '}'
    je 6f
    jmp 7f
5:  inc qword ptr [rip+jr_bal]
    jmp 7f
6:  cmp qword ptr [rip+jr_bal], 0
    jne 65f
    BAD char
65: dec qword ptr [rip+jr_bal]
7:  mov eax, T_OP
    jmp .Ln_have
jr_two:     .ascii "==!=<=>=//**"
            .word 0
jr_one:     .asciz "+-/*%~[](){}<>=.:|,"
.balign 8

.Ln_str:                            # al = its quotation mark
    mov bl, al
    mov rdi, [rip+jr_h]
    inc rsi
1:  cmp rsi, r9
    jb 2f
    BAD string
2:  mov al, [rsi]
    inc rsi
    cmp al, bl
    je 9f
    cmp al, '\\'
    je 3f
    mov [rdi], al
    inc rdi
    jmp 1b
3:  mov al, [rsi]                   # Python's escapes; another letter keeps its backslash
    inc rsi
    lea rdx, [rip+jr_esc]
4:  mov cl, [rdx]
    test cl, cl
    jz 5f
    add rdx, 2
    cmp cl, al
    jne 4b
    mov al, [rdx-1]
    mov [rdi], al
    inc rdi
    jmp 1b
5:  cmp al, 10                      # a line that goes on
    je 1b
    mov ecx, 2
    cmp al, 'x'
    je 7f
    mov ecx, 4
    cmp al, 'u'
    je 7f
    mov ecx, 8
    cmp al, 'U'
    je 7f
    mov ecx, eax
    and ecx, 0xf8
    cmp ecx, '0'
    je 6f
    cmp al, 'N'                     # (the character of a name: there is no table of them)
    je 54f
    cmp al, 0x80
    jb 55f
54: BAD esc
55: mov byte ptr [rdi], '\\'
    mov [rdi+1], al
    add rdi, 2
    jmp 1b
6:  movzx eax, al                   # up to three octal digits
    sub eax, '0'
    mov ecx, 2
65: movzx edx, byte ptr [rsi]
    sub edx, '0'
    cmp edx, 7
    ja 8f
    lea eax, [rdx+rax*8]
    inc rsi
    dec ecx
    jnz 65b
    jmp 8f
7:  xor eax, eax                    # ecx hexadecimal ones
75: movzx edx, byte ptr [rsi]
    lea r8d, [rdx-'0']
    cmp r8d, 9
    jbe 77f
    or edx, 0x20
    lea r8d, [rdx-'a'+10]
    cmp r8d, 10
    jb 76f
    cmp r8d, 15
    jbe 77f
76: BAD string
77: shl eax, 4
    or eax, r8d
    inc rsi
    dec ecx
    jnz 75b
    cmp eax, 0x10ffff
    ja 76b
    mov edx, eax                    # half of a pair is no character: the text would not be UTF-8
    and edx, 0xfffff800
    cmp edx, 0xd800
    jne 8f
    BAD esc
8:  call utf8_put
    jmp 1b
9:  mov rax, [rip+jr_h]
    mov [rip+jt_v], rax
    mov [rip+jr_h], rdi
    sub rdi, rax
    mov [rip+jt_n], rdi
    mov eax, T_STR
    jmp .Ln_have
jr_esc:     .byte 'n', 10, 't', 9, 'r', 13, 'a', 7, 'b', 8, 'f', 12, 'v', 11, '\\', '\\', '"', '"', 0x27, 0x27, 0
.balign 8

# What the reader is at goes to the JR_ST words at rdi, and (jr_back) comes back from there.  Clobbers rcx, rsi, rdi.
jr_save:
    lea rsi, [rip+jr_st]
    mov ecx, JR_ST
    rep movsq
    ret
jr_back:
    mov rsi, rdi
    lea rdi, [rip+jr_st]
    mov ecx, JR_ST
    rep movsq
    ret

# Is the token the name rsi? -> the flag Z.  Clobbers rax, rcx, rdx, rsi.
jr_nm:
    cmp dword ptr [rip+jt_k], T_NAME
    jne 9f
    mov rdx, [rip+jt_p]
    mov rcx, [rip+jt_n]
1:  mov al, [rsi]
    test rcx, rcx
    jz 2f
    cmp al, [rdx]
    jne 9f
    inc rsi
    inc rdx
    dec rcx
    jmp 1b
2:  test al, al
9:  ret

# Is it the operator edi? -> the flag Z.  Keeps every register.
jr_op:
    cmp dword ptr [rip+jt_k], T_OP
    jne 9f
    cmp [rip+jt_n], rdi
9:  ret

jr_want:
    call jr_op
    je jr_next
    BAD op

# The end of a {% %}.
jr_wantend:
    cmp dword ptr [rip+jt_k], T_BE
    je jr_next
    BAD end

# A node of the kind edi, all zero but for it and its place -> rax.  Keeps the registers but rax and rcx.
jr_node:
    mov rax, [rip+jr_free]
    lea rcx, [rax+N_SIZE]
    cmp rcx, [rip+jr_nend]
    jbe 1f
    BAD big
1:  mov [rip+jr_free], rcx
    mov [rax+N_KIND], edi
    mov rcx, [rip+jt_p]
    sub rcx, [rip+jr_b]
    mov [rax+N_POS], ecx
    ret

# The name rsi, rdx its length -> rax = its record.  jr_find: 0 when there is none.  Clobbers rcx, rsi, rdi, r8, r9, r10.
jr_find:
    xor r10d, r10d
    jmp jr_seek
# -> rax: a new one when there is none.  Clobbers rcx, rdi, r8, r9, r10.
jr_id:
    mov r10d, 1
jr_seek:
    xor r8d, r8d
    xor ecx, ecx
0:  cmp rcx, rdx
    jae 1f
    movzx eax, byte ptr [rsi+rcx]
    imul r8d, r8d, 31
    add r8d, eax
    inc rcx
    jmp 0b
1:  and r8d, JR_IDS-1
    lea r9, [rip+jr_ids]
    lea r9, [r9+r8*8]
    mov rax, [r9]
2:  test rax, rax
    jz 5f
    cmp [rax+N_C], rdx
    jne 4f
    mov rdi, [rax+N_B]
    mov r8, rsi
    mov rcx, rdx
    test rcx, rcx                   # (none: the same)
    jz 77f
    repe cmpsb
77:
    mov rsi, r8
    je 9f
4:  mov rax, [rax+N_NEXT]
    jmp 2b
5:  test r10d, r10d
    jz 9f
    NODE K_ID
    mov [rax+N_B], rsi
    mov [rax+N_C], rdx
    mov rcx, [r9]
    mov [rax+N_NEXT], rcx
    mov [r9], rax
9:  ret

# The row of the table rdi for the name rsi, rdx its length -> rax = what stands behind the name there, 0 = no such row.
# Clobbers rcx, rdi, r8, r9.
jr_row:
1:  cmp byte ptr [rdi], 0
    je 8f
    xor r8d, r8d
    xor r9d, r9d                    # 1: differs
2:  mov cl, [rdi+r8]
    test cl, cl
    jz 4f
    cmp r8, rdx
    jae 3f
    cmp cl, [rsi+r8]
    je 35f
3:  mov r9d, 1
35: inc r8
    jmp 2b
4:  lea rax, [rdi+r8+1]
    cmp r8, rdx
    jne 5f
    test r9d, r9d
    jz 9f
5:  lea rdi, [rax+3]
6:  inc rdi
    cmp byte ptr [rdi-1], 0
    jne 6b
    jmp 1b
8:  xor eax, eax
9:  ret

# The arguments rdi and those with a name rsi against the row rdx of a table: ends in jr_fail when they do not fit it.
jr_fit:
    xor eax, eax
1:  test rdi, rdi
    jz 2f
    inc eax
    mov rdi, [rdi+N_NEXT]
    jmp 1b
2:  movzx ecx, byte ptr [rdx+1]
    cmp eax, ecx
    jae 3f
    test rsi, rsi                   # (fewer only when the others have names)
    jz 9f
3:  movzx ecx, byte ptr [rdx+2]
    cmp eax, ecx
    ja 9f
4:  test rsi, rsi
    jz 8f
    mov r8, [rsi+N_B]
    mov r9, [r8+N_C]
    mov r8, [r8+N_B]
    lea rdi, [rdx+3]
5:  cmp byte ptr [rdi], 0
    je 9f
    xor ecx, ecx
6:  cmp rcx, r9
    jae 7f
    mov al, [rdi+rcx]
    cmp al, [r8+rcx]
    jne 75f
    inc rcx
    jmp 6b
7:  cmp byte ptr [rdi+rcx], ','
    je 78f
75: inc rdi                         # to the next name of the row
    cmp byte ptr [rdi-1], ','
    jne 75b
    jmp 5b
78: mov rsi, [rsi+N_NEXT]
    jmp 4b
8:  ret
9:  BAD args

jr_enter:
    inc qword ptr [rip+jr_deep]
    cmp qword ptr [rip+jr_deep], JR_DEEP
    ja 1f
    ret
1:  BAD deep

# ---- expressions ----------------------------------------------------------------------------------------------------------

# An expression with `if` and `else`.
jr_expr:
    push rbx
    push r12
    push r13
    call jr_enter
    call jr_or
    mov rbx, rax
1:  NM if
    jne 9f
    call jr_next
    call jr_or
    mov r12, rax
    xor r13d, r13d
    NM else
    jne 2f
    call jr_next
    call jr_expr
    mov r13, rax
2:  NODE K_COND
    mov [rax+N_A], r12
    mov [rax+N_B], rbx
    mov [rax+N_C], r13
    mov rbx, rax
    jmp 1b
9:  dec qword ptr [rip+jr_deep]
    mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

# Expressions with commas between them are a tuple.  edi: the bit 0 without `if`, the bit 1 in brackets, where there may be
# none, the bit 2
# in a `for`, where `recursive` ends it, too.
jr_tuple:
    push rbx
    push r12
    push r13
    mov r12d, edi
    call jr_tend
    jne 1f
    test r12d, 2
    jnz 0f
    BAD expr
0:  NODE K_TUPLE
    jmp 9f
1:  call .Lt_one
    mov rbx, rax
    OP ','
    mov rax, rbx
    jne 9f
    NODE K_TUPLE
    mov [rax+N_A], rbx
    lea r13, [rbx+N_NEXT]
    mov rbx, rax
2:  OP ','
    jne 8f
    call jr_next
    call jr_tend
    je 8f
    call .Lt_one
    mov [r13], rax
    lea r13, [rax+N_NEXT]
    jmp 2b
8:  mov rax, rbx
9:  pop r13
    pop r12
    pop rbx
    ret
.Lt_one:
    test r12d, 1
    jz jr_expr
    jmp jr_or
jr_tend:                            # is this where a tuple ends? -> the flag Z
    cmp dword ptr [rip+jt_k], T_VE
    je 9f
    cmp dword ptr [rip+jt_k], T_BE
    je 9f
    OP ')'
    je 9f
    test r12d, 4
    jz 8f
    NM recursive
    ret
8:  test rsp, rsp
9:  ret

.macro LEFT kind, sub               # rbx = \kind of rbx and what \sub reads next
    call jr_next
    call \sub
    mov rdx, rax
    NODE \kind
    mov [rax+N_A], rbx
    mov [rax+N_B], rdx
    mov rbx, rax
.endm

jr_or:
    push rbx
    call jr_and
    mov rbx, rax
1:  NM or
    jne 9f
    LEFT K_OR, jr_and
    jmp 1b
9:  mov rax, rbx
    pop rbx
    ret

jr_and:
    push rbx
    call jr_not
    mov rbx, rax
1:  NM and
    jne 9f
    LEFT K_AND, jr_not
    jmp 1b
9:  mov rax, rbx
    pop rbx
    ret

jr_not:
    NM not
    jne jr_cmp
    call jr_enter
    call jr_next
    call jr_not
    mov rdx, rax
    NODE K_NOT
    mov [rax+N_A], rdx
    dec qword ptr [rip+jr_deep]
    ret

jr_cmp:
    push rbx
    push r12
    push r13
    sub rsp, JR_ST*8
    call jr_add
    mov rbx, rax
    xor r13d, r13d                  # where the next operand is hung
1:  mov r12d, CO_IN
    NM in
    je 3f
    NM not
    jne 2f
    mov rdi, rsp                    # `not in`, or a `not` that belongs to something else
    call jr_save
    call jr_next
    mov r12d, CO_NIN
    NM in
    je 3f
    mov rdi, rsp
    call jr_back
    jmp 9f
2:  mov r12d, CO_EQ
    OP OP_EQ
    je 3f
    mov r12d, CO_NE
    OP OP_NE
    je 3f
    mov r12d, CO_LT
    OP '<'
    je 3f
    mov r12d, CO_LE
    OP OP_LE
    je 3f
    mov r12d, CO_GT
    OP '>'
    je 3f
    mov r12d, CO_GE
    OP OP_GE
    jne 9f
3:  call jr_next
    call jr_add
    mov rdx, rax
    NODE K_OPND
    mov [rax+N_A], rdx
    mov [rax+N_D], r12
    test r13, r13
    jnz 4f
    mov rdx, rax
    NODE K_CMP
    mov [rax+N_A], rbx
    lea r13, [rax+N_B]
    mov rbx, rax
    mov rax, rdx
4:  mov [r13], rax
    lea r13, [rax+N_NEXT]
    jmp 1b
9:  mov rax, rbx
    add rsp, JR_ST*8
    pop r13
    pop r12
    pop rbx
    ret

jr_add:
    push rbx
    call jr_cat
    mov rbx, rax
1:  OP '+'
    jne 2f
    LEFT K_ADD, jr_cat
    jmp 1b
2:  OP '-'
    jne 9f
    LEFT K_SUB, jr_cat
    jmp 1b
9:  mov rax, rbx
    pop rbx
    ret

jr_cat:
    push rbx
    push r13
    call jr_mul
    mov rbx, rax
    OP '~'
    jne 9f
    NODE K_CAT
    mov [rax+N_A], rbx
    lea r13, [rbx+N_NEXT]
    mov rbx, rax
1:  OP '~'
    jne 9f
    call jr_next
    call jr_mul
    mov [r13], rax
    lea r13, [rax+N_NEXT]
    jmp 1b
9:  mov rax, rbx
    pop r13
    pop rbx
    ret

jr_mul:
    push rbx
    mov edi, 1
    call jr_unary
    mov rbx, rax
1:  OP '*'
    jne 2f
    LEFT K_MUL, jr_un1
    jmp 1b
2:  OP OP_FDIV
    jne 3f
    LEFT K_FDIV, jr_un1
    jmp 1b
3:  OP '%'
    jne 4f
    LEFT K_MOD, jr_un1
    jmp 1b
4:  OP '/'
    je 5f
    OP OP_POW
    jne 9f
5:  BAD pow
9:  mov rax, rbx
    pop rbx
    ret

# edi = 1: with the filters and tests behind it.
jr_un1:
    mov edi, 1
jr_unary:
    push rbx
    push r12
    mov r12d, edi
    mov ebx, K_NEG
    OP '-'
    je 1f
    mov ebx, K_POS
    OP '+'
    je 1f
    call jr_prim
    jmp 2f
1:  call jr_enter
    call jr_next
    xor edi, edi
    call jr_unary
    mov rdx, rax
    NODE ebx
    mov [rax+N_A], rdx
    dec qword ptr [rip+jr_deep]
2:  mov rdi, rax
    call jr_post
    test r12d, r12d
    jz 9f
    mov rdi, rax
    call jr_filt
9:  pop r12
    pop rbx
    ret

jr_const:                           # a constant of the tag rdx, the payload r8, and the next token
    NODE K_CONST
    mov [rax+N_T], rdx
    mov [rax+N_P], r8
    push rax
    call jr_next
    pop rax
    ret

jr_prim:
    mov eax, [rip+jt_k]
    cmp eax, T_NAME
    je 1f
    cmp eax, T_STR
    je 4f
    mov edx, V_INT
    mov r8, [rip+jt_v]
    cmp eax, T_INT
    je jr_const
    mov rdx, [rip+jt_n]
    cmp eax, T_NUM
    je 3f
    cmp eax, T_OP
    jne 0f
    cmp edx, '('
    je .Lp_round
    cmp edx, '['
    je .Lp_list
    cmp edx, '{'
    je .Lp_dict
0:  BAD expr
1:  mov edi, V_BOOL
    mov r8d, 1
    NM true
    je 2f
    NM True
    je 2f
    xor r8d, r8d
    NM false
    je 2f
    NM False
    je 2f
    mov edi, V_NONE
    NM none
    je 2f
    NM None
    je 2f
    mov rsi, [rip+jt_p]
    mov rdx, [rip+jt_n]
    call jr_id
    mov rdx, rax
    NODE K_NAME
    mov [rax+N_A], rdx
    push rax
    call jr_next
    pop rax
    ret
2:  mov edx, edi
    jmp jr_const
# The double, then the letters and a zero, among the strings: at least three letters, so at most four times as much.
3:  mov rsi, [rip+jt_p]
    mov rdi, [rip+jr_h]
    add rdi, 8
    mov r8, rdi
35: mov al, [rsi]
    inc rsi
    cmp al, '_'
    je 36f
    mov [rdi], al
    inc rdi
36: dec rdx
    jnz 35b
    mov [rip+jr_h], rdi
    sub rdi, r8
    shl rdi, 8
    or rdi, V_NUM
    push rdi
    push r8
    mov rdi, [rip+jr_h]
    mov byte ptr [rdi], 0
    inc qword ptr [rip+jr_h]
    mov rsi, r8
    call js_num
    pop r8
    pop rdx
    vmovsd [r8-8], xmm0
    jmp jr_const
4:  push rbx                        # strings one behind the other are one; they are decoded one behind the other
    NODE K_CONST
    mov rbx, rax
    mov rax, [rip+jt_v]
    mov [rbx+N_P], rax
5:  mov rax, [rip+jt_n]
    add [rbx+N_T], rax
    call jr_next
    cmp dword ptr [rip+jt_k], T_STR
    je 5b
    mov rax, [rbx+N_T]
    shl rax, 8
    or rax, V_STR
    mov [rbx+N_T], rax
    mov rax, rbx
    pop rbx
    ret

.Lp_round:
    call jr_enter
    call jr_next
    mov edi, 2
    call jr_tuple
    push rax
    WANT ')'
    pop rax
    dec qword ptr [rip+jr_deep]
    ret

.Lp_list:
    push rbx
    push r13
    call jr_enter
    NODE K_LIST
    mov rbx, rax
    lea r13, [rbx+N_A]
    call jr_next
1:  OP ']'
    je 2f
    call jr_expr
    mov [r13], rax
    lea r13, [rax+N_NEXT]
    OP ']'
    je 2f
    WANT ','
    jmp 1b
2:  call jr_next
    jmp .Lp_out

.Lp_dict:
    push rbx
    push r13
    call jr_enter
    NODE K_DICT
    mov rbx, rax
    lea r13, [rbx+N_A]
    call jr_next
1:  OP '}'
    je 2f
    NODE K_PAIR
    mov [r13], rax
    lea r13, [rax+N_NEXT]
    push rax
    call jr_expr
    pop rcx
    mov [rcx+N_A], rax
    push rcx
    WANT ':'
    call jr_expr
    pop rcx
    mov [rcx+N_B], rax
    OP '}'
    je 2f
    WANT ','
    jmp 1b
2:  call jr_next
.Lp_out:
    dec qword ptr [rip+jr_deep]
    mov rax, rbx
    pop r13
    pop rbx
    ret

# What stands behind the expression rdi: members, indices, calls.
jr_post:
    push rbx
    push r12
    mov rbx, rdi
1:  OP '.'
    jne 3f
    call jr_next
    cmp dword ptr [rip+jt_k], T_NAME
    jne 2f
    NODE K_ATTR
    mov [rax+N_A], rbx
    mov rbx, rax
    mov rcx, [rip+jt_p]
    mov [rbx+N_B], rcx
    mov rcx, [rip+jt_n]
    mov [rbx+N_C], rcx
    call jr_next
    jmp 1b
2:  cmp dword ptr [rip+jt_k], T_INT
    je 25f
    BAD name
25: mov edx, V_INT
    mov r8, [rip+jt_v]
    call jr_const
    mov r12, rax
    jmp 5f
3:  OP '['
    jne 6f
    call jr_next
    call jr_sub
    mov r12, rax
    WANT ']'
5:  NODE K_ITEM
    mov [rax+N_A], rbx
    mov [rax+N_B], r12
    mov rbx, rax
    jmp 1b
6:  OP '('
    jne 9f
    mov rdi, rbx
    call jr_call
    mov rbx, rax
    jmp 1b
9:  mov rax, rbx
    pop r12
    pop rbx
    ret

# An index, or a slice.
jr_sub:
    push rbx
    push r12
    xor r12d, r12d
    OP ':'
    je 1f
    call jr_expr
    mov r12, rax
    OP ':'
    mov rax, r12
    jne 9f
1:  NODE K_SLICE
    mov rbx, rax
    mov [rbx+N_A], r12
    call jr_next
    call 3f
    mov [rbx+N_B], rax
    OP ':'
    jne 2f
    call jr_next
    call 3f
    mov [rbx+N_C], rax
2:  mov rax, rbx
9:  pop r12
    pop rbx
    ret
3:  xor eax, eax                    # the expression that stands here, or none
    OP ':'
    je 4f
    OP ']'
    je 4f
    jmp jr_expr
4:  ret

# The call of rdi; the token is its bracket.
jr_call:
    push rbx
    push r12
    mov rbx, rdi
    call jr_args
    mov r12, rax
    mov rsi, rdx
    NODE K_CALL
    mov [rax+N_A], rbx
    mov [rax+N_B], r12
    mov [rax+N_C], rsi
    cmp dword ptr [rbx+N_KIND], K_ATTR
    jne 9f
    push rax
    push rsi
    mov rsi, [rbx+N_B]
    mov rdx, [rbx+N_C]
    lea rdi, [rip+jr_meths]
    call jr_row
    test rax, rax
    jnz 1f
    BAD meth
1:  mov rdx, rax
    pop rsi
    mov rdi, r12
    call jr_fit
    pop rax
    movzx ecx, byte ptr [rdx]
    mov [rax+N_D], rcx
9:  pop r12
    pop rbx
    ret

# ( arguments ) -> rax = the list of them, rdx = the list of K_KW.
jr_args:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, JR_ST*8+16
    call jr_enter
    xor eax, eax
    mov [rsp+JR_ST*8], rax          # the heads of the two lists
    mov [rsp+JR_ST*8+8], rax
    lea r13, [rsp+JR_ST*8]
    lea r14, [rsp+JR_ST*8+8]
    call jr_next
1:  OP ')'
    je 8f
    OP '*'
    je 2f
    OP OP_POW
    jne 3f
2:  BAD star
3:  cmp dword ptr [rip+jt_k], T_NAME
    jne 5f
    mov r12, [rip+jt_p]
    mov r15, [rip+jt_n]
    mov rdi, rsp
    call jr_save
    call jr_next
    OP '='
    je 4f
    mov rdi, rsp
    call jr_back
    jmp 5f
4:  call jr_next
    call jr_expr
    mov rbx, rax
    mov rsi, r12
    mov rdx, r15
    call jr_id
    mov rdx, rax
    NODE K_KW
    mov [rax+N_A], rbx
    mov [rax+N_B], rdx
    mov [r14], rax
    lea r14, [rax+N_NEXT]
    jmp 6f
5:  call jr_expr
    mov [r13], rax
    lea r13, [rax+N_NEXT]
6:  OP ')'
    je 8f
    WANT ','
    jmp 1b
8:  call jr_next
    dec qword ptr [rip+jr_deep]
    mov rax, [rsp+JR_ST*8]
    mov rdx, [rsp+JR_ST*8+8]
    add rsp, JR_ST*8+16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The filters and tests behind the expression rdi.
jr_filt:
    push rbx
    mov rbx, rdi
1:  OP '|'
    jne 2f
    call jr_next
    mov rdi, rbx
    call jr_fone
    mov rbx, rax
    jmp 1b
2:  NM is
    jne 3f
    mov rdi, rbx
    call jr_test
    mov rbx, rax
    jmp 1b
3:  OP '('
    jne 9f
    mov rdi, rbx
    call jr_call
    mov rbx, rax
    jmp 1b
9:  mov rax, rbx
    pop rbx
    ret

# The filter whose name is the token, of rdi.
jr_fone:
    push rbx
    push r12
    mov rbx, rdi
    cmp dword ptr [rip+jt_k], T_NAME
    je 1f
    BAD name
1:  lea rdi, [rip+jr_filts]
    mov rsi, [rip+jt_p]
    mov rdx, [rip+jt_n]
    call jr_row
    test rax, rax
    jnz 2f
    BAD filt
2:  mov r12, rax
    NODE K_FILT
    mov [rax+N_A], rbx
    mov rbx, rax
    movzx eax, byte ptr [r12]
    mov [rbx+N_B], rax
    call jr_next
    xor eax, eax
    xor edx, edx
    OP '('
    jne 3f
    call jr_args
3:  mov [rbx+N_C], rax
    mov [rbx+N_D], rdx
    mov rdi, rax
    mov rsi, rdx
    mov rdx, r12
    call jr_fit
    mov rax, rbx
    pop r12
    pop rbx
    ret

# The test of rdi; the token is `is`.
jr_test:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    call jr_next
    xor r13d, r13d
    NM not
    jne 1f
    mov r13d, 1
    call jr_next
1:  cmp dword ptr [rip+jt_k], T_NAME
    je 2f
    BAD name
2:  lea rdi, [rip+jr_tests]
    mov rsi, [rip+jt_p]
    mov rdx, [rip+jt_n]
    call jr_row
    test rax, rax
    jnz 3f
    BAD test
3:  mov r12, rax
    NODE K_TEST
    mov [rax+N_A], rbx
    mov rbx, rax
    movzx eax, byte ptr [r12]
    mov [rbx+N_B], rax
    call jr_next
    xor eax, eax
    xor edx, edx
    OP '('
    jne 4f
    call jr_args
    jmp 6f
4:  mov ecx, [rip+jt_k]
    cmp ecx, T_NAME
    jb 6f
    ja 5f
    NM else                         # an argument without brackets
    je 55f
    NM or
    je 55f
    NM and
    je 55f
    jmp 52f
5:  cmp ecx, T_OP
    jne 52f
    OP '['
    je 52f
    OP '{'
    jne 55f
52: call jr_prim
    mov rdi, rax
    call jr_post
    xor edx, edx
    jmp 6f
55: xor eax, eax
    xor edx, edx
6:  mov [rbx+N_C], rax
    mov rdi, rax
    mov rsi, rdx
    mov rdx, r12
    call jr_fit
    test r13d, r13d
    jz 9f
    NODE K_NOT
    mov [rax+N_A], rbx
    mov rbx, rax
9:  mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

# ---- statements -----------------------------------------------------------------------------------------------------------

# Statements up to a tag that ends or divides a block (the token is then its word), or the end of the text -> rax = the list.
jr_body:
    push rbx
    push r12
    push r13
    call jr_enter
    xor r12d, r12d                  # the first,
    xor r13d, r13d                  # the last
1:  mov eax, [rip+jt_k]
    cmp eax, T_EOF
    je 9f
    cmp eax, T_DATA
    jne 2f
    NODE S_DATA
    mov rbx, rax
    mov rax, [rip+jt_n]
    shl rax, 8
    or rax, V_STR
    mov [rbx+N_T], rax
    mov rax, [rip+jt_p]
    mov [rbx+N_P], rax
    call jr_next
    jmp 8f
2:  cmp eax, T_VB
    jne 4f
    NODE S_OUT
    mov rbx, rax
    call jr_next
    xor edi, edi
    call jr_tuple
    mov [rbx+N_A], rax
    cmp dword ptr [rip+jt_k], T_VE
    je 3f
    BAD end
3:  call jr_next
    jmp 8f
4:  call jr_next                    # T_BB
    cmp dword ptr [rip+jt_k], T_NAME
    je 5f
    BAD name
5:  mov rcx, [rip+jt_p]             # end..., else, elif: for the block around this
    cmp word ptr [rcx], 0x6e65      # "en"
    jne 6f
    cmp byte ptr [rcx+2], 'd'
    je 9f
6:  NM else
    je 9f
    NM elif
    je 9f
    call jr_stmt
    mov rbx, rax
    call jr_wantend
8:  test r13, r13
    jnz 85f
    mov r12, rbx
    jmp 86f
85: mov [r13+N_NEXT], rbx
86: mov r13, rbx
    jmp 1b
9:  dec qword ptr [rip+jr_deep]
    mov rax, r12
    pop r13
    pop r12
    pop rbx
    ret

.macro CLOSE name                   # the block has to end with this word; the token behind it
    NM \name
    je 99f
    BAD block
99: call jr_next
.endm

# The statement whose word is the token -> rax; the token behind it is the end of its tag.
jr_stmt:
    push rbx
    NODE 0
    mov rbx, rax
    NM if
    je .Ls_if
    NM for
    je .Ls_for
    NM set
    je .Ls_set
    NM macro
    je .Ls_macro
    NM filter
    je .Ls_filter
    NM gen
    je .Ls_gen
    mov dword ptr [rbx+N_KIND], S_BREAK
    NM break
    je 1f
    mov dword ptr [rbx+N_KIND], S_CONT
    NM continue
    je 1f
    BAD stmt
1:  cmp qword ptr [rip+jr_loops], 0
    jne 2f
    BAD loop
2:  call jr_next
.Ls_done:
    mov rax, rbx
    pop rbx
    ret

.Ls_if:
    call .Ls_cond
    jmp .Ls_done
.Ls_cond:                           # the condition and what hangs on it, up to and with endif, into the node rbx
    mov dword ptr [rbx+N_KIND], S_IF
    call jr_enter
    call jr_next
    mov edi, 1
    call jr_tuple
    mov [rbx+N_A], rax
    call jr_wantend
    call jr_body
    mov [rbx+N_B], rax
    NM elif
    jne 1f
    NODE S_IF
    mov [rbx+N_C], rax
    push rbx
    mov rbx, rax
    call .Ls_cond
    pop rbx
    jmp 3f
1:  NM else
    jne 2f
    call jr_next
    call jr_wantend
    call jr_body
    mov [rbx+N_C], rax
2:  CLOSE endif
3:  dec qword ptr [rip+jr_deep]
    ret

.Ls_for:
    mov dword ptr [rbx+N_KIND], S_FOR
    call jr_next
    xor edi, edi
    call jr_target
    mov [rbx+N_A], rax
    NM in
    je 1f
    BAD name
1:  call jr_next
    mov edi, 5
    call jr_tuple
    mov [rbx+N_B], rax
    NM if
    jne 2f
    call jr_next
    call jr_expr
    mov [rbx+N_T], rax
2:  NM recursive
    jne 3f
    BAD rec
3:  call jr_wantend
    inc qword ptr [rip+jr_loops]
    call jr_body
    dec qword ptr [rip+jr_loops]
    mov [rbx+N_C], rax
    NM else
    jne 4f
    call jr_next
    call jr_wantend
    call jr_body
    mov [rbx+N_D], rax
4:  CLOSE endfor
    jmp .Ls_done

.Ls_set:
    mov dword ptr [rbx+N_KIND], S_SET
    call jr_next
    mov edi, 1
    call jr_target
    mov [rbx+N_A], rax
    OP '='
    jne 1f
    call jr_next
    xor edi, edi
    call jr_tuple
    mov [rbx+N_B], rax
    jmp .Ls_done
1:  mov dword ptr [rbx+N_KIND], S_SETB
    OP '|'
    jne 2f
    NODE K_CAPT
    mov rdi, rax
    call jr_filt
    mov [rbx+N_B], rax
2:  call jr_wantend
    call jr_body
    mov [rbx+N_C], rax
    CLOSE endset
    jmp .Ls_done

.Ls_filter:
    mov dword ptr [rbx+N_KIND], S_FILB
    call jr_next
    NODE K_CAPT
    mov rdi, rax
    call jr_fone
    mov rdi, rax
    call jr_filt
    mov [rbx+N_B], rax
    call jr_wantend
    call jr_body
    mov [rbx+N_C], rax
    CLOSE endfilter
    jmp .Ls_done

.Ls_gen:
    mov dword ptr [rbx+N_KIND], S_BODY
    call jr_next
    call jr_wantend
    call jr_body
    mov [rbx+N_C], rax
    CLOSE endgen
    jmp .Ls_done

.Ls_macro:
    mov dword ptr [rbx+N_KIND], S_MACRO
    push r13
    push qword ptr [rip+jr_loops]
    call jr_next
    call jr_word
    mov [rbx+N_A], rax
    lea r13, [rbx+N_B]
    WANT '('
1:  OP ')'
    je 3f
    call jr_word
    mov rdx, [rbx+N_B]
11: test rdx, rdx
    jz 13f
    cmp [rdx+N_A], rax
    jne 12f
    BAD twice
12: mov rdx, [rdx+N_NEXT]
    jmp 11b
13: mov rdx, rax
    NODE K_PARAM
    mov [rax+N_A], rdx
    mov [r13], rax
    lea r13, [rax+N_NEXT]
    OP '='
    jne 2f
    call jr_next
    call jr_expr
    mov [r13+N_B-N_NEXT], rax
2:  OP ')'
    je 3f
    WANT ','
    jmp 1b
3:  call jr_next
    call jr_wantend
    mov qword ptr [rip+jr_loops], 0
    call jr_body
    mov [rbx+N_C], rax
    pop qword ptr [rip+jr_loops]
    pop r13
    CLOSE endmacro
    jmp .Ls_done

# A name -> rax = its record, and the next token.
jr_word:
    cmp dword ptr [rip+jt_k], T_NAME
    je 1f
    BAD name
1:  mov rsi, [rip+jt_p]
    mov rdx, [rip+jt_n]
    call jr_id
    push rax
    call jr_next
    pop rax
    ret

# What is assigned to: a name, names with commas (also in brackets), or with edi = 1 the member of a namespace.
jr_target:
    push rbx
    push r12
    push r13
    mov r12d, edi
    call 5f
    mov rbx, rax
    OP ','
    mov rax, rbx
    jne 9f
    NODE K_TUPLE
    mov [rax+N_A], rbx
    lea r13, [rbx+N_NEXT]
    mov rbx, rax
1:  OP ','
    jne 8f
    call jr_next
    cmp dword ptr [rip+jt_k], T_NAME
    jne 8f
    NM in
    je 8f
    call 5f
    mov [r13], rax
    lea r13, [rax+N_NEXT]
    jmp 1b
8:  mov rax, rbx
9:  pop r13
    pop r12
    pop rbx
    ret
5:  OP '('                          # one of them
    jne 6f
    call jr_enter
    call jr_next
    mov edi, r12d
    call jr_target
    push rax
    WANT ')'
    pop rax
    dec qword ptr [rip+jr_deep]
    ret
6:  call jr_word
    mov rdx, rax
    NODE K_NAME
    mov [rax+N_A], rdx
    test r12d, r12d
    jz 7f
    OP '.'
    jne 7f
    push rax
    call jr_next
    pop rax
    cmp dword ptr [rip+jt_k], T_NAME
    je 65f
    BAD name
65: mov dword ptr [rax+N_KIND], K_NSREF
    mov rcx, [rip+jt_p]
    mov [rax+N_B], rcx
    mov rcx, [rip+jt_n]
    mov [rax+N_C], rcx
    push rax
    call jr_next
    pop rax
7:  ret
