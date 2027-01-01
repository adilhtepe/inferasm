# AArch64.  Written by tools/a64/port.py from src/zzzjwalk.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The walker of chat templates (D154): the nodes of zzzjread.s and a request -> the text of the prompt.
#
# A value is a tag in rax and a payload in rdx (zzzjinja.inc).  Texts are never changed once made.  They lie where they came from
# (the template) or in the area JT, and for a byte of JT the byte JT_SIZE further says who wrote it: 0 the template, 1 the
# client.  Every copy takes both along, and what an operation writes for a character (an escape, the other case) has the
# origin of that character.  So the prompt comes with a map, by which a mark that a client typed is told from one of the template.
#
# Two areas are filled from the front and emptied before each prompt, nothing is given back within one: JT, whose first part
# holds texts and whose second the output (a macro, a block and a filter write there, too, and take their text off again:
# jj_take), and JV for values, from whose end the lists of a JSON text being read grow down.
#
# A template is a program out of a file somebody else made: jj_left counts its steps, and what it copies, down; jj_deep how far it
# is inside itself.  Everything that goes wrong ends in jj_fail, which leaves jj_run with a message.
#
# jj_begin    reads a template; once
# jj_run      a request -> the prompt
# jj_with     the same with variables that the caller sets
# jj_command  the command `template`
#
# A routine jj_* keeps rbx, rbp and r12 to r15 and no other register, unless it says so.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"
.include "zzzjinja.inc"

.equ JV_SIZE, 128 << 20
.equ JJ_STEPS, 64 << 20             // steps and 16-byte pieces copied for one prompt
.equ JJ_DEEP, 1000

.section zvars,"aw",@nobits
.balign 64
jj_t:
    .skip 8                         // JT
jw_no:
    .skip 24                        // a number as text, and a zero behind it
jj_v:
    .skip 8                         // JV
jj_tp:
    .skip 8                         // the next free byte of the texts,
jj_op:
    .skip 8                         // of the output,
jj_vp:
    .skip 8                         // of the values,
jj_ve:
    .skip 8                         // and where the lists of a JSON text begin that grow down
jj_left:
    .skip 8
jj_deep:
    .skip 8
jj_at:
    .skip 8                         // where in the template the statement at hand stands
jj_fr:
    .skip 8                         // the innermost frame: {the one around it, its variables {next, name, tag, payload}}
jj_root:
    .skip 8                         // the template's statements
jj_loop:
    .skip 8                         // the name `loop`
jj_bos:
    .skip 8
jj_eos:
    .skip 8
jj_fns:
    .skip FN_N*8                    // the names of the functions
jj_rest:
    .skip 16                        // and `varargs` and `kwargs`, 0 when the template has no such name
jj_cap:
    .skip 16                        // the text of the block a filter stands at
jj_sp:
    .skip 8
jj_em:
    .skip 8                         // the message of jj_fail, its length
jj_en:
    .skip 8
jj_now:
    .skip 8                         // the time for strftime_now, in seconds
jd_ind:
    .skip 8                         // tojson: blanks a level, -1 = all on one line
jd_asc:
    .skip 8                         // 1: escapes for what is not ASCII
jd_sort:
    .skip 8
jd_item:
    .skip 16                        // what stands between items and behind a key: length and address
jd_key:
    .skip 16

.section zcode,"ax",@progbits
.globl jj_begin, jj_run, jj_command, jj_now, jj_at, jj_point, jj_space
.globl jx_room, jx_steps, jj_t, jj_with, jj_unread, jj_client, jj_json, jj_dumped, jj_set, jj_alloc, jj_out, jj_outv, jj_op, jj_take // zzzjserve.s
.weak err_cstr                      // (as in zzsys.s)

.macro FX name, text
jx_\name:   .asciz "\text"
.endm
    FX steps, "the chat template takes too many steps for this request"
    FX deep, "the chat template calls itself too often"
    FX room, "the texts the chat template makes are too long"
    FX vroom, "the lists the chat template makes are too long"
    FX undef, "the chat template asks for a part of something that is not there"
    FX iter, "the chat template goes through something that is no list"
    FX type, "the chat template computes with values that do not go together"
    FX order, "the chat template compares values that have no order"
    FX zero, "the chat template divides by zero"
    FX range, "the chat template computes with whole numbers that are too large"
    FX digits, "the request has a number of more than 100 characters"
    FX form, "the chat template makes a number of a text in a form that is not known"
    FX call, "the chat template calls something that is no function"
    FX margs, "the chat template calls something with arguments it does not take"
    FX unpack, "the chat template takes a list apart that has another length"
    FX ns, "the chat template sets a member of something that is no namespace"
    FX str, "the chat template writes something that has no text"
    FX json, "the chat template writes something as JSON that is none"
    FX value, "the chat template looks for something that is not in the list"
    FX date, "the chat template asks for a date in a form that is not known"
    FX object, "the request is not an object"

# rsi = a message: leaves jj_run.
.balign 4
jj_fail:
    PUSH x30
.Ljj_fail_in:
    mov edx, #0
1:  ldrb t0w, [rsi, rdx]
    cmp t0w, #0
    b.eq jj_failn
    add rdx, rdx, #1
    b 1b
jj_failn:
                                    // rdx = its length
    adrp t0, jj_em
    str rsi, [t0, :lo12:jj_em]
    adrp t0, jj_en
    str rdx, [t0, :lo12:jj_en]
    adrp t1, jj_sp
    ldr t0, [t1, :lo12:jj_sp]
    mov sp, t0
    mov eax, #1
    b jj_leave

# rcx = bytes about to be copied or looked at: their share of the steps.  Keeps the registers but rcx.
jj_cost:
    lsr rcx, rcx, #4
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, rcx
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi 1f
    ret
1:
    // FAIL steps
    LA rsi, jx_steps
    b jj_fail

# rdi = bytes -> rax = as many, rounded up to 16, among the values.  Clobbers rcx, rdi.
jj_alloc:
    PUSH x30
    add rdi, rdi, #15
    and rdi, rdi, #0xfffffffffffffff0
    mov rcx, rdi
    bl jj_cost
    adrp t0, jj_vp
    ldr rax, [t0, :lo12:jj_vp]
    add rdi, rdi, rax
    adrp t1, jj_ve
    ldr t0, [t1, :lo12:jj_ve]
    cmp rdi, t0
    b.hi 1f
    adrp t0, jj_vp
    str rdi, [t0, :lo12:jj_vp]
    POP x30
    ret
1:
    // FAIL vroom
    LA rsi, jx_vroom
    b .Ljj_fail_in

# ---- output and texts -------------------------------------------------------------------------------------------------------

# Appends the rdx bytes at rsi to the output, with where they come from.  Clobbers rax, rcx, rsi, rdi.
jj_out:
    PUSH x30
.Ljj_out_in:
    cbz rdx, 9f
    add rcx, rdx, #16
    bl jj_cost
    adrp t0, jj_op
    ldr rdi, [t0, :lo12:jj_op]
    adrp t0, jj_t
    ldr rax, [t0, :lo12:jj_t]
    mov t0, #0x6000000
    add rcx, rax, t0
    sub rcx, rcx, rdi
    cmp rdx, rcx
    b.ls 199f
    POP x30
    b jj_full
199:
    mov rcx, rdx
    sub rax, rax, rsi
    neg rax, rax                    // where the source lies in JT, if it does
    cmp rdx, #16
    b.lo 3f
    PUSH rsi
    PUSH rdi
    REP_MOVSB
    adrp t0, jj_op
    str rdi, [t0, :lo12:jj_op]
    POP rdi
    POP rsi
    mov t0, #JT_SIZE
    add rdi, rdi, t0
    mov rcx, rdx
    mov t0, #JT_SIZE
    cmp rax, t0
    b.hs 2f
    mov t0, #JT_SIZE
    add rsi, rsi, t0
    REP_MOVSB
    POP x30
    ret
2:  mov eax, #0
    REP_STOSB
    POP x30
    ret
3:  adrp t1, jj_op                  // a few bytes, one by one
    ldr t0, [t1, :lo12:jj_op]
    add t0, t0, rcx
    adrp t2, jj_op
    str t0, [t2, :lo12:jj_op]
    mov t0, #JT_SIZE
    cmp rax, t0
    b.hs 5f
4:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    strb eax, [rdi]
    mov t2, #0x6000000
    add t1, rsi, t2
    ldrb t0w, [t1]
    bfi rax, t0, #0, #8
    mov t1, #0x6000000
    add t0, rdi, t1
    strb eax, [t0]
    add rsi, rsi, #1
    add rdi, rdi, #1
    subs rcx, rcx, #1
    b.ne 4b
    POP x30
    ret
5:  ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    strb eax, [rdi]
    mov t1, #0x6000000
    add t0, rdi, t1
    strb wzr, [t0]
    add rsi, rsi, #1
    add rdi, rdi, #1
    subs rcx, rcx, #1
    b.ne 5b
9:  POP x30
    ret
jj_full:
    // FAIL room
    LA rsi, jx_room
    b jj_fail

# The same with r8b as the origin of all of them.
jj_outo:
    PUSH x30
    PUSH rdx
    bl jj_out
    POP rdx
    adrp t0, jj_op
    ldr rdi, [t0, :lo12:jj_op]
    mov t0, #JT_SIZE
    add rdi, rdi, t0
    mov rcx, rdx
1:  cbz rcx, 2f
    sub rdi, rdi, #1
    strb r8d, [rdi]
    sub rcx, rcx, #1
    b 1b
2:  POP x30
    ret

# Where the byte at rsi comes from -> r8d.  Clobbers rax.
jj_origin:
    mov rax, rsi
    adrp t1, jj_t
    ldr t0, [t1, :lo12:jj_t]
    sub rax, rax, t0
    mov r8d, #0
    mov t0, #JT_SIZE
    cmp rax, t0
    b.hs 1f
    mov t1, #0x6000000
    add t0, rsi, t1
    ldrb r8d, [t0]
1:  ret

# A zero-terminated text of the program's.  Clobbers rax, rcx, rdx, rsi, rdi.
jj_outc:
    mov edx, #0
1:  ldrb t0w, [rsi, rdx]
    cbz t0w, jj_out
    add rdx, rdx, #1
    b 1b

# al = a character of the template's.  Clobbers rcx, rdx, rsi, rdi.
jj_outb:
    PUSH x30
    PUSH rax
    mov rsi, sp
    mov edx, #1
    bl jj_out
    POP rax
    POP x30
    ret

# The output from rdi on becomes a text of its own -> rax, rdx.  Clobbers rcx, rsi, rdi.
jj_take:
    PUSH x30
.Ljj_take_in:
    mov rsi, rdi
    adrp t0, jj_op
    ldr rdx, [t0, :lo12:jj_op]
    sub rdx, rdx, rdi
    adrp t0, jj_op
    str rdi, [t0, :lo12:jj_op]
    adrp t0, jj_tp
    ldr rdi, [t0, :lo12:jj_tp]
    adrp t0, jj_t
    ldr rax, [t0, :lo12:jj_t]
    mov t0, #JT_TEXT
    add rax, rax, t0
    sub rax, rax, rdi
    cmp rdx, rax
    b.ls 199f
    POP x30
    b jj_full
199:
    mov rcx, rdx
    bl jj_cost
    PUSH rdi
    PUSH rsi
    mov rcx, rdx
    REP_MOVSB
    adrp t0, jj_tp
    str rdi, [t0, :lo12:jj_tp]
    POP rsi
    POP rdi
    PUSH rdi
    mov t0, #JT_SIZE
    add rsi, rsi, t0
    mov t0, #JT_SIZE
    add rdi, rdi, t0
    mov rcx, rdx
    REP_MOVSB
    mov rax, rdx
    POP rdx
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    POP x30
    ret

# rdx = a number with a sign, rax its tag.
jj_outi:
    sub sp, sp, #48
    mov r9, rdx
    lsr eax, eax, #8                // V_CLI
    mov r8d, eax
    mov rax, rdx
    tbz rax, #63, 1f
    neg rax, rax
1:  add rsi, sp, #32
    mov ecx, #10
2:  mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add edx, edx, #'0'
    sub rsi, rsi, #1
    strb edx, [rsi]
    cbnz rax, 2b
    tbz r9, #63, 3f
    sub rsi, rsi, #1
    mov t0w, #'-'
    strb t0w, [rsi]
3:  add rdx, sp, #32
    sub rdx, rdx, rsi
    bl jj_outo
    add sp, sp, #48
    POP x30
    ret

# Python's str() of rax, rdx into the output.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
jj_outv:
    PUSH x30
.Ljj_outv_in:
    uxtb ecx, eax
    cmp ecx, #V_STR
    b.ne 1f
0:  mov rsi, rdx
    lsr rax, rax, #8
    mov rdx, rax
    b .Ljj_out_in
1:  cmp ecx, #V_NUM
    b.eq 0b
    cmp ecx, #V_INT
    b.eq jj_outi
2:  cbz ecx, 9f
    LA rsi, jw_None
    cmp ecx, #V_NONE
    b.ne 199f
    POP x30
    b jj_outc
199:
    cmp ecx, #V_BOOL
    b.ne 3f
    LA rsi, jw_False
    cbnz rdx, 199f
    POP x30
    b jj_outc
199:
    LA rsi, jw_True
    POP x30
    b jj_outc
3:  cmp ecx, #V_MAP
    b.ls .Ljj_repr_in
jj_notext:
    // FAIL str
    LA rsi, jx_str
    b .Ljj_fail_in
9:  POP x30
    ret
jw_None:
    .asciz "None"
jw_Undef:
    .asciz "Undefined"
jw_False:
    .asciz "False"
jw_True:
    .asciz "True"

# Python's repr() of rax, rdx into the output.
.balign 4
jj_repr:
    PUSH x30
.Ljj_repr_in:
    uxtb ecx, eax
    LA rsi, jw_Undef
    cbnz ecx, 199f
    POP x30
    b jj_outc
199:
    cmp ecx, #V_STR
    b.eq .Lr_str
    cmp ecx, #V_LIST
    b.lo .Ljj_outv_in
    cmp ecx, #V_MAP
    b.hi jj_notext
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov r12, rax
    mov r13, rdx
    lsr r12, r12, #8                // the count
    mov ebx, ecx
    mov r14d, #0
    bl jj_in
    mov t0w, #'['
    bfi rax, t0, #0, #8
    cmp ebx, #V_LIST
    b.eq 1f
    mov t0w, #'('
    bfi rax, t0, #0, #8
    cmp ebx, #V_TUPLE
    b.eq 1f
    mov t0w, #'{'
    bfi rax, t0, #0, #8
1:  bl jj_outb
2:  cmp r14, r12
    b.hs 5f
    cbz r14, 3f
    LA rsi, jw_comma
    bl jj_outc
3:  ldr rax, [r13]
    ldr rdx, [r13, #8]
    bl jj_repr
    add r13, r13, #16
    cmp ebx, #V_MAP
    b.ne 4f
    LA rsi, jw_colon
    bl jj_outc
    ldr rax, [r13]
    ldr rdx, [r13, #8]
    bl jj_repr
    add r13, r13, #16
4:  add r14, r14, #1
    b 2b
5:  mov t0w, #']'
    bfi rax, t0, #0, #8
    cmp ebx, #V_LIST
    b.eq 7f
    mov t0w, #'}'
    bfi rax, t0, #0, #8
    cmp ebx, #V_MAP
    b.eq 7f
    cmp r12, #1
    b.ne 6f
    mov t0w, #','
    bfi rax, t0, #0, #8
    bl jj_outb
6:  mov t0w, #')'
    bfi rax, t0, #0, #8
7:  bl jj_outb
    adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    sub t0, t0, #1
    adrp t2, jj_deep
    str t0, [t2, :lo12:jj_deep]
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
jw_comma:
    .asciz ", "
jw_colon:
    .asciz ": "

.balign 4
.Lr_str:
                                    // in ' unless it has ' and no "
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov r12, rdx
    lsr rax, rax, #8
    add r13, rdx, rax
    mov ebx, #0x27
    mov ecx, #0
    mov rsi, r12
1:  cmp rsi, r13
    b.hs 2f
    ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #'"'
    b.eq 3f
    cmp eax, #0x27
    b.ne 1b
    mov ecx, #1
    b 1b
2:  cbz ecx, 3f
    mov ebx, #'"'
3:  mov eax, ebx
    bl jj_outb
4:  cmp r12, r13
    b.hs 9f
    mov rsi, r12
    bl jj_point                     // eax = the character, edx its bytes
    mov r14, rdx
    mov rsi, r12
    cmp eax, #'\\'
    b.eq 5f
    cmp eax, ebx
    b.eq 5f
    cmp eax, #0x20
    b.lo 6f
    cmp eax, #0x7f
    b.lo 45f
    bl jj_print
    b.ne 6f
45: mov rdx, r14
    bl jj_out
    b 8f
5:  bl jj_origin
    LA rsi, jw_back
    mov edx, #1
    bl jj_outo
    mov rsi, r12
    b 45b
6:  mov r9d, eax                    // \n \r \t \xHH \uHHHH
    mov rsi, r12
    bl jj_origin
    LA rsi, jw_n
    mov edx, #2
    cmp r9d, #10
    b.eq 7f
    LA rsi, jw_r
    cmp r9d, #13
    b.eq 7f
    LA rsi, jw_t
    cmp r9d, #9
    b.eq 7f
    mov ecx, #'x'
    mov edx, #2
    cmp r9d, #0x100
    b.lo 65f
    mov ecx, #'u'
    mov edx, #4
    cmp r9d, #65536
    b.lo 65f
    mov ecx, #'U'
    mov edx, #8
65: mov eax, r9d
    bl jj_hex
    b 8f
7:  bl jj_outo
8:  add r12, r12, r14
    b 4b
9:  mov eax, ebx
    bl jj_outb
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
jw_back:
    .ascii "\\"
jw_n:
    .ascii "\\n"
jw_r:
    .ascii "\\r"
jw_t:
    .ascii "\\t"

# The character eax as \, the letter cl and edx hexadecimal digits, of the origin r8b.
.balign 4
jj_hex:
    PUSH x30
    sub sp, sp, #32
    mov t0w, #'\\'
    strb t0w, [sp]
    strb ecx, [sp, #1]
    add rdi, sp, rdx
    add rdi, rdi, #1
    add r9, rdx, #2
1:  mov ecx, eax
    and ecx, ecx, #15
    lsr eax, eax, #4
    add t0w, ecx, #'0'
    bfi rcx, t0, #0, #8
    cmp ecx, #'9'
    b.ls 2f
    add t0w, ecx, #('a'-'9'-1)
    bfi rcx, t0, #0, #8
2:  strb ecx, [rdi]
    sub rdi, rdi, #1
    subs edx, edx, #1
    b.ne 1b
    mov rsi, sp
    mov rdx, r9
    bl jj_outo
    add sp, sp, #32
    POP x30
    ret

# Does Python write the character eax (above 0x7e) as it is? -> the flag Z.  Keeps every register.
jj_print:
    PUSH rsi
    LA rsi, jw_hidden
1:  ldr t0w, [rsi]
    cmp eax, t0w
    b.lo 7f
    ldr t0w, [rsi, #4]
    cmp eax, t0w
    b.ls 8f
    add rsi, rsi, #8
    b 1b
7:  cmp eax, eax
    POP rsi
    ret
8:  cmp sp, #0
    POP rsi
    ret
.balign 4
# Controls, blanks, marks of format and direction, what is for private use; not what no character has yet.
jw_hidden:
    .long 0x7f, 0xa0, 0xad, 0xad, 0x600, 0x605, 0x61c, 0x61c, 0x6dd, 0x6dd, 0x70f, 0x70f, 0x890, 0x891, 0x8e2, 0x8e2, 0x1680, 0x1680
    .long 0x180e, 0x180e, 0x2000, 0x200f, 0x2028, 0x202f, 0x205f, 0x206f, 0x3000, 0x3000, 0xd800, 0xf8ff, 0xfeff, 0xfeff
    .long 0xfff0, 0xfffb, 0xfffe, 0xffff, 0x110bd, 0x110bd, 0x110cd, 0x110cd, 0x13430, 0x1343f, 0x1bca0, 0x1bca3, 0x1d173, 0x1d17a
    .long 0xe0000, 0xe00ff, 0xe01f0, 0x10ffff, -1

.balign 4
jj_in:
                                    // one level deeper; keeps every register
    adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    add t0, t0, #1
    adrp t2, jj_deep
    str t0, [t2, :lo12:jj_deep]
    adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    cmp t0, #JJ_DEEP
    b.hi 1f
    ret
1:
    // FAIL deep
    LA rsi, jx_deep
    b jj_fail

# ---- characters -------------------------------------------------------------------------------------------------------------

# The character at rsi -> eax, edx = its bytes; for a byte that begins none itself and 1.  The text has at least 3 bytes
# behind it.
# Clobbers rcx.
jj_point:
    ldrb eax, [rsi]
    mov edx, #1
    cmp eax, #0xc2
    b.lo 9f
    ldrb ecx, [rsi, #1]
    eor ecx, ecx, #0x80
    cmp ecx, #0x3f
    b.hi 9f
    cmp eax, #0xe0
    b.hs 1f
    and eax, eax, #0x1f
    lsl eax, eax, #6
    orr eax, eax, ecx
    mov edx, #2
    ret
1:  PUSH rbx
    ldrb ebx, [rsi, #2]
    eor ebx, ebx, #0x80
    cmp ebx, #0x3f
    b.hi 8f
    lsl ecx, ecx, #6
    orr ecx, ecx, ebx
    cmp eax, #0xf0
    b.hs 2f
    and eax, eax, #0x0f
    lsl eax, eax, #12
    orr eax, eax, ecx
    POP rbx
    cmp eax, #0x800
    b.lo 7f
    mov ecx, eax
    and ecx, ecx, #0xf800
    mov t0w, #0xd800
    cmp ecx, t0w
    b.eq 7f
    mov edx, #3
    ret
2:  ldrb ebx, [rsi, #3]
    eor ebx, ebx, #0x80
    cmp ebx, #0x3f
    b.hi 8f
    lsl ecx, ecx, #6
    orr ecx, ecx, ebx
    and eax, eax, #0x0f
    lsl eax, eax, #18
    orr eax, eax, ecx
    POP rbx
    cmp eax, #65536
    b.lo 7f
    mov t0w, #-4293853185
    cmp eax, t0w
    b.hi 7f
    mov edx, #4
    ret
7:  ldrb eax, [rsi]
    ret
8:  POP rbx
9:  ret

# Is the character eax white space for Python's str? -> the flag Z.  Keeps every register.
jj_space:
    cmp eax, #' '
    b.eq 9f
    b.hi 1f
    cmp eax, #9
    b.lo 9f
    cmp eax, #13
    b.ls 8f
    cmp eax, #0x1c
    b.lo 7f
    b 8f
1:  cmp eax, #0x85
    b.lo 9f
    b.eq 9f
    cmp eax, #0xa0
    b.eq 9f
    mov t0w, #0x1680
    cmp eax, t0w
    b.lo 9f
    b.eq 9f
    cmp eax, #8192
    b.lo 9f
    mov t0w, #0x200a
    cmp eax, t0w
    b.ls 8f
    mov t0w, #0x2028
    cmp eax, t0w
    b.eq 9f
    mov t0w, #0x2029
    cmp eax, t0w
    b.eq 9f
    mov t0w, #0x202f
    cmp eax, t0w
    b.eq 9f
    mov t0w, #0x205f
    cmp eax, t0w
    b.eq 9f
    cmp eax, #12288
    ret
7:  cmp sp, #0
    ret
8:  cmp eax, eax
9:  ret

# The characters of the rcx bytes at rsi -> rax.  Clobbers rcx, rdx, rsi, rdi.
jj_chars:
    PUSH x30
    mov rdx, rcx
    lsl rcx, rcx, #2                // (byte by byte)
    bl jj_cost
    mov eax, #0
    add rdi, rsi, rdx
1:  cmp rsi, rdi
    b.hs 3f
    ldrb t0w, [rsi]
    bfi rcx, t0, #0, #8
    add rsi, rsi, #1
    and t0w, ecx, #0xc0
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #0x80
    b.eq 1b
    add rax, rax, #1
    b 1b
3:  POP x30
    ret

# rax characters into the text rsi .. rdi -> rsi (at most rdi).  Clobbers rax, rcx.
jj_skip:
    cmp rax, #0
    b.le 4f
    PUSH rsi
1:  cmp rsi, rdi
    b.hs 35f
2:  add rsi, rsi, #1
    cmp rsi, rdi
    b.hs 3f
    ldrb ecx, [rsi]
    and ecx, ecx, #0xc0
    cmp ecx, #0x80
    b.eq 2b
3:  subs rax, rax, #1
    b.ne 1b
35: POP rax
    mov rcx, rsi
    sub rcx, rcx, rax
    lsl rcx, rcx, #2
    b jj_cost
4:  ret

# The rdx bytes at rdi in the text rsi .. rcx -> rax = where, 0 = nowhere.  Clobbers r8, r9, r10; keeps the others.
jj_find:
    PUSH x30
    mov r9, rcx
    sub r9, r9, rdx                 // the last place
    mov rax, rsi
    PUSH rcx
    cmp r9, rsi
    b.lo 85f
    cbz rdx, 9f
    ldrb t0w, [rdi]
    bfi r8, t0, #0, #8
1:  cmp rax, r9
    b.hi 8f
    ldrb t0w, [rax]
    uxtb t1w, r8d
    cmp t0w, t1w
    b.eq 2f
    add rax, rax, #1
    b 1b
2:  mov ecx, #1
3:  cmp rcx, rdx
    b.hs 9f
    ldrb t0w, [rdi, rcx]
    bfi r10, t0, #0, #8
    ldrb t0w, [rax, rcx]
    uxtb t1w, r10d
    cmp t0w, t1w
    b.ne 4f
    add rcx, rcx, #1
    b 3b
4:  add rcx, rcx, #16
    bl jj_cost
    add rax, rax, #1
    b 1b
8:  mov rcx, rax
    sub rcx, rcx, rsi
    bl jj_cost
85: mov eax, #0
    POP rcx
    POP x30
    ret
9:  mov rcx, rax
    sub rcx, rcx, rsi
    add rcx, rcx, #16
    bl jj_cost
    POP rcx
    POP x30
    ret

# ---- values -----------------------------------------------------------------------------------------------------------------

# Is rax, rdx true? -> the flag Z when it is not.  Keeps rax and rdx.
jj_true:
    uxtb ecx, eax
    cmp ecx, #V_NUM
    b.eq 3f
    b.hi 2f
    cmp ecx, #V_BOOL
    b.hs 1f
    cmp ecx, ecx                    // undefined, none
    ret
1:  cmp rdx, #0
    ret
2:  cmp ecx, #V_MAP
    b.hi 4f
    cmp rax, #0x100                 // texts and lists: not empty
    b.lo 5f
4:  cmp sp, #0
    ret
5:  cmp ecx, ecx
    ret
3:  movi v1.4s, #0
    ldr d31, [rdx, #-8]
    fcmp d1, d31
    PUSH rdx
    cset t0w, gt
    bfi rcx, t0, #0, #8
    cset edx, lt
    orr t0w, ecx, edx
    bfi rcx, t0, #0, #8
    POP rdx
    cmp ecx, #0
    ret

# The number rax, rdx (V_BOOL, V_INT, V_NUM) as a double -> xmm0.
jj_float:
    uxtb t0w, eax
    cmp t0w, #V_NUM
    b.ne 1f
    ldr d0, [rdx, #-8]
    ret
1:  scvtf d0, rdx
    ret

# Is rdi, rsi the same value as rax, rdx? -> the flag Z.
jj_eq:
    PUSH x30
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.pl 199f
    POP x30
    b jj_nosteps
199:
    uxtb ecx, edi
    uxtb r8d, eax
    cmp ecx, #V_BOOL
    b.lo 2f
    cmp ecx, #V_NUM
    b.hi 2f
    cmp r8d, #V_BOOL                // numbers
    b.lo 19f
    cmp r8d, #V_NUM
    b.hi 19f
    cmp ecx, #V_NUM
    b.eq 1f
    cmp r8d, #V_NUM
    b.eq 1f
    cmp rsi, rdx
    POP x30
    ret
1:  sub sp, sp, #32
    str rdi, [sp]
    str rsi, [sp, #8]
    bl jj_float
    ldr rax, [sp]
    ldr rdx, [sp, #8]
    str d0, [sp, #16]
    bl jj_float
    ldr d1, [sp, #16]
    add sp, sp, #32
    fcmp d0, d1
    cset t0w, eq
    csinc t0w, t0w, wzr, vc
    bfi rcx, t0, #0, #8
    cmp ecx, #1
    POP x30
    ret
19: cmp sp, #0
    POP x30
    ret
2:  cmp ecx, r8d
    b.ne 9f
    cmp ecx, #V_NONE
    b.ls 8f                         // (one undefined is as the other)
    cmp ecx, #V_STR
    b.eq 3f
    cmp ecx, #V_MAP
    b.ls 4f
    cmp rsi, rdx                    // the same namespace, macro
    POP x30
    ret
3:  cmp rdi, rax                    // texts: the length first
    b.ne 9f
    cmp rsi, rdx
    b.eq 9f
    mov rcx, rax
    lsr rcx, rcx, #8
    PUSH rcx
    add rcx, rcx, #128              // (to fetch the two takes longer than to compare them)
    bl jj_cost
    POP rcx
    mov rdi, rdx
    cmp rcx, #0                     // (none: the same)
    b.eq 77f
    REPE_CMPSB
77: POP x30
    ret
4:  cmp rdi, rax
    b.ne 9f
    lsr rax, rax, #8
    cmp rax, #0
    b.eq 8f
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rbx, rax                    // how many are left
    mov r12, rsi
    mov r13, rdx
    mov r14, rdi                    // the tag of both
    bl jj_in
5:  adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    uxtb t0w, r14d
    cmp t0w, #V_MAP
    b.eq 6f
    ldr rdi, [r12]
    ldr rsi, [r12, #8]
    ldr rax, [r13]
    ldr rdx, [r13, #8]
    add r12, r12, #16
    add r13, r13, #16
    bl jj_eq
    b.ne 7f
    subs rbx, rbx, #1
    b.ne 5b
    b 7f
6:  ldr rdi, [r12]                  // maps: in any order
    ldr rsi, [r12, #8]
    mov rax, r14
    mov rdx, r13
    bl jj_mget
    b.lo 7f
    ldr rdi, [r12, #16]
    ldr rsi, [r12, #24]
    add r12, r12, #32
    bl jj_eq
    b.ne 7f
    subs rbx, rbx, #1
    b.ne 5b
7:  adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    sub t0, t0, #1
    adrp t2, jj_deep
    str t0, [t2, :lo12:jj_deep]
    cmp rbx, #0                     // 0: all of them were the same
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
8:  cmp ecx, ecx
9:  POP x30
    ret
jj_nosteps:
    // FAIL steps
    LA rsi, jx_steps
    b jj_fail

# The value of the key rdi, rsi in the map rax, rdx -> rax, rdx and the flag C clear; or C set, when it has none.
jj_mget:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov r12, rax
    lsr r12, r12, #8
    mov rbx, rdx
    mov r13, rdi
    mov r14, rsi
    mov rcx, r12
    bl jj_cost
1:  cbz r12, 8f
    ldr rax, [rbx]
    uxtb t0w, r13d
    cmp t0w, #V_STR
    b.ne 2f
    cmp rax, r13                    // (most differ in length)
    b.ne 3f
2:  mov rdi, r13
    mov rsi, r14
    ldr rdx, [rbx, #8]
    bl jj_eq
    b.eq 4f
3:  add rbx, rbx, #32
    sub r12, r12, #1
    b 1b
4:  ldr rax, [rbx, #16]
    ldr rdx, [rbx, #24]
    cmp xzr, xzr
    b 9f
8:  cmn xzr, xzr
9:  POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Is rdi, rsi before rax, rdx? -> the flags of an unsigned comparison of the two (below, equal, above).  Numbers, or two texts.
jj_order:
    PUSH x30
    uxtb ecx, edi
    uxtb r8d, eax
    cmp ecx, #V_STR
    b.ne 2f
    cmp r8d, #V_STR
    b.ne 9f
    lsr rdi, rdi, #8
    lsr rax, rax, #8
    mov r8, rdi
    mov r9, rax
    mov rcx, rdi
    cmp rcx, rax
    csel rcx, rax, rcx, hi          // the bytes both have (the order of UTF-8 is that of the characters)
    PUSH rcx
    bl jj_cost
    POP rcx
    mov rdi, rdx
    cmp rcx, #0                     // (none: the same)
    b.eq 77f
    REPE_CMPSB
77: b.ne 1f
    cmp r8, r9
    POP x30
    ret
1:  ldrb eax, [rsi, #-1]
    ldrb ecx, [rdi, #-1]
    cmp eax, ecx
    POP x30
    ret
2:  cmp ecx, #V_BOOL
    b.lo 9f
    cmp ecx, #V_NUM
    b.hi 9f
    cmp r8d, #V_BOOL
    b.lo 9f
    cmp r8d, #V_NUM
    b.hi 9f
    cmp ecx, #V_NUM
    b.eq 3f
    cmp r8d, #V_NUM
    b.eq 3f
    mov rcx, #0x8000000000000000    // signed, as if they were not
    add rsi, rsi, rcx
    add rdx, rdx, rcx
    cmp rsi, rdx
    POP x30
    ret
3:  sub sp, sp, #32
    str rax, [sp]
    str rdx, [sp, #8]
    mov rax, rdi
    mov rdx, rsi
    bl jj_float
    ldr rax, [sp]
    ldr rdx, [sp, #8]
    str d0, [sp, #16]
    bl jj_float
    ldr d1, [sp, #16]
    add sp, sp, #32
    fcmp d1, d0
    cset t0w, gt
    bfi rax, t0, #0, #8
    cset t0w, lt
    bfi rcx, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, ecx
    POP x30
    ret
9:
    // FAIL order
    LA rsi, jx_order
    b .Ljj_fail_in

# Is rdi, rsi in rax, rdx? -> eax = 1 or 0.
jj_isin:
    PUSH x30
.Ljj_isin_in:
    uxtb ecx, eax
    cmp ecx, #V_STR
    b.ne 1f
    uxtb t0w, edi
    cmp t0w, #V_STR
    b.ne 9f
    lsr rdi, rdi, #8                // a text in a text
    lsr rax, rax, #8
    add rcx, rdx, rax
    mov rax, rsi
    mov rsi, rdx
    mov rdx, rdi
    mov rdi, rax
    bl jj_find
    cmp rax, #0
    cset eax, ne
    POP x30
    ret
1:  cmp ecx, #V_MAP
    b.ne 2f
    bl .Lf_hashk
    bl jj_mget
    cset eax, hs
    POP x30
    ret
2:  cbz ecx, 7f
    cmp ecx, #V_LIST
    b.eq .Lq_in_in
    cmp ecx, #V_TUPLE
    b.eq .Lq_in_in
    cmp ecx, #V_GEN
    b.ne 9f
    PUSH rdx                        // what is behind the one that is found is still to come
    PUSH rdi
    PUSH rsi
    bl jj_list
    POP rsi
    POP rdi
    lsl rax, rax, #8
    bl .Lq_in
    POP rdx
    cbz eax, 35f
    str r8, [rdx]
    str r9, [rdx, #8]
35: POP x30
    ret
3:
.Lq_in:
                                    // -> eax; r8, r9 = how many are behind it, and where
    PUSH x30
.Lq_in_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov rbx, rdx
    mov r12, rax
    lsr r12, r12, #8
    mov r13, rdi
    mov r14, rsi
4:  cbz r12, 5f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    mov rdi, r13
    mov rsi, r14
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    bl jj_eq
    b.eq 45f
    add rbx, rbx, #16
    sub r12, r12, #1
    b 4b
45: mov eax, #1
    sub r8, r12, #1
    add r9, rbx, #16
    b 6f
5:  mov eax, #0
6:  POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
7:  mov eax, #0
    POP x30
    ret
9:
    // FAIL type
    LA rsi, jx_type
    b .Ljj_fail_in

# rax, rdx as a list to go through -> rax = the count, rdx = the values.  A map gives its keys, a text its characters; a
# generator is empty
# from then on.
jj_list:
    PUSH x30
    uxtb ecx, eax
    lsr rax, rax, #8
    cmp ecx, #V_LIST
    b.eq 9f
    cmp ecx, #V_TUPLE
    b.eq 9f
    cmp ecx, #V_MAP
    b.eq 1f
    cmp ecx, #V_STR
    b.eq 3f
    mov eax, #0
    cbz ecx, 9f
    cmp ecx, #V_GEN
    b.eq 0f
    // FAIL iter
    LA rsi, jx_iter
    b .Ljj_fail_in
0:  ldr rax, [rdx]
    str xzr, [rdx]
    ldr rdx, [rdx, #8]
    POP x30
    ret
1:  PUSH rbx                        // the keys
    PUSH r12
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    lsl rdi, rdi, #4
    bl jj_alloc
    mov rdi, rax
    mov rcx, r12
2:  cbz rcx, 5f
    ldr rdx, [rbx]
    str rdx, [rdi]
    ldr rdx, [rbx, #8]
    str rdx, [rdi, #8]
    add rbx, rbx, #32
    add rdi, rdi, #16
    sub rcx, rcx, #1
    b 2b
3:  PUSH rbx                        // the characters
    PUSH r12
    mov rbx, rdx
    mov rsi, rdx
    mov rcx, rax
    bl jj_chars
    mov r12, rax
    mov rdi, rax
    lsl rdi, rdi, #4
    bl jj_alloc
    mov r8, rax
    mov r9, rax
    mov rdi, r12
4:  cbz rdi, 45f
    mov rsi, rbx
    bl jj_point
    str rbx, [r9, #8]
    add rbx, rbx, rdx
    lsl rdx, rdx, #8
    mov t0, #V_STR
    orr rdx, rdx, t0
    str rdx, [r9]
    add r9, r9, #16
    sub rdi, rdi, #1
    b 4b
45: mov rax, r8
5:  mov rdx, rax
    mov rax, r12
    POP r12
    POP rbx
9:  POP x30
    ret

# ---- variables --------------------------------------------------------------------------------------------------------------

# A frame inside that at hand.  Clobbers rax, rcx, rdi.
jj_push:
    PUSH x30
    mov edi, #16
    bl jj_alloc
    adrp t0, jj_fr
    ldr rcx, [t0, :lo12:jj_fr]
    str rcx, [rax]
    str xzr, [rax, #8]
    adrp t0, jj_fr
    str rax, [t0, :lo12:jj_fr]
    POP x30
    ret
jj_pop:
    adrp t0, jj_fr
    ldr rcx, [t0, :lo12:jj_fr]
    ldr rcx, [rcx]
    adrp t0, jj_fr
    str rcx, [t0, :lo12:jj_fr]
    ret

# The name rdi -> rax, rdx = its value.  Clobbers rcx, rsi.
jj_look:
    adrp t0, jj_fr
    ldr rcx, [t0, :lo12:jj_fr]
    mov eax, #0                     // four variables looked at are a step
1:  cbz rcx, 4f
    ldr rsi, [rcx, #8]
    add rax, rax, #1
2:  cbz rsi, 3f
    ldr t0, [rsi, #8]
    cmp t0, rdi
    b.eq 5f
    add rax, rax, #1
    ldr rsi, [rsi]
    b 2b
3:  ldr rcx, [rcx]
    b 1b
4:  lsr rax, rax, #2
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, rax
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    mov eax, #0
    mov edx, #0
    ret
5:  lsr rax, rax, #2
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, rax
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rax, [rsi, #16]
    ldr rdx, [rsi, #24]
    ret

# The name rdi in the frame at hand = rax, rdx.  jj_setin: in the frame r8.  Clobbers rcx, rsi, r8.
jj_set:
    adrp t0, jj_fr
    ldr r8, [t0, :lo12:jj_fr]
jj_setin:
    PUSH x30
    ldr rsi, [r8, #8]
    mov ecx, #4
1:  cbz rsi, 2f
    ldr t0, [rsi, #8]
    cmp t0, rdi
    b.eq 2f
    add rcx, rcx, #1
    ldr rsi, [rsi]
    b 1b
2:  lsr rcx, rcx, #2
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, rcx
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.pl 199f
    POP x30
    b jj_nosteps
199:
    cbnz rsi, 3f
    PUSH rax
    PUSH rdi
    mov edi, #32
    bl jj_alloc
    mov rsi, rax
    POP rdi
    POP rax
    ldr rcx, [r8, #8]
    str rcx, [rsi]
    str rsi, [r8, #8]
    str rdi, [rsi, #8]
3:  str rax, [rsi, #16]
    str rdx, [rsi, #24]
    POP x30
    ret

# The member rsi, rcx its length, of the namespace rdx -> rax = its record {next, address, length, -, tag, payload}, 0 = none.
# Clobbers rdi, r8, r9.
jj_nsfind:
    PUSH x30
    ldr rax, [rdx]
1:  cbz rax, 3f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.pl 199f
    POP x30
    b jj_nosteps
199:
    ldr t0, [rax, #16]
    cmp t0, rcx
    b.ne 2f
    ldr rdi, [rax, #8]
    mov r8, rsi
    mov r9, rcx
    add rcx, rcx, #128
    bl jj_cost
    mov rcx, r9
    cmp rcx, #0                     // (none: the same)
    b.eq 77f
    REPE_CMPSB
77: mov rsi, r8
    mov rcx, r9
    b.eq 3f
2:  ldr rax, [rax]
    b 1b
3:  POP x30
    ret

# That member = r10, r11.  Clobbers all but rbx, rbp, r12 to r15.
jj_nsset:
    PUSH x30
    bl jj_nsfind
    cbnz rax, 1f
    PUSH rcx
    mov edi, #48
    bl jj_alloc
    POP rcx
    ldr rdi, [rdx]
    str rdi, [rax]
    str rax, [rdx]
    str rsi, [rax, #8]
    str rcx, [rax, #16]
1:  str r10, [rax, #32]
    str r11, [rax, #40]
    POP x30
    ret

# What the node rdi (a name, names, a member) stands for = rax, rdx.
jj_assign:
    PUSH x30
    ldr ecx, [rdi]
    cmp ecx, #K_NAME
    b.ne 1f
    ldr rdi, [rdi, #N_A]
    POP x30
    b jj_set
1:  cmp ecx, #K_NSREF
    b.ne 3f
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rdi
    mov r12, rax
    mov r13, rdx
    ldr rdi, [rbx, #N_A]
    bl jj_look
    uxtb t0w, eax
    cmp t0w, #V_NS
    b.eq 2f
    // FAIL ns
    LA rsi, jx_ns
    b jj_fail
2:  ldr rsi, [rbx, #N_B]
    ldr rcx, [rbx, #N_C]
    mov r10, r12
    mov r11, r13
    bl jj_nsset
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
3:  PUSH rbx                        // K_TUPLE
    PUSH r12
    PUSH r13
    ldr rbx, [rdi, #N_A]
    bl jj_list
    mov r12, rax
    mov r13, rdx
4:  cbz rbx, 5f
    cbz r12, 6f
    mov rdi, rbx
    ldr rax, [r13]
    ldr rdx, [r13, #8]
    bl jj_assign
    ldr rbx, [rbx, #N_NEXT]
    add r13, r13, #16
    sub r12, r12, #1
    b 4b
5:  cbz r12, 7f
6:
    // FAIL unpack
    LA rsi, jx_unpack
    b jj_fail
7:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# ---- statements -------------------------------------------------------------------------------------------------------------

# The statements rdi -> eax = 0, or 1 when `break` and 2 when `continue` ended them.
jj_body:
    PUSH x30
.Ljj_body_in:
    PUSH rbx
    mov rbx, rdi
    bl jj_in
1:  mov eax, #0
    cbz rbx, 9f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    mov rdi, rbx
    ldr rbx, [rbx, #N_NEXT]
    ldr eax, [rdi, #N_POS]
    adrp t0, jj_at
    str rax, [t0, :lo12:jj_at]
    bl jj_stmt
    cbz eax, 1b
9:  adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    sub t0, t0, #1
    adrp t2, jj_deep
    str t0, [t2, :lo12:jj_deep]
    POP rbx
    POP x30
    ret

jj_stmt:
    PUSH x30
    ldr eax, [rdi]
    LA rcx, jj_stab
    ldrsw rax, [rcx, rax, lsl #2]
    add rax, rax, rcx
    br rax
.balign 4
jj_stab:
    .long .Ls_data - jj_stab, .Ls_out - jj_stab, .Ls_if - jj_stab, .Ls_for - jj_stab
    .long .Ls_set - jj_stab, .Ls_setb - jj_stab, .Ls_macro - jj_stab, .Ls_filb - jj_stab
    .long .Ls_break - jj_stab, .Ls_cont - jj_stab, .Ls_body - jj_stab

.balign 4
.Ls_data:
    ldr rax, [rdi, #N_T]
    ldr rdx, [rdi, #N_P]
    bl jj_outv
    mov eax, #0
    POP x30
    ret
.Ls_out:
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    bl jj_outv
    mov eax, #0
    POP x30
    ret
.Ls_break:
    mov eax, #1
    POP x30
    ret
.Ls_cont:
    mov eax, #2
    POP x30
    ret
.Ls_body:
    ldr rdi, [rdi, #N_C]
    b .Ljj_body_in

.Ls_if:
    PUSH rdi
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    bl jj_true
    POP rdi
    ldr rax, [rdi, #N_C]
    ldr rdi, [rdi, #N_B]
    b.ne 1f
    mov rdi, rax
1:  b .Ljj_body_in

.Ls_set:
    PUSH rdi
    ldr rdi, [rdi, #N_B]
    bl jj_ev
    POP rdi
    ldr rdi, [rdi, #N_A]
    bl jj_assign
    mov eax, #0
    POP x30
    ret

.Ls_macro:
    PUSH rbx
    mov rbx, rdi
    mov edi, #16
    bl jj_alloc
    str rbx, [rax]
    adrp t0, jj_fr
    ldr rcx, [t0, :lo12:jj_fr]
    str rcx, [rax, #8]
    mov rdx, rax
    mov eax, #V_MACRO
    ldr rdi, [rbx, #N_A]
    bl jj_set
    POP rbx
    mov eax, #0
    POP x30
    ret

# The body of a block that stands in a frame of its own and whose output becomes a text -> rax, rdx, and ecx = 0; or ecx as
# jj_body has it
# when `break` or `continue` left it: its text is gone then.  rdi = the statements.
jj_block:
    PUSH x30
    PUSH rbx
    adrp t0, jj_op
    ldr rbx, [t0, :lo12:jj_op]
    PUSH rdi
    bl jj_push
    POP rdi
    bl jj_body
    PUSH rax
    bl jj_pop
    POP rcx
    mov rdi, rbx
    cbnz ecx, 1f
    bl jj_take
    mov ecx, #0
    POP rbx
    POP x30
    ret
1:  adrp t0, jj_op
    str rdi, [t0, :lo12:jj_op]
    POP rbx
    POP x30
    ret

.Ls_setb:
.Ls_filb:
    PUSH rbx
    mov rbx, rdi
    ldr rdi, [rdi, #N_C]
    bl jj_block
    cbnz ecx, 9f
    ldr rdi, [rbx, #N_B]
    cbz rdi, 1f
    adrp t0, jj_cap
    str rax, [t0, :lo12:jj_cap]
    adrp t0, jj_cap+8
    str rdx, [t0, :lo12:jj_cap+8]
    bl jj_ev
1:  ldr t0w, [rbx]
    cmp t0w, #S_FILB
    b.eq 2f
    ldr rdi, [rbx, #N_A]
    bl jj_assign
    b 3f
2:  bl jj_istext
    bl jj_outv
3:  mov ecx, #0
9:  mov eax, ecx
    POP rbx
    POP x30
    ret

.Ls_for:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rbx, rdi
    ldr rdi, [rbx, #N_B]
    bl jj_ev
    bl jj_list
    mov r12, rax                    // how many,
    mov r13, rdx                    // the values
    ldr t0, [rbx, #N_T]
    cbz t0, 4f
    mov rdi, r12                    // with a condition: those it holds for
    lsl rdi, rdi, #4
    bl jj_alloc
    PUSH rax
    mov r14, rax
    mov r15, r12
1:  cbz r15, 3f
    bl jj_push
    ldr rdi, [rbx, #N_A]
    ldr rax, [r13]
    ldr rdx, [r13, #8]
    bl jj_assign
    ldr rdi, [rbx, #N_T]
    bl jj_ev
    bl jj_true
    b.eq 2f
    ldr rax, [r13]
    ldr rdx, [r13, #8]
    str rax, [r14]
    str rdx, [r14, #8]
    add r14, r14, #16
2:  bl jj_pop
    add r13, r13, #16
    sub r15, r15, #1
    b 1b
3:  POP r13
    mov r12, r14
    sub r12, r12, r13
    lsr r12, r12, #4
4:  cbnz r12, 5f
45: bl jj_push
    ldr rdi, [rbx, #N_D]
    bl jj_body
    mov r12d, eax
    bl jj_pop
    mov eax, r12d
    b 9f
5:  mov edi, #32
    bl jj_alloc
    mov r14, rax
    str r13, [r14]
    str r12, [r14, #8]
    mov r15d, #0
    str r15, [r14, #24]             // 1: a round came to its end; if none did, "else" is run (so jinja2, also after "continue" and "break")
6:  str r15, [r14, #16]
    bl jj_push
    ldr rdi, [rbx, #N_A]
    ldr rax, [r13]
    ldr rdx, [r13, #8]
    bl jj_assign
    mov eax, #V_LOOP
    mov rdx, r14
    adrp t0, jj_loop
    ldr rdi, [t0, :lo12:jj_loop]
    bl jj_set
    ldr rdi, [rbx, #N_C]
    bl jj_body
    PUSH rax
    bl jj_pop
    POP rax
    cmp eax, #1
    b.eq 7f
    cbnz eax, 65f
    mov t0, #1
    str t0, [r14, #24]
65: add r13, r13, #16
    add r15, r15, #1
    cmp r15, r12
    b.lo 6b
7:  ldr t0, [r14, #24]
    cbz t0, 45b
    mov eax, #0
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# ---- expressions ------------------------------------------------------------------------------------------------------------

# The expression rdi -> rax, rdx.
jj_ev:
    PUSH x30
.Ljj_ev_in:
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.pl 199f
    POP x30
    b jj_nosteps
199:
    adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    add t0, t0, #1
    adrp t2, jj_deep
    str t0, [t2, :lo12:jj_deep]
    adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    cmp t0, #JJ_DEEP
    b.hi 1f
    bl .Le_go
    adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    sub t0, t0, #1
    adrp t2, jj_deep
    str t0, [t2, :lo12:jj_deep]
    POP x30
    ret
1:
    // FAIL deep
    LA rsi, jx_deep
    b .Ljj_fail_in
.Le_go:
    PUSH x30
    ldr eax, [rdi]
    LA rcx, jj_etab
    ldrsw rax, [rcx, rax, lsl #2]
    add rax, rax, rcx
    br rax
.balign 4
jj_etab:
    .long .Le_const - jj_etab, .Le_name - jj_etab, .Le_attr - jj_etab, .Le_item - jj_etab, .Le_slice - jj_etab
    .long .Le_call - jj_etab, .Le_filt - jj_etab, .Le_test - jj_etab, .Le_not - jj_etab, .Le_neg - jj_etab
    .long .Le_pos - jj_etab, .Le_add - jj_etab, .Le_sub - jj_etab, .Le_mul - jj_etab, .Le_fdiv - jj_etab
    .long .Le_mod - jj_etab, .Le_cmp - jj_etab, .Le_and - jj_etab, .Le_or - jj_etab, .Le_cat - jj_etab
    .long .Le_cond - jj_etab, .Le_list_in - jj_etab, .Le_tuple - jj_etab, .Le_dict - jj_etab, .Le_capt - jj_etab

.balign 4
.Le_const:
    ldr rax, [rdi, #N_T]
    ldr rdx, [rdi, #N_P]
    POP x30
    ret
.Le_name:
    ldr rdi, [rdi, #N_A]
    POP x30
    b jj_look
.Le_capt:
    adrp t0, jj_cap
    ldr rax, [t0, :lo12:jj_cap]
    adrp t0, jj_cap+8
    ldr rdx, [t0, :lo12:jj_cap+8]
    POP x30
    ret
.Le_slice:
                                    // (only inside K_ITEM)
.Le_undef:
    mov eax, #0
    mov edx, #0
    POP x30
    ret
.Le_true:
    mov eax, #V_BOOL
    mov edx, #1
    POP x30
    ret
.Le_false:
    mov eax, #V_BOOL
    mov edx, #0
    POP x30
    ret

.Le_and:
    PUSH rdi
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    bl jj_true
    POP rdi
    b.eq 1f
    ldr rdi, [rdi, #N_B]
    b .Ljj_ev_in
1:  POP x30
    ret
.Le_or:
    PUSH rdi
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    bl jj_true
    POP rdi
    b.ne 1f
    ldr rdi, [rdi, #N_B]
    b .Ljj_ev_in
1:  POP x30
    ret
.Le_not:
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    bl jj_true
    b.eq .Le_true
    b .Le_false
.Le_cond:
    PUSH rdi
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    bl jj_true
    POP rdi
    ldr rax, [rdi, #N_C]
    ldr rdi, [rdi, #N_B]
    b.ne .Ljj_ev_in
    mov rdi, rax
    cbnz rdi, .Ljj_ev_in
    b .Le_undef

.Le_neg:
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    bl jj_whole
    neg rdx, rdx
    POP x30
    b jj_range
.Le_pos:
    ldr rdi, [rdi, #N_A]
    bl jj_ev

# rax, rdx has to be a whole number (or true, false) -> rax = V_INT, with V_CLI as it was, rdx.  Keeps the other registers.
    POP x30
jj_whole:
    uxtb t0w, eax
    cmp t0w, #V_INT
    b.eq 1f
    uxtb t0w, eax
    cmp t0w, #V_BOOL
    b.ne 2f
    mov eax, #V_INT
1:  ret
2:
    // FAIL type
    LA rsi, jx_type
    b jj_fail

# The whole number rdx: from -2^62 to 2^62-1, as every one here.  Sums and steps of a slice stay within 64 bits by that.
# Clobbers rcx.
jj_range:
    mov rcx, #(1<<62)
    adds rcx, rcx, rdx
    b.mi 1f
    ret
1:
    // FAIL range
    LA rsi, jx_range
    b jj_fail

# The two sides of the node rdi -> rdi, rsi = the left one; rax, rdx = the right one.
.Le_two:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rdi
    ldr rdi, [rbx, #N_A]
    bl jj_ev
    mov r12, rax
    mov r13, rdx
    ldr rdi, [rbx, #N_B]
    bl jj_ev
    mov rdi, r12
    mov rsi, r13
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
# The same, both whole -> rsi, rdx, and rax = the tag of what comes of them: V_INT, the client's when one of them is.
# .Le_ints: once they
# are there.
.Le_twoi:
    PUSH x30
    bl .Le_two
    b .Le_ints_in
.Le_ints:
    PUSH x30
.Le_ints_in:
    bl jj_whole
    PUSH rax
    mov rax, rdi
    mov t0, rdx
    mov rdx, rsi
    mov rsi, t0
    bl jj_whole
    mov t0, rdx
    mov rdx, rsi
    mov rsi, t0
    POP rcx
    orr rax, rax, rcx
    POP x30
    ret

.Le_add:
    bl .Le_two
    uxtb ecx, eax
    uxtb t0w, edi
    cmp t0w, #V_STR
    b.eq 1f
    uxtb t0w, edi
    cmp t0w, #V_LIST
    b.eq 2f
    uxtb t0w, edi
    cmp t0w, #V_TUPLE
    b.eq 2f
    bl .Le_ints
    add rdx, rdx, rsi
    POP x30
    b jj_range
1:  cmp ecx, #V_STR
    b.ne 9f
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    PUSH rax
    PUSH rdx
    mov rdx, rdi
    lsr rdx, rdx, #8
    bl jj_out
    POP rsi
    POP rdx
    lsr rdx, rdx, #8
    bl jj_out
    POP rdi
    b .Ljj_take_in
2:  uxtb t0w, edi
    cmp ecx, t0w
    b.ne 9f
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rax
    mov r14, rdx
    lsr rdi, rdi, #8
    lsr rax, rax, #8
    add rdi, rdi, rax
    lsl rdi, rdi, #4
    bl jj_alloc
    mov rdx, rax
    mov rdi, rax
    mov rsi, r12
    mov rcx, rbx
    lsr rcx, rcx, #8
    add rcx, rcx, rcx
    REP_MOVSQ
    mov rsi, r14
    mov rcx, r13
    lsr rcx, rcx, #8
    add rcx, rcx, rcx
    REP_MOVSQ
    mov rax, r13
    bfi rax, xzr, #0, #8
    add rax, rax, rbx               // both counts, one kind
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
9:
    // FAIL type
    LA rsi, jx_type
    b .Ljj_fail_in

.Le_sub:
    bl .Le_twoi
    sub rsi, rsi, rdx
    mov rdx, rsi
    POP x30
    b jj_range
.Le_mul:
    bl .Le_two
    uxtb t0w, eax
    cmp t0w, #V_STR
    b.ne 1f
    mov t0, rax
    mov rax, rdi
    mov rdi, t0
    mov t0, rdx
    mov rdx, rsi
    mov rsi, t0
1:  uxtb t0w, edi
    cmp t0w, #V_STR
    b.eq 2f
    bl .Le_ints
    mov rdi, rax
    mov r8, rdx                     // the amount of the one,
    tbz r8, #63, 11f
    neg r8, r8
11: cbz r8, 13f
    mov r9, rsi                     // of the other,
    tbz r9, #63, 12f
    neg r9, r9
12: mov r10, rdx
    mov edx, #0
    mov rax, #(1<<62)
    udiv rax, rax, r8               // and how large that may be
    mov rdx, r10
    cmp r9, rax
    b.hi 14f
13: mul rdx, rdx, rsi
    mov rax, rdi
    POP x30
    b jj_range
14:
    // FAIL range
    LA rsi, jx_range
    b .Ljj_fail_in
2:  bl jj_whole                     // a text so many times
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rdx
    mov r12, rdi
    lsr r12, r12, #8
    mov r13, rsi
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
3:  cmp rbx, #0
    b.le 4f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    mov rsi, r13
    mov rdx, r12
    bl jj_out
    sub rbx, rbx, #1
    b 3b
4:  POP rdi
    POP r13
    POP r12
    POP rbx
    b .Ljj_take_in

# The quotient of rsi and rdx, rounded down -> rax, and the rest, with the sign of the divisor -> r8.
.Le_div:
    mov rcx, rdx
    cbnz rcx, 1f
    // FAIL zero
    LA rsi, jx_zero
    b jj_fail
1:  mov rax, rsi
    mov r9, rsi
    tbz rax, #63, 2f
    neg rax, rax
2:  mov r8, rcx
    tbz r8, #63, 3f
    neg r8, r8
3:  mov edx, #0
    udiv t0, rax, r8                // of the amounts
    msub rdx, t0, r8, rax
    mov rax, t0
    eor r9, r9, rcx
    cmp r9, #0
    b.pl 4f
    neg rax, rax                    // signs differ: towards minus infinity
    cbz rdx, 4f
    sub rax, rax, #1
4:  mov r8, rax
    mul r8, r8, rcx
    neg r8, r8
    add r8, r8, rsi
    ret
.Le_fdiv:
    bl .Le_twoi
    mov rdi, rax
    bl .Le_div
    mov rdx, rax
    mov rax, rdi
    POP x30
    b jj_range
.Le_mod:
    bl .Le_twoi
    mov rdi, rax
    bl .Le_div
    mov rdx, r8
    mov rax, rdi
    POP x30
    ret

.Le_cat:
    PUSH rbx
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    ldr rbx, [rdi, #N_A]
1:  mov rdi, rbx
    bl jj_ev
    bl jj_outv
    ldr rbx, [rbx, #N_NEXT]
    cbnz rbx, 1b
    POP rdi
    POP rbx
    b .Ljj_take_in

.Le_tuple:
    bl .Le_list
    add rax, rax, #1                // V_TUPLE
    POP x30
    ret
.Le_list:
    PUSH x30
.Le_list_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    ldr rbx, [rdi, #N_A]
    bl .Le_count
    mov r12, rcx
    mov rdi, rcx
    lsl rdi, rdi, #4
    bl jj_alloc
    PUSH rax
    mov r13, rax
1:  cbz rbx, 2f
    mov rdi, rbx
    bl jj_ev
    str rax, [r13]
    str rdx, [r13, #8]
    add r13, r13, #16
    ldr rbx, [rbx, #N_NEXT]
    b 1b
2:  POP rdx
    mov rax, r12
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Le_count:
                                    // the nodes of the list rbx -> rcx
    mov ecx, #0
    mov rdx, rbx
1:  cbz rdx, 2f
    add rcx, rcx, #1
    ldr rdx, [rdx, #N_NEXT]
    b 1b
2:  ret

.Le_dict:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    ldr rbx, [rdi, #N_A]
    bl .Le_count
    mov rdi, rcx
    lsl rdi, rdi, #5
    bl jj_alloc
    mov r12, rax
    mov r13d, #0
1:  cbz rbx, 2f
    ldr rdi, [rbx, #N_A]
    bl jj_ev
    mov r14, rax
    mov r15, rdx
    ldr rdi, [rbx, #N_B]
    bl jj_ev
    mov rdi, r14
    mov rsi, r15
    mov r8, r12
    mov r9, r13
    bl jj_put
    mov r13, r9
    ldr rbx, [rbx, #N_NEXT]
    b 1b
2:  mov rdx, r12
    mov rax, r13
    lsl rax, rax, #8
    orr rax, rax, #V_MAP
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The key rdi, rsi with the value rax, rdx into the pairs r8, r9 of them so far (there is room) -> r9 = how many now.  A key
# that is
# there takes the new value and keeps its place.
jj_put:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rbx, r8
    mov r12, rdi
    mov r13, rsi
    mov r14, rax
    mov r15, rdx
    PUSH r9
    PUSH r9
    bl .Lf_hashk
1:  ldr t0, [sp]
    cbz t0, 3f
    ldr rax, [rbx]
    uxtb t0w, r12d
    cmp t0w, #V_STR
    b.ne 15f
    cmp rax, r12                    // (most differ in length)
    b.ne 2f
15: mov rdi, r12
    mov rsi, r13
    ldr rdx, [rbx, #8]
    bl jj_eq
    b.eq 4f
2:  add rbx, rbx, #32
    ldr t0, [sp]
    sub t0, t0, #1
    str t0, [sp]
    b 1b
3:  ldr t0, [sp, #16]
    add t0, t0, #1
    str t0, [sp, #16]
    str r12, [rbx]
    str r13, [rbx, #8]
4:  str r14, [rbx, #16]
    str r15, [rbx, #24]
    POP r9
    POP r9
    mov rcx, r9
    bl jj_cost
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

.Le_cmp:
    PUSH rbx
    PUSH r12
    PUSH r13
    ldr rbx, [rdi, #N_B]
    ldr rdi, [rdi, #N_A]
    bl jj_ev
1:  mov r12, rax                    // what stands on the left
    mov r13, rdx
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rdi, [rbx, #N_A]
    bl jj_ev
    PUSH rax
    PUSH rdx
    mov rdi, r12
    mov rsi, r13
    ldr ecx, [rbx, #N_D]
    bl jj_rel
    POP rdx
    POP rax
    cbz ecx, 2f
    ldr rbx, [rbx, #N_NEXT]
    cbnz rbx, 1b
    mov ecx, #1
2:  mov eax, #V_BOOL
    mov edx, ecx
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# rdi, rsi and rax, rdx in the relation ecx (CO_*)? -> ecx = 1 or 0.
jj_rel:
    PUSH x30
    PUSH rbx
    mov ebx, ecx
    cmp ecx, #CO_NE
    b.hi 1f
    bl jj_eq
    cset ecx, eq
    b 5f
1:  cmp ecx, #CO_IN
    b.lo 2f
    bl jj_isin
    mov ecx, eax
    b 5f
2:  cmp ecx, #CO_LE
    b.ls 3f
    mov t0, rdi                     // a > b is b < a
    mov rdi, rax
    mov rax, t0
    mov t0, rsi
    mov rsi, rdx
    mov rdx, t0
    sub ebx, ebx, #(CO_GT-CO_LT)
3:  bl jj_order
    cset ecx, hi
    cset edx, lo
    cmp ebx, #CO_LT
    b.ne 4f
    mov ecx, edx
    POP rbx
    POP x30
    ret
4:  eor ecx, ecx, #1
    uxtb ecx, ecx
    POP rbx
    POP x30
    ret
5:
                                    // != and not in
    tbz ebx, #0, 6f
    eor ecx, ecx, #1
6:  POP rbx
    POP x30
    ret

# ---- members, indices, calls ------------------------------------------------------------------------------------------------

.Le_attr:
    PUSH rdi
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    POP rdi
    ldr rsi, [rdi, #N_B]
    ldr rcx, [rdi, #N_C]

# The member rsi, rcx its length, of rax, rdx -> rax, rdx.
jj_attr:
    uxtb edi, eax
    cmp edi, #V_MAP
    b.ne 1f
    bl jj_ismeth
    b.lo 0f
    mov eax, #V_METH
    POP x30
    ret
0:  mov rdi, rcx
    lsl rdi, rdi, #8
    mov t0, #V_STR
    orr rdi, rdi, t0
    bl jj_mget
    b.hs 9f
    b .Le_undef
1:  cmp edi, #V_NS
    b.ne 2f
    bl jj_nsfind
    cbz rax, .Le_undef
    ldr rdx, [rax, #40]
    ldr rax, [rax, #32]
    POP x30
    ret
2:  cmp edi, #V_LOOP
    b.eq 4f
    cbz edi, 25f
    cmp edi, #V_MACRO               // (its name, its arguments: nobody asks for them)
    b.ne 3f
25:
    // FAIL undef
    LA rsi, jx_undef
    b .Ljj_fail_in
3:  cmp edi, #V_STR
    b.eq 35f
    cmp edi, #V_LIST
    b.eq 35f
    b .Le_undef
35: bl jj_ismeth
    b.lo .Le_undef
    mov eax, #V_METH
9:  POP x30
    ret
4:  mov r8, rdx                     // loop.*
    LA rdi, jj_loops
    mov rdx, rcx
    PUSH r8
    bl jr_row
    POP r8
    cbz rax, .Le_undef
    ldrb ecx, [rax]
    ldr rdx, [r8, #16]
    ldr r9, [r8, #8]                // the count
    mov eax, #V_INT
    cmp ecx, #1
    b.lo 7f                         // 0 index0
    b.eq 6f                         // 1 index
    cmp ecx, #3
    b.lo 41f                        // 2 first
    b.eq 42f                        // 3 last
    cmp ecx, #5
    b.lo 43f                        // 4 length
    b.eq 44f                        // 5 revindex
    cmp ecx, #7
    b.lo 45f                        // 6 revindex0
    b.eq 46f                        // 7 previtem
    cmp ecx, #9
    b.hi 48f                        // 10 depth0
    b.eq 49f                        // 9 depth
    add rdx, rdx, #1                // 8 nextitem
    cmp rdx, r9
    b.hs .Le_undef
    b 47f
41: cbz rdx, .Le_true
    b .Le_false
42: add rdx, rdx, #1
    cmp rdx, r9
    b.eq .Le_true
    b .Le_false
43: mov rdx, r9
    POP x30
    ret
44: add r9, r9, #1
45: sub r9, r9, rdx
    sub r9, r9, #1
    mov rdx, r9
    POP x30
    ret
46: cbz rdx, .Le_undef
    sub rdx, rdx, #1
47: lsl rdx, rdx, #4
    ldr t0, [r8]
    add rdx, rdx, t0
    ldr rax, [rdx]
    ldr rdx, [rdx, #8]
    POP x30
    ret
48: mov edx, #0
    POP x30
    ret
49: mov edx, #1
    POP x30
    ret
6:  add rdx, rdx, #1
7:  POP x30
    ret
.macro LO name, id
    .asciz "\name"
    .byte \id, 0, 0, 0
.endm
jj_loops:
    LO "index0", 0
    LO "index", 1
    LO "first", 2
    LO "last", 3
    LO "length", 4
    LO "revindex", 5
    LO "revindex0", 6
    LO "previtem", 7
    LO "nextitem", 8
    LO "depth", 9                   // (no loop is recursive)
    LO "depth0", 10
    .byte 0

# Has the kind edi (V_MAP, V_STR, V_LIST) a method of the name rsi, rcx its length? -> the flag C clear.  Keeps every other
# register but
# rdi.
.balign 4
jj_ismeth:
    PUSH x30
    PUSH rax
    PUSH rcx
    PUSH rdx
    PUSH r8
    PUSH r9
    mov rdx, rcx
    LA rax, jj_ofmap
    cmp edi, #V_MAP
    b.eq 1f
    LA rax, jj_ofstr
    cmp edi, #V_STR
    b.eq 1f
    LA rax, jj_oflist
1:  mov rdi, rax
    bl jr_row
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    sub t0, t0, #32
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    cmp rax, #1                     // (0: the flag C)
    POP r9
    POP r8
    POP rdx
    POP rcx
    POP rax
    POP x30
    ret
.macro ME name
    .asciz "\name"
    .byte 0, 0, 0, 0
.endm
jj_ofmap:
                                    // all that Python's dict has,
    ME clear
    ME copy
    ME fromkeys
    ME get
    ME items
    ME keys
    ME pop
    ME popitem
    ME setdefault
    ME update
    ME values
    .byte 0
jj_ofstr:
                                    // its str,
    ME capitalize
    ME casefold
    ME center
    ME count
    ME encode
    ME endswith
    ME expandtabs
    ME find
    ME format
    ME format_map
    ME index
    ME isalnum
    ME isalpha
    ME isascii
    ME isdecimal
    ME isdigit
    ME isidentifier
    ME islower
    ME isnumeric
    ME isprintable
    ME isspace
    ME istitle
    ME isupper
    ME join
    ME ljust
    ME lower
    ME lstrip
    ME maketrans
    ME partition
    ME removeprefix
    ME removesuffix
    ME replace
    ME rfind
    ME rindex
    ME rjust
    ME rpartition
    ME rsplit
    ME rstrip
    ME split
    ME splitlines
    ME startswith
    ME strip
    ME swapcase
    ME title
    ME translate
    ME upper
    ME zfill
    .byte 0
jj_oflist:
                                    // and its list
    ME append
    ME clear
    ME copy
    ME count
    ME extend
    ME index
    ME insert
    ME pop
    ME remove
    ME reverse
    ME sort
    .byte 0

.balign 4
.Le_item:
    PUSH rbx
    PUSH r12
    PUSH r13
    ldr rbx, [rdi, #N_B]
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    mov r12, rax
    mov r13, rdx
    ldr t0w, [rbx]
    cmp t0w, #K_SLICE
    b.eq .Li_slice
    mov rdi, rbx
    bl jj_ev
    mov rdi, rax
    mov rsi, rdx
    mov rax, r12
    mov rdx, r13
    POP r13
    POP r12
    POP rbx

# The item rdi, rsi of rax, rdx -> rax, rdx.
    b .Ljj_item_in
jj_item:
    PUSH x30
.Ljj_item_in:
    uxtb ecx, eax
    cbnz ecx, 1f
    // FAIL undef
    LA rsi, jx_undef
    b .Ljj_fail_in
1:  cmp ecx, #V_MAP
    b.ne 3f
    PUSH rdi
    PUSH rsi
    PUSH rdx
    PUSH rax
    bl jj_mget
    b.lo 2f
    POP rdi
    POP rdi
    POP rdi
    POP rdi
    POP x30
    ret
2:  POP rax
    POP rdx
    POP rsi
    POP rdi
    b 5f
3:  uxtb t0w, edi
    cmp t0w, #V_INT
    b.eq 4f
    uxtb t0w, edi
    cmp t0w, #V_BOOL
    b.ne 5f
4:  cmp ecx, #V_LIST
    b.eq 6f
    cmp ecx, #V_TUPLE
    b.eq 6f
    cmp ecx, #V_STR
    b.eq 8f
    b .Le_undef
5:  uxtb t0w, edi                   // a name in brackets is a member, too
    cmp t0w, #V_STR
    b.ne .Le_undef
    mov rcx, rdi
    lsr rcx, rcx, #8
    b jj_attr
6:  lsr rax, rax, #8
    tbz rsi, #63, 7f
    adds rsi, rsi, rax
    b.mi .Le_undef
7:  cmp rsi, rax
    b.hs .Le_undef
    lsl rsi, rsi, #4
    ldr rax, [rdx, rsi]
    add t0, rdx, rsi
    ldr rdx, [t0, #8]
    POP x30
    ret
8:  PUSH rbx                        // a character of a text
    mov rbx, rsi
    lsr rax, rax, #8
    mov rsi, rdx
    mov rcx, rax
    PUSH rdx
    PUSH rax
    bl jj_chars
    POP rdi
    POP rsi
    add rdi, rdi, rsi
    tbz rbx, #63, 85f
    adds rbx, rbx, rax
    b.mi 9f
85: cmp rbx, rax
    b.hs 9f
    mov rax, rbx
    bl jj_skip
    bl jj_point
    mov rax, rdx
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    mov rdx, rsi
    POP rbx
    POP x30
    ret
9:  POP rbx
    b .Le_undef

# r12, r13 [ the slice rbx ]
.Li_slice:
    uxtb ecx, r12d
    cbnz ecx, 1f
    // FAIL undef
    LA rsi, jx_undef
    b jj_fail
1:  sub sp, sp, #48                 // start, stop, step, count
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    sub t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    ldr rdi, [rbx, #N_C]
    mov ecx, #1
    bl .Li_part
    str rdx, [sp, #16]
    cbnz rdx, 2f
    // FAIL zero
    LA rsi, jx_zero
    b jj_fail
2:  mov rcx, r12
    lsr rcx, rcx, #8
    uxtb t0w, r12d
    cmp t0w, #V_STR
    b.ne 3f
    mov rsi, r13
    bl jj_chars
    mov rcx, rax
    b 4f
3:  uxtb t0w, r12d
    cmp t0w, #V_LIST
    b.eq 4f
    uxtb t0w, r12d
    cmp t0w, #V_TUPLE
    b.eq 4f
    // FAIL type
    LA rsi, jx_type
    b jj_fail
4:  str rcx, [sp, #24]
    mov ecx, #0                     // the bounds, as Python sets them right
    ldr t0, [sp, #16]
    cmp t0, #0
    b.gt 5f
    ldr rcx, [sp, #24]
    sub rcx, rcx, #1
5:  ldr rdi, [rbx, #N_A]
    bl .Li_part
    ldr r9, [sp, #24]
    ldr r10, [sp, #16]
    bl .Li_bound
    str rdx, [sp]
    ldr rcx, [sp, #24]
    ldr t0, [sp, #16]
    cmp t0, #0
    b.gt 6f
    mov rcx, #-1
6:  ldr rdi, [rbx, #N_B]
    bl .Li_part
    ldr r9, [sp, #24]
    ldr r10, [sp, #16]
    bl .Li_bound
    str rdx, [sp, #8]
    ldr rsi, [sp]
    ldr rcx, [sp, #16]
    uxtb t0w, r12d
    cmp t0w, #V_STR
    b.eq .Li_str
    cmp rcx, #1
    b.ne .Li_far
    subs rdx, rdx, rsi              // step 1: the same values, seen from start to stop
    b.gt 8f
    mov edx, #0
8:  mov rax, rdx
    lsl rax, rax, #8
    bfi rax, r12, #0, #8
    lsl rsi, rsi, #4
    add rdx, r13, rsi
.Li_out:
    add sp, sp, #48
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Li_far:
                                    // another step: a new list
    ldr rdi, [sp, #24]
    lsl rdi, rdi, #4
    bl jj_alloc
    mov r8, rax
    mov rdi, rax
    ldr rsi, [sp]
    ldr rcx, [sp, #16]
1:  ldr rax, [sp, #8]
    bl .Li_more
    b.hs 2f
    mov rdx, rsi
    lsl rdx, rdx, #4
    ldr rax, [r13, rdx]
    str rax, [rdi]
    add t0, r13, rdx
    ldr rax, [t0, #8]
    str rax, [rdi, #8]
    add rdi, rdi, #16
    add rsi, rsi, rcx
    b 1b
2:  mov rax, rdi
    sub rax, rax, r8
    lsl rax, rax, #4                // 16 bytes each, and the count from the bit 8 on
    bfi rax, r12, #0, #8
    mov rdx, r8
    b .Li_out
.Li_more:
                                    // is rsi before the stop rax, in the direction of rcx? -> the flag C
    tbnz rcx, #63, 1f
    cmp rsi, rax
    b.lt 2f
    cmp xzr, xzr
    ret
1:  cmp rax, rsi
    b.lt 2f
    cmp xzr, xzr
    ret
2:  cmn xzr, xzr
    ret
.Li_str:
    cmp rcx, #1
    b.ne 3f
    subs rdx, rdx, rsi
    b.gt 1f
    mov edx, #0
1:  mov rbx, rdx
    mov rax, rsi
    mov rdi, r12
    lsr rdi, rdi, #8
    add rdi, rdi, r13
    mov rsi, r13
    bl jj_skip
    mov rdx, rsi
    mov rax, rbx
    bl jj_skip
    mov rax, rsi
    sub rax, rax, rdx
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    b .Li_out
3:  mov rax, r12                    // (backwards, or every n-th: by way of the list of its characters)
    mov rdx, r13
    bl jj_list
    mov r13, rdx
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    ldr rbx, [sp, #16]
4:  mov rsi, rbx
    ldr rcx, [sp, #32]
    ldr rax, [sp, #24]
    tbnz rcx, #63, 5f
    cmp rsi, rax
    b.ge 7f
    b 6f
5:  cmp rsi, rax
    b.le 7f
6:  lsl rsi, rsi, #4
    ldr rdx, [r13, rsi]
    add t0, r13, rsi
    ldr rsi, [t0, #8]
    lsr rdx, rdx, #8
    bl jj_out
    ldr t0, [sp, #32]
    add rbx, rbx, t0
    b 4b
7:  POP rdi
    bl jj_take
    b .Li_out

# The number the node rdi is, or rcx when it is none or `none` -> rdx; r8d = 1: it is rcx.
.Li_part:
    PUSH x30
    mov rdx, rcx
    mov r8d, #1
    cbz rdi, 1f
    PUSH rcx
    bl jj_ev
    POP rcx
    mov r8d, #0
    uxtb t0w, eax
    cmp t0w, #V_NONE
    b.eq 199f
    POP x30
    b jj_whole
199:
    mov rdx, rcx
    mov r8d, #1
1:  POP x30
    ret

# The bound rdx of a slice into the list of r9 with the step r10: a negative one counts from the end; at most the count, at
# least 0 (backwards: one less).
.Li_bound:
    cbnz r8d, 5f
    mov rcx, r9
    tbz rdx, #63, 1f
    add rdx, rdx, rcx
1:  mov eax, #0                     // the lowest
    cmp r10, #0
    b.gt 2f
    sub rax, rax, #1
    sub rcx, rcx, #1
2:  cmp rdx, rax
    csel rdx, rax, rdx, lt
    cmp rdx, rcx
    b.le 5f
    mov rdx, rcx
5:  ret

# What a filter, a method or a function gets: a frame of the caller's, at rbp.
.equ FR_V, 0                        // the value,
.equ FR_A, 16                       // up to four arguments,
.equ FR_N, 80                       // how many there are,
.equ FR_KW, 88                      // the list of those with a name,
.equ FR_ID, 96                      // and which it is
.equ FR_SIZE, 104

# The values of the nodes rdi -> the frame rbp.
jj_args:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov rbx, rdi
    mov r12d, #0
    mov eax, #0
    add rdi, rbp, #FR_A
    mov ecx, #8
    REP_STOSQ
1:  cbz rbx, 3f
    mov rdi, rbx
    bl jj_ev
    cmp r12, #4
    b.hs 2f
    mov rcx, r12
    lsl rcx, rcx, #4
    add t0, rbp, rcx
    str rax, [t0, #FR_A]
    add t0, rbp, rcx
    str rdx, [t0, #(FR_A+8)]
2:  add r12, r12, #1
    ldr rbx, [rbx, #N_NEXT]
    b 1b
3:  str r12, [rbp, #FR_N]
    POP r12
    POP rbx
    POP x30
    ret

# The argument with the name rsi of the frame rbp -> rax, rdx and the flag C clear; or C set.
jj_kw:
    PUSH x30
    PUSH rbx
    ldr rbx, [rbp, #FR_KW]
1:  cbz rbx, 4f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rdi, [rbx, #N_B]
    ldr rdx, [rdi, #N_C]
    ldr rdi, [rdi, #N_B]
    mov ecx, #0
2:  ldrb t0w, [rsi, rcx]
    bfi rax, t0, #0, #8
    cmp rcx, rdx
    b.hs 3f
    uxtb t0w, eax
    ldrb t1w, [rdi, rcx]
    cmp t0w, t1w
    b.ne 35f
    add rcx, rcx, #1
    b 2b
3:  uxtb t0w, eax
    cbz t0w, 5f
35: ldr rbx, [rbx, #N_NEXT]
    b 1b
4:  cmn xzr, xzr
    POP rbx
    POP x30
    ret
5:  ldr rdi, [rbx, #N_A]
    bl jj_ev
    cmp xzr, xzr
    POP rbx
    POP x30
    ret

# The argument ecx, or else the one with the name rsi -> as jj_kw.
jj_arg:
    ldr t0, [rbp, #FR_N]
    cmp rcx, t0
    b.hs jj_kw
    lsl rcx, rcx, #4
    add t0, rbp, rcx
    ldr rax, [t0, #FR_A]
    add t0, rbp, rcx
    ldr rdx, [t0, #(FR_A+8)]
    cmp xzr, xzr
    ret

.Le_call:
    PUSH rbx
    PUSH rbp
    sub sp, sp, #112
    mov rbp, sp
    mov rbx, rdi
    ldr rdi, [rbx, #N_A]
    ldr rax, [rbx, #N_C]
    str rax, [rbp, #FR_KW]
    ldr t0w, [rdi]
    cmp t0w, #K_ATTR
    b.ne 1f
    ldr rax, [rbx, #N_D]            // a method
    str rax, [rbp, #FR_ID]
    ldr rdi, [rdi, #N_A]
    bl jj_ev
    str rax, [rbp]
    str rdx, [rbp, #(FR_V+8)]
    ldr rdi, [rbx, #N_B]
    bl jj_args
    bl jj_method
    b 9f
1:  bl jj_ev
    uxtb t0w, eax
    cmp t0w, #V_MACRO
    b.eq 3f
    uxtb t0w, eax
    cmp t0w, #V_FUNC
    b.eq 2f
    // FAIL call
    LA rsi, jx_call
    b jj_fail
2:  str rdx, [rbp, #FR_ID]
    ldr rdi, [rbx, #N_B]
    bl jj_args
    bl jj_func
    b 9f
3:  mov rdi, rdx
    mov rsi, rbx
    bl jj_macro
9:  add sp, sp, #112
    POP rbp
    POP rbx
    POP x30
    ret

# The macro rdi called by the node rsi -> the text it writes.
jj_macro:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    ldr rbx, [rdi]                  // its statement
    ldr r12, [rdi, #8]              // the frame it was made in
    mov r14, rsi
    mov edi, #16                    // its own frame, not yet that at hand
    bl jj_alloc
    str r12, [rax]
    str xzr, [rax, #8]
    mov r12, rax
    ldr r13, [r14, #N_B]
    ldr r15, [rbx, #N_B]
1:
                                    // the arguments in order
    cbz r13, 2f
    cbz r15, 8f
    mov rdi, r13
    bl jj_ev
    ldr rdi, [r15, #N_A]
    mov r8, r12
    bl jj_setin
    ldr r13, [r13, #N_NEXT]
    ldr r15, [r15, #N_NEXT]
    b 1b
2:  ldr r13, [r14, #N_C]            // those with a name
3:  cbz r13, 5f
    ldr r15, [rbx, #N_B]
    ldr rcx, [r13, #N_B]
4:  cbz r15, 8f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr t0, [r15, #N_A]
    cmp t0, rcx
    b.eq 45f
    ldr r15, [r15, #N_NEXT]
    b 4b
45: ldr rsi, [r12, #8]              // (not one that has a value already)
46: cbz rsi, 47f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr t0, [rsi, #8]
    cmp t0, rcx
    b.eq 8f
    ldr rsi, [rsi]
    b 46b
47: ldr rdi, [r13, #N_A]
    bl jj_ev
    ldr rdi, [r15, #N_A]
    mov r8, r12
    bl jj_setin
    ldr r13, [r13, #N_NEXT]
    b 3b
5:  adrp t0, jj_fr
    ldr r14, [t0, :lo12:jj_fr]
    adrp t0, jj_fr
    str r12, [t0, :lo12:jj_fr]
    ldr r15, [rbx, #N_B]            // and what the others are when nobody says
6:  cbz r15, 7f
    ldr rdi, [r15, #N_A]
    ldr rsi, [r12, #8]
61: cbz rsi, 62f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr t0, [rsi, #8]
    cmp t0, rdi
    b.eq 65f
    ldr rsi, [rsi]
    b 61b
62: mov eax, #0
    mov edx, #0
    ldr rdi, [r15, #N_B]
    cbz rdi, 63f
    bl jj_ev
63: ldr rdi, [r15, #N_A]
    bl jj_set
65: ldr r15, [r15, #N_NEXT]
    b 6b
7:  adrp t0, jj_rest                // the arguments it has no name for: none, or the call would have been refused
    ldr rdi, [t0, :lo12:jj_rest]
    mov eax, #V_TUPLE
    bl .Lc_rest
    adrp t0, jj_rest+8
    ldr rdi, [t0, :lo12:jj_rest+8]
    mov eax, #V_MAP
    bl .Lc_rest
    adrp t0, jj_op
    ldr r13, [t0, :lo12:jj_op]
    ldr rdi, [rbx, #N_C]
    bl jj_body
    adrp t0, jj_fr
    str r14, [t0, :lo12:jj_fr]
    mov rdi, r13
    bl jj_take
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
8:
    // FAIL margs
    LA rsi, jx_margs
    b jj_fail
.Lc_rest:
                                    // the name rdi = nothing of the kind rax, unless there is none or it is a parameter
    mov edx, #0
    cbz rdi, 3f
    ldr rsi, [r12, #8]
1:  cbz rsi, jj_set
    ldr t0, [rsi, #8]
    cmp t0, rdi
    b.eq 3f
    ldr rsi, [rsi]
    b 1b
3:  ret

# ---- functions --------------------------------------------------------------------------------------------------------------

jj_func:
    PUSH x30
    ldr rcx, [rbp, #FR_ID]
    ldr rax, [rbp, #FR_A]
    ldr rdx, [rbp, #(FR_A+8)]
    ldr r8, [rbp, #FR_N]
    ldr r9, [rbp, #FR_KW]
    cbnz ecx, 1f
                                    // one to three, without names
    cbnz r9, 9f
    sub r8, r8, #1
    cmp r8, #2
    b.ls .Lu_range
9:
    // FAIL margs
    LA rsi, jx_margs
    b .Ljj_fail_in
1:  cmp ecx, #FN_NOW
    b.eq 2f
    cmp ecx, #FN_RAISE
    b.eq 2f
    cmp r8, #1                      // one at most, and names
    b.hi 9b
    cmp ecx, #FN_NS
    b.eq .Lu_ns
    b .Lu_dict_in
2:
                                    // one, with its name or without
    cbnz r9, 3f
    cmp r8, #1
    b.ne 9b
    b 4f
3:  cbnz r8, 9b
    ldr t0, [r9, #N_NEXT]
    cmp t0, r8
    b.ne 9b
    LA rsi, jk_format
    cmp ecx, #FN_NOW
    b.eq 35f
    LA rsi, jk_message
35: bl jj_kw
    b.lo 9b
4:  ldr t0w, [rbp, #FR_ID]
    cmp t0w, #FN_NOW
    b.eq jj_date
    b .Lu_raise
jk_format:
    .asciz "format"
jk_message:
    .asciz "message"

.balign 4
.Lu_dict:
                                    // dict(a=1, ...), dict(map), dict(pairs)
    PUSH x30
.Lu_dict_in:
    uxtb t0w, eax
    cmp t0w, #V_GEN
    b.ne 0f
    bl jj_list
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    str rax, [rbp, #FR_A]
    str rdx, [rbp, #(FR_A+8)]
0:  PUSH rbx
    PUSH r12
    PUSH r13
    ldr rbx, [rbp, #FR_KW]
    bl .Le_count
    mov rdi, rcx
    ldr rax, [rbp, #FR_A]
    lsr rax, rax, #8
    add rdi, rdi, rax
    lsl rdi, rdi, #5
    bl jj_alloc
    mov r12, rax
    mov r13d, #0
    ldr t0, [rbp, #FR_N]
    cbz t0, 1f
    ldr rax, [rbp, #FR_A]
    uxtb t0w, eax
    cmp t0w, #V_LIST
    b.eq 5f
    uxtb t0w, eax
    cmp t0w, #V_TUPLE
    b.eq 5f
    uxtb t0w, eax
    cmp t0w, #V_MAP
    b.ne 9f
    lsr rax, rax, #8
    mov r13, rax
    ldr rsi, [rbp, #(FR_A+8)]
    mov rdi, r12
    lsl rcx, rax, #2
    REP_MOVSQ
1:  cbz rbx, 2f
    ldr rdi, [rbx, #N_A]
    bl jj_ev
    ldr rcx, [rbx, #N_B]
    ldr rsi, [rcx, #N_B]
    ldr rdi, [rcx, #N_C]
    lsl rdi, rdi, #8
    mov t0, #V_STR
    orr rdi, rdi, t0
    mov r8, r12
    mov r9, r13
    bl jj_put
    mov r13, r9
    ldr rbx, [rbx, #N_NEXT]
    b 1b
2:  mov rdx, r12
    mov rax, r13
    lsl rax, rax, #8
    orr rax, rax, #V_MAP
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
5:  PUSH r14                        // a list of pairs
    PUSH r15
    lsr rax, rax, #8
    mov r14, rax
    ldr r15, [rbp, #(FR_A+8)]
6:  cbz r14, 7f
    ldr rax, [r15]
    ldr rdx, [r15, #8]
    bl jj_list
    cmp rax, #2
    b.ne 8f
    ldr rdi, [rdx]
    ldr rsi, [rdx, #8]
    ldr rax, [rdx, #16]
    ldr rdx, [rdx, #24]
    mov r8, r12
    mov r9, r13
    bl jj_put
    mov r13, r9
    add r15, r15, #16
    sub r14, r14, #1
    b 6b
7:  POP r15
    POP r14
    b 1b
8:
    // FAIL type
    LA rsi, jx_type
    b jj_fail
9:
    // FAIL type
    LA rsi, jx_type
    b jj_fail

.Lu_ns:
                                    // namespace(a=1, ...), namespace(map)
    bl .Lu_dict
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rax
    lsr rbx, rbx, #8
    mov r12, rdx
    mov edi, #16
    bl jj_alloc
    str xzr, [rax]
    mov r13, rax
1:  cbz rbx, 2f
    ldr rcx, [r12]
    uxtb t0w, ecx                   // (no member can be asked for by another key)
    cmp t0w, #V_STR
    b.ne 15f
    lsr rcx, rcx, #8
    ldr rsi, [r12, #8]
    ldr r10, [r12, #16]
    ldr r11, [r12, #24]
    mov rdx, r13
    bl jj_nsset
15: add r12, r12, #32
    sub rbx, rbx, #1
    b 1b
2:  mov eax, #V_NS
    mov rdx, r13
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

.Lu_raise:
                                    // raise_exception(text)
    bl jj_str
    ubfx t0, rax, #7, #1
    lsr rax, rax, #8
    cmp xzr, t0
    mov rsi, rdx
    mov rdx, rax
    b jj_failn

.Lu_range:
                                    // range(stop), range(start, stop[, step])
    PUSH rbx
    PUSH r12
    PUSH r13
    bl jj_whole
    mov r8, rax                     // (the client's when one of these is)
    mov ebx, #0                     // the next,
    mov r12, rdx                    // the stop,
    mov r13d, #1                    // the step
    ldr t0, [rbp, #FR_N]
    cmp t0, #1
    b.eq 1f
    mov rbx, rdx
    ldr rax, [rbp, #(FR_A+16)]
    ldr rdx, [rbp, #(FR_A+24)]
    bl jj_whole
    orr r8, r8, rax
    mov r12, rdx
    ldr t0, [rbp, #FR_N]
    cmp t0, #2
    b.eq 1f
    ldr rax, [rbp, #(FR_A+32)]
    ldr rdx, [rbp, #(FR_A+40)]
    bl jj_whole
    orr r8, r8, rax
    mov r13, rdx
    cbnz rdx, 1f
    // FAIL zero
    LA rsi, jx_zero
    b jj_fail
1:  mov rax, r12                    // how many: (stop - start + step -+ 1) / step
    sub rax, rax, rbx
    mov rcx, r13
    tbz rcx, #63, 2f
    neg rax, rax
    neg rcx, rcx
2:  cmp rax, #0
    b.gt 3f
    mov eax, #0
    b 4f
3:  add rax, rax, rcx
    sub rax, rax, #1
    mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
4:  movz t0, #0x86a0                // (the limit of jinja2's sandbox)
    movk t0, #0x1, lsl #16
    cmp rax, t0
    b.ls 5f
    // FAIL vroom
    LA rsi, jx_vroom
    b jj_fail
5:  PUSH rax
    mov rdi, rax
    lsl rdi, rdi, #4
    bl jj_alloc
    POP rcx
    mov rdx, rax
    mov rax, rcx
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    mov rdi, rdx
6:  cbz rcx, 7f
    str r8, [rdi]
    str rbx, [rdi, #8]
    add rbx, rbx, r13
    add rdi, rdi, #16
    sub rcx, rcx, #1
    b 6b
7:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# strftime_now(form): the day and the hour, UTC.  What stands for a % and its letter comes from where the % does.
jj_date:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    bl jj_str
    mov r12, rdx
    mov r13, rax
    lsr r13, r13, #8
    add r13, r13, r12
    adrp t0, jj_now
    ldr rax, [t0, :lo12:jj_now]
    mov edx, #0
    movz ecx, #0x5180
    movk ecx, #0x1, lsl #16
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    mov rbp, rdx                    // the second of the day
    mov r14, rax
    bl dc_civil
    mov rbx, r9                     // the year,
    mov r15, r8                     // the month
    mov r8, rdi                     // and the day
    add rax, r14, #4                // the day of the week: 1970-01-01 was a Thursday
    mov edx, #0
    mov ecx, #7
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    mov r14, rdx                    // 0 Sunday
    PUSH r8                         // [rsp+16] where what stands for a letter begins, [rsp+8] the day, [rsp] where the text does
    PUSH r8
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
2:  cmp r12, r13
    b.hs 9f
    ldrb t0w, [r12]
    bfi rax, t0, #0, #8
    add r12, r12, #1
    uxtb t0w, eax
    cmp t0w, #'%'
    b.eq 3f
25: sub rsi, r12, #1
    mov edx, #1
    bl jj_out
    b 2b
3:  cmp r12, r13
    b.hs 8f
    adrp t0, jj_op
    ldr rax, [t0, :lo12:jj_op]
    str rax, [sp, #32]
    ldrb t0w, [r12]
    bfi rax, t0, #0, #8
    add r12, r12, #1
    mov ecx, #2
    ldr r9, [sp, #16]
    uxtb t0w, eax
    cmp t0w, #'d'
    b.eq 7f
    add r9, r15, #1
    uxtb t0w, eax
    cmp t0w, #'m'
    b.eq 7f
    uxtb t0w, eax
    cmp t0w, #'B'
    b.eq 5f
    uxtb t0w, eax
    cmp t0w, #'b'
    b.eq 5f
    uxtb t0w, eax
    cmp t0w, #'A'
    b.eq 4f
    uxtb t0w, eax
    cmp t0w, #'a'
    b.eq 4f
    mov r9, r14
    mov ecx, #1
    uxtb t0w, eax
    cmp t0w, #'w'
    b.eq 7f
    mov ecx, #4
    mov r9, rbx
    uxtb t0w, eax
    cmp t0w, #'Y'
    b.eq 7f
    uxtb t0w, eax
    cmp t0w, #'%'
    b.eq 25b
35: PUSH rax
    mov rax, rbp
    mov edx, #0
    mov ecx, #60
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    mov r9, rdx                     // the second
    mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    mov r10, rdx                    // the minute, and in rax the hour
    mov r11, rax
    POP rax
    mov ecx, #2
    uxtb t0w, eax
    cmp t0w, #'S'
    b.eq 7f
    mov r9, r10
    uxtb t0w, eax
    cmp t0w, #'M'
    b.eq 7f
    mov r9, r11
    uxtb t0w, eax
    cmp t0w, #'H'
    b.eq 7f
    b 8f
4:  LA rsi, jj_wdays                // names: the n-th of a list
    mov rcx, r14
    b 6f
5:  LA rsi, jj_months
    mov rcx, r15
6:  cbz rcx, 65f
61: add rsi, rsi, #1
    ldrb t0w, [rsi, #-1]
    cbnz t0w, 61b
    sub rcx, rcx, #1
    b 6b
65: mov edx, #3
    uxtb t0w, eax
    cmp t0w, #'a'
    b.eq 66f
    uxtb t0w, eax
    cmp t0w, #'b'
    b.eq 66f
    bl jj_outc
    b 75f
66: bl jj_out
    b 75f
7:  mov rax, r9                     // rcx digits of r9
    sub sp, sp, #32
    mov rdi, sp
    mov r8, rcx
    mov r9d, #10
71: mov edx, #0
    udiv t0, rax, r9
    msub rdx, t0, r9, rax
    mov rax, t0
    add edx, edx, #'0'
    add t0, rdi, rcx
    strb edx, [t0, #-1]
    subs rcx, rcx, #1
    b.ne 71b
    mov rsi, sp
    mov rdx, r8
    bl jj_out
    add sp, sp, #32
75: sub rsi, r12, #2
    bl jj_origin
    ldr rdi, [sp, #32]
    adrp t0, jj_op
    ldr rcx, [t0, :lo12:jj_op]
    sub rcx, rcx, rdi
    mov t0, #JT_SIZE
    add rdi, rdi, t0
    mov eax, r8d
    REP_STOSB
    b 2b
8:
    // FAIL date
    LA rsi, jx_date
    b jj_fail
9:  POP rdi
    POP r8
    POP r8
    bl jj_take
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
jj_wdays:
    .asciz "Sunday"
    .asciz "Monday"
    .asciz "Tuesday"
    .asciz "Wednesday"
    .asciz "Thursday"
    .asciz "Friday"
    .asciz "Saturday"
jj_months:
    .asciz "January"
    .asciz "February"
    .asciz "March"
    .asciz "April"
    .asciz "May"
    .asciz "June"
    .asciz "July"
    .asciz "August"
    .asciz "September"
    .asciz "October"
    .asciz "November"
    .asciz "December"

# ---- what filters and methods share -------------------------------------------------------------------------------------------

# rax, rdx as a text (Python's str).
.balign 4
jj_str:
    PUSH x30
.Ljj_str_in:
    uxtb t0w, eax
    cmp t0w, #V_STR
    b.eq 1f
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    bl jj_outv
    POP rdi
    b .Ljj_take_in
1:  POP x30
    ret

# What is false (none, 0) is nothing to these filters: rax, rdx, or undefined in its place.
jj_some:
    PUSH x30
    bl jj_true
    b.ne 1f
    mov eax, #0
1:  POP x30
    ret

# rax, rdx has to be a text.
jj_istext:
    uxtb t0w, eax
    cmp t0w, #V_STR
    b.ne 1f
    ret
1:
    // FAIL type
    LA rsi, jx_type
    b jj_fail

# The text rax, rdx without the characters of the text rdi, rsi (or white space, when that is none) at its ends: ecx & 1 the left,
# ecx & 2 the right.
jj_strip:
    PUSH x30
.Ljj_strip_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov ebx, ecx
    mov r12, rdx
    lsr rax, rax, #8
    add r13, rdx, rax
    mov r14d, #0                    // white space
    uxtb t0w, edi
    cmp t0w, #V_NONE
    b.ls 1f
    mov rax, rdi
    bl jj_istext
    mov r14, rsi
    lsr rdi, rdi, #8
    add r15, rsi, rdi
1:  tbz ebx, #0, 3f
2:  cmp r12, r13
    b.hs 5f
    mov rsi, r12
    bl .Lz_in
    b.ne 3f
    add r12, r12, rdx
    cmp r12, r13
    csel r12, r13, r12, hi
    b 2b
3:  tbz ebx, #1, 5f
4:  cmp r12, r13
    b.hs 5f
    mov rsi, r13                    // where the last character begins
45: sub rsi, rsi, #1
    cmp rsi, r12
    b.ls 46f
    ldrb eax, [rsi]
    and eax, eax, #0xc0
    cmp eax, #0x80
    b.eq 45b
46: PUSH rsi
    bl .Lz_in
    POP rsi
    b.ne 5f
    mov r13, rsi
    b 4b
5:  mov rax, r13
    sub rax, rax, r12
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    mov rdx, r12
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Lz_in:
                                    // is the character at rsi one of them? -> the flag Z, rdx = its bytes
    PUSH x30
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.pl 199f
    POP x30
    b jj_nosteps
199:
    bl jj_point
    cbnz r14, 199f
    POP x30
    b jj_space
199:
    mov rdi, rsi
    mov rsi, r14
    mov rcx, r15
    bl jj_find
    cbz rax, 1f
    cmp rax, rax
    POP x30
    ret
1:  cmp sp, #0
    POP x30
    ret

# The text rax, rdx with r8, r9 in the place of rdi, rsi, at most r10 times (-1: every time).
jj_repl:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #32
    mov r12, rdx                    // what is still to be read
    lsr rax, rax, #8
    add r13, rdx, rax
    mov rax, rdi
    bl jj_istext
    mov rax, r8
    bl jj_istext
    mov r14, rsi                    // what goes
    mov rbx, rdi
    lsr rbx, rbx, #8
    mov r15, r9
    lsr r8, r8, #8
    str r8, [sp]
    mov rbp, r10
    adrp t0, jj_op
    ldr rax, [t0, :lo12:jj_op]
    str rax, [sp, #8]
    cbnz rbx, 2f
1:
                                    // in the place of nothing: in front of every character, and at the end
    cbz rbp, 3f
    mov rsi, r15
    ldr rdx, [sp]
    bl jj_out
    cmp r12, r13
    b.hs 3f
    mov rsi, r12
    bl jj_point
    mov rsi, r12
    add r12, r12, rdx
    bl jj_out
    sub rbp, rbp, #1
    b 1b
2:  cbz rbp, 3f
    mov rsi, r12
    mov rcx, r13
    mov rdi, r14
    mov rdx, rbx
    bl jj_find
    cbz rax, 3f
    str rax, [sp, #16]
    mov rsi, r12
    mov rdx, rax
    sub rdx, rdx, r12
    bl jj_out
    mov rsi, r15
    ldr rdx, [sp]
    bl jj_out
    ldr r12, [sp, #16]
    add r12, r12, rbx
    sub rbp, rbp, #1
    b 2b
3:  mov rsi, r12
    mov rdx, r13
    sub rdx, rdx, r12
    bl jj_out
    ldr rdi, [sp, #8]
    bl jj_take
    add sp, sp, #32
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# The text rax, rdx in other letters: ecx = 0 small, 1 capital, 2 the first capital and the others small, 3 so in every word
# (of letters),
# 4 so in every word as jinja2's filter has them.
jw_begin:
    .asciz "-({[<"
.balign 4
jj_case:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    sub sp, sp, #32                 // {eight bytes for the letters, where the output began}
    mov ebx, ecx
    mov r12, rdx
    lsr rax, rax, #8
    add r13, rdx, rax
    adrp t0, jj_op
    ldr rax, [t0, :lo12:jj_op]
    str rax, [sp, #16]
    mov ebp, #0                     // 1: the character before is a letter (3), or there is one (2)
1:  cmp r12, r13
    b.hs 9f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #3
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    mov rsi, r12
    bl jj_point
    mov r14, rdx
    mov ecx, #1
    cmp ebx, #1
    b.eq 3f
    mov ecx, #0
    cbz ebx, 3f
    cbnz ebp, 3f
    mov ecx, #1
3:  cmp ebx, #2
    b.eq 32f
    cmp ebx, #4
    b.ne 31f
    mov ebp, #0                     // (jinja2's own words: behind white space, - ( { [ and <)
    bl jj_space
    b.eq 34f
    LA rdx, jw_begin
30: ldrb t0w, [rdx]
    cbz t0w, 32f
    uxtb t0w, eax
    ldrb t1w, [rdx]
    cmp t0w, t1w
    add rdx, rdx, #1
    b.ne 30b
    cmp eax, #0x80
    b.hs 32f
    b 34f
31: cmp ebx, #3
    b.ne 34f
    cmp eax, #0xaa                  // (Python's: behind what has no other case, but for these two)
    b.eq 32f
    cmp eax, #0xba
    b.eq 32f
    mov ebp, #0
    PUSH rcx
    PUSH rax
    mov ecx, #1
    bl jj_letter
    ldr t0w, [sp]
    cmp eax, t0w
    b.ne 315f
    mov ecx, #0
    bl jj_letter
    ldr t0w, [sp]
    cmp eax, t0w
    b.eq 316f
315:
    mov ebp, #1
316:
    POP rax
    POP rcx
    b 34f
32: mov ebp, #1
34: mov r9d, eax
    bl jj_letter
    mov rsi, r12
    cmp eax, r9d
    b.ne 5f
    mov rdx, r14                    // as it was
    bl jj_out
    b 8f
5:  mov r9d, eax
    bl jj_origin
    mov rdi, sp
    mov eax, r9d
    cmn eax, #1                     // two characters
    b.ne 6f
    mov t0w, #0x5353                // "SS", as the first of a word "Ss"
    strh t0w, [rdi]
    cmp ebx, #1
    b.eq 60f
    cmp ebx, #4
    b.eq 60f
    mov t0w, #'s'
    strb t0w, [rdi, #1]
60: mov edx, #2
    b 7f
6:  cmn eax, #2
    b.ne 65f
    movz t0w, #0xcc69               // "i" and the dot above
    movk t0w, #0x87, lsl #16
    str t0w, [rdi]
    mov edx, #3
    b 7f
65: bl utf8_put
    mov rsi, sp
    mov rdx, rdi
    sub rdx, rdx, rsi
7:  mov rsi, sp
    bl jj_outo
8:  add r12, r12, r14
    b 1b
9:  ldr rdi, [sp, #16]
    bl jj_take
    add sp, sp, #32
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# The character eax as a small (ecx = 0) or a capital letter (1) -> eax; -1: "SS", -2: small i and a dot above.  Latin, Greek,
# Cyrillic and
# Armenian; every other character is as it was.  Clobbers rdx, r8, r10, r11.
jj_letter:
    cmp eax, #0x80
    b.lo 8f
    cmp eax, #8192                  // (none of the letters below is behind this)
    b.hs 9f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #16
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    cmp ecx, #0
    LA r8, jj_small
    b.eq 1f
    LA r8, jj_large
1:  ldr edx, [r8]                   // those whose way is not the way back of another
    cbz edx, 2f
    add r8, r8, #8
    cmp edx, eax
    b.ne 1b
    ldr eax, [r8, #-4]
    ret
2:  LA r8, jj_cases
3:  ldrh edx, [r8]                  // the first capital of a row
    cbz edx, 9f
    mov r10d, eax                   // the capital this would be
    cbz ecx, 4f
    ldrsh r11d, [r8, #4]
    sub r10d, r10d, r11d
4:  cmp r10d, edx
    b.lo 5f
    ldrh r11d, [r8, #2]
    cmp r10d, r11d
    b.hi 5f
    mov r11d, r10d
    sub r11d, r11d, edx
    ldrh t0w, [r8, #6]
    and t1w, r11d, t0w
    tst t1w, #0xffff
    b.eq 6f
5:  add r8, r8, #8
    b 3b
6:  cmp ecx, #0
    mov eax, r10d
    b.ne 9f
    ldrsh r11d, [r8, #4]
    add eax, eax, r11d
9:  ret
8:  mov edx, eax                    // ASCII
    orr edx, edx, #0x20
    sub edx, edx, #'a'
    cmp edx, #25
    b.hi 9b
    orr eax, eax, #0x20
    cbz ecx, 9b
    eor eax, eax, #0x20
    ret
.balign 4
jj_small:
    .long 0x130, -2, 0x1e9e, 0xdf, 0
jj_large:
    .long 0xdf, -1, 0x131, 'I', 0x17f, 'S', 0xb5, 0x39c, 0x3c2, 0x3a3, 0
jj_cases:
                                    // the first and the last capital, how far the small one is, 1: every other character is one
    .hword 0xc0, 0xd6, 32, 0, 0xd8, 0xde, 32, 0
    .hword 0x1a0, 0x1a4, 1, 1, 0x1af, 0x1af, 1, 0, 0x1b3, 0x1b5, 1, 1, 0x1cd, 0x1db, 1, 1, 0x1de, 0x1ee, 1, 1, 0x1f4, 0x1f4, 1, 0
    .hword 0x1f8, 0x21e, 1, 1, 0x222, 0x232, 1, 1, 0x1f08, 0x1f0f, -8, 0, 0x1f18, 0x1f1d, -8, 0, 0x1f28, 0x1f2f, -8, 0
    .hword 0x1f38, 0x1f3f, -8, 0, 0x1f48, 0x1f4d, -8, 0, 0x1f68, 0x1f6f, -8, 0
    .hword 0x100, 0x12e, 1, 1, 0x132, 0x136, 1, 1, 0x139, 0x147, 1, 1, 0x14a, 0x176, 1, 1, 0x178, 0x178, -121, 0, 0x179, 0x17d, 1, 1
    .hword 0x386, 0x386, 38, 0, 0x388, 0x38a, 37, 0, 0x38c, 0x38c, 64, 0, 0x38e, 0x38f, 63, 0, 0x391, 0x3a1, 32, 0, 0x3a3, 0x3ab, 32, 0
    .hword 0x400, 0x40f, 80, 0, 0x410, 0x42f, 32, 0, 0x460, 0x480, 1, 1, 0x48a, 0x4be, 1, 1, 0x4c0, 0x4c0, 15, 0, 0x4c1, 0x4cd, 1, 1
    .hword 0x4d0, 0x52e, 1, 1, 0x531, 0x556, 48, 0, 0x1e00, 0x1e94, 1, 1, 0x1ea0, 0x1efe, 1, 1, 0

# The parts of the text rax, rdx between the texts rdi, rsi (or, when that is none, between white space), at most r10 + 1 of
# them (-1: all).
.balign 4
jj_split:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rdx
    lsr rax, rax, #8
    add r13, rdx, rax
    mov rbp, r10
    adrp t0, jj_ve                  // the parts are put down from the end of the values, as those of a JSON text
    ldr r15, [t0, :lo12:jj_ve]
    uxtb t0w, edi
    cmp t0w, #V_NONE
    b.ls 5f
    mov rax, rdi
    bl jj_istext
    mov r14, rsi
    mov rbx, rdi
    lsr rbx, rbx, #8
    cmp rbx, #0
    b.ne 1f
    // FAIL type
    LA rsi, jx_type
    b jj_fail
1:  mov eax, #0
    cbz rbp, 2f
    mov rsi, r12
    mov rcx, r13
    mov rdi, r14
    mov rdx, rbx
    bl jj_find
2:  mov rsi, r12
    cbz rax, 3f
    mov rdx, rax
    add r12, rax, rbx
    sub rbp, rbp, #1
    bl .Lz_part
    b 1b
3:  mov rdx, r13
    bl .Lz_part
    b 8f
5:  mov rcx, r13
    sub rcx, rcx, r12
    lsl rcx, rcx, #2
    bl jj_cost
51: mov rsi, r12                    // white space: also at the ends
    cmp r12, r13
    b.hs 8f
    bl jj_point
    bl jj_space
    b.ne 6f
    add r12, r12, rdx
    b 51b
6:  cbnz rbp, 7f
    mov rsi, r12                    // the rest is one part
    mov rdx, r13
    bl .Lz_part
    b 8f
7:  sub rbp, rbp, #1
    mov rbx, r12
71: mov rsi, rbx
    cmp rbx, r13
    b.hs 72f
    bl jj_point
    bl jj_space
    b.eq 72f
    add rbx, rbx, rdx
    b 71b
72: mov rsi, r12
    mov rdx, rbx
    bl .Lz_part
    mov r12, rbx
    b 51b
8:  bl jj_unpile
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
.Lz_part:
                                    // the text rsi .. rdx onto the pile
    mov rax, rdx
    sub rax, rax, rsi
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    mov rdx, rsi

# rax, rdx onto the pile that grows down from the end of the values.
jj_pile:
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    adrp t0, jj_ve
    ldr rcx, [t0, :lo12:jj_ve]
    sub rcx, rcx, #16
    adrp t1, jj_vp
    ldr t0, [t1, :lo12:jj_vp]
    cmp rcx, t0
    b.lo 1f
    adrp t0, jj_ve
    str rcx, [t0, :lo12:jj_ve]
    str rax, [rcx]
    str rdx, [rcx, #8]
    ret
1:
    // FAIL vroom
    LA rsi, jx_vroom
    b jj_fail

# What lies on the pile up to r15 -> a list of it, in the order it came: rax, rdx.
jj_unpile:
    PUSH x30
    mov rdi, r15
    adrp t1, jj_ve
    ldr t0, [t1, :lo12:jj_ve]
    sub rdi, rdi, t0
    PUSH rdi
    bl jj_alloc
    POP rcx
    mov rdx, rax
    mov rdi, rax
    mov rsi, r15
    mov rax, rcx
    lsl rax, rax, #4                // (16 bytes each, and the count from the bit 8 on)
    orr rax, rax, #V_LIST
1:  adrp t1, jj_ve
    ldr t0, [t1, :lo12:jj_ve]
    cmp rsi, t0
    b.ls 2f
    sub rsi, rsi, #16
    ldr rcx, [rsi]
    str rcx, [rdi]
    ldr rcx, [rsi, #8]
    str rcx, [rdi, #8]
    add rdi, rdi, #16
    b 1b
2:  adrp t0, jj_ve
    str r15, [t0, :lo12:jj_ve]
    POP x30
    ret

# The lines of the text rax, rdx: what Python takes for the end of one, and \r\n is one end.
jj_lines:
    PUSH r12
    PUSH r13
    PUSH r15
    mov r12, rdx
    lsr rax, rax, #8
    add r13, rdx, rax
    lsl rcx, rax, #2                // (byte by byte)
    bl jj_cost
    adrp t0, jj_ve
    ldr r15, [t0, :lo12:jj_ve]
1:  cmp r12, r13
    b.hs 5f
    mov rdx, r12
    mov ecx, #1                     // the bytes of the end
2:  cmp rdx, r13
    b.hs 3f
    ldrb eax, [rdx]
    cmp eax, #10
    b.lo 25f
    cmp eax, #13
    b.ls 3f
    cmp eax, #0x1c
    b.lo 25f
    cmp eax, #0x1e
    b.ls 3f
    cmp eax, #0xc2
    b.eq 21f
    cmp eax, #0xe2
    b.ne 25f
    ldrb t0w, [rdx, #1]             // U+2028, U+2029
    cmp t0w, #0x80
    b.ne 25f
    ldrb eax, [rdx, #2]
    orr eax, eax, #1
    cmp eax, #0xa9
    b.ne 25f
    mov ecx, #3
    b 3f
21: ldrb t0w, [rdx, #1]             // U+0085
    cmp t0w, #0x85
    b.ne 25f
    mov ecx, #2
    b 3f
25: add rdx, rdx, #1
    b 2b
3:  mov rsi, r12
    add r12, rdx, rcx
    cmp r12, r13
    b.hs 4f
    ldrh t0w, [rdx]
    cmp t0w, #0x0a0d
    b.ne 4f
    add r12, r12, #1
4:  bl .Lz_part
    b 1b
5:  bl jj_unpile
    POP r15
    POP r13
    POP r12
    POP x30
    ret

# The list rax, rdx with the text rdi, rsi between its values, or of each the member r8, r9 (when that is not
# undefined).  r8 = 0xff: each has to be a text.
jj_join:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #32
    mov r12, rdi
    mov r13, rsi
    mov r14, r8
    mov r15, r9
    bl jj_list
    mov rbx, rax
    mov rbp, rdx
    adrp t0, jj_op
    ldr rax, [t0, :lo12:jj_op]
    str rax, [sp]
    str xzr, [sp, #8]
1:  ldr t0, [sp, #8]
    cmp t0, rbx
    b.hs 4f
    ldr t0, [sp, #8]
    cbz t0, 2f
    mov rax, r12
    mov rdx, r13
    bl jj_outv
2:  ldr rax, [rbp]
    ldr rdx, [rbp, #8]
    uxtb t0w, r14d
    cbz t0w, 3f
    uxtb t0w, r14d
    cmp t0w, #0xff
    b.ne 25f
    bl jj_istext
    b 3f
25: mov rdi, r14
    mov rsi, r15
    bl jj_path
3:  bl jj_outv
    add rbp, rbp, #16
    ldr t0, [sp, #8]
    add t0, t0, #1
    str t0, [sp, #8]
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.pl 1b
    b jj_nosteps
4:  ldr rdi, [sp]
    bl jj_take
    add sp, sp, #32
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# The member rdi, rsi of rax, rdx, a name with dots, or a number -> rax, rdx.
jj_path:
    PUSH x30
    uxtb t0w, edi
    cmp t0w, #V_STR
    b.ne .Ljj_item_in
    PUSH r12
    PUSH r13
    mov r12, rsi
    lsr rdi, rdi, #8
    add r13, rsi, rdi
    mov rcx, rdi
    bl jj_cost
1:  adrp t1, jj_left                // (a part looks for a member, however short it is)
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    mov rsi, r12
2:  cmp r12, r13
    b.hs 3f
    ldrb t0w, [r12]
    cmp t0w, #'.'
    b.eq 3f
    add r12, r12, #1
    b 2b
3:  mov rdi, r12
    sub rdi, rdi, rsi
    bl .Lh_num
    bl jj_item
    add r12, r12, #1
    cmp r12, r13
    b.ls 1b
    POP r13
    POP r12
    POP x30
    ret
.Lh_num:
                                    // the rdi letters at rsi as an index: a number when they are digits, else a name
    mov r8d, #0
    mov ecx, #0
    cbz rdi, 2f
    cmp rdi, #9
    b.hi 2f
1:  ldrb r9d, [rsi, rcx]
    sub r9d, r9d, #'0'
    cmp r9d, #9
    b.hi 2f
    mov t0, #10
    mul r8, r8, t0
    add r8, r8, r9
    add rcx, rcx, #1
    cmp rcx, rdi
    b.lo 1b
    mov edi, #V_INT
    mov rsi, r8
    ret
2:  lsl rdi, rdi, #8
    mov t0, #V_STR
    orr rdi, rdi, t0
    ret

# The pairs of the map rax, rdx as a list of tuples.
jj_pairs:
    PUSH x30
.Ljj_pairs_in:
    uxtb t0w, eax
    cbz t0w, 3f
    uxtb t0w, eax
    cmp t0w, #V_MAP
    b.eq 1f
    // FAIL type
    LA rsi, jx_type
    b .Ljj_fail_in
1:  PUSH rbx
    PUSH r12
    mov rbx, rdx
    mov r12, rax
    lsr r12, r12, #8
    mov rdi, r12
    lsl rdi, rdi, #4
    bl jj_alloc                     // (a pair in a map lies as a tuple of two)
    mov rdx, rax
    mov rcx, r12
    mov rdi, rax
2:  cbz rcx, 25f
    mov t0, #(V_TUPLE+(2<<8))
    str t0, [rdi]
    str rbx, [rdi, #8]
    add rbx, rbx, #32
    add rdi, rdi, #16
    sub rcx, rcx, #1
    b 2b
25: mov rax, r12
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    POP r12
    POP rbx
    POP x30
    ret
3:  mov eax, #V_LIST
    POP x30
    ret

# ---- methods ----------------------------------------------------------------------------------------------------------------

jj_method:
    PUSH x30
    ldr rax, [rbp]
    ldr rdx, [rbp, #(FR_V+8)]
    ldr rdi, [rbp, #FR_A]
    ldr rsi, [rbp, #(FR_A+8)]
    ldr ecx, [rbp, #FR_ID]
    uxtb t0w, eax
    cbnz t0w, 1f
    // FAIL undef
    LA rsi, jx_undef
    b .Ljj_fail_in
1:  cmp ecx, #M_ITEMS               // those of a map,
    b.lo 2f
    cmp ecx, #M_GET
    b.hi 2f
    uxtb t0w, eax
    cmp t0w, #V_MAP
    b.ne .Lm_no
    cmp ecx, #M_KEYS
    b.lo .Ljj_pairs_in
    b.eq .Lm_keys
    cmp ecx, #M_GET
    b.eq .Lm_get
    PUSH rbx                        // values
    PUSH r12
    mov rbx, rdx
    mov r12, rax
    lsr r12, r12, #8
    mov rdi, r12
    lsl rdi, rdi, #4
    bl jj_alloc
    mov rdx, rax
    mov rcx, r12
    mov rdi, rax
11: cbz rcx, 12f
    ldr rax, [rbx, #16]
    str rax, [rdi]
    ldr rax, [rbx, #24]
    str rax, [rdi, #8]
    add rbx, rbx, #32
    add rdi, rdi, #16
    sub rcx, rcx, #1
    b 11b
12: mov rax, r12
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    POP r12
    POP rbx
    POP x30
    ret
2:  uxtb t0w, eax                   // of a list,
    cmp t0w, #V_LIST
    b.eq .Lm_oflist
    uxtb t0w, eax
    cmp t0w, #V_TUPLE
    b.eq .Lm_oflist
    uxtb t0w, eax                   // and of a text
    cmp t0w, #V_STR
    b.ne .Lm_no
    uxtb t0w, edi
    cbnz t0w, 21f
    ldr t0, [rbp, #FR_N]
    cbnz t0, .Lm_type
21: LA r8, jm_tab
    ldrsw rcx, [r8, rcx, lsl #2]
    add rcx, rcx, r8
    br rcx
.balign 4
jm_tab:
    .long .Lm_strip - jm_tab, .Lm_lstrip - jm_tab, .Lm_rstrip - jm_tab, .Lm_starts - jm_tab, .Lm_ends - jm_tab
    .long .Lm_split - jm_tab, .Lm_replace - jm_tab, .Lm_no - jm_tab, .Lm_no - jm_tab, .Lm_no - jm_tab, .Lm_no - jm_tab
    .long .Lm_capital - jm_tab, .Lm_upper - jm_tab, .Lm_lower - jm_tab, .Lm_index - jm_tab, .Lm_count - jm_tab
    .long .Lm_title - jm_tab, jj_lines - jm_tab, .Lm_join - jm_tab, .Lm_no - jm_tab
.balign 4
.Lm_no:
    // FAIL call
    LA rsi, jx_call
    b .Ljj_fail_in
.Lm_type:
    // FAIL type
    LA rsi, jx_type
    b .Ljj_fail_in
.Lm_keys:
    bl jj_list
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    POP x30
    ret
.Lm_get:
    bl .Lf_hashk
    bl jj_mget
    b.hs 1f
    ldr rax, [rbp, #(FR_A+16)]
    ldr rdx, [rbp, #(FR_A+24)]
    ldr t0, [rbp, #FR_N]
    cmp t0, #2
    b.eq 1f
    mov eax, #V_NONE
1:  POP x30
    ret
.Lm_strip:
    mov ecx, #3
    b .Ljj_strip_in
.Lm_lstrip:
    mov ecx, #1
    b .Ljj_strip_in
.Lm_rstrip:
    mov ecx, #2
    b .Ljj_strip_in
.Lm_split:
    mov r10, #-1
    ldr t0, [rbp, #FR_N]
    cmp t0, #2
    b.ne jj_split
    PUSH rax
    PUSH rdx
    ldr rax, [rbp, #(FR_A+16)]
    ldr rdx, [rbp, #(FR_A+24)]
    bl jj_whole
    mov r10, rdx
    POP rdx
    POP rax
    b jj_split
.Lm_replace:
    mov r10, #-1
    ldr t0, [rbp, #FR_N]
    cmp t0, #3
    b.ne 1f
    PUSH rax
    PUSH rdx
    ldr rax, [rbp, #(FR_A+32)]
    ldr rdx, [rbp, #(FR_A+40)]
    bl jj_whole
    mov r10, rdx
    POP rdx
    POP rax
1:  ldr r8, [rbp, #(FR_A+16)]
    ldr r9, [rbp, #(FR_A+24)]
    b jj_repl
.Lm_capital:
    mov ecx, #2
    b jj_case
.Lm_upper:
    mov ecx, #1
    b jj_case
.Lm_lower:
    mov ecx, #0
    b jj_case
.Lm_title:
    mov ecx, #3
    b jj_case
.Lm_join:
    mov t0, rax
    mov rax, rdi
    mov rdi, t0
    mov t0, rdx
    mov rdx, rsi
    mov rsi, t0
    mov r8d, #0xff                  // (each has to be a text)
    b jj_join

# startswith and endswith: a text, or a tuple of them.
.Lm_starts:
.Lm_ends:
    PUSH rbx
    PUSH r12
    mov r12d, #1
    add rbx, rbp, #FR_A
    uxtb t0w, edi
    cmp t0w, #V_TUPLE
    b.ne 1f
    mov rbx, rsi
    mov r12, rdi
    lsr r12, r12, #8
1:  cbz r12, 4f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rax, [rbx]
    ldr rdi, [rbx, #8]
    bl jj_istext
    lsr rax, rax, #8
    ldr rcx, [rbp]
    lsr rcx, rcx, #8
    ldr rsi, [rbp, #(FR_V+8)]
    cmp rax, rcx
    b.hi 3f
    ldr t0w, [rbp, #FR_ID]
    cmp t0w, #M_STARTS
    b.eq 2f
    add rsi, rsi, rcx
    sub rsi, rsi, rax
2:  mov rcx, rax
    bl jj_cost
    mov rcx, rax
    cmp rcx, #0                     // (none: the same)
    b.eq 77f
    REPE_CMPSB
77: b.eq 5f
3:  add rbx, rbx, #16
    sub r12, r12, #1
    b 1b
4:  POP r12
    POP rbx
    b .Le_false
5:  POP r12
    POP rbx
    b .Le_true

.Lm_index:
.Lm_count:
    PUSH rbx
    PUSH r12
    PUSH r13
    mov t0, rax
    mov rax, rdi
    mov rdi, t0
    bl jj_istext
    lsr rax, rax, #8
    mov r13, rax
    mov rbx, rsi                    // what is looked for
    mov rsi, rdx
    lsr rdi, rdi, #8
    add rcx, rdx, rdi
    mov r12d, #0
    cbnz r13, 1f
    mov edx, #0                     // nothing: at the start, and once more than there are characters
    ldr t0w, [rbp, #FR_ID]
    cmp t0w, #M_COUNT
    b.ne 3f
    sub rcx, rcx, rsi
    bl jj_chars
    add rdx, rax, #1
    b 3f
1:  mov rdi, rbx
    mov rdx, r13
    bl jj_find
    cbz rax, 2f
    add r12, r12, #1
    add rsi, rax, r13
    ldr t0w, [rbp, #FR_ID]
    cmp t0w, #M_COUNT
    b.eq 1b
    ldr rsi, [rbp, #(FR_V+8)]
    mov rcx, rax
    sub rcx, rcx, rsi
    bl jj_chars
    mov rdx, rax
    b 3f
2:  mov rdx, r12
    ldr t0w, [rbp, #FR_ID]
    cmp t0w, #M_COUNT
    b.ne .Lm_no2
3:  mov eax, #V_INT
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
.Lm_no2:
    // FAIL value
    LA rsi, jx_value
    b jj_fail

.Lm_oflist:
                                    // index and count
    cmp ecx, #M_INDEX
    b.eq 1f
    cmp ecx, #M_COUNT
    b.ne .Lm_no
1:  PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rdx
    mov r12d, #0
    mov r13d, #0
2:  ldr rcx, [rbp]
    lsr rcx, rcx, #8
    cmp r12, rcx
    b.hs 4f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    ldr rdi, [rbp, #FR_A]
    ldr rsi, [rbp, #(FR_A+8)]
    bl jj_eq
    b.ne 3f
    add r13, r13, #1
    mov rdx, r12
    ldr t0w, [rbp, #FR_ID]
    cmp t0w, #M_INDEX
    b.eq 5f
3:  add rbx, rbx, #16
    add r12, r12, #1
    b 2b
4:  mov rdx, r13
    ldr t0w, [rbp, #FR_ID]
    cmp t0w, #M_INDEX
    b.eq .Lm_no2
5:  mov eax, #V_INT
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# ---- tests ------------------------------------------------------------------------------------------------------------------

.Le_test:
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rdi
    ldr rdi, [rbx, #N_A]
    bl jj_ev
    mov r12, rax
    mov r13, rdx
    mov eax, #0
    mov edx, #0
    ldr rdi, [rbx, #N_C]
    cbz rdi, 1f
    bl jj_ev
1:  mov rdi, rax
    mov rsi, rdx
    mov rax, r12
    mov rdx, r13
    ldr rcx, [rbx, #N_B]
    bl jj_test
    mov edx, eax
    mov eax, #V_BOOL
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The test ecx (X_*) of rax, rdx with the argument rdi, rsi -> eax = 1 or 0.
jj_test:
    PUSH x30
    LA r8, jx_tab
    ldrsw rcx, [r8, rcx, lsl #2]
    add rcx, rcx, r8
    uxtb r9d, eax
    br rcx
.balign 4
jx_tab:
    .long .Lx_def - jx_tab, .Lx_undef - jx_tab, .Lx_none - jx_tab, .Lx_string - jx_tab, .Lx_mapping - jx_tab
    .long .Lx_iter - jx_tab, .Lx_number - jx_tab, .Lx_integer - jx_tab, .Lx_float - jx_tab, .Lx_bool - jx_tab
    .long .Lx_true - jx_tab, .Lx_false - jx_tab, .Lx_callable - jx_tab, .Lx_eq - jx_tab, .Lx_ne - jx_tab, .Lx_in - jx_tab
    .long .Lx_odd - jx_tab, .Lx_even - jx_tab, .Lx_lt - jx_tab, .Lx_gt - jx_tab, .Lx_le - jx_tab, .Lx_ge - jx_tab
    .long .Lx_same - jx_tab, .Lx_seq - jx_tab
.balign 4
.Lx_def:
    cbnz r9d, .Lx_yes
    b .Lx_no
.Lx_undef:
    cbz r9d, .Lx_yes
    b .Lx_no
.Lx_none:
    cmp r9d, #V_NONE
    b.eq .Lx_yes
    b .Lx_no
.Lx_string:
    cmp r9d, #V_STR
    b.eq .Lx_yes
    b .Lx_no
.Lx_mapping:
    cmp r9d, #V_MAP
    b.eq .Lx_yes
    b .Lx_no
.Lx_iter:
    cmp r9d, #V_LOOP
    b.eq .Lx_yes
    cmp r9d, #V_GEN
    b.eq .Lx_yes
.Lx_seq:
    cbz r9d, .Lx_yes
    cmp r9d, #V_STR
    b.lo .Lx_no
    cmp r9d, #V_MAP
    b.ls .Lx_yes
    b .Lx_no
.Lx_number:
    cmp r9d, #V_BOOL
    b.lo .Lx_no
    cmp r9d, #V_NUM
    b.ls .Lx_yes
    b .Lx_no
.Lx_integer:
    cmp r9d, #V_INT
    b.eq .Lx_yes
    cmp r9d, #V_NUM
    b.ne .Lx_no
    bl .Lx_frac
    b.eq .Lx_yes
    b .Lx_no
.Lx_float:
    cmp r9d, #V_NUM
    b.ne .Lx_no
    bl .Lx_frac
    b.ne .Lx_yes
    b .Lx_no
.Lx_bool:
    cmp r9d, #V_BOOL
    b.eq .Lx_yes
    b .Lx_no
.Lx_true:
    cmp r9d, #V_BOOL
    b.ne .Lx_no
    cbnz rdx, .Lx_yes
    b .Lx_no
.Lx_false:
    cmp r9d, #V_BOOL
    b.ne .Lx_no
    cbz rdx, .Lx_yes
    b .Lx_no
.Lx_callable:
    cmp r9d, #V_MACRO
    b.eq .Lx_yes
                                    // (jinja2's has a call, that refuses)
    cbz r9d, .Lx_yes
    cmp r9d, #V_METH
    b.hs .Lx_yes
    b .Lx_no
.Lx_same:
                                    // (1 is not the same as true)
    uxtb r10d, edi
    cmp r9d, r10d
    b.ne .Lx_no
.Lx_eq:
    bl jj_eq
    b.eq .Lx_yes
    b .Lx_no
.Lx_ne:
    bl jj_eq
    b.ne .Lx_yes
    b .Lx_no
.Lx_in:
    mov t0, rax
    mov rax, rdi
    mov rdi, t0
    mov t0, rdx
    mov rdx, rsi
    mov rsi, t0
    b .Ljj_isin_in
.Lx_odd:
    bl jj_whole
    mov eax, edx
    and eax, eax, #1
    POP x30
    ret
.Lx_even:
    bl jj_whole
    mov eax, edx
    mvn eax, eax
    and eax, eax, #1
    POP x30
    ret
.Lx_lt:
    mov ecx, #CO_LT
    b .Lx_rel
.Lx_gt:
    mov ecx, #CO_GT
    b .Lx_rel
.Lx_le:
    mov ecx, #CO_LE
    b .Lx_rel
.Lx_ge:
    mov ecx, #CO_GE
.Lx_rel:
    mov t0, rax
    mov rax, rdi
    mov rdi, t0
    mov t0, rdx
    mov rdx, rsi
    mov rsi, t0
    bl jj_rel
    mov eax, ecx
    POP x30
    ret
.Lx_yes:
    mov eax, #1
    POP x30
    ret
.Lx_no:
    mov eax, #0
    POP x30
    ret
.Lx_frac:
                                    // do the letters of the number rax, rdx have a point or an exponent? -> the flag Z when not
    PUSH x30
    lsr rax, rax, #8
    mov rcx, rax
    bl jj_cost
1:  ldrb t0w, [rdx]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #'.'
    b.eq 2f
    orr t0w, ecx, #0x20
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #'e'
    b.eq 2f
    add rdx, rdx, #1
    subs rax, rax, #1
    b.ne 1b
    POP x30
    ret
2:  cmp sp, #0
    POP x30
    ret

# ---- filters ----------------------------------------------------------------------------------------------------------------

.Le_filt:
    PUSH rbx
    PUSH rbp
    mov rbx, rdi
    ldr rdi, [rbx, #N_A]
    bl jj_ev
    sub sp, sp, #112
    mov rbp, sp
    str rax, [rbp]
    str rdx, [rbp, #(FR_V+8)]
    ldr rax, [rbx, #N_D]
    str rax, [rbp, #FR_KW]
    ldr rax, [rbx, #N_B]
    str rax, [rbp, #FR_ID]
    ldr rdi, [rbx, #N_C]
    bl jj_args
    bl jj_filter
    add sp, sp, #112
    POP rbp
    POP rbx
    POP x30
    ret

# The filter of the frame rbp -> rax, rdx.
jj_filter:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    bl 1f
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
1:  PUSH x30
    ldr rax, [rbp]
    ldr rdx, [rbp, #(FR_V+8)]
    ldr rcx, [rbp, #FR_ID]
    LA r8, jf_tab
    ldrsw rcx, [r8, rcx, lsl #2]
    add rcx, rcx, r8
    br rcx
.balign 4
jf_tab:
    .long .Lf_tojson - jf_tab, .Lf_length - jf_tab, .Lf_trim - jf_tab, .Ljj_str_in - jf_tab, .Lf_join - jf_tab
    .long .Lf_default - jf_tab, .Lf_list - jf_tab, .Lf_items - jf_tab, .Lf_replace - jf_tab, .Lf_attrs - jf_tab
    .long .Lf_attrs - jf_tab, .Lf_plain - jf_tab, .Lf_plain - jf_tab, .Lf_map - jf_tab, .Lf_lower - jf_tab
    .long .Lf_upper - jf_tab, .Lf_last - jf_tab, .Lf_first - jf_tab, .Lf_int - jf_tab, .Lf_sort - jf_tab
    .long .Lf_unique - jf_tab, .Lf_min - jf_tab, .Lf_min - jf_tab, .Lf_capital - jf_tab, .Lf_reverse - jf_tab
    .long .Lf_title - jf_tab, .Lf_abs - jf_tab

.balign 4
.Lf_length:
    uxtb ecx, eax
    lsr rax, rax, #8
    cbz ecx, 1f
    cmp ecx, #V_STR
    b.lo 9f
    b.eq 2f
    cmp ecx, #V_MAP
    b.hi 9f
1:  mov rdx, rax
    mov eax, #V_INT
    POP x30
    ret
2:  mov rsi, rdx
    mov rcx, rax
    bl jj_chars
    b 1b
9:
    // FAIL type
    LA rsi, jx_type
    b .Ljj_fail_in
.Lf_trim:
    bl jj_str
    ldr rdi, [rbp, #FR_A]
    ldr rsi, [rbp, #(FR_A+8)]
    uxtb t0w, edi
    cbnz t0w, 1f
    ldr t0, [rbp, #FR_N]            // (undefined, but there)
    cbz t0, 1f
    // FAIL type
    LA rsi, jx_type
    b .Ljj_fail_in
1:  mov ecx, #3
    b .Ljj_strip_in
.Lf_items:
    bl jj_pairs

# The list rax, rdx as a generator: true also when it has nothing, gone through once, and without a length.
jj_gen:
    PUSH rax
    PUSH rdx
    mov edi, #16
    bl jj_alloc
    POP rdx
    POP rcx
    lsr rcx, rcx, #8
    str rcx, [rax]
    str rdx, [rax, #8]
    mov rdx, rax
    mov eax, #V_GEN
    POP x30
    ret
.Lf_list:
    bl jj_list
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    POP x30
    ret
.Lf_replace:
    bl jj_str
    mov rbx, rax
    mov r12, rdx
    mov r10, #-1
    ldr t0, [rbp, #FR_N]
    cmp t0, #3
    b.ne 1f
    ldr rax, [rbp, #(FR_A+32)]
    ldr rdx, [rbp, #(FR_A+40)]
    bl jj_whole
    mov r10, rdx
1:  PUSH r10
    ldr rax, [rbp, #FR_A]
    ldr rdx, [rbp, #(FR_A+8)]
    bl jj_str
    mov r13, rax
    mov r14, rdx
    ldr rax, [rbp, #(FR_A+16)]
    ldr rdx, [rbp, #(FR_A+24)]
    bl jj_str
    mov r8, rax
    mov r9, rdx
    mov rdi, r13
    mov rsi, r14
    mov rax, rbx
    mov rdx, r12
    POP r10
    b jj_repl
.Lf_lower:
    mov ebx, #0
    b .Lf_case
.Lf_upper:
    mov ebx, #1
    b .Lf_case
.Lf_capital:
    mov ebx, #2
    b .Lf_case
.Lf_title:
    mov ebx, #4
.Lf_case:
    bl jj_str
    mov ecx, ebx
    b jj_case
.Lf_first:
    PUSH rax
    PUSH rdx
    bl jj_list
    POP rsi
    POP rdi
    cbz rax, .Le_undef
    uxtb t0w, edi                   // the others are still to come
    cmp t0w, #V_GEN
    b.ne 1f
    sub rax, rax, #1
    str rax, [rsi]
    add rcx, rdx, #16
    str rcx, [rsi, #8]
1:  ldr rax, [rdx]
    ldr rdx, [rdx, #8]
    POP x30
    ret
.Lf_last:
    uxtb t0w, eax
    cmp t0w, #V_GEN
    b.ne 1f
    // FAIL type
    LA rsi, jx_type
    b .Ljj_fail_in
1:  bl jj_list
    cbz rax, .Le_undef
    lsl rax, rax, #4
    add rdx, rdx, rax
    ldr rax, [rdx, #-16]
    ldr rdx, [rdx, #-8]
    POP x30
    ret
.Lf_abs:
    bl jj_whole
    tbz rdx, #63, 1f
    neg rdx, rdx
    POP x30
    b jj_range
1:  POP x30
    ret

.Lf_default:
                                    // default(other, boolean)
    mov rbx, rax
    mov r12, rdx
    uxtb t0w, eax
    cbz t0w, 2f
    mov ecx, #1
    LA rsi, jk_boolean
    bl jj_arg
    b.lo 1f
    bl jj_true
    b.eq 1f
    mov rax, rbx
    mov rdx, r12
    bl jj_true
    b.eq 2f
1:  mov rax, rbx
    mov rdx, r12
    POP x30
    ret
2:  mov ecx, #0
    LA rsi, jk_other
    bl jj_arg
    b.hs 3f
    mov eax, #V_STR                 // ('': an empty text has an address, too, which a search looks at)
    adrp t0, jj_t
    ldr rdx, [t0, :lo12:jj_t]
3:  POP x30
    ret
jk_boolean:
    .asciz "boolean"
jk_other:
    .asciz "default_value"
jk_attr:
    .asciz "attribute"
jk_default:
    .asciz "default"
jk_reverse:
    .asciz "reverse"
jk_d:
    .asciz "d"
jk_ascii:
    .asciz "ensure_ascii"
jk_indent:
    .asciz "indent"
jk_seps:
    .asciz "separators"
jk_sort:
    .asciz "sort_keys"

.balign 4
.Lf_join:
                                    // join(between, attribute)
    mov ecx, #0
    LA rsi, jk_d
    bl jj_arg
    b.hs 1f
    mov eax, #V_STR
    adrp t0, jj_t
    ldr rdx, [t0, :lo12:jj_t]
1:  mov rbx, rax
    mov r12, rdx
    mov ecx, #1
    LA rsi, jk_attr
    bl jj_arg
    b.hs 2f
    mov eax, #0
2:  mov r8, rax
    mov r9, rdx
    mov rdi, rbx
    mov rsi, r12
    ldr rax, [rbp]
    ldr rdx, [rbp, #(FR_V+8)]
    b jj_join

.Lf_int:
                                    // int(otherwise)
    uxtb ecx, eax
    cmp ecx, #V_INT
    b.eq 9f
    cmp ecx, #V_BOOL
    b.eq 8f
    cmp ecx, #V_NUM
    b.eq 5f
    cmp ecx, #V_STR
    b.eq 0f
    cbnz ecx, 7f
    // FAIL undef
    LA rsi, jx_undef
    b .Ljj_fail_in
0:  mov edi, #0                     // a text: white space, a sign, digits
    mov ecx, #3
    bl jj_strip
    lsr rax, rax, #8
1:  mov rcx, rax
    lsl rcx, rcx, #3
    bl jj_cost
    mov rsi, rdx
    add r11, rdx, rax
    mov r9d, #0                     // 1: below zero
    mov edi, #V_INT                 // and the client's when one of its digits is
    cbz rax, 7f
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'+'
    b.eq 15f
    uxtb t0w, eax
    cmp t0w, #'-'
    b.ne 2f
    mov r9d, #1
15: add rsi, rsi, #1
2:  mov r10, rsi
    mov edx, #0
3:  cmp rsi, r11
    b.hs 34f
    ldrb ecx, [rsi]
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.hi 35f
    mov rax, rdx
    lsr rax, rax, #59               // (ten times that and a digit stay within 63 bits)
    cmp rax, #0
    b.ne 33f
    add rdx, rdx, rdx, lsl #2
    add rdx, rcx, rdx, lsl #1
    bl jj_origin
    lsl r8d, r8d, #8
    orr edi, edi, r8d
    add rsi, rsi, #1
    b 3b
33:
    // FAIL range
    LA rsi, jx_range
    b .Ljj_fail_in
34: cmp rsi, r10
    b.eq 7f
    b 4f
35: uxtb t0w, ecx                   // with a fraction: without it
    cmp t0w, #254
    b.ne 37f
36: add rsi, rsi, #1
    cmp rsi, r11
    b.hs 365f
    ldrb ecx, [rsi]
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.ls 36b
    b 37f
365:
    add rax, r10, #1                // (a point alone is none)
    cmp rsi, rax
    b.eq 7f
4:  mov eax, edi
    cbnz r9d, 199f
    POP x30
    b jj_range
199:
    neg rdx, rdx
    POP x30
    b jj_range
37: ldrb t0w, [rsi]                 // digits of other scripts, 1_000, 1e3: Python knows them, this does not
    cmp t0w, #0x80
    b.lo 374f
    bl jj_point
    LA rdx, jj_zeros
371:
    ldrh ecx, [rdx]
    cbz ecx, 372f
    add rdx, rdx, #2
    mov r8d, eax
    sub r8d, r8d, ecx
    cmp r8d, #9
    b.hi 371b
    b 39f
372:
    sub ecx, eax, #65536            // (beyond 16 bits not told apart: letters of old scripts and of formulas are taken for digits)
    sub ecx, ecx, #1152
    mov t0w, #(0x1e960-0x10480)
    cmp ecx, t0w
    b.lo 39f
    sub eax, eax, #126976
    sub eax, eax, #3056
    cmp eax, #9
    b.ls 39f
    b 7f
374:
    cmp rsi, r10
    b.eq 7f
    add rsi, rsi, #1
    cmp rsi, r11
    b.hs 7f
    uxtb t0w, ecx
    cmp t0w, #('_'-'0')
    b.eq 38f
    orr t0w, ecx, #0x20
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #(('e'-'0')|0x20)
    b.ne 7f
    ldrb eax, [rsi]
    cmp eax, #'-'
    b.eq 39f
    cmp eax, #'+'
    b.eq 39f
38: ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 7f
39:
    // FAIL form
    LA rsi, jx_form
    b .Ljj_fail_in
5:  PUSH rax                        // a number of the request's in letters: its digits, or its double
    PUSH rdx
    bl .Lx_frac
    POP rdx
    POP rax
    b.ne 55f
    lsr rax, rax, #8
    b 1b
55: mov rsi, rdx
    bl jj_origin
    ldr d0, [rdx, #-8]
    F2I fcvtzs, rdx, d0, t0, t1
    bl jj_range
    mov eax, r8d
    lsl eax, eax, #8
    orr eax, eax, #V_INT
    POP x30
    ret
7:  mov ecx, #0
    LA rsi, jk_default
    bl jj_arg
    b.hs 9f
    mov edx, #0
8:  mov eax, #V_INT
9:  POP x30
    ret

.balign 2
jj_zeros:
                                    // the zeros of the other scripts, each with its nine digits behind it (Unicode's Nd)
    .hword 0x660, 0x6f0, 0x7c0, 0x966, 0x9e6, 0xa66, 0xae6, 0xb66, 0xbe6, 0xc66, 0xce6, 0xd66, 0xde6, 0xe50, 0xed0, 0xf20
    .hword 0x1040, 0x1090, 0x17e0, 0x1810, 0x1946, 0x19d0, 0x1a80, 0x1a90, 0x1b50, 0x1bb0, 0x1c40, 0x1c50, 0xa620, 0xa8d0, 0xa900, 0xa9d0
    .hword 0xa9f0, 0xaa50, 0xabf0, 0xff10, 0

# The ecx arguments for the filter or test whose row (jr_row) rax is: ends in jj_fail when they are too few or too many.
.balign 4
jj_fits:
    ldrb r8d, [rax, #1]
    cmp ecx, r8d
    b.lt 1f
    ldrb r8d, [rax, #2]
    cmp ecx, r8d
    b.gt 1f
    ret
1:
    // FAIL margs
    LA rsi, jx_margs
    b jj_fail

# selectattr(name, test, argument), rejectattr; select(test, argument), reject: in r15 what stands in front of the test's name.
.Lf_attrs:
    mov r15d, #1
    b 1f
.Lf_plain:
    mov r15d, #0
1:  bl jj_some
    bl jj_list
    mov rbx, rdx                    // what is left to look at,
    mov r12, rax
    mov rdi, rax
    lsl rdi, rdi, #4
    bl jj_alloc
    PUSH rax
    mov r13, rax                    // and where the next one goes
    mov r14, #-1                    // the test, -1: is it true?
    ldr t0, [rbp, #FR_N]
    cmp t0, r15
    b.ls 3f
    mov rcx, r15
    lsl rcx, rcx, #4
    add t0, rbp, rcx
    ldr rax, [t0, #FR_A]
    add t0, rbp, rcx
    ldr rsi, [t0, #(FR_A+8)]
    bl jj_istext
    mov rdx, rax
    lsr rdx, rdx, #8
    LA rdi, jr_tests
    bl jr_row
    cbnz rax, 2f
    // FAIL call
    LA rsi, jx_call
    b jj_fail
2:  ldr ecx, [rbp, #FR_N]
    sub ecx, ecx, r15d
    sub ecx, ecx, #1
    bl jj_fits
    ldrb r14d, [rax]
3:  cbz r12, 8f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    cbz r15, 4f
    ldr rdi, [rbp, #FR_A]
    ldr rsi, [rbp, #(FR_A+8)]
    bl jj_path
4:  tbnz r14, #63, 5f
    mov rcx, r15
    lsl rcx, rcx, #4
    add t0, rbp, rcx
    ldr rdi, [t0, #(FR_A+16)]
    add t0, rbp, rcx
    ldr rsi, [t0, #(FR_A+24)]
    mov rcx, r14
    bl jj_test
    b 6f
5:  bl jj_true
    cset eax, ne
6:  ldr ecx, [rbp, #FR_ID]          // (the numbers of those that keep what holds are odd)
    eor eax, eax, ecx
    tbnz eax, #0, 7f
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    str rax, [r13]
    str rdx, [r13, #8]
    add r13, r13, #16
7:  add rbx, rbx, #16
    sub r12, r12, #1
    b 3b
8:  POP rdx
    mov rax, r13
    sub rax, rax, rdx
    lsl rax, rax, #4                // (16 bytes each, and the count from the bit 8 on)
    b jj_gen

.Lf_map:
                                    // map(attribute=name, default=other), or map(filter, arguments)
    bl jj_some
    bl jj_list
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    lsl rdi, rdi, #4
    bl jj_alloc
    mov r13, rax
    mov r14, r12
    lsl r14, r14, #8
    PUSH rax
    LA rsi, jk_attr
    bl jj_kw
    b.lo 4f
    PUSH rax
    PUSH rdx
1:  cbz r12, 3f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    ldr rdi, [sp, #16]
    ldr rsi, [sp]
    bl jj_path
    uxtb t0w, eax
    cbnz t0w, 2f
    LA rsi, jk_default
    bl jj_kw
    b.hs 2f
    mov eax, #0
2:  str rax, [r13]
    str rdx, [r13, #8]
    add rbx, rbx, #16
    add r13, r13, #16
    sub r12, r12, #1
    b 1b
3:  POP rdx
    POP rdx
    POP rdx
    mov rax, r14
    b jj_gen
4:  ldr rax, [rbp, #FR_A]
    ldr rsi, [rbp, #(FR_A+8)]
    bl jj_istext
    mov rdx, rax
    lsr rdx, rdx, #8
    LA rdi, jr_filts
    bl jr_row
    cbnz rax, 5f
    // FAIL call
    LA rsi, jx_call
    b jj_fail
5:  ldr ecx, [rbp, #FR_N]
    sub ecx, ecx, #1
    bl jj_fits
    sub sp, sp, #112                // a frame for each: the arguments one further to the front
    mov rdi, sp
    ldrb eax, [rax]
    str rax, [rdi, #FR_ID]
    str xzr, [rdi, #FR_KW]
    ldr rax, [rbp, #FR_N]
    sub rax, rax, #1
    str rax, [rdi, #FR_N]
    add rsi, rbp, #(FR_A+16)
    add rdi, rdi, #FR_A
    mov ecx, #6
    REP_MOVSQ
    mov eax, #0
    str rax, [rdi]
    str rax, [rdi, #8]
    mov rax, sp
    PUSH rbp
    mov rbp, rax
6:  cbz r12, 7f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    str rax, [rbp]
    str rdx, [rbp, #(FR_V+8)]
    bl jj_filter
    str rax, [r13]
    str rdx, [r13, #8]
    add rbx, rbx, #16
    add r13, r13, #16
    sub r12, r12, #1
    b 6b
7:  POP rbp
    add sp, sp, #112
    POP rdx
    mov rax, r14
    b jj_gen

# What a value is compared by: a text in small letters.
.Lf_key:
    PUSH x30
    uxtb t0w, eax
    cmp t0w, #V_STR
    b.ne 1f
    mov ecx, #0
    b jj_case
1:  POP x30
    ret

# rax, rdx has to be something that Python can put into a set: no list, no map, no tuple with one of them.  Clobbers rcx.
.Lf_hash:
    PUSH x30
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.pl 199f
    POP x30
    b jj_nosteps
199:
    uxtb t0w, eax
    cmp t0w, #V_LIST
    b.eq 3f
    uxtb t0w, eax
    cmp t0w, #V_MAP
    b.eq 3f
    uxtb t0w, eax
    cmp t0w, #V_TUPLE
    b.ne 2f
    bl jj_in
    PUSH rax
    PUSH rdx
    mov rcx, rax
    lsr rcx, rcx, #8
1:  subs rcx, rcx, #1
    b.mi 15f
    PUSH rcx
    PUSH rdx
    ldr rax, [rdx]
    ldr rdx, [rdx, #8]
    bl .Lf_hash
    POP rdx
    POP rcx
    add rdx, rdx, #16
    b 1b
15: POP rdx
    POP rax
    adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    sub t0, t0, #1
    adrp t2, jj_deep
    str t0, [t2, :lo12:jj_deep]
2:  POP x30
    ret
3:
    // FAIL type
    LA rsi, jx_type
    b .Ljj_fail_in
.Lf_hashk:
                                    // the same for rdi, rsi: a key of a map
    PUSH x30
    uxtb t0w, edi
    cmp t0w, #V_STR
    b.eq 2b
    PUSH rax
    PUSH rdx
    mov rax, rdi
    mov rdx, rsi
    bl .Lf_hash
    POP rdx
    POP rax
    POP x30
    ret

.Lf_unique:
    bl jj_list
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    lsl rdi, rdi, #5
    bl jj_alloc                     // the values, then what they are compared by
    mov r13, rax
    mov r14, r12
    lsl r14, r14, #4
    add r14, r14, rax
    mov r15d, #0
1:  cbz r12, 4f
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    bl .Lf_key
    bl .Lf_hash
    PUSH rax
    PUSH rdx
    mov rdi, rax
    mov rsi, rdx
    mov rax, r15
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    mov rdx, r14
    bl jj_isin
    POP rdx
    POP rcx
    cbnz eax, 2f
    mov rdi, r15
    lsl rdi, rdi, #4
    str rcx, [r14, rdi]
    add t0, r14, rdi
    str rdx, [t0, #8]
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    str rax, [r13, rdi]
    add t0, r13, rdi
    str rdx, [t0, #8]
    add r15, r15, #1
2:  add rbx, rbx, #16
    sub r12, r12, #1
    b 1b
4:  mov rdx, r13
    mov rax, r15
    lsl rax, rax, #8
    b jj_gen

.Lf_min:
                                    // min and max: the first of them
    bl jj_list
    mov rbx, rdx
    mov r12, rax
    cbz rax, .Le_undef
    mov r13, rbx                    // the best so far
1:  subs r12, r12, #1
    b.eq 3f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.pl 199f
    POP x30
    b jj_nosteps
199:
    add rbx, rbx, #16
    ldr rax, [r13]
    ldr rdx, [r13, #8]
    bl .Lf_key
    PUSH rax
    PUSH rdx
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    bl .Lf_key
    POP rsi
    POP rdi
    ldr t0w, [rbp, #FR_ID]
    cmp t0w, #F_MAX
    b.ne 2f
    mov t0, rax
    mov rax, rdi
    mov rdi, t0
    mov t0, rdx
    mov rdx, rsi
    mov rsi, t0
2:  bl jj_order                     // the best so far, the new one (for max the other way round)
    b.ls 1b
    mov r13, rbx
    b 1b
3:  ldr rax, [r13]
    ldr rdx, [r13, #8]
    POP x30
    ret

.Lf_sort:
                                    // sort(reverse=, attribute=): those that are equal keep their order
    bl jj_list
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    lsl rdi, rdi, #5
    bl jj_alloc                     // {what it is compared by, the value}
    mov r13, rax
    mov r15d, #0                    // 1: the largest first
    LA rsi, jk_reverse
    bl jj_kw
    b.lo 1f
    bl jj_true
    cset t0w, ne
    bfi r15, t0, #0, #8
1:  LA rsi, jk_attr
    bl jj_kw
    b.hs 2f
    mov eax, #0
2:  PUSH rax
    PUSH rdx
    mov r14d, #0                    // how many are in order
3:  cmp r14, r12
    b.hs 7f
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    ldr rdi, [sp, #16]
    ldr rsi, [sp]
    uxtb t0w, edi
    cbz t0w, 4f
    bl jj_path
4:  bl .Lf_key
    PUSH rax
    PUSH rdx
    PUSH rbx
    mov rbx, r14
    lsl rbx, rbx, #5
    add rbx, rbx, r13               // where it may go
5:  cmp rbx, r13
    b.eq 6f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rax, [rbx, #-32]
    ldr rdx, [rbx, #-24]
    ldr rdi, [sp, #32]
    ldr rsi, [sp, #16]
    cbz r15d, 55f
    mov t0, rax
    mov rax, rdi
    mov rdi, t0
    mov t0, rdx
    mov rdx, rsi
    mov rsi, t0
55: bl jj_order                     // is it before the one there?
    b.hs 6f
    ldr rax, [rbx, #-32]
    str rax, [rbx]
    ldr rax, [rbx, #-24]
    str rax, [rbx, #8]
    ldr rax, [rbx, #-16]
    str rax, [rbx, #16]
    ldr rax, [rbx, #-8]
    str rax, [rbx, #24]
    sub rbx, rbx, #32
    b 5b
6:  mov rdi, rbx
    POP rbx
    POP rdx
    POP rax
    str rax, [rdi]
    str rdx, [rdi, #8]
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    str rax, [rdi, #16]
    str rdx, [rdi, #24]
    add rbx, rbx, #16
    add r14, r14, #1
    b 3b
7:  POP rdx
    POP rdx
    mov rcx, r12                    // the values alone, moved to the front
    mov rsi, r13
    mov rdi, r13
8:  cbz rcx, 9f
    ldr rax, [rsi, #16]
    str rax, [rdi]
    ldr rax, [rsi, #24]
    str rax, [rdi, #8]
    add rsi, rsi, #32
    add rdi, rdi, #16
    sub rcx, rcx, #1
    b 8b
9:  mov rax, r12
    lsl rax, rax, #8
    orr rax, rax, #V_LIST
    mov rdx, r13
    POP x30
    ret

.Lf_reverse:
    uxtb t0w, eax
    cmp t0w, #V_STR
    b.eq 3f
    uxtb r15d, eax
    bl jj_list
    mov rbx, rdx
    mov r12, rax
    mov rdi, rax
    lsl rdi, rdi, #4
    bl jj_alloc
    mov rdx, rax
    mov rcx, r12
    lsl rcx, rcx, #4
    add rdi, rax, rcx
    mov rcx, r12
1:  cbz rcx, 2f
    sub rdi, rdi, #16
    ldr rax, [rbx]
    str rax, [rdi]
    ldr rax, [rbx, #8]
    str rax, [rdi, #8]
    add rbx, rbx, #16
    sub rcx, rcx, #1
    b 1b
2:  mov rax, r12
    lsl rax, rax, #8
    cmp r15d, #V_GEN                // (of a generator a list, of a list a generator)
    b.ne jj_gen
    orr rax, rax, #V_LIST
    POP x30
    ret
3:  bl jj_list
    mov rbx, rdx
    mov r12, rax
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    lsl rax, rax, #4
    add rbx, rbx, rax
4:  cbz r12, 5f
    sub rbx, rbx, #16
    ldr rdx, [rbx]
    ldr rsi, [rbx, #8]
    lsr rdx, rdx, #8
    bl jj_out
    sub r12, r12, #1
    b 4b
5:  POP rdi
    b .Ljj_take_in

# ---- JSON -------------------------------------------------------------------------------------------------------------------

.Lf_tojson:
                                    // tojson(ensure_ascii, indent, separators=, sort_keys=)
    mov ecx, #0
    LA rsi, jk_ascii
    bl jj_arg
    mov ebx, #0
    b.lo 1f
    bl jj_true
    cset t0w, ne
    bfi rbx, t0, #0, #8
1:  mov ecx, #1
    LA rsi, jk_indent
    bl jj_arg
    mov r12, #-1
    b.lo 2f
    uxtb t0w, eax
    cmp t0w, #V_NONE
    b.ls 2f
    bl jj_whole
    mov r12, rdx
    cmp rdx, #1000
    b.hi 9f
2:  LA rsi, jk_sort
    bl jj_kw
    mov r13d, #0
    b.lo 3f
    bl jj_true
    cset t0w, ne
    bfi r13, t0, #0, #8
3:  LA rsi, jk_seps
    bl jj_kw
    b.lo 4f
    uxtb t0w, eax
    cmp t0w, #V_NONE
    b.eq 4f
    bl jj_list
    cmp rax, #2
    b.ne 9f
    ldr rax, [rdx]
    bl jj_istext
    adrp t0, jd_item
    str rax, [t0, :lo12:jd_item]
    ldr rax, [rdx, #8]
    adrp t0, jd_item+8
    str rax, [t0, :lo12:jd_item+8]
    ldr rax, [rdx, #16]
    bl jj_istext
    adrp t0, jd_key
    str rax, [t0, :lo12:jd_key]
    ldr rax, [rdx, #24]
    adrp t0, jd_key+8
    str rax, [t0, :lo12:jd_key+8]
    b 6f
4:  mov eax, #(V_STR+(2<<8))
    LA rdx, jw_comma
    tbnz r12, #63, 5f
    mov eax, #(V_STR+(1<<8))        // (without the blank when each stands on a line of its own)
5:  adrp t0, jd_item
    str rax, [t0, :lo12:jd_item]
    adrp t0, jd_item+8
    str rdx, [t0, :lo12:jd_item+8]
    mov eax, #(V_STR+(2<<8))
    LA rdx, jw_colon
    adrp t0, jd_key
    str rax, [t0, :lo12:jd_key]
    adrp t0, jd_key+8
    str rdx, [t0, :lo12:jd_key+8]
6:  adrp t0, jd_asc
    str rbx, [t0, :lo12:jd_asc]
    adrp t0, jd_ind
    str r12, [t0, :lo12:jd_ind]
    adrp t0, jd_sort
    str r13, [t0, :lo12:jd_sort]
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    ldr rax, [rbp]
    ldr rdx, [rbp, #(FR_V+8)]
    mov ecx, #0
    bl jj_dump
    POP rdi
    b .Ljj_take_in
9:
    // FAIL type
    LA rsi, jx_type
    b .Ljj_fail_in

# The value rax, rdx as `| tojson` writes it -> rax, rdx, a text.  Clobbers all caller-saved registers.
jj_dumped:
    PUSH x30
    mov ecx, #(V_STR+(2<<8))
    adrp t0, jd_item
    str rcx, [t0, :lo12:jd_item]
    adrp t0, jd_key
    str rcx, [t0, :lo12:jd_key]
    LA rcx, jw_comma
    adrp t0, jd_item+8
    str rcx, [t0, :lo12:jd_item+8]
    LA rcx, jw_colon
    adrp t0, jd_key+8
    str rcx, [t0, :lo12:jd_key+8]
    adrp t0, jd_asc
    str xzr, [t0, :lo12:jd_asc]
    mov t0, #-1
    adrp t1, jd_ind
    str t0, [t1, :lo12:jd_ind]
    adrp t0, jd_sort
    str xzr, [t0, :lo12:jd_sort]
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    mov ecx, #0
    bl jj_dump
    POP rdi
    b .Ljj_take_in

# rax, rdx as JSON into the output, ecx levels inside another value.
jj_dump:
    PUSH x30
    uxtb r8d, eax
    cmp r8d, #V_STR
    b.eq .Ljj_dstr_in
    b.hi 3f
    cmp r8d, #V_INT
    b.hs .Ljj_outv_in
    LA rsi, jw_null
    cmp r8d, #V_NONE
    b.ne 199f
    POP x30
    b jj_outc
199:
    b.hs 199f
    POP x30
    b jj_nojson
199:
    LA rsi, jw_false
    cbnz rdx, 199f
    POP x30
    b jj_outc
199:
    LA rsi, jw_true
    POP x30
    b jj_outc
jj_nojson:
    // FAIL json
    LA rsi, jx_json
    b jj_fail
3:  cmp r8d, #V_MAP
    b.ls 199f
    POP x30
    b jj_nojson
199:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    bl jj_in
    mov r12, rax
    mov rbx, rdx
    add ebp, ecx, #1
    mov r13, rax
    lsr r13, r13, #8                // the count
    uxtb t0w, r12d
    cmp t0w, #V_MAP
    b.ne 4f
    adrp t1, jd_sort
    ldr t0, [t1, :lo12:jd_sort]
    cbz t0, 4f
    bl jj_sorted
4:  mov t0w, #'['
    bfi rax, t0, #0, #8
    uxtb t0w, r12d
    cmp t0w, #V_MAP
    b.ne 5f
    mov t0w, #'{'
    bfi rax, t0, #0, #8
5:  bl jj_outb
    mov r14d, #0
6:  cmp r14, r13
    b.hs 8f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    cbz r14, 65f
    adrp t0, jd_item
    ldr rax, [t0, :lo12:jd_item]
    adrp t0, jd_item+8
    ldr rdx, [t0, :lo12:jd_item+8]
    bl jj_outv
65: mov ecx, ebp
    bl .Ld_line
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
    uxtb t0w, r12d
    cmp t0w, #V_MAP
    b.ne 7f
    uxtb t0w, eax
    cmp t0w, #V_STR
    b.eq 66f
    uxtb t0w, eax                   // (a number as a key becomes a text)
    cmp t0w, #V_INT
    b.ne jj_nojson
    adrp t1, jj_op
    ldr t0, [t1, :lo12:jj_op]
    PUSH t0
    bl jj_outv
    POP rdi
    bl jj_take
66: bl jj_dstr
    adrp t0, jd_key
    ldr rax, [t0, :lo12:jd_key]
    adrp t0, jd_key+8
    ldr rdx, [t0, :lo12:jd_key+8]
    bl jj_outv
    add rbx, rbx, #16
    ldr rax, [rbx]
    ldr rdx, [rbx, #8]
7:  mov ecx, ebp
    bl jj_dump
    add rbx, rbx, #16
    add r14, r14, #1
    b 6b
8:  cbz r13, 85f
    sub ecx, ebp, #1
    bl .Ld_line
85: mov t0w, #']'
    bfi rax, t0, #0, #8
    uxtb t0w, r12d
    cmp t0w, #V_MAP
    b.ne 86f
    mov t0w, #'}'
    bfi rax, t0, #0, #8
86: bl jj_outb
    adrp t1, jj_deep
    ldr t0, [t1, :lo12:jj_deep]
    sub t0, t0, #1
    adrp t2, jj_deep
    str t0, [t2, :lo12:jj_deep]
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret
.Ld_line:
                                    // a new line and the blanks of ecx levels, when that is asked for
    PUSH x30
    adrp t0, jd_ind
    ldr rax, [t0, :lo12:jd_ind]
    tbnz rax, #63, 3f
    PUSH rbx
    mov ebx, ecx
    mul rbx, rbx, rax
    mov t0w, #10
    bfi rax, t0, #0, #8
    bl jj_outb
1:  cmp rbx, #0
    b.le 2f
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl jj_outb
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    sub rbx, rbx, #1
    b 1b
2:  POP rbx
3:  POP x30
    ret
jw_null:
    .asciz "null"
jw_false:
    .asciz "false"
jw_true:
    .asciz "true"

# The r13 pairs at rbx in the order of their keys: a copy -> rbx.
.balign 4
jj_sorted:
    PUSH x30
    PUSH r12
    PUSH r14
    PUSH r15
    mov rdi, r13
    lsl rdi, rdi, #5
    bl jj_alloc
    mov r14, rax
    mov rdi, rax
    mov rsi, rbx
    lsl rcx, r13, #2
    REP_MOVSQ
    mov rbx, r14
    mov r12d, #1
1:  cmp r12, r13
    b.hs 4f
    mov r15, r12
    lsl r15, r15, #5
    add r15, r15, rbx
2:  cmp r15, rbx
    b.eq 3f
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #1
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.mi jj_nosteps
    ldr rdi, [r15]
    ldr rsi, [r15, #8]
    ldr rax, [r15, #-32]
    ldr rdx, [r15, #-24]
    bl jj_order
    b.hs 3f
    mov ecx, #4
21: ldr rax, [r15]
    ldr rdx, [r15, #-32]
    str rdx, [r15]
    str rax, [r15, #-32]
    add r15, r15, #8
    subs ecx, ecx, #1
    b.ne 21b
    sub r15, r15, #64
    b 2b
3:  add r12, r12, #1
    b 1b
4:  POP r15
    POP r14
    POP r12
    POP x30
    ret

# The text rax, rdx as a JSON string into the output.
jj_dstr:
    PUSH x30
.Ljj_dstr_in:
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rdx                    // the first byte not yet written,
    mov r12, rdx                    // the one looked at,
    lsr rax, rax, #8
    add r13, rdx, rax
    mov t0w, #'"'
    bfi rax, t0, #0, #8
    bl jj_outb
1:  cmp r12, r13
    b.hs 8f
    ldrb t0w, [r12]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #0x20
    b.lo 3f
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq 3f
    uxtb t0w, eax
    cmp t0w, #'\\'
    b.eq 3f
    uxtb t0w, eax
    cmp t0w, #0x7f
    b.lo 2f
    adrp t1, jd_asc
    ldr t0, [t1, :lo12:jd_asc]
    cbnz t0, 3f
2:  add r12, r12, #1
    b 1b
3:  mov rsi, rbx
    mov rdx, r12
    sub rdx, rdx, rbx
    bl jj_out
    mov rsi, r12
    bl jj_origin
    mov rsi, r12
    bl jj_point
    add r12, r12, rdx
    mov rbx, r12
    LA rsi, jd_esc
4:  ldrb t0w, [rsi]
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cbz t0w, 5f
    add rsi, rsi, #2
    uxtb t0w, ecx
    uxtb t1w, eax
    cmp t0w, t1w
    b.ne 4b
    cmp eax, #0x80
    b.hs 5f
    sub sp, sp, #16
    mov t0w, #'\\'
    strb t0w, [sp]
    ldrb t0w, [rsi, #-1]
    bfi rax, t0, #0, #8
    strb eax, [sp, #1]
    mov rsi, sp
    mov edx, #2
    bl jj_outo
    add sp, sp, #16
    b 1b
5:  cmp eax, #65536
    b.lo 6f
    PUSH rax                        // two halves
    sub eax, eax, #65536
    lsr eax, eax, #10
    add eax, eax, #53248
    add eax, eax, #2048
    mov ecx, #'u'
    mov edx, #4
    bl jj_hex
    POP rax
    and eax, eax, #0x3ff
    add eax, eax, #53248
    add eax, eax, #3072
6:  mov ecx, #'u'
    mov edx, #4
    bl jj_hex
    b 1b
8:  mov rsi, rbx
    mov rdx, r12
    sub rdx, rdx, rbx
    bl jj_out
    mov t0w, #'"'
    bfi rax, t0, #0, #8
    bl jj_outb
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
jd_esc:
    .byte '"', '"', '\\', '\\', 10, 'n', 13, 'r', 9, 't', 8, 'b', 12, 'f', 0

# The JSON value at rsi (js_valid has passed it, so it is one and at most 64 levels deep) -> rax, rdx; rsi goes behind it.
# Its texts are the client's.  Clobbers rcx, rsi, rdi, r8, r9.
.balign 4
jj_json:
    PUSH x30
    bl js_ws
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq .Ljj_jstr_in
    uxtb t0w, eax
    cmp t0w, #'{'
    b.eq .Lq_map
    uxtb t0w, eax
    cmp t0w, #'['
    b.eq .Lq_list
    uxtb t0w, eax
    cmp t0w, #'t'
    b.eq 1f
    uxtb t0w, eax
    cmp t0w, #'f'
    b.eq 2f
    uxtb t0w, eax
    cmp t0w, #'n'
    b.eq 3f
    b .Lq_num
1:  add rsi, rsi, #4
    b .Le_true
2:  add rsi, rsi, #5
    b .Le_false
3:  add rsi, rsi, #4
    mov eax, #V_NONE
    mov edx, #0
    POP x30
    ret

.Lq_num:
                                    // V_INT for up to 18 digits, else the letters
    mov rdi, rsi
    mov edx, #0
    mov ecx, #0
    uxtb t0w, eax
    cmp t0w, #'-'
    b.ne 1f
    add rsi, rsi, #1
1:  ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 2f
    add rdx, rdx, rdx, lsl #2
    add rdx, rax, rdx, lsl #1
    add ecx, ecx, #1
    add rsi, rsi, #1
    b 1b
2:  add eax, eax, #'0'
    uxtb t0w, eax
    cmp t0w, #'.'
    b.eq 3f
    orr t0w, eax, #0x20
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'e'
    b.eq 3f
    cmp ecx, #18
    b.hi 5f
    mov eax, #(V_INT+V_CLI)
    ldrb t0w, [rdi]
    cmp t0w, #'-'
    b.ne 25f
    neg rdx, rdx
25: POP x30
    ret
3:  add rsi, rsi, #1                // the rest of a fraction, an exponent
    ldrb t0w, [rsi]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'+'
    b.eq 3b
    uxtb t0w, eax
    cmp t0w, #'-'
    b.eq 3b
    uxtb t0w, eax
    cmp t0w, #'.'
    b.eq 3b
    sub ecx, eax, #48
    uxtb t0w, ecx
    cmp t0w, #9
    b.ls 3b
    orr t0w, eax, #0x20
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cmp t0w, #'e'
    b.ne 5f
    adrp t1, jj_left                // (an exponent is up to 400 multiplications)
    ldr t0, [t1, :lo12:jj_left]
    subs t0, t0, #512
    adrp t2, jj_left
    str t0, [t2, :lo12:jj_left]
    b.pl 199f
    POP x30
    b jj_nosteps
199:
    b 3b
5:  mov rcx, rsi                    // its double once and for all, and behind it the letters
    sub rcx, rcx, rdi
    cmp rcx, #100
    b.hi 7f
    add rcx, rcx, #256
    bl jj_cost
    PUSH rsi
    PUSH rdi
    mov rsi, rdi
    bl js_num
    POP rsi
    ldr rcx, [sp]
    sub rcx, rcx, rsi
    adrp t0, jj_tp
    ldr rdi, [t0, :lo12:jj_tp]
    adrp t0, jj_t
    ldr rax, [t0, :lo12:jj_t]
    mov t0, #(JT_TEXT-128)
    add rax, rax, t0
    cmp rdi, rax
    b.hi jj_full
    str d0, [rdi]
    add rdi, rdi, #8
    mov rdx, rdi
    PUSH rcx
    REP_MOVSB
    adrp t0, jj_tp
    str rdi, [t0, :lo12:jj_tp]
    POP rcx
    mov r8, rcx
    mov t0, #0x6000000
    add rdi, rdx, t0
    mov eax, #1
    REP_STOSB
    mov rax, r8
    lsl rax, rax, #8
    orr rax, rax, #V_NUM
    POP rsi
    POP x30
    ret
7:
    // FAIL digits
    LA rsi, jx_digits
    b .Ljj_fail_in

.Lq_list:
    PUSH r15
    adrp t0, jj_ve
    ldr r15, [t0, :lo12:jj_ve]
    add rsi, rsi, #1
1:  bl js_ws
    ldrb t0w, [rsi]
    cmp t0w, #']'
    b.eq 3f
    ldrb t0w, [rsi]
    cmp t0w, #','
    b.ne 2f
    add rsi, rsi, #1
2:  bl jj_json
    bl jj_pile
    b 1b
3:  add rsi, rsi, #1
    PUSH rsi
    bl jj_unpile
    POP rsi
    POP r15
    POP x30
    ret

.Lq_map:
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t0, jj_ve
    ldr r15, [t0, :lo12:jj_ve]
    add rsi, rsi, #1
    mov ebx, #0
1:  bl js_ws
    ldrb t0w, [rsi]
    cmp t0w, #'}'
    b.eq 5f
    ldrb t0w, [rsi]
    cmp t0w, #','
    b.ne 2f
    add rsi, rsi, #1
    bl js_ws
2:  bl jj_jstr
    mov r12, rax
    mov r13, rdx
    bl js_ws
    add rsi, rsi, #1                // :
    bl jj_json
    mov r14, r15                    // the key again: the later value, in the place of the first
    mov rcx, rbx
    PUSH rsi
    PUSH rax
    PUSH rdx
    bl jj_cost
3:  adrp t1, jj_ve
    ldr t0, [t1, :lo12:jj_ve]
    cmp r14, t0
    b.ls 4f
    sub r14, r14, #32
    ldr t0, [r14, #16]              // (the pile grows down: the value lies before its key)
    cmp t0, r12
    b.ne 3b
    mov rdi, r12
    mov rsi, r13
    mov rax, r12
    ldr rdx, [r14, #24]
    bl jj_eq
    b.ne 3b
    POP rdx
    POP rax
    POP rsi
    str rax, [r14]
    str rdx, [r14, #8]
    b 1b
4:  mov rax, r12
    mov rdx, r13
    bl jj_pile
    POP rdx
    POP rax
    bl jj_pile
    POP rsi
    add rbx, rbx, #8
    b 1b
5:  add rsi, rsi, #1
    PUSH rsi
    bl jj_unpile
    POP rsi
    lsr rax, rax, #9                // two values are a pair
    lsl rax, rax, #8
    orr rax, rax, #V_MAP
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The JSON string at rsi -> its text; rsi goes behind it.
jj_jstr:
    PUSH x30
.Ljj_jstr_in:
    PUSH rbx
    adrp t0, jj_tp
    ldr rdi, [t0, :lo12:jj_tp]
    mov rbx, rdi
    adrp t0, jj_t
    ldr r9, [t0, :lo12:jj_t]
    mov t0, #(JT_TEXT-16)
    add r9, r9, t0
    add rsi, rsi, #1
1:  cmp rdi, r9
    b.hi jj_full
    ldrb eax, [rsi]
    cmp eax, #'"'
    b.eq 5f
    cmp eax, #'\\'
    b.eq 3f
    cmp eax, #0x80
    b.hs 2f
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 1b
2:  bl jj_point                     // a character of several bytes, or one of none: U+FFFD, as everywhere (js_str)
    add rsi, rsi, rdx
    cmp edx, #1
    b.ne 4f
    mov eax, #0xfffd
    b 4f
3:  add rsi, rsi, #1
    bl js_unesc
    cmn eax, #1
    b.eq 1b
4:  bl utf8_put
    b 1b
5:  add rsi, rsi, #1
    adrp t0, jj_tp
    str rdi, [t0, :lo12:jj_tp]
    mov rcx, rdi
    sub rcx, rcx, rbx
    PUSH rcx
    mov t0, #0x6000000
    add rdi, rbx, t0
    mov eax, #1
    REP_STOSB
    POP rax
    mov rcx, rax
    bl jj_cost
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    mov rdx, rbx
    POP rbx
    POP x30
    ret

# ---- the way in -------------------------------------------------------------------------------------------------------------

# The template rdi, rsi its length -> the flag C as jr_read has it.  Keeps rbx, rbp, r12 to r15.
jj_begin:
    PUSH x30
    bl jr_read
    b.lo 9f
    adrp t0, jj_root
    str rax, [t0, :lo12:jj_root]
    PUSH rbx
    PUSH r12
    LA rsi, jw_loop
    mov edx, #4
    bl jr_id
    adrp t0, jj_loop
    str rax, [t0, :lo12:jj_loop]
    LA rsi, jw_bos
    mov edx, #9
    bl jr_id
    adrp t0, jj_bos
    str rax, [t0, :lo12:jj_bos]
    LA rsi, jw_eos
    mov edx, #9
    bl jr_id
    adrp t0, jj_eos
    str rax, [t0, :lo12:jj_eos]
    LA rsi, jw_varargs
    mov edx, #7
    bl jr_find
    adrp t0, jj_rest
    str rax, [t0, :lo12:jj_rest]
    LA rsi, jw_kwargs
    mov edx, #6
    bl jr_find
    adrp t0, jj_rest+8
    str rax, [t0, :lo12:jj_rest+8]
    LA rbx, jj_fnames
    mov r12d, #0
1:  mov rsi, rbx
    mov edx, #0
2:  add rdx, rdx, #1
    ldrb t0w, [rsi, rdx]
    cbnz t0w, 2b
    add rbx, rbx, rdx
    add rbx, rbx, #1
    bl jr_id
    LA rcx, jj_fns
    str rax, [rcx, r12, lsl #3]
    add r12, r12, #1
    cmp r12, #FN_N
    b.lo 1b
    adrp t1, jj_t
    ldr t0, [t1, :lo12:jj_t]
    cbnz t0, 3f
    mov rdi, #(JT_SIZE*2+JV_SIZE)
    bl alloc
    adrp t0, jj_t
    str rax, [t0, :lo12:jj_t]
    mov rcx, #(JT_SIZE*2)
    add rax, rax, rcx
    adrp t0, jj_v
    str rax, [t0, :lo12:jj_v]
3:  POP r12
    POP rbx
    cmp xzr, xzr
9:  POP x30
    ret
jw_loop:
    .asciz "loop"
jw_bos:
    .asciz "bos_token"
jw_eos:
    .asciz "eos_token"
jw_varargs:
    .asciz "varargs"
jw_kwargs:
    .asciz "kwargs"
jj_fnames:
                                    // in the order of FN_*
    .asciz "range"
    .asciz "namespace"
    .asciz "raise_exception"
    .asciz "strftime_now"
    .asciz "dict"

# The JSON object at rdi, zero-terminated and passed by js_valid, whose members are the variables of the template -> eax = 0:
# rsi, rdx =
# the prompt, and JT_SIZE behind it its map; or 1: rsi, rdx = why there is none, and jj_at where in the template (jr_line
# makes a line
# of it), -1 = at none of its statements.  Keeps rbx, rbp, r12 to r15.
#
# The caller sets jj_now, the time for strftime_now.  What comes back lies in the areas of the walker until the next call.  The
# members `bos_token` and `eos_token` are taken for the model file's, whoever wrote them: a client's must not get in here.
.balign 4
jj_run:
    LA rsi, jj_vars
# The same with the routine rsi in the place of the reader: it gets rdi, sets the variables (jj_set) and may clobber every
# register but rsp.  -> eax, rsi, rdx as there.
jj_with:
    PUSH x30
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov t0, sp
    adrp t1, jj_sp
    str t0, [t1, :lo12:jj_sp]
    mov rbx, rdi
    mov rbp, rsi
    adrp t0, jj_t
    ldr rax, [t0, :lo12:jj_t]
    adrp t0, jj_tp
    str rax, [t0, :lo12:jj_tp]
    mov t0, #JT_TEXT
    add rax, rax, t0
    adrp t0, jj_op
    str rax, [t0, :lo12:jj_op]
    adrp t0, jj_v
    ldr rax, [t0, :lo12:jj_v]
    adrp t0, jj_vp
    str rax, [t0, :lo12:jj_vp]
    mov t0, #JV_SIZE
    add rax, rax, t0
    adrp t0, jj_ve
    str rax, [t0, :lo12:jj_ve]
    mov t0, #JJ_STEPS
    adrp t1, jj_left
    str t0, [t1, :lo12:jj_left]
    mov eax, #0
    adrp t0, jj_deep
    str rax, [t0, :lo12:jj_deep]
    adrp t0, jj_fr
    str rax, [t0, :lo12:jj_fr]
    sub rax, rax, #1
    adrp t0, jj_at
    str rax, [t0, :lo12:jj_at]
    bl jj_push                      // the functions; variables of the same name stand before them
    mov r12d, #0
1:  LA rcx, jj_fns
    ldr rdi, [rcx, r12, lsl #3]
    mov eax, #V_FUNC
    mov rdx, r12
    bl jj_set
    add r12, r12, #1
    cmp r12, #FN_N
    b.lo 1b
    bl jj_push
    mov rdi, rbx
    blr rbp
    adrp t0, jj_root
    ldr rdi, [t0, :lo12:jj_root]
    bl jj_body
    adrp t0, jj_t
    ldr rsi, [t0, :lo12:jj_t]
    mov t0, #JT_TEXT
    add rsi, rsi, t0
    adrp t0, jj_op
    ldr rdx, [t0, :lo12:jj_op]
    sub rdx, rdx, rsi
    mov eax, #0
    cmp xzr, xzr
jj_leave:
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# The members of the JSON object at rdi as variables.  Clobbers r12, r13 and all caller-saved registers.
jj_vars:
    PUSH x30
    mov rsi, rdi
    bl jj_json
    uxtb t0w, eax
    cmp t0w, #V_MAP
    b.eq 2f
    // FAIL object
    LA rsi, jx_object
    b .Ljj_fail_in
2:  mov r12, rdx
    mov r13, rax
    lsr r13, r13, #8
3:  cbz r13, 5f
    ldr rdx, [r12]
    lsr rdx, rdx, #8
    ldr rsi, [r12, #8]
    bl jr_find
    cbz rax, 4f                     // (the template does not ask for it)
    mov rdi, rax
    ldr rax, [r12, #16]
    ldr rdx, [r12, #24]
    uxtb t0w, eax
    cmp t0w, #V_STR
    b.ne 35f
    adrp t1, jj_bos                 // the texts of these two are the model file's, not the client's
    ldr t0, [t1, :lo12:jj_bos]
    cmp rdi, t0
    b.eq 32f
    adrp t1, jj_eos
    ldr t0, [t1, :lo12:jj_eos]
    cmp rdi, t0
    b.ne 35f
32: PUSH rdi
    PUSH rax
    mov t0, #0x6000000
    add rdi, rdx, t0
    mov rcx, rax
    lsr rcx, rcx, #8
    mov eax, #0
    REP_STOSB
    POP rax
    POP rdi
35: bl jj_set
4:  add r12, r12, #32
    sub r13, r13, #1
    b 3b
5:  POP x30
    ret

# The rdx bytes of UTF-8 at rsi as a text of the client -> rax, rdx.  Clobbers all caller-saved registers.
jj_client:
    PUSH x30
    adrp t0, jj_tp
    ldr rdi, [t0, :lo12:jj_tp]
    adrp t0, jj_t
    ldr rax, [t0, :lo12:jj_t]
    mov t0, #JT_TEXT
    add rax, rax, t0
    sub rax, rax, rdi
    cmp rdx, rax
    b.ls 199f
    POP x30
    b jj_full
199:
    mov rcx, rdx
    bl jj_cost
    PUSH rdi
    mov rcx, rdx
    REP_MOVSB
    adrp t0, jj_tp
    str rdi, [t0, :lo12:jj_tp]
    POP rdi
    PUSH rdi
    mov t0, #JT_SIZE
    add rdi, rdi, t0
    mov rcx, rdx
    mov eax, #1
    REP_STOSB
    mov rax, rdx
    POP rdx
    lsl rax, rax, #8
    mov t0, #V_STR
    orr rax, rax, t0
    POP x30
    ret

# inferasm template <file> <requests>: the prompts that the chat template of the first file writes for the JSON objects of the
# second,
# one on a line.  For each a line "0 <bytes> <steps>", the prompt, its map (a byte 0 or 1 for each byte of the prompt) and a line
# feed; or "1 <bytes> <steps> <line>", why there is none, and a line feed; the line is 0 when the request itself is at fault.
# rbp = argv less the options, as in main.s.  Ends the program.
jj_command:
    PUSH x30
    ldr rdi, [rbp, #16]
    bl map_file
    mov rdi, rax
    mov rsi, rdx
    bl jj_begin
    b.lo .Ljj_unread_in
    ldr rdi, [rbp, #24]
    bl map_file
    mov rbx, rax
    mov r12, rdx
    add rdi, rdx, #16
    bl alloc
    mov rdi, rax
    mov rsi, rbx
    mov rcx, r12
    REP_MOVSB
    mov rbx, rax
    add r12, r12, rax
2:  cmp rbx, r12
    b.hs 9f
    mov r13, rbx
3:  ldrb t0w, [r13]
    cmp t0w, #10
    b.eq 4f
    add r13, r13, #1
    cmp r13, r12
    b.lo 3b
4:  strb wzr, [r13]
    mov rsi, rbx
    bl js_valid
    LA rsi, jw_bad
    cmp eax, #1
    b.eq 199f
    POP x30
    b die
199:
    mov edi, #0
    SYS_TIME
    adrp t0, jj_now
    str rax, [t0, :lo12:jj_now]
    mov rdi, rbx
    bl jj_run
    mov ebp, eax
    mov r14, rsi
    mov r15, rdx
    mov rax, rbp
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    mov rax, r15
    bl out_u64
    mov t0w, #' '
    bfi rax, t0, #0, #8
    bl out_char
    mov eax, #JJ_STEPS
    adrp t1, jj_left
    ldr t0, [t1, :lo12:jj_left]
    sub rax, rax, t0
    bl out_u64
    cbz ebp, 45f
    mov t0w, #' '                   // of a refusal the line, too
    bfi rax, t0, #0, #8
    bl out_char
    adrp t0, jj_at
    ldr rdi, [t0, :lo12:jj_at]
    mov eax, #0
    tbnz rdi, #63, 44f
    bl jr_line
44: bl out_u64
45: mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    mov rsi, r14
    mov rdx, r15
    bl out_bytes
    cbnz ebp, 5f
    mov t0, #0x6000000
    add rsi, r14, t0
    mov rdx, r15
    bl out_bytes
5:  mov t0w, #10
    bfi rax, t0, #0, #8
    bl out_char
    add rbx, r13, #1
    b 2b
9:  POP x30
    b exit_ok
# A template that jj_begin has refused: its line, and why, to stderr.  Ends the program.
jj_unread:
    PUSH x30
.Ljj_unread_in:
    bl out_flush
    LA rsi, jw_line
    bl err_cstr
    adrp t0, jr_el
    ldr rax, [t0, :lo12:jr_el]
    LA rsi, jw_no+20                // the number, from its end
    mov ecx, #10
1:  mov edx, #0
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add edx, edx, #'0'
    sub rsi, rsi, #1
    strb edx, [rsi]
    cbnz rax, 1b
    bl err_cstr
    LA rsi, jw_colon
    bl err_cstr
    adrp t0, jr_em
    ldr rsi, [t0, :lo12:jr_em]
    bl err_cstr
    LA rsi, jw_end
    POP x30
    b die
jw_line:
    .asciz "inferasm: the chat template, line "
jw_end:
    .asciz "\n"
jw_bad:
    .asciz "inferasm: a line of the requests is no JSON object\n"
