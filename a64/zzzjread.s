# AArch64.  Written by tools/a64/port.py from src/zzzjread.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The reader of chat templates (D154): the template a file has -> the nodes that zzzjwalk.s walks.
#
# The language is that of jinja2 as transformers and llama.cpp set it: trim_blocks and lstrip_blocks on, the
# statements break and continue, and `generation`, which marks the answers for training and has no effect.  What the published
# templates do not use is refused here, with the line, and not in the middle of a request: include, import, extends, block,
# call, raw, with, the operators / and **, and every filter, test and method that is not in the tables below.
#
# jr_read     the text of a template -> its statements
# jr_id       a name -> its one record, by which the walker compares names
# jr_find     the same, but 0 for a name the template does not have
#
# A routine jr_* that reads a part of the language finds its first token in jt_*, returns the node in rax with the token behind
# the part in jt_*, and keeps rbx, rbp and r12 to r15.  An error leaves all of them at once (jr_fail).
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"
.include "zzzjinja.inc"

.equ T_EOF, 0
.equ T_DATA, 1                      // text outside of tags: jt_p, jt_n
.equ T_VB, 2                        // {{ }} {% %}
.equ T_VE, 3
.equ T_BB, 4
.equ T_BE, 5
.equ T_NAME, 6                      // jt_p, jt_n
.equ T_INT, 7                       // jt_v
.equ T_NUM, 8                       // jt_p, jt_n
.equ T_STR, 9                       // jt_v, jt_n
.equ T_OP, 10                       // jt_n: its one or two letters

.equ JR_DEEP, 200                   // brackets and blocks inside one another

.equ OP_EQ, 0x3d3d
.equ OP_NE, 0x3d21
.equ OP_LE, 0x3d3c
.equ OP_GE, 0x3d3e
.equ OP_FDIV, 0x2f2f
.equ OP_POW, 0x2a2a

.section zvars,"aw",@nobits
.balign 64
jr_st:
                                    // what the reader is at; saved and brought back to look one token ahead
jr_p:
    .skip 8                         // the next byte
jr_mode:
    .skip 8                         // 0 text, 1 in {{ }}, 2 in {% %}; 3 and 4: such a tag begins with the next token
jr_bal:
    .skip 8                         // open brackets
jr_nl:
    .skip 8                         // 1: the text begins behind a line feed
jr_h:
    .skip 8                         // where the next string is decoded to
jt_k:
    .skip 8                         // the token
jt_p:
    .skip 8
jt_n:
    .skip 8
jt_v:
    .skip 8
.equ JR_ST, 9
.equ JR_KEEP, 32*N_SIZE             // nodes that stay for the names jj_begin asks for when jr_read has returned
.equ JR_IDS, 4096                   // (a power of two)
jr_b:
    .skip 8                         // the template,
jr_e:
    .skip 8                         // its end
jr_free:
    .skip 8                         // the next node
jr_nend:
    .skip 8
jr_sp:
    .skip 8
jr_deep:
    .skip 8
jr_loops:
    .skip 8                         // open for-blocks
jr_em:
    .skip 8                         // the error: its text,
jr_el:
    .skip 8                         // and the line
jr_ids:
    .skip JR_IDS*8                  // the names, by their letters

.section zcode,"ax",@progbits
.globl jr_line, jr_read, jr_id, jr_find, jr_em, jr_el

.macro WD name, text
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
.macro RO name, id, lo=0, hi=0, kw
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
    RO "append", M_NONE, 0, 9       // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "extend", M_NONE, 0, 9       // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "insert", M_NONE, 0, 9       // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "remove", M_NONE, 0, 9       // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "clear", M_NONE, 0, 9        // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "pop", M_NONE, 0, 9          // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "popitem", M_NONE, 0, 9      // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "setdefault", M_NONE, 0, 9   // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "update", M_NONE, 0, 9       // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "sort", M_NONE, 0, 9         // what changes a value: refused when it is called, as jinja2's sandbox does
    RO "reverse", M_NONE, 0, 9      // what changes a value: refused when it is called, as jinja2's sandbox does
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

# rdi = the text of a template, rsi = its length -> rax = its statements (0 when it has none) and the flag C clear; or C set, with
# jr_em and jr_el what is wrong and in which line.  Keeps rbx, rbp, r12 to r15; clobbers the rest.  The memory of the nodes stays.
.balign 4
jr_read:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rdi
    mov r13, rsi
    mov t0, #(N_SIZE+5)             // the text, the strings and numbers decoded, and at most a node for each byte of the text
    mul rdi, r13, t0
    add rdi, rdi, #65536
    mov rbx, rdi
    bl alloc
    add rbx, rbx, rax
    sub rbx, rbx, #2048
    adrp t0, jr_nend
    str rbx, [t0, :lo12:jr_nend]
    adrp t0, jr_b
    str rax, [t0, :lo12:jr_b]
    mov rdi, rax
    mov rsi, r12                    // every line end becomes a line feed
    add rcx, r12, r13
1:  cmp rsi, rcx
    b.hs 4f
    ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #13
    b.ne 3f
    mov eax, #10
    cmp rsi, rcx
    b.hs 3f
    ldrb t0w, [rsi]
    cmp t0w, #10
    b.ne 3f
    add rsi, rsi, #1
3:  strb eax, [rdi]
    add rdi, rdi, #1
    b 1b
4:  adrp t1, jr_b                   // and the last one goes
    ldr t0, [t1, :lo12:jr_b]
    cmp rdi, t0
    b.eq 5f
    ldrb t0w, [rdi, #-1]
    cmp t0w, #10
    b.ne 5f
    sub rdi, rdi, #1
    strb wzr, [rdi]
5:  adrp t0, jr_e
    str rdi, [t0, :lo12:jr_e]
    add rax, rdi, #32
    adrp t0, jr_h
    str rax, [t0, :lo12:jr_h]
    add rax, rax, r13, lsl #2
    add rax, rax, #127
    and rax, rax, #0xffffffffffffffc0
    adrp t0, jr_free
    str rax, [t0, :lo12:jr_free]
    LA rdi, jr_ids
    mov eax, #0
    mov ecx, #JR_IDS
    REP_STOSQ
    adrp t0, jr_b
    ldr rax, [t0, :lo12:jr_b]
    adrp t0, jr_p
    str rax, [t0, :lo12:jr_p]
    adrp t0, jt_p
    str rax, [t0, :lo12:jt_p]
    mov eax, #0
    adrp t0, jr_mode
    str rax, [t0, :lo12:jr_mode]
    adrp t0, jr_bal
    str rax, [t0, :lo12:jr_bal]
    adrp t0, jr_deep
    str rax, [t0, :lo12:jr_deep]
    adrp t0, jr_loops
    str rax, [t0, :lo12:jr_loops]
    adrp t0, jr_em
    str rax, [t0, :lo12:jr_em]
    mov t0, #1
    adrp t1, jr_nl
    str t0, [t1, :lo12:jr_nl]
    mov t0, sp
    adrp t1, jr_sp
    str t0, [t1, :lo12:jr_sp]
    adrp t0, jr_b                   // it has to be UTF-8: the walker looks at whole characters
    ldr rsi, [t0, :lo12:jr_b]
51: adrp t1, jr_e
    ldr t0, [t1, :lo12:jr_e]
    cmp rsi, t0
    b.hs 53f
    bl jj_point
    cmp eax, #0x80
    b.lo 52f
    cmp edx, #1
    b.ne 52f
    adrp t0, jt_p
    str rsi, [t0, :lo12:jt_p]
    // BAD utf8
    LA rsi, je_utf8
    b jr_fail
52: add rsi, rsi, rdx
    b 51b
53: bl jr_next
    bl jr_body
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cbz t0w, 6f
    // BAD block
    LA rsi, je_block
    b jr_fail
6:  adrp t1, jr_nend
    ldr t0, [t1, :lo12:jr_nend]
    add t0, t0, #JR_KEEP
    adrp t2, jr_nend
    str t0, [t2, :lo12:jr_nend]
    cmp xzr, xzr
jr_leave:
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# rsi = what is wrong at the token at hand: leaves jr_read.
jr_fail:
    adrp t1, jr_sp
    ldr t0, [t1, :lo12:jr_sp]
    mov sp, t0
    adrp t0, jr_em
    str rsi, [t0, :lo12:jr_em]
    adrp t0, jt_p
    ldr rdi, [t0, :lo12:jt_p]
    adrp t1, jr_b
    ldr t0, [t1, :lo12:jr_b]
    sub rdi, rdi, t0
    bl jr_line
    adrp t0, jr_el
    str rax, [t0, :lo12:jr_el]
    mov eax, #0
    cmn xzr, xzr
    b jr_leave

# The line of the byte rdi of the template -> rax, the first is 1.  Clobbers rsi, rdi.
jr_line:
    adrp t0, jr_b
    ldr rsi, [t0, :lo12:jr_b]
    add rdi, rdi, rsi
    mov eax, #1
1:  cmp rsi, rdi
    b.hs 3f
    ldrb t0w, [rsi]
    cmp t0w, #10
    b.ne 2f
    add rax, rax, #1
2:  add rsi, rsi, #1
    b 1b
3:  ret

# The byte al is white space? -> the flag Z.  Keeps every register.
jr_ws:
    uxtb t0w, eax
    cmp t0w, #' '
    b.eq 1f
    uxtb t0w, eax
    cmp t0w, #9
    b.lo 1f
    uxtb t0w, eax
    cmp t0w, #13
    b.hi 1f
    uxtb t0w, eax
    uxtb t1w, eax
    cmp t0w, t1w
1:  ret

# Is the character at rdi, or that before r10, which is behind rsi, white space as Python has it? -> the flag Z, and rdi behind
# it, r10 at it.  Clobbers rax.
jr_wson:
    PUSH x30
    PUSH rsi
    PUSH rcx
    PUSH rdx
    mov rsi, rdi
    bl jj_point
    bl jj_space
    b.ne 1f
    add rdi, rdi, rdx
1:  POP rdx
    POP rcx
    POP rsi
    POP x30
    ret
jr_wsback:
    PUSH x30
    PUSH rsi
    PUSH rcx
    PUSH rdx
    PUSH r10
1:  sub r10, r10, #1
    cmp r10, rsi
    b.eq 2f
    ldrb eax, [r10]
    and eax, eax, #0xc0
    cmp eax, #0x80
    b.eq 1b
2:  mov rsi, r10
    bl jj_point
    bl jj_space
    POP rcx
    b.eq 3f
    mov r10, rcx
3:  POP rdx
    POP rcx
    POP rsi
    POP x30
    ret

# The next token into jt_*.
jr_next:
    PUSH x30
.Ljr_next_in:
    PUSH rbx
    adrp t0, jr_p
    ldr rsi, [t0, :lo12:jr_p]
    adrp t0, jr_e
    ldr r9, [t0, :lo12:jr_e]
    adrp t0, jr_mode
    ldr rbx, [t0, :lo12:jr_mode]
    cmp rbx, #3
    b.lo 1f
    sub rbx, rbx, #2                // the text before this tag was a token of its own
    adrp t0, jr_mode
    str rbx, [t0, :lo12:jr_mode]
    b .Ln_tag
1:  cbnz rbx, .Ln_code

.Ln_data:
    adrp t0, jt_p
    str rsi, [t0, :lo12:jt_p]
    mov eax, #T_EOF
    cmp rsi, r9
    b.hs .Ln_have
    mov rdi, rsi
1:  cmp rdi, r9
    b.hs 9f
    ldrb t0w, [rdi]
    cmp t0w, #'{'
    b.ne 2f
    ldrb t0w, [rdi, #1]
    bfi rax, t0, #0, #8
    cmp eax, #'%'
    b.eq 3f
    cmp eax, #'{'
    b.eq 3f
    cmp eax, #'#'
    b.eq 3f
2:  add rdi, rdi, #1
    b 1b
9:  mov rcx, r9                     // text up to the end
    adrp t0, jr_p
    str r9, [t0, :lo12:jr_p]
    b .Ln_text
3:  bfi rbx, rax, #0, #8            // a tag at rdi; rcx = where the text before it ends, r8 = what is in it
    mov rcx, rdi
    add r8, rdi, #2
    ldrb eax, [r8]
    cmp eax, #'+'
    b.ne 4f
    add r8, r8, #1
    b .Ln_cut
4:  cmp eax, #'-'
    b.ne 6f
    add r8, r8, #1
    mov r10, rcx                    // "-": without the white space before it
5:  cmp r10, rsi
    b.ls 55f
    bl jr_wsback
    b.eq 5b
55: mov rcx, r10
    b .Ln_cut
6:  uxtb t0w, ebx
    cmp t0w, #'{'
    b.eq .Ln_cut
    mov r10, rcx                    // lstrip_blocks: without the blanks before it on its line
7:  cmp r10, rsi
    b.ls 8f
    ldrb t0w, [r10, #-1]
    cmp t0w, #10
    b.eq 85f
    bl jr_wsback
    b.eq 7b
    b .Ln_cut
8:  adrp t1, jr_nl
    ldr t0, [t1, :lo12:jr_nl]
    cbz t0, .Ln_cut
85: mov rcx, r10
.Ln_cut:
    uxtb t0w, ebx
    cmp t0w, #'#'
    b.eq .Ln_comment
    mov eax, #0
    uxtb t0w, ebx
    cmp t0w, #'%'
    cset t0w, eq
    bfi rax, t0, #0, #8
    add rax, rax, #1                // 1 {{, 2 {%
    mov rbx, rax
    adrp t0, jr_p
    str r8, [t0, :lo12:jr_p]
    cmp rcx, rsi
    b.hi 1f
    adrp t0, jr_mode
    str rbx, [t0, :lo12:jr_mode]
    mov rsi, r8
    b .Ln_tag
1:  add rax, rbx, #2
    adrp t0, jr_mode
    str rax, [t0, :lo12:jr_mode]
.Ln_text:
                                    // the text jt_p .. rcx
    adrp t1, jt_p
    ldr t0, [t1, :lo12:jt_p]
    sub rcx, rcx, t0
    adrp t0, jt_n
    str rcx, [t0, :lo12:jt_n]
    mov t0, #T_DATA
    adrp t1, jt_k
    str t0, [t1, :lo12:jt_k]
    POP rbx
    POP x30
    ret
.Ln_tag:
    adrp t0, jt_p
    str rsi, [t0, :lo12:jt_p]
    add eax, ebx, ebx               // T_VB, T_BB
    b .Ln_have

.Ln_comment:
    mov r10, r8
1:  add rax, r10, #1
    cmp rax, r9
    b.lo 2f
    adrp t0, jt_p
    str rdi, [t0, :lo12:jt_p]
    // BAD comment
    LA rsi, je_comment
    b jr_fail
2:  ldrh t0w, [r10]                 // #}
    mov t1w, #0x7d23
    cmp t0w, t1w
    b.eq 3f
    add r10, r10, #1
    b 1b
3:  add rdi, r10, #2
    cmp r10, r8
    b.ls 4f
    ldrb t0w, [r10, #-1]
    cmp t0w, #'+'
    b.eq 6f
    ldrb t0w, [r10, #-1]
    cmp t0w, #'-'
    b.eq 5f
4:  ldrb t0w, [rdi]                 // trim_blocks
    cmp t0w, #10
    b.ne 6f
    add rdi, rdi, #1
    b 6f
5:  cmp rdi, r9
    b.hs 6f
    bl jr_wson
    b.eq 5b
6:  mov eax, #0
    ldrb t0w, [rdi, #-1]
    cmp t0w, #10
    cset t0w, eq
    bfi rax, t0, #0, #8
    adrp t0, jr_nl
    str rax, [t0, :lo12:jr_nl]
    adrp t0, jr_p
    str rdi, [t0, :lo12:jr_p]
    cmp rcx, rsi
    b.hi .Ln_text
    mov rsi, rdi
    b .Ln_data

.Ln_code:
                                    // rbx = 1 or 2
    adrp t1, jr_bal
    ldr t0, [t1, :lo12:jr_bal]
    cbnz t0, 5f
    ldr ecx, [rsi]                  // the end of the tag? (the text has zeros behind it)
    mov edx, ecx
    and edx, edx, #0xffff
    and ecx, ecx, #0xffffff
    cmp rbx, #1
    b.ne 1f
    add rdi, rsi, #2
    mov t0w, #0x7d7d                // }}
    cmp edx, t0w
    b.eq .Ln_end
    add rdi, rdi, #1
    movz t0w, #0x7d2d               // -}}
    movk t0w, #0x7d, lsl #16
    cmp ecx, t0w
    b.eq 3f
    b 5f
1:  add rdi, rsi, #2
    mov t0w, #0x7d25                // %}
    cmp edx, t0w
    b.ne 2f
    ldrb t0w, [rdi]
    cmp t0w, #10
    b.ne .Ln_end
    add rdi, rdi, #1
    b .Ln_end
2:  add rdi, rdi, #1
    movz t0w, #0x252b               // +%}
    movk t0w, #0x7d, lsl #16
    cmp ecx, t0w
    b.eq .Ln_end
    movz t0w, #0x252d               // -%}
    movk t0w, #0x7d, lsl #16
    cmp ecx, t0w
    b.ne 5f
3:  cmp rdi, r9
    b.hs .Ln_end
    bl jr_wson
    b.eq 3b
    b .Ln_end
5:  adrp t0, jt_p
    str rsi, [t0, :lo12:jt_p]
    cmp rsi, r9
    b.lo 6f
    // BAD tag
    LA rsi, je_tag
    b jr_fail
6:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    bl jr_ws
    b.ne 7f
    add rsi, rsi, #1
    b .Ln_code
7:  uxtb t0w, eax
    cmp t0w, #'"'
    b.eq .Ln_str
    uxtb t0w, eax
    cmp t0w, #0x27
    b.eq .Ln_str
    uxtb t0w, eax
    cmp t0w, #'_'
    b.eq .Ln_name
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.ls .Ln_num
    mov ecx, eax
    orr ecx, ecx, #0x20
    sub ecx, ecx, #'a'
    uxtb t0w, ecx
    cmp t0w, #25
    b.ls .Ln_name
    b .Ln_op

.Ln_end:
    adrp t0, jt_p
    str rsi, [t0, :lo12:jt_p]
    mov eax, #0
    adrp t0, jr_mode
    str rax, [t0, :lo12:jr_mode]
    ldrb t0w, [rdi, #-1]
    cmp t0w, #10
    cset t0w, eq
    bfi rax, t0, #0, #8
    adrp t0, jr_nl
    str rax, [t0, :lo12:jr_nl]
    mov rsi, rdi
    add eax, ebx, ebx               // T_VE, T_BE
    add eax, eax, #1
.Ln_have:
                                    // eax = the token, rsi = behind it
    adrp t0, jt_k
    str rax, [t0, :lo12:jt_k]
    adrp t0, jr_p
    str rsi, [t0, :lo12:jr_p]
    POP rbx
    POP x30
    ret

.Ln_name:
    add rsi, rsi, #1
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'_'
    b.eq .Ln_name
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.ls .Ln_name
    mov ecx, eax
    orr ecx, ecx, #0x20
    sub ecx, ecx, #'a'
    uxtb t0w, ecx
    cmp t0w, #25
    b.ls .Ln_name
    mov rax, rsi
    adrp t1, jt_p
    ldr t0, [t1, :lo12:jt_p]
    sub rax, rax, t0
    adrp t0, jt_n
    str rax, [t0, :lo12:jt_n]
    mov eax, #T_NAME
    b .Ln_have

.Ln_num:
    mov edx, #0
    mov r8d, #0                     // its digits
1:  ldrb eax, [rsi]
    cmp eax, #'_'
    b.eq 2f
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 3f
    add rdx, rdx, rdx, lsl #2
    add rdx, rax, rdx, lsl #1
    add r8, r8, #1
2:  add rsi, rsi, #1
    b 1b
3:  adrp t0, jt_p
    ldr rdi, [t0, :lo12:jt_p]
    mov ecx, #0                     // 1: not a whole number
    ldrb t0w, [rsi]
    cmp t0w, #'.'
    b.ne 5f
    ldrb t0w, [rdi, #-1]            // (a.0.1: members, no fraction; before the text stands a zero or the text of a tag)
    cmp t0w, #'.'
    b.eq 7f
    ldrb eax, [rsi, #1]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 7f
    mov ecx, #1
4:  add rsi, rsi, #1
    ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.ls 4b
5:  ldrb eax, [rsi]
    orr eax, eax, #0x20
    uxtb t0w, eax
    cmp t0w, #'e'
    b.ne 7f
    add r10, rsi, #1
    ldrb eax, [r10]
    cmp eax, #'-'
    b.eq 55f
    cmp eax, #'+'
    b.ne 6f
55: add r10, r10, #1
6:  ldrb eax, [r10]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 7f
    mov rsi, r10
    mov ecx, #1
65: add rsi, rsi, #1
    ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.ls 65b
7:  adrp t0, jt_v
    str rdx, [t0, :lo12:jt_v]
    mov rax, rsi
    sub rax, rax, rdi
    adrp t0, jt_n
    str rax, [t0, :lo12:jt_n]
    mov eax, #T_NUM
    cbnz ecx, .Ln_have
    cmp r8, #18
    b.hi .Ln_have
    mov eax, #T_INT
    b .Ln_have

.Ln_op:
    uxtb eax, eax
    ldrb ecx, [rsi, #1]
    lsl ecx, ecx, #8
    orr ecx, ecx, eax
    LA rdi, jr_two
1:  ldrh edx, [rdi]
    cbz edx, 2f
    add rdi, rdi, #2
    cmp edx, ecx
    b.ne 1b
    adrp t0, jt_n
    str rcx, [t0, :lo12:jt_n]
    add rsi, rsi, #2
    mov eax, #T_OP
    b .Ln_have
2:  LA rdi, jr_one
3:  ldrb t0w, [rdi]
    bfi rdx, t0, #0, #8
    add rdi, rdi, #1
    uxtb t0w, edx
    cbnz t0w, 4f
    // BAD char
    LA rsi, je_char
    b jr_fail
4:  uxtb t0w, edx
    cmp t0w, eax
    b.ne 3b
    adrp t0, jt_n
    str rax, [t0, :lo12:jt_n]
    add rsi, rsi, #1
    cmp eax, #'('                   // the brackets, so that a }} inside them does not end the tag
    b.eq 5f
    cmp eax, #'['
    b.eq 5f
    cmp eax, #'{'
    b.eq 5f
    cmp eax, #')'
    b.eq 6f
    cmp eax, #']'
    b.eq 6f
    cmp eax, #'}'
    b.eq 6f
    b 7f
5:  adrp t1, jr_bal
    ldr t0, [t1, :lo12:jr_bal]
    add t0, t0, #1
    adrp t2, jr_bal
    str t0, [t2, :lo12:jr_bal]
    b 7f
6:  adrp t1, jr_bal
    ldr t0, [t1, :lo12:jr_bal]
    cbnz t0, 65f
    // BAD char
    LA rsi, je_char
    b jr_fail
65: adrp t1, jr_bal
    ldr t0, [t1, :lo12:jr_bal]
    sub t0, t0, #1
    adrp t2, jr_bal
    str t0, [t2, :lo12:jr_bal]
7:  mov eax, #T_OP
    b .Ln_have
jr_two:
    .ascii "==!=<=>=//**"
    .hword 0
jr_one:
    .asciz "+-/*%~[](){}<>=.:|,"

.balign 4
.Ln_str:
                                    // al = its quotation mark
    bfi rbx, rax, #0, #8
    adrp t0, jr_h
    ldr rdi, [t0, :lo12:jr_h]
    add rsi, rsi, #1
1:  cmp rsi, r9
    b.lo 2f
    // BAD string
    LA rsi, je_string
    b jr_fail
2:  ldrb t0w, [rsi]
    bfi eax, t0w, #0, #8
    add rsi, rsi, #1
    uxtb t0w, eax
    uxtb t1w, ebx
    cmp t0w, t1w
    b.eq 9f
    uxtb t0w, eax
    cmp t0w, #'\\'
    b.eq 3f
    strb eax, [rdi]
    add rdi, rdi, #1
    b 1b
3:  ldrb t0w, [rsi]                 // Python's escapes; another letter keeps its backslash
    bfi eax, t0w, #0, #8
    add rsi, rsi, #1
    LA rdx, jr_esc
4:  ldrb t0w, [rdx]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cbz t0w, 5f
    add rdx, rdx, #2
    uxtb t0w, ecx
    uxtb t1w, eax
    cmp t0w, t1w
    b.ne 4b
    ldrb t0w, [rdx, #-1]
    bfi eax, t0w, #0, #8
    strb eax, [rdi]
    add rdi, rdi, #1
    b 1b
5:  uxtb t0w, eax                   // a line that goes on
    cmp t0w, #10
    b.eq 1b
    mov ecx, #2
    uxtb t0w, eax
    cmp t0w, #'x'
    b.eq 7f
    mov ecx, #4
    uxtb t0w, eax
    cmp t0w, #'u'
    b.eq 7f
    mov ecx, #8
    uxtb t0w, eax
    cmp t0w, #'U'
    b.eq 7f
    mov ecx, eax
    and ecx, ecx, #0xf8
    cmp ecx, #'0'
    b.eq 6f
    uxtb t0w, eax                   // (the character of a name: there is no table of them)
    cmp t0w, #'N'
    b.eq 54f
    uxtb t0w, eax
    cmp t0w, #0x80
    b.lo 55f
54:
    // BAD esc
    LA rsi, je_esc
    b jr_fail
55: mov t0w, #'\\'
    strb t0w, [rdi]
    strb eax, [rdi, #1]
    add rdi, rdi, #2
    b 1b
6:  uxtb eax, eax                   // up to three octal digits
    sub eax, eax, #'0'
    mov ecx, #2
65: ldrb edx, [rsi]
    sub edx, edx, #'0'
    cmp edx, #7
    b.hi 8f
    add eax, edx, eax, lsl #3
    add rsi, rsi, #1
    subs ecx, ecx, #1
    b.ne 65b
    b 8f
7:  mov eax, #0                     // ecx hexadecimal ones
75: ldrb edx, [rsi]
    sub r8d, edx, #48
    cmp r8d, #9
    b.ls 77f
    orr edx, edx, #0x20
    sub r8d, edx, #87
    cmp r8d, #10
    b.lo 76f
    cmp r8d, #15
    b.ls 77f
76:
    // BAD string
    LA rsi, je_string
    b jr_fail
77: lsl eax, eax, #4
    orr eax, eax, r8d
    add rsi, rsi, #1
    subs ecx, ecx, #1
    b.ne 75b
    mov t0w, #-4293853185
    cmp eax, t0w
    b.hi 76b
    mov edx, eax                    // half of a pair is no character: the text would not be UTF-8
    and edx, edx, #0xfffff800
    mov t0w, #0xd800
    cmp edx, t0w
    b.ne 8f
    // BAD esc
    LA rsi, je_esc
    b jr_fail
8:  bl utf8_put
    b 1b
9:  adrp t0, jr_h
    ldr rax, [t0, :lo12:jr_h]
    adrp t0, jt_v
    str rax, [t0, :lo12:jt_v]
    adrp t0, jr_h
    str rdi, [t0, :lo12:jr_h]
    sub rdi, rdi, rax
    adrp t0, jt_n
    str rdi, [t0, :lo12:jt_n]
    mov eax, #T_STR
    b .Ln_have
jr_esc:
    .byte 'n', 10, 't', 9, 'r', 13, 'a', 7, 'b', 8, 'f', 12, 'v', 11, '\\', '\\', '"', '"', 0x27, 0x27, 0

# What the reader is at goes to the JR_ST words at rdi, and (jr_back) comes back from there.  Clobbers rcx, rsi, rdi.
.balign 4
jr_save:
    LA rsi, jr_st
    mov ecx, #JR_ST
    REP_MOVSQ
    ret
jr_back:
    mov rsi, rdi
    LA rdi, jr_st
    mov ecx, #JR_ST
    REP_MOVSQ
    ret

# Is the token the name rsi? -> the flag Z.  Clobbers rax, rcx, rdx, rsi.
jr_nm:
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_NAME
    b.ne 9f
    adrp t0, jt_p
    ldr rdx, [t0, :lo12:jt_p]
    adrp t0, jt_n
    ldr rcx, [t0, :lo12:jt_n]
1:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    cbz rcx, 2f
    uxtb t0w, eax
    ldrb t1w, [rdx]
    cmp t0w, t1w
    b.ne 9f
    add rsi, rsi, #1
    add rdx, rdx, #1
    sub rcx, rcx, #1
    b 1b
2:  uxtb t0w, eax
    cmp t0w, #0
9:  ret

# Is it the operator edi? -> the flag Z.  Keeps every register.
jr_op:
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_OP
    b.ne 9f
    adrp t1, jt_n
    ldr t0, [t1, :lo12:jt_n]
    cmp t0, rdi
9:  ret

jr_want:
    PUSH x30
    bl jr_op
    b.eq .Ljr_next_in
    // BAD op
    LA rsi, je_op
    b jr_fail

# The end of a {% %}.
jr_wantend:
    PUSH x30
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_BE
    b.eq .Ljr_next_in
    // BAD end
    LA rsi, je_end
    b jr_fail

# A node of the kind edi, all zero but for it and its place -> rax.  Keeps the registers but rax and rcx.
jr_node:
    PUSH x30
    adrp t0, jr_free
    ldr rax, [t0, :lo12:jr_free]
    add rcx, rax, #N_SIZE
    adrp t1, jr_nend
    ldr t0, [t1, :lo12:jr_nend]
    cmp rcx, t0
    b.ls 1f
    // BAD big
    LA rsi, je_big
    b jr_fail
1:  adrp t0, jr_free
    str rcx, [t0, :lo12:jr_free]
    str edi, [rax]
    adrp t0, jt_p
    ldr rcx, [t0, :lo12:jt_p]
    adrp t1, jr_b
    ldr t0, [t1, :lo12:jr_b]
    sub rcx, rcx, t0
    str ecx, [rax, #N_POS]
    POP x30
    ret

# The name rsi, rdx its length -> rax = its record.  jr_find: 0 when there is none.  Clobbers rcx, rsi, rdi, r8, r9, r10.
jr_find:
    PUSH x30
    mov r10d, #0
    b jr_seek
# -> rax: a new one when there is none.  Clobbers rcx, rdi, r8, r9, r10.
jr_id:
    PUSH x30
    mov r10d, #1
jr_seek:
    mov r8d, #0
    mov ecx, #0
0:  cmp rcx, rdx
    b.hs 1f
    ldrb eax, [rsi, rcx]
    mov t0w, #31
    mul r8d, r8d, t0w
    add r8d, r8d, eax
    add rcx, rcx, #1
    b 0b
1:  and r8d, r8d, #(JR_IDS-1)
    LA r9, jr_ids
    add r9, r9, r8, lsl #3
    ldr rax, [r9]
2:  cbz rax, 5f
    ldr t0, [rax, #N_C]
    cmp t0, rdx
    b.ne 4f
    ldr rdi, [rax, #N_B]
    mov r8, rsi
    mov rcx, rdx
    cmp rcx, #0                     // (none: the same)
    b.eq 77f
    REPE_CMPSB
77: mov rsi, r8
    b.eq 9f
4:  ldr rax, [rax, #N_NEXT]
    b 2b
5:  cbz r10d, 9f
    // NODE K_ID
    mov edi, #K_ID
    bl jr_node
    str rsi, [rax, #N_B]
    str rdx, [rax, #N_C]
    ldr rcx, [r9]
    str rcx, [rax, #N_NEXT]
    str rax, [r9]
9:  POP x30
    ret

# The row of the table rdi for the name rsi, rdx its length -> rax = what stands behind the name there, 0 = no such row.
# Clobbers rcx, rdi, r8, r9.
jr_row:
1:  ldrb t0w, [rdi]
    cbz t0w, 8f
    mov r8d, #0
    mov r9d, #0                     // 1: differs
2:  ldrb t0w, [rdi, r8]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cbz t0w, 4f
    cmp r8, rdx
    b.hs 3f
    uxtb t0w, ecx
    ldrb t1w, [rsi, r8]
    cmp t0w, t1w
    b.eq 35f
3:  mov r9d, #1
35: add r8, r8, #1
    b 2b
4:  add rax, rdi, r8
    add rax, rax, #1
    cmp r8, rdx
    b.ne 5f
    cbz r9d, 9f
5:  add rdi, rax, #3
6:  add rdi, rdi, #1
    ldrb t0w, [rdi, #-1]
    cbnz t0w, 6b
    b 1b
8:  mov eax, #0
9:  ret

# The arguments rdi and those with a name rsi against the row rdx of a table: ends in jr_fail when they do not fit it.
jr_fit:
    PUSH x30
    mov eax, #0
1:  cbz rdi, 2f
    add eax, eax, #1
    ldr rdi, [rdi, #N_NEXT]
    b 1b
2:  ldrb ecx, [rdx, #1]
    cmp eax, ecx
    b.hs 3f
                                    // (fewer only when the others have names)
    cbz rsi, 9f
3:  ldrb ecx, [rdx, #2]
    cmp eax, ecx
    b.hi 9f
4:  cbz rsi, 8f
    ldr r8, [rsi, #N_B]
    ldr r9, [r8, #N_C]
    ldr r8, [r8, #N_B]
    add rdi, rdx, #3
5:  ldrb t0w, [rdi]
    cbz t0w, 9f
    mov ecx, #0
6:  cmp rcx, r9
    b.hs 7f
    ldrb eax, [rdi, rcx]
    ldrb t0w, [r8, rcx]
    cmp eax, t0w
    b.ne 75f
    add rcx, rcx, #1
    b 6b
7:  ldrb t0w, [rdi, rcx]
    cmp t0w, #','
    b.eq 78f
75: add rdi, rdi, #1                // to the next name of the row
    ldrb t0w, [rdi, #-1]
    cmp t0w, #','
    b.ne 75b
    b 5b
78: ldr rsi, [rsi, #N_NEXT]
    b 4b
8:  POP x30
    ret
9:
    // BAD args
    LA rsi, je_args
    b jr_fail

jr_enter:
    PUSH x30
    adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    add t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
    adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    cmp t0, #JR_DEEP
    b.hi 1f
    POP x30
    ret
1:
    // BAD deep
    LA rsi, je_deep
    b jr_fail

# ---- expressions ----------------------------------------------------------------------------------------------------------

# An expression with `if` and `else`.
jr_expr:
    PUSH x30
.Ljr_expr_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    bl jr_enter
    bl jr_or
    mov rbx, rax
1:
    // NM if
    LA rsi, jw_if
    bl jr_nm
    b.ne 9f
    bl jr_next
    bl jr_or
    mov r12, rax
    mov r13d, #0
    // NM else
    LA rsi, jw_else
    bl jr_nm
    b.ne 2f
    bl jr_next
    bl jr_expr
    mov r13, rax
2:
    // NODE K_COND
    mov edi, #K_COND
    bl jr_node
    str r12, [rax, #N_A]
    str rbx, [rax, #N_B]
    str r13, [rax, #N_C]
    mov rbx, rax
    b 1b
9:  adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    sub t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
    mov rax, rbx
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Expressions with commas between them are a tuple.  edi: the bit 0 without `if`, the bit 1 in brackets, where there may be
# none, the bit 2
# in a `for`, where `recursive` ends it, too.
jr_tuple:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12d, edi
    bl jr_tend
    b.ne 1f
    tbnz r12d, #1, 0f
    // BAD expr
    LA rsi, je_expr
    b jr_fail
0:
    // NODE K_TUPLE
    mov edi, #K_TUPLE
    bl jr_node
    b 9f
1:  bl .Lt_one
    mov rbx, rax
    // OP ','
    mov edi, #','
    bl jr_op
    mov rax, rbx
    b.ne 9f
    // NODE K_TUPLE
    mov edi, #K_TUPLE
    bl jr_node
    str rbx, [rax, #N_A]
    add r13, rbx, #N_NEXT
    mov rbx, rax
2:
    // OP ','
    mov edi, #','
    bl jr_op
    b.ne 8f
    bl jr_next
    bl jr_tend
    b.eq 8f
    bl .Lt_one
    str rax, [r13]
    add r13, rax, #N_NEXT
    b 2b
8:  mov rax, rbx
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Lt_one:
    tst r12d, #1
    b.eq jr_expr
    b jr_or
jr_tend:
                                    // is this where a tuple ends? -> the flag Z
    PUSH x30
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_VE
    b.eq 9f
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_BE
    b.eq 9f
    // OP ')'
    mov edi, #')'
    bl jr_op
    b.eq 9f
    tbz r12d, #2, 8f
    // NM recursive
    LA rsi, jw_recursive
    bl jr_nm
    POP x30
    ret
8:  cmp sp, #0
9:  POP x30
    ret


jr_or:
    PUSH x30
    PUSH rbx
    bl jr_and
    mov rbx, rax
1:
    // NM or
    LA rsi, jw_or
    bl jr_nm
    b.ne 9f
    // LEFT K_OR, jr_and
    bl jr_next
    bl jr_and
    mov rdx, rax
    mov edi, #K_OR
    bl jr_node
    str rbx, [rax, #N_A]
    str rdx, [rax, #N_B]
    mov rbx, rax
    b 1b
9:  mov rax, rbx
    POP rbx
    POP x30
    ret

jr_and:
    PUSH x30
    PUSH rbx
    bl jr_not
    mov rbx, rax
1:
    // NM and
    LA rsi, jw_and
    bl jr_nm
    b.ne 9f
    // LEFT K_AND, jr_not
    bl jr_next
    bl jr_not
    mov rdx, rax
    mov edi, #K_AND
    bl jr_node
    str rbx, [rax, #N_A]
    str rdx, [rax, #N_B]
    mov rbx, rax
    b 1b
9:  mov rax, rbx
    POP rbx
    POP x30
    ret

jr_not:
    PUSH x30
    // NM not
    LA rsi, jw_not
    bl jr_nm
    b.ne jr_cmp
    bl jr_enter
    bl jr_next
    bl jr_not
    mov rdx, rax
    // NODE K_NOT
    mov edi, #K_NOT
    bl jr_node
    str rdx, [rax, #N_A]
    adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    sub t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
    POP x30
    ret

jr_cmp:
    PUSH rbx
    PUSH r12
    PUSH r13
    sub sp, sp, #80
    bl jr_add
    mov rbx, rax
    mov r13d, #0                    // where the next operand is hung
1:  mov r12d, #CO_IN
    // NM in
    LA rsi, jw_in
    bl jr_nm
    b.eq 3f
    // NM not
    LA rsi, jw_not
    bl jr_nm
    b.ne 2f
    mov rdi, sp                     // `not in`, or a `not` that belongs to something else
    bl jr_save
    bl jr_next
    mov r12d, #CO_NIN
    // NM in
    LA rsi, jw_in
    bl jr_nm
    b.eq 3f
    mov rdi, sp
    bl jr_back
    b 9f
2:  mov r12d, #CO_EQ
    // OP OP_EQ
    mov edi, #OP_EQ
    bl jr_op
    b.eq 3f
    mov r12d, #CO_NE
    // OP OP_NE
    mov edi, #OP_NE
    bl jr_op
    b.eq 3f
    mov r12d, #CO_LT
    // OP '<'
    mov edi, #'<'
    bl jr_op
    b.eq 3f
    mov r12d, #CO_LE
    // OP OP_LE
    mov edi, #OP_LE
    bl jr_op
    b.eq 3f
    mov r12d, #CO_GT
    // OP '>'
    mov edi, #'>'
    bl jr_op
    b.eq 3f
    mov r12d, #CO_GE
    // OP OP_GE
    mov edi, #OP_GE
    bl jr_op
    b.ne 9f
3:  bl jr_next
    bl jr_add
    mov rdx, rax
    // NODE K_OPND
    mov edi, #K_OPND
    bl jr_node
    str rdx, [rax, #N_A]
    str r12, [rax, #N_D]
    cbnz r13, 4f
    mov rdx, rax
    // NODE K_CMP
    mov edi, #K_CMP
    bl jr_node
    str rbx, [rax, #N_A]
    add r13, rax, #N_B
    mov rbx, rax
    mov rax, rdx
4:  str rax, [r13]
    add r13, rax, #N_NEXT
    b 1b
9:  mov rax, rbx
    add sp, sp, #80
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

jr_add:
    PUSH x30
    PUSH rbx
    bl jr_cat
    mov rbx, rax
1:
    // OP '+'
    mov edi, #'+'
    bl jr_op
    b.ne 2f
    // LEFT K_ADD, jr_cat
    bl jr_next
    bl jr_cat
    mov rdx, rax
    mov edi, #K_ADD
    bl jr_node
    str rbx, [rax, #N_A]
    str rdx, [rax, #N_B]
    mov rbx, rax
    b 1b
2:
    // OP '-'
    mov edi, #'-'
    bl jr_op
    b.ne 9f
    // LEFT K_SUB, jr_cat
    bl jr_next
    bl jr_cat
    mov rdx, rax
    mov edi, #K_SUB
    bl jr_node
    str rbx, [rax, #N_A]
    str rdx, [rax, #N_B]
    mov rbx, rax
    b 1b
9:  mov rax, rbx
    POP rbx
    POP x30
    ret

jr_cat:
    PUSH x30
    PUSH rbx
    PUSH r13
    bl jr_mul
    mov rbx, rax
    // OP '~'
    mov edi, #'~'
    bl jr_op
    b.ne 9f
    // NODE K_CAT
    mov edi, #K_CAT
    bl jr_node
    str rbx, [rax, #N_A]
    add r13, rbx, #N_NEXT
    mov rbx, rax
1:
    // OP '~'
    mov edi, #'~'
    bl jr_op
    b.ne 9f
    bl jr_next
    bl jr_mul
    str rax, [r13]
    add r13, rax, #N_NEXT
    b 1b
9:  mov rax, rbx
    POP r13
    POP rbx
    POP x30
    ret

jr_mul:
    PUSH x30
    PUSH rbx
    mov edi, #1
    bl jr_unary
    mov rbx, rax
1:
    // OP '*'
    mov edi, #'*'
    bl jr_op
    b.ne 2f
    // LEFT K_MUL, jr_un1
    bl jr_next
    bl jr_un1
    mov rdx, rax
    mov edi, #K_MUL
    bl jr_node
    str rbx, [rax, #N_A]
    str rdx, [rax, #N_B]
    mov rbx, rax
    b 1b
2:
    // OP OP_FDIV
    mov edi, #OP_FDIV
    bl jr_op
    b.ne 3f
    // LEFT K_FDIV, jr_un1
    bl jr_next
    bl jr_un1
    mov rdx, rax
    mov edi, #K_FDIV
    bl jr_node
    str rbx, [rax, #N_A]
    str rdx, [rax, #N_B]
    mov rbx, rax
    b 1b
3:
    // OP '%'
    mov edi, #'%'
    bl jr_op
    b.ne 4f
    // LEFT K_MOD, jr_un1
    bl jr_next
    bl jr_un1
    mov rdx, rax
    mov edi, #K_MOD
    bl jr_node
    str rbx, [rax, #N_A]
    str rdx, [rax, #N_B]
    mov rbx, rax
    b 1b
4:
    // OP '/'
    mov edi, #'/'
    bl jr_op
    b.eq 5f
    // OP OP_POW
    mov edi, #OP_POW
    bl jr_op
    b.ne 9f
5:
    // BAD pow
    LA rsi, je_pow
    b jr_fail
9:  mov rax, rbx
    POP rbx
    POP x30
    ret

# edi = 1: with the filters and tests behind it.
jr_un1:
    mov edi, #1
jr_unary:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov r12d, edi
    mov ebx, #K_NEG
    // OP '-'
    mov edi, #'-'
    bl jr_op
    b.eq 1f
    mov ebx, #K_POS
    // OP '+'
    mov edi, #'+'
    bl jr_op
    b.eq 1f
    bl jr_prim
    b 2f
1:  bl jr_enter
    bl jr_next
    mov edi, #0
    bl jr_unary
    mov rdx, rax
    // NODE ebx
    mov edi, ebx
    bl jr_node
    str rdx, [rax, #N_A]
    adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    sub t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
2:  mov rdi, rax
    bl jr_post
    cbz r12d, 9f
    mov rdi, rax
    bl jr_filt
9:  POP r12
    POP rbx
    POP x30
    ret

jr_const:
                                    // a constant of the tag rdx, the payload r8, and the next token
    PUSH x30
.Ljr_const_in:
    // NODE K_CONST
    mov edi, #K_CONST
    bl jr_node
    str rdx, [rax, #N_T]
    str r8, [rax, #N_P]
    PUSH rax
    bl jr_next
    POP rax
    POP x30
    ret

jr_prim:
    PUSH x30
    adrp t0, jt_k
    ldr eax, [t0, :lo12:jt_k]
    cmp eax, #T_NAME
    b.eq 1f
    cmp eax, #T_STR
    b.eq 4f
    mov edx, #V_INT
    adrp t0, jt_v
    ldr r8, [t0, :lo12:jt_v]
    cmp eax, #T_INT
    b.eq .Ljr_const_in
    adrp t0, jt_n
    ldr rdx, [t0, :lo12:jt_n]
    cmp eax, #T_NUM
    b.eq 3f
    cmp eax, #T_OP
    b.ne 0f
    cmp edx, #'('
    b.eq .Lp_round
    cmp edx, #'['
    b.eq .Lp_list
    cmp edx, #'{'
    b.eq .Lp_dict
0:
    // BAD expr
    LA rsi, je_expr
    b jr_fail
1:  mov edi, #V_BOOL
    mov r8d, #1
    // NM true
    LA rsi, jw_true
    bl jr_nm
    b.eq 2f
    // NM True
    LA rsi, jw_True
    bl jr_nm
    b.eq 2f
    mov r8d, #0
    // NM false
    LA rsi, jw_false
    bl jr_nm
    b.eq 2f
    // NM False
    LA rsi, jw_False
    bl jr_nm
    b.eq 2f
    mov edi, #V_NONE
    // NM none
    LA rsi, jw_none
    bl jr_nm
    b.eq 2f
    // NM None
    LA rsi, jw_None
    bl jr_nm
    b.eq 2f
    adrp t0, jt_p
    ldr rsi, [t0, :lo12:jt_p]
    adrp t0, jt_n
    ldr rdx, [t0, :lo12:jt_n]
    bl jr_id
    mov rdx, rax
    // NODE K_NAME
    mov edi, #K_NAME
    bl jr_node
    str rdx, [rax, #N_A]
    PUSH rax
    bl jr_next
    POP rax
    POP x30
    ret
2:  mov edx, edi
    b .Ljr_const_in
# The double, then the letters and a zero, among the strings: at least three letters, so at most four times as much.
3:  adrp t0, jt_p
    ldr rsi, [t0, :lo12:jt_p]
    adrp t0, jr_h
    ldr rdi, [t0, :lo12:jr_h]
    add rdi, rdi, #8
    mov r8, rdi
35: ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #'_'
    b.eq 36f
    strb eax, [rdi]
    add rdi, rdi, #1
36: subs rdx, rdx, #1
    b.ne 35b
    adrp t0, jr_h
    str rdi, [t0, :lo12:jr_h]
    sub rdi, rdi, r8
    lsl rdi, rdi, #8
    orr rdi, rdi, #V_NUM
    PUSH rdi
    PUSH r8
    adrp t0, jr_h
    ldr rdi, [t0, :lo12:jr_h]
    strb wzr, [rdi]
    adrp t1, jr_h
    ldr t0, [t1, :lo12:jr_h]
    add t0, t0, #1
    adrp t2, jr_h
    str t0, [t2, :lo12:jr_h]
    mov rsi, r8
    bl js_num
    POP r8
    POP rdx
    str d0, [r8, #-8]
    b .Ljr_const_in
4:  PUSH rbx                        // strings one behind the other are one; they are decoded one behind the other
    // NODE K_CONST
    mov edi, #K_CONST
    bl jr_node
    mov rbx, rax
    adrp t0, jt_v
    ldr rax, [t0, :lo12:jt_v]
    str rax, [rbx, #N_P]
5:  adrp t0, jt_n
    ldr rax, [t0, :lo12:jt_n]
    ldr t0, [rbx, #N_T]
    add t0, t0, rax
    str t0, [rbx, #N_T]
    bl jr_next
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_STR
    b.eq 5b
    ldr rax, [rbx, #N_T]
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    str rax, [rbx, #N_T]
    mov rax, rbx
    POP rbx
    POP x30
    ret

.Lp_round:
    bl jr_enter
    bl jr_next
    mov edi, #2
    bl jr_tuple
    PUSH rax
    // WANT ')'
    mov edi, #')'
    bl jr_want
    POP rax
    adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    sub t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
    POP x30
    ret

.Lp_list:
    PUSH rbx
    PUSH r13
    bl jr_enter
    // NODE K_LIST
    mov edi, #K_LIST
    bl jr_node
    mov rbx, rax
    add r13, rbx, #N_A
    bl jr_next
1:
    // OP ']'
    mov edi, #']'
    bl jr_op
    b.eq 2f
    bl jr_expr
    str rax, [r13]
    add r13, rax, #N_NEXT
    // OP ']'
    mov edi, #']'
    bl jr_op
    b.eq 2f
    // WANT ','
    mov edi, #','
    bl jr_want
    b 1b
2:  bl jr_next
    b .Lp_out

.Lp_dict:
    PUSH rbx
    PUSH r13
    bl jr_enter
    // NODE K_DICT
    mov edi, #K_DICT
    bl jr_node
    mov rbx, rax
    add r13, rbx, #N_A
    bl jr_next
1:
    // OP '}'
    mov edi, #'}'
    bl jr_op
    b.eq 2f
    // NODE K_PAIR
    mov edi, #K_PAIR
    bl jr_node
    str rax, [r13]
    add r13, rax, #N_NEXT
    PUSH rax
    bl jr_expr
    POP rcx
    str rax, [rcx, #N_A]
    PUSH rcx
    // WANT ':'
    mov edi, #':'
    bl jr_want
    bl jr_expr
    POP rcx
    str rax, [rcx, #N_B]
    // OP '}'
    mov edi, #'}'
    bl jr_op
    b.eq 2f
    // WANT ','
    mov edi, #','
    bl jr_want
    b 1b
2:  bl jr_next
.Lp_out:
    adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    sub t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
    mov rax, rbx
    POP r13
    POP rbx
    POP x30
    ret

# What stands behind the expression rdi: members, indices, calls.
jr_post:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov rbx, rdi
1:
    // OP '.'
    mov edi, #'.'
    bl jr_op
    b.ne 3f
    bl jr_next
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_NAME
    b.ne 2f
    // NODE K_ATTR
    mov edi, #K_ATTR
    bl jr_node
    str rbx, [rax, #N_A]
    mov rbx, rax
    adrp t0, jt_p
    ldr rcx, [t0, :lo12:jt_p]
    str rcx, [rbx, #N_B]
    adrp t0, jt_n
    ldr rcx, [t0, :lo12:jt_n]
    str rcx, [rbx, #N_C]
    bl jr_next
    b 1b
2:  adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_INT
    b.eq 25f
    // BAD name
    LA rsi, je_name
    b jr_fail
25: mov edx, #V_INT
    adrp t0, jt_v
    ldr r8, [t0, :lo12:jt_v]
    bl jr_const
    mov r12, rax
    b 5f
3:
    // OP '['
    mov edi, #'['
    bl jr_op
    b.ne 6f
    bl jr_next
    bl jr_sub
    mov r12, rax
    // WANT ']'
    mov edi, #']'
    bl jr_want
5:
    // NODE K_ITEM
    mov edi, #K_ITEM
    bl jr_node
    str rbx, [rax, #N_A]
    str r12, [rax, #N_B]
    mov rbx, rax
    b 1b
6:
    // OP '('
    mov edi, #'('
    bl jr_op
    b.ne 9f
    mov rdi, rbx
    bl jr_call
    mov rbx, rax
    b 1b
9:  mov rax, rbx
    POP r12
    POP rbx
    POP x30
    ret

# An index, or a slice.
jr_sub:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov r12d, #0
    // OP ':'
    mov edi, #':'
    bl jr_op
    b.eq 1f
    bl jr_expr
    mov r12, rax
    // OP ':'
    mov edi, #':'
    bl jr_op
    mov rax, r12
    b.ne 9f
1:
    // NODE K_SLICE
    mov edi, #K_SLICE
    bl jr_node
    mov rbx, rax
    str r12, [rbx, #N_A]
    bl jr_next
    bl 3f
    str rax, [rbx, #N_B]
    // OP ':'
    mov edi, #':'
    bl jr_op
    b.ne 2f
    bl jr_next
    bl 3f
    str rax, [rbx, #N_C]
2:  mov rax, rbx
9:  POP r12
    POP rbx
    POP x30
    ret
3:  PUSH x30
    mov eax, #0                     // the expression that stands here, or none
    // OP ':'
    mov edi, #':'
    bl jr_op
    b.eq 4f
    // OP ']'
    mov edi, #']'
    bl jr_op
    b.eq 4f
    b .Ljr_expr_in
4:  POP x30
    ret

# The call of rdi; the token is its bracket.
jr_call:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov rbx, rdi
    bl jr_args
    mov r12, rax
    mov rsi, rdx
    // NODE K_CALL
    mov edi, #K_CALL
    bl jr_node
    str rbx, [rax, #N_A]
    str r12, [rax, #N_B]
    str rsi, [rax, #N_C]
    ldr t0w, [rbx]
    cmp t0w, #K_ATTR
    b.ne 9f
    PUSH rax
    PUSH rsi
    ldr rsi, [rbx, #N_B]
    ldr rdx, [rbx, #N_C]
    LA rdi, jr_meths
    bl jr_row
    cbnz rax, 1f
    // BAD meth
    LA rsi, je_meth
    b jr_fail
1:  mov rdx, rax
    POP rsi
    mov rdi, r12
    bl jr_fit
    POP rax
    ldrb ecx, [rdx]
    str rcx, [rax, #N_D]
9:  POP r12
    POP rbx
    POP x30
    ret

# ( arguments ) -> rax = the list of them, rdx = the list of K_KW.
jr_args:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #96
    bl jr_enter
    mov eax, #0
    str rax, [sp, #(JR_ST*8)]       // the heads of the two lists
    str rax, [sp, #(JR_ST*8+8)]
    add r13, sp, #(JR_ST*8)
    add r14, sp, #(JR_ST*8+8)
    bl jr_next
1:
    // OP ')'
    mov edi, #')'
    bl jr_op
    b.eq 8f
    // OP '*'
    mov edi, #'*'
    bl jr_op
    b.eq 2f
    // OP OP_POW
    mov edi, #OP_POW
    bl jr_op
    b.ne 3f
2:
    // BAD star
    LA rsi, je_star
    b jr_fail
3:  adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_NAME
    b.ne 5f
    adrp t0, jt_p
    ldr r12, [t0, :lo12:jt_p]
    adrp t0, jt_n
    ldr r15, [t0, :lo12:jt_n]
    mov rdi, sp
    bl jr_save
    bl jr_next
    // OP '='
    mov edi, #'='
    bl jr_op
    b.eq 4f
    mov rdi, sp
    bl jr_back
    b 5f
4:  bl jr_next
    bl jr_expr
    mov rbx, rax
    mov rsi, r12
    mov rdx, r15
    bl jr_id
    mov rdx, rax
    // NODE K_KW
    mov edi, #K_KW
    bl jr_node
    str rbx, [rax, #N_A]
    str rdx, [rax, #N_B]
    str rax, [r14]
    add r14, rax, #N_NEXT
    b 6f
5:  bl jr_expr
    str rax, [r13]
    add r13, rax, #N_NEXT
6:
    // OP ')'
    mov edi, #')'
    bl jr_op
    b.eq 8f
    // WANT ','
    mov edi, #','
    bl jr_want
    b 1b
8:  bl jr_next
    adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    sub t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
    ldr rax, [sp, #(JR_ST*8)]
    ldr rdx, [sp, #(JR_ST*8+8)]
    add sp, sp, #96
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The filters and tests behind the expression rdi.
jr_filt:
    PUSH x30
    PUSH rbx
    mov rbx, rdi
1:
    // OP '|'
    mov edi, #'|'
    bl jr_op
    b.ne 2f
    bl jr_next
    mov rdi, rbx
    bl jr_fone
    mov rbx, rax
    b 1b
2:
    // NM is
    LA rsi, jw_is
    bl jr_nm
    b.ne 3f
    mov rdi, rbx
    bl jr_test
    mov rbx, rax
    b 1b
3:
    // OP '('
    mov edi, #'('
    bl jr_op
    b.ne 9f
    mov rdi, rbx
    bl jr_call
    mov rbx, rax
    b 1b
9:  mov rax, rbx
    POP rbx
    POP x30
    ret

# The filter whose name is the token, of rdi.
jr_fone:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov rbx, rdi
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_NAME
    b.eq 1f
    // BAD name
    LA rsi, je_name
    b jr_fail
1:  LA rdi, jr_filts
    adrp t0, jt_p
    ldr rsi, [t0, :lo12:jt_p]
    adrp t0, jt_n
    ldr rdx, [t0, :lo12:jt_n]
    bl jr_row
    cbnz rax, 2f
    // BAD filt
    LA rsi, je_filt
    b jr_fail
2:  mov r12, rax
    // NODE K_FILT
    mov edi, #K_FILT
    bl jr_node
    str rbx, [rax, #N_A]
    mov rbx, rax
    ldrb eax, [r12]
    str rax, [rbx, #N_B]
    bl jr_next
    mov eax, #0
    mov edx, #0
    // OP '('
    mov edi, #'('
    bl jr_op
    b.ne 3f
    bl jr_args
3:  str rax, [rbx, #N_C]
    str rdx, [rbx, #N_D]
    mov rdi, rax
    mov rsi, rdx
    mov rdx, r12
    bl jr_fit
    mov rax, rbx
    POP r12
    POP rbx
    POP x30
    ret

# The test of rdi; the token is `is`.
jr_test:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rdi
    bl jr_next
    mov r13d, #0
    // NM not
    LA rsi, jw_not
    bl jr_nm
    b.ne 1f
    mov r13d, #1
    bl jr_next
1:  adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_NAME
    b.eq 2f
    // BAD name
    LA rsi, je_name
    b jr_fail
2:  LA rdi, jr_tests
    adrp t0, jt_p
    ldr rsi, [t0, :lo12:jt_p]
    adrp t0, jt_n
    ldr rdx, [t0, :lo12:jt_n]
    bl jr_row
    cbnz rax, 3f
    // BAD test
    LA rsi, je_test
    b jr_fail
3:  mov r12, rax
    // NODE K_TEST
    mov edi, #K_TEST
    bl jr_node
    str rbx, [rax, #N_A]
    mov rbx, rax
    ldrb eax, [r12]
    str rax, [rbx, #N_B]
    bl jr_next
    mov eax, #0
    mov edx, #0
    // OP '('
    mov edi, #'('
    bl jr_op
    b.ne 4f
    bl jr_args
    b 6f
4:  adrp t0, jt_k
    ldr ecx, [t0, :lo12:jt_k]
    cmp ecx, #T_NAME
    b.lo 6f
    b.hi 5f
    // NM else  // an argument without brackets
    LA rsi, jw_else
    bl jr_nm
    b.eq 55f
    // NM or
    LA rsi, jw_or
    bl jr_nm
    b.eq 55f
    // NM and
    LA rsi, jw_and
    bl jr_nm
    b.eq 55f
    b 52f
5:  cmp ecx, #T_OP
    b.ne 52f
    // OP '['
    mov edi, #'['
    bl jr_op
    b.eq 52f
    // OP '{'
    mov edi, #'{'
    bl jr_op
    b.ne 55f
52: bl jr_prim
    mov rdi, rax
    bl jr_post
    mov edx, #0
    b 6f
55: mov eax, #0
    mov edx, #0
6:  str rax, [rbx, #N_C]
    mov rdi, rax
    mov rsi, rdx
    mov rdx, r12
    bl jr_fit
    cbz r13d, 9f
    // NODE K_NOT
    mov edi, #K_NOT
    bl jr_node
    str rbx, [rax, #N_A]
    mov rbx, rax
9:  mov rax, rbx
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# ---- statements -----------------------------------------------------------------------------------------------------------

# Statements up to a tag that ends or divides a block (the token is then its word), or the end of the text -> rax = the list.
jr_body:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    bl jr_enter
    mov r12d, #0                    // the first,
    mov r13d, #0                    // the last
1:  adrp t0, jt_k
    ldr eax, [t0, :lo12:jt_k]
    cbz eax, 9f
    cmp eax, #T_DATA
    b.ne 2f
    // NODE S_DATA
    mov edi, #S_DATA
    bl jr_node
    mov rbx, rax
    adrp t0, jt_n
    ldr rax, [t0, :lo12:jt_n]
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    str rax, [rbx, #N_T]
    adrp t0, jt_p
    ldr rax, [t0, :lo12:jt_p]
    str rax, [rbx, #N_P]
    bl jr_next
    b 8f
2:  cmp eax, #T_VB
    b.ne 4f
    // NODE S_OUT
    mov edi, #S_OUT
    bl jr_node
    mov rbx, rax
    bl jr_next
    mov edi, #0
    bl jr_tuple
    str rax, [rbx, #N_A]
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_VE
    b.eq 3f
    // BAD end
    LA rsi, je_end
    b jr_fail
3:  bl jr_next
    b 8f
4:  bl jr_next                      // T_BB
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_NAME
    b.eq 5f
    // BAD name
    LA rsi, je_name
    b jr_fail
5:  adrp t0, jt_p                   // end..., else, elif: for the block around this
    ldr rcx, [t0, :lo12:jt_p]
    ldrh t0w, [rcx]                 // "en"
    mov t1w, #0x6e65
    cmp t0w, t1w
    b.ne 6f
    ldrb t0w, [rcx, #2]
    cmp t0w, #'d'
    b.eq 9f
6:
    // NM else
    LA rsi, jw_else
    bl jr_nm
    b.eq 9f
    // NM elif
    LA rsi, jw_elif
    bl jr_nm
    b.eq 9f
    bl jr_stmt
    mov rbx, rax
    bl jr_wantend
8:  cbnz r13, 85f
    mov r12, rbx
    b 86f
85: str rbx, [r13, #N_NEXT]
86: mov r13, rbx
    b 1b
9:  adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    sub t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
    mov rax, r12
    POP r13
    POP r12
    POP rbx
    POP x30
    ret


# The statement whose word is the token -> rax; the token behind it is the end of its tag.
jr_stmt:
    PUSH x30
    PUSH rbx
    // NODE 0
    mov edi, #0
    bl jr_node
    mov rbx, rax
    // NM if
    LA rsi, jw_if
    bl jr_nm
    b.eq .Ls_if
    // NM for
    LA rsi, jw_for
    bl jr_nm
    b.eq .Ls_for
    // NM set
    LA rsi, jw_set
    bl jr_nm
    b.eq .Ls_set
    // NM macro
    LA rsi, jw_macro
    bl jr_nm
    b.eq .Ls_macro
    // NM filter
    LA rsi, jw_filter
    bl jr_nm
    b.eq .Ls_filter
    // NM gen
    LA rsi, jw_gen
    bl jr_nm
    b.eq .Ls_gen
    mov t0w, #S_BREAK
    str t0w, [rbx]
    // NM break
    LA rsi, jw_break
    bl jr_nm
    b.eq 1f
    mov t0w, #S_CONT
    str t0w, [rbx]
    // NM continue
    LA rsi, jw_continue
    bl jr_nm
    b.eq 1f
    // BAD stmt
    LA rsi, je_stmt
    b jr_fail
1:  adrp t1, jr_loops
    ldr t0, [t1, :lo12:jr_loops]
    cbnz t0, 2f
    // BAD loop
    LA rsi, je_loop
    b jr_fail
2:  bl jr_next
.Ls_done:
    mov rax, rbx
    POP rbx
    POP x30
    ret

.Ls_if:
    bl .Ls_cond
    b .Ls_done
.Ls_cond:
                                    // the condition and what hangs on it, up to and with endif, into the node rbx
    PUSH x30
    mov t0w, #S_IF
    str t0w, [rbx]
    bl jr_enter
    bl jr_next
    mov edi, #1
    bl jr_tuple
    str rax, [rbx, #N_A]
    bl jr_wantend
    bl jr_body
    str rax, [rbx, #N_B]
    // NM elif
    LA rsi, jw_elif
    bl jr_nm
    b.ne 1f
    // NODE S_IF
    mov edi, #S_IF
    bl jr_node
    str rax, [rbx, #N_C]
    PUSH rbx
    mov rbx, rax
    bl .Ls_cond
    POP rbx
    b 3f
1:
    // NM else
    LA rsi, jw_else
    bl jr_nm
    b.ne 2f
    bl jr_next
    bl jr_wantend
    bl jr_body
    str rax, [rbx, #N_C]
2:
    // CLOSE endif
    LA rsi, jw_endif
    bl jr_nm
    b.eq 99f
    LA rsi, je_block
    b jr_fail
99: bl jr_next
3:  adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    sub t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
    POP x30
    ret

.Ls_for:
    mov t0w, #S_FOR
    str t0w, [rbx]
    bl jr_next
    mov edi, #0
    bl jr_target
    str rax, [rbx, #N_A]
    // NM in
    LA rsi, jw_in
    bl jr_nm
    b.eq 1f
    // BAD name
    LA rsi, je_name
    b jr_fail
1:  bl jr_next
    mov edi, #5
    bl jr_tuple
    str rax, [rbx, #N_B]
    // NM if
    LA rsi, jw_if
    bl jr_nm
    b.ne 2f
    bl jr_next
    bl jr_expr
    str rax, [rbx, #N_T]
2:
    // NM recursive
    LA rsi, jw_recursive
    bl jr_nm
    b.ne 3f
    // BAD rec
    LA rsi, je_rec
    b jr_fail
3:  bl jr_wantend
    adrp t1, jr_loops
    ldr t0, [t1, :lo12:jr_loops]
    add t0, t0, #1
    adrp t2, jr_loops
    str t0, [t2, :lo12:jr_loops]
    bl jr_body
    adrp t1, jr_loops
    ldr t0, [t1, :lo12:jr_loops]
    sub t0, t0, #1
    adrp t2, jr_loops
    str t0, [t2, :lo12:jr_loops]
    str rax, [rbx, #N_C]
    // NM else
    LA rsi, jw_else
    bl jr_nm
    b.ne 4f
    bl jr_next
    bl jr_wantend
    bl jr_body
    str rax, [rbx, #N_D]
4:
    // CLOSE endfor
    LA rsi, jw_endfor
    bl jr_nm
    b.eq 99f
    LA rsi, je_block
    b jr_fail
99: bl jr_next
    b .Ls_done

.Ls_set:
    mov t0w, #S_SET
    str t0w, [rbx]
    bl jr_next
    mov edi, #1
    bl jr_target
    str rax, [rbx, #N_A]
    // OP '='
    mov edi, #'='
    bl jr_op
    b.ne 1f
    bl jr_next
    mov edi, #0
    bl jr_tuple
    str rax, [rbx, #N_B]
    b .Ls_done
1:  mov t0w, #S_SETB
    str t0w, [rbx]
    // OP '|'
    mov edi, #'|'
    bl jr_op
    b.ne 2f
    // NODE K_CAPT
    mov edi, #K_CAPT
    bl jr_node
    mov rdi, rax
    bl jr_filt
    str rax, [rbx, #N_B]
2:  bl jr_wantend
    bl jr_body
    str rax, [rbx, #N_C]
    // CLOSE endset
    LA rsi, jw_endset
    bl jr_nm
    b.eq 99f
    LA rsi, je_block
    b jr_fail
99: bl jr_next
    b .Ls_done

.Ls_filter:
    mov t0w, #S_FILB
    str t0w, [rbx]
    bl jr_next
    // NODE K_CAPT
    mov edi, #K_CAPT
    bl jr_node
    mov rdi, rax
    bl jr_fone
    mov rdi, rax
    bl jr_filt
    str rax, [rbx, #N_B]
    bl jr_wantend
    bl jr_body
    str rax, [rbx, #N_C]
    // CLOSE endfilter
    LA rsi, jw_endfilter
    bl jr_nm
    b.eq 99f
    LA rsi, je_block
    b jr_fail
99: bl jr_next
    b .Ls_done

.Ls_gen:
    mov t0w, #S_BODY
    str t0w, [rbx]
    bl jr_next
    bl jr_wantend
    bl jr_body
    str rax, [rbx, #N_C]
    // CLOSE endgen
    LA rsi, jw_endgen
    bl jr_nm
    b.eq 99f
    LA rsi, je_block
    b jr_fail
99: bl jr_next
    b .Ls_done

.Ls_macro:
    mov t0w, #S_MACRO
    str t0w, [rbx]
    PUSH r13
    adrp t1, jr_loops
    ldr t0, [t1, :lo12:jr_loops]
    PUSH t0
    bl jr_next
    bl jr_word
    str rax, [rbx, #N_A]
    add r13, rbx, #N_B
    // WANT '('
    mov edi, #'('
    bl jr_want
1:
    // OP ')'
    mov edi, #')'
    bl jr_op
    b.eq 3f
    bl jr_word
    ldr rdx, [rbx, #N_B]
11: cbz rdx, 13f
    ldr t0, [rdx, #N_A]
    cmp t0, rax
    b.ne 12f
    // BAD twice
    LA rsi, je_twice
    b jr_fail
12: ldr rdx, [rdx, #N_NEXT]
    b 11b
13: mov rdx, rax
    // NODE K_PARAM
    mov edi, #K_PARAM
    bl jr_node
    str rdx, [rax, #N_A]
    str rax, [r13]
    add r13, rax, #N_NEXT
    // OP '='
    mov edi, #'='
    bl jr_op
    b.ne 2f
    bl jr_next
    bl jr_expr
    str rax, [r13, #(N_B-N_NEXT)]
2:
    // OP ')'
    mov edi, #')'
    bl jr_op
    b.eq 3f
    // WANT ','
    mov edi, #','
    bl jr_want
    b 1b
3:  bl jr_next
    bl jr_wantend
    adrp t0, jr_loops
    str xzr, [t0, :lo12:jr_loops]
    bl jr_body
    str rax, [rbx, #N_C]
    POP t0
    adrp t1, jr_loops
    str t0, [t1, :lo12:jr_loops]
    POP r13
    // CLOSE endmacro
    LA rsi, jw_endmacro
    bl jr_nm
    b.eq 99f
    LA rsi, je_block
    b jr_fail
99: bl jr_next
    b .Ls_done

# A name -> rax = its record, and the next token.
jr_word:
    PUSH x30
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_NAME
    b.eq 1f
    // BAD name
    LA rsi, je_name
    b jr_fail
1:  adrp t0, jt_p
    ldr rsi, [t0, :lo12:jt_p]
    adrp t0, jt_n
    ldr rdx, [t0, :lo12:jt_n]
    bl jr_id
    PUSH rax
    bl jr_next
    POP rax
    POP x30
    ret

# What is assigned to: a name, names with commas (also in brackets), or with edi = 1 the member of a namespace.
jr_target:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12d, edi
    bl 5f
    mov rbx, rax
    // OP ','
    mov edi, #','
    bl jr_op
    mov rax, rbx
    b.ne 9f
    // NODE K_TUPLE
    mov edi, #K_TUPLE
    bl jr_node
    str rbx, [rax, #N_A]
    add r13, rbx, #N_NEXT
    mov rbx, rax
1:
    // OP ','
    mov edi, #','
    bl jr_op
    b.ne 8f
    bl jr_next
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_NAME
    b.ne 8f
    // NM in
    LA rsi, jw_in
    bl jr_nm
    b.eq 8f
    bl 5f
    str rax, [r13]
    add r13, rax, #N_NEXT
    b 1b
8:  mov rax, rbx
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret
5:  PUSH x30
    // OP '('  // one of them
    mov edi, #'('
    bl jr_op
    b.ne 6f
    bl jr_enter
    bl jr_next
    mov edi, r12d
    bl jr_target
    PUSH rax
    // WANT ')'
    mov edi, #')'
    bl jr_want
    POP rax
    adrp t1, jr_deep
    ldr t0, [t1, :lo12:jr_deep]
    sub t0, t0, #1
    adrp t2, jr_deep
    str t0, [t2, :lo12:jr_deep]
    POP x30
    ret
6:  bl jr_word
    mov rdx, rax
    // NODE K_NAME
    mov edi, #K_NAME
    bl jr_node
    str rdx, [rax, #N_A]
    cbz r12d, 7f
    // OP '.'
    mov edi, #'.'
    bl jr_op
    b.ne 7f
    PUSH rax
    bl jr_next
    POP rax
    adrp t1, jt_k
    ldr t0w, [t1, :lo12:jt_k]
    cmp t0w, #T_NAME
    b.eq 65f
    // BAD name
    LA rsi, je_name
    b jr_fail
65: mov t0w, #K_NSREF
    str t0w, [rax]
    adrp t0, jt_p
    ldr rcx, [t0, :lo12:jt_p]
    str rcx, [rax, #N_B]
    adrp t0, jt_n
    ldr rcx, [t0, :lo12:jt_n]
    str rcx, [rax, #N_C]
    PUSH rax
    bl jr_next
    POP rax
7:  POP x30
    ret
